import CryptoKit
import Foundation
import Security

// MARK: - Types

/// Storage abstraction for Ohm Vault passkeys (implemented by Keychain in production and in-memory for tests).
public protocol VaultPasskeyStoring: Sendable {
    func passkeys(in spaceID: UUID) async throws -> [VaultPasskeyMetadata]
    func passkeys(matchingRPID rpId: String, in spaceID: UUID) async throws -> [VaultPasskeyMetadata]
    func passkeyRecord(id: UUID, in spaceID: UUID) async throws -> VaultPasskeyRecord?
    func savePasskey(_ record: VaultPasskeyRecord, in spaceID: UUID) async throws
    func deletePasskey(id: UUID, in spaceID: UUID) async throws
    func copyAll(from source: UUID, to destination: UUID) async throws
    func deleteAll(in spaceID: UUID) async throws
}

extension VaultPasskeyStoring {
    public func copyAll(from source: UUID, to destination: UUID) async throws {
        guard source != destination else { return }
        let sourceMetadata = try await passkeys(in: source)
        guard !sourceMetadata.isEmpty else { return }
        let destinationMetadata = try await passkeys(in: destination)
        var existingKeys = Set(
            destinationMetadata.map {
                PasskeyDeduplicationKey(rpId: $0.rpId, credentialID: $0.credentialID)
            }
        )
        var existingIDs = Set(destinationMetadata.map(\.id))
        for metadata in sourceMetadata {
            let key = PasskeyDeduplicationKey(rpId: metadata.rpId, credentialID: metadata.credentialID)
            guard existingKeys.insert(key).inserted,
                let record = try await passkeyRecord(id: metadata.id, in: source)
            else { continue }
            let copiedID = existingIDs.insert(record.metadata.id).inserted ? record.metadata.id : UUID()
            existingIDs.insert(copiedID)
            let copied = VaultPasskeyRecord(
                metadata: VaultPasskeyMetadata(
                    id: copiedID,
                    spaceID: destination,
                    credentialID: record.metadata.credentialID,
                    rpId: record.metadata.rpId,
                    userHandle: record.metadata.userHandle,
                    userName: record.metadata.userName,
                    userDisplayName: record.metadata.userDisplayName,
                    signCount: record.metadata.signCount,
                    createdAt: record.metadata.createdAt,
                    lastUsedAt: record.metadata.lastUsedAt,
                    agentPolicy: record.metadata.agentPolicy,
                    hasHMACSecretExtension: record.metadata.hasHMACSecretExtension,
                    hasLargeBlobExtension: record.metadata.hasLargeBlobExtension
                ),
                privateKeyData: record.privateKeyData
            )
            try await savePasskey(copied, in: destination)
        }
    }

    public func deleteAll(in spaceID: UUID) async throws {
        for metadata in try await passkeys(in: spaceID) {
            try await deletePasskey(id: metadata.id, in: spaceID)
        }
    }
}

private struct PasskeyDeduplicationKey: Hashable {
    let rpId: String
    let credentialID: Data
}

/// WebAuthn assertion response produced by `OhmVirtualPasskeyAuthenticator`.
public struct WebAuthnAssertionResponse: Equatable, Sendable {
    public let credentialID: Data
    public let authenticatorData: Data
    public let clientDataJSON: Data
    public let signature: Data
    public let userHandle: Data
    public let signCount: UInt32

    public var credentialIDBase64URL: String { VaultBase64URL.encode(credentialID) }
    public var authenticatorDataBase64URL: String { VaultBase64URL.encode(authenticatorData) }
    public var clientDataJSONBase64URL: String { VaultBase64URL.encode(clientDataJSON) }
    public var signatureBase64URL: String { VaultBase64URL.encode(signature) }
    public var userHandleBase64URL: String { VaultBase64URL.encode(userHandle) }
}

