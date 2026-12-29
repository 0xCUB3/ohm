import CryptoKit
import Foundation
import Network
import Security
import Synchronization

// MARK: - Binary Media Wire & Negotiation

public enum MediaCodec: String, Codable, Sendable, Equatable {
    case h264
    case hevc
}

/// Ephemeral QUIC media endpoint offered inside an authenticated E2EE `LinkSession` open response.
public struct MediaSessionOffer: Codable, Sendable, Equatable {
    public let version: Int
    public let port: UInt16
    public let token: Data
    public let certSHA256: Data
    public let maxFPS: Int
    public let codec: MediaCodec

    public init(
        version: Int = MediaWire.version, port: UInt16, token: Data, certSHA256: Data,
        maxFPS: Int = 60, codec: MediaCodec = .h264
    ) {
        (self.version, self.port, self.token, self.certSHA256, self.maxFPS, self.codec) = (
            version, port, token, certSHA256, maxFPS, codec
        )
    }
}

public enum MediaWire {
    public static let version = 2
    public static let alpn = "ohm-media/2"
    public static let frameHeaderBytes = 28
    public static let feedbackBytes = 16
    public static let tokenBytes = 16
    public static let maxFrameBytes = 4 * 1024 * 1024
    public static let maxParamSetBytes = 8 * 1024
}

/// One encoded video frame in compact binary form (no JSON, plist or base64).
public struct MediaFrame: Sendable, Equatable {
    // MARK: - Static Variables

    private static let magic: UInt8 = 0x02
    private static let flagKeyFrame: UInt8 = 1 << 0
    private static let flagHEVC: UInt8 = 1 << 1
    private static let flagTextInputFocused: UInt8 = 1 << 2
    private static let flagHasParamSets: UInt8 = 1 << 3

    // MARK: - Variables

    public let codec: MediaCodec
    public let isKeyFrame: Bool
    public let textInputFocused: Bool
    public let width: Int
    public let height: Int
    public let geometryGeneration: UInt32
    public let sequence: UInt32
    public let captureHostTimeNs: UInt64
    /// Out-of-band parameter sets: `[SPS, PPS]` for H.264, `[VPS, SPS, PPS]` for HEVC.
    public let parameterSets: [Data]
    /// Raw 4-byte length-prefixed AVCC/HVCC NAL payload.
    public let payload: Data

    // MARK: - Initializers

    public init(
        codec: MediaCodec, isKeyFrame: Bool, textInputFocused: Bool = false, width: Int, height: Int,
        geometryGeneration: UInt32, sequence: UInt32, captureHostTimeNs: UInt64,
        parameterSets: [Data] = [], payload: Data
    ) {
        self.codec = codec
        self.isKeyFrame = isKeyFrame
        self.textInputFocused = textInputFocused
        self.width = width
        self.height = height
        self.geometryGeneration = geometryGeneration
        self.sequence = sequence
        self.captureHostTimeNs = captureHostTimeNs
        self.parameterSets = parameterSets
        self.payload = payload
    }

    // MARK: - Actions - Wire Codec

    public func encode() -> Data? {
        guard (1...8192).contains(width), (1...8192).contains(height),
            sequence > 0, geometryGeneration > 0,
            !payload.isEmpty, payload.count <= MediaWire.maxFrameBytes
        else { return nil }
        var packedParams = Data()
        if !parameterSets.isEmpty {
            guard parameterSets.count <= 8 else { return nil }
            packedParams.append(UInt8(parameterSets.count))
            for ps in parameterSets {
                guard ps.count <= Int(UInt16.max) else { return nil }
                var len = UInt16(ps.count).bigEndian
                withUnsafeBytes(of: &len) { packedParams.append(contentsOf: $0) }
                packedParams.append(ps)
            }
            guard packedParams.count <= MediaWire.maxParamSetBytes else { return nil }
        }
        var flags: UInt8 = 0
        if isKeyFrame { flags |= Self.flagKeyFrame }
        if codec == .hevc { flags |= Self.flagHEVC }
        if textInputFocused { flags |= Self.flagTextInputFocused }
        if !packedParams.isEmpty { flags |= Self.flagHasParamSets }

        var out = Data(count: MediaWire.frameHeaderBytes + packedParams.count + payload.count)
        out.withUnsafeMutableBytes { raw in
            raw[0] = Self.magic
            raw[1] = flags
            raw.storeBytes(of: UInt16(width).bigEndian, toByteOffset: 2, as: UInt16.self)
            raw.storeBytes(of: UInt16(height).bigEndian, toByteOffset: 4, as: UInt16.self)
            raw.storeBytes(of: geometryGeneration.bigEndian, toByteOffset: 6, as: UInt32.self)
            raw.storeBytes(of: sequence.bigEndian, toByteOffset: 10, as: UInt32.self)
            raw.storeBytes(of: captureHostTimeNs.bigEndian, toByteOffset: 14, as: UInt64.self)
            raw.storeBytes(of: UInt32(payload.count).bigEndian, toByteOffset: 22, as: UInt32.self)
            raw.storeBytes(of: UInt16(packedParams.count).bigEndian, toByteOffset: 26, as: UInt16.self)
        }
        if !packedParams.isEmpty {
            out.replaceSubrange(
                MediaWire.frameHeaderBytes..<(MediaWire.frameHeaderBytes + packedParams.count),
                with: packedParams)
        }
        out.replaceSubrange(
            (MediaWire.frameHeaderBytes + packedParams.count)..<out.count,
            with: payload)
        return out
    }

