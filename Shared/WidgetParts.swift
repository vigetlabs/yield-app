import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Surfaces

/// The empty part of a ring or bar. On light backdrops it's a shade over
/// whatever is beneath rather than the System theme's opaque grey, so it
/// keeps the same contrast down the shaded backdrop. The dark tracks are
/// already a shade.
struct WidgetTrack: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? YieldColors.progressTrack : .black.opacity(0.1)
    }
}

/// A soft cell: a faint lift off the surface, no edge.
private struct CellFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        switch environment.colorScheme {
        case .dark: return .white.opacity(0.06)
        default:    return .black.opacity(0.04)
        }
    }
}

// MARK: - Rings

/// A thin ring filling toward 1, with content in the middle.
private struct Ring<Center: View>: View {
    let fraction: Double
    let color: Color
    let size: CGFloat
    @ViewBuilder let center: Center

    var body: some View {
        let line = max(3, size * 0.065)
        ZStack {
            Circle()
                .inset(by: line / 2)
                .stroke(WidgetTrack(), lineWidth: line)
            Circle()
                .inset(by: line / 2)
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
                .padding(line * 2.5)
        }
        .frame(width: size, height: size)
    }
}

/// The timer's ring: its project's booking burning down (or today's
/// hours, for a project with no booking), the entry's time in the middle.
struct RingDial: View {
    let timed: TimedState
    let size: CGFloat

    var body: some View {
        Ring(fraction: timed.ringFraction,
             color: timed.isPaused ? YieldColors.textSecondary : timed.accent,
             size: size) {
            Text(timed.elapsed.formattedColon)
                .font(YieldFonts.mono(size * 0.24, weight: .semibold))
                .foregroundStyle(timed.isPaused ? YieldColors.yellowAccent : YieldColors.textPrimary)
                .contentTransition(YieldMotion.contentTransition(.numericText()))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        "\(timed.elapsed.spokenDuration), \(timed.isPaused ? "paused" : "running") on \(timed.projectName), \(timed.spokenDetail)"
    }
}

/// The week against its budget, its total in the middle.
struct WeekRing: View {
    let snapshot: WidgetSnapshot
    let date: Date
    let size: CGFloat

    var body: some View {
        let week = snapshot.weekHours(at: date)
        Ring(fraction: week / max(snapshot.weekBudget, 0.01), color: YieldColors.greenAccent, size: size) {
            VStack(spacing: 1) {
                Text(week.formattedColon)
                    .font(YieldFonts.mono(size * 0.2, weight: .semibold))
                    .foregroundStyle(YieldColors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("of \(snapshot.weekBudget.formattedColon)")
                    .font(YieldFonts.labelProject)
                    .foregroundStyle(YieldColors.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week, \(week.spokenDuration) of \(snapshot.weekBudget.spokenDuration)")
    }
}

/// A cell's ring: a percentage in the middle.
private struct MiniRing: View {
    let fraction: Double
    let colour: Color

    var body: some View {
        Ring(fraction: fraction, color: colour, size: 38) {
            Text("\(Int((fraction * 100).rounded()))")
                .font(YieldFonts.mono(11, weight: .semibold))
                .foregroundStyle(YieldColors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}

// MARK: - Text blocks

/// A bold title and the line under it.
struct TitleBlock: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(YieldFonts.titleMedium)
                .foregroundStyle(YieldColors.textPrimary)
                .lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(YieldFonts.rowSubtitle)
                    .foregroundStyle(YieldColors.textSecondary)
                    .lineLimit(1)
            }
        }
    }
}

/// "This week", and what's left of it.
struct WeekTitle: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        let left = snapshot.weekBudget - snapshot.weekHours(at: date)
        TitleBlock(title: "This week",
                   subtitle: left < 0
                       ? "\(abs(left).formattedColon) over \(snapshot.weekBudget.formattedColon)"
                       : "\(left.formattedColon) left of \(snapshot.weekBudget.formattedColon)")
    }
}

/// A state as a bold word, its colour in a dot after it: "On pace •".
struct StatusWord: View {
    let word: String
    /// Drawn under Differentiate without color; a dot otherwise. Nil
    /// with no timer: always a plain neutral dot, as there's no state.
    var mark: StatusMark? = nil
    let colour: Color
    var large = false

    var body: some View {
        HStack(spacing: 6) {
            Text(word)
                .font(large ? YieldFonts.titleMedium : YieldFonts.titleSmall)
                .foregroundStyle(YieldColors.textPrimary)
                .lineLimit(1)
            // The word already says it; the mark is decoration to VoiceOver.
            if let mark, DifferentiateWithoutColorStore.shared.isOn {
                StatusMarkView(mark: mark, colour: colour, size: large ? 11 : 10)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(colour)
                    .frame(width: 6, height: 6)
            }
        }
    }
}

/// A short line with the state's dot before it, for the small widget —
/// its mark under Differentiate without color.
struct DotLine: View {
    let text: String
    let mark: StatusMark
    let colour: Color

    var body: some View {
        HStack(spacing: DifferentiateWithoutColorStore.shared.isOn ? 4 : 5) {
            if DifferentiateWithoutColorStore.shared.isOn {
                StatusMarkView(mark: mark, colour: colour, size: 9)
            } else {
                Circle()
                    .fill(colour)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(YieldFonts.rowSubtitle)
                .foregroundStyle(YieldColors.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}

struct TodayFigure: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text("Today")
                .font(YieldFonts.rowSubtitle)
                .foregroundStyle(YieldColors.textSecondary)
            Text(snapshot.todayHours(at: date).formattedColon)
                .font(YieldFonts.heroFigure)
                .foregroundStyle(YieldColors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

// MARK: - Cells

/// The Air Quality panel's cell: what it is, a bold figure, what it's
/// out of, and a small ring at the right.
private struct StatCell: View {
    let title: String
    let value: String
    /// The figures as VoiceOver should say them: durations, where
    /// `value` and `detail` are written "4:25".
    let spoken: String
    let detail: String
    let fraction: Double
    let colour: Color

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(YieldFonts.rowSubtitle)
                    .foregroundStyle(YieldColors.textSecondary)
                Text(value)
                    .font(YieldFonts.mono(16, weight: .semibold))
                    .foregroundStyle(YieldColors.textPrimary)
                Text(detail)
                    .font(YieldFonts.labelProject)
                    .foregroundStyle(YieldColors.textSecondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            MiniRing(fraction: fraction, colour: colour)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(CellFill()))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(spoken)")
    }
}

struct TodayCell: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        let today = snapshot.todayHours(at: date)
        StatCell(title: "Today", value: today.formattedColon,
                 spoken: "\(today.spokenDuration) of \(snapshot.dailyTarget.spokenDuration)",
                 detail: "of \(snapshot.dailyTarget.formattedColon)",
                 fraction: today / max(snapshot.dailyTarget, 0.01),
                 colour: YieldColors.greenAccent)
    }
}

struct WeekCell: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        let week = snapshot.weekHours(at: date)
        StatCell(title: "This week", value: week.formattedColon,
                 spoken: "\(week.spokenDuration) of \(snapshot.weekBudget.spokenDuration)",
                 detail: "of \(snapshot.weekBudget.formattedColon)",
                 fraction: week / max(snapshot.weekBudget, 0.01),
                 colour: week > snapshot.weekBudget ? YieldStatusColors.over : YieldColors.greenAccent)
    }
}
