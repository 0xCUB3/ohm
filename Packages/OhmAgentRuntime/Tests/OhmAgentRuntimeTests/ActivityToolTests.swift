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

    @Test func scopedRecallRespectsSpacePrivacyAndLocks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bridge = Bridge()
        let blocks = ContextBlockStore(
            databaseURL: root.appendingPathComponent("blocks.sqlite"),
            preferencesProvider: { .init(isEnabled: true) })
        let dispatcher = AgentToolDispatcher(bridge: bridge, contextStore: blocks)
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

        let text = "project " + String(repeating: "draft text ", count: 3300)
        func draft(in space: UUID) -> ContextCapture {
            ContextCapture(
                spaceID: space, kind: .draftInput, bundleID: "app.ohm.browser", appName: "Ohm",
                title: "Scoped", text: text)
        }
        let revision = try #require(try await blocks.record(draft(in: bridge.space)))
        let foreign = try #require(try await blocks.record(draft(in: UUID())))
        let recent = try decoder.decode([Row].self, from: await dispatch("activity", #"{"action":"recent"}"#))
        #expect(recent.map(\.windowTitle) == ["Scoped"])
        let hits = try decoder.decode(
            [Row].self, from: await dispatch("activity", #"{"action":"search","query":"project"}"#))
        #expect(hits.map(\.windowTitle) == ["Scoped"])
        for args in [
            #"{"action":"recent","kind":"draft_input"}"#,
            #"{"action":"search","kind":"draft_input","query":"project"}"#,
        ] {
            let filtered = try decoder.decode([Row].self, from: await dispatch("activity", args))
            try #require(filtered.count == 1)
            #expect(filtered[0].revisionId == revision.id && filtered[0].readTool == "activity")
            #expect(
                filtered[0].kind == .draftInput && filtered[0].coverage == .full && filtered[0].totalChars == text.count
            )
        }
        let overview = try decoder.decode(
            ActivityOverview.self, from: await dispatch("activity", #"{"action":"recent","mode":"overview"}"#))
        #expect(overview.total == 1 && overview.appCount == 1)
        let read = #"{"action":"read","revisionId":\#(revision.id)}"#
        let first = try decoder.decode(ContextRevisionText.self, from: await dispatch("activity", read))
        #expect(first.text == String(text.prefix(8000)) && first.nextOffset == 8000)
        let more = #"{"action":"read","revisionId":\#(revision.id),"offset":8000,"maxChars":99999}"#
        let second = try decoder.decode(ContextRevisionText.self, from: await dispatch("activity", more))
        #expect(second.text == String(text.dropFirst(8000).prefix(24000)) && second.nextOffset == 32000)
        let wrong = #"{"action":"read","revisionId":\#(foreign.id)}"#
        #expect(try await dispatch("activity", wrong) == Data("null".utf8))
        await blocks.relieveMemoryPressure()
        let calls = [
            ("activity", read), ("activity", #"{"action":"recent"}"#),
            ("activity", #"{"action":"search","query":"project"}"#),
        ]
        for (name, args) in calls {
            #expect(try await dispatch(name, args, privateSpace: true) == Data("[]".utf8))
        }
        await bridge.lock()
        for (name, args) in calls {
            #expect(try await dispatch(name, args) == Data("[]".utf8))
        }
        #expect(await !blocks.isOpen)
    }
}
