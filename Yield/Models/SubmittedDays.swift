import Foundation

/// Which days of a week Harvest has locked for submission or approval.
///
/// Harvest used to submit a timesheet a whole week at a time, so one
/// submitted entry meant the whole week was locked. It now lets you
/// submit a custom range — just the Monday that closes out a month,
/// say — so the lock has to be worked out day by day.
///
/// The API reports approval status per time entry, not per day, so a
/// day with entries is locked when all of them are submitted or
/// approved. A day with no entries says nothing on its own and takes
/// the lock from its neighbours:
/// - between two submitted days, it was inside the submitted range;
/// - before the first submitted day, at the start of the week, it is
///   too (a range starts on the day you choose, entries or not);
/// - after the last submitted day, only the weekend takes the lock.
///   A whole-week submission covers Saturday and Sunday, but an empty
///   Tuesday after a submitted Monday is just a day not logged yet.
enum SubmittedDays {
    /// - Parameters:
    ///   - weekDays: the week's dates as `yyyy-MM-dd`, Monday first.
    ///   - entries: the week's time entries.
    /// - Returns: the dates, from `weekDays`, that are locked.
    static func locked(weekDays: [String], entries: [HarvestTimeEntry]) -> Set<String> {
        enum Day { case empty, open, submitted }

        let entriesByDate = Dictionary(grouping: entries, by: \.spentDate)
        let days: [Day] = weekDays.map { date in
            guard let dayEntries = entriesByDate[date], !dayEntries.isEmpty else { return .empty }
            return dayEntries.allSatisfy(\.isSubmitted) ? .submitted : .open
        }
        guard days.contains(.submitted) else { return [] }

        var locked: Set<String> = []
        var i = 0
        while i < days.count {
            switch days[i] {
            case .submitted:
                locked.insert(weekDays[i])
                i += 1
            case .open:
                i += 1
            case .empty:
                var end = i
                while end + 1 < days.count, days[end + 1] == .empty { end += 1 }
                let before: Day? = i > 0 ? days[i - 1] : nil
                let after: Day? = end + 1 < days.count ? days[end + 1] : nil
                let takesLock: Bool
                switch (before, after) {
                case (.submitted, .submitted), (nil, .submitted):
                    takesLock = true
                case (.submitted, nil):
                    takesLock = i >= DateHelpers.workdaysPerWeek
                default:
                    takesLock = false
                }
                if takesLock { locked.formUnion(weekDays[i...end]) }
                i = end + 1
            }
        }
        return locked
    }
}
