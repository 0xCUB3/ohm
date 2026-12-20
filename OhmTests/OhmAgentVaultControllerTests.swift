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
}
