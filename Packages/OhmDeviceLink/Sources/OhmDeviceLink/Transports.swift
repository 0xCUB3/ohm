import Foundation
import Network
import OhmCore

// MARK: - Modular Plug-and-Play Transports & Discovery

/// Zero-State-0 Bonjour discovery of the devices `identity` may link with.
/// The `NWBrowser` is ONLY allocated when a caller iterates `candidates()` (e.g. while the Pairing Sheet is open)
/// and is cancelled immediately on stream termination so zero idle UDP/Bonjour sockets remain.
public final class BonjourLinkDiscovery: LinkDiscovery, @unchecked Sendable {
    private let identity: DeviceIdentity

    public init(identity: DeviceIdentity) {
        self.identity = identity
    }

    public func candidates() -> AsyncStream<[LinkCandidate]> {
        let ownID = identity.deviceID.uuidString
        return AsyncStream { continuation in
            let queue = DispatchQueue(label: "app.ohm.devicelink.bonjour", qos: .userInitiated)
            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: identity.serviceType, domain: nil), using: params)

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
        let conn = connection
        let q = queue
        let box = ResumeOnceBox<Void>()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                box.install(cont)
                q.asyncAfter(deadline: .now() + timeoutSeconds) {
                    if box.resume(throwing: DeviceLinkError.timeout) {
                        conn.cancel()
                    }
                }
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        _ = box.resume(returning: ())
                    case .failed(let err):
                        _ = box.resume(throwing: err)
                    case .cancelled:
                        _ = box.resume(throwing: DeviceLinkError.transportClosed)
                    default:
                        break
                    }
                }
                conn.start(queue: q)
            }
        } onCancel: {
            if box.resume(throwing: CancellationError()) {
                conn.cancel()
            }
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

/// LAN / Bonjour and Tailscale TCP transport supporting both on-demand dialing and opt-in Mac host listening.
public final class LANLinkTransport: LinkListenerTransport, @unchecked Sendable {
    public static let defaultPort: UInt16 = 48_921

    public let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN, .tailscaleTCP]
    private let queue = DispatchQueue(label: "app.ohm.devicelink.lan", qos: .userInitiated)
    private let lock = NSLock()
    private var activeListener: NWListener?
    private var activeBuffer: BoundedAcceptBuffer?
    private var boundPort: UInt16?
    private var portWaiters: [UUID: CheckedContinuation<UInt16?, Never>] = [:]
    private let identity: DeviceIdentity
    private let preferredPort: UInt16?

    /// Listens on `preferredPort`, or on the default one, which an isolated copy leaves to the person's own Ohm.
    public init(identity: DeviceIdentity, preferredPort: UInt16? = nil) {
        self.identity = identity
        self.preferredPort = preferredPort ?? (identity.isIsolated ? nil : Self.defaultPort)
    }

    public var listeningPort: UInt16? {
        lock.withLock {
            if let boundPort, boundPort > 0 { return boundPort }
            if let raw = activeListener?.port?.rawValue, raw > 0 { return raw }
            return nil
        }
    }

    public func waitUntilListeningPortReady(timeout: Duration = .seconds(2)) async -> UInt16? {
        if let existing = listeningPort { return existing }
        let hasActiveListener = lock.withLock { activeListener != nil }
        guard hasActiveListener else { return nil }
        let waiterID = UUID()
        return await withTaskGroup(of: UInt16?.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { cont in
                        let immediate: UInt16? = self.lock.withLock {
                            if let ready = self.boundPort, ready > 0 {
                                return ready
                            }
                            if let raw = self.activeListener?.port?.rawValue, raw > 0 {
                                return raw
                            }
                            guard self.activeListener != nil, !Task.isCancelled else { return 0 }
                            self.portWaiters[waiterID] = cont
                            return nil
                        }
                        if let immediate {
                            cont.resume(returning: immediate == 0 ? nil : immediate)
                        }
                    }
                } onCancel: {
                    let removed = self.lock.withLock { self.portWaiters.removeValue(forKey: waiterID) }
                    removed?.resume(returning: nil)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result ?? self.listeningPort
        }
    }

    public func dial(_ route: LinkRoute) async throws -> any LinkPipe {
        let params = NWParameters.tcp
        params.includePeerToPeer = route.kind == .bonjourLAN
        let endpoint: NWEndpoint
        if route.kind == .bonjourLAN, let serviceName = route.serviceName, !serviceName.isEmpty {
            endpoint = .service(
                name: serviceName, type: identity.serviceType, domain: "local.", interface: nil)
        } else {
            let port = NWEndpoint.Port(integerLiteral: UInt16(clamping: route.port ?? Int(Self.defaultPort)))
            endpoint = .hostPort(host: NWEndpoint.Host(route.endpoint), port: port)
        }
        let conn = NWConnection(to: endpoint, using: params)
        let pipe = NWConnectionPipe(connection: conn, routeKind: route.kind, queue: queue)
        do {
            try await pipe.waitUntilReady()
            return pipe
        } catch {
            await pipe.close()
            throw error
        }
    }

    public func listen(serviceName: String, deviceKind: DeviceKind, fingerprintPrefix: String) -> AsyncThrowingStream<
        any LinkPipe, Error
    > {
        let ownID = identity.deviceID.uuidString
        let buffer = BoundedAcceptBuffer(capacity: 32)
        let pendingAccepts = PendingAcceptCounter(limit: 32)
        let stream = AsyncThrowingStream<any LinkPipe, Error> {
            try await withTaskCancellationHandler {
                try await buffer.next()
            } onCancel: {
                self.stopListeningSync(matching: buffer)
                Task { await buffer.finish(throwing: nil) }
            }
        }
        startListener(
            port: preferredPort,
            allowEphemeralFallback: preferredPort != nil,
            ownID: ownID,
            serviceName: serviceName,
            deviceKind: deviceKind,
            fingerprintPrefix: fingerprintPrefix,
            buffer: buffer,
            pendingAccepts: pendingAccepts
        )
        return stream
    }

    private func startListener(
        port: UInt16?,
        allowEphemeralFallback: Bool,
        ownID: String,
        serviceName: String,
        deviceKind: DeviceKind,
        fingerprintPrefix: String,
        buffer: BoundedAcceptBuffer,
        pendingAccepts: PendingAcceptCounter
    ) {
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let listener: NWListener
            if let port, port > 0, let nwPort = NWEndpoint.Port(rawValue: port) {
                listener = try NWListener(using: params, on: nwPort)
            } else {
                listener = try NWListener(using: params)
            }
            var txt = NWTXTRecord()
            txt["id"] = ownID
            txt["kind"] = deviceKind.rawValue
            txt["fp"] = fingerprintPrefix
            listener.service = NWListener.Service(
                name: serviceName, type: identity.serviceType, txtRecord: txt)
            listener.newConnectionHandler = { [queue] conn in
                guard pendingAccepts.tryAcquire() else {
                    conn.cancel()
                    return
                }
                let pipe = NWConnectionPipe(connection: conn, routeKind: .bonjourLAN, queue: queue)
                Task {
                    defer { pendingAccepts.release() }
                    if (try? await pipe.waitUntilReady(timeoutSeconds: 4.0)) != nil {
                        await buffer.enqueue(pipe)
                    } else {
                        await pipe.close()
                    }
                }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                switch state {
                case .ready:
                    let actualPort = listener.port?.rawValue
                    let waiters = self.lock.withLock { () -> [CheckedContinuation<UInt16?, Never>] in
                        guard self.activeListener === listener, self.activeBuffer === buffer else { return [] }
                        if let actualPort, actualPort > 0 {
                            self.boundPort = actualPort
                        }
                        let pending = Array(self.portWaiters.values)
                        self.portWaiters.removeAll()
                        return pending
                    }
                    let resolved = (actualPort ?? 0) > 0 ? actualPort : nil
                    for waiter in waiters {
                        waiter.resume(returning: resolved)
                    }
                case .failed(let err):
                    let isCurrent = self.lock.withLock {
                        self.activeListener === listener && self.activeBuffer === buffer
                    }
                    guard isCurrent else { return }
                    if allowEphemeralFallback {
                        // Preferred port (e.g. 48921) is busy; fall back to an OS-assigned port.
                        listener.cancel()
                        self.startListener(
                            port: nil,
                            allowEphemeralFallback: false,
                            ownID: ownID,
                            serviceName: serviceName,
                            deviceKind: deviceKind,
                            fingerprintPrefix: fingerprintPrefix,
                            buffer: buffer,
                            pendingAccepts: pendingAccepts
                        )
                        return
                    }
                    self.resolvePortWaiters(with: nil)
                    Task { await buffer.finish(throwing: err) }
                case .cancelled:
                    let isCurrent = self.lock.withLock {
                        self.activeListener === listener && self.activeBuffer === buffer
                    }
                    if isCurrent {
                        self.resolvePortWaiters(with: nil)
                    }
                default:
                    break
                }
            }
            let previousBuffer = lock.withLock { () -> BoundedAcceptBuffer? in
                activeListener?.cancel()
                activeListener = listener
                boundPort = nil
                let prev = activeBuffer
                activeBuffer = buffer
                return prev === buffer ? nil : prev
            }
            if let previousBuffer {
                Task { await previousBuffer.finish(throwing: nil) }
            }
            listener.start(queue: queue)
        } catch {
            if allowEphemeralFallback {
                startListener(
                    port: nil,
                    allowEphemeralFallback: false,
                    ownID: ownID,
                    serviceName: serviceName,
                    deviceKind: deviceKind,
                    fingerprintPrefix: fingerprintPrefix,
                    buffer: buffer,
                    pendingAccepts: pendingAccepts
                )
                return
            }
            resolvePortWaiters(with: nil)
            Task { await buffer.finish(throwing: error) }
        }
    }

    public func stopListening() async {
        let buffer = stopListeningSync(matching: nil)
        if let buffer {
            await buffer.finish(throwing: nil)
        }
    }

    private func resolvePortWaiters(with port: UInt16?) {
        let waiters = lock.withLock { () -> [CheckedContinuation<UInt16?, Never>] in
            let pending = Array(portWaiters.values)
            portWaiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume(returning: port)
        }
    }

    @discardableResult
    private func stopListeningSync(matching targetBuffer: BoundedAcceptBuffer?) -> BoundedAcceptBuffer? {
        let (buffer, waiters) = lock.withLock {
            () -> (BoundedAcceptBuffer?, [CheckedContinuation<UInt16?, Never>]) in
            if let targetBuffer, activeBuffer !== targetBuffer {
                return (nil, [])
            }
            activeListener?.cancel()
            activeListener = nil
            boundPort = nil
            let buffer = activeBuffer
            activeBuffer = nil
            let pending = Array(portWaiters.values)
            portWaiters.removeAll()
            return (buffer, pending)
        }
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
        return buffer
    }
}

