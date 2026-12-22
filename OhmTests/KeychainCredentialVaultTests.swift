import Foundation
import XCTest

@testable import Ohm

@MainActor
final class KeychainCredentialVaultTests: XCTestCase {
    /// Synchronizable descriptors reach builds on other devices that read a
    /// Space only as `{"rawValue": UUID}`. What this build writes decodes
    /// with that older shape, and what an older build wrote reads here.
    func testDescriptorsKeepTheSpaceSpellingOlderBuildsRead() async throws {
        let spaceID = UUID()
        var written = descriptor(id: UUID(), spaceID: spaceID, username: "person")
        written.isSynchronizable = true
        let item = try CredentialKeychainCodec().item(
            for: BrowserCredential(descriptor: written, password: "secret"), expectedSpaceID: spaceID)

        let older = try JSONDecoder().decode(PreS62CredentialDescriptor.self, from: item.metadata)
        XCTAssertEqual(older.spaceID.rawValue, spaceID)
        XCTAssertEqual(older.id.rawValue, written.id)
        XCTAssertEqual(older.username, written.username)
        XCTAssertTrue(older.isSynchronizable)

        let olderItem = CredentialKeychainItem(
            account: item.account, metadata: try JSONEncoder().encode(older), secret: item.secret,
            isSynchronizable: true)
        let vault = await vault(holding: [olderItem], in: spaceID)
        let read = try await vault.descriptors(in: spaceID)
        XCTAssertEqual(read, [written])
    }

    /// A saved IPv6 origin reads back, so the Space's passwords stay readable.
    func testDescriptorsReadAnIPv6Origin() async throws {
        let spaceID = UUID()
        let origin = try XCTUnwrap(CredentialOrigin(url: URL(string: "http://[2001:DB8::1]:8001/login")!))
        let written = descriptor(id: UUID(), spaceID: spaceID, username: "person", origin: origin)
        let item = try CredentialKeychainCodec().item(
            for: BrowserCredential(descriptor: written, password: "secret"), expectedSpaceID: spaceID)
        let vault = await vault(holding: [item], in: spaceID)

        let read = try await vault.descriptors(in: spaceID)
        XCTAssertEqual(read, [written])
        XCTAssertEqual(read.first?.origin.host, "2001:db8::1")
    }

    /// An origin that would not read back is refused when it is written, so it
    /// never reaches the Keychain and blocks reading the Space.
    func testItemsRefuseAnOriginThatWouldNotReadBack() {
        let spaceID = UUID()
        let written = descriptor(
            id: UUID(), spaceID: spaceID, username: "person",
            origin: CredentialOrigin(scheme: "https", host: "a b", port: 443))

        XCTAssertThrowsError(
            try CredentialKeychainCodec().item(
                for: BrowserCredential(descriptor: written, password: "secret"), expectedSpaceID: spaceID)
        ) { error in
            XCTAssertEqual(error as? CredentialVaultError, .malformedStoredCredential)
        }
    }

    /// An item that no longer reads back is left out of the Space's listings
    /// instead of failing them, and keeps its place as others change.
    func testAnUnreadableItemIsLeftOutAndKept() async throws {
        let spaceID = UUID()
        let readable = descriptor(id: UUID(), spaceID: spaceID, username: "person")
        let unreadable = descriptor(
            id: UUID(), spaceID: spaceID, username: "zone",
            origin: CredentialOrigin(scheme: "https", host: "fe80::1%en0", port: 443))
        let unreadableItem = try keychainItem(descriptor: unreadable, password: "zone-secret")
        let store = InMemoryCredentialKeychainStore()
        let vault = await vault(over: store, holding: [unreadableItem], in: spaceID)

        try await vault.save(BrowserCredential(descriptor: readable, password: "secret"), in: spaceID)
        let listed = try await vault.descriptors(in: spaceID)
        XCTAssertEqual(listed, [readable])
        let inventory = try await vault.inventory(in: spaceID)
        XCTAssertEqual(inventory.descriptors, [readable])

        try await vault.delete(id: readable.id, in: spaceID)
        let kept = await store.items(in: CredentialKeychainNamespace.service(for: spaceID, prefix: "test.ohm"))
        XCTAssertEqual(kept, [unreadableItem])
    }

