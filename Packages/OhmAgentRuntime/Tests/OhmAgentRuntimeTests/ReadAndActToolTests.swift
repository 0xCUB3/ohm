import Foundation
import OhmCore
import OhmPageProbe
import Testing

@testable import OhmAgentRuntime

/// One tab the person has open, and what tools did to it.
private actor PersonsTabBridge: OhmBrowserBridge {
    // MARK: - Variables

    let tabID = UUID()
    private let address: String
    private(set) var copies: [AgentTabSummary] = []
    private(set) var copiedLike: [UUID?] = []
    private(set) var shown: [AgentShowTarget] = []
    /// Everything that could change what the person sees.
    private(set) var visible: [String] = []
    /// Every way an agent read the page.
    private(set) var reads: [String] = []
    private var isTakenOut = false
    /// Whether the person takes the page out while the next step on it runs.
    private var isLeaving = false

    // MARK: - Initializers

    init(address: String = "https://video.test/watch?v=abc") {
        self.address = address
    }

    // MARK: - Actions

    func takeOut(_ isTakenOut: Bool) { self.isTakenOut = isTakenOut }
    func takeOutDuringNextStep() { isLeaving = true }
    private func runStep() {
        if isLeaving { isTakenOut = true }
        isLeaving = false
    }
    func takenOutTabs() async -> Set<UUID> { isTakenOut ? [tabID] : [] }
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        (isTakenOut ? [] : [AgentTabSummary(id: tabID, title: "Talk", urlString: address, isActive: true)]) + copies
    }
    func activeTabID() async -> UUID? { tabID }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        visible.append("open")
        return AgentTabSummary(id: UUID(), title: "", urlString: url.absoluteString)
    }
    func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary {
        try await Task.sleep(for: .milliseconds(30))
        let copy = AgentTabSummary(
            id: UUID(), title: "Talk", urlString: url.absoluteString, isBackground: true, isHiddenCopy: true)
        copies.append(copy)
        copiedLike.append(source)
        return copy
    }
    func closeTab(id: UUID) async -> Bool {
        if id == tabID { visible.append("close") }
        copies.removeAll { $0.id == id }
        return true
    }
    func focusTab(id: UUID) async -> Bool {
        visible.append("focus")
        return true
    }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        reads.append("snapshot")
        return AgentSnapshotResult(tree: "", diff: "", generation: 1, url: address, title: "Talk", refsCount: 0)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        reads.append("read")
        runStep()
        return AgentPageReadResult(title: "Talk", url: address, paragraphs: ["Hello"], links: [])
    }
    func transcript(tabID: UUID, language: String?, offset: Int, maxChars: Int) async throws -> PageTranscript {
        PageTranscript(
            url: address, title: "Talk", duration: 1800, language: "en", tracks: [],
            cues: [.init(at: 1501, text: "the point")], nextOffset: nil)
    }
    func show(_ target: AgentShowTarget, tabID: UUID) async throws -> PageShowOutcome {
        shown.append(target)
        return .shown
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        if tabID == self.tabID { visible.append("act") }
        runStep()
        return AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data {
        reads.append("screenshot")
        return Data()
    }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        reads.append("evaluate")
        return ""
    }
}

