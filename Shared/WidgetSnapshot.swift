import Foundation

/// What the desktop widgets show. The app writes one after each change
/// to its data; the widgets only read it — they never call Harvest and
/// never touch the Keychain.
///
/// Hours that grow while a timer runs are stored so they don't change
/// from one refresh to the next: every total *without* the running
/// entry, plus the running entry's clock (`RunningClock`). The widgets
/// add the elapsed time themselves, so the app only asks WidgetKit for
/// a reload when something actually changed — not every 30 seconds.
/// The app rounds every figure to the second, so plain equality is the
/// test for "changed".
struct WidgetSnapshot: Codable, Equatable {
    struct RunningTimer: Codable, Equatable {
        /// The running project's `ProjectStatus.id`, to mark its row.
        var projectId: String
        var clientName: String?
        /// "[code] Project", as the panel shows it.
        var projectName: String
        var taskName: String
        /// The running entry's clock, as the app keeps it.
        var countingFrom: Date
    }

    struct PausedTimer: Codable, Equatable {
        var projectId: String?
        var clientName: String?
        var projectName: String
        var taskName: String
        var hours: Double
    }

    struct Project: Codable, Equatable, Identifiable {
        var id: String
        var clientName: String?
        var name: String
        var bookedHours: Double
        /// This week's hours on it, not counting the running entry.
        var otherHours: Double
        /// Its colour in the app's chart (`YieldChartColors`); `nil`
        /// draws the chart's neutral "Other".
        var slot: Int?
    }

    /// One of today's Harvest entries.
    struct Entry: Codable, Equatable, Identifiable {
        /// Harvest's entry id.
        var id: Int
        /// "[code] Project", as the panel shows it.
        var projectName: String
        var taskName: String
        var slot: Int?
        /// Its hours; 0 for the running entry, whose time is the clock's.
        var otherHours: Double
        var isRunning: Bool
    }

    struct Day: Codable, Equatable, Identifiable {
        /// yyyy-MM-dd
        var id: String
        /// "Mon"
        var label: String
        /// Hours that day, not counting the running entry.
        var otherHours: Double
        var isToday: Bool
        /// The day's hours by chart colour, slot order, for the stacked
        /// bars. Not counting the running entry.
        var segments: [Segment]
    }

    struct Segment: Codable, Equatable {
        var slot: Int?
        var otherHours: Double
    }

    /// `YieldTheme` raw value.
    var theme: String
    /// Whether the app is drawing in high contrast — its own setting
    /// and macOS's already resolved, so the widgets just follow.
    /// Optional so a snapshot written before it existed still decodes.
    var highContrast: Bool? = nil
    /// macOS's Differentiate without color, as the app read it: the
    /// widgets swap their status dots for shapes while it's on.
    /// Optional for the same reason as `highContrast`.
    var differentiateWithoutColor: Bool? = nil
    /// Today's hours, not counting the running entry.
    var todayOtherEntries: Double
    /// This week's hours, not counting the running entry.
    var weekOtherEntries: Double
    /// What the week is measured against: the larger of the hours
    /// booked and the weekly target, as the menu bar's ring has it.
    var weekBudget: Double
    var dailyTarget: Double
    var timer: RunningTimer?
    var paused: PausedTimer?
    /// The week's projects, running one first: what the timer's ring
    /// measures against, and each project's colour.
    var projects: [Project]
    /// Today's entries: the running one first, then newest first.
    var today: [Entry]
    var days: [Day]
    /// False while Harvest can't be reached: the buttons go inert, as
    /// the panel's do.
    var canControl: Bool

    // MARK: - Figures at a moment

    /// The running entry's hours at `date`; 0 with no timer.
    func runningHours(at date: Date) -> Double {
        guard let timer else { return 0 }
        return max(0, RunningClock.hours(at: date, start: timer.countingFrom))
    }

    /// The running entry counts toward today, as it does in the panel.
    func todayHours(at date: Date) -> Double { todayOtherEntries + runningHours(at: date) }
    func weekHours(at date: Date) -> Double { weekOtherEntries + runningHours(at: date) }

    func loggedHours(of project: Project, at date: Date) -> Double {
        project.otherHours + (timer?.projectId == project.id ? runningHours(at: date) : 0)
    }

    func hours(on day: Day, at date: Date) -> Double {
        day.otherHours + (day.isToday ? runningHours(at: date) : 0)
    }

    /// The day's stack, the running entry on its project's colour.
    func segments(on day: Day, at date: Date) -> [Segment] {
        guard day.isToday, let timer else { return day.segments }
        let slot = projects.first(where: { $0.id == timer.projectId })?.slot
        var segments = day.segments
        if let index = segments.firstIndex(where: { $0.slot == slot }) {
            segments[index].otherHours += runningHours(at: date)
        } else {
            segments.append(Segment(slot: slot, otherHours: runningHours(at: date)))
        }
        return segments
    }

    /// The project the running or paused timer is on.
    var timedProject: Project? {
        if let timer { return projects.first { $0.id == timer.projectId } }
        if let paused { return projects.first { $0.id == paused.projectId } }
        return nil
    }

