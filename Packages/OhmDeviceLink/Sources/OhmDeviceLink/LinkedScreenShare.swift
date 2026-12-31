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

/// Asks for control of the stream that is up, or gives it back. The picture goes on either way.
public struct ScreenShareModeRequest: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let grantID: UUID
    public let mode: ScreenShareMode

    public init(takeoverID: UUID, grantID: UUID, mode: ScreenShareMode) {
        (self.takeoverID, self.grantID, self.mode) = (takeoverID, grantID, mode)
    }
}

public struct ScreenShareOpenResponse: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let geometryGeneration: Int
    public let contentWidth: Int
    public let contentHeight: Int
    public let title: String
    public let mode: ScreenShareMode
    public let media: MediaSessionOffer?

    public init(
        takeoverID: UUID, geometryGeneration: Int, contentWidth: Int, contentHeight: Int, title: String,
        mode: ScreenShareMode, media: MediaSessionOffer? = nil
    ) {
        self.takeoverID = takeoverID
        self.geometryGeneration = geometryGeneration
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight
        self.title = title
        self.mode = mode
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
            authorized: owner.isSameSession(as: peer) && self.grantID == grantID
                && peer.allowsScreenSharing && peer.effectiveScope >= .approve,
            sameCatalog: id == catalogID, fresh: now < deadline, listed: targets.contains(target),
            sameProcess: sameProcess)
    }
}

extension TakeoverInputEvent {
    /// Whether it goes to whatever has the focus, or gives something else the focus once it is let go of.
    fileprivate var pressesDesktop: Bool {
        switch kind {
        case .pointerDown, .text: true
        case .keyDown: !isModifierKey
        case .pointerMove, .pointerUp, .scroll, .keyUp: false
        }
    }

    /// Command, Shift, Caps Lock, Option, Control and their right-hand twins.
    private var isModifierKey: Bool { keyCode.map { (54...62).contains($0) } == true }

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

extension Collection<TakeoverInputEvent> {
    /// How many events, from the first, a desktop takes in one update. One press and its release go together. The next
    /// press or text waits for an answer, since the first may have brought another app to the front.
    public var desktopBatchLength: Int {
        var presses = 0
        return prefix {
            if $0.pressesDesktop { presses += 1 }
            return presses <= 1
        }.count
    }
}

public enum ScreenShareWire {
    public static let capabilityID = "screenShare"
    public static let version = 1
    /// Legacy frame event tag kept solely for rejection tests.
    public static let frameKind = "screenShare.frame"
    public static let endedKind = "screenShare.ended"

    public static func encodeEnded(_ ended: TakeoverEndedEvent) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: capabilityID, sessionID: ended.takeoverID, kind: endedKind,
            payload: try DeviceLinkCodec.encode(ended))
    }

    public static func decode(_ wire: LinkStreamEvent) -> TakeoverStreamEvent? {
        guard wire.capability == capabilityID, wire.kind == endedKind,
            let ended = try? DeviceLinkCodec.decode(TakeoverEndedEvent.self, from: wire.payload),
            ended.takeoverID == wire.sessionID
        else { return nil }
        return .ended(ended)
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

    /// Someone at the host may have to answer first, so this waits as long as asking for a new share does.
    public func setScreenShareMode(_ request: ScreenShareModeRequest) async throws -> ScreenShareMode {
        try await selection("mode", request, timeout: 100)
    }

    private func selection<B: Encodable, R: Codable & Sendable>(
        _ method: String, _ body: B, timeout: Double = 10
    ) async throws -> R {
        let reply: ScreenShareReply<R> = try await call(ScreenShareWire.capabilityID, method, body, timeout: timeout)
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
