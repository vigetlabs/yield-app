import SwiftUI

/// Compact, read-only row for rendering a project in a future (look-ahead)
/// week. Shows only client / project name / booked hours — no progress bar,
/// no expandable drawer, no timer controls, no context menu. Matches the
/// layout proportions of `ProjectRowView` so the list reads as a continuous
/// extension of the main UI.
struct LookAheadRowView: View {
    let project: ProjectStatus
    /// Whether the bottom rule is inset to the text margins (every row
    /// of a client's group but the last).
    var insetRule: Bool = false

    /// The current week's row with the logging taken out. The
    /// client is the band above the group, so the row is the project
    /// name (its code in secondary ink) over a line saying what the
    /// booking is, with the booked hours as the figure. No edge line:
    /// it marks the running project, and nothing runs
    /// in a week that hasn't started.
    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            Color.clear.frame(width: 3)

            HStack {
                if let notes = project.forecastNotes {
                    ForecastNotesIcon(notes: notes)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        ProjectRowHeader.title(project)
                            .font(YieldFonts.titleMedium)
                            .lineLimit(1)

                        HarvestLinkIcon(
                            state: project.harvestLinkState,
                            projectName: project.displayName
                        )
                    }

                    Text(bookingNote.text)
                        .font(YieldFonts.rowSubtitle)
                        .foregroundStyle(bookingNote.color)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(RowFormat.colon(project.bookedHours))
                    .font(YieldFonts.figureLarge)
                    .foregroundStyle(YieldColors.textPrimary)
                    .fixedSize()
            }
            .padding(.leading, 16)
            .padding(.trailing, 16)
        }
        .frame(height: YieldDimensions.projectRowHeight)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(YieldColors.border)
                .frame(height: 1)
                .padding(.leading, insetRule ? 19 : 0)
                .padding(.trailing, insetRule ? 16 : 0)
        }
    }

    /// The line under the name: what's wrong with the booking if
    /// Harvest can't take time for it, otherwise simply that it is one.
    private var bookingNote: (text: String, color: Color) {
        switch project.harvestLinkState {
        case .prospective: return ("Not linked to a Harvest project", YieldStatusColors.prospective)
        case .unassigned:  return ("Not a member of the Harvest project", YieldStatusColors.warning)
        case .linked:      return ("Booked", YieldColors.textSecondary)
        }
    }
}
