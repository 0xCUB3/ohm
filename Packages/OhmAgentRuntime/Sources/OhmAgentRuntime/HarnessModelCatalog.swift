import Foundation
import OhmCore

public struct HarnessModel: Sendable, Hashable, Identifiable, Codable {
    public let id: String
    public let name: String
    public let efforts: [HarnessReasoningEffort]
    public let defaultEffort: HarnessReasoningEffort
    public let supportsFast: Bool
    public let fastTierID: String?
    public let isDefault: Bool

    public init(
        id: String,
        name: String,
        efforts: [HarnessReasoningEffort],
        defaultEffort: HarnessReasoningEffort,
        supportsFast: Bool = false,
        fastTierID: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.supportsFast = supportsFast
        self.fastTierID = fastTierID ?? (supportsFast ? "priority" : nil)
        self.isDefault = isDefault
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        efforts = try c.decode([HarnessReasoningEffort].self, forKey: .efforts)
        defaultEffort = try c.decode(HarnessReasoningEffort.self, forKey: .defaultEffort)
        supportsFast = try c.decodeIfPresent(Bool.self, forKey: .supportsFast) ?? false
        fastTierID = try c.decodeIfPresent(String.self, forKey: .fastTierID) ?? (supportsFast ? "priority" : nil)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }
}

public enum OnDeviceModelStatus: Sendable, Equatable {
    case ready
    case unavailable(reason: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var statusLabel: String {
        switch self {
        case .ready: return "Ready"
        case .unavailable(let reason):
            let lower = reason.lowercased()
            if lower.contains("system settings") { return "Off in System Settings" }
            if lower.contains("downloading") { return "Downloading" }
            return "Unavailable"
        }
    }

    public var excerptReason: String {
        switch self {
        case .ready:
            return ""
        case .unavailable(let reason):
            let lower = reason.lowercased()
            if lower.contains("system settings") {
                return "Apple Intelligence is off, so Ask will quote page excerpts."
            }
            if lower.contains("downloading") {
                return "Apple Intelligence is still downloading, so Ask will quote page excerpts."
            }
            if lower.contains("doesn't support") || lower.contains("not eligible") {
                return "This Mac doesn't support Apple Intelligence, so Ask will quote page excerpts."
            }
            return "Apple Intelligence isn't ready, so Ask will quote page excerpts."
        }
    }
}

public struct HarnessModelCatalog: Sendable, Equatable {
    public var codexModels: [HarnessModel]
    public var acpModelsByAgent: [String: [HarnessModel]]
    public var claudeResolvedNames: [String: String]
    public var providerConfigs: [String: HarnessProviderConfig]

    public init(
        codexModels: [HarnessModel] = HarnessModelCatalog.defaultCodexModels,
        acpModelsByAgent: [String: [HarnessModel]] = [:],
        claudeResolvedNames: [String: String] = [:],
        providerConfigs: [String: HarnessProviderConfig] = [:]
    ) {
        self.codexModels = codexModels
        self.acpModelsByAgent = acpModelsByAgent
        self.claudeResolvedNames = claudeResolvedNames
        self.providerConfigs = providerConfigs
    }

    public static let claudeModels: [HarnessModel] = [
        HarnessModel(
            id: "fable",
            name: "Fable 5.2",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .high,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "sonnet",
            name: "Sonnet 5.5",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .high,
            supportsFast: false,
            isDefault: true
        ),
        HarnessModel(
            id: "opus",
            name: "Opus 5.5",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "haiku",
            name: "Haiku 5.5",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: false,
            isDefault: false
        ),
    ]

