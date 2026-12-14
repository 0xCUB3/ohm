import Foundation

public enum SpaceKind: String, Codable, Sendable, Hashable, CaseIterable {
    case everyday
    case project
    case `private`
}

public enum SpaceTint: Int, Codable, Sendable, Hashable, CaseIterable {
    case slate = 0
    case cobalt = 1
    case sage = 2
    case amber = 3
    case rose = 4
    case violet = 5
    case teal = 6
    case graphite = 7

    public var displayName: String {
        switch self {
        case .slate: return "Slate"
        case .cobalt: return "Cobalt"
        case .sage: return "Sage"
        case .amber: return "Amber"
        case .rose: return "Rose"
        case .violet: return "Violet"
        case .teal: return "Teal"
        case .graphite: return "Graphite"
        }
    }

    public var hexRGB: UInt32 {
        switch self {
        case .slate: return 0x64748B
        case .cobalt: return 0x3B82F6
        case .sage: return 0x10B981
        case .amber: return 0xF59E0B
        case .rose: return 0xF43F5E
        case .violet: return 0x8B5CF6
        case .teal: return 0x14B8A6
        case .graphite: return 0x52525B
        }
    }

    /// Ohm-inspired light-mode ambient top gradient stop (paper-soft warmth).
    public var lightGradientTopHex: UInt32 {
        switch self {
        case .slate: return 0xECEEF8      // soft periwinkle mist
        case .cobalt: return 0xEBF2FB     // soft sky paper
        case .sage: return 0xECF5EE       // soft sage cream
        case .amber: return 0xFAF0DE      // warm sand
        case .rose: return 0xFAECEF       // soft blush paper
        case .violet: return 0xF2ECFA     // soft lavender cream
        case .teal: return 0xE9F5F5       // soft seafoam paper
        case .graphite: return 0xF3EFE8   // warm parchment
        }
    }

    /// Ohm-inspired light-mode ambient bottom gradient stop (`#FBF5E6` paper warmth).
    public var lightGradientBottomHex: UInt32 {
        switch self {
        case .slate: return 0xF7F4EC
        case .cobalt: return 0xF7F5EE
        case .sage: return 0xF7F6EC
        case .amber: return 0xFBF5E6
        case .rose: return 0xFBF3ED
        case .violet: return 0xF9F4F2
        case .teal: return 0xF6F7F0
        case .graphite: return 0xFBF5E6
        }
    }
}

public enum LayoutMode: String, Codable, Sendable, Hashable {
    case sidebar
    case toolbar
}

public enum ShortcutPreset: String, Codable, Sendable, Hashable {
    case safari
    case chrome
    case arc
}

public enum BrowserEngine: String, Codable, Sendable, Hashable {
    case webkit
    case compatibility
}

public enum TabKind: Int, Codable, Sendable, Hashable {
    case tab = 0
    case pinned = 1
    case favorite = 2
    case folder = 3
}

public enum TabOpenSource: Int, Codable, Sendable, Hashable {
    case user = 0
    case external = 1
    case peek = 2
    case restore = 3
}

public enum TrustDialMode: String, Codable, Sendable, Hashable, CaseIterable {
    case look
    case ask
    case handsFree

    public var title: String {
        switch self {
        case .look: return "Read only"
        case .ask: return "Ask first"
        case .handsFree: return "Automatic"
        }
    }

    public var subtitle: String {
        switch self {
        case .look: return "Reads and answers. Never clicks or types."
        case .ask: return "Can browse and fill forms. Asks before submitting, logging in, or buying."
        case .handsFree: return "Clicks and types through tasks on its own, pausing before purchases unless allowed in Settings."
        }
    }

    public static func strictest(_ a: TrustDialMode, _ b: TrustDialMode) -> TrustDialMode {
        func rank(_ mode: TrustDialMode) -> Int {
            switch mode {
            case .look: return 0
            case .ask: return 1
            case .handsFree: return 2
            }
        }
        return rank(a) <= rank(b) ? a : b
    }
}

public enum ModelTier: String, Codable, Sendable, Hashable, CaseIterable {
    case auto
    case fast
    case smart
    case best

    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .fast: return "Fast"
        case .smart: return "Smart"
        case .best: return "Best"
        }
    }
}

public enum HarnessKind: String, Codable, Sendable, Hashable, CaseIterable {
    case foundationModels
    case swiftLite
    case claudeCode
    case codex
    case acp
}

