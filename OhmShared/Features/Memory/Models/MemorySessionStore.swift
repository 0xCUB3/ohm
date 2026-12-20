import Foundation
import Observation

// MARK: - Types

/// Whose memory Settings › Memory shows and changes: the shared notes, and
/// the notes of the Space `spaceID` when it names one. A private Space sees
/// and changes nothing, and the vault isn't touched for it.
struct BrowserMemoryAccess: Hashable, Sendable {
    static let shared = BrowserMemoryAccess(spaceID: nil, isPrivate: false)

    var spaceID: UUID?
    var isPrivate: Bool
}

/// Which notes a listing holds: the shared ones, or the Space's own.
enum BrowserMemoryScope: Hashable, Sendable {
    case shared
    case space
}

/// One note in the vault, as a listing shows it.
struct BrowserMemoryBlockRow: Identifiable, Hashable, Sendable {
    /// The note's block ID.
    let id: String
    let title: String
    /// The note's kind as the vault names it, such as `playbook` or `rule`.
    let kind: String
    let scopeLabel: String
    let excerpt: String
    /// The note's path inside the vault.
    let filePath: String
    let isShared: Bool
    let isPinned: Bool
    let isMuted: Bool
    /// Whether the person approved the note's exact text, which alone lets
    /// Ask use it.
    let isApproved: Bool
    let updatedAt: Date
    let hitCount: Int
    let tokenCost: Int
    /// Whether the note waits for the person's review, so Ask can't use it
    /// yet.
    var isPendingApproval = false
}

/// A note waiting for the person's review: one an agent proposed, an
/// imported rule, or a note edited outside Ohm.
struct BrowserMemoryProposal: Identifiable, Hashable, Sendable {
    /// The note's block ID.
    let id: String
    let title: String
    let body: String
    let kind: String
    let scopeLabel: String
    let filePath: String
    /// Where the note came from as the vault names it, such as `observed`.
    let source: String
    let sourceReference: String?
    /// The digest of exactly this text, which approving it names.
    let digest: String
    let updatedAt: Date
}

/// One change the vault can still undo.
struct BrowserMemoryJournalEntry: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let createdAt: Date
    let fileCount: Int
}

/// The vault at a glance, as Settings › Memory shows it.
struct BrowserMemorySummary: Hashable, Sendable {
    static let empty = BrowserMemorySummary()

    var vaultURL: URL?
    var sharedNotes = 0
    var spaceNotes = 0
    var pinnedNotes = 0
    var mutedNotes = 0
    var indexBytes: Int64 = 0
    var journalBytes: Int64 = 0
    var isIndexOpen = false
    /// How long the last turn's memory took to gather, in milliseconds.
    var lastRouteMilliseconds: Double?
    var proposals: [BrowserMemoryProposal] = []
    /// Undoable changes, newest first.
    var journal: [BrowserMemoryJournalEntry] = []
}

/// One file of an Aside import as its preview lists it: what happens to it
/// and why.
struct BrowserAsideImportItemSummary: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let action: String  // "Add", "Update", "Review", "Skip"
    let detail: String  // e.g. "Site playbook · overleaf.com" or skip reason
}

/// What importing an Aside vault would do, before anything is written.
struct BrowserAsideImportPreview: Hashable, Sendable {
    enum Change: Hashable, Sendable {
        case new
        case update
        case unchanged
    }

    struct Item: Identifiable, Hashable, Sendable {
        /// The note's block ID.
        let id: String
        let title: String
        let kind: String
        let scopeLabel: String
        let sourcePath: String
        let destinationPath: String
        let isProject: Bool
        let change: Change
        /// Whether the note waits for review after import, as rules do.
        let requiresReview: Bool
        let redactions: Int
        /// Lines of assistant refusal boilerplate left out of the note.
        let refusalsStripped: Int
    }

    let sourceURL: URL
    let items: [Item]
    let skippedCount: Int
    let duplicateLinesDropped: Int
    /// Secrets removed before staging, by kind.
    let redactionsByCategory: [String: Int]
    /// Every file the import reads, imported or skipped, in order.
    var itemSummaries: [BrowserAsideImportItemSummary] = []

    var newCount: Int { items.count { $0.change == .new } }
    var updateCount: Int { items.count { $0.change == .update } }
    var reviewCount: Int { items.count(where: \.requiresReview) }
    var refusalsStripped: Int { items.map(\.refusalsStripped).reduce(0, +) }
    var secretsScrubbed: Int { redactionsByCategory.values.reduce(0, +) }
    /// Project pages, which import as conventions scoped to their project.
    var projects: Int { items.count(where: \.isProject) }
    var playbooks: Int { count(of: "playbook") }

