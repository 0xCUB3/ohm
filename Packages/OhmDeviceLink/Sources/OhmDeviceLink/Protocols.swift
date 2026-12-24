import Darwin
import Foundation
import OhmCore
import Security

// MARK: - Shared Device Link Codecs & File Stamp

/// Shared immutable JSON codecs and reply helpers used across `OhmDeviceLink`, `OhmDeviceLinkHost`,
/// `ohmd`, and the app bridge to avoid allocating a fresh `JSONEncoder`/`JSONDecoder` per frame.
public enum DeviceLinkCodec {
    // MARK: - Static Variables

    nonisolated(unsafe) public static let encoder = JSONEncoder()
    nonisolated(unsafe) public static let decoder = JSONDecoder()
    nonisolated(unsafe) public static let iso8601Encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    nonisolated(unsafe) public static let iso8601Decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: - Actions

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from call: LinkCall) throws -> T {
        try decoder.decode(type, from: call.payload)
    }

    public static func reply<T: Encodable>(_ call: LinkCall, _ value: T) throws -> LinkReply {
        LinkReply(callID: call.callID, payload: try encoder.encode(value))
    }

    public static func optionalReply<T: Encodable>(_ call: LinkCall, _ value: T?, unavailable: String) throws
        -> LinkReply
    {
        guard let value else { return .failure(callID: call.callID, message: unavailable) }
        return try reply(call, value)
    }

    public static func ack(_ call: LinkCall, _ ok: Bool, unavailable: String) -> LinkReply {
        ok ? LinkReply(callID: call.callID) : .failure(callID: call.callID, message: unavailable)
    }
}

/// Lightweight POSIX `stat` stamp used to skip re-reading and JSON-decoding `paired.json`
/// when the file has not changed on disk across `Ohm.app` and `ohmd`.
public struct PairedArchiveStamp: Equatable, Sendable {
    // MARK: - Variables

    public let inode: ino_t
    public let size: off_t
    public let mtimeSec: Int
    public let mtimeNsec: Int

    // MARK: - Actions

    public static func read(path: String) -> PairedArchiveStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return PairedArchiveStamp(
            inode: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }
}

// MARK: - Modular Device Link Protocol Boundaries

public enum DeviceLinkError: Error, Sendable, Equatable, LocalizedError {
    case handshakeFailed(String)
    case unauthorizedScope(required: DeviceLinkScope, granted: DeviceLinkScope)
    case peerRevoked
    case privateSpaceBlocked
    case unknownCapability(String)
    case pairingExpired
    case invalidInvite(String)
    case transportClosed
    case invalidFrame(String)
    case frameTooLarge(size: Int, max: Int)
    case timeout
    /// The device took the connection and then said nothing, as when a question on its screen holds Ohm up.
    case notResponding

    public var errorDescription: String? {
        switch self {
        case .handshakeFailed(let msg):
            if msg.hasPrefix("Requires ") && msg.contains(" access") {
                if msg.contains("Ohm Settings") || msg.contains("Request Access") {
                    return msg
                }
                return
                    "\(msg). Request access below or set this device to Run Ask & Tabs in Ohm Settings → Devices on the host Mac."
            }
            if msg.hasPrefix("This device ") {
                return msg
            }
            return "Could not verify device identity: \(msg)"
        case .unauthorizedScope(let req, let granted):
            return
                "Requires \(Self.accessLabel(for: req)) access (currently \(Self.accessLabel(for: granted))). Request access below or set this device to Run Ask & Tabs in Ohm Settings → Devices on the host Mac."
        case .peerRevoked:
            return "That Mac removed this device. Connect to it again in Ohm Settings > Devices."
        case .privateSpaceBlocked: return "Private windows stay on their device."
        case .unknownCapability(let cap): return "Unsupported device capability: \(cap)"
        case .pairingExpired: return "That invite link expired. Copy a new one on the Mac."
        case .invalidInvite(let msg): return "Invalid link invite: \(msg)"
        case .transportClosed:
            return
                "Lost connection to the linked Mac. Make sure Ohm is open on that Mac and both devices are on the same network."
        case .invalidFrame(let msg): return "Corrupted frame: \(msg)"
        case .frameTooLarge(let size, let max): return "Frame size \(size) bytes exceeds limit of \(max) bytes"
        case .timeout:
            return "The linked Mac didn’t respond in time. Check that it’s awake and Ohm is running."
        case .notResponding:
            return "The linked Mac isn’t responding. Check whether Ohm is waiting for an answer on its screen."
        }
    }