/// Persisted per-provider settings matching T3 Code's provider configuration model:
/// enable/disable, custom binary path, launch args, custom model IDs, and model visibility/favorites.
public struct HarnessProviderConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var isEnabled: Bool
    public var customBinaryPath: String?
    public var customArguments: [String]?
    public var displayNameOverride: String?
    public var hiddenModels: [String]
    public var favoriteModels: [String]
    public var customModels: [String]
    public var isCustom: Bool

    public init(
        id: String,
        isEnabled: Bool = true,
        customBinaryPath: String? = nil,
        customArguments: [String]? = nil,
        displayNameOverride: String? = nil,
        hiddenModels: [String] = [],
        favoriteModels: [String] = [],
        customModels: [String] = [],
        isCustom: Bool = false
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.customBinaryPath = customBinaryPath
        self.customArguments = customArguments
        self.displayNameOverride = displayNameOverride
        self.hiddenModels = hiddenModels
        self.favoriteModels = favoriteModels
        self.customModels = customModels
        self.isCustom = isCustom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        customBinaryPath = try c.decodeIfPresent(String.self, forKey: .customBinaryPath)
        customArguments = try c.decodeIfPresent([String].self, forKey: .customArguments)
        displayNameOverride = try c.decodeIfPresent(String.self, forKey: .displayNameOverride)
        hiddenModels = try c.decodeIfPresent([String].self, forKey: .hiddenModels) ?? []
        favoriteModels = try c.decodeIfPresent([String].self, forKey: .favoriteModels) ?? []
        customModels = try c.decodeIfPresent([String].self, forKey: .customModels) ?? []
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }

    public var isDefault: Bool {
        !isCustom
            && isEnabled
            && (customBinaryPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (customArguments ?? []).isEmpty
            && (displayNameOverride ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hiddenModels.isEmpty
            && favoriteModels.isEmpty
            && customModels.isEmpty
    }
}

/// Static descriptor for every built-in CLI provider Ohm supports (matching T3 Code's full provider lineup).
public struct HarnessProviderDescriptor: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let subtitle: String
    public let harnessKind: HarnessKind
    public let binaryCandidates: [String]
    public let defaultArguments: [String]
    public let installHint: String
    public let signInHint: String?
    public let symbolName: String
    public let accentHex: UInt32
    public let supportsCustomArguments: Bool

    public init(
        id: String,
        displayName: String,
        subtitle: String,
        harnessKind: HarnessKind,
        binaryCandidates: [String],
        defaultArguments: [String],
        installHint: String,
        signInHint: String? = nil,
        symbolName: String,
        accentHex: UInt32,
        supportsCustomArguments: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.subtitle = subtitle
        self.harnessKind = harnessKind
        self.binaryCandidates = binaryCandidates
        self.defaultArguments = defaultArguments
        self.installHint = installHint
        self.signInHint = signInHint
        self.symbolName = symbolName
        self.accentHex = accentHex
        self.supportsCustomArguments = supportsCustomArguments
    }

    /// Canonical built-in provider registry in T3 Code's display order.
    public static let builtIn: [HarnessProviderDescriptor] = [
        HarnessProviderDescriptor(
            id: "claude",
            displayName: "Claude Code",
            subtitle: "Anthropic CLI agent",
            harnessKind: .claudeCode,
            binaryCandidates: ["claude"],
            defaultArguments: [],
            installHint: "npm i -g @anthropic-ai/claude-code",
            signInHint: "claude auth login",
            symbolName: "circle.inset.filled",
            accentHex: 0xD97757,
            supportsCustomArguments: false
        ),
        HarnessProviderDescriptor(
            id: "codex",
            displayName: "Codex",
            subtitle: "OpenAI coding agent",
            harnessKind: .codex,
            binaryCandidates: ["codex"],
            defaultArguments: [],
            installHint: "npm i -g @openai/codex",
            signInHint: "codex login",
            symbolName: "terminal",
            accentHex: 0x10A37F,
            supportsCustomArguments: false
        ),
        HarnessProviderDescriptor(
            id: "antigravity",
            displayName: "Antigravity",
            subtitle: "Google Gemini agent runtime",
            harnessKind: .acp,
            binaryCandidates: ["antigravity", "antigravity-acp", "agy"],
            defaultArguments: [],
            installHint: "Install Antigravity or point to your local binary",
            signInHint: "antigravity acp --login",
            symbolName: "atom",
            accentHex: 0x4E86F7
        ),
        HarnessProviderDescriptor(
            id: "cursor",
            displayName: "Cursor",
            subtitle: "Cursor Agent CLI",
            harnessKind: .acp,
            binaryCandidates: ["cursor-agent", "agent"],
            defaultArguments: ["acp"],
            installHint: "curl https://cursor.com/install -fsS | bash",
            signInHint: "agent login",
            symbolName: "cursorarrow.rays",
            accentHex: 0x52525B
        ),
        HarnessProviderDescriptor(
            id: "opencode",
            displayName: "OpenCode",
            subtitle: "Open-source terminal agent",
            harnessKind: .acp,
            binaryCandidates: ["opencode"],
            defaultArguments: ["acp"],
            installHint: "brew install opencode",
            signInHint: "opencode auth login",
            symbolName: "chevron.left.forwardslash.chevron.right",
            accentHex: 0x6366F1
        ),
        HarnessProviderDescriptor(
            id: "grok",
            displayName: "Grok",
            subtitle: "xAI agent CLI",
            harnessKind: .acp,
            binaryCandidates: ["grok"],
            defaultArguments: ["agent", "stdio"],
            installHint: "Install the Grok CLI and add it to PATH",
            signInHint: "grok login",
            symbolName: "bolt.fill",
            accentHex: 0x18181B
        ),
        HarnessProviderDescriptor(
            id: "fx",
            displayName: "fx",
            subtitle: "Multi-backend agent CLI",
            harnessKind: .acp,
            binaryCandidates: ["fx"],
            defaultArguments: ["acp"],
            installHint: "Install fx CLI and sign in with fx login",
            signInHint: "fx login",
            symbolName: "fx",
            accentHex: 0x8B5CF6
        ),
        HarnessProviderDescriptor(
            id: "kiro",
            displayName: "Kiro",
            subtitle: "AWS Kiro CLI agent",
            harnessKind: .acp,
            binaryCandidates: ["kiro-cli", "kiro"],
            defaultArguments: ["acp", "--agent-engine=v3", "--auth-method=cli"],
            installHint: "Install kiro-cli and sign in",
            signInHint: "kiro-cli login",
            symbolName: "diamond.fill",
            accentHex: 0x7C3AED
        ),
        HarnessProviderDescriptor(
            id: "muse",
            displayName: "Muse Code",
            subtitle: "Muse coding agent",
            harnessKind: .acp,
            binaryCandidates: ["muse"],
            defaultArguments: ["serve", "--trust-workspace"],
            installHint: "Install muse CLI and sign in",
            signInHint: "muse login",
            symbolName: "wand.and.stars",
            accentHex: 0xEC4899
        ),
        HarnessProviderDescriptor(
            id: "pi",
            displayName: "Pi",
            subtitle: "Pi coding agent",
            harnessKind: .acp,
            binaryCandidates: ["pi-acp"],
            defaultArguments: [],
            installHint: "npm i -g @earendil-works/pi-coding-agent @wenzewoo/pi-acp",
            signInHint: nil,
            symbolName: "pi",
            accentHex: 0x0EA5E9
        ),
        HarnessProviderDescriptor(
            id: "gemini",
            displayName: "Gemini CLI",
            subtitle: "Google Gemini CLI",
            harnessKind: .acp,
            binaryCandidates: ["gemini"],
            defaultArguments: ["--experimental-acp"],
            installHint: "npm i -g @google/gemini-cli",
            signInHint: "gemini",
            symbolName: "sparkles",
            accentHex: 0x3B82F6
        ),
    ]

    public static func descriptor(forIDOrBinary key: String) -> HarnessProviderDescriptor? {
        let lower = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return builtIn.first {
            $0.id == lower || $0.binaryCandidates.contains(lower) || $0.displayName.lowercased() == lower
        }
    }

    /// Maps any binary or legacy agent name (`agy`, `antigravity-acp`, `cursor-agent`, `kiro-cli`) to its canonical provider ID.
    public static func canonicalID(for name: String) -> String {
        descriptor(forIDOrBinary: name)?.id ?? name
    }
}

