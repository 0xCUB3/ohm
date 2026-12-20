import Foundation

#if canImport(AuthenticationServices)
    import AuthenticationServices
#endif

// MARK: - Types

/// Portable decoded representation of an Apple Passwords / FIDO CXF credential exchange batch.
/// Passwords, TOTP secrets, and passkey private keys are kept in memory only for immediate
/// Keychain ingestion and are deliberately omitted from `description` / `debugDescription`.
public struct CXFImportedLogin: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let itemID: Data
    public let title: String
    public let origin: String
    public let additionalOrigins: [String]
    public let username: String
    public let password: String?
    public let totp: VaultTOTPConfiguration?
    public let notes: String?
    public let createdAt: Date?
    public let lastModifiedAt: Date?

    public init(
        itemID: Data,
        title: String,
        origin: String,
        additionalOrigins: [String] = [],
        username: String,
        password: String? = nil,
        totp: VaultTOTPConfiguration? = nil,
        notes: String? = nil,
        createdAt: Date? = nil,
        lastModifiedAt: Date? = nil
    ) {
        self.itemID = itemID
        self.title = title
        self.origin = origin
        self.additionalOrigins = additionalOrigins
        self.username = username
        self.password = password
        self.totp = totp
        self.notes = notes
        self.createdAt = createdAt
        self.lastModifiedAt = lastModifiedAt
    }

    public var description: String {
        "CXFImportedLogin(origin: \(origin), username: \(username), hasPassword: \(password != nil), hasTOTP: \(totp != nil))"
    }

    public var debugDescription: String { description }
}

/// Portable decoded passkey from an Apple Passwords / FIDO CXF exchange payload.
public struct CXFImportedPasskey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let credentialID: Data
    public let rpId: String
    public let userName: String
    public let userDisplayName: String
    public let userHandle: Data
    public let privateKeyData: Data
    public let hasHMACSecretExtension: Bool
    public let hasLargeBlobExtension: Bool
    public let createdAt: Date?

    public init(
        credentialID: Data,
        rpId: String,
        userName: String,
        userDisplayName: String,
        userHandle: Data,
        privateKeyData: Data,
        hasHMACSecretExtension: Bool = false,
        hasLargeBlobExtension: Bool = false,
        createdAt: Date? = nil
    ) {
        self.credentialID = credentialID
        self.rpId = rpId.lowercased()
        self.userName = userName
        self.userDisplayName = userDisplayName
        self.userHandle = userHandle
        self.privateKeyData = privateKeyData
        self.hasHMACSecretExtension = hasHMACSecretExtension
        self.hasLargeBlobExtension = hasLargeBlobExtension
        self.createdAt = createdAt
    }

    public var description: String {
        "CXFImportedPasskey(rpId: \(rpId), userName: \(userName), credentialID: \(VaultBase64URL.encode(credentialID)), key: <redacted>)"
    }

    public var debugDescription: String { description }
}

/// Complete decoded Credential Exchange batch ready for deduplication and Keychain ingestion.
public struct CXFImportBatch: Equatable, Sendable {
    public let exporterDisplayName: String
    public let exporterRelyingPartyIdentifier: String
    public let timestamp: Date
    public let logins: [CXFImportedLogin]
    public let passkeys: [CXFImportedPasskey]
    public let skippedItemCount: Int

    public init(
        exporterDisplayName: String,
        exporterRelyingPartyIdentifier: String,
        timestamp: Date,
        logins: [CXFImportedLogin],
        passkeys: [CXFImportedPasskey],
        skippedItemCount: Int = 0
    ) {
        self.exporterDisplayName = exporterDisplayName
        self.exporterRelyingPartyIdentifier = exporterRelyingPartyIdentifier
        self.timestamp = timestamp
        self.logins = logins
        self.passkeys = passkeys
        self.skippedItemCount = skippedItemCount
    }
}

/// Existing vault state snapshot used solely for in-memory deduplication before committing a CXF import.
public struct CXFExistingLoginRecord: Equatable, Sendable {
    public let id: UUID
    public let origin: String
    public let username: String
    public let password: String
    public let totpURI: String?

    public init(id: UUID, origin: String, username: String, password: String, totpURI: String? = nil) {
        self.id = id
        self.origin = origin
        self.username = username
        self.password = password
        self.totpURI = totpURI
    }
}

/// Existing passkey identity key (`rpId` + `credentialID`) for passkey deduplication.
public struct CXFExistingPasskeyKey: Equatable, Hashable, Sendable {
    public let rpId: String
    public let credentialID: Data

    public init(rpId: String, credentialID: Data) {
        self.rpId = rpId.lowercased()
        self.credentialID = credentialID
    }
}

