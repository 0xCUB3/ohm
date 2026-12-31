import AppKit
import CryptoKit
import Foundation
import OhmDeviceLink
import OhmPageProbe

/// Coordinates event-driven, redacted, exact-size preview thumbnails for both local Ask cards
/// and remote paired viewers. Zero captures run when nobody watches or when pages stay still;
/// dirty pages update quickly, at most once per second per target, one capture at a time globally.
@MainActor
final class OhmPagePreviewCoordinator {
    // MARK: - Types

    struct RemoteTarget {
        let source: OhmTakeoverCapture.Source
        let validate: @MainActor () async -> Bool
        let emit: @MainActor (PreviewImageEvent) async -> Bool
    }

    struct LocalTarget {
        let page: BrowserPage
        let isAllowed: @MainActor () -> Bool
        let deliver: @MainActor (CGImage) -> Void
    }

    private enum TargetKey: Hashable {
        case page(UUID)
        case remote(peerFingerprint: String, sessionID: UUID, chatID: UUID, surfaceID: UUID)
    }

    private struct LocalWatch {
        let watchID: UUID
        let pageID: UUID
        let pixelWidth: Int
        let pixelHeight: Int
        var lastPixelHash: String?
        let target: LocalTarget
    }

    private struct RemoteWatch {
        let peerFingerprint: String
        let sessionID: UUID
        let chatID: UUID
        let surfaceID: UUID
        var pageID: UUID?
        var pixelWidth: Int
        var pixelHeight: Int
        var preferredFormat: PreviewImageFormat
        var lastSentKey: String?
        var lastHeartbeat: ContinuousClock.Instant
        let target: RemoteTarget
        /// Each time the viewer asks makes a watch of its own.
        let id = UUID()

        var key: TargetKey {
            .remote(peerFingerprint: peerFingerprint, sessionID: sessionID, chatID: chatID, surfaceID: surfaceID)
        }
    }

    // MARK: - Static Variables

    static let shared = OhmPagePreviewCoordinator()

    /// Minimum interval between consecutive captures of the same target.
    nonisolated static let minimumCaptureInterval: Duration = .seconds(1)
    /// Short settle delay for the first change after idle so paint finishes before capturing.
    nonisolated static let firstChangeDelay: Duration = .milliseconds(80)

    // MARK: - Variables

    private var localWatches: [UUID: LocalWatch] = [:]
    private var remoteWatches: [TargetKey: RemoteWatch] = [:]
    private var liveListeners: [UUID: (pageID: UUID, onDirty: @MainActor () -> Void)] = [:]
    /// When each target may be captured next.
    private var dirtyQueue: [TargetKey: ContinuousClock.Instant] = [:]
    private var lastCaptureAt: [TargetKey: ContinuousClock.Instant] = [:]
    private var drainTask: Task<Void, Never>?
    private var leaseTask: Task<Void, Never>?
    /// Exposed strictly for verification/metrics without affecting production behavior.
    private(set) var captureCount = 0

    // MARK: - Initializers

    init() {}

    // MARK: - Actions - Local Watches

    func registerLocal(
        watchID: UUID, page: BrowserPage, pixelWidth: Int, pixelHeight: Int,
        isAllowed: @escaping @MainActor () -> Bool,
        deliver: @escaping @MainActor (CGImage) -> Void
    ) {
        let clampedW = max(64, min(1024, pixelWidth))
        let clampedH = max(64, min(1024, pixelHeight))
        let pageID = page.enginePage.id
        let previous = localWatches[watchID]
        let sizeChanged =
            previous?.pageID != pageID || previous?.pixelWidth != clampedW || previous?.pixelHeight != clampedH
        localWatches[watchID] = LocalWatch(
            watchID: watchID, pageID: pageID, pixelWidth: clampedW, pixelHeight: clampedH,
            lastPixelHash: sizeChanged ? nil : previous?.lastPixelHash,
            target: LocalTarget(page: page, isAllowed: isAllowed, deliver: deliver))
        if let oldPageID = previous?.pageID, oldPageID != pageID {
            reconcileObserver(for: oldPageID, page: nil)
        }
        reconcileObserver(for: pageID, page: page)
        if sizeChanged { markDirty(.page(pageID)) }
    }

