import Foundation
import OhmCore

/// Why a linked device takes or gives no records.
public enum PeerSyncError: Error, Sendable, Equatable, LocalizedError {
    /// Sync is off here, or doesn't include the device that asked.
    case syncOff
    /// The other device answered that sync is off there.
    case refused

    public var errorDescription: String? {
        switch self {
        case .syncOff: "Sync is off on this device."
        case .refused: "Sync is off on the other device."
        }
    }
}

/// What the app answers for its own records, asked anew at every step.
public struct PeerSyncJournal: Sendable {
    /// Every record that may leave this device, by version.
    let manifest: @Sendable () async throws -> [PeerSyncManifestEntry]
    /// The records `keys` names, in that order, without any that may not leave.
    let records: @Sendable (_ keys: [PeerSyncRecordKey]) async throws -> [PeerSyncRecord]
    /// Merges what another device sent and answers how many it could read.
    let merge: @Sendable ([PeerSyncRecord]) async throws -> Int
    /// Whether this device syncs with the linked device `id` right now.
    let allows: @Sendable (_ id: UUID) async -> Bool
    /// Hears whether the linked device `id`, which asks this one, has sync on.
    let hears: @Sendable (_ id: UUID, _ isOn: Bool) async -> Void

    public init(
        manifest: @escaping @Sendable () async throws -> [PeerSyncManifestEntry],
        records: @escaping @Sendable (_ keys: [PeerSyncRecordKey]) async throws -> [PeerSyncRecord],
        merge: @escaping @Sendable ([PeerSyncRecord]) async throws -> Int,
        allows: @escaping @Sendable (_ id: UUID) async -> Bool,
        hears: @escaping @Sendable (_ id: UUID, _ isOn: Bool) async -> Void = { _, _ in }
    ) {
        self.manifest = manifest
        self.records = records
        self.merge = merge
        self.allows = allows
        self.hears = hears
    }
}

