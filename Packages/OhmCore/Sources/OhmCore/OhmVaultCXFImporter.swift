import Foundation

#if canImport(AuthenticationServices)
    import AuthenticationServices
#endif

// MARK: - Types

/// Portable decoded login from a CXF batch. Secrets are omitted from `description` / `debugDescription`.
public struct CXFImportedLogin: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let title: String
    public let origins: [String]
    public let username: String
    public let password: String?
    public let totp: VaultTOTPConfiguration?
    public let notes: String?
    public let createdAt: Date?
    public let lastModifiedAt: Date?
    public init(
        title: String, origins: [String], username: String, password: String? = nil,
        totp: VaultTOTPConfiguration? = nil, notes: String? = nil, createdAt: Date? = nil, lastModifiedAt: Date? = nil
    ) {
        (self.title, self.origins, self.username, self.password) = (title, origins, username, password)
        (self.totp, self.notes, self.createdAt, self.lastModifiedAt) = (totp, notes, createdAt, lastModifiedAt)
    }
    public var description: String {
        "CXFImportedLogin(origin: \(origins.first ?? ""), username: \(username), hasPassword: \(password != nil), hasTOTP: \(totp != nil))"
    }
    public var debugDescription: String { description }
}

/// Portable decoded passkey from a CXF batch. Private keys are omitted from `description` / `debugDescription`.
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
        credentialID: Data, rpId: String, userName: String, userDisplayName: String, userHandle: Data,
        privateKeyData: Data, hasHMACSecretExtension: Bool = false, hasLargeBlobExtension: Bool = false,
        createdAt: Date? = nil
    ) {
        self.credentialID = credentialID
        self.rpId = rpId.lowercased()
        (self.userName, self.userDisplayName, self.userHandle, self.privateKeyData) = (
            userName, userDisplayName, userHandle, privateKeyData
        )
        (self.hasHMACSecretExtension, self.hasLargeBlobExtension, self.createdAt) = (
            hasHMACSecretExtension, hasLargeBlobExtension, createdAt
        )
    }
    public var description: String {
        "CXFImportedPasskey(rpId: \(rpId), userName: \(userName), credentialID: \(VaultBase64URL.encode(credentialID)), key: <redacted>)"
    }
    public var debugDescription: String { description }
}

/// One item as the exporting app sent it. Titles are omitted from `description` / `debugDescription`.
public struct CXFImportedItem: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let title: String
    public let logins: [CXFImportedLogin]
    public let passkeys: [CXFImportedPasskey]
    public let omissions: [CXFOmission]
    public init(
        title: String, logins: [CXFImportedLogin] = [], passkeys: [CXFImportedPasskey] = [],
        omissions: [CXFOmission] = []
    ) { (self.title, self.logins, self.passkeys, self.omissions) = (title, logins, passkeys, omissions) }
    public var description: String {
        "CXFImportedItem(logins: \(logins.count), passkeys: \(passkeys.count), omissions: \(omissions.map(\.id)))"
    }
    public var debugDescription: String { description }
}

/// Complete decoded Credential Exchange batch, one entry for every item the exporting app sent.
public struct CXFImportBatch: Equatable, Sendable {
    public let exporterDisplayName: String
    public let items: [CXFImportedItem]
    public init(exporterDisplayName: String, items: [CXFImportedItem]) {
        (self.exporterDisplayName, self.items) = (exporterDisplayName, items)
    }
}

/// Existing passkey identity key (`rpId` + `credentialID`) for passkey deduplication.
public struct CXFExistingPasskeyKey: Equatable, Hashable, Sendable {
    public let rpId: String
    public let credentialID: Data
    public init(rpId: String, credentialID: Data) { (self.rpId, self.credentialID) = (rpId.lowercased(), credentialID) }
}

// MARK: - Importer

/// Decodes Apple Passwords / FIDO Credential Exchange Format (CXF) payloads via `ASCredentialImportManager`.
public enum OhmVaultCXFImporter {
    // MARK: - Actions - Activity & Manager

