import Foundation
import OhmCore

public struct HarnessModelCatalog: Sendable, Equatable {
    public init() {}

    /// `"claude-sonnet-5-5"` -> `"Sonnet 5.5"`; strips date and bracket suffixes (`"-20260401"`, `"[1m]"`).
    public static func claudeDisplayName(for id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if let preset = AskPack.current.models.claude.first(where: { $0.id == lower }) {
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

    /// The models `engine` offers: those its own live list has, `listed`, in its order. The ones Ohm knows stand in
    /// until it has answered, and fill in what a list leaves out.
    public func models(
        for engine: HarnessKind, agentName: String? = nil, listed: [HarnessListedModel] = []
    ) -> [HarnessModel] {
        let pack = AskPack.current.models
        let known: [HarnessModel] =
            switch engine {
            case .claudeCode: pack.claude
            case .codex: pack.codex
            case .acp, .pi: agentName.flatMap { pack.acp[HarnessProviderDescriptor.canonicalID(for: $0)] } ?? []
            case .foundationModels:
                [
                    HarnessModel(
                        id: FoundationModelsHarness.defaultModelID,
                        name: "On-Device",
                        efforts: [.off],
                        defaultEffort: .off,
                        supportsFast: false,
                        isDefault: true
                    )
                ]
            case .swiftLite:
                []
            }
        guard let first = listed.first else { return known }
        let defaultID =
            known.first { model in model.isDefault && listed.contains { $0.id == model.id } }?.id ?? first.id
        return listed.map { model in
            let match = known.first { $0.id == model.id }
            let efforts = model.efforts.isEmpty ? match?.efforts ?? HarnessReasoningEffort.standardScale : model.efforts
            return HarnessModel(
                id: model.id, name: model.releaseName, efforts: efforts,
                defaultEffort: (model.defaultEffort ?? match?.defaultEffort ?? .medium).clamped(to: efforts),
                supportsFast: model.supportsFast ?? match?.supportsFast ?? false, isDefault: model.id == defaultID)
        }
    }

    /// The models of `provider` that can name a chat, the best first: only a signed-in agent that runs with its tools
    /// off has any. `listed` is its own live catalog; without one its models can be chosen but none is known small.
    func titleModels(of provider: RemoteProviderStatus, listed: [HarnessListedModel])
        -> [(model: ChatTitleModel, cost: Double)]
    {
        guard provider.isReadyToRun, provider.authStatus == HarnessAuthStatus.authenticated.rawValue,
            let kind = HarnessProviderDescriptor.builtIn.first(where: { $0.id == provider.baseKindID })?.harnessKind,
            let tier = Self.smallTier(of: kind)
        else { return [] }
        let known =
            listed.isEmpty
            ? models(for: kind).map { HarnessListedModel(id: $0.id, name: $0.name, summary: "") } : listed
        return tier.ranked(known).map { model, isSmall in
            let choice = ChatTitleModel(
                providerID: provider.id, modelID: model.id, title: model.name, providerTitle: provider.title,
                isSmall: isSmall)
            return (choice, model.titleCost ?? .infinity)
        }
    }

    /// Only the agents Ohm can run without tools say how their catalogs mark a small model.
    private static func smallTier(of kind: HarnessKind) -> HarnessSmallTier? {
        switch kind {
        case .claudeCode: ClaudeCodeHarness.smallTier
        case .codex: CodexHarness.smallTier
        case .acp, .pi, .foundationModels, .swiftLite: nil
        }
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
        let known = AskPack.current.models
        let allKnown = known.claude + known.codex + known.acp.values.flatMap { $0 }
        if let hit = allKnown.first(where: { $0.id == modelID }) {
            return hit.name
        }
        if modelID == "apple-intelligence" || modelID == FoundationModelsHarness.defaultModelID {
            return "Apple Intelligence"
        }
        return
            modelID
            .replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
    }
}
