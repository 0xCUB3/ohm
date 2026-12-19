import Foundation

// MARK: - Provider Settings & Multi-Mac Sync Models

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
        isAdded: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.baseKindID = baseKindID
        self.displayNameOverride = displayNameOverride
        self.defaultModelID = defaultModelID
        self.defaultEffortID = defaultEffortID
        self.customBinaryPath = customBinaryPath
        self.customArguments = customArguments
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
        isAdded = try c.decodeIfPresent(Bool.self, forKey: .isAdded) ?? false
    }
}

/// On-disk provider preferences shared by `Ohm.app` and headless `ohmd` on one Mac.
public struct MacProviderSettingsData: Codable, Sendable, Equatable {
    public var defaultProviderID: String?
    public var providers: [String: ProviderUserConfig]
    /// Preserves display order for user-added / custom provider instances.
    public var addedOrder: [String]

    public init(
        defaultProviderID: String? = nil,
        providers: [String: ProviderUserConfig] = [:],
        addedOrder: [String] = []
    ) {
        self.defaultProviderID = defaultProviderID
        self.providers = providers
        self.addedOrder = addedOrder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultProviderID = try c.decodeIfPresent(String.self, forKey: .defaultProviderID)
        providers = try c.decodeIfPresent([String: ProviderUserConfig].self, forKey: .providers) ?? [:]
        addedOrder = try c.decodeIfPresent([String].self, forKey: .addedOrder) ?? []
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
        models = try c.decodeIfPresent([RemoteProviderModel].self, forKey: .models) ?? []
    }

    /// Quiet single-line status shown under the provider name in Settings.
    public var compactStatusLine: String {
        if !isInstalled { return "Not installed" }
        if !isEnabled { return "Disabled" }
        switch authStatus {
        case "authenticated":
            if let authDetail, !authDetail.isEmpty {
                return "Authenticated · \(authDetail)"
            }
            return "Authenticated"
        case "unauthenticated":
            if let signInHint, !signInHint.isEmpty {
                return "Not signed in · \(signInHint)"
            }
            return "Not signed in"
        default:
            return "Installed"
        }
    }

    public var isReadyToRun: Bool {
        isInstalled && isEnabled && (authStatus == "authenticated" || authStatus == "unknown")
    }
}

/// Snapshot of a Mac's visible CLI providers, configuration, and `+ Add provider` catalog.
public struct RemoteProviderSettingsSnapshot: Codable, Sendable, Equatable {
    public let checkedAt: Date
    public let defaultProviderID: String?
    public let providers: [RemoteProviderStatus]
    public let catalog: [RemoteProviderCatalogEntry]

    public init(
        checkedAt: Date = Date(),
        defaultProviderID: String? = nil,
        providers: [RemoteProviderStatus] = [],
        catalog: [RemoteProviderCatalogEntry] = []
    ) {
        self.checkedAt = checkedAt
        self.defaultProviderID = defaultProviderID
        self.providers = providers
        self.catalog = catalog
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        checkedAt = try c.decodeIfPresent(Date.self, forKey: .checkedAt) ?? Date()
        defaultProviderID = try c.decodeIfPresent(String.self, forKey: .defaultProviderID)
        providers = try c.decodeIfPresent([RemoteProviderStatus].self, forKey: .providers) ?? []
        catalog = try c.decodeIfPresent([RemoteProviderCatalogEntry].self, forKey: .catalog) ?? []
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
    /// Empty string clears the custom CLI binary path; nil leaves it unchanged.
    public var customBinaryPath: String?
    public var customArguments: [String]?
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
        customBinaryPath: String? = nil,
        customArguments: [String]? = nil,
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
        self.customBinaryPath = customBinaryPath
        self.customArguments = customArguments
        self.addProviderKindID = addProviderKindID
        self.removeProvider = removeProvider
        self.resetProvider = resetProvider
    }
}
