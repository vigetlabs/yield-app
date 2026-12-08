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

extension Double {
    /// A duration as VoiceOver should say it: "4 hours 25 minutes",
    /// "45 minutes", "no time". "4:25" on screen is read as a clock
    /// time — "four twenty-five" — which is the wrong thing to hear
    /// beside a booking. Unsigned; the words around it carry the sign.
    var spokenDuration: String {
        let (h, m) = Swift.abs(self).roundedHM
        func unit(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        switch (h, m) {
        case (0, 0): return "no time"
        case (0, _): return unit(m, "minute", "minutes")
        case (_, 0): return unit(h, "hour", "hours")
        default:     return unit(h, "hour", "hours") + " " + unit(m, "minute", "minutes")
        }
    }

    /// "4 hours 25 minutes left" / "1 hour 30 minutes over", spoken
    /// counterpart of `formattedLeft`, with the same rounding.
    var spokenLeft: String {
        let minutes = Int((self * 60).rounded())
        return "\(spokenDuration) \(minutes < 0 ? "over" : "left")"
    }
}
