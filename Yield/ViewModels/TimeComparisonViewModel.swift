import CoreGraphics
import Foundation
import SwiftUI
import UserNotifications

@Observable
@MainActor
final class TimeComparisonViewModel {
    // No deinit cleanup: this VM is singleton-held by `AppState.shared`
    // for the app's lifetime, and all scheduled timers / tasks use
    // `[weak self]` so they don't keep the instance alive. The system
    // reclaims them at process termination.

    /// Stands in for the registrar `@Observable` would declare, so the
    /// closed panel isn't laid out again for every change. Anything that
    /// shows this model's figures without a window (the menu bar item,
    /// the widgets) must read them inside `updateGate.readingLive`.
    @ObservationIgnored private let _$observationRegistrar = PanelUpdateGate()
    var updateGate: PanelUpdateGate { _$observationRegistrar }

    private(set) var projectStatuses: [ProjectStatus] = []
    private(set) var totalLogged: Double = 0
    private(set) var totalBooked: Double = 0
    private(set) var totalUnbookedLogged: Double = 0
    private(set) var totalTodayLogged: Double = 0
    private(set) var dailyHours: [DayHours] = []
    private(set) var timeOffBlock: TimeOffBlock? = nil

    /// Week offset: 0 = current week, <0 = past, >0 = future.
    private(set) var weekOffset: Int = 0

    /// Cached snapshots for non-current weeks, keyed by weekOffset.
    private(set) var weekSnapshots: [Int: WeekSnapshot] = [:]

    /// Loading + error state for non-current week fetches. Kept separate
    /// from `isLoading` / `errorMessage` so the current-week state isn't
    /// disturbed when a look-ahead/back fetch is in flight.
    /// Both are kept per week: a fetch for a week the user has since
    /// navigated away from must not end the spinner, or put its error,
    /// on the week now on screen.
    private var weeksLoading: Set<Int> = []
    private var weekErrors: [Int: String] = [:]
    var isLoadingOtherWeek: Bool { weeksLoading.contains(weekOffset) }
    var otherWeekError: String? { weekErrors[weekOffset] }

    /// Snapshot of the previously-displayed week, captured just before each
    /// navigation. Used as a fallback for the project list / time off / day
    /// bar while the new week's data is loading — prevents the UI from
    /// blanking out during the fetch. The week label isn't held (it updates
    /// immediately so the user sees which week they're heading to).
    private struct TransitionSnapshot {
        var statuses: [ProjectStatus] = []
        var timeOff: TimeOffBlock? = nil
        var dailyHours: [DayHours] = []
    }
    private var transitionSnapshot: TransitionSnapshot = TransitionSnapshot()

    /// A read-only snapshot of a past or future week's project bookings +
    /// time off. Past weeks include logged hours; future weeks have only
    /// booked hours with zero logged.
    struct WeekSnapshot {
        let weekOffset: Int
        let weekLabel: String
        let weekStart: Date
        let statuses: [ProjectStatus]
        let timeOff: TimeOffBlock?
        let dailyHours: [DayHours]
    }

    struct DayHours: Identifiable {
        let id: String          // date string YYYY-MM-DD
        let dayLabel: String    // "Mon", "Tue", etc.
        let hours: Double
        let isToday: Bool
        /// True when Harvest has this day submitted or approved —
        /// see `SubmittedDays` for how empty days are judged. Drives
        /// the lock icon in the weekday strip.
        let isLocked: Bool
        /// What Forecast booked for the day, time off included — drawn
        /// as a ghost behind the day's bar.
        var bookedHours: Double = 0
    }

    /// Summary of Forecast time-off bookings for the current week. Forecast
    /// treats all time off (vacation, sick, holiday, etc.) as a single
    /// undeletable "Time Off" project with no type discriminator, so we
    /// display it generically.
    struct TimeOffBlock {
        let totalHours: Double
        let dayLabels: [String]        // e.g. ["Mon", "Tue"] — all affected weekdays
        let fullDayLabels: Set<String> // subset that are full-day blocks (allocation == 0)
    }
    private(set) var weekLabel: String = ""
    private(set) var lastUpdated: Date? = nil
    private(set) var isLoading: Bool = false
    private(set) var errorMessage: String? = nil {
        didSet {
            // Mirror user-visible errors to the local log so bug
            // reports include them. Empty strings and clears (set
            // to nil) aren't logged — they're noise.
            if let errorMessage, !errorMessage.isEmpty, errorMessage != oldValue {
                LogStore.shared.log(errorMessage)
            }
        }
    }
    private(set) var serviceErrors: [ServiceError] = [] {
        didSet {
            // Log newly-appended service errors as warnings. We use
            // a count delta rather than diffing contents — close
            // enough for an event log, avoids dragging Equatable
            // requirements through ServiceError.
            if serviceErrors.count > oldValue.count {
                let newCount = serviceErrors.count - oldValue.count
                for err in serviceErrors.suffix(newCount) {
                    LogStore.shared.log("\(err.service.rawValue): \(err.message)", category: .warning)
                }
            }
        }
    }
    /// Snapshot of harveststatus.com state, fetched on demand whenever
    /// `serviceErrors` is non-empty. Lets the error banner enrich its
    /// message with confirmed-incident context (or note when the status
    /// page reports no issues, so the user looks at their own connection
    /// / auth rather than waiting it out).
    private(set) var statusSnapshot: HarvestStatusService.Snapshot?
    private let statusService = HarvestStatusService()

    /// True when the most recent fetch attempt (hard or soft) failed due to
    /// a connectivity problem. Drives the menu bar icon, "offline" signals,
    /// freezing the elapsed timer, and hiding data that would go stale
    /// silently (Time Off bar). Flipped back to false on any successful
    /// fetch.
    private(set) var hasConnectivityError: Bool = false

    /// Count of consecutive failed soft refreshes. Used to back off the
    /// polling cadence so a long outage doesn't hammer the API every 30s.
    private var consecutiveSoftFailures: Int = 0

    /// Earliest time the next soft refresh may fire. Set when backoff
    /// extends beyond the normal 30s interval.
    private var softRefreshBackoffUntil: Date?

    /// Bumped by `resetForSignOut`. A fetch that began before a sign-out
    /// belongs to the account that just left: when it lands it must not
    /// put that account's figures, user id or errors back.
    @ObservationIgnored private var sessionGeneration = 0

    /// The full refresh now fetching, and the one waiting to start when
    /// it finishes (see `refresh()`).
    @ObservationIgnored private var runningRefresh: Task<Void, Never>?
    @ObservationIgnored private var waitingRefresh: Task<Void, Never>?

    /// When the 30s tick last tried to reload the calendar, so a fetch
    /// that keeps failing isn't retried on every tick.
    @ObservationIgnored private var lastCalendarTickAttempt: Date?

    /// Reachability monitor — triggers an immediate refresh when the
    /// machine reconnects, so the UI catches up without waiting for the
    /// next 30s tick.
    private let networkMonitor = NetworkMonitor()

    #if DEBUG
    /// Set to simulate API failures for UI testing.
    /// Options: .harvest, .forecast, or both.
    var simulateServiceFailures: Set<ServiceName> = []
    #endif

    struct ServiceError: Identifiable {
        let id = UUID()
        let service: ServiceName
        let message: String
    }

    enum ServiceName: String {
        case harvest = "Harvest"
        case forecast = "Forecast"
    }

    /// Whether Harvest API is currently unreachable (timer controls should be disabled)
    var isHarvestDown: Bool {
        serviceErrors.contains { $0.service == .harvest }
    }

