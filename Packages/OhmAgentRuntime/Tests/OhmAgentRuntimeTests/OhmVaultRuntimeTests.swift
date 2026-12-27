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

        /// What the page answers each turn of a sign-in with, in order.
        private var outcomes: [SignInOutcome] = []
        private(set) var turns: [SignInTurn] = []
        private(set) var isWaiting = true

        func answer(_ outcomes: [SignInOutcome]) { (self.outcomes, turns, isWaiting) = (outcomes, [], true) }
        func finishWaiting() { isWaiting = false }

        func signIn(tabID: UUID, _ turn: SignInTurn) async throws -> SignInOutcome {
            turns.append(turn)
            return outcomes.removeFirst()
        }

        func isWaiting(for need: SignInNeed, tabID: UUID) async -> Bool? { isWaiting }
        func signInHint(tabID: UUID) async -> String? { SignInWay(method: "Google", account: "ada@mail.example").hint }

        private var challengeSequence: [SignInNeed?] = []
        private(set) var challengeChecks = 0
        private(set) var actCount = 0
        private(set) var openedURLs: [URL] = []

        func setChallengeSequence(_ sequence: [SignInNeed?]) {
            challengeSequence = sequence
            challengeChecks = 0
            actCount = 0
            openedURLs = []
        }

        func challengeNeed(tabID: UUID) async -> SignInNeed? {
            challengeChecks += 1
            guard !challengeSequence.isEmpty else { return nil }
            return challengeSequence.count > 1 ? challengeSequence.removeFirst() : challengeSequence[0]
        }

        func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
            openedURLs.append(url)
            return AgentTabSummary(
                id: tabID, title: "Challenge", urlString: url.absoluteString, isPrivate: false, isActive: true)
        }

        func openBackgroundTab(url: URL) async throws -> AgentTabSummary {
            try await openTab(url: url, background: true)
        }

        func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
            actCount += 1
            return AgentActResult(ok: true, ref: ref, action: action)
        }
    }

    private static let google = SignInWay(method: "Google", account: "ada@mail.example")

    /// One call of `browser_sign_in` where `answer` is the person's, with what they were asked and what the chat heard.
    private func signIn(
        _ bridge: MockVaultBridge, mode: TrustDialMode, isPrivate: Bool = false,
        answer: @escaping @Sendable (AgentApprovalRequest) async -> Bool = { _ in true }
    ) async -> (result: AgentToolResult, asked: [AgentApprovalRequest], uses: [VaultUse]) {
        let asked = Mutex<[AgentApprovalRequest]>([])
        let uses = Mutex<[VaultUse]>([])
        let context = AgentPolicyContext(
            isPrivateSpace: isPrivate, trustDialMode: mode,
            approvalHandler: { request in
                asked.withLock { $0.append(request) }
                return await answer(request)
            }, onVaultUsed: { use in uses.withLock { $0.append(use) } })
        let result = await AgentToolDispatcher(bridge: bridge).dispatch(
            AgentToolCall(name: "browser_sign_in", argumentsJSON: "{}"), context: context)
        return (result, asked.withLock { $0 }, uses.withLock { $0 })
    }

    @Test("A sign-in needs the person's yes where it has none, and nothing signs in after their no")
    func signInAsksOnce() async {
        let bridge = MockVaultBridge()
        let id = UUID()
        let ask = SignInOutcome.asksFirst(id: id, way: Self.google, site: "github.com")

        await bridge.answer([ask, .signedIn(Self.google)])
        let allowed = await signIn(bridge, mode: .ask)
        #expect(!allowed.result.isError && allowed.result.contentJSON.contains("signedIn"))
        #expect(allowed.asked.map(\.domain) == ["github.com"])
        #expect(await bridge.turns == [.begin(account: nil), .allowed(id)])
        #expect(
            allowed.uses == [
                VaultUse(kind: .signIn(method: "Google"), site: "github.com", account: Self.google.account)
            ])

        // Full Access is the yes, even where the vault says this Mac isn't in it.
        await bridge.answer([ask, .signedIn(Self.google)])
        let unasked = await signIn(bridge, mode: .handsFree) { _ in false }
        #expect(!unasked.result.isError && unasked.asked.isEmpty)
        #expect(await bridge.turns == [.begin(account: nil), .allowed(id)])

        await bridge.answer([ask])
        let declined = await signIn(bridge, mode: .ask) { _ in false }
        #expect(declined.result.isError && declined.uses.isEmpty)
        #expect(await bridge.turns == [.begin(account: nil)])

        await bridge.answer([])
        #expect(await signIn(bridge, mode: .handsFree, isPrivate: true).result.isError)
        #expect(await bridge.turns.isEmpty)
    }

    @Test(
        "What only the person can do waits for them in every mode, goes on by itself, and re-asks cleanly on early Done"
    )
    func signInWaitsForThePerson() async {
        for mode in [TrustDialMode.ask, .handsFree] {
            let bridge = MockVaultBridge()
            await bridge.answer([.needsPerson(.code), .signedIn(Self.google)])
            let run = await signIn(bridge, mode: mode) { _ in
                await bridge.finishWaiting()
                // Nobody presses anything: the wait withdraws the question.
                try? await Task.sleep(for: .seconds(60))
                return false
            }
            #expect(!run.result.isError)
            #expect(run.asked.map(\.toolName) == [AgentToolDispatcher.signInTool])
            #expect(run.asked.first?.signInNeed == .code)
            #expect(await bridge.turns == [.begin(account: nil), .personDone])

            // Early "Done" while page still waits re-asks cleanly, then finishes once signed in.
            await bridge.answer([.needsPerson(.code), .needsPerson(.code), .signedIn(Self.google)])
            let retried = await signIn(bridge, mode: mode) { _ in true }
            #expect(!retried.result.isError && retried.result.contentJSON.contains("signedIn"))
            #expect(retried.asked.count == 2)
            #expect(retried.asked.allSatisfy { $0.signInNeed == .code })

            // Persistent unmet need still stops at the bounded retry limit instead of looping forever.
            await bridge.answer([
                .needsPerson(.page), .needsPerson(.page), .needsPerson(.page), .needsPerson(.page),
                .needsPerson(.page),
            ])
            let stuck = await signIn(bridge, mode: mode)
            #expect(stuck.asked.count == 4 && stuck.uses.isEmpty)
            #expect(stuck.result.contentJSON.contains(SignInNeed.page.request))

            await bridge.answer([.needsPerson(.page)])
            #expect(await signIn(bridge, mode: mode) { _ in false }.result.isError)
        }
    }

    @Test("A signed-out page says how the person signs in there, without spelling out the account")
    func signedOutPageSaysHow() async {
        let result = await AgentToolDispatcher(bridge: MockVaultBridge()).dispatch(
            AgentToolCall(name: "browser_read", argumentsJSON: "{}"), context: AgentPolicyContext())
        #expect(result.contentJSON.contains("Google, a…@mail.example"))
        #expect(!result.contentJSON.contains("ada@"))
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

    @Test(
        "browser_open and browser_act pause on challengeNeed == .check, auto-resume after 2 clean polls, and stop on decline"
    )
    func humanChallengeHandoffPausesAutoResumesAndStopsOnDecline() async {
        // 1. browser_open pauses on .check, auto-resumes after 2 clean polls.
        let openBridge = MockVaultBridge()
        await openBridge.setChallengeSequence([.check, nil, nil])
        let openAsked = Mutex<[AgentApprovalRequest]>([])
        let openContext = AgentPolicyContext(
            isPrivateSpace: false, trustDialMode: .handsFree,
            approvalHandler: { request in
                openAsked.withLock { $0.append(request) }
                // Wait long enough for the 2-poll auto-resume monitor to win the race.
                try? await Task.sleep(for: .seconds(60))
                return false
            })
        let openResult = await AgentToolDispatcher(bridge: openBridge).dispatch(
            AgentToolCall(
                name: "browser_open",
                argumentsJSON: #"{"url":"https://example.com/verify","returnSnapshot":false}"#),
            context: openContext)
        #expect(!openResult.isError)
        let recordedOpen = openAsked.withLock { $0 }
        #expect(recordedOpen.count == 1)
        #expect(recordedOpen.first?.toolName == AgentToolDispatcher.humanCheckTool)
        #expect(recordedOpen.first?.signInNeed == .check)
        #expect(recordedOpen.first?.tabID == openBridge.tabID)
        #expect(await openBridge.challengeChecks >= 3)

        // 2. browser_act pauses on .check before acting, auto-resumes after 2 clean polls, then runs once.
        let actBridge = MockVaultBridge()
        await actBridge.setChallengeSequence([.check, .check, nil, nil])
        let actAsked = Mutex<[AgentApprovalRequest]>([])
        let actContext = AgentPolicyContext(
            isPrivateSpace: false, trustDialMode: .handsFree,
            approvalHandler: { request in
                actAsked.withLock { $0.append(request) }
                try? await Task.sleep(for: .seconds(60))
                return false
            })
        let actResult = await AgentToolDispatcher(bridge: actBridge).dispatch(
            AgentToolCall(
                name: "browser_act",
                argumentsJSON: #"{"action":"click","ref":"e1","returnSnapshot":false}"#),
            context: actContext)
        #expect(!actResult.isError)
        let recordedAct = actAsked.withLock { $0 }
        #expect(recordedAct.count == 1)
        #expect(recordedAct.first?.toolName == AgentToolDispatcher.humanCheckTool)
        #expect(recordedAct.first?.signInNeed == .check)
        #expect(recordedAct.first?.tabID == actBridge.tabID)
        #expect(await actBridge.actCount == 1)

        // 3. Declining stops cleanly and never clicks the page.
        let declineBridge = MockVaultBridge()
        await declineBridge.setChallengeSequence([.check])
        let declined = await AgentToolDispatcher(bridge: declineBridge).dispatch(
            AgentToolCall(
                name: "browser_act",
                argumentsJSON: #"{"action":"click","ref":"e1","returnSnapshot":false}"#),
            context: AgentPolicyContext(
                isPrivateSpace: false, trustDialMode: .handsFree,
                approvalHandler: { _ in false }))
        #expect(declined.isError)
        #expect(await declineBridge.actCount == 0)
    }

    @Test("Cancelling browser_open during a human challenge closes the opened tab and detaches it")
    func cancelDuringHumanChallengeClosesOpenedTab() async {
        let bridge = MockVaultBridge()
        await bridge.setChallengeSequence([.check])
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let (waitReady, markWaiting) = AsyncStream<Void>.makeStream()
        let started = Task {
            let context = AgentPolicyContext(
                isPrivateSpace: false, trustDialMode: .handsFree,
                approvalHandler: { _ in
                    markWaiting.yield()
                    markWaiting.finish()
                    try? await Task.sleep(for: .seconds(60))
                    return false
                })
            return await dispatcher.dispatch(
                AgentToolCall(
                    name: "browser_open",
                    argumentsJSON: #"{"url":"https://example.com/verify","returnSnapshot":false}"#),
                context: context)
        }
        for await _ in waitReady { break }
        started.cancel()
        let result = await started.value
        #expect(result.isError)
        #expect(await bridge.closedTabIDs == [bridge.tabID])
        #expect(!(await dispatcher.attachedTabIDs.contains(bridge.tabID)))
    }
}
