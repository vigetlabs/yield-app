import XCTest
@testable import Yield

/// Covers what `NotchbarBridge` leaves in Notchbar's folder: nothing
/// when Notchbar isn't installed, the menu bar readout and who the
/// time is going to when it is, and no file once there's no readout.
///
/// The bridge is pointed at a scratch folder, never the real one.
@MainActor
final class NotchbarBridgeTests: XCTestCase {
    private var realFolder: URL!
    private var realPresents: (() -> Bool)!
    private var folder: URL!
    private var file: URL { folder.appending(path: "yield.json") }

    override func setUp() async throws {
        realFolder = NotchbarBridge.itemsFolder
        realPresents = NotchbarBridge.notchbarPresents
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yield-notchbar-tests-\(UUID().uuidString)/items", directoryHint: .isDirectory)
        NotchbarBridge.itemsFolder = folder
        // Forget what an earlier test wrote.
        NotchbarBridge.remove()
    }

    override func tearDown() async throws {
        NotchbarBridge.remove()
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        NotchbarBridge.itemsFolder = realFolder
        NotchbarBridge.notchbarPresents = realPresents
    }

    // MARK: - Fixtures

    private func installNotchbar() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func entry(isRunning: Bool) -> TimeEntryInfo {
        TimeEntryInfo(
            id: 1, harvestProjectId: 500, taskId: 100, taskName: "Design", hours: 1.0,
            date: DateHelpers.dateFormatter.string(from: Date()), isRunning: isRunning,
            notes: nil, timerStartedAt: nil
        )
    }

    private func project(tracking: Bool) -> ProjectStatus {
        ProjectStatus(
            id: "p1", clientName: "Client", projectName: "Website", projectCode: nil,
            bookedHours: 8, loggedHours: 4, todayHours: 1, isTracking: tracking,
            harvestProjectId: 500, todayEntryId: nil, lastTaskId: nil,
            timeEntries: [entry(isRunning: tracking)], forecastNotes: nil
        )
    }

    /// A view model that has loaded, so the menu bar has text.
    private func loadedVM(tracking: Bool = false) -> TimeComparisonViewModel {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(projectStatuses: [project(tracking: tracking)], lastUpdated: Date())
        return vm
    }

