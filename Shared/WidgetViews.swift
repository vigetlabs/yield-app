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
struct TimedState {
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