/// Reading tools never reach a call that changes the person's tab, and a hidden copy obeys the same limits as a tab.
@Suite("Reading and acting are different tools")
struct ReadAndActToolTests {
    /// Everything that could read or use the page is refused while it is out, however the tab is named and whatever
    /// the request says of it, and works again the moment it is back.
    @Test("A page the person took out of the chat isn't read until they put it back")
    func takenOutPagesAreNotRead() async throws {
        let bridge = PersonsTabBridge()
        let tabID = await bridge.tabID.uuidString
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        await dispatcher.resetScopeForNewRun(
            personWords: "read this page", personRequest: "read this page", attachedTabs: [await bridge.tabID])
        await dispatcher.startDriving(attachedTabs: 1)
        let context = AgentPolicyContext(
            trustDialMode: .ask, approvalHandler: { _ in true },
            permissions: { AgentPermissions(mode: .handsFree, runsCommands: true) })
        let repl = OhmJSREPL(
            dispatcher: dispatcher,
            artifactsDirectory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        await dispatcher.setREPLEvaluator { code, policy in
            try await repl.evaluate(code, context: policy).valueJSON
        }
        let step: [String: Any] = ["ref": "e1", "action": "click"]
        let calls: [(String, [String: Any])] = [
            ("browser_read", [:]), ("browser_read", ["tabID": tabID]), ("browser_read", ["tabIDs": [tabID]]),
            ("browser_snapshot", ["tabID": tabID]), ("browser_screenshot", ["tabID": tabID]),
            ("browser_batch", ["tabID": tabID, "actions": [step]]),
            ("browser_act", ["tabID": tabID].merging(step) { $1 }),
            ("browser_evaluate", ["tabID": tabID, "query": "visible_text"]),
            ("browser_evaluate", ["tabID": tabID, "expression": "document.title"]),
            ("browser_transcript", ["tabID": tabID]), ("browser_copy", ["tabID": tabID]),
            ("browser_console", ["tabID": tabID]), ("browser_network", ["tabID": tabID]),
            ("browser_repl", ["code": "await attachActiveBrowserTab()"]),
        ]

        await bridge.takeOut(true)
        for (name, arguments) in calls {
            let result = await dispatcher.dispatch(
                AgentToolCall(name: name, argumentsJSON: OhmJSON.string(arguments)), context: context)
            #expect(result.contentJSON.contains("You took this page out of the chat."), "\(name) \(arguments)")
        }
        await #expect(throws: AgentDispatchError.tabTakenOut) {
            try await dispatcher.readResource(uri: "ohm://tab/\(tabID)/text", context: context)
        }
        let listed = await dispatcher.dispatch(
            AgentToolCall(name: "browser_tabs", argumentsJSON: "{}"), context: context)
        #expect(!listed.contentJSON.contains(tabID))
        #expect(await bridge.reads.isEmpty)
        #expect(await bridge.visible.isEmpty)

        await bridge.takeOut(false)
        for name in ["browser_read", "browser_snapshot"] {
            let result = await dispatcher.dispatch(
                AgentToolCall(name: name, argumentsJSON: OhmJSON.string(["tabID": tabID])), context: context)
            #expect(!result.isError, "\(name): \(result.contentJSON)")
        }
        #expect(await bridge.reads == ["read", "evaluate", "snapshot", "evaluate"])
    }

    @Test("A page taken out while a call works on it gives that call nothing more")
    func pagesTakenOutDuringACall() async throws {
        let context = AgentPolicyContext(
            trustDialMode: .ask, approvalHandler: { _ in true },
            permissions: { AgentPermissions(mode: .handsFree, runsCommands: true) })
        for name in ["browser_read", "browser_batch"] {
            let bridge = PersonsTabBridge()
            let tabID = await bridge.tabID
            let dispatcher = AgentToolDispatcher(bridge: bridge)
            await dispatcher.resetScopeForNewRun(personWords: "", personRequest: "", attachedTabs: [tabID])
            await dispatcher.startDriving(attachedTabs: 1)
            await bridge.takeOutDuringNextStep()
            let step: [String: Any] = ["ref": "e1", "action": "hover"]
            let result = await dispatcher.dispatch(
                AgentToolCall(
                    name: name,
                    argumentsJSON: OhmJSON.string(["tabID": tabID.uuidString, "actions": [step, step]])),
                context: context)
            #expect(result.isError)
            #expect(result.contentJSON.contains("You took this page out of the chat."), "\(name)")
            #expect(!result.contentJSON.contains("Hello"))
            #expect(!result.contentJSON.contains("video.test"), "\(name) says where the page is")
            #expect(await bridge.visible == (name == "browser_batch" ? ["act"] : []))
        }
    }

