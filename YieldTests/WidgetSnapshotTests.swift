import AppKit
import SwiftUI
import XCTest
@testable import Yield

final class WidgetSnapshotTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(running: Bool = true) -> WidgetSnapshot {
        var s = WidgetSnapshot.placeholder
        s.todayOtherEntries = 2
        s.weekOtherEntries = 20
        s.timer?.countingFrom = start
        if !running { s.timer = nil }
        return s
    }

    // MARK: - Figures

    func test_runningTimer_countsUpEverywhereItAppears() {
        let s = snapshot()
        let later = start.addingTimeInterval(90 * 60)
        XCTAssertEqual(s.runningHours(at: later), 1.5, accuracy: 0.0001)
        XCTAssertEqual(s.todayHours(at: later), 3.5, accuracy: 0.0001)
        XCTAssertEqual(s.weekHours(at: later), 21.5, accuracy: 0.0001)

        let running = s.projects[0], other = s.projects[1]
        XCTAssertEqual(s.loggedHours(of: running, at: later), running.otherHours + 1.5, accuracy: 0.0001)
        XCTAssertEqual(s.loggedHours(of: other, at: later), other.otherHours)

        let today = s.days.first(where: \.isToday)!, monday = s.days[0]
        XCTAssertEqual(s.hours(on: today, at: later), today.otherHours + 1.5, accuracy: 0.0001)
        XCTAssertEqual(s.hours(on: monday, at: later), monday.otherHours)
    }

    func test_noTimer_figuresStandStill() {
        let s = snapshot(running: false)
        XCTAssertEqual(s.runningHours(at: start), 0)
        XCTAssertEqual(s.todayHours(at: start.addingTimeInterval(3600)), 2)
    }

    func test_weekend_showsOnlyWhenItHasTime() {
        var s = snapshot(running: false)
        XCTAssertEqual(s.visibleDays.map(\.label), ["Mon", "Tue", "Wed", "Thu", "Fri"])
        s.days[5].otherHours = 1
        XCTAssertEqual(s.visibleDays.map(\.label), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat"])
    }

    func test_snapshot_roundTripsThroughJSON() throws {
        let s = snapshot()
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
    }

    // MARK: - Running clock

    func test_turnover_isOnTheClocksHalfMinute() {
        // 0:00 turns to 0:01 at 30s, 0:01 to 0:02 at 90s, and so on.
        XCTAssertEqual(RunningClock.nextTurnover(after: start, start: start), start.addingTimeInterval(30))
        XCTAssertEqual(RunningClock.nextTurnover(after: start.addingTimeInterval(30), start: start),
                       start.addingTimeInterval(90))
        XCTAssertEqual(RunningClock.nextTurnover(after: start.addingTimeInterval(3601), start: start),
                       start.addingTimeInterval(3630))
        // Just before and at a turnover, the figure reads either side of it.
        XCTAssertEqual(RunningClock.hours(at: start.addingTimeInterval(89.9), start: start).formattedColon, "0:01")
        XCTAssertEqual(RunningClock.hours(at: start.addingTimeInterval(90), start: start).formattedColon, "0:02")
    }

    // MARK: - Commands

    func test_command_survivesTheIntentsPayload() throws {
        for command: WidgetCommand in [.pause, .resume, .stop] {
            let intent = WidgetCommandIntent(command)
            let decoded = try JSONDecoder().decode(WidgetCommand.self, from: Data(intent.payload.utf8))
            XCTAssertEqual(decoded, command)
        }
    }

    func test_formattedLeft_matchesThePanel() {
        XCTAssertEqual(3.5.formattedLeft, "3:30 left")
        XCTAssertEqual((-1.5).formattedLeft, "1:30 over")
        XCTAssertEqual((-0.005).formattedLeft, "0:00 left")
        XCTAssertEqual(TimeComparisonViewModel.formatLeft(-1.5), "1:30 over")
    }
}

/// What the app hands the widgets, built from the view model.
@MainActor
final class WidgetPublisherTests: XCTestCase {
    private func entry(id: Int, hours: Double, isRunning: Bool, date: String = "2026-05-06",
                       task: String = "Task") -> TimeEntryInfo {
        TimeEntryInfo(id: id, harvestProjectId: 500, taskId: 100, taskName: task, hours: hours,
                      date: date, isRunning: isRunning, notes: nil, timerStartedAt: nil)
    }

