import CryptoKit
import Darwin
import Foundation

// MARK: - Types

/// Controls whether an AI agent (Ask thread or `ohm` CLI) may use a vault credential.
public enum VaultAgentPolicy: String, Codable, Hashable, Sendable, CaseIterable, Comparable {
    /// Agents can never fill or sign with this credential.
    case never
    /// Agents must obtain native confirmation (Touch ID / inline approval) before each use.
    case ask
    /// Agents may fill or sign autonomously while the Mac is unlocked.
    case whileUnlocked = "while_unlocked"
    /// Explicit opt-in allowing autonomous agent use.
    case always

    public var title: String {
        switch self {
        case .never: "Never"
        case .ask: "Ask"
        case .whileUnlocked: "While Unlocked"
        case .always: "Always"
        }
    }

    public var summary: String {
        switch self {
        case .never: "Agents can’t use saved passwords."
        case .ask: "Agents ask you before each use."
        case .whileUnlocked: "Agents can use saved passwords while your device is unlocked."
        case .always: "Agents fill passwords, verification codes and passkeys without asking."
        }
    }

    /// Whether `left` lets agents do less than `right`.
    public static func < (left: Self, right: Self) -> Bool {
        (allCases.firstIndex(of: left) ?? 0) < (allCases.firstIndex(of: right) ?? 0)
    }

    public var isBlocked: Bool { self == .never }
    public var requiresConfirmation: Bool { self == .ask }
}

/// Errors thrown by Ohm Vault operations, policy gates, and virtual passkey signing.
public enum OhmVaultError: Error, Equatable, Sendable, LocalizedError {
    case privateSpaceBlocked
    case lockedSpaceBlocked
    case originMismatch(tabOrigin: String, expectedOrigin: String)
    case rpIdMismatch(rpId: String, tabOrigin: String)
    case insecureOrigin(String)
    case credentialNotFound(UUID)
    case missingSecret(String)
    case deniedByPolicy(VaultAgentPolicy)
    case deviceLocked
    case userDeclined
    /// Only the owner's touch or password at this device allows it, and they are at another one.
    case ownerElsewhere
    case invalidPrivateKey
    case invalidTOTPConfiguration
    case fillFailed(String)
    case unsupportedPlatform
    case severalAccounts([String])
    case noSavedAccount(others: [String])

    public var errorDescription: String? {
        switch self {
        case .privateSpaceBlocked: "Ohm Vault agent operations are structurally blocked in Private Spaces."
        case .lockedSpaceBlocked: "This Space is locked. Unlock it before using Ohm Vault."
        case .originMismatch(let tabOrigin, let expectedOrigin):
            "Origin mismatch: active tab (\(tabOrigin)) does not match credential origin (\(expectedOrigin))."
        case .rpIdMismatch(let rpId, let tabOrigin):
            "Relying Party ID '\(rpId)' is not valid for active tab origin '\(tabOrigin)'."
        case .insecureOrigin(let origin):
            "Ohm Vault requires HTTPS (or localhost) and refuses insecure origin '\(origin)'."
        case .credentialNotFound(let id): "No vault credential found with ID \(id.uuidString)."
        case .missingSecret(let kind): "The selected credential has no \(kind) configured."
        case .deniedByPolicy(let policy): "Agent access denied by credential policy (\(policy.rawValue))."
        case .deviceLocked: "Device is locked; 'while_unlocked' vault policy requires an unlocked session."
        case .userDeclined: "User declined the Ohm Vault confirmation request."
        case .ownerElsewhere:
            "This sign-in needs Touch ID or the password at the Mac that runs this chat, and the user wrote from another device. Tell them to send one message in Agents on that Mac, which asks them there, or to sign in on that Mac themselves."
        case .invalidPrivateKey: "Passkey private key is malformed or unsupported (expected P-256)."
        case .invalidTOTPConfiguration: "TOTP secret or parameters are invalid."
        case .fillFailed(let reason): "Could not inject credential into the page: \(reason)"
        case .unsupportedPlatform: "This vault operation requires macOS 26 / iOS 26 or later."
        case .severalAccounts(let accounts):
            "Several accounts are saved for this site: \(accounts.joined(separator: ", ")). Ask the person which one to use, then pass it as `account`."
        case .noSavedAccount(let others):
            others.isEmpty
                ? "Nothing is saved in Ohm for this site."
                : "That account isn't saved for this site. Saved: \(others.joined(separator: ", "))."
        }
    }
}

