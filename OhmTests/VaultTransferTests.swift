import CryptoKit
import Foundation
import OhmCore
import XCTest

@testable import Ohm

/// The rules an import and an export keep over the app's own vaults: every item is accounted for once,
/// a stored password is never replaced, a stopped or failed import goes on where it was, and nothing
/// leaves without the device owner or from a locked or private Space.
@MainActor
final class VaultTransferTests: XCTestCase {
    // MARK: - Types

    private final class Authenticator: BrowserDeviceAuthenticating {
        var count = 0
        var approves = true

        func authenticate(reason: String) async throws -> Bool {
            count += 1
            return approves
        }
    }

    private final class Exporter: VaultCredentialExporting {
        var sent: [CXFExportBatch] = []
        var requests = 0
        var onRequest: () -> Void = {}

        func requestDestination() async throws {
            requests += 1
            onRequest()
        }

        func send(_ batch: CXFExportBatch) async throws { sent.append(batch) }
    }

    /// Keychain items in memory, where one chosen write fails and each write can be watched.
    private actor Keychain: CredentialKeychainStoring {
        struct WriteFailed: Error {}

        private let inner = InMemoryCredentialKeychainStore()
        private var writes = 0
        private var failingWrite: Int?
        private var onWrite: (@Sendable (Int) async -> Void)?

        func failWrite(_ number: Int) { failingWrite = writes + number }
        func watch(_ watcher: (@Sendable (Int) async -> Void)?) { onWrite = watcher }

        func descriptorItems(in service: String) async throws -> [CredentialKeychainDescriptorItem] {
            await inner.descriptorItems(in: service)
        }

        func items(in service: String) async throws -> [CredentialKeychainItem] { await inner.items(in: service) }

        func item(account: String, in service: String) async throws -> CredentialKeychainItem? {
            await inner.item(account: account, in: service)
        }

        func upsert(_ item: CredentialKeychainItem, in service: String) async throws {
            writes += 1
            await onWrite?(writes)
            if writes == failingWrite { throw WriteFailed() }
            await inner.upsert(item, in: service)
        }

        func delete(account: String, in service: String) async throws {
            await inner.delete(account: account, in: service)
        }

        func deleteAll(in service: String) async throws { await inner.deleteAll(in: service) }
    }

    private struct NotDone: Error {}

    @MainActor
    private struct Fixture {
        let keychain = Keychain()
        let authenticator = Authenticator()
        let passkeys = InMemoryVaultPasskeyStore()
        let controller: OhmAgentVaultController
        let browser: BrowserStore
        let spaceID: UUID

        init() throws {
            controller = OhmAgentVaultController(
                isolated: true, passkeyStore: passkeys, deviceAuthenticator: authenticator)
            controller.spaceLockChecker = { _ in false }
            browser = BrowserStore(
                seed: SessionState.Seed.preview,
                credentialVault: KeychainCredentialVault(store: keychain, servicePrefix: "tests"))
            spaceID = try XCTUnwrap(browser.selectedSpaceID)
        }

        func prepare(_ items: [CXFImportedItem]) async {
            controller.imports.prepare(
                CXFImportBatch(exporterDisplayName: "Passwords", items: items), into: spaceID, browser: browser)
            await controller.imports.settled()
        }

        func run() async {
            controller.imports.start()
            await controller.imports.settled()
        }

        func report() throws -> CXFImportReport {
            guard case .done(let report) = controller.imports.state else {
                throw NotDone()
            }
            return report
        }

        func saved() async throws -> [CredentialVaultRecord] { try await browser.credentialRecords(in: spaceID) }
    }

    private func login(
        _ site: String, _ password: String?, sites: [String] = [], code: VaultTOTPConfiguration? = nil,
        notes: String? = nil, modified: Date? = nil
    ) -> CXFImportedItem {
        CXFImportedItem(
            title: site,
            logins: [
                CXFImportedLogin(
                    itemID: Data(), title: site, origin: "https://\(site)",
                    additionalOrigins: sites.map { "https://\($0)" },
                    username: "alice", password: password, totp: code, notes: notes, lastModifiedAt: modified)
            ])
    }

