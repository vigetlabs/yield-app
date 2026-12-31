import SwiftUI

// MARK: - Progress Bar

struct ProgressBarView: View {
    let logged: Double
    let booked: Double
    /// When non-nil, the row is filtered to a single day. The week fill
    /// dims to 50% and a full-opacity overlay shows the day's portion of
    /// the week so far.
    var dayLogged: Double? = nil

    private var ratio: Double {
        guard booked > 0 else { return 0 }
        return max(logged / booked, 0)
    }

    private var isOver: Bool { ratio > 1.0 }

    private var barColor: Color {
        // On track is green in both themes, running or not: grey bars
        // on every idle project made the list look switched off. The
        // running project is told apart by its edge line, not its bar.
        return isOver ? YieldStatusColors.over : YieldStatusColors.under
    }

    /// Normalized fill: when over, the "booked" portion shrinks to show overage visually.
    /// e.g. 24h/12h (2x) → booked fills 50%, overage fills remaining 50%.
    private var bookedFill: Double {
        guard ratio > 1.0 else { return max(ratio, 0) }
        // Invert: booked portion = 1/ratio (shrinks as overage grows), min 20% so it stays visible
        return max(1.0 / min(ratio, 5.0), 0.2)
    }

    /// Width fraction for the day overlay. Scales the day's share of the
    /// week against the week's rendered fill, so the overlay always sits
    /// within the week fill regardless of over/under state.
    private var dayFill: Double {
        guard let dayLogged, dayLogged > 0, logged > 0 else { return 0 }
        return bookedFill * min(max(dayLogged / logged, 0), 1)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Background: overage color when over, default otherwise.
            // Under Differentiate without color the overage is striped
            // instead — the fill covers it, so the stripes show only on
            // the part past the booking.
            let stripesOverage = isOver && DifferentiateWithoutColorStore.shared.isOn
            RoundedRectangle(cornerRadius: YieldRadius.progressBar)
                .fill(stripesOverage ? Color.clear
                      : isOver ? YieldStatusColors.over.opacity(0.4) : YieldColors.progressTrack)
                .overlay {
                    if stripesOverage {
                        OverStripes()
                            .clipShape(RoundedRectangle(cornerRadius: YieldRadius.progressBar))
                    }
                }
                .frame(width: YieldDimensions.progressBarWidth, height: YieldDimensions.progressBarHeight)

            // Fill: booked portion. Dimmed when a day filter is active so
            // the day overlay reads as the focal element.
            RoundedRectangle(cornerRadius: YieldRadius.progressBar)
                .fill(barColor)
                .opacity(dayLogged != nil ? 0.4 : 1.0)
                .frame(
                    width: YieldDimensions.progressBarWidth * bookedFill,
                    height: YieldDimensions.progressBarHeight
                )
                .animation(YieldMotion.layout(.easeInOut(duration: 0.4)), value: bookedFill)

            // Day overlay: full-opacity slice of the week fill.
            if dayLogged != nil {
                RoundedRectangle(cornerRadius: YieldRadius.progressBar)
                    .fill(barColor)
                    .frame(
                        width: YieldDimensions.progressBarWidth * dayFill,
                        height: YieldDimensions.progressBarHeight
                    )
                    .animation(YieldMotion.layout(.easeInOut(duration: 0.4)), value: dayFill)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: YieldRadius.progressBar))
    }
}

// MARK: - Segmented Progress Bar (expanded day-by-day view)

