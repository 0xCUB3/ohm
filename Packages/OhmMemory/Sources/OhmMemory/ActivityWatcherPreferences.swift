import Foundation

// MARK: - Types

/// Supported retention windows for local activity history.
public enum ActivityRetentionPeriod: Int, CaseIterable, Identifiable, Sendable, Codable {
    case oneDay = 1
    case threeDays = 3
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90
    case oneYear = 365

    public var id: Int { rawValue }
    public var days: Int { rawValue }

    public var title: String {
        switch self {
        case .oneDay: String(localized: "1 Day")
        case .threeDays: String(localized: "3 Days")
        case .sevenDays: String(localized: "7 Days")
        case .thirtyDays: String(localized: "30 Days")
        case .ninetyDays: String(localized: "90 Days")
        case .oneYear: String(localized: "1 Year")
        }
    }
}

/// How long a person pauses Context Awareness for.
public struct ActivityPause: Identifiable, Sendable {
    // MARK: - Static Variables

    public static let fifteenMinutes = ActivityPause(
        id: "15m", title: String(localized: "15 min"), end: { now, _ in now.addingTimeInterval(15 * 60) })
    public static let thirtyMinutes = ActivityPause(
        id: "30m", title: String(localized: "30 min"), end: { now, _ in now.addingTimeInterval(30 * 60) })
    public static let oneHour = ActivityPause(
        id: "1h", title: String(localized: "1 hour"), end: { now, _ in now.addingTimeInterval(60 * 60) })
    /// Until the next 6 in the morning, so a pause late at night lasts the night.
    public static let untilTomorrow = ActivityPause(
        id: "tomorrow", title: String(localized: "Until Tomorrow"),
        end: { now, calendar in
            calendar.nextDate(after: now, matching: DateComponents(hour: 6, minute: 0), matchingPolicy: .nextTime)
                ?? now.addingTimeInterval(24 * 60 * 60)
        })
    public static let all = [fifteenMinutes, thirtyMinutes, oneHour, untilTomorrow]

    // MARK: - Variables

    public let id: String
    public let title: String
    private let end: @Sendable (Date, Calendar) -> Date

    // MARK: - Actions - Time

    /// When a pause that starts at `now` ends.
    public func end(from now: Date, calendar: Calendar = .current) -> Date { end(now, calendar) }
}

/// How much recent history a person clears.
public struct ActivityClearRange: Identifiable, Sendable {
    // MARK: - Static Variables

    public static let lastTenMinutes = ActivityClearRange(
        id: "10m", title: String(localized: "Last 10 Minutes"), symbol: "clock",
        start: { $0.addingTimeInterval(-10 * 60) })
    public static let lastHour = ActivityClearRange(
        id: "1h", title: String(localized: "Last Hour"), symbol: "hourglass", start: { $0.addingTimeInterval(-60 * 60) }
    )
    public static let today = ActivityClearRange(
        id: "today", title: String(localized: "Today"), symbol: "calendar",
        start: { Calendar.current.startOfDay(for: $0) })
    public static let allHistory = ActivityClearRange(
        id: "all", title: String(localized: "All History"), symbol: "trash", start: { _ in nil })
    public static let all = [lastTenMinutes, lastHour, today, allHistory]

    // MARK: - Variables

    public let id: String
    public let title: String
    public let symbol: String
    private let start: @Sendable (Date) -> Date?

    // MARK: - Actions - Clearing

    /// Deletes this range from `store`.
    public func clear(_ store: ContextBlockStore, now: Date = Date()) async throws {
        try await store.delete(since: start(now))
    }
}

/// Which rule keeps an app or a website out of Context Awareness.
public enum ActivityExclusionMatch: Sendable, Equatable {
    case passwordManager
    case signInPrompt
    case privateWindow
    case unknownWindowPrivacy
    case app
    case domain(String)
}

/// Why Context Awareness recorded nothing when it last looked.
public enum ActivitySkipReason: Sendable, Equatable {
    case off
    case paused
    case screenLocked
    case privateSpace
    case lockedSpace
    case secureInput
    case excluded(ActivityExclusionMatch)
}

extension ActivityWatcherGate {
    /// What refused the last capture, or nil when it was allowed.
    /// - Parameter match: the rule behind `lastExcluded`.
    public func skipReason(excludedBy match: ActivityExclusionMatch?) -> ActivitySkipReason? {
        if lastCaptureAllowed { return nil }
        if !enabled { return .off }
        if isPrivateSpace { return .privateSpace }
        if isLockedSpace { return .lockedSpace }
        if paused { return .paused }
        if screenLocked || screenAsleep { return .screenLocked }
        if lastExcluded, let match { return .excluded(match) }
        return .secureInput
    }
}