    private static func accessLabel(for scope: DeviceLinkScope) -> String {
        switch scope {
        case .tabsOnly: return "Tabs & Read Ask"
        case .approve: return "Run Ask & Tabs"
        case .fullControl: return "Full Control"
        }
    }
}

/// Discovered candidate on LAN or Tailnet. Discovery streams ONLY run while actively subscribed.
public struct LinkCandidate: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let kind: DeviceKind
    public let route: LinkRoute
    public let fingerprintPrefix: String?

    public init(
        id: String,
        name: String,
        kind: DeviceKind,
        route: LinkRoute,
        fingerprintPrefix: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.route = route
        self.fingerprintPrefix = fingerprintPrefix
    }
}

/// Untrusted bidirectional framed byte pipe. End-to-end encryption always runs ABOVE `LinkPipe`.
public protocol LinkPipe: Sendable {
    var routeKind: LinkRouteKind { get }
    var maxFrameBytes: Int { get }
    func sendFrame(_ data: Data) async throws
    func receiveFrame() async throws -> Data
    func close() async
}

extension LinkPipe {
    /// Default transport frame ceiling matching `NWConnectionPipe.maxFrameBytes` (4 MiB).
    public var maxFrameBytes: Int { 4 * 1024 * 1024 }

    /// Receives a frame, closing the pipe and throwing `DeviceLinkError.timeout` if none arrives in time.
    public func receiveFrame(timeout: Duration) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await self.receiveFrame()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw DeviceLinkError.timeout
            }
            do {
                guard let result = try await group.next() else {
                    group.cancelAll()
                    throw DeviceLinkError.transportClosed
                }
                group.cancelAll()
                return result
            } catch {
                if error as? DeviceLinkError == .timeout || Task.isCancelled {
                    await self.close()
                }
                group.cancelAll()
                throw error
            }
        }
    }
}

/// Swappable discovery source (Bonjour LAN, Tailscale probe, saved routes, or future iCloud roster).
public protocol LinkDiscovery: Sendable {
    func candidates() -> AsyncStream<[LinkCandidate]>
}

/// Swappable untrusted transport (LAN TCP, Tailscale Serve HTTPS/WSS, direct URL, or future CloudKit mailbox).
public protocol LinkTransport: Sendable {
    var supportedKinds: Set<LinkRouteKind> { get }
    func dial(_ route: LinkRoute) async throws -> any LinkPipe
}

/// Optional server-side listener for Mac hosts that explicitly opt into `"Let my devices reach this Mac"`.
public protocol LinkListenerTransport: LinkTransport {
    var listeningPort: UInt16? { get }
    func waitUntilListeningPortReady(timeout: Duration) async -> UInt16?
    func listen(serviceName: String, deviceKind: DeviceKind, fingerprintPrefix: String) -> AsyncThrowingStream<
        any LinkPipe, Error
    >
    func stopListening() async
}

extension LinkListenerTransport {
    public var listeningPort: UInt16? { nil }
    public func waitUntilListeningPortReady(timeout: Duration) async -> UInt16? { listeningPort }
}

/// Request envelope dispatched across an authenticated `LinkSession`.
public struct LinkCall: Codable, Sendable, Equatable {
    public let callID: UUID
    public let capability: String
    public let method: String
    public let payload: Data

    public init(callID: UUID = UUID(), capability: String, method: String, payload: Data = Data()) {
        self.callID = callID
        self.capability = capability
        self.method = method
        self.payload = payload
    }
}

/// Response envelope returned from a `LinkCapability` handler.
public struct LinkReply: Codable, Sendable, Equatable {
    public let callID: UUID
    public let ok: Bool
    public let payload: Data
    public let errorMessage: String?

    public init(callID: UUID, ok: Bool = true, payload: Data = Data(), errorMessage: String? = nil) {
        self.callID = callID
        self.ok = ok
        self.payload = payload
        self.errorMessage = errorMessage
    }

    public static func failure(callID: UUID, message: String) -> LinkReply {
        LinkReply(callID: callID, ok: false, payload: Data(), errorMessage: message)
    }
}