    /// What a login keeps beside its password lives in a companion item: the
    /// login's own item stays as older builds read it, the list says whether
    /// it keeps notes and a code, and the companion goes with its login, even
    /// a local one whose login an older build deleted.
    func testNotesAndCodesLiveBesideTheLoginAndGoWithIt() async throws {
        let spaceID = UUID()
        let store = InMemoryCredentialKeychainStore()
        let vault = KeychainCredentialVault(store: store, servicePrefix: "test.ohm")
        let login = descriptor(id: UUID(), spaceID: spaceID, username: "person")
        let other = descriptor(id: UUID(), spaceID: spaceID, username: "other")
        let extras = BrowserCredentialExtras(
            notes: "In the safe.", codeLink: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP")
        for saved in [login, other] {
            try await vault.save(BrowserCredential(descriptor: saved, password: "secret"), in: spaceID)
            try await vault.saveExtras(extras, for: saved, in: spaceID)
        }
        let service = CredentialKeychainNamespace.service(for: spaceID, prefix: "test.ohm")
        let extrasService = CredentialKeychainNamespace.extrasService(for: spaceID, prefix: "test.ohm")

        let inventory = try await vault.inventory(in: spaceID)
        XCTAssertEqual(inventory.extras[login.id], BrowserCredentialExtrasSummary(hasNotes: true, hasCode: true))
        let loginItem = try await store.item(account: login.id.uuidString.lowercased(), in: service)
        XCTAssertEqual(loginItem.map { String(decoding: $0.secret, as: UTF8.self) }, "secret")
        let read = try await vault.extras(id: login.id, in: spaceID)
        XCTAssertEqual(read, extras)

        try await vault.delete(id: login.id, in: spaceID)
        try await store.delete(account: other.id.uuidString.lowercased(), in: service)
        _ = try await vault.inventory(in: spaceID)
        let companions = try await store.items(in: extrasService)
        XCTAssertTrue(companions.isEmpty)
    }

    /// A companion in iCloud is never taken for an orphan, since iCloud may
    /// bring its login after it and removing it would remove it everywhere; a
    /// local one whose login is gone goes. A companion whose login keeps the
    /// other iCloud choice, as after an older build moved the logins alone,
    /// follows its login.
    func testCompanionsInICloudOutliveAMissingLoginAndFollowTheirLoginsICloudChoice() async throws {
        let spaceID = UUID()
        let store = InMemoryCredentialKeychainStore()
        let vault = KeychainCredentialVault(store: store, servicePrefix: "test.ohm")
        let extras = BrowserCredentialExtras(notes: "Kept.", codeLink: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP")
        var arriving = descriptor(id: UUID(), spaceID: spaceID, username: "arriving")
        arriving.isSynchronizable = true
        let deleted = descriptor(id: UUID(), spaceID: spaceID, username: "deleted")
        let moved = descriptor(id: UUID(), spaceID: spaceID, username: "moved")
        let kept = descriptor(id: UUID(), spaceID: spaceID, username: "kept")
        for login in [arriving, deleted, moved, kept] {
            try await vault.save(BrowserCredential(descriptor: login, password: "secret"), in: spaceID)
            try await vault.saveExtras(extras, for: login, in: spaceID)
        }
        let service = CredentialKeychainNamespace.service(for: spaceID, prefix: "test.ohm")
        let extrasService = CredentialKeychainNamespace.extrasService(for: spaceID, prefix: "test.ohm")
        // iCloud has brought the companion of `arriving` but not yet its login;
        // an older build deleted `deleted` and moved `moved` into iCloud alone.
        try await store.delete(account: arriving.id.uuidString.lowercased(), in: service)
        try await store.delete(account: deleted.id.uuidString.lowercased(), in: service)
        var movedInICloud = moved
        movedInICloud.isSynchronizable = true
        try await store.upsert(try keychainItem(descriptor: movedInICloud, password: "secret"), in: service)

        _ = try await vault.inventory(in: spaceID)

        let companions = Dictionary(
            uniqueKeysWithValues: try await store.items(in: extrasService).map { ($0.account, $0.isSynchronizable) })
        XCTAssertEqual(
            companions,
            [
                arriving.id.uuidString.lowercased(): true,
                moved.id.uuidString.lowercased(): true,
                kept.id.uuidString.lowercased(): false,
            ])
        let movedExtras = try await vault.extras(id: moved.id, in: spaceID)
        XCTAssertEqual(movedExtras, extras)
    }

    private func vault(
        over store: InMemoryCredentialKeychainStore = InMemoryCredentialKeychainStore(),
        holding items: [CredentialKeychainItem], in spaceID: UUID
    ) async -> KeychainCredentialVault {
        for item in items {
            await store.upsert(item, in: CredentialKeychainNamespace.service(for: spaceID, prefix: "test.ohm"))
        }
        return KeychainCredentialVault(store: store, servicePrefix: "test.ohm")
    }

    private func descriptor(
        id: UUID,
        spaceID: UUID,
        username: String,
        origin: CredentialOrigin = CredentialOrigin(
            securityProtocol: "https",
            host: "example.com",
            port: 443
        )!
    ) -> CredentialDescriptor {
        CredentialDescriptor(
            id: id,
            spaceID: spaceID,
            origin: origin,
            username: username,
            createdAt: Date(timeIntervalSince1970: 1_000),
            isSynchronizable: false
        )
    }

    private func keychainItem(
        descriptor: CredentialDescriptor,
        password: String
    ) throws -> CredentialKeychainItem {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return CredentialKeychainItem(
            account: descriptor.id.uuidString.lowercased(),
            metadata: try encoder.encode(descriptor),
            secret: Data(password.utf8),
            isSynchronizable: descriptor.isSynchronizable
        )
    }
}

/// The credential descriptor as builds before S6.2 coded it, with the Space in
/// its ID wrapper.
private struct PreS62CredentialDescriptor: Codable {
    struct WrappedIdentity: Codable {
        let rawValue: UUID
    }

    let id: WrappedIdentity
    let spaceID: WrappedIdentity
    let origin: CredentialOrigin
    let scope: BrowserCredentialScope
    let username: String
    let displayName: String?
    let createdAt: Date
    let updatedAt: Date
    let lastUsedAt: Date?
    let isSynchronizable: Bool
}