/// Built-in and user-configured exclusions for Context Awareness.
/// Password managers, system authentication prompts and private browsing windows cannot be opted back in.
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
        // Authenticators and additional vaults
        "com.google.authenticator", "com.microsoft.azureauthenticator", "com.authy.authy",
        "com.duosecurity.duomobile", "com.yubico.yubioath", "com.apple.appleidsettings",
        "com.apple.passwords.extension", "com.apple.authenticationservicescore.authenticationservicesagent",
        "com.enpass.mac", "com.keepersecurity.keeper", "com.protonpass.macos",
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
        "securityagent", "authenticator", "authy", "duo mobile", "proton pass", "enpass", "nordpass",
        "strongbox", "keeper password", "yubico", "roboform",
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
        "lastpass.com", "protonpass.com", "pass.proton.me", "keepersecurity.com", "nordpass.com",
        "passwords.google.com", "dashlane.io", "authy.com",
    ]

    private static let protectedBundlePrefixes = [
        "com.agilebits.", "com.1password.", "com.bitwarden.", "com.apple.passwords.",
        "com.keepersecurity.", "com.duosecurity.", "com.authy.", "com.proton.pass.", "com.yubico.",
        "com.microsoft.azureauthenticator.", "com.google.authenticator.", "com.apple.localauthentication.",
    ]

    private static let protectedDomains: Set<String> = [
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "capitalone.com", "americanexpress.com",
        "usbank.com", "discover.com", "hsbc.com", "barclays.co.uk", "schwab.com", "fidelity.com", "vanguard.com",
        "robinhood.com", "coinbase.com", "paypal.com", "venmo.com", "cash.app", "stripe.com", "wise.com",
        "mychart.com", "myhealthonline.sutterhealth.org", "kaiserpermanente.org", "kp.org", "mayoclinic.org",
        "patientportal.com", "athenahealth.com", "healthcare.gov", "accounts.google.com", "login.live.com",
        "appleid.apple.com", "account.apple.com", "idmsa.apple.com", "okta.com", "auth0.com", "duosecurity.com",
        "login.microsoftonline.com", "login.gov", "id.me",
    ]

    private static let protectedHostLabels: Set<String> = [
        "bank", "banking", "onlinebanking", "netbanking", "finance", "payments", "brokerage", "wallet",
        "health", "myhealth", "mychart", "patient", "patients", "patientportal", "medical", "ehr",
        "auth", "login", "signin", "sign-in", "sso", "oauth", "oauth2", "mfa", "2fa", "authenticate",
    ]

    public static let builtInProtectedLabels = [
        "Password managers", "Authenticators", "Sign-in pages", "Banking and payments", "Health portals",
        String(localized: "Private and incognito windows"),
    ]

    private static let browserBundlePrefixes = [
        "com.apple.safari", "com.google.chrome", "com.brave.browser", "com.microsoft.edgemac",
        "org.mozilla.firefox", "com.vivaldi.vivaldi", "com.operasoftware.opera",
    ]

    private static let browserBundleIDs: Set<String> = [
        "org.chromium.chromium", "company.thebrowser.browser", "company.thebrowser.dia", "app.zen-browser.zen",
        "net.waterfox.waterfox", "com.kagi.kagimacos", "net.imput.helium", "com.sigmaos.sigmaos.macos",
        "ai.perplexity.comet", "com.duckduckgo.macos.browser", "org.mozilla.nightly",
        "org.mozilla.librewolf", "io.gitlab.librewolf-community", "com.openai.atlas",
        "com.apple.safaritechnologypreview", "org.mozilla.firefoxdeveloperedition", "com.operasoftware.operagx",
    ]

    /// Browser UI language can differ from Ohm's, so check all supported markers on every Mac.
    /// Safari's “Private Browsing (window title)” and “%@, Private Browsing” differ in Arabic and Hebrew.
    private static let privateBrowsingModes = [
        "تصفح خاص", "التصفح الخاص", "navegació privada", "anonymní procházení", "privat browser", "privates surfen",
        "ιδιωτική περιήγηση", "private browsing", "navegación privada", "yksityinen selaus", "navigation privée",
        "גלישה פרטית", "בגלישה פרטית", "गोपनीय ब्राउज़िंग", "privatno pretraživanje", "privát böngészés",
        "penelusuran pribadi", "navigazione privata", "プライベートブラウズ", "개인정보 보호 브라우징", "pelayaran peribadi",
        "privémodus", "privat nettlesing", "przeglądanie prywatne", "navegação privada", "navigare privată",
        "частный доступ", "anonymné prezeranie", "zasebno brskanje", "privat surfning", "ท่องเว็บแบบส่วนตัว",
        "özel dolaşma", "приватний перегляд", "duyệt riêng tư", "无痕浏览", "私密瀏覽",
        "privater modus", "privénavigatie", "prywatne przeglądanie", "tryb prywatny", "プライベートブラウジング",
        "隐私浏览", "개인정보 보호", "사생활 보호 모드",
    ]
    private static let markerDelimiters = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: "„“”「」『』«»\"'"))
    private static let privateWindowMarkers = Set(privateBrowsingModes).union([
        "private", "private window", "private window with tor", "private with tor", "private browsing with tor",
        "incognito", "incognito window", "incognito browsing", "inprivate", "inprivate window", "inprivate browsing",
        "fire window", "inkognito", "privates fenster", "inkognitofenster", "fenêtre privée", "incógnito",
        "ventana privada", "in incognito", "navigazione in incognito", "finestra anonima", "anônima", "janela anônima",
        "navegação anônima", "privévenster", "シークレット", "シークレット モード", "无痕", "無痕", "隐私", "私密",
        "無痕瀏覽", "시크릿", "시크릿 모드",
    ])

    /// The system's own password and sign-in prompts, among the bundle identifiers above.
    private static let signInPromptBundleIDs: Set<String> = [
        "com.apple.securityagent", "com.apple.localauthentication.uiagent",
    ]

    // MARK: - Actions - Matching

    /// Includes browser channels that may not be registered as HTML handlers.
    public static func isKnownBrowser(_ bundleID: String) -> Bool {
        let bundle = bundleID.lowercased()
        guard !bundle.hasPrefix("com.google.chrome.app.") else { return false }
        return browserBundleIDs.contains(bundle)
            || browserBundlePrefixes.contains { bundle == $0 || bundle.hasPrefix($0 + ".") }
    }

    /// Only the trailing decoration belongs to the browser. Safari can also lead with its private mode.
    private static func hasPrivateMarker(_ windowTitle: String, bundle: String) -> Bool {
        var title = windowTitle
        // Some browsers add invisible separators or direction marks around their window decorations.
        title.unicodeScalars.removeAll { (0x200B...0x200F).contains($0.value) || $0.value == 0xFEFF }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if bundle == "com.apple.safari" || bundle == "com.apple.safaritechnologypreview" {
            // Thai Safari puts the page title directly after the private browsing prefix.
            if title.hasPrefix("ท่องเว็บแบบส่วนตัวเรื่อง") { return true }
            if let prefix = title.firstRange(of: " — "),
                privateBrowsingModes.contains(title[..<prefix.lowerBound].trimmingCharacters(in: markerDelimiters))
            {
                return true
            }
        }
        // Edge can put InPrivate immediately before its own name, with or without brackets.
        if title.contains(
            /(?:\[inprivate\]|(?:^|\s+[-–—]\s+)inprivate)\s+[-–—]\s+microsoft edge(?: (?:beta|dev|canary))?$/)
        {
            return true
        }
        if let suffix = title.firstMatch(of: /[（(\[]([^（(\[）)\]]+)[）)\]]$/) {
            return privateWindowMarkers.contains(suffix.1.trimmingCharacters(in: markerDelimiters))
        }
        guard let last = title.split(separator: /\s+[-–—]\s+|[,、，،]\s*/).last else { return false }
        let suffix = last.trimmingCharacters(in: markerDelimiters)
        if privateWindowMarkers.contains(suffix) { return true }
        // Firefox derivatives append their own name before the mode.
        return privateBrowsingModes.contains { suffix.hasSuffix(" " + $0) }
    }

    /// Whether a built-in or user exclusion protects this app, window or URL.
    public static func isExcluded(
        bundleID: String?,
        appName: String?,
        url: String? = nil,
        windowTitle: String? = nil,
        isWebBrowser: Bool = false,
        userExcludedBundleIDs: [String] = [],
        userExcludedDomains: [String] = []
    ) -> Bool {
        match(
            bundleID: bundleID, appName: appName, url: url, windowTitle: windowTitle, isWebBrowser: isWebBrowser,
            userExcludedBundleIDs: userExcludedBundleIDs, userExcludedDomains: userExcludedDomains) != nil
    }

    /// The rule that excludes the given app, window or URL, or nil when none does.
    public static func match(
        bundleID: String?,
        appName: String?,
        url: String? = nil,
        windowTitle: String? = nil,
        isWebBrowser: Bool = false,
        userExcludedBundleIDs: [String] = [],
        userExcludedDomains: [String] = []
    ) -> ActivityExclusionMatch? {
        let normalizedBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedApp = appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        if normalizedBundle == "org.torproject.torbrowser" || normalizedApp == "tor browser" { return .privateWindow }
        if let windowTitle, isWebBrowser || isKnownBrowser(normalizedBundle),
            hasPrivateMarker(windowTitle, bundle: normalizedBundle)
        {
            return .privateWindow
        }

        if !normalizedBundle.isEmpty {
            if signInPromptBundleIDs.contains(normalizedBundle) { return .signInPrompt }
            if builtInExcludedBundleIDs.contains(normalizedBundle)
                || protectedBundlePrefixes.contains(where: normalizedBundle.hasPrefix)
            {
                return .passwordManager
            }
            if builtInExcludedAppNames.contains(where: {
                normalizedBundle.contains($0.replacingOccurrences(of: " ", with: ""))
            }) {
                return .passwordManager
            }
            for entry in userExcludedBundleIDs {
                let candidate = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !candidate.isEmpty else { continue }
                if normalizedBundle == candidate || normalizedApp == candidate { return .app }
            }
        }

        if !normalizedApp.isEmpty {
            if builtInExcludedExactAppNames.contains(normalizedApp) { return .passwordManager }
            if builtInExcludedAppNames.contains(where: { normalizedApp.contains($0) }) { return .passwordManager }
            for entry in userExcludedBundleIDs {
                let candidate = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !candidate.isEmpty else { continue }
                if normalizedApp == candidate { return .app }
            }
        }

        if let host = extractedHost(from: url) {
            if matchesAnyDomain(host: host, domains: builtInExcludedHosts) { return .passwordManager }
            if host.split(separator: ".").contains(where: { protectedHostLabels.contains(String($0)) })
                || protectedDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) })
            {
                return .domain(host)
            }
            if matchesAnyDomain(host: host, domains: userExcludedDomains) { return .domain(host) }
        }
        return nil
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

