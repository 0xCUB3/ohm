import CryptoKit
import Foundation
import OhmCore
import OhmMemory
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// A browser whose background tabs stay open until closed, and which records what reaches other apps.
private actor ScriptBridge: OhmBrowserBridge {
    nonisolated let visible = AgentTabSummary(
        id: UUID(), title: "Mail", urlString: "https://mail.example.com/", isActive: true)
    private(set) var opened: [AgentTabSummary] = []
    private(set) var closed: [UUID] = []
    private(set) var settled: [UUID] = []
    private(set) var acts: [(tabID: UUID, ref: String, clearFirst: Bool)] = []
    private(set) var computerCalls: [(action: String, arguments: [String: JSONValue])] = []
    /// Without the looks that follow an action.
    var computerActions: [String] { computerCalls.map(\.action).filter { $0 != "tree" } }
    private let openDelay: Duration
    private let computerReply: String
    private var onComputer: (@Sendable (String) async throws -> Void)?

    init(openDelay: Duration = .zero, computerReply: String = #"{"ok":true}"#) {
        self.openDelay = openDelay
        self.computerReply = computerReply
    }

    var leaked: Int { opened.filter { !closed.contains($0.id) }.count }

    /// Polls for a cleanup that finishes after `evaluate` has reported its timeout.
    func waitUntilClosed(_ count: Int) async -> Bool {
        for _ in 0..<200 where closed.count < count { try? await Task.sleep(for: .milliseconds(10)) }
        return closed.count == count && leaked == 0
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [visible] + opened.filter { !closed.contains($0.id) }
    }
    func activeTabID() async -> UUID? { visible.id }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        try? await Task.sleep(for: openDelay)
        if url.host == "down.example.com" { throw BrowserBridgeError.navigationFailed(url.absoluteString) }
        let tab = AgentTabSummary(
            id: UUID(), title: url.host ?? "", urlString: url.absoluteString, isBackground: background)
        opened.append(tab)
        return tab
    }
    func closeTab(id: UUID) async -> Bool {
        closed.append(id)
        return true
    }
    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async { settled.append(tabID) }
    func focusTab(id: UUID) async -> Bool { true }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        AgentSnapshotResult(tree: "", diff: "", generation: 1, url: "", title: "", refsCount: 0)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        AgentPageReadResult(title: "", url: "", paragraphs: ["One", "Two"], links: [])
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult {
        acts.append((tabID, ref, clearFirst))
        return AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data() }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        ([visible] + opened).first { $0.id == tabID }?.title ?? ""
    }
    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String {
        computerCalls.append((action, arguments))
        try await onComputer?(action)
        return computerReply
    }
    func setOnComputer(_ action: @escaping @Sendable (String) async throws -> Void) { onComputer = action }
}

