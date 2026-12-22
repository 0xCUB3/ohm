import Foundation
import OhmCore
import XCTest

@testable import Ohm

/// What Settings may show and change of a Space's passwords: only for the device owner, whose approval
/// runs out, and never from a locked or private Space.
@MainActor
final class VaultSecretsTests: XCTestCase {
    // MARK: - Types

    private final class Authenticator: BrowserDeviceAuthenticating {
        var count = 0
        var approves = true
        var onAsk: () -> Void = {}

        func authenticate(reason: String) async throws -> Bool {
            count += 1
            onAsk()
            return approves
        }
    }

    @MainActor
    private final class Fixture {
        let authenticator = Authenticator()
        let browser: BrowserStore
        let spaceID: UUID
        var isLocked = false
        var now = Date()
        private(set) lazy var secrets = VaultSecrets(
            passkeyStore: InMemoryVaultPasskeyStore(), authenticator: authenticator,
            isLocked: { [unowned self] _ in isLocked }, now: { [unowned self] in now })

        init() throws {
            browser = BrowserStore(
                seed: SessionState.Seed.preview,
                credentialVault: KeychainCredentialVault(
                    store: InMemoryCredentialKeychainStore(), servicePrefix: "tests"))
            spaceID = try XCTUnwrap(browser.selectedSpaceID)
        }

        func add(_ site: String = "example.com", password: String = "secret") async throws -> UUID {
            let secret = VaultSecret(
                id: UUID(), title: "Example", username: "alice", password: password,
                sites: [try VaultSecrets.site(site)], notes: "pin", codeLink: try VaultSecrets.codeLink("JBSW Y3DP"))
            try await secrets.save(secret, isNew: true, in: spaceID, browser: browser)
            return secret.id
        }

        func reveal(_ id: UUID) async throws -> VaultSecret {
            try await secrets.reveal(id, in: spaceID, browser: browser)
        }

        func refuses(_ id: UUID) async -> Bool {
            do {
                _ = try await reveal(id)
                return false
            } catch {
                return true
            }
        }
    }

    // MARK: - Actions - Access

    func testOneApprovalShowsSeveralPasswordsUntilItRunsOut() async throws {
        let fixture = try Fixture()
        let first = try await fixture.add()
        let second = try await fixture.add("example.org", password: "other")
        XCTAssertEqual(fixture.authenticator.count, 0, "Adding a password shows none.")

        let shown = try await fixture.reveal(first)
        XCTAssertEqual([shown.password, shown.notes, shown.username], ["secret", "pin", "alice"])
        XCTAssertEqual(shown.code?.digits, 6)
        let other = try await fixture.reveal(second)
        XCTAssertEqual(other.password, "other")
        XCTAssertEqual(fixture.authenticator.count, 1)

        fixture.now += VaultSecrets.approvalLifetime + 1
        fixture.authenticator.approves = false
        let refused = await fixture.refuses(first)
        XCTAssertTrue(refused)
        XCTAssertEqual(fixture.authenticator.count, 2)
    }

    /// The Passwords view stays open exactly as long as the approval it asked for.
    func testUnlockingAsksOnceAndSaysWhenItRunsOut() async throws {
        let fixture = try Fixture()
        let id = try await fixture.add()

        let until = try await fixture.secrets.unlock(fixture.spaceID, browser: fixture.browser)
        XCTAssertEqual(until, fixture.now + VaultSecrets.approvalLifetime)
        fixture.now += VaultSecrets.approvalLifetime - 1
        _ = try await fixture.reveal(id)
        let again = try await fixture.secrets.unlock(fixture.spaceID, browser: fixture.browser)
        XCTAssertEqual(again, until, "Looking again doesn't make an approval last longer.")
        XCTAssertEqual(fixture.authenticator.count, 1)

        fixture.isLocked = true
        do {
            _ = try await fixture.secrets.unlock(fixture.spaceID, browser: fixture.browser)
            XCTFail("Opened a locked Space's passwords")
        } catch {}
    }

