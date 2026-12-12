import Foundation
import OhmCore

/// Resolved state of what Ask will use for the next Send, shared by the composer pill, send gate, and tests.
public enum AskRouteDisplay: Equatable, Sendable {
    case model(AskRouteStamp, isFallbackFromAuto: Bool)
    case onThisDevice
    case pageExcerpts(reason: String)
    case signInNeeded(AskRouteStamp)
    case unavailable(label: String, reason: String)

    public var isSendEnabled: Bool {
        switch self {
        case .model, .onThisDevice, .pageExcerpts:
            return true
        case .signInNeeded, .unavailable:
            return false
        }
    }

    public var stamp: AskRouteStamp? {
        switch self {
        case .model(let stamp, _):
            return stamp
        case .onThisDevice:
            return AskRouteStamp(source: .model, engine: .foundationModels, agentName: "Apple Intelligence")
        case .pageExcerpts:
            return AskRouteStamp(source: .pageExcerpts)
        case .signInNeeded(let stamp):
            return stamp
        case .unavailable:
            return nil
        }
    }

    public var title: String {
        switch self {
        case .model(let stamp, _):
            return stamp.modelName ?? stamp.agentName ?? stamp.engine?.displayName ?? "Assistant"
        case .onThisDevice:
            return "On this Mac"
        case .pageExcerpts:
            return "Quotes only"
        case .signInNeeded(let stamp):
            let name = stamp.modelName ?? stamp.agentName ?? stamp.engine?.displayName ?? "Agent"
            return "\(name) · Sign in"
        case .unavailable(let label, _):
            return label
        }
    }

    public var effortLabel: String? {
        switch self {
        case .model(let stamp, _):
            guard stamp.engine != .foundationModels else { return nil }
            return stamp.effort?.shortTitle
        case .onThisDevice, .pageExcerpts, .signInNeeded, .unavailable:
            return nil
        }
    }

    public var engine: HarnessKind? {
        switch self {
        case .model(let stamp, _), .signInNeeded(let stamp):
            return stamp.engine
        case .onThisDevice:
            return .foundationModels
        case .pageExcerpts, .unavailable:
            return nil
        }
    }

    public var fastMode: Bool {
        if case .model(let stamp, _) = self { return stamp.fastMode }
        return false
    }

    public var modelTooltip: String {
        switch self {
        case .model(let stamp, _):
            if stamp.pickedByAuto {
                let agent = stamp.agentName ?? stamp.engine?.displayName ?? "Agent"
                let model = stamp.modelName ?? ""
                return model.isEmpty ? "Auto picked \(agent) · ⌘⇧M" : "Auto picked \(agent) · \(model) · ⌘⇧M"
            }
            return "Model · ⌘⇧M"
        case .onThisDevice:
            return "On this Mac · Apple Intelligence · ⌘⇧M"
        case .pageExcerpts(let reason):
            return reason
        case .signInNeeded(let stamp):
            let agent = stamp.agentName ?? stamp.engine?.displayName ?? "Agent"
            return "\(agent) is signed out"
        case .unavailable(_, let reason):
            return reason
        }
    }

    public var spokenModel: String {
        switch self {
        case .model(let stamp, _):
            let agent = stamp.agentName ?? stamp.engine?.displayName ?? ""
            let model = stamp.modelName ?? ""
            return "Model, \(agent) \(model)".trimmingCharacters(in: .whitespaces)
        case .onThisDevice:
            return "Model, On this Mac, Apple Intelligence"
        case .pageExcerpts:
            return "Model, Quotes only, no model available"
        case .signInNeeded(let stamp):
            return "\(stamp.agentName ?? "Agent"), sign in required"
        case .unavailable(let label, let reason):
            return "\(label) unavailable, \(reason)"
        }
    }