    private func passkey(_ rpId: String, key: Data) -> CXFImportedItem {
        CXFImportedItem(
            title: rpId,
            passkeys: [
                CXFImportedPasskey(
                    credentialID: Data(rpId.utf8), rpId: rpId, userName: "alice", userDisplayName: "Alice",
                    userHandle: Data([1]), privateKeyData: key)
            ])
    }

    // MARK: - Actions - Importing

    func testImportSavesEverythingAndAccountsForEveryItem() async throws {
        let fixture = try Fixture()
        let code = try VaultTOTPConfiguration(secret: Data(repeating: 1, count: 20))
        let items = [
            login("a.example", "first", modified: Date(timeIntervalSince1970: 100)),
            login(
                "a.example", "second", sites: ["b.example"], notes: "pin", modified: Date(timeIntervalSince1970: 200)),
            login("c.example", nil, code: code),
            passkey("d.example", key: P256.Signing.PrivateKey().derRepresentation),
            CXFImportedItem(title: "Home", omissions: [.wifiNetwork]),
        ]
        await fixture.prepare(items)
        let before = try await fixture.saved()
        XCTAssertTrue(before.isEmpty, "A preview saves nothing.")
        await fixture.run()

        let report = try fixture.report()
        XCTAssertEqual([report.added, report.updated, report.alreadyHere, report.notImported], [4, 0, 0, 1])
        XCTAssertEqual(report.keptBoth, 1)
        XCTAssertEqual(report.leftOut.map(\.title), ["Home"])
        let saved = try await fixture.saved()
        XCTAssertEqual(saved.map(\.credential.password).sorted(), ["", "first", "second"])
        let second = try XCTUnwrap(saved.first { $0.credential.password == "second" })
        XCTAssertEqual(
            second.credential.descriptor.origins.map(\.description), ["https://a.example", "https://b.example"])
        XCTAssertEqual(second.credential.descriptor.passwordChangedAt, Date(timeIntervalSince1970: 200))
        XCTAssertEqual(second.extras.notes, "pin")
        let passkeyCount = await fixture.passkeys.passkeys(in: fixture.spaceID).count
        XCTAssertEqual(passkeyCount, 1)

        // The same data again has nothing to ask about and saves nothing.
        await fixture.prepare(items)
        let again = try fixture.report()
        XCTAssertEqual([again.added, again.updated, again.alreadyHere, again.notImported], [0, 0, 4, 1])

        let entries = await fixture.controller.auditLog.recent()
        XCTAssertEqual(entries.map(\.action), [.importCXF])
        XCTAssertFalse(entries.contains { "\($0)".contains("Home") || "\($0)".contains("example") })
    }

    func testImportAfterAnEarlierOneFillsInWhatItDroppedAndKeepsTheStoredPassword() async throws {
        let fixture = try Fixture()
        let stored = try await fixture.browser.saveCredential(
            username: "alice", password: "stored", for: try XCTUnwrap(URL(string: "https://a.example")),
            in: fixture.spaceID)
        await fixture.prepare([login("a.example", "stored", sites: ["b.example"]), login("a.example", "other")])
        await fixture.run()
        let report = try fixture.report()
        XCTAssertEqual([report.added, report.updated], [1, 1])
        let saved = try await fixture.saved()
        let kept = try XCTUnwrap(saved.first { $0.credential.descriptor.id == stored.id })
        XCTAssertEqual(kept.credential.password, "stored")
        XCTAssertEqual(kept.credential.descriptor.sites.map(\.host), ["b.example"])
        XCTAssertEqual(Set(saved.map(\.credential.password)), ["stored", "other"])
    }

    /// The person changes the login between the preview and the import.
    func testAPasswordChangedAfterThePreviewIsNotReplaced() async throws {
        let fixture = try Fixture()
        let url = try XCTUnwrap(URL(string: "https://a.example"))
        let stored = try await fixture.browser.saveCredential(
            username: "alice", password: "p", for: url, in: fixture.spaceID)
        await fixture.prepare([login("a.example", "p", sites: ["b.example"])])
        _ = try await fixture.browser.saveCredential(
            username: "alice", password: "changed", for: url, in: fixture.spaceID, replacing: stored)
        await fixture.run()
        let saved = try await fixture.saved()
        XCTAssertEqual(Set(saved.map(\.credential.password)), ["changed", "p"])
    }

