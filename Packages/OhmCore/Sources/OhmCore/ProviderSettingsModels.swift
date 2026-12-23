import Foundation

// MARK: - Provider Settings & Multi-Mac Sync Models

/// Supported authentication methods for Antigravity instances.
public enum AntigravityAuthMethod: String, CaseIterable, Codable, Sendable, Identifiable {
    case oauthPersonal = "oauth-personal"
    case oauthBusiness = "oauth-business"
    case geminiAPIKey = "gemini-api-key"
    case agentPlatform = "agent-platform"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .oauthPersonal: "Google account"
        case .oauthBusiness: "Gemini Enterprise"
        case .geminiAPIKey: "Gemini API key"
        case .agentPlatform: "Vertex AI / Agent Platform"
        }
    }

    public var symbol: String {
        switch self {
        case .oauthPersonal: "person.crop.circle"
        case .oauthBusiness: "building.2"
        case .geminiAPIKey: "key"
        case .agentPlatform: "cloud"
        }
    }

    public var usesBrowser: Bool {
        self == .oauthPersonal || self == .oauthBusiness
    }

    public var supportsAPIKey: Bool {
        self == .geminiAPIKey || self == .agentPlatform
    }

    public var supportsGCP: Bool {
        self == .oauthBusiness || self == .agentPlatform
    }
}

/// Persisted per-provider configuration on a Mac (`Application Support/Ohm/Ask/providers.json`).
public struct ProviderUserConfig: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    /// Canonical harness kind ID (`codex`, `claude`, `antigravity`, `pi`, `opencode`, `cursor`, `grok`, `kiro`, `muse`, `fx`, `custom`).
    public var baseKindID: String?
    public var displayNameOverride: String?
    public var defaultModelID: String?
    public var defaultEffortID: String?
    public var customBinaryPath: String?
    public var customArguments: [String]?
    /// Auth method identifier (for Antigravity: `oauth-personal`, `oauth-business`, `gemini-api-key`, `agent-platform`).
    public var authMethod: String?
    /// Custom CLI home/config directory (`CODEX_HOME` for Codex, `CLAUDE_CONFIG_DIR` for Claude).
    public var homePath: String?
    public var gcpProject: String?
    public var gcpLocation: String?
    /// Stored locally for API-key auth modes; never echoed in `RemoteProviderStatus`.
    public var apiKey: String?
    /// True when explicitly added by the user via `+ Add provider`.
    public var isAdded: Bool

    public init(
        isEnabled: Bool = true,
        baseKindID: String? = nil,
        displayNameOverride: String? = nil,
        defaultModelID: String? = nil,
        defaultEffortID: String? = nil,
        customBinaryPath: String? = nil,
        customArguments: [String]? = nil,
        authMethod: String? = nil,
        homePath: String? = nil,
        gcpProject: String? = nil,
        gcpLocation: String? = nil,
        apiKey: String? = nil,
        isAdded: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.baseKindID = baseKindID
        self.displayNameOverride = displayNameOverride
        self.defaultModelID = defaultModelID
        self.defaultEffortID = defaultEffortID
        self.customBinaryPath = customBinaryPath
        self.customArguments = customArguments
        self.authMethod = authMethod
        self.homePath = homePath
        self.gcpProject = gcpProject
        self.gcpLocation = gcpLocation
        self.apiKey = apiKey
        self.isAdded = isAdded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        baseKindID = try c.decodeIfPresent(String.self, forKey: .baseKindID)
        displayNameOverride = try c.decodeIfPresent(String.self, forKey: .displayNameOverride)
        defaultModelID = try c.decodeIfPresent(String.self, forKey: .defaultModelID)
        defaultEffortID = try c.decodeIfPresent(String.self, forKey: .defaultEffortID)
        customBinaryPath = try c.decodeIfPresent(String.self, forKey: .customBinaryPath)
        customArguments = try c.decodeIfPresent([String].self, forKey: .customArguments)
        authMethod = try c.decodeIfPresent(String.self, forKey: .authMethod)
        homePath = try c.decodeIfPresent(String.self, forKey: .homePath)
        gcpProject = try c.decodeIfPresent(String.self, forKey: .gcpProject)
        gcpLocation = try c.decodeIfPresent(String.self, forKey: .gcpLocation)
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey)
        isAdded = try c.decodeIfPresent(Bool.self, forKey: .isAdded) ?? false
    }
}