    /// Fallback Codex inventory before `model/list` returns or when Codex hasn't been probed yet.
    public static let defaultCodexModels: [HarnessModel] = [
        HarnessModel(
            id: "gpt-6.2-sol",
            name: "GPT-6.2 Sol",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: true
        ),
        HarnessModel(
            id: "gpt-6.2-astra",
            name: "GPT-6.2 Astra",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6.1-terra",
            name: "GPT-6.1 Terra",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6.1-sol",
            name: "GPT-6.1 Sol",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6-astra",
            name: "GPT-6 Astra",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6-luna",
            name: "GPT-6 Luna",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-5.4",
            name: "GPT-5.4",
            efforts: [.off, .low, .medium, .high, .xhigh],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
    ]

    /// Fallback ACP provider catalogs matching T3 Code's providers before live ACP discovery responds.
    public static let defaultACPModelsByProvider: [String: [HarnessModel]] = [
        "antigravity": [
            HarnessModel(
                id: "gemini-4-neon", name: "Gemini 4 Neon", efforts: [.off, .low, .medium, .high, .xhigh],
                defaultEffort: .high, isDefault: true),
            HarnessModel(
                id: "gemini-4-carbon", name: "Gemini 4 Carbon", efforts: [.off, .low, .medium, .high],
                defaultEffort: .high),
            HarnessModel(
                id: "gemini-4-argon", name: "Gemini 4 Argon", efforts: [.off, .low, .medium, .high],
                defaultEffort: .high),
            HarnessModel(
                id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", efforts: [.off, .low, .medium, .high, .xhigh],
                defaultEffort: .high),
            HarnessModel(
                id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", efforts: [.off, .low, .medium, .high],
                defaultEffort: .medium),
        ],
        "grok": [
            HarnessModel(id: "grok-build", name: "Grok Build", efforts: [], defaultEffort: .low, isDefault: true)
        ],
        "fx": [
            HarnessModel(
                id: "default", name: "fx Default", efforts: [.off, .low, .medium, .high, .xhigh, .max],
                defaultEffort: .medium, isDefault: true)
        ],
        "kiro": [
            HarnessModel(
                id: "default", name: "Kiro Default", efforts: [.off, .low, .medium, .high], defaultEffort: .medium,
                isDefault: true)
        ],
        "pi": [
            HarnessModel(
                id: "default", name: "Pi Default", efforts: [.off, .low, .medium, .high], defaultEffort: .medium,
                isDefault: true)
        ],
    ]

    /// `"claude-sonnet-5-5"` -> `"Sonnet 5.5"`; strips date and bracket suffixes (`"-20260401"`, `"[1m]"`).
    public static func claudeDisplayName(for id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if let preset = claudeModels.first(where: { $0.id == lower }) {
            return preset.name
        }
        let bare =
            lower
            .replacingOccurrences(of: #"\[.*\]$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
        let parts = bare.split(separator: "-")
        guard parts.count >= 3, parts[0] == "claude" else { return nil }
        let family = parts[1].capitalized
        let versionParts = parts.dropFirst(2)
        if versionParts.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
            return "\(family) \(versionParts.joined(separator: "."))"
        }
        return "\(family) \(versionParts.map { $0.capitalized }.joined(separator: " "))"
    }

    public func models(
        for engine: HarnessKind,
        agentName: String? = nil,
        providerConfig: HarnessProviderConfig? = nil
    ) -> [HarnessModel] {
        let base: [HarnessModel]
        switch engine {
        case .claudeCode:
            base = Self.claudeModels.map { model in
                guard let resolved = claudeResolvedNames[model.id] else { return model }
                return HarnessModel(
                    id: model.id,
                    name: resolved,
                    efforts: model.efforts,
                    defaultEffort: model.defaultEffort,
                    supportsFast: model.supportsFast,
                    isDefault: model.isDefault
                )
            }
        case .codex:
            base = codexModels.isEmpty ? Self.defaultCodexModels : codexModels
        case .acp:
            let canonical = agentName.map(HarnessProviderDescriptor.canonicalID(for:))
            if let agentName, let listed = acpModelsByAgent[agentName], !listed.isEmpty {
                base = listed
            } else if let canonical, let listed = acpModelsByAgent[canonical], !listed.isEmpty {
                base = listed
            } else if let canonical, let fallback = Self.defaultACPModelsByProvider[canonical] {
                base = fallback
            } else {
                base = []
            }
        case .foundationModels, .swiftLite:
            base = []
        }
        let resolvedConfig: HarnessProviderConfig? = {
            if let providerConfig { return providerConfig }
            switch engine {
            case .claudeCode: return providerConfigs["claude"]
            case .codex: return providerConfigs["codex"]
            case .acp:
                guard let agentName else { return nil }
                return providerConfigs[agentName]
                    ?? providerConfigs[HarnessProviderDescriptor.canonicalID(for: agentName)]
            case .foundationModels, .swiftLite: return nil
            }
        }()
        return Self.applyProviderPreferences(base, config: resolvedConfig, engine: engine)
    }

    /// Returns every model for a provider (including user-hidden ones) for the Settings › Providers editor.
    public func allModels(forProviderID providerID: String, config: HarnessProviderConfig? = nil) -> [HarnessModel] {
        let canonical = HarnessProviderDescriptor.canonicalID(for: providerID)
        let engine = HarnessProviderDescriptor.descriptor(forIDOrBinary: canonical)?.harnessKind ?? .acp
        var base = Self.applyProviderPreferences(
            rawModels(for: engine, agentName: canonical),
            config: nil,
            engine: engine
        )
        let activeConfig = config ?? providerConfigs[providerID] ?? providerConfigs[canonical]
        if let custom = activeConfig?.customModels {
            let existingIDs = Set(base.map(\.id))
            for raw in custom {
                let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, !existingIDs.contains(id) else { continue }
                base.append(
                    HarnessModel(
                        id: id,
                        name: displayName(for: id, engine: engine),
                        efforts: engine == .acp ? [.off, .low, .medium, .high] : HarnessReasoningEffort.standardScale,
                        defaultEffort: .medium
                    ))
            }
        }
        return base
    }

    private func rawModels(for engine: HarnessKind, agentName: String?) -> [HarnessModel] {
        switch engine {
        case .claudeCode:
            return Self.claudeModels.map { model in
                guard let resolved = claudeResolvedNames[model.id] else { return model }
                return HarnessModel(
                    id: model.id,
                    name: resolved,
                    efforts: model.efforts,
                    defaultEffort: model.defaultEffort,
                    supportsFast: model.supportsFast,
                    isDefault: model.isDefault
                )
            }
        case .codex:
            return codexModels.isEmpty ? Self.defaultCodexModels : codexModels
        case .acp:
            let canonical = agentName.map(HarnessProviderDescriptor.canonicalID(for:))
            if let agentName, let listed = acpModelsByAgent[agentName], !listed.isEmpty {
                return listed
            } else if let canonical, let listed = acpModelsByAgent[canonical], !listed.isEmpty {
                return listed
            } else if let canonical, let fallback = Self.defaultACPModelsByProvider[canonical] {
                return fallback
            }
            return []
        case .foundationModels, .swiftLite:
            return []
        }
    }

    private static func applyProviderPreferences(
        _ base: [HarnessModel],
        config: HarnessProviderConfig?,
        engine: HarnessKind
    ) -> [HarnessModel] {
        guard let config else { return base }
        var combined = base
        let existingIDs = Set(combined.map(\.id))
        for raw in config.customModels {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !existingIDs.contains(id) else { continue }
            combined.append(
                HarnessModel(
                    id: id,
                    name: id,
                    efforts: engine == .acp ? [.off, .low, .medium, .high] : HarnessReasoningEffort.standardScale,
                    defaultEffort: .medium
                ))
        }
        let hidden = Set(config.hiddenModels)
        if !hidden.isEmpty {
            combined.removeAll { hidden.contains($0.id) }
        }
        let favorites = Set(config.favoriteModels)
        if !favorites.isEmpty {
            let starred = combined.filter { favorites.contains($0.id) }
            let rest = combined.filter { !favorites.contains($0.id) }
            combined = starred + rest
        }
        return combined
    }

    public func defaultModel(for engine: HarnessKind, agentName: String? = nil) -> HarnessModel? {
        let list = models(for: engine, agentName: agentName)
        return list.first(where: \.isDefault) ?? list.first
    }

    public func model(id: String?, engine: HarnessKind, agentName: String? = nil) -> HarnessModel? {
        let list = models(for: engine, agentName: agentName)
        if let id, !id.isEmpty {
            return list.first(where: { $0.id == id })
        }
        return list.first(where: \.isDefault) ?? list.first
    }

    public func displayName(for modelID: String, engine: HarnessKind? = nil) -> String {
        if engine == .claudeCode || modelID.lowercased().hasPrefix("claude-") {
            if let name = Self.claudeDisplayName(for: modelID) { return name }
        }
        let allKnown = Self.claudeModels + codexModels + Self.defaultACPModelsByProvider.values.flatMap { $0 }
        if let hit = allKnown.first(where: { $0.id == modelID }) {
            return hit.name
        }
        if modelID == "apple-intelligence" {
            return "Apple Intelligence"
        }
        return
            modelID
            .replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
    }

    // MARK: - Codex model/list parsing & cache

    private static let codexCacheKey = "ohm.codexModelCatalog.v1"
    private static let codexCacheTimestampKey = "ohm.codexModelCatalogAt.v1"
    private static let codexCacheStaleTTL: TimeInterval = 600
    private static let codexCacheDropTTL: TimeInterval = 1800

    public static func cachedCodexModels(now: Date = Date()) -> [HarnessModel] {
        let defaults = UserDefaults.standard
        let savedAt = defaults.double(forKey: codexCacheTimestampKey)
        guard savedAt > 0, now.timeIntervalSince1970 - savedAt < codexCacheDropTTL,
            let data = defaults.data(forKey: codexCacheKey),
            let decoded = try? JSONDecoder().decode([HarnessModel].self, from: data),
            !decoded.isEmpty
        else {
            return defaultCodexModels
        }
        return decoded
    }

    public static func isCodexCacheStale(now: Date = Date()) -> Bool {
        let savedAt = UserDefaults.standard.double(forKey: codexCacheTimestampKey)
        guard savedAt > 0 else { return true }
        return now.timeIntervalSince1970 - savedAt >= codexCacheStaleTTL
    }

    public static func saveCodexCache(_ models: [HarnessModel], now: Date = Date()) {
        guard !models.isEmpty, let data = try? JSONEncoder().encode(models) else { return }
        UserDefaults.standard.set(data, forKey: codexCacheKey)
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: codexCacheTimestampKey)
    }