    func testAFailedWriteKeepsWhatWasSavedAndTryingAgainFinishes() async throws {
        let fixture = try Fixture()
        let items = [login("a.example", "a"), login("b.example", "b", notes: "pin"), login("c.example", "c")]
        await fixture.prepare(items)
        // The third write is the note of the second login, whose password is saved by then.
        await fixture.keychain.failWrite(3)
        await fixture.run()
        guard case .failed(_, canRetry: true) = fixture.controller.imports.state else {
            return XCTFail("Expected a failure that can be tried again")
        }
        let partial = try await fixture.saved()
        XCTAssertEqual(partial.map(\.credential.password).sorted(), ["a", "b"])

        await fixture.run()
        let report = try fixture.report()
        XCTAssertEqual(report.recorded, 3)
        let saved = try await fixture.saved()
        XCTAssertEqual(saved.map(\.credential.password).sorted(), ["a", "b", "c"])
        XCTAssertEqual(saved.first { $0.credential.password == "b" }?.extras.notes, "pin")
    }

    func testStoppingKeepsExactlyWhatWasSavedAndGoesOnFromThere() async throws {
        let fixture = try Fixture()
        let imports = fixture.controller.imports
        await fixture.prepare((0..<10).map { login("site\($0).example", "p\($0)") })
        await fixture.keychain.watch { write in
            if write == 4 { await MainActor.run { imports.stop() } }
        }
        await fixture.run()
        guard case .ready(let preview) = imports.state else { return XCTFail("Expected a stopped import") }
        XCTAssertEqual(preview.completed, 4)
        let partial = try await fixture.saved()
        XCTAssertEqual(partial.count, 4)

        await fixture.keychain.watch(nil)
        await fixture.run()
        let report = try fixture.report()
        XCTAssertEqual(report.added, 10)
        let saved = try await fixture.saved()
        XCTAssertEqual(saved.count, 10)
    }

    func testImportStopsWhenTheSpaceLocks() async throws {
        let fixture = try Fixture()
        await fixture.prepare([login("a.example", "a")])
        fixture.controller.spaceLockChecker = { _ in true }
        await fixture.run()
        guard case .failed(_, canRetry: true) = fixture.controller.imports.state else {
            return XCTFail("Expected a locked Space to refuse")
        }
        fixture.controller.spaceLockChecker = { _ in false }
        let locked = try await fixture.saved()
        XCTAssertTrue(locked.isEmpty)
        await fixture.run()
        XCTAssertEqual(try fixture.report().added, 1)
    }

    /// Unlocking and trying again shows what importing comes to before anything is saved.
    func testAnImportThatArrivesInALockedSpaceAsksAfterItUnlocks() async throws {
        let fixture = try Fixture()
        fixture.controller.spaceLockChecker = { _ in true }
        await fixture.prepare([login("a.example", "a")])
        fixture.controller.spaceLockChecker = { _ in false }
        await fixture.run()
        guard case .ready = fixture.controller.imports.state else { return XCTFail("Expected the preview") }
        let saved = try await fixture.saved()
        XCTAssertTrue(saved.isEmpty)
    }

    /// A Sub-Space saves new passwords in its group's first Space, so that is where they are looked for.
    func testImportingIntoASubSpaceTwiceAddsNothingTwice() async throws {
        let fixture = try Fixture()
        try fixture.browser.addSubSpace(after: fixture.spaceID)
        let subSpaceID = try XCTUnwrap(fixture.browser.selectedSpaceID)
        XCTAssertNotEqual(subSpaceID, fixture.spaceID)
        let batch = CXFImportBatch(exporterDisplayName: "Passwords", items: [login("a.example", "a")])
        fixture.controller.imports.prepare(batch, into: subSpaceID, browser: fixture.browser)
        await fixture.controller.imports.settled()
        await fixture.run()
        XCTAssertEqual(try fixture.report().added, 1)
        fixture.controller.imports.prepare(batch, into: subSpaceID, browser: fixture.browser)
        await fixture.controller.imports.settled()
        XCTAssertEqual(try fixture.report().alreadyHere, 1)
    }

    // MARK: - Actions - Exporting

