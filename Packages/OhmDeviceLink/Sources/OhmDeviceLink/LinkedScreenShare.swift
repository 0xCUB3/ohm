import Foundation
import OhmCore

// MARK: - Types

/// Opaque, catalog-local handles. A client cannot name a native display, PID, window or browser tab.
public enum ScreenShareTarget: Codable, Hashable, Sendable {
    case display(UUID)
    case window(UUID)
    case tab(UUID)
}

public enum ScreenShareMode: String, Codable, Sendable {
    case view, control
}

public enum ScreenShareAvailability: String, Codable, Sendable, Error {
    case available, disabled, busy, locked, screenRecordingRequired, accessibilityRequired
    case declined, authenticationFailed, cancelled, expired, staleCatalog, targetUnavailable, unauthorized
}

public enum ScreenShareReply<Value: Codable & Sendable>: Codable, Sendable {
    case success(Value)
    case denied(ScreenShareAvailability)
}

public struct ScreenShareDisplay: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UUID
    public let name: String
    public let isBuiltIn: Bool
    public let isMain: Bool
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(id: UUID, name: String, isBuiltIn: Bool, isMain: Bool, pixelWidth: Int, pixelHeight: Int) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isMain = isMain
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct ScreenShareWindow: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UUID
    public let title: String
    public let appName: String
    public let bundleID: String?

    public init(id: UUID, title: String, appName: String, bundleID: String? = nil) {
        self.id = id
        self.title = title
        self.appName = appName
        self.bundleID = bundleID
    }
}

public struct ScreenShareTab: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UUID
    public let title: String
    public let siteHost: String
    public let spaceName: String

    public init(id: UUID, title: String, siteHost: String, spaceName: String) {
        self.id = id
        self.title = title
        self.siteHost = siteHost
        self.spaceName = spaceName
    }
}

public struct ScreenShareStatusResponse: Codable, Sendable, Equatable {
    public let availability: ScreenShareAvailability
    public let version: Int
    public let canControl: Bool
    /// Whether this viewer already has persistent Remote Control permission on the host.
    public let controlAllowed: Bool?
    /// Whether macOS Accessibility is currently enabled for Ohm on the host.
    public let hasAccessibility: Bool?
    /// Whether macOS Screen Recording is currently enabled for Ohm on the host.
    public let hasScreenRecording: Bool?

    public init(
        availability: ScreenShareAvailability, version: Int = ScreenShareWire.version, canControl: Bool = false,
        controlAllowed: Bool? = nil, hasAccessibility: Bool? = nil, hasScreenRecording: Bool? = nil
    ) {
        self.availability = availability
        self.version = version
        self.canControl = canControl
        self.controlAllowed = controlAllowed
        self.hasAccessibility = hasAccessibility
        self.hasScreenRecording = hasScreenRecording
    }
}

public struct ScreenShareRequest: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let mode: ScreenShareMode

    public init(requestID: UUID = UUID(), mode: ScreenShareMode) {
        self.requestID = requestID
        self.mode = mode
    }
}

public struct ScreenShareRequestResponse: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let availability: ScreenShareAvailability
    public let grantID: UUID?
    public let mode: ScreenShareMode?

    public init(
        requestID: UUID, availability: ScreenShareAvailability, grantID: UUID? = nil, mode: ScreenShareMode? = nil
    ) {
        self.requestID = requestID
        self.availability = availability
        self.grantID = grantID
        self.mode = mode
    }
}

public struct ScreenShareSourcesRequest: Codable, Sendable, Equatable {
    public let grantID: UUID

    public init(grantID: UUID) {
        self.grantID = grantID
    }
}

public struct ScreenShareSourcesResponse: Codable, Sendable, Equatable {
    public let catalogID: UUID
    public let displays: [ScreenShareDisplay]
    public let windows: [ScreenShareWindow]
    public let tabs: [ScreenShareTab]
    /// True when Screen Recording is off on the host so displays and windows cannot be listed yet.
    public let screenRecordingMissing: Bool?

    public init(
        catalogID: UUID, displays: [ScreenShareDisplay], windows: [ScreenShareWindow], tabs: [ScreenShareTab],
        screenRecordingMissing: Bool? = nil
    ) {
        self.catalogID = catalogID
        self.displays = displays
        self.windows = windows
        self.tabs = tabs
        self.screenRecordingMissing = screenRecordingMissing
    }
}

