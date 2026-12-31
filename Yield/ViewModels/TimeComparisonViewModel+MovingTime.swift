import CoreGraphics
import Foundation
import SwiftUI
import UserNotifications

/// Idle detection and the idle alert's actions, and moving time between
/// entries.
extension TimeComparisonViewModel {
    @MainActor
    func checkIdleTime() {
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
}
