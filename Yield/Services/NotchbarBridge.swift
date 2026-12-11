import AppKit

/// Publishes the menu bar readout to Notchbar, a separate app that
/// shows menu bar items hidden behind the notch. Notchbar reads one
/// small JSON file per app from a folder it creates itself.
@MainActor
enum NotchbarBridge {
    private static let fileName = "yield.json"
    /// Notchbar ignores the file this long after its last write, so a
    /// crash or a hang doesn't leave an old time on show.
    private static let ttl: TimeInterval = 300

    private static var lastWritten: Data?
    private static var lastWriteDate = Date.distantPast

    /// Something worth interrupting for, which Notchbar opens by itself to show: once per `id`,
    /// and until answered.
    struct Alert: Encodable {
        var id: String
        var text: String
        var detail: String?
        var sticky = true
        var actions: [Button]

        struct Button: Encodable {
            var title: String
            /// Absent on a button that only closes the alert.
            var url: String?
        }
    }

    private static var lastAlert: Alert?

    /// Whether Notchbar is running with a notch to draw on: it keeps a marker file beside its
    /// items folder while it can show alerts.
    private static var notchbarPresents: Bool {
        let marker = itemsFolder.deletingLastPathComponent().appending(path: "presenting")
        return FileManager.default.fileExists(atPath: marker.path)
            && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.jeremyfields.Notchbar").isEmpty
    }

    /// Hands an alert to Notchbar. True when Notchbar will show it, so the caller can skip its own
    /// notification; false (Notchbar missing, quit, or without a notch) means announce it yourself.
    static func announce(_ alert: Alert, _ viewModel: TimeComparisonViewModel) -> Bool {
        guard folder != nil, notchbarPresents else { return false }
        lastAlert = alert
        publish(viewModel)
        // Nothing was written if there's no readout to publish (signed out).
        return lastWritten != nil
    }

    private struct Payload: Encodable {
        /// The latest alert, kept in the file after it has been shown: Notchbar shows each id once.
        var alert: Alert?
        var bundleId: String?
        var title = "Yield"
        var text: String
        var detail: String
        /// Opened when the Notchbar row is clicked; see `MenuPopupWindow`.
        var action = WidgetLink.open.absoluteString
        /// Shown beside the notch while Notchbar's panel is closed: only while a timer runs.
        var live: Live

        /// `true`/`false`, or with a start time an object, so Notchbar counts the time since
        /// itself instead of waiting for this file to be rewritten.
        struct Live: Encodable {
            var on: Bool
            var startedAt: Double?

            private enum Key: String, CodingKey { case startedAt }

            func encode(to encoder: Encoder) throws {
                if on, let startedAt {
                    var values = encoder.container(keyedBy: Key.self)
                    try values.encode(startedAt, forKey: .startedAt)
                } else {
                    var value = encoder.singleValueContainer()
                    try value.encode(on)
                }
            }
        }
        /// An SF Symbol Notchbar draws in place of the app icon.
        var symbol: String
        /// Buttons on the Notchbar card.
        var actions: [Button] = []

        struct Button: Encodable {
            var title: String
            var url: String
        }
        var ttl: TimeInterval
    }

    /// Where Notchbar looks for items. A variable so tests can point
    /// it at a scratch folder instead of the real one.
    static var itemsFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Notchbar/items", directoryHint: .isDirectory)

    /// Whether Notchbar is still installed. Its folder outlives it, so the folder alone would keep
    /// this app writing files for nobody after Notchbar has been removed.
    private static var notchbarInstalled: Bool {
        // Tests point `itemsFolder` at a scratch folder, on machines without Notchbar.
        if RuntimeEnvironment.isRunningTests { return true }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jeremyfields.Notchbar") else { return false }
        return !app.path.contains("/.Trash/")
    }

    /// Notchbar's folder, or nil when Notchbar isn't installed. We
    /// never create it: without Notchbar this app should leave nothing
    /// behind. Checked on every publish, so installing Notchbar later
    /// just works.
    private static var folder: URL? {
        let url = itemsFolder
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue && notchbarInstalled ? url : nil
    }

    /// Called whenever something the readout is built from changes (see
    /// `AppState.publishToNotchbar`), which includes the view model's
    /// 30-second tick. Writes when the readout changed — once a minute
    /// at most while a timer runs — and often enough otherwise to stay
    /// inside `ttl`.
    static func publish(_ viewModel: TimeComparisonViewModel, now: Date = .now) {
        // Read before the folder check: these reads are what the caller
        // observes, so without them a Notchbar installed later would
        // never be noticed. The countdown isn't published (it turns
        // over on its own minute, which would double the writes); it's
        // read for the 30-second tick behind it, which is what keeps
        // an unchanged readout inside `ttl`.
        let text = viewModel.menuBarLabel
        _ = viewModel.menuBarMeetingStatus

        // Who the time is going to, as the banner names it. Nothing
        // here moves with the clock.
        var detail: [String] = []
        var actions: [Payload.Button] = []
        var symbol = "clock"
        if let tracking = viewModel.trackingProject {
            symbol = "timer"
            actions = [.init(title: "Pause", url: WidgetLink.pause.absoluteString)]
            detail.append(tracking.qualifiedName)
            if let entry = viewModel.trackingEntry { detail.append(entry.taskName) }
        } else if let paused = viewModel.pausedState {
            symbol = "pause.circle"
            actions = [.init(title: "Resume", url: WidgetLink.resume.absoluteString)]
            detail.append("Paused")
            detail.append(ProjectStatus.qualifiedName(client: paused.clientName, project: paused.projectDisplayName))
            detail.append(paused.taskName)
        } else {
            detail.append("No timer running")
            detail.append("\(viewModel.totalTodayLogged.formattedColon) today")
        }

        guard let folder else { return }
        // Signed out, or nothing loaded yet: the menu bar has no text
        // either.
        guard !text.isEmpty else { return remove() }
        let payload = Payload(alert: lastAlert, bundleId: Bundle.main.bundleIdentifier, text: text,
                              detail: detail.joined(separator: " · "),
                              live: .init(on: viewModel.trackingProject != nil,
                                          startedAt: viewModel.trackingEntry?.timerStartedAt?.timeIntervalSince1970.rounded()),
                              symbol: symbol, actions: actions, ttl: ttl)
        // Sorted, so the same readout is the same bytes: without it the keys come out in a
        // different order from one encode to the next, and every call looks like a change.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(payload) else { return }
        guard data != lastWritten || lastWriteDate < now.addingTimeInterval(-ttl / 3) else { return }
        // Recorded even if the write fails, so a folder that can't be
        // written to is retried (and logged) at the refresh pace, not
        // on every call.
        lastWritten = data
        lastWriteDate = now
        do {
            try data.write(to: folder.appending(path: fileName), options: .atomic)
        } catch {
            LogStore.shared.log("Couldn't publish to Notchbar: \(error.localizedDescription)", category: .warning)
        }
    }

    /// On quit, so Notchbar falls back to reading the menu bar item
    /// straight away.
    static func remove() {
        lastWritten = nil
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: fileName))
    }
}
