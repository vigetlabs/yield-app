import Foundation

/// Single source of truth for every UserDefaults key the app reads or
/// writes. Centralizing prevents typo-driven phantom keys (we had a
/// historical split between `"harvestAccountId"` and
/// `"oauthHarvestAccountId"` that this enum makes obvious) and makes
/// it easier to audit what the app persists.
///
/// Keys are exposed as `static let` so `@AppStorage` and direct
/// `UserDefaults` calls can both reference the same constants.
enum DefaultsKey {
    // MARK: - Preferences (Settings panel)
    static let appearanceMode = "appearanceMode"
    /// Selected `YieldTheme` raw value. Read by `ThemeStore` at launch;
    /// `AppearanceMode` (light/dark) is a separate axis.
    static let uiTheme = "uiTheme"
    /// `ContrastMode` raw value. Read by `ContrastStore` at launch.
    static let contrastMode = "contrastMode"
    /// `TextSize` raw value. Read by `TextSizeStore` at launch.
    static let textSize = "textSize"
    static let menuBarLabelMode = "menuBarLabelMode"
    /// Selected `MenuBarStyle` raw value — which graphic the menu bar
    /// item draws. `menuBarLabelMode` (the text) is a separate axis.
    static let menuBarStyle = "menuBarStyle"
    /// `MeetingCountdownMode` raw value: whether the menu bar shows the
    /// next meeting beside the timer graphic, with or without titles.
    static let meetingCountdownMode = "meetingCountdownMode"
    /// How many characters of a meeting's title the menu bar countdown
    /// shows before cutting it with an ellipsis.
    static let meetingCountdownTitleLength = "meetingCountdownTitleLength"
    static let idleDetectionEnabled = "idleDetectionEnabled"
    static let idleMinutes = "idleMinutes"
    /// Whether externally-triggered timer starts/stops (e.g. from the
    /// Harvest browser extension) are announced via a system
    /// notification. Key name predates the move from a custom HUD to
    /// system notifications — kept so existing users' preference
    /// survives.
    static let timerChangeHUDEnabled = "timerChangeHUDEnabled"
    /// Weekly hours target. Default 40. Daily target is derived as
    /// `DateHelpers.dailyHours(fromWeekly:)`.
    static let weeklyHoursTarget = "weeklyHoursTarget"
    /// Whether meeting-start timer prompts (notification + panel bar)
    /// are shown. Only meaningful — and only surfaced in Settings —
    /// while Google Calendar is connected. Default on: connecting the
    /// calendar is the opt-in signal.
    static let meetingPromptsEnabled = "meetingPromptsEnabled"
    /// Whether post-meeting overage reminders (notification + panel
    /// bar when a calendar-started timer outlives its meeting) are
    /// shown. Like `meetingPromptsEnabled`: default on, only surfaced
    /// in Settings while Google Calendar is connected.
    static let postMeetingRemindersEnabled = "postMeetingRemindersEnabled"

    // MARK: - User data
    /// The running timer's link to the calendar event it was started
    /// from (JSON). See `MeetingTimerLinkStore`.
    static let meetingTimerLink = "meetingTimerLink"
    /// Meeting-start prompts already dismissed or notified, with when
    /// (JSON), so a relaunch doesn't bring them back. See
    /// `MeetingPromptStateStore`.
    static let meetingPromptState = "meetingPromptState"
    static let favorites = "favorites"
    /// Cap-bounded `[normalizedTitle: (projectId, taskId, lastUsedAt)]`
    /// map used to pre-fill the new-timer form when a calendar event
    /// title matches a previous time entry's notes. See
    /// `MeetingHistoryStore`.
    static let meetingHistory = "meetingHistory"
    /// Cap-bounded per-project task usage scores (recency-weighted
    /// frequency) powering the implicit "soft favorite" task pre-fill in
    /// the new-timer form. See `ProjectTaskHistoryStore`.
    static let projectTaskHistory = "projectTaskHistory"
    /// Normalized meeting titles the user has permanently muted from
    /// meeting-start timer prompts ("Don't prompt for meetings like
    /// this"). See `MutedMeetingsStore`; managed from the Calendar
    /// settings card.
    static let mutedMeetingTitles = "mutedMeetingTitles"
    /// Cached Forecast project id for the global "Time Off" project,
    /// so the first refresh after relaunch doesn't pay for a second
    /// lookup. See TimeComparisonViewModel.
    static let forecastTimeOffProjectId = "forecastTimeOffProjectId"
    /// Where macOS opened the menu bar panel relative to the menu bar
    /// icon (JSON), so the new-timer window can open in the same spot.
    /// See `MenuBarPanelPlacement`.
    static let menuBarPanelPlacement = "menuBarPanelPlacement"

    // MARK: - OAuth tokens (current sign-in path)
    enum OAuth {
        static let tokenExpiresAt = "oauthTokenExpiresAt"
        static let harvestAccountId = "oauthHarvestAccountId"
        static let forecastAccountId = "oauthForecastAccountId"
        static let userName = "oauthUserName"
    }

    // MARK: - Google Calendar OAuth (separate provider)
    /// Google Calendar uses its own OAuth client and tokens. The
    /// access/refresh tokens themselves live in the Keychain under
    /// `googleAccessToken`/`googleRefreshToken`; only the expiry stamp
    /// and user-facing identity (email) live in UserDefaults.
    enum GoogleCalendar {
        static let tokenExpiresAt = "googleCalendarTokenExpiresAt"
        static let userEmail      = "googleCalendarUserEmail"
    }

    // MARK: - Legacy PAT-based credentials
    /// Personal-access-token credentials from before the OAuth flow.
    /// Read at startup as a fallback when no OAuth tokens are present.
    ///
    /// The `harvestToken` key was historically stored here in
    /// plist-readable UserDefaults. `TimeComparisonViewModel.init()`
    /// now migrates any value found to the Keychain under
    /// `"legacyHarvestToken"` on first launch after that change, and
    /// `TimeComparisonViewModel.legacyHarvestToken()` is the
    /// authoritative read (Keychain first, this key as a fallback for
    /// pre-migration state). The account-id keys here are not
    /// sensitive and continue to live in UserDefaults.
    enum Legacy {
        static let harvestToken = "harvestToken"
        static let harvestAccountId = "harvestAccountId"
        static let forecastAccountId = "forecastAccountId"
    }
}
