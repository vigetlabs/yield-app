import XCTest
@testable import Yield

/// `SubmittedDays.locked` — which weekdays get the lock icon now that
/// Harvest can submit a custom range instead of a whole week.
final class SubmittedDaysTests: XCTestCase {

    // Mon 30 Nov – Sun 6 Dec 2026.
    private let week = ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03",
                        "2026-12-04", "2026-12-05", "2026-12-06"]

    private func entry(_ date: String, _ status: String?) -> HarvestTimeEntry {
        HarvestTimeEntry(
            id: Int.random(in: 1...1_000_000), hours: 1, spentDate: date, isRunning: false,
            updatedAt: "2026-12-04T00:00:00Z", notes: nil, isLocked: nil, approvalStatus: status,
            timerStartedAt: nil,
            project: HarvestProjectRef(id: 1, name: "Project", code: nil),
            client: nil, task: nil, taskAssignment: nil
        )
    }

    private func locked(_ entries: [HarvestTimeEntry]) -> [String] {
        SubmittedDays.locked(weekDays: week, entries: entries).sorted()
    }

    func testNothingSubmittedLocksNothing() {
        XCTAssertEqual(locked([]), [])
        XCTAssertEqual(locked([entry(week[0], "unsubmitted"), entry(week[1], nil)]), [])
    }

    /// The reported case: Monday submitted to close out the month, the
    /// rest of the week still open.
    func testSubmittingOnlyMondayLocksOnlyMonday() {
        let entries = [entry(week[0], "submitted"), entry(week[1], "unsubmitted"),
                       entry(week[2], "unsubmitted"), entry(week[3], "unsubmitted")]
        XCTAssertEqual(locked(entries), [week[0]])
    }

    /// Monday submitted first thing Tuesday, before anything else is
    /// logged: Tuesday onward hasn't been submitted, it's just empty.
    func testEmptyWorkdaysAfterTheRangeStayOpen() {
        XCTAssertEqual(locked([entry(week[0], "submitted")]), [week[0]])
    }

    func testWholeWeekSubmittedLocksTheWeekendToo() {
        let entries = (0..<5).map { entry(week[$0], "approved") }
        XCTAssertEqual(locked(entries), week)
    }

    func testEmptyDaysInsideTheRangeAreLocked() {
        let entries = [entry(week[0], "submitted"), entry(week[3], "submitted"),
                       entry(week[4], "unsubmitted")]
        XCTAssertEqual(locked(entries), Array(week[0...3]))
    }

    func testEmptyDaysBeforeTheRangeAreLocked() {
        let entries = [entry(week[2], "submitted"), entry(week[3], "unsubmitted")]
        XCTAssertEqual(locked(entries), Array(week[0...2]))
    }

    func testEmptyDaysBetweenOpenAndSubmittedStayOpen() {
        let entries = [entry(week[0], "unsubmitted"), entry(week[3], "submitted")]
        XCTAssertEqual(locked(entries), [week[3]])
    }

    func testADayWithAnOpenEntryIsNotLocked() {
        let entries = [entry(week[0], "submitted"), entry(week[0], "unsubmitted")]
        XCTAssertEqual(locked(entries), [])
    }
}
