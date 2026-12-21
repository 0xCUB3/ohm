import Foundation
import OhmCore

// MARK: - Pairing Ceremony, QR Universal Link, 6-Digit Code & Universal Paste Parser

/// Short-lived pairing invite encoded into a QR universal link (`ohm://pair?...`) or copied as a meeting-style link.
public struct DeviceInvitePayload: Codable, Sendable, Equatable {
    public let version: Int
    public let hostID: UUID
    public let hostName: String
    public let hostKind: DeviceKind
    public let fingerprint: String
    public let publicKeyBase64: String
    /// 6-digit human-readable code (mixed into Noise PSK; expires in 2 minutes, max 3 attempts).
    public let code: String
    /// High-entropy 128-bit secret embedded in QR/invite links (also mixed into PSK).
    public let secretHex: String
    /// Legacy-compatible routes (`bonjourLAN`, `tailscaleHTTPS`, `directURL`).
    public let routes: [LinkRoute]
    /// Additional newer route kinds (such as `tailscaleTCP`) ignored by older decoders.
    public let extraRoutes: [LinkRoute]?
    public let expiresAt: Date

    private struct LenientRoute: Decodable {
        let route: LinkRoute?
        init(from decoder: Decoder) {
            self.route = try? LinkRoute(from: decoder)
        }
    }

    public init(
        hostID: UUID,
        hostName: String,
        hostKind: DeviceKind,
        fingerprint: String,
        publicKeyData: Data,
        code: String,
        secretHex: String,
        routes: [LinkRoute],
        expiresAt: Date
    ) {
        self.version = 1
        self.hostID = hostID
        self.hostName = hostName
        self.hostKind = hostKind
        self.fingerprint = fingerprint
        self.publicKeyBase64 = publicKeyData.base64EncodedString()
        self.code = code
        self.secretHex = secretHex
        let legacy = routes.filter { $0.kind != .tailscaleTCP }
        let extra = routes.filter { $0.kind == .tailscaleTCP }
        self.routes = legacy
        self.extraRoutes = extra.isEmpty ? nil : extra
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        hostID = try c.decode(UUID.self, forKey: .hostID)
        hostName = try c.decode(String.self, forKey: .hostName)
        hostKind = try c.decode(DeviceKind.self, forKey: .hostKind)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        publicKeyBase64 = try c.decode(String.self, forKey: .publicKeyBase64)
        code = try c.decode(String.self, forKey: .code)
        secretHex = try c.decode(String.self, forKey: .secretHex)
        let decodedLegacy = try c.decodeIfPresent([LenientRoute].self, forKey: .routes) ?? []
        routes = decodedLegacy.compactMap(\.route)
        let decodedExtra = try c.decodeIfPresent([LenientRoute].self, forKey: .extraRoutes)?.compactMap(\.route)
        extraRoutes = (decodedExtra?.isEmpty == false) ? decodedExtra : nil
        expiresAt = try c.decode(Date.self, forKey: .expiresAt)
    }

    /// All routes advertised by this invite, combining legacy and newer route kinds.
    public var allRoutes: [LinkRoute] {
        routes + (extraRoutes ?? [])
    }

    public var formattedCode: String {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { return code }
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    public var preSharedSecretData: Data {
        Data("ohm-psk:\(code.filter(\.isNumber)):\(secretHex)".utf8)
    }

    /// Pairing PSK when typing ONLY the 6-digit code manually (AirPlay style on a second Mac).
    public static func codeOnlyPSK(_ rawCode: String) -> Data {
        Data("ohm-code:\(rawCode.filter(\.isNumber))".utf8)
    }

    public func isExpired(now: Date = Date()) -> Bool {
        now >= expiresAt
    }

    /// Universal link encoded into QR codes and `"Copy Invite Link"`.
    public func toUniversalURL() -> URL? {
        guard let json = try? JSONEncoder().encode(self) else { return nil }
        let b64 = json.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var comps = URLComponents()
        comps.scheme = "ohm"
        comps.host = "pair"
        comps.queryItems = [URLQueryItem(name: "d", value: b64)]
        return comps.url
    }

    public static func fromUniversalURL(_ url: URL) -> DeviceInvitePayload? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
            (comps.scheme?.lowercased() == "ohm" && comps.host?.lowercased() == "pair")
                || (comps.host?.lowercased() == "pair.ohm.app"),
            let raw = comps.queryItems?.first(where: { $0.name == "d" })?.value
        else {
            return nil
        }
        var b64 =
            raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64.append("=") }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONDecoder().decode(DeviceInvitePayload.self, from: data)
    }
}

