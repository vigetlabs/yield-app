import SwiftUI

struct NewTimerFormView: View {
    let viewModel: TimeComparisonViewModel
    let editingEntry: TimeEntryInfo?
    let preselectedProjectId: Int?
    let targetDate: Date?
    /// When non-nil, the form is being used to relocate idle time from
    /// an existing running timer to another timer on the same day. The
    /// time field is pre-filled with the idle hours, the date is locked
    /// to today, and the action buttons commit the move (rather than
    /// starting a new timer or logging time).
    let idleMove: TimeComparisonViewModel.PendingIdleMove?
    /// When non-nil, the form is moving a user-chosen amount of time off
    /// the banner's current timer onto another task (the left-it-running-
    /// through-a-meeting fix). Date locked to today, the time field
    /// starts empty (the user knows how long the meeting was; the app
    /// doesn't), and the actions commit the move — either keeping the
    /// source timer going or switching the timer to the destination.
    let timerMove: TimeComparisonViewModel.PendingTimerMove?
    let onDismiss: () -> Void

    @State var allProjects: [TimeComparisonViewModel.TimerProjectOption] = []
    @State var isLoadingProjects = true
    /// Why the project list couldn't be loaded, when it couldn't.
    @State var projectsLoadError: String?
    /// The day the form last settled its date on (`yyyy-MM-dd`); see
    /// `staleSpentDateNeedsReset`.
    @State private var formDay = DateHelpers.dateFormatter.string(from: Date())
    /// Pre-grouped + sorted version of `allProjects` for the project
    /// dropdown. Built once when `allProjects` loads — the grouping
    /// and per-group sort would otherwise run on every body pass
    /// (each keystroke in any TextField re-renders the form).
    @State var projectGroupsCache: [DropdownGroup] = []
    @State var selectedProjectId: Int?
    @State var selectedTaskId: Int?
    @State var notes: String = ""
    @State var timeHours: Int = 0
    @State var timeMinutes: Int = 0
    @State var availableTasks: [TaskOption] = []
    @State var spentDate: Date = Date()
    @State var duplicateConfirmEntries: [TimeEntryInfo]?
    /// Set when the form opened with a preselected project the user
    /// isn't a Harvest member of, so the picker can't select it. Drives
    /// an explanatory banner instead of a silent empty picker.
    @State private var unselectableProjectName: String?
    @State var showDeleteConfirm = false
    /// Toggled by the calendar icon next to the time field. When
    /// true the form's body is replaced inline by
    /// `CalendarEventPickerView` (no sheet/popover — MenuBarExtra
    /// can't host either). Selecting an event flips this back to
    /// false and pre-fills the time + notes.
    @State var showCalendarPicker = false
    /// Set by `applyCalendarEvent` so the save path knows the form's
    /// notes came from a real calendar pick (not a hand-typed entry
    /// that happens to look like a meeting title). Only calendar-
    /// sourced saves get added to `MeetingHistoryStore` — recording
    /// every save would learn from one-off freeform notes too,
    /// which is noisy and not what the user asked for.
    @State var sourcedFromCalendarPicker = false
    /// The actual event behind `sourcedFromCalendarPicker`, kept so a
    /// running-timer commit can arm the post-meeting overage reminder
    /// (which needs the event's end time, not just its title).
    @State var sourcedCalendarEvent: CalendarEvent?

    /// Meeting-prompt routing: the meeting whose title prefills notes.
    /// Non-nil also marks the save as meeting-sourced so it records to
    /// `MeetingHistoryStore` — the first-encounter save is what makes
    /// the next prompt's Start Timer instant.
    let meetingEvent: CalendarEvent?
    /// Timer-move mode only: prefill the amount (elapsed-since-meeting-
    /// start when routed from the prompt bar) instead of starting at 0.
    let timerMovePrefillHours: Double?