/// Result of a password Ohm made and filled. Never contains it.
public struct VaultFillResult: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let filled: [String]
    public let detail: String?
    /// The site and account it was for, which are no secrets.
    public let site: String?
    public let account: String?

    public init(ok: Bool, filled: [String], detail: String? = nil, site: String? = nil, account: String? = nil) {
        self.ok = ok
        self.filled = filled
        self.detail = detail
        self.site = site
        self.account = account
    }
}

/// Non-secret metadata for an Ohm Vault P-256 passkey. `spaceID` is the Space it was saved in, whose lock covers it.
public struct VaultPasskeyMetadata: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let spaceID: UUID
    public let credentialID: Data
    public let rpId: String
    public let userHandle: Data
    public let userName: String
    public let userDisplayName: String
    public var signCount: UInt32
    public let createdAt: Date
    public var lastUsedAt: Date?
    public var agentPolicy: VaultAgentPolicy?
    public let hasHMACSecretExtension: Bool
    public let hasLargeBlobExtension: Bool
    /// Whether the site was told, as the passkey was made, that it can be on several devices. What it was told then
    /// it is told for good, so one from before Ohm said so never claims it.
    public let isBackupEligible: Bool

    public var credentialIDBase64URL: String { VaultBase64URL.encode(credentialID) }

    public init(
        id: UUID = UUID(), spaceID: UUID, credentialID: Data, rpId: String, userHandle: Data,
        userName: String, userDisplayName: String, signCount: UInt32 = 0, createdAt: Date = Date(),
        lastUsedAt: Date? = nil, agentPolicy: VaultAgentPolicy? = nil,
        hasHMACSecretExtension: Bool = false, hasLargeBlobExtension: Bool = false,
        isBackupEligible: Bool = false
    ) {
        self.id = id
        self.spaceID = spaceID
        self.credentialID = credentialID
        self.rpId = rpId.lowercased()
        self.userHandle = userHandle
        self.userName = userName
        self.userDisplayName = userDisplayName
        self.signCount = signCount
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.agentPolicy = agentPolicy
        self.hasHMACSecretExtension = hasHMACSecretExtension
        self.hasLargeBlobExtension = hasLargeBlobExtension
        self.isBackupEligible = isBackupEligible
    }

    private enum CodingKeys: String, CodingKey {
        case id, spaceID, credentialID, rpId, userHandle, userName, userDisplayName, signCount, createdAt, lastUsedAt
        case agentPolicy, hasHMACSecretExtension, hasLargeBlobExtension, isBackupEligible
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func req<T: Decodable>(_ k: CodingKeys) throws -> T { try c.decode(T.self, forKey: k) }
        func opt<T: Decodable>(_ k: CodingKeys) throws -> T? { try c.decodeIfPresent(T.self, forKey: k) }
        self.init(
            id: try req(.id), spaceID: try req(.spaceID), credentialID: try req(.credentialID), rpId: try req(.rpId),
            userHandle: try req(.userHandle), userName: try req(.userName), userDisplayName: try req(.userDisplayName),
            signCount: try req(.signCount), createdAt: try req(.createdAt), lastUsedAt: try opt(.lastUsedAt),
            agentPolicy: try opt(.agentPolicy), hasHMACSecretExtension: try req(.hasHMACSecretExtension),
            hasLargeBlobExtension: try req(.hasLargeBlobExtension),
            isBackupEligible: try opt(.isBackupEligible) ?? false)
    }

    /// The count to sign with next, by any of the devices that hold the passkey. A site turns down a count that
    /// doesn't go up, and devices can't agree on one before each use. So a passkey that never counted goes on not
    /// counting, as synced passkeys do, and one that did counts by the clock, which every device reads alike.
    public func nextSignCount(at date: Date) -> UInt32 {
        guard signCount > 0 else { return 0 }
        return max(signCount &+ 1, UInt32(clamping: Int(date.timeIntervalSince1970)))
    }

    /// The flags of a signature: that the person is there, whether they proved who they are, and whether the
    /// passkey can be and is on other devices.
    func flags(userVerified: Bool, isBackedUp: Bool) -> UInt8 {
        var flags: UInt8 = userVerified ? 0x05 : 0x01
        if isBackupEligible { flags |= isBackedUp ? 0x18 : 0x08 }
        return flags
    }

    /// The passkey as saved in the Space `spaceID`, under the name `id`.
    public func moved(to spaceID: UUID, as id: UUID) -> VaultPasskeyMetadata {
        VaultPasskeyMetadata(
            id: id, spaceID: spaceID, credentialID: credentialID, rpId: rpId, userHandle: userHandle,
            userName: userName, userDisplayName: userDisplayName, signCount: signCount, createdAt: createdAt,
            lastUsedAt: lastUsedAt, agentPolicy: agentPolicy, hasHMACSecretExtension: hasHMACSecretExtension,
            hasLargeBlobExtension: hasLargeBlobExtension, isBackupEligible: isBackupEligible)
    }
}

