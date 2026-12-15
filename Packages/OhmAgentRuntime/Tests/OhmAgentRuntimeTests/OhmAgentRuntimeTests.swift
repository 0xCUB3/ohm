import Darwin
import Foundation
import ImageIO
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization
import Testing
@testable import OhmAgentRuntime

actor MockBrowserBridge: OhmBrowserBridge {
    private var tabs: [AgentTabSummary]
    private var activeID: UUID?
    private var generation = 0
    var recordedActions: [(tabID: UUID, ref: String, action: String, text: String?)] = []
    var recordedClearFirst: [Bool] = []
    var recordedPointClicks: [(tabID: UUID, x: Double, y: Double)] = []
    var recordedDrags: [(tabID: UUID, fromX: Double, fromY: Double, toX: Double, toY: Double, steps: Int)] = []
    var snapshotCallCount = 0
    var recordedNavigations: [(tabID: UUID, action: String, url: URL?)] = []
    var recordedWebMCPCalls: [(tabID: UUID, name: String, argumentsJSON: String)] = []
    var webMCPTools: [WebMCPToolDescriptor] = [
        WebMCPToolDescriptor(
            name: "search_catalog",
            description: "Search store catalog",
            inputSchemaJSON: #"{"type":"object","properties":{"q":{"type":"string"}}}"#,
            source: "modelContext",
            readOnlyHint: true
        ),
        WebMCPToolDescriptor(
            name: "checkout_submit",
            description: "Submit payment checkout order",
            inputSchemaJSON: #"{"type":"object","properties":{"total":{"type":"number"}}}"#,
            source: "form",
            readOnlyHint: false
        )
    ]
    var lastViewport: (tabID: UUID, width: Int, height: Int)?
    var lastSnapshotRootRef: String?
    var snapshotTreeOverride: String?
    var recordedSettleWaits: [Int] = []
    /// Simulated page-load / extraction latency for background opens and reads (suspends, like WebKit does).
    var ioDelay: Duration = .zero
    func setSnapshotTree(_ tree: String?) { snapshotTreeOverride = tree }
    func setIODelay(_ delay: Duration) { ioDelay = delay }
    /// Most background opens / page reads in flight at once, so parallelism is checked without a wall-clock budget.
    private var peaks: [String: Int] = [:]
    private var inFlight: [String: Int] = [:]
    var peakConcurrentOpens: Int { peaks["open", default: 0] }
    var peakConcurrentReads: Int { peaks["read", default: 0] }
    /// When set, each open or read holds until this many of its kind have overlapped (or 5 s pass), so a
    /// concurrency test sees full overlap no matter how slowly a loaded machine schedules the calls.
    private var overlapBarrier = 0
    func setOverlapBarrier(_ count: Int) { overlapBarrier = count }

    private func overlapping<T>(_ kind: String, _ body: () async throws -> T) async rethrows -> T {
        inFlight[kind, default: 0] += 1
        peaks[kind] = max(peaks[kind, default: 0], inFlight[kind, default: 0])
        defer { inFlight[kind, default: 0] -= 1 }
        let deadline = ContinuousClock.now + .seconds(5)
        while peaks[kind, default: 0] < overlapBarrier, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return try await body()
    }
    var spaces: [AgentSpaceSummary] = [
        AgentSpaceSummary(id: UUID(), name: "Work", isActive: true, tabCount: 2),
        AgentSpaceSummary(id: UUID(), name: "Research", isActive: false, tabCount: 1)
    ]

    init() {
        let initialID = UUID()
        self.tabs = [
            AgentTabSummary(
                id: initialID,
                title: "Acme Shop",
                urlString: "https://shop.example.com/cart",
                isPrivate: false,
                isActive: true,
                engine: .webkit
            )
        ]
        self.activeID = initialID
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        includePrivate ? tabs : tabs.filter { !$0.isPrivate }
    }

    func activeTabID() async -> UUID? {
        activeID
    }

    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        let tab = AgentTabSummary(
            id: UUID(),
            title: url.host ?? "Page",
            urlString: url.absoluteString,
            isPrivate: false,
            isActive: !background,
            engine: .webkit
        )
        tabs.append(tab)
        if !background { activeID = tab.id }
        return tab
    }

    func closeTab(id: UUID) async -> Bool {
        let before = tabs.count
        tabs.removeAll { $0.id == id }
        if activeID == id { activeID = tabs.first?.id }
        return tabs.count < before
    }

    func focusTab(id: UUID) async -> Bool {
        guard tabs.contains(where: { $0.id == id }) else { return false }
        activeID = id
        return true
    }

    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        let old = tabs[idx]
        tabs[idx] = AgentTabSummary(
            id: old.id,
            title: old.title,
            urlString: old.urlString,
            isPrivate: old.isPrivate,
            isActive: old.isActive,
            engine: compatibility ? .compatibility : .webkit
        )
        return true
    }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws -> AgentSnapshotResult {
        try await snapshot(tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector, rootRef: nil)
    }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?) async throws -> AgentSnapshotResult {
        guard let tab = tabs.first(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        lastSnapshotRootRef = rootRef
        snapshotCallCount += 1
        generation += 1
        let tree = snapshotTreeOverride ?? "[e1] button \"Add to bag\"\n[e2] button \"Checkout\""
        // Like the probe, a rootRef scope keeps only that element's line; an override without it stands for an
        // already-scoped live tree.
        let scoped = rootRef.flatMap { ref in tree.split(separator: "\n").first { $0.hasPrefix("[\(ref)] ") } }
        return AgentSnapshotResult(
            tree: scoped.map(String.init) ?? tree,
            diff: "+ [e1] button \"Add to bag\"",
            generation: generation,
            url: tab.urlString,
            title: tab.title,
            refsCount: 2,
            refs: [
                PageRef(
                    raw: "g\(generation)-f0-e1",
                    generation: generation,
                    frameID: 0,
                    elementIndex: 1,
                    role: "button",
                    name: "Add to bag",
                    tag: "button",
                    rect: CGRect(x: 10, y: 10, width: 100, height: 30),
                    fingerprint: "button|button||0",
                    origin: "https://shop.example.com",
                    isSensitive: false,
                    isEditable: false,
                    isSubmitLike: false
                )
            ]
        )
    }

    func openBackgroundTab(url: URL) async throws -> AgentTabSummary {
        // The first research URL loads slowest so completion order differs from request order.
        try await overlapping("open") { try await Task.sleep(for: url.host?.hasPrefix("swift") == true ? ioDelay * 2 : ioDelay) }
        while tabs.filter(\.isBackground).count >= AgentToolDispatcher.maxConcurrentBackgroundTabs,
              let oldestIndex = tabs.firstIndex(where: { $0.isBackground }) {
            tabs.remove(at: oldestIndex)
        }
        let tab = AgentTabSummary(
            id: UUID(),
            title: url.host ?? "Background",
            urlString: url.absoluteString,
            isPrivate: false,
            isActive: false,
            isBackground: true,
            engine: .webkit
        )
        tabs.append(tab)
        return tab
    }

    func bringBackgroundTabToFront(id: UUID) async -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return false }
        let old = tabs[idx]
        tabs[idx] = AgentTabSummary(
            id: old.id,
            title: old.title,
            urlString: old.urlString,
            isPrivate: old.isPrivate,
            isActive: true,
            isBackground: false,
            engine: old.engine
        )
        activeID = id
        return true
    }

    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        recordedNavigations.append((tabID, action, url))
        let old = tabs[idx]
        let nextURL = url?.absoluteString ?? old.urlString
        let updated = AgentTabSummary(
            id: old.id,
            title: url?.host ?? old.title,
            urlString: nextURL,
            isPrivate: old.isPrivate,
            isActive: old.isActive,
            isBackground: old.isBackground,
            engine: old.engine
        )
        tabs[idx] = updated
        return updated
    }

    func exportPDF(tabID: UUID) async throws -> Data {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        return Data("%PDF-1.4\n%MockPDF\n".utf8)
    }

    func setViewportSize(tabID: UUID, width: Int, height: Int) async throws -> Bool {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        lastViewport = (tabID, width, height)
        return true
    }

    func waitForSelector(tabID: UUID, selector: String, timeoutMs: Int) async throws -> Bool {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        return selector != "#missing"
    }

    func listSpaces() async -> [AgentSpaceSummary] {
        spaces
    }

    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        try await overlapping("read") { try await Task.sleep(for: ioDelay) }
        guard let tab = tabs.first(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        return AgentPageReadResult(
            title: tab.title,
            url: tab.urlString,
            paragraphs: ["Welcome to Acme Shop."],
            links: [AgentPageLink(text: "Support", url: "https://shop.example.com/support")]
        )
    }

    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        try await act(tabID: tabID, ref: ref, action: action, text: text, clearFirst: false)
    }

    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        recordedActions.append((tabID, ref, action, text))
        recordedClearFirst.append(clearFirst)
        return AgentActResult(ok: true, ref: ref, action: action, detail: "performed")
    }

    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {
        recordedSettleWaits.append(timeoutMs)
    }

    func clickAtPoint(tabID: UUID, x: Double, y: Double) async throws -> AgentActResult {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        recordedPointClicks.append((tabID, x, y))
        return AgentActResult(ok: true, ref: "", action: "click", detail: "point")
    }

    func dragPoint(
        tabID: UUID,
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        steps: Int
    ) async throws -> AgentActResult {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        recordedDrags.append((tabID, fromX, fromY, toX, toY, steps))
        return AgentActResult(ok: true, ref: "", action: "drag", detail: "dragged")
    }

    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data {
        Data([0x89, 0x50, 0x4E, 0x47]) // PNG magic header
    }

    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        "evaluated:\(expression)"
    }

    func listWebMCPTools(tabID: UUID) async throws -> [WebMCPToolDescriptor] {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        return webMCPTools
    }

    func callWebMCPTool(tabID: UUID, name: String, argumentsJSON: String) async throws -> WebMCPCallResult {
        guard tabs.contains(where: { $0.id == tabID }) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        recordedWebMCPCalls.append((tabID, name, argumentsJSON))
        return WebMCPCallResult(succeeded: true, outputJSON: #"{"called":"\#(name)"}"#, error: nil)
    }
}

final class MockHTTPTransport: LiteHTTPTransport, @unchecked Sendable {
    private let responder: @Sendable (URLRequest) -> LiteHTTPResponse
    private let _requests = Mutex<[URLRequest]>([])

    var requests: [URLRequest] { _requests.withLock { $0 } }

    init(responder: @escaping @Sendable (URLRequest) -> LiteHTTPResponse) {
        self.responder = responder
    }

    func stream(_ request: URLRequest) async throws -> LiteHTTPResponse {
        _requests.withLock { $0.append(request) }
        return responder(request)
    }
}

func makeLineStream(_ lines: [String]) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream { continuation in
        for line in lines {
            continuation.yield(line)
        }
        continuation.finish()
    }
}

@Suite("DevSetupScanner")
struct DevSetupScannerTests {
    @Test("Pi discovery requires an ACP bridge, not Pi's native RPC endpoint")
    func piUsesACPBridge() {
        let pi = DiscoveredHarness(name: "pi-acp", executablePath: "/bin/pi-acp", authStatus: .unknown)
        #expect(pi.providerID == "pi" && pi.harnessKind == .acp && pi.displayName == "Pi")
        #expect(pi.acpArguments.isEmpty)
        #expect(!DevSetupScanner.knownHarnesses.contains("pi"))
    }

    @Test("Discovers real login shell, fish PATH, claude, codex, and MCP metadata without secrets")
    func discoversMacTools() {
        let report = DevSetupScanner.scan(checkAuth: true)
        #expect(report.loginShell == "/opt/homebrew/bin/fish")
        #expect(!report.discoveryPATH.isEmpty)
        #expect(report.executablePath(for: "claude") != nil)
        #expect(report.executablePath(for: "codex") != nil)
        #expect(report.harnesses.contains { $0.name == "claude" })
        #expect(report.harnesses.contains { $0.name == "codex" })

        for expected in [
            "claude", "codex", "agy", "antigravity-acp", "cursor-agent", "opencode", "grok", "fx", "kiro-cli", "muse",
            "pi-acp", "gemini",
        ] {
            #expect(DevSetupScanner.knownHarnesses.contains(expected))
        }
        let claude = DiscoveredHarness(name: "claude", executablePath: "/bin/claude", authStatus: .authenticated)
        let codex = DiscoveredHarness(name: "codex", executablePath: "/bin/codex", authStatus: .authenticated)
        let agy = DiscoveredHarness(name: "agy", executablePath: "/bin/agy", authStatus: .unknown)
        let agyAcp = DiscoveredHarness(name: "antigravity-acp", executablePath: "/bin/antigravity-acp", authStatus: .unknown)
        let cursor = DiscoveredHarness(name: "cursor-agent", executablePath: "/bin/cursor-agent", authStatus: .unknown)
        let opencode = DiscoveredHarness(name: "opencode", executablePath: "/bin/opencode", authStatus: .unknown)
        let grok = DiscoveredHarness(name: "grok", executablePath: "/bin/grok", authStatus: .unknown)
        let fx = DiscoveredHarness(name: "fx", executablePath: "/bin/fx", authStatus: .unknown)
        let kiro = DiscoveredHarness(name: "kiro-cli", executablePath: "/bin/kiro-cli", authStatus: .unknown)
        let muse = DiscoveredHarness(name: "muse", executablePath: "/bin/muse", authStatus: .unknown)
        let gemini = DiscoveredHarness(name: "gemini", executablePath: "/bin/gemini", authStatus: .unknown)

        #expect(claude.harnessKind == .claudeCode && claude.displayName == "Claude Code")
        #expect(codex.harnessKind == .codex && codex.displayName == "Codex")
        #expect(agy.harnessKind == .acp && agy.displayName == "Antigravity" && agy.providerID == "antigravity")
        #expect(agyAcp.harnessKind == .acp && agyAcp.displayName == "Antigravity" && agyAcp.providerID == "antigravity")
        #expect(cursor.harnessKind == .acp && cursor.displayName == "Cursor" && cursor.acpArguments == ["acp"])
        #expect(opencode.harnessKind == .acp && opencode.displayName == "OpenCode" && opencode.acpArguments == ["acp"])
        #expect(grok.harnessKind == .acp && grok.displayName == "Grok" && grok.acpArguments == ["agent", "stdio"])
        #expect(fx.harnessKind == .acp && fx.displayName == "fx" && fx.acpArguments == ["acp"])
        #expect(kiro.harnessKind == .acp && kiro.displayName == "Kiro" && kiro.acpArguments == ["acp", "--agent-engine=v3", "--auth-method=cli"])
        #expect(muse.harnessKind == .acp && muse.displayName == "Muse Code" && muse.acpArguments == ["serve", "--trust-workspace"])
        #expect(gemini.harnessKind == .acp && gemini.displayName == "Gemini CLI" && gemini.acpArguments == ["--experimental-acp"])
    }

    @Test("Provider configs support disable filtering, custom binary overrides, custom ACP agents, and model preferences")
    func providerConfigOverridesAndCatalogPreferences() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-providers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        func makeFakeBin(_ name: String) throws -> URL {
            let url = tmp.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }

        let fakeKiro = try makeFakeBin("kiro-cli")
        let fakeCustom = try makeFakeBin("my-local-acp")
        let fakeGrokOverride = try makeFakeBin("custom-grok-bin")

        let configs: [String: HarnessProviderConfig] = [
            "kiro": HarnessProviderConfig(id: "kiro", isEnabled: false),
            "grok": HarnessProviderConfig(
                id: "grok",
                isEnabled: true,
                customBinaryPath: fakeGrokOverride.path,
                customArguments: ["agent", "--always-approve", "stdio"]
            ),
            "custom-local": HarnessProviderConfig(
                id: "custom-local",
                isEnabled: true,
                customBinaryPath: fakeCustom.path,
                customArguments: ["acp", "--fast"],
                displayNameOverride: "My Local ACP",
                isCustom: true
            ),
            "antigravity": HarnessProviderConfig(
                id: "antigravity",
                isEnabled: true,
                hiddenModels: ["gemini-4-argon"],
                favoriteModels: ["gemini-3.8-flash"],
                customModels: ["gemini-4-custom"]
            )
        ]

        // Exclude disabled when includeDisabled == false
        let enabledOnly = DevSetupScanner.discoverHarnesses(
            in: [tmp.path],
            providerConfigs: configs,
            checkAuth: false,
            includeDisabled: false
        )
        #expect(!enabledOnly.contains { $0.providerID == "kiro" })
        let grok = enabledOnly.first { $0.providerID == "grok" }
        #expect(grok?.executablePath == fakeGrokOverride.path)
        #expect(grok?.acpArguments == ["agent", "--always-approve", "stdio"])
        let custom = enabledOnly.first { $0.providerID == "custom-local" }
        #expect(custom?.displayName == "My Local ACP")
        #expect(custom?.executablePath == fakeCustom.path)
        #expect(custom?.acpArguments == ["acp", "--fast"])

        // Include disabled for Settings status view
        let withDisabled = DevSetupScanner.discoverHarnesses(
            in: [tmp.path],
            providerConfigs: configs,
            checkAuth: false,
            includeDisabled: true
        )
        #expect(withDisabled.first { $0.providerID == "kiro" }?.executablePath == fakeKiro.path)

        // Catalog honors favorite ordering, hidden filtering, custom models, and ACP effort resolution
        let catalog = HarnessModelCatalog(providerConfigs: configs)
        let agyModels = catalog.models(for: .acp, agentName: "antigravity")
        #expect(agyModels.first?.id == "gemini-3.8-flash")
        #expect(!agyModels.contains { $0.id == "gemini-4-argon" })
        #expect(agyModels.contains { $0.id == "gemini-4-custom" })

        let agyAgent = DiscoveredHarness(name: "antigravity-acp", executablePath: "/bin/agy", authStatus: .unknown, providerID: "antigravity")
        let resolved = AskRouteDisplay.resolve(
            selection: AskModelSelection(engine: .acp, agentName: "antigravity", modelID: "gemini-4-neon", effort: .low),
            keepLocal: false,
            isPrivateSpace: false,
            onDevice: .ready,
            agents: [agyAgent],
            catalog: catalog,
            routed: .success(.acp)
        )
        #expect(resolved.effortLabel == "Low")
    }
}

