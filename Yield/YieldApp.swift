import AppKit
import Sparkle
import SwiftUI
import UserNotifications

@Observable
@MainActor
final class AppState {
    static let shared = AppState()
    let viewModel = TimeComparisonViewModel()
    let oAuthService = OAuthService()
    /// Google Calendar OAuth client. Independent of the Harvest
    /// `oAuthService`; used by the Add Time form's calendar picker
    /// to fetch the signed-in user's events.
    let googleAuthService = GoogleAuthService()
    var updaterController: SPUStandardUpdaterController?
    /// Whether the MenuBarExtra panel is currently open. Maintained by
    /// the AppDelegate's window key/resign observers. The HUD that
    /// announces external timer changes consults this so it stays
    /// silent while the user is already looking at the panel.
    var isPanelOpen: Bool = false
    @ObservationIgnored private var widgetPublisher: WidgetPublisher?

    /// The menu bar panel, or `MenuPopupWindow` standing in for it,
    /// has just opened: refresh, so it reflects changes made outside
    /// the app (throttled against rapid opening and closing).
    func panelDidOpen() {
        isPanelOpen = true
        // Clear any delivered timer-change notification — the
        // panel about to open shows the same state, so leaving
        // the announcement in Notification Center would be
        // redundant noise.
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: [TimeComparisonViewModel.externalTimerChangeNotificationId]
        )
        Task { await viewModel.refreshIfStale() }
    }

    func start() {
        viewModel.startAutoRefresh()
        // Not under XCTest: the test host is unsigned, so it has no App
        // Group entitlement, and macOS would ask whether it may reach
        // another app's container.
        if !RuntimeEnvironment.isRunningTests {
            widgetPublisher = WidgetPublisher(viewModel: viewModel)
            publishToNotchbar()
        }
    }

    /// Republishes whenever anything the readout is built from changes,
    /// the way `WidgetPublisher.observe` does for the widgets.
    private func publishToNotchbar() {
        withObservationTracking {
            viewModel.updateGate.readingLive { NotchbarBridge.publish(viewModel) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.publishToNotchbar() }
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, SPUStandardUserDriverDelegate {
    lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: self
    )

    /// `yield://` links, which the desktop widgets and Notchbar open.
    /// Arrives after `applicationDidFinishLaunching` when the link
    /// launched the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == WidgetLink.scheme {
            switch url.host() {
            case WidgetLink.newTimer.host():
                guard AppState.shared.viewModel.isConfigured else { continue }
                NewTimerWindow.shared.show(viewModel: AppState.shared.viewModel)
            case WidgetLink.open.host():
                MenuPopupWindow.shared.show(viewModel: AppState.shared.viewModel)
            // Through the same view-model actions as the panel's controls and the widget's
            // buttons. Each does nothing unless a timer is in the state it expects.
            case WidgetLink.pause.host():
                let viewModel = AppState.shared.viewModel
                guard viewModel.isConfigured, !viewModel.isHarvestDown, viewModel.trackingProject != nil else { continue }
                Task { await viewModel.pauseTimer() }
            case WidgetLink.resume.host():
                let viewModel = AppState.shared.viewModel
                guard viewModel.isConfigured, !viewModel.isHarvestDown, viewModel.pausedState != nil else { continue }
                Task { await viewModel.resumeTimer() }
            case WidgetLink.stop.host():
                let viewModel = AppState.shared.viewModel
                guard viewModel.isConfigured, !viewModel.isHarvestDown, viewModel.trackingProject != nil else { continue }
                Task { await viewModel.stopBannerTimer() }
            // The meeting prompt's own Start Timer / Add to Timer, for the meeting the alert
            // named. A meeting Yield hasn't seen before needs the form, so the panel opens.
            case "meeting-start":
                let viewModel = AppState.shared.viewModel
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
                guard viewModel.isConfigured, !viewModel.isHarvestDown,
                      let id, viewModel.activeMeetingPrompt?.id == id else { continue }
                Task {
                    if await !viewModel.startTimerForMeetingPrompt() {
                        // From the run loop, not from inside this task's resumption, so the
                        // panel is built and sized as it is when opened any other way.
                        DispatchQueue.main.async { MenuPopupWindow.shared.show(viewModel: viewModel) }
                    }
                }
            default:
                continue
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Translocation check runs first — before any defaults
        // registration, OAuth setup, or menu bar appearance.
        // If the user opts to move, the moved copy launches and
        // this process terminates from inside `checkAndPrompt()`;
        // no need to gate the rest of this function on the return.
        // As the host of a test run, the app is only somewhere for the
        // tests to live. It used to start in full: the 30-second refresh
        // against Harvest with whatever sign-in it found, Sparkle's
        // update check, and the notification permission prompt.
        let isTestHost = RuntimeEnvironment.isRunningTests
        if !isTestHost {
            AppLocationCheck.checkAndPrompt()
        }

        // Register defaults so @AppStorage and UserDefaults agree on initial values
        UserDefaults.yield.register(defaults: PreferencesReset.defaults)
        UserDefaults.standard.register(defaults: PreferencesReset.defaults)

        DateHelpers.installTimezoneChangeObserver()
        if !isTestHost {
            Task { @MainActor in
                await NotificationPermission.shared.requestAndRefresh()
            }
            AppState.shared.updaterController = updaterController
            AppState.shared.start()
        }

        // Apply the persisted appearance choice. The App's body also
        // observes `appearanceMode` and updates this on change, so the
        // user's selection takes effect without restarting.
        let raw = UserDefaults.yield.string(forKey: DefaultsKey.appearanceMode) ?? AppearanceMode.default.rawValue
        Self.applyAppearance(raw)

        // Bring a window up to date as it appears, before it's drawn (see
        // `PanelUpdateGate`). No queue, so this runs as it's posted.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { AppState.shared.viewModel.updateGate.deliverPending() }
            }
        }

        // Refresh whenever the MenuBarExtra panel opens, so state reflects
        // any changes made outside the app (e.g. starting a timer in Harvest).
        // Throttled to avoid excess API calls when opening/closing rapidly.
        // Also tracks `AppState.isPanelOpen` so the timer-change HUD stays
        // silent while the panel is already visible.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let window = note.object as? NSWindow else { return }
            let className = String(describing: type(of: window))
            // MenuBarExtra's panel window has "MenuBarExtra" in its class name
            guard className.contains("MenuBarExtra") else { return }
            Task { @MainActor in
                // Learn where macOS put it, for the widgets' new-timer
                // window to open in the same place.
                MenuBarPanelPlacement.record(window)
                AppState.shared.panelDidOpen()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let window = note.object as? NSWindow else { return }
            let className = String(describing: type(of: window))
            guard className.contains("MenuBarExtra") else { return }
            Task { @MainActor in
                AppState.shared.isPanelOpen = false
            }
        }

        // Force a hard refresh when the Mac wakes from sleep. The 30s
        // soft-refresh timer should fire on wake too, but its behavior
        // across long sleeps isn't 100% reliable — when it misses, the
        // cache stays pinned to whatever the last refresh saw before
        // sleep (e.g. yesterday's entries leaking into today, see the
        // bug report about Sunday's logged hours showing up Monday
        // morning until the user quit and relaunched).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            guard !RuntimeEnvironment.isRunningTests else { return }
            Task { @MainActor in
                await AppState.shared.viewModel.refresh()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Not from a test run: that would take away the file the copy
        // of Yield you're running had published.
        guard !RuntimeEnvironment.isRunningTests else { return }
        NotchbarBridge.remove()
    }

    // MARK: - SPUStandardUserDriverDelegate (Gentle Reminders)

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if state.userInitiated {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        // No-op: Sparkle handles dismissing the reminder
    }

    /// Apply an appearance choice (raw `AppearanceMode` value) to
    /// `NSApp.appearance`. Called on launch with the persisted value
    /// and from `MenuBarPanelContent` whenever the setting changes.
    static func applyAppearance(_ raw: String) {
        let mode = AppearanceMode(rawValue: raw) ?? .default
        NSApp.appearance = mode.nsAppearance
    }
}

