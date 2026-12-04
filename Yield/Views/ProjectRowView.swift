import SwiftUI

struct ProjectRowView<Layout: ProjectRowLayout>: View {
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
    /// than edge to edge. The System list sets it on every row but the
    /// last of a client group, so a client's projects read as one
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
        let band = Layout.usesBandDrawer
        return VStack(alignment: .leading, spacing: 0) {
            // Header. When there are no entries to expand into (booked-
            // only forecast projects, past-week rows without logged
            // time), render as a plain view rather than a disabled
            // Button — `.disabled` would dim the content even though
            // the row's data is still meant to be readable.
            let header = projectHeader
                .background(Layout.headerBackground(isHovered: isHovered, isExpanded: isExpanded))
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.1)) { isHovered = hovering }
                }

            // The right-click menu attaches to the Button (not the
            // label inside it) so right-clicks reach it reliably; the
            // plain-view branch gets the same menu directly.
            if hasEntries {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expandedOverride = !isExpanded
                    }
                } label: {
                    header
                }
                .buttonStyle(.plain)
                .contextMenu { rowContextMenu }
            } else {
                header
                    .contextMenu { rowContextMenu }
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
                    // Left padding matches the task-entry text indent (32)
                    // so the bar aligns with the rows below it. Top padding
                    // doubled (20) so there's room for the hover tooltip to
                    // float above the bar without being clipped.
                    // Band: lined up with the project name above (19pt
                    // in) and the figures' right edge (16pt in). The
                    // header already ends in white space, so the bar
                    // needs little above it. (Its tooltip is a system
                    // one and needs no room reserved.)
                    .padding(.leading, band ? 8 : 32)
                    .padding(.trailing, band ? 8 : 16)
                    .padding(.top, band ? 2 : 20)
                    .padding(.bottom, band ? 6 : 10)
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
                        },
                        compact: band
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
                .padding(.leading, separatorInset && !(Layout.usesBandDrawer && isExpanded) ? 19 : 0)
                .padding(.trailing, separatorInset && !(Layout.usesBandDrawer && isExpanded) ? 16 : 0)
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
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedOverride = false
                }
            }
        }
    }

    /// The drawer's container. Editorial: nothing — its entries are
    /// full-width rows. Band layouts: the same grey the open header
    /// takes, edge to edge, so the project and its entries are one
    /// block. The row's edge line (green on the running project)
    /// carries on down the drawer's side.
    @ViewBuilder
    private func drawerChrome<Content: View>(_ content: Content) -> some View {
        if Layout.usesBandDrawer {
            content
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
                        .fill(Layout.statusLineColor(project))
                        .frame(width: 3)
                }
        } else {
            content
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

    /// The header: status stripe, then the layout's two columns with
    /// the hover-action zone wrapped around the time column. `Layout`
    /// is a type parameter chosen by the parent (see `ProjectRowLayout`).
    /// Everything below the header — drawer, hover actions, menus,
    /// gestures — is shared by both layouts.
    private var projectHeader: some View {
        HStack(alignment: .center, spacing: 0) {
            // Left colored line
            statusLine

            // Project details + time
            HStack {
                if let notes = project.forecastNotes {
                    ForecastNotesIcon(notes: notes)
                }

                Layout.leftColumn(headerContext)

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
                    Layout.timeColumn(headerContext)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 16)
        }
        .frame(height: project.isForecasted ? YieldDimensions.projectRowForecastedHeight : YieldDimensions.projectRowDefaultHeight)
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
    /// actions. Shared by both header layouts so the two-stage reveal
    /// (row hover peeks, zone hover reveals) is one implementation.
    private func rightZone<Column: View>(@ViewBuilder column: () -> Column) -> some View {
        HStack(spacing: 0) {
            column()

            if hasOverflowActions {
                // Cross-faded reveal:
                //   - Row hover → ellipsis "peek" icon (single
                //     22pt affordance hinting that actions
                //     exist).
                //   - Zone hover → icon fades out, action bar
                //     fades in with its trailing-aligned slide.
                // Both children share the ZStack's trailing
                // edge so the visual swap happens in place.
                ZStack(alignment: .trailing) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(YieldColors.textSecondary)
                        .frame(width: 22, height: 22)
                        .opacity(showPeekIcon ? 1 : 0)

                    quickActionsBar
                        .fixedSize()
                        .opacity(isActionZoneHovered ? 1 : 0)
                }
                .frame(width: rightZoneWidth, alignment: .trailing)
                .clipped()
                // 8pt gap before the actions, but only while they're
                // actually revealed — keeps the progress bar flush to
                // the panel edge when the zone is collapsed.
                .padding(.leading, rightZoneWidth > 0 ? 8 : 0)
            }
        }
        // Expand the hit area to the full row height so the
        // cursor doesn't drift out of the hover zone when it
        // strays above or below the icons. The visible content
        // stays centered (HStack default), only the hit-test
        // frame grows. `.contentShape` applied after the frame
        // uses the taller bounds; it also collapses any
        // transparent gaps between the time VStack and the
        // action bar so hover doesn't flip false/true as the
        // cursor crosses invisible HStack-spacing.
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.1)) {
                isActionZoneHovered = hovering
            }
        }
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

    /// Full natural width of the action bar: 22pt per button, 4pt
    /// spacing between, +4pt leading padding.
    private var quickActionsFullWidth: CGFloat {
        let n = quickActionCount
        guard n > 0 else { return 0 }
        return CGFloat(n) * 22 + CGFloat(max(n - 1, 0)) * 4 + 4
    }

    /// Three-stage reveal width for the right-side zone:
    ///   - Zone hovered → full action-bar width
    ///   - Row hovered  → 22pt (single peek-icon slot)
    ///   - Neither      → 0
    private var rightZoneWidth: CGFloat {
        guard hasOverflowActions else { return 0 }
        if isActionZoneHovered { return quickActionsFullWidth }
        if isHovered { return 22 }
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

    @ViewBuilder
    private func quickActionButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(YieldColors.textSecondary)
                .frame(width: 22, height: 22)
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
            .fill(Layout.statusLineColor(project))
            .frame(width: 3)
            .frame(maxHeight: .infinity)
    }
}

