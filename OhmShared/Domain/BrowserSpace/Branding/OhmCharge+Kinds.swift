import Foundation

/// What a ohm bears: a figure from the heraldic set, any system symbol, an
/// emoji, a monogram of up to two letters, or nothing.
extension OhmCharge {
    // MARK: - Static Variables

    /// A charge that draws nothing in place of the heraldic figure.
    static let none = OhmCharge(kind: .none, symbol: nil, text: nil, style: nil)

    // MARK: - Initializers

    static func system(_ name: String) -> OhmCharge {
        OhmCharge(kind: .system, symbol: nil, text: name, style: nil)
    }

    static func emoji(_ emoji: String) -> OhmCharge {
        OhmCharge(kind: .emoji, symbol: nil, text: emoji, style: nil)
    }
}