    init(viewModel: TimeComparisonViewModel, editingEntry: TimeEntryInfo? = nil, preselectedProjectId: Int? = nil, targetDate: Date? = nil, idleMove: TimeComparisonViewModel.PendingIdleMove? = nil, timerMove: TimeComparisonViewModel.PendingTimerMove? = nil, startInCalendarPicker: Bool = false, meetingEvent: CalendarEvent? = nil, timerMovePrefillHours: Double? = nil, onDismiss: @escaping () -> Void) {
        self.viewModel = viewModel
        self.editingEntry = editingEntry
        self.preselectedProjectId = preselectedProjectId
        self.targetDate = targetDate
        self.idleMove = idleMove
        self.timerMove = timerMove
        self.meetingEvent = meetingEvent
        self.timerMovePrefillHours = timerMovePrefillHours
        // Meeting-sourced saves record to MeetingHistoryStore the same
        // way calendar-picker saves do.
        _sourcedFromCalendarPicker = State(initialValue: meetingEvent != nil)
        _sourcedCalendarEvent = State(initialValue: meetingEvent)
        // Header calendar shortcut: open directly on the event picker
        // rather than making the user tap through the form to reach it.
        _showCalendarPicker = State(initialValue: startInCalendarPicker)
        // Back should return wherever the picker was opened from: the
        // main view for the header shortcut, the form for the in-form
        // calendar icon (which resets this when it opens the picker).
        _pickerOpenedFromMainView = State(initialValue: startInCalendarPicker)
        self.onDismiss = onDismiss
    }

    /// True while the open picker was reached via the header's calendar
    /// shortcut — its Back button then dismisses the whole form back to
    /// the main view instead of stranding the user on a blank form they
    /// never asked for.
    @State var pickerOpenedFromMainView: Bool = false

    private var isEditing: Bool { editingEntry != nil }
    var isIdleMove: Bool { idleMove != nil }
    private var isTimerMove: Bool { timerMove != nil }
    var isSpentDateToday: Bool { Calendar.current.isDateInToday(spentDate) }
    var spentDateString: String { DateHelpers.dateFormatter.string(from: spentDate) }
    /// The chosen day is submitted in Harvest, which won't take new time
    /// on it. Only reachable when today is the submitted day — the date
    /// menu won't offer any other.
    private var isSpentDateLocked: Bool { !isEditing && viewModel.isDayLocked(spentDateString) }