/// Shared `UserDefaults` storage for Context Awareness settings. The keys keep the feature's first name.
/// The watcher defaults to OFF so no capture, menu bar item, or SQLite database is created until opted in.
public struct ActivityWatcherPreferences: Sendable, Equatable {
    // MARK: - Static Variables

    public static let enabledKey = "ohm.activityWatcher.enabled"
    public static let showsMenuBarItemKey = "ohm.activityWatcher.showsMenuBarItem"
    public static let screenTextCaptureKey = "ohm.activityWatcher.screenTextCapture"
    public static let webPageCaptureKey = "ohm.activityWatcher.webPageCapture"
    public static let nativeAppCaptureKey = "ohm.activityWatcher.nativeAppCapture"
    public static let clipboardCaptureKey = "ohm.activityWatcher.clipboardCapture"
    public static let notificationsCaptureKey = "ohm.activityWatcher.notificationsCapture"
    public static let meetingAudioCaptureKey = "ohm.activityWatcher.meetingAudioCapture"
    public static let retentionDaysKey = "ohm.activityWatcher.retentionDays"
    public static let excludedAppsKey = "ohm.activityWatcher.excludedApps"
    public static let excludedDomainsKey = "ohm.activityWatcher.excludedDomains"
    public static let pausedUntilKey = "ohm.activityWatcher.pausedUntil"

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
    public var webPageCaptureEnabled: Bool
    public var nativeAppCaptureEnabled: Bool
    public var clipboardCaptureEnabled: Bool
    public var notificationsCaptureEnabled: Bool
    public var meetingAudioCaptureEnabled: Bool
    public var retentionPeriod: ActivityRetentionPeriod
    public var excludedApps: [String]
    public var excludedDomains: [String]
    /// When the person's pause ends. It is kept so a pause outlasts a relaunch.
    public var pausedUntil: Date?