    public static func decode(from data: Data) -> MediaFrame? {
        guard data.count >= MediaWire.frameHeaderBytes else { return nil }
        let header = data.withUnsafeBytes {
            raw -> (
                magic: UInt8, flags: UInt8, w: Int, h: Int, gen: UInt32, seq: UInt32,
                ts: UInt64, payloadLen: Int, paramLen: Int
            ) in
            (
                raw[0], raw[1],
                Int(UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 2, as: UInt16.self))),
                Int(UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt16.self))),
                UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 6, as: UInt32.self)),
                UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 10, as: UInt32.self)),
                UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: 14, as: UInt64.self)),
                Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 22, as: UInt32.self))),
                Int(UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 26, as: UInt16.self)))
            )
        }
        guard header.magic == magic, (1...8192).contains(header.w), (1...8192).contains(header.h),
            header.seq > 0, header.gen > 0,
            header.payloadLen > 0, header.payloadLen <= MediaWire.maxFrameBytes,
            header.paramLen <= MediaWire.maxParamSetBytes,
            data.count == MediaWire.frameHeaderBytes + header.paramLen + header.payloadLen
        else { return nil }

        var paramSets: [Data] = []
        let paramStart = data.startIndex + MediaWire.frameHeaderBytes
        let paramEnd = paramStart + header.paramLen
        if header.flags & flagHasParamSets != 0 && header.paramLen > 0 {
            let count = Int(data[paramStart])
            guard count >= 1, count <= 8 else { return nil }
            var cursor = paramStart + 1
            paramSets.reserveCapacity(count)
            for _ in 0..<count {
                guard cursor + 2 <= paramEnd else { return nil }
                let len = Int(data[cursor]) << 8 | Int(data[cursor + 1])
                cursor += 2
                guard len > 0, cursor + len <= paramEnd else { return nil }
                paramSets.append(data.subdata(in: cursor..<(cursor + len)))
                cursor += len
            }
            guard cursor == paramEnd else { return nil }
        }
        let payload = data.subdata(in: paramEnd..<data.endIndex)
        return MediaFrame(
            codec: (header.flags & flagHEVC != 0) ? .hevc : .h264,
            isKeyFrame: header.flags & flagKeyFrame != 0,
            textInputFocused: header.flags & flagTextInputFocused != 0,
            width: header.w, height: header.h,
            geometryGeneration: header.gen, sequence: header.seq,
            captureHostTimeNs: header.ts, parameterSets: paramSets, payload: payload)
    }

    public static func expectedTotalLength(fromHeader data: Data) -> Int? {
        guard data.count >= MediaWire.frameHeaderBytes else { return nil }
        return data.withUnsafeBytes { raw in
            guard raw[0] == magic else { return nil }
            let payloadLen = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 22, as: UInt32.self)))
            let paramLen = Int(UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 26, as: UInt16.self)))
            guard payloadLen > 0, payloadLen <= MediaWire.maxFrameBytes, paramLen <= MediaWire.maxParamSetBytes else {
                return nil
            }
            return MediaWire.frameHeaderBytes + paramLen + payloadLen
        }
    }
}

/// Immediate reverse feedback packet from viewer to host (no delayed ack sleep).
public struct MediaFeedback: Sendable, Equatable {
    // MARK: - Static Variables

    private static let flagRequestKeyFrame: UInt8 = 1 << 0

    // MARK: - Variables

    public let ackedSequence: UInt32
    public let echoHostTimeNs: UInt64
    public let dropCount: UInt16
    public let requestKeyFrame: Bool

    // MARK: - Initializers

    public init(ackedSequence: UInt32, echoHostTimeNs: UInt64, dropCount: UInt16 = 0, requestKeyFrame: Bool = false) {
        self.ackedSequence = ackedSequence
        self.echoHostTimeNs = echoHostTimeNs
        self.dropCount = dropCount
        self.requestKeyFrame = requestKeyFrame
    }

