import OhmAgentRuntime
import SwiftUI

/// The devices of this Mac as a dock takes and gives them up.
protocol OrbitDeviceLeasing: Sendable {
    func devices(rescanning: Bool) async -> OhmDeviceDiscoveryReport
    func takeDevice(_ id: String) async throws -> OhmDeviceInfo
    func giveUpDevice(_ id: String) async
}

extension OhmDeviceController: OrbitDeviceLeasing {
    func devices(rescanning: Bool) async -> OhmDeviceDiscoveryReport { await listDevices(forceRefresh: rescanning) }
    func takeDevice(_ id: String) async throws -> OhmDeviceInfo {
        try await openOrAttach(id: id, owner: OrbitDeviceDockView.leaseOwner, asViewer: true).device
    }
    func giveUpDevice(_ id: String) { releaseLease(deviceID: id, owner: OrbitDeviceDockView.leaseOwner) }
}

/// Where a window shows its device: this Mac's own, or one another Mac streams, which goes before it. The card over the
/// page and the dock beside it both go by `presentation(in:ask:)`, so only one of them ever shows a device, and
/// `OrbitMacShellView.body` never invalidates as it moves between them.
@Observable
@MainActor
final class OrbitDeviceDockState {
    // MARK: - Types

    enum Source {
        case local
        case remote(OrbitDeviceRemoteContext)

        var remote: OrbitDeviceRemoteContext? { if case .remote(let context) = self { context } else { nil } }
    }

    enum Presentation {
        case hidden
        /// The small card over Ask, or over the page where Ask is closed.
        case compact(Source)
        /// The dock beside the page.
        case expanded(Source)

        var compactSource: Source? { if case .compact(let source) = self { source } else { nil } }
        var expandedSource: Source? { if case .expanded(let source) = self { source } else { nil } }
        var remote: OrbitDeviceRemoteContext? { (compactSource ?? expandedSource)?.remote }
    }

    private enum Size {
        case compact
        case expanded
    }

    // MARK: - Variables

    var activeDevice: OhmDeviceInfo? { didSet { if activeDevice != nil { openError = nil } } }
    private(set) var requestedDeviceID: String?
    private(set) var openError: (deviceID: String, message: String)?
    var hasAgentLease = false
    /// This Mac's device, or nil while it is closed. It keeps its size while another Mac's goes before it.
    private var localSize: Size?
    private var remoteSize = Size.expanded
    /// Counts what replaces or ends an opening or a search for devices, so that a late one changes nothing.
    @ObservationIgnored private var generation: UInt64 = 0
    /// The last device given up. The next is taken after it, or giving one up late could take it from who opened it again.
    @ObservationIgnored private var givingUp: Task<Void, Never>?
    @ObservationIgnored private let leases: any OrbitDeviceLeasing

    // MARK: - Initializers

    init(leases: any OrbitDeviceLeasing = OhmDeviceController.shared) { self.leases = leases }

    // MARK: - Actions - Presentation

    /// What the window shows now. A locked Space shows none, and neither does Ohm without AI.
    func presentation(in model: BrowserRootModel, ask: AskSessionStore?) -> Presentation {
        guard OhmAIFeatures.shared.isEnabled, !model.selectedSpaceIsLocked else { return .hidden }
        if let ask, let session = Self.remoteSession(in: model, ask: ask), let device = session.remoteDevice {
            let source = Source.remote(
                OrbitDeviceRemoteContext(
                    sessionID: session.id, controller: ask.takeover, device: device, hostName: session.hostName))
            return remoteSize == .compact ? .compact(source) : .expanded(source)
        }
        return localSize.map { $0 == .compact ? .compact(.local) : .expanded(.local) } ?? .hidden
    }

    func expand(_ source: Source) { resize(source, to: .expanded) }
    func collapse(_ source: Source) { resize(source, to: .compact) }

    /// Opens the dock, brings a card into it, or puts it away.
    func toggle(in model: BrowserRootModel, ask: AskSessionStore?) {
        guard OhmAIFeatures.shared.isEnabled, !model.selectedSpaceIsLocked else { return }
        switch presentation(in: model, ask: ask) {
        case .hidden:
            localSize = .expanded
            open(deviceID: nil)
        case .compact(let source): expand(source)
        case .expanded(let source): close(source, in: model, ask: ask)
        }
    }

    private func resize(_ source: Source, to size: Size) {
        if source.remote != nil {
            remoteSize = size
        } else if localSize != nil {
            localSize = size
        }
    }

