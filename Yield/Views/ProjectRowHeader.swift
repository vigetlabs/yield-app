import SwiftUI

/// What `ProjectRowHeader` needs to draw the two header columns.
struct ProjectRowHeaderContext {
    let project: ProjectStatus
    let effectiveLoggedHours: Double
    let dayFilteredHours: Double?
    let hasEntries: Bool
    let isExpanded: Bool
}

// MARK: - Header

/// The header of a `ProjectRowView` (and the title of a
/// `LookAheadRowView`). The client name lives in a `ClientSectionHeader`
/// above the group, so the row is two lines each side: name + subtitle on the left, figure
/// + bar on the right — "4:25 / 18:00" in both themes. The theme's
/// type and colours do the rest: Editorial's serif name and mono
/// figures, System's Manrope.
enum ProjectRowHeader {

    /// An open project is one block: its header and its entries share
    /// a grey band that runs the full width of the panel. Nothing is
    /// inset, so there is no box inside the list — the block's own
    /// edges say where the project's entries start and stop.
    ///
    /// Open: the band's grey, hovered or not, so the header and the
    /// drawer never show a seam. Closed and hovered: a wash of the
    /// control colour — deliberately not that grey, so a hovered row
    /// next to an open project doesn't read as part of it.
    static func background(isHovered: Bool, isExpanded: Bool) -> Color {
        if isExpanded { return YieldColors.surfaceDefault }
        return isHovered ? YieldColors.rowHover : Color.clear
    }

    /// Color of the 3pt line on the row's leading edge. `.clear` keeps
    /// the slot (and the row's alignment) without drawing anything.
    ///
    /// The edge line means exactly one thing here: this is the project
    /// the clock is running on. "Booked" is already said by the
    /// "/ 10:00" beside the figure, and the unlinked states by their
    /// icon and subtitle, so those no longer get a line — a grey stripe
    /// on nearly every row was decoration. Marking the running row on
    /// the edge, rather than with a dot before its name, also keeps
    /// every project name on the same left margin.
    static func statusLineColor(_ project: ProjectStatus) -> Color {
        project.isTracking ? YieldStatusColors.under : .clear
    }

    /// Name side.
    static func leftColumn(_ ctx: ProjectRowHeaderContext) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                title(ctx.project)
                    .font(YieldFonts.titleMedium)
                    .lineLimit(1)

                HarvestLinkIcon(
                    state: ctx.project.harvestLinkState,
                    projectName: ctx.project.displayName
                )

