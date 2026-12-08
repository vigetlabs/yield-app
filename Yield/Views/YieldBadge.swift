import SwiftUI

/// A small tag: a 16pt-high, 4pt-cornered tint with an uppercase,
/// tracked label in the darker step of the same hue. System uses the
/// Material-X kit's own (heavy Manrope, wide tracking); Editorial sets
/// it in its client-name capitals. Used for the row's "Unbooked" tag
/// and, in System, the running entry's "Now".
struct YieldBadge: View {
    let text: String
    /// The hue. The fill is this at low strength — the kit's "Light / …"
    /// styles — and the label is this at full strength.
    var tint: Color = YieldColors.textSecondary
    /// Neutral badges sit on the kit's grey tint rather than a wash of
    /// their own label colour.
    var neutral: Bool = false
    /// The label's colour, when it should be darker than the tint so
    /// it stays readable on the tint's own wash. Defaults to the tint.
    var ink: Color? = nil

    var body: some View {
        let kit = ThemeStore.shared.theme.usesKitStyle
        Text(text.uppercased())
            // Below the theme's 11pt floor on purpose: tracked capitals
            // read larger than their size, and this is the kit's own.
            .font(kit ? YieldTheme.manrope(9, .heavy) : YieldFonts.labelProject)
            .tracking(kit ? 1.1 : 0.4)
            .foregroundStyle(ink ?? tint)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: YieldDimensions.sized(16))
            .background(neutral ? YieldColors.surfaceActive : tint.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}
