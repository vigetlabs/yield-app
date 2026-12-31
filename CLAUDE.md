# Yield

macOS menu bar app that compares **logged hours** (Harvest) against **booked hours** (Forecast) for the current week. Shows remaining time per project and lets you start/stop Harvest timers directly from the menu bar.

## Tech Stack

- **Swift 5.9** / **SwiftUI** — macOS 14.0+, menu-bar-only app (`LSUIElement: true`)
- **XcodeGen** — project is defined in `project.yml`, generates `Yield.xcodeproj`
- **Sparkle** (Swift package) for updates, the one external dependency. Everything else is URLSession and native frameworks
- Three targets: the app (`Yield/`), the WidgetKit extension (`YieldWidget/`) and the tests (`YieldTests/`). `Shared/` is compiled into the app and the extension

## Build

```bash
xcodebuild -project Yield.xcodeproj -scheme Yield -configuration Debug build
```

The build needs `Secrets.xcconfig` (git-ignored; copy `Secrets.xcconfig.template`) for the Harvest and Google OAuth client IDs, and signs with the project's Developer ID. Without that certificate, add `CODE_SIGNING_ALLOWED=NO`, which is how the tests and CI build.

To run the tests, use the `/test` skill: it runs the same command as the release's test step.

To regenerate the Xcode project after changing `project.yml`:

```bash
xcodegen generate
```

## Architecture

The folders, and the files worth knowing first. Each folder holds more than is named here; list it before assuming something doesn't exist.

The view model and the new-timer form are each one type split across files as extensions. A stored property has to stay in the type's main file, and anything an extension file uses from another file can't be `private`; keep `private` on whatever is only used inside its own file.

```
Yield/
├── YieldApp.swift        # @main, AppState (the shared view model and services), AppDelegate
│                         # (launch, yield:// links, panel-open and wake observers)
├── Models/               # API response types (Harvest, Forecast, Google Calendar) and the
│                         # panel's own: ProjectStatus, ProjectGrouping, QuickPicks,
│                         # MeetingCountdown, ScheduleStrip, SubmittedDays, MenuBarDisplay
├── Services/
│   ├── APIClient.swift           # REST client: Bearer auth, error mapping, one retry on a 401
│   ├── HarvestService.swift, ForecastService.swift, GoogleCalendarService.swift
│   ├── OAuthService.swift        # Harvest sign-in (OAuth, loopback callback) and token refresh
│   ├── GoogleAuthService.swift   # Google Calendar sign-in (OAuth + PKCE)
│   ├── OAuthCallback.swift       # what both sign-ins share: the loopback server
│   │                             # (OAuthLoopbackServer) and the path and state checks
│   ├── KeychainHelper.swift      # where tokens live
│   ├── PanelUpdateGate.swift     # holds view updates while no window is visible
│   ├── WidgetPublisher.swift, NotchbarBridge.swift   # the readout, outside the panel
│   ├── *Store.swift              # persisted state: favorites, meeting history, mutes, task history
│   ├── DefaultsKey.swift         # every preference key
│   ├── RuntimeEnvironment.swift  # isRunningTests, and UserDefaults.yield
│   └── DateHelpers.swift, LogStore.swift, NetworkMonitor.swift, HarvestStatusService.swift, ...
├── Theme/                # YieldTheme.swift (themes, fonts, contrast, text size, motion stores),
│                         # DesignTokens.swift (colours, dimensions), YieldButtonStyles.swift
├── ViewModels/                   # one class, TimeComparisonViewModel, in six files:
│   ├── TimeComparisonViewModel.swift   # all its state and types, labels, week navigation
│   ├── ...+Refresh.swift               # soft and full refresh, other weeks, backoff
│   ├── ...+WeekData.swift              # Harvest + Forecast → what the panel shows (pure statics,
│   │                                   # and applyRefreshedData, which publishes them)
│   ├── ...+TimerActions.swift          # start, log, edit, delete, pause, resume, stop
│   ├── ...+MovingTime.swift            # idle detection and alert, moving time between entries
│   └── ...+Meetings.swift              # calendar cache, meeting prompts, post-meeting reminder
└── Views/
    ├── MenuBarContentView.swift   # the panel: which of list / form / settings / idle alert shows
    ├── MenuBarSubviews/           # header, footer, week-day bar, schedule strip, prompt bars
    ├── ProjectRowView.swift, ProjectRowHeader.swift, TaskEntryRowView.swift,
    │   ProgressBarViews.swift, TimerBannerView.swift
    ├── HoverRevealZone.swift      # the rows' and banner's hover-to-reveal actions, written once
    ├── NewTimerFormView.swift     # new timer, edit entry, idle move, timer move (one form), with
    │                              # +Pickers, +Actions and +Banners beside it; TimeInputView.swift
    ├── CalendarEventPickerView.swift
    ├── SettingsView.swift, SettingsCards/   # Account, Display, Tracking, Calendar, ...
    └── MenuPopupWindow.swift, NewTimerWindow.swift, IdleAlertWindow.swift   # windows of our own
Shared/                   # compiled into the app and the widget: WidgetSnapshot, WidgetCommand,
                          # WidgetViews (+ WidgetParts, WidgetCharts, WidgetControls),
                          # DurationFormatting, RunningClock, StatusMark, BudgetTone
YieldWidget/              # the WidgetKit extension's entry point and timeline provider
YieldTests/
scripts/                  # release.sh, install-local.sh, run-widget-dev.sh
```