/// Aside-aligned reasoning effort scale. Raw values remain wire-compatible with "low" / "medium" / "high".
public enum HarnessReasoningEffort: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case off
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .minimal: return "Minimal"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "Extra High"
        case .max: return "Max"
        }
    }

    public var shortTitle: String {
        switch self {
        case .medium: return "Med"
        case .xhigh: return "XHigh"
        default: return title
        }
    }

    public var hint: String {
        switch self {
        case .off: return "No extra thinking"
        case .minimal: return "Fastest"
        case .low: return "Quick answers"
        case .medium: return "Balanced"
        case .high: return "Thinks longer"
        case .xhigh: return "Thinks hardest"
        case .max: return "Slowest, deepest"
        }
    }

    /// Standard 5-step effort scale shown in Ask controls.
    public static let standardScale: [Self] = [.off, .low, .medium, .high, .max]

    /// Keep if supported, else walk down to the nearest lower supported level, else the lowest supported. Never rounds up.
    public func clamped(to supported: [Self]) -> Self {
        if supported.contains(self) { return self }
        return supported.filter { $0 < self }.max() ?? supported.min() ?? self
    }
}

/// What the user selected in Ask. `engine == nil` means Auto; `modelID == nil` means the engine's default model.
public struct AskModelSelection: Codable, Sendable, Hashable {
    public var engine: HarnessKind?
    public var agentName: String?
    public var modelID: String?
    public var effort: HarnessReasoningEffort?
    public var fastMode: Bool

    public init(
        engine: HarnessKind? = nil,
        agentName: String? = nil,
        modelID: String? = nil,
        effort: HarnessReasoningEffort? = nil,
        fastMode: Bool = false
    ) {
        self.engine = engine
        self.agentName = agentName
        self.modelID = modelID
        self.effort = effort
        self.fastMode = fastMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = (try? c.decodeIfPresent(String.self, forKey: .engine)).flatMap(HarnessKind.init(rawValue:))
        agentName = try c.decodeIfPresent(String.self, forKey: .agentName)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
        effort = (try? c.decodeIfPresent(String.self, forKey: .effort)).flatMap(HarnessReasoningEffort.init(rawValue:))
        fastMode = try c.decodeIfPresent(Bool.self, forKey: .fastMode) ?? false
    }

    public static let auto = AskModelSelection()
}

/// Truthful attribution stamped onto every assistant answer and exposed to remote clients.
public struct AskRouteStamp: Codable, Sendable, Hashable {
    public enum Source: String, Codable, Sendable, Hashable {
        case model
        case pageExcerpts
        case remote
    }

    public var source: Source
    public var engine: HarnessKind?
    public var agentName: String?
    public var modelID: String?
    public var modelName: String?
    public var effort: HarnessReasoningEffort?
    public var fastMode: Bool
    public var deviceName: String?
    public var pickedByAuto: Bool
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var durationSeconds: Double?

