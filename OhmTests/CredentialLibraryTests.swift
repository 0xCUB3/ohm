import OhmCore
import XCTest

@testable import Ohm

/// The one library of passwords and passkeys, and moving into it what earlier
/// builds filed under each Space. Whatever stops the move, and whichever device
/// makes it, no secret is lost or changed, and it ends the same.
@MainActor
final class CredentialLibraryTests: XCTestCase {
    // MARK: - Types

    /// One device's Keychain: what it alone has, over what iCloud shares.
    private actor Device: CredentialKeychainStoring {
        struct Stopped: Error {}

        let local = InMemoryCredentialKeychainStore()
        let cloud: InMemoryCredentialKeychainStore
        /// The changes left before this device stops, or nil for no end.
        private var changesLeft: Int?
        private(set) var changes = 0

        init(cloud: InMemoryCredentialKeychainStore = InMemoryCredentialKeychainStore()) { self.cloud = cloud }

        func stop(after changes: Int?) {
            changesLeft = changes
            self.changes = 0
        }

        private func change() throws {
            if let changesLeft {
                guard changesLeft > 0 else { throw Stopped() }
                self.changesLeft = changesLeft - 1
            }
            changes += 1
        }

        func services(withPrefix prefix: String) async -> [String] {
            Set(await local.services(withPrefix: prefix) + cloud.services(withPrefix: prefix)).sorted()
        }

        func descriptorItems(in service: String) async -> [CredentialKeychainDescriptorItem] {
            await local.descriptorItems(in: service) + cloud.descriptorItems(in: service)
        }

        func items(in service: String) async -> [CredentialKeychainItem] {
            await local.items(in: service) + cloud.items(in: service)
        }

        func item(account: String, in service: String) async -> CredentialKeychainItem? {
            if let item = await local.item(account: account, in: service) { return item }
            return await cloud.item(account: account, in: service)
        }

        func upsert(_ item: CredentialKeychainItem, in service: String) async throws {
            try change()
            await (item.isSynchronizable ? cloud : local).upsert(item, in: service)
        }

        func delete(account: String, in service: String) async throws {
            try change()
            await local.delete(account: account, in: service)
            await cloud.delete(account: account, in: service)
        }

        func remove(_ item: CredentialKeychainItem, in service: String) async throws {
            try change()
            await (item.isSynchronizable ? cloud : local).remove(item, in: service)
        }
    }

    /// A login as earlier builds filed it.
    private struct Old {
        var id = UUID()
        let space: UUID
        var username = "ada"
        var password = "secret"
        var site = "shop.example"
        var notes: String?
        var updated: TimeInterval = 1
        var isInICloud = false
    }

    // MARK: - Static Variables

    private static let prefix = "test.library"

    // MARK: - Variables

    private let work = UUID()
    private let home = UUID()
    /// A Space no device has any more.
    private let gone = UUID()

    // MARK: - Actions - Moving

    func testEverySpacesSecretsMoveAndNothingIsLostWhereverItStops() async throws {
        let shared = UUID()
        let old = [
            Old(space: work, notes: "pin"),
            // The same login, saved in another Space too, and in one that is gone.
            Old(space: home), Old(space: gone),
            Old(space: gone, username: "stranded", password: "only here"),
            // One name in two Spaces that hold different passwords.
            Old(id: shared, space: work, username: "bob", password: "new", updated: 5),
            Old(id: shared, space: home, username: "bob", password: "old", updated: 2),
            Old(space: home, username: "cloud", password: "synced", notes: "n", isInICloud: true),
            Old(space: work, username: "cloud", password: "synced", isInICloud: true),
        ]
        let expected = Set(old.map { "\($0.username)/\($0.password)" })

        let whole = Device()
        try await file(old, in: whole)
        let settled = try await logins(of: whole)
        XCTAssertEqual(Set(settled.map(\.secret)), expected)
        XCTAssertEqual(settled.count, expected.count, "Copies of one login are one login.")
        XCTAssertEqual(settled.first { $0.secret == "ada/secret" }?.notes, "pin")
        let left = await whole.local.services(withPrefix: CredentialKeychainNamespace.spacesPrefix(Self.prefix))
        XCTAssertTrue(left.isEmpty)
        let changes = await whole.changes

        for stop in 0...changes {
            let device = Device()
            try await file(old, in: device)
            await device.stop(after: stop)
            _ = try? await logins(of: device)
            // Between two starts everything is somewhere, whatever it is filed as.
            let everywhere = await secrets(in: device)
            XCTAssertTrue(everywhere.isSuperset(of: expected.map { String($0.split(separator: "/")[1]) }), "\(stop)")
            await device.stop(after: nil)
            let finished = try await logins(of: device)
            XCTAssertEqual(finished.map(\.secret).sorted(), settled.map(\.secret).sorted(), "Stopped after \(stop)")
            XCTAssertEqual(finished.map(\.notes).compactMap { $0 }.sorted(), ["n", "pin"], "Stopped after \(stop)")
        }
    }

