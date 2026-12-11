import AppIntents
import Foundation

/// A timer action from a widget button, carried out by the app.
///
/// The widget extension is sandboxed and holds no Harvest credentials,
/// so it can't act itself. Its button writes the command to the shared
/// container and posts a Darwin notification; the app — always running
/// as a menu bar app — picks it up and runs it through the same code
/// as the panel's own controls, optimistic flip included. The app's
/// next snapshot then redraws the widget.
enum WidgetCommand: Codable, Equatable, Hashable {
    case pause
    case resume
    case stop
}

/// Links a widget opens in the app, rather than commands it runs.
/// Starting or switching a timer needs the project and task picker, so
/// the widget hands that to the app, which opens its new-timer form.
enum WidgetLink {
    static let scheme = "yield"
    static let newTimer = URL(string: "yield://new-timer")!
    /// Not a widget's: what Notchbar opens when its Yield row is
    /// clicked. Shows the menu bar panel (`MenuPopupWindow`).
    static let open = URL(string: "yield://open")!
    /// Also Notchbar's: the button on its Yield card.
    static let pause = URL(string: "yield://pause")!
    static let resume = URL(string: "yield://resume")!
    /// The buttons on Notchbar's meeting alerts. `meetingStart` carries the event's id, so a
    /// stale button can't act on a later meeting.
    static let stop = URL(string: "yield://stop")!
    static func meetingStart(eventId: String) -> URL {
        var parts = URLComponents(string: "yield://meeting-start")!
        parts.queryItems = [URLQueryItem(name: "id", value: eventId)]
        return parts.url!
    }
}

enum WidgetCommandStore {
    static let notificationName = "com.yield.widget.command"
    private static let file = "widget-command.json"

    private struct Envelope: Codable {
        var command: WidgetCommand
        var issuedAt: Date
    }

    /// Widget side.
    static func post(_ command: WidgetCommand) {
        WidgetSharedContainer.write(Envelope(command: command, issuedAt: Date()), to: file)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(notificationName as CFString),
            nil, nil, true
        )
    }

    /// App side: the waiting command, removed so it runs once. A stale
    /// one — pressed while Yield wasn't running — is dropped: the
    /// widget was showing old data when it was pressed.
    static func take(maxAge: TimeInterval = 30, now: Date = Date()) -> WidgetCommand? {
        guard let envelope = WidgetSharedContainer.read(Envelope.self, from: file) else { return nil }
        WidgetSharedContainer.write(Envelope?.none, to: file)
        guard now.timeIntervalSince(envelope.issuedAt) <= maxAge else { return nil }
        return envelope.command
    }
}

/// The intent behind every widget button. One intent with the command
/// encoded keeps the buttons' wiring in one place.
struct WidgetCommandIntent: AppIntent {
    static var title: LocalizedStringResource = "Control Yield's Timer"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Command")
    var payload: String

    init() {}

    init(_ command: WidgetCommand) {
        payload = (try? JSONEncoder().encode(command)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    func perform() async throws -> some IntentResult {
        if let data = payload.data(using: .utf8),
           let command = try? JSONDecoder().decode(WidgetCommand.self, from: data) {
            WidgetCommandStore.post(command)
        }
        return .result()
    }
}
