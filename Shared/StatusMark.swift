import SwiftUI

/// A status's shape, drawn beside its colour while macOS's
/// Differentiate without color is on (`DifferentiateWithoutColorStore`),
/// so colour isn't the only thing saying it. Red-green colour
/// blindness is common, and green / amber / red is exactly the trio it
/// confuses. With the setting off, the widgets keep their plain dots
/// and the panel draws no marks or stripes.
///
/// One vocabulary everywhere, each a different silhouette so the
/// shape alone tells them apart at caption size:
///
/// - on pace: a circle with a tick
/// - nearly booked: a triangle with an exclamation mark
/// - over budget: a diamond with a plus — more than booked
/// - paused / running with no booking: a circle with the timer's glyph
///
/// The panel shows only `.over` (beside "2:00 over"): on pace is every
/// booked row's normal state, and a tick on each would be noise. The
/// widgets, whose dot is the state, swap it for each state's mark.
enum StatusMark: Equatable {
    case onPace
    case nearLimit
    case over
    case paused
    case running

    init(tone: BudgetTone, isPaused: Bool) {
        if isPaused { self = .paused; return }
        switch tone {
        case .neutral:   self = .running
        case .onPace:    self = .onPace
        case .nearLimit: self = .nearLimit
        case .over:      self = .over
        }
    }

    var symbolName: String {
        switch self {
        case .onPace:    return "checkmark.circle.fill"
        case .nearLimit: return "exclamationmark.triangle.fill"
        case .over:      return "plus.diamond.fill"
        case .paused:    return "pause.circle.fill"
        case .running:   return "play.circle.fill"
        }
    }

    /// The mark's meaning, for VoiceOver.
    var accessibilityLabel: String {
        switch self {
        case .onPace:    return "On pace"
        case .nearLimit: return "Nearly booked"
        case .over:      return "Over budget"
        case .paused:    return "Paused"
        case .running:   return "Running"
        }
    }
}

/// `StatusMark` drawn at `size` points in `colour`.
struct StatusMarkView: View {
    let mark: StatusMark
    let colour: Color
    var size: CGFloat = 9

    var body: some View {
        Image(systemName: mark.symbolName)
            .font(YieldFonts.system(size: size, weight: .semibold))
            .foregroundStyle(colour)
            .accessibilityLabel(mark.accessibilityLabel)
    }
}

/// Diagonal stripes, for the part of a bar that's over budget: a
/// texture that holds when the red beneath it doesn't read as red.
/// Drawn only under Differentiate without color, through `OverStripes`.
struct OverHatch: Shape {
    var spacing: CGFloat = 5

    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += spacing
        }
        return path
    }
}

/// The over-budget fill under Differentiate without color: solid red
/// stripes with open gaps. The caller draws nothing red beneath, so
/// the gaps show the surface the bar sits on — the panel, an open
/// row's tint, a day cell's empty slot — and stripe and gap are as far
/// apart as the red is from that surface, rather than two shades of
/// one hue.
///
/// 5pt apart along the bar is 3.5pt across the 45° stripes: a 1.5pt
/// stripe and a 2pt gap, open enough to read on a 4pt bar.
struct OverStripes: View {
    var body: some View {
        OverHatch()
            .stroke(YieldStatusColors.over, lineWidth: 1.5)
            .clipped()
    }
}
