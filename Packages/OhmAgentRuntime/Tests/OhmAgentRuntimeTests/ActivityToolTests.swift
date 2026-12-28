import Foundation
import OhmMemory
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("Activity tools")
struct ActivityToolTests {
    // MARK: - Types

    private actor Bridge: StubOhmBrowserBridge {
        let space = UUID()
        private var locked = false
        private var history: [AgentHistoryEntry] = []

        func lock() { locked = true }
        func setHistory(_ entries: [AgentHistoryEntry]) { history = entries }

        func listSpaces() async -> [AgentSpaceSummary] {
            locked ? [] : [AgentSpaceSummary(id: space, name: "Current")]
        }

        func searchBrowserHistory(
            query: String, since: Date?, limit: Int, access: MemoryAccessContext
        ) async -> [AgentHistoryEntry] {
            guard !locked, !access.isPrivateSpace else { return [] }
            return Array(history.prefix(limit))
        }
    }

    private struct Row: Decodable {
        let revisionId: Int64?
        let windowTitle: String
        let url: String?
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

    @Test func activitySearchIncludesBrowserHistoryAndHonorsGuards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bridge = Bridge()
        let now = Date()
        await bridge.setHistory([
            AgentHistoryEntry(
                title: "Flight Receipt", url: "https://airline.example/receipt", appName: "Ohm",
                firstVisitedAt: now.addingTimeInterval(-3600), lastVisitedAt: now.addingTimeInterval(-60),
                visitCount: 2),
            AgentHistoryEntry(
                title: "Duplicate Page", url: "https://dup.example/page", appName: "Ohm",
                firstVisitedAt: now.addingTimeInterval(-7200), lastVisitedAt: now.addingTimeInterval(-120),
                visitCount: 1),
        ])
        let enabled = Mutex(true)
        let blocks = ContextBlockStore(
            databaseURL: root.appendingPathComponent("blocks.sqlite"),
            preferencesProvider: { .init(isEnabled: enabled.withLock { $0 }) })
        let dispatcher = AgentToolDispatcher(bridge: bridge, contextStore: blocks)
        let access = MemoryAccessContext(spaceID: bridge.space.uuidString, isPrivateSpace: false)
        let policy = AgentPolicyContext(trustDialMode: .look, memoryAccess: access)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970

        _ = try await blocks.record(
            ContextCapture(
                spaceID: bridge.space, kind: .webPage, bundleID: "app.ohm.browser", appName: "Ohm",
                canonicalURL: "https://dup.example/page", title: "Duplicate Page", text: "tuesday receipt"))

        func search(_ args: String, privateSpace: Bool = false) async throws -> Data {
            let context = privateSpace ? AgentPolicyContext(isPrivateSpace: true, memoryAccess: access) : policy
            let result = await dispatcher.dispatch(
                AgentToolCall(
                    name: "activity",
                    argumentsJSON: args.replacing("{", with: #"{"action":"search","#, maxReplacements: 1)),
                context: context)
            try #require(!result.isError, "\(result.contentJSON)")
            return Data(result.contentJSON.utf8)
        }

        let rows = try decoder.decode([Row].self, from: await search(#"{"query":"tuesday receipt"}"#))
        #expect(rows.map(\.url) == ["https://dup.example/page", "https://airline.example/receipt"])
        #expect(rows[0].revisionId != nil && rows[0].readTool == "activity_read")
        #expect(rows[1].revisionId == nil && rows[1].readTool == nil && rows[1].kind == .webPage)

        // Non-web kind filters omit browser history rows.
        let draftRows = try decoder.decode(
            [Row].self, from: await search(#"{"query":"tuesday","kind":"draft_input"}"#))
        #expect(draftRows.isEmpty)

        // Private Space, disabled setting, and locked Space return nothing.
        #expect(try await search(#"{"query":"tuesday"}"#, privateSpace: true) == Data("[]".utf8))
        enabled.withLock { $0 = false }
        #expect(try await search(#"{"query":"tuesday"}"#) == Data("[]".utf8))
        enabled.withLock { $0 = true }
        await bridge.lock()
        #expect(try await search(#"{"query":"tuesday"}"#) == Data("[]".utf8))
    }
}