/// On-disk provider preferences shared by `Ohm.app` and headless `ohmd` on one Mac.
public struct MacProviderSettingsData: Codable, Sendable, Equatable {
    public var defaultProviderID: String?
    public var providers: [String: ProviderUserConfig]
    /// Preserves display order for user-added / custom provider instances.
    public var addedOrder: [String]
    /// Who names the chats this Mac runs; nil until the person chooses.
    public var titleChoice: ChatTitleChoice?

    public init(
        defaultProviderID: String? = nil,
        providers: [String: ProviderUserConfig] = [:],
        addedOrder: [String] = [],
        titleChoice: ChatTitleChoice? = nil
    ) {
        self.defaultProviderID = defaultProviderID
        self.providers = providers
        self.addedOrder = addedOrder
        self.titleChoice = titleChoice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultProviderID = try c.decodeIfPresent(String.self, forKey: .defaultProviderID)
        providers = try c.decodeIfPresent([String: ProviderUserConfig].self, forKey: .providers) ?? [:]
        addedOrder = try c.decodeIfPresent([String].self, forKey: .addedOrder) ?? []
        titleChoice = (try? c.decodeIfPresent(ChatTitleChoice.self, forKey: .titleChoice)) ?? nil
    }
}

/// One built-in harness entry in the `+ Add provider` catalog.
public struct RemoteProviderCatalogEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let symbol: String
    public let defaultBinary: String
    public let defaultArguments: [String]
    public let supportsCustomArguments: Bool

    public init(
        id: String,
        title: String,
        symbol: String,
        defaultBinary: String,
        defaultArguments: [String] = [],
        supportsCustomArguments: Bool = true
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.defaultBinary = defaultBinary
        self.defaultArguments = defaultArguments
        self.supportsCustomArguments = supportsCustomArguments
    }
}

public struct RemoteProviderEffort: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct RemoteProviderModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let efforts: [RemoteProviderEffort]
    public let defaultEffortID: String?
    public let isDefault: Bool

    public init(
        id: String,
        title: String,
        efforts: [RemoteProviderEffort] = [],
        defaultEffortID: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.title = title
        self.efforts = efforts
        self.defaultEffortID = defaultEffortID
        self.isDefault = isDefault
    }
}

/// How an agent's CLI on a Mac stands, the one state Settings shows. Sent by raw value.
public enum HarnessAuthStatus: String, Sendable, Codable, Equatable {
    case authenticated
    case configured
    case unauthenticated
    /// Not installed.
    case unavailable
    /// Installed, but it doesn't start. The detail says why.
    case broken
    /// Installed, but it didn't answer in time.
    case timedOut
    case unknown

    /// Whether the agent said something, where the others only mean it is worth asking again.
    public var isAnswer: Bool { self != .unknown && self != .timedOut }

    /// Whether a turn can start with it, as far as anyone knows.
    public var isReady: Bool {
        switch self {
        case .authenticated, .configured, .unknown, .timedOut: true
        case .unauthenticated, .unavailable, .broken: false
        }
    }