// Shared hours:minutes formatter used by ProjectRowView and TaskEntryRowView
private func formatHM(_ hours: Double) -> String {
    ThemeStore.shared.theme.duration(Swift.abs(hours))
}

// MARK: - Progress Bar

struct ProgressBarView: View {
    let logged: Double
    let booked: Double
    /// When non-nil, the row is filtered to a single day. The week fill
    /// dims to 50% and a full-opacity overlay shows the day's portion of
    /// the week so far.
    var dayLogged: Double? = nil

    private var ratio: Double {
        guard booked > 0 else { return 0 }
        return max(logged / booked, 0)
    }

    private var isOver: Bool { ratio > 1.0 }

    private var barColor: Color {
        // On track is green in both themes, running or not: grey bars
        // on every idle project made the list look switched off. The
        // running project is told apart by its edge line, not its bar.
        return isOver ? YieldStatusColors.over : YieldStatusColors.under
    }

    /// Normalized fill: when over, the "booked" portion shrinks to show overage visually.
    /// e.g. 24h/12h (2x) → booked fills 50%, overage fills remaining 50%.
    private var bookedFill: Double {
        guard ratio > 1.0 else { return max(ratio, 0) }
        // Invert: booked portion = 1/ratio (shrinks as overage grows), min 20% so it stays visible
        return max(1.0 / min(ratio, 5.0), 0.2)
    }

    /// Width fraction for the day overlay. Scales the day's share of the
    /// week against the week's rendered fill, so the overlay always sits
    /// within the week fill regardless of over/under state.
    private var dayFill: Double {
        guard let dayLogged, dayLogged > 0, logged > 0 else { return 0 }
        return bookedFill * min(max(dayLogged / logged, 0), 1)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Background: overage color when over, default otherwise
            RoundedRectangle(cornerRadius: YieldRadius.progressBar)
                .fill(isOver ? YieldStatusColors.over.opacity(0.4) : YieldColors.progressTrack)
                .frame(width: YieldDimensions.progressBarWidth, height: YieldDimensions.progressBarHeight)

            // Fill: booked portion. Dimmed when a day filter is active so
            // the day overlay reads as the focal element.
            RoundedRectangle(cornerRadius: YieldRadius.progressBar)
                .fill(barColor)
                .opacity(dayLogged != nil ? 0.4 : 1.0)
                .frame(
                    width: YieldDimensions.progressBarWidth * bookedFill,
                    height: YieldDimensions.progressBarHeight
                )
                .animation(.easeInOut(duration: 0.4), value: bookedFill)

            // Day overlay: full-opacity slice of the week fill.
            if dayLogged != nil {
                RoundedRectangle(cornerRadius: YieldRadius.progressBar)
                    .fill(barColor)
                    .frame(
                        width: YieldDimensions.progressBarWidth * dayFill,
                        height: YieldDimensions.progressBarHeight
                    )
                    .animation(.easeInOut(duration: 0.4), value: dayFill)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: YieldRadius.progressBar))
    }
}

