import Foundation
import XCTest

@testable import Ohm

@MainActor
final class BrowserCredentialTests: XCTestCase {
    func testCredentialOriginKeepsSchemeAndNondefaultPortInsideTheBoundary() throws {
        let secure = try XCTUnwrap(
            CredentialOrigin(url: try XCTUnwrap(URL(string: "https://example.com/login")))
        )
        let insecure = try XCTUnwrap(
            CredentialOrigin(url: try XCTUnwrap(URL(string: "http://example.com/login")))
        )
        let alternatePort = try XCTUnwrap(
            CredentialOrigin(url: try XCTUnwrap(URL(string: "https://example.com:8443/login")))
        )
        let ipv6 = try XCTUnwrap(
            CredentialOrigin(url: try XCTUnwrap(URL(string: "https://[::1]:8443/login")))
        )

        XCTAssertNotEqual(secure, insecure)
        XCTAssertNotEqual(secure, alternatePort)
        XCTAssertEqual(alternatePort.description, "https://example.com:8443")
        XCTAssertEqual(ipv6.description, "https://[::1]:8443")
        XCTAssertTrue(secure.isSecure)
        XCTAssertFalse(insecure.isSecure)
        XCTAssertNil(CredentialOrigin(url: try XCTUnwrap(URL(string: "ftp://example.com/file"))))
    }

