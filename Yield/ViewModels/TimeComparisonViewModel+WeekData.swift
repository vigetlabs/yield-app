import CoreGraphics
import Foundation
import SwiftUI
import UserNotifications

/// Turning what Harvest and Forecast returned into what the panel shows.
/// The static functions are pure; `applyRefreshedData` publishes their
/// result.
extension TimeComparisonViewModel {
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
    static func aggregateNotesByProject(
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

    static func computeTimeOffBlock(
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

            // Assigned only when different. Most soft refreshes bring
            // back what is already on screen, and an assignment, even of
            // an equal value, tells every view that reads it to run
            // again, and the widget and Notchbar publishers with them.
            if projectStatuses != statuses { projectStatuses = statuses }
            let booked = statuses.filter { $0.bookedHours > 0 }
            let unbooked = statuses.filter { $0.bookedHours == 0 }
            let newTotalLogged = booked.reduce(0) { $0 + $1.loggedHours }
            let newTotalBooked = booked.reduce(0) { $0 + $1.bookedHours }
            let newTotalUnbooked = unbooked.reduce(0) { $0 + $1.loggedHours }
            let newTotalToday = statuses.reduce(0) { $0 + $1.todayHours }
            if totalLogged != newTotalLogged { totalLogged = newTotalLogged }
            if totalBooked != newTotalBooked { totalBooked = newTotalBooked }
            if totalUnbookedLogged != newTotalUnbooked { totalUnbookedLogged = newTotalUnbooked }
            if totalTodayLogged != newTotalToday { totalTodayLogged = newTotalToday }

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
            let newDailyHours = weekDays.enumerated().map { i, day in
                DayHours(
                    id: day.str,
                    dayLabel: dayLabels[i],
                    hours: hoursByDate[day.str] ?? 0,
                    isToday: calendar.isDateInToday(day.date),
                    isLocked: lockedDays.contains(day.str),
                    bookedHours: bookedByDate[day.str] ?? 0
                )
            }
            if dailyHours != newDailyHours { dailyHours = newDailyHours }

            let newWeekLabel = DateHelpers.formattedWeekRange()
            if weekLabel != newWeekLabel { weekLabel = newWeekLabel }
            lastUpdated = Date()
            if self.timeOffBlock != timeOffBlock { self.timeOffBlock = timeOffBlock }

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
}