    func hours(of entry: Entry, at date: Date) -> Double {
        entry.isRunning ? runningHours(at: date) : entry.otherHours
    }

    /// Weekdays always; a weekend day only when it has time on it.
    var visibleDays: [Day] {
        days.enumerated().compactMap { index, day in
            index < 5 || day.otherHours > 0 || (day.isToday && timer != nil) ? day : nil
        }
    }

    // MARK: - Sample

    /// For the widget gallery, and the snapshot renders.
    static let placeholder: WidgetSnapshot = {
        let now = Date()
        func seg(_ pairs: (Int?, Double)...) -> [Segment] { pairs.map { Segment(slot: $0.0, otherHours: $0.1) } }
        return WidgetSnapshot(
            theme: "editorial",
            todayOtherEntries: 2,
            weekOtherEntries: 17.75,
            weekBudget: 40,
            dailyTarget: 8,
            timer: RunningTimer(
                projectId: "p1",
                clientName: "Acme",
                projectName: "[02] Website Redesign",
                taskName: "Development",
                countingFrom: now.addingTimeInterval(-55 * 60)
            ),
            paused: nil,
            projects: [
                Project(id: "p1", clientName: "Acme", name: "[02] Website Redesign",
                        bookedHours: 18, otherHours: 9.5, slot: 0),
                Project(id: "p2", clientName: "Globex", name: "Mobile App",
                        bookedHours: 12, otherHours: 4, slot: 2),
                Project(id: "p3", clientName: "Initech", name: "[11] Brand Refresh",
                        bookedHours: 6, otherHours: 7.25, slot: 1),
                Project(id: "p4", clientName: "Viget", name: "Internal",
                        bookedHours: 4, otherHours: 1.5, slot: 4),
                Project(id: "p5", clientName: nil, name: "Professional Development",
                        bookedHours: 0, otherHours: 2, slot: 3),
            ],
            today: [
                Entry(id: 6, projectName: "[02] Website Redesign", taskName: "Development",
                      slot: 0, otherHours: 0, isRunning: true),
                Entry(id: 5, projectName: "Mobile App", taskName: "Design",
                      slot: 2, otherHours: 1.5, isRunning: false),
                Entry(id: 4, projectName: "Internal", taskName: "Team Meeting",
                      slot: 4, otherHours: 0.5, isRunning: false),
            ],
            days: [
                Day(id: "d1", label: "Mon", otherHours: 7.5, isToday: false, segments: seg((0, 4), (1, 2.5), (3, 1))),
                Day(id: "d2", label: "Tue", otherHours: 8.25, isToday: false, segments: seg((0, 3.5), (1, 3.25), (2, 1.5))),
                Day(id: "d3", label: "Wed", otherHours: 2, isToday: true, segments: seg((2, 1.5), (4, 0.5))),
                Day(id: "d4", label: "Thu", otherHours: 0, isToday: false, segments: []),
                Day(id: "d5", label: "Fri", otherHours: 0, isToday: false, segments: []),
                Day(id: "d6", label: "Sat", otherHours: 0, isToday: false, segments: []),
                Day(id: "d7", label: "Sun", otherHours: 0, isToday: false, segments: []),
            ],
            canControl: true
        )
    }()
}

/// The app's shared container, which the sandboxed widget extension
/// can see too. Snapshot and commands are plain files written
/// atomically: a write is complete before the other side is told about
/// it, which preferences synced through `cfprefsd` don't promise.
enum WidgetSharedContainer {
    /// Team-prefixed, the macOS form: Developer ID apps can use it
    /// without a provisioning profile.
    static let appGroup = "7G49Y875S8.com.yield"

    static func url(_ name: String) -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(name)
    }

    static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = data(name) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// The file's bytes, or nil when there is no such file.
    static func data(_ name: String) -> Data? {
        guard let url = url(name) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func write<T: Encodable>(_ value: T?, to name: String) {
        guard let url = url(name) else { return }
        if let value, let data = try? JSONEncoder().encode(value) {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

enum WidgetSnapshotStore {
    /// Widget kinds, for reloads. The Timer widget keeps the spike's
    /// kind so a widget already on the desktop carries over.
    static let timerKind = "com.yield.widget.today"
    static let weekKind = "com.yield.widget.week"
    private static let file = "widget-snapshot.json"

    static func load() -> WidgetSnapshot? {
        WidgetSharedContainer.read(WidgetSnapshot.self, from: file)
    }

    /// What the widget has to go on.
    enum Loaded {
        case snapshot(WidgetSnapshot)
        /// No file: signed out, or Yield hasn't run yet.
        case none
        /// A file the widget can't read: written by a different version
        /// of Yield from the one this widget came with. That used to
        /// look the same as `none`, so the widget told someone who was
        /// signed in to connect Harvest.
        case unreadable
    }

    static func loadState() -> Loaded { state(from: WidgetSharedContainer.data(file)) }

    static func state(from data: Data?) -> Loaded {
        guard let data else { return .none }
        guard let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else { return .unreadable }
        return .snapshot(snapshot)
    }

    /// `nil` clears it: signed out.
    static func save(_ snapshot: WidgetSnapshot?) {
        WidgetSharedContainer.write(snapshot, to: file)
    }
}