/// Authenticated peer context supplied to every `LinkCapability` handler after passing `DeviceLinkGate`.
public struct PeerContext: Sendable, Equatable {
    public let peerID: UUID
    public let peerName: String
    public let peerKind: DeviceKind
    public let publicKeyFingerprint: String
    public let effectiveScope: DeviceLinkScope
    /// Unique identifier of the authenticated server connection session handling this call.
    public let sessionID: UUID
    /// Whether this host explicitly allows this peer to view and drive live pages/windows.
    public let allowsRemoteTakeover: Bool

    public init(
        peerID: UUID,
        peerName: String,
        peerKind: DeviceKind,
        publicKeyFingerprint: String,
        effectiveScope: DeviceLinkScope,
        sessionID: UUID = UUID(),
        allowsRemoteTakeover: Bool = false
    ) {
        self.peerID = peerID
        self.peerName = peerName
        self.peerKind = peerKind
        self.publicKeyFingerprint = publicKeyFingerprint
        self.effectiveScope = effectiveScope
        self.sessionID = sessionID
        self.allowsRemoteTakeover = allowsRemoteTakeover
    }
}

/// Swappable capability module (`tabs`, `agents`, `approvals`, `previews`, `vitals`).
public protocol LinkCapability: Sendable {
    var id: String { get }
    func minimumScope(for method: String) -> DeviceLinkScope
    func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply
}

/// Server-pushed streaming event frame carried inside an authenticated `SecureChannel`.
public struct LinkStreamEvent: Codable, Sendable, Equatable {
    public let eventID: UUID
    public let capability: String
    public let sessionID: UUID
    public let kind: String
    public let payload: Data
    public let timestamp: Date
    /// Optional owning turn identifier so clients ignore delayed frames from a superseded turn.
    public let turnID: String?
    /// Optional monotonic sequence number within a turn.
    public let sequence: Int?

    public init(
        eventID: UUID = UUID(),
        capability: String,
        sessionID: UUID,
        kind: String,
        payload: Data = Data(),
        timestamp: Date = Date(),
        turnID: String? = nil,
        sequence: Int? = nil
    ) {
        self.eventID = eventID
        self.capability = capability
        self.sessionID = sessionID
        self.kind = kind
        self.payload = payload
        self.timestamp = timestamp
        self.turnID = turnID
        self.sequence = sequence
    }
}

/// Wire frame carried inside the encrypted `SecureChannel`.
public enum LinkWireMessage: Codable, Sendable, Equatable {
    case call(LinkCall)
    case reply(LinkReply)
    case event(LinkStreamEvent)
    case ping(Date)
    case pong(Date)
    case goodbye(reason: String)
    case link(LinkRequestMessage)
}

/// Interprocess exclusive `flock` wrapper protecting shared `paired.json` read-modify-write cycles
/// between `Ohm.app` and headless `ohmd`.
public enum PairedDevicesFileLock {
    public static func withExclusiveLock<T>(for fileURL: URL, _ body: () throws -> T) throws -> T {
        let dir = fileURL.deletingLastPathComponent()
        let dirExisted = FileManager.default.fileExists(atPath: dir.path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !dirExisted {
            chmod(dir.path, 0o700)
        }
        let lockURL = fileURL.appendingPathExtension("lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "Failed to open paired devices lock file at \(lockURL.path)"]
            )
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let code = errno
            close(fd)
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: "Failed to acquire paired devices lock at \(lockURL.path)"]
            )
        }
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
        return try body()
    }
}

/// Canonical Device Link storage shared by `Ohm.app` and headless `ohmd` so each Mac has ONE identity
/// and ONE paired-device archive.
public enum DeviceLinkSharedStorage {
    private struct StoredIdentity: Codable {
        let deviceID: UUID
        let signingKeyData: Data
    }

    public static let defaultKeychainService = "app.ohm.browser.devicelink"
    private static let keychainAccount = "identity.v1"

    public static func directoryURL(
        homeDirectory: URL? = nil
    ) -> URL {
        if let homeDirectory {
            return
                homeDirectory
                .appendingPathComponent("Library/Application Support/Ohm/DeviceLink", isDirectory: true)
                .standardizedFileURL
        }
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return
            appSupport
            .appendingPathComponent("Ohm/DeviceLink", isDirectory: true)
            .standardizedFileURL
    }

