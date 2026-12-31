import SwiftUI

/// What the form's buttons do: load projects, start, log, save, delete,
/// and commit a timer move or an idle move.
extension NewTimerFormView {
    // MARK: - Actions

    func loadProjects() async {
        isLoadingProjects = true
        do {
            allProjects = try await viewModel.fetchAllProjects()
            projectsLoadError = nil
        } catch {
            // Keep a list that loaded earlier: a failed retry shouldn't
            // empty the picker.
            projectsLoadError = error.localizedDescription
        }
        projectGroupsCache = Self.buildProjectGroups(from: allProjects)
        isLoadingProjects = false
    }

    func selectProject(_ project: TimeComparisonViewModel.TimerProjectOption) {
        selectedProjectId = project.harvestProjectId
        selectedTaskId = nil
        duplicateConfirmEntries = nil
        availableTasks = project.taskAssignments.map { TaskOption(id: $0.task.id, name: $0.task.name) }
        // The project's most recently used favorite, else the task
        // usually logged there, else its only task — the same guess the
        // Favorites menu shows beside a booked project.
        if let taskId = Self.preferredTask(for: project) {
            selectTask(taskId)
        }
    }

    func selectTask(_ taskId: Int) {
        selectedTaskId = taskId
        refreshDuplicateConfirm()
    }

    /// Re-evaluate whether the duplicate-entry banner should be shown for
    /// the current (project, task, date) tuple. Called whenever any of
    /// those change.
    func refreshDuplicateConfirm() {
        let existing = existingEntriesOnSelectedDate
        withAnimation(YieldMotion.layout(.easeInOut(duration: 0.15))) {
            duplicateConfirmEntries = existing.isEmpty ? nil : existing
        }
    }

    var enteredHours: Double {
        Double(timeHours) + Double(timeMinutes) / 60.0
    }

    // The save / start / log paths dismiss the form *before* awaiting
    // the API round-trip. SwiftUI removes the form view immediately so
    // the user is back on the main panel; the in-flight request keeps
    // running, and the panel header's existing progress indicator
    // (driven by `viewModel.isLoading` via the `await refresh()` inside
    // each viewModel method) shows that work is happening. Errors land
    // in `viewModel.errorMessage`, which the panel renders.

    func startTimer() async {
        guard let projectId = selectedProjectId,
              let taskId = selectedTaskId else { return }

        let hours = enteredHours > 0 ? enteredHours : nil
        let notesToSend = notes.isEmpty ? nil : notes
        FavoritesStore.shared.markUsed(projectId: projectId, taskId: taskId)
        if sourcedFromCalendarPicker {
            rememberMeeting(projectId: projectId, taskId: taskId)
        }
        if let event = sourcedCalendarEvent {
            viewModel.finalizeMeetingPromptAction(for: event)
        }
        onDismiss()
        await viewModel.startNewTimer(projectId: projectId, taskId: taskId, hours: hours, notes: notesToSend)
        // Link the timer to its meeting — after the start, so the link
        // binds to the entry the start just created rather than to
        // whatever was running on this project and task before it.
        if let event = sourcedCalendarEvent {
            viewModel.noteCalendarSourcedTimer(event: event, projectId: projectId, taskId: taskId)
        }
    }

    func logTime() async {
        guard let projectId = selectedProjectId,
              let taskId = selectedTaskId else { return }
        guard enteredHours > 0 else { return }

        let hours = enteredHours
        let notesToSend = notes.isEmpty ? nil : notes
        let date = spentDateString
        FavoritesStore.shared.markUsed(projectId: projectId, taskId: taskId)
        if sourcedFromCalendarPicker {
            rememberMeeting(projectId: projectId, taskId: taskId)
        }
        if let event = sourcedCalendarEvent {
            viewModel.finalizeMeetingPromptAction(for: event)
        }
        onDismiss()
        await viewModel.logTimeEntry(
            projectId: projectId,
            taskId: taskId,
            hours: hours,
            notes: notesToSend,
            spentDate: date
        )
    }

    /// The hours to send when saving an edit, or nil to leave them alone.
    ///
    /// The time field is filled from the entry as it was when the form
    /// opened, rounded to the minute. Sending that back on every save
    /// changed entries the user never touched the time of: a notes edit
    /// on a running timer wrote the hours from when the form opened over
    /// what had accrued since, and 1.49h came back as 1:29. So the hours
    /// go only when the field no longer shows what it was filled with.
    /// An empty or zero field also leaves them, as it always has.
    static func hoursToSave(entered: Double, original: Double) -> Double? {
        let (h, m) = original.roundedHM
        let shown = Double(h) + Double(m) / 60
        guard entered > 0, abs(entered - shown) > 0.0001 else { return nil }
        return entered
    }