public struct ScreenShareOpenRequest: Codable, Sendable, Equatable {
    public let grantID: UUID
    public let catalogID: UUID
    public let target: ScreenShareTarget
    public let viewportWidth: Int
    public let viewportHeight: Int
    public let mediaVersion: Int?
    public let maxFPS: Int?

    public init(
        grantID: UUID, catalogID: UUID, target: ScreenShareTarget, viewportWidth: Int = 1920,
        viewportHeight: Int = 1080,
        mediaVersion: Int? = MediaWire.version, maxFPS: Int? = 60
    ) {
        self.grantID = grantID
        self.catalogID = catalogID
        self.target = target
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.mediaVersion = mediaVersion
        self.maxFPS = maxFPS
    }
}

public struct ScreenShareSwitchRequest: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let geometryGeneration: Int
    public let grantID: UUID
    public let catalogID: UUID
    public let target: ScreenShareTarget
    public let viewportWidth: Int
    public let viewportHeight: Int
    /// A one-way change on the current stream. Older hosts must still answer with their actual mode.
    public let relinquishControl: Bool?

    public init(
        takeoverID: UUID, geometryGeneration: Int, grantID: UUID, catalogID: UUID, target: ScreenShareTarget,
        viewportWidth: Int = 1920, viewportHeight: Int = 1080, relinquishControl: Bool? = nil
    ) {
        self.relinquishControl = relinquishControl
        self.takeoverID = takeoverID
        self.geometryGeneration = geometryGeneration
        self.grantID = grantID
        self.catalogID = catalogID
        self.target = target
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
    }
}

public struct ScreenShareOpenResponse: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let geometryGeneration: Int
    public let contentWidth: Int
    public let contentHeight: Int
    public let title: String
    public let mode: ScreenShareMode
    public let initialCredits: Int
    public let media: MediaSessionOffer?

    public init(
        takeoverID: UUID, geometryGeneration: Int, contentWidth: Int, contentHeight: Int, title: String,
        mode: ScreenShareMode, initialCredits: Int = TakeoverWire.maxUnackedFrames, media: MediaSessionOffer? = nil
    ) {
        self.takeoverID = takeoverID
        self.geometryGeneration = geometryGeneration
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight
        self.title = title
        self.mode = mode
        self.initialCredits = initialCredits
        self.media = media
    }
}

public struct ScreenShareStopRequest: Codable, Sendable, Equatable {
    public let takeoverID: UUID

    public init(takeoverID: UUID) {
        self.takeoverID = takeoverID
    }
}

public struct ScreenShareCancelRequest: Codable, Sendable, Equatable {
    public let requestID: UUID?
    public let grantID: UUID?

    public init(requestID: UUID?, grantID: UUID?) {
        self.requestID = requestID
        self.grantID = grantID
    }
}

/// A selection is valid only on the link that received this snapshot and until the next refresh.
public struct ScreenShareCatalog: Sendable {
    public let id = UUID()
    private let owner: PeerContext
    private let grantID: UUID
    private let targets: Set<ScreenShareTarget>
    private let deadline: ContinuousClock.Instant

    public init(owner: PeerContext, grantID: UUID, targets: Set<ScreenShareTarget>, now: ContinuousClock.Instant = .now)
    {
        self.owner = owner
        self.grantID = grantID
        self.targets = targets
        deadline = now + .seconds(60)
    }

    public func allows(
        _ target: ScreenShareTarget, peer: PeerContext, grantID: UUID, catalogID: UUID,
        sameProcess: Bool, now: ContinuousClock.Instant = .now
    ) -> Bool {
        LinkedScreenShareGate().allowsSelection(
            authorized: owner.ownsScreenShare(peer) && self.grantID == grantID
                && peer.allowsScreenSharing && peer.effectiveScope >= .approve,
            sameCatalog: id == catalogID, fresh: now < deadline, listed: targets.contains(target),
            sameProcess: sameProcess)
    }
}

extension PeerContext {
    public func ownsScreenShare(_ peer: PeerContext) -> Bool {
        peerID == peer.peerID && publicKeyFingerprint == peer.publicKeyFingerprint && sessionID == peer.sessionID
    }
}

extension TakeoverInputEvent {
    /// A click or keyboard shortcut can activate a different process. Wait for the next
    /// acknowledged batch before accepting more input for the desktop.
    public var endsDesktopBatch: Bool {
        switch kind {
        case .pointerDown, .pointerUp, .keyDown, .keyUp: true
        case .pointerMove, .scroll, .text: false
        }
    }