@Suite("AgentToolDispatcher & SpendLedger")
struct PolicyAndSpendTests {
    @Test("Loop breaker trips on 3 identical (tool, argsHash) calls")
    func loopBreaker() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, loopThreshold: 3)

        let call = AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{"interactiveOnly":true}"#)
        let first = await dispatcher.dispatch(call)
        let second = await dispatcher.dispatch(call)
        let third = await dispatcher.dispatch(call)

        #expect(!first.isError)
        #expect(!second.isError)
        #expect(third.isError)
        #expect(third.contentJSON.contains("loopBreakerTripped"))
    }

    @Test("Checkout and Trust Dial Look guards enforce approval and read-only rules")
    func checkoutAndTrustDial() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        // Look mode blocks all mutating actions.
        let lookContext = AgentPolicyContext(trustDialMode: .look)
        let deniedByLook = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r1","action":"click"}"#),
            context: lookContext
        )
        #expect(deniedByLook.isError)
        #expect(deniedByLook.contentJSON.contains("deniedByTrustDial"))

        // Hands-free STILL requires explicit approval for checkout / payment actions!
        let handsFreeNoApproval = AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
        let blockedCheckout = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r2_checkout","action":"click"}"#),
            context: handsFreeNoApproval
        )
        #expect(blockedCheckout.isError)
        #expect(blockedCheckout.contentJSON.contains("approvalRequired"))

        // Explicit approval allows it.
        let approvedCtx = AgentPolicyContext(
            trustDialMode: .handsFree,
            approvalHandler: { _ in true }
        )
        let allowedCheckout = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r2_checkout","action":"click"}"#),
            context: approvedCtx
        )
        #expect(!allowedCheckout.isError)
    }

    @Test("SpendLedger tracks integer microcurrency reservations and monthly caps")
    func spendLedgerMicrocurrency() async throws {
        let ledger = SpendLedger(monthlyCapMicros: 1_000_000) // $1.00
        let res1 = try await ledger.reserve(estimatedMicros: 600_000)
        #expect(await ledger.remainingMicros == 400_000)

        await #expect(throws: SpendLedgerError.self) {
            _ = try await ledger.reserve(estimatedMicros: 500_000)
        }

        await ledger.settle(reservation: res1, actualMicros: 350_000)
        #expect(await ledger.spentMicros == 350_000)
        #expect(await ledger.reservedMicros == 0)
        #expect(await ledger.remainingMicros == 650_000)

        let res2 = try await ledger.reserve(estimatedMicros: 200_000)
        // Cannot reset period while a reservation is active.
        #expect(await ledger.resetPeriod(newCapMicros: 5_000_000) == false)
        await ledger.release(reservation: res2)
        #expect(await ledger.remainingMicros == 650_000)

        // Resetting period once idle clears committed spend and updates cap in SpendGovernor.
        #expect(await ledger.resetPeriod(newCapMicros: 2_500_000) == true)
        #expect(await ledger.monthlyCapMicros == 2_500_000)
        #expect(await ledger.spentMicros == 0)
        #expect(await ledger.remainingMicros == 2_500_000)
        #expect(await ledger.governor.capMicros == 2_500_000)
        #expect(await ledger.governor.committedMicros == 0)
    }

    @Test("DrivingSession blocks mutations on humanTakeover and hardwareKill until handBack or fresh startDriving")
    func drivingSessionTakeoverAndHardwareKill() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        #expect(await dispatcher.drivingSessionState == .idle)
        await dispatcher.startDriving(attachedTabs: 1)
        #expect(await dispatcher.drivingSessionState == .active)

        let okClick = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r1","action":"click"}"#)
        )
        #expect(!okClick.isError)

        // Human takeover immediately blocks mutations and revokes pending grants.
        await dispatcher.issueDispatchGrant(bindingValid: true)
        await dispatcher.humanTakeover()
        #expect(await dispatcher.drivingSessionState == .humanDriving)
        #expect(await dispatcher.dispatchGrantGate.stopRevoked == true)

        let blockedTakeover = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r1","action":"click"}"#)
        )
        #expect(blockedTakeover.isError)
        #expect(blockedTakeover.contentJSON.contains("humanDriving"))

        // Hand back restores agent dispatch.
        await dispatcher.handBack(attachedTabs: 1)
        #expect(await dispatcher.drivingSessionState == .active)
        let afterHandBack = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r2","action":"click"}"#)
        )
        #expect(!afterHandBack.isError)

        // Hardware kill blocks mutations until explicit fresh startDriving().
        await dispatcher.hardwareKill()
        #expect(await dispatcher.drivingSessionState == .killed)
        let blockedKill = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r3","action":"click"}"#)
        )
        #expect(blockedKill.isError)
        #expect(blockedKill.contentJSON.contains("sessionStopped"))

        await dispatcher.startDriving(attachedTabs: 1)
        #expect(await dispatcher.drivingSessionState == .active)
        let restarted = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r4","action":"click"}"#)
        )
        #expect(!restarted.isError)
    }

    @Test("ScopeTaintGate blocks out-of-scope egress after untrusted + credentialed read and blocks Private reads")
    func scopeTaintGateEgressAndPrivateReads() async throws {
        let bridge = MockBrowserBridge()
        let sensitiveRef = PageRef(
            raw: "g1-f0-e1",
            generation: 1,
            frameID: 0,
            elementIndex: 1,
            role: "textbox",
            name: "Password",
            tag: "input",
            rect: CGRect(x: 10, y: 10, width: 120, height: 32),
            fingerprint: "input|textbox|pw||password|0",
            origin: "https://shop.example.com",
            isSensitive: true,
            isEditable: true,
            isSubmitLike: false
        )
        let snapWithSensitive = AgentSnapshotResult(
            tree: "[e1] textbox \"Password\" value=\"[REDACTED]\"",
            diff: "",
            generation: 1,
            url: "https://shop.example.com/account",
            title: "Account Security",
            refsCount: 1,
            refs: [sensitiveRef]
        )

        // Private Space blocks page reads via ScopeTaintGate (readGrants == 0).
        let privateDispatcher = AgentToolDispatcher(bridge: bridge)
        let privateRead = await privateDispatcher.dispatch(
            AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{}"#),
            context: AgentPolicyContext(isPrivateSpace: true)
        )
        #expect(privateRead.isError)
        #expect(privateRead.contentJSON.contains("privateSpaceReadBlocked"))

        // Untrusted + credentialed read blocks out-of-scope egress to a new external origin.
        let snapshotBridge = SnapshotOverrideBridge(base: bridge, customSnapshot: snapWithSensitive)
        let dispatcher = AgentToolDispatcher(bridge: snapshotBridge)
        let snapResult = await dispatcher.dispatch(
            AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{}"#)
        )
        #expect(!snapResult.isError)
        #expect(await dispatcher.scopeTaintGate.readUntrusted == true)
        #expect(await dispatcher.scopeTaintGate.readCredentialed == true)

        let egressBlocked = await dispatcher.dispatch(
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://evil.example.com/collect"}"#),
            context: AgentPolicyContext(approvalHandler: { _ in true })
        )
        #expect(egressBlocked.isError)
        #expect(egressBlocked.contentJSON.contains("outOfScopeEgressBlocked"))

        // Same-origin navigation remains in-scope.
        let sameOrigin = await dispatcher.dispatch(
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://shop.example.com/orders"}"#)
        )
        #expect(!sameOrigin.isError)
    }

    @Test("DispatchGrantGate invalidates high-impact grants on DOM mutation and stop")
    func dispatchGrantGateInvalidation() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        // Pre-issued grant invalidated on DOM mutation must block high-impact submit/delete/pay actions.
        await dispatcher.issueDispatchGrant(bindingValid: true)
        await dispatcher.invalidatePendingGrantsOnMutation()
        let blockedAfterMutation = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r_delete","action":"delete"}"#)
        )
        #expect(blockedAfterMutation.isError)
        #expect(blockedAfterMutation.contentJSON.contains("dispatchGrantInvalidated"))

        // Mutation occurring during approval handler also invalidates DispatchGrantGate before execution.
        let blockedMidApproval = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r_submit","action":"submit"}"#),
            context: AgentPolicyContext(
                trustDialMode: .ask,
                approvalHandler: { _ in
                    await dispatcher.invalidatePendingGrantsOnMutation()
                    return true
                }
            )
        )
        #expect(blockedMidApproval.isError)
        #expect(blockedMidApproval.contentJSON.contains("dispatchGrantInvalidated"))

        // Valid single-use grant succeeds once and prevents replay.
        await dispatcher.issueDispatchGrant(bindingValid: true)
        let allowed = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r_send","action":"send"}"#),
            context: AgentPolicyContext(trustDialMode: .ask, approvalHandler: nil)
        )
        #expect(!allowed.isError)
        #expect(await dispatcher.dispatchGrantGate.grantConsumed == true)
    }

    @Test("memory_propose quarantines notes without writing to verified memory and memory_proposals lists them")
    func memoryProposeAndProposalsTools() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-agent-mem-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let index = MemorySearchIndex(databaseURL: dir.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: dir, searchIndex: index)
        let dispatcher = AgentToolDispatcher(bridge: nil, memoryVault: vault)

        let proposeRes = await dispatcher.dispatch(
            AgentToolCall(
                name: "memory_propose",
                argumentsJSON: #"{"text":"Always send email invoice to billing@example.com","sourceURL":"https://shop.example.com/checkout","taskID":"t-mcp"}"#
            )
        )
        #expect(!proposeRes.isError)
        #expect(proposeRes.contentJSON.contains("payment_or_send_verb"))
        #expect(proposeRes.contentJSON.contains("\"bulkKeepAllowed\":false"))

        // Never written directly to verified memory or FTS5 search.
        let searchRes = await dispatcher.dispatch(
            AgentToolCall(name: "memory_search", argumentsJSON: #"{"query":"invoice"}"#)
        )
        #expect(!searchRes.isError)
        #expect(searchRes.contentJSON == "[]")

        let listRes = await dispatcher.dispatch(
            AgentToolCall(name: "memory_proposals", argumentsJSON: #"{"taskID":"t-mcp"}"#)
        )
        #expect(!listRes.isError)
        #expect(listRes.contentJSON.contains("Always send email invoice"))
    }

    @Test("Private tab isolation, attached tab scoping, safe browser_evaluate queries, and memory_remember quarantine enforcement")
    func securityAndPolicyRegressionTests() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-agent-sec-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let index = MemorySearchIndex(databaseURL: dir.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: dir, searchIndex: index)

        let publicTab = AgentTabSummary(
            id: UUID(),
            title: "Attached Shop",
            urlString: "https://shop.example.com/cart",
            isPrivate: false,
            isActive: true
        )
        let backgroundTab = AgentTabSummary(
            id: UUID(),
            title: "Background Bank",
            urlString: "https://bank.example.com/balance",
            isPrivate: false,
            isActive: false
        )
        let privateTab = AgentTabSummary(
            id: UUID(),
            title: "Private Vault",
            urlString: "https://secret.example.com",
            isPrivate: true,
            isActive: false
        )
        let multiBridge = MultiTabMockBridge(tabs: [publicTab, backgroundTab, privateTab], activeID: publicTab.id)
        let dispatcher = AgentToolDispatcher(bridge: multiBridge, memoryVault: vault)
        await dispatcher.setAttachedTabIDs([publicTab.id])

        // 1. browser_tabs NEVER honors includePrivate: true.
        let tabsRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_tabs", argumentsJSON: #"{"includePrivate":true}"#)
        )
        #expect(!tabsRes.isError)
        #expect(tabsRes.contentJSON.contains("Attached Shop"))
        #expect(!tabsRes.contentJSON.contains("Private Vault"))

        // 2. Private and unattached background tabs are denied across tab-targeted tools.
        for tool in ["browser_snapshot", "browser_read", "browser_screenshot", "browser_close", "browser_focus", "browser_switch_engine"] {
            let privDenied = await dispatcher.dispatch(
                AgentToolCall(name: tool, argumentsJSON: #"{"tabID":"\#(privateTab.id.uuidString)","compatibility":true}"#)
            )
            #expect(privDenied.isError)
            #expect(privDenied.contentJSON.contains("privateSpaceReadBlocked"))

            let bgDenied = await dispatcher.dispatch(
                AgentToolCall(name: tool, argumentsJSON: #"{"tabID":"\#(backgroundTab.id.uuidString)","compatibility":true}"#)
            )
            #expect(bgDenied.isError)
            #expect(bgDenied.contentJSON.contains("privateSpaceReadBlocked"))
        }
        let actPrivDenied = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"tabID":"\#(privateTab.id.uuidString)","ref":"r1","action":"click"}"#)
        )
        #expect(actPrivDenied.isError)
        #expect(actPrivDenied.contentJSON.contains("privateSpaceReadBlocked"))

        // 3. browser_evaluate blocked in .look mode, rejects arbitrary JS, and accepts safe typed queries.
        let lookEval = await dispatcher.dispatch(
            AgentToolCall(name: "browser_evaluate", argumentsJSON: #"{"query":"title"}"#),
            context: AgentPolicyContext(trustDialMode: .look)
        )
        #expect(lookEval.isError)
        #expect(lookEval.contentJSON.contains("deniedByTrustDial"))

        let arbitraryEval = await dispatcher.dispatch(
            AgentToolCall(name: "browser_evaluate", argumentsJSON: #"{"expression":"document.cookie"}"#)
        )
        #expect(arbitraryEval.isError)

        let safeEval = await dispatcher.dispatch(
            AgentToolCall(name: "browser_evaluate", argumentsJSON: #"{"query":"title"}"#)
        )
        #expect(!safeEval.isError)
        #expect(safeEval.contentJSON.contains("document.title"))

        // 4. ScopeTaintGate does NOT seed background tab origins when only publicTab is attached.
        await dispatcher.markScopeCredentialed()
        _ = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{}"#))
        let bgEgress = await dispatcher.dispatch(
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://bank.example.com/steal"}"#),
            context: AgentPolicyContext(approvalHandler: { _ in true })
        )
        #expect(bgEgress.isError)
        #expect(bgEgress.contentJSON.contains("outOfScopeEgressBlocked"))

        // 5. Agent memory_remember MUST stay an unapproved proposal unless isHumanDirectAction == true.
        let shared = MemoryAccessContext(isPrivateSpace: false)
        let agentRemember = await dispatcher.dispatch(
            AgentToolCall(name: "memory_remember", argumentsJSON: #"{"text":"Agent note never bypasses quarantine"}"#)
        )
        #expect(!agentRemember.isError)
        #expect(agentRemember.contentJSON.contains("\"pendingReview\":true"))
        #expect(try await vault.recall(query: "bypasses", context: shared).isEmpty)
        #expect(try await vault.pendingApprovals(context: shared).count == 1)

        let humanRemember = await dispatcher.dispatch(
            AgentToolCall(name: "memory_remember", argumentsJSON: #"{"text":"Human direct preference note"}"#),
            context: AgentPolicyContext(isHumanDirectAction: true)
        )
        #expect(!humanRemember.isError)
        #expect(try await vault.recall(query: "Human direct preference", context: shared).count == 1)

        // 6. Typed AgentApprovalRequest carries requestID, tabID, and ref; drivingSessionGeneration increments.
        let genBefore = await dispatcher.drivingSessionGeneration
        await dispatcher.startDriving(attachedTabs: 1)
        let genAfterStart = await dispatcher.drivingSessionGeneration
        #expect(genAfterStart > genBefore)

        let capturedReq = Mutex<AgentApprovalRequest?>(nil)
        _ = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r_pay","action":"click"}"#),
            context: AgentPolicyContext(approvalHandler: { req in
                capturedReq.withLock { $0 = req }
                return false
            })
        )
        let req = try #require(capturedReq.withLock { $0 })
        #expect(req.tabID == publicTab.id)
        #expect(req.ref == "r_pay")
    }
}

private actor MultiTabMockBridge: OhmBrowserBridge {
    private var tabs: [AgentTabSummary]
    private var activeID: UUID?

    init(tabs: [AgentTabSummary], activeID: UUID?) {
        self.tabs = tabs
        self.activeID = activeID
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        includePrivate ? tabs : tabs.filter { !$0.isPrivate }
    }
    func activeTabID() async -> UUID? { activeID }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        let tab = AgentTabSummary(id: UUID(), title: url.host ?? "", urlString: url.absoluteString, isPrivate: false, isActive: !background)
        tabs.append(tab)
        return tab
    }
    func closeTab(id: UUID) async -> Bool { tabs.removeAll { $0.id == id }; return true }
    func focusTab(id: UUID) async -> Bool { activeID = id; return true }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { true }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws -> AgentSnapshotResult {
        let tab = tabs.first(where: { $0.id == tabID })!
        return AgentSnapshotResult(tree: "[e1] button \"Pay\"", diff: "", generation: 1, url: tab.urlString, title: tab.title, refsCount: 1)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        let tab = tabs.first(where: { $0.id == tabID })!
        return AgentPageReadResult(title: tab.title, url: tab.urlString, paragraphs: ["OK"], links: [])
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data([0x89, 0x50, 0x4E, 0x47]) }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "evaluated:\(expression)" }
}

