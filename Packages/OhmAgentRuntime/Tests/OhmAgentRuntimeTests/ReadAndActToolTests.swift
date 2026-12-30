import CoreGraphics
import Foundation
import ImageIO
import OhmCore
import OhmPageProbe
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// One tab the person has open, and what tools did to it.
private actor PersonsTabBridge: StubOhmBrowserBridge {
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
    /// What the page answers of its media, as `PageMediaScript.momentScript` does, and the picture of its video.
    private var media: [String: any Sendable] = [:]
    private var frame: Data?
    private(set) var mediaRequests: [PageMediaMoment.Request] = []
    private var isTakenOut = false
    /// Whether the person takes the page out while the next step on it runs.
    private var isLeaving = false
    /// Whether the tab's Space locks (removing it from `listTabs`, without `takenOutTabs`) during the next step.
    private var isLocked = false
    private var isLocking = false

    // MARK: - Initializers

    init(address: String = "https://video.test/watch?v=abc") {
        self.address = address
    }

    // MARK: - Actions

    func takeOut(_ isTakenOut: Bool) { self.isTakenOut = isTakenOut }
    func play(_ kind: String, status: String, cues: [[String: any Sendable]] = [], frame: Data? = nil) {
        let item: [String: any Sendable] = [
            "kind": kind, "label": "Talk", "duration": 1800, "position": 1501, "isPaused": false, "isMuted": false,
            "tracks": [[String: String]](),
        ]
        media = [
            "url": address, "title": "Talk", "media": [item], "around": 1501, "transcriptStatus": status,
            "cues": cues, "isTruncated": false,
        ]
        self.frame = frame
    }
    func mediaMoment(tabID: UUID, _ request: PageMediaMoment.Request) async throws -> PageMediaMoment {
        reads.append("media")
        mediaRequests.append(request)
        guard let moment = PageMediaMoment(decoding: media) else {
            throw BrowserBridgeError.scriptError("No media answer")
        }
        return moment
    }
    func videoFrame(tabID: UUID) async throws -> BrowserPagePicture {
        reads.append("frame")
        runStep()
        guard let frame else { throw BrowserBridgeError.scriptError("The page shows a saved password.") }
        return BrowserPagePicture(data: frame, title: "Talk", address: address)
    }
    func takeOutDuringNextStep() { isLeaving = true }
    func lockSpaceDuringNextStep() { isLocking = true }
    private func runStep() {
        if isLeaving { isTakenOut = true }
        isLeaving = false
        if isLocking { isLocked = true }
        isLocking = false
    }
    func takenOutTabs() async -> Set<UUID> { isTakenOut ? [tabID] : [] }
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        let base =
            (isTakenOut || isLocked)
            ? [] : [AgentTabSummary(id: tabID, title: "Talk", urlString: address, isActive: true)]
        return base + copies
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
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        reads.append("snapshot")
        return AgentSnapshotResult(tree: "", diff: "", generation: 1, url: address, title: "Talk", refsCount: 0)
    }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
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
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        if tabID == self.tabID { visible.append("act") }
        runStep()
        return AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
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
    private static let apiKey = "sk-ant-api03-" + String(repeating: "a1B2", count: 12)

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
            permissions: { AgentPermissions(mode: .handsFree) })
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
            ("browser_transcript", ["tabID": tabID]), ("browser_media", ["tabID": tabID]),
            ("browser_copy", ["tabID": tabID]),
            ("browser_console", ["tabID": tabID]), ("browser_network", ["tabID": tabID]),
            ("browser_repl", ["code": "await attachActiveBrowserTab()"]),
        ]

        await bridge.takeOut(true)
        for (name, arguments) in calls {
            let call = AgentToolCall(name: name, argumentsJSON: OhmJSON.string(arguments))
            let result =
                AgentToolCatalog.replOnlyToolNames.contains(name)
                ? await dispatcher.dispatchFromREPL(call, context: context)
                : await dispatcher.dispatch(call, context: context)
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
            permissions: { AgentPermissions(mode: .handsFree) })
        for name in ["browser_read", "browser_batch"] {
            let bridge = PersonsTabBridge()
            let tabID = await bridge.tabID
            let dispatcher = AgentToolDispatcher(bridge: bridge)
            await dispatcher.resetScopeForNewRun(personWords: "", personRequest: "", attachedTabs: [tabID])
            await dispatcher.startDriving(attachedTabs: 1)
            await bridge.takeOutDuringNextStep()
            let step: [String: Any] = ["ref": "e1", "action": "hover"]
            let args: [String: Any] =
                name == "browser_batch"
                ? ["tabID": tabID.uuidString, "actions": [step, step]]
                : ["tabID": tabID.uuidString]
            let call = AgentToolCall(name: name, argumentsJSON: OhmJSON.string(args))
            let result =
                AgentToolCatalog.replOnlyToolNames.contains(name)
                ? await dispatcher.dispatchFromREPL(call, context: context)
                : await dispatcher.dispatch(call, context: context)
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
        let call = AgentToolCall(name: name, argumentsJSON: OhmJSON.string(arguments))
        let result =
            AgentToolCatalog.replOnlyToolNames.contains(name)
            ? await target.dispatchFromREPL(call, context: context)
            : await target.dispatch(call, context: context)
        return (result.isError, OhmJSON.parseObject(result.contentJSON) ?? [:])
    }

    private static func picture(width: Int, height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test("browser_media answers what is said and one small frame, in Look mode, as an MCP picture")
    func mediaSaysAndShows() async throws {
        let bridge = PersonsTabBridge()
        await bridge.play(
            "video", status: "available", cues: [["at": 1501.4, "text": "the key is \(Self.apiKey)"]],
            frame: try Self.picture(width: 1920, height: 1080))
        let call = AgentToolCall(
            name: "browser_media",
            argumentsJSON: #"{"aroundSeconds":1501,"windowSeconds":5000,"language":"en"}"#)
        let result = await AgentToolDispatcher(bridge: bridge).dispatchFromREPL(
            call, context: AgentPolicyContext(trustDialMode: .look))
        #expect(!result.isError, "\(result.contentJSON)")
        #expect(await bridge.mediaRequests == [.init(around: 1501, window: 600, language: "en", maxChars: 6_000)])
        #expect(await bridge.visible.isEmpty)

        let reply = OhmMCPProtocol.toolCallResult(result)
        let content = try #require(reply["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "text"])
        #expect(content[0]["mimeType"] as? String == "image/jpeg")
        let bytes = try #require(Data(base64Encoded: content[0]["data"] as? String ?? ""))
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 768)
        let answer = try #require(OhmJSON.parseObject(content[1]["text"] as? String ?? ""))
        #expect(answer["frameStatus"] as? String == "attached" && answer["base64JPEG"] == nil)
        #expect(answer["transcriptStatus"] as? String == "available")
        let cue = try #require((answer["cues"] as? [[String: Any]])?.first)
        #expect(cue["at"] as? Int == 1501)
        #expect((cue["text"] as? String)?.hasPrefix("the key is ") == true)
        #expect(!result.contentJSON.contains(Self.apiKey), "What is said is redacted as what is read is.")
    }

    @Test("browser_media still answers when there is no caption, no picture or no frame to be had")
    func mediaDegrades() async throws {
        let bridge = PersonsTabBridge()
        await bridge.play("audio", status: "noCaptionTracks")
        let song = await run("browser_media", on: bridge)
        #expect(!song.isError)
        #expect(song.json["transcriptStatus"] as? String == "noCaptionTracks")
        #expect(song.json["frameStatus"] as? String == "noVideo")
        #expect((song.json["media"] as? [[String: Any]])?.first?["label"] as? String == "Talk")

        for frame in [nil, Data(), Data("not a picture".utf8)] {
            await bridge.play("video", status: "unreadable", frame: frame)
            let covered = await run("browser_media", on: bridge)
            #expect(!covered.isError && covered.json["frameStatus"] as? String == "unavailable")
            #expect(covered.json["base64JPEG"] == nil && covered.json["base64PNG"] == nil)
        }
        let framesTaken = await bridge.reads.count { $0 == "frame" }
        let words = await run("browser_media", ["includeFrame": false], on: bridge)
        #expect(!words.isError && words.json["frameStatus"] == nil)
        #expect(await bridge.reads.count { $0 == "frame" } == framesTaken)
    }

    @Test("browser_media reaches no page in a Private Space, and tells nothing of one taken out meanwhile")
    func mediaKeepsOut() async throws {
        let bridge = PersonsTabBridge()
        await bridge.play(
            "video", status: "available", cues: [["at": 1, "text": "the point"]],
            frame: try Self.picture(width: 64, height: 36))
        let hidden = await run(
            "browser_media", on: bridge, context: AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree))
        #expect(hidden.isError)
        #expect(await bridge.reads.isEmpty)

        await bridge.takeOutDuringNextStep()
        let gone = await run("browser_media", on: bridge)
        #expect(gone.isError && gone.json["cues"] == nil && gone.json["base64JPEG"] == nil)

        // A Space locking mid-flight (even when frame capture fails) must still drop captions and metadata.
        let lockBridge = PersonsTabBridge()
        await lockBridge.play(
            "video", status: "available", cues: [["at": 1, "text": "locked secret"]], frame: nil)
        await lockBridge.lockSpaceDuringNextStep()
        let locked = await run("browser_media", on: lockBridge)
        #expect(locked.isError && locked.json["cues"] == nil && locked.json["base64JPEG"] == nil)

        // Untrusted extreme or negative cue timestamps must clamp cleanly instead of crashing.
        let extremeBridge = PersonsTabBridge()
        await extremeBridge.play(
            "video", status: "available",
            cues: [["at": 1e30, "text": "huge"], ["at": -42, "text": "neg"]],
            frame: nil)
        let extreme = await run("browser_media", ["includeFrame": false], on: extremeBridge)
        #expect(!extreme.isError)
        let cueTimes = (extreme.json["cues"] as? [[String: Any]])?.compactMap { $0["at"] as? Int }
        #expect(cueTimes == [1_000_000_000, 0])
    }

    @Test("browser_repl documents media and transcript helpers")
    func mediaIsFound() async {
        let dispatcher = AgentToolDispatcher(allowedToolNames: AgentToolCatalog.mcpToolNames)
        let search = await dispatcher.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"repl"}"#))
        let desc =
            ((OhmJSON.parseObject(search.contentJSON)?["tools"] as? [[String: Any]])?
                .first { $0["name"] as? String == "browser_repl" }?["description"] as? String) ?? ""
        #expect(desc.contains("media(") && desc.contains("transcript("))
        #expect(OhmJSREPL.helperDocs.contains("media(") && OhmJSREPL.helperDocs.contains("transcript("))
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

    @Test("browser_screenshot forwards clamped width and colorScheme without disturbing live tab")
    func responsiveScreenshotArgsAndBoundary() async throws {
        let bridge = ResilientTestBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let context = AgentPolicyContext(trustDialMode: .look)

        let mobile = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_screenshot",
                argumentsJSON: OhmJSON.string(["width": 390, "colorScheme": "dark", "format": "png"])),
            context: context)
        #expect(!mobile.isError, "\(mobile.contentJSON)")
        let payload = try #require(OhmJSON.parseObject(mobile.contentJSON))
        #expect(payload["engine"] as? String == "webkit")
        #expect(payload["fallbackNote"] as? String == "Hidden copy")
        let first = try #require(await bridge.pictureRequests.last)
        #expect(first.viewportWidth == 390)
        #expect(first.colorScheme == "dark")

        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        _ = try await repl.evaluate(
            "await page.screenshot({selector: 'article', width: 720, format: 'png'})", context: context)
        #expect(await bridge.pictureRequests.last?.selector == "article")
        #expect(await bridge.pictureRequests.last?.viewportWidth == 720)

        // Clamps width into 240...3840.
        _ = await dispatcher.dispatch(
            AgentToolCall(name: "browser_screenshot", argumentsJSON: OhmJSON.string(["width": 100])),
            context: context)
        #expect(await bridge.pictureRequests.last?.viewportWidth == 240)
        _ = await dispatcher.dispatch(
            AgentToolCall(name: "browser_screenshot", argumentsJSON: OhmJSON.string(["width": 9999])),
            context: context)
        #expect(await bridge.pictureRequests.last?.viewportWidth == 3840)

        // Rejects invalid colorScheme cleanly.
        let invalid = await dispatcher.dispatch(
            AgentToolCall(name: "browser_screenshot", argumentsJSON: OhmJSON.string(["colorScheme": "sepia"])),
            context: context)
        #expect(invalid.isError)
        #expect(await bridge.liveMutations.isEmpty)

        // Stub bridges that do not support viewport/theme rendering fail closed instead of silently ignoring options.
        let stub = PersonsTabBridge()
        let stubDispatcher = AgentToolDispatcher(bridge: stub)
        let unsupported = await stubDispatcher.dispatch(
            AgentToolCall(name: "browser_screenshot", argumentsJSON: OhmJSON.string(["width": 390])),
            context: context)
        #expect(unsupported.isError)
    }

    @Test("browser_act resolves selector/role/name and recovers once on stale ref")
    func resilientActResolutionAndRetry() async throws {
        let bridge = ResilientTestBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let context = AgentPolicyContext(
            trustDialMode: .ask, approvalHandler: { _ in true },
            permissions: { AgentPermissions(mode: .handsFree) })

        // Direct selector action without prior snapshot.
        let bySelector = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_act",
                argumentsJSON: OhmJSON.string(["selector": "#save", "action": "click", "returnSnapshot": false])),
            context: context)
        #expect(!bySelector.isError, "\(bySelector.contentJSON)")
        #expect(await bridge.resolvedQueries.last?.selector == "#save")
        #expect(await bridge.actedRefs.last == "g0-f0-e99")

        // Role + name action.
        let byRoleName = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_act",
                argumentsJSON: OhmJSON.string([
                    "role": "button", "name": "Save", "action": "click", "returnSnapshot": false,
                ])),
            context: context)
        #expect(!byRoleName.isError, "\(byRoleName.contentJSON)")
        #expect(await bridge.resolvedQueries.last?.role == "button")
        #expect(await bridge.resolvedQueries.last?.name == "Save")

        // Ambiguous resolution fails cleanly without acting.
        await bridge.setResolveError("Ambiguous match: 2 visible elements match role=\"button\" name=\"Delete\"")
        let beforeActCount = await bridge.actedRefs.count
        let ambiguous = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_act",
                argumentsJSON: OhmJSON.string([
                    "role": "button", "name": "Delete", "action": "click", "returnSnapshot": false,
                ])),
            context: context)
        #expect(ambiguous.isError)
        #expect(ambiguous.contentJSON.contains("Ambiguous"))
        #expect(await bridge.actedRefs.count == beforeActCount)

        // Stale-ref auto-resilience using prior snapshot ref's exact role + name.
        await bridge.setResolveError(nil)
        _ = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"), context: context)
        await bridge.failNextActAsStale()
        let recovered = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_act",
                argumentsJSON: OhmJSON.string(["ref": "e1", "action": "click", "returnSnapshot": false])),
            context: context)
        #expect(!recovered.isError, "\(recovered.contentJSON)")
        #expect(await bridge.resolvedQueries.last?.role == "button")
        #expect(await bridge.resolvedQueries.last?.name == "Save")
        #expect(await bridge.resolvedQueries.last?.isExactName == true)
        #expect(await bridge.actedRefs.last == "g0-f0-e99")
    }

    @Test("A command acts on the refs an earlier one listed, and never numbers the page anew to find one")
    func refsOutliveTheCommandThatListedThem() async throws {
        let bridge = OutlinedBridge()
        let context = AgentPolicyContext(
            trustDialMode: .ask, approvalHandler: { _ in true },
            permissions: { AgentPermissions(mode: .handsFree) })
        func command(_ name: String, _ arguments: [String: Any]) async -> AgentToolResult {
            await AgentToolDispatcher(bridge: bridge).dispatch(
                AgentToolCall(name: name, argumentsJSON: OhmJSON.string(arguments)), context: context)
        }

        // Nothing was outlined before, so nothing can be said to have stayed the same.
        let first = await command("browser_act", ["selector": "input", "action": "fill", "text": "a"])
        let told = try #require(OhmJSON.parseObject(first.contentJSON))
        #expect(told["unchanged"] == nil, "\(first.contentJSON)")
        #expect(told["target"] as? String == #"[e1] textbox "Rule name""#)
        #expect(await bridge.outlines == [true])

        _ = await command("browser_snapshot", ["interactiveOnly": false])
        let filled = await command("browser_act", ["ref": "e2", "action": "fill", "text": "a"])
        #expect(!filled.isError, "\(filled.contentJSON)")
        #expect(OhmJSON.parseObject(filled.contentJSON)?["unchanged"] as? Bool == true)
        #expect(await bridge.acted.last == "g2-f0-e2")
        #expect(await bridge.outlines == [true, false, false])

        let missing = await command("browser_act", ["ref": "e9", "action": "click"])
        #expect(missing.isError && missing.contentJSON.contains("fresh snapshot"), "\(missing.contentJSON)")
        #expect(await bridge.acted.count == 2)
        #expect(await bridge.outlines.count == 3)
    }

    @Test(
        "What a stale ref is found again as is asked about like any other target, and a declined one is left alone",
        arguments: [
            (fallback: ["selector": "#next"], name: "Delete account"),
            (fallback: ["selector": "#next"], name: "Buy now"),
            (fallback: [:], name: "Show details"),
        ])
    func staleRefsAreAuthorizedAgain(fallback: [String: String], name: String) async throws {
        let bridge = ResilientTestBridge()
        await bridge.show(
            .test(index: 1, role: "button", name: "Show details", tag: "button", origin: "https://demo.test"),
            resolvingTo: .test(
                index: 99, generation: 0, role: "button", name: name, tag: "button", origin: "https://demo.test",
                isSubmitLike: true))
        let asked = Mutex<[AgentApprovalRequest]>([])
        let context = AgentPolicyContext(
            trustDialMode: .ask,
            approvalHandler: { request in
                asked.withLock { $0.append(request) }
                return false
            })
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        _ = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"), context: context)
        await bridge.failNextActAsStale()
        let arguments = ["ref": "e1", "action": "click"].merging(fallback) { $1 }
        let result = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: OhmJSON.string(arguments)), context: context)

        #expect(result.isError)
        #expect(await bridge.resolvedQueries.count == 1)
        #expect(await bridge.actedRefs.isEmpty)
        let request = try #require(asked.withLock { $0 }.first)
        #expect(asked.withLock { $0.count } == 1)
        #expect(request.ref == "g0-f0-e99")
        #expect(request.actionSummary.contains(name), "\(request.actionSummary)")
    }

    @Test(
        "A stale ref isn't followed to an element of another origin, even by the query that came with it",
        arguments: [[:], ["selector": "#next"], ["role": "button", "name": "Show details"]])
    func staleRefsStayInTheirOrigin(fallback: [String: String]) async throws {
        let bridge = ResilientTestBridge()
        await bridge.show(
            .test(index: 1, role: "button", name: "Show details", tag: "button", origin: "https://demo.test"),
            resolvingTo: .test(
                index: 99, generation: 0, role: "button", name: "Show details", tag: "button",
                origin: "https://other.test"))
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let context = AgentPolicyContext(
            approvalHandler: { _ in true }, permissions: { AgentPermissions(mode: .handsFree) })
        _ = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"), context: context)
        await bridge.failNextActAsStale()
        let arguments = ["ref": "e1", "action": "click"].merging(fallback) { $1 }
        let result = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: OhmJSON.string(arguments)), context: context)
        #expect(await bridge.resolvedQueries.count == 1)
        #expect(await bridge.actedRefs.isEmpty)
        #expect(result.contentJSON.contains("disconnected from DOM"), "\(result.contentJSON)")
    }

    @Test("Another device sees only the person's tabs with an address to share, and leaves no file behind")
    func remoteServing() async throws {
        let bridge = SharedTabsBridge()
        let pictures = FileManager.default.temporaryDirectory.appending(path: "ohm-remote-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pictures) }
        let dispatcher = AgentToolDispatcher(
            bridge: bridge, picturesDirectory: pictures,
            remote: AgentRemoteServing(maxBatchOutputBytes: 1) { address in
                address.hasPrefix("https:") ? address.components(separatedBy: "?utm_source").first : nil
            })
        let context = AgentPolicyContext(permissions: { AgentPermissions(mode: .handsFree) })
        func call(_ tool: String, _ arguments: [String: Any] = [:]) async -> AgentToolResult {
            await dispatcher.dispatch(
                AgentToolCall(name: tool, argumentsJSON: OhmJSON.string(arguments)), context: context)
        }
        let (webID, fileID, agentID) = (
            bridge.webID.uuidString, bridge.fileID.uuidString, bridge.agentTabID.uuidString
        )

        let tabs = await call("browser_tabs")
        let read = await call("browser_read", ["tabID": webID])
        for result in [tabs, read] {
            #expect(!result.isError, "\(result.contentJSON)")
            #expect(result.contentJSON.contains("https://news.test/story"))
            #expect(!result.contentJSON.contains("utm_source"), "\(result.contentJSON)")
            #expect(!result.contentJSON.contains("Private Plans"), "\(result.contentJSON)")
            #expect(!result.contentJSON.contains("Agent Research"), "\(result.contentJSON)")
        }
        for id in [fileID, String(fileID.prefix(8)), agentID, String(agentID.prefix(8))] {
            let refused = await call("browser_read", ["tabID": id])
            #expect(refused.isError)
            #expect(!refused.contentJSON.contains("Private Plans"))
            #expect(!refused.contentJSON.contains("Agent Research"))
        }
        #expect(await call("browser_open", ["url": "file:///etc/hosts"]).isError)

        // Past what one answer may hold, the rest of the pages aren't read.
        let readsBefore = await bridge.reads
        _ = await call("browser_read", ["tabIDs": [webID, webID, webID]])
        #expect(await bridge.reads == readsBefore + 1)

        // The page that would overfill it is left out too.
        let full = await call("browser_read", ["tabIDs": [webID, webID]])
        #expect(!full.contentJSON.contains("Hello"), "\(full.contentJSON)")

        // What one read may ask for has a limit. The page never hears of more.
        _ = await call("browser_read", ["tabID": webID, "offset": 1_000_000, "maxChars": Int.max])
        #expect(await bridge.lastOptions?.offset == 1_000_000)
        #expect(await bridge.lastOptions?.maxChars == 250_000)
        let readsBeforeLimit = await bridge.reads
        #expect(await call("browser_read", ["tabID": webID, "offset": Int.max]).isError)
        #expect(await bridge.reads == readsBeforeLimit)

        // Refs drawn on a picture would leave what is secret in it uncovered.
        let annotated = await call("browser_screenshot", ["tabID": webID, "annotated": true])
        #expect(annotated.isError)
        #expect(annotated.contentJSON.contains("annotated"), "\(annotated.contentJSON)")
        #expect(await bridge.uncoveredPictures == 0)

        let shot = await call("browser_screenshot", ["tabID": webID, "show": true, "format": "png"])
        #expect(!shot.isError, "\(shot.contentJSON)")
        #expect(shot.contentJSON.contains("base64"))
        #expect(OhmJSON.parseObject(shot.contentJSON)?["path"] == nil)
        #expect(!FileManager.default.fileExists(atPath: pictures.path))
        #expect(await call("browser_screenshot", ["tabID": webID, "format": "pdf"]).isError)
    }

    @Test("Where a read ends is unknown, not a crash, past what a number holds")
    func readEndsWithinNumbers() {
        var options = AgentPageReadOptions()
        options.offset = 12_000
        #expect(options.end(ofReading: 14_000) == 26_000)
        options.offset = .max
        #expect(options.end(ofReading: 1) == nil)
    }

    @Test("ohm act and ohm screenshot CLI flags forward selector/role/name, width, and color-scheme over MCP")
    func cliActAndScreenshotFlags() async throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let ohmBinary = packageRoot.appendingPathComponent(".build/debug/ohm")
        guard FileManager.default.isExecutableFile(atPath: ohmBinary.path) else {
            Issue.record("Expected built ohm CLI at \(ohmBinary.path)")
            return
        }

        let bridge = ResilientTestBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let nonce = OhmUnixMCPServer.generate256BitNonce()
        let socketDir = URL(fileURLWithPath: "/tmp/ohm-c-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(
            at: socketDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let socketURL = socketDir.appendingPathComponent("s.sock")
        let server = OhmUnixMCPServer(
            socketURL: socketURL,
            dispatcher: dispatcher,
            sessionNonce: nonce,
            policyContextProvider: {
                AgentPolicyContext(
                    trustDialMode: .ask, approvalHandler: { _ in true },
                    permissions: { AgentPermissions(mode: .handsFree) })
            })
        try await server.start()
        defer {
            try? FileManager.default.removeItem(at: socketDir)
        }

        func runCLI(_ args: [String]) async throws -> (status: Int32, stdout: String, stderr: String) {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                let out = Pipe()
                let err = Pipe()
                process.executableURL = ohmBinary
                process.arguments = ["--socket", socketURL.path, "--nonce", nonce] + args
                process.standardOutput = out
                process.standardError = err
                process.terminationHandler = { finished in
                    let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    continuation.resume(returning: (finished.terminationStatus, stdout, stderr))
                }
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        do {
            let bySelector = try await runCLI(["act", "--selector", "#save", "click"])
            #expect(bySelector.status == 0, "\(bySelector.stderr)\(bySelector.stdout)")
            #expect(await bridge.resolvedQueries.last?.selector == "#save")

            let byRoleName = try await runCLI(["act", "--role", "button", "--name", "Save", "click"])
            #expect(byRoleName.status == 0, "\(byRoleName.stderr)\(byRoleName.stdout)")
            #expect(await bridge.resolvedQueries.last?.role == "button")
            #expect(await bridge.resolvedQueries.last?.name == "Save")

            await bridge.failNextActAsStale()
            let refWithFallback = try await runCLI(["act", "e1", "--role", "button", "--name", "Save", "click"])
            #expect(refWithFallback.status == 0, "\(refWithFallback.stderr)\(refWithFallback.stdout)")
            #expect(await bridge.actedRefs.last == "g0-f0-e99")

            let outPath = "/tmp/ohm-shot-\(UUID().uuidString.prefix(8)).png"
            defer { try? FileManager.default.removeItem(atPath: outPath) }
            let shot = try await runCLI([
                "screenshot", "--width", "390", "--color-scheme", "dark", "--format", "png", "--out", outPath, "--json",
            ])
            #expect(shot.status == 0, "\(shot.stderr)\(shot.stdout)")
            let lastShot = try #require(await bridge.pictureRequests.last)
            #expect(lastShot.viewportWidth == 390)
            #expect(lastShot.colorScheme == "dark")

            let result = try #require(OhmJSON.parseObject(shot.stdout))
            #expect(result["engine"] as? String == "webkit")
            #expect(result["fallbackNote"] as? String == "Hidden copy")
            for flags in [["--full-page", "--part", "1"], ["--ref", "e1"], ["--selector", "main"]] {
                let capture = try await runCLI(["screenshot", "--out", outPath] + flags)
                #expect(capture.status == 0)
            }
            let requests = await bridge.pictureRequests.suffix(3)
            #expect(requests.first?.fullPage == true)
            #expect(requests.dropFirst().first?.ref == "e1")
            #expect(requests.last?.selector == "main")
            let invalid = try await runCLI(["navigate", "back", "--engine", "chromium"])
            #expect(invalid.status == 2)
            let badPart = try await runCLI(["screenshot", "--full-page", "--part", "0"])
            #expect(badPart.status == 2)

            let badWidth = try await runCLI(["screenshot", "--width", "100"])
            #expect(badWidth.status == 2)
            let badScheme = try await runCLI(["screenshot", "--color-scheme", "sepia"])
            #expect(badScheme.status == 2)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }
}

/// A page on the web, opened from a link with a tracker, a file of this Mac's, and a tab an agent keeps to itself.
private actor SharedTabsBridge: StubOhmBrowserBridge {
    let webID = UUID()
    let fileID = UUID()
    let agentTabID = UUID()
    private(set) var reads = 0
    private(set) var lastOptions: AgentPageReadOptions?
    private(set) var uncoveredPictures = 0

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [
            AgentTabSummary(
                id: webID, title: "Story", urlString: "https://news.test/story?utm_source=mail", isActive: true,
                copiedURLString: "https://news.test/story"),
            AgentTabSummary(id: fileID, title: "Private Plans", urlString: "file:///Users/me/Private%20Plans.html"),
            AgentTabSummary(
                id: agentTabID, title: "Agent Research", urlString: "https://research.test/", isBackground: true,
                isAgentTab: true, isPersons: false, copiedURLString: "https://research.test/"),
        ]
    }
    func activeTabID() async -> UUID? { webID }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        lastOptions = options
        reads += 1
        return AgentPageReadResult(
            title: "Story", url: "https://news.test/story?utm_source=mail", paragraphs: ["Hello"], links: [])
    }
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        uncoveredPictures += 1
        return Data()
    }
    func picture(tabID: UUID, fullPage: Bool, ref: String?, selector: String?) async throws -> BrowserPagePicture {
        BrowserPagePicture(data: Data([0x89, 0x50, 0x4e, 0x47]), title: "Story", address: "https://news.test/story")
    }
}

