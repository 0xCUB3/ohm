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
        case .ask: return "Auto"
        case .handsFree: return "Full Access"
        }
    }

    public var symbolName: String {
        switch self {
        case .look: return "eye"
        case .ask: return "hand.raised"
        case .handsFree: return "bolt"
        }
    }

    public var subtitle: String {
        switch self {
        case .look: return "Reads pages and a chat’s folder, and answers. Never clicks, types or changes anything."
        case .ask:
            return
                "Reads, navigates, and works in a chat’s folder directly. Asks before it submits, signs in, sends, deletes, uploads, downloads, runs a script, sends signed-in text to another site, or pays."
        case .handsFree:
            return
                "Does everything on its own, including saved passwords you let agents use. Always asks before it pays or sends text from a page you’re signed in to somewhere else."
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
    case claudeCode
    case codex
    case acp
    case pi

    /// The kinds that run a CLI agent, in the order one is picked.
    public static let agents: [HarnessKind] = [.claudeCode, .codex, .acp, .pi]

    /// The built-in kinds Ask can run locally, keeping CLI coding agents ahead of on-device models.
    public static let builtInAskKinds: [HarnessKind] = agents + [.foundationModels]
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
            binaryCandidates: ["agy", "antigravity-acp", "antigravity"],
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
            binaryCandidates: ["kiro-cli"],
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
            harnessKind: .pi,
            binaryCandidates: ["pi"],
            defaultArguments: [],
            installHint: "npm i -g @earendil-works/pi-coding-agent",
            signInHint: "pi auth login <provider>",
            symbolName: "pi",
            accentHex: 0x0EA5E9,
            supportsCustomArguments: false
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
        HarnessProviderDescriptor(
            id: "apple-intelligence",
            displayName: "Apple Intelligence",
            subtitle: "On-device Apple Foundation Models",
            harnessKind: .foundationModels,
            binaryCandidates: [],
            defaultArguments: [],
            installHint: "Turn on Apple Intelligence in System Settings",
            signInHint: nil,
            symbolName: "apple.intelligence",
            accentHex: 0xAF52DE,
            supportsCustomArguments: false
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

/// Providers define their own levels. RawRepresentable's single-string Codable keeps saved requests compatible.
public struct HarnessReasoningEffort: RawRepresentable, Codable, Sendable, Hashable, Comparable {
    // MARK: - Static Variables

    public static let off = Self("off", modelTier: .fast, hint: "No extra thinking")
    public static let minimal = Self("minimal", modelTier: .fast, hint: "Fastest")
    public static let low = Self("low", modelTier: .fast, hint: "Quick answers")
    public static let medium = Self("medium", modelTier: .auto, shortTitle: "Med", hint: "Balanced")
    public static let high = Self("high", modelTier: .smart, hint: "Thinks longer")
    public static let xhigh = Self("xhigh", title: "Extra High", shortTitle: "XHigh", hint: "Thinks hardest")
    public static let max = Self("max", hint: "Slowest, deepest")
    public static let knownScale: [Self] = [.off, .minimal, .low, .medium, .high, .xhigh, .max]
    public static let standardScale: [Self] = [.off, .low, .medium, .high, .max]

    // MARK: - Variables

    public let rawValue: String
    public let modelTier: ModelTier
    public let title: String
    public let shortTitle: String
    public let hint: String

    private var rank: Int { Self.knownScale.firstIndex(of: self) ?? Self.knownScale.count }

    // MARK: - Initializers

    private init(
        _ id: String, modelTier: ModelTier = .best, title: String? = nil, shortTitle: String? = nil, hint: String? = nil
    ) {
        rawValue = id
        self.modelTier = modelTier
        self.title = title ?? id.split { $0 == "_" || $0 == "-" }.map { $0.capitalized }.joined(separator: " ")
        self.shortTitle = shortTitle ?? self.title
        self.hint = hint ?? self.title
    }

    public init?(rawValue: String) {
        let id = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        self = Self.knownScale.first { $0.rawValue == id } ?? Self(id)
    }

    // MARK: - Ordering

    /// For unordered maps only. The spelling of two custom levels says nothing about their relative strength.
    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.rank, lhs.rawValue) < (rhs.rank, rhs.rawValue)
    }

    public func clamped(to supported: [Self]) -> Self {
        if supported.contains(self) { return self }
        let known = Self.knownScale.filter(supported.contains)
        if rank == Self.knownScale.count {
            // Without a comparable level, prefer the highest known one over turning reasoning off.
            return known.last(where: { $0 != .off }) ?? supported.first(where: { $0 != .off }) ?? supported.first
                ?? self
        }
        return known.last(where: { $0 < self }) ?? known.first ?? supported.first ?? self
    }
}

public enum ReversibilityLevel: String, Codable, Sendable, Hashable {
    case ohmCanUndo
    case siteCanUndo
    case irreversible
}