/// WebAuthn attestation response produced when creating a new Ohm Vault passkey.
public struct WebAuthnAttestationResponse: Equatable, Sendable {
    public let recordID: UUID
    public let credentialID: Data
    public let attestationObject: Data
    public let authenticatorData: Data
    public let clientDataJSON: Data
    public let publicKeySPKI: Data

    public var credentialIDBase64URL: String { VaultBase64URL.encode(credentialID) }
    public var attestationObjectBase64URL: String { VaultBase64URL.encode(attestationObject) }
    public var clientDataJSONBase64URL: String { VaultBase64URL.encode(clientDataJSON) }
}

/// Runtime context supplied for each WebAuthn request so policy and environment checks stay pure and testable.
public struct VirtualAuthenticatorContext: Sendable {
    public let spaceID: UUID
    public let isPrivateSpace: Bool
    public let isSpaceLocked: Bool
    public let spaceDefaultPolicy: VaultAgentPolicy
    public let policyOverride: (@Sendable (UUID) -> VaultAgentPolicy?)?
    public let actor: String
    public let isAgentInitiated: Bool
    public let isDeviceUnlocked: @Sendable () -> Bool
    public let isSpaceLockedCheck: (@Sendable () async -> Bool)?
    public let requestConfirmation: @Sendable (_ rpId: String, _ userName: String) async -> Bool

    public init(
        spaceID: UUID,
        isPrivateSpace: Bool = false,
        isSpaceLocked: Bool = false,
        spaceDefaultPolicy: VaultAgentPolicy = .never,
        policyOverride: (@Sendable (UUID) -> VaultAgentPolicy?)? = nil,
        actor: String = "agent",
        isAgentInitiated: Bool = false,
        isDeviceUnlocked: @escaping @Sendable () -> Bool = { true },
        isSpaceLockedCheck: (@Sendable () async -> Bool)? = nil,
        requestConfirmation: @escaping @Sendable (_ rpId: String, _ userName: String) async -> Bool = { _, _ in false }
    ) {
        self.spaceID = spaceID
        self.isPrivateSpace = isPrivateSpace
        self.isSpaceLocked = isSpaceLocked
        self.spaceDefaultPolicy = spaceDefaultPolicy
        self.policyOverride = policyOverride
        self.actor = actor
        self.isAgentInitiated = isAgentInitiated
        self.isDeviceUnlocked = isDeviceUnlocked
        self.isSpaceLockedCheck = isSpaceLockedCheck
        self.requestConfirmation = requestConfirmation
    }
}

private actor PasskeyAssertionSerializer {
    private var busyKeys: Set<UUID> = []
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    func acquire(_ key: UUID) async {
        if busyKeys.insert(key).inserted {
            return
        }
        await withCheckedContinuation { continuation in
            waiters[key, default: []].append(continuation)
        }
    }

    func release(_ key: UUID) {
        if var queue = waiters[key], !queue.isEmpty {
            let next = queue.removeFirst()
            if queue.isEmpty {
                waiters.removeValue(forKey: key)
            } else {
                waiters[key] = queue
            }
            next.resume()
        } else {
            busyKeys.remove(key)
        }
    }
}

// MARK: - Virtual Authenticator

/// Local FIDO2 / WebAuthn P-256 virtual authenticator backed by Ohm Vault.
/// Strictly binds every creation and assertion to the active tab's verified `origin` and `rpId`,
/// blocks Private Spaces, enforces `VaultAgentPolicy`, increments `signCount`, and logs every use
/// to `VaultAuditLog` without ever exposing private key bytes.
public struct OhmVirtualPasskeyAuthenticator: Sendable {
    // MARK: - Static Variables

    private static let signCountSerializer = PasskeyAssertionSerializer()

    // MARK: - Variables

    public let store: any VaultPasskeyStoring
    public let auditLog: VaultAuditLog?

    // MARK: - Initializers

    public init(store: any VaultPasskeyStoring, auditLog: VaultAuditLog? = nil) {
        self.store = store
        self.auditLog = auditLog
    }

