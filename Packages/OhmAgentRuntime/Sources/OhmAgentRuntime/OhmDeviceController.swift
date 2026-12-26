import CoreGraphics
import Darwin
import Foundation
import ImageIO
import ObjectiveC
import Synchronization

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
        (self.devices, self.discoveredAt, self.activeLeases) = (devices, discoveredAt, activeLeases)
        (self.xcodeAvailable, self.devicectlAvailable, self.androidAvailable) = (
            xcodeAvailable, devicectlAvailable, androidAvailable
        )
        (self.androidSDKPath, self.adbPath, self.emulatorPath) = (androidSDKPath, adbPath, emulatorPath)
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
        x: Double? = nil, y: Double? = nil, ref: String? = nil, durationMs: Int = 800, xNorm: Double? = nil,
        yNorm: Double? = nil)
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
    var actionName: String { String(String(describing: self).prefix { $0 != "(" }) }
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

public enum OhmDeviceError: Error, LocalizedError, Sendable, Equatable, CustomStringConvertible {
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
        case .unsupportedAction(let act, let plat, let why): "\(act) unsupported on \(plat.rawValue): \(why)"
        case .bootTimedOut(let id): "Timed out waiting for device \(id) to finish booting"
        }
    }
    public var errorDescription: String? { description }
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
    let bootedByOhm: Bool?
    let deviceID: String?
    let lockKey: String?

    init(
        pid: Int32, owner: String, acquiredAt: Date, bootedByOhm: Bool? = nil, deviceID: String? = nil,
        lockKey: String? = nil
    ) {
        (self.pid, self.owner, self.acquiredAt, self.bootedByOhm, self.deviceID, self.lockKey) = (
            pid, owner, acquiredAt, bootedByOhm, deviceID, lockKey
        )
    }
}
private struct DeviceLease: Sendable {
    var owners: Set<String>
    var viewerOwners: Set<String> = []
    var lockKey: String
    var lockPath: String?
    var lastReleasedAt: Date?
    var closingGeneration: UInt64?
    var hasAnyHolder: Bool { !owners.isEmpty || !viewerOwners.isEmpty }
    var isClosing: Bool { closingGeneration != nil }
}
enum SimulatorHIDOperation: Sendable, Equatable {
    case tap(CGPoint, holdMs: Int)
    case typeText(String)
    case paste
}
private struct HeldFileLock: Sendable {
    let fd: Int32
    let owner, path: String
}
private enum AVDVerification: Sendable, Equatable {
    case matched
    case mismatched(actual: String)
    case unavailable
}

// `Darwin.flock` resolves to `struct flock` in Swift; bind libc `flock(2)` directly.
@_silgen_name("flock")
private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

#if canImport(IOSurface)
    private final class IOSurfacePortCache: @unchecked Sendable {
        private let lock = NSLock()
        private var portsByUDID: [String: AnyObject] = [:]
        private let ioSel = NSSelectorFromString("io")
        private let ioPortsSel = NSSelectorFromString("ioPorts")
        private let surfaceSel = NSSelectorFromString("unmaskedSurface")
        private let descriptorSel = NSSelectorFromString("descriptor")
        private let framebufferSel = NSSelectorFromString("framebufferSurface")
        func surface(for udid: String) -> IOSurfaceRef? {
            let key = udid.lowercased()
            if let cached = lock.withLock({ portsByUDID[key] }), let ref = extractSurface(cached) { return ref }
            guard let sim = OhmDeviceAXBridge.lookupSimDevice(udid: udid),
                let io = sim.perform(ioSel)?.takeUnretainedValue(),
                let ports = io.perform(ioPortsSel)?.takeUnretainedValue() as? [AnyObject],
                let hit = ports.lazy.compactMap({ p in self.extractSurface(p).map { (p, $0) } }).first
            else {
                invalidate(for: udid)
                return nil
            }
            lock.withLock { portsByUDID[key] = hit.0 }
            return hit.1
        }
        func invalidate(for udid: String) { lock.withLock { _ = portsByUDID.removeValue(forKey: udid.lowercased()) } }
        /// Xcode 27 moved a display's framebuffer from its port to the port's descriptor.
        private func extractSurface(_ port: AnyObject) -> IOSurfaceRef? {
            if let surface = surface(of: port, surfaceSel) { return surface }
            guard port.responds(to: descriptorSel),
                let descriptor = port.perform(descriptorSel)?.takeUnretainedValue()
            else { return nil }
            return surface(of: descriptor, framebufferSel)
        }
        private func surface(of owner: AnyObject, _ selector: Selector) -> IOSurfaceRef? {
            guard owner.responds(to: selector), let val = owner.perform(selector)?.takeUnretainedValue(),
                CFGetTypeID(val as CFTypeRef) == IOSurfaceGetTypeID()
            else { return nil }
            return unsafeDowncast(val as CFTypeRef, to: IOSurfaceRef.self)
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
    struct Hardware: Decodable { let reality, marketingName, productType, udid: String? }
    struct Props: Decodable { let name, osVersionNumber, bootState: String? }
    struct Connection: Decodable { let pairingState: String? }
    struct Properties: Decodable {
        let hardware: Hardware?
        let software, state: Props?
        let connection: Connection?
    }
    struct Device: Decodable {
        let identifier: String?
        let properties: Properties?
        let hardwareProperties: Hardware?
        let deviceProperties: Props?
        let connectionProperties: Connection?
    }
    let result: ResultBody
}

/// Safe `dlopen`/`dlsym`-guarded dynamic bridge into Xcode's `SimulatorKit` IndigoHID client.
private struct SimulatorHIDBridge: @unchecked Sendable {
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
    private struct Symbols: @unchecked Sendable {
        let mouse: MouseFn?
        let button: ButtonFn?
        let key: KeyFn?
    }

    private static let target: Int32 = 0x32
    private static let allocSel = NSSelectorFromString("alloc")
    private static let initSel = NSSelectorFromString("initWithDevice:error:")
    private static let sendSel = NSSelectorFromString("sendWithMessage:freeWhenDone:completionQueue:completion:")
    private static let symbols: Symbols? = {
        guard let devDir = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"),
            let h = dlopen(
                URL(fileURLWithPath: devDir).deletingLastPathComponent()
                    .appendingPathComponent("SharedFrameworks/SimulatorKit.framework/SimulatorKit").path,
                RTLD_LAZY)
        else { return nil }
        return Symbols(
            mouse: dlsym(h, "IndigoHIDMessageForMouseNSEvent").map { unsafeBitCast($0, to: MouseFn.self) },
            button: dlsym(h, "IndigoHIDMessageForButton").map { unsafeBitCast($0, to: ButtonFn.self) },
            key: dlsym(h, "IndigoHIDMessageForKeyboardArbitrary").map { unsafeBitCast($0, to: KeyFn.self) })
    }()
    private static let buttonCodes: [OhmDeviceButton: Int32] = [
        .home: 0, .lock: 1, .side: 1, .volumeUp: 2, .volumeDown: 3, .action: 4,
    ]
    private static let namedKeys: [String: Int32] = [
        "enter": 0x28, "return": 0x28, "escape": 0x29, "esc": 0x29, "backspace": 0x2A, "delete": 0x2A,
        "forwarddelete": 0x4C, "forward_delete": 0x4C, "del": 0x4C, "tab": 0x2B, "space": 0x2C,
        "right": 0x4F, "left": 0x50, "down": 0x51, "up": 0x52,
    ]
    private static let symbolPairs: [(String, String, Int32)] = [
        ("1", "!", 0x1E), ("2", "@", 0x1F), ("3", "#", 0x20), ("4", "$", 0x21), ("5", "%", 0x22), ("6", "^", 0x23),
        ("7", "&", 0x24), ("8", "*", 0x25), ("9", "(", 0x26), ("0", ")", 0x27), ("-", "_", 0x2D), ("=", "+", 0x2E),
        ("[", "{", 0x2F), ("]", "}", 0x30), ("\\", "|", 0x31), (";", ":", 0x33), ("'", "\"", 0x34), ("`", "~", 0x35),
        (",", "<", 0x36), (".", ">", 0x37), ("/", "?", 0x38), ("\n", "", 0x28), ("\t", "", 0x2B), (" ", "", 0x2C),
    ]

    private let client: AnyObject
    private let sendFn: SendIMP
    private let syms: Symbols

    static func open(udid: String) -> SimulatorHIDBridge? {
        guard let syms = symbols, let sim = OhmDeviceAXBridge.lookupSimDevice(udid: udid),
            let cls = NSClassFromString("SimulatorKit.SimDeviceLegacyHIDClient"),
            let allocM = class_getClassMethod(cls, allocSel),
            let initM = class_getInstanceMethod(cls, initSel),
            let sendM = class_getInstanceMethod(cls, sendSel),
            let rawAlloc = unsafeBitCast(method_getImplementation(allocM), to: AllocIMP.self)(cls, allocSel)
        else { return nil }
        var error: NSError?
        guard
            let rawClient = unsafeBitCast(method_getImplementation(initM), to: InitIMP.self)(
                rawAlloc, initSel, sim, &error)
        else { return nil }
        // `initWithDevice:error:` consumes `rawAlloc` and returns a +1 retained object.
        return SimulatorHIDBridge(
            client: Unmanaged<AnyObject>.fromOpaque(rawClient).takeRetainedValue(),
            sendFn: unsafeBitCast(method_getImplementation(sendM), to: SendIMP.self), syms: syms)
    }

    private static func sleepMs(_ ms: Int) async {
        try? await Task.sleep(for: .milliseconds(max(1, ms)))
    }

    private func send(_ msg: UnsafeMutableRawPointer?) async -> Bool {
        guard let msg else { return false }
        let resumed = Mutex(false)
        return await withCheckedContinuation { continuation in
            let finish: @Sendable (Bool) -> Void = { ok in
                guard
                    resumed.withLock({
                        if $0 { return false }
                        $0 = true
                        return true
                    })
                else { return }
                continuation.resume(returning: ok)
            }
            sendFn(client, Self.sendSel, msg, true, .global(qos: .userInitiated)) { error in
                finish(error == nil)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) {
                finish(false)
            }
        }
    }

    private func mouse(_ pt: CGPoint, _ type: Int64) async -> Bool {
        guard let fn = syms.mouse, pt.x.isFinite, pt.y.isFinite else { return false }
        var clamped = CGPoint(x: max(0, min(1, pt.x)), y: max(0, min(1, pt.y)))
        let msg = withUnsafePointer(to: &clamped) { fn($0, nil, Self.target, type, 1, 1, 0) }
        return await send(msg)
    }

    func tap(_ pt: CGPoint, holdMs: Int = 60) async -> Bool {
        guard await mouse(pt, 1) else { return false }
        await Self.sleepMs(max(20, OhmDeviceController.clampDurationMs(holdMs)))
        return await mouse(pt, 2)
    }

    func swipe(from a: CGPoint, to b: CGPoint, durationMs: Int) async -> Bool {
        guard await mouse(a, 1) else { return false }
        let totalMs = OhmDeviceController.clampDurationMs(durationMs)
        let steps = max(4, min(20, max(1, totalMs / 20)))
        let stepMs = max(20, totalMs / steps)
        for i in 1...steps {
            await Self.sleepMs(stepMs)
            let t = CGFloat(i) / CGFloat(steps)
            _ = await mouse(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), 6)
        }
        await Self.sleepMs(stepMs)
        return await mouse(b, 2)
    }

    func pressButton(_ button: OhmDeviceButton) async -> Bool {
        guard let fn = syms.button, let code = Self.buttonCodes[button], await send(fn(code, 1, Self.target)) else {
            return false
        }
        await Self.sleepMs(80)
        return await send(fn(code, 2, Self.target))
    }

    func pressKey(usage: Int32, shift: Bool = false, command: Bool = false) async -> Bool {
        guard let fn = syms.key else { return false }
        if command { _ = await send(fn(0xE3, 1)) }
        if shift { _ = await send(fn(0xE1, 1)) }
        let ok = await send(fn(usage, 1))
        await Self.sleepMs(18)
        _ = await send(fn(usage, 2))
        if shift { _ = await send(fn(0xE1, 2)) }
        if command {
            await Self.sleepMs(18)
            _ = await send(fn(0xE3, 2))
        }
        await Self.sleepMs(18)
        return ok
    }

    func paste() async -> Bool {
        guard let v = Self.usage(for: "v") else { return false }
        return await pressKey(usage: v.0, command: true)
    }

    func pressKey(name: String) async -> Bool {
        let lower = name.lowercased()
        if lower == "home" || lower == "lock" { return await pressButton(lower == "home" ? .home : .lock) }
        if let u = Self.namedKeys[lower] { return await pressKey(usage: u) }
        if lower.count == 1, let m = lower.first.flatMap(Self.usage(for:)) {
            return await pressKey(usage: m.0, shift: m.1)
        }
        guard let code = Int32(lower) else { return false }
        return await pressKey(usage: code)
    }

    func typeText(_ text: String) async -> Bool {
        guard syms.key != nil else { return false }
        for ch in text {
            guard let m = Self.usage(for: ch), await pressKey(usage: m.0, shift: m.1) else { return false }
        }
        return true
    }

    private static func usage(for ch: Character) -> (Int32, Bool)? {
        if let a = ch.asciiValue, (97...122).contains(a) { return (Int32(a - 97) + 4, false) }
        if let a = ch.asciiValue, (65...90).contains(a) { return (Int32(a - 65) + 4, true) }
        let s = String(ch)
        return symbolPairs.first { $0.0 == s || (!$0.1.isEmpty && $0.1 == s) }.map { ($0.2, $0.0 != s) }
    }
}

