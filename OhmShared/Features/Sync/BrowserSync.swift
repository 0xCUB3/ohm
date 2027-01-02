import Foundation
import Network
import Observation

/// Keeps Spaces, tabs and history the same on the person's devices, behind one
/// switch. It holds the choice, has iCloud and the linked devices follow it,
/// and says how the two stand together. Both may carry the same change: the
/// core merges by version, so whichever comes second changes nothing.
@Observable
@MainActor
final class BrowserSync {
    // MARK: - Static Variables

    static let choiceKey = "ohm.sync"
    /// The switch direct sync had to itself, read once.
    private static let directSyncKey = "ohm.deviceLink.peerSync"

    // MARK: - Variables

    private(set) var choice: BrowserSyncChoice

    /// The person's other devices with tabs open, the one used last first.
    private(set) var devices: [DeviceTabs] = []

    /// The parts of what syncs that this device keeps to itself.
    private(set) var partsKeptHere: [SyncPart]

    /// How sync stands, for the switch, the status line and what it asks.
    var state: BrowserSyncState {
        guard isOnline else {
            return .over([.waiting(.network)] + deviceStates.filter { $0 == .upToDate }, choice: choice)
        }
        return .over(deviceStates + (choice.usesICloud ? [cloud.state] : []), choice: choice)
    }

    private var deviceStates: [BrowserSyncState] { ohm.intelligence?.deviceLink.syncStates ?? [] }
    private var isOnline = true

    @ObservationIgnored let core: OhmKernel
    @ObservationIgnored let cloud: BrowserCloudSyncController
    @ObservationIgnored private let ohm: OhmIntelligenceHost
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var syncedDefaults: BrowserSyncedDefaults?

    // MARK: - Initializers

    init(
        core: OhmKernel, cloud: BrowserCloudSyncController, ohm: OhmIntelligenceHost,
        defaults: UserDefaults = BrowserLaunchEnvironment.current.deviceDefaults
    ) {
        self.core = core
        self.cloud = cloud
        self.ohm = ohm
        self.defaults = defaults
        partsKeptHere = (try? core.query(SyncPartsKeptHere()).parts) ?? []
        if let saved = defaults.string(forKey: Self.choiceKey).flatMap(BrowserSyncChoice.init) {
            choice = saved
        } else {
            choice = BrowserSyncChoice(
                iCloud: cloud.isEnabled, direct: defaults.bool(forKey: Self.directSyncKey),
                hasLinkedDevices: OhmDeviceLinkBridge.hasDevices)
            defaults.set(choice.rawValue, forKey: Self.choiceKey)
        }
        cloud.isEnabled = choice.usesICloud
        ohm.onActivate = { [weak self] in self?.adopt($0.deviceLink) }
    }

    // MARK: - Actions - Choosing

    /// Turns sync on with everything it can use, or off.
    func setOn(_ isOn: Bool) {
        if isOn != choice.syncs { choose(isOn ? .on : .off) }
    }

    /// Has sync take in the linked devices, as linking one does, when it is on
    /// and left them out.
    func includeDevices() {
        if choice == .withoutDevices { choose(.on) }
    }

    /// Has this device sync `part`, or keep it to itself. Nothing is deleted
    /// anywhere, and a part that is back on catches up.
    func setSyncs(_ part: SyncPart, _ syncs: Bool) {
        guard (try? core.send(SetSyncPart(part: part, syncs: syncs))) != nil else { return }
        partsKeptHere.removeAll { $0 == part }
        if !syncs { partsKeptHere.append(part) }
        if syncs, choice.usesICloud {
            // iCloud gives each change once, so what passed by meanwhile is asked for anew.
            cloud.isEnabled = false
            cloud.isEnabled = true
        }
        localChangesDidStage()
    }

    private func choose(_ choice: BrowserSyncChoice) {
        self.choice = choice
        defaults.set(choice.rawValue, forKey: Self.choiceKey)
        cloud.isEnabled = choice.usesICloud
        followDevices()
        listDevices()
    }

    // MARK: - Actions - Following

