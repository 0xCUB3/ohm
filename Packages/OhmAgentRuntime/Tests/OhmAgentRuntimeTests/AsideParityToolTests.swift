import Foundation
import OhmCore
import Testing
@testable import OhmAgentRuntime

/// A remote tab that records page-world scripts, uploads, cookie fetches and history searches.
private actor ParityBridge: OhmBrowserBridge {
    nonisolated let tab = AgentTabSummary(
        id: UUID(), title: "Course", urlString: "https://canvas.example.edu/courses/1", isActive: true)

    var pageWorldScripts: [String] = []
    var actTexts: [String] = []
    var fetchedURLs: [URL] = []

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { [tab] }
    func activeTabID() async -> UUID? { tab.id }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary { tab }
    func closeTab(id: UUID) async -> Bool { true }
    func focusTab(id: UUID) async -> Bool { true }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        AgentSnapshotResult(
            tree: "[e1] button \"Attach\"", diff: "", generation: 1, url: tab.urlString, title: "Course",
            refsCount: 1)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        AgentPageReadResult(title: "Course", url: tab.urlString, paragraphs: [], links: [])
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        actTexts.append(text ?? "")
        return AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data() }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "" }
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String {
        if inPageWorld { pageWorldScripts.append(expression) }
        return "ok"
    }
    func fetchWithCookies(tabID: UUID, url: URL, maxBytes: Int) async throws -> AgentFetchedResource {
        fetchedURLs.append(url)
        return AgentFetchedResource(
            data: Data(#"{"grade":"A"}"#.utf8), status: 200, mimeType: "application/json", finalURL: url.absoluteString,
            suggestedFileName: "grades.json")
    }
    func searchHistory(query: String, domain: String?, limit: Int) async throws -> [AgentHistoryEntry] {
        [
            AgentHistoryEntry(
                url: "https://typst.app/project/1", title: "Thesis \(query)", lastVisitedAt: "2026-12-01T10:00:00Z")
        ]
    }
}

private func payload(_ result: AgentToolResult) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(result.contentJSON.utf8)) as? [String: Any])
}

@Suite("Aside-parity tools over the bridge")
struct AsideParityToolTests {
    private func makeDispatcher(_ bridge: ParityBridge) -> (AgentToolDispatcher, URL) {
        let artifacts = FileManager.default.temporaryDirectory.appending(path: "ohm-parity-\(UUID().uuidString)")
        return (AgentToolDispatcher(bridge: bridge, artifactsDirectory: artifacts), artifacts)
    }

    @Test("history_search returns the bridge's history, and nothing for a Private Space")
    func historySearch() async throws {
        let (dispatcher, _) = makeDispatcher(ParityBridge())
        let result = await dispatcher.dispatch(
            AgentToolCall(name: "history_search", argumentsJSON: #"{"query":"draft"}"#))
        #expect(!result.isError)
        #expect(result.contentJSON.contains("Thesis draft"))
        let hidden = await dispatcher.dispatch(
            AgentToolCall(name: "history_search", argumentsJSON: #"{"query":"draft"}"#),
            context: AgentPolicyContext(isPrivateSpace: true))
        #expect(hidden.contentJSON == "[]")
        #expect(AgentToolCatalog.mcpToolNames.contains("history_search"))
        #expect(AgentToolCatalog.mcpToolNames.contains("browser_download"))
    }

    @Test("browser_download saves a cookie fetch in the artifacts folder and resolves relative URLs against the tab")
    func download() async throws {
        let bridge = ParityBridge()
        let (dispatcher, artifacts) = makeDispatcher(bridge)
        let result = await dispatcher.dispatch(
            AgentToolCall(name: "browser_download", argumentsJSON: #"{"url":"/files/grades"}"#),
            context: AgentPolicyContext(trustDialMode: .ask))
        let json = try payload(result)
        #expect(!result.isError)
        #expect(await bridge.fetchedURLs == [URL(string: "https://canvas.example.edu/files/grades")!])
        let path = try #require(json["path"] as? String)
        #expect(path.hasSuffix("downloads/grades.json"))
        #expect(path.hasPrefix(artifacts.resolvingSymlinksInPath().path) || path.hasPrefix(artifacts.path))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == #"{"grade":"A"}"#)
        #expect(json["text"] as? String == #"{"grade":"A"}"#)
    }

    @Test("browser_evaluate with world page reaches the page world after approval")
    func pageWorld() async throws {
        let bridge = ParityBridge()
        let (dispatcher, _) = makeDispatcher(bridge)
        let approving = AgentPolicyContext(trustDialMode: .ask) { _ in true }
        let result = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_evaluate",
                argumentsJSON: #"{"expression":"cmView.view.state.doc.length","world":"page"}"#),
            context: approving)
        #expect(!result.isError)
        #expect(await bridge.pageWorldScripts == ["cmView.view.state.doc.length"])
        let denied = await dispatcher.dispatch(
            AgentToolCall(name: "browser_evaluate", argumentsJSON: #"{"expression":"1+1","world":"page"}"#),
            context: AgentPolicyContext(trustDialMode: .ask) { _ in false })
        #expect(denied.isError)
    }

    @Test("Uploading a local file asks first and sends its bytes as a base64 data URL")
    func uploadLocalFile() async throws {
        let bridge = ParityBridge()
        let (dispatcher, _) = makeDispatcher(bridge)
        let file = FileManager.default.temporaryDirectory.appending(path: "ohm-upload-\(UUID().uuidString).pdf")
        try Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let args = #"{"ref":"e1","action":"upload","returnSnapshot":false,"path":"\#(file.path)"}"#

        let declined = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: args),
            context: AgentPolicyContext(trustDialMode: .ask) { _ in false })
        #expect(declined.isError)
        #expect(await bridge.actTexts.isEmpty)

        let asked = Counter()
        let approved = await dispatcher.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: args),
            context: AgentPolicyContext(trustDialMode: .ask) { request in
                await asked.bump(request.actionSummary)
                return true
            })
        #expect(!approved.isError)
        #expect(await asked.summaries.first?.hasPrefix("Upload ohm-upload-") == true)
        let sent = try #require(await bridge.actTexts.last)
        let upload = try #require(JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: String])
        #expect(upload["fileName"] == file.lastPathComponent)
        #expect(upload["mimeType"] == "application/pdf")
        let pdfBytes = Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF])
        #expect(upload["content"] == "data:application/pdf;base64," + pdfBytes.base64EncodedString())
    }
}

private actor Counter {
    var summaries: [String] = []
    func bump(_ summary: String) { summaries.append(summary) }
}