/// A page whose heading, listed only in a full outline, moves the numbers of what follows it.
private actor OutlinedBridge: StubOhmBrowserBridge {
    let tabID = UUID()
    /// Whether each outline taken left out what can't be acted on.
    private(set) var outlines: [Bool] = []
    private(set) var acted: [String] = []
    private var last: AgentTabOutline?

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [AgentTabSummary(id: tabID, title: "Rules", urlString: "https://demo.test/", isActive: true)]
    }
    func activeTabID() async -> UUID? { tabID }
    func cachedSnapshot(for tabID: UUID) async -> AgentTabOutline? { last }
    private func field(_ index: Int) -> PageRef {
        .test(
            index: index, generation: outlines.count, role: "textbox", name: "Rule name", tag: "input",
            origin: "https://demo.test")
    }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        outlines.append(interactiveOnly)
        let heading = PageRef.test(
            index: 1, generation: outlines.count, role: "heading", name: "Create", tag: "h1",
            origin: "https://demo.test")
        let refs = interactiveOnly ? [field(1)] : [heading, field(2)]
        let result = AgentSnapshotResult(
            tree: refs.map { "[e\($0.elementIndex)] \($0.role) \"\($0.name)\"" }.joined(separator: "\n"), diff: "",
            generation: outlines.count, url: "https://demo.test/", title: "Rules", refsCount: refs.count, refs: refs)
        last = AgentTabOutline(snapshot: result, interactiveOnly: interactiveOnly)
        return result
    }
    func resolveRef(_ query: AgentElementQuery, in tabID: UUID) async throws -> PageRef { field(1) }
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        acted.append(ref)
        return AgentActResult(ok: true, ref: ref, action: action)
    }
}