    // MARK: - Actions - Assertions

    /// Validates origin/`rpId`, key integrity, and policy for a specific passkey without signing
    /// a dummy challenge or incrementing `signCount`. Used by `vault_passkey` to pre-authorize an
    /// upcoming page `navigator.credentials.get` request so `.ask` prompts only once.
    public func authorizePasskey(
        rpId: String,
        tabOrigin: String,
        recordID: UUID,
        context: VirtualAuthenticatorContext
    ) async throws -> VaultPasskeyMetadata {
        guard !context.isPrivateSpace else {
            throw OhmVaultError.privateSpaceBlocked
        }
        guard !context.isSpaceLocked else {
            await recordAudit(
                context: context, origin: tabOrigin, rpId: rpId, credentialID: recordID,
                action: .signPasskey, outcome: .denied, detail: "Locked Space blocked")
            throw OhmVaultError.lockedSpaceBlocked
        }

        do {
            try VaultOriginMatcher.validateRPID(rpId, forTabOrigin: tabOrigin)
        } catch {
            await recordAudit(
                context: context, origin: tabOrigin, rpId: rpId, credentialID: recordID,
                action: .signPasskey, outcome: .denied, detail: error.localizedDescription)
            throw error
        }

        guard let record = try await store.passkeyRecord(id: recordID, in: context.spaceID),
            record.metadata.rpId == rpId.lowercased()
        else {
            throw OhmVaultError.credentialNotFound(recordID)
        }

        // Verify the private key is parseable before prompting or arming.
        _ = try Self.importP256PrivateKey(from: record.privateKeyData)

        let effectivePolicy =
            context.policyOverride?(record.metadata.id) ?? record.metadata.agentPolicy ?? context.spaceDefaultPolicy
        do {
            _ = try await enforcePolicy(
                effectivePolicy,
                rpId: rpId,
                userName: record.metadata.userName,
                preAuthorized: false,
                preAuthorizedUserVerified: false,
                userVerificationRequired: false,
                context: context
            )
        } catch {
            await recordAudit(
                context: context, origin: tabOrigin, rpId: rpId, credentialID: record.metadata.id,
                action: .signPasskey, outcome: .denied, detail: error.localizedDescription)
            throw error
        }

        return record.metadata
    }

