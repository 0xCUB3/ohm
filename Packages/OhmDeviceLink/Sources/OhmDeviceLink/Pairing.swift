import Foundation
import OhmCore

// MARK: - Invite Link & Paste Parser

/// Short-lived pairing invite encoded into a QR universal link (`ohm://pair?...`) or copied as a meeting-style link.
public struct DeviceInvitePayload: Codable, Sendable, Equatable {
    public let version: Int
    public let hostID: UUID
    public let hostName: String
    public let hostKind: DeviceKind
    public let fingerprint: String
    public let publicKeyBase64: String
    /// Empty in links this build makes. Older builds can't read a link without
    /// it, and mix the digits of their own links into the secret.
    public let code: String
    /// The 128-bit secret only the link carries.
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
        self.code = ""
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

    public var preSharedSecretData: Data {
        Data("ohm-psk:\(code.filter(\.isNumber)):\(secretHex)".utf8)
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

/// One invite link a Mac waits for, good once and for two minutes.
public struct ActivePairingCeremony: Sendable, Equatable {
    public let invite: DeviceInvitePayload
    /// Host-local policy flag: when true, a peer completing this ceremony is granted peer sync.
    public let grantsPeerSync: Bool
    /// Host-local initial access level granted to a peer completing this ceremony.
    public let grantedScope: DeviceLinkScope
    public static let defaultTTL: TimeInterval = 120

    public init(
        identity: DeviceIdentity,
        routes: [LinkRoute],
        grantsPeerSync: Bool = false,
        grantedScope: DeviceLinkScope = .approve,
        now: Date = Date(),
        ttl: TimeInterval = defaultTTL
    ) {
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
            secretHex: secretHex,
            routes: routes,
            expiresAt: now.addingTimeInterval(ttl)
        )
    }
}

/// What pasted text names: an invite link, or a Tailscale HTTPS, LAN or WSS address.
public enum ParsedLinkInput: Sendable, Equatable {
    case invite(DeviceInvitePayload)
    case directRoute(LinkRoute)
}

public enum UniversalLinkInputParser {
    public static func parse(_ raw: String) -> ParsedLinkInput? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Universal invite link (`ohm://pair?d=...` or `https://pair.ohm.app/?d=...`)
        if let url = URL(string: trimmed), let invite = DeviceInvitePayload.fromUniversalURL(url) {
            return .invite(invite)
        }

        // 2. Direct Tailscale HTTPS or LAN/WSS address (`https://mini.tailnet.ts.net`, `wss://...`, `192.168.1.24:8443`)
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
