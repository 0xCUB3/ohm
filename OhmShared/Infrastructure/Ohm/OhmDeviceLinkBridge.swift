import Foundation
import Network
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

    struct MagicDNSEndpoint: Equatable, Sendable {
        let host: String
        let port: UInt16
    }

    private struct ExpectedExistingPairing {
        let epoch: UInt64
        let revocationGeneration: UInt64
        let fingerprint: String
        let route: OhmCore.LinkRoute?
    }

    @MainActor
    private final class ScreenSharePin {
        let session: LinkSession
        let requestID: UUID
        var grantID: UUID?
        var takeoverID: UUID?
        var subscriber: UUID?
        var reader: Task<Void, Never>?
        var mediaClient: MediaQUICClient?
        var mediaGeneration = 0
        var onEnded: (@MainActor (TakeoverEndedEvent) -> Void)?
        var client: DeviceLinkClient { DeviceLinkClient(session: session) }

        init(session: LinkSession, requestID: UUID) {
            self.session = session
            self.requestID = requestID
        }

        func detach() async {
            mediaGeneration &+= 1
            mediaClient?.close()
            mediaClient = nil
            onEnded = nil
            reader?.cancel()
            reader = nil
            if let subscriber {
                self.subscriber = nil
                await session.removeSubscriber(id: subscriber)
            }
        }
    }

    private struct Link {
        let session: LinkSession
        let route: LinkRouteKind
    }

    enum Failure: LocalizedError {
        case unreadableInvite
        case addressWithoutInvite
        case spentInvite
        case unknownDevice
        case ownDevice
        case staysOnItsMac
        case mediaEndpointUnavailable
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
            case .unknownDevice: String(localized: "That device is no longer linked.")
            case .ownDevice: String(localized: "This is the same device. Open this invite on another device.")
            case .staysOnItsMac: String(localized: "Accounts, keys and paths stay on the Mac they belong to.")
            case .mediaEndpointUnavailable:
                String(localized: "Couldn’t determine the host address for the live video stream.")
            case .outOfReach(let mac):
                String(
                    localized:
                        "Can’t reach “\(mac)”. On that Mac, open Ohm Settings > Devices and turn on Let other devices connect. Both devices need to be on the same Wi-Fi."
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
    /// Whether this device is linked with any, read without making anything.
    static var hasDevices: Bool {
        guard let data = try? Data(contentsOf: archive.url) else { return false }
        return (try? DeviceLinkCodec.iso8601Decoder.decode([LinkedDevice].self, from: data))?.isEmpty == false
    }
    private static let connectTimeout: Duration = .seconds(6)
    /// A device that took the connection answers at once, unless its Ohm is held up.
    private static let handshakeTimeout: Duration = .seconds(4)
    /// How long a link that may have died in its sleep gets to answer. Dialing again takes no longer.
    private static let wakeTimeout: Duration = .seconds(1)
    private static let presenceInterval: Duration = .seconds(60)
    /// How long before a peer's `lastSeenAt` timestamp is rewritten to disk (`paired.json`),
    /// avoiding 60-second `flock` + fsync + `ohmd` fs-event cascades while idle.
    private static let lastSeenPersistInterval: TimeInterval = 15 * 60
    /// A Mac at full load takes a while to answer, and is there all the same.
    private static let presenceTimeout: Duration = .seconds(10)
    private static let tailscaleWarmThrottle: Duration = .seconds(5)
    private static let tailscaleWarmDuration: Duration = .seconds(3)
    nonisolated private static let tailscaleWarmQueue = DispatchQueue(
        label: "app.ohm.devicelink.tailscale-warm", qos: .utility)
    nonisolated private static let logger = Logger(subsystem: "app.ohm.browser", category: "DeviceLink")

    // MARK: - Variables

    weak var ask: AskSessionStore?
    weak var localMemory: OhmLocalMemoryBackend?
    weak var localMemoryStore: MemorySessionStore?
    var localPresence: (() -> (awake: Bool, unlocked: Bool, foreground: Bool, idle: TimeInterval))?
    var receiveNotification: ((AgentRun) async -> Bool)?
    var dismissNotification: ((AgentRun) async -> Void)?
    var notificationPeers: (() -> [AgentNotificationRouter.Device])?
    var notifyPeer: ((AgentRun, UUID) async -> Bool)?
    var dismissPeers: ((AgentRun) async -> Void)?
    private var presenceSequence: UInt64 = 0
    private var reporting: [UUID: LinkSession] = [:]
    var screenSharingChanged: ((UUID, Bool) -> Void)?
    var screenControlChanged: ((UUID, Bool) -> Void)?
    private var screenShares: [UUID: ScreenSharePin] = [:]
    private var takeoverMediaClients: [UUID: MediaQUICClient] = [:]
    private var legacyViews: [UUID: UUID] = [:]
    private struct SentPresence: Equatable {
        let awake: Bool
        let unlocked: Bool
        let foreground: Bool
        let viewed: Set<UUID>
    }
    private var sentPresence: [UUID: SentPresence] = [:]

    /// Called after the paired devices change.
    var onChange: (() -> Void)?
    /// Called once a device was linked, from either side.
    var onLink: (() -> Void)?
    /// Where other devices can reach this one, on a Mac that takes connections.
    var ownRoutes: (() async -> [OhmCore.LinkRoute])?
    /// The tabs a prompt names as a linked Mac may use them, on a Mac that can serve them.
    var attachedTabs: ((BrowserAskPageContext) async -> [RemoteChatAttachedTab])?

    private let archive: OhmLocalArchive<[LinkedDevice]>
    private var devicesStamp: PairedArchiveStamp?
    private lazy var devices: [LinkedDevice] = {
        devicesStamp = PairedArchiveStamp.read(path: archive.url.path)
        return (try? loadDevicesUnlocked()) ?? []
    }()
    private var isScreenAsleep = false
    private var sleepObserverTeardown: (@MainActor () -> Void)?
    private var hasInstalledSleepObservers = false
    private(set) var lastError: Error?
    private var reachable: Set<UUID> = []
    private var unreachable: Set<UUID> = []
    private var links: [UUID: Link] = [:]
    /// The links that may have died while the app was suspended, which iOS tells nobody of.
    private var doubted: Set<UUID> = []
    private var dials: [UUID: (id: UUID, task: Task<Link, Error>)] = [:]
    private var dialGenerations: [UUID: UInt64] = [:]
    private var revocationGenerations: [UUID: UInt64] = [:]
    private var tailscaleWarmTimes: [String: ContinuousClock.Instant] = [:]
    private var tailscaleWarmConnections: [UUID: (connection: NWConnection, cancelTask: Task<Void, Never>)] = [:]
    private var closeEpoch: UInt64 = 0
    private var lanTransport: (any LinkTransport)?
    private lazy var directTransport = DirectURLLinkTransport()
    private var candidates: [String: LinkCandidate] = [:]
    private var cachedIdentity: DeviceIdentity?
    private var identityTask: (id: UUID, task: Task<DeviceIdentity, Never>)?
    private(set) var syncEngine: PeerSyncEngine?

    // MARK: - Initializers

    init(
        archive: OhmLocalArchive<[LinkedDevice]> = OhmDeviceLinkBridge.archive,
        lanTransport: (any LinkTransport)? = nil
    ) {
        self.archive = archive
        self.lanTransport = lanTransport
    }

    var pairedDevices: [BrowserLinkedDevice] {
        reloadDevices()
        let selfID = cachedIdentity?.deviceID
        let selfFingerprint = cachedIdentity?.fingerprint
        return devices.compactMap { device in
            if let selfID, device.id == selfID { return nil }
            if let selfFingerprint, device.publicKeyFingerprint == selfFingerprint { return nil }
            return BrowserLinkedDevice(
                id: device.id, name: device.name, symbol: device.kind.symbolName, isMac: device.kind.isMac,
                access: device.grantedScope >= .approve ? .askAndTabs : .tabsOnly,
                allowsRemoteTakeover: device.allowsRemoteTakeover, allowsScreenSharing: device.allowsScreenSharing,
                allowsScreenControl: device.allowsScreenControl,
                pairedAt: device.pairedAt,
                lastSeenAt: device.lastSeenAt, isReachable: !unreachable.contains(device.id),
                isConnected: reachable.contains(device.id))
        }
    }

    // MARK: - Actions - Paired Devices

    /// The paired device whose key has `fingerprint`, as the host asks of a
    /// device that connects. Fails closed (returns `nil`) if the paired archive
    /// cannot be reloaded so stale cached state never authorizes a peer.
    func device(fingerprint: String) -> LinkedDevice? {
        reloadDevices() ? devices.first { $0.publicKeyFingerprint == fingerprint } : nil
    }

    /// Keeps `device`, replacing one with its ID or key.
    func remember(_ device: LinkedDevice) {
        let saved = mutatePairedDevices(action: "save") { current in
            current.removeAll { $0.id == device.id || $0.publicKeyFingerprint == device.publicKeyFingerprint }
            current.insert(device, at: 0)
            return true
        }
        if saved { onChange?() }
    }

    /// Synchronously removes device `id` from paired state and disk, cancelling
    /// pending dials and returning whether removal persisted along with the detached
    /// link-close task. Leaves in-memory state intact if disk persistence fails.
    @discardableResult
    func detach(_ id: UUID) -> (persisted: Bool, closing: Task<Void, Never>?) {
        if FileManager.default.fileExists(atPath: archive.url.path) {
            guard
                mutatePairedDevices(
                    action: "remove",
                    {
                        $0.removeAll { $0.id == id }
                        return true
                    })
            else {
                return (persisted: false, closing: nil)
            }
        } else {
            devices.removeAll { $0.id == id }
            lastError = nil
        }
        reporting[id] = nil
        legacyViews[id] = nil
        sentPresence[id] = nil
        if screenShares[id]?.reader == nil { screenShares[id] = nil }
        revocationGenerations[id, default: 0] &+= 1
        dialGenerations[id, default: 0] &+= 1
        reachable.remove(id)
        unreachable.remove(id)
        onChange?()
        dials.removeValue(forKey: id)?.task.cancel()
        guard let link = links.removeValue(forKey: id) else { return (persisted: true, closing: nil) }
        return (persisted: true, closing: Task { await link.session.close() })
    }

    @discardableResult
    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) -> Bool {
        let saved = updateDevice(id, action: "update access for") { device in
            device.grantedScope = Self.scope(for: access)
            if access == .tabsOnly {
                device.allowsRemoteTakeover = false
                device.allowsScreenSharing = false
                device.allowsScreenControl = false
            }
        }
        if saved && access == .tabsOnly {
            screenSharingChanged?(id, false)
            screenControlChanged?(id, false)
        }
        return saved
    }

    @discardableResult
    func setRemoteTakeover(_ allowed: Bool, for id: UUID) -> Bool {
        updateDevice(id, action: "update remote Live Page permission for") { device in
            device.allowsRemoteTakeover = allowed && device.grantedScope >= .approve
        }
    }

    @discardableResult
    func setAllowsScreenSharing(_ allowed: Bool, for peerID: UUID) -> Bool {
        let saved = updateDevice(peerID, action: "update screen sharing permission for") { device in
            device.allowsScreenSharing = allowed && device.grantedScope >= .approve
            if !device.allowsScreenSharing { device.allowsScreenControl = false }
        }
        if saved {
            let current = devices.first { $0.id == peerID }
            screenSharingChanged?(peerID, current?.allowsScreenSharing == true)
            if current?.allowsScreenControl != true { screenControlChanged?(peerID, false) }
        }
        return saved
    }

    @discardableResult
    func setAllowsScreenControl(_ allowed: Bool, for peerID: UUID) -> Bool {
        let saved = updateDevice(peerID, action: "update remote control permission for") { device in
            device.allowsScreenControl = allowed && device.grantedScope >= .approve && device.allowsScreenSharing
        }
        if saved {
            screenControlChanged?(peerID, devices.first { $0.id == peerID }?.allowsScreenControl == true)
        }
        return saved
    }

    static func scope(for access: BrowserDeviceLinkAccess) -> DeviceLinkScope {
        access == .askAndTabs ? .approve : .tabsOnly
    }

    private func updateDevice(_ id: UUID, action: String, _ transform: (inout LinkedDevice) -> Void) -> Bool {
        var updated = false
        let succeeded = mutatePairedDevices(action: action, requireFile: true) { current in
            guard let index = current.firstIndex(where: { $0.id == id }) else { return false }
            transform(&current[index])
            updated = true
            return true
        }
        if succeeded && updated { onChange?() }
        return succeeded && updated
    }

    private func requireDevice(_ id: UUID) throws -> LinkedDevice {
        reloadDevices()
        guard let device = devices.first(where: { $0.id == id }) else { throw Failure.unknownDevice }
        return device
    }

    private func connectedLink(for id: UUID) async -> Link? {
        reloadDevices()
        guard let device = devices.first(where: { $0.id == id }) else { return nil }
        return try? await connect(device)
    }

    // MARK: - Actions - Tailscale On Demand

    /// Unique MagicDNS `*.ts.net` endpoints from paired Macs' `tailscaleTCP` routes, lowercased with trailing dots trimmed.
    static func magicDNSHosts(of devices: [LinkedDevice]) -> [MagicDNSEndpoint] {
        var seen = Set<String>()
        var endpoints: [MagicDNSEndpoint] = []
        for device in devices where device.kind.isMac {
            for route in device.routes where route.kind == .tailscaleTCP {
                var host = route.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                while host.hasSuffix(".") { host.removeLast() }
                guard host.hasSuffix(".ts.net"),
                    host.count > ".ts.net".count,
                    !host.hasPrefix("."),
                    !host.contains(".."),
                    !host.contains("/"),
                    !host.contains(":"),
                    !host.contains(where: \.isWhitespace),
                    seen.insert(host).inserted
                else { continue }
                let port =
                    route.port.flatMap { (1...Int(UInt16.max)).contains($0) ? UInt16($0) : nil }
                    ?? LANLinkTransport.defaultPort
                endpoints.append(MagicDNSEndpoint(host: host, port: port))
            }
        }
        return endpoints
    }

    /// Starts one short-lived `NWConnection` per MagicDNS tailnet (`*.ts.net`) from paired Macs so iOS VPN On Demand
    /// sees a matching connection even when Bonjour answers first on the local network.
    func warmTailscaleOnDemand(now: ContinuousClock.Instant = .now) {
        guard !BrowserLaunchEnvironment.current.requiresIsolation else { return }
        reloadDevices()
        let selfID = cachedIdentity?.deviceID
        let selfFingerprint = cachedIdentity?.fingerprint
        let macs = devices.filter { device in
            guard device.kind.isMac else { return false }
            if let selfID, device.id == selfID { return false }
            if let selfFingerprint, device.publicKeyFingerprint == selfFingerprint { return false }
            return true
        }
        var warmedTailnets = Set<String>()
        for target in Self.magicDNSHosts(of: macs) {
            let tailnetKey = Self.tailnetKey(for: target.host)
            guard warmedTailnets.insert(tailnetKey).inserted else { continue }
            if let last = tailscaleWarmTimes[tailnetKey], now - last < Self.tailscaleWarmThrottle { continue }
            tailscaleWarmTimes[tailnetKey] = now
            guard let port = NWEndpoint.Port(rawValue: target.port) else { continue }
            let probeID = UUID()
            let connection = NWConnection(
                to: .hostPort(host: .name(target.host, nil), port: port), using: .tcp)
            let cancelTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.tailscaleWarmDuration)
                self?.finishTailscaleWarmProbe(probeID)
            }
            tailscaleWarmConnections[probeID] = (connection, cancelTask)
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready, .failed, .cancelled:
                    Task { @MainActor [weak self] in self?.finishTailscaleWarmProbe(probeID) }
                default:
                    break
                }
            }
            connection.start(queue: Self.tailscaleWarmQueue)
        }
    }

    /// Clears the short per-tailnet warm throttle so the next foreground return triggers On Demand immediately.
    func resetTailscaleWarmThrottle() {
        tailscaleWarmTimes.removeAll()
    }

    static func tailnetKey(for host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count >= 4 else { return host }
        return labels.suffix(3).joined(separator: ".")
    }

    private func finishTailscaleWarmProbe(_ id: UUID) {
        guard let entry = tailscaleWarmConnections.removeValue(forKey: id) else { return }
        entry.cancelTask.cancel()
        entry.connection.stateUpdateHandler = nil
        entry.connection.cancel()
    }

    private func cancelTailscaleWarmProbes() {
        let warmProbes = tailscaleWarmConnections
        tailscaleWarmConnections.removeAll()
        for entry in warmProbes.values {
            entry.cancelTask.cancel()
            entry.connection.stateUpdateHandler = nil
            entry.connection.cancel()
        }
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
        guard reloadDevices(), let d = devices.first(where: { $0.id == answer.deviceID }), d.grantedScope >= .approve
        else { return false }
        return DeviceIdentity.verify(
            signature: answer.signature, over: answer.signedWords, publicKeyData: d.publicKeyData)
    }

    // MARK: - Actions - Linking

    /// Returns the displayable host name encoded in an unexpired invite URL, if readable.
    static func inviteHostName(from url: URL, now: Date = Date()) -> String? {
        guard let invite = DeviceInvitePayload.fromUniversalURL(url), !invite.isExpired(now: now) else { return nil }
        let name = AuthenticatedPeer.displayName(invite.hostName)
        return name.isEmpty ? nil : name
    }

    /// Pairs with the Mac an invite link, QR payload or address names.
    func link(using input: String) async throws -> BrowserLinkedDevice {
        switch UniversalLinkInputParser.parse(input) {
        case .invite(let invite)?:
            guard !invite.isExpired() else { throw DeviceLinkError.pairingExpired }
            let local = await identity()
            guard invite.hostID != local.deviceID && invite.fingerprint != local.fingerprint else {
                throw Failure.ownDevice
            }
            let device = LinkedDevice(
                id: invite.hostID, name: invite.hostName, kind: invite.hostKind,
                publicKeyFingerprint: invite.fingerprint,
                publicKeyData: Data(base64Encoded: invite.publicKeyBase64) ?? Data(),
                grantedScope: .approve, routes: invite.allRoutes)
            do { return try await pair(device, preSharedSecret: invite.preSharedSecretData) } catch
                where Self.wasRefused(error)
            { throw Failure.spentInvite }
        case .directRoute(let route)?: return try await reconnectPairedMac(via: route)
        case nil: throw Failure.unreadableInvite
        }
    }

    /// The transport route currently carrying `id`'s open link, if connected.
    func activeRouteKind(for id: UUID) -> LinkRouteKind? { links[id]?.route }

    // MARK: - Actions - Syncing

    /// Has linked devices sync with the session `core` keeps, each while it is
    /// linked and `isSyncing` says so. `onHear` is told whether a device that asks this one has sync on.
    func attachSync(
        core: OhmKernel, isSyncing: @escaping @MainActor () -> Bool,
        onHear: @escaping @MainActor (_ id: UUID, _ isOn: Bool) -> Void
    ) {
        @Sendable func reading<A: Sendable>(_ body: @escaping @Sendable (OhmKernel) async throws -> A) async throws -> A
        {
            try await Task.detached(priority: .utility) { try await body(core) }.value
        }
        syncEngine = PeerSyncEngine(
            journal: PeerSyncJournal(
                manifest: {
                    try await reading { core in
                        await core.settleSync()
                        let m = try core.query(SyncJournalManifest())
                        return PeerSyncManifest(
                            entries: m.entries.map {
                                PeerSyncManifestEntry(
                                    kind: $0.record.kind.name, id: $0.record.id, spaceID: $0.spaceID,
                                    clock: $0.version.clock, deviceID: $0.version.deviceID, isTombstone: $0.isTombstone)
                            },
                            takes: Set(m.takes.map(\.name)))
                    }
                },
                records: { keys in
                    let refs = keys.compactMap { k in
                        SyncRecordKind.named(k.kind).map { SyncRecordReference(kind: $0, id: k.id) }
                    }
                    return try await reading {
                        try $0.query(RecordsToUpload(records: refs)).records.map(Self.wireRecord(from:))
                    }
                },
                merge: { incoming in
                    let records = incoming.compactMap(Self.coreRecord(from:))
                    guard !records.isEmpty else { return 0 }
                    return try await reading {
                        let left = try $0.deliver(MergePeerSyncRecords(records: records)).compactMap(
                            \.syncRecordsSkipped)
                        return records.count - left.reduce(0) { $0 + $1.unreadable + $1.fromNewerBuild }
                    }
                },
                allows: { [weak self] id in
                    await MainActor.run {
                        guard isSyncing(), let self, self.reloadDevices() else { return false }
                        return self.devices.contains { $0.id == id }
                    }
                },
                hears: { id, isOn in await MainActor.run { onHear(id, isOn) } }))
    }

    /// Exchanges records with paired device `id` over its link.
    func exchange(with id: UUID) async throws {
        guard let syncEngine else { throw PeerSyncError.syncOff }
        try await call(id, retryOnTransportError: true) { try await syncEngine.exchange(with: id, over: $0) }
    }

    /// Tells every device this one has a link open with that sync is off here.
    func tellSyncStopped() {
        for link in links.values { Task { try? await DeviceLinkClient(session: link.session).stopSync() } }
    }

    /// The link with paired device `id`, dialed when none is open.
    func link(with id: UUID) async throws -> LinkSession { try await connect(try requireDevice(id)).session }

    /// Lets go of the link with paired device `id` when nothing answers on it
    /// any more, as after a sleep, so the next call dials anew.
    func checkLink(with id: UUID) async {
        guard let link = links[id], await !link.session.answersPing() else { return }
        await drop(id, link)
    }

    private nonisolated static func wireRecord(from r: SyncRecord) -> PeerSyncRecord {
        PeerSyncRecord(
            kind: r.kind.name, id: r.id, spaceID: r.spaceID, clock: r.version.clock,
            deviceID: r.version.deviceID, schema: r.schema, body: r.body, isTombstone: r.isTombstone)
    }

    private nonisolated static func coreRecord(from w: PeerSyncRecord) -> SyncRecord? {
        guard let kind = SyncRecordKind.named(w.kind) else { return nil }
        return SyncRecord(
            kind: kind, id: w.id, spaceID: w.spaceID, version: SyncVersion(clock: w.clock, deviceID: w.deviceID),
            schema: w.schema, body: w.body, isTombstone: w.isTombstone)
    }

    /// Links with nearby Mac `id` once the person confirmed one number on both
    /// screens. `compare` shows the number, with what to call when it is confirmed here.
    func link(
        nearby id: String, compare: (_ number: String, _ confirm: @escaping @Sendable () async -> Void) -> Void
    ) async throws -> BrowserLinkedDevice {
        guard let mac = candidates[id] else { throw Failure.unknownDevice }
        let device = LinkedDevice(
            name: mac.name, kind: mac.kind, publicKeyFingerprint: "", grantedScope: .approve, routes: [mac.route])
        let established: DeviceLinkRouteDialer.EstablishedLink
        do { established = try await establish(device, preSharedSecret: nil, asksToLink: true) } catch {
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
                guard let identity = await self?.identity() else { return continuation.finish() }
                for await list in BonjourLinkDiscovery(identity: identity).candidates() {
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

    /// Reconnects an already-paired Mac at an own-network route (such as a Tailscale hostname or IP)
    /// without needing a fresh pairing invite. Strictly pins against existing paired fingerprints so an
    /// unpaired device is never accepted without an invite secret, and re-checks both the per-device
    /// revocation generation and current paired record before committing `keep()`.
    private func reconnectPairedMac(via route: OhmCore.LinkRoute) async throws -> BrowserLinkedDevice {
        guard reloadDevices() else { throw Failure.addressWithoutInvite }
        let knownMacs = devices.filter { $0.kind.isMac && !$0.publicKeyFingerprint.isEmpty }
        guard route.staysInOwnNetworks, !knownMacs.isEmpty else { throw Failure.addressWithoutInvite }
        let startRevocationGenerations = Dictionary(
            uniqueKeysWithValues: knownMacs.map { ($0.id, revocationGenerations[$0.id, default: 0]) })
        let epoch = closeEpoch
        let probe = LinkedDevice(
            name: route.endpoint, kind: .macDesktop, publicKeyFingerprint: "", grantedScope: .approve, routes: [route])
        let established: DeviceLinkRouteDialer.EstablishedLink
        do {
            established = try await establish(probe, preSharedSecret: nil, asksToLink: false)
        } catch {
            try Task.checkCancellation()
            throw Failure.addressWithoutInvite
        }
        let peer = await established.channel.peer
        guard let startRevocationGeneration = startRevocationGenerations[peer.deviceID],
            let pinnedMatch = knownMacs.first(where: {
                $0.id == peer.deviceID && $0.publicKeyFingerprint == peer.fingerprint
            }),
            let current = currentPairedForReconnect(
                id: peer.deviceID, fingerprint: peer.fingerprint,
                expected: ExpectedExistingPairing(
                    epoch: epoch, revocationGeneration: startRevocationGeneration,
                    fingerprint: pinnedMatch.publicKeyFingerprint, route: route))
        else {
            await established.channel.close()
            throw Failure.addressWithoutInvite
        }
        let updated = LinkedDevice(
            id: current.id, name: current.name, kind: current.kind,
            publicKeyFingerprint: current.publicKeyFingerprint, publicKeyData: current.publicKeyData,
            grantedScope: current.grantedScope, allowsRemoteTakeover: current.allowsRemoteTakeover,
            allowsScreenSharing: current.allowsScreenSharing, allowsScreenControl: current.allowsScreenControl,
            routes: current.routes.contains(route) ? current.routes : current.routes + [route],
            pairedAt: current.pairedAt, lastSeenAt: Date())
        let expected = ExpectedExistingPairing(
            epoch: epoch, revocationGeneration: startRevocationGeneration,
            fingerprint: current.publicKeyFingerprint, route: route)
        return try await keep(updated, over: await open(established), expectedExisting: expected)
    }

    private func currentPairedForReconnect(
        id: UUID, fingerprint: String, expected: ExpectedExistingPairing
    ) -> LinkedDevice? {
        guard closeEpoch == expected.epoch,
            revocationGenerations[id, default: 0] == expected.revocationGeneration,
            fingerprint == expected.fingerprint,
            reloadDevices()
        else { return nil }
        return devices.first { $0.id == id && $0.publicKeyFingerprint == expected.fingerprint && $0.kind.isMac }
    }

    private func ensureEpoch(_ epoch: UInt64, closing session: LinkSession) async throws {
        guard closeEpoch == epoch else {
            await session.close()
            throw CancellationError()
        }
    }

    private func pair(_ device: LinkedDevice, preSharedSecret: Data?) async throws -> BrowserLinkedDevice {
        let epoch = closeEpoch
        let link = try await dial(device, preSharedSecret: preSharedSecret)
        try await ensureEpoch(epoch, closing: link.session)
        return try await keep(device, over: link)
    }

    /// Keeps the device `link` reached, with what `device` says of its access and routes.
    private func keep(
        _ device: LinkedDevice, over link: Link, expectedExisting: ExpectedExistingPairing? = nil
    ) async throws -> BrowserLinkedDevice {
        let epoch = expectedExisting?.epoch ?? closeEpoch
        let peer = await link.session.channel.peer
        let local = await identity()
        guard peer.deviceID != local.deviceID && peer.fingerprint != local.fingerprint else {
            await link.session.close()
            throw Failure.ownDevice
        }
        try await ensureEpoch(epoch, closing: link.session)
        let paired: LinkedDevice
        if let expectedExisting {
            guard
                let current = currentPairedForReconnect(
                    id: peer.deviceID, fingerprint: peer.fingerprint, expected: expectedExisting)
            else {
                await link.session.close()
                throw Failure.unknownDevice
            }
            var mergedRoutes = current.routes
            if let route = expectedExisting.route, !mergedRoutes.contains(route) { mergedRoutes.append(route) }
            paired = LinkedDevice(
                id: current.id, name: current.name, kind: current.kind,
                publicKeyFingerprint: current.publicKeyFingerprint, publicKeyData: current.publicKeyData,
                grantedScope: current.grantedScope, allowsRemoteTakeover: current.allowsRemoteTakeover,
                allowsScreenSharing: current.allowsScreenSharing, allowsScreenControl: current.allowsScreenControl,
                routes: mergedRoutes, pairedAt: current.pairedAt, lastSeenAt: Date())
        } else {
            paired = LinkedDevice(
                id: peer.deviceID, name: peer.displayName, kind: peer.kind, publicKeyFingerprint: peer.fingerprint,
                publicKeyData: peer.publicKeyData, grantedScope: device.grantedScope, routes: device.routes)
        }
        // Install the freshly paired link before `remember(paired)` notifies
        // observers so sync subscribers reuse this live session instead of starting a competing
        // dial that displaces it on the host.
        dialGenerations[paired.id, default: 0] &+= 1
        dials.removeValue(forKey: paired.id)?.task.cancel()
        let displaced = links.updateValue(link, forKey: paired.id)
        reachable.insert(paired.id)
        unreachable.remove(paired.id)
        if let expectedExisting {
            var committed = false
            let saved = mutatePairedDevices(action: "save", requireFile: true) { current in
                guard
                    let index = current.firstIndex(where: {
                        $0.id == paired.id && $0.publicKeyFingerprint == expectedExisting.fingerprint && $0.kind.isMac
                    })
                else { return false }
                var merged = current[index]
                if let route = expectedExisting.route, !merged.routes.contains(route) { merged.routes.append(route) }
                merged.lastSeenAt = Date()
                current[index] = merged
                committed = true
                return true
            }
            guard saved && committed else {
                _ = attachIfCurrent(paired.id, link)
                reachable.remove(paired.id)
                await link.session.close()
                await displaced?.session.close()
                throw lastError ?? Failure.unknownDevice
            }
            onChange?()
        } else {
            remember(paired)
            if let lastError {
                _ = attachIfCurrent(paired.id, link)
                reachable.remove(paired.id)
                await link.session.close()
                await displaced?.session.close()
                throw lastError
            }
        }
        await displaced?.session.close()
        if paired.kind.isMac { exchangeRoutes(with: paired.id, over: link.session) }
        onLink?()
        guard let shown = pairedDevices.first(where: { $0.id == paired.id }) else { throw Failure.unknownDevice }
        return shown
    }

    // MARK: - Actions - Calls

    func tabs(on id: UUID) async throws -> [BrowserRemoteTab] {
        try await call(id, retryOnTransportError: true) { try await $0.listShareableTabs() }.map {
            BrowserRemoteTab(
                id: $0.id, title: $0.title, address: $0.urlString, spaceName: $0.spaceName, isActive: $0.isActive)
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

    func updateProviderSettings(
        on id: UUID, patch: RemoteProviderSettingsPatch
    ) async throws -> RemoteProviderSettingsSnapshot {
        // The one way a setting reaches another Mac, so no key, account or path can take it.
        guard patch.localOnlyRemoteFields.isEmpty else { throw Failure.staysOnItsMac }
        return try await call(id) { try await $0.updateProviderSettings(patch) }
    }

    /// Whether `error` is the other Mac saying no, rather than not answering.
    static func wasRefused(_ error: Error) -> Bool {
        switch error as? DeviceLinkError {
        case .handshakeFailed, .requestFailed: true
        default: false
        }
    }

    func requestAskAccess(on id: UUID) async throws -> RemoteAccessUpgradeResponse {
        try await call(id, retryOnTransportError: true) { try await $0.requestAskAccess() }
    }

    // MARK: - Actions - Screen Sharing

    func screenShareStatus(on peerID: UUID) async throws -> ScreenShareStatusResponse {
        let session = try await link(with: peerID)
        return try await DeviceLinkClient(session: session).screenShareStatus()
    }

    func requestScreenShare(on peerID: UUID, mode: ScreenShareMode) async throws -> ScreenShareRequestResponse {
        let request = ScreenShareRequest(mode: mode)
        if let previous = screenShares[peerID] {
            await cancelScreenShare(on: peerID, requestID: previous.requestID, grantID: previous.grantID)
        }
        let session = try await link(with: peerID)
        try Task.checkCancellation()
        guard screenShares[peerID] == nil else { throw ScreenShareAvailability.busy }
        let pin = ScreenSharePin(session: session, requestID: request.requestID)
        screenShares[peerID] = pin
        do {
            let response = try await pin.client.requestScreenShare(request)
            guard screenShares[peerID] === pin, response.requestID == pin.requestID else { throw CancellationError() }
            try Task.checkCancellation()
            pin.grantID = response.grantID
            if response.grantID == nil { screenShares[peerID] = nil }
            return response
        } catch {
            if screenShares[peerID] === pin { screenShares[peerID] = nil }
            Task { try? await pin.client.cancelScreenShare(.init(requestID: pin.requestID, grantID: nil)) }
            throw error
        }
    }

    func screenShareSources(on peerID: UUID, grantID: UUID) async throws -> ScreenShareSourcesResponse {
        let pin = try screenSharePin(peerID, grantID: grantID)
        let result = try await pin.client.screenShareSources(grantID: grantID)
        guard screenShares[peerID] === pin else { throw CancellationError() }
        return result
    }

    func openScreenShare(
        on peerID: UUID, request: ScreenShareOpenRequest,
        onMediaFrame: (@Sendable (MediaFrame) -> Void)? = nil,
        onEnded: @escaping @MainActor (TakeoverEndedEvent) -> Void
    ) async throws -> ScreenShareOpenResponse {
        let pin = try screenSharePin(peerID, grantID: request.grantID)
        guard pin.subscriber == nil else { throw ScreenShareAvailability.busy }
        let subscriber = UUID()
        pin.subscriber = subscriber
        // Subscribe before open, since an idle desktop may produce just one frame.
        let stream = await pin.session.subscribeEvents(
            capability: ScreenShareWire.capabilityID, sessionID: nil, subscriberID: subscriber)
        do {
            let response = try await pin.client.openScreenShare(request)
            guard screenShares[peerID] === pin else { throw CancellationError() }
            try Task.checkCancellation()
            let id = response.takeoverID
            pin.takeoverID = id
            pin.onEnded = onEnded
            if let offer = response.media, let onMediaFrame {
                guard let host = pin.session.remoteHost, !host.isEmpty else {
                    Task { try? await pin.client.stopScreenShare(takeoverID: id) }
                    throw Failure.mediaEndpointUnavailable
                }
                pin.mediaClient?.close()
                pin.mediaGeneration &+= 1
                let mediaGen = pin.mediaGeneration
                pin.mediaClient = makeScreenShareMediaClient(
                    host: host, offer: offer, peerID: peerID, pin: pin, takeoverID: id, mediaGeneration: mediaGen,
                    onMediaFrame: onMediaFrame)
            }
            pin.reader = Task { [weak self, weak pin] in
                var end = TakeoverEndedEvent(takeoverID: id, reason: .disconnected)
                events: for await event in stream {
                    guard !Task.isCancelled, let pin, self?.screenShares[peerID] === pin else { break }
                    guard event.sessionID == id, let decoded = ScreenShareWire.decode(event) else { continue }
                    switch decoded {
                    case .ended(let ended):
                        end = ended
                        break events
                    case .preview:
                        break
                    }
                }
                guard let pin, self?.screenShares[peerID] === pin else { return }
                let callback = pin.onEnded
                pin.mediaGeneration &+= 1
                pin.mediaClient?.close()
                pin.mediaClient = nil
                pin.onEnded = nil
                self?.screenShares[peerID] = nil
                callback?(end)
                if let subscriber = pin.subscriber {
                    pin.subscriber = nil
                    await pin.session.removeSubscriber(id: subscriber)
                }
            }
            return response
        } catch {
            pin.mediaClient?.close()
            pin.mediaClient = nil
            pin.subscriber = nil
            await pin.session.removeSubscriber(id: subscriber)
            if error is CancellationError || !(error is ScreenShareAvailability) {
                Task { await self.cancelScreenShare(on: peerID, requestID: pin.requestID, grantID: request.grantID) }
            }
            throw error
        }
    }

    func switchScreenShare(
        on peerID: UUID, request: ScreenShareSwitchRequest,
        onMediaFrame: (@Sendable (MediaFrame) -> Void)? = nil
    ) async throws -> ScreenShareOpenResponse {
        let pin = try screenSharePin(peerID, grantID: request.grantID, takeoverID: request.takeoverID)
        let previousGeneration = pin.mediaGeneration
        let nextGeneration: Int?
        if request.relinquishControl != true {
            pin.mediaGeneration &+= 1
            nextGeneration = pin.mediaGeneration
        } else {
            nextGeneration = nil
        }
        let response: ScreenShareOpenResponse
        do {
            response = try await pin.client.switchScreenShare(request)
        } catch {
            if let nextGeneration, screenShares[peerID] === pin, pin.mediaGeneration == nextGeneration {
                pin.mediaGeneration = previousGeneration
            }
            throw error
        }
        guard screenShares[peerID] === pin, response.takeoverID == pin.takeoverID else { throw CancellationError() }
        if request.relinquishControl != true {
            pin.mediaClient?.close()
            pin.mediaClient = nil
            pin.mediaGeneration &+= 1
            if let offer = response.media, let onMediaFrame {
                guard let host = pin.session.remoteHost, !host.isEmpty else {
                    throw Failure.mediaEndpointUnavailable
                }
                let mediaGen = pin.mediaGeneration
                pin.mediaClient = makeScreenShareMediaClient(
                    host: host, offer: offer, peerID: peerID, pin: pin, takeoverID: response.takeoverID,
                    mediaGeneration: mediaGen, onMediaFrame: onMediaFrame)
            }
        }
        return response
    }

    private func makeScreenShareMediaClient(
        host: String, offer: MediaSessionOffer, peerID: UUID, pin: ScreenSharePin, takeoverID: UUID,
        mediaGeneration: Int, onMediaFrame: @escaping @Sendable (MediaFrame) -> Void
    ) -> MediaQUICClient {
        MediaQUICClient(
            host: host, offer: offer, onFrame: onMediaFrame,
            onDisconnect: { [weak self, weak pin] in
                Task { @MainActor in
                    // Allow an in-flight control end event (such as .hostStopped) to arrive before falling back
                    // to a transport .disconnected error.
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, let pin, self.screenShares[peerID] === pin,
                        pin.takeoverID == takeoverID, pin.mediaGeneration == mediaGeneration
                    else { return }
                    let callback = pin.onEnded
                    pin.mediaGeneration &+= 1
                    pin.mediaClient?.close()
                    pin.mediaClient = nil
                    pin.onEnded = nil
                    pin.reader?.cancel()
                    pin.reader = nil
                    self.screenShares[peerID] = nil
                    if let subscriber = pin.subscriber {
                        pin.subscriber = nil
                        await pin.session.removeSubscriber(id: subscriber)
                    }
                    callback?(TakeoverEndedEvent(takeoverID: takeoverID, reason: .disconnected))
                }
            })
    }

    func updateScreenShare(on peerID: UUID, request: TakeoverUpdateRequest) async throws -> TakeoverUpdateResponse {
        let pin = try screenSharePin(peerID, takeoverID: request.takeoverID)
        return try await pin.client.updateScreenShare(request)
    }

    func stopScreenShare(on peerID: UUID, takeoverID: UUID) async {
        guard let pin = screenShares[peerID], pin.takeoverID == takeoverID else { return }
        screenShares[peerID] = nil
        await pin.detach()
        await Task { try? await pin.client.stopScreenShare(takeoverID: takeoverID) }.value
    }

    func cancelScreenShare(on peerID: UUID, requestID: UUID?, grantID: UUID?) async {
        guard let pin = screenShares[peerID], requestID == nil || requestID == pin.requestID,
            grantID == nil || grantID == pin.grantID
        else { return }
        screenShares[peerID] = nil
        await pin.detach()
        await Task {
            try? await pin.client.cancelScreenShare(.init(requestID: pin.requestID, grantID: pin.grantID))
        }.value
    }

    private func screenSharePin(_ peerID: UUID, grantID: UUID? = nil, takeoverID: UUID? = nil) throws -> ScreenSharePin
    {
        guard let pin = screenShares[peerID], links[peerID]?.session === pin.session,
            grantID == nil || pin.grantID == grantID, takeoverID == nil || pin.takeoverID == takeoverID
        else { throw ScreenShareAvailability.unauthorized }
        return pin
    }

    // MARK: - Actions - Live Page Takeover

    func remoteSurfaces(chatID: UUID, on id: UUID, includePreviews: Bool = true) async throws -> [RemoteAgentSurface] {
        try await call(id, retryOnTransportError: true) {
            try await $0.listRemoteSurfaces(chatID: chatID, includePreviews: includePreviews).surfaces
        }
    }

    func watchPreviews(_ request: PreviewWatchRequest, on id: UUID) async throws -> Bool {
        try await call(id) { try await $0.watchPreviews(request) }
    }

    func subscribePreviewEvents(on id: UUID) async throws -> AsyncStream<PreviewImageEvent> {
        let link = try await connect(try requireDevice(id))
        let rawEvents = await link.session.subscribeEvents(capability: TakeoverWire.capabilityID, sessionID: nil)
        return AsyncStream<PreviewImageEvent>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let task = Task {
                for await wire in rawEvents {
                    guard case .preview(let preview) = TakeoverWire.decode(wire) else { continue }
                    continuation.yield(preview)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func closeRemoteSurface(chatID: UUID, surfaceID: UUID, on id: UUID) async throws -> Bool {
        try await call(id) { try await $0.closeRemoteSurface(chatID: chatID, surfaceID: surfaceID) }
    }

    /// Opens a remote Live Page takeover session on `id` and subscribes to its unicast event stream
    /// on the exact same `LinkSession` before issuing `open`, so the first frame is never missed.
    func openTakeover(
        _ request: TakeoverOpenRequest, on id: UUID,
        onMediaFrame: (@Sendable (MediaFrame) -> Void)? = nil
    ) async throws -> (response: TakeoverOpenResponse, events: AsyncStream<TakeoverStreamEvent>) {
        let link = try await connect(try requireDevice(id))
        let rawEvents = await link.session.subscribeEvents(capability: TakeoverWire.capabilityID, sessionID: nil)
        let response = try await DeviceLinkClient(session: link.session).openTakeover(request)
        seen(id)
        let takeoverID = response.takeoverID
        takeoverMediaClients.removeValue(forKey: id)?.close()
        let mediaHost: String?
        if response.media != nil, onMediaFrame != nil {
            guard let host = link.session.remoteHost, !host.isEmpty else {
                Task {
                    try? await DeviceLinkClient(session: link.session).stopTakeover(
                        TakeoverStopRequest(takeoverID: takeoverID, personDone: false))
                }
                throw Failure.mediaEndpointUnavailable
            }
            mediaHost = host
        } else {
            mediaHost = nil
        }
        let filtered = AsyncStream<TakeoverStreamEvent>(bufferingPolicy: .bufferingNewest(2)) { continuation in
            let mediaClient: MediaQUICClient?
            if let offer = response.media, let host = mediaHost, let onMediaFrame {
                let client = MediaQUICClient(
                    host: host, offer: offer, onFrame: onMediaFrame,
                    onDisconnect: {
                        continuation.yield(.ended(TakeoverEndedEvent(takeoverID: takeoverID, reason: .disconnected)))
                        continuation.finish()
                    })
                takeoverMediaClients[id] = client
                mediaClient = client
            } else {
                mediaClient = nil
            }
            let task = Task {
                for await wire in rawEvents {
                    guard wire.sessionID == takeoverID, let event = TakeoverWire.decode(wire) else { continue }
                    if case .preview = event { continue }
                    continuation.yield(event)
                    if case .ended = event { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { [weak self] _ in
                task.cancel()
                mediaClient?.close()
                if let mediaClient {
                    Task { @MainActor in
                        if self?.takeoverMediaClients[id] === mediaClient {
                            self?.takeoverMediaClients.removeValue(forKey: id)
                        }
                    }
                }
            }
        }
        return (response, filtered)
    }

    func updateTakeover(_ request: TakeoverUpdateRequest, on id: UUID) async throws -> TakeoverUpdateResponse {
        try await call(id) { try await $0.updateTakeover(request) }
    }

    func submitTakeoverCode(
        _ request: TakeoverSubmitCodeRequest, on id: UUID
    ) async throws -> TakeoverSubmitCodeResponse {
        try await call(id) { try await $0.submitTakeoverCode(request) }
    }

    func stopTakeover(_ request: TakeoverStopRequest, on id: UUID) async throws {
        takeoverMediaClients.removeValue(forKey: id)?.close()
        try await call(id) { try await $0.stopTakeover(request) }
    }

    /// Runs `body` against device `id`'s link, dialing it first when needed.
    /// Set `retryOnTransportError` only for idempotent reads so a dropped reply never replays a mutation.
    func call<T: Sendable>(
        _ id: UUID, retryOnTransportError: Bool = false,
        _ body: @escaping @Sendable (DeviceLinkClient) async throws -> T
    ) async throws -> T {
        let startEpoch = closeEpoch
        let startGeneration = dialGenerations[id, default: 0]
        let device = try requireDevice(id)
        let wasKept = links[id] != nil
        func run(on link: Link) async throws -> T {
            let value = try await body(DeviceLinkClient(session: link.session))
            seen(id)
            return value
        }
        let link = try await connect(device)
        do {
            return try await run(on: link)
        } catch {
            guard Self.isTransportFailure(error), await isGone(id, link, after: error) else { throw error }
            await drop(id, link)
            guard retryOnTransportError, wasKept else { throw error }
            try Task.checkCancellation()
            guard isCurrentDial(id, epoch: startEpoch, generation: startGeneration),
                let current = devices.first(where: { $0.id == id })
            else { throw CancellationError() }
            return try await run(on: try await connect(current))
        }
    }

    /// Subscribes to live `RemoteAgentStreamFrame` payloads (including `turnID` and `sequence`)
    /// pushed by `id` for `sessionID`.
    func subscribeAgentFrames(_ id: UUID, sessionID: UUID) async -> AsyncStream<RemoteAgentStreamFrame>? {
        guard let link = await connectedLink(for: id) else { return nil }
        return await DeviceLinkClient(session: link.session).subscribeAgentFrames(sessionID: sessionID)
    }

    // MARK: - Actions - Notification routing

    func negotiateNotifications(with id: UUID, version: Int?) {
        guard let ask, OhmAIFeatures.shared.isEnabled, let session = links[id]?.session else { return }
        let changed = ask.routingHosts.contains(id) != (version != nil)
        if version != nil { ask.routingHosts.insert(id) } else { ask.routingHosts.remove(id) }
        if changed || reporting[id] !== session {
            reporting[id] = session
            legacyViews[id] = nil
            sentPresence[id] = nil
            publishPresence(to: id)
        }
    }

    func publishPresence(to host: UUID? = nil, leaving: Bool = false, force: Bool = false) {
        guard leaving || OhmAIFeatures.shared.isEnabled, let ask else { return }
        for (id, session) in reporting where host == nil || host == id {
            guard links[id]?.session === session else { continue }
            let viewed: Set<UUID> = leaving ? [] : ask.viewedSessions(on: id)
            let client = DeviceLinkClient(session: session)
            guard ask.routingHosts.contains(id) else {
                let first = viewed.min { $0.uuidString < $1.uuidString }
                guard legacyViews[id] != first else { continue }
                legacyViews[id] = first
                Task { try? await client.viewChat(first) }
                continue
            }
            guard let state = localPresence?() else { continue }
            let next = SentPresence(
                awake: !leaving && state.awake, unlocked: !leaving && state.unlocked,
                foreground: !leaving && state.foreground, viewed: state.foreground ? viewed : [])
            guard force || sentPresence[id] != next else { continue }
            sentPresence[id] = next
            presenceSequence &+= 1
            let report = DevicePresenceReport(
                awake: next.awake, unlocked: next.unlocked, foreground: next.foreground,
                idleAge: state.idle.isFinite ? max(0, state.idle) : 86400,
                viewedSessions: next.viewed, sequence: presenceSequence)
            Task { try? await client.reportPresence(report) }
        }
    }

    private func receive(_ event: LinkStreamEvent, from host: UUID, over session: LinkSession) async {
        guard let kind = AgentNotificationEvent(rawValue: event.kind),
            links[host]?.session === session, OhmAIFeatures.shared.isEnabled,
            let run = try? JSONDecoder().decode(AgentRun.self, from: event.payload),
            run.macID == host, run.id == event.sessionID
        else { return }
        switch kind {
        case .dismiss: await dismissNotification?(run)
        case .notify:
            guard ask?.routingHosts.contains(host) == true, run.calls, !run.isWatched else { return }
            let accepted = await receiveNotification?(run) ?? false
            try? await DeviceLinkClient(session: session).acknowledge(
                .init(eventID: event.eventID, accepted: accepted))
        }
    }

    /// Yields when paired Mac `id` has other chats to list, until it goes away. A Mac that slept or left the network
    /// says nothing, so it is asked now and then whether it is still there.
    func subscribeChatsChanged(on id: UUID) async -> AsyncStream<Void>? {
        guard let link = await connectedLink(for: id) else { return nil }
        let changes = await DeviceLinkClient(session: link.session).subscribeChatsChanged()
        let events = await link.session.subscribeEvents(capability: AgentNotificationEvent.capability)
        let notifications = Task { [weak self] in
            for await event in events {
                await self?.receive(event, from: id, over: link.session)
            }
            if self?.reporting[id] === link.session { self?.reporting[id] = nil }
        }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let watch = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    if !self.isScreenAsleep {
                        guard await link.session.answersPing(within: Self.presenceTimeout) else {
                            await self.drop(id, link)
                            return
                        }
                        self.seen(id)
                        self.publishPresence(to: id, force: true)
                    }
                    do { try await Task.sleep(for: Self.presenceInterval) } catch { return }
                }
            }
            let relay = Task {
                for await _ in changes { continuation.yield() }
                watch.cancel()
                continuation.finish()
            }
            continuation.onTermination = { _ in
                watch.cancel()
                notifications.cancel()
                relay.cancel()
            }
        }
    }

    isolated deinit {
        sleepObserverTeardown?()
        cancelTailscaleWarmProbes()
    }

    func setScreenAsleep(_ asleep: Bool) {
        isScreenAsleep = asleep
        if !asleep { doubtLinks() }
    }

    func installSleepObservers(_ installer: @MainActor (OhmDeviceLinkBridge) -> (@MainActor () -> Void)) {
        guard !hasInstalledSleepObservers else { return }
        hasInstalledSleepObservers = true
        sleepObserverTeardown = installer(self)
    }

    /// Has each open link show that it is still there before it is used again, as the app may be suspended now.
    func doubtLinks() { doubted = Set(links.keys) }

    /// Closes every link, as the app quits.
    func closeAll() async {
        reporting.removeAll()
        legacyViews.removeAll()
        sentPresence.removeAll()
        screenShares = screenShares.filter { $0.value.reader != nil }
        closeEpoch &+= 1
        let pending = dials
        let open = links
        dials.removeAll()
        links.removeAll()
        cancelTailscaleWarmProbes()
        reachable.removeAll()
        for dial in pending.values { dial.task.cancel() }
        for link in open.values { await link.session.close() }
    }

    private func isCurrentDial(_ id: UUID, epoch: UInt64, generation: UInt64) -> Bool {
        closeEpoch == epoch && dialGenerations[id, default: 0] == generation && devices.contains { $0.id == id }
    }

    private func clearLinkState(for id: UUID) {
        links.removeValue(forKey: id)
        reachable.remove(id)
    }

    private func connect(_ device: LinkedDevice) async throws -> Link {
        let epoch = closeEpoch
        let generation = dialGenerations[device.id, default: 0]
        if let link = links[device.id] {
            let isPeerRevoked = await link.session.isPeerRevoked
            let isOpen = await link.session.isOpen
            guard isCurrentDial(device.id, epoch: epoch, generation: generation) else { throw CancellationError() }
            guard links[device.id]?.session === link.session else {
                try Task.checkCancellation()
                return try await connect(device)
            }
            if isPeerRevoked {
                clearLinkState(for: device.id)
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
                _ = attachIfCurrent(device.id, link)
                await link.session.close()
                return try await connect(device)
            }
            clearLinkState(for: device.id)
        }
        if let pending = dials[device.id] {
            let link = try await pending.task.value
            guard isCurrentDial(device.id, epoch: epoch, generation: generation) else { throw CancellationError() }
            if await link.session.isOpen { return link }
            if dials[device.id]?.id == pending.id { dials[device.id] = nil }
            try Task.checkCancellation()
            return try await connect(device)
        }
        let dialID = UUID()
        let dial = Task { try await self.dial(device, preSharedSecret: nil) }
        dials[device.id] = (id: dialID, task: dial)
        defer { if dials[device.id]?.id == dialID { dials[device.id] = nil } }
        do {
            let link = try await dial.value
            guard isCurrentDial(device.id, epoch: epoch, generation: generation) else {
                await link.session.close()
                throw CancellationError()
            }
            links[device.id] = link
            unreachable.remove(device.id)
            if device.kind.isMac { exchangeRoutes(with: device.id, over: link.session) }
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

    private func exchangeRoutes(with id: UUID, over session: LinkSession) {
        let localRoutes = ownRoutes
        Task { [weak self] in
            let outgoing = await localRoutes?() ?? []
            guard let peerRoutes = try? await DeviceLinkClient(session: session).tellRoutes(outgoing),
                !peerRoutes.isEmpty
            else { return }
            await self?.learn(peerRoutes, of: id)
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
                ? [OhmCore.LinkRoute(kind: .bonjourLAN, endpoint: trimmedName, serviceName: trimmedName)] : []
        } else {
            routes = device.routes
        }
        guard !routes.isEmpty else { throw DeviceLinkError.transportClosed }
        let lan = lanTransport ?? LANLinkTransport(identity: identity)
        lanTransport = lan
        return try await DeviceLinkRouteDialer.dial(
            routes: routes, localIdentity: identity, expectedPeerFingerprint: pinned,
            preSharedSecret: preSharedSecret, asksToLink: asksToLink, lanTransport: lan,
            directTransport: directTransport, attemptTimeout: Self.connectTimeout,
            handshakeTimeout: Self.handshakeTimeout)
    }

    private func open(_ established: DeviceLinkRouteDialer.EstablishedLink) async -> Link {
        let peerID = established.channel.peer.deviceID
        // A client serves nothing, so the Mac can't call into it.
        let session = LinkSession(
            channel: established.channel, grantedScope: .tabsOnly,
            onClosed: { [weak self] in Task { @MainActor [weak self] in await self?.pruneClosedLink(for: peerID) } })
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

    private func attachIfCurrent(_ id: UUID, _ link: Link) -> Bool {
        guard links[id]?.session === link.session else { return false }
        links[id] = nil
        return true
    }

    /// Lets go of a link that ended. The device is offline only once a new one can't be made.
    private func drop(_ id: UUID, _ link: Link) async {
        _ = attachIfCurrent(id, link)
        reachable.remove(id)
        onChange?()
        await link.session.close()
    }

    private func pruneClosedLink(for id: UUID) async {
        guard let link = links[id], !(await link.session.isOpen), links[id]?.session === link.session else { return }
        if screenShares[id]?.session === link.session, screenShares[id]?.reader == nil { screenShares[id] = nil }
        if !(await link.session.isPeerRevoked) { links.removeValue(forKey: id) }
        if reachable.remove(id) != nil { onChange?() }
    }

    private func seen(_ id: UUID) {
        let wasUnreachable = unreachable.remove(id) != nil
        let becameReachable = reachable.insert(id).inserted || wasUnreachable
        var updated = false
        _ = mutatePairedDevices(action: "update last-seen time for", requireFile: true) { current in
            guard let index = current.firstIndex(where: { $0.id == id }),
                Date().timeIntervalSince(current[index].lastSeenAt) > Self.lastSeenPersistInterval
            else { return false }
            current[index].lastSeenAt = Date()
            updated = true
            return true
        }
        if updated || becameReachable { onChange?() }
    }

    /// Keeps where Mac `id` says it can be reached. A Mac that linked with this one from its side is known by nothing
    /// else, and only the holder of its key can answer there.
    func learn(_ routes: [OhmCore.LinkRoute], of id: UUID) async {
        _ = mutatePairedDevices(action: "update routes for") { current in
            guard let index = current.firstIndex(where: { $0.id == id }), current[index].kind.isMac,
                !routes.isEmpty, current[index].routes != routes
            else { return false }
            current[index].routes = routes
            return true
        }
        await reach(id)
    }

    /// Locks the paired-devices archive, loads it, applies `mutate`, and persists when it returns `true`.
    private func mutatePairedDevices(
        action: String, requireFile: Bool = false, _ mutate: (inout [LinkedDevice]) -> Bool
    ) -> Bool {
        if requireFile && !FileManager.default.fileExists(atPath: archive.url.path) {
            devices = []
            return false
        }
        do {
            try PairedDevicesFileLock.withExclusiveLock(for: archive.url) {
                var current = try loadDevicesUnlocked()
                if mutate(&current) { try writeDevicesUnlocked(current) }
                devices = current
                devicesStamp = PairedArchiveStamp.read(path: archive.url.path)
            }
            lastError = nil
            return true
        } catch {
            recordPersistenceError(error, action: action)
            return false
        }
    }

    /// Tries a device that seemed gone again, as when it has just connected from its side.
    func reach(_ id: UUID) async {
        guard unreachable.contains(id), let device = devices.first(where: { $0.id == id }), device.kind.isMac,
            (try? await connect(device)) != nil
        else { return }
        seen(id)
    }

    @discardableResult
    private func reloadDevices() -> Bool {
        guard let currentStamp = PairedArchiveStamp.read(path: archive.url.path) else {
            devices = []
            devicesStamp = nil
            return true
        }
        if currentStamp == devicesStamp && lastError == nil { return true }
        do {
            devices = try loadDevicesUnlocked()
            devicesStamp = currentStamp
            lastError = nil
            return true
        } catch {
            recordPersistenceError(error, action: "reload")
            return false
        }
    }

    private func loadDevicesUnlocked() throws -> [LinkedDevice] {
        guard FileManager.default.fileExists(atPath: archive.url.path) else { return [] }
        return try DeviceLinkCodec.iso8601Decoder.decode([LinkedDevice].self, from: try Data(contentsOf: archive.url))
    }

    private func writeDevicesUnlocked(_ updated: [LinkedDevice]) throws {
        guard let data = SecretRedactor.redactStrings(inJSON: try DeviceLinkCodec.iso8601Encoder.encode(updated)) else {
            throw CocoaError(
                .fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Failed to redact paired devices archive."])
        }
        try FileManager.default.createDirectory(
            at: archive.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: archive.url, options: .atomic)
    }

    private func recordPersistenceError(_ error: Error, action: String) {
        lastError = error
        Self.logger.error(
            "Device Link failed to \(action, privacy: .public) paired devices: \(error.localizedDescription, privacy: .public)"
        )
    }

    /// Dead or unreachable links are worth one redial; errors the peer reported are not.
    private static func isTransportFailure(_ error: Error) -> Bool {
        if error is DecodingError || error is CancellationError || error is PeerSyncError { return false }
        guard let linkError = error as? DeviceLinkError else { return true }
        return switch linkError {
        case .transportClosed, .peerRevoked, .timeout, .notResponding, .invalidFrame: true
        default: false
        }
    }

    // MARK: - Actions - Identity

    /// What an isolated launch is called, which nobody takes for a real device. Nil for a person's own Ohm.
    nonisolated static var isolatedName: String? {
        let launch = BrowserLaunchEnvironment.current
        guard launch.requiresIsolation else { return nil }
        return ["Test Copy", launch.persistentIsolationID].compactMap(\.self).joined(separator: " ")
    }

    /// This device's Device Link identity, shared with `ohmd` via Keychain.
    /// Ephemeral fallback identities are never cached so a later call can
    /// recover the real Keychain identity once Keychain becomes accessible.
    func identity() async -> DeviceIdentity {
        if let cachedIdentity { return cachedIdentity }
        // An isolated launch is a device of its own, and leaves the Keychain and every real device alone.
        if BrowserLaunchEnvironment.current.requiresIsolation {
            let device = await Self.thisDevice()
            if let cachedIdentity { return cachedIdentity }
            let isolated = DeviceIdentity(name: device.name, kind: device.kind, isIsolated: true)
            cachedIdentity = isolated
            return isolated
        }
        let entry =
            identityTask ?? (UUID(), Self.loadLocalIdentity(service: ProductIdentity.bundleIdentifier + ".devicelink"))
        identityTask = entry
        let loaded = await entry.task.value
        if !loaded.isEphemeralFallback { cachedIdentity = loaded }
        if identityTask?.id == entry.id { identityTask = nil }
        return loaded
    }
}

// MARK: - Memory

extension OhmDeviceLinkBridge {
    func memoryChanges(on id: UUID) async -> AsyncStream<Void>? {
        guard let link = await connectedLink(for: id) else { return nil }
        return await DeviceLinkClient(session: link.session).subscribeMemoryChanged()
    }

    /// Only the hosting Mac supplies this allowlist. Nothing on the wire grants access.
    func serveMemory(_ request: MemoryLinkRequest, spaces: [UUID: String]) async throws -> Data {
        guard let memory = localMemory else { throw CancellationError() }
        let selected = request.spaceID.flatMap { spaces[$0] == nil ? nil : $0 }
        let access = BrowserMemoryAccess(
            spaceID: selected, isPrivate: false, reviewedSpaceIDs: Set(spaces.keys), isRemote: true)
        if !request.action.isRead, selected != request.spaceID { throw CancellationError() }
        switch request.action {
        case .summary:
            var summary = try await memory.summary(for: access)
            summary.vaultURL = nil
            summary.spaces = spaces
            return try DeviceLinkCodec.encode(summary)
        case .blocks(let query, let shared):
            let scope = shared.map { $0 ? BrowserMemoryScope.shared : .space }
            let rows = try await memory.blocks(matching: query, scope: scope, for: access)
            return try DeviceLinkCodec.encode(rows)
        case .remember(let text, let shared):
            try await memory.remember(text, scope: shared ? .shared : .space, for: access)
        case .forget(let id):
            let change = try await memory.forget(id, for: access)
            ask?.concealMemory(id)
            return try DeviceLinkCodec.encode(change)
        case .undo(let transaction):
            try await memory.undo(transaction, for: access)
        case .approve(let id, let digest):
            try await memory.approve(id, expectedDigest: digest, for: access)
        case .reject(let id, let digest):
            try await memory.reject(id, expectedDigest: digest, for: access)
        case .setProactive(let enabled):
            try await memory.setProactive(enabled, for: access)
        }
        return try DeviceLinkCodec.encode(true)
    }
}

/// One Settings selection owns one backend. Switching Macs can't redirect an
/// in-flight mutation or let a stale reply replace another Mac's notes.
@MainActor
final class OhmLinkedMemoryBackend: BrowserMemoryBackend {
    private let bridge: OhmDeviceLinkBridge
    let host: UUID

    init(bridge: OhmDeviceLinkBridge, host: UUID) {
        self.bridge = bridge
        self.host = host
    }

    private func send<T: Decodable & Sendable>(_ action: MemoryLinkRequest.Action, for access: BrowserMemoryAccess)
        async throws -> T
    {
        guard !access.isPrivate else { throw CancellationError() }
        let request = MemoryLinkRequest(spaceID: access.spaceID, action: action)
        return try await bridge.call(host, retryOnTransportError: action.isRead) { try await $0.memory(request) }
    }

    func summary(for access: BrowserMemoryAccess) async throws -> BrowserMemorySummary {
        try await send(.summary, for: access)
    }

    func blocks(matching query: String, scope: BrowserMemoryScope?, for access: BrowserMemoryAccess) async throws
        -> [BrowserMemoryBlockRow]
    {
        try await send(.blocks(query: query, shared: scope.map { $0 == .shared }), for: access)
    }

    func remember(_ text: String, scope: BrowserMemoryScope, for access: BrowserMemoryAccess) async throws {
        let _: Bool = try await send(.remember(text: text, shared: scope == .shared), for: access)
    }

    func forget(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String? {
        try await send(.forget(id: blockID), for: access)
    }

    func undo(_ transactionID: String, for access: BrowserMemoryAccess) async throws {
        let _: Bool = try await send(.undo(transaction: transactionID), for: access)
    }

    func approve(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws {
        let _: Bool = try await send(.approve(id: blockID, digest: expectedDigest), for: access)
    }

    func reject(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws {
        let _: Bool = try await send(.reject(id: blockID, digest: expectedDigest), for: access)
    }

    func setProactive(_ enabled: Bool, for access: BrowserMemoryAccess) async throws {
        let _: Bool = try await send(.setProactive(enabled), for: access)
    }

    func relieveMemoryPressure() async {}
}
