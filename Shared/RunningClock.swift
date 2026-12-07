import Foundation

/// The one rule for when a running timer's figure turns over, shared
/// by the panel, the menu bar and the desktop widget so they all show
/// the same minute at the same moment.
///
/// A running entry's clock is the moment it would have started had it
/// run without a break: now, less its hours. Times are written to the
/// nearest minute (`formattedColon`), so the figure turns over on the
/// half minute of that clock — not on the wall clock's minute, and not
/// whenever a refresh happens to land.
enum RunningClock {
    /// How far a fresh reading may move the clock before it counts as
    /// a real change (an edit, a different entry). Harvest keeps hours
    /// to 0.01h — 36 seconds — so every refresh nudges the start a
    /// little; following each nudge would make the figure jump around.
    static let tolerance: TimeInterval = 60

    /// The clock for an entry with `hours` on it as of `date`.
    static func start(hours: Double, at date: Date) -> Date {
        date.addingTimeInterval(-hours * 3600)
    }

    /// The running hours at `date` for a clock started at `start`.
    static func hours(at date: Date, start: Date) -> Double {
        date.timeIntervalSince(start) / 3600
    }

    /// The first moment strictly after `date` when the figure for a
    /// clock started at `start` turns over to the next minute.
    static func nextTurnover(after date: Date, start: Date) -> Date {
        let elapsed = date.timeIntervalSince(start)
        let minute = ((elapsed - 30) / 60).rounded(.down) + 1
        return start.addingTimeInterval(minute * 60 + 30)
    }
}