// MARK: - Segmented Progress Bar (expanded day-by-day view)

/// Fixed day-grid progress bar. The week is divided into equal-width
/// cells — one per weekday (Mon–Fri), or all seven days when the week
/// has weekend activity — and each cell represents `dailyTarget` hours
/// (the weekly-hours setting ÷ 5). A day's tracked hours fill its cell
/// on that scale, capping at a full cell when the day exceeds the
/// target (the excess isn't drawn; the tooltip still shows the real
/// total). The fill turns from green to red at the point where
/// cumulative tracked hours cross the project's *booked* budget, so the
/// over-budget moment is visible within the exact day it happened.
struct SegmentedProgressBarView: View {
    let entries: [TimeEntryInfo]
    let todayEffectiveHours: Double
    let booked: Double
    let isDrawerExpanded: Bool
    /// Hours one cell represents — the daily target (weekly ÷ 5). A
    /// full cell = this many hours; a day's fill is `hours / dailyTarget`
    /// capped at 1.
    var dailyTarget: Double
    /// Render all seven days rather than just Mon–Fri. Set week-wide
    /// (any project worked the weekend) so every bar shares the grid.
    var showWeekend: Bool = false
    /// Monday of the week this bar represents. Defaults to the current
    /// week; pass a different value when rendering a past-week snapshot
    /// so the day grid matches the entries' spent_date values.
    var weekStart: Date? = nil
    /// When a day filter is active (YYYY-MM-DD), this day's cell stays at
    /// full strength while the others fade back — highlighting the focused
    /// day without hiding the rest of the week.
    var selectedDay: String? = nil

    /// Scales every fill from 0 → 1. Animated to 1 when the parent
    /// drawer opens and snapped back to 0 when it closes, giving a "fill
    /// sweep" on each open without playing the animation in reverse when
    /// the drawer collapses (clipped content doesn't need to animate).
    @State private var fillProgress: Double = 0

    /// One cell of the grid: the day's shown (capped) hours, split into
    /// the portion within budget (under color) and the portion past it
    /// (over color). Cumulative across days, so the over split only
    /// appears once the running total crosses `booked`.
    private struct DayCell: Identifiable {
        let id: String          // date string
        let label: String       // "Mon", etc.
        let actualHours: Double  // real logged total (for the tooltip)
        let shownHours: Double   // min(actual, dailyTarget) — what's drawn
        let underHours: Double
        let overHours: Double
        let isToday: Bool
    }

    /// The grid's cells in calendar order. Cumulative budget tracking
    /// uses the *shown* (capped) hours so the drawn green/red matches
    /// what's on screen. Today's hours come from `todayEffectiveHours`
    /// so the live-ticking timer shows up.
    private var cells: [DayCell] {
        let resolvedWeekStart = weekStart ?? DateHelpers.currentWeekBounds().start
        let todayString = DateHelpers.dateFormatter.string(from: Date())
        let calendar = Calendar.current

        var hoursByDate: [String: Double] = [:]
        for entry in entries {
            hoursByDate[entry.date, default: 0] += entry.hours
        }

        let dayCount = showWeekend ? 7 : DateHelpers.workdaysPerWeek
        let cap = booked > 0 ? booked : .infinity
        var cumulative: Double = 0
        var result: [DayCell] = []
        for i in 0..<dayCount {
            guard let date = calendar.date(byAdding: .day, value: i, to: resolvedWeekStart) else { continue }
            let dateStr = DateHelpers.dateFormatter.string(from: date)
            let isToday = dateStr == todayString
            let actual = isToday ? todayEffectiveHours : (hoursByDate[dateStr] ?? 0)
            let shown = min(actual, dailyTarget)

            let remaining = max(cap - cumulative, 0)
            let under = min(shown, remaining)
            let over = shown - under
            cumulative += shown

            result.append(DayCell(
                id: dateStr,
                label: DateHelpers.weekdayLabels[i],
                actualHours: actual,
                shownHours: shown,
                underHours: under,
                overHours: over,
                isToday: isToday
            ))
        }
        return result
    }

