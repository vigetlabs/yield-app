import AppKit
import SwiftUI
import XCTest
@testable import Yield

/// High contrast: how the setting resolves, that the tokens follow it,
/// and that its palette holds the ratios `YieldColors.HighContrast`
/// promises.
@MainActor
final class ContrastTests: XCTestCase {

    private var originalMode: ContrastMode!
    private var originalTheme: YieldTheme!

    override func setUp() {
        super.setUp()
        originalMode = ContrastStore.shared.mode
        originalTheme = ThemeStore.shared.theme
    }

    override func tearDown() {
        // The test host shares the real app's UserDefaults domain.
        ContrastStore.shared.select(originalMode)
        ThemeStore.shared.select(originalTheme)
        super.tearDown()
    }

    // MARK: - Setting

    func test_defaultFollowsTheSystem() {
        XCTAssertEqual(ContrastMode.default, .system)
    }

    func test_modeResolution() {
        XCTAssertTrue(ContrastMode.system.isHigh(systemIncreaseContrast: true))
        XCTAssertFalse(ContrastMode.system.isHigh(systemIncreaseContrast: false))
        XCTAssertTrue(ContrastMode.high.isHigh(systemIncreaseContrast: false))
        XCTAssertFalse(ContrastMode.standard.isHigh(systemIncreaseContrast: true))
    }

    func test_selectPersists() {
        ContrastStore.shared.select(.high)
        XCTAssertEqual(UserDefaults.standard.string(forKey: DefaultsKey.contrastMode), "high")
        XCTAssertTrue(ContrastStore.shared.isHigh)

        ContrastStore.shared.select(.standard)
        XCTAssertEqual(UserDefaults.standard.string(forKey: DefaultsKey.contrastMode), "standard")
        XCTAssertFalse(ContrastStore.shared.isHigh)
    }

    func test_resetCoversContrast() {
        XCTAssertEqual(PreferencesReset.defaults[DefaultsKey.contrastMode] as? String, "system")
    }

    // MARK: - Tokens

    func test_tokensFollowTheStore() {
        for theme in YieldTheme.allCases {
            ThemeStore.shared.select(theme)
            ContrastStore.shared.select(.standard)
            let standard = resolve(YieldColors.textSecondary, dark: true)
            ContrastStore.shared.select(.high)
            let high = resolve(YieldColors.textSecondary, dark: true)
            XCTAssertNotEqual(standard, high, "\(theme)")
            XCTAssertEqual(high, resolve(YieldColors.HighContrast.textSecondary, dark: true))
        }
    }

    func test_weightsStepUpOnlyInHighContrast() {
        ContrastStore.shared.select(.standard)
        XCTAssertEqual(ContrastStore.shared.weight(Font.Weight.regular), .regular)

        ContrastStore.shared.select(.high)
        XCTAssertEqual(ContrastStore.shared.weight(Font.Weight.regular), .medium)
        XCTAssertEqual(ContrastStore.shared.weight(Font.Weight.medium), .semibold)
        XCTAssertEqual(ContrastStore.shared.weight(Font.Weight.semibold), .bold)
        XCTAssertEqual(ContrastStore.shared.weight(NSFont.Weight.regular), .medium)
    }

    /// The bundled families stop short of some weights; a heavier ask
    /// must land on the heaviest one bundled, never fall back to Regular.
    func test_editorialFallsBackToItsHeaviestWeight() {
        ThemeStore.shared.select(.editorial)
        ContrastStore.shared.select(.high)
        XCTAssertEqual(YieldFonts.nsLabel(10).fontName, "DMSans-Medium")
        XCTAssertEqual(YieldFonts.nsLabel(10, weight: .semibold).fontName, "DMSans-SemiBold")

        ThemeStore.shared.select(.system)
        XCTAssertEqual(YieldFonts.nsLabel(10, weight: .semibold).fontName, "Manrope-Bold")
        XCTAssertEqual(YieldFonts.nsTitle(12).fontName, "Manrope-Bold")
    }

    // MARK: - Ratios

    /// Every theme's background, in each appearance.
    private let backgrounds: [(name: String, color: Color)] = [
        ("Editorial", YieldColors.Editorial.background),
        ("System", YieldColors.System.background),
    ]

    func test_highContrastTextHoldsAAA() {
        let text: [(String, Color)] = [
            ("textPrimary", YieldColors.HighContrast.textPrimary),
            ("textSecondary", YieldColors.HighContrast.textSecondary),
            ("greenAccent", YieldColors.HighContrast.greenAccent),
            ("yellowAccent", YieldColors.HighContrast.yellowAccent),
            ("over", YieldColors.HighContrast.over),
            ("prospective", YieldColors.HighContrast.prospective),
            ("unbooked", YieldColors.HighContrast.unbooked),
            ("controlAccent", YieldColors.HighContrast.controlAccent),
        ]
        for dark in [false, true] {
            for background in backgrounds {
                let bg = resolve(background.color, dark: dark)
                for (name, color) in text {
                    let ratio = contrast(resolve(color, dark: dark), bg)
                    XCTAssertGreaterThanOrEqual(ratio, 7, "\(name) on \(background.name) \(dark ? "dark" : "light"): \(ratio)")
                }
            }
        }
    }

    func test_highContrastHairlinesHoldThreeToOne() {
        for dark in [false, true] {
            for background in backgrounds {
                let bg = resolve(background.color, dark: dark)
                for (name, color) in [("border", YieldColors.HighContrast.border),
                                      ("buttonBorder", YieldColors.HighContrast.buttonBorder)] {
                    let ratio = contrast(resolve(color, dark: dark), bg)
                    XCTAssertGreaterThanOrEqual(ratio, 3, "\(name) on \(background.name) \(dark ? "dark" : "light"): \(ratio)")
                }
            }
        }
    }

    func test_filledButtonLabelHoldsAAA() {
        for dark in [false, true] {
            let ratio = contrast(resolve(YieldColors.HighContrast.onControlFill, dark: dark),
                                 resolve(YieldColors.HighContrast.controlFill, dark: dark))
            XCTAssertGreaterThanOrEqual(ratio, 7, "\(dark ? "dark" : "light"): \(ratio)")
        }
    }

    // MARK: - Helpers

    private struct RGB: Equatable {
        var r, g, b: Double
    }

    /// The colour as drawn in light or dark, in sRGB. Opaque colours
    /// only — the ratios above are all for solid ones.
    private func resolve(_ color: Color, dark: Bool) -> RGB {
        var rgb = RGB(r: 0, g: 0, b: 0)
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let ns = NSColor(color).usingColorSpace(.sRGB)!
            rgb = RGB(r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent))
        }
        return rgb
    }

    private func contrast(_ a: RGB, _ b: RGB) -> Double {
        func luminance(_ c: RGB) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
