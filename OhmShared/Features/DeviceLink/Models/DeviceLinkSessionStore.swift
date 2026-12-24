import Foundation
import Observation
import OhmCore
import OhmDeviceLink

/// Device Link: the devices this one is paired with, the ones nearby, syncing
/// with them, and, on a Mac, hosting so an iPhone, iPad or another Mac can
/// send tabs, sync and run Ask here. Nothing listens or dials until the person
/// pairs, browses nearby devices, turns hosting on, syncs with a linked Mac or
/// asks one.
@Observable
@MainActor
final class DeviceLinkSessionStore {
    // MARK: - Types

    /// Keeps this device in step with one linked Mac it dials.
    private struct Follower {
        let task: Task<Void, Never>
        /// Says that something changed here or there, or that it may answer again.
        let nudge: AsyncStream<Void>.Continuation
    }

    // MARK: - Static Variables

    /// Whether the person left hosting on, which a Mac picks up at launch.
    static let hostingPreferenceKey = "ohm.deviceLink.hosting"
    /// How long changes gather before they travel, so a drag or a rename goes once.
    private static let gathering: Duration = .milliseconds(200)
    private static let firstRetry: Duration = .seconds(2)
    private static let lastRetry: Duration = .seconds(60)

    // MARK: - Variables

    private(set) var paired: [BrowserLinkedDevice] = []
    private(set) var nearby: [BrowserNearbyDevice] = []
    private(set) var linking = BrowserDeviceLinking.idle
    /// Why the last change to hosting or to a linked device didn't go through.
    private(set) var problem: String?
    private(set) var isHosting = false
    /// Whether this device syncs with the ones it is linked with.
    private(set) var isSyncing = false
    private var standings: [UUID: BrowserSyncState] = [:]
    /// The connected devices that said their sync is off.
    private var stopped: Set<UUID> = []

    /// How syncing with each linked device stands: as the last exchange left
    /// it with a Mac this one dials, or in step with one connected to this
    /// Mac, since that one asks.
    var syncStates: [BrowserSyncState] {
        guard isSyncing else { return [] }
        return paired.map { device in
            if device.isConnected, stopped.contains(device.id) { return .waiting(.syncOff(on: device.name)) }
            let away = BrowserSyncState.waiting(.device(device.name))
            let standing = standings[device.id] ?? away
            return standing == away && device.isConnected ? .upToDate : standing
        }
    }

