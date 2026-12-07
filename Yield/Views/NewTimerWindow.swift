import AppKit
import SwiftUI

/// The new-timer form in a window of its own, dropped from the menu bar
/// icon — what a widget's New Timer button opens (`WidgetLink.newTimer`).
///
/// Why not the menu bar panel itself: there is no supported way to open
/// a MenuBarExtra from code, and the old workaround — clicking its
/// status item — stopped working on macOS 27 (see `IdleAlertWindow`).
/// So this is our own panel, the menu bar panel's width and background,
/// placed exactly where that panel opens: `MenuBarPanelPlacement`
/// learns the spot from the real panel each time it opens. It closes the way that panel
/// does: when the form is done or cancelled, on Escape, or when the
/// user clicks elsewhere.
///
/// Unlike the idle alert's window it takes focus. Opening it is always
/// the user's click, which lets the app come forward, and the form
/// wants typing (the project search, notes).
@MainActor
final class NewTimerWindow: NSObject, NSWindowDelegate {
    static let shared = NewTimerWindow()

    private var window: NSPanel?
    /// Where the panel hangs from: under the menu bar icon, and the
    /// screen it must stay on. Held so every resize re-places it — the
    /// form only knows its size once SwiftUI has laid it out, after the
    /// panel is first shown, and AppKit grows a window from its
    /// bottom-left, which would push it up into the menu bar and off
    /// the right of the screen.
    private var anchor: (top: CGFloat, left: CGFloat, bounds: NSRect)?

    func show(viewModel: TimeComparisonViewModel) {
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let content = NewTimerFormView(viewModel: viewModel) { [weak self] in
            self?.hide()
        }
        .frame(width: YieldDimensions.panelWidth)
        .background(YieldColors.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

        let host = NSHostingController(rootView: content)
        host.sizingOptions = .preferredContentSize

        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: YieldDimensions.panelWidth, height: 420),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.contentViewController = host
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self

        window = panel
        anchor = Self.anchor()
        // Size it to the form before it's seen. SwiftUI reports its
        // size a pass after the window exists; shown before that, the
        // window flashes at a provisional size and spot, then jumps.
        host.view.layoutSubtreeIfNeeded()
        let fitting = host.view.fittingSize
        if fitting.width > 0, fitting.height > 0 {
            panel.setContentSize(fitting)
        }
        place(panel)
        // And keep it invisible until the next pass has settled, in
        // case the form still changes size as it first lays out.
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel === self.window else { return }
            self.place(panel)
            panel.alphaValue = 1
        }
    }

    /// Close and tear down. Idempotent.
    func hide() {
        guard let window else { return }
        self.window = nil
        anchor = nil
        window.delegate = nil
        window.orderOut(nil)
        window.close()
    }

    /// Where the menu bar panel would open: its learned offset from the
    /// menu bar icon. With no icon to find (hidden by a menu bar
    /// manager), the top right of the main screen, where the icon
    /// usually is.
    private static func anchor() -> (top: CGFloat, left: CGFloat, bounds: NSRect) {
        let placement = MenuBarPanelPlacement.current
        if let button = MenuBarStatusItem.button, let buttonWindow = button.window,
           let screen = buttonWindow.screen ?? NSScreen.main {
            let rect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            return (rect.minY - placement.gap, rect.minX + placement.offsetX, screen.frame)
        }
        let visible = NSScreen.main?.visibleFrame ?? .zero
        return (visible.maxY - placement.gap, visible.maxX, NSScreen.main?.frame ?? visible)
    }

    /// Hang the panel at its current size from the anchor, kept on the
    /// screen as the menu bar panel is: flush to the edge it would
    /// cross, nothing more.
    private func place(_ panel: NSPanel) {
        guard let anchor else { return }
        let size = panel.frame.size
        let bounds = anchor.bounds
        let x = max(min(anchor.left, bounds.maxX - size.width), bounds.minX)
        let frame = NSRect(x: x, y: anchor.top - size.height, width: size.width, height: size.height)
        if frame != panel.frame {
            panel.setFrame(frame, display: true)
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard let window else { return }
        place(window)
    }

    /// Clicking elsewhere closes it, as it does the menu bar panel. The
    /// form's pickers are menus, which don't take the window's focus.
    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}

/// A borderless panel can't take focus unless it says so, and the form
/// needs it for typing. Escape cancels, as in the menu bar panel.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        NewTimerWindow.shared.hide()
    }
}

/// Where macOS opens the MenuBarExtra panel relative to Yield's menu
/// bar icon, measured from the panel itself each time it opens (the
/// AppDelegate's key-window observer calls `record`). macOS doesn't
/// publish the rule, and it has shifted between releases, so the new-
/// timer window copies what the real panel last did rather than guess.
/// Kept across launches; until the panel has opened once, a best guess.
enum MenuBarPanelPlacement {
    struct Placement: Codable, Equatable {
        /// The panel's left edge minus the icon's left edge.
        var offsetX: CGFloat
        /// The icon's bottom edge minus the panel's top edge.
        var gap: CGFloat
    }

    private static let fallback = Placement(offsetX: 0, gap: 4)

    static var current: Placement {
        guard let data = UserDefaults.standard.data(forKey: DefaultsKey.menuBarPanelPlacement),
              let placement = try? JSONDecoder().decode(Placement.self, from: data) else { return fallback }
        return placement
    }

    /// Measure the open panel against the icon. A panel macOS pushed
    /// in from the screen's edge is measured all the same: the icon
    /// rarely moves, and when it hasn't, this reproduces the push too.
    @MainActor
    static func record(_ panel: NSWindow) {
        guard let button = MenuBarStatusItem.button, let buttonWindow = button.window else { return }
        let icon = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let placement = Placement(offsetX: panel.frame.minX - icon.minX, gap: icon.minY - panel.frame.maxY)
        // A panel mid-animation, or on another screen, is no guide.
        guard abs(placement.gap) < 40, abs(placement.offsetX) < panel.frame.width,
              placement != current,
              let data = try? JSONEncoder().encode(placement) else { return }
        UserDefaults.standard.set(data, forKey: DefaultsKey.menuBarPanelPlacement)
    }
}
