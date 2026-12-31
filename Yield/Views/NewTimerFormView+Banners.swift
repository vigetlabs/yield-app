import SwiftUI

/// The form's inline rows and banners: delete and duplicate
/// confirmations, the unassigned and load-error notices, and the move
/// source and target.
extension NewTimerFormView {
    // MARK: - Delete Confirmation

    /// Inline replacement for the system `.confirmationDialog` —
    /// MenuBarExtra panels can't host system dialogs without losing
    /// key state, which causes the dialog to dismiss without firing
    /// its action. See `InlineConfirmationRow` for the shared shape.
    var deleteConfirmRow: some View {
        InlineConfirmationRow(
            message: "Delete this entry from Harvest?",
            confirmLabel: "Delete",
            confirmSystemImage: "trash",
            onCancel: { showDeleteConfirm = false },
            onConfirm: {
                showDeleteConfirm = false
                Task { await deleteEntry() }
            }
        )
    }

    // MARK: - Duplicate Confirmation

    /// Shown when the form opened on a project the user is booked on in
    /// Forecast but isn't a member of in Harvest — Harvest won't accept
    /// a time entry until an admin adds them. Replaces the old silent
    /// dead-end (empty picker, nothing selectable, no explanation).
    func unassignedBanner(projectName: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(YieldFonts.system(size: 11))
                .foregroundStyle(YieldStatusColors.warning)
            Text("You're booked on \(projectName) in Forecast but aren't a member of it in Harvest, so it can't be selected here. Ask a project admin to add you in Harvest, then try again.")
                .font(YieldFonts.label(11))
                .foregroundStyle(YieldColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(YieldStatusColors.warning.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: YieldRadius.card))
    }

