import Foundation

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

    private struct Payload: Encodable {
        var bundleId: String?
        var title = "Yield"
        var text: String
        var detail: String
        var ttl: TimeInterval
    }

    /// Where Notchbar looks for items. A variable so tests can point
    /// it at a scratch folder instead of the real one.
    static var itemsFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Notchbar/items", directoryHint: .isDirectory)

    /// Notchbar's folder, or nil when Notchbar isn't installed. We
    /// never create it: without Notchbar this app should leave nothing
    /// behind. Checked on every publish, so installing Notchbar later
    /// just works.
    private static var folder: URL? {
        let url = itemsFolder
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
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
        if let tracking = viewModel.trackingProject {
            detail.append(tracking.qualifiedName)
            if let entry = viewModel.trackingEntry { detail.append(entry.taskName) }
        } else if let paused = viewModel.pausedState {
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
        let payload = Payload(bundleId: Bundle.main.bundleIdentifier, text: text,
                              detail: detail.joined(separator: " · "), ttl: ttl)
        guard let data = try? JSONEncoder().encode(payload) else { return }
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