    public static func parseCodexModelList(_ rawList: [[String: Any]]) -> [HarnessModel] {
        var parsed: [HarnessModel] = []
        for item in rawList {
            guard let id = (item["id"] as? String) ?? (item["model"] as? String), !id.isEmpty else { continue }
            let hidden = (item["hidden"] as? Bool) ?? false
            if hidden { continue }
            let rawName = (item["displayName"] as? String) ?? (item["display_name"] as? String) ?? id
            let name =
                rawName
                .replacingOccurrences(of: "gpt-", with: "GPT-")
                .replacingOccurrences(of: "-codex", with: " Codex")

            var efforts: [HarnessReasoningEffort] = []
            if let rawEfforts = (item["supportedReasoningEfforts"] as? [[String: Any]])
                ?? (item["supported_reasoning_efforts"] as? [[String: Any]])
            {
                for entry in rawEfforts {
                    if let effortStr = (entry["reasoningEffort"] as? String) ?? (entry["reasoning_effort"] as? String)
                        ?? (entry["effort"] as? String),
                        let effort = mapCodexEffort(effortStr)
                    {
                        if !efforts.contains(effort) { efforts.append(effort) }
                    }
                }
            } else if let rawEffortStrings = (item["supportedReasoningEfforts"] as? [String])
                ?? (item["supported_reasoning_efforts"] as? [String])
            {
                for effortStr in rawEffortStrings {
                    if let effort = mapCodexEffort(effortStr), !efforts.contains(effort) {
                        efforts.append(effort)
                    }
                }
            }
            if efforts.isEmpty {
                efforts = [.off, .low, .medium, .high, .xhigh]
            }

            let rawDefault =
                (item["defaultReasoningEffort"] as? String) ?? (item["default_reasoning_effort"] as? String) ?? "medium"
            let defaultEffort = (mapCodexEffort(rawDefault) ?? .medium).clamped(to: efforts)
            let isDefault = (item["isDefault"] as? Bool) ?? (item["is_default"] as? Bool) ?? false

            let resolvedFastTier: String? = {
                if let tiers = (item["serviceTiers"] as? [[String: Any]]) ?? (item["service_tiers"] as? [[String: Any]])
                {
                    let ids = tiers.compactMap {
                        ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }.filter { !$0.isEmpty }
                    if let prio = ids.first(where: { $0.caseInsensitiveCompare("priority") == .orderedSame }) {
                        return prio
                    }
                    if let fast = ids.first(where: { $0.caseInsensitiveCompare("fast") == .orderedSame }) {
                        return fast
                    }
                    if let byName = tiers.first(where: {
                        (($0["name"] as? String) ?? "").caseInsensitiveCompare("fast") == .orderedSame
                    }),
                        let tierID = byName["id"] as? String, !tierID.isEmpty
                    {
                        return tierID
                    }
                }
                if let tierStrings = (item["serviceTiers"] as? [String]) ?? (item["service_tiers"] as? [String]) {
                    if let prio = tierStrings.first(where: { $0.caseInsensitiveCompare("priority") == .orderedSame }) {
                        return prio
                    }
                    if let fast = tierStrings.first(where: { $0.caseInsensitiveCompare("fast") == .orderedSame }) {
                        return fast
                    }
                }
                if let additional = (item["additionalSpeedTiers"] as? [String])
                    ?? (item["additional_speed_tiers"] as? [String])
                {
                    if let prio = additional.first(where: { $0.caseInsensitiveCompare("priority") == .orderedSame }) {
                        return prio
                    }
                    if let fast = additional.first(where: { $0.caseInsensitiveCompare("fast") == .orderedSame }) {
                        return fast
                    }
                }
                if (item["supportsFast"] as? Bool) == true || item["serviceTier"] != nil {
                    return "priority"
                }
                return nil
            }()

            parsed.append(
                HarnessModel(
                    id: id,
                    name: name,
                    efforts: efforts,
                    defaultEffort: defaultEffort,
                    supportsFast: resolvedFastTier != nil,
                    fastTierID: resolvedFastTier,
                    isDefault: isDefault
                ))
        }
        return parsed
    }

    private static func mapCodexEffort(_ raw: String) -> HarnessReasoningEffort? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none", "off": return .off
        case "minimal": return .minimal
        case "low": return .low
        case "medium": return .medium
        case "high": return .high
        case "xhigh": return .xhigh
        case "max": return .max
        default: return nil
        }
    }
}
