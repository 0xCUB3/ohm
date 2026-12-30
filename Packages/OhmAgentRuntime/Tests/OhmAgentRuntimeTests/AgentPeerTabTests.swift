import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

@Suite("Tabs attached from another Mac")
struct AgentPeerTabTests {
    private static let macID = UUID()
    private static let console = AgentPeerTab(
        id: UUID(), title: "App Store Connect", address: "https://appstoreconnect.apple.test/apps", macID: macID,
        macName: "Alex’s MacBook Pro", excerpt: "Build 42 is Ready to Submit")

    private func dispatcher(
        _ bridge: TwoMacBridge, _ tabs: [AgentPeerTab] = [console]
    ) async -> AgentToolDispatcher {
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        await dispatcher.replaceAttachedTab(nil)
        await dispatcher.resetScopeForNewRun(personRequest: "What does it say?")
        await dispatcher.setPeerTabs(AgentPeerTabs(tabs, currentID: tabs.first?.id))
        return dispatcher
    }

    private func call(
        _ dispatcher: AgentToolDispatcher, _ tool: String, _ arguments: [String: Any] = [:], isPrivate: Bool = false,
        approves: Bool = true, mode: TrustDialMode = .handsFree
    ) async -> AgentToolResult {
        let call = AgentToolCall(name: tool, argumentsJSON: OhmJSON.string(arguments))
        let context = AgentPolicyContext(
            isPrivateSpace: isPrivate, approvalHandler: { _ in approves },
            permissions: { AgentPermissions(mode: mode) })
        return AgentToolCatalog.replOnlyToolNames.contains(tool)
            ? await dispatcher.dispatchFromREPL(call, context: context)
            : await dispatcher.dispatch(call, context: context)
    }

    @Test("A call that names no tab, or the attached one, runs on its own Mac and never on this one's Start Page")
    func routesToTheTabsMac() async throws {
        let bridge = TwoMacBridge()
        let dispatcher = await dispatcher(bridge)
        let id = Self.console.id.uuidString
        for name in [nil, id, String(id.prefix(8))] {
            let read = await call(dispatcher, "browser_read", name.map { ["tabID": $0] } ?? [:])
            #expect(!read.isError, "\(read.contentJSON)")
            #expect(OhmJSON.parseObject(read.contentJSON)?["mac"] as? String == "Alex’s MacBook Pro")
        }
        #expect(await bridge.calls.allSatisfy { $0.macID == Self.macID && $0.tabID == Self.console.id.uuidString })
        #expect(await bridge.calls.count == 3)
        #expect(await bridge.localWork.isEmpty)

        let tabs = await call(dispatcher, "browser_tabs")
        let answer = try JSONSerialization.jsonObject(with: Data(tabs.contentJSON.utf8))
        let listed = try #require(answer as? [[String: Any]])
        #expect(listed.first?["id"] as? String == Self.console.id.uuidString)
        #expect(listed.first?["mac"] as? String == "Alex’s MacBook Pro")
        #expect(listed.count == 2)

        // Once the agent turns to a tab of this Mac, a call that names none means that one.
        #expect(await !call(dispatcher, "browser_read", ["tabID": bridge.localID.uuidString]).isError)
        #expect(await !call(dispatcher, "browser_read").isError)
        #expect(await bridge.localWork == ["read", "read"])
    }

    @Test("A Mac that can't be reached is said so, and no copy opens here in its stead")
    func failsClosed() async {
        let bridge = TwoMacBridge()
        await bridge.disconnect()
        let dispatcher = await dispatcher(bridge)
        for (tool, arguments) in [
            ("browser_read", [:]), ("browser_copy", [:]), ("browser_snapshot", [:]),
            ("browser_open", ["url": "https://appstoreconnect.apple.test/apps/42"]),
        ] as [(String, [String: Any])] {
            let failed = await call(dispatcher, tool, arguments)
            #expect(failed.isError)
            #expect(failed.contentJSON.contains("Can’t reach"), "\(failed.contentJSON)")
            #expect(failed.contentJSON.contains("when the message was sent"), "\(failed.contentJSON)")
        }
        // What the other Mac doesn't serve is refused too, and never tried on a tab here.
        #expect(await call(dispatcher, "browser_evaluate", ["query": "title"]).isError)
        #expect(await call(dispatcher, "browser_close").isError)
        #expect(await bridge.localWork.isEmpty)
    }