/// Full passkey record pairing metadata with Keychain-stored private key bytes.
/// Deliberately does NOT conform to `Codable` so private keys never leak into JSON state or logs.
public struct VaultPasskeyRecord: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var metadata: VaultPasskeyMetadata
    /// PKCS#8 DER (or raw P-256) private key bytes kept exclusively in Keychain.
    public var privateKeyData: Data

    public init(metadata: VaultPasskeyMetadata, privateKeyData: Data) {
        self.metadata = metadata
        self.privateKeyData = privateKeyData
    }

    public var description: String {
        "VaultPasskeyRecord(id: \(metadata.id), rpId: \(metadata.rpId), userName: \(metadata.userName), privateKey: <redacted>)"
    }

    public var debugDescription: String { description }
}

// MARK: - TOTP (RFC 6238)

/// RFC 6238 Time-Based One-Time Password generator supporting SHA-1, SHA-256, and SHA-512.
/// Deliberately redacts its secret in `CustomStringConvertible`.
public struct VaultTOTPConfiguration: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Algorithm: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case sha1 = "SHA1"
        case sha256 = "SHA256"
        case sha512 = "SHA512"
    }

    private static let base32Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    public let secret: Data
    public let algorithm: Algorithm
    public let digits: Int
    public let period: Int
    public let issuer: String?
    public let accountName: String?

    public init(
        secret: Data, algorithm: Algorithm = .sha1, digits: Int = 6, period: Int = 30,
        issuer: String? = nil, accountName: String? = nil
    ) throws {
        guard !secret.isEmpty, (6...8).contains(digits), (1...300).contains(period) else {
            throw OhmVaultError.invalidTOTPConfiguration
        }
        self.secret = secret
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.issuer = issuer
        self.accountName = accountName
    }

    public init?(otpauthURI: String) {
        guard let components = URLComponents(string: otpauthURI),
            components.scheme?.lowercased() == "otpauth", components.host?.lowercased() == "totp",
            let queryItems = components.queryItems
        else { return nil }
        var secretParam: String??
        var algorithmParam: String??
        var digitsParam: String??
        var periodParam: String??
        var issuerParam: String??
        for item in queryItems {
            switch item.name.lowercased() {
            case "secret": secretParam = secretParam ?? .some(item.value)
            case "algorithm": algorithmParam = algorithmParam ?? .some(item.value)
            case "digits": digitsParam = digitsParam ?? .some(item.value)
            case "period": periodParam = periodParam ?? .some(item.value)
            case "issuer": issuerParam = issuerParam ?? .some(item.value)
            default: break
            }
        }
        guard let rawSecret = secretParam ?? nil, let decodedSecret = Self.decodeBase32(rawSecret),
            !decodedSecret.isEmpty
        else { return nil }
        let algorithm: Algorithm
        switch (algorithmParam ?? nil)?.uppercased() ?? "SHA1" {
        case "SHA1", "SHA-1": algorithm = .sha1
        case "SHA256", "SHA-256": algorithm = .sha256
        case "SHA512", "SHA-512": algorithm = .sha512
        default: return nil
        }
        let digits = (digitsParam ?? nil).flatMap(Int.init) ?? 6
        let period = (periodParam ?? nil).flatMap(Int.init) ?? 30
        guard (6...8).contains(digits), (1...300).contains(period) else { return nil }
        let label = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = label.split(separator: ":", maxSplits: 1)
        self.secret = decodedSecret
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.issuer = (issuerParam ?? nil) ?? (parts.count == 2 ? String(parts[0]) : nil)
        self.accountName = parts.count == 2 ? String(parts[1]) : (label.isEmpty ? nil : label)
    }

    /// Encodes as a canonical `otpauth://totp/...` URI for Keychain companion storage.
    public func otpauthURI() -> String {
        let encodedSecret = Self.encodeBase32(secret)
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"
        let account = (accountName ?? "account").trimmingCharacters(in: .whitespacesAndNewlines)
        var items = [URLQueryItem(name: "secret", value: encodedSecret)]
        if let issuer, !issuer.isEmpty {
            components.path = "/\(issuer):\(account)"
            items.append(URLQueryItem(name: "issuer", value: issuer))
        } else {
            components.path = "/\(account)"
        }
        if algorithm != .sha1 { items.append(URLQueryItem(name: "algorithm", value: algorithm.rawValue)) }
        if digits != 6 { items.append(URLQueryItem(name: "digits", value: String(digits))) }
        if period != 30 { items.append(URLQueryItem(name: "period", value: String(period))) }
        components.queryItems = items
        return components.string ?? "otpauth://totp/account?secret=\(encodedSecret)"
    }

    /// Computes the RFC 6238 TOTP code at `date`.
    public func generateCode(at date: Date = Date()) -> String {
        var bigEndian = (UInt64(max(0, floor(date.timeIntervalSince1970))) / UInt64(period)).bigEndian
        let key = SymmetricKey(data: secret)
        let truncated = withUnsafeBytes(of: &bigEndian) { counter in
            switch algorithm {
            case .sha1: Self.dynamicTruncate(HMAC<Insecure.SHA1>.authenticationCode(for: counter, using: key))
            case .sha256: Self.dynamicTruncate(HMAC<SHA256>.authenticationCode(for: counter, using: key))
            case .sha512: Self.dynamicTruncate(HMAC<SHA512>.authenticationCode(for: counter, using: key))
            }
        }
        var modulus: UInt32 = 1
        for _ in 0..<digits { modulus *= 10 }
        return String(format: "%0\(digits)u", truncated % modulus)
    }

    public var description: String {
        "VaultTOTPConfiguration(algorithm: \(algorithm.rawValue), digits: \(digits), period: \(period), secret: <redacted>)"
    }

    public var debugDescription: String { description }

    // MARK: - Actions - Base32 (RFC 4648)

    public static func encodeBase32(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        var output: [UInt8] = []
        output.reserveCapacity((data.count * 8 + 4) / 5)
        var buffer: UInt32 = 0
        var bitsLeft = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bitsLeft += 8
            while bitsLeft >= 5 {
                output.append(base32Alphabet[Int((buffer >> (bitsLeft - 5)) & 0x1F)])
                bitsLeft -= 5
            }
        }
        if bitsLeft > 0 { output.append(base32Alphabet[Int((buffer << (5 - bitsLeft)) & 0x1F)]) }
        return String(decoding: output, as: UTF8.self)
    }

    public static func decodeBase32(_ input: String) -> Data? {
        var output = Data()
        output.reserveCapacity(input.utf8.count * 5 / 8)
        var buffer: UInt32 = 0
        var bitsLeft = 0
        var sawChar = false
        for char in input where !char.isWhitespace && char != "-" && char != "=" {
            sawChar = true
            guard let ascii = char.asciiValue else { return nil }
            let value: UInt32
            switch ascii {
            case 65...90: value = UInt32(ascii - 65)  // A-Z
            case 97...122: value = UInt32(ascii - 97)  // a-z
            case 50...55: value = UInt32(ascii - 50 + 26)  // 2-7
            default: return nil
            }
            buffer = (buffer << 5) | value
            bitsLeft += 5
            if bitsLeft >= 8 {
                output.append(UInt8((buffer >> (bitsLeft - 8)) & 0xFF))
                bitsLeft -= 8
            }
        }
        return sawChar ? output : nil
    }

    private static func dynamicTruncate<M: ContiguousBytes>(_ mac: M) -> UInt32 {
        mac.withUnsafeBytes { bytes in
            let offset = Int(bytes[bytes.count - 1] & 0x0F)
            return (UInt32(bytes[offset] & 0x7F) << 24)
                | (UInt32(bytes[offset + 1]) << 16)
                | (UInt32(bytes[offset + 2]) << 8)
                | UInt32(bytes[offset + 3])
        }
    }
}

