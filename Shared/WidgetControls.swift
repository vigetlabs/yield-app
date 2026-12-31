import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Controls

/// Pause/resume, stop, and New Timer — which opens the app's form, to
/// switch to another project or task.
struct TimerControls: View {
    let paused: Bool
    let enabled: Bool
    let vertical: Bool
    let size: CGFloat
    let spacing: CGFloat

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        layout {
            if paused {
                IconButton(symbol: "play.fill", label: "Resume", command: .resume, enabled: enabled, size: size)
            } else {
                IconButton(symbol: "pause.fill", label: "Pause", command: .pause, enabled: enabled, size: size)
            }
            IconButton(symbol: "stop.fill", label: "Stop", command: .stop, enabled: enabled, size: size)
            AddTimerButton(size: size, prominent: false)
        }
    }
}

/// A button that sends `command` to the app.
private struct IconButton: View {
    let symbol: String
    let label: String
    let command: WidgetCommand
    let enabled: Bool
    let size: CGFloat

    var body: some View {
        Button(intent: WidgetCommandIntent(command)) {
            ButtonFace(symbol: symbol, size: size, prominent: true)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

/// Opens Yield's new-timer form. Beside the timer's own controls it's
/// the quiet one; with no timer it's the widget's one action.
struct AddTimerButton: View {
    let size: CGFloat
    let prominent: Bool

    var body: some View {
        NewTimerLink {
            ButtonFace(symbol: "plus", size: size, prominent: prominent)
        }
        .accessibilityLabel("New timer")
    }
}

/// New Timer with its name, where there's room for one.
struct AddTimerCapsule: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let kit = ThemeStore.shared.theme.usesKitStyle
        let tinted = renderingMode != .fullColor
        NewTimerLink {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                Text("New timer")
                    .font(YieldFonts.labelButton)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
                .foregroundStyle(tinted ? Color.white : kit ? YieldColors.onControlFill : YieldColors.textPrimary)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tinted ? Color.white.opacity(0.18) : kit ? YieldColors.controlFill : YieldColors.surfaceActive))
        }
        .accessibilityLabel("New timer")
    }
}

/// Opens the new-timer form. Snapshot renders draw the label alone:
/// `ImageRenderer` can't draw a `Link` and leaves a placeholder.
private struct NewTimerLink<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.widgetLinksInert) private var inert

    var body: some View {
        if inert {
            content
        } else {
            Link(destination: WidgetLink.newTimer) { content }
        }
    }
}

private struct WidgetLinksInertKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// For snapshot renders: draw links' labels without the link.
    var widgetLinksInert: Bool {
        get { self[WidgetLinksInertKey.self] }
        set { self[WidgetLinksInertKey.self] = newValue }
    }
}

/// A button's face: a rounded square, like the Air Quality panel's
/// settings button. The timer's own controls are `prominent`; New Timer
/// beside them is quiet, so it doesn't compete with them.
///
/// On the glass desktop (accented or vibrant rendering) macOS draws
/// everything in one tint, keeping only opacity. A filled square and
/// its symbol would merge, so there the symbol is cut out of the square
/// instead, and quiet faces are a faint square under a solid symbol.
private struct ButtonFace: View {
    let symbol: String
    let size: CGFloat
    let prominent: Bool

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if renderingMode == .fullColor {
            fullColour
        } else {
            tinted
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
    }

    private var glyph: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.36, weight: .bold))
            .frame(width: size, height: size)
    }

    private var fullColour: some View {
        let kit = ThemeStore.shared.theme.usesKitStyle
        let filled = kit && prominent
        return glyph
            .foregroundStyle(filled ? YieldColors.onControlFill
                             : kit ? YieldColors.controlFill : YieldColors.textPrimary)
            .background(shape.fill(filled ? YieldColors.controlFill
                                   : kit ? YieldColors.controlFill.opacity(0.14) : YieldColors.surfaceActive))
    }

    @ViewBuilder private var tinted: some View {
        if prominent {
            ZStack {
                shape.fill(.white)
                glyph.foregroundStyle(.black).blendMode(.destinationOut)
            }
            // A bare shape takes all the room it's offered; the glyph's
            // frame doesn't bound it here as it does a background.
            .frame(width: size, height: size)
            .compositingGroup()
        } else {
            glyph
                .foregroundStyle(.white)
                .background(shape.fill(.white.opacity(0.18)))
        }
    }
}

// MARK: - Small pieces

struct NotConnected: View {
    /// Signed in, but the snapshot is in a form this widget can't read.
    /// Opening Yield writes it again.
    var unreadable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "leaf")
                .font(.system(size: 18))
                .foregroundStyle(YieldColors.greenAccent)
            Spacer(minLength: 0)
            Text(unreadable ? "Open Yield to update this widget." : "Open Yield and connect Harvest.")
                .font(YieldFonts.rowSubtitle)
                .foregroundStyle(YieldColors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