    fileprivate func line(detail: String?) -> String {
        let title =
            switch self {
            case .authenticated: "Signed in"
            case .configured: "Configured"
            case .unauthenticated: "Not signed in"
            case .unavailable: "Not installed"
            case .broken: "Installed, but it can't run"
            case .timedOut: "Installed · Didn't answer in time"
            case .unknown: "Installed"
            }
        return [title, detail].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

/// Live status + configuration of one CLI provider instance on a local or linked Mac.
public struct RemoteProviderStatus: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let baseKindID: String
    public let title: String
    public let displayNameOverride: String?
    public let symbol: String
    public let isInstalled: Bool
    public let isEnabled: Bool
    public let version: String?
    public let authStatus: String
    public let authDetail: String?
    public let signInHint: String?
    public let detectedBinaryPath: String?
    public let customBinaryPath: String?
    public let defaultArguments: [String]
    public let customArguments: [String]?
    public let supportsCustomArguments: Bool
    public let isRemovable: Bool
    public let defaultModelID: String?
    public let defaultEffortID: String?
    public let authMethod: String?
    public let homePath: String?
    public let gcpProject: String?
    public let gcpLocation: String?
    /// Indicates whether an API key is stored locally without ever echoing the secret.
    public let hasAPIKey: Bool
    public let models: [RemoteProviderModel]

    public init(
        id: String,
        baseKindID: String? = nil,
        title: String,
        displayNameOverride: String? = nil,
        symbol: String,
        isInstalled: Bool,
        isEnabled: Bool,
        version: String? = nil,
        authStatus: String = "unknown",
        authDetail: String? = nil,
        signInHint: String? = nil,
        detectedBinaryPath: String? = nil,
        customBinaryPath: String? = nil,
        defaultArguments: [String] = [],
        customArguments: [String]? = nil,
        supportsCustomArguments: Bool = false,
        isRemovable: Bool = false,
        defaultModelID: String? = nil,
        defaultEffortID: String? = nil,
        authMethod: String? = nil,
        homePath: String? = nil,
        gcpProject: String? = nil,
        gcpLocation: String? = nil,
        hasAPIKey: Bool = false,
        models: [RemoteProviderModel] = []
    ) {
        self.id = id
        self.baseKindID = baseKindID ?? id
        self.title = title
        self.displayNameOverride = displayNameOverride
        self.symbol = symbol
        self.isInstalled = isInstalled
        self.isEnabled = isEnabled
        self.version = version
        self.authStatus = authStatus
        self.authDetail = authDetail
        self.signInHint = signInHint
        self.detectedBinaryPath = detectedBinaryPath
        self.customBinaryPath = customBinaryPath
        self.defaultArguments = defaultArguments
        self.customArguments = customArguments
        self.supportsCustomArguments = supportsCustomArguments
        self.isRemovable = isRemovable
        self.defaultModelID = defaultModelID
        self.defaultEffortID = defaultEffortID
        self.authMethod = authMethod
        self.homePath = homePath
        self.gcpProject = gcpProject
        self.gcpLocation = gcpLocation
        self.hasAPIKey = hasAPIKey
        self.models = models
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        baseKindID = try c.decodeIfPresent(String.self, forKey: .baseKindID) ?? id
        title = try c.decode(String.self, forKey: .title)
        displayNameOverride = try c.decodeIfPresent(String.self, forKey: .displayNameOverride)
        symbol = try c.decode(String.self, forKey: .symbol)
        isInstalled = try c.decode(Bool.self, forKey: .isInstalled)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        authStatus = try c.decodeIfPresent(String.self, forKey: .authStatus) ?? "unknown"
        authDetail = try c.decodeIfPresent(String.self, forKey: .authDetail)
        signInHint = try c.decodeIfPresent(String.self, forKey: .signInHint)
        detectedBinaryPath = try c.decodeIfPresent(String.self, forKey: .detectedBinaryPath)
        customBinaryPath = try c.decodeIfPresent(String.self, forKey: .customBinaryPath)
        defaultArguments = try c.decodeIfPresent([String].self, forKey: .defaultArguments) ?? []
        customArguments = try c.decodeIfPresent([String].self, forKey: .customArguments)
        supportsCustomArguments = try c.decodeIfPresent(Bool.self, forKey: .supportsCustomArguments) ?? false
        isRemovable = try c.decodeIfPresent(Bool.self, forKey: .isRemovable) ?? false
        defaultModelID = try c.decodeIfPresent(String.self, forKey: .defaultModelID)
        defaultEffortID = try c.decodeIfPresent(String.self, forKey: .defaultEffortID)
        authMethod = try c.decodeIfPresent(String.self, forKey: .authMethod)
        homePath = try c.decodeIfPresent(String.self, forKey: .homePath)
        gcpProject = try c.decodeIfPresent(String.self, forKey: .gcpProject)
        gcpLocation = try c.decodeIfPresent(String.self, forKey: .gcpLocation)
        hasAPIKey = try c.decodeIfPresent(Bool.self, forKey: .hasAPIKey) ?? false
        models = try c.decodeIfPresent([RemoteProviderModel].self, forKey: .models) ?? []
    }

    /// Quiet single-line status shown under the provider name in Settings.
    public var compactStatusLine: String {
        if isInstalled, !isEnabled { return "Disabled" }
        return state.line(detail: state == .unknown && baseKindID == "antigravity" ? "Sign-in not checked" : authDetail)
    }

    public var state: HarnessAuthStatus {
        isInstalled ? HarnessAuthStatus(rawValue: authStatus) ?? .unknown : .unavailable
    }

    /// The model a new chat with the provider starts with.
    public var startingModel: RemoteProviderModel? {
        models.first { $0.id == defaultModelID } ?? models.first(where: \.isDefault) ?? models.first
    }

    public var isReadyToRun: Bool {
        isInstalled && isEnabled && state != .broken
            && (authStatus == "authenticated" || authStatus == "configured" || authStatus == "unknown")
    }

    /// Returns a copy with host-local filesystem paths, custom arguments, auth details, and cloud project IDs stripped.
    public func redactedForRemote() -> RemoteProviderStatus {
        RemoteProviderStatus(
            id: id,
            baseKindID: baseKindID,
            title: title,
            displayNameOverride: displayNameOverride,
            symbol: symbol,
            isInstalled: isInstalled,
            isEnabled: isEnabled,
            version: version,
            authStatus: authStatus,
            authDetail: nil,
            signInHint: signInHint,
            detectedBinaryPath: nil,
            customBinaryPath: nil,
            defaultArguments: defaultArguments,
            customArguments: nil,
            supportsCustomArguments: supportsCustomArguments,
            isRemovable: isRemovable,
            defaultModelID: defaultModelID,
            defaultEffortID: defaultEffortID,
            authMethod: authMethod,
            homePath: nil,
            gcpProject: nil,
            gcpLocation: nil,
            hasAPIKey: hasAPIKey,
            models: models
        )
    }
}

/// How far a Mac lets its agents go without its owner.
public struct AskPermissions: Codable, Sendable, Equatable {
    public var dial: TrustDialMode
    /// Whether agents may edit files and run commands in a project folder.
    public var editsFiles: Bool

