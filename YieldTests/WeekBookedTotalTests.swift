import SwiftUI
import XCTest
@testable import Yield

/// The day strip's ghost bars: each day's Forecast bookings, and the
/// week's, which the Week cell's tooltip names.
@MainActor
final class WeekBookedTotalTests: XCTestCase {

    private func project(_ id: String, booked: Double, logged: Double) -> ProjectStatus {
        ProjectStatus(
            id: id,
            clientName: "Acme",
            projectName: "Project \(id)",
            projectCode: nil,
            bookedHours: booked,
            loggedHours: logged,
            todayHours: 0,
            isTracking: false,
            harvestProjectId: nil,
            todayEntryId: nil,
            lastTaskId: nil,
            timeEntries: [],
            forecastNotes: nil
        )
    }

    private func days(logged: [Double], booked: [Double], today: Int = 2) -> [TimeComparisonViewModel.DayHours] {
        ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].enumerated().map { index, label in
            TimeComparisonViewModel.DayHours(id: "2026-12-\(String(format: "%02d", index + 7))", dayLabel: label,
                                             hours: logged[index], isToday: index == today, isLocked: false,
                                             bookedHours: booked[index])
        }
    }

    func test_weekBooked_sumsTheDays() {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(dailyHours: days(logged: [7.5, 8, 2, 0, 0, 0, 0], booked: [8, 8, 8, 7, 5, 0, 0]))
        XCTAssertEqual(vm.displayedWeekBookedHours, 36)
    }

    func test_weekBooked_nilWhenNothingBooked() {
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(dailyHours: days(logged: [7.5, 8, 2, 0, 0, 0, 0], booked: [0, 0, 0, 0, 0, 0, 0]))
        XCTAssertNil(vm.displayedWeekBookedHours)
    }

    /// One booking across the whole week, a half-day of time off and a
    /// full day off: weekdays only, and a full day off is a full day.
    func test_bookedHoursByDate_countsWeekdaysAndTimeOff() {
        let weekStart = DateHelpers.dateFormatter.date(from: "2026-12-07")!
        let weekDays = DateHelpers.weekDays(starting: weekStart)
        func assignment(_ id: Int, project: Int, from: String, to: String, hours: Double) -> ForecastAssignment {
            ForecastAssignment(id: id, projectId: project, personId: 1, placeholderId: nil, startDate: from, endDate: to,
                               allocation: Int(hours * 3600), activeOnDaysOff: nil, notes: nil)
        }
        let booked = TimeComparisonViewModel.bookedHoursByDate(
            assignments: [
                assignment(1, project: 10, from: "2026-12-07", to: "2026-12-13", hours: 6),
                assignment(2, project: 99, from: "2026-12-10", to: "2026-12-10", hours: 4),
                assignment(3, project: 99, from: "2026-12-11", to: "2026-12-11", hours: 0),
            ],
            timeOffProjectId: 99, weekDays: weekDays, fullDayHours: 8
        )
        XCTAssertEqual(booked["2026-12-07"], 6)
        XCTAssertEqual(booked["2026-12-10"], 10)
        XCTAssertEqual(booked["2026-12-11"], 14)
        XCTAssertNil(booked["2026-12-12"])
        XCTAssertNil(booked["2026-12-13"])
    }

    /// Writes the day strip to YIELD_SNAPSHOT_DIR for a look; skipped
    /// otherwise.
    func test_renderDayStrip() throws {
        guard let dir = ProcessInfo.processInfo.environment["YIELD_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set YIELD_SNAPSHOT_DIR to write the day strip")
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let original = ThemeStore.shared.theme
        defer { ThemeStore.shared.select(original); NSApp.appearance = nil }
        let vm = TimeComparisonViewModel()
        vm._setStateForTesting(dailyHours: days(logged: [7.33, 8.75, 1.92, 0, 0, 0, 0], booked: [8, 8, 8, 7, 5, 0, 0]))
        for theme in [YieldTheme.editorial, .system] {
            ThemeStore.shared.select(theme)
            for (name, scheme) in [(NSAppearance.Name.darkAqua, ColorScheme.dark), (.aqua, .light)] {
                NSApp.appearance = NSAppearance(named: name)
                // The header's insets, at the panel's width.
                let view = WeekDayBarView(viewModel: vm)
                    .padding(.leading, MenuBarHeaderView.leadingInset - 6)
                    .padding(.trailing, 10)
                    .padding(.vertical, 10)
                    .frame(width: YieldDimensions.panelWidth)
                    .background(YieldColors.background)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let png = try XCTUnwrap(renderer.cgImage.flatMap {
                    NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
                })
                try png.write(to: URL(fileURLWithPath: dir)
                    .appendingPathComponent("daystrip-\(theme.rawValue)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
    }
}
