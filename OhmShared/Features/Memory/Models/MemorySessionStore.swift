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
    /// Other unlocked Spaces whose waiting notes are reviewed here too, so none waits unseen.
    var reviewedSpaceIDs: Set<UUID> = []
    var isRemote = false
}

/// Which notes a listing holds: the shared ones, or the Space's own.
enum BrowserMemoryScope: Hashable, Sendable {
    case shared
    case space
}

/// One note in the vault, as a listing shows it.
struct BrowserMemoryBlockRow: Codable, Identifiable, Hashable, Sendable {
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
    /// Whether the note lies in a folder the person added, which Ohm only reads.
    var isExternal = false
}

/// A note waiting for the person's review: one an agent proposed, an
/// imported rule, or a note edited outside Ohm.
struct BrowserMemoryProposal: Codable, Identifiable, Hashable, Sendable {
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
    /// Why to read it twice before approving it, in one line, or nil for nothing.
    let warning: String?
    /// The Space the note belongs to, or nil for a shared one.
    var spaceID: UUID?
}

/// One change the vault can still undo.
struct BrowserMemoryJournalEntry: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let createdAt: Date
    let fileCount: Int
}

/// The vault at a glance, as Settings › Memory shows it.
struct BrowserMemorySummary: Codable, Hashable, Sendable {
    static let empty = BrowserMemorySummary()

    var proactiveEnabled = false
    var enabled = false
    var spaces: [UUID: String] = [:]
    var vaultURL: URL?
    var sharedNotes = 0
    var spaceNotes = 0
    var proposals: [BrowserMemoryProposal] = []
    /// Undoable changes, newest first.
    var journal: [BrowserMemoryJournalEntry] = []
}

/// A note the person forgot, and the change that brings it back.
struct ForgottenMemory: Hashable, Sendable {
    let blockID: String
    let change: String
}

/// Why a memory action didn't happen, ready to show.
struct BrowserMemoryFailure: LocalizedError, Hashable, Sendable {
    let errorDescription: String?
}

/// Ohm's memory vault on this device, as the store reaches it. Every call
/// takes the access it acts for, and a private one reads and writes nothing.
@MainActor
protocol BrowserMemoryBackend: AnyObject {
    func setProactive(_ enabled: Bool, for access: BrowserMemoryAccess) async throws
    func summary(for access: BrowserMemoryAccess) async throws -> BrowserMemorySummary
    func blocks(matching query: String, scope: BrowserMemoryScope?, for access: BrowserMemoryAccess) async throws
        -> [BrowserMemoryBlockRow]
    /// Keeps the person's own words, for every Space or for the access's own.
    func remember(_ text: String, scope: BrowserMemoryScope, for access: BrowserMemoryAccess) async throws
    /// Removes the note; returns the change that undoes it.
    func forget(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String?
    func approve(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws
    func reject(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws
    func undo(_ transactionID: String, for access: BrowserMemoryAccess) async throws
    /// Closes the index and drops every cache.
    func relieveMemoryPressure() async
}

extension BrowserMemoryBackend {
    func setProactive(_: Bool, for _: BrowserMemoryAccess) async throws {
        throw BrowserMemoryFailure(errorDescription: String(localized: "Memory isn’t available right now."))
    }

    func remember(_: String, scope _: BrowserMemoryScope, for _: BrowserMemoryAccess) async throws {
        throw BrowserMemoryFailure(errorDescription: String(localized: "Memory isn’t available right now."))
    }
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
            failure = nil
        }
    }

    /// The vault at a glance, once `refresh()` read it.
    private(set) var summary: BrowserMemorySummary?
    var revision: UInt64 = 0
    /// Why the last action didn't happen, or nil when it did.
    private(set) var failure: String?

    /// Called with a note's block ID once the person forgets it, so turns
    /// that used it hide its text, and once they take that back.
    @ObservationIgnored var onForget: (@MainActor (String) -> Void)?
    @ObservationIgnored var onBringBack: (@MainActor (String) -> Void)?

    @ObservationIgnored private let backend: any BrowserMemoryBackend
    @ObservationIgnored private var accessGeneration: UInt64 = 0

    // MARK: - Initializers

    init(backend: any BrowserMemoryBackend) {
        self.backend = backend
    }

    // MARK: - Actions - Reading

    /// An event may signal a newly locked Space. Hide cached proposals immediately.
    func invalidateRemoteSummary() {
        guard access.isRemote else { return }
        accessGeneration &+= 1
        summary = nil
    }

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

    // MARK: - Actions - Notes

    func setProactive(_ enabled: Bool) async {
        await perform { access, _ in try await backend.setProactive(enabled, for: access) }
    }

    /// Keeps what the person wrote, which needs no review. Answers whether it was kept.
    func remember(_ text: String, scope: BrowserMemoryScope) async -> Bool {
        var isKept = false
        await perform { capturedAccess, _ in
            try await backend.remember(text, scope: scope, for: capturedAccess)
            isKept = true
        }
        return isKept
    }

    /// Forgets a note, and answers the way back.
    @discardableResult
    func forget(blockID: String) async -> ForgottenMemory? {
        var forgotten: ForgottenMemory?
        await perform { capturedAccess, _ in
            let change = try await backend.forget(blockID, for: capturedAccess)
            forgotten = change.map { ForgottenMemory(blockID: blockID, change: $0) }
            onForget?(blockID)
        }
        return forgotten
    }

    func bringBack(_ note: ForgottenMemory) async {
        await perform { capturedAccess, _ in
            try await backend.undo(note.change, for: capturedAccess)
            onBringBack?(note.blockID)
        }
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

    // MARK: - Actions - Memory

    /// Closes the vault's index, as memory pressure asks; nothing reopens until the store next asks.
    func relieveMemoryPressure() async {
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
            guard !Task.isCancelled, generation == accessGeneration else { return }
            if capturedAccess.isRemote { summary = nil }
            guard !(error is CancellationError) else { return }
            failure = error.localizedDescription
        }
    }
}
