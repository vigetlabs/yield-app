import AppKit
import XCTest
@testable import Yield

/// The text size setting: its steps, that every font is scaled by it
/// exactly once, and that the boxes holding text grow with it.
@MainActor
final class TextSizeTests: XCTestCase {

    private var originalSize: TextSize!
    private var originalTheme: YieldTheme!
    private var originalContrast: ContrastMode!

    override func setUp() {
        super.setUp()
        originalSize = TextSizeStore.shared.size
        originalTheme = ThemeStore.shared.theme
        originalContrast = ContrastStore.shared.mode
        // Weights don't affect size, but pin them so font names are stable.
        ContrastStore.shared.select(.standard)
    }

    override func tearDown() {
        // The test host shares the real app's UserDefaults domain.
        TextSizeStore.shared.select(originalSize)
        ThemeStore.shared.select(originalTheme)
        ContrastStore.shared.select(originalContrast)
        super.tearDown()
    }

    func test_defaultIsStandard() {
        XCTAssertEqual(TextSize.default, .standard)
        XCTAssertEqual(PreferencesReset.defaults[DefaultsKey.textSize] as? String, "standard")
    }

    func test_selectPersists() {
        TextSizeStore.shared.select(.larger)
        XCTAssertEqual(UserDefaults.standard.string(forKey: DefaultsKey.textSize), "larger")
        TextSizeStore.shared.select(.standard)
        XCTAssertEqual(UserDefaults.standard.string(forKey: DefaultsKey.textSize), "standard")
    }

    func test_scalingRoundsToHalfPoints() {
        XCTAssertEqual(TextSize.standard.scaled(9), 9)
        XCTAssertEqual(TextSize.large.scaled(10), 11.5)
        XCTAssertEqual(TextSize.larger.scaled(10), 13)
        XCTAssertEqual(TextSize.larger.scaled(11), 14.5)
    }

    func test_stepsGrow() {
        let steps = TextSize.allCases
        for (smaller, bigger) in zip(steps, steps.dropFirst()) {
            XCTAssertLessThan(smaller.factor, bigger.factor)
            XCTAssertLessThan(smaller.panelWidth, bigger.panelWidth)
        }
        XCTAssertEqual(TextSize.standard.panelWidth, 540, "the default panel keeps its width")
    }

    /// Editorial's family functions and System's Manrope path each
    /// scale once. A double scale would put 10pt at 16.9pt.
    func test_fontsScaleExactlyOnce() {
        TextSizeStore.shared.select(.larger)

        ThemeStore.shared.select(.editorial)
        XCTAssertEqual(YieldFonts.nsLabel(10).pointSize, 13)
        XCTAssertEqual(YieldFonts.nsTitle(14).pointSize, 18)

        // System lifts 10pt to its 11pt floor first, then scales.
        ThemeStore.shared.select(.system)
        XCTAssertEqual(YieldFonts.nsLabel(10).pointSize, 14.5)
        XCTAssertEqual(YieldFonts.nsTitle(14).pointSize, 18)
    }

    func test_standardLeavesEveryFontAlone() {
        TextSizeStore.shared.select(.standard)
        ThemeStore.shared.select(.editorial)
        XCTAssertEqual(YieldFonts.nsLabel(10).pointSize, 10)
        ThemeStore.shared.select(.system)
        XCTAssertEqual(YieldFonts.nsLabel(10).pointSize, 11)
    }

    func test_textHoldingDimensionsGrow() {
        for theme in YieldTheme.allCases {
            ThemeStore.shared.select(theme)
            TextSizeStore.shared.select(.standard)
            let row = YieldDimensions.projectRowHeight
            let button = YieldDimensions.buttonHeight
            let control = YieldDimensions.controlHeight
            let width = YieldDimensions.panelWidth

            TextSizeStore.shared.select(.larger)
            XCTAssertGreaterThan(YieldDimensions.projectRowHeight, row, "\(theme)")
            XCTAssertGreaterThan(YieldDimensions.buttonHeight, button, "\(theme)")
            XCTAssertGreaterThan(YieldDimensions.controlHeight, control, "\(theme)")
            XCTAssertGreaterThan(YieldDimensions.panelWidth, width, "\(theme)")
        }
    }
}
