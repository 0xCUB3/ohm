import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// A site, or none, signed out or in, and a search, for a chat that works in a project folder.
private actor ProjectBridge: StubOhmBrowserBridge {
    let tabID = UUID()
    var url = "about:blank"
    var pages: [String: (text: String, links: [AgentPageLink])] = [:]
    private(set) var asked: [AgentApprovalRequest] = []

    func ask(_ request: AgentApprovalRequest) { asked.append(request) }
    func set(_ address: String, _ text: String, links: [AgentPageLink] = []) { pages[address] = (text, links) }
    private var summary: AgentTabSummary { AgentTabSummary(id: tabID, title: "Page", urlString: url, isAgentTab: true) }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { [summary] }
    func activeTabID() async -> UUID? { tabID }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        self.url = url.absoluteString
        return summary
    }
    func closeTab(id: UUID) async -> Bool { true }
    func focusTab(id: UUID) async -> Bool { true }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { true }
    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        self.url = url?.absoluteString ?? self.url
        return summary
    }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        AgentSnapshotResult(tree: "", diff: "", generation: 1, url: url, title: "Page", refsCount: 0)
    }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        AgentPageReadResult(
            title: "Page", url: url, paragraphs: [pages[url]?.text ?? ""], links: pages[url]?.links ?? [])
    }
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
}

@Suite("What reading a project's own files and signed-out pages asks of the person")
struct ProjectFileScopeTests {
    private static let passage =
        "Two pointers clicked for me once I drew both ends of the array and moved the shorter side in first."
    private static let tracker = """
        # Study
        Next: https://leetcode.com/problems/container-with-most-water/ and neetcode.io/roadmap.
        \(passage)
        """
    private static let practice = "https://leetcode.com/problems/container-with-most-water/"

    private struct Chat {
        let bridge = ProjectBridge()
        let dispatcher: AgentToolDispatcher
        let context: AgentPolicyContext
        let folder: URL

        init(_ file: String) async throws {
            folder = URL(filePath: "/tmp/ohm-ws-\(UUID().uuidString.prefix(8))/home/study")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try file.write(to: folder.appending(path: "STUDY.md"), atomically: true, encoding: .utf8)
            let store = InMemoryWorkspaceApprovalStore()
            let service = OhmWorkspaceService(
                projectsRoot: folder.appending(path: "made"), searchRoots: [], approvalStore: store,
                homeDirectory: folder.deletingLastPathComponent())
            dispatcher = AgentToolDispatcher(bridge: bridge, workspaceService: service)
            let bridge = bridge
            context = AgentPolicyContext(
                trustDialMode: .ask,
                approvalHandler: {
                    await bridge.ask($0)
                    return false
                }, permissions: { AgentPermissions(mode: .ask) })
            _ = await service.approveUserSelectedFolder(folder.path)
            #expect(await service.setPreboundWorkspace(folder.path) != nil)
            await dispatcher.resetScopeForNewRun(personWords: "quiz me", personRequest: "quiz me")
        }

        @discardableResult
        func call(_ name: String, _ arguments: [String: Any]) async -> AgentToolResult {
            await dispatcher.dispatch(
                AgentToolCall(name: name, argumentsJSON: OhmJSON.string(arguments)), context: context)
        }
    }

    @Test("The tracker's sites and a search open without a question, and a passage of it asks once, naming the file")
    func projectFile() async throws {
        let chat = try await Chat(Self.tracker)
        defer {
            try? FileManager.default.removeItem(at: chat.folder.deletingLastPathComponent().deletingLastPathComponent())
        }
        #expect(await !chat.call("workspace_read", ["path": "STUDY.md"]).isError)
        await chat.bridge.set(Self.practice, "Container With Most Water. Sign in to submit. Forgot your password?")
        #expect(await !chat.call("browser_open", ["url": Self.practice, "returnRead": true]).isError)
        #expect(await !chat.call("browser_open", ["url": "https://neetcode.io/roadmap"]).isError)
        #expect(await !chat.call("browser_open", ["url": "https://unlisted.example/"]).isError)
        try await chat.dispatcher.authorizeOutboundSearch(
            ["container with most water two pointers explanation"], context: chat.context)
        #expect(await chat.bridge.asked.isEmpty)

        let query = Self.passage.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        #expect(await chat.call("browser_open", ["url": "https://notes.example/?q=\(query)"]).isError)
        #expect(await chat.bridge.asked.count == 1)
        #expect(await chat.bridge.asked.first?.reason?.contains("STUDY.md on this Mac") == true)
    }

    @Test("A page that offers to sign in or speaks of passwords leaves new sites open, and one with a way out doesn't")
    func signedOutPages() async throws {
        let chat = try await Chat("")
        defer {
            try? FileManager.default.removeItem(at: chat.folder.deletingLastPathComponent().deletingLastPathComponent())
        }
        for (index, page) in [
            "https://shop.example/account", "https://docs.example/admin/passwords", "https://app.example/login",
        ].enumerated() {
            await chat.bridge.set(
                page, "Your account. Sign in. Choose a password with 12 characters. How to log out of Mail.")
            await chat.call("browser_open", ["url": page, "returnRead": true])
            #expect(await !chat.call("browser_open", ["url": "https://site\(index).example/"]).isError, "\(page)")
        }
        #expect(await chat.bridge.asked.isEmpty)

        await chat.bridge.set(
            "https://mail.example/inbox", "Signed in as sam.doe@mail.example",
            links: [AgentPageLink(text: "Log out", url: "https://mail.example/x")])
        await chat.call("browser_open", ["url": "https://mail.example/inbox", "returnRead": true])
        await chat.bridge.set("https://mail.example/help", "Help")
        await chat.call("browser_open", ["url": "https://site0.example/", "returnRead": true])
        // Plain navigation to another site proceeds without nagging.
        #expect(await !chat.call("browser_open", ["url": "https://new.example/"]).isError)
        // Carrying text from the signed-in page to another site still asks and names the source site.
        #expect(await chat.call("browser_open", ["url": "https://new.example/?u=sam.doe@mail.example"]).isError)
        #expect(await chat.bridge.asked.last?.reason?.contains("mail.example") == true)
    }
}