// MARK: - Origin & Relying Party Validation

/// Strict eTLD+1 origin and WebAuthn `rpId` verification to defend against prompt-injection credential exfiltration.
public enum VaultOriginMatcher {
    /// Normalizes a URL or host string to `scheme://host[:port]`.
    public static func canonicalOrigin(from urlString: String) -> URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), !scheme.isEmpty, url.host != nil {
            return url
        }
        if !trimmed.contains("://"), let url = URL(string: "https://\(trimmed)"), url.host != nil { return url }
        return nil
    }

    /// Returns whether `url` uses a secure web scheme (`https`, or `http` on loopback `localhost` / `127.0.0.1` / `::1`).
    public static func isSecureOrigin(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else { return false }
        return scheme == "https" || (scheme == "http" && isLoopbackHost(host))
    }

    /// Verifies that the active tab's `tabOrigin` matches a credential's bound `credentialOrigin` by strict eTLD+1.
    /// Rejects non-HTTPS non-localhost pages, cross-origin attacks (`github.com.evil.com`), and multi-tenant
    /// public-suffix siblings (`a.github.io` vs `b.github.io`).
    public static func validateOriginMatch(tabOrigin tabURLString: String, credentialOrigin credURLString: String)
        throws
    {
        let (tabURL, tabHost) = try requireSecureTabHost(tabURLString)
        guard let credURL = canonicalOrigin(from: credURLString), isSecureOrigin(credURL), let credHost = credURL.host
        else { throw OhmVaultError.originMismatch(tabOrigin: tabURLString, expectedOrigin: credURLString) }
        let normalizedTabHost = PublicSuffix.normalizedHost(tabHost)
        let normalizedCredHost = PublicSuffix.normalizedHost(credHost)
        // Loopback origins require exact host, scheme, and effective port match.
        if isNormalizedLoopbackHost(normalizedTabHost) || isNormalizedLoopbackHost(normalizedCredHost) {
            guard normalizedTabHost == normalizedCredHost,
                tabURL.scheme?.lowercased() == credURL.scheme?.lowercased(),
                effectivePort(for: tabURL) == effectivePort(for: credURL)
            else { throw OhmVaultError.originMismatch(tabOrigin: tabURLString, expectedOrigin: credURLString) }
            return
        }
        // Scheme must be HTTPS on both sides.
        guard tabURL.scheme?.lowercased() == "https", credURL.scheme?.lowercased() == "https" else {
            throw OhmVaultError.insecureOrigin(tabURLString)
        }
        let tabSite = PublicSuffix.etldPlusOne(for: normalizedTabHost)
        let credSite = PublicSuffix.etldPlusOne(for: normalizedCredHost)
        guard !tabSite.isEmpty, tabSite == credSite else {
            throw OhmVaultError.originMismatch(tabOrigin: tabURLString, expectedOrigin: credURLString)
        }
    }

    /// Non-throwing boolean wrapper for listing/filtering credentials matching an origin.
    public static func originsMatch(_ a: String, _ b: String) -> Bool {
        (try? validateOriginMatch(tabOrigin: a, credentialOrigin: b)) != nil
    }

    /// Strict exact-origin match (scheme + host + effective port) for automated agent fills.
    /// Rejects insecure origins and never permits cross-subdomain or sibling-domain matching.
    public static func matchesForAgentFill(credentialURL: URL, pageURL: URL) -> Bool {
        guard isSecureOrigin(pageURL), isSecureOrigin(credentialURL),
            let pageScheme = pageURL.scheme?.lowercased(), let credScheme = credentialURL.scheme?.lowercased(),
            let pageHost = pageURL.host, let credHost = credentialURL.host
        else { return false }
        return pageScheme == credScheme
            && PublicSuffix.normalizedHost(pageHost) == PublicSuffix.normalizedHost(credHost)
            && effectivePort(for: pageURL) == effectivePort(for: credentialURL)
    }

    /// Returns the explicit port on `url`, or the default port for `http` (80) / `https` (443).
    public static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    /// Strict WebAuthn Level 2 `rpId` check: `rpId` must equal the tab's host OR be a registrable domain suffix
    /// of the tab's host (never a bare public suffix, never cross-origin, never non-HTTPS outside localhost).
    public static func validateRPID(_ rpId: String, forTabOrigin tabURLString: String) throws {
        let (_, rawHost) = try requireSecureTabHost(tabURLString)
        let normalizedRPID = PublicSuffix.normalizedHost(rpId)
        let normalizedHost = PublicSuffix.normalizedHost(rawHost)
        guard !normalizedRPID.isEmpty, !normalizedHost.isEmpty else {
            throw OhmVaultError.rpIdMismatch(rpId: rpId, tabOrigin: tabURLString)
        }
        if isNormalizedLoopbackHost(normalizedHost) {
            guard normalizedRPID == normalizedHost else {
                throw OhmVaultError.rpIdMismatch(rpId: rpId, tabOrigin: tabURLString)
            }
            return
        }
        // Reject bare public suffixes (e.g. "com", "co.uk", "github.io") as RP IDs.
        guard normalizedRPID.contains("."),
            PublicSuffix.etldPlusOne(for: normalizedRPID) == PublicSuffix.etldPlusOne(for: normalizedHost),
            PublicSuffix.isHost(normalizedHost, orUnder: normalizedRPID)
        else { throw OhmVaultError.rpIdMismatch(rpId: rpId, tabOrigin: tabURLString) }
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        isNormalizedLoopbackHost(PublicSuffix.normalizedHost(host))
    }

    /// Whether two URLs belong to the same registrable site (loopback hosts match only when identical).
    public static func isSameSite(_ first: URL, _ second: URL) -> Bool {
        guard let a = first.host, let b = second.host else { return false }
        let normA = PublicSuffix.normalizedHost(a)
        let normB = PublicSuffix.normalizedHost(b)
        if normA == normB { return true }
        if isNormalizedLoopbackHost(normA) || isNormalizedLoopbackHost(normB) { return false }
        let siteA = PublicSuffix.etldPlusOne(for: normA)
        let siteB = PublicSuffix.etldPlusOne(for: normB)
        return !siteA.isEmpty && siteA == siteB
    }

    private static func requireSecureTabHost(_ urlString: String) throws -> (URL, String) {
        guard let url = URL(string: urlString), isSecureOrigin(url), let host = url.host else {
            throw OhmVaultError.insecureOrigin(urlString)
        }
        return (url, host)
    }

    private static func isNormalizedLoopbackHost(_ normalized: String) -> Bool {
        normalized == "localhost" || normalized.hasSuffix(".localhost") || normalized == "127.0.0.1"
            || normalized == "::1"
    }
}

