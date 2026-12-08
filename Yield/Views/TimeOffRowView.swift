import SwiftUI

/// Compact, read-only summary of Forecast time-off bookings for the current
/// week. Forecast lumps vacation/sick/holiday/PTO into a single "Time Off"
/// project with no type discriminator, so this row just shows the total
/// hours and the days affected — no progress bar, no timer controls.
struct TimeOffRowView: View {
    let block: TimeComparisonViewModel.TimeOffBlock

    /// A bar in the family of the timer and meeting bars it sits above —
    /// title on the list's margin, a glyph leading the line beneath it,
    /// the hours as a figure, "12:00", like every other duration in the
    /// panel.
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Time off")
                    .font(YieldFonts.titleMedium)
                    .foregroundStyle(YieldColors.textPrimary)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "moon.zzz")
                        .font(YieldFonts.system(size: 10, weight: .semibold))
                        .foregroundStyle(YieldColors.textSecondary)
                    Text(block.dayLabels.isEmpty ? "This week" : block.dayLabels.joined(separator: ", "))
                        .font(YieldFonts.rowSubtitle)
                        .foregroundStyle(YieldColors.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Text(RowFormat.colon(block.totalHours))
                .font(YieldFonts.figureLarge)
                .foregroundStyle(YieldColors.textSecondary)
        }
        .padding(.leading, 16 + 3)
        .padding(.trailing, 16)
        .frame(height: YieldDimensions.projectRowHeight)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(YieldColors.border)
                .frame(height: 1)
        }
    }
}
