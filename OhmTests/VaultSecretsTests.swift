import Foundation
import OhmCore
import XCTest

@testable import Ohm

/// What Settings may show and change of a Space's passwords: only for the device owner, whose approval
/// runs out, and never from a locked or private Space.
@MainActor
final class VaultSecretsTests: XCTestCase {
    // MARK: - Types

    @MainActor
    private final class Fixture {
        let authenticator = DeviceOwner()
        let browser: BrowserStore
        let spaceID: UUID
        var now = Date()
        private(set) lazy var secrets = VaultSecrets(
            passkeyStore: InMemoryVaultPasskeyStore(), authenticator: authenticator, now: { [unowned self] in now })

        init(locks: @escaping CredentialSpaceLocks = { _ in [:] }) throws {
            browser = BrowserStore(
                seed: SessionState.Seed.preview,
                credentialVault: KeychainCredentialVault(
                    store: InMemoryCredentialKeychainStore(), servicePrefix: "tests", locks: locks))
            spaceID = try XCTUnwrap(browser.selectedSpaceID)
        }

        func passwords(
            passkeys: (any VaultPasskeyStoring)? = nil, copy: @escaping @MainActor (String) -> Void = { _ in }
        ) -> OrbitPasswordsModel {
            OrbitPasswordsModel(
                browser: browser,
                spaceAccess: BrowserSpaceAccessController(core: browser.core, authenticator: authenticator),
                vault: OhmAgentVaultController(
                    isolated: true, passkeyStore: passkeys, deviceAuthenticator: authenticator), copySecret: copy)
        }

        func add(_ site: String = "example.com", password: String = "secret") async throws -> UUID {
            let secret = VaultSecret(
                id: UUID(), title: "Example", username: "alice", password: password,
                sites: [try VaultSecrets.site(site)], notes: "pin", codeLink: try VaultSecrets.codeLink("JBSW Y3DP"))
            try await secrets.save(secret, isNew: true, browser: browser)
            return secret.id
        }