    public static func resolve(
        selection: AskModelSelection,
        keepLocal: Bool,
        isPrivateSpace: Bool,
        onDevice: OnDeviceModelStatus,
        agents: [DiscoveredHarness],
        catalog: HarnessModelCatalog,
        routed: Result<HarnessKind, IntelligenceRoutingError>
    ) -> AskRouteDisplay {
        if isPrivateSpace {
            return .unavailable(label: "Private", reason: "Ask is off in Private Spaces.")
        }

        // Invariant: while Keep on this Mac is on, never return a cloud `.model`.
        if keepLocal {
            return onDevice.isReady ? .onThisDevice : .pageExcerpts(reason: onDevice.excerptReason)
        }

        // Explicit engine selection: never fall back silently.
        if let explicitEngine = selection.engine {
            switch explicitEngine {
            case .foundationModels:
                if onDevice.isReady { return .onThisDevice }
                return .unavailable(label: "Apple Intelligence", reason: onDevice.excerptReason)

            case .swiftLite:
                return .unavailable(label: "Swift Lite", reason: "Swift Lite isn't configured on this Mac.")

            case .claudeCode, .codex, .acp:
                let matchingAgent = findAgent(for: explicitEngine, agentName: selection.agentName, in: agents)
                let explicitModelID = selection.modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasExplicitModel = !(explicitModelID ?? "").isEmpty
                let engineModels = catalog.models(for: explicitEngine, agentName: matchingAgent?.name)
                let exactModel = hasExplicitModel
                    ? catalog.model(id: explicitModelID, engine: explicitEngine, agentName: matchingAgent?.name)
                    : nil

                if hasExplicitModel, !engineModels.isEmpty, exactModel == nil {
                    return .unavailable(
                        label: explicitModelID ?? explicitEngine.displayName,
                        reason: "\(explicitModelID ?? "Selected model") isn't offered anymore."
                    )
                }

                let capabilityModel = exactModel ?? catalog.defaultModel(for: explicitEngine, agentName: matchingAgent?.name)
                let modelLabel = exactModel?.name ?? explicitEngine.displayName

                guard let agent = matchingAgent else {
                    return .unavailable(
                        label: explicitEngine == .acp ? (selection.agentName ?? "Agent") : modelLabel,
                        reason: "\(explicitEngine.displayName) isn't installed on this Mac."
                    )
                }

                let resolvedEffort: HarnessReasoningEffort? = {
                    if explicitEngine == .acp {
                        guard let supported = capabilityModel?.efforts, !supported.isEmpty else { return nil }
                        let base = selection.effort ?? capabilityModel?.defaultEffort ?? .medium
                        return base.clamped(to: supported)
                    }
                    let supported = capabilityModel?.efforts ?? HarnessReasoningEffort.standardScale
                    let base = selection.effort ?? capabilityModel?.defaultEffort ?? .low
                    return base.clamped(to: supported)
                }()
                let effectiveFast = selection.fastMode && (capabilityModel?.supportsFast ?? false)
                let stamp = AskRouteStamp(
                    source: .model,
                    engine: explicitEngine,
                    agentName: agent.displayName,
                    modelID: hasExplicitModel ? (exactModel?.id ?? explicitModelID) : nil,
                    modelName: hasExplicitModel ? exactModel?.name : capabilityModel?.name,
                    effort: resolvedEffort,
                    fastMode: effectiveFast,
                    pickedByAuto: false
                )

                if agent.authStatus == .unauthenticated || agent.authStatus == .unavailable {
                    return .signInNeeded(stamp)
                }
                return .model(stamp, isFallbackFromAuto: false)
            }
        }

        // Auto selection: check routed result.
        switch routed {
        case .success(let kind):
            switch kind {
            case .foundationModels:
                return onDevice.isReady ? .onThisDevice : .pageExcerpts(reason: onDevice.excerptReason)
            case .swiftLite:
                let stamp = AskRouteStamp(source: .model, engine: .swiftLite, agentName: "Swift Lite", pickedByAuto: true)
                return .model(stamp, isFallbackFromAuto: false)
            case .claudeCode, .codex, .acp:
                guard let agent = findReadyAgent(for: kind, agentName: selection.agentName, in: agents)
                    ?? findAgent(for: kind, agentName: selection.agentName, in: agents) else {
                    return onDevice.isReady ? .onThisDevice : .pageExcerpts(reason: onDevice.excerptReason)
                }
                if agent.authStatus == .unauthenticated || agent.authStatus == .unavailable {
                    return onDevice.isReady ? .onThisDevice : .pageExcerpts(reason: onDevice.excerptReason)
                }
                let explicitModelID = selection.modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasExplicitModel = !(explicitModelID ?? "").isEmpty
                let exactModel = hasExplicitModel
                    ? catalog.model(id: explicitModelID, engine: kind, agentName: agent.name)
                    : nil
                let capabilityModel = exactModel ?? catalog.defaultModel(for: kind, agentName: agent.name)
                let resolvedEffort: HarnessReasoningEffort? = {
                    if kind == .acp {
                        guard let supported = capabilityModel?.efforts, !supported.isEmpty else { return nil }
                        let base = selection.effort ?? capabilityModel?.defaultEffort ?? .low
                        return base.clamped(to: supported)
                    }
                    let supported = capabilityModel?.efforts ?? HarnessReasoningEffort.standardScale
                    // Auto defaults to `.low` so baseline benchmark latency does not regress.
                    let base = selection.effort ?? .low
                    return base.clamped(to: supported)
                }()
                let effectiveFast = selection.fastMode && (capabilityModel?.supportsFast ?? false)
                let stamp = AskRouteStamp(
                    source: .model,
                    engine: kind,
                    agentName: agent.displayName,
                    modelID: hasExplicitModel ? (exactModel?.id ?? explicitModelID) : nil,
                    modelName: hasExplicitModel ? exactModel?.name : capabilityModel?.name,
                    effort: resolvedEffort,
                    fastMode: effectiveFast,
                    pickedByAuto: true
                )
                return .model(stamp, isFallbackFromAuto: false)
            }

        case .failure:
            return onDevice.isReady ? .onThisDevice : .pageExcerpts(reason: onDevice.excerptReason)
        }
    }

