import SwiftUI

// MARK: - Time Input

/// Single-field time input that accepts either `H:MM` or decimal-hours
/// formats and reformats to `H:MM` on commit. Mirrors Harvest's web
/// behavior so a paste of `1.5` lands as `1:30`. Keeps its external
/// API as separate `hours` and `minutes` `Int` bindings so the parent
/// form's save/start logic doesn't have to change. Internal (not
/// private) so XCTest can drive `parse`.
struct TimeInputView: View {
    @Binding var hours: Int
    @Binding var minutes: Int

    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("0:00", text: $text)
            .font(YieldFonts.mono(16, weight: .medium))
            .foregroundStyle(YieldColors.textPrimary)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .frame(width: 64)
            .focused($focused)
            .onSubmit { commit() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(height: YieldDimensions.inputFieldHeight)
            .background(YieldColors.surfaceDefault)
            .yieldBorder()
            .fixedSize(horizontal: true, vertical: false)
            .onAppear { text = Self.format(hours: hours, minutes: minutes) }
            // Push parseable text into the bindings on every keystroke
            // so the parent form sees the latest values even if the
            // user clicks Save without first blurring the field — only
            // commit (focus loss / submit) reformats the text back to
            // canonical `H:MM`, so partial inputs like `1:` or `1.`
            // don't get rewritten while the user is mid-edit.
            .onChange(of: text) { _, newText in
                guard focused, let (h, m) = Self.parse(newText) else { return }
                if hours != h { hours = h }
                if minutes != m { minutes = m }
            }
            // Edit-mode populate happens via the parent form's `.task`,
            // which runs after this view's `onAppear` — so without these
            // observers the field stays at the initial "0:00" even when
            // bindings get filled in moments later. The `text != ...`
            // guard keeps the also-fires-during-commit() path a no-op.
            .onChange(of: hours) { _, _ in
                guard !focused else { return }
                let formatted = Self.format(hours: hours, minutes: minutes)
                if text != formatted { text = formatted }
            }
            .onChange(of: minutes) { _, _ in
                guard !focused else { return }
                let formatted = Self.format(hours: hours, minutes: minutes)
                if text != formatted { text = formatted }
            }
    }

    private func commit() {
        if let (h, m) = Self.parse(text) {
            hours = h
            minutes = m
            text = Self.format(hours: h, minutes: m)
        } else {
            // Unparseable — restore the display from the last good values.
            text = Self.format(hours: hours, minutes: minutes)
        }
    }

    static func format(hours: Int, minutes: Int) -> String {
        "\(hours):\(String(format: "%02d", minutes))"
    }

    /// Parse a time entry. Accepts:
    ///   `H:MM`   →  literal hours/minutes
    ///   `H.MM` or `H,MM`  →  decimal hours (1.5 → 1h30m)
    ///   bare integer       →  whole hours (1 → 1h00m)
    /// Returns nil if the string is non-empty and unparseable; empty
    /// string returns (0, 0). Minutes over 59 carry into the hours; the
    /// most it returns is 99:59.
    static func parse(_ raw: String) -> (Int, Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return (0, 0) }

        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let hStr = parts[0].trimmingCharacters(in: .whitespaces)
            let mStr = parts[1].trimmingCharacters(in: .whitespaces)
            let h = hStr.isEmpty ? 0 : Int(hStr)
            let m = mStr.isEmpty ? 0 : Int(mStr)
            guard let h, let m, h >= 0, m >= 0 else { return nil }
            // Minutes past 59 carry into the hours (1:75 is 2:15, 0:90
            // is 1:30). They used to be cut to 59, which quietly logged
            // less than was typed. Clamped first so nothing overflows.
            let total = min(min(h, 100) * 60 + min(m, 6000), 99 * 60 + 59)
            return (total / 60, total % 60)
        }

        // Decimal hours — accept comma or period as the separator.
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        // `Double` also parses "inf", "nan" and numbers far too large
        // for an Int, and converting any of those traps. Anything past
        // the 99-hour cap comes out as 99:00, so clamp before converting.
        guard let decimal = Double(normalized), decimal.isFinite, decimal >= 0 else { return nil }
        let totalMinutes = Int((min(decimal, 100) * 60).rounded())
        return (min(totalMinutes / 60, 99), totalMinutes % 60)
    }
}
