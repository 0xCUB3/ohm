import Foundation
import Observation
import OhmDeviceLink
import OhmMemory

// MARK: - Types

/// A listing never sends file paths, conversation identifiers or source quotes to a paired device.
struct ManagedMemoryNote: Codable, Identifiable, Sendable {
    let id: String
    let body: String
    let category: MemoryCategory
    let source: MemorySourceKind
    let updated: Date
    let shared: Bool
    let pinned: Bool
    let locked: Bool
    let muted: Bool
    let replaces: String?
    let superseded: Bool

    init(_ note: MemoryNoteRecord) {
        let metadata = note.metadata
        id = note.id
        body = note.body
        category = metadata.category
        source = metadata.sourceKind
        updated = metadata.updatedAt
        shared = note.owner == .shared
        pinned = metadata.pinned
        locked = metadata.locked
        muted = metadata.muted
        replaces = metadata.replacesID
        superseded = metadata.status == .superseded
    }
}

struct MemoryLearningOptions: Codable, Sendable {
    var chats: Bool
    var activity: Bool
    var separate: Bool
    var categories: Set<MemoryCategory>
    var model: MemoryDistillationModel
    var cadence: MemoryLearningCadence
    let activityEnabled: Bool
}

enum MemoryManagementReply: Codable, Sendable {
    case notes([ManagedMemoryNote], separate: Bool)
    case changes([MemoryChangeEntry])
    case options(MemoryLearningOptions)
    case saved
}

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
    /// Always false, since only vault notes are sent. A paired device with an earlier Ohm can't read a row without it.
    private(set) var isExternal = false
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
    /// Always empty. A paired device with an earlier Ohm can't read a summary without it.
    private(set) var journal: [String] = []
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
    /// The notes in the folders the person added on this device, newest first.
    func folderNotes(for access: BrowserMemoryAccess) async -> [MemoryNoteSummary]
    /// Reads or changes the notes, once `authorize` allows it. A paired Mac's vault is reached over `bridge`.
    func manageMemory(
        _ action: MemoryManagementRequest.Action, for access: BrowserMemoryAccess, over bridge: OhmDeviceLinkBridge?,
        authorize: @MainActor () async throws -> Void
    ) async throws -> MemoryManagementReply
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
    func folderNotes(for _: BrowserMemoryAccess) async -> [MemoryNoteSummary] { [] }

    func manageMemory(
        _: MemoryManagementRequest.Action, for _: BrowserMemoryAccess, over _: OhmDeviceLinkBridge?,
        authorize _: @MainActor () async throws -> Void
    ) async throws -> MemoryManagementReply {
        throw MemoryNoteError.indexUnavailable
    }

    func setProactive(_: Bool, for _: BrowserMemoryAccess) async throws {
        throw BrowserMemoryFailure(errorDescription: String(localized: "Memory isn’t available right now."))
    }

    func remember(_: String, scope _: BrowserMemoryScope, for _: BrowserMemoryAccess) async throws {
        throw BrowserMemoryFailure(errorDescription: String(localized: "Memory isn’t available right now."))
    }
}

// MARK: - Store