private actor ResilientTestBridge: StubOhmBrowserBridge {
    struct PictureRequest: Sendable {
        let viewportWidth: Int?
        let colorScheme: String?
        let fullPage: Bool
        let ref: String?
        let selector: String?
    }
    let tabID = UUID()
    private(set) var pictureRequests: [PictureRequest] = []
    private(set) var resolvedQueries: [AgentElementQuery] = []
    private(set) var actedRefs: [String] = []
    private(set) var liveMutations: [String] = []
    private var resolveError: String?
    private var staleOnce = false
    private var listed = PageRef.test(
        index: 1, role: "button", name: "Save", tag: "button", origin: "https://demo.test", isSubmitLike: true)
    private var resolved = PageRef.test(
        index: 99, generation: 0, role: "button", name: "Save", tag: "button", origin: "https://demo.test",
        isSubmitLike: true)

    /// The outline lists `listed`, and looking an element up finds `resolved`.
    func show(_ listed: PageRef, resolvingTo resolved: PageRef) { (self.listed, self.resolved) = (listed, resolved) }
    func setResolveError(_ message: String?) { resolveError = message }
    func failNextActAsStale() { staleOnce = true }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [AgentTabSummary(id: tabID, title: "Demo", urlString: "https://demo.test/", isActive: true)]
    }
    func activeTabID() async -> UUID? { tabID }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        AgentSnapshotResult(
            tree: "[e1] button \"\(listed.name)\"", diff: "", generation: 1, url: "https://demo.test/", title: "Demo",
            refsCount: 1, refs: [listed])
    }
    func resolveRef(_ query: AgentElementQuery, in tabID: UUID) async throws -> PageRef {
        resolvedQueries.append(query)
        if let resolveError { throw BrowserBridgeError.scriptError(resolveError) }
        return resolved
    }
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        if staleOnce {
            staleOnce = false
            return AgentActResult(ok: false, ref: ref, action: action, detail: "Element is disconnected from DOM")
        }
        actedRefs.append(ref)
        liveMutations.append("act:\(ref)")
        return AgentActResult(ok: true, ref: ref, action: action)
    }
    func picture(
        tabID: UUID, fullPage: Bool, ref: String?, selector: String?, viewportWidth: Int?, colorScheme: String?
    ) async throws -> BrowserPagePicture {
        pictureRequests.append(
            PictureRequest(
                viewportWidth: viewportWidth, colorScheme: colorScheme, fullPage: fullPage, ref: ref, selector: selector
            ))
        return BrowserPagePicture(
            data: Data([0x89, 0x50, 0x4e, 0x47]), title: "Demo", address: "https://demo.test/", engine: "webkit",
            fallbackNote: "Hidden copy")
    }
}

