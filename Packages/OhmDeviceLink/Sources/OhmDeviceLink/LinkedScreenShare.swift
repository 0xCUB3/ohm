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

    public init(availability: ScreenShareAvailability, version: Int = ScreenShareWire.version, canControl: Bool = false)
    {
        self.availability = availability
        self.version = version
        self.canControl = canControl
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

    public init(catalogID: UUID, displays: [ScreenShareDisplay], windows: [ScreenShareWindow], tabs: [ScreenShareTab]) {
        self.catalogID = catalogID
        self.displays = displays
        self.windows = windows
        self.tabs = tabs
    }
}

public struct ScreenShareOpenRequest: Codable, Sendable, Equatable {
    public let grantID: UUID
    public let catalogID: UUID
    public let target: ScreenShareTarget
    public let viewportWidth: Int
    public let viewportHeight: Int

    public init(
        grantID: UUID, catalogID: UUID, target: ScreenShareTarget, viewportWidth: Int = 1920, viewportHeight: Int = 1080
    ) {
        self.grantID = grantID
        self.catalogID = catalogID
        self.target = target
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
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

    public init(
        takeoverID: UUID, geometryGeneration: Int, grantID: UUID, catalogID: UUID, target: ScreenShareTarget,
        viewportWidth: Int = 1920, viewportHeight: Int = 1080
    ) {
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

    public init(
        takeoverID: UUID, geometryGeneration: Int, contentWidth: Int, contentHeight: Int, title: String,
        mode: ScreenShareMode, initialCredits: Int = TakeoverWire.maxUnackedFrames
    ) {
        self.takeoverID = takeoverID
        self.geometryGeneration = geometryGeneration
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight
        self.title = title
        self.mode = mode
        self.initialCredits = initialCredits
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
            frame.takeoverID == wire.sessionID, frame.sequence == wire.sequence, frame.sequence > 0,
            frame.geometryGeneration > 0, (1...2560).contains(frame.width), (1...8192).contains(frame.height),
            !frame.payload.isEmpty, frame.payload.count <= TakeoverWire.maxFramePayloadBytes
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
