import AuthenticationServices
import CryptoKit
import Foundation
import Testing

@testable import OhmCore

/// The rules an import and an export keep: every incoming item has one outcome, no stored password or
/// code is replaced, importing again adds nothing, and what goes out comes back the same.
@Suite("Credential exchange: planning, accounting, and round trips")
struct CXFExchangeTests {
    private static let limits = CXFVaultLimits(maximumOrigins: 4, maximumNotesLength: 40) { $0 }

    /// The vault after a plan, applied step by step as the app does.
    private struct Vault {
        var logins: [UUID: CXFStoredLogin] = [:]
        var order: [UUID] = []
        var passkeys: Set<CXFExistingPasskeyKey> = []

        mutating func apply(_ item: CXFImportPlan.Item) throws {
            for step in item.steps {
                switch step {
                case .addLogin(let id, let login):
                    if logins.updateValue(CXFStoredLogin(id: id, login), forKey: id) == nil { order.append(id) }
                case .updateLogin(let id, let login):
                    logins[id] = try #require(logins[id]?.adding(login, limits: CXFExchangeTests.limits))
                case .addPasskey(_, let passkey):
                    passkeys.insert(.init(rpId: passkey.rpId, credentialID: passkey.credentialID))
                }
            }
        }

        func plan(_ batch: CXFImportBatch) -> CXFImportPlan {
            CXFImportPlan(
                batch: batch, existingLogins: order.compactMap { logins[$0] }, existingPasskeys: passkeys,
                limits: CXFExchangeTests.limits)
        }
    }

    private static func login(
        _ site: String, _ username: String, _ password: String?, sites: [String] = [], code: UInt8? = nil,
        notes: String? = nil
    ) throws -> CXFImportedItem {
        CXFImportedItem(
            title: site,
            logins: [
                CXFImportedLogin(
                    title: site, origins: ([site] + sites).map { "https://\($0)" },
                    username: username, password: password,
                    totp: try code.map { try VaultTOTPConfiguration(secret: Data(repeating: $0, count: 20)) },
                    notes: notes)
            ])
    }

    @Test("Two passwords for one account are both kept, and importing again adds nothing")
    func keepsBothPasswordsAndIsIdempotent() throws {
        let batch = CXFImportBatch(
            exporterDisplayName: "Passwords",
            items: [
                try Self.login("a.example", "alice", "first"),
                try Self.login("a.example", "alice", "second", sites: ["b.example"]),
                try Self.login("a.example", "alice", "first", sites: ["c.example"], notes: "pin"),
                try Self.login("a.example", "alice", nil, code: 1),
                try Self.login("a.example", "alice", nil, code: 2),
                CXFImportedItem(title: "Home", omissions: [.wifiNetwork]),
            ])
        var vault = Vault()
        let plan = vault.plan(batch)
        #expect(plan.report.keptBoth == 1)
        for item in plan.items { try vault.apply(item) }

        #expect(vault.logins.values.map(\.password).sorted() == ["first", "second"])
        #expect(vault.logins.values.allSatisfy { $0.codeLink != nil })
        #expect(
            Set(vault.logins.values.flatMap(\.origins))
                == ["https://a.example", "https://b.example", "https://c.example"])

