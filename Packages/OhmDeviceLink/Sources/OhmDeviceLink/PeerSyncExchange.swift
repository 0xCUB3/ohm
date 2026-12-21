import Foundation
import OhmCore

// MARK: - Peer Browser-State Sync Engine (Governed by Formally Verified PeerSyncGate)

public enum PeerSyncError: Error, Sendable, Equatable, LocalizedError {
    case syncDisabled
    case peerNotAuthorizedForSync
    case staleEpoch

    public var errorDescription: String? {
        switch self {
        case .syncDisabled:
            return "Peer sync is turned off. Turn on Direct Sync in Ohm Settings → Devices."
        case .peerNotAuthorizedForSync:
            return "Peer sync is not enabled for this linked device."
        case .staleEpoch:
            return "Peer sync session was superseded after revocation or a settings change."
        }
    }
}

/// Snapshot of Space privacy/protection sets captured once per sync RPC or pass.
public struct PeerSyncSpaceIsolation: Sendable, Equatable {
    public let privateSpaceIDs: Set<UUID>
    public let protectedSpaceIDs: Set<UUID>

    public init(privateSpaceIDs: Set<UUID> = [], protectedSpaceIDs: Set<UUID> = []) {
        self.privateSpaceIDs = privateSpaceIDs
        self.protectedSpaceIDs = protectedSpaceIDs
    }

    public func isPrivate(_ spaceID: UUID) -> Bool {
        privateSpaceIDs.contains(spaceID)
    }

    public func isProtected(_ spaceID: UUID) -> Bool {
        protectedSpaceIDs.contains(spaceID)
    }
}

