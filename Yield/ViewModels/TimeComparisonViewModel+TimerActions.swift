import CoreGraphics
import Foundation
import SwiftUI
import UserNotifications

/// The user's timer actions (start, log, edit, delete, pause, resume,
/// stop), their optimistic updates, and noticing a timer changed
/// somewhere else.
extension TimeComparisonViewModel {
    /// Call from any user-initiated method that may change the running
    /// timer (start / stop / pause / resume / delete-running-entry / idle
    /// actions). The next refresh's change-detection sees the resulting
    /// transition as expected and skips the HUD.
    /// Record the running-entry state a user action should produce.
    /// `expecting` is the final running entry (nil: nothing running);
    /// `via` lists intermediate states a multi-step action may pass
    /// through on the server before it's done.
    func markUserTimerMutation(expecting final: Int?, via intermediate: Set<Int?> = []) {
        timerActionEpoch &+= 1
        userTimerMutation = UserTimerMutation(
            acceptable: intermediate.union([final]),
            final: final,
            until: Date().addingTimeInterval(Self.userTimerMutationGrace)
        )
    }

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
    func refuseIfLocked(_ entryId: Int) -> Bool {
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
}