    var body: some View {
        GeometryReader { geo in
            grid(totalWidth: geo.size.width)
        }
        .frame(height: 8)
        .onChange(of: isDrawerExpanded) { _, expanded in
            if expanded {
                withAnimation(.easeOut(duration: 0.6).delay(0.1)) {
                    fillProgress = 1
                }
            } else {
                // Wait until the drawer's close animation (0.2s) finishes
                // before snapping the fill back to 0, so the bar stays
                // visible during the close and the reset happens while
                // the drawer is already clipped out of view.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    fillProgress = 0
                }
            }
        }
    }

    @ViewBuilder
    private func grid(totalWidth: CGFloat) -> some View {
        let dayCells = cells
        // Reserve the 2pt inter-cell gaps before dividing the remaining
        // width evenly, so N equal cells + (N-1) gaps exactly fill the
        // container.
        let gapCount = max(dayCells.count - 1, 0)
        let cellWidth = max((totalWidth - CGFloat(gapCount) * 2) / CGFloat(max(dayCells.count, 1)), 0)
        let target = max(dailyTarget, 0.0001)

        HStack(spacing: 2) {
            ForEach(dayCells) { cell in
                // Each cell: a neutral slot (so empty days read as empty
                // cells in the grid) with the day's fill inside. Under
                // (green) and over (red) sit adjacent so the color break
                // lands at the exact hour the budget was crossed.
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(YieldColors.progressTrack)

                    HStack(spacing: 0) {
                        if cell.underHours > 0 {
                            Rectangle()
                                .fill(YieldStatusColors.under)
                                .frame(width: max(CGFloat(cell.underHours / target) * cellWidth * fillProgress, 0))
                                // Round the right edge only when this is the
                                // trailing segment (no over fill after it).
                                .clipShape(.rect(bottomTrailingRadius: cell.overHours > 0 ? 0 : 2,
                                                 topTrailingRadius: cell.overHours > 0 ? 0 : 2))
                        }
                        if cell.overHours > 0 {
                            Rectangle()
                                .fill(YieldStatusColors.over)
                                .frame(width: max(CGFloat(cell.overHours / target) * cellWidth * fillProgress, 0))
                                .clipShape(.rect(bottomTrailingRadius: 2, topTrailingRadius: 2))
                        }
                    }
                }
                .frame(width: cellWidth, height: 8)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .opacity(cellOpacity(for: cell))
                .animation(.easeInOut(duration: 0.2), value: selectedDay)
                .help("\(cell.label): \(formatHMColon(cell.actualHours))")
            }
        }
        .frame(width: totalWidth, height: 8, alignment: .leading)
    }

    /// Per-cell strength. Under a day filter the focused day stays full
    /// and the rest fade well back so the selection reads as a spotlight;
    /// with no filter, today gets a gentle lift over the other days.
    private func cellOpacity(for cell: DayCell) -> Double {
        if let selectedDay {
            return cell.id == selectedDay ? 1.0 : 0.3
        }
        return cell.isToday ? 1.0 : 0.75
    }

    /// Format hours as "H:MM" (e.g. 3.25 → "3:15"). Tooltip-friendly.
    private func formatHMColon(_ hours: Double) -> String { hours.formattedColon }
}

// MARK: - Task Entry Row

