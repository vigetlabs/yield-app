import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Today

/// "Today", its total against the daily target, and a thin bar split
/// into each entry's project colour, oldest first.
struct TodayBar: View {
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
struct TodayEntries: View {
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
struct StackedWeek: View {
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
struct MiniWeek: View {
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
