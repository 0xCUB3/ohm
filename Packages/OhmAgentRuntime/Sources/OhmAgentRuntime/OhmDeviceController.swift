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
    case ios
    case android
    case watchOS
    case tvOS
    case visionOS
    case iosPhysical

    public var isAppleSimulator: Bool { self != .android && self != .iosPhysical }
    public var isPhysical: Bool { self == .iosPhysical }
    public var isAndroid: Bool { self == .android }
}

/// Lifecycle state reported for a discovered simulator, emulator, or physical device.
public enum OhmDeviceState: String, Codable, Sendable, Equatable {
    case booted
    case shutdown
    case booting
    case shuttingDown
    case connected
    case disconnected
    case available
    case unknown
}

/// Hardware or system button targets supported across mobile platforms.
public enum OhmDeviceButton: String, Codable, Sendable, CaseIterable {
    case home
    case lock
    case volumeUp
    case volumeDown
    case side
    case action
    case back
    case recent
    case menu
}

public enum OhmDeviceAppearance: String, Codable, Sendable, Equatable {
    case light
    case dark
}

public enum OhmDeviceOrientation: String, Codable, Sendable, Equatable {
    case portrait
    case landscapeLeft
    case landscapeRight
    case portraitUpsideDown
}

/// Metadata describing one discovered simulator, AVD, running emulator, or physical Apple device.
public struct OhmDeviceInfo: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let platform: OhmSimulatedPlatform
    public let state: OhmDeviceState
    public let osVersion: String?
    public let runtime: String?
    public let model: String?
    public let isAvailable: Bool
    public let isPhysical: Bool
    public let screenSize: CGSize?
    public let udid: String?
    public let serial: String?

    public var isBooted: Bool { state == .booted || state == .connected }

    public init(
        id: String, name: String, platform: OhmSimulatedPlatform, state: OhmDeviceState, osVersion: String? = nil,
        runtime: String? = nil, model: String? = nil, isAvailable: Bool = true, isPhysical: Bool = false,
        screenSize: CGSize? = nil, udid: String? = nil, serial: String? = nil
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.state = state
        self.osVersion = osVersion
        self.runtime = runtime
        self.model = model
        self.isAvailable = isAvailable
        self.isPhysical = isPhysical
        self.screenSize = screenSize
        self.udid = udid
        self.serial = serial
    }
}

public struct OhmDeviceDiscoveryReport: Codable, Sendable, Equatable {
    public let devices: [OhmDeviceInfo]
    public let xcodeAvailable: Bool
    public let devicectlAvailable: Bool
    public let androidAvailable: Bool
    public let androidSDKPath: String?
    public let adbPath: String?
    public let emulatorPath: String?
    public let discoveredAt: Date
}

public struct OhmDeviceOpenResult: Codable, Sendable, Equatable {
    public let device: OhmDeviceInfo
    public let wasAlreadyBooted: Bool
    public let bootedByOhm: Bool
    public let leaseOwner: String
    public let lockFilePath: String?
    public let idleTimeoutSeconds: TimeInterval
}

/// Typed agent input or app-control command routed to a device.
public enum OhmDeviceAction: Codable, Sendable, Equatable {
    case tap(x: Double? = nil, y: Double? = nil, ref: String? = nil)
    case doubleTap(x: Double? = nil, y: Double? = nil, ref: String? = nil)
    case longPress(x: Double? = nil, y: Double? = nil, ref: String? = nil, durationMs: Int = 800)
    case swipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int = 300)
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
}

public struct OhmDeviceActionResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let method: String
    public let resolvedPoint: CGPoint?
    public let note: String?
    public let output: String?

    public init(
        ok: Bool = true, method: String, resolvedPoint: CGPoint? = nil, note: String? = nil, output: String? = nil
    ) {
        self.ok = ok
        self.method = method
        self.resolvedPoint = resolvedPoint
        self.note = note
        self.output = output
    }
}

public struct OhmDeviceScreenshotResult: Sendable, Equatable {
    public let deviceID: String
    public let data: Data
    public let format: ScreenshotFormat
    public let width: Int
    public let height: Int
    public let isZeroCopy: Bool
    public var mimeType: String { format.mimeType }
}

public struct OhmDeviceLogEntry: Codable, Sendable, Equatable {
    public let line: String
}

/// Surface descriptor exposed to the native macOS SwiftUI Device Dock for zero-copy `CALayer.contents` binding.
public struct OhmDeviceSurfaceHandle: Sendable, Equatable {
    public let deviceID: String
    public let platform: OhmSimulatedPlatform
    public let pixelSize: CGSize
    public let ioSurfaceID: UInt32?
    public let isZeroCopy: Bool
}

/// Protocol consumed by the native macOS Device Dock to bind frames with zero WebRTC or encoding loopback.
public protocol OhmDeviceSurfaceProvider: Sendable {
    func currentSurfaceHandle(for deviceID: String) async -> OhmDeviceSurfaceHandle?
    func captureFrame(for deviceID: String) async throws -> CGImage?
    func captureIOSurfaceID(for deviceID: String) async -> UInt32?
}

