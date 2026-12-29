import Foundation
import Network
import OhmCore

// MARK: - Modular Plug-and-Play Transports & Discovery

/// Zero-State-0 Bonjour discovery of the devices `identity` may link with.
/// Allocates `NWBrowser` only while `candidates()` is iterated and cancels it on termination.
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
                list.reserveCapacity(results.count)
                for result in results {
                    guard case .service(let name, _, _, _) = result.endpoint else { continue }
                    var kind: DeviceKind = .macBook
                    var fpPrefix: String?
                    var peerIDString: String?
                    if case .bonjour(let txt) = result.metadata {
                        if let rawKind = txt["kind"], let parsed = DeviceKind(rawValue: rawKind) { kind = parsed }
                        (fpPrefix, peerIDString) = (txt["fp"], txt["id"])
                    }
                    if peerIDString == ownID { continue }
                    let route = LinkRoute(kind: .bonjourLAN, endpoint: name, port: nil, serviceName: name)
                    list.append(
                        LinkCandidate(
                            id: peerIDString ?? name, name: name, kind: kind, route: route,
                            fingerprintPrefix: fpPrefix))
                }
                continuation.yield(
                    list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
            }
            continuation.onTermination = { _ in browser.cancel() }
            browser.start(queue: queue)
        }
    }
}

/// Framed TCP pipe over `Network.NWConnection` (4-byte big-endian length prefix).
public actor NWConnectionPipe: LinkPipe {
    private static let maxFrameBytes = 4 * 1024 * 1024

    public let routeKind: LinkRouteKind
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var isClosed = false

    public nonisolated var remoteHost: String? {
        guard case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint else { return nil }
        return Self.normalizedRemoteHost(host)
    }

    public nonisolated static func normalizedRemoteHost(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let addr): return addr.debugDescription
        case .ipv6(let addr):
            let raw = addr.debugDescription
            let addressPart = raw.split(separator: "%", maxSplits: 1).first.map(String.init) ?? raw
            if let mapped = addressPart.split(separator: ":").last, addressPart.lowercased().hasPrefix("::ffff:") {
                return String(mapped)
            }
            if addr.isLinkLocal {
                if raw.contains("%") { return raw }
                if let iface = addr.interface?.name, !iface.isEmpty { return "\(addressPart)%\(iface)" }
            }
            return addressPart
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }

    public init(connection: NWConnection, routeKind: LinkRouteKind = .bonjourLAN, queue: DispatchQueue) {
        (self.connection, self.routeKind, self.queue) = (connection, routeKind, queue)
    }

    public func waitUntilReady(timeoutSeconds: Double = 5.0) async throws {
        let (conn, q, box) = (connection, queue, ResumeOnceBox<Void>())
        let timeoutTask = Task {
            do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
            if box.resume(throwing: DeviceLinkError.timeout) { conn.cancel() }
        }
        defer { timeoutTask.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                box.install(cont)
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        timeoutTask.cancel()
                        _ = box.resume(returning: ())
                    case .failed(let err):
                        timeoutTask.cancel()
                        _ = box.resume(throwing: err)
                    case .cancelled:
                        timeoutTask.cancel()
                        _ = box.resume(throwing: DeviceLinkError.transportClosed)
                    default: break
                    }
                }
                conn.start(queue: q)
            }
        } onCancel: {
            timeoutTask.cancel()
            if box.resume(throwing: CancellationError()) { conn.cancel() }
        }
    }

    public func sendFrame(_ data: Data) async throws {
        guard !isClosed else { throw DeviceLinkError.transportClosed }
        guard data.count <= Self.maxFrameBytes else { throw DeviceLinkError.invalidFrame("frame exceeds max size") }
        var length = UInt32(data.count).bigEndian
        var framed = Data(capacity: 4 + data.count)
        withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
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
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data, data.count == count {
                    cont.resume(returning: data)
                } else {
                    cont.resume(throwing: DeviceLinkError.transportClosed)
                }
            }
        }
    }
}

/// LAN / Bonjour and Tailscale TCP transport supporting on-demand dialing and opt-in Mac host listening.
public final class LANLinkTransport: LinkListenerTransport, @unchecked Sendable {
    private struct ListenerSpec {
        let ownID: String
        let serviceName: String
        let deviceKind: DeviceKind
        let fingerprintPrefix: String
        let buffer: BoundedAcceptBuffer
        let pendingAccepts: PendingAcceptCounter
    }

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

    public var listeningPort: UInt16? { lock.withLock { currentListeningPortLocked() } }