    @available(macOS 26.0, iOS 26.0, *)
    public static func importToken(from activity: NSUserActivity) -> UUID? {
        #if canImport(AuthenticationServices)
            guard activity.activityType == ASCredentialExchangeActivity,
                let raw = activity.userInfo?[ASCredentialImportToken]
            else { return nil }
            switch raw {
            case let uuid as UUID: return uuid
            case let nsUUID as NSUUID: return nsUUID as UUID
            case let str as String: return UUID(uuidString: str)
            default: return nil
            }
        #else
            return nil
        #endif
    }

    @available(macOS 26.0, iOS 26.0, *)
    public static func importFromSystem(token: UUID) async throws -> CXFImportBatch {
        #if canImport(AuthenticationServices)
            return decode(try await ASCredentialImportManager().importCredentials(token: token))
        #else
            throw OhmVaultError.unsupportedPlatform
        #endif
    }

    // MARK: - Actions - ASExportedCredentialData Decoding

    #if canImport(AuthenticationServices)
        @available(macOS 26.0, iOS 26.0, *)
        public static func decode(_ exported: ASExportedCredentialData) -> CXFImportBatch {
            CXFImportBatch(
                exporterDisplayName: exported.exporterDisplayName,
                items: exported.accounts.flatMap(\.items).map(decode))
        }

        @available(macOS 26.0, iOS 26.0, *)
        private static func decode(_ item: ASImportableItem) -> CXFImportedItem {
            var signIns: [(username: String, password: String)] = []
            var codes: [ASImportableCredential.TOTP] = []
            var notes: [String] = []
            var passkeys: [CXFImportedPasskey] = []
            var omissions: Set<CXFOmission> = []
            var networkName: String?

            for credential in item.credentials {
                switch credential {
                case .basicAuthentication(let basic):
                    signIns.append((basic.userName?.value ?? "", basic.password?.value ?? ""))
                case .generatedPassword(let generated): signIns.append(("", generated.password))
                case .totp(let code): codes.append(code)
                case .note(let note):
                    let text = note.content.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { notes.append(text) }
                case .passkey(let passkey):
                    guard let imported = decode(passkey, createdAt: item.created) else {
                        omissions.insert(.unsupportedPasskey)
                        continue
                    }
                    passkeys.append(imported)
                    if imported.hasHMACSecretExtension || imported.hasLargeBlobExtension {
                        omissions.insert(.passkeyData)
                    }
                case .wifi(let network):
                    networkName = network.ssid?.value
                    omissions.insert(.wifiNetwork)
                default: omissions.insert(.otherKind)
                }
            }

            let configurations = codes.map { configuration($0, item: item, username: signIns.first?.username) }
            if configurations.contains(where: { $0 == nil }) { omissions.insert(.unsupportedCode) }
            let usableCodes = configurations.compactMap(\.self)
            if usableCodes.count > 1 { omissions.insert(.extraCode) }
            if signIns.isEmpty, let code = codes.first, !usableCodes.isEmpty {
                signIns.append((code.userName ?? "", ""))
            }
            var sites = websites(from: item.scope?.urls ?? [])
            if sites.isEmpty, let passkey = passkeys.first { sites = ["https://\(passkey.rpId)"] }
            let noteText = notes.isEmpty ? nil : notes.joined(separator: "\n\n")
            let logins = signIns.enumerated().compactMap { index, signIn -> CXFImportedLogin? in
                let code = index == 0 ? usableCodes.first : nil
                guard !signIn.password.isEmpty || code != nil else {
                    omissions.insert(.noPassword)
                    return nil
                }
                guard !sites.isEmpty else {
                    omissions.insert(.noWebsite)
                    return nil
                }
                return CXFImportedLogin(
                    title: item.title, origins: sites, username: signIn.username,
                    password: signIn.password.isEmpty ? nil : signIn.password, totp: code,
                    notes: index == 0 ? noteText : nil, createdAt: item.created, lastModifiedAt: item.lastModified)
            }
            if noteText != nil, logins.isEmpty { omissions.insert(.noteOnly) }
            if logins.isEmpty, passkeys.isEmpty, omissions.isEmpty { omissions.insert(.noPassword) }
            let candidates = [
                item.title, networkName, item.scope?.urls.first?.host, signIns.first?.username, passkeys.first?.rpId,
            ]
            let title = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            return CXFImportedItem(
                title: title ?? "", logins: logins, passkeys: passkeys, omissions: omissions.sorted())
        }

