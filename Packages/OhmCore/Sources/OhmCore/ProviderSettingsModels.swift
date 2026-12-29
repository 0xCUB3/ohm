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

    public var usesBrowser: Bool { self == .oauthPersonal || self == .oauthBusiness }
    public var supportsAPIKey: Bool { self == .geminiAPIKey || self == .agentPlatform }
    public var supportsGCP: Bool { self == .oauthBusiness || self == .agentPlatform }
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
        isEnabled: Bool = true, baseKindID: String? = nil, displayNameOverride: String? = nil,
        defaultModelID: String? = nil, defaultEffortID: String? = nil, customBinaryPath: String? = nil,
        customArguments: [String]? = nil, authMethod: String? = nil, homePath: String? = nil,
        gcpProject: String? = nil, gcpLocation: String? = nil, apiKey: String? = nil, isAdded: Bool = false
    ) {
        (self.isEnabled, self.baseKindID, self.displayNameOverride) = (isEnabled, baseKindID, displayNameOverride)
        (self.defaultModelID, self.defaultEffortID) = (defaultModelID, defaultEffortID)
        (self.customBinaryPath, self.customArguments, self.authMethod) = (customBinaryPath, customArguments, authMethod)
        (self.homePath, self.gcpProject, self.gcpLocation) = (homePath, gcpProject, gcpLocation)
        (self.apiKey, self.isAdded) = (apiKey, isAdded)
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
    /// Display order for user-added / custom provider instances.
    public var addedOrder: [String]
    /// Who names the chats this Mac runs; nil until the person chooses.
    public var titleChoice: ChatTitleChoice?

    public init(
        defaultProviderID: String? = nil, providers: [String: ProviderUserConfig] = [:],
        addedOrder: [String] = [], titleChoice: ChatTitleChoice? = nil
    ) {
        (self.defaultProviderID, self.providers, self.addedOrder, self.titleChoice) =
            (defaultProviderID, providers, addedOrder, titleChoice)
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
        id: String, title: String, symbol: String, defaultBinary: String,
        defaultArguments: [String] = [], supportsCustomArguments: Bool = true
    ) {
        (self.id, self.title, self.symbol, self.defaultBinary) = (id, title, symbol, defaultBinary)
        (self.defaultArguments, self.supportsCustomArguments) = (defaultArguments, supportsCustomArguments)
    }
}

public struct RemoteProviderEffort: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        (self.id, self.title) = (id, title)
    }
}

public struct RemoteProviderModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let efforts: [RemoteProviderEffort]
    public let defaultEffortID: String?
    public let isDefault: Bool

    public init(
        id: String, title: String, efforts: [RemoteProviderEffort] = [],
        defaultEffortID: String? = nil, isDefault: Bool = false
    ) {
        (self.id, self.title, self.efforts, self.defaultEffortID, self.isDefault) =
            (id, title, efforts, defaultEffortID, isDefault)
    }
}

