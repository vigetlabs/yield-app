import SwiftUI

// MARK: - VoiceOver

/// A row's label, extra content and named actions, applied in one go.
struct RowAccessibility: ViewModifier {
    let label: String
    var notes: String? = nil
    let actions: [(String, () -> Void)]

    func body(content: Content) -> some View {
        var view = AnyView(content.accessibilityLabel(label))
        if let notes, !notes.isEmpty {
            view = AnyView(view.accessibilityCustomContent(Text("Forecast notes"), Text(notes)))
        }
        for (name, action) in actions {
            view = AnyView(view.accessibilityAction(named: name, action))
        }
        return view
    }
}

/// Hides content from VoiceOver while `hidden`, and otherwise leaves it
/// alone. Not `.accessibilityHidden(hidden)`: `.accessibilityHidden(false)`
/// isn't a no-op — it un-hides everything inside, hover controls SwiftUI
/// would otherwise leave out included.
struct AccessibilityHiddenWhen: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.accessibilityHidden(true, isEnabled: hidden)
        } else {
            content.accessibilityHidden(hidden)
        }
    }
}
