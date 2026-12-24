import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// A Mac that isn't there: what it answers about an app, whether it gives a permission, and what reached the app.
private actor FakeMac: OhmBrowserBridge {
    // MARK: - Variables

    var target: ComputerTarget
    let givesPermission: Bool
    /// Stops the agent as soon as the person sees it at work.
    var stopsOnSight = false
    private(set) var calls: [String] = []
    private(set) var permissionsAsked: [ComputerPermission] = []

    // MARK: - Initializers

    init(
        app: ComputerApp = .init(name: "Notes", bundleID: "com.apple.Notes"),
        protection: BrowserComputerAppProtection = .standard, missing: ComputerPermission? = nil,
        givesPermission: Bool = false
    ) {
        target = ComputerTarget(app: app, protection: protection, missing: missing)
        self.givesPermission = givesPermission
    }

    // MARK: - Actions

    func pay(_ name: String) {
        target = ComputerTarget(app: target.app, protection: target.protection, presses: [name], pays: true)
    }
    func computerTarget(action: BrowserComputerAction, arguments: [String: JSONValue]) async throws -> ComputerTarget? {
        target
    }
    func become(_ app: ComputerApp, _ protection: BrowserComputerAppProtection) {
        target = ComputerTarget(app: app, protection: protection)
    }
    func stopOnSight() { stopsOnSight = true }
    func showComputerUse(_ use: ComputerUse) async {
        if stopsOnSight { await use.stop() }
    }
    func grantComputerPermission(_ permission: ComputerPermission) async -> Bool {
        permissionsAsked.append(permission)
        if givesPermission { target = ComputerTarget(app: target.app, protection: target.protection) }
        return givesPermission
    }
    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String {
        calls.append(action)
        guard action == "tree" else { return reply }
        if looksUntilReady > 0 {
            looksUntilReady -= 1
            throw BrowserBridgeError.scriptError("Notes offers no controls to read.")
        }
        return tree
    }
    private var reply = #"{"ok":true}"#
    func answer(_ reply: String) { self.reply = reply }
    /// How many looks an app that just launched has nothing for.
    private var looksUntilReady = 0
    func launch(readyAfter looks: Int) { looksUntilReady = looks }
    /// What the app shows, for an agent that reads it.
    private var tree = #"{"ok":true}"#
    func show(_ text: String) {
        let node = #"{"ref":"c1","depth":0,"role":"AXWindow","name":"\(text)"}"#
        tree = #"{"app":"Notes","pid":7,"nodes":[\#(node)],"truncated":false,"refsExpireInSeconds":300}"#
            .replacingOccurrences(of: #"\(text)"#, with: text)
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { [] }
    func activeTabID() async -> UUID? { nil }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        throw BrowserBridgeError.unsupportedAction("open")
    }
    func closeTab(id: UUID) async -> Bool { false }
    func focusTab(id: UUID) async -> Bool { false }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    { throw BrowserBridgeError.tabNotFound(tabID) }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult { throw BrowserBridgeError.tabNotFound(tabID) }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        throw BrowserBridgeError.tabNotFound(tabID)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data() }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "" }
}

@Suite("Computer permission")
struct ComputerPermissionTests {
    // MARK: - Types

    /// The person, or the mode they chose, answering as Ask does.
    private final class Person: Sendable {
        /// A path keeps the answers in this file, away from the preferences folder.
        private let suiteName = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        let grants: ComputerAppGrants
        let hasFullAccess: Bool
        let says: @Sendable (AgentApprovalRequest) -> Bool
        /// What was asked: about the app, or the kind of action.
        let asked = Mutex<[String]>([])

        init(hasFullAccess: Bool = false, says: @escaping @Sendable (AgentApprovalRequest) -> Bool = { _ in true }) {
            self.hasFullAccess = hasFullAccess
            self.says = says
            grants = ComputerAppGrants(suiteName: suiteName)
        }

        deinit { try? FileManager.default.removeItem(atPath: suiteName + ".plist") }

        var context: AgentPolicyContext {
            AgentPolicyContext(
                computerUseEnabled: true,
                approvalHandler: { [self] request in
                    if request.computer == nil { #expect(request.appName == "Notes") }
                    if let question = request.computer {
                        switch grants.decision(for: question, hasFullAccess: hasFullAccess) {
                        case .allow: return true
                        case .refuse: return false
                        case .ask: break
                        }
                    }
                    let what = request.computer.map { $0.subject == .use ? "use" : "permission" }
                    asked.withLock { $0.append(what ?? request.kind?.rawValue ?? "?") }
                    guard says(request) else { return false }
                    if let question = request.computer { grants.allowInChat(question) }
                    return true
                },
                permissions: { [self] in AgentPermissions(mode: hasFullAccess ? .handsFree : .ask) })
        }
        var questions: [String] { asked.withLock { $0 } }
    }

    private func call(_ action: String, _ more: [String: Any] = ["ref": "c1"]) -> AgentToolCall {
        AgentToolCall(
            name: "computer",
            argumentsJSON: OhmJSON.string(more.merging(["action": action, "app": "Notes"]) { $1 }))
    }