    public static func pairedDevicesURL(
        homeDirectory: URL? = nil
    ) -> URL {
        directoryURL(homeDirectory: homeDirectory).appendingPathComponent("paired.json")
    }

    private enum KeychainReadResult {
        case found(Data)
        case notFound
        case failure(OSStatus)
    }

    private enum KeychainWriteResult {
        case added
        case duplicate
        case failure(OSStatus)
    }

    /// Loads or creates this device's persistent signing identity from Keychain (matching `Ohm.app`),
    /// falling back to a `0600` file under `DeviceLink/` only when the Keychain item is absent and
    /// Keychain writes fail. Transient Keychain read errors never overwrite an existing item.
    public static func loadOrCreateIdentity(
        service: String = defaultKeychainService,
        name: String,
        kind: DeviceKind,
        fallbackDirectory: URL? = nil
    ) -> DeviceIdentity {
        let fallbackURL = (fallbackDirectory ?? directoryURL()).appendingPathComponent("identity.v1.json")

        switch readKeychain(service: service) {
        case .found(let data):
            if let restored = decodeIdentity(from: data, name: name, kind: kind) {
                try? FileManager.default.removeItem(at: fallbackURL)
                return restored
            }
            // Do not overwrite an unreadable Keychain entry silently; fall back if available.
            if let data = try? Data(contentsOf: fallbackURL),
                let restored = decodeIdentity(from: data, name: name, kind: kind)
            {
                return restored
            }
            return DeviceIdentity(name: name, kind: kind)

        case .failure:
            // Transient Keychain error (e.g. locked device / interaction not allowed):
            // never overwrite Keychain or destroy an existing fallback file.
            if let data = try? Data(contentsOf: fallbackURL),
                let restored = decodeIdentity(from: data, name: name, kind: kind)
            {
                return restored
            }
            return DeviceIdentity(name: name, kind: kind, isEphemeralFallback: true)

        case .notFound:
            if let data = try? Data(contentsOf: fallbackURL),
                let restored = decodeIdentity(from: data, name: name, kind: kind)
            {
                switch addKeychain(service: service, data: data) {
                case .added:
                    try? FileManager.default.removeItem(at: fallbackURL)
                    return restored
                case .duplicate:
                    if case .found(let existingData) = readKeychain(service: service),
                        let existing = decodeIdentity(from: existingData, name: name, kind: kind)
                    {
                        try? FileManager.default.removeItem(at: fallbackURL)
                        return existing
                    }
                    return restored
                case .failure:
                    return restored
                }
            }

            let fresh = DeviceIdentity(name: name, kind: kind)
            if let data = try? DeviceLinkCodec.encode(
                StoredIdentity(deviceID: fresh.deviceID, signingKeyData: fresh.signingKeyData))
            {
                switch addKeychain(service: service, data: data) {
                case .added:
                    break
                case .duplicate:
                    if case .found(let existingData) = readKeychain(service: service),
                        let existing = decodeIdentity(from: existingData, name: name, kind: kind)
                    {
                        return existing
                    }
                case .failure:
                    let dir = fallbackURL.deletingLastPathComponent()
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    chmod(dir.path, 0o700)
                    try? data.write(to: fallbackURL, options: .atomic)
                    chmod(fallbackURL.path, 0o600)
                }
            }
            return fresh
        }
    }

    private static func decodeIdentity(from data: Data, name: String, kind: DeviceKind) -> DeviceIdentity? {
        guard let stored = try? DeviceLinkCodec.decode(StoredIdentity.self, from: data) else { return nil }
        return DeviceIdentity(deviceID: stored.deviceID, name: name, kind: kind, signingKeyData: stored.signingKeyData)
    }

    private static func readKeychain(service: String) -> KeychainReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return .failure(errSecDecode) }
            return .found(data)
        case errSecItemNotFound:
            return .notFound
        default:
            return .failure(status)
        }
    }

    private static func addKeychain(service: String, data: Data) -> KeychainWriteResult {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keychainAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        switch status {
        case errSecSuccess: return .added
        case errSecDuplicateItem: return .duplicate
        default: return .failure(status)
        }
    }
}
