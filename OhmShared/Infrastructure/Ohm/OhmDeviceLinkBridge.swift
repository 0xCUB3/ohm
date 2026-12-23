import Foundation
import OSLog
import OhmCore
import OhmDeviceLink
import Security

/// Ohm's Device Link under Ohm: this device's signing identity, the devices
/// it is paired with, and the links it dials to them. It owns what both a
/// client and the Mac's host need, and makes nothing, no key, socket or
/// browser, until something first asks for it.
///
/// Only this file, the remote Ask backend and the Mac's host import Ohm's
/// Device Link, so Ohm's own `LinkRoute` and `ShareableTab` keep their
/// names everywhere else; Ohm's are spelled with their module here.
@MainActor
final class OhmDeviceLinkBridge {
    // MARK: - Types

    private struct Link {
        let session: LinkSession
        let route: LinkRouteKind
    }

    enum Failure: LocalizedError {
        case unreadableInvite
        case addressWithoutInvite
        case spentInvite
        case unknownDevice
        case staysOnItsMac
        /// The Mac couldn't be reached, or stopped answering.
        case outOfReach(String)
        /// The Mac's Ohm links only by a code it could never take.
        case outOfDate(String)
        case refused(LinkRefusal, by: String)

        var errorDescription: String? {
            switch self {
            case .unreadableInvite: String(localized: "That isn’t an Ohm invite.")
            case .addressWithoutInvite: String(localized: "Use an invite link, or choose a nearby Mac.")
            case .spentInvite:
                String(localized: "That invite link was already used or replaced. Copy a new one on the Mac.")
            case .unknownDevice: String(localized: "That device is no longer paired.")
            case .staysOnItsMac: String(localized: "Accounts, keys and paths stay on the Mac they belong to.")
            case .outOfReach(let mac):
                String(
                    localized:
                        "Can’t reach “\(mac)”. On that Mac, open Ohm Settings > Devices and turn on Allow linked devices. Both devices need to be on the same Wi-Fi."
                )
            case .outOfDate(let mac): String(localized: "Update Ohm on “\(mac)”, then try again.")
            case .refused(.busy, let mac):
                String(
                    localized:
                        "“\(mac)” is asking about another device. Cancel it there if it isn’t yours, then try again.")
            case .refused(.canceled, let mac): String(localized: "Canceled on “\(mac)”.")
            case .refused(.expired, _): String(localized: "That took longer than two minutes. Try again.")
            case .refused(.tooOften, let mac):
                String(localized: "“\(mac)” was asked too often. Wait a few minutes, then try again.")
            case .refused(.inviteOnly, let mac): String(localized: "Use an invite link to connect to “\(mac)”.")
            }
        }
    }

    // MARK: - Static Variables

    private static var archive: OhmLocalArchive<[LinkedDevice]> { .init("DeviceLink", "paired.json") }
    /// Whether this device was ever linked with another, found without loading anything.
    static var hasDevices: Bool { FileManager.default.fileExists(atPath: archive.url.path) }
    private static let connectTimeout: Duration = .seconds(6)
    /// A device that took the connection answers at once, unless its Ohm is held up.
    private static let handshakeTimeout: Duration = .seconds(4)
    /// How long a link that may have died in its sleep gets to answer. Dialing again takes no longer.
    private static let wakeTimeout: Duration = .seconds(1)
    private static let presenceInterval: Duration = .seconds(15)
    /// A Mac at full load takes a while to answer, and is there all the same.
    private static let presenceTimeout: Duration = .seconds(10)
    nonisolated private static let logger = Logger(subsystem: "app.ohm.browser", category: "DeviceLink")

    // MARK: - Variables

    /// Called after the paired devices change.
    var onChange: (() -> Void)?

    private let archive = OhmDeviceLinkBridge.archive
    private lazy var devices: [LinkedDevice] = (try? loadDevicesUnlocked()) ?? []
    private(set) var lastError: Error?
    private var reachable: Set<UUID> = []
    private var unreachable: Set<UUID> = []
    private var links: [UUID: Link] = [:]
    /// The links that may have died while the app was suspended, which iOS tells nobody of.
    private var doubted: Set<UUID> = []
    private var dials: [UUID: (id: UUID, task: Task<Link, Error>)] = [:]
    private var dialGenerations: [UUID: UInt64] = [:]
    private var closeEpoch: UInt64 = 0
    private var lanTransport: LANLinkTransport?
    private lazy var directTransport = DirectURLLinkTransport()
    private var candidates: [String: LinkCandidate] = [:]
    private var cachedIdentity: DeviceIdentity?
    private var identityTask: (id: UUID, task: Task<DeviceIdentity, Never>)?

