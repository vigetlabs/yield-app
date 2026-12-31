import AppIntents
import SwiftUI
import WidgetKit

// The desktop widgets' views. They live in Shared, compiled into the
// app as well as the extension, so the snapshot tests can render them;
// the extension wraps them in WidgetKit's configuration.
//
// What they show leans on what Yield already draws elsewhere:
// - The ring is the menu bar ring's: a running timer's project burning
//   its booking, toned by `BudgetTone` (green, amber at 85%, red over);
//   with no timer, the week against its budget.
// - Project colours are the chart's (`YieldChartColors`), assigned the
//   way the chart assigns them, so a project is the same colour here.
// - Timing only: the timer, today, the week. Nothing that needs a
//   calendar connected, so every user gets a full widget. Starting or
//   switching a timer opens the app's own form (`WidgetLink.newTimer`).
//
// How they look follows Ruslan Maslenkou's menu bar panels (Sound, Air
// Quality): flat, quiet surfaces; thin rings with a bold figure inside;
// a state said as a bold word with a coloured dot after it; and figures
// in soft cells with a small ring at the right. The week is a stacked
// bar per day in project colours. Fonts and colours are the app's
// tokens, so the widgets follow the Editorial/System choice.
//
// Status is never colour alone: on the desktop, widgets fade to
// monochrome when a window is in front, so the state is said in words.

// MARK: - Timer (small)

struct TimerWidgetView: View {
    let snapshot: WidgetSnapshot?
    let date: Date
    /// There is a snapshot, but not one this widget can read.
    var unreadable = false

    var body: some View {
        if let snapshot {
            if let timed = TimedState(snapshot, at: date) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        RingDial(timed: timed, size: 86)
                        Spacer(minLength: 4)
                        TimerControls(paused: timed.isPaused, enabled: snapshot.canControl,
                                      vertical: true, size: 26, spacing: 4)
                    }
                    Spacer(minLength: 6)
                    Text(timed.projectName)
                        .font(YieldFonts.titleSmall)
                        .foregroundStyle(YieldColors.textPrimary)
                        .lineLimit(1)
                    DotLine(text: timed.shortDetail, mark: timed.statusMark, colour: timed.statusColour)
                        .padding(.top, 3)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        WeekRing(snapshot: snapshot, date: date, size: 86)
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 0) {
                            AddTimerButton(size: 26, prominent: true)
                            Spacer(minLength: 4)
                            TodayFigure(snapshot: snapshot, date: date)
                        }
                        .frame(height: 86)
                    }
                    Spacer(minLength: 8)
                    MiniWeek(snapshot: snapshot, date: date)
                        .frame(height: 40)
                }
            }
        } else {
            NotConnected(unreadable: unreadable)
        }
    }
}

// MARK: - This Week (medium, large)

struct WeekWidgetView: View {
    enum Size { case medium, large }

    let snapshot: WidgetSnapshot?
    let date: Date
    let size: Size
    /// There is a snapshot, but not one this widget can read.
    var unreadable = false

    var body: some View {
        if let snapshot {
            switch size {
            case .medium: medium(snapshot)
            case .large: large(snapshot)
            }
        } else {
            NotConnected(unreadable: unreadable)
        }
    }

    /// Timed: the ring and its controls; the project, its state, and
    /// today. Idle: the week ring and New Timer; the week, and today's
    /// latest entries.
    private func medium(_ snapshot: WidgetSnapshot) -> some View {
        let timed = TimedState(snapshot, at: date)
        return HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 8) {
                if let timed {
                    RingDial(timed: timed, size: 92)
                    Spacer(minLength: 0)
                    TimerControls(paused: timed.isPaused, enabled: snapshot.canControl,
                                  vertical: false, size: 26, spacing: 7)
                } else {
                    WeekRing(snapshot: snapshot, date: date, size: 92)
                    Spacer(minLength: 0)
                    AddTimerCapsule()
                }
            }
            .frame(width: 96)

