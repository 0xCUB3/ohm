import Foundation

// MARK: - Types

/// Supported retention windows for local activity history.
public enum ActivityRetentionPeriod: Int, CaseIterable, Identifiable, Sendable, Codable {
    case oneDay = 1
    case threeDays = 3
    case sevenDays = 7
    case thirtyDays = 30

    public var id: Int { rawValue }
    public var days: Int { rawValue }

    public var title: String {
        switch self {
        case .oneDay: String(localized: "1 Day")
        case .threeDays: String(localized: "3 Days")
        case .sevenDays: String(localized: "7 Days")
        case .thirtyDays: String(localized: "30 Days")
        }
    }
}

/// Built-in and user-configured exclusions for the Persistent Activity Watcher.
/// Password managers and system authentication prompts are always excluded and cannot be opted back in.
public struct ActivityWatcherExclusion: Sendable, Equatable {
    // MARK: - Static Variables

    /// Bundle identifiers that are always excluded from activity capture.
    public static let builtInExcludedBundleIDs: Set<String> = [
        // 1Password
        "com.1password.1password",
        "com.1password.1password-launcher",
        "com.1password.browser-helper",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.agilebits.onepassword-osx-helper",
        // Bitwarden
        "com.bitwarden.desktop",
        "com.bitwarden.authenticator",
        // Apple Passwords & Keychain
        "com.apple.passwords",
        "com.apple.passwords.menubar",
        "com.apple.keychainaccess",
        // KeePassXC / KeePass
        "org.keepassxc.keepassxc",
        "org.keepassx.keepassx",
        // Dashlane
        "com.dashlane.dashlane",
        "com.dashlane.dashlanephonefinal",
        // LastPass
        "com.lastpass.lastpass",
        // System authentication and security dialogs
        "com.apple.securityagent",
        "com.apple.localauthentication.uiagent",
    ]

    /// Lowercased app-name tokens that always trigger exclusion, even for renamed or beta builds.
    public static let builtInExcludedAppNames: [String] = [
        "1password",
        "bitwarden",
        "keychain access",
        "keepassxc",
        "keepass",
        "dashlane",
        "lastpass",
        "securityagent",
    ]

    /// Exact lowercased app names that always trigger exclusion.
    public static let builtInExcludedExactAppNames: Set<String> = [
        "passwords"
    ]

    /// Web hosts belonging to password vaults that are always excluded.
    public static let builtInExcludedHosts: Set<String> = [
        "1password.com",
        "bitwarden.com",
        "dashlane.com",
        "lastpass.com",
    ]

    /// Human-readable names of always-protected password managers shown in Settings.
    public static let builtInProtectedLabels: [String] = [
        "1Password",
        "Bitwarden",
        "Dashlane",
        "KeePassXC",
        "Keychain Access",
        "LastPass",
        "Passwords",
    ]

    // MARK: - Actions - Matching

    /// Returns `true` when the given app or URL matches a built-in password manager or user exclusion.
    public static func isExcluded(
        bundleID: String?,
        appName: String?,
        url: String? = nil,
        userExcludedBundleIDs: [String] = [],
        userExcludedDomains: [String] = []
    ) -> Bool {
        let normalizedBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedApp = appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        if !normalizedBundle.isEmpty {
            if builtInExcludedBundleIDs.contains(normalizedBundle) { return true }
            if builtInExcludedAppNames.contains(where: {
                normalizedBundle.contains($0.replacingOccurrences(of: " ", with: ""))
            }) {
                return true
            }
            for entry in userExcludedBundleIDs {
                let candidate = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !candidate.isEmpty else { continue }
                if normalizedBundle == candidate || normalizedApp == candidate { return true }
            }
        }

        if !normalizedApp.isEmpty {
            if builtInExcludedExactAppNames.contains(normalizedApp) { return true }
            if builtInExcludedAppNames.contains(where: { normalizedApp.contains($0) }) { return true }
            for entry in userExcludedBundleIDs {
                let candidate = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !candidate.isEmpty else { continue }
                if normalizedApp == candidate { return true }
            }
        }

        if let host = extractedHost(from: url) {
            if matchesAnyDomain(host: host, domains: builtInExcludedHosts) { return true }
            if matchesAnyDomain(host: host, domains: userExcludedDomains) { return true }
        }
        return false
    }

