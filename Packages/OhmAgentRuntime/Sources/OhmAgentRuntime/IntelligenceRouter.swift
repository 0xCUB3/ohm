import Darwin
import Foundation
import OhmCore

public enum IntelligenceRoutingError: Error, Sendable, Equatable, CustomStringConvertible {
    case noHarnessAvailable(keepOnThisMac: Bool)
    case localOnlyBlocked(HarnessKind)
    case preferredUnavailable(HarnessKind)

    public var description: String {
        switch self {
        case .noHarnessAvailable(keepOnThisMac: true):
            "No on-device model is available, and this request has to stay on this Mac. Turn on Apple Intelligence or use a regular Space."
        case .noHarnessAvailable(keepOnThisMac: false):
            "No AI agent is available. Install Claude Code or Codex, or turn on Apple Intelligence (see `ohm doctor`)."
        case .localOnlyBlocked(let kind):
            "\(kind.displayName) runs in the cloud, so it can't handle a request that has to stay on this Mac (Private Space or --harness local)."
        case .preferredUnavailable(let kind):
            "\(kind.displayName) isn't available on this Mac."
        }
    }
}

extension HarnessKind {
    public var displayName: String {
        switch self {
        case .foundationModels: "Apple Intelligence"
        case .swiftLite: "Swift Lite"
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .acp: "The ACP agent"
        }
    }
}

