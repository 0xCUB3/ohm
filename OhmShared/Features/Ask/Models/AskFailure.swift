import Foundation

/// Why a turn failed, read once from the text its agent left, with the plain sentence that says so and the one
/// thing that helps.
struct AskFailure: Sendable {
    // MARK: - Types

    /// What the person can do about a failure.
    enum Remedy: Sendable {
        case tryAgain
        case signIn
        case chooseAnotherModel
    }

    private struct Kind: Sendable {
        let pattern: String
        let remedy: Remedy
        var passesByItself = false
        let sentence: @Sendable (String) -> String
    }

    // MARK: - Static Variables

    /// In the order they are looked for: an expired sign-in often names the connection it broke too.
    private static let kinds = [
        Kind(
            pattern:
                #"sign in to|log ?in\b|logged out|unauthori[sz]ed|authenticat|invalid (x-)?api[ _-]?key|oauth|\b401\b"#,
            remedy: .signIn
        ) { String(localized: "You’re signed out of \($0).") },
        Kind(
            pattern: #"model\b.*(not (be )?(found|exist|supported|available)|unsupported|have access)"#,
            remedy: .chooseAnotherModel
        ) { String(localized: "\($0) can’t use this model.") },
        Kind(
            pattern: #"(usage|session|weekly|spending) limit|limit reached|quota|credit balance|billing"#,
            remedy: .chooseAnotherModel
        ) { String(localized: "\($0) has reached its usage limit.") },
        Kind(
            pattern: #"usage polic|content polic|content[ _]filter|safety|refused to|refusal"#,
            remedy: .chooseAnotherModel
        ) { String(localized: "\($0) declined this request.") },
        Kind(
            pattern: #"overloaded|rate[ _-]?limit|too many requests|\b(429|529)\b"#,
            remedy: .chooseAnotherModel, passesByItself: true
        ) { String(localized: "\($0) is overloaded right now.") },
        Kind(
            pattern: #"\b5\d\d\b|service unavailable|bad gateway|internal server error|connection|network|offline"#
                + #"|econn|enotfound|etimedout|request timed out|fetch failed|stream disconnected|socket hang up"#,
            remedy: .tryAgain, passesByItself: true
        ) { String(localized: "\($0) can’t be reached right now.") },
    ]

    // MARK: - Variables

    /// The agent's own words, for whoever looks into it.
    let details: String
    let remedy: Remedy
    /// Whether it is a short outage, worth another try without asking.
    let passesByItself: Bool
    private let kind: Kind?

    // MARK: - Initializers

    init(_ message: String) {
        details = message.trimmingCharacters(in: .whitespacesAndNewlines)
        kind = Self.kinds.first {
            message.range(of: $0.pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        remedy = kind?.remedy ?? .tryAgain
        passesByItself = kind?.passesByItself ?? false
    }

    // MARK: - Actions

    /// One sentence that names `agent`, or the agent's own words where they already are one.
    func sentence(naming agent: String) -> String {
        if let kind { return kind.sentence(agent) }
        let isSentence =
            details.count <= 160 && !details.contains(where: \.isNewline) && details.first?.isUppercase == true
            && details.hasSuffix(".")
        return isSentence ? details : String(localized: "\(agent) ran into a problem and stopped.")
    }
}
