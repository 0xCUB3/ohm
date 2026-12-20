import CryptoKit
import Foundation
import OhmCore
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

        controller.armPasskeyAssertion(tabID: tabID, credentialID: metadata.id, rpId: "github.com", preAuthorized: true)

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

        // 2. Flip Space Default to `.always` (YOLO) -> imported passkey signs immediately without prompting.
        controller.setSpaceDefaultPolicy(.always, for: spaceID)
        let yoloRes = await controller.handleWebAuthnMessage(
            body,
            tabID: UUID(),
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertNil(yoloRes["fallback"])
        XCTAssertEqual(yoloRes["credentialID"] as? String, metadata.credentialIDBase64URL)
        XCTAssertEqual(auth.callCount, 0)

        // 3. Pinning an explicit per-credential `.never` override blocks it even in YOLO Space.
        controller.setCredentialPolicy(.never, for: metadata.id)
        let pinnedBlockedRes = await controller.handleWebAuthnMessage(
            body,
            tabID: UUID(),
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertEqual(pinnedBlockedRes["fallback"] as? Bool, true)

        // 4. Clearing the override (`nil`) falls back to Space Default (`.always`) again.
        controller.setCredentialPolicy(nil, for: metadata.id)
        let resumedYoloRes = await controller.handleWebAuthnMessage(
            body,
            tabID: UUID(),
            tabOrigin: "https://canvas.mit.edu/login",
            spaceID: spaceID,
            isPrivate: false,
            isLocked: false
        )
        XCTAssertNil(resumedYoloRes["fallback"])
        XCTAssertEqual(resumedYoloRes["credentialID"] as? String, metadata.credentialIDBase64URL)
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
        controller.armPasskeyAssertion(tabID: tabID, credentialID: record.metadata.id, rpId: "github.com")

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
}