struct TaskEntryRowView: View {
    let entry: TimeEntryInfo
    var isHarvestDown: Bool = false
    var isReadOnly: Bool = false
    var onToggleTimer: (() -> Void)? = nil
    var onEditEntry: (() -> Void)? = nil
    var onDeleteEntry: (() -> Void)? = nil
    /// Quick-start a fresh timer on today by copying this entry's
    /// project, task, and note. Only meaningful for entries on an
    /// earlier day of the current week (the drawer is read-only for
    /// past weeks), so the affordance is gated on `!isToday &&
    /// !isReadOnly` at the call sites below.
    var onCopyToToday: (() -> Void)? = nil
    /// Today's entries only: move some of this entry's time elsewhere.
    var onMoveTime: (() -> Void)? = nil
    /// One line — task, then notes in secondary ink — on the band, with
    /// no hairline between entries and a smaller timer button. The
    /// System drawer; Editorial keeps the two-line row.
    var compact: Bool = false
    @State private var isHovered: Bool = false
    /// Second stage of the past-entry quick-action reveal: true when
    /// the cursor is specifically over the trailing action zone (not
    /// just the row). Drives the ellipsis-peek → bolt cross-fade,
    /// mirroring the project header's two-stage hover behavior.
    @State private var isActionZoneHovered: Bool = false

    private var hasNotes: Bool {
        if let notes = entry.notes, !notes.isEmpty { return true }
        return false
    }

    /// Width of the "Now" / "Today" / "Mon" column in compact entries.
    private static let compactDayWidth: CGFloat = 42