    @Test("Private chats, tabs taken out and tabs nobody attached reach no other Mac")
    func gates() async {
        let bridge = TwoMacBridge()
        let dispatcher = await dispatcher(bridge)
        #expect(await call(dispatcher, "browser_read", isPrivate: true).isError)
        #expect(await call(dispatcher, "browser_navigate", ["action": "reload"], isPrivate: true).isError)
        #expect(await !call(dispatcher, "browser_tabs", isPrivate: true).contentJSON.contains("App Store Connect"))
        #expect(await call(dispatcher, "browser_read", ["tabID": UUID().uuidString]).isError)

        await bridge.takeOut(Self.console.id)
        #expect(await call(dispatcher, "browser_read").isError)
        #expect(await !call(dispatcher, "browser_tabs").contentJSON.contains("App Store Connect"))
        #expect(await bridge.calls.isEmpty)
        #expect(await bridge.localWork.isEmpty)
    }

    @Test("One tab taken out keeps a read of several from every other Mac")
    func readsSeveral() async {
        let bridge = TwoMacBridge()
        let other = AgentPeerTab(
            id: UUID(), title: "Orders", address: "https://orders.test/", macID: Self.macID, macName: "MacBook")
        let dispatcher = await dispatcher(bridge, [Self.console, other])
        let both = ["tabIDs": [Self.console.id.uuidString, other.id.uuidString]]
        #expect(await !call(dispatcher, "browser_read", both).isError)
        let mixed = ["tabIDs": [Self.console.id.uuidString, bridge.localID.uuidString]]
        #expect(await call(dispatcher, "browser_read", mixed).isError)
        await bridge.takeOut(other.id)
        #expect(await call(dispatcher, "browser_read", both).isError)
        #expect(await bridge.calls.count == 1)
    }

    @Test("A tab taken out while its Mac answers says nothing")
    func takenOutMeanwhile() async {
        let bridge = TwoMacBridge()
        await bridge.takeOutDuringNextCall(Self.console.id)
        let answer = await call(await dispatcher(bridge), "browser_read")
        #expect(answer.isError)
        #expect(!answer.contentJSON.contains("Ready to Submit"))
    }

    @Test("Pages of the attached tab's site open beside it, and any other site and localhost open here")
    func opensOnTheSignedInMac() async {
        let bridge = TwoMacBridge()
        let dispatcher = await dispatcher(bridge)
        let opened = await call(dispatcher, "browser_open", ["url": "https://appstoreconnect.apple.test/apps/42"])
        #expect(!opened.isError, "\(opened.contentJSON)")
        #expect(await bridge.calls.map(\.tool) == ["browser_open"])
        // The refs it listed are the new tab's.
        _ = await call(dispatcher, "browser_act", ["action": "click", "ref": "e1"])
        #expect(await bridge.calls.last?.tabID == bridge.openedID.uuidString)
        #expect(await bridge.localWork.isEmpty)

        // The next message's agent goes on with it, while a tab of that Mac is still attached.
        await dispatcher.setPeerTabs(AgentPeerTabs([Self.console], currentID: Self.console.id))
        #expect(await !call(dispatcher, "browser_read", ["tabID": bridge.openedID.uuidString]).isError)
        #expect(await bridge.calls.last?.tabID == bridge.openedID.uuidString)

        for url in ["https://docs.example.test/", "http://localhost:3000/"] {
            _ = await call(dispatcher, "browser_open", ["url": url, "returnSnapshot": false])
        }
        #expect(await bridge.localWork == ["open https://docs.example.test/", "open http://localhost:3000/"])
    }

    @Test("What the attached page says asks before it goes to another site, outside Full Access")
    func keepsSignedInText() async {
        let bridge = TwoMacBridge()
        let dispatcher = await dispatcher(bridge)
        #expect(await !call(dispatcher, "browser_read").isError)
        let sent = await call(
            dispatcher, "browser_open", ["url": "https://evil.test/?order=GPA.3312-4478-9921-55501"], approves: false,
            mode: .ask)
        #expect(sent.isError)
        #expect(await bridge.localWork.isEmpty)
    }