    private func published() throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        return try XCTUnwrap(object as? [String: Any])
    }

    private var fileExists: Bool { FileManager.default.fileExists(atPath: file.path) }

    // MARK: - Notchbar not installed

    func test_withoutNotchbar_leavesNothingBehind() {
        NotchbarBridge.publish(loadedVM(tracking: true))

        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path))
    }

    func test_notchbarInstalledLater_isPickedUp() throws {
        let vm = loadedVM(tracking: true)
        NotchbarBridge.publish(vm)
        try installNotchbar()
        NotchbarBridge.publish(vm)

        XCTAssertTrue(fileExists)
    }

    // MARK: - What's published

    func test_runningTimer_publishesTheReadoutAndWhoItsFor() throws {
        try installNotchbar()
        let vm = loadedVM(tracking: true)
        NotchbarBridge.publish(vm)

        let payload = try published()
        XCTAssertFalse(vm.menuBarLabel.isEmpty)
        XCTAssertEqual(payload["text"] as? String, vm.menuBarLabel)
        XCTAssertEqual(payload["detail"] as? String, "Client — Website · Design")
        XCTAssertEqual(payload["title"] as? String, "Yield")
        XCTAssertEqual(payload["ttl"] as? Double, 300)
        XCTAssertEqual(payload["bundleId"] as? String, Bundle.main.bundleIdentifier)
        XCTAssertEqual(payload["action"] as? String, "yield://open")
        // Beside the notch it shows the menu bar's own label, not a clock Notchbar would tick.
        XCTAssertEqual(payload["live"] as? Bool, true)
    }

    func test_pausedTimer_saysPaused() throws {
        try installNotchbar()
        let vm = loadedVM()
        vm._setStateForTesting(pausedState: .init(
            clientName: "Client", projectName: "Website", projectCode: "02",
            taskName: "Design", entryId: 1, frozenHours: 1
        ))
        NotchbarBridge.publish(vm)

        let name = ProjectStatus.qualifiedName(
            client: "Client", project: ProjectStatus.displayName(code: "02", project: "Website"))
        XCTAssertEqual(try published()["detail"] as? String, "Paused · \(name) · Design")
    }

    func test_noTimer_showsTodaysTotal() throws {
        try installNotchbar()
        let vm = loadedVM()
        NotchbarBridge.publish(vm)

        XCTAssertEqual(try published()["detail"] as? String,
                       "No timer running · \(vm.totalTodayLogged.formattedColon) today")
        XCTAssertEqual(try published()["live"] as? Bool, false)
    }

    // MARK: - Activity

    private func activity() throws -> [[String: Any]] { try published()["activity"] as? [[String: Any]] ?? [] }

    /// Midday, so adding minutes stays in the same day.
    private var noon: Date { Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())! }

    func test_runningTimer_isPublishedAsBackgroundWork() throws {
        try installNotchbar()
        NotchbarBridge.publish(loadedVM(tracking: true), now: noon)

        let entry = try XCTUnwrap(activity().first)
        XCTAssertEqual(entry["state"] as? String, "ambient")
        XCTAssertEqual(entry["kind"] as? String, "track")
        XCTAssertEqual(entry["title"] as? String, "Client — Website")
    }

    func test_noTimer_publishesNoActivity() throws {
        try installNotchbar()
        NotchbarBridge.publish(loadedVM(), now: noon)

        XCTAssertNil(try published()["activity"])
    }

    func test_passingTheDaysTarget_isAnnouncedForAWhile() throws {
        try installNotchbar()
        let vm = loadedVM(tracking: true)
        vm._setStateForTesting(elapsedOffset: vm.dailyHoursTarget - 0.1)
        NotchbarBridge.publish(vm, now: noon)
        XCTAssertFalse(try activity().contains { $0["kind"] as? String == "goal" })

        vm._setStateForTesting(elapsedOffset: vm.dailyHoursTarget)
        NotchbarBridge.publish(vm, now: noon.addingTimeInterval(360))
        let goal = try XCTUnwrap(activity().first { $0["kind"] as? String == "goal" })
        XCTAssertEqual(goal["state"] as? String, "succeeded")

        NotchbarBridge.publish(vm, now: noon.addingTimeInterval(360 + 601))
        XCTAssertFalse(try activity().contains { $0["kind"] as? String == "goal" })
    }

    func test_launchingWithTheHoursAlreadyIn_isNotAnnounced() throws {
        try installNotchbar()
        let vm = loadedVM(tracking: true)
        vm._setStateForTesting(elapsedOffset: vm.dailyHoursTarget + 1)
        NotchbarBridge.publish(vm, now: noon)

        XCTAssertFalse(try activity().contains { $0["kind"] as? String == "goal" })
    }

    // MARK: - No readout

    func test_nothingLoaded_removesTheFile() throws {
        try installNotchbar()
        NotchbarBridge.publish(loadedVM())
        XCTAssertTrue(fileExists)

        // A fresh view model has no `lastUpdated`, as when signed out.
        let empty = TimeComparisonViewModel()
        XCTAssertEqual(empty.menuBarLabel, "")
        NotchbarBridge.publish(empty)

        XCTAssertFalse(fileExists)
    }

    func test_remove_deletesTheFile() throws {
        try installNotchbar()
        NotchbarBridge.publish(loadedVM())
        NotchbarBridge.remove()

        XCTAssertFalse(fileExists)
    }

    // MARK: - How often it writes

    /// Whether a publish wrote, seen by deleting the file first.
    private func writes(_ vm: TimeComparisonViewModel, at date: Date) throws -> Bool {
        try? FileManager.default.removeItem(at: file)
        NotchbarBridge.publish(vm, now: date)
        return fileExists
    }

    func test_unchangedReadout_isRewrittenOnlyToStayInsideTheTTL() throws {
        try installNotchbar()
        let vm = loadedVM()
        let start = Date()
        NotchbarBridge.publish(vm, now: start)

        XCTAssertFalse(try writes(vm, at: start.addingTimeInterval(30)))
        XCTAssertFalse(try writes(vm, at: start.addingTimeInterval(99)))
        // A third of the TTL on, so two more chances before it lapses.
        XCTAssertTrue(try writes(vm, at: start.addingTimeInterval(101)))
        XCTAssertFalse(try writes(vm, at: start.addingTimeInterval(131)))
    }

    func test_changedReadout_isWrittenStraightAway() throws {
        try installNotchbar()
        let start = Date()
        NotchbarBridge.publish(loadedVM(), now: start)

        XCTAssertTrue(try writes(loadedVM(tracking: true), at: start.addingTimeInterval(1)))
        XCTAssertEqual(try published()["detail"] as? String, "Client — Website · Design")
    }

    func test_afterRemove_theSameReadoutIsWrittenAgain() throws {
        try installNotchbar()
        let vm = loadedVM()
        let start = Date()
        NotchbarBridge.publish(vm, now: start)
        NotchbarBridge.remove()
        NotchbarBridge.publish(vm, now: start.addingTimeInterval(1))

        XCTAssertTrue(fileExists)
    }

    // MARK: - Alerts

    private func alert(_ id: String) -> NotchbarBridge.Alert {
        NotchbarBridge.Alert(id: id, text: "Time's up", detail: nil, actions: [])
    }

    func test_announce_isShownWhenTheFileCarriesTheAlert() throws {
        try installNotchbar()
        NotchbarBridge.notchbarPresents = { true }

        XCTAssertTrue(NotchbarBridge.announce(alert("a1"), loadedVM()))

        let written = try XCTUnwrap(try published()["alert"] as? [String: Any])
        XCTAssertEqual(written["id"] as? String, "a1")
    }

    /// The caller skips its own notification on true, so a write that
    /// failed must not count: the alert would be shown nowhere.
    func test_announce_isNotShownWhenTheWriteFails() throws {
        try installNotchbar()
        NotchbarBridge.notchbarPresents = { true }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        XCTAssertFalse(NotchbarBridge.announce(alert("a2"), loadedVM()))
        XCTAssertFalse(fileExists)
    }

    /// Signed out, or nothing loaded: there's no readout, so no file.
    func test_announce_isNotShownWhenThereIsNoReadout() throws {
        try installNotchbar()
        NotchbarBridge.notchbarPresents = { true }

        XCTAssertFalse(NotchbarBridge.announce(alert("a3"), TimeComparisonViewModel()))
    }

    func test_announce_isNotShownWithoutNotchbarPresenting() throws {
        try installNotchbar()
        NotchbarBridge.notchbarPresents = { false }

        XCTAssertFalse(NotchbarBridge.announce(alert("a4"), loadedVM()))
    }
}
