import Foundation

/// Whether this device syncs, which is the one choice Settings offers. Ohm
/// picks the way by itself: iCloud where it can, and a linked Mac within reach.
enum BrowserSyncChoice: String, Sendable {
    case off
    /// Syncing with linked devices only, or through iCloud only, as someone
    /// left it when each had a switch of its own. Turning sync off and on
    /// again brings the other in, and so does linking a device for the devices.
    case withoutICloud
    case withoutDevices
    case on

    // MARK: - Variables

    var syncs: Bool { self != .off }
    var usesICloud: Bool { self == .on || self == .withoutDevices }
    /// Whether this device syncs with the ones it is linked with, every one of
    /// them: linking is the permission.
    var usesDevices: Bool { self == .on || self == .withoutICloud }

    // MARK: - Initializers

    /// The choice someone's two older switches amount to. Neither path turns
    /// on for someone who had it off, but one without a linked device never
    /// had a reason to turn direct sync on.
    init(iCloud: Bool, direct: Bool, hasLinkedDevices: Bool) {
        self =
            switch (iCloud, direct) {
            case (true, false): hasLinkedDevices ? .withoutDevices : .on
            case (true, true): .on
            case (false, true): .withoutICloud
            case (false, false): .off
            }
    }
}

/// How sync stands, on one path or on all of them together. The switch, the
/// status line and what the person is asked all read it.
enum BrowserSyncState: Hashable, Sendable {
    /// What sync waits for by itself.
    enum Reason: Hashable, Sendable {
        case network
        /// iCloud didn't answer, or said why it couldn't take the changes.
        case iCloud(String?)
        /// The linked Mac of this name is asleep, away or not running Ohm.
        case device(String)
        /// Sync is off on the linked Mac of this name.
        case syncOff(on: String)
    }

    /// What only the person can do.
    enum Need: Hashable, Sendable {
        /// The iCloud account changed: keep this device's copy, or iCloud's.
        case chooseCopy
        /// This device's own changes can't be saved, for the reason given.
        case unsavedChanges(String)
        case updateApp
        /// Someone removed Ohm's data from iCloud on another device.
        case iCloudErased
        case signInToICloud
        case iCloudNotAllowed
        /// Nothing to sync with: no iCloud and no linked device.
        case linkDevice
    }

    case off
    case checking
    case upToDate
    case pendingUploads
    case syncing
    case waiting(Reason)
    case needsYou(Need)

    // MARK: - Variables

    /// Which state of several says the most: what stops sync, then what moves
    /// or waits, then a path that works, and only then one that's missing,
    /// since one working path is enough.
    private var weight: Int {
        switch self {
        case .needsYou(.chooseCopy), .needsYou(.unsavedChanges), .needsYou(.updateApp), .needsYou(.iCloudErased): 9
        case .syncing: 8
        case .waiting(.network), .waiting(.iCloud): 7
        case .pendingUploads: 6
        case .upToDate: 5
        case .checking: 4
        case .waiting(.syncOff): 3
        case .waiting(.device): 2
        case .needsYou(.signInToICloud), .needsYou(.iCloudNotAllowed), .needsYou(.linkDevice): 1
        case .off: 0
        }
    }

    /// Whether something stopped sync until the person deals with it.
    var isStopped: Bool { weight == 9 }

    /// The status line, or nil while sync is off.
    var text: String? {
        switch self {
        case .off: nil
        case .checking: String(localized: "Checking iCloud…")
        case .upToDate: String(localized: "Up to date")
        case .pendingUploads: String(localized: "Waiting to upload")
        case .syncing: String(localized: "Syncing…")
        case .waiting(.network): String(localized: "Waiting for a connection")
        case .waiting(.iCloud(let reason)):
            reason ?? String(localized: "Can’t reach iCloud right now. Ohm will try again.")
        case .waiting(.device(let name)): String(localized: "Waiting for “\(name)”")
        case .waiting(.syncOff(let name)): String(localized: "Sync is off on “\(name)”")
        case .needsYou(.chooseCopy):
            String(localized: "Your iCloud account changed. Keep what’s on this device, or use what’s in iCloud?")
        case .needsYou(.unsavedChanges(let reason)): reason
        case .needsYou(.updateApp): String(localized: "Update Ohm to sync newer changes from your other devices.")
        case .needsYou(.iCloudErased): String(localized: "Ohm’s iCloud data was removed from another device.")
        case .needsYou(.signInToICloud):
            #if os(iOS)
                String(localized: "Sign in to iCloud in Settings, or connect to a Mac.")
            #else
                String(localized: "Sign in to iCloud in System Settings, or connect to a Mac.")
            #endif
        case .needsYou(.iCloudNotAllowed):
            String(localized: "This device doesn’t allow iCloud. Connect to a Mac to sync.")
        case .needsYou(.linkDevice): String(localized: "Connect to a Mac to sync.")
        }
    }

    // MARK: - Actions - Combining

    /// How sync stands under `choice` over `paths`, each way it can go now.
    static func over(_ paths: [BrowserSyncState], choice: BrowserSyncChoice) -> BrowserSyncState {
        guard choice.syncs else { return .off }
        return paths.max { $0.weight < $1.weight } ?? .needsYou(.linkDevice)
    }
}
