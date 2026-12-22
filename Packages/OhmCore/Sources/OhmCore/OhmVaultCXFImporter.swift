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

    /// Every website the login signs in to, the one it was saved for first.
    public var origins: [String] { [origin] + additionalOrigins }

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

/// One item as the exporting app sent it: the logins and passkeys in it that a vault can hold, and what
/// is in it that a vault can't. An item is the unit an import accounts for.
public struct CXFImportedItem: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// What the person calls the item, shown on screen only.
    public let title: String
    public let logins: [CXFImportedLogin]
    public let passkeys: [CXFImportedPasskey]
    public let omissions: [CXFOmission]

    public init(
        title: String,
        logins: [CXFImportedLogin] = [],
        passkeys: [CXFImportedPasskey] = [],
        omissions: [CXFOmission] = []
    ) {
        self.title = title
        self.logins = logins
        self.passkeys = passkeys
        self.omissions = omissions
    }

    /// Leaves the title out, so no log names what the person keeps.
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
        self.exporterDisplayName = exporterDisplayName
        self.items = items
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

// MARK: - Importer

/// Decodes Apple Passwords / FIDO Credential Exchange Format (CXF) payloads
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
        /// Decodes an `ASExportedCredentialData` payload into one entry for each item it holds.
        @available(macOS 26.0, iOS 26.0, *)
        public static func decode(_ exported: ASExportedCredentialData) -> CXFImportBatch {
            CXFImportBatch(
                exporterDisplayName: exported.exporterDisplayName,
                items: exported.accounts.flatMap(\.items).map(decode)
            )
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
                case .generatedPassword(let generated):
                    signIns.append(("", generated.password))
                case .totp(let code):
                    codes.append(code)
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
                default:
                    omissions.insert(.otherKind)
                }
            }

            let configurations = codes.map { code in
                configuration(code, item: item, username: signIns.first?.username)
            }
            if configurations.contains(where: { $0 == nil }) { omissions.insert(.unsupportedCode) }
            let usableCodes = configurations.compactMap(\.self)
            if usableCodes.count > 1 { omissions.insert(.extraCode) }
            // A code of its own still names the account it is for.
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
                guard let origin = sites.first else {
                    omissions.insert(.noWebsite)
                    return nil
                }
                return CXFImportedLogin(
                    itemID: item.id,
                    title: item.title,
                    origin: origin,
                    additionalOrigins: Array(sites.dropFirst()),
                    username: signIn.username,
                    password: signIn.password.isEmpty ? nil : signIn.password,
                    totp: code,
                    notes: index == 0 ? noteText : nil,
                    createdAt: item.created,
                    lastModifiedAt: item.lastModified
                )
            }
            // A note goes with the login it is about, and a passkey keeps none.
            if noteText != nil, logins.isEmpty { omissions.insert(.noteOnly) }
            if logins.isEmpty, passkeys.isEmpty, omissions.isEmpty { omissions.insert(.noPassword) }

            let candidates = [
                item.title, networkName, item.scope?.urls.first?.host, signIns.first?.username,
                passkeys.first?.rpId,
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
            guard !passkey.credentialID.isEmpty,
                !passkey.relyingPartyIdentifier.isEmpty,
                (try? OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: passkey.key)) != nil
            else { return nil }
            var hasHMAC = false
            var hasLargeBlob = false
            if #available(macOS 26.4, iOS 26.4, *) {
                hasHMAC = passkey.fido2Extensions?.hmacCredentials != nil
                hasLargeBlob = passkey.fido2Extensions?.largeBlob != nil
            }
            return CXFImportedPasskey(
                credentialID: passkey.credentialID,
                rpId: passkey.relyingPartyIdentifier,
                userName: passkey.userName,
                userDisplayName: passkey.userDisplayName.isEmpty ? passkey.userName : passkey.userDisplayName,
                userHandle: passkey.userHandle,
                privateKeyData: passkey.key,
                hasHMACSecretExtension: hasHMAC,
                hasLargeBlobExtension: hasLargeBlob,
                createdAt: createdAt
            )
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
                secret: code.secret,
                algorithm: algorithm,
                digits: Int(code.digits),
                period: Int(code.period),
                issuer: code.issuer ?? (item.title.isEmpty ? nil : item.title),
                accountName: code.userName ?? username
            )
        }

        /// Decodes JSON-encoded `ASExportedCredentialData` bytes into a normalized batch.
        @available(macOS 26.0, iOS 26.0, *)
        public static func decodeJSON(_ data: Data) throws -> CXFImportBatch {
            let exported = try JSONDecoder().decode(ASExportedCredentialData.self, from: data)
            return decode(exported)
        }
    #endif

    // MARK: - Actions - Websites

    /// The websites `urls` name as origins, each once, with HTTPS ones first because only those are
    /// ever filled. An address saved without its scheme, such as `example.com`, is one too.
    static func websites(from urls: [URL]) -> [String] {
        var origins: [String] = []
        for origin in urls.compactMap(origin(of:)) where !origins.contains(origin) { origins.append(origin) }
        return origins.filter { $0.hasPrefix("https:") } + origins.filter { !$0.hasPrefix("https:") }
    }

    private static func origin(of url: URL) -> String? {
        let scheme = url.scheme?.lowercased()
        // `example.com:8080` parses with `example.com` as its scheme.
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
        guard let port = url.port, port != (scheme == "https" ? 443 : 80) else {
            return "\(scheme)://\(renderedHost)"
        }
        return "\(scheme)://\(renderedHost):\(port)"
    }
}
