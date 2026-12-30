import Foundation
import OhmAgentRuntime

/// The devices of this Mac as the docks of every window take and give them up together.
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

/// Which windows' docks have which devices. To the device controller they are all one owner, which an agent may take a
/// device over from, so a device is given up only once no dock has it.
@MainActor
final class OrbitDeviceLeases {
    // MARK: - Static Variables

    static let shared = OrbitDeviceLeases(source: OhmDeviceController.shared)

    // MARK: - Variables

    private let source: any OrbitDeviceLeasing
    /// The docks that have each device.
    private var docks: [String: Set<UUID>] = [:]
    /// The devices no dock has any more. They stay taken while any dock opens one, which can be the same device under
    /// another name.
    private var unclaimed: Set<String> = []
    private var openings = 0
    private var givingUp: Task<Void, Never>?

    // MARK: - Initializers

    init(source: any OrbitDeviceLeasing) { self.source = source }

    // MARK: - Actions

    func devices(rescanning: Bool) async -> OhmDeviceDiscoveryReport { await source.devices(rescanning: rescanning) }

    /// Takes a device for `dock`, which has it until it settles on another. It waits for the ones being given up, or
    /// that could end what it takes.
    func take(_ id: String, for dock: UUID) async throws -> OhmDeviceInfo {
        openings += 1
        defer {
            openings -= 1
            giveUpUnclaimed()
        }
        await givingUp?.value
        let device = try await source.takeDevice(id)
        docks[device.id, default: []].insert(dock)
        return device
    }

    /// Leaves `dock` with `deviceID` alone, or with none.
    func settle(_ dock: UUID, on deviceID: String?) {
        for id in docks.keys where id != deviceID {
            guard docks[id]?.remove(dock) != nil, docks[id]?.isEmpty == true else { continue }
            docks[id] = nil
            unclaimed.insert(id)
        }
        giveUpUnclaimed()
    }

    private func giveUpUnclaimed() {
        guard openings == 0, !unclaimed.isEmpty else { return }
        let ids = unclaimed.filter { docks[$0] == nil }
        unclaimed = []
        givingUp = Task { [source, givingUp] in
            await givingUp?.value
            for id in ids { await source.giveUpDevice(id) }
        }
    }
}