    // MARK: - Actions

    public func encode() -> Data {
        var out = Data(count: MediaWire.feedbackBytes)
        out.withUnsafeMutableBytes { raw in
            raw[0] = 1
            raw[1] = requestKeyFrame ? Self.flagRequestKeyFrame : 0
            raw.storeBytes(of: ackedSequence.bigEndian, toByteOffset: 2, as: UInt32.self)
            raw.storeBytes(of: echoHostTimeNs.bigEndian, toByteOffset: 6, as: UInt64.self)
            raw.storeBytes(of: dropCount.bigEndian, toByteOffset: 14, as: UInt16.self)
        }
        return out
    }

    public static func decode(from data: Data) -> MediaFeedback? {
        guard data.count == MediaWire.feedbackBytes else { return nil }
        return data.withUnsafeBytes { raw in
            guard raw[0] == 1 else { return nil }
            return MediaFeedback(
                ackedSequence: UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 2, as: UInt32.self)),
                echoHostTimeNs: UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: 6, as: UInt64.self)),
                dropCount: UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 14, as: UInt16.self)),
                requestKeyFrame: raw[1] & flagRequestKeyFrame != 0)
        }
    }
}

// MARK: - Adaptive Rate Controller

/// Lightweight AIMD rate controller driven by real RTT, drops and send congestion.
public struct MediaRateController: Sendable {
    // MARK: - Static Variables

    public static let minBitrate = 1_500_000
    public static let maxBitrate = 45_000_000

    // MARK: - Variables

    public private(set) var targetBitrate: Int
    public private(set) var smoothedRTTMs: Double = 0
    public private(set) var scaleFactor: Double = 1.0
    private var cleanFrames = 0

    // MARK: - Initializers

    public init(width: Int, height: Int, fps: Int) {
        let pixels = max(1, width * height)
        let baseline = min(Self.maxBitrate, max(6_000_000, pixels * max(30, fps) / 10))
        targetBitrate = baseline
    }

    // MARK: - Actions

    public mutating func recordFeedback(_ feedback: MediaFeedback, nowNs: UInt64) -> (
        bitrateChanged: Bool, keyFrame: Bool
    ) {
        if feedback.echoHostTimeNs > 0, nowNs > feedback.echoHostTimeNs {
            let sampleMs = Double(nowNs - feedback.echoHostTimeNs) / 1_000_000.0
            if sampleMs < 2_000 {
                smoothedRTTMs = smoothedRTTMs == 0 ? sampleMs : (smoothedRTTMs * 0.8 + sampleMs * 0.2)
            }
        }
        let previous = targetBitrate
        if feedback.dropCount > 0 || smoothedRTTMs > 110 {
            targetBitrate = max(Self.minBitrate, targetBitrate * 3 / 4)
            cleanFrames = 0
            scaleFactor = targetBitrate < 3_000_000 ? 0.65 : targetBitrate < 6_000_000 ? 0.8 : 1.0
        } else {
            cleanFrames += 1
            if cleanFrames >= 30 {
                targetBitrate = min(Self.maxBitrate, targetBitrate + max(500_000, targetBitrate / 10))
                cleanFrames = 0
                scaleFactor = targetBitrate < 3_000_000 ? 0.65 : targetBitrate < 6_000_000 ? 0.8 : 1.0
            }
        }
        return (targetBitrate != previous, feedback.requestKeyFrame)
    }

    public mutating func recordSendDrop() -> Bool {
        let previous = targetBitrate
        targetBitrate = max(Self.minBitrate, targetBitrate * 4 / 5)
        cleanFrames = 0
        return targetBitrate != previous
    }
}

// MARK: - Receiver Reorder Gate

/// Keeps H.264/HEVC dependency chains intact across independent per-frame QUIC streams.
/// Delivers in-order frames immediately, drops stale ones, and requests a keyframe on any gap.
public struct MediaReorderGate: Sendable {
    // MARK: - Static Variables

    private static let maxBuffered = 4

    // MARK: - Variables

    private var lastGeneration: UInt32 = 0
    private var lastSequence: UInt32 = 0
    private var waitingForKeyFrame = true
    private var buffered: [UInt32: MediaFrame] = [:]

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    public mutating func reset() {
        lastGeneration = 0
        lastSequence = 0
        waitingForKeyFrame = true
        buffered.removeAll(keepingCapacity: true)
    }

