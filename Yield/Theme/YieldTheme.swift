import AppKit
import Observation
import SwiftUI

/// The app's selectable look. Settings → Display → Theme.
///
/// A theme owns the *typography and metrics* — font families, the
/// sizes behind each preset, row heights, corner radii. The color
/// palette is shared: the greens and ambers are status semantics tuned
/// for WCAG against both appearances, and they read the same under
/// either theme. Light/dark is a separate axis (`AppearanceMode`) and
/// composes with this one, and so does contrast (`ContrastStore`).
///
/// Every token in `DesignTokens.swift` resolves through
/// `ThemeStore.shared.theme`, so a view asks for a role —
/// `YieldFonts.title(14)`, `YieldDimensions.projectRowHeight` —
/// and gets the active theme's answer. Views never name a family.
enum YieldTheme: String, CaseIterable {
    /// The original look: Newsreader serif for titles and project
    /// names, DM Sans for labels, JetBrains Mono for times. Compact.
    case editorial
    /// The alternative look, drawn with the Material-X kit: Manrope
    /// throughout (tabular figures for times), the kit's blue for
    /// controls, its grey tints for surfaces, 8pt buttons, round icon
    /// buttons, a segmented control with a raised selection, and
    /// uppercase tracked overlines and badges. The name is historical —
    /// it began as a system-font theme.
    case system

    /// Single source of truth for the default, referenced by the
    /// AppDelegate's UserDefaults registration and `ThemeStore`'s
    /// fallback. The original look stays the default; the new one is
    /// opt-in.
    static let `default`: YieldTheme = .editorial

    var label: String {
        switch self {
        case .editorial: return "Editorial"
        case .system:    return "System"
        }
    }

    /// Whether the panel is drawn in the Material-X kit's style: round
    /// icon buttons, the blue control colour, raised segmented
    /// controls, tinted bands, flat washes instead of gradients, the
    /// System pages' title bars. This is *style only*. Both themes have
    /// the same features — the grouped list, the day strip's bars, the
    /// always-present timer bar, the chart's hover layer — and Editorial
    /// draws them in its own type, colour and corners.
    var usesKitStyle: Bool { self == .system }

    // MARK: - Size scale

    /// Multiplier applied to sizes passed to the family functions
    /// (`title(_:)`, `label(_:)`, `mono(_:)`) — the ~80 call sites that
    /// pass a literal size rather than using a preset. The presets
    /// below set their sizes explicitly and don't go through this.
    private var scale: CGFloat {
        switch self {
        case .editorial: return 1.0
        // Manrope runs wide and tall for its point size; the kit's own
        // sizes are used as given rather than scaled up.
        case .system:    return 1.0
        }
    }

    /// The size a family function draws at, before the text size
    /// setting. System has a floor of 11pt: the ~80 call sites that
    /// pass a literal were written for Editorial, whose 9pt and 10pt
    /// captions are too small to read comfortably in this theme's
    /// wider type. Deliberately smaller text (the badge's tracked
    /// capitals) asks for Manrope directly.
    private func scaled(_ size: CGFloat) -> CGFloat {
        let size = scale == 1 ? size : (size * scale).rounded()
        return self == .system ? max(size, Self.systemMinimumSize) : size
    }

    /// The text size setting, applied to a size. Every font in the app
    /// passes through here exactly once: Manrope in `manrope(_:_:)`,
    /// the Editorial families in their branches below.
    static func sized(_ size: CGFloat) -> CGFloat {
        TextSizeStore.shared.size.scaled(size)
    }

    static let systemMinimumSize: CGFloat = 11

    // MARK: - Font families (SwiftUI)

    /// Titles: week dates, project names, task names, form fields.
    func title(_ size: CGFloat) -> Font {
        switch self {
        case .editorial: return .custom("Newsreader-Regular", size: Self.sized(size))
        case .system:    return Self.manrope(scaled(size), .semibold)
        }
    }