    func unregisterLocal(watchID: UUID) {
        guard let removed = localWatches.removeValue(forKey: watchID) else { return }
        let pageID = removed.pageID
        if !hasAnyWatcher(forPage: pageID) {
            dirtyQueue[.page(pageID)] = nil
            lastCaptureAt[.page(pageID)] = nil
            reconcileObserver(for: pageID, page: nil)
        }
    }

    /// Registers a live takeover capture stream to receive the same engine, agent, and isolated mutation signals
    /// without polling snapshots while the page stands still.
    func registerLiveDirtyListener(id: UUID, page: BrowserPage, onDirty: @escaping @MainActor () -> Void) {
        let pageID = page.enginePage.id
        liveListeners[id] = (pageID: pageID, onDirty: onDirty)
        reconcileObserver(for: pageID, page: page)
    }

    func unregisterLiveDirtyListener(id: UUID) {
        guard let removed = liveListeners.removeValue(forKey: id) else { return }
        if !hasAnyWatcher(forPage: removed.pageID) {
            reconcileObserver(for: removed.pageID, page: nil)
        }
    }

    // MARK: - Actions - Remote Watches

    func updateRemoteChat(
        peerFingerprint: String, sessionID: UUID, chatID: UUID,
        entries: [PreviewWatchEntry],
        resolve: @MainActor (UUID) -> (pageID: UUID?, target: RemoteTarget)?
    ) {
        let now = ContinuousClock.now
        let incomingIDs = Set(entries.map(\.surfaceID))
        dropRemote {
            $0.peerFingerprint == peerFingerprint && $0.sessionID == sessionID && $0.chatID == chatID
                && !incomingIDs.contains($0.surfaceID)
        }
        for entry in entries {
            let key = TargetKey.remote(
                peerFingerprint: peerFingerprint, sessionID: sessionID, chatID: chatID, surfaceID: entry.surfaceID)
            guard let resolved = resolve(entry.surfaceID) else {
                dropRemote { $0.key == key }
                continue
            }
            let clampedW = max(64, min(1024, entry.pixelWidth))
            let clampedH = max(64, min(1024, entry.pixelHeight))
            let format = entry.preferredFormat ?? .jpeg
            let existing = remoteWatches[key]
            let sizeOrFormatChanged =
                existing == nil || existing?.pixelWidth != clampedW || existing?.pixelHeight != clampedH
                || existing?.preferredFormat != format || existing?.pageID != resolved.pageID
            let needsCapture = sizeOrFormatChanged || existing?.lastSentKey == nil || entry.knownKey == nil
            let nextLastSentKey =
                (sizeOrFormatChanged || entry.knownKey == nil) ? entry.knownKey : existing?.lastSentKey
            remoteWatches[key] = RemoteWatch(
                peerFingerprint: peerFingerprint, sessionID: sessionID, chatID: chatID, surfaceID: entry.surfaceID,
                pageID: resolved.pageID, pixelWidth: clampedW, pixelHeight: clampedH, preferredFormat: format,
                lastSentKey: nextLastSentKey,
                lastHeartbeat: now, target: resolved.target)
            if let old = existing?.pageID, !hasAnyWatcher(forPage: old) { reconcileObserver(for: old, page: nil) }
            if let pid = resolved.pageID, case .browserPage(let page) = resolved.target.source {
                reconcileObserver(for: pid, page: page)
            }
            // Retry on heartbeats only when no frame was sent yet or the viewer still lacks one.
            if needsCapture { markDirty(key) }
        }
        ensureLeaseSweep()
    }

    func clearPeer(fingerprint: String, sessionID: UUID) {
        dropRemote { $0.peerFingerprint == fingerprint && $0.sessionID == sessionID }
        stopIdleTasks()
    }

    func clearAllRemote() {
        dropRemote { _ in true }
        stopIdleTasks()
    }

