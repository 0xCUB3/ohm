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
    /// Every record that may leave this device, by version, and the kinds it takes.
    let manifest: @Sendable () async throws -> PeerSyncManifest
    /// The records `keys` names, in that order, without any that may not leave.
    let records: @Sendable (_ keys: [PeerSyncRecordKey]) async throws -> [PeerSyncRecord]
    /// Merges what another device sent and answers how many it could read.
    let merge: @Sendable ([PeerSyncRecord]) async throws -> Int
    /// Whether this device syncs with the linked device `id` right now.
    let allows: @Sendable (_ id: UUID) async -> Bool
    /// Hears whether the linked device `id`, which asks this one, has sync on.
    let hears: @Sendable (_ id: UUID, _ isOn: Bool) async -> Void

    public init(
        manifest: @escaping @Sendable () async throws -> PeerSyncManifest,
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

    /// What one side last told the other it holds, the kinds the other takes,
    /// and the name of that telling.
    private struct Told {
        let mark: UUID
        let entries: [PeerSyncRecordKey: PeerSyncManifestEntry]
        let takes: Set<String>
    }

    // MARK: - Static Variables

    /// The most records one message carries.
    public static let maxBatchRecords = 200
    /// The most those records hold together, within the four megabytes a
    /// message takes once it is encoded and sealed.
    static let maxBatchBytes = 1024 * 1024
    /// The most one merge takes, within the 64 megabytes a message to the core
    /// may hold.
    static let maxMergeBytes = 32 * 1024 * 1024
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
        var taken: Set<String>?
        if request.cursor == 0 {
            let takes = request.takes ?? PeerSyncManifest.kindsOfAnEarlierOhm
            let held = try await journal.manifest()
            taken = held.takes
            let entries = Self.byKey(held.entries.filter { takes.contains($0.kind) })
            let last = told[peer.peerID]
            if let last, last.mark == request.known, last.takes == takes,
                last.entries.keys.allSatisfy({ entries[$0] != nil })
            {
                known = last.mark
                pages[peer.peerID] = entries.values.filter { last.entries[$0.recordKey] != $0 }
            } else {
                pages[peer.peerID] = Array(entries.values)
            }
            told[peer.peerID] = Told(mark: UUID(), entries: entries, takes: takes)
        }
        let listed = pages[peer.peerID] ?? []
        let start = min(request.cursor, listed.count)
        let end = min(start + request.limit, listed.count)
        if end == listed.count { pages[peer.peerID] = nil }
        return PeerSyncManifestResponse(
            entries: Array(listed[start..<end]), nextCursor: end < listed.count ? end : nil,
            mark: told[peer.peerID]?.mark, since: known, takes: taken)
    }

    public func servePull(_ request: PeerSyncPullRequest, for peer: PeerContext) async throws -> PeerSyncPullResponse {
        try await authorize(peer)
        let records = try await journal.records(Array(request.keys.prefix(Self.maxBatchRecords)))
        try await authorize(peer)
        // The device asks again for what this leaves out.
        return PeerSyncPullResponse(records: Self.messages(records).first ?? [])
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
        let held = try await journal.manifest()
        let theirs = try await manifest(of: peerID, from: client, taking: held.takes)
        let mine = Self.byKey(held.entries)

        let wanted = theirs.entries.values.filter { entry in
            held.takes.contains(entry.kind) && mine[entry.recordKey].map(entry.isNewerThan) ?? true
        }
        var pending: [PeerSyncRecord] = []
        var pendingBytes = 0
        for keys in Self.batches(wanted) {
            var left = keys[...]
            while !left.isEmpty {
                try await authorize(peerID)
                let records = try await client.pullSyncRecords(keys: Array(left)).records
                // They come in the order asked for, as many as a message takes.
                guard let last = records.last.flatMap({ left.lastIndex(of: $0.key) }) else { break }
                for record in records {
                    if !pending.isEmpty && pendingBytes + record.body.count > Self.maxMergeBytes {
                        try await authorize(peerID)
                        _ = try await journal.merge(pending)
                        pending.removeAll(keepingCapacity: true)
                        pendingBytes = 0
                    }
                    pending.append(record)
                    pendingBytes += record.body.count
                }
                left = left[(last + 1)...]
            }
        }
        if !pending.isEmpty {
            try await authorize(peerID)
            _ = try await journal.merge(pending)
        }

        let given = mine.values.filter { entry in
            theirs.takes.contains(entry.kind) && theirs.entries[entry.recordKey].map(entry.isNewerThan) ?? true
        }
        for keys in Self.batches(given) {
            for records in Self.messages(try await journal.records(keys)) {
                try await authorize(peerID)
                _ = try await client.pushSyncRecords(records)
            }
        }
    }

    /// Everything the linked device holds: what it told last, with what
    /// changed since, or all of it again from one that doesn't remember.
    private func manifest(of peerID: UUID, from client: DeviceLinkClient, taking takes: Set<String>) async throws
        -> (entries: [PeerSyncRecordKey: PeerSyncManifestEntry], takes: Set<String>)
    {
        let last = heard[peerID]
        let first = try await client.fetchSyncManifest(known: last?.mark, takes: takes)
        var entries = last.flatMap { first.since == $0.mark ? $0.entries : nil } ?? [:]
        entries.merge(Self.byKey(first.entries)) { _, told in told }
        var next = first.nextCursor
        while let cursor = next {
            let page = try await client.fetchSyncManifest(cursor: cursor, takes: takes)
            entries.merge(Self.byKey(page.entries)) { _, told in told }
            next = page.nextCursor.flatMap { $0 > cursor ? $0 : nil }
        }
        heard[peerID] = first.mark.map { Told(mark: $0, entries: entries, takes: takes) }
        return (entries, first.takes ?? PeerSyncManifest.kindsOfAnEarlierOhm)
    }

    private func authorize(_ peerID: UUID) async throws {
        guard await journal.allows(peerID) else { throw PeerSyncError.syncOff }
    }

    // MARK: - Actions - Ordering

    private static func byKey(_ entries: [PeerSyncManifestEntry]) -> [PeerSyncRecordKey: PeerSyncManifestEntry] {
        Dictionary(entries.map { ($0.recordKey, $0) }) { first, second in second.isNewerThan(first) ? second : first }
    }

    /// `records` in as many messages as they take, each at least one long.
    private static func messages(_ records: [PeerSyncRecord], upTo most: Int = maxBatchBytes) -> [[PeerSyncRecord]] {
        var messages: [[PeerSyncRecord]] = []
        var bytes = 0
        for record in records {
            if messages.isEmpty || bytes + record.body.count > most {
                messages.append([])
                bytes = 0
            }
            messages[messages.count - 1].append(record)
            bytes += record.body.count
        }
        return messages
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
