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
    /// The id of the alert in the file as it now stands on disk.
    private static var alertOnDisk: String?

    /// Whether Notchbar is running with a notch to draw on: it keeps a marker file beside its
    /// items folder while it can show alerts. A variable so tests can answer for it.
    static var notchbarPresents: () -> Bool = {
        let marker = itemsFolder.deletingLastPathComponent().appending(path: "presenting")
        return FileManager.default.fileExists(atPath: marker.path)
            && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.jeremyfields.Notchbar").isEmpty
    }

    /// Hands an alert to Notchbar. True when Notchbar will show it, so the caller can skip its own
    /// notification; false (Notchbar missing, quit, or without a notch) means announce it yourself.
    static func announce(_ alert: Alert, _ viewModel: TimeComparisonViewModel) -> Bool {
        guard folder != nil, notchbarPresents() else { return false }
        let previous = lastAlert
        lastAlert = alert
        publish(viewModel)
        // True only if the file on disk carries this alert. It used to
        // be "something was encoded", which was also so when the write
        // failed or there was no readout to publish: the caller then
        // skipped its own notification, and the alert was shown nowhere.
        guard alertOnDisk == alert.id else {
            // The caller announces it now. Don't hand it to Notchbar as
            // well when a later write goes through.
            lastAlert = previous
            return false
        }
        return true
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
        /// Shown beside the notch only while a timer runs, as the menu bar's own label: whatever
        /// the label setting in Display shows, updated once a minute, not a clock ticking seconds.
        var live: Bool
        /// An SF Symbol Notchbar draws in place of the app icon.
        var symbol: String
        /// Buttons on the Notchbar card.
        var actions: [Button] = []

        struct Button: Encodable {
            var title: String
            var url: String
        }
        var ttl: TimeInterval
        /// What's going on, beyond the readout. Not shown in the notch.
        var activity: [Activity]?

        struct Activity: Encodable {
            var id: String
            /// `ambient` while a timer runs, `succeeded` when the day's hours are reached.
            var state: String
            var kind: String
            var title: String
            var url = WidgetLink.open.absoluteString
        }
    }

    /// The last reading of today's hours, to notice the target being passed.
    private static var lastReading: (day: Date, reached: Bool)?
    /// When today's target was passed. Announced for a while, so Notchbar is sure to see it.
    private static var goalReached: Date?
    private static let goalShownFor: TimeInterval = 600

    /// Notes the day's target being passed: only when seen under it earlier the same day, so a launch
    /// with the hours already in says nothing.
    private static func noteGoal(hours: Double, target: Double, now: Date) {
        let day = Calendar.current.startOfDay(for: now), reached = hours >= target
        if reached, let lastReading, lastReading.day == day, !lastReading.reached { goalReached = now }
        lastReading = (day, reached)
    }

    private static func activity(tracking: String?, now: Date) -> [Payload.Activity]? {
        var list: [Payload.Activity] = []
        if let tracking { list.append(.init(id: "tracking", state: "ambient", kind: "track", title: tracking)) }
        if let goalReached, now.timeIntervalSince(goalReached) < goalShownFor {
            // One id a day, so correcting an entry and passing the target again isn't celebrated twice.
            let day = DateHelpers.dateFormatter.string(from: goalReached)
            list.append(.init(id: "goal-\(day)", state: "succeeded", kind: "goal", title: "Today's hours are in"))
        }
        return list.isEmpty ? nil : list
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
        let hoursToday = viewModel.hoursToday, target = viewModel.dailyHoursTarget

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
        noteGoal(hours: hoursToday, target: target, now: now)
        let payload = Payload(alert: lastAlert, bundleId: Bundle.main.bundleIdentifier, text: text,
                              detail: detail.joined(separator: " · "),
                              live: viewModel.trackingProject != nil,
                              symbol: symbol, actions: actions, ttl: ttl,
                              activity: activity(tracking: viewModel.trackingProject?.qualifiedName, now: now))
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
            alertOnDisk = payload.alert?.id
        } catch {
            LogStore.shared.log("Couldn't publish to Notchbar: \(error.localizedDescription)", category: .warning)
        }
    }

    /// On quit, so Notchbar falls back to reading the menu bar item
    /// straight away.
    static func remove() {
        lastWritten = nil
        alertOnDisk = nil
        lastReading = nil
        goalReached = nil
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: fileName))
    }
}
