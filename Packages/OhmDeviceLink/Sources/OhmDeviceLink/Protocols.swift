import Darwin
import Foundation
import OhmCore
import Security

// MARK: - Shared Device Link Codecs

/// Shared immutable JSON codecs and reply helpers avoiding per-frame encoder/decoder allocation.
public enum DeviceLinkCodec {
    // MARK: - Static Variables

    public static let encoder = JSONEncoder()
    /// The same words for the same value on every device, for digests.
    public static let sortedEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()
    public static let decoder = JSONDecoder()
    public static let iso8601Encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    public static let iso8601Decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: - Actions

    public static func encode<T: Encodable>(_ value: T) throws -> Data { try encoder.encode(value) }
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

    /// `head` and then `bytes` as they are, which JSON would make a third larger every time it holds them.
    static func join(_ head: some Encodable, _ bytes: Data) throws -> Data {
        let head = try encode(head)
        var joined = Data(capacity: 4 + head.count + bytes.count)
        withUnsafeBytes(of: UInt32(head.count).bigEndian) { joined.append(contentsOf: $0) }
        joined.append(head)
        joined.append(bytes)
        return joined
    }

    static func split<T: Decodable>(_ type: T.Type, from data: Data) throws -> (head: T, bytes: Data) {
        guard data.count >= 4 else { throw DeviceLinkError.invalidFrame("no head") }
        let count = Int(data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard data.count - 4 >= count else { throw DeviceLinkError.invalidFrame("head cut short") }
        let rest = data.dropFirst(4)
        return (try decode(type, from: Data(rest.prefix(count))), Data(rest.dropFirst(count)))
    }
}

// MARK: - Modular Device Link Protocol Boundaries

public enum DeviceLinkError: Error, Sendable, Equatable, LocalizedError {
    /// The other device didn't prove who it is, or speaks another protocol.
    case handshakeFailed(String)
    /// The other device answered a call with a no, in its own words.
    case requestFailed(String)
    case unauthorizedScope(required: DeviceLinkScope, granted: DeviceLinkScope)
    case peerRevoked
    case privateSpaceBlocked
    case unknownCapability(String)
    case pairingExpired
    case transportClosed
    case invalidFrame(String)
    case frameTooLarge(size: Int, max: Int)
    case timeout
    /// The device took the connection and then said nothing, as when a question on its screen holds Ohm up.
    case notResponding

    public var errorDescription: String? {
        switch self {
        case .handshakeFailed(let msg): return "Could not verify device identity: \(msg)"
        case .requestFailed(let msg): return msg
        case .unauthorizedScope(let req, let granted):
            return
                "Requires \(Self.accessLabel(for: req)) access (currently \(Self.accessLabel(for: granted))). Request access below or set this device to Run Agents & Tabs in Ohm Settings → Devices on the host Mac."
        case .peerRevoked:
            return "That Mac removed this device. Connect to it again in Ohm Settings > Devices."
        case .privateSpaceBlocked: return "Private windows stay on their device."
        case .unknownCapability(let cap): return "Unsupported device capability: \(cap)"
        case .pairingExpired: return "That invite link expired. Copy a new one on the Mac."
        case .transportClosed:
            return
                "Lost connection to the linked Mac. Make sure Ohm is open on that Mac and both devices are on the same network."
        case .invalidFrame(let msg): return "Corrupted frame: \(msg)"
        case .frameTooLarge(let size, let max): return "Frame size \(size) bytes exceeds limit of \(max) bytes"
        case .timeout: return "The linked Mac didn’t respond in time. Check that it’s awake and Ohm is running."
        case .notResponding:
            return "The linked Mac isn’t responding. Check whether Ohm is waiting for an answer on its screen."
        }
    }

    private static func accessLabel(for scope: DeviceLinkScope) -> String {
        switch scope {
        case .tabsOnly: return "Tabs & Read Agents"
        case .approve: return "Run Agents & Tabs"
        case .fullControl: return "Full Control"
        }
    }
}

/// Discovered candidate on LAN or Tailnet. Discovery streams run only while actively subscribed.
public struct LinkCandidate: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let kind: DeviceKind
    public let route: LinkRoute
    public let fingerprintPrefix: String?

