import AVFoundation
import CoreLocation
import Observation
import Synchronization
import UserNotifications

// MARK: - Permission Types

/// Every system permission Ohm uses on Mac, iPhone and iPad, with one name,
/// one Settings path, one status reader and one way to ask.
enum BrowserSystemPermission: String, CaseIterable, Identifiable, Hashable, Sendable {
    case screenRecording
    case accessibility
    case fullDiskAccess
    case filesAndFolders
    case camera
    case microphone
    case speechRecognition
    case notifications
    case location
    case localNetwork

    // MARK: - Static Variables

    static var allForCurrentPlatform: [BrowserSystemPermission] {
        #if os(macOS)
            return [
                .screenRecording, .accessibility, .fullDiskAccess, .filesAndFolders,
                .camera, .microphone, .speechRecognition, .notifications, .location, .localNetwork,
            ]
        #else
            return [.camera, .microphone, .notifications, .location, .localNetwork]
        #endif
    }

    static var macOSAccessibilityPath: String {
        #if os(macOS)
            if #available(macOS 27, *) {
                return String(localized: "System Settings > Privacy & Security > Device Control and Data Access")
            }
        #endif
        return String(localized: "System Settings > Privacy & Security > Accessibility")
    }

    // MARK: - Variables

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecording: String(localized: "Screen Recording")
        case .accessibility: String(localized: "Accessibility")
        case .fullDiskAccess: String(localized: "Full Disk Access")
        case .filesAndFolders: String(localized: "Files & Folders")
        case .camera: String(localized: "Camera")
        case .microphone: String(localized: "Microphone")
        case .speechRecognition: String(localized: "Speech Recognition")
        case .notifications: String(localized: "Notifications")
        case .location: String(localized: "Location")
        case .localNetwork: String(localized: "Local Network")
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: "record.circle"
        case .accessibility: "accessibility"
        case .fullDiskAccess: "externaldrive"
        case .filesAndFolders: "folder"
        case .camera: "camera"
        case .microphone: "mic"
        case .speechRecognition: "waveform"
        case .notifications: "bell"
        case .location: "location"
        case .localNetwork: "wifi"
        }
    }

    var summary: String {
        switch self {
        case .screenRecording:
            String(localized: "Shows displays, windows and screenshots when you share or capture your screen.")
        case .accessibility:
            String(localized: "Lets remote control, dictation and agents interact with other apps.")
        case .fullDiskAccess:
            String(localized: "Reads data from other browsers when you import them.")
        case .filesAndFolders:
            String(localized: "Opens files you choose from protected folders.")
        case .camera:
            String(localized: "Lets websites you allow use the camera.")
        case .microphone:
            String(localized: "Lets websites, dictation and meeting notes use the microphone.")
        case .speechRecognition:
            String(localized: "Turns speech into text on this Mac.")
        case .notifications:
            String(localized: "Alerts you when agents finish or need your approval.")
        case .location:
            String(localized: "Lets websites you allow read your location.")
        case .localNetwork:
            String(localized: "Finds and connects to your other devices on the same network.")
        }
    }

    var requiresRelaunch: Bool {
        #if os(macOS)
            self == .screenRecording || self == .fullDiskAccess
        #else
            false
        #endif
    }

    var settingsPath: String {
        #if os(macOS)
            switch self {
            case .screenRecording:
                String(localized: "System Settings > Privacy & Security > Screen & System Audio Recording")
            case .accessibility:
                Self.macOSAccessibilityPath
            case .fullDiskAccess:
                String(localized: "System Settings > Privacy & Security > Full Disk Access")
            case .filesAndFolders:
                String(localized: "System Settings > Privacy & Security > Files & Folders")
            case .camera:
                String(localized: "System Settings > Privacy & Security > Camera")
            case .microphone:
                String(localized: "System Settings > Privacy & Security > Microphone")
            case .speechRecognition:
                String(localized: "System Settings > Privacy & Security > Speech Recognition")
            case .notifications:
                String(localized: "System Settings > Notifications > Ohm")
            case .location:
                String(localized: "System Settings > Privacy & Security > Location Services")
            case .localNetwork:
                String(localized: "System Settings > Privacy & Security > Local Network")
            }
        #else
            String(localized: "Settings > Apps > Ohm")
        #endif
    }
}

/// Honest state reported by the operating system for one permission.
enum BrowserSystemPermissionStatus: Equatable, Sendable {
    case allowed
    case notAsked
    case denied
    case restricted
    /// The OS does not provide a synchronous read API for this permission.
    case managedBySystem

    var isAllowed: Bool { self == .allowed }

    var canAskInSystemPrompt: Bool { self == .notAsked }

    var title: String {
        switch self {
        case .allowed: String(localized: "Allowed")
        case .notAsked: String(localized: "Not Asked")
        case .denied: String(localized: "Off")
        case .restricted: String(localized: "Restricted")
        case .managedBySystem: String(localized: "In Settings")
        }
    }

    var symbol: String {
        switch self {
        case .allowed: "checkmark.circle.fill"
        case .notAsked: "questionmark.circle"
        case .denied: "exclamationmark.triangle.fill"
        case .restricted: "lock.fill"
        case .managedBySystem: "gearshape"
        }
    }