/// Manages active harness child workers and process groups via the proven `OhmCore.HarnessLifecycleGate`.
public actor HarnessSupervisor {
    public private(set) var lifecycleGate: HarnessLifecycleGate
    private var activeTransports: [UUID: any HarnessTransport] = [:]
    private var ownedPGIDs: [UUID: pid_t] = [:]

    public init(maxChildren: Int = 3) {
        self.lifecycleGate = HarnessLifecycleGate(maxChildren: maxChildren)
    }

    @discardableResult
    public func spawnChild(
        id: UUID = UUID(),
        transport: (any HarnessTransport)? = nil,
        processGroupID: pid_t? = nil
    ) -> Bool {
        guard lifecycleGate.activeChildren < lifecycleGate.maxChildren else {
            return false
        }
        lifecycleGate.spawnChild()
        if let transport {
            activeTransports[id] = transport
        }
        if let processGroupID, processGroupID > 0 {
            ownedPGIDs[id] = processGroupID
        }
        return true
    }

    /// Called once the child's event stream has ended. The transport has already reaped its process (or parked
    /// a warm ACP session its caller owns), so stopping it here would kill resumable sessions; only free the slot.
    public func finishChild(id: UUID) {
        activeTransports.removeValue(forKey: id)
        ownedPGIDs.removeValue(forKey: id)
        lifecycleGate.finishChild()
    }

    public func bindChannel() {
        lifecycleGate.bindChannel()
    }

    @discardableResult
    public func dispatchTurn() -> Bool {
        lifecycleGate.dispatchTurn()
        return lifecycleGate.turnDispatched
    }

    public func beginApproval() {
        lifecycleGate.beginApproval()
    }

    public func finishApproval() {
        lifecycleGate.finishApproval()
    }

    public func beginTask() {
        lifecycleGate.beginTask()
    }

    public func finishTask() {
        lifecycleGate.finishTask()
    }

    @discardableResult
    public func attemptIdleReap() async -> Bool {
        lifecycleGate.attemptIdleReap()
    }

    /// Invoked on `⌥⌘.` hardware stop: terminates all owned harness transports and process groups cleanly.
    public func forceKillAll() async {
        let transports = Array(activeTransports.values)
        activeTransports.removeAll()
        let pgids = Array(ownedPGIDs.values)
        ownedPGIDs.removeAll()

        for transport in transports {
            await transport.stop()
        }
        for pgid in pgids where pgid > 0 {
            _ = kill(-pgid, SIGTERM)
            usleep(50_000)
            _ = kill(-pgid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(pgid, &status, WNOHANG)
        }
        lifecycleGate.forceKillAll()
    }
}

/// Single choke point choosing the harness from `(modelTier, keepOnThisMac, preferredHarness, availableHarnesses)`
/// and enforcing `ScopeTaintGate`, `HarnessLifecycleGate`, and `SpendLedger` integer microcurrency caps.
public actor IntelligenceRouter {
    public let spendLedger: SpendLedger
    public let supervisor: HarnessSupervisor
    public private(set) var lastScopeTaintGate = ScopeTaintGate()

    public init(
        spendLedger: SpendLedger = SpendLedger(),
        maxChildren: Int = 3
    ) {
        self.spendLedger = spendLedger
        self.supervisor = HarnessSupervisor(maxChildren: maxChildren)
    }

    public func selectHarness(
        modelTier: ModelTier,
        keepOnThisMac: Bool,
        preferredHarness: HarnessKind? = nil,
        availableHarnesses: Set<HarnessKind>,
        localSwiftLiteIsLoopbackOllama: Bool = false,
        isPrivateSpace: Bool = false,
        requirePreferred: Bool = false
    ) throws -> HarnessKind {
        var taintGate = ScopeTaintGate()
        taintGate.configure(
            attachedTabs: isPrivateSpace ? 0 : 1,
            isPrivate: isPrivateSpace,
            keepOnThisMac: keepOnThisMac
        )
        taintGate.requestCloudDispatch()
        lastScopeTaintGate = taintGate

        if !taintGate.cloudDispatchAllowed {
            if let preferred = preferredHarness {
                switch preferred {
                case .foundationModels:
                    if availableHarnesses.contains(.foundationModels) { return .foundationModels }
                case .swiftLite:
                    if localSwiftLiteIsLoopbackOllama && availableHarnesses.contains(.swiftLite) { return .swiftLite }
                    if !localSwiftLiteIsLoopbackOllama {
                        throw IntelligenceRoutingError.localOnlyBlocked(preferred)
                    }
                case .claudeCode, .codex, .acp:
                    throw IntelligenceRoutingError.localOnlyBlocked(preferred)
                }
                if requirePreferred { throw IntelligenceRoutingError.preferredUnavailable(preferred) }
            }
            if availableHarnesses.contains(.foundationModels) {
                return .foundationModels
            }
            if localSwiftLiteIsLoopbackOllama && availableHarnesses.contains(.swiftLite) {
                return .swiftLite
            }
            throw IntelligenceRoutingError.noHarnessAvailable(keepOnThisMac: keepOnThisMac || isPrivateSpace)
        }

        if let preferred = preferredHarness {
            if availableHarnesses.contains(preferred) { return preferred }
            if requirePreferred { throw IntelligenceRoutingError.preferredUnavailable(preferred) }
        }

        let priority: [HarnessKind]
        switch modelTier {
        case .fast:
            priority = [.foundationModels, .claudeCode, .codex, .acp, .swiftLite]
        case .auto, .smart, .best:
            priority = [.claudeCode, .codex, .acp, .foundationModels, .swiftLite]
        }

        for candidate in priority where availableHarnesses.contains(candidate) {
            return candidate
        }
        throw IntelligenceRoutingError.noHarnessAvailable(keepOnThisMac: false)
    }

    public func selectHarness(
        selection: AskModelSelection,
        keepOnThisMac: Bool,
        availableHarnesses: Set<HarnessKind>,
        localSwiftLiteIsLoopbackOllama: Bool = false,
        isPrivateSpace: Bool = false
    ) throws -> HarnessKind {
        try selectHarness(
            modelTier: .auto,
            keepOnThisMac: keepOnThisMac,
            preferredHarness: selection.engine,
            availableHarnesses: availableHarnesses,
            localSwiftLiteIsLoopbackOllama: localSwiftLiteIsLoopbackOllama,
            isPrivateSpace: isPrivateSpace,
            requirePreferred: selection.engine != nil
        )
    }

    public func reserveBudget(estimatedMicros: Int64) async throws -> SpendReservation {
        try await spendLedger.reserve(estimatedMicros: estimatedMicros)
    }

    public func settleBudget(reservation: SpendReservation, actualMicros: Int64) async {
        await spendLedger.settle(reservation: reservation, actualMicros: actualMicros)
    }

    public func releaseBudget(reservation: SpendReservation) async {
        await spendLedger.release(reservation: reservation)
    }

    public func spawnChild(
        id: UUID = UUID(),
        transport: (any HarnessTransport)? = nil,
        processGroupID: pid_t? = nil
    ) async -> Bool {
        await supervisor.spawnChild(id: id, transport: transport, processGroupID: processGroupID)
    }

    public func bindChannel() async {
        await supervisor.bindChannel()
    }

    @discardableResult
    public func dispatchTurn() async -> Bool {
        await supervisor.dispatchTurn()
    }

    public func beginApproval() async {
        await supervisor.beginApproval()
    }

    public func finishApproval() async {
        await supervisor.finishApproval()
    }

    public func beginTask() async {
        await supervisor.beginTask()
    }

    public func finishTask() async {
        await supervisor.finishTask()
    }

    @discardableResult
    public func attemptIdleReap() async -> Bool {
        await supervisor.attemptIdleReap()
    }

    public func forceKillAll() async {
        await supervisor.forceKillAll()
    }

    public func lifecycleGateState() async -> HarnessLifecycleGate {
        await supervisor.lifecycleGate
    }

    /// Executes `transport` under full `SpendLedger` reservation/settlement and `HarnessSupervisor`
    /// (`bindChannel`, `dispatchTurn`, `spawnChild`, `beginTask`, `finishTask`, `finishChild`, `attemptIdleReap`).
    public func runSupervised(
        transport: any HarnessTransport,
        request: HarnessRequest,
        estimatedMicros: Int64 = 50_000,
        onEvent: (@Sendable (HarnessEvent) async -> Void)? = nil
    ) async throws -> Int64 {
        let reservation = try await reserveBudget(estimatedMicros: estimatedMicros)
        var settledOrReleased = false
        var observedCostMicros: Int64 = 0
        var sawFailure = false

        let childID = UUID()
        await bindChannel()
        guard await dispatchTurn(),
              await spawnChild(id: childID, transport: transport) else {
            await releaseBudget(reservation: reservation)
            settledOrReleased = true
            _ = await attemptIdleReap()
            throw IntelligenceRoutingError.noHarnessAvailable(keepOnThisMac: request.policyContext.keepOnThisMac)
        }
        await beginTask()

        defer {
            // Note: async cleanup is handled below before returning/throwing; Swift defer is synchronous.
            _ = settledOrReleased
        }

        let stream = await transport.start(request: request)
        for await event in stream {
            switch event {
            case .usage(_, _, let costMicros):
                observedCostMicros += max(0, costMicros)
            case .failed:
                sawFailure = true
            default:
                break
            }
            if let onEvent {
                await onEvent(event)
            }
        }

        await finishTask()
        await supervisor.finishChild(id: childID)
        if sawFailure && observedCostMicros == 0 {
            await releaseBudget(reservation: reservation)
        } else {
            await settleBudget(reservation: reservation, actualMicros: observedCostMicros)
        }
        settledOrReleased = true
        _ = await attemptIdleReap()
        return observedCostMicros
    }
}
