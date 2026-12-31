import Foundation

// MARK: - Binary Media Wire & Negotiation

public enum MediaCodec: String, Codable, Sendable, Equatable {
    case h264
    case hevc
}

/// One session's media endpoint, offered inside an authenticated E2EE `LinkSession` open response.
public struct MediaSessionOffer: Codable, Sendable, Equatable {
    public let version: Int
    /// The host's UDP port. A viewer that can't reach it attaches with `token` over the Device Link session instead.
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

    /// Names the session on the Device Link connection, where only its two ends ever see the token.
    package var linkID: UUID? { Self.linkID(for: token) }

    package static func linkID(for token: Data) -> UUID? {
        guard token.count == MediaWire.tokenBytes else { return nil }
        return token.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

public enum MediaWire {
    /// 3 sends all video in order on one stream, over QUIC or the Device Link connection. Both ends must speak it.
    public static let version = 3
    public static let alpn = "ohm-media/3"
    public static let capabilityID = "media"
    package static let attachMethod = "attach"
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

    /// How long the frame that begins with these header bytes is, or nil when they begin none.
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

/// Splits the ordered stream back into frames.
struct MediaFrameReader {
    // MARK: - Variables

    private var buffer = Data()

    // MARK: - Actions

    /// The frames `bytes` completes, or nil once the stream holds something else.
    mutating func take(_ bytes: Data) -> [MediaFrame]? {
        buffer.append(bytes)
        var frames: [MediaFrame] = []
        while buffer.count >= MediaWire.frameHeaderBytes {
            guard let length = MediaFrame.expectedTotalLength(fromHeader: buffer) else { return nil }
            guard buffer.count >= length else {
                buffer.reserveCapacity(length)
                break
            }
            guard let frame = MediaFrame.decode(from: buffer.prefix(length)) else { return nil }
            frames.append(frame)
            buffer = Data(buffer.dropFirst(length))
        }
        return frames
    }
}

/// What the viewer says back at once: that a frame arrived, that it needs a whole picture, or only that it is there.
public struct MediaFeedback: Sendable, Equatable {
    // MARK: - Static Variables

    /// Keeps a connection open while a still screen sends nothing.
    public static let keepAlive = MediaFeedback(ackedSequence: 0, echoHostTimeNs: 0)
    private static let flagRequestKeyFrame: UInt8 = 1 << 0

    // MARK: - Variables

    /// The frame that arrived, or 0 when this acknowledges none.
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

// MARK: - Actions - Pinned RPCs

extension DeviceLinkClient {
    /// Has the host send the session `token` belongs to over this connection.
    func attachMedia(token: Data) async throws {
        try await sendPayload(MediaWire.capabilityID, MediaWire.attachMethod, token)
    }
}
