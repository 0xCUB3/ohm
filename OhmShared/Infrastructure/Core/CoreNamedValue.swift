import Foundation

/// A generated fixed set that crosses a JSON boundary as its member's `name`.
/// Decoding a name this build does not know fails, so a tolerant reader
/// decides what an unknown name means.
protocol CoreNamedValue: Codable {
    var name: String { get }

    static func named(_ name: String?) -> Self?
}

extension CoreNamedValue {
    // MARK: - Initializers

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let value = Self.named(name) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown \(Self.self) \(name)")
        }
        self = value
    }

    // MARK: - Actions - Encoding

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}

extension ShortcutSpecialKey: CoreNamedValue {}