    func testALockedSpaceShowsNothingAndForgetsTheApproval() async throws {
        let fixture = try Fixture()
        let id = try await fixture.add()
        _ = try await fixture.reveal(id)

        fixture.isLocked = true
        let refusedWhileLocked = await fixture.refuses(id)
        XCTAssertTrue(refusedWhileLocked)
        XCTAssertEqual(fixture.authenticator.count, 1, "A locked Space isn't worth asking about.")

        fixture.isLocked = false
        fixture.authenticator.onAsk = { fixture.isLocked = true }
        let refusedWhenItLocksMeanwhile = await fixture.refuses(id)
        XCTAssertTrue(refusedWhenItLocksMeanwhile)
        XCTAssertEqual(fixture.authenticator.count, 2)
    }

    // MARK: - Actions - Changing

    func testChangingAndDeletingNeedTheDeviceOwner() async throws {
        let fixture = try Fixture()
        let id = try await fixture.add()
        var secret = try await fixture.reveal(id)
        secret.password = "changed"
        secret.sites.append(try VaultSecrets.site("https://example.org"))
        secret.codeLink = nil
        try await fixture.secrets.save(secret, isNew: false, in: fixture.spaceID, browser: fixture.browser)
        let saved = try await fixture.reveal(id)
        XCTAssertEqual(saved.password, "changed")
        XCTAssertEqual(saved.sites.map(\.description), ["https://example.com", "https://example.org"])
        XCTAssertNil(saved.code)

        fixture.secrets.forgetApprovals()
        fixture.authenticator.approves = false
        let descriptors = try await fixture.browser.savedCredentialInventory(in: fixture.spaceID).descriptors
        let items = descriptors.map { VaultListItem($0, extras: nil) }
        do {
            try await fixture.secrets.delete(items, in: fixture.spaceID, browser: fixture.browser)
            XCTFail("Deleted without approval")
        } catch {}
        let kept = try await fixture.browser.savedCredentialInventory(in: fixture.spaceID).descriptors
        XCTAssertEqual(kept.count, 1)

        fixture.authenticator.approves = true
        try await fixture.secrets.delete(items, in: fixture.spaceID, browser: fixture.browser)
        let left = try await fixture.browser.savedCredentialInventory(in: fixture.spaceID).descriptors
        XCTAssertTrue(left.isEmpty)
    }

    /// "Never for This Website" holds for that site alone, and only until the person takes it back.
    func testAnExcludedWebsiteCanBeTakenBack() throws {
        let fixture = try Fixture()
        let (browser, spaceID) = (fixture.browser, fixture.spaceID)
        let excluded = try VaultSecrets.site("example.com")
        let other = try VaultSecrets.site("example.org")
        func offers(_ site: CredentialOrigin) -> Bool { browser.offersToSaveCredentials(for: site, in: spaceID) }
        XCTAssertTrue(offers(excluded) && offers(other))

        browser.neverSaveCredentials(for: excluded, in: spaceID)
        XCTAssertFalse(offers(excluded))
        XCTAssertTrue(offers(other))
        XCTAssertEqual(browser.spaceModel(spaceID)?.settings.credentialPreferences.neverSavedSites, [excluded])

        browser.allowSavingCredentials(for: excluded, in: spaceID)
        XCTAssertTrue(offers(excluded))
        XCTAssertEqual(browser.spaceModel(spaceID)?.settings.credentialPreferences.neverSavedSites, [])
    }

    func testWebsitesAndSetupKeysAreReadAsPeopleTypeThem() throws {
        XCTAssertEqual(try VaultSecrets.site(" example.com/login ").description, "https://example.com")
        for text in ["", "example", "not a site"] { XCTAssertThrowsError(try VaultSecrets.site(text), text) }
        XCTAssertNil(try VaultSecrets.codeLink("  "))
        let link = "otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&digits=8"
        XCTAssertEqual(try VaultSecrets.codeLink(link).flatMap(VaultTOTPConfiguration.init(otpauthURI:))?.digits, 8)
        XCTAssertThrowsError(try VaultSecrets.codeLink("not base32!"))
    }
}
