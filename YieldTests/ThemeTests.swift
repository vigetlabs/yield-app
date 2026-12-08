import AppKit
import SwiftUI
import XCTest
@testable import Yield

/// `YieldTheme` / `ThemeStore` behavior: the default, persistence, and
/// that the two looks actually differ where they claim to.
@MainActor
final class ThemeTests: XCTestCase {

    private var original: YieldTheme!

    override func setUp() {
        super.setUp()
        original = ThemeStore.shared.theme
    }

    override func tearDown() {
        // The test host shares the real app's UserDefaults domain —
        // never leave the user's choice changed.
        ThemeStore.shared.select(original)
        super.tearDown()
    }

    func test_defaultIsEditorial() {
        XCTAssertEqual(YieldTheme.default, .editorial)
    }

    func test_selectPersistsAndUpdatesLiveValue() {
        ThemeStore.shared.select(.system)
        XCTAssertEqual(ThemeStore.shared.theme, .system)
        XCTAssertEqual(UserDefaults.standard.string(forKey: DefaultsKey.uiTheme), "system")

        ThemeStore.shared.select(.editorial)
        XCTAssertEqual(ThemeStore.shared.theme, .editorial)
        XCTAssertEqual(UserDefaults.standard.string(forKey: DefaultsKey.uiTheme), "editorial")
    }

    /// The tokens are `static var`s — confirm they actually follow the
    /// store rather than caching the first value they saw. Direction is
    /// deliberately not asserted: the invariant is "follows", not
    /// "bigger".
    func test_tokensFollowTheActiveTheme() {
        ThemeStore.shared.select(.editorial)
        let editorialRow = YieldDimensions.projectRowHeight
        let editorialCard = YieldRadius.card
        let editorialBar = YieldDimensions.progressBarWidth

        ThemeStore.shared.select(.system)
        XCTAssertNotEqual(YieldDimensions.projectRowHeight, editorialRow)
        XCTAssertNotEqual(YieldRadius.card, editorialCard)
        XCTAssertNotEqual(YieldDimensions.progressBarWidth, editorialBar)

        ThemeStore.shared.select(.editorial)
        XCTAssertEqual(YieldDimensions.projectRowHeight, editorialRow)
    }

    /// The kit's styling is gated on one flag; pin which theme owns it.
    /// (The layout itself — grouped list, day bars, timer bar, chart —
    /// is the same in both.)
    func test_onlySystemUsesKitStyle() {
        XCTAssertFalse(YieldTheme.editorial.usesKitStyle)
        XCTAssertTrue(YieldTheme.system.usesKitStyle)
    }

    /// The System theme's whole point is dropping the serif; make sure
    /// no AppKit site can still hand one back.
    func test_systemThemeUsesNoBundledFonts() {
        ThemeStore.shared.select(.system)
        for size: CGFloat in [10, 12, 14] {
            XCTAssertFalse(YieldFonts.nsTitle(size).fontName.contains("Newsreader"))
            XCTAssertFalse(YieldFonts.nsLabel(size, weight: .semibold).fontName.contains("DMSans"))
        }
    }

    func test_editorialThemeKeepsBundledFonts() {
        ThemeStore.shared.select(.editorial)
        XCTAssertEqual(YieldFonts.nsTitle(12).fontName, "Newsreader-Regular")
        XCTAssertEqual(YieldFonts.nsLabel(10, weight: .semibold).fontName, "DMSans-SemiBold")
    }
}

/// Renders the project list in each theme to PNG so the two looks can
/// be compared side by side. Opt-in: set `YIELD_SNAPSHOT_DIR` to an
/// output directory (via `TEST_RUNNER_YIELD_SNAPSHOT_DIR` on
/// `xcodebuild test`); otherwise this skips, so the normal suite stays
/// fast and file-free.
@MainActor
final class ThemeSnapshotTests: XCTestCase {