    /// Whether this device can host, which only a Mac does.
    var canHost: Bool { hosting != nil }
    var listeningPort: UInt16? { hosting?.listeningPort }
    var pairedMacs: [BrowserLinkedDevice] { paired.filter(\.isMac) }
    /// Called once a device was linked, from either side.
    @ObservationIgnored var onLink: (() -> Void)?
    /// Told once the person unlinked a device.
    @ObservationIgnored var onRevoke: ((UUID) -> Void)?
    @ObservationIgnored let bridge: OhmDeviceLinkBridge
    @ObservationIgnored private let hosting: (any BrowserDeviceLinkHosting)?
    @ObservationIgnored private var browsing: Task<Void, Never>?
    @ObservationIgnored private var linkingTask: Task<Void, Never>?
    @ObservationIgnored private var confirmNumber: (@Sendable () async -> Void)?
    @ObservationIgnored private var followers: [UUID: Follower] = [:]

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge, hosting: (any BrowserDeviceLinkHosting)?) {
        self.bridge = bridge
        self.hosting = hosting
        bridge.onChange = { [weak self] in self?.refresh() }
        bridge.onLink = { [weak self] in self?.onLink?() }
        refresh()
    }

    // MARK: - Actions - Syncing

    /// Has linked devices sync with the session `core` keeps while this one syncs.
    func attachSync(core: OhmKernel) {
        bridge.attachSync(
            core: core, isSyncing: { [weak self] in self?.isSyncing == true },
            onHear: { [weak self] id, isOn in
                guard let self, self.stopped.contains(id) == isOn else { return }
                self.stopped.formSymmetricDifference([id])
            })
    }

    /// Syncs with every linked device while `isOn`.
    func setSyncing(_ isOn: Bool) {
        guard isOn != isSyncing else { return }
        isSyncing = isOn
        refresh()
        // Either end says so: one that asks this device asks again, and finds sync on, or off.
        if !isOn { bridge.tellSyncStopped() }
        Task { await hosting?.broadcastSyncChanged() }
    }

    /// Something was staged in the journal, by the person or by a merge. The
    /// Macs this device dials are asked, and the devices linked with this one
    /// are told to.
    func localChangesDidStage() {
        guard isSyncing else { return }
        for follower in followers.values { follower.nudge.yield() }
        Task { await hosting?.broadcastSyncChanged() }
    }

    /// Asks every Mac again now, dialing anew where the old link is dead.
    func refreshSync() {
        for (id, follower) in followers {
            Task {
                await bridge.checkLink(with: id)
                follower.nudge.yield()
            }
        }
    }

    private func followMacs() {
        let macs = isSyncing ? Set(paired.filter(\.isMac).map(\.id)) : []
        for (id, follower) in followers where !macs.contains(id) {
            follower.task.cancel()
            followers[id] = nil
            standings[id] = nil
        }
        for id in macs where followers[id] == nil {
            let (nudges, nudge) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            followers[id] = Follower(
                task: Task { [weak self] in await self?.follow(id, nudges: nudges, nudge: nudge) }, nudge: nudge)
        }
    }

    /// Exchanges with the Mac `id` now, and again whenever either side changes.
    /// While it doesn't answer, tries as soon as it shows up nearby, and less
    /// and less often in case it is reached another way.
    private func follow(_ id: UUID, nudges: AsyncStream<Void>, nudge: AsyncStream<Void>.Continuation) async {
        var listening: Task<Void, Never>?
        var listeningTo: LinkSession?
        var appearing: Task<Void, Never>?
        defer {
            listening?.cancel()
            appearing?.cancel()
        }
        var retry = Self.firstRetry
        var nudged = nudges.makeAsyncIterator()
        while !Task.isCancelled {
            var showing: Task<Void, Never>?
            do {
                let link = try await bridge.link(with: id)
                if link !== listeningTo {
                    listeningTo = link
                    listening?.cancel()
                    let changes = await DeviceLinkClient(session: link).subscribeSyncChanged()
                    listening = Task {
                        for await _ in changes { nudge.yield() }
                        // The link closed: see whether the Mac still answers.
                        if !Task.isCancelled { nudge.yield() }
                    }
                }
                // An exchange that takes a moment shows; the usual one is over before anyone could read it.
                showing = Task { [weak self] in
                    guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                    self?.standings[id] = .syncing
                }
                try await bridge.exchange(with: id)
                showing?.cancel()
                guard !Task.isCancelled else { return }
                standings[id] = .upToDate
                appearing?.cancel()
                appearing = nil
                retry = Self.firstRetry
                _ = await nudged.next()
                try? await Task.sleep(for: Self.gathering)
            } catch {
                showing?.cancel()
                guard !Task.isCancelled, let mac = paired.first(where: { $0.id == id }) else { return }
                standings[id] =
                    error as? PeerSyncError == .refused
                    ? .waiting(.syncOff(on: mac.name)) : .waiting(.device(mac.name))
                appearing =
                    appearing
                    ?? Task { [bridge] in
                        for await macs in bridge.nearbyDevices() where macs.contains(where: { $0.id == id.uuidString })
                        {
                            nudge.yield()
                        }
                    }
                let trying = Task {
                    if (try? await Task.sleep(for: retry)) != nil { nudge.yield() }
                }
                _ = await nudged.next()
                trying.cancel()
                retry = min(retry * 2, Self.lastRetry)
            }
        }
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
    func link(using input: String) async throws -> BrowserLinkedDevice {
        guard Self.isInviteLink(input) else { throw OhmDeviceLinkBridge.Failure.unreadableInvite }
        return try await bridge.link(using: input)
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

    func setRemoteTakeover(_ allowed: Bool, for id: UUID) async {
        guard bridge.setRemoteTakeover(allowed, for: id) else {
            if let persistenceError = bridge.lastError {
                problem = persistenceError.localizedDescription
            }
            return
        }
        await hosting?.setRemoteTakeover(allowed, for: id)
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
    }

    /// Stops hosting for this run only, keeping the choice for the next
    /// launch, and closes every link this device dialed.
    func suspendHosting() async {
        isSyncing = false
        followMacs()
        stopLinking()
        await hosting?.stop()
        await bridge.closeAll()
        isHosting = false
    }

    /// Makes an invite link while this Mac hosts, good once and for two
    /// minutes. It never turns hosting on: the person allows linked devices first.
    func makeInvite(access: BrowserDeviceLinkAccess = .askAndTabs) async -> BrowserDeviceInvite? {
        guard let hosting, hosting.isHosting else { return nil }
        return await hosting.beginPairing(access: access)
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
        let connected = hosting?.connected ?? []
        paired = bridge.pairedDevices.map { device in
            var device = device
            device.isConnected = device.isConnected || connected.contains(device.id)
            return device
        }
        isHosting = hosting?.isHosting ?? false
        followMacs()
    }
}
