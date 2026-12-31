import XCTest
@testable import Yield

/// The idle alert's Move Time form starts its time field at the idle
/// stretch and lets the user change it. `PendingIdleMove` turns what the
/// field holds into the amount moved and what the source keeps.
final class IdleMoveAmountTests: XCTestCase {

    /// A timer holding 2h of work followed by a 45-minute idle stretch.
    private func move(idleHours: Double = 0.75, sourceAdjustedHours: Double = 2.0) -> TimeComparisonViewModel.PendingIdleMove {
        TimeComparisonViewModel.PendingIdleMove(
            sourceEntryId: 1,
            sourceAdjustedHours: sourceAdjustedHours,
            idleHours: idleHours,
            sourceProjectName: "Project"
        )
    }

    func test_untouchedField_movesTheIdleStretch() {
        let move = move()
        let hours = move.hoursToMove(entered: 0.75)
        XCTAssertEqual(hours, 0.75, accuracy: 0.0001)
        XCTAssertEqual(move.sourceHours(afterMoving: hours), 2.0, accuracy: 0.0001)
    }

    /// The field shows whole minutes. Left alone, it stands for the
    /// exact stretch, so the source lands on its pre-idle hours.
    func test_untouchedField_usesTheExactStretchNotTheRoundedOne() {
        let idle = 44.6 / 60          // shown as 0:45
        let move = move(idleHours: idle)
        let hours = move.hoursToMove(entered: 0.75)
        XCTAssertEqual(hours, idle, accuracy: 0.000001)
        XCTAssertEqual(move.sourceHours(afterMoving: hours), 2.0, accuracy: 0.000001)
    }

    /// The reported bug: 45 minutes idle, field changed to 0:20, and all
    /// 45 moved anyway.
    func test_smallerAmount_movesOnlyThat_andSourceKeepsTheRest() {
        let move = move()
        let hours = move.hoursToMove(entered: 20.0 / 60)
        XCTAssertEqual(hours, 20.0 / 60, accuracy: 0.0001)
        XCTAssertEqual(move.sourceHours(afterMoving: hours), 2.0 + 25.0 / 60, accuracy: 0.0001)
    }

    func test_largerAmount_takesFromTheTimeBeforeTheIdleStretch() {
        let move = move()
        let hours = move.hoursToMove(entered: 1.25)
        XCTAssertEqual(hours, 1.25, accuracy: 0.0001)
        XCTAssertEqual(move.sourceHours(afterMoving: hours), 1.5, accuracy: 0.0001)
    }

    func test_amountIsCappedAtWhatTheSourceHolds() {
        let move = move()
        XCTAssertEqual(move.availableHours, 2.75, accuracy: 0.0001)
        let hours = move.hoursToMove(entered: 10)
        XCTAssertEqual(hours, 2.75, accuracy: 0.0001)
        XCTAssertEqual(move.sourceHours(afterMoving: hours), 0, accuracy: 0.0001)
    }

    func test_timeIsConserved() {
        let move = move(idleHours: 0.6, sourceAdjustedHours: 1.3)
        for entered in [0.1, 0.5, 0.6, 1.0, 1.9] {
            let hours = move.hoursToMove(entered: entered)
            XCTAssertEqual(hours + move.sourceHours(afterMoving: hours), move.availableHours, accuracy: 0.0001)
        }
    }

    // MARK: - Where the idle stretch starts

    /// 2h on the entry at the last refresh, 30 minutes idle.
    func test_idleStart_isTheTotalLessTheIdleStretch() {
        let hours = TimeComparisonViewModel.hoursAtIdleStart(entryHours: 2.0, elapsedOffset: 0, idleSeconds: 1800)
        XCTAssertEqual(hours, 1.5, accuracy: 0.0001)
    }

    /// The entry's hours date from the last refresh. Ten minutes on the
    /// local clock since then are real work too, and removing idle time
    /// must not take them.
    func test_idleStart_countsTimeSinceTheLastRefresh() {
        let hours = TimeComparisonViewModel.hoursAtIdleStart(entryHours: 2.0, elapsedOffset: 10.0 / 60, idleSeconds: 1800)
        XCTAssertEqual(hours, 2.0 + 10.0 / 60 - 0.5, accuracy: 0.0001)
    }

    func test_idleStart_neverGoesBelowZero() {
        let hours = TimeComparisonViewModel.hoursAtIdleStart(entryHours: 0.1, elapsedOffset: 0, idleSeconds: 3600)
        XCTAssertEqual(hours, 0)
    }
}
