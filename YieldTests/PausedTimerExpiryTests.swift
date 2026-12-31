import XCTest
@testable import Yield

/// When the banner's paused timer is let go without the user doing it:
/// `TimeComparisonViewModel.pausedStateIsStale`, and its use at the end
/// of every refresh.
@MainActor
final class PausedTimerExpiryTests: XCTestCase {

    private var today: String { DateHelpers.dateFormatter.string(from: Date()) }

    private func paused(entryId: Int = 1, day: String? = nil) -> TimeComparisonViewModel.PausedTimerState {
        TimeComparisonViewModel.PausedTimerState(
            clientName: nil,
            projectName: "Project",
            projectCode: nil,
            taskName: "Task",
            entryId: entryId,
            frozenHours: 1.5,
            pausedDay: day ?? today
        )
    }

    private func isStale(_ state: TimeComparisonViewModel.PausedTimerState, running: Int?) -> Bool {
        TimeComparisonViewModel.pausedStateIsStale(state, today: today, runningEntryId: running)
    }

    func test_pausedToday_nothingRunning_isKept() {
        XCTAssertFalse(isStale(paused(), running: nil))
    }

    /// Resume would restart yesterday's entry and log today's work on
    /// yesterday.
    func test_pausedOnAnEarlierDay_isStale() {
        XCTAssertTrue(isStale(paused(day: "2000-01-01"), running: nil))
    }

    /// A timer started in Harvest's web or phone app.
    func test_anotherTimerRunning_isStale() {
        XCTAssertTrue(isStale(paused(entryId: 1), running: 2))
    }

    /// Resume in progress: the paused entry is running again and the
    /// action clears the state itself once its refresh lands.
    func test_thePausedEntryRunning_isKept() {
        XCTAssertFalse(isStale(paused(entryId: 1), running: 1))
    }

    func test_newPauseIsStampedWithToday() {
        let state = TimeComparisonViewModel.PausedTimerState(
            clientName: nil, projectName: "Project", projectCode: nil,
            taskName: "Task", entryId: 1, frozenHours: 0
        )
        XCTAssertEqual(state.pausedDay, today)
    }

    // MARK: - Through a refresh

    private func entry(id: Int, running: Bool) -> HarvestTimeEntry {
        HarvestTimeEntry(
            id: id, hours: 1, spentDate: today, isRunning: running,
            updatedAt: "2026-12-31T00:00:00Z", notes: nil, isLocked: nil,
            approvalStatus: nil, timerStartedAt: nil,
            project: HarvestProjectRef(id: 500 + id, name: "Project \(id)", code: nil),
            client: nil, task: nil,
            taskAssignment: HarvestTaskAssignmentRef(id: 999, task: HarvestTaskRef(id: 100, name: "Task"))
        )
    }

    private func refresh(_ vm: TimeComparisonViewModel, entries: [HarvestTimeEntry]) {
        vm.applyRefreshedData(
            entries: entries, bookedByForecastProject: [:], projectMap: [:],
            clientMap: [:], timeOffBlock: nil, notesByForecastProject: [:]
        )
    }

    func test_refresh_dropsAPauseFromAnEarlierDay() {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(pausedState: paused(day: "2000-01-01"))
        refresh(vm, entries: [entry(id: 1, running: false)])
        XCTAssertNil(vm.pausedState)
    }

    func test_refresh_dropsAPauseWhenAnotherTimerIsRunning() {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(pausedState: paused(entryId: 1))
        refresh(vm, entries: [entry(id: 1, running: false), entry(id: 2, running: true)])
        XCTAssertNil(vm.pausedState)
    }

    func test_refresh_keepsTodaysPause() {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(pausedState: paused(entryId: 1))
        refresh(vm, entries: [entry(id: 1, running: false)])
        XCTAssertEqual(vm.pausedState?.entryId, 1)
    }

    // MARK: - Cancelled requests

    func test_cancellationIsNotAFailure() {
        XCTAssertTrue(TimeComparisonViewModel.isCancellation(CancellationError()))
        XCTAssertTrue(TimeComparisonViewModel.isCancellation(URLError(.cancelled)))
        XCTAssertFalse(TimeComparisonViewModel.isCancellation(URLError(.timedOut)))
        XCTAssertFalse(TimeComparisonViewModel.isCancellation(APIError.serverError(500)))
    }
}