    var pairedDevices: [BrowserLinkedDevice] {
        reloadDevices()
        return devices.map { device in
            BrowserLinkedDevice(
                id: device.id, name: device.name, symbol: device.kind.symbolName, isMac: device.kind.isMac,
                access: device.grantedScope >= .approve ? .askAndTabs : .tabsOnly,
                syncGranted: device.syncGranted, pairedAt: device.pairedAt,
                lastSeenAt: device.lastSeenAt, isReachable: !unreachable.contains(device.id))
        }
    }

    // MARK: - Actions - Paired Devices

    /// The paired device whose key has `fingerprint`, as the host asks of a
    /// device that connects. Fails closed (returns `nil`) if the paired archive
    /// cannot be reloaded so stale cached state never authorizes a peer.
    func device(fingerprint: String) -> LinkedDevice? {
        guard reloadDevices() else { return nil }
        return devices.first { $0.publicKeyFingerprint == fingerprint }
    }

    /// Keeps `device`, replacing one with its ID or key.
    func remember(_ device: LinkedDevice) {
        do {
            try PairedDevicesFileLock.withExclusiveLock(for: archive.url) {
                var current = try loadDevicesUnlocked()
                current.removeAll { $0.id == device.id || $0.publicKeyFingerprint == device.publicKeyFingerprint }
                current.insert(device, at: 0)
                try writeDevicesUnlocked(current)
                devices = current
            }
            lastError = nil
            onChange?()
        } catch {
            recordPersistenceError(error, action: "save")
        }
    }

    /// Synchronously removes device `id` from paired state and disk, cancelling
    /// pending dials and returning the detached link-close task, if any.
    func detach(_ id: UUID) -> Task<Void, Never>? {
        dialGenerations[id, default: 0] &+= 1
        reachable.remove(id)
        unreachable.remove(id)
        if FileManager.default.fileExists(atPath: archive.url.path) {
            do {
                try PairedDevicesFileLock.withExclusiveLock(for: archive.url) {
                    var current = try loadDevicesUnlocked()
                    current.removeAll { $0.id == id }
                    try writeDevicesUnlocked(current)
                    devices = current
                }
                lastError = nil
            } catch {
                // Still evict the device in memory and tear down its link immediately.
                devices.removeAll { $0.id == id }
                recordPersistenceError(error, action: "remove")
            }
        } else {
            devices.removeAll { $0.id == id }
            lastError = nil
        }
        onChange?()
        let pending = dials.removeValue(forKey: id)
        pending?.task.cancel()
        guard let link = links.removeValue(forKey: id) else { return nil }
        return Task { await link.session.close() }
    }