    public init(
        source: Source,
        engine: HarnessKind? = nil,
        agentName: String? = nil,
        modelID: String? = nil,
        modelName: String? = nil,
        effort: HarnessReasoningEffort? = nil,
        fastMode: Bool = false,
        deviceName: String? = nil,
        pickedByAuto: Bool = false,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        durationSeconds: Double? = nil
    ) {
        self.source = source
        self.engine = engine
        self.agentName = agentName
        self.modelID = modelID
        self.modelName = modelName
        self.effort = effort
        self.fastMode = fastMode
        self.deviceName = deviceName
        self.pickedByAuto = pickedByAuto
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.durationSeconds = durationSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = (try? c.decodeIfPresent(String.self, forKey: .source)).flatMap(Source.init(rawValue:)) ?? .model
        engine = (try? c.decodeIfPresent(String.self, forKey: .engine)).flatMap(HarnessKind.init(rawValue:))
        agentName = try c.decodeIfPresent(String.self, forKey: .agentName)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName)
        effort = (try? c.decodeIfPresent(String.self, forKey: .effort)).flatMap(HarnessReasoningEffort.init(rawValue:))
        fastMode = try c.decodeIfPresent(Bool.self, forKey: .fastMode) ?? false
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName)
        pickedByAuto = try c.decodeIfPresent(Bool.self, forKey: .pickedByAuto) ?? false
        inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens)
        outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
    }

    public func footnote(localLabel: String = "On this Mac") -> String {
        if source == .pageExcerpts { return "Quotes only · no model" }
        var parts: [String] = []
        if source == .remote, let deviceName, !deviceName.isEmpty {
            parts.append(deviceName)
        }
        switch engine {
        case .foundationModels:
            parts += [localLabel, "Apple Intelligence"]
        case .claudeCode:
            parts.append("Claude")
        case .codex:
            parts.append("Codex")
        case .swiftLite:
            parts.append(agentName ?? "Swift Lite")
        case .acp, .none:
            if let agentName, !agentName.isEmpty { parts.append(agentName) }
        }
        if let modelName, !modelName.isEmpty {
            parts.append(modelName)
        }
        if let effort, engine != .foundationModels {
            parts.append(effort.title)
        }
        if fastMode {
            parts.append("Fast")
        }
        return parts.isEmpty ? localLabel : parts.joined(separator: " · ")
    }

    public var detailTooltip: String {
        var lines: [String] = []
        if source == .pageExcerpts {
            lines.append("Quotes only (no model ran)")
        } else if let modelID, !modelID.isEmpty {
            lines.append(modelID)
        } else if let modelName, !modelName.isEmpty {
            lines.append(modelName)
        } else {
            lines.append(footnote())
        }
        var meta: [String] = []
        if let effort, engine != .foundationModels { meta.append("Effort: \(effort.title)") }
        if fastMode { meta.append("Fast") }
        if pickedByAuto { meta.append("Picked by Auto") }
        if !meta.isEmpty { lines.append(meta.joined(separator: " · ")) }
        var stats: [String] = []
        if let durationSeconds {
            stats.append(String(format: "%.1f s", durationSeconds))
        }
        if let inputTokens, let outputTokens, (inputTokens > 0 || outputTokens > 0) {
            stats.append("\(Self.formatTokens(inputTokens)) in / \(Self.formatTokens(outputTokens)) out")
        }
        if !stats.isEmpty { lines.append(stats.joined(separator: " · ")) }
        return lines.joined(separator: "\n")
    }

    public var spokenLabel: String {
        if source == .pageExcerpts { return "Quoted from the page with no model" }
        let base = footnote().replacingOccurrences(of: " · ", with: ", ")
        return "Answered by \(base)"
    }

    private static func formatTokens(_ count: Int) -> String {
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

public enum ReversibilityLevel: String, Codable, Sendable, Hashable {
    case ohmCanUndo
    case siteCanUndo
    case irreversible
}

public struct BrowserProfile: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var name: String
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

public struct BrowserSpace: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var profileID: UUID
    public var name: String
    public var symbolName: String
    public var tint: SpaceTint
    public var kind: SpaceKind
    public var isLocked: Bool
    public var gitBranch: String?
    public var devPort: Int?
    /// Look from the Space customizer; nil keeps the classic `tint` look. Older builds ignore this key and still
    /// read `tint`, which the customizer keeps on the nearest classic accent.
    public var theme: SpaceTheme?
    /// Ask model and trust for this Space; nil follows the global defaults.
    public var askModel: AskModelSelection?
    public var trustDialMode: TrustDialMode?

    public init(
        id: UUID = UUID(),
        profileID: UUID,
        name: String,
        symbolName: String = "globe",
        tint: SpaceTint = .cobalt,
        kind: SpaceKind = .everyday,
        isLocked: Bool = false,
        gitBranch: String? = nil,
        devPort: Int? = nil
    ) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.symbolName = symbolName
        self.tint = tint
        self.kind = kind
        self.isLocked = isLocked
        self.gitBranch = gitBranch
        self.devPort = devPort
    }

    private enum CodingKeys: String, CodingKey {
        case id, profileID, name, symbolName, tint, kind, isLocked, gitBranch, devPort, theme, askModel, trustDialMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        profileID = try c.decode(UUID.self, forKey: .profileID)
        name = try c.decode(String.self, forKey: .name)
        symbolName = try c.decode(String.self, forKey: .symbolName)
        tint = try c.decode(SpaceTint.self, forKey: .tint)
        kind = try c.decode(SpaceKind.self, forKey: .kind)
        isLocked = try c.decode(Bool.self, forKey: .isLocked)
        gitBranch = try c.decodeIfPresent(String.self, forKey: .gitBranch)
        devPort = try c.decodeIfPresent(Int.self, forKey: .devPort)
        // A theme this build can't read falls back to the tint look instead of failing the whole saved session.
        theme = (try? c.decodeIfPresent(SpaceTheme.self, forKey: .theme)).flatMap { $0 }
        askModel = (try? c.decodeIfPresent(AskModelSelection.self, forKey: .askModel)).flatMap { $0 }
        trustDialMode = (try? c.decodeIfPresent(TrustDialMode.self, forKey: .trustDialMode)).flatMap { $0 }
    }
}