    func testExportSendsTheSpaceOrTheSelectionAfterAskingTheDeviceOwner() async throws {
        let fixture = try Fixture()
        let key = P256.Signing.PrivateKey()
        await fixture.prepare([
            login("a.example", "a", sites: ["b.example"], notes: "pin"), login("c.example", "c"),
            passkey("d.example", key: key.derRepresentation),
        ])
        await fixture.run()
        let exporter = Exporter()
        await fixture.controller.exports.export(from: fixture.spaceID, browser: fixture.browser, through: exporter)
        XCTAssertEqual(fixture.authenticator.count, 1)
        let batch = try XCTUnwrap(exporter.sent.first)
        XCTAssertEqual(batch.logins.map(\.password).sorted(), ["a", "c"])
        XCTAssertEqual(batch.logins.first { $0.password == "a" }?.origins, ["https://a.example", "https://b.example"])
        XCTAssertEqual(batch.logins.first { $0.password == "a" }?.notes, "pin")
        XCTAssertEqual(batch.passkeys.map(\.privateKeyData), [key.derRepresentation])

        let one = try XCTUnwrap(batch.logins.first)
        await fixture.controller.exports.export(
            from: fixture.spaceID, only: [one.id], browser: fixture.browser, through: exporter)
        XCTAssertEqual(fixture.authenticator.count, 2, "Each export asks again.")
        XCTAssertEqual(exporter.sent.last?.logins.map(\.id), [one.id])
        XCTAssertEqual(exporter.sent.last?.passkeys.count, 0)

        let entries = await fixture.controller.auditLog.recent().filter { $0.action == .exportCXF }
        XCTAssertEqual(entries.map(\.outcome), [.allowed, .allowed])
        XCTAssertFalse(entries.contains { "\($0)".contains("example") || "\($0)".contains("pin") })
    }

    func testExportIsRefusedWithoutApprovalAndFromLockedOrPrivateSpaces() async throws {
        let fixture = try Fixture()
        await fixture.prepare([login("a.example", "a")])
        await fixture.run()
        let exports = fixture.controller.exports
        let exporter = Exporter()

        fixture.authenticator.approves = false
        await exports.export(from: fixture.spaceID, browser: fixture.browser, through: exporter)
        XCTAssertEqual(exporter.requests, 0)

        fixture.authenticator.approves = true
        fixture.controller.spaceLockChecker = { _ in true }
        await exports.export(from: fixture.spaceID, browser: fixture.browser, through: exporter)
        XCTAssertEqual(exporter.requests, 0)

        // It locks while the system's sheet is open.
        fixture.controller.spaceLockChecker = { _ in false }
        exporter.onRequest = { fixture.controller.spaceLockChecker = { _ in true } }
        await exports.export(from: fixture.spaceID, browser: fixture.browser, through: exporter)
        XCTAssertEqual(exporter.requests, 1)

        fixture.controller.spaceLockChecker = { _ in false }
        exporter.onRequest = {}
        let privateBrowser = BrowserStore(
            seed: SessionState.Seed.preview, credentialVault: KeychainCredentialVault.inMemory(),
            workspaceKind: .private)
        let privateSpaceID = try XCTUnwrap(privateBrowser.selectedSpaceID)
        await exports.export(from: privateSpaceID, browser: privateBrowser, through: exporter)
        XCTAssertEqual(exporter.requests, 1)
        XCTAssertTrue(exporter.sent.isEmpty)
    }

    /// An approval doesn't last as long as the system's sheet can stay open.
    func testExportAsksAgainWhenTheApprovalIsOld() async throws {
        let fixture = try Fixture()
        await fixture.prepare([login("a.example", "a")])
        await fixture.run()
        var now = Date()
        let exports = VaultExport(
            passkeyStore: fixture.passkeys, auditLog: fixture.controller.auditLog,
            authenticator: fixture.authenticator, isLocked: { _ in false }, now: { now })
        let exporter = Exporter()
        exporter.onRequest = {
            now += 3_600
            fixture.authenticator.approves = false
        }
        await exports.export(from: fixture.spaceID, browser: fixture.browser, through: exporter)
        XCTAssertEqual(fixture.authenticator.count, 2)
        XCTAssertTrue(exporter.sent.isEmpty)
    }
}
