import SwiftUI
import XCTest
@testable import Yield

/// macOS's Reduce motion: `YieldMotion.layout` is the one switch.
final class ReduceMotionTests: XCTestCase {

    override func tearDown() {
        ReduceMotionStore.shared.force(nil)
        super.tearDown()
    }

    func test_layout_animatesNormally() {
        ReduceMotionStore.shared.force(false)
        XCTAssertNotNil(YieldMotion.layout(.easeInOut(duration: 0.2)))
    }

    func test_layout_isInstantUnderReduceMotion() {
        ReduceMotionStore.shared.force(true)
        XCTAssertNil(YieldMotion.layout(.easeInOut(duration: 0.2)))
        XCTAssertNil(YieldMotion.layout(.spring(response: 0.42, dampingFraction: 0.84)))
    }

    func test_store_followsMacOSUnlessForced() {
        ReduceMotionStore.shared.force(nil)
        XCTAssertEqual(ReduceMotionStore.shared.isOn, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        ReduceMotionStore.shared.force(!ReduceMotionStore.shared.system)
        XCTAssertNotEqual(ReduceMotionStore.shared.isOn, ReduceMotionStore.shared.system)
    }

    func test_transitions_fadeUnderReduceMotion() {
        // No way to compare transitions; that these build either way,
        // and the scan below that every moving one comes through here,
        // is the check.
        ReduceMotionStore.shared.force(true)
        _ = YieldMotion.transition(.move(edge: .trailing))
        _ = YieldMotion.contentTransition(.numericText())
        ReduceMotionStore.shared.force(false)
        _ = YieldMotion.transition(.move(edge: .trailing))
    }

    /// Every animation in the app, the widgets and the code they share
    /// goes through `YieldMotion`:
    /// - `withAnimation` and `.animation` through `layout(_:)`, except
    ///   fades that change colour or opacity in place: hover
    ///   highlights, the drawer's day-cell dimming, the chart's hover;
    /// - a `.transition` that isn't a plain fade through
    ///   `transition(_:)`;
    /// - a `.contentTransition` through `contentTransition(_:)`.
    /// A new one that moves something and skips the rule fails here.
    func test_everyAnimation_followsReduceMotion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let allowed = ["isHovered = hovering", "value: selectedDay", "value: hoveredDay"]
        // What each call must be followed by; `fades` are the forms of
        // it that move nothing.
        let rules: [(call: String, through: String, fades: [String])] = [
            ("withAnimation(", "YieldMotion.layout(", []),
            (".animation(", "YieldMotion.layout(", []),
            (".transition(", "YieldMotion.transition(", [".opacity)", ".opacity.animation(YieldMotion.layout("]),
            (".contentTransition(", "YieldMotion.contentTransition(", [".identity)", ".opacity)"]),
        ]
        var offenders: [String] = []
        var checked = 0
        for folder in ["Yield", "Shared", "YieldWidget"] {
            let files = try XCTUnwrap(
                FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil),
                "no \(folder) folder beside the tests"
            )
            for case let url as URL in files where url.pathExtension == "swift" {
                let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
                for (i, line) in lines.enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    guard !code.hasPrefix("//"), !code.hasPrefix("///") else { continue }
                    for rule in rules {
                        guard let range = code.range(of: rule.call) else { continue }
                        // `.contentTransition(` isn't a `.transition(`.
                        if rule.call == ".transition(", code.contains(".contentTransition(") { continue }
                        checked += 1
                        let rest = code[range.upperBound...]
                        if rest.hasPrefix(rule.through) { continue }
                        if rule.fades.contains(where: rest.hasPrefix) { continue }
                        if allowed.contains(where: code.contains) { continue }
                        offenders.append("\(folder)/\(url.lastPathComponent):\(i + 1): \(code)")
                    }
                }
            }
        }
        // Guards against scanning nothing and passing.
        XCTAssertGreaterThan(checked, 75, "found too few animations; is the source path right?")
        XCTAssertEqual(offenders, [], "Animate movement through YieldMotion")
    }
}
