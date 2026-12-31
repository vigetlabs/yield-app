import SwiftUI

struct ProjectRowView: View {
    let project: ProjectStatus
    var effectiveLoggedHours: Double
    /// Entries to render in the drawer + day-by-day bar. The parent
    /// passes a day-filtered list when the weekday mini-bar filter is
    /// active; otherwise it passes `project.timeEntries`.
    let visibleEntries: [TimeEntryInfo]
    /// When non-nil, the row is being shown under an active day filter.
    /// The header time label switches from "week / booked" to
    /// "day / week-so-far" so the user can see how the filtered day
    /// contributes to the week total. Progress bar still reflects the
    /// week against booked.
    var dayFilteredHours: Double? = nil
    /// The day the weekday filter is focused on (YYYY-MM-DD), when active.
    /// The day-grid bar still renders every day's hours, but fades the
    /// non-selected days back so this one's segment reads as the focus.
    var selectedDay: String? = nil
    var onToggleEntryTimer: ((Int, Bool) -> Void)? = nil
    var onEditEntry: ((TimeEntryInfo) -> Void)? = nil
    var onDeleteEntry: ((TimeEntryInfo) -> Void)? = nil
    /// Quick-start a fresh, immediately-running today timer that copies
    /// a past-day entry's project, task, and note. Wired to each
    /// drawer entry's "Continue today" affordance.
    var onCopyEntryToToday: ((TimeEntryInfo) -> Void)? = nil
    /// Move part of a today entry's time to another task — the drawer's
    /// counterpart to the banner's Move Time. Today's entries only.
    var onMoveEntry: ((TimeEntryInfo) -> Void)? = nil
    var isHarvestDown: Bool = false
    var onStartTimerForProject: (() -> Void)? = nil
    /// Quick-start a timer for this project, bypassing the new-timer
    /// form. The task is resolved by `quickStartTaskId(for:)` — the
    /// explicit hard favorite when one exists, otherwise the inferred
    /// "soft favorite" (the task the user tends to log on this project
    /// lately). Receives `(projectId, taskId)`.
    var onQuickStartFavorite: ((Int, Int) -> Void)? = nil
    /// Restart this project's most recent today entry. Shown in the
    /// right-click menu when there's a today entry on the project and
    /// it's not currently running. Receives the entry id.
    var onResumeToday: ((Int) -> Void)? = nil
    /// When true, all write interactions are suppressed — no play/stop
    /// buttons, no context menus, no double-click-to-edit. Used for
    /// rendering past weeks (Harvest "submits" those entries and locking
    /// makes editing moot).
    var isReadOnly: Bool = false
    /// Monday of the week this row represents. Defaults to nil (current
    /// week); set to a specific date when rendering a past-week snapshot
    /// so the segmented bar aligns with that week's entries.
    var weekStart: Date? = nil
    /// Week-wide flag: any project logged weekend time this week, so the
    /// day-grid bar renders all seven days rather than just Mon–Fri.
    var weekHasWeekendActivity: Bool = false
    /// Draw the row's bottom hairline inset to the text margins rather
    /// than edge to edge. The list sets it on every row but the last
    /// of a client group, so a client's projects read as one
    /// group and the full-width lines fall between clients.
    var separatorInset: Bool = false
    /// User's weekly-hours target, read here so the drawer's day grid
    /// can size each cell to the daily target (weekly ÷ 5).
    @AppStorage(DefaultsKey.weeklyHoursTarget) private var weeklyHoursTarget = 40
    /// Open the drawer on first render. For previews and snapshot
    /// renders, which can't click the row; the app never sets it.
    var startsExpanded: Bool = false
    /// The user's toggle, once they've made one. Nil means "whatever
    /// `startsExpanded` says".
    @State private var expandedOverride: Bool? = nil
    private var isExpanded: Bool { expandedOverride ?? startsExpanded }
    @State private var isHovered: Bool = false
    /// True while the cursor is over the row's right-side zone
    /// (time / progress / actions). Drives the second stage of the
    /// quick-action reveal: row-hover shows a peek; zone-hover shows
    /// the icons in full.
    @State private var isActionZoneHovered: Bool = false

    private var hasEntries: Bool { !visibleEntries.isEmpty }

