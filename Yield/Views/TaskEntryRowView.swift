import SwiftUI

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

    /// Width of the "Now" / "Today" / "Mon" column, so the times line
    /// up above one another.
    private static let dayColumnWidth: CGFloat = 42
    /// The play/stop button — and the slot every entry reserves at its
    /// width, so all the rows' columns line up.
    private static let controlSize: CGFloat = 20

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
                // Task, then notes, as one truncating line: the notes
                // are what gives way when space is short.
                (Text(entry.taskName)
                    .font(YieldFonts.titleSmall)
                    .foregroundStyle(YieldColors.textPrimary)
                 + Text(hasNotes ? "  ·  \(entry.notes ?? "")" : "")
                    .font(YieldFonts.rowSubtitle)
                    .foregroundStyle(YieldColors.textSecondary))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                HStack(spacing: 8) {
                    if entry.isRunning {
                        Image(systemName: "clock")
                            .font(YieldFonts.system(size: 9))
                            .foregroundStyle(YieldColors.greenAccent)
                    }

                    if entry.isLocked {
                        Image(systemName: "lock.fill")
                            .font(YieldFonts.system(size: 8))
                            .foregroundStyle(YieldColors.textSecondary)
                            .help("Submitted in Harvest, so it can’t be changed")
                    }

                    Text(RowFormat.colon(entry.hours))
                        .font(YieldFonts.monoXS)
                        .foregroundStyle(entry.isRunning ? YieldColors.greenAccent : YieldColors.textSecondary)

                    if entry.isRunning {
                        Group {
                            if ThemeStore.shared.theme.usesKitStyle {
                                YieldBadge(text: "Now", tint: YieldColors.greenAccent, ink: YieldColors.greenInk)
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
                            // Badge and day label share a column width
                            // so the times line up above one another.
                            .frame(minWidth: Self.dayColumnWidth, alignment: .trailing)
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
                            .frame(minWidth: Self.dayColumnWidth, alignment: .trailing)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard !isHarvestDown, !isReadOnly, !entry.isLocked else { return }
                onEditEntry?()
            }
            // One element for VoiceOver, with the context menu's items
            // as its actions (the hover controls aren't reachable).
            .accessibilityElement(children: .ignore)
            .modifier(RowAccessibility(label: accessibilityLabel(isToday: isToday, date: parsedDate),
                                       actions: accessibilityActions(isToday: isToday)))

            // Play/stop button (only for today's entries, hidden when
            // read-only or submitted)
            if isToday && !isReadOnly && !entry.isLocked {
                // Move Time reveal, ahead of the play/stop control — the
                // same zone-before-controls order the banner uses, so
                // revealing it never shifts the control the cursor is
                // heading for. Same peek/reveal staging as the past-day
                // rows' Continue-today zone.
                HoverRevealZone(
                    showsPeek: isHovered && !isActionZoneHovered,
                    isZoneHovered: isActionZoneHovered,
                    width: (isHovered || isActionZoneHovered) ? HoverReveal.slot : 0,
                    leadingGap: (isHovered || isActionZoneHovered) ? 8 : 0
                ) {
                    HoverRevealButton(symbol: "arrow.turn.up.right", help: "Move Time…", isDisabled: isHarvestDown) {
                        onMoveTime?()
                    }
                }
                .hoverRevealTracking($isActionZoneHovered)
                // Hover-only; VoiceOver gets Move Time as the entry's action.
                .accessibilityHidden(true)

                Button(action: { onToggleTimer?() }) {
                    // System: outlined glyphs, matching the banner's controls.
                    // (VoiceOver: labelled below — the glyph's own name is "Play".)
                    Image(systemName: ThemeStore.shared.theme.usesKitStyle
                        ? (entry.isRunning ? "stop" : "play")
                        : (entry.isRunning ? "stop.fill" : "play.fill"))
                        .font(ThemeStore.shared.theme.usesKitStyle
                            ? YieldFonts.system(size: 11, weight: .semibold)
                            : YieldFonts.system(size: 10))
                }
                .buttonStyle(TimerControlButtonStyle(
                    borderColor: entry.isRunning ? YieldColors.greenAccent : YieldColors.buttonBorder,
                    // System: a resting play button is the kit's shaded icon
                    // button — primary glyph on a primary tint.
                    // Stop is neutral there too, as it is on the timer bar;
                    // the green time and "Now" badge already say it's running.
                    foregroundColor: ThemeStore.shared.theme.usesKitStyle
                        ? (entry.isRunning ? YieldColors.textSecondary : YieldColors.controlAccent)
                        : (entry.isRunning ? YieldColors.greenAccent : YieldColors.textSecondary),
                    destructiveOnHover: entry.isRunning,
                    size: Self.controlSize
                ))
                .disabledWhenHarvestDown(isHarvestDown)
                .accessibilityLabel(entry.isRunning ? "Stop \(entry.taskName) timer" : "Start \(entry.taskName) timer")
                .padding(.leading, 8)
            } else if isToday && !isReadOnly {
                // Submitted today: nothing to restart or move. Keeps
                // the play button's slot so the columns line up.
                Color.clear
                    .frame(width: Self.controlSize, height: 0)
                    .padding(.leading, 8)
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
                // The slot is always reserved, at the play/stop button's
                // width, so past-day entries keep their times and day
                // labels in the same columns as today's.
                HoverRevealZone(
                    showsPeek: isHovered && !isActionZoneHovered,
                    isZoneHovered: isActionZoneHovered,
                    width: Self.controlSize,
                    leadingGap: 8
                ) {
                    HoverRevealButton(symbol: "bolt.fill", help: "Continue today", isDisabled: isHarvestDown) {
                        onCopyToToday?()
                    }
                }
                .hoverRevealTracking($isActionZoneHovered)
                // Hover-only; VoiceOver gets Continue today as the entry's action.
                .accessibilityHidden(true)
            }
        }
        // The entries' hover highlight: a rounded wash inside the band.
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered ? YieldColors.surfaceActive : Color.clear)
        )
        .onHover { hovering in
            withAnimation(YieldMotion.layout(.easeInOut(duration: 0.1))) { isHovered = hovering }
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
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f
    }()

    private static let spokenDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        return f
    }()

    /// "FED, Homepage hero + nav. 1 hour 10 minutes, running now."
    private func accessibilityLabel(isToday: Bool, date: Date?) -> String {
        var parts = [entry.taskName]
        if hasNotes, let notes = entry.notes { parts[0] += ", \(notes)" }
        let when = entry.isRunning ? "running now"
            : isToday ? "today"
            : date.map { Self.spokenDayFormatter.string(from: $0) } ?? entry.date
        parts.append("\(entry.hours.spokenDuration), \(when)")
        if entry.isLocked { parts.append("Submitted in Harvest") }
        return parts.joined(separator: ". ")
    }

    /// The context menu's items, same gating.
    private func accessibilityActions(isToday: Bool) -> [(String, () -> Void)] {
        guard !isReadOnly, !isHarvestDown else { return [] }
        var actions: [(String, () -> Void)] = []
        if !isToday { actions.append(("Continue today", { onCopyToToday?() })) }
        if !entry.isLocked {
            actions.append(("Edit Timer", { onEditEntry?() }))
            if isToday { actions.append(("Move Time", { onMoveTime?() })) }
            actions.append(("Delete Timer", { onDeleteEntry?() }))
        }
        return actions
    }

    /// Pre-parsed-date variant. Returns the raw `entry.date` string
    /// when the parse failed (matches the old fallback shape).
    private func formatDayLabel(for date: Date?) -> String {
        guard let date else { return entry.date }
        if Calendar.current.isDateInToday(date) { return "Today" }
        return Self.dayFormatter.string(from: date)
    }
}