/// Planned login action after deduplication against an existing Space vault.
public enum CXFLoginImportPlanItem: Equatable, Sendable {
    case create(CXFImportedLogin)
    case update(existingID: UUID, incoming: CXFImportedLogin)
    case duplicate(existingID: UUID, incoming: CXFImportedLogin)
}

/// Planned passkey action after deduplication against an existing Space vault.
public enum CXFPasskeyImportPlanItem: Equatable, Sendable {
    case create(CXFImportedPasskey)
    case duplicate(CXFImportedPasskey)
}

/// Secret-free summary shown in Ohm Passwords settings before and after importing.
public struct CXFImportSummary: Equatable, Hashable, Sendable, Codable {
    public let exporterDisplayName: String
    public let newLogins: Int
    public let updatedLogins: Int
    public let duplicateLogins: Int
    public let totpCount: Int
    public let newPasskeys: Int
    public let duplicatePasskeys: Int
    public let skippedItems: Int

    public var totalNewOrUpdated: Int {
        newLogins + updatedLogins + newPasskeys
    }

    public init(
        exporterDisplayName: String,
        newLogins: Int,
        updatedLogins: Int,
        duplicateLogins: Int,
        totpCount: Int,
        newPasskeys: Int,
        duplicatePasskeys: Int,
        skippedItems: Int
    ) {
        self.exporterDisplayName = exporterDisplayName
        self.newLogins = newLogins
        self.updatedLogins = updatedLogins
        self.duplicateLogins = duplicateLogins
        self.totpCount = totpCount
        self.newPasskeys = newPasskeys
        self.duplicatePasskeys = duplicatePasskeys
        self.skippedItems = skippedItems
    }
}

/// Full deduplicated import plan ready to preview or commit into Keychain-backed Ohm Vault.
public struct CXFImportPlan: Equatable, Sendable {
    public let summary: CXFImportSummary
    public let logins: [CXFLoginImportPlanItem]
    public let passkeys: [CXFPasskeyImportPlanItem]

    public init(summary: CXFImportSummary, logins: [CXFLoginImportPlanItem], passkeys: [CXFPasskeyImportPlanItem]) {
        self.summary = summary
        self.logins = logins
        self.passkeys = passkeys
    }
}

// MARK: - Importer

/// Decodes and deduplicates Apple Passwords / FIDO Credential Exchange Format (CXF) payloads
/// via `ASCredentialImportManager` (`ASExportedCredentialData` / `ASImportableAccount`).
public enum OhmVaultCXFImporter {
    // MARK: - Actions - Activity & Manager

    /// Extracts the Credential Exchange import token UUID from an incoming `NSUserActivity`.
    @available(macOS 26.0, iOS 26.0, *)
    public static func importToken(from activity: NSUserActivity) -> UUID? {
        #if canImport(AuthenticationServices)
            guard activity.activityType == ASCredentialExchangeActivity else { return nil }
            guard let raw = activity.userInfo?[ASCredentialImportToken] else { return nil }
            if let uuid = raw as? UUID { return uuid }
            if let nsUUID = raw as? NSUUID { return nsUUID as UUID }
            if let str = raw as? String { return UUID(uuidString: str) }
        #endif
        return nil
    }

    /// Invokes `ASCredentialImportManager().importCredentials(token:)` and converts the exported
    /// accounts into Ohm's normalized `CXFImportBatch`.
    @available(macOS 26.0, iOS 26.0, *)
    public static func importFromSystem(token: UUID) async throws -> CXFImportBatch {
        #if canImport(AuthenticationServices)
            let manager = ASCredentialImportManager()
            let exported = try await manager.importCredentials(token: token)
            return decode(exported)
        #else
            throw OhmVaultError.unsupportedPlatform
        #endif
    }

    // MARK: - Actions - ASExportedCredentialData Decoding