        @available(macOS 26.0, iOS 26.0, *)
        private static func decode(
            _ passkey: ASImportableCredential.Passkey, createdAt: Date?
        ) -> CXFImportedPasskey? {
            guard !passkey.credentialID.isEmpty, !passkey.relyingPartyIdentifier.isEmpty,
                (try? OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: passkey.key)) != nil
            else { return nil }
            var hasHMAC = false
            var hasLargeBlob = false
            if #available(macOS 26.4, iOS 26.4, *) {
                hasHMAC = passkey.fido2Extensions?.hmacCredentials != nil
                hasLargeBlob = passkey.fido2Extensions?.largeBlob != nil
            }
            return CXFImportedPasskey(
                credentialID: passkey.credentialID, rpId: passkey.relyingPartyIdentifier, userName: passkey.userName,
                userDisplayName: passkey.userDisplayName.isEmpty ? passkey.userName : passkey.userDisplayName,
                userHandle: passkey.userHandle, privateKeyData: passkey.key, hasHMACSecretExtension: hasHMAC,
                hasLargeBlobExtension: hasLargeBlob, createdAt: createdAt)
        }

        @available(macOS 26.0, iOS 26.0, *)
        private static func configuration(
            _ code: ASImportableCredential.TOTP, item: ASImportableItem, username: String?
        ) -> VaultTOTPConfiguration? {
            let algorithm: VaultTOTPConfiguration.Algorithm
            switch code.algorithm {
            case .sha1: algorithm = .sha1
            case .sha256: algorithm = .sha256
            case .sha512: algorithm = .sha512
            @unknown default: return nil
            }
            return try? VaultTOTPConfiguration(
                secret: code.secret, algorithm: algorithm, digits: Int(code.digits), period: Int(code.period),
                issuer: code.issuer ?? (item.title.isEmpty ? nil : item.title), accountName: code.userName ?? username)
        }

        @available(macOS 26.0, iOS 26.0, *)
        public static func decodeJSON(_ data: Data) throws -> CXFImportBatch {
            decode(try JSONDecoder().decode(ASExportedCredentialData.self, from: data))
        }
    #endif

    // MARK: - Actions - Websites

    /// Unique origins from `urls`, HTTPS first. Scheme-less addresses such as `example.com` are accepted too.
    static func websites(from urls: [URL]) -> [String] {
        var https: [String] = []
        var other: [String] = []
        var seen: Set<String> = []
        for origin in urls.compactMap(origin(of:)) where seen.insert(origin).inserted {
            if origin.hasPrefix("https:") { https.append(origin) } else { other.append(origin) }
        }
        return https + other
    }

    private static func origin(of url: URL) -> String? {
        let scheme = url.scheme?.lowercased()
        if scheme == nil || scheme?.contains(".") == true {
            let address = url.absoluteString
            guard !address.hasPrefix("/"), let typed = URL(string: "https://\(address)"),
                typed.host?.contains(".") == true
            else { return nil }
            return origin(of: typed)
        }
        guard let scheme, scheme == "https" || scheme == "http", let host = url.host?.lowercased(), !host.isEmpty
        else { return nil }
        let renderedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard let port = url.port, port != (scheme == "https" ? 443 : 80) else { return "\(scheme)://\(renderedHost)" }
        return "\(scheme)://\(renderedHost):\(port)"
    }
}