    /// Normalizes a domain or URL string to a bare lowercase host.
    public static func normalizedDomain(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var host = URL(string: candidate)?.host?.lowercased(), !host.isEmpty else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host.isEmpty ? nil : host
    }

    private static func extractedHost(from rawURL: String?) -> String? {
        guard let rawURL, !rawURL.isEmpty else { return nil }
        return normalizedDomain(rawURL)
    }

    private static func matchesAnyDomain<S: Sequence>(host: String, domains: S) -> Bool where S.Element == String {
        for domain in domains {
            guard let normalized = normalizedDomain(domain) else { continue }
            if host == normalized || host.hasSuffix("." + normalized) { return true }
        }
        return false
    }
}

/// Shared `UserDefaults` storage for Persistent Activity Watcher settings.
/// Everything defaults to OFF so no watcher, menu bar item, or SQLite database is created until opted in.
public struct ActivityWatcherPreferences: Sendable, Equatable {
    // MARK: - Static Variables

    public static let enabledKey = "ohm.activityWatcher.enabled"
    public static let showsMenuBarItemKey = "ohm.activityWatcher.showsMenuBarItem"
    public static let screenTextCaptureKey = "ohm.activityWatcher.screenTextCapture"
    public static let retentionDaysKey = "ohm.activityWatcher.retentionDays"
    public static let excludedAppsKey = "ohm.activityWatcher.excludedApps"
    public static let excludedDomainsKey = "ohm.activityWatcher.excludedDomains"

    public static let didChangeNotification = Notification.Name("app.ohm.activityWatcher.preferencesDidChange")
    public static let historyDidChangeNotification = Notification.Name("app.ohm.activityWatcher.historyDidChange")

    /// Shared defaults domain (`app.ohm.browser`) so both `Ohm.app` and the standalone `ohm` CLI read/write the same settings.
    public static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: "app.ohm.browser") ?? .standard
    }

    // MARK: - Variables

    public var isEnabled: Bool
    public var showsMenuBarItem: Bool
    public var screenTextCaptureEnabled: Bool
    public var retentionPeriod: ActivityRetentionPeriod
    public var excludedApps: [String]
    public var excludedDomains: [String]

    // MARK: - Initializers

    public init(
        isEnabled: Bool = false,
        showsMenuBarItem: Bool = false,
        screenTextCaptureEnabled: Bool = false,
        retentionPeriod: ActivityRetentionPeriod = .sevenDays,
        excludedApps: [String] = [],
        excludedDomains: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.showsMenuBarItem = showsMenuBarItem
        self.screenTextCaptureEnabled = screenTextCaptureEnabled
        self.retentionPeriod = retentionPeriod
        self.excludedApps = excludedApps
        self.excludedDomains = excludedDomains
    }

    // MARK: - Actions - Persistence

    public static func load(from defaults: UserDefaults = ActivityWatcherPreferences.sharedDefaults)
        -> ActivityWatcherPreferences
    {
        let rawDays = defaults.integer(forKey: retentionDaysKey)
        let period = ActivityRetentionPeriod(rawValue: rawDays) ?? .sevenDays
        return ActivityWatcherPreferences(
            isEnabled: defaults.bool(forKey: enabledKey),
            showsMenuBarItem: defaults.bool(forKey: showsMenuBarItemKey),
            screenTextCaptureEnabled: defaults.bool(forKey: screenTextCaptureKey),
            retentionPeriod: period,
            excludedApps: defaults.stringArray(forKey: excludedAppsKey) ?? [],
            excludedDomains: defaults.stringArray(forKey: excludedDomainsKey) ?? []
        )
    }

    public func save(to defaults: UserDefaults = ActivityWatcherPreferences.sharedDefaults, notify: Bool = true) {
        defaults.set(isEnabled, forKey: Self.enabledKey)
        defaults.set(showsMenuBarItem, forKey: Self.showsMenuBarItemKey)
        defaults.set(screenTextCaptureEnabled, forKey: Self.screenTextCaptureKey)
        defaults.set(retentionPeriod.rawValue, forKey: Self.retentionDaysKey)
        defaults.set(excludedApps, forKey: Self.excludedAppsKey)
        defaults.set(excludedDomains, forKey: Self.excludedDomainsKey)
        if notify {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            #if os(macOS)
                DistributedNotificationCenter.default().post(name: Self.didChangeNotification, object: nil)
            #endif
        }
    }
}
