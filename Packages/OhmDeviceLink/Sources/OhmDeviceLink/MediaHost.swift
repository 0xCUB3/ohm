#if os(macOS)
    import Foundation
    import Network
    import Security
    import Synchronization

    /// The port this Mac serves live video on. Each viewing gets a `MediaHostSession` of its own, and nothing one of them
    /// does reaches another.
    public final class MediaHost: @unchecked Sendable {
        // MARK: - Static Variables

        public static let shared = MediaHost()
        private static let authenticationTimeout: DispatchTimeInterval = .seconds(5)

        // MARK: - Variables

        private let queue = DispatchQueue(label: "app.ohm.media.host", qos: .userInteractive)
        private let sessions = Mutex<[MediaHostSession]>([])
        /// Belongs to `queue`.
        private var listener: NWListener?

        // MARK: - Initializers

        private init() {}

        // MARK: - Actions - Sessions

        /// Opens a session only `peer` can attach to, whose handle alone can send into it or end it.
        public func open(
            for peer: PeerContext? = nil, purpose: MediaPurpose, maxFPS: Int, codec: MediaCodec,
            onConnected: @escaping @Sendable () -> Void = {},
            onFeedback: @escaping @Sendable (MediaFeedback) -> Void,
            onClosed: @escaping @Sendable () -> Void = {}
        ) async -> MediaHostSession? {
            guard let identity = MediaHostIdentity.current, let port = await listeningPort(as: identity) else {
                return nil
            }
            var token = Data(count: MediaWire.tokenBytes)
            let status = token.withUnsafeMutableBytes {
                SecRandomCopyBytes(kSecRandomDefault, MediaWire.tokenBytes, $0.baseAddress!)
            }
            guard status == errSecSuccess else { return nil }
            let session = MediaHostSession(
                offer: MediaSessionOffer(
                    port: port, token: token, certSHA256: identity.certSHA256, maxFPS: maxFPS, codec: codec),
                peer: peer, purpose: purpose, onConnected: onConnected, onFeedback: onFeedback,
                onClosed: onClosed,
                onEnded: { [weak self] ended in self?.sessions.withLock { $0.removeAll { $0 === ended } } })
            sessions.withLock { $0.append(session) }
            return session
        }

        /// The open session `token` belongs to.
        package func session(for token: Data) -> MediaHostSession? {
            sessions.withLock { $0.first { Self.constantTimeEqual($0.offer.token, token) } }
        }

        // MARK: - Actions - QUIC

        /// Starts listening, or answers the port it listens on already.
        private func listeningPort(as identity: MediaHostIdentity) async -> UInt16? {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    if let port = listener?.port?.rawValue, port > 0 { return continuation.resume(returning: port) }
                    let options = NWProtocolQUIC.Options(alpn: [MediaWire.alpn])
                    options.direction = .bidirectional
                    options.idleTimeout = MediaClient.idleTimeout
                    sec_protocol_options_set_local_identity(options.securityProtocolOptions, identity.identity)
                    guard let listener = try? NWListener(using: NWParameters(quic: options), on: .any) else {
                        return continuation.resume(returning: nil)
                    }
                    let waiting = Mutex<CheckedContinuation<UInt16?, Never>?>(continuation)
                    listener.newConnectionHandler = { [weak self] in self?.authenticate($0) }
                    listener.stateUpdateHandler = { [weak self, weak listener] state in
                        switch state {
                        case .ready: waiting.withLock { $0.take() }?.resume(returning: listener?.port?.rawValue)
                        case .failed, .cancelled:
                            if let self, self.listener === listener { self.listener = nil }
                            waiting.withLock { $0.take() }?.resume(returning: nil)
                        default: break
                        }
                    }
                    self.listener = listener
                    listener.start(queue: queue)
                }
            }
        }

        /// A connection says whose it is before anything else, and gets nothing until it has.
        private func authenticate(_ connection: NWConnection) {
            let channel = QUICMediaChannel(connection)
            connection.stateUpdateHandler = { [weak channel] state in
                switch state {
                case .failed, .cancelled: channel?.ended()
                default: break
                }
            }
            connection.receive(minimumIncompleteLength: MediaWire.tokenBytes, maximumLength: MediaWire.tokenBytes) {
                [weak self] data, _, _, _ in
                guard let data, let session = self?.session(for: data), channel.serve(session) else {
                    return connection.cancel()
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + Self.authenticationTimeout) { [weak channel] in
                if channel?.isServing == false { connection.cancel() }
            }
        }

        private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
        }
    }

    /// The one QUIC stream a viewer opened. Everything here runs on the host's queue.
    private final class QUICMediaChannel: MediaChannel, @unchecked Sendable {
        // MARK: - Variables

        let window = 8
        let maxFrameBytes = Int.max
        private let connection: NWConnection
        private weak var session: MediaHostSession?
        private(set) var isServing = false

        // MARK: - Initializers

        init(_ connection: NWConnection) { self.connection = connection }

        // MARK: - Actions

        func serve(_ session: MediaHostSession) -> Bool {
            guard session.attach(self, replacing: false) else { return false }
            (self.session, isServing) = (session, true)
            readFeedback()
            return true
        }

        func send(_ frame: Data) {
            connection.send(
                content: frame, completion: .contentProcessed { [weak self] error in if error != nil { self?.ended() } }
            )
        }

        func cancel() { connection.cancel() }

        func ended() { session?.channelEnded(self) }

        private func readFeedback() {
            let length = MediaWire.feedbackBytes
            connection.receive(minimumIncompleteLength: length, maximumLength: length) {
                [weak self] data, _, isComplete, error in
                guard let self else { return }
                if let data, let feedback = MediaFeedback.decode(from: data) { session?.take(feedback, from: self) }
                if isComplete || error != nil || data == nil { return ended() }
                readFeedback()
            }
        }
    }
#endif
