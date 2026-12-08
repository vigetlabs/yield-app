import AppKit
import SwiftUI
import XCTest
@testable import Yield

/// What VoiceOver gets from the panel: the real views, hosted in a
/// window, read back through AppKit's accessibility tree — the same
/// tree VoiceOver walks.
///
/// `YIELD_ACCESSIBILITY_DUMP` (via `TEST_RUNNER_…`) writes the whole
/// tree to that path, for auditing.
@MainActor
final class PanelAccessibilityTests: XCTestCase {

    // MARK: - Tree

    struct Element: CustomStringConvertible {
        var depth: Int
        var role: String
        var label: String
        var value: String
        var help: String

        var description: String {
            let parts = [role, label.isEmpty ? nil : "“\(label)”",
                         value.isEmpty ? nil : "value: \(value)",
                         help.isEmpty ? nil : "help: \(help)"].compactMap { $0 }
            return String(repeating: "  ", count: depth) + parts.joined(separator: "  ")
        }
    }

    /// SwiftUI only builds its accessibility tree once an assistive
    /// app has asked for it; these are the attributes such an app sets
    /// (VoiceOver and friends set the first).
    static func enableAccessibility() {
        for attribute in ["AXEnhancedUserInterface", "AXManualAccessibility"] {
            _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                              with: NSNumber(value: true), with: attribute)
        }
    }

    /// Every element under `view`, depth first.
    static func elements<V: View>(of view: V, width: CGFloat = YieldDimensions.panelWidth) -> [Element] {
        enableAccessibility()
        let host = NSHostingView(rootView: view.frame(width: width).background(YieldColors.background))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        // SwiftUI builds its accessibility nodes on a later pass, once
        // something has asked for them.
        _ = host.accessibilityChildren()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        var out: [Element] = []
        /// The accessibility getter `name`, by selector — what VoiceOver
        /// itself ends up calling, whichever class answers it.
        func get(_ node: NSObject, _ name: String) -> Any? {
            let sel = NSSelectorFromString(name)
            guard node.responds(to: sel) else { return nil }
            return node.perform(sel)?.takeUnretainedValue()
        }
        func text(_ v: Any?) -> String {
            if let s = v as? String { return s }
            if let s = v as? NSAttributedString { return s.string }
            if let n = v as? NSNumber { return n.stringValue }
            return ""
        }
        func walk(_ any: Any, depth: Int) {
            guard let node = any as? NSObject else { return }
            let role = text(get(node, "accessibilityRole"))
            out.append(Element(depth: depth, role: role.replacingOccurrences(of: "AX", with: ""),
                               // VoiceOver reads the description, or failing
                               // that the title (a menu button's name).
                               label: text(get(node, "accessibilityLabel")).isEmpty
                                   ? text(get(node, "accessibilityTitle"))
                                   : text(get(node, "accessibilityLabel")),
                               value: text(get(node, "accessibilityValue")),
                               help: text(get(node, "accessibilityHelp"))))
            for child in (get(node, "accessibilityChildren") as? [Any]) ?? [] { walk(child, depth: depth + 1) }
        }
        walk(host, depth: 0)
        window.orderOut(nil)
        window.contentView = nil
        return out
    }

    // MARK: - Fixtures

    static let overProject = ProjectStatus(
        id: "over", clientName: "Viget Labs", projectName: "Viget.com Redesign", projectCode: nil,
        bookedHours: 8, loggedHours: 9.5, todayHours: 0, isTracking: false, harvestProjectId: 3,
        todayEntryId: nil, lastTaskId: nil, timeEntries: [], forecastNotes: nil
    )
    static let unbookedProject = ProjectStatus(
        id: "unbooked", clientName: "Viget Labs", projectName: "Professional Development", projectCode: nil,
        bookedHours: 0, loggedHours: 3.83, todayHours: 0, isTracking: false, harvestProjectId: 2,
        todayEntryId: nil, lastTaskId: nil, timeEntries: [], forecastNotes: nil
    )
    static let prospectiveProject = ProjectStatus(
        id: "prospective", clientName: "GEICO [GCO]", projectName: "BOATUS.com Redesign", projectCode: "04",
        bookedHours: 18, loggedHours: 0, todayHours: 0, isTracking: false, harvestProjectId: nil,
        todayEntryId: nil, lastTaskId: nil, timeEntries: [], forecastNotes: nil, harvestLinkState: .prospective
    )

    static func drawerEntries() -> [TimeEntryInfo] {
        let today = DateHelpers.dateFormatter.string(from: Date())
        return [
            TimeEntryInfo(id: 11, harvestProjectId: 1, taskId: 100, taskName: "FED", hours: 1.17, date: today,
                          isRunning: true, notes: "Homepage hero + nav", timerStartedAt: Date()),
            TimeEntryInfo(id: 12, harvestProjectId: 1, taskId: 101, taskName: "Design review", hours: 0.75, date: today,
                          isRunning: false, notes: "Round two comps", timerStartedAt: nil),
        ]
    }

    static func trackingProject() -> ProjectStatus {
        ProjectStatus(
            id: "tracking", clientName: "GEICO [GCO]", projectName: "Development Extension", projectCode: "03",
            bookedHours: 18, loggedHours: 4.42, todayHours: 1.92, isTracking: true, harvestProjectId: 1,
            todayEntryId: 11, lastTaskId: 100, timeEntries: drawerEntries(), forecastNotes: nil
        )
    }

    /// The top of the panel and a list, as one piece.
    static func panel() -> some View {
        let vm = ThemeSnapshotTests.makeBannerViewModel(projectName: "Development Extension")
        let tracking = trackingProject()
        return VStack(spacing: 0) {
            MenuBarHeaderView(viewModel: vm, onToggleNewTimerForm: {})
            MeetingPromptBarView(
                viewModel: vm,
                event: CalendarEvent(id: "evt", summary: "Design review",
                                     start: Date().addingTimeInterval(-6 * 60), end: Date().addingTimeInterval(24 * 60)),
                onStartTimer: {}
            )
            TimerBannerView(viewModel: vm)
            ClientSectionHeader(client: "GEICO [GCO]")
            ProjectRowView(project: tracking, effectiveLoggedHours: tracking.loggedHours,
                           visibleEntries: drawerEntries(), startsExpanded: true)
            ProjectRowView(project: prospectiveProject, effectiveLoggedHours: 0, visibleEntries: [])
            ClientSectionHeader(client: "Viget Labs")
            ProjectRowView(project: unbookedProject, effectiveLoggedHours: 3.83, visibleEntries: [])
            ProjectRowView(project: overProject, effectiveLoggedHours: 9.5, visibleEntries: [])
            MenuBarFooterView(viewModel: vm, onOpenSettings: {})
        }
    }

    // MARK: - What VoiceOver hears

    /// Each theme's panel, read back. The theme is put back afterwards.
    private func panelTrees() -> [(YieldTheme, [Element])] {
        let original = ThemeStore.shared.theme
        defer { ThemeStore.shared.select(original) }
        return YieldTheme.allCases.map { theme in
            ThemeStore.shared.select(theme)
            return (theme, Self.elements(of: Self.panel()))
        }
    }

    func test_panel_namesItsControlsInWords() {
        for (theme, tree) in panelTrees() {
            let labels = tree.map(\.label)
            // Symbol names VoiceOver read before the panel had labels.
            for symbolName in ["Back", "Forward", "Xy Axis With A Trend Line", "Calendar", "Close",
                               "Pause", "Stop Button Square", "Play", "Gear shape", "Ladybug", "More"] {
                XCTAssertFalse(labels.contains(symbolName), "\(theme): “\(symbolName)” is a symbol's name")
            }
            for expected in ["Previous week", "Next week", "Weekly time chart", "New timer",
                             "Dismiss meeting prompt", "Pause timer", "Stop timer",
                             "Stop FED timer", "Start Design review timer",
                             "Report a bug", "Settings and Quit"] {
                XCTAssertTrue(labels.contains(expected), "\(theme): no “\(expected)”")
            }
        }
    }

    func test_panel_readsFiguresAsDurations() {
        for (theme, tree) in panelTrees() {
            let labels = tree.map(\.label)
            // The banner's figure is one element, not "1", ":", "10".
            XCTAssertTrue(labels.contains("1 hour 10 minutes elapsed"), "\(theme)")
            XCTAssertFalse(tree.contains { $0.role == "StaticText" && $0.value == ":" }, "\(theme)")
            XCTAssertTrue(labels.contains { $0.hasSuffix(", today. 1 hour 10 minutes logged, timer running") },
                          "\(theme): today's cell in the day strip")
            XCTAssertTrue(labels.contains { $0.hasPrefix("Week. 1 hour 10 minutes of 40 hours") }, "\(theme)")
            XCTAssertTrue(labels.contains { $0.hasPrefix("Meeting: Design review.") && $0.hasSuffix("Started 6 minutes ago") },
                          "\(theme): the meeting bar")
        }
    }

    func test_projectRow_isOneSentence() {
        for (theme, tree) in panelTrees() {
            let row = tree.first { $0.label.hasPrefix("Development Extension, project 03.") }
            XCTAssertEqual(row?.label,
                           "Development Extension, project 03. Timer running. 4 hours 25 minutes logged of 18 hours booked, 13 hours 35 minutes left",
                           "\(theme)")
            XCTAssertEqual(row?.value, "Expanded", "\(theme)")
            XCTAssertTrue(tree.contains { $0.label == "Viget.com Redesign. 9 hours 30 minutes logged of 8 hours booked, 1 hour 30 minutes over" },
                          "\(theme): the over-booked row")
            XCTAssertTrue(tree.contains { $0.label == "Professional Development. Unbooked, 3 hours 50 minutes logged" },
                          "\(theme): the unbooked row")
            XCTAssertTrue(tree.contains { $0.label == "BOATUS.com Redesign, project 04. 18 hours booked. Not linked to a Harvest project" },
                          "\(theme): the prospective row")
        }
    }

    func test_clientNames_areHeadings() {
        for (theme, tree) in panelTrees() {
            let headings = tree.filter { $0.role == "Heading" }.map(\.label)
            XCTAssertEqual(headings, ["GEICO [GCO]", "Viget Labs"], "\(theme)")
        }
    }

    /// Closed drawers and hover-only controls are on screen as nothing,
    /// so VoiceOver mustn't stop on them.
    func test_hiddenThings_stayHidden() {
        for (theme, tree) in panelTrees() {
            // Only the one open drawer's day bar.
            XCTAssertEqual(tree.filter { $0.label == "Time by day" }.count, 1, "\(theme)")
            // The hover reveals (their actions are on the row or entry).
            for help in ["Move Time…", "Continue today", "Edit Timer", "Delete Timer"] {
                XCTAssertFalse(tree.contains { $0.help == help }, "\(theme): “\(help)” reveal is exposed")
            }
        }
    }

    func test_spokenDuration() {
        XCTAssertEqual(0.0.spokenDuration, "no time")
        XCTAssertEqual(0.75.spokenDuration, "45 minutes")
        XCTAssertEqual((1.0 / 60).spokenDuration, "1 minute")
        XCTAssertEqual(1.0.spokenDuration, "1 hour")
        XCTAssertEqual(4.42.spokenDuration, "4 hours 25 minutes")
        XCTAssertEqual(13.58.spokenLeft, "13 hours 35 minutes left")
        XCTAssertEqual((-1.5).spokenLeft, "1 hour 30 minutes over")
    }

    // MARK: - Dump

    func test_dumpPanelTree() throws {
        guard let path = ProcessInfo.processInfo.environment["YIELD_ACCESSIBILITY_DUMP"] else {
            throw XCTSkip("Set YIELD_ACCESSIBILITY_DUMP to write the panel's accessibility tree")
        }
        let text = panelTrees().map { theme, tree in
            "=== \(theme)\n" + tree.map(\.description).joined(separator: "\n")
        }.joined(separator: "\n\n")
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
