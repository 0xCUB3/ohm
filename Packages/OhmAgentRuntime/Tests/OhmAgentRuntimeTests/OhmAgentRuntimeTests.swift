import Darwin
import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization
import Testing

@testable import OhmAgentRuntime

// MARK: - Shared Test Bridge

actor MockBrowserBridge: OhmBrowserBridge {
    private var tabs: [AgentTabSummary]
    private var activeID: UUID?
    private var generation = 0
    var recordedActions: [(tabID: UUID, ref: String, action: String, text: String?)] = []
    var recordedClearFirst: [Bool] = []
    var snapshotCallCount = 0
    var recordedNavigations: [(tabID: UUID, action: String, url: URL?)] = []
    var lastSnapshotRootRef: String?
    var snapshotTreeOverride: String?
    var recordedSettleWaits: [Int] = []
    var ioDelay: Duration = .zero
    func setSnapshotTree(_ tree: String?) { snapshotTreeOverride = tree }
    func setIODelay(_ delay: Duration) { ioDelay = delay }

    var spaces: [AgentSpaceSummary] = [
        AgentSpaceSummary(id: UUID(), name: "Work", isActive: true, tabCount: 2),
        AgentSpaceSummary(id: UUID(), name: "Research", isActive: false, tabCount: 1),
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

    func activeTabID() async -> UUID? { activeID }

    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        let tab = AgentTabSummary(
            id: UUID(), title: url.host ?? "Page", urlString: url.absoluteString,
            isPrivate: false, isActive: !background, engine: .webkit)
        tabs.append(tab)
        if !background { activeID = tab.id }
        return tab
    }

    func openBackgroundTab(url: URL) async throws -> AgentTabSummary {
        try await Task.sleep(for: ioDelay)
        let tab = AgentTabSummary(
            id: UUID(), title: url.host ?? "Background", urlString: url.absoluteString,
            isPrivate: false, isActive: false, isBackground: true, engine: .webkit)
        tabs.append(tab)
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

    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }

    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { throw BrowserBridgeError.tabNotFound(tabID) }
        recordedNavigations.append((tabID, action, url))
        let old = tabs[idx]
        let updated = AgentTabSummary(
            id: old.id, title: url?.host ?? old.title, urlString: url?.absoluteString ?? old.urlString,
            isPrivate: old.isPrivate, isActive: old.isActive, isBackground: old.isBackground, engine: old.engine)
        tabs[idx] = updated
        return updated
    }

    func listSpaces() async -> [AgentSpaceSummary] { spaces }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        try await snapshot(
            tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector, rootRef: nil)
    }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { throw BrowserBridgeError.tabNotFound(tabID) }
        lastSnapshotRootRef = rootRef
        snapshotCallCount += 1
        generation += 1
        let tree = snapshotTreeOverride ?? "[e1] button \"Add to bag\"\n[e2] button \"Checkout\""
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
                    raw: "g\(generation)-f0-e1", generation: generation, frameID: 0, elementIndex: 1,
                    role: "button", name: "Add to bag", tag: "button",
                    rect: CGRect(x: 10, y: 10, width: 100, height: 30), fingerprint: "button|button||0",
                    origin: "https://shop.example.com", isSensitive: false, isEditable: false, isSubmitLike: false)
            ]
        )
    }

    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        try await Task.sleep(for: ioDelay)
        guard let tab = tabs.first(where: { $0.id == tabID }) else { throw BrowserBridgeError.tabNotFound(tabID) }
        return AgentPageReadResult(
            title: tab.title, url: tab.urlString,
            paragraphs: ["Welcome to Acme Shop."],
            links: [AgentPageLink(text: "Support", url: "https://shop.example.com/support")])
    }

    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        try await act(tabID: tabID, ref: ref, action: action, text: text, clearFirst: false)
    }

    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult {
        guard tabs.contains(where: { $0.id == tabID }) else { throw BrowserBridgeError.tabNotFound(tabID) }
        recordedActions.append((tabID, ref, action, text))
        recordedClearFirst.append(clearFirst)
        return AgentActResult(ok: true, ref: ref, action: action, detail: "performed")
    }

    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {
        recordedSettleWaits.append(timeoutMs)
    }

    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data {
        Data([0x89, 0x50, 0x4E, 0x47])
    }

    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        "evaluated:\(expression)"
    }
}

// MARK: - Core Policy, Spend, Discovery & Tool Contracts