    /// Labels: client names, descriptions, buttons, settings rows.
    func label(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch self {
        case .editorial:
            let size = Self.sized(size)
            // DM Sans stops at SemiBold; heavier asks get its heaviest.
            switch ContrastStore.shared.weight(weight) {
            case .medium:                         return .custom("DMSans-Medium", size: size)
            case .semibold, .bold, .heavy, .black: return .custom("DMSans-SemiBold", size: size)
            default:                              return .custom("DMSans-Regular", size: size)
            }
        case .system:
            return Self.manrope(scaled(size), weight)
        }
    }

    /// Numbers: times, totals, the timer display.
    func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch self {
        case .editorial:
            let size = Self.sized(size)
            // JetBrains Mono is bundled at Regular and Medium only.
            switch ContrastStore.shared.weight(weight) {
            case .medium, .semibold, .bold, .heavy, .black:
                return .custom("JetBrainsMono-Medium", size: size)
            default:
                return .custom("JetBrainsMono-Regular", size: size)
            }
        case .system:
            return Self.manrope(scaled(size), weight == .regular ? .medium : weight).monospacedDigit()
        }
    }

    // MARK: - Manrope (System theme)

    /// The Material-X kit's typeface. One variable font file is bundled
    /// (`Manrope-Variable.ttf`); its named instances resolve by
    /// PostScript name, so each weight is asked for the same way the
    /// static Editorial fonts are.
    static func manropeName(_ weight: Font.Weight) -> String {
        switch weight {
        case .medium:              return "Manrope-Medium"
        case .semibold:            return "Manrope-SemiBold"
        case .bold:                return "Manrope-Bold"
        case .heavy, .black:       return "Manrope-ExtraBold"
        default:                   return "Manrope-Regular"
        }
    }

    /// Every Manrope font goes through here, so high contrast's
    /// heavier weights reach the presets as well as the family calls.
    static func manrope(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        .custom(manropeName(ContrastStore.shared.weight(weight)), size: sized(size))
    }

    // MARK: - Font families (AppKit)

    /// For the NSPopUpButton and NSAttributedString sites that can't
    /// take a SwiftUI `Font`. Same role mapping as above.
    func nsTitle(_ size: CGFloat) -> NSFont {
        switch self {
        case .editorial:
            let size = Self.sized(size)
            return NSFont(name: "Newsreader-Regular", size: size) ?? .systemFont(ofSize: size)
        case .system:
            let bold = ContrastStore.shared.isHigh
            let size = Self.sized(scaled(size))
            return NSFont(name: bold ? "Manrope-Bold" : "Manrope-SemiBold", size: size)
                ?? .systemFont(ofSize: size, weight: bold ? .bold : .semibold)
        }
    }

    func nsLabel(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let weight = ContrastStore.shared.weight(weight)
        switch self {
        case .editorial:
            let size = Self.sized(size)
            let name: String
            switch weight {
            case .medium:                          name = "DMSans-Medium"
            case .semibold, .bold, .heavy, .black: name = "DMSans-SemiBold"
            default:                               name = "DMSans-Regular"
            }
            return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
        case .system:
            let name: String
            switch weight {
            case .medium:        name = "Manrope-Medium"
            case .semibold:      name = "Manrope-SemiBold"
            case .bold:          name = "Manrope-Bold"
            case .heavy, .black: name = "Manrope-ExtraBold"
            default:             name = "Manrope-Regular"
            }
            let size = Self.sized(scaled(size))
            return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
        }
    }

    // MARK: - Typography presets

    // Each preset names what it's for; the sizes are per theme and
    // deliberate rather than scaled, so the two looks can be tuned
    // independently. Editorial values are the app's original ones.

    /// Week dates, project names.
    var titleMedium: Font {
        switch self {
        case .editorial: return title(14)
        case .system:    return Self.manrope(14, .semibold)
        }
    }

    /// Task names, form fields.
    var titleSmall: Font {
        switch self {
        case .editorial: return title(12)
        case .system:    return Self.manrope(12, .semibold)
        }
    }

    /// Uppercase client names and field labels.
    var labelProject: Font {
        switch self {
        case .editorial: return label(9, weight: .medium)
        case .system:    return Self.manrope(10, .heavy)
        }
    }

    /// Button labels.
    var labelButton: Font {
        switch self {
        case .editorial: return label(10, weight: .semibold)
        case .system:    return Self.manrope(12, .bold)
        }
    }

    /// Task time values.
    var monoXS: Font {
        switch self {
        case .editorial: return mono(10)
        case .system:    return Self.manrope(11, .medium).monospacedDigit()
        }
    }

    /// The running timer display.
    var monoMedium: Font {
        switch self {
        case .editorial: return mono(12, weight: .medium)
        case .system:    return Self.manrope(12.5, .semibold).monospacedDigit()
        }
    }

    // MARK: - Grouped-layout presets

    /// The row's headline number — logged hours.
    var figureLarge: Font {
        switch self {
        case .editorial: return mono(11)
        case .system:    return Self.manrope(15, .bold).monospacedDigit()
        }
    }

    /// "/ 18:00" beside the figure.
    var figureDenominator: Font {
        switch self {
        case .editorial: return mono(11)
        case .system:    return Self.manrope(11.5, .medium).monospacedDigit()
        }
    }

    /// The line under the project name: remaining / over / not linked.
    var rowSubtitle: Font {
        switch self {
        case .editorial: return label(9)
        case .system:    return Self.manrope(11, .medium)
        }
    }

    /// Client name above a group of rows.
    var sectionHeader: Font {
        switch self {
        case .editorial: return label(9, weight: .medium)
        // Medium, not bold: the band behind it does the separating,
        // so the name itself can stay quiet.
        case .system:    return Self.manrope(12, .medium)
        }
    }

    /// The timer banner's elapsed figure — the panel's hero number.
    var heroFigure: Font {
        switch self {
        case .editorial: return mono(20, weight: .medium)
        case .system:    return Self.manrope(24, .semibold).monospacedDigit()
        }
    }


    // MARK: - Corner radii

    var cardRadius: CGFloat        { self == .editorial ? 8 : 12 }
    var buttonRadius: CGFloat      { self == .editorial ? 4 : 8 }
    var dropdownRadius: CGFloat    { self == .editorial ? 6 : 8 }
    var progressBarRadius: CGFloat { 4 }

    // MARK: - Buttons

    // Text buttons (+ Timer, Start Timer, Cancel, Delete…). System's are
    // a touch taller and rest at full opacity; Editorial's rest at 80%
    // and brighten on hover, as they always have.
    var buttonHeight: CGFloat            { Self.sized(self == .editorial ? 22 : 32) }
    var buttonHorizontalPadding: CGFloat { self == .editorial ? 11 : 12 }
    /// High contrast rests every button at full strength.
    var buttonRestingOpacity: Double     { self == .editorial && !ContrastStore.shared.isHigh ? 0.8 : 1.0 }
    /// Corner radius for text buttons and header chips specifically —
    /// not the general `buttonRadius`, which other small controls
    /// share. System takes the kit's 8pt button corner.
    var pillRadius: CGFloat              { self == .editorial ? 4 : 8 }
    /// Icon-only buttons. The kit's are circles (its FAB); Editorial's
    /// share the text buttons' corner.
    var iconButtonRadius: CGFloat        { self == .editorial ? 4 : 16 }
    /// Letter-spacing on button labels: the kit tracks them 5%.
    var buttonLabelTracking: CGFloat     { self == .editorial ? 0 : 0.6 }
    /// Header icon chips (week chevrons, calendar). Editorial's are a
    /// 24×22 rectangle; System's are square so the clip makes a circle.
    var headerIconWidth: CGFloat         { Self.sized(self == .editorial ? 24 : 32) }

    // MARK: - Dimensions

    // Rows use the grouped layout: two lines on each side, so a booked
    // and an unbooked row are the same height.

    // Heights that hold a line of text grow with the text size
    // setting, so a larger size never clips.

    var projectRowHeight: CGFloat           { Self.sized(self == .editorial ? 56 : 58) }
    var progressBarWidth: CGFloat           { self == .editorial ? 104 : 140 }
    var controlHeight: CGFloat              { Self.sized(self == .editorial ? 32 : 34) }
    var inputFieldHeight: CGFloat           { Self.sized(self == .editorial ? 52 : 56) }
}

