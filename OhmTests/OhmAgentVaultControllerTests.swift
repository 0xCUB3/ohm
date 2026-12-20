import CryptoKit
import Foundation
import OhmCore
import OhmPageProbe
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class OhmAgentVaultControllerTests: XCTestCase {
    private final class CountingDeviceAuthenticator: BrowserDeviceAuthenticating {
        var callCount = 0
        var shouldApprove = true

        func authenticate(reason: String) async throws -> Bool {
            callCount += 1
            return shouldApprove
        }
    }

    func testHandleWebAuthnMessageBlocksLockedSpace() async throws {
        let spaceID = UUID()
        let store = InMemoryVaultPasskeyStore()
        let auth = CountingDeviceAuthenticator()
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            deviceAuthenticator: auth
        )

        let privateKey = P256.Signing.PrivateKey()
        let record = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: spaceID,
                credentialID: Data([1, 2, 3, 4]),
                rpId: "github.com",
                userHandle: Data("alice".utf8),
                userName: "alice",
                userDisplayName: "Alice",
                signCount: 2,
                agentPolicy: .whileUnlocked
            ),
            privateKeyData: privateKey.derRepresentation
        )
        await store.savePasskey(record, in: spaceID)

        let body: [String: Any] = [
            "kind": "get",
            "rpId": "github.com",
            "challenge": VaultBase64URL.encode(Data("challenge-bytes".utf8)),
        ]

        // 1. Explicit `isLocked: true` rejects with fallback and does not increment signCount.
        let lockedRes = await controller.handleWebAuthnMessage(
            body,
            tabID: UUID(),
            tabOrigin: "https://github.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: true
        )
        XCTAssertEqual(lockedRes["fallback"] as? Bool, true)

        // 2. `spaceLockChecker` returning true also blocks even if caller passes `isLocked: false`.
        controller.spaceLockChecker = { $0 == spaceID }
        let checkerLockedRes = await controller.handleWebAuthnMessage(
            body,
            tabID: UUID(),
            tabOrigin: "https://github.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(checkerLockedRes["fallback"] as? Bool, true)

        let afterLocked = await store.passkeyRecord(id: record.metadata.id, in: spaceID)
        XCTAssertEqual(afterLocked?.metadata.signCount, 2)
        XCTAssertEqual(auth.callCount, 0)
    }

    func testHandleWebAuthnMessageBlocksSubframe() async throws {
        let spaceID = UUID()
        let store = InMemoryVaultPasskeyStore()
        let auth = CountingDeviceAuthenticator()
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            deviceAuthenticator: auth
        )
        controller.spaceLockChecker = { _ in false }

        let privateKey = P256.Signing.PrivateKey()
        let record = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: spaceID,
                credentialID: Data([5, 6, 7, 8]),
                rpId: "github.com",
                userHandle: Data("alice".utf8),
                userName: "alice",
                userDisplayName: "Alice",
                signCount: 3,
                agentPolicy: .always
            ),
            privateKeyData: privateKey.derRepresentation
        )
        await store.savePasskey(record, in: spaceID)

        let res = await controller.handleWebAuthnMessage(
            [
                "kind": "get",
                "rpId": "github.com",
                "challenge": VaultBase64URL.encode(Data("subframe-challenge".utf8)),
            ],
            tabID: UUID(),
            tabOrigin: "https://github.com",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false,
            isMainFrame: false
        )
        XCTAssertEqual(res["fallback"] as? Bool, true)
        XCTAssertEqual(auth.callCount, 0)

        let after = await store.passkeyRecord(id: record.metadata.id, in: spaceID)
        XCTAssertEqual(after?.metadata.signCount, 3)

        let entries = await controller.auditLog.recent()
        XCTAssertEqual(entries.last?.action, .signPasskey)
        XCTAssertEqual(entries.last?.outcome, .denied)
        XCTAssertEqual(entries.last?.detail, "Subframe WebAuthn blocked")
    }

    func testArmedPreAuthorizedPasskeyPromptsOnceAndIncrementsSignCountOnce() async throws {
        let spaceID = UUID()
        let tabID = UUID()
        let store = InMemoryVaultPasskeyStore()
        let auth = CountingDeviceAuthenticator()
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            deviceAuthenticator: auth
        )
        controller.spaceLockChecker = { _ in false }

        let privateKey = P256.Signing.PrivateKey()
        let metadata = VaultPasskeyMetadata(
            spaceID: spaceID,
            credentialID: Data([9, 8, 7, 6]),
            rpId: "github.com",
            userHandle: Data("alice".utf8),
            userName: "alice",
            userDisplayName: "Alice",
            signCount: 4,
            agentPolicy: .ask
        )
        await store.savePasskey(
            VaultPasskeyRecord(metadata: metadata, privateKeyData: privateKey.derRepresentation),
            in: spaceID
        )

        // Conditional mediation falls back when NOT armed, without prompting Touch ID.
        let conditionalBody: [String: Any] = [
            "kind": "get",
            "rpId": "github.com",
            "challenge": VaultBase64URL.encode(Data("cond-challenge".utf8)),
            "mediation": "conditional",
        ]
        let conditionalRes = await controller.handleWebAuthnMessage(
            conditionalBody,
            tabID: tabID,
            tabOrigin: "https://github.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(conditionalRes["fallback"] as? Bool, true)
        XCTAssertEqual(auth.callCount, 0)

        // Simulate `vault_passkey`: authorize once (prompts Touch ID once, leaves signCount at 4) and arm.
        let context = VirtualAuthenticatorContext(
            spaceID: spaceID,
            spaceDefaultPolicy: .ask,
            actor: "ohm-cli",
            requestConfirmation: { [auth] _, _ in
                (try? await auth.authenticate(reason: "test")) ?? false
            }
        )
        let authorized = try await controller.authenticator.authorizePasskey(
            rpId: "github.com",
            tabOrigin: "https://github.com/login",
            recordID: metadata.id,
            context: context
        )
        XCTAssertEqual(authorized.signCount, 4)
        XCTAssertEqual(auth.callCount, 1)

        XCTAssertTrue(
            controller.armPasskeyAssertion(
                tabID: tabID,
                credentialID: metadata.id,
                rpId: "github.com",
                origin: "https://github.com",
                preAuthorized: true,
                preAuthorizedUserVerified: true
            )
        )

        // Now the real page `navigator.credentials.get` arrives: consumes pre-authorization,
        // signs the real challenge, increments signCount ONCE (4 -> 5), and does NOT prompt again!
        let realChallenge = Data("real-webauthn-challenge".utf8)
        let res = await controller.handleWebAuthnMessage(
            [
                "kind": "get",
                "rpId": "github.com",
                "challenge": VaultBase64URL.encode(realChallenge),
                "mediation": "optional",
            ],
            tabID: tabID,
            tabOrigin: "https://github.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertNil(res["fallback"])
        XCTAssertEqual(res["credentialID"] as? String, metadata.credentialIDBase64URL)
        XCTAssertEqual(auth.callCount, 1)

        let updated = await store.passkeyRecord(id: metadata.id, in: spaceID)
        XCTAssertEqual(updated?.metadata.signCount, 5)
    }

    func testSpaceDefaultAlwaysYoloAndPerCredentialOverride() async throws {
        let spaceID = UUID()
        let suiteName = "app.ohm.tests.vault-policy.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = InMemoryVaultPasskeyStore()
        let auth = CountingDeviceAuthenticator()
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            defaults: defaults,
            deviceAuthenticator: auth
        )
        controller.spaceLockChecker = { _ in false }

        // Imported passkey starts with `agentPolicy: nil` so it inherits Space Default.
        let privateKey = P256.Signing.PrivateKey()
        let metadata = VaultPasskeyMetadata(
            spaceID: spaceID,
            credentialID: Data([7, 7, 7, 7]),
            rpId: "canvas.mit.edu",
            userHandle: Data("skula".utf8),
            userName: "skula",
            userDisplayName: "Alexander",
            signCount: 0,
            agentPolicy: nil
        )
        await store.savePasskey(
            VaultPasskeyRecord(metadata: metadata, privateKeyData: privateKey.derRepresentation),
            in: spaceID
        )

        let body: [String: Any] = [
            "kind": "get",
            "rpId": "canvas.mit.edu",
            "challenge": VaultBase64URL.encode(Data("yolo-challenge".utf8)),
        ]

        // 1. Default Space policy is `.never` -> blocked with fallback.
        let blockedRes = await controller.handleWebAuthnMessage(
            body,
            tabID: UUID(),
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(blockedRes["fallback"] as? Bool, true)

        // 2. Flip Space Default to `.always` (YOLO):
        //    - Unarmed web-page requests still require real confirmation even under `.always`.
        controller.setSpaceDefaultPolicy(.always, for: spaceID)
        let unarmedTabID = UUID()
        let unarmedRes = await controller.handleWebAuthnMessage(
            body,
            tabID: unarmedTabID,
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertNil(unarmedRes["fallback"])
        XCTAssertEqual(unarmedRes["credentialID"] as? String, metadata.credentialIDBase64URL)
        XCTAssertEqual(auth.callCount, 1)

        //    - Agent-armed requests sign immediately without prompting.
        let armedTabID = UUID()
        controller.armPasskeyAssertion(
            tabID: armedTabID,
            credentialID: metadata.id,
            rpId: "canvas.mit.edu",
            origin: "https://canvas.mit.edu",
            preAuthorized: false
        )
        let yoloRes = await controller.handleWebAuthnMessage(
            body,
            tabID: armedTabID,
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertNil(yoloRes["fallback"])
        XCTAssertEqual(yoloRes["credentialID"] as? String, metadata.credentialIDBase64URL)
        XCTAssertEqual(auth.callCount, 1)

        // 3. Pinning an explicit per-credential `.never` override blocks it even in YOLO Space.
        controller.setCredentialPolicy(.never, for: metadata.id, in: spaceID)
        controller.armPasskeyAssertion(
            tabID: armedTabID,
            credentialID: metadata.id,
            rpId: "canvas.mit.edu",
            origin: "https://canvas.mit.edu",
            preAuthorized: false
        )
        let pinnedBlockedRes = await controller.handleWebAuthnMessage(
            body,
            tabID: armedTabID,
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(pinnedBlockedRes["fallback"] as? Bool, true)

        // 4. Clearing the override (`nil`) falls back to Space Default (`.always`) again.
        controller.setCredentialPolicy(nil, for: metadata.id, in: spaceID)
        controller.armPasskeyAssertion(
            tabID: armedTabID,
            credentialID: metadata.id,
            rpId: "canvas.mit.edu",
            origin: "https://canvas.mit.edu",
            preAuthorized: false
        )
        let resumedYoloRes = await controller.handleWebAuthnMessage(
            body,
            tabID: armedTabID,
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertNil(resumedYoloRes["fallback"])
        XCTAssertEqual(resumedYoloRes["credentialID"] as? String, metadata.credentialIDBase64URL)
        XCTAssertEqual(auth.callCount, 1)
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

        let spaceID = UUID()
        let tabID = UUID()
        let lockState = LockState()
        let store = LockFlippingStore {
            await MainActor.run { lockState.isLocked = true }
        }
        let auth = CountingDeviceAuthenticator()
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            deviceAuthenticator: auth
        )
        controller.spaceLockChecker = { id in id == spaceID && lockState.isLocked }

        let privateKey = P256.Signing.PrivateKey()
        let record = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: spaceID,
                credentialID: Data([1, 3, 5, 7]),
                rpId: "github.com",
                userHandle: Data("alice".utf8),
                userName: "alice",
                userDisplayName: "Alice",
                signCount: 6,
                agentPolicy: .always
            ),
            privateKeyData: privateKey.derRepresentation
        )
        await store.savePasskey(record, in: spaceID)
        XCTAssertTrue(
            controller.armPasskeyAssertion(
                tabID: tabID,
                credentialID: record.metadata.id,
                rpId: "github.com",
                origin: "https://github.com"
            )
        )

        // 1. Through `handleWebAuthnMessage`: Space locks after initial checks and before signing.
        let bridgeRes = await controller.handleWebAuthnMessage(
            [
                "kind": "get",
                "rpId": "github.com",
                "challenge": VaultBase64URL.encode(Data("race-challenge".utf8)),
            ],
            tabID: tabID,
            tabOrigin: "https://github.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(bridgeRes["fallback"] as? Bool, true)
        XCTAssertTrue(lockState.isLocked)

        // 2. Directly through `authenticator.assert`: `.always` + `preAuthorized: true` still throws
        // `lockedSpaceBlocked` when `isSpaceLockedCheck` returns true right before signing.
        let directContext = VirtualAuthenticatorContext(
            spaceID: spaceID,
            isPrivateSpace: false,
            isSpaceLocked: false,
            spaceDefaultPolicy: .always,
            actor: "test",
            isAgentInitiated: true,
            isSpaceLockedCheck: { true }
        )
        do {
            _ = try await controller.authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://github.com/login",
                challenge: Data("direct-race-challenge".utf8),
                preferredRecordID: record.metadata.id,
                preAuthorized: true,
                context: directContext
            )
            XCTFail("Expected OhmVaultError.lockedSpaceBlocked")
        } catch let error as OhmVaultError {
            XCTAssertEqual(error, .lockedSpaceBlocked)
        }

        let after = await store.passkeyRecord(id: record.metadata.id, in: spaceID)
        XCTAssertEqual(after?.metadata.signCount, 6)
        XCTAssertEqual(auth.callCount, 0)

        let entries = await controller.auditLog.recent()
        XCTAssertEqual(entries.last?.action, .signPasskey)
        XCTAssertEqual(entries.last?.outcome, .denied)
        XCTAssertEqual(entries.last?.detail, "Locked Space blocked")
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

        let controller = OhmAgentVaultController(isolated: true)
        let stableTab = UUID()
        controller.beginCustomEvaluation(forTab: stableTab, documentToken: 1)
        controller.finalizePageWorldEvaluation(
            forTab: stableTab,
            expectedDocumentToken: 1,
            postEvalDocumentToken: 1,
            postStampDocumentToken: 1,
            postStampSucceeded: true
        )
        controller.endCustomEvaluation(forTab: stableTab)
        XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: stableTab, documentToken: 1))
        XCTAssertFalse(controller.hasCustomEvaluationConflict(forTab: stableTab, documentToken: 2))

        // Even when the post-stamp reports true, a navigation during eval or post-stamping makes
        // document identity uncertain and must taint the entire tab until confirmed removal.
        let shiftedEvalTab = UUID()
        controller.beginCustomEvaluation(forTab: shiftedEvalTab, documentToken: 1)
        controller.finalizePageWorldEvaluation(
            forTab: shiftedEvalTab,
            expectedDocumentToken: 1,
            postEvalDocumentToken: 2,
            postStampDocumentToken: 2,
            postStampSucceeded: true
        )
        controller.endCustomEvaluation(forTab: shiftedEvalTab)
        XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: shiftedEvalTab, documentToken: 99))

        let shiftedPostStampTab = UUID()
        controller.beginCustomEvaluation(forTab: shiftedPostStampTab, documentToken: 1)
        controller.finalizePageWorldEvaluation(
            forTab: shiftedPostStampTab,
            expectedDocumentToken: 1,
            postEvalDocumentToken: 1,
            postStampDocumentToken: 2,
            postStampSucceeded: true
        )
        controller.endCustomEvaluation(forTab: shiftedPostStampTab)
        XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: shiftedPostStampTab, documentToken: 99))

        let failedStampTab = UUID()
        controller.beginCustomEvaluation(forTab: failedStampTab, documentToken: 1)
        controller.finalizePageWorldEvaluation(
            forTab: failedStampTab,
            expectedDocumentToken: 1,
            postEvalDocumentToken: 1,
            postStampDocumentToken: 1,
            postStampSucceeded: false
        )
        controller.endCustomEvaluation(forTab: failedStampTab)
        XCTAssertTrue(controller.hasCustomEvaluationConflict(forTab: failedStampTab, documentToken: 99))

        controller.clearTrackedSecrets(forTab: failedStampTab)
        XCTAssertFalse(controller.hasCustomEvaluationConflict(forTab: failedStampTab, documentToken: 99))
    }

    func testSpaceVaultCopyAndDeleteTransfersPasskeysAndClearsSourcePolicy() async throws {
        let store = InMemoryVaultPasskeyStore()
        let suiteName = "ohm.tests.vault.space-lifecycle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            defaults: defaults
        )
        let sourceSpace = UUID()
        let successorSpace = UUID()
        let privateKey = P256.Signing.PrivateKey()
        let record = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: sourceSpace,
                credentialID: Data([0xAA, 0xBB, 0xCC]),
                rpId: "example.com",
                userHandle: Data("user".utf8),
                userName: "alice",
                userDisplayName: "Alice"
            ),
            privateKeyData: privateKey.derRepresentation
        )
        let duplicateSourceRecord = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: sourceSpace,
                credentialID: Data([0xDD, 0xEE, 0xFF]),
                rpId: "dup.example",
                userHandle: Data("dup".utf8),
                userName: "bob",
                userDisplayName: "Bob"
            ),
            privateKeyData: P256.Signing.PrivateKey().derRepresentation
        )
        let existingSuccessorDuplicate = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: successorSpace,
                credentialID: Data([0xDD, 0xEE, 0xFF]),
                rpId: "dup.example",
                userHandle: Data("dup".utf8),
                userName: "bob",
                userDisplayName: "Bob"
            ),
            privateKeyData: P256.Signing.PrivateKey().derRepresentation
        )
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
        try await controller.deleteSpaceVault(in: sourceSpace, successorID: successorSpace)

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
        XCTAssertEqual(controller.effectivePolicy(for: record.metadata.id, in: successorSpace), .never)

        // Deleting a Space without a successor removes its Space-scoped per-passkey override from defaults.
        try await controller.deleteSpaceVault(in: successorSpace)
        XCTAssertNil(controller.credentialPolicyOverride(for: record.metadata.id, in: successorSpace))
        XCTAssertEqual(controller.spaceDefaultPolicy(for: successorSpace), .never)
    }

    func testPrivateSpaceWebAuthnDenialsDoNotRecordAuditEntries() async {
        let controller = OhmAgentVaultController(isolated: true)
        let spaceID = UUID()
        let payload: [String: Any] = [
            "kind": "get",
            "rpId": "private.example",
            "challenge": VaultBase64URL.encode(Data("challenge".utf8)),
        ]

        let mainRes = await controller.handleWebAuthnMessage(
            payload,
            tabID: UUID(),
            tabOrigin: "https://private.example",
            spaceID: spaceID,
            isPrivate: true,
            isLocked: false,
            isMainFrame: true
        )
        let subframeRes = await controller.handleWebAuthnMessage(
            payload,
            tabID: UUID(),
            tabOrigin: "https://private.example",
            spaceID: spaceID,
            isPrivate: true,
            isLocked: false,
            isMainFrame: false
        )

        let privateContext = VirtualAuthenticatorContext(
            spaceID: spaceID,
            isPrivateSpace: true,
            isSpaceLocked: false,
            spaceDefaultPolicy: .always,
            actor: "test"
        )
        do {
            _ = try await controller.authenticator.assert(
                rpId: "private.example",
                tabOrigin: "https://private.example",
                challenge: Data("challenge".utf8),
                context: privateContext
            )
            XCTFail("Expected privateSpaceBlocked")
        } catch let error as OhmVaultError {
            XCTAssertEqual(error, .privateSpaceBlocked)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(mainRes["fallback"] as? Bool, true)
        XCTAssertEqual(subframeRes["fallback"] as? Bool, true)
        let entries = await controller.auditLog.recent()
        XCTAssertTrue(entries.isEmpty)
    }

    func testCXFImportEnforcesSpaceBindingLockStateSkipsEmptyPasswordAndDeduplicatesRetry() async throws {
        let store = InMemoryVaultPasskeyStore()
        let controller = OhmAgentVaultController(isolated: true, passkeyStore: store)
        let vault = FailingOnceCredentialVault()
        let browser = BrowserStore(seed: SessionState.Seed.preview, credentialVault: vault)
        let spaceID = try XCTUnwrap(browser.selectedSpaceID)
        let otherSpaceID = UUID()

        let batch = CXFImportBatch(
            exporterDisplayName: "Passwords",
            exporterRelyingPartyIdentifier: "com.apple.passwords",
            timestamp: .now,
            logins: [
                CXFImportedLogin(
                    itemID: Data([1]),
                    title: "Alpha",
                    origin: "https://alpha.example",
                    username: "alice",
                    password: "secret-alpha"
                ),
                CXFImportedLogin(
                    itemID: Data([2]),
                    title: "Passwordless",
                    origin: "https://nopass.example",
                    username: "ghost",
                    password: ""
                ),
                CXFImportedLogin(
                    itemID: Data([3]),
                    title: "Beta",
                    origin: "https://beta.example",
                    username: "bob",
                    password: "secret-beta"
                ),
            ],
            passkeys: []
        )

        try await controller.stageImportBatch(batch, into: spaceID, browser: browser)
        XCTAssertEqual(controller.pendingCXFSpaceID, spaceID)

        // Wrong Space is refused.
        do {
            _ = try await controller.commitPendingImport(into: otherSpaceID, browser: browser)
            XCTFail("Expected wrong Space commit to fail")
        } catch let error as OhmVaultError {
            if case .fillFailed = error {} else { XCTFail("Unexpected error: \(error)") }
        }

        // Locked Space is refused.
        controller.spaceLockChecker = { $0 == spaceID }
        do {
            _ = try await controller.commitPendingImport(into: spaceID, browser: browser)
            XCTFail("Expected locked Space commit to fail")
        } catch let error as OhmVaultError {
            XCTAssertEqual(error, .lockedSpaceBlocked)
        }
        controller.spaceLockChecker = { (_: UUID) in false }

        // Fail on the 2nd save ("Beta"), then retry: Alpha must not be duplicated and empty-password skipped.
        await vault.failOnSaveNumber(2)
        do {
            _ = try await controller.commitPendingImport(into: spaceID, browser: browser)
            XCTFail("Expected mid-batch save failure")
        } catch {}
        XCTAssertNotNil(controller.pendingCXFPlan)

        let summary = try await controller.commitPendingImport(into: spaceID, browser: browser)
        XCTAssertNil(controller.pendingCXFPlan)
        XCTAssertNil(controller.pendingCXFSpaceID)
        XCTAssertEqual(summary.newLogins, 2)
        XCTAssertEqual(summary.skippedItems, 1)

        let saved = try await browser.credentialInventory(in: spaceID)
        XCTAssertEqual(saved.map(\.descriptor.username).sorted(), ["alice", "bob"])
    }

    func testCXFUpdateWithEmptyPasswordPreservesExistingPassword() async throws {
        let controller = OhmAgentVaultController(isolated: true)
        let vault = InMemoryCredentialVault()
        let browser = BrowserStore(seed: SessionState.Seed.preview, credentialVault: vault)
        let spaceID = try XCTUnwrap(browser.selectedSpaceID)
        let origin = try XCTUnwrap(URL(string: "https://alpha.example"))

        let existing = try await browser.saveCredential(
            username: "alice",
            password: "existing-secret-password",
            for: origin,
            in: spaceID,
            displayName: "Alpha"
        )

        let totp = try VaultTOTPConfiguration(
            secret: Data("12345678901234567890".utf8),
            issuer: "Alpha",
            accountName: "alice"
        )
        let batch = CXFImportBatch(
            exporterDisplayName: "Passwords",
            exporterRelyingPartyIdentifier: "com.apple.passwords",
            timestamp: .now,
            logins: [
                CXFImportedLogin(
                    itemID: Data([1]),
                    title: "Alpha",
                    origin: "https://alpha.example",
                    username: "alice",
                    password: "",
                    totp: totp
                )
            ],
            passkeys: []
        )

        try await controller.stageImportBatch(batch, into: spaceID, browser: browser)
        let summary = try await controller.commitPendingImport(into: spaceID, browser: browser)
        XCTAssertEqual(summary.updatedLogins, 1)

        let updated = try await browser.credential(id: existing.id, in: spaceID)
        XCTAssertEqual(updated?.password, "existing-secret-password")
        let extras = try await browser.credentialExtras(id: existing.id, in: spaceID)
        XCTAssertEqual(extras?.codeLink, totp.otpauthURI())
    }

    func testCXFCommitRefusesConcurrentStageCancelAndCommit() async throws {
        let controller = OhmAgentVaultController(isolated: true)
        let vault = FailingOnceCredentialVault()
        let browser = BrowserStore(seed: SessionState.Seed.preview, credentialVault: vault)
        let spaceID = try XCTUnwrap(browser.selectedSpaceID)
        let otherSpaceID = UUID()

        let batch = CXFImportBatch(
            exporterDisplayName: "Passwords",
            exporterRelyingPartyIdentifier: "com.apple.passwords",
            timestamp: .now,
            logins: [
                CXFImportedLogin(
                    itemID: Data([1]),
                    title: "Alpha",
                    origin: "https://alpha.example",
                    username: "alice",
                    password: "secret-alpha"
                )
            ],
            passkeys: []
        )
        let otherBatch = CXFImportBatch(
            exporterDisplayName: "Passwords",
            exporterRelyingPartyIdentifier: "com.apple.passwords",
            timestamp: .now,
            logins: [
                CXFImportedLogin(
                    itemID: Data([2]),
                    title: "Gamma",
                    origin: "https://gamma.example",
                    username: "carol",
                    password: "secret-gamma"
                )
            ],
            passkeys: []
        )

        try await controller.stageImportBatch(batch, into: spaceID, browser: browser)

        @MainActor final class PauseState {
            var enteredSave: CheckedContinuation<Void, Never>?
            var releaseSave: CheckedContinuation<Void, Never>?
        }
        let pauseState = PauseState()
        let saveStarted = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                pauseState.enteredSave = continuation
            }
        }
        await vault.setSavePauseHook {
            await MainActor.run {
                pauseState.enteredSave?.resume()
                pauseState.enteredSave = nil
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                Task { @MainActor in
                    pauseState.releaseSave = continuation
                }
            }
        }

        let commitTask = Task {
            try await controller.commitPendingImport(into: spaceID, browser: browser)
        }
        await saveStarted.value
        XCTAssertTrue(controller.isCommittingCXF)

        do {
            try await controller.stageImportBatch(otherBatch, into: otherSpaceID, browser: browser)
            XCTFail("Expected concurrent stageImportBatch to fail")
        } catch let error as OhmVaultError {
            if case .fillFailed = error {} else { XCTFail("Unexpected error: \(error)") }
        }

        do {
            _ = try await controller.commitPendingImport(into: spaceID, browser: browser)
            XCTFail("Expected concurrent commitPendingImport to fail")
        } catch let error as OhmVaultError {
            if case .fillFailed = error {} else { XCTFail("Unexpected error: \(error)") }
        }

        controller.cancelPendingImport()
        XCTAssertEqual(controller.pendingCXFSpaceID, spaceID)
        XCTAssertNotNil(controller.pendingCXFPlan)

        // Wait until the pause continuation has been stored on MainActor.
        while pauseState.releaseSave == nil {
            await Task.yield()
        }
        pauseState.releaseSave?.resume()
        pauseState.releaseSave = nil
        let summary = try await commitTask.value
        XCTAssertEqual(summary.newLogins, 1)
        XCTAssertFalse(controller.isCommittingCXF)
        XCTAssertNil(controller.pendingCXFPlan)

        // Staging suspended across a full commit cycle is invalidated and cannot publish a stale plan.
        try await controller.stageImportBatch(otherBatch, into: spaceID, browser: browser)
        let stagePauseState = PauseState()
        let stageEntered = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                stagePauseState.enteredSave = continuation
            }
        }
        await vault.setDescriptorsPauseHook {
            await MainActor.run {
                stagePauseState.enteredSave?.resume()
                stagePauseState.enteredSave = nil
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                Task { @MainActor in
                    stagePauseState.releaseSave = continuation
                }
            }
        }
        let staleStageTask = Task {
            try await controller.stageImportBatch(otherBatch, into: spaceID, browser: browser)
        }
        await stageEntered.value
        let committedWhileStaging = try await controller.commitPendingImport(into: spaceID, browser: browser)
        XCTAssertEqual(committedWhileStaging.newLogins, 1)
        XCTAssertFalse(controller.isCommittingCXF)
        while stagePauseState.releaseSave == nil {
            await Task.yield()
        }
        stagePauseState.releaseSave?.resume()
        stagePauseState.releaseSave = nil
        do {
            try await staleStageTask.value
            XCTFail("Expected stale stageImportBatch to be rejected after intervening commit")
        } catch let error as OhmVaultError {
            if case .fillFailed = error {} else { XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertNil(controller.pendingCXFPlan)
    }

    func testUnarmedWebAuthnRequiresConfirmationEvenUnderAlwaysAndRefusesWhenDeclined() async throws {
        let spaceID = UUID()
        let suiteName = "app.ohm.tests.vault-unarmed.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = InMemoryVaultPasskeyStore()
        let auth = CountingDeviceAuthenticator()
        auth.shouldApprove = false
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            defaults: defaults,
            deviceAuthenticator: auth
        )
        controller.spaceLockChecker = { _ in false }
        controller.setSpaceDefaultPolicy(.always, for: spaceID)

        let record = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: spaceID,
                credentialID: Data([0x10, 0x20, 0x30, 0x40]),
                rpId: "example.com",
                userHandle: Data("alice".utf8),
                userName: "alice",
                userDisplayName: "Alice",
                signCount: 1,
                agentPolicy: .always
            ),
            privateKeyData: P256.Signing.PrivateKey().derRepresentation
        )
        await store.savePasskey(record, in: spaceID)

        let response = await controller.handleWebAuthnMessage(
            [
                "kind": "get",
                "rpId": "example.com",
                "challenge": VaultBase64URL.encode(Data("unarmed-challenge".utf8)),
            ],
            tabID: UUID(),
            tabOrigin: "https://example.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(response["fallback"] as? Bool, true)
        XCTAssertEqual(auth.callCount, 1)

        let after = await store.passkeyRecord(id: record.metadata.id, in: spaceID)
        XCTAssertEqual(after?.metadata.signCount, 1)
    }

    func testArmedPasskeyRejectsOriginMismatchSharingSameRPID() async throws {
        let spaceID = UUID()
        let tabID = UUID()
        let store = InMemoryVaultPasskeyStore()
        let auth = CountingDeviceAuthenticator()
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            deviceAuthenticator: auth
        )
        controller.spaceLockChecker = { _ in false }

        let record = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: spaceID,
                credentialID: Data([0x41, 0x42, 0x43, 0x44]),
                rpId: "github.com",
                userHandle: Data("alice".utf8),
                userName: "alice",
                userDisplayName: "Alice",
                signCount: 2,
                agentPolicy: .ask
            ),
            privateKeyData: P256.Signing.PrivateKey().derRepresentation
        )
        await store.savePasskey(record, in: spaceID)

        controller.armPasskeyAssertion(
            tabID: tabID,
            credentialID: record.metadata.id,
            rpId: "github.com",
            origin: "https://github.com",
            preAuthorized: true
        )

        // Direct consumption on a different origin sharing the same RP ID must fail and clear the arming.
        XCTAssertNil(
            controller.consumeArmedPasskey(tabID: tabID, rpId: "github.com", origin: "https://gist.github.com"))
        XCTAssertNil(controller.consumeArmedPasskey(tabID: tabID, rpId: "github.com", origin: "https://github.com"))

        // Same check through `handleWebAuthnMessage`: navigating to another origin sharing the RP ID cannot use pre-auth.
        auth.shouldApprove = false
        controller.armPasskeyAssertion(
            tabID: tabID,
            credentialID: record.metadata.id,
            rpId: "github.com",
            origin: "https://github.com",
            preAuthorized: true
        )
        let response = await controller.handleWebAuthnMessage(
            [
                "kind": "get",
                "rpId": "github.com",
                "challenge": VaultBase64URL.encode(Data("cross-origin-challenge".utf8)),
            ],
            tabID: tabID,
            tabOrigin: "https://gist.github.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(response["fallback"] as? Bool, true)
        XCTAssertEqual(auth.callCount, 1)

        let after = await store.passkeyRecord(id: record.metadata.id, in: spaceID)
        XCTAssertEqual(after?.metadata.signCount, 2)
    }

    func testDeletingSpacePreservesOtherSpaceScopedPolicyOverrides() async throws {
        let store = InMemoryVaultPasskeyStore()
        let suiteName = "ohm.tests.vault.space-isolation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            defaults: defaults
        )
        let spaceA = UUID()
        let spaceB = UUID()
        let sharedID = UUID()

        let keyA = P256.Signing.PrivateKey().derRepresentation
        let keyB = P256.Signing.PrivateKey().derRepresentation
        await store.savePasskey(
            VaultPasskeyRecord(
                metadata: VaultPasskeyMetadata(
                    id: sharedID,
                    spaceID: spaceA,
                    credentialID: Data([0x01, 0x02]),
                    rpId: "shared.example",
                    userHandle: Data("u".utf8),
                    userName: "alice",
                    userDisplayName: "Alice"
                ),
                privateKeyData: keyA
            ),
            in: spaceA
        )
        await store.savePasskey(
            VaultPasskeyRecord(
                metadata: VaultPasskeyMetadata(
                    id: sharedID,
                    spaceID: spaceB,
                    credentialID: Data([0x01, 0x02]),
                    rpId: "shared.example",
                    userHandle: Data("u".utf8),
                    userName: "alice",
                    userDisplayName: "Alice"
                ),
                privateKeyData: keyB
            ),
            in: spaceB
        )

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
        XCTAssertEqual(controller.effectivePolicy(for: legacyOnlyID, in: spaceB), .never)
        controller.setSpaceDefaultPolicy(.always, for: spaceB)

        try await controller.deleteSpaceVault(in: spaceA)

        XCTAssertNil(controller.credentialPolicyOverride(for: sharedID, in: spaceA))
        XCTAssertEqual(controller.credentialPolicyOverride(for: sharedID, in: spaceB), .never)
        XCTAssertEqual(controller.effectivePolicy(for: sharedID, in: spaceB), .never)
        XCTAssertNil(controller.credentialPolicyOverride(for: legacyOnlyID, in: spaceB))
    }

    func testPreAuthorizedWithoutUserVerificationDoesNotClaimUVAndRejectsInvalidOrigin() async throws {
        let spaceID = UUID()
        let tabID = UUID()
        let store = InMemoryVaultPasskeyStore()
        let auth = CountingDeviceAuthenticator()
        let controller = OhmAgentVaultController(
            isolated: true,
            passkeyStore: store,
            deviceAuthenticator: auth
        )
        controller.spaceLockChecker = { _ in false }

        let record = VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: spaceID,
                credentialID: Data([0x11, 0x22, 0x33]),
                rpId: "example.com",
                userHandle: Data("user".utf8),
                userName: "alice",
                userDisplayName: "Alice",
                signCount: 1,
                agentPolicy: .ask
            ),
            privateKeyData: P256.Signing.PrivateKey().derRepresentation
        )
        await store.savePasskey(record, in: spaceID)

        // Invalid or empty origin must refuse to arm.
        XCTAssertFalse(
            controller.armPasskeyAssertion(
                tabID: tabID,
                credentialID: record.metadata.id,
                rpId: "example.com",
                origin: "",
                preAuthorized: true,
                preAuthorizedUserVerified: true
            )
        )
        XCTAssertFalse(
            controller.armPasskeyAssertion(
                tabID: tabID,
                credentialID: record.metadata.id,
                rpId: "example.com",
                origin: "not-a-valid-origin",
                preAuthorized: true,
                preAuthorizedUserVerified: true
            )
        )
        XCTAssertNil(controller.consumeArmedPasskey(tabID: tabID, rpId: "example.com", origin: "https://example.com"))

        // Pre-authorized without UV must re-verify under `.ask` with `userVerification: "required"`.
        auth.shouldApprove = false
        XCTAssertTrue(
            controller.armPasskeyAssertion(
                tabID: tabID,
                credentialID: record.metadata.id,
                rpId: "example.com",
                origin: "https://example.com",
                preAuthorized: true,
                preAuthorizedUserVerified: false
            )
        )
        let denied = await controller.handleWebAuthnMessage(
            [
                "kind": "get",
                "rpId": "example.com",
                "challenge": VaultBase64URL.encode(Data("uv-required-challenge".utf8)),
                "userVerification": "required",
            ],
            tabID: tabID,
            tabOrigin: "https://example.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(denied["fallback"] as? Bool, true)
        XCTAssertEqual(auth.callCount, 1)

        // When user verification actually approves, UV bit (0x04) is set in authenticatorData flags (byte 32).
        auth.shouldApprove = true
        XCTAssertTrue(
            controller.armPasskeyAssertion(
                tabID: tabID,
                credentialID: record.metadata.id,
                rpId: "example.com",
                origin: "https://example.com",
                preAuthorized: true,
                preAuthorizedUserVerified: false
            )
        )
        let allowed = await controller.handleWebAuthnMessage(
            [
                "kind": "get",
                "rpId": "example.com",
                "challenge": VaultBase64URL.encode(Data("uv-required-challenge-2".utf8)),
                "userVerification": "required",
            ],
            tabID: tabID,
            tabOrigin: "https://example.com/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertNil(allowed["fallback"])
        let authData = try XCTUnwrap(VaultBase64URL.decode(try XCTUnwrap(allowed["authenticatorData"] as? String)))
        XCTAssertGreaterThan(authData.count, 32)
        XCTAssertNotEqual(authData[32] & 0x04, 0)
        XCTAssertEqual(auth.callCount, 2)
    }

    func testSpaceSuccessionCopiesLoginOverridesTOTPExtrasAndMatchesSecondaryOrigins() async throws {
        let suiteName = "ohm.tests.vault.login-succession.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = OhmAgentVaultController(isolated: true, defaults: defaults)
        let vault = InMemoryCredentialVault()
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
        try await controller.deleteSpaceVault(in: sourceSpace, successorID: successorSpace)

        let copiedExtras = try await vault.extras(id: descriptor.id, in: successorSpace)
        XCTAssertEqual(copiedExtras?.codeLink, otpauth)
        XCTAssertEqual(copiedExtras?.notes, "Recovery note")
        XCTAssertEqual(controller.credentialPolicyOverride(for: descriptor.id, in: successorSpace), .never)
        XCTAssertNil(controller.credentialPolicyOverride(for: descriptor.id, in: sourceSpace))
    }

    func testOhmAskTrustDecisionBlocksTaintedAction() {
        var trust = OhmAskTrust(dial: .handsFree, trustedSites: ["bank.example"])
        trust.trust("bank.example")
        let readAction = ProposedBrowserAction(kind: .read, origin: "https://bank.example", targetSummary: "Read page")
        let writeAction = ProposedBrowserAction(
            kind: .submit, origin: "https://bank.example", targetSummary: "Submit transfer")

        // Missing taint fails closed to `.ask`.
        XCTAssertEqual(trust.decision(for: readAction, taint: nil, sourceOrigin: "https://bank.example"), .ask)

        // Untainted read is allowed under hands-free / trusted site (including canonical URL origin).
        var cleanTaint = ScopeTaintGate()
        cleanTaint.configure(attachedTabs: 1, isPrivate: false, keepOnThisMac: false)
        XCTAssertEqual(trust.decision(for: readAction, taint: cleanTaint, sourceOrigin: "https://bank.example"), .allow)
        var askTrusted = OhmAskTrust(dial: .ask, trustedSites: [])
        askTrusted.trust("bank.example")
        XCTAssertEqual(
            askTrusted.decision(for: readAction, taint: cleanTaint, sourceOrigin: "https://bank.example"), .allow)

        // Tainted credentialed irreversible write MUST return `.block`, never `.ask` or `.allow`.
        var tainted = ScopeTaintGate()
        tainted.configure(attachedTabs: 1, isPrivate: false, keepOnThisMac: false)
        tainted.markReadUntrusted()
        tainted.markReadCredentialed()
        XCTAssertEqual(
            trust.decision(for: writeAction, taint: tainted, sourceOrigin: "https://evil.example"),
            .block
        )
    }

    func testCXFImportPreservesTOTPOnlyLoginAndSkipsNonP256PasskeyWithoutAbortingBatch() async throws {
        let store = InMemoryVaultPasskeyStore()
        let controller = OhmAgentVaultController(isolated: true, passkeyStore: store)
        let vault = InMemoryCredentialVault()
        let browser = BrowserStore(seed: SessionState.Seed.preview, credentialVault: vault)
        let spaceID = try XCTUnwrap(browser.selectedSpaceID)

        let totp = try VaultTOTPConfiguration(
            secret: Data("12345678901234567890".utf8),
            issuer: "TOTPOnly",
            accountName: "alice"
        )
        let validPasskeyKey = P256.Signing.PrivateKey().derRepresentation
        let invalidPasskeyKey = P384.Signing.PrivateKey().derRepresentation
        let batch = CXFImportBatch(
            exporterDisplayName: "Passwords",
            exporterRelyingPartyIdentifier: "com.apple.passwords",
            timestamp: .now,
            logins: [
                CXFImportedLogin(
                    itemID: Data([1]),
                    title: "TOTP Only",
                    origin: "https://totp-only.example",
                    username: "alice",
                    password: "",
                    totp: totp
                )
            ],
            passkeys: [
                CXFImportedPasskey(
                    credentialID: Data([0xAA, 0x01]),
                    rpId: "bad-curve.example",
                    userName: "bob",
                    userDisplayName: "Bob",
                    userHandle: Data("bob".utf8),
                    privateKeyData: invalidPasskeyKey
                ),
                CXFImportedPasskey(
                    credentialID: Data([0xBB, 0x02]),
                    rpId: "good-curve.example",
                    userName: "carol",
                    userDisplayName: "Carol",
                    userHandle: Data("carol".utf8),
                    privateKeyData: validPasskeyKey
                ),
            ]
        )

        try await controller.stageImportBatch(batch, into: spaceID, browser: browser)
        let summary = try await controller.commitPendingImport(into: spaceID, browser: browser)
        XCTAssertEqual(summary.newLogins, 1)
        XCTAssertEqual(summary.totpCount, 1)
        XCTAssertEqual(summary.newPasskeys, 1)
        XCTAssertEqual(summary.skippedItems, 1)

        let savedLogins = try await browser.credentialInventory(in: spaceID)
        XCTAssertEqual(savedLogins.count, 1)
        XCTAssertEqual(savedLogins[0].password, "")
        let extras = try await browser.credentialExtras(id: savedLogins[0].descriptor.id, in: spaceID)
        XCTAssertEqual(extras?.codeLink, totp.otpauthURI())

        let savedPasskeys = await store.passkeys(in: spaceID)
        XCTAssertEqual(savedPasskeys.map(\.rpId), ["good-curve.example"])
    }
}

