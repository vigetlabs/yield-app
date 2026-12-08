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

    /// Every animation in the app goes through `YieldMotion.layout`,
    /// except fades that change colour or opacity in place: hover
    /// highlights, the drawer's day-cell dimming and the chart's hover.
    /// A new animation that moves something and skips the rule fails
    /// here.
    func test_everyAnimation_followsReduceMotion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let allowed = ["isHovered = hovering", "value: selectedDay", "value: hoveredDay"]
        var offenders: [String] = []
        var checked = 0
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("Yield"), includingPropertiesForKeys: nil)!
        for case let url as URL in files where url.pathExtension == "swift" {
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), !code.hasPrefix("///") else { continue }
                for call in ["withAnimation(", ".animation("] {
                    guard let range = code.range(of: call) else { continue }
                    checked += 1
                    let rest = code[range.upperBound...]
                    if rest.hasPrefix("YieldMotion.layout(") { continue }
                    if allowed.contains(where: code.contains) { continue }
                    offenders.append("\(url.lastPathComponent):\(i + 1): \(code)")
                }
            }
        }
        // Guards against scanning nothing and passing.
        XCTAssertGreaterThan(checked, 60, "found too few animations; is the source path right?")
        XCTAssertEqual(offenders, [], "Animate movement with YieldMotion.layout(_:)")
    }
}