    func testMovingAgainChangesNothing() async throws {
        let device = Device()
        try await file([Old(space: work), Old(space: home, isInICloud: true)], in: device)
        _ = try await logins(of: device)
        await device.stop(after: nil)
        _ = try await logins(of: device)
        let changes = await device.changes
        XCTAssertEqual(changes, 0)
    }

    func testTwoDevicesThatShareICloudEndWithTheSameLogins() async throws {
        let twin = UUID()
        let shared = [
            Old(space: work, username: "a", notes: "x", isInICloud: true),
            Old(space: home, username: "a", isInICloud: true),
            Old(id: twin, space: work, username: "b", password: "1", updated: 3, isInICloud: true),
            Old(id: twin, space: home, username: "b", password: "2", updated: 1, isInICloud: true),
        ]
        let cloud = InMemoryCredentialKeychainStore()
        let (mac, phone) = (Device(cloud: cloud), Device(cloud: cloud))
        try await file(shared + [Old(space: work, username: "mac")], in: mac)
        try await file([Old(space: home, username: "phone"), Old(space: gone, username: "a")], in: phone)

        // The first stops halfway, and the other goes on from what it left.
        await mac.stop(after: 3)
        _ = try? await logins(of: mac)
        let onPhone = try await logins(of: phone)
        await mac.stop(after: nil)
        let onMac = try await logins(of: mac)
        let again = try await logins(of: phone)

        let both = ["a/secret", "b/1", "b/2"]
        XCTAssertEqual(onPhone.map(\.secret).sorted(), both + ["phone/secret"])
        XCTAssertEqual(onMac.map(\.secret).sorted(), both + ["mac/secret"])
        XCTAssertEqual(again, onPhone)
        XCTAssertEqual(Set(onMac.map(\.id)).intersection(onPhone.map(\.id)).count, 3)
        // Builds that read only Spaces still find what iCloud holds.
        let olderBuilds = await cloud.services(withPrefix: CredentialKeychainNamespace.spacesPrefix(Self.prefix))
        XCTAssertEqual(olderBuilds.count, 3)
    }

    func testAnOlderBuildsLaterEditComesInAndItsOldFormNeverComesBack() async throws {
        let login = Old(space: work, password: "first", isInICloud: true)
        let device = Device()
        try await file([login], in: device)
        _ = try await logins(of: device)

        var edited = login
        (edited.password, edited.updated) = ("second", 9)
        try await file([edited], in: device)
        var now = try await logins(of: device)
        XCTAssertEqual(now.map(\.secret), ["ada/second"])

        // Changed here, the copy older builds read is only an earlier form of it.
        let vault = vault(over: device)
        let saved = try await vault.credential(id: login.id)
        var credential = try XCTUnwrap(saved)
        credential.password = "third"
        credential.descriptor.updatedAt = Date(timeIntervalSince1970: 20)
        try await vault.save(credential)
        now = try await logins(of: device)
        XCTAssertEqual(now.map(\.secret), ["ada/third"])
    }

    // MARK: - Actions - Deleting

    func testWhatThePersonDeletesStaysDeletedOnEveryDevice() async throws {
        let cloud = InMemoryCredentialKeychainStore()
        let (mac, phone) = (Device(cloud: cloud), Device(cloud: cloud))
        try await file(
            [
                Old(space: work, isInICloud: true), Old(space: home, isInICloud: true),
                Old(space: home, username: "kept"),
            ],
            in: mac)
        let before = try await logins(of: mac)
        let doomed = try XCTUnwrap(before.first { $0.secret == "ada/secret" })
        try await vault(over: mac).delete(id: doomed.id)

        let onMac = try await logins(of: mac)
        let onPhone = try await logins(of: phone)
        XCTAssertEqual(onMac.map(\.secret), ["kept/secret"])
        XCTAssertTrue(onPhone.isEmpty)
        let left = await secrets(in: phone)
        XCTAssertTrue(left.isEmpty, "Nothing of it stays for older builds either.")
    }

    // MARK: - Actions - Passkeys