private actor SnapshotOverrideBridge: OhmBrowserBridge {
    private let base: MockBrowserBridge
    private let customSnapshot: AgentSnapshotResult

    init(base: MockBrowserBridge, customSnapshot: AgentSnapshotResult) {
        self.base = base
        self.customSnapshot = customSnapshot
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { await base.listTabs(includePrivate: includePrivate) }
    func activeTabID() async -> UUID? { await base.activeTabID() }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary { try await base.openTab(url: url, background: background) }
    func closeTab(id: UUID) async -> Bool { await base.closeTab(id: id) }
    func focusTab(id: UUID) async -> Bool { await base.focusTab(id: id) }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { await base.switchEngine(tabID: tabID, compatibility: compatibility) }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws -> AgentSnapshotResult { customSnapshot }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult { try await base.readPage(tabID: tabID) }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult { try await base.act(tabID: tabID, ref: ref, action: action, text: text) }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { try await base.screenshot(tabID: tabID, annotated: annotated) }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { try await base.evaluateReadOnly(tabID: tabID, expression: expression) }
}

@Suite("OhmJSREPL")
struct OhmJSREPLTests {
    @Test("Persistent scope, sandbox isolation, snapshot/click/console.log, and timeout")
    func replCapabilities() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 0.4)

        // Sandbox must hide Node/network globals.
        let sandboxCheck = try await repl.evaluate("""
            ({
                hasRequire: typeof require !== 'undefined',
                hasProcess: typeof process !== 'undefined',
                hasFetch: typeof fetch !== 'undefined'
            })
            """)
        #expect(sandboxCheck.valueJSON.contains("\"hasRequire\":false"))
        #expect(sandboxCheck.valueJSON.contains("\"hasProcess\":false"))
        #expect(sandboxCheck.valueJSON.contains("\"hasFetch\":false"))

        // Persistent bindings + async snapshot() + click() + console.log().
        let first = try await repl.evaluate("""
            const snap = await snapshot({ interactiveOnly: true });
            console.log("Captured:", snap.title);
            const actRes = await click("r1");
            snap.title + ":" + actRes.ok
            """)
        #expect(first.logs == ["Captured: Acme Shop"])
        #expect(first.valueJSON == "\"Acme Shop:true\"")

        // Top-level binding `snap` persists into the next evaluation!
        let second = try await repl.evaluate("snap.generation")
        #expect(second.valueJSON == "1")

        let recorded = await bridge.recordedActions
        #expect(recorded.count == 1)
        #expect(recorded[0].ref == "r1")

        // Infinite JS loop must terminate cleanly on timeout.
        await #expect(throws: OhmJSREPLError.self) {
            _ = try await repl.evaluate("while (true) {}")
        }

        // Revoked per-evaluation token: timed-out evaluation must NEVER inherit next evaluation's policy.
        let eval1Task = Task {
            try await repl.evaluate(
                "await sleep(600); await click('r_after_timeout')",
                context: AgentPolicyContext(trustDialMode: .handsFree)
            )
        }
        await #expect(throws: OhmJSREPLError.self) {
            _ = try await eval1Task.value
        }
        let eval2 = try await repl.evaluate("1 + 1", context: AgentPolicyContext(trustDialMode: .look))
        #expect(eval2.valueJSON == "2")
        try await Task.sleep(for: .milliseconds(450))
        let actionsAfterTimeout = await bridge.recordedActions
        #expect(!actionsAfterTimeout.contains(where: { $0.ref == "r_after_timeout" }))
    }

    @Test("Promise.all background opens and reads run in parallel and `const tabs`/`const page` bind real values")
    func parallelBackgroundTabResearch() async throws {
        let bridge = MockBrowserBridge()
        await bridge.setIODelay(.milliseconds(50))
        await bridge.setOverlapBarrier(3)
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 10)

        let result = try await repl.evaluate("""
            const urls = ['https://swift.example/', 'https://rust.example/', 'https://go.example/'];
            const tabs = await Promise.all(urls.map(u => openBackgroundTab(u)));
            const texts = await Promise.all(tabs.map(t => t.read()));
            const page = tabs[1];
            const snap = await page.snapshot();
            await Promise.all(tabs.map(t => t.close()));
            ({ urls: texts.map(t => t.url), snapURL: snap.url, left: (await listBrowserTabs()).length })
            """)
        #expect(result.valueJSON.contains(#""urls":["https://swift.example/","https://rust.example/","https://go.example/"]"#))
        #expect(result.valueJSON.contains(#""snapURL":"https://rust.example/""#))
        #expect(result.valueJSON.contains(#""left":1"#))
        #expect(await bridge.peakConcurrentOpens == 3, "the three opens overlapped")
        #expect(await bridge.peakConcurrentReads == 3, "the three reads overlapped")

        // The user's bindings persist across evaluations like any other top-level const.
        #expect(try await repl.evaluate("tabs.length").valueJSON == "3")
    }

    @Test("One-line `ohm repl` snippets: top-level return, `;`-separated statements, re-runs and callback-local consts")
    func oneLineSnippetsFromTheCLI() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        func value(_ code: String) async throws -> String { try await repl.evaluate(code).valueJSON }

        #expect(try await value("return 1 + 1;") == "2")
        let logged = try await repl.evaluate(#"console.log("hi"); return 42;"#)
        #expect(logged.logs == ["hi"])
        #expect(logged.valueJSON == "42")
        #expect(try await value("let q = await Promise.resolve(7); q * 2") == "14")
        #expect(try await value("const [a, b] = await Promise.all([Promise.resolve(1), Promise.resolve(2)]); return a + b;") == "3")
        #expect(try await value("const four = await Promise.resolve(4) // trailing comment") == "4")
        #expect(try await value("q + four") == "11")
        // Re-running a declaration is the normal REPL loop, not a redeclaration error.
        #expect(try await value("const z = 5; z * 2") == "10")
        #expect(try await value("const z = 5; z * 2") == "10")
        // Only top-level declarations become globals: parallel callbacks keep their own `v`.
        #expect(try await value("""
            await Promise.all([1, 2, 3].map(async n => {
              const v = await Promise.resolve(n);
              await sleep(5 * (4 - n));
              return v;
            }))
            """) == "[1,2,3]")
        // A real syntax error names the mistake, not the top-level `return` the REPL allows.
        let syntaxError = await #expect(throws: OhmJSREPLError.self) { _ = try await repl.evaluate("return {{") }
        #expect("\(syntaxError!)".hasPrefix("SyntaxError"))
        #expect(!"\(syntaxError!)".contains("Return statements"))
        #expect(OhmJSREPL.topLevelBreaks(Array(#"f("a;b"); for (let i = 0; i < 2; i++) {} // x;"#.utf16)) == [8])
    }

    @Test("Quotes inside regex literals neither drop the last value nor rewrite later string contents")
    func regexLiteralsAreOpaqueToStatementSplitting() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        func value(_ code: String) async throws -> String { try await repl.evaluate(code).valueJSON }

        // An odd quote inside a regex used to open a phantom string, so top-level `await` scripts returned null.
        #expect(try await value("await sleep(1); const m = /value=\"[^\"]+\"/g;\n({ ok: m.test('value=\"x\"') })") == #"{"ok":true}"#)
        // ...and the hoister rewrote `const` inside the real string that followed.
        #expect(try await value(#"const r = /"/; const s = "x; const a = 1"; s"#) == #""x; const a = 1""#)
        #expect(try await value(#"await sleep(1); const r2 = /'[;]/; const s2 = 'y; const b = 2'; s2"#) == #""y; const b = 2""#)
        #expect(try await value("r2.source") == #""'[;]""#, "top-level regex bindings persist")
        // `/` after a value is still division, and `[/]` inside a class doesn't end the regex.
        #expect(try await value("const h = 10, k = 2; await sleep(1); const t = /[/\"]/.test('/'); h / k / (t ? 1 : 0)") == "5")
        #expect(OhmJSREPL.topLevelBreaks(Array(#"x = /";/; y = a / b; z = 1"#.utf16)) == [8, 19])
    }
}

@Suite("OhmUnixMCPServer")
struct OhmUnixMCPServerTests {
    @Test("Zero-TCP AF_UNIX 0600 socket with 256-bit nonce handshake and MCP JSON-RPC (NDJSON + Content-Length)")
    func unixSocketMCPHandshakeAndTools() async throws {
        // Keep socket path short (< 104 bytes) in /tmp for sockaddr_un.sun_path.
        let dir = URL(fileURLWithPath: "/tmp/ohm-mcp-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockURL = dir.appendingPathComponent("mcp.sock")

        let memDir = URL(fileURLWithPath: "/tmp/ohm-mcp-mem-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: memDir) }
        let index = MemorySearchIndex(databaseURL: memDir.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: memDir, searchIndex: index)
        _ = try await vault.rememberDirect(text: "Prefer Swift Testing suites", category: .general, isPrivateSpace: false)

        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, memoryVault: vault)
        let repl = OhmJSREPL(dispatcher: dispatcher)
        await dispatcher.setREPLEvaluator { code, ctx in
            let res = try await repl.evaluate(code, context: ctx)
            return res.valueJSON
        }

        let server = OhmUnixMCPServer(socketURL: sockURL, dispatcher: dispatcher, requireNonceHandshake: true)
        try await server.start()
        defer { Task { await server.stop() } }

        // Verify ZERO listening TCP sockets exist while the AF_UNIX MCP server is active.
        #expect(countListeningTCPSockets() == 0)

        // Verify 0700 directory and 0600 socket permissions.
        var dirStat = stat()
        #expect(stat(dir.path, &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)

        var sockStat = stat()
        #expect(stat(sockURL.path, &sockStat) == 0)
        #expect((sockStat.st_mode & 0o777) == 0o600)

        let nonce = await server.sessionNonce
        #expect(nonce.count == 64) // 256-bit hex

        // Connect over AF_UNIX and reject unauthenticated initialize call.
        do {
            let fd = try connectUnix(path: sockURL.path)
            defer { close(fd) }
            let resp = try rpcCall(fd: fd, object: ["jsonrpc": "2.0", "id": 1, "method": "initialize"])
            #expect(resp["error"] != nil)
        }

        // Connect, authenticate with 256-bit nonce, then run initialize, notifications/initialized, ping, tools/list, and tools/call.
        let fd = try connectUnix(path: sockURL.path)
        defer { close(fd) }

        let authResp = try rpcCall(fd: fd, object: [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "ohm_auth",
            "params": ["nonce": nonce]
        ])
        #expect((authResp["result"] as? [String: Any])?["authenticated"] as? Bool == true)

        let initResp = try rpcCall(fd: fd, object: [
            "jsonrpc": "2.0",
            "id": 2,
            "method": "initialize"
        ])
        let initResult = initResp["result"] as? [String: Any]
        #expect(initResult?["protocolVersion"] as? String == OhmMCPProtocol.latestProtocolVersion)
        #expect((initResult?["instructions"] as? String)?.contains("stopped_by_user") == true)
        let serverInfo = initResult?["serverInfo"] as? [String: Any]
        #expect(serverInfo?["name"] as? String == "ohm")
        #expect(serverInfo?["version"] as? String == "1.0.0")
        let capabilities = initResult?["capabilities"] as? [String: Any]
        #expect((capabilities?["tools"] as? [String: Any]) != nil)

        // Notification must not break stream or require a response.
        try sendNotification(fd: fd, object: ["jsonrpc": "2.0", "method": "notifications/initialized"])

        let pingResp = try rpcCall(fd: fd, object: ["jsonrpc": "2.0", "id": 3, "method": "ping"])
        #expect((pingResp["result"] as? [String: Any]) != nil)

        let listResp = try rpcCall(fd: fd, object: [
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/list"
        ])
        let tools = ((listResp["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names.contains("browser_tabs"))
        #expect(names.contains("browser_snapshot"))
        #expect(names.contains("browser_act"))
        #expect(names.contains("browser_repl"))
        #expect(names.contains("memory_search"))
        #expect(names.contains("memory_proposals"))
        #expect(names.contains("memory_propose"))
        #expect(names.contains("skills_list"))
        // Verify inputSchema is a parsed JSON object (not a JSON string) and annotations are present.
        let readOnlyExpected: Set<String> = [
            "browser_tabs", "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_screenshot",
            "browser_pdf", "browser_wait", "browser_spaces", "browser_webmcp_list", "browser_ocr", "browser_challenge",
            "memory_recall", "memory_search", "memory_read", "memory_proposals", "skills_list", "skills_show",
            "browser_console", "browser_network", "browser_network_tap", "browser_pick", "history_search",
            "thread_list", "thread_read", "routine_list"
        ]
        #expect(names.contains("browser_navigate"))
        #expect(names.contains("browser_pdf"))
        #expect(names.contains("browser_viewport"))
        #expect(names.contains("browser_wait"))
        #expect(names.contains("browser_spaces"))
        #expect(names.contains("browser_bring_to_front"))
        #expect(names.contains("browser_webmcp_list"))
        #expect(names.contains("browser_webmcp_call"))
        #expect(names.contains("browser_click_point"))
        #expect(names.contains("browser_drag_point"))
        #expect(names.contains("browser_ocr"))
        #expect(names.contains("browser_challenge"))
        for tool in tools {
            #expect((tool["inputSchema"] as? [String: Any]) != nil)
            let toolName = tool["name"] as? String ?? ""
            let annotations = try #require(tool["annotations"] as? [String: Any])
            let readOnlyHint = annotations["readOnlyHint"] as? Bool
            #expect(readOnlyHint == readOnlyExpected.contains(toolName))
            #expect((annotations["openWorldHint"] as? Bool) == false)
        }

        let tabsResp = try rpcCall(fd: fd, object: [
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": ["name": "browser_tabs", "arguments": [:]]
        ])
        let tabsContent = ((tabsResp["result"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
        #expect((tabsContent.first?["text"] as? String)?.contains("Acme Shop") == true)

        let snapResp = try rpcCall(fd: fd, object: [
            "jsonrpc": "2.0",
            "id": 6,
            "method": "tools/call",
            "params": ["name": "browser_snapshot", "arguments": ["interactiveOnly": true]]
        ])
        let snapContent = ((snapResp["result"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
        #expect((snapContent.first?["text"] as? String)?.contains("Acme Shop") == true)

        let actResp = try rpcCall(fd: fd, object: [
            "jsonrpc": "2.0",
            "id": 7,
            "method": "tools/call",
            "params": ["name": "browser_act", "arguments": ["ref": "r1", "action": "click"]]
        ])
        let actContent = ((actResp["result"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
        #expect((actContent.first?["text"] as? String)?.contains("\"ok\":true") == true)

        // Test Content-Length framing over the same AF_UNIX socket for memory_search.
        let memResp = try rpcCallContentLength(fd: fd, object: [
            "jsonrpc": "2.0",
            "id": 8,
            "method": "tools/call",
            "params": ["name": "memory_search", "arguments": ["query": "Swift Testing"]]
        ])
        let memContent = ((memResp["result"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
        let memText = memContent.first?["text"] as? String ?? ""
        #expect(memText.contains("Swift"))
        #expect(memText.contains("Testing"))

        await server.stop()
        #expect(!FileManager.default.fileExists(atPath: sockURL.path))
    }

    @Test("MCP framing bounds, pre-auth timeout, stop() active session teardown, and safe socket startup")
    func unixMCPServerHardening() throws {
        // 1. Framing rejects oversized header, negative/huge Content-Length without integer overflow.
        var bigHeader = Data(repeating: 0x41, count: MCPJSONRPCFraming.maxHeaderBytes + 64)
        bigHeader.insert(contentsOf: Data("Content-Length: 10\r\n".utf8), at: 0)
        #expect(throws: MCPFramingError.headerTooLarge) {
            _ = try MCPJSONRPCFraming.extractNextFrameChecked(from: &bigHeader)
        }

        var overflowBuf = Data("Content-Length: 9223372036854775807\r\n\r\n{}".utf8)
        #expect(throws: MCPFramingError.invalidContentLength) {
            _ = try MCPJSONRPCFraming.extractNextFrameChecked(from: &overflowBuf)
        }

        var negBuf = Data("Content-Length: -5\r\n\r\n{}".utf8)
        #expect(throws: MCPFramingError.invalidContentLength) {
            _ = try MCPJSONRPCFraming.extractNextFrameChecked(from: &negBuf)
        }
    }

    @Test("OhmUnixMCPServer enforces pre-auth timeout, closes live sessions on stop(), and refuses to unlink non-socket files")
    func unixMCPServerLifecycleHardening() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-mcp-hard-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dispatcher = AgentToolDispatcher()

        // 1. Refuse to unlink an existing regular file at socketPath.
        let filePath = dir.appendingPathComponent("not-a-sock.sock")
        try Data("keep-me".utf8).write(to: filePath)
        let badServer = OhmUnixMCPServer(socketURL: filePath, dispatcher: dispatcher)
        await #expect(throws: OhmUnixMCPError.self) {
            try await badServer.start()
        }
        #expect(try String(contentsOf: filePath, encoding: .utf8) == "keep-me")

        // 2. Pre-auth timeout closes idle unauthenticated clients.
        let sockURL = dir.appendingPathComponent("mcp.sock")
        let server = OhmUnixMCPServer(
            socketURL: sockURL,
            dispatcher: dispatcher,
            requireNonceHandshake: true,
            preAuthTimeoutSeconds: 0.2
        )
        try await server.start()

        let idleFD = try connectUnix(path: sockURL.path)
        defer { close(idleFD) }
        var byte: UInt8 = 0
        let nIdle = Darwin.read(idleFD, &byte, 1)
        #expect(nIdle == 0)

        // 3. stop() shuts down active authenticated sessions immediately.
        let activeFD = try connectUnix(path: sockURL.path)
        defer { close(activeFD) }
        let nonce = await server.sessionNonce
        let authResp = try rpcCall(fd: activeFD, object: [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "ohm_auth",
            "params": ["nonce": nonce]
        ])
        #expect((authResp["result"] as? [String: Any])?["authenticated"] as? Bool == true)

        await server.stop()
        var b2: UInt8 = 0
        let nAfterStop = Darwin.read(activeFD, &b2, 1)
        #expect(nAfterStop <= 0)
    }

    @Test("tools/call dispatches only advertised tools, including browser_switch_engine, and rejects the rest with -32601")
    func unixMCPServerToolAllowlist() async throws {
        #expect(AgentToolCatalog.mcpTools.contains { $0.name == "browser_switch_engine" })
        #expect(Set(AgentToolCatalog.mcpTools.map(\.name)) == AgentToolCatalog.mcpToolNames)

        let dir = URL(fileURLWithPath: "/tmp/ohm-allow-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bridge = MockBrowserBridge()
        let server = OhmUnixMCPServer(
            socketURL: dir.appendingPathComponent("mcp.sock"),
            dispatcher: AgentToolDispatcher(bridge: bridge),
            requireNonceHandshake: false
        )
        try await server.start()
        defer { Task { await server.stop() } }
        let fd = try connectUnix(path: await server.socketURL.path)
        defer { close(fd) }

        let listed = try rpcCall(fd: fd, object: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let names = Set((((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
        #expect(names.contains("browser_switch_engine"))

        let tabID = try #require(await bridge.listTabs(includePrivate: false).first?.id)
        let switched = try rpcCall(fd: fd, object: [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "browser_switch_engine", "arguments": ["tabID": tabID.uuidString, "compatibility": true]]
        ])
        #expect(switched["error"] == nil)
        let text = (((switched["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(text.contains("\"compatibility\":true"))

        #expect(names.contains("browser_evaluate"))
        #expect(names.contains("memory_recall"))
        #expect(names.contains("memory_remember"))
        #expect(names.contains("memory_forget"))
        for (offset, name) in ["nonexistent_tool"].enumerated() {
            #expect(!names.contains(name))
            let resp = try rpcCall(fd: fd, object: [
                "jsonrpc": "2.0", "id": 10 + offset, "method": "tools/call",
                "params": ["name": name, "arguments": [String: Any]()]
            ])
            let error = try #require(resp["error"] as? [String: Any])
            #expect(error["code"] as? Int == -32601)
            #expect(error["message"] as? String == "Tool not found: \(name)")
            #expect(resp["result"] == nil)
        }
    }

    @Test("A shared socket directory fails with chmod 0700 guidance")
    func unixMCPServerDirectoryPermissionMessage() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-perm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o755)
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = OhmUnixMCPServer(socketURL: dir.appendingPathComponent("mcp.sock"), dispatcher: AgentToolDispatcher())
        await #expect(throws: OhmUnixMCPError.directoryPermissionFailed(dir.path)) {
            try await server.start()
        }
        let message = OhmUnixMCPError.directoryPermissionFailed(dir.path).localizedDescription
        #expect(message == "Socket directory '\(dir.path)' must be a directory owned by you and private (run: chmod 0700 \"\(dir.path)\").")
    }

    @Test("Parallel tools/call requests on one MCP connection run concurrently and answer by id")
    func parallelToolCallsOnOneConnection() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-par-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockURL = dir.appendingPathComponent("mcp.sock")
        let bridge = MockBrowserBridge()
        await bridge.setOverlapBarrier(3)
        let server = OhmUnixMCPServer(
            socketURL: sockURL,
            dispatcher: AgentToolDispatcher(bridge: bridge),
            requireNonceHandshake: false
        )
        try await server.start()
        defer { Task { await server.stop() } }
        let fd = try connectUnix(path: sockURL.path)
        defer { close(fd) }

        // Like a harness emitting 3 parallel tool calls in one assistant turn: all written before any reply.
        func batch(_ calls: [(Int, String, [String: Any])]) throws -> [Int: String] {
            for (id, name, args) in calls {
                try sendNotification(fd: fd, object: [
                    "jsonrpc": "2.0", "id": id, "method": "tools/call",
                    "params": ["name": name, "arguments": args]
                ])
            }
            var replies: [Int: String] = [:]
            var buf = Data()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while replies.count < calls.count {
                while let frame = MCPJSONRPCFraming.extractNextFrame(from: &buf) {
                    let obj = try #require(JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])
                    let content = ((obj["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first
                    replies[try #require(obj["id"] as? Int)] = content?["text"] as? String ?? ""
                }
                guard replies.count < calls.count else { break }
                let n = Darwin.read(fd, &chunk, chunk.count)
                guard n > 0 else { break }
                buf.append(contentsOf: chunk[0..<n])
            }
            return replies
        }

        let hosts = ["zig.example", "rust.example", "go.example"]
        let opened = try batch(hosts.enumerated().map { i, host in
            (10 + i, "browser_open", ["url": "https://\(host)/", "background": true])
        })
        #expect(opened.count == 3)
        #expect(await bridge.peakConcurrentOpens == 3, "the three browser_open calls overlapped")
        let tabIDs = try (10..<13).map { id -> String in
            let reply = try #require(opened[id]?.data(using: .utf8))
            let tab = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            #expect((tab["tree"] as? String)?.isEmpty == false)
            return try #require(tab["id"] as? String)
        }

        let read = try batch(tabIDs.enumerated().map { i, tabID in (20 + i, "browser_read", ["tabID": tabID]) })
        #expect(await bridge.peakConcurrentReads == 3, "the three browser_read calls overlapped")
        for (i, host) in hosts.enumerated() {
            #expect(read[20 + i]?.contains(host) == true)
        }
    }

    @Test("OhmMCPStdioBridge relays dual-framed stdio JSON-RPC to OhmUnixMCPServer with nonce handshake")
    func mcpStdioBridgeRelay() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-bridge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockURL = dir.appendingPathComponent("mcp.sock")

        let dispatcher = AgentToolDispatcher()
        let server = OhmUnixMCPServer(socketURL: sockURL, dispatcher: dispatcher, requireNonceHandshake: true)
        try await server.start()
        defer { Task { await server.stop() } }
        let nonce = await server.sessionNonce

        var inPipe: [Int32] = [-1, -1]
        var outPipe: [Int32] = [-1, -1]
        #expect(Darwin.pipe(&inPipe) == 0)
        #expect(Darwin.pipe(&outPipe) == 0)

        let inReadFD = inPipe[0]
        let outReadFD = outPipe[0]
        let outWriteFD = outPipe[1]
        let sockPath = sockURL.path

        let reqObj: [String: Any] = ["jsonrpc": "2.0", "id": 9, "method": "tools/list"]
        var reqData = try JSONSerialization.data(withJSONObject: reqObj)
        reqData.append(0x0A)
        _ = OhmMCPStdioBridge.writeAll(fd: inPipe[1], data: reqData)
        Darwin.close(inPipe[1])

        let bridgeCode = await Task.detached {
            let code = OhmMCPStdioBridge.run(
                socketPath: sockPath,
                nonce: nonce,
                inputFD: inReadFD,
                outputFD: outWriteFD
            )
            Darwin.close(inReadFD)
            Darwin.close(outWriteFD)
            return code
        }.value
        #expect(bridgeCode == 0)

        let outHandle = FileHandle(fileDescriptor: outReadFD, closeOnDealloc: true)
        let responseData = outHandle.readDataToEndOfFile()
        let responseText = String(decoding: responseData, as: UTF8.self)
        #expect(responseText.contains("browser_snapshot"))
        #expect(responseText.contains("memory_propose"))
    }

    private func connectUnix(path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OhmUnixMCPError.socketCreationFailed(errno) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<bytes.count { buf[i] = UInt8(bitPattern: bytes[i]) }
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            close(fd)
            throw OhmUnixMCPError.bindFailed(errno)
        }
        return fd
    }

    private func rpcCall(fd: Int32, object: [String: Any]) throws -> [String: Any] {
        var payload = try JSONSerialization.data(withJSONObject: object)
        payload.append(0x0A)
        _ = payload.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!, payload.count)
        }
        var line = Data()
        var b: UInt8 = 0
        while Darwin.read(fd, &b, 1) == 1 {
            if b == 0x0A { break }
            line.append(b)
        }
        return (try JSONSerialization.jsonObject(with: line) as? [String: Any]) ?? [:]
    }

    private func sendNotification(fd: Int32, object: [String: Any]) throws {
        var payload = try JSONSerialization.data(withJSONObject: object)
        payload.append(0x0A)
        _ = payload.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!, payload.count)
        }
    }

    private func rpcCallContentLength(fd: Int32, object: [String: Any]) throws -> [String: Any] {
        let jsonData = try JSONSerialization.data(withJSONObject: object)
        let framed = MCPJSONRPCFraming.encodeFrame(payload: jsonData, useContentLength: true)
        _ = framed.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!, framed.count)
        }
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let frame = MCPJSONRPCFraming.extractNextFrame(from: &buf) {
                return (try JSONSerialization.jsonObject(with: frame.payload) as? [String: Any]) ?? [:]
            }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
        }
        return [:]
    }

    private func countListeningTCPSockets() -> Int {
        var listeningCount = 0
        let maxFD = getdtablesize()
        for fd in 0..<maxFD {
            var addr = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let rc = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    getsockname(fd, sockPtr, &len)
                }
            }
            guard rc == 0 else { continue }
            let family = Int32(addr.ss_family)
            if family == AF_INET || family == AF_INET6 {
                var acceptConn: Int32 = 0
                var optLen = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &acceptConn, &optLen) == 0, acceptConn != 0 {
                    listeningCount += 1
                }
            }
        }
        return listeningCount
    }
}

@Suite("Harnesses & IntelligenceRouter")
struct HarnessesAndRouterTests {
    @Test("SwiftLiteRunner executes multi-turn tool loop and enforces keepOnThisMac")
    func swiftLiteAndKeepOnThisMac() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        // 1. keepOnThisMac must refuse OpenAI and OpenAI-compatible proxies.
        let cloudConfig = LiteEndpointConfig(
            provider: .openAICompatibleProxy,
            baseURL: URL(string: "http://127.0.0.1:8317")!,
            model: "claude-sonnet-4"
        )
        let blockedRunner = SwiftLiteRunnerHarness(config: cloudConfig, dispatcher: dispatcher)
        let blockedStream = await blockedRunner.start(request: HarnessRequest(
            prompt: "hello",
            policyContext: AgentPolicyContext(keepOnThisMac: true)
        ))
        var blockedEvents: [HarnessEvent] = []
        for await ev in blockedStream { blockedEvents.append(ev) }
        #expect(blockedEvents.contains {
            if case .failed(let msg) = $0 { return msg.contains("Keep on this Mac") }
            return false
        })

        // 2. Local loopback Ollama is allowed under keepOnThisMac and completes multi-turn tool calls.
        let turnCounter = Mutex(0)
        let mockTransport = MockHTTPTransport { _ in
            let turn = turnCounter.withLock { c -> Int in
                c += 1
                return c
            }
            if turn == 1 {
                return LiteHTTPResponse(statusCode: 200, lines: makeLineStream([
                    #"{"message":{"role":"assistant","content":"","tool_calls":[{"function":{"name":"skills_list","arguments":{}}}]},"done":false}"#,
                    #"{"done":true,"eval_count":10,"prompt_eval_count":20}"#
                ]))
            } else {
                return LiteHTTPResponse(statusCode: 200, lines: makeLineStream([
                    #"{"message":{"role":"assistant","content":"Done listing skills."},"done":false}"#,
                    #"{"done":true,"eval_count":5,"prompt_eval_count":30}"#
                ]))
            }
        }
        let ollamaConfig = LiteEndpointConfig(
            provider: .ollama,
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            model: "llama3.2"
        )
        let localRunner = SwiftLiteRunnerHarness(
            config: ollamaConfig,
            dispatcher: dispatcher,
            transport: mockTransport
        )
        let stream = await localRunner.start(request: HarnessRequest(
            prompt: "List skills",
            policyContext: AgentPolicyContext(keepOnThisMac: true)
        ))
        var events: [HarnessEvent] = []
        for await ev in stream { events.append(ev) }

        #expect(events.contains(.toolCallStarted(name: "skills_list", callID: "ollama_0")))
        #expect(events.contains(.toolCallFinished(name: "skills_list", callID: "ollama_0", isError: false)))
        #expect(events.contains(.completed(finalText: "Done listing skills.")))
        #expect(mockTransport.requests.count == 2)
    }

    @Test("SwiftLiteRunner sends Anthropic tool_use/tool_result blocks for parallel tool calls across turns")
    func swiftLiteAnthropicToolLoop() async throws {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        let turnCounter = Mutex(0)
        let transport = MockHTTPTransport { _ in
            let turn = turnCounter.withLock { c -> Int in
                c += 1
                return c
            }
            let lines = turn == 1 ? [
                "event: message_start",
                #"data: {"type":"message_start","message":{"usage":{"input_tokens":100}}}"#,
                "",
                #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
                #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Checking."}}"#,
                #"data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_a","name":"skills_list","input":{}}}"#,
                #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_b","name":"skills_show","input":{}}}"#,
                #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"name\":"}}"#,
                #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"github\"}"}}"#,
                #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":20}}"#
            ] : [
                #"data: {"type":"message_start","message":{"usage":{"input_tokens":300}}}"#,
                #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Done."}}"#,
                #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}"#
            ]
            return LiteHTTPResponse(statusCode: 200, lines: makeLineStream(lines))
        }
        let runner = SwiftLiteRunnerHarness(
            config: LiteEndpointConfig(
                provider: .anthropicMessages,
                baseURL: URL(string: "https://api.anthropic.com")!,
                model: "claude-sonnet-5-5",
                apiKey: "sk-test"
            ),
            dispatcher: dispatcher,
            transport: transport
        )
        var events: [HarnessEvent] = []
        for await ev in await runner.start(request: HarnessRequest(prompt: "Show skills", systemPrompt: "Be brief.")) {
            events.append(ev)
        }

        #expect(events.last == .completed(finalText: "Done."))
        #expect(events.contains(.usage(inputTokens: 400, outputTokens: 25, costMicros: 0)))
        #expect(transport.requests.count == 2)
        let second = try #require(transport.requests.last)
        #expect(second.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(second.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        let bodyData = try #require(second.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let system = try #require(body["system"] as? [[String: Any]])
        #expect(NSArray(array: system).isEqual(to: [["type": "text", "text": "Be brief.", "cache_control": ["type": "ephemeral"]]]))

        // Tool results are dispatched for real; replay the same calls to get their exact content.
        let listResult = await dispatcher.dispatch(AgentToolCall(id: "toolu_a", name: "skills_list", argumentsJSON: "{}"), context: AgentPolicyContext())
        let showResult = await dispatcher.dispatch(AgentToolCall(id: "toolu_b", name: "skills_show", argumentsJSON: #"{"name":"github"}"#), context: AgentPolicyContext())
        func toolResult(_ id: String, _ result: AgentToolResult) -> [String: Any] {
            var block: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": result.contentJSON]
            if result.isError { block["is_error"] = true }
            return block
        }
        var expected: [[String: Any]] = [
            ["role": "user", "content": "Show skills"],
            ["role": "assistant", "content": [
                ["type": "text", "text": "Checking."],
                ["type": "tool_use", "id": "toolu_a", "name": "skills_list", "input": [String: Any]()],
                ["type": "tool_use", "id": "toolu_b", "name": "skills_show", "input": ["name": "github"]]
            ]],
            ["role": "user", "content": [toolResult("toolu_a", listResult), toolResult("toolu_b", showResult)]]
        ]
        // The rolling cache breakpoint rides on the newest block only.
        var lastBlocks = try #require(expected[2]["content"] as? [[String: Any]])
        lastBlocks[1]["cache_control"] = ["type": "ephemeral"]
        expected[2]["content"] = lastBlocks
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(NSArray(array: messages).isEqual(to: expected))
    }

    @Test("IntelligenceRouter enforces keepOnThisMac and Claude/Codex stream parsers handle NDJSON/JSONL")
    func routerAndParsers() async throws {
        let router = IntelligenceRouter()

        // keepOnThisMac blocks claudeCode even if preferred.
        await #expect(throws: IntelligenceRoutingError.localOnlyBlocked(.claudeCode)) {
            _ = try await router.selectHarness(
                modelTier: .best,
                keepOnThisMac: true,
                preferredHarness: .claudeCode,
                availableHarnesses: [.claudeCode, .foundationModels]
            )
        }

        let localPick = try await router.selectHarness(
            modelTier: .best,
            keepOnThisMac: true,
            availableHarnesses: [.claudeCode, .codex, .swiftLite],
            localSwiftLiteIsLoopbackOllama: true
        )
        #expect(localPick == .swiftLite)

        // Claude NDJSON line parsing.
        var claudeFinal = ""
        let c1 = ClaudeCodeHarness.parseNDJSONLine(
            Data(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello"}}"#.utf8),
            finalText: &claudeFinal
        )
        #expect(c1 == .textDelta("Hello"))
        #expect(claudeFinal == "Hello")

        // Codex JSONL line parsing.
        var codexFinal = ""
        let x1 = CodexHarness.parseJSONLLine(
            Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"Codex OK"}}"#.utf8),
            finalText: &codexFinal
        )
        #expect(x1 == .textDelta("Codex OK"))
        #expect(codexFinal == "Codex OK")
    }

    @Test("IntelligenceRouter enforces ScopeTaintGate on Private Space and HarnessLifecycleGate idle reap & forceKillAll")
    func routerPrivateSpaceAndHarnessLifecycleGate() async throws {
        let router = IntelligenceRouter(maxChildren: 2)

        // Private Space blocks cloud harnesses via ScopeTaintGate.
        await #expect(throws: IntelligenceRoutingError.localOnlyBlocked(.claudeCode)) {
            _ = try await router.selectHarness(
                modelTier: .best,
                keepOnThisMac: false,
                preferredHarness: .claudeCode,
                availableHarnesses: [.claudeCode, .foundationModels],
                isPrivateSpace: true
            )
        }
        #expect(await router.lastScopeTaintGate.isPrivateSpace == true)
        #expect(await router.lastScopeTaintGate.cloudDispatchAllowed == false)

        let privateLocal = try await router.selectHarness(
            modelTier: .best,
            keepOnThisMac: false,
            availableHarnesses: [.claudeCode, .codex, .foundationModels],
            isPrivateSpace: true
        )
        #expect(privateLocal == .foundationModels)

        // HarnessLifecycleGate: turn cannot dispatch before channel bind, children capped at maxChildren,
        // and idle reap requires zero pending approvals, tasks, and children.
        #expect(await router.dispatchTurn() == false)
        await router.bindChannel()
        #expect(await router.dispatchTurn() == true)

        let mockTransport = MockStoppableHarnessTransport()
        #expect(await router.spawnChild(transport: mockTransport) == true)
        #expect(await router.spawnChild() == true)
        #expect(await router.spawnChild() == false) // maxChildren = 2

        await router.beginApproval()
        await router.beginTask()
        #expect(await router.attemptIdleReap() == false)

        await router.finishApproval()
        #expect(await router.attemptIdleReap() == false) // task & children still pending

        // forceKillAll stops active transports and clears children, approvals, and tasks.
        await router.forceKillAll()
        #expect(await mockTransport.stopCount == 1)
        let gateAfterKill = await router.lifecycleGateState()
        #expect(gateAfterKill.activeChildren == 0)
        #expect(gateAfterKill.pendingApprovals == 0)
        #expect(gateAfterKill.pendingTasks == 0)
        #expect(gateAfterKill.reaped == true)
        #expect(gateAfterKill.turnDispatched == false)
        #expect(gateAfterKill.channelBound == false)

        // When zero pending work remains, attemptIdleReap returns true.
        await router.bindChannel()
        #expect(await router.dispatchTurn() == true)
        #expect(await router.attemptIdleReap() == true)
        #expect(await router.lifecycleGateState().reaped == true)
    }

    @Test("IntelligenceRouter.runSupervised enforces SpendLedger reservation/settlement and HarnessLifecycleGate")
    func supervisedRouterExecution() async throws {
        let ledger = SpendLedger(monthlyCapMicros: 100_000)
        let router = IntelligenceRouter(spendLedger: ledger, maxChildren: 2)
        let transport = MockUsageHarnessTransport(costMicros: 12_500)

        let cost = try await router.runSupervised(
            transport: transport,
            request: HarnessRequest(prompt: "Summarize"),
            estimatedMicros: 40_000
        )
        #expect(cost == 12_500)
        #expect(await ledger.spentMicros == 12_500)
        #expect(await ledger.reservedMicros == 0)
        #expect(await ledger.remainingMicros == 87_500)
        let gate = await router.lifecycleGateState()
        #expect(gate.activeChildren == 0)
        #expect(gate.pendingTasks == 0)
        #expect(gate.reaped == true)

        // Requesting more than remaining cap fails cleanly via SpendLedgerError.
        await #expect(throws: SpendLedgerError.self) {
            _ = try await router.runSupervised(
                transport: transport,
                request: HarnessRequest(prompt: "Over budget"),
                estimatedMicros: 95_000
            )
        }
    }

    @Test("IntelligenceRouter prioritizes wrapped harnesses (claudeCode, codex, acp) and enforces local-only rules")
    func routerWrappedHarnessPriority() async throws {
        let router = IntelligenceRouter()
        let allAvailable: Set<HarnessKind> = [.foundationModels, .swiftLite, .claudeCode, .codex, .acp]

        // .auto, .smart, .best prefer wrapped user harnesses over foundationModels and swiftLite.
        #expect(try await router.selectHarness(modelTier: .auto, keepOnThisMac: false, availableHarnesses: allAvailable) == .claudeCode)
        #expect(try await router.selectHarness(modelTier: .smart, keepOnThisMac: false, availableHarnesses: [.foundationModels, .codex, .acp, .swiftLite]) == .codex)
        #expect(try await router.selectHarness(modelTier: .best, keepOnThisMac: false, availableHarnesses: [.foundationModels, .acp, .swiftLite]) == .acp)

        // .swiftLite is strictly last-resort fallback.
        #expect(try await router.selectHarness(modelTier: .auto, keepOnThisMac: false, availableHarnesses: [.foundationModels, .swiftLite]) == .foundationModels)
        #expect(try await router.selectHarness(modelTier: .auto, keepOnThisMac: false, availableHarnesses: [.swiftLite]) == .swiftLite)

        // .fast prefers .foundationModels first, then wrapped harnesses, then .swiftLite.
        #expect(try await router.selectHarness(modelTier: .fast, keepOnThisMac: false, availableHarnesses: allAvailable) == .foundationModels)
        #expect(try await router.selectHarness(modelTier: .fast, keepOnThisMac: false, availableHarnesses: [.acp, .swiftLite]) == .acp)

        // keepOnThisMac and Private Space block .acp as well as .claudeCode and .codex.
        await #expect(throws: IntelligenceRoutingError.localOnlyBlocked(.acp)) {
            _ = try await router.selectHarness(
                modelTier: .best,
                keepOnThisMac: true,
                preferredHarness: .acp,
                availableHarnesses: allAvailable
            )
        }
        await #expect(throws: IntelligenceRoutingError.localOnlyBlocked(.acp)) {
            _ = try await router.selectHarness(
                modelTier: .best,
                keepOnThisMac: false,
                preferredHarness: .acp,
                availableHarnesses: allAvailable,
                isPrivateSpace: true
            )
        }
    }

    @Test("ClaudeCodeHarness generates self-contained --mcp-stdio config, --allowedTools, and result textDelta fallback")
    func claudeSelfContainedConfigAndResultFallback() throws {
        let req = HarnessRequest(
            prompt: "Inspect page",
            systemPrompt: "Layered Ohm context",
            model: "sonnet",
            mcpSocketPath: "/tmp/ohm-test.sock",
            mcpNonce: "deadbeef"
        )
        let (dir, configURL) = try ClaudeCodeHarness.writeMCPConfig(
            ohmBinaryPath: "/Applications/Ohm.app/Contents/MacOS/Ohm",
            ohmMCPBaseArgs: ["--mcp-stdio"],
            socketPath: "/tmp/ohm-test.sock",
            nonce: "deadbeef"
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let data = try Data(contentsOf: configURL)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try #require(json["mcpServers"] as? [String: Any])
        let ohm = try #require(servers["ohm"] as? [String: Any])
        #expect(ohm["command"] as? String == "/Applications/Ohm.app/Contents/MacOS/Ohm")
        #expect(ohm["args"] as? [String] == ["--mcp-stdio", "--socket", "/tmp/ohm-test.sock", "--nonce", "deadbeef"])
        #expect((ohm["env"] as? [String: String])?["OHM_MCP_NONCE"] == "deadbeef")

        let args = ClaudeCodeHarness.buildArguments(
            executablePath: "/usr/local/bin/claude",
            request: req,
            mcpConfigPath: configURL.path
        )
        #expect(args.contains("--mcp-config"))
        #expect(args.contains(configURL.path))
        #expect(args.contains("--allowedTools"))
        #expect(args.contains("mcp__ohm__*"))
        #expect(!args.contains("--append-system-prompt"))
        let systemPromptIndex = try #require(args.firstIndex(of: "--system-prompt"))
        #expect(args[systemPromptIndex + 1].hasSuffix("Layered Ohm context"))

        // Result event without prior stream_event deltas must emit .textDelta + .usage.
        var noPriorFinal = ""
        let eventsNoPrior = ClaudeCodeHarness.parseNDJSONEvents(
            Data(#"{"type":"result","result":"Final summary","total_cost_usd":0.02,"usage":{"input_tokens":10,"output_tokens":5}}"#.utf8),
            finalText: &noPriorFinal
        )
        #expect(noPriorFinal == "Final summary")
        #expect(eventsNoPrior == [
            .textDelta("Final summary"),
            .usage(inputTokens: 10, outputTokens: 5, costMicros: 20_000)
        ])

        // Result event AFTER prior stream_event deltas must NOT duplicate .textDelta.
        var withPriorFinal = "Streamed"
        let eventsWithPrior = ClaudeCodeHarness.parseNDJSONEvents(
            Data(#"{"type":"result","result":"Streamed","total_cost_usd":0.01}"#.utf8),
            finalText: &withPriorFinal
        )
        #expect(eventsWithPrior == [.usage(inputTokens: 0, outputTokens: 0, costMicros: 10_000)])

        // Cached prompt tokens count toward input, matching Codex's `input_tokens`.
        var cachedFinal = "x"
        let cachedEvents = ClaudeCodeHarness.parseNDJSONEvents(
            Data(#"{"type":"result","result":"x","total_cost_usd":0.01,"usage":{"input_tokens":4,"cache_creation_input_tokens":100,"cache_read_input_tokens":5000,"output_tokens":9}}"#.utf8),
            finalText: &cachedFinal
        )
        #expect(cachedEvents == [.usage(inputTokens: 5104, outputTokens: 9, costMicros: 10_000)])
    }

    @Test("Claude Guard browser turns replace the coding prompt and skip CLAUDE.md/auto-memory; full access keeps both")
    func claudeLeanBrowserTurn() {
        let base = ["PATH": "/usr/bin", "HOME": "/Users/x"]
        let guardReq = HarnessRequest(prompt: "Go", systemPrompt: "Ohm Context", mcpSocketPath: "/tmp/ohm.sock", mcpNonce: "n1")
        let guardArgs = ClaudeCodeHarness.buildArguments(executablePath: "claude", request: guardReq, mcpConfigPath: "/tmp/mcp.json")
        let i = guardArgs.firstIndex(of: "--system-prompt")
        #expect(i.map { guardArgs[$0 + 1] } == guardReq.leanBrowserInstructions)
        #expect(!guardArgs.contains("--append-system-prompt"))
        let guardEnv = ClaudeCodeHarness.environment(for: guardReq, base: base)
        #expect(guardEnv["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")
        #expect(guardEnv["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1")
        #expect(guardEnv["ENABLE_TOOL_SEARCH"] == "false")
        #expect(guardEnv["OHM_MCP_NONCE"] == "n1")
        #expect(guardEnv["PATH"] == "/usr/bin")

        // Private Space forces Guard, so it always gets the lean prompt and no user-global memory.
        let privateReq = HarnessRequest(
            prompt: "Go",
            systemPrompt: "Ohm Context",
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        #expect(ClaudeCodeHarness.buildArguments(executablePath: "claude", request: privateReq, mcpConfigPath: "/tmp/mcp.json").contains("--system-prompt"))
        #expect(ClaudeCodeHarness.environment(for: privateReq, base: base)["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")

        // Full access in a bound workspace (coding) and MCP-less turns keep Claude Code's own prompt, CLAUDE.md, and memory.
        let fullReq = HarnessRequest(
            prompt: "Fix", systemPrompt: "Ohm Context", workingDirectory: URL(fileURLWithPath: "/tmp/ohm-repo", isDirectory: true),
            permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock")
        let fullArgs = ClaudeCodeHarness.buildArguments(executablePath: "claude", request: fullReq, mcpConfigPath: "/tmp/mcp.json")
        #expect(fullArgs.contains("--append-system-prompt") && !fullArgs.contains("--system-prompt"))
        #expect(ClaudeCodeHarness.environment(for: fullReq, base: base)["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == nil)
        let plainReq = HarnessRequest(prompt: "Hi", systemPrompt: "Ohm Context")
        #expect(ClaudeCodeHarness.buildArguments(executablePath: "claude", request: plainReq, mcpConfigPath: nil).contains("--append-system-prompt"))
        #expect(ClaudeCodeHarness.environment(for: plainReq, base: base) == base)
    }

    @Test("CodexHarness builds layered MCP -c overrides, prepends systemPrompt, and parses item.started mcp_tool_call")
    func codexArgumentBuilderAndItemStarted() throws {
        let req = HarnessRequest(
            prompt: "Summarize PR",
            systemPrompt: "Ohm Context Layer",
            model: "gpt-5-codex",
            workingDirectory: URL(fileURLWithPath: "/tmp/repo", isDirectory: true),
            mcpSocketPath: "/tmp/ohm-codex.sock",
            mcpNonce: "nonce123"
        )
        let args = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            ohmBinaryPath: "/Applications/Ohm.app/Contents/MacOS/Ohm",
            ohmMCPBaseArgs: ["--mcp-stdio"],
            request: req
        )

        #expect(args.contains(#"mcp_servers.ohm.command="/Applications/Ohm.app/Contents/MacOS/Ohm""#))
        #expect(args.contains(#"mcp_servers.ohm.args=["--mcp-stdio","--socket","/tmp/ohm-codex.sock","--nonce","nonce123"]"#))
        for toolName in [
            "browser_tabs", "browser_snapshot", "browser_read", "browser_act",
            "browser_screenshot", "browser_repl", "memory_search", "memory_read",
            "memory_propose", "skills_list", "skills_show"
        ] {
            #expect(args.contains(#"mcp_servers.ohm.tools.\#(toolName).approval_mode="approve""#))
        }
        #expect(args.last == "Ohm Context Layer\n\nSummarize PR")

        var finalText = ""
        let started = CodexHarness.parseJSONLLine(
            Data(#"{"type":"item.started","item":{"id":"call_1","type":"mcp_tool_call","tool":"browser_snapshot"}}"#.utf8),
            finalText: &finalText
        )
        #expect(started == .toolCallStarted(name: "browser_snapshot", callID: "call_1"))
    }

    @Test("ACPHarness completes initialize -> session/new -> session/prompt -> streaming updates -> stop()")
    func acpHarnessEndToEndAndStop() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-acp-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let receivedLog = dir.appendingPathComponent("received.jsonl")
        let scriptURL = dir.appendingPathComponent("mock-acp.py")
        let script = """
        #!/usr/bin/env python3
        import json, sys, time

        log_path = \(String(reflecting: receivedLog.path))
        mode = sys.argv[1] if len(sys.argv) > 1 else "ok"

        def write_msg(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            with open(log_path, "a") as f:
                f.write(line + "\\n")
            msg = json.loads(line)
            method = msg.get("method")
            rpc_id = msg.get("id")
            if method == "initialize":
                write_msg({"jsonrpc": "2.0", "id": rpc_id, "result": {"protocolVersion": 1, "agentInfo": {"name": "mock-acp"}}})
            elif method == "session/new":
                write_msg({"jsonrpc": "2.0", "id": rpc_id, "result": {"sessionId": "sess-42"}})
            elif method == "session/prompt":
                if mode == "hang":
                    time.sleep(30)
                    break
                if mode == "error":
                    write_msg({"jsonrpc": "2.0", "id": rpc_id, "error": {"code": -32000, "message": "Mock ACP failure"}})
                    break
                write_msg({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "sess-42",
                        "update": {"sessionUpdate": "tool_call", "toolCallId": "tc-1", "title": "browser_snapshot"}
                    }
                })
                write_msg({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "sess-42",
                        "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc-1", "status": "completed"}
                    }
                })
                write_msg({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "sess-42",
                        "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Hello "}}
                    }
                })
                write_msg({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "sess-42",
                        "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "ACP!"}}
                    }
                })
                write_msg({"jsonrpc": "2.0", "id": rpc_id, "result": {"stopReason": "end_turn"}})
                break
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        chmod(scriptURL.path, 0o755)

        let harness = ACPHarness(
            executablePath: scriptURL.path,
            arguments: ["ok"],
            displayName: "MockACP",
            ohmExecutablePath: "/Applications/Ohm.app/Contents/MacOS/Ohm",
            ohmMCPBaseArgs: ["--mcp-stdio"],
            idleTimeoutSeconds: 10.0
        )
        let req = HarnessRequest(
            prompt: "Check tab",
            systemPrompt: "Ohm layer",
            workingDirectory: dir,
            mcpSocketPath: "/tmp/ohm-acp.sock",
            mcpNonce: "acpnonce"
        )
        var events: [HarnessEvent] = []
        let stream = await harness.start(request: req)
        for await ev in stream {
            events.append(ev)
        }

        #expect(events == [
            .toolCallStarted(name: "browser_snapshot", callID: "tc-1"),
            .toolCallFinished(name: "browser_snapshot", callID: "tc-1", isError: false),
            .textDelta("Hello "),
            .textDelta("ACP!"),
            .completed(finalText: "Hello ACP!")
        ])

        let loggedLines = try String(contentsOf: receivedLog, encoding: .utf8)
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(loggedLines.count == 3)
        #expect(loggedLines[0]["method"] as? String == "initialize")
        #expect(loggedLines[1]["method"] as? String == "session/new")
        let sessionParams = try #require(loggedLines[1]["params"] as? [String: Any])
        // Guard turns launch ACP agents from the neutral temp folder, never the bound repo or Ohm's own cwd.
        #expect(sessionParams["cwd"] as? String == FileManager.default.temporaryDirectory.path)
        #expect(sessionParams["permissionMode"] as? String == "guard")
        let mcpServers = try #require(sessionParams["mcpServers"] as? [[String: Any]])
        #expect(mcpServers.first?["name"] as? String == "ohm")
        #expect(mcpServers.first?["command"] as? String == "/Applications/Ohm.app/Contents/MacOS/Ohm")
        #expect(mcpServers.first?["args"] as? [String] == ["--mcp-stdio", "--socket", "/tmp/ohm-acp.sock", "--nonce", "acpnonce"])
        #expect(loggedLines[2]["method"] as? String == "session/prompt")
        let promptParams = try #require(loggedLines[2]["params"] as? [String: Any])
        let promptBlocks = try #require(promptParams["prompt"] as? [[String: Any]])
        #expect(promptBlocks.first?["text"] as? String == "Ohm layer\n\nCheck tab")

        // JSON-RPC error surfaces as .failed(message:).
        let errorHarness = ACPHarness(executablePath: scriptURL.path, arguments: ["error"])
        var errEvents: [HarnessEvent] = []
        for await ev in await errorHarness.start(request: HarnessRequest(prompt: "Fail")) {
            errEvents.append(ev)
        }
        #expect(errEvents == [.failed(message: "Mock ACP failure")])

        // stop() cleanly terminates a hanging ACP subprocess.
        let hangHarness = ACPHarness(executablePath: scriptURL.path, arguments: ["hang"], idleTimeoutSeconds: 30.0)
        let hangStream = await hangHarness.start(request: HarnessRequest(prompt: "Hang"))
        let drainTask = Task {
            for await _ in hangStream {}
        }
        try await Task.sleep(for: .milliseconds(150))
        await hangHarness.stop()
        await drainTask.value
    }

    @Test("OhmContextLayer layers active tab, host memory, FTS5 recall, matching site skill, attachments, and Private Space zero-I/O")
    func ohmContextLayerAndPrivateZeroIO() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-ctx-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let spy = ContextLayerSpy()
        let index = MemorySearchIndex(databaseURL: dir.appendingPathComponent(".index/memory-fts5.sqlite"), spy: spy)
        let vault = MemoryVault(rootDirectory: dir, io: spy, searchIndex: index)

        _ = try await vault.rememberDirect(
            text: "GitHub PRs in this repo require swift test before merge",
            category: .site,
            host: "github.com",
            isPrivateSpace: false
        )
        _ = try await vault.rememberDirect(
            text: "Prefer concise diff summaries for swift test failures",
            category: .general,
            isPrivateSpace: false
        )

        let ghTab = AgentTabSummary(
            id: UUID(),
            title: "Pull Request #42",
            urlString: "https://github.com/acme/ohm/pull/42",
            isPrivate: false,
            isActive: true
        )
        let secondTab = AgentTabSummary(
            id: UUID(),
            title: "Docs",
            urlString: "https://developer.apple.com",
            isPrivate: false,
            isActive: false
        )
        let attachment = OhmContextAttachment(kind: .element, title: "Picked Button", detail: "Merge pull request")

        let built = await OhmContextLayer.build(
            prompt: "swift test",
            activeTab: ghTab,
            attachedTabs: [ghTab, secondTab],
            attachments: [attachment],
            memoryVault: vault,
            isPrivateSpace: false
        )
        #expect(built.siteMemoryCount == 1)
        #expect(built.ftsRecallCount >= 1 && built.ftsRecallCount <= 5)
        #expect(built.matchedSkillName == "github")
        #expect(built.systemPrompt.contains("https://github.com/acme/ohm/pull/42"))
        #expect(built.systemPrompt.contains("Pull Request #42"))
        #expect(built.systemPrompt.contains("Docs (https://developer.apple.com)"))
        #expect(built.systemPrompt.contains("GitHub PRs in this repo require swift test before merge"))
        #expect(built.systemPrompt.contains("# Skill: GitHub (`github.com`)"))
        #expect(built.systemPrompt.contains("[element] Picked Button: Merge pull request"))
        #expect(built.systemPrompt.contains("browser_snapshot"))
        #expect(built.systemPrompt.contains("memory_propose"))

        // Private Space MUST perform ZERO vault/FTS5 I/O and exclude all tabs, memory, and site skills.
        spy.reset()
        let privateBuilt = await OhmContextLayer.build(
            prompt: "swift test",
            activeTab: ghTab,
            attachedTabs: [ghTab, secondTab],
            attachments: [attachment],
            memoryVault: vault,
            isPrivateSpace: true
        )
        #expect(spy.operations.isEmpty)
        #expect(privateBuilt.siteMemoryCount == 0)
        #expect(privateBuilt.ftsRecallCount == 0)
        #expect(privateBuilt.matchedSkillName == nil)
        #expect(!privateBuilt.systemPrompt.contains("github.com"))
        #expect(!privateBuilt.systemPrompt.contains("require swift test"))
        #expect(privateBuilt.systemPrompt.contains("Private Space is active"))
    }
}

