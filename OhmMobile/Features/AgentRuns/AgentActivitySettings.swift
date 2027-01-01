import Foundation

#if os(iOS)
    import Security
#endif

/// User-configurable behavior, privacy, and content choices for the Live Activity and pushed agent updates.
/// Shared across the app, widget extension, and notification service extension.
struct AgentActivitySettings: Codable, Hashable, Sendable {
    // MARK: - Types

    enum Trigger: String, Codable, CaseIterable, Identifiable, Sendable {
        case anyRunning
        case needsAttention
        case thisDevice

        var id: String { rawValue }

        var title: String {
            switch self {
            case .anyRunning: String(localized: "Any agent at work")
            case .needsAttention: String(localized: "Only when one needs you")
            case .thisDevice: String(localized: "Chats started or opened here")
            }
        }
    }

    enum Layout: String, Codable, CaseIterable, Identifiable, Sendable {
        case list
        case single

        var id: String { rawValue }

        var title: String {
            switch self {
            case .list: String(localized: "Lead and list")
            case .single: String(localized: "One agent")
            }
        }
    }

    enum DoneDuration: String, Codable, CaseIterable, Identifiable, Sendable {
        case off
        case oneMinute
        case fiveMinutes
        case fifteenMinutes
        case oneHour

        var id: String { rawValue }

        var seconds: TimeInterval {
            switch self {
            case .off: 0
            case .oneMinute: 60
            case .fiveMinutes: 5 * 60
            case .fifteenMinutes: AgentRun.outcomeLife
            case .oneHour: 60 * 60
            }
        }

        var title: String {
            switch self {
            case .off: String(localized: "Remove right away")
            case .oneMinute: String(localized: "1 minute")
            case .fiveMinutes: String(localized: "5 minutes")
            case .fifteenMinutes: String(localized: "15 minutes")
            case .oneHour: String(localized: "1 hour")
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, trigger, layout, hideContent
        case showsStatusText, showsTitle, showsProject, showsMac, showsModel, showsElapsed, showsSteps
        case doneDuration
    }

    // MARK: - Static Variables

    static let standard = AgentActivitySettings()
    static let storageKey = "ohm.liveActivity.settings"
    static let engagedChatsKey = "ohm.liveActivity.engagedChats"
    private static let clankerModeKey = "ohm.agentNotifications.clankerMode"
    private static let pairedMacsKey = "ohm.agentNotifications.pairedMacs"
    private static let sharedPreferenceService = "app.ohm.browser.preferences"

    // MARK: - Variables

    var isEnabled = true
    var trigger: Trigger = .anyRunning
    var layout: Layout = .list
    /// Hides chat titles, messages, project, Mac, model, steps, and quick-answer text on the Lock Screen and in
    /// pushed notifications.
    var hideContent = false
    var showsStatusText = true
    var showsTitle = true
    var showsProject = true
    var showsMac = true
    var showsModel = true
    var showsElapsed = true
    var showsSteps = true
    var doneDuration: DoneDuration = .fifteenMinutes

    var effectiveShowsTitle: Bool { !hideContent && showsTitle }
    var effectiveShowsStatusText: Bool { !hideContent && showsStatusText }
    var effectiveShowsProject: Bool { !hideContent && showsProject }
    var effectiveShowsMac: Bool { !hideContent && showsMac }
    var effectiveShowsModel: Bool { !hideContent && showsModel }
    var effectiveShowsSteps: Bool { !hideContent && showsSteps }
    var effectiveShowsElapsed: Bool { showsElapsed }

    // MARK: - Initializers

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Self.standard
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? fallback.isEnabled
        trigger = try container.decodeIfPresent(Trigger.self, forKey: .trigger) ?? fallback.trigger
        layout = try container.decodeIfPresent(Layout.self, forKey: .layout) ?? fallback.layout
        hideContent = try container.decodeIfPresent(Bool.self, forKey: .hideContent) ?? fallback.hideContent
        showsStatusText =
            try container.decodeIfPresent(Bool.self, forKey: .showsStatusText) ?? fallback.showsStatusText
        showsTitle = try container.decodeIfPresent(Bool.self, forKey: .showsTitle) ?? fallback.showsTitle
        showsProject = try container.decodeIfPresent(Bool.self, forKey: .showsProject) ?? fallback.showsProject
        showsMac = try container.decodeIfPresent(Bool.self, forKey: .showsMac) ?? fallback.showsMac
        showsModel = try container.decodeIfPresent(Bool.self, forKey: .showsModel) ?? fallback.showsModel
        showsElapsed = try container.decodeIfPresent(Bool.self, forKey: .showsElapsed) ?? fallback.showsElapsed
        showsSteps = try container.decodeIfPresent(Bool.self, forKey: .showsSteps) ?? fallback.showsSteps
        doneDuration = try container.decodeIfPresent(DoneDuration.self, forKey: .doneDuration) ?? fallback.doneDuration
    }