/// How an agent's CLI on a Mac stands, sent by raw value.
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

    /// Whether the agent answered, where the others only mean it is worth asking again.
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
        guard let detail, !detail.isEmpty else { return title }
        return "\(title) · \(detail)"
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
        id: String, baseKindID: String? = nil, title: String, displayNameOverride: String? = nil, symbol: String,
        isInstalled: Bool, isEnabled: Bool, version: String? = nil, authStatus: String = "unknown",
        authDetail: String? = nil, signInHint: String? = nil, detectedBinaryPath: String? = nil,
        customBinaryPath: String? = nil, defaultArguments: [String] = [], customArguments: [String]? = nil,
        supportsCustomArguments: Bool = false, isRemovable: Bool = false, defaultModelID: String? = nil,
        defaultEffortID: String? = nil, authMethod: String? = nil, homePath: String? = nil, gcpProject: String? = nil,
        gcpLocation: String? = nil, hasAPIKey: Bool = false, models: [RemoteProviderModel] = []
    ) {
        (self.id, self.baseKindID, self.title, self.displayNameOverride, self.symbol) =
            (id, baseKindID ?? id, title, displayNameOverride, symbol)
        (self.isInstalled, self.isEnabled, self.version, self.authStatus) =
            (isInstalled, isEnabled, version, authStatus)
        (self.authDetail, self.signInHint, self.detectedBinaryPath, self.customBinaryPath) =
            (authDetail, signInHint, detectedBinaryPath, customBinaryPath)
        (self.defaultArguments, self.customArguments, self.supportsCustomArguments, self.isRemovable) =
            (defaultArguments, customArguments, supportsCustomArguments, isRemovable)
        (self.defaultModelID, self.defaultEffortID, self.authMethod, self.homePath) =
            (defaultModelID, defaultEffortID, authMethod, homePath)
        (self.gcpProject, self.gcpLocation, self.hasAPIKey, self.models) =
            (gcpProject, gcpLocation, hasAPIKey, models)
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

    public var isReadyToRun: Bool { isEnabled && state.isReady }

    /// Copy with host-local filesystem paths, custom arguments, auth details, and cloud project IDs stripped.
    public func redactedForRemote() -> RemoteProviderStatus {
        RemoteProviderStatus(
            id: id, baseKindID: baseKindID, title: title, displayNameOverride: displayNameOverride, symbol: symbol,
            isInstalled: isInstalled, isEnabled: isEnabled, version: version, authStatus: authStatus,
            signInHint: signInHint, defaultArguments: defaultArguments,
            supportsCustomArguments: supportsCustomArguments, isRemovable: isRemovable, defaultModelID: defaultModelID,
            defaultEffortID: defaultEffortID, authMethod: authMethod, hasAPIKey: hasAPIKey, models: models)
    }
}

/// How far a Mac lets its agents go without its owner.
public struct AskPermissions: Codable, Sendable, Equatable {
    public var dial: TrustDialMode
    /// Whether Ask edits files and runs commands in a chat's folder without asking.
    public var editsFiles: Bool

    /// Whether agents work in a chat's folder without asking.
    public var worksFreely: Bool {
        AgentPermissions(mode: dial).folder(true, isPrivateSpace: false).changes
    }

    public init(dial: TrustDialMode, editsFiles: Bool) {
        (self.dial, self.editsFiles) = (dial, editsFiles)
    }
}

/// Snapshot of a Mac's visible CLI providers, configuration, and `+ Add provider` catalog.
public struct RemoteProviderSettingsSnapshot: Codable, Sendable, Equatable {
    public let checkedAt: Date
    public let defaultProviderID: String?
    public let providers: [RemoteProviderStatus]
    public let catalog: [RemoteProviderCatalogEntry]
    /// True while answering with cached status and still probing; nil from older Macs.
    public let isRefreshing: Bool?
    /// Models that can name a chat, Automatic first; nil from older Macs.
    public let titleModels: [ChatTitleModel]?
    /// Who names the chats the Mac runs; nil from older Macs.
    public let titleChoice: ChatTitleChoice?
    /// How far the Mac lets its agents go; nil from older Macs or when Ohm is closed.
    public private(set) var permissions: AskPermissions?
    /// Live host load telemetry; nil from older Macs.
    public private(set) var hostLoad: DeviceHostLoad?

    public init(
        checkedAt: Date = Date(), defaultProviderID: String? = nil, providers: [RemoteProviderStatus] = [],
        catalog: [RemoteProviderCatalogEntry] = [], isRefreshing: Bool? = nil,
        titleModels: [ChatTitleModel]? = nil, titleChoice: ChatTitleChoice? = nil
    ) {
        (self.checkedAt, self.defaultProviderID, self.providers, self.catalog) =
            (checkedAt, defaultProviderID, providers, catalog)
        (self.isRefreshing, self.titleModels, self.titleChoice) = (isRefreshing, titleModels, titleChoice)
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
        hostLoad = (try? c.decodeIfPresent(DeviceHostLoad.self, forKey: .hostLoad)) ?? nil
    }

    public func with(_ permissions: AskPermissions?) -> RemoteProviderSettingsSnapshot {
        var snapshot = self
        snapshot.permissions = permissions
        return snapshot
    }

    public func with(hostLoad: DeviceHostLoad?) -> RemoteProviderSettingsSnapshot {
        var snapshot = self
        snapshot.hostLoad = hostLoad
        return snapshot
    }

    /// Patches that match this Mac to `base` (providers, chat titles, permissions), omitting Mac-local fields.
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

