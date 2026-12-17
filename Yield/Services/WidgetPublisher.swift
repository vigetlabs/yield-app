import Foundation
import WidgetKit

/// Keeps the desktop widgets' snapshot in step with the view model, and
/// carries out the commands their buttons send.
///
/// Observes whatever building the snapshot reads, and on each change
/// writes it to the shared container and asks WidgetKit to reload — but
/// only when the widgets would look different. A running timer doesn't
/// count: the widgets count it up on their own (see `WidgetSnapshot`).
@MainActor
final class WidgetPublisher {
    private let viewModel: TimeComparisonViewModel
    /// What was last written; `.some(nil)` is "cleared".
    private var published: WidgetSnapshot??

    init(viewModel: TimeComparisonViewModel) {
        self.viewModel = viewModel
        observe()
        listenForCommands()
    }

    // MARK: - Snapshot

    private enum State {
        /// Signed in, first load not finished: keep what's there.
        case loading
        case signedOut
        case ready(WidgetSnapshot)
    }

    private func observe() {
        let state = withObservationTracking {
            viewModel.updateGate.readingLive {
                Self.state(of: viewModel, theme: ThemeStore.shared.theme,
                           highContrast: ContrastStore.shared.isHigh,
                           differentiateWithoutColor: DifferentiateWithoutColorStore.shared.isOn)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        switch state {
        case .loading: break
        case .signedOut: publish(nil)
        case .ready(let snapshot): publish(snapshot)
        }
    }

    private func publish(_ snapshot: WidgetSnapshot?) {
        if let published, published == snapshot { return }
        published = .some(snapshot)
        WidgetSnapshotStore.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func state(of viewModel: TimeComparisonViewModel, theme: YieldTheme,
                              highContrast: Bool, differentiateWithoutColor: Bool) -> State {
        guard viewModel.isConfigured else { return .signedOut }
        guard viewModel.lastUpdated != nil else { return .loading }
        return .ready(snapshot(of: viewModel, theme: theme, highContrast: highContrast,
                               differentiateWithoutColor: differentiateWithoutColor))
    }

    /// Internal for tests.
    static func snapshot(of viewModel: TimeComparisonViewModel, theme: YieldTheme,
                         highContrast: Bool = false,
                         differentiateWithoutColor: Bool = false) -> WidgetSnapshot {
        // Every figure to the second: sums of Harvest's hours otherwise
        // differ in the last binary place between refreshes, and each
        // difference would spend a widget reload.
        func s(_ hours: Double) -> Double { (hours * 3600).rounded() / 3600 }

        let tracking = viewModel.trackingProject
        let entry = viewModel.trackingEntry
        var timer: WidgetSnapshot.RunningTimer?
        if let tracking, let entry, let clock = viewModel.runningClockStart {
            timer = .init(
                projectId: tracking.id,
                clientName: tracking.clientName,
                projectName: tracking.displayName,
                taskName: entry.taskName,
                countingFrom: clock
            )
        }
        // Totals hold the running entry's hours as last loaded; the
        // snapshot keeps them without, and the widget adds the clock.
        let running = timer == nil ? 0 : (entry?.hours ?? 0)

        let paused = viewModel.pausedState.map { paused in
            WidgetSnapshot.PausedTimer(
                projectId: viewModel.projectStatuses.first {
                    $0.timeEntries.contains { $0.id == paused.entryId }
                }?.id,
                clientName: paused.clientName,
                projectName: paused.projectDisplayName,
                taskName: paused.taskName,
                hours: s(paused.frozenHours)
            )
        }

        // Each project's colour, as the app's chart assigns them: by
        // the week's hours, heaviest first, past the last slot folded
        // into "Other".
        let plan = ChartSeriesPlan(points: viewModel.chartSeries, slotCount: YieldChartColors.current.count)
        var slotByHarvestId: [Int: Int] = [:]
        for (index, project) in plan.projects.enumerated() where project.id != ChartSeriesPlan.otherId {
            slotByHarvestId[project.id] = index
        }
        func slot(of project: ProjectStatus) -> Int? {
            project.harvestProjectId.flatMap { slotByHarvestId[$0] }
        }

        let projects = viewModel.projectStatuses
            .filter { $0.bookedHours > 0 || $0.loggedHours > 0 }
            .sorted(by: widgetOrder)
            .prefix(8)
            .map { project in
                WidgetSnapshot.Project(
                    id: project.id,
                    clientName: project.clientName,
                    name: project.displayName,
                    bookedHours: s(project.bookedHours),
                    otherHours: s(project.loggedHours - (project.id == timer?.projectId ? running : 0)),
                    slot: slot(of: project)
                )
            }

        // Today's entries: the running one first (its time is the
        // clock's), then newest first — Harvest's ids rise with creation.
        let todayString = DateHelpers.dateFormatter.string(from: Date())
        var today: [WidgetSnapshot.Entry] = []
        for project in viewModel.projectStatuses {
            for entry in project.timeEntries where entry.date == todayString {
                let isTimer = entry.isRunning && timer != nil
                today.append(WidgetSnapshot.Entry(
                    id: entry.id,
                    projectName: project.displayName,
                    taskName: entry.taskName,
                    slot: slot(of: project),
                    otherHours: isTimer ? 0 : s(entry.hours),
                    isRunning: isTimer
                ))
            }
        }
        today.sort { ($0.isRunning ? 1 : 0, $0.id) > ($1.isRunning ? 1 : 0, $1.id) }

        // Each day's hours by colour, the running entry left out.
        var byDay: [String: [Int?: Double]] = [:]
        for project in viewModel.projectStatuses {
            let colour = slot(of: project)
            for entry in project.timeEntries where !(entry.isRunning && timer != nil) {
                byDay[entry.date, default: [:]][colour, default: 0] += entry.hours
            }
        }
        let days = viewModel.dailyHours.map { day in
            WidgetSnapshot.Day(
                id: day.id,
                label: day.dayLabel,
                otherHours: s(day.hours - (day.isToday ? running : 0)),
                isToday: day.isToday,
                segments: (byDay[day.id] ?? [:])
                    .filter { $0.value > 0 }
                    .sorted { ($0.key ?? .max) < ($1.key ?? .max) }
                    .map { WidgetSnapshot.Segment(slot: $0.key, otherHours: s($0.value)) }
            )
        }

        return WidgetSnapshot(
            theme: theme.rawValue,
            highContrast: highContrast,
            differentiateWithoutColor: differentiateWithoutColor,
            todayOtherEntries: s(viewModel.totalTodayLogged - running),
            weekOtherEntries: s(viewModel.totalLogged + viewModel.totalUnbookedLogged - running),
            weekBudget: max(viewModel.totalBooked, viewModel.weeklyHoursTarget),
            dailyTarget: viewModel.dailyHoursTarget,
            timer: timer,
            paused: paused,
            projects: Array(projects),
            today: Array(today.prefix(8)),
            days: days,
            canControl: !viewModel.isHarvestDown
        )
    }

    /// Running first; then booked projects, most time left first; then
    /// unbooked ones, most logged first.
    private static func widgetOrder(_ a: ProjectStatus, _ b: ProjectStatus) -> Bool {
        if a.isTracking != b.isTracking { return a.isTracking }
        if a.isForecasted != b.isForecasted { return a.isForecasted }
        if a.isForecasted {
            if a.remainingHours != b.remainingHours { return a.remainingHours > b.remainingHours }
        } else if a.loggedHours != b.loggedHours {
            return a.loggedHours > b.loggedHours
        }
        return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
    }

    // MARK: - Commands

    private func listenForCommands() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let publisher = Unmanaged<WidgetPublisher>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in await publisher.runWaitingCommand() }
            },
            WidgetCommandStore.notificationName as CFString,
            nil,
            .deliverImmediately
        )
        // One pressed just before launch.
        Task { await runWaitingCommand() }
    }

    /// Through the same view-model actions as the panel's controls.
    private func runWaitingCommand() async {
        guard let command = WidgetCommandStore.take(), !viewModel.isHarvestDown else { return }
        switch command {
        case .pause:
            await viewModel.pauseTimer()
        case .resume:
            await viewModel.resumeTimer()
        case .stop:
            await viewModel.stopBannerTimer()
        }
    }
}
