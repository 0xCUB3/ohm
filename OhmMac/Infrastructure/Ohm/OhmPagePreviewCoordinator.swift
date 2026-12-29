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

        var key: TargetKey {
            .remote(peerFingerprint: peerFingerprint, sessionID: sessionID, chatID: chatID, surfaceID: surfaceID)
        }
    }

    private struct DirtySlot {
        var readyAt: ContinuousClock.Instant
        var force: Bool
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
    private var dirtyQueue: [TargetKey: DirtySlot] = [:]
    private var lastCaptureAt: [TargetKey: ContinuousClock.Instant] = [:]
    private var drainTask: Task<Void, Never>?
    private var leaseTask: Task<Void, Never>?
    /// Exposed strictly for verification/metrics without affecting production behavior.
    private(set) var captureCount = 0
    private(set) var emittedByteCount = 0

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
        if sizeChanged {
            markDirty(.page(pageID), force: true)
        }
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
        var removedPageIDs: Set<UUID> = []

        // Drop surfaces no longer watched by this peer for this chat.
        for (key, watch) in remoteWatches
        where watch.peerFingerprint == peerFingerprint && watch.sessionID == sessionID && watch.chatID == chatID
            && !incomingIDs.contains(watch.surfaceID)
        {
            remoteWatches.removeValue(forKey: key)
            dirtyQueue[key] = nil
            lastCaptureAt[key] = nil
            if let pageID = watch.pageID { removedPageIDs.insert(pageID) }
        }

        for entry in entries {
            let key = TargetKey.remote(
                peerFingerprint: peerFingerprint, sessionID: sessionID, chatID: chatID, surfaceID: entry.surfaceID)
            guard let resolved = resolve(entry.surfaceID) else {
                if let old = remoteWatches.removeValue(forKey: key), let pid = old.pageID {
                    removedPageIDs.insert(pid)
                }
                dirtyQueue[key] = nil
                lastCaptureAt[key] = nil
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
            let watch = RemoteWatch(
                peerFingerprint: peerFingerprint, sessionID: sessionID, chatID: chatID, surfaceID: entry.surfaceID,
                pageID: resolved.pageID, pixelWidth: clampedW, pixelHeight: clampedH, preferredFormat: format,
                lastSentKey: nextLastSentKey,
                lastHeartbeat: now, target: resolved.target)
            remoteWatches[key] = watch
            if let oldPID = existing?.pageID, oldPID != resolved.pageID {
                removedPageIDs.insert(oldPID)
            }
            if let pid = resolved.pageID, case .browserPage(let page) = resolved.target.source {
                reconcileObserver(for: pid, page: page)
            }
            // Retry on heartbeats only when no frame was sent yet or the viewer still lacks one.
            if needsCapture {
                markDirty(key, force: true)
            }
        }

        for pageID in removedPageIDs where !hasAnyWatcher(forPage: pageID) {
            reconcileObserver(for: pageID, page: nil)
        }
        ensureLeaseSweep()
    }

    func clearPeer(fingerprint: String, sessionID: UUID) {
        var removedPageIDs: Set<UUID> = []
        for (key, watch) in remoteWatches
        where watch.peerFingerprint == fingerprint && watch.sessionID == sessionID {
            remoteWatches.removeValue(forKey: key)
            dirtyQueue[key] = nil
            lastCaptureAt[key] = nil
            if let pid = watch.pageID { removedPageIDs.insert(pid) }
        }
        for pageID in removedPageIDs where !hasAnyWatcher(forPage: pageID) {
            reconcileObserver(for: pageID, page: nil)
        }
        stopIdleTasks()
    }

    func clearAllRemote() {
        var removedPageIDs: Set<UUID> = []
        for (key, watch) in remoteWatches {
            dirtyQueue[key] = nil
            lastCaptureAt[key] = nil
            if let pid = watch.pageID { removedPageIDs.insert(pid) }
        }
        remoteWatches.removeAll()
        for pageID in removedPageIDs where !hasAnyWatcher(forPage: pageID) {
            reconcileObserver(for: pageID, page: nil)
        }
        stopIdleTasks()
    }

    // MARK: - Actions - Dirty Signals

    /// Marks an engine page dirty (from navigation commit, load end, paint, URL/title change, agent action,
    /// or the isolated mutation/video observer). Immediate no-op when nobody watches that page.
    func markPageDirty(_ pageID: UUID, reinstallObserver: Bool = false) {
        var matched = false
        if localWatches.values.contains(where: { $0.pageID == pageID }) {
            matched = true
            markDirty(.page(pageID), force: false)
        }
        for watch in remoteWatches.values where watch.pageID == pageID {
            matched = true
            markDirty(watch.key, force: false)
        }
        for listener in liveListeners.values where listener.pageID == pageID {
            matched = true
            listener.onDirty()
        }
        guard matched, reinstallObserver else { return }
        WebKitPagePreviewObserver.shared.reinstall(for: pageID)
    }

    /// Marks an active app window dirty when an agent interacts with it.
    func markAppDirty(_ appID: String) {
        for watch in remoteWatches.values {
            if case .appWindow(let app, _) = watch.target.source, app?.id == appID {
                markDirty(watch.key, force: false)
            }
        }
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
        for (key, watch) in remoteWatches where watch.pageID == pageID {
            remoteWatches.removeValue(forKey: key)
            dirtyQueue[key] = nil
            lastCaptureAt[key] = nil
        }
        reconcileObserver(for: pageID, page: nil)
        stopIdleTasks()
    }

    // MARK: - Actions - Scheduling & Capture

    /// Pure scheduling rule: first change after >= 1s idle fires in `firstChangeDelay`;
    /// subsequent changes within 1s of the last capture wait until `lastCapture + minimumCaptureInterval`.
    nonisolated static func nextCaptureDeadline(
        now: ContinuousClock.Instant, lastCapture: ContinuousClock.Instant?, force: Bool
    ) -> ContinuousClock.Instant {
        if force {
            if let lastCapture {
                let earliest = lastCapture + minimumCaptureInterval
                if earliest > now + firstChangeDelay { return earliest }
            }
            return now + firstChangeDelay
        }
        if let lastCapture {
            let throttled = lastCapture + minimumCaptureInterval
            if throttled > now + firstChangeDelay { return throttled }
        }
        return now + firstChangeDelay
    }

    private func markDirty(_ key: TargetKey, force: Bool) {
        let now = ContinuousClock.now
        let proposed = Self.nextCaptureDeadline(now: now, lastCapture: lastCaptureAt[key], force: force)
        if let existing = dirtyQueue[key] {
            dirtyQueue[key] = DirtySlot(readyAt: min(existing.readyAt, proposed), force: existing.force || force)
        } else {
            dirtyQueue[key] = DirtySlot(readyAt: proposed, force: force)
        }
        ensureDrainLoop()
    }

    private func ensureDrainLoop() {
        guard drainTask == nil, !dirtyQueue.isEmpty else { return }
        drainTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                guard let (nextKey, slot) = self.nextDirtyEntry() else { break }
                let now = ContinuousClock.now
                if slot.readyAt > now {
                    do { try await Task.sleep(until: slot.readyAt, clock: .continuous) } catch { break }
                    continue
                }
                self.dirtyQueue.removeValue(forKey: nextKey)
                await self.captureAndDeliver(nextKey)
            }
            self?.drainTask = nil
            if let self, !self.dirtyQueue.isEmpty { self.ensureDrainLoop() }
        }
    }

    private func nextDirtyEntry() -> (TargetKey, DirtySlot)? {
        dirtyQueue.min { $0.value.readyAt < $1.value.readyAt }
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
            guard await watch.target.validate() else {
                if let pid = watch.pageID {
                    remoteWatches.removeValue(forKey: key)
                    if !hasAnyWatcher(forPage: pid) { reconcileObserver(for: pid, page: nil) }
                } else {
                    remoteWatches.removeValue(forKey: key)
                }
                return
            }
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
            // Revalidate watch membership and authorization after async capture and encode.
            guard let live = remoteWatches[key], live.pixelWidth == width, live.pixelHeight == height,
                live.preferredFormat == format, await live.target.validate()
            else { return }
            guard live.lastSentKey != contentKey else { return }
            let event = PreviewImageEvent(
                chatID: live.chatID, surfaceID: live.surfaceID, contentKey: contentKey, format: format,
                width: image.width, height: image.height, payload: payload)
            if await live.target.emit(event) {
                remoteWatches[key]?.lastSentKey = contentKey
                emittedByteCount += payload.count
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
                var removedPageIDs: Set<UUID> = []
                for (key, watch) in self.remoteWatches where watch.lastHeartbeat < cutoff {
                    self.remoteWatches.removeValue(forKey: key)
                    self.dirtyQueue[key] = nil
                    self.lastCaptureAt[key] = nil
                    if let pid = watch.pageID { removedPageIDs.insert(pid) }
                }
                for pid in removedPageIDs where !self.hasAnyWatcher(forPage: pid) {
                    self.reconcileObserver(for: pid, page: nil)
                }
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
