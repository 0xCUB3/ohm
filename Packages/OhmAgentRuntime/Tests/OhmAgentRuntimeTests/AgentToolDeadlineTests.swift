import Foundation
import OhmAgentRuntime
import Testing

@Suite("Browser tool deadlines")
struct AgentToolDeadlineTests {
    private actor SilentBridge: StubOhmBrowserBridge {
        let silentTab = AgentTabSummary(
            id: UUID(), title: "Silent", urlString: "https://silent.example/", isPrivate: false, isActive: true,
            spaceID: UUID(), spaceName: "Work")
        private var hangTabs = true

        func allowTabs() { hangTabs = false }

        func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
            if hangTabs { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } }
            return [silentTab]
        }

        func activeTabID() async -> UUID? { silentTab.id }
        func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary { silentTab }
    }

    @Test("A stuck browser tool times out and doesn't block the next call")
    func stuckToolReturnsErrorAndDoesNotBlock() async {
        let bridge = SilentBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, browserToolTimeout: .milliseconds(60))
        let started = ContinuousClock.now
        let stuck = await dispatcher.dispatch(AgentToolCall(name: "browser_tabs", argumentsJSON: "{}"))
        #expect(stuck.isError)
        #expect(stuck.contentJSON.contains("didn’t answer in time"))
        #expect(started.duration(to: .now) < .seconds(2))

        await bridge.allowTabs()
        let next = await dispatcher.dispatch(AgentToolCall(name: "browser_tabs", argumentsJSON: "{}"))
        #expect(!next.isError)
    }

    @Test("Waiting for the person doesn't spend the browser tool deadline")
    func personWaitPausesDeadline() async {
        let bridge = SilentBridge()
        await bridge.allowTabs()
        let dispatcher = AgentToolDispatcher(bridge: bridge, browserToolTimeout: .milliseconds(200))
        let context = AgentPolicyContext(
            trustDialMode: .ask,
            approvalHandler: { _ in
                try? await Task.sleep(for: .milliseconds(500))
                return true
            })
        await dispatcher.resetScopeForNewRun(personWords: "open allowed", personRequest: "open allowed")
        let result = await dispatcher.dispatch(
            AgentToolCall(name: "browser_navigate", argumentsJSON: #"{"url":"https://other.example/"}"#),
            context: context)
        #expect(!result.isError)
    }

    @Test("Chosen long waits pause the deadline")
    func pauseExtendsDeadline() async throws {
        let value = try await AgentToolDeadline.run(limit: .milliseconds(60)) {
            AgentToolDeadline.current?.pause()
            defer { AgentToolDeadline.current?.resume() }
            try await Task.sleep(for: .milliseconds(180))
            return "done"
        }
        #expect(value == "done")
    }

    @Test("Duration.wait returns even when work ignores cancellation")
    func waitReturnsWhenWorkNeverAnswers() async throws {
        let started = ContinuousClock.now
        let value: String? = try await Duration.milliseconds(50).wait {
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            return "never"
        }
        #expect(value == nil)
        #expect(started.duration(to: .now) < .seconds(2))
    }
}