public struct BrowserTab: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var spaceID: UUID
    public var kind: TabKind
    public var parentFolderID: UUID?
    public var title: String
    public var urlString: String
    public var homeURLString: String?
    public var faviconSymbol: String
    public var engine: BrowserEngine
    public var openedBy: TabOpenSource
    public var sourceBundleID: String?
    public var openedAt: Date
    public var lastActiveAt: Date
    public var archivedAt: Date?
    public var isHibernated: Bool
    public var isPlayingAudio: Bool
    public var isMuted: Bool
    public var isCapturingMic: Bool
    public var isCapturingCamera: Bool
    public var hasDirtyForm: Bool
    public var isReaderAvailable: Bool
    public var isReaderActive: Bool
    public var shieldsEnabled: Bool
    public var blockedCount: Int
    public var cookieBannerRejected: Bool
    public var stateBlobSHA: String?
    public var thumbBlobSHA: String?
    public var readableTextPreview: String?
    /// Invisible tab provenance ("Tabs Remember Why" + "Ask Across Trail"): never mutates sidebar indentation.
    public var originTabID: UUID?
    public var trailRootID: UUID?
    public var whyOpened: String?
    /// The user's name for the tab (`renameTab`). nil shows the page title.
    public var customTitle: String?

    public init(
        id: UUID = UUID(),
        spaceID: UUID,
        kind: TabKind = .tab,
        parentFolderID: UUID? = nil,
        title: String,
        urlString: String,
        homeURLString: String? = nil,
        faviconSymbol: String = "globe",
        engine: BrowserEngine = .webkit,
        openedBy: TabOpenSource = .user,
        sourceBundleID: String? = nil,
        openedAt: Date = Date(),
        lastActiveAt: Date = Date(),
        archivedAt: Date? = nil,
        isHibernated: Bool = false,
        isPlayingAudio: Bool = false,
        isMuted: Bool = false,
        isCapturingMic: Bool = false,
        isCapturingCamera: Bool = false,
        hasDirtyForm: Bool = false,
        isReaderAvailable: Bool = false,
        isReaderActive: Bool = false,
        shieldsEnabled: Bool = true,
        blockedCount: Int = 0,
        cookieBannerRejected: Bool = false,
        stateBlobSHA: String? = nil,
        thumbBlobSHA: String? = nil,
        readableTextPreview: String? = nil,
        originTabID: UUID? = nil,
        trailRootID: UUID? = nil,
        whyOpened: String? = nil,
        customTitle: String? = nil
    ) {
        self.id = id
        self.spaceID = spaceID
        self.kind = kind
        self.parentFolderID = parentFolderID
        self.title = title
        self.urlString = urlString
        self.homeURLString = homeURLString ?? ((kind == .pinned || kind == .favorite) ? urlString : nil)
        self.faviconSymbol = faviconSymbol
        self.engine = engine
        self.openedBy = openedBy
        self.sourceBundleID = sourceBundleID
        self.openedAt = openedAt
        self.lastActiveAt = lastActiveAt
        self.archivedAt = archivedAt
        self.isHibernated = isHibernated
        self.isPlayingAudio = isPlayingAudio
        self.isMuted = isMuted
        self.isCapturingMic = isCapturingMic
        self.isCapturingCamera = isCapturingCamera
        self.hasDirtyForm = hasDirtyForm
        self.isReaderAvailable = isReaderAvailable
        self.isReaderActive = isReaderActive
        self.shieldsEnabled = shieldsEnabled
        self.blockedCount = blockedCount
        self.cookieBannerRejected = cookieBannerRejected
        self.stateBlobSHA = stateBlobSHA
        self.thumbBlobSHA = thumbBlobSHA
        self.readableTextPreview = readableTextPreview
        self.originTabID = originTabID
        self.trailRootID = trailRootID
        self.whyOpened = whyOpened
        self.customTitle = customTitle
    }

    /// The user's name for the tab when set, otherwise the page title.
    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return title
    }

    public var url: URL? { URL(string: urlString) }
    public var hostDisplay: String {
        guard let host = url?.host else { return urlString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    public var hasDriftedFromHome: Bool {
        guard let home = homeURLString else { return false }
        return Self.normalizedHomeComparisonKey(home) != Self.normalizedHomeComparisonKey(urlString)
    }

    private static func normalizedHomeComparisonKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if var components = URLComponents(string: trimmed) {
            while components.path.hasSuffix("/") {
                components.path.removeLast()
            }
            if let str = components.string {
                return str
            }
        }
        var s = trimmed
        while s.count > 1, s.hasSuffix("/"), !s.hasSuffix("://") {
            s.removeLast()
        }
        return s
    }
}

public struct TabFolder: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var spaceID: UUID
    public var name: String
    public var isExpanded: Bool

    public init(id: UUID = UUID(), spaceID: UUID, name: String, isExpanded: Bool = true) {
        self.id = id
        self.spaceID = spaceID
        self.name = name
        self.isExpanded = isExpanded
    }
}

/// Which half of the page a tab is dropped on to open Split View: leading is the left (primary) pane.
public enum SplitSide: String, Sendable, Codable, Hashable {
    case leading, trailing
}

public struct SplitSession: Codable, Sendable, Hashable {
    public var primaryTabID: UUID
    public var secondaryTabID: UUID
    public var splitRatio: Double

    public init(primaryTabID: UUID, secondaryTabID: UUID, splitRatio: Double = 0.5) {
        self.primaryTabID = primaryTabID
        self.secondaryTabID = secondaryTabID
        self.splitRatio = splitRatio
    }
}