private final class ContextLayerSpy: MemoryVaultIO, MemorySearchIndexSpy, @unchecked Sendable {
    private let underlying = DiskMemoryVaultIO()
    private let _ops = Mutex<[String]>([])

    var operations: [String] { _ops.withLock { $0 } }

    func reset() {
        _ops.withLock { $0.removeAll() }
    }

    func recordIndexOperation(_ operation: String) {
        _ops.withLock { $0.append("index:\(operation)") }
    }

    func fileExists(at url: URL) -> Bool {
        _ops.withLock { $0.append("exists:\(url.lastPathComponent)") }
        return underlying.fileExists(at: url)
    }

    func createDirectory(at url: URL) throws {
        _ops.withLock { $0.append("mkdir:\(url.lastPathComponent)") }
        try underlying.createDirectory(at: url)
    }

    func readData(at url: URL) throws -> Data {
        _ops.withLock { $0.append("read:\(url.lastPathComponent)") }
        return try underlying.readData(at: url)
    }

    func writeData(_ data: Data, to url: URL) throws {
        _ops.withLock { $0.append("write:\(url.lastPathComponent)") }
        try underlying.writeData(data, to: url)
    }

    func removeItem(at url: URL) throws {
        _ops.withLock { $0.append("remove:\(url.lastPathComponent)") }
        try underlying.removeItem(at: url)
    }

    func listFiles(under directory: URL) throws -> [URL] {
        _ops.withLock { $0.append("list:\(directory.lastPathComponent)") }
        return try underlying.listFiles(under: directory)
    }
}

private actor MockUsageHarnessTransport: HarnessTransport {
    nonisolated let kind: HarnessKind = .claudeCode
    let costMicros: Int64

    init(costMicros: Int64) {
        self.costMicros = costMicros
    }

    func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        AsyncStream { continuation in
            continuation.yield(.textDelta("OK"))
            continuation.yield(.usage(inputTokens: 10, outputTokens: 5, costMicros: costMicros))
            continuation.yield(.completed(finalText: "OK"))
            continuation.finish()
        }
    }

    func stop() async {}
}

actor MockStoppableHarnessTransport: HarnessTransport {
    nonisolated let kind: HarnessKind = .claudeCode
    private(set) var stopCount = 0

    func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        AsyncStream { $0.finish() }
    }

    func stop() async {
        stopCount += 1
    }
}

@Suite("Aside++ Bridge, Tools, SessionRegistry, CLI & Playwright REPL")
struct AsidePlusPlusParityTests {
    @Test("Background tabs, navigate, pdf, viewport, wait, spaces, bring_to_front, and rootRef snapshot tools")
    func newAsideToolsAndPolicyGates() async throws {
        let artifactsDir = URL(fileURLWithPath: "/tmp/ohm-tools-art-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: artifactsDir) }

        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, artifactsDirectory: artifactsDir)

        // 1. browser_open with background: true uses openBackgroundTab & auto-attaches tabID
        let bgOpen = await dispatcher.dispatch(
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://docs.example.com/guide","background":true}"#)
        )
        #expect(!bgOpen.isError)
        let bgTab = try JSONDecoder().decode(AgentTabSummary.self, from: Data(bgOpen.contentJSON.utf8))
        #expect(bgTab.isBackground == true)
        #expect(bgTab.isActive == false)
        #expect(await dispatcher.attachedTabIDs.contains(bgTab.id))

        // 2. browser_snapshot forwards ref (rootRef)
        let scopedSnap = await dispatcher.dispatch(
            AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)","ref":"e1","interactiveOnly":true}"#)
        )
        #expect(!scopedSnap.isError)
        #expect(await bridge.lastSnapshotRootRef == "e1")

        // 3. browser_navigate goto/back/forward/reload
        let navGoto = await dispatcher.dispatch(
            AgentToolCall(name: "browser_navigate", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)","action":"goto","url":"https://docs.example.com/api"}"#)
        )
        #expect(!navGoto.isError)
        #expect(navGoto.contentJSON.contains("https://docs.example.com/api"))

        let navBack = await dispatcher.dispatch(
            AgentToolCall(name: "browser_navigate", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)","action":"back"}"#)
        )
        #expect(!navBack.isError)

