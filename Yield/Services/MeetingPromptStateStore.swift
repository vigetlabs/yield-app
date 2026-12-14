import Foundation

/// Keeps the meeting-start prompt's answers across relaunches: which
/// events were dismissed (the bar's ×, or acted on through the form)
/// and which already sent their "Meeting started" notification.
///
/// These used to live only in the view model's memory, so a quit, an
/// update or a crash in the middle of a meeting forgot them: the prompt
/// you had dismissed came back, and its notification fired again.
///
/// Google event ids are per-instance (tomorrow's standup is a different
/// id), so nothing here needs to last: each id is kept with the time it
/// was recorded and dropped on load once it is a day old.
@MainActor
final class MeetingPromptStateStore {
    /// Production reads and writes the app's own defaults. Under XCTest
    /// the shared store keeps nothing — the test bundle is hosted in
    /// Yield.app, so `.standard` there is the user's real preferences.
    /// Tests that cover persistence pass a scratch suite.
    static let shared = MeetingPromptStateStore(
        defaults: RuntimeEnvironment.isRunningTests ? nil : .standard
    )

    /// How long an answer is kept. Longer than any prompt window (which
    /// closes 30 minutes after a meeting starts), short enough that the
    /// list never grows.
    static let maxAge: TimeInterval = 24 * 3600

    struct State: Codable, Equatable {
        var dismissed: [String: Date] = [:]
        var notified: [String: Date] = [:]
    }

    private let defaults: UserDefaults?
    private let storageKey = DefaultsKey.meetingPromptState

    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    /// The saved state, minus anything older than `maxAge`.
    func load(now: Date = Date()) -> State {
        guard let data = defaults?.data(forKey: storageKey) else { return State() }
        guard var state = try? JSONDecoder().decode(State.self, from: data) else {
            LogStore.shared.log("Meeting prompt state couldn't be read; starting empty")
            return State()
        }
        let cutoff = now.addingTimeInterval(-Self.maxAge)
        state.dismissed = state.dismissed.filter { $0.value > cutoff }
        state.notified = state.notified.filter { $0.value > cutoff }
        return state
    }

    func save(_ state: State) {
        guard let defaults else { return }
        guard !state.dismissed.isEmpty || !state.notified.isEmpty else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
