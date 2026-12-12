import Foundation

/// What a ohm bears: a figure from the heraldic set, any system symbol, an
/// emoji, a monogram of up to two letters, or nothing.
extension OhmCharge {
    // MARK: - Static Variables

    /// A charge that draws nothing in place of the heraldic figure.
    static let none = OhmCharge(kind: .none, symbol: nil, text: nil, style: nil)

    // MARK: - Initializers

    static func heraldic(_ symbol: OhmSymbol) -> OhmCharge {
        OhmCharge(kind: .heraldic, symbol: symbol, text: nil, style: nil)
    }

    static func system(_ name: String) -> OhmCharge {
        OhmCharge(kind: .system, symbol: nil, text: name, style: nil)
    }

    static func emoji(_ emoji: String) -> OhmCharge {
        OhmCharge(kind: .emoji, symbol: nil, text: emoji, style: nil)
    }

    static func monogram(_ letters: String, _ style: OhmMonogramStyle) -> OhmCharge {
        OhmCharge(kind: .monogram, symbol: nil, text: letters, style: style)
    }
}