/// Holds the active theme and persists the choice.
///
/// `@Observable` is what makes the whole token layer live: the
/// `static var` tokens in `DesignTokens.swift` read `theme` here, and
/// Observation records that read for any SwiftUI body that's being
/// evaluated at the time — so every view that uses a token re-renders
/// when the theme changes, without a root-level `.id()` that would
/// reset view state (and kick the user out of the Settings panel they
/// just changed the theme from).
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    private(set) var theme: YieldTheme

    private init() {
        let raw = UserDefaults.yield.string(forKey: DefaultsKey.uiTheme)
            ?? YieldTheme.default.rawValue
        theme = YieldTheme(rawValue: raw) ?? .default
    }

    func select(_ theme: YieldTheme) {
        guard theme != self.theme else { return }
        self.theme = theme
        UserDefaults.yield.set(theme.rawValue, forKey: DefaultsKey.uiTheme)
    }
}

// MARK: - Contrast

/// Settings → Display → Contrast. `system` follows macOS's Increase
/// contrast (Accessibility → Display); the other two override it for
/// Yield alone.
enum ContrastMode: String, CaseIterable {
    case system, high, standard

    static let `default`: ContrastMode = .system

    var label: String {
        switch self {
        case .system:   return "System"
        case .high:     return "High"
        case .standard: return "Standard"
        }
    }