public enum OhmDeviceError: Error, Sendable, Equatable, CustomStringConvertible {
    case deviceNotFound(String)
    case deviceLocked(deviceID: String, ownerPID: Int32, lockPath: String)
    case toolchainUnavailable(String)
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case refNotFound(ref: String, deviceID: String)
    case missingTargetCoordinates(String)
    case unsupportedAction(action: String, platform: OhmSimulatedPlatform, reason: String)
    case bootTimedOut(String)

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
    let stdout: Data
    let stderr: Data
    let exitCode: Int32
    var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

struct OhmAndroidToolchain: Sendable, Equatable {
    let sdkPath: String?
    let adbPath: String?
    let emulatorPath: String?
    var isAvailable: Bool { adbPath != nil }
}

private struct DeviceLockRecord: Codable, Sendable {
    let pid: Int32
    let owner: String
    let acquiredAt: Date
}

private struct DeviceLease: Sendable {
    var owners: Set<String>
    var lockPath: String?
    var lastReleasedAt: Date?
}

private struct SimctlDeviceListPayload: Decodable {
    struct Entry: Decodable {
        let udid: String
        let name: String
        let state: String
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
        let deviceProperties: DeviceProps?
        let connectionProperties: Connection?
    }
    struct Properties: Decodable {
        let hardware: Hardware?
        let software: Software?
        let state: StateProps?
        let connection: Connection?
    }
    struct Hardware: Decodable {
        let reality: String?
        let marketingName: String?
        let productType: String?
        let udid: String?
    }
    struct Software: Decodable { let osVersionNumber: String? }
    struct StateProps: Decodable {
        let name: String?
        let bootState: String?
    }
    struct DeviceProps: Decodable {
        let name: String?
        let osVersionNumber: String?
        let bootState: String?
    }
    struct Connection: Decodable { let pairingState: String? }
    let result: ResultBody
}

/// Pure-Swift, zero-daemon multi-platform simulator, emulator, and physical device engine
/// with headless lifecycle, exclusive lock leases, idle auto-shutdown, and dynamic CoreSimulator bridges.
public actor OhmDeviceController: OhmDeviceSurfaceProvider {
    // MARK: - Static Variables

    public static let defaultIdleTimeoutSeconds: TimeInterval = 600
    public static let defaultDiscoveryCacheTTL: TimeInterval = 5
    private static let simulatorKitPathSuffix = "SharedFrameworks/SimulatorKit.framework/SimulatorKit"
    private static let androidKeycodes: [OhmDeviceButton: String] = [
        .home: "KEYCODE_HOME", .back: "KEYCODE_BACK", .recent: "KEYCODE_APP_SWITCH", .menu: "KEYCODE_MENU",
        .lock: "KEYCODE_POWER", .side: "KEYCODE_POWER", .volumeUp: "KEYCODE_VOLUME_UP",
        .volumeDown: "KEYCODE_VOLUME_DOWN", .action: "KEYCODE_ENTER",
    ]
    private static let androidRotations: [OhmDeviceOrientation: String] = [
        .portrait: "0", .landscapeLeft: "1", .portraitUpsideDown: "2", .landscapeRight: "3",
    ]
    private static let androidCandidateRoots: [String] = {
        let env = ProcessInfo.processInfo.environment
        return [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"]].compactMap { $0 }.filter { !$0.isEmpty }
            + [NSHomeDirectory() + "/Library/Android/sdk", "/opt/homebrew/share/android-commandlinetools"]
    }()

    public static var defaultRunDirectoryURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
                "Library/Application Support", isDirectory: true)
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
    private var cachedDiscovery: OhmDeviceDiscoveryReport?
    private var activeLeases: [String: DeviceLease] = [:]
    private var idleShutdownTasks: [String: Task<Void, Never>] = [:]
    private var bootedByOhm: Set<String> = []
    private var resolvedToolchain: OhmAndroidToolchain?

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
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.discoveryCacheTTL = discoveryCacheTTL
        self.commandRunner = commandRunner
        self.detachedLauncher = detachedLauncher
        self.fileExists = fileExists
        self.now = now
        self.isProcessAlive = isProcessAlive
        self.currentPID = currentPID
    }

    // MARK: - Actions - Discovery