    @Test("An app asks once in a chat, reading it included, and again in another")
    func oncePerChat() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        for action in ["tree", "click"] {
            #expect(await !dispatcher.dispatch(call(action), context: person.context).isError)
        }
        #expect(person.questions == ["use"])
        #expect(await !AgentToolDispatcher(bridge: mac).dispatch(call("tree"), context: person.context).isError)
        #expect(person.questions == ["use", "use"])
    }

    @Test("Opening an app waits until it can be read, and answers an agent in plain lines")
    func opensWithOutline() async throws {
        let mac = FakeMac()
        await mac.show("Groceries")
        await mac.launch(readyAfter: 3)
        let result = await AgentToolDispatcher(bridge: mac).dispatch(call("open", [:]), context: Person().context)
        let content = OhmMCPProtocol.toolCallResult(result)["content"] as? [[String: String]]
        #expect(content?.first?["text"]?.split(separator: "\n").last == #"c1 window "Groceries""#)
    }

    @Test("A no is final for the task: nothing runs, and the next try isn't asked")
    func declined() async {
        let mac = FakeMac()
        let person = Person { _ in false }
        let dispatcher = AgentToolDispatcher(bridge: mac)
        for _ in 0..<2 {
            let result = await dispatcher.dispatch(call("tree"), context: person.context)
            #expect(result.isError && result.contentJSON.contains("did not allow Notes"))
        }
        #expect(person.questions == ["use"])
        await dispatcher.resetScopeForNewRun()
        _ = await dispatcher.dispatch(call("tree"), context: person.context)
        #expect(person.questions == ["use", "use"])
        #expect(await mac.calls.isEmpty)
    }

    @Test("Always and never are kept, and never wins over Full Access")
    func kept() async {
        let mac = FakeMac()
        let always = Person { _ in false }
        always.grants.set(.always, for: await mac.target.app)
        #expect(await !AgentToolDispatcher(bridge: mac).dispatch(call("click"), context: always.context).isError)
        #expect(always.questions.isEmpty)

        let never = Person(hasFullAccess: true)
        never.grants.set(.never, for: await mac.target.app)
        #expect(await AgentToolDispatcher(bridge: mac).dispatch(call("click"), context: never.context).isError)
        #expect(never.questions.isEmpty)
        #expect(await mac.calls.filter { $0 != "tree" } == ["click"])
    }

    @Test("Full Access asks only for payments, one by one")
    func fullAccess() async {
        let mac = FakeMac()
        let person = Person(hasFullAccess: true)
        let dispatcher = AgentToolDispatcher(bridge: mac)
        #expect(await !dispatcher.dispatch(call("click"), context: person.context).isError)
        #expect(person.questions.isEmpty)
        await mac.pay("Pay $12")
        for ref in ["c2", "c3"] {
            #expect(await !dispatcher.dispatch(call("click", ["ref": ref]), context: person.context).isError)
        }
        #expect(person.questions == ["pay", "pay"])
        let terminal = FakeMac(protection: .alwaysAsk)
        #expect(await !AgentToolDispatcher(bridge: terminal).dispatch(call("click"), context: person.context).isError)
        #expect(person.questions == ["pay", "pay"])
        let asking = Person()
        #expect(await !AgentToolDispatcher(bridge: terminal).dispatch(call("click"), context: asking.context).isError)
        #expect(asking.questions == ["use", "command"])
    }

    @Test("What the app really is decides, whatever the agent calls it")
    func resolvedProtection() async {
        let mac = FakeMac(protection: .refused)
        let person = Person(hasFullAccess: true)
        #expect(await AgentToolDispatcher(bridge: mac).dispatch(call("tree"), context: person.context).isError)
        #expect(await mac.calls.isEmpty)
        #expect(person.questions.isEmpty)
    }

    @Test("A missing permission asks even in Full Access, then the action goes on by itself")
    func permissionGiven() async {
        let mac = FakeMac(missing: .accessibility, givesPermission: true)
        for hasFullAccess in [true, false] {
            let mac = hasFullAccess ? mac : FakeMac(missing: .accessibility, givesPermission: true)
            let person = Person(hasFullAccess: hasFullAccess)
            #expect(await !AgentToolDispatcher(bridge: mac).dispatch(call("tree"), context: person.context).isError)
            #expect(person.questions == ["permission"])
            #expect(await mac.permissionsAsked == [.accessibility])
            #expect(await mac.calls == ["tree"])
        }
    }

    @Test("A permission the person closes is asked for once, and nothing runs")
    func permissionClosed() async {
        let mac = FakeMac(missing: .accessibility)
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        for _ in 0..<2 {
            #expect(await dispatcher.dispatch(call("tree"), context: person.context).isError)
        }
        #expect(await mac.permissionsAsked == [.accessibility])
        #expect(await mac.calls.isEmpty)
    }

