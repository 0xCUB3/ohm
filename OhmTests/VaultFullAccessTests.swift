import CryptoKit
import OhmCore
import XCTest

@testable import Ohm

/// When Ask may use saved sign-ins by itself. Each rule here breaks without a sign: Ask would only sign in
/// once more, where nobody let it.
@MainActor
final class VaultFullAccessTests: XCTestCase {
    // MARK: - Variables

    private let owner = DeviceOwner()
    private let store = InMemoryCredentialKeychainStore()
    private let spaceID = UUID()
    private let suite = "ohm.tests.full-access.\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private var isFullAccess = true

    // MARK: - Initializers

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    // MARK: - Actions - The one approval

    func testTheOwnerIsAskedOnceAndLaterLaunchesRemember() async {
        let first = access()
        XCTAssertFalse(first.stands)
        let allowed = await first.ensure()
        let again = await first.ensure()
        XCTAssertTrue(allowed && again && first.stands)

        let nextLaunch = access()
        XCTAssertFalse(nextLaunch.stands, "The Keychain wasn't asked yet.")
        let remembered = await nextLaunch.ensure()
        XCTAssertTrue(remembered)
        XCTAssertEqual(owner.asked, 1)
    }

    func testPreferencesAloneMakeNoApproval() async {
        defaults.set(UUID().uuidString, forKey: "ohm.vault.fullAccess.approval")
        owner.approves = false

        let access = access()
        let allowed = await access.ensure()

        XCTAssertFalse(allowed || access.stands)
        XCTAssertEqual(owner.asked, 1)
    }

    func testLeavingFullAccessEndsItAtOnce() async {
        let access = access()
        _ = await access.ensure()
        isFullAccess = false
        XCTAssertFalse(access.stands, "Even before anyone tells it.")
        access.modeChanged()

        isFullAccess = true
        XCTAssertFalse(access.stands, "Coming back needs the owner again.")
        let nextLaunch = self.access()
        owner.approves = false
        let allowed = await nextLaunch.ensure()
        XCTAssertFalse(allowed)
        XCTAssertEqual(owner.asked, 2)
    }

    func testAnApprovalGivenAfterThePersonLeftCountsForNothing() async {
        let access = access()
        owner.meanwhile = {
            self.isFullAccess = false
            access.modeChanged()
            self.isFullAccess = true
        }
        let allowed = await access.ensure()
        XCTAssertFalse(allowed || access.stands)
    }

    /// Nobody has to say that the person left: the next look asks anew, and counts nothing answered before.
    func testAQuestionThePersonLeftUnannouncedIsAskedAnew() async {
        let access = access()
        owner.meanwhile = { self.isFullAccess = false }
        let left = await access.ensure()
        XCTAssertFalse(left)

        owner.meanwhile = {}
        isFullAccess = true
        XCTAssertFalse(access.stands)
        let allowed = await access.ensure()
        XCTAssertTrue(allowed)
        XCTAssertEqual(owner.asked, 2)
    }

    func testAskDoesNotAskAgainAfterANo() async {
        let access = access()
        owner.approves = false
        for _ in 1...3 {
            let allowed = await access.ensure()
            XCTAssertFalse(allowed)
        }
        XCTAssertEqual(owner.asked, 1)
    }

    // MARK: - Actions - Who it covers