    /// CGDisplayBounds already uses top-left Quartz points, including negative origins. Stay inside the final pixel.
    public func displayPoint(in bounds: CGRect) -> CGPoint? {
        guard hasValidNormalizedPoint, let u, let v, bounds.width >= 1, bounds.height >= 1,
            bounds.maxX.isFinite, bounds.maxY.isFinite
        else { return nil }
        return CGPoint(
            x: bounds.minX + min(bounds.width - 1, u * bounds.width),
            y: bounds.minY + min(bounds.height - 1, v * bounds.height))
    }
}

extension TakeoverFrameEvent {
    /// Sequence numbers restart only when the host replaces the source.
    public func follows(_ previous: Int) -> Bool {
        sequence > 0 && sequence < Int.max && sequence > previous
    }

    public var hasValidMediaSize: Bool {
        (1...8192).contains(width) && (1...8192).contains(height)
            && !payload.isEmpty && payload.count <= TakeoverWire.maxFramePayloadBytes
    }

    /// The host sends four-byte AVCC lengths and out-of-band parameter sets. Never let an
    /// in-band parameter set replace the dimensions we validated for this decoder.
    public var hasValidAVCC: Bool {
        guard encoding == .h264AVCC, hasValidMediaSize else { return false }
        if isKeyFrame {
            guard let sps, let pps, (5...4096).contains(sps.count), (2...4096).contains(pps.count),
                sps.first.map({ $0 & 0x9f == 7 }) == true, pps.first.map({ $0 & 0x9f == 8 }) == true,
                SequenceParameters(sps).describes(width: width, height: height)
            else { return false }
        } else if sps != nil || pps != nil {
            return false
        }
        return payload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            var hasSlice = false
            while offset < bytes.count {
                guard bytes.count - offset >= 4 else { return false }
                let size = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian)
                offset += 4
                guard size > 0, size <= bytes.count - offset, bytes[offset] & 0x80 == 0 else { return false }
                switch bytes[offset] & 0x1f {
                case 1, 5:
                    guard size > 1, (bytes[offset] & 0x1f == 5) == isKeyFrame else { return false }
                    hasSlice = true
                case 6, 9, 12: break  // SEI, access unit delimiter, filler
                default: return false
                }
                offset += size
            }
            return hasSlice
        }
    }

    /// Read just the geometry of the progressive 8-bit 4:2:0 stream produced by our encoder
    /// (H.264 section 7.3.2.1.1). Bound coded dimensions before passing the SPS to CoreMedia.
    private struct SequenceParameters {
        private enum Failure: Error { case malformed }
        private let bytes: [UInt8]

        init(_ sps: Data) {
            var rbsp: [UInt8] = []
            var zeros = 0
            for byte in sps.dropFirst() {
                if zeros == 2 && byte == 3 {
                    zeros = 0
                    continue
                }
                rbsp.append(byte)
                zeros = byte == 0 ? zeros + 1 : 0
            }
            bytes = rbsp
        }

        func describes(width: Int, height: Int) -> Bool {
            var offset = 24  // profile, constraints and level
            func bit() throws -> Int {
                guard offset < bytes.count * 8 else { throw Failure.malformed }
                defer { offset += 1 }
                return Int(bytes[offset / 8] >> (7 - offset % 8)) & 1
            }
            func unsigned() throws -> Int {
                var zeros = 0
                while try bit() == 0 {
                    zeros += 1
                    guard zeros <= 30 else { throw Failure.malformed }
                }
                var value = 1
                for _ in 0..<zeros { value = try value * 2 + bit() }
                return value - 1
            }
            do {
                guard let profile = bytes.first, try unsigned() <= 31 else { return false }
                if profile == 100 {
                    guard try unsigned() == 1, try unsigned() == 0, try unsigned() == 0,
                        try bit() == 0, try bit() == 0
                    else { return false }
                } else if profile != 66 && profile != 77 {
                    return false
                }
                guard try unsigned() <= 12 else { return false }
                switch try unsigned() {
                case 0: guard try unsigned() <= 12 else { return false }
                case 1:
                    _ = try bit()
                    _ = try unsigned()
                    _ = try unsigned()
                    let cycle = try unsigned()
                    guard cycle <= 255 else { return false }
                    for _ in 0..<cycle { _ = try unsigned() }
                case 2: break
                default: return false
                }
                _ = try unsigned()
                _ = try bit()
                var codedWidth = try (unsigned() + 1) * 16
                var codedHeight = try (unsigned() + 1) * 16
                guard codedWidth <= 8192, codedHeight <= 8192, try bit() == 1 else { return false }
                _ = try bit()
                if try bit() == 1 {
                    codedWidth -= try 2 * (unsigned() + unsigned())
                    codedHeight -= try 2 * (unsigned() + unsigned())
                }
                return codedWidth == width && codedHeight == height
            } catch { return false }
        }
    }
}