    /// Whether this choice draws high contrast, given macOS's setting.
    func isHigh(systemIncreaseContrast: Bool) -> Bool {
        switch self {
        case .system:   return systemIncreaseContrast
        case .high:     return true
        case .standard: return false
        }
    }
}

/// Whether the app draws in high contrast, and the choice behind it.
///
/// Like `ThemeStore`, it's `@Observable` and read by every colour and
/// font token, so flipping it — from Settings or from macOS's own
/// switch — re-renders every view that uses one. High contrast is an
/// axis of its own: it composes with both themes and both appearances.
@Observable
final class ContrastStore {
    static let shared = ContrastStore()

    private(set) var mode: ContrastMode
    private(set) var systemIncreaseContrast: Bool

    /// The widgets don't decide: the app sends what it drew with in
    /// the snapshot, and the extension takes it as given.
    private var forced: Bool?

    var isHigh: Bool {
        forced ?? mode.isHigh(systemIncreaseContrast: systemIncreaseContrast)
    }

    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        let raw = UserDefaults.yield.string(forKey: DefaultsKey.contrastMode)
            ?? ContrastMode.default.rawValue
        mode = ContrastMode(rawValue: raw) ?? .default
        systemIncreaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let value = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            if value != self.systemIncreaseContrast { self.systemIncreaseContrast = value }
        }
    }

    func select(_ mode: ContrastMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        UserDefaults.yield.set(mode.rawValue, forKey: DefaultsKey.contrastMode)
    }

    /// For the widget extension, which draws what the app tells it to.
    func force(_ isHigh: Bool) {
        guard forced != isHigh else { return }
        forced = isHigh
    }

    /// A step heavier, for high contrast: thin strokes are the first
    /// thing to break up at low vision. Fonts that stop short of the
    /// next weight fall back to their heaviest (see the family maps).
    func weight(_ weight: Font.Weight) -> Font.Weight {
        guard isHigh else { return weight }
        switch weight {
        case .ultraLight, .thin, .light, .regular: return .medium
        case .medium:   return .semibold
        case .semibold: return .bold
        case .bold:     return .heavy
        default:        return weight
        }
    }

    func weight(_ weight: NSFont.Weight) -> NSFont.Weight {
        guard isHigh else { return weight }
        switch weight {
        case .medium:   return .semibold
        case .semibold: return .bold
        case .bold:     return .heavy
        case .heavy, .black: return weight
        default:        return .medium
        }
    }
}

// MARK: - Text size

/// Settings → Display → Text size. macOS has no system text size that
/// reaches a third-party app, so Yield has its own. Fixed steps rather
/// than a slider: the panel's layout is tuned at each one.
enum TextSize: String, CaseIterable {
    case standard, large, larger

    static let `default`: TextSize = .standard

    var label: String {
        switch self {
        case .standard: return "Default"
        case .large:    return "Large"
        case .larger:   return "Larger"
        }
    }