/// Exchanges records with linked devices over their encrypted links: each side
/// takes what the other holds newer. The core decides what may leave and how
/// two copies merge. An exchange that finds nothing newer changes nothing, so
/// one device's change never bounces between two.
///
/// Every step that gives or takes records asks whether sync still includes the
/// device, so turning sync off or removing a device stops an exchange midway.
public actor PeerSyncEngine {
    // MARK: - Types

    /// What one side last told the other it holds, and the name of that telling.
    private struct Told {
        let mark: UUID
        let entries: [PeerSyncRecordKey: PeerSyncManifestEntry]
    }

    // MARK: - Static Variables

    /// The most records one message carries.
    public static let maxBatchRecords = 200
    public static let defaultManifestPageSize = 2_000
    /// Spaces travel before what they hold, so a Space never shows up late.
    private static let kindOrder = ["space", "folder", "tab", "archive", "history"]

    // MARK: - Variables

    private let journal: PeerSyncJournal
    private var told: [UUID: Told] = [:]
    private var heard: [UUID: Told] = [:]
    /// The manifest each device is reading page by page.
    private var pages: [UUID: [PeerSyncManifestEntry]] = [:]

    // MARK: - Initializers

    public init(journal: PeerSyncJournal) {
        self.journal = journal
    }

    // MARK: - Actions - Serving

    /// What this device holds, or only what changed since the manifest the
    /// device names, when it is the last one it was told.
    public func serveManifest(
        _ request: PeerSyncManifestRequest = PeerSyncManifestRequest(), for peer: PeerContext
    ) async throws -> PeerSyncManifestResponse {
        try await authorize(peer)
        await journal.hears(peer.peerID, true)
        var known: UUID?
        if request.cursor == 0 {
            let entries = Self.byKey(try await journal.manifest())
            let last = told[peer.peerID]
            if let last, last.mark == request.known, last.entries.keys.allSatisfy({ entries[$0] != nil }) {
                known = last.mark
                pages[peer.peerID] = entries.values.filter { last.entries[$0.recordKey] != $0 }
            } else {
                pages[peer.peerID] = Array(entries.values)
            }
            told[peer.peerID] = Told(mark: UUID(), entries: entries)
        }
        let listed = pages[peer.peerID] ?? []
        let start = min(request.cursor, listed.count)
        let end = min(start + request.limit, listed.count)
        if end == listed.count { pages[peer.peerID] = nil }
        return PeerSyncManifestResponse(
            entries: Array(listed[start..<end]), nextCursor: end < listed.count ? end : nil,
            mark: told[peer.peerID]?.mark, since: known)
    }

    public func servePull(_ request: PeerSyncPullRequest, for peer: PeerContext) async throws -> PeerSyncPullResponse {
        try await authorize(peer)
        let records = try await journal.records(Array(request.keys.prefix(Self.maxBatchRecords)))
        try await authorize(peer)
        return PeerSyncPullResponse(records: records)
    }

    public func servePush(_ request: PeerSyncPushRequest, for peer: PeerContext) async throws -> PeerSyncPushResponse {
        try await authorize(peer)
        guard !request.records.isEmpty else { return PeerSyncPushResponse(applied: 0) }
        return PeerSyncPushResponse(applied: try await journal.merge(request.records))
    }

    /// The device turned its sync off.
    public func serveStop(for peer: PeerContext) async {
        await journal.hears(peer.peerID, false)
    }

    private func authorize(_ peer: PeerContext) async throws {
        guard !peer.publicKeyFingerprint.isEmpty, await journal.allows(peer.peerID) else { throw PeerSyncError.syncOff }
    }

    // MARK: - Actions - Exchanging

    /// Takes what the linked device `peerID` holds newer, then gives it what
    /// this one does.
    public func exchange(with peerID: UUID, over client: DeviceLinkClient) async throws {
        try await authorize(peerID)
        let channel = await client.channelAuthState()
        guard channel.authenticated && channel.pinned else {
            throw await client.isPeerRevoked ? DeviceLinkError.peerRevoked : DeviceLinkError.transportClosed
        }
        let theirs = try await manifest(of: peerID, from: client)
        let mine = Self.byKey(try await journal.manifest())

        let wanted = theirs.values.filter { entry in mine[entry.recordKey].map(entry.isNewerThan) ?? true }
        var arrived: [PeerSyncRecord] = []
        for keys in Self.batches(wanted) { arrived += try await client.pullSyncRecords(keys: keys).records }
        try await authorize(peerID)
        // One merge, so nobody watches a Space fill in batch by batch.
        if !arrived.isEmpty { _ = try await journal.merge(arrived) }

        let given = mine.values.filter { entry in theirs[entry.recordKey].map(entry.isNewerThan) ?? true }
        for keys in Self.batches(given) {
            let records = try await journal.records(keys)
            try await authorize(peerID)
            if !records.isEmpty { _ = try await client.pushSyncRecords(records) }
        }
    }

    /// Everything the linked device holds: what it told last, with what
    /// changed since, or all of it again from one that doesn't remember.
    private func manifest(of peerID: UUID, from client: DeviceLinkClient) async throws
        -> [PeerSyncRecordKey: PeerSyncManifestEntry]
    {
        let last = heard[peerID]
        let first = try await client.fetchSyncManifest(known: last?.mark)
        var entries = last.flatMap { first.since == $0.mark ? $0.entries : nil } ?? [:]
        entries.merge(Self.byKey(first.entries)) { _, told in told }
        var next = first.nextCursor
        while let cursor = next {
            let page = try await client.fetchSyncManifest(cursor: cursor)
            entries.merge(Self.byKey(page.entries)) { _, told in told }
            next = page.nextCursor.flatMap { $0 > cursor ? $0 : nil }
        }
        heard[peerID] = first.mark.map { Told(mark: $0, entries: entries) }
        return entries
    }

    private func authorize(_ peerID: UUID) async throws {
        guard await journal.allows(peerID) else { throw PeerSyncError.syncOff }
    }

    // MARK: - Actions - Ordering

    private static func byKey(_ entries: [PeerSyncManifestEntry]) -> [PeerSyncRecordKey: PeerSyncManifestEntry] {
        Dictionary(entries.map { ($0.recordKey, $0) }) { first, second in second.isNewerThan(first) ? second : first }
    }

    private static func batches(_ entries: [PeerSyncManifestEntry]) -> [[PeerSyncRecordKey]] {
        let order = Dictionary(uniqueKeysWithValues: kindOrder.enumerated().map { ($1, $0) })
        let keys = entries.map(\.recordKey).sorted {
            order[$0.kind, default: kindOrder.count] < order[$1.kind, default: kindOrder.count]
        }
        return stride(from: 0, to: keys.count, by: maxBatchRecords).map {
            Array(keys[$0..<min($0 + maxBatchRecords, keys.count)])
        }
    }
}