    /// Lists Apple Simulators, optional physical Apple devices, and Android emulators/AVDs.
    public func listDevices(forceRefresh: Bool = false, includePhysical: Bool = true) async -> OhmDeviceDiscoveryReport
    {
        if !forceRefresh, let cached = cachedDiscovery, now().timeIntervalSince(cached.discoveredAt) < discoveryCacheTTL
        {
            return cached
        }
        var devices: [OhmDeviceInfo] = []
        var xcodeAvailable = false
        if let out = try? await commandRunner("/usr/bin/xcrun", ["simctl", "list", "devices", "available", "-j"], nil),
            out.exitCode == 0
        {
            xcodeAvailable = true
            devices.append(contentsOf: Self.parseSimctlDevices(out.stdout))
        }
        var devicectlAvailable = false
        if includePhysical {
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(
                "ohm-dc-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: tmpURL) }
            if let out = try? await commandRunner(
                "/usr/bin/xcrun", ["devicectl", "list", "devices", "--json-output", tmpURL.path], nil),
                out.exitCode == 0, let data = try? Data(contentsOf: tmpURL)
            {
                devicectlAvailable = true
                devices.append(contentsOf: Self.parseDevicectlDevices(data))
            }
        }
        let toolchain = resolvedToolchain ?? Self.resolveAndroidToolchain(fileExists: fileExists)
        resolvedToolchain = toolchain
        if let adb = toolchain.adbPath, let out = try? await commandRunner(adb, ["devices", "-l"], nil),
            out.exitCode == 0
        {
            devices.append(contentsOf: Self.parseAdbDevices(out.stdoutString))
        }
        if let emulator = toolchain.emulatorPath, let out = try? await commandRunner(emulator, ["-list-avds"], nil),
            out.exitCode == 0
        {
            let running = Set(devices.filter(\.platform.isAndroid).map(\.name))
            devices.append(contentsOf: Self.parseEmulatorAVDs(out.stdoutString, excluding: running))
        }
        let report = OhmDeviceDiscoveryReport(
            devices: devices, xcodeAvailable: xcodeAvailable, devicectlAvailable: devicectlAvailable,
            androidAvailable: toolchain.isAvailable, androidSDKPath: toolchain.sdkPath, adbPath: toolchain.adbPath,
            emulatorPath: toolchain.emulatorPath, discoveredAt: now())
        cachedDiscovery = report
        return report
    }

    static func parseSimctlDevices(_ data: Data) -> [OhmDeviceInfo] {
        guard let decoded = try? JSONDecoder().decode(SimctlDeviceListPayload.self, from: data) else { return [] }
        return decoded.devices.sorted(by: { $0.key < $1.key }).flatMap { runtime, entries in
            let platform = platformFromRuntime(runtime)
            let osVersion = versionFromRuntime(runtime)
            return entries.filter { $0.isAvailable != false }.map { entry in
                OhmDeviceInfo(
                    id: entry.udid, name: entry.name, platform: platform, state: stateFromSimctl(entry.state),
                    osVersion: osVersion, runtime: runtime,
                    model: entry.deviceTypeIdentifier?.split(separator: ".").last.map(String.init),
                    udid: entry.udid)
            }
        }
    }

    static func parseDevicectlDevices(_ data: Data) -> [OhmDeviceInfo] {
        guard let decoded = try? JSONDecoder().decode(DevicectlListPayload.self, from: data) else { return [] }
        return decoded.result.devices.compactMap { entry in
            let hw = entry.properties?.hardware ?? entry.hardwareProperties
            guard hw?.reality == "physical", let id = hw?.udid ?? entry.identifier, !id.isEmpty else { return nil }
            let boot = entry.properties?.state?.bootState ?? entry.deviceProperties?.bootState
            let pairing = entry.properties?.connection?.pairingState ?? entry.connectionProperties?.pairingState
            let state: OhmDeviceState =
                boot == "booted" ? .connected : (pairing == "paired" ? .available : .disconnected)
            return OhmDeviceInfo(
                id: id, name: entry.properties?.state?.name ?? entry.deviceProperties?.name ?? hw?.marketingName ?? id,
                platform: .iosPhysical, state: state,
                osVersion: entry.properties?.software?.osVersionNumber ?? entry.deviceProperties?.osVersionNumber,
                model: hw?.marketingName ?? hw?.productType, isAvailable: pairing == "paired" || boot == "booted",
                isPhysical: true, udid: hw?.udid ?? entry.identifier)
        }
    }

    static func parseAdbDevices(_ output: String) -> [OhmDeviceInfo] {
        output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { return nil }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { return nil }
            let serial = parts[0]
            let rawState = parts[1].lowercased()
            let state: OhmDeviceState =
                rawState == "device" ? .booted : (rawState == "offline" ? .disconnected : .unknown)
            let model = parts.dropFirst(2).first { $0.hasPrefix("model:") }
                .map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
            return OhmDeviceInfo(
                id: serial, name: model ?? serial, platform: .android, state: state, model: model,
                isAvailable: state == .booted, isPhysical: !serial.hasPrefix("emulator-"), serial: serial)
        }
    }

    static func parseEmulatorAVDs(_ output: String, excluding runningNames: Set<String> = []) -> [OhmDeviceInfo] {
        output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let name = rawLine.trimmingCharacters(in: .whitespaces)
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
        let pathDirs = pathEnv.split(separator: ":").map(String.init)
        var adbPath = pathDirs.map { "\($0)/adb" }.first(where: fileExists)
        var emulatorPath = pathDirs.map { "\($0)/emulator" }.first(where: fileExists)
        var foundRoot: String?
        for root in candidateRoots {
            if adbPath == nil, fileExists("\(root)/platform-tools/adb") {
                adbPath = "\(root)/platform-tools/adb"
                foundRoot = foundRoot ?? root
            }
            if emulatorPath == nil, fileExists("\(root)/emulator/emulator") {
                emulatorPath = "\(root)/emulator/emulator"
                foundRoot = foundRoot ?? root
            }
        }
        return OhmAndroidToolchain(sdkPath: foundRoot, adbPath: adbPath, emulatorPath: emulatorPath)
    }