/// Fixed day-grid progress bar. The week is divided into equal-width
/// cells — one per weekday (Mon–Fri), or all seven days when the week
/// has weekend activity — and each cell represents `dailyTarget` hours
/// (the weekly-hours setting ÷ 5). A day's tracked hours fill its cell
/// on that scale, capping at a full cell when the day exceeds the
/// target (the excess isn't drawn; the tooltip still shows the real
/// total). The fill turns from green to red at the point where
/// cumulative tracked hours cross the project's *booked* budget, so the
/// over-budget moment is visible within the exact day it happened.
struct SegmentedProgressBarView: View {
    let entries: [TimeEntryInfo]
    let todayEffectiveHours: Double
    let booked: Double
    let isDrawerExpanded: Bool
    /// Hours one cell represents — the daily target (weekly ÷ 5). A
    /// full cell = this many hours; a day's fill is `hours / dailyTarget`
    /// capped at 1.
    var dailyTarget: Double
    /// Render all seven days rather than just Mon–Fri. Set week-wide
    /// (any project worked the weekend) so every bar shares the grid.
    var showWeekend: Bool = false
    /// Monday of the week this bar represents. Defaults to the current
    /// week; pass a different value when rendering a past-week snapshot
    /// so the day grid matches the entries' spent_date values.
    var weekStart: Date? = nil
    /// When a day filter is active (YYYY-MM-DD), this day's cell stays at
    /// full strength while the others fade back — highlighting the focused
    /// day without hiding the rest of the week.
    var selectedDay: String? = nil

    /// Scales every fill from 0 → 1. Animated to 1 when the parent
    /// drawer opens and snapped back to 0 when it closes, giving a "fill
    /// sweep" on each open without playing the animation in reverse when
    /// the drawer collapses (clipped content doesn't need to animate).
    @State private var fillProgress: Double = 0
    /// The pending reset of the fill after the drawer closes.
    @State private var fillResetTask: Task<Void, Never>?

    /// One cell of the grid: the day's shown (capped) hours, split into
    /// the portion within budget (under color) and the portion past it
    /// (over color). Cumulative across days, so the over split only
    /// appears once the running total crosses `booked`.
    private struct DayCell: Identifiable {
        let id: String          // date string
        let label: String       // "Mon", etc.
        let actualHours: Double  // real logged total (for the tooltip)
        let shownHours: Double   // min(actual, dailyTarget) — what's drawn
        let underHours: Double
        let overHours: Double
        let isToday: Bool
    }