    public func waitUntilListeningPortReady(timeout: Duration = .seconds(2)) async -> UInt16? {
        if let existing = listeningPort { return existing }
        guard lock.withLock({ activeListener != nil }) else { return nil }
        let waiterID = UUID()
        return await withTaskGroup(of: UInt16?.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { cont in
                        let immediate: UInt16? = self.lock.withLock {
                            if let ready = self.currentListeningPortLocked() { return ready }
                            guard self.activeListener != nil, !Task.isCancelled else { return 0 }
                            self.portWaiters[waiterID] = cont
                            return nil
                        }
                        if let immediate { cont.resume(returning: immediate == 0 ? nil : immediate) }
                    }
                } onCancel: {
                    self.lock.withLock { self.portWaiters.removeValue(forKey: waiterID) }?.resume(returning: nil)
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
            endpoint = .service(name: serviceName, type: identity.serviceType, domain: "local.", interface: nil)
        } else {
            let port = NWEndpoint.Port(integerLiteral: UInt16(clamping: route.port ?? Int(Self.defaultPort)))
            endpoint = .hostPort(host: NWEndpoint.Host(route.endpoint), port: port)
        }
        let pipe = NWConnectionPipe(
            connection: NWConnection(to: endpoint, using: params), routeKind: route.kind, queue: queue)
        do {
            try await pipe.waitUntilReady(timeoutSeconds: 6.0)
            return pipe
        } catch {
            await pipe.close()
            throw error
        }
    }

    public func listen(serviceName: String, deviceKind: DeviceKind, fingerprintPrefix: String) -> AsyncThrowingStream<
        any LinkPipe, Error
    > {
        let buffer = BoundedAcceptBuffer(capacity: 32)
        let spec = ListenerSpec(
            ownID: identity.deviceID.uuidString, serviceName: serviceName, deviceKind: deviceKind,
            fingerprintPrefix: fingerprintPrefix, buffer: buffer, pendingAccepts: PendingAcceptCounter(limit: 32))
        let stream = AsyncThrowingStream<any LinkPipe, Error> {
            try await withTaskCancellationHandler {
                try await buffer.next()
            } onCancel: {
                self.stopListeningSync(matching: buffer)
                Task { await buffer.finish(throwing: nil) }
            }
        }
        startListener(port: preferredPort, allowEphemeralFallback: preferredPort != nil, spec: spec)
        return stream
    }

    private func startListener(port: UInt16?, allowEphemeralFallback: Bool, spec: ListenerSpec) {
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let listener =
                if let port, port > 0, let nwPort = NWEndpoint.Port(rawValue: port) {
                    try NWListener(using: params, on: nwPort)
                } else {
                    try NWListener(using: params)
                }
            var txt = NWTXTRecord()
            txt["id"] = spec.ownID
            txt["kind"] = spec.deviceKind.rawValue
            txt["fp"] = spec.fingerprintPrefix
            listener.service = NWListener.Service(name: spec.serviceName, type: identity.serviceType, txtRecord: txt)
            listener.newConnectionHandler = { [queue] conn in
                guard spec.pendingAccepts.tryAcquire() else {
                    conn.cancel()
                    return
                }
                let pipe = NWConnectionPipe(connection: conn, routeKind: .bonjourLAN, queue: queue)
                Task {
                    defer { spec.pendingAccepts.release() }
                    if (try? await pipe.waitUntilReady(timeoutSeconds: 4.0)) != nil {
                        await spec.buffer.enqueue(pipe)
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
                        guard self.activeListener === listener, self.activeBuffer === spec.buffer else { return [] }
                        if let actualPort, actualPort > 0 { self.boundPort = actualPort }
                        return self.drainPortWaitersLocked()
                    }
                    let resolved = (actualPort ?? 0) > 0 ? actualPort : nil
                    for waiter in waiters { waiter.resume(returning: resolved) }
                case .failed(let err):
                    guard self.lock.withLock({ self.activeListener === listener && self.activeBuffer === spec.buffer })
                    else { return }
                    if allowEphemeralFallback {
                        listener.cancel()
                        self.startListener(port: nil, allowEphemeralFallback: false, spec: spec)
                        return
                    }
                    self.resolvePortWaiters(with: nil)
                    Task { await spec.buffer.finish(throwing: err) }
                case .cancelled:
                    if self.lock.withLock({ self.activeListener === listener && self.activeBuffer === spec.buffer }) {
                        self.resolvePortWaiters(with: nil)
                    }
                default: break
                }
            }
            let previousBuffer = lock.withLock { () -> BoundedAcceptBuffer? in
                activeListener?.cancel()
                activeListener = listener
                boundPort = nil
                let prev = activeBuffer
                activeBuffer = spec.buffer
                return prev === spec.buffer ? nil : prev
            }
            if let previousBuffer { Task { await previousBuffer.finish(throwing: nil) } }
            listener.start(queue: queue)
        } catch {
            if allowEphemeralFallback {
                startListener(port: nil, allowEphemeralFallback: false, spec: spec)
                return
            }
            resolvePortWaiters(with: nil)
            Task { await spec.buffer.finish(throwing: error) }
        }
    }

    public func stopListening() async {
        if let buffer = stopListeningSync(matching: nil) { await buffer.finish(throwing: nil) }
    }

    private func currentListeningPortLocked() -> UInt16? {
        if let boundPort, boundPort > 0 { return boundPort }
        if let raw = activeListener?.port?.rawValue, raw > 0 { return raw }
        return nil
    }

    private func drainPortWaitersLocked() -> [CheckedContinuation<UInt16?, Never>] {
        let pending = Array(portWaiters.values)
        portWaiters.removeAll()
        return pending
    }

    private func resolvePortWaiters(with port: UInt16?) {
        for waiter in lock.withLock({ drainPortWaitersLocked() }) { waiter.resume(returning: port) }
    }

    @discardableResult
    private func stopListeningSync(matching targetBuffer: BoundedAcceptBuffer?) -> BoundedAcceptBuffer? {
        let (buffer, waiters) = lock.withLock {
            () -> (BoundedAcceptBuffer?, [CheckedContinuation<UInt16?, Never>]) in
            if let targetBuffer, activeBuffer !== targetBuffer { return (nil, []) }
            activeListener?.cancel()
            activeListener = nil
            boundPort = nil
            let buffer = activeBuffer
            activeBuffer = nil
            return (buffer, drainPortWaitersLocked())
        }
        for waiter in waiters { waiter.resume(returning: nil) }
        return buffer
    }
}

