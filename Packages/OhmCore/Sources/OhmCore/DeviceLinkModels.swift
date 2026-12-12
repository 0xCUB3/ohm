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
    public var routes: [LinkRoute]
    public var pairedAt: Date
    public var lastSeenAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        kind: DeviceKind,
        publicKeyFingerprint: String,
        publicKeyData: Data = Data(),
        grantedScope: DeviceLinkScope,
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
        self.routes = routes
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }

    public func lastSeenLabel(now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(lastSeenAt))
        if elapsed < 90 { return "Just now" }
        let mins = Int(elapsed / 60)
        if mins < 60 { return "Seen \(mins)m ago" }
        let hrs = Int(elapsed / 3600)
        if hrs < 48 { return "Seen \(hrs)h ago" }
        return "Seen \(Int(elapsed / 86400))d ago"
    }
}

/// Structural Private Space wall: a tab cannot cross a device link unless constructed through this
/// failable initializer, which refuses Private Spaces and non-web schemes at the type boundary.
public struct ShareableTab: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let spaceName: String
    public let title: String
    public let urlString: String
    public let isActive: Bool
    public let lastActiveAt: Date

    public init?(tab: BrowserTab, space: BrowserSpace, isActive: Bool = false) {
        guard space.kind != .private, tab.archivedAt == nil else { return nil }
        let trimmedURL = tab.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedURL.hasPrefix("http://") || trimmedURL.hasPrefix("https://") else { return nil }
        self.id = tab.id
        self.spaceName = space.name
        self.title = tab.title.isEmpty ? tab.hostDisplay : tab.title
        self.urlString = trimmedURL
        self.isActive = isActive
        self.lastActiveAt = tab.lastActiveAt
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

/// Read-only browser facade handed to remote link capabilities. Intentionally exposes NO `includePrivate`
/// parameter so Private Spaces are structurally unrepresentable to remote peers.
@MainActor
public struct LinkBrowserView {
    private let store: BrowserStore

    public init(store: BrowserStore) {
        self.store = store
    }

    public func shareableTabs() -> [ShareableTab] {
        let spacesByID = Dictionary(uniqueKeysWithValues: store.spaces.map { ($0.id, $0) })
        var out: [ShareableTab] = []
        for tab in store.tabs {
            guard let space = spacesByID[tab.spaceID] else { continue }
            let active = store.activeTabIDBySpace[space.id] == tab.id
            if let shareable = ShareableTab(tab: tab, space: space, isActive: active) {
                out.append(shareable)
            }
        }
        return out
    }

    public func activeRegularSpaceID() -> UUID? {
        if let active = store.activeSpace, active.kind != .private {
            return active.id
        }
        return store.spaces.first { $0.kind != .private }?.id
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

public enum DeviceLinkLifecycle: String, Sendable, Equatable {
    case off
    case dormant
    case live
    case hosting
}