/// WebSocket-over-HTTPS transport for Tailscale Serve (`https://*.ts.net`) and direct `wss://` relay endpoints.
/// Because `SecureChannel` runs its own Noise-style P-256 + X25519 + ChaChaPoly session ABOVE this pipe,
/// Tailscale Serve TLS termination or proxies cannot read or forge Ohm frames.
public actor WebSocketLinkPipe: LinkPipe {
    public let routeKind: LinkRouteKind
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private var isClosed = false

    public init(url: URL, routeKind: LinkRouteKind) {
        self.routeKind = routeKind
        let session = URLSession(configuration: .ephemeral)
        self.session = session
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
        session.invalidateAndCancel()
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
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Data, Error>)] = []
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
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                guard !closed else {
                    cont.resume(throwing: DeviceLinkError.transportClosed)
                    return
                }
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                if !incoming.isEmpty {
                    cont.resume(returning: incoming.removeFirst())
                    return
                }
                waiters.append((id: waiterID, continuation: cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(throwing: DeviceLinkError.transportClosed)
        }
        if let peer {
            self.peer = nil
            await peer.close()
        }
    }

    private func enqueue(_ data: Data) {
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.continuation.resume(returning: data)
        } else {
            incoming.append(data)
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}

private final class PendingAcceptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var active = 0

    init(limit: Int) {
        self.limit = limit
    }

    func tryAcquire() -> Bool {
        lock.withLock {
            guard active < limit else { return false }
            active += 1
            return true
        }
    }

    func release() {
        lock.withLock {
            active = max(0, active - 1)
        }
    }
}