    @Test("A yes covers only the app and the button it was asked about")
    func changedWhileAsking() async {
        let mac = FakeMac()
        await mac.pay("Pay $12")
        let asked = Mutex(0)
        // The button turns into another payment while the first card is open.
        let context = AgentPolicyContext(
            computerUseEnabled: true,
            approvalHandler: { request in
                guard request.kind == .pay else { return true }
                if asked.withLock({
                    $0 += 1
                    return $0
                }) == 1 {
                    await mac.pay("Pay $1,200")
                }
                return true
            })
        #expect(await !AgentToolDispatcher(bridge: mac).dispatch(call("click"), context: context).isError)
        #expect(asked.withLock { $0 } == 2)

        // The app turns into one agents never use.
        let other = FakeMac()
        let swap = AgentPolicyContext(
            computerUseEnabled: true,
            approvalHandler: { _ in
                await other.become(.init(name: "Notes", bundleID: "com.apple.Passwords"), .refused)
                return true
            })
        #expect(await AgentToolDispatcher(bridge: other).dispatch(call("click"), context: swap).isError)
        #expect(await other.calls.isEmpty)
    }

    @Test("Two calls at once share one question and neither ends the other")
    func parallel() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        async let first = dispatcher.dispatch(call("tree"), context: person.context)
        async let second = dispatcher.dispatch(call("click"), context: person.context)
        let results = await [first, second]
        #expect(results.allSatisfy { !$0.isError })
        #expect(person.questions == ["use"])
    }

    @Test("Stop on the bar ends the task before the next action, steps included")
    func stoppedFromBar() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        let stops = Mutex(0)
        await dispatcher.setOnComputerStopped { stops.withLock { $0 += 1 } }
        #expect(await !dispatcher.dispatch(call("tree"), context: person.context).isError)
        await mac.stopOnSight()
        let steps = [["action": "click", "ref": "c1"], ["action": "type", "text": "x"]]
        #expect(await dispatcher.dispatch(call("steps", ["steps": steps]), context: person.context).isError)
        #expect(await dispatcher.dispatch(call("click"), context: person.context).isError)
        #expect(await mac.calls == ["tree"])
        #expect(stops.withLock { $0 } >= 1)
    }

    @Test("A stop while the question is open ends the action, whatever the answer")
    func stopped() async {
        let mac = FakeMac()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        let context = AgentPolicyContext(
            computerUseEnabled: true,
            approvalHandler: { _ in
                await dispatcher.stopComputerUse()
                return true
            })
        #expect(await dispatcher.dispatch(call("click"), context: context).isError)
        #expect(await mac.calls.isEmpty)
        await dispatcher.resetScopeForNewRun()
        #expect(await !dispatcher.dispatch(call("tree"), context: Person().context).isError)
    }

    @Test("An action answers with what it changed, so the agent reads once")
    func whatChanged() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        await mac.show("Before")
        #expect(await dispatcher.dispatch(call("tree"), context: person.context).contentJSON.contains("Before"))
        await mac.show("After")
        let reply = await dispatcher.dispatch(call("click"), context: person.context)
        #expect(reply.contentJSON.contains("After") && !reply.contentJSON.contains("Before"))
        #expect(await mac.calls.prefix(3) == ["tree", "click", "tree"])
    }

    @Test("A step that shows nothing ends the steps and says so")
    func stepWithoutEffect() async {
        let mac = FakeMac()
        await mac.answer(#"{"ok":false,"method":"front","note":"Notes shows no change."}"#)
        let steps = [["action": "click", "ref": "c1"], ["action": "type", "text": "x"]]
        let reply = await AgentToolDispatcher(bridge: mac).dispatch(
            call("steps", ["steps": steps]), context: Person().context)
        #expect(reply.contentJSON.contains("Step 1 of 2") && reply.contentJSON.contains("Notes shows no change."))
        #expect(await mac.calls.filter { $0 != "tree" } == ["click"])
    }

    @Test("A wait ends with what it waits for, and a stop ends it first")
    func waits() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        await mac.show("Working")
        async let waiting = dispatcher.dispatch(call("wait", ["text": "Done", "seconds": 30]), context: person.context)
        try? await Task.sleep(for: .milliseconds(400))
        await mac.show("All done")
        #expect(await waiting.contentJSON.contains("All done"))

        async let stopped = dispatcher.dispatch(
            call("wait", ["text": "Never", "seconds": 30]), context: person.context)
        try? await Task.sleep(for: .milliseconds(400))
        await dispatcher.stopComputerUse()
        #expect(await stopped.isError)
    }

    @Test("Choosing a payment from a menu, setting one or dragging it asks as a click does")
    func payingOtherwise() async {
        let mac = FakeMac()
        await mac.pay("Pay $12")
        let person = Person(hasFullAccess: true)
        let dispatcher = AgentToolDispatcher(bridge: mac)
        for (action, more) in [
            ("menu", ["path": ["Pay $12"]] as [String: Any]), ("set", ["ref": "c1", "text": "on"]),
            ("drag", ["ref": "c1", "toRef": "c2"]),
        ] {
            #expect(await !dispatcher.dispatch(call(action, more), context: person.context).isError)
        }
        #expect(person.questions == ["pay", "pay", "pay"])
    }
}
