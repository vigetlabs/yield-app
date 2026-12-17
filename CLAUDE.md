# Yield

macOS menu bar app that compares **logged hours** (Harvest) against **booked hours** (Forecast) for the current week. Shows remaining time per project and lets you start/stop Harvest timers directly from the menu bar.

## Tech Stack

- **Swift 5.9** / **SwiftUI** — macOS 14.0+, menu-bar-only app (`LSUIElement: true`)
- **XcodeGen** — project is defined in `project.yml`, generates `Yield.xcodeproj`
- No external dependencies — uses URLSession and native frameworks only

## Build

```bash
xcodebuild -project Yield.xcodeproj -scheme Yield -configuration Debug build
```

To regenerate the Xcode project after changing `project.yml`:

```bash
xcodegen generate
```

## Architecture

```
Yield/
├── YieldApp.swift              # @main entry, MenuBarExtra with leaf icon
├── Models/
│   ├── ProjectStatus.swift     # Per-project state (logged, booked, tracking, status)
│   ├── HarvestModels.swift     # Harvest API response types
│   └── ForecastModels.swift    # Forecast API response types
├── Services/
│   ├── APIClient.swift         # Generic REST client (Bearer auth, snake_case decoding)
│   ├── HarvestService.swift    # Harvest API (time entries, timers, tasks)
│   ├── ForecastService.swift   # Forecast API (assignments, projects, people)
│   └── DateHelpers.swift       # Week bounds, weekday counting, date formatting
├── ViewModels/
│   └── TimeComparisonViewModel.swift  # Core logic: fetch, merge, sort, timer management
└── Views/
    ├── MenuBarContentView.swift  # Main dropdown: project list, totals, refresh/settings/quit
    ├── ProjectRowView.swift      # Single project row with status indicator and timer toggle
    └── SettingsView.swift        # API credential entry (token, Harvest ID, Forecast ID)
```

## Key Behaviors

- **Auto-refresh**: soft refresh (today's Harvest entries + the running timer, two calls) every 30 seconds; full Harvest + Forecast refresh only at launch, on day rollover, and after the user's own timer actions. A separate local ticker advances the running timer's display once a minute between refreshes
- **Closed panel**: a MenuBarExtra's panel stays alive when closed, so `PanelUpdateGate` (the view model's observation registrar) holds changes back from the views while no Yield window is visible and delivers them as one appears. Anything that shows the view model's figures without a window (the menu bar item, `WidgetPublisher`, `NotchbarBridge`) must read them inside `updateGate.readingLive { }`, or it stops updating while the panel is closed
- **Timer control**: start/stop/restart Harvest timers; creates new time entry if none exists for today
- **Project sorting**: tracking projects first → most recently tracked → alphabetical
- **Status thresholds**: ±10% of booked hours (min 0.5h) determines on-track/under/over
- **High contrast**: Settings → Display → Contrast (System follows macOS's Increase contrast; High/Standard override it). `ContrastStore` holds it; colour tokens swap to `YieldColors.HighContrast` (text ≥ 7:1, checked by `ContrastTests`) and font weights step up one. The widgets get the resolved value in the snapshot
- **Text size**: Settings → Display → Text size (Default / Large / Larger: 1.0×, 1.15×, 1.3×). `TextSizeStore` holds it; every font scales once at its source (`YieldTheme.sized`; SF Symbols via `YieldFonts.system(size:)`, never `.system(size:)` directly), text-holding dimensions and icon boxes via `YieldDimensions.sized`, and the panel widens (540 / 590 / 640). Not the menu bar item or the widgets
- **Status shapes**: while macOS's Differentiate without color is on (`DifferentiateWithoutColorStore`; no setting of Yield's own), status gets a shape beside its colour (`Shared/StatusMark.swift`): on pace ✓ circle, nearly booked ! triangle, over + diamond, paused/running a glyph circle. The widgets swap their dots for marks (told via the snapshot); the panel marks only "over" rows, and stripes (`OverStripes`) the over part of each project bar and of the drawer's day cells. Off, both look as they did
- **Reduce motion**: follows macOS's Reduce motion (`ReduceMotionStore`; no setting of Yield's own). Every animation that moves something (slides, drawers, bar fills, reorders, the panel's height) goes through `YieldMotion.layout(_:)`, which is no animation while it's on, so the change just happens. Hover fades (colour, not place) are exempt. `ReduceMotionTests` scans the source and fails on a `withAnimation`/`.animation` that skips it
- **VoiceOver**: each project row is one element read as a sentence ("Name, project 03. Timer running. 4 hours 25 minutes logged of 18 hours booked, 13 hours 35 minutes left"), and so is each entry. Hover-only controls (the reveal zones) are hidden from VoiceOver, and their actions are named actions on the row or entry. Figures are spoken as durations (`spokenDuration`/`spokenLeft`), never "4:25", which is read as a clock time. Hide conditionally with `AccessibilityHiddenWhen`, never `.accessibilityHidden(flag)`: `.accessibilityHidden(false)` un-hides everything inside. `PanelAccessibilityTests` reads the real tree back (`TEST_RUNNER_YIELD_ACCESSIBILITY_DUMP=path` writes it out)
- **Notchbar**: `NotchbarBridge` publishes the menu bar readout to Notchbar, a separate app that shows menu bar items hidden behind the notch. It writes `yield.json` (the readout, plus who the time is going to) to `~/Library/Application Support/Notchbar/items/` whenever the readout changes, and at least every 100 seconds so the file stays inside its 5-minute `ttl`; it removes the file on quit and when there's no readout. The file's `action` is `yield://open`, so clicking Notchbar's row shows the panel in `MenuPopupWindow` (the same `MenuBarPanelContent`, top centre of the screen under the pointer), since the menu bar item may not be drawn at all beside a notch. The file's `activity` tells Notchbar what's going on, beyond the readout: `ambient` while a timer runs, and a `goal` for ten minutes after today's hours pass the daily target (weekly ÷ 5). It never creates that folder: without Notchbar installed, Yield leaves nothing behind. No setting of Yield's own. `NotchbarBridgeTests` points `itemsFolder` at a scratch folder, never the real one
- **Credentials**: stored in UserDefaults (`harvestToken`, `harvestAccountId`, `forecastAccountId`); single Harvest PAT is shared with Forecast API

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
- Both use the same Bearer token (Harvest personal access token)
