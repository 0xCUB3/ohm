import Foundation
import Observation
import OhmCore

/// Device Link: the devices this one is paired with, the ones nearby,
/// peer browser-state sync over LAN and Tailscale, and, on a Mac, hosting so
/// an iPhone, iPad or another Mac can send tabs, sync unlocked Spaces, and run
/// Ask here. Nothing listens or dials until the person pairs, browses nearby
/// devices, turns hosting or peer sync on, or asks a paired Mac.
@Observable
@MainActor
final class DeviceLinkSessionStore {
    // MARK: - Types

    enum PeerSyncRunOutcome: Sendable {
        case completed([PeerSyncRunSummary])
        case busy
    }

    // MARK: - Static Variables

    /// Whether the person left hosting on, which a Mac picks up at launch.
    static let hostingPreferenceKey = "ohm.deviceLink.hosting"
    /// Whether the person opted into peer browser-state sync over Device Link (LAN & Tailscale).
    static let peerSyncPreferenceKey = "ohm.deviceLink.peerSync"

    // MARK: - Variables

    private(set) var paired: [BrowserLinkedDevice] = []
    private(set) var nearby: [BrowserNearbyDevice] = []
    private(set) var linking = BrowserDeviceLinking.idle
    /// Why the last change to hosting or to a linked device didn't go through.
    private(set) var problem: String?
    private(set) var isHosting = false
    private(set) var isPeerSyncEnabled = false
    private(set) var isSyncingPeers = false
    private(set) var lastPeerSyncSummary: PeerSyncRunSummary?
    private(set) var lastPeerSyncError: String?
    private(set) var tailscaleDNSName: String?
    private(set) var tailscaleIPv4: String?

    /// Whether this device can host, which only a Mac does.
    var canHost: Bool { hosting != nil }
    var listeningPort: UInt16? { hosting?.listeningPort }
    var pairedMacs: [BrowserLinkedDevice] { paired.filter(\.isMac) }
    var syncEligibleMacs: [BrowserLinkedDevice] { pairedMacs.filter(\.syncGranted) }
    var tailscaleEndpoint: String? { tailscaleDNSName ?? tailscaleIPv4 }

