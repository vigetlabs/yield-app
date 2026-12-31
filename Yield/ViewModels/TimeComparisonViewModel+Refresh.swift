import CoreGraphics
import Foundation
import SwiftUI
import UserNotifications

/// The refresh loop: the 30-second soft refresh, the full refresh, other
/// weeks, backoff, and what a failed fetch does.
extension TimeComparisonViewModel {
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