    private func project(
        id: String, booked: Double, logged: Double, tracking: Bool = false,
        entries: [TimeEntryInfo] = [], todayEntryId: Int? = nil, lastTaskId: Int? = 100,
        link: ProjectStatus.HarvestLinkState = .linked
    ) -> ProjectStatus {
        ProjectStatus(
            id: id, clientName: "Client", projectName: id, projectCode: nil,
            bookedHours: booked, loggedHours: logged, todayHours: 0, isTracking: tracking,
            harvestProjectId: 500, todayEntryId: todayEntryId, lastTaskId: lastTaskId,
            timeEntries: entries, forecastNotes: nil, harvestLinkState: link
        )
    }

    func test_projects_runningFirstThenMostLeftThenUnbooked() {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(projectStatuses: [
            project(id: "few-left", booked: 10, logged: 9),
            project(id: "unbooked", booked: 0, logged: 3),
            project(id: "running", booked: 10, logged: 2, tracking: true,
                    entries: [entry(id: 1, hours: 0.5, isRunning: true)]),
            project(id: "many-left", booked: 10, logged: 1),
            project(id: "idle", booked: 0, logged: 0),
        ])
        let s = WidgetPublisher.snapshot(of: vm, theme: .editorial)
        XCTAssertEqual(s.projects.map(\.id), ["running", "many-left", "few-left", "unbooked"])
    }

    func test_runningProject_storesItsOtherHoursAndTheClock() throws {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(projectStatuses: [
            project(id: "running", booked: 10, logged: 2.5, tracking: false,
                    entries: [entry(id: 1, hours: 0.5, isRunning: false)]),
        ])
        vm.optimisticallyStartEntry(1)
        let s = WidgetPublisher.snapshot(of: vm, theme: .system)

        let timer = try XCTUnwrap(s.timer)
        XCTAssertEqual(timer.countingFrom, vm.runningClockStart)
        XCTAssertEqual(s.projects[0].otherHours, 2.0, accuracy: 0.0001)
        XCTAssertEqual(s.theme, "system")
    }

    func test_today_runningFirstThenNewest_onlyToday() throws {
        let today = DateHelpers.dateFormatter.string(from: Date())
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(projectStatuses: [
            project(id: "a", booked: 10, logged: 4, entries: [
                entry(id: 10, hours: 1.25, isRunning: false, date: today, task: "Design"),
                entry(id: 3, hours: 2, isRunning: false, date: "2000-01-03"),
            ]),
            project(id: "b", booked: 0, logged: 2, entries: [
                entry(id: 7, hours: 0.5, isRunning: false, date: today, task: "Build"),
                entry(id: 12, hours: 0.25, isRunning: false, date: today, task: "Review"),
            ]),
        ])
        vm.optimisticallyStartEntry(7)
        let s = WidgetPublisher.snapshot(of: vm, theme: .editorial)

        XCTAssertEqual(s.today.map(\.id), [7, 12, 10], "running first, then newest; yesterday's left out")
        let running = try XCTUnwrap(s.today.first)
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(running.otherHours, 0, "the running entry's time is the clock's")
        XCTAssertEqual(running.taskName, "Build")
        let now = Date()
        XCTAssertEqual(s.hours(of: running, at: now), s.runningHours(at: now))
        XCTAssertEqual(s.today[2].otherHours, 1.25, accuracy: 0.0001)
    }
}

/// Renders every widget size in both themes and appearances, for
/// looking at. Opt-in, like the theme snapshots: set
/// `YIELD_SNAPSHOT_DIR` (via `TEST_RUNNER_YIELD_SNAPSHOT_DIR`).
@MainActor
final class WidgetRenderTests: XCTestCase {
    /// macOS widget sizes, less WidgetKit's default content margins.
    private static let small = CGSize(width: 170, height: 170)
    private static let medium = CGSize(width: 364, height: 170)
    private static let large = CGSize(width: 364, height: 382)
    private static let margin: CGFloat = 16

    func test_renderWidgets() throws {
        guard let dir = ProcessInfo.processInfo.environment["YIELD_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set YIELD_SNAPSHOT_DIR to write widget snapshots")
        }
        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let original = ThemeStore.shared.theme
        // YIELD_SNAPSHOT_DIFFERENTIATE=1: status shapes, as under
        // Differentiate without color.
        DifferentiateWithoutColorStore.shared.force(
            ProcessInfo.processInfo.environment["YIELD_SNAPSHOT_DIFFERENTIATE"] == "1")
        defer {
            ThemeStore.shared.select(original)
            DifferentiateWithoutColorStore.shared.force(nil)
            NSApp.appearance = nil
        }