        func reveal(_ id: UUID) async throws -> VaultSecret {
            try await secrets.reveal(id, browser: browser)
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

    @MainActor
    private final class Read {
        var onRead: (() -> Void)?

        func check() {
            onRead?()
            onRead = nil
        }
    }

    private actor UnavailablePasskeys: VaultPasskeyStoring {
        private var isAvailable: Bool

        init(isAvailable: Bool = false) { self.isAvailable = isAvailable }

        func setAvailable(_ isAvailable: Bool) { self.isAvailable = isAvailable }
        func passkeys() throws -> [VaultPasskeyMetadata] {
            guard isAvailable else { throw CocoaError(.fileReadUnknown) }
            return []
        }
        func homes() -> [UUID: UUID] { [:] }
        func passkeyRecord(id: UUID) -> VaultPasskeyRecord? { nil }
        func savePasskey(_ record: VaultPasskeyRecord) {}
        func noteUse(of id: UUID, at date: Date, signCount: UInt32) {}
        func isBackedUp(_ id: UUID?) -> Bool { false }
        func deletePasskey(id: UUID) {}
    }

    // MARK: - Actions - Access

    func testLockWhileAuthenticatingRequiresFreshApproval() async throws {
        let fixture = try Fixture()
        let model = fixture.passwords()
        fixture.authenticator.meanwhile = { model.lock() }
        await model.unlock()
        fixture.authenticator.meanwhile = {}
        XCTAssertFalse(model.isUnlocked)
        await model.unlock()
        XCTAssertTrue(model.isUnlocked)
        XCTAssertEqual(fixture.authenticator.asked, 2)
    }

    func testLockDuringKeychainReadDiscardsClipboardAndEditorSecrets() async throws {
        let read = Read()
        let fixture = try Fixture { _ in
            await read.check()
            return [:]
        }
        _ = try await fixture.add()
        var clipboardWrites = 0
        let model = fixture.passwords { _ in clipboardWrites += 1 }
        await model.unlock()
        await model.load()
        let item = try XCTUnwrap(model.items?.first)
        read.onRead = { model.lock() }
        await model.copy(\.password, of: item).value
        XCTAssertFalse(model.isUnlocked)
        XCTAssertEqual(clipboardWrites, 0)

        await model.unlock()
        read.onRead = { model.lock() }
        await model.edit(item)
        XCTAssertFalse(model.isUnlocked)
        XCTAssertNil(model.draft)
        XCTAssertNil(model.failure)
        await model.unlock()
        XCTAssertEqual(fixture.authenticator.asked, 3)
    }

    func testLockingOwningSpaceMidRevealWithholdsPassword() async throws {
        @MainActor
        final class LockGate {
            var checks = 0
            var isLocked = false

            func evaluate(_ ids: Set<UUID>) -> [UUID: CredentialSpaceLock] {
                checks += 1
                // Keep Space unlocked during initial credential(id:) read, then lock mid-reveal before recheck.
                if checks >= 2 { isLocked = true }
                return Dictionary(uniqueKeysWithValues: ids.map { ($0, isLocked ? .locked : .open) })
            }
        }
        let gate = LockGate()
        let fixture = try Fixture { ids in
            await gate.evaluate(ids)
        }
        let id = try await fixture.add()
        gate.checks = 0
        gate.isLocked = false

        do {
            _ = try await fixture.reveal(id)
            XCTFail("Expected reveal to fail when owning Space locks mid-read")
        } catch {
            XCTAssertTrue(gate.isLocked)
        }
    }

    func testFailedInventoryOffersAnotherUnlockInsteadOfAnEmptyList() async throws {
        let fixture = try Fixture()
        let model = fixture.passwords(passkeys: UnavailablePasskeys())
        await model.unlock()
        await model.load()
        XCTAssertNil(model.items)
        XCTAssertNotNil(model.failure)
        XCTAssertFalse(model.isUnlocked)
        let empty = fixture.passwords()
        await empty.unlock()
        await empty.load()
        XCTAssertEqual(empty.items?.count, 0)
        XCTAssertNil(empty.failure)
    }

    func testFailedReloadKeepsTheEditedLoginAndLocksOnceItCloses() async throws {
        let read = Read()
        let fixture = try Fixture { _ in
            await read.check()
            return [:]
        }
        let id = try await fixture.add()
        let passkeys = UnavailablePasskeys(isAvailable: true)
        var clipboardWrites = 0
        let model = fixture.passwords(passkeys: passkeys) { _ in clipboardWrites += 1 }
        await model.unlock()
        await model.load()
        let item = try XCTUnwrap(model.items?.first)
        model.selection = [id]
        await model.edit(item)

        await passkeys.setAvailable(false)
        await model.load()
        XCTAssertEqual(model.draft?.secret.password, "secret")
        XCTAssertNotNil(model.failure)
        XCTAssertNil(model.items)
        XCTAssertTrue(model.selected.isEmpty)

        // The approval is gone, so neither a secret nor the edit gets through without the device owner.
        fixture.authenticator.approves = false
        await model.copy(\.password, of: item).value
        XCTAssertEqual(clipboardWrites, 0)
        var secret = try XCTUnwrap(model.draft?.secret)
        secret.password = "changed"
        do {
            try await model.save(secret, isNew: false)
            XCTFail("Saved without approval")
        } catch {}
        XCTAssertNotNil(model.draft)
        // A later reload while the editor stays open must not repopulate items without renewed approval.
        await passkeys.setAvailable(true)
        await model.load()
        XCTAssertNil(model.items)
        XCTAssertNotNil(model.failure)

        model.draft = nil
        XCTAssertFalse(model.isUnlocked)
        XCTAssertNotNil(model.failure)

        fixture.authenticator.approves = true
        await passkeys.setAvailable(true)
        let asked = fixture.authenticator.asked
        await model.unlock()
        await model.load()
        XCTAssertEqual(fixture.authenticator.asked, asked + 1)
        XCTAssertEqual(model.items?.count, 1)
        XCTAssertNil(model.failure)

        // Locking the draft's owning Space must immediately clear the revealed secret even if reload fails.
        let reloaded = try XCTUnwrap(model.items?.first)
        await model.edit(reloaded)
        XCTAssertEqual(model.draft?.secret.password, "secret")
        await passkeys.setAvailable(false)
        XCTAssertNil(fixture.browser.setSpaceLock(true, in: fixture.spaceID))
        model.spaceAccess.lock(fixture.spaceID)
        await model.load()
        XCTAssertNil(model.draft)
        XCTAssertFalse(model.isUnlocked)
    }

    func testOneApprovalShowsSeveralPasswordsUntilItRunsOut() async throws {
        let fixture = try Fixture()
        let first = try await fixture.add()
        let second = try await fixture.add("example.org", password: "other")
        XCTAssertEqual(fixture.authenticator.asked, 0, "Adding a password shows none.")

        let shown = try await fixture.reveal(first)
        XCTAssertEqual([shown.password, shown.notes, shown.username], ["secret", "pin", "alice"])
        XCTAssertEqual(shown.code?.digits, 6)
        let other = try await fixture.reveal(second)
        XCTAssertEqual(other.password, "other")
        XCTAssertEqual(fixture.authenticator.asked, 1)

        fixture.now += VaultSecrets.approvalLifetime + 1
        fixture.authenticator.approves = false
        let refused = await fixture.refuses(first)
        XCTAssertTrue(refused)
        XCTAssertEqual(fixture.authenticator.asked, 2)
    }

    /// The Passwords view stays open exactly as long as the approval it asked for.
    func testUnlockingAsksOnceAndSaysWhenItRunsOut() async throws {
        let fixture = try Fixture()
        let id = try await fixture.add()

        let until = try await fixture.secrets.unlock(browser: fixture.browser)
        XCTAssertEqual(until, fixture.now + VaultSecrets.approvalLifetime)
        fixture.now += VaultSecrets.approvalLifetime - 1
        _ = try await fixture.reveal(id)
        let again = try await fixture.secrets.unlock(browser: fixture.browser)
        XCTAssertEqual(again, until, "Looking again doesn't make an approval last longer.")
        XCTAssertEqual(fixture.authenticator.asked, 1)
    }

    // MARK: - Actions - Changing

    func testChangingAndDeletingNeedTheDeviceOwner() async throws {
        let fixture = try Fixture()
        let id = try await fixture.add()
        var secret = try await fixture.reveal(id)
        secret.password = "changed"
        secret.sites.append(try VaultSecrets.site("https://example.org"))
        secret.codeLink = nil
        try await fixture.secrets.save(secret, isNew: false, browser: fixture.browser)
        let saved = try await fixture.reveal(id)
        XCTAssertEqual(saved.password, "changed")
        XCTAssertEqual(saved.sites.map(\.description), ["https://example.com", "https://example.org"])
        XCTAssertNil(saved.code)

        fixture.secrets.forgetApprovals()
        fixture.authenticator.approves = false
        let descriptors = try await fixture.browser.credentialVault.inventory().descriptors
        let items = descriptors.map { VaultListItem($0, extras: nil) }
        do {
            try await fixture.secrets.delete(items, browser: fixture.browser)
            XCTFail("Deleted without approval")
        } catch {}
        let kept = try await fixture.browser.credentialVault.inventory().descriptors
        XCTAssertEqual(kept.count, 1)

        fixture.authenticator.approves = true
        try await fixture.secrets.delete(items, browser: fixture.browser)
        let left = try await fixture.browser.credentialVault.inventory().descriptors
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

        browser.allowSavingCredentials(for: excluded)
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