/// What the menu bar item shows when clicked. Its own view so that
/// `MenuPopupWindow` can show exactly the same thing.
struct MenuBarPanelContent: View {
    let viewModel: TimeComparisonViewModel
    /// Drives `NSApp.appearance` and the panel's preferred color scheme
    /// so the user's appearance choice is honored at runtime.
    @AppStorage(DefaultsKey.appearanceMode) private var appearanceModeRaw: String = AppearanceMode.default.rawValue

    var body: some View {
        MenuBarContentView(viewModel: viewModel)
            .preferredColorScheme((AppearanceMode(rawValue: appearanceModeRaw) ?? .default).colorScheme)
            .onChange(of: appearanceModeRaw) { _, newValue in
                AppDelegate.applyAppearance(newValue)
            }
    }
}

@main
struct YieldApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    /// Read here so SwiftUI tracks the dependency — changing the setting
    /// in Settings re-runs the MenuBarExtra label closure with the new
    /// mode, which produces a different cache key and a new image.
    @AppStorage(DefaultsKey.menuBarLabelMode) private var menuBarLabelModeRaw: String = MenuBarLabelMode.projectTime.rawValue
    /// Which graphic the item draws. Same reasoning as the label mode:
    /// reading it here makes the label closure re-run on change.
    @AppStorage(DefaultsKey.menuBarStyle) private var menuBarStyleRaw: String = MenuBarStyle.default.rawValue
    private var viewModel: TimeComparisonViewModel { AppState.shared.viewModel }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanelContent(viewModel: viewModel)
        } label: {
            let mode = MenuBarLabelMode(rawValue: menuBarLabelModeRaw) ?? .projectTime
            let style = MenuBarStyle(rawValue: menuBarStyleRaw) ?? .default
            // SwiftUI's `.help()` doesn't propagate to MenuBarExtra's
            // `NSStatusBarButton`, so we set the AppKit `toolTip`
            // directly. Reading `menuBarTooltip` here makes the label
            // closure depend on it, so it re-runs whenever the tooltip
            // text changes — which is when we update the button.
            return viewModel.updateGate.readingLive {
                let tooltip = viewModel.menuBarTooltip ?? ""
                Self.applyStatusItemTooltip(tooltip)
                return Image(nsImage: composedMenuBarImage(
                    label: viewModel.menuBarLabel,
                    icon: viewModel.menuBarIcon,
                    mode: mode,
                    style: style
                ))
            }
        }
        .menuBarExtraStyle(.window)

    }

    /// Memoization key for `composedMenuBarImage`. MenuBarIcon is already
    /// Equatable so this gets automatic synthesis. The icon enum
    /// captures every state distinction (active vs paused vs idle vs
    /// PTO vs error), so no separate tracking flag is needed.
    private struct MenuBarImageKey: Equatable {
        let label: String
        let icon: TimeComparisonViewModel.MenuBarIcon
        let mode: MenuBarLabelMode
        /// Nil for the classic (template) image. For the colored
        /// styles: the graphic's state plus which ink the bar needs.
        var graphic: MenuBarGraphicState? = nil
        var style: MenuBarStyle = .classic
        var isDark: Bool = false
        /// The meeting countdown appended after the graphic, if any,
        /// and the date its calendar glyph shows.
        var meeting: MenuBarMeetingStatus? = nil
        var meetingDay: Int = 0
    }

    /// Process-global cache for the composed menu bar image. SwiftUI re-runs
    /// the MenuBarExtra label closure on every observable mutation (timer
    /// tick, each refresh), but the rendered image only changes when the
    /// label text, icon, or tracking dot does. Without this cache we'd
    /// allocate an NSImage + re-render an SF Symbol + measure attributed
    /// strings multiple times per minute even when nothing visibly changed.
    private static var cache: (key: MenuBarImageKey, image: NSImage)?

    /// Set (or clear) the underlying NSStatusBarButton's tooltip. Walks
    /// `NSApp.windows` to find the MenuBarExtra's status item — same
    /// trick the view model uses to programmatically open the panel.
    /// Skips the AppKit hop when nothing changed so the label closure's
    /// hot path doesn't pay for it on every timer tick.
    private static var lastAppliedTooltip: String?
    private static func applyStatusItemTooltip(_ tooltip: String) {
        // The body closure that calls this re-runs on every
        // observable change — short-circuit before doing any AppKit
        // work when the tooltip text hasn't moved.
        guard tooltip != lastAppliedTooltip else { return }
        lastAppliedTooltip = tooltip
        MenuBarStatusItem.button?.toolTip = tooltip.isEmpty ? nil : tooltip
    }

    /// Compose the full menu bar image: [tracking dot] [time text] [state icon]
    /// Draws into a single NSImage so MenuBarExtra renders it reliably.
    private func composedMenuBarImage(
        label: String,
        icon: TimeComparisonViewModel.MenuBarIcon,
        mode: MenuBarLabelMode,
        style: MenuBarStyle
    ) -> NSImage {
        // The classic style never touches the graphic state or the
        // menu bar's appearance — its path is exactly what it was
        // before the other styles existed. A day off also falls back
        // to it: the moon says "you're off" better than an empty ring.
        var graphic: MenuBarGraphicState?
        if style != .classic {
            let state = viewModel.menuBarGraphicState
            if !state.isTimeOff || state.isStale { graphic = state }
        }

        // Reading it here makes the label closure depend on it, so the
        // item redraws as the countdown ticks.
        let meeting = viewModel.menuBarMeetingStatus

        var key = MenuBarImageKey(label: label, icon: icon, mode: mode)
        key.meeting = meeting
        if meeting != nil {
            key.meetingDay = Calendar.current.component(.day, from: Date())
        }
        if let graphic {
            MenuBarAppearance.shared.attachIfNeeded()
            key.graphic = graphic
            key.style = style
            key.isDark = MenuBarAppearance.shared.isDark
        }
        if let cached = Self.cache, cached.key == key {
            return cached.image
        }

        var image: NSImage
        if let graphic {
            image = MenuBarGraphicRenderer.render(
                style: style,
                label: label,
                state: graphic,
                labelMode: mode,
                isDark: key.isDark
            )
        } else {
            image = renderMenuBarImage(label: label, icon: icon, mode: mode)
        }
        if let meeting {
            image = MenuBarMeetingSegment.append(meeting, to: image, day: key.meetingDay, isDark: key.isDark)
        }
        Self.cache = (key, image)
        return image
    }

    private func renderMenuBarImage(label: String, icon: TimeComparisonViewModel.MenuBarIcon, mode: MenuBarLabelMode) -> NSImage {
        let font = MenuBarGraphicRenderer.font
        let textColor = NSColor.black
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]

        // Resolve symbol name and rotation behavior from icon state
        let symbolName: String
        let rotationProgress: Double?  // nil = no rotation
        switch icon {
        case .calendar:
            symbolName = "calendar"
            rotationProgress = nil
        case .gaugeUnder(let progress):
            symbolName = "gauge.with.needle"
            rotationProgress = progress
        case .gaugeOver:
            symbolName = "exclamationmark.circle.fill"
            rotationProgress = nil
        case .timer:
            symbolName = "timer"
            rotationProgress = nil
        case .paused:
            symbolName = "pause.circle.fill"
            rotationProgress = nil
        case .timeOff:
            symbolName = "moon.zzz.fill"
            rotationProgress = nil
        case .error:
            symbolName = "exclamationmark.triangle"
            rotationProgress = nil
        }

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let iconBase = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Yield")
            .flatMap { $0.withSymbolConfiguration(iconConfig) }
            ?? NSImage(size: NSSize(width: 14, height: 14))

        let iconSize = iconBase.size
        let barHeight: CGFloat = max(iconSize.height, 18)
        let spacing: CGFloat = 4
        let iconSlotWidth = Self.iconSlotWidth

        // Fixed-width text area — measure widest *realistic* string
        // to prevent width jitter. The left side of paired modes is
        // typically a single-digit hour (current entry / running
        // timer / today's working hours so far), so reserving slot
        // for only one digit there saves ~7pt in the common case.
        // Trade-off: when the left side actually crosses 10h (e.g.
        // a long week's tracked total) the menu bar shifts right by
        // a single digit's width. Rare and small enough to be a fair
        // exchange for the day-to-day tighter layout.
        let maxLabel = mode.widestLabel
        let reservedTextWidth: CGFloat = (maxLabel as NSString).size(withAttributes: attrs).width
        let textSize: CGSize = label.isEmpty ? .zero : (label as NSString).size(withAttributes: attrs)
        // The reserved width covers the typical case; when the actual
        // label is wider (e.g. left side crosses 10h: "10:17 / 12:00")
        // grow the slot to fit so the trailing digits aren't clipped.
        // The menu bar shifts by exactly the overflow on those rare
        // wider strings — the documented trade-off.
        let textSlotWidth: CGFloat = max(reservedTextWidth, textSize.width)

        // Calculate total width. Icon slot is fixed (different SF
        // Symbols have different intrinsic widths, so reserving the
        // widest prevents jitter when state flips). Text slot is
        // sized to the realistic max but grows for the rare wider
        // labels rather than clipping.
        var totalWidth: CGFloat = iconSlotWidth
        if !label.isEmpty {
            totalWidth += textSlotWidth + spacing
        }

        let image = NSImage(size: NSSize(width: totalWidth, height: barHeight), flipped: false) { rect in
            var x: CGFloat = 0

            // Icon — drawn first (leading edge), centered within the
            // fixed-width slot so narrower icons (pause.circle.fill,
            // gauge) sit middle-aligned rather than pinned to the
            // slot's leading edge.
            let iconY = (barHeight - iconSize.height) / 2
            let iconX = x + (iconSlotWidth - iconSize.width) / 2
            x += iconSlotWidth

            // Time text — left-aligned within fixed-width area so it
            // sits snug against the icon. The slot's width is still
            // reserved against the widest possible string ("88:88 /
            // 88:88") so the overall menu bar width stays stable
            // regardless of the current label.
            if !label.isEmpty {
                x += spacing
                let textY = (barHeight - textSize.height) / 2
                (label as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: attrs)
            }

            // Tint the icon to match text color
            let tintedIcon = iconBase.tinted(with: textColor)

            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            if let progress = rotationProgress {
                // Needle calibration (convention: 0° = straight up, clockwise positive).
                //   Default needle (gauge.with.needle): 315° (10:30, upper-left)
                //   Target sweep:
                //     0%   → 225° (7:30, lower-left)
                //     50%  → 0°   (12:00, straight up)
                //     100% → 135° (4:30, lower-right)
                //   Total sweep: 270° clockwise, passing through 12:00.
                //
                // Converting to CGContext math angles (CCW positive from east):
                //   neutral   = 135°
                //   target(p) = -135° - 270° * p
                //   rotation  = target - neutral = 90° - 270° * p
                //             = (0.5 - 1.5 * p) * π radians
                let rotation = (0.5 - 1.5 * progress) * .pi
                let iconCenterX = iconX + iconSize.width / 2
                let iconCenterY = iconY + iconSize.height / 2
                ctx.translateBy(x: iconCenterX, y: iconCenterY)
                ctx.rotate(by: rotation)
                ctx.translateBy(x: -iconCenterX, y: -iconCenterY)
            }
            tintedIcon.draw(in: CGRect(x: iconX, y: iconY, width: iconSize.width, height: iconSize.height))
            ctx.restoreGState()

            return true
        }
        image.isTemplate = true
        return image
    }

    /// Widest of every menu-bar SF Symbol at the configured point
    /// size + weight, measured once and cached. Without this the
    /// total menu-bar width drifts a few points when the state
    /// changes between symbols of different intrinsic widths,
    /// nudging the system clock and every neighboring menu-bar
    /// item to the right or left.
    private static let iconSlotWidth: CGFloat = {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let symbolNames = [
            "calendar",
            "gauge.with.needle",
            "exclamationmark.circle.fill",
            "timer",
            "pause.circle.fill",
            "moon.zzz.fill",
            "exclamationmark.triangle",
        ]
        let widths = symbolNames.compactMap { name -> CGFloat? in
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)?
                .size.width
        }
        // Fallback matches the 14pt symbol's nominal square footprint
        // — only hit if every symbol lookup somehow fails, which would
        // mean the system is broken in deeper ways than this.
        return widths.max() ?? 18
    }()
}
