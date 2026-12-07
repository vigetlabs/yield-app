import Foundation

/// How a booked project's hours are holding up — the one rule behind
/// the menu bar ring's colour and the desktop widgets' ring, so the two
/// never disagree about the same project.
enum BudgetTone: Equatable {
    /// No booking to measure against.
    case neutral
    case onPace
    case nearLimit
    case over

    /// Share of the booking at which on-pace turns to nearly-out.
    static let nearLimitThreshold = 0.85

    /// "Over" is strictly more logged than booked, the classic gauge's
    /// rule.
    init(logged: Double, booked: Double) {
        if booked <= 0 {
            self = .neutral
        } else if logged > booked {
            self = .over
        } else if logged / booked >= Self.nearLimitThreshold {
            self = .nearLimit
        } else {
            self = .onPace
        }
    }
}
