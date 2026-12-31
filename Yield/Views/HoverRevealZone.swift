import SwiftUI

/// The two-stage hover reveal the project rows, their entries and the
/// timer banner share, so a row doesn't carry a permanent slot for
/// actions most passes of the cursor never use:
///   - owner hovered → an ellipsis "peek", hinting that actions exist;
///   - zone hovered  → the ellipsis cross-fades to the actions.
/// Both sit on the zone's trailing edge, so the swap happens in place.
///
/// The caller owns the hover state and decides the zone's width at each
/// stage (some zones collapse to nothing, one keeps a reserved slot).
/// Pair it with `hoverRevealTracking(_:)`, on the zone itself or on a
/// larger area that should count as the zone.
///
/// Hover-only: VoiceOver gets the same actions as named actions on the
/// row, so callers hide the zone from it.
struct HoverRevealZone<Actions: View>: View {
    /// The owner is hovered and the zone isn't.
    let showsPeek: Bool
    let isZoneHovered: Bool
    let width: CGFloat
    /// Space before the zone. Callers drop it to 0 with the width, so a
    /// collapsed zone leaves no phantom inset.
    let leadingGap: CGFloat
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ZStack(alignment: .trailing) {
            Image(systemName: "ellipsis")
                .font(YieldFonts.system(size: 11, weight: .semibold))
                .foregroundStyle(YieldColors.textSecondary)
                .frame(width: HoverReveal.slot, height: HoverReveal.slot)
                .opacity(showsPeek ? 1 : 0)

            actions()
                .fixedSize()
                .opacity(isZoneHovered ? 1 : 0)
                .allowsHitTesting(isZoneHovered)
        }
        .frame(width: width, alignment: .trailing)
        .clipped()
        .padding(.leading, leadingGap)
    }
}

enum HoverReveal {
    /// One icon's slot. It follows the text size, as the icons do: at a
    /// fixed 22pt the zone was narrower than its buttons at Large and
    /// Larger, and clipped them.
    static var slot: CGFloat { YieldDimensions.sized(22) }
}

/// A single icon button for a `HoverRevealZone`, styled as the project
/// header's quick-action buttons are.
struct HoverRevealButton: View {
    let symbol: String
    let help: String
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(YieldFonts.system(size: 14, weight: .semibold))
                .foregroundStyle(YieldColors.textSecondary)
                .frame(width: HoverReveal.slot, height: HoverReveal.slot)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .help(help)
    }
}

extension View {
    /// Track the pointer over this view as "in the reveal zone". The
    /// hit area is the view's full height, so the cursor doesn't fall
    /// out of the zone when it strays above or below the icons, and one
    /// rectangle, so it doesn't flicker crossing transparent gaps.
    func hoverRevealTracking(_ isZoneHovered: Binding<Bool>) -> some View {
        frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(YieldMotion.layout(.easeInOut(duration: 0.1))) {
                    isZoneHovered.wrappedValue = hovering
                }
            }
    }
}
