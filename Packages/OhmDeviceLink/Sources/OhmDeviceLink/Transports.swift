import Foundation
import Network
import OhmCore

// MARK: - Modular Plug-and-Play Transports & Discovery

/// Zero-State-0 Bonjour discovery for `_ohmlink._tcp`.
/// The `NWBrowser` is ONLY allocated when a caller iterates `candidates()` (e.g. while the Pairing Sheet is open)
/// and is cancelled immediately on stream termination so zero idle UDP/Bonjour sockets remain.
public final class BonjourLinkDiscovery: LinkDiscovery, @unchecked Sendable {
    public static let serviceType = "_ohmlink._tcp"
    private let localDeviceID: UUID

    public init(localDeviceID: UUID) {
        self.localDeviceID = localDeviceID
    }

    public func candidates() -> AsyncStream<[LinkCandidate]> {
        let ownID = localDeviceID.uuidString
        return AsyncStream { continuation in
            let queue = DispatchQueue(label: "app.ohm.devicelink.bonjour", qos: .userInitiated)
            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: params)

            browser.browseResultsChangedHandler = { results, _ in
                var list: [LinkCandidate] = []
                for result in results {
                    guard case .service(let name, _, _, _) = result.endpoint else { continue }
                    var kind: DeviceKind = .macBook
                    var fpPrefix: String?
                    var peerIDString: String?
                    if case .bonjour(let txt) = result.metadata {
                        if let rawKind = txt["kind"], let parsed = DeviceKind(rawValue: rawKind) {
                            kind = parsed
                        }
                        fpPrefix = txt["fp"]
                        peerIDString = txt["id"]
                    }
                    if peerIDString == ownID { continue }
                    let route = LinkRoute(kind: .bonjourLAN, endpoint: name, port: nil, serviceName: name)
                    list.append(
                        LinkCandidate(
                            id: peerIDString ?? name,
                            name: name,
                            kind: kind,
                            route: route,
                            fingerprintPrefix: fpPrefix
                        ))
                }
                continuation.yield(
                    list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
            }

            continuation.onTermination = { _ in
                browser.cancel()
            }
            browser.start(queue: queue)
        }
    }
}

/// Framed TCP pipe over Apple's `Network.NWConnection` (4-byte big-endian length prefix).
/// Never runs at State 0; dials strictly on demand or accepts on an explicitly opted-in Mac host.
public actor NWConnectionPipe: LinkPipe {
    public let routeKind: LinkRouteKind
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var isClosed = false
    private static let maxFrameBytes = 4 * 1024 * 1024

    public init(connection: NWConnection, routeKind: LinkRouteKind = .bonjourLAN, queue: DispatchQueue) {
        self.connection = connection
        self.routeKind = routeKind
        self.queue = queue
    }

    public func waitUntilReady(timeoutSeconds: Double = 5.0) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = ResumeOnceBox(cont)
            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                box.resume(throwing: DeviceLinkError.timeout)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume(returning: ())
                case .failed(let err):
                    box.resume(throwing: err)
                case .cancelled:
                    box.resume(throwing: DeviceLinkError.transportClosed)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func sendFrame(_ data: Data) async throws {
        guard !isClosed else { throw DeviceLinkError.transportClosed }
        guard data.count <= Self.maxFrameBytes else {
            throw DeviceLinkError.invalidFrame("frame exceeds max size")
        }
        var length = UInt32(data.count).bigEndian
        var framed = Data(bytes: &length, count: 4)
        framed.append(data)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(
                content: framed,
                completion: .contentProcessed { error in
                    if let error { cont.resume(throwing: error) } else { cont.resume() }
                })
        }
    }

    public func receiveFrame() async throws -> Data {
        guard !isClosed else { throw DeviceLinkError.transportClosed }
        let header = try await receiveExact(4)
        let length = Int(header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard length > 0 && length <= Self.maxFrameBytes else {
            throw DeviceLinkError.invalidFrame("invalid frame length \(length)")
        }
        return try await receiveExact(length)
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
    }

    private func receiveExact(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data, data.count == count {
                    cont.resume(returning: data)
                } else if isComplete {
                    cont.resume(throwing: DeviceLinkError.transportClosed)
                } else {
                    cont.resume(throwing: DeviceLinkError.transportClosed)
                }
            }
        }
    }
}