                if ctx.hasEntries {
                    Image(systemName: "chevron.down")
                        .font(YieldFonts.system(size: 9, weight: .semibold))
                        .foregroundStyle(YieldColors.textPrimary)
                        .rotationEffect(.degrees(ctx.isExpanded ? 180 : 0))
                        .animation(YieldMotion.layout(.easeInOut(duration: 0.15)), value: ctx.isExpanded)
                }
            }

            if ctx.project.isForecasted {
                let subtitle = subtitle(ctx)
                HStack(spacing: 4) {
                    // Under Differentiate without color, over budget
                    // gets a shape as well as its red; "left" is the
                    // normal state and stays plain.
                    if subtitle.isOver && DifferentiateWithoutColorStore.shared.isOn {
                        StatusMarkView(mark: .over, colour: subtitle.color, size: 9)
                            .accessibilityHidden(true)
                    }
                    Text(subtitle.text)
                        .font(YieldFonts.rowSubtitle)
                        .foregroundStyle(subtitle.color)
                        .lineLimit(1)
                }
            } else {
                unbookedTag
            }
        }
    }

    /// The project name, with its Forecast code — "[12]" — in secondary
    /// ink. Same text as `displayName`; the code is a reference number,
    /// and at full weight it competed with the name it's attached to.
    static func title(_ project: ProjectStatus) -> Text {
        let name = Text(project.projectName).foregroundStyle(YieldColors.textPrimary)
        guard let code = project.projectCode, !code.isEmpty else { return name }
        return Text("[\(code)] ").foregroundStyle(YieldColors.textSecondary) + name
    }

    /// What tells booked from unbooked in the "All" list. Booked is the
    /// norm, so the mark goes on the exception: time tracked against a
    /// project with no booking this week. It sits on the subtitle line,
    /// at the left margin, so the tags line up and can be picked out by
    /// running an eye down the edge — the job the old stripe did,
    /// without a line on every booked row. A filled shape rather than
    /// more grey text, so it reads as a mark, not a sentence.
    private static var unbookedTag: some View {
        YieldBadge(text: "Unbooked", neutral: true)
            .help("Not booked in Forecast this week")
    }

    /// Time / progress side; the row wraps it in the hover-action zone.
    static func timeColumn(_ ctx: ProjectRowHeaderContext) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            figure(ctx)

            if ctx.project.isForecasted {
                if ctx.project.harvestLinkState == .prospective {
                    // Nothing can be logged against it, so an empty
                    // fill would be a lie. A dashed outline reads as
                    // "placeholder". Neutral, not pink: the icon and
                    // the subtitle already say what's wrong, and this
                    // only has to hold the column's rhythm.
                    Capsule()
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(YieldColors.buttonBorder)
                        .frame(width: YieldDimensions.progressBarWidth, height: YieldDimensions.progressBarHeight)
                } else {
                    ProgressBarView(
                        logged: ctx.effectiveLoggedHours,
                        booked: ctx.project.bookedHours,
                        dayLogged: ctx.dayFilteredHours
                    )
                }
            }
        }
    }

    /// The line under the name. Says what the row *is* when there's
    /// nothing to count down — the states that used to be a bare
    /// colored stripe.
    private static func subtitle(_ ctx: ProjectRowHeaderContext) -> (text: String, color: Color, isOver: Bool) {
        // Unbooked rows show `unbookedTag` instead and never reach here.
        guard ctx.project.isForecasted else {
            return ("Unbooked", YieldColors.textSecondary, false)
        }
        switch ctx.project.harvestLinkState {
        case .prospective:
            return ("Not linked to a Harvest project", YieldStatusColors.prospective, false)
        case .unassigned:
            return ("Not a member of the Harvest project", YieldStatusColors.warning, false)
        case .linked:
            // Over budget is a signal and keeps its color. On track is
            // the normal case on every booked row: System reads it in
            // secondary ink; Editorial keeps its green.
            let remaining = ctx.project.bookedHours - ctx.effectiveLoggedHours
            let onTrack = ThemeStore.shared.theme.usesKitStyle ? YieldColors.textSecondary : YieldColors.greenAccent
            // Same rounding as the text, so the mark never sits beside
            // "0:00 left".
            let isOver = TimeComparisonViewModel.formatLeft(remaining).hasSuffix("over")
            return (TimeComparisonViewModel.formatLeft(remaining),
                    remaining < 0 ? YieldStatusColors.over : onTrack, isOver)
        }
    }

    // MARK: - VoiceOver

    /// The whole header as one sentence, for VoiceOver: name, whether
    /// the clock is on it, what's logged against what's booked, and
    /// what's left — what the eye takes from the two columns at once.
    /// "Development Extension, project 03. Timer running. 4 hours 25
    /// minutes logged of 18 hours booked, 13 hours 35 minutes left."
    static func accessibilityLabel(_ ctx: ProjectRowHeaderContext) -> String {
        let project = ctx.project
        var name = project.projectName
        if let code = project.projectCode, !code.isEmpty { name += ", project \(code)" }
        var parts = [name]
        if project.isTracking { parts.append("Timer running") }

        let logged = ctx.effectiveLoggedHours
        if let day = ctx.dayFilteredHours {
            parts.append("\(day.spokenDuration) on the selected day, \(logged.spokenDuration) this week")
        } else if !project.isForecasted {
            parts.append("Unbooked, \(logged.spokenDuration) logged")
        } else {
            switch project.harvestLinkState {
            case .prospective:
                parts.append("\(project.bookedHours.spokenDuration) booked. Not linked to a Harvest project")
            case .unassigned:
                parts.append("\(logged.spokenDuration) logged of \(project.bookedHours.spokenDuration) booked. "
                             + "Not a member of the Harvest project")
            case .linked:
                parts.append("\(logged.spokenDuration) logged of \(project.bookedHours.spokenDuration) booked, "
                             + (project.bookedHours - logged).spokenLeft)
            }
        }
        return parts.joined(separator: ". ")
    }

    /// Headline figure: logged hours large, booked as the denominator.
    /// Under a day filter the figure is the day and the denominator the
    /// week so far.
    private static func figure(_ ctx: ProjectRowHeaderContext) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let dayHours = ctx.dayFilteredHours {
                Text(RowFormat.colon(dayHours))
                    .font(YieldFonts.figureLarge)
                    .foregroundStyle(YieldColors.textPrimary)
                Text("/ " + RowFormat.colon(ctx.effectiveLoggedHours))
                    .font(YieldFonts.figureDenominator)
                    .foregroundStyle(YieldColors.textSecondary)
            } else if ctx.project.isForecasted && ctx.project.harvestLinkState == .prospective {
                Text("—")
                    .font(YieldFonts.figureLarge)
                    .foregroundStyle(YieldColors.textSecondary)
                Text("/ " + RowFormat.colon(ctx.project.bookedHours))
                    .font(YieldFonts.figureDenominator)
                    .foregroundStyle(YieldColors.textSecondary)
            } else if ctx.project.isForecasted {
                Text(RowFormat.colon(ctx.effectiveLoggedHours))
                    .font(YieldFonts.figureLarge)
                    .foregroundStyle(YieldColors.textPrimary)
                Text("/ " + RowFormat.colon(ctx.project.bookedHours))
                    .font(YieldFonts.figureDenominator)
                    .foregroundStyle(YieldColors.textSecondary)
            } else {
                Text(RowFormat.colon(ctx.effectiveLoggedHours))
                    .font(YieldFonts.figureLarge)
                    .foregroundStyle(YieldColors.textPrimary)
            }
        }
        .fixedSize()
    }
}

// MARK: - Shared formatting

enum RowFormat {
    /// "6:30" — every duration in the panel, in both themes, matching
    /// the menu bar, the day strip and Harvest itself. Unsigned: the
    /// words around it ("left", "over") carry the sign.
    static func colon(_ hours: Double) -> String {
        Swift.abs(hours).formattedColon
    }
}
