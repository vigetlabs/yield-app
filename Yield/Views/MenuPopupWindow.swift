import AppKit
import SwiftUI

/// The menu bar panel in a window of its own — what `yield://open`
/// shows (`WidgetLink.open`), which Notchbar opens when its Yield row
/// is clicked.
///
/// Beside a notch macOS may not draw the menu bar item at all, and a
/// MenuBarExtra can't be opened from code (see `NewTimerWindow`), so
/// this stands in for it: the same `MenuBarPanelContent`, hung under
/// the menu bar, closed by Escape or by clicking elsewhere. It doesn't
/// look for the menu bar icon, which may not be on any screen; it
/// opens at the top centre of the screen the pointer is on, which is
/// where Notchbar's row was clicked.
@MainActor
final class MenuPopupWindow: NSObject, NSWindowDelegate {
    static let shared = MenuPopupWindow()

    private var window: NSPanel?
    /// The top centre the panel hangs from. Held so every resize
    /// re-places it: the content changes height as it loads and as
    /// drawers open, and AppKit grows a window from its bottom-left.
    private var anchor: NSPoint?
    private var resignActiveObserver: NSObjectProtocol?
    /// Set while `place` moves the panel, which posts a resize of its own.
    private var placing = false

    func show(viewModel: TimeComparisonViewModel) {
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        // The window follows the content's height itself, a pass later,
        // rather than letting the hosting controller resize it: SwiftUI
        // resizes the window from inside its own layout, animating, and
        // with the new-timer form sliding in that re-entered layout until
        // the main thread ran out of stack (1.11.2, opened from Notchbar).
        let content = MenuBarPanelContent(viewModel: viewModel)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
                self?.contentSizeChanged(size)
            }
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []

        let panel = MenuPopupPanel(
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
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        anchor = NSPoint(x: visible.midX, y: visible.maxY - MenuBarPanelPlacement.current.gap)
        // Sized before it's seen and shown a pass later, for the same
        // reason as `NewTimerWindow`: SwiftUI reports its size late.
        host.view.layoutSubtreeIfNeeded()
        let fitting = host.view.fittingSize
        if fitting.width > 0, fitting.height > 0 {
            panel.setContentSize(fitting)
        }
        place(panel)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel === self.window else { return }
            self.place(panel)
            panel.alphaValue = 1
        }

        // A popover of the panel's (a note, a Harvest link) can hold
        // the focus when the user switches apps; the panel then never
        // resigns key itself.
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        AppState.shared.panelDidOpen()
    }

    /// Close and tear down. Idempotent.
    func hide() {
        guard let window else { return }
        self.window = nil
        anchor = nil
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        resignActiveObserver = nil
        window.delegate = nil
        window.orderOut(nil)
        window.close()
        AppState.shared.isPanelOpen = false
    }

    /// Without drawing: `place` runs from `windowDidResize`, in the middle
    /// of a resize SwiftUI started, and drawing there lays the hosting
    /// view out again from inside its own layout. That ran out of stack
    /// opening the panel from a meeting moment (Yield 1.11.2). The panel
    /// draws at the end of the pass anyway.
    private func place(_ panel: NSPanel) {
        guard let anchor, !placing else { return }
        let size = panel.frame.size
        let frame = NSRect(x: anchor.x - size.width / 2, y: anchor.y - size.height, width: size.width, height: size.height)
        guard frame != panel.frame else { return }
        placing = true
        defer { placing = false }
        panel.setFrame(frame, display: false)
    }

    /// Resizes the panel to the content outside the layout pass that
    /// measured it. `place` then re-hangs it from the anchor.
    private func contentSizeChanged(_ size: CGSize) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, size.width > 0, size.height > 0 else { return }
            let target = NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
            guard window.contentRect(forFrameRect: window.frame).size != target else { return }
            window.setContentSize(target)
            self.place(window)
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard let window else { return }
        place(window)
    }

    /// Clicking elsewhere closes it, as it does the menu bar panel.
    /// Checked a pass later, once the new key window is known: focus
    /// moving to one of the panel's own popovers isn't leaving it.
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window,
                  !window.isKeyWindow, NSApp.keyWindow?.parent !== window else { return }
            self.hide()
        }
    }
}

/// Borderless, so it must say it can take focus. Escape closes it, as
/// it does the menu bar panel.
final class MenuPopupPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        MenuPopupWindow.shared.hide()
    }
}