    func testPasskeysMoveOnceEachAndKeepTheHighestCount() async throws {
        func passkey(_ space: UUID, key: UInt8, count: UInt32) -> VaultPasskeyRecord {
            VaultPasskeyRecord(
                metadata: VaultPasskeyMetadata(
                    spaceID: space, credentialID: Data([key]), rpId: "shop.example", userHandle: Data([9]),
                    userName: "ada", userDisplayName: "Ada", signCount: count,
                    createdAt: Date(timeIntervalSince1970: 1)),
                privateKeyData: Data([key, key]))
        }
        let old = [passkey(work, key: 1, count: 4), passkey(gone, key: 1, count: 7), passkey(gone, key: 2, count: 0)]
        var changes = 0
        for stop in [nil] + (0...12).map(Optional.init) {
            let device = Device()
            for record in old {
                try await device.upsert(
                    CredentialKeychainItem(
                        account: record.metadata.id.uuidString.lowercased(),
                        metadata: try JSONEncoder().encode(record.metadata), secret: record.privateKeyData,
                        isSynchronizable: false),
                    in: CredentialKeychainNamespace.service(ofSpace: record.metadata.spaceID, prefix: Self.prefix)
                        + "-passkeys")
            }
            func store() -> KeychainPasskeyStore {
                KeychainPasskeyStore(store: device, servicePrefix: Self.prefix, locks: { _ in [:] })
            }
            await device.stop(after: stop)
            _ = try? await store().passkeys()
            if stop == nil { changes = await device.changes }
            await device.stop(after: nil)
            let kept = try await store().passkeys()
            XCTAssertEqual(Set(kept.map { [UInt32($0.credentialID[0]), $0.signCount] }), [[1, 7], [2, 0]])
            XCTAssertEqual(kept.count, 2)
            let record = try await store().passkeyRecord(
                id: try XCTUnwrap(kept.first { $0.credentialID == Data([1]) }).id)
            XCTAssertEqual(record?.privateKeyData, Data([1, 1]))
        }
        XCTAssertLessThanOrEqual(changes, 12, "Every place it can stop was tried.")
    }

    // MARK: - Actions - Locks

    func testALockCoversWhatWasSavedBehindItInEverySpace() async throws {
        let device = Device()
        try await file(
            [
                Old(space: home, username: "private"), Old(space: work, username: "open"),
                // Kept in both, so the lock never held it.
                Old(space: home, username: "both", updated: 9), Old(space: work, username: "both"),
                // Kept behind the lock and in a Space that is gone, which let nobody at it.
                Old(space: gone, username: "guarded", updated: 9), Old(space: home, username: "guarded"),
            ], in: device)
        func shown(_ lock: CredentialSpaceLock) async throws -> [String] {
            let (home, work) = (home, work)
            let vault = KeychainCredentialVault(
                store: device, servicePrefix: Self.prefix,
                locks: {
                    Dictionary(uniqueKeysWithValues: $0.map { ($0, $0 == home ? lock : $0 == work ? .open : .gone) })
                })
            for login in try await vault.homes().keys {
                let isShown = try await vault.descriptors().contains { $0.id == login }
                let credential = try await vault.credential(id: login)
                XCTAssertEqual(credential != nil, isShown)
            }
            return try await vault.descriptors().map(\.username).sorted()
        }
        var names = try await shown(.locked)
        XCTAssertEqual(names, ["both", "open"])
        names = try await shown(.unlocked)
        XCTAssertEqual(names, ["both", "guarded", "open", "private"])
        names = try await shown(.gone)
        XCTAssertEqual(names, ["both", "guarded", "open", "private"], "Deleting a Space deletes no password.")
    }

    // MARK: - Actions - Fixtures

    private struct Kept: Equatable {
        let id: UUID
        let secret: String
        let notes: String?
    }

    private func vault(over device: Device) -> KeychainCredentialVault {
        KeychainCredentialVault(store: device, servicePrefix: Self.prefix)
    }

    /// What a launch on `device` finds, once it moved what it could.
    private func logins(of device: Device) async throws -> [Kept] {
        try await vault(over: device).records().map {
            Kept(
                id: $0.credential.descriptor.id,
                secret: "\($0.credential.descriptor.username)/\($0.credential.password)",
                notes: $0.extras.notes.nilIfEmpty)
        }
    }

    private func secrets(in device: Device) async -> Set<String> {
        var found: Set<String> = []
        for service in await device.services(withPrefix: Self.prefix) where !service.hasSuffix("-extras") {
            for item in await device.items(in: service) where !item.secret.isEmpty {
                found.insert(String(decoding: item.secret, as: UTF8.self))
            }
        }
        return found
    }

    private func file(_ logins: [Old], in device: Device) async throws {
        let codec = CredentialKeychainCodec()
        for login in logins {
            let descriptor = CredentialDescriptor(
                id: login.id, spaceID: login.space,
                origin: try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://\(login.site)")))),
                username: login.username, createdAt: Date(timeIntervalSince1970: 0),
                updatedAt: Date(timeIntervalSince1970: login.updated), isSynchronizable: login.isInICloud)
            let service = CredentialKeychainNamespace.service(ofSpace: login.space, prefix: Self.prefix)
            try await device.upsert(
                codec.item(for: BrowserCredential(descriptor: descriptor, password: login.password)), in: service)
            guard let notes = login.notes else { continue }
            try await device.upsert(
                codec.extrasItem(for: BrowserCredentialExtras(notes: notes, codeLink: nil), of: descriptor),
                in: service + "-extras")
        }
        await device.stop(after: nil)
    }
}