    func saveEntry() async {
        guard let entry = editingEntry,
              let projectId = selectedProjectId,
              let taskId = selectedTaskId else { return }
        let hours = Self.hoursToSave(entered: enteredHours, original: entry.hours)
        // Only send notes if the user changed them, to avoid unintentionally clearing
        let notesToSend = notes != (entry.notes ?? "") ? notes : entry.notes ?? ""

        FavoritesStore.shared.markUsed(projectId: projectId, taskId: taskId)
        if sourcedFromCalendarPicker {
            rememberMeeting(projectId: projectId, taskId: taskId)
        }
        if let event = sourcedCalendarEvent {
            viewModel.finalizeMeetingPromptAction(for: event)
        }
        onDismiss()
        await viewModel.updateExistingEntry(
            entryId: entry.id,
            projectId: projectId,
            taskId: taskId,
            hours: hours,
            notes: notesToSend
        )
    }

    func deleteEntry() async {
        guard let entry = editingEntry else { return }
        onDismiss()
        await viewModel.deleteTimeEntry(entryId: entry.id)
    }

    /// Commit the timer-move flow. The view model resolves whether the
    /// destination is an existing today entry (merge) or a new one
    /// (create), adjusts the source, and starts/keeps whichever timer
    /// `switchTimer` says should run.
    func commitTimerMove(switchTimer: Bool) async {
        guard let move = timerMove,
              let projectId = selectedProjectId,
              let taskId = selectedTaskId else { return }
        let hours = enteredHours
        let notesToSend = notes.isEmpty ? nil : notes
        FavoritesStore.shared.markUsed(projectId: projectId, taskId: taskId)
        // Meeting-sourced moves (the prompt bar's first-encounter path)
        // train the title → (project, task) memory like the other
        // calendar-sourced saves.
        if sourcedFromCalendarPicker {
            rememberMeeting(projectId: projectId, taskId: taskId)
        }
        if let event = sourcedCalendarEvent {
            viewModel.finalizeMeetingPromptAction(for: event)
        }
        onDismiss()
        await viewModel.commitTimerMove(
            move,
            projectId: projectId,
            taskId: taskId,
            hoursToMove: hours,
            notes: notesToSend,
            switchTimer: switchTimer
        )
        // Only the switch shape leaves the destination timer running —
        // that's the one worth watching for post-meeting overage.
        if switchTimer, let event = sourcedCalendarEvent {
            viewModel.noteCalendarSourcedTimer(event: event, projectId: projectId, taskId: taskId)
        }
    }

    /// Add to Timer, for a meeting whose move form was pointed at the
    /// running timer: the meeting's title goes onto that entry's notes
    /// and the meeting link moves to it — what the prompt bar's own Add
    /// to Timer does once the title is remembered, which this teaches.
    func addMeetingToSourceTimer() async {
        guard let event = sourcedCalendarEvent,
              let projectId = selectedProjectId,
              let taskId = selectedTaskId else { return }
        let notesToSend = notes.isEmpty ? nil : notes
        FavoritesStore.shared.markUsed(projectId: projectId, taskId: taskId)
        rememberMeeting(projectId: projectId, taskId: taskId)
        viewModel.finalizeMeetingPromptAction(for: event)
        // Before the notes change, as the prompt's own path does: the
        // previous meeting's link must not judge itself overrun while
        // its successor takes over.
        viewModel.noteCalendarSourcedTimer(event: event, projectId: projectId, taskId: taskId)
        onDismiss()
        await viewModel.startOrJoinTimer(projectId: projectId, taskId: taskId, notes: notesToSend)
    }

    /// Commit the idle-move flow with a brand-new entry on the chosen
    /// project/task. The duplicate banner short-circuits this path
    /// when an existing entry would be a better target.
    func commitIdleMove() async {
        guard let move = idleMove,
              let projectId = selectedProjectId,
              let taskId = selectedTaskId else { return }
        let notesToSend = notes.isEmpty ? nil : notes
        let hours = move.hoursToMove(entered: enteredHours)
        onDismiss()
        await viewModel.idleMoveCreateNew(
            move,
            projectId: projectId,
            taskId: taskId,
            hours: hours,
            notes: notesToSend
        )
    }
}