    public init(dial: TrustDialMode, editsFiles: Bool) {
        self.dial = dial
        self.editsFiles = editsFiles
    }

    /// Whether agents may do something here that `other` keeps from them, which only the Mac's owner may allow.
    public func exceeds(_ other: AskPermissions) -> Bool {
        (editsFiles && !other.editsFiles) || TrustDialMode.strictest(dial, other.dial) != dial
    }
}

/// Snapshot of a Mac's visible CLI providers, configuration, and `+ Add provider` catalog.
public struct RemoteProviderSettingsSnapshot: Codable, Sendable, Equatable {
    public let checkedAt: Date
    public let defaultProviderID: String?
    public let providers: [RemoteProviderStatus]
    public let catalog: [RemoteProviderCatalogEntry]
    /// Whether the Mac answered with what it last knew and is still checking
    /// its agents, so asking again soon returns more. Nil from an older Mac.
    public let isRefreshing: Bool?
    /// The models that can name a chat, the one Automatic uses first. Nil
    /// from an older Mac.
    public let titleModels: [ChatTitleModel]?
    /// Who names the chats the Mac runs. Nil from an older Mac.
    public let titleChoice: ChatTitleChoice?
    /// How far the Mac lets its agents go. Nil from an older Mac, and from one without Ohm open.
    public private(set) var permissions: AskPermissions?

    public init(
        checkedAt: Date = Date(),
        defaultProviderID: String? = nil,
        providers: [RemoteProviderStatus] = [],
        catalog: [RemoteProviderCatalogEntry] = [],
        isRefreshing: Bool? = nil,
        titleModels: [ChatTitleModel]? = nil,
        titleChoice: ChatTitleChoice? = nil
    ) {
        self.checkedAt = checkedAt
        self.defaultProviderID = defaultProviderID
        self.providers = providers
        self.catalog = catalog
        self.isRefreshing = isRefreshing
        self.titleModels = titleModels
        self.titleChoice = titleChoice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        checkedAt = try c.decodeIfPresent(Date.self, forKey: .checkedAt) ?? Date()
        defaultProviderID = try c.decodeIfPresent(String.self, forKey: .defaultProviderID)
        providers = try c.decodeIfPresent([RemoteProviderStatus].self, forKey: .providers) ?? []
        catalog = try c.decodeIfPresent([RemoteProviderCatalogEntry].self, forKey: .catalog) ?? []
        isRefreshing = try c.decodeIfPresent(Bool.self, forKey: .isRefreshing)
        titleModels = try c.decodeIfPresent([ChatTitleModel].self, forKey: .titleModels)
        titleChoice = (try? c.decodeIfPresent(ChatTitleChoice.self, forKey: .titleChoice)) ?? nil
        permissions = (try? c.decodeIfPresent(AskPermissions.self, forKey: .permissions)) ?? nil
    }