    public init(id: String, name: String, kind: DeviceKind, route: LinkRoute, fingerprintPrefix: String? = nil) {
        (self.id, self.name, self.kind, self.route, self.fingerprintPrefix) = (id, name, kind, route, fingerprintPrefix)
    }
}

/// Untrusted bidirectional framed byte pipe. End-to-end encryption always runs above `LinkPipe`.
public protocol LinkPipe: Sendable {
    var routeKind: LinkRouteKind { get }
    var maxFrameBytes: Int { get }
    var remoteHost: String? { get }
    func sendFrame(_ data: Data) async throws
    func receiveFrame() async throws -> Data
    func close() async
}

extension LinkPipe {
    public var maxFrameBytes: Int { 4 * 1024 * 1024 }
    public var remoteHost: String? { nil }

    /// Receives a frame, closing the pipe and throwing `DeviceLinkError.timeout` if none arrives in time.
    public func receiveFrame(timeout: Duration) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await self.receiveFrame() }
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
                if error as? DeviceLinkError == .timeout || Task.isCancelled { await self.close() }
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

/// Swappable untrusted transport, such as TCP over the local network or Tailscale.
public protocol LinkTransport: Sendable {
    var supportedKinds: Set<LinkRouteKind> { get }
    func dial(_ route: LinkRoute) async throws -> any LinkPipe
}

/// Optional server-side listener for Mac hosts that opt into `"Let my devices reach this Mac"`.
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
        (self.callID, self.capability, self.method, self.payload) = (callID, capability, method, payload)
    }
}

/// Response envelope returned from a `LinkCapability` handler.
public struct LinkReply: Codable, Sendable, Equatable {
    public let callID: UUID
    public let ok: Bool
    public let payload: Data
    public let errorMessage: String?

    public init(callID: UUID, ok: Bool = true, payload: Data = Data(), errorMessage: String? = nil) {
        (self.callID, self.ok, self.payload, self.errorMessage) = (callID, ok, payload, errorMessage)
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
    public let sessionID: UUID
    public let allowsRemoteTakeover: Bool
    public let allowsScreenSharing: Bool
    public let allowsScreenControl: Bool

    public init(
        peerID: UUID, peerName: String, peerKind: DeviceKind, publicKeyFingerprint: String,
        effectiveScope: DeviceLinkScope, sessionID: UUID = UUID(), allowsRemoteTakeover: Bool = false,
        allowsScreenSharing: Bool = false, allowsScreenControl: Bool = false
    ) {
        (
            self.peerID, self.peerName, self.peerKind, self.publicKeyFingerprint, self.effectiveScope, self.sessionID,
            self.allowsRemoteTakeover, self.allowsScreenSharing, self.allowsScreenControl
        ) = (
            peerID, peerName, peerKind, publicKeyFingerprint, effectiveScope, sessionID, allowsRemoteTakeover,
            allowsScreenSharing, allowsScreenControl && allowsScreenSharing
        )
    }

    /// Whether both are the same device by its ID and key, over whichever session.
    public func isSameDevice(as other: PeerContext) -> Bool {
        peerID == other.peerID && publicKeyFingerprint == other.publicKeyFingerprint
    }

    /// Whether both are one session of the same device. Access may change during a session, so it doesn't count.
    public func isSameSession(as other: PeerContext) -> Bool {
        isSameDevice(as: other) && sessionID == other.sessionID
    }
}

/// Swappable capability module (`tabs`, `agents`, `approvals`, `previews`, `vitals`).
public protocol LinkCapability: Sendable {
    var id: String { get }
    func minimumScope(for method: String) -> DeviceLinkScope
    func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply
}

/// Device identity and platform come from the authenticated session.
public struct DevicePresenceReport: Codable, Sendable, Equatable {
    public let awake: Bool
    public let unlocked: Bool
    public let foreground: Bool
    public let idleAge: TimeInterval
    public let viewedSessions: Set<UUID>
    public let sequence: UInt64

