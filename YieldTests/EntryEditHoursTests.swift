import XCTest
@testable import Yield

/// `NewTimerFormView.hoursToSave`: whether saving an edited entry sends
/// its hours. They go only when the time field was changed, so editing
/// the notes or the task leaves the hours as Harvest has them.
final class EntryEditHoursTests: XCTestCase {

    private func hoursToSave(entered: Double, original: Double) -> Double? {
        NewTimerFormView.hoursToSave(entered: entered, original: original)
    }

    func test_untouchedField_sendsNothing() {
        XCTAssertNil(hoursToSave(entered: 1.5, original: 1.5))
    }

    /// 1.49h shows as 1:29 (1.4833h). Untouched, that must not be
    /// written back over the real figure.
    func test_untouchedField_doesNotWriteBackTheRoundedDisplay() {
        XCTAssertNil(hoursToSave(entered: 1.0 + 29.0 / 60, original: 1.49))
    }

    func test_changedField_sendsWhatWasEntered() {
        XCTAssertEqual(hoursToSave(entered: 2.0, original: 1.5), 2.0)
        XCTAssertEqual(hoursToSave(entered: 0.25, original: 1.5), 0.25)
    }

    func test_aOneMinuteChange_counts() {
        let entered = 1.5 + 1.0 / 60
        XCTAssertEqual(hoursToSave(entered: entered, original: 1.5) ?? 0, entered, accuracy: 0.0001)
    }

    /// A cleared field reads as 0:00 and has always meant "keep".
    func test_emptyField_sendsNothing() {
        XCTAssertNil(hoursToSave(entered: 0, original: 1.5))
    }

    // MARK: - A form left open overnight

    /// Still on "today" as of yesterday: move it to today.
    func test_formStillOnYesterdaysToday_isReset() {
        XCTAssertTrue(NewTimerFormView.staleSpentDateNeedsReset(spentDay: "2026-12-30", formDay: "2026-12-30", today: "2026-12-31"))
    }

    func test_sameDay_isLeftAlone() {
        XCTAssertFalse(NewTimerFormView.staleSpentDateNeedsReset(spentDay: "2026-12-31", formDay: "2026-12-31", today: "2026-12-31"))
    }

    /// A day the user picked themselves stays picked.
    func test_aChosenDay_isLeftAlone() {
        XCTAssertFalse(NewTimerFormView.staleSpentDateNeedsReset(spentDay: "2026-12-28", formDay: "2026-12-30", today: "2026-12-31"))
    }
}
