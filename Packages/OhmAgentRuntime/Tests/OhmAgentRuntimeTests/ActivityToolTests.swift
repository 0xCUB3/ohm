import Foundation
import OhmMemory
import Testing

@testable import OhmAgentRuntime

@Suite("Activity tools")
struct ActivityToolTests {
    // MARK: - Types

    private actor Bridge: StubOhmBrowserBridge {
        let space = UUID()
        private var locked = false

        func lock() { locked = true }

        func listSpaces() async -> [AgentSpaceSummary] {
            locked ? [] : [AgentSpaceSummary(id: space, name: "Current")]
        }
    }

    private struct Row: Decodable {
        let revisionId: Int64?
        let windowTitle: String
        let kind: ContextCaptureKind?
        let coverage: ContextCoverage?
        let totalChars: Int?
        let readTool: String?
    }

    // MARK: - Actions - Retrieval

    @Test func scopedRecallAcrossBothStores() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bridge = Bridge()
        let legacy = ActivityMemoryStore(databaseURL: root.appendingPathComponent("legacy.sqlite"))
        let blocks = ContextBlockStore(
            databaseURL: root.appendingPathComponent("blocks.sqlite"),
            preferencesProvider: { .init(isEnabled: true) })
        let dispatcher = AgentToolDispatcher(bridge: bridge, activityStore: legacy, contextStore: blocks)
        let access = MemoryAccessContext(spaceID: bridge.space.uuidString, isPrivateSpace: false)
        let policy = AgentPolicyContext(trustDialMode: .look, memoryAccess: access)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970

        func dispatch(_ name: String, _ args: String, privateSpace: Bool = false) async throws -> Data {
            let context = privateSpace ? AgentPolicyContext(isPrivateSpace: true, memoryAccess: access) : policy
            let result = await dispatcher.dispatch(AgentToolCall(name: name, argumentsJSON: args), context: context)
            try #require(!result.isError, "\(result.contentJSON)")
            return Data(result.contentJSON.utf8)
        }

        try await legacy.record(
            ActivityObservation(
                bundleID: "test.mail", appName: "Mail", windowTitle: "Legacy",
                summaryText: "project"))
        try await legacy.record(
            ActivityObservation(
                bundleID: "app.ohm.browser", appName: "Ohm", windowTitle: "Unscoped",
                summaryText: "project"))
        let text = "project " + String(repeating: "draft text ", count: 3300)
        func draft(in space: UUID) -> ContextCapture {
            ContextCapture(
                spaceID: space, kind: .draftInput, bundleID: "app.ohm.browser", appName: "Ohm",
                title: "Scoped", text: text)
        }
        let revision = try #require(try await blocks.record(draft(in: bridge.space)))
        let foreign = try #require(try await blocks.record(draft(in: UUID())))
        let recent = try decoder.decode([Row].self, from: await dispatch("activity_recent", "{}"))
        #expect(recent.map(\.windowTitle) == ["Scoped", "Legacy"])
        let hits = try decoder.decode([Row].self, from: await dispatch("activity_search", #"{"query":"project"}"#))
        #expect(Set(hits.map(\.windowTitle)) == ["Scoped", "Legacy"])
        for tool in ["activity_recent", "activity_search"] {
            let args =
                tool == "activity_recent" ? #"{"kind":"draft_input"}"# : #"{"kind":"draft_input","query":"project"}"#
            let filtered = try decoder.decode([Row].self, from: await dispatch(tool, args))
            try #require(filtered.count == 1)
            #expect(filtered[0].revisionId == revision.id && filtered[0].readTool == "activity_read")
            #expect(
                filtered[0].kind == .draftInput && filtered[0].coverage == .full && filtered[0].totalChars == text.count
            )
        }
        let overview = try decoder.decode(
            ActivityOverview.self, from: await dispatch("activity_recent", #"{"mode":"overview"}"#))
        #expect(overview.total == 2 && overview.appCount == 2)
        let read = #"{"revisionId":\#(revision.id)}"#
        let first = try decoder.decode(ContextRevisionText.self, from: await dispatch("activity_read", read))
        #expect(first.text == String(text.prefix(8000)) && first.nextOffset == 8000)
        let more = #"{"revisionId":\#(revision.id),"offset":8000,"maxChars":99999}"#
        let second = try decoder.decode(ContextRevisionText.self, from: await dispatch("activity_read", more))
        #expect(second.text == String(text.dropFirst(8000).prefix(24000)) && second.nextOffset == 32000)
        let wrong = #"{"revisionId":\#(foreign.id)}"#
        #expect(try await dispatch("activity_read", wrong) == Data("null".utf8))
        await blocks.relieveMemoryPressure()
        await legacy.relieveMemoryPressure()
        let calls = [("activity_read", read), ("activity_recent", "{}"), ("activity_search", #"{"query":"project"}"#)]
        for (name, args) in calls {
            #expect(try await dispatch(name, args, privateSpace: true) == Data("[]".utf8))
        }
        await bridge.lock()
        for (name, args) in calls {
            #expect(try await dispatch(name, args) == Data("[]".utf8))
        }
        #expect(await !blocks.isOpen)
        #expect(await !legacy.isOpen)
    }
}
