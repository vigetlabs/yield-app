import SwiftUI
import WidgetKit

@main
struct YieldWidgetBundle: WidgetBundle {
    var body: some Widget {
        TimerWidget()
        WeekWidget()
    }
}

struct TimerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotStore.timerKind, provider: SnapshotProvider()) { entry in
            TimerWidgetView(snapshot: entry.snapshot, date: entry.date, unreadable: entry.unreadable)
                .widgetBackground(entry)
        }
        .configurationDisplayName("Timer")
        .description("The running timer with pause and stop, or today's hours.")
        .supportedFamilies([.systemSmall])
    }
}

struct WeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotStore.weekKind, provider: SnapshotProvider()) { entry in
            WeekWidgetEntryView(entry: entry)
                .widgetBackground(entry)
        }
        .configurationDisplayName("This Week")
        .description("Your timer and your projects, with the time left on each.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct WeekWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        WeekWidgetView(snapshot: entry.snapshot, date: entry.date,
                       size: family == .systemLarge ? .large : .medium,
                       unreadable: entry.unreadable)
    }
}

private extension View {
    func widgetBackground(_ entry: SnapshotEntry) -> some View {
        containerBackground(for: .widget) {
            WidgetBackdrop(snapshot: entry.snapshot, date: entry.date)
        }
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// `nil`: not signed in, or Yield hasn't loaded yet.
    let snapshot: WidgetSnapshot?
    /// There is a snapshot file, but this widget can't read it.
    var unreadable = false
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: Self.apply(.placeholder))
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let (loaded, unreadable) = Self.load()
        let snapshot = Self.apply(loaded)
        // The widget gallery shows sample data rather than an empty state.
        completion(SnapshotEntry(date: .now,
                                 snapshot: snapshot ?? (context.isPreview ? Self.apply(.placeholder) : nil),
                                 unreadable: unreadable && !context.isPreview))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let (loaded, unreadable) = Self.load()
        let snapshot = Self.apply(loaded)
        let now = Date()
        guard let timer = snapshot?.timer else {
            // Nothing changes on its own; the app reloads us when it does.
            completion(Timeline(entries: [SnapshotEntry(date: now, snapshot: snapshot, unreadable: unreadable)],
                                policy: .never))
            return
        }
        // A timer runs: an entry at each turnover of its minute for the
        // next hour — the moments the panel's figure changes too.
        // Precomputed entries cost nothing against the reload budget.
        var entries = [SnapshotEntry(date: now, snapshot: snapshot)]
        var next = now
        for _ in 0..<60 {
            next = RunningClock.nextTurnover(after: next, start: timer.countingFrom)
            entries.append(SnapshotEntry(date: next, snapshot: snapshot))
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }

    private static func load() -> (WidgetSnapshot?, unreadable: Bool) {
        switch WidgetSnapshotStore.loadState() {
        case .snapshot(let snapshot): return (snapshot, false)
        case .none: return (nil, false)
        case .unreadable: return (nil, true)
        }
    }

    /// Draw in the theme and contrast the app is using, with status
    /// shapes if it is. The tokens read `ThemeStore`, `ContrastStore`
    /// and `DifferentiateWithoutColorStore`, which in this process are
    /// the extension's own.
    private static func apply(_ snapshot: WidgetSnapshot?) -> WidgetSnapshot? {
        if let snapshot, let theme = YieldTheme(rawValue: snapshot.theme) {
            ThemeStore.shared.select(theme)
        }
        if let snapshot {
            ContrastStore.shared.force(snapshot.highContrast ?? false)
            DifferentiateWithoutColorStore.shared.force(snapshot.differentiateWithoutColor ?? false)
        }
        return snapshot
    }
}