    private func run(
        _ name: String, _ arguments: [String: Any] = [:], on bridge: PersonsTabBridge,
        dispatcher: AgentToolDispatcher? = nil, context: AgentPolicyContext = AgentPolicyContext()
    ) async -> (isError: Bool, json: [String: Any]) {
        let target: AgentToolDispatcher
        if let dispatcher { target = dispatcher } else { target = AgentToolDispatcher(bridge: bridge) }
        let result = await target.dispatch(
            AgentToolCall(name: name, argumentsJSON: OhmJSON.string(arguments)), context: context)
        return (result.isError, OhmJSON.parseObject(result.contentJSON) ?? [:])
    }

    @Test("Every tool that says it only reads leaves the person's tab alone")
    func readsReachNothingVisible() async {
        let bridge = PersonsTabBridge()
        for tool in AgentToolCatalog.mcpTools where tool.isReadOnly && tool.name.hasPrefix("browser_") {
            guard !["browser_search", "browser_fetch"].contains(tool.name) else { continue }
            _ = await run(tool.name, on: bridge)
        }
        #expect(await bridge.visible.isEmpty)
        #expect(await bridge.shown.isEmpty)
    }

    @Test("A copy opens like its tab, takes the other tools by ID, and leaves the tab the default")
    func copyKeepsTheTabTheDefault() async throws {
        let bridge = PersonsTabBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let copy = await run("browser_copy", on: bridge, dispatcher: dispatcher)
        let id = try #require(copy.json["id"] as? String)
        #expect(copy.json["isHiddenCopy"] as? Bool == true)
        #expect(await bridge.copiedLike == [bridge.tabID])
        let acted = await run(
            "browser_act", ["tabID": id, "ref": "e1", "action": "scroll"], on: bridge, dispatcher: dispatcher)
        #expect(!acted.isError)
        #expect(await bridge.visible.isEmpty)
        let shown = await run("browser_show", ["place": "#t=1501"], on: bridge, dispatcher: dispatcher)
        #expect(shown.json["tabID"] as? String == bridge.tabID.uuidString)
        _ = await run("browser_close", ["tabID": id], on: bridge, dispatcher: dispatcher)
        #expect(await bridge.copies.isEmpty)
        #expect(await dispatcher.attachedTabID == bridge.tabID)
    }