        let now = Date()
        var running = WidgetSnapshot.placeholder
        running.timer?.countingFrom = now.addingTimeInterval(-(55 * 60 + 10))
        // Today's list, its first entry the timed one: running (time
        // from the clock) or not.
        func today(_ project: String, _ task: String, slot: Int?, running: Bool, hours: Double = 0) -> [WidgetSnapshot.Entry] {
            [WidgetSnapshot.Entry(id: 9, projectName: project, taskName: task, slot: slot,
                                  otherHours: running ? 0 : hours, isRunning: running)]
                + WidgetSnapshot.placeholder.today.dropFirst()
        }
        var paused = running
        paused.timer = nil
        paused.today = today("[02] Website Redesign", "Development", slot: 0, running: false, hours: 0.92)
        paused.todayOtherEntries = 2.92
        paused.paused = .init(projectId: "p1", clientName: "Acme", projectName: "[02] Website Redesign",
                              taskName: "Development", hours: 0.92)
        var idle = paused
        idle.paused = nil
        var empty = idle
        empty.today = []
        empty.todayOtherEntries = 0
        empty.days[2].otherHours = 0
        empty.days[2].segments = []
        var over = running
        over.timer = .init(projectId: "p3", clientName: "Initech", projectName: "[11] Brand Refresh",
                           taskName: "Design", countingFrom: now.addingTimeInterval(-(25 * 60)))
        over.today = today("[11] Brand Refresh", "Design", slot: 1, running: true)
        var unbooked = running
        unbooked.timer = .init(projectId: "p5", clientName: nil, projectName: "Professional Development",
                               taskName: "Learning", countingFrom: now.addingTimeInterval(-(73 * 60)))
        unbooked.today = today("Professional Development", "Learning", slot: 3, running: true)

        let states: [(String, WidgetSnapshot?)] = [("running", running), ("over", over), ("unbooked", unbooked),
                                                   ("paused", paused),
                                                   ("idle", idle), ("empty", empty), ("signedout", nil)]
        for theme in [YieldTheme.editorial, .system] {
            ThemeStore.shared.select(theme)
            for (appearance, scheme, suffix) in [(NSAppearance.Name.darkAqua, ColorScheme.dark, "dark"),
                                                 (.aqua, .light, "light")] {
                NSApp.appearance = NSAppearance(named: appearance)
                for (name, snapshot) in states {
                    let tag = "\(theme.rawValue)-\(name)-\(suffix)"
                    try write(TimerWidgetView(snapshot: snapshot, date: now), Self.small, scheme,
                              outDir.appendingPathComponent("widget-small-\(tag).png"), snapshot: snapshot, date: now)
                    try write(WeekWidgetView(snapshot: snapshot, date: now, size: .medium), Self.medium, scheme,
                              outDir.appendingPathComponent("widget-medium-\(tag).png"), snapshot: snapshot, date: now)
                    try write(WeekWidgetView(snapshot: snapshot, date: now, size: .large), Self.large, scheme,
                              outDir.appendingPathComponent("widget-large-\(tag).png"), snapshot: snapshot, date: now)
                }
            }
        }
    }

    private func write<V: View>(_ view: V, _ size: CGSize, _ scheme: ColorScheme, _ url: URL,
                                snapshot: WidgetSnapshot?, date: Date) throws {
        let framed = view
            .padding(Self.margin)
            .frame(width: size.width, height: size.height)
            .background(WidgetBackdrop(snapshot: snapshot, date: date))
            .environment(\.widgetLinksInert, true)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            XCTFail("render failed for \(url.lastPathComponent)"); return
        }
        try png.write(to: url)
    }

    // MARK: - A snapshot the widget can't read

    func test_noFile_isNotASnapshot() {
        guard case .none = WidgetSnapshotStore.state(from: nil) else { return XCTFail() }
    }

    /// Written by another version of Yield. Not "connect Harvest": the
    /// user is signed in.
    func test_undecodableFile_isUnreadable_notSignedOut() {
        guard case .unreadable = WidgetSnapshotStore.state(from: Data(#"{"version": 99}"#.utf8)) else { return XCTFail() }
        guard case .unreadable = WidgetSnapshotStore.state(from: Data("not json".utf8)) else { return XCTFail() }
    }

    func test_goodFile_isASnapshot() throws {
        let data = try JSONEncoder().encode(WidgetSnapshot.placeholder)
        guard case .snapshot = WidgetSnapshotStore.state(from: data) else { return XCTFail() }
    }
}
