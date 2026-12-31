import CryptoKit
import Foundation
import Network
import Security
import Synchronization

/// The viewer's end of one media session (Mac, iPhone, iPad). It takes the host's video off the main actor, over
/// pinned QUIC or, where UDP doesn't get through, over the Device Link connection both ends have already.
public final class MediaClient: @unchecked Sendable {
    // MARK: - Types

    /// Shows a frame, and answers whether it could. One that couldn't be shown has the host send a whole picture.
    public typealias FrameHandler = @Sendable (MediaFrame) -> Bool

    // MARK: - Static Variables

    private static let connectTimeout: DispatchTimeInterval = .milliseconds(2_500)
    /// Well inside `idleTimeout`, so a screen nothing moves on stays connected.
    private static let keepAliveInterval: DispatchTimeInterval = .seconds(4)
    static let idleTimeout = 15_000
    private static let receiveWindow = 8 * 1024 * 1024
    private static let keyFrameRequestInterval: UInt64 = 250_000_000

    // MARK: - Variables

    private let offer: MediaSessionOffer
    private let link: LinkSession?
    private let onFrame: FrameHandler
    private let onReady: @Sendable () -> Void
    private let onDisconnect: @Sendable () -> Void
    private let queue = DispatchQueue(label: "app.ohm.media.client", qos: .userInteractive)
    private let closed = Mutex(false)
    private let lastKeyFrameRequest = Mutex<UInt64>(0)
    /// Everything below belongs to `queue`.
    private var connection: NWConnection?
    private var isReady = false
    private var hasMedia = false
    private var reader = MediaFrameReader()

    private var isClosed: Bool { closed.withLock { $0 } }

    // MARK: - Initializers

    public init(
        host: String?, offer: MediaSessionOffer, link: LinkSession? = nil,
        onFrame: @escaping FrameHandler,
        onReady: @escaping @Sendable () -> Void = {},
        onDisconnect: @escaping @Sendable () -> Void = {}
    ) {
        (self.offer, self.link) = (offer, link)
        (self.onFrame, self.onReady, self.onDisconnect) = (onFrame, onReady, onDisconnect)
        queue.async { [self] in
            guard !isClosed else { return }
            guard offer.version == MediaWire.version, offer.linkID != nil, offer.certSHA256.count == 32 else {
                return disconnect()
            }
            if let host, !host.isEmpty, let port = NWEndpoint.Port(rawValue: offer.port), port.rawValue > 0 {
                connect(to: .hostPort(host: NWEndpoint.Host(host), port: port))
            } else {
                attachToLink()
            }
        }
    }

    deinit { connection?.cancel() }

    // MARK: - Actions - Lifetime

    /// Ends the session here. No frame is handed on once this returns, except one being shown already.
    public func close() {
        if markClosed() { queue.async { [self] in tearDown() } }
    }

    private func disconnect() {
        guard markClosed() else { return }
        onDisconnect()
        queue.async { [self] in tearDown() }
    }

    private func markClosed() -> Bool {
        closed.withLock { closed in
            defer { closed = true }
            return !closed
        }
    }

    private func tearDown() {
        connection?.cancel()
        connection = nil
        guard let link, let id = offer.linkID else { return }
        Task { await link.setMediaHandler(nil, for: id) }
    }

    // MARK: - Actions - QUIC

    private func connect(to endpoint: NWEndpoint) {
        let connection = NWConnection(to: endpoint, using: Self.parameters(pinning: offer.certSHA256, on: queue))
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready: isConnected(over: connection)
            case .waiting, .failed, .cancelled: lost(connection)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.connectTimeout) { [weak self, weak connection] in
            guard let self, let connection, !isReady else { return }
            lost(connection)
        }
    }

    private func isConnected(over connection: NWConnection) {
        guard self.connection === connection, !isReady else { return }
        isReady = true
        connection.send(content: offer.token, completion: .idempotent)
        read(from: connection)
        keepAlive(connection)
        onReady()
    }

    /// A route that never carried video gives way to the Device Link connection. One that did has ended.
    private func lost(_ connection: NWConnection) {
        guard self.connection === connection, !isClosed else { return }
        self.connection = nil
        connection.cancel()
        if hasMedia { disconnect() } else { attachToLink() }
    }

    private func read(from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) {
            [weak self] data, _, isComplete, error in
            guard let self, self.connection === connection, !isClosed else { return }
            if let data {
                guard let frames = reader.take(data) else { return lost(connection) }
                for frame in frames { take(frame) }
            }
            if isComplete || error != nil { return lost(connection) }
            read(from: connection)
        }
    }

    private func keepAlive(_ connection: NWConnection) {
        queue.asyncAfter(deadline: .now() + Self.keepAliveInterval) { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection else { return }
            send(.keepAlive)
            keepAlive(connection)
        }
    }

    private static func parameters(pinning certSHA256: Data, on queue: DispatchQueue) -> NWParameters {
        let options = NWProtocolQUIC.Options(alpn: [MediaWire.alpn])
        options.direction = .bidirectional
        options.idleTimeout = idleTimeout
        options.initialMaxData = receiveWindow
        options.initialMaxStreamDataBidirectionalLocal = receiveWindow
        sec_protocol_options_set_verify_block(
            options.securityProtocolOptions,
            { _, trust, complete in
                let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue())
                let leaf = (chain as? [SecCertificate])?.first
                complete(leaf.map { Data(SHA256.hash(data: SecCertificateCopyData($0) as Data)) } == certSHA256)
            }, queue)
        return NWParameters(quic: options)
    }

    // MARK: - Actions - Device Link

    private func attachToLink() {
        guard let link, let id = offer.linkID else { return disconnect() }
        Task { [weak self, token = offer.token] in
            await link.setMediaHandler({ [weak self] in self?.takeFromLink($0) }, for: id)
            let isAttached = (try? await DeviceLinkClient(session: link).attachMedia(token: token)) != nil
            if isAttached, let self, !isClosed { return onReady() }
            self?.disconnect()
            // It may have closed before it was heard here.
            await link.setMediaHandler(nil, for: id)
        }
    }

    /// Nil once the connection is gone.
    private func takeFromLink(_ bytes: Data?) {
        queue.async { [self] in
            guard !isClosed else { return }
            guard let bytes, let frame = MediaFrame.decode(from: bytes) else { return disconnect() }
            take(frame)
        }
    }

    // MARK: - Actions - Frames

    private func take(_ frame: MediaFrame) {
        guard !isClosed else { return }
        hasMedia = true
        let isShown = onFrame(frame)
        send(
            MediaFeedback(
                ackedSequence: frame.sequence, echoHostTimeNs: frame.captureHostTimeNs,
                requestKeyFrame: !isShown && mayRequestKeyFrame()))
    }

    private func send(_ feedback: MediaFeedback) {
        if let connection {
            connection.send(content: feedback.encode(), completion: .idempotent)
        } else if let link, let id = offer.linkID {
            Task { try? await link.sendMedia(feedback.encode(), for: id) }
        }
    }

    private func mayRequestKeyFrame() -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        return lastKeyFrameRequest.withLock { last in
            guard now - last > Self.keyFrameRequestInterval else { return false }
            last = now
            return true
        }
    }
}