    var body: some View {
        // Parse the entry's date once per body pass and derive both
        // `isToday` (gates the play/stop button) and `formatDay` from
        // the result. Previously these were two independent computed
        // properties that each parsed the string with DateFormatter
        // — at ~30 visible rows per drawer that was 60+ parses per
        // body pass for no good reason.
        let parsedDate = DateHelpers.dateFormatter.date(from: entry.date)
        let isToday = parsedDate.map { Calendar.current.isDateInToday($0) } ?? false

        // spacing 0 so the collapsed (zero-width) action zone doesn't
        // reserve a phantom 8pt gap that insets the day-label column from
        // the panel edge — that's what made the day names fall short of the
        // segmented bar's right edge above. The gap before a real trailing
        // control (play button / revealed action) is re-added explicitly.
        return HStack(spacing: 0) {
            // Task details + time info (double-click to edit)
            HStack {
                if compact {
                    // Task, then notes, as one truncating line: the
                    // notes are what gives way when space is short.
                    (Text(entry.taskName)
                        .font(YieldFonts.titleSmall)
                        .foregroundStyle(YieldColors.textPrimary)
                     + Text(hasNotes ? "  ·  \(entry.notes ?? "")" : "")
                        .font(YieldFonts.rowSubtitle)
                        .foregroundStyle(YieldColors.textSecondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    VStack(alignment: .leading, spacing: hasNotes ? 6 : 0) {
                        Text(entry.taskName)
                            .font(YieldFonts.titleSmall)
                            .foregroundStyle(YieldColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: 226, alignment: .leading)

                        if let notes = entry.notes, !notes.isEmpty {
                            Text(notes)
                                .font(YieldFonts.labelNote)
                                .foregroundStyle(YieldColors.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                // The letter-spacing was tuned for Editorial's
                                // DM Sans italic; the system font doesn't want it.
                                .tracking(ThemeStore.shared.theme.usesRefreshedLayout ? 0 : 0.36)
                        }
                    }
                    .frame(width: 268, alignment: .leading)
                }

                Spacer()

                HStack(spacing: 8) {
                    if entry.isRunning {
                        Image(systemName: "clock")
                            .font(.system(size: 9))
                            .foregroundStyle(YieldColors.greenAccent)
                    }

                    if entry.isLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(YieldColors.textSecondary)
                            .help("Submitted in Harvest, so it can’t be changed")
                    }

                    Text(formatHoursMinutes(entry.hours))
                        .font(YieldFonts.monoXS)
                        .foregroundStyle(entry.isRunning ? YieldColors.greenAccent : YieldColors.textSecondary)

                    if entry.isRunning {
                        Group {
                            if ThemeStore.shared.theme.usesRefreshedLayout {
                                YieldBadge(text: "Now", tint: YieldColors.greenAccent, ink: YieldColors.System.greenInk)
                            } else {
                                Text("Now")
                                    .font(YieldFonts.monoXS)
                                    .foregroundStyle(YieldColors.greenAccent)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .background(YieldColors.greenDim)
                                    .clipShape(RoundedRectangle(cornerRadius: YieldRadius.button))
                            }
                        }
                            // Compact: badge and day label share a
                            // column width so the times line up above
                            // one another.
                            .frame(minWidth: compact ? Self.compactDayWidth : nil, alignment: .trailing)
                    } else {
                        Text(formatDayLabel(for: parsedDate))
                            .font(YieldFonts.monoXS)
                            .foregroundStyle(YieldColors.textSecondary)
                            // Leading-only padding: keep the gap from the
                            // hours value but let the day glyph sit flush to
                            // the column's right edge so it lines up with the
                            // segmented bar. (The "Now" badge keeps symmetric
                            // padding — it needs it for its background pill.)
                            .padding(.leading, 4)
                            .padding(.vertical, 2)
                            .frame(minWidth: compact ? Self.compactDayWidth : nil, alignment: .trailing)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard !isHarvestDown, !isReadOnly, !entry.isLocked else { return }
                onEditEntry?()
            }

            // Play/stop button (only for today's entries, hidden when
            // read-only or submitted)
            if isToday && !isReadOnly && !entry.isLocked {
                // Move Time reveal, ahead of the play/stop control — the
                // same zone-before-controls order the banner uses, so
                // revealing it never shifts the control the cursor is
                // heading for. Same peek/reveal staging as the past-day
                // rows' Continue-today zone.
                ZStack(alignment: .trailing) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(YieldColors.textSecondary)
                        .frame(width: 22, height: 22)
                        .opacity(isHovered && !isActionZoneHovered ? 1 : 0)

                    Button(action: { onMoveTime?() }) {
                        Image(systemName: "arrow.turn.up.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(YieldColors.textSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isHarvestDown)
                    .opacity(isActionZoneHovered ? (isHarvestDown ? 0.4 : 1) : 0)
                    .allowsHitTesting(isActionZoneHovered)
                    .help("Move Time…")
                }
                .frame(width: (isHovered || isActionZoneHovered) ? 22 : 0, alignment: .trailing)
                .clipped()
                .padding(.leading, (isHovered || isActionZoneHovered) ? 8 : 0)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.1)) {
                        isActionZoneHovered = hovering
                    }
                }

                Button(action: { onToggleTimer?() }) {
                    // System: outlined glyphs, matching the banner's controls.
                    Image(systemName: ThemeStore.shared.theme.usesCircularControls
                        ? (entry.isRunning ? "stop" : "play")
                        : (entry.isRunning ? "stop.fill" : "play.fill"))
                        .font(ThemeStore.shared.theme.usesCircularControls
                            ? .system(size: 11, weight: .semibold)
                            : .system(size: 10))
                }
                .buttonStyle(TimerControlButtonStyle(
                    borderColor: entry.isRunning ? YieldColors.greenAccent : YieldColors.buttonBorder,
                    // System: a resting play button is the kit's shaded icon
                    // button — primary glyph on a primary tint.
                    // Stop is neutral there too, as it is on the timer bar;
                    // the green time and "Now" badge already say it's running.
                    foregroundColor: ThemeStore.shared.theme.usesRefreshedLayout
                        ? (entry.isRunning ? YieldColors.textSecondary : YieldColors.controlAccent)
                        : (entry.isRunning ? YieldColors.greenAccent : YieldColors.textSecondary),
                    destructiveOnHover: entry.isRunning,
                    size: compact ? 20 : YieldDimensions.timerButtonSize
                ))
                .disabledWhenHarvestDown(isHarvestDown)
                .padding(.leading, 8)
            } else if isToday && !isReadOnly {
                // Submitted today: nothing to restart or move. Compact
                // keeps the play button's slot so the columns line up.
                Color.clear
                    .frame(width: compact ? 20 : 0, height: 0)
                    .padding(.leading, compact ? 8 : 0)
            } else if !isReadOnly {
                // Past-day entry in the current week: quick-start that
                // copies project + task + note onto a fresh, immediately-
                // running today timer. Two-stage reveal mirrors the
                // project header so the row doesn't carry a permanent
                // reserved slot:
                //   - idle        → zone width 0 (no bump; hours + day
                //                    label sit flush right)
                //   - row hover   → 24pt ellipsis "peek" hints actions
                //   - zone hover  → ellipsis cross-fades to the bolt
                // Peek and reveal share the same 24pt width so the swap
                // happens in place with no second reflow.
                ZStack(alignment: .trailing) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(YieldColors.textSecondary)
                        .frame(width: 22, height: 22)
                        .opacity(isHovered && !isActionZoneHovered ? 1 : 0)

                    // Styled to match the project-header quick-action
                    // buttons (`quickActionButton`): plain style, 14pt
                    // semibold glyph in textSecondary, 22pt hit frame —
                    // no border/box, so the two quick-start affordances
                    // read as the same control at different levels.
                    Button(action: { onCopyToToday?() }) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(YieldColors.textSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isHarvestDown)
                    .opacity(isActionZoneHovered ? (isHarvestDown ? 0.4 : 1) : 0)
                    .allowsHitTesting(isActionZoneHovered)
                    .help("Continue today")
                }
                // Compact: the slot is always reserved, at the play/stop
                // button's width, so past-day entries keep their times
                // and day labels in the same columns as today's.
                .frame(width: compact ? 20 : ((isHovered || isActionZoneHovered) ? 22 : 0), alignment: .trailing)
                .clipped()
                // 8pt gap before the zone, but only while it has width — keeps
                // the day-label column flush right when the zone is collapsed.
                .padding(.leading, (compact || isHovered || isActionZoneHovered) ? 8 : 0)
                // Grow the hit area to full row height so the cursor
                // doesn't fall out of the zone above/below the icon,
                // matching the header's action-zone behavior.
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.1)) {
                        isActionZoneHovered = hovering
                    }
                }
            }
        }
        .modifier(EntryRowChrome(compact: compact, isHovered: isHovered))
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.1)) { isHovered = hovering }
        }
        .contextMenu {
            if !isReadOnly {
                if !isToday {
                    Button {
                        onCopyToToday?()
                    } label: {
                        Label("Continue today", systemImage: "bolt.fill")
                    }
                    .disabled(isHarvestDown)
                    Divider()
                }
                if entry.isLocked {
                    // Says why Edit, Move and Delete are missing.
                    Label("Submitted in Harvest", systemImage: "lock.fill")
                        .disabled(true)
                } else {
                    Button {
                        onEditEntry?()
                    } label: {
                        Label("Edit Timer", systemImage: "pencil")
                    }
                    .disabled(isHarvestDown)
                    // Banner order: Edit, Move, Delete.
                    if isToday {
                        Button {
                            onMoveTime?()
                        } label: {
                            Label("Move Time…", systemImage: "arrow.turn.up.right")
                        }
                        .disabled(isHarvestDown)
                    }
                    Button(role: .destructive) {
                        onDeleteEntry?()
                    } label: {
                        Label("Delete Timer", systemImage: "trash")
                    }
                    .disabled(isHarvestDown)
                }
            }
        }
        .overlay(alignment: .bottom) {
            // Compact entries sit on the band and need no rule between them.
            Rectangle()
                .fill(YieldColors.border)
                .frame(height: compact ? 0 : 1)
        }
    }

    private func formatHoursMinutes(_ hours: Double) -> String {
        formatHM(hours)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f
    }()

    /// Pre-parsed-date variant. Returns the raw `entry.date` string
    /// when the parse failed (matches the old fallback shape).
    private func formatDayLabel(for date: Date?) -> String {
        guard let date else { return entry.date }
        if Calendar.current.isDateInToday(date) { return "Today" }
        return Self.dayFormatter.string(from: date)
    }
}

/// Padding and hover fill for a drawer entry. The two branches are
/// separate on purpose: the full-width one is the original modifier
/// chain, untouched, so Editorial's drawer can't drift.
private struct EntryRowChrome: ViewModifier {
    let compact: Bool
    let isHovered: Bool

    func body(content: Content) -> some View {
        if compact {
            content
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHovered ? YieldColors.surfaceActive : Color.clear)
                )
        } else {
            content
                .padding(.leading, 32)
                .padding(.trailing, 16)
                .padding(.vertical, 12)
                .background(isHovered ? YieldColors.surfaceDefault : Color.clear)
        }
    }
}