    /// "Mon, Apr 21" — used when the spent date isn't today.
    static let headerDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d"
        return f
    }()

    /// "Apr 21" — day-of-week is replaced by "Today" when applicable.
    private static let headerMonthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()

    private var headerPrefix: String {
        if isEditing { return "Edit time entry:" }
        if isIdleMove { return "Move idle time:" }
        if isTimerMove { return "Move time:" }
        return "New time entry:"
    }

    private func dateLabel(for date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return "Today, \(Self.headerMonthDayFormatter.string(from: date))"
        }
        return Self.headerDateFormatter.string(from: date)
    }

    /// All seven days of the current week (Mon–Sun), in order.
    private var currentWeekDays: [Date] {
        let weekStart = DateHelpers.currentWeekBounds().start
        let cal = Calendar.current
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
    }

    /// Date pill in the header. In edit mode it's static (the entry's date
    /// can't be moved from here). In create mode it's a menu that lets the
    /// user target any day of the current week.
    @ViewBuilder
    private var dateSelector: some View {
        if isEditing || isIdleMove || isTimerMove {
            Text(dateLabel(for: spentDate))
                .font(YieldFonts.titleMedium)
                .foregroundStyle(YieldColors.textPrimary)
        } else {
            Menu {
                ForEach(currentWeekDays, id: \.self) { day in
                    let isLocked = viewModel.isDayLocked(DateHelpers.dateFormatter.string(from: day))
                    Button {
                        spentDate = day
                        refreshDuplicateConfirm()
                    } label: {
                        let isSelected = Calendar.current.isDate(day, inSameDayAs: spentDate)
                        if isSelected {
                            Label(dateLabel(for: day), systemImage: "checkmark")
                        } else if isLocked {
                            Label(dateLabel(for: day), systemImage: "lock.fill")
                        } else {
                            Text(dateLabel(for: day))
                        }
                    }
                    .disabled(isLocked)
                }
            } label: {
                HStack(spacing: 4) {
                    Text(dateLabel(for: spentDate))
                        .font(YieldFonts.titleMedium)
                        .foregroundStyle(YieldColors.textPrimary)
                    if isSpentDateLocked {
                        Image(systemName: "lock.fill")
                            .font(YieldFonts.system(size: 9))
                            .foregroundStyle(YieldColors.textSecondary)
                            .help("Submitted in Harvest — pick another day")
                    }
                    Image(systemName: "chevron.down")
                        .font(YieldFonts.system(size: 9, weight: .semibold))
                        .foregroundStyle(YieldColors.textSecondary)
                }
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    struct TaskOption: Identifiable, Hashable {
        let id: Int
        let name: String
    }

    var selectedProject: TimeComparisonViewModel.TimerProjectOption? {
        guard let id = selectedProjectId else { return nil }
        return allProjects.first(where: { $0.harvestProjectId == id })
    }

    private var canStart: Bool {
        selectedProjectId != nil && selectedTaskId != nil && !isSpentDateLocked
    }

    /// Existing entries for the currently selected project + task on the
    /// currently selected spent date. Drives the duplicate-entry warning.
    var existingEntriesOnSelectedDate: [TimeEntryInfo] {
        guard let projectId = selectedProjectId,
              let taskId = selectedTaskId else { return [] }
        guard let project = viewModel.projectStatuses.first(where: {
            $0.harvestProjectId == projectId
        }) else { return [] }
        return project.timeEntries.filter { $0.date == spentDateString && $0.taskId == taskId }
    }

    private var canLog: Bool {
        canStart && enteredHours > 0
    }

    /// True when the timer-move destination is the very task the time is
    /// being moved from — a no-op that would just churn the entry.
    var isMoveSelfTarget: Bool {
        guard let move = timerMove else { return false }
        return selectedProjectId == move.sourceProjectId && selectedTaskId == move.sourceTaskId
    }

    /// A meeting's move form pointed back at the running timer: the
    /// back-to-back case, a second 1:1 on the same task as the first.
    /// There is no time to move, but the meeting still belongs on that
    /// entry, so the form offers Add to Timer instead of refusing.
    var addsMeetingToSourceTimer: Bool {
        isMoveSelfTarget && sourcedCalendarEvent != nil
    }

    /// Timer-move commit gate: a real destination, a positive amount, and
    /// no more than the source timer currently holds. The ceiling is live
    /// (the source keeps ticking under the form), and the commit path
    /// clamps again at commit time.
    private var canMove: Bool {
        guard let move = timerMove else { return false }
        return canStart && enteredHours > 0 && !isMoveSelfTarget
            && enteredHours <= viewModel.timerMoveAvailableHours(move) + 0.0001
    }

    /// Idle-move commit gate: a real destination and an amount the
    /// source timer can give up. The field starts at the idle stretch
    /// and can be changed, so it is checked like any other amount. The
    /// half minute of slack is the field's own rounding: an untouched
    /// field can show up to that much more than the source holds, and
    /// `hoursToMove` clamps it.
    var canMoveIdle: Bool {
        guard let move = idleMove else { return false }
        return canStart && enteredHours > 0
            && enteredHours <= move.availableHours + 1.0 / 120
    }

    var body: some View {
        // The calendar event picker takes over the form's body
        // entirely while open — MenuBarExtra panels can't host
        // sheets or popovers, so an inline swap is the only way
        // to surface secondary UI without breaking the panel's
        // resize/positioning behavior.
        // ZStack (not Group) so the outgoing and incoming views overlap
        // during the swap instead of stacking — same fix as the panel's
        // top-level container. The picker slides in from the trailing
        // edge like every deeper navigation in the panel; the form
        // cross-fades back in like the main content does. Each
        // `showCalendarPicker` mutation is wrapped in `withAnimation`
        // at its call site — a value-keyed `.animation` modifier alone
        // doesn't propagate to the MenuBarExtra panel's NSPanel resize,
        // so the panel would snap while the views animate.
        ZStack(alignment: .top) {
            if showCalendarPicker {
                CalendarEventPickerView(
                    viewModel: viewModel,
                    onSelect: applyCalendarEvent,
                    onStartTimer: startTimerFromEvent,
                    onCancel: {
                        if pickerOpenedFromMainView {
                            onDismiss()
                        } else {
                            withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                                showCalendarPicker = false
                            }
                        }
                    }
                )
                .transition(YieldMotion.transition(.move(edge: .trailing).combined(with: .opacity)))
            } else {
                formBody
                    .transition(.opacity)
            }
        }
        // The panel stays alive while it's closed, and this form with
        // it. Left open overnight, it came back still set to "today" as
        // of yesterday, and the time went on the wrong day.
        .onChange(of: AppState.shared.isPanelOpen) { _, isOpen in
            guard isOpen, !isEditing, !isIdleMove, !isTimerMove else { return }
            let today = DateHelpers.dateFormatter.string(from: Date())
            if Self.staleSpentDateNeedsReset(spentDay: spentDateString, formDay: formDay, today: today) {
                spentDate = Date()
                refreshDuplicateConfirm()
            }
            formDay = today
        }
        // Setup lives on the Group (not formBody) so projects start
        // loading even when the form opens directly on the calendar
        // picker — `applyCalendarEvent`'s meeting-history auto-select
        // needs `allProjects` populated by the time an event is picked.
        .task {
            // Initialize spent date. Priority:
            //   1. Edit mode → entry's own date
            //   2. Idle-move / timer-move mode → today (moves are
            //      constrained to today — the source timer is today's)
            //   3. Explicit targetDate parameter
            //   4. Active weekday filter → pre-fill the filtered day
            //   5. Today (default)
            if let entry = editingEntry, let parsed = DateHelpers.dateFormatter.date(from: entry.date) {
                spentDate = parsed
            } else if isIdleMove || isTimerMove {
                spentDate = Date()
            } else if let target = targetDate {
                spentDate = target
            } else if let filter = viewModel.dayFilter,
                      let parsed = DateHelpers.dateFormatter.date(from: filter) {
                spentDate = parsed
            }

            // Pre-fill the time field with the idle hours so the user
            // sees the amount being relocated.
            if let move = idleMove {
                (timeHours, timeMinutes) = move.idleHours.roundedHM
            }

            // Meeting-prompt routing: title as notes, and (in timer-move
            // mode) the elapsed-since-start amount ready to move.
            if let meetingEvent, notes.isEmpty, !meetingEvent.summary.isEmpty {
                notes = meetingEvent.summary
            }
            if let move = timerMove, let prefill = timerMovePrefillHours {
                // Clamp to what the source actually holds — a prefill
                // above the ceiling would leave both commit buttons
                // disabled with nothing on screen saying why.
                let clamped = min(prefill, viewModel.timerMoveAvailableHours(move))
                (timeHours, timeMinutes) = clamped.roundedHM
            }

            await loadProjects()
            if let entry = editingEntry {
                // Edit mode: populate all fields
                selectedProjectId = entry.harvestProjectId
                notes = entry.notes ?? ""
                (timeHours, timeMinutes) = entry.hours.roundedHM
                if let project = allProjects.first(where: { $0.harvestProjectId == entry.harvestProjectId }) {
                    availableTasks = project.taskAssignments.map { TaskOption(id: $0.task.id, name: $0.task.name) }
                }
                selectedTaskId = entry.taskId
            } else if let projectId = preselectedProjectId {
                if let project = allProjects.first(where: { $0.harvestProjectId == projectId }) {
                    // Pre-selected project: populate project and load its tasks
                    selectProject(project)
                } else {
                    // The project was preselected but isn't in the user's
                    // Harvest assignments — almost always "booked in
                    // Forecast, not a member in Harvest." Surface a clear
                    // explanation instead of silently leaving the picker
                    // empty (the old dead-end). Row quick-actions are
                    // already gated for this state; this guard covers any
                    // remaining path here.
                    unselectableProjectName = viewModel.projectStatuses
                        .first { $0.harvestProjectId == projectId }?
                        .displayName ?? "this project"
                }
            }
        }
    }

    /// Left margin of the form's content: the 19pt the timer bar and
    /// the project list use, so the form's fields sit under the same
    /// edge as everything it's opened over.
    static let leadingInset: CGFloat = 16 + 3

    private var formBody: some View {
        // Hoisted once per body pass — it's read by the isEmpty guard
        // and the menu. Each read is a resolve + sort over the booked
        // projects and favorites, multiplied by the high re-render rate
        // while the user types in any TextField.
        let quickPicks = resolvedQuickPicks
        return VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Text(headerPrefix)
                    .font(YieldFonts.titleMedium)
                    .foregroundStyle(YieldColors.textPrimary)

                dateSelector

                Spacer()

                Button {
                    onDismiss()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "minus")
                            .font(YieldFonts.system(size: 9, weight: .semibold))
                        Text("Timer")
                            .font(YieldFonts.labelButton)
                    }
                }
                .formCloseButtonStyle()
            }
            .padding(.leading, Self.leadingInset)
            .padding(.trailing, 16)
            .padding(.vertical, 16)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(YieldColors.border)
                    .frame(height: 1)
            }

            // Dropdowns + Notes
            VStack(alignment: .leading, spacing: 12) {
                // Project + task pickers, with the favorite star
                // button floating to the right (toggles favorite for
                // the current selection). When there is a booking or a favorite,
                // a "Quick picks" button sits inline with the project
                // picker — a menu of this week's bookings and saved
                // combos, each one tap away.
                if let unselectableProjectName {
                    unassignedBanner(projectName: unselectableProjectName)
                }

                if let projectsLoadError {
                    projectsLoadErrorBanner(projectsLoadError)
                }

                if let move = timerMove {
                    moveSourceBanner(move)
                }

                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            projectPicker
                            if !quickPicks.isEmpty {
                                favoritesPickerButton(picks: quickPicks)
                            }
                        }
                        taskPicker
                    }
                    favoriteButton
                }

                // Notes + Time row
                HStack(spacing: 12) {
                    // Notes field — macOS 14's TextField with
                    // axis: .vertical natively handles multi-line
                    // entry with a placeholder, so the previous
                    // ZStack-overlaying-Text trick around TextEditor
                    // (which doesn't support placeholders) collapses
                    // to a single line. `reservesSpace: true` keeps
                    // the row at its 2-line height even when empty
                    // so the surrounding layout doesn't jitter as
                    // the user types.
                    TextField("Notes (optional)", text: $notes, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(2, reservesSpace: true)
                        .font(YieldFonts.titleSmall)
                        .foregroundStyle(YieldColors.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(height: YieldDimensions.inputFieldHeight)
                        .background(YieldColors.surfaceDefault)
                        .yieldBorder()

                    // Manual time entry (HH:MM). Nothing is moved when
                    // a meeting joins the timer it would move from.
                    TimeInputView(hours: $timeHours, minutes: $timeMinutes)
                        .disabled(addsMeetingToSourceTimer)
                        .opacity(addsMeetingToSourceTimer ? 0.5 : 1)
                }
            }
            .padding(.leading, Self.leadingInset)
            .padding(.trailing, 16)
            .padding(.vertical, 16)

            // Duplicate timer confirmation. In timer-move mode this is
            // informational (an existing destination entry gets merged
            // into, matching Harvest's own same-task-same-day behavior)
            // rather than an action fork.
            if let entries = duplicateConfirmEntries {
                if isTimerMove {
                    moveTargetBanner(entries: entries)
                } else {
                    duplicateConfirmBanner(entries: entries)
                }
            }

            // Actions. Swapped for an inline delete-confirmation row
            // when `showDeleteConfirm` is true — system
            // `.confirmationDialog` doesn't work inside MenuBarExtra
            // (the dialog presentation makes the panel resign key,
            // the panel auto-dismisses, and the dialog's button
            // action never fires).
            if showDeleteConfirm {
                deleteConfirmRow
                    .padding(.leading, Self.leadingInset)
                    .padding(.trailing, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
            } else {
                HStack(spacing: 8) {
                    if isEditing {
                        Button {
                            Task { await saveEntry() }
                        } label: {
                            Text("Save")
                        }
                        .formCommitButtonStyle()
                        .disabled(!canStart)
                        .opacity(canStart ? 1 : 0.5)
                    } else if isIdleMove {
                        // Idle-move mode: a single primary commit. When a
                        // matching entry already exists, the duplicate banner
                        // disables this so the user makes the explicit
                        // add-or-create choice from the banner.
                        Button {
                            Task { await commitIdleMove() }
                        } label: {
                            Text("Move Time")
                        }
                        .formCommitButtonStyle()
                        .disabled(!canMoveIdle || duplicateConfirmEntries != nil)
                        .opacity(canMoveIdle && duplicateConfirmEntries == nil ? 1 : 0.5)
                    } else if addsMeetingToSourceTimer {
                        Button {
                            Task { await addMeetingToSourceTimer() }
                        } label: {
                            Text("Add to Timer")
                        }
                        .formCommitButtonStyle()
                        .disabled(!canStart)
                        .opacity(canStart ? 1 : 0.5)
                    } else if let move = timerMove {
                        // Timer-move mode: two commits. Keep = source
                        // stays as it was (running keeps running at the
                        // reduced total); Start = the timer switches to
                        // the destination task. The duplicate banner is
                        // informational here — an existing destination
                        // entry is merged into, so it never blocks.
                        Button {
                            Task { await commitTimerMove(switchTimer: false) }
                        } label: {
                            Text(move.sourceWasRunning ? "Move & Keep Timing" : "Move Time")
                        }
                        .formCommitButtonStyle()
                        .disabled(!canMove)
                        .opacity(canMove ? 1 : 0.5)

                        Button {
                            Task { await commitTimerMove(switchTimer: true) }
                        } label: {
                            Text("Move & Start Timer")
                        }
                        .buttonStyle(.yieldBordered)
                        .disabled(!canMove)
                        .opacity(canMove ? 1 : 0.5)
                    } else if isSpentDateToday {
                        Button {
                            Task { await startTimer() }
                        } label: {
                            Text("Start Timer")
                        }
                        .formCommitButtonStyle()
                        .disabled(!canStart || duplicateConfirmEntries != nil)
                        .opacity(canStart && duplicateConfirmEntries == nil ? 1 : 0.5)
                    }

                    Button("Cancel") {
                        onDismiss()
                    }
                    .buttonStyle(.yieldBordered)

                    Spacer()

                    if !isEditing && !isIdleMove && !isTimerMove {
                        if AppState.shared.googleAuthService.isAuthenticated {
                            calendarPickerButton
                        }

                        Button {
                            Task { await logTime() }
                        } label: {
                            Text("Log Time")
                        }
                        .buttonStyle(.yieldBordered)
                        .disabled(!canLog)
                        .opacity(canLog ? 1 : 0.5)
                    } else if isEditing {
                        Button {
                            showDeleteConfirm = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .buttonStyle(.redOutlined)
                    }
                }
                .padding(.leading, Self.leadingInset)
                .padding(.trailing, 16)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
        }
    }
}
