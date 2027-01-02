import Foundation
import Observation
import OhmCore
import OhmDeviceLink

/// Paired and nearby devices, sync state, and optional Mac hosting for Device Link.
@Observable
@MainActor
final class DeviceLinkSessionStore {
    // MARK: - Types

    private struct Follower {
        let task: Task<Void, Never>
        let nudge: AsyncStream<Void>.Continuation
    }

    // MARK: - Static Variables

    static let hostingPreferenceKey = "ohm.deviceLink.hosting"
    private static let gathering: Duration = .milliseconds(200)
    private static let firstRetry: Duration = .seconds(2)
    private static let lastRetry: Duration = .seconds(60)

    // MARK: - Variables

    private(set) var paired: [BrowserLinkedDevice] = []
    private(set) var nearby: [BrowserNearbyDevice] = []
    private(set) var linking = BrowserDeviceLinking.idle
    private(set) var problem: String?
    private(set) var isHosting = false
    private(set) var isSyncing = false
    private var standings: [UUID: BrowserSyncState] = [:]
    private var stopped: Set<UUID> = []
    var syncStates: [BrowserSyncState] {
        guard isSyncing else { return [] }
        return paired.map { device in
            if device.isConnected, stopped.contains(device.id) { return .waiting(.syncOff(on: device.name)) }
            let away = BrowserSyncState.waiting(.device(device.name))
            let standing = standings[device.id] ?? away
            return standing == away && device.isConnected ? .upToDate : standing
        }
    }
    var canHost: Bool { hosting != nil }
    var listeningPort: UInt16? { hosting?.listeningPort }
    var pairedMacs: [BrowserLinkedDevice] { paired.filter(\.isMac) }
    @ObservationIgnored var onLink: (() -> Void)?
    @ObservationIgnored var onRevoke: ((UUID) -> Void)?
    @ObservationIgnored let bridge: OhmDeviceLinkBridge
    @ObservationIgnored private let hosting: (any BrowserDeviceLinkHosting)?
    @ObservationIgnored private var browsing: Task<Void, Never>?
    @ObservationIgnored private var linkingTask: Task<Void, Never>?
    @ObservationIgnored private var confirmNumber: (@Sendable () async -> Void)?
    @ObservationIgnored private var followers: [UUID: Follower] = [:]

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge, hosting: (any BrowserDeviceLinkHosting)?) {
        (self.bridge, self.hosting) = (bridge, hosting)
        bridge.onChange = { [weak self] in self?.refresh() }
        bridge.onLink = { [weak self] in self?.onLink?() }
        refresh()
    }

    // MARK: - Actions - Syncing

    func attachSync(core: OhmKernel) {
        bridge.attachSync(
            core: core, isSyncing: { [weak self] in self?.isSyncing == true },
            onHear: { [weak self] id, isOn in
                guard let self, self.stopped.contains(id) == isOn else { return }
                self.stopped.formSymmetricDifference([id])
            })
    }
    func setSyncing(_ isOn: Bool) {
        guard isOn != isSyncing else { return }
        isSyncing = isOn
        refresh()
        if !isOn { bridge.tellSyncStopped() }
        Task { await hosting?.broadcastSyncChanged() }
    }
    func localChangesDidStage() {
        guard isSyncing else { return }
        for follower in followers.values { follower.nudge.yield() }
        Task { await hosting?.broadcastSyncChanged() }
    }
    func refreshSync() {
        for (id, follower) in followers {
            Task {
                await bridge.checkLink(with: id)
                follower.nudge.yield()
            }
        }
    }
    /// Exchanges session records with newly linked device `id` so peer Spaces
    /// land before onboarding finishes.
    func exchangeAfterLink(_ id: UUID) async throws {
        setSyncing(true)
        standings[id] = .syncing
        do {
            try await bridge.exchange(with: id)
            standings[id] = .upToDate
        } catch {
            if let mac = paired.first(where: { $0.id == id }) {
                standings[id] =
                    error as? PeerSyncError == .refused ? .waiting(.syncOff(on: mac.name)) : .waiting(.device(mac.name))
            }
            throw error
        }
    }
    private func followMacs() {
        let macs = isSyncing ? Set(paired.filter(\.isMac).map(\.id)) : []
        for (id, follower) in followers where !macs.contains(id) {
            follower.task.cancel()
            (followers[id], standings[id]) = (nil, nil)
        }
        for id in macs where followers[id] == nil {
            let (nudges, nudge) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            followers[id] = Follower(
                task: Task { [weak self] in await self?.follow(id, nudges: nudges, nudge: nudge) }, nudge: nudge)
        }
    }
    private func follow(_ id: UUID, nudges: AsyncStream<Void>, nudge: AsyncStream<Void>.Continuation) async {
        var listening: Task<Void, Never>?
        var listeningTo: LinkSession?
        var appearing: Task<Void, Never>?
        defer { for task in [listening, appearing] { task?.cancel() } }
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
                        if !Task.isCancelled { nudge.yield() }
                    }
                }
                showing = Task { [weak self] in
                    guard (try? await Task.sleep(for: .seconds(1))) != nil, !Task.isCancelled else { return }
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
                    error as? PeerSyncError == .refused ? .waiting(.syncOff(on: mac.name)) : .waiting(.device(mac.name))
                appearing =
                    appearing
                    ?? Task { [bridge] in
                        for await macs in bridge.nearbyDevices() where macs.contains(where: { $0.id == id.uuidString })
                        { nudge.yield() }
                    }
                let trying = Task { if (try? await Task.sleep(for: retry)) != nil { nudge.yield() } }
                _ = await nudged.next()
                trying.cancel()
                retry = min(retry * 2, Self.lastRetry)
            }
        }
    }

    // MARK: - Actions - Pairing

    /// Accepts only `ohm://pair?d=…` or `pair.ohm.app?d=…` invites carrying a verification key.
    static func isInviteLink(_ input: String) -> Bool {
        guard let components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
            components.queryItems?.contains(where: { $0.name == "d" && $0.value?.isEmpty == false }) == true
        else { return false }
        let host = components.host?.lowercased()
        return (components.scheme?.lowercased() == "ohm" && host == "pair") || host == "pair.ohm.app"
    }
    @discardableResult
    func link(using input: String) async throws -> BrowserLinkedDevice {
        guard Self.isInviteLink(input) else { throw OhmDeviceLinkBridge.Failure.unreadableInvite }
        return try await bridge.link(using: input)
    }
    func startLinking() {
        linkingTask?.cancel()
        linking = .choosing
        guard browsing == nil else { return }
        let stream = bridge.nearbyDevices()
        browsing = Task { [weak self] in for await devices in stream { self?.nearby = devices } }
    }
    func link(with mac: BrowserNearbyDevice) {
        link(to: mac.name) { store in
            _ = try await store.bridge.link(nearby: mac.id) { number, confirm in
                guard !Task.isCancelled else { return }
                (store.confirmNumber, store.linking) = (confirm, .comparing(mac: mac.name, number: number))
            }
        }
    }
    func link(withInvite input: String) {
        let mac = URL(string: input).flatMap { OhmDeviceLinkBridge.inviteHostName(from: $0) }
        link(to: mac ?? String(localized: "your Mac")) { try await $0.link(using: input) }
    }
    func confirmLinking() { if let confirmNumber { Task { await confirmNumber() } } }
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
            } catch { if !Task.isCancelled { self.finishLinking(.failed(error.localizedDescription)) } }
        }
    }
    private func finishLinking(_ outcome: BrowserDeviceLinking) {
        (linkingTask, confirmNumber) = (nil, nil)
        browsing?.cancel()
        (browsing, nearby, linking) = (nil, [], outcome)
    }
    @discardableResult
    func revoke(_ id: UUID) async -> Bool {
        let result = bridge.detach(id)
        guard result.persisted else {
            if let error = bridge.lastError { problem = error.localizedDescription }
            return false
        }
        problem = nil
        await hosting?.revoke(id)
        await result.closing?.value
        onRevoke?(id)
        return true
    }
    @discardableResult
    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async -> Bool {
        await updateDevice(bridge.setAccess(access, for: id)) { await hosting?.setAccess(access, for: id) }
    }
    @discardableResult
    func setAllowsScreenSharing(_ allowed: Bool, for peerID: UUID) async -> Bool {
        await updateDevice(bridge.setAllowsScreenSharing(allowed, for: peerID)) {}
    }

    @discardableResult
    func setAllowsScreenControl(_ allowed: Bool, for peerID: UUID) async -> Bool {
        await updateDevice(bridge.setAllowsScreenControl(allowed, for: peerID)) {}
    }

    @discardableResult
    func setRemoteTakeover(_ allowed: Bool, for id: UUID) async -> Bool {
        await updateDevice(bridge.setRemoteTakeover(allowed, for: id)) {
            await hosting?.setRemoteTakeover(allowed, for: id)
        }
    }
    private func updateDevice(_ applied: Bool, _ syncHost: () async -> Void) async -> Bool {
        guard applied else {
            if let error = bridge.lastError { problem = error.localizedDescription }
            return false
        }
        problem = nil
        await syncHost()
        return true
    }

    // MARK: - Actions - Hosting

    func setHosting(_ isOn: Bool) async {
        guard let hosting else { return }
        UserDefaults.standard.set(isOn, forKey: Self.hostingPreferenceKey)
        if isOn {
            do {
                try await hosting.start()
                problem = nil
            } catch { problem = error.localizedDescription }
        } else {
            await hosting.stop()
        }
        isHosting = hosting.isHosting
    }
    /// Stops hosting for this run only and closes outbound links without changing the saved preference.
    func suspendHosting() async {
        isSyncing = false
        followMacs()
        stopLinking()
        await hosting?.stop()
        await bridge.closeAll()
        isHosting = false
    }
    func makeInvite(access: BrowserDeviceLinkAccess = .askAndTabs) async -> BrowserDeviceInvite? {
        guard let hosting, hosting.isHosting else { return nil }
        return await hosting.beginPairing(access: access)
    }

    // MARK: - Actions - Tabs

    func tabs(on id: UUID) async throws -> [BrowserRemoteTab] { try await bridge.tabs(on: id) }
    func sendTab(_ link: BrowserCopiedLink, title: String?, to id: UUID) async throws {
        guard let address = link.url?.absoluteString else { return }
        try await bridge.sendTab(address: address, title: title, to: id)
    }

    // MARK: - Actions - State

    private func refresh() {
        let connected = hosting?.connected ?? []
        paired = bridge.pairedDevices.map {
            var device = $0
            device.isConnected = device.isConnected || connected.contains(device.id)
            return device
        }
        isHosting = hosting?.isHosting ?? false
        followMacs()
    }
}
