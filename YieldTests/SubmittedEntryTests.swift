import XCTest
@testable import Yield

/// Time Harvest has submitted can't be changed: the view model marks
/// those entries locked and refuses to edit, delete, move or restart them.
@MainActor
final class SubmittedEntryTests: XCTestCase {

    private let today = DateHelpers.dateFormatter.string(from: Date())

    private func entry(id: Int, status: String?) -> HarvestTimeEntry {
        HarvestTimeEntry(
            id: id, hours: 1, spentDate: today, isRunning: false,
            updatedAt: "2026-12-04T00:00:00Z", notes: nil, isLocked: nil, approvalStatus: status,
            timerStartedAt: nil,
            project: HarvestProjectRef(id: 7, name: "Project", code: nil),
            client: HarvestClientRef(id: 1, name: "Client"),
            task: nil,
            taskAssignment: HarvestTaskAssignmentRef(id: 900 + id, task: HarvestTaskRef(id: 100 + id, name: "Task \(id)"))
        )
    }

    private func makeVM(_ entries: [HarvestTimeEntry]) -> TimeComparisonViewModel {
        let vm = TimeComparisonViewModel()
        vm.applyRefreshedData(
            entries: entries,
            bookedByForecastProject: [:], projectMap: [:], clientMap: [:], timeOffBlock: nil, notesByForecastProject: [:]
        )
        return vm
    }

    private func info(_ vm: TimeComparisonViewModel, _ id: Int) -> TimeEntryInfo {
        vm.projectStatuses.flatMap(\.timeEntries).first { $0.id == id }!
    }

    func testSubmittedAndApprovedEntriesAreLocked() {
        let vm = makeVM([entry(id: 1, status: "submitted"), entry(id: 2, status: "approved"),
                         entry(id: 3, status: "unsubmitted"), entry(id: 4, status: nil)])
        XCTAssertTrue(info(vm, 1).isLocked)
        XCTAssertTrue(info(vm, 2).isLocked)
        XCTAssertFalse(info(vm, 3).isLocked)
        XCTAssertFalse(info(vm, 4).isLocked)
        XCTAssertTrue(vm.isEntryLocked(1))
        XCTAssertFalse(vm.isEntryLocked(3))
    }

    func testSubmittedDayIsLocked() {
        XCTAssertTrue(makeVM([entry(id: 1, status: "submitted")]).isDayLocked(today))
        XCTAssertFalse(makeVM([entry(id: 1, status: "unsubmitted")]).isDayLocked(today))
    }

    func testLockedEntryCannotBeMoved() {
        let vm = makeVM([entry(id: 1, status: "submitted")])
        vm.startTimerMove(from: info(vm, 1))
        XCTAssertNil(vm.pendingTimerMove)
    }

    func testChangingALockedEntryIsRefused() async {
        let locked = [entry(id: 1, status: "submitted")]

        let deleting = makeVM(locked)
        await deleting.deleteTimeEntry(entryId: 1)
        XCTAssertNotNil(deleting.errorMessage)

        let editing = makeVM(locked)
        await editing.updateExistingEntry(entryId: 1, projectId: 7, taskId: 101, hours: 2, notes: "")
        XCTAssertNotNil(editing.errorMessage)

        let restarting = makeVM(locked)
        await restarting.toggleEntryTimer(entryId: 1, isRunning: false)
        XCTAssertNotNil(restarting.errorMessage)
        XCTAssertFalse(info(restarting, 1).isRunning, "no optimistic start on a refused restart")
    }
}
