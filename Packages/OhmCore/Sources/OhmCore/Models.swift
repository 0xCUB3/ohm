import Foundation

public enum BrowserEngine: String, Codable, Sendable, Hashable {
    case webkit
    case compatibility
}

/// How far agents act without the person. `AgentActionGate` holds what each mode allows, and the raw values stay as
/// they were first saved.
public enum TrustDialMode: String, Codable, Sendable, Hashable, CaseIterable {
    case look
    case ask
    case handsFree

    public var title: String {
        switch self {
        case .look: return "Read only"
        case .ask: return "Ask"
        case .handsFree: return "Full Access"
        }
    }

    public var subtitle: String {
        switch self {
        case .look: return "Reads pages and answers. Never clicks, types or changes anything."
        case .ask:
            return
                "Reads and browses freely. Asks before it submits, signs in, sends, deletes, uploads, downloads, runs a script, buys, or opens a new site after a page you’re signed in to."
        case .handsFree:
            return
                "Does everything on its own, including signing in with saved passwords you let agents use. Asks before it pays, and before it sends text from a page you’re signed in to somewhere else."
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

public enum ReversibilityLevel: String, Codable, Sendable, Hashable {
    case ohmCanUndo
    case siteCanUndo
    case irreversible
}

public struct RemoteAgentSummary: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var providerName: String
    public var label: String
    public var status: String
    public var isRunning: Bool
    public var diffStat: String?

    public init(
        id: UUID = UUID(), providerName: String, label: String, status: String, isRunning: Bool, diffStat: String? = nil
    ) {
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
