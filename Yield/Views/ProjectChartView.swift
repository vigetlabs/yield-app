import AppKit
import Charts
import SwiftUI

/// Weekly time chart: one colored line per project, hours on Y, weekdays on X.
/// Only projects with logged time this week are included.
struct ProjectChartView: View {
    let viewModel: TimeComparisonViewModel

    /// When non-nil, the chart shows only this project's data and dims the
    /// other rows in the legend. Click a legend row to isolate; click the same
    /// row again to reset back to "all."
    @State private var isolatedProjectId: Int?

    /// Drives the chart's horizontal "target" rule via the derived
    /// daily value, so a 32h/wk schedule sees the line at 6.4 not 8.
    @AppStorage(DefaultsKey.weeklyHoursTarget) private var weeklyHoursTarget = 40

    private var dailyHoursTarget: Double {
        DateHelpers.dailyHours(fromWeekly: Double(weeklyHoursTarget))
    }

    /// Chart points with non-isolated projects' hours zeroed out. Returning the
    /// full dataset (rather than filtering) keeps every ChartPoint's id stable
    /// across isolation toggles, so Swift Charts can smoothly animate the
    /// non-isolated areas collapsing to zero and the Y-axis rescaling, instead
    /// of unmounting/remounting marks abruptly.
    private func visiblePoints(
        allPoints: [TimeComparisonViewModel.ChartPoint],
        isolatedId: Int?
    ) -> [TimeComparisonViewModel.ChartPoint] {
        guard let id = isolatedId else { return allPoints }
        return allPoints.map { point in
            point.projectId == id
                ? point
                : TimeComparisonViewModel.ChartPoint(
                    id: point.id,
                    projectId: point.projectId,
                    projectName: point.projectName,
                    date: point.date,
                    dayLabel: point.dayLabel,
                    hours: 0,
                    projectLabel: point.projectLabel,
                    clientName: point.clientName
                )
        }
    }

    // MARK: - Series

    /// The plan's projects in the theme's palette slots, "Other" in
    /// the neutral colour.
    private func series(from plan: ChartSeriesPlan) -> [WeeklyAreaChart.Series] {
        let palette = YieldChartColors.current
        return plan.projects.enumerated().map { i, p in
            let color = p.id == ChartSeriesPlan.otherId || !palette.indices.contains(i)
                ? YieldChartColors.other
                : palette[i]
            return WeeklyAreaChart.Series(id: p.id, name: p.name, color: color,
                                          label: p.label, client: p.client, hours: p.hours)
        }
    }

    /// Isolation against the series list (which may include the folded
    /// "Other" id). Nil when nothing is isolated, or the isolated
    /// project no longer has data this week.
    private func activeIsolation(series: [WeeklyAreaChart.Series]) -> Int? {
        guard let id = isolatedProjectId, series.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// The week as a stacked area in the theme's palette, with a hover
    /// layer — see `WeeklyAreaChart`.
    @ViewBuilder
    var body: some View {
        let allPoints = viewModel.chartSeries
        if allPoints.isEmpty {
            emptyState
        } else {
            let plan = ChartSeriesPlan(points: allPoints, slotCount: YieldChartColors.current.count)
            let series = series(from: plan)
            let all = plan.points(allPoints)
            let isolated = activeIsolation(series: series)
            let visible = visiblePoints(allPoints: all, isolatedId: isolated)
            let days = viewModel.chartDays

            VStack(alignment: .leading, spacing: 14) {
                ZStack(alignment: .topTrailing) {
                    WeeklyAreaChart(
                        points: visible,
                        allPoints: all,
                        series: series,
                        days: days,
                        dailyTarget: dailyHoursTarget
                    )
                    // Keyed on isolation so Swift Charts animates the
                    // non-isolated segments collapsing rather than
                    // re-mounting the marks.
                    .animation(YieldMotion.layout(.easeInOut(duration: 0.25)), value: isolatedProjectId)

                    ChartExportButton {
                        exportChartAsPNG(allPoints: all, series: series, days: days)
                    }
                }

                WeeklyChartLegend(series: series, isolatedId: isolated) { id in
                    withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                        isolatedProjectId = isolatedProjectId == id ? nil : id
                    }
                }
            }
            .padding(16)
        }
    }

    @MainActor
    private func exportChartAsPNG(
        allPoints: [TimeComparisonViewModel.ChartPoint],
        series: [WeeklyAreaChart.Series],
        days: [String]
    ) {
        let view = VStack(alignment: .leading, spacing: 16) {
            Text(viewModel.weekLabel)
                .font(YieldFonts.title(16))
                .foregroundStyle(YieldColors.textPrimary)
            WeeklyAreaChart(points: allPoints, allPoints: allPoints, series: series,
                              days: days, dailyTarget: dailyHoursTarget, interactive: false)
                .frame(width: 560)
            WeeklyChartLegend(series: series, isolatedId: nil) { _ in }
        }
        .padding(24)
        .background(YieldColors.background)
        savePNG(of: view)
    }

    /// Shared save flow for either theme's export view. The image takes
    /// the panel's current appearance: `ImageRenderer` renders outside
    /// any window, so without an explicit colour scheme it falls back to
    /// light whatever the app is showing.
    @MainActor
    private func savePNG<V: View>(of view: V) {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, isDark ? .dark : .light))
        renderer.scale = 2.0
        guard let cgImage = renderer.cgImage else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "yield-chart-\(DateHelpers.weekDateStrings().start).png"
        panel.canCreateDirectories = true
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL, "public.png" as CFString, 1, nil
            ) else { return }
            CGImageDestinationAddImage(destination, cgImage, nil)
            CGImageDestinationFinalize(destination)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.largeTitle)
                .foregroundStyle(YieldColors.textSecondary)
            Text("No time logged this week yet.")
                .foregroundStyle(YieldColors.textSecondary)
                .font(YieldFonts.label(11))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}

/// The chart's "Save as PNG" button, in its top-right corner: a
/// 14pt glyph in a 28pt hit area, brightening on hover.
private struct ChartExportButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.arrow.down")
                .font(YieldFonts.system(size: 14, weight: .medium))
                .foregroundStyle(isHovered ? YieldColors.textPrimary : YieldColors.textSecondary)
                .frame(width: YieldDimensions.sized(28), height: YieldDimensions.sized(28))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Save chart as PNG")
        .onHover { isHovered = $0 }
    }
}