    public init(
        awake: Bool, unlocked: Bool, foreground: Bool, idleAge: TimeInterval,
        viewedSessions: Set<UUID>, sequence: UInt64
    ) {
        self.awake = awake
        self.unlocked = unlocked
        self.foreground = foreground
        self.idleAge = idleAge
        self.viewedSessions = viewedSessions
        self.sequence = sequence
    }
}

public struct AgentNotificationReceipt: Codable, Sendable, Equatable {
    public let eventID: UUID
    public let accepted: Bool

    public init(eventID: UUID, accepted: Bool) {
        self.eventID = eventID
        self.accepted = accepted
    }
}

public enum AgentNotificationEvent: String, Sendable {
    case notify = "agent.notify"
    case dismiss = "agent.dismiss"

    public static let capability = "agents"
    public static let presenceMethod = "presence"
    public static let receiptMethod = "notificationReceipt"
    public static let scope: DeviceLinkScope = .tabsOnly
}

/// Server-pushed streaming event frame carried inside an authenticated `SecureChannel`.
public struct LinkStreamEvent: Codable, Sendable, Equatable {
    public let eventID: UUID
    public let capability: String
    public let sessionID: UUID
    public let kind: String
    public let payload: Data
    public let timestamp: Date
    public let turnID: String?
    public let sequence: Int?

    public init(
        eventID: UUID = UUID(), capability: String, sessionID: UUID, kind: String, payload: Data = Data(),
        timestamp: Date = Date(), turnID: String? = nil, sequence: Int? = nil
    ) {
        (
            self.eventID, self.capability, self.sessionID, self.kind, self.payload, self.timestamp, self.turnID,
            self.sequence
        ) = (eventID, capability, sessionID, kind, payload, timestamp, turnID, sequence)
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
    /// A piece of the live video session `id`, or of what its viewer answers. Its bytes go over as they are.
    case media(id: UUID, Data)
    /// A call whose payload goes over as it is, for a peer known to take one.
    case data(LinkCall)

    // MARK: - Static Variables

    /// No JSON begins with either.
    private static let mediaTag: UInt8 = 0x00
    private static let dataTag: UInt8 = 0x01

    // MARK: - Actions

    func encoded() throws -> Data {
        if case .data(let call) = self {
            let head = LinkCall(callID: call.callID, capability: call.capability, method: call.method)
            return try Data([Self.dataTag]) + DeviceLinkCodec.join(head, call.payload)
        }
        guard case .media(let id, let bytes) = self else { return try DeviceLinkCodec.encode(self) }
        var data = Data(capacity: 17 + bytes.count)
        data.append(Self.mediaTag)
        withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
        data.append(bytes)
        return data
    }

    static func decoded(from data: Data) throws -> LinkWireMessage {
        if data.first == dataTag {
            let (head, payload) = try DeviceLinkCodec.split(LinkCall.self, from: data.dropFirst())
            return .data(
                LinkCall(callID: head.callID, capability: head.capability, method: head.method, payload: payload))
        }
        guard data.first == mediaTag else { return try DeviceLinkCodec.decode(LinkWireMessage.self, from: data) }
        let body = data.dropFirst()
        guard let id = MediaSessionOffer.linkID(for: Data(body.prefix(MediaWire.tokenBytes))) else {
            throw DeviceLinkError.invalidFrame("media frame too short")
        }
        return .media(id: id, Data(body.dropFirst(MediaWire.tokenBytes)))
    }
}

/// Canonical Device Link storage shared by `Ohm.app` and headless `ohmd`.
public enum DeviceLinkSharedStorage {
    private struct StoredIdentity: Codable {
        let deviceID: UUID
        let signingKeyData: Data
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

    public static let defaultKeychainService = "app.ohm.browser.devicelink"
    private static let keychainAccount = "identity.v1"

    public static func directoryURL(homeDirectory: URL? = nil) -> URL {
        let base =
            homeDirectory?.appendingPathComponent("Library/Application Support", isDirectory: true)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Ohm/DeviceLink", isDirectory: true).standardizedFileURL
    }