    // MARK: - Actions - Filtering & Redaction

    /// Whether `run` qualifies to appear under the chosen `trigger`.
    func includes(_ run: AgentRun, engagedChatIDs: Set<UUID>) -> Bool {
        switch trigger {
        case .anyRunning:
            true
        case .needsAttention:
            run.state == .needsYou || run.state == .failed
        case .thisDevice:
            engagedChatIDs.contains(run.id) || (run.parentSessionID.map(engagedChatIDs.contains) ?? false)
        }
    }

    /// Filters `reports` by `trigger` while keeping each Mac's report metadata intact so absent runs settle cleanly.
    func filter(_ reports: [AgentRunReport], engagedChatIDs: Set<UUID>) -> [AgentRunReport] {
        guard trigger != .anyRunning else { return reports }
        return reports.map { report in
            AgentRunReport(
                macID: report.macID,
                runs: report.runs.filter { includes($0, engagedChatIDs: engagedChatIDs) },
                writtenAt: report.writtenAt)
        }
    }

    /// Removes every hidden field from `run` so excluded data never enters the Live Activity or a notification.
    func redacted(_ run: AgentRun) -> AgentRun {
        var copy = run
        if hideContent {
            copy = copy.redacted
            copy.macName = ""
        } else {
            if !showsTitle { copy.title = "" }
            if !showsStatusText {
                copy.words = ""
                copy.question = copy.question.map { .init(id: $0.id, summary: "", takesYesOrNo: $0.takesYesOrNo) }
            }
            if !showsProject { copy.workspaceName = nil }
            if !showsMac { copy.macName = "" }
            if !showsModel { copy.providerTitle = nil }
            if !showsSteps { copy.stepCount = nil }
        }
        if !showsElapsed {
            copy.startedAt = copy.changedAt
            copy.waited = nil
        }
        return copy
    }

    // MARK: - Actions - Persistence

    static func load(from defaults: UserDefaults = .standard) -> AgentActivitySettings {
        guard let data = defaults.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode(AgentActivitySettings.self, from: data)
        else { return .standard }
        return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    /// Reads the shared Keychain copy written by OhmMobile so extensions apply the same privacy choices.
    static func loadShared() -> AgentActivitySettings { sharedValue(for: storageKey) ?? .standard }

    func writeShared() { Self.writeShared(self, for: Self.storageKey) }

    static var sharedClankerMode: Bool {
        get { sharedValue(for: clankerModeKey) ?? false }
        set { writeShared(newValue, for: clankerModeKey) }
    }

    /// The extension shares the account's CloudKit zone but only this device's pairings can call here.
    static var sharedMacIDs: Set<UUID>? { sharedValue(for: pairedMacsKey) }

    static func shareMacIDs(_ ids: Set<UUID>) { writeShared(ids, for: pairedMacsKey) }

    private static func sharedValue<Value: Decodable>(for key: String) -> Value? {
        #if os(iOS)
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: sharedPreferenceService,
                kSecAttrAccount: key,
                kSecReturnData: true,
                kSecMatchLimit: kSecMatchLimitOne,
            ]
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            guard status == errSecSuccess, let data = item as? Data else { return nil }
            return try? JSONDecoder().decode(Value.self, from: data)
        #else
            return nil
        #endif
    }

    private static func writeShared(_ value: some Encodable, for key: String) {
        #if os(iOS)
            guard let data = try? JSONEncoder().encode(value) else { return }
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: Self.sharedPreferenceService,
                kSecAttrAccount: key,
            ]
            let attributes: [CFString: Any] = [
                kSecValueData: data,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                var add = query
                add[kSecValueData] = data
                add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                _ = SecItemAdd(add as CFDictionary, nil)
            }
        #endif
    }
}
