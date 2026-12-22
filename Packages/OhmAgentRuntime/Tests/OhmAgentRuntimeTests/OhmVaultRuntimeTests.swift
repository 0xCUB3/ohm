import Foundation
import OhmCore
import OhmPageProbe
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("OhmAgentRuntime vault tools, CLI parser, Private Space blocking, and REPL redaction")
struct OhmVaultRuntimeTests {
    private actor MockVaultBridge: OhmBrowserBridge {
        let tabID = UUID()
        let spaceID = UUID()
        let credID = UUID()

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
        func openTab(url: URL, background: Bool) async throws -> AgentTabSummary { fatalError() }
        func closeTab(id: UUID) async -> Bool { true }
        func focusTab(id: UUID) async -> Bool { true }
        func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
        func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
            -> AgentSnapshotResult
        {
            AgentSnapshotResult(
                tree: "", diff: "", generation: 1, url: "https://github.com/login", title: "Login", refsCount: 0)
        }
        func readPage(tabID: UUID) async throws -> AgentPageReadResult {
            AgentPageReadResult(title: "Login", url: "https://github.com/login", paragraphs: [], links: [])
        }
        func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
            AgentActResult(ok: true, ref: ref, action: action)
        }
        func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data() }
        func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "" }

        func vaultList(origin: String?) async throws -> [VaultCredentialSummary] {
            [
                VaultCredentialSummary(
                    id: credID,
                    spaceID: spaceID,
                    origin: "https://github.com",
                    rpId: "github.com",
                    username: "alice",
                    hasPassword: true,
                    hasTOTP: true,
                    hasPasskey: true,
                    policy: .whileUnlocked,
                    passkeyCredentialID: "cred-abc"
                )
            ]
        }

        func vaultFill(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult {
            VaultFillResult(ok: true, filled: ["username", "password"])
        }

        func vaultTOTP(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult {
            VaultFillResult(ok: true, filled: ["totp"])
        }

        func vaultPasskey(tabID: UUID, credentialID: UUID) async throws -> VaultPasskeyResult {
            VaultPasskeyResult(ok: true, rpId: "github.com", credentialID: "cred-abc", signCount: 3, account: "alice")
        }

        func vaultCredential(tabID: UUID, account: String?, kind: VaultUse.Kind) async throws -> UUID {
            guard account == "alice" else { throw OhmVaultError.severalAccounts(["alice", "bob"]) }
            return credID
        }
    }

    @Test(
        "AgentToolDispatcher blocks all vault tools in Private Spaces and returns secret-free metadata in normal Spaces"
    )
    func vaultToolsDispatchAndPrivateBlock() async throws {
        let bridge = MockVaultBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let privateCtx = AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree)
        let normalCtx = AgentPolicyContext(isPrivateSpace: false, trustDialMode: .handsFree)

        // Private Space structurally blocks every vault tool.
        for (toolName, argsJSON) in [
            ("vault_list", "{}"),
            ("vault_new_password", "{}"),
            ("vault_fill", #"{"credentialID":"\#(bridge.credID.uuidString)"}"#),
            ("vault_totp", #"{"credentialID":"\#(bridge.credID.uuidString)"}"#),
            ("vault_passkey", #"{"credentialID":"\#(bridge.credID.uuidString)"}"#),
        ] {
            let res = await dispatcher.dispatch(
                AgentToolCall(id: UUID().uuidString, name: toolName, argumentsJSON: argsJSON),
                context: privateCtx
            )
            #expect(res.isError, "Expected Private Space to block \(toolName)")
        }

        // Normal Space returns safe metadata and blind fill confirmations.
        let listRes = await dispatcher.dispatch(
            AgentToolCall(id: "c1", name: "vault_list", argumentsJSON: "{}"),
            context: normalCtx
        )
        #expect(!listRes.isError, "\(listRes.contentJSON)")
        let items = try JSONDecoder().decode([VaultCredentialSummary].self, from: Data(listRes.contentJSON.utf8))
        #expect(items.count == 1)
        #expect(items[0].username == "alice")
        #expect(items[0].hasPassword && items[0].hasTOTP && items[0].hasPasskey)

        let fillRes = await dispatcher.dispatch(
            AgentToolCall(
                id: "c2",
                name: "vault_fill",
                argumentsJSON: #"{"tabID":"\#(bridge.tabID.uuidString)","credentialID":"\#(bridge.credID.uuidString)"}"#
            ),
            context: normalCtx
        )
        #expect(!fillRes.isError, "\(fillRes.contentJSON)")
        let fillResult = try JSONDecoder().decode(VaultFillResult.self, from: Data(fillRes.contentJSON.utf8))
        #expect(fillResult == VaultFillResult(ok: true, filled: ["username", "password"]))

        let totpRes = await dispatcher.dispatch(
            AgentToolCall(
                id: "c3",
                name: "vault_totp",
                argumentsJSON: #"{"tabID":"\#(bridge.tabID.uuidString)","credentialID":"\#(bridge.credID.uuidString)"}"#
            ),
            context: normalCtx
        )
        #expect(!totpRes.isError, "\(totpRes.contentJSON)")
        let totpResult = try JSONDecoder().decode(VaultFillResult.self, from: Data(totpRes.contentJSON.utf8))
        #expect(totpResult == VaultFillResult(ok: true, filled: ["totp"]))

        let pkRes = await dispatcher.dispatch(
            AgentToolCall(
                id: "c4",
                name: "vault_passkey",
                argumentsJSON: #"{"tabID":"\#(bridge.tabID.uuidString)","credentialID":"\#(bridge.credID.uuidString)"}"#
            ),
            context: normalCtx
        )
        #expect(!pkRes.isError, "\(pkRes.contentJSON)")
        let pkResult = try JSONDecoder().decode(VaultPasskeyResult.self, from: Data(pkRes.contentJSON.utf8))
        #expect(pkResult.ok && pkResult.rpId == "github.com" && pkResult.signCount == 3)
    }

    @Test("A saved sign-in a script used is told to the chat, as one a tool call used is")
    func scriptReportsSignIn() async throws {
        let bridge = MockVaultBridge()
        let used = Mutex<[VaultUse]>([])
        let context = AgentPolicyContext(
            trustDialMode: .handsFree, onVaultUsed: { use in used.withLock { $0.append(use) } })
        _ = try await OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge)).evaluate(
            "await vault.passkey('\(bridge.credID.uuidString)')", context: context)
        #expect(used.withLock { $0 } == [VaultUse(kind: .passkey, site: "github.com", account: "alice")])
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

    @Test("OhmCLIArgParser parses ohm vault subcommands cleanly")
    func cliVaultArgParsing() throws {
        let tabID = UUID()
        let credID = UUID()

        let list = try OhmCLIArgParser.parseVault(["list", "--origin", "https://github.com", "--json"])
        #expect(list == .list(origin: "https://github.com", asJSON: true))

        let fill = try OhmCLIArgParser.parseVault([
            "fill", "--tab", tabID.uuidString, "--credential", credID.uuidString,
        ])
        #expect(fill == .fill(tabID: tabID, credentialID: credID, asJSON: false))

        let totp = try OhmCLIArgParser.parseVault([
            "totp", "--tab", tabID.uuidString, "--credential", credID.uuidString, "--json",
        ])
        #expect(totp == .totp(tabID: tabID, credentialID: credID, asJSON: true))

        let passkey = try OhmCLIArgParser.parseVault([
            "passkey", "--credential", credID.uuidString,
        ])
        #expect(passkey == .passkey(tabID: nil, credentialID: credID, asJSON: false))
    }

    /// What an agent used reaches the chat by site and account, and a choice it can't make reaches the person.
    @Test("vault tools find the account by themselves and report what they used")
    func vaultToolsChooseAndReport() async throws {
        actor Uses {
            var all: [VaultUse] = []
            func add(_ use: VaultUse) { all.append(use) }
        }
        let uses = Uses()
        let dispatcher = AgentToolDispatcher(bridge: MockVaultBridge())
        let context = AgentPolicyContext(onVaultUsed: { await uses.add($0) })

        let used = await dispatcher.dispatch(
            AgentToolCall(id: "1", name: "vault_passkey", argumentsJSON: #"{"account":"alice"}"#), context: context)
        #expect(!used.isError)
        #expect(await uses.all == [VaultUse(kind: .passkey, site: "github.com", account: "alice")])

        let unclear = await dispatcher.dispatch(
            AgentToolCall(id: "2", name: "vault_passkey", argumentsJSON: "{}"), context: context)
        #expect(unclear.isError)
        #expect(await uses.all.count == 1)
    }
}