/// Manages one active pairing ceremony on the host with strict 2-minute TTL and 3-attempt lockout.
public struct ActivePairingCeremony: Sendable, Equatable {
    public let invite: DeviceInvitePayload
    /// Host-local policy flag: when true, a peer completing this ceremony is granted peer sync.
    public let grantsPeerSync: Bool
    /// Host-local initial access level granted to a peer completing this ceremony.
    public let grantedScope: DeviceLinkScope
    public private(set) var failedAttempts: Int = 0
    public static let maxAttempts = 3
    public static let defaultTTL: TimeInterval = 120

    public init(
        identity: DeviceIdentity,
        routes: [LinkRoute],
        grantsPeerSync: Bool = false,
        grantedScope: DeviceLinkScope = .approve,
        now: Date = Date(),
        ttl: TimeInterval = defaultTTL
    ) {
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        let secretBytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let secretHex = secretBytes.map { String(format: "%02x", $0) }.joined()
        self.grantsPeerSync = grantsPeerSync
        self.grantedScope = grantedScope
        self.invite = DeviceInvitePayload(
            hostID: identity.deviceID,
            hostName: identity.name,
            hostKind: identity.kind,
            fingerprint: identity.fingerprint,
            publicKeyData: identity.publicKeyData,
            code: code,
            secretHex: secretHex,
            routes: routes,
            expiresAt: now.addingTimeInterval(ttl)
        )
    }

    public mutating func validateCode(_ rawInput: String, now: Date = Date()) throws {
        if invite.isExpired(now: now) {
            throw DeviceLinkError.pairingExpired
        }
        if failedAttempts >= Self.maxAttempts {
            throw DeviceLinkError.pairingLockedOut
        }
        let cleaned = rawInput.filter(\.isNumber)
        if cleaned != invite.code {
            failedAttempts += 1
            if failedAttempts >= Self.maxAttempts {
                throw DeviceLinkError.pairingLockedOut
            }
            throw DeviceLinkError.handshakeFailed("wrong 6-digit code")
        }
    }
}

/// One power-user input field (and omnibar detector) that understands invite links, Tailscale HTTPS URLs,
/// LAN/WSS addresses, or bare 6-digit AirPlay-style pairing codes.
public enum ParsedLinkInput: Sendable, Equatable {
    case invite(DeviceInvitePayload)
    case directRoute(LinkRoute)
    case pairingCode(String)
}

public enum UniversalLinkInputParser {
    public static func parse(_ raw: String) -> ParsedLinkInput? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Bare 6-digit pairing code ("482 917" or "482917")
        let digits = trimmed.filter(\.isNumber)
        let nonDigitNonSpace = trimmed.filter { !$0.isNumber && !$0.isWhitespace && $0 != "-" }
        if digits.count == 6 && nonDigitNonSpace.isEmpty {
            return .pairingCode(digits)
        }

        // 2. Universal invite link (`ohm://pair?d=...` or `https://pair.ohm.app/?d=...`)
        if let url = URL(string: trimmed), let invite = DeviceInvitePayload.fromUniversalURL(url) {
            return .invite(invite)
        }

        // 3. Direct Tailscale HTTPS or LAN/WSS address (`https://mini.tailnet.ts.net`, `wss://...`, `192.168.1.24:8443`)
        let candidateStr = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidateStr),
            let scheme = url.scheme?.lowercased(),
            ["https", "http", "wss", "ws"].contains(scheme),
            let host = url.host?.lowercased(), !host.isEmpty
        else {
            return nil
        }
        if host.hasSuffix(".ts.net") || host.hasSuffix(".tailscale.net") {
            return .directRoute(LinkRoute(kind: .tailscaleHTTPS, endpoint: url.absoluteString, port: url.port))
        }
        if host.hasSuffix(".local") || host == "localhost" || host == "127.0.0.1" || host.hasPrefix("192.168.")
            || host.hasPrefix("10.")
        {
            return .directRoute(LinkRoute(kind: .bonjourLAN, endpoint: host, port: url.port ?? 48_921))
        }
        if scheme == "https" || scheme == "wss" {
            return .directRoute(LinkRoute(kind: .directURL, endpoint: url.absoluteString, port: url.port))
        }
        return nil
    }
}