    /// Today's effective hours on this project (includes live-ticking offset
    /// while a timer is running on it). Used to drive the today segment in
    /// the expanded day-by-day bar so it updates in real time.
    private var effectiveTodayHours: Double {
        project.todayHours + (project.isTracking ? effectiveLoggedHours - project.loggedHours : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header. When there are no entries to expand into (booked-
            // only forecast projects, past-week rows without logged
            // time), render as a plain view rather than a disabled
            // Button — `.disabled` would dim the content even though
            // the row's data is still meant to be readable.
            let header = projectHeader
                .background(ProjectRowHeader.background(isHovered: isHovered, isExpanded: isExpanded))
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(YieldMotion.layout(.easeInOut(duration: 0.1))) { isHovered = hovering }
                }

            // The right-click menu attaches to the Button (not the
            // label inside it) so right-clicks reach it reliably; the
            // plain-view branch gets the same menu directly.
            // VoiceOver reads the header as one sentence (see
            // `ProjectRowHeader.accessibilityLabel`) and offers the
            // hover-only quick actions as its actions.
            if hasEntries {
                Button {
                    withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                        expandedOverride = !isExpanded
                    }
                } label: {
                    header
                }
                .buttonStyle(.plain)
                .contextMenu { rowContextMenu }
                .modifier(rowAccessibility)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .accessibilityHint(isExpanded ? "Hides this week's entries" : "Shows this week's entries")
            } else {
                header
                    .contextMenu { rowContextMenu }
                    .accessibilityElement(children: .ignore)
                    .modifier(rowAccessibility)
            }

            // Accordion drawer: day-by-day breakdown bar at the top, then the
            // project's time entries. Always in the view tree so the container
            // can animate between 0 and natural height; clipped() hides
            // overflow so contents reveal top-to-bottom as the height grows.
            drawerChrome(VStack(spacing: 0) {
                if project.isForecasted || !visibleEntries.isEmpty {
                    SegmentedProgressBarView(
                        // Always the full week's entries so every day's
                        // segment renders, even under a day filter — the
                        // filter dims the other days rather than hiding them.
                        entries: project.timeEntries,
                        todayEffectiveHours: effectiveTodayHours,
                        booked: project.bookedHours,
                        isDrawerExpanded: isExpanded,
                        dailyTarget: DateHelpers.dailyHours(fromWeekly: Double(weeklyHoursTarget)),
                        showWeekend: weekHasWeekendActivity,
                        weekStart: weekStart,
                        selectedDay: selectedDay
                    )
                    // Lined up with the project name above (19pt in)
                    // and the figures' right edge (16pt in), with the
                    // drawer's own padding. The header already ends in
                    // white space, so the bar needs little above it.
                    // (Its tooltip is a system one and needs no room
                    // reserved.)
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                }

                ForEach(visibleEntries) { entry in
                    TaskEntryRowView(
                        entry: entry,
                        isHarvestDown: isHarvestDown,
                        isReadOnly: isReadOnly,
                        onToggleTimer: {
                            onToggleEntryTimer?(entry.id, entry.isRunning)
                        },
                        onEditEntry: {
                            onEditEntry?(entry)
                        },
                        onDeleteEntry: {
                            onDeleteEntry?(entry)
                        },
                        onCopyToToday: {
                            onCopyEntryToToday?(entry)
                        },
                        onMoveTime: {
                            onMoveEntry?(entry)
                        }
                    )
                }
            })
            .frame(maxHeight: isExpanded ? .infinity : 0, alignment: .top)
            .clipped()
            // Clipped content still captures hit tests in SwiftUI, so collapsed
            // task rows can swallow right-clicks on views rendered below (e.g.
            // the Time Off row), showing their Edit/Delete Timer menu by
            // surprise. Disable hit testing while collapsed to prevent that.
            .allowsHitTesting(isExpanded)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(YieldColors.border)
                .frame(height: 1)
                // An open band is full-width, so its closing rule is too.
                .padding(.leading, separatorInset && !isExpanded ? 19 : 0)
                .padding(.trailing, separatorInset && !isExpanded ? 16 : 0)
        }
        // Clip the row's content to its own bounds so that during
        // list-level height transitions (e.g. switching tabs / weeks
        // when this row is being inserted or removed), text and other
        // content can't render outside the row's collapsing slot and
        // briefly overlap whatever's reflowing into the same Y.
        .clipped()
        // Auto-collapse the drawer when its last visible entry disappears
        // (typically: user deletes the only entry from the drawer). The
        // drawer has nothing to show in that state, and the
        // `hasEntries`-guarded tap gesture would prevent re-opening it
        // anyway — leaving it stuck open is just visual dead space.
        .onChange(of: visibleEntries.isEmpty) { _, isEmpty in
            if isEmpty, isExpanded {
                withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                    expandedOverride = false
                }
            }
        }
    }

    /// The drawer's container: the same grey the open header takes,
    /// edge to edge, so the project and its entries are one block. The
    /// row's edge line (green on the running project) carries on down
    /// the drawer's side.
    private func drawerChrome<Content: View>(_ content: Content) -> some View {
        content
            // Closed, the drawer is clipped to nothing on screen but
            // still in the tree; VoiceOver mustn't find it there.
            .modifier(AccessibilityHiddenWhen(hidden: !isExpanded))
            // The day bar and the entries each pad themselves by 8
            // horizontally (the entries' hover highlight needs the
            // room); these bring them to the project name's margin
            // (19pt) and the figures' right edge (16pt).
            .padding(.leading, 11)
            .padding(.trailing, 8)
            .padding(.bottom, 8)
            .background(YieldColors.surfaceDefault)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(ProjectRowHeader.statusLineColor(project))
                    .frame(width: 3)
            }
    }

    /// Builder-style setter for `separatorInset`, so the list can set
    /// it on a row its shared construction helper already built.
    func separatorInset(_ inset: Bool) -> Self {
        var copy = self
        copy.separatorInset = inset
        return copy
    }

    // MARK: - Project Header

    /// The header: status stripe, then `ProjectRowHeader`'s two columns
    /// with the hover-action zone wrapped around the time column.
    private var projectHeader: some View {
        HStack(alignment: .center, spacing: 0) {
            // Left colored line
            statusLine

            // Project details + time
            HStack {
                if let notes = project.forecastNotes {
                    ForecastNotesIcon(notes: notes)
                }

                ProjectRowHeader.leftColumn(headerContext)

                Spacer(minLength: 8)

                // Right-side zone: time/progress + quick actions.
                // Wrapped so we can attach a focused `.onHover` that
                // triggers the second stage of the action reveal.
                // Stage 1 (row-hover): icons peek at a few pt of width
                // — hint that they're there. Stage 2 (zone-hover):
                // icons reveal fully and the progress bar reflows. No
                // popover (popovers inside MenuBarExtra panels cause
                // window resize jumps).
                rightZone {
                    ProjectRowHeader.timeColumn(headerContext)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 16)
        }
        .frame(height: YieldDimensions.projectRowHeight)
    }

    private var headerContext: ProjectRowHeaderContext {
        ProjectRowHeaderContext(
            project: project,
            effectiveLoggedHours: effectiveLoggedHours,
            dayFilteredHours: dayFilteredHours,
            hasEntries: hasEntries,
            isExpanded: isExpanded
        )
    }

    /// Right-side zone: the time column plus the hover-revealed quick
    /// actions, with the two-stage reveal (row hover peeks, zone hover
    /// reveals).
    private func rightZone<Column: View>(@ViewBuilder column: () -> Column) -> some View {
        HStack(spacing: 0) {
            column()

            if hasOverflowActions {
                // Row hover → ellipsis; zone hover → the action bar.
                // 8pt gap before the actions, but only while they're
                // actually revealed — keeps the progress bar flush to
                // the panel edge when the zone is collapsed.
                HoverRevealZone(
                    showsPeek: showPeekIcon,
                    isZoneHovered: isActionZoneHovered,
                    width: rightZoneWidth,
                    leadingGap: rightZoneWidth > 0 ? 8 : 0
                ) {
                    quickActionsBar
                }
                // Hover-only; VoiceOver gets these as the row's actions.
                .accessibilityHidden(true)
            }
        }
        // The whole column counts as the zone, time figures included.
        .hoverRevealTracking($isActionZoneHovered)
    }

    // MARK: - Hover Quick-Action Buttons

    private var hasOverflowActions: Bool {
        // `.unassigned` is treated like `.prospective` for interaction:
        // every quick action (Add Time, Quick Start, Resume) would
        // dead-end because Harvest rejects time entries on projects the
        // user isn't a member of. The warning badge explains why; we
        // just don't offer actions that can't work. `.linked` only.
        !isReadOnly && project.harvestProjectId != nil && project.harvestLinkState == .linked
    }

    /// Number of quick-action buttons that will render for this row.
    /// Add Time is always present (when actionable); Resume and Quick
    /// Start are conditional on entry / favorite state. Must stay in
    /// lockstep with `quickActionsBar` — the reveal-zone width is sized
    /// from this count.
    private var quickActionCount: Int {
        guard let projectId = project.harvestProjectId else { return 0 }
        var count = 1 // Add Time
        if !project.isTracking, project.todayEntryId != nil { count += 1 }
        if quickStartTaskId(for: projectId) != nil { count += 1 }
        return count
    }

    /// The task Quick Start would launch for this project: the hard
    /// favorite (explicit user intent) when present, otherwise the
    /// soft favorite inferred from usage. `nil` when the project has
    /// neither — no bolt shown. Mirrors the new-timer form's
    /// hard-then-soft auto-select precedence.
    private func quickStartTaskId(for projectId: Int) -> Int? {
        if let favorite = FavoritesStore.shared.mostRecentlyUsedFavorite(forProjectId: projectId) {
            return favorite.taskId
        }
        return ProjectTaskHistoryStore.shared.bestTask(forProjectId: projectId)
    }

    /// Full natural width of the action bar: one slot per button, 4pt
    /// spacing between, +4pt leading padding. The slot follows the text
    /// size, as the buttons in it do: at a fixed 22pt the zone was
    /// narrower than its buttons at Large and Larger, and clipped them.
    private var quickActionsFullWidth: CGFloat {
        let n = quickActionCount
        guard n > 0 else { return 0 }
        return CGFloat(n) * HoverReveal.slot + CGFloat(max(n - 1, 0)) * 4 + 4
    }

    /// Three-stage reveal width for the right-side zone:
    ///   - Zone hovered → full action-bar width
    ///   - Row hovered  → 22pt (single peek-icon slot)
    ///   - Neither      → 0
    private var rightZoneWidth: CGFloat {
        guard hasOverflowActions else { return 0 }
        if isActionZoneHovered { return quickActionsFullWidth }
        if isHovered { return HoverReveal.slot }
        return 0
    }

    /// The peek ellipsis shows only when the row is hovered but the
    /// zone is not — i.e. the user has surfaced the affordance but
    /// hasn't committed to using it.
    private var showPeekIcon: Bool {
        hasOverflowActions && isHovered && !isActionZoneHovered
    }

    /// Row of icon buttons that appears on the right side of the
    /// project row while hovered. Each icon is a direct action — no
    /// menu / popover layer, so the click count drops from two to one.
    /// Number of buttons varies (1–3) depending on which actions apply.
    @ViewBuilder
    private var quickActionsBar: some View {
        HStack(spacing: 4) {
            if let projectId = project.harvestProjectId {
                if !project.isTracking, let entryId = project.todayEntryId {
                    quickActionButton(systemImage: "arrow.clockwise", help: "Resume Timer") {
                        onResumeToday?(entryId)
                    }
                }
                if let taskId = quickStartTaskId(for: projectId) {
                    quickActionButton(systemImage: "bolt.fill", help: "Quick Start") {
                        onQuickStartFavorite?(projectId, taskId)
                    }
                }
                quickActionButton(systemImage: "plus.circle.fill", help: "Add Time") {
                    onStartTimerForProject?()
                }
            }
        }
        .padding(.leading, 4)
    }

    /// Right-click menu: secondary path to the same actions the hover
    /// reveal offers — a backup with text labels alongside the icons,
    /// mirroring the timer banner's pairing of the two systems. Same
    /// items, same order, same gating as `quickActionsBar` — keep them
    /// in lockstep. Empty (no menu shown) when the row has no actions.
    @ViewBuilder
    private var rowContextMenu: some View {
        if hasOverflowActions, let projectId = project.harvestProjectId {
            if !project.isTracking, let entryId = project.todayEntryId {
                Button {
                    onResumeToday?(entryId)
                } label: {
                    Label("Resume Timer", systemImage: "arrow.clockwise")
                }
                .disabled(isHarvestDown)
            }
            if let taskId = quickStartTaskId(for: projectId) {
                Button {
                    onQuickStartFavorite?(projectId, taskId)
                } label: {
                    Label("Quick Start", systemImage: "bolt.fill")
                }
                .disabled(isHarvestDown)
            }
            Button {
                onStartTimerForProject?()
            } label: {
                Label("Add Time", systemImage: "plus.circle.fill")
            }
            .disabled(isHarvestDown)
        }
    }

    /// The header's label, notes and actions for VoiceOver: the quick
    /// actions only appear under the pointer, so they're offered as
    /// accessibility actions too — same items, same gating as
    /// `quickActionsBar` and `rowContextMenu`. Forecast notes, which
    /// otherwise live in a hover popover, are extra content.
    private var rowAccessibility: RowAccessibility {
        var actions: [(String, () -> Void)] = []
        if hasOverflowActions, !isHarvestDown, let projectId = project.harvestProjectId {
            if !project.isTracking, let entryId = project.todayEntryId {
                actions.append(("Resume Timer", { onResumeToday?(entryId) }))
            }
            if let taskId = quickStartTaskId(for: projectId) {
                actions.append(("Quick Start", { onQuickStartFavorite?(projectId, taskId) }))
            }
            actions.append(("Add Time", { onStartTimerForProject?() }))
        }
        return RowAccessibility(
            label: ProjectRowHeader.accessibilityLabel(headerContext),
            notes: project.forecastNotes,
            actions: actions
        )
    }

    @ViewBuilder
    private func quickActionButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(YieldFonts.system(size: 14, weight: .semibold))
                .foregroundStyle(YieldColors.textSecondary)
                .frame(width: YieldDimensions.sized(22), height: YieldDimensions.sized(22))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .disabled(isHarvestDown)
        .opacity(isHarvestDown ? 0.4 : 1)
    }

    // MARK: - Status Line

    private var statusLine: some View {
        Rectangle()
            .fill(ProjectRowHeader.statusLineColor(project))
            .frame(width: 3)
            .frame(maxHeight: .infinity)
    }
}
