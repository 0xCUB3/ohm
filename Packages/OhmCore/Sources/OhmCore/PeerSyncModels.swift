import Foundation

// MARK: - What linked devices send each other to sync

/// Compact record metadata exchanged during manifest negotiation so peers only
/// transfer missing or newer records instead of resending the entire journal.
public struct PeerSyncManifestEntry: Codable, Sendable, Equatable, Hashable {
    public let kind: String
    public let id: UUID
    public let spaceID: UUID
    public let clock: UInt64
    public let deviceID: UUID
    public let isTombstone: Bool

    public init(kind: String, id: UUID, spaceID: UUID, clock: UInt64, deviceID: UUID, isTombstone: Bool) {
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

/// Asks for a page of what a device holds. `known` names the manifest the
/// asking device was told last, so only what changed since need travel, and
/// `takes` the kinds of record it takes. An earlier Ohm names none; see
/// `PeerSyncManifest.kindsOfAnEarlierOhm`.
public struct PeerSyncManifestRequest: Codable, Sendable, Equatable {
    public let cursor: Int
    public let limit: Int
    public let known: UUID?
    public let takes: Set<String>?

    public init(cursor: Int = 0, limit: Int = 2_000, known: UUID? = nil, takes: Set<String>? = nil) {
        self.cursor = max(0, cursor)
        self.limit = max(1, min(limit, 5_000))
        self.known = known
        self.takes = takes
    }
}

/// Every record a device offers, and the kinds it takes. One is never sent a
/// kind it doesn't take, whether it is too old to know it or its owner keeps
/// that part of sync off it.
public struct PeerSyncManifest: Sendable, Equatable {
    /// What an Ohm that names no kinds takes, which is all there were.
    public static let kindsOfAnEarlierOhm: Set<String> = ["space", "folder", "tab", "archive", "history"]

    public let entries: [PeerSyncManifestEntry]
    public let takes: Set<String>

    public init(entries: [PeerSyncManifestEntry], takes: Set<String> = kindsOfAnEarlierOhm) {
        self.entries = entries
        self.takes = takes
    }
}

/// A page of what a device holds, all of it or, with `since`, what changed
/// since the manifest `since` names. `mark` names this one, and `takes` the
/// kinds of record the device takes. An earlier Ohm names neither and always
/// tells all.
public struct PeerSyncManifestResponse: Codable, Sendable, Equatable {
    public let entries: [PeerSyncManifestEntry]
    public let nextCursor: Int?
    public let mark: UUID?
    public let since: UUID?
    public let takes: Set<String>?

    public init(
        entries: [PeerSyncManifestEntry], nextCursor: Int? = nil, mark: UUID? = nil, since: UUID? = nil,
        takes: Set<String>? = nil
    ) {
        self.takes = takes
        self.entries = entries
        self.nextCursor = nextCursor
        self.mark = mark
        self.since = since
    }
}

public struct PeerSyncPullRequest: Codable, Sendable, Equatable {
    public let keys: [PeerSyncRecordKey]

    public init(keys: [PeerSyncRecordKey]) {
        self.keys = keys
    }
}

/// `skippedLockedCount` is always zero; an earlier Ohm expects it.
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

/// How many of the records it could read. The counts an earlier Ohm expects
/// are always zero.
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
