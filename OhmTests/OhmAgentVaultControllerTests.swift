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
            try await store.savePasskey(record)
        }

        func ask(
            from origin: String? = nil, in tabID: UUID = UUID(), _ changes: [String: String] = [:],
            isPrivate: Bool = false, isLocked: Bool = false, frame: PasskeyFrame? = nil, isPersonsOwn: Bool = false
        ) async -> [String: Any] {
            let request = ["kind": "get", "rpId": site, "challenge": VaultBase64URL.encode(Data("challenge".utf8))]
            return await controller.handleWebAuthnMessage(
                request.merging(changes) { $1 }, tabID: tabID, tabOrigin: origin ?? "https://\(site)/login",
                spaceID: spaceID, isPrivate: isPrivate, isLocked: isLocked, frame: frame,
                isPersonsOwn: isPersonsOwn)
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
            try await store.passkeyRecord(id: metadata.id)?.metadata.signCount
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

    /// A locked Space falls back whether the caller says so or the checker does, and so does a frame for an agent.
    func testALockedSpaceAndAnAgentsFrameSignNothing() async throws {
        let fixture = try await Fixture(policy: .whileUnlocked)
        let said = await fixture.ask(isLocked: true)
        XCTAssertEqual(said["fallback"] as? Bool, true)
        fixture.controller.spaceLockChecker = { [spaceID = fixture.spaceID] in $0 == spaceID }
        let checked = await fixture.ask()
        XCTAssertEqual(checked["fallback"] as? Bool, true)

        let framed = try await Fixture(policy: .always)
        let answer = await framed.ask(
            frame: PasskeyFrame(pageOrigin: "https://github.com", isCrossOrigin: false, isDelegated: true))
        XCTAssertEqual(answer["fallback"] as? Bool, true)
        await assertDenied("Subframe WebAuthn blocked", by: framed.controller)
        for refused in [fixture, framed] {
            let count = try await refused.signCount()
            XCTAssertEqual(count, 2)
            XCTAssertEqual(refused.owner.asked, 0)
        }
    }

    /// iCloud signs in inside a frame from idmsa.apple.com that it lets use passkeys. The frame is answered as
    /// itself, and what is signed names the page around it.
    func testAFrameOfAnotherSiteSignsInAsItself() async throws {
        let fixture = try await Fixture(site: "apple.com")
        let origin = "https://idmsa.apple.com"
        let standing: [String: Any] = ["frame": ["isCrossOrigin": true, "isDelegated": true]]
        let frame = PasskeyFrame(standing, origin: origin, pageOrigin: "https://www.icloud.com")

        let answer = await fixture.ask(from: origin, frame: frame, isPersonsOwn: true)

        let signed = try XCTUnwrap((answer["clientDataJSON"] as? String).flatMap(VaultBase64URL.decode))
        let client = try XCTUnwrap(JSONSerialization.jsonObject(with: signed) as? [String: Any])
        XCTAssertEqual(client["origin"] as? String, origin)
        XCTAssertEqual(client["crossOrigin"] as? Bool, true)
        XCTAssertEqual(client["topOrigin"] as? String, "https://www.icloud.com")
        XCTAssertEqual(fixture.owner.asked, 1)
    }

    /// Neither a frame nor the page around it borrows the other's origin, and a frame needs its page's leave.
    func testAFrameGetsNoPasskeyOfAnotherSiteNorWithoutItsPagesLeave() async throws {
        let fixture = try await Fixture(site: "apple.com")
        let (apple, icloud) = ("https://idmsa.apple.com", "https://www.icloud.com")
        func frame(in page: String, isDelegated: Bool = true) -> PasskeyFrame {
            PasskeyFrame(pageOrigin: page, isCrossOrigin: true, isDelegated: isDelegated)
        }
        let asks: [(origin: String, frame: PasskeyFrame?)] = [
            ("https://evil.example", frame(in: icloud)),
            ("https://evil.example", frame(in: "https://www.apple.com")),
            ("https://apple.com.evil.example", frame(in: apple)),
            ("http://idmsa.apple.com", frame(in: icloud)),
            (icloud, nil),
            (apple, frame(in: icloud, isDelegated: false)),
            (apple, PasskeyFrame([:], origin: apple, pageOrigin: icloud)),
        ]
        for ask in asks {
            let answer = await fixture.ask(from: ask.origin, frame: ask.frame, isPersonsOwn: true)
            XCTAssertNil(answer["signature"], ask.origin)
        }
        let made = await fixture.ask(from: apple, ["kind": "create"], frame: frame(in: icloud), isPersonsOwn: true)
        XCTAssertEqual(made["fallback"] as? Bool, true)
        let count = try await fixture.signCount()
        XCTAssertEqual(count, 2)
        XCTAssertEqual(fixture.owner.asked, 0)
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
        // signs the real challenge, counts on, and does NOT prompt again!
        let answer = await fixture.ask(in: tabID, ["mediation": "optional"])
        XCTAssertNil(answer["fallback"])
        XCTAssertEqual(answer["credentialID"] as? String, fixture.metadata.credentialIDBase64URL)
        XCTAssertEqual(auth.asked, 1)
        let count = try await fixture.signCount()
        XCTAssertGreaterThan(try XCTUnwrap(count), 4)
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
        controller.defaultPolicy = .always
        let unarmed = await fixture.ask()
        XCTAssertEqual(unarmed["credentialID"] as? String, id)
        XCTAssertEqual(fixture.owner.asked, 1)

        //    - Agent-armed requests sign immediately without prompting.
        // 3. Pinning an explicit per-credential `.never` override blocks it even in YOLO Space.
        // 4. Clearing the override (`nil`) falls back to Space Default (`.always`) again.
        for policy in [nil, VaultAgentPolicy.never, nil] {
            controller.setOwnPolicy(policy, of: fixture.metadata.id)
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
            VaultPasskeyRecord(metadata: metadata, privateKeyData: key.derRepresentation))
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

    /// The person picks between several passkeys, last used first. What the page and its Space became while they
    /// decided counts, not what it was when the page asked.
    func testAPageThatTakesSeveralPasskeysSignsOnlyWithTheOneThePersonPicks() async throws {
        let (controller, owner, spaceID) = passkeyFixture()
        func save(_ id: UInt8, used: TimeInterval?) async throws -> VaultPasskeyMetadata {
            var record = Self.passkey(for: "example.com", in: spaceID, credentialID: [id])
            record.metadata.lastUsedAt = used.map { Date(timeIntervalSince1970: $0) }
            try await controller.passkeyStore.savePasskey(record)
            return record.metadata
        }
        let personal = try await save(1, used: 100)
        let work = try await save(2, used: 200)
        let page = AskingPage(origin: "https://example.com")
        func ask(
            naming ids: [Data] = [], from origin: String = "https://example.com", isPersonsOwn: Bool = true,
            pick: @escaping @MainActor () -> UUID?
        ) async -> [String: Any] {
            page.reset(to: origin)
            return await controller.handleWebAuthnMessage(
                [
                    "kind": "get", "rpId": "example.com", "challenge": VaultBase64URL.encode(Data("c".utf8)),
                    "allowCredentials": ids.map(VaultBase64URL.encode),
                ],
                tabID: UUID(), tabOrigin: origin, spaceID: spaceID, isPrivate: false, isLocked: false,
                isPersonsOwn: isPersonsOwn, answersAlone: true, chooser: page.chooser(pick))
        }

        let picked = await ask { personal.id }
        XCTAssertEqual(page.offered, [work.id, personal.id])
        XCTAssertEqual(picked["credentialID"] as? String, personal.credentialIDBase64URL)
        XCTAssertEqual(owner.asked, 1)

        // Nothing to pick between: one passkey the page takes, an agent's page, and a page of another site.
        let single = await ask(naming: [work.credentialID, Data([9])]) { nil }
        XCTAssertEqual(single["credentialID"] as? String, work.credentialIDBase64URL)
        XCTAssertNil(page.offered)
        XCTAssertEqual(owner.asked, 2)
        _ = await ask(isPersonsOwn: false) { personal.id }
        XCTAssertNil(page.offered)
        let elsewhere = await ask(from: "https://other.test") { personal.id }
        XCTAssertNil(page.offered, "Another site learned nothing, and the person was shown nothing.")
        XCTAssertEqual(elsewhere["refused"] as? String, "NotAllowedError")

        let refusals: [(name: String, pick: @MainActor () -> UUID?)] = [
            ("cancelled", { nil }),
            ("a passkey that wasn't offered", { UUID() }),
            (
                "another document",
                {
                    page.isSameDocument = false
                    return personal.id
                }
            ),
            (
                "another origin",
                {
                    page.origin = "https://login.example.com"
                    return personal.id
                }
            ),
            (
                "the page's Space locked",
                {
                    page.isLocked = true
                    return personal.id
                }
            ),
            (
                "the vault's Space locked",
                {
                    controller.spaceLockChecker = { $0 == spaceID }
                    return personal.id
                }
            ),
        ]
        for (name, pick) in refusals {
            controller.spaceLockChecker = { _ in false }
            let answer = await ask(pick: pick)
            XCTAssertEqual(page.offered?.count, 2, name)
            XCTAssertEqual(answer["refused"] as? String, "NotAllowedError", name)
            XCTAssertNil(answer["signature"], name)
        }
        XCTAssertEqual(owner.asked, 2, "A choice that no longer stands never gets to verify the person.")
    }

    /// A page as it is when the person has picked a passkey for it.
    @MainActor
    private final class AskingPage {
        var origin: String
        var isSameDocument = true
        var isLocked = false
        private(set) var offered: [UUID]?

        init(origin: String) { self.origin = origin }

        func reset(to origin: String) {
            (self.origin, isSameDocument, isLocked, offered) = (origin, true, false, nil)
        }

        func chooser(_ pick: @escaping @MainActor () -> UUID?) -> PasskeyChooser {
            PasskeyChooser(
                choose: {
                    self.offered = $0.map(\.id)
                    return pick()
                },
                isSameDocument: { self.isSameDocument }, origin: { self.origin }, isLocked: { self.isLocked })
        }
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
        let none = try await controller.passkeyStore.passkeys()
        XCTAssertTrue(none.isEmpty)

        auth.approves = true
        let made = await create()
        let id = try XCTUnwrap(made["credentialID"] as? String)
        let again = await create(["excludeCredentials": [id]])
        XCTAssertEqual(again["refused"] as? String, "InvalidStateError")
        let kept = try await controller.passkeyStore.passkeys()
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

            func passkeys() async throws -> [VaultPasskeyMetadata] { await base.passkeys() }
            func homes() async throws -> [UUID: UUID] { await base.homes() }

            func passkeyRecord(id: UUID) async -> VaultPasskeyRecord? {
                if !didFlip {
                    didFlip = true
                    await onRecordRead()
                }
                return await base.passkeyRecord(id: id)
            }

            func savePasskey(_ record: VaultPasskeyRecord) async {
                await base.savePasskey(record)
            }

            func noteUse(of id: UUID, at date: Date, signCount: UInt32) async {
                await base.noteUse(of: id, at: date, signCount: signCount)
            }

            func isBackedUp(_ id: UUID?) async -> Bool { await base.isBackedUp(id) }

            func deletePasskey(id: UUID) async {
                await base.deletePasskey(id: id)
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

    func testPrivateSpaceWebAuthnDenialsDoNotRecordAuditEntries() async throws {
        let fixture = try await Fixture()
        let frame = PasskeyFrame(pageOrigin: "https://github.com", isCrossOrigin: false, isDelegated: true)
        for frame in [nil, frame] {
            let answer = await fixture.ask(isPrivate: true, frame: frame)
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
        fixture.controller.defaultPolicy = .always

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

    /// Each login keeps what its Space chose for it in earlier builds, the strictest where Spaces differed,
    /// and until it has it, agents get none of them.
    func testLoginsTakeOnWhatTheirSpaceChoseForThem() async throws {
        let store = InMemoryVaultPasskeyStore()
        let defaults = try preferences()
        let (spaceA, spaceB, shared) = (UUID(), UUID(), UUID())
        let (inA, inB) = (Self.passkey(for: "a.example", in: spaceA), Self.passkey(for: "b.example", in: spaceB))
        for record in [inA, inB, Self.passkey(for: "shared.example", in: spaceB, id: shared)] {
            await store.savePasskey(record)
        }
        func choose(_ policy: VaultAgentPolicy, in space: UUID, for login: UUID? = nil) {
            let login = login.map { ".credential.\($0.uuidString.lowercased())" } ?? ""
            defaults.set(policy.rawValue, forKey: "ohm.vault.policy.space.\(space.uuidString.lowercased())\(login)")
        }
        choose(.never, in: spaceA)
        choose(.always, in: spaceA, for: shared)
        choose(.ask, in: spaceB, for: shared)
        let controller = OhmAgentVaultController(isolated: true, passkeyStore: store, defaults: defaults)
        XCTAssertEqual(controller.policyChoice(for: inB.metadata.id), .never)

        await controller.adoptSpacePolicies(of: KeychainCredentialVault.inMemory(), spaces: [spaceA, spaceB])

        XCTAssertEqual(controller.policyChoice(for: inA.metadata.id), .never)
        XCTAssertEqual(controller.policyChoice(for: shared), .ask)
        XCTAssertNil(controller.policyChoice(for: inB.metadata.id))
        XCTAssertNil(controller.defaultPolicy, "One Space's choice isn't everyone's.")
        controller.defaultPolicy = .whileUnlocked
        XCTAssertEqual(controller.policyChoice(for: inB.metadata.id), .whileUnlocked)
        XCTAssertEqual(controller.policyChoice(for: shared), .ask)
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

    /// Which saved ways in an agent finds for a page: the site's own, on any of its hosts, that the person didn't keep
    /// from it, and what they used last first. Each external client needs its own approval.
    func testAnAgentFindsOnlyTheSitesOwnSignInsItMayUse() async throws {
        let controller = OhmAgentVaultController(isolated: true, defaults: try preferences())
        let browser = BrowserStore(
            seed: SessionState.Seed.preview, credentialVault: KeychainCredentialVault.inMemory())
        let spaceID = browser.selectedSpaceID
        func save(_ username: String, at address: String) async throws -> CredentialDescriptor {
            try await browser.saveCredential(
                username: username, password: "test-only", for: try XCTUnwrap(URL(string: address)), in: spaceID)
        }
        let ada = try await save("ada", at: "https://shop.example")
        _ = try await save("ada", at: "https://shop.example.evil.test")
        let page = try XCTUnwrap(URL(string: "https://shop.example/"))
        func found(asker: VaultAsker = .ask) async throws -> [UUID] {
            try await controller.loginOptions(forPage: page, frames: [], asker: asker, browser: browser)
                .options.map(\.id)
        }

        let asks = try await found()
        XCTAssertEqual(asks, [ada.id])
        let asksOnce = await controller.asksFirst(for: ada.id, asker: .ask)
        XCTAssertTrue(asksOnce)
        let others = try await found(asker: .agent)
        XCTAssertEqual(others, [], "Another agent can't ask.")
        let client = VaultAsker.local(clientID: UUID(), hasFullAccess: false)
        let other = VaultAsker.local(clientID: UUID(), hasFullAccess: false)
        controller.allow(ada.id, for: client)
        let firstNeedsApproval = await controller.asksFirst(for: ada.id, asker: client)
        let otherNeedsApproval = await controller.asksFirst(for: ada.id, asker: other)
        let askNeedsApproval = await controller.asksFirst(for: ada.id, asker: .ask)
        XCTAssertFalse(firstNeedsApproval)
        XCTAssertTrue(otherNeedsApproval && askNeedsApproval)
        XCTAssertFalse(controller.stillAllows(ada.id, under: .whileUnlocked, asker: other))
        controller.allow(ada.id)
        let asksAgain = await controller.asksFirst(for: ada.id, asker: .ask)
        XCTAssertFalse(asksAgain)

        let bob = try await save("bob", at: "https://shop.example")
        let both = try await found()
        XCTAssertEqual(Set(both), [ada.id, bob.id])

        controller.setOwnPolicy(.never, of: ada.id)
        let kept = try await found()
        XCTAssertEqual(kept, [bob.id])
    }

    func testAChatWithoutAFolderWorksFromHomeInFullAccessAlone() {
        func folder(
            _ mode: TrustDialMode, chosen: URL? = nil, named path: String? = nil, isPrivate: Bool = false
        ) -> URL? {
            OhmMacAskBackend.folder(
                chosen: chosen, named: path, permissions: AgentPermissions(mode: mode), isPrivateSpace: isPrivate)
        }
        XCTAssertEqual(folder(.handsFree), .homeDirectory)
        XCTAssertNil(folder(.ask))
        XCTAssertNil(folder(.look))
        XCTAssertNil(folder(.handsFree, isPrivate: true))
        let project = URL(filePath: "/tmp/project")
        XCTAssertEqual(folder(.handsFree, chosen: project), project)

        // One the folder list refuses, such as the home folder, is open to Full Access alone.
        XCTAssertEqual(folder(.handsFree, named: "~")?.path, URL.homeDirectory.resolvingSymlinksInPath().path)
        XCTAssertNil(folder(.ask, named: "~"))
        XCTAssertNil(folder(.handsFree, named: "~", isPrivate: true))
        XCTAssertNil(folder(.handsFree, named: "/no/such/folder"), "Nothing stands in for a folder that is gone")
    }

    func testAttachedFoldersAreWritableOutsideReadOnly() {
        for (dial, editsFiles, isFree) in [
            (TrustDialMode.look, true, false), (.ask, false, true), (.ask, true, true), (.handsFree, false, true),
        ] {
            XCTAssertEqual(AskPermissions(dial: dial, editsFiles: editsFiles).worksFreely, isFree)
        }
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
