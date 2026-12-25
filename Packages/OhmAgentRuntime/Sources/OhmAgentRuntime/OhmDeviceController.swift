import CoreGraphics
import Darwin
import Foundation
import ImageIO
import ObjectiveC

#if canImport(IOSurface)
    import IOSurface
#endif

// MARK: - Types

/// Supported simulator, emulator, and physical mobile device platforms.
public enum OhmSimulatedPlatform: String, Codable, Sendable, CaseIterable {
    case ios, android, watchOS, tvOS, visionOS, iosPhysical
    public var isAppleSimulator: Bool { self != .android && self != .iosPhysical }
    public var isPhysical: Bool { self == .iosPhysical }
    public var isAndroid: Bool { self == .android }
}

public enum OhmDeviceState: String, Codable, Sendable, Equatable {
    case booted, shutdown, booting, shuttingDown, connected, disconnected, available, unknown
}

public enum OhmDeviceButton: String, Codable, Sendable, CaseIterable {
    case home, lock, volumeUp, volumeDown, side, action, back, recent, menu
}

public enum OhmDeviceAppearance: String, Codable, Sendable, Equatable { case light, dark }

public enum OhmDeviceOrientation: String, Codable, Sendable, Equatable {
    case portrait, landscapeLeft, landscapeRight, portraitUpsideDown
}

public struct OhmDeviceInfo: Codable, Sendable, Identifiable, Equatable {
    public let id, name: String
    public let platform: OhmSimulatedPlatform
    public let state: OhmDeviceState
    public let osVersion, runtime, model, udid, serial: String?
    public let isAvailable, isPhysical: Bool
    public let screenSize: CGSize?
    public var isBooted: Bool { state == .booted || state == .connected }

    public init(
        id: String, name: String, platform: OhmSimulatedPlatform, state: OhmDeviceState, osVersion: String? = nil,
        runtime: String? = nil, model: String? = nil, isAvailable: Bool = true, isPhysical: Bool = false,
        screenSize: CGSize? = nil, udid: String? = nil, serial: String? = nil
    ) {
        (self.id, self.name, self.platform, self.state) = (id, name, platform, state)
        (self.osVersion, self.runtime, self.model, self.udid, self.serial) = (osVersion, runtime, model, udid, serial)
        (self.isAvailable, self.isPhysical, self.screenSize) = (isAvailable, isPhysical, screenSize)
    }
}

public struct OhmDeviceDiscoveryReport: Codable, Sendable, Equatable {
    public let devices: [OhmDeviceInfo]
    public let xcodeAvailable, devicectlAvailable, androidAvailable: Bool
    public let androidSDKPath, adbPath, emulatorPath: String?
    public let discoveredAt: Date
    public let activeLeases: [String: [String]]

    public init(
        devices: [OhmDeviceInfo], xcodeAvailable: Bool, devicectlAvailable: Bool, androidAvailable: Bool,
        androidSDKPath: String? = nil, adbPath: String? = nil, emulatorPath: String? = nil, discoveredAt: Date = Date(),
        activeLeases: [String: [String]] = [:]
    ) {
        self.devices = devices
        (self.xcodeAvailable, self.devicectlAvailable, self.androidAvailable) = (
            xcodeAvailable, devicectlAvailable, androidAvailable
        )
        (self.androidSDKPath, self.adbPath, self.emulatorPath) = (androidSDKPath, adbPath, emulatorPath)
        (self.discoveredAt, self.activeLeases) = (discoveredAt, activeLeases)
    }
}

public struct OhmDeviceOpenResult: Codable, Sendable, Equatable {
    public let device: OhmDeviceInfo
    public let wasAlreadyBooted, bootedByOhm: Bool
    public let leaseOwner: String
    public let lockFilePath: String?
    public let idleTimeoutSeconds: TimeInterval
}

public enum OhmDeviceAction: Codable, Sendable, Equatable {
    case tap(x: Double? = nil, y: Double? = nil, ref: String? = nil, xNorm: Double? = nil, yNorm: Double? = nil)
    case doubleTap(x: Double? = nil, y: Double? = nil, ref: String? = nil, xNorm: Double? = nil, yNorm: Double? = nil)
    case longPress(
        x: Double? = nil, y: Double? = nil, ref: String? = nil, durationMs: Int = 800,
        xNorm: Double? = nil, yNorm: Double? = nil)
    case swipe(
        x1: Double? = nil, y1: Double? = nil, x2: Double? = nil, y2: Double? = nil, durationMs: Int = 300,
        xNorm: Double? = nil, yNorm: Double? = nil, endXNorm: Double? = nil, endYNorm: Double? = nil)
    case type(text: String)
    case fill(ref: String, text: String)
    case key(code: String)
    case button(OhmDeviceButton)
    case rotate(OhmDeviceOrientation)
    case openURL(String)
    case installApp(path: String)
    case launchApp(bundleID: String, arguments: [String] = [])
    case terminateApp(bundleID: String)
    case setAppearance(OhmDeviceAppearance)
    case setLocation(latitude: Double, longitude: Double)
    case setStatusBar(time: String? = nil, batteryLevel: Int? = nil, wifiBars: Int? = nil, cellularBars: Int? = nil)
    case pasteboardCopy(String)
    case pasteboardPaste

    var actionName: String {
        switch self {
        case .tap: "tap"
        case .doubleTap: "doubleTap"
        case .longPress: "longPress"
        case .swipe: "swipe"
        case .type: "type"
        case .fill: "fill"
        case .key: "key"
        case .button: "button"
        case .rotate: "rotate"
        case .openURL: "openURL"
        case .installApp: "installApp"
        case .launchApp: "launchApp"
        case .terminateApp: "terminateApp"
        case .setAppearance: "setAppearance"
        case .setLocation: "setLocation"
        case .setStatusBar: "setStatusBar"
        case .pasteboardCopy: "pasteboardCopy"
        case .pasteboardPaste: "pasteboardPaste"
        }
    }
}

public struct OhmDeviceActionResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let method: String
    public let resolvedPoint: CGPoint?
    public let note, output: String?

    public init(
        ok: Bool = true, method: String, resolvedPoint: CGPoint? = nil, note: String? = nil, output: String? = nil
    ) {
        (self.ok, self.method, self.resolvedPoint, self.note, self.output) = (ok, method, resolvedPoint, note, output)
    }
}

public struct OhmDeviceScreenshotResult: Sendable, Equatable {
    public let deviceID: String
    public let data: Data
    public let format: ScreenshotFormat
    public let width, height: Int
    public let isZeroCopy: Bool
    public var mimeType: String { format.mimeType }
}

public struct OhmDeviceLogEntry: Codable, Sendable, Equatable { public let line: String }

public struct OhmDeviceSurfaceHandle: Sendable, Equatable {
    public let deviceID: String
    public let platform: OhmSimulatedPlatform
    public let pixelSize: CGSize
    public let ioSurfaceID: UInt32?
    public let isZeroCopy: Bool
}

public protocol OhmDeviceSurfaceProvider: Sendable {
    func currentSurfaceHandle(for deviceID: String) async -> OhmDeviceSurfaceHandle?
    func captureFrame(for deviceID: String) async throws -> CGImage?
    func captureIOSurfaceID(for deviceID: String) async -> UInt32?
}

public enum OhmDeviceError: Error, Sendable, Equatable, CustomStringConvertible {
    case deviceNotFound(String)
    case toolchainUnavailable(String)
    case bootTimedOut(String)
    case deviceLocked(deviceID: String, ownerPID: Int32, lockPath: String)
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case refNotFound(ref: String, deviceID: String)
    case missingTargetCoordinates(String)
    case unsupportedAction(action: String, platform: OhmSimulatedPlatform, reason: String)

    public var description: String {
        switch self {
        case .deviceNotFound(let id): "Device not found: \(id)"
        case .deviceLocked(let id, let pid, _): "Device \(id) is locked by active process \(pid)"
        case .toolchainUnavailable(let msg): msg
        case .commandFailed(let cmd, let code, let err): "\(cmd) failed (\(code)): \(err)"
        case .refNotFound(let ref, let id): "Ref '\(ref)' not found in last snapshot for device \(id)"
        case .missingTargetCoordinates(let action): "Action '\(action)' requires either (x, y) or a snapshot ref"
        case .unsupportedAction(let action, let platform, let reason):
            "\(action) unsupported on \(platform.rawValue): \(reason)"
        case .bootTimedOut(let id): "Timed out waiting for device \(id) to finish booting"
        }
    }
}