    public mutating func ingest(_ frame: MediaFrame) -> (ready: [MediaFrame], requestKeyFrame: Bool) {
        if frame.geometryGeneration < lastGeneration { return ([], false) }
        if frame.geometryGeneration > lastGeneration {
            lastGeneration = frame.geometryGeneration
            lastSequence = 0
            waitingForKeyFrame = true
            buffered.removeAll(keepingCapacity: true)
        }
        if frame.isKeyFrame {
            if frame.sequence < lastSequence { return ([], false) }
            lastSequence = frame.sequence
            waitingForKeyFrame = false
            buffered.removeAll(keepingCapacity: true)
            return ([frame] + drainContiguous(), false)
        }
        if waitingForKeyFrame { return ([], true) }
        if frame.sequence <= lastSequence { return ([], false) }
        if frame.sequence == lastSequence + 1 {
            lastSequence = frame.sequence
            return ([frame] + drainContiguous(), false)
        }
        buffered[frame.sequence] = frame
        if buffered.count > Self.maxBuffered {
            buffered.removeAll(keepingCapacity: true)
            waitingForKeyFrame = true
        }
        return ([], true)
    }

    private mutating func drainContiguous() -> [MediaFrame] {
        var ready: [MediaFrame] = []
        while let next = buffered.removeValue(forKey: lastSequence + 1) {
            lastSequence = next.sequence
            ready.append(next)
        }
        return ready
    }
}

// MARK: - Viewer QUIC Media Client (Mac, iPhone, iPad)

/// Connects directly to the host's pinned QUIC media listener off the main actor.
public final class MediaQUICClient: @unchecked Sendable {
    // MARK: - Variables

    private let queue = DispatchQueue(label: "app.ohm.media.quic.client", qos: .userInteractive)
    private let state = Mutex((closed: false, controlReady: false, lastPLI: UInt64(0), reorder: MediaReorderGate()))
    private let onFrame: @Sendable (MediaFrame) -> Void
    private let onReady: @Sendable () -> Void
    private let onDisconnect: @Sendable () -> Void
    private var group: NWConnectionGroup?
    private var control: NWConnection?

    // MARK: - Initializers

    public init(
        host: String, offer: MediaSessionOffer,
        onFrame: @escaping @Sendable (MediaFrame) -> Void,
        onReady: @escaping @Sendable () -> Void = {},
        onDisconnect: @escaping @Sendable () -> Void = {}
    ) {
        self.onFrame = onFrame
        self.onReady = onReady
        self.onDisconnect = onDisconnect
        start(host: host, offer: offer)
    }

    deinit { close() }

    // MARK: - Actions

    public func sendFeedback(_ feedback: MediaFeedback) {
        queue.async { [weak self] in
            guard let self, let control = self.control, self.state.withLock({ !$0.closed && $0.controlReady }) else {
                return
            }
            control.send(content: feedback.encode(), completion: .idempotent)
        }
    }

    public func requestKeyFrame() {
        let now = DispatchTime.now().uptimeNanoseconds
        let shouldSend = state.withLock { s -> Bool in
            guard now &- s.lastPLI > 120_000_000 else { return false }
            s.lastPLI = now
            return true
        }
        guard shouldSend else { return }
        sendFeedback(MediaFeedback(ackedSequence: 0, echoHostTimeNs: 0, requestKeyFrame: true))
    }

    public func close() {
        let shouldClose = state.withLock { s -> Bool in
            if s.closed { return false }
            s.closed = true
            s.controlReady = false
            s.reorder.reset()
            return true
        }
        guard shouldClose else { return }
        queue.async { [weak self] in
            self?.control?.cancel()
            self?.control = nil
            self?.group?.cancel()
            self?.group = nil
        }
    }