    /// How many notes of `kind`, as the vault names kinds, the import holds.
    func count(of kind: String) -> Int { items.count { $0.kind == kind } }
}

struct BrowserAsideImportSummary: Hashable, Sendable {
    let created: Int
    let updated: Int
    let unchanged: Int
    let pendingReview: Int
}

/// What consolidating the vault would change, before anything is written.
struct BrowserConsolidationPreview: Hashable, Sendable {
    struct Change: Identifiable, Hashable, Sendable {
        /// The note's block ID.
        let id: String
        let filePath: String
        let reason: String
        let beforeText: String
        /// The note this one duplicates, which stays.
        let keptBlockID: String?
    }

    /// Notes about one subject that disagree, which stay until the person
    /// resolves them.
    struct Contradiction: Identifiable, Hashable, Sendable {
        let subject: String
        let blockIDs: [String]
        let excerpts: [String]

        var id: String { blockIDs.joined(separator: "|") }
    }

    let changes: [Change]
    let contradictions: [Contradiction]

    var isEmpty: Bool { changes.isEmpty && contradictions.isEmpty }
}

struct BrowserConsolidationSummary: Hashable, Sendable {
    /// One undoable change for each batch applied.
    let transactionIDs: [String]
    let applied: Int
    let skipped: Int
}

/// Why a memory action didn't happen, ready to show.
struct BrowserMemoryFailure: LocalizedError, Hashable, Sendable {
    let errorDescription: String?
}