struct OhmCommandOutput: Sendable {
    let stdout, stderr: Data
    let exitCode: Int32
    var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

struct OhmAndroidToolchain: Sendable, Equatable {
    let sdkPath, adbPath, emulatorPath: String?
    var isAvailable: Bool { adbPath != nil }
}

private struct DeviceLockRecord: Codable, Sendable {
    let pid: Int32
    let owner: String
    let acquiredAt: Date
}

private struct DeviceLease: Sendable {
    var owners: Set<String>
    var lockKey: String
    var lockPath: String?
    var lastReleasedAt: Date?
}

private struct HeldFileLock: Sendable {
    let fd: Int32
    let owner: String
    let path: String
}

// `Darwin.flock` resolves to `struct flock` in Swift; bind the libc `flock(2)` function directly.
@_silgen_name("flock")
private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

#if canImport(IOSurface)
    private final class IOSurfacePortCache: @unchecked Sendable {
        private let lock = NSLock()
        private var portsByUDID: [String: AnyObject] = [:]
        private let ioSel = NSSelectorFromString("io")
        private let ioPortsSel = NSSelectorFromString("ioPorts")
        private let surfaceSel = NSSelectorFromString("unmaskedSurface")

        func surface(for udid: String) -> IOSurfaceRef? {
            let key = udid.lowercased()
            lock.lock()
            let cached = portsByUDID[key]
            lock.unlock()
            if let cached, let ref = extractSurface(from: cached) { return ref }
            guard let sim = OhmDeviceAXBridge.lookupSimDevice(udid: udid),
                let io = sim.perform(ioSel)?.takeUnretainedValue(),
                let ports = io.perform(ioPortsSel)?.takeUnretainedValue() as? [AnyObject]
            else {
                invalidate(for: udid)
                return nil
            }
            for port in ports where port.responds(to: surfaceSel) {
                guard let ref = extractSurface(from: port) else { continue }
                lock.lock()
                portsByUDID[key] = port
                lock.unlock()
                return ref
            }
            invalidate(for: udid)
            return nil
        }

        func invalidate(for udid: String) {
            lock.lock()
            portsByUDID.removeValue(forKey: udid.lowercased())
            lock.unlock()
        }

        private func extractSurface(from port: AnyObject) -> IOSurfaceRef? {
            guard port.responds(to: surfaceSel), let value = port.perform(surfaceSel)?.takeUnretainedValue() else {
                return nil
            }
            let cf = value as CFTypeRef
            guard CFGetTypeID(cf) == IOSurfaceGetTypeID() else { return nil }
            return unsafeDowncast(cf, to: IOSurfaceRef.self)
        }
    }
#endif

private struct SimctlDeviceListPayload: Decodable {
    struct Entry: Decodable {
        let udid, name, state: String
        let isAvailable: Bool?
        let deviceTypeIdentifier: String?
    }
    let devices: [String: [Entry]]
}

private struct DevicectlListPayload: Decodable {
    struct ResultBody: Decodable { let devices: [Device] }
    struct Device: Decodable {
        let identifier: String?
        let properties: Properties?
        let hardwareProperties: Hardware?
        let deviceProperties: Props?
        let connectionProperties: Connection?
    }
    struct Properties: Decodable {
        let hardware: Hardware?
        let software, state: Props?
        let connection: Connection?
    }
    struct Hardware: Decodable { let reality, marketingName, productType, udid: String? }
    struct Props: Decodable { let name, osVersionNumber, bootState: String? }
    struct Connection: Decodable { let pairingState: String? }
    let result: ResultBody
}

/// Safe `dlopen`/`dlsym`-guarded dynamic bridge into Xcode's `SimulatorKit` IndigoHID client.
/// Verified live against Xcode 27.2 (`27B52`); returns `nil`/`false` cleanly if any symbol is missing.
private struct SimulatorHIDBridge {
    private typealias MouseFn =
        @convention(c) (UnsafePointer<CGPoint>, UnsafePointer<CGPoint>?, Int32, Int64, Double, Double, Int32)
        -> UnsafeMutableRawPointer?
    private typealias ButtonFn = @convention(c) (Int32, Int32, Int32) -> UnsafeMutableRawPointer?
    private typealias KeyFn = @convention(c) (Int32, Int32) -> UnsafeMutableRawPointer?
    private typealias AllocIMP = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
    private typealias InitIMP =
        @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?)
        -> UnsafeMutableRawPointer?
    private typealias SendIMP =
        @convention(c) (
            AnyObject, Selector, UnsafeMutableRawPointer, Bool, DispatchQueue?, (@convention(block) (NSError?) -> Void)?
        ) -> Void

    private static let target: Int32 = 0x32
    private static let allocSel = NSSelectorFromString("alloc")
    private static let initSel = NSSelectorFromString("initWithDevice:error:")
    private static let sendSel = NSSelectorFromString("sendWithMessage:freeWhenDone:completionQueue:completion:")
    private struct Symbols: @unchecked Sendable {
        let loaded: Bool
        let mouse: MouseFn?
        let button: ButtonFn?
        let key: KeyFn?
    }

    private static let symbols: Symbols = {
        guard let devDir = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
        else { return Symbols(loaded: false, mouse: nil, button: nil, key: nil) }
        let path = URL(fileURLWithPath: devDir).deletingLastPathComponent()
            .appendingPathComponent("SharedFrameworks/SimulatorKit.framework/SimulatorKit").path
        guard let handle = dlopen(path, RTLD_LAZY) else {
            return Symbols(loaded: false, mouse: nil, button: nil, key: nil)
        }
        return Symbols(
            loaded: true,
            mouse: dlsym(handle, "IndigoHIDMessageForMouseNSEvent").map { unsafeBitCast($0, to: MouseFn.self) },
            button: dlsym(handle, "IndigoHIDMessageForButton").map { unsafeBitCast($0, to: ButtonFn.self) },
            key: dlsym(handle, "IndigoHIDMessageForKeyboardArbitrary").map { unsafeBitCast($0, to: KeyFn.self) })
    }()
    private static let buttonCodes: [OhmDeviceButton: Int32] = [
        .home: 0, .lock: 1, .side: 1, .volumeUp: 2, .volumeDown: 3, .action: 4,
    ]
    private static let namedKeys: [String: Int32] = [
        "enter": 0x28, "return": 0x28, "escape": 0x29, "esc": 0x29, "backspace": 0x2A, "delete": 0x2A,
        "forwarddelete": 0x4C, "forward_delete": 0x4C, "del": 0x4C,
        "tab": 0x2B, "space": 0x2C, "right": 0x4F, "left": 0x50, "down": 0x51, "up": 0x52,
    ]
    private static let symbolPairs: [(unshifted: String, shifted: String, usage: Int32)] = [
        ("1", "!", 0x1E), ("2", "@", 0x1F), ("3", "#", 0x20), ("4", "$", 0x21), ("5", "%", 0x22),
        ("6", "^", 0x23), ("7", "&", 0x24), ("8", "*", 0x25), ("9", "(", 0x26), ("0", ")", 0x27),
        ("-", "_", 0x2D), ("=", "+", 0x2E), ("[", "{", 0x2F), ("]", "}", 0x30), ("\\", "|", 0x31),
        (";", ":", 0x33), ("'", "\"", 0x34), ("`", "~", 0x35), (",", "<", 0x36), (".", ">", 0x37),
        ("/", "?", 0x38), ("\n", "", 0x28), ("\t", "", 0x2B), (" ", "", 0x2C),
    ]

    private let client: AnyObject
    private let sendFn: SendIMP

    static func open(udid: String) -> SimulatorHIDBridge? {
        guard symbols.loaded,
            let simDevice = OhmDeviceAXBridge.lookupSimDevice(udid: udid),
            let cls = NSClassFromString("SimulatorKit.SimDeviceLegacyHIDClient"),
            let allocM = class_getClassMethod(cls, allocSel),
            let initM = class_getInstanceMethod(cls, initSel),
            let sendM = class_getInstanceMethod(cls, sendSel)
        else { return nil }
        let allocFn = unsafeBitCast(method_getImplementation(allocM), to: AllocIMP.self)
        let initFn = unsafeBitCast(method_getImplementation(initM), to: InitIMP.self)
        guard let rawAlloc = allocFn(cls, allocSel) else { return nil }
        var error: NSError?
        guard let rawClient = initFn(rawAlloc, initSel, simDevice, &error) else { return nil }
        // `initWithDevice:error:` consumes `rawAlloc` and returns a +1 retained object.
        let client = Unmanaged<AnyObject>.fromOpaque(rawClient).takeRetainedValue()
        return SimulatorHIDBridge(
            client: client, sendFn: unsafeBitCast(method_getImplementation(sendM), to: SendIMP.self))
    }

