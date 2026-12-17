import Observation
import XCTest
@testable import Yield

/// The closed panel's views must not hear of changes until a window
/// appears, must then hear of each, and the menu bar item must always.
@MainActor
final class PanelUpdateGateTests: XCTestCase {
    private final class Screen { var visible = true }

    @Observable
    final class Model {
        @ObservationIgnored private let _$observationRegistrar: PanelUpdateGate
        var gate: PanelUpdateGate { _$observationRegistrar }
        var count = 0
        var names: [String] = []
        init(gate: PanelUpdateGate) { _$observationRegistrar = gate }
    }

    private final class Counter: @unchecked Sendable { var value = 0 }

    private let screen = Screen()
    private lazy var model = Model(gate: PanelUpdateGate { [screen] in screen.visible })

    private func watch(_ read: () -> Void) -> Counter {
        let counter = Counter()
        withObservationTracking(read) { counter.value += 1 }
        return counter
    }

    func testViewsHearOfChangesWhileVisible() {
        let heard = watch { _ = model.count }
        model.count = 1
        XCTAssertEqual(heard.value, 1)
    }

    func testViewsHearNothingUntilAWindowAppears() {
        screen.visible = false
        let count = watch { _ = model.count }
        let names = watch { _ = model.names }
        model.count = 1
        model.names.append("in place")
        model.gate.deliverPending()
        XCTAssertEqual(count.value, 0)
        XCTAssertEqual(names.value, 0)

        screen.visible = true
        model.gate.deliverPending()
        XCTAssertEqual(count.value, 1)
        XCTAssertEqual(names.value, 1)
    }

    func testAnUnchangedPropertyIsNotDelivered() {
        screen.visible = false
        let names = watch { _ = model.names }
        model.count = 1
        screen.visible = true
        model.gate.deliverPending()
        XCTAssertEqual(names.value, 0)
    }

    func testTheNextVisibleChangeDeliversWhatWasHeld() {
        screen.visible = false
        let names = watch { _ = model.names }
        model.names = ["held"]
        screen.visible = true
        model.count = 1
        XCTAssertEqual(names.value, 1)
    }

    func testLiveReadersHearWhileNothingIsVisible() {
        screen.visible = false
        let set = watch { model.gate.readingLive { _ = model.count } }
        let inPlace = watch { model.gate.readingLive { _ = model.names } }
        model.count = 1
        model.names.append("in place")
        XCTAssertEqual(set.value, 1)
        XCTAssertEqual(inPlace.value, 1)
    }
}