## Key Behaviors

- **Auto-refresh**: a 30-second tick runs a soft refresh (today's Harvest entries + the running timers, two calls) and, once its cache is four minutes old, reloads today's calendar. A full Harvest + Forecast refresh runs at launch, on day or week rollover, when the panel opens (if the last one is more than 5 seconds old), on wake, after sign-in, after each of the user's own timer actions, when a soft refresh finds Harvest back after being down, and from Sync Now. Full refreshes run one at a time: a call made while one is fetching waits for the next. Failed soft refreshes back off (30s → 1m → 4m → 14m). A separate local ticker advances the running timer's display once a minute between refreshes
- **Closed panel**: a MenuBarExtra's panel stays alive when closed, so `PanelUpdateGate` (the view model's observation registrar) holds changes back from the views while no Yield window is visible and delivers them as one appears. Anything that shows the view model's figures without a window (the menu bar item, `WidgetPublisher`, `NotchbarBridge`) must read them inside `updateGate.readingLive { }`, or it stops updating while the panel is closed
- **Timer control**: start/stop/restart Harvest timers; creates new time entry if none exists for today
- **Project sorting**: alphabetical by client, then by project (`projectSortOrder`). Deliberately nothing about tracking or recency, so the list doesn't reshuffle between refreshes
- **Status thresholds**: ±10% of booked hours (min 0.5h) determines on-track/under/over
- **High contrast**: Settings → Display → Contrast (System follows macOS's Increase contrast; High/Standard override it). `ContrastStore` holds it; colour tokens swap to `YieldColors.HighContrast` (text ≥ 7:1, checked by `ContrastTests`) and font weights step up one. The widgets get the resolved value in the snapshot
- **Text size**: Settings → Display → Text size (Default / Large / Larger: 1.0×, 1.15×, 1.3×). `TextSizeStore` holds it; every font scales once at its source (`YieldTheme.sized`; SF Symbols via `YieldFonts.system(size:)`, never `.system(size:)` directly), text-holding dimensions and icon boxes via `YieldDimensions.sized`, and the panel widens (540 / 590 / 640). Not the menu bar item or the widgets
- **Status shapes**: while macOS's Differentiate without color is on (`DifferentiateWithoutColorStore`; no setting of Yield's own), status gets a shape beside its colour (`Shared/StatusMark.swift`): on pace ✓ circle, nearly booked ! triangle, over + diamond, paused/running a glyph circle. The widgets swap their dots for marks (told via the snapshot); the panel marks only "over" rows, and stripes (`OverStripes`) the over part of each project bar and of the drawer's day cells. Off, both look as they did
- **Reduce motion**: follows macOS's Reduce motion (`ReduceMotionStore`; no setting of Yield's own). Every animation that moves something (slides, drawers, bar fills, reorders, the panel's height) goes through `YieldMotion.layout(_:)`, which is no animation while it's on, so the change just happens. A transition that isn't a plain fade goes through `YieldMotion.transition(_:)`, and a content transition through `YieldMotion.contentTransition(_:)`. Hover fades (colour, not place) are exempt. `ReduceMotionTests` scans `Yield/`, `Shared/` and `YieldWidget/` and fails on a `withAnimation`, `.animation`, `.transition` or `.contentTransition` that skips them
- **VoiceOver**: each project row is one element read as a sentence ("Name, project 03. Timer running. 4 hours 25 minutes logged of 18 hours booked, 13 hours 35 minutes left"), and so is each entry. Hover-only controls (the reveal zones) are hidden from VoiceOver, and their actions are named actions on the row or entry. Figures are spoken as durations (`spokenDuration`/`spokenLeft`), never "4:25", which is read as a clock time. Hide conditionally with `AccessibilityHiddenWhen`, never `.accessibilityHidden(flag)`: `.accessibilityHidden(false)` un-hides everything inside. `PanelAccessibilityTests` reads the real tree back (`TEST_RUNNER_YIELD_ACCESSIBILITY_DUMP=path` writes it out)
- **Notchbar**: `NotchbarBridge` publishes the menu bar readout to Notchbar, a separate app that shows menu bar items hidden behind the notch. It writes `yield.json` (the readout, plus who the time is going to) to `~/Library/Application Support/Notchbar/items/` whenever the readout changes, and at least every 100 seconds so the file stays inside its 5-minute `ttl`; it removes the file on quit and when there's no readout. The file's `action` is `yield://open`, so clicking Notchbar's row shows the panel in `MenuPopupWindow` (the same `MenuBarPanelContent`, top centre of the screen under the pointer), since the menu bar item may not be drawn at all beside a notch. The file's `activity` tells Notchbar what's going on, beyond the readout: `ambient` while a timer runs, and a `goal` for ten minutes after today's hours pass the daily target (weekly ÷ 5). It never creates that folder: without Notchbar installed, Yield leaves nothing behind. No setting of Yield's own. `NotchbarBridgeTests` points `itemsFolder` at a scratch folder, never the real one
- **Sign-in**: Harvest by OAuth (`OAuthService`): the browser redirects to a loopback listener on port 14739, checked by path and a per-attempt `state` (`OAuthCallback`). One access token serves both Harvest and Forecast. Tokens are in the Keychain (`KeychainHelper`); the account IDs and the token's expiry are in UserDefaults. A token within 5 minutes of expiry is refreshed before use, a 401 from the API refreshes and retries once, and a refresh token the server refuses ends the sign-in. Google Calendar is a second, optional sign-in (`GoogleAuthService`, OAuth + PKCE) on the same port. An older personal-access-token setup still works (`authMode == .pat`): its token was migrated to the Keychain, and nothing in the UI creates one now
- **Preferences**: read and write `UserDefaults.yield`, never `UserDefaults.standard`. They are the same in the app; in a test run `.yield` is a scratch suite, because the tests are hosted in Yield.app and `.standard` there is the user's real preferences. Keys are in `DefaultsKey`. As a test host (`RuntimeEnvironment.isRunningTests`) the app also skips the refresh loop, Sparkle and the notification prompt

## Desktop Widgets

`YieldWidget/` is a WidgetKit extension (Timer: small; This Week: medium, large), embedded in the app. It is sandboxed and never calls Harvest or reads the Keychain:

- The app writes a `WidgetSnapshot` to the App Group container (`7G49Y875S8.com.yield`) whenever the widgets would look different (`Yield/Services/WidgetPublisher.swift`); the widgets only read it.
- Widget buttons write a `WidgetCommand` to the same container and post a Darwin notification; the app runs it through the panel's own view-model actions.
- The widgets' New Timer button opens `yield://new-timer` (`WidgetLink`); the app shows the new-timer form in `NewTimerWindow`, its own panel under the menu bar icon, because a MenuBarExtra can't be opened from code on macOS 27.
- Widgets show timing only (the timer, today's entries, the week) — nothing that depends on a connected calendar.
- `Shared/` is compiled into both targets: the snapshot, commands, the widget views (so `WidgetRenderTests` can render them), time formatting, and `RunningClock`.
- `RunningClock` is the one rule for when a running timer's minute turns over. The panel rows, the banner, the menu bar and the widgets all count from the view model's `runningClockStart`, so they always show the same minute. Don't give any of them its own clock.

To try a widget build: `scripts/run-widget-dev.sh`. Every build registers another Yield.app with LaunchServices, and with several registered the widget service picks one it can't launch and the widget drops out of the gallery; the script builds, unregisters every other copy (the installed one too, or the widget buttons resolve to it and fail), restarts the widget and app-action services and opens the build. `open /Applications/Yield.app` puts the installed copy back.

To run a change on this Mac without a release: `scripts/install-local.sh`. It archives the working tree, exports it signed with the Developer ID (so permissions carry over), replaces `/Applications/Yield.app`, restarts the widget, and relaunches it, keeping the old copy at `build/local/previous/`. No tests, version bump or notarizing, so the build is for this Mac only, and the next release replaces it.

## Release Process

The build/sign/notarize half of a release is a single script — don't hand-run its steps:

```bash
./scripts/release.sh 1.4.2      # preflight → test → bump → archive → export →
                                # sign → zip → notarize → staple → verify → Sparkle-sign
./scripts/release.sh --dry-run  # same machinery, no git writes, no notarize, no publish
```

It halts on the first failure (`set -euo pipefail`), the version bump is idempotent (safe to re-run after a mid-pipeline failure), and it gates on Gatekeeper accepting the build before you can publish. It prints the `edSignature` + `length` the appcast needs.

The `/release` skill wraps it and handles the judgment half: release notes, the `appcast.xml` entry, the tag, and the GitHub release (which auto-posts to Slack).

Invariants the script owns — **don't** reintroduce them by hand:

- **Zips must use `COPYFILE_DISABLE=1 ditto --norsrc`.** Without it, AppleDouble `._` files inside the Sparkle framework make Gatekeeper reject the app with "unsealed contents present in the root directory of an embedded framework" — even when notarization passes.
- **Sparkle is re-signed** under our Developer ID so the whole bundle traces to one identity.
- **`-derivedDataPath build/derived` is pinned** — it keeps stale global DerivedData from breaking the test step, and puts Sparkle's `sign_update` at a stable repo-relative path.
- **Tests run unsigned** (`CODE_SIGNING_ALLOWED=NO`) — they're pure logic, and signing only added a flaky keychain dependency to the first step of every release.

## APIs

- **Harvest** (`https://api.harvestapp.com/v2`): header `Harvest-Account-Id`
- **Forecast** (`https://api.forecastapp.com`): header `Forecast-Account-Id`
- Both use the same Bearer token: the Harvest OAuth access token (`https://id.getharvest.com` issues it and lists the accounts)
- **Google Calendar** (`https://www.googleapis.com/calendar/v3`): read-only, the primary calendar's events, with its own token