        let again = vault.plan(batch).report
        #expect(again.alreadyHere == 5)
        #expect(again.notImported == 1)
        #expect(again.added + again.updated == 0)
    }

    @Test("A stored password that differs stays as it is beside the incoming one")
    func neverReplacesAStoredPassword() throws {
        var vault = Vault()
        for item in vault.plan(
            .init(exporterDisplayName: "", items: [try Self.login("a.example", "alice", "stored")])
        ).items { try vault.apply(item) }
        let batch = CXFImportBatch(
            exporterDisplayName: "", items: [try Self.login("a.example", "alice", "incoming")])
        for item in vault.plan(batch).items { try vault.apply(item) }
        #expect(Set(vault.logins.values.map(\.password)) == ["stored", "incoming"])
    }

    @Test("What an earlier import left out is filled in without a second login")
    func recoversWhatWasDropped() throws {
        var vault = Vault()
        for item in vault.plan(
            .init(exporterDisplayName: "", items: [try Self.login("a.example", "alice", "p")])
        ).items { try vault.apply(item) }
        let plan = vault.plan(
            .init(
                exporterDisplayName: "",
                items: [try Self.login("a.example", "alice", "p", sites: ["b.example"], code: 1, notes: "pin")]))
        #expect(plan.report.updated == 1)
        for item in plan.items { try vault.apply(item) }
        let login = try #require(vault.logins.values.first)
        #expect(vault.logins.count == 1)
        #expect(login.origins == ["https://a.example", "https://b.example"])
        #expect(login.notes == "pin")
        #expect(login.codeLink != nil)
    }

    /// A small random world, so passwords, codes, sites and empty fields meet in every order.
    @Test("Accounting, preservation and idempotence hold for random batches", arguments: 0..<300)
    func randomBatches(seed: Int) throws {
        var random = SplitMix(state: UInt64(seed))
        func pick<Value>(_ values: [Value]) -> Value { values[Int(random.next() % UInt64(values.count))] }
        let sites = ["a.example", "b.example", "c.example", "d.example", "e.example", "f.example"]
        func item() throws -> CXFImportedItem {
            switch random.next() % 8 {
            case 0: return CXFImportedItem(title: "x", omissions: [pick([.wifiNetwork, .noWebsite, .noteOnly])])
            case 1:
                return CXFImportedItem(
                    title: "k",
                    passkeys: [
                        CXFImportedPasskey(
                            credentialID: Data([pick([1, 2, 3])]), rpId: pick(sites), userName: "", userDisplayName: "",
                            userHandle: Data(), privateKeyData: Data())
                    ])
            default:
                let code: UInt8? = pick([nil, nil, 1, 2])
                return try Self.login(
                    pick(sites), pick(["", "u"]), code == nil ? pick(["p", "q"]) : pick([nil, "p", "q"]),
                    sites: pick([[], [pick(sites)], [pick(sites), pick(sites)]]), code: code,
                    notes: pick([nil, "n", "a longer note than n"]))
            }
        }

        var vault = Vault()
        var secrets: Set<String> = []
        for _ in 0..<3 {
            let batch = CXFImportBatch(exporterDisplayName: "", items: try (0..<12).map { _ in try item() })
            let plan = vault.plan(batch)
            #expect(plan.items.count == batch.items.count)
            #expect(plan.report.recorded == batch.items.count)
            #expect(plan.report.reasons.map(\.count).reduce(0, +) == plan.report.notImported)

            // Stopping anywhere keeps what was applied, and planning the rest again finishes the job.
            let stop = Int(random.next() % UInt64(batch.items.count + 1))
            for item in plan.items.prefix(stop) { try vault.apply(item) }
            let rest = CXFImportBatch(exporterDisplayName: "", items: Array(batch.items.dropFirst(stop)))
            for item in vault.plan(rest).items { try vault.apply(item) }

            for login in batch.items.flatMap(\.logins) {
                secrets.insert(
                    "\(login.origins[0])|\(login.username)|\(login.password ?? "")|\(login.totp?.secret.first ?? 0)")
                #expect(vault.logins.values.contains { $0.adding(login, limits: Self.limits) == $0 })
            }
            let again = vault.plan(batch).report
            #expect(again.added == 0)
            #expect(again.updated == 0)
        }
        // Everything ever imported is still there after later imports.
        for secret in secrets {
            let parts = secret.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            #expect(
                vault.logins.values.contains {
                    $0.origins.contains(parts[0]) && $0.username == parts[1]
                        && (parts[2].isEmpty || $0.password == parts[2])
                        && (parts[3] == "0"
                            || $0.codeLink.flatMap(VaultTOTPConfiguration.init(otpauthURI:))?.secret.first
                                == UInt8(parts[3]))
                })
        }
    }

    @Test("Every kind of incoming item decodes to one entry that says what can't be kept")
    func decodesEveryKind() throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        func item(_ title: String, _ urls: [String], _ credentials: [ASImportableCredential]) -> ASImportableItem {
            ASImportableItem(
                id: Data(title.utf8), created: .now, lastModified: .now, title: title,
                scope: .init(urls: urls.compactMap(URL.init(string:))), credentials: credentials)
        }
        func password(_ username: String, _ value: String) -> ASImportableCredential {
            .basicAuthentication(
                .init(
                    userName: .init(id: nil, fieldType: .string, value: username),
                    password: .init(id: nil, fieldType: .concealedString, value: value)))
        }
        func passkey(_ key: Data) -> ASImportableCredential {
            .passkey(
                .init(
                    credentialID: Data([1]), relyingPartyIdentifier: "a.example", userName: "u", userDisplayName: "u",
                    userHandle: Data([1]), key: key))
        }
        let note = ASImportableCredential.note(.init(content: .init(id: nil, fieldType: .string, value: "n")))
        let exported = ASExportedCredentialData(
            accounts: [
                .init(
                    id: Data([1]), userName: "", email: "", collections: [],
                    items: [
                        item("Wi-Fi", [], [.wifi(.init(ssid: nil, networkSecurityType: nil, passphrase: nil))]),
                        item("No site", [], [password("u", "p")]),
                        item("Username only", ["https://a.example"], [password("u", "")]),
                        item("Note", [], [note]),
                        item("P-384", ["https://a.example"], [passkey(P384.Signing.PrivateKey().derRepresentation)]),
                        item(
                            "Bare host", ["a.example", "http://b.example/x", "https://c.example:444"],
                            [
                                password("u", "p"), note,
                            ]),
                        item("Two", ["https://a.example"], [password("u", "p"), password("v", "q")]),
                        item(
                            "Both", ["https://a.example"],
                            [password("u", "p"), passkey(P256.Signing.PrivateKey().derRepresentation)]),
                    ])
            ], formatVersion: .v1, exporterRelyingPartyIdentifier: "", exporterDisplayName: "", timestamp: .now)

        let items = OhmVaultCXFImporter.decode(exported).items
        #expect(items.count == 8)
        #expect(
            items.prefix(5).map(\.omissions) == [
                [.wifiNetwork], [.noWebsite], [.noPassword], [.noteOnly], [.unsupportedPasskey],
            ])
        #expect(items[5].logins.first?.origins == ["https://a.example", "https://c.example:444", "http://b.example"])
        #expect(items[5].logins.first?.notes == "n")
        #expect(items[6].logins.map(\.password) == ["p", "q"])
        #expect(items[7].logins.count == 1 && items[7].passkeys.count == 1 && items[7].omissions.isEmpty)
        #expect(items.allSatisfy { !"\($0)".contains($0.title) })
    }

    @Test("An export carries passwords, sites, notes, codes and passkey keys back unchanged")
    func exportRoundTrips() throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let code = try VaultTOTPConfiguration(
            secret: Data(repeating: 7, count: 20), algorithm: .sha256, digits: 8, period: 60, issuer: "A",
            accountName: "u")
        let login = CXFExportedLogin(
            id: UUID(), title: "A", origins: ["https://a.example", "https://b.example:444"], username: "u",
            password: "pä\"ss\\word", codeLink: code.otpauthURI(), notes: "line\nline",
            createdAt: Date(timeIntervalSince1970: 1_000), lastModifiedAt: Date(timeIntervalSince1970: 2_000))
        let key = P256.Signing.PrivateKey()
        func passkey(_ data: Data, prf: Bool = false) -> VaultPasskeyRecord {
            VaultPasskeyRecord(
                metadata: VaultPasskeyMetadata(
                    spaceID: UUID(), credentialID: Data([1, 2, 3]), rpId: "a.example", userHandle: Data([4, 5]),
                    userName: "u", userDisplayName: "User", signCount: 9, hasHMACSecretExtension: prf),
                privateKeyData: data)
        }
        let batch = CXFExportBatch(
            accountID: UUID(), accountName: "Personal", logins: [login],
            passkeys: [passkey(key.rawRepresentation, prf: true), passkey(Data([0]))])
        #expect(batch.report.passwords == 1)
        #expect(batch.report.codes == 1)
        #expect(batch.report.passkeys == 1)
        #expect(batch.report.leftOut.map(\.omission) == [.passkeyData, .unsupportedPasskey])

        let encoded = batch.encoded(as: .v1, exporterDisplayName: "Ohm")
        let items = try OhmVaultCXFImporter.decodeJSON(JSONEncoder().encode(encoded)).items
        let returned = try #require(items.first?.logins.first)
        #expect(returned.origins == login.origins)
        #expect(returned.username == login.username)
        #expect(returned.password == login.password)
        #expect(returned.totp?.otpauthURI() == login.codeLink)
        #expect(returned.notes == login.notes)
        #expect(returned.createdAt == login.createdAt)
        #expect(returned.lastModifiedAt == login.lastModifiedAt)
        let returnedPasskey = try #require(items.last?.passkeys.first)
        #expect(returnedPasskey.credentialID == Data([1, 2, 3]))
        #expect(returnedPasskey.userHandle == Data([4, 5]))
        #expect(returnedPasskey.privateKeyData == key.derRepresentation)
        // PKCS#8 is what the format asks for: a version, then the elliptic curve algorithm.
        #expect(
            returnedPasskey.privateKeyData.range(of: Data([0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]))
                != nil)
    }
}

private struct SplitMix {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
