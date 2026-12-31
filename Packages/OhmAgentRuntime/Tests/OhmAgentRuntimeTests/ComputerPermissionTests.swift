import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

private actor FakeMac: StubOhmBrowserBridge {
    var target: ComputerTarget
    let givesPermission: Bool
    var stopsOnSight = false
    private var lacking: (permission: ComputerPermission?, afterCall: Int)?
    private(set) var calls: [String] = []
    /// How many calls had run each time the front was given back.
    private(set) var releasedAfter: [Int] = []
    private(set) var permissionsAsked: [ComputerPermission] = []
    private var reply = #"{"ok":true,"effect":"sent","state":"s1","outline":"c1 window \"Groceries\""}"#

    init(
        app: ComputerApp = .init(name: "Notes", bundleID: "com.apple.Notes"),
        protection: BrowserComputerAppProtection = .standard, missing: ComputerPermission? = nil,
        givesPermission: Bool = false
    ) {
        target = ComputerTarget(app: app, protection: protection, missing: missing)
        self.givesPermission = givesPermission
    }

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
        let label = arguments["do"]?.stringValue.map { "\(action):\($0)" } ?? action
        calls.append(label)
        if let lacking, calls.count == lacking.afterCall {
            target = ComputerTarget(app: target.app, protection: target.protection, missing: lacking.permission)
        }
        return reply
    }
    func answer(_ reply: String) { self.reply = reply }
    func lack(_ permission: ComputerPermission?, afterCall count: Int) { lacking = (permission, count) }
    func releaseComputerFront() async { releasedAfter.append(calls.count) }
}

@Suite("Computer permission")
struct ComputerPermissionTests {
    private final class Person: Sendable {
        private let suiteName = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        let grants: ComputerAppGrants
        let hasFullAccess: Bool
        let says: @Sendable (AgentApprovalRequest) -> Bool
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

    private func call(_ action: String, _ more: [String: Any] = [:]) -> AgentToolCall {
        AgentToolCall(
            name: "computer",
            argumentsJSON: OhmJSON.string(more.merging(["action": action, "app": "Notes"]) { $1 }))
    }

    @Test("An app asks once in a chat, reading included, and again in another")
    func oncePerChat() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        #expect(await !dispatcher.dispatch(call("state"), context: person.context).isError)
        #expect(await !dispatcher.dispatch(call("act", ["do": "click", "ref": "c1"]), context: person.context).isError)
        #expect(person.questions == ["use"])
        #expect(await !AgentToolDispatcher(bridge: mac).dispatch(call("state"), context: person.context).isError)
        #expect(person.questions == ["use", "use"])
    }