    /// Forgets the remote watches `isDropped` picks, and leaves the pages nobody else watches alone.
    private func dropRemote(where isDropped: (RemoteWatch) -> Bool) {
        let dropped = remoteWatches.filter { isDropped($0.value) }
        for key in dropped.keys { (remoteWatches[key], dirtyQueue[key], lastCaptureAt[key]) = (nil, nil, nil) }
        for pageID in Set(dropped.values.compactMap(\.pageID)) where !hasAnyWatcher(forPage: pageID) {
            reconcileObserver(for: pageID, page: nil)
        }
    }

    // MARK: - Actions - Dirty Signals

    /// Marks an engine page dirty (from navigation commit, load end, paint, URL/title change, agent action,
    /// or the isolated mutation/video observer). Immediate no-op when nobody watches that page.
    func markPageDirty(_ pageID: UUID, reinstallObserver: Bool = false) {
        var matched = false
        if localWatches.values.contains(where: { $0.pageID == pageID }) {
            matched = true
            markDirty(.page(pageID))
        }
        for watch in remoteWatches.values where watch.pageID == pageID {
            matched = true
            markDirty(watch.key)
        }
        for listener in liveListeners.values where listener.pageID == pageID {
            matched = true
            listener.onDirty()
        }
        guard matched, reinstallObserver else { return }
        WebKitPagePreviewObserver.shared.reinstall(for: pageID)
    }

    /// Reinstalls the observer script after a navigation finishes on a watched page.
    func pageDidFinishLoad(_ page: BrowserPage) {
        let pageID = page.enginePage.id
        guard hasAnyWatcher(forPage: pageID) else { return }
        reconcileObserver(for: pageID, page: page)
        WebKitPagePreviewObserver.shared.reinstall(for: pageID)
        markPageDirty(pageID)
    }

    /// Removes all observers and queued work for a page being torn down or locked.
    func pageDidClose(_ pageID: UUID) {
        dirtyQueue[.page(pageID)] = nil
        lastCaptureAt[.page(pageID)] = nil
        dropRemote { $0.pageID == pageID }
        reconcileObserver(for: pageID, page: nil)
        stopIdleTasks()
    }

    // MARK: - Actions - Scheduling & Capture

    /// Pure scheduling rule: first change after >= 1s idle fires in `firstChangeDelay`;
    /// subsequent changes within 1s of the last capture wait until `lastCapture + minimumCaptureInterval`.
    nonisolated static func nextCaptureDeadline(
        now: ContinuousClock.Instant, lastCapture: ContinuousClock.Instant?
    ) -> ContinuousClock.Instant {
        let settled = now + firstChangeDelay
        return lastCapture.map { max(settled, $0 + minimumCaptureInterval) } ?? settled
    }

    private func markDirty(_ key: TargetKey) {
        let proposed = Self.nextCaptureDeadline(now: .now, lastCapture: lastCaptureAt[key])
        dirtyQueue[key] = dirtyQueue[key].map { min($0, proposed) } ?? proposed
        ensureDrainLoop()
    }