/// LAN / Bonjour transport supporting both on-demand dialing and opt-in Mac host listening.
public final class LANLinkTransport: LinkListenerTransport, @unchecked Sendable {
    public let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    private let queue = DispatchQueue(label: "app.ohm.devicelink.lan", qos: .userInitiated)
    private let lock = NSLock()
    private var activeListener: NWListener?
    private let localDeviceID: UUID

    public init(localDeviceID: UUID) {
        self.localDeviceID = localDeviceID
    }

    public func dial(_ route: LinkRoute) async throws -> any LinkPipe {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let endpoint: NWEndpoint
        if let serviceName = route.serviceName, !serviceName.isEmpty {
            endpoint = .service(
                name: serviceName, type: BonjourLinkDiscovery.serviceType, domain: "local.", interface: nil)
        } else {
            let port = NWEndpoint.Port(integerLiteral: UInt16(clamping: route.port ?? 48_921))
            endpoint = .hostPort(host: NWEndpoint.Host(route.endpoint), port: port)
        }
        let conn = NWConnection(to: endpoint, using: params)
        let pipe = NWConnectionPipe(connection: conn, routeKind: .bonjourLAN, queue: queue)
        try await pipe.waitUntilReady()
        return pipe
    }

    public func listen(serviceName: String, deviceKind: DeviceKind, fingerprintPrefix: String) -> AsyncThrowingStream<
        any LinkPipe, Error
    > {
        let ownID = localDeviceID.uuidString
        return AsyncThrowingStream { continuation in
            do {
                let params = NWParameters.tcp
                params.includePeerToPeer = true
                let listener = try NWListener(using: params)
                var txt = NWTXTRecord()
                txt["id"] = ownID
                txt["kind"] = deviceKind.rawValue
                txt["fp"] = fingerprintPrefix
                listener.service = NWListener.Service(
                    name: serviceName, type: BonjourLinkDiscovery.serviceType, txtRecord: txt)
                listener.newConnectionHandler = { [queue] conn in
                    let pipe = NWConnectionPipe(connection: conn, routeKind: .bonjourLAN, queue: queue)
                    Task {
                        if (try? await pipe.waitUntilReady(timeoutSeconds: 4.0)) != nil {
                            continuation.yield(pipe)
                        } else {
                            await pipe.close()
                        }
                    }
                }
                listener.stateUpdateHandler = { state in
                    if case .failed(let err) = state {
                        continuation.finish(throwing: err)
                    }
                }
                lock.withLock {
                    activeListener?.cancel()
                    activeListener = listener
                }
                continuation.onTermination = { [weak self] _ in
                    self?.lock.withLock {
                        self?.activeListener?.cancel()
                        self?.activeListener = nil
                    }
                }
                listener.start(queue: queue)
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    public func stopListening() async {
        lock.withLock {
            activeListener?.cancel()
            activeListener = nil
        }
    }
}

/// WebSocket-over-HTTPS transport for Tailscale Serve (`https://*.ts.net`) and direct `wss://` relay endpoints.
/// Because `SecureChannel` runs its own Noise-style P-256 + X25519 + ChaChaPoly session ABOVE this pipe,
/// Tailscale Serve TLS termination or proxies cannot read or forge Ohm frames.
public actor WebSocketLinkPipe: LinkPipe {
    public let routeKind: LinkRouteKind
    private let task: URLSessionWebSocketTask
    private var isClosed = false

    public init(url: URL, routeKind: LinkRouteKind) {
        self.routeKind = routeKind
        let session = URLSession(configuration: .ephemeral)
        self.task = session.webSocketTask(with: url)
        self.task.maximumMessageSize = 4 * 1024 * 1024
        self.task.resume()
    }

    public func sendFrame(_ data: Data) async throws {
        guard !isClosed else { throw DeviceLinkError.transportClosed }
        try await task.send(.data(data))
    }

    public func receiveFrame() async throws -> Data {
        guard !isClosed else { throw DeviceLinkError.transportClosed }
        let msg = try await task.receive()
        switch msg {
        case .data(let data): return data
        case .string(let text): return Data(text.utf8)
        @unknown default: throw DeviceLinkError.invalidFrame("unknown websocket message")
        }
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        task.cancel(with: .normalClosure, reason: nil)
    }
}

public final class DirectURLLinkTransport: LinkTransport, @unchecked Sendable {
    public let supportedKinds: Set<LinkRouteKind> = [.tailscaleHTTPS, .directURL]

    public init() {}

    public func dial(_ route: LinkRoute) async throws -> any LinkPipe {
        var raw = route.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("https://") {
            raw = "wss://" + raw.dropFirst("https://".count)
        } else if raw.hasPrefix("http://") {
            raw = "ws://" + raw.dropFirst("http://".count)
        }
        guard var comps = URLComponents(string: raw) else {
            throw DeviceLinkError.invalidInvite("bad endpoint \(route.endpoint)")
        }
        if comps.path.isEmpty || comps.path == "/" {
            comps.path = "/ohm-link/v1"
        }
        guard let url = comps.url else {
            throw DeviceLinkError.invalidInvite("bad URL \(raw)")
        }
        return WebSocketLinkPipe(url: url, routeKind: route.kind)
    }
}

/// Deterministic in-memory bidirectional pipe pair for full end-to-end encrypted tests & wire canaries.
public actor InMemoryLinkPipe: LinkPipe {
    public let routeKind: LinkRouteKind = .bonjourLAN
    private var incoming: [Data] = []
    private var waiters: [CheckedContinuation<Data, Error>] = []
    private weak var peer: InMemoryLinkPipe?
    private var closed = false
    /// Optional wire-tap recorder so security canary tests can inspect EVERY raw ciphertext frame on the wire!
    public private(set) var recordedOutgoingCiphertext: [Data] = []

    private init() {}

    public static func makePair() async -> (client: InMemoryLinkPipe, server: InMemoryLinkPipe) {
        let a = InMemoryLinkPipe()
        let b = InMemoryLinkPipe()
        await a.bind(peer: b)
        await b.bind(peer: a)
        return (a, b)
    }

    private func bind(peer: InMemoryLinkPipe) {
        self.peer = peer
    }

    public func sendFrame(_ data: Data) async throws {
        guard !closed, let peer else { throw DeviceLinkError.transportClosed }
        recordedOutgoingCiphertext.append(data)
        await peer.enqueue(data)
    }

    public func receiveFrame() async throws -> Data {
        if !incoming.isEmpty {
            return incoming.removeFirst()
        }
        guard !closed else { throw DeviceLinkError.transportClosed }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append(cont)
        }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        for waiter in waiters {
            waiter.resume(throwing: DeviceLinkError.transportClosed)
        }
        waiters.removeAll()
        if let peer {
            self.peer = nil
            await peer.close()
        }
    }

    private func enqueue(_ data: Data) {
        if !waiters.isEmpty {
            let w = waiters.removeFirst()
            w.resume(returning: data)
        } else {
            incoming.append(data)
        }
    }
}

private final class ResumeOnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        let c: CheckedContinuation<T, Error>? = lock.withLock {
            let tmp = continuation
            continuation = nil
            return tmp
        }
        c?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        let c: CheckedContinuation<T, Error>? = lock.withLock {
            let tmp = continuation
            continuation = nil
            return tmp
        }
        c?.resume(throwing: error)
    }
}