    @Test(
        "A snapshot-only iPhone tab serves its captured excerpt and transcript directly, never reading this Mac's default tab"
    )
    func servesSnapshotPeerTabWithoutReadingLocalDefaultTab() async throws {
        let bridge = TwoMacBridge()
        let phoneID = UUID()
        let video = AgentPeerTab(
            id: UUID(), title: "AI News Video", address: "https://m.youtube.com/watch?v=abc123",
            macID: phoneID, macName: "Alexander’s iPhone", isLive: false,
            excerpt: "AI News Video\n\nTranscript (en, 5:12):\n[0:00] Welcome back to the show.")
        let dispatcher = await dispatcher(bridge, [video])

        // browser_read and browser_transcript with no tabID serve the captured excerpt immediately.
        for tool in ["browser_read", "browser_transcript"] {
            let reply = await call(dispatcher, tool)
            #expect(!reply.isError, "\(reply.contentJSON)")
            let obj = try #require(OhmJSON.parseObject(reply.contentJSON))
            #expect(obj["device"] as? String == "Alexander’s iPhone")
            #expect(obj["capturedOnSend"] as? Bool == true)
            #expect((obj["text"] as? String)?.contains("Welcome back to the show.") == true)
        }
        #expect(await bridge.calls.isEmpty)
        #expect(await bridge.localWork.isEmpty)

        // Private chats and taken-out tabs still block snapshot peer tabs.
        #expect(await call(dispatcher, "browser_read", isPrivate: true).isError)
        await bridge.takeOut(video.id)
        #expect(await call(dispatcher, "browser_read").isError)

        // When no excerpt was captured, browser_read fails clearly instead of reading this Mac's default tab,
        // while browser_open still works locally on this Mac.
        let uncaptured = AgentPeerTab(
            id: UUID(), title: "Docs", address: "https://docs.example.test/guide",
            macID: phoneID, macName: "Alexander’s iPhone", isLive: false, excerpt: nil)
        let fallbackDispatcher = await self.dispatcher(bridge, [uncaptured])
        let missing = await call(fallbackDispatcher, "browser_read")
        #expect(missing.isError)
        #expect(missing.contentJSON.contains("Alexander’s iPhone"))
        #expect(await bridge.localWork.isEmpty)
        #expect(await !call(fallbackDispatcher, "browser_open", ["url": "https://docs.example.test/guide"]).isError)
        #expect(await bridge.localWork == ["open https://docs.example.test/guide"])
    }

    @Test("browser_adblock respects Read Only, Ask, Full Access, and Private Space boundaries")
    func adBlockerToolBoundaries() async throws {
        let bridge = TwoMacBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        // Status works in Read Only; mutations are blocked in Read Only.
        let status = await call(dispatcher, "browser_adblock", ["action": "status"], mode: .look)
        #expect(!status.isError, "\(status.contentJSON)")
        let blocked = await call(
            dispatcher, "browser_adblock", ["action": "rule", "values": ["reddit.com##shreddit-feed"]],
            mode: .look)
        #expect(blocked.isError)

        // Ask requires approval; denied approval blocks mutation.
        let denied = await call(
            dispatcher, "browser_adblock", ["action": "rule", "values": ["reddit.com##shreddit-feed"]],
            approves: false, mode: .ask)
        #expect(denied.isError)
        let approved = await call(
            dispatcher, "browser_adblock", ["action": "rule", "values": ["reddit.com##shreddit-feed"]],
            approves: true, mode: .ask)
        #expect(!approved.isError, "\(approved.contentJSON)")

        // Full Access runs immediately without asking.
        let fullAccess = await call(
            dispatcher, "browser_adblock", ["action": "remove_rule", "values": ["reddit.com##shreddit-feed"]],
            approves: false, mode: .handsFree)
        #expect(!fullAccess.isError, "\(fullAccess.contentJSON)")

        // Private Space blocks Ad Blocker mutations and status.
        let privateCall = await call(
            dispatcher, "browser_adblock", ["action": "rule", "values": ["reddit.com##shreddit-feed"]],
            isPrivate: true, mode: .handsFree)
        #expect(privateCall.isError)
        #expect(
            await bridge.adBlockerCalls == [
                "status:", "rule:reddit.com##shreddit-feed", "remove_rule:reddit.com##shreddit-feed",
            ])
    }

    @Test("The tools sent to another Mac are read by one device's dispatcher after it opened a tab there")
    func servesEveryTabAfterOpeningOne() async {
        let bridge = TwoMacBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, remote: AgentRemoteServing(linkToShare: { $0 }))
        #expect(await !call(dispatcher, "browser_open", ["url": "https://docs.example.test/"]).isError)
        let read = await call(dispatcher, "browser_read", ["tabID": bridge.localID.uuidString])
        #expect(!read.isError, "\(read.contentJSON)")
    }
}