    private func send(_ msg: UnsafeMutableRawPointer?) -> Bool {
        guard let msg else { return false }
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var failed = false }
        let box = Box()
        sendFn(client, Self.sendSel, msg, true, DispatchQueue.global(qos: .userInitiated)) {
            box.failed = $0 != nil
            sem.signal()
        }
        return sem.wait(timeout: .now() + 2) == .success && !box.failed
    }

    private func mouse(_ pt: CGPoint, _ type: Int64) -> Bool {
        guard let mouseFn = Self.symbols.mouse else { return false }
        var clamped = CGPoint(x: max(0, min(1, pt.x)), y: max(0, min(1, pt.y)))
        return withUnsafePointer(to: &clamped) { send(mouseFn($0, nil, Self.target, type, 1, 1, 0)) }
    }

    func tap(_ pt: CGPoint, holdMs: Int = 60) -> Bool {
        guard mouse(pt, 1) else { return false }
        usleep(UInt32(max(20, holdMs) * 1_000))
        return mouse(pt, 2)
    }

    func swipe(from a: CGPoint, to b: CGPoint, durationMs: Int) -> Bool {
        guard mouse(a, 1) else { return false }
        let steps = max(4, min(20, max(1, durationMs / 20)))
        let stepUs = UInt32(max(20, durationMs / steps) * 1_000)
        for i in 1...steps {
            usleep(stepUs)
            let t = CGFloat(i) / CGFloat(steps)
            _ = mouse(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), 6)
        }
        usleep(stepUs)
        return mouse(b, 2)
    }

    func pressButton(_ button: OhmDeviceButton) -> Bool {
        guard let buttonFn = Self.symbols.button, let code = Self.buttonCodes[button],
            send(buttonFn(code, 1, Self.target))
        else {
            return false
        }
        usleep(80_000)
        return send(buttonFn(code, 2, Self.target))
    }

    func pressKey(usage: Int32, shift: Bool = false) -> Bool {
        guard let keyFn = Self.symbols.key else { return false }
        if shift { _ = send(keyFn(0xE1, 1)) }
        let ok = send(keyFn(usage, 1))
        usleep(18_000)
        _ = send(keyFn(usage, 2))
        if shift { _ = send(keyFn(0xE1, 2)) }
        usleep(18_000)
        return ok
    }

    func pressKey(name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "home" { return pressButton(.home) }
        if lower == "lock" { return pressButton(.lock) }
        if let u = Self.namedKeys[lower] { return pressKey(usage: u) }
        if lower.count == 1, let m = lower.first.flatMap(Self.usage(for:)) {
            return pressKey(usage: m.0, shift: m.1)
        }
        return Int32(lower).map { pressKey(usage: $0) } ?? false
    }

    func typeText(_ text: String) -> Bool {
        guard Self.symbols.key != nil else { return false }
        return text.allSatisfy { ch in Self.usage(for: ch).map { pressKey(usage: $0.0, shift: $0.1) } ?? false }
    }

    private static func usage(for ch: Character) -> (Int32, Bool)? {
        if let a = ch.asciiValue, (97...122).contains(a) { return (Int32(a - 97) + 4, false) }
        if let a = ch.asciiValue, (65...90).contains(a) { return (Int32(a - 65) + 4, true) }
        let s = String(ch)
        for pair in symbolPairs {
            if pair.unshifted == s { return (pair.usage, false) }
            if !pair.shifted.isEmpty && pair.shifted == s { return (pair.usage, true) }
        }
        return nil
    }
}

