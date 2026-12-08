import XCTest
@testable import Yield

/// Status marks: each state has its own shape, the widgets' marks
/// follow the same tone rule as their colours, and they're drawn only
/// under macOS's Differentiate without color.
final class StatusMarkTests: XCTestCase {

    override func tearDown() {
        DifferentiateWithoutColorStore.shared.force(nil)
        super.tearDown()
    }

    func test_storeFollowsMacOSUntilForced() {
        let store = DifferentiateWithoutColorStore.shared
        store.force(nil)
        XCTAssertEqual(store.isOn, store.system)
        store.force(!store.system)
        XCTAssertEqual(store.isOn, !store.system)
        store.force(nil)
        XCTAssertEqual(store.isOn, store.system)
    }

    /// A snapshot written before the field existed still decodes, and
    /// reads as "off" in the widget.
    func test_olderSnapshotsDecodeWithoutTheField() throws {
        var snapshot = WidgetSnapshot.placeholder
        snapshot.differentiateWithoutColor = nil
        let data = try JSONEncoder().encode(snapshot)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("differentiateWithoutColor"))
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        XCTAssertNil(decoded.differentiateWithoutColor)
    }

    func test_marksFollowTheTone() {
        XCTAssertEqual(StatusMark(tone: .onPace, isPaused: false), .onPace)
        XCTAssertEqual(StatusMark(tone: .nearLimit, isPaused: false), .nearLimit)
        XCTAssertEqual(StatusMark(tone: .over, isPaused: false), .over)
        XCTAssertEqual(StatusMark(tone: .neutral, isPaused: false), .running)
    }

    /// Paused wins, as it does for the colour (amber whatever the tone).
    func test_pausedWinsOverTheTone() {
        for tone in [BudgetTone.neutral, .onPace, .nearLimit, .over] {
            XCTAssertEqual(StatusMark(tone: tone, isPaused: true), .paused)
        }
    }

    /// The three budget states must differ in silhouette, not just in
    /// the glyph inside — that's what reads at caption size.
    func test_budgetStatesHaveDistinctShapes() {
        func outline(_ mark: StatusMark) -> String {
            let parts = mark.symbolName.split(separator: ".")
            return String(parts[parts.count - 2])  // "circle", "triangle", "diamond"
        }
        let shapes = [StatusMark.onPace, .nearLimit, .over].map(outline)
        XCTAssertEqual(Set(shapes).count, 3, "\(shapes)")
    }

    func test_everyMarkHasASymbolAndALabel() {
        for mark in [StatusMark.onPace, .nearLimit, .over, .paused, .running] {
            XCTAssertNotNil(NSImage(systemSymbolName: mark.symbolName, accessibilityDescription: nil), mark.symbolName)
            XCTAssertFalse(mark.accessibilityLabel.isEmpty)
        }
    }
}
