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

        func items(account: String, in service: String) async -> [CredentialKeychainItem] {
            await local.items(account: account, in: service) + cloud.items(account: account, in: service)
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
        let everything = Set(old.map { "\($0.username)/\($0.password)" })
        // Two passwords of one account are one login, which the newer stands for.
        let expected = everything.subtracting(["bob/old"])

        let whole = Device()
        try await file(old, in: whole)
        let settled = try await logins(of: whole)
        XCTAssertEqual(Set(settled.map(\.secret)), expected)
        XCTAssertEqual(settled.count, expected.count, "Copies of one login are one login.")
        XCTAssertEqual(settled.first { $0.secret == "bob/new" }?.earlier, ["old"], "Nothing is lost silently.")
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
            XCTAssertTrue(everywhere.isSuperset(of: everything.map { String($0.split(separator: "/")[1]) }), "\(stop)")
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

        let both = ["a/secret", "b/1"]
        XCTAssertEqual(onPhone.map(\.secret).sorted(), both + ["phone/secret"])
        XCTAssertEqual(onMac.map(\.secret).sorted(), both + ["mac/secret"])
        XCTAssertEqual(again, onPhone)
        XCTAssertEqual(Set(onMac.map(\.id)).intersection(onPhone.map(\.id)).count, 2)
        XCTAssertEqual(onMac.first { $0.secret == "b/1" }?.earlier, ["2"])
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

    // MARK: - Actions - iCloud

    /// With syncing on, what each device alone had goes to iCloud, wherever it stops, and both devices then show the
    /// same: one login for each account, with its newest password and what it was before.
    func testWhatTwoDevicesAloneHadIsOnBothWhereverItStops() async throws {
        let twin = UUID()
        func fill(_ mac: Device, _ phone: Device) async throws {
            try await file(
                [
                    Old(id: twin, space: work, username: "a", password: "new", notes: "pin", updated: 9),
                    Old(space: work, username: "same"), Old(space: work, username: "mac"),
                ], in: mac)
            try await file(
                [
                    Old(id: twin, space: work, username: "a", password: "old", updated: 2),
                    Old(space: home, username: "same"), Old(space: home, username: "phone"),
                ], in: phone)
        }
        let expected = ["a/new", "mac/secret", "phone/secret", "same/secret"]
        var changes = 0
        var stop: Int?
        repeat {
            for macFirst in [true, false] {
                let cloud = InMemoryCredentialKeychainStore()
                let (mac, phone) = (Device(cloud: cloud), Device(cloud: cloud))
                try await fill(mac, phone)
                let (first, second) = macFirst ? (mac, phone) : (phone, mac)
                await first.stop(after: stop)
                _ = try? await logins(of: first, syncs: true)
                if stop == nil { changes = max(changes, await first.changes) }
                let everywhere = await secrets(in: mac).union(await secrets(in: phone))
                XCTAssertTrue(everywhere.isSuperset(of: ["new", "old", "secret"]), "Stopped after \(stop ?? -1)")
                await first.stop(after: nil)
                await second.stop(after: nil)
                _ = try await logins(of: second, syncs: true)
                _ = try await logins(of: first, syncs: true)
                let (onMac, onPhone) = (
                    try await logins(of: mac, syncs: true), try await logins(of: phone, syncs: true)
                )
                XCTAssertEqual(onMac, onPhone, "Stopped after \(stop ?? -1)")
                XCTAssertEqual(onMac.map(\.secret).sorted(), expected, "Stopped after \(stop ?? -1)")
                let a = onMac.first { $0.secret == "a/new" }
                XCTAssertEqual(a?.earlier, ["old"])
                XCTAssertEqual(a?.notes, "pin")
                for device in [mac, phone] {
                    let left = await device.local.items(in: CredentialKeychainNamespace.service(prefix: Self.prefix))
                    XCTAssertTrue(left.isEmpty)
                }
            }
            stop = (stop ?? -1) + 1
        } while stop! <= changes
        XCTAssertGreaterThan(changes, 8)
    }

    /// A device that still has an old password doesn't bring it back over a newer one by using it.
    func testUsingALoginChangesNothingInICloud() async throws {
        let device = Device()
        try await file([Old(space: work, isInICloud: true)], in: device)
        let vault = vault(over: device, syncs: true)
        let kept = try await vault.descriptors()
        let login = try XCTUnwrap(kept.first)
        let service = CredentialKeychainNamespace.service(prefix: Self.prefix)
        let before = await device.cloud.items(in: service)
        let used = Date(timeIntervalSince1970: 50)
        try await vault.noteUse(of: login.id, at: used)
        let after = await device.cloud.items(in: service)
        XCTAssertEqual(before, after)
        let shown = try await vault.descriptors().first?.lastUsedAt
        XCTAssertEqual(shown, used)
        let elsewhere = await device.cloud.services(withPrefix: Self.prefix).filter { $0.hasSuffix("-used") }
        XCTAssertTrue(elsewhere.isEmpty, "When this device used it stays here.")
    }

    /// Turned off, syncing takes nothing out of iCloud, even as it is edited, and what is saved then stays here until
    /// it is on again.
    func testTurningSyncingOffTakesNothingAway() async throws {
        let device = Device()
        try await file([Old(space: work, username: "cloud", isInICloud: true)], in: device)
        let off = vault(over: device)
        let shown = try await off.descriptors()
        let known = try XCTUnwrap(shown.first)
        let record = try await off.credential(id: known.id)
        var edited = try XCTUnwrap(record)
        edited.password = "edited"
        try await off.save(edited)
        try await off.save(
            BrowserCredential(
                descriptor: CredentialDescriptor(spaceID: work, origin: known.origin, username: "here"),
                password: "only"))
        let service = CredentialKeychainNamespace.service(prefix: Self.prefix)
        var cloud = await device.cloud.items(in: service).map { String(decoding: $0.secret, as: UTF8.self) }
        XCTAssertEqual(cloud, ["edited"])
        var here = await device.local.items(in: service).map { String(decoding: $0.secret, as: UTF8.self) }
        XCTAssertEqual(here, ["only"])

        _ = try await logins(of: device, syncs: true)
        cloud = await device.cloud.items(in: service).map { String(decoding: $0.secret, as: UTF8.self) }.sorted()
        here = await device.local.items(in: service).map { String(decoding: $0.secret, as: UTF8.self) }
        XCTAssertEqual(cloud, ["edited", "only"])
        XCTAssertEqual(here, [])
    }

    /// Passkeys reach the other device, keep their key, and never sign with a count a site has seen already.
    func testPasskeysSyncAndEveryDeviceCountsOnward() async throws {
        func passkey(_ count: UInt32) -> VaultPasskeyRecord {
            VaultPasskeyRecord(
                metadata: VaultPasskeyMetadata(
                    spaceID: work, credentialID: Data([1]), rpId: "shop.example", userHandle: Data([9]),
                    userName: "ada", userDisplayName: "Ada", signCount: count,
                    createdAt: Date(timeIntervalSince1970: 1)),
                privateKeyData: Data([1, 1]))
        }
        let cloud = InMemoryCredentialKeychainStore()
        let (mac, phone) = (Device(cloud: cloud), Device(cloud: cloud))
        // Each had its own copy of one passkey, and the Mac used it.
        try await passkeys(over: mac).savePasskey(passkey(7))
        try await passkeys(over: phone).savePasskey(passkey(0))
        _ = try await passkeys(over: phone, syncs: true).passkeys()
        _ = try await passkeys(over: mac, syncs: true).passkeys()
        let (onMac, onPhone) = (
            try await passkeys(over: mac, syncs: true).passkeys(),
            try await passkeys(over: phone, syncs: true).passkeys()
        )
        XCTAssertEqual(onMac.map(\.signCount), [7])
        XCTAssertEqual(onMac, onPhone)
        let id = try XCTUnwrap(onPhone.first?.id)
        let record = try await passkeys(over: phone, syncs: true).passkeyRecord(id: id)
        XCTAssertEqual(record?.privateKeyData, Data([1, 1]))

        // They sign in turn, a second apart, and neither hears how far the other came.
        var last: UInt32 = 7
        for second in 0..<6 {
            let device = second.isMultiple(of: 2) ? mac : phone
            let store = passkeys(over: device, syncs: true)
            let date = Date(timeIntervalSince1970: 1_800_000_000 + Double(second))
            let record = try await store.passkeyRecord(id: id)
            let count = try XCTUnwrap(record).metadata.nextSignCount(at: date)
            XCTAssertGreaterThan(count, last)
            try await store.noteUse(of: id, at: date, signCount: count)
            last = count
        }
        XCTAssertEqual(passkey(0).metadata.nextSignCount(at: .now), 0, "One that never counted doesn't start to.")

        try await passkeys(over: mac, syncs: true).deletePasskey(id: id)
        let left = try await passkeys(over: phone, syncs: true).passkeys()
        XCTAssertTrue(left.isEmpty)
    }

    /// The AutoFill extension reads what the app saved, newest first, and nothing of a Space the app said is locked.
    func testTheExtensionReadsTheLibraryAsTheAppDoes() async throws {
        let device = Device()
        try await file(
            [
                Old(space: work, username: "a", password: "old", updated: 1),
                Old(space: home, username: "a", password: "new", notes: "n", updated: 5),
                Old(space: gone, username: "b", password: "kept"),
            ], in: device)
        let app = vault(over: device)
        let shown = try await app.descriptors()
        let extensionVault = AutofillVault(store: device, prefix: Self.prefix)
        let choices = try await extensionVault.loginChoices(.password)
        XCTAssertEqual(Set(choices.map(\.id)), Set(shown.map(\.id)))
        let a = try XCTUnwrap(choices.first { $0.user == "a" })
        var filled = try await extensionVault.password(of: a.id)
        XCTAssertEqual(filled.user, "a")
        XCTAssertEqual(filled.password, "new")
        // The system may name a copy a newer one has taken over from since.
        let earlier = try await app.earlier(than: a.id)
        let before = try XCTUnwrap(earlier.first)
        filled = try await extensionVault.password(of: before.descriptor.id)
        XCTAssertEqual(filled.password, "new")

        try await CredentialLockNote(store: device, prefix: Self.prefix).write([home, gone])
        let open = try await extensionVault.loginChoices(.password)
        XCTAssertEqual(open.map(\.user), ["a"])
        filled = try await extensionVault.password(of: before.descriptor.id)
        XCTAssertEqual(filled.password, "old", "What is behind the lock stands for nothing.")
        do {
            _ = try await extensionVault.password(of: try XCTUnwrap(choices.first { $0.user == "b" }).id)
            XCTFail("It is locked.")
        } catch {}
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
        let earlier: [String]
    }

    private func vault(over device: Device, syncs: Bool = false) -> KeychainCredentialVault {
        KeychainCredentialVault(store: device, servicePrefix: Self.prefix, syncs: { syncs })
    }

    private func passkeys(over device: Device, syncs: Bool = false) -> KeychainPasskeyStore {
        KeychainPasskeyStore(store: device, servicePrefix: Self.prefix, locks: { _ in [:] }, syncs: { syncs })
    }

    /// What a launch on `device` finds, once it moved what it could.
    private func logins(of device: Device, syncs: Bool = false) async throws -> [Kept] {
        try await vault(over: device, syncs: syncs).records().map {
            Kept(
                id: $0.credential.descriptor.id,
                secret: "\($0.credential.descriptor.username)/\($0.credential.password)",
                notes: $0.extras.notes.nilIfEmpty, earlier: $0.earlier.map(\.password))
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
