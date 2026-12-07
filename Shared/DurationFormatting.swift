import Foundation

// Shared with the widget extension, so the desktop widget writes
// times exactly as the panel does.

extension Double {
    /// Split decimal hours into `(h, m)` rounded to the nearest minute.
    /// Used everywhere we render an `H:MM` or `Hh MMm` display so the
    /// rounding contract is single-sourced — Harvest stores hours at
    /// 0.01h precision and displays the rounded minute, and we want to
    /// match across the row totals, the timer banner, the menu bar
    /// label, and the like. Naturally handles 60-rollover (3.999h → 4:00).
    var roundedHM: (h: Int, m: Int) {
        let total = Int((self * 60).rounded())
        return (total / 60, total % 60)
    }

    /// `"H:MM"` — colon form used by the menu bar label and tooltips.
    /// Handles negative values by applying a single leading minus and
    /// formatting the magnitude (so `-2.5` renders as `"-2:30"`, not
    /// `"-2:-30"`).
    var formattedColon: String {
        let totalMinutes = Int((self * 60).rounded())
        let isNegative = totalMinutes < 0
        let mag = abs(totalMinutes)
        let h = mag / 60
        let m = mag % 60
        return "\(isNegative ? "-" : "")\(h):\(String(format: "%02d", m))"
    }

    /// `"Hh MMm"` — long form for a duration inside a sentence: the
    /// timer form's "already has 1h 30m today" banners.
    var formattedHoursMinutes: String {
        let (h, m) = roundedHM
        return "\(h)h \(String(format: "%02d", m))m"
    }

    /// `"3:30 left"` / `"1:30 over"`, for hours remaining on a booking.
    /// Rounded to the minute before the sign is judged, so a project
    /// 20 seconds over reads "0:00 left", not "0:00 over".
    var formattedLeft: String {
        let minutes = Int((self * 60).rounded())
        let magnitude = (Double(abs(minutes)) / 60).formattedColon
        return minutes < 0 ? "\(magnitude) over" : "\(magnitude) left"
    }
}