    @Test("A burst of windows ends the steps, and the front is given back once, after the last")
    func stepsEndAtABurst() async {
        let mac = FakeMac()
        let person = Person(hasFullAccess: true)
        let dispatcher = AgentToolDispatcher(bridge: mac)
        let steps = call(
            "steps",
            ["steps": [["action": "key", "key": "a"], ["action": "key", "key": "Return"], ["action": "state"]]])
        #expect(await !dispatcher.dispatch(steps, context: person.context).isError)
        #expect(await mac.calls == ["act:key", "act:key", "state"])
        #expect(await mac.releasedAfter == [0, 3])

        await mac.answer(#"{"ok":true,"effect":"sent","windowBurst":101,"note":"The last action opened 101 windows"}"#)
        let stopped = await dispatcher.dispatch(steps, context: person.context)
        #expect(stopped.contentJSON.contains("Step 1 of 3") && stopped.contentJSON.contains("101 windows"))
        #expect(await mac.releasedAfter.suffix(2) == [3, 4])
    }

    @Test("The front is given back before macOS's permission is asked for amid the steps")
    func permissionAmidSteps() async {
        let mac = FakeMac(givesPermission: true)
        await mac.lack(.screenRecording, afterCall: 1)
        let person = Person(hasFullAccess: true)
        let result = await AgentToolDispatcher(bridge: mac).dispatch(
            call("steps", ["steps": [["action": "key", "key": "a"], ["action": "state", "picture": true]]]),
            context: person.context)
        #expect(!result.isError)
        #expect(await mac.permissionsAsked == [.screenRecording])
        // Before asking for the app, before asking for the permission after the first step, and at the end.
        #expect(await mac.releasedAfter == [0, 1, 2])
    }

    @Test("state returns plain outline lines")
    func stateOutline() async {
        let mac = FakeMac()
        let result = await AgentToolDispatcher(bridge: mac).dispatch(call("state"), context: Person().context)
        let content = OhmMCPProtocol.toolCallResult(result)["content"] as? [[String: String]]
        #expect(content?.first?["text"]?.contains(#"c1 window "Groceries""#) == true)
    }

    @Test("A no is final for the task: nothing runs, and the next try isn't asked")
    func declined() async {
        let mac = FakeMac()
        let person = Person { _ in false }
        let dispatcher = AgentToolDispatcher(bridge: mac)
        for _ in 0..<2 {
            let result = await dispatcher.dispatch(call("state"), context: person.context)
            #expect(result.isError && result.contentJSON.contains("did not allow Notes"))
        }
        #expect(person.questions == ["use"])
        await dispatcher.resetScopeForNewRun()
        _ = await dispatcher.dispatch(call("state"), context: person.context)
        #expect(person.questions == ["use", "use"])
        #expect(await mac.calls.isEmpty)
    }

    @Test("Always and never are kept, and never wins over Full Access")
    func kept() async {
        let mac = FakeMac()
        let always = Person { _ in false }
        always.grants.set(.always, for: await mac.target.app)
        #expect(
            await !AgentToolDispatcher(bridge: mac).dispatch(
                call("act", ["do": "click", "ref": "c1"]), context: always.context
            ).isError)
        #expect(always.questions.isEmpty)

        let never = Person(hasFullAccess: true)
        never.grants.set(.never, for: await mac.target.app)
        #expect(
            await AgentToolDispatcher(bridge: mac).dispatch(
                call("act", ["do": "click", "ref": "c1"]), context: never.context
            ).isError)
        #expect(never.questions.isEmpty)
        #expect(await mac.calls == ["act:click"])
    }

    @Test("Full Access asks only for payments, one by one")
    func fullAccess() async {
        let mac = FakeMac()
        let person = Person(hasFullAccess: true)
        let dispatcher = AgentToolDispatcher(bridge: mac)
        #expect(await !dispatcher.dispatch(call("act", ["do": "click", "ref": "c1"]), context: person.context).isError)
        #expect(person.questions.isEmpty)
        await mac.pay("Pay $12")
        for ref in ["c2", "c3"] {
            #expect(
                await !dispatcher.dispatch(call("act", ["do": "click", "ref": ref]), context: person.context).isError)
        }
        #expect(person.questions == ["pay", "pay"])
        let terminal = FakeMac(protection: .alwaysAsk)
        #expect(
            await !AgentToolDispatcher(bridge: terminal).dispatch(
                call("act", ["do": "click", "ref": "c1"]), context: person.context
            ).isError)
        #expect(person.questions == ["pay", "pay"])
        let asking = Person()
        #expect(
            await !AgentToolDispatcher(bridge: terminal).dispatch(
                call("act", ["do": "click", "ref": "c1"]), context: asking.context
            ).isError)
        #expect(asking.questions == ["use", "command"])
    }

    @Test("Foreground escalation asks for click and drag when not in Full Access")
    func foregroundApproval() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        #expect(
            await !dispatcher.dispatch(
                call("act", ["do": "click", "ref": "c1", "front": true]), context: person.context
            ).isError)
        #expect(
            await !dispatcher.dispatch(
                call("act", ["do": "drag", "ref": "c1", "toRef": "c2", "front": true]), context: person.context
            ).isError)
        #expect(person.questions == ["use", "command", "command"])
    }

    @Test("Choosing a payment from a menu, setting one, dragging it, or pressing Return asks as a click does")
    func payingOtherwise() async {
        let mac = FakeMac()
        await mac.pay("Pay $12")
        let person = Person(hasFullAccess: true)
        let dispatcher = AgentToolDispatcher(bridge: mac)
        for args: [String: Any] in [
            ["do": "menu", "path": ["Pay $12"]],
            ["do": "set", "ref": "c1", "text": "on"],
            ["do": "drag", "ref": "c1", "toRef": "c2"],
            ["do": "key", "key": "Return"],
        ] {
            #expect(await !dispatcher.dispatch(call("act", args), context: person.context).isError)
        }
        #expect(person.questions == ["pay", "pay", "pay", "pay"])
    }

    @Test("What the app really is decides, whatever the agent calls it")
    func resolvedProtection() async {
        let mac = FakeMac(protection: .refused)
        let person = Person(hasFullAccess: true)
        #expect(await AgentToolDispatcher(bridge: mac).dispatch(call("state"), context: person.context).isError)
        #expect(await mac.calls.isEmpty)
        #expect(person.questions.isEmpty)
    }

    @Test("A missing permission asks even in Full Access, then continues automatically")
    func permissionGiven() async {
        for hasFullAccess in [true, false] {
            let mac = FakeMac(missing: .accessibility, givesPermission: true)
            let person = Person(hasFullAccess: hasFullAccess)
            #expect(await !AgentToolDispatcher(bridge: mac).dispatch(call("state"), context: person.context).isError)
            #expect(person.questions == ["permission"])
            #expect(await mac.permissionsAsked == [.accessibility])
            #expect(await mac.calls == ["state"])
        }
    }

    @Test("Stop ends the task before the next action, steps included")
    func stoppedFromBar() async {
        let mac = FakeMac()
        let person = Person()
        let dispatcher = AgentToolDispatcher(bridge: mac)
        let stops = Mutex(0)
        await dispatcher.setOnComputerStopped { stops.withLock { $0 += 1 } }
        #expect(await !dispatcher.dispatch(call("state"), context: person.context).isError)
        await mac.stopOnSight()
        let steps = [["action": "click", "ref": "c1"], ["action": "type", "text": "x"]]
        #expect(await dispatcher.dispatch(call("steps", ["steps": steps]), context: person.context).isError)
        #expect(await dispatcher.dispatch(call("act", ["do": "click", "ref": "c1"]), context: person.context).isError)
        #expect(await mac.calls == ["state"])
        #expect(stops.withLock { $0 } >= 1)
    }

    @Test("A refused step stops the batch and carries fresh state")
    func refusedStepStopsBatch() async {
        let mac = FakeMac()
        await mac.answer(#"{"ok":false,"effect":"refused","state":"s2","note":"Window moved."}"#)
        let steps = [["action": "click", "ref": "c1"], ["action": "type", "text": "x"]]
        let reply = await AgentToolDispatcher(bridge: mac).dispatch(
            call("steps", ["steps": steps]), context: Person().context)
        #expect(reply.contentJSON.contains("Step 1 of 2") && reply.contentJSON.contains("Window moved."))
        #expect(await mac.calls == ["act:click"])
    }

    @Test("A yes covers only the app and the payment it was asked about")
    func changedWhileAsking() async {
        let mac = FakeMac()
        await mac.pay("Pay $12")
        let asked = Mutex(0)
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
        #expect(
            await !AgentToolDispatcher(bridge: mac).dispatch(
                call("act", ["do": "click", "ref": "c1"]), context: context
            ).isError)
        #expect(asked.withLock { $0 } == 2)

        let other = FakeMac()
        let swap = AgentPolicyContext(
            computerUseEnabled: true,
            approvalHandler: { _ in
                await other.become(.init(name: "Notes", bundleID: "com.apple.Passwords"), .refused)
                return true
            })
        #expect(
            await AgentToolDispatcher(bridge: other).dispatch(call("act", ["do": "click", "ref": "c1"]), context: swap)
                .isError)
        #expect(await other.calls.isEmpty)
    }
}
