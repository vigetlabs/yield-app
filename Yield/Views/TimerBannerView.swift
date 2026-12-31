import SwiftUI

/// Top-of-panel banner for the active or paused Harvest timer. Always
/// rendered: when no timer is set it shrinks to a thin gradient strip,
/// when one is set it expands to its natural height with the timer
/// content fading in. One persistent view (rather than a swap between
/// a strip and a banner) keeps the transition reading as one row
/// growing rather than two components handing off.
struct TimerBannerView: View {
    let viewModel: TimeComparisonViewModel
    var onEditEntry: ((TimeEntryInfo) -> Void)? = nil
    var onDeleteEntry: ((TimeEntryInfo) -> Void)? = nil
    /// Opens the new-timer form: the play button on System's idle bar.
    var onStartTimer: (() -> Void)? = nil

    @State private var colonOn: Bool = true
    /// Measured at first layout via `onGeometryChange`; the initial
    /// value is just a stale-until-measured estimate.
    @State private var contentHeight: CGFloat = 74
    /// Banner-level hover — stage 1 of the action reveal (the ellipsis
    /// peek). Mirrors the project rows' two-stage quick-action system.
    @State private var isHovered: Bool = false
    /// True while the cursor is over the action zone itself — stage 2:
    /// the ellipsis cross-fades to the Edit / Move / Delete icons.
    @State private var isActionZoneHovered: Bool = false

    /// The bar is always there, at one height. With no timer it shows
    /// an idle state instead of collapsing, so this place in the panel
    /// is always occupied and the list below never moves when a timer
    /// starts or stops.
    ///
    /// System draws it flat with round outlined controls; Editorial
    /// keeps its gradient wash and its square filled controls.
    private var kit: Bool { ThemeStore.shared.theme.usesKitStyle }

    /// Whether a timer is set (active or paused). The view is always
    /// rendered; this drives the slot's expanded vs. strip height and
    /// whether the timer content fades in.
    private var hasTimer: Bool { viewModel.isTimerBannerVisible }
    private var isActive: Bool { !viewModel.isTimerPaused }

    /// The entry represented by the banner — tracking entry when active, paused entry when paused
    private var currentEntry: TimeEntryInfo? {
        if let entry = viewModel.trackingEntry { return entry }
        if let paused = viewModel.pausedState {
            for project in viewModel.projectStatuses {
                if let entry = project.timeEntries.first(where: { $0.id == paused.entryId }) {
                    return entry
                }
            }
        }
        return nil
    }

    /// Accent color: green when active, yellow when paused
    private var accentColor: Color { isActive ? YieldColors.greenAccent : YieldColors.yellowAccent }
    private var accentDim: Color { isActive ? YieldColors.greenBorderActive : YieldColors.yellowDim }
    private var gradientColor: Color {
        isActive ? YieldColors.greenAccent.opacity(0.15) : YieldColors.yellowFaint
    }

    private var clientName: String? {
        viewModel.trackingProject?.clientName ?? viewModel.pausedState?.clientName
    }

    /// Display-friendly project name including the `[code]` prefix
    /// when the project has a Forecast code. Reads from either the
    /// live tracking project or the paused snapshot — both expose a
    /// `displayName`/`projectDisplayName` accessor.
    private var projectName: String {
        viewModel.trackingProject?.displayName ?? viewModel.pausedState?.projectDisplayName ?? ""
    }

    private var contextLabel: String {
        ProjectStatus.qualifiedName(client: clientName, project: projectName)
    }

    private var taskName: String {
        viewModel.trackingEntry?.taskName ?? viewModel.pausedState?.taskName ?? ""
    }

    private var baseHours: Double {
        if let entry = viewModel.trackingEntry {
            return entry.hours
        }
        return viewModel.pausedState?.frozenHours ?? 0
    }

