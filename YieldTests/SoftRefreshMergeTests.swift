import XCTest
@testable import Yield

/// `TimeComparisonViewModel.mergeSoftRefresh`: how the 30-second
/// refresh folds today's entries and the running entry into the cached
/// week. The cases that matter are timers left running past midnight,
/// which keep yesterday's date and so never appear in today's fetch.
@MainActor
final class SoftRefreshMergeTests: XCTestCase {

    private let today = "2026-12-31"
    private let yesterday = "2026-12-30"

    private func entry(_ id: Int, hours: Double, date: String, running: Bool = false) -> HarvestTimeEntry {
        HarvestTimeEntry(
            id: id,
            hours: hours,
            spentDate: date,
            isRunning: running,
            updatedAt: "2026-12-31T00:00:00Z",
            notes: nil,
            isLocked: nil,
            approvalStatus: nil,
            timerStartedAt: nil,
            project: HarvestProjectRef(id: 500, name: "Project", code: nil),
            client: nil,
            task: nil,
            taskAssignment: HarvestTaskAssignmentRef(id: 999, task: HarvestTaskRef(id: 100, name: "Task"))
        )
    }

    private func merge(
        cached: [HarvestTimeEntry],
        today fetchedToday: [HarvestTimeEntry] = [],
        running: [HarvestTimeEntry]?
    ) -> (entries: [HarvestTimeEntry], needsFullRefresh: Bool) {
        TimeComparisonViewModel.mergeSoftRefresh(
            cached: cached, fetchedToday: fetchedToday, fetchedRunning: running, today: today
        )
    }

    func test_todaysSliceIsReplaced_earlierDaysKept() {
        let result = merge(
            cached: [entry(1, hours: 2, date: yesterday), entry(2, hours: 1, date: today)],
            today: [entry(2, hours: 1.5, date: today), entry(3, hours: 0.25, date: today)],
            running: []
        )
        XCTAssertEqual(result.entries.map(\.id), [1, 2, 3])
        XCTAssertEqual(result.entries.first { $0.id == 2 }?.hours, 1.5)
        XCTAssertFalse(result.needsFullRefresh)
    }

    /// The cached copy's hours date from the last hard refresh; the
    /// running fetch has the current figure.
    func test_timerRunningPastMidnight_takesTheFreshCopy() {
        let result = merge(
            cached: [entry(1, hours: 3.0, date: yesterday, running: true)],
            running: [entry(1, hours: 3.5, date: yesterday, running: true)]
        )
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertEqual(result.entries[0].hours, 3.5)
        XCTAssertTrue(result.entries[0].isRunning)
        XCTAssertFalse(result.needsFullRefresh)
    }

    /// Stopped in Harvest's web or phone app: it has left the running
    /// list, and its final hours aren't in today's fetch either.
    func test_timerFromYesterdayStoppedElsewhere_asksForFullRefresh() {
        let result = merge(
            cached: [entry(1, hours: 3.0, date: yesterday, running: true)],
            running: []
        )
        XCTAssertTrue(result.needsFullRefresh)
    }

    func test_yesterdaysEntryRestartedElsewhere_showsAsRunning() {
        let result = merge(
            cached: [entry(1, hours: 3.0, date: yesterday)],
            running: [entry(1, hours: 3.1, date: yesterday, running: true)]
        )
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertTrue(result.entries[0].isRunning)
        XCTAssertFalse(result.needsFullRefresh)
    }

    /// A running entry the cache has never seen (dated before this week,
    /// say) is added.
    func test_unknownRunningEntry_isAdded() {
        let result = merge(
            cached: [entry(1, hours: 2, date: yesterday)],
            running: [entry(9, hours: 0.5, date: "2026-12-20", running: true)]
        )
        XCTAssertEqual(result.entries.map(\.id), [1, 9])
        XCTAssertFalse(result.needsFullRefresh)
    }

    func test_runningEntryDatedToday_isNotDuplicated() {
        let running = entry(2, hours: 0.4, date: today, running: true)
        let result = merge(cached: [], today: [running], running: [running])
        XCTAssertEqual(result.entries.map(\.id), [2])
    }

    /// A failed running fetch says nothing, so it must not read as
    /// "the timer stopped".
    func test_failedRunningFetch_keepsCachedCopies() {
        let result = merge(
            cached: [entry(1, hours: 3.0, date: yesterday, running: true)],
            today: [entry(2, hours: 1, date: today)],
            running: nil
        )
        XCTAssertEqual(result.entries.map(\.id), [1, 2])
        XCTAssertTrue(result.entries[0].isRunning)
        XCTAssertFalse(result.needsFullRefresh)
    }
}
