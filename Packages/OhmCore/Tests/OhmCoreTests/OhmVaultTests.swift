import AuthenticationServices
import CryptoKit
import Foundation
import Testing

@testable import OhmCore

@Suite("Ohm Vault: CXF import, origin policy, TOTP, WebAuthn passkeys, and secret redaction")
struct OhmVaultTests {
    // MARK: - 1. Apple Passwords / FIDO CXF Decoding & Deduplication

    @Test(
        "ASExportedCredentialData / ASImportableAccount decodes passwords, TOTP, and passkeys and deduplicates cleanly")
    func cxfDecodingAndDeduplication() throws {
        guard #available(macOS 26.0, iOS 26.0, *) else {
            return
        }

        let passkeyKey = P256.Signing.PrivateKey()
        let passkeyCredID = Data([0xAA, 0xBB, 0xCC, 0xDD, 0x01, 0x02, 0x03, 0x04])
        let userHandle = Data("user-handle-42".utf8)
        let totpSecret = Data("12345678901234567890".utf8)

        let githubItem = ASImportableItem(
            id: Data([1, 2, 3, 4]),
            created: Date(timeIntervalSince1970: 1_700_000_000),
            lastModified: Date(timeIntervalSince1970: 1_700_000_100),
            title: "GitHub",
            scope: ASImportableCredentialScope(urls: [URL(string: "https://github.com/login")!]),
            credentials: [
                .basicAuthentication(
                    ASImportableCredential.BasicAuthentication(
                        userName: ASImportableEditableField(id: nil, fieldType: .string, value: "alice"),
                        password: ASImportableEditableField(
                            id: nil, fieldType: .concealedString, value: "S3cur3-GH-Pass!")
                    )
                ),
                .totp(
                    ASImportableCredential.TOTP(
                        secret: totpSecret,
                        period: 30,
                        digits: 6,
                        userName: "alice",
                        algorithm: .sha1,
                        issuer: "GitHub"
                    )
                ),
                .passkey(
                    ASImportableCredential.Passkey(
                        credentialID: passkeyCredID,
                        relyingPartyIdentifier: "github.com",
                        userName: "alice",
                        userDisplayName: "Alice Dev",
                        userHandle: userHandle,
                        key: passkeyKey.derRepresentation
                    )
                ),
            ]
        )

        let duplicateLoginItem = ASImportableItem(
            id: Data([5, 6, 7, 8]),
            created: Date(timeIntervalSince1970: 1_700_000_000),
            lastModified: Date(timeIntervalSince1970: 1_700_000_000),
            title: "Example",
            scope: ASImportableCredentialScope(urls: [URL(string: "https://example.com")!]),
            credentials: [
                .basicAuthentication(
                    ASImportableCredential.BasicAuthentication(
                        userName: ASImportableEditableField(id: nil, fieldType: .string, value: "bob@example.com"),
                        password: ASImportableEditableField(
                            id: nil, fieldType: .concealedString, value: "existing-secret")
                    )
                )
            ]
        )

        let account = ASImportableAccount(
            id: Data([9, 9]),
            userName: "alice@icloud.com",
            email: "alice@icloud.com",
            fullName: "Alice",
            collections: [],
            items: [githubItem, duplicateLoginItem]
        )

        let exported = ASExportedCredentialData(
            accounts: [account],
            formatVersion: .v1,
            exporterRelyingPartyIdentifier: "apple.com",
            exporterDisplayName: "Apple Passwords",
            timestamp: Date(timeIntervalSince1970: 1_700_001_000)
        )

        // Round-trip through JSON to validate Codable FIDO CXF decoding path.
        let encodedJSON = try JSONEncoder().encode(exported)
        let batch = try OhmVaultCXFImporter.decodeJSON(encodedJSON)

        #expect(batch.exporterDisplayName == "Apple Passwords")
        #expect(batch.logins.count == 2)
        #expect(batch.passkeys.count == 1)

        let importedGH = try #require(batch.logins.first { $0.origin == "https://github.com" })
        #expect(importedGH.username == "alice")
        #expect(importedGH.password == "S3cur3-GH-Pass!")
        #expect(importedGH.totp?.algorithm == .sha1)
        #expect(importedGH.totp?.digits == 6)

