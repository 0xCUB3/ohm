import Foundation

// MARK: - Modular Multi-Device Link Core Models

public enum DeviceKind: String, Codable, Sendable, Hashable, CaseIterable {
    case macBook = "macBook"
    case macDesktop = "macDesktop"
    case macStudio = "macStudio"
    case iPhone = "iPhone"
    case iPad = "iPad"

    public var symbolName: String {
        switch self {
        case .macBook: return "laptopcomputer"
        case .macDesktop: return "macmini"
        case .macStudio: return "macstudio"
        case .iPhone: return "iphone"
        case .iPad: return "ipad"
        }
    }

    public var displayLabel: String {
        switch self {
        case .macBook: return "MacBook"
        case .macDesktop: return "Mac"
        case .macStudio: return "Mac Studio"
        case .iPhone: return "iPhone"
        case .iPad: return "iPad"
        }
    }

    public var isMac: Bool {
        self == .macBook || self == .macDesktop || self == .macStudio
    }
}

/// Host-local permission scope for a linked peer. Never synced across devices so revoke is instant and local.
public enum DeviceLinkScope: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case tabsOnly = "tabsOnly"
    case approve = "approve"
    case fullControl = "fullControl"

    public var rank: Int {
        switch self {
        case .tabsOnly: return 1
        case .approve: return 2
        case .fullControl: return 3
        }
    }

    public static func < (lhs: DeviceLinkScope, rhs: DeviceLinkScope) -> Bool {
        lhs.rank < rhs.rank
    }

    public var title: String {
        switch self {
        case .tabsOnly: return "Tabs Only"
        case .approve: return "Ask Each Time"
        case .fullControl: return "Full Control"
        }
    }

    public var subtitle: String {
        switch self {
        case .tabsOnly: return "See and send open tabs"
        case .approve: return "Tabs plus Face ID / Touch ID approvals"
        case .fullControl: return "Start agents, steer browsing, open dev previews"
        }
    }

    /// Combines this device's granted scope with the host's Trust Dial so a remote turn never exceeds local authority.
    public func effectiveScope(cappedBy trustDial: TrustDialMode) -> DeviceLinkScope {
        let ceiling: DeviceLinkScope
        switch trustDial {
        case .look: ceiling = .tabsOnly
        case .ask: ceiling = .approve
        case .handsFree: ceiling = .fullControl
        }
        return self < ceiling ? self : ceiling
    }
}

/// Plain-English reach state shown in the UI — hides raw transport/IP/port plumbing.
public enum DeviceReachability: String, Codable, Sendable, Hashable {
    case nearby
    case away
    case asleep
    case unreachable

    public var displayLabel: String {
        switch self {
        case .nearby: return "Nearby"
        case .away: return "Away"
        case .asleep: return "Asleep"
        case .unreachable: return "Can't reach"
        }
    }
}

public enum LinkRouteKind: String, Codable, Sendable, Hashable {
    case bonjourLAN
    case tailscaleTCP
    case tailscaleHTTPS
    case directURL
    case cloudMailbox
}

public struct LinkRoute: Codable, Sendable, Hashable {
    public var kind: LinkRouteKind
    public var endpoint: String
    public var port: Int?
    public var serviceName: String?

    public init(kind: LinkRouteKind, endpoint: String, port: Int? = nil, serviceName: String? = nil) {
        self.kind = kind
        self.endpoint = endpoint
        self.port = port
        self.serviceName = serviceName
    }
}

