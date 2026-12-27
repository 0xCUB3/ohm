import Foundation

// MARK: - Types

public struct MemoryDistillationReport: Sendable, Equatable {
    public internal(set) var added = 0
    public internal(set) var replaced = 0
    public internal(set) var confirmed = 0
    public internal(set) var pendingReview = 0
    public internal(set) var rejected = 0
    public internal(set) var changes: [MemoryChangeEntry] = []
}

public struct DistilledMemoryChange: Sendable, Equatable, Codable {
    public enum Action: Sendable, Equatable, Codable {
        case add
        case replace(targetID: String)
        case confirm(targetID: String)

        var targetID: String? {
            switch self {
            case .add: nil
            case .replace(let id), .confirm(let id): id
            }
        }
    }

    // MARK: - Variables

    public let action: Action
    public let category: MemoryCategory
    public let subject: String?
    public let predicate: String?
    public let text: String
    public let quote: String?
    public let scope: MemoryOwner?
    public let sourceKind: MemorySourceKind
    public let sourceChatID: UUID?
    public let confidence: Double

    // MARK: - Initializers

    public init(
        action: Action = .add, category: MemoryCategory, subject: String? = nil, predicate: String? = nil,
        text: String, quote: String? = nil, scope: MemoryOwner? = nil, sourceKind: MemorySourceKind = .chat,
        sourceChatID: UUID? = nil, confidence: Double = 1
    ) {
        self.action = action
        self.category = category
        self.subject = subject
        self.predicate = predicate
        self.text = text
        self.quote = quote
        self.scope = scope
        self.sourceKind = sourceKind
        self.sourceChatID = sourceChatID
        self.confidence = confidence
    }

    // MARK: - Actions - Verification

    /// Separate words at punctuation and require whole words, so "I use Vim" cannot attest "I use Vimium".
    private static func words(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .split { $0.isWhitespace || $0.isPunctuation }.joined(separator: " ")
    }

    static func optedOut(_ text: String) -> Bool {
        words(text).contains(
            /\b(?:(?:do not|don t|dont|never) (?:remember|save|store|memorize|record|learn|retain|keep)|off the record|forget (?:this|that)|keep this private)\b/
        )
    }

    static func containsSecret(_ text: String) -> Bool {
        MemoryRiskScanner.scrubSecrets(text).scrubbed != text || text.localizedCaseInsensitiveContains("[redacted")
            || containsPrivateNumber(text)
    }

    static func containsPrivateNumber(_ text: String) -> Bool {
        text.contains(/\b(?:\d[ -]?){12,18}\d\b|\b\d{3}-\d{2}-\d{4}\b/)
            || text.contains(
                /\b(?:otp|pin|passcode|code|2fa)\b\D{0,24}\d[ -]?(?:\d[ -]?){2,8}\d\b/.ignoresCase())
    }

    func verifiedOwner(userText: String?, spaceID: UUID?, preferences: MemoryLearningPreferences) -> MemoryOwner? {
        guard preferences.enabledCategories.contains(category), (0...1).contains(confidence),
            text.utf8.count <= 4096, (quote?.utf8.count ?? 0) <= 2048,
            [subject, predicate].compactMap({ $0 }).allSatisfy({ $0.utf8.count <= 256 && !Self.words($0).isEmpty }),
            !MemoryVault.cleanNoteText(text).isEmpty,
            !Self.containsSecret(evidence), !Self.optedOut(evidence)
        else { return nil }
        switch sourceKind {
        case .chat:
            guard preferences.learnFromChats, let quote, let userText, !Self.words(quote).isEmpty,
                !Self.optedOut(userText), !Self.containsSecret(userText),
                (" " + Self.words(userText) + " ").contains(" " + Self.words(quote) + " ")
            else { return nil }
        case .activity:
            guard preferences.learnFromActivity, sourceChatID == nil else { return nil }
        default: return nil
        }
        let local = spaceID.map(MemoryOwner.space)
        guard scope == nil || scope == .shared || scope == local else { return nil }
        if let local, scope == local || sourceKind == .activity || !category.sharedByDefault {
            return local
        }
        return preferences.defaultOwner(for: category, spaceID: spaceID)
    }

    private var evidence: String { [subject, predicate, text, quote].compactMap { $0 }.joined(separator: "\n") }

    static func requiresReview(_ evidence: String) -> Bool {
        !MemoryRiskScanner.scan(evidence).isEmpty
            || evidence.contains(
                /\b(?:password|passphrase|secret|credentials?|api[ _-]?key|private key|seed phrase|recovery phrase)\b/
                    .ignoresCase())
    }

    var needsReview: Bool {
        !MemoryWriteGate().approves(isRule: category == .preference, flagged: Self.requiresReview(evidence))
    }
}