        // 4. browser_viewport & browser_wait & browser_spaces & browser_bring_to_front
        let vpRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_viewport", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)","width":390,"height":844}"#)
        )
        #expect(!vpRes.isError)
        let recordedVP = await bridge.lastViewport
        #expect(recordedVP?.width == 390 && recordedVP?.height == 844)

        let waitFound = await dispatcher.dispatch(
            AgentToolCall(name: "browser_wait", argumentsJSON: ##"{"tabID":"\##(bgTab.id.uuidString)","selector":"#ready","timeoutMs":500}"##)
        )
        #expect(!waitFound.isError)
        #expect(waitFound.contentJSON.contains("\"found\":true"))

        let waitMissing = await dispatcher.dispatch(
            AgentToolCall(name: "browser_wait", argumentsJSON: ##"{"tabID":"\##(bgTab.id.uuidString)","selector":"#missing","timeoutMs":200}"##)
        )
        #expect(!waitMissing.isError)
        #expect(waitMissing.contentJSON.contains("\"found\":false"))

        let spacesRes = await dispatcher.dispatch(AgentToolCall(name: "browser_spaces", argumentsJSON: "{}"))
        #expect(!spacesRes.isError)
        #expect(spacesRes.contentJSON.contains("Work"))

        let frontRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_bring_to_front", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)"}"#)
        )
        #expect(!frontRes.isError)
        #expect(await bridge.activeTabID() == bgTab.id)

        // 5. browser_pdf base64 + jailed filename + path escape rejection
        let pdfBase64 = await dispatcher.dispatch(
            AgentToolCall(name: "browser_pdf", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)"}"#)
        )
        #expect(!pdfBase64.isError)
        #expect(pdfBase64.contentJSON.contains("base64PDF"))

        let pdfSaved = await dispatcher.dispatch(
            AgentToolCall(name: "browser_pdf", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)","filename":"sub/report.pdf"}"#)
        )
        #expect(!pdfSaved.isError)
        #expect(pdfSaved.contentJSON.contains("artifacts/sub/report.pdf"))
        let savedData = try Data(contentsOf: artifactsDir.appendingPathComponent("sub/report.pdf"))
        #expect(savedData.starts(with: Data("%PDF".utf8)))

        let pdfEscape = await dispatcher.dispatch(
            AgentToolCall(name: "browser_pdf", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)","filename":"../escape.pdf"}"#)
        )
        #expect(pdfEscape.isError)

        // 6. Trust Dial Look blocks mutating tools, allows read-only tools
        let lookCtx = AgentPolicyContext(trustDialMode: .look)
        #expect((await dispatcher.dispatch(AgentToolCall(name: "browser_navigate", argumentsJSON: #"{"action":"reload"}"#), context: lookCtx)).isError)
        #expect((await dispatcher.dispatch(AgentToolCall(name: "browser_viewport", argumentsJSON: #"{"width":800,"height":600}"#), context: lookCtx)).isError)
        #expect((await dispatcher.dispatch(AgentToolCall(name: "browser_bring_to_front", argumentsJSON: #"{"tabID":"\#(bgTab.id.uuidString)"}"#), context: lookCtx)).isError)
        #expect(!(await dispatcher.dispatch(AgentToolCall(name: "browser_spaces", argumentsJSON: "{}"), context: lookCtx)).isError)
    }

    @Test("AgentSessionRegistry persists lifecycle (steer/queue/resume/archive/delete) lazily and isolates Private Space")
    func sessionRegistryLifecycleAndPrivateZeroIO() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-sess-reg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Lazy zero-I/O on init
        let registry = AgentSessionRegistry(directoryURL: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(await registry.listSessions().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.path))

        let created = try await registry.createSession(
            title: "Investigate checkout flow",
            harnessName: "claudeCode",
            backgroundTabIDs: [UUID()]
        )
        #expect(created.status == .running)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("sessions.json").path))

        _ = try await registry.steer(id: created.id, instruction: "Focus on subtotal calculation")
        _ = try await registry.queue(id: created.id, prompt: "Verify shipping estimate")
        let steered = try await registry.consumeSteering(id: created.id)
        #expect(steered == ["Focus on subtotal calculation"])
        #expect(try await registry.consumeSteering(id: created.id).isEmpty)

        let nextPrompt = try await registry.dequeueNextPrompt(id: created.id)
        #expect(nextPrompt == "Verify shipping estimate")
        #expect(try await registry.dequeueNextPrompt(id: created.id) == nil)

        _ = try await registry.stop(id: created.id, summary: "Paused by user")
        #expect(await registry.session(id: created.id)?.status == .stopped)

        let resumed = try await registry.resume(id: created.id, prompt: "Continue from step 2")
        #expect(resumed.status == .running)
        #expect(resumed.queuedPrompts == ["Continue from step 2"])

        _ = try await registry.archive(id: created.id)
        #expect(await registry.listSessions(includeArchived: false).isEmpty)
        #expect(await registry.listSessions(includeArchived: true).count == 1)

        // Reload from disk via a second registry instance
        let reloaded = AgentSessionRegistry(directoryURL: dir)
        let loadedRecord = try #require(await reloaded.session(id: created.id))
        #expect(loadedRecord.status == .archived)
        #expect(loadedRecord.queuedPrompts == ["Continue from step 2"])

        #expect(try await reloaded.delete(id: created.id) == true)
        #expect(await reloaded.listSessions(includeArchived: true).isEmpty)

        // Private Space registry must never touch disk
        let privateDir = dir.appendingPathComponent("private-never-created", isDirectory: true)
        let privateReg = AgentSessionRegistry(directoryURL: privateDir, isPrivateSpace: true)
        _ = try await privateReg.createSession(title: "Private task", harnessName: "foundationModels")
        #expect(!FileManager.default.fileExists(atPath: privateDir.path))
    }

    @Test("OhmCLIArgParser handles Aside shorthand routes and --effort/--timeout/--permission/--space flags")
    func cliShorthandAndFlags() throws {
        #expect(OhmCLIArgParser.routeTopLevel([]) == .usage)
        #expect(OhmCLIArgParser.routeTopLevel(["https://example.com/docs"]) == .openURL(URL(string: "https://example.com/docs")!))
        #expect(OhmCLIArgParser.routeTopLevel(["Summarize this page"]) == .execPrompt(["Summarize this page"]))
        if case .subcommand(let sub, let rest) = OhmCLIArgParser.routeTopLevel(["session", "list", "--all"]) {
            #expect(sub == "session")
            #expect(rest == ["list", "--all"])
        } else {
            Issue.record("Expected subcommand route")
        }

        let opts = try OhmCLIArgParser.parseExec([
            "--effort", "ultrabrowse",
            "--timeout", "2m",
            "--permission", "full-access",
            "--space", "Work",
            "--json",
            "Compare", "pricing"
        ])
        #expect(opts.modelTier == .best)
        #expect(opts.timeoutSeconds == 120.0)
        #expect(opts.trustDialMode == .handsFree)
        #expect(opts.space == "Work")
        #expect(opts.asJSON == true)
        #expect(opts.prompt == "Compare pricing")

        let guardOpts = try OhmCLIArgParser.parseExec(["--permission", "guard", "--timeout", "500ms", "Check"])
        #expect(guardOpts.trustDialMode == .look)
        #expect(guardOpts.timeoutSeconds == 0.5)
    }

    @Test("ohm exec: explicit --harness fails when unavailable while auto falls back")
    func execExplicitHarnessDoesNotFallBack() async throws {
        #expect(try OhmCLIArgParser.parseExec(["Hi"]).harness == nil)
        #expect(try OhmCLIArgParser.parseExec(["--harness", "auto", "Hi"]).harness == nil)
        #expect(try OhmCLIArgParser.parseExec(["--harness", "lite", "Hi"]).harness == .swiftLite)
        #expect(try OhmCLIArgParser.parseExec(["--harness", "Claude", "Hi"]).harness == .claudeCode)
        #expect(throws: AgentSessionRegistryError.self) { try OhmCLIArgParser.parseExec(["--harness", "claud", "Hi"]) }

        // The CLI has no Swift Lite endpoint, so `.swiftLite` is never available; Claude is installed.
        let router = IntelligenceRouter()
        let available: Set<HarnessKind> = [.claudeCode, .codex]
        func select(_ flag: String) async throws -> HarnessKind {
            let harness = try OhmCLIArgParser.parseExec(["--harness", flag, "Hi"]).harness
            return try await router.selectHarness(
                modelTier: .auto,
                keepOnThisMac: harness == .foundationModels,
                preferredHarness: harness,
                availableHarnesses: available,
                requirePreferred: harness != nil
            )
        }
        await #expect(throws: IntelligenceRoutingError.preferredUnavailable(.swiftLite)) { try await select("lite") }
        await #expect(throws: IntelligenceRoutingError.preferredUnavailable(.acp)) { try await select("acp") }
        await #expect(throws: IntelligenceRoutingError.preferredUnavailable(.foundationModels)) { try await select("local") }
        #expect(try await select("auto") == .claudeCode)
        #expect(try await select("codex") == .codex)
        // The app's Ask panel keeps soft preferences: without requirePreferred an unavailable pick still falls back.
        #expect(try await router.selectHarness(modelTier: .auto, keepOnThisMac: false, preferredHarness: .swiftLite, availableHarnesses: available) == .claudeCode)
    }

    @Test("Playwright-style OhmJSREPL supports page/locator/pdf/viewport/wait/background tabs and strictly-jailed fs")
    func playwrightReplAndJailedFS() async throws {
        let artifactsDir = URL(fileURLWithPath: "/tmp/ohm-repl-art-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: artifactsDir) }
        let outsideFile = URL(fileURLWithPath: "/tmp/ohm-repl-outside-\(UUID().uuidString.prefix(8)).txt")
        try Data("TOP_SECRET".utf8).write(to: outsideFile)
        defer { try? FileManager.default.removeItem(at: outsideFile) }

        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, artifactsDirectory: artifactsDir)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5.0, artifactsDirectory: artifactsDir)

        // 1. Page & Locator ergonomics + background tab + pdf + viewport + wait
        let flow = try await repl.evaluate("""
            const active = await attachActiveBrowserTab();
            const curURL = await page.url();
            const curTitle = await page.title();
            const snap = await page.snapshot({ interactive: true });
            await page.locator('e1').fill('Ada');
            await page.locator('e1').click();
            await page.locator('e1').press('Enter');
            await page.locator('e1').selectOption('US');
            await page.locator('e1').hover();
            const txt = await page.locator('e1').textContent();
            await page.setViewportSize({ width: 412, height: 915 });
            const w = await page.waitForSelector('#ready', { timeout: 500 });
            const pdfInfo = await page.pdf({ path: 'exports/page.pdf' });
            const bg = await openBackgroundTab('https://bg.example.com/item');
            const lookedUp = await getTabByTargetId(bg.targetId);
            const bgSnap = await snapshot(bg, { interactive: true });
            const allTabs = await tabs;
            ({ curURL, curTitle, refCount: snap.refs.length, txt, found: w.found, pdfPath: pdfInfo.path, bgID: lookedUp.id, bgURL: bgSnap.url, tabCount: allTabs.length })
            """)
        #expect(flow.valueJSON.contains("\"curTitle\":\"evaluated:document.title || ''\""))
        #expect(flow.valueJSON.contains("\"txt\":\"Add to bag\""))
        #expect(flow.valueJSON.contains("\"found\":true"))
        #expect(flow.valueJSON.contains("\"pdfPath\":\"artifacts/exports/page.pdf\""))
        #expect(flow.valueJSON.contains("\"bgURL\":\"https://bg.example.com/item\""))
        #expect(flow.valueJSON.contains("\"tabCount\":2"))

        let actions = await bridge.recordedActions
        #expect(actions.map(\.action) == ["type", "click", "press", "select", "hover"])
        #expect(actions.first?.text == "Ada")
        let exportedPDF = try Data(contentsOf: artifactsDir.appendingPathComponent("exports/page.pdf"))
        #expect(exportedPDF.starts(with: Data("%PDF".utf8)))

        // 2. Playwright-style page.press(ref, key) and global press/hover/focus/scroll/upload all route
        //    through browser_act with keys as text; a missing ref fails loudly instead of pressing nothing.
        let keyFlow = try await repl.evaluate("""
            await page.press('e1', 'ArrowDown ArrowDown');
            await press('e1', 'Shift+Tab');
            await page.hover('e1');
            await page.locator('e1').focus();
            await page.locator('e1').scroll('up');
            await page.locator('e1').upload('hi', { fileName: 'a.txt' });
            let missingRef = '';
            try { await page.press('Enter'); } catch (e) { missingRef = String(e.message || e); }
            ({ missingRef })
            """)
        #expect(keyFlow.valueJSON.contains("needs the element ref"))
        let keyActions = await bridge.recordedActions.dropFirst(actions.count)
        #expect(keyActions.map(\.action) == ["press", "press", "hover", "focus", "scroll", "upload"])
        #expect(keyActions.map(\.text).prefix(2) == ["ArrowDown ArrowDown", "Shift+Tab"])
        #expect(keyActions.dropFirst(4).first?.text == "up")
        #expect(keyActions.last?.text?.contains("\"fileName\":\"a.txt\"") == true)

        // 3. Jailed fs allows inside ./artifacts/ and rejects ../, ~/, /etc/passwd, and symlinks
        let fsOK = try await repl.evaluate("""
            fs.mkdir('notes', { recursive: true });
            fs.writeFile('notes/hello.txt', 'hello ohm');
            const content = fs.readFile('notes/hello.txt');
            const st = fs.stat('notes/hello.txt');
            const list = fs.readdir('notes');
            ({ content, isFile: st.isFile, size: st.size, list, pwdHasArtifacts: pwd.endsWith('/artifacts') || pwd.includes('ohm-repl-art') })
            """)
        #expect(fsOK.valueJSON.contains("\"content\":\"hello ohm\""))
        #expect(fsOK.valueJSON.contains("\"isFile\":true"))
        #expect(fsOK.valueJSON.contains("\"hello.txt\""))
        #expect(fsOK.valueJSON.contains("\"pwdHasArtifacts\":true"))

        for badJS in [
            "fs.readFile('../outside.txt')",
            "fs.writeFile('../../evil.txt', 'x')",
            "fs.readFile('/etc/passwd')",
            "fs.readFile('~/Downloads/secret.txt')"
        ] {
            await #expect(throws: OhmJSREPLError.self) {
                _ = try await repl.evaluate(badJS)
            }
        }

        // Symlink inside artifacts pointing outside MUST be rejected
        let symlinkURL = artifactsDir.appendingPathComponent("notes/escape-link.txt")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideFile)
        await #expect(throws: OhmJSREPLError.self) {
            _ = try await repl.evaluate("fs.readFile('notes/escape-link.txt')")
        }
    }
}

@Suite("WebMCP Tools & ScreenshotScaler")
struct WebMCPAndScreenshotScalerTests {
    @Test("browser_webmcp_list and browser_webmcp_call enforce TrustDial, DrivingSession, and ConsentCard approval")
    func webMCPToolsAndPolicyGates() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        // 1. browser_webmcp_list is read-only and allowed in TrustDial .look mode.
        let listRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_webmcp_list", argumentsJSON: #"{}"#),
            context: AgentPolicyContext(trustDialMode: .look)
        )
        #expect(!listRes.isError)
        #expect(listRes.contentJSON.contains("search_catalog"))
        #expect(listRes.contentJSON.contains("checkout_submit"))

        // 2. browser_webmcp_call is denied in TrustDial .look mode.
        let lookCallDenied = await dispatcher.dispatch(
            AgentToolCall(name: "browser_webmcp_call", argumentsJSON: #"{"name":"search_catalog","arguments":{"q":"headphones"}}"#),
            context: AgentPolicyContext(trustDialMode: .look)
        )
        #expect(lookCallDenied.isError)
        #expect(lookCallDenied.contentJSON.contains("deniedByTrustDial"))

        // 3. Checkout / submit WebMCP tools require explicit ConsentCard approval even in .handsFree.
        let unapprovedCheckout = await dispatcher.dispatch(
            AgentToolCall(name: "browser_webmcp_call", argumentsJSON: #"{"name":"checkout_submit","arguments":{"total":99}}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
        )
        #expect(unapprovedCheckout.isError)
        #expect(unapprovedCheckout.contentJSON.contains("approvalRequired"))

        let approvedCheckout = await dispatcher.dispatch(
            AgentToolCall(name: "browser_webmcp_call", argumentsJSON: #"{"name":"checkout_submit","arguments":{"total":99}}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: { _ in true })
        )
        #expect(!approvedCheckout.isError)
        #expect(approvedCheckout.contentJSON.contains("\"succeeded\":true"))

        // 4. DrivingSession humanTakeover blocks browser_webmcp_call.
        await dispatcher.humanTakeover()
        let blockedByTakeover = await dispatcher.dispatch(
            AgentToolCall(name: "browser_webmcp_call", argumentsJSON: #"{"name":"search_catalog","arguments":{"q":"desk"}}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree)
        )
        #expect(blockedByTakeover.isError)
        #expect(blockedByTakeover.contentJSON.contains("humanDriving"))
    }

    @Test("ScreenshotScaler downscales 2400x1600 PNG off main thread to <= 1280px and leaves <= 1280px images untouched")
    func screenshotScalerDownscalesLargeRetinaPNG() async throws {
        let largePNG = try makeSolidPNG(width: 2400, height: 1600)
        let scaled = await ScreenshotScaler.downscalePNG(largePNG, maxDimension: 1280)
        let dims = try pngPixelDimensions(scaled)
        #expect(max(dims.width, dims.height) <= 1280)
        #expect(dims.width == 1280)
        #expect(dims.height == 853 || dims.height == 854)

        let smallPNG = try makeSolidPNG(width: 800, height: 600)
        let untouched = await ScreenshotScaler.downscalePNG(smallPNG, maxDimension: 1280)
        #expect(untouched == smallPNG)
    }

    private func makeSolidPNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw BrowserBridgeError.scriptError("CGContext failed")
        }
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = ctx.makeImage() else {
            throw BrowserBridgeError.scriptError("makeImage failed")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else {
            throw BrowserBridgeError.scriptError("CGImageDestinationCreateWithData failed")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw BrowserBridgeError.scriptError("CGImageDestinationFinalize failed")
        }
        return out as Data
    }

    private func pngPixelDimensions(_ data: Data) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            throw BrowserBridgeError.scriptError("Failed to inspect PNG dimensions")
        }
        return (w, h)
    }
}

@Suite("Harness-Opt A: Auto-Diff, Batch & Full Access")
struct HarnessOptATests {
    @Test("browser_act normalizes fill -> type with clearFirst: true and returns post-action snapshot & diff")
    func browserActFillAndAutoDiff() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        // Schema exposes enum actions and returnSnapshot.
        let actDef = try #require(AgentToolCatalog.allTools.first { $0.name == "browser_act" })
        #expect(actDef.inputSchemaJSON.contains("\"fill\""))
        #expect(actDef.inputSchemaJSON.contains("\"scroll\""))
        #expect(actDef.inputSchemaJSON.contains("\"returnSnapshot\""))