    /// The project list didn't load. Without this the picker just came
    /// up empty, as it does for someone with no projects, and there was
    /// nothing to say why or to try again with.
    func projectsLoadErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(YieldFonts.system(size: 11))
                .foregroundStyle(YieldStatusColors.warning)
                .accessibilityHidden(true)
            Text("Couldn't load your projects. \(message)")
                .font(YieldFonts.label(11))
                .foregroundStyle(YieldColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Try again") {
                Task { await loadProjects() }
            }
            .buttonStyle(.plain)
            .font(YieldFonts.label(11))
            .foregroundStyle(YieldColors.textPrimary)
            .underline()
            .disabled(isLoadingProjects)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(YieldStatusColors.warning.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: YieldRadius.card))
    }

    /// Whether the form's date should move to today as the panel
    /// reopens: the day has changed since the form settled on its date,
    /// and that date is the day it was then, which is to say "today" as
    /// it was. A day the user picked themselves is left alone.
    static func staleSpentDateNeedsReset(spentDay: String, formDay: String, today: String) -> Bool {
        formDay != today && spentDay == formDay
    }

    /// Compact context line for timer-move mode: where the time is
    /// coming from and how much is on that timer right now. The total
    /// is live — `elapsedOffset` on the observable view model ticks
    /// every minute, so the line keeps counting under the open form.
    func moveSourceBanner(_ move: TimeComparisonViewModel.PendingTimerMove) -> some View {
        let available = viewModel.timerMoveAvailableHours(move)
        let (h, m) = available.roundedHM
        return HStack(spacing: 6) {
            Image(systemName: "arrow.turn.up.right")
                .font(YieldFonts.system(size: 11))
                .foregroundStyle(YieldColors.textSecondary)
            Text("From \(move.sourceProjectName) / \(move.sourceTaskName) — \(h):\(String(format: "%02d", m)) \(move.sourceWasRunning ? "on the timer" : "logged")")
                .font(YieldFonts.label(11))
                .foregroundStyle(YieldColors.textSecondary)
                .lineLimit(1)
        }
    }

    /// Timer-move replacement for `duplicateConfirmBanner` — informational
    /// rather than an action fork. Two cases: the picked task already has
    /// time today (fine — the move merges into it), or the picked task IS
    /// the source timer (blocked; `canMove` disables the commit buttons —
    /// unless a meeting opened the form, when it can join that timer).
    func moveTargetBanner(entries: [TimeEntryInfo]) -> some View {
        let totalHours = entries.reduce(0.0) { $0 + $1.hours }
        let projectName = selectedProject?.displayName ?? "This project"
        let taskName = entries.first?.taskName ?? "this task"
        let timeStr = totalHours.formattedHoursMinutes
        let blocked = isMoveSelfTarget && !addsMeetingToSourceTimer
        let message = addsMeetingToSourceTimer
            ? "That's the timer that's running. Add to Timer puts this meeting on it."
            : blocked
            ? "That's the timer you're moving time from — pick a different task."
            : "\(projectName) / \(taskName) already has \(timeStr) today. The moved time will be added to that entry."

        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: blocked ? "exclamationmark.triangle.fill" : "info.circle")
                .font(YieldFonts.system(size: 10))
                .foregroundStyle(blocked ? YieldColors.yellowAccent : YieldColors.textSecondary)
                .padding(.top, 1)
            Text(message)
                .font(YieldFonts.label(11))
                .foregroundStyle(YieldColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(blocked ? YieldColors.yellowFaint : YieldColors.surfaceDefault)
        .clipShape(RoundedRectangle(cornerRadius: YieldRadius.dropdown))
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, 16)
        .padding(.bottom, 8)
        .transition(.opacity)
    }

    func duplicateConfirmBanner(entries: [TimeEntryInfo]) -> some View {
        let totalHours = entries.reduce(0.0) { $0 + $1.hours }
        let projectName = selectedProject?.displayName ?? "This project"
        let taskName = entries.first?.taskName ?? "this task"
        let hasRunning = entries.contains(where: { $0.isRunning })
        let timeStr = totalHours.formattedHoursMinutes
        let label = "\(projectName) / \(taskName)"
        let dayPhrase = isSpentDateToday
            ? "today"
            : "on \(Self.headerDateFormatter.string(from: spentDate))"
        let message = hasRunning
            ? "\(label) has a timer running (\(timeStr) \(dayPhrase))."
            : "\(label) already has \(timeStr) logged \(dayPhrase)."

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(YieldFonts.system(size: 10))
                    .foregroundStyle(YieldColors.yellowAccent)
                Text(message)
                    .font(YieldFonts.label(11))
                    .foregroundStyle(YieldColors.textPrimary)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                if isIdleMove {
                    // Idle-move mode: merge into the existing entry by
                    // adding the idle hours, rather than resuming a
                    // timer or creating a duplicate.
                    Button {
                        let mostRecent = entries.max(by: { ($0.id) < ($1.id) })
                        guard let move = idleMove, let entryId = mostRecent?.id else { return }
                        let hours = move.hoursToMove(entered: enteredHours)
                        onDismiss()
                        Task {
                            await viewModel.idleMoveAddToExisting(move, entryId: entryId, hours: hours)
                        }
                    } label: {
                        Text("Add to existing")
                    }
                    .buttonStyle(.greenOutlined)
                    .disabled(!canMoveIdle)
                    .opacity(canMoveIdle ? 1 : 0.5)

                    Button {
                        Task { await commitIdleMove() }
                    } label: {
                        Text("New entry")
                    }
                    .buttonStyle(.yieldBordered)
                    .disabled(!canMoveIdle)
                    .opacity(canMoveIdle ? 1 : 0.5)
                } else {
                    // Resume the most recent entry — only when no timer is already running
                    if !hasRunning {
                        Button {
                            let mostRecent = entries.max(by: { ($0.id) < ($1.id) })
                            guard let entryId = mostRecent?.id else { return }
                            // Resuming is as much a commit as Start
                            // Timer — a calendar-sourced resume still
                            // trains the meeting memory and arms the
                            // banner indicator + post-meeting reminder.
                            if sourcedFromCalendarPicker, let projectId = selectedProjectId, let taskId = selectedTaskId {
                                rememberMeeting(projectId: projectId, taskId: taskId)
                            }
                            if let event = sourcedCalendarEvent {
                                viewModel.finalizeMeetingPromptAction(for: event)
                            }
                            onDismiss()
                            Task {
                                if let event = sourcedCalendarEvent,
                                   let projectId = selectedProjectId,
                                   let taskId = selectedTaskId {
                                    // A meeting resumed onto an existing
                                    // entry adds its title to the notes,
                                    // as every other meeting start does.
                                    await viewModel.startOrJoinTimer(projectId: projectId, taskId: taskId, notes: notes)
                                    viewModel.noteCalendarSourcedTimer(event: event, projectId: projectId, taskId: taskId)
                                } else {
                                    await viewModel.toggleEntryTimer(entryId: entryId, isRunning: false)
                                }
                            }
                        } label: {
                            Text("Resume existing")
                        }
                        .buttonStyle(.greenOutlined)
                    }

                    Button {
                        withAnimation(YieldMotion.layout(.easeInOut(duration: 0.15))) {
                            duplicateConfirmEntries = nil
                        }
                    } label: {
                        Text("New entry")
                    }
                    .buttonStyle(.yieldBordered)
                }

                Button {
                    onDismiss()
                } label: {
                    Text("Cancel")
                }
                .buttonStyle(.yieldBordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(YieldColors.yellowFaint)
        .clipShape(RoundedRectangle(cornerRadius: YieldRadius.dropdown))
        .overlay(
            RoundedRectangle(cornerRadius: YieldRadius.dropdown)
                .strokeBorder(YieldColors.yellowAccent.opacity(0.3), lineWidth: 1)
        )
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, 16)
        .padding(.bottom, 8)
        .transition(.opacity)
    }
}