@Suite("Policy gates, spend ledger, lean catalog, and harness discovery")
struct OhmAgentRuntimeCoreTests {
    @Test("Private Space blocks page reads, memory reads/writes, and workspace tools")
    func privateSpaceIsolation() async {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        let privateCtx = AgentPolicyContext(isPrivateSpace: true)
        for tool in [
            "browser_snapshot", "browser_read", "browser_evaluate", "browser_screenshot", "memory_remember",
            "workspace_list",
        ] {
            let res = await dispatcher.dispatch(
                AgentToolCall(name: tool, argumentsJSON: #"{"text":"secret","query":"title"}"#), context: privateCtx)
            #expect(res.isError, "\(tool) must fail in Private Space")
        }
    }

    @Test("Trust Dial Look blocks mutating browser actions while allowing reads")
    func trustDialEnforcement() async {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        let lookCtx = AgentPolicyContext(trustDialMode: .look)
        let readRes = await dispatcher.dispatch(AgentToolCall(name: "browser_tabs"), context: lookCtx)
        #expect(!readRes.isError)
        let actRes = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e1","action":"click"}"#), context: lookCtx)
        #expect(
            actRes.isError
                && actRes.contentJSON.contains(
                    AgentDispatchError.deniedByTrustDial(mode: .look, tool: "browser_act").description)
        )
    }

    @Test("Loop breaker trips after 3 identical consecutive calls and resets cleanly")
    func loopBreakerTrips() async {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge(), loopThreshold: 3)
        let call = AgentToolCall(name: "skills_list")
        #expect(!(await dispatcher.dispatch(call)).isError)
        #expect(!(await dispatcher.dispatch(call)).isError)
        let third = await dispatcher.dispatch(call)
        #expect(
            third.isError
                && third.contentJSON.contains(
                    AgentDispatchError.loopBreakerTripped(tool: "skills_list", consecutiveCount: 3).description)
        )
        await dispatcher.resetLoopBreaker()
        #expect(!(await dispatcher.dispatch(call)).isError)
    }

    @Test("SpendLedger enforces hard monthly cap with reserve, settle, and release")
    func spendLedgerCap() async throws {
        let ledger = SpendLedger(monthlyCapMicros: 1_000)
        let r1 = try await ledger.reserve(estimatedMicros: 600)
        #expect(await ledger.remainingMicros == 400)
        await #expect(throws: SpendLedgerError.self) { _ = try await ledger.reserve(estimatedMicros: 500) }
        await ledger.settle(reservation: r1, actualMicros: 350)
        #expect(await ledger.spentMicros == 350)
        #expect(await ledger.remainingMicros == 650)
        let r2 = try await ledger.reserve(estimatedMicros: 650)
        await ledger.release(reservation: r2)
        #expect(await ledger.remainingMicros == 650)
    }

    @Test("Lean AgentToolCatalog keeps workspace tools off external MCP and removes speculative tools")
    func leanCatalogBoundaries() {
        #expect(AgentToolCatalog.mcpToolNames.isDisjoint(with: AgentToolCatalog.workspaceToolNames))
        #expect(
            AgentToolCatalog.askMCPToolNames == AgentToolCatalog.mcpToolNames.union(AgentToolCatalog.workspaceToolNames)
        )
        for removed in [
            "routine_list", "routine_create", "thread_list", "browser_webmcp_list", "browser_ocr", "browser_split",
            "browser_pick",
        ] {
            #expect(!AgentToolCatalog.mcpToolNames.contains(removed))
        }
    }

    @Test("HarnessDiscovery locates executables from explicit PATH entries without spawning login shells")
    func harnessDiscoveryFromExplicitPATH() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-disc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let claude = dir.appendingPathComponent("claude")
        try "#!/bin/sh\nexit 0\n".write(to: claude, atomically: true, encoding: .utf8)
        chmod(claude.path, 0o755)

        let report = HarnessDiscovery.scan(
            homeDirectory: dir, pathEntriesOverride: [dir.path], checkAuth: false, useCache: false)
        #expect(report.executablePath(for: "claude") == claude.path)
        #expect(report.harnesses.allSatisfy { [.claudeCode, .codex, .acp].contains($0.harnessKind) })
    }

    @Test("OhmJSREPL runs multi-step browser automation and jails artifacts")
    func replCoreAutomation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-repl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, artifactsDirectory: dir)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5, artifactsDirectory: dir)
        let res = try await repl.evaluate(
            """
            const list = await listBrowserTabs();
            await attachActiveBrowserTab();
            await page.click('e1');
            fs.writeFile('out.txt', list[0].title);
            fs.readFile('out.txt');
            """)
        #expect(res.valueJSON == #""Acme Shop""#)
        #expect(await bridge.recordedActions.count == 1)
    }

    @Test("OhmServiceManager installs and uninstalls the ohmd LaunchAgent plist cleanly in a temp home")
    func serviceManagerInstallUninstall() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-svc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let manager = OhmServiceManager(homeDirectory: home)
        let before = manager.status(checkLaunchctl: false)
        #expect(!before.isInstalled && !before.isRunning)

        let installed = try manager.install(binaryPath: "/usr/local/bin/ohmd", load: false)
        #expect(installed.isInstalled && installed.binaryPath == "/usr/local/bin/ohmd")
        #expect(FileManager.default.fileExists(atPath: manager.plistURL.path))

        #expect(try manager.uninstall(unload: false))
        #expect(!manager.status(checkLaunchctl: false).isInstalled)
    }

    @Test("External MCP dispatcher blocks workspace tools even when invoked via nested REPL dispatch")
    func externalREPLCannotEscapeToWorkspaceTools() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-repl-sec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(
            bridge: bridge, artifactsDirectory: dir, allowedToolNames: AgentToolCatalog.mcpToolNames)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5, artifactsDirectory: dir)
        await #expect(throws: (any Error).self) {
            _ = try await repl.evaluate("await __ohmDispatch('workspace_list', {});")
        }
    }

    @Test("AgentToolDispatcher rejects unknown browser_act verbs explicitly")
    func dispatcherRejectsUnknownActVerbs() async {
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let res = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"ref":"e1","action":"bogusVerb"}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree)
        )
        #expect(res.isError)
        #expect(res.contentJSON.contains("Unsupported action"))
        #expect(await bridge.recordedActions.isEmpty)
    }
}
