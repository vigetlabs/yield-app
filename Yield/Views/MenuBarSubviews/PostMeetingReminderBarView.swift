import SwiftUI

/// Post-meeting overage nudge: a slim bar above the timer banner that
/// appears when a timer started from a calendar event is still running
/// well past the event's end (by the idle-detection threshold). Offers
/// to move the overage — the minutes since the meeting ended — onto
/// whatever the user actually switched to.
///
/// The bookend to `MeetingPromptBarView`: that one catches a meeting
/// starting on the wrong timer; this one catches a meeting's timer
/// outliving the meeting.
struct PostMeetingReminderBarView: View {
    let viewModel: TimeComparisonViewModel
    let reminder: TimeComparisonViewModel.CalendarSourcedTimer
    /// Move routed through the parent: the timer-move form lives in
    /// MenuBarContentView's presentation state.
    let onMoveTime: () -> Void

    /// Compact "3:30pm" formatter, matching the prompt bar's style.
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    var body: some View {
        // Minute-driven timeline so the overage amount ticks while the
        // panel sits open.
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let now = timeline.date
            let kit = ThemeStore.shared.theme.usesKitStyle
            HStack(spacing: 10) {
                // The text sits on the margin the timer bar and the list
                // use, with the glyph leading the status line.
                VStack(alignment: .leading, spacing: 3) {
                    // The timer bar's sizes, as on the prompt bar.
                    Text(reminder.eventTitle)
                        .font(YieldFonts.titleMedium)
                        .foregroundStyle(YieldColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "calendar.badge.exclamationmark")
                            .font(YieldFonts.system(size: 10, weight: .semibold))
                            .foregroundStyle(YieldStatusColors.meeting)
                        Text(statusLine(now: now))
                            .font(YieldFonts.rowSubtitle)
                            .foregroundStyle(YieldColors.textSecondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Meeting: \(reminder.eventTitle). \(spokenStatus(now: now))")

                Spacer(minLength: 8)

                Button {
                    onMoveTime()
                } label: {
                    Text(moveLabel(now: now))
                }
                .meetingBarButtonStyle()
                .disabledWhenHarvestDown(viewModel.isHarvestDown)
                .accessibilityLabel("Move \(overage(now: now).spokenDuration)")

                // Per-event dismiss — the timer keeps running; the
                // reminder just stops asking.
                Button {
                    withAnimation(YieldMotion.layout(.easeInOut(duration: 0.2))) {
                        viewModel.dismissPostMeetingReminder()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(YieldFonts.system(size: 10, weight: .semibold))
                        .foregroundStyle(YieldColors.textSecondary)
                        .frame(width: YieldDimensions.sized(22), height: YieldDimensions.sized(22))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss meeting reminder")
            }
            .padding(.leading, 16 + 3)
            .padding(.trailing, 16)
            .padding(.vertical, 12)
            // A wash of the meeting colour, edge to edge, as the timer
            // bar is washed green.
            .background(kit ? YieldStatusColors.meeting.opacity(0.08) : YieldColors.yellowFaint)
        }
        // One rule, underneath. Whatever is above — the header, or the
        // other meeting bar — has already drawn the one between them.
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(YieldColors.border)
                .frame(height: 1)
        }
    }

    /// "Ended 3:30pm · timer running 12m over".
    private func statusLine(now: Date) -> String {
        let ended = Self.timeFormatter.string(from: reminder.eventEnd)
        let minutes = max(1, Int((now.timeIntervalSince(reminder.eventEnd) / 60).rounded()))
        return "Ended \(ended) · timer running \(minutes)m over"
    }

    /// "Ended 3:30pm. Timer running 12 minutes over" — "12m" alone is
    /// read as metres.
    private func spokenStatus(now: Date) -> String {
        let ended = Self.timeFormatter.string(from: reminder.eventEnd)
        let minutes = max(1, Int((now.timeIntervalSince(reminder.eventEnd) / 60).rounded()))
        return "Ended \(ended). Timer running \((Double(minutes) / 60).spokenDuration) over"
    }

    private func overage(now: Date) -> Double {
        max(0, now.timeIntervalSince(reminder.eventEnd) / 3600)
    }

    /// "Move 0:12" — the overage ready to relocate.
    private func moveLabel(now: Date) -> String {
        "Move \(overage(now: now).formattedColon)"
    }
}