    // MARK: - Actions - Lifecycle & Leases

    /// Opens a device headlessly with an exclusive lock file and session lease. Never launches `Simulator.app`.
    public func openDevice(id: String, owner: String = "default") async throws -> OhmDeviceOpenResult {
        let device = try await requireDevice(id: id)
        let lockPath = try acquireLock(for: device.id, owner: owner)
        cancelIdleShutdown(for: device.id)
        let wasAlreadyBooted = device.isBooted
        var opened = device
        if !wasAlreadyBooted {
            do {
                opened = try await bootHeadless(device)
                bootedByOhm.insert(opened.id)
                bootedByOhm.insert(device.id)
            } catch {
                releaseLock(for: device.id)
                throw error
            }
        }
        var lease = activeLeases[opened.id] ?? DeviceLease(owners: [], lockPath: lockPath)
        lease.owners.insert(owner)
        lease.lockPath = lockPath
        lease.lastReleasedAt = nil
        activeLeases[opened.id] = lease
        cachedDiscovery = nil
        return OhmDeviceOpenResult(
            device: opened, wasAlreadyBooted: wasAlreadyBooted, bootedByOhm: bootedByOhm.contains(opened.id),
            leaseOwner: owner, lockFilePath: lockPath, idleTimeoutSeconds: idleTimeoutSeconds)
    }

    /// Releases a session lease. Schedules idle auto-shutdown only for Ohm-booted devices.
    public func releaseLease(deviceID: String, owner: String = "default") {
        guard var lease = activeLeases[deviceID] else { return }
        lease.owners.remove(owner)
        if lease.owners.isEmpty {
            lease.lastReleasedAt = now()
            if bootedByOhm.contains(deviceID) { scheduleIdleShutdown(for: deviceID) }
        }
        activeLeases[deviceID] = lease
    }

    /// Closes a lease and shuts down when Ohm-booted (or `forceShutdown` is true).
    public func closeDevice(id: String, owner: String = "default", forceShutdown: Bool = false) async {
        cancelIdleShutdown(for: id)
        activeLeases[id]?.owners.remove(owner)
        let noOwners = activeLeases[id]?.owners.isEmpty ?? true
        if forceShutdown || (noOwners && bootedByOhm.contains(id)) {
            if let device = try? await requireDevice(id: id) { await shutdownDevice(device) }
            bootedByOhm.remove(id)
            activeLeases.removeValue(forKey: id)
            releaseLock(for: id)
            axBridge.clearSnapshot(for: id)
            cachedDiscovery = nil
        } else if noOwners {
            activeLeases.removeValue(forKey: id)
            releaseLock(for: id)
        }
    }

    /// Immediately shuts down any Ohm-booted device whose idle release exceeded `idleTimeoutSeconds`.
    public func reapIdleDevices() async {
        let current = now()
        for (deviceID, lease) in activeLeases
        where lease.owners.isEmpty && bootedByOhm.contains(deviceID) {
            if let releasedAt = lease.lastReleasedAt, current.timeIntervalSince(releasedAt) >= idleTimeoutSeconds {
                await closeDevice(id: deviceID, forceShutdown: true)
            }
        }
    }

    public func hasActiveLease(for deviceID: String) -> Bool { !(activeLeases[deviceID]?.owners.isEmpty ?? true) }
    public func isOwnedBoot(_ deviceID: String) -> Bool { bootedByOhm.contains(deviceID) }

    // MARK: - Actions - Locking

    func acquireLock(for deviceID: String, owner: String) throws -> String {
        try FileManager.default.createDirectory(at: runDirectoryURL, withIntermediateDirectories: true)
        let url = lockFileURL(for: deviceID)
        if let existing = readLock(at: url) {
            if existing.pid == currentPID { return url.path }
            if isProcessAlive(existing.pid) {
                throw OhmDeviceError.deviceLocked(deviceID: deviceID, ownerPID: existing.pid, lockPath: url.path)
            }
            try? FileManager.default.removeItem(at: url)
        }
        let data = try JSONEncoder().encode(DeviceLockRecord(pid: currentPID, owner: owner, acquiredAt: now()))
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        if fd < 0 {
            if let existing = readLock(at: url), isProcessAlive(existing.pid) {
                throw OhmDeviceError.deviceLocked(deviceID: deviceID, ownerPID: existing.pid, lockPath: url.path)
            }
            try? FileManager.default.removeItem(at: url)
            try data.write(to: url, options: .atomic)
            return url.path
        }
        defer { Darwin.close(fd) }
        _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        return url.path
    }