    /// Tooltip shown on the timer display: "Started at 11:18 AM · 2:35 elapsed".
    /// Sourced from Harvest's `timer_started_at` which is non-nil iff
    /// the entry is currently running, so paused/stopped timers return
    /// an empty string (and SwiftUI omits the tooltip).
    private var timerStartedTooltip: String {
        guard let started = viewModel.trackingEntry?.timerStartedAt else { return "" }
        let startedString = Self.timeOfDayFormatter.string(from: started)
        let elapsedHours = Date().timeIntervalSince(started) / 3600.0
        return "Started at \(startedString) · \(elapsedHours.formattedColon) elapsed"
    }

    private static let timeOfDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    /// Compact "9:00am" formatter, matching the calendar surfaces.
    private static let eventTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    // MARK: - Detail line (notes + calendar source)

    /// The banner entry's notes, flattened to one line (Harvest's
    /// timer merges join notes with newlines).
    private var entryNotes: String? {
        guard let notes = currentEntry?.notes, !notes.isEmpty else { return nil }
        return notes.replacingOccurrences(of: "\n", with: " · ")
    }

    /// Hover detail: the full (untruncated) notes, plus the event's
    /// scheduled time range when calendar-sourced.
    private func detailLineTooltip(source: TimeComparisonViewModel.CalendarSourcedTimer?) -> String {
        var lines: [String] = []
        if let notes = currentEntry?.notes, !notes.isEmpty {
            lines.append(notes)
        }
        if let source {
            let start = Self.eventTimeFormatter.string(from: source.eventStart)
            let end = Self.eventTimeFormatter.string(from: source.eventEnd)
            lines.append("Calendar event · \(start) – \(end)")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        ZStack(alignment: .top) {
            if kit {
                // System: a flat wash, like the calendar bars above it.
                Rectangle().fill(hasTimer ? accentColor.opacity(0.07) : Color.clear)
            } else if hasTimer {
                LinearGradient(
                    colors: [gradientColor, Color.clear],
                    startPoint: .leading,
                    endPoint: UnitPoint(x: 0.7, y: 0.5)
                )
            }

            timerContent
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
                .onTapGesture(count: 2) {
                    guard !viewModel.isHarvestDown, let entry = currentEntry else { return }
                    onEditEntry?(entry)
                }
        }
        // The animation driving this height change is applied at the
        // panel body level (MenuBarContentView) so the parent VStack
        // and the outer frame reflow inside the same context — a local
        // animation here would let the parent layout snap discretely
        // around a smooth banner.
        .frame(height: contentHeight, alignment: .top)
        .clipped()
        // No rule on top: the header or a meeting bar above has already
        // drawn it, and a second one made the line two points thick.
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(YieldColors.border)
                .frame(height: 1)
        }
        // Right-click menu: secondary path to the same actions the
        // hover reveal offers — a backup with text labels alongside
        // the icons, for anyone who reaches for it by muscle memory.
        // Kept in lockstep with `overflowActionsBar`.
        .contextMenu {
            Button {
                if let entry = currentEntry { onEditEntry?(entry) }
            } label: {
                Label("Edit Timer", systemImage: "pencil")
            }
            .disabled(viewModel.isHarvestDown || currentEntry == nil)
            Button {
                viewModel.startTimerMove()
            } label: {
                Label("Move Time…", systemImage: "arrow.turn.up.right")
            }
            .disabled(viewModel.isHarvestDown || currentEntry == nil)
            Button(role: .destructive) {
                if let entry = currentEntry { onDeleteEntry?(entry) }
            } label: {
                Label("Delete Timer", systemImage: "trash")
            }
            .disabled(viewModel.isHarvestDown || currentEntry == nil)
        }
        .onChange(of: hasTimer) { _, _ in
            // The banner can collapse out from under the cursor (timer
            // stopped from the reveal itself) — clear the hover states
            // so the next timer doesn't appear with the zone pre-opened.
            if !hasTimer {
                isHovered = false
                isActionZoneHovered = false
            }
        }
    }

