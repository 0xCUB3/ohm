import Foundation

/// What a paired device may ask this one to do.
enum BrowserDeviceLinkAccess: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// See and send tabs, and view Ask threads without running prompts.
    case tabsOnly
    /// See and send tabs, run Ask threads, and approve actions on this Mac.
    case askAndTabs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tabsOnly: String(localized: "Tabs & Read Ask")
        case .askAndTabs: String(localized: "Run Ask & Tabs")
        }
    }

    var symbol: String {
        switch self {
        case .tabsOnly: "square.on.square"
        case .askAndTabs: "bubble.left.and.text.bubble.right"
        }
    }
}

/// A device paired over Device Link.
struct BrowserLinkedDevice: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var symbol: String
    var isMac: Bool
    /// What it may ask this device to do.
    var access: BrowserDeviceLinkAccess
    /// Whether this device is explicitly granted direct peer browser-state sync.
    var syncGranted: Bool = false
    var pairedAt: Date
    var lastSeenAt: Date
    /// Whether the last call to it went through.
    var isReachable: Bool
}

/// A device advertising Device Link on the local network.
struct BrowserNearbyDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let symbol: String
}

/// The invite a hosting Mac shows while it pairs: a link and QR payload, and
/// the six-digit code to type instead.
struct BrowserDeviceInvite: Hashable, Sendable {
    let url: URL
    let code: String
    let expiresAt: Date
    var access: BrowserDeviceLinkAccess = .askAndTabs
}

/// A tab a paired device shares.
struct BrowserRemoteTab: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let address: String
    let spaceName: String
    let isActive: Bool
}

/// Where Device Link is.
enum BrowserDeviceLinkLifecycle: Hashable, Sendable {
    case idle
    case linking
    case failed(String)
}

/// Lets this Mac host Device Link: listen for paired devices and pair new
/// ones. Only the Mac hosts.
@MainActor
protocol BrowserDeviceLinkHosting: AnyObject {
    var isHosting: Bool { get }
    var listeningPort: UInt16? { get }
    /// Starts listening on the local network and Tailscale interfaces.
    func start() async throws
    /// Stops listening and closes every device's link.
    func stop() async
    /// Starts a two-minute pairing ceremony and answers its invite.
    func beginPairing(grantsPeerSync: Bool, access: BrowserDeviceLinkAccess) async -> BrowserDeviceInvite?
    func cancelPairing() async
    /// Ends device `id`'s link at once.
    func revoke(_ id: UUID) async
    /// Applies `access` to device `id`'s open link.
    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async
    /// Notifies connected sync peers that this host's browser state changed.
    func broadcastSyncChanged() async
}