    var factor: CGFloat {
        switch self {
        case .standard: return 1
        case .large:    return 1.15
        case .larger:   return 1.3
        }
    }

    /// `size` at this step, to the half point.
    func scaled(_ size: CGFloat) -> CGFloat {
        self == .standard ? size : (size * factor * 2).rounded() / 2
    }

    /// The panel's width at this step. It grows by less than the text
    /// does: the menu bar panel has to fit beside the screen edge, and
    /// most of a row's growth is in height.
    var panelWidth: CGFloat {
        switch self {
        case .standard: return 540
        case .large:    return 590
        case .larger:   return 640
        }
    }
}

/// The text size, read by every font and by the dimensions that hold
/// text. `@Observable` for the same reason as `ThemeStore`: changing
/// it re-renders every view that read a token.
///
/// The widgets don't scale: WidgetKit fixes their size, and their type
/// is set to fill it. The extension never selects a size, so it stays
/// at the default.
@Observable
final class TextSizeStore {
    static let shared = TextSizeStore()

    private(set) var size: TextSize

    private init() {
        let raw = UserDefaults.yield.string(forKey: DefaultsKey.textSize) ?? TextSize.default.rawValue
        size = TextSize(rawValue: raw) ?? .default
    }

    func select(_ size: TextSize) {
        guard size != self.size else { return }
        self.size = size
        UserDefaults.yield.set(size.rawValue, forKey: DefaultsKey.textSize)
    }
}

// MARK: - Differentiate without color

/// macOS's Reduce motion (Accessibility → Display). While it's on,
/// things change in place: nothing slides, grows, collapses or
/// reorders on screen. Hover fades — colour, not movement — stay.
/// No setting of Yield's own, as with Differentiate without color.
@Observable
final class ReduceMotionStore {
    static let shared = ReduceMotionStore()

    private(set) var system: Bool
    /// Set by tests.
    private var forced: Bool?

    var isOn: Bool { forced ?? system }

    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        system = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let value = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if value != self.system { self.system = value }
        }
    }

    /// Behave as if the setting were `value`; nil follows macOS again.
    func force(_ value: Bool?) {
        guard forced != value else { return }
        forced = value
    }
}

/// The one rule for animation under Reduce motion. Anything that moves
/// — a slide, a drawer opening, a bar filling, a list reordering, the
/// panel changing height — goes through `layout(_:)`, which gives no
/// animation while Reduce motion is on, so the change simply happens.
/// Hover fades don't: they change colour, not place.
enum YieldMotion {
    static func layout(_ animation: Animation) -> Animation? {
        ReduceMotionStore.shared.isOn ? nil : animation
    }

    /// A transition that moves a view in or out (a slide, a scale).
    /// While Reduce motion is on it is a fade: `layout(_:)` already
    /// leaves such a change unanimated, but a view can also come and go
    /// inside one of the exempt hover fades, and would slide then.
    static func transition(_ transition: AnyTransition) -> AnyTransition {
        ReduceMotionStore.shared.isOn ? .opacity : transition
    }

    /// A content transition that moves glyphs (rolling digits). The
    /// text just changes while Reduce motion is on.
    static func contentTransition(_ transition: ContentTransition) -> ContentTransition {
        ReduceMotionStore.shared.isOn ? .identity : transition
    }
}

/// macOS's Differentiate without color (Accessibility → Display).
/// While it's on, status gets a shape beside its colour — the marks
/// and stripes in `StatusMark.swift`. No setting of Yield's own: the
/// person has already said what they need, once, for every app.
///
/// `@Observable`, like the theme and contrast stores, so flipping the
/// macOS switch redraws every view that asked.
@Observable
final class DifferentiateWithoutColorStore {
    static let shared = DifferentiateWithoutColorStore()

    private(set) var system: Bool
    /// Set in the widget extension, which draws what the app tells it
    /// to, and by the snapshot renders.
    private var forced: Bool?

    var isOn: Bool { forced ?? system }

    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        system = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let value = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
            if value != self.system { self.system = value }
        }
    }

    /// Draw as if the setting were `value`; nil follows macOS again.
    func force(_ value: Bool?) {
        guard forced != value else { return }
        forced = value
    }
}
