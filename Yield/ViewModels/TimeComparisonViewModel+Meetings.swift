import CoreGraphics
import Foundation
import SwiftUI
import UserNotifications

/// The calendar: the event cache, the meeting-start prompt, the link
/// between a timer and the meeting it was started from, and the
/// post-meeting reminder.
extension TimeComparisonViewModel {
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

    private func makeCalendarService() -> GoogleCalendarService {
        let auth = AppState.shared.googleAuthService
        return GoogleCalendarService(tokenProvider: { try await auth.getAccessToken() })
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
    func refreshCalendarOnTick() async {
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

    func saveMeetingPromptState() {
        guard !isRestoringMeetingPromptState else { return }
        meetingPromptStateStore.save(.init(
            dismissed: meetingPromptDismissedIds,
            notified: meetingPromptNotifiedIds
        ))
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
}