    private func start(host: String, offer: MediaSessionOffer) {
        guard let port = NWEndpoint.Port(rawValue: offer.port), offer.token.count == MediaWire.tokenBytes,
            offer.certSHA256.count == 32
        else {
            onDisconnect()
            return
        }
        let options = NWProtocolQUIC.Options(alpn: [MediaWire.alpn])
        options.direction = .bidirectional
        options.initialMaxStreamsUnidirectional = 4096
        options.initialMaxStreamDataUnidirectional = 4 * 1024 * 1024
        options.idleTimeout = 15_000
        let expectedHash = offer.certSHA256
        sec_protocol_options_set_verify_block(
            options.securityProtocolOptions,
            { _, trust, complete in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate]
                let matched =
                    chain?.first.map { Data(SHA256.hash(data: SecCertificateCopyData($0) as Data)) == expectedHash }
                    ?? false
                complete(matched)
            }, queue)

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        let params = NWParameters(quic: options)
        let group = NWConnectionGroup(with: NWMultiplexGroup(to: endpoint), using: params)
        self.group = group
        group.newConnectionHandler = { [weak self] stream in
            self?.handleIncomingStream(stream)
        }
        group.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.disconnect()
            }
        }
        group.start(queue: queue)

        let control = NWConnection(to: endpoint, using: params)
        self.control = control
        control.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                control.send(
                    content: offer.token,
                    completion: .contentProcessed { [weak self] error in
                        guard let self else { return }
                        if error != nil { return self.disconnect() }
                        let ok = self.state.withLock { s -> Bool in
                            guard !s.closed else { return false }
                            s.controlReady = true
                            return true
                        }
                        if ok { self.onReady() }
                    })
            case .failed, .cancelled:
                self.disconnect()
            default:
                break
            }
        }
        control.start(queue: queue)
    }

    private func handleIncomingStream(_ stream: NWConnection) {
        let buffer = Mutex(Data())
        let expected = Mutex<Int?>(nil)
        @Sendable func readMore() {
            stream.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
                guard let self, self.state.withLock({ !$0.closed }) else {
                    stream.cancel()
                    return
                }
                let result: (frameData: Data?, abort: Bool) = buffer.withLock { buf in
                    if let data { buf.append(data) }
                    var target = expected.withLock { $0 }
                    if target == nil, buf.count >= MediaWire.frameHeaderBytes {
                        guard let total = MediaFrame.expectedTotalLength(fromHeader: buf) else {
                            return (nil, true)
                        }
                        expected.withLock { $0 = total }
                        buf.reserveCapacity(total)
                        target = total
                    }
                    if let total = target, buf.count >= total {
                        return (buf.count == total ? buf : buf.prefix(total), true)
                    }
                    return (nil, complete || error != nil)
                }
                if let frameData = result.frameData {
                    stream.cancel()
                    if let frame = MediaFrame.decode(from: frameData) {
                        let (ready, needsKey) = self.state.withLock { $0.reorder.ingest(frame) }
                        if needsKey { self.requestKeyFrame() }
                        for item in ready {
                            self.onFrame(item)
                            self.sendFeedback(
                                MediaFeedback(
                                    ackedSequence: item.sequence, echoHostTimeNs: item.captureHostTimeNs,
                                    dropCount: 0, requestKeyFrame: false))
                        }
                    }
                    return
                }
                if result.abort {
                    stream.cancel()
                    return
                }
                readMore()
            }
        }
        readMore()
        stream.start(queue: queue)
    }

    private func disconnect() {
        let notify = state.withLock { s -> Bool in
            guard !s.closed else { return false }
            s.closed = true
            s.controlReady = false
            return true
        }
        if notify { onDisconnect() }
        queue.async { [weak self] in
            self?.control?.cancel()
            self?.control = nil
            self?.group?.cancel()
            self?.group = nil
        }
    }
}

// MARK: - Host QUIC Media Server (macOS)

