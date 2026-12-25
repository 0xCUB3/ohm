import Foundation
import Testing

@testable import OhmCore

@Suite("Device Host Load & Offload Routing")
struct DeviceHostLoadTests {
    @Test("isOverloaded triggers on CPU ratio, memory pressure, or turn saturation")
    func overloadThresholds() {
        #expect(
            !DeviceHostLoad(loadRatio: 0.84, memoryPressure: .normal, activeTurns: 3, maxConcurrentTurns: 4)
                .isOverloaded)
        #expect(
            DeviceHostLoad(loadRatio: 0.85, memoryPressure: .normal, activeTurns: 0, maxConcurrentTurns: 4)
                .isOverloaded)
        #expect(
            DeviceHostLoad(loadRatio: 0.1, memoryPressure: .warning, activeTurns: 0, maxConcurrentTurns: 4)
                .isOverloaded)
        #expect(
            DeviceHostLoad(loadRatio: 0.1, memoryPressure: .critical, activeTurns: 0, maxConcurrentTurns: 4)
                .isOverloaded)
        #expect(
            DeviceHostLoad(loadRatio: 0.1, memoryPressure: .normal, activeTurns: 4, maxConcurrentTurns: 4)
                .isOverloaded)
    }

    @Test("routingScore orders idle healthy hosts below busy, overloaded, and memory-pressured hosts")
    func routingScoreOrdering() {
        let idle = DeviceHostLoad(loadRatio: 0.1, memoryPressure: .normal, activeTurns: 0, maxConcurrentTurns: 4)
        let busyHealthy = DeviceHostLoad(loadRatio: 0.6, memoryPressure: .normal, activeTurns: 2, maxConcurrentTurns: 4)
        let cpuHot = DeviceHostLoad(loadRatio: 0.9, memoryPressure: .normal, activeTurns: 0, maxConcurrentTurns: 4)
        let saturated = DeviceHostLoad(loadRatio: 0.1, memoryPressure: .normal, activeTurns: 4, maxConcurrentTurns: 4)
        let warn = DeviceHostLoad(loadRatio: 0.1, memoryPressure: .warning, activeTurns: 0, maxConcurrentTurns: 4)
        let critical = DeviceHostLoad(loadRatio: 0.1, memoryPressure: .critical, activeTurns: 0, maxConcurrentTurns: 4)

        #expect(idle.routingScore < busyHealthy.routingScore)
        #expect(busyHealthy.routingScore < cpuHot.routingScore)
        #expect(busyHealthy.routingScore < saturated.routingScore)
        #expect(cpuHot.routingScore < warn.routingScore)
        #expect(warn.routingScore < critical.routingScore)
    }

    @Test("broadcastKey ignores volatile loadRatio and sampledAt jitter while keeping state shifts")
    func broadcastKeyNormalization() {
        let a = DeviceHostLoad(
            loadRatio: 0.21, memoryPressure: .normal, activeTurns: 1, maxConcurrentTurns: 4,
            sampledAt: Date(timeIntervalSince1970: 100))
        let b = DeviceHostLoad(
            loadRatio: 0.68, memoryPressure: .normal, activeTurns: 1, maxConcurrentTurns: 4,
            sampledAt: Date(timeIntervalSince1970: 200))
        let hot = DeviceHostLoad(
            loadRatio: 0.92, memoryPressure: .normal, activeTurns: 1, maxConcurrentTurns: 4,
            sampledAt: Date(timeIntervalSince1970: 200))
        #expect(a.broadcastKey == b.broadcastKey)
        #expect(a.broadcastKey != hot.broadcastKey)
    }

    @Test("selectOffloadTarget enforces privacy, lock, local folder, scope, overload, and provider invariants")
    func offloadSafetyInvariants() {
        let bestID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let busierID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let tabsOnlyID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let overloadedID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
        let noProviderID = UUID(uuidString: "00000000-0000-0000-0000-000000000005")!

        let healthyFast = DeviceHostLoad(loadRatio: 0.1, memoryPressure: .normal, activeTurns: 0, maxConcurrentTurns: 4)
        let healthyBusier = DeviceHostLoad(
            loadRatio: 0.5, memoryPressure: .normal, activeTurns: 1, maxConcurrentTurns: 4)
        let overloaded = DeviceHostLoad(
            loadRatio: 0.95, memoryPressure: .warning, activeTurns: 3, maxConcurrentTurns: 4)

        let candidates: [DeviceHostLoad.OffloadCandidate] = [
            .init(
                id: tabsOnlyID, hasAskAndTabsScope: false, isReachable: true, load: healthyFast,
                hasReadyProvider: true),
            .init(
                id: overloadedID, hasAskAndTabsScope: true, isReachable: true, load: overloaded,
                hasReadyProvider: true),
            .init(
                id: noProviderID, hasAskAndTabsScope: true, isReachable: true, load: healthyFast,
                hasReadyProvider: false),
            .init(
                id: busierID, hasAskAndTabsScope: true, isReachable: true, load: healthyBusier,
                hasReadyProvider: true),
            .init(
                id: bestID, hasAskAndTabsScope: true, isReachable: true, load: healthyFast,
                hasReadyProvider: true),
        ]

        #expect(
            DeviceHostLoad.selectOffloadTarget(
                isPrivateSpace: true, isLockedSpace: false, hasLocalFolder: false, candidates: candidates) == nil)
        #expect(
            DeviceHostLoad.selectOffloadTarget(
                isPrivateSpace: false, isLockedSpace: true, hasLocalFolder: false, candidates: candidates) == nil)
        #expect(
            DeviceHostLoad.selectOffloadTarget(
                isPrivateSpace: false, isLockedSpace: false, hasLocalFolder: true, candidates: candidates) == nil)

        #expect(
            DeviceHostLoad.selectOffloadTarget(
                isPrivateSpace: false, isLockedSpace: false, hasLocalFolder: false, candidates: candidates) == bestID)

        let blockedOnly = candidates.filter { $0.id != bestID && $0.id != busierID }
        #expect(
            DeviceHostLoad.selectOffloadTarget(
                isPrivateSpace: false, isLockedSpace: false, hasLocalFolder: false, candidates: blockedOnly) == nil)
    }

    @Test("RemoteProviderSettingsSnapshot decodes legacy JSON without hostLoad and preserves it on redaction")
    func snapshotBackwardsCompatibilityAndRedaction() throws {
        let legacyJSON = Data(#"{"checkedAt":0,"providers":[],"catalog":[]}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(RemoteProviderSettingsSnapshot.self, from: legacyJSON)
        #expect(decodedLegacy.hostLoad == nil)

        let load = DeviceHostLoad(
            loadRatio: 0.35, memoryPressure: .normal, activeTurns: 1, maxConcurrentTurns: 4,
            sampledAt: Date(timeIntervalSince1970: 1_760_000_000))
        let snapshot = RemoteProviderSettingsSnapshot(providers: [], catalog: []).with(hostLoad: load)
        let redacted = snapshot.redactedForRemote()
        #expect(redacted.hostLoad == load)
        let roundTripped = try JSONDecoder().decode(
            RemoteProviderSettingsSnapshot.self, from: JSONEncoder().encode(redacted))
        #expect(roundTripped.hostLoad == load)
    }
}