/// Pure-Swift, zero-daemon multi-platform simulator, emulator, and physical device engine
/// with headless lifecycle, exclusive lock leases, idle auto-shutdown, and dynamic CoreSimulator bridges.
public actor OhmDeviceController: OhmDeviceSurfaceProvider {
    // MARK: - Static Variables

    public static let shared = OhmDeviceController()
    public static let defaultIdleTimeoutSeconds: TimeInterval = 600
    public static let defaultDiscoveryCacheTTL: TimeInterval = 5
    private static let androidKeycodes: [OhmDeviceButton: String] = [
        .home: "KEYCODE_HOME", .back: "KEYCODE_BACK", .recent: "KEYCODE_APP_SWITCH", .menu: "KEYCODE_MENU",
        .lock: "KEYCODE_POWER", .side: "KEYCODE_POWER", .volumeUp: "KEYCODE_VOLUME_UP",
        .volumeDown: "KEYCODE_VOLUME_DOWN", .action: "KEYCODE_ENTER",
    ]
    private static let androidLogicalKeycodes: [String: String] = [
        "return": "KEYCODE_ENTER", "enter": "KEYCODE_ENTER",
        "delete": "KEYCODE_DEL", "backspace": "KEYCODE_DEL",
        "forwarddelete": "KEYCODE_FORWARD_DEL", "forward_delete": "KEYCODE_FORWARD_DEL", "del": "KEYCODE_FORWARD_DEL",
        "tab": "KEYCODE_TAB", "escape": "KEYCODE_ESCAPE", "esc": "KEYCODE_ESCAPE",
        "home": "KEYCODE_HOME", "lock": "KEYCODE_POWER",
        "up": "KEYCODE_DPAD_UP", "down": "KEYCODE_DPAD_DOWN",
        "left": "KEYCODE_DPAD_LEFT", "right": "KEYCODE_DPAD_RIGHT",
        "space": "KEYCODE_SPACE",
    ]
    private static let androidRotations: [OhmDeviceOrientation: String] = [
        .portrait: "0", .landscapeLeft: "1", .portraitUpsideDown: "2", .landscapeRight: "3",
    ]
    private static let androidPackagePattern = try? NSRegularExpression(pattern: #"^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$"#)
    private static let androidKeycodePattern = try? NSRegularExpression(pattern: #"^(KEYCODE_[A-Z0-9_]+|[0-9]+)$"#)
    private static let androidWMSizePattern = try? NSRegularExpression(
        pattern: #"(?:Override|Physical)\s+size:\s*(\d+)x(\d+)"#)
    private static let androidCandidateRoots: [String] = {
        let env = ProcessInfo.processInfo.environment
        return [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"]].compactMap { $0 }.filter { !$0.isEmpty }
            + [NSHomeDirectory() + "/Library/Android/sdk", "/opt/homebrew/share/android-commandlinetools"]
    }()

    public static var defaultRunDirectoryURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Ohm/run", isDirectory: true)
    }

    // MARK: - Variables

    public nonisolated let runDirectoryURL: URL
    public nonisolated let idleTimeoutSeconds: TimeInterval
    private let discoveryCacheTTL: TimeInterval
    private let commandRunner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput
    private let detachedLauncher: @Sendable (String, [String]) throws -> Void
    private let fileExists: @Sendable (String) -> Bool
    private let now: @Sendable () -> Date
    private let isProcessAlive: @Sendable (Int32) -> Bool
    private let currentPID: Int32
    private var axBridge = OhmDeviceAXBridge()
    private var cachedDiscoveryByIncludePhysical: [Bool: OhmDeviceDiscoveryReport] = [:]
    private var cachedDevicesByID: [String: OhmDeviceInfo] = [:]
    private var cachedScreenSizes: [String: CGSize] = [:]
    private var activeLeases: [String: DeviceLease] = [:]
    private var lockFDs: [String: HeldFileLock] = [:]
    private var idleShutdownTasks: [String: Task<Void, Never>] = [:]
    private var bootedByOhm: Set<String> = []
    private var resolvedToolchain: OhmAndroidToolchain?
    #if canImport(IOSurface)
        private let surfacePortCache = IOSurfacePortCache()
    #endif

    // MARK: - Initializers

    public init(
        runDirectoryURL: URL = OhmDeviceController.defaultRunDirectoryURL,
        idleTimeoutSeconds: TimeInterval = OhmDeviceController.defaultIdleTimeoutSeconds,
        discoveryCacheTTL: TimeInterval = OhmDeviceController.defaultDiscoveryCacheTTL
    ) {
        self.init(
            runDirectoryURL: runDirectoryURL, idleTimeoutSeconds: idleTimeoutSeconds,
            discoveryCacheTTL: discoveryCacheTTL, commandRunner: Self.runSubprocess,
            detachedLauncher: Self.launchDetached, fileExists: { FileManager.default.isExecutableFile(atPath: $0) },
            now: Date.init, isProcessAlive: { $0 > 0 && Darwin.kill($0, 0) == 0 }, currentPID: getpid())
    }

    init(
        runDirectoryURL: URL, idleTimeoutSeconds: TimeInterval = OhmDeviceController.defaultIdleTimeoutSeconds,
        discoveryCacheTTL: TimeInterval = OhmDeviceController.defaultDiscoveryCacheTTL,
        commandRunner: @escaping @Sendable (String, [String], Data?) async throws -> OhmCommandOutput,
        detachedLauncher: @escaping @Sendable (String, [String]) throws -> Void = { _, _ in },
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        now: @escaping @Sendable () -> Date = Date.init,
        isProcessAlive: @escaping @Sendable (Int32) -> Bool = { $0 > 0 && Darwin.kill($0, 0) == 0 },
        currentPID: Int32 = getpid()
    ) {
        self.runDirectoryURL = runDirectoryURL.standardizedFileURL
        (self.idleTimeoutSeconds, self.discoveryCacheTTL) = (idleTimeoutSeconds, discoveryCacheTTL)
        (self.commandRunner, self.detachedLauncher, self.fileExists) = (commandRunner, detachedLauncher, fileExists)
        (self.now, self.isProcessAlive, self.currentPID) = (now, isProcessAlive, currentPID)
    }

    // MARK: - Actions - Discovery

    public func listDevices(forceRefresh: Bool = false, includePhysical: Bool = true) async -> OhmDeviceDiscoveryReport
    {
        if !forceRefresh, let cached = cachedDiscoveryByIncludePhysical[includePhysical],
            now().timeIntervalSince(cached.discoveredAt) < discoveryCacheTTL
        {
            return cached
        }
        var devices: [OhmDeviceInfo] = []
        let simctlOut = try? await commandRunner(
            "/usr/bin/xcrun", ["simctl", "list", "devices", "available", "-j"], nil)
        let xcodeAvailable = simctlOut?.exitCode == 0
        if let simctlOut, xcodeAvailable { devices += Self.parseSimctlDevices(simctlOut.stdout) }
        var devicectlAvailable = false
        if includePhysical {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-dc-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: tmp) }
            if let out = try? await commandRunner(
                "/usr/bin/xcrun", ["devicectl", "list", "devices", "--json-output", tmp.path], nil),
                out.exitCode == 0, let data = try? Data(contentsOf: tmp)
            {
                devicectlAvailable = true
                devices += Self.parseDevicectlDevices(data)
            }
        }
        let tc = androidToolchain()
        if let adb = tc.adbPath, let out = try? await commandRunner(adb, ["devices", "-l"], nil), out.exitCode == 0 {
            let androidDevices = Self.parseAdbDevices(out.stdoutString)
            devices += includePhysical ? androidDevices : androidDevices.filter { !$0.isPhysical }
        }
        if let emu = tc.emulatorPath, let out = try? await commandRunner(emu, ["-list-avds"], nil), out.exitCode == 0 {
            devices += Self.parseEmulatorAVDs(
                out.stdoutString, excluding: Set(devices.filter(\.platform.isAndroid).map(\.name)))
        }
        for device in devices {
            cachedDevicesByID[device.id] = device
            if let size = device.screenSize, size.width > 0, size.height > 0 {
                cachedScreenSizes[device.id] = size
            }
        }
        let leases = activeLeases.compactMapValues { $0.owners.isEmpty ? nil : $0.owners.sorted() }
        let report = OhmDeviceDiscoveryReport(
            devices: devices, xcodeAvailable: xcodeAvailable, devicectlAvailable: devicectlAvailable,
            androidAvailable: tc.isAvailable, androidSDKPath: tc.sdkPath, adbPath: tc.adbPath,
            emulatorPath: tc.emulatorPath, discoveredAt: now(), activeLeases: leases)
        cachedDiscoveryByIncludePhysical[includePhysical] = report
        return report
    }

    static func parseSimctlDevices(_ data: Data) -> [OhmDeviceInfo] {
        guard let decoded = try? JSONDecoder().decode(SimctlDeviceListPayload.self, from: data) else { return [] }
        return decoded.devices.sorted { $0.key < $1.key }.flatMap { runtime, entries in
            let lower = runtime.lowercased()
            let platform: OhmSimulatedPlatform =
                lower.contains("watchos")
                ? .watchOS
                : lower.contains("tvos")
                    ? .tvOS
                    : (lower.contains("xros") || lower.contains("visionos"))
                        ? .visionOS : .ios
            let parts = (runtime.split(separator: ".").last ?? "").split(separator: "-")
            let version = parts.count >= 3 ? parts.dropFirst().prefix(2).joined(separator: ".") : nil
            return entries.filter { $0.isAvailable != false }.map { e in
                let state: OhmDeviceState =
                    ["booted": .booted, "shutdown": .shutdown, "booting": .booting, "shutting down": .shuttingDown][
                        e.state.lowercased()] ?? .unknown
                return OhmDeviceInfo(
                    id: e.udid, name: e.name, platform: platform, state: state, osVersion: version, runtime: runtime,
                    model: e.deviceTypeIdentifier?.split(separator: ".").last.map(String.init), udid: e.udid)
            }
        }
    }

    static func parseDevicectlDevices(_ data: Data) -> [OhmDeviceInfo] {
        guard let decoded = try? JSONDecoder().decode(DevicectlListPayload.self, from: data) else { return [] }
        return decoded.result.devices.compactMap { e in
            let hw = e.properties?.hardware ?? e.hardwareProperties
            guard hw?.reality == "physical", let id = hw?.udid ?? e.identifier, !id.isEmpty else { return nil }
            let boot = e.properties?.state?.bootState ?? e.deviceProperties?.bootState
            let pairing = e.properties?.connection?.pairingState ?? e.connectionProperties?.pairingState
            return OhmDeviceInfo(
                id: id, name: e.properties?.state?.name ?? e.deviceProperties?.name ?? hw?.marketingName ?? id,
                platform: .iosPhysical,
                state: boot == "booted" ? .connected : pairing == "paired" ? .available : .disconnected,
                osVersion: e.properties?.software?.osVersionNumber ?? e.deviceProperties?.osVersionNumber,
                model: hw?.marketingName ?? hw?.productType, isAvailable: pairing == "paired" || boot == "booted",
                isPhysical: true, udid: hw?.udid ?? e.identifier)
        }
    }

    static func parseAdbDevices(_ output: String) -> [OhmDeviceInfo] {
        output.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { return nil }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { return nil }
            let state: OhmDeviceState =
                parts[1].lowercased() == "device"
                ? .booted : parts[1].lowercased() == "offline" ? .disconnected : .unknown
            let model = parts.dropFirst(2).first { $0.hasPrefix("model:") }
                .map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
            return OhmDeviceInfo(
                id: parts[0], name: model ?? parts[0], platform: .android, state: state, model: model,
                isAvailable: state == .booted, isPhysical: !parts[0].hasPrefix("emulator-"), serial: parts[0])
        }
    }

    static func parseEmulatorAVDs(_ output: String, excluding runningNames: Set<String> = []) -> [OhmDeviceInfo] {
        output.split(whereSeparator: \.isNewline).compactMap { raw in
            let name = raw.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.hasPrefix("INFO"), !name.hasPrefix("WARNING"), !runningNames.contains(name)
            else { return nil }
            return OhmDeviceInfo(id: "avd:\(name)", name: name, platform: .android, state: .shutdown, model: name)
        }
    }

    static func resolveAndroidToolchain(
        candidateRoots: [String] = OhmDeviceController.androidCandidateRoots,
        pathEnv: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
        fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> OhmAndroidToolchain {
        let dirs = pathEnv.split(separator: ":").map(String.init)
        var adb = dirs.map { "\($0)/adb" }.first(where: fileExists)
        var emu = dirs.map { "\($0)/emulator" }.first(where: fileExists)
        var root: String?
        for c in candidateRoots {
            if adb == nil, fileExists("\(c)/platform-tools/adb") {
                (adb, root) = ("\(c)/platform-tools/adb", root ?? c)
            }
            if emu == nil, fileExists("\(c)/emulator/emulator") { (emu, root) = ("\(c)/emulator/emulator", root ?? c) }
        }
        return OhmAndroidToolchain(sdkPath: root, adbPath: adb, emulatorPath: emu)
    }

    // MARK: - Actions - Lifecycle & Locking

    public func openDevice(id: String, owner: String = "default") async throws -> OhmDeviceOpenResult {
        let device = try await requireDevice(id: id, allowCached: false)
        let lockPath = try acquireLock(for: device.id, owner: owner)
        cancelIdleShutdown(for: device.id)
        let wasBooted = device.isBooted
        var opened = device
        if !wasBooted {
            do {
                opened = try await bootHeadless(device)
                bootedByOhm.formUnion([opened.id, device.id])
            } catch {
                releaseLock(for: device.id, owner: owner)
                throw error
            }
        }
        cancelIdleShutdown(for: opened.id)
        var lease = activeLeases[opened.id] ?? DeviceLease(owners: [], lockKey: device.id, lockPath: lockPath)
        lease.owners.insert(owner)
        (lease.lockKey, lease.lockPath, lease.lastReleasedAt) = (device.id, lockPath, nil)
        activeLeases[opened.id] = lease
        cachedDevicesByID[opened.id] = opened
        if opened.id != device.id { cachedDevicesByID[device.id] = opened }
        #if canImport(IOSurface)
            surfacePortCache.invalidate(for: opened.id)
        #endif
        cachedDiscoveryByIncludePhysical.removeAll()
        return OhmDeviceOpenResult(
            device: opened, wasAlreadyBooted: wasBooted, bootedByOhm: bootedByOhm.contains(opened.id),
            leaseOwner: owner, lockFilePath: lockPath, idleTimeoutSeconds: idleTimeoutSeconds)
    }

    public func releaseLease(deviceID: String, owner: String = "default") {
        guard var lease = activeLeases[deviceID] else { return }
        lease.owners.remove(owner)
        if lease.owners.isEmpty {
            releaseLock(for: lease.lockKey, owner: owner)
            if lease.lockKey != deviceID { releaseLock(for: deviceID, owner: owner) }
            if bootedByOhm.contains(deviceID) || bootedByOhm.contains(lease.lockKey) {
                lease.lastReleasedAt = now()
                activeLeases[deviceID] = lease
                scheduleIdleShutdown(for: deviceID)
            } else {
                activeLeases.removeValue(forKey: deviceID)
            }
            return
        }
        activeLeases[deviceID] = lease
    }

    public func closeDevice(id: String, owner: String = "default", forceShutdown: Bool = false) async {
        cancelIdleShutdown(for: id)
        let lease = activeLeases[id]
        let lockKey = lease?.lockKey ?? id
        activeLeases[id]?.owners.remove(owner)
        let empty = activeLeases[id]?.owners.isEmpty ?? true
        let isOwned = bootedByOhm.contains(id) || bootedByOhm.contains(lockKey)
        if isOwned && (forceShutdown || empty) {
            if let device = try? await requireDevice(id: id) { await shutdownDevice(device) }
            bootedByOhm.remove(id)
            bootedByOhm.remove(lockKey)
            axBridge.clearSnapshot(for: id)
            cachedScreenSizes.removeValue(forKey: id)
            cachedDevicesByID.removeValue(forKey: id)
            if lockKey != id { cachedDevicesByID.removeValue(forKey: lockKey) }
            #if canImport(IOSurface)
                surfacePortCache.invalidate(for: id)
            #endif
            cachedDiscoveryByIncludePhysical.removeAll()
        }
        if empty || (forceShutdown && isOwned) {
            activeLeases.removeValue(forKey: id)
            releaseLock(for: lockKey)
            if lockKey != id { releaseLock(for: id) }
        }
    }

    public func reapIdleDevices() async {
        let current = now()
        for (id, lease) in activeLeases
        where lease.owners.isEmpty && (bootedByOhm.contains(id) || bootedByOhm.contains(lease.lockKey)) {
            if let at = lease.lastReleasedAt, current.timeIntervalSince(at) >= idleTimeoutSeconds {
                await closeDevice(id: id, forceShutdown: true)
            }
        }
    }

    public func hasActiveLease(for deviceID: String) -> Bool { !(activeLeases[deviceID]?.owners.isEmpty ?? true) }
    public func isOwnedBoot(_ deviceID: String) -> Bool { bootedByOhm.contains(deviceID) }

    func acquireLock(for deviceID: String, owner: String) throws -> String {
        if let held = lockFDs[deviceID] {
            if held.owner == owner { return held.path }
            throw OhmDeviceError.deviceLocked(deviceID: deviceID, ownerPID: currentPID, lockPath: held.path)
        }
        if let lease = activeLeases[deviceID], lease.owners.contains(where: { $0 != owner }) {
            throw OhmDeviceError.deviceLocked(
                deviceID: deviceID, ownerPID: currentPID, lockPath: lease.lockPath ?? lockFileURL(for: deviceID).path)
        }
        try FileManager.default.createDirectory(at: runDirectoryURL, withIntermediateDirectories: true)
        let url = lockFileURL(for: deviceID)
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw OhmDeviceError.deviceLocked(deviceID: deviceID, ownerPID: 0, lockPath: url.path)
        }
        guard posixFlock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let existing = readLock(at: url)
            Darwin.close(fd)
            throw OhmDeviceError.deviceLocked(
                deviceID: deviceID, ownerPID: existing?.pid ?? 0, lockPath: url.path)
        }
        if let existing = readLock(at: url) {
            if existing.pid == currentPID {
                if existing.owner != owner {
                    _ = posixFlock(fd, LOCK_UN)
                    Darwin.close(fd)
                    throw OhmDeviceError.deviceLocked(deviceID: deviceID, ownerPID: currentPID, lockPath: url.path)
                }
            } else if isProcessAlive(existing.pid) {
                _ = posixFlock(fd, LOCK_UN)
                Darwin.close(fd)
                throw OhmDeviceError.deviceLocked(deviceID: deviceID, ownerPID: existing.pid, lockPath: url.path)
            }
        }
        let data = try JSONEncoder().encode(DeviceLockRecord(pid: currentPID, owner: owner, acquiredAt: now()))
        _ = Darwin.ftruncate(fd, 0)
        _ = Darwin.lseek(fd, 0, SEEK_SET)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 { break }
                written += n
            }
        }
        lockFDs[deviceID] = HeldFileLock(fd: fd, owner: owner, path: url.path)
        return url.path
    }

    func releaseLock(for deviceID: String, owner: String? = nil) {
        let url = lockFileURL(for: deviceID)
        if let held = lockFDs[deviceID] {
            if let owner, held.owner != owner { return }
            lockFDs.removeValue(forKey: deviceID)
            if let existing = readLock(at: url), existing.pid == currentPID,
                owner == nil || existing.owner == owner
            {
                try? FileManager.default.removeItem(at: url)
            }
            _ = posixFlock(held.fd, LOCK_UN)
            Darwin.close(held.fd)
            return
        }
        if let existing = readLock(at: url), existing.pid == currentPID,
            owner == nil || existing.owner == owner
        {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func lockFileURL(for deviceID: String) -> URL {
        let safe = deviceID.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? Character($0) : "-"
        }
        return runDirectoryURL.appendingPathComponent("device-\(String(safe)).lock")
    }

    // MARK: - Actions - Media, Snapshot & Logs

    public func screenshot(
        deviceID: String, maxWidth: Int = 1024, format: ScreenshotFormat = .jpeg, jpegQuality: Double = 0.78
    ) async throws -> OhmDeviceScreenshotResult {
        let device = try await requireDevice(id: deviceID)
        let scaled = await ScreenshotScaler.encode(
            try await captureRawPNG(device), maxDimension: maxWidth, format: format, jpegQuality: jpegQuality)
        let props = CGImageSourceCreateWithData(scaled.data as CFData, nil).flatMap {
            CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any]
        }
        return OhmDeviceScreenshotResult(
            deviceID: device.id, data: scaled.data, format: scaled.format,
            width: (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
            height: (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0, isZeroCopy: false)
    }

    public func currentSurfaceHandle(for deviceID: String) async -> OhmDeviceSurfaceHandle? {
        guard let device = try? await requireDevice(id: deviceID), device.isBooted else { return nil }
        #if canImport(IOSurface)
            if device.platform.isAppleSimulator, let surface = captureIOSurface(for: device.id) {
                return OhmDeviceSurfaceHandle(
                    deviceID: device.id, platform: device.platform,
                    pixelSize: CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface)),
                    ioSurfaceID: IOSurfaceGetID(surface), isZeroCopy: true)
            }
        #endif
        return OhmDeviceSurfaceHandle(
            deviceID: device.id, platform: device.platform, pixelSize: device.screenSize ?? .zero,
            ioSurfaceID: nil, isZeroCopy: false)
    }

    public func captureIOSurfaceID(for deviceID: String) async -> UInt32? {
        await currentSurfaceHandle(for: deviceID)?.ioSurfaceID
    }

    public func captureFrame(for deviceID: String) async throws -> CGImage? {
        let data = try await captureRawPNG(try await requireDevice(id: deviceID))
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    #if canImport(IOSurface)
        public nonisolated func captureIOSurface(for deviceID: String) -> IOSurfaceRef? {
            surfacePortCache.surface(for: deviceID)
        }
    #endif

    public func snapshot(
        deviceID: String, interactiveOnly: Bool = false, diffFromPrevious: Bool = true, maxDepth: Int? = nil
    ) async throws -> OhmDeviceSnapshot {
        let device = try await requireDevice(id: deviceID)
        if device.platform.isAndroid {
            let out = try await runADB(device, ["exec-out", "uiautomator", "dump", "/dev/tty"])
            return axBridge.parseAndroidHierarchy(
                out.stdoutString, deviceID: device.id, interactiveOnly: interactiveOnly,
                diffFromPrevious: diffFromPrevious, maxDepth: maxDepth)
        }
        if device.platform.isAppleSimulator {
            return axBridge.captureAppleSimulatorHierarchy(
                device: device, interactiveOnly: interactiveOnly, diffFromPrevious: diffFromPrevious, maxDepth: maxDepth
            )
        }
        throw OhmDeviceError.unsupportedAction(
            action: "snapshot", platform: device.platform,
            reason: "Physical iOS accessibility snapshot is not supported")
    }

    public func logs(
        deviceID: String, lastSeconds: Int = 30, maxLines: Int = 120, maxChars: Int = 8_000, filter: String? = nil
    ) async throws -> [OhmDeviceLogEntry] {
        let device = try await requireDevice(id: deviceID)
        let raw: String
        if device.platform.isAndroid {
            raw = try await runADB(device, ["logcat", "-d", "-t", "\(max(1, maxLines))"]).stdoutString
        } else if device.platform.isAppleSimulator {
            raw = try await runSimctl([
                "spawn", device.udid ?? device.id, "log", "show", "--last", "\(max(1, lastSeconds))s", "--style",
                "compact",
            ]).stdoutString
        } else {
            throw OhmDeviceError.unsupportedAction(
                action: "logs", platform: device.platform, reason: "Physical device logs require devicectl stream")
        }
        var lines = raw.split(whereSeparator: \.isNewline).map(String.init)
        if let f = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty {
            lines = lines.filter { $0.localizedCaseInsensitiveContains(f) }
        }
        var budget = max(128, maxChars)
        return lines.suffix(max(1, maxLines)).reversed().compactMap { line in
            guard line.count <= budget else { return nil }
            budget -= line.count + 1
            return OhmDeviceLogEntry(line: line)
        }.reversed()
    }

    // MARK: - Actions - Input & App Control

    public func act(deviceID: String, action: OhmDeviceAction) async throws -> OhmDeviceActionResult {
        let device = try await requireDevice(id: deviceID)
        if device.platform.isAndroid {
            return try await actAndroid(device: device, action: action)
        }
        if device.platform.isAppleSimulator {
            return try await actAppleSimulator(device: device, action: action)
        }
        throw OhmDeviceError.unsupportedAction(
            action: action.actionName, platform: device.platform,
            reason: "Physical iOS device control requires an active CoreDevice tunnel")
    }

    static func clampUnit(_ value: Double) -> Double {
        max(0, min(1, value))
    }

    static func androidShellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func androidInputTextArgument(_ text: String) -> String {
        androidShellQuote(text.replacingOccurrences(of: " ", with: "%s"))
    }

    static func resolveAndroidKeycode(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let mapped = androidLogicalKeycodes[trimmed.lowercased()] { return mapped }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard androidKeycodePattern?.firstMatch(in: trimmed, range: range) != nil else { return nil }
        return trimmed
    }

    static func validateAndroidPackageName(_ package: String) -> Bool {
        let range = NSRange(package.startIndex..., in: package)
        return androidPackagePattern?.firstMatch(in: package, range: range) != nil
    }

    static func parseAndroidWMSize(_ output: String) -> CGSize? {
        guard let regex = androidWMSizePattern else { return nil }
        let nsRange = NSRange(output.startIndex..., in: output)
        var physical: CGSize?
        var overrideSize: CGSize?
        for match in regex.matches(in: output, range: nsRange) {
            guard let full = Range(match.range, in: output),
                let wRange = Range(match.range(at: 1), in: output),
                let hRange = Range(match.range(at: 2), in: output),
                let width = Double(output[wRange]), let height = Double(output[hRange]),
                width > 0, height > 0
            else { continue }
            let size = CGSize(width: width, height: height)
            if output[full].lowercased().hasPrefix("override") {
                overrideSize = size
            } else {
                physical = size
            }
        }
        return overrideSize ?? physical
    }

    static func parseAdbAVDName(_ output: String) -> String? {
        for raw in output.split(whereSeparator: \.isNewline) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "OK" { continue }
            return trimmed
        }
        return nil
    }

    static func resolveNormalizedPoint(
        x: Double?, y: Double?, xNorm: Double?, yNorm: Double?, screenSize: CGSize?
    ) -> CGPoint? {
        if let xNorm, let yNorm {
            return CGPoint(x: clampUnit(xNorm), y: clampUnit(yNorm))
        }
        guard let x, let y else { return nil }
        if (0...1).contains(x) && (0...1).contains(y) {
            return CGPoint(x: x, y: y)
        }
        guard let size = screenSize, size.width > 0, size.height > 0 else { return nil }
        return CGPoint(x: clampUnit(x / size.width), y: clampUnit(y / size.height))
    }

    static func resolvePixelPoint(
        x: Double?, y: Double?, xNorm: Double?, yNorm: Double?, screenSize: CGSize?
    ) -> CGPoint? {
        if let xNorm, let yNorm {
            guard let size = screenSize, size.width > 0, size.height > 0 else { return nil }
            let nx = clampUnit(xNorm)
            let ny = clampUnit(yNorm)
            return CGPoint(x: (nx * max(1, size.width - 1)).rounded(), y: (ny * max(1, size.height - 1)).rounded())
        }
        guard let x, let y else { return nil }
        return CGPoint(x: x, y: y)
    }

    func resolvePoint(x: Double?, y: Double?, ref: String?, deviceID: String, actionName: String) throws -> CGPoint {
        if let ref {
            guard let el = axBridge.lastSnapshot(for: deviceID)?.element(ref: ref) else {
                throw OhmDeviceError.refNotFound(ref: ref, deviceID: deviceID)
            }
            return el.center
        }
        guard let x, let y else { throw OhmDeviceError.missingTargetCoordinates(actionName) }
        return CGPoint(x: x, y: y)
    }

    private func realAppleScreenSize(for device: OhmDeviceInfo) -> CGSize? {
        #if canImport(IOSurface)
            if let surface = captureIOSurface(for: device.id) {
                let size = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
                if size.width > 0, size.height > 0 {
                    cachedScreenSizes[device.id] = size
                    return size
                }
            }
        #endif
        if let cached = cachedScreenSizes[device.id], cached.width > 0, cached.height > 0 { return cached }
        if let size = device.screenSize, size.width > 0, size.height > 0 {
            cachedScreenSizes[device.id] = size
            return size
        }
        return nil
    }

    private func realAndroidScreenSize(for device: OhmDeviceInfo) async throws -> CGSize? {
        if let cached = cachedScreenSizes[device.id], cached.width > 0, cached.height > 0 { return cached }
        if let size = device.screenSize, size.width > 0, size.height > 0 {
            cachedScreenSizes[device.id] = size
            return size
        }
        let out = try await runADB(device, ["shell", "wm", "size"])
        if let parsed = Self.parseAndroidWMSize(out.stdoutString) {
            cachedScreenSizes[device.id] = parsed
            return parsed
        }
        return nil
    }

    private func resolveAppleNormalizedPoint(
        x: Double?, y: Double?, ref: String?, xNorm: Double?, yNorm: Double?, device: OhmDeviceInfo, actionName: String
    ) throws -> CGPoint {
        if let xNorm, let yNorm {
            return CGPoint(x: Self.clampUnit(xNorm), y: Self.clampUnit(yNorm))
        }
        let raw = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: actionName)
        guard
            let norm = Self.resolveNormalizedPoint(
                x: Double(raw.x), y: Double(raw.y), xNorm: nil, yNorm: nil,
                screenSize: realAppleScreenSize(for: device))
        else {
            throw OhmDeviceError.unsupportedAction(
                action: actionName, platform: device.platform,
                reason: "Framebuffer size unavailable for pixel coordinates; supply xNorm/yNorm in 0...1")
        }
        return norm
    }

    private func resolveAndroidPixelPoint(
        x: Double?, y: Double?, ref: String?, xNorm: Double?, yNorm: Double?, device: OhmDeviceInfo, actionName: String
    ) async throws -> CGPoint {
        if let xNorm, let yNorm {
            let size = try await realAndroidScreenSize(for: device)
            guard let pt = Self.resolvePixelPoint(x: nil, y: nil, xNorm: xNorm, yNorm: yNorm, screenSize: size) else {
                throw OhmDeviceError.unsupportedAction(
                    action: actionName, platform: .android,
                    reason: "Unable to determine Android screen size via 'wm size'")
            }
            return pt
        }
        return try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: actionName)
    }

    private func actAppleSimulator(device: OhmDeviceInfo, action: OhmDeviceAction) async throws -> OhmDeviceActionResult
    {
        let udid = device.udid ?? device.id
        func sim(_ args: [String], _ method: String, input: String? = nil, withOut: Bool = false) async throws
            -> OhmDeviceActionResult
        {
            let out = try await runSimctl(args, input: input)
            return OhmDeviceActionResult(
                method: method, output: withOut ? out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            )
        }
        func hidUnavailable(_ pt: CGPoint? = nil) -> OhmDeviceActionResult {
            OhmDeviceActionResult(
                ok: false, method: "hid-unavailable", resolvedPoint: pt,
                note: "SimulatorKit IndigoHID unavailable on this host")
        }
        switch action {
        case .tap(let x, let y, let ref, let xNorm, let yNorm):
            let n = try resolveAppleNormalizedPoint(
                x: x, y: y, ref: ref, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "tap")
            guard let hid = SimulatorHIDBridge.open(udid: udid) else { return hidUnavailable(n) }
            return OhmDeviceActionResult(ok: hid.tap(n), method: "simulatorKit-hid", resolvedPoint: n)
        case .doubleTap(let x, let y, let ref, let xNorm, let yNorm):
            let n = try resolveAppleNormalizedPoint(
                x: x, y: y, ref: ref, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "doubleTap")
            guard let hid = SimulatorHIDBridge.open(udid: udid) else { return hidUnavailable(n) }
            let ok =
                hid.tap(n)
                && {
                    usleep(80_000)
                    return hid.tap(n)
                }()
            return OhmDeviceActionResult(ok: ok, method: "simulatorKit-hid", resolvedPoint: n)
        case .longPress(let x, let y, let ref, let ms, let xNorm, let yNorm):
            let n = try resolveAppleNormalizedPoint(
                x: x, y: y, ref: ref, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "longPress")
            guard let hid = SimulatorHIDBridge.open(udid: udid) else { return hidUnavailable(n) }
            return OhmDeviceActionResult(
                ok: hid.tap(n, holdMs: max(100, ms)), method: "simulatorKit-hid", resolvedPoint: n)
        case .swipe(let x1, let y1, let x2, let y2, let ms, let xNorm, let yNorm, let endXNorm, let endYNorm):
            let start = try resolveAppleNormalizedPoint(
                x: x1, y: y1, ref: nil, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "swipe")
            let end = try resolveAppleNormalizedPoint(
                x: x2, y: y2, ref: nil, xNorm: endXNorm, yNorm: endYNorm, device: device, actionName: "swipe")
            guard let hid = SimulatorHIDBridge.open(udid: udid) else { return hidUnavailable() }
            return OhmDeviceActionResult(
                ok: hid.swipe(from: start, to: end, durationMs: ms), method: "simulatorKit-hid")
        case .type(let text):
            if let hid = SimulatorHIDBridge.open(udid: udid), hid.typeText(text) {
                return OhmDeviceActionResult(method: "simulatorKit-hid")
            }
            _ = try await runSimctl(["pbcopy", udid], input: text)
            return OhmDeviceActionResult(
                ok: false, method: "simctl-pbcopy-only", note: "Copied to pasteboard; HID typing unavailable")
        case .fill(let ref, let text):
            let n = try resolveAppleNormalizedPoint(
                x: nil, y: nil, ref: ref, xNorm: nil, yNorm: nil, device: device, actionName: "fill")
            if let hid = SimulatorHIDBridge.open(udid: udid), hid.tap(n) {
                usleep(250_000)
                if hid.typeText(text) { return OhmDeviceActionResult(method: "simulatorKit-hid", resolvedPoint: n) }
            }
            _ = try await runSimctl(["pbcopy", udid], input: text)
            return OhmDeviceActionResult(
                ok: false, method: "simctl-pbcopy-only", resolvedPoint: n,
                note: "Copied to pasteboard; HID fill unavailable")
        case .key(let code):
            guard let hid = SimulatorHIDBridge.open(udid: udid), hid.pressKey(name: code) else {
                throw OhmDeviceError.unsupportedAction(
                    action: "key(\(code))", platform: device.platform, reason: "SimulatorKit key bridge unavailable")
            }
            return OhmDeviceActionResult(method: "simulatorKit-hid")
        case .button(let b):
            guard let hid = SimulatorHIDBridge.open(udid: udid) else { return hidUnavailable() }
            let ok = hid.pressButton(b)
            return OhmDeviceActionResult(
                ok: ok, method: ok ? "simulatorKit-hid" : "hid-unsupported-button",
                note: ok ? nil : "Button '\(b.rawValue)' is not mapped for iOS Simulator")
        case .rotate:
            throw OhmDeviceError.unsupportedAction(
                action: "\(action)", platform: device.platform, reason: "Requires SimulatorKit rotation bridge")
        case .openURL(let url): return try await sim(["openurl", udid, url], "simctl-openurl")
        case .installApp(let path): return try await sim(["install", udid, path], "simctl-install")
        case .launchApp(let id, let args):
            return try await sim(["launch", udid, id] + args, "simctl-launch", withOut: true)
        case .terminateApp(let id): return try await sim(["terminate", udid, id], "simctl-terminate")
        case .setAppearance(let a):
            return try await sim(["ui", udid, "appearance", a.rawValue], "simctl-ui-appearance")
        case .setLocation(let lat, let lon):
            return try await sim(["location", udid, "set", "\(lat),\(lon)"], "simctl-location")
        case .setStatusBar(let time, let battery, let wifi, let cell):
            var args = ["status_bar", udid, "override"]
            if let time { args += ["--time", time] }
            if let battery { args += ["--batteryLevel", "\(battery)"] }
            if let wifi { args += ["--wifiBars", "\(wifi)"] }
            if let cell { args += ["--cellularBars", "\(cell)"] }
            return try await sim(args, "simctl-status-bar")
        case .pasteboardCopy(let text): return try await sim(["pbcopy", udid], "simctl-pbcopy", input: text)
        case .pasteboardPaste: return try await sim(["pbpaste", udid], "simctl-pbpaste", withOut: true)
        }
    }

    private func actAndroid(device: OhmDeviceInfo, action: OhmDeviceAction) async throws -> OhmDeviceActionResult {
        func sh(_ args: [String], _ method: String, _ pt: CGPoint? = nil) async throws -> OhmDeviceActionResult {
            _ = try await runADB(device, ["shell"] + args)
            return OhmDeviceActionResult(method: method, resolvedPoint: pt)
        }
        switch action {
        case .tap(let x, let y, let ref, let xNorm, let yNorm):
            let p = try await resolveAndroidPixelPoint(
                x: x, y: y, ref: ref, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "tap")
            return try await sh(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"], "adb-input-tap", p)
        case .doubleTap(let x, let y, let ref, let xNorm, let yNorm):
            let p = try await resolveAndroidPixelPoint(
                x: x, y: y, ref: ref, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "doubleTap")
            _ = try await sh(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"], "adb-input-doubletap", p)
            return try await sh(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"], "adb-input-doubletap", p)
        case .longPress(let x, let y, let ref, let ms, let xNorm, let yNorm):
            let p = try await resolveAndroidPixelPoint(
                x: x, y: y, ref: ref, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "longPress")
            return try await sh(
                ["input", "swipe", "\(Int(p.x))", "\(Int(p.y))", "\(Int(p.x))", "\(Int(p.y))", "\(ms)"],
                "adb-input-longpress", p)
        case .swipe(let x1, let y1, let x2, let y2, let ms, let xNorm, let yNorm, let endXNorm, let endYNorm):
            let start = try await resolveAndroidPixelPoint(
                x: x1, y: y1, ref: nil, xNorm: xNorm, yNorm: yNorm, device: device, actionName: "swipe")
            let end = try await resolveAndroidPixelPoint(
                x: x2, y: y2, ref: nil, xNorm: endXNorm, yNorm: endYNorm, device: device, actionName: "swipe")
            return try await sh(
                [
                    "input", "swipe",
                    "\(Int(start.x))", "\(Int(start.y))",
                    "\(Int(end.x))", "\(Int(end.y))",
                    "\(ms)",
                ],
                "adb-input-swipe")
        case .type(let text):
            guard !text.contains("\0") else {
                throw OhmDeviceError.unsupportedAction(
                    action: "type", platform: .android, reason: "Text contains null byte")
            }
            return try await sh(["input", "text", Self.androidInputTextArgument(text)], "adb-input-text")
        case .fill(let ref, let text):
            guard !text.contains("\0") else {
                throw OhmDeviceError.unsupportedAction(
                    action: "fill", platform: .android, reason: "Text contains null byte")
            }
            let p = try resolvePoint(x: nil, y: nil, ref: ref, deviceID: device.id, actionName: "fill")
            _ = try await sh(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"], "adb-input-fill", p)
            return try await sh(["input", "text", Self.androidInputTextArgument(text)], "adb-input-fill", p)
        case .key(let code):
            guard let keycode = Self.resolveAndroidKeycode(code) else {
                throw OhmDeviceError.unsupportedAction(
                    action: "key(\(code))", platform: .android, reason: "Unrecognized Android key name or code")
            }
            return try await sh(["input", "keyevent", keycode], "adb-input-keyevent")
        case .button(let b):
            return try await sh(["input", "keyevent", Self.androidKeycodes[b] ?? "KEYCODE_HOME"], "adb-input-button")
        case .rotate(let o):
            _ = try await sh(["settings", "put", "system", "accelerometer_rotation", "0"], "adb-rotation")
            return try await sh(
                ["settings", "put", "system", "user_rotation", Self.androidRotations[o] ?? "0"], "adb-rotation")
        case .openURL(let url):
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("\0"), !trimmed.contains("\n"), !trimmed.contains("\r") else {
                throw OhmDeviceError.unsupportedAction(
                    action: "openURL", platform: .android, reason: "Invalid URL")
            }
            return try await sh(
                ["am", "start", "-a", "android.intent.action.VIEW", "-d", Self.androidShellQuote(trimmed)],
                "adb-am-start")
        case .installApp(let path):
            _ = try await runADB(device, ["install", "-r", path])
            return OhmDeviceActionResult(method: "adb-install")
        case .launchApp(let id, _):
            guard Self.validateAndroidPackageName(id) else {
                throw OhmDeviceError.unsupportedAction(
                    action: "launchApp", platform: .android, reason: "Invalid Android package name")
            }
            return try await sh(
                ["monkey", "-p", Self.androidShellQuote(id), "-c", "android.intent.category.LAUNCHER", "1"],
                "adb-monkey-launch")
        case .terminateApp(let id):
            guard Self.validateAndroidPackageName(id) else {
                throw OhmDeviceError.unsupportedAction(
                    action: "terminateApp", platform: .android, reason: "Invalid Android package name")
            }
            return try await sh(["am", "force-stop", Self.androidShellQuote(id)], "adb-force-stop")
        case .setAppearance(let a):
            return try await sh(["cmd", "uimode", "night", a == .dark ? "yes" : "no"], "adb-uimode")
        case .setLocation, .setStatusBar, .pasteboardCopy, .pasteboardPaste:
            throw OhmDeviceError.unsupportedAction(
                action: "\(action)", platform: .android, reason: "Not implemented via plain adb shell")
        }
    }

    // MARK: - Actions - Private Helpers & Subprocesses

    private func bootHeadless(_ device: OhmDeviceInfo) async throws -> OhmDeviceInfo {
        if device.platform.isPhysical {
            throw OhmDeviceError.unsupportedAction(
                action: "boot", platform: device.platform, reason: "Physical devices cannot be booted remotely")
        }
        if device.platform.isAppleSimulator {
            let udid = device.udid ?? device.id
            _ = try await runSimctl(["boot", udid])
            _ = try await runSimctl(["bootstatus", udid, "-b"])
            return OhmDeviceInfo(
                id: device.id, name: device.name, platform: device.platform, state: .booted,
                osVersion: device.osVersion, runtime: device.runtime, model: device.model,
                screenSize: device.screenSize, udid: udid)
        }
        guard device.platform.isAndroid else {
            throw OhmDeviceError.unsupportedAction(
                action: "boot", platform: device.platform, reason: "Unsupported platform")
        }
        guard let emu = androidToolchain().emulatorPath else {
            throw OhmDeviceError.toolchainUnavailable("Android emulator binary not found")
        }
        let adb = try requireADB()
        let beforeList = try await commandRunner(adb, ["devices", "-l"], nil)
        let existingSerials = Set(Self.parseAdbDevices(beforeList.stdoutString).map(\.id))
        let avd = device.id.hasPrefix("avd:") ? String(device.id.dropFirst(4)) : device.name
        try detachedLauncher(
            emu, ["-avd", avd, "-no-window", "-no-audio", "-no-boot-anim", "-gpu", "swiftshader_indirect"])
        for _ in 0..<60 {
            let list = try await commandRunner(adb, ["devices", "-l"], nil)
            let newEmulators = Self.parseAdbDevices(list.stdoutString).filter {
                !existingSerials.contains($0.id) && $0.id.hasPrefix("emulator-") && $0.isBooted
            }
            for candidate in newEmulators {
                let nameOut = try? await commandRunner(adb, ["-s", candidate.id, "emu", "avd", "name"], nil)
                guard let nameOut, nameOut.exitCode == 0,
                    Self.parseAdbAVDName(nameOut.stdoutString) == avd
                else { continue }
                let boot = try await commandRunner(
                    adb, ["-s", candidate.id, "shell", "getprop", "sys.boot_completed"], nil)
                if boot.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                    return OhmDeviceInfo(
                        id: candidate.id, name: avd, platform: .android, state: .booted,
                        model: candidate.model ?? avd, isAvailable: true, isPhysical: false,
                        screenSize: candidate.screenSize, serial: candidate.id)
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        throw OhmDeviceError.bootTimedOut(device.id)
    }

    private func shutdownDevice(_ device: OhmDeviceInfo) async {
        if device.platform.isAppleSimulator {
            let udid = device.udid ?? device.id
            _ = try? await commandRunner("/usr/bin/xcrun", ["simctl", "shutdown", udid], nil)
            #if canImport(IOSurface)
                surfacePortCache.invalidate(for: udid)
            #endif
        } else if device.platform.isAndroid, let adb = androidToolchain().adbPath {
            _ = try? await commandRunner(adb, ["-s", device.serial ?? device.id, "emu", "kill"], nil)
        }
    }

    private func captureRawPNG(_ device: OhmDeviceInfo) async throws -> Data {
        if device.platform.isAndroid { return try await runADB(device, ["exec-out", "screencap", "-p"]).stdout }
        if device.platform.isAppleSimulator {
            return try await runSimctl(["io", device.udid ?? device.id, "screenshot", "--type=png", "-"]).stdout
        }
        throw OhmDeviceError.unsupportedAction(
            action: "screenshot", platform: device.platform, reason: "Physical capture requires active tunnel")
    }

    private func runADB(_ device: OhmDeviceInfo, _ args: [String]) async throws -> OhmCommandOutput {
        let out = try await commandRunner(try requireADB(), ["-s", device.serial ?? device.id] + args, nil)
        guard out.exitCode == 0 else {
            throw OhmDeviceError.commandFailed(
                command: "adb \(args.joined(separator: " "))", exitCode: out.exitCode, stderr: out.stderrString)
        }
        return out
    }

    private func runSimctl(_ args: [String], input: String? = nil) async throws -> OhmCommandOutput {
        let out = try await commandRunner("/usr/bin/xcrun", ["simctl"] + args, input.map { Data($0.utf8) })
        guard out.exitCode == 0 else {
            throw OhmDeviceError.commandFailed(
                command: "simctl \(args.first ?? "")", exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    private func requireDevice(id: String, allowCached: Bool = true) async throws -> OhmDeviceInfo {
        let match: (OhmDeviceInfo) -> Bool = {
            $0.id == id || $0.udid == id || $0.serial == id || $0.name.caseInsensitiveCompare(id) == .orderedSame
        }
        if allowCached {
            if let direct = cachedDevicesByID[id] { return direct }
            let cachedMatches = cachedDevicesByID.values.filter(match)
            if let leased = cachedMatches.first(where: { activeLeases[$0.id] != nil }) { return leased }
            if let booted = cachedMatches.first(where: \.isBooted) { return booted }
            if let any = cachedMatches.first { return any }
        }
        if let found = await listDevices().devices.first(where: match) { return found }
        if let found = await listDevices(forceRefresh: true).devices.first(where: match) { return found }
        throw OhmDeviceError.deviceNotFound(id)
    }

    private func androidToolchain() -> OhmAndroidToolchain {
        if let resolvedToolchain { return resolvedToolchain }
        let resolved = Self.resolveAndroidToolchain(fileExists: fileExists)
        resolvedToolchain = resolved
        return resolved
    }

    private func requireADB() throws -> String {
        guard let adb = androidToolchain().adbPath else {
            throw OhmDeviceError.toolchainUnavailable("Android SDK (adb) is not installed")
        }
        return adb
    }

    private func readLock(at url: URL) -> DeviceLockRecord? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DeviceLockRecord.self, from: $0) }
    }

    private func scheduleIdleShutdown(for deviceID: String) {
        cancelIdleShutdown(for: deviceID)
        let delay = max(0, idleTimeoutSeconds)
        idleShutdownTasks[deviceID] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.reapIdleDevices()
        }
    }

    private func cancelIdleShutdown(for deviceID: String) {
        idleShutdownTasks[deviceID]?.cancel()
        idleShutdownTasks.removeValue(forKey: deviceID)
    }

    private static func runSubprocess(
        executable: String, arguments: [String], stdinData: Data?
    ) async throws -> OhmCommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = arguments
                let (outPipe, errPipe) = (Pipe(), Pipe())
                (p.standardOutput, p.standardError) = (outPipe, errPipe)
                let inPipe = stdinData.map { _ in Pipe() }
                if let inPipe { p.standardInput = inPipe }
                do {
                    try p.run()
                    let group = DispatchGroup()
                    final class DataBox: @unchecked Sendable { var data = Data() }
                    let outBox = DataBox()
                    let errBox = DataBox()
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    if let stdinData, let inPipe {
                        try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? inPipe.fileHandleForWriting.close()
                    }
                    group.wait()
                    p.waitUntilExit()
                    continuation.resume(
                        returning: OhmCommandOutput(
                            stdout: outBox.data, stderr: errBox.data, exitCode: p.terminationStatus))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func launchDetached(executable: String, arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        (p.standardOutput, p.standardError, p.standardInput) = (
            FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice
        )
        try p.run()
    }
}