    /// Kick off a status-page fetch in the background; updates
    /// `statusSnapshot` when the response lands. Silent-fails — the
    /// status page itself being down isn't something to surface.
    private func refreshStatusSnapshot() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.statusSnapshot = try? await self.statusService.fetch()
        }
    }
    /// Hours the running entry has gained on its clock since they were
    /// last loaded. See `updateElapsedOffset(at:)`.
    private(set) var elapsedOffset: Double = 0
    /// Currently-selected project list tab. Read by every view in the
    /// panel header; written only through `selectTab(_:)` to match the
    /// rest of this VM's "all mutation goes through a method" pattern.
    private(set) var selectedTab: ProjectTab = .recent
    private(set) var pausedState: PausedTimerState? = nil

    enum ProjectTab: String, CaseIterable {
        case recent, forecasted, chart
    }

    /// Per-project, per-day hours for the current week — used by the chart tab.
    struct ChartPoint: Identifiable {
        let id: String  // "\(projectId)-\(date)"
        let projectId: Int
        /// Display string already including any `[code]` prefix —
        /// flowed straight to the chart's legend / foregroundStyle
        /// `by:` value where projects are identified by name.
        let projectName: String
        let date: String       // YYYY-MM-DD
        let dayLabel: String   // "Mon", "Tue"…
        let hours: Double
        /// The project's name alone, for the legend — `projectName`
        /// carries the `[code]` prefix and stays the chart's identity.
        var projectLabel: String? = nil
        /// The project's client, shown under it in the legend.
        var clientName: String? = nil
    }

    /// Day labels on the chart's X-axis. Always Mon–Fri; Sat/Sun are only
    /// appended if someone logged time on those days.
    var chartDays: [String] {
        chartWeekDays().map(\.label)
    }

    /// Returns one point per (project, weekday) for every project that logged any
    /// hours this week. Weekend days are dropped unless time was logged on them,
    /// so the chart defaults to Mon–Fri.
    var chartSeries: [ChartPoint] {
        let weekDays = chartWeekDays()

        let projectsWithTime = projectStatuses.filter { $0.loggedHours > 0 && $0.harvestProjectId != nil }

        var points: [ChartPoint] = []
        for project in projectsWithTime {
            guard let pid = project.harvestProjectId else { continue }

            // Aggregate project's entries by date
            var hoursByDate: [String: Double] = [:]
            for entry in project.timeEntries {
                hoursByDate[entry.date, default: 0] += entry.hours
            }

            for day in weekDays {
                points.append(ChartPoint(
                    id: "\(pid)-\(day.date)",
                    projectId: pid,
                    projectName: project.displayName,
                    date: day.date,
                    dayLabel: day.label,
                    hours: hoursByDate[day.date] ?? 0,
                    projectLabel: project.projectName,
                    clientName: project.clientName
                ))
            }
        }
        return points
    }

    /// Days included on the chart. Mon–Fri always; Sat included if any hours
    /// were logged Sat or Sun (so we don't leave a gap); Sun included if Sun
    /// has any hours.
    private func chartWeekDays() -> [(date: String, label: String)] {
        let calendar = Calendar.current
        let weekStart = DateHelpers.currentWeekBounds().start
        let dayLabels = DateHelpers.weekdayLabels

        var allDays: [(date: String, label: String)] = []
        for i in 0..<7 {
            guard let date = calendar.date(byAdding: .day, value: i, to: weekStart) else { continue }
            allDays.append((DateHelpers.dateFormatter.string(from: date), dayLabels[i]))
        }

        // Sum every project's hours per day
        var hoursByDate: [String: Double] = [:]
        for project in projectStatuses {
            for entry in project.timeEntries {
                hoursByDate[entry.date, default: 0] += entry.hours
            }
        }

        let satHours = hoursByDate[allDays[5].date] ?? 0
        let sunHours = hoursByDate[allDays[6].date] ?? 0

        var days = Array(allDays.prefix(DateHelpers.workdaysPerWeek))
        if satHours > 0 || sunHours > 0 {
            days.append(allDays[5])  // Sat — include if weekend was worked at all
        }
        if sunHours > 0 {
            days.append(allDays[6])  // Sun
        }
        return days
    }

    struct PausedTimerState {
        let clientName: String?
        let projectName: String
        /// Optional Forecast project code captured at pause time so
        /// the banner can render "[02] Project Name" while paused
        /// without re-fetching ProjectStatus.
        let projectCode: String?
        let taskName: String
        let entryId: Int
        let frozenHours: Double
        /// The day (`yyyy-MM-dd`) it was paused. A pause doesn't outlive
        /// its day: see `pausedStateIsStale`.
        var pausedDay: String = DateHelpers.dateFormatter.string(from: Date())

        /// Display-friendly project name with the code prefix when set.
        var projectDisplayName: String {
            ProjectStatus.displayName(code: projectCode, project: projectName)
        }
    }

    struct IdleAlertState {
        let idleStartDate: Date       // when idle was first detected
        let entryId: Int
        let projectName: String
        let hoursAtIdleStart: Double   // entry hours of real work (before idle began)

        /// Current idle duration in minutes, updating live
        var currentIdleMinutes: Int {
            max(1, Int(Date().timeIntervalSince(idleStartDate) / 60))
        }

        /// Hours to set the entry to if removing idle time
        var adjustedHours: Double {
            max(0, hoursAtIdleStart)
        }
    }

    private(set) var idleAlertState: IdleAlertState? = nil
    /// True while `IdleAlertWindow` is presenting the alert in its own
    /// window. The panel reads this to stay out of the way: both
    /// surfaces render from `idleAlertState`, so without it you get the
    /// same alert twice — once floating, once inside the panel — which
    /// reads as a duplicate rather than one alert in two places.
    private(set) var idleAlertInWindow: Bool = false

    /// In-flight idle-time relocation. Set when the user picks "Move
    /// Time…" on the idle alert; the source entry is left untouched
    /// until the destination commit succeeds, so cancelling out of the
    /// form leaves data unchanged.
    struct PendingIdleMove {
        let sourceEntryId: Int
        let sourceAdjustedHours: Double
        let idleHours: Double
        let sourceProjectName: String

        /// The most that can be moved: everything on the source, the
        /// idle stretch and the time before it.
        var availableHours: Double { sourceAdjustedHours + idleHours }

        /// What the source is left with once `moved` hours have gone
        /// to the destination. The form starts at the idle amount, which
        /// leaves `sourceAdjustedHours`; moving less keeps the rest of
        /// the idle stretch on the source, and moving more takes from
        /// the time before it.
        func sourceHours(afterMoving moved: Double) -> Double {
            max(0, availableHours - moved)
        }

        /// The amount to move for what the form's time field holds. The
        /// field shows the idle stretch rounded to the minute, so left
        /// as it was it means the exact stretch, not the rounded one.
        func hoursToMove(entered: Double) -> Double {
            let (h, m) = idleHours.roundedHM
            let shown = Double(h) + Double(m) / 60
            if abs(entered - shown) < 0.0001 { return idleHours }
            return min(max(0, entered), availableHours)
        }
    }

    private(set) var pendingIdleMove: PendingIdleMove? = nil

    /// In-flight "move time off the current timer" flow, started from
    /// the timer banner's right-click menu (the left-it-running-through-
    /// a-meeting scenario). Unlike `PendingIdleMove` the amount is
    /// user-entered in the form, and the source hours keep ticking while
    /// the form is open — so this captures identity only, and the
    /// available/remaining math happens live at commit time.
    struct PendingTimerMove {
        let sourceEntryId: Int
        /// Source project/task ids so the form can refuse moving time
        /// onto the very timer it came from.
        let sourceProjectId: Int?
        let sourceTaskId: Int?
        let sourceProjectName: String
        let sourceTaskName: String
        /// Whether the source was running (vs paused) when the flow
        /// started — decides whether it gets restarted after its hours
        /// are adjusted.
        let sourceWasRunning: Bool
    }

    private(set) var pendingTimerMove: PendingTimerMove? = nil

    // MARK: - External timer-change detection
    //
    // Tracks the running entry across refreshes so we can notify when
    // the timer changes from outside Yield (e.g. the Harvest browser
    // extension started a new timer). User-initiated mutations call
    // `markUserTimerMutation(expecting:via:)` first so the change *they*
    // cause isn't announced — only changes we didn't make ourselves notify.
    //
    // The marker records what the running timer *should* become, so a
    // refresh is judged by content, not timing. A pass that shows the
    // expected final state is the user's action landing: consumed,
    // quiet. A pass that shows an acceptable intermediate state (a
    // two-step switch passes through "nothing running") is left alone.
    // A pass that shows anything else is announced immediately — the
    // marker never silences a change the user didn't ask for, so a
    // genuine external switch stays reactive even seconds after the
    // user's own. The deadline only retires a stale expectation (a
    // failed mutation) so it can't match a coincidental switch later.
    //
    // (Earlier designs: a one-shot flag, consumed by whichever pass ran
    // next — a stale in-flight refresh ate it and the user's own switch
    // was announced; then a time window — fixed that, but silenced any
    // change for 90s. This is the one that does neither.)
    struct UserTimerMutation {
        /// Running-entry ids a refresh may show while the action lands,
        /// including `final`. `nil` means "nothing running".
        var acceptable: Set<Int?>
        /// The state that means the action has fully landed.
        var final: Int?
        /// `true` suppresses the next change whatever it is — for the
        /// test hook, and for call sites that can't know the outcome.
        var matchesAnything = false
        let until: Date
    }
    private var hasSeenInitialTrackingState = false
    private var userTimerMutation: UserTimerMutation? = nil
    private static let userTimerMutationGrace: TimeInterval = 90

    // MARK: - Stale refreshes
    //
    // A timer action flips the UI optimistically, then reconciles with
    // its own refresh. A refresh that was already fetching when the
    // action began read the server *before* the action, and applying it
    // would put the old timer back on screen (and in the widgets) until
    // the action's refresh lands — the "switches, then flips back" bug.
    //
    // So: every action bumps `timerActionEpoch` (in
    // `markUserTimerMutation`), and a refresh whose fetch spanned a bump
    // is dropped — the action's own refresh is right behind it. And
    // while an action is between its first optimistic change and the
    // end of its reconciling refresh (`timerActionsInFlight`), the 30s
    // soft refresh and the menu-open refresh don't start at all, so none
    // can read the server halfway through a stop-then-start.

    /// Bumped whenever a user timer action begins.
    private(set) var timerActionEpoch = 0
    /// User timer actions currently running, reconciling refresh included.
    private(set) var timerActionsInFlight = 0
    /// Count of changes detected as external. Test-visible: the
    /// notification itself is suppressed under XCTest.
    private(set) var externalTimerChangeCount = 0
    private var lastTrackingEntryId: Int?
    private var lastTrackingClientName: String?
    private var lastTrackingProjectName: String?
    private var lastTrackingProjectCode: String?
    private var lastTrackingTaskName: String?

    /// Call from any user-initiated method that may change the running
    /// timer (start / stop / pause / resume / delete-running-entry / idle
    /// actions). The next refresh's change-detection sees the resulting
    /// transition as expected and skips the HUD.
    /// Record the running-entry state a user action should produce.
    /// `expecting` is the final running entry (nil: nothing running);
    /// `via` lists intermediate states a multi-step action may pass
    /// through on the server before it's done.
    private func markUserTimerMutation(expecting final: Int?, via intermediate: Set<Int?> = []) {
        timerActionEpoch &+= 1
        userTimerMutation = UserTimerMutation(
            acceptable: intermediate.union([final]),
            final: final,
            until: Date().addingTimeInterval(Self.userTimerMutationGrace)
        )
    }

    // MARK: - Optimistic timer mutations
    //
    // The Harvest start/stop endpoints take a moment to round-trip; the
    // helpers below mutate `projectStatuses` in place so the UI flips
    // immediately while the API call is still in flight. The next
    // refresh reconciles to the server state — and on API failure, the
    // mutation methods call `refresh()` from the catch branch to undo
    // any divergence.

    /// Mark `entryId` as no longer running. Updates the owning
    /// project's `isTracking` flag based on whether any other entries
    /// are still running on it.
    @MainActor
    /// Internal (vs. private) so XCTest can drive it directly.
    func optimisticallyStopEntry(_ entryId: Int) {
        for i in projectStatuses.indices {
            var didChange = false
            for j in projectStatuses[i].timeEntries.indices
                where projectStatuses[i].timeEntries[j].id == entryId {
                projectStatuses[i].timeEntries[j].isRunning = false
                didChange = true
            }
            if didChange {
                projectStatuses[i].isTracking = projectStatuses[i].timeEntries.contains { $0.isRunning }
            }
        }
        if !projectStatuses.contains(where: { $0.isTracking }) {
            stopElapsedTimer()
        }
    }

    /// Mark `entryId` as running, stop any other running entries, and
    /// reset the elapsed-offset clock. The banner will start counting
    /// from now until the refresh lands.
    @MainActor
    /// Internal (vs. private) so XCTest can drive it directly.
    func optimisticallyStartEntry(_ entryId: Int) {
        for i in projectStatuses.indices {
            var anyRunning = false
            for j in projectStatuses[i].timeEntries.indices {
                let shouldRun = projectStatuses[i].timeEntries[j].id == entryId
                if projectStatuses[i].timeEntries[j].isRunning != shouldRun {
                    projectStatuses[i].timeEntries[j].isRunning = shouldRun
                }
                if shouldRun { anyRunning = true }
            }
            projectStatuses[i].isTracking = anyRunning
                || projectStatuses[i].timeEntries.contains { $0.isRunning }
        }
        startElapsedTimer()
    }

    @MainActor
    /// Internal (vs. private) so XCTest can drive the change-detection
    /// rules directly without staging a full refresh.
    func detectExternalTimerChange() {
        let currentEntry = trackingEntry
        let currentProject = trackingProject
        let currentId = currentEntry?.id

        defer {
            lastTrackingEntryId = currentId
            lastTrackingClientName = currentProject?.clientName
            lastTrackingProjectName = currentProject?.projectName
            lastTrackingProjectCode = currentProject?.projectCode
            lastTrackingTaskName = currentEntry?.taskName
            hasSeenInitialTrackingState = true
        }

        // Skip the very first refresh — discovering an existing running
        // timer at launch isn't a "change" worth announcing.
        guard hasSeenInitialTrackingState else { return }
        // No change: nothing to announce, and the user-mutation marker
        // is left in place for the refresh that does carry the change.
        if currentId == lastTrackingEntryId { return }
        if let m = userTimerMutation {
            if Date() >= m.until {
                userTimerMutation = nil                       // stale; fall through as external
            } else if m.matchesAnything || currentId == m.final {
                userTimerMutation = nil                       // the user's action has landed
                return
            } else if m.acceptable.contains(currentId) {
                return                                        // mid-flight; keep waiting
            }
            // Anything else is not what the user asked for: announce
            // it now and keep waiting for the user's own change.
        }
        externalTimerChangeCount += 1

        // An external change voids any pending idle alert: the entry it
        // references is no longer the one running (or nothing is), so
        // its four actions would operate on a timer the user already
        // dealt with in another Harvest surface. Without this the alert
        // gets stuck — it blocks the panel, and `checkIdleTime` never
        // re-evaluates while an alert is showing.
        if idleAlertState != nil {
            #if DEBUG
            if idleAlertState != nil {
                LogStore.shared.log("[idle-diag] CLEARED by: external timer change", category: .info)
            }
            #endif
            idleAlertState = nil
        }

        if let project = currentProject, let entry = currentEntry {
            sendExternalTimerChangeNotification(
                title: "Timer started elsewhere",
                clientName: project.clientName,
                projectName: project.projectName,
                projectCode: project.projectCode,
                taskName: entry.taskName
            )
        } else if let projectName = lastTrackingProjectName {
            sendExternalTimerChangeNotification(
                title: "Timer stopped elsewhere",
                clientName: lastTrackingClientName,
                projectName: projectName,
                projectCode: lastTrackingProjectCode,
                taskName: lastTrackingTaskName
            )
        }
    }

    /// Identifier shared by all external-change notifications: a stop
    /// arriving after a start replaces the now-stale banner instead of
    /// stacking, and the panel-open handler can clear the delivered one
    /// (once you're looking at the timer state, the announcement is
    /// redundant).
    static let externalTimerChangeNotificationId = "external-timer-change"

    /// System-notification successor to the old floating HUD, so every
    /// Yield nudge rides the same channel — same Focus/DND respect,
    /// same suppression during screen sharing, same Notification
    /// Center persistence. Quiet banner, no sound: it's a passive FYI
    /// about something the user did themselves in another Harvest
    /// surface.
    @MainActor
    private func sendExternalTimerChangeNotification(
        title: String,
        clientName: String?,
        projectName: String,
        projectCode: String?,
        taskName: String?
    ) {
        if RuntimeEnvironment.isRunningTests { return }
        // Respect the user's preference (registered default: true).
        guard UserDefaults.yield.bool(forKey: DefaultsKey.timerChangeHUDEnabled) else { return }
        // Suppressed while the panel is open — the user is already
        // looking at the timer state, the announcement would be noise.
        guard !AppState.shared.isPanelOpen else { return }

        let projectDisplay = ProjectStatus.displayName(code: projectCode, project: projectName)
        let context = ProjectStatus.qualifiedName(client: clientName, project: projectDisplay)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = taskName.map { "\(context) · \($0)" } ?? context

        let request = UNNotificationRequest(
            identifier: Self.externalTimerChangeNotificationId,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Current-week day filter. When non-nil, the project list hides
    /// unbooked projects that didn't log time on that day; booked
    /// (forecasted) projects always show regardless. Set by tapping a
    /// day cell in the weekday mini-bar; cleared by tapping the same day
    /// again or tapping the "Week" total. Date string format: YYYY-MM-DD.
    private(set) var dayFilter: String? = nil

    @MainActor
    func toggleDayFilter(_ date: String) {
        dayFilter = (dayFilter == date) ? nil : date
        // The selected day's meetings are drawn under its tab.
        Task { await refreshSelectedDayCalendarIfStale() }
    }

    @MainActor
    func clearDayFilter() {
        dayFilter = nil
    }

    @MainActor
    func selectTab(_ tab: ProjectTab) {
        selectedTab = tab
    }

    var filteredStatuses: [ProjectStatus] {
        let byTab: [ProjectStatus]
        switch selectedTab {
        case .recent:
            byTab = projectStatuses
        case .forecasted:
            byTab = projectStatuses.filter { $0.bookedHours > 0 }
        case .chart:
            return []  // chart tab renders its own view; list is hidden
        }
        // Day-filter guard: validate the filter date is still within the
        // current week (protects against a lingering filter after a week
        // rollover). If stale, treat as unfiltered.
        guard let dayFilter,
              dailyHours.contains(where: { $0.id == dayFilter })
        else { return byTab }
        // Show only projects that actually logged time on the filtered
        // day — booked or not. Booked projects without time on the day
        // would be noise in this view since the day-filter is meant to
        // answer "what did I work on this day".
        return byTab.filter { project in
            project.timeEntries.contains { $0.date == dayFilter }
        }
    }

    // MARK: - Week navigation

    var isViewingOtherWeek: Bool { weekOffset != 0 }

    /// Statuses to render for the currently displayed week. For offset 0
    /// this is the live current-week data; for other offsets it's the
    /// cached snapshot, or the previous week's data (held during the
    /// fetch) if the cache isn't populated yet.
    var displayedStatuses: [ProjectStatus] {
        if weekOffset == 0 { return projectStatuses }
        if let snap = weekSnapshots[weekOffset] { return snap.statuses }
        return transitionSnapshot.statuses
    }

    /// True when any project in the displayed week logged time on a
    /// Saturday or Sunday. Drives the drawer's segmented bar to render
    /// 7 day-segments instead of 5 — week-wide, so every project's bar
    /// keeps the same grid regardless of which one worked the weekend.
    var displayedWeekHasWeekendActivity: Bool {
        // Each date once: a week has seven at most, however many entries.
        let dates = Set(displayedStatuses.lazy.flatMap(\.timeEntries).map(\.date))
        return dates.contains { string in
            guard let date = DateHelpers.dateFormatter.date(from: string) else { return false }
            return Calendar.current.isDateInWeekend(date)
        }
    }

    /// Display statuses filtered by tab / week context.
    /// - Current week: respects the Recent / Forecasted tab selection.
    /// - Future weeks: only booked projects (no logged time exists yet).
    /// - Past weeks: all projects, booked or logged-only.
    var displayedFilteredStatuses: [ProjectStatus] {
        guard weekOffset != 0 else { return filteredStatuses }
        return weekOffset > 0
            ? displayedStatuses.filter { $0.bookedHours > 0 }
            : displayedStatuses
    }

    var displayedTimeOff: TimeOffBlock? {
        // While we're showing a service-error banner, hide the Time Off row.
        // It's forward-looking Forecast data and a stale value next to the
        // banner would read as current. Gating on serviceErrors (rather
        // than any transient connectivity blip) avoids flickering the row
        // in and out during brief soft-refresh failures.
        guard serviceErrors.isEmpty else { return nil }
        if weekOffset == 0 { return timeOffBlock }
        if let snap = weekSnapshots[weekOffset] { return snap.timeOff }
        return transitionSnapshot.timeOff
    }

    /// Week label always reflects the current offset immediately, even
    /// while the new week is loading — so the user sees where they're
    /// navigating to.
    var displayedWeekLabel: String {
        if weekOffset == 0 { return weekLabel }
        return weekSnapshots[weekOffset]?.weekLabel
            ?? DateHelpers.formattedWeekRange(offset: weekOffset)
    }

    /// The displayed week's Forecast bookings, time off included — what
    /// the day strip's ghost bars add up to. Nil when nothing is booked.
    var displayedWeekBookedHours: Double? {
        let booked = displayedDailyHours.reduce(0) { $0 + $1.bookedHours }
        return booked > 0 ? booked : nil
    }

    var displayedDailyHours: [DayHours] {
        if weekOffset == 0 { return dailyHours }
        if let snap = weekSnapshots[weekOffset] { return snap.dailyHours }
        return transitionSnapshot.dailyHours
    }

    /// Capture the currently-displayed data so it can be held on screen
    /// while the next week's fetch is in flight.
    private func captureTransitionSnapshot() {
        transitionSnapshot = TransitionSnapshot(
            statuses: displayedStatuses,
            timeOff: displayedTimeOff,
            dailyHours: displayedDailyHours
        )
    }

    @MainActor
    func advanceWeek() {
        captureTransitionSnapshot()
        weekOffset += 1
        weekErrors[weekOffset] = nil
        if weekSnapshots[weekOffset] == nil {
            Task { await fetchWeek(offset: weekOffset) }
        }
    }

    @MainActor
    func goBackWeek() {
        captureTransitionSnapshot()
        weekOffset -= 1
        weekErrors[weekOffset] = nil
        if weekSnapshots[weekOffset] == nil {
            Task { await fetchWeek(offset: weekOffset) }
        }
    }

    @MainActor
    func returnToCurrentWeek() {
        weekOffset = 0
    }

    /// The currently tracking project, if any
    var trackingProject: ProjectStatus? {
        projectStatuses.first(where: { $0.isTracking })
    }

    /// The running time entry from the tracking project
    var trackingEntry: TimeEntryInfo? {
        trackingProject?.timeEntries.first(where: { $0.isRunning })
    }

    /// Whether the timer banner should be visible
    var isTimerBannerVisible: Bool {
        trackingProject != nil || pausedState != nil
    }

    /// Whether the timer is currently paused (stopped but banner still showing)
    var isTimerPaused: Bool {
        pausedState != nil && trackingProject == nil
    }

    /// Soft-refresh cadence. See `startAutoRefresh` for the reasoning.
    static let softRefreshInterval: TimeInterval = 30
    private var refreshTimer: Timer?
    private var activeRefreshTask: Task<Void, Never>?
    private var elapsedTimer: Timer?
    /// Projects we've already notified (or explicitly suppressed) for the
    /// current week. Sticky across timer stop/start cycles — only cleared on
    /// week rollover (see `currentWeekStart`). Prevents duplicate "Time's up!"
    /// alerts when a user starts, stops, or restarts a timer on a project that
    /// is already over budget.
    private var notifiedProjectIds: Set<String> = []

    /// Per-project `loggedHours` snapshot taken when the project entered
    /// the tracking state. Used by `checkBookedHoursReached` so the
    /// "Time's up!" notification only fires when this session's elapsed
    /// time crossed the booking — starting a timer on an already-over
    /// project (or having one running externally at app launch) leaves
    /// the project silently marked as notified.
    private var trackingSessionBaseline: [String: Double] = [:]
    private var idleNotificationSent: Bool = false

    /// Week-start date (Monday) for both the soft-refresh cache and the
    /// notification suppression set. When the week rolls over we clear both
    /// so stale data doesn't leak across weeks.
    private var currentWeekStart: Date?

    /// YYYY-MM-DD of the last successful hard refresh. Soft refresh skips
    /// the Forecast call by reusing `cachedTimeOffBlock` / `cachedForecastBookings`
    /// — but if the day rolls over while the app is open, day-dependent
    /// state (today's PTO, today's bookings) can go stale. Compare this
    /// against today on each soft refresh and fall back to a hard refresh
    /// when they don't match.
    private var currentRefreshDay: String?

    // Cached state from last hard refresh — used by softRefresh() to avoid
    // re-fetching Forecast data and non-today Harvest entries every 30 seconds.
    private var cachedWeekEntries: [HarvestTimeEntry] = []
    private var cachedForecastBookings: [Int: Double] = [:]
    private var cachedProjectMap: [Int: ForecastProject] = [:]
    private var cachedClientMap: [Int: ForecastClient] = [:]
    private var cachedTimeOffBlock: TimeOffBlock?
    private var cachedBookedByDate: [String: Double] = [:]
    private var cachedForecastNotes: [Int: String] = [:]
    /// The Forecast Time Off project ID, cached from the first successful
    /// refresh. Used to scope the "Everyone" (company holidays) query
    /// server-side so the response size doesn't scale with org headcount.
    /// Persisted to UserDefaults so even the first refresh after relaunch
    /// can skip the unfiltered-query cold-start penalty.
    private var cachedTimeOffProjectId: Int? {
        get { UserDefaults.yield.object(forKey: DefaultsKey.forecastTimeOffProjectId) as? Int }
        set { UserDefaults.yield.set(newValue, forKey: DefaultsKey.forecastTimeOffProjectId) }
    }
    private var cachedHarvestUserId: Int?
    private var cachedForecastPersonId: Int?
    /// Harvest project IDs the current user is an active member of —
    /// the projects they can actually log time against. `nil` means
    /// "not yet known" (don't flag anything); a populated set is
    /// authoritative. Refreshed on every hard refresh and opportunis-
    /// tically by `fetchAllProjects()` (the new-timer form), so the
    /// `.unassigned` flag clears soon after an admin adds the user.
    /// Cross-referenced against each booked project's `harvestId` to
    /// derive `ProjectStatus.harvestLinkState`. Internal (not private)
    /// only so tests can seed it; production mutates it through the
    /// refresh path and `fetchAllProjects()`.
    @ObservationIgnored
    var assignedHarvestProjectIds: Set<Int>?

    enum AuthMode {
        case oauth, pat, none
    }

    var authMode: AuthMode {
        // OAuth takes priority
        if KeychainHelper.load(key: "accessToken") != nil,
           let hId = UserDefaults.yield.string(forKey: DefaultsKey.OAuth.harvestAccountId), !hId.isEmpty,
           let fId = UserDefaults.yield.string(forKey: DefaultsKey.OAuth.forecastAccountId), !fId.isEmpty {
            return .oauth
        }
        // Fall back to PAT
        let token = Self.legacyHarvestToken() ?? ""
        let harvestId = UserDefaults.yield.string(forKey: DefaultsKey.Legacy.harvestAccountId) ?? ""
        let forecastId = UserDefaults.yield.string(forKey: DefaultsKey.Legacy.forecastAccountId) ?? ""
        if !token.isEmpty && !harvestId.isEmpty && !forecastId.isEmpty {
            return .pat
        }
        return .none
    }

    var isConfigured: Bool {
        authMode != .none
    }

    enum MenuBarIcon: Equatable {
        case calendar                      // no timer running
        case gaugeUnder(progress: Double)  // active timer, under budget (rotates)
        case gaugeOver                     // active timer, over budget
        case timer                         // active timer, unbooked project
        case paused                        // timer paused (any budget state)
        case timeOff                       // full day of PTO today, no timer
        case error                         // API error
    }

    /// True when today is a full day of Forecast time off (allocation=0) and
    /// there's no active/paused timer. Used to swap the menu bar icon for a
    /// "you're off today" signal.
    var isFullDayOffToday: Bool {
        guard let block = timeOffBlock else { return false }
        let weekday = Calendar.current.component(.weekday, from: Date())
        // Calendar weekday: Sun=1, Mon=2, ..., Sat=7
        let labels = [nil, "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        guard weekday >= 1, weekday <= 7, let label = labels[weekday] else { return false }
        return block.fullDayLabels.contains(label)
    }

    /// The project containing the paused entry, if any
    private var pausedProject: ProjectStatus? {
        guard let paused = pausedState else { return nil }
        return projectStatuses.first { project in
            project.timeEntries.contains(where: { $0.id == paused.entryId })
        }
    }

    /// User's weekly-hours target (default 40, floored at 1). Mirrored
    /// from UserDefaults into observable stored state — a computed
    /// reader would have bypassed `@Observable`'s dependency tracker,
    /// silently breaking reactivity on any surface that depends on
    /// this (`menuBarLabel`, daily target conversions, etc.).
    /// `defaultsObserver` refreshes this when the user changes the
    /// setting.
    private(set) var weeklyHoursTarget: Double = 40

    /// Derived daily-hours target.
    var dailyHoursTarget: Double {
        DateHelpers.dailyHours(fromWeekly: weeklyHoursTarget)
    }

    /// Hours logged today, the running timer's included.
    var hoursToday: Double { totalTodayLogged + elapsedOffset }

    /// What the menu bar label shows. User-configurable in Settings.
    /// Mirrored from UserDefaults into observable stored state for the
    /// same reactivity reason as `weeklyHoursTarget`.
    private(set) var menuBarLabelMode: MenuBarLabelMode = .projectTime

    /// Token from `NotificationCenter.addObserver(forName:…)`. Held so
    /// the observer's lifetime is tied to the VM (which lives for the
    /// app's lifetime as a singleton — see the no-deinit note above).
    @ObservationIgnored
    private var defaultsObserver: NSObjectProtocol?

    init() {
        Self.migrateLegacyHarvestTokenIfNeeded()
        reloadDefaults()
        restoreMeetingPromptState()
        // Re-mirror on every UserDefaults write. The handler guards
        // each property against no-op writes so identical values
        // don't fire spurious `@Observable` notifications, even
        // though `didChangeNotification` itself posts on every set.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadDefaults()
            }
        }
    }

    /// Move a pre-OAuth Harvest PAT out of plist-readable UserDefaults
    /// into the Keychain on first launch after the upgrade. Idempotent:
    /// once the Keychain entry exists the UserDefaults value is gone
    /// and this is a no-op. If the Keychain save fails (unexpected)
    /// the UserDefaults copy is preserved so the user's sign-in isn't
    /// lost — `legacyHarvestToken()` falls back to UserDefaults.
    private static func migrateLegacyHarvestTokenIfNeeded() {
        guard let token = UserDefaults.yield.string(forKey: DefaultsKey.Legacy.harvestToken),
              !token.isEmpty,
              KeychainHelper.load(key: "legacyHarvestToken") == nil else {
            return
        }
        do {
            try KeychainHelper.save(key: "legacyHarvestToken", value: token)
            UserDefaults.yield.removeObject(forKey: DefaultsKey.Legacy.harvestToken)
        } catch {
            // Leave the UserDefaults value in place — partial migration
            // would lose the user's sign-in.
        }
    }

    /// Read the legacy Harvest PAT. Prefers the Keychain (post-migration)
    /// and falls back to UserDefaults so a one-off Keychain failure or
    /// a downgrade->upgrade roundtrip doesn't lock the user out.
    private static func legacyHarvestToken() -> String? {
        KeychainHelper.load(key: "legacyHarvestToken")
            ?? UserDefaults.yield.string(forKey: DefaultsKey.Legacy.harvestToken)
    }

    private func reloadDefaults() {
        let newTarget = Double(max(UserDefaults.yield.integer(forKey: DefaultsKey.weeklyHoursTarget), 1))
        if newTarget != weeklyHoursTarget { weeklyHoursTarget = newTarget }

        let rawMode = UserDefaults.yield.string(forKey: DefaultsKey.menuBarLabelMode)
            ?? MenuBarLabelMode.projectTime.rawValue
        let newMode = MenuBarLabelMode(rawValue: rawMode) ?? .projectTime
        if newMode != menuBarLabelMode { menuBarLabelMode = newMode }

        let newCountdownMode = MeetingCountdownMode(
            rawValue: UserDefaults.yield.string(forKey: DefaultsKey.meetingCountdownMode) ?? ""
        ) ?? .default
        if newCountdownMode != meetingCountdownMode { meetingCountdownMode = newCountdownMode }

        let storedLength = UserDefaults.yield.integer(forKey: DefaultsKey.meetingCountdownTitleLength)
        let newLength = storedLength > 0 ? storedLength : MeetingCountdown.defaultTitleLength
        if newLength != meetingCountdownTitleLength { meetingCountdownTitleLength = newLength }
    }

    // MARK: - Menu bar meeting countdown

    /// The countdown's two settings, mirrored from UserDefaults by
    /// `reloadDefaults` like the menu bar's other settings.
    private(set) var meetingCountdownMode: MeetingCountdownMode = .default
    private(set) var meetingCountdownTitleLength = MeetingCountdown.defaultTitleLength

    /// Touched by the 30-second tick. The countdown's wording depends
    /// on the clock, which nothing observes; reading this where the
    /// countdown is derived is what makes the menu bar re-read it as
    /// time passes.
    private var calendarClock = Date()

    /// What the menu bar says about the calendar beside the timer
    /// graphic, or nil for nothing. Derived on each read from the
    /// event cache, the meeting link and the two settings — so it
    /// follows any of them changing without being told to.
    var menuBarMeetingStatus: MenuBarMeetingStatus? {
        _ = calendarClock
        return menuBarMeetingStatus(now: Date())
    }

    /// The selected day's meetings, laid out for the strip under the
    /// weekday tabs — or nil when no day is selected or Google
    /// Calendar isn't connected. Derived like the countdown, and
    /// follows the same tick so today's now-line moves.
    var scheduleStrip: ScheduleStrip? {
        _ = calendarClock
        return scheduleStrip(now: Date())
    }

    func scheduleStrip(now: Date) -> ScheduleStrip? {
        // Today's cache doubles as "the calendar is connected": it is
        // nil until a fetch succeeds and again once Google is signed out.
        guard let dayFilter, let today = cachedCalendarEvents,
              let day = DateHelpers.dateFormatter.date(from: dayFilter) else { return nil }
        let events = Calendar.current.isDate(day, inSameDayAs: now)
            ? today
            : otherDayCalendarEvents[dayFilter]?.events
        return ScheduleStrip(events: events, day: day, now: now)
    }

    func menuBarMeetingStatus(now: Date) -> MenuBarMeetingStatus? {
        // A timer that was started from a meeting and is still running
        // after it — the link's own title and end time, so this works
        // even when the calendar cache has gone stale.
        let linked = calendarSourceForCurrentTimer
        return MeetingCountdown.status(
            events: cachedCalendarEvents ?? [],
            now: now,
            mode: meetingCountdownMode,
            overrunSince: linked?.eventEnd,
            overrunTitle: linked?.eventTitle ?? "",
            titleLength: meetingCountdownTitleLength,
            isMuted: { [mutedMeetingsStore] in mutedMeetingsStore.isMuted(title: $0) }
        )
    }

    var menuBarLabel: String {
        guard lastUpdated != nil else { return "" }

        switch menuBarLabelMode {
        case .projectTime:      return projectTimeLabel()
        case .dayTime:          return dayTimeLabel()
        case .currentRemaining: return currentRemainingLabel()
        case .currentTimer:     return currentTimerLabel()
        case .timeLeft:         return timeLeftLabel()
        }
    }

    /// `tracked / booked` for the running project's weekly slot. Falls
    /// back to `weekTotal / weeklyBudget` (user's weekly target as floor) when no timer is
    /// running, mirroring the original menu-bar behavior.
    private func projectTimeLabel() -> String {
        if let tracking = projectStatuses.first(where: { $0.isTracking }) {
            if tracking.bookedHours == 0 {
                let entryHours = (trackingEntry?.hours ?? 0) + elapsedOffset
                let todayTotal = totalTodayLogged + elapsedOffset
                return formatPair(entryHours, todayTotal)
            }
            let tracked = tracking.loggedHours + elapsedOffset
            return formatPair(tracked, tracking.bookedHours)
        }
        if let project = pausedProject {
            if project.bookedHours == 0 {
                let entryHours = pausedState?.frozenHours ?? 0
                return formatPair(entryHours, totalTodayLogged)
            }
            return formatPair(project.loggedHours, project.bookedHours)
        }
        let allTracked = totalLogged + totalUnbookedLogged
        let budget = max(totalBooked, weeklyHoursTarget)
        return formatPair(allTracked, budget)
    }

    /// `currentEntry / todayTotal`. Both tick live while a timer runs.
    /// Falls back to `todayTotal / 8h` when nothing is running so the
    /// label still conveys day progress.
    private func dayTimeLabel() -> String {
        if let entry = trackingEntry {
            let entryHours = entry.hours + elapsedOffset
            let todayTotal = totalTodayLogged + elapsedOffset
            return formatPair(entryHours, todayTotal)
        }
        if let paused = pausedState {
            return formatPair(paused.frozenHours, totalTodayLogged)
        }
        return formatPair(totalTodayLogged, dailyHoursTarget)
    }

    /// `currentEntry / projectRemaining` for the running project. Falls
    /// back to `entryHours / todayTotal` on unbooked projects and to
    /// `weekTotal / weeklyBudget` (user's weekly target as floor) when nothing is running —
    /// mirroring `projectTimeLabel` so the two modes feel consistent.
    /// Remaining goes negative (with a leading minus) when the project
    /// is over budget; the gauge icon already signals over-state, so
    /// the negative is just the precise amount.
    private func currentRemainingLabel() -> String {
        if let tracking = projectStatuses.first(where: { $0.isTracking }) {
            let entryHours = (trackingEntry?.hours ?? 0) + elapsedOffset
            if tracking.bookedHours == 0 {
                let todayTotal = totalTodayLogged + elapsedOffset
                return formatPair(entryHours, todayTotal)
            }
            let trackedOnProject = tracking.loggedHours + elapsedOffset
            let remaining = tracking.bookedHours - trackedOnProject
            return formatPair(entryHours, remaining)
        }
        if let project = pausedProject {
            let entryHours = pausedState?.frozenHours ?? 0
            if project.bookedHours == 0 {
                return formatPair(entryHours, totalTodayLogged)
            }
            let remaining = project.bookedHours - project.loggedHours
            return formatPair(entryHours, remaining)
        }
        let allTracked = totalLogged + totalUnbookedLogged
        let budget = max(totalBooked, weeklyHoursTarget)
        return formatPair(allTracked, budget)
    }

    /// Just the current timer's hours, no denominator. A paused timer
    /// keeps showing its frozen value; once all timers are stopped, falls
    /// back to today's total so the menu bar still says something useful
    /// instead of going blank.
    private func currentTimerLabel() -> String {
        if let entry = trackingEntry {
            return formatHM(entry.hours + elapsedOffset)
        }
        if let paused = pausedState {
            return formatHM(paused.frozenHours)
        }
        return formatHM(totalTodayLogged)
    }

    /// Hours left on the timer's project ("10:48 left"), or how far
    /// past its booking ("0:40 over"). Unbooked timers have nothing to
    /// count down, so they show their own hours. With no timer set the
    /// same question is asked of the week.
    private func timeLeftLabel() -> String {
        if let tracking = projectStatuses.first(where: { $0.isTracking }) {
            if tracking.bookedHours == 0 {
                return formatHM((trackingEntry?.hours ?? 0) + elapsedOffset)
            }
            return Self.formatLeft(tracking.bookedHours - (tracking.loggedHours + elapsedOffset))
        }
        if let project = pausedProject {
            if project.bookedHours == 0 {
                return formatHM(pausedState?.frozenHours ?? 0)
            }
            return Self.formatLeft(project.bookedHours - project.loggedHours)
        }
        let allTracked = totalLogged + totalUnbookedLogged
        let budget = max(totalBooked, weeklyHoursTarget)
        return Self.formatLeft(budget - allTracked)
    }

    /// "10:48 left" for a positive remainder, "0:40 over" for a
    /// negative one. Rounds to the minute first so a remainder of a few
    /// seconds either way reads "0:00 left" rather than "0:00 over".
    nonisolated static func formatLeft(_ remaining: Double) -> String {
        remaining.formattedLeft
    }

    /// State for the ring, capsule and week-bars menu bar styles. The
    /// classic style keeps using `menuBarIcon`; the two agree on what
    /// "over" means.
    var menuBarGraphicState: MenuBarGraphicState {
        var state = MenuBarGraphicState()
        state.isStale = !serviceErrors.isEmpty || hasConnectivityError
        state.meetingDue = activeMeetingPrompt != nil
        state.meetingTimerRunning = calendarSourceForCurrentTimer != nil
        guard lastUpdated != nil else { return state }

        if let tracking = projectStatuses.first(where: { $0.isTracking }) {
            state.timer = .running
            if tracking.bookedHours > 0 {
                let logged = tracking.loggedHours + elapsedOffset
                state.tone = MenuBarGraphicState.tone(logged: logged, booked: tracking.bookedHours)
                state.progress = MenuBarGraphicState.quantize(logged / tracking.bookedHours)
            }
        } else if pausedState != nil {
            state.timer = .paused
            if let project = pausedProject, project.bookedHours > 0 {
                state.progress = MenuBarGraphicState.quantize(project.loggedHours / project.bookedHours)
            }
        } else {
            let budget = max(totalBooked, weeklyHoursTarget)
            state.progress = MenuBarGraphicState.quantize((totalLogged + totalUnbookedLogged) / budget)
            state.isTimeOff = isFullDayOffToday
        }

        // Monday…Friday against the daily target. The running timer's
        // local ticks land on today's bar so it grows between refreshes.
        let days = DateHelpers.weekDays(starting: DateHelpers.currentWeekBounds().start)
            .prefix(DateHelpers.workdaysPerWeek)
        let today = DateHelpers.dateFormatter.string(from: Date())
        var hoursByDate: [String: Double] = [:]
        for project in projectStatuses {
            for entry in project.timeEntries {
                hoursByDate[entry.date, default: 0] += entry.hours
            }
        }
        if state.timer == .running {
            hoursByDate[today, default: 0] += elapsedOffset
        }
        let target = dailyHoursTarget
        state.weekFractions = days.map { MenuBarGraphicState.quantize((hoursByDate[$0.str] ?? 0) / target) }
        state.todayIndex = days.firstIndex { $0.str == today }.map { days.distance(from: days.startIndex, to: $0) }
        return state
    }

    var menuBarIcon: MenuBarIcon {
        if !serviceErrors.isEmpty { return .error }
        // Any recent connectivity failure (hard or soft) also flips the
        // icon to error so the user can see at a glance the data is stale.
        if hasConnectivityError { return .error }
        guard lastUpdated != nil else { return .calendar }

        if let tracking = projectStatuses.first(where: { $0.isTracking }) {
            if tracking.bookedHours == 0 { return .timer }
            let effectiveLogged = tracking.loggedHours + elapsedOffset
            if effectiveLogged > tracking.bookedHours { return .gaugeOver }
            let progress = min(effectiveLogged / tracking.bookedHours, 1.0)
            return .gaugeUnder(progress: progress)
        }

        // When a timer is paused, surface a dedicated pause glyph so
        // the menu bar visually distinguishes paused from active
        // (both used to show the gauge/timer icon, distinguished
        // only by the now-removed tracking dot). The trade-off:
        // budget over/under isn't reflected in the icon while
        // paused — that context lives in the time label text
        // (e.g. "8:14 / 16:00") and the in-panel banner.
        if pausedProject != nil { return .paused }

        if isFullDayOffToday { return .timeOff }

        return .calendar
    }

    /// Classify a booked Forecast project's Harvest connection for the
    /// current user. `nil` harvestId → prospective (no Harvest project
    /// yet). Otherwise check membership against
    /// `assignedHarvestProjectIds`: if the set is unknown (not yet
    /// fetched), or the user has logged time to the project (proof of
    /// membership even if the assignments call lagged), treat as linked
    /// — never false-flag. Only a positively-known set that omits the
    /// project yields `.unassigned`.
    private func harvestLinkState(forHarvestId harvestId: Int?, logged: Double) -> ProjectStatus.HarvestLinkState {
        Self.harvestLinkState(
            forHarvestId: harvestId,
            logged: logged,
            assignedHarvestProjectIds: assignedHarvestProjectIds
        )
    }

    /// Pure classifier shared by the current-week refresh and the
    /// `buildSnapshot` look-ahead path (which has no instance access).
    /// Same rules as the instance overload above.
    static func harvestLinkState(
        forHarvestId harvestId: Int?,
        logged: Double,
        assignedHarvestProjectIds: Set<Int>?
    ) -> ProjectStatus.HarvestLinkState {
        guard let harvestId else { return .prospective }
        guard let assigned = assignedHarvestProjectIds else { return .linked }
        if assigned.contains(harvestId) || logged > 0 { return .linked }
        return .unassigned
    }

    func effectiveLoggedHours(for project: ProjectStatus) -> Double {
        // Always the week total (plus live-ticking offset when tracking).
        // A day filter changes what's shown inside the drawer via
        // visibleEntries — but the row header's hours label, progress
        // bar, and remaining-for-the-week label stay week-level so the
        // user sees the filtered day's contribution in context, not in
        // isolation.
        project.loggedHours + (project.isTracking ? elapsedOffset : 0)
    }

    /// Entries to show in the expanded drawer / segmented bar for a given
    /// project. Filtered to the selected day when a day filter is active.
    func visibleEntries(for project: ProjectStatus) -> [TimeEntryInfo] {
        guard let dayFilter else { return project.timeEntries }
        return project.timeEntries.filter { $0.date == dayFilter }
    }

    /// Hours logged on the filtered day for a project, plus the live-ticking
    /// offset when the running timer falls on that day. Returns nil when no
    /// day filter is active — callers use that signal to render the default
    /// "week / booked" label instead of "day / week-so-far".
    func dayFilteredHours(for project: ProjectStatus) -> Double? {
        guard let dayFilter else { return nil }
        let base = project.timeEntries
            .filter { $0.date == dayFilter }
            .reduce(0.0) { $0 + $1.hours }
        let runningOnFilteredDay = project.isTracking && project.timeEntries.contains {
            $0.isRunning && $0.date == dayFilter
        }
        return base + (runningOnFilteredDay ? elapsedOffset : 0)
    }

    /// Tooltip shown when hovering the menu bar icon while a timer is
    /// set — matches the banner's top-line format ("Client — Project")
    /// so the menu bar surface reveals the same identifying context
    /// the open panel shows. Nil when no timer is set.
    var menuBarTooltip: String? {
        if let tracking = trackingProject {
            return tracking.qualifiedName
        }
        if let paused = pausedState {
            return ProjectStatus.qualifiedName(client: paused.clientName, project: paused.projectName)
        }
        return nil
    }

    /// Format a "tracked / budget" pair: "7:50 / 8:00"
    private func formatPair(_ tracked: Double, _ budget: Double) -> String {
        "\(formatHM(tracked)) / \(formatHM(budget))"
    }

    /// Format raw hours: "7:50".
    private func formatHM(_ hours: Double) -> String { hours.formattedColon }

    private func makeServices() -> (HarvestService, ForecastService)? {
        switch authMode {
        case .oauth:
            let oAuth = AppState.shared.oAuthService
            guard let harvestId = UserDefaults.yield.string(forKey: DefaultsKey.OAuth.harvestAccountId),
                  let forecastId = UserDefaults.yield.string(forKey: DefaultsKey.OAuth.forecastAccountId) else {
                return nil
            }
            let tokenProvider: () async throws -> String = { try await oAuth.getAccessToken() }
            let freshTokenProvider: (String) async throws -> String = {
                try await oAuth.refreshAccessToken(replacing: $0)
            }
            return (
                HarvestService(tokenProvider: tokenProvider, freshTokenProvider: freshTokenProvider, accountId: harvestId),
                ForecastService(tokenProvider: tokenProvider, freshTokenProvider: freshTokenProvider, accountId: forecastId)
            )
        case .pat:
            guard let token = Self.legacyHarvestToken(),
                  let harvestId = UserDefaults.yield.string(forKey: DefaultsKey.Legacy.harvestAccountId),
                  let forecastId = UserDefaults.yield.string(forKey: DefaultsKey.Legacy.forecastAccountId) else {
                return nil
            }
            return (
                HarvestService(token: token, accountId: harvestId),
                ForecastService(token: token, accountId: forecastId)
            )
        case .none:
            return nil
        }
    }

    @MainActor
    func startAutoRefresh() {
        refreshTimer?.invalidate()
        activeRefreshTask?.cancel()
        // Soft refresh every 30 seconds: two lightweight API calls to pick up
        // timer state changes made outside the app. A full refresh has its
        // own triggers (launch, day or week rollover, the panel opening,
        // wake, sign-in, the user's timer actions, Harvest coming back,
        // Sync Now), so there is no periodic one.
        // 30s, not 60: a soft tick is two cheap Harvest calls (today's
        // entries + the running entry), so halving the interval costs
        // ~4 requests a minute against a limit of 100 per 15 seconds —
        // and it halves the lag on everything the tick drives, most
        // visibly the "timer started elsewhere" notification. The
        // elapsed ticker below stays at 60: it's local and adds one
        // minute per tick.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.softRefreshInterval, repeats: true) { [weak self] _ in
            // Scheduled on the main run loop, so already on the main actor.
            MainActor.assumeIsolated { self?.triggerSoftRefresh() }
            // Same cadence for the meeting-start prompt window and the
            // post-meeting overage reminder — runs regardless of
            // tracking state (unlike the elapsed ticker, which only
            // exists while a timer runs).
            Task { @MainActor in
                self?.updateMeetingPrompt()
                self?.updatePostMeetingReminder()
                self?.calendarClock = Date()
                await self?.refreshCalendarOnTick()
            }
        }

        // Fire an immediate refresh when network connectivity comes back
        // instead of waiting for the next timer tick.
        // A reconnect is strong evidence that prior failures were caused by
        // the now-resolved outage, so reset both the deadline and the
        // failure counter — otherwise the *next* failure would jump
        // straight to the 14-minute backoff tier.
        //
        // The disconnect side flips the offline signal the moment the OS
        // reports a (debounced) loss of path, so the menu bar shows the
        // stale/offline state right away rather than waiting for the next
        // soft refresh to fail. A subsequent successful fetch (triggered by
        // the reconnect handler) clears it via `noteFetchSucceeded`.
        networkMonitor.start(
            onReconnect: { [weak self] in
                guard let self else { return }
                self.softRefreshBackoffUntil = nil
                self.consecutiveSoftFailures = 0
                self.triggerSoftRefresh()
            },
            onDisconnect: { [weak self] in
                self?.hasConnectivityError = true
            }
        )

        activeRefreshTask = Task { @MainActor in
            await refresh()
        }
    }

    /// Cancels any in-flight refresh and starts a new soft-refresh task.
    /// Shared by the 30s tick and the NWPathMonitor reconnect callback.
    @MainActor
    private func triggerSoftRefresh() {
        activeRefreshTask?.cancel()
        activeRefreshTask = Task { @MainActor in
            await self.softRefresh()
        }
    }

    /// Wipe every piece of view-model state that's tied to a Harvest
    /// account so the UI lands in a clean "not signed in" state and a
    /// subsequent sign-in (potentially with a different account) can't
    /// see any leakage from the prior session. Call after
    /// `OAuthService.signOut()`.
    @MainActor
    func resetForSignOut() {
        // The 30s tick keeps running: `startAutoRefresh` is called once,
        // at launch, so stopping it here would leave the next sign-in
        // without soft refreshes, meeting prompts or the countdown until
        // a relaunch. Signed out, a tick is a no-op (`softRefresh` checks
        // `isConfigured`), as it is when the app launches signed out.
        stopElapsedTimer()

        // Whatever is still fetching belongs to the account that is
        // leaving. A soft refresh is cancelled outright; a full refresh
        // or a week fetch runs on, and the bumped generation has it
        // drop what it brings back.
        sessionGeneration &+= 1
        activeRefreshTask?.cancel()
        meetingStartCheck?.cancel()
        meetingStartCheck = nil
        meetingStartCheckDate = nil
        lastRefreshAt = nil
        consecutiveSoftFailures = 0
        softRefreshBackoffUntil = nil
        hasConnectivityError = false
        lastCalendarTickAttempt = nil

        // UI state
        projectStatuses = []
        totalLogged = 0
        totalBooked = 0
        totalUnbookedLogged = 0
        totalTodayLogged = 0
        dailyHours = []
        timeOffBlock = nil
        weekOffset = 0
        weekSnapshots.removeAll()
        transitionSnapshot = TransitionSnapshot()
        weeksLoading = []
        weekErrors = [:]
        weekLabel = ""
        lastUpdated = nil
        isLoading = false
        errorMessage = nil
        serviceErrors = []
        statusSnapshot = nil
        dayFilter = nil
        selectedTab = .recent

        // Tracking + pause + idle state
        pausedState = nil
        #if DEBUG
        if idleAlertState != nil {
            LogStore.shared.log("[idle-diag] CLEARED by: state reset", category: .info)
        }
        #endif
        idleAlertState = nil
        pendingIdleMove = nil
        pendingTimerMove = nil
        cachedCalendarEvents = nil
        calendarEventsFetchedAt = nil
        activeMeetingPrompt = nil
        meetingPromptDismissedIds.removeAll()
        meetingPromptNotifiedIds.removeAll()
        calendarSourcedTimer = nil
        activePostMeetingReminder = nil
        postMeetingDismissedIds.removeAll()
        postMeetingNotifiedIds.removeAll()
        notifiedProjectIds.removeAll()
        trackingSessionBaseline.removeAll()
        currentWeekStart = nil
        currentRefreshDay = nil
        elapsedOffset = 0

        // External-change detection state
        hasSeenInitialTrackingState = false
        userTimerMutation = nil
        lastTrackingEntryId = nil
        lastTrackingClientName = nil
        lastTrackingProjectName = nil
        lastTrackingProjectCode = nil
        lastTrackingTaskName = nil
        otherDayCalendarEvents = [:]

        // API-fetch caches
        cachedWeekEntries = []
        cachedForecastBookings = [:]
        cachedProjectMap = [:]
        cachedClientMap = [:]
        cachedTimeOffBlock = nil
        cachedBookedByDate = [:]
        cachedForecastNotes = [:]
        cachedHarvestUserId = nil
        cachedForecastPersonId = nil
        assignedHarvestProjectIds = nil
    }

    /// The running entry's clock (see `RunningClock`) and the entry it
    /// belongs to. The panel, the menu bar and the desktop widget all
    /// count from it, so they turn over to the next minute together.
    /// It moves only for a real change — an edit, a different entry —
    /// never for Harvest's 0.01h rounding.
    private(set) var runningClockStart: Date?
    private var runningClockEntryId: Int?

    /// Called on every refresh while a timer runs, and when one starts.
    /// Takes a fresh reading of the running entry's clock and, if it
    /// really moved, re-times the minute ticker to it. A ticker on an
    /// unchanged clock is left alone.
    ///
    /// It used to be rescheduled here every time. Once refreshes came
    /// every 30 seconds, that put the 60-second tick 60 seconds away
    /// again every 30, so it never fired — and the idle check, which
    /// runs on this tick, never ran: no idle alert since 1.7.2.
    @MainActor
    private func startElapsedTimer() {
        guard let entry = trackingEntry else { return }
        let now = Date()
        let reading = RunningClock.start(hours: entry.hours, at: now)
        var clockMoved = true
        if let current = runningClockStart, runningClockEntryId == entry.id,
           abs(current.timeIntervalSince(reading)) <= RunningClock.tolerance {
            clockMoved = false
        } else {
            runningClockStart = reading
            runningClockEntryId = entry.id
        }
        updateElapsedOffset(at: now)

        if elapsedTimer == nil {
            idleNotificationSent = false
        } else if !clockMoved {
            return
        }
        scheduleMinuteTicker()
    }

    /// Ticks on the running clock's turnovers, so the figure changes
    /// the moment its minute does — every 60 seconds from there.
    @MainActor
    private func scheduleMinuteTicker() {
        elapsedTimer?.invalidate()
        guard let start = runningClockStart else { return }
        let ticker = Timer(
            fire: RunningClock.nextTurnover(after: Date(), start: start),
            interval: 60,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.minuteTick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        elapsedTimer = ticker
    }

    @MainActor
    private func minuteTick() {
        // Don't advance the local tick while Harvest is confirmed
        // unreachable — the server-side timer state is unknown and
        // accumulating phantom hours would mislead the user. A
        // Forecast-only failure is fine; Harvest data is still fresh.
        if !isHarvestDown {
            updateElapsedOffset(at: Date())
            checkBookedHoursReached()
        }
        // Idle time is the Mac's, not Harvest's: check it even while
        // Harvest can't be reached.
        checkIdleTime()
    }

    /// What the running clock has added to the entry's last-loaded
    /// hours, so `entry.hours + elapsedOffset` is the clock's reading.
    /// Can dip a few seconds below zero just after a refresh, when
    /// Harvest's rounded hours run ahead of the clock.
    @MainActor
    private func updateElapsedOffset(at date: Date) {
        guard let start = runningClockStart, let entry = trackingEntry else {
            elapsedOffset = 0
            return
        }
        elapsedOffset = RunningClock.hours(at: date, start: start) - entry.hours
    }

    /// Whether the minute ticker (and the idle check on it) is
    /// scheduled. Test-only.
    var _elapsedTimerForTesting: Timer? { elapsedTimer }

    @MainActor
    private func checkIdleTime() {
        let enabled = UserDefaults.yield.bool(forKey: DefaultsKey.idleDetectionEnabled)
        guard enabled else {
            idleNotificationSent = false
            return
        }

        // Only alert when a timer is actively running
        guard let project = trackingProject,
              let entry = trackingEntry else {
            idleNotificationSent = false
            return
        }

        // Don't check if we're already showing the idle alert
        guard idleAlertState == nil else {
            return
        }

        let idleMinutes = UserDefaults.yield.integer(forKey: DefaultsKey.idleMinutes)
        let thresholdSeconds = Double(max(idleMinutes, 1)) * 60.0

        // Get system-wide idle time — shortest idle across major input types.
        // CGEventType(rawValue: ~0) (kCGAnyInputEventType) returns nil in
        // Swift because the enum has no case for that raw value, so we check
        // each input family individually and take the minimum (most recent).
        let idleSeconds: TimeInterval = [
            CGEventType.mouseMoved,
            CGEventType.leftMouseDown,
            CGEventType.rightMouseDown,
            CGEventType.keyDown,
            CGEventType.scrollWheel,
        ].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? 0

        if idleSeconds >= thresholdSeconds {
            if !idleNotificationSent {
                idleNotificationSent = true

                // Use the actual idle seconds from CGEventSource (not the threshold):
                // the check runs on the minute tick, so by the time it fires the
                // Mac may have been idle for up to a minute past the threshold.
                let hoursAtIdleStart = Self.hoursAtIdleStart(
                    entryHours: entry.hours,
                    elapsedOffset: elapsedOffset,
                    idleSeconds: idleSeconds
                )

                let name = project.qualifiedName

                idleAlertState = IdleAlertState(
                    idleStartDate: Date().addingTimeInterval(-idleSeconds),
                    entryId: entry.id,
                    projectName: name,
                    hoursAtIdleStart: hoursAtIdleStart
                )

                // Put the alert on screen in a window we own.
                //
                // This used to call `openMenuBarPanel()`, which clicked
                // the NSStatusItem button to force the MenuBarExtra
                // open. As of macOS 27 that no longer works: the click
                // lands (the button highlights) but SwiftUI never
                // creates the panel window, so the alert was staged and
                // never seen. A notification was tried next and reaches
                // the user only if they've granted the permission —
                // which, for the report that prompted this, they
                // hadn't. Our own window depends on neither.
                #if DEBUG
                LogStore.shared.log("[idle-diag] staged alert for \(name)", category: .info)
                #endif
                IdleAlertWindow.shared.show(viewModel: self)
            }
        } else {
            // User is active again — reset so we can notify next time
            if idleNotificationSent {
                idleNotificationSent = false
            }
        }
    }

    /// The running entry's hours of real work, as of the moment the user
    /// went idle: its total now, less the idle stretch.
    ///
    /// "Its total now" is the last refresh's figure plus what the local
    /// clock has added since (`elapsedOffset`). Leaving that out put the
    /// start of the idle stretch too early by however long ago the last
    /// refresh was, so removing idle time also removed that much real
    /// work: under a minute as a rule, up to about 14 while refreshes
    /// are backing off.
    nonisolated static func hoursAtIdleStart(entryHours: Double, elapsedOffset: Double, idleSeconds: TimeInterval) -> Double {
        max(0, entryHours + elapsedOffset - idleSeconds / 3600)
    }

    // MARK: - Idle Alert Actions

    /// Whether the entry the idle alert references is still actually
    /// running on Harvest right now. Returns false if the entry was
    /// stopped externally (Harvest web, Harvest for iOS, another
    /// device) since the alert appeared.
    @MainActor
    private func isEntryStillRunning(_ entryId: Int) -> Bool {
        projectStatuses.contains { project in
            project.timeEntries.contains { $0.id == entryId && $0.isRunning }
        }
    }

    /// Continue timing but subtract the idle time from the entry.
    /// If the entry was stopped externally since the alert appeared,
    /// just dismiss the alert — there's nothing to adjust. On any
    /// other failure, surface the error and dismiss the alert anyway
    /// so the user isn't stuck staring at a modal they can't
    /// resolve.
    @MainActor
    func idleContinueAndRemoveTime() async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let alert = idleAlertState,
              let (harvestService, _) = makeServices() else { return }

        do {
            markUserTimerMutation(expecting: alert.entryId, via: [nil])
            await refresh()

            guard isEntryStillRunning(alert.entryId) else {
                idleDismiss()
                return
            }

            markUserTimerMutation(expecting: alert.entryId, via: [nil])
            _ = try await harvestService.stopTimer(entryId: alert.entryId)
            do {
                _ = try await harvestService.updateTimeEntry(entryId: alert.entryId, hours: alert.adjustedHours, notes: nil)
            } catch {
                // Update failed — restart timer to avoid leaving it stopped
                _ = try? await harvestService.restartTimer(entryId: alert.entryId)
                throw error
            }
            _ = try await harvestService.restartTimer(entryId: alert.entryId)
            idleDismiss()
            await refresh()
        } catch {
            errorMessage = "Failed to adjust idle time: \(error.localizedDescription)"
            idleDismiss()
        }
    }

    /// Stop the timer and subtract the idle time. Same external-
    /// change + always-dismiss behavior as
    /// `idleContinueAndRemoveTime`.
    @MainActor
    func idleStopAndRemoveTime() async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let alert = idleAlertState,
              let (harvestService, _) = makeServices() else { return }

        do {
            markUserTimerMutation(expecting: nil)
            await refresh()

            guard isEntryStillRunning(alert.entryId) else {
                idleDismiss()
                return
            }

            markUserTimerMutation(expecting: nil)
            _ = try await harvestService.stopTimer(entryId: alert.entryId)
            _ = try await harvestService.updateTimeEntry(entryId: alert.entryId, hours: alert.adjustedHours, notes: nil)
            idleDismiss()
            pausedState = nil
            await refresh()
        } catch {
            errorMessage = "Failed to adjust idle time: \(error.localizedDescription)"
            idleDismiss()
        }
    }

    /// Set by `IdleAlertWindow` as it opens and closes.
    @MainActor
    func setIdleAlertInWindow(_ showing: Bool) {
        idleAlertInWindow = showing
    }

    /// Keep all the time (including idle) and dismiss
    @MainActor
    func idleDismiss() {
        #if DEBUG
        if idleAlertState != nil {
            LogStore.shared.log("[idle-diag] CLEARED by: idleDismiss (keep all time)", category: .info)
        }
        #endif
        idleAlertState = nil
        idleNotificationSent = false
    }

    /// Start an idle-move flow: capture the idle hours and source-entry
    /// info into `pendingIdleMove`, then dismiss the idle alert. The
    /// source entry isn't touched until the destination commit succeeds,
    /// so cancelling the form is a no-op on data.
    @MainActor
    func idleStartMove() {
        guard let alert = idleAlertState else { return }
        let idleHours = max(0, Date().timeIntervalSince(alert.idleStartDate) / 3600)
        pendingIdleMove = PendingIdleMove(
            sourceEntryId: alert.entryId,
            sourceAdjustedHours: alert.adjustedHours,
            idleHours: idleHours,
            sourceProjectName: alert.projectName
        )
        #if DEBUG
        if idleAlertState != nil {
            LogStore.shared.log("[idle-diag] CLEARED by: idleStartMove (routing to move form)", category: .info)
        }
        #endif
        idleAlertState = nil
        idleNotificationSent = false
    }

    /// Cancel an in-progress idle move without touching any data.
    @MainActor
    func idleMoveCancel() {
        pendingIdleMove = nil
    }

    /// Add `hours` (the form's amount, the idle stretch unless the user
    /// changed it) to an existing time entry, then subtract them from
    /// the source. Destination-first so a cancel or network failure
    /// leaves the user with extra time on the source (visible and easy
    /// to fix) rather than missing time. Takes the move struct
    /// explicitly so the form can dismiss (which clears
    /// `pendingIdleMove`) before invoking this.
    @MainActor
    func idleMoveAddToExisting(_ move: PendingIdleMove, entryId: Int, hours: Double) async {
        // Onto the timer it came from: nothing to move.
        guard entryId != move.sourceEntryId else { return }
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let (harvestService, _) = makeServices() else { return }

        // The destination's hours are set, not added to, so they have to
        // be known. If the entry isn't in what's loaded, look again
        // after a refresh, and stop there if it still isn't: writing
        // "0 + the moved time" over it would wipe what it held.
        if entryInfo(entryId) == nil { await refresh() }
        guard let target = entryInfo(entryId) else {
            errorMessage = "Couldn't find that entry to add the time to. Nothing was moved."
            return
        }

        do {
            _ = try await harvestService.updateTimeEntry(entryId: entryId, hours: target.hours + hours, notes: nil)

            do {
                try await takeFromIdleSource(move, hours: hours, harvestService: harvestService)
            } catch {
                errorMessage = "Idle time was added to the destination, but the source timer could not be reduced. Edit it manually."
            }

            await refresh()
        } catch {
            errorMessage = "Failed to move idle time: \(error.localizedDescription)"
        }
    }

    /// Create a brand-new time entry for `hours` (the form's amount, the
    /// idle stretch unless the user changed it), then subtract them from
    /// the source. Always today (idle moves are constrained to the
    /// current day).
    @MainActor
    func idleMoveCreateNew(_ move: PendingIdleMove, projectId: Int, taskId: Int, hours: Double, notes: String?) async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let (harvestService, _) = makeServices() else { return }

        do {
            _ = try await harvestService.createTimeEntry(
                projectId: projectId,
                taskId: taskId,
                hours: hours,
                notes: notes,
                spentDate: nil
            )

            do {
                try await takeFromIdleSource(move, hours: hours, harvestService: harvestService)
            } catch {
                errorMessage = "Idle time was logged on the destination, but the source timer could not be reduced. Edit it manually."
            }

            await refresh()
        } catch {
            errorMessage = "Failed to move idle time: \(error.localizedDescription)"
        }
    }

    /// Take `hours` off the timer an idle move came from.
    ///
    /// That timer is normally still running, and it has kept running
    /// since the idle alert measured it. Setting its hours to a figure
    /// worked out back then dropped everything logged since: the time
    /// spent in the form landed on neither entry. So the timer is
    /// stopped first. Harvest answers a stop with the entry's exact
    /// total, the moved hours come off that, and it is restarted.
    ///
    /// A source that has stopped in the meantime has a total that isn't
    /// changing, so what's loaded is right; only if it can't be found at
    /// all does the alert's own arithmetic stand in.
    @MainActor
    private func takeFromIdleSource(_ move: PendingIdleMove, hours: Double, harvestService: HarvestService) async throws {
        let sourceId = move.sourceEntryId
        guard isEntryStillRunning(sourceId) else {
            let remaining = entryInfo(sourceId).map { max(0, $0.hours - hours) }
                ?? move.sourceHours(afterMoving: hours)
            _ = try await harvestService.updateTimeEntry(entryId: sourceId, hours: remaining, notes: nil)
            return
        }

        markUserTimerMutation(expecting: sourceId, via: [nil])
        let stopped = try await harvestService.stopTimer(entryId: sourceId)
        do {
            _ = try await harvestService.updateTimeEntry(
                entryId: sourceId,
                hours: max(0, stopped.hours - hours),
                notes: nil
            )
        } catch {
            // Don't leave the timer stopped over a failed adjustment.
            _ = try? await harvestService.restartTimer(entryId: sourceId)
            throw error
        }
        _ = try await harvestService.restartTimer(entryId: sourceId)
    }

    /// A loaded time entry, by id.
    private func entryInfo(_ entryId: Int) -> TimeEntryInfo? {
        projectStatuses.lazy.flatMap(\.timeEntries).first { $0.id == entryId }
    }

    // MARK: - Timer move (banner right-click → "Move Time…")

    /// Begin a timer-move flow from the banner's current entry — the
    /// running timer when active, the paused entry otherwise. Captures
    /// identity only; nothing is touched until a commit succeeds, so
    /// cancelling the form is a no-op on data.
    @MainActor
    func startTimerMove() {
        if let project = trackingProject, let entry = trackingEntry {
            pendingTimerMove = PendingTimerMove(
                sourceEntryId: entry.id,
                sourceProjectId: project.harvestProjectId,
                sourceTaskId: entry.taskId,
                sourceProjectName: project.displayName,
                sourceTaskName: entry.taskName,
                sourceWasRunning: true
            )
        } else if let paused = pausedState, !refuseIfLocked(paused.entryId) {
            let entry = projectStatuses
                .flatMap(\.timeEntries)
                .first(where: { $0.id == paused.entryId })
            pendingTimerMove = PendingTimerMove(
                sourceEntryId: paused.entryId,
                sourceProjectId: entry?.harvestProjectId,
                sourceTaskId: entry?.taskId,
                sourceProjectName: paused.projectDisplayName,
                sourceTaskName: paused.taskName,
                sourceWasRunning: false
            )
        }
    }

    /// Begin a move from any of today's entries — the drawer's Move
    /// Time. Same flow as the banner's: the form presents when
    /// `pendingTimerMove` is set, and `commitTimerMove` already handles
    /// a source that isn't running (it just adjusts the hours). A
    /// running source is restarted after, exactly as from the banner.
    @MainActor
    func startTimerMove(from entry: TimeEntryInfo) {
        guard !entry.isLocked else { return }
        let project = projectStatuses.first(where: { $0.harvestProjectId == entry.harvestProjectId })
        pendingTimerMove = PendingTimerMove(
            sourceEntryId: entry.id,
            sourceProjectId: entry.harvestProjectId,
            sourceTaskId: entry.taskId,
            sourceProjectName: project?.displayName ?? "",
            sourceTaskName: entry.taskName,
            sourceWasRunning: entry.isRunning
        )
    }

    /// Cancel an in-progress timer move without touching any data.
    @MainActor
    func timerMoveCancel() {
        pendingTimerMove = nil
    }

    /// The source timer's current total — the ceiling on how much can
    /// be moved. Live: includes the local elapsed offset while the
    /// source is still running, so it keeps ticking under the open form.
    func timerMoveAvailableHours(_ move: PendingTimerMove) -> Double {
        if let entry = projectStatuses
            .flatMap(\.timeEntries)
            .first(where: { $0.id == move.sourceEntryId }) {
            return entry.hours + (entry.isRunning ? elapsedOffset : 0)
        }
        // Paused entries can drop out of `projectStatuses` edge cases;
        // the frozen banner total is the same number the user is seeing.
        return pausedState?.frozenHours ?? 0
    }

    /// Move `hoursToMove` from the source timer to (projectId, taskId)
    /// today. Merges into the most recent existing entry on the
    /// destination when there is one (Harvest's own same-task-same-day
    /// behavior), otherwise creates a new entry. Destination-first, like
    /// the idle move: a failure after the destination lands leaves extra
    /// time on the source — visible and easy to fix — never missing time.
    ///
    /// `switchTimer: false` → the source keeps its state (running keeps
    /// running at the reduced total; paused stays paused).
    /// `switchTimer: true`  → the source stops and the destination's
    /// timer starts.
    @MainActor
    func commitTimerMove(
        _ move: PendingTimerMove,
        projectId: Int,
        taskId: Int,
        hoursToMove: Double,
        notes: String?,
        switchTimer: Bool
    ) async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let (harvestService, _) = makeServices() else { return }

        // Clamp against the live source total at commit time — the form
        // validated against a number that has kept ticking since.
        let available = timerMoveAvailableHours(move)
        let moved = min(hoursToMove, available)
        guard moved > 0 else { return }
        var newSourceHours = max(0, available - moved)

        let todayString = DateHelpers.dateFormatter.string(from: Date())
        let existingDest = entries(projectId: projectId, taskId: taskId, on: todayString)
            .filter { $0.id != move.sourceEntryId }
            .max(by: { $0.id < $1.id })

        // Final state by mode; a switch is re-marked below once the
        // destination entry's id is known.
        markUserTimerMutation(
            expecting: switchTimer ? nil : (move.sourceWasRunning ? move.sourceEntryId : trackingEntry?.id),
            via: [nil]
        )

        do {
            let destEntryId: Int
            if let existing = existingDest {
                // The moved time's notes lead the entry's, on their own
                // line. nil omits the field and preserves the existing
                // notes untouched.
                let mergedNotes = Self.notes(existing.notes, prepending: notes)
                if existing.isRunning {
                    // Moving a stopped entry's time onto the running
                    // timer. Its loaded hours are as old as the last
                    // refresh, and setting them from that dropped what
                    // it had logged since. Stop it for its exact total,
                    // add to that, and start it again (a switch restarts
                    // it below instead).
                    let stopped = try await harvestService.stopTimer(entryId: existing.id)
                    do {
                        _ = try await harvestService.updateTimeEntry(
                            entryId: existing.id,
                            hours: stopped.hours + moved,
                            notes: mergedNotes
                        )
                    } catch {
                        _ = try? await harvestService.restartTimer(entryId: existing.id)
                        throw error
                    }
                    if !switchTimer {
                        _ = try await harvestService.restartTimer(entryId: existing.id)
                    }
                } else {
                    _ = try await harvestService.updateTimeEntry(
                        entryId: existing.id,
                        hours: existing.hours + moved,
                        notes: mergedNotes
                    )
                }
                destEntryId = existing.id
            } else {
                let created = try await harvestService.createTimeEntry(
                    projectId: projectId,
                    taskId: taskId,
                    hours: moved,
                    notes: notes
                )
                destEntryId = created.id
            }
            // Real tracked time landed on the destination — feed the
            // soft-favorite inference like the other create paths.
            ProjectTaskHistoryStore.shared.record(projectId: projectId, taskId: taskId)
            settlePostMeetingReminderForMove(move)
            if switchTimer {
                markUserTimerMutation(expecting: destEntryId, via: [nil, move.sourceWasRunning ? move.sourceEntryId : nil])
            }

            do {
                // Stop the source before setting its hours so the PATCH
                // semantics never depend on Harvest's behavior for
                // updating a running entry.
                // The stop also returns the source's exact total, which
                // is a truer figure to take the moved time from than the
                // local clock's.
                if move.sourceWasRunning {
                    let stopped = try await harvestService.stopTimer(entryId: move.sourceEntryId)
                    newSourceHours = max(0, stopped.hours - moved)
                }
                _ = try await harvestService.updateTimeEntry(
                    entryId: move.sourceEntryId,
                    hours: newSourceHours,
                    notes: nil
                )

                if switchTimer {
                    _ = try await harvestService.restartTimer(entryId: destEntryId)
                    pausedState = nil
                } else if move.sourceWasRunning {
                    _ = try await harvestService.restartTimer(entryId: move.sourceEntryId)
                } else if let paused = pausedState, paused.entryId == move.sourceEntryId {
                    // Paused source stays paused — refreeze the banner's
                    // total at the reduced amount.
                    pausedState = PausedTimerState(
                        clientName: paused.clientName,
                        projectName: paused.projectName,
                        projectCode: paused.projectCode,
                        taskName: paused.taskName,
                        entryId: paused.entryId,
                        frozenHours: newSourceHours,
                        pausedDay: paused.pausedDay
                    )
                }
            } catch {
                errorMessage = "Time was added to the destination, but the source timer could not be adjusted. Edit it manually."
            }

            await refresh()
        } catch {
            errorMessage = "Failed to move time: \(error.localizedDescription)"
            await refresh()
        }
    }

    // MARK: - Calendar event cache

    /// Today's Google Calendar events, fetched in the background so the
    /// event picker opens instantly instead of showing a spinner on
    /// every visit. `nil` = never fetched (or Google disconnected) —
    /// the picker falls back to an inline fetch with its loading UI.
    private(set) var cachedCalendarEvents: [CalendarEvent]? = nil
    private var calendarEventsFetchedAt: Date? = nil

    /// Events for days of this week other than today, by day
    /// ("YYYY-MM-DD"), fetched when the day is selected in the weekday
    /// bar. Kept apart from today's cache, which the prompts, the
    /// reminders and the menu bar countdown all read as "today".
    private var otherDayCalendarEvents: [String: DayCalendarEvents] = [:]

    private struct DayCalendarEvents {
        let events: [CalendarEvent]
        let fetchedAt: Date
    }

    /// How long a fetch is good for. The 30s tick reloads the calendar
    /// once it is older than this (`refreshCalendarOnTick`).
    private static let calendarCacheLifetime: TimeInterval = 240

    private func makeCalendarService() -> GoogleCalendarService {
        let auth = AppState.shared.googleAuthService
        return GoogleCalendarService(tokenProvider: { try await auth.getAccessToken() })
    }

    /// The cache needs replacing when it's older than ~4 minutes or was
    /// fetched on a previous day (it holds *today's* events).
    private var calendarCacheIsStale: Bool {
        guard let fetchedAt = calendarEventsFetchedAt else { return true }
        return Date().timeIntervalSince(fetchedAt) > Self.calendarCacheLifetime
            || !Calendar.current.isDateInToday(fetchedAt)
    }

    /// Fetch today's events into the cache, throwing on failure — the
    /// picker's cold-open path uses this directly so it can render its
    /// error states (reconnect / unreachable) with a retry.
    @MainActor
    func fetchAndCacheCalendarEvents() async throws {
        let events = try await makeCalendarService().fetchEvents()
        cachedCalendarEvents = events
        calendarEventsFetchedAt = Date()
    }

    /// Fetch the selected day's events for the strip under its tab,
    /// unless it is today (the cache above has those) or what is held
    /// is still fresh. Best-effort, like today's: a failure keeps
    /// whatever was there.
    @MainActor
    func refreshSelectedDayCalendarIfStale() async {
        guard let dayFilter, cachedCalendarEvents != nil,
              let day = DateHelpers.dateFormatter.date(from: dayFilter),
              !Calendar.current.isDateInToday(day) else { return }
        if let held = otherDayCalendarEvents[dayFilter],
           Date().timeIntervalSince(held.fetchedAt) <= Self.calendarCacheLifetime { return }
        guard let events = try? await makeCalendarService().fetchEvents(on: day) else { return }
        otherDayCalendarEvents[dayFilter] = DayCalendarEvents(events: events, fetchedAt: Date())
    }

    /// "Sync Now" in Settings: a full refresh that also reloads the
    /// calendar. An ordinary refresh leaves the calendar alone while
    /// its cache is under four minutes old, which is what makes a
    /// meeting accepted a moment ago slow to appear.
    @MainActor
    func syncNow() async {
        calendarEventsFetchedAt = nil
        otherDayCalendarEvents = [:]
        await refresh()
    }

    /// The 30s tick's calendar reload. Only full refreshes used to
    /// reload it, and with the panel closed and no timer action there
    /// are none: a meeting added or moved during the morning never
    /// prompted, and the menu bar counted down to the old schedule.
    /// Fetches only when the cache has gone stale (every four minutes),
    /// and not more than once in two minutes when that fetch fails.
    @MainActor
    private func refreshCalendarOnTick() async {
        guard AppState.shared.googleAuthService.isAuthenticated, calendarCacheIsStale else { return }
        if let last = lastCalendarTickAttempt, Date().timeIntervalSince(last) < 120 { return }
        lastCalendarTickAttempt = Date()
        await refreshCalendarEventsIfStale()
    }

    /// Best-effort background revalidation: skips when Google isn't
    /// connected or the cache is still fresh; failures keep the previous
    /// cache (stale events beat a spinner). Called from the refresh
    /// cycle and when the picker opens onto cached data.
    @MainActor
    func refreshCalendarEventsIfStale() async {
        guard AppState.shared.googleAuthService.isAuthenticated else {
            cachedCalendarEvents = nil
            calendarEventsFetchedAt = nil
            otherDayCalendarEvents = [:]
            return
        }
        await refreshSelectedDayCalendarIfStale()
        guard calendarCacheIsStale else { return }
        try? await fetchAndCacheCalendarEvents()
        // Fresh events can open (or close) a prompt window — a meeting
        // added minutes ago should prompt on this same cycle.
        updateMeetingPrompt()
    }

    // MARK: - Meeting-start timer prompts

    /// The calendar event the panel's prompt bar is currently offering
    /// to start a timer for. Nil when no event is in its prompt window
    /// (or prompts are disabled / the event was dismissed / muted /
    /// already being timed).
    private(set) var activeMeetingPrompt: CalendarEvent? = nil

    /// Events dismissed from the bar (the × button, or acted on through
    /// the form), with when — dismiss means dismissed, the same event
    /// never re-prompts, a relaunch included. Kept for a day by
    /// `meetingPromptStateStore`: Google event ids are per-instance,
    /// so tomorrow's standup is a different id anyway.
    @ObservationIgnored private var meetingPromptDismissedIds: [String: Date] = [:] {
        didSet { saveMeetingPromptState() }
    }

    /// Events whose start notification already fired — once per event,
    /// a relaunch included.
    @ObservationIgnored private var meetingPromptNotifiedIds: [String: Date] = [:] {
        didSet { saveMeetingPromptState() }
    }

    /// Store seams for the prompt engine. Production uses the shared
    /// singletons; tests inject non-persisted instances so exercising
    /// mute/memory rules can't write into the user's real UserDefaults.
    @ObservationIgnored var meetingHistoryStore: MeetingHistoryStore = .shared
    @ObservationIgnored var mutedMeetingsStore: MutedMeetingsStore = .shared
    /// Where the prompt's dismissals and notifications are kept between
    /// launches. The shared store keeps nothing under XCTest.
    @ObservationIgnored var meetingPromptStateStore: MeetingPromptStateStore = .shared
    @ObservationIgnored private var isRestoringMeetingPromptState = false

    /// Pick the prompt's saved dismissals and notifications back up.
    /// Called from `init`; internal so tests can call it after swapping
    /// in a scratch store.
    @MainActor
    func restoreMeetingPromptState(now: Date = Date()) {
        let state = meetingPromptStateStore.load(now: now)
        isRestoringMeetingPromptState = true
        meetingPromptDismissedIds = state.dismissed
        meetingPromptNotifiedIds = state.notified
        isRestoringMeetingPromptState = false
    }

    private func saveMeetingPromptState() {
        guard !isRestoringMeetingPromptState else { return }
        meetingPromptStateStore.save(.init(
            dismissed: meetingPromptDismissedIds,
            notified: meetingPromptNotifiedIds
        ))
    }

    /// How long after its start an event keeps prompting. Past this,
    /// a prompt is more likely noise than help — Move Time covers the
    /// discovered-it-late case.
    private static let meetingPromptWindowAfterStart: TimeInterval = 30 * 60
    /// How long before its start an event may begin prompting.
    private static let meetingPromptWindowBeforeStart: TimeInterval = 2 * 60

    private var meetingPromptsEnabled: Bool {
        UserDefaults.yield.object(forKey: DefaultsKey.meetingPromptsEnabled) as? Bool ?? true
    }

    /// Re-evaluate which event (if any) should be prompting right now.
    /// Runs on the 30s soft-refresh cadence and after the calendar
    /// cache updates. Fires the start notification once per event.
    @MainActor
    func updateMeetingPrompt(now: Date = Date()) {
        guard meetingPromptsEnabled,
              AppState.shared.googleAuthService.isAuthenticated,
              let events = cachedCalendarEvents else {
            activeMeetingPrompt = nil
            return
        }

        let candidate = events.first { event in
            meetingPromptEligible(event, now: now)
        }
        // Animate only real appearance/disappearance/replacement so the
        // bar fades if the panel happens to be open at the minute tick;
        // same-event re-evaluations stay transaction-free.
        if candidate?.id != activeMeetingPrompt?.id {
            withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                activeMeetingPrompt = candidate
            }
        }

        // The bar may show up to two minutes early, but the banner says
        // "Meeting started", so it waits for the actual start. Before
        // then, re-check at the start itself instead of on the next
        // 30s tick. If the user acts on the bar first, the event stops
        // being eligible and no banner is sent.
        guard let candidate, meetingPromptNotifiedIds[candidate.id] == nil else { return }
        if now >= candidate.start {
            meetingPromptNotifiedIds[candidate.id] = now
            sendMeetingStartNotification(for: candidate)
        } else {
            scheduleMeetingStartCheck(at: candidate.start)
        }
    }

    /// One pending wake-up at an upcoming meeting's start.
    @ObservationIgnored private var meetingStartCheck: Task<Void, Never>? = nil
    @ObservationIgnored private var meetingStartCheckDate: Date? = nil

    @MainActor
    private func scheduleMeetingStartCheck(at start: Date) {
        guard meetingStartCheckDate != start else { return }
        meetingStartCheck?.cancel()
        meetingStartCheckDate = start
        meetingStartCheck = Task { @MainActor [weak self] in
            let delay = start.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, let self else { return }
            self.meetingStartCheckDate = nil
            self.updateMeetingPrompt()
        }
    }

    /// The suppression gauntlet. An event prompts only when every
    /// reason to stay quiet fails:
    /// - untitled events have no identity to remember or mute
    /// - inside the window: shortly before start until 30 min after
    ///   (and never past the event's end)
    /// - not dismissed this session, not permanently muted
    /// - not already being timed — the running timer is linked to
    ///   this event, or its notes carry the title on a line of their
    ///   own (covers timers started via the form, and a relaunch
    ///   mid-meeting, when the session's dismissals are gone)
    ///
    /// A timer that is merely on the meeting's usual project and task
    /// no longer keeps the prompt quiet. That is the back-to-back case
    /// — a second 1:1 starting while the first one's timer still runs
    /// — and staying silent there left the second meeting off the
    /// entry's notes and the first one's reminder to fire in the
    /// middle of it. The prompt shows instead, offering to add the
    /// meeting to the running timer (`meetingPromptJoinsRunningTimer`).
    ///
    /// Internal (vs. private) so XCTest can drive the gauntlet directly
    /// without the auth/enabled gates `updateMeetingPrompt` adds.
    func meetingPromptEligible(_ event: CalendarEvent, now: Date) -> Bool {
        guard !event.summary.isEmpty else { return false }
        let windowStart = event.start.addingTimeInterval(-Self.meetingPromptWindowBeforeStart)
        let windowEnd = min(event.end, event.start.addingTimeInterval(Self.meetingPromptWindowAfterStart))
        guard now >= windowStart, now < windowEnd else { return false }
        guard meetingPromptDismissedIds[event.id] == nil else { return false }
        guard !mutedMeetingsStore.isMuted(title: event.summary) else { return false }

        guard calendarSourceForCurrentTimer?.eventId != event.id else { return false }
        return !Self.notes(trackingEntry?.notes, carry: event.summary)
    }

    /// True when the prompt's meeting belongs on the timer that is
    /// already running: same project and task as the meeting's memory.
    /// The bar then offers "Add to Timer" — the title goes onto the
    /// running entry's notes and the meeting link moves to this event —
    /// rather than starting or moving anything.
    var meetingPromptJoinsRunningTimer: Bool {
        guard let event = activeMeetingPrompt,
              let entry = trackingEntry,
              let memory = meetingHistoryStore.lookup(title: event.summary) else { return false }
        return entry.harvestProjectId == memory.projectId && entry.taskId == memory.taskId
    }

    /// Whether `notes` already has `title` on a line of its own.
    static func notes(_ notes: String?, carry title: String) -> Bool {
        let key = MeetingHistoryStore.normalize(title)
        guard let notes, !key.isEmpty else { return false }
        return notes.split(whereSeparator: \.isNewline)
            .contains { MeetingHistoryStore.normalize(String($0)) == key }
    }

    /// `existing` with `addition` as its first line — how several
    /// meetings on one task end up listed in a single entry, newest
    /// first, so the timer bar (which shows the start of the notes)
    /// names the meeting being timed rather than the day's first. A
    /// title the notes already carry further down is moved up instead
    /// of listed twice. Nil when there is nothing to write: no
    /// addition, or it already leads.
    static func notes(_ existing: String?, prepending addition: String?) -> String? {
        guard let addition = addition?.trimmingCharacters(in: .whitespacesAndNewlines),
              !addition.isEmpty else { return nil }
        guard let existing, !existing.isEmpty else { return addition }

        let key = MeetingHistoryStore.normalize(addition)
        var lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if !key.isEmpty,
           let index = lines.firstIndex(where: { MeetingHistoryStore.normalize($0) == key }) {
            guard index > 0 else { return nil }
            lines.insert(lines.remove(at: index), at: 0)
            return lines.joined(separator: "\n")
        }
        return addition + "\n" + existing
    }

    /// Hours elapsed since the prompt event started — the amount the
    /// bar offers to move off the running timer. Zero before start.
    func meetingPromptElapsedHours(now: Date = Date()) -> Double {
        guard let event = activeMeetingPrompt else { return 0 }
        return max(0, now.timeIntervalSince(event.start) / 3600)
    }

    /// The amount a meeting-prompt start should move off the running
    /// timer, or nil when the prompt should just start a timer. This is
    /// the single rule behind the bar's label, the panel's routing and
    /// the remembered-meeting instant path — they used to each decide
    /// separately, and disagreed: the label switched to "Start & move"
    /// at one minute while the routing switched at one second, so for
    /// the first minute "Start Timer" opened the move form with 0:00
    /// prefilled and both commit buttons disabled.
    ///
    /// Three conditions, all required: a timer is running; the meeting
    /// has been going at least a minute; and the amount, clamped to
    /// what that timer actually holds, is itself at least a minute. The
    /// clamp matters when the timer started after the meeting did —
    /// moving "time since the meeting began" would exceed the timer and
    /// the form's ceiling would silently disable the commit.
    func meetingPromptMoveHours(now: Date = Date()) -> Double? {
        // Joining the running timer: there is nothing to move onto
        // itself.
        guard !meetingPromptJoinsRunningTimer else { return nil }
        guard let entry = trackingEntry else { return nil }
        let elapsed = meetingPromptElapsedHours(now: now)
        guard elapsed * 60 >= 1 else { return nil }
        let available = entry.hours + elapsedOffset
        let amount = min(elapsed, available)
        guard amount * 60 >= 1 else { return nil }
        return amount
    }

    /// Dismiss the current prompt (the bar's ×) — that event stays
    /// quiet for the rest of the session.
    @MainActor
    func dismissMeetingPrompt() {
        guard let event = activeMeetingPrompt else { return }
        meetingPromptDismissedIds[event.id] = Date()
        activeMeetingPrompt = nil
    }

    /// Finalize a prompt the user *acted on* through the form — the
    /// same finality as the ×, but deferred to the moment a commit
    /// actually lands. Backing out of the form without committing
    /// leaves the prompt alone, so the bar is still there on return.
    @MainActor
    func finalizeMeetingPromptAction(for event: CalendarEvent) {
        meetingPromptDismissedIds[event.id] = Date()
        if activeMeetingPrompt?.id == event.id {
            activeMeetingPrompt = nil
        }
    }

    /// "Don't prompt for meetings like this" — permanently mute the
    /// event's title. Managed (undoable) from the Calendar settings card.
    @MainActor
    func muteMeetingPrompt() {
        guard let event = activeMeetingPrompt else { return }
        mutedMeetingsStore.mute(title: event.summary)
        activeMeetingPrompt = nil
    }

    /// The bar's Start Timer action, for events meeting history can
    /// resolve. Three shapes, one outcome — the meeting ends up on
    /// today's entry for its task, its title on a line of the notes:
    /// - the running timer is already on that task → add the title
    ///   and take over the meeting link, nothing else changes
    /// - another timer is running and the event already started → move
    ///   the elapsed-since-start time onto the meeting's entry and
    ///   switch the timer to it (the timeline reads as if you switched
    ///   at the event's start)
    /// - otherwise → resume today's entry for the pair, or create one
    /// Returns false when there's no memory for the title — the caller
    /// routes to the form instead (first encounters train the memory).
    @MainActor
    func startTimerForMeetingPrompt() async -> Bool {
        guard let event = activeMeetingPrompt,
              let memory = meetingHistoryStore.lookup(title: event.summary) else { return false }

        let moveHours = meetingPromptMoveHours()
        meetingHistoryStore.record(notes: event.summary, projectId: memory.projectId, taskId: memory.taskId)
        // Full dismissal (not just clearing): this instant path *is*
        // the commit — it must not resurface for this event, even if
        // the start fails and the suppression rules can't see a
        // matching timer on the next tick.
        finalizeMeetingPromptAction(for: event)

        // Hand the meeting link to this event *before* the start, not
        // after. With the prompt gone, an earlier meeting's link on the
        // still-running timer would otherwise be judged on its own
        // again while the start is in flight — and a 1:1 that ended a
        // while ago would announce "timer still running" in the moment
        // its successor takes over. The link binds to the entry as soon
        // as the start shows up running (`reconcileMeetingLink`).
        noteCalendarSourcedTimer(event: event, projectId: memory.projectId, taskId: memory.taskId)

        // Built directly (not via `startTimerMove()` → `pendingTimerMove`)
        // — that state's non-nil presents the timer-move form, which
        // this path must never flash.
        if let moveHours, let project = trackingProject, let entry = trackingEntry {
            let move = PendingTimerMove(
                sourceEntryId: entry.id,
                sourceProjectId: project.harvestProjectId,
                sourceTaskId: entry.taskId,
                sourceProjectName: project.displayName,
                sourceTaskName: entry.taskName,
                sourceWasRunning: true
            )
            await commitTimerMove(
                move,
                projectId: memory.projectId,
                taskId: memory.taskId,
                hoursToMove: moveHours,
                notes: event.summary,
                switchTimer: true
            )
            return true
        }
        await startOrJoinTimer(projectId: memory.projectId, taskId: memory.taskId, notes: event.summary)
        return true
    }

    /// The entries logged to a project and task on one day — the pool
    /// "one entry per task per day" is chosen from.
    func entries(projectId: Int, taskId: Int, on date: String) -> [TimeEntryInfo] {
        projectStatuses
            .first(where: { $0.harvestProjectId == projectId })?
            .timeEntries
            .filter { $0.taskId == taskId && $0.date == date } ?? []
    }

    /// Start timing `projectId`/`taskId` on today's entry for that pair
    /// when there is one, adding `notes` as the first line; create an entry
    /// only when there isn't. One entry per task per day is what the
    /// "Start & move" path has always produced — this makes a plain
    /// meeting start agree with it, so whether a second 1:1 joins the
    /// first one's entry no longer depends on what happened to be
    /// running when it began.
    ///
    /// If that entry is the one already running, only the notes change.
    @MainActor
    func startOrJoinTimer(projectId: Int, taskId: Int, notes: String?) async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        let today = DateHelpers.dateFormatter.string(from: Date())
        let candidates = entries(projectId: projectId, taskId: taskId, on: today)
        guard let existing = candidates.first(where: { $0.isRunning })
                ?? candidates.max(by: { $0.id < $1.id }),
              let (harvestService, _) = makeServices() else {
            await startNewTimer(projectId: projectId, taskId: taskId, notes: notes)
            return
        }

        let mergedNotes = Self.notes(existing.notes, prepending: notes)

        if existing.isRunning {
            guard let mergedNotes else { return }
            do {
                _ = try await harvestService.updateTimeEntry(entryId: existing.id, notes: mergedNotes)
            } catch {
                errorMessage = error.localizedDescription
            }
            await refresh()
            return
        }

        markUserTimerMutation(expecting: existing.id, via: [nil])
        pausedState = nil
        // Snapshot before the optimistic flip clears it.
        let previouslyRunningEntryId = trackingEntry?.id
        optimisticallyStartEntry(existing.id)

        do {
            if let prev = previouslyRunningEntryId {
                _ = try await harvestService.stopTimer(entryId: prev)
            }
            if let target = projectStatuses.first(where: { $0.harvestProjectId == projectId }) {
                suppressBookedHoursNotificationIfOver(target)
            }
            if let mergedNotes {
                _ = try await harvestService.updateTimeEntry(entryId: existing.id, notes: mergedNotes)
            }
            _ = try await harvestService.restartTimer(entryId: existing.id)
            ProjectTaskHistoryStore.shared.record(projectId: projectId, taskId: taskId)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
            await refresh()  // reconcile — undo the optimistic start if the API never landed
        }
    }

    /// Meeting-start nudge. A quiet banner (no sound): the panel bar
    /// carries the actions; this just catches the eye. Suppressed
    /// under XCTest like the other notification senders.
    @MainActor
    private func sendMeetingStartNotification(for event: CalendarEvent) {
        if RuntimeEnvironment.isRunningTests { return }
        // Notchbar, when it can show it, carries the bar's main action on the alert itself.
        let alert = NotchbarBridge.Alert(
            id: "meeting-start-\(event.id)-\(Int(Date().timeIntervalSince1970))",
            text: event.summary.isEmpty ? "Meeting starting" : "\(event.summary) starting",
            detail: meetingPromptJoinsRunningTimer ? "Add it to your timer" : nil,
            actions: [.init(title: "Not Now"),
                      .init(title: meetingPromptJoinsRunningTimer ? "Add to Timer" : "Start Timer",
                            url: WidgetLink.meetingStart(eventId: event.id).absoluteString)])
        if NotchbarBridge.announce(alert, self) { return }
        let content = UNMutableNotificationContent()
        content.title = "Meeting started"
        content.body = meetingPromptJoinsRunningTimer
            ? "\(event.summary) — open Yield to add it to your timer."
            : "\(event.summary) — open Yield to start a timer."
        let request = UNNotificationRequest(
            identifier: "meeting-start-\(event.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Post-meeting overage reminders

    /// A running timer that was started from a calendar event — via the
    /// meeting prompt bar, the event picker's quick actions, or a form
    /// commit prefilled from an event. Recorded so the app can notice
    /// when the meeting has ended but its timer is still going.
    struct CalendarSourcedTimer: Codable, Equatable {
        let eventId: String
        let eventTitle: String
        let eventStart: Date
        let eventEnd: Date
        /// Destination the timer landed on. Only used to find the entry
        /// the first time it is seen running; after that the link is
        /// `entryId`.
        let projectId: Int
        let taskId: Int
        /// The Harvest entry the start produced — the link itself. Nil
        /// only until that entry is first seen running (the refresh
        /// after a start can fail and leave it unknown for a tick).
        /// Binding to the entry rather than its project and task is
        /// what lets the link survive a pause, a relaunch, or a refresh
        /// that briefly shows nothing running.
        var entryId: Int? = nil
        /// The reminder for this event has been answered (dismissed, or
        /// its extra time moved) — don't raise it again.
        var reminderSettled: Bool = false
        /// The overage notification has been sent. Saved with the link
        /// so a relaunch doesn't send it a second time.
        var reminderNotified: Bool = false

        /// Whether `entry` is the one this link is tied to.
        func matches(_ entry: TimeEntryInfo) -> Bool {
            matches(entryId: entry.id, projectId: entry.harvestProjectId, taskId: entry.taskId)
        }

        /// The rule itself: the bound entry if there is one, otherwise
        /// the project and task the start landed on.
        func matches(entryId id: Int, projectId: Int?, taskId: Int?) -> Bool {
            if let entryId { return id == entryId }
            return projectId == self.projectId && taskId == self.taskId
        }

        /// The event's intended length in decimal hours — shown in the
        /// timer banner so a meeting timer carries its expected size.
        var eventDurationHours: Double {
            eventEnd.timeIntervalSince(eventStart) / 3600
        }
    }

    private(set) var calendarSourcedTimer: CalendarSourcedTimer? = nil {
        didSet {
            if calendarSourcedTimer != oldValue {
                meetingLinkStore.save(calendarSourcedTimer)
            }
        }
    }

    /// Where the link is kept between launches. Tests pass a scratch
    /// suite; the shared store keeps nothing under XCTest.
    @ObservationIgnored var meetingLinkStore: MeetingTimerLinkStore = .shared

    /// A restored link older than this is dropped unread — the meeting
    /// was hours ago and whatever is running now isn't it.
    static let meetingLinkMaxAge: TimeInterval = 12 * 3600

    /// Pick the saved link back up after a relaunch. Called as the
    /// first load lands, not at init: until there is data, "nothing is
    /// running" only means nothing has loaded, and a link restored
    /// earlier would have to be shielded from being judged against
    /// that. Nothing reads the link before then — every use of it
    /// needs a running entry. Internal so tests can call it after
    /// swapping in a scratch store.
    @MainActor
    func restoreMeetingLink(now: Date = Date()) {
        guard let link = meetingLinkStore.load() else { return }
        guard now.timeIntervalSince(link.eventEnd) < Self.meetingLinkMaxAge else {
            meetingLinkStore.save(nil)
            return
        }
        if link.reminderSettled { postMeetingDismissedIds.insert(link.eventId) }
        if link.reminderNotified { postMeetingNotifiedIds.insert(link.eventId) }
        calendarSourcedTimer = link
    }

    /// The reminder the panel's bar is currently showing: the meeting
    /// ended a while ago and its timer is still running. Nil until the
    /// overage passes the threshold (or after dismissal/resolution).
    private(set) var activePostMeetingReminder: CalendarSourcedTimer? = nil

    /// Events whose reminder was dismissed (the bar's × or acting on
    /// it). Held for the session; the live link carries its own
    /// `reminderSettled` so a relaunch reseeds this for it.
    private var postMeetingDismissedIds: Set<String> = []

    /// Events whose overage notification already fired — once per event.
    private var postMeetingNotifiedIds: Set<String> = []

    /// Threshold seam: minutes the meeting end must be exceeded by
    /// before the reminder fires. Production reads the idle-detection
    /// minutes setting — deliberately the same knob, since both answer
    /// "how long before Yield suspects you forgot the timer". Tests
    /// inject a fixed value so the user's real setting can't leak in.
    @ObservationIgnored var postMeetingReminderMinutes: () -> Int = {
        max(UserDefaults.yield.integer(forKey: DefaultsKey.idleMinutes), 1)
    }

    /// Enabled seam, same shape as the threshold: production reads the
    /// Settings toggle (default on); tests inject a fixed value so the
    /// user's real preference can't leak in.
    @ObservationIgnored var postMeetingRemindersEnabled: () -> Bool = {
        UserDefaults.yield.object(forKey: DefaultsKey.postMeetingRemindersEnabled) as? Bool ?? true
    }

    /// Record that the currently-starting timer came from a calendar
    /// event. Safe to call before or after the start commits: a link
    /// whose entry hasn't been seen running yet waits for it.
    /// Untitled events have nothing to show in a reminder, and an
    /// already-ended meeting is a deliberate after-the-fact timer —
    /// neither arms the reminder.
    @MainActor
    func noteCalendarSourcedTimer(event: CalendarEvent, projectId: Int, taskId: Int, now: Date = Date()) {
        guard !event.summary.isEmpty, now < event.end else { return }
        var link = CalendarSourcedTimer(
            eventId: event.id,
            eventTitle: event.summary,
            eventStart: event.start,
            eventEnd: event.end,
            projectId: projectId,
            taskId: taskId
        )
        // If the entry the start produced is already the one running,
        // tie the link to it now. Otherwise `reconcileMeetingLink`
        // binds it when that entry shows up.
        if let entry = trackingEntry, link.matches(entry) {
            link.entryId = entry.id
        }
        calendarSourcedTimer = link
    }

    /// The calendar event behind the currently *running* timer, if the
    /// running timer is still the one a calendar start landed on. Drives
    /// the banner's meeting indicator. Nil while that entry isn't the
    /// one running — validation is per-read so the record can never
    /// decorate an unrelated timer — and back again if it resumes.
    var calendarSourceForCurrentTimer: CalendarSourcedTimer? {
        guard let source = calendarSourcedTimer,
              let entry = trackingEntry,
              source.matches(entry) else { return nil }
        return source
    }

    /// Bring the link up to date with what is running: bind the entry
    /// id the first time that entry is seen, and let go of the link
    /// once it can no longer matter. `calendarSourceForCurrentTimer`
    /// is the read side.
    ///
    /// The entry not running used to end the link on the spot, and one
    /// bad tick — a pause, or a refresh that failed after the start —
    /// ended it for good. Now two cases wait instead, for as long as
    /// the meeting is still on:
    /// - the entry was paused here (a pause says "I'll be back")
    /// - the entry hasn't been seen running yet (the start's refresh
    ///   failed; it binds when the entry shows up)
    ///
    /// Anything else is the user moving on — the timer stopped, or
    /// switched to something else — and ends the link. That matters
    /// for time tracked to the same entry afterwards: stop when the
    /// meeting wraps up, restart the entry later to carry on with the
    /// task, and it is an ordinary timer, not the meeting again. The
    /// entry id says *which* entry; the stop is what says the meeting
    /// part of it is over.
    @MainActor
    private func reconcileMeetingLink(now: Date) {
        guard let link = calendarSourcedTimer else { return }
        if let entry = trackingEntry, link.matches(entry) {
            if link.entryId == nil { calendarSourcedTimer?.entryId = entry.id }
            return
        }
        let waiting = link.entryId == nil || pausedState?.entryId == link.entryId
        if waiting, now < link.eventEnd { return }
        calendarSourcedTimer = nil
    }

    /// Re-evaluate whether the post-meeting reminder should be showing.
    /// Runs on the 30-second tick and as each refresh lands. Fires the
    /// overage notification once per event.
    @MainActor
    func updatePostMeetingReminder(now: Date = Date()) {
        // The meeting's own entry must be the one running. Stopped,
        // paused, or switched — externally or in-app — means there's
        // nothing to remind about right now.
        reconcileMeetingLink(now: now)
        guard let source = calendarSourceForCurrentTimer else {
            clearPostMeetingReminder()
            return
        }

        // The setting gate sits *after* the running-timer validation so
        // a stale source is still cleaned up while reminders are off —
        // the banner's meeting indicator reads the same record.
        //
        // One calendar bar at a time: while a meeting-start prompt is
        // up (a new event began — its "Start & move" resolves the
        // over-running timer too), the reminder stays quiet and its
        // notification is deferred. It surfaces on a later tick if the
        // prompt passes or is dismissed with the overage still live.
        // On the tick `updateMeetingPrompt` runs just before this, so
        // the prompt state read here is current; after a refresh it is
        // at most one tick old.
        guard postMeetingRemindersEnabled(),
              activeMeetingPrompt == nil,
              !postMeetingDismissedIds.contains(source.eventId) else {
            clearPostMeetingReminder()
            return
        }

        let threshold = Double(postMeetingReminderMinutes()) * 60.0
        let due = now.timeIntervalSince(source.eventEnd) >= threshold

        if due != (activePostMeetingReminder != nil) {
            withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                activePostMeetingReminder = due ? source : nil
            }
        }

        if due, !postMeetingNotifiedIds.contains(source.eventId) {
            postMeetingNotifiedIds.insert(source.eventId)
            calendarSourcedTimer?.reminderNotified = true
            sendPostMeetingNotification(for: source)
        }
    }

    private func clearPostMeetingReminder() {
        guard activePostMeetingReminder != nil else { return }
        withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
            activePostMeetingReminder = nil
        }
    }

    /// A committed move off the armed meeting timer settles the
    /// post-meeting question — the user just consciously adjusted that
    /// timer, so never re-remind for its event. Deliberately keeps the
    /// armed record itself: Move & Keep leaves the meeting timer
    /// running and its banner indicator should survive; a switch
    /// clears the record via the running-timer validation instead.
    /// Internal (vs. private) so XCTest can drive it without the API
    /// round-trip `commitTimerMove` wraps around it.
    @MainActor
    func settlePostMeetingReminderForMove(_ move: PendingTimerMove) {
        guard let source = calendarSourcedTimer,
              source.matches(entryId: move.sourceEntryId,
                             projectId: move.sourceProjectId,
                             taskId: move.sourceTaskId) else { return }
        postMeetingDismissedIds.insert(source.eventId)
        calendarSourcedTimer?.reminderSettled = true
        clearPostMeetingReminder()
    }

    /// Hours elapsed since the reminded meeting ended — the amount the
    /// bar offers to move off the running timer.
    func postMeetingOverageHours(now: Date = Date()) -> Double {
        guard let source = activePostMeetingReminder else { return 0 }
        return max(0, now.timeIntervalSince(source.eventEnd) / 3600)
    }

    /// Dismiss the reminder (the bar's ×). The event never re-reminds
    /// this session, and the armed record is dropped with it. Acting
    /// on the bar instead routes through the form and settles on
    /// commit — see `settlePostMeetingReminderForMove`.
    @MainActor
    func dismissPostMeetingReminder() {
        guard let source = activePostMeetingReminder ?? calendarSourcedTimer else { return }
        postMeetingDismissedIds.insert(source.eventId)
        calendarSourcedTimer = nil
        activePostMeetingReminder = nil
    }

    /// Post-meeting overage nudge. Quiet like the meeting-start one:
    /// the panel bar carries the Move action; this catches the eye.
    @MainActor
    private func sendPostMeetingNotification(for source: CalendarSourcedTimer) {
        if RuntimeEnvironment.isRunningTests { return }
        // Clicking the alert itself opens the panel, where the bar offers to move the extra time.
        let alert = NotchbarBridge.Alert(
            id: "post-meeting-\(source.eventId)-\(Int(Date().timeIntervalSince1970))",
            text: source.eventTitle.isEmpty ? "Meeting ended" : "\(source.eventTitle) ended",
            detail: "Timer still running",
            actions: [.init(title: "Keep Going"), .init(title: "Stop", url: WidgetLink.stop.absoluteString)])
        if NotchbarBridge.announce(alert, self) { return }
        let content = UNMutableNotificationContent()
        content.title = "Meeting ended — timer still running"
        content.body = "\(source.eventTitle) is over. Open Yield to move the extra time."
        let request = UNNotificationRequest(
            identifier: "post-meeting-\(source.eventId)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// If the project is already at or over its booked budget, mark it as already-notified
    /// so starting a timer on it doesn't fire a duplicate notification.
    private func suppressBookedHoursNotificationIfOver(_ project: ProjectStatus) {
        guard project.bookedHours > 0, project.loggedHours >= project.bookedHours else { return }
        notifiedProjectIds.insert(project.id)
    }

    @MainActor
    /// Internal (vs. private) so XCTest can drive it directly.
    func checkBookedHoursReached() {
        for project in projectStatuses where project.isTracking {
            guard project.bookedHours > 0,
                  !notifiedProjectIds.contains(project.id) else { continue }

            // The session baseline is captured when the project first
            // becomes tracking. If it was already over before this
            // session, silently mark notified — the user already knows.
            let baseline = trackingSessionBaseline[project.id] ?? project.loggedHours
            if baseline >= project.bookedHours {
                notifiedProjectIds.insert(project.id)
                continue
            }

            let effective = effectiveLoggedHours(for: project)
            if effective >= project.bookedHours {
                notifiedProjectIds.insert(project.id)
                sendBookedHoursNotification(for: project)
            }
        }
    }

    @MainActor
    private func sendBookedHoursNotification(for project: ProjectStatus) {
        // No-op under XCTest so unit tests can drive
        // `checkBookedHoursReached` without scheduling real
        // user-visible notifications.
        if RuntimeEnvironment.isRunningTests { return }
        let content = UNMutableNotificationContent()
        content.title = "Time's up!"
        let hours = project.bookedHours == project.bookedHours.rounded()
            ? String(format: "%.0f", project.bookedHours)
            : String(format: "%.1f", project.bookedHours)
        content.body = "\(project.qualifiedName): You've reached your booked hours (\(hours)h)"
        content.sound = .default
        let alert = NotchbarBridge.Alert(
            id: "booked-hours-\(project.id)-\(Int(Date().timeIntervalSince1970))",
            text: "Time's up", detail: "\(project.qualifiedName) · \(hours)h booked",
            actions: [.init(title: "Got it")])
        if NotchbarBridge.announce(alert, self) {
            NSSound(named: "Glass")?.play()
            return
        }

        let request = UNNotificationRequest(
            identifier: "booked-hours-\(project.id)",
            content: content,
            trigger: nil  // deliver immediately
        )
        UNUserNotificationCenter.current().add(request)
    }

    private static let iso8601Parser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func makeEntryInfos(from entries: [HarvestTimeEntry]) -> [TimeEntryInfo] {
        entries.compactMap { entry in
            guard let taskId = entry.task?.id ?? entry.taskAssignment?.task?.id else { return nil }
            let startedAt = entry.timerStartedAt.flatMap { iso8601Parser.date(from: $0) }
            return TimeEntryInfo(
                id: entry.id,
                harvestProjectId: entry.project.id,
                taskId: taskId,
                taskName: entry.task?.name ?? entry.taskAssignment?.task?.name ?? "Unknown Task",
                hours: entry.hours,
                date: entry.spentDate,
                isRunning: entry.isRunning,
                notes: entry.notes,
                timerStartedAt: startedAt,
                isLocked: entry.isSubmitted
            )
        }.sorted { a, b in
            // Newest day first so today's entries sit at the top of the
            // drawer (the active timer naturally ends up there). Within a
            // day, longer entries first.
            if a.date != b.date { return a.date > b.date }
            return a.hours > b.hours
        }
    }

    /// Summarize time-off assignments that fall within the current week.
    /// Returns nil when no matching assignments exist (or no "Time Off"
    /// project was found in Forecast).
    ///
    /// Forecast conventions we handle:
    /// - Full-day time off → `allocation == 0` with a date range. We assume
    ///   a standard 8h workday so the hours total still reads sensibly,
    ///   especially when mixed with partial-day blocks in the same week.
    /// - Partial-day time off → `allocation` holds seconds-per-day. We sum
    ///   it directly.
    /// - Weekends are skipped because they're not work days.
    /// Shared project sort: alphabetical by client name, then project
    /// name — booked and logged-only projects intermingle so the list
    /// reads as one alphabetical sweep. Deliberately stable (no
    /// tracking or recency component) so the list doesn't reshuffle
    /// between refreshes.
    static func projectSortOrder(_ a: ProjectStatus, _ b: ProjectStatus) -> Bool {
        let aClient = a.clientName ?? ""
        let bClient = b.clientName ?? ""
        if aClient != bClient {
            return aClient.localizedCaseInsensitiveCompare(bClient) == .orderedAscending
        }
        return a.projectName.localizedCaseInsensitiveCompare(b.projectName) == .orderedAscending
    }

    /// Aggregate non-empty assignment notes by project ID. Multiple
    /// assignments against the same project (e.g. split across days) get
    /// their notes joined with a blank line between. Time-off and
    /// projectless assignments are skipped.
    private static func aggregateNotesByProject(
        assignments: [ForecastAssignment],
        timeOffProjectId: Int?
    ) -> [Int: String] {
        var collected: [Int: [String]] = [:]
        for assignment in assignments {
            guard let projectId = assignment.projectId,
                  projectId != timeOffProjectId,
                  let note = assignment.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !note.isEmpty
            else { continue }
            collected[projectId, default: []].append(note)
        }
        return collected.mapValues { $0.joined(separator: "\n\n") }
    }

    /// Forecast's bookings per day (YYYY-MM-DD), time off included. A
    /// full day off (allocation 0) counts as `fullDayHours`. Weekdays
    /// only — the days a project's booked total counts — so a week's
    /// days add up to its bookings plus its time off.
    static func bookedHoursByDate(
        assignments: [ForecastAssignment],
        timeOffProjectId: Int?,
        weekDays: [(date: Date, str: String)],
        fullDayHours: Double
    ) -> [String: Double] {
        let calendar = Calendar.current
        var booked: [String: Double] = [:]
        for assignment in assignments {
            guard assignment.projectId != nil,
                  let aStart = DateHelpers.dateFormatter.date(from: assignment.startDate),
                  let aEnd = DateHelpers.dateFormatter.date(from: assignment.endDate) else { continue }
            let allocationSeconds = assignment.allocation ?? 0
            let isTimeOff = assignment.projectId == timeOffProjectId
            let hoursPerDay = (isTimeOff && allocationSeconds == 0)
                ? fullDayHours
                : Double(allocationSeconds) / 3600.0
            for (day, dateStr) in weekDays
            where day >= aStart && day <= aEnd && !calendar.isDateInWeekend(day) {
                booked[dateStr, default: 0] += hoursPerDay
            }
        }
        return booked
    }

    private static func computeTimeOffBlock(
        assignments: [ForecastAssignment],
        timeOffProjectId: Int?,
        weekStart: Date,
        weekEnd: Date,
        /// Hours per "full day off" — Forecast's allocation=0
        /// convention has no inherent length, so the caller supplies
        /// the user's daily target.
        fullDayHours: Double
    ) -> TimeOffBlock? {
        guard let timeOffProjectId else { return nil }

        let calendar = Calendar.current
        let dayLabels = Array(DateHelpers.weekdayLabels.prefix(DateHelpers.workdaysPerWeek))

        var totalHours = 0.0
        var affectedDays: Set<Int> = []  // weekday indices 0–4 relative to Mon
        var fullDays: Set<Int> = []      // subset that had any allocation=0 assignment

        for assignment in assignments where assignment.projectId == timeOffProjectId {
            guard let aStart = DateHelpers.dateFormatter.date(from: assignment.startDate),
                  let aEnd = DateHelpers.dateFormatter.date(from: assignment.endDate) else { continue }

            let allocationSeconds = assignment.allocation ?? 0
            let isFullDay = allocationSeconds == 0
            let hoursPerDay = isFullDay
                ? fullDayHours
                : Double(allocationSeconds) / 3600.0

            for dayOffset in 0..<DateHelpers.workdaysPerWeek {
                guard let day = calendar.date(byAdding: .day, value: dayOffset, to: weekStart),
                      day >= aStart, day <= aEnd, day <= weekEnd else { continue }
                affectedDays.insert(dayOffset)
                totalHours += hoursPerDay
                if isFullDay { fullDays.insert(dayOffset) }
            }
        }

        guard !affectedDays.isEmpty else { return nil }
        let sortedLabels = affectedDays.sorted().map { dayLabels[$0] }
        let fullDayLabels = Set(fullDays.map { dayLabels[$0] })
        return TimeOffBlock(
            totalHours: totalHours,
            dayLabels: sortedLabels,
            fullDayLabels: fullDayLabels
        )
    }

    @MainActor
    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        elapsedOffset = 0
        runningClockStart = nil
        runningClockEntryId = nil
    }

    /// Fetch all active projects assigned to the current user (used by NewTimerFormView)
    func fetchAllProjects() async throws -> [TimerProjectOption] {
        guard let (harvestService, _) = makeServices() else { return [] }

        let assignments = try await harvestService.getMyProjectAssignments()

        // Opportunistically refresh the membership set the row flag
        // depends on — the form already paid for this fetch, so the
        // `.unassigned` badge updates the next time the panel renders
        // (e.g. right after an admin adds the user and they open the
        // form to try again).
        assignedHarvestProjectIds = Set(
            assignments.filter { $0.isActive }.map { $0.project.id }
        )

        return assignments
            .filter { $0.isActive }
            .map { assignment in
                TimerProjectOption(
                    harvestProjectId: assignment.project.id,
                    projectName: assignment.project.name,
                    projectCode: assignment.project.code,
                    clientName: assignment.client?.name,
                    taskAssignments: assignment.taskAssignments.filter { $0.isActive }
                )
            }
            .sorted { a, b in
                let aName = a.clientName ?? ""
                let bName = b.clientName ?? ""
                if aName != bName { return aName < bName }
                return a.projectName < b.projectName
            }
    }

    struct TimerProjectOption: Identifiable, Hashable {
        var id: Int { harvestProjectId }
        let harvestProjectId: Int
        let projectName: String
        /// Project code (Harvest's `code` field). Mirrors the same
        /// `displayName` pattern as `ProjectStatus`.
        let projectCode: String?
        let clientName: String?
        let taskAssignments: [HarvestProjectTaskAssignment]

        /// "[code] Project Name" when a code is set; bare project
        /// name otherwise. Use everywhere the picker surfaces a
        /// project to the user.
        var displayName: String {
            ProjectStatus.displayName(code: projectCode, project: projectName)
        }
    }

    /// The entry to stop before another one starts: the one that is
    /// running. Not the tracking project's `todayEntryId`, which names
    /// today's entry on that project whether or not it is the running
    /// one. The optimistic start/stop helpers flip the running flags and
    /// leave `todayEntryId` alone, so after a first action it could name
    /// an entry that had already stopped, and Harvest refused the stop.
    private var runningEntryIdToStop: Int? {
        trackingEntry?.id ?? projectStatuses.first(where: { $0.isTracking })?.todayEntryId
    }

    /// Start a new timer for a specific project and task, stopping any running timer first
    @MainActor
    func startNewTimer(projectId: Int, taskId: Int, hours: Double? = nil, notes: String? = nil) async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let (harvestService, _) = makeServices() else { return }
        // Phase one: the previous timer stops. Re-marked below once
        // the created entry's id is known.
        markUserTimerMutation(expecting: nil)
        pausedState = nil

        // Snapshot the previously-running entry id BEFORE the optimistic
        // flip clears it, so the API call still has it to stop server-side.
        let previouslyRunningEntryId = runningEntryIdToStop

        // Optimistic stop of the previous timer. The new timer's create
        // can't be optimistic (no entry id until the API responds) but
        // the old timer flips off in the UI immediately.
        if let prev = previouslyRunningEntryId {
            optimisticallyStopEntry(prev)
        }

        do {
            // Stop any currently running timer
            if let prev = previouslyRunningEntryId {
                _ = try await harvestService.stopTimer(entryId: prev)
            }

            // Suppress over-budget notification if the target project is already over
            if let target = projectStatuses.first(where: { $0.harvestProjectId == projectId }) {
                suppressBookedHoursNotificationIfOver(target)
            }

            // Create new entry. Harvest auto-starts a timer only when `hours` is
            // omitted; posting with `hours` creates a stopped entry, so we need to
            // explicitly restart it to get a running timer pre-filled with that time.
            let created = try await harvestService.createTimeEntry(projectId: projectId, taskId: taskId, hours: hours, notes: notes)
            if hours != nil {
                _ = try await harvestService.restartTimer(entryId: created.id)
            }
            // Feed the implicit per-project "soft favorite" inference. Only
            // on success, so a failed create doesn't teach a false
            // preference. Covers every running-timer create path: the form,
            // the per-project quick-start, and Continue-today.
            ProjectTaskHistoryStore.shared.record(projectId: projectId, taskId: taskId)
            markUserTimerMutation(expecting: created.id, via: [nil])
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
            await refresh()  // reconcile — undo the optimistic stop if the API never landed
        }
    }

    /// Log a time entry with specific hours (no running timer). If `spentDate` is nil, defaults to today.
    @MainActor
    func logTimeEntry(projectId: Int, taskId: Int, hours: Double, notes: String? = nil, spentDate: String? = nil) async {
        guard let (harvestService, _) = makeServices() else { return }

        do {
            _ = try await harvestService.createTimeEntry(
                projectId: projectId,
                taskId: taskId,
                hours: hours,
                notes: notes,
                spentDate: spentDate
            )
            // Feed the soft-favorite inference on a successful logged entry,
            // same as the running-timer path above.
            ProjectTaskHistoryStore.shared.record(projectId: projectId, taskId: taskId)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Delete a time entry
    @MainActor
    func deleteTimeEntry(entryId: Int) async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard !refuseIfLocked(entryId), let (harvestService, _) = makeServices() else { return }

        do {
            // Suppress the timer-change HUD if we're deleting the
            // running entry — the resulting "stopped" transition is
            // user-initiated and shouldn't pop the HUD.
            if trackingEntry?.id == entryId {
                markUserTimerMutation(expecting: nil)
            }
            try await harvestService.deleteTimeEntry(entryId: entryId)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Update an existing time entry's project, task, hours, and/or notes.
    /// Nil `hours` leaves the entry's hours as Harvest has them.
    @MainActor
    func updateExistingEntry(entryId: Int, projectId: Int, taskId: Int, hours: Double?, notes: String) async {
        guard !refuseIfLocked(entryId), let (harvestService, _) = makeServices() else { return }

        do {
            _ = try await harvestService.updateTimeEntry(
                entryId: entryId,
                projectId: projectId,
                hours: hours,
                taskId: taskId,
                notes: notes
            )
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Submitted or approved in Harvest — the entry-changing actions
    /// above refuse it. The UI already hides them; this is the backstop.
    func isEntryLocked(_ entryId: Int) -> Bool {
        projectStatuses.contains { project in
            project.timeEntries.contains { $0.id == entryId && $0.isLocked }
        }
    }

    /// Whether a day of the current week (`yyyy-MM-dd`) is submitted
    /// in Harvest, so no time can be added to it.
    func isDayLocked(_ date: String) -> Bool {
        dailyHours.first { $0.id == date }?.isLocked ?? false
    }

    /// True, with an error shown, when the entry is locked. For the
    /// paths the UI can still reach — the banner's paused timer, say,
    /// when today was submitted after pausing.
    private func refuseIfLocked(_ entryId: Int) -> Bool {
        guard isEntryLocked(entryId) else { return false }
        errorMessage = "That time is submitted in Harvest, so it can’t be changed."
        return true
    }

    @MainActor
    func pauseTimer() async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let project = trackingProject,
              let entry = trackingEntry,
              let (harvestService, _) = makeServices() else { return }

        markUserTimerMutation(expecting: nil)

        // Save paused state before stopping. `frozenHours` is the
        // running entry's elapsed time, not the project's week total —
        // the banner shows the running entry while active and we want
        // the same number frozen on pause. Using `loggedHours` here
        // (the project's week total) caused the banner to jump up by
        // any other entries on the same project this week.
        let frozenEntryHours = entry.hours + elapsedOffset
        pausedState = PausedTimerState(
            clientName: project.clientName,
            projectName: project.projectName,
            projectCode: project.projectCode,
            taskName: entry.taskName,
            entryId: entry.id,
            frozenHours: frozenEntryHours
        )

        // Optimistic flip: with `pausedState` set and the entry no
        // longer running, the banner immediately switches green→yellow
        // and the pause button becomes play.fill, instead of waiting
        // for the API round-trip + refresh.
        optimisticallyStopEntry(entry.id)

        do {
            _ = try await harvestService.stopTimer(entryId: entry.id)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
            pausedState = nil
            await refresh()  // reconcile — undo the optimistic stop
        }
    }

    @MainActor
    func resumeTimer() async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard let paused = pausedState, !refuseIfLocked(paused.entryId),
              let (harvestService, _) = makeServices() else { return }


        // Optimistic flip: re-mark the paused entry as running so the
        // banner switches yellow→green and play.fill→pause.fill before
        // the restart API call lands.
        optimisticallyStartEntry(paused.entryId)
        markUserTimerMutation(expecting: paused.entryId)

        do {
            _ = try await harvestService.restartTimer(entryId: paused.entryId)
            // Hold `pausedState` through the refresh so the banner has
            // continuous coverage — clearing first leaves a gap before
            // `trackingProject` lands where neither is set and the
            // banner would briefly disappear/reappear.
            await refresh()
            pausedState = nil
        } catch {
            errorMessage = error.localizedDescription
            await refresh()  // reconcile — undo the optimistic start
        }
    }

    @MainActor
    func stopBannerTimer() async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        if let entry = trackingEntry,
           let (harvestService, _) = makeServices() {
            // Suppress the external-change HUD — the refresh below
            // would otherwise see the running→stopped transition and
            // announce it as if it came from outside Yield.
            markUserTimerMutation(expecting: nil)
            optimisticallyStopEntry(entry.id)
            do {
                _ = try await harvestService.stopTimer(entryId: entry.id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        pausedState = nil
        await refresh()
    }

    @MainActor
    func toggleEntryTimer(entryId: Int, isRunning: Bool) async {
        timerActionsInFlight += 1; defer { timerActionsInFlight -= 1 }
        guard !refuseIfLocked(entryId), let (harvestService, _) = makeServices() else { return }
        markUserTimerMutation(expecting: isRunning ? nil : entryId, via: isRunning ? [] : [nil])
        if !isRunning { pausedState = nil }

        // Snapshot the currently-running entry (if any) BEFORE the
        // optimistic mutation clears it, so the stop-then-restart path
        // below still knows what to stop on the server.
        let previouslyRunningEntryId: Int? = isRunning ? nil : runningEntryIdToStop
        let target = projectStatuses.first {
            $0.timeEntries.contains(where: { $0.id == entryId })
        }

        // Flip the UI immediately, then run the API call.
        if isRunning {
            optimisticallyStopEntry(entryId)
        } else {
            optimisticallyStartEntry(entryId)
        }

        do {
            if isRunning {
                _ = try await harvestService.stopTimer(entryId: entryId)
            } else {
                if let prev = previouslyRunningEntryId, prev != entryId {
                    _ = try await harvestService.stopTimer(entryId: prev)
                }
                if let target {
                    suppressBookedHoursNotificationIfOver(target)
                }
                _ = try await harvestService.restartTimer(entryId: entryId)
            }
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
            await refresh()  // reconcile — undo the optimistic mutation if the API never landed
        }
    }

    private var lastRefreshAt: Date?

    /// Refresh only if we haven't refreshed in the last `interval` seconds —
    /// or if the day has rolled over since the last hard refresh, in which
    /// case the cached week-entries set is stale regardless of how recently
    /// a soft refresh ran. Used by the menu-open observer.
    @MainActor
    func refreshIfStale(interval: TimeInterval = 5) async {
        // A timer action's own refresh is coming; don't read the server
        // halfway through it.
        guard timerActionsInFlight == 0 else { return }
        let today = DateHelpers.dateFormatter.string(from: Date())
        let dayChangedSinceHardRefresh = currentRefreshDay != nil && currentRefreshDay != today
        if !dayChangedSinceHardRefresh,
           let last = lastRefreshAt,
           Date().timeIntervalSince(last) < interval {
            return
        }
        await refresh()
    }

    /// A full refresh of Harvest and Forecast.
    ///
    /// One runs at a time. Waking the Mac used to start two or three at
    /// once (the wake observer, the overdue tick, the network coming
    /// back), each clearing and setting the same loading and error
    /// state as it went. A call made while one is fetching waits for
    /// the next one, which starts when that one ends, and every caller
    /// that arrives in the meantime shares it. It is always a refresh
    /// that began after the call, which a timer action relies on to see
    /// its own change.
    ///
    /// The work runs in its own task, so cancelling a caller (the 30s
    /// tick replaces its task each time) doesn't cancel a refresh other
    /// callers are waiting on, or leave it half applied.
    @MainActor
    func refresh() async {
        if let waiting = waitingRefresh {
            await waiting.value
            return
        }
        if let running = runningRefresh {
            let next = Task { @MainActor [weak self] in
                await running.value
                guard let self else { return }
                self.waitingRefresh = nil
                await self.startRefresh().value
            }
            waitingRefresh = next
            await next.value
            return
        }
        await startRefresh().value
    }

    @MainActor
    private func startRefresh() -> Task<Void, Never> {
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh()
            self.runningRefresh = nil
        }
        runningRefresh = task
        return task
    }

    @MainActor
    private func performRefresh() async {
        guard isConfigured else {
            errorMessage = "Open Settings to configure your API credentials."
            return
        }
        lastRefreshAt = Date()
        let session = sessionGeneration

        // Revalidate the calendar-event cache alongside the refresh
        // cycle — detached so a slow Google round-trip can never delay
        // the Harvest/Forecast data this method exists to fetch.
        Task { await refreshCalendarEventsIfStale() }

        // A hard refresh invalidates the cached non-current-week snapshots
        // (they'd now be stale, and we should avoid the dictionary growing
        // indefinitely as the user browses weeks) — but preserve the
        // currently-viewed week's snapshot so the UI keeps showing its
        // data until the triggered refetch at the end of this function
        // lands. Without this, `displayedStatuses` would fall through to
        // `transitionSnapshot`, flashing the user to current-week data on
        // a non-current-week view.
        let preservedSnapshot = weekSnapshots[weekOffset]
        weekSnapshots.removeAll(keepingCapacity: true)
        if weekOffset != 0, let preservedSnapshot {
            weekSnapshots[weekOffset] = preservedSnapshot
        }

        isLoading = true
        errorMessage = nil
        serviceErrors = []
        statusSnapshot = nil
        let epoch = timerActionEpoch

        guard let (harvestService, forecastService) = makeServices() else {
            errorMessage = "API credentials not configured."
            isLoading = false
            return
        }

        let weekDates = DateHelpers.weekDateStrings()
        let weekBounds = DateHelpers.currentWeekBounds()

        do {
            // Fetch Harvest data. User ID is account-stable so we reuse the
            // cached one when available and only hit /users/me on the first
            // refresh of a session (or if the cache was cleared).
            let userId: Int
            let entries: [HarvestTimeEntry]
            do {
                if let cachedId = cachedHarvestUserId {
                    userId = cachedId
                } else {
                    let user = try await harvestService.getCurrentUser()
                    userId = user.id
                    // Signed out while this was fetching: the id is the
                    // last account's, and nothing below is applied.
                    guard session == sessionGeneration else {
                        isLoading = false
                        return
                    }
                    cachedHarvestUserId = user.id

                    // Backfill user name if missing (e.g. after cache clear).
                    if AppState.shared.oAuthService.userName == nil {
                        let name = [user.firstName, user.lastName].compactMap { $0 }.joined(separator: " ")
                        if !name.isEmpty {
                            UserDefaults.yield.set(name, forKey: DefaultsKey.OAuth.userName)
                        }
                    }
                }

                // Date-range fetch + an unfiltered running-entries
                // fetch in parallel. A timer started before midnight
                // and still running afterward keeps its original
                // `spent_date`, so the date-range query alone misses
                // it on the next day. The running fetch is
                // best-effort — its failure doesn't block refresh.
                async let weekEntries = harvestService.getTimeEntries(
                    userId: userId,
                    from: weekDates.start,
                    to: weekDates.end
                )
                async let runningEntries = harvestService.getRunningTimeEntries(userId: userId)
                // The user's Harvest project memberships, fetched
                // concurrently. Best-effort: on failure we keep the
                // prior set (or nil) rather than wiping it, so a flaky
                // response can't false-flag every project as
                // unassigned. Drives `harvestLinkState`.
                async let projectAssignments = harvestService.getMyProjectAssignments()
                let dateRangeEntries = try await weekEntries
                let extraRunning = ((try? await runningEntries) ?? [])
                    .filter { running in !dateRangeEntries.contains(where: { $0.id == running.id }) }
                entries = dateRangeEntries + extraRunning
                if let assignments = try? await projectAssignments {
                    assignedHarvestProjectIds = Set(
                        assignments.filter { $0.isActive }.map { $0.project.id }
                    )
                }
            } catch {
                if session == sessionGeneration, !Self.isCancellation(error) {
                    serviceErrors.append(ServiceError(service: .harvest, message: friendlyErrorMessage(error)))
                }
                throw error
            }

            // Fetch Forecast data
            let person: ForecastCurrentUser
            let projects: [ForecastProject]
            let clients: [ForecastClient]
            let allAssignments: [ForecastAssignment]
            do {
                async let forecastPerson = forecastService.getCurrentPerson()
                async let forecastProjects = forecastService.getProjects()
                async let forecastClients = forecastService.getClients()

                person = try await forecastPerson
                projects = try await forecastProjects
                clients = try await forecastClients

                // Fan out the personal assignments query and the
                // "Everyone" query in parallel. Forecast stores company
                // holidays / org-wide time off as assignments with
                // person_id == null, which the person-scoped query
                // doesn't return — so we pull them separately and merge.
                async let personal = forecastService.getAssignments(
                    personId: person.id,
                    startDate: weekDates.start,
                    endDate: weekDates.end
                )
                async let everyone = forecastService.getEveryoneAssignments(
                    startDate: weekDates.start,
                    endDate: weekDates.end,
                    restrictToProjectId: cachedTimeOffProjectId
                )
                allAssignments = try await personal + (try await everyone)
            } catch {
                if session == sessionGeneration, !Self.isCancellation(error) {
                    serviceErrors.append(ServiceError(service: .forecast, message: friendlyErrorMessage(error)))
                }
                throw error
            }

            // Build lookups
            let projectMap = projects.indexed { $0.id }
            let clientMap = clients.indexed { $0.id }

            // Identify Forecast's built-in time-off project by name so we
            // can surface those assignments separately from real work.
            // Cache the ID so the next refresh's "Everyone" query can
            // scope to just this project server-side (keeps the response
            // size bounded regardless of org headcount).
            //
            // Fall back to the previously-cached ID when the name match
            // misses — a flaky `/projects` response (incomplete list,
            // Forecast-side caching, transient blip) would otherwise
            // silently drop PTO from the panel AND leak it into booked
            // totals, since assignments aren't filtered out when the
            // sentinel ID is nil. Only overwrite the cache when we have
            // a fresh non-nil hit, so a single bad response can't
            // poison the cache.
            let freshTimeOffProjectId = projects.first(where: { $0.name == YieldConstants.timeOffProjectName })?.id
            let timeOffProjectId = freshTimeOffProjectId ?? cachedTimeOffProjectId
            if let freshTimeOffProjectId {
                cachedTimeOffProjectId = freshTimeOffProjectId
            }

            // Aggregate booked hours by Forecast project ID, splitting out
            // time off into its own per-day collection for a bottom-of-list
            // summary row.
            var bookedByForecastProject: [Int: Double] = [:]
            let timeOffBlock = Self.computeTimeOffBlock(
                assignments: allAssignments,
                timeOffProjectId: timeOffProjectId,
                weekStart: weekBounds.start,
                weekEnd: weekBounds.end,
                fullDayHours: dailyHoursTarget
            )
            let notesByForecastProject = Self.aggregateNotesByProject(
                assignments: allAssignments,
                timeOffProjectId: timeOffProjectId
            )
            let bookedByDate = Self.bookedHoursByDate(
                assignments: allAssignments,
                timeOffProjectId: timeOffProjectId,
                weekDays: DateHelpers.weekDays(starting: weekBounds.start),
                fullDayHours: dailyHoursTarget
            )
            for assignment in allAssignments {
                guard let projectId = assignment.projectId,
                      projectId != timeOffProjectId else { continue }
                let weekdays = DateHelpers.countOverlappingWeekdays(
                    assignmentStart: assignment.startDate,
                    assignmentEnd: assignment.endDate,
                    weekStart: weekBounds.start,
                    weekEnd: weekBounds.end
                )
                let hoursPerDay = Double(assignment.allocation ?? 0) / 3600.0
                bookedByForecastProject[projectId, default: 0] += hoursPerDay * Double(weekdays)
            }

            // A timer action began while this was fetching: what came
            // back predates it. Drop it; the action's own refresh follows.
            // The same for a sign-out: it is the last account's data.
            guard epoch == timerActionEpoch, session == sessionGeneration else {
                isLoading = false
                return
            }

            // Cache everything needed for a future soft refresh. userId
            // was either freshly fetched above or already matched the cache.
            cachedHarvestUserId = userId
            cachedForecastPersonId = person.id
            // `currentWeekStart` is left to `applyRefreshedData`, which
            // compares it with this week's start to reset the budget
            // notifications on a week rollover. Set here first, that
            // comparison never saw a change.
            currentRefreshDay = DateHelpers.dateFormatter.string(from: Date())
            cachedWeekEntries = entries
            cachedForecastBookings = bookedByForecastProject
            cachedProjectMap = projectMap
            cachedClientMap = clientMap
            cachedTimeOffBlock = timeOffBlock
            cachedBookedByDate = bookedByDate
            cachedForecastNotes = notesByForecastProject

            applyRefreshedData(
                entries: entries,
                bookedByForecastProject: bookedByForecastProject,
                projectMap: projectMap,
                clientMap: clientMap,
                timeOffBlock: timeOffBlock,
                notesByForecastProject: notesByForecastProject,
                bookedByDate: bookedByDate
            )
            noteFetchSucceeded()

        } catch {
            // A sign-out or a cancelled request says nothing about the
            // services: leave no error behind.
            guard session == sessionGeneration, !Self.isCancellation(error) else {
                isLoading = false
                return
            }
            noteFetchFailed(error)
            if serviceErrors.isEmpty {
                errorMessage = error.localizedDescription
            } else {
                errorMessage = serviceErrors.map { "\($0.service.rawValue): \($0.message)" }.joined(separator: "\n")
            }
            refreshStatusSnapshot()
        }

        #if DEBUG
        // Inject simulated service failures after real data loads
        if !simulateServiceFailures.isEmpty {
            serviceErrors = []
            for service in simulateServiceFailures {
                serviceErrors.append(ServiceError(service: service, message: "Service unavailable (simulated)"))
            }
            errorMessage = serviceErrors.map { "\($0.service.rawValue): \($0.message)" }.joined(separator: "\n")
            refreshStatusSnapshot()
        }
        #endif

        isLoading = false

        if endSessionIfSignedOut() { return }

        // If the user is viewing a non-current week, refetch that week
        // now — `refresh()` only repopulates current-week state, so
        // without this the viewed snapshot would stay stale (or, on a
        // cold cache, fall through to current-week data in
        // `transitionSnapshot`).
        if weekOffset != 0 {
            Task { await fetchWeek(offset: weekOffset) }
        }
    }

    /// Rebuild projectStatuses and derived view state from entries + Forecast data.
    /// Called by both full refresh and soft refresh.
    @MainActor
    /// Internal (vs. private) so XCTest can drive it directly with
    /// fixture entries / Forecast data.
    func applyRefreshedData(
        entries: [HarvestTimeEntry],
        bookedByForecastProject: [Int: Double],
        projectMap: [Int: ForecastProject],
        clientMap: [Int: ForecastClient],
        timeOffBlock: TimeOffBlock?,
        notesByForecastProject: [Int: String],
        /// Forecast's bookings per day (`bookedHoursByDate`), for the
        /// day strip's ghost bars.
        bookedByDate: [String: Double] = [:]
    ) {
        let weekBounds = DateHelpers.currentWeekBounds()
        let todayString = DateHelpers.dateFormatter.string(from: Date())

        // Aggregate logged hours by Harvest project ID and track timers
        var loggedByHarvestProject: [Int: Double] = [:]
            var todayByHarvestProject: [Int: Double] = [:]
            var harvestProjectNames: [Int: String] = [:]
            var harvestClientNames: [Int: String] = [:]
            var runningHarvestProjectIds: Set<Int> = []
            var todayEntryByProject: [Int: HarvestTimeEntry] = [:]  // today's entry per project
            var latestEntryByProject: [Int: HarvestTimeEntry] = [:]  // any entry (for task ID)
            var entriesByHarvestProject: [Int: [HarvestTimeEntry]] = [:]

            for entry in entries {
                entriesByHarvestProject[entry.project.id, default: []].append(entry)
                loggedByHarvestProject[entry.project.id, default: 0] += entry.hours
                if entry.spentDate == todayString {
                    todayByHarvestProject[entry.project.id, default: 0] += entry.hours
                }
                harvestProjectNames[entry.project.id] = entry.project.name
                if let client = entry.client {
                    harvestClientNames[entry.project.id] = client.name
                }
                if entry.isRunning {
                    runningHarvestProjectIds.insert(entry.project.id)
                    todayEntryByProject[entry.project.id] = entry
                }
                // Track today's entry: a running entry always wins;
                // otherwise pick the entry with the latest updated_at
                // (i.e. the one the user touched most recently).
                // Iteration-order picking (the previous behavior)
                // returned whatever Harvest sorted first — which is by
                // `id DESC`, so it locked onto the newest-CREATED entry
                // even after the user restarted an older one. Quick
                // Resume then resumed the wrong entry.
                if entry.spentDate == todayString {
                    let existing = todayEntryByProject[entry.project.id]
                    let existingIsRunning = existing?.isRunning ?? false
                    if !existingIsRunning,
                       existing == nil || entry.updatedAt > existing!.updatedAt {
                        todayEntryByProject[entry.project.id] = entry
                    }
                }
                // Track latest entry overall (for task ID when creating new entries)
                if latestEntryByProject[entry.project.id] == nil {
                    latestEntryByProject[entry.project.id] = entry
                }
            }

        // Merge into ProjectStatus list
            var statuses: [ProjectStatus] = []
            var processedHarvestIds: Set<Int> = []

            // Start with Forecast projects (booked), skip non-Harvest projects (e.g. Time Off)
            for (forecastProjectId, bookedHours) in bookedByForecastProject {
                let project = projectMap[forecastProjectId]
                // Time Off is already filtered out of bookedByForecastProject
                // upstream, so this loop only sees real projects. Projects
                // without a Harvest link (prospective / proposal-stage)
                // still appear — they show booked hours but can't have
                // logged time tracked against them.
                let projectName = project?.name ?? "Unknown Project"
                let clientName = project?.clientId.flatMap { clientMap[$0]?.name }
                var logged: Double = 0
                var tracking = false
                var harvestId: Int? = nil
                var todayEntry: HarvestTimeEntry? = nil
                var latestEntry: HarvestTimeEntry? = nil

                var today: Double = 0

                if let hId = project?.harvestId {
                    harvestId = hId
                    logged = loggedByHarvestProject[hId] ?? 0
                    today = todayByHarvestProject[hId] ?? 0
                    tracking = runningHarvestProjectIds.contains(hId)
                    todayEntry = todayEntryByProject[hId]
                    latestEntry = latestEntryByProject[hId]
                    processedHarvestIds.insert(hId)
                }

                statuses.append(ProjectStatus(
                    id: "forecast-\(forecastProjectId)",
                    clientName: clientName,
                    projectName: projectName,
                    projectCode: project?.code,
                    bookedHours: bookedHours,
                    loggedHours: logged,
                    todayHours: today,
                    isTracking: tracking,
                    harvestProjectId: harvestId,
                    todayEntryId: todayEntry?.id,
                    lastTaskId: (latestEntry ?? todayEntry)?.taskAssignment?.task?.id,
                    timeEntries: Self.makeEntryInfos(from: harvestId.flatMap { entriesByHarvestProject[$0] } ?? []),
                    forecastNotes: notesByForecastProject[forecastProjectId],
                    harvestLinkState: harvestLinkState(forHarvestId: harvestId, logged: logged)
                ))
            }

            // Add Harvest-only projects (logged but not booked).
            // No `projectCode` — codes live in Forecast and Harvest-
            // only projects by definition aren't in Forecast.
            for (harvestProjectId, loggedHours) in loggedByHarvestProject {
                if processedHarvestIds.contains(harvestProjectId) { continue }
                let projectName = harvestProjectNames[harvestProjectId] ?? "Unknown Project"
                let clientName = harvestClientNames[harvestProjectId]
                let todayEntry = todayEntryByProject[harvestProjectId]
                let latestEntry = latestEntryByProject[harvestProjectId]
                statuses.append(ProjectStatus(
                    id: "harvest-\(harvestProjectId)",
                    clientName: clientName,
                    projectName: projectName,
                    projectCode: nil,
                    bookedHours: 0,
                    loggedHours: loggedHours,
                    todayHours: todayByHarvestProject[harvestProjectId] ?? 0,
                    isTracking: runningHarvestProjectIds.contains(harvestProjectId),
                    harvestProjectId: harvestProjectId,
                    todayEntryId: todayEntry?.id,
                    lastTaskId: (latestEntry ?? todayEntry)?.taskAssignment?.task?.id,
                    timeEntries: Self.makeEntryInfos(from: entriesByHarvestProject[harvestProjectId] ?? []),
                    forecastNotes: nil
                ))
            }

            // Sort: booked projects before logged-only, then alphabetical
            // by client then project name. Deliberately stable — we don't
            // sort by tracking or recency so the order doesn't shuffle
            // between refreshes (or while a timer auto-saves).
            statuses.sort(by: Self.projectSortOrder)

            projectStatuses = statuses
            let booked = statuses.filter { $0.bookedHours > 0 }
            let unbooked = statuses.filter { $0.bookedHours == 0 }
            totalLogged = booked.reduce(0) { $0 + $1.loggedHours }
            totalBooked = booked.reduce(0) { $0 + $1.bookedHours }
            totalUnbookedLogged = unbooked.reduce(0) { $0 + $1.loggedHours }
            totalTodayLogged = statuses.reduce(0) { $0 + $1.todayHours }

            // Build daily hours breakdown (Mon–Sun). Lock state is
            // per day: Harvest submits a chosen range, not always the
            // whole week (see `SubmittedDays`).
            var hoursByDate: [String: Double] = [:]
            for entry in entries {
                hoursByDate[entry.spentDate, default: 0] += entry.hours
            }
            let calendar = Calendar.current
            let dayLabels = DateHelpers.weekdayLabels
            let weekDays = DateHelpers.weekDays(starting: weekBounds.start)
            let lockedDays = SubmittedDays.locked(weekDays: weekDays.map(\.str), entries: entries)
            dailyHours = weekDays.enumerated().map { i, day in
                DayHours(
                    id: day.str,
                    dayLabel: dayLabels[i],
                    hours: hoursByDate[day.str] ?? 0,
                    isToday: calendar.isDateInToday(day.date),
                    isLocked: lockedDays.contains(day.str),
                    bookedHours: bookedByDate[day.str] ?? 0
                )
            }

            weekLabel = DateHelpers.formattedWeekRange()
            lastUpdated = Date()
            self.timeOffBlock = timeOffBlock

            if let paused = pausedState,
               Self.pausedStateIsStale(paused, today: todayString, runningEntryId: trackingEntry?.id) {
                pausedState = nil
            }

            // Reset budget-notification state on week rollover. Within a week
            // the set is sticky so stopping/restarting a timer on an already-
            // over project doesn't re-fire the notification. The previous
            // behavior dropped IDs for any non-tracking project and caused
            // exactly that bug.
            if currentWeekStart != weekBounds.start {
                notifiedProjectIds.removeAll()
                trackingSessionBaseline.removeAll()
                currentWeekStart = weekBounds.start
            }
            // Maintain the per-project tracking-session baseline used by
            // `checkBookedHoursReached`. Capture loggedHours when a
            // project enters the tracking state; drop the baseline when
            // it leaves so the next start gets a fresh snapshot.
            for project in statuses {
                if project.isTracking {
                    if trackingSessionBaseline[project.id] == nil {
                        trackingSessionBaseline[project.id] = project.loggedHours
                    }
                } else {
                    trackingSessionBaseline.removeValue(forKey: project.id)
                }
            }

            if statuses.contains(where: { $0.isTracking }) {
                startElapsedTimer()
                checkBookedHoursReached()
            } else {
                stopElapsedTimer()
            }

            // First load after a relaunch: pick the saved meeting link
            // back up, now that there is data to judge it against.
            if !hasSeenInitialTrackingState, calendarSourcedTimer == nil {
                restoreMeetingLink()
            }
            detectExternalTimerChange()
            // Re-judge the meeting link against what just loaded, not
            // up to 30 seconds later: a stop followed straight away by
            // a restart of the same entry must not slip between ticks
            // and carry the meeting along with it.
            updatePostMeetingReminder()
    }

    /// Lightweight refresh: fetches today's time entries and the running
    /// timers (two calls), merges them with the cached entries from other
    /// days (`mergeSoftRefresh`), and rebuilds view state using cached
    /// Forecast data. Runs a full refresh instead when the cache is empty,
    /// when a timer from an earlier day was stopped elsewhere, and when
    /// Harvest answers again after being marked down.
    @MainActor
    func softRefresh() async {
        guard isConfigured, timerActionsInFlight == 0 else { return }

        // Respect backoff — if a recent attempt failed we skip until the
        // cool-off period has elapsed.
        if let until = softRefreshBackoffUntil, Date() < until { return }

        // If we haven't done a hard refresh yet, or the week rolled over since
        // the cache was built, fall back to a full refresh so we don't mix
        // stale forecast bookings / old-week entries with the new week's data.
        // The day check catches a subtler case: app open across midnight
        // within the same week, where day-dependent Forecast state (today's
        // PTO, today's bookings) would otherwise stay stale until the user
        // manually refreshes — see the bug report about PTO not picking up
        // until the app was quit and relaunched.
        let todayString = DateHelpers.dateFormatter.string(from: Date())
        // `currentRefreshDay` is what says a hard refresh has filled the
        // cache. Not `cachedForecastBookings`: that is legitimately empty
        // in a week with no project bookings (all time off, say), and
        // reading it as "no cache" made every tick a full refresh.
        guard let userId = cachedHarvestUserId,
              currentWeekStart == DateHelpers.currentWeekBounds().start,
              currentRefreshDay == todayString
        else {
            // Day rolled over while the app was running — a lingering
            // dayFilter from yesterday would silently hide unbooked
            // projects that only logged time on the new day (PTO logged
            // today, etc.). Clear it so the user sees the full list.
            // The week-rollover case is dominated by `refresh()`'s own
            // snapshot wipe and an empty filter is the right default.
            if dayFilter != nil { dayFilter = nil }
            await refresh()
            // This path used to skip the backoff: with Harvest down it
            // meant a full refresh, nine requests and a flickering error
            // banner, every 30 seconds until the day's first success.
            if !serviceErrors.isEmpty { scheduleSoftRefreshBackoff() }
            return
        }

        guard let (harvestService, _) = makeServices() else { return }
        let epoch = timerActionEpoch
        let session = sessionGeneration

        do {
            // Today's entries + any currently-running entry, in
            // parallel. The running fetch covers timers started
            // before midnight that are still going on the next day —
            // those keep their original `spent_date` and would
            // otherwise be missed by the today-only query (and would
            // have been pruned out of `cachedWeekEntries` on the
            // most recent week-rollover hard refresh).
            async let todayEntries = harvestService.getTimeEntries(
                userId: userId,
                from: todayString,
                to: todayString
            )
            async let runningEntries = harvestService.getRunningTimeEntries(userId: userId)
            let fetchedToday = try await todayEntries
            // Nil when the running fetch failed: unknown, which is not
            // the same as "nothing is running".
            let fetchedRunning = try? await runningEntries
            // Same rule as `refresh()`: a fetch a timer action or a
            // sign-out overtook is out of date. Dropped without counting
            // as a failure.
            guard epoch == timerActionEpoch, session == sessionGeneration else { return }

            let soft = Self.mergeSoftRefresh(
                cached: cachedWeekEntries,
                fetchedToday: fetchedToday,
                fetchedRunning: fetchedRunning,
                today: todayString
            )
            // A timer from an earlier day that the cache has as running
            // has stopped somewhere else. Its final hours are in neither
            // response, so only a hard refresh can bring them in. That
            // refresh clears the running flag from the cache, so this
            // doesn't repeat, unless it fails: then wait like any other
            // failed attempt.
            guard !soft.needsFullRefresh else {
                await refresh()
                if isHarvestDown { scheduleSoftRefreshBackoff() }
                return
            }
            let merged = soft.entries
            cachedWeekEntries = merged

            applyRefreshedData(
                entries: merged,
                bookedByForecastProject: cachedForecastBookings,
                projectMap: cachedProjectMap,
                clientMap: cachedClientMap,
                timeOffBlock: cachedTimeOffBlock,
                notesByForecastProject: cachedForecastNotes,
                bookedByDate: cachedBookedByDate
            )
            noteFetchSucceeded()
            // Intentionally not updating lastRefreshAt — that tracks hard refreshes
            // only, so menu-open still gets a full refresh after a soft one.

            // Harvest just answered, so a Harvest error left by a failed
            // hard refresh (one that ran on wake before the network was
            // up, say) is out of date. Only a hard refresh clears it and
            // fetches what that one missed, and without this nothing ran
            // one until the panel was next opened: the menu bar kept its
            // error icon and the widgets' buttons stayed off.
            if isHarvestDown {
                await refresh()
            }
        } catch {
            // Each tick cancels the one before it, and a sign-out cancels
            // whatever is running. Neither is Harvest failing.
            if Task.isCancelled || Self.isCancellation(error) { return }
            if endSessionIfSignedOut() { return }
            guard session == sessionGeneration else { return }
            noteFetchFailed(error)
            scheduleSoftRefreshBackoff()
            // Asked to wait: wait at least that long (15 minutes at most).
            if case APIError.rateLimited(let retryAfter?) = error {
                let until = Date().addingTimeInterval(min(retryAfter, 15 * 60))
                softRefreshBackoffUntil = max(softRefreshBackoffUntil ?? until, until)
            }
            noteSoftRefreshFailure(error)
        }
    }

    /// Say that a soft refresh failed. It used to be silent for anything
    /// but a lost connection: a 401, a 429 or a 5xx left no line in the
    /// log and nothing on screen, while the menu bar went on counting a
    /// timer that may have stopped elsewhere.
    ///
    /// Every failure is logged. One failed tick can be a blip, so the
    /// figures are only marked out of date (Harvest shown as down) on
    /// the second in a row. A lost connection has its own signal,
    /// `hasConnectivityError`. The next soft refresh that succeeds runs
    /// a full one, which clears it.
    @MainActor
    private func noteSoftRefreshFailure(_ error: Error) {
        let message = friendlyErrorMessage(error)
        LogStore.shared.log("Refresh failed: \(message)", category: .warning)
        guard !isConnectivityError(error), consecutiveSoftFailures >= 2, !isHarvestDown else { return }
        serviceErrors.append(ServiceError(service: .harvest, message: message))
    }

    /// A fetch can end the sign-in: when Harvest refuses the refresh
    /// token, `OAuthService` signs out. The fetch that was in flight then
    /// fails and leaves its error behind, on top of the account's old
    /// figures. Clear all of it, as a manual sign-out does, so the panel
    /// shows the sign-in prompt and the menu bar no error.
    @MainActor
    @discardableResult
    private func endSessionIfSignedOut() -> Bool {
        guard !isConfigured else { return false }
        resetForSignOut()
        return true
    }

    /// The week's entries after a soft refresh: the cached week with
    /// today's slice replaced by `fetchedToday`, and every running entry
    /// taken from `fetchedRunning`.
    ///
    /// A timer left running past midnight keeps its original
    /// `spent_date`, so the today-only fetch never returns it. Only the
    /// running fetch says what it is doing now:
    /// - still running: its fresh copy replaces the cached one, whose
    ///   hours date from the last hard refresh;
    /// - gone from the running list: it was stopped somewhere else, and
    ///   `needsFullRefresh` asks for the fetch that has its final hours.
    ///
    /// `fetchedRunning` is nil when that fetch failed. Then nothing is
    /// known about earlier days and the cached copies stand.
    static func mergeSoftRefresh(
        cached: [HarvestTimeEntry],
        fetchedToday: [HarvestTimeEntry],
        fetchedRunning: [HarvestTimeEntry]?,
        today: String
    ) -> (entries: [HarvestTimeEntry], needsFullRefresh: Bool) {
        let earlierDays = cached.filter { $0.spentDate != today }
        let base = earlierDays + fetchedToday
        guard let fetchedRunning else { return (base, false) }

        let running = Dictionary(fetchedRunning.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stoppedElsewhere = earlierDays.contains { $0.isRunning && running[$0.id] == nil }
        // Today's entries are already fresh; only an earlier day's copy
        // can be behind the running list.
        let refreshed = earlierDays.map { running[$0.id] ?? $0 } + fetchedToday
        let known = Set(refreshed.map(\.id))
        let extraRunning = fetchedRunning.filter { !known.contains($0.id) }
        return (refreshed + extraRunning, stoppedElsewhere)
    }

    /// Whether the banner's paused timer should be let go.
    ///
    /// Nothing but the user's own actions used to clear it, so it could
    /// sit there for days. Two things end it now:
    /// - the day it was paused on is over. Resume restarts that entry,
    ///   so the morning after it would have put new time on yesterday;
    /// - a different timer is running, one started in Harvest's web or
    ///   phone app. The old pause would otherwise come back into the
    ///   banner when that timer stopped.
    /// The paused entry itself running is not staleness: that is Resume,
    /// which holds the state until its own refresh lands.
    static func pausedStateIsStale(_ paused: PausedTimerState, today: String, runningEntryId: Int?) -> Bool {
        if paused.pausedDay != today { return true }
        if let runningEntryId, runningEntryId != paused.entryId { return true }
        return false
    }

    /// A request that was cancelled, which is not a failure: nothing is
    /// known about the service either way.
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Exponential backoff after consecutive soft-refresh failures so a
    /// long outage doesn't hammer the API every 30s. Resets to 0 on any
    /// successful fetch. The extra wait holds off ticks until it passes,
    /// so the gap between attempts runs 30s → 1m → 4m → 14m → 14m …
    @MainActor
    private func scheduleSoftRefreshBackoff() {
        consecutiveSoftFailures += 1
        let extraSeconds: TimeInterval
        switch consecutiveSoftFailures {
        case 1: extraSeconds = 0          // next 30s tick as normal
        case 2: extraSeconds = 60         // ~1 min between attempts
        case 3: extraSeconds = 4 * 60     // ~4 min between attempts
        default: extraSeconds = 14 * 60   // cap at ~14 min between attempts
        }
        softRefreshBackoffUntil = extraSeconds > 0 ? Date().addingTimeInterval(extraSeconds) : nil
    }

    // MARK: - Week look-ahead / look-back

    /// Fetch Forecast assignments (always) + Harvest time entries (for past
    /// weeks only) for the target week offset, then build and cache a
    /// WeekSnapshot. Future weeks skip the Harvest fetch since there are
    /// no logged entries yet.
    @MainActor
    func fetchWeek(offset: Int) async {
        guard offset != 0 else { return }
        guard isConfigured, let (harvestService, forecastService) = makeServices() else {
            weekErrors[offset] = "API credentials not configured."
            return
        }
        // Already on its way.
        guard !weeksLoading.contains(offset) else { return }

        weeksLoading.insert(offset)
        weekErrors[offset] = nil
        defer { weeksLoading.remove(offset) }
        let session = sessionGeneration

        let bounds = DateHelpers.weekBounds(offset: offset)
        let startStr = DateHelpers.dateFormatter.string(from: bounds.start)
        let endStr = DateHelpers.dateFormatter.string(from: bounds.end)

        do {
            // Fan out prerequisite lookups so cold-cache fetches don't
            // serialize: person + (optionally) /projects + /clients for
            // Forecast, and the Harvest user lookup. The person and user
            // IDs are account-stable, so cached values are used when
            // available.
            //
            // A future week needs Harvest only for its lock icons (time
            // logged ahead, such as holidays, can already be submitted),
            // so there a Harvest failure costs the locks, not the week.
            // Explicit @MainActor on the async let closures because
            // they touch MainActor-isolated cache state. Network
            // awaits inside still release the actor, so the four
            // closures still overlap.
            async let personId: Int = { @MainActor in
                if let id = cachedForecastPersonId { return id }
                let person = try await forecastService.getCurrentPerson()
                if session == sessionGeneration { cachedForecastPersonId = person.id }
                return person.id
            }()
            async let projects: [ForecastProject] = { @MainActor in
                if !cachedProjectMap.isEmpty { return Array(cachedProjectMap.values) }
                return try await forecastService.getProjects()
            }()
            async let clients: [ForecastClient] = { @MainActor in
                if !cachedClientMap.isEmpty { return Array(cachedClientMap.values) }
                return try await forecastService.getClients()
            }()
            async let harvestUserId: Int? = { @MainActor in
                if let id = cachedHarvestUserId { return id }
                do {
                    let user = try await harvestService.getCurrentUser()
                    if session == sessionGeneration { cachedHarvestUserId = user.id }
                    return user.id
                } catch {
                    if offset > 0 { return nil }
                    throw error
                }
            }()

            let resolvedPersonId = try await personId
            let resolvedProjects = try await projects
            let resolvedClients = try await clients
            let resolvedHarvestUserId = try await harvestUserId

            // Now issue the per-week lookups concurrently. We fetch both
            // the person-scoped assignments AND the company-wide
            // "Everyone" assignments (e.g. holidays) and merge.
            async let personalAssignments = forecastService.getAssignments(
                personId: resolvedPersonId,
                startDate: startStr,
                endDate: endStr
            )
            async let everyoneAssignments = forecastService.getEveryoneAssignments(
                startDate: startStr,
                endDate: endStr,
                restrictToProjectId: cachedTimeOffProjectId
            )
            async let entries: [HarvestTimeEntry] = {
                guard let uid = resolvedHarvestUserId else { return [] }
                do {
                    return try await harvestService.getTimeEntries(
                        userId: uid,
                        from: startStr,
                        to: endStr
                    )
                } catch {
                    if offset > 0 { return [] }
                    throw error
                }
            }()

            let resolvedAssignments = try await personalAssignments + (try await everyoneAssignments)


            let snapshot = Self.buildSnapshot(
                offset: offset,
                weekBounds: bounds,
                entries: try await entries,
                assignments: resolvedAssignments,
                projects: resolvedProjects,
                clients: resolvedClients,
                fallbackTimeOffProjectId: cachedTimeOffProjectId,
                fullDayHours: dailyHoursTarget,
                assignedHarvestProjectIds: assignedHarvestProjectIds
            )
            // Signed out while this was fetching: it is the last
            // account's week.
            guard session == sessionGeneration else { return }
            weekSnapshots[offset] = snapshot
            noteFetchSucceeded()
        } catch {
            guard session == sessionGeneration, !Self.isCancellation(error) else { return }
            noteFetchFailed(error)
            weekErrors[offset] = friendlyErrorMessage(error)
        }
    }

    /// Pure function that builds a WeekSnapshot from raw fetched data.
    /// Mirrors the current-week pipeline in applyRefreshedData but without
    /// touching any instance state. Internal (not private) so the
    /// look-ahead pipeline can be driven directly from tests.
    static func buildSnapshot(
        offset: Int,
        weekBounds: (start: Date, end: Date),
        entries: [HarvestTimeEntry],
        assignments: [ForecastAssignment],
        projects: [ForecastProject],
        clients: [ForecastClient],
        fallbackTimeOffProjectId: Int?,
        /// Daily-hours target — passed in to keep this static helper
        /// pure (no UserDefaults access).
        fullDayHours: Double,
        /// The Harvest projects the current user is a member of, so a
        /// booked-but-unassigned project can be flagged in look-ahead
        /// weeks too. `nil` when unknown — no project is flagged then.
        assignedHarvestProjectIds: Set<Int>?
    ) -> WeekSnapshot {
        let projectMap = projects.indexed { $0.id }
        let clientMap = clients.indexed { $0.id }
        // Same defensive fallback as the current-week refresh: if /projects
        // didn't include the Time Off project this time, use the last-known
        // good ID so PTO doesn't disappear and leak into booked totals.
        let timeOffProjectId = projects.first(where: { $0.name == YieldConstants.timeOffProjectName })?.id
            ?? fallbackTimeOffProjectId

        // Aggregate booked hours by Forecast project ID (excluding time off)
        var bookedByForecastProject: [Int: Double] = [:]
        for assignment in assignments {
            guard let projectId = assignment.projectId,
                  projectId != timeOffProjectId else { continue }
            let weekdays = DateHelpers.countOverlappingWeekdays(
                assignmentStart: assignment.startDate,
                assignmentEnd: assignment.endDate,
                weekStart: weekBounds.start,
                weekEnd: weekBounds.end
            )
            let hoursPerDay = Double(assignment.allocation ?? 0) / 3600.0
            bookedByForecastProject[projectId, default: 0] += hoursPerDay * Double(weekdays)
        }

        let timeOff = computeTimeOffBlock(
            assignments: assignments,
            timeOffProjectId: timeOffProjectId,
            weekStart: weekBounds.start,
            weekEnd: weekBounds.end,
            fullDayHours: fullDayHours
        )
        let notesByForecastProject = aggregateNotesByProject(
            assignments: assignments,
            timeOffProjectId: timeOffProjectId
        )

        // Aggregate logged hours by Harvest project ID. A future week
        // shows what's booked, not what's logged, so its entries (time
        // logged ahead, such as holidays) count only toward the day
        // locks below.
        var loggedByHarvestProject: [Int: Double] = [:]
        var harvestProjectNames: [Int: String] = [:]
        var harvestClientNames: [Int: String] = [:]
        var entriesByHarvestProject: [Int: [HarvestTimeEntry]] = [:]
        for entry in offset > 0 ? [] : entries {
            entriesByHarvestProject[entry.project.id, default: []].append(entry)
            loggedByHarvestProject[entry.project.id, default: 0] += entry.hours
            harvestProjectNames[entry.project.id] = entry.project.name
            if let client = entry.client {
                harvestClientNames[entry.project.id] = client.name
            }
        }

        // Build ProjectStatus list
        var statuses: [ProjectStatus] = []
        var processedHarvestIds: Set<Int> = []

        // Forecasted projects first. Prospective / proposal-stage
        // projects (no Harvest link yet) are still included — they show
        // booked hours but have no logged time.
        for (forecastProjectId, bookedHours) in bookedByForecastProject {
            let project = projectMap[forecastProjectId]
            let projectName = project?.name ?? "Unknown Project"
            let clientName = project?.clientId.flatMap { clientMap[$0]?.name }

            var logged: Double = 0
            var harvestId: Int? = nil
            if let hId = project?.harvestId {
                harvestId = hId
                logged = loggedByHarvestProject[hId] ?? 0
                processedHarvestIds.insert(hId)
            }

            statuses.append(ProjectStatus(
                id: "forecast-\(forecastProjectId)",
                clientName: clientName,
                projectName: projectName,
                projectCode: project?.code,
                bookedHours: bookedHours,
                loggedHours: logged,
                todayHours: 0,
                isTracking: false,
                harvestProjectId: harvestId,
                todayEntryId: nil,
                lastTaskId: nil,
                timeEntries: makeEntryInfos(from: harvestId.flatMap { entriesByHarvestProject[$0] } ?? []),
                forecastNotes: notesByForecastProject[forecastProjectId],
                harvestLinkState: harvestLinkState(
                    forHarvestId: harvestId,
                    logged: logged,
                    assignedHarvestProjectIds: assignedHarvestProjectIds
                )
            ))
        }

        // Harvest-only projects — logged without a Forecast booking.
        // No `projectCode` (codes live in Forecast).
        for (harvestProjectId, loggedHours) in loggedByHarvestProject {
            if processedHarvestIds.contains(harvestProjectId) { continue }
            let projectName = harvestProjectNames[harvestProjectId] ?? "Unknown Project"
            let clientName = harvestClientNames[harvestProjectId]
            statuses.append(ProjectStatus(
                id: "harvest-\(harvestProjectId)",
                clientName: clientName,
                projectName: projectName,
                projectCode: nil,
                bookedHours: 0,
                loggedHours: loggedHours,
                todayHours: 0,
                isTracking: false,
                harvestProjectId: harvestProjectId,
                todayEntryId: nil,
                lastTaskId: nil,
                timeEntries: makeEntryInfos(from: entriesByHarvestProject[harvestProjectId] ?? []),
                forecastNotes: nil
            ))
        }

        // Sort: forecasted projects first (alphabetical by client/project),
        // then logged-only Harvest projects by name.
        statuses.sort(by: projectSortOrder)

        // Daily hours breakdown for the header's weekday mini-bar.
        // - Past weeks / current (offset ≤ 0): sum of Harvest entries
        //   per day — i.e. tracked time.
        // - Future weeks (offset > 0): the day's Forecast bookings,
        //   time off included (`bookedHoursByDate`).
        // Every week also carries its bookings for the bars' ghosts.
        let calendar = Calendar.current
        let dayLabels = DateHelpers.weekdayLabels
        let weekDays = DateHelpers.weekDays(starting: weekBounds.start)

        let bookedByDate = bookedHoursByDate(
            assignments: assignments,
            timeOffProjectId: timeOffProjectId,
            weekDays: weekDays,
            fullDayHours: fullDayHours
        )
        var hoursByDate: [String: Double] = [:]
        if offset > 0 {
            hoursByDate = bookedByDate
        } else {
            for entry in entries {
                hoursByDate[entry.spentDate, default: 0] += entry.hours
            }
        }
        let lockedDays = SubmittedDays.locked(weekDays: weekDays.map(\.str), entries: entries)
        var dailyHours: [DayHours] = []
        for (i, day) in weekDays.enumerated() {
            dailyHours.append(DayHours(
                id: day.str,
                dayLabel: dayLabels[i],
                hours: hoursByDate[day.str] ?? 0,
                isToday: calendar.isDateInToday(day.date),
                isLocked: lockedDays.contains(day.str),
                bookedHours: bookedByDate[day.str] ?? 0
            ))
        }

        return WeekSnapshot(
            weekOffset: offset,
            weekLabel: DateHelpers.formattedWeekRange(offset: offset),
            weekStart: weekBounds.start,
            statuses: statuses,
            timeOff: timeOff,
            dailyHours: dailyHours
        )
    }

    /// URL loading error codes that indicate a transport-layer
    /// connectivity problem (as opposed to a server/API error). Single
    /// source of truth — consumed by both `isConnectivityError` and
    /// `friendlyErrorMessage`.
    private static let connectivityErrorCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet,
        NSURLErrorTimedOut,
        NSURLErrorCannotFindHost,
        NSURLErrorCannotConnectToHost,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorDataNotAllowed,
        NSURLErrorInternationalRoamingOff,
    ]

    /// True when an error represents a transport-layer connectivity
    /// problem rather than a server/API error.
    private func isConnectivityError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return Self.connectivityErrorCodes.contains(nsError.code)
    }

    /// Mark a fetch attempt as successful — clears the offline signal and
    /// resets the soft-refresh backoff. Called after every successful fetch
    /// path (hard refresh, soft refresh, fetchWeek).
    @MainActor
    private func noteFetchSucceeded() {
        hasConnectivityError = false
        consecutiveSoftFailures = 0
        softRefreshBackoffUntil = nil
    }

    /// Mark a fetch attempt as failed due to connectivity, so the UI can
    /// signal staleness. No-op for non-connectivity errors.
    @MainActor
    private func noteFetchFailed(_ error: Error) {
        guard isConnectivityError(error) else { return }
        hasConnectivityError = true
    }

    private func friendlyErrorMessage(_ error: Error) -> String {
        if let apiError = error as? APIError {
            switch apiError {
            case .serverError(let code) where (500...599).contains(code):
                return "Service unavailable (HTTP \(code))"
            default:
                return apiError.localizedDescription
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet:
                return "No internet connection"
            case NSURLErrorTimedOut:
                return "Request timed out"
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost:
                return "Unable to connect"
            case _ where Self.connectivityErrorCodes.contains(nsError.code):
                return "Unable to connect"
            default:
                return "Network error"
            }
        }
        return error.localizedDescription
    }
}

// MARK: - Test-only state helpers
//
// XCTest needs to seed internal state (projectStatuses, the
// budget-notification baselines, change-detection bookkeeping)
// before exercising the methods that depend on it. An extension
// declared in the same file as the type can reach `private` and
// `private(set)` members, so this surface is testable without
// weakening visibility in production.
extension TimeComparisonViewModel {
    /// Bulk-set the bookkeeping state needed by tests. Every
    /// argument is optional so a test only sets what it needs.
    @MainActor
    func _setStateForTesting(
        projectStatuses: [ProjectStatus]? = nil,
        notifiedProjectIds: Set<String>? = nil,
        trackingSessionBaseline: [String: Double]? = nil,
        elapsedOffset: Double? = nil,
        currentWeekStart: Date? = nil,
        currentRefreshDay: String? = nil,
        hasSeenInitialTrackingState: Bool? = nil,
        lastTrackingEntryId: Int? = nil,
        suppressNextTimerChangeHUD: Bool? = nil,
        userTimerMutationUntil: Date?? = nil,
        userTimerMutation: UserTimerMutation?? = nil,
        pausedState: PausedTimerState? = nil,
        cachedCalendarEvents: [CalendarEvent]? = nil,
        activeMeetingPrompt: CalendarEvent? = nil,
        calendarSourcedTimer: CalendarSourcedTimer? = nil,
        idleAlertState: IdleAlertState? = nil,
        lastUpdated: Date? = nil,
        serviceErrors: [ServiceError]? = nil,
        meetingCountdownMode: MeetingCountdownMode? = nil,
        dayFilter: String? = nil,
        otherDayCalendarEvents: [String: [CalendarEvent]]? = nil,
        dailyHours: [DayHours]? = nil,
        timeOffBlock: TimeOffBlock?? = nil
    ) {
        if let dailyHours { self.dailyHours = dailyHours }
        if let timeOffBlock { self.timeOffBlock = timeOffBlock }
        if let dayFilter { self.dayFilter = dayFilter }
        if let otherDayCalendarEvents {
            self.otherDayCalendarEvents = otherDayCalendarEvents.mapValues {
                DayCalendarEvents(events: $0, fetchedAt: Date())
            }
        }
        if let meetingCountdownMode { self.meetingCountdownMode = meetingCountdownMode }
        if let serviceErrors { self.serviceErrors = serviceErrors }
        if let lastUpdated { self.lastUpdated = lastUpdated }
        if let pausedState { self.pausedState = pausedState }
        if let idleAlertState { self.idleAlertState = idleAlertState }
        if let cachedCalendarEvents { self.cachedCalendarEvents = cachedCalendarEvents }
        if let activeMeetingPrompt { self.activeMeetingPrompt = activeMeetingPrompt }
        if let calendarSourcedTimer { self.calendarSourcedTimer = calendarSourcedTimer }
        if let projectStatuses { self.projectStatuses = projectStatuses }
        if let notifiedProjectIds { self.notifiedProjectIds = notifiedProjectIds }
        if let trackingSessionBaseline { self.trackingSessionBaseline = trackingSessionBaseline }
        if let elapsedOffset { self.elapsedOffset = elapsedOffset }
        if let currentWeekStart { self.currentWeekStart = currentWeekStart }
        if let currentRefreshDay { self.currentRefreshDay = currentRefreshDay }
        if let hasSeenInitialTrackingState { self.hasSeenInitialTrackingState = hasSeenInitialTrackingState }
        if let lastTrackingEntryId { self.lastTrackingEntryId = lastTrackingEntryId }
        if let suppressNextTimerChangeHUD {
            self.userTimerMutation = suppressNextTimerChangeHUD
                ? UserTimerMutation(acceptable: [], final: nil, matchesAnything: true,
                                    until: Date().addingTimeInterval(Self.userTimerMutationGrace))
                : nil
        }
        if let userTimerMutationUntil {
            self.userTimerMutation = userTimerMutationUntil.map {
                UserTimerMutation(acceptable: [], final: nil, matchesAnything: true, until: $0)
            }
        }
        if let userTimerMutation { self.userTimerMutation = userTimerMutation }
    }

    /// Read-only mirror of `notifiedProjectIds`. The set itself stays
    /// `private` so production code can't accidentally write to it
    /// from outside the budget-notification gate.
    @MainActor
    var _notifiedProjectIdsForTesting: Set<String> { notifiedProjectIds }
}