    #if canImport(AuthenticationServices)
        /// Decodes an `ASExportedCredentialData` payload (passwords, TOTP, passkeys) into a normalized batch.
        @available(macOS 26.0, iOS 26.0, *)
        public static func decode(_ exported: ASExportedCredentialData) -> CXFImportBatch {
            var logins: [CXFImportedLogin] = []
            var passkeys: [CXFImportedPasskey] = []
            var skipped = 0

            for account in exported.accounts {
                for item in account.items {
                    let urls = normalizedURLs(from: item.scope?.urls ?? [])
                    var basicAuth: ASImportableCredential.BasicAuthentication?
                    var totpCred: ASImportableCredential.TOTP?
                    var noteText: String?
                    var itemPasskeys: [ASImportableCredential.Passkey] = []

                    for credential in item.credentials {
                        switch credential {
                        case .basicAuthentication(let basic):
                            basicAuth = basic
                        case .totp(let totp):
                            totpCred = totp
                        case .passkey(let passkey):
                            itemPasskeys.append(passkey)
                        case .note(let note):
                            let text = note.content.value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty { noteText = text }
                        default:
                            break
                        }
                    }

                    var matchedAny = false
                    var skippedSomethingInItem = false

                    for passkey in itemPasskeys {
                        guard !passkey.credentialID.isEmpty,
                            !passkey.relyingPartyIdentifier.isEmpty,
                            !passkey.key.isEmpty,
                            (try? OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: passkey.key)) != nil
                        else {
                            skipped += 1
                            skippedSomethingInItem = true
                            continue
                        }
                        var hasHMAC = false
                        var hasLargeBlob = false
                        if #available(macOS 26.4, iOS 26.4, *) {
                            hasHMAC = passkey.fido2Extensions?.hmacCredentials != nil
                            hasLargeBlob = passkey.fido2Extensions?.largeBlob != nil
                        }
                        passkeys.append(
                            CXFImportedPasskey(
                                credentialID: passkey.credentialID,
                                rpId: passkey.relyingPartyIdentifier,
                                userName: passkey.userName,
                                userDisplayName: passkey.userDisplayName.isEmpty
                                    ? passkey.userName : passkey.userDisplayName,
                                userHandle: passkey.userHandle,
                                privateKeyData: passkey.key,
                                hasHMACSecretExtension: hasHMAC,
                                hasLargeBlobExtension: hasLargeBlob,
                                createdAt: item.created
                            )
                        )
                        matchedAny = true
                    }

                    let parsedTOTP = totpCred.flatMap { totp -> VaultTOTPConfiguration? in
                        let alg: VaultTOTPConfiguration.Algorithm
                        switch totp.algorithm {
                        case .sha1: alg = .sha1
                        case .sha256: alg = .sha256
                        case .sha512: alg = .sha512
                        @unknown default: alg = .sha1
                        }
                        return try? VaultTOTPConfiguration(
                            secret: totp.secret,
                            algorithm: alg,
                            digits: Int(totp.digits),
                            period: Int(totp.period),
                            issuer: totp.issuer ?? (item.title.isEmpty ? nil : item.title),
                            accountName: totp.userName ?? basicAuth?.userName?.value
                        )
                    }

                    let username = (basicAuth?.userName?.value ?? totpCred?.userName ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let password = basicAuth?.password?.value
                    let primaryOrigin =
                        urls.first
                        ?? itemPasskeys.first.map { "https://\($0.relyingPartyIdentifier.lowercased())" }

                    if let primaryOrigin, (password != nil && !(password?.isEmpty ?? true)) || parsedTOTP != nil {
                        logins.append(
                            CXFImportedLogin(
                                itemID: item.id,
                                title: item.title,
                                origin: primaryOrigin,
                                additionalOrigins: Array(urls.dropFirst()),
                                username: username,
                                password: password,
                                totp: parsedTOTP,
                                notes: noteText,
                                createdAt: item.created,
                                lastModifiedAt: item.lastModified
                            )
                        )
                        matchedAny = true
                    }

                    if !matchedAny && !skippedSomethingInItem {
                        skipped += 1
                    }
                }
            }

