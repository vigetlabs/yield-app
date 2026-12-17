import AppKit
import Observation

/// The view model's observation registrar, which holds back changes
/// from the panel while nothing of Yield's is on screen.
///
/// A MenuBarExtra's panel stays alive after it closes, so SwiftUI goes
/// on laying out the whole project list for every refresh and minute
/// tick, unseen. Here a change made while no window is visible reaches
/// only the readers that show it anyway (the menu bar item, the widgets,
/// Notchbar: whoever reads inside `readingLive`). The views hear of it
/// when a window next appears (`deliverPending`), keeping their state
/// (open drawers, a half-filled form) throughout.
///
/// Adopted by declaring it as `_$observationRegistrar`, the name
/// `@Observable` would otherwise give a registrar of its own; every
/// property's generated accessors then come through here.
///
/// Unchecked: `pending` and `isReadingLive` are touched only on the main
/// thread, and the registrars are safe on any.
final class PanelUpdateGate: @unchecked Sendable {
    private let views = ObservationRegistrar()
    private let live = ObservationRegistrar()
    private var pending: [AnyKeyPath: () -> Void] = [:]
    private var isReadingLive = false
    private let isAnythingVisible: @MainActor () -> Bool

    init(isAnythingVisible: @escaping @MainActor () -> Bool = PanelUpdateGate.isAnyWindowVisible) {
        self.isAnythingVisible = isAnythingVisible
    }

    /// Any window but the menu bar item's own. Asked at each change
    /// rather than tracked, so a window nobody thought of still updates.
    /// Always true under test, where nothing is on screen.
    @MainActor
    static func isAnyWindowVisible() -> Bool {
        if RuntimeEnvironment.isRunningTests { return true }
        guard let app = NSApp else { return true }
        return app.windows.contains { $0.isVisible && !$0.className.contains("StatusBar") }
    }

    /// Reads inside `body` are told of every change, on screen or not.
    @MainActor
    func readingLive<T>(_ body: () -> T) -> T {
        let outer = isReadingLive
        isReadingLive = true
        defer { isReadingLive = outer }
        return body()
    }

    /// Tells the views what changed while nothing was visible.
    @MainActor
    func deliverPending() {
        guard !pending.isEmpty, isAnythingVisible() else { return }
        let held = pending
        pending = [:]
        held.values.forEach { $0() }
    }

    private var isHolding: Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { !isAnythingVisible() }
    }

    // MARK: - What `@Observable`'s accessors call

    func access<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
        if Thread.isMainThread, isReadingLive {
            live.access(subject, keyPath: keyPath)
        } else {
            views.access(subject, keyPath: keyPath)
        }
    }

    func willSet<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
        live.willSet(subject, keyPath: keyPath)
        if isHolding {
            pending[keyPath] = { [views, weak object = subject as AnyObject] in
                guard let subject = object as? Subject else { return }
                views.willSet(subject, keyPath: keyPath)
                views.didSet(subject, keyPath: keyPath)
            }
        } else {
            views.willSet(subject, keyPath: keyPath)
        }
    }

    func didSet<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
        live.didSet(subject, keyPath: keyPath)
        guard !isHolding else { return }
        views.didSet(subject, keyPath: keyPath)
        // In case a window appeared without its notification being seen.
        if Thread.isMainThread { MainActor.assumeIsolated { deliverPending() } }
    }

    func withMutation<Subject: Observable, Member, T>(
        of subject: Subject, keyPath: KeyPath<Subject, Member>, _ mutation: () throws -> T
    ) rethrows -> T {
        willSet(subject, keyPath: keyPath)
        defer { didSet(subject, keyPath: keyPath) }
        return try mutation()
    }
}
