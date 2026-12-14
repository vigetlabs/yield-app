import XCTest
@testable import Yield

/// Covers what survives a relaunch for the meeting-start prompt — the
/// dismissals and sent notifications that used to live only in memory,
/// so a quit or update mid-meeting brought a dismissed prompt back —
/// and the key a meeting-sourced form save is remembered under.
@MainActor
final class MeetingPromptStateStoreTests: XCTestCase {

    private let scratch = ScratchDefaults()

    override func tearDown() async throws {
        scratch.discard()
        try await super.tearDown()
    }

    private func vm() -> TimeComparisonViewModel {
        let vm = TimeComparisonViewModel()
        vm.meetingHistoryStore = MeetingHistoryStore(defaults: scratch.defaults)
        vm.mutedMeetingsStore = MutedMeetingsStore(defaults: scratch.defaults)
        vm.meetingPromptStateStore = MeetingPromptStateStore(defaults: scratch.defaults)
        return vm
    }

    private func event(id: String = "evt-1", title: String = "Design Review") -> CalendarEvent {
        let start = Date().addingTimeInterval(-5 * 60)
        return CalendarEvent(id: id, summary: title, start: start, end: start.addingTimeInterval(30 * 60))
    }

    // MARK: - Store

    func test_store_roundTrips() {
        let now = Date()
        let state = MeetingPromptStateStore.State(dismissed: ["a": now], notified: ["b": now])
        MeetingPromptStateStore(defaults: scratch.defaults).save(state)
        XCTAssertEqual(MeetingPromptStateStore(defaults: scratch.defaults).load(now: now), state)
    }

    func test_store_dropsAnswersOlderThanADay() {
        let now = Date()
        let old = now.addingTimeInterval(-MeetingPromptStateStore.maxAge - 60)
        MeetingPromptStateStore(defaults: scratch.defaults).save(.init(
            dismissed: ["old": old, "new": now],
            notified: ["old": old]
        ))
        let loaded = MeetingPromptStateStore(defaults: scratch.defaults).load(now: now)
        XCTAssertEqual(Array(loaded.dismissed.keys), ["new"])
        XCTAssertTrue(loaded.notified.isEmpty)
    }

    func test_store_withoutDefaults_keepsNothing() {
        let store = MeetingPromptStateStore(defaults: nil)
        store.save(.init(dismissed: ["a": Date()]))
        XCTAssertEqual(store.load(), .init())
    }

    // MARK: - View model across a relaunch

    func test_dismissedPrompt_staysDismissedAfterRelaunch() {
        let evt = event()
        let first = vm()
        first._setStateForTesting(activeMeetingPrompt: evt)
        first.dismissMeetingPrompt()

        let relaunched = vm()
        relaunched.restoreMeetingPromptState()
        XCTAssertFalse(relaunched.meetingPromptEligible(evt, now: Date()))
        // Another event is untouched.
        XCTAssertTrue(relaunched.meetingPromptEligible(event(id: "evt-2"), now: Date()))
    }

    func test_promptActedOnThroughForm_staysDismissedAfterRelaunch() {
        let evt = event()
        vm().finalizeMeetingPromptAction(for: evt)

        let relaunched = vm()
        relaunched.restoreMeetingPromptState()
        XCTAssertFalse(relaunched.meetingPromptEligible(evt, now: Date()))
    }

    // MARK: - Memory key

    func test_memoryKey_isTheMeetingTitle_evenWhenNotesWereEdited() {
        let key = NewTimerFormView.meetingMemoryKey(
            event: event(title: "Design Review"),
            notes: "Design Review — went over the nav"
        )
        XCTAssertEqual(key, "Design Review")
    }

    func test_memoryKey_fallsBackToNotesForUntitledEvent() {
        XCTAssertEqual(NewTimerFormView.meetingMemoryKey(event: event(title: "  "), notes: "Sync"), "Sync")
        XCTAssertEqual(NewTimerFormView.meetingMemoryKey(event: nil, notes: "Sync"), "Sync")
    }
}