    // MARK: - Initializers

    public init(
        isEnabled: Bool = false,
        showsMenuBarItem: Bool = false,
        screenTextCaptureEnabled: Bool = false,
        webPageCaptureEnabled: Bool = true,
        nativeAppCaptureEnabled: Bool = true,
        clipboardCaptureEnabled: Bool = false,
        notificationsCaptureEnabled: Bool = false,
        meetingAudioCaptureEnabled: Bool = false,
        retentionPeriod: ActivityRetentionPeriod = .sevenDays,
        excludedApps: [String] = [],
        excludedDomains: [String] = [],
        pausedUntil: Date? = nil
    ) {
        self.isEnabled = isEnabled
        self.showsMenuBarItem = showsMenuBarItem
        self.screenTextCaptureEnabled = screenTextCaptureEnabled
        self.webPageCaptureEnabled = webPageCaptureEnabled
        self.nativeAppCaptureEnabled = nativeAppCaptureEnabled
        self.clipboardCaptureEnabled = clipboardCaptureEnabled
        self.notificationsCaptureEnabled = notificationsCaptureEnabled
        self.meetingAudioCaptureEnabled = meetingAudioCaptureEnabled
        self.retentionPeriod = retentionPeriod
        self.excludedApps = excludedApps
        self.excludedDomains = excludedDomains
        self.pausedUntil = pausedUntil
    }