/// Pure-Swift, zero-daemon multi-platform simulator, emulator, and physical device engine
/// with headless lifecycle, exclusive lock leases, idle auto-shutdown, and dynamic CoreSimulator bridges.
public actor OhmDeviceController: OhmDeviceSurfaceProvider {
    // MARK: - Static Variables

    public static let shared = OhmDeviceController()
    public static let dockViewerOwner = "orbit-device-dock"
    public static let didActNotification = Notification.Name("ohm.device.didAct")
    public static let defaultIdleTimeoutSeconds: TimeInterval = 600
    public static let defaultDiscoveryCacheTTL: TimeInterval = 5
    public static let defaultAVDVerificationCacheTTL: TimeInterval = 2
    public static let maxDurationMs = 60_000
    private static let androidKeycodes: [OhmDeviceButton: String] = [
        .home: "KEYCODE_HOME", .back: "KEYCODE_BACK", .recent: "KEYCODE_APP_SWITCH", .menu: "KEYCODE_MENU",
        .lock: "KEYCODE_POWER", .side: "KEYCODE_POWER", .volumeUp: "KEYCODE_VOLUME_UP",
        .volumeDown: "KEYCODE_VOLUME_DOWN", .action: "KEYCODE_ENTER",
    ]
    private static let androidLogicalKeycodes: [String: String] = [
        "return": "KEYCODE_ENTER", "enter": "KEYCODE_ENTER", "delete": "KEYCODE_DEL", "backspace": "KEYCODE_DEL",
        "forwarddelete": "KEYCODE_FORWARD_DEL", "forward_delete": "KEYCODE_FORWARD_DEL", "del": "KEYCODE_FORWARD_DEL",
        "tab": "KEYCODE_TAB", "escape": "KEYCODE_ESCAPE", "esc": "KEYCODE_ESCAPE", "home": "KEYCODE_HOME",
        "lock": "KEYCODE_POWER", "up": "KEYCODE_DPAD_UP", "down": "KEYCODE_DPAD_DOWN", "left": "KEYCODE_DPAD_LEFT",
        "right": "KEYCODE_DPAD_RIGHT", "space": "KEYCODE_SPACE",
    ]
    private static let androidRotations: [OhmDeviceOrientation: String] = [
        .portrait: "0", .landscapeLeft: "1", .portraitUpsideDown: "2", .landscapeRight: "3",
    ]
    private static let simPlatformHints: [(String, OhmSimulatedPlatform)] = [
        ("watchos", .watchOS), ("tvos", .tvOS), ("xros", .visionOS), ("visionos", .visionOS),
    ]
    private static let simStates: [String: OhmDeviceState] = [
        "booted": .booted, "shutdown": .shutdown, "booting": .booting, "shutting down": .shuttingDown,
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
    private let simulatorHIDOverride: (@Sendable (String, SimulatorHIDOperation) async -> OhmDeviceActionResult)?
    private let fileExists: @Sendable (String) -> Bool
    private let now: @Sendable () -> Date
    private let isProcessAlive: @Sendable (Int32) -> Bool
    private let currentPID: Int32
    private var axBridge = OhmDeviceAXBridge()
    private var cachedDiscoveryByIncludePhysical: [Bool: OhmDeviceDiscoveryReport] = [:]
    private var inFlightDiscoveryByIncludePhysical: [Bool: Task<OhmDeviceDiscoveryReport, Never>] = [:]
    private var cachedDevicesByID: [String: OhmDeviceInfo] = [:]
    private var cachedScreenSizes: [String: CGSize] = [:]
    private var verifiedAVDCache: [String: (lockKey: String, verifiedAt: Date)] = [:]
    private var activeLeases: [String: DeviceLease] = [:]
    private var nextClosingGeneration: UInt64 = 0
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
            detachedLauncher: Self.launchDetached)
    }

    init(
        runDirectoryURL: URL, idleTimeoutSeconds: TimeInterval = OhmDeviceController.defaultIdleTimeoutSeconds,
        discoveryCacheTTL: TimeInterval = OhmDeviceController.defaultDiscoveryCacheTTL,
        commandRunner: @escaping @Sendable (String, [String], Data?) async throws -> OhmCommandOutput,
        detachedLauncher: @escaping @Sendable (String, [String]) throws -> Void = { _, _ in },
        simulatorHIDOverride: (@Sendable (String, SimulatorHIDOperation) async -> OhmDeviceActionResult)? = nil,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        now: @escaping @Sendable () -> Date = Date.init,
        isProcessAlive: @escaping @Sendable (Int32) -> Bool = { $0 > 0 && Darwin.kill($0, 0) == 0 },
        currentPID: Int32 = getpid()
    ) {
        self.runDirectoryURL = runDirectoryURL.standardizedFileURL
        (self.idleTimeoutSeconds, self.discoveryCacheTTL) = (idleTimeoutSeconds, discoveryCacheTTL)
        (self.commandRunner, self.detachedLauncher, self.fileExists) = (commandRunner, detachedLauncher, fileExists)
        self.simulatorHIDOverride = simulatorHIDOverride
        (self.now, self.isProcessAlive, self.currentPID) = (now, isProcessAlive, currentPID)
    }

    deinit {
        for task in idleShutdownTasks.values { task.cancel() }
        for fd in Set(lockFDs.values.map(\.fd)) {
            _ = posixFlock(fd, LOCK_UN)
            Darwin.close(fd)
        }
    }

    // MARK: - Actions - Discovery

    public func listDevices(forceRefresh: Bool = false, includePhysical: Bool = true) async -> OhmDeviceDiscoveryReport
    {
        if !forceRefresh, let cached = cachedDiscoveryByIncludePhysical[includePhysical],
            now().timeIntervalSince(cached.discoveredAt) < discoveryCacheTTL
        {
            return cached
        }
        if let inFlight = inFlightDiscoveryByIncludePhysical[includePhysical] {
            return await inFlight.value
        }
        let task = Task { await self.probeDevices(includePhysical: includePhysical) }
        inFlightDiscoveryByIncludePhysical[includePhysical] = task
        return await task.value
    }

    private func probeDevices(includePhysical: Bool) async -> OhmDeviceDiscoveryReport {
        let tc = androidToolchain()
        let runner = commandRunner
        let (devices, xcodeAvailable, devicectlOK) = await Self.discoverDevices(
            includePhysical: includePhysical, toolchain: tc, commandRunner: runner)
        for d in devices {
            cachedDevicesByID[d.id] = d
            if let s = d.screenSize, s.width > 0, s.height > 0 { cachedScreenSizes[d.id] = s }
        }
        let report = OhmDeviceDiscoveryReport(
            devices: devices, xcodeAvailable: xcodeAvailable, devicectlAvailable: devicectlOK,
            androidAvailable: tc.isAvailable, androidSDKPath: tc.sdkPath, adbPath: tc.adbPath,
            emulatorPath: tc.emulatorPath, discoveredAt: now(),
            activeLeases: activeLeases.compactMapValues {
                let all = $0.owners.union($0.viewerOwners)
                return all.isEmpty ? nil : all.sorted()
            })
        cachedDiscoveryByIncludePhysical[includePhysical] = report
        inFlightDiscoveryByIncludePhysical.removeValue(forKey: includePhysical)
        return report
    }

    private nonisolated static func discoverDevices(
        includePhysical: Bool, toolchain tc: OhmAndroidToolchain,
        commandRunner: @escaping @Sendable (String, [String], Data?) async throws -> OhmCommandOutput
    ) async -> (devices: [OhmDeviceInfo], xcodeAvailable: Bool, devicectlAvailable: Bool) {
        func run(_ exe: String, _ args: [String]) async -> OhmCommandOutput? {
            guard let out = try? await commandRunner(exe, args, nil), out.exitCode == 0 else { return nil }
            return out
        }
        var devices: [OhmDeviceInfo] = []
        let simOut = await run("/usr/bin/xcrun", ["simctl", "list", "devices", "available", "-j"])
        if let simOut { devices += parseSimctlDevices(simOut.stdout) }
        var devicectlOK = false
        if includePhysical {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-dc-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: tmp) }
            if await run("/usr/bin/xcrun", ["devicectl", "list", "devices", "--json-output", tmp.path]) != nil,
                let data = try? Data(contentsOf: tmp)
            {
                devicectlOK = true
                devices += parseDevicectlDevices(data)
            }
        }
        if let adb = tc.adbPath, let out = await run(adb, ["devices", "-l"]) {
            devices += parseAdbDevices(out.stdoutString).filter { includePhysical || !$0.isPhysical }
        }
        if let emu = tc.emulatorPath, let out = await run(emu, ["-list-avds"]) {
            devices += parseEmulatorAVDs(
                out.stdoutString, excluding: Set(devices.filter(\.platform.isAndroid).map(\.name)))
        }
        return (devices, simOut != nil, devicectlOK)
    }

    static func parseSimctlDevices(_ data: Data) -> [OhmDeviceInfo] {
        guard let decoded = try? JSONDecoder().decode(SimctlDeviceListPayload.self, from: data) else { return [] }
        return decoded.devices.sorted { $0.key < $1.key }.flatMap { runtime, entries in
            let lower = runtime.lowercased()
            let platform = simPlatformHints.first { lower.contains($0.0) }?.1 ?? .ios
            let parts = (runtime.split(separator: ".").last ?? "").split(separator: "-")
            let version = parts.count >= 3 ? parts.dropFirst().prefix(2).joined(separator: ".") : nil
            return entries.filter { $0.isAvailable != false }.map { e in
                OhmDeviceInfo(
                    id: e.udid, name: e.name, platform: platform, state: simStates[e.state.lowercased()] ?? .unknown,
                    osVersion: version, runtime: runtime,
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
                isPhysical: true, udid: id)
        }
    }

    static func parseAdbDevices(_ output: String) -> [OhmDeviceInfo] {
        output.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { return nil }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { return nil }
            let tok = parts[1].lowercased()
            let state: OhmDeviceState = tok == "device" ? .booted : tok == "offline" ? .disconnected : .unknown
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
        try throwIfClosing(matching: id)
        let device = try await requireDevice(id: id, allowCached: false)
        try throwIfClosing(matching: device.id)
        if Self.isUnsupportedPhysicalApple(device) { throw Self.unsupportedOpen(device) }
        if let (existingID, existingLease) = existingLeaseEntry(matching: device.id) {
            switch await verifyExpectedAVD(lockKey: existingLease.lockKey, device: device) {
            case .matched:
                break
            case .unavailable:
                throw OhmDeviceError.commandFailed(
                    command: "device_open", exitCode: 1,
                    stderr: "Could not verify running AVD identity for '\(device.id)' via adb.")
            case .mismatched:
                guard activeLeases[existingID]?.isClosing != true else {
                    throw closingError(deviceID: existingID, lease: existingLease)
                }
                clearDeviceState(id: existingID, lockKey: existingLease.lockKey)
                activeLeases.removeValue(forKey: existingID)
                releaseLocks(existingID, existingLease.lockKey)
            }
        }
        try throwIfClosing(matching: device.id)
        let existingKey = existingLeaseEntry(matching: device.id)?.1.lockKey
        let persistedKey = existingKey == nil ? try await verifiedPersistedLockKey(for: device, extra: [id]) : nil
        try throwIfClosing(matching: device.id)
        let transferredKey = try transferDockLeaseIfSoleOwner(matching: device.id, to: owner)
        let canonicalLockKey = transferredKey ?? existingKey ?? persistedKey ?? device.id
        let lockPath = try acquireLock(
            for: canonicalLockKey, owner: owner,
            bootedByOhm: bootedByOhm.contains(device.id) || bootedByOhm.contains(canonicalLockKey),
            deviceID: device.isBooted ? device.id : nil)
        cancelIdleShutdown(for: device.id)
        let wasBooted = device.isBooted
        var opened = device
        if !wasBooted {
            do {
                opened = try await bootHeadless(device)
                bootedByOhm.formUnion([opened.id, device.id, canonicalLockKey])
                persistLockRecord(for: canonicalLockKey, bootedByOhm: true, deviceID: opened.id)
            } catch {
                releaseLock(for: canonicalLockKey, owner: owner)
                throw error
            }
        }
        cancelIdleShutdown(for: opened.id)
        var lease = activeLeases[opened.id] ?? DeviceLease(owners: [], lockKey: canonicalLockKey, lockPath: lockPath)
        lease.owners.insert(owner)
        (lease.lockKey, lease.lockPath, lease.lastReleasedAt) = (canonicalLockKey, lockPath, nil)
        activeLeases[opened.id] = lease
        (cachedDevicesByID[opened.id], cachedDevicesByID[device.id]) = (opened, opened)
        invalidateSurfaceAndDiscovery(opened.id)
        verifiedAVDCache.removeValue(forKey: opened.id)
        verifiedAVDCache.removeValue(forKey: device.id)
        let isOwned =
            bootedByOhm.contains(opened.id) || bootedByOhm.contains(device.id)
            || bootedByOhm.contains(canonicalLockKey)
        return OhmDeviceOpenResult(
            device: opened, wasAlreadyBooted: wasBooted, bootedByOhm: isOwned,
            leaseOwner: owner, lockFilePath: lockPath, idleTimeoutSeconds: idleTimeoutSeconds)
    }

    private func transferDockLeaseIfSoleOwner(matching id: String, to newOwner: String) throws -> String? {
        guard newOwner != Self.dockViewerOwner,
            let (leasedID, lease) = existingLeaseEntry(matching: id),
            !lease.isClosing,
            lease.owners == [Self.dockViewerOwner]
        else { return nil }
        let isOwned = bootedByOhm.contains(leasedID) || bootedByOhm.contains(lease.lockKey)
        for key in Set([leasedID, lease.lockKey, id]) {
            guard let held = lockFDs[key], held.owner == Self.dockViewerOwner else { continue }
            let existing = readLock(at: URL(fileURLWithPath: held.path))
            let record = DeviceLockRecord(
                pid: currentPID, owner: newOwner, acquiredAt: now(),
                bootedByOhm: isOwned || (existing?.bootedByOhm == true),
                deviceID: existing?.deviceID ?? leasedID, lockKey: existing?.lockKey ?? key)
            try writeLockRecord(record, to: held.fd)
            lockFDs[key] = HeldFileLock(fd: held.fd, owner: newOwner, path: held.path)
        }
        var updated = lease
        updated.owners = [newOwner]
        updated.viewerOwners.insert(Self.dockViewerOwner)
        activeLeases[leasedID] = updated
        return lease.lockKey
    }

    public func openOrAttach(
        id: String, owner: String = "default", asViewer: Bool = false
    ) async throws -> OhmDeviceOpenResult {
        guard asViewer else { return try await openDevice(id: id, owner: owner) }
        try throwIfClosing(matching: id)
        if let (leasedID, lease) = existingLeaseEntry(matching: id), !lease.owners.isEmpty,
            let leasedDevice = cachedDevicesByID[leasedID]
        {
            return try attachViewerResult(device: leasedDevice, leasedID: leasedID, lease: lease, owner: owner)
        }
        let device = try await requireDevice(id: id, allowCached: false)
        try throwIfClosing(matching: id)
        try throwIfClosing(matching: device.id)
        if Self.isUnsupportedPhysicalApple(device) { throw Self.unsupportedOpen(device) }
        if let lease = activeLeases[device.id], !lease.owners.isEmpty {
            return try attachViewerResult(device: device, leasedID: device.id, lease: lease, owner: owner)
        }
        return try await openDevice(id: id, owner: owner)
    }

    public func detachViewer(id: String, viewerOwner: String) {
        let key = leaseKey(matching: id) ?? id
        guard var lease = activeLeases[key], !lease.isClosing, lease.viewerOwners.remove(viewerOwner) != nil else {
            return
        }
        finishLeaseUpdate(deviceID: key, lease: lease, releasedOwner: nil)
    }

    private func attachViewerResult(
        device: OhmDeviceInfo, leasedID: String, lease: DeviceLease, owner: String
    ) throws -> OhmDeviceOpenResult {
        if lease.isClosing { throw closingError(deviceID: leasedID, lease: lease) }
        if Self.isUnsupportedPhysicalApple(device) { throw Self.unsupportedOpen(device) }
        cancelIdleShutdown(for: leasedID)
        if !lease.owners.contains(owner) { activeLeases[leasedID]?.viewerOwners.insert(owner) }
        return OhmDeviceOpenResult(
            device: device, wasAlreadyBooted: device.isBooted,
            bootedByOhm: bootedByOhm.contains(leasedID) || bootedByOhm.contains(lease.lockKey),
            leaseOwner: owner, lockFilePath: lease.lockPath, idleTimeoutSeconds: idleTimeoutSeconds)
    }

    private func existingLeaseEntry(matching id: String) -> (String, DeviceLease)? {
        if let lease = activeLeases[id] { return (id, lease) }
        let avdID = id.hasPrefix("avd:") ? id : "avd:\(id)"
        return activeLeases.first { $0.value.lockKey == id || $0.value.lockKey == avdID }
    }

    private func leaseKey(matching id: String) -> String? { existingLeaseEntry(matching: id)?.0 }

    private func releaseLocks(_ id: String, _ lockKey: String, owner: String? = nil) {
        releaseLock(for: lockKey, owner: owner)
        if lockKey != id { releaseLock(for: id, owner: owner) }
    }

    private func closingError(deviceID: String, lease: DeviceLease) -> OhmDeviceError {
        .deviceLocked(
            deviceID: deviceID, ownerPID: currentPID,
            lockPath: lease.lockPath ?? lockFileURL(for: lease.lockKey).path)
    }

    private func throwIfClosing(matching id: String) throws {
        if let (leasedID, lease) = existingLeaseEntry(matching: id), lease.isClosing {
            throw closingError(deviceID: leasedID, lease: lease)
        }
    }

    private func finishLeaseUpdate(deviceID: String, lease: DeviceLease, releasedOwner: String?) {
        if let existing = activeLeases[deviceID], existing.isClosing { return }
        var updated = lease
        if let releasedOwner, updated.owners.isEmpty {
            releaseLocks(deviceID, updated.lockKey, owner: releasedOwner)
        }
        guard !updated.hasAnyHolder else {
            updated.lastReleasedAt = nil
            activeLeases[deviceID] = updated
            return
        }
        releaseLocks(deviceID, updated.lockKey)
        if bootedByOhm.contains(deviceID) || bootedByOhm.contains(updated.lockKey) {
            updated.lastReleasedAt = now()
            activeLeases[deviceID] = updated
            scheduleIdleShutdown(for: deviceID)
        } else {
            activeLeases.removeValue(forKey: deviceID)
        }
    }

    private func clearDeviceState(id: String, lockKey: String) {
        bootedByOhm.subtract([id, lockKey])
        verifiedAVDCache.removeValue(forKey: id)
        axBridge.clearSnapshot(for: id)
        cachedScreenSizes.removeValue(forKey: id)
        for key in [id, lockKey] { cachedDevicesByID.removeValue(forKey: key) }
        invalidateSurfaceAndDiscovery(id)
    }

    public func releaseLease(deviceID: String, owner: String = "default") {
        let key = leaseKey(matching: deviceID) ?? deviceID
        guard var lease = activeLeases[key], !lease.isClosing else { return }
        let removedPrimary = lease.owners.remove(owner) != nil
        let removedViewer = lease.viewerOwners.remove(owner) != nil
        guard removedPrimary || removedViewer else { return }
        finishLeaseUpdate(deviceID: key, lease: lease, releasedOwner: removedPrimary ? owner : nil)
    }

    @discardableResult
    public func closeDevice(id: String, owner: String = "default", forceShutdown: Bool = false) async throws -> Bool {
        var resolvedEntry = existingLeaseEntry(matching: id)
        var resolvedDevice: OhmDeviceInfo?
        if resolvedEntry == nil {
            resolvedDevice = try? await requireDevice(id: id, allowCached: true)
            if let resolved = resolvedDevice { resolvedEntry = existingLeaseEntry(matching: resolved.id) }
        }
        guard let (key, lease) = resolvedEntry else {
            return try await closePersistedLockDevice(
                id: id, owner: owner, forceShutdown: forceShutdown, resolvedDevice: resolvedDevice)
        }
        guard !lease.isClosing else { return false }
        let isPrimaryOwner = lease.owners.contains(owner)
        guard isPrimaryOwner || lease.viewerOwners.contains(owner) else { return false }
        if !isPrimaryOwner {
            detachViewer(id: key, viewerOwner: owner)
            return false
        }
        cancelIdleShutdown(for: key)
        var updated = lease
        updated.owners.remove(owner)
        let isOwned = bootedByOhm.contains(key) || bootedByOhm.contains(updated.lockKey)
        if isOwned && (forceShutdown || !updated.hasAnyHolder) {
            nextClosingGeneration &+= 1
            let generation = nextClosingGeneration
            var closingLease = lease
            closingLease.closingGeneration = generation
            activeLeases[key] = closingLease
            let didShutdown: Bool
            if let device = try? await requireDevice(id: key) {
                switch await verifyExpectedAVD(lockKey: closingLease.lockKey, device: device) {
                case .matched:
                    didShutdown = await shutdownDevice(device)
                case .mismatched:
                    didShutdown = false
                case .unavailable:
                    if activeLeases[key]?.closingGeneration == generation {
                        activeLeases[key]?.closingGeneration = nil
                    }
                    return false
                }
            } else {
                didShutdown = false
            }
            if activeLeases[key]?.closingGeneration == generation {
                clearDeviceState(id: key, lockKey: closingLease.lockKey)
                activeLeases.removeValue(forKey: key)
                releaseLocks(key, closingLease.lockKey)
            }
            return didShutdown
        }
        finishLeaseUpdate(deviceID: key, lease: updated, releasedOwner: owner)
        return false
    }

    private func closePersistedLockDevice(
        id: String, owner: String, forceShutdown: Bool, resolvedDevice: OhmDeviceInfo? = nil
    ) async throws -> Bool {
        let discovered = await listDevices(forceRefresh: true).devices
        let resolved = resolvedDevice ?? discovered.first(where: Self.deviceMatcher(for: id))
        var candidates = Self.lockCandidates(for: resolved, extra: [id])
        let avdID = id.hasPrefix("avd:") ? id : "avd:\(id)"
        candidates.insert(avdID)
        if id.hasPrefix("avd:") { candidates.insert(String(id.dropFirst(4))) }
        guard let url = findPersistedLockURL(matching: candidates) else { return false }
        let fd = Darwin.open(url.path, O_RDWR)
        guard fd >= 0 else { return false }
        var locked = false
        defer {
            if locked { _ = posixFlock(fd, LOCK_UN) }
            Darwin.close(fd)
        }
        guard posixFlock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw OhmDeviceError.deviceLocked(deviceID: id, ownerPID: readLock(at: url)?.pid ?? 0, lockPath: url.path)
        }
        locked = true
        guard let record = readLock(at: url) else {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        guard record.pid == currentPID || !isProcessAlive(record.pid) else {
            throw OhmDeviceError.deviceLocked(deviceID: id, ownerPID: record.pid, lockPath: url.path)
        }
        guard record.bootedByOhm == true, forceShutdown || record.owner == owner else { return false }
        let targetID = record.deviceID ?? resolved?.id ?? id
        var device = discovered.first(where: Self.deviceMatcher(for: targetID))
        if device == nil { device = try? await requireDevice(id: targetID) }
        var didShutdown = false
        if let device {
            if let lockKey = record.lockKey {
                switch await verifyExpectedAVD(lockKey: lockKey, device: device) {
                case .matched:
                    didShutdown = await shutdownDevice(device)
                case .mismatched:
                    try? FileManager.default.removeItem(at: url)
                    return false
                case .unavailable:
                    return false
                }
            } else {
                didShutdown = await shutdownDevice(device)
            }
        }
        clearDeviceState(id: device?.id ?? targetID, lockKey: record.lockKey ?? id)
        if targetID != id { clearDeviceState(id: id, lockKey: record.lockKey ?? id) }
        try? FileManager.default.removeItem(at: url)
        return didShutdown
    }

    public func reapIdleDevices() async {
        let current = now()
        let due = activeLeases.compactMap { id, lease -> (String, String)? in
            guard !lease.hasAnyHolder, !lease.isClosing,
                bootedByOhm.contains(id) || bootedByOhm.contains(lease.lockKey),
                let at = lease.lastReleasedAt,
                current.timeIntervalSince(at) >= idleTimeoutSeconds
            else { return nil }
            return (id, lease.lockKey)
        }
        for (id, lockKey) in due { await shutdownIdleDevice(id: id, lockKey: lockKey) }
    }

    private func shutdownIdleDevice(id: String, lockKey: String) async {
        let reapOwner = "__ohm_idle_reaper__"
        guard (try? acquireLock(for: lockKey, owner: reapOwner)) != nil else { return }
        defer { releaseLocks(id, lockKey, owner: reapOwner) }
        guard let lease = activeLeases[id], !lease.isClosing, !lease.hasAnyHolder,
            bootedByOhm.contains(id) || bootedByOhm.contains(lockKey)
        else { return }
        cancelIdleShutdown(for: id)
        nextClosingGeneration &+= 1
        let generation = nextClosingGeneration
        var closingLease = lease
        closingLease.closingGeneration = generation
        activeLeases[id] = closingLease
        if let device = try? await requireDevice(id: id) {
            switch await verifyExpectedAVD(lockKey: lockKey, device: device) {
            case .matched:
                await shutdownDevice(device)
            case .mismatched:
                break
            case .unavailable:
                if activeLeases[id]?.closingGeneration == generation {
                    activeLeases[id]?.closingGeneration = nil
                }
                return
            }
        }
        if activeLeases[id]?.closingGeneration == generation {
            clearDeviceState(id: id, lockKey: lockKey)
            activeLeases.removeValue(forKey: id)
        }
    }

    public func hasActiveLease(for deviceID: String) -> Bool { activeLeases[deviceID]?.hasAnyHolder ?? false }

    /// The booted devices `owner` works in, by name. It runs no command, so it can be asked often.
    public func leasedDevices(by owner: String) -> [OhmDeviceInfo] {
        activeLeases.compactMap { id, lease in
            guard lease.owners.contains(owner), !lease.isClosing, let device = cachedDevicesByID[id], device.isBooted
            else { return nil }
            return device
        }
        .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    public func releaseAllLeases(forOwner owner: String) async {
        let heldIDs = activeLeases.compactMap { id, lease in
            (lease.owners.contains(owner) || lease.viewerOwners.contains(owner)) ? id : nil
        }
        for id in heldIDs {
            _ = try? await closeDevice(id: id, owner: owner, forceShutdown: false)
        }
    }
    public func isOwnedBoot(_ deviceID: String) -> Bool { bootedByOhm.contains(deviceID) }
    public func canShutDown(deviceID: String, owner: String) -> Bool {
        guard let (key, lease) = existingLeaseEntry(matching: deviceID), !lease.isClosing else { return false }
        let isOwned = bootedByOhm.contains(key) || bootedByOhm.contains(lease.lockKey)
        return isOwned && lease.owners == [owner]
    }

    func acquireLock(
        for key: String, owner: String, bootedByOhm isOwnedBoot: Bool = false, deviceID: String? = nil
    ) throws -> String {
        if let held = lockFDs[key] {
            if held.owner == owner { return held.path }
            throw OhmDeviceError.deviceLocked(deviceID: key, ownerPID: currentPID, lockPath: held.path)
        }
        let url = lockFileURL(for: key)
        if let lease = existingLeaseEntry(matching: key)?.1, lease.owners.contains(where: { $0 != owner }) {
            throw OhmDeviceError.deviceLocked(
                deviceID: key, ownerPID: currentPID, lockPath: lease.lockPath ?? url.path)
        }
        try FileManager.default.createDirectory(at: runDirectoryURL, withIntermediateDirectories: true)
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw OhmDeviceError.deviceLocked(deviceID: key, ownerPID: 0, lockPath: url.path) }
        func fail(_ pid: Int32, unlock: Bool) -> OhmDeviceError {
            if unlock { _ = posixFlock(fd, LOCK_UN) }
            Darwin.close(fd)
            return .deviceLocked(deviceID: key, ownerPID: pid, lockPath: url.path)
        }
        let existingBeforeLock = readLock(at: url)
        guard posixFlock(fd, LOCK_EX | LOCK_NB) == 0 else { throw fail(existingBeforeLock?.pid ?? 0, unlock: false) }
        let existing = readLock(at: url)
        if let e = existing,
            (e.pid == currentPID && e.owner != owner) || (e.pid != currentPID && isProcessAlive(e.pid))
        {
            throw fail(e.pid, unlock: true)
        }
        let effectiveBootedByOhm = isOwnedBoot || bootedByOhm.contains(key) || (existing?.bootedByOhm == true)
        let effectiveDeviceID = deviceID ?? existing?.deviceID
        if effectiveBootedByOhm {
            bootedByOhm.insert(key)
            if let effectiveDeviceID { bootedByOhm.insert(effectiveDeviceID) }
        }
        let record = DeviceLockRecord(
            pid: currentPID, owner: owner, acquiredAt: now(), bootedByOhm: effectiveBootedByOhm,
            deviceID: effectiveDeviceID, lockKey: key)
        try writeLockRecord(record, to: fd)
        lockFDs[key] = HeldFileLock(fd: fd, owner: owner, path: url.path)
        return url.path
    }

    private func writeLockRecord(_ record: DeviceLockRecord, to fd: Int32) throws {
        let data = try JSONEncoder().encode(record)
        _ = Darwin.ftruncate(fd, 0)
        _ = Darwin.lseek(fd, 0, SEEK_SET)
        _ = PrivateFile.writeAll(data, to: fd)
    }

    private func persistLockRecord(for key: String, bootedByOhm owned: Bool, deviceID: String? = nil) {
        guard let held = lockFDs[key] else { return }
        let existing = readLock(at: URL(fileURLWithPath: held.path))
        let record = DeviceLockRecord(
            pid: currentPID, owner: held.owner, acquiredAt: now(),
            bootedByOhm: owned || (existing?.bootedByOhm == true),
            deviceID: deviceID ?? existing?.deviceID, lockKey: key)
        try? writeLockRecord(record, to: held.fd)
    }

    private func lockFiles() -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: runDirectoryURL.path) else {
            return []
        }
        return names.filter { $0.hasPrefix("device-") && $0.hasSuffix(".lock") }.sorted()
            .map { runDirectoryURL.appendingPathComponent($0) }
    }

    private func findPersistedLockURLs(matching candidates: Set<String>) -> [URL] {
        let files = lockFiles()
        let fileNames = Set(candidates.map { lockFileURL(for: $0).lastPathComponent })
        var ordered: [URL] = []
        var seen: Set<URL> = []
        for url in files where fileNames.contains(url.lastPathComponent) {
            if seen.insert(url).inserted { ordered.append(url) }
        }
        for url in files where !seen.contains(url) {
            guard let record = readLock(at: url) else { continue }
            if let devID = record.deviceID, candidates.contains(devID) {
                if seen.insert(url).inserted { ordered.append(url) }
            } else if let lockKey = record.lockKey, candidates.contains(lockKey) {
                if seen.insert(url).inserted { ordered.append(url) }
            }
        }
        return ordered
    }

    private func findPersistedLockURL(matching candidates: Set<String>) -> URL? {
        findPersistedLockURLs(matching: candidates).first
    }

    private func verifyExpectedAVD(
        lockKey: String, device: OhmDeviceInfo, allowCached: Bool = false
    ) async -> AVDVerification {
        guard lockKey.hasPrefix("avd:"), device.platform == .android, device.id.hasPrefix("emulator-") else {
            return .matched
        }
        if allowCached, let cached = verifiedAVDCache[device.id], cached.lockKey == lockKey,
            now().timeIntervalSince(cached.verifiedAt) < Self.defaultAVDVerificationCacheTTL
        {
            return .matched
        }
        if !allowCached { verifiedAVDCache.removeValue(forKey: device.id) }
        let expectedAVD = String(lockKey.dropFirst(4))
        guard let adb = androidToolchain().adbPath,
            let nameOut = try? await commandRunner(adb, ["-s", device.id, "emu", "avd", "name"], nil),
            nameOut.exitCode == 0,
            let actualAVD = Self.parseAdbAVDName(nameOut.stdoutString)
        else {
            verifiedAVDCache.removeValue(forKey: device.id)
            return .unavailable
        }
        guard actualAVD == expectedAVD else {
            verifiedAVDCache.removeValue(forKey: device.id)
            return .mismatched(actual: actualAVD)
        }
        if allowCached { verifiedAVDCache[device.id] = (lockKey: lockKey, verifiedAt: now()) }
        return .matched
    }

    private func verifiedPersistedLockKey(for device: OhmDeviceInfo, extra: [String] = []) async throws -> String? {
        let candidates = Self.lockCandidates(for: device, extra: extra)
        for url in findPersistedLockURLs(matching: candidates) {
            guard let record = readLock(at: url), let lockKey = record.lockKey else { continue }
            switch await verifyExpectedAVD(lockKey: lockKey, device: device) {
            case .matched:
                return lockKey
            case .mismatched:
                if record.pid == currentPID || !isProcessAlive(record.pid) {
                    try? FileManager.default.removeItem(at: url)
                }
            case .unavailable:
                if record.pid != currentPID && isProcessAlive(record.pid) {
                    throw OhmDeviceError.deviceLocked(deviceID: device.id, ownerPID: record.pid, lockPath: url.path)
                }
                throw OhmDeviceError.commandFailed(
                    command: "device_lock", exitCode: 1,
                    stderr: "Could not verify persisted AVD lock for '\(device.id)' via adb.")
            }
        }
        return nil
    }

    private static func lockCandidates(for device: OhmDeviceInfo?, extra: [String] = []) -> Set<String> {
        var set = Set(extra)
        if let device {
            set.formUnion([device.id, device.udid, device.serial].compactMap { $0 })
            if device.platform.isAndroid { set.insert("avd:\(device.name)") }
        }
        return set
    }

    func releaseLock(for deviceID: String, owner: String? = nil) {
        let held = lockFDs[deviceID]
        if let held, let owner, held.owner != owner { return }
        if held != nil { lockFDs.removeValue(forKey: deviceID) }
        let url = lockFileURL(for: deviceID)
        if let e = readLock(at: url), e.pid == currentPID, owner == nil || e.owner == owner {
            try? FileManager.default.removeItem(at: url)
        }
        if let held {
            _ = posixFlock(held.fd, LOCK_UN)
            Darwin.close(held.fd)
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
            try await captureRawImage(device, format: format), maxDimension: maxWidth, format: format,
            jpegQuality: jpegQuality)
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
            if device.platform.isAppleSimulator, let s = captureIOSurface(for: device.id) {
                return OhmDeviceSurfaceHandle(
                    deviceID: device.id, platform: device.platform,
                    pixelSize: CGSize(width: IOSurfaceGetWidth(s), height: IOSurfaceGetHeight(s)),
                    ioSurfaceID: IOSurfaceGetID(s), isZeroCopy: true)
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
        let data = try await captureRawImage(try await requireDevice(id: deviceID), format: .png)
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
        if Self.isUnsupportedPhysicalApple(device) {
            throw Self.unsupported(
                "snapshot", device.platform, "Physical Apple accessibility snapshot is not supported")
        }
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
        throw Self.unsupported("snapshot", device.platform, "Physical iOS accessibility snapshot is not supported")
    }

    public func logs(
        deviceID: String, lastSeconds: Int = 30, maxLines: Int = 120, maxChars: Int = 8_000, filter: String? = nil
    ) async throws -> [OhmDeviceLogEntry] {
        let device = try await requireDevice(id: deviceID)
        if Self.isUnsupportedPhysicalApple(device) {
            throw Self.unsupported("logs", device.platform, "Physical device logs require devicectl stream")
        }
        let raw: String
        if device.platform.isAndroid {
            raw = try await runADB(device, ["logcat", "-d", "-t", "\(max(1, maxLines))"]).stdoutString
        } else if device.platform.isAppleSimulator {
            raw = try await runSimctl([
                "spawn", device.udid ?? device.id, "log", "show", "--last", "\(max(1, lastSeconds))s", "--style",
                "compact",
            ]).stdoutString
        } else {
            throw Self.unsupported("logs", device.platform, "Physical device logs require devicectl stream")
        }
        let needle = filter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
            .filter { needle.isEmpty || $0.localizedCaseInsensitiveContains(needle) }
        var budget = max(128, maxChars)
        return lines.suffix(max(1, maxLines)).reversed().compactMap { line in
            guard line.count <= budget else { return nil }
            budget -= line.count + 1
            return OhmDeviceLogEntry(line: line)
        }.reversed()
    }

    // MARK: - Actions - Input & App Control

    public func act(
        deviceID: String, action: OhmDeviceAction, owner: String = "default"
    ) async throws -> OhmDeviceActionResult {
        let device = try await requireDevice(id: deviceID)
        if Self.isUnsupportedPhysicalApple(device) {
            throw Self.unsupported(
                action.actionName, device.platform, "Physical Apple device control requires an active CoreDevice tunnel"
            )
        }
        try await ensureLeaseForAction(device: device, owner: owner)
        let result: OhmDeviceActionResult
        if device.platform.isAndroid {
            result = try await actAndroid(device: device, action: action)
        } else if device.platform.isAppleSimulator {
            result = try await actAppleSimulator(device: device, action: action)
        } else {
            throw Self.unsupported(
                action.actionName, device.platform, "Physical iOS device control requires an active CoreDevice tunnel")
        }
        if result.ok { NotificationCenter.default.post(name: Self.didActNotification, object: device.id) }
        return result
    }

    private func ensureLeaseForAction(device: OhmDeviceInfo, owner: String) async throws {
        try throwIfClosing(matching: device.id)
        if let lease = activeLeases[device.id] {
            let allowCached = lease.owners.contains(owner) || lease.viewerOwners.contains(owner)
            switch await verifyExpectedAVD(lockKey: lease.lockKey, device: device, allowCached: allowCached) {
            case .matched:
                break
            case .mismatched(let actual):
                try throwIfClosing(matching: device.id)
                let expectedAVD = String(lease.lockKey.dropFirst(4))
                clearDeviceState(id: device.id, lockKey: lease.lockKey)
                activeLeases.removeValue(forKey: device.id)
                releaseLocks(device.id, lease.lockKey)
                throw OhmDeviceError.commandFailed(
                    command: "device_act", exitCode: 1,
                    stderr:
                        "Android emulator '\(device.id)' now hosts AVD '\(actual)' instead of expected '\(expectedAVD)'; re-open the target device."
                )
            case .unavailable:
                throw OhmDeviceError.commandFailed(
                    command: "device_act", exitCode: 1,
                    stderr: "Could not verify running AVD identity for '\(device.id)' via adb.")
            }
        }
        try throwIfClosing(matching: device.id)
        if let lease = activeLeases[device.id] {
            if lease.owners.contains(owner) || (!lease.owners.isEmpty && lease.viewerOwners.contains(owner)) {
                cancelIdleShutdown(for: device.id)
                return
            }
            if !lease.owners.isEmpty {
                throw OhmDeviceError.deviceLocked(
                    deviceID: device.id, ownerPID: currentPID,
                    lockPath: lease.lockPath ?? lockFileURL(for: lease.lockKey).path)
            }
            let lockPath = try acquireLock(for: lease.lockKey, owner: owner)
            cancelIdleShutdown(for: device.id)
            activeLeases[device.id]?.viewerOwners.remove(owner)
            activeLeases[device.id]?.owners.insert(owner)
            activeLeases[device.id]?.lockPath = lockPath
            activeLeases[device.id]?.lastReleasedAt = nil
            return
        }
        let persistedKey = try await verifiedPersistedLockKey(for: device)
        let canonicalLockKey =
            existingLeaseEntry(matching: device.id)?.1.lockKey
            ?? persistedKey
            ?? device.id
        let lockPath = try acquireLock(
            for: canonicalLockKey, owner: owner,
            bootedByOhm: bootedByOhm.contains(device.id) || bootedByOhm.contains(canonicalLockKey),
            deviceID: device.isBooted ? device.id : nil)
        cancelIdleShutdown(for: device.id)
        activeLeases[device.id] = DeviceLease(owners: [owner], lockKey: canonicalLockKey, lockPath: lockPath)
    }

    static func clampUnit(_ value: Double) -> Double { value.isFinite ? max(0, min(1, value)) : 0 }
    static func clampDurationMs(_ ms: Int) -> Int { max(0, min(maxDurationMs, ms)) }
    static func clampDurationMs(_ ms: Double) -> Int {
        guard ms.isFinite else { return 0 }
        return Int(max(0, min(Double(maxDurationMs), ms.rounded())))
    }
    static func clampPixelCoordinate(_ value: Double, maxExtent: Double? = nil) -> Int {
        guard value.isFinite else { return 0 }
        let limit = maxExtent.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 100_000
        return Int(max(0, min(min(limit, Double(Int32.max)), value.rounded())))
    }
    static func androidShellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    static func androidInputTextArgument(_ text: String) -> String {
        androidShellQuote(text.replacingOccurrences(of: " ", with: "%s"))
    }
    static func isAndroidASCIIInput(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.isASCII)
    }
    static func containsNonASCII(_ text: String) -> Bool {
        text.unicodeScalars.contains { !$0.isASCII }
    }
    static func resolveAndroidKeycode(_ code: String) -> String? {
        let t = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let mapped = androidLogicalKeycodes[t.lowercased()] { return mapped }
        return androidKeycodePattern?.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil ? t : nil
    }
    static func validateAndroidPackageName(_ package: String) -> Bool {
        androidPackagePattern?.firstMatch(in: package, range: NSRange(package.startIndex..., in: package)) != nil
    }
    static func parseAdbAVDName(_ output: String) -> String? {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0 != "OK" }
    }

    static func parseAndroidWMSize(_ output: String) -> CGSize? {
        guard let regex = androidWMSizePattern else { return nil }
        var (physical, overrideSize) = (CGSize?.none, CGSize?.none)
        for m in regex.matches(in: output, range: NSRange(output.startIndex..., in: output)) {
            guard let full = Range(m.range, in: output), let wr = Range(m.range(at: 1), in: output),
                let hr = Range(m.range(at: 2), in: output), let w = Double(output[wr]), let h = Double(output[hr]),
                w > 0, h > 0
            else { continue }
            if output[full].lowercased().hasPrefix("override") {
                overrideSize = CGSize(width: w, height: h)
            } else {
                physical = CGSize(width: w, height: h)
            }
        }
        return overrideSize ?? physical
    }

    static func resolveNormalizedPoint(
        x: Double?, y: Double?, xNorm: Double?, yNorm: Double?, screenSize: CGSize?
    ) -> CGPoint? {
        if let xNorm, let yNorm {
            guard xNorm.isFinite, yNorm.isFinite else { return nil }
            return CGPoint(x: clampUnit(xNorm), y: clampUnit(yNorm))
        }
        guard let x, let y, x.isFinite, y.isFinite else { return nil }
        if (0...1).contains(x) && (0...1).contains(y) { return CGPoint(x: x, y: y) }
        guard let s = screenSize, s.width.isFinite, s.height.isFinite, s.width > 0, s.height > 0 else { return nil }
        return CGPoint(x: clampUnit(x / s.width), y: clampUnit(y / s.height))
    }

    static func resolvePixelPoint(
        x: Double?, y: Double?, xNorm: Double?, yNorm: Double?, screenSize: CGSize?
    ) -> CGPoint? {
        if let xNorm, let yNorm {
            guard xNorm.isFinite, yNorm.isFinite,
                let s = screenSize, s.width.isFinite, s.height.isFinite, s.width > 0, s.height > 0
            else { return nil }
            return CGPoint(
                x: (clampUnit(xNorm) * max(1, s.width - 1)).rounded(),
                y: (clampUnit(yNorm) * max(1, s.height - 1)).rounded())
        }
        guard let x, let y, x.isFinite, y.isFinite else { return nil }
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
        guard x.isFinite, y.isFinite else {
            throw OhmDeviceError.missingTargetCoordinates("\(actionName) (coordinates must be finite)")
        }
        return CGPoint(x: x, y: y)
    }

    private func cachedSize(for device: OhmDeviceInfo) -> CGSize? {
        if let s = cachedScreenSizes[device.id], s.width > 0, s.height > 0 { return s }
        guard let s = device.screenSize, s.width > 0, s.height > 0 else { return nil }
        cachedScreenSizes[device.id] = s
        return s
    }

    private func realAppleScreenSize(for device: OhmDeviceInfo) -> CGSize? {
        #if canImport(IOSurface)
            if let s = captureIOSurface(for: device.id) {
                let size = CGSize(width: IOSurfaceGetWidth(s), height: IOSurfaceGetHeight(s))
                if size.width > 0, size.height > 0 {
                    cachedScreenSizes[device.id] = size
                    return size
                }
            }
        #endif
        return cachedSize(for: device)
    }

    private func resolveAppleNormalizedPoint(
        x: Double?, y: Double?, ref: String?, xNorm: Double?, yNorm: Double?, device: OhmDeviceInfo, actionName: String
    ) throws -> CGPoint {
        if let xNorm, let yNorm {
            guard xNorm.isFinite, yNorm.isFinite else {
                throw OhmDeviceError.missingTargetCoordinates("\(actionName) (coordinates must be finite)")
            }
            return CGPoint(x: Self.clampUnit(xNorm), y: Self.clampUnit(yNorm))
        }
        let raw = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: actionName)
        guard
            let norm = Self.resolveNormalizedPoint(
                x: Double(raw.x), y: Double(raw.y), xNorm: nil, yNorm: nil,
                screenSize: realAppleScreenSize(for: device))
        else {
            throw Self.unsupported(
                actionName, device.platform, "Framebuffer size unavailable for pixel coordinates; supply xNorm/yNorm")
        }
        return norm
    }

    private func resolveAndroidPixelPoint(
        x: Double?, y: Double?, ref: String?, xNorm: Double?, yNorm: Double?, device: OhmDeviceInfo, actionName: String
    ) async throws -> CGPoint {
        if let xNorm, let yNorm {
            guard xNorm.isFinite, yNorm.isFinite else {
                throw OhmDeviceError.missingTargetCoordinates("\(actionName) (coordinates must be finite)")
            }
            var size = cachedSize(for: device)
            if size == nil {
                size = Self.parseAndroidWMSize((try await runADB(device, ["shell", "wm", "size"])).stdoutString)
                if let size { cachedScreenSizes[device.id] = size }
            }
            guard let pt = Self.resolvePixelPoint(x: nil, y: nil, xNorm: xNorm, yNorm: yNorm, screenSize: size) else {
                throw Self.unsupported(actionName, .android, "Unable to determine Android screen size via 'wm size'")
            }
            return pt
        }
        return try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: actionName)
    }

    private nonisolated static func runHID(
        udid: String, pt: CGPoint? = nil, _ body: (SimulatorHIDBridge) async -> Bool
    ) async -> OhmDeviceActionResult {
        guard let hid = SimulatorHIDBridge.open(udid: udid) else {
            return OhmDeviceActionResult(
                ok: false, method: "hid-unavailable", resolvedPoint: pt,
                note: "SimulatorKit IndigoHID unavailable on this host")
        }
        return OhmDeviceActionResult(ok: await body(hid), method: "simulatorKit-hid", resolvedPoint: pt)
    }

    private func actAppleSimulator(device: OhmDeviceInfo, action: OhmDeviceAction) async throws -> OhmDeviceActionResult
    {
        let udid = device.udid ?? device.id
        func sim(_ args: [String], _ method: String, input: String? = nil, trim: Bool = false) async throws
            -> OhmDeviceActionResult
        {
            let out = try await runSimctl(args, input: input)
            return OhmDeviceActionResult(
                method: method, output: trim ? out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
        }
        func hidOp(_ op: SimulatorHIDOperation, pt: CGPoint? = nil) async -> OhmDeviceActionResult {
            if let simulatorHIDOverride { return await simulatorHIDOverride(udid, op) }
            switch op {
            case .tap(let point, let holdMs):
                return await Self.runHID(udid: udid, pt: pt) { await $0.tap(point, holdMs: holdMs) }
            case .typeText(let text):
                return await Self.runHID(udid: udid, pt: pt) { await $0.typeText(text) }
            case .paste:
                return await Self.runHID(udid: udid, pt: pt) { await $0.paste() }
            }
        }
        func pbcopyOnly(_ text: String, _ pt: CGPoint?, _ kind: String) async throws -> OhmDeviceActionResult {
            _ = try await runSimctl(["pbcopy", udid], input: text)
            return OhmDeviceActionResult(
                ok: false, method: "simctl-pbcopy-only", resolvedPoint: pt,
                note: "Copied to pasteboard; HID \(kind) unavailable")
        }
        func pasteViaSimctl(_ text: String, _ pt: CGPoint?, _ kind: String) async throws -> OhmDeviceActionResult {
            _ = try await runSimctl(["pbcopy", udid], input: text)
            let pasted = await hidOp(.paste, pt: pt)
            if pasted.ok {
                return OhmDeviceActionResult(ok: true, method: "simulatorKit-paste", resolvedPoint: pt)
            }
            return OhmDeviceActionResult(
                ok: false, method: "simctl-pbcopy-only", resolvedPoint: pt,
                note: "Copied to pasteboard; HID \(kind) unavailable")
        }
        func norm(
            _ x: Double?, _ y: Double?, _ ref: String?, _ xn: Double?, _ yn: Double?, _ name: String
        ) throws -> CGPoint {
            try resolveAppleNormalizedPoint(
                x: x, y: y, ref: ref, xNorm: xn, yNorm: yn, device: device, actionName: name)
        }
        switch action {
        case .tap(let x, let y, let ref, let xn, let yn):
            let n = try norm(x, y, ref, xn, yn, "tap")
            return await Self.runHID(udid: udid, pt: n) { await $0.tap(n) }
        case .doubleTap(let x, let y, let ref, let xn, let yn):
            let n = try norm(x, y, ref, xn, yn, "doubleTap")
            return await Self.runHID(udid: udid, pt: n) {
                guard await $0.tap(n) else { return false }
                try? await Task.sleep(for: .milliseconds(80))
                return await $0.tap(n)
            }
        case .longPress(let x, let y, let ref, let ms, let xn, let yn):
            let n = try norm(x, y, ref, xn, yn, "longPress")
            let clampedMs = max(100, Self.clampDurationMs(ms))
            return await Self.runHID(udid: udid, pt: n) { await $0.tap(n, holdMs: clampedMs) }
        case .swipe(let x1, let y1, let x2, let y2, let ms, let xn, let yn, let exn, let eyn):
            let (a, b) = (try norm(x1, y1, nil, xn, yn, "swipe"), try norm(x2, y2, nil, exn, eyn, "swipe"))
            let clampedMs = Self.clampDurationMs(ms)
            return await Self.runHID(udid: udid) { await $0.swipe(from: a, to: b, durationMs: clampedMs) }
        case .type(let text):
            if Self.containsNonASCII(text) { return try await pasteViaSimctl(text, nil, "typing") }
            let res = await hidOp(.typeText(text))
            if res.ok { return res }
            return try await pasteViaSimctl(text, nil, "typing")
        case .fill(let ref, let text):
            let n = try norm(nil, nil, ref, nil, nil, "fill")
            let tapRes = await hidOp(.tap(n, holdMs: 60), pt: n)
            guard tapRes.ok else { return try await pbcopyOnly(text, n, "fill") }
            try? await Task.sleep(for: .milliseconds(250))
            if Self.containsNonASCII(text) { return try await pasteViaSimctl(text, n, "fill") }
            let typeRes = await hidOp(.typeText(text), pt: n)
            if typeRes.ok { return typeRes }
            return try await pasteViaSimctl(text, n, "fill")
        case .key(let code):
            let res = await Self.runHID(udid: udid) { await $0.pressKey(name: code) }
            guard res.ok else {
                throw Self.unsupported("key(\(code))", device.platform, "SimulatorKit key bridge unavailable")
            }
            return res
        case .button(let b):
            let res = await Self.runHID(udid: udid) { await $0.pressButton(b) }
            if res.method == "hid-unavailable" { return res }
            return OhmDeviceActionResult(
                ok: res.ok, method: res.ok ? "simulatorKit-hid" : "hid-unsupported-button",
                note: res.ok ? nil : "Button '\(b.rawValue)' is not mapped for iOS Simulator")
        case .rotate: throw Self.unsupported("\(action)", device.platform, "Requires SimulatorKit rotation bridge")
        case .openURL(let url): return try await sim(["openurl", udid, url], "simctl-openurl")
        case .installApp(let path): return try await sim(["install", udid, path], "simctl-install")
        case .launchApp(let id, let args):
            return try await sim(["launch", udid, id] + args, "simctl-launch", trim: true)
        case .terminateApp(let id): return try await sim(["terminate", udid, id], "simctl-terminate")
        case .setAppearance(let a):
            return try await sim(["ui", udid, "appearance", a.rawValue], "simctl-ui-appearance")
        case .setLocation(let lat, let lon):
            guard lat.isFinite, lon.isFinite else {
                throw Self.unsupported("setLocation", device.platform, "Location coordinates must be finite")
            }
            return try await sim(["location", udid, "set", "\(lat),\(lon)"], "simctl-location")
        case .setStatusBar(let t, let bat, let w, let c):
            let flags = [
                t.map { ["--time", $0] }, bat.map { ["--batteryLevel", "\($0)"] },
                w.map { ["--wifiBars", "\($0)"] }, c.map { ["--cellularBars", "\($0)"] },
            ].compactMap { $0 }.flatMap { $0 }
            return try await sim(["status_bar", udid, "override"] + flags, "simctl-status-bar")
        case .pasteboardCopy(let text): return try await sim(["pbcopy", udid], "simctl-pbcopy", input: text)
        case .pasteboardPaste: return try await sim(["pbpaste", udid], "simctl-pbpaste", trim: true)
        }
    }

    private func actAndroid(device: OhmDeviceInfo, action: OhmDeviceAction) async throws -> OhmDeviceActionResult {
        func sh(_ args: [String], _ method: String, _ pt: CGPoint? = nil) async throws -> OhmDeviceActionResult {
            _ = try await runADB(device, ["shell"] + args)
            return OhmDeviceActionResult(method: method, resolvedPoint: pt)
        }
        func px(_ x: Double?, _ y: Double?, _ ref: String?, _ xn: Double?, _ yn: Double?, _ name: String) async throws
            -> CGPoint
        {
            try await resolveAndroidPixelPoint(
                x: x, y: y, ref: ref, xNorm: xn, yNorm: yn, device: device, actionName: name)
        }
        func xy(_ p: CGPoint) -> [String] {
            let bounds = cachedSize(for: device)
            let x = Self.clampPixelCoordinate(Double(p.x), maxExtent: bounds.map { max(0, $0.width - 1) })
            let y = Self.clampPixelCoordinate(Double(p.y), maxExtent: bounds.map { max(0, $0.height - 1) })
            return ["\(x)", "\(y)"]
        }
        func requirePkg(_ id: String, _ act: String) throws -> String {
            guard Self.validateAndroidPackageName(id) else {
                throw Self.unsupported(act, .android, "Invalid Android package name")
            }
            return Self.androidShellQuote(id)
        }
        func requireText(_ text: String, _ act: String) throws {
            guard !text.contains("\0") else { throw Self.unsupported(act, .android, "Text contains null byte") }
            guard Self.isAndroidASCIIInput(text) else {
                throw Self.unsupported(
                    act, .android,
                    "adb input text supports ASCII characters only; non-ASCII text cannot be typed via adb shell input text"
                )
            }
        }
        switch action {
        case .tap(let x, let y, let ref, let xn, let yn):
            let p = try await px(x, y, ref, xn, yn, "tap")
            return try await sh(["input", "tap"] + xy(p), "adb-input-tap", p)
        case .doubleTap(let x, let y, let ref, let xn, let yn):
            let p = try await px(x, y, ref, xn, yn, "doubleTap")
            _ = try await sh(["input", "tap"] + xy(p), "adb-input-doubletap", p)
            return try await sh(["input", "tap"] + xy(p), "adb-input-doubletap", p)
        case .longPress(let x, let y, let ref, let ms, let xn, let yn):
            let p = try await px(x, y, ref, xn, yn, "longPress")
            let clampedMs = Self.clampDurationMs(ms)
            return try await sh(["input", "swipe"] + xy(p) + xy(p) + ["\(clampedMs)"], "adb-input-longpress", p)
        case .swipe(let x1, let y1, let x2, let y2, let ms, let xn, let yn, let exn, let eyn):
            let (a, b) = (try await px(x1, y1, nil, xn, yn, "swipe"), try await px(x2, y2, nil, exn, eyn, "swipe"))
            let clampedMs = Self.clampDurationMs(ms)
            return try await sh(["input", "swipe"] + xy(a) + xy(b) + ["\(clampedMs)"], "adb-input-swipe")
        case .type(let text):
            try requireText(text, "type")
            return try await sh(["input", "text", Self.androidInputTextArgument(text)], "adb-input-text")
        case .fill(let ref, let text):
            try requireText(text, "fill")
            let p = try resolvePoint(x: nil, y: nil, ref: ref, deviceID: device.id, actionName: "fill")
            _ = try await sh(["input", "tap"] + xy(p), "adb-input-fill", p)
            return try await sh(["input", "text", Self.androidInputTextArgument(text)], "adb-input-fill", p)
        case .key(let code):
            guard let kc = Self.resolveAndroidKeycode(code) else {
                throw Self.unsupported("key(\(code))", .android, "Unrecognized Android key name or code")
            }
            return try await sh(["input", "keyevent", kc], "adb-input-keyevent")
        case .button(let b):
            return try await sh(["input", "keyevent", Self.androidKeycodes[b] ?? "KEYCODE_HOME"], "adb-input-button")
        case .rotate(let o):
            _ = try await sh(["settings", "put", "system", "accelerometer_rotation", "0"], "adb-rotation")
            return try await sh(
                ["settings", "put", "system", "user_rotation", Self.androidRotations[o] ?? "0"], "adb-rotation")
        case .openURL(let url):
            let t = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else {
                throw Self.unsupported("openURL", .android, "Invalid URL")
            }
            return try await sh(
                ["am", "start", "-a", "android.intent.action.VIEW", "-d", Self.androidShellQuote(t)], "adb-am-start")
        case .installApp(let path):
            _ = try await runADB(device, ["install", "-r", path])
            return OhmDeviceActionResult(method: "adb-install")
        case .launchApp(let id, _):
            return try await sh(
                ["monkey", "-p", try requirePkg(id, "launchApp"), "-c", "android.intent.category.LAUNCHER", "1"],
                "adb-monkey-launch")
        case .terminateApp(let id):
            return try await sh(["am", "force-stop", try requirePkg(id, "terminateApp")], "adb-force-stop")
        case .setAppearance(let a):
            return try await sh(["cmd", "uimode", "night", a == .dark ? "yes" : "no"], "adb-uimode")
        case .setLocation, .setStatusBar, .pasteboardCopy, .pasteboardPaste:
            throw Self.unsupported("\(action)", .android, "Not implemented via plain adb shell")
        }
    }

    // MARK: - Actions - Private Helpers & Subprocesses

    private func bootHeadless(_ device: OhmDeviceInfo) async throws -> OhmDeviceInfo {
        if device.platform.isPhysical {
            throw Self.unsupported("boot", device.platform, "Physical devices cannot be booted remotely")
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
        guard device.platform.isAndroid else { throw Self.unsupported("boot", device.platform, "Unsupported platform") }
        guard let emu = androidToolchain().emulatorPath else {
            throw OhmDeviceError.toolchainUnavailable("Android emulator binary not found")
        }
        let adb = try requireADB()
        let beforeOut = (try await commandRunner(adb, ["devices", "-l"], nil)).stdoutString
        let existing = Set(Self.parseAdbDevices(beforeOut).map(\.id))
        let avd = device.id.hasPrefix("avd:") ? String(device.id.dropFirst(4)) : device.name
        try detachedLauncher(
            emu, ["-avd", avd, "-no-window", "-no-audio", "-no-boot-anim", "-gpu", "swiftshader_indirect"])
        for _ in 0..<60 {
            let list = Self.parseAdbDevices((try await commandRunner(adb, ["devices", "-l"], nil)).stdoutString)
            for c in list where !existing.contains(c.id) && c.id.hasPrefix("emulator-") && c.isBooted {
                guard let nameOut = try? await commandRunner(adb, ["-s", c.id, "emu", "avd", "name"], nil),
                    nameOut.exitCode == 0, Self.parseAdbAVDName(nameOut.stdoutString) == avd
                else { continue }
                let boot = try await commandRunner(adb, ["-s", c.id, "shell", "getprop", "sys.boot_completed"], nil)
                if boot.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                    return OhmDeviceInfo(
                        id: c.id, name: avd, platform: .android, state: .booted, model: c.model ?? avd,
                        screenSize: c.screenSize, serial: c.id)
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        throw OhmDeviceError.bootTimedOut(device.id)
    }

    @discardableResult
    private func shutdownDevice(_ device: OhmDeviceInfo) async -> Bool {
        if device.platform.isAppleSimulator {
            let udid = device.udid ?? device.id
            let out = try? await commandRunner("/usr/bin/xcrun", ["simctl", "shutdown", udid], nil)
            #if canImport(IOSurface)
                surfacePortCache.invalidate(for: udid)
            #endif
            return out?.exitCode == 0
        } else if device.platform.isAndroid, let adb = androidToolchain().adbPath {
            invalidateAVDCache(for: device)
            let out = try? await commandRunner(adb, ["-s", device.serial ?? device.id, "emu", "kill"], nil)
            return out?.exitCode == 0
        }
        return false
    }

    private func captureRawImage(_ device: OhmDeviceInfo, format: ScreenshotFormat = .png) async throws -> Data {
        if Self.isUnsupportedPhysicalApple(device) {
            throw Self.unsupported("screenshot", device.platform, "Physical capture requires active tunnel")
        }
        if device.platform.isAndroid { return try await runADB(device, ["exec-out", "screencap", "-p"]).stdout }
        if device.platform.isAppleSimulator {
            let ext = format == .jpeg ? "jpg" : "png"
            let simType = format == .jpeg ? "jpeg" : "png"
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("ohm-simshot-\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: tmpURL) }
            _ = try await runSimctl(["io", device.udid ?? device.id, "screenshot", "--type=\(simType)", tmpURL.path])
            guard let data = try? Data(contentsOf: tmpURL), !data.isEmpty else {
                throw OhmDeviceError.commandFailed(
                    command: "simctl io screenshot", exitCode: 1, stderr: "Simulator screenshot file was empty")
            }
            return data
        }
        throw Self.unsupported("screenshot", device.platform, "Physical capture requires active tunnel")
    }

    private func runChecked(
        _ exe: String, _ args: [String], input: Data? = nil, label: String, trimErr: Bool = false
    ) async throws -> OhmCommandOutput {
        let out = try await commandRunner(exe, args, input)
        guard out.exitCode == 0 else {
            let err = trimErr ? out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines) : out.stderrString
            throw OhmDeviceError.commandFailed(command: label, exitCode: out.exitCode, stderr: err)
        }
        return out
    }

    private func invalidateAVDCache(for device: OhmDeviceInfo) {
        verifiedAVDCache.removeValue(forKey: device.id)
        if let serial = device.serial { verifiedAVDCache.removeValue(forKey: serial) }
    }

    private func runADB(_ device: OhmDeviceInfo, _ args: [String]) async throws -> OhmCommandOutput {
        do {
            return try await runChecked(
                try requireADB(), ["-s", device.serial ?? device.id] + args, label: "adb \(args.joined(separator: " "))"
            )
        } catch {
            invalidateAVDCache(for: device)
            throw error
        }
    }

    private func runSimctl(_ args: [String], input: String? = nil) async throws -> OhmCommandOutput {
        try await runChecked(
            "/usr/bin/xcrun", ["simctl"] + args, input: input.map { Data($0.utf8) },
            label: "simctl \(args.first ?? "")", trimErr: true)
    }

    private static func deviceMatcher(for id: String) -> (OhmDeviceInfo) -> Bool {
        let avdID = id.hasPrefix("avd:") ? id : "avd:\(id)"
        return {
            $0.id == id || $0.udid == id || $0.serial == id || $0.id == avdID
                || $0.name.caseInsensitiveCompare(id) == .orderedSame
        }
    }

    private func requireDevice(id: String, allowCached: Bool = true) async throws -> OhmDeviceInfo {
        let match = Self.deviceMatcher(for: id)
        if allowCached {
            if let direct = cachedDevicesByID[id] { return direct }
            let hits = cachedDevicesByID.values.filter(match)
            if let found = hits.first(where: { activeLeases[$0.id] != nil }) ?? hits.first(where: \.isBooted)
                ?? hits.first
            {
                return found
            }
        }
        if let found = await listDevices().devices.first(where: match) { return found }
        if let found = await listDevices(forceRefresh: true).devices.first(where: match) { return found }
        throw OhmDeviceError.deviceNotFound(id)
    }

    private func invalidateSurfaceAndDiscovery(_ id: String) {
        #if canImport(IOSurface)
            surfacePortCache.invalidate(for: id)
        #endif
        cachedDiscoveryByIncludePhysical.removeAll()
    }

    private func androidToolchain() -> OhmAndroidToolchain {
        let resolved = resolvedToolchain ?? Self.resolveAndroidToolchain(fileExists: fileExists)
        resolvedToolchain = resolved
        return resolved
    }

    private func requireADB() throws -> String {
        if let adb = androidToolchain().adbPath { return adb }
        throw OhmDeviceError.toolchainUnavailable("Android SDK (adb) is not installed")
    }
    private func readLock(at url: URL) -> DeviceLockRecord? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DeviceLockRecord.self, from: $0) }
    }
    private func scheduleIdleShutdown(for deviceID: String) {
        cancelIdleShutdown(for: deviceID)
        let delay = max(0, idleTimeoutSeconds)
        idleShutdownTasks[deviceID] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await self?.reapIdleDeviceFromTimer(for: deviceID)
        }
    }
    private func reapIdleDeviceFromTimer(for deviceID: String) async {
        // Detach before reaping so shutdownIdleDevice's cancelIdleShutdown never cancels this running task.
        guard !Task.isCancelled else { return }
        idleShutdownTasks.removeValue(forKey: deviceID)
        await reapIdleDevices()
    }
    private func cancelIdleShutdown(for deviceID: String) { idleShutdownTasks.removeValue(forKey: deviceID)?.cancel() }
    private static func isUnsupportedPhysicalApple(_ device: OhmDeviceInfo) -> Bool {
        device.platform.isPhysical || (device.isPhysical && !device.platform.isAndroid)
    }
    private static func unsupportedOpen(_ device: OhmDeviceInfo) -> OhmDeviceError {
        unsupported("open", device.platform, "Physical Apple device control and capture are not supported")
    }
    private static func unsupported(_ act: String, _ plat: OhmSimulatedPlatform, _ reason: String) -> OhmDeviceError {
        .unsupportedAction(action: act, platform: plat, reason: reason)
    }

    private static func runSubprocess(
        executable: String, arguments: [String], stdinData: Data?
    ) async throws -> OhmCommandOutput {
        let res = await SubprocessLifecycle.runCaptured(
            executable: executable, arguments: arguments, stdinData: stdinData,
            timeoutSeconds: 120, maxOutputBytes: 64 * 1024 * 1024)
        if res.cancelled { throw CancellationError() }
        if let err = res.spawnError {
            throw OhmDeviceError.commandFailed(command: executable, exitCode: res.exitCode, stderr: err)
        }
        if res.timedOut {
            throw OhmDeviceError.commandFailed(command: executable, exitCode: res.exitCode, stderr: "timed out")
        }
        return OhmCommandOutput(stdout: res.stdout, stderr: res.stderr, exitCode: res.exitCode)
    }

    private static func launchDetached(executable: String, arguments: [String]) throws {
        let p = Process()
        (p.executableURL, p.arguments) = (URL(fileURLWithPath: executable), arguments)
        (p.standardOutput, p.standardError, p.standardInput) = (
            FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice
        )
        try p.run()
    }
}