    /// Performs a WebAuthn `navigator.credentials.get` assertion for `rpId` on `tabOrigin`.
    /// When `preAuthorized` is true (from an immediate prior `authorizePasskey` call for this
    /// tab and credential), `.ask` skips re-prompting while Private Space, Locked Space, `rpId`,
    /// `.never`, and `.whileUnlocked` checks remain enforced. The `UV` flag is set only when real
    /// user verification succeeded during this call or when `preAuthorized && preAuthorizedUserVerified`.
    public func assert(
        rpId: String,
        tabOrigin: String,
        challenge: Data,
        allowCredentialIDs: [Data] = [],
        preferredRecordID: UUID? = nil,
        preAuthorized: Bool = false,
        preAuthorizedUserVerified: Bool = false,
        userVerification: String? = nil,
        context: VirtualAuthenticatorContext
    ) async throws -> WebAuthnAssertionResponse {
        guard !context.isPrivateSpace else {
            throw OhmVaultError.privateSpaceBlocked
        }
        guard !context.isSpaceLocked else {
            await recordAudit(
                context: context, origin: tabOrigin, rpId: rpId, credentialID: preferredRecordID,
                action: .signPasskey, outcome: .denied, detail: "Locked Space blocked")
            throw OhmVaultError.lockedSpaceBlocked
        }

        do {
            try VaultOriginMatcher.validateRPID(rpId, forTabOrigin: tabOrigin)
        } catch {
            await recordAudit(
                context: context, origin: tabOrigin, rpId: rpId, credentialID: preferredRecordID,
                action: .signPasskey, outcome: .denied, detail: error.localizedDescription)
            throw error
        }

        let candidates = try await store.passkeys(matchingRPID: rpId.lowercased(), in: context.spaceID)
        let allowedSet = Set(allowCredentialIDs)
        let matching: [VaultPasskeyMetadata] = candidates.filter { meta in
            if let preferredRecordID, meta.id != preferredRecordID { return false }
            if !allowedSet.isEmpty, !allowedSet.contains(meta.credentialID) { return false }
            return true
        }

        guard
            let selectedMeta = matching.sorted(by: { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
            ).first,
            let initialRecord = try await store.passkeyRecord(id: selectedMeta.id, in: context.spaceID)
        else {
            throw OhmVaultError.credentialNotFound(preferredRecordID ?? UUID())
        }

        let effectivePolicy =
            context.policyOverride?(initialRecord.metadata.id) ?? initialRecord.metadata.agentPolicy
            ?? context.spaceDefaultPolicy
        let userVerificationRequired = userVerification?.lowercased() == "required"
        let userVerified: Bool
        do {
            userVerified = try await enforcePolicy(
                effectivePolicy,
                rpId: rpId,
                userName: initialRecord.metadata.userName,
                preAuthorized: preAuthorized,
                preAuthorizedUserVerified: preAuthorizedUserVerified,
                userVerificationRequired: userVerificationRequired,
                context: context
            )
        } catch {
            await recordAudit(
                context: context, origin: tabOrigin, rpId: rpId, credentialID: initialRecord.metadata.id,
                action: .signPasskey, outcome: .denied, detail: error.localizedDescription)
            throw error
        }

        if let check = context.isSpaceLockedCheck, await check() {
            await recordAudit(
                context: context, origin: tabOrigin, rpId: rpId, credentialID: initialRecord.metadata.id,
                action: .signPasskey, outcome: .denied, detail: "Locked Space blocked")
            throw OhmVaultError.lockedSpaceBlocked
        }

        let recordID = initialRecord.metadata.id
        let response: WebAuthnAssertionResponse
        await Self.signCountSerializer.acquire(recordID)
        var lockedWhileQueued = false
        do {
            guard var record = try await store.passkeyRecord(id: recordID, in: context.spaceID) else {
                throw OhmVaultError.credentialNotFound(recordID)
            }
            if let check = context.isSpaceLockedCheck, await check() {
                lockedWhileQueued = true
                throw OhmVaultError.lockedSpaceBlocked
            }
            let privateKey = try Self.importP256PrivateKey(from: record.privateKeyData)
            let newSignCount = record.metadata.signCount &+ 1
            let clientDataJSON = try Self.makeClientDataJSON(
                type: "webauthn.get",
                challenge: challenge,
                origin: Self.canonicalOriginString(tabOrigin)
            )
            let authenticatorData = Self.makeAssertionAuthenticatorData(
                rpId: rpId.lowercased(),
                signCount: newSignCount,
                userVerified: userVerified
            )

            var signedPayload = Data()
            signedPayload.append(authenticatorData)
            signedPayload.append(Data(SHA256.hash(data: clientDataJSON)))

            let signature = try privateKey.signature(for: signedPayload).derRepresentation

            record.metadata.signCount = newSignCount
            record.metadata.lastUsedAt = Date()
            try await store.savePasskey(record, in: context.spaceID)

            response = WebAuthnAssertionResponse(
                credentialID: record.metadata.credentialID,
                authenticatorData: authenticatorData,
                clientDataJSON: clientDataJSON,
                signature: signature,
                userHandle: record.metadata.userHandle,
                signCount: newSignCount
            )
            await Self.signCountSerializer.release(recordID)
        } catch {
            await Self.signCountSerializer.release(recordID)
            if lockedWhileQueued {
                await recordAudit(
                    context: context, origin: tabOrigin, rpId: rpId, credentialID: recordID,
                    action: .signPasskey, outcome: .denied, detail: "Locked Space blocked")
            }
            throw error
        }

        await recordAudit(
            context: context, origin: tabOrigin, rpId: rpId, credentialID: recordID,
            action: .signPasskey, outcome: .allowed, detail: "signCount=\(response.signCount)")

        return response
    }

    /// Deletes a passkey under the same per-record serializer used by `assert` so a concurrent
    /// assertion can never save an incremented `signCount` over a deleted credential.
    public func deletePasskey(id: UUID, in spaceID: UUID) async throws {
        await Self.signCountSerializer.acquire(id)
        do {
            try await store.deletePasskey(id: id, in: spaceID)
            await Self.signCountSerializer.release(id)
        } catch {
            await Self.signCountSerializer.release(id)
            throw error
        }
    }

    // MARK: - Actions - Creation (Attestation)

    /// Creates a new P-256 passkey in Ohm Vault for `rpId` on `tabOrigin`.
    public func create(
        rpId: String,
        tabOrigin: String,
        challenge: Data,
        userHandle: Data,
        userName: String,
        userDisplayName: String,
        policy: VaultAgentPolicy? = nil,
        context: VirtualAuthenticatorContext
    ) async throws -> WebAuthnAttestationResponse {
        guard !context.isPrivateSpace else {
            throw OhmVaultError.privateSpaceBlocked
        }
        guard !context.isSpaceLocked else {
            throw OhmVaultError.lockedSpaceBlocked
        }
        try VaultOriginMatcher.validateRPID(rpId, forTabOrigin: tabOrigin)

        let effectivePolicy = policy ?? context.spaceDefaultPolicy
        var userVerified = false
        if effectivePolicy == .ask || !context.isAgentInitiated {
            let approved = await context.requestConfirmation(rpId, userName)
            guard approved else { throw OhmVaultError.userDeclined }
            userVerified = true
        }

        let privateKey = P256.Signing.PrivateKey()
        let credentialID = try Self.randomBytes(count: 32)
        let normalizedRPID = rpId.lowercased()

        let clientDataJSON = try Self.makeClientDataJSON(
            type: "webauthn.create",
            challenge: challenge,
            origin: Self.canonicalOriginString(tabOrigin)
        )

        let cosePublicKey = Self.encodeCOSEP256PublicKey(privateKey.publicKey)
        let authData = Self.makeAttestationAuthenticatorData(
            rpId: normalizedRPID,
            signCount: 0,
            credentialID: credentialID,
            cosePublicKey: cosePublicKey,
            userVerified: userVerified
        )
        let attestationObject = Self.encodeNoneAttestationObject(authData: authData)

        let metadata = VaultPasskeyMetadata(
            spaceID: context.spaceID,
            credentialID: credentialID,
            rpId: normalizedRPID,
            userHandle: userHandle,
            userName: userName,
            userDisplayName: userDisplayName.isEmpty ? userName : userDisplayName,
            signCount: 0,
            agentPolicy: policy
        )
        let record = VaultPasskeyRecord(metadata: metadata, privateKeyData: privateKey.derRepresentation)
        try await store.savePasskey(record, in: context.spaceID)

        await recordAudit(
            context: context, origin: tabOrigin, rpId: normalizedRPID, credentialID: metadata.id,
            action: .createPasskey, outcome: .allowed, detail: "Created P-256 passkey")

        return WebAuthnAttestationResponse(
            recordID: metadata.id,
            credentialID: credentialID,
            attestationObject: attestationObject,
            authenticatorData: authData,
            clientDataJSON: clientDataJSON,
            publicKeySPKI: privateKey.publicKey.derRepresentation
        )
    }

    // MARK: - Actions - Key Parsing & Verification

    /// Imports a P-256 private key from PKCS#8 DER (FIDO CXF / Apple Passwords standard),
    /// SEC1 DER, X9.63 (97 bytes), raw 32-byte scalar, or PEM representation.
    public static func importP256PrivateKey(from data: Data) throws -> P256.Signing.PrivateKey {
        if let key = try? P256.Signing.PrivateKey(derRepresentation: data) {
            return key
        }
        if data.count == 32, let key = try? P256.Signing.PrivateKey(rawRepresentation: data) {
            return key
        }
        if data.count == 97, let key = try? P256.Signing.PrivateKey(x963Representation: data) {
            return key
        }
        if let pem = String(data: data, encoding: .utf8),
            pem.contains("PRIVATE KEY"),
            let key = try? P256.Signing.PrivateKey(pemRepresentation: pem)
        {
            return key
        }
        // Fallback via Security.framework SecKey (handles certain SEC1 / X9.63 wrappers)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256,
        ]
        if let secKey = SecKeyCreateWithData(data as CFData, attributes as CFDictionary, nil),
            let x963 = SecKeyCopyExternalRepresentation(secKey, nil) as Data?,
            let key = try? P256.Signing.PrivateKey(x963Representation: x963)
        {
            return key
        }
        throw OhmVaultError.invalidPrivateKey
    }

