import CryptoKit
import Foundation
import OhmCore
import OhmPageProbe
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class OhmAgentVaultControllerTests: XCTestCase {
    /// A vault that keeps one passkey for `site`, and pages that ask for it.
    @MainActor
    private final class Fixture {
        let site: String
        let spaceID = UUID()
        let owner = DeviceOwner()
        let store: any VaultPasskeyStoring
        let controller: OhmAgentVaultController
        let metadata: VaultPasskeyMetadata

        init(
            site: String = "github.com", policy: VaultAgentPolicy? = nil, signCount: UInt32 = 2,
            store: any VaultPasskeyStoring = InMemoryVaultPasskeyStore(), defaults: UserDefaults? = nil
        ) async throws {
            self.site = site
            self.store = store
            controller = OhmAgentVaultController(
                isolated: true, passkeyStore: store, defaults: defaults, deviceAuthenticator: owner)
            controller.spaceLockChecker = { _ in false }
            let record = OhmAgentVaultControllerTests.passkey(
                for: site, in: spaceID, signCount: signCount, policy: policy)
            metadata = record.metadata
            try await store.savePasskey(record, in: spaceID)
        }

        func ask(
            from origin: String? = nil, in tabID: UUID = UUID(), _ changes: [String: String] = [:],
            isPrivate: Bool = false, isLocked: Bool = false, isMainFrame: Bool = true
        ) async -> [String: Any] {
            let request = ["kind": "get", "rpId": site, "challenge": VaultBase64URL.encode(Data("challenge".utf8))]
            return await controller.handleWebAuthnMessage(
                request.merging(changes) { $1 }, tabID: tabID, tabOrigin: origin ?? "https://\(site)/login",
                spaceID: spaceID, isPrivate: isPrivate, isLocked: isLocked, isMainFrame: isMainFrame)
        }

        @discardableResult
        func arm(
            _ tabID: UUID, at origin: String? = nil, preAuthorized: Bool = true, isVerified: Bool = false
        ) -> Bool {
            controller.armPasskeyAssertion(
                tabID: tabID, credentialID: metadata.id, rpId: site, origin: origin ?? "https://\(site)",
                preAuthorized: preAuthorized, preAuthorizedUserVerified: isVerified)
        }

        func signCount() async throws -> UInt32? {
            try await store.passkeyRecord(id: metadata.id, in: spaceID)?.metadata.signCount
        }
    }

    private static func passkey(
        for site: String, in spaceID: UUID, id: UUID = UUID(), credentialID: [UInt8] = [1, 2, 3, 4],
        signCount: UInt32 = 0, policy: VaultAgentPolicy? = nil
    ) -> VaultPasskeyRecord {
        VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                id: id, spaceID: spaceID, credentialID: Data(credentialID), rpId: site, userHandle: Data("alice".utf8),
                userName: "alice", userDisplayName: "Alice", signCount: signCount, agentPolicy: policy),
            privateKeyData: P256.Signing.PrivateKey().derRepresentation)
    }

    /// Preferences of the test's own, gone when it ends.
    private func preferences() throws -> UserDefaults {
        let name = "app.ohm.tests.vault.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func assertDenied(_ detail: String, by controller: OhmAgentVaultController) async {
        let last = await controller.auditLog.recent().last
        XCTAssertEqual(last?.action, .signPasskey)
        XCTAssertEqual(last?.outcome, .denied)
        XCTAssertEqual(last?.detail, detail)
    }

    // MARK: - Actions - Pages and agents

    /// A locked Space falls back whether the caller says so or the checker does, and so does a frame.
    func testALockedSpaceAndASubframeSignNothing() async throws {
        let fixture = try await Fixture(policy: .whileUnlocked)
        let said = await fixture.ask(isLocked: true)
        XCTAssertEqual(said["fallback"] as? Bool, true)
        fixture.controller.spaceLockChecker = { [spaceID = fixture.spaceID] in $0 == spaceID }
        let checked = await fixture.ask()
        XCTAssertEqual(checked["fallback"] as? Bool, true)

        let framed = try await Fixture(policy: .always)
        let answer = await framed.ask(isMainFrame: false)
        XCTAssertEqual(answer["fallback"] as? Bool, true)
        await assertDenied("Subframe WebAuthn blocked", by: framed.controller)
        for refused in [fixture, framed] {
            let count = try await refused.signCount()
            XCTAssertEqual(count, 2)
            XCTAssertEqual(refused.owner.asked, 0)
        }
    }

    func testArmedPreAuthorizedPasskeyPromptsOnceAndIncrementsSignCountOnce() async throws {
        let fixture = try await Fixture(policy: .ask, signCount: 4)
        let (controller, auth, tabID) = (fixture.controller, fixture.owner, UUID())

        // Conditional mediation falls back when NOT armed, without prompting Touch ID.
        let conditional = await fixture.ask(in: tabID, ["mediation": "conditional"])
        XCTAssertEqual(conditional["fallback"] as? Bool, true)
        XCTAssertEqual(auth.asked, 0)

        // Simulate `vault_passkey`: authorize once (prompts Touch ID once, leaves signCount at 4) and arm.
        let context = VirtualAuthenticatorContext(
            spaceID: fixture.spaceID,
            spaceDefaultPolicy: .ask,
            actor: "ohm-cli",
            requestConfirmation: { [auth] _, _ in
                (try? await auth.authenticate(reason: "test")) ?? false
            }
        )
        let authorized = try await controller.authenticator.authorizePasskey(
            rpId: "github.com",
            tabOrigin: "https://github.com/login",
            recordID: fixture.metadata.id,
            context: context
        )
        XCTAssertEqual(authorized.signCount, 4)
        XCTAssertEqual(auth.asked, 1)
        XCTAssertTrue(fixture.arm(tabID, isVerified: true))

        // Now the real page `navigator.credentials.get` arrives: consumes pre-authorization,
        // signs the real challenge, increments signCount ONCE (4 -> 5), and does NOT prompt again!
        let answer = await fixture.ask(in: tabID, ["mediation": "optional"])
        XCTAssertNil(answer["fallback"])
        XCTAssertEqual(answer["credentialID"] as? String, fixture.metadata.credentialIDBase64URL)
        XCTAssertEqual(auth.asked, 1)
        let count = try await fixture.signCount()
        XCTAssertEqual(count, 5)
    }

    func testSpaceDefaultAlwaysYoloAndPerCredentialOverride() async throws {
        // Imported passkey starts with `agentPolicy: nil` so it inherits Space Default.
        let fixture = try await Fixture(site: "canvas.mit.edu", defaults: try preferences())
        let (controller, id, tabID) = (fixture.controller, fixture.metadata.credentialIDBase64URL, UUID())

        // 1. Default Space policy is `.never` -> blocked with fallback.
        let blocked = await fixture.ask()
        XCTAssertEqual(blocked["fallback"] as? Bool, true)

        // 2. Flip Space Default to `.always` (YOLO):
        //    - Unarmed web-page requests still require real confirmation even under `.always`.
        controller.setSpaceDefaultPolicy(.always, for: fixture.spaceID)
        let unarmed = await fixture.ask()
        XCTAssertEqual(unarmed["credentialID"] as? String, id)
        XCTAssertEqual(fixture.owner.asked, 1)

        //    - Agent-armed requests sign immediately without prompting.
        // 3. Pinning an explicit per-credential `.never` override blocks it even in YOLO Space.
        // 4. Clearing the override (`nil`) falls back to Space Default (`.always`) again.
        for policy in [nil, VaultAgentPolicy.never, nil] {
            controller.setCredentialPolicy(policy, for: fixture.metadata.id, in: fixture.spaceID)
            fixture.arm(tabID, preAuthorized: false)
            let answer = await fixture.ask(in: tabID)
            XCTAssertEqual(answer["credentialID"] as? String, policy == .never ? nil : id)
            XCTAssertEqual(answer["fallback"] as? Bool, policy == .never ? true : nil)
        }
        XCTAssertEqual(fixture.owner.asked, 1)
    }

    // MARK: - Actions - The person's own requests

    /// A two-factor page names several passkeys and its parent domain. What agents may use has no say in
    /// the person's own sign-in, which always verifies them.
    func testThePersonsOwnSignInUsesThePasskeyThePageNames() async throws {
        let (controller, auth, spaceID) = passkeyFixture()
        let key = P256.Signing.PrivateKey()
        let metadata = VaultPasskeyMetadata(
            spaceID: spaceID, credentialID: Data([2, 2]), rpId: "example.com", userHandle: Data("a".utf8),
            userName: "maple", userDisplayName: "Maple")
        try await controller.passkeyStore.savePasskey(
            VaultPasskeyRecord(metadata: metadata, privateKeyData: key.derRepresentation), in: spaceID)
        func ask(_ verification: String, naming ids: [Data], isPersonsOwn: Bool = true) async -> [String: Any] {
            await controller.handleWebAuthnMessage(
                [
                    "kind": "get", "rpId": "example.com", "challenge": VaultBase64URL.encode(Data("c".utf8)),
                    "allowCredentials": ids.map(VaultBase64URL.encode), "mediation": "optional",
                    "userVerification": verification,
                ],
                tabID: UUID(), tabOrigin: "https://login.example.com", spaceID: spaceID, isPrivate: false,
                isLocked: false, isPersonsOwn: isPersonsOwn, answersAlone: true)
        }

        for verification in ["preferred", "required"] {
            let answer = await ask(verification, naming: [Data([1]), Data([2, 2]), Data([3])])
            func part(_ name: String) throws -> Data {
                try XCTUnwrap((answer[name] as? String).flatMap(VaultBase64URL.decode), "\(verification) \(name)")
            }
            XCTAssertEqual(try part("credentialID"), metadata.credentialID)
            XCTAssertEqual(try part("authenticatorData").prefix(32), Data(SHA256.hash(data: Data("example.com".utf8))))
            XCTAssertEqual(try part("authenticatorData")[32], 0x05, "Signed without verifying the person")
            let signature = try P256.Signing.ECDSASignature(derRepresentation: try part("signature"))
            let signed = try part("authenticatorData") + Data(SHA256.hash(data: try part("clientDataJSON")))
            XCTAssertTrue(key.publicKey.isValidSignature(signature, for: signed))
        }
        XCTAssertEqual(auth.asked, 2)

        let unknown = await ask("preferred", naming: [Data([1])])
        XCTAssertEqual(unknown["fallback"] as? Bool, true, "Nothing in Ohm answers, which the person is told.")
        let agents = await ask("preferred", naming: [], isPersonsOwn: false)
        XCTAssertEqual(agents["refused"] as? String, "NotAllowedError")
        XCTAssertEqual(auth.asked, 2, "An agent the policy turns away doesn't get to ask.")
        auth.approves = false
        let declined = await ask("required", naming: [])
        XCTAssertEqual(declined["refused"] as? String, "NotAllowedError")
    }

    func testAPasskeyIsCreatedOnlyForThePersonAndOncePerAccount() async throws {
        let (controller, auth, spaceID) = passkeyFixture()
        func create(
            _ changes: [String: Any] = [:], isPersonsOwn: Bool = true, answersAlone: Bool = true
        ) async -> [String: Any] {
            let request: [String: Any] = [
                "kind": "create", "rpId": "example.com", "challenge": VaultBase64URL.encode(Data("c".utf8)),
                "userHandle": VaultBase64URL.encode(Data("a".utf8)), "userName": "maple", "algorithms": [-8, -7, -257],
            ]
            return await controller.handleWebAuthnMessage(
                request.merging(changes) { $1 }, tabID: UUID(), tabOrigin: "https://login.example.com",
                spaceID: spaceID, isPrivate: false, isLocked: false, isPersonsOwn: isPersonsOwn,
                answersAlone: answersAlone)
        }

        // The system keeps new passkeys where it may, and no request below is one Ohm can keep.
        let system = await create(answersAlone: false)
        XCTAssertEqual(system["fallback"] as? Bool, true)
        for change in [["algorithms": [-257]], ["isForSecurityKey": true], ["mediation": "conditional"]]
            as [[String: Any]]
        {
            let answer = await create(change)
            XCTAssertEqual(answer["fallback"] as? Bool, true, "\(change)")
        }
        let agents = await create(isPersonsOwn: false)
        XCTAssertEqual(agents["refused"] as? String, "NotAllowedError")
        let elsewhere = await create(["rpId": "other.test"])
        XCTAssertEqual(elsewhere["refused"] as? String, "NotAllowedError")
        XCTAssertEqual(auth.asked, 0)

        auth.approves = false
        let declined = await create()
        XCTAssertEqual(declined["refused"] as? String, "NotAllowedError")
        let none = try await controller.passkeyStore.passkeys(in: spaceID)
        XCTAssertTrue(none.isEmpty)

        auth.approves = true
        let made = await create()
        let id = try XCTUnwrap(made["credentialID"] as? String)
        let again = await create(["excludeCredentials": [id]])
        XCTAssertEqual(again["refused"] as? String, "InvalidStateError")
        let kept = try await controller.passkeyStore.passkeys(in: spaceID)
        XCTAssertEqual(kept.map(\.credentialIDBase64URL), [id])
    }

    private func passkeyFixture() -> (OhmAgentVaultController, DeviceOwner, UUID) {
        let auth = DeviceOwner()
        let controller = OhmAgentVaultController(isolated: true, deviceAuthenticator: auth)
        controller.spaceLockChecker = { _ in false }
        return (controller, auth, UUID())
    }

    func testSpaceLockFlipBeforeSigningBlocksAlwaysAndPreAuthorizedAssertion() async throws {
        actor LockFlippingStore: VaultPasskeyStoring {
            private let base = InMemoryVaultPasskeyStore()
            private let onRecordRead: @Sendable () async -> Void
            private var didFlip = false

            init(onRecordRead: @escaping @Sendable () async -> Void) {
                self.onRecordRead = onRecordRead
            }

            func passkeys(in spaceID: UUID) async -> [VaultPasskeyMetadata] {
                await base.passkeys(in: spaceID)
            }

            func passkeys(matchingRPID rpId: String, in spaceID: UUID) async -> [VaultPasskeyMetadata] {
                await base.passkeys(matchingRPID: rpId, in: spaceID)
            }

            func passkeyRecord(id: UUID, in spaceID: UUID) async -> VaultPasskeyRecord? {
                if !didFlip {
                    didFlip = true
                    await onRecordRead()
                }
                return await base.passkeyRecord(id: id, in: spaceID)
            }

            func savePasskey(_ record: VaultPasskeyRecord, in spaceID: UUID) async {
                await base.savePasskey(record, in: spaceID)
            }

            func deletePasskey(id: UUID, in spaceID: UUID) async {
                await base.deletePasskey(id: id, in: spaceID)
            }
        }

        @MainActor final class LockState {
            var isLocked = false
        }

        let tabID = UUID()
        let lockState = LockState()
        let fixture = try await Fixture(
            policy: .always, signCount: 6,
            store: LockFlippingStore { await MainActor.run { lockState.isLocked = true } })
        let controller = fixture.controller
        controller.spaceLockChecker = { [spaceID = fixture.spaceID] id in id == spaceID && lockState.isLocked }
        XCTAssertTrue(fixture.arm(tabID))

        // 1. Through `handleWebAuthnMessage`: Space locks after initial checks and before signing.
        let answer = await fixture.ask(in: tabID)
        XCTAssertEqual(answer["fallback"] as? Bool, true)
        XCTAssertTrue(lockState.isLocked)

        // 2. Directly through `authenticator.assert`: `.always` + `preAuthorized: true` still throws
        // `lockedSpaceBlocked` when `isSpaceLockedCheck` returns true right before signing.
        let directContext = VirtualAuthenticatorContext(
            spaceID: fixture.spaceID, spaceDefaultPolicy: .always, actor: "test", isAgentInitiated: true,
            isSpaceLockedCheck: { true })
        do {
            _ = try await controller.authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://github.com/login",
                challenge: Data("direct-race-challenge".utf8),
                preferredRecordID: fixture.metadata.id,
                preAuthorized: true,
                context: directContext
            )
            XCTFail("Expected OhmVaultError.lockedSpaceBlocked")
        } catch let error as OhmVaultError {
            XCTAssertEqual(error, .lockedSpaceBlocked)
        }

        let count = try await fixture.signCount()
        XCTAssertEqual(count, 6)
        XCTAssertEqual(fixture.owner.asked, 0)
        await assertDenied("Locked Space blocked", by: controller)
    }

    func testSharedVaultControllerEnforcesCrossConnectionDocumentIsolation() {
        let controller = OhmAgentVaultController(isolated: true)
        let tabID = UUID()

        // Connection A starts a custom script on document 3; Connection B sees conflict both while
        // in flight (even on another token) and after completion on document 3.
        controller.beginCustomEvaluation(forTab: tabID, documentToken: 3)
        XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: tabID, documentToken: 3))
        XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: tabID, documentToken: 4))

        controller.endCustomEvaluation(forTab: tabID)
        XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: tabID, documentToken: 3))
        XCTAssertFalse(controller.hasCustomEvaluationConflict(forTab: tabID, documentToken: 4))

        // Connection A marks document 4 as Vault-filled; Connection B sees it until navigation or tab close.
        controller.markVaultFilled(forTab: tabID, documentToken: 4)
        XCTAssertTrue(controller.isVaultFilledDocument(forTab: tabID, documentToken: 4))
        XCTAssertFalse(controller.isVaultFilledDocument(forTab: tabID, documentToken: 5))

        controller.clearTrackedSecrets(forTab: tabID)
        XCTAssertFalse(controller.hasCustomEvaluationConflict(forTab: tabID, documentToken: 3))
        XCTAssertFalse(controller.isVaultFilledDocument(forTab: tabID, documentToken: 4))
    }

    func testAgentWorldPreflightBlocksVaultFillAfterPageWorldScriptAndPushState() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let delegate = NavigationFinishedDelegate()
        webView.navigationDelegate = delegate
        let html = """
            <!doctype html><html><body>
              <form><input id="u" type="email"><input id="p" type="password"></form>
            </body></html>
            """
        let baseURL = try XCTUnwrap(URL(string: "https://login.example.com/sign-in"))
        try await delegate.load(html: html, baseURL: baseURL, in: webView)

        let preflightBody = OhmOhmBrowserBridge.agentWorldPreflightBody(expectedOrigin: "https://login.example.com")
        let preflightResult =
            try await webView.callAsyncJavaScript(
                preflightBody, arguments: [:], in: nil, contentWorld: .defaultClient
            ) as? [String: Any]
        XCTAssertEqual(preflightResult?["ok"] as? Bool, true)

        let pageScript = OhmOhmBrowserBridge.atomicEvaluateBody(
            expectedOrigin: "https://login.example.com",
            scriptBody: "history.pushState({}, '', '/next'); return location.pathname;",
            isExpression: false
        )
        let pageResult =
            try await webView.callAsyncJavaScript(
                pageScript, arguments: [:], in: nil, contentWorld: .page
            ) as? [String: Any]
        XCTAssertEqual(pageResult?["ok"] as? Bool, true)
        XCTAssertEqual(pageResult?["value"] as? String, "/next")

        let fillScript = ProbeScript.vaultFillLoginScript(
            username: "alice@example.com",
            password: "s3cr3t-password",
            expectedOrigin: "https://login.example.com"
        )
        let fillResult =
            try await webView.callAsyncJavaScript(
                "return (\(fillScript));", arguments: [:], in: nil, contentWorld: .defaultClient
            ) as? [String: Any]
        XCTAssertEqual(fillResult?["ok"] as? Bool, false)
        XCTAssertEqual(fillResult?["error"] as? String, "custom_script_ran")

        let values =
            try await webView.callAsyncJavaScript(
                "return [document.getElementById('u').value, document.getElementById('p').value];",
                arguments: [:], in: nil, contentWorld: .page
            ) as? [String]
        XCTAssertEqual(values, ["", ""])

        // If a same-origin document replaces the preflighted document before `.page` executes,
        // the post-eval `.agent` stamp marks the replacement document before Vault exclusion lifts,
        // and fallback tab taint blocks all document tokens when post-stamping fails.
        try await delegate.load(html: html, baseURL: baseURL, in: webView)
        _ = try await webView.callAsyncJavaScript(
            OhmOhmBrowserBridge.atomicEvaluateBody(
                expectedOrigin: "https://login.example.com",
                scriptBody: "return 'ran-on-replaced';",
                isExpression: false
            ),
            arguments: [:], in: nil, contentWorld: .page
        )
        let postStamped =
            try await webView.callAsyncJavaScript(
                OhmOhmBrowserBridge.agentWorldPostStampBody,
                arguments: [:], in: nil, contentWorld: .defaultClient
            ) as? Bool
        XCTAssertEqual(postStamped, true)

        let replacedFill =
            try await webView.callAsyncJavaScript(
                "return (\(fillScript));", arguments: [:], in: nil, contentWorld: .defaultClient
            ) as? [String: Any]
        XCTAssertEqual(replacedFill?["ok"] as? Bool, false)
        XCTAssertEqual(replacedFill?["error"] as? String, "custom_script_ran")

        // Even when the post-stamp reports true, a navigation during eval or post-stamping makes
        // document identity uncertain and must taint the entire tab until confirmed removal.
        let controller = OhmAgentVaultController(isolated: true)
        for (evaluated, stamped, isStamped) in [(1, 1, true), (2, 2, true), (1, 2, true), (1, 1, false)] {
            let tab = UUID()
            controller.beginCustomEvaluation(forTab: tab, documentToken: 1)
            controller.finalizePageWorldEvaluation(
                forTab: tab, expectedDocumentToken: 1, postEvalDocumentToken: evaluated,
                postStampDocumentToken: stamped, postStampSucceeded: isStamped)
            controller.endCustomEvaluation(forTab: tab)
            XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: tab, documentToken: 1))
            let isCertain = evaluated == 1 && stamped == 1 && isStamped
            XCTAssertEqual(controller.hasCustomEvaluationConflict(forTab: tab, documentToken: 99), !isCertain)

            controller.clearTrackedSecrets(forTab: tab)
            XCTAssertFalse(controller.hasCustomEvaluationConflict(forTab: tab, documentToken: 99))
        }
    }

    func testSpaceVaultCopyAndDeleteTransfersPasskeysAndClearsSourcePolicy() async throws {
        let store = InMemoryVaultPasskeyStore()
        let controller = OhmAgentVaultController(isolated: true, passkeyStore: store, defaults: try preferences())
        let sourceSpace = UUID()
        let successorSpace = UUID()
        let record = Self.passkey(for: "example.com", in: sourceSpace)
        let duplicateSourceRecord = Self.passkey(for: "dup.example", in: sourceSpace, credentialID: [0xDD, 0xEE])
        let existingSuccessorDuplicate = Self.passkey(
            for: "dup.example", in: successorSpace, credentialID: [0xDD, 0xEE])
        await store.savePasskey(record, in: sourceSpace)
        await store.savePasskey(duplicateSourceRecord, in: sourceSpace)
        await store.savePasskey(existingSuccessorDuplicate, in: successorSpace)
        controller.setSpaceDefaultPolicy(.always, for: sourceSpace)
        controller.setSpaceDefaultPolicy(.always, for: successorSpace)
        controller.setCredentialPolicy(.never, for: record.metadata.id, in: sourceSpace)
        controller.setCredentialPolicy(.never, for: duplicateSourceRecord.metadata.id, in: sourceSpace)

        // Transferring to a successor preserves copied passkey ID + `.never` override, while cleaning up
        // the source Space's scoped override for a duplicate skipped under a different successor ID.
        try await controller.copySpaceVault(from: sourceSpace, to: successorSpace)
        try await controller.deleteSpaceVault(in: sourceSpace)

        let remainingSource = await store.passkeys(in: sourceSpace)
        let copiedSuccessor = await store.passkeys(in: successorSpace)
        XCTAssertTrue(remainingSource.isEmpty)
        XCTAssertEqual(copiedSuccessor.count, 2)
        XCTAssertTrue(copiedSuccessor.contains(where: { $0.id == record.metadata.id && $0.spaceID == successorSpace }))
        XCTAssertTrue(copiedSuccessor.contains(where: { $0.id == existingSuccessorDuplicate.metadata.id }))
        XCTAssertEqual(controller.spaceDefaultPolicy(for: sourceSpace), .never)
        XCTAssertEqual(controller.spaceDefaultPolicy(for: successorSpace), .always)
        XCTAssertNil(controller.credentialPolicyOverride(for: duplicateSourceRecord.metadata.id, in: sourceSpace))
        XCTAssertNil(controller.credentialPolicyOverride(for: duplicateSourceRecord.metadata.id, in: successorSpace))
        XCTAssertEqual(controller.credentialPolicyOverride(for: record.metadata.id, in: successorSpace), .never)

        // Deleting a Space without a successor removes its Space-scoped per-passkey override from defaults.
        try await controller.deleteSpaceVault(in: successorSpace)
        XCTAssertNil(controller.credentialPolicyOverride(for: record.metadata.id, in: successorSpace))
        XCTAssertEqual(controller.spaceDefaultPolicy(for: successorSpace), .never)
    }

    func testPrivateSpaceWebAuthnDenialsDoNotRecordAuditEntries() async throws {
        let fixture = try await Fixture()
        for isMainFrame in [true, false] {
            let answer = await fixture.ask(isPrivate: true, isMainFrame: isMainFrame)
            XCTAssertEqual(answer["fallback"] as? Bool, true)
        }
        let context = VirtualAuthenticatorContext(
            spaceID: fixture.spaceID, isPrivateSpace: true, spaceDefaultPolicy: .always, actor: "test")
        do {
            _ = try await fixture.controller.authenticator.assert(
                rpId: "github.com", tabOrigin: "https://github.com", challenge: Data("challenge".utf8),
                context: context)
            XCTFail("Expected privateSpaceBlocked")
        } catch {
            XCTAssertEqual(error as? OhmVaultError, .privateSpaceBlocked)
        }

        let entries = await fixture.controller.auditLog.recent()
        XCTAssertTrue(entries.isEmpty)
    }

    func testUnarmedWebAuthnRequiresConfirmationEvenUnderAlwaysAndRefusesWhenDeclined() async throws {
        let fixture = try await Fixture(policy: .always, defaults: try preferences())
        fixture.owner.approves = false
        fixture.controller.setSpaceDefaultPolicy(.always, for: fixture.spaceID)

        let answer = await fixture.ask()
        XCTAssertEqual(answer["fallback"] as? Bool, true)
        XCTAssertEqual(fixture.owner.asked, 1)
        let count = try await fixture.signCount()
        XCTAssertEqual(count, 2)
    }

    func testArmedPasskeyRejectsOriginMismatchSharingSameRPID() async throws {
        let fixture = try await Fixture(policy: .ask)
        let (controller, tabID) = (fixture.controller, UUID())
        fixture.arm(tabID)

        // Direct consumption on a different origin sharing the same RP ID must fail and clear the arming.
        XCTAssertNil(
            controller.consumeArmedPasskey(tabID: tabID, rpId: "github.com", origin: "https://gist.github.com"))
        XCTAssertNil(controller.consumeArmedPasskey(tabID: tabID, rpId: "github.com", origin: "https://github.com"))

        // Same check through `handleWebAuthnMessage`: navigating to another origin sharing the RP ID cannot use pre-auth.
        fixture.owner.approves = false
        fixture.arm(tabID)
        let answer = await fixture.ask(from: "https://gist.github.com/login", in: tabID)
        XCTAssertEqual(answer["fallback"] as? Bool, true)
        XCTAssertEqual(fixture.owner.asked, 1)
        let count = try await fixture.signCount()
        XCTAssertEqual(count, 2)
    }

    func testDeletingSpacePreservesOtherSpaceScopedPolicyOverrides() async throws {
        let store = InMemoryVaultPasskeyStore()
        let defaults = try preferences()
        let controller = OhmAgentVaultController(isolated: true, passkeyStore: store, defaults: defaults)
        let spaceA = UUID()
        let spaceB = UUID()
        let sharedID = UUID()
        for space in [spaceA, spaceB] {
            await store.savePasskey(Self.passkey(for: "shared.example", in: space, id: sharedID), in: space)
        }

        controller.setSpaceDefaultPolicy(.always, for: spaceA)
        controller.setSpaceDefaultPolicy(.always, for: spaceB)
        controller.setCredentialPolicy(.always, for: sharedID, in: spaceA)
        controller.setCredentialPolicy(.never, for: sharedID, in: spaceB)

        // Legacy global override keys must be ignored so clearing a Space-scoped
        // override cleanly inherits the Space Default without reviving an old grant.
        let legacyOnlyID = UUID()
        let legacyKey = "ohm.vault.policy.credential.\(legacyOnlyID.uuidString.lowercased())"
        defaults.set(VaultAgentPolicy.always.rawValue, forKey: legacyKey)
        XCTAssertNil(controller.credentialPolicyOverride(for: legacyOnlyID, in: spaceB))
        controller.setCredentialPolicy(.ask, for: legacyOnlyID, in: spaceB)
        XCTAssertEqual(controller.credentialPolicyOverride(for: legacyOnlyID, in: spaceB), .ask)
        controller.setCredentialPolicy(nil, for: legacyOnlyID, in: spaceB)
        XCTAssertNil(controller.credentialPolicyOverride(for: legacyOnlyID, in: spaceB))
        controller.setSpaceDefaultPolicy(.never, for: spaceB)
        XCTAssertEqual(controller.policyChoice(for: legacyOnlyID, in: spaceB), .never)
        controller.setSpaceDefaultPolicy(.always, for: spaceB)

        try await controller.deleteSpaceVault(in: spaceA)

        XCTAssertNil(controller.credentialPolicyOverride(for: sharedID, in: spaceA))
        XCTAssertEqual(controller.credentialPolicyOverride(for: sharedID, in: spaceB), .never)
        XCTAssertNil(controller.credentialPolicyOverride(for: legacyOnlyID, in: spaceB))
    }

    func testPreAuthorizedWithoutUserVerificationDoesNotClaimUVAndRejectsInvalidOrigin() async throws {
        let fixture = try await Fixture(site: "example.com", policy: .ask)
        let tabID = UUID()

        // Invalid or empty origin must refuse to arm.
        XCTAssertFalse(fixture.arm(tabID, at: "", isVerified: true))
        XCTAssertFalse(fixture.arm(tabID, at: "not-a-valid-origin", isVerified: true))
        XCTAssertNil(
            fixture.controller.consumeArmedPasskey(tabID: tabID, rpId: "example.com", origin: "https://example.com"))

        // Pre-authorized without UV must re-verify under `.ask` with `userVerification: "required"`.
        fixture.owner.approves = false
        XCTAssertTrue(fixture.arm(tabID))
        let denied = await fixture.ask(in: tabID, ["userVerification": "required"])
        XCTAssertEqual(denied["fallback"] as? Bool, true)
        XCTAssertEqual(fixture.owner.asked, 1)

        // When user verification actually approves, UV bit (0x04) is set in authenticatorData flags (byte 32).
        fixture.owner.approves = true
        XCTAssertTrue(fixture.arm(tabID))
        let allowed = await fixture.ask(in: tabID, ["userVerification": "required"])
        XCTAssertNil(allowed["fallback"])
        let authData = try XCTUnwrap(VaultBase64URL.decode(try XCTUnwrap(allowed["authenticatorData"] as? String)))
        XCTAssertGreaterThan(authData.count, 32)
        XCTAssertNotEqual(authData[32] & 0x04, 0)
        XCTAssertEqual(fixture.owner.asked, 2)
    }

    func testSpaceSuccessionCopiesLoginOverridesTOTPExtrasAndMatchesSecondaryOrigins() async throws {
        let controller = OhmAgentVaultController(isolated: true, defaults: try preferences())
        let vault = KeychainCredentialVault.inMemory()
        let browser = BrowserStore(seed: SessionState.Seed.preview, credentialVault: vault)
        try browser.addSpace()
        let spaces = browser.spaceModels
        XCTAssertGreaterThanOrEqual(spaces.count, 2)
        let sourceSpace = spaces[0].id
        let successorSpace = spaces[1].id

        let primaryOrigin = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://primary.example"))))
        let secondaryOrigin = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://alt.example"))))
        let descriptor = CredentialDescriptor(
            spaceID: sourceSpace,
            origin: primaryOrigin,
            username: "totp-only",
            displayName: "TOTP Only",
            sites: [secondaryOrigin]
        )
        try await vault.save(BrowserCredential(descriptor: descriptor, password: ""), in: sourceSpace)
        let otpauth = "otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example"
        try await vault.saveExtras(
            BrowserCredentialExtras(notes: "Recovery note", codeLink: otpauth),
            for: descriptor,
            in: sourceSpace
        )
        controller.setCredentialPolicy(.never, for: descriptor.id, in: sourceSpace)

        // Summaries must match secondary origins and report `hasPassword: false` for TOTP-only logins.
        let secondarySummaries = try await controller.listSummaries(
            in: sourceSpace,
            browser: browser,
            originFilter: "https://alt.example/signin"
        )
        XCTAssertEqual(secondarySummaries.count, 1)
        XCTAssertEqual(secondarySummaries[0].id, descriptor.id)
        XCTAssertFalse(secondarySummaries[0].hasPassword)
        XCTAssertTrue(secondarySummaries[0].hasTOTP)

        // Space succession copies credential, companion TOTP extras, and login policy override.
        try await vault.copyAll(from: sourceSpace, to: successorSpace)
        let sourceIDs = try await vault.descriptors(in: sourceSpace).map(\.id)
        let destIDs = Set(try await vault.descriptors(in: successorSpace).map(\.id))
        try await controller.copySpaceVault(
            from: sourceSpace,
            to: successorSpace,
            loginCredentialIDs: sourceIDs.filter { destIDs.contains($0) }
        )
        try await vault.deleteAll(in: sourceSpace)
        try await controller.deleteSpaceVault(in: sourceSpace)

        let copiedExtras = try await vault.extras(id: descriptor.id, in: successorSpace)
        XCTAssertEqual(copiedExtras?.codeLink, otpauth)
        XCTAssertEqual(copiedExtras?.notes, "Recovery note")
        XCTAssertEqual(controller.credentialPolicyOverride(for: descriptor.id, in: successorSpace), .never)
        XCTAssertNil(controller.credentialPolicyOverride(for: descriptor.id, in: sourceSpace))
    }

    func testOhmAskTrustFollowsThePermissionMode() {
        var trust = OhmAskTrust(dial: .handsFree, trustedSites: ["bank.example"])
        trust.trust("bank.example")
        let readAction = ProposedBrowserAction(kind: .read, origin: "https://bank.example", targetSummary: "Read page")
        let writeAction = ProposedBrowserAction(
            kind: .submit, origin: "https://bank.example", targetSummary: "Submit transfer")

        // Missing taint fails closed to `.ask`.
        XCTAssertEqual(trust.decision(for: readAction, taint: nil, sourceOrigin: "https://bank.example"), .ask)

        // Untainted read is allowed under hands-free / trusted site (including canonical URL origin).
        var cleanTaint = ScopeTaintGate()
        cleanTaint.configure(attachedTabs: 1, isPrivate: false)
        XCTAssertEqual(trust.decision(for: readAction, taint: cleanTaint, sourceOrigin: "https://bank.example"), .allow)
        var askTrusted = OhmAskTrust(dial: .ask, trustedSites: [])
        askTrusted.trust("bank.example")
        XCTAssertEqual(
            askTrusted.decision(for: readAction, taint: cleanTaint, sourceOrigin: "https://bank.example"), .allow)

        // A submit after a signed-in page runs in Full Access, and waits for the person even on a trusted site in Ask.
        var tainted = ScopeTaintGate()
        tainted.configure(attachedTabs: 1, isPrivate: false)
        tainted.markReadUntrusted()
        tainted.markReadCredentialed()
        XCTAssertEqual(
            trust.decision(for: writeAction, taint: tainted, sourceOrigin: "https://evil.example"), .allow)
        XCTAssertEqual(
            askTrusted.decision(for: writeAction, taint: tainted, sourceOrigin: "https://evil.example"), .ask)
        let payment = ProposedBrowserAction(kind: .pay, origin: "https://bank.example", targetSummary: "Pay")
        XCTAssertEqual(trust.decision(for: payment, taint: tainted, sourceOrigin: "https://bank.example"), .ask)
    }

    func testAnAgentWorksFreelyInItsFolderOnlyAsThePersonSaid() {
        for (dial, editsFiles, isFree) in [
            (TrustDialMode.look, true, false), (.ask, false, false), (.ask, true, true), (.handsFree, false, true),
        ] {
            XCTAssertEqual(AskPermissions(dial: dial, editsFiles: editsFiles).worksFreely, isFree)
        }
    }

    func testNoQuestionsHoldsOnlyInFullAccess() {
        XCTAssertTrue(OhmAskTrust(dial: .handsFree, trustedSites: []).permissions(asking: .none).asksNothing)
        XCTAssertFalse(OhmAskTrust(dial: .ask, trustedSites: []).permissions(asking: .none).asksNothing)
        XCTAssertFalse(OhmAskTrust(dial: .handsFree, trustedSites: []).permissions(asking: .standard).asksNothing)
    }

    func testPaymentsAllowedBeforeStayExactlyThat() {
        XCTAssertEqual(OhmAskQuestions.questions(storedAs: Data([1])), .exceptPayments)
        XCTAssertEqual(OhmAskQuestions.questions(storedAs: Data("none".utf8)), .none)
        XCTAssertEqual(OhmAskQuestions.questions(storedAs: nil), .standard)
        XCTAssertEqual(OhmAskQuestions.questions(storedAs: Data("other".utf8)), .standard)
    }
}

@MainActor
private final class NavigationFinishedDelegate: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func load(html: String, baseURL: URL, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(html, baseURL: baseURL)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