// MARK: - Base64URL Helper

public enum VaultBase64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> Data? {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }
}

// MARK: - Audit Log

/// One secret-free audit record of an Ohm Vault operation.
public struct VaultAuditEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Action: String, Codable, Hashable, Sendable {
        case list
        case fillPassword = "fill_password"
        case fillTOTP = "fill_totp"
        case signPasskey = "sign_passkey"
        case createPasskey = "create_passkey"
        case importCXF = "import_cxf"
        case exportCXF = "export_cxf"
        case savePassword = "save_password"
        case useAccount = "use_account"
    }

    public enum Outcome: String, Codable, Hashable, Sendable {
        case allowed
        case denied
        case failed
    }

    public static let maxDetailCharacters = 512

    public let id: UUID
    public let timestamp: Date
    public let spaceID: UUID?
    public let origin: String
    public let rpId: String?
    public let credentialID: UUID?
    public let actor: String
    public let action: Action
    public let outcome: Outcome
    public let detail: String?

    private enum CodingKeys: String, CodingKey {
        case id, timestamp, spaceID, origin, rpId, credentialID, actor, action, outcome, detail
    }

    public init(
        id: UUID = UUID(), timestamp: Date = Date(), spaceID: UUID?, origin: String, rpId: String? = nil,
        credentialID: UUID? = nil, actor: String, action: Action, outcome: Outcome, detail: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.spaceID = spaceID
        self.origin = SecretRedactor.redact(Self.sanitizeOrigin(origin))
        self.rpId = rpId.map { SecretRedactor.redact($0) }
        self.credentialID = credentialID
        self.actor = SecretRedactor.redact(actor)
        self.action = action
        self.outcome = outcome
        self.detail = detail.map {
            let redacted = SecretRedactor.redact($0)
            return redacted.count > Self.maxDetailCharacters
                ? String(redacted.prefix(Self.maxDetailCharacters)) : redacted
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func req<T: Decodable>(_ k: CodingKeys) throws -> T { try c.decode(T.self, forKey: k) }
        func opt<T: Decodable>(_ k: CodingKeys) throws -> T? { try c.decodeIfPresent(T.self, forKey: k) }
        self.init(
            id: try req(.id), timestamp: try req(.timestamp), spaceID: try opt(.spaceID), origin: try req(.origin),
            rpId: try opt(.rpId), credentialID: try opt(.credentialID), actor: try req(.actor),
            action: try req(.action), outcome: try req(.outcome), detail: try opt(.detail))
    }

    /// Strips query strings, fragments, and embedded userinfo from URL-like audit origins.
    public static func sanitizeOrigin(_ raw: String) -> String {
        if var components = URLComponents(string: raw),
            let scheme = components.scheme, !scheme.isEmpty, let host = components.host, !host.isEmpty
        {
            components.query = nil
            components.fragment = nil
            components.user = nil
            components.password = nil
            if let sanitized = components.string { return sanitized }
        }
        return String(raw[..<(raw.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? raw.endIndex)])
    }
}