    private static let spokenDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        return f
    }()

    /// "Monday, no time. Tuesday, 1 hour 55 minutes, 1 hour over…"
    private var accessibilitySummary: String {
        cells.map { cell in
            let day = DateHelpers.dateFormatter.date(from: cell.id).map { Self.spokenDayFormatter.string(from: $0) } ?? cell.label
            var text = "\(day), \(cell.actualHours.spokenDuration)"
            if cell.overHours > 0 { text += ", \(cell.overHours.spokenDuration) over booking" }
            return text
        }.joined(separator: ". ")
    }

    /// The grid's cells in calendar order. Cumulative budget tracking
    /// uses the *shown* (capped) hours so the drawn green/red matches
    /// what's on screen. Today's hours come from `todayEffectiveHours`
    /// so the live-ticking timer shows up.
    private var cells: [DayCell] {
        let resolvedWeekStart = weekStart ?? DateHelpers.currentWeekBounds().start
        let todayString = DateHelpers.dateFormatter.string(from: Date())
        let calendar = Calendar.current

        var hoursByDate: [String: Double] = [:]
        for entry in entries {
            hoursByDate[entry.date, default: 0] += entry.hours
        }

        let dayCount = showWeekend ? 7 : DateHelpers.workdaysPerWeek
        let cap = booked > 0 ? booked : .infinity
        var cumulative: Double = 0
        var result: [DayCell] = []
        for i in 0..<dayCount {
            guard let date = calendar.date(byAdding: .day, value: i, to: resolvedWeekStart) else { continue }
            let dateStr = DateHelpers.dateFormatter.string(from: date)
            let isToday = dateStr == todayString
            let actual = isToday ? todayEffectiveHours : (hoursByDate[dateStr] ?? 0)
            let shown = min(actual, dailyTarget)

            let remaining = max(cap - cumulative, 0)
            let under = min(shown, remaining)
            let over = shown - under
            cumulative += shown

            result.append(DayCell(
                id: dateStr,
                label: DateHelpers.weekdayLabels[i],
                actualHours: actual,
                shownHours: shown,
                underHours: under,
                overHours: over,
                isToday: isToday
            ))
        }
        return result
    }

    var body: some View {
        GeometryReader { geo in
            grid(totalWidth: geo.size.width)
        }
        .frame(height: 8)
        // One element for VoiceOver: the cells are only colour and
        // a tooltip each.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time by day")
        .accessibilityValue(accessibilitySummary)
        .onChange(of: isDrawerExpanded) { _, expanded in
            // Reopened before the last close's reset ran: without this
            // it emptied the bars a moment after they had filled.
            fillResetTask?.cancel()
            fillResetTask = nil
            if expanded {
                withAnimation(YieldMotion.layout(.easeOut(duration: 0.6).delay(0.1))) {
                    fillProgress = 1
                }
            } else {
                // Wait until the drawer's close animation (0.2s) finishes
                // before snapping the fill back to 0, so the bar stays
                // visible during the close and the reset happens while
                // the drawer is already clipped out of view.
                fillResetTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    fillProgress = 0
                }
            }
        }
    }

    @ViewBuilder
    private func grid(totalWidth: CGFloat) -> some View {
        let dayCells = cells
        // Reserve the 2pt inter-cell gaps before dividing the remaining
        // width evenly, so N equal cells + (N-1) gaps exactly fill the
        // container.
        let gapCount = max(dayCells.count - 1, 0)
        let cellWidth = max((totalWidth - CGFloat(gapCount) * 2) / CGFloat(max(dayCells.count, 1)), 0)
        let target = max(dailyTarget, 0.0001)

        HStack(spacing: 2) {
            ForEach(dayCells) { cell in
                // Each cell: a neutral slot (so empty days read as empty
                // cells in the grid) with the day's fill inside. Under
                // (green) and over (red) sit adjacent so the color break
                // lands at the exact hour the budget was crossed.
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(YieldColors.progressTrack)

                    HStack(spacing: 0) {
                        if cell.underHours > 0 {
                            Rectangle()
                                .fill(YieldStatusColors.under)
                                .frame(width: max(CGFloat(cell.underHours / target) * cellWidth * fillProgress, 0))
                                // Round the right edge only when this is the
                                // trailing segment (no over fill after it).
                                .clipShape(.rect(bottomTrailingRadius: cell.overHours > 0 ? 0 : 2,
                                                 topTrailingRadius: cell.overHours > 0 ? 0 : 2))
                        }
                        if cell.overHours > 0 {
                            // Under Differentiate without color, striped
                            // as well as red, so the hour the budget broke
                            // shows without the colour.
                            // (Stripes on the empty slot, or solid red.)
                            Rectangle()
                                .fill(DifferentiateWithoutColorStore.shared.isOn ? Color.clear : YieldStatusColors.over)
                                .overlay {
                                    if DifferentiateWithoutColorStore.shared.isOn {
                                        OverStripes()
                                    }
                                }
                                .frame(width: max(CGFloat(cell.overHours / target) * cellWidth * fillProgress, 0))
                                .clipShape(.rect(bottomTrailingRadius: 2, topTrailingRadius: 2))
                        }
                    }
                }
                .frame(width: cellWidth, height: 8)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .opacity(cellOpacity(for: cell))
                .animation(.easeInOut(duration: 0.2), value: selectedDay)
                .help("\(cell.label): \(cell.actualHours.formattedColon)")
            }
        }
        .frame(width: totalWidth, height: 8, alignment: .leading)
    }

    /// Per-cell strength. Under a day filter the focused day stays full
    /// and the rest fade well back so the selection reads as a spotlight;
    /// with no filter, today gets a gentle lift over the other days.
    private func cellOpacity(for cell: DayCell) -> Double {
        if let selectedDay {
            return cell.id == selectedDay ? 1.0 : 0.3
        }
        return cell.isToday ? 1.0 : 0.75
    }

    /// Format hours as "H:MM" (e.g. 3.25 → "3:15"). Tooltip-friendly.
}