    public static func resolvedRequestParameters(
        selection: AskModelSelection,
        harnessKind: HarnessKind,
        agentName: String? = nil,
        catalog: HarnessModelCatalog
    ) -> (modelID: String?, effort: HarnessReasoningEffort, fastMode: Bool) {
        if harnessKind == .foundationModels || harnessKind == .swiftLite {
            return (nil, selection.effort ?? .low, false)
        }
        let requestedID = selection.modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicitModel = !(requestedID ?? "").isEmpty
        let exactModel = hasExplicitModel
            ? catalog.model(id: requestedID, engine: harnessKind, agentName: agentName)
            : nil
        let capabilityModel = exactModel ?? catalog.defaultModel(for: harnessKind, agentName: agentName)
        let supported = capabilityModel?.efforts ?? HarnessReasoningEffort.standardScale
        let baseEffort: HarnessReasoningEffort
        if let chosen = selection.effort {
            baseEffort = chosen
        } else if selection.engine == nil {
            baseEffort = .low
        } else {
            baseEffort = capabilityModel?.defaultEffort ?? .low
        }
        let effort = baseEffort.clamped(to: supported)
        let fast = selection.fastMode && (capabilityModel?.supportsFast ?? false)
        return (hasExplicitModel ? (exactModel?.id ?? requestedID) : nil, effort, fast)
    }

    private static func findAgent(for kind: HarnessKind, agentName: String?, in agents: [DiscoveredHarness]) -> DiscoveredHarness? {
        if kind == .acp, let agentName, !agentName.isEmpty {
            let canonical = HarnessProviderDescriptor.canonicalID(for: agentName)
            return agents.first(where: {
                $0.harnessKind == .acp && ($0.name == agentName || $0.providerID == canonical || $0.displayName == agentName)
            })
        }
        return agents.first(where: { $0.harnessKind == kind && ($0.authStatus == .authenticated || $0.authStatus == .unknown) })
            ?? agents.first(where: { $0.harnessKind == kind })
    }

    private static func findReadyAgent(for kind: HarnessKind, agentName: String?, in agents: [DiscoveredHarness]) -> DiscoveredHarness? {
        if kind == .acp, let agentName, !agentName.isEmpty {
            let canonical = HarnessProviderDescriptor.canonicalID(for: agentName)
            return agents.first(where: {
                $0.harnessKind == .acp
                    && ($0.name == agentName || $0.providerID == canonical || $0.displayName == agentName)
                    && $0.authStatus != .unauthenticated
                    && $0.authStatus != .unavailable
            })
        }
        return agents.first(where: { $0.harnessKind == kind && ($0.authStatus == .authenticated || $0.authStatus == .unknown) })
    }
}