/// Append-only local audit log for every agentic vault access (zero secret values).
public actor VaultAuditLog {
    private static let maxFileBytes = 512 * 1024
    private static let compactionSlackEntries = 50

    private let fileURL: URL?
    private let maxEntries: Int
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    private var entries: [VaultAuditEntry] = []
    private var diskEntryCount = 0
    private var diskByteCount = 0

    public init(fileURL: URL? = nil, maxEntries: Int = 500) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        if let fileURL, let data = Self.readRegularFile(at: fileURL) {
            let lines = data.split(separator: 0x0A)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let loaded = lines.compactMap { try? decoder.decode(VaultAuditEntry.self, from: $0) }
            self.entries = Array(loaded.suffix(self.maxEntries))
            self.diskEntryCount = lines.count
            self.diskByteCount = data.count
        }
    }

    public func record(_ entry: VaultAuditEntry) {
        entries.append(entry)
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
        persist(entry)
    }

    public func recent(limit: Int = 100) -> [VaultAuditEntry] {
        Array(entries.suffix(max(0, limit)).reversed())
    }

    private func persist(_ entry: VaultAuditEntry) {
        guard let fileURL, let line = encodeLine(entry) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if diskEntryCount >= maxEntries + Self.compactionSlackEntries || diskByteCount + line.count > Self.maxFileBytes
        {
            compact(to: fileURL)
            return
        }
        guard line.count <= Self.maxFileBytes, Self.appendLine(line, to: fileURL) else { return }
        diskEntryCount += 1
        diskByteCount += line.count
    }

    private func compact(to fileURL: URL) {
        var encodedLines = entries.suffix(max(1, maxEntries / 2)).compactMap(encodeLine)
        var totalBytes = encodedLines.reduce(0) { $0 + $1.count }
        while !encodedLines.isEmpty && totalBytes > Self.maxFileBytes {
            totalBytes -= encodedLines.removeFirst().count
        }
        var payload = Data()
        payload.reserveCapacity(totalBytes)
        for line in encodedLines { payload.append(line) }
        guard (try? PrivateFile.replace(fileURL, with: payload)) != nil else { return }
        diskEntryCount = encodedLines.count
        diskByteCount = totalBytes
    }

    private func encodeLine(_ entry: VaultAuditEntry) -> Data? {
        guard var line = try? encoder.encode(entry) else { return nil }
        line.append(0x0A)
        return line
    }

    private static func readRegularFile(at url: URL) -> Data? {
        #if canImport(Darwin)
            let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            defer { _ = Darwin.close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
            let cap = maxFileBytes * 2
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while data.count < cap {
                let n = Darwin.read(fd, &buffer, min(buffer.count, cap - data.count))
                if n > 0 {
                    data.append(contentsOf: buffer[0..<n])
                } else if n == 0 {
                    break
                } else if errno != EINTR {
                    return nil
                }
            }
            return data
        #else
            return try? Data(contentsOf: url)
        #endif
    }

    private static func appendLine(_ line: Data, to fileURL: URL) -> Bool {
        let fd = Darwin.open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        var closed = false
        defer { if !closed { _ = Darwin.close(fd) } }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
            Darwin.fchmod(fd, 0o600) == 0, PrivateFile.writeAll(line, to: fd)
        else { return false }
        closed = true
        return Darwin.close(fd) == 0
    }
}