    var tone: OhmStatusTone {
        switch self {
        case .allowed: .success
        case .notAsked, .managedBySystem: .info
        case .denied: .warning
        case .restricted: .danger
        }
    }
}

/// Reads and optionally prompts for OS permissions. Swappable for tests and screenshots.
struct BrowserSystemPermissionSource: Sendable {
    let status: @Sendable (BrowserSystemPermission) async -> BrowserSystemPermissionStatus
    let isAllowedSync: @Sendable (BrowserSystemPermission) -> Bool
    let requestSystemPrompt: @Sendable (BrowserSystemPermission) -> Void

    static let live = BrowserSystemPermission.makeLiveSource()

    static func stubbed(
        _ map: [BrowserSystemPermission: BrowserSystemPermissionStatus],
        default fallback: BrowserSystemPermissionStatus = .denied
    ) -> BrowserSystemPermissionSource {
        BrowserSystemPermissionSource(
            status: { map[$0] ?? fallback },
            isAllowedSync: { (map[$0] ?? fallback).isAllowed },
            requestSystemPrompt: { _ in })
    }

    static func captureStatus(for type: AVMediaType) -> BrowserSystemPermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .managedBySystem
        }
    }

    static func notificationStatus() async -> BrowserSystemPermissionStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .notDetermined: return .notAsked
        case .denied: return .denied
        @unknown default: return .managedBySystem
        }
    }

    static func locationStatus() -> BrowserSystemPermissionStatus {
        let manager = CLLocationManager()
        switch manager.authorizationStatus {
        #if os(macOS)
            case .authorizedAlways: return .allowed
        #else
            case .authorizedAlways, .authorizedWhenInUse: return .allowed
        #endif
        case .notDetermined: return .notAsked
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .managedBySystem
        }
    }
}

// MARK: - Live Permission Monitor

/// Single live source of truth for OS permissions across Settings, Voice, Activity Watcher,
/// Command Line and Screen Sharing. Refreshes when permissions change outside Ohm.
@Observable
@MainActor
final class BrowserSystemPermissionMonitor {
    // MARK: - Static Variables

    static let shared = BrowserSystemPermissionMonitor()
    private static let pollInterval: Duration = .milliseconds(1200)

    nonisolated private static let sharedSource = Mutex<BrowserSystemPermissionSource>(.live)

    /// Thread-safe synchronous check that also honors stubbed permission sources in tests and screenshots.
    nonisolated static func isAllowedNow(_ permission: BrowserSystemPermission) -> Bool {
        sharedSource.withLock { $0.isAllowedSync(permission) }
    }

    // MARK: - Variables

    @ObservationIgnored var source: BrowserSystemPermissionSource = .live {
        didSet { Self.sharedSource.withLock { $0 = source } }
    }
    private(set) var statuses: [BrowserSystemPermission: BrowserSystemPermissionStatus] = [:]
    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var observerCount = 0
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    // MARK: - Initializers

    init(source: BrowserSystemPermissionSource = .live) {
        self.source = source
    }

    // MARK: - Actions - Reading

    func status(of permission: BrowserSystemPermission) -> BrowserSystemPermissionStatus {
        statuses[permission] ?? (source.isAllowedSync(permission) ? .allowed : .managedBySystem)
    }

    func isAllowed(_ permission: BrowserSystemPermission) -> Bool {
        if let cached = statuses[permission] { return cached.isAllowed }
        return source.isAllowedSync(permission)
    }

    func refresh() async {
        var next: [BrowserSystemPermission: BrowserSystemPermissionStatus] = [:]
        for permission in BrowserSystemPermission.allForCurrentPlatform {
            next[permission] = await source.status(permission)
        }
        guard next != statuses else { return }
        statuses = next
        revision &+= 1
    }

    func startObserving() {
        observerCount += 1
        guard observerCount == 1 else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: BrowserSystemPermission.activationNotificationName, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(for: Self.pollInterval) } catch { return }
            }
        }
    }

    func stopObserving() {
        observerCount = max(0, observerCount - 1)
        guard observerCount == 0 else { return }
        polling?.cancel()
        polling = nil
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    // MARK: - Actions - Requesting

    /// One way to ask for any system permission. Prompts when the OS allows it,
    /// or guides the person directly to the right Settings pane.
    @discardableResult
    func request(_ permission: BrowserSystemPermission) async -> Bool {
        let current = await source.status(permission)
        if current.isAllowed {
            statuses[permission] = .allowed
            revision &+= 1
            return true
        }
        return await permission.requestFromSystem(current: current, monitor: self)
    }

    /// Asks for `permission` only while the system still would, and answers whether Ohm has it. It never leads to
    /// System Settings, as `request` does.
    func ask(_ permission: BrowserSystemPermission) async -> Bool {
        let current = await source.status(permission)
        guard current.canAskInSystemPrompt else { return current.isAllowed }
        return await permission.requestFromSystem(current: current, monitor: self)
    }

    func openSettings(for permission: BrowserSystemPermission) {
        permission.openSystemSettings()
    }
}