    @Test("No copy is made in a private Space, in Look mode, or of a page whose loading can pay or sign in")
    func copiesObeyTheLimits() async {
        let bridge = PersonsTabBridge()
        #expect(await run("browser_copy", on: bridge, context: AgentPolicyContext(isPrivateSpace: true)).isError)
        #expect(await run("browser_copy", on: bridge, context: AgentPolicyContext(trustDialMode: .look)).isError)
        #expect(
            await run("browser_show", ["to": "top"], on: bridge, context: AgentPolicyContext(trustDialMode: .look))
                .isError)
        #expect(await run("browser_copy", ["url": "file:///etc/hosts"], on: bridge).isError)
        let paying = PersonsTabBridge(address: "https://shop.test/checkout/confirm")
        #expect(await run("browser_copy", on: paying).isError)
        #expect(await bridge.copies.isEmpty)
        #expect(await paying.copies.isEmpty)
    }

    @Test("Any number of copies open side by side, and one still loading as the work ends is closed")
    func copiesCloseWithTheWork() async {
        let bridge = PersonsTabBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                group.addTask {
                    _ = await run(
                        "browser_copy", ["url": "https://a.test/\(index)", "returnSnapshot": false], on: bridge,
                        dispatcher: dispatcher)
                }
            }
        }
        #expect(await bridge.copies.count == 30)
        await dispatcher.closeHiddenCopies()
        #expect(await bridge.copies.isEmpty)
        async let late = run("browser_copy", ["url": "https://a.test/late"], on: bridge, dispatcher: dispatcher)
        try? await Task.sleep(for: .milliseconds(10))
        await dispatcher.closeHiddenCopies()
        #expect(await late.isError)
        #expect(await bridge.copies.isEmpty)
    }

    @Test("Showing takes a place in the tab's own page only")
    func showStaysOnThePage() async {
        let bridge = PersonsTabBridge()
        for place in ["https://other.test/#t=5", "javascript:alert(1)", "https://video.test/watch?v=abc", ""] {
            #expect(await run("browser_show", ["place": place], on: bridge).isError)
        }
        #expect(await bridge.shown.isEmpty)
        #expect(await !run("browser_show", ["place": "https://video.test/watch?v=abc#t=25:01"], on: bridge).isError)
        #expect(await bridge.shown == [.place(.moment(seconds: 1501))])
    }

    @Test("A read says how to link its places: bare for the turn's tab, whole for another page")
    func citations() async throws {
        let bridge = PersonsTabBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        await dispatcher.replaceAttachedTab(bridge.tabID)
        let transcript = await run("browser_transcript", on: bridge, dispatcher: dispatcher)
        #expect(transcript.json["cite"] as? String == "[words](#t=SECONDS)")
        let id = try #require(await run("browser_copy", on: bridge, dispatcher: dispatcher).json["id"] as? String)
        let read = await run("browser_read", ["tabID": id], on: bridge, dispatcher: dispatcher)
        #expect(
            read.json["cite"] as? String
                == "[words](https://video.test/watch?v=abc#:~:text=first%20few%20words)")
    }

    @Test(
        "A call that names no tab is about the chat's tab the person looks at, else the one it used last, and says which"
    )
    func unnamedTab() async throws {
        let bridge = MockBrowserBridge()
        let (older, newer, persons) = (UUID(), UUID(), UUID())
        func show(_ id: UUID) async {
            await bridge.setTabs(
                [(older, "Older"), (newer, "Newer"), (persons, "Mail")].map { tab in
                    AgentTabSummary(
                        id: tab.0, title: tab.1, urlString: "https://\(tab.1.lowercased()).test/",
                        isActive: tab.0 == id,
                        isAgentTab: tab.0 != persons)
                }, active: id)
        }
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        let context = AgentPolicyContext(trustDialMode: .ask, approvalHandler: { _ in true })
        func turn(shown: UUID) async {
            await show(shown)
            await dispatcher.replaceAttachedTab(older, isShown: false)
            await dispatcher.resetScopeForNewRun(
                personWords: "", personRequest: "look at my code", attachedTabs: [older])
            await dispatcher.startDriving(attachedTabs: 1)
        }
        await turn(shown: newer)
        for code in [
            "await page.read()", "await page.locator('.view-lines').innerText()", "await tabs.get('\(newer)').read()",
            "await withTab('\(newer)', (p) => p.read())",
        ] {
            let result = try await repl.evaluate(code, context: context)
            #expect(result.tabs == ["“Newer” https://newer.test/ [tabID: \(newer.uuidString)]"], "\(code)")
        }
        await turn(shown: persons)
        let read = await dispatcher.dispatch(AgentToolCall(name: "browser_read", argumentsJSON: "{}"), context: context)
        #expect(read.contentJSON.hasPrefix(#"{"tab":"“Newer”"#), "\(read.contentJSON)")
        #expect(try await repl.evaluate("Object.keys(tabs).join()", context: context).valueJSON.contains("get"))
        #expect(try await repl.evaluate("(await tabs).length", context: context).valueJSON == "3")
        for code in ["tabs.find(1)", "tabs.get()", "await page.click()"] {
            await #expect(throws: OhmJSREPLError.self) { try await repl.evaluate(code, context: context) }
        }
        #expect(await bridge.recordedActions.isEmpty)
    }
}