    public static func pairedDevicesURL(homeDirectory: URL? = nil) -> URL {
        directoryURL(homeDirectory: homeDirectory).appendingPathComponent("paired.json")
    }

    /// Loads or creates this device's persistent signing identity from Keychain, falling back to a
    /// `0600` file under `DeviceLink/` only when absent and Keychain writes fail. Transient Keychain
    /// read errors never overwrite an existing item.
    public static func loadOrCreateIdentity(
        service: String = defaultKeychainService, name: String, kind: DeviceKind, fallbackDirectory: URL? = nil
    ) -> DeviceIdentity {
        let fallbackURL = (fallbackDirectory ?? directoryURL()).appendingPathComponent("identity.v1.json")
        switch readKeychain(service: service) {
        case .found(let data):
            if let restored = decodeIdentity(from: data, name: name, kind: kind) {
                try? FileManager.default.removeItem(at: fallbackURL)
                return restored
            }
            return readFallback(at: fallbackURL, name: name, kind: kind)?.1
                ?? DeviceIdentity(name: name, kind: kind, isEphemeralFallback: true)

        case .failure:
            return readFallback(at: fallbackURL, name: name, kind: kind)?.1
                ?? DeviceIdentity(name: name, kind: kind, isEphemeralFallback: true)

        case .notFound:
            if let (data, restored) = readFallback(at: fallbackURL, name: name, kind: kind) {
                switch addKeychain(service: service, data: data) {
                case .added:
                    try? FileManager.default.removeItem(at: fallbackURL)
                    return restored
                case .duplicate:
                    if let existing = readKeychainIdentity(service: service, name: name, kind: kind) {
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
                    return fresh
                case .duplicate:
                    if let existing = readKeychainIdentity(service: service, name: name, kind: kind) {
                        return existing
                    }
                case .failure:
                    if saveFallback(data, to: fallbackURL) { return fresh }
                }
            }
            return DeviceIdentity(
                deviceID: fresh.deviceID, name: name, kind: kind, signingKeyData: fresh.signingKeyData,
                isEphemeralFallback: true) ?? DeviceIdentity(name: name, kind: kind, isEphemeralFallback: true)
        }
    }

    private static func readFallback(at url: URL, name: String, kind: DeviceKind) -> (Data, DeviceIdentity)? {
        guard let data = try? Data(contentsOf: url),
            let identity = decodeIdentity(from: data, name: name, kind: kind)
        else { return nil }
        return (data, identity)
    }

    private static func saveFallback(_ data: Data, to url: URL) -> Bool {
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            chmod(dir.path, 0o700)
            try data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
            return true
        } catch {
            return false
        }
    }

    private static func readKeychainIdentity(service: String, name: String, kind: DeviceKind) -> DeviceIdentity? {
        guard case .found(let data) = readKeychain(service: service) else { return nil }
        return decodeIdentity(from: data, name: name, kind: kind)
    }

    private static func decodeIdentity(from data: Data, name: String, kind: DeviceKind) -> DeviceIdentity? {
        guard let stored = try? DeviceLinkCodec.decode(StoredIdentity.self, from: data) else { return nil }
        return DeviceIdentity(deviceID: stored.deviceID, name: name, kind: kind, signingKeyData: stored.signingKeyData)
    }

    private static func baseQuery(service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keychainAccount,
        ]
    }

    private static func readKeychain(service: String) -> KeychainReadResult {
        var query = baseQuery(service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess: return (result as? Data).map(KeychainReadResult.found) ?? .failure(errSecDecode)
        case errSecItemNotFound: return .notFound
        case let status: return .failure(status)
        }
    }

    private static func addKeychain(service: String, data: Data) -> KeychainWriteResult {
        var item = baseQuery(service: service)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        switch SecItemAdd(item as CFDictionary, nil) {
        case errSecSuccess: return .added
        case errSecDuplicateItem: return .duplicate
        case let status: return .failure(status)
        }
    }
}
