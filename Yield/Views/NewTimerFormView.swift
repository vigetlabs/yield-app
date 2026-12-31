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

    @State private var allProjects: [TimeComparisonViewModel.TimerProjectOption] = []
    @State private var isLoadingProjects = true
    /// Why the project list couldn't be loaded, when it couldn't.
    @State private var projectsLoadError: String?
    /// The day the form last settled its date on (`yyyy-MM-dd`); see
    /// `staleSpentDateNeedsReset`.
    @State private var formDay = DateHelpers.dateFormatter.string(from: Date())
    /// Pre-grouped + sorted version of `allProjects` for the project
    /// dropdown. Built once when `allProjects` loads — the grouping
    /// and per-group sort would otherwise run on every body pass
    /// (each keystroke in any TextField re-renders the form).
    @State private var projectGroupsCache: [DropdownGroup] = []
    @State private var selectedProjectId: Int?
    @State private var selectedTaskId: Int?
    @State private var notes: String = ""
    @State private var timeHours: Int = 0
    @State private var timeMinutes: Int = 0
    @State private var availableTasks: [TaskOption] = []
    @State private var spentDate: Date = Date()
    @State private var duplicateConfirmEntries: [TimeEntryInfo]?
    /// Set when the form opened with a preselected project the user
    /// isn't a Harvest member of, so the picker can't select it. Drives
    /// an explanatory banner instead of a silent empty picker.
    @State private var unselectableProjectName: String?
    @State private var showDeleteConfirm = false
    /// Toggled by the calendar icon next to the time field. When
    /// true the form's body is replaced inline by
    /// `CalendarEventPickerView` (no sheet/popover — MenuBarExtra
    /// can't host either). Selecting an event flips this back to
    /// false and pre-fills the time + notes.
    @State private var showCalendarPicker = false
    /// Set by `applyCalendarEvent` so the save path knows the form's
    /// notes came from a real calendar pick (not a hand-typed entry
    /// that happens to look like a meeting title). Only calendar-
    /// sourced saves get added to `MeetingHistoryStore` — recording
    /// every save would learn from one-off freeform notes too,
    /// which is noisy and not what the user asked for.
    @State private var sourcedFromCalendarPicker = false
    /// The actual event behind `sourcedFromCalendarPicker`, kept so a
    /// running-timer commit can arm the post-meeting overage reminder
    /// (which needs the event's end time, not just its title).
    @State private var sourcedCalendarEvent: CalendarEvent?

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
    @State private var pickerOpenedFromMainView: Bool = false

    private var isEditing: Bool { editingEntry != nil }
    private var isIdleMove: Bool { idleMove != nil }
    private var isTimerMove: Bool { timerMove != nil }
    private var isSpentDateToday: Bool { Calendar.current.isDateInToday(spentDate) }
    private var spentDateString: String { DateHelpers.dateFormatter.string(from: spentDate) }
    /// The chosen day is submitted in Harvest, which won't take new time
    /// on it. Only reachable when today is the submitted day — the date
    /// menu won't offer any other.
    private var isSpentDateLocked: Bool { !isEditing && viewModel.isDayLocked(spentDateString) }

    /// "Mon, Apr 21" — used when the spent date isn't today.
    private static let headerDateFormatter: DateFormatter = {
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

    private var selectedProject: TimeComparisonViewModel.TimerProjectOption? {
        guard let id = selectedProjectId else { return nil }
        return allProjects.first(where: { $0.harvestProjectId == id })
    }

    private var canStart: Bool {
        selectedProjectId != nil && selectedTaskId != nil && !isSpentDateLocked
    }

    /// Existing entries for the currently selected project + task on the
    /// currently selected spent date. Drives the duplicate-entry warning.
    private var existingEntriesOnSelectedDate: [TimeEntryInfo] {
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
    private var isMoveSelfTarget: Bool {
        guard let move = timerMove else { return false }
        return selectedProjectId == move.sourceProjectId && selectedTaskId == move.sourceTaskId
    }

    /// A meeting's move form pointed back at the running timer: the
    /// back-to-back case, a second 1:1 on the same task as the first.
    /// There is no time to move, but the meeting still belongs on that
    /// entry, so the form offers Add to Timer instead of refusing.
    private var addsMeetingToSourceTimer: Bool {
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
    private var canMoveIdle: Bool {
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
    private static let leadingInset: CGFloat = 16 + 3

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

    // MARK: - Favorite Button

    /// True when the currently selected (project, task) combo is in the
    /// favorites store. Drives the star's filled/empty appearance.
    private var isCurrentSelectionFavorite: Bool {
        guard let projectId = selectedProjectId, let taskId = selectedTaskId else { return false }
        return FavoritesStore.shared.isFavorite(projectId: projectId, taskId: taskId)
    }

    private var favoriteButton: some View {
        let enabled = selectedProjectId != nil && selectedTaskId != nil
        let filled = isCurrentSelectionFavorite
        return Button {
            guard let projectId = selectedProjectId, let taskId = selectedTaskId else { return }
            FavoritesStore.shared.toggle(projectId: projectId, taskId: taskId)
        } label: {
            Image(systemName: filled ? "star.fill" : "star")
                .font(YieldFonts.system(size: 14, weight: .medium))
                .foregroundStyle(filled ? YieldColors.yellowAccent : YieldColors.textSecondary)
                .frame(width: YieldDimensions.sized(32), height: YieldDimensions.sized(32))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(filled ? "Remove from favorites" : "Add to favorites")
    }

    // MARK: - Calendar Picker Button

    /// 32×32 icon next to `TimeInputView` that opens the Google
    /// Calendar event picker. Mirrors the favorite-star button's
    /// shape exactly (size, weight, hit target, plain style) so the
    /// two icon affordances feel like a set. Hidden entirely (see the
    /// call site) when Google Calendar isn't connected.
    @ViewBuilder
    private var calendarPickerButton: some View {
        if ThemeStore.shared.theme.usesKitStyle {
            // System: the same round tinted button the header uses for
            // this action, not a bare glyph.
            HeaderIconButton(systemImage: "calendar", help: "Pick from today's calendar events") {
                pickerOpenedFromMainView = false
                withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                    showCalendarPicker = true
                }
            }
            .clipShape(Circle())
        } else {
            Button {
                pickerOpenedFromMainView = false
                withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                    showCalendarPicker = true
                }
            } label: {
                Image(systemName: "calendar")
                    .font(YieldFonts.system(size: 14, weight: .medium))
                    .foregroundStyle(YieldColors.textPrimary)
                    .frame(width: YieldDimensions.sized(32), height: YieldDimensions.sized(32))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Pick from today's calendar events")
        }
    }

    /// Apply a selected calendar event to the form's fields. Empty
    /// summary won't clobber existing notes — happens when the user
    /// created a calendar block without a title.
    ///
    /// If the user has previously logged time against a meeting with
    /// the same title (matched case-insensitively, whitespace-trimmed),
    /// auto-select the project + task they used last time. Same shape
    /// as the favorite-auto-select behavior in `selectProject` — the
    /// user can change either field before saving if the suggestion
    /// is wrong.
    private func applyCalendarEvent(_ event: CalendarEvent) {
        let (h, m) = event.durationHours.roundedHM
        timeHours = h
        timeMinutes = m
        if !event.summary.isEmpty {
            notes = event.summary
        }

        if let memory = MeetingHistoryStore.shared.lookup(title: event.summary),
           let project = allProjects.first(where: { $0.harvestProjectId == memory.projectId }),
           project.taskAssignments.contains(where: { $0.task.id == memory.taskId }) {
            // selectProject sets up `availableTasks` and may auto-
            // select the project's favorite task; override with the
            // memory's task afterward so the recall wins.
            selectProject(project)
            selectTask(memory.taskId)
        }

        sourcedFromCalendarPicker = true
        sourcedCalendarEvent = event
        withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
            showCalendarPicker = false
        }
    }

    /// The picker's "Start Timer" quick action. When meeting history
    /// recognizes the event's title, start a running timer on the
    /// remembered project + task immediately — no form stop. Otherwise
    /// land in the form with just the title prefilled (no duration —
    /// a timer runs from now) so the user picks where it belongs; that
    /// save records the pairing, making the next start instant.
    private func startTimerFromEvent(_ event: CalendarEvent) {
        if let memory = MeetingHistoryStore.shared.lookup(title: event.summary),
           isMemoryUsable(memory) {
            MeetingHistoryStore.shared.record(notes: event.summary, projectId: memory.projectId, taskId: memory.taskId)
            viewModel.finalizeMeetingPromptAction(for: event)
            onDismiss()
            Task {
                // Today's entry for the pair if there is one — the
                // same rule the meeting prompt's start follows.
                await viewModel.startOrJoinTimer(
                    projectId: memory.projectId,
                    taskId: memory.taskId,
                    notes: event.summary.isEmpty ? nil : event.summary
                )
                viewModel.noteCalendarSourcedTimer(event: event, projectId: memory.projectId, taskId: memory.taskId)
            }
        } else {
            if !event.summary.isEmpty {
                notes = event.summary
            }
            sourcedFromCalendarPicker = true
            sourcedCalendarEvent = event
            withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                showCalendarPicker = false
            }
        }
    }

    /// A stored meeting memory is usable unless the loaded project list
    /// disproves it (project gone, task unassigned). While projects are
    /// still loading we trust it — a stale pairing just surfaces the
    /// API error, same as any failed start.
    private func isMemoryUsable(_ memory: (projectId: Int, taskId: Int)) -> Bool {
        guard !allProjects.isEmpty else { return true }
        guard let project = allProjects.first(where: { $0.harvestProjectId == memory.projectId }) else { return false }
        return project.taskAssignments.contains { $0.task.id == memory.taskId }
    }

    /// Remember the meeting's project and task for next time, under the
    /// meeting's own title — the key every lookup uses. It used to be
    /// saved under the form's notes, so editing them before saving
    /// filed the choice where the next prompt for that meeting would
    /// never look.
    private func rememberMeeting(projectId: Int, taskId: Int) {
        MeetingHistoryStore.shared.record(
            notes: Self.meetingMemoryKey(event: sourcedCalendarEvent, notes: notes),
            projectId: projectId,
            taskId: taskId
        )
    }

    /// The title a meeting-sourced save is remembered under: the
    /// event's title, or the notes for an untitled event.
    static func meetingMemoryKey(event: CalendarEvent?, notes: String) -> String {
        if let summary = event?.summary,
           !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return summary
        }
        return notes
    }

    // MARK: - Favorites Menu

    /// One row of the Favorites menu, resolved against `allProjects`.
    private struct QuickPickRow {
        let projectId: Int
        /// Nil for a booked project whose task Yield can't guess: the
        /// row selects the project and leaves the task to the user.
        let taskId: Int?
        let clientName: String?
        let projectName: String
        /// Forecast/Harvest project code, prefixed in `displayName`.
        let projectCode: String?
        let taskName: String?
        let isBooked: Bool

        /// Project name with the `[code]` prefix when set.
        var displayName: String {
            ProjectStatus.displayName(code: projectCode, project: projectName)
        }
    }

    /// The menu's two lists: this week's booked projects, then the
    /// favorites that aren't already one of them.
    private struct QuickPickLists {
        let booked: [QuickPickRow]
        let favorites: [QuickPickRow]

        var isEmpty: Bool { booked.isEmpty && favorites.isEmpty }
        /// Both lists in menu order; a row's index here is its menu id.
        var all: [QuickPickRow] { booked + favorites }
    }

    /// Booked projects and favorites, resolved against the loaded
    /// `allProjects` — anything the user can't log to from this form is
    /// dropped (the Settings card still lists stale favorites for
    /// cleanup). Each list reads alphabetically, client → project →
    /// task, like the project list.
    private var resolvedQuickPicks: QuickPickLists {
        let projectsById = allProjects.indexed { $0.harvestProjectId }
        func row(_ pick: QuickPicks.Pick, booked: Bool) -> QuickPickRow? {
            guard let project = projectsById[pick.projectId] else { return nil }
            let task = pick.taskId.flatMap { id in project.taskAssignments.first { $0.task.id == id }?.task }
            if pick.taskId != nil, task == nil { return nil }
            return QuickPickRow(
                projectId: project.harvestProjectId, taskId: task?.id,
                clientName: project.clientName, projectName: project.projectName,
                projectCode: project.projectCode, taskName: task?.name, isBooked: booked
            )
        }

        // This week's bookings, whatever date the form is set to: the
        // week the panel is about.
        var seen = Set<Int>()
        let booked: [QuickPicks.Pick] = viewModel.projectStatuses.compactMap { status in
            guard status.isForecasted, let projectId = status.harvestProjectId,
                  let project = projectsById[projectId], seen.insert(projectId).inserted else { return nil }
            return QuickPicks.Pick(projectId: projectId, taskId: Self.preferredTask(for: project))
        }
        let favorites = QuickPicks.favorites(
            FavoritesStore.shared.favorites.map { QuickPicks.Pick(projectId: $0.projectId, taskId: $0.taskId) },
            excluding: booked
        )
        return QuickPickLists(
            booked: Self.sorted(booked.compactMap { row($0, booked: true) }),
            favorites: Self.sorted(favorites.compactMap { row($0, booked: false) })
        )
    }

    private static func sorted(_ rows: [QuickPickRow]) -> [QuickPickRow] {
        rows.sorted { a, b in
            let ac = a.clientName ?? ""
            let bc = b.clientName ?? ""
            if ac != bc { return ac.localizedCaseInsensitiveCompare(bc) == .orderedAscending }
            if a.projectName != b.projectName {
                return a.projectName.localizedCaseInsensitiveCompare(b.projectName) == .orderedAscending
            }
            return (a.taskName ?? "").localizedCaseInsensitiveCompare(b.taskName ?? "") == .orderedAscending
        }
    }

    /// Favorites menu, built on the same `DropdownPicker` /
    /// `NSPopUpButton` machinery as the project and task pickers so it
    /// matches them pixel-for-pixel — same border, background,
    /// chevron, fonts, and (importantly) the same NSMenu-based
    /// dispatch that resizes the MenuBarExtra panel cleanly. Unlike
    /// the project picker we never store a selection: the placeholder
    /// "Quick picks" stays in the closed state regardless of what the
    /// user picks, so the button reads as a trigger rather than a
    /// selector. Takes the pre-resolved lists as a parameter so the
    /// caller can compute them once per body pass.
    private func favoritesPickerButton(picks: QuickPickLists) -> some View {
        let rows = picks.all
        return DropdownPicker(
            label: "Quick picks",
            placeholder: "Quick picks",
            placeholderSymbol: "bolt.fill",
            selectedId: nil,
            isPullDown: true,
            richGroups: [
                RichDropdownGroup(
                    label: "Booked this week",
                    items: picks.booked.indices.map { (id: $0, attributedTitle: Self.quickPickTitle(for: picks.booked[$0])) }
                ),
                RichDropdownGroup(
                    label: "Favorites",
                    items: picks.favorites.indices.map {
                        (id: picks.booked.count + $0, attributedTitle: Self.quickPickTitle(for: picks.favorites[$0]))
                    }
                ),
            ],
            showsItemSeparators: true
        ) { index in
            guard rows.indices.contains(index) else { return }
            applyQuickPick(rows[index])
        }
        .fixedSize()
    }

    /// Compose a two-line `NSAttributedString` for a menu item:
    /// leading glyph + project on top, task on the bottom in a smaller
    /// secondary-color font. A favorite leads with a star, a booking
    /// with a briefcase; a booking with no known task says so. The task
    /// line is indented past the glyph so it aligns with the project.
    private static func quickPickTitle(for row: QuickPickRow) -> NSAttributedString {
        let titleFont = YieldFonts.nsTitle(12)
        let subtitleFont = YieldFonts.nsLabel(10)
        let result = NSMutableAttributedString()

        // Leading glyph (text attachment so the line height stays tight).
        let glyphSize = titleFont.pointSize
        let config = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .semibold)
            .applying(.init(paletteColors: [.labelColor]))
        let symbol = row.isBooked ? "briefcase.fill" : "star.fill"
        if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: row.isBooked ? "Booked" : "Favorite")?
            .withSymbolConfiguration(config) {
            glyph.size = NSSize(width: glyphSize, height: glyphSize)
            let attachment = NSTextAttachment()
            attachment.image = glyph
            attachment.bounds = NSRect(x: 0, y: -1, width: glyphSize, height: glyphSize)
            result.append(NSAttributedString(attachment: attachment))
            result.append(NSAttributedString(string: "  ", attributes: [.font: titleFont]))
        }

        // Project line (Client — [code] Project)
        let projectText = ProjectStatus.qualifiedName(client: row.clientName, project: row.displayName)
        result.append(NSAttributedString(
            string: "\(projectText)\n",
            attributes: [
                .font: titleFont,
                .foregroundColor: NSColor.labelColor,
            ]
        ))

        // Task line — leading spaces approximate the glyph + gap so
        // the task name aligns under the project text.
        result.append(NSAttributedString(
            string: "    \(row.taskName ?? "Choose a task")",
            attributes: [
                .font: subtitleFont,
                .foregroundColor: row.taskName == nil ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor,
            ]
        ))

        return result
    }

    /// Apply a menu row: select its project (loading its tasks) and
    /// the row's task — which may not be the one `selectProject` would
    /// pick, when the project has several favorites. A row with no task
    /// leaves the task picker empty for the user to fill.
    private func applyQuickPick(_ row: QuickPickRow) {
        guard let project = allProjects.first(where: { $0.harvestProjectId == row.projectId }) else { return }
        selectedProjectId = project.harvestProjectId
        selectedTaskId = nil
        availableTasks = project.taskAssignments.map { TaskOption(id: $0.task.id, name: $0.task.name) }
        duplicateConfirmEntries = nil
        if let taskId = row.taskId {
            selectTask(taskId)
        }
    }

    /// The task to select with `project`, or nil when Yield can't
    /// tell: `QuickPicks.preferredTask` fed from the favorites and the
    /// usage history.
    private static func preferredTask(for project: TimeComparisonViewModel.TimerProjectOption) -> Int? {
        QuickPicks.preferredTask(
            taskIds: project.taskAssignments.map(\.task.id),
            recentFavoriteTaskId: FavoritesStore.shared.mostRecentlyUsedFavorite(forProjectId: project.harvestProjectId)?.taskId,
            usualTaskId: ProjectTaskHistoryStore.shared.bestTask(forProjectId: project.harvestProjectId)
        )
    }

    // MARK: - Project Picker

    private var projectPicker: some View {
        DropdownPicker(
            label: "PROJECT",
            placeholder: "Select a project",
            isLoading: isLoadingProjects,
            groups: projectGroupsCache,
            selectedId: selectedProjectId
        ) { id in
            if let project = allProjects.first(where: { $0.harvestProjectId == id }) {
                selectProject(project)
            }
        }
    }

    /// Compute the project dropdown's grouped + sorted shape from
    /// the raw project list. Called once at load time and cached in
    /// `projectGroupsCache`; never read from the view body.
    private static func buildProjectGroups(
        from projects: [TimeComparisonViewModel.TimerProjectOption]
    ) -> [DropdownGroup] {
        let grouped = Dictionary(grouping: projects) { $0.clientName ?? "" }
        let sortedKeys = grouped.keys.sorted { a, b in
            if a.isEmpty { return false }
            if b.isEmpty { return true }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
        return sortedKeys.compactMap { key in
            guard let projects = grouped[key] else { return nil }
            let sorted = projects.sorted { $0.projectName.localizedCaseInsensitiveCompare($1.projectName) == .orderedAscending }
            return DropdownGroup(
                label: key.isEmpty ? nil : key,
                items: sorted.map { ($0.harvestProjectId, $0.displayName) }
            )
        }
    }

    // MARK: - Task Picker

    private var taskPicker: some View {
        DropdownPicker(
            label: "TASK",
            placeholder: selectedProjectId == nil ? "Select a project first..." : "Select a task",
            isLoading: false,
            items: availableTasks.map { ($0.id, $0.name) },
            selectedId: selectedTaskId,
            isDisabled: selectedProjectId == nil,
            favoritedIds: favoritedTaskIds
        ) { id in
            selectTask(id)
        }
        .opacity(selectedProjectId == nil ? 0.5 : 1)
    }

    /// Task ids favorited under the currently-selected project. The
    /// dropdown lights a star next to each so favorites are surfaced
    /// inline with the rest of the task list.
    private var favoritedTaskIds: Set<Int> {
        guard let projectId = selectedProjectId else { return [] }
        return Set(
            FavoritesStore.shared.favorites
                .filter { $0.projectId == projectId }
                .map { $0.taskId }
        )
    }

    // MARK: - Actions

    private func loadProjects() async {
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

    private func selectProject(_ project: TimeComparisonViewModel.TimerProjectOption) {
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

    private func selectTask(_ taskId: Int) {
        selectedTaskId = taskId
        refreshDuplicateConfirm()
    }

    /// Re-evaluate whether the duplicate-entry banner should be shown for
    /// the current (project, task, date) tuple. Called whenever any of
    /// those change.
    private func refreshDuplicateConfirm() {
        let existing = existingEntriesOnSelectedDate
        withAnimation(YieldMotion.layout(.easeInOut(duration: 0.15))) {
            duplicateConfirmEntries = existing.isEmpty ? nil : existing
        }
    }

    private var enteredHours: Double {
        Double(timeHours) + Double(timeMinutes) / 60.0
    }

    // The save / start / log paths dismiss the form *before* awaiting
    // the API round-trip. SwiftUI removes the form view immediately so
    // the user is back on the main panel; the in-flight request keeps
    // running, and the panel header's existing progress indicator
    // (driven by `viewModel.isLoading` via the `await refresh()` inside
    // each viewModel method) shows that work is happening. Errors land
    // in `viewModel.errorMessage`, which the panel renders.

    private func startTimer() async {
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

    private func logTime() async {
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

    private func saveEntry() async {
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

    private func deleteEntry() async {
        guard let entry = editingEntry else { return }
        onDismiss()
        await viewModel.deleteTimeEntry(entryId: entry.id)
    }

    /// Commit the timer-move flow. The view model resolves whether the
    /// destination is an existing today entry (merge) or a new one
    /// (create), adjusts the source, and starts/keeps whichever timer
    /// `switchTimer` says should run.
    private func commitTimerMove(switchTimer: Bool) async {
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
    private func addMeetingToSourceTimer() async {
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
    private func commitIdleMove() async {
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

    // MARK: - Delete Confirmation

    /// Inline replacement for the system `.confirmationDialog` —
    /// MenuBarExtra panels can't host system dialogs without losing
    /// key state, which causes the dialog to dismiss without firing
    /// its action. See `InlineConfirmationRow` for the shared shape.
    private var deleteConfirmRow: some View {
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
    private func unassignedBanner(projectName: String) -> some View {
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
    private func projectsLoadErrorBanner(_ message: String) -> some View {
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
    private func moveSourceBanner(_ move: TimeComparisonViewModel.PendingTimerMove) -> some View {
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
    private func moveTargetBanner(entries: [TimeEntryInfo]) -> some View {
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

    private func duplicateConfirmBanner(entries: [TimeEntryInfo]) -> some View {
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

// MARK: - Time Input

/// Single-field time input that accepts either `H:MM` or decimal-hours
/// formats and reformats to `H:MM` on commit. Mirrors Harvest's web
/// behavior so a paste of `1.5` lands as `1:30`. Keeps its external
/// API as separate `hours` and `minutes` `Int` bindings so the parent
/// form's save/start logic doesn't have to change. Internal (not
/// private) so XCTest can drive `parse`.
struct TimeInputView: View {
    @Binding var hours: Int
    @Binding var minutes: Int

    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("0:00", text: $text)
            .font(YieldFonts.mono(16, weight: .medium))
            .foregroundStyle(YieldColors.textPrimary)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .frame(width: 64)
            .focused($focused)
            .onSubmit { commit() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(height: YieldDimensions.inputFieldHeight)
            .background(YieldColors.surfaceDefault)
            .yieldBorder()
            .fixedSize(horizontal: true, vertical: false)
            .onAppear { text = Self.format(hours: hours, minutes: minutes) }
            // Push parseable text into the bindings on every keystroke
            // so the parent form sees the latest values even if the
            // user clicks Save without first blurring the field — only
            // commit (focus loss / submit) reformats the text back to
            // canonical `H:MM`, so partial inputs like `1:` or `1.`
            // don't get rewritten while the user is mid-edit.
            .onChange(of: text) { _, newText in
                guard focused, let (h, m) = Self.parse(newText) else { return }
                if hours != h { hours = h }
                if minutes != m { minutes = m }
            }
            // Edit-mode populate happens via the parent form's `.task`,
            // which runs after this view's `onAppear` — so without these
            // observers the field stays at the initial "0:00" even when
            // bindings get filled in moments later. The `text != ...`
            // guard keeps the also-fires-during-commit() path a no-op.
            .onChange(of: hours) { _, _ in
                guard !focused else { return }
                let formatted = Self.format(hours: hours, minutes: minutes)
                if text != formatted { text = formatted }
            }
            .onChange(of: minutes) { _, _ in
                guard !focused else { return }
                let formatted = Self.format(hours: hours, minutes: minutes)
                if text != formatted { text = formatted }
            }
    }

    private func commit() {
        if let (h, m) = Self.parse(text) {
            hours = h
            minutes = m
            text = Self.format(hours: h, minutes: m)
        } else {
            // Unparseable — restore the display from the last good values.
            text = Self.format(hours: hours, minutes: minutes)
        }
    }

    static func format(hours: Int, minutes: Int) -> String {
        "\(hours):\(String(format: "%02d", minutes))"
    }

    /// Parse a time entry. Accepts:
    ///   `H:MM`   →  literal hours/minutes
    ///   `H.MM` or `H,MM`  →  decimal hours (1.5 → 1h30m)
    ///   bare integer       →  whole hours (1 → 1h00m)
    /// Returns nil if the string is non-empty and unparseable; empty
    /// string returns (0, 0). Minutes over 59 carry into the hours; the
    /// most it returns is 99:59.
    static func parse(_ raw: String) -> (Int, Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return (0, 0) }

        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let hStr = parts[0].trimmingCharacters(in: .whitespaces)
            let mStr = parts[1].trimmingCharacters(in: .whitespaces)
            let h = hStr.isEmpty ? 0 : Int(hStr)
            let m = mStr.isEmpty ? 0 : Int(mStr)
            guard let h, let m, h >= 0, m >= 0 else { return nil }
            // Minutes past 59 carry into the hours (1:75 is 2:15, 0:90
            // is 1:30). They used to be cut to 59, which quietly logged
            // less than was typed. Clamped first so nothing overflows.
            let total = min(min(h, 100) * 60 + min(m, 6000), 99 * 60 + 59)
            return (total / 60, total % 60)
        }

        // Decimal hours — accept comma or period as the separator.
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        // `Double` also parses "inf", "nan" and numbers far too large
        // for an Int, and converting any of those traps. Anything past
        // the 99-hour cap comes out as 99:00, so clamp before converting.
        guard let decimal = Double(normalized), decimal.isFinite, decimal >= 0 else { return nil }
        let totalMinutes = Int((min(decimal, 100) * 60).rounded())
        return (min(totalMinutes / 60, 99), totalMinutes % 60)
    }
}