actor BoundedAcceptBuffer {
    private let capacity: Int
    private var queued: [any LinkPipe] = []
    private var waiter: CheckedContinuation<(any LinkPipe)?, Error>?
    private var finished = false
    private var terminalError: Error?

    init(capacity: Int) {
        self.capacity = capacity
    }

    func enqueue(_ pipe: any LinkPipe) async {
        guard !finished else {
            await pipe.close()
            return
        }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: pipe)
            return
        }
        let evicted: (any LinkPipe)? = queued.count >= capacity ? queued.removeFirst() : nil
        queued.append(pipe)
        if let evicted {
            await evicted.close()
        }
    }

    func next() async throws -> (any LinkPipe)? {
        if !queued.isEmpty {
            return queued.removeFirst()
        }
        if finished {
            if let terminalError { throw terminalError }
            return nil
        }
        return try await withCheckedThrowingContinuation { cont in
            self.waiter = cont
        }
    }

    func finish(throwing error: Error?) async {
        guard !finished else { return }
        finished = true
        terminalError = error
        let pendingPipes = queued
        queued.removeAll()
        for pipe in pendingPipes {
            await pipe.close()
        }
        if let waiter {
            self.waiter = nil
            if let error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume(returning: nil)
            }
        }
    }
}

final class ResumeOnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pendingResult: Result<T, Error>?
    private var resolved = false

    init() {}

    func install(_ continuation: CheckedContinuation<T, Error>) {
        let immediate: Result<T, Error>? = lock.withLock {
            if let pendingResult {
                self.pendingResult = nil
                return pendingResult
            }
            guard !resolved else { return nil }
            self.continuation = continuation
            return nil
        }
        if let immediate {
            continuation.resume(with: immediate)
        }
    }

    @discardableResult
    func resume(returning value: T) -> Bool {
        resolve(.success(value))
    }

    @discardableResult
    func resume(throwing error: Error) -> Bool {
        resolve(.failure(error))
    }

    private func resolve(_ result: Result<T, Error>) -> Bool {
        let action: (Bool, CheckedContinuation<T, Error>?) = lock.withLock {
            guard !resolved else { return (false, nil) }
            resolved = true
            if let cont = continuation {
                continuation = nil
                return (true, cont)
            }
            pendingResult = result
            return (true, nil)
        }
        action.1?.resume(with: result)
        return action.0
    }
}
