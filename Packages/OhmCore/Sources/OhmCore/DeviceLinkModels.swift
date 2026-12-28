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

    /// Whether the route leads to the local network or the person's own tailnet, the only ones a linked device may name
    /// for itself.
    public var staysInOwnNetworks: Bool {
        switch kind {
        case .bonjourLAN: return true
        case .tailscaleTCP:
            if endpoint.lowercased().hasSuffix(".ts.net") { return true }
            let parts = endpoint.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
            guard parts.count == 4, !parts.contains(nil), let second = parts[1] else { return false }
            return parts[0] == 100 && (64...127).contains(second)
        case .tailscaleHTTPS, .directURL, .cloudMailbox: return false
        }
    }
}

/// Compact persisted identity for a paired peer. Stale approvals and other devices' tab titles
/// are intentionally kept out of this struct.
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
    /// Host-local opt-in allowing this peer to view and drive live pages or windows during handoff.
    /// Always defaults to `false` for both existing and newly paired peers.
    public var allowsRemoteTakeover: Bool
    public var allowsScreenSharing: Bool
    /// Host-local opt-in allowing this peer to control mouse and keyboard during Screen Sharing without re-prompting.
    public var allowsScreenControl: Bool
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
        allowsRemoteTakeover: Bool = false,
        allowsScreenSharing: Bool = false,
        allowsScreenControl: Bool = false,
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
        self.allowsRemoteTakeover = allowsRemoteTakeover
        self.allowsScreenSharing = allowsScreenSharing
        self.allowsScreenControl = allowsScreenControl && allowsScreenSharing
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
        allowsRemoteTakeover = try c.decodeIfPresent(Bool.self, forKey: .allowsRemoteTakeover) ?? false
        allowsScreenSharing = try c.decodeIfPresent(Bool.self, forKey: .allowsScreenSharing) ?? false
        allowsScreenControl =
            (try c.decodeIfPresent(Bool.self, forKey: .allowsScreenControl) ?? false) && allowsScreenSharing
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

/// Memory pressure state reported by a host Mac for offload and multi-Mac routing.
public enum DeviceMemoryPressure: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case normal
    case warning
    case critical

    fileprivate var routingPenalty: Double {
        switch self {
        case .normal: 0
        case .warning: 2.0
        case .critical: 10.0
        }
    }
}

/// Lightweight host health telemetry attached to existing Device Link responses.
public struct DeviceHostLoad: Codable, Sendable, Equatable, Hashable {
    public static let overloadLoadRatioThreshold = 0.85

    public var loadRatio: Double
    public var memoryPressure: DeviceMemoryPressure
    public var activeTurns: Int
    public var maxConcurrentTurns: Int
    public var sampledAt: Date

    public init(
        loadRatio: Double,
        memoryPressure: DeviceMemoryPressure = .normal,
        activeTurns: Int = 0,
        maxConcurrentTurns: Int = 4,
        sampledAt: Date = Date()
    ) {
        self.loadRatio = loadRatio
        self.memoryPressure = memoryPressure
        self.activeTurns = activeTurns
        self.maxConcurrentTurns = maxConcurrentTurns
        self.sampledAt = sampledAt
    }

    public var isOverloaded: Bool {
        loadRatio >= Self.overloadLoadRatioThreshold
            || memoryPressure != .normal
            || activeTurns >= maxConcurrentTurns
    }

    /// Lower is a better candidate for new or offloaded work.
    /// Every non-overloaded host scores strictly below every overloaded host.
    public var routingScore: Double {
        let clampedLoad = max(0, loadRatio)
        let turnRatio = Double(max(0, activeTurns)) / Double(max(1, maxConcurrentTurns))
        let overloadPenalty = isOverloaded ? 2.0 : 0.0
        return clampedLoad + turnRatio * 0.5 + memoryPressure.routingPenalty + overloadPenalty
    }

    /// Copy stripping raw `loadRatio` and `sampledAt` jitter so broadcast change-detection
    /// fires only when overload state, pressure level, or active turn counts change.
    public var broadcastKey: DeviceHostLoad {
        DeviceHostLoad(
            loadRatio: isOverloaded ? 1.0 : 0.0,
            memoryPressure: memoryPressure,
            activeTurns: activeTurns,
            maxConcurrentTurns: maxConcurrentTurns,
            sampledAt: .distantPast)
    }

    public static func sample(
        activeTurns: Int,
        maxConcurrentTurns: Int,
        memoryPressure: DeviceMemoryPressure = .normal,
        sampledAt: Date = Date()
    ) -> DeviceHostLoad {
        let coreCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
        var oneMinuteLoad: Double = 0
        #if canImport(Darwin)
            var averages = [Double](repeating: 0, count: 3)
            if getloadavg(&averages, 3) >= 1 {
                oneMinuteLoad = max(0, averages[0])
            }
        #endif
        return DeviceHostLoad(
            loadRatio: oneMinuteLoad / Double(coreCount),
            memoryPressure: memoryPressure,
            activeTurns: max(0, activeTurns),
            maxConcurrentTurns: max(1, maxConcurrentTurns),
            sampledAt: sampledAt)
    }

    /// Peer facts evaluated when choosing an automatic offload target.
    public struct OffloadCandidate: Sendable, Equatable {
        public let id: UUID
        public let hasAskAndTabsScope: Bool
        public let isReachable: Bool
        public let load: DeviceHostLoad?
        public let hasReadyProvider: Bool
        public let supportsSpace: Bool

        public init(
            id: UUID,
            hasAskAndTabsScope: Bool,
            isReachable: Bool,
            load: DeviceHostLoad?,
            hasReadyProvider: Bool,
            supportsSpace: Bool = true
        ) {
            self.id = id
            self.hasAskAndTabsScope = hasAskAndTabsScope
            self.isReachable = isReachable
            self.load = load
            self.hasReadyProvider = hasReadyProvider
            self.supportsSpace = supportsSpace
        }

        public var isEligible: Bool {
            guard hasAskAndTabsScope, isReachable, hasReadyProvider, supportsSpace,
                let load, !load.isOverloaded
            else { return false }
            return true
        }
    }

    /// Picks the lowest-`routingScore` eligible peer, refusing Private Spaces, Locked Spaces,
    /// and turns bound to an unshared local folder.
    public static func selectOffloadTarget(
        isPrivateSpace: Bool,
        isLockedSpace: Bool,
        hasLocalFolder: Bool,
        candidates: [OffloadCandidate]
    ) -> UUID? {
        guard !isPrivateSpace, !isLockedSpace, !hasLocalFolder else { return nil }
        return
            candidates
            .filter(\.isEligible)
            .min { lhs, rhs in
                let leftScore = lhs.load?.routingScore ?? .infinity
                let rightScore = rhs.load?.routingScore ?? .infinity
                if leftScore != rightScore { return leftScore < rightScore }
                return lhs.id.uuidString < rhs.id.uuidString
            }?.id
    }
}