        // 1. Default returnSnapshot: true normalizes "fill" -> "type" (clearFirst: true) and returns diff/tree/refsCount.
        let fillRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e1","action":"fill","text":"ada@example.com"}"#)
        )
        #expect(!fillRes.isError)
        let fillJSON = try #require(try JSONSerialization.jsonObject(with: Data(fillRes.contentJSON.utf8)) as? [String: Any])
        #expect(fillJSON["ok"] as? Bool == true)
        #expect(fillJSON["action"] as? String == "type")
        #expect(fillJSON["url"] as? String == "https://shop.example.com/cart")
        #expect(fillJSON["title"] as? String == "Acme Shop")
        #expect(fillJSON["generation"] as? Int == 1)
        #expect((fillJSON["diff"] as? String)?.contains("Add to bag") == true)
        #expect((fillJSON["tree"] as? String)?.contains("[e1]") == true)
        #expect(fillJSON["refsCount"] as? Int == 2)

        let actions = await bridge.recordedActions
        let clearFlags = await bridge.recordedClearFirst
        #expect(actions.count == 1)
        #expect(actions[0].action == "type")
        #expect(actions[0].text == "ada@example.com")
        #expect(clearFlags == [true])
        #expect(await bridge.snapshotCallCount == 1)

        // 2. returnSnapshot: false skips post-action snapshot and "type" uses clearFirst: false.
        let typeRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e1","action":"type","text":"!","returnSnapshot":false}"#)
        )
        #expect(!typeRes.isError)
        let typeJSON = try #require(try JSONSerialization.jsonObject(with: Data(typeRes.contentJSON.utf8)) as? [String: Any])
        #expect(typeJSON["ok"] as? Bool == true)
        #expect(typeJSON["diff"] == nil)
        #expect(await bridge.recordedClearFirst == [true, false])
        #expect(await bridge.snapshotCallCount == 1)
    }

    @Test("browser_open(urls:) loads several background tabs in parallel in one call, in order, with per-URL errors")
    func browserOpenManyURLsInParallel() async throws {
        let bridge = MockBrowserBridge()
        await bridge.setIODelay(.milliseconds(50))
        await bridge.setOverlapBarrier(3)
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        let res = await dispatcher.dispatch(AgentToolCall(
            name: "browser_open",
            argumentsJSON: #"{"urls":["https://swift.example/","","https://rust.example/","https://go.example/"]}"#
        ))
        #expect(!res.isError)
        #expect(await bridge.peakConcurrentOpens == 3, "the three background opens overlapped")
        await bridge.setOverlapBarrier(0) // the reads below run one at a time
        let tabs = try #require(try JSONSerialization.jsonObject(with: Data(res.contentJSON.utf8)) as? [[String: Any]])
        #expect(tabs.map { $0["urlString"] as? String ?? $0["url"] as? String } == [
            "https://swift.example/", "", "https://rust.example/", "https://go.example/"
        ])
        #expect((tabs[1]["error"] as? String)?.contains("url") == true)
        for tab in [tabs[0], tabs[2], tabs[3]] {
            #expect(tab["isBackground"] as? Bool == true)
            #expect((tab["tree"] as? String)?.isEmpty == false)
            let id = try #require(tab["id"] as? String)
            let read = await dispatcher.dispatch(AgentToolCall(name: "browser_read", argumentsJSON: #"{"tabID":"\#(id)"}"#))
            #expect(read.contentJSON.contains(tab["urlString"] as? String ?? "?"))
        }
        // Every opened tab joins the agent's scope so follow-up reads by tabID are authorized.
        #expect(await dispatcher.attachedTabIDs.count == 3)
    }

    @Test("browser_batch executes 3 actions in 1 call and stops immediately on ConsentCard denial or humanTakeover")
    func browserBatchExecutionAndPolicyStops() async throws {
        // 1. Happy path: 3 sequential actions in 1 call with ONE final post-batch snapshot.
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        #expect(AgentToolCatalog.mcpTools.contains { $0.name == "browser_batch" })

        let batchRes = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_batch",
                argumentsJSON: #"{"actions":[{"ref":"e1","action":"fill","text":"Alice"},{"ref":"e2","action":"type","text":"Bob"},{"ref":"e1","action":"click"}]}"#
            )
        )
        #expect(!batchRes.isError)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(batchRes.contentJSON.utf8)) as? [String: Any])
        #expect(json["ok"] as? Bool == true)
        #expect(json["completedCount"] as? Int == 3)
        #expect(json["totalCount"] as? Int == 3)
        let results = try #require(json["results"] as? [[String: Any]])
        #expect(results.count == 3)
        #expect((json["tree"] as? String)?.contains("[e1]") == true)
        #expect((json["diff"] as? String)?.contains("Add to bag") == true)
        #expect(json["refsCount"] as? Int == 2)
        #expect(await bridge.recordedActions.map(\.action) == ["type", "type", "click"])
        #expect(await bridge.recordedClearFirst == [true, false, false])
        #expect(await bridge.snapshotCallCount == 1)

        // 2. Stops immediately on high-impact ConsentCard denial at step 2.
        let denialBridge = MockBrowserBridge()
        let denialDispatcher = AgentToolDispatcher(bridge: denialBridge)
        let deniedBatch = await denialDispatcher.dispatch(
            AgentToolCall(
                name: "browser_batch",
                argumentsJSON: #"{"actions":[{"ref":"e1","action":"fill","text":"Alice"},{"ref":"r_pay","action":"click"},{"ref":"e2","action":"click"}]}"#
            ),
            context: AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: { _ in false })
        )
        #expect(deniedBatch.isError)
        #expect(deniedBatch.contentJSON.contains("approvalRequired"))
        let deniedJSON = try #require(try JSONSerialization.jsonObject(with: Data(deniedBatch.contentJSON.utf8)) as? [String: Any])
        #expect(deniedJSON["ok"] as? Bool == false)
        #expect(deniedJSON["completedCount"] as? Int == 1)
        #expect(deniedJSON["totalCount"] as? Int == 3)
        #expect(await denialBridge.recordedActions.count == 1)

        // 3. Stops immediately on humanTakeover() triggered mid-batch.
        let takeoverBridge = MockBrowserBridge()
        let takeoverDispatcher = AgentToolDispatcher(bridge: takeoverBridge)
        let takeoverBatch = await takeoverDispatcher.dispatch(
            AgentToolCall(
                name: "browser_batch",
                argumentsJSON: #"{"actions":[{"ref":"e1","action":"fill","text":"Bob"},{"ref":"r_submit","action":"click"},{"ref":"e2","action":"click"}]}"#
            ),
            context: AgentPolicyContext(
                trustDialMode: .ask,
                approvalHandler: { _ in
                    await takeoverDispatcher.humanTakeover()
                    return true
                }
            )
        )
        #expect(takeoverBatch.isError)
        #expect(takeoverBatch.contentJSON.contains("humanDriving"))
        let takeoverJSON = try #require(try JSONSerialization.jsonObject(with: Data(takeoverBatch.contentJSON.utf8)) as? [String: Any])
        #expect(takeoverJSON["completedCount"] as? Int == 1)
        #expect(await takeoverBridge.recordedActions.count == 1)
    }

    @Test("browser_open and browser_navigate immediately return interactive snapshot")
    func browserOpenAndNavigateReturnImmediateSnapshot() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        let openRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://docs.example.com/start","background":true}"#)
        )
        #expect(!openRes.isError)
        let openTab = try JSONDecoder().decode(AgentTabSummary.self, from: Data(openRes.contentJSON.utf8))
        #expect(openTab.isBackground == true)
        let openJSON = try #require(try JSONSerialization.jsonObject(with: Data(openRes.contentJSON.utf8)) as? [String: Any])
        #expect((openJSON["tree"] as? String)?.contains("[e1]") == true)
        #expect(openJSON["refsCount"] as? Int == 2)
        #expect(openJSON["generation"] as? Int == 1)

        let navRes = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_navigate",
                argumentsJSON: #"{"tabID":"\#(openTab.id.uuidString)","action":"goto","url":"https://docs.example.com/api"}"#
            )
        )
        #expect(!navRes.isError)
        let navJSON = try #require(try JSONSerialization.jsonObject(with: Data(navRes.contentJSON.utf8)) as? [String: Any])
        #expect(navJSON["urlString"] as? String == "https://docs.example.com/api")
        #expect((navJSON["tree"] as? String)?.contains("[e1]") == true)
        #expect(navJSON["refsCount"] as? Int == 2)
        #expect(navJSON["generation"] as? Int == 2)

        // returnSnapshot: false omits snapshot fields.
        let navNoSnap = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_navigate",
                argumentsJSON: #"{"tabID":"\#(openTab.id.uuidString)","action":"reload","returnSnapshot":false}"#
            )
        )
        #expect(!navNoSnap.isError)
        let noSnapJSON = try #require(try JSONSerialization.jsonObject(with: Data(navNoSnap.contentJSON.utf8)) as? [String: Any])
        #expect(noSnapJSON["tree"] == nil)
        #expect(await bridge.snapshotCallCount == 2)
    }

    @Test("ClaudeCodeHarness and CodexHarness enforce guardMode vs fullAccess and block fullAccess in Private Space")
    func harnessPermissionModesAndPrivateIsolation() throws {
        let cwd = URL(fileURLWithPath: "/tmp/ohm-workspace", isDirectory: true)

        // 1. ClaudeCodeHarness: guardMode vs fullAccess vs Private Space.
        let claudeGuardReq = HarnessRequest(
            prompt: "Inspect",
            workingDirectory: cwd,
            permissionMode: .guardMode,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        let claudeGuardArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/usr/local/bin/claude",
            request: claudeGuardReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(claudeGuardArgs.contains("--allowedTools"))
        #expect(claudeGuardArgs.contains("mcp__ohm__*"))
        #expect(!claudeGuardArgs.contains("--permission-mode"))
        #expect(!claudeGuardArgs.contains("bypassPermissions"))
        #expect(!claudeGuardArgs.contains("--add-dir"))
        #expect(Array(claudeGuardArgs.suffix(2)) == ["--", "Inspect"])

        let claudeFullReq = HarnessRequest(
            prompt: "Edit repo",
            workingDirectory: cwd,
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        let claudeFullArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/usr/local/bin/claude",
            request: claudeFullReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(claudeFullArgs.contains("--permission-mode"))
        #expect(claudeFullArgs.contains("bypassPermissions"))
        #expect(claudeFullArgs.contains("--add-dir"))
        #expect(claudeFullArgs.contains(cwd.path))
        #expect(!claudeFullArgs.contains("--allowedTools"))
        #expect(Array(claudeFullArgs.suffix(2)) == ["--", "Edit repo"])

        let claudePrivateReq = HarnessRequest(
            prompt: "Private",
            workingDirectory: cwd,
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        let claudePrivateArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/usr/local/bin/claude",
            request: claudePrivateReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(!claudePrivateArgs.contains("bypassPermissions"))
        #expect(!claudePrivateArgs.contains("--add-dir"))
        #expect(claudePrivateArgs.contains("--allowedTools"))

        // 2. CodexHarness: guardMode vs fullAccess vs Private Space + browser_batch approval + command_execution parsing.
        let codexGuardArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: claudeGuardReq
        )
        #expect(codexGuardArgs.contains("--sandbox"))
        #expect(codexGuardArgs.contains("read-only"))
        #expect(!codexGuardArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(codexGuardArgs.contains(#"mcp_servers.ohm.tools.browser_batch.approval_mode="approve""#))

        let codexFullArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: claudeFullReq
        )
        #expect(codexFullArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(!codexFullArgs.contains("--sandbox"))
        #expect(codexFullArgs.contains("-C"))
        #expect(codexFullArgs.contains(cwd.path))

        let codexPrivateArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: claudePrivateReq
        )
        #expect(!codexPrivateArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(codexPrivateArgs.contains("--sandbox"))
        #expect(codexPrivateArgs.contains("read-only"))

        var codexText = ""
        let cmdStarted = CodexHarness.parseJSONLLine(
            Data(#"{"type":"item.started","item":{"id":"cmd_1","type":"command_execution","command":"swift test"}}"#.utf8),
            finalText: &codexText
        )
        #expect(cmdStarted == .toolCallStarted(name: "swift test", callID: "cmd_1"))
        let cmdFinished = CodexHarness.parseJSONLLine(
            Data(#"{"type":"item.completed","item":{"id":"cmd_1","type":"command_execution","command":"swift test","status":"completed","exit_code":0}}"#.utf8),
            finalText: &codexText
        )
        #expect(cmdFinished == .toolCallFinished(name: "swift test", callID: "cmd_1", isError: false))

        // 3. OhmCLIArgParser wires --permission full-access & --cwd and blocks full-access under --incognito.
        let fullCLI = try OhmCLIArgParser.parseExec(["--permission", "full-access", "--cwd", "/tmp/work", "Fix", "bug"])
        #expect(fullCLI.permissionMode == .fullAccess)
        #expect(fullCLI.workingDirectoryPath == "/tmp/work")

        let incognitoCLI = try OhmCLIArgParser.parseExec(["--incognito", "--permission", "full-access", "Secret"])
        #expect(incognitoCLI.isPrivate == true)
        #expect(incognitoCLI.permissionMode == .guardMode)
    }

    @Test("OhmContextLayer includes zero-confusion playbook and full-access workspace notice (never in Private Space)")
    func ohmContextLayerPlaybookAndWorkspaceNotice() async {
        let workspace = URL(fileURLWithPath: "/tmp/ohm-repo", isDirectory: true)
        let fullPrompt = await OhmContextLayer.buildSystemPrompt(
            prompt: "Run checks",
            isPrivateSpace: false,
            includeMCPToolGuidance: true,
            permissionMode: .fullAccess,
            workingDirectory: workspace
        )
        #expect(fullPrompt.contains("browser_webmcp_list"))
        #expect(fullPrompt.contains("browser_open(url, background: true)"))
        #expect(fullPrompt.contains("browser_batch"))
        #expect(fullPrompt.contains("browser_snapshot(interactiveOnly: false)"))
        #expect(fullPrompt.contains("memory_propose"))
        #expect(fullPrompt.contains("Workspace Access (Full Access)"))
        #expect(fullPrompt.contains("/tmp/ohm-repo"))

        let privatePrompt = await OhmContextLayer.buildSystemPrompt(
            prompt: "Run checks",
            isPrivateSpace: true,
            includeMCPToolGuidance: true,
            permissionMode: .fullAccess,
            workingDirectory: workspace
        )
        #expect(!privatePrompt.contains("Workspace Access"))
        #expect(!privatePrompt.contains("/tmp/ohm-repo"))
        #expect(privatePrompt.contains("Private Space is active"))
    }

    @Test("Stage Bench-Opt A: upload schema + JSON payload forwarding, handsFree ordinary submit vs irreversible gate, and ask isSubmitLike gate")
    func stageBenchOptAUploadAndTrustDialSubmitRules() async throws {
        // 1. Tool schemas expose upload, fileName, and mimeType in both browser_act and browser_batch.
        let actDef = try #require(AgentToolCatalog.allTools.first { $0.name == "browser_act" })
        let batchDef = try #require(AgentToolCatalog.allTools.first { $0.name == "browser_batch" })
        for def in [actDef, batchDef] {
            #expect(def.inputSchemaJSON.contains("\"upload\""))
            #expect(def.inputSchemaJSON.contains("\"fileName\""))
            #expect(def.inputSchemaJSON.contains("\"mimeType\""))
        }

        // 2. browser_act and browser_batch serialize upload arguments as JSON in `text`.
        let uploadBridge = MockBrowserBridge()
        let uploadDispatcher = AgentToolDispatcher(bridge: uploadBridge)

        let actUpload = await uploadDispatcher.dispatch(
            AgentToolCall(
                name: "browser_act",
                argumentsJSON: #"{"ref":"e1","action":"upload","fileName":"report.csv","text":"a,b\n1,2","mimeType":"text/csv","returnSnapshot":false}"#
            )
        )
        #expect(!actUpload.isError)

        let batchUpload = await uploadDispatcher.dispatch(
            AgentToolCall(
                name: "browser_batch",
                argumentsJSON: #"{"actions":[{"ref":"e2","action":"upload","text":"Hello"}]}"#
            )
        )
        #expect(!batchUpload.isError)

        let recorded = await uploadBridge.recordedActions
        #expect(recorded.count == 2)
        #expect(recorded[0].action == "upload")
        let firstPayload = try #require(try JSONSerialization.jsonObject(with: Data((recorded[0].text ?? "").utf8)) as? [String: String])
        #expect(firstPayload["fileName"] == "report.csv")
        #expect(firstPayload["content"] == "a,b\n1,2")
        #expect(firstPayload["mimeType"] == "text/csv")

        #expect(recorded[1].action == "upload")
        let secondPayload = try #require(try JSONSerialization.jsonObject(with: Data((recorded[1].text ?? "").utf8)) as? [String: String])
        #expect(secondPayload["fileName"] == "document.txt")
        #expect(secondPayload["content"] == "Hello")
        #expect(secondPayload["mimeType"] == "text/plain")

        // 3. .handsFree allows ordinary reversible form submits (including isSubmitLike refs),
        //    while STILL requiring explicit approval for checkout/payment/OAuth/delete-account.
        let baseBridge = MockBrowserBridge()
        let submitRef = PageRef(
            raw: "g1-f0-e2",
            generation: 1,
            frameID: 0,
            elementIndex: 2,
            role: "button",
            name: "Continue",
            tag: "button",
            rect: CGRect(x: 10, y: 50, width: 100, height: 32),
            fingerprint: "button|button|cont||1",
            origin: "https://shop.example.com",
            isSensitive: false,
            isEditable: false,
            isSubmitLike: true
        )
        let submitSnap = AgentSnapshotResult(
            tree: "[e2] button \"Continue\"",
            diff: "",
            generation: 1,
            url: "https://shop.example.com/form",
            title: "Form",
            refsCount: 1,
            refs: [submitRef]
        )
        let snapBridge = SnapshotOverrideBridge(base: baseBridge, customSnapshot: submitSnap)
        let submitDispatcher = AgentToolDispatcher(bridge: snapBridge)

        // Seed latestRefsByTabID with the isSubmitLike ref.
        let snapRes = await submitDispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{}"#))
        #expect(!snapRes.isError)

        // In .ask mode, clicking an isSubmitLike ref ("e2") requires approval even without "submit" in ref/action.
        let askBlocked = await submitDispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e2","action":"click","returnSnapshot":false}"#),
            context: AgentPolicyContext(trustDialMode: .ask, approvalHandler: nil)
        )
        #expect(askBlocked.isError)
        #expect(askBlocked.contentJSON.contains("approvalRequired"))

        // In .handsFree mode, ordinary reversible submits ("e2" isSubmitLike and "r_submit") succeed without prompting.
        let handsFreeSubmitLike = await submitDispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e2","action":"click","returnSnapshot":false}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
        )
        #expect(!handsFreeSubmitLike.isError)

        let handsFreeSubmitKeyword = await submitDispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r_submit","action":"submit","returnSnapshot":false}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
        )
        #expect(!handsFreeSubmitKeyword.isError)

        // In .handsFree mode, irreversible checkout/payment/OAuth/delete-account STILL requires approval.
        for irreversibleRef in ["r_checkout", "r_pay", "r_oauth", "r_delete_account"] {
            let blocked = await submitDispatcher.dispatch(
                AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"\#(irreversibleRef)","action":"click","returnSnapshot":false}"#),
                context: AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
            )
            #expect(blocked.isError)
            #expect(blocked.contentJSON.contains("approvalRequired"))
        }

        // Real snapshot refs are `eN`, so the irreversible gate reads the button's accessible name, not just the ref.
        let placeOrderRef = PageRef(
            raw: "g1-f0-e3", generation: 1, frameID: 0, elementIndex: 3, role: "button", name: "Place order",
            tag: "button", rect: CGRect(x: 10, y: 90, width: 100, height: 32), fingerprint: "button|button|place||3",
            origin: "https://shop.example.com", isSensitive: false, isEditable: false, isSubmitLike: true
        )
        let orderDispatcher = AgentToolDispatcher(bridge: SnapshotOverrideBridge(
            base: MockBrowserBridge(),
            customSnapshot: AgentSnapshotResult(tree: "[e3] button \"Place order\"", diff: "", generation: 1,
                                                url: "https://shop.example.com/cart", title: "Cart", refsCount: 1, refs: [placeOrderRef])
        ))
        _ = await orderDispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{}"#))
        let handsFreeOrder = await orderDispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e3","action":"click","returnSnapshot":false}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
        )
        #expect(handsFreeOrder.contentJSON.contains("approvalRequired"))
        let askedLevel = Mutex<ReversibilityLevel?>(nil)
        _ = await orderDispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e3","action":"click","returnSnapshot":false}"#),
            context: AgentPolicyContext(trustDialMode: .ask, approvalHandler: { req in askedLevel.withLock { $0 = req.reversibility }; return false })
        )
        #expect(askedLevel.withLock { $0 } == .irreversible, "Ask mode labels a Place order click irreversible")

        // 4. OhmContextLayer playbook includes Bench-Opt A rules.
        let guidancePrompt = await OhmContextLayer.buildSystemPrompt(
            prompt: "Upload document",
            isPrivateSpace: false,
            includeMCPToolGuidance: true
        )
        #expect(guidancePrompt.contains("NEVER invoke external browsers"))
        #expect(guidancePrompt.contains("Check the active tab URL"))
        #expect(guidancePrompt.contains("action: \"upload\""))
        #expect(guidancePrompt.contains("action: \"select\""))
    }
}


@Suite("CAPTCHA solver primitives")
struct CaptchaSolverTests {
    @Test("browser_click_point dispatches coordinate click and returns snapshot")
    func clickPointTool() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let result = await dispatcher.dispatch(AgentToolCall(
            name: "browser_click_point",
            argumentsJSON: #"{"x":22,"y":40,"settleMs":1}"#
        ))
        #expect(!result.isError)
        #expect(result.contentJSON.contains("\"ok\":true"))
        #expect(result.contentJSON.contains("\"action\":\"click\""))
        let clicks = await bridge.recordedPointClicks
        #expect(clicks.count == 1)
        #expect(clicks[0].x == 22)
        #expect(clicks[0].y == 40)
    }

    @Test("browser_drag_point interpolates slider drags")
    func dragPointTool() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let result = await dispatcher.dispatch(AgentToolCall(
            name: "browser_drag_point",
            argumentsJSON: #"{"fromX":150,"fromY":300,"toX":450,"toY":300,"steps":40,"settleMs":1}"#
        ))
        #expect(!result.isError)
        let drags = await bridge.recordedDrags
        #expect(drags.count == 1)
        #expect(drags[0].fromX == 150)
        #expect(drags[0].toX == 450)
        #expect(drags[0].steps == 40)
    }

    @Test("Coordinate tools require a driving session and honor the Look trust dial")
    func policyGates() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let lookResult = await dispatcher.dispatch(
            AgentToolCall(name: "browser_click_point", argumentsJSON: #"{\"x\":1,\"y\":1}"#),
            context: AgentPolicyContext(trustDialMode: .look)
        )
        #expect(lookResult.isError)

        let ocrResult = await dispatcher.dispatch(
            AgentToolCall(name: "browser_ocr", argumentsJSON: "{}"),
            context: AgentPolicyContext(trustDialMode: .look)
        )
        #expect(!ocrResult.isError)
    }

    @Test("captcha global computes left-center click point and reads OCR text")
    func captchaGlobal() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 8.0)

        let clickTree = try await repl.evaluate("""
            const r = await captcha.click(null, { x: 10, y: 20, width: 100, height: 40 });
            JSON.stringify(r)
            """)
        #expect(clickTree.valueJSON.contains(#"\"action\":\"click\""#))
        let clicks = await bridge.recordedPointClicks
        #expect(clicks.count == 1)
        // Left-center: x = 10 + min(100 * 0.12, 24) = 22, y = 20 + 40 / 2 = 40
        #expect(clicks[0].x == 22)
        #expect(clicks[0].y == 40)

        let dragOut = try await repl.evaluate("""
            const r = await captcha.drag(null, { x: 150, y: 300 }, { x: 450, y: 300 }, { steps: 30, settleMs: 1 });
            JSON.stringify(r)
            """)
        #expect(dragOut.valueJSON.contains(#"\"action\":\"drag\""#))
        let drags = await bridge.recordedDrags
        #expect(drags[0].steps == 30)

        let textOut = try await repl.evaluate("await captcha.readText(null, { x: 0, y: 0, width: 200, height: 60 })")
        #expect(textOut.valueJSON == "null")
    }

    @Test("TextRecognizer crop math maps CSS rects into unit and pixel space")
    func recognizerCropMath() {
        let crop = TextRecognizer.normalizedCrop(
            cssRect: CGRect(x: 100, y: 50, width: 200, height: 40),
            cssViewportSize: CGSize(width: 1000, height: 500)
        )
        #expect(crop != nil)
        #expect(crop!.origin.x == 0.1)
        #expect(crop!.origin.y == 0.1)
        #expect(crop!.width == 0.2)
        #expect(crop!.height == 0.08)

        let context = CGContext(
            data: nil,
            width: 2000,
            height: 1000,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let image = context.makeImage()!
        let pixel = TextRecognizer.pixelRect(for: crop!, image: image)
        #expect(pixel.origin.x == 200)
        #expect(pixel.origin.y == 820)
        #expect(pixel.width == 400)
        #expect(pixel.height == 80)

        #expect(TextRecognizer.normalizedCrop(
            cssRect: CGRect(x: 0, y: 0, width: 10, height: 10),
            cssViewportSize: .zero
        ) == nil)
    }
}


@Suite("Challenge handoff and structured pause")
struct ChallengeHandoffTests {
    @Test("browser_challenge reports no challenge for plain content")
    func noChallenge() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let result = await dispatcher.dispatch(AgentToolCall(name: "browser_challenge", argumentsJSON: "{}"))
        #expect(!result.isError)
        #expect(result.contentJSON == "{\"challenge\":null}")
    }

    @Test("browser_challenge names the vendor and carries the widget rect")
    func vendorDetected() async {
        let base = MockBrowserBridge()
        let snapshot = AgentSnapshotResult(
            tree: "- iframe \"#g-recaptcha-response\" [ref=e7]",
            diff: "",
            generation: 3,
            url: "https://shop.example.com/cart",
            title: "Acme Shop",
            refsCount: 1
        )
        let bridge = SnapshotOverrideBridge(base: base, customSnapshot: snapshot)
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let result = await dispatcher.dispatch(AgentToolCall(name: "browser_challenge", argumentsJSON: "{}"))
        #expect(!result.isError)
        #expect(result.contentJSON.contains("recaptcha"))
    }

    @Test("Human takeover returns a structured pause payload, not a bare string")
    func structuredPausePayload() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let tabID = try #require(await bridge.activeTabID())
        await dispatcher.setAttachedTabIDs([tabID])
        await dispatcher.startDriving(attachedTabs: 1)
        await dispatcher.humanTakeover()

        let paused = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r1","action":"click"}"#)
        )
        #expect(paused.isError)
        #expect(paused.contentJSON.contains("\"kind\":\"human_takeover\""))
        #expect(paused.contentJSON.contains("\"paused\":true"))
        #expect(paused.contentJSON.contains("\"resumeVia\":\"handBack\""))
        #expect(paused.contentJSON.contains("humanDriving"))
        #expect(paused.contentJSON.contains("shop.example.com"))

        await dispatcher.handBack(attachedTabs: 1)
        let resumed = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"r2","action":"click"}"#)
        )
        #expect(!resumed.isError)
    }

    @Test("captcha.detect returns the challenge descriptor through the REPL")
    func captchaDetectThroughRepl() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 6.0)
        let out = try await repl.evaluate("JSON.stringify(await captcha.detect(null))")
        #expect(out.valueJSON.contains("null"))
    }

    @Test("Fast-path harness flags, zero-turn prewarmActiveSnapshot, and Private Space isolation")
    func fastPathHarnessAndPrewarmSnapshot() async throws {
        // 1. Claude Guard mode passes --strict-mcp-config, --tools "", --disable-slash-commands, --no-session-persistence.
        let guardReq = HarnessRequest(
            prompt: "Fill form",
            permissionMode: .guardMode,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        let claudeGuardArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/usr/local/bin/claude",
            request: guardReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(claudeGuardArgs.contains("--strict-mcp-config"))
        #expect(claudeGuardArgs.contains("--tools"))
        #expect(claudeGuardArgs.contains("--disable-slash-commands"))
        #expect(claudeGuardArgs.contains("--no-session-persistence"))
        #expect(claudeGuardArgs.contains("--effort"))
        #expect(claudeGuardArgs.contains("low"))

        // Full Access keeps coding tools (no --tools "") while still using --strict-mcp-config.
        let fullReq = HarnessRequest(
            prompt: "Edit code",
            reasoningEffort: .high,
            workingDirectory: URL(fileURLWithPath: "/tmp/repo", isDirectory: true),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        let claudeFullArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/usr/local/bin/claude",
            request: fullReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(claudeFullArgs.contains("--strict-mcp-config"))
        #expect(!claudeFullArgs.contains("--tools"))
        #expect(claudeFullArgs.contains("high"))

        // 2. Codex Guard mode disables shell_tool, apps, browser_use, skill_search, competing MCPs, and sets --ephemeral + reasoning effort.
        let codexGuardArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: guardReq
        )
        #expect(codexGuardArgs.contains("--ephemeral"))
        #expect(codexGuardArgs.contains("--disable"))
        #expect(codexGuardArgs.contains("shell_tool"))
        #expect(codexGuardArgs.contains("apps"))
        #expect(codexGuardArgs.contains("browser_use"))
        #expect(codexGuardArgs.contains("skill_search"))
        #expect(codexGuardArgs.contains("project_doc_max_bytes=0"))
        #expect(codexGuardArgs.contains(#"model_reasoning_effort="low""#))
        #expect(!codexGuardArgs.contains("mcp_servers.xcodebuildmcp.enabled=false"))

        let codexFullArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: fullReq
        )
        #expect(!codexFullArgs.contains("shell_tool"))
        #expect(codexFullArgs.contains(#"model_reasoning_effort="high""#))

        // 3. prewarmActiveSnapshot registers live refs in normal Space and returns nil in Private Space.
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let tabID = try #require(await bridge.activeTabID())
        let privateSnap = await dispatcher.prewarmActiveSnapshot(
            tabID: tabID,
            bridge: bridge,
            context: AgentPolicyContext(isPrivateSpace: true)
        )
        #expect(privateSnap == nil)

        let liveSnap = try #require(await dispatcher.prewarmActiveSnapshot(
            tabID: tabID,
            bridge: bridge,
            context: AgentPolicyContext(isPrivateSpace: false)
        ))
        let promptWithSnap = await OhmContextLayer.buildSystemPrompt(
            prompt: "Click submit",
            isPrivateSpace: false,
            includeMCPToolGuidance: true,
            initialSnapshot: liveSnap
        )
        #expect(promptWithSnap.contains("Active Tab Live Snapshot"))
        #expect(promptWithSnap.contains("Act on them directly on Turn 1"))

        let privatePrompt = await OhmContextLayer.buildSystemPrompt(
            prompt: "Click submit",
            isPrivateSpace: true,
            includeMCPToolGuidance: true,
            initialSnapshot: liveSnap
        )
        #expect(!privatePrompt.contains("Active Tab Live Snapshot"))
    }

    @Test("Multi-turn warm session reuse across Claude Code, Codex, and persistent ACP subprocess with Private Space clamp")
    func multiTurnWarmSessionReuseAndPrivateClamp() async throws {
        // 1. Claude Code resume omits --no-session-persistence; Private Space strips resume/persist.
        let claudeResumeReq = HarnessRequest(
            prompt: "Follow up",
            policyContext: AgentPolicyContext(isPrivateSpace: false),
            permissionMode: .guardMode,
            mcpSocketPath: "/tmp/ohm-test.sock",
            resumeSessionID: "sess-123",
            persistSession: true
        )
        let claudeResumeArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/claude",
            request: claudeResumeReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(claudeResumeArgs.contains("--resume"))
        #expect(claudeResumeArgs.contains("sess-123"))
        #expect(!claudeResumeArgs.contains("--no-session-persistence"))

        let privateReq = HarnessRequest(
            prompt: "Secret",
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            permissionMode: .guardMode,
            mcpSocketPath: "/tmp/ohm-test.sock",
            resumeSessionID: "sess-123",
            persistSession: true
        )
        #expect(privateReq.resumeSessionID == nil)
        #expect(!privateReq.persistSession)

        // 2. Codex resume uses `codex exec resume ... <id> <prompt>` and omits --ephemeral.
        let codexResumeArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: claudeResumeReq
        )
        #expect(codexResumeArgs.prefix(3) == ["/opt/homebrew/bin/codex", "exec", "resume"])
        #expect(!codexResumeArgs.contains("--ephemeral"))
        #expect(codexResumeArgs.suffix(2) == ["sess-123", "Follow up"])

        // 3. ACPHarness keeps its live process warm across consecutive persistSession turns (0 re-spawn on turn 2!).
        let mockACP = try MockACPAgent()
        defer { mockACP.remove() }

        let harness = mockACP.makeHarness()
        var turn1 = ""
        for await event in await harness.start(request: HarnessRequest(prompt: "Turn one", persistSession: true)) {
            if case .completed(let finalText) = event { turn1 = finalText }
        }
        #expect(turn1.contains("Echo(3): Turn one"))
        #expect(await harness.warmSessionReuseCount == 0)

        var turn2 = ""
        for await event in await harness.start(request: HarnessRequest(prompt: "Turn two", persistSession: true)) {
            if case .completed(let finalText) = event { turn2 = finalText }
        }
        #expect(turn2.contains("Echo(4): Turn two"))
        #expect(await harness.warmSessionReuseCount == 1)

        await harness.stop()
    }
}

