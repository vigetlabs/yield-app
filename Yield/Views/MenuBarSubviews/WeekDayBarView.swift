import SwiftUI

struct WeekDayBarView: View {
    let viewModel: TimeComparisonViewModel
    /// The selected day's schedule strip sits directly underneath: its
    /// tab squares off its bottom corners to run into it.
    var joinsPanelBelow = false

    /// The selected day's tab. With the schedule strip hanging from
    /// it, the tab and the strip's panel are one shape and one fill —
    /// in System the meeting colour's wash, since what the panel
    /// holds is the day's meetings.
    static func selectedFill(joined: Bool) -> Color {
        guard ThemeStore.shared.theme.usesKitStyle else { return YieldColors.surfaceActive }
        return joined ? YieldStatusColors.meeting.opacity(0.12) : YieldColors.controlAccentSubtle
    }

    private static func tabShape(joined: Bool) -> AnyShape {
        let radius = YieldRadius.button
        guard joined else { return AnyShape(RoundedRectangle(cornerRadius: radius)) }
        return AnyShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius))
    }

    var body: some View {
        // Live-ticking elapsed offset only applies to the current week.
        let isCurrent = !viewModel.isViewingOtherWeek
        // Hoisted: previously evaluated twice — once for `liveOffset`,
        // then again per-day inside the ForEach (so 8 contains-walks
        // across `projectStatuses` per render). The result is invariant
        // across the loop; capture once.
        let isAnyTracking = viewModel.projectStatuses.contains(where: { $0.isTracking })
        let liveOffset = (isCurrent && isAnyTracking) ? viewModel.elapsedOffset : 0
        let days = viewModel.displayedDailyHours
        let weekTotal = days.reduce(0) { $0 + $1.hours } + liveOffset
        // Empty days read as a dash rather than "0:00" at the same
        // weight as real numbers, and each day gets a small bar against
        // the daily target. System's labels are a point larger.
        let kit = ThemeStore.shared.theme.usesKitStyle
        let dailyTarget = DateHelpers.dailyHours(fromWeekly: viewModel.weeklyHoursTarget)
        // The bars mean *logged* time against the target, always. In a
        // future week the numbers above them are scheduled hours, and
        // filling a bar from those made a booked day look like a
        // finished one — so there the tracks stay empty (kept, not
        // hidden, so the strip doesn't change height between weeks).
        let barsShowLogged = viewModel.weekOffset <= 0

        HStack(spacing: 0) {
            ForEach(days) { day in
                let displayHours = day.hours + (day.isToday ? liveOffset : 0)
                let isFiltered = isCurrent && viewModel.dayFilter == day.id
                // System: today is a step heavier than a selected day,
                // so it stays the one that stands out when another is
                // selected. Editorial ships no weight above semibold,
                // and keeps the two alike.
                let emphasized = day.isToday || isFiltered
                let labelWeight: Font.Weight = (kit && day.isToday) ? .bold : (emphasized ? .semibold : .medium)
                let hoursWeight: Font.Weight = (kit && day.isToday) ? .semibold : (emphasized ? .medium : .regular)

                let cell = VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 3) {
                        Text(day.dayLabel)
                            .font(YieldFonts.label(kit ? 10 : 9, weight: labelWeight))
                            .foregroundStyle((day.isToday || isFiltered) ? YieldColors.textPrimary : YieldColors.textSecondary)
                        if day.isLocked {
                            Image(systemName: "lock.fill")
                                .font(YieldFonts.system(size: 7))
                                .foregroundStyle(YieldColors.textSecondary)
                                .help("This day has been submitted in Harvest")
                        }
                    }

                    HStack(spacing: 2) {
                        Text(displayHours <= 0 ? "–" : formatDayHours(displayHours))
                            .font(YieldFonts.mono(10, weight: hoursWeight))
                            .foregroundStyle((day.isToday || isFiltered) ? YieldColors.textPrimary : YieldColors.textSecondary)

                        if day.isToday && isCurrent && isAnyTracking {
                            Image(systemName: "clock")
                                .font(YieldFonts.system(size: 7))
                                .foregroundStyle(YieldColors.greenAccent)
                        }
                    }

                    DayTargetBar(
                        fraction: barsShowLogged ? displayHours / dailyTarget : 0,
                        bookedFraction: day.bookedHours / dailyTarget,
                        color: (day.isToday && isCurrent && isAnyTracking)
                            ? YieldStatusColors.under
                            : (day.isToday ? YieldColors.dayBarToday : YieldColors.idleFill)
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(isFiltered ? Self.selectedFill(joined: joinsPanelBelow) : Color.clear)
                .clipShape(Self.tabShape(joined: isFiltered && joinsPanelBelow))

                // Past/future weeks render the cell as a static label
                // (no Button) so `.disabled` doesn't dim it. Only the
                // current week is interactive.
                let spoken = spokenDay(day, hours: displayHours, logged: barsShowLogged,
                                       running: day.isToday && isCurrent && isAnyTracking)
                if isCurrent {
                    Button {
                        withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                            viewModel.toggleDayFilter(day.id)
                        }
                    } label: {
                        cell.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(bookedHelp(day.bookedHours, then: isFiltered ? "Show all projects" : "Show only \(day.dayLabel)"))
                    .accessibilityLabel(spoken)
                    .accessibilityHint(isFiltered ? "Shows every day's projects" : "Shows only this day's projects")
                    .accessibilityAddTraits(isFiltered ? .isSelected : [])
                } else {
                    cell.help(bookedHelp(day.bookedHours))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken)
                }
            }

            // Week total — doubles as "clear filter" when a day is filtered.
            let totalCell = VStack(alignment: .trailing, spacing: 4) {
                Text("Week")
                    .font(YieldFonts.label(kit ? 10 : 9, weight: .semibold))
                    .foregroundStyle(YieldColors.textSecondary)

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(formatDayHours(weekTotal))
                        .font(YieldFonts.mono(10, weight: .medium))
                        .foregroundStyle(YieldColors.textPrimary)

                    // Written the way the rows are: total / target.
                    Text("/ " + formatDayHours(viewModel.weeklyHoursTarget))
                        .font(YieldFonts.mono(10))
                        .foregroundStyle(YieldColors.textSecondary)
                }

                // The week against the weekly target, so the total
                // column lines up with the day bars beside it.
                DayTargetBar(
                    fraction: barsShowLogged ? weekTotal / max(viewModel.weeklyHoursTarget, 1) : 0,
                    bookedFraction: (viewModel.displayedWeekBookedHours ?? 0) / max(viewModel.weeklyHoursTarget, 1),
                    color: YieldColors.dayBarToday
                )
            }
            // The cell takes the width its "total / target" needs and
            // the seven days share the rest; an equal eighth of the
            // strip is too narrow for the pair.
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .help(viewModel.displayedWeekBookedHours.map {
                "\(formatDayHours($0)) booked of \(formatDayHours(viewModel.weeklyHoursTarget))"
            } ?? "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenWeek(weekTotal))

            if isCurrent && viewModel.dayFilter != nil {
                Button {
                    withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                        viewModel.clearDayFilter()
                    }
                } label: {
                    totalCell.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show all projects")
                .accessibilityLabel(spokenWeek(weekTotal))
                .accessibilityHint("Shows every day's projects")
            } else {
                totalCell
            }
        }
    }

    private func formatDayHours(_ hours: Double) -> String { hours.formattedColon }

    // MARK: - VoiceOver

    private static let spokenDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        return f
    }()

    /// "Tuesday, today. 1 hour 55 minutes logged, timer running. 8 hours
    /// booked. Submitted in Harvest." In a future week the figure is
    /// what's scheduled, as on screen.
    private func spokenDay(_ day: TimeComparisonViewModel.DayHours, hours: Double, logged: Bool, running: Bool) -> String {
        var name = DateHelpers.dateFormatter.date(from: day.id).map { Self.spokenDayFormatter.string(from: $0) } ?? day.dayLabel
        if day.isToday { name += ", today" }
        var parts = [name]
        var figure = hours <= 0
            ? (logged ? "Nothing logged" : "Nothing scheduled")
            : "\(hours.spokenDuration) \(logged ? "logged" : "scheduled")"
        if running { figure += ", timer running" }
        parts.append(figure)
        if day.bookedHours > 0 { parts.append("\(day.bookedHours.spokenDuration) booked") }
        if day.isLocked { parts.append("Submitted in Harvest") }
        return parts.joined(separator: ". ")
    }

    /// "Week. 16 hours 5 minutes of 40 hours."
    private func spokenWeek(_ weekTotal: Double) -> String {
        var text = "Week. \(weekTotal.spokenDuration) of \(viewModel.weeklyHoursTarget.spokenDuration)"
        if let booked = viewModel.displayedWeekBookedHours, booked > 0 {
            text += ". \(booked.spokenDuration) booked"
        }
        return text
    }

    /// A day cell's tooltip: its bookings, then what clicking does.
    private func bookedHelp(_ booked: Double, then action: String? = nil) -> String {
        let bookedLine = booked > 0 ? "\(formatDayHours(booked)) booked" : nil
        return [bookedLine, action].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A small bar showing hours against a target — the day strip's
/// version of the menu bar's week-bars style. Fills and stops at the
/// target; the number above it carries any excess. What Forecast
/// booked sits behind the fill as a ghost, so the logged time reads
/// against the plan.
private struct DayTargetBar: View {
    let fraction: Double
    var bookedFraction: Double = 0
    let color: Color

    private static let width: CGFloat = 30
    private static let height: CGFloat = 3

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(YieldColors.progressTrack)
            if bookedFraction > 0 {
                Capsule()
                    .fill(YieldColors.bookedGhost)
                    .frame(width: Self.width * CGFloat(min(bookedFraction, 1)))
            }
            Capsule()
                .fill(color)
                .frame(width: Self.width * CGFloat(min(max(fraction, 0), 1)))
        }
        .frame(width: Self.width, height: Self.height)
    }
}