public struct LaterItem: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var urlString: String
    public var title: String
    public var spaceID: UUID
    public var addedAt: Date
    public var readAt: Date?
    public var excerpt: String
    public var textBlobSHA: String?

    public init(
        id: UUID = UUID(),
        urlString: String,
        title: String,
        spaceID: UUID,
        addedAt: Date = Date(),
        readAt: Date? = nil,
        excerpt: String = "",
        textBlobSHA: String? = nil
    ) {
        self.id = id
        self.urlString = urlString
        self.title = title
        self.spaceID = spaceID
        self.addedAt = addedAt
        self.readAt = readAt
        self.excerpt = excerpt
        self.textBlobSHA = textBlobSHA
    }
}

public struct SitePolicy: Codable, Sendable, Hashable {
    public var profileID: UUID
    public var etld1: String
    public var enginePin: BrowserEngine?
    public var shieldsEnabled: Bool
    public var cookieBannerReject: Bool
    /// Doctor step 1: page-hiding CSS rules and scriptlets are off for this site; network blocking stays on.
    public var cosmeticFiltersDisabled: Bool
    /// Doctor step 4: "Continue with…" sign-in SDKs load on this site even though they are trackers elsewhere.
    public var allowThirdPartySignIn: Bool
    public var fixLevel: Int
    public var zoomLevel: Double
    public var updatedAt: Date

    public init(
        profileID: UUID,
        etld1: String,
        enginePin: BrowserEngine? = nil,
        shieldsEnabled: Bool = true,
        cookieBannerReject: Bool = true,
        cosmeticFiltersDisabled: Bool = false,
        allowThirdPartySignIn: Bool = false,
        fixLevel: Int = 0,
        zoomLevel: Double = 1.0,
        updatedAt: Date = Date()
    ) {
        self.profileID = profileID
        self.etld1 = etld1
        self.enginePin = enginePin
        self.shieldsEnabled = shieldsEnabled
        self.cookieBannerReject = cookieBannerReject
        self.cosmeticFiltersDisabled = cosmeticFiltersDisabled
        self.allowThirdPartySignIn = allowThirdPartySignIn
        self.fixLevel = fixLevel
        self.zoomLevel = zoomLevel
        self.updatedAt = updatedAt
    }

    /// Policies saved before the Doctor fields existed decode with both fixes off.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profileID = try c.decode(UUID.self, forKey: .profileID)
        etld1 = try c.decode(String.self, forKey: .etld1)
        enginePin = try c.decodeIfPresent(BrowserEngine.self, forKey: .enginePin)
        shieldsEnabled = try c.decode(Bool.self, forKey: .shieldsEnabled)
        cookieBannerReject = try c.decode(Bool.self, forKey: .cookieBannerReject)
        cosmeticFiltersDisabled = try c.decodeIfPresent(Bool.self, forKey: .cosmeticFiltersDisabled) ?? false
        allowThirdPartySignIn = try c.decodeIfPresent(Bool.self, forKey: .allowThirdPartySignIn) ?? false
        fixLevel = try c.decode(Int.self, forKey: .fixLevel)
        zoomLevel = try c.decode(Double.self, forKey: .zoomLevel)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

public struct RouteRule: Codable, Sendable, Hashable {
    public var host: String
    public var sourceBundleID: String
    public var spaceID: UUID
    public var isCorrection: Bool
    public var createdAt: Date

    public init(
        host: String = "",
        sourceBundleID: String = "",
        spaceID: UUID,
        isCorrection: Bool = true,
        createdAt: Date = Date()
    ) {
        self.host = host
        self.sourceBundleID = sourceBundleID
        self.spaceID = spaceID
        self.isCorrection = isCorrection
        self.createdAt = createdAt
    }
}

public struct HistoryEntry: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var urlString: String
    public var title: String
    public var etld1: String
    public var spaceID: UUID
    public var visitCount: Int
    public var lastVisit: Date

    public init(
        id: UUID = UUID(),
        urlString: String,
        title: String,
        etld1: String,
        spaceID: UUID,
        visitCount: Int = 1,
        lastVisit: Date = Date()
    ) {
        self.id = id
        self.urlString = urlString
        self.title = title
        self.etld1 = etld1
        self.spaceID = spaceID
        self.visitCount = visitCount
        self.lastVisit = lastVisit
    }
}

public struct SavedDraft: Codable, Sendable, Hashable {
    public var origin: String
    public var urlString: String
    public var fieldSignature: String
    public var text: String
    public var updatedAt: Date

    public init(origin: String, urlString: String, fieldSignature: String, text: String, updatedAt: Date = Date()) {
        self.origin = origin
        self.urlString = urlString
        self.fieldSignature = fieldSignature
        self.text = text
        self.updatedAt = updatedAt
    }
}

public enum RemoteLinkQuality: String, Codable, Sendable, Hashable {
    case lan
    case tailnet
    case cellular
    case asleep

    public var glyph: String {
        switch self {
        case .lan: return "•"
        case .tailnet: return "◦"
        case .cellular: return "▵"
        case .asleep: return "☾"
        }
    }
}

public struct RemoteAgentSummary: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var providerName: String
    public var label: String
    public var status: String
    public var isRunning: Bool
    public var diffStat: String?

    public init(id: UUID = UUID(), providerName: String, label: String, status: String, isRunning: Bool, diffStat: String? = nil) {
        self.id = id
        self.providerName = providerName
        self.label = label
        self.status = status
        self.isRunning = isRunning
        self.diffStat = diffStat
    }
}

