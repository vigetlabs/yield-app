import XCTest
@testable import Yield

/// `TimeInputView.parse` runs on every keystroke in the new-timer
/// form's time field, so it has to survive whatever is typed or pasted.
final class TimeInputParseTests: XCTestCase {

    private func assertParses(
        _ raw: String, _ hours: Int, _ minutes: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let parsed = TimeInputView.parse(raw)
        XCTAssertEqual(parsed?.0, hours, "hours of \"\(raw)\"", file: file, line: line)
        XCTAssertEqual(parsed?.1, minutes, "minutes of \"\(raw)\"", file: file, line: line)
    }

    func test_colonForm() {
        assertParses("1:30", 1, 30)
        assertParses(":45", 0, 45)
        assertParses("2:", 2, 0)
    }

    /// Minutes past 59 used to be cut to 59, logging less than was typed.
    func test_minutesOver59_carryIntoHours() {
        assertParses("1:75", 2, 15)
        assertParses("0:90", 1, 30)
        assertParses(":60", 1, 0)
        assertParses("1:59", 1, 59)
    }

    func test_colonForm_isCappedAt99_59() {
        assertParses("99:59", 99, 59)
        assertParses("100:30", 99, 59)
        assertParses("99:75", 99, 59)
        assertParses("5:999999999", 99, 59)
    }

    func test_decimalForm() {
        assertParses("1.5", 1, 30)
        assertParses("1,5", 1, 30)
        assertParses(".5", 0, 30)
        assertParses("2", 2, 0)
        assertParses("", 0, 0)
    }

    func test_rejectsNegativeAndNonsense() {
        XCTAssertNil(TimeInputView.parse("-1"))
        XCTAssertNil(TimeInputView.parse("abc"))
        XCTAssertNil(TimeInputView.parse("1:-5"))
    }

    /// `Double("inf")` and `Double("nan")` both parse, and converting
    /// either to an Int traps.
    func test_nonFiniteIsRejectedNotACrash() {
        XCTAssertNil(TimeInputView.parse("inf"))
        XCTAssertNil(TimeInputView.parse("infinity"))
        XCTAssertNil(TimeInputView.parse("nan"))
    }

    /// Past the 99-hour cap a decimal comes out as 99:00, however large:
    /// a number too big for an Int used to trap on conversion.
    func test_hugeDecimalClampsToCap() {
        assertParses("150", 99, 0)
        assertParses("1e19", 99, 0)
        assertParses("99999999999999999999999999", 99, 0)
        assertParses("99.99", 99, 59)
    }
}