    /// Renders every panel surface in both themes, Editorial first, to
    /// `YIELD_SNAPSHOT_DIR` as `<surface>-<theme>-<appearance>.png`, for
    /// comparing the two looks side by side. Set
    /// `YIELD_SNAPSHOT_CONTRAST=high` to render them in high contrast,
    /// `YIELD_SNAPSHOT_TEXT_SIZE` to `large` or `larger`, and
    /// `YIELD_SNAPSHOT_DIFFERENTIATE=1` for status shapes.
    func test_renderThemes() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let dir = environment["YIELD_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set YIELD_SNAPSHOT_DIR to write theme snapshots")
        }
        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let original = ThemeStore.shared.theme
        let originalContrast = ContrastStore.shared.mode
        let originalTextSize = TextSizeStore.shared.size
        ContrastStore.shared.select(environment["YIELD_SNAPSHOT_CONTRAST"] == "high" ? .high : .standard)
        TextSizeStore.shared.select(environment["YIELD_SNAPSHOT_TEXT_SIZE"].flatMap(TextSize.init) ?? .standard)
        DifferentiateWithoutColorStore.shared.force(environment["YIELD_SNAPSHOT_DIFFERENTIATE"] == "1")
        defer {
            DifferentiateWithoutColorStore.shared.force(nil)
            ThemeStore.shared.select(original)
            ContrastStore.shared.select(originalContrast)
            TextSizeStore.shared.select(originalTextSize)
            NSApp.appearance = nil
        }

        let appearances: [(NSAppearance.Name, ColorScheme, String)] = [(.darkAqua, .dark, "dark"), (.aqua, .light, "light")]

        let chartVM = Self.makeChartViewModel()

        let bannerVM = Self.makeBannerViewModel()

        // Every surface in both themes: the layout is shared, so the
        // two are compared side by side.
        for theme in [YieldTheme.editorial, .system] {
            ThemeStore.shared.select(theme)
            let t = theme.rawValue
            // The list as the panel composes it — section
            // headers over grouped rows — all real views.
            let statuses = Self.groupedFixtures.sorted(by: TimeComparisonViewModel.projectSortOrder)
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                let list = VStack(spacing: 0) {
                    ForEach(ProjectGrouping.grouped(statuses)) { group in
                        ClientSectionHeader(client: group.client)
                        ForEach(group.projects) { project in
                            ProjectRowView(project: project, effectiveLoggedHours: project.loggedHours, visibleEntries: [])
                                .separatorInset(project.id != group.projects.last?.id)
                        }
                    }
                }
                .frame(width: YieldDimensions.panelWidth)
                .background(YieldColors.background)
                .environment(\.colorScheme, scheme)
                try Self.write(list, to: outDir.appendingPathComponent("grouped-\(t)-\(suffix).png"))
            }

            // The chart, then the calendar bars.
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                try Self.write(Self.chart(chartVM).environment(\.colorScheme, scheme),
                               to: outDir.appendingPathComponent("chart-\(t)-\(suffix).png"))
            }
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                try Self.write(Self.bars(chartVM).environment(\.colorScheme, scheme),
                               to: outDir.appendingPathComponent("bars-\(t)-\(suffix).png"))
            }
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                try Self.write(Self.banner(bannerVM).environment(\.colorScheme, scheme),
                               to: outDir.appendingPathComponent("banner-\(t)-\(suffix).png"))
            }
            // The bar with nothing running, above the running one, so the
            // two can be compared for height and alignment.
            let idleVM = Self.makeIdleViewModel()
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                let pair = VStack(spacing: 0) {
                    TimerBannerView(viewModel: idleVM)
                    TimerBannerView(viewModel: bannerVM)
                }
                .frame(width: YieldDimensions.panelWidth)
                .background(YieldColors.background)
                .environment(\.colorScheme, scheme)
                try Self.write(pair, to: outDir.appendingPathComponent("banner-idle-\(t)-\(suffix).png"))
            }
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                try Self.write(Self.header(bannerVM).environment(\.colorScheme, scheme),
                               to: outDir.appendingPathComponent("header-\(t)-\(suffix).png"))
            }
            // Last, so nothing above it changes order.
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                let footer = MenuBarFooterView(viewModel: bannerVM, onOpenSettings: {})
                    .frame(width: YieldDimensions.panelWidth)
                    .background(YieldColors.background)
                    .environment(\.colorScheme, scheme)
                try Self.write(footer, to: outDir.appendingPathComponent("footer-\(t)-\(suffix).png"))
            }
            // Drawer entries, which no other render opens: one running now,
            // one finished earlier today, one from an earlier day.
            let today = DateHelpers.dateFormatter.string(from: Date())
            let weekStart = DateHelpers.currentWeekBounds().start
            let monday = DateHelpers.weekDays(starting: weekStart)[0].str
            let lastMonday = DateHelpers.weekDays(
                starting: Calendar.current.date(byAdding: .day, value: -7, to: weekStart)!
            )[0].str
            let drawerEntries = [
                TimeEntryInfo(id: 11, harvestProjectId: 1, taskId: 100, taskName: "FED", hours: 1.17, date: today,
                              isRunning: true, notes: "Homepage hero + nav", timerStartedAt: Date()),
                TimeEntryInfo(id: 12, harvestProjectId: 1, taskId: 101, taskName: "Design review", hours: 0.75, date: today,
                              isRunning: false, notes: "Round two comps", timerStartedAt: nil),
                // On a Monday, last week's: the drawer still says "Mon",
                // which the stack's day strip below relies on.
                TimeEntryInfo(id: 13, harvestProjectId: 1, taskId: 102, taskName: "Project management", hours: 2.5,
                              date: monday == today ? lastMonday : monday, isRunning: false, notes: nil, timerStartedAt: nil),
            ]
            let drawerProject = ProjectStatus(
                id: "drawer", clientName: "GEICO [GCO]", projectName: "Development Extension", projectCode: "03",
                bookedHours: 18, loggedHours: 4.42, todayHours: 1.92, isTracking: true, harvestProjectId: 1,
                todayEntryId: 11, lastTaskId: 100, timeEntries: drawerEntries, forecastNotes: nil
            )
            let nextProject = Self.groupedFixtures.first { !$0.isTracking } ?? Self.groupedFixtures[0]
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                // The real row, opened, with a closed row after it — so the
                // render shows how the drawer attaches and where it ends.
                let drawer = VStack(spacing: 0) {
                    ProjectRowView(
                        project: drawerProject, effectiveLoggedHours: drawerProject.loggedHours,
                        visibleEntries: drawerEntries, startsExpanded: true
                    )
                    ProjectRowView(
                        project: nextProject, effectiveLoggedHours: nextProject.loggedHours, visibleEntries: []
                    )
                }
                .frame(width: YieldDimensions.panelWidth)
                .background(YieldColors.background)
                .environment(\.colorScheme, scheme)
                try Self.write(drawer, to: outDir.appendingPathComponent("drawer-\(t)-\(suffix).png"))
            }

            // The top of the panel as one piece — header, a meeting prompt,
            // the timer bar, a client band, an open project — to judge how
            // the bands sit against one another rather than one at a time.
            let stackEvent = CalendarEvent(
                id: "evt-stack", summary: "Design review — BOATUS",
                start: Date().addingTimeInterval(-6 * 60), end: Date().addingTimeInterval(24 * 60)
            )
            // The header's day strip tells the same story as the drawer
            // below it, whatever day this runs: a Wednesday, with Monday's
            // 2:30 inside Monday's total and today's total the drawer's
            // 1:55. (The drawer only says "Mon" and "Today", so it agrees.)
            // Its timer bar names the drawer's project, which holds the
            // running entry.
            let stackVM = Self.makeBannerViewModel(projectName: drawerProject.projectName)
            let stackWeek = DateHelpers.weekDays(starting: DateHelpers.currentWeekBounds().start)
            let stackHours: [Double] = [7.33, 6.83, 1.92, 0, 0, 0, 0]
            let stackBooked: [Double] = [8, 8, 8, 7, 5, 0, 0]
            stackVM._setStateForTesting(dailyHours: stackWeek.enumerated().map { i, day in
                .init(id: day.str, dayLabel: DateHelpers.weekdayLabels[i], hours: stackHours[i],
                      isToday: i == 2, isLocked: false, bookedHours: stackBooked[i])
            })
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                let stack = VStack(spacing: 0) {
                    MenuBarHeaderView(viewModel: stackVM, onToggleNewTimerForm: {})
                    MeetingPromptBarView(viewModel: stackVM, event: stackEvent, onStartTimer: {})
                    TimerBannerView(viewModel: stackVM)
                    ClientSectionHeader(client: "GEICO [GCO]")
                    ProjectRowView(
                        project: drawerProject, effectiveLoggedHours: drawerProject.loggedHours,
                        visibleEntries: drawerEntries, startsExpanded: true
                    )
                    .separatorInset(true)
                    ProjectRowView(
                        project: nextProject, effectiveLoggedHours: nextProject.loggedHours, visibleEntries: []
                    )
                }
                .frame(width: YieldDimensions.panelWidth)
                .background(YieldColors.background)
                .environment(\.colorScheme, scheme)
                try Self.write(stack, to: outDir.appendingPathComponent("stack-\(t)-\(suffix).png"))
            }

            // The views no other render covers, for auditing: the new-timer form, a future week's rows, time off,
            // the inline confirmation and the calendar picker.
            let lookAhead = Self.groupedFixtures.filter { $0.isForecasted }.prefix(3)
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                func shot<V: View>(_ name: String, _ view: V) throws {
                    try Self.write(
                        view.frame(width: YieldDimensions.panelWidth)
                            .background(YieldColors.background)
                            .environment(\.colorScheme, scheme),
                        to: outDir.appendingPathComponent("audit-\(name)-\(t)-\(suffix).png")
                    )
                }
                try shot("form", NewTimerFormView(viewModel: bannerVM, onDismiss: {}))
                try shot("lookahead", VStack(spacing: 0) {
                    TimeOffRowView(block: .init(totalHours: 12, dayLabels: ["Thu", "Fri"], fullDayLabels: ["Fri"]))
                    ForEach(ProjectGrouping.grouped(Array(lookAhead))) { group in
                        ClientSectionHeader(client: group.client)
                        ForEach(group.projects) { project in
                            LookAheadRowView(project: project, insetRule: project.id != group.projects.last?.id)
                        }
                    }
                })
                try shot("confirm", InlineConfirmationRow(
                    message: "Delete this entry?", confirmLabel: "Delete", onCancel: {}, onConfirm: {}
                ).padding(12))
                try shot("calendar", CalendarEventPickerView(viewModel: bannerVM, onSelect: { _ in }, onStartTimer: { _ in }, onCancel: {}))
            }
        }

        // Settings, both themes. The cards are rendered outside their
        // scroll view; AppKit-backed controls (switches, pop-up menus)
        // don't draw in an ImageRenderer, so their slots come out empty.
        for theme in [YieldTheme.editorial, .system] {
            ThemeStore.shared.select(theme)
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                let settings = VStack(alignment: .leading, spacing: 0) {
                    SettingsHeader(onDismiss: {})
                    SettingsCardStack(
                        oAuthService: AppState.shared.oAuthService, onDismiss: {},
                        allProjects: [], isLoadingProjects: false
                    )
                }
                .frame(width: YieldDimensions.panelWidth)
                .background(YieldColors.background)
                .environment(\.colorScheme, scheme)
                try Self.write(settings, to: outDir.appendingPathComponent("settings-\(theme.rawValue)-\(suffix).png"))
            }
        }
        ThemeStore.shared.select(.system)

        // The banner's awkward case: a long task, long notes and a long
        // project name — to see what truncates and what doesn't.
        let longVM = Self.makeBannerViewModel()
        if let p = longVM.projectStatuses.first {
            let entries = p.timeEntries.map {
                TimeEntryInfo(id: $0.id, harvestProjectId: $0.harvestProjectId, taskId: $0.taskId,
                              taskName: "Front-End Development & QA", hours: $0.hours, date: $0.date,
                              isRunning: $0.isRunning,
                              notes: "Homepage hero, global navigation, footer and the campaign landing template",
                              timerStartedAt: $0.timerStartedAt)
            }
            longVM._setStateForTesting(projectStatuses: [ProjectStatus(
                id: p.id, clientName: "Government Employees Insurance Company",
                projectName: "BOATUS.com Website Redesign and Replatform, Phase Two", projectCode: "04",
                bookedHours: 8, loggedHours: 9.5, todayHours: p.todayHours, isTracking: p.isTracking,
                harvestProjectId: p.harvestProjectId, todayEntryId: p.todayEntryId, lastTaskId: p.lastTaskId,
                timeEntries: entries, forecastNotes: p.forecastNotes
            )])
        }
        for (appearance, scheme, suffix) in appearances {
            NSApp.appearance = NSAppearance(named: appearance)
            try Self.write(Self.banner(longVM).environment(\.colorScheme, scheme),
                           to: outDir.appendingPathComponent("banner-long-system-\(suffix).png"))
        }

        // A failed load: the warning banner over existing data, and
        // its "Try again".
        let warnVM = Self.makeBannerViewModel()
        warnVM._setStateForTesting(serviceErrors: [.init(service: .harvest, message: "Network error")])
        for theme in [YieldTheme.editorial, .system] {
            ThemeStore.shared.select(theme)
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                let banner = ServiceWarningBanner(viewModel: warnVM)
                    .frame(width: YieldDimensions.panelWidth)
                    .background(YieldColors.background)
                    .environment(\.colorScheme, scheme)
                try Self.write(banner, to: outDir.appendingPathComponent("warning-\(theme.rawValue)-\(suffix).png"))
            }
        }
        ThemeStore.shared.select(.system)

        // A timer tied to a calendar event: mid-meeting, past its end,
        // and with a long task and title to see what gives way.
        func meetingLink(endsIn minutes: Double, title: String) -> TimeComparisonViewModel.CalendarSourcedTimer {
            let end = Date().addingTimeInterval(minutes * 60)
            return .init(eventId: "evt", eventTitle: title, eventStart: end.addingTimeInterval(-30 * 60),
                         eventEnd: end, projectId: 1, taskId: 100, entryId: 1)
        }
        let duringVM = Self.makeBannerViewModel()
        duringVM._setStateForTesting(calendarSourcedTimer: meetingLink(endsIn: 18, title: "Design review"))
        let endedVM = Self.makeBannerViewModel()
        endedVM._setStateForTesting(calendarSourcedTimer: meetingLink(endsIn: -12, title: "Design review"))
        longVM._setStateForTesting(calendarSourcedTimer: meetingLink(endsIn: 18, title: "Design review"))
        for (appearance, scheme, suffix) in appearances {
            NSApp.appearance = NSAppearance(named: appearance)
            let trio = VStack(spacing: 0) {
                TimerBannerView(viewModel: duringVM)
                TimerBannerView(viewModel: endedVM)
                TimerBannerView(viewModel: longVM)
            }
            .frame(width: YieldDimensions.panelWidth)
            .background(YieldColors.background)
            .environment(\.colorScheme, scheme)
            try Self.write(trio, to: outDir.appendingPathComponent("banner-meeting-system-\(suffix).png"))
        }

        // A selected day's meetings, hanging from its tab: today (with
        // the now-line, wherever the clock puts it), the week's first
        // day with a meeting inside a longer block, and an empty day.
        let calendar = Calendar.current
        func meeting(_ title: String, on day: Date, _ start: Double, _ end: Double) -> CalendarEvent {
            let midnight = calendar.startOfDay(for: day)
            return CalendarEvent(id: "\(title)-\(start)", summary: title,
                                 start: midnight.addingTimeInterval(start * 3600),
                                 end: midnight.addingTimeInterval(end * 3600))
        }
        func ordinary(on day: Date) -> [CalendarEvent] {
            [
                meeting("BD/PL/UI Check-In", on: day, 9, 9.5), meeting("Platform/Dev Check-In", on: day, 10, 10.5),
                meeting("1:1 Kelly", on: day, 11, 11.5), meeting("Weekly Connect", on: day, 11.5, 12),
                meeting("SEO sync", on: day, 12, 12.42), meeting("Design review", on: day, 14, 15),
            ]
        }
        let dayIds = bannerVM.displayedDailyHours.map(\.id)
        let todayId = DateHelpers.dateFormatter.string(from: Date())
        let firstId = dayIds.first ?? todayId
        let emptyId = dayIds.last ?? todayId
        let firstDay = DateHelpers.dateFormatter.date(from: firstId) ?? Date()
        let nested = [meeting("Focus time", on: firstDay, 7.5, 8.83), meeting("Standup", on: firstDay, 8, 8.25)]
            + ordinary(on: firstDay) + [meeting("Lunch & learn", on: firstDay, 12, 13)]
        let stripVMs = [todayId, firstId, emptyId].map { selected -> TimeComparisonViewModel in
            let vm = Self.makeBannerViewModel()
            vm._setStateForTesting(
                cachedCalendarEvents: ordinary(on: Date()), dayFilter: selected,
                otherDayCalendarEvents: selected == todayId ? [:] : [firstId: nested, emptyId: []]
            )
            return vm
        }
        for theme in [YieldTheme.editorial, .system] {
            ThemeStore.shared.select(theme)
            for (appearance, scheme, suffix) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                let stack = VStack(spacing: 0) {
                    ForEach(Array(stripVMs.enumerated()), id: \.offset) { _, vm in
                        MenuBarHeaderView(viewModel: vm, onToggleNewTimerForm: {}, onOpenCalendarTimerForm: {})
                    }
                    // The panel alone at a fixed 10:15, mid-meeting:
                    // the header's own follows the real clock, which
                    // may be outside the strip's hours.
                    ScheduleStripView(strip: ScheduleStrip(
                        events: ordinary(on: Date()), day: Date(),
                        now: calendar.startOfDay(for: Date()).addingTimeInterval(10.25 * 3600)
                    ))
                    .padding(12)
                    TimerBannerView(viewModel: bannerVM)
                }
                .frame(width: YieldDimensions.panelWidth)
                .background(YieldColors.background)
                .environment(\.colorScheme, scheme)
                try Self.write(stack, to: outDir.appendingPathComponent("strip-\(theme.rawValue)-\(suffix).png"))
            }
        }
        ThemeStore.shared.select(.system)
    }

    /// The two calendar bars that sit above the timer banner: a meeting
    /// that started six minutes ago, and a meeting timer running twelve
    /// minutes past its end.
    private static func bars(_ vm: TimeComparisonViewModel) -> some View {
        let now = Date()
        let event = CalendarEvent(
            id: "evt-prompt", summary: "Design review — BOATUS",
            start: now.addingTimeInterval(-6 * 60), end: now.addingTimeInterval(24 * 60)
        )
        let reminder = TimeComparisonViewModel.CalendarSourcedTimer(
            eventId: "evt-reminder", eventTitle: "Weekly planning",
            eventStart: now.addingTimeInterval(-50 * 60), eventEnd: now.addingTimeInterval(-12 * 60),
            projectId: 1, taskId: 100
        )
        return VStack(spacing: 0) {
            MeetingPromptBarView(viewModel: vm, event: event, onStartTimer: {})
            PostMeetingReminderBarView(viewModel: vm, reminder: reminder, onMoveTime: {})
        }
        .frame(width: YieldDimensions.panelWidth)
        .background(YieldColors.background)
    }

    /// The panel header: week nav, title, tabs, + Timer. Rendered on
    /// the current week so the tab toggle and the timer button show.
    private static func header(_ vm: TimeComparisonViewModel) -> some View {
        MenuBarHeaderView(viewModel: vm, onToggleNewTimerForm: {})
            .frame(width: YieldDimensions.panelWidth)
            .background(YieldColors.background)
    }

    /// The timer banner with a running timer: task, client — project,
    /// a note, and 1h10m on the clock.
    private static func banner(_ vm: TimeComparisonViewModel) -> some View {
        TimerBannerView(viewModel: vm)
            .frame(width: YieldDimensions.panelWidth)
            .background(YieldColors.background)
    }

    /// A view model with time logged today and nothing running.
    static func makeIdleViewModel() -> TimeComparisonViewModel {
        let vm = TimeComparisonViewModel()
        let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3 * 3600))
        let entry = HarvestTimeEntry(
            id: 2, hours: 3.7, spentDate: DateHelpers.dateFormatter.string(from: Date()), isRunning: false,
            updatedAt: stamp, notes: "Homepage hero + nav", isLocked: nil, approvalStatus: nil,
            timerStartedAt: nil,
            project: HarvestProjectRef(id: 1, name: "BOATUS.com Website Redesign", code: nil),
            client: HarvestClientRef(id: 1, name: "GEICO [GCO]"),
            task: nil,
            taskAssignment: HarvestTaskAssignmentRef(id: 901, task: HarvestTaskRef(id: 100, name: "FED"))
        )
        vm.applyRefreshedData(entries: [entry], bookedByForecastProject: [:], projectMap: [:],
                              clientMap: [:], timeOffBlock: nil, notesByForecastProject: [:])
        return vm
    }

    /// A view model with one timer running on today's entry.
    static func makeBannerViewModel(projectName: String = "BOATUS.com Website Redesign") -> TimeComparisonViewModel {
        let vm = TimeComparisonViewModel()
        let startedAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-70 * 60))
        let entry = HarvestTimeEntry(
            id: 1, hours: 1.17, spentDate: DateHelpers.dateFormatter.string(from: Date()), isRunning: true,
            updatedAt: startedAt, notes: "Homepage hero + nav", isLocked: nil, approvalStatus: nil,
            timerStartedAt: startedAt,
            project: HarvestProjectRef(id: 1, name: projectName, code: nil),
            client: HarvestClientRef(id: 1, name: "GEICO [GCO]"),
            task: nil,
            taskAssignment: HarvestTaskAssignmentRef(id: 901, task: HarvestTaskRef(id: 100, name: "FED"))
        )
        vm.applyRefreshedData(entries: [entry], bookedByForecastProject: [:], projectMap: [:],
                              clientMap: [:], timeOffBlock: nil, notesByForecastProject: [:])
        return vm
    }

    private static func chart(_ vm: TimeComparisonViewModel) -> some View {
        ProjectChartView(viewModel: vm)
            .frame(width: YieldDimensions.panelWidth)
            .background(YieldColors.background)
    }

    @MainActor
    private static func write<V: View>(_ view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            XCTFail("render failed for \(url.lastPathComponent)"); return
        }
        try png.write(to: url)
    }

    // MARK: - Fixtures

    /// Five projects with time spread across Mon–Fri of the current
    /// week — enough series to exercise the categorical palette, with
    /// one heavy day so the target rule and the peak both show.
    static func makeChartViewModel() -> TimeComparisonViewModel {
        let vm = TimeComparisonViewModel()
        let monday = DateHelpers.currentWeekBounds().start
        let cal = Calendar.current
        func day(_ offset: Int) -> String {
            DateHelpers.dateFormatter.string(from: cal.date(byAdding: .day, value: offset, to: monday)!)
        }

        // (harvest project id, name, client, [hours Mon..Fri])
        let projects: [(Int, String, String, [Double])] = [
            (1, "Development Extension", "GEICO [GCO]",     [2.0, 3.5, 1.0, 4.0, 2.5]),
            (2, "Loyalty App",           "Alaska Airlines", [3.0, 2.0, 4.5, 1.5, 3.0]),
            (3, "Professional Development", "Viget Labs",   [0.0, 1.0, 0.5, 0.0, 1.5]),
            (4, "Viget.com Redesign 2025–26", "Viget Internal", [2.5, 1.5, 2.0, 3.0, 0.5]),
            (5, "Brand Refresh",         "Acme Co",         [0.5, 0.0, 1.0, 0.5, 1.0]),
        ]

        var entries: [HarvestTimeEntry] = []
        var nextId = 1
        for (pid, name, client, hours) in projects {
            for (offset, h) in hours.enumerated() where h > 0 {
                entries.append(HarvestTimeEntry(
                    id: nextId, hours: h, spentDate: day(offset), isRunning: false,
                    updatedAt: "2026-11-03T00:00:00Z", notes: nil, isLocked: nil, approvalStatus: nil,
                    timerStartedAt: nil,
                    project: HarvestProjectRef(id: pid, name: name, code: nil),
                    client: HarvestClientRef(id: pid, name: client),
                    task: nil,
                    taskAssignment: HarvestTaskAssignmentRef(id: 900 + pid, task: HarvestTaskRef(id: 100, name: "Dev"))
                ))
                nextId += 1
            }
        }

        vm.applyRefreshedData(
            entries: entries,
            bookedByForecastProject: [:],
            projectMap: [:],
            clientMap: [:],
            timeOffBlock: nil,
            notesByForecastProject: [:]
        )
        return vm
    }

    /// Three clients, five projects, every row state: tracking, on
    /// track, prospective, unbooked, over.
    private static let groupedFixtures: [ProjectStatus] = [
        status(client: "GEICO [GCO]", name: "Development Extension", code: "03",
               booked: 18, logged: 4.02, tracking: true, harvestId: 1),
        status(client: "GEICO [GCO]", name: "BOATUS.com Redesign", code: "04",
               booked: 18, logged: 0, tracking: false, harvestId: nil, link: .prospective),
        status(client: "Viget Labs", name: "Professional Development", code: nil,
               booked: 0, logged: 3.83, tracking: false, harvestId: 2),
        status(client: "Viget Labs", name: "Viget.com Redesign 2025–26", code: nil,
               booked: 8, logged: 9.5, tracking: false, harvestId: 3),
        status(client: "Alaska Airlines", name: "Loyalty App", code: "12",
               booked: 10, logged: 6.5, tracking: false, harvestId: 4),
    ]

    private static func status(
        client: String, name: String, code: String?,
        booked: Double, logged: Double, tracking: Bool, harvestId: Int?,
        link: ProjectStatus.HarvestLinkState = .linked
    ) -> ProjectStatus {
        ProjectStatus(
            id: "snap-\(name)",
            clientName: client,
            projectName: name,
            projectCode: code,
            bookedHours: booked,
            loggedHours: logged,
            todayHours: 0,
            isTracking: tracking,
            harvestProjectId: harvestId,
            todayEntryId: nil,
            lastTaskId: nil,
            timeEntries: [],
            forecastNotes: nil,
            harvestLinkState: link
        )
    }
}