            return CXFImportBatch(
                exporterDisplayName: exported.exporterDisplayName,
                exporterRelyingPartyIdentifier: exported.exporterRelyingPartyIdentifier,
                timestamp: exported.timestamp,
                logins: logins,
                passkeys: passkeys,
                skippedItemCount: skipped
            )
        }

        /// Decodes JSON-encoded `ASExportedCredentialData` bytes into a normalized batch.
        @available(macOS 26.0, iOS 26.0, *)
        public static func decodeJSON(_ data: Data) throws -> CXFImportBatch {
            let exported = try JSONDecoder().decode(ASExportedCredentialData.self, from: data)
            return decode(exported)
        }
    #endif

    // MARK: - Actions - Deduplication

    /// Plans a CXF import against existing logins and passkeys, deduplicating both within the
    /// incoming batch and against already-stored vault entries.
    public static func plan(
        batch: CXFImportBatch,
        existingLogins: [CXFExistingLoginRecord],
        existingPasskeys: [CXFExistingPasskeyKey]
    ) -> CXFImportPlan {
        // Index existing logins by normalized (origin, case-sensitive username).
        var existingByKey: [String: CXFExistingLoginRecord] = [:]
        for record in existingLogins {
            let key = dedupeKey(origin: record.origin, username: record.username)
            if existingByKey[key] == nil {
                existingByKey[key] = record
            }
        }

        var seenIncomingLoginIndices: [String: Int] = [:]
        var loginPlans: [CXFLoginImportPlanItem] = []
        var newLogins = 0
        var updatedLogins = 0
        var duplicateLogins = 0
        var totpCount = 0

        for login in batch.logins {
            let key = dedupeKey(origin: login.origin, username: login.username)
            if let existing = existingByKey[key] {
                let passwordDiffers = login.password.map { !$0.isEmpty && $0 != existing.password } ?? false
                let incomingTOTP = login.totp?.otpauthURI()
                let totpDiffers = incomingTOTP != nil && incomingTOTP != existing.totpURI
                if passwordDiffers || totpDiffers {
                    loginPlans.append(.update(existingID: existing.id, incoming: login))
                    updatedLogins += 1
                    if incomingTOTP != nil { totpCount += 1 }
                } else {
                    loginPlans.append(.duplicate(existingID: existing.id, incoming: login))
                    duplicateLogins += 1
                }
            } else if seenIncomingLoginIndices[key] == nil {
                seenIncomingLoginIndices[key] = loginPlans.count
                loginPlans.append(.create(login))
                newLogins += 1
                if login.totp != nil { totpCount += 1 }
            } else if let existingIndex = seenIncomingLoginIndices[key],
                case .create(let first) = loginPlans[existingIndex],
                (first.totp == nil && login.totp != nil)
                    || ((first.password?.isEmpty ?? true) && !(login.password?.isEmpty ?? true))
            {
                let mergedLastModified: Date?
                switch (first.lastModifiedAt, login.lastModifiedAt) {
                case (let a?, let b?): mergedLastModified = max(a, b)
                case (let a?, nil): mergedLastModified = a
                case (nil, let b?): mergedLastModified = b
                case (nil, nil): mergedLastModified = nil
                }
                let merged = CXFImportedLogin(
                    itemID: first.itemID,
                    title: first.title.isEmpty ? login.title : first.title,
                    origin: first.origin,
                    additionalOrigins: Array(Set(first.additionalOrigins + login.additionalOrigins)).sorted(),
                    username: first.username,
                    password: (first.password?.isEmpty ?? true) ? login.password : first.password,
                    totp: first.totp ?? login.totp,
                    notes: first.notes ?? login.notes,
                    createdAt: first.createdAt ?? login.createdAt,
                    lastModifiedAt: mergedLastModified
                )
                if first.totp == nil, merged.totp != nil { totpCount += 1 }
                loginPlans[existingIndex] = .create(merged)
                duplicateLogins += 1
            } else {
                duplicateLogins += 1
            }
        }

        var knownPasskeys = Set(existingPasskeys)
        var passkeyPlans: [CXFPasskeyImportPlanItem] = []
        var newPasskeys = 0
        var duplicatePasskeys = 0
        var skippedItems = batch.skippedItemCount

        for passkey in batch.passkeys {
            guard (try? OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: passkey.privateKeyData)) != nil else {
                skippedItems += 1
                continue
            }
            let key = CXFExistingPasskeyKey(rpId: passkey.rpId, credentialID: passkey.credentialID)
            if knownPasskeys.insert(key).inserted {
                passkeyPlans.append(.create(passkey))
                newPasskeys += 1
            } else {
                passkeyPlans.append(.duplicate(passkey))
                duplicatePasskeys += 1
            }
        }

        let summary = CXFImportSummary(
            exporterDisplayName: batch.exporterDisplayName,
            newLogins: newLogins,
            updatedLogins: updatedLogins,
            duplicateLogins: duplicateLogins,
            totpCount: totpCount,
            newPasskeys: newPasskeys,
            duplicatePasskeys: duplicatePasskeys,
            skippedItems: skippedItems
        )

        return CXFImportPlan(summary: summary, logins: loginPlans, passkeys: passkeyPlans)
    }

    // MARK: - Actions - Normalization

    private static func normalizedURLs(from urls: [URL]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for url in urls {
            guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                let host = url.host?.lowercased(), !host.isEmpty
            else { continue }
            var origin = "\(scheme)://\(host)"
            if let port = url.port {
                let isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
                if !isDefaultPort { origin += ":\(port)" }
            }
            if seen.insert(origin).inserted {
                result.append(origin)
            }
        }
        return result
    }

    private static func dedupeKey(origin: String, username: String) -> String {
        let normalizedOrigin =
            VaultOriginMatcher.canonicalOrigin(from: origin).map { url -> String in
                let scheme = (url.scheme ?? "https").lowercased()
                let host = PublicSuffix.normalizedHost(url.host ?? "")
                if let port = url.port, !((scheme == "https" && port == 443) || (scheme == "http" && port == 80)) {
                    return "\(scheme)://\(host):\(port)"
                }
                return "\(scheme)://\(host)"
            } ?? origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(normalizedOrigin)|\(username.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