/// Ohm's memory vault on this device, as the store reaches it. Every call
/// takes the access it acts for, and a private one reads and writes nothing.
@MainActor
protocol BrowserMemoryBackend: AnyObject {
    func summary(for access: BrowserMemoryAccess) async throws -> BrowserMemorySummary
    func blocks(matching query: String, scope: BrowserMemoryScope?, for access: BrowserMemoryAccess) async throws
        -> [BrowserMemoryBlockRow]
    /// The note's whole text, which a listing's excerpt may cut short.
    func noteBody(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String?
    func pin(_ blockID: String, pinned: Bool, for access: BrowserMemoryAccess) async throws
    func setMuted(_ blockID: String, muted: Bool, for access: BrowserMemoryAccess) async throws
    /// Removes the note; returns the change that undoes it.
    func forget(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String?
    /// Replaces the note's text with the person's own, approving it.
    func edit(_ blockID: String, body: String, for access: BrowserMemoryAccess) async throws
    func approve(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws
    func reject(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws
    /// Plans importing the Aside vault at `source`, or the usual one, keeping
    /// the plan for `applyAsideImport`; nil when there is none.
    func previewAsideImport(from source: URL?, for access: BrowserMemoryAccess) async throws
        -> BrowserAsideImportPreview?
    func applyAsideImport(for access: BrowserMemoryAccess) async throws -> BrowserAsideImportSummary
    /// Plans consolidating the vault, keeping the plan for
    /// `applyConsolidation`.
    func previewConsolidation(for access: BrowserMemoryAccess) async throws -> BrowserConsolidationPreview
    func applyConsolidation(for access: BrowserMemoryAccess) async throws -> BrowserConsolidationSummary
    func undo(_ transactionID: String, for access: BrowserMemoryAccess) async throws
    /// Closes the index and drops every cache and kept plan.
    func relieveMemoryPressure() async
}

// MARK: - Store

/// Ohm's memory as Settings › Memory and Ask's Memory Used show it: the
/// vault's notes, the ones waiting for review, and the changes it can undo.
/// The store exists once Ohm's intelligence does, and the vault opens only
/// when the store first asks it something.
@Observable
@MainActor
final class MemorySessionStore {
    // MARK: - Variables

    /// Whose memory the store shows and changes. Changing it drops what the
    /// store showed for the last one and invalidates in-flight results.
    var access = BrowserMemoryAccess.shared {
        didSet {
            guard access != oldValue else { return }
            accessGeneration &+= 1
            summary = nil
            asideImportPreview = nil
            consolidationPreview = nil
            failure = nil
        }
    }

    /// The vault at a glance, once `refresh()` read it.
    private(set) var summary: BrowserMemorySummary?
    private(set) var asideImportPreview: BrowserAsideImportPreview?
    private(set) var consolidationPreview: BrowserConsolidationPreview?
    private(set) var isWorking = false
    /// Why the last action didn't happen, or nil when it did.
    private(set) var failure: String?

    /// Called with a note's block ID once the person forgets it, so turns
    /// that used it hide its text.
    @ObservationIgnored var onForget: (@MainActor (String) -> Void)?

    @ObservationIgnored private let backend: any BrowserMemoryBackend
    @ObservationIgnored private var accessGeneration: UInt64 = 0
    @ObservationIgnored private var activeOperations = 0

    // MARK: - Initializers

    init(backend: any BrowserMemoryBackend) {
        self.backend = backend
    }

    // MARK: - Actions - Reading

    /// Reads the vault's counts, sizes, review queue and undoable changes.
    func refresh() async {
        await perform(refreshing: false) { capturedAccess, generation in
            let loaded = try await backend.summary(for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            summary = loaded
        }
    }

    /// The notes holding words of `query`, best first, or every note when it
    /// is empty, of `scope` alone when given.
    func blocks(matching query: String, scope: BrowserMemoryScope? = nil) async -> [BrowserMemoryBlockRow] {
        var rows: [BrowserMemoryBlockRow] = []
        await perform(refreshing: false) { capturedAccess, generation in
            let loaded = try await backend.blocks(matching: query, scope: scope, for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            rows = loaded
        }
        return rows
    }

    /// Note `blockID`'s whole text, for editing it.
    func noteBody(blockID: String) async -> String? {
        var body: String?
        await perform(refreshing: false) { capturedAccess, generation in
            let loaded = try await backend.noteBody(blockID, for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            body = loaded
        }
        return body
    }

    // MARK: - Actions - Notes

    func pin(blockID: String, pinned: Bool) async {
        await perform { capturedAccess, _ in try await backend.pin(blockID, pinned: pinned, for: capturedAccess) }
    }

    func setMuted(blockID: String, muted: Bool) async {
        await perform { capturedAccess, _ in try await backend.setMuted(blockID, muted: muted, for: capturedAccess) }
    }

    func forget(blockID: String) async {
        await perform { capturedAccess, _ in
            _ = try await backend.forget(blockID, for: capturedAccess)
            onForget?(blockID)
        }
    }

    func edit(blockID: String, body: String) async {
        await perform { capturedAccess, _ in try await backend.edit(blockID, body: body, for: capturedAccess) }
    }

    /// Approves a proposal's exact text, which fails when it changed since
    /// it was shown.
    func approveProposal(blockID: String, expectedDigest: String) async {
        await perform { capturedAccess, _ in
            try await backend.approve(blockID, expectedDigest: expectedDigest, for: capturedAccess)
        }
    }

    func rejectProposal(blockID: String, expectedDigest: String) async {
        await perform { capturedAccess, _ in
            try await backend.reject(blockID, expectedDigest: expectedDigest, for: capturedAccess)
        }
    }

    func undo(transactionID: String) async {
        await perform { capturedAccess, _ in try await backend.undo(transactionID, for: capturedAccess) }
    }

    // MARK: - Actions - Import and Consolidation

    /// Plans importing the Aside vault at `source`, or the usual one.
    func previewAsideImport(from source: URL? = nil) async {
        await perform(refreshing: false) { capturedAccess, generation in
            let preview = try await backend.previewAsideImport(from: source, for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            asideImportPreview = preview
        }
    }

    func applyAsideImport() async {
        await perform { capturedAccess, generation in
            _ = try await backend.applyAsideImport(for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            asideImportPreview = nil
        }
    }

    func previewConsolidation() async {
        await perform(refreshing: false) { capturedAccess, generation in
            let preview = try await backend.previewConsolidation(for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            consolidationPreview = preview
        }
    }

    func applyConsolidation() async {
        await perform { capturedAccess, generation in
            _ = try await backend.applyConsolidation(for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            consolidationPreview = nil
        }
    }

    // MARK: - Actions - Memory

    /// Drops the previews and closes the vault's index, as memory pressure
    /// asks; nothing reopens until the store next asks.
    func relieveMemoryPressure() async {
        asideImportPreview = nil
        consolidationPreview = nil
        await backend.relieveMemoryPressure()
    }

    // MARK: - Mutators

    /// Runs `action`, keeping why it failed, then reads the vault again when
    /// it changed it. Stale completions from an earlier `access` generation
    /// are ignored.
    private func perform(
        refreshing: Bool = true,
        _ action: (BrowserMemoryAccess, UInt64) async throws -> Void
    ) async {
        let capturedAccess = access
        let generation = accessGeneration
        activeOperations += 1
        isWorking = true
        defer {
            activeOperations = max(0, activeOperations - 1)
            isWorking = activeOperations > 0
        }
        do {
            try await action(capturedAccess, generation)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            failure = nil
            if refreshing {
                let updated = try await backend.summary(for: capturedAccess)
                guard !Task.isCancelled, generation == accessGeneration else { return }
                summary = updated
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), generation == accessGeneration else { return }
            failure = error.localizedDescription
        }
    }
}
