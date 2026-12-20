import Foundation

/// A one-time code the core made from a login's setup key, and when it stops
/// working. It is a secret while it lasts, so it never reaches the session.
struct BrowserOneTimeCode: Equatable, Sendable, CustomStringConvertible {
    let code: String
    let validFrom: Date
    let validUntil: Date

    var description: String { "BrowserOneTimeCode(code: <redacted>, validUntil: \(validUntil))" }
}