public enum ScreenShareWire {
    public static let capabilityID = "screenShare"
    public static let version = 1
    public static let frameKind = "screenShare.frame"
    public static let endedKind = "screenShare.ended"

    public static func encodeFrame(_ frame: TakeoverFrameEvent) throws -> LinkStreamEvent {
        guard frame.payload.count <= TakeoverWire.maxFramePayloadBytes else {
            throw DeviceLinkError.frameTooLarge(size: frame.payload.count, max: TakeoverWire.maxFramePayloadBytes)
        }
        // Preserve the compressed binary data inside the outer Device Link JSON envelope.
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return LinkStreamEvent(
            capability: capabilityID, sessionID: frame.takeoverID, kind: frameKind,
            payload: try encoder.encode(frame), sequence: frame.sequence)
    }

    public static func encodeEnded(_ ended: TakeoverEndedEvent) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: capabilityID, sessionID: ended.takeoverID, kind: endedKind,
            payload: try DeviceLinkCodec.encode(ended))
    }

    public static func decode(_ wire: LinkStreamEvent) -> TakeoverStreamEvent? {
        guard wire.capability == capabilityID else { return nil }
        if wire.kind == frameKind,
            wire.payload.count <= TakeoverWire.maxFramePayloadBytes + 16_384,
            let frame = try? PropertyListDecoder().decode(TakeoverFrameEvent.self, from: wire.payload),
            frame.takeoverID == wire.sessionID, frame.sequence == wire.sequence, frame.follows(0),
            frame.geometryGeneration > 0, frame.width <= 2560, frame.hasValidMediaSize
        {
            return .frame(frame)
        }
        if wire.kind == endedKind,
            let ended = try? DeviceLinkCodec.decode(TakeoverEndedEvent.self, from: wire.payload),
            ended.takeoverID == wire.sessionID
        {
            return .ended(ended)
        }
        return nil
    }
}

// MARK: - Actions - Pinned RPCs

extension DeviceLinkClient {
    public func screenShareStatus() async throws -> ScreenShareStatusResponse {
        try await call(ScreenShareWire.capabilityID, "status")
    }

    public func requestScreenShare(_ request: ScreenShareRequest) async throws -> ScreenShareRequestResponse {
        try await call(ScreenShareWire.capabilityID, "request", request, timeout: 100)
    }

    public func screenShareSources(grantID: UUID) async throws -> ScreenShareSourcesResponse {
        try await selection("sources", ScreenShareSourcesRequest(grantID: grantID))
    }

    public func openScreenShare(_ request: ScreenShareOpenRequest) async throws -> ScreenShareOpenResponse {
        try await selection("open", request)
    }

    public func switchScreenShare(_ request: ScreenShareSwitchRequest) async throws -> ScreenShareOpenResponse {
        try await selection("switch", request)
    }

    private func selection<B: Encodable, R: Codable & Sendable>(_ method: String, _ body: B) async throws -> R {
        let reply: ScreenShareReply<R> = try await call(ScreenShareWire.capabilityID, method, body)
        switch reply {
        case .success(let value): return value
        case .denied(let reason): throw reason
        }
    }

    public func updateScreenShare(_ request: TakeoverUpdateRequest) async throws -> TakeoverUpdateResponse {
        try await call(ScreenShareWire.capabilityID, "update", request, timeout: 5)
    }

    public func stopScreenShare(takeoverID: UUID) async throws {
        try await send(ScreenShareWire.capabilityID, "stop", ScreenShareStopRequest(takeoverID: takeoverID), timeout: 5)
    }

    public func cancelScreenShare(_ request: ScreenShareCancelRequest) async throws {
        try await send(ScreenShareWire.capabilityID, "cancel", request, timeout: 5)
    }
}