    func releaseLock(for deviceID: String) {
        let url = lockFileURL(for: deviceID)
        guard let existing = readLock(at: url), existing.pid == currentPID else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func lockFileURL(for deviceID: String) -> URL {
        let safe = deviceID.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? Character($0) : "-"
        }
        return runDirectoryURL.appendingPathComponent("device-\(String(safe)).lock")
    }

    // MARK: - Actions - Framebuffer & Screenshots

    /// Captures a scaled screenshot ready for agent vision budgets via `ScreenshotScaler`.
    public func screenshot(
        deviceID: String, maxWidth: Int = 1024, format: ScreenshotFormat = .jpeg, jpegQuality: Double = 0.78
    ) async throws -> OhmDeviceScreenshotResult {
        let device = try await requireDevice(id: deviceID)
        let scaled = await ScreenshotScaler.encode(
            try await captureRawPNG(device), maxDimension: maxWidth, format: format, jpegQuality: jpegQuality)
        let dims = Self.imageDimensions(scaled.data)
        return OhmDeviceScreenshotResult(
            deviceID: device.id, data: scaled.data, format: scaled.format, width: dims.width, height: dims.height,
            isZeroCopy: false)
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
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    #if canImport(IOSurface)
        /// Looks up the live `IOSurfaceRef` for a booted Apple Simulator without crossing actor isolation.
        public nonisolated func captureIOSurface(for deviceID: String) -> IOSurfaceRef? {
            guard let simDevice = OhmDeviceAXBridge.lookupSimDevice(udid: deviceID),
                simDevice.responds(to: NSSelectorFromString("io")),
                let io = simDevice.perform(NSSelectorFromString("io"))?.takeUnretainedValue(),
                io.responds(to: NSSelectorFromString("ioPorts")),
                let ports = io.perform(NSSelectorFromString("ioPorts"))?.takeUnretainedValue() as? [AnyObject]
            else { return nil }
            let selector = NSSelectorFromString("unmaskedSurface")
            for port in ports where port.responds(to: selector) {
                guard let candidate = port.perform(selector)?.takeUnretainedValue() else { continue }
                let cfValue = candidate as CFTypeRef
                if CFGetTypeID(cfValue) == IOSurfaceGetTypeID() {
                    return unsafeDowncast(cfValue, to: IOSurfaceRef.self)
                }
            }
            return nil
        }
    #endif

    // MARK: - Actions - Snapshot & Logs

    /// Captures a compact ref-indexed accessibility snapshot and retains it for ref-based `act` calls.
    public func snapshot(
        deviceID: String, interactiveOnly: Bool = false, diffFromPrevious: Bool = true, maxDepth: Int? = nil
    ) async throws -> OhmDeviceSnapshot {
        let device = try await requireDevice(id: deviceID)
        if device.platform.isAndroid {
            let out = try await commandRunner(
                try requireADB(), ["-s", device.serial ?? device.id, "exec-out", "uiautomator", "dump", "/dev/tty"], nil
            )
            return axBridge.parseAndroidHierarchy(
                out.stdoutString, deviceID: device.id, interactiveOnly: interactiveOnly,
                diffFromPrevious: diffFromPrevious, maxDepth: maxDepth)
        }
        return axBridge.captureAppleSimulatorHierarchy(
            device: device, interactiveOnly: interactiveOnly, diffFromPrevious: diffFromPrevious, maxDepth: maxDepth)
    }

    /// Reads a bounded tail of live device logs (unified logging on iOS, `logcat` on Android).
    public func logs(
        deviceID: String, lastSeconds: Int = 30, maxLines: Int = 120, maxChars: Int = 8_000, filter: String? = nil
    ) async throws -> [OhmDeviceLogEntry] {
        let device = try await requireDevice(id: deviceID)
        let raw: String
        if device.platform.isAndroid {
            let out = try await commandRunner(
                try requireADB(), ["-s", device.serial ?? device.id, "logcat", "-d", "-t", "\(max(1, maxLines))"], nil)
            raw = out.stdoutString
        } else if device.platform.isAppleSimulator {
            let out = try await runSimctl([
                "spawn", device.udid ?? device.id, "log", "show", "--last", "\(max(1, lastSeconds))s", "--style",
                "compact",
            ])
            raw = out.stdoutString
        } else {
            throw OhmDeviceError.unsupportedAction(
                action: "logs", platform: device.platform, reason: "Physical device logs require devicectl stream")
        }
        var lines = raw.split(whereSeparator: \.isNewline).map(String.init)
        if let filter = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !filter.isEmpty {
            lines = lines.filter { $0.localizedCaseInsensitiveContains(filter) }
        }
        var budget = max(128, maxChars)
        var bounded: [OhmDeviceLogEntry] = []
        for line in lines.suffix(max(1, maxLines)).reversed() {
            if line.count > budget { break }
            budget -= line.count + 1
            bounded.append(OhmDeviceLogEntry(line: line))
        }
        return bounded.reversed()
    }

    // MARK: - Actions - Input & App Control

    /// Executes an input or app-control command, resolving `ref` targets from the latest snapshot.
    public func act(deviceID: String, action: OhmDeviceAction) async throws -> OhmDeviceActionResult {
        let device = try await requireDevice(id: deviceID)
        return device.platform.isAndroid
            ? try await actAndroid(device: device, action: action)
            : try await actAppleSimulator(device: device, action: action)
    }

    func resolvePoint(x: Double?, y: Double?, ref: String?, deviceID: String, actionName: String) throws -> CGPoint {
        if let ref {
            guard let element = axBridge.lastSnapshot(for: deviceID)?.element(ref: ref) else {
                throw OhmDeviceError.refNotFound(ref: ref, deviceID: deviceID)
            }
            return element.center
        }
        guard let x, let y else { throw OhmDeviceError.missingTargetCoordinates(actionName) }
        return CGPoint(x: x, y: y)
    }

    // MARK: - Actions - Private Platform Helpers

    private func actAppleSimulator(device: OhmDeviceInfo, action: OhmDeviceAction) async throws -> OhmDeviceActionResult
    {
        let udid = device.udid ?? device.id
        switch action {
        case .tap(let x, let y, let ref):
            let p = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: "tap")
            let sent = Self.canCreateLegacyHIDClient(udid: udid) && Self.injectSimulatorHIDUnavailable()
            return OhmDeviceActionResult(
                ok: sent, method: sent ? "simulatorKit-hid" : "hid-unavailable", resolvedPoint: p,
                note: sent ? nil : "SimulatorKit IndigoHID digitizer ABI unavailable on this host")
        case .doubleTap(let x, let y, let ref):
            let p = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: "doubleTap")
            return OhmDeviceActionResult(
                ok: false, method: "hid-unavailable", resolvedPoint: p,
                note: "SimulatorKit IndigoHID digitizer ABI unavailable on this host")
        case .longPress(let x, let y, let ref, _):
            let p = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: "longPress")
            return OhmDeviceActionResult(
                ok: false, method: "hid-unavailable", resolvedPoint: p,
                note: "SimulatorKit IndigoHID digitizer ABI unavailable on this host")
        case .swipe, .type, .button:
            return OhmDeviceActionResult(
                ok: false, method: "hid-unavailable",
                note: "SimulatorKit IndigoHID injection ABI unavailable on this host; use pasteboardCopy/simctl")
        case .fill(let ref, let text):
            let p = try resolvePoint(x: nil, y: nil, ref: ref, deviceID: device.id, actionName: "fill")
            _ = try await runSimctl(["pbcopy", udid], input: text)
            return OhmDeviceActionResult(
                ok: false, method: "simctl-pbcopy-only", resolvedPoint: p,
                note: "Copied text to simulator pasteboard; HID tap/paste unavailable on this host")
        case .key, .rotate:
            throw OhmDeviceError.unsupportedAction(
                action: "\(action)", platform: device.platform, reason: "Requires SimulatorKit key/rotation bridge")
        case .openURL(let url):
            _ = try await runSimctl(["openurl", udid, url])
            return OhmDeviceActionResult(method: "simctl-openurl")
        case .installApp(let path):
            _ = try await runSimctl(["install", udid, path])
            return OhmDeviceActionResult(method: "simctl-install")
        case .launchApp(let bundleID, let arguments):
            let out = try await runSimctl(["launch", udid, bundleID] + arguments)
            return OhmDeviceActionResult(
                method: "simctl-launch", output: out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
        case .terminateApp(let bundleID):
            _ = try await runSimctl(["terminate", udid, bundleID])
            return OhmDeviceActionResult(method: "simctl-terminate")
        case .setAppearance(let appearance):
            _ = try await runSimctl(["ui", udid, "appearance", appearance.rawValue])
            return OhmDeviceActionResult(method: "simctl-ui-appearance")
        case .setLocation(let lat, let lon):
            _ = try await runSimctl(["location", udid, "set", "\(lat),\(lon)"])
            return OhmDeviceActionResult(method: "simctl-location")
        case .setStatusBar(let time, let batteryLevel, let wifiBars, let cellularBars):
            var args = ["status_bar", udid, "override"]
            if let time { args += ["--time", time] }
            if let batteryLevel { args += ["--batteryLevel", "\(batteryLevel)"] }
            if let wifiBars { args += ["--wifiBars", "\(wifiBars)"] }
            if let cellularBars { args += ["--cellularBars", "\(cellularBars)"] }
            _ = try await runSimctl(args)
            return OhmDeviceActionResult(method: "simctl-status-bar")
        case .pasteboardCopy(let text):
            _ = try await runSimctl(["pbcopy", udid], input: text)
            return OhmDeviceActionResult(method: "simctl-pbcopy")
        case .pasteboardPaste:
            let out = try await runSimctl(["pbpaste", udid])
            return OhmDeviceActionResult(method: "simctl-pbpaste", output: out.stdoutString)
        }
    }

    private func actAndroid(device: OhmDeviceInfo, action: OhmDeviceAction) async throws -> OhmDeviceActionResult {
        let adb = try requireADB()
        let serial = device.serial ?? device.id
        func shell(_ args: [String]) async throws {
            let out = try await commandRunner(adb, ["-s", serial, "shell"] + args, nil)
            guard out.exitCode == 0 else {
                throw OhmDeviceError.commandFailed(
                    command: "adb shell \(args.joined(separator: " "))", exitCode: out.exitCode,
                    stderr: out.stderrString)
            }
        }
        switch action {
        case .tap(let x, let y, let ref):
            let p = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: "tap")
            try await shell(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"])
            return OhmDeviceActionResult(method: "adb-input-tap", resolvedPoint: p)
        case .doubleTap(let x, let y, let ref):
            let p = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: "doubleTap")
            try await shell(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"])
            try await shell(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"])
            return OhmDeviceActionResult(method: "adb-input-doubletap", resolvedPoint: p)
        case .longPress(let x, let y, let ref, let ms):
            let p = try resolvePoint(x: x, y: y, ref: ref, deviceID: device.id, actionName: "longPress")
            try await shell(["input", "swipe", "\(Int(p.x))", "\(Int(p.y))", "\(Int(p.x))", "\(Int(p.y))", "\(ms)"])
            return OhmDeviceActionResult(method: "adb-input-longpress", resolvedPoint: p)
        case .swipe(let x1, let y1, let x2, let y2, let ms):
            try await shell(["input", "swipe", "\(Int(x1))", "\(Int(y1))", "\(Int(x2))", "\(Int(y2))", "\(ms)"])
            return OhmDeviceActionResult(method: "adb-input-swipe")
        case .type(let text):
            try await shell(["input", "text", text.replacingOccurrences(of: " ", with: "%s")])
            return OhmDeviceActionResult(method: "adb-input-text")
        case .fill(let ref, let text):
            let p = try resolvePoint(x: nil, y: nil, ref: ref, deviceID: device.id, actionName: "fill")
            try await shell(["input", "tap", "\(Int(p.x))", "\(Int(p.y))"])
            try await shell(["input", "text", text.replacingOccurrences(of: " ", with: "%s")])
            return OhmDeviceActionResult(method: "adb-input-fill", resolvedPoint: p)
        case .key(let code):
            try await shell(["input", "keyevent", code])
            return OhmDeviceActionResult(method: "adb-input-keyevent")
        case .button(let button):
            try await shell(["input", "keyevent", Self.androidKeycodes[button] ?? "KEYCODE_HOME"])
            return OhmDeviceActionResult(method: "adb-input-button")
        case .rotate(let orientation):
            try await shell(["settings", "put", "system", "accelerometer_rotation", "0"])
            try await shell(["settings", "put", "system", "user_rotation", Self.androidRotations[orientation] ?? "0"])
            return OhmDeviceActionResult(method: "adb-rotation")
        case .openURL(let url):
            try await shell(["am", "start", "-a", "android.intent.action.VIEW", "-d", url])
            return OhmDeviceActionResult(method: "adb-am-start")
        case .installApp(let path):
            let out = try await commandRunner(adb, ["-s", serial, "install", "-r", path], nil)
            guard out.exitCode == 0 else {
                throw OhmDeviceError.commandFailed(
                    command: "adb install", exitCode: out.exitCode, stderr: out.stderrString)
            }
            return OhmDeviceActionResult(method: "adb-install")
        case .launchApp(let bundleID, _):
            try await shell(["monkey", "-p", bundleID, "-c", "android.intent.category.LAUNCHER", "1"])
            return OhmDeviceActionResult(method: "adb-monkey-launch")
        case .terminateApp(let bundleID):
            try await shell(["am", "force-stop", bundleID])
            return OhmDeviceActionResult(method: "adb-force-stop")
        case .setAppearance(let appearance):
            try await shell(["cmd", "uimode", "night", appearance == .dark ? "yes" : "no"])
            return OhmDeviceActionResult(method: "adb-uimode")
        case .setLocation, .setStatusBar, .pasteboardCopy, .pasteboardPaste:
            throw OhmDeviceError.unsupportedAction(
                action: "\(action)", platform: .android, reason: "Not implemented via plain adb shell")
        }
    }

    private func bootHeadless(_ device: OhmDeviceInfo) async throws -> OhmDeviceInfo {
        if device.platform.isAppleSimulator {
            let udid = device.udid ?? device.id
            _ = try await runSimctl(["boot", udid])
            _ = try await runSimctl(["bootstatus", udid, "-b"])
            return OhmDeviceInfo(
                id: device.id, name: device.name, platform: device.platform, state: .booted,
                osVersion: device.osVersion, runtime: device.runtime, model: device.model,
                screenSize: device.screenSize, udid: udid)
        }
        if device.platform.isAndroid {
            guard
                let emulator = (resolvedToolchain ?? Self.resolveAndroidToolchain(fileExists: fileExists)).emulatorPath
            else { throw OhmDeviceError.toolchainUnavailable("Android emulator binary not found") }
            let avdName = device.id.hasPrefix("avd:") ? String(device.id.dropFirst(4)) : device.name
            try detachedLauncher(
                emulator, ["-avd", avdName, "-no-window", "-no-audio", "-no-boot-anim", "-gpu", "swiftshader_indirect"])
            let adb = try requireADB()
            for _ in 0..<60 {
                let list = try await commandRunner(adb, ["devices", "-l"], nil)
                if let running = Self.parseAdbDevices(list.stdoutString).first(where: \.isBooted) {
                    let boot = try await commandRunner(
                        adb, ["-s", running.id, "shell", "getprop", "sys.boot_completed"], nil)
                    if boot.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "1" { return running }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            throw OhmDeviceError.bootTimedOut(device.id)
        }
        return device
    }

    private func shutdownDevice(_ device: OhmDeviceInfo) async {
        if device.platform.isAppleSimulator {
            _ = try? await commandRunner("/usr/bin/xcrun", ["simctl", "shutdown", device.udid ?? device.id], nil)
        } else if device.platform.isAndroid, let adb = resolvedToolchain?.adbPath {
            _ = try? await commandRunner(adb, ["-s", device.serial ?? device.id, "emu", "kill"], nil)
        }
    }

    private func captureRawPNG(_ device: OhmDeviceInfo) async throws -> Data {
        if device.platform.isAndroid {
            let out = try await commandRunner(
                try requireADB(), ["-s", device.serial ?? device.id, "exec-out", "screencap", "-p"], nil)
            guard out.exitCode == 0 else {
                throw OhmDeviceError.commandFailed(
                    command: "adb screencap", exitCode: out.exitCode, stderr: out.stderrString)
            }
            return out.stdout
        }
        if device.platform.isAppleSimulator {
            return try await runSimctl(["io", device.udid ?? device.id, "screenshot", "--type=png", "-"]).stdout
        }
        throw OhmDeviceError.unsupportedAction(
            action: "screenshot", platform: device.platform, reason: "Physical capture requires active tunnel")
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

    private func requireDevice(id: String) async throws -> OhmDeviceInfo {
        let matcher: (OhmDeviceInfo) -> Bool = {
            $0.id == id || $0.udid == id || $0.serial == id || $0.name.caseInsensitiveCompare(id) == .orderedSame
        }
        if let match = await listDevices().devices.first(where: matcher) { return match }
        if let match = await listDevices(forceRefresh: true).devices.first(where: matcher) { return match }
        throw OhmDeviceError.deviceNotFound(id)
    }

    private func requireADB() throws -> String {
        let toolchain = resolvedToolchain ?? Self.resolveAndroidToolchain(fileExists: fileExists)
        resolvedToolchain = toolchain
        guard let adb = toolchain.adbPath else {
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

    private static func platformFromRuntime(_ runtime: String) -> OhmSimulatedPlatform {
        let lower = runtime.lowercased()
        if lower.contains("watchos") { return .watchOS }
        if lower.contains("tvos") { return .tvOS }
        if lower.contains("xros") || lower.contains("visionos") { return .visionOS }
        return .ios
    }

    private static func versionFromRuntime(_ runtime: String) -> String? {
        guard let suffix = runtime.split(separator: ".").last else { return nil }
        let parts = suffix.split(separator: "-")
        return parts.count >= 3 ? parts.dropFirst().prefix(2).joined(separator: ".") : nil
    }

    private static func stateFromSimctl(_ raw: String) -> OhmDeviceState {
        switch raw.lowercased() {
        case "booted": .booted
        case "shutdown": .shutdown
        case "booting": .booting
        case "shutting down": .shuttingDown
        default: .unknown
        }
    }

    private static func imageDimensions(_ data: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (0, 0) }
        return (
            (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
            (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        )
    }

    // MARK: - Actions - SimulatorKit Dynamic HID Bridge

    private static func canCreateLegacyHIDClient(udid: String) -> Bool {
        guard let devDir = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
        else { return false }
        let path = URL(fileURLWithPath: devDir).deletingLastPathComponent()
            .appendingPathComponent(simulatorKitPathSuffix).path
        guard dlopen(path, RTLD_LAZY) != nil,
            OhmDeviceAXBridge.lookupSimDevice(udid: udid) != nil,
            NSClassFromString("SimulatorKit.SimDeviceLegacyHIDClient") != nil
        else { return false }
        return true
    }

    private static func injectSimulatorHIDUnavailable() -> Bool { false }

    // MARK: - Actions - Subprocess Execution

    private static func runSubprocess(
        executable: String, arguments: [String], stdinData: Data?
    ) async throws -> OhmCommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                let inPipe = stdinData.map { _ in Pipe() }
                if let inPipe { process.standardInput = inPipe }
                do {
                    try process.run()
                    if let stdinData, let inPipe {
                        inPipe.fileHandleForWriting.write(stdinData)
                        try? inPipe.fileHandleForWriting.close()
                    }
                    let stdout = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let stderr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(
                        returning: OhmCommandOutput(stdout: stdout, stderr: stderr, exitCode: process.terminationStatus)
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func launchDetached(executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
    }
}
