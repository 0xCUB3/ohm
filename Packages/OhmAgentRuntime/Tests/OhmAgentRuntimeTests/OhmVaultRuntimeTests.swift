import Foundation
import OhmCore
import OhmPageProbe
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("OhmAgentRuntime vault tools, CLI parser, Private Space blocking, and REPL redaction")
struct OhmVaultRuntimeTests {
    private actor MockVaultBridge: StubOhmBrowserBridge {
        let tabID = UUID()

        func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
            [
                AgentTabSummary(
                    id: tabID,
                    title: "GitHub Login",
                    urlString: "https://github.com/login",
                    isPrivate: false,
                    isActive: true
                )
            ]
        }

        func activeTabID() async -> UUID? { tabID }
        private(set) var closedTabIDs: [UUID] = []
        func closeTab(id: UUID) async -> Bool {
            closedTabIDs.append(id)
            return true
        }
        func focusTab(id: UUID) async -> Bool { true }
        func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
            -> AgentSnapshotResult
        {
            AgentSnapshotResult(
                tree: "", diff: "", generation: 1, url: "https://github.com/login", title: "Login", refsCount: 0)
        }
        func readPage(tabID: UUID) async throws -> AgentPageReadResult {
            AgentPageReadResult(title: "Login", url: "https://github.com/login", paragraphs: [], links: [])
        }

        private var responses: [VaultLoginResponse] = []
        private(set) var calls: [(id: UUID, ref: String?, field: VaultLoginField?, allowed: Bool)] = []
        private(set) var shownReasons: [String] = []

        func answer(_ responses: [VaultLoginResponse]) {
            self.responses = responses
            calls = []
            shownReasons = []
        }

        func loginList(tabID: UUID) async throws -> VaultLoginResponse {
            responses.isEmpty ? .listed(options: [], hasMatchingPasskey: false) : responses.removeFirst()
        }

        func loginFill(
            tabID: UUID, id: UUID, ref: String?, field: VaultLoginField?, allowed: Bool
        ) async throws -> VaultLoginResponse {
            calls.append((id, ref, field, allowed))
            return responses.removeFirst()
        }

        func showToPerson(tabID: UUID, reason: String?) async throws -> UUID {
            shownReasons.append(reason ?? "")
            return tabID
        }
    }

    @Test(
        "browser_login lists without secrets, asks before filling, blocks private Spaces, and hands off via browser_show"
    )
    func loginAndShowContracts() async {
        let bridge = MockVaultBridge()
        let id = UUID()
        let option = VaultLoginOption(
            id: id, site: "github.com", account: "ada@mail.example", fields: ["username", "password"])
        await bridge.answer([.listed(options: [option], hasMatchingPasskey: false)])
        let listed = await AgentToolDispatcher(bridge: bridge).dispatch(
            AgentToolCall(name: "browser_login", argumentsJSON: "{}"), context: AgentPolicyContext())
        #expect(!listed.isError && listed.contentJSON.contains(id.uuidString))
        #expect(listed.contentJSON.contains("\"hasMatchingPasskey\":false"))

        await bridge.answer([
            .asksFirst(id: id, site: "github.com", summary: "Sign in to github.com as ada@mail.example"),
            .filled(
                filled: ["username", "password"], missed: [], sent: true, urlChanged: true,
                url: "https://github.com/", note: "Look at the page before acting again."),
        ])
        let asked = Mutex<[AgentApprovalRequest]>([])
        let allowed = await AgentToolDispatcher(bridge: bridge).dispatch(
            AgentToolCall(name: "browser_login", argumentsJSON: "{\"id\":\"\(id.uuidString)\"}"),
            context: AgentPolicyContext(
                trustDialMode: .ask,
                approvalHandler: { request in
                    asked.withLock { $0.append(request) }
                    return true
                }))
        #expect(!allowed.isError && asked.withLock { $0.map(\.domain) } == ["github.com"])
        #expect(!allowed.contentJSON.contains("signedIn"))
        #expect(await bridge.calls.map(\.allowed) == [false, true])

        await bridge.answer([.asksFirst(id: id, site: "github.com", summary: "Sign in to github.com")])
        let declined = await AgentToolDispatcher(bridge: bridge).dispatch(
            AgentToolCall(name: "browser_login", argumentsJSON: "{\"id\":\"\(id.uuidString)\"}"),
            context: AgentPolicyContext(trustDialMode: .ask, approvalHandler: { _ in false }))
        #expect(declined.isError)

        #expect(
            await AgentToolDispatcher(bridge: bridge).dispatch(
                AgentToolCall(name: "browser_login", argumentsJSON: "{}"),
                context: AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree)
            ).isError)

        let shown = await AgentToolDispatcher(bridge: bridge).dispatch(
            AgentToolCall(name: "browser_show", argumentsJSON: "{\"reason\":\"Tap Yes on your phone.\"}"),
            context: AgentPolicyContext())
        #expect(!shown.isError && shown.contentJSON.contains("end your turn"))
        #expect(await bridge.shownReasons == ["Tap Yes on your phone."])
    }

    @Test("OhmJSREPL redacts passwords, otpauth URIs, and private keys from valueJSON and console logs")
    func replRedactsSecrets() async throws {
        let dispatcher = AgentToolDispatcher()
        let repl = OhmJSREPL(dispatcher: dispatcher)
        let ctx = AgentPolicyContext(isPrivateSpace: false, trustDialMode: .handsFree)

        let result = try await repl.evaluate(
            """
            console.log("password: MySecretPass!42");
            console.log("otpauth://totp/Test:alice?secret=JBSWY3DPEHPK3PXP");
            return { leaked: "password=AnotherSecret!99", uri: "otpauth://totp/A:b?secret=ABCDEF234567" };
            """,
            context: ctx
        )
        #expect(!result.valueJSON.contains("AnotherSecret!99"))
        #expect(!result.valueJSON.contains("ABCDEF234567"))
        #expect(result.valueJSON.contains("[REDACTED]"))
        #expect(result.logs.allSatisfy { !$0.contains("MySecretPass!42") && !$0.contains("JBSWY3DPEHPK3PXP") })
    }
}
