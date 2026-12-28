import Foundation

/// What a paired device may ask this one to do.
enum BrowserDeviceLinkAccess: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// See and send tabs, and view Ask threads without running prompts.
    case tabsOnly
    /// See and send tabs, run Ask threads, and approve actions on this Mac.
    case askAndTabs

    /// What connecting two devices means for both, said before either one agrees to it.
    static let linkingGrants = String(
        localized: "Both sync and get full access to tabs and Agents.")

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tabsOnly: String(localized: "Tabs & Read Agents")
        case .askAndTabs: String(localized: "Run Agents & Tabs")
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
    /// Whether this host explicitly allows this device to view and drive live pages or app windows.
    var allowsRemoteTakeover = false
    var allowsScreenSharing = false
    var allowsScreenControl = false
    var pairedAt: Date
    var lastSeenAt: Date
    /// Whether the last call to it went through, or none was made.
    var isReachable: Bool
    /// Whether a link with it is open now, whichever side opened it.
    var isConnected = false
}

/// A device advertising Device Link on the local network.
struct BrowserNearbyDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let symbol: String
}

/// The invite link a hosting Mac makes for a device that isn't nearby.
struct BrowserDeviceInvite: Hashable, Sendable {
    let url: URL
    let expiresAt: Date
}

/// A tab a paired device shares.
struct BrowserRemoteTab: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let address: String
    let spaceName: String
    let isActive: Bool
}

/// Where linking this device to a Mac is. A device that links goes back to
/// `idle`, and the Mac is among the linked ones.
enum BrowserDeviceLinking: Hashable, Sendable {
    case idle
    /// The person picks a nearby Mac.
    case choosing
    /// Connecting to `mac`, then, with a number, comparing it on both screens.
    case comparing(mac: String, number: String?)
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
    /// Makes an invite link, good once and for two minutes.
    func beginPairing(access: BrowserDeviceLinkAccess) async -> BrowserDeviceInvite?
    /// Ends device `id`'s link at once.
    func revoke(_ id: UUID) async
    /// Applies `access` to device `id`'s open link.
    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async
    /// Applies host-local remote Live Page permission for device `id`.
    func setRemoteTakeover(_ allowed: Bool, for id: UUID) async
    /// The devices linked with this Mac right now.
    var connected: Set<UUID> { get }
    /// Tells the devices linked right now that something here changed.
    func broadcastSyncChanged() async
}