    // MARK: - Actions - Capture sources

    /// Web and native selections and drafts follow their originating app's setting.
    public func allows(_ kind: ContextCaptureKind, inBrowser: Bool) -> Bool {
        let enabled: [ContextCaptureKind: Bool] = [
            .webPage: webPageCaptureEnabled,
            .nativeApp: nativeAppCaptureEnabled,
            .draftInput: inBrowser ? webPageCaptureEnabled : nativeAppCaptureEnabled,
            .selection: inBrowser ? webPageCaptureEnabled : nativeAppCaptureEnabled,
            .clipboard: clipboardCaptureEnabled,
            .notification: notificationsCaptureEnabled,
            .meetingAudio: meetingAudioCaptureEnabled,
        ]
        return enabled[kind] ?? false
    }

    // MARK: - Actions - Pausing

    /// When the pause in effect at `now` ends, or nil while none is.
    public func pauseEnd(at now: Date = Date()) -> Date? {
        pausedUntil.flatMap { $0 > now ? $0 : nil }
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
            webPageCaptureEnabled: defaults.object(forKey: webPageCaptureKey) as? Bool ?? true,
            nativeAppCaptureEnabled: defaults.object(forKey: nativeAppCaptureKey) as? Bool ?? true,
            clipboardCaptureEnabled: defaults.object(forKey: clipboardCaptureKey) as? Bool ?? false,
            notificationsCaptureEnabled: defaults.object(forKey: notificationsCaptureKey) as? Bool ?? false,
            meetingAudioCaptureEnabled: defaults.object(forKey: meetingAudioCaptureKey) as? Bool ?? false,
            retentionPeriod: period,
            excludedApps: defaults.stringArray(forKey: excludedAppsKey) ?? [],
            excludedDomains: defaults.stringArray(forKey: excludedDomainsKey) ?? [],
            pausedUntil: defaults.object(forKey: pausedUntilKey) as? Date
        )
    }

    public func save(to defaults: UserDefaults = ActivityWatcherPreferences.sharedDefaults, notify: Bool = true) {
        defaults.set(isEnabled, forKey: Self.enabledKey)
        defaults.set(showsMenuBarItem, forKey: Self.showsMenuBarItemKey)
        defaults.set(screenTextCaptureEnabled, forKey: Self.screenTextCaptureKey)
        defaults.set(webPageCaptureEnabled, forKey: Self.webPageCaptureKey)
        defaults.set(nativeAppCaptureEnabled, forKey: Self.nativeAppCaptureKey)
        defaults.set(clipboardCaptureEnabled, forKey: Self.clipboardCaptureKey)
        defaults.set(notificationsCaptureEnabled, forKey: Self.notificationsCaptureKey)
        defaults.set(meetingAudioCaptureEnabled, forKey: Self.meetingAudioCaptureKey)
        defaults.set(retentionPeriod.rawValue, forKey: Self.retentionDaysKey)
        defaults.set(excludedApps, forKey: Self.excludedAppsKey)
        defaults.set(excludedDomains, forKey: Self.excludedDomainsKey)
        defaults.set(pausedUntil, forKey: Self.pausedUntilKey)
        if notify {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            #if os(macOS)
                DistributedNotificationCenter.default().post(name: Self.didChangeNotification, object: nil)
            #endif
        }
    }
}