    public func with(_ permissions: AskPermissions?) -> RemoteProviderSettingsSnapshot {
        var snapshot = self
        snapshot.permissions = permissions
        return snapshot
    }

    /// The changes that would set this Mac up as `base` is, one for each provider that differs, one for chat titles
    /// and one for permissions. Leaves out what only `base` has, and everything that belongs to one Mac alone, such
    /// as accounts, keys and paths.
    public func patches(toMatch base: RemoteProviderSettingsSnapshot) -> [RemoteProviderSettingsPatch] {
        var patches: [RemoteProviderSettingsPatch] = []
        for provider in providers where provider.isInstalled {
            guard let wanted = base.providers.first(where: { $0.id == provider.id && $0.isInstalled }) else { continue }
            var patch = RemoteProviderSettingsPatch(providerID: provider.id)
            if provider.isEnabled != wanted.isEnabled { patch.isEnabled = wanted.isEnabled }
            if let model = wanted.startingModel, provider.models.contains(where: { $0.id == model.id }) {
                if provider.startingModel?.id != model.id { patch.defaultModelID = model.id }
                let effort = wanted.defaultEffortID ?? model.defaultEffortID
                if (provider.defaultEffortID ?? provider.startingModel?.defaultEffortID) != effort {
                    patch.defaultEffortID = effort
                }
            }
            if patch != RemoteProviderSettingsPatch(providerID: provider.id) { patches.append(patch) }
        }
        if let mine = titleChoice, let wanted = base.titleChoice, mine != wanted {
            patches.append(RemoteProviderSettingsPatch(titleChoice: wanted))
        }
        if let mine = permissions, let wanted = base.permissions, mine != wanted {
            patches.append(
                RemoteProviderSettingsPatch(
                    trustDial: mine.dial == wanted.dial ? nil : wanted.dial,
                    editsFiles: mine.editsFiles == wanted.editsFiles ? nil : wanted.editsFiles))
        }
        return patches
    }

    /// This snapshot from a Mac still checking its agents, with what it hasn't checked yet as `known` last had it, so
    /// nothing the Mac offers disappears or changes while it looks.
    public func filled(from known: RemoteProviderSettingsSnapshot?) -> RemoteProviderSettingsSnapshot {
        guard isRefreshing == true, let known else { return self }
        let knownByID = Dictionary(known.providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let found = Set(providers.map(\.id))
        return RemoteProviderSettingsSnapshot(
            checkedAt: checkedAt,
            defaultProviderID: defaultProviderID,
            providers: providers.map { $0.authStatus == "unknown" ? knownByID[$0.id] ?? $0 : $0 }
                + known.providers.filter { !found.contains($0.id) },
            catalog: catalog,
            isRefreshing: true,
            titleModels: titleModels?.isEmpty == false ? titleModels : known.titleModels,
            titleChoice: titleChoice
        ).with(permissions)
    }

    /// Returns a copy safe to send over Device Link without leaking host paths, auth details, or cloud project IDs.
    public func redactedForRemote() -> RemoteProviderSettingsSnapshot {
        RemoteProviderSettingsSnapshot(
            checkedAt: checkedAt,
            defaultProviderID: defaultProviderID,
            providers: providers.map { $0.redactedForRemote() },
            catalog: catalog,
            isRefreshing: isRefreshing,
            titleModels: titleModels,
            titleChoice: titleChoice
        ).with(permissions)
    }
}

public struct RemoteProviderSettingsRequest: Codable, Sendable, Equatable {
    public let forceRefresh: Bool