    private func ensureDrainLoop() {
        guard drainTask == nil, !dirtyQueue.isEmpty else { return }
        drainTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                guard let (nextKey, readyAt) = self.dirtyQueue.min(by: { $0.value < $1.value }) else { break }
                if readyAt > .now {
                    do { try await Task.sleep(until: readyAt, clock: .continuous) } catch { break }
                    continue
                }
                self.dirtyQueue.removeValue(forKey: nextKey)
                await self.captureAndDeliver(nextKey)
            }
            self?.drainTask = nil
            if let self, !self.dirtyQueue.isEmpty { self.ensureDrainLoop() }
        }
    }

    private func captureAndDeliver(_ key: TargetKey) async {
        lastCaptureAt[key] = .now
        switch key {
        case .page(let pageID):
            let watches = localWatches.values.filter { $0.pageID == pageID && $0.target.isAllowed() }
            guard let sample = watches.first else { return }
            let targetWidth = watches.map(\.pixelWidth).max() ?? sample.pixelWidth
            let targetHeight = watches.map(\.pixelHeight).max() ?? sample.pixelHeight
            guard
                let image = await OhmTakeoverCapture.snapshotPreviewImage(
                    for: .browserPage(sample.target.page), pixelWidth: targetWidth, pixelHeight: targetHeight)
            else { return }
            captureCount += 1
            let hash = await Task.detached(priority: .utility) { Self.pixelDigest(of: image) }.value
            for watch in watches where localWatches[watch.watchID] != nil && watch.target.isAllowed() {
                guard hash == nil || localWatches[watch.watchID]?.lastPixelHash != hash else { continue }
                localWatches[watch.watchID]?.lastPixelHash = hash
                watch.target.deliver(image)
            }

        case .remote:
            guard let watch = remoteWatches[key] else { return }
            guard await watch.target.validate() else { return dropRemote { $0.id == watch.id } }
            let width = watch.pixelWidth
            let height = watch.pixelHeight
            let format = watch.preferredFormat
            guard
                let image = await OhmTakeoverCapture.snapshotPreviewImage(
                    for: watch.target.source, pixelWidth: width, pixelHeight: height)
            else { return }
            captureCount += 1
            let encoded = await Task.detached(priority: .utility) { () -> (Data, String)? in
                guard let data = OhmTakeoverCapture.encodePreview(image, format: format) else { return nil }
                return (data, Self.contentKey(for: data))
            }.value
            guard let (payload, contentKey) = encoded else { return }
            // The picture is only good for the watch it was taken for, if that may still show it and is still there.
            let isValid = await watch.target.validate()
            guard let live = remoteWatches[key] else { return }
            // One that took its place meanwhile gets a picture of its own.
            guard live.id == watch.id else { return markDirty(key) }
            guard isValid, live.lastSentKey != contentKey else { return }
            let event = PreviewImageEvent(
                chatID: live.chatID, surfaceID: live.surfaceID, contentKey: contentKey, format: format,
                width: image.width, height: image.height, payload: payload)
            if await live.target.emit(event), remoteWatches[key]?.id == live.id {
                remoteWatches[key]?.lastSentKey = contentKey
            }
        }
    }

    // MARK: - Actions - Lease & Observers

    private func ensureLeaseSweep() {
        guard leaseTask == nil, !remoteWatches.isEmpty else { return }
        leaseTask = Task { [weak self] in
            while let self, !Task.isCancelled, !self.remoteWatches.isEmpty {
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
                let cutoff = ContinuousClock.now - TakeoverWire.previewLeaseTimeout
                self.dropRemote { $0.lastHeartbeat < cutoff }
            }
            self?.leaseTask = nil
        }
    }

    private func stopIdleTasks() {
        if dirtyQueue.isEmpty {
            drainTask?.cancel()
            drainTask = nil
        }
        if remoteWatches.isEmpty {
            leaseTask?.cancel()
            leaseTask = nil
        }
    }

    private func hasAnyWatcher(forPage pageID: UUID) -> Bool {
        localWatches.values.contains { $0.pageID == pageID }
            || remoteWatches.values.contains { $0.pageID == pageID }
            || liveListeners.values.contains { $0.pageID == pageID }
    }

    private func reconcileObserver(for pageID: UUID, page: BrowserPage?) {
        guard let page, hasAnyWatcher(forPage: pageID) else {
            WebKitPagePreviewObserver.shared.stopObserving(pageID)
            return
        }
        OhmTakeoverCapture.ensureDetachedBounds(for: page)
        WebKitPagePreviewObserver.shared.observe(page) { [weak self] id in
            self?.markPageDirty(id)
        }
    }

    // MARK: - Actions - Hashing

    nonisolated static func contentKey(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func pixelDigest(of image: CGImage) -> String? {
        guard let data = image.dataProvider?.data as Data?, image.bitsPerPixel >= 8,
            data.count >= image.bytesPerRow * max(0, image.height - 1) + image.width * image.bitsPerPixel / 8
        else { return nil }
        var hash = SHA256()
        withUnsafeBytes(of: (image.width, image.height, image.bitsPerPixel)) { hash.update(bufferPointer: $0) }
        let row = image.width * image.bitsPerPixel / 8
        data.withUnsafeBytes { bytes in
            for line in 0..<image.height {
                let start = line * image.bytesPerRow
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[start..<start + row]))
            }
        }
        return hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
