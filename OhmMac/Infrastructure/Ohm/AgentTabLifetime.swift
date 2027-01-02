import Foundation

/// How long this Mac leaves a finished agent's tabs open.
struct AgentTabLifetime: RawRepresentable, Hashable, Sendable {
    // MARK: - Static Variables

    static let storageKey = "ohm.ask.agentTabLifetime"
    @MainActor static let defaults = BrowserLaunchEnvironment.current.deviceDefaults
    static let immediately = Self(minutes: 0, title: String(localized: "Immediately"))
    static let fiveMinutes = Self(minutes: 5, title: String(localized: "5 minutes"))
    static let fifteenMinutes = Self(minutes: 15, title: String(localized: "15 minutes"))
    static let oneHour = Self(minutes: 60, title: String(localized: "1 hour"))
    static let never = Self(minutes: nil, title: String(localized: "Never"))
    static let all = [immediately, fiveMinutes, fifteenMinutes, oneHour, never]
    static let standard = fifteenMinutes

    // MARK: - Variables

    let rawValue: Int
    let delay: Duration?
    let title: String

    // MARK: - Initializers

    private init(minutes: Int?, title: String) {
        rawValue = minutes ?? -1
        delay = minutes.map { .seconds($0 * 60) }
        self.title = title
    }

    init?(rawValue: Int) {
        guard let choice = Self.all.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = choice
    }

    // MARK: - Actions - Preferences

    static func current(in defaults: UserDefaults) -> Self {
        (defaults.object(forKey: storageKey) as? Int).flatMap(Self.init(rawValue:)) ?? standard
    }
}