    public init(forceRefresh: Bool = false) {
        self.forceRefresh = forceRefresh
    }
}

/// Minimal patch applied to a Mac's provider settings locally or over `OhmDeviceLink`.
public struct RemoteProviderSettingsPatch: Codable, Sendable, Equatable {
    public var defaultProviderID: String?
    public var providerID: String?
    public var isEnabled: Bool?
    public var displayNameOverride: String?
    public var defaultModelID: String?
    public var defaultEffortID: String?
    /// Who names the chats the Mac runs.
    public var titleChoice: ChatTitleChoice?
    public var trustDial: TrustDialMode?
    /// Whether agents may edit files and run commands in a project folder.
    public var editsFiles: Bool?
    /// Empty string clears the custom CLI binary path; nil leaves it unchanged.
    public var customBinaryPath: String?
    public var customArguments: [String]?
    /// Auth method identifier; empty string resets to provider default.
    public var authMethod: String?
    /// Custom config home directory (`CODEX_HOME` / `CLAUDE_CONFIG_DIR`); empty string clears.
    public var homePath: String?
    /// GCP project for Antigravity enterprise / agent-platform auth; empty string clears.
    public var gcpProject: String?
    /// GCP location for Antigravity enterprise / agent-platform auth; empty string clears.
    public var gcpLocation: String?
    /// Write-only API key update; empty string clears the stored key, nil leaves unchanged.
    public var apiKey: String?
    /// Adds a provider instance of this catalog kind (`codex`, `claude`, `antigravity`, `pi`, `opencode`, `cursor`, `grok`, `kiro`, `muse`, `fx`, or `custom`).
    public var addProviderKindID: String?
    /// When true, removes the user-added or custom provider instance `providerID`.
    public var removeProvider: Bool?
    /// When true, clears display name, custom binary path, arguments, and model/effort overrides for `providerID`.
    public var resetProvider: Bool?

    public init(
        defaultProviderID: String? = nil,
        providerID: String? = nil,
        isEnabled: Bool? = nil,
        displayNameOverride: String? = nil,
        defaultModelID: String? = nil,
        defaultEffortID: String? = nil,
        titleChoice: ChatTitleChoice? = nil,
        trustDial: TrustDialMode? = nil,
        editsFiles: Bool? = nil,
        customBinaryPath: String? = nil,
        customArguments: [String]? = nil,
        authMethod: String? = nil,
        homePath: String? = nil,
        gcpProject: String? = nil,
        gcpLocation: String? = nil,
        apiKey: String? = nil,
        addProviderKindID: String? = nil,
        removeProvider: Bool? = nil,
        resetProvider: Bool? = nil
    ) {
        self.defaultProviderID = defaultProviderID
        self.providerID = providerID
        self.isEnabled = isEnabled
        self.displayNameOverride = displayNameOverride
        self.defaultModelID = defaultModelID
        self.defaultEffortID = defaultEffortID
        self.titleChoice = titleChoice
        self.trustDial = trustDial
        self.editsFiles = editsFiles
        self.customBinaryPath = customBinaryPath
        self.customArguments = customArguments
        self.authMethod = authMethod
        self.homePath = homePath
        self.gcpProject = gcpProject
        self.gcpLocation = gcpLocation
        self.apiKey = apiKey
        self.addProviderKindID = addProviderKindID
        self.removeProvider = removeProvider
        self.resetProvider = resetProvider
    }

    /// True when this patch changes runtime, credential, or enablement fields that invalidate warm sessions.
    public var affectsRuntime: Bool {
        customBinaryPath != nil || customArguments != nil || authMethod != nil
            || apiKey != nil || homePath != nil || gcpProject != nil || gcpLocation != nil
            || resetProvider == true || isEnabled == false
    }

    /// `current` with this patch's permissions in place of its own.
    public func permissions(from current: AskPermissions) -> AskPermissions {
        AskPermissions(dial: trustDial ?? current.dial, editsFiles: editsFiles ?? current.editsFiles)
    }

    /// The rest of the patch, which the Mac's provider settings keep.
    public var withoutPermissions: RemoteProviderSettingsPatch {
        var patch = self
        patch.trustDial = nil
        patch.editsFiles = nil
        return patch
    }

    /// Host-local fields present in this patch that must never be modified over Device Link.
    public var localOnlyRemoteFields: [String] {
        var fields: [String] = []
        if customBinaryPath != nil { fields.append("customBinaryPath") }
        if customArguments != nil { fields.append("customArguments") }
        if homePath != nil { fields.append("homePath") }
        if apiKey != nil { fields.append("apiKey") }
        if addProviderKindID != nil { fields.append("addProviderKindID") }
        if removeProvider != nil { fields.append("removeProvider") }
        if authMethod != nil { fields.append("authMethod") }
        if gcpProject != nil { fields.append("gcpProject") }
        if gcpLocation != nil { fields.append("gcpLocation") }
        if resetProvider == true { fields.append("resetProvider") }
        return fields
    }
}