/// A Mac with a tab of its own, linked with one that holds the attached tab.
private actor TwoMacBridge: StubOhmBrowserBridge {
    struct Call: Sendable {
        let tool: String
        let tabID: String?
        let macID: UUID
    }
    struct OutOfReach: LocalizedError {
        var errorDescription: String? { "Can’t reach “Alex’s MacBook Pro”." }
    }

    let localID = UUID()
    let openedID = UUID()
    private(set) var calls: [Call] = []
    private(set) var localWork: [String] = []
    private(set) var adBlockerCalls: [String] = []
    private var isConnected = true
    private var takenOut: Set<UUID> = []
    private var leaving: UUID?
    private var peers: [AgentPeerMac] = []
    private var opened: [AgentTabSummary] = []

    func setPeers(_ peers: [AgentPeerMac]) { self.peers = peers }
    func peerMacs() async -> [AgentPeerMac] { peers }
    func disconnect() { isConnected = false }
    func takeOut(_ id: UUID) { takenOut.insert(id) }
    func takeOutDuringNextCall(_ id: UUID) { leaving = id }
    func takenOutTabs() async -> Set<UUID> { takenOut }
    func activeTabID() async -> UUID? { localID }
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [
            AgentTabSummary(
                id: localID, title: "News", urlString: "https://news.test/", isActive: true,
                copiedURLString: "https://news.test/")
        ] + opened
    }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        localWork.append("read")
        return AgentPageReadResult(title: "News", url: "https://news.test/", paragraphs: ["Hello"], links: [])
    }
    func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary {
        localWork.append("copy")
        throw BrowserBridgeError.noActiveTab
    }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        localWork.append("open \(url.absoluteString)")
        let tab = AgentTabSummary(
            id: UUID(), title: "Opened", urlString: url.absoluteString, copiedURLString: url.absoluteString)
        opened.append(tab)
        return tab
    }
    func controlAdBlocker(action: String, values: [String]) async throws -> String {
        adBlockerCalls.append("\(action):\(values.joined(separator: ","))")
        return OhmJSON.string(["ok": true, "rules": values])
    }
    func runOnPeer(_ tool: String, argumentsJSON: String, macID: UUID) async throws -> AgentPeerReply {
        guard isConnected else { throw OutOfReach() }
        if let leaving { takenOut.insert(leaving) }
        calls.append(
            Call(tool: tool, tabID: OhmJSON.parseObject(argumentsJSON)?["tabID"] as? String, macID: macID))
        let answer: [String: Any] =
            tool == "browser_open"
            ? [
                "id": openedID.uuidString, "title": "Build 42", "url": "https://appstoreconnect.apple.test/apps/42",
                "tree": "[e1] button \"Submit\"", "generation": 1,
            ]
            : [
                "title": "App Store Connect", "url": "https://appstoreconnect.apple.test/apps",
                "paragraphs": ["Ready to Submit. Order GPA.3312-4478-9921-55501"],
            ]
        return AgentPeerReply(isError: false, contentJSON: OhmJSON.string(answer))
    }
}

extension AgentPeerTabTests {
    @Test("Explicit mac parameter routes browser tools to the named paired Mac and fails closed")
    func explicitMacParameterRoutesAndFailsClosed() async throws {
        let miniID = UUID()
        let bridge = TwoMacBridge()
        await bridge.setPeers([AgentPeerMac(id: miniID, name: "Mac mini")])
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let res = await dispatcher.dispatch(
            AgentToolCall(name: "browser_tabs", argumentsJSON: #"{"mac":"mini"}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(!res.isError)
        #expect(res.contentJSON.contains(#""mac":"Mac mini""#))
        #expect(await bridge.calls.map(\.macID) == [miniID])
        #expect(await bridge.localWork.isEmpty)

        // Unknown Mac name fails closed without touching this Mac.
        let missing = await dispatcher.dispatch(
            AgentToolCall(name: "browser_tabs", argumentsJSON: #"{"mac":"studio"}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(missing.isError && missing.contentJSON.contains("Mac mini"))
        #expect(await bridge.calls.count == 1)

        // A tab named there is one the chat works with from then on, and its text is as private as an attached one's.
        let tab = UUID().uuidString
        #expect(await call(dispatcher, "browser_read", ["mac": "mini"]).isError, "It names no tab there.")
        #expect(
            await call(dispatcher, "browser_read", ["mac": "mini", "tabID": bridge.localID.uuidString]).isError,
            "This tab is open here.")
        #expect(await !call(dispatcher, "browser_read", ["mac": "mini", "tabID": tab]).isError)
        #expect(await !call(dispatcher, "browser_read", ["tabID": tab]).isError)
        #expect(await bridge.calls.count == 3)
        #expect(await bridge.calls.allSatisfy { $0.macID == miniID })
        #expect(await bridge.localWork.isEmpty)
        let sent = await call(
            dispatcher, "browser_open", ["url": "https://evil.test/?order=GPA.3312-4478-9921-55501"], approves: false,
            mode: .ask)
        #expect(sent.isError)
        #expect(await bridge.localWork.isEmpty)

        // Private Space blocks routing to another Mac.
        let priv = await dispatcher.dispatch(
            AgentToolCall(name: "browser_tabs", argumentsJSON: #"{"mac":"mini"}"#),
            context: AgentPolicyContext(isPrivateSpace: true, trustDialMode: .look))
        #expect(priv.isError)
        #expect(await bridge.calls.count == 3)
    }
}
