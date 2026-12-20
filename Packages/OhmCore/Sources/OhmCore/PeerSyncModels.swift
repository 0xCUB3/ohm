import Foundation

// MARK: - Peer Browser-State Sync Wire Models (Tailscale & LAN)

/// Compact record metadata exchanged during manifest negotiation so peers only
/// transfer missing or newer records instead of resending the entire journal.
public struct PeerSyncManifestEntry: Codable, Sendable, Equatable, Hashable {
    public let kind: String
    public let id: UUID
    public let spaceID: UUID
    public let clock: UInt64
    public let deviceID: UUID
    public let isTombstone: Bool

    public init(
        kind: String,
        id: UUID,
        spaceID: UUID,
        clock: UInt64,
        deviceID: UUID,
        isTombstone: Bool
    ) {
        self.kind = kind
        self.id = id
        self.spaceID = spaceID
        self.clock = clock
        self.deviceID = deviceID
        self.isTombstone = isTombstone
    }

    public var recordKey: PeerSyncRecordKey {
        PeerSyncRecordKey(kind: kind, id: id)
    }

    /// Deterministic LWW ordering matching `OhmKernel`'s `SyncVersion` comparison
    /// (higher logical clock wins; higher device UUID string breaks ties).
    public func isNewerThan(_ other: PeerSyncManifestEntry) -> Bool {
        if clock != other.clock { return clock > other.clock }
        return deviceID.uuidString.uppercased() > other.deviceID.uuidString.uppercased()
    }
}

public struct PeerSyncRecordKey: Codable, Sendable, Equatable, Hashable {
    public let kind: String
    public let id: UUID

    public init(kind: String, id: UUID) {
        self.kind = kind
        self.id = id
    }
}

/// Wire representation of one `OhmKernel.SyncRecord` carried over Noise-encrypted Device Link.
public struct PeerSyncRecord: Codable, Sendable, Equatable, Hashable {
    public let kind: String
    public let id: UUID
    public let spaceID: UUID
    public let clock: UInt64
    public let deviceID: UUID
    public let schema: Int
    public let body: Data
    public let isTombstone: Bool

    public init(
        kind: String,
        id: UUID,
        spaceID: UUID,
        clock: UInt64,
        deviceID: UUID,
        schema: Int,
        body: Data,
        isTombstone: Bool
    ) {
        self.kind = kind
        self.id = id
        self.spaceID = spaceID
        self.clock = clock
        self.deviceID = deviceID
        self.schema = schema
        self.body = body
        self.isTombstone = isTombstone
    }

    public var key: PeerSyncRecordKey {
        PeerSyncRecordKey(kind: kind, id: id)
    }

    public var manifestEntry: PeerSyncManifestEntry {
        PeerSyncManifestEntry(
            kind: kind,
            id: id,
            spaceID: spaceID,
            clock: clock,
            deviceID: deviceID,
            isTombstone: isTombstone
        )
    }
}

public struct PeerSyncManifestRequest: Codable, Sendable, Equatable {
    public let cursor: Int
    public let limit: Int

    public init(cursor: Int = 0, limit: Int = 2_000) {
        self.cursor = max(0, cursor)
        self.limit = max(1, min(limit, 5_000))
    }
}

public struct PeerSyncManifestResponse: Codable, Sendable, Equatable {
    public let entries: [PeerSyncManifestEntry]
    public let skippedLockedCount: Int
    public let nextCursor: Int?

    public init(entries: [PeerSyncManifestEntry], skippedLockedCount: Int = 0, nextCursor: Int? = nil) {
        self.entries = entries
        self.skippedLockedCount = skippedLockedCount
        self.nextCursor = nextCursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decode([PeerSyncManifestEntry].self, forKey: .entries)
        skippedLockedCount = try c.decodeIfPresent(Int.self, forKey: .skippedLockedCount) ?? 0
        nextCursor = try c.decodeIfPresent(Int.self, forKey: .nextCursor)
    }
}

public struct PeerSyncPullRequest: Codable, Sendable, Equatable {
    public let keys: [PeerSyncRecordKey]

    public init(keys: [PeerSyncRecordKey]) {
        self.keys = keys
    }
}

public struct PeerSyncPullResponse: Codable, Sendable, Equatable {
    public let records: [PeerSyncRecord]
    public let skippedLockedCount: Int

    public init(records: [PeerSyncRecord], skippedLockedCount: Int = 0) {
        self.records = records
        self.skippedLockedCount = skippedLockedCount
    }
}

public struct PeerSyncPushRequest: Codable, Sendable, Equatable {
    public let records: [PeerSyncRecord]

    public init(records: [PeerSyncRecord]) {
        self.records = records
    }
}

public struct PeerSyncPushResponse: Codable, Sendable, Equatable {
    public let applied: Int
    public let skippedLockedCount: Int
    public let skippedUnreadableCount: Int

    public init(applied: Int, skippedLockedCount: Int = 0, skippedUnreadableCount: Int = 0) {
        self.applied = applied
        self.skippedLockedCount = skippedLockedCount
        self.skippedUnreadableCount = skippedUnreadableCount
    }
}

/// Summary of one peer sync run (also serialized directly for `ohm sync now --json`).
public struct PeerSyncRunSummary: Codable, Sendable, Equatable {
    public let peerID: UUID
    public let peerName: String
    public let routeKind: String?
    public let pulled: Int
    public let pushed: Int
    public let skippedLocked: Int
    public let syncedAt: Date

    public init(
        peerID: UUID,
        peerName: String,
        routeKind: String? = nil,
        pulled: Int,
        pushed: Int,
        skippedLocked: Int = 0,
        syncedAt: Date = Date()
    ) {
        self.peerID = peerID
        self.peerName = peerName
        self.routeKind = routeKind
        self.pulled = pulled
        self.pushed = pushed
        self.skippedLocked = skippedLocked
        self.syncedAt = syncedAt
    }
}