/// Compact persisted identity for a paired peer. Stale approvals and other devices' tab titles
/// are intentionally kept out of this struct and live only in ephemeral `DeviceLiveState`.
public struct LinkedDevice: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var name: String
    public var kind: DeviceKind
    /// Base64url SHA-256 fingerprint of the peer's P-256 identity public key.
    public var publicKeyFingerprint: String
    /// Raw P-256 public key bytes (ANSI X9.63) for verifying the Noise-style handshake.
    public var publicKeyData: Data
    /// Host-local grant controlling what this peer may ask THIS device to do.
    public var grantedScope: DeviceLinkScope
    /// Host-local per-device opt-in allowing browser-state peer sync (Spaces, folders, tabs, history).
    public var syncGranted: Bool
    public var routes: [LinkRoute]
    public var pairedAt: Date
    public var lastSeenAt: Date

    private struct LenientRoute: Decodable {
        let route: LinkRoute?
        init(from decoder: Decoder) {
            self.route = try? LinkRoute(from: decoder)
        }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        kind: DeviceKind,
        publicKeyFingerprint: String,
        publicKeyData: Data = Data(),
        grantedScope: DeviceLinkScope,
        syncGranted: Bool = false,
        routes: [LinkRoute] = [],
        pairedAt: Date = Date(),
        lastSeenAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.publicKeyFingerprint = publicKeyFingerprint
        self.publicKeyData = publicKeyData
        self.grantedScope = grantedScope
        self.syncGranted = syncGranted
        self.routes = routes
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(DeviceKind.self, forKey: .kind)
        publicKeyFingerprint = try c.decode(String.self, forKey: .publicKeyFingerprint)
        publicKeyData = try c.decodeIfPresent(Data.self, forKey: .publicKeyData) ?? Data()
        grantedScope = try c.decode(DeviceLinkScope.self, forKey: .grantedScope)
        syncGranted = try c.decodeIfPresent(Bool.self, forKey: .syncGranted) ?? false
        let rawRoutes = try c.decodeIfPresent([LenientRoute].self, forKey: .routes) ?? []
        routes = rawRoutes.compactMap(\.route)
        pairedAt = try c.decode(Date.self, forKey: .pairedAt)
        lastSeenAt = try c.decode(Date.self, forKey: .lastSeenAt)
    }
}

/// Structural Private Space wall: `validated(...)` refuses Private Spaces and non-web schemes at the boundary.
public struct ShareableTab: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let spaceName: String
    public let title: String
    public let urlString: String
    public let isActive: Bool
    public let lastActiveAt: Date

    public static func validated(
        id: UUID = UUID(),
        spaceName: String,
        title: String,
        urlString: String,
        isPrivateSpace: Bool = false,
        isActive: Bool = false,
        lastActiveAt: Date = Date()
    ) -> ShareableTab? {
        guard !isPrivateSpace else { return nil }
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else { return nil }
        let resolvedTitle: String = {
            guard title.isEmpty else { return title }
            guard let host = url.host else { return trimmedURL }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }()
        return ShareableTab(
            id: id,
            spaceName: spaceName,
            title: resolvedTitle,
            urlString: trimmedURL,
            isActive: isActive,
            lastActiveAt: lastActiveAt
        )
    }

    public init(
        id: UUID = UUID(),
        spaceName: String,
        title: String,
        urlString: String,
        isActive: Bool = false,
        lastActiveAt: Date = Date()
    ) {
        self.id = id
        self.spaceName = spaceName
        self.title = title
        self.urlString = urlString
        self.isActive = isActive
        self.lastActiveAt = lastActiveAt
    }
}

/// Ephemeral in-memory live state for a linked peer (never persisted in snapshots).
public struct DeviceLiveState: Sendable, Equatable {
    public var reachability: DeviceReachability
    public var activeRouteKind: LinkRouteKind?
    public var memoryFootprintMB: Int
    public var reclaimableMB: Int
    public var shareableTabs: [ShareableTab]
    public var runningAgents: [RemoteAgentSummary]
    public var pendingApprovals: [RemoteApprovalRequest]
    public var previewPorts: [RemotePreviewPort]
    public var updatedAt: Date

    public init(
        reachability: DeviceReachability = .asleep,
        activeRouteKind: LinkRouteKind? = nil,
        memoryFootprintMB: Int = 0,
        reclaimableMB: Int = 0,
        shareableTabs: [ShareableTab] = [],
        runningAgents: [RemoteAgentSummary] = [],
        pendingApprovals: [RemoteApprovalRequest] = [],
        previewPorts: [RemotePreviewPort] = [],
        updatedAt: Date = Date()
    ) {
        self.reachability = reachability
        self.activeRouteKind = activeRouteKind
        self.memoryFootprintMB = memoryFootprintMB
        self.reclaimableMB = reclaimableMB
        self.shareableTabs = shareableTabs
        self.runningAgents = runningAgents
        self.pendingApprovals = pendingApprovals
        self.previewPorts = previewPorts
        self.updatedAt = updatedAt
    }
}