private func temporaryHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(
        "ohm-home-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// MARK: - CLI Link and Agent Skill

@Suite("CLI link and agent skill installer")
struct ExternalCLISetupAndScriptTests {
    private func states(_ statuses: [ManagedSkillTargetStatus]) -> [String: ManagedSkillTargetStatus.State] {
        Dictionary(uniqueKeysWithValues: statuses.map { ($0.id, $0.state) })
    }

    @Test("The CLI link replaces and removes only Ohm's own links")
    func foreignSymlinkIsKept() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])
        let link = home.appendingPathComponent(".local/bin/ohm").path
        let bundled = home.appendingPathComponent("Ohm.app/Contents/Helpers/ohm").path
        try fm.createDirectory(
            atPath: home.appendingPathComponent(".local/bin").path, withIntermediateDirectories: true)

        // A resistor calculator called `ohm`, and another vendor's app whose name only starts like Ohm's.
        let impostor = home.appendingPathComponent("Ohm9.app/Contents")
        try fm.createDirectory(at: impostor, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "com.example.ohm9"] as NSDictionary).write(
            to: impostor.appendingPathComponent("Info.plist"))
        for foreign in [
            "/opt/tools/ohm", "/Applications/OhmForce.app/Contents/MacOS/ohm", impostor.path + "/Helpers/ohm",
        ] {
            try fm.createSymbolicLink(atPath: link, withDestinationPath: foreign)
            #expect(setup.cliSymlinkStatus(expectedTarget: bundled) == .foreign(foreign))
            #expect(throws: ExternalAgentSetupError.pathOccupied(link)) { try setup.installCLISymlink(from: bundled) }
            #expect(try !setup.removeCLISymlink(from: bundled))
            #expect(try fm.destinationOfSymbolicLink(atPath: link) == foreign)
            try fm.removeItem(atPath: link)
        }

        try Data("mine".utf8).write(to: URL(fileURLWithPath: link))
        #expect(try !setup.removeCLISymlink(from: bundled))
        #expect(try String(contentsOfFile: link, encoding: .utf8) == "mine")
        try fm.removeItem(atPath: link)

        try fm.createSymbolicLink(atPath: link, withDestinationPath: "/Volumes/Old/Ohm.app/Contents/Helpers/ohm")
        #expect(
            setup.cliSymlinkStatus(expectedTarget: bundled)
                == .linkedElsewhere("/Volumes/Old/Ohm.app/Contents/Helpers/ohm"))
        #expect(try setup.installCLISymlink(from: bundled) == .linked)
        #expect(try fm.contentsOfDirectory(atPath: home.appendingPathComponent(".local/bin").path) == ["ohm"])
        #expect(try setup.removeCLISymlink(from: bundled))
        #expect(setup.cliSymlinkStatus(expectedTarget: bundled) == .missing)
    }

    @Test("The skill installs and updates Ohm's copy, and never touches an edited or deleted one")
    func skillLifecycle() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let agents: Set<ExternalAgentClient> = [.claude, .codex]
        func install() throws -> [String: ManagedSkillTargetStatus.State] {
            states(try ExternalAgentSetup.installSkillsAuto(homeDirectory: home, detectedAgents: agents))
        }
        let claude = home.appendingPathComponent(".claude/skills/ohm/SKILL.md")
        let codex = home.appendingPathComponent(".codex/skills/ohm/SKILL.md")
        let shared = home.appendingPathComponent(".agents/skills/ohm/SKILL.md")
        let manifest = home.appendingPathComponent("Library/Application Support/Ohm/cli-skills-manifest.json")

        #expect(
            try install() == [
                "agents": .installed, "claude": .installed, "codex": .installed, "antigravity": .agentNotDetected,
            ])
        #expect(FileManager.default.fileExists(atPath: shared.path))
        let skill = try String(contentsOf: claude, encoding: .utf8)
        #expect(skill.hasPrefix("---\nname: ohm\ndescription: "))
        #expect(skill.contains("ohm browse script") && skill.contains("ohm computer") && skill.contains("ohm snapshot"))

        // An older copy Ohm wrote: its recorded digest matches the file, but not today's skill.
        let older = Data("older skill".utf8)
        try older.write(to: claude)
        let record = try String(contentsOf: manifest, encoding: .utf8)
        let digest = sha256(older)
        let current = sha256(Data(skill.utf8))
        try record.replacingOccurrences(of: current, with: digest).write(
            to: manifest, atomically: true, encoding: .utf8)
        let before = ExternalAgentSetup.skillsStatus(homeDirectory: home, detectedAgents: agents)
        #expect(states(before)["claude"] == .stale)
        #expect(try install()["claude"] == .installed)
        #expect(try String(contentsOf: claude, encoding: .utf8) == skill)

        try Data("my own notes".utf8).write(to: claude)
        try FileManager.default.removeItem(at: codex)
        #expect(
            try install() == [
                "agents": .installed, "claude": .edited, "codex": .removedByUser, "antigravity": .agentNotDetected,
            ])
        #expect(
            try install() == [
                "agents": .installed, "claude": .edited, "codex": .removedByUser, "antigravity": .agentNotDetected,
            ])
        #expect(try String(contentsOf: claude, encoding: .utf8) == "my own notes")
        #expect(!FileManager.default.fileExists(atPath: codex.path))

        // Without a readable record, a deleted copy can't be told from a new one, so nothing is written.
        try Data("{".utf8).write(to: manifest)
        #expect(throws: ExternalAgentSetupError.self) { try install() }
        #expect(!FileManager.default.fileExists(atPath: codex.path))
    }

    @Test("The person's own skill folders and symlinks are reported as foreign and left alone")
    func foreignSkillFolders() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let own = home.appendingPathComponent(".claude/skills/ohm")
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: own.appendingPathComponent("notes.md"))
        // A skills folder kept in a dotfiles repository.
        let dotfiles = home.appendingPathComponent("dotfiles/skills")
        try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent(".codex/skills"), withDestinationURL: dotfiles)

        let result = try ExternalAgentSetup.installSkillsAuto(homeDirectory: home, detectedAgents: [.claude, .codex])
        #expect(
            states(result) == [
                "agents": .installed, "claude": .foreign, "codex": .foreign, "antigravity": .agentNotDetected,
            ])
        #expect(try fm.contentsOfDirectory(atPath: own.path) == ["notes.md"])
        #expect(try fm.contentsOfDirectory(atPath: dotfiles.path).isEmpty)
    }

    @Test("skillsStatus writes nothing and skips agents that aren't installed")
    func statusIsReadOnly() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let statuses = ExternalAgentSetup.skillsStatus(homeDirectory: home, detectedAgents: [.claude])
        #expect(
            states(statuses) == [
                "agents": .notInstalled, "claude": .notInstalled, "codex": .agentNotDetected,
                "antigravity": .agentNotDetected,
            ])
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }

    // MARK: - Parsing

    @Test("browse, computer and skills arguments parse, and malformed ones are refused")
    func parsing() throws {
        #expect(OhmCLIArgParser.routeTopLevel(["browse", "script"]) == .subcommand("browse", ["script"]))
        #expect(OhmCLIArgParser.routeTopLevel(["computer", "apps"]) == .subcommand("computer", ["apps"]))

        #expect(try OhmCLIArgParser.parseBrowse(["script"]) == OhmCLIBrowseScript(source: .stdin))
        let script = try OhmCLIArgParser.parseBrowse(["script", "--close", "-e", "-1"])
        #expect(script == OhmCLIBrowseScript(source: .code("-1"), closesTabs: true))
        #expect(try OhmCLIArgParser.parseBrowse(["script", "--file", "a.js"]).source == .file("a.js"))
        for bad in [[], ["run"], ["script", "-e"], ["script", "1+1"], ["script", "-e", "1", "--file", "a.js"]] {
            #expect(throws: AgentSessionRegistryError.self, "\(bad)") { try OhmCLIArgParser.parseBrowse(bad) }
        }
        #expect(OhmCLIBrowseScript.splitReply("a\nb\n[1]").logs == "a\nb")
        #expect(OhmCLIBrowseScript.splitReply("a\nb\n[1]").valueJSON == "[1]")

        let click = try OhmCLIArgParser.parseComputer(
            ["click", "--app", "Notes", "--x", "-12.5", "--y", "40", "--modifiers", "cmd,shift"])
        #expect(click.action == .click)
        #expect(
            click.arguments == [
                "app": .string("Notes"), "x": .number(-12.5), "y": .number(40),
                "modifiers": .array([.string("command"), .string("shift")]),
            ])
        #expect(click.toolArguments["action"] as? String == "click")
        #expect(
            try OhmCLIArgParser.parseComputer(["tree", "--bundle-id", "com.apple.Notes", "--max-nodes", "9999"])
                .arguments["maxNodes"] == .number(9_999))
        for bad in [
            [], ["drag"], ["tree"], ["click", "--app", "Notes", "--x", "1"], ["type", "--app", "Notes"],
            ["tree", "--app", "Notes", "--pid", "x"], ["apps", "--all", "1"], ["key", "--app", "Notes", "--key"],
        ] {
            #expect(throws: (any Error).self, "\(bad)") { try OhmCLIArgParser.parseComputer(bad) }
        }

        #expect(try OhmCLIArgParser.parseSkills(["install"]) == .installAuto)
        #expect(try OhmCLIArgParser.parseSkills(["install", "--auto"]) == .installAuto)
        #expect(try OhmCLIArgParser.parseSkills(["status", "--json"]) == .status(asJSON: true))
        #expect(throws: AgentSessionRegistryError.self) { try OhmCLIArgParser.parseSkills(["install", "--bogus"]) }
    }
}