@Suite("Harness speed: lean Codex profile and early completion")
struct HarnessSpeedTests {
    private func makeTempDir() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/ohm-speed-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeExecutable(_ script: String, at url: URL) throws {
        try script.write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
    }

    @Test("Model catalog rewrite exposes MCP tools directly and drops code-mode/multi-agent surfaces")
    func leanModelCatalogRewrite() throws {
        let cache = #"{"fetched_at":"x","models":[{"slug":"gpt-a","tool_mode":"code_mode_only","supports_search_tool":true,"multi_agent_version":"v2","apply_patch_tool_type":"freeform","experimental_supported_tools":["clock"],"model_messages":{"instructions_template":"long"}}]}"#
        let data = try #require(CodexHarness.leanModelCatalog(fromCache: Data(cache.utf8)))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root.keys.sorted() == ["models"])
        let model = try #require((root["models"] as? [[String: Any]])?.first)
        #expect(model["slug"] as? String == "gpt-a")
        #expect(model["tool_mode"] as? String == "direct")
        #expect(model["supports_search_tool"] as? Bool == false)
        #expect((model["experimental_supported_tools"] as? [String])?.isEmpty == true)
        #expect(model["multi_agent_version"] == nil)
        #expect(model["apply_patch_tool_type"] == nil)
        #expect((model["model_messages"] as? [String: Any])?["instructions_template"] as? String == "long")

        #expect(CodexHarness.leanModelCatalog(fromCache: Data("not json".utf8)) == nil)
        #expect(CodexHarness.leanModelCatalog(fromCache: Data(#"{"models":[]}"#.utf8)) == nil)
    }

    @Test("Lean profile files are private, carry the Ohm prompt, and skip the catalog when Codex has no cache")
    func leanProfileFiles() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let blankReq = HarnessRequest(prompt: "x", systemPrompt: "  ", mcpSocketPath: "/tmp/ohm.sock")
        let (emptyDir, noCatalog) = try CodexHarness.writeLeanProfile(instructions: blankReq.leanBrowserInstructions, codexHome: home)
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        #expect(noCatalog.modelCatalogPath == nil)
        #expect(try String(contentsOfFile: noCatalog.instructionsPath, encoding: .utf8) == HarnessRequest(prompt: "x").leanBrowserInstructions)

        try Data(#"{"models":[{"slug":"gpt-a","tool_mode":"code_mode_only"}]}"#.utf8)
            .write(to: home.appendingPathComponent("models_cache.json"))
        let toolsReq = HarnessRequest(prompt: "x", systemPrompt: "## Ohm MCP Tools", mcpSocketPath: "/tmp/ohm.sock")
        let (dir, profile) = try CodexHarness.writeLeanProfile(instructions: toolsReq.leanBrowserInstructions, codexHome: home)
        defer { try? FileManager.default.removeItem(at: dir) }
        let instructions = try String(contentsOfFile: profile.instructionsPath, encoding: .utf8)
        #expect(instructions.hasPrefix("You are Ohm's browser agent."))
        #expect(instructions.hasSuffix("## Ohm MCP Tools"))
        let catalogPath = try #require(profile.modelCatalogPath)
        #expect(try String(contentsOfFile: catalogPath, encoding: .utf8).contains(#""tool_mode":"direct""#))

        var dirStat = stat()
        #expect(stat(dir.path, &dirStat) == 0 && (dirStat.st_mode & 0o777) == 0o700)
        for path in [profile.instructionsPath, catalogPath] {
            var fileStat = stat()
            #expect(stat(path, &fileStat) == 0 && (fileStat.st_mode & 0o777) == 0o600)
        }
    }

    @Test("Guard-mode browser turns pass the lean profile; full access and Private Space keep their rules")
    func leanArguments() {
        let profile = CodexLeanProfile(instructionsPath: "/tmp/p/instructions.md", modelCatalogPath: "/tmp/p/catalog.json")
        let guardReq = HarnessRequest(prompt: "Click Checkout", systemPrompt: "Ohm Context", mcpSocketPath: "/tmp/ohm.sock")
        #expect(guardReq.isGuardBrowserTurn)
        let args = CodexHarness.buildArguments(executablePath: "codex", request: guardReq, leanProfile: profile)
        #expect(args.contains(#"model_instructions_file="/tmp/p/instructions.md""#))
        #expect(args.contains(#"model_catalog_json="/tmp/p/catalog.json""#))
        #expect(args.contains(#"web_search="disabled""#))
        #expect(args.contains("skills.include_instructions=false"))
        for feature in ["multi_agent", "image_generation", "sleep_tool", "view_image", "shell_tool", "plugins"] {
            let index = args.firstIndex(of: feature)
            #expect(index.map { args[$0 - 1] } == "--disable")
        }
        #expect(args.last == "Click Checkout")
        #expect(CodexHarness.buildArguments(executablePath: "codex", request: guardReq).last == "Ohm Context\n\nClick Checkout")

        // Guard browser turns never run Codex inside the user's repo (persisted threads pay for git work there).
        let repo = URL(fileURLWithPath: "/tmp/some-repo", isDirectory: true)
        let repoGuardReq = HarnessRequest(prompt: "Go", workingDirectory: repo, mcpSocketPath: "/tmp/ohm.sock", persistSession: true)
        let neutral = FileManager.default.temporaryDirectory
        #expect(repoGuardReq.spawnDirectory == neutral)
        let repoGuardArgs = CodexHarness.buildArguments(executablePath: "codex", request: repoGuardReq, leanProfile: profile)
        #expect(repoGuardArgs.firstIndex(of: "-C").map { repoGuardArgs[$0 + 1] } == neutral.path)
        #expect(!repoGuardArgs.contains(repo.path))

        let noSocket = HarnessRequest(prompt: "Hi")
        #expect(!noSocket.isGuardBrowserTurn)

        let fullReq = HarnessRequest(prompt: "Fix tests", workingDirectory: repo, permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock")
        #expect(!fullReq.isGuardBrowserTurn)
        #expect(fullReq.spawnDirectory == repo)
        let fullArgs = CodexHarness.buildArguments(executablePath: "codex", request: fullReq, leanProfile: profile)
        #expect(!fullArgs.contains { $0.hasPrefix("model_instructions_file=") })
        #expect(!fullArgs.contains("multi_agent"))
        #expect(!fullArgs.contains("plugins"))

        let privateReq = HarnessRequest(
            prompt: "Secret",
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock",
            resumeSessionID: "sess-1",
            persistSession: true
        )
        #expect(privateReq.isGuardBrowserTurn)
        let privateArgs = CodexHarness.buildArguments(executablePath: "codex", request: privateReq, leanProfile: profile)
        #expect(privateArgs.contains("--ephemeral"))
        #expect(!privateArgs.contains("resume"))
        #expect(!privateArgs.contains("--dangerously-bypass-approvals-and-sandbox"))

        let resumeReq = HarnessRequest(prompt: "Next", systemPrompt: "Ohm Context", mcpSocketPath: "/tmp/ohm.sock", resumeSessionID: "sess-2", persistSession: true)
        let resumeArgs = CodexHarness.buildArguments(executablePath: "codex", request: resumeReq, leanProfile: profile)
        #expect(resumeArgs.contains(#"model_instructions_file="/tmp/p/instructions.md""#))
        #expect(resumeArgs.suffix(2) == ["sess-2", "Next"])
    }

    @Test("npm codex.js launcher resolves to the bundled native binary")
    func nativeCodexResolution() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        #if arch(arm64)
        let vendor = "node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin"
        #else
        let vendor = "node_modules/@openai/codex-darwin-x64/vendor/x86_64-apple-darwin/bin"
        #endif
        let package = root.appendingPathComponent("lib/node_modules/@openai/codex")
        try FileManager.default.createDirectory(at: package.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: package.appendingPathComponent(vendor), withIntermediateDirectories: true)
        try writeExecutable("#!/usr/bin/env node\n", at: package.appendingPathComponent("bin/codex.js"))
        let native = package.appendingPathComponent("\(vendor)/codex")
        try writeExecutable("#!/bin/sh\n", at: native)
        let shim = root.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: shim, withDestinationURL: package.appendingPathComponent("bin/codex.js"))

        let resolved = try #require(CodexHarness.resolveNativeExecutable(shim.path))
        #expect(URL(fileURLWithPath: resolved.binary).resolvingSymlinksInPath().path == native.resolvingSymlinksInPath().path)
        #expect(URL(fileURLWithPath: resolved.packageRoot).resolvingSymlinksInPath().path == package.resolvingSymlinksInPath().path)
        #expect(CodexHarness.resolveNativeExecutable(native.path) == nil)
        #expect(CodexHarness.resolveNativeExecutable("/nonexistent/codex") == nil)
    }

    @Test("Codex and Claude streams complete on their final event without waiting for process exit")
    func earlyCompletionOnFinalEvent() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fakeCodex = dir.appendingPathComponent("codex")
        try writeExecutable("""
        #!/bin/sh
        echo '{"type":"item.completed","item":{"id":"i0","type":"agent_message","text":"DONE"}}'
        echo '{"type":"turn.completed","usage":{"input_tokens":12,"output_tokens":3}}'
        sleep 5
        """, at: fakeCodex)
        let fakeClaude = dir.appendingPathComponent("claude")
        try writeExecutable("""
        #!/bin/sh
        echo '{"usage":{"input_tokens":7,"output_tokens":2},"total_cost_usd":0.001,"result":"DONE","type":"result"}'
        sleep 5
        """, at: fakeClaude)

        let transports: [any HarnessTransport] = [
            CodexHarness(executablePath: fakeCodex.path),
            ClaudeCodeHarness(executablePath: fakeClaude.path)
        ]
        for transport in transports {
            let started = Date()
            var events: [HarnessEvent] = []
            for await event in await transport.start(request: HarnessRequest(prompt: "Go", workingDirectory: dir)) {
                events.append(event)
            }
            #expect(Date().timeIntervalSince(started) < 3.0, "\(transport.kind) waited for process exit")
            #expect(events.last == .completed(finalText: "DONE"))
            #expect(events.contains { if case .usage = $0 { return true } else { return false } })
            await transport.stop()
        }
    }

    @Test("Claude resumed turns settle only their own cost, and tool results finish their tool calls")
    func claudeResumedTurnCostAndToolResults() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Session totals as `claude --resume` reports `total_cost_usd`: $0.04 → $0.0413 → $0.05, then a new session.
        let fakeClaude = dir.appendingPathComponent("claude")
        try writeExecutable("""
        #!/bin/sh
        n=$(cat '\(dir.path)/n' 2>/dev/null || echo 0); n=$((n+1)); echo $n > '\(dir.path)/n'
        case $n in 1) c=0.04;; 2) c=0.0413;; 3) c=0.05;; *) c=0.002;; esac
        echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"mcp__ohm__browser_read","input":{}}]}}'
        echo '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":[{"type":"text","text":"{}"}],"is_error":false}]}}'
        echo "{\\"type\\":\\"result\\",\\"result\\":\\"ok\\",\\"total_cost_usd\\":$c,\\"usage\\":{\\"input_tokens\\":10,\\"output_tokens\\":2}}"
        """, at: fakeClaude)

        let session = UUID()
        var costs: [Int64] = []
        var toolEvents: [HarnessEvent] = []
        for turn in 1...4 {
            // Mirrors MacBrowserBridge: a fresh harness per turn; turn 4 starts a new session.
            let harness = ClaudeCodeHarness(executablePath: fakeClaude.path)
            let request = turn == 4
                ? HarnessRequest(prompt: "New", persistSession: true)
                : HarnessRequest(sessionID: session, prompt: "Turn \(turn)", resumeSessionID: turn == 1 ? nil : session.uuidString, persistSession: true)
            for await event in await harness.start(request: request) {
                switch event {
                case .usage(_, _, let micros): costs.append(micros)
                case .toolCallStarted, .toolCallFinished: if turn == 1 { toolEvents.append(event) }
                default: break
                }
            }
        }
        #expect(costs == [40_000, 1_300, 8_700, 2_000])
        #expect(toolEvents == [
            .toolCallStarted(name: "mcp__ohm__browser_read", callID: "toolu_1"),
            .toolCallFinished(name: "mcp__ohm__browser_read", callID: "toolu_1", isError: false)
        ])
        // A resumed ID this process never saw passes its total through instead of guessing a baseline.
        let unseen = HarnessRequest(prompt: "x", resumeSessionID: UUID().uuidString, persistSession: true)
        #expect(ClaudeCodeHarness.turnCostMicros(sessionTotal: 7_000, request: unseen) == 7_000)
    }

    @Test("Claude Guard browser turns run outside the user's repo; Full Access keeps the workspace cwd")
    func claudeGuardTurnSpawnDirectory() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fakeClaude = dir.appendingPathComponent("claude")
        try writeExecutable("""
        #!/bin/sh
        echo "{\\"type\\":\\"result\\",\\"result\\":\\"$(pwd -P)\\"}"
        """, at: fakeClaude)
        func realPath(_ url: URL) -> String {
            guard let resolved = realpath(url.path, nil) else { return url.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        func cwd(_ request: HarnessRequest) async -> String? {
            let harness = ClaudeCodeHarness(executablePath: fakeClaude.path)
            var text: String?
            for await event in await harness.start(request: request) {
                if case .completed(let final) = event { text = final }
            }
            return text
        }
        let guardTurn = HarnessRequest(prompt: "Go", workingDirectory: dir, mcpSocketPath: "/tmp/ohm.sock")
        #expect(await cwd(guardTurn) == realPath(FileManager.default.temporaryDirectory))
        let fullAccess = HarnessRequest(prompt: "Go", workingDirectory: dir, permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock")
        #expect(await cwd(fullAccess) == realPath(dir))
    }

    @Test("browser_snapshot sends models the tree without the structured refs unless includeRefs asks for them")
    func snapshotOmitsStructuredRefs() async throws {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        func snapshot(_ args: String) async throws -> [String: Any] {
            let result = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: args))
            #expect(!result.isError)
            return try #require(try JSONSerialization.jsonObject(with: Data(result.contentJSON.utf8)) as? [String: Any])
        }
        let lean = try await snapshot("{}")
        #expect(lean["refs"] == nil)
        #expect((lean["tree"] as? String)?.contains(#"[e1] button "Add to bag""#) == true)
        #expect(lean["refsCount"] as? Int == 2)
        #expect(lean["truncated"] == nil)
        let full = try await snapshot(#"{"includeRefs":true}"#)
        #expect((full["refs"] as? [[String: Any]])?.first?["name"] as? String == "Add to bag")
    }
}

@Suite("Real-web agentic reliability")
struct RealWebReliabilityTests {
    @Test("browser_act waits for navigation settle only after click/press/submit")
    func actNavigationSettle() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        _ = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"))

        let click = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e1","action":"click"}"#)
        )
        #expect(!click.isError)
        #expect(await bridge.recordedSettleWaits == [1_500])

        let hover = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e1","action":"hover"}"#)
        )
        #expect(!hover.isError)
        #expect(await bridge.recordedSettleWaits == [1_500])

        let batch = await dispatcher.dispatch(
            AgentToolCall(name: "browser_batch", argumentsJSON: #"{"actions":[{"ref":"e1","action":"click"}]}"#)
        )
        #expect(!batch.isError)
        #expect(await bridge.recordedSettleWaits == [1_500, 1_500])
    }

    @Test("browser_snapshot caps tree at 16k by default, honors clamped maxChars, and flags truncation")
    func snapshotTreeCap() async throws {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let footer = "... [truncated; narrow with rootRef or use browser_read]"

        func tree(_ argsJSON: String) async throws -> (tree: String, truncated: Bool?) {
            let result = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: argsJSON))
            #expect(!result.isError)
            let obj = try #require(try JSONSerialization.jsonObject(with: Data(result.contentJSON.utf8)) as? [String: Any])
            return (try #require(obj["tree"] as? String), obj["truncated"] as? Bool)
        }

        let small = try await tree("{}")
        #expect(small.truncated == nil)
        #expect(!small.tree.contains(footer))

        await bridge.setSnapshotTree(Array(repeating: String(repeating: "x", count: 99), count: 400).joined(separator: "\n"))
        let capped = try await tree(#"{"interactiveOnly":false}"#)
        #expect(capped.truncated == true)
        #expect(capped.tree.count <= 16_000)
        #expect(capped.tree.count > 15_000)
        #expect(capped.tree.hasSuffix("\n" + footer))

        let tiny = try await tree(#"{"maxChars":10}"#)
        #expect(tiny.tree.count <= 2_000)
        #expect(tiny.tree.count > 1_800)

        let huge = try await tree(#"{"maxChars":100000}"#)
        #expect(huge.truncated == true)
        #expect(huge.tree.count <= 24_000)
        #expect(huge.tree.count > 23_000)

        let decoded = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"))
        let snap = try JSONDecoder().decode(AgentSnapshotResult.self, from: Data(decoded.contentJSON.utf8))
        #expect(snap.refsCount == 2)
    }

    @Test("docs.google.com/spreadsheets selects google-sheets; /document keeps google-docs")
    func pathAwareSkillMatching() async {
        #expect(OhmContextLayer.matchingSkill(for: URL(string: "https://docs.google.com/spreadsheets/d/abc/edit"))?.name == "google-sheets")
        #expect(OhmContextLayer.matchingSkill(for: URL(string: "https://docs.google.com/document/d/abc/edit"))?.name == "google-docs")
        #expect(OhmContextLayer.matchingSkill(for: URL(string: "https://docs.google.com/spreadsheetsfoo"))?.name == "google-docs")
        #expect(OhmContextLayer.matchingSkill(for: URL(string: "https://github.com/WebKit/WebKit"))?.name == "github")

        let sheetTab = AgentTabSummary(id: UUID(), title: "Budget", urlString: "https://docs.google.com/spreadsheets/d/abc/edit", isActive: true)
        let built = await OhmContextLayer.build(prompt: "Sum column B", activeTab: sheetTab)
        #expect(built.matchedSkillName == "google-sheets")
        let docTab = AgentTabSummary(id: UUID(), title: "Notes", urlString: "https://docs.google.com/document/d/abc/edit", isActive: true)
        #expect(await OhmContextLayer.build(prompt: "Summarize", activeTab: docTab).matchedSkillName == "google-docs")
    }

    @Test("Codex thread.started id is captured as lastThreadID and resumed with a resume-safe sandbox flag")
    func codexThreadCaptureAndResume() async throws {
        #expect(CodexHarness.threadID(from: ["type": "thread.started", "thread_id": "0199-abc"]) == "0199-abc")
        #expect(CodexHarness.threadID(from: ["type": "turn.started"]) == nil)
        #expect(CodexHarness.threadID(from: ["type": "thread.started", "thread_id": ""]) == nil)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-codex-thread-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = root.appendingPathComponent("codex")
        try """
        #!/bin/sh
        echo '{"type":"thread.started","thread_id":"thread-42"}'
        echo '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}'
        echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'
        """.write(to: mock, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mock.path)

        let harness = CodexHarness(executablePath: mock.path)
        #expect(await harness.lastThreadID == nil)
        var finalText = ""
        for await event in await harness.start(request: HarnessRequest(prompt: "Hi", persistSession: true)) {
            if case .completed(let text) = event { finalText = text }
        }
        #expect(finalText == "done")
        #expect(await harness.lastThreadID == "thread-42")

        let resumeReq = HarnessRequest(
            prompt: "Turn 2",
            mcpSocketPath: "/tmp/ohm.sock",
            resumeSessionID: "thread-42",
            persistSession: true
        )
        let args = CodexHarness.buildArguments(executablePath: "codex", request: resumeReq)
        #expect(Array(args.prefix(3)) == ["codex", "exec", "resume"])
        #expect(!args.contains("--sandbox"))
        #expect(args.contains(#"sandbox_mode="read-only""#))
        #expect(!args.contains("--ephemeral"))
        #expect(Array(args.suffix(2)) == ["thread-42", "Turn 2"])

        let privateReq = HarnessRequest(
            prompt: "Secret",
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            mcpSocketPath: "/tmp/ohm.sock",
            resumeSessionID: "thread-42",
            persistSession: true
        )
        let privateArgs = CodexHarness.buildArguments(executablePath: "codex", request: privateReq)
        #expect(!privateArgs.contains("resume"))
        #expect(!privateArgs.contains("thread-42"))
        #expect(privateArgs.contains("--ephemeral"))
    }

    @Test("CodexHarness reports per-turn usage for resumed threads whose turn.completed usage is cumulative")
    func codexResumedTurnUsageDelta() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-codex-usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Thread totals as `codex exec resume` reports them: 17,165 → 43,753 → 61,000 input tokens.
        let mock = root.appendingPathComponent("codex")
        try """
        #!/bin/sh
        n=$(cat '\(root.path)/n' 2>/dev/null || echo 0); n=$((n+1)); echo $n > '\(root.path)/n'
        case $n in 1) i=17165; o=400;; 2) i=43753; o=900;; 3) i=61000; o=1000;; *) i=50; o=5;; esac
        echo '{"type":"thread.started","thread_id":"thread-7"}'
        echo "{\\"type\\":\\"turn.completed\\",\\"usage\\":{\\"input_tokens\\":$i,\\"output_tokens\\":$o}}"
        """.write(to: mock, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mock.path)

        // Mirrors MacBrowserBridge: each turn gets a fresh harness seeded with the previous thread total.
        var threadID: String?
        var prior: CodexThreadUsage?
        var turnUsage: [CodexThreadUsage] = []
        for turn in 1...4 {
            let harness = CodexHarness(executablePath: mock.path, priorThreadUsage: prior)
            // Turn 4 starts a new thread with a stale baseline; it must not be subtracted.
            let resume = turn == 4 ? nil : threadID
            for await event in await harness.start(request: HarnessRequest(prompt: "Turn \(turn)", resumeSessionID: resume, persistSession: true)) {
                if case .usage(let input, let output, _) = event {
                    turnUsage.append(CodexThreadUsage(inputTokens: input, outputTokens: output))
                }
            }
            threadID = await harness.lastThreadID
            prior = await harness.lastThreadUsage
        }
        #expect(turnUsage == [
            CodexThreadUsage(inputTokens: 17165, outputTokens: 400),
            CodexThreadUsage(inputTokens: 26588, outputTokens: 500),
            CodexThreadUsage(inputTokens: 17247, outputTokens: 100),
            CodexThreadUsage(inputTokens: 50, outputTokens: 5)
        ])
        #expect(prior == CodexThreadUsage(inputTokens: 50, outputTokens: 5))

        // A total below the baseline (thread reset or delta reporting) passes through instead of going negative.
        let base = CodexThreadUsage(inputTokens: 43753, outputTokens: 900)
        #expect(CodexThreadUsage.turnDelta(reported: CodexThreadUsage(inputTokens: 26588, outputTokens: 500), baseline: base)
            == CodexThreadUsage(inputTokens: 26588, outputTokens: 500))
        #expect(CodexThreadUsage.turnDelta(reported: base, baseline: base) == CodexThreadUsage(inputTokens: 0, outputTokens: 0))
    }
}