    /// Verifies a `WebAuthnAssertionResponse` against a P-256 public key (used in tests and self-checks).
    public static func verifyAssertion(
        _ response: WebAuthnAssertionResponse,
        publicKey: P256.Signing.PublicKey
    ) throws -> Bool {
        var signedPayload = Data()
        signedPayload.append(response.authenticatorData)
        signedPayload.append(Data(SHA256.hash(data: response.clientDataJSON)))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: response.signature)
        return publicKey.isValidSignature(signature, for: signedPayload)
    }

    // MARK: - Actions - Policy & Encoding Helpers

    private func enforcePolicy(
        _ policy: VaultAgentPolicy,
        rpId: String,
        userName: String,
        preAuthorized: Bool,
        preAuthorizedUserVerified: Bool,
        userVerificationRequired: Bool,
        context: VirtualAuthenticatorContext
    ) async throws -> Bool {
        switch policy {
        case .never:
            throw OhmVaultError.deniedByPolicy(.never)
        case .ask:
            if preAuthorized {
                if userVerificationRequired && !preAuthorizedUserVerified {
                    let approved = await context.requestConfirmation(rpId, userName)
                    guard approved else { throw OhmVaultError.userDeclined }
                    return true
                }
                return preAuthorizedUserVerified
            }
            let approved = await context.requestConfirmation(rpId, userName)
            guard approved else { throw OhmVaultError.userDeclined }
            return true
        case .whileUnlocked:
            guard context.isDeviceUnlocked() else { throw OhmVaultError.deviceLocked }
            if preAuthorized && preAuthorizedUserVerified {
                return true
            }
            if !context.isAgentInitiated || userVerificationRequired {
                let approved = await context.requestConfirmation(rpId, userName)
                guard approved else { throw OhmVaultError.userDeclined }
                return true
            }
            return false
        case .always:
            if preAuthorized && preAuthorizedUserVerified {
                return true
            }
            if !context.isAgentInitiated || userVerificationRequired {
                let approved = await context.requestConfirmation(rpId, userName)
                guard approved else { throw OhmVaultError.userDeclined }
                return true
            }
            return false
        }
    }

    private func recordAudit(
        context: VirtualAuthenticatorContext,
        origin: String,
        rpId: String,
        credentialID: UUID?,
        action: VaultAuditEntry.Action,
        outcome: VaultAuditEntry.Outcome,
        detail: String?
    ) async {
        guard !context.isPrivateSpace, let auditLog else { return }
        await auditLog.record(
            VaultAuditEntry(
                spaceID: context.spaceID,
                origin: origin,
                rpId: rpId,
                credentialID: credentialID,
                actor: context.actor,
                action: action,
                outcome: outcome,
                detail: detail
            )
        )
    }

    static func canonicalOriginString(_ origin: String) -> String {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(), let rawHost = url.host?.lowercased()
        else {
            return origin
        }
        let bareHost = PublicSuffix.normalizedHost(rawHost)
        let formattedHost = bareHost.contains(":") ? "[\(bareHost)]" : bareHost
        if let port = url.port, !((scheme == "https" && port == 443) || (scheme == "http" && port == 80)) {
            return "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    private static func makeClientDataJSON(type: String, challenge: Data, origin: String) throws -> Data {
        struct ClientData: Encodable {
            let type: String
            let challenge: String
            let origin: String
            let crossOrigin: Bool
        }
        let payload = ClientData(
            type: type,
            challenge: VaultBase64URL.encode(challenge),
            origin: origin,
            crossOrigin: false
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    private static func makeAssertionAuthenticatorData(
        rpId: String,
        signCount: UInt32,
        userVerified: Bool
    ) -> Data {
        var data = Data()
        data.reserveCapacity(37)
        data.append(contentsOf: SHA256.hash(data: Data(rpId.utf8)))
        // Flags: UP (0x01), plus UV (0x04) only when real user verification occurred.
        data.append(userVerified ? 0x05 : 0x01)
        var counterBE = signCount.bigEndian
        data.append(Data(bytes: &counterBE, count: 4))
        return data
    }

    private static func makeAttestationAuthenticatorData(
        rpId: String,
        signCount: UInt32,
        credentialID: Data,
        cosePublicKey: Data,
        userVerified: Bool
    ) -> Data {
        var data = Data()
        data.append(contentsOf: SHA256.hash(data: Data(rpId.utf8)))
        // Flags: UP (0x01) | AT (0x40), plus UV (0x04) only when real user verification occurred.
        data.append(userVerified ? 0x45 : 0x41)
        var counterBE = signCount.bigEndian
        data.append(Data(bytes: &counterBE, count: 4))
        // Attested Credential Data: 16-byte AAGUID (all zeros) + 2-byte credIdLen + credId + COSE_Key
        data.append(Data(repeating: 0, count: 16))
        var lenBE = UInt16(credentialID.count).bigEndian
        data.append(Data(bytes: &lenBE, count: 2))
        data.append(credentialID)
        data.append(cosePublicKey)
        return data
    }

    /// Minimal deterministic CBOR encoder for ES256 COSE_Key:
    /// `{ 1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x (32B), -3: y (32B) }`.
    private static func encodeCOSEP256PublicKey(_ publicKey: P256.Signing.PublicKey) -> Data {
        let raw = publicKey.rawRepresentation  // 64 bytes: x (32) || y (32)
        let x = raw.prefix(32)
        let y = raw.suffix(32)
        var out = Data()
        out.append(0xA5)  // CBOR map of 5 pairs
        out.append(contentsOf: [0x01, 0x02])  // 1 (kty): 2 (EC2)
        out.append(contentsOf: [0x03, 0x26])  // 3 (alg): -7 (ES256 -> major 1, value 6 => 0x26)
        out.append(contentsOf: [0x20, 0x01])  // -1 (crv): 1 (P-256)
        out.append(0x21)  // -2 (x)
        out.append(cborByteString(x))
        out.append(0x22)  // -3 (y)
        out.append(cborByteString(y))
        return out
    }

    /// Minimal CBOR encoder for `{ "fmt": "none", "attStmt": {}, "authData": bstr }`.
    private static func encodeNoneAttestationObject(authData: Data) -> Data {
        var out = Data()
        out.append(0xA3)  // CBOR map of 3 pairs
        out.append(cborTextString("fmt"))
        out.append(cborTextString("none"))
        out.append(cborTextString("attStmt"))
        out.append(0xA0)  // empty map {}
        out.append(cborTextString("authData"))
        out.append(cborByteString(authData))
        return out
    }

    private static func cborHeader(major: UInt8, length: Int) -> Data {
        let prefix = major << 5
        if length < 24 {
            return Data([prefix | UInt8(length)])
        } else if length <= Int(UInt8.max) {
            return Data([prefix | 24, UInt8(length)])
        } else if length <= Int(UInt16.max) {
            var val = UInt16(length).bigEndian
            var data = Data([prefix | 25])
            data.append(Data(bytes: &val, count: 2))
            return data
        } else {
            var val = UInt32(length).bigEndian
            var data = Data([prefix | 26])
            data.append(Data(bytes: &val, count: 4))
            return data
        }
    }

    private static func cborByteString(_ bytes: Data) -> Data {
        var data = cborHeader(major: 2, length: bytes.count)
        data.append(bytes)
        return data
    }

    private static func cborTextString(_ text: String) -> Data {
        let utf8 = Data(text.utf8)
        var data = cborHeader(major: 3, length: utf8.count)
        data.append(utf8)
        return data
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw OhmVaultError.fillFailed("Secure random generation failed (status \(status)).")
        }
        return Data(bytes)
    }
}

// MARK: - In-Memory Passkey Store (Testing & Isolation)

public actor InMemoryVaultPasskeyStore: VaultPasskeyStoring {
    private var recordsBySpace: [UUID: [UUID: VaultPasskeyRecord]] = [:]

    public init() {}

    public func passkeys(in spaceID: UUID) async -> [VaultPasskeyMetadata] {
        recordsBySpace[spaceID, default: [:]].values
            .map(\.metadata)
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func passkeys(matchingRPID rpId: String, in spaceID: UUID) async -> [VaultPasskeyMetadata] {
        let target = rpId.lowercased()
        return recordsBySpace[spaceID, default: [:]].values
            .map(\.metadata)
            .filter { $0.rpId == target }
    }

    public func passkeyRecord(id: UUID, in spaceID: UUID) async -> VaultPasskeyRecord? {
        recordsBySpace[spaceID]?[id]
    }

    public func savePasskey(_ record: VaultPasskeyRecord, in spaceID: UUID) async {
        recordsBySpace[spaceID, default: [:]][record.metadata.id] = record
    }

    public func deletePasskey(id: UUID, in spaceID: UUID) async {
        recordsBySpace[spaceID]?[id] = nil
    }

    public func copyAll(from source: UUID, to destination: UUID) async {
        guard source != destination, let sourceRecords = recordsBySpace[source], !sourceRecords.isEmpty else { return }
        let destinationRecords = recordsBySpace[destination, default: [:]]
        var existingKeys = Set(
            destinationRecords.values.map {
                PasskeyDeduplicationKey(rpId: $0.metadata.rpId, credentialID: $0.metadata.credentialID)
            }
        )
        var existingIDs = Set(destinationRecords.keys)
        for record in sourceRecords.values {
            let key = PasskeyDeduplicationKey(rpId: record.metadata.rpId, credentialID: record.metadata.credentialID)
            guard existingKeys.insert(key).inserted else { continue }
            let copiedID = existingIDs.insert(record.metadata.id).inserted ? record.metadata.id : UUID()
            existingIDs.insert(copiedID)
            let copiedMetadata = VaultPasskeyMetadata(
                id: copiedID,
                spaceID: destination,
                credentialID: record.metadata.credentialID,
                rpId: record.metadata.rpId,
                userHandle: record.metadata.userHandle,
                userName: record.metadata.userName,
                userDisplayName: record.metadata.userDisplayName,
                signCount: record.metadata.signCount,
                createdAt: record.metadata.createdAt,
                lastUsedAt: record.metadata.lastUsedAt,
                agentPolicy: record.metadata.agentPolicy,
                hasHMACSecretExtension: record.metadata.hasHMACSecretExtension,
                hasLargeBlobExtension: record.metadata.hasLargeBlobExtension
            )
            recordsBySpace[destination, default: [:]][copiedMetadata.id] = VaultPasskeyRecord(
                metadata: copiedMetadata,
                privateKeyData: record.privateKeyData
            )
        }
    }

    public func deleteAll(in spaceID: UUID) async {
        recordsBySpace[spaceID] = nil
    }
}
