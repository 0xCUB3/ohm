import Foundation

struct BrowserTabIconAccent: Codable, Equatable, Hashable, Sendable {
    // MARK: - Static Variables

    static let white = BrowserTabIconAccent(red: 1, green: 1, blue: 1)

    // MARK: - Variables

    var red: Double
    var green: Double
    var blue: Double

    // MARK: - Initializers

    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }
}