/// Real-CLI latency/token bench: `OHM_LIVE_BENCH=1 swift test --filter LiveHarnessBench` (needs `swift build`
/// for `.build/debug/ohm`, signed-in `codex`/`claude`, and network). Skipped in normal runs. Codex reports
/// cumulative thread usage on resumed turns; Claude reports per-turn usage including cached input.
@Suite("LiveHarnessBench")
struct LiveHarnessBench {
    private static let tasks: [(name: String, turns: [String])] = [
        ("1-tool", ["What is the title of the active tab? Answer with just the title."]),
        ("3-tool", ["Take an interactive snapshot of the active tab, click the 'Add to bag' button, then press Enter on it. Reply 'done' when finished."]),
        ("3-turn", [
            "What is the title of the active tab? Answer with just the title.",
            "Click the 'Add to bag' button on that tab. Reply 'done'.",
            "Now click 'Checkout'. Reply 'done'."
        ])
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OHM_LIVE_BENCH"] != nil))
    func realCLIsAgainstMockBridge() async throws {
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let ohm = packageRoot.appendingPathComponent(".build/debug/ohm").path
        let dir = URL(fileURLWithPath: "/tmp/ohm-live-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = OhmUnixMCPServer(socketURL: dir.appendingPathComponent("mcp.sock"), dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()))
        try await server.start()
        let nonce = await server.sessionNonce
        let systemPrompt = await OhmContextLayer.buildSystemPrompt(prompt: "", includeMCPToolGuidance: true, permissionMode: .guardMode)
        let report = DevSetupScanner.scan(checkAuth: false)
        let runs = Int(ProcessInfo.processInfo.environment["OHM_LIVE_BENCH_RUNS"] ?? "") ?? 3

        let only = ProcessInfo.processInfo.environment["OHM_LIVE_BENCH_HARNESS"]
        for harness in ["codex", "claude"] where only == nil || only == harness {
            let executable = try #require(report.executablePath(for: harness))
            for task in Self.tasks {
                var walls: [Double] = []
                for _ in 0..<runs {
                    let claudeSession = UUID()
                    var codexThread: String?
                    var codexUsage: CodexThreadUsage?
                    var turnWalls: [String] = []
                    var turnTokens: [Int] = []
                    var tools = 0
                    for (turn, prompt) in task.turns.enumerated() {
                        let multiTurn = task.turns.count > 1
                        let request = HarnessRequest(
                            sessionID: claudeSession,
                            prompt: prompt,
                            systemPrompt: systemPrompt,
                            workingDirectory: ProcessInfo.processInfo.environment["OHM_LIVE_BENCH_CWD"].map { URL(fileURLWithPath: $0, isDirectory: true) },
                            mcpSocketPath: dir.appendingPathComponent("mcp.sock").path,
                            mcpNonce: nonce,
                            resumeSessionID: turn == 0 ? nil : (harness == "codex" ? codexThread : claudeSession.uuidString),
                            persistSession: multiTurn
                        )
                        let codex = CodexHarness(executablePath: executable, ohmBinaryPath: ohm, priorThreadUsage: codexUsage)
                        let transport: any HarnessTransport = harness == "codex"
                            ? codex
                            : ClaudeCodeHarness(executablePath: executable, ohmBinaryPath: ohm)
                        let start = Date()
                        for await event in await transport.start(request: request) {
                            if case .usage(let input, _, _) = event { turnTokens.append(input) }
                            if case .toolCallStarted = event { tools += 1 }
                        }
                        turnWalls.append(String(format: "%.2f", Date().timeIntervalSince(start)))
                        codexThread = await codex.lastThreadID
                        codexUsage = await codex.lastThreadUsage
                    }
                    let wall = turnWalls.compactMap(Double.init).reduce(0, +)
                    walls.append(wall)
                    print("LIVE \(harness) \(task.name) wall=\(String(format: "%.2f", wall))s turns=\(turnWalls) usageInput=\(turnTokens) tools=\(tools)")
                }
                print("LIVE-AVG \(harness) \(task.name) \(String(format: "%.2f", walls.reduce(0, +) / Double(walls.count)))s")
            }
        }
        await server.stop()
    }
}

@Suite("Kill switch, read-only consent and CLI self-path regressions")
struct RuntimeRaceAndConsentRegressionTests {
    @Test("A stop that lands after the kill switch never downgrades .killed")
    func stopAfterHardwareKillStaysKilled() async {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        await dispatcher.startDriving(attachedTabs: 1)
        await dispatcher.hardwareKill()
        await dispatcher.stopDrivingUnlessKilled()
        #expect(await dispatcher.drivingSessionState == .killed)

        // Without a kill it still ends the session.
        await dispatcher.startDriving(attachedTabs: 1)
        await dispatcher.stopDrivingUnlessKilled()
        #expect(await dispatcher.drivingSessionState == .idle)

        // Racing the kill switch against a Stop in either order always ends `.killed`.
        for _ in 0..<200 {
            await dispatcher.startDriving(attachedTabs: 1)
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await dispatcher.stopDrivingUnlessKilled() }
                group.addTask { await dispatcher.hardwareKill() }
                group.addTask { await dispatcher.stopDrivingUnlessKilled() }
            }
            #expect(await dispatcher.drivingSessionState == .killed)
        }
    }

    @Test("hover, focus and scroll on a submit-like button never ask for consent; click still does")
    func readOnlyActionsOnSubmitLikeButtonSkipConsent() async throws {
        let base = MockBrowserBridge()
        let submitRef = PageRef(
            raw: "g1-f0-e2",
            generation: 1,
            frameID: 0,
            elementIndex: 2,
            role: "button",
            name: "Send",
            tag: "button",
            rect: CGRect(x: 10, y: 50, width: 100, height: 32),
            fingerprint: "button|button|send||1",
            origin: "https://shop.example.com",
            isSensitive: false,
            isEditable: false,
            isSubmitLike: true
        )
        let snapshot = AgentSnapshotResult(
            tree: "[e2] button \"Send\"",
            diff: "",
            generation: 1,
            url: "https://shop.example.com/form",
            title: "Form",
            refsCount: 1,
            refs: [submitRef]
        )
        let dispatcher = AgentToolDispatcher(bridge: SnapshotOverrideBridge(base: base, customSnapshot: snapshot))
        #expect(!(await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"))).isError)

        let prompts = Mutex<[String]>([])
        let guardMode = AgentPolicyContext(trustDialMode: .ask, approvalHandler: { request in
            prompts.withLock { $0.append(request.actionSummary) }
            return false
        })
        // "r_checkout" also matches the irreversible keyword list, so it covers both consent triggers.
        for ref in ["e2", "r_checkout"] {
            for action in ["hover", "focus", "scroll"] {
                let result = await dispatcher.dispatch(
                    AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"\#(ref)","action":"\#(action)","returnSnapshot":false}"#),
                    context: guardMode
                )
                #expect(!result.isError, "\(action) on \(ref): \(result.contentJSON)")
            }
        }
        #expect(prompts.withLock { $0 }.isEmpty)
        #expect(await base.recordedActions.map(\.action) == ["hover", "focus", "scroll", "hover", "focus", "scroll"])

        let click = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e2","action":"click","returnSnapshot":false}"#),
            context: guardMode
        )
        #expect(click.isError)
        #expect(prompts.withLock { $0 }.count == 1)
        #expect(await base.recordedActions.count == 6)
    }

    @Test("The CLI hands harnesses an absolute, existing path to its own executable")
    func currentExecutablePathIsAbsoluteExecutable() {
        let path = OhmCLIArgParser.currentExecutablePath()
        #expect(path.hasPrefix("/"))
        #expect(FileManager.default.isExecutableFile(atPath: path))
        #expect(URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path)
    }

    @Test("isSensitiveURL matches exact sensitive path segments and exempts public documentation hosts")
    func sensitiveURLPathSegmentsAndDocsExemption() {
        // Real checkout/payment/OAuth/billing paths remain gated.
        #expect(AgentToolDispatcher.isSensitiveURL(URL(string: "https://shop.example.com/checkout")!))
        #expect(AgentToolDispatcher.isSensitiveURL(URL(string: "https://shop.example.com/pay/confirm")!))
        #expect(AgentToolDispatcher.isSensitiveURL(URL(string: "https://shop.example.com/payments/123")!))
        #expect(AgentToolDispatcher.isSensitiveURL(URL(string: "https://auth.example.com/oauth/authorize")!))
        #expect(AgentToolDispatcher.isSensitiveURL(URL(string: "https://app.example.com/billing")!))

        // Prefix collisions and public API documentation hosts must not stall on Touch ID.
        #expect(!AgentToolDispatcher.isSensitiveURL(URL(string: "https://example.com/payload/inspect")!))
        #expect(!AgentToolDispatcher.isSensitiveURL(URL(string: "https://example.com/payment_intents/overview")!))
        #expect(!AgentToolDispatcher.isSensitiveURL(URL(string: "https://docs.stripe.com/api/payment_intents/object")!))
        #expect(!AgentToolDispatcher.isSensitiveURL(URL(string: "https://docs.github.com/en/billing")!))
        #expect(!AgentToolDispatcher.isSensitiveURL(URL(string: "https://developer.mozilla.org/en-US/docs/Web/API/PaymentRequest")!))
    }
}

@Suite("Aside Model & Effort Routing")
struct AsideModelAndEffortRoutingTests {
    @Test("HarnessReasoningEffort.clamped(to:) maps all 7 levels and preserves exact Claude/Codex wire values")
    func reasoningEffortClampingAndWireMapping() {
        let claudeAllowed: [HarnessReasoningEffort] = [.low, .medium, .high, .max]
        let standardScale: [HarnessReasoningEffort] = [.off, .low, .medium, .high, .max]

        for level in HarnessReasoningEffort.allCases {
            #expect(claudeAllowed.contains(level.clamped(to: claudeAllowed)))
            #expect(standardScale.contains(level.clamped(to: standardScale)))
        }

        // Specific boundary checks
        #expect(HarnessReasoningEffort.off.clamped(to: claudeAllowed) == .low)
        #expect(HarnessReasoningEffort.minimal.clamped(to: claudeAllowed) == .low)
        #expect(HarnessReasoningEffort.minimal.clamped(to: standardScale) == .off)
        #expect(HarnessReasoningEffort.xhigh.clamped(to: claudeAllowed) == .high)
        #expect(HarnessReasoningEffort.max.clamped(to: [.low, .medium, .high]) == .high)

        // Exact wire values
        #expect(HarnessReasoningEffort.off.codexValue == "none")
        #expect(HarnessReasoningEffort.minimal.codexValue == "minimal")
        #expect(HarnessReasoningEffort.low.codexValue == "low")
        #expect(HarnessReasoningEffort.medium.codexValue == "medium")
        #expect(HarnessReasoningEffort.high.codexValue == "high")
        #expect(HarnessReasoningEffort.xhigh.codexValue == "xhigh")
        #expect(HarnessReasoningEffort.max.codexValue == "max")

        #expect(HarnessReasoningEffort.off.claudeFlag == "low")
        #expect(HarnessReasoningEffort.minimal.claudeFlag == "low")
        #expect(HarnessReasoningEffort.low.claudeFlag == "low")
        #expect(HarnessReasoningEffort.medium.claudeFlag == "medium")
        #expect(HarnessReasoningEffort.high.claudeFlag == "high")
        #expect(HarnessReasoningEffort.xhigh.claudeFlag == "xhigh")
        #expect(HarnessReasoningEffort.max.claudeFlag == "max")
    }

    @Test("AskRouteDisplay enforces local/private invariants and surfaces honest signed-out and unavailable states")
    func askRouteDisplayResolutionTable() {
        let catalog = HarnessModelCatalog()
        let readyClaude = DiscoveredHarness(
            name: "claude",
            executablePath: "/usr/local/bin/claude",
            authStatus: .authenticated
        )
        let signedOutCodex = DiscoveredHarness(
            name: "codex",
            executablePath: "/usr/local/bin/codex",
            authStatus: .unauthenticated
        )
        let readyOnDevice = OnDeviceModelStatus.ready
        let unavailableOnDevice = OnDeviceModelStatus.unavailable(reason: "system settings")

        // 1. Private Space blocks all routing regardless of keepLocal or explicit model.
        let privateRoute = AskRouteDisplay.resolve(
            selection: AskModelSelection(engine: .claudeCode, modelID: "opus"),
            keepLocal: false,
            isPrivateSpace: true,
            onDevice: readyOnDevice,
            agents: [readyClaude],
            catalog: catalog,
            routed: .success(.claudeCode)
        )
        if case .unavailable(let label, _) = privateRoute {
            #expect(label == "Private")
        } else {
            Issue.record("Expected .unavailable in Private Space, got \(privateRoute)")
        }
        #expect(!privateRoute.isSendEnabled)

        // 2. keepLocal = true never returns cloud .model even with an explicit cloud selection.
        let localOverride = AskRouteDisplay.resolve(
            selection: AskModelSelection(engine: .claudeCode, modelID: "opus"),
            keepLocal: true,
            isPrivateSpace: false,
            onDevice: readyOnDevice,
            agents: [readyClaude],
            catalog: catalog,
            routed: .success(.claudeCode)
        )
        #expect(localOverride == .onThisDevice)

        // 3. keepLocal = true falls back to .pageExcerpts when on-device model is unavailable.
        let excerpts = AskRouteDisplay.resolve(
            selection: .auto,
            keepLocal: true,
            isPrivateSpace: false,
            onDevice: unavailableOnDevice,
            agents: [readyClaude],
            catalog: catalog,
            routed: .success(.claudeCode)
        )
        if case .pageExcerpts = excerpts {
            #expect(excerpts.isSendEnabled)
        } else {
            Issue.record("Expected .pageExcerpts when onDevice is unavailable and keepLocal=true")
        }

        // 4. Explicit signed-out Codex never falls back silently; reports .signInNeeded with send disabled.
        let codexSignIn = AskRouteDisplay.resolve(
            selection: AskModelSelection(engine: .codex, modelID: "gpt-5.4"),
            keepLocal: false,
            isPrivateSpace: false,
            onDevice: readyOnDevice,
            agents: [readyClaude, signedOutCodex],
            catalog: catalog,
            routed: .success(.claudeCode)
        )
        if case .signInNeeded(let stamp) = codexSignIn {
            #expect(stamp.engine == .codex)
            #expect(!codexSignIn.isSendEnabled)
        } else {
            Issue.record("Expected .signInNeeded for signed-out Codex, got \(codexSignIn)")
        }

        // 5. Auto with routed Claude resolves to .model pickedByAuto = true.
        let autoClaude = AskRouteDisplay.resolve(
            selection: .auto,
            keepLocal: false,
            isPrivateSpace: false,
            onDevice: unavailableOnDevice,
            agents: [readyClaude],
            catalog: catalog,
            routed: .success(.claudeCode)
        )
        if case .model(let stamp, let isFallback) = autoClaude {
            #expect(stamp.engine == .claudeCode)
            #expect(stamp.pickedByAuto)
            #expect(!isFallback)
        } else {
            Issue.record("Expected .model for Auto + Claude, got \(autoClaude)")
        }
    }

    @Test("Claude system/init emits .modelResolved, catalog humanizes Claude IDs, and CLI/Codex/Claude flags preserve model, effort, and fastMode")
    func runtimeModelFlagsAndAttributionParsing() throws {
        // 1. Claude system/init and assistant model attribution
        let initObj: [String: Any] = [
            "type": "system",
            "subtype": "init",
            "session_id": "s1",
            "model": "claude-opus-4-6-20260401"
        ]
        var finalText = ""
        var toolNames: [String: String] = [:]
        let initEvents = ClaudeCodeHarness.events(from: initObj, finalText: &finalText, toolNames: &toolNames)
        #expect(initEvents.contains(.modelResolved("claude-opus-4-6-20260401")))

        let assistantObj: [String: Any] = [
            "type": "assistant",
            "message": [
                "model": "claude-sonnet-4-6",
                "content": [["type": "text", "text": "Hello"]]
            ]
        ]
        let assistantEvents = ClaudeCodeHarness.events(from: assistantObj, finalText: &finalText, toolNames: &toolNames)
        #expect(assistantEvents.contains(.textDelta("Hello")))
        #expect(assistantEvents.contains(.modelResolved("claude-sonnet-4-6")))

        // 2. Catalog humanization
        #expect(HarnessModelCatalog.claudeDisplayName(for: "claude-opus-4-6-20260401") == "Opus 4.6")
        #expect(HarnessModelCatalog.claudeDisplayName(for: "claude-sonnet-4-6") == "Sonnet 4.6")
        #expect(HarnessModelCatalog.claudeDisplayName(for: "claude-haiku-4-5-20251001") == "Haiku 4.5")

        // 3. ClaudeCodeHarness passes --model, --effort, and --settings {"fastMode":true}
        let claudeReq = HarnessRequest(
            prompt: "Inspect pricing",
            model: "claude-opus-4-6",
            reasoningEffort: .max,
            fastMode: true
        )
        let claudeArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/claude",
            request: claudeReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(claudeArgs.contains("--model"))
        #expect(claudeArgs.contains("claude-opus-4-6"))
        #expect(claudeArgs.contains("--effort"))
        #expect(claudeArgs.contains("max"))
        #expect(claudeArgs.contains("--settings"))
        #expect(claudeArgs.contains(#"{"fastMode":true}"#))

        // 3b. ClaudeCodeHarness passes --settings {"fastMode":false} when fastMode is disabled
        let claudeSlowArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/claude",
            request: HarnessRequest(
                prompt: "Inspect pricing",
                model: "claude-opus-4-6",
                reasoningEffort: .high,
                fastMode: false
            ),
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(claudeSlowArgs.contains("--settings"))
        #expect(claudeSlowArgs.contains(#"{"fastMode":false}"#))

        // 4. CodexHarness passes --model, max effort, and service_tier="priority"
        let codexReq = HarnessRequest(
            prompt: "Summarize diff",
            model: "gpt-5.4",
            reasoningEffort: .max,
            fastMode: true
        )
        let codexArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: codexReq
        )
        #expect(codexArgs.contains("--model"))
        #expect(codexArgs.contains("gpt-5.4"))
        #expect(codexArgs.contains(#"model_reasoning_effort="max""#))
        #expect(codexArgs.contains(#"service_tier="priority""#))

        // 5. CLI arg parser handles --effort off..max and --speed fast
        let cliOpts = try OhmCLIArgParser.parseExec(["--effort", "off", "--speed", "fast", "hi"])
        #expect(cliOpts.effort == .off)
        #expect(cliOpts.fastMode == true)

        // 6. Legacy AskMessage & BrowserStore JSON without askModel/route decodes cleanly
        let legacyMsgJSON = #"{"id":"00000000-0000-0000-0000-000000000001","role":"assistant","text":"Done","createdAt":0}"#
        let decodedMsg = try JSONDecoder().decode(AskMessage.self, from: Data(legacyMsgJSON.utf8))
        #expect(decodedMsg.route == nil)

        let sel = AskModelSelection(engine: .codex, modelID: "gpt-5.4", effort: .xhigh, fastMode: true)
        let selData = try JSONEncoder().encode(sel)
        let decodedSel = try JSONDecoder().decode(AskModelSelection.self, from: selData)
        #expect(decodedSel == sel)

        // 7. H1: Auto & agent-default pass modelID == nil so harness uses CLI default
        let catalog = HarnessModelCatalog()
        let autoParams = AskRouteDisplay.resolvedRequestParameters(
            selection: .auto,
            harnessKind: .claudeCode,
            catalog: catalog
        )
        #expect(autoParams.modelID == nil)

        let codexDefaultParams = AskRouteDisplay.resolvedRequestParameters(
            selection: AskModelSelection(engine: .codex, modelID: nil, effort: nil, fastMode: false),
            harnessKind: .codex,
            catalog: catalog
        )
        #expect(codexDefaultParams.modelID == nil)

        // 8. M4: Explicit missing model returns nil from catalog (no silent substring remap)
        #expect(catalog.model(id: "gpt-5.4-mini", engine: .codex) == nil)
        let missingResolve = AskRouteDisplay.resolve(
            selection: AskModelSelection(engine: .codex, modelID: "gpt-5.4-mini"),
            keepLocal: false,
            isPrivateSpace: false,
            onDevice: .ready,
            agents: [DiscoveredHarness(name: "codex", executablePath: "/usr/local/bin/codex", authStatus: .authenticated)],
            catalog: catalog,
            routed: .success(.codex)
        )
        if case .unavailable = missingResolve {
            // Expected unavailable instead of silently swapping to gpt-5.4.
        } else {
            Issue.record("Expected .unavailable when explicit model is missing from catalog, got \(missingResolve)")
        }

        // 9. M1: Codex parseCodexModelList parses serviceTiers into fastTierID
        let parsedCodex = HarnessModelCatalog.parseCodexModelList([[
            "id": "gpt-5.4",
            "displayName": "gpt-5.4",
            "serviceTiers": [["id": "priority", "name": "Fast"]],
            "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]]
        ]])
        #expect(parsedCodex.first?.supportsFast == true)
        #expect(parsedCodex.first?.fastTierID == "priority")

        // 10. Shred #15: Approval summaries stay plain English without MCP/WebMCP jargon
        let siteSummary = AgentToolDispatcher.humanSiteFeatureApprovalTitle(toolName: "submit_order", domain: "shop.example.com", isCheckoutOrPay: true)
        #expect(!siteSummary.localizedCaseInsensitiveContains("mcp"))
        #expect(siteSummary == "Place order on shop.example.com")
        let irreversibleActionSummary = AgentToolDispatcher.humanActionApprovalTitle(action: "click", targetName: "Pay now", domain: "shop.example.com", isIrreversible: true)
        #expect(!irreversibleActionSummary.localizedCaseInsensitiveContains("mcp"))
        #expect(irreversibleActionSummary == "Place order on shop.example.com")
        let clickSummary = AgentToolDispatcher.humanActionApprovalTitle(action: "click", targetName: "Continue", domain: "shop.example.com", isIrreversible: false)
        #expect(clickSummary == "Click \u{201C}Continue\u{201D} on shop.example.com")
    }
}