            VStack(alignment: .leading, spacing: 0) {
                if let timed {
                    TitleBlock(title: timed.projectName, subtitle: timed.subtitle)
                    Spacer(minLength: 6)
                    StatusWord(word: timed.statusWord, mark: timed.statusMark, colour: timed.statusColour)
                    Text(timed.shortDetail)
                        .font(YieldFonts.rowSubtitle)
                        .foregroundStyle(YieldColors.textSecondary)
                        .lineLimit(1)
                        .padding(.top, 1)
                    Spacer(minLength: 6)
                    TodayBar(snapshot: snapshot, date: date)
                } else {
                    WeekTitle(snapshot: snapshot, date: date)
                    Spacer(minLength: 6)
                    TodayEntries(snapshot: snapshot, date: date, limit: 3)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// The Air Quality panel's shape: a title, a ring beside a bold
    /// state and its sentence, the week's stacked bars, and two cells.
    private func large(_ snapshot: WidgetSnapshot) -> some View {
        let timed = TimedState(snapshot, at: date)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                if let timed {
                    TitleBlock(title: timed.projectName, subtitle: timed.subtitle)
                    Spacer(minLength: 0)
                    TimerControls(paused: timed.isPaused, enabled: snapshot.canControl,
                                  vertical: false, size: 26, spacing: 6)
                } else {
                    WeekTitle(snapshot: snapshot, date: date)
                    Spacer(minLength: 0)
                    AddTimerButton(size: 26, prominent: true)
                }
            }
            HStack(alignment: .center, spacing: 14) {
                if let timed {
                    RingDial(timed: timed, size: 72)
                    VStack(alignment: .leading, spacing: 3) {
                        StatusWord(word: timed.statusWord, mark: timed.statusMark, colour: timed.statusColour, large: true)
                        Text(timed.sentence)
                            .font(YieldFonts.rowSubtitle)
                            .foregroundStyle(YieldColors.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    WeekRing(snapshot: snapshot, date: date, size: 72)
                    VStack(alignment: .leading, spacing: 3) {
                        StatusWord(word: "No timer running", colour: YieldColors.textSecondary, large: true)
                        Text("Start one with New Timer, or from Yield in the menu bar.")
                            .font(YieldFonts.rowSubtitle)
                            .foregroundStyle(YieldColors.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            // The week takes whatever's left, so it fills the widget
            // rather than leaving a gap at the bottom.
            StackedWeek(snapshot: snapshot, date: date)
                .frame(minHeight: 80, maxHeight: .infinity)
            // One height for both states, so starting or stopping a
            // timer swaps what's here without moving anything above it.
            Group {
                if timed != nil {
                    HStack(spacing: 8) {
                        TodayCell(snapshot: snapshot, date: date)
                        WeekCell(snapshot: snapshot, date: date)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        TodayBar(snapshot: snapshot, date: date)
                        TodayEntries(snapshot: snapshot, date: date, limit: 2)
                    }
                }
            }
            .frame(height: Self.largeFooterHeight, alignment: .top)
        }
    }

    /// The large widget's bottom row: the cells' height, which today's
    /// bar and two entries also fit.
    private static let largeFooterHeight: CGFloat = 70
}

/// What the WidgetKit container draws behind a widget: the panel's
/// background, shaded from a touch lighter at the top to a touch deeper
/// at the foot. No colour: the timer's state lives in its ring and dot.
struct WidgetBackdrop: View {
    let snapshot: WidgetSnapshot?
    let date: Date

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            YieldColors.background
            LinearGradient(
                colors: [.white.opacity(dark ? 0.03 : 0.5), .black.opacity(dark ? 0.35 : 0.04)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

// MARK: - The timed project

/// A running or paused timer, with its project's booking.
private struct TimedState {
    let isPaused: Bool
    let clientName: String?
    let projectName: String
    let taskName: String
    /// The entry's hours: running, or frozen at the pause.
    let elapsed: Double
    /// The project's week, running entry included.
    let logged: Double
    let booked: Double
    /// How full the ring is: the project's booking, or — for a project
    /// with none — today against the daily target.
    let ringFraction: Double

    init?(_ snapshot: WidgetSnapshot, at date: Date) {
        let project = snapshot.timedProject
        if let timer = snapshot.timer {
            isPaused = false
            clientName = timer.clientName
            projectName = timer.projectName
            taskName = timer.taskName
            elapsed = snapshot.runningHours(at: date)
        } else if let paused = snapshot.paused {
            isPaused = true
            clientName = paused.clientName
            projectName = paused.projectName
            taskName = paused.taskName
            elapsed = paused.hours
        } else {
            return nil
        }
        logged = project.map { snapshot.loggedHours(of: $0, at: date) } ?? 0
        booked = project?.bookedHours ?? 0
        ringFraction = booked > 0
            ? logged / booked
            : snapshot.todayHours(at: date) / max(snapshot.dailyTarget, 0.01)
    }

    var tone: BudgetTone { BudgetTone(logged: logged, booked: booked) }

    /// The ring's colour.
    var accent: Color {
        isPaused ? YieldColors.yellowAccent : tone.color
    }

    /// The colour of the state's mark: the ring's.
    var statusColour: Color { accent }

    /// The state's shape, so its colour isn't all that says it.
    var statusMark: StatusMark { StatusMark(tone: tone, isPaused: isPaused) }

    /// "Acme · Development".
    var subtitle: String {
        [clientName, taskName].compactMap { $0 }.joined(separator: " · ")
    }

    /// The state in a word or two.
    var statusWord: String {
        if isPaused { return "Paused" }
        guard booked > 0 else { return "Running" }
        switch tone {
        case .neutral, .onPace: return "On pace"
        case .nearLimit:        return "Nearly booked"
        case .over:             return "Over budget"
        }
    }

    /// "7:35 left this week", "1:40 over", "No booking this week".
    var shortDetail: String {
        guard booked > 0 else { return isPaused ? "Paused · no booking" : "No booking this week" }
        let left = booked - logged
        return left < 0 ? "\(abs(left).formattedColon) over" : "\(left.formattedColon) left this week"
    }

    /// `shortDetail` as VoiceOver should say it: "7 hours 35 minutes
    /// left this week". The colon form is read as a clock time.
    var spokenDetail: String {
        guard booked > 0 else { return isPaused ? "no booking" : "no booking this week" }
        let left = booked - logged
        return left < 0 ? "\(left.spokenDuration) over" : "\(left.spokenDuration) left this week"
    }

    /// The state's sentence, beside the large widget's ring.
    var sentence: String {
        guard booked > 0 else { return "This project has no booking this week." }
        let left = booked - logged
        return left < 0
            ? "\(abs(left).formattedColon) over the \(booked.formattedColon) booked this week."
            : "\(left.formattedColon) left of the \(booked.formattedColon) booked this week."
    }
}

private extension BudgetTone {
    var color: Color {
        switch self {
        case .neutral, .onPace: return YieldColors.greenAccent
        case .nearLimit:        return YieldColors.yellowAccent
        case .over:             return YieldStatusColors.over
        }
    }
}

// MARK: - Surfaces

/// The empty part of a ring or bar. On light backdrops it's a shade over
/// whatever is beneath rather than the System theme's opaque grey, so it
/// keeps the same contrast down the shaded backdrop. The dark tracks are
/// already a shade.
private struct WidgetTrack: ShapeStyle {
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
private struct RingDial: View {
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
private struct WeekRing: View {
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
private struct TitleBlock: View {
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
private struct WeekTitle: View {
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
private struct StatusWord: View {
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
private struct DotLine: View {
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

private struct TodayFigure: View {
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

private struct TodayCell: View {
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

private struct WeekCell: View {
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

// MARK: - Today

/// "Today", its total against the daily target, and a thin bar split
/// into each entry's project colour, oldest first.
private struct TodayBar: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        let hours = snapshot.today.map { snapshot.hours(of: $0, at: date) }
        let total = snapshot.todayHours(at: date)
        // Entries past the snapshot's list still count toward the total.
        let rest = max(0, total - hours.reduce(0, +))
        let scale = max(snapshot.dailyTarget, total, 0.01)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today")
                    .font(YieldFonts.rowSubtitle)
                    .foregroundStyle(YieldColors.textSecondary)
                Spacer(minLength: 4)
                (Text(total.formattedColon).foregroundStyle(YieldColors.textPrimary)
                 + Text(" of \(snapshot.dailyTarget.formattedColon)").foregroundStyle(YieldColors.textSecondary))
                    .font(YieldFonts.rowSubtitle)
                    .lineLimit(1)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(WidgetTrack())
                    HStack(spacing: 1.5) {
                        ForEach(Array(snapshot.today.enumerated().reversed()), id: \.element.id) { index, entry in
                            Rectangle()
                                .fill(ChartColour.of(entry.slot))
                                .frame(width: max(1, proxy.size.width * hours[index] / scale))
                        }
                        if rest > 0 {
                            Rectangle()
                                .fill(YieldChartColors.other)
                                .frame(width: proxy.size.width * rest / scale)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today, \(total.spokenDuration) of \(snapshot.dailyTarget.spokenDuration)")
    }
}

/// Today's entries, the running one first, then newest first.
private struct TodayEntries: View {
    let snapshot: WidgetSnapshot
    let date: Date
    let limit: Int

    var body: some View {
        if snapshot.today.isEmpty {
            Text("Nothing logged today yet.")
                .font(YieldFonts.rowSubtitle)
                .foregroundStyle(YieldColors.textSecondary)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(snapshot.today.prefix(limit)) { entry in
                    EntryRow(entry: entry, hours: snapshot.hours(of: entry, at: date))
                }
            }
        }
    }
}

private struct EntryRow: View {
    let entry: WidgetSnapshot.Entry
    let hours: Double

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(ChartColour.of(entry.slot))
                .frame(width: 6, height: 6)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            (Text(entry.projectName).font(YieldFonts.titleSmall).foregroundStyle(YieldColors.textPrimary)
             + Text("  \(entry.taskName)").font(YieldFonts.rowSubtitle).foregroundStyle(YieldColors.textSecondary))
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(hours.formattedColon)
                .font(YieldFonts.rowSubtitle)
                .monospacedDigit()
                .foregroundStyle(entry.isRunning ? YieldColors.greenAccent : YieldColors.textSecondary)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.projectName), \(entry.taskName), \(hours.spokenDuration)\(entry.isRunning ? ", running" : "")")
    }
}

private enum ChartColour {
    static func of(_ slot: Int?) -> Color {
        let palette = YieldChartColors.current
        guard let slot, palette.indices.contains(slot) else { return YieldChartColors.other }
        return palette[slot]
    }
}

// MARK: - The week

/// Each day's hours stacked in project colours, the daily target
/// marked across them. Today's label and figure in full ink.
private struct StackedWeek: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        let days = snapshot.visibleDays
        let totals = days.map { snapshot.hours(on: $0, at: date) }
        let scale = max(snapshot.dailyTarget * 1.2, totals.max() ?? 0, 1)
        let bar = RoundedRectangle(cornerRadius: 4, style: .continuous)
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                VStack(spacing: 5) {
                    Text(totals[index] > 0 ? totals[index].formattedColon : " ")
                        .font(YieldFonts.monoXS)
                        .foregroundStyle(day.isToday ? YieldColors.textPrimary : YieldColors.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    GeometryReader { proxy in
                        let height = proxy.size.height
                        ZStack(alignment: .bottom) {
                            if totals[index] > 0 {
                                VStack(spacing: 1.5) {
                                    ForEach(Array(snapshot.segments(on: day, at: date).reversed().enumerated()),
                                            id: \.offset) { _, segment in
                                        Rectangle()
                                            .fill(ChartColour.of(segment.slot))
                                            .frame(height: max(1, height * segment.otherHours / scale))
                                    }
                                }
                                .clipShape(bar)
                            } else {
                                Capsule()
                                    .fill(WidgetTrack())
                                    .frame(height: 3)
                            }
                            // The daily target: these ticks line up
                            // into one rule across the week.
                            Rectangle()
                                .fill(YieldColors.textSecondary.opacity(0.5))
                                .frame(height: 1)
                                .offset(y: -height * snapshot.dailyTarget / scale)
                        }
                        .frame(width: proxy.size.width, height: height, alignment: .bottom)
                    }
                    Text(day.label)
                        .font(YieldFonts.labelProject)
                        .fontWeight(day.isToday ? .semibold : nil)
                        .foregroundStyle(day.isToday ? YieldColors.textPrimary : YieldColors.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.label), \(totals[index].spokenDuration)")
            }
        }
    }
}

/// Monday to Friday as five small bars against the daily target —
/// the menu bar's week-bars style, at widget size.
private struct MiniWeek: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(snapshot.days.prefix(5)) { day in
                let fraction = snapshot.hours(on: day, at: date) / max(snapshot.dailyTarget, 0.01)
                VStack(spacing: 4) {
                    GeometryReader { proxy in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(WidgetTrack())
                            Capsule()
                                .fill(day.isToday ? YieldColors.greenAccent : YieldColors.textSecondary.opacity(0.7))
                                .frame(height: proxy.size.height * min(max(fraction, 0), 1))
                        }
                    }
                    .frame(width: 8)
                    Text(String(day.label.prefix(1)))
                        .font(YieldFonts.labelProject)
                        .fontWeight(day.isToday ? .semibold : nil)
                        .foregroundStyle(day.isToday ? YieldColors.textPrimary : YieldColors.textSecondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week by day")
    }
}

// MARK: - Controls

/// Pause/resume, stop, and New Timer — which opens the app's form, to
/// switch to another project or task.
private struct TimerControls: View {
    let paused: Bool
    let enabled: Bool
    let vertical: Bool
    let size: CGFloat
    let spacing: CGFloat

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        layout {
            if paused {
                IconButton(symbol: "play.fill", label: "Resume", command: .resume, enabled: enabled, size: size)
            } else {
                IconButton(symbol: "pause.fill", label: "Pause", command: .pause, enabled: enabled, size: size)
            }
            IconButton(symbol: "stop.fill", label: "Stop", command: .stop, enabled: enabled, size: size)
            AddTimerButton(size: size, prominent: false)
        }
    }
}

/// A button that sends `command` to the app.
private struct IconButton: View {
    let symbol: String
    let label: String
    let command: WidgetCommand
    let enabled: Bool
    let size: CGFloat

    var body: some View {
        Button(intent: WidgetCommandIntent(command)) {
            ButtonFace(symbol: symbol, size: size, prominent: true)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

/// Opens Yield's new-timer form. Beside the timer's own controls it's
/// the quiet one; with no timer it's the widget's one action.
private struct AddTimerButton: View {
    let size: CGFloat
    let prominent: Bool

    var body: some View {
        NewTimerLink {
            ButtonFace(symbol: "plus", size: size, prominent: prominent)
        }
        .accessibilityLabel("New timer")
    }
}

/// New Timer with its name, where there's room for one.
private struct AddTimerCapsule: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let kit = ThemeStore.shared.theme.usesKitStyle
        let tinted = renderingMode != .fullColor
        NewTimerLink {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                Text("New timer")
                    .font(YieldFonts.labelButton)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
                .foregroundStyle(tinted ? Color.white : kit ? YieldColors.onControlFill : YieldColors.textPrimary)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tinted ? Color.white.opacity(0.18) : kit ? YieldColors.controlFill : YieldColors.surfaceActive))
        }
        .accessibilityLabel("New timer")
    }
}

/// Opens the new-timer form. Snapshot renders draw the label alone:
/// `ImageRenderer` can't draw a `Link` and leaves a placeholder.
private struct NewTimerLink<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.widgetLinksInert) private var inert

    var body: some View {
        if inert {
            content
        } else {
            Link(destination: WidgetLink.newTimer) { content }
        }
    }
}

private struct WidgetLinksInertKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// For snapshot renders: draw links' labels without the link.
    var widgetLinksInert: Bool {
        get { self[WidgetLinksInertKey.self] }
        set { self[WidgetLinksInertKey.self] = newValue }
    }
}

/// A button's face: a rounded square, like the Air Quality panel's
/// settings button. The timer's own controls are `prominent`; New Timer
/// beside them is quiet, so it doesn't compete with them.
///
/// On the glass desktop (accented or vibrant rendering) macOS draws
/// everything in one tint, keeping only opacity. A filled square and
/// its symbol would merge, so there the symbol is cut out of the square
/// instead, and quiet faces are a faint square under a solid symbol.
private struct ButtonFace: View {
    let symbol: String
    let size: CGFloat
    let prominent: Bool

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if renderingMode == .fullColor {
            fullColour
        } else {
            tinted
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
    }

    private var glyph: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.36, weight: .bold))
            .frame(width: size, height: size)
    }

    private var fullColour: some View {
        let kit = ThemeStore.shared.theme.usesKitStyle
        let filled = kit && prominent
        return glyph
            .foregroundStyle(filled ? YieldColors.onControlFill
                             : kit ? YieldColors.controlFill : YieldColors.textPrimary)
            .background(shape.fill(filled ? YieldColors.controlFill
                                   : kit ? YieldColors.controlFill.opacity(0.14) : YieldColors.surfaceActive))
    }

    @ViewBuilder private var tinted: some View {
        if prominent {
            ZStack {
                shape.fill(.white)
                glyph.foregroundStyle(.black).blendMode(.destinationOut)
            }
            // A bare shape takes all the room it's offered; the glyph's
            // frame doesn't bound it here as it does a background.
            .frame(width: size, height: size)
            .compositingGroup()
        } else {
            glyph
                .foregroundStyle(.white)
                .background(shape.fill(.white.opacity(0.18)))
        }
    }
}

// MARK: - Small pieces

private struct NotConnected: View {
    /// Signed in, but the snapshot is in a form this widget can't read.
    /// Opening Yield writes it again.
    var unreadable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "leaf")
                .font(.system(size: 18))
                .foregroundStyle(YieldColors.greenAccent)
            Spacer(minLength: 0)
            Text(unreadable ? "Open Yield to update this widget." : "Open Yield and connect Harvest.")
                .font(YieldFonts.rowSubtitle)
                .foregroundStyle(YieldColors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