public struct RemotePreviewPort: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var projectName: String
    public var branch: String
    public var ports: [Int]

    public init(id: UUID = UUID(), projectName: String, branch: String, ports: [Int]) {
        self.id = id
        self.projectName = projectName
        self.branch = branch
        self.ports = ports
    }
}

public struct RemoteApprovalRequest: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var domain: String
    public var actionTitle: String
    public var targetButtonTitle: String
    public var impactSummary: String
    public var reversibility: ReversibilityLevel
    public var editableFields: [String: String]
    public var modelNote: String
    public var requiresBiometry: Bool

    public init(
        id: UUID = UUID(),
        domain: String,
        actionTitle: String,
        targetButtonTitle: String? = nil,
        impactSummary: String,
        reversibility: ReversibilityLevel,
        editableFields: [String: String] = [:],
        modelNote: String = "",
        requiresBiometry: Bool = true
    ) {
        self.id = id
        self.domain = domain
        self.actionTitle = actionTitle
        self.targetButtonTitle = targetButtonTitle ?? actionTitle
        self.impactSummary = impactSummary
        self.reversibility = reversibility
        self.editableFields = editableFields
        self.modelNote = modelNote
        self.requiresBiometry = requiresBiometry
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        domain = try c.decode(String.self, forKey: .domain)
        actionTitle = try c.decode(String.self, forKey: .actionTitle)
        targetButtonTitle = try c.decodeIfPresent(String.self, forKey: .targetButtonTitle) ?? actionTitle
        impactSummary = try c.decode(String.self, forKey: .impactSummary)
        reversibility = try c.decode(ReversibilityLevel.self, forKey: .reversibility)
        editableFields = try c.decode([String: String].self, forKey: .editableFields)
        modelNote = try c.decode(String.self, forKey: .modelNote)
        requiresBiometry = try c.decode(Bool.self, forKey: .requiresBiometry)
    }
}

public struct PageCitation: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var index: Int
    public var tabID: UUID
    public var tabTitle: String
    public var excerpt: String
    public var paragraphIndex: Int?

    public init(
        id: UUID = UUID(),
        index: Int,
        tabID: UUID,
        tabTitle: String,
        excerpt: String,
        paragraphIndex: Int? = nil
    ) {
        self.id = id
        self.index = index
        self.tabID = tabID
        self.tabTitle = tabTitle
        self.excerpt = excerpt
        self.paragraphIndex = paragraphIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        index = try c.decode(Int.self, forKey: .index)
        tabID = try c.decode(UUID.self, forKey: .tabID)
        tabTitle = try c.decode(String.self, forKey: .tabTitle)
        excerpt = try c.decode(String.self, forKey: .excerpt)
        paragraphIndex = try c.decodeIfPresent(Int.self, forKey: .paragraphIndex)
    }
}

public struct TabComparisonRow: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var tabID: UUID
    public var title: String
    public var host: String
    public var summary: String
    public var readerReady: Bool
    public var linkCount: Int

    public init(
        id: UUID = UUID(),
        tabID: UUID,
        title: String,
        host: String,
        summary: String,
        readerReady: Bool,
        linkCount: Int
    ) {
        self.id = id
        self.tabID = tabID
        self.title = title
        self.host = host
        self.summary = summary
        self.readerReady = readerReady
        self.linkCount = linkCount
    }
}

/// A provider/model switch inside one Ask thread, rendered as a hairline divider above the turn.
public struct AskHandoffEvent: Codable, Sendable, Hashable {
    public var fromProvider: String
    public var fromModel: String?
    public var toProvider: String
    public var toModel: String?
    public var transferredTurnCount: Int
    public var timestamp: Date

    public init(
        fromProvider: String,
        fromModel: String? = nil,
        toProvider: String,
        toModel: String? = nil,
        transferredTurnCount: Int = 0,
        timestamp: Date = Date()
    ) {
        self.fromProvider = fromProvider
        self.fromModel = fromModel
        self.toProvider = toProvider
        self.toModel = toModel
        self.transferredTurnCount = transferredTurnCount
        self.timestamp = timestamp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fromProvider = try c.decode(String.self, forKey: .fromProvider)
        fromModel = try c.decodeIfPresent(String.self, forKey: .fromModel)
        toProvider = try c.decode(String.self, forKey: .toProvider)
        toModel = try c.decodeIfPresent(String.self, forKey: .toModel)
        transferredTurnCount = try c.decodeIfPresent(Int.self, forKey: .transferredTurnCount) ?? 0
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
    }
}

public struct AskMessage: Identifiable, Codable, Sendable, Hashable {
    public enum Role: String, Codable, Sendable, Hashable {
        case user
        case assistant
    }