/// Coordinates bidirectional browser-state sync (Spaces, Folders, Tabs, Archived Tabs, History)
/// over authenticated Device Link sessions (Bonjour LAN and Tailscale TCP/HTTPS).
///
/// Every export, apply, per-device grant, revocation, and echo-suppression decision flows
/// through `PeerSyncGate`, whose 9 invariants are formally proven and kernel-checked with `gdp-wired`.
public actor PeerSyncEngine {
    public static let maxBatchRecords = 200
    public static let defaultManifestPageSize = 2_000

    private var syncEnabled: Bool
    private var gatesByPeer: [UUID: PeerSyncGate] = [:]
    private var activeRemoteApplies = 0
    private let fetchLocalRecords: @Sendable () async throws -> [PeerSyncRecord]
    private let applyRemoteRecords: @Sendable ([PeerSyncRecord]) async throws -> Int
    private let fetchSpaceIsolation: @Sendable () async -> PeerSyncSpaceIsolation
    private let isPeerSyncGranted: @Sendable (UUID) async -> Bool
    private let onRemoteRecordsApplied: (@Sendable () async -> Void)?

    public init(
        syncEnabled: Bool = false,
        fetchLocalRecords: @escaping @Sendable () async throws -> [PeerSyncRecord],
        applyRemoteRecords: @escaping @Sendable ([PeerSyncRecord]) async throws -> Int,
        fetchSpaceIsolation: @escaping @Sendable () async -> PeerSyncSpaceIsolation,
        isPeerSyncGranted: @escaping @Sendable (UUID) async -> Bool = { _ in true },
        onRemoteRecordsApplied: (@Sendable () async -> Void)? = nil
    ) {
        self.syncEnabled = syncEnabled
        self.fetchLocalRecords = fetchLocalRecords
        self.applyRemoteRecords = applyRemoteRecords
        self.fetchSpaceIsolation = fetchSpaceIsolation
        self.isPeerSyncGranted = isPeerSyncGranted
        self.onRemoteRecordsApplied = onRemoteRecordsApplied
    }

    public var isSyncEnabled: Bool { syncEnabled }
    public var isApplyingRemoteChanges: Bool { activeRemoteApplies > 0 }

    public func setSyncEnabled(_ enabled: Bool) {
        syncEnabled = enabled
        for id in gatesByPeer.keys {
            var gate = gatesByPeer[id] ?? PeerSyncGate()
            gate.setSyncOptIn(enabled: enabled)
            gatesByPeer[id] = gate
        }
    }

    public func setPeerSyncGrant(_ peerID: UUID, granted: Bool) {
        var gate = gateForPeer(peerID)
        gate.setPeerSyncGrant(granted: granted)
        gatesByPeer[peerID] = gate
    }

    public func reauthorizePeer(_ peerID: UUID, syncGranted: Bool) {
        var gate = gateForPeer(peerID)
        gate.reauthorizeAfterPairing(syncGranted: syncGranted)
        gatesByPeer[peerID] = gate
    }

    public func revokePeer(_ peerID: UUID) {
        var gate = gatesByPeer[peerID] ?? PeerSyncGate()
        gate.revokePeer()
        gatesByPeer[peerID] = gate
    }

    /// Returns whether a local journal change should trigger an outbound sync push
    /// for `peerID`. Guaranteed to return `false` while any remote merge is active.
    public func shouldTriggerOutboundPush(for peerID: UUID) async -> Bool {
        guard syncEnabled, activeRemoteApplies == 0 else { return false }
        let granted = await isPeerSyncGranted(peerID)
        var gate = gateForPeer(peerID)
        gate.setSyncOptIn(enabled: syncEnabled)
        gate.setPeerSyncGrant(granted: granted)
        let allowed = gate.notifyLocalJournalChange()
        gatesByPeer[peerID] = gate
        return allowed
    }

    /// Snapshots the current `PeerSyncGate` state for `peerID` (for diagnostics and tests).
    public func gateSnapshot(for peerID: UUID) -> PeerSyncGate {
        gateForPeer(peerID)
    }

    // MARK: - Host-Side Capability Handlers

    public func serveManifest(
        _ request: PeerSyncManifestRequest = PeerSyncManifestRequest(),
        for peer: PeerContext
    ) async throws -> PeerSyncManifestResponse {
        guard syncEnabled else { throw PeerSyncError.syncDisabled }
        let granted = await isPeerSyncGranted(peer.peerID)
        guard granted else { throw PeerSyncError.peerNotAuthorizedForSync }

        let authenticated = !peer.publicKeyFingerprint.isEmpty
        let pinned = !peer.publicKeyFingerprint.isEmpty
        let epoch = beginAuthenticatedExchange(
            for: peer.peerID,
            syncGranted: granted,
            authenticated: authenticated,
            pinned: pinned
        )

        let isolation = await fetchSpaceIsolation()
        let records = try await fetchLocalRecords()
        var shareable: [PeerSyncManifestEntry] = []
        shareable.reserveCapacity(records.count)
        var skippedProtected = 0

        for record in records {
            let isPrivate = isolation.isPrivate(record.spaceID)
            let isProtected = isolation.isProtected(record.spaceID)
            guard authorizeExport(peerID: peer.peerID, epoch: epoch, isPrivate: isPrivate, isProtected: isProtected)
            else {
                if isPrivate || isProtected { skippedProtected += 1 }
                continue
            }
            shareable.append(record.manifestEntry)
        }

        let start = min(request.cursor, shareable.count)
        let end = min(start + request.limit, shareable.count)
        let page = Array(shareable[start..<end])
        let nextCursor = end < shareable.count ? end : nil
        return PeerSyncManifestResponse(
            entries: page,
            skippedLockedCount: request.cursor == 0 ? skippedProtected : 0,
            nextCursor: nextCursor
        )
    }

    public func servePull(_ request: PeerSyncPullRequest, for peer: PeerContext) async throws -> PeerSyncPullResponse {
        guard syncEnabled else { throw PeerSyncError.syncDisabled }
        let granted = await isPeerSyncGranted(peer.peerID)
        guard granted else { throw PeerSyncError.peerNotAuthorizedForSync }

        let authenticated = !peer.publicKeyFingerprint.isEmpty
        let pinned = !peer.publicKeyFingerprint.isEmpty
        let epoch = beginAuthenticatedExchange(
            for: peer.peerID,
            syncGranted: granted,
            authenticated: authenticated,
            pinned: pinned
        )
        let wanted = Set(request.keys)
        guard !wanted.isEmpty else { return PeerSyncPullResponse(records: []) }

        let isolation = await fetchSpaceIsolation()
        let records = try await fetchLocalRecords()
        var outgoing: [PeerSyncRecord] = []
        outgoing.reserveCapacity(min(wanted.count, Self.maxBatchRecords))
        var skippedProtected = 0

        for record in records where wanted.contains(record.key) {
            let isPrivate = isolation.isPrivate(record.spaceID)
            let isProtected = isolation.isProtected(record.spaceID)
            guard authorizeExport(peerID: peer.peerID, epoch: epoch, isPrivate: isPrivate, isProtected: isProtected)
            else {
                if isPrivate || isProtected { skippedProtected += 1 }
                continue
            }
            outgoing.append(record)
            if outgoing.count >= Self.maxBatchRecords { break }
        }
        return PeerSyncPullResponse(records: outgoing, skippedLockedCount: skippedProtected)
    }

    public func servePush(_ request: PeerSyncPushRequest, for peer: PeerContext) async throws -> PeerSyncPushResponse {
        guard syncEnabled else { throw PeerSyncError.syncDisabled }
        let granted = await isPeerSyncGranted(peer.peerID)
        guard granted else { throw PeerSyncError.peerNotAuthorizedForSync }

        let authenticated = !peer.publicKeyFingerprint.isEmpty
        let pinned = !peer.publicKeyFingerprint.isEmpty
        let epoch = beginAuthenticatedExchange(
            for: peer.peerID,
            syncGranted: granted,
            authenticated: authenticated,
            pinned: pinned
        )
        guard !request.records.isEmpty else {
            return PeerSyncPushResponse(applied: 0, skippedLockedCount: 0, skippedUnreadableCount: 0)
        }

        beginRemoteApply(for: peer.peerID)
        defer { endRemoteApply(for: peer.peerID) }

        let isolation = await fetchSpaceIsolation()
        // Snapshot existing local record ownership so an incoming record claiming an unlocked
        // Space cannot steal or delete a tab/archive currently owned by a protected Space.
        let localRecords = try await fetchLocalRecords()
        let localSpaceByKey = Dictionary(
            localRecords.map { ($0.key, $0.spaceID) },
            uniquingKeysWith: { _, last in last }
        )

        var allowed: [PeerSyncRecord] = []
        allowed.reserveCapacity(request.records.count)
        var skippedProtected = 0
        for record in request.records {
            let existingSpaceID = localSpaceByKey[record.key]
            let isPrivate =
                isolation.isPrivate(record.spaceID) || (existingSpaceID.map(isolation.isPrivate) ?? false)
            let isProtected =
                isolation.isProtected(record.spaceID) || (existingSpaceID.map(isolation.isProtected) ?? false)
            guard authorizeApply(peerID: peer.peerID, epoch: epoch, isPrivate: isPrivate, isProtected: isProtected)
            else {
                if isPrivate || isProtected { skippedProtected += 1 }
                continue
            }
            allowed.append(record)
        }
        guard !allowed.isEmpty else {
            return PeerSyncPushResponse(applied: 0, skippedLockedCount: skippedProtected, skippedUnreadableCount: 0)
        }
        let applied = try await applyRemoteRecords(allowed)
        if applied > 0, let onRemoteRecordsApplied {
            await onRemoteRecordsApplied()
        }
        return PeerSyncPushResponse(
            applied: applied,
            skippedLockedCount: skippedProtected,
            skippedUnreadableCount: max(0, allowed.count - applied)
        )
    }

    // MARK: - Client-Side Bidirectional Sync Exchange

    /// Performs one full paginated bidirectional manifest-diff sync exchange with `peerID`.
    public func syncWithPeer(
        peerID: UUID,
        peerName: String,
        routeKind: LinkRouteKind?,
        client: DeviceLinkClient
    ) async throws -> PeerSyncRunSummary {
        guard syncEnabled else { throw PeerSyncError.syncDisabled }
        let granted = await isPeerSyncGranted(peerID)
        guard granted else { throw PeerSyncError.peerNotAuthorizedForSync }

        let channelAuth = await client.channelAuthState()
        let epoch = beginAuthenticatedExchange(
            for: peerID,
            syncGranted: granted,
            authenticated: channelAuth.authenticated,
            pinned: channelAuth.pinned
        )
        guard channelAuth.authenticated && channelAuth.pinned else {
            if await client.isPeerRevoked {
                throw DeviceLinkError.peerRevoked
            }
            if !(await client.isSessionOpen) {
                throw DeviceLinkError.transportClosed
            }
            throw PeerSyncError.peerNotAuthorizedForSync
        }

        // 1. Fetch all pages of the remote manifest.
        var remoteEntries: [PeerSyncManifestEntry] = []
        var remoteSkippedProtected = 0
        var cursor = 0
        var pageCount = 0
        while pageCount < 200 {
            pageCount += 1
            let page = try await client.fetchSyncManifest(cursor: cursor, limit: Self.defaultManifestPageSize)
            remoteEntries.append(contentsOf: page.entries)
            remoteSkippedProtected += page.skippedLockedCount
            guard let next = page.nextCursor, next > cursor else { break }
            cursor = next
        }

        // 2. Snapshot local records and Space protection once.
        let isolation = await fetchSpaceIsolation()
        let localRecords = try await fetchLocalRecords()
        let allLocalSpaceByKey = Dictionary(
            localRecords.map { ($0.key, $0.spaceID) },
            uniquingKeysWith: { _, last in last }
        )

        var localByKey: [PeerSyncRecordKey: PeerSyncRecord] = [:]
        var localSkippedProtected = 0
        for record in localRecords {
            let isPrivate = isolation.isPrivate(record.spaceID)
            let isProtected = isolation.isProtected(record.spaceID)
            guard authorizeExport(peerID: peerID, epoch: epoch, isPrivate: isPrivate, isProtected: isProtected) else {
                if isPrivate || isProtected { localSkippedProtected += 1 }
                continue
            }
            localByKey[record.key] = record
        }

        var remoteByKey: [PeerSyncRecordKey: PeerSyncManifestEntry] = [:]
        for entry in remoteEntries {
            if let existing = remoteByKey[entry.recordKey], !entry.isNewerThan(existing) {
                continue
            }
            remoteByKey[entry.recordKey] = entry
        }

        // 3. Compute records to pull (skipping any targeting or owned by a local protected/private Space).
        var keysToPull: [PeerSyncRecordKey] = []
        var inboundSkippedProtected = 0
        for (key, remoteEntry) in remoteByKey {
            let existingSpace = allLocalSpaceByKey[key]
            if isolation.isPrivate(remoteEntry.spaceID) || isolation.isProtected(remoteEntry.spaceID)
                || (existingSpace.map { isolation.isPrivate($0) || isolation.isProtected($0) } ?? false)
            {
                inboundSkippedProtected += 1
                continue
            }
            if let local = localByKey[key] {
                if remoteEntry.isNewerThan(local.manifestEntry) {
                    keysToPull.append(key)
                }
            } else {
                keysToPull.append(key)
            }
        }

        // 4. Compute local unlocked records newer than remote to push.
        var recordsToPush: [PeerSyncRecord] = []
        for (key, localRecord) in localByKey {
            if let remoteEntry = remoteByKey[key] {
                if localRecord.manifestEntry.isNewerThan(remoteEntry) {
                    recordsToPush.append(localRecord)
                }
            } else {
                recordsToPush.append(localRecord)
            }
        }

        // 5. Pull missing/newer remote records in bounded chunks and merge into core.
        var totalPulled = 0
        if !keysToPull.isEmpty {
            beginRemoteApply(for: peerID)
            defer { endRemoteApply(for: peerID) }

            for chunk in Self.chunked(keysToPull, size: Self.maxBatchRecords) {
                let response = try await client.pullSyncRecords(keys: chunk)
                let currentIsolation = await fetchSpaceIsolation()
                var allowed: [PeerSyncRecord] = []
                allowed.reserveCapacity(response.records.count)
                for record in response.records {
                    let existingSpace = allLocalSpaceByKey[record.key]
                    let isPrivate =
                        currentIsolation.isPrivate(record.spaceID)
                        || (existingSpace.map(currentIsolation.isPrivate) ?? false)
                    let isProtected =
                        currentIsolation.isProtected(record.spaceID)
                        || (existingSpace.map(currentIsolation.isProtected) ?? false)
                    guard
                        authorizeApply(peerID: peerID, epoch: epoch, isPrivate: isPrivate, isProtected: isProtected)
                    else {
                        if isPrivate || isProtected { inboundSkippedProtected += 1 }
                        continue
                    }
                    allowed.append(record)
                }
                if !allowed.isEmpty {
                    totalPulled += try await applyRemoteRecords(allowed)
                }
            }
        }

        // 6. Push local newer records in bounded chunks.
        var totalPushed = 0
        var remotePushSkipped = 0
        if !recordsToPush.isEmpty {
            let currentIsolation = await fetchSpaceIsolation()
            for chunk in Self.chunked(recordsToPush, size: Self.maxBatchRecords) {
                var authorizedChunk: [PeerSyncRecord] = []
                authorizedChunk.reserveCapacity(chunk.count)
                for record in chunk {
                    let isPrivate = currentIsolation.isPrivate(record.spaceID)
                    let isProtected = currentIsolation.isProtected(record.spaceID)
                    guard
                        authorizeExport(peerID: peerID, epoch: epoch, isPrivate: isPrivate, isProtected: isProtected)
                    else {
                        continue
                    }
                    authorizedChunk.append(record)
                }
                guard !authorizedChunk.isEmpty else { continue }
                let pushReply = try await client.pushSyncRecords(authorizedChunk)
                totalPushed += pushReply.applied
                remotePushSkipped += pushReply.skippedLockedCount
            }
        }

        return PeerSyncRunSummary(
            peerID: peerID,
            peerName: peerName,
            routeKind: routeKind?.rawValue,
            pulled: totalPulled,
            pushed: totalPushed,
            skippedLocked: localSkippedProtected + inboundSkippedProtected + remoteSkippedProtected + remotePushSkipped,
            syncedAt: Date()
        )
    }

    // MARK: - PeerSyncGate Helpers

    private func gateForPeer(_ peerID: UUID) -> PeerSyncGate {
        if let existing = gatesByPeer[peerID] {
            return existing
        }
        var gate = PeerSyncGate()
        gate.setSyncOptIn(enabled: syncEnabled)
        gatesByPeer[peerID] = gate
        return gate
    }

    private func beginAuthenticatedExchange(
        for peerID: UUID,
        syncGranted: Bool,
        authenticated: Bool,
        pinned: Bool
    ) -> Int {
        var gate = gateForPeer(peerID)
        gate.setSyncOptIn(enabled: syncEnabled)
        gate.setPeerSyncGrant(granted: syncGranted)
        gate.attachPeer(authenticated: authenticated, pinned: pinned)
        let epoch = gate.syncEpoch
        gate.beginExchange(epoch: epoch)
        gatesByPeer[peerID] = gate
        return epoch
    }

    private func authorizeExport(peerID: UUID, epoch: Int, isPrivate: Bool, isProtected: Bool) -> Bool {
        var gate = gateForPeer(peerID)
        gate.beginExchange(epoch: epoch)
        let allowed = gate.authorizeExport(isPrivate: isPrivate, isProtected: isProtected)
        gatesByPeer[peerID] = gate
        return allowed
    }

    private func authorizeApply(peerID: UUID, epoch: Int, isPrivate: Bool, isProtected: Bool) -> Bool {
        var gate = gateForPeer(peerID)
        gate.beginExchange(epoch: epoch)
        let allowed = gate.authorizeApply(isPrivate: isPrivate, isProtected: isProtected)
        gatesByPeer[peerID] = gate
        return allowed
    }

    private func beginRemoteApply(for peerID: UUID) {
        activeRemoteApplies += 1
        var gate = gateForPeer(peerID)
        gate.beginRemoteApply()
        gatesByPeer[peerID] = gate
    }

    private func endRemoteApply(for peerID: UUID) {
        if activeRemoteApplies > 0 { activeRemoteApplies -= 1 }
        var gate = gateForPeer(peerID)
        gate.endRemoteApply()
        gatesByPeer[peerID] = gate
    }

    private static func chunked<T>(_ items: [T], size: Int) -> [[T]] {
        guard size > 0, !items.isEmpty else { return [] }
        var chunks: [[T]] = []
        var index = 0
        while index < items.count {
            let end = min(index + size, items.count)
            chunks.append(Array(items[index..<end]))
            index = end
        }
        return chunks
    }
}