    func testLocalClientsShareFullAccessOnlyWhereThePersonChoseNothing() async {
        let vault = vault()
        let login = UUID()
        func policy(asker: VaultAsker = .fullAccess) async -> VaultAgentPolicy {
            await vault.agentPolicy(for: login, asker: asker)
        }

        let others = await policy(asker: .agent)
        XCTAssertEqual(others, .never)
        XCTAssertEqual(owner.asked, 0)
        let clientID = UUID()
        vault.allow(login, for: .local(clientID: clientID, hasFullAccess: false))
        let external = VaultAsker.local(clientID: clientID, hasFullAccess: true)
        let first = await policy(asker: external)
        XCTAssertEqual(owner.asked, 1, "The client's Auto approval cannot replace the owner's Full Access check")
        XCTAssertEqual(first, .whileUnlocked)
        let unchosen = await policy()
        XCTAssertEqual(owner.asked, 1)
        XCTAssertEqual(unchosen, .whileUnlocked)
        XCTAssertTrue(vault.stillAllows(login, under: .whileUnlocked, asker: .fullAccess))
        XCTAssertFalse(vault.stillAllows(login, under: .whileUnlocked, asker: .agent))

        for choice in [VaultAgentPolicy.never, .ask] {
            vault.defaultPolicy = choice
            let ofAll = await policy()
            XCTAssertEqual(ofAll, choice, "The choice for every login")
            vault.defaultPolicy = nil
            vault.setOwnPolicy(choice, of: login)
            let ofLogin = await policy(asker: external)
            XCTAssertEqual(ofLogin, choice, "The login's own choice")
            XCTAssertFalse(
                vault.stillAllows(login, under: .whileUnlocked, asker: .fullAccess),
                "Chosen after Ask was let through without asking")
            XCTAssertEqual(vault.stillAllows(login, under: .ask, asker: .fullAccess), choice == .ask)
            vault.setOwnPolicy(nil, of: login)
        }

        // A chat whose folder isn't in Full Access gains nothing from the Mac's, only from the person's yes to it.
        let held = await policy(asker: .ask)
        XCTAssertEqual(held, .never)
        XCTAssertFalse(vault.stillAllows(login, under: .whileUnlocked, asker: .ask))
        let other = UUID()
        vault.allow(other)
        let allowed = await vault.agentPolicy(for: other, asker: .ask)
        XCTAssertEqual(allowed, .whileUnlocked)
        XCTAssertFalse(vault.stillAllows(other, under: .whileUnlocked, asker: .agent))

        vault.isDeviceUnlocked = { false }
        XCTAssertFalse(vault.stillAllows(login, under: .whileUnlocked, asker: .fullAccess), "A locked Mac")
        vault.isDeviceUnlocked = { true }
        isFullAccess = false
        let afterLeaving = await policy()
        XCTAssertEqual(afterLeaving, .never)
        XCTAssertFalse(vault.stillAllows(login, under: .whileUnlocked, asker: .fullAccess))
    }

    /// The page hears that the person was verified only while their one approval stands.
    func testAPasskeySignsWithoutAskingUntilThePersonLeaves() async throws {
        let vault = vault()
        let passkey = VaultPasskeyMetadata(
            spaceID: spaceID, credentialID: Data([7]), rpId: "example.com", userHandle: Data([1]), userName: "maple",
            userDisplayName: "Maple")
        try await vault.passkeyStore.savePasskey(
            VaultPasskeyRecord(metadata: passkey, privateKeyData: P256.Signing.PrivateKey().derRepresentation))
        func signIn() async -> [String: Any] {
            let tab = UUID()
            vault.armPasskeyAssertion(
                tabID: tab, credentialID: passkey.id, rpId: "example.com", origin: "https://example.com",
                preAuthorized: true, asker: .fullAccess, under: .whileUnlocked)
            return await vault.handleWebAuthnMessage(
                [
                    "kind": "get", "rpId": "example.com", "challenge": VaultBase64URL.encode(Data("c".utf8)),
                    "userVerification": "required",
                ], tabID: tab, tabOrigin: "https://example.com", spaceID: spaceID, isPrivate: false, isLocked: false,
                answersAlone: true)
        }
        let approved = await vault.fullAccess.ensure()
        XCTAssertTrue(approved)

        let signed = await signIn()
        let data = try XCTUnwrap((signed["authenticatorData"] as? String).flatMap(VaultBase64URL.decode))
        XCTAssertEqual(data[32], 0x05)
        XCTAssertEqual(owner.asked, 1, "Only the one approval was asked for.")

        isFullAccess = false
        let refused = await signIn()
        XCTAssertEqual(refused["refused"] as? String, "NotAllowedError")
        XCTAssertEqual(owner.asked, 1)
    }

    // MARK: - Mutators

    private func access() -> VaultFullAccess {
        VaultFullAccess(store: store, authenticator: owner, defaults: defaults, isOn: { self.isFullAccess })
    }

    private func vault() -> OhmAgentVaultController {
        let vault = OhmAgentVaultController(
            isolated: true, defaults: defaults, deviceAuthenticator: owner, approvalStore: store)
        vault.spaceLockChecker = { _ in false }
        vault.isDeviceUnlocked = { true }
        vault.isInFullAccess = { self.isFullAccess }
        return vault
    }
}