    @ViewBuilder
    private var timerContent: some View {
        Group {
            if hasTimer {
                heroContent(totalSeconds: totalSeconds)
            } else {
                idleContent
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(YieldMotion.layout(.easeInOut(duration: 0.1))) {
                isHovered = hovering
            }
        }
    }

    // MARK: - Hero layout

    /// The banner does three things and no more: says what's being
    /// timed, shows how long, and offers pause and stop.
    ///
    ///     [04] BOATUS.com Website Redesign              1:10   ⏸ ⏹
    ///     FED · Homepage hero + nav
    ///
    /// Project as the title (code in secondary ink, as in the list),
    /// task and notes as one subtitle line, the elapsed figure, the
    /// controls. Earlier passes also put the client, the time left on
    /// the booking and a budget bar in here, and it stopped being
    /// readable at a glance. Those all still exist one row away: the
    /// running project's row in the list sits under its client header
    /// and carries the bar and the time left, and the menu bar shows
    /// the budget too. The client is also in the title's tooltip.
    ///
    /// The "started at" tooltip is on the elapsed figure. The reveal
    /// zone, context menu and colon blink are the shared ones.
    private func heroContent(totalSeconds: Int) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                heroTitle
                    .font(YieldFonts.titleMedium)
                    .lineLimit(1)
                    .help(contextLabel)

                heroSubtitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // One stop for what's being timed, carrying the reveal
            // zone's actions: the zone opens on hover, which VoiceOver
            // never does, so it's hidden and its actions live here.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(heroAccessibilityLabel)
            .accessibilityAction(named: "Edit Timer") {
                if !viewModel.isHarvestDown, let entry = currentEntry { onEditEntry?(entry) }
            }
            .accessibilityAction(named: "Move Time") {
                if !viewModel.isHarvestDown, currentEntry != nil { viewModel.startTimerMove() }
            }
            .accessibilityAction(named: "Delete Timer") {
                if !viewModel.isHarvestDown, let entry = currentEntry { onDeleteEntry?(entry) }
            }

            timerDisplay(totalSeconds: totalSeconds, font: YieldFonts.heroFigure)
                .fixedSize()
                .help(timerStartedTooltip)
                .padding(.leading, 12)

            actionRevealZone
                .accessibilityHidden(true)

            HStack(spacing: 8) {
                Button {
                    Task {
                        if isActive {
                            await viewModel.pauseTimer()
                        } else {
                            await viewModel.resumeTimer()
                        }
                    }
                } label: {
                    Image(systemName: Self.glyph(isActive ? "pause" : "play"))
                        .font(Self.controlGlyphFont)
                }
                .buttonStyle(TimerControlButtonStyle(
                    borderColor: accentDim,
                    foregroundColor: accentColor, size: Self.controlSize
                ))
                .disabledWhenHarvestDown(viewModel.isHarvestDown)
                .accessibilityLabel(isActive ? "Pause timer" : "Resume timer")

                Button {
                    Task { await viewModel.stopBannerTimer() }
                } label: {
                    Image(systemName: Self.glyph("stop"))
                        .font(Self.controlGlyphFont)
                }
                .buttonStyle(TimerControlButtonStyle(
                    borderColor: YieldColors.buttonBorder,
                    foregroundColor: YieldColors.textSecondary,
                    destructiveOnHover: true, size: Self.controlSize
                ))
                .disabledWhenHarvestDown(viewModel.isHarvestDown)
                .accessibilityLabel("Stop timer")
            }
            .padding(.leading, 12)
        }
        // Lines the text up with the project names in the list below,
        // which sit behind a 3pt edge line.
        .padding(.leading, 16 + 3)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
    }

    /// The idle bar: the running bar's anatomy with nothing on
    /// the clock. Same fonts, same paddings and the same button size as
    /// `heroContent`, so the two are one height. The line under the
    /// title says what today holds so far — the one fact worth showing
    /// when nothing is running — and the play button opens the
    /// new-timer form, the same place the header's "+ Timer" goes.
    private var idleContent: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("No timer running")
                    .font(YieldFonts.titleMedium)
                    .foregroundStyle(YieldColors.textSecondary)
                    .lineLimit(1)

                Text(viewModel.totalTodayLogged > 0
                     ? "\(viewModel.totalTodayLogged.formattedColon) logged today"
                     : "Nothing logged today")
                    .font(YieldFonts.rowSubtitle)
                    .foregroundStyle(YieldColors.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(viewModel.totalTodayLogged > 0
                ? "No timer running. \(viewModel.totalTodayLogged.spokenDuration) logged today"
                : "No timer running. Nothing logged today")

            Text("0:00")
                .font(YieldFonts.heroFigure)
                .monospacedDigit()
                .foregroundStyle(YieldStatusColors.unbooked)
                .fixedSize()
                .padding(.leading, 12)
                .accessibilityHidden(true)

            Button {
                onStartTimer?()
            } label: {
                Image(systemName: Self.glyph("play"))
                    .font(Self.controlGlyphFont)
            }
            .buttonStyle(TimerControlButtonStyle(
                foregroundColor: YieldColors.controlAccent, size: Self.controlSize
            ))
            .help("Start a timer")
            .accessibilityLabel("Start a timer")
            .disabledWhenHarvestDown(viewModel.isHarvestDown)
            .padding(.leading, 12)
        }
        .padding(.leading, 16 + 3)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
        // The running bar fills the height the slot offers (its hover
        // zone is full-height), so it settles at the slot's 74pt. Fill
        // it here too, or the idle bar would shrink to its text and the
        // list would shift each time a timer started or stopped.
        .frame(maxHeight: .infinity)
    }

    /// System's control glyphs are outlines, a little larger than the
    /// filled ones the button style defaults to — an outline needs the
    /// room to read as a shape inside its tinted disc. Editorial keeps
    /// its small filled glyphs in bordered squares.
    private static var controlGlyphFont: Font {
        ThemeStore.shared.theme.usesKitStyle
            ? YieldFonts.system(size: 13, weight: .semibold)
            : YieldFonts.system(size: 10)
    }

    private static var controlSize: CGFloat {
        ThemeStore.shared.theme.usesKitStyle ? 28 : YieldDimensions.timerButtonSize
    }

    private static func glyph(_ name: String) -> String {
        ThemeStore.shared.theme.usesKitStyle ? name : name + ".fill"
    }

    /// "Timer running: Website Redesign, project 04. FED, Homepage hero."
    private var heroAccessibilityLabel: String {
        let code = viewModel.trackingProject?.projectCode ?? viewModel.pausedState?.projectCode
        let bare = viewModel.trackingProject?.projectName ?? viewModel.pausedState?.projectName ?? ""
        var title = "\(isActive ? "Timer running" : "Timer paused"): \(bare)"
        if let code, !code.isEmpty { title += ", project \(code)" }
        var detail = taskName
        if let notes = entryNotes ?? viewModel.calendarSourceForCurrentTimer?.eventTitle {
            detail += ", \(notes)"
        }
        if let source = viewModel.calendarSourceForCurrentTimer {
            let end = Self.eventTimeFormatter.string(from: source.eventEnd)
            detail += Date() >= source.eventEnd ? ". Meeting ended \(end)" : ". Meeting until \(end)"
        }
        return "\(title). \(detail)"
    }

    /// Project name with its Forecast code in secondary ink — the same
    /// treatment the list rows give it.
    private var heroTitle: Text {
        let code = viewModel.trackingProject?.projectCode ?? viewModel.pausedState?.projectCode
        let bare = viewModel.trackingProject?.projectName ?? viewModel.pausedState?.projectName ?? ""
        let name = Text(bare).foregroundStyle(YieldColors.textPrimary)
        guard let code, !code.isEmpty else { return name }
        return Text("[\(code)] ").foregroundStyle(YieldColors.textSecondary) + name
    }

    /// "Task · notes" in one secondary line.
    ///
    /// A timer tied to a calendar event says so: a calendar glyph in the
    /// meeting colour — the one the meeting bars and the menu bar use —
    /// and when the event ends, held at the end of the line so a long
    /// task or title truncates before it does. Past the end, the glyph
    /// gains its exclamation badge and the line reads "ended 3:30pm":
    /// the same wording the post-meeting bar opens with.
    private var heroSubtitle: some View {
        let source = viewModel.calendarSourceForCurrentTimer
        // The notes stand alone here — the schedule is carried
        // separately, at the end of the line.
        let notes = entryNotes ?? source?.eventTitle
        let ended = source.map { Date() >= $0.eventEnd } ?? false
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if source != nil {
                Image(systemName: ended ? "calendar.badge.exclamationmark" : "calendar")
                    .font(YieldFonts.system(size: 10, weight: .semibold))
                    .foregroundStyle(YieldStatusColors.meeting)
            }
            Text(notes.map { "\(taskName) · \($0)" } ?? taskName)
                .font(YieldFonts.rowSubtitle)
                .foregroundStyle(YieldColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            if let source {
                let end = Self.eventTimeFormatter.string(from: source.eventEnd)
                Text(ended ? "· ended \(end)" : "· until \(end)")
                    .font(YieldFonts.rowSubtitle)
                    .foregroundStyle(YieldColors.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .help(detailLineTooltip(source: source))
    }

    // MARK: - Overflow Action Reveal

    /// Same two-stage reveal as the project rows: banner hover → 22pt
    /// ellipsis peek; zone hover → the ellipsis cross-fades to the
    /// Edit / Move / Delete icon bar sliding in from the trailing edge.
    /// The formerly-right-click-only actions become one-click and
    /// discoverable.
    private var actionRevealZone: some View {
        ZStack(alignment: .trailing) {
            Image(systemName: "ellipsis")
                .font(YieldFonts.system(size: 11, weight: .semibold))
                .foregroundStyle(YieldColors.textSecondary)
                .frame(width: YieldDimensions.sized(22), height: YieldDimensions.sized(22))
                .opacity(showPeekIcon ? 1 : 0)

            overflowActionsBar
                .fixedSize()
                .opacity(isActionZoneHovered ? 1 : 0)
        }
        .frame(width: actionZoneWidth, alignment: .trailing)
        .clipped()
        // Gap between the timer text and the zone, only while the zone
        // has width — collapsed, the timer sits at its usual 12pt from
        // the pause button with no phantom inset.
        .padding(.leading, actionZoneWidth > 0 ? 8 : 0)
        // Full-height hit area so the cursor doesn't drop out of the
        // zone when it strays above or below the icons.
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(YieldMotion.layout(.easeInOut(duration: 0.1))) {
                isActionZoneHovered = hovering
            }
        }
    }

    /// Reveal-zone width staging, mirroring the project rows:
    ///   - Zone hovered  → full bar (3 × 22pt icons + 2 × 4pt gaps + 4pt lead)
    ///   - Banner hovered → 22pt peek slot
    ///   - Neither        → 0
    private var actionZoneWidth: CGFloat {
        guard hasTimer else { return 0 }
        // The slot follows the text size, as the buttons in it do.
        let slot = YieldDimensions.sized(22)
        if isActionZoneHovered { return 3 * slot + 2 * 4 + 4 }
        if isHovered { return slot }
        return 0
    }

    private var showPeekIcon: Bool {
        hasTimer && isHovered && !isActionZoneHovered
    }

    /// Edit / Move / Delete, in the old context menu's order. Styled
    /// identically to the project rows' quick-action buttons so the two
    /// reveal systems read as one.
    private var overflowActionsBar: some View {
        HStack(spacing: 4) {
            overflowActionButton(systemImage: "pencil", help: "Edit Timer") {
                if let entry = currentEntry { onEditEntry?(entry) }
            }
            // Relocate part of this timer's time to another task — the
            // "left it running through a meeting" fix. Presentation is
            // driven by `pendingTimerMove` on the view model (like the
            // idle-move flow), so no callback plumbing is needed here.
            overflowActionButton(systemImage: "arrow.turn.up.right", help: "Move Time…") {
                viewModel.startTimerMove()
            }
            overflowActionButton(systemImage: "trash", help: "Delete Timer") {
                if let entry = currentEntry { onDeleteEntry?(entry) }
            }
        }
        .padding(.leading, 4)
    }

    private func overflowActionButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        let disabled = viewModel.isHarvestDown || currentEntry == nil
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(YieldFonts.system(size: 14, weight: .semibold))
                .foregroundStyle(YieldColors.textSecondary)
                .frame(width: YieldDimensions.sized(22), height: YieldDimensions.sized(22))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }


    /// Timer text with a flashing colon while the timer is active — matches
    /// the macOS menu-bar clock's "Flash the time separators" behavior:
    /// 1s visible, 1s hidden, hard on/off (no fade).
    @ViewBuilder
    private func timerDisplay(totalSeconds: Int, font: Font = YieldFonts.monoMedium) -> some View {
        // Round seconds to the nearest minute so the banner agrees with
        // the project drawer / row totals (which all round Harvest's
        // 0.01h-precision values to the nearest minute via formatHM).
        // Pure `% 60 / 60` truncation here was showing one minute below
        // the drawer for the same underlying entry.
        let totalMinutes = Int((Double(totalSeconds) / 60.0).rounded())
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        HStack(spacing: 0) {
            // Hours written the way the rest of the panel does ("1:10");
            // a leading zero made it read as minutes:seconds.
            Text(String(format: "%d", h))
            Text(":")
                .opacity(isActive && !colonOn ? 0.0 : 1.0)
            Text(String(format: "%02d", m))
        }
        .font(font)
        .foregroundStyle(accentColor)
        .monospacedDigit()
        // Read as a length of time: "1:10" on its own is spoken as a
        // time of day, and the blinking colon as a separate element.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\((Double(totalMinutes) / 60).spokenDuration) \(isActive ? "elapsed" : "logged, paused")")
        // Only spin a per-second blink loop when we actually need one
        // (timer set + running). The banner is rendered even when no
        // timer is set so its height can be measured for the
        // strip-to-banner animation — that previously meant a
        // Timer.publish subscription firing 60×/min for no visible
        // change. `.task(id:)` cancels and respawns when the gating
        // expression flips, so the loop is alive exactly when needed.
        .task(id: hasTimer && isActive) {
            guard hasTimer && isActive else {
                // Make the colon steady-on when the blink loop isn't
                // running (paused, or no timer at all).
                if !colonOn { colonOn = true }
                return
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { break }
                // The closed panel stays alive: don't blink unseen.
                guard PanelUpdateGate.isAnyWindowVisible() else { continue }
                colonOn.toggle()
            }
        }
    }

    /// The figure, from the view model's running clock — the same one
    /// the rows, the menu bar and the desktop widget read — so they all
    /// turn over together. `elapsedOffset` is observed: it ticks on the
    /// clock's minute. A paused timer shows its frozen hours.
    ///
    /// Rounded (rather than truncated) so binary floating-point error
    /// doesn't cost a minute at boundaries: `3.525 * 3600` evaluates to
    /// 12689.999…, which `Int(...)` would chop to 3:31:29.
    private var totalSeconds: Int {
        let hours = baseHours + (isActive && viewModel.trackingEntry != nil ? viewModel.elapsedOffset : 0)
        return max(0, Int((hours * 3600).rounded()))
    }
}
