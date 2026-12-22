import CryptoKit
import Foundation

#if canImport(AuthenticationServices)
    import AuthenticationServices
#endif

// MARK: - Types

/// A login on its way to another app. Its secrets stay out of `description`.
public struct CXFExportedLogin: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let id: UUID
    public let title: String
    public let origins: [String]
    public let username: String
    public let password: String
    public let codeLink: String?
    public let notes: String
    public let createdAt: Date
    public let lastModifiedAt: Date

    public init(
        id: UUID, title: String, origins: [String], username: String, password: String, codeLink: String?,
        notes: String, createdAt: Date, lastModifiedAt: Date
    ) {
        self.id = id
        self.title = title
        self.origins = origins
        self.username = username
        self.password = password
        self.codeLink = codeLink
        self.notes = notes
        self.createdAt = createdAt
        self.lastModifiedAt = lastModifiedAt
    }

    public var description: String {
        "CXFExportedLogin(origins: \(origins.count), hasPassword: \(!password.isEmpty), hasCode: \(codeLink != nil))"
    }

    public var debugDescription: String { description }
}

/// What an export hands over, in counts and the titles of what stayed behind. Shown, never logged.
public struct CXFExportReport: Sendable {
    public internal(set) var passwords = 0
    public internal(set) var codes = 0
    public internal(set) var passkeys = 0
    public internal(set) var leftOut: [CXFImportReport.LeftOut] = []

    mutating func leaveOut(_ omission: CXFOmission, of title: String, isPartial: Bool) {
        leftOut.append(.init(id: leftOut.count, title: title, omission: omission, isPartial: isPartial))
    }
}

/// The logins and passkeys an export hands to the system in the Credential Exchange format. The format
/// has no place for who may use a login, when it was last used, a passkey's use count, or the sign-in
/// dialog an HTTP password answers.
public struct CXFExportBatch: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    // MARK: - Static Variables

    /// The domain Ohm goes by among the apps that exchange credentials.
    public static let exporterRelyingPartyIdentifier = "ohm.app"

    // MARK: - Variables

    public let accountID: UUID
    public let accountName: String
    public let logins: [CXFExportedLogin]
    public let passkeys: [VaultPasskeyRecord]
    public let report: CXFExportReport

    public var isEmpty: Bool { logins.isEmpty && passkeys.isEmpty }

    public var description: String { "CXFExportBatch(logins: \(logins.count), passkeys: \(passkeys.count))" }

    public var debugDescription: String { description }

    // MARK: - Initializers

    /// Keeps the passkeys whose keys the format can carry, each as PKCS#8, and reports the rest.
    public init(accountID: UUID, accountName: String, logins: [CXFExportedLogin], passkeys: [VaultPasskeyRecord]) {
        var report = CXFExportReport()
        for login in logins {
            if !login.password.isEmpty { report.passwords += 1 }
            guard let link = login.codeLink else { continue }
            if VaultTOTPConfiguration(otpauthURI: link) != nil {
                report.codes += 1
            } else {
                report.leaveOut(.unsupportedCode, of: login.title, isPartial: true)
            }
        }
        self.passkeys = passkeys.compactMap { record in
            guard let key = try? OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: record.privateKeyData)
            else {
                report.leaveOut(.unsupportedPasskey, of: record.metadata.rpId, isPartial: false)
                return nil
            }
            if record.metadata.hasHMACSecretExtension || record.metadata.hasLargeBlobExtension {
                report.leaveOut(.passkeyData, of: record.metadata.rpId, isPartial: true)
            }
            report.passkeys += 1
            return VaultPasskeyRecord(metadata: record.metadata, privateKeyData: key.derRepresentation)
        }
        self.accountID = accountID
        self.accountName = accountName
        self.logins = logins
        self.report = report
    }

    // MARK: - Actions - Encoding

    #if canImport(AuthenticationServices)
        /// The batch as the system hands it to the app the person chose.
        @available(macOS 26.0, iOS 26.0, *)
        public func encoded(
            as version: ASExportedCredentialData.FormatVersion, exporterDisplayName: String, at date: Date = Date()
        ) -> ASExportedCredentialData {
            ASExportedCredentialData(
                accounts: [
                    ASImportableAccount(
                        id: Self.identifier(accountID), userName: accountName, email: "", collections: [],
                        items: logins.map(item(for:)) + passkeys.map(item(for:)))
                ],
                formatVersion: version,
                exporterRelyingPartyIdentifier: Self.exporterRelyingPartyIdentifier,
                exporterDisplayName: exporterDisplayName,
                timestamp: date)
        }

        @available(macOS 26.0, iOS 26.0, *)
        private func item(for login: CXFExportedLogin) -> ASImportableItem {
            var credentials: [ASImportableCredential] = []
            if !login.password.isEmpty || !login.username.isEmpty {
                credentials.append(
                    .basicAuthentication(
                        .init(
                            userName: login.username.isEmpty
                                ? nil : .init(id: nil, fieldType: .string, value: login.username),
                            password: login.password.isEmpty
                                ? nil : .init(id: nil, fieldType: .concealedString, value: login.password))))
            }
            if let code = login.codeLink.flatMap(VaultTOTPConfiguration.init(otpauthURI:)) {
                credentials.append(.totp(Self.code(code, username: login.username)))
            }
            if !login.notes.isEmpty {
                credentials.append(.note(.init(content: .init(id: nil, fieldType: .string, value: login.notes))))
            }
            return ASImportableItem(
                id: Self.identifier(login.id), created: login.createdAt, lastModified: login.lastModifiedAt,
                title: login.title, scope: .init(urls: login.origins.compactMap(URL.init(string:))),
                credentials: credentials)
        }

        @available(macOS 26.0, iOS 26.0, *)
        private func item(for passkey: VaultPasskeyRecord) -> ASImportableItem {
            let metadata = passkey.metadata
            return ASImportableItem(
                id: Self.identifier(metadata.id), created: metadata.createdAt, lastModified: metadata.createdAt,
                title: metadata.rpId,
                scope: .init(urls: [URL(string: "https://\(metadata.rpId)")].compactMap(\.self)),
                credentials: [
                    .passkey(
                        .init(
                            credentialID: metadata.credentialID, relyingPartyIdentifier: metadata.rpId,
                            userName: metadata.userName, userDisplayName: metadata.userDisplayName,
                            userHandle: metadata.userHandle, key: passkey.privateKeyData))
                ])
        }

        @available(macOS 26.0, iOS 26.0, *)
        private static func code(_ code: VaultTOTPConfiguration, username: String) -> ASImportableCredential.TOTP {
            let algorithm: ASImportableCredential.TOTP.Algorithm =
                switch code.algorithm {
                case .sha1: .sha1
                case .sha256: .sha256
                case .sha512: .sha512
                }
            return .init(
                secret: code.secret, period: UInt16(code.period), digits: UInt16(code.digits),
                userName: code.accountName ?? (username.isEmpty ? nil : username), algorithm: algorithm,
                issuer: code.issuer)
        }

        private static func identifier(_ id: UUID) -> Data { withUnsafeBytes(of: id.uuid) { Data($0) } }
    #endif
}
