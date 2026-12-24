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
            for: BrowserCredential(descriptor: written, password: "secret"))

        let older = try JSONDecoder().decode(PreS62CredentialDescriptor.self, from: item.metadata)
        XCTAssertEqual(older.spaceID.rawValue, spaceID)
        XCTAssertEqual(older.id.rawValue, written.id)
        XCTAssertEqual(older.username, written.username)
        XCTAssertTrue(older.isSynchronizable)

        let olderItem = CredentialKeychainItem(
            account: item.account, metadata: try JSONEncoder().encode(older), secret: item.secret,
            isSynchronizable: true)
        let vault = await vault(holding: [olderItem])
        let read = try await vault.descriptors()
        XCTAssertEqual(read, [written])
    }

    /// A saved IPv6 origin reads back, so the Space's passwords stay readable.
    func testDescriptorsReadAnIPv6Origin() async throws {
        let spaceID = UUID()
        let origin = try XCTUnwrap(CredentialOrigin(url: URL(string: "http://[2001:DB8::1]:8001/login")!))
        let written = descriptor(id: UUID(), spaceID: spaceID, username: "person", origin: origin)
        let item = try CredentialKeychainCodec().item(
            for: BrowserCredential(descriptor: written, password: "secret"))
        let vault = await vault(holding: [item])

        let read = try await vault.descriptors()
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
                for: BrowserCredential(descriptor: written, password: "secret"))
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
        let vault = await vault(over: store, holding: [unreadableItem])

        try await vault.save(BrowserCredential(descriptor: readable, password: "secret"))
        let listed = try await vault.descriptors()
        XCTAssertEqual(listed, [readable])
        let inventory = try await vault.inventory()
        XCTAssertEqual(inventory.descriptors, [readable])

        try await vault.delete(id: readable.id)
        let kept = await store.items(in: CredentialKeychainNamespace.service(prefix: "test.ohm"))
        XCTAssertEqual(kept, [unreadableItem])
    }

    /// What a login keeps beside its password lives in a companion item: the
    /// login's own item stays as older builds read it, the list says whether
    /// it keeps notes and a code, and the companion goes with its login.
    func testNotesAndCodesLiveBesideTheLoginAndGoWithIt() async throws {
        let spaceID = UUID()
        let store = InMemoryCredentialKeychainStore()
        let vault = KeychainCredentialVault(store: store, servicePrefix: "test.ohm")
        let login = descriptor(id: UUID(), spaceID: spaceID, username: "person")
        let other = descriptor(id: UUID(), spaceID: spaceID, username: "other")
        let extras = BrowserCredentialExtras(
            notes: "In the safe.", codeLink: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP")
        for saved in [login, other] {
            try await vault.save(BrowserCredential(descriptor: saved, password: "secret"))
            try await vault.saveExtras(extras, for: saved)
        }
        let service = CredentialKeychainNamespace.service(prefix: "test.ohm")
        let extrasService = CredentialKeychainNamespace.extrasService(prefix: "test.ohm")

        let inventory = try await vault.inventory()
        XCTAssertEqual(inventory.extras[login.id], BrowserCredentialExtrasSummary(hasNotes: true, hasCode: true))
        let loginItem = try await store.items(account: login.id.uuidString.lowercased(), in: service).first
        XCTAssertEqual(loginItem.map { String(decoding: $0.secret, as: UTF8.self) }, "secret")
        let read = try await vault.extras(id: login.id)
        XCTAssertEqual(read, extras)

        try await vault.delete(id: login.id)
        try await vault.delete(id: other.id)
        let companions = try await store.items(in: extrasService)
        XCTAssertTrue(companions.isEmpty)
    }

    private func vault(
        over store: InMemoryCredentialKeychainStore = InMemoryCredentialKeychainStore(),
        holding items: [CredentialKeychainItem]
    ) async -> KeychainCredentialVault {
        for item in items {
            await store.upsert(item, in: CredentialKeychainNamespace.service(prefix: "test.ohm"))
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