// MARK: - Script Tabs

@Suite("withTab, withTabs and closeTabsOnExit")
struct ScriptOwnedTabTests {
    @Test("withTab loads its own tab, binds every call to it, and closes it")
    func withTabBindsAndCloses() async throws {
        let bridge = ScriptBridge()
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
        let result = try await repl.evaluate(
            """
            await withTab('https://a.example.com/', async (p) => {
              await p.fill('e1', 'hi');
              return [await p.title(), await p.text()];
            })
            """)
        #expect(result.valueJSON == #"["a.example.com","One\n\nTwo"]"#)
        let tab = try #require(await bridge.opened.first)
        #expect(tab.isBackground)
        #expect(await bridge.settled == [tab.id])
        #expect(await bridge.acts.map(\.tabID) == [tab.id])
        #expect(await bridge.acts.map(\.clearFirst) == [true])
        #expect(await bridge.closed == [tab.id])
    }

    @Test("withTab closes its tab when the function throws")
    func withTabClosesOnError() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        await #expect(throws: OhmJSREPLError.jsException("Error: boom")) {
            try await repl.evaluate("await withTab('https://a.example.com/', () => { throw new Error('boom') })")
        }
        #expect(await bridge.waitUntilClosed(1))
        #expect(await dispatcher.attachedTabIDs.isEmpty)
    }

    @Test(
        "A timeout closes the script's tabs, including one still opening",
        arguments: [
            (0, "await withTab('https://a.example.com/', () => sleep(5000))"),
            (1200, "await withTab('https://a.example.com/', () => sleep(5000))"),
            (1200, "closeTabsOnExit(); await openBackgroundTab('https://a.example.com/')"),
        ])
    func timeoutClosesTabs(openDelayMs: Int, script: String) async throws {
        let bridge = ScriptBridge(openDelay: .milliseconds(openDelayMs))
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 0.8)
        await #expect(throws: OhmJSREPLError.self) { try await repl.evaluate(script) }
        #expect(await bridge.waitUntilClosed(1))
    }

    @Test("withTabs keeps the order of its URLs and reports a failed page without losing the others")
    func withTabsOrderAndErrors() async throws {
        let bridge = ScriptBridge()
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
        let hosts = ["a", "b", "down", "c", "d", "e"]
        let urls = hosts.map { "'https://\($0).example.com/'" }.joined(separator: ",")
        let result = try await repl.evaluate("await withTabs([\(urls)], (p) => p.title())")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(result.valueJSON.utf8)) as? [Any])
        #expect(rows.map { $0 as? String } == ["a", "b", nil, "c", "d", "e"].map { $0.map { "\($0).example.com" } })
        #expect((rows[2] as? [String: String])?["url"] == "https://down.example.com/")
        #expect(await bridge.opened.count == 5)
        #expect(await bridge.leaked == 0)
    }

    @Test("ohm browse script --close closes the tabs a script opened; without it they stay")
    func closeTabsOnExit() async throws {
        for closes in [true, false] {
            let bridge = ScriptBridge()
            let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
            let script = OhmCLIBrowseScript(source: .stdin, closesTabs: closes)
            let result = try await repl.evaluate(
                script.wrapped(
                    """
                    const tab = await openBackgroundTab('https://a.example.com/')
                    await openAll(['https://b.example.com/', 'https://c.example.com/'])
                    await tab.title()
                    """))
            #expect(result.valueJSON == #""a.example.com""#)
            #expect(await bridge.opened.count == 3)
            #expect(await bridge.leaked == (closes ? 0 : 3))
        }
    }

    @Test("A script's tab stays open while a person is driving")
    func humanTakeoverKeepsTab() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        let run = Task { try await repl.evaluate("await withTab('https://a.example.com/', () => sleep(5000))") }
        for _ in 0..<800 where await bridge.settled.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await !bridge.settled.isEmpty)
        await dispatcher.humanTakeover()
        _ = await run.result
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bridge.leaked == 1)
    }
}

