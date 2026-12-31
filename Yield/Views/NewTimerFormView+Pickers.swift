import SwiftUI

/// The form's pickers: the favorite star, the calendar-event picker,
/// quick picks, and the project and task menus.
extension NewTimerFormView {
    // MARK: - Favorite Button

    /// True when the currently selected (project, task) combo is in the
    /// favorites store. Drives the star's filled/empty appearance.
    private var isCurrentSelectionFavorite: Bool {
        guard let projectId = selectedProjectId, let taskId = selectedTaskId else { return false }
        return FavoritesStore.shared.isFavorite(projectId: projectId, taskId: taskId)
    }

    var favoriteButton: some View {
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
    var calendarPickerButton: some View {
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
    func applyCalendarEvent(_ event: CalendarEvent) {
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
    func startTimerFromEvent(_ event: CalendarEvent) {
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
    func rememberMeeting(projectId: Int, taskId: Int) {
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
    struct QuickPickRow {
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
    struct QuickPickLists {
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
    var resolvedQuickPicks: QuickPickLists {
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
    func favoritesPickerButton(picks: QuickPickLists) -> some View {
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
    static func preferredTask(for project: TimeComparisonViewModel.TimerProjectOption) -> Int? {
        QuickPicks.preferredTask(
            taskIds: project.taskAssignments.map(\.task.id),
            recentFavoriteTaskId: FavoritesStore.shared.mostRecentlyUsedFavorite(forProjectId: project.harvestProjectId)?.taskId,
            usualTaskId: ProjectTaskHistoryStore.shared.bestTask(forProjectId: project.harvestProjectId)
        )
    }

    // MARK: - Project Picker

    var projectPicker: some View {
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
    static func buildProjectGroups(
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

    var taskPicker: some View {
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
}