    func testCredentialOriginRejectsPercentEscapedHostsInsteadOfDecodingThemTwice() throws {
        XCTAssertNil(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://a%40b.com/login"))))
        XCTAssertNil(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://a%2Fb.com/login"))))
        XCTAssertNil(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://[fe80::1%25en0]/login"))))
        XCTAssertNil(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://%3A%3A1/login"))))
        // A host an authentication challenge or a stored password names is not
        // parsed into another one.
        XCTAssertNil(CredentialOrigin(securityProtocol: "https", host: "a@b.com", port: 443))
        XCTAssertNil(CredentialOrigin(securityProtocol: "https", host: "a/b.com", port: 443))
        XCTAssertNil(CredentialOrigin(securityProtocol: "https", host: "b.com#a", port: 443))
        XCTAssertNil(CredentialOrigin(securityProtocol: "https", host: "fe80::1%en0", port: 443))
        XCTAssertEqual(
            CredentialOrigin(securityProtocol: "https", host: "2001:db8::1", port: 8443)?.host, "2001:db8::1")
    }

    func testLegacyCredentialDescriptorDecodesAsAWebFormCredential() throws {
        let spaceID = UUID()
        let origin = try XCTUnwrap(
            CredentialOrigin(url: try XCTUnwrap(URL(string: "https://example.com")))
        )
        let descriptor = CredentialDescriptor(
            spaceID: spaceID,
            origin: origin,
            username: "legacy",
            createdAt: Date(timeIntervalSince1970: 1_000)
        )
        let encoded = try JSONEncoder().encode(descriptor)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "scope")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(CredentialDescriptor.self, from: legacyData)

        XCTAssertEqual(decoded.scope, .webForm)
    }

    func testDisabledSpaceDoesNotOfferOrSaveOhmCredentials() async throws {
        var seed = SessionState.Seed.preview
        let space = try XCTUnwrap(seed.spaces.first)
        seed.spaces[0].settings.credentialPreferences = CredentialPreferences(
            isEnabled: false, syncsOhmPasswordsWithICloud: true, alsoOffersSaveToSystemPasswords: false,
            neverSavedSites: [])
        let vault = KeychainCredentialVault.inMemory()
        let store = BrowserStore(
            seed: seed,
            credentialVault: vault
        )
        let origin = try XCTUnwrap(
            CredentialOrigin(
                url: try XCTUnwrap(
                    URL(string: "https://accounts.ohm.test/login")
                )
            )
        )
        let stored = makeCredential(
            spaceID: space.id,
            origin: origin,
            username: "saved-user",
            password: "saved-secret"
        )
        try await vault.save(stored)

        let suggestions = try await store.credentialSuggestions(
            for: try XCTUnwrap(URL(string: origin.description)),
            in: space.id
        )
        XCTAssertTrue(suggestions.isEmpty)

        let protectionSpace = BrowserHTTPAuthenticationProtectionSpace(
            origin: origin,
            credentialScope: .httpBasic(realm: "Members")
        )
        let reusedHTTPAuthentication =
            try await store
            .httpAuthenticationCredential(
                for: protectionSpace,
                in: space.id
            )
        XCTAssertNil(
            reusedHTTPAuthentication
        )

        let candidate = BrowserCredentialSaveCandidate(
            id: UUID(),
            origin: origin,
            topLevelOrigin: origin,
            username: "new-user",
            password: "new-secret",
            passwordKind: .current,
            isCrossOriginFrame: false,
            submittedAt: .now
        )
        do {
            _ = try await store.credentialSavePlan(
                for: candidate,
                in: space.id
            )
            XCTFail("A disabled manager must reject a stale save prompt")
        } catch {
            XCTAssertEqual(
                error as? CredentialVaultError,
                .credentialManagerDisabled
            )
        }
    }

    func testKeychainVaultKeepsOneLibraryAndListsWithoutReadingSecrets() async throws {
        let work = UUID()
        let personal = UUID()
        let origin = try XCTUnwrap(
            CredentialOrigin(url: try XCTUnwrap(URL(string: "https://example.com")))
        )
        let itemStore = WatchedKeychain()
        let vault = KeychainCredentialVault(store: itemStore, servicePrefix: "test.ohm", syncs: { true })
        let workCredential = makeCredential(
            spaceID: work,
            origin: origin,
            username: "person",
            password: "work-secret",
            isSynchronizable: true
        )
        let personalCredential = makeCredential(
            spaceID: personal,
            origin: origin,
            username: "person",
            password: "personal-secret"
        )

        try await vault.save(workCredential)
        try await vault.save(personalCredential)
        _ = try await vault.descriptors(matching: origin)
        _ = try await vault.credential(id: workCredential.descriptor.id)

        let service = CredentialKeychainNamespace.service(prefix: "test.ohm")
        let requests = await itemStore.requests

        XCTAssertEqual(requests.count { $0 == .init(call: .upsert, service: service) }, 2)
        XCTAssertTrue(requests.contains(.init(call: .descriptorItems, service: service)))
        XCTAssertFalse(
            requests.contains(.init(call: .items, service: service)),
            "Listing password metadata must not read every Keychain secret."
        )
        XCTAssertTrue(
            requests.contains(
                .init(
                    call: .item, service: service,
                    account: workCredential.descriptor.id.uuidString.lowercased()
                )
            )
        )
        XCTAssertFalse(
            requests.contains { request in
                request.service == CredentialKeychainNamespace.productionPrefix
            })

        let storedWorkItemResult = await itemStore.items(
            account: workCredential.descriptor.id.uuidString.lowercased(), in: service
        ).first
        let storedWorkItem = try XCTUnwrap(storedWorkItemResult)
        XCTAssertTrue(storedWorkItem.isSynchronizable)
        XCTAssertEqual(String(data: storedWorkItem.secret, encoding: .utf8), "work-secret")
        XCTAssertFalse(
            String(data: storedWorkItem.metadata, encoding: .utf8)?.contains("work-secret") == true
        )
    }

    func testEverySpaceIsOfferedEveryLoginForTheSite() async throws {
        let vault = KeychainCredentialVault.inMemory()
        let store = BrowserStore(
            seed: .preview,
            credentialVault: vault
        )
        let spaces = store.spaceModels
        let work = try XCTUnwrap(spaces.first)
        let personal = try XCTUnwrap(spaces.dropFirst().first)
        let url = try XCTUnwrap(URL(string: "https://accounts.example.com/sign-in"))

        let workDescriptor = try await store.saveCredential(
            username: "same-user", password: "work-secret", for: url, in: work.id)
        let personalDescriptor = try await store.saveCredential(
            username: "same-user", password: "personal-secret", for: url, in: personal.id)

        for space in [work.id, personal.id] {
            let suggested = try await store.credentialSuggestions(for: url, in: space)
            XCTAssertEqual(suggested.map(\.id), [personalDescriptor.id], "One account, whose newest password stands.")
        }
        let credential = try await store.credentialVault.credential(id: workDescriptor.id)
        XCTAssertEqual(credential?.password, "work-secret")
    }

    func testBrowserStoreDoesNotSuggestOrSavePasswordsOnHTTP() async throws {
        let store = BrowserStore(
            seed: .preview,
            credentialVault: KeychainCredentialVault.inMemory()
        )
        let insecureURL = try XCTUnwrap(URL(string: "http://example.com/login"))

        let spaceID = try XCTUnwrap(store.selectedSpaceID)
        let insecureSuggestions = try await store.credentialSuggestions(for: insecureURL, in: spaceID)
        XCTAssertEqual(insecureSuggestions, [])
        do {
            _ = try await store.saveCredential(
                username: "person",
                password: "secret",
                for: insecureURL,
                in: spaceID
            )
            XCTFail("Expected insecure password storage to be rejected")
        } catch {
            XCTAssertEqual(error as? CredentialVaultError, .insecureOrigin)
        }
    }

    /// The second save waits for the first, so it finds the login to update.
    func testTwoSavesAtOnceForANewAccountKeepOneLogin() async throws {
        let store = BrowserStore(seed: .preview, credentialVault: KeychainCredentialVault.inMemory())
        let spaceID = try XCTUnwrap(store.selectedSpaceID)
        let origin = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://accounts.ohm.test"))))
        func save(_ password: String) async throws {
            try await store.commitCredentialSave(
                BrowserCredentialSaveCandidate(
                    id: UUID(), origin: origin, topLevelOrigin: origin, username: "new", password: password,
                    passwordKind: .current, isCrossOriginFrame: false, submittedAt: .now), in: spaceID)
        }

        async let first: Void = save("first")
        async let second: Void = save("second")
        _ = try await (first, second)

        let kept = try await store.credentialVault.records()
        XCTAssertEqual(kept.count, 1)
    }

    private func makeCredential(
        spaceID: UUID,
        origin: CredentialOrigin,
        username: String,
        password: String,
        isSynchronizable: Bool = false
    ) -> BrowserCredential {
        BrowserCredential(
            descriptor: CredentialDescriptor(
                spaceID: spaceID,
                origin: origin,
                username: username,
                createdAt: Date(timeIntervalSince1970: 1_000),
                isSynchronizable: isSynchronizable
            ),
            password: password
        )
    }
}