// MARK: - Computer Use

@Suite("computer tool gate")
struct ComputerToolGateTests {
    private func call(_ arguments: [String: Any]) -> AgentToolCall {
        AgentToolCall(name: "computer", argumentsJSON: OhmJSON.string(arguments))
    }

    @Test("Off by default, and never in a Private Space, directly or from the REPL")
    func offAndPrivate() async throws {
        #expect(!AgentPolicyContext().computerUseEnabled)
        for (context, reason) in [
            (AgentPolicyContext(trustDialMode: .handsFree), "Computer use is off"),
            (
                AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree, computerUseEnabled: true),
                AgentDispatchError.privateSpaceReadBlocked.description
            ),
            (AgentPolicyContext(trustDialMode: .look, computerUseEnabled: true), "is not allowed in Read only mode"),
        ] {
            let bridge = ScriptBridge()
            let dispatcher = AgentToolDispatcher(bridge: bridge)
            let direct = await dispatcher.dispatch(call(["action": "apps"]), context: context)
            #expect(direct.isError && direct.contentJSON.contains(reason), "\(direct.contentJSON)")
            #expect(
                reason != "Computer use is off"
                    || OhmSocketClient.toolErrorMessage(direct.contentJSON).hasPrefix("Computer use is off."))
            let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
            await #expect(throws: OhmJSREPLError.self) {
                try await repl.evaluate("await computer('tree', { app: 'Notes' })", context: context)
            }
            #expect(await bridge.computerCalls.isEmpty)
        }
    }

    @Test("Reads run once enabled; actions ask first, and a refusal never reaches the app")
    func approval() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let asked = Mutex<[AgentApprovalRequest]>([])
        func context(_ answer: Bool) -> AgentPolicyContext {
            AgentPolicyContext(
                computerUseEnabled: true,
                approvalHandler: { request in
                    asked.withLock { $0.append(request) }
                    return answer
                })
        }
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        #expect(try await repl.evaluate("(await computer('apps')).ok", context: context(false)).valueJSON == "true")
        #expect(asked.withLock { $0.isEmpty })

        let type = call(["action": "type", "app": "Notes", "bundleId": "com.apple.Notes", "text": "hello"])
        #expect(await dispatcher.dispatch(type, context: context(false)).isError)
        #expect(await bridge.computerCalls.map(\.action) == ["apps"])
        // A no holds until the person asks for something new.
        #expect(await dispatcher.dispatch(type, context: context(true)).isError)
        await dispatcher.resetScopeForNewRun()
        #expect(await !dispatcher.dispatch(type, context: context(true)).isError)
        #expect(await bridge.computerActions == ["apps", "type"])
        let request = try #require(asked.withLock { $0.last })
        #expect(request.computer?.app == ComputerApp(name: "Notes", bundleID: "com.apple.Notes"))
        #expect(request.domain.isEmpty)

        // Stop ends computer use too.
        await dispatcher.stopComputerUse()
        #expect(await dispatcher.dispatch(call(["action": "tree", "app": "Notes"]), context: context(true)).isError)
        #expect(await bridge.computerActions.count == 2)
    }

    @Test("Protected apps are refused, and apps that run commands ask in Full Access while that switch is off")
    func protectedApps() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let handsFree = AgentPolicyContext(trustDialMode: .handsFree, computerUseEnabled: true)
        for target in [
            ["app": "Ohm"], ["bundleId": "app.ohm.browser"], ["app": "/System/Applications/Passwords.app"],
            ["app": "Notes", "bundleId": "com.1password.1password"], ["app": "com.apple.keychainaccess"],
        ] {
            let result = await dispatcher.dispatch(call(target.merging(["action": "tree"]) { $1 }), context: handsFree)
            #expect(
                result.isError && result.contentJSON.contains("Computer use never reaches Ohm itself"), "\(target)")
        }
        for target in [["app": "Terminal"], ["app": "Notes", "bundleId": "com.googlecode.iterm2"]] {
            let result = await dispatcher.dispatch(
                call(target.merging(["action": "type", "text": "ls"]) { $1 }), context: handsFree)
            #expect(result.isError && result.contentJSON.contains("Approval required"), "\(target)")
        }
        #expect(await bridge.computerCalls.isEmpty)
        // An app is used only once someone who can answer allows it, whatever the mode.
        let click = call(["action": "click", "app": "Notes", "ref": "e5"])
        #expect(await dispatcher.dispatch(click, context: handsFree).isError)
        #expect(await bridge.computerCalls.isEmpty)
    }

    @Test("Steps ask once and list every step, stay in their app, and end at a failure or a stop")
    func steps() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let asked = Mutex<[AgentApprovalRequest]>([])
        let context = AgentPolicyContext(
            computerUseEnabled: true,
            approvalHandler: { request in
                asked.withLock { $0.append(request) }
                return true
            })
        func steps(_ list: [[String: Any]]) -> AgentToolCall {
            call(["action": "steps", "app": "Notes", "steps": list])
        }
        let list: [[String: Any]] = [
            ["action": "click", "ref": "c1", "bundleId": "com.apple.Terminal"], ["action": "type", "text": "hello"],
            ["action": "tree"],
        ]
        #expect(await !dispatcher.dispatch(steps(list), context: context).isError)
        #expect(await bridge.computerActions == ["click", "type"])
        #expect(await bridge.computerCalls.allSatisfy { $0.arguments["app"] == .string("Notes") })
        #expect(await bridge.computerCalls.allSatisfy { $0.arguments["bundleId"] == nil })
        let requests = asked.withLock { $0 }
        #expect(requests.count == 1)
        #expect(requests.first?.detail?.contains("2. Type “hello”") == true)

        for bad: [[String: Any]] in [[], [["action": "steps"]], [["action": "apps"]], [["action": "click"]]] {
            #expect(await dispatcher.dispatch(steps(bad), context: context).isError)
        }
        #expect(await bridge.computerActions.count == 2)

        await bridge.setOnComputer { if $0 == "type" { throw BrowserBridgeError.scriptError("gone") } }
        let failed = await dispatcher.dispatch(steps(list + [["action": "key", "key": "Tab"]]), context: context)
        #expect(failed.contentJSON.contains("Step 2 of 4"))
        #expect(await bridge.computerActions.count == 4)

        await bridge.setOnComputer { _ in await dispatcher.stopComputerUse() }
        #expect(await dispatcher.dispatch(steps(Array(list.reversed())), context: context).isError)
        #expect(await bridge.computerActions.count == 4)
    }

    @Test("A screenshot is saved as a private file, and its image never enters the reply")
    func screenshot() async throws {
        let directory = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = Data("png".utf8)
        let bridge = ScriptBridge(
            computerReply: OhmJSON.string(["base64PNG": image.base64EncodedString(), "width": 10]))
        let dispatcher = AgentToolDispatcher(bridge: bridge, artifactsDirectory: directory)
        let result = await dispatcher.dispatch(
            call(["action": "screenshot", "app": "Notes", "picture": true]),
            context: AgentPolicyContext(computerUseEnabled: true, approvalHandler: { _ in true }))
        let reply = try #require(OhmJSON.parseObject(result.contentJSON))
        #expect(reply["base64PNG"] == nil && reply["width"] as? Int == 10)
        let path = try #require(reply["path"] as? String)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == image)
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }
}