    /// Fills unchecked entries from `known` while the Mac is still refreshing.
    public func filled(from known: RemoteProviderSettingsSnapshot?) -> RemoteProviderSettingsSnapshot {
        guard isRefreshing == true, let known else { return self }
        var knownByID: [String: RemoteProviderStatus] = [:]
        for provider in known.providers where knownByID[provider.id] == nil { knownByID[provider.id] = provider }
        let found = Set(providers.map(\.id))
        return RemoteProviderSettingsSnapshot(
            checkedAt: checkedAt, defaultProviderID: defaultProviderID,
            providers: providers.map { $0.authStatus == "unknown" ? knownByID[$0.id] ?? $0 : $0 }
                + known.providers.filter { !found.contains($0.id) },
            catalog: catalog, isRefreshing: true,
            titleModels: titleModels?.isEmpty == false ? titleModels : known.titleModels, titleChoice: titleChoice
        ).with(permissions).with(hostLoad: hostLoad ?? known.hostLoad)
    }

    /// Copy safe to send over Device Link without leaking host paths, auth details, or cloud project IDs.
    public func redactedForRemote() -> RemoteProviderSettingsSnapshot {
        RemoteProviderSettingsSnapshot(
            checkedAt: checkedAt, defaultProviderID: defaultProviderID,
            providers: providers.map { $0.redactedForRemote() }, catalog: catalog,
            isRefreshing: isRefreshing, titleModels: titleModels, titleChoice: titleChoice
        ).with(permissions).with(hostLoad: hostLoad)
    }
}

public struct RemoteProviderSettingsRequest: Codable, Sendable, Equatable {
    public let forceRefresh: Bool

    public init(forceRefresh: Bool = false) { self.forceRefresh = forceRefresh }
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
    /// Adds a provider instance of this catalog kind.
    public var addProviderKindID: String?
    /// Removes the user-added or custom provider instance `providerID`.
    public var removeProvider: Bool?
    /// Clears display name, custom binary path, arguments, and model/effort overrides for `providerID`.
    public var resetProvider: Bool?

    public init(
        defaultProviderID: String? = nil, providerID: String? = nil, isEnabled: Bool? = nil,
        displayNameOverride: String? = nil, defaultModelID: String? = nil, defaultEffortID: String? = nil,
        titleChoice: ChatTitleChoice? = nil, trustDial: TrustDialMode? = nil, editsFiles: Bool? = nil,
        customBinaryPath: String? = nil, customArguments: [String]? = nil, authMethod: String? = nil,
        homePath: String? = nil, gcpProject: String? = nil, gcpLocation: String? = nil, apiKey: String? = nil,
        addProviderKindID: String? = nil, removeProvider: Bool? = nil, resetProvider: Bool? = nil
    ) {
        (self.defaultProviderID, self.providerID, self.isEnabled, self.displayNameOverride) =
            (defaultProviderID, providerID, isEnabled, displayNameOverride)
        (self.defaultModelID, self.defaultEffortID, self.titleChoice, self.trustDial, self.editsFiles) =
            (defaultModelID, defaultEffortID, titleChoice, trustDial, editsFiles)
        (self.customBinaryPath, self.customArguments, self.authMethod, self.homePath) =
            (customBinaryPath, customArguments, authMethod, homePath)
        (self.gcpProject, self.gcpLocation, self.apiKey) = (gcpProject, gcpLocation, apiKey)
        (self.addProviderKindID, self.removeProvider, self.resetProvider) =
            (addProviderKindID, removeProvider, resetProvider)
    }

    /// True when this patch changes runtime, credential, or enablement fields that invalidate warm sessions.
    public var affectsRuntime: Bool {
        customBinaryPath != nil || customArguments != nil || authMethod != nil || apiKey != nil || homePath != nil
            || gcpProject != nil || gcpLocation != nil || resetProvider == true || isEnabled == false
    }

    /// `current` with this patch's permissions in place of its own.
    public func permissions(from current: AskPermissions) -> AskPermissions {
        AskPermissions(dial: trustDial ?? current.dial, editsFiles: editsFiles ?? current.editsFiles)
    }

    /// The rest of the patch, which the Mac's provider settings keep.
    public var withoutPermissions: RemoteProviderSettingsPatch {
        var patch = self
        (patch.trustDial, patch.editsFiles) = (nil, nil)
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