/// Ohm's memory as Settings › Memory and Ask's Memory Used show it: the
/// vault's notes and the ones waiting for review.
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
            managedNotes = []
            separateSpace = nil
            failure = nil
        }
    }

    /// Nil until the host has resolved which scopes the current Space may use.
    private(set) var separateSpace: Bool?
    private(set) var managedNotes: [ManagedMemoryNote] = []
    var onLearnPastChats: (@MainActor (BrowserMemoryAccess) async throws -> [PastChatMemoryCandidate])?
    private(set) var summary: BrowserMemorySummary?
    var revision: UInt64 = 0
    /// Why the last action didn't happen, or nil when it did.
    private(set) var failure: String?

    /// Called with a note's block ID once the person forgets it, so turns
    /// that used it hide its text, and once they take that back.
    @ObservationIgnored var onForget: (@MainActor (String) -> Void)?
    @ObservationIgnored var onBringBack: (@MainActor (String) -> Void)?

    @ObservationIgnored private let linkedBridge: OhmDeviceLinkBridge?
    @ObservationIgnored private let backend: any BrowserMemoryBackend
    @ObservationIgnored private var accessGeneration: UInt64 = 0

    // MARK: - Initializers

    init(backend: any BrowserMemoryBackend, linkedBridge: OhmDeviceLinkBridge? = nil) {
        self.linkedBridge = linkedBridge
        self.backend = backend
    }

    // MARK: - Actions - Reading

    /// An event may signal a newly locked Space. Hide cached proposals immediately.
    func invalidateRemoteSummary() {
        guard access.isRemote else { return }
        accessGeneration &+= 1
        summary = nil
        managedNotes = []
        separateSpace = nil
    }

    /// Reads the vault's counts and review queue.
    func refresh() async {
        await perform(refreshing: false) { capturedAccess, generation in
            let loaded = try await backend.summary(for: capturedAccess)
            guard !Task.isCancelled, generation == accessGeneration else { return }
            summary = loaded
        }
    }

    /// The notes in the folders the person added, which Ohm only reads.
    func folderNotes() async -> [MemoryNoteSummary] {
        let generation = accessGeneration
        let notes = await backend.folderNotes(for: access)
        return generation == accessGeneration ? notes : []
    }

    // MARK: - Actions - Management

    private func request(_ action: MemoryManagementRequest.Action, access: BrowserMemoryAccess)
        async throws -> MemoryManagementReply
    {
        guard !access.isPrivate else { throw CancellationError() }
        let generation = accessGeneration
        let result = try await backend.manageMemory(action, for: access, over: linkedBridge) {
            guard generation == self.accessGeneration else { throw CancellationError() }
        }
        // Host change events invalidate reads immediately, including events sent for our own writes.
        guard !Task.isCancelled, self.access == access, generation == accessGeneration || !action.isRead
        else { throw CancellationError() }
        return result
    }

    func loadManagedNotes() async {
        await perform(refreshing: false) { access, _ in
            guard case .notes(let notes, let separate) = try await request(.managedNotes, access: access)
            else { throw MemoryNoteError.indexUnavailable }
            managedNotes = notes
            separateSpace = separate
        }
    }

    func learningOptions() async throws -> MemoryLearningOptions {
        guard case .options(let options) = try await request(.learningOptions, access: access)
        else { throw MemoryNoteError.indexUnavailable }
        return options
    }

    func recentChanges() async throws -> [MemoryChangeEntry] {
        guard case .changes(let changes) = try await request(.recentChanges, access: access)
        else { throw MemoryNoteError.indexUnavailable }
        return changes
    }

    func manage(_ action: MemoryManagementRequest.Action) async throws {
        guard case .saved = try await request(action, access: access) else { throw MemoryNoteError.indexUnavailable }
        revision &+= 1
    }

    func learnPastChats() async throws -> [PastChatMemoryCandidate] {
        guard !access.isPrivate, !access.isRemote, let onLearnPastChats else { throw CancellationError() }
        let generation = accessGeneration
        let candidates = try await onLearnPastChats(access)
        guard generation == accessGeneration, !Task.isCancelled else { throw CancellationError() }
        return candidates.filter { $0.change.sourceKind == .chat }
    }

    func saveReviewed(_ candidates: [PastChatMemoryCandidate]) async throws {
        guard let local = backend as? OhmLocalMemoryBackend, !access.isPrivate, !access.isRemote
        else { throw CancellationError() }
        let generation = accessGeneration
        let eligible = candidates.filter { $0.change.sourceKind == .chat }
        guard generation == accessGeneration, !Task.isCancelled else { throw CancellationError() }
        if let distiller = local.distiller {
            _ = await distiller.approve(eligible)
        } else {
            for candidate in eligible {
                guard generation == accessGeneration, !Task.isCancelled else { throw CancellationError() }
                let report = try await local.vault.applyDistilledChanges(
                    [candidate.change], verifiedAgainstUserText: candidate.change.quote, spaceID: access.spaceID,
                    isPrivateSpace: access.isPrivate, isLockedSpace: false, preferences: .load())
                guard report.rejected == 0 else { throw MemoryNoteError.refusedContent }
            }
        }
        revision &+= 1
    }

    func clearNotes(_ notes: [ManagedMemoryNote]) async throws {
        let expected = access
        defer { revision &+= 1 }
        for note in notes {
            guard !access.isPrivate, access == expected, !Task.isCancelled else {
                throw CancellationError()
            }
            _ = try await backend.forget(note.id, for: access)
            onForget?(note.id)
        }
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
            if capturedAccess.isRemote {
                summary = nil
                managedNotes = []
                separateSpace = nil
            }
            guard !(error is CancellationError) else { return }
            failure = error.localizedDescription
        }
    }
}

// MARK: - Local and paired memory management