    /// The device session of another Mac this window has claimed.
    private static func remoteSession(in model: BrowserRootModel, ask: AskSessionStore) -> AskLiveSession? {
        ask.liveSession.flatMap {
            $0.opensInDevicePanel && ask.takeover.isShowing($0, in: model.windowID) ? $0 : nil
        }
    }

    // MARK: - Actions - Devices

    /// Opens a device of this Mac at the size the last one has, or as a card. The last one stays until then.
    func open(deviceID: String?, openedByAgent: Bool = false) {
        generation &+= 1
        let opening = generation
        openError = nil
        requestedDeviceID = deviceID?.isEmpty == false ? deviceID : nil
        if openedByAgent { hasAgentLease = true }
        localSize = localSize ?? .compact
        guard let deviceID = requestedDeviceID else { return }
        Task { [leases, givingUp] in
            await givingUp?.value
            guard generation == opening else { return }
            do {
                let device = try await leases.takeDevice(deviceID)
                guard generation == opening else { return giveUpUnlessWanted(device.id, requestedAs: deviceID) }
                let last = activeDevice?.id
                (activeDevice, requestedDeviceID) = (device, nil)
                if let last { giveUpUnlessWanted(last) }
            } catch {
                guard generation == opening else { return }
                (requestedDeviceID, openError) = (nil, (deviceID, error.localizedDescription))
                giveUpUnlessWanted(deviceID)
            }
        }
    }

    /// Opens the device a person picked, unless the dock closed under the menu they picked it from.
    func pick(_ deviceID: String) { if localSize != nil { open(deviceID: deviceID) } }

    /// The devices of this Mac. A dock that still has none by the time they are found opens the first one running.
    func findDevices(rescanning: Bool) async -> OhmDeviceDiscoveryReport {
        let search = generation
        let report = await leases.devices(rescanning: rescanning)
        if !Task.isCancelled, generation == search, localSize != nil, activeDevice == nil, requestedDeviceID == nil,
            openError == nil, let running = report.devices.first(where: { $0.isBooted && $0.platform != .iosPhysical })
        {
            open(deviceID: running.id)
        }
        return report
    }

    /// Lets go of a device shut down from the dock, unless another took its place meanwhile.
    func forget(_ deviceID: String) {
        guard activeDevice?.id == deviceID else { return }
        (activeDevice, hasAgentLease) = (nil, false)
    }

    /// Gives a device up unless the dock shows it or is opening it again, which has it for the same owner.
    private func giveUpUnlessWanted(_ deviceID: String, requestedAs requestID: String? = nil) {
        let wanted = [activeDevice?.id, requestedDeviceID].compactMap { $0 }
        guard !wanted.contains(deviceID), !wanted.contains(where: { $0 == requestID }) else { return }
        givingUp = Task { [leases, givingUp] in
            await givingUp?.value
            await leases.giveUpDevice(deviceID)
        }
    }

    func retry(_ deviceID: String) { open(deviceID: deviceID, openedByAgent: hasAgentLease) }

    /// Puts `source` away, or everything without one. Another Mac's session ends, and leaves this Mac's device where it
    /// was. This Mac's own gives up its lease.
    func close(_ source: Source? = nil, in model: BrowserRootModel, ask: AskSessionStore?) {
        if let ask, let session = Self.remoteSession(in: model, ask: ask),
            source.map({ $0.remote?.sessionID == session.id }) ?? true
        {
            ask.dismiss(session)
        }
        if source == nil || source?.remote != nil { remoteSize = .expanded }
        guard source?.remote == nil else { return }
        generation &+= 1
        let last = activeDevice?.id
        (localSize, activeDevice, requestedDeviceID, openError, hasAgentLease) = (nil, nil, nil, nil, false)
        if let last { giveUpUnlessWanted(last) }
    }

    func refreshAgentLease() async {
        guard localSize != nil, let id = activeDevice?.id else { return }
        let report = await leases.devices(rescanning: true)
        guard !Task.isCancelled, localSize != nil, activeDevice?.id == id else { return }
        hasAgentLease = report.activeLeases[id]?.contains(where: { $0 != OrbitDeviceDockView.leaseOwner }) == true
    }

    /// Starts the session of another Mac's device as it comes to this window, in the dock.
    func start(_ remote: OrbitDeviceRemoteContext?, ask: AskSessionStore?) {
        guard let remote, let session = ask?.liveSession, session.id == remote.sessionID else { return }
        remoteSize = .expanded
        remote.controller.start(session)
    }
}
