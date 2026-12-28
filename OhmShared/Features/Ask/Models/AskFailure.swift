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

    /// What failed, in a fixed value that carries none of the agent's own words.
    enum Category: String, Sendable {
        case automationAccess, screenRecordingAccess, accessibilityAccess, fullDiskAccess, fileAccess
        case gitHubSignIn, signIn, model, usageLimit, declined, overloaded, unreachable, other
    }

    private struct Kind: Sendable {
        let category: Category
        let pattern: String
        let remedy: Remedy
        var passesByItself = false
        let sentence: @Sendable (String, String?) -> String
    }

    // MARK: - Static Variables

    static var macOSAccessibilityPath: String {
        #if os(macOS)
            if #available(macOS 27, *) {
                return String(localized: "System Settings > Privacy & Security > Device Control and Data Access")
            }
        #endif
        return String(localized: "System Settings > Privacy & Security > Accessibility")
    }

    /// In the order they are looked for: specific macOS permissions and CLI auth come before generic sign-in errors,
    /// and an expired sign-in often names the connection it broke too.
    private static let kinds = [
        Kind(
            category: .automationAccess,
            pattern: #"-1743\b|not authorized to send apple events"#,
            remedy: .tryAgain
        ) { _, host in
            if let host {
                return String(
                    localized:
                        "On \(host), allow Ohm in System Settings > Privacy & Security > Automation, then try again.")
            }
            return String(localized: "Allow Ohm in System Settings > Privacy & Security > Automation, then try again.")
        },
        Kind(
            category: .screenRecordingAccess,
            pattern: #"screen(?: & system audio)? recording"#,
            remedy: .tryAgain
        ) { _, host in
            if let host {
                return String(
                    localized:
                        "On \(host), allow Ohm in System Settings > Privacy & Security > Screen & System Audio Recording, then quit and reopen Ohm."
                )
            }
            return String(
                localized:
                    "Allow Ohm in System Settings > Privacy & Security > Screen & System Audio Recording, then quit and reopen Ohm."
            )
        },
        Kind(
            category: .accessibilityAccess,
            pattern:
                #"(?:allow|enable|grant|need|needs|require|requires|missing|denied|without|macos)\s+(?:\w+\s+){0,3}accessibility|accessibility\s+(?:access|permission|permissions|trust|denied|required|isn’t|isn't|is not)|device control and data access"#,
            remedy: .tryAgain
        ) { _, host in
            let path = macOSAccessibilityPath
            if let host {
                return String(localized: "On \(host), allow Ohm in \(path), then try again.")
            }
            return String(localized: "Allow Ohm in \(path), then try again.")
        },
        Kind(
            category: .fullDiskAccess,
            pattern: #"full disk access"#,
            remedy: .tryAgain
        ) { _, host in
            if let host {
                return String(
                    localized:
                        "On \(host), allow Ohm in System Settings > Privacy & Security > Full Disk Access, then quit and reopen Ohm."
                )
            }
            return String(
                localized:
                    "Allow Ohm in System Settings > Privacy & Security > Full Disk Access, then quit and reopen Ohm.")
        },
        Kind(
            category: .fileAccess,
            pattern: #"operation not permitted|\beperm\b"#,
            remedy: .tryAgain
        ) { _, host in
            if let host {
                return String(
                    localized:
                        "macOS on \(host) blocked access. Check System Settings > Privacy & Security (Files & Folders or Full Disk Access), then try again."
                )
            }
            return String(
                localized:
                    "macOS blocked access. Check System Settings > Privacy & Security (Files & Folders or Full Disk Access), then try again."
            )
        },
        Kind(
            category: .gitHubSignIn,
            pattern: #"gh auth login|not logged into (?:any )?github|gh:.*(?:auth|logged in)"#,
            remedy: .tryAgain
        ) { _, host in
            if let host {
                return String(
                    localized:
                        "GitHub CLI isn’t signed in on \(host). Run gh auth login in Terminal there, then try again."
                )
            }
            return String(localized: "GitHub CLI isn’t signed in. Run gh auth login in Terminal, then try again.")
        },
        Kind(
            category: .signIn,
            pattern:
                #"sign in to|log ?in\b|logged out|unauthori[sz]ed|authenticat|invalid (x-)?api[ _-]?key|oauth|\b401\b"#,
            remedy: .signIn
        ) { agent, host in
            if let host { return String(localized: "You’re signed out of \(agent) on \(host).") }
            return String(localized: "You’re signed out of \(agent).")
        },
        Kind(
            category: .model,
            pattern: #"model\b.*(not (be )?(found|exist|supported|available)|unsupported|have access)"#,
            remedy: .chooseAnotherModel
        ) { agent, _ in String(localized: "\(agent) can’t use this model.") },
        Kind(
            category: .usageLimit,
            pattern: #"(usage|session|weekly|spending) limit|limit reached|quota|credit balance|billing"#,
            remedy: .chooseAnotherModel
        ) { agent, _ in String(localized: "\(agent) has reached its usage limit.") },
        Kind(
            category: .declined,
            pattern: #"usage polic|content polic|content[ _]filter|safety|refused to|refusal"#,
            remedy: .chooseAnotherModel
        ) { agent, _ in String(localized: "\(agent) declined this request.") },
        Kind(
            category: .overloaded,
            pattern: #"overloaded|rate[ _-]?limit|too many requests|\b(429|529)\b"#,
            remedy: .chooseAnotherModel, passesByItself: true
        ) { agent, _ in String(localized: "\(agent) is overloaded right now.") },
        Kind(
            category: .unreachable,
            pattern: #"\b5\d\d\b|service unavailable|bad gateway|internal server error|connection|network|offline"#
                + #"|econn|enotfound|etimedout|request timed out|fetch failed|stream disconnected|socket hang up"#,
            remedy: .tryAgain, passesByItself: true
        ) { agent, _ in String(localized: "\(agent) can’t be reached right now.") },
    ]

    // MARK: - Variables

    /// The agent's own words, for whoever looks into it.
    let details: String
    let category: Category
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
        category = kind?.category ?? .other
        remedy = kind?.remedy ?? .tryAgain
        passesByItself = kind?.passesByItself ?? false
    }

    // MARK: - Actions

    /// One sentence that names `agent`, or the agent's own words where they already are one.
    func sentence(naming agent: String, on hostName: String? = nil) -> String {
        if let kind { return kind.sentence(agent, hostName) }
        let isSentence =
            details.count <= 160 && !details.contains(where: \.isNewline) && details.first?.isUppercase == true
            && details.hasSuffix(".")
        return isSentence ? details : String(localized: "\(agent) ran into a problem and stopped.")
    }
}
