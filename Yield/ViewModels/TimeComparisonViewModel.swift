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

    var projectStatuses: [ProjectStatus] = []
    var totalLogged: Double = 0
    var totalBooked: Double = 0
    var totalUnbookedLogged: Double = 0
    var totalTodayLogged: Double = 0
    var dailyHours: [DayHours] = []
    var timeOffBlock: TimeOffBlock? = nil

    /// Week offset: 0 = current week, <0 = past, >0 = future.
    private(set) var weekOffset: Int = 0

    /// Cached snapshots for non-current weeks, keyed by weekOffset.
    var weekSnapshots: [Int: WeekSnapshot] = [:]

    /// Loading + error state for non-current week fetches. Kept separate
    /// from `isLoading` / `errorMessage` so the current-week state isn't
    /// disturbed when a look-ahead/back fetch is in flight.
    /// Both are kept per week: a fetch for a week the user has since
    /// navigated away from must not end the spinner, or put its error,
    /// on the week now on screen.
    var weeksLoading: Set<Int> = []
    var weekErrors: [Int: String] = [:]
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

    struct DayHours: Identifiable, Equatable {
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
    struct TimeOffBlock: Equatable {
        let totalHours: Double
        let dayLabels: [String]        // e.g. ["Mon", "Tue"] — all affected weekdays
        let fullDayLabels: Set<String> // subset that are full-day blocks (allocation == 0)
    }
    var weekLabel: String = ""
    var lastUpdated: Date? = nil
    var isLoading: Bool = false
    var errorMessage: String? = nil {
        didSet {
            // Mirror user-visible errors to the local log so bug
            // reports include them. Empty strings and clears (set
            // to nil) aren't logged — they're noise.
            if let errorMessage, !errorMessage.isEmpty, errorMessage != oldValue {
                LogStore.shared.log(errorMessage)
            }
        }
    }
    var serviceErrors: [ServiceError] = [] {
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
    var statusSnapshot: HarvestStatusService.Snapshot?
    private let statusService = HarvestStatusService()

    /// True when the most recent fetch attempt (hard or soft) failed due to
    /// a connectivity problem. Drives the menu bar icon, "offline" signals,
    /// freezing the elapsed timer, and hiding data that would go stale
    /// silently (Time Off bar). Flipped back to false on any successful
    /// fetch.
    var hasConnectivityError: Bool = false

    /// Count of consecutive failed soft refreshes. Used to back off the
    /// polling cadence so a long outage doesn't hammer the API every 30s.
    var consecutiveSoftFailures: Int = 0

    /// Earliest time the next soft refresh may fire. Set when backoff
    /// extends beyond the normal 30s interval.
    var softRefreshBackoffUntil: Date?

    /// Bumped by `resetForSignOut`. A fetch that began before a sign-out
    /// belongs to the account that just left: when it lands it must not
    /// put that account's figures, user id or errors back.
    @ObservationIgnored var sessionGeneration = 0

    /// The full refresh now fetching, and the one waiting to start when
    /// it finishes (see `refresh()`).
    @ObservationIgnored var runningRefresh: Task<Void, Never>?
    @ObservationIgnored var waitingRefresh: Task<Void, Never>?

    /// When the 30s tick last tried to reload the calendar, so a fetch
    /// that keeps failing isn't retried on every tick.
    @ObservationIgnored var lastCalendarTickAttempt: Date?

    /// Reachability monitor — triggers an immediate refresh when the
    /// machine reconnects, so the UI catches up without waiting for the
    /// next 30s tick.
    let networkMonitor = NetworkMonitor()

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
    func refreshStatusSnapshot() {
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
    var pausedState: PausedTimerState? = nil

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

    var idleAlertState: IdleAlertState? = nil
    /// True while `IdleAlertWindow` is presenting the alert in its own
    /// window. The panel reads this to stay out of the way: both
    /// surfaces render from `idleAlertState`, so without it you get the
    /// same alert twice — once floating, once inside the panel — which
    /// reads as a duplicate rather than one alert in two places.
    var idleAlertInWindow: Bool = false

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

    var pendingIdleMove: PendingIdleMove? = nil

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

    var pendingTimerMove: PendingTimerMove? = nil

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
    var hasSeenInitialTrackingState = false
    var userTimerMutation: UserTimerMutation? = nil
    static let userTimerMutationGrace: TimeInterval = 90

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
    var timerActionEpoch = 0
    /// User timer actions currently running, reconciling refresh included.
    var timerActionsInFlight = 0
    /// Count of changes detected as external. Test-visible: the
    /// notification itself is suppressed under XCTest.
    var externalTimerChangeCount = 0
    var lastTrackingEntryId: Int?
    var lastTrackingClientName: String?
    var lastTrackingProjectName: String?
    var lastTrackingProjectCode: String?
    var lastTrackingTaskName: String?

    // MARK: - Optimistic timer mutations
    //
    // The Harvest start/stop endpoints take a moment to round-trip; the
    // helpers below mutate `projectStatuses` in place so the UI flips
    // immediately while the API call is still in flight. The next
    // refresh reconciles to the server state — and on API failure, the
    // mutation methods call `refresh()` from the catch branch to undo
    // any divergence.

    /// Identifier shared by all external-change notifications: a stop
    /// arriving after a start replaces the now-stale banner instead of
    /// stacking, and the panel-open handler can clear the delivered one
    /// (once you're looking at the timer state, the announcement is
    /// redundant).
    static let externalTimerChangeNotificationId = "external-timer-change"

    /// Current-week day filter. When non-nil, the project list hides
    /// unbooked projects that didn't log time on that day; booked
    /// (forecasted) projects always show regardless. Set by tapping a
    /// day cell in the weekday mini-bar; cleared by tapping the same day
    /// again or tapping the "Week" total. Date string format: YYYY-MM-DD.
    var dayFilter: String? = nil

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
    var refreshTimer: Timer?
    var activeRefreshTask: Task<Void, Never>?
    private var elapsedTimer: Timer?
    /// Projects we've already notified (or explicitly suppressed) for the
    /// current week. Sticky across timer stop/start cycles — only cleared on
    /// week rollover (see `currentWeekStart`). Prevents duplicate "Time's up!"
    /// alerts when a user starts, stops, or restarts a timer on a project that
    /// is already over budget.
    var notifiedProjectIds: Set<String> = []

    /// Per-project `loggedHours` snapshot taken when the project entered
    /// the tracking state. Used by `checkBookedHoursReached` so the
    /// "Time's up!" notification only fires when this session's elapsed
    /// time crossed the booking — starting a timer on an already-over
    /// project (or having one running externally at app launch) leaves
    /// the project silently marked as notified.
    var trackingSessionBaseline: [String: Double] = [:]
    var idleNotificationSent: Bool = false

    /// Week-start date (Monday) for both the soft-refresh cache and the
    /// notification suppression set. When the week rolls over we clear both
    /// so stale data doesn't leak across weeks.
    var currentWeekStart: Date?

    /// YYYY-MM-DD of the last successful hard refresh. Soft refresh skips
    /// the Forecast call by reusing `cachedTimeOffBlock` / `cachedForecastBookings`
    /// — but if the day rolls over while the app is open, day-dependent
    /// state (today's PTO, today's bookings) can go stale. Compare this
    /// against today on each soft refresh and fall back to a hard refresh
    /// when they don't match.
    var currentRefreshDay: String?

    // Cached state from last hard refresh — used by softRefresh() to avoid
    // re-fetching Forecast data and non-today Harvest entries every 30 seconds.
    var cachedWeekEntries: [HarvestTimeEntry] = []
    var cachedForecastBookings: [Int: Double] = [:]
    var cachedProjectMap: [Int: ForecastProject] = [:]
    var cachedClientMap: [Int: ForecastClient] = [:]
    var cachedTimeOffBlock: TimeOffBlock?
    var cachedBookedByDate: [String: Double] = [:]
    var cachedForecastNotes: [Int: String] = [:]
    /// The Forecast Time Off project ID, cached from the first successful
    /// refresh. Used to scope the "Everyone" (company holidays) query
    /// server-side so the response size doesn't scale with org headcount.
    /// Persisted to UserDefaults so even the first refresh after relaunch
    /// can skip the unfiltered-query cold-start penalty.
    var cachedTimeOffProjectId: Int? {
        get { UserDefaults.yield.object(forKey: DefaultsKey.forecastTimeOffProjectId) as? Int }
        set { UserDefaults.yield.set(newValue, forKey: DefaultsKey.forecastTimeOffProjectId) }
    }
    var cachedHarvestUserId: Int?
    var cachedForecastPersonId: Int?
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
    var calendarClock = Date()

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
    func harvestLinkState(forHarvestId harvestId: Int?, logged: Double) -> ProjectStatus.HarvestLinkState {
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

    func makeServices() -> (HarvestService, ForecastService)? {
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
    func startElapsedTimer() {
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

    // MARK: - Calendar event cache

    /// Today's Google Calendar events, fetched in the background so the
    /// event picker opens instantly instead of showing a spinner on
    /// every visit. `nil` = never fetched (or Google disconnected) —
    /// the picker falls back to an inline fetch with its loading UI.
    var cachedCalendarEvents: [CalendarEvent]? = nil
    var calendarEventsFetchedAt: Date? = nil

    /// Events for days of this week other than today, by day
    /// ("YYYY-MM-DD"), fetched when the day is selected in the weekday
    /// bar. Kept apart from today's cache, which the prompts, the
    /// reminders and the menu bar countdown all read as "today".
    var otherDayCalendarEvents: [String: DayCalendarEvents] = [:]

    struct DayCalendarEvents {
        let events: [CalendarEvent]
        let fetchedAt: Date
    }

    /// How long a fetch is good for. The 30s tick reloads the calendar
    /// once it is older than this (`refreshCalendarOnTick`).
    static let calendarCacheLifetime: TimeInterval = 240

    /// The cache needs replacing when it's older than ~4 minutes or was
    /// fetched on a previous day (it holds *today's* events).
    var calendarCacheIsStale: Bool {
        guard let fetchedAt = calendarEventsFetchedAt else { return true }
        return Date().timeIntervalSince(fetchedAt) > Self.calendarCacheLifetime
            || !Calendar.current.isDateInToday(fetchedAt)
    }

    // MARK: - Meeting-start timer prompts

    /// The calendar event the panel's prompt bar is currently offering
    /// to start a timer for. Nil when no event is in its prompt window
    /// (or prompts are disabled / the event was dismissed / muted /
    /// already being timed).
    var activeMeetingPrompt: CalendarEvent? = nil

    /// Events dismissed from the bar (the × button, or acted on through
    /// the form), with when — dismiss means dismissed, the same event
    /// never re-prompts, a relaunch included. Kept for a day by
    /// `meetingPromptStateStore`: Google event ids are per-instance,
    /// so tomorrow's standup is a different id anyway.
    @ObservationIgnored var meetingPromptDismissedIds: [String: Date] = [:] {
        didSet { saveMeetingPromptState() }
    }

    /// Events whose start notification already fired — once per event,
    /// a relaunch included.
    @ObservationIgnored var meetingPromptNotifiedIds: [String: Date] = [:] {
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
    @ObservationIgnored var isRestoringMeetingPromptState = false

    /// How long after its start an event keeps prompting. Past this,
    /// a prompt is more likely noise than help — Move Time covers the
    /// discovered-it-late case.
    static let meetingPromptWindowAfterStart: TimeInterval = 30 * 60
    /// How long before its start an event may begin prompting.
    static let meetingPromptWindowBeforeStart: TimeInterval = 2 * 60

    var meetingPromptsEnabled: Bool {
        UserDefaults.yield.object(forKey: DefaultsKey.meetingPromptsEnabled) as? Bool ?? true
    }

    /// One pending wake-up at an upcoming meeting's start.
    @ObservationIgnored var meetingStartCheck: Task<Void, Never>? = nil
    @ObservationIgnored var meetingStartCheckDate: Date? = nil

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

    var calendarSourcedTimer: CalendarSourcedTimer? = nil {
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

    /// The reminder the panel's bar is currently showing: the meeting
    /// ended a while ago and its timer is still running. Nil until the
    /// overage passes the threshold (or after dismissal/resolution).
    var activePostMeetingReminder: CalendarSourcedTimer? = nil

    /// Events whose reminder was dismissed (the bar's × or acting on
    /// it). Held for the session; the live link carries its own
    /// `reminderSettled` so a relaunch reseeds this for it.
    var postMeetingDismissedIds: Set<String> = []

    /// Events whose overage notification already fired — once per event.
    var postMeetingNotifiedIds: Set<String> = []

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

    /// If the project is already at or over its booked budget, mark it as already-notified
    /// so starting a timer on it doesn't fire a duplicate notification.
    func suppressBookedHoursNotificationIfOver(_ project: ProjectStatus) {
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

    static let iso8601Parser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    @MainActor
    func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        elapsedOffset = 0
        runningClockStart = nil
        runningClockEntryId = nil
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
    var runningEntryIdToStop: Int? {
        trackingEntry?.id ?? projectStatuses.first(where: { $0.isTracking })?.todayEntryId
    }

    var lastRefreshAt: Date?

    // MARK: - Week look-ahead / look-back

    /// URL loading error codes that indicate a transport-layer
    /// connectivity problem (as opposed to a server/API error). Single
    /// source of truth — consumed by both `isConnectivityError` and
    /// `friendlyErrorMessage`.
    static let connectivityErrorCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet,
        NSURLErrorTimedOut,
        NSURLErrorCannotFindHost,
        NSURLErrorCannotConnectToHost,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorDataNotAllowed,
        NSURLErrorInternationalRoamingOff,
    ]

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
