import SwiftUI
import XCTest
@testable import Yield

/// The project row's rules that don't need a render to check. None of
/// these touch `ThemeStore`, so they can't flip the user's saved theme.
final class ProjectRowHeaderTests: XCTestCase {

    private func project(booked: Double, isTracking: Bool, harvestProjectId: Int? = 500) -> ProjectStatus {
        ProjectStatus(
            id: "p", clientName: nil, projectName: "Project", projectCode: nil,
            bookedHours: booked, loggedHours: 1, todayHours: 0,
            isTracking: isTracking, harvestProjectId: harvestProjectId, todayEntryId: nil,
            lastTaskId: nil, timeEntries: [], forecastNotes: nil
        )
    }

    // MARK: - Edge line

    func test_edgeLine_marksOnlyTheRunningProject() {
        XCTAssertEqual(ProjectRowHeader.statusLineColor(project(booked: 10, isTracking: false)), .clear,
                       "a booked project that isn't running gets no line")
        XCTAssertEqual(ProjectRowHeader.statusLineColor(project(booked: 0, isTracking: false)), .clear)
        XCTAssertNotEqual(ProjectRowHeader.statusLineColor(project(booked: 10, isTracking: true)), .clear)
        XCTAssertNotEqual(ProjectRowHeader.statusLineColor(project(booked: 0, isTracking: true)), .clear,
                          "running counts whether or not the project is booked")
    }

    // MARK: - Figures

    /// Every duration in the panel is written "6:30", in both themes.
    func test_figuresUseColonNotation() {
        XCTAssertEqual(RowFormat.colon(4.25), "4:15")
        XCTAssertEqual(RowFormat.colon(18), "18:00")
        XCTAssertEqual(RowFormat.colon(7.5), "7:30", "a fractional booking keeps its minutes")
        XCTAssertEqual(RowFormat.colon(-1.5), "1:30", "magnitude only; the words around it say which way")
        XCTAssertEqual(TimeComparisonViewModel.formatLeft(3.5), "3:30 left")
        XCTAssertEqual(TimeComparisonViewModel.formatLeft(-1.5), "1:30 over")
    }
}