    /// Starts syncing, and tries again whenever the network comes back.
    func start() async {
        guard watching == nil else { return }
        let paths = AsyncStream { continuation in
            network.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
            network.start(queue: .global(qos: .utility))
        }
        watching = Task { [weak self] in
            for await isOnline in paths {
                guard let self else { return }
                let cameBack = isOnline && !self.isOnline
                self.isOnline = isOnline
                if cameBack { self.refresh() }
            }
        }
        if BrowserLaunchEnvironment.current.ownsAppDefaults { syncedDefaults = BrowserSyncedDefaults(core: core) }
        let core = core
        let device = await OhmDeviceLinkBridge.thisDevice()
        _ = try? await Task.detached(priority: .utility) {
            try core.deliver(NameSyncDevice(name: device.name, symbol: device.kind.symbolName))
        }.value
        followDevices()
        listDevices()
        await cloud.start()
    }

    /// Looks for what changed elsewhere, as the person comes back to Ohm or
    /// the device wakes. Links a sleep broke are dialed anew.
    func refresh() {
        guard choice.syncs, watching != nil else { return }
        Task { await cloud.refresh() }
        ohm.intelligence?.deviceLink.refreshSync()
    }

    /// The core staged something in its journal, here or from another device.
    func localChangesDidStage() {
        Task { await cloud.localChangesDidStage() }
        ohm.intelligence?.deviceLink.localChangesDidStage()
        listDevices()
    }

    // MARK: - Actions - Tabs on other devices

    /// The other devices with tabs open in the Space `id` names, each with those.
    func devices(in id: UUID) -> [DeviceTabs] {
        devices.compactMap { device in
            let tabs = device.tabs.filter { $0.spaceID == id }
            return tabs.isEmpty ? nil : DeviceTabs(device: device.device, tabs: tabs)
        }
    }

    /// Closes `tab` on the device it is open on, which does so once it hears.
    func close(_ tab: TabElsewhere) {
        let core = core
        Task.detached(priority: .userInitiated) { _ = try? core.deliver(CloseTabOnOtherDevice(tabID: tab.id)) }
    }

    /// Reads the other devices' tabs from the journal, once however many
    /// changes ask for it meanwhile.
    private func listDevices() {
        guard listing == nil else { return }
        let core = core
        listing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            self?.listing = nil
            let listed =
                self?.choice.syncs == true
                ? await Task.detached(priority: .utility) { try? core.query(TabsOnOtherDevices()).devices }.value : []
            if let self, let listed, listed != self.devices { self.devices = listed }
        }
    }

    /// Has the linked devices follow the choice. Nothing starts for a person
    /// who linked none.
    private func followDevices() {
        if let deviceLink = ohm.intelligence?.deviceLink {
            deviceLink.setSyncing(choice.usesDevices)
        } else if choice.usesDevices, OhmDeviceLinkBridge.hasDevices {
            ohm.activate()
        }
    }

    private func adopt(_ deviceLink: DeviceLinkSessionStore) {
        deviceLink.onLink = { [weak self] in self?.includeDevices() }
        deviceLink.setSyncing(choice.usesDevices)
    }
}

extension BrowserCloudSyncController {
    /// How syncing through iCloud stands.
    var state: BrowserSyncState {
        Self.state(for: status, conflict: conflict, localErrorDescription: localErrorDescription)
    }

    static func state(
        for status: CloudSyncStatus, conflict: CloudContentComparison? = nil, localErrorDescription: String? = nil
    ) -> BrowserSyncState {
        guard status.isEnabled else { return .off }
        if conflict != nil { return .needsYou(.chooseCopy) }
        switch status.problem {
        case .notConfigured, .entitlementMissing: return .needsYou(.linkDevice)
        case .localChangesUnsaved: return .needsYou(.unsavedChanges(localErrorDescription ?? ""))
        default: break
        }
        if let failure = status.failureMessage { return .waiting(.iCloud(failure)) }
        if status.requiresAppUpdate { return .needsYou(.updateApp) }
        if status.cloudDataRemoved { return .needsYou(.iCloudErased) }
        switch status.phase {
        case .ready: return .upToDate
        case .waitingToUpload: return .pendingUploads
        case .checking: return .checking
        case .waitingForAccount:
            switch status.account {
            case .noAccount: return .needsYou(.signInToICloud)
            case .restricted: return .needsYou(.iCloudNotAllowed)
            default: return .waiting(.iCloud(nil))
            }
        case .failed: return .waiting(.iCloud(nil))
        case .disabled: return .off
        case .syncing: return .syncing
        default: return .checking
        }
    }
}