/// WebSocket-over-HTTPS transport for Tailscale Serve and direct `wss://` endpoints.
/// `SecureChannel` runs its own E2EE session above this pipe so TLS terminators cannot read frames.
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
        switch try await task.receive() {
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
        if comps.path.isEmpty || comps.path == "/" { comps.path = "/ohm-link/v1" }
        guard let url = comps.url else { throw DeviceLinkError.invalidInvite("bad URL \(raw)") }
        return WebSocketLinkPipe(url: url, routeKind: route.kind)
    }
}

/// Deterministic in-memory bidirectional pipe pair for end-to-end encrypted tests & wire canaries.
public actor InMemoryLinkPipe: LinkPipe {
    public let routeKind: LinkRouteKind = .bonjourLAN
    private var incoming: [Data] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Data, Error>)] = []
    private weak var peer: InMemoryLinkPipe?
    private var closed = false
    /// Records every raw outgoing frame for security canary assertions.
    public private(set) var recordedOutgoingCiphertext: [Data] = []

    private init() {}

    public static func makePair() async -> (client: InMemoryLinkPipe, server: InMemoryLinkPipe) {
        let (a, b) = (InMemoryLinkPipe(), InMemoryLinkPipe())
        await a.bind(peer: b)
        await b.bind(peer: a)
        return (a, b)
    }

    private func bind(peer: InMemoryLinkPipe) { self.peer = peer }

    public func sendFrame(_ data: Data) async throws {
        guard !closed, let peer else { throw DeviceLinkError.transportClosed }
        recordedOutgoingCiphertext.append(data)
        await peer.enqueue(data)
    }

    public func receiveFrame() async throws -> Data {
        if !incoming.isEmpty { return incoming.removeFirst() }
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
        for waiter in pending { waiter.continuation.resume(throwing: DeviceLinkError.transportClosed) }
        if let peer {
            self.peer = nil
            await peer.close()
        }
    }

    private func enqueue(_ data: Data) {
        if !waiters.isEmpty {
            waiters.removeFirst().continuation.resume(returning: data)
        } else {
            incoming.append(data)
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

private final class PendingAcceptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var active = 0

    init(limit: Int) { self.limit = limit }

    func tryAcquire() -> Bool {
        lock.withLock {
            guard active < limit else { return false }
            active += 1
            return true
        }
    }

    func release() { lock.withLock { active = max(0, active - 1) } }
}

actor BoundedAcceptBuffer {
    private let capacity: Int
    private var queued: [any LinkPipe] = []
    private var waiter: CheckedContinuation<(any LinkPipe)?, Error>?
    private var finished = false
    private var terminalError: Error?

    init(capacity: Int) { self.capacity = capacity }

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
        if let evicted { await evicted.close() }
    }

    func next() async throws -> (any LinkPipe)? {
        if !queued.isEmpty { return queued.removeFirst() }
        if finished {
            if let terminalError { throw terminalError }
            return nil
        }
        return try await withCheckedThrowingContinuation { self.waiter = $0 }
    }

    func finish(throwing error: Error?) async {
        guard !finished else { return }
        (finished, terminalError) = (true, error)
        let pendingPipes = queued
        queued.removeAll()
        for pipe in pendingPipes { await pipe.close() }
        if let waiter {
            self.waiter = nil
            if let error { waiter.resume(throwing: error) } else { waiter.resume(returning: nil) }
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
        if let immediate { continuation.resume(with: immediate) }
    }

    @discardableResult
    func resume(returning value: T) -> Bool { resolve(.success(value)) }

    @discardableResult
    func resume(throwing error: Error) -> Bool { resolve(.failure(error)) }

    private func resolve(_ result: Result<T, Error>) -> Bool {
        let (didResolve, cont): (Bool, CheckedContinuation<T, Error>?) = lock.withLock {
            guard !resolved else { return (false, nil) }
            resolved = true
            if let cont = continuation {
                continuation = nil
                return (true, cont)
            }
            pendingResult = result
            return (true, nil)
        }
        cont?.resume(with: result)
        return didResolve
    }
}