    /// Told once the person unlinked a device.
    @ObservationIgnored var onRevoke: ((UUID) -> Void)?
    @ObservationIgnored let bridge: OhmDeviceLinkBridge
    @ObservationIgnored private let hosting: (any BrowserDeviceLinkHosting)?
    @ObservationIgnored private var browsing: Task<Void, Never>?
    @ObservationIgnored private var linkingTask: Task<Void, Never>?
    @ObservationIgnored private var confirmNumber: (@Sendable () async -> Void)?
    @ObservationIgnored private var debouncedSyncTask: Task<Void, Never>?
    @ObservationIgnored private var debouncedBroadcastTask: Task<Void, Never>?
    @ObservationIgnored private var periodicSyncTask: Task<Void, Never>?
    @ObservationIgnored private var remoteSyncSubscribers: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var syncNeedsAnotherPass = false
    @ObservationIgnored private var lastRemoteApplyCompletedAt: ContinuousClock.Instant?

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge, hosting: (any BrowserDeviceLinkHosting)?) {
        self.bridge = bridge
        self.hosting = hosting
        self.isPeerSyncEnabled = UserDefaults.standard.bool(forKey: Self.peerSyncPreferenceKey)
        bridge.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    // MARK: - Actions - Peer Sync Wiring

    /// Attaches the core and Space lock controller to the formally-verified `PeerSyncEngine`.
    func attachPeerSync(core: OhmKernel, spaceAccess: BrowserSpaceAccessController) {
        bridge.attachPeerSync(
            core: core,
            spaceAccess: spaceAccess,
            syncEnabled: isPeerSyncEnabled,
            onRemoteRecordsApplied: { [weak self] in
                await self?.noteRemoteRecordsApplied()
            }
        )
        if isPeerSyncEnabled {
            startPeerSyncBackgroundTasks()
        }
    }

    private func noteRemoteRecordsApplied() async {
        lastRemoteApplyCompletedAt = .now
        scheduleDebouncedBroadcast()
    }

    /// Refreshes detected Tailscale MagicDNS / CGNAT IPv4 status for Settings and CLI.
    func refreshTailscaleStatus() async {
        let info = await bridge.tailscaleNodeInfo()
        tailscaleDNSName = info.magicDNSName
        tailscaleIPv4 = info.ipv4
    }

    /// Turns peer browser-state sync over Device Link (LAN & Tailscale) on or off.
    func setPeerSyncEnabled(_ isOn: Bool) async {
        UserDefaults.standard.set(isOn, forKey: Self.peerSyncPreferenceKey)
        isPeerSyncEnabled = isOn
        lastPeerSyncError = nil
        await bridge.peerSyncEngine?.setSyncEnabled(isOn)
        if isOn {
            startPeerSyncBackgroundTasks()
            if !syncEligibleMacs.isEmpty {
                _ = await syncNow()
            }
        } else {
            stopPeerSyncBackgroundTasks()
        }
    }

    /// Grants or revokes direct peer sync permission for a specific linked device.
    func setSyncGranted(_ granted: Bool, for id: UUID) async {
        guard bridge.setSyncGranted(granted, for: id) else {
            if let persistenceError = bridge.lastError {
                problem = persistenceError.localizedDescription
            }
            return
        }
        await bridge.peerSyncEngine?.setPeerSyncGrant(id, granted: granted)
        if isPeerSyncEnabled {
            syncRemoteSubscribers()
            if granted, pairedMacs.contains(where: { $0.id == id }) {
                _ = await syncNow(peerID: id)
            }
        }
    }

    /// Called when `OhmKernel` stages local journal changes. Suppresses immediate echo
    /// notifications from an active or just-completed remote merge, debounces host
    /// broadcasts, and schedules an outbound sync pass to approved peers.
    func localChangesDidStage() {
        guard isPeerSyncEnabled else { return }
        if let completedAt = lastRemoteApplyCompletedAt,
            completedAt.duration(to: .now) < .milliseconds(500)
        {
            return
        }
        let targets = syncEligibleMacs
        Task { [weak self] in
            guard let self, let engine = self.bridge.peerSyncEngine else { return }
            if await engine.isApplyingRemoteChanges {
                return
            }
            if self.isHosting {
                self.scheduleDebouncedBroadcast()
            }
            guard !targets.isEmpty else { return }
            self.debouncedSyncTask?.cancel()
            self.debouncedSyncTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, self.isPeerSyncEnabled else { return }
                guard let engine = self.bridge.peerSyncEngine else { return }
                var anyShouldPush = false
                for peer in self.syncEligibleMacs {
                    if await engine.shouldTriggerOutboundPush(for: peer.id) {
                        anyShouldPush = true
                    }
                }
                guard anyShouldPush else { return }
                _ = await self.syncNow()
            }
        }
    }

    /// Runs an immediate bidirectional peer sync with `peerID` (or all sync-approved Macs when nil).
    @discardableResult
    func syncNow(peerID: UUID? = nil) async -> [PeerSyncRunSummary] {
        switch await runPeerSync(peerID: peerID) {
        case .completed(let summaries): return summaries
        case .busy: return []
        }
    }

    /// Runs peer sync and distinguishes an in-progress pass (`.busy`, queued for a follow-up pass)
    /// from an empty peer list.
    func runPeerSync(peerID: UUID? = nil) async -> PeerSyncRunOutcome {
        guard isPeerSyncEnabled else {
            lastPeerSyncError = String(localized: "Turn on Direct Sync first.")
            return .completed([])
        }
        let targets: [BrowserLinkedDevice]
        if let peerID {
            targets = paired.filter { $0.id == peerID && $0.syncGranted }
        } else {
            targets = syncEligibleMacs
        }
        guard !targets.isEmpty else { return .completed([]) }
        if isSyncingPeers {
            syncNeedsAnotherPass = true
            return .busy
        }
        isSyncingPeers = true
        defer {
            isSyncingPeers = false
            if syncNeedsAnotherPass {
                syncNeedsAnotherPass = false
                Task { [weak self] in
                    _ = await self?.syncNow()
                }
            }
        }

        var summaries: [PeerSyncRunSummary] = []
        var firstError: String?
        for peer in targets {
            do {
                let summary = try await bridge.syncBrowserState(with: peer.id)
                if summary.pulled > 0 {
                    lastRemoteApplyCompletedAt = .now
                }
                summaries.append(summary)
                lastPeerSyncSummary = summary
            } catch {
                if firstError == nil {
                    firstError = "\(peer.name): \(error.localizedDescription)"
                }
            }
        }
        lastPeerSyncError = summaries.isEmpty ? firstError : nil
        return .completed(summaries)
    }

    // MARK: - Actions - Pairing

    /// Whether `input` is a Mac's invite link, `ohm://pair?d=…` or its
    /// `pair.ohm.app` form. A bare address carries no key to check the Mac
    /// against, so pairing takes only an invite or a nearby Mac's code.
    static func isInviteLink(_ input: String) -> Bool {
        guard
            let components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
            components.queryItems?.contains(where: { $0.name == "d" && $0.value?.isEmpty == false }) == true
        else { return false }
        let host = components.host?.lowercased()
        return (components.scheme?.lowercased() == "ohm" && host == "pair") || host == "pair.ohm.app"
    }

    /// Links with the Mac whose invite link `input` is.
    @discardableResult
    func link(using input: String, grantSync: Bool = false) async throws -> BrowserLinkedDevice {
        guard Self.isInviteLink(input) else { throw OhmDeviceLinkBridge.Failure.unreadableInvite }
        let device = try await bridge.link(using: input, grantSync: grantSync)
        if isPeerSyncEnabled && device.syncGranted {
            startPeerSyncBackgroundTasks()
            _ = await syncNow(peerID: device.id)
        }
        return device
    }

    /// Has the person pick a nearby Mac to link with. Looking makes the system
    /// ask for local network access, so nothing looks before this.
    func startLinking() {
        linkingTask?.cancel()
        linking = .choosing
        guard browsing == nil else { return }
        let stream = bridge.nearbyDevices()
        browsing = Task { [weak self] in
            for await devices in stream { self?.nearby = devices }
        }
    }

    /// Links with `mac` once the person confirmed the number here and there.
    func link(with mac: BrowserNearbyDevice) {
        link(to: mac.name) { store in
            _ = try await store.bridge.link(nearby: mac.id) { number, confirm in
                guard !Task.isCancelled else { return }
                store.confirmNumber = confirm
                store.linking = .comparing(mac: mac.name, number: number)
            }
        }
    }

    /// Links with the Mac that made the pasted or opened invite link.
    func link(withInvite input: String) {
        let mac = URL(string: input).flatMap { OhmDeviceLinkBridge.inviteHostName(from: $0) }
        link(to: mac ?? String(localized: "your Mac")) { try await $0.link(using: input) }
    }

    /// The person saw the same number on the Mac.
    func confirmLinking() {
        guard let confirmNumber else { return }
        Task { await confirmNumber() }
    }

    /// Leaves linking where it is, and has the Mac take its question away.
    func stopLinking() {
        linkingTask?.cancel()
        finishLinking(.idle)
    }

    private func link(to mac: String, _ body: @escaping @MainActor (DeviceLinkSessionStore) async throws -> Void) {
        linkingTask?.cancel()
        linking = .comparing(mac: mac, number: nil)
        linkingTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await body(self)
                if !Task.isCancelled { self.finishLinking(.idle) }
            } catch {
                if !Task.isCancelled { self.finishLinking(.failed(error.localizedDescription)) }
            }
        }
    }

    private func finishLinking(_ outcome: BrowserDeviceLinking) {
        linkingTask = nil
        confirmNumber = nil
        browsing?.cancel()
        browsing = nil
        nearby = []
        linking = outcome
    }

    /// Forgets device `id` and ends its link.
    func revoke(_ id: UUID) async {
        remoteSyncSubscribers.removeValue(forKey: id)?.task.cancel()
        await bridge.peerSyncEngine?.revokePeer(id)
        let closing = bridge.detach(id)
        let persistenceError = bridge.lastError
        await hosting?.revoke(id)
        await closing?.value
        onRevoke?(id)
        if let persistenceError {
            problem = persistenceError.localizedDescription
        }
    }

    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async {
        guard bridge.setAccess(access, for: id) else {
            if let persistenceError = bridge.lastError {
                problem = persistenceError.localizedDescription
            }
            return
        }
        await hosting?.setAccess(access, for: id)
    }

    // MARK: - Actions - Hosting

    /// Turns hosting on or off, and remembers the choice for the next launch.
    func setHosting(_ isOn: Bool) async {
        guard let hosting else { return }
        UserDefaults.standard.set(isOn, forKey: Self.hostingPreferenceKey)
        if isOn {
            do {
                try await hosting.start()
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        } else {
            await hosting.stop()
        }
        isHosting = hosting.isHosting
        await refreshTailscaleStatus()
    }

    /// Stops hosting for this run only, keeping the choice for the next
    /// launch, and closes every link this device dialed.
    func suspendHosting() async {
        stopPeerSyncBackgroundTasks()
        stopLinking()
        await hosting?.stop()
        await bridge.closeAll()
        isHosting = false
    }

    /// Makes an invite link while this Mac hosts, good once and for two
    /// minutes. It never turns hosting on: the person allows linked devices first.
    func makeInvite(grantsPeerSync: Bool = false, access: BrowserDeviceLinkAccess = .askAndTabs) async
        -> BrowserDeviceInvite?
    {
        guard let hosting, hosting.isHosting else { return nil }
        return await hosting.beginPairing(grantsPeerSync: grantsPeerSync, access: access)
    }

    // MARK: - Actions - Tabs

    /// The tabs paired device `id` shares.
    func tabs(on id: UUID) async throws -> [BrowserRemoteTab] {
        try await bridge.tabs(on: id)
    }

    /// Sends `link` to paired device `id`, which opens it.
    func sendTab(_ link: BrowserCopiedLink, title: String?, to id: UUID) async throws {
        guard let address = link.url?.absoluteString else { return }
        try await bridge.sendTab(address: address, title: title, to: id)
    }

    // MARK: - Actions - State

    private func refresh() {
        paired = bridge.pairedDevices
        isHosting = hosting?.isHosting ?? false
        if isPeerSyncEnabled {
            syncRemoteSubscribers()
        }
    }

    private func scheduleDebouncedBroadcast() {
        guard isHosting else { return }
        debouncedBroadcastTask?.cancel()
        debouncedBroadcastTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1500))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.isHosting else { return }
            await self.hosting?.broadcastSyncChanged()
        }
    }

    private func startPeerSyncBackgroundTasks() {
        syncRemoteSubscribers()
        guard periodicSyncTask == nil else { return }
        periodicSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, self.isPeerSyncEnabled else { return }
                if !self.syncEligibleMacs.isEmpty {
                    _ = await self.syncNow()
                }
            }
        }
    }

    private func stopPeerSyncBackgroundTasks() {
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
        debouncedBroadcastTask?.cancel()
        debouncedBroadcastTask = nil
        periodicSyncTask?.cancel()
        periodicSyncTask = nil
        syncNeedsAnotherPass = false
        for entry in remoteSyncSubscribers.values {
            entry.task.cancel()
        }
        remoteSyncSubscribers.removeAll()
    }

    private func syncRemoteSubscribers() {
        let eligibleIDs = Set(syncEligibleMacs.map(\.id))
        for (id, entry) in remoteSyncSubscribers where !eligibleIDs.contains(id) {
            entry.task.cancel()
            remoteSyncSubscribers.removeValue(forKey: id)
        }
        guard isPeerSyncEnabled else { return }
        for id in eligibleIDs where remoteSyncSubscribers[id] == nil {
            let token = UUID()
            let task = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.remoteSyncSubscribers[id]?.token == token {
                        self.remoteSyncSubscribers.removeValue(forKey: id)
                    }
                }
                guard let stream = await self.bridge.subscribeSyncChanged(on: id) else { return }
                for await _ in stream {
                    guard !Task.isCancelled, self.isPeerSyncEnabled else { break }
                    _ = await self.syncNow(peerID: id)
                }
            }
            remoteSyncSubscribers[id] = (token: token, task: task)
        }
    }
}