        let importedPK = try #require(batch.passkeys.first)
        #expect(importedPK.rpId == "github.com")
        #expect(importedPK.credentialID == passkeyCredID)
        #expect(importedPK.userHandle == userHandle)
        let parsedKey = try OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: importedPK.privateKeyData)
        #expect(parsedKey.publicKey.x963Representation == passkeyKey.publicKey.x963Representation)

        // Deduplicate against an existing vault containing Example (exact duplicate) and a different GitHub password.
        let existingExampleID = UUID()
        let existingGHID = UUID()
        let plan = OhmVaultCXFImporter.plan(
            batch: batch,
            existingLogins: [
                CXFExistingLoginRecord(
                    id: existingExampleID,
                    origin: "https://example.com",
                    username: "bob@example.com",
                    password: "existing-secret"
                ),
                CXFExistingLoginRecord(
                    id: existingGHID,
                    origin: "https://github.com",
                    username: "alice",
                    password: "old-password"
                ),
            ],
            existingPasskeys: []
        )

        #expect(plan.summary.newLogins == 0)
        #expect(plan.summary.updatedLogins == 1)
        #expect(plan.summary.duplicateLogins == 1)
        #expect(plan.summary.totpCount == 1)
        #expect(plan.summary.newPasskeys == 1)
        #expect(plan.summary.duplicatePasskeys == 0)

        // Re-planning with the passkey already present marks it as a duplicate.
        let secondPlan = OhmVaultCXFImporter.plan(
            batch: batch,
            existingLogins: [],
            existingPasskeys: [CXFExistingPasskeyKey(rpId: "github.com", credentialID: passkeyCredID)]
        )
        #expect(secondPlan.summary.newPasskeys == 0)
        #expect(secondPlan.summary.duplicatePasskeys == 1)
    }

    // MARK: - 2. RFC 6238 TOTP Vectors

    @Test("VaultTOTPConfiguration matches RFC 6238 SHA-1, SHA-256, and SHA-512 test vectors")
    func rfc6238Vectors() throws {
        let date = Date(timeIntervalSince1970: 59)

        let sha1 = try VaultTOTPConfiguration(
            secret: Data("12345678901234567890".utf8),
            algorithm: .sha1,
            digits: 8,
            period: 30
        )
        #expect(sha1.generateCode(at: date) == "94287082")

        let sha256 = try VaultTOTPConfiguration(
            secret: Data("12345678901234567890123456789012".utf8),
            algorithm: .sha256,
            digits: 8,
            period: 30
        )
        #expect(sha256.generateCode(at: date) == "46119246")

        let sha512 = try VaultTOTPConfiguration(
            secret: Data("1234567890123456789012345678901234567890123456789012345678901234".utf8),
            algorithm: .sha512,
            digits: 8,
            period: 30
        )
        #expect(sha512.generateCode(at: date) == "90693936")

        // otpauth:// URI round-trip preserves secret, algorithm, digits, and period.
        let uri = sha256.otpauthURI()
        let reparsed = try #require(VaultTOTPConfiguration(otpauthURI: uri))
        #expect(reparsed.generateCode(at: date) == "46119246")
    }

    // MARK: - 3. Strict eTLD+1 / rpId Origin Mismatch Defense

    @Test("VaultOriginMatcher enforces strict eTLD+1 and WebAuthn rpId rules against prompt-injection phishing")
    func originAndRPIDValidation() throws {
        // Valid same-site HTTPS subdomain matches.
        try VaultOriginMatcher.validateOriginMatch(
            tabOrigin: "https://login.github.com/session",
            credentialOrigin: "https://github.com"
        )
        try VaultOriginMatcher.validateRPID("github.com", forTabOrigin: "https://login.github.com")
        try VaultOriginMatcher.validateRPID("localhost", forTabOrigin: "http://localhost:3000/auth")

        // Reject lookalike / subdomain phishing attacks.
        #expect(throws: OhmVaultError.self) {
            try VaultOriginMatcher.validateOriginMatch(
                tabOrigin: "https://github.com.evil.com/login",
                credentialOrigin: "https://github.com"
            )
        }
        #expect(throws: OhmVaultError.self) {
            try VaultOriginMatcher.validateRPID("github.com", forTabOrigin: "https://github.com.evil.com")
        }

        // Reject cross-tenant multi-label public suffix siblings (a.github.io != b.github.io).
        #expect(throws: OhmVaultError.self) {
            try VaultOriginMatcher.validateOriginMatch(
                tabOrigin: "https://attacker.github.io/phish",
                credentialOrigin: "https://victim.github.io"
            )
        }
        #expect(throws: OhmVaultError.self) {
            try VaultOriginMatcher.validateRPID("github.io", forTabOrigin: "https://victim.github.io")
        }
        #expect(throws: OhmVaultError.self) {
            try VaultOriginMatcher.validateRPID("co.uk", forTabOrigin: "https://bank.co.uk")
        }

        // Reject non-HTTPS non-localhost origins.
        #expect(throws: OhmVaultError.insecureOrigin("http://github.com/login")) {
            try VaultOriginMatcher.validateOriginMatch(
                tabOrigin: "http://github.com/login",
                credentialOrigin: "https://github.com"
            )
        }
        #expect(throws: OhmVaultError.insecureOrigin("javascript:alert(1)")) {
            try VaultOriginMatcher.validateRPID("github.com", forTabOrigin: "javascript:alert(1)")
        }
    }

    // MARK: - 4. Virtual Passkey Authenticator: P-256 Verification, signCount, Policies & Private Space Block

    @Test(
        "OhmVirtualPasskeyAuthenticator signs verifiable P-256 assertions, increments signCount, enforces policies, and blocks Private Spaces"
    )
    func webAuthnSigningAndPolicies() async throws {
        let spaceID = UUID()
        let store = InMemoryVaultPasskeyStore()
        let audit = VaultAuditLog()
        let authenticator = OhmVirtualPasskeyAuthenticator(store: store, auditLog: audit)

        let privateKey = P256.Signing.PrivateKey()
        let credID = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80])
        let userHandle = Data("alice-id".utf8)
        let metadata = VaultPasskeyMetadata(
            spaceID: spaceID,
            credentialID: credID,
            rpId: "github.com",
            userHandle: userHandle,
            userName: "alice",
            userDisplayName: "Alice",
            signCount: 5,
            agentPolicy: .whileUnlocked
        )
        let record = VaultPasskeyRecord(metadata: metadata, privateKeyData: privateKey.derRepresentation)
        await store.savePasskey(record, in: spaceID)

        let challenge = Data("random-webauthn-challenge-bytes".utf8)

        // 4a. Private Space is structurally blocked even if policy is whileUnlocked.
        await #expect(throws: OhmVaultError.privateSpaceBlocked) {
            _ = try await authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://github.com/login",
                challenge: challenge,
                context: VirtualAuthenticatorContext(spaceID: spaceID, isPrivateSpace: true)
            )
        }

        // 4b. Cross-origin rpId mismatch is rejected.
        await #expect(throws: OhmVaultError.rpIdMismatch(rpId: "github.com", tabOrigin: "https://evil.example.com")) {
            _ = try await authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://evil.example.com",
                challenge: challenge,
                context: VirtualAuthenticatorContext(spaceID: spaceID)
            )
        }

        // 4c. whileUnlocked rejects when device is locked.
        await #expect(throws: OhmVaultError.deviceLocked) {
            _ = try await authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://github.com",
                challenge: challenge,
                context: VirtualAuthenticatorContext(spaceID: spaceID, isDeviceUnlocked: { false })
            )
        }

        // 4d. whileUnlocked signs silently when unlocked, produces valid P-256 ECDSA signature, and increments signCount.
        let assertion1 = try await authenticator.assert(
            rpId: "github.com",
            tabOrigin: "https://login.github.com/session",
            challenge: challenge,
            context: VirtualAuthenticatorContext(spaceID: spaceID, isDeviceUnlocked: { true })
        )
        #expect(assertion1.signCount == 6)
        #expect(assertion1.credentialID == credID)
        #expect(assertion1.userHandle == userHandle)
        #expect(try OhmVirtualPasskeyAuthenticator.verifyAssertion(assertion1, publicKey: privateKey.publicKey))

        // Second assertion increments signCount again to 7.
        let assertion2 = try await authenticator.assert(
            rpId: "github.com",
            tabOrigin: "https://github.com",
            challenge: challenge,
            context: VirtualAuthenticatorContext(spaceID: spaceID, isDeviceUnlocked: { true })
        )
        #expect(assertion2.signCount == 7)
        #expect(try OhmVirtualPasskeyAuthenticator.verifyAssertion(assertion2, publicKey: privateKey.publicKey))

        // 4e. Policy `.never` denies assertion.
        var neverRecord = try #require(await store.passkeyRecord(id: metadata.id, in: spaceID))
        neverRecord.metadata.agentPolicy = .never
        await store.savePasskey(neverRecord, in: spaceID)
        await #expect(throws: OhmVaultError.deniedByPolicy(.never)) {
            _ = try await authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://github.com",
                challenge: challenge,
                context: VirtualAuthenticatorContext(spaceID: spaceID)
            )
        }

        // 4f. Policy `.ask` requires confirmation: declined throws userDeclined, approved succeeds.
        var askRecord = try #require(await store.passkeyRecord(id: metadata.id, in: spaceID))
        askRecord.metadata.agentPolicy = .ask
        await store.savePasskey(askRecord, in: spaceID)

        await #expect(throws: OhmVaultError.userDeclined) {
            _ = try await authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://github.com",
                challenge: challenge,
                context: VirtualAuthenticatorContext(spaceID: spaceID, requestConfirmation: { _, _ in false })
            )
        }

        let approvedAssertion = try await authenticator.assert(
            rpId: "github.com",
            tabOrigin: "https://github.com",
            challenge: challenge,
            context: VirtualAuthenticatorContext(spaceID: spaceID, requestConfirmation: { _, _ in true })
        )
        #expect(approvedAssertion.signCount == 8)
        #expect(try OhmVirtualPasskeyAuthenticator.verifyAssertion(approvedAssertion, publicKey: privateKey.publicKey))

        // Verify audit entries exist and contain zero private key bytes.
        let entries = await audit.recent(limit: 20)
        #expect(entries.count >= 5)
        let keyB64 = privateKey.derRepresentation.base64EncodedString()
        for entry in entries {
            #expect(!(entry.detail ?? "").contains(keyB64))
        }
    }

    @Test(
        "authorizePasskey + pre-authorized assert increments signCount once, prompts once for .ask, and blocks locked Spaces"
    )
    func preAuthorizedPasskeySinglePromptAndLockedSpaceBlock() async throws {
        let spaceID = UUID()
        let store = InMemoryVaultPasskeyStore()
        let audit = VaultAuditLog()
        let authenticator = OhmVirtualPasskeyAuthenticator(store: store, auditLog: audit)

        let privateKey = P256.Signing.PrivateKey()
        let credID = Data([0x99, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22])
        let metadata = VaultPasskeyMetadata(
            spaceID: spaceID,
            credentialID: credID,
            rpId: "github.com",
            userHandle: Data("alice-id".utf8),
            userName: "alice",
            userDisplayName: "Alice",
            signCount: 10,
            agentPolicy: .ask
        )
        await store.savePasskey(
            VaultPasskeyRecord(metadata: metadata, privateKeyData: privateKey.derRepresentation),
            in: spaceID
        )

        actor PromptCounter {
            var count = 0
            func increment() { count += 1 }
        }
        let prompts = PromptCounter()

        // Locked Space is rejected before prompting or incrementing signCount.
        await #expect(throws: OhmVaultError.lockedSpaceBlocked) {
            _ = try await authenticator.authorizePasskey(
                rpId: "github.com",
                tabOrigin: "https://github.com/login",
                recordID: metadata.id,
                context: VirtualAuthenticatorContext(
                    spaceID: spaceID,
                    isSpaceLocked: true,
                    requestConfirmation: { _, _ in
                        await prompts.increment()
                        return true
                    }
                )
            )
        }
        #expect(await prompts.count == 0)

        // authorizePasskey prompts once for `.ask` and does NOT burn a signCount.
        let authorized = try await authenticator.authorizePasskey(
            rpId: "github.com",
            tabOrigin: "https://github.com/login",
            recordID: metadata.id,
            context: VirtualAuthenticatorContext(
                spaceID: spaceID,
                requestConfirmation: { _, _ in
                    await prompts.increment()
                    return true
                }
            )
        )
        #expect(authorized.signCount == 10)
        #expect(await prompts.count == 1)

        // Follow-up pre-authorized assertion signs the real challenge, increments signCount ONCE (10 -> 11),
        // and does NOT trigger a second confirmation prompt.
        let realChallenge = Data("real-page-challenge-xyz".utf8)
        let assertion = try await authenticator.assert(
            rpId: "github.com",
            tabOrigin: "https://github.com/login",
            challenge: realChallenge,
            preferredRecordID: metadata.id,
            preAuthorized: true,
            context: VirtualAuthenticatorContext(
                spaceID: spaceID,
                requestConfirmation: { _, _ in
                    await prompts.increment()
                    return true
                }
            )
        )
        #expect(assertion.signCount == 11)
        #expect(await prompts.count == 1)
        #expect(try OhmVirtualPasskeyAuthenticator.verifyAssertion(assertion, publicKey: privateKey.publicKey))

        // Locked Space is STILL blocked even if preAuthorized is true.
        await #expect(throws: OhmVaultError.lockedSpaceBlocked) {
            _ = try await authenticator.assert(
                rpId: "github.com",
                tabOrigin: "https://github.com/login",
                challenge: realChallenge,
                preferredRecordID: metadata.id,
                preAuthorized: true,
                context: VirtualAuthenticatorContext(spaceID: spaceID, isSpaceLocked: true)
            )
        }
    }

    // MARK: - 5. SecretRedactor Vault Extensions

    @Test("SecretRedactor redacts otpauth URIs and known freshly vault-filled secrets")
    func secretRedactorVaultSecrets() {
        let otpURI = "otpauth://totp/GitHub:alice?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"
        #expect(SecretRedactor.redact("Scan \(otpURI) now") == "Scan [REDACTED] now")

        let secret = "My-Vault-Filled-Pass#99"
        let leaked =
            "DOM read returned \(secret) and url=\(secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)"
        let scrubbed = SecretRedactor.redact(leaked, knownSecrets: [secret, "482910"])
        #expect(!scrubbed.contains(secret))
        #expect(scrubbed.contains("[REDACTED]"))
    }
}