private enum SimulatedVaultFailure: Error {
    case writeFailed
}

private actor FailingOnceCredentialVault: CredentialVault {
    private let base = InMemoryCredentialVault()
    private var saveCount = 0
    private var failOnSave: Int?
    private var savePauseHook: (@Sendable () async -> Void)?
    private var descriptorsPauseHook: (@Sendable () async -> Void)?

    func failOnSaveNumber(_ index: Int) {
        failOnSave = index
    }

    func setSavePauseHook(_ hook: (@Sendable () async -> Void)?) {
        savePauseHook = hook
    }

    func setDescriptorsPauseHook(_ hook: (@Sendable () async -> Void)?) {
        descriptorsPauseHook = hook
    }

    func descriptors(in spaceID: UUID) async throws -> [CredentialDescriptor] {
        if let hook = descriptorsPauseHook {
            descriptorsPauseHook = nil
            await hook()
        }
        return await base.descriptors(in: spaceID)
    }

    func descriptors(matching origin: CredentialOrigin, in spaceID: UUID) async throws -> [CredentialDescriptor] {
        await base.descriptors(matching: origin, in: spaceID)
    }

    func descriptors(matching protectionSpace: BrowserHTTPAuthenticationProtectionSpace, in spaceID: UUID) async throws
        -> [CredentialDescriptor]
    {
        await base.descriptors(matching: protectionSpace, in: spaceID)
    }

    func unreadableCredentialCount(in spaceID: UUID) async throws -> Int {
        await base.unreadableCredentialCount(in: spaceID)
    }

    func credential(id: UUID, in spaceID: UUID) async throws -> BrowserCredential? {
        await base.credential(id: id, in: spaceID)
    }

    func save(_ credential: BrowserCredential, in spaceID: UUID) async throws {
        saveCount += 1
        if let hook = savePauseHook {
            savePauseHook = nil
            await hook()
        }
        if failOnSave == saveCount {
            failOnSave = nil
            throw SimulatedVaultFailure.writeFailed
        }
        try await base.save(credential, in: spaceID)
    }

    func replaceAll(_ credentials: [BrowserCredential], in spaceID: UUID) async throws {
        try await base.replaceAll(credentials, in: spaceID)
    }

    func setSynchronizable(_ isSynchronizable: Bool, in spaceID: UUID) async throws {
        await base.setSynchronizable(isSynchronizable, in: spaceID)
    }

    func delete(id: UUID, in spaceID: UUID) async throws {
        await base.delete(id: id, in: spaceID)
    }

    func deleteAll(in spaceID: UUID) async throws {
        await base.deleteAll(in: spaceID)
    }

    func deleteUnreadableCredentials(in spaceID: UUID) async throws {
        await base.deleteUnreadableCredentials(in: spaceID)
    }

    func extras(id: UUID, in spaceID: UUID) async throws -> BrowserCredentialExtras? {
        await base.extras(id: id, in: spaceID)
    }

    func saveExtras(_ extras: BrowserCredentialExtras, for descriptor: CredentialDescriptor, in spaceID: UUID)
        async throws
    {
        try await base.saveExtras(extras, for: descriptor, in: spaceID)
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
