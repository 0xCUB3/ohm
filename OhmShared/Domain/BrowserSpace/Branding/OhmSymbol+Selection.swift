import Foundation

extension OhmSymbol {
    // MARK: - Static Variables

    /// The figure a ohm draws when it names none it can read, as the core
    /// reads it.
    static let fallback = OhmSymbol.mountain

    /// The figures the gallery offers.
    static let selectable: [OhmSymbol] = all.filter(\.isOffered)
}