#if os(macOS)
    /// Single-session, pinned-TLS 1.3 QUIC host sending each video frame on its own unidirectional stream.
    /// Zero main-actor hops, zero JSON/base64, zero 3-credit stall.
    public final class MediaQUICHost: @unchecked Sendable {
        // MARK: - Types

        private struct CachedIdentity: @unchecked Sendable {
            let identity: sec_identity_t
            let certSHA256: Data
        }

        private final class SessionState: Sendable {
            let token: Data
            let onConnected: @Sendable () -> Void
            let onFeedback: @Sendable (MediaFeedback) -> Void
            let onClosed: @Sendable () -> Void
            let flags = Mutex((authorized: true, closed: false, inFlight: 0))

            init(
                token: Data,
                onConnected: @escaping @Sendable () -> Void,
                onFeedback: @escaping @Sendable (MediaFeedback) -> Void,
                onClosed: @escaping @Sendable () -> Void
            ) {
                self.token = token
                self.onConnected = onConnected
                self.onFeedback = onFeedback
                self.onClosed = onClosed
            }
        }

        // MARK: - Static Variables

        public static let shared = MediaQUICHost()
        private static let maxInFlightStreams = 8
        private static let cachedIdentity = Mutex<CachedIdentity?>(nil)

        // MARK: - Variables

        private let queue = DispatchQueue(label: "app.ohm.media.quic.host", qos: .userInteractive)
        private let stateLock = NSLock()
        private var listener: NWListener?
        private var listenerPort: UInt16?
        private var pendingSession: SessionState?
        private var activeSession: SessionState?
        private var activeGroup: NWConnectionGroup?
        private var certSHA256 = Data()

        // MARK: - Initializers

        private init() {}

        // MARK: - Actions

        /// Starts (or reuses) the host's pinned QUIC listener and returns a fresh single-use offer for one session.
        public func openSession(
            maxFPS: Int, codec: MediaCodec,
            onConnected: @escaping @Sendable () -> Void = {},
            onFeedback: @escaping @Sendable (MediaFeedback) -> Void,
            onClosed: @escaping @Sendable () -> Void = {}
        ) async -> MediaSessionOffer? {
            guard let identity = Self.loadOrCreateIdentity() else { return nil }
            let port: UInt16? = await withCheckedContinuation { continuation in
                queue.async { [weak self] in
                    guard let self else { return continuation.resume(returning: nil) }
                    if let existing = self.listenerPort, self.listener != nil {
                        return continuation.resume(returning: existing)
                    }
                    self.certSHA256 = identity.certSHA256
                    let options = NWProtocolQUIC.Options(alpn: [MediaWire.alpn])
                    options.direction = .bidirectional
                    options.initialMaxStreamsUnidirectional = 4096
                    options.initialMaxStreamDataUnidirectional = 4 * 1024 * 1024
                    options.idleTimeout = 15_000
                    sec_protocol_options_set_local_identity(options.securityProtocolOptions, identity.identity)
                    guard let listener = try? NWListener(using: NWParameters(quic: options), on: .any) else {
                        return continuation.resume(returning: nil)
                    }
                    let once = Mutex<CheckedContinuation<UInt16?, Never>?>(continuation)
                    listener.stateUpdateHandler = { [weak self, weak listener] state in
                        guard let self, let listener else { return }
                        switch state {
                        case .ready:
                            let bound = listener.port?.rawValue
                            if let bound, bound > 0 { self.listenerPort = bound }
                            once.withLock { $0.take() }?.resume(returning: bound)
                        case .failed, .cancelled:
                            if self.listener === listener {
                                self.listener = nil
                                self.listenerPort = nil
                            }
                            once.withLock { $0.take() }?.resume(returning: nil)
                        default:
                            break
                        }
                    }
                    listener.newConnectionGroupHandler = { [weak self] group in
                        self?.acceptGroup(group)
                    }
                    self.listener = listener
                    listener.start(queue: self.queue)
                }
            }
            guard let port, port > 0 else { return nil }
            var token = Data(count: MediaWire.tokenBytes)
            _ = token.withUnsafeMutableBytes {
                SecRandomCopyBytes(kSecRandomDefault, MediaWire.tokenBytes, $0.baseAddress!)
            }
            let session = SessionState(
                token: token, onConnected: onConnected, onFeedback: onFeedback, onClosed: onClosed)
            stateLock.withLock {
                if let old = activeSession {
                    old.flags.withLock {
                        $0.authorized = false
                        $0.closed = true
                    }
                }
                activeGroup?.cancel()
                activeGroup = nil
                activeSession = nil
                pendingSession = session
            }
            return MediaSessionOffer(
                port: port, token: token, certSHA256: identity.certSHA256, maxFPS: maxFPS, codec: codec)
        }

        public var isConnected: Bool {
            stateLock.withLock { activeSession != nil && activeGroup != nil }
        }

        public var hasSendCapacity: Bool {
            stateLock.withLock { () -> SessionState? in activeSession }.map {
                $0.flags.withLock { $0.authorized && !$0.closed && $0.inFlight < Self.maxInFlightStreams }
            } ?? false
        }

        /// Sends `frame` off the main actor on its own unidirectional QUIC stream.
        /// Returns `false` if congested/dropped (caller should drop/backoff or request keyframe).
        @discardableResult
        public func sendFrame(_ frame: MediaFrame, onSlotFreed: (@Sendable () -> Void)? = nil) -> Bool {
            let pair = stateLock.withLock { () -> (SessionState, NWConnectionGroup)? in
                guard let s = activeSession, let g = activeGroup else { return nil }
                return (s, g)
            }
            guard let (session, group) = pair else { return false }
            let canSend = session.flags.withLock { f -> Bool in
                guard f.authorized, !f.closed, f.inFlight < Self.maxInFlightStreams else { return false }
                f.inFlight += 1
                return true
            }
            guard canSend else { return false }
            guard let wire = frame.encode() else {
                session.flags.withLock { $0.inFlight = max(0, $0.inFlight - 1) }
                onSlotFreed?()
                return false
            }
            queue.async { [weak self] in
                guard let self, session.flags.withLock({ $0.authorized && !$0.closed }) else {
                    session.flags.withLock { $0.inFlight = max(0, $0.inFlight - 1) }
                    onSlotFreed?()
                    return
                }
                let uni = NWProtocolQUIC.Options(alpn: [MediaWire.alpn])
                uni.direction = .unidirectional
                guard let stream = group.extract(using: uni) else {
                    session.flags.withLock { $0.inFlight = max(0, $0.inFlight - 1) }
                    onSlotFreed?()
                    return
                }
                stream.send(
                    content: wire, isComplete: true,
                    completion: .contentProcessed { _ in
                        session.flags.withLock { $0.inFlight = max(0, $0.inFlight - 1) }
                        onSlotFreed?()
                        stream.cancel()
                    })
                stream.start(queue: self.queue)
            }
            return true
        }

        /// Synchronously invalidates the active session so zero further frames can leave.
        public func closeSession() {
            let (pending, active, group) = stateLock.withLock {
                let result = (pendingSession, activeSession, activeGroup)
                pendingSession = nil
                activeSession = nil
                activeGroup = nil
                return result
            }
            pending?.flags.withLock {
                $0.authorized = false
                $0.closed = true
            }
            active?.flags.withLock {
                $0.authorized = false
                $0.closed = true
            }
            group?.cancel()
        }

        private func acceptGroup(_ group: NWConnectionGroup) {
            group.newConnectionHandler = { [weak self] control in
                self?.authenticateControl(control, in: group)
            }
            group.start(queue: queue)
        }

        private func authenticateControl(_ control: NWConnection, in group: NWConnectionGroup) {
            control.receive(minimumIncompleteLength: MediaWire.tokenBytes, maximumLength: MediaWire.tokenBytes) {
                [weak self] data, _, _, error in
                guard let self, error == nil, let token = data, token.count == MediaWire.tokenBytes else {
                    control.cancel()
                    group.cancel()
                    return
                }
                let matched = self.stateLock.withLock { () -> SessionState? in
                    guard let candidate = self.pendingSession,
                        Self.constantTimeEqual(candidate.token, token),
                        candidate.flags.withLock({ $0.authorized && !$0.closed })
                    else { return nil }
                    self.pendingSession = nil
                    self.activeSession = candidate
                    self.activeGroup = group
                    return candidate
                }
                guard let matched else {
                    control.cancel()
                    group.cancel()
                    return
                }
                group.stateUpdateHandler = { [weak self, weak matched] state in
                    if case .failed = state, let matched {
                        self?.handleGroupClosed(matched)
                    } else if case .cancelled = state, let matched {
                        self?.handleGroupClosed(matched)
                    }
                }
                matched.onConnected()
                self.readFeedback(on: control, session: matched)
            }
            control.start(queue: queue)
        }

        /// Immediately flips the session's authorization flag so no more frames leave even before teardown finishes.
        public func revokeSession() {
            closeSession()
        }

        /// Wait briefly on `onConnected` when a viewer is dialing right after `open`.
        public func waitUntilConnected(timeout: Duration = .milliseconds(800)) async -> Bool {
            if isConnected { return true }
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if isConnected { return true }
                if stateLock.withLock({ pendingSession == nil }) { return false }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return isConnected
        }

        private func readFeedback(on control: NWConnection, session: SessionState) {
            let accumulator = Mutex(Data())
            @Sendable func nextChunk() {
                control.receive(minimumIncompleteLength: 1, maximumLength: 256) {
                    [weak self, weak session] data, _, complete, error in
                    guard let self, let session, session.flags.withLock({ $0.authorized && !$0.closed }) else {
                        control.cancel()
                        return
                    }
                    if let data, !data.isEmpty {
                        let packets: [MediaFeedback] = accumulator.withLock { buf in
                            buf.append(data)
                            var out: [MediaFeedback] = []
                            while buf.count >= MediaWire.feedbackBytes {
                                let slice = buf.prefix(MediaWire.feedbackBytes)
                                buf.removeFirst(MediaWire.feedbackBytes)
                                if let fb = MediaFeedback.decode(from: Data(slice)) { out.append(fb) }
                            }
                            return out
                        }
                        for fb in packets { session.onFeedback(fb) }
                    }
                    if complete || error != nil {
                        control.cancel()
                        self.handleGroupClosed(session)
                        return
                    }
                    nextChunk()
                }
            }
            nextChunk()
        }

        private func handleGroupClosed(_ session: SessionState) {
            let shouldNotify = stateLock.withLock { () -> Bool in
                guard activeSession === session else { return false }
                activeSession = nil
                activeGroup?.cancel()
                activeGroup = nil
                return true
            }
            session.flags.withLock {
                $0.authorized = false
                $0.closed = true
            }
            if shouldNotify { session.onClosed() }
        }

        private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
            guard lhs.count == rhs.count else { return false }
            var diff: UInt8 = 0
            for (a, b) in zip(lhs, rhs) { diff |= a ^ b }
            return diff == 0
        }

        // MARK: - Ephemeral Self-Signed P-256 TLS Identity (Zero Keychain Pollution)

        private static func loadOrCreateIdentity() -> CachedIdentity? {
            cachedIdentity.withLock { current in
                if let current { return current }
                guard let created = makeEphemeralIdentity() else { return nil }
                current = created
                return created
            }
        }

        private enum DER {
            static func length(_ n: Int) -> [UInt8] {
                if n < 0x80 { return [UInt8(n)] }
                var bytes: [UInt8] = []
                var value = n
                while value > 0 {
                    bytes.insert(UInt8(value & 0xFF), at: 0)
                    value >>= 8
                }
                return [0x80 | UInt8(bytes.count)] + bytes
            }
            static func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag] + length(body.count) + body }
            static func seq(_ items: [UInt8]...) -> [UInt8] { tlv(0x30, items.flatMap { $0 }) }
            static func set(_ items: [UInt8]...) -> [UInt8] { tlv(0x31, items.flatMap { $0 }) }
            static func oid(_ bytes: [UInt8]) -> [UInt8] { tlv(0x06, bytes) }
            static func utf8(_ text: String) -> [UInt8] { tlv(0x0C, Array(text.utf8)) }
            static func bits(_ bytes: [UInt8]) -> [UInt8] { tlv(0x03, [0x00] + bytes) }
            static func int(_ bytes: [UInt8]) -> [UInt8] {
                var value = bytes
                while value.count > 1 && value[0] == 0 && (value[1] & 0x80) == 0 { value.removeFirst() }
                if (value.first ?? 0) & 0x80 != 0 { value.insert(0, at: 0) }
                return tlv(0x02, value)
            }
            static func utcTime(_ date: Date) -> [UInt8] {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyMMddHHmmss'Z'"
                return tlv(0x17, Array(formatter.string(from: date).utf8))
            }
        }

        private static func makeEphemeralIdentity() -> CachedIdentity? {
            let key = P256.Signing.PrivateKey()
            let ecdsaSHA256 = DER.seq(DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
            let name = DER.seq(DER.set(DER.seq(DER.oid([0x55, 0x04, 0x03]), DER.utf8("ohm-media"))))
            let now = Date()
            let validity = DER.seq(
                DER.utcTime(now.addingTimeInterval(-3_600)), DER.utcTime(now.addingTimeInterval(365 * 86_400)))
            let ecPubOID = DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])
            let p256OID = DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07])
            let spki = DER.seq(DER.seq(ecPubOID, p256OID), DER.bits(Array(key.publicKey.x963Representation)))
            let tbs = DER.seq(
                DER.tlv(0xA0, DER.int([2])),
                DER.int((0..<8).map { _ in UInt8.random(in: 0...255) }),
                ecdsaSHA256, name, validity, name, spki)
            guard let signature = try? key.signature(for: Data(tbs)) else { return nil }
            let certDER = Data(DER.seq(tbs, ecdsaSHA256, DER.bits(Array(signature.derRepresentation))))
            let certSHA256 = Data(SHA256.hash(data: certDER))
            let sec1DER = Data(
                DER.seq(
                    DER.int([1]),
                    DER.tlv(0x04, Array(key.rawRepresentation)),
                    DER.tlv(0xA0, p256OID),
                    DER.tlv(0xA1, DER.bits(Array(key.publicKey.x963Representation)))))
            let kcPath = FileManager.default.temporaryDirectory
                .appendingPathComponent("ohm-media-\(UUID().uuidString).keychain-db").path
            var kc: SecKeychain?
            guard SecKeychainCreate(kcPath, 4, "temp", false, nil, &kc) == errSecSuccess, let kc else { return nil }
            defer {
                SecKeychainDelete(kc)
                try? FileManager.default.removeItem(atPath: kcPath)
            }
            var certItems: CFArray?
            var certFmt = SecExternalFormat.formatX509Cert
            var certType = SecExternalItemType.itemTypeCertificate
            guard SecItemImport(certDER as CFData, nil, &certFmt, &certType, [], nil, kc, &certItems) == errSecSuccess,
                let cert = (certItems as? [SecCertificate])?.first
            else { return nil }
            var keyItems: CFArray?
            var keyFmt = SecExternalFormat.formatOpenSSL
            var keyType = SecExternalItemType.itemTypePrivateKey
            guard SecItemImport(sec1DER as CFData, nil, &keyFmt, &keyType, [], nil, kc, &keyItems) == errSecSuccess
            else {
                return nil
            }
            var identity: SecIdentity?
            guard SecIdentityCreateWithCertificate(kc, cert, &identity) == errSecSuccess,
                let identity, let secIdentity = sec_identity_create(identity)
            else { return nil }
            return CachedIdentity(identity: secIdentity, certSHA256: certSHA256)
        }
    }
#endif