    @discardableResult
    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) -> Bool {
        guard FileManager.default.fileExists(atPath: archive.url.path) else {
            devices = []
            return false
        }
        var updated = false
        do {
            try PairedDevicesFileLock.withExclusiveLock(for: archive.url) {
                var current = try loadDevicesUnlocked()
                guard let index = current.firstIndex(where: { $0.id == id }) else {
                    devices = current
                    return
                }
                current[index].grantedScope = Self.scope(for: access)
                try writeDevicesUnlocked(current)
                devices = current
                updated = true
            }
            lastError = nil
        } catch {
            recordPersistenceError(error, action: "update access for")
            return false
        }
        if updated {
            onChange?()
        }
        return updated
    }

    static func scope(for access: BrowserDeviceLinkAccess) -> DeviceLinkScope {
        access == .askAndTabs ? .approve : .tabsOnly
    }

    @discardableResult
    func setSyncGranted(_ granted: Bool, for id: UUID) -> Bool {
        guard FileManager.default.fileExists(atPath: archive.url.path) else {
            devices = []
            return false
        }
        var updated = false
        do {
            try PairedDevicesFileLock.withExclusiveLock(for: archive.url) {
                var current = try loadDevicesUnlocked()
                guard let index = current.firstIndex(where: { $0.id == id }) else {
                    devices = current
                    return
                }
                current[index].syncGranted = granted
                try writeDevicesUnlocked(current)
                devices = current
                updated = true
            }
            lastError = nil
        } catch {
            recordPersistenceError(error, action: "update sync grant for")
            return false
        }
        if updated {
            onChange?()
        }
        return updated
    }

    func isSyncGranted(for id: UUID) -> Bool {
        guard reloadDevices() else { return false }
        return devices.first(where: { $0.id == id })?.syncGranted ?? false
    }

    // MARK: - Actions - Answers

    /// This device's answer to question `id`, signed as only it can.
    func sign(_ id: UUID, isAllowed: Bool) async -> AgentAnswer? {
        let identity = await identity()
        var answer = AgentAnswer(questionID: id, isAllowed: isAllowed, deviceID: identity.deviceID)
        guard let signature = try? identity.sign(answer.signedWords) else { return nil }
        answer.signature = signature
        return answer
    }

    /// Whether `answer` is from a linked device that may run Ask here, by the key it was linked with.
    func hasSigned(_ answer: AgentAnswer) -> Bool {
        guard reloadDevices(), let device = devices.first(where: { $0.id == answer.deviceID }),
            device.grantedScope >= .approve
        else { return false }
        return DeviceIdentity.verify(
            signature: answer.signature, over: answer.signedWords, publicKeyData: device.publicKeyData)
    }

    // MARK: - Actions - Linking

    /// Returns the displayable host name encoded in an unexpired invite URL, if readable.
    static func inviteHostName(from url: URL, now: Date = Date()) -> String? {
        guard let invite = DeviceInvitePayload.fromUniversalURL(url), !invite.isExpired(now: now) else {
            return nil
        }
        let name = AuthenticatedPeer.displayName(invite.hostName)
        return name.isEmpty ? nil : name
    }

    /// Pairs with the Mac an invite link, QR payload or address names.
    func link(using input: String, grantSync: Bool = true) async throws -> BrowserLinkedDevice {
        switch UniversalLinkInputParser.parse(input) {
        case .invite(let invite)?:
            guard !invite.isExpired() else { throw DeviceLinkError.pairingExpired }
            let device = LinkedDevice(
                id: invite.hostID, name: invite.hostName, kind: invite.hostKind,
                publicKeyFingerprint: invite.fingerprint,
                publicKeyData: Data(base64Encoded: invite.publicKeyBase64) ?? Data(), grantedScope: .approve,
                syncGranted: grantSync,
                routes: invite.allRoutes)
            do {
                return try await pair(device, preSharedSecret: invite.preSharedSecretData)
            } catch  where Self.wasRefused(error) {
                throw Failure.spentInvite
            }
        case .directRoute?:
            // A host drops a device that dials it without a pairing secret.
            throw Failure.addressWithoutInvite
        case nil:
            throw Failure.unreadableInvite
        }
    }

    /// The transport route currently carrying `id`'s open link, if connected.
    func activeRouteKind(for id: UUID) -> LinkRouteKind? {
        links[id]?.route
    }

    /// Detected Tailscale node metadata (MagicDNS and CGNAT IPv4) on this device.
    func tailscaleNodeInfo() async -> TailscaleNodeInfo {
        await TailscaleRouteDetector.detectNodeInfo()
    }

    // MARK: - Actions - Peer Sync

    private(set) var peerSyncEngine: PeerSyncEngine?

    /// Configures the formally-verified `PeerSyncEngine` against `core` and `spaceAccess`.
    func attachPeerSync(
        core: OhmKernel,
        spaceAccess: BrowserSpaceAccessController,
        syncEnabled: Bool,
        onRemoteRecordsApplied: (@Sendable () async -> Void)? = nil
    ) {
        peerSyncEngine = PeerSyncEngine(
            syncEnabled: syncEnabled,
            fetchLocalRecords: { [weak core] in
                guard let core else { return [] }
                return try await Task.detached(priority: .utility) {
                    await core.settleSync()
                    let records = try core.query(SyncJournalSnapshot()).records
                    return records.map(Self.wireRecord(from:))
                }.value
            },
            applyRemoteRecords: { [weak core] incoming in
                guard let core else { return 0 }
                let mapped = incoming.compactMap(Self.coreRecord(from:))
                guard !mapped.isEmpty else { return 0 }
                return try await Task.detached(priority: .utility) {
                    let receipts = try core.deliver(MergePeerSyncRecords(records: mapped))
                    let skipped = receipts.compactMap(\.syncRecordsSkipped).reduce(0) {
                        $0 + $1.unreadable + $1.fromNewerBuild
                    }
                    return max(0, mapped.count - skipped)
                }.value
            },
            fetchSpaceIsolation: { [weak core, weak spaceAccess] in
                await MainActor.run {
                    guard let core, let spaceAccess else {
                        return PeerSyncSpaceIsolation()
                    }
                    var privateIDs: Set<UUID> = []
                    var protectedIDs: Set<UUID> = []
                    for workspace in core.state.workspaces.values {
                        if workspace.kind.isPrivate || !workspace.kind.keepsAppPreferences {
                            for space in workspace.spaces.models {
                                privateIDs.insert(space.id)
                            }
                            continue
                        }
                        for space in workspace.spaces.models {
                            if space.settings.requiresAuthentication || spaceAccess.isLocked(space) {
                                protectedIDs.insert(space.id)
                            }
                        }
                    }
                    return PeerSyncSpaceIsolation(
                        privateSpaceIDs: privateIDs,
                        protectedSpaceIDs: protectedIDs
                    )
                }
            },
            isPeerSyncGranted: { [weak self] peerID in
                await MainActor.run { self?.isSyncGranted(for: peerID) ?? false }
            },
            onRemoteRecordsApplied: onRemoteRecordsApplied
        )
    }

    /// Runs one bidirectional peer sync exchange with paired device `id`,
    /// dropping and redialing once when a previously kept link closed.
    func syncBrowserState(with id: UUID) async throws -> PeerSyncRunSummary {
        guard let engine = peerSyncEngine else { throw PeerSyncError.syncDisabled }
        let startEpoch = closeEpoch
        let startGeneration = dialGenerations[id, default: 0]
        reloadDevices()
        guard let device = devices.first(where: { $0.id == id }) else { throw Failure.unknownDevice }
        let wasKept = links[id] != nil
        let link = try await connect(device)
        do {
            let summary = try await engine.syncWithPeer(
                peerID: device.id,
                peerName: device.name,
                routeKind: link.route,
                client: DeviceLinkClient(session: link.session)
            )
            seen(id)
            return summary
        } catch {
            guard Self.isTransportFailure(error), await isGone(id, link, after: error) else { throw error }
            await drop(id, link)
            guard wasKept else { throw error }
            try Task.checkCancellation()
            guard isCurrentDial(id, epoch: startEpoch, generation: startGeneration),
                let current = devices.first(where: { $0.id == id })
            else {
                throw CancellationError()
            }
            let fresh = try await connect(current)
            let summary = try await engine.syncWithPeer(
                peerID: current.id,
                peerName: current.name,
                routeKind: fresh.route,
                client: DeviceLinkClient(session: fresh.session)
            )
            seen(id)
            return summary
        }
    }

    /// Subscribes to remote `sync.changed` push notifications from paired device `id`.
    func subscribeSyncChanged(on id: UUID) async -> AsyncStream<Void>? {
        reloadDevices()
        guard let device = devices.first(where: { $0.id == id }),
            let link = try? await connect(device)
        else { return nil }
        return await DeviceLinkClient(session: link.session).subscribeSyncChanged()
    }

    private nonisolated static func wireRecord(from record: SyncRecord) -> PeerSyncRecord {
        PeerSyncRecord(
            kind: record.kind.name,
            id: record.id,
            spaceID: record.spaceID,
            clock: record.version.clock,
            deviceID: record.version.deviceID,
            schema: record.schema,
            body: record.body,
            isTombstone: record.isTombstone
        )
    }

    private nonisolated static func coreRecord(from wire: PeerSyncRecord) -> SyncRecord? {
        guard let kind = SyncRecordKind.named(wire.kind) else { return nil }
        return SyncRecord(
            kind: kind,
            id: wire.id,
            spaceID: wire.spaceID,
            version: SyncVersion(clock: wire.clock, deviceID: wire.deviceID),
            schema: wire.schema,
            body: wire.body,
            isTombstone: wire.isTombstone
        )
    }

    /// Links with nearby Mac `id` once the person confirmed one number on both
    /// screens. `compare` shows the number, with what to call when it is confirmed here.
    func link(
        nearby id: String, compare: (_ number: String, _ confirm: @escaping @Sendable () async -> Void) -> Void
    ) async throws -> BrowserLinkedDevice {
        guard let mac = candidates[id] else { throw Failure.unknownDevice }
        let device = LinkedDevice(
            name: mac.name, kind: mac.kind, publicKeyFingerprint: "", grantedScope: .approve, syncGranted: true,
            routes: [mac.route])
        let established: DeviceLinkRouteDialer.EstablishedLink
        do {
            established = try await establish(device, preSharedSecret: nil, asksToLink: true)
        } catch {
            try Task.checkCancellation()
            throw Self.wasRefused(error) ? Failure.outOfDate(mac.name) : Failure.outOfReach(mac.name)
        }
        let channel = established.channel
        do {
            try await withTaskCancellationHandler {
                compare(try await channel.askToLink()) { try? await channel.confirmLink() }
                try await channel.waitUntilLinked()
            } onCancel: {
                Task { await channel.close() }
            }
            try Task.checkCancellation()
            return try await keep(device, over: await open(established))
        } catch {
            await channel.close()
            try Task.checkCancellation()
            if let refusal = error as? LinkRefusal { throw Failure.refused(refusal, by: mac.name) }
            throw error is DeviceLinkError ? Failure.outOfReach(mac.name) : error
        }
    }

    /// Devices advertising Device Link nearby, while the stream is read.
    func nearbyDevices() -> AsyncStream<[BrowserNearbyDevice]> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let deviceID = await self?.identity().deviceID else { return continuation.finish() }
                for await list in BonjourLinkDiscovery(localDeviceID: deviceID).candidates() {
                    self?.candidates = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    continuation.yield(
                        list.map {
                            BrowserNearbyDevice(
                                id: $0.id, name: AuthenticatedPeer.displayName($0.name), symbol: $0.kind.symbolName)
                        })
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func pair(_ device: LinkedDevice, preSharedSecret: Data?) async throws -> BrowserLinkedDevice {
        let epoch = closeEpoch
        let link = try await dial(device, preSharedSecret: preSharedSecret)
        guard closeEpoch == epoch else {
            await link.session.close()
            throw CancellationError()
        }
        return try await keep(device, over: link)
    }

    /// Keeps the device `link` reached, with what `device` says of its access and routes.
    private func keep(_ device: LinkedDevice, over link: Link) async throws -> BrowserLinkedDevice {
        let epoch = closeEpoch
        let peer = await link.session.channel.peer
        guard closeEpoch == epoch else {
            await link.session.close()
            throw CancellationError()
        }
        let paired = LinkedDevice(
            id: peer.deviceID, name: peer.displayName, kind: peer.kind, publicKeyFingerprint: peer.fingerprint,
            publicKeyData: peer.publicKeyData, grantedScope: device.grantedScope,
            syncGranted: device.syncGranted, routes: device.routes)
        // Reauthorize and install the freshly paired link before `remember(paired)` notifies
        // observers so sync subscribers reuse this live session instead of starting a competing
        // dial that displaces it on the host.
        await peerSyncEngine?.reauthorizePeer(paired.id, syncGranted: paired.syncGranted)
        guard closeEpoch == epoch else {
            await link.session.close()
            throw CancellationError()
        }
        dialGenerations[paired.id, default: 0] &+= 1
        dials.removeValue(forKey: paired.id)?.task.cancel()
        let displaced = links.updateValue(link, forKey: paired.id)
        reachable.insert(paired.id)
        unreachable.remove(paired.id)
        remember(paired)
        if let lastError {
            if links[paired.id]?.session === link.session {
                links[paired.id] = nil
            }
            reachable.remove(paired.id)
            await link.session.close()
            await displaced?.session.close()
            throw lastError
        }
        await displaced?.session.close()
        guard let shown = pairedDevices.first(where: { $0.id == paired.id }) else { throw Failure.unknownDevice }
        return shown
    }

    // MARK: - Actions - Calls

    func tabs(on id: UUID) async throws -> [BrowserRemoteTab] {
        try await call(id, retryOnTransportError: true) { try await $0.listShareableTabs() }.map { tab in
            BrowserRemoteTab(
                id: tab.id, title: tab.title, address: tab.urlString, spaceName: tab.spaceName, isActive: tab.isActive)
        }
    }

    func sendTab(address: String, title: String?, to id: UUID) async throws {
        try await call(id) { try await $0.sendTab(urlString: address, title: title) }
    }

    func providerSettings(on id: UUID, forceRefresh: Bool = false) async throws -> RemoteProviderSettingsSnapshot {
        try await call(id, retryOnTransportError: true) {
            try await $0.fetchProviderSettings(forceRefresh: forceRefresh)
        }
    }

    func updateProviderSettings(on id: UUID, patch: RemoteProviderSettingsPatch) async throws
        -> RemoteProviderSettingsSnapshot
    {
        // The one way a setting reaches another Mac, so no key, account or path can take it.
        guard patch.localOnlyRemoteFields.isEmpty else { throw Failure.staysOnItsMac }
        return try await call(id) { try await $0.updateProviderSettings(patch) }
    }

    /// Whether `error` is the other Mac saying no, rather than not answering.
    static func wasRefused(_ error: Error) -> Bool {
        guard case .handshakeFailed? = error as? DeviceLinkError else { return false }
        return true
    }

    func requestAskAccess(on id: UUID) async throws -> RemoteAccessUpgradeResponse {
        try await call(id, retryOnTransportError: true) { try await $0.requestAskAccess() }
    }

    /// Runs `body` against device `id`'s link, dialing it first when needed.
    /// Set `retryOnTransportError` only for idempotent reads so a dropped
    /// reply never replays a mutation.
    func call<T: Sendable>(
        _ id: UUID, retryOnTransportError: Bool = false,
        _ body: @escaping @Sendable (DeviceLinkClient) async throws -> T
    ) async throws -> T {
        let startEpoch = closeEpoch
        let startGeneration = dialGenerations[id, default: 0]
        reloadDevices()
        guard let device = devices.first(where: { $0.id == id }) else { throw Failure.unknownDevice }
        let wasKept = links[id] != nil
        let link = try await connect(device)
        do {
            let value = try await body(DeviceLinkClient(session: link.session))
            seen(id)
            return value
        } catch {
            guard Self.isTransportFailure(error), await isGone(id, link, after: error) else { throw error }
            await drop(id, link)
            guard retryOnTransportError, wasKept else { throw error }
            try Task.checkCancellation()
            guard isCurrentDial(id, epoch: startEpoch, generation: startGeneration),
                let current = devices.first(where: { $0.id == id })
            else {
                throw CancellationError()
            }
            let fresh = try await connect(current)
            let value = try await body(DeviceLinkClient(session: fresh.session))
            seen(id)
            return value
        }
    }

    /// Subscribes to live `RemoteAgentStreamFrame` payloads (including `turnID` and `sequence`)
    /// pushed by `id` for `sessionID`.
    func subscribeAgentFrames(_ id: UUID, sessionID: UUID) async -> AsyncStream<RemoteAgentStreamFrame>? {
        reloadDevices()
        guard let device = devices.first(where: { $0.id == id }),
            let link = try? await connect(device)
        else { return nil }
        return await DeviceLinkClient(session: link.session).subscribeAgentFrames(sessionID: sessionID)
    }

    /// Yields when paired Mac `id` has other chats to list, until it goes away. A Mac that slept or left the network
    /// says nothing, so it is asked now and then whether it is still there.
    func subscribeChatsChanged(on id: UUID) async -> AsyncStream<Void>? {
        reloadDevices()
        guard let device = devices.first(where: { $0.id == id }), let link = try? await connect(device) else {
            return nil
        }
        let changes = await DeviceLinkClient(session: link.session).subscribeChatsChanged()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let watch = Task { @MainActor [weak self] in
                while await link.session.answersPing(within: Self.presenceTimeout) {
                    self?.seen(id)
                    do { try await Task.sleep(for: Self.presenceInterval) } catch { return }
                }
                await self?.drop(id, link)
            }
            let relay = Task {
                for await _ in changes { continuation.yield() }
                watch.cancel()
                continuation.finish()
            }
            continuation.onTermination = { _ in
                watch.cancel()
                relay.cancel()
            }
        }
    }

    /// Has each open link show that it is still there before it is used again, as the app may be suspended now.
    func doubtLinks() {
        doubted = Set(links.keys)
    }

    /// Closes every link, as the app quits.
    func closeAll() async {
        closeEpoch &+= 1
        let pending = dials
        dials.removeAll()
        let open = links
        links.removeAll()
        reachable.removeAll()
        for dial in pending.values { dial.task.cancel() }
        for link in open.values { await link.session.close() }
    }

    private func isCurrentDial(_ id: UUID, epoch: UInt64, generation: UInt64) -> Bool {
        closeEpoch == epoch
            && dialGenerations[id, default: 0] == generation
            && devices.contains(where: { $0.id == id })
    }

    private func connect(_ device: LinkedDevice) async throws -> Link {
        let epoch = closeEpoch
        let generation = dialGenerations[device.id, default: 0]
        if let link = links[device.id] {
            let isPeerRevoked = await link.session.isPeerRevoked
            let isOpen = await link.session.isOpen
            guard isCurrentDial(device.id, epoch: epoch, generation: generation) else {
                throw CancellationError()
            }
            guard links[device.id]?.session === link.session else {
                try Task.checkCancellation()
                return try await connect(device)
            }
            if isPeerRevoked {
                links.removeValue(forKey: device.id)
                reachable.remove(device.id)
                unreachable.insert(device.id)
                onChange?()
                throw DeviceLinkError.peerRevoked
            }
            if isOpen {
                let isThere =
                    doubted.contains(device.id) ? await link.session.answersPing(within: Self.wakeTimeout) : true
                guard isCurrentDial(device.id, epoch: epoch, generation: generation) else { throw CancellationError() }
                doubted.remove(device.id)
                if isThere { return link }
                if links[device.id]?.session === link.session { links[device.id] = nil }
                await link.session.close()
                return try await connect(device)
            }
            links.removeValue(forKey: device.id)
            reachable.remove(device.id)
        }
        if let pending = dials[device.id] {
            let link = try await pending.task.value
            guard isCurrentDial(device.id, epoch: epoch, generation: generation) else {
                throw CancellationError()
            }
            if await link.session.isOpen {
                return link
            }
            if dials[device.id]?.id == pending.id {
                dials[device.id] = nil
            }
            try Task.checkCancellation()
            return try await connect(device)
        }
        let dialID = UUID()
        let dial = Task { try await self.dial(device, preSharedSecret: nil) }
        dials[device.id] = (id: dialID, task: dial)
        defer {
            if dials[device.id]?.id == dialID {
                dials[device.id] = nil
            }
        }
        do {
            let link = try await dial.value
            guard isCurrentDial(device.id, epoch: epoch, generation: generation) else {
                await link.session.close()
                throw CancellationError()
            }
            links[device.id] = link
            unreachable.remove(device.id)
            return link
        } catch {
            if isCurrentDial(device.id, epoch: epoch, generation: generation) {
                reachable.remove(device.id)
                // One that connects and says nothing is there, so its chats can still be sent to it.
                if error as? DeviceLinkError == .notResponding {
                    unreachable.remove(device.id)
                } else {
                    unreachable.insert(device.id)
                }
                onChange?()
            }
            throw error
        }
    }

    private func dial(_ device: LinkedDevice, preSharedSecret: Data?) async throws -> Link {
        await open(try await establish(device, preSharedSecret: preSharedSecret))
    }

    private func establish(
        _ device: LinkedDevice, preSharedSecret: Data?, asksToLink: Bool = false
    ) async throws -> DeviceLinkRouteDialer.EstablishedLink {
        // Pin the Mac's key whenever it is known; linking with a nearby Mac
        // pins it once the person compared the numbers.
        let pinned = device.publicKeyData.isEmpty ? nil : device.publicKeyFingerprint
        let identity = await identity()
        let routes: [OhmCore.LinkRoute]
        if device.routes.isEmpty {
            let trimmedName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            routes =
                device.kind.isMac && !trimmedName.isEmpty
                ? [OhmCore.LinkRoute(kind: .bonjourLAN, endpoint: trimmedName, serviceName: trimmedName)]
                : []
        } else {
            routes = device.routes
        }
        guard !routes.isEmpty else { throw DeviceLinkError.transportClosed }

        let lan =
            lanTransport
            ?? {
                let made = LANLinkTransport(localDeviceID: identity.deviceID)
                lanTransport = made
                return made
            }()
        return try await DeviceLinkRouteDialer.dial(
            routes: routes,
            localIdentity: identity,
            expectedPeerFingerprint: pinned,
            preSharedSecret: preSharedSecret,
            asksToLink: asksToLink,
            lanTransport: lan,
            directTransport: directTransport,
            attemptTimeout: Self.connectTimeout,
            handshakeTimeout: Self.handshakeTimeout
        )
    }

    private func open(_ established: DeviceLinkRouteDialer.EstablishedLink) async -> Link {
        let peerID = established.channel.peer.deviceID
        // A client serves nothing, so the Mac can't call into it.
        let session = LinkSession(
            channel: established.channel,
            grantedScope: .tabsOnly,
            hostTrustDial: .look,
            onClosed: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.pruneClosedLink(for: peerID)
                }
            }
        )
        await session.start()
        return Link(session: session, route: established.route.kind)
    }

    /// Whether `error` means device `id` went away. One too busy to answer a call in time still answers a ping, and
    /// stays linked, so it isn't called offline and the turns it streams keep going.
    private func isGone(_ id: UUID, _ link: Link, after error: Error) async -> Bool {
        guard error as? DeviceLinkError == .timeout, await link.session.answersPing() else { return true }
        seen(id)
        return false
    }

    private func drop(_ id: UUID, _ link: Link) async {
        if links[id]?.session === link.session { links[id] = nil }
        reachable.remove(id)
        unreachable.insert(id)
        onChange?()
        await link.session.close()
    }

    private func pruneClosedLink(for id: UUID) async {
        guard let link = links[id] else { return }
        let isOpen = await link.session.isOpen
        let isPeerRevoked = await link.session.isPeerRevoked
        guard !isOpen, links[id]?.session === link.session else { return }
        if !isPeerRevoked {
            links.removeValue(forKey: id)
        }
        let removedReachable = reachable.remove(id) != nil
        let insertedUnreachable = unreachable.insert(id).inserted
        if removedReachable || insertedUnreachable {
            onChange?()
        }
    }

    private func seen(_ id: UUID) {
        let wasUnreachable = unreachable.remove(id) != nil
        let becameReachable = reachable.insert(id).inserted || wasUnreachable
        var updated = false
        if FileManager.default.fileExists(atPath: archive.url.path) {
            do {
                try PairedDevicesFileLock.withExclusiveLock(for: archive.url) {
                    var current = try loadDevicesUnlocked()
                    if let index = current.firstIndex(where: { $0.id == id }),
                        Date().timeIntervalSince(current[index].lastSeenAt) > 60
                    {
                        current[index].lastSeenAt = Date()
                        try writeDevicesUnlocked(current)
                        updated = true
                    }
                    devices = current
                }
                lastError = nil
            } catch {
                recordPersistenceError(error, action: "update last-seen time for")
            }
        } else {
            devices = []
        }
        if updated || becameReachable {
            onChange?()
        }
    }

    @discardableResult
    private func reloadDevices() -> Bool {
        guard FileManager.default.fileExists(atPath: archive.url.path) else {
            devices = []
            return true
        }
        do {
            devices = try loadDevicesUnlocked()
            return true
        } catch {
            recordPersistenceError(error, action: "reload")
            return false
        }
    }

    private func loadDevicesUnlocked() throws -> [LinkedDevice] {
        guard FileManager.default.fileExists(atPath: archive.url.path) else {
            return []
        }
        let data = try Data(contentsOf: archive.url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([LinkedDevice].self, from: data)
    }

    private func writeDevicesUnlocked(_ updated: [LinkedDevice]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(updated)
        guard let data = SecretRedactor.redactStrings(inJSON: encoded) else {
            throw CocoaError(
                .fileWriteUnknown,
                userInfo: [NSLocalizedDescriptionKey: "Failed to redact paired devices archive."]
            )
        }
        try FileManager.default.createDirectory(
            at: archive.url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: archive.url, options: .atomic)
    }

    private func recordPersistenceError(_ error: Error, action: String) {
        lastError = error
        Self.logger.error(
            "Device Link failed to \(action, privacy: .public) paired devices: \(error.localizedDescription, privacy: .public)"
        )
    }

    /// Dead or unreachable links are worth one redial; errors the peer
    /// reported are not.
    private static func isTransportFailure(_ error: Error) -> Bool {
        if error is DecodingError || error is CancellationError || error is PeerSyncError { return false }
        guard let linkError = error as? DeviceLinkError else { return true }
        switch linkError {
        case .transportClosed, .peerRevoked, .timeout, .notResponding, .invalidFrame: return true
        default: return false
        }
    }

    // MARK: - Actions - Identity

    /// This device's Device Link identity, shared with `ohmd` via Keychain.
    /// Ephemeral fallback identities are never cached so a later call can
    /// recover the real Keychain identity once Keychain becomes accessible.
    func identity() async -> DeviceIdentity {
        if let cachedIdentity { return cachedIdentity }
        // An isolated launch is a device of its own, and leaves the Keychain alone.
        let launch = BrowserLaunchEnvironment.current
        if launch.requiresIsolation {
            let isolated = DeviceIdentity(
                name: launch.persistentIsolationID ?? ProductIdentity.name, kind: .macDesktop)
            cachedIdentity = isolated
            return isolated
        }
        let entry: (id: UUID, task: Task<DeviceIdentity, Never>)
        if let existing = identityTask {
            entry = existing
        } else {
            let service = ProductIdentity.bundleIdentifier + ".devicelink"
            entry = (UUID(), Self.loadLocalIdentity(service: service))
            identityTask = entry
        }
        let loaded = await entry.task.value
        if !loaded.isEphemeralFallback {
            cachedIdentity = loaded
        }
        if identityTask?.id == entry.id {
            identityTask = nil
        }
        return loaded
    }
}