    public let id: UUID
    public var role: Role
    public var text: String
    public var citations: [PageCitation]
    public var comparisonRows: [TabComparisonRow]?
    public var isStreaming: Bool
    public var error: String?
    public var timestamp: Date
    public var spaceID: UUID?
    public var threadID: UUID?
    public var route: AskRouteStamp?
    public var provider: HarnessKind?
    public var handoff: AskHandoffEvent?

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        citations: [PageCitation] = [],
        comparisonRows: [TabComparisonRow]? = nil,
        isStreaming: Bool = false,
        error: String? = nil,
        timestamp: Date = Date(),
        spaceID: UUID? = nil,
        threadID: UUID? = nil,
        route: AskRouteStamp? = nil,
        provider: HarnessKind? = nil,
        handoff: AskHandoffEvent? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.citations = citations
        self.comparisonRows = comparisonRows
        self.isStreaming = isStreaming
        self.error = error
        self.timestamp = timestamp
        self.spaceID = spaceID
        self.threadID = threadID
        self.route = route
        self.provider = provider
        self.handoff = handoff
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        citations = try c.decodeIfPresent([PageCitation].self, forKey: .citations) ?? []
        comparisonRows = try c.decodeIfPresent([TabComparisonRow].self, forKey: .comparisonRows)
        isStreaming = try c.decodeIfPresent(Bool.self, forKey: .isStreaming) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
        spaceID = try c.decodeIfPresent(UUID.self, forKey: .spaceID)
        threadID = try c.decodeIfPresent(UUID.self, forKey: .threadID)
        route = try c.decodeIfPresent(AskRouteStamp.self, forKey: .route)
        provider = (try? c.decodeIfPresent(String.self, forKey: .provider)).flatMap(HarnessKind.init(rawValue:))
        handoff = try c.decodeIfPresent(AskHandoffEvent.self, forKey: .handoff)
    }
}

public enum ActionUndoKind: Codable, Sendable, Hashable {
    case reopenTab(BrowserTab)
    case toggleShields(tabID: UUID)
    case switchEngine(tabID: UUID, previous: BrowserEngine)
    case navigateBack(tabID: UUID, previousURL: String)
    case moveSpace(tabID: UUID, previousSpaceID: UUID)
    case externalIrreversible(note: String)
}

public struct ActionTimelineEntry: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var title: String
    public var detail: String
    public var source: String
    public var timestamp: Date
    public var undoKind: ActionUndoKind
    public var isUndone: Bool
    public var spaceID: UUID?

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String,
        source: String = "You",
        timestamp: Date = Date(),
        undoKind: ActionUndoKind,
        isUndone: Bool = false,
        spaceID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.source = source
        self.timestamp = timestamp
        self.undoKind = undoKind
        self.isUndone = isUndone
        self.spaceID = spaceID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decode(String.self, forKey: .detail)
        source = try c.decode(String.self, forKey: .source)
        timestamp = try c.decode(Date.self, forKey: .timestamp)
        undoKind = try c.decode(ActionUndoKind.self, forKey: .undoKind)
        isUndone = try c.decode(Bool.self, forKey: .isUndone)
        spaceID = try c.decodeIfPresent(UUID.self, forKey: .spaceID)
    }
}

public struct RemoteDeviceState: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var name: String
    public var modelSymbol: String
    public var linkQuality: RemoteLinkQuality
    public var memoryFootprintMB: Int
    public var reclaimableMB: Int
    public var pendingApprovals: [RemoteApprovalRequest]
    public var agents: [RemoteAgentSummary]
    public var previewPorts: [RemotePreviewPort]
    public var overnightSummary: String?
    public var spaces: [String: [BrowserTab]]
    public var askRoute: AskRouteStamp?

    public init(
        id: UUID = UUID(),
        name: String,
        modelSymbol: String,
        linkQuality: RemoteLinkQuality,
        memoryFootprintMB: Int,
        reclaimableMB: Int,
        pendingApprovals: [RemoteApprovalRequest] = [],
        agents: [RemoteAgentSummary] = [],
        previewPorts: [RemotePreviewPort] = [],
        overnightSummary: String? = nil,
        spaces: [String: [BrowserTab]] = [:],
        askRoute: AskRouteStamp? = nil
    ) {
        self.id = id
        self.name = name
        self.modelSymbol = modelSymbol
        self.linkQuality = linkQuality
        self.memoryFootprintMB = memoryFootprintMB
        self.reclaimableMB = reclaimableMB
        self.pendingApprovals = pendingApprovals
        self.agents = agents
        self.previewPorts = previewPorts
        self.overnightSummary = overnightSummary
        self.spaces = spaces
        self.askRoute = askRoute
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        modelSymbol = try c.decode(String.self, forKey: .modelSymbol)
        linkQuality = try c.decode(RemoteLinkQuality.self, forKey: .linkQuality)
        memoryFootprintMB = try c.decode(Int.self, forKey: .memoryFootprintMB)
        reclaimableMB = try c.decode(Int.self, forKey: .reclaimableMB)
        pendingApprovals = try c.decodeIfPresent([RemoteApprovalRequest].self, forKey: .pendingApprovals) ?? []
        agents = try c.decodeIfPresent([RemoteAgentSummary].self, forKey: .agents) ?? []
        previewPorts = try c.decodeIfPresent([RemotePreviewPort].self, forKey: .previewPorts) ?? []
        overnightSummary = try c.decodeIfPresent(String.self, forKey: .overnightSummary)
        spaces = try c.decodeIfPresent([String: [BrowserTab]].self, forKey: .spaces) ?? [:]
        askRoute = try c.decodeIfPresent(AskRouteStamp.self, forKey: .askRoute)
    }
}

public struct CommandBarResult: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case openTab(UUID)
        case archivedTab(UUID)
        case laterItem(UUID)
        case history(String)
        case command(String, String)
        case navigate(String)
        case search(String)
        case remoteTask(String)
        case calculation(expression: String, formattedResult: String)
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let shortcutHint: String?
    public let kind: Kind

    public init(id: String, title: String, subtitle: String, symbolName: String, shortcutHint: String? = nil, kind: Kind) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.shortcutHint = shortcutHint
        self.kind = kind
    }
}