private actor SearchFallbackBridge: StubOhmBrowserBridge {
    private(set) var openedURLs: [URL] = []
    private(set) var closedIDs: [UUID] = []
    private let searchURL: URL
    private let readResult: AgentPageReadResult

    init(searchURL: URL, readResult: AgentPageReadResult) {
        self.searchURL = searchURL
        self.readResult = readResult
    }

    func searchAddress(for query: String) async -> URL? { searchURL }
    func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary {
        openedURLs.append(url)
        return AgentTabSummary(
            id: UUID(), title: "Search", urlString: url.absoluteString, isBackground: true, isHiddenCopy: true)
    }
    func closeTab(id: UUID) async -> Bool {
        closedIDs.append(id)
        return true
    }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult { readResult }
}

@Suite("browser_search hidden copy fallback")
struct SearchFallbackTests {
    @Test("Refused search uses default engine hidden copy, closes it, and skips in Private Space or same endpoint")
    func fallbackReadsAndClosesAndRespectsBoundaries() async throws {
        let searchPage = URL(string: "https://search.example/search?q=swift+testing")!
        let read = AgentPageReadResult(
            title: "Search",
            url: searchPage.absoluteString,
            paragraphs: [
                "Swift Testing Docs",
                "Write expressive tests with #expect macros and suites.",
                "Forum thread on Swift concurrency tips",
            ],
            links: [
                AgentPageLink(text: "Next page", url: "https://search.example/search?q=swift&page=2"),
                AgentPageLink(text: "Swift Testing Docs", url: "https://developer.apple.com/documentation/testing"),
                AgentPageLink(text: "Forum thread", url: "https://forums.swift.org/t/testing"),
            ])
        let bridge = SearchFallbackBridge(searchURL: searchPage, readResult: read)
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        await dispatcher.setSearchRunner { queries, _, _, _, _ in
            queries.map {
                BrowserFetchService.SearchResponse(query: $0, hits: [], fetched: nil, error: "Search HTTP 202")
            }
        }
        let publicContext = AgentPolicyContext(
            isPrivateSpace: false, permissions: { AgentPermissions(mode: .handsFree) })
        let firstResult = await dispatcher.dispatch(
            AgentToolCall(
                id: "s1", name: "browser_search",
                argumentsJSON: #"{"query":"swift testing","fetchTop":0,"limit":5}"#),
            context: publicContext)
        #expect(!firstResult.isError, "\(firstResult.contentJSON)")
        let raw = firstResult.contentJSON
        let data = try #require(raw.data(using: .utf8))
        let decoded = try JSONDecoder().decode(BrowserFetchService.SearchResponse.self, from: data)
        #expect(decoded.error == nil)
        #expect(decoded.hits.count == 2)
        #expect(decoded.hits[0].url == "https://developer.apple.com/documentation/testing")
        #expect(decoded.hits[0].snippet.contains("#expect"))
        #expect(await bridge.openedURLs == [searchPage])
        #expect(await bridge.closedIDs.count == 1)

        // Private Space must not open a hidden copy.
        let privateBridge = SearchFallbackBridge(searchURL: searchPage, readResult: read)
        let privateDispatcher = AgentToolDispatcher(bridge: privateBridge)
        await privateDispatcher.setSearchRunner { queries, _, _, _, _ in
            queries.map {
                BrowserFetchService.SearchResponse(query: $0, hits: [], fetched: nil, error: "Search HTTP 202")
            }
        }
        let privateContext = AgentPolicyContext(
            isPrivateSpace: true, permissions: { AgentPermissions(mode: .handsFree) })
        let privateResult = await privateDispatcher.dispatch(
            AgentToolCall(
                id: "s2", name: "browser_search",
                argumentsJSON: #"{"query":"swift testing","fetchTop":0}"#),
            context: privateContext)
        #expect(privateResult.isError)
        #expect(await privateBridge.openedURLs.isEmpty)

        // Same refused endpoint (lite.duckduckgo.com) must not retry in a hidden copy.
        let sameEndpoint = URL(string: "https://lite.duckduckgo.com/lite/?q=swift")!
        let sameBridge = SearchFallbackBridge(searchURL: sameEndpoint, readResult: read)
        let sameDispatcher = AgentToolDispatcher(bridge: sameBridge)
        await sameDispatcher.setSearchRunner { queries, _, _, _, _ in
            queries.map {
                BrowserFetchService.SearchResponse(query: $0, hits: [], fetched: nil, error: "Search HTTP 202")
            }
        }
        _ = await sameDispatcher.dispatch(
            AgentToolCall(
                id: "s3", name: "browser_search",
                argumentsJSON: #"{"query":"swift","fetchTop":0}"#),
            context: publicContext)
        #expect(await sameBridge.openedURLs.isEmpty)

        // Robot check returns the original error plus a plain browser_open suggestion.
        let captchaRead = AgentPageReadResult(
            title: "Check",
            url: searchPage.absoluteString,
            paragraphs: ["Our systems have detected unusual traffic from your computer network."],
            links: [])
        let captchaBridge = SearchFallbackBridge(searchURL: searchPage, readResult: captchaRead)
        let captchaDispatcher = AgentToolDispatcher(bridge: captchaBridge)
        await captchaDispatcher.setSearchRunner { queries, _, _, _, _ in
            queries.map {
                BrowserFetchService.SearchResponse(query: $0, hits: [], fetched: nil, error: "Search HTTP 202")
            }
        }
        let captchaResult = await captchaDispatcher.dispatch(
            AgentToolCall(
                id: "s4", name: "browser_search",
                argumentsJSON: #"{"query":"swift testing","fetchTop":0}"#),
            context: publicContext)
        #expect(!captchaResult.isError, "\(captchaResult.contentJSON)")
        let captchaRaw = captchaResult.contentJSON
        let captchaDecoded = try JSONDecoder().decode(
            BrowserFetchService.SearchResponse.self, from: try #require(captchaRaw.data(using: .utf8)))
        #expect(captchaDecoded.hits.isEmpty)
        #expect(captchaDecoded.error?.contains("Search HTTP 202") == true)
        #expect(captchaDecoded.error?.contains("browser_open") == true)
        #expect(await captchaBridge.closedIDs.count == 1)
    }
}