extension OhmLinkedMemoryBackend {
    /// The other Mac decides what this device may see and change.
    func manageMemory(
        _ action: MemoryManagementRequest.Action, for access: BrowserMemoryAccess, over bridge: OhmDeviceLinkBridge?,
        authorize _: @MainActor () async throws -> Void
    ) async throws -> MemoryManagementReply {
        guard let bridge, access.isRemote else { throw MemoryNoteError.indexUnavailable }
        let request = MemoryManagementRequest(spaceID: access.spaceID, action: action)
        return try await bridge.call(host, retryOnTransportError: action.isRead) { try await $0.manageMemory(request) }
    }
}

extension OhmLocalMemoryBackend {
    /// Check ownership before calling the vault's ID-only editing methods. Recheck the session after
    /// suspending for disk access, before making an edit or returning any data to a device.
    func manageMemory(
        _ action: MemoryManagementRequest.Action, for access: BrowserMemoryAccess, over _: OhmDeviceLinkBridge? = nil,
        authorize: @MainActor () async throws -> Void
    ) async throws -> MemoryManagementReply {
        guard !access.isPrivate else { throw CancellationError() }
        let context = MemoryAccessContext(spaceID: access.spaceID?.uuidString, isPrivateSpace: false)
        let owners = context.visibleOwners
        func authorizeNote(_ id: String) async throws {
            guard let note = try await vault.readNote(blockID: id, context: context),
                owners.contains(note.owner), note.isApproved, note.metadata.status == .current
            else { throw CancellationError() }
            try await authorize()
        }
        switch action {
        case .managedNotes:
            let notes = try await vault.listManagedNotes(spaceID: access.spaceID, includeSuperseded: true)
            return .notes(
                notes.filter {
                    $0.isApproved && ($0.metadata.status == .current || $0.metadata.status == .superseded)
                }.map(ManagedMemoryNote.init), separate: !owners.contains(.shared))
        case .edit(let id, let text, let rawCategory):
            guard let category = MemoryCategory(rawValue: rawCategory) else { throw MemoryNoteError.refusedContent }
            try await authorizeNote(id)
            try await vault.editNote(id: id, newText: text, category: category)
        case .pin(let id, let enabled):
            try await authorizeNote(id)
            try await vault.setPinned(enabled, id: id)
        case .lock(let id, let enabled):
            try await authorizeNote(id)
            try await vault.setLocked(enabled, id: id)
        case .mute(let id, let enabled):
            try await authorizeNote(id)
            try await vault.setMuted(enabled, id: id)
        case .setScope(let id, let shared):
            guard let space = access.spaceID else { throw CancellationError() }
            let target = shared ? MemoryOwner.shared : .space(space)
            guard owners.contains(target) else { throw CancellationError() }
            try await authorizeNote(id)
            try await vault.setScope(target, id: id)
        case .recentChanges:
            let changes = try await vault.recentChanges(limit: 256)
            return .changes(changes.filter { owners.contains($0.owner) })
        case .undoChange(let id):
            guard let entry = try await vault.recentChanges(limit: 256).first(where: { $0.id == id }),
                owners.contains(entry.owner)
            else { throw CancellationError() }
            try await authorize()
            try await vault.undoChange(id: id)
            if entry.kind != .confirm { ask?.concealMemory(entry.noteID) }
            if let restored = entry.replacedID { ask?.revealMemory(restored) }
        case .learningOptions:
            let prefs = MemoryLearningPreferences.load()
            let summary = try await summary(for: access)
            return .options(
                MemoryLearningOptions(
                    chats: prefs.learnFromChats && summary.proactiveEnabled, activity: prefs.learnFromActivity,
                    separate: access.spaceID.map { prefs.separateMemorySpaceIDs.contains($0) } ?? false,
                    categories: prefs.enabledCategories, model: prefs.distillationModel, cadence: prefs.cadence,
                    activityEnabled: ActivityWatcherPreferences.load().isEnabled))
        case .configure(let data):
            let options = try DeviceLinkCodec.decode(MemoryLearningOptions.self, from: data)
            let summary = try await summary(for: access)
            try await authorize()
            var prefs = MemoryLearningPreferences.load()
            guard !options.activity || prefs.learnFromActivity || ActivityWatcherPreferences.load().isEnabled
            else { throw MemoryNoteError.refusedContent }
            if summary.proactiveEnabled != options.chats {
                try await setProactive(options.chats, for: access)
            }
            prefs.learnFromChats = options.chats
            prefs.learnFromActivity = options.activity
            prefs.enabledCategories = options.categories
            prefs.distillationModel = options.model
            prefs.cadence = options.cadence
            if let space = access.spaceID {
                if options.separate {
                    prefs.separateMemorySpaceIDs.insert(space)
                } else {
                    prefs.separateMemorySpaceIDs.remove(space)
                }
            }
            prefs.save()
            onChange?()
        }
        return .saved
    }
}
