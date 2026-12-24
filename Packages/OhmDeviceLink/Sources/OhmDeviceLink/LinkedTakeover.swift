import Foundation
import OhmCore

// MARK: - Remote Agent Surfaces & Live Page Takeover DTOs

/// Lightweight descriptor of a browser tab or native app window owned by a hosted Ask thread.
/// Never carries raw host PIDs, CGWindowIDs, or arbitrary host tabs outside the thread.
public struct RemoteAgentSurface: Identifiable, Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case tab
        case app
    }

    public let id: UUID
    public let kind: Kind
    public let title: String
    public let siteHost: String?
    public let urlString: String?
    public let bundleID: String?
    public let isWorking: Bool
    public let isAgentTab: Bool
    public let previewJPEG: Data?

    public init(
        id: UUID,
        kind: Kind,
        title: String,
        siteHost: String? = nil,
        urlString: String? = nil,
        bundleID: String? = nil,
        isWorking: Bool = false,
        isAgentTab: Bool = false,
        previewJPEG: Data? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.siteHost = siteHost
        self.urlString = urlString
        self.bundleID = bundleID
        self.isWorking = isWorking
        self.isAgentTab = isAgentTab
        self.previewJPEG = previewJPEG
    }
}

public struct RemoteAgentSurfacesRequest: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let includePreviews: Bool

    public init(chatID: UUID, includePreviews: Bool = true) {
        self.chatID = chatID
        self.includePreviews = includePreviews
    }
}

public struct RemoteAgentSurfacesResponse: Codable, Sendable, Equatable {
    public let surfaces: [RemoteAgentSurface]

    public init(surfaces: [RemoteAgentSurface]) {
        self.surfaces = surfaces
    }
}

public struct RemoteCloseSurfaceRequest: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let surfaceID: UUID

    public init(chatID: UUID, surfaceID: UUID) {
        self.chatID = chatID
        self.surfaceID = surfaceID
    }
}

/// Host-resolved target handle. Clients never pass raw PIDs, window IDs, or arbitrary tab IDs.
public enum TakeoverTargetRef: Codable, Sendable, Equatable, Hashable {
    case approval(chatID: UUID, approvalID: UUID)
    case surface(chatID: UUID, surfaceID: UUID)
    case chat(chatID: UUID)

    public var chatID: UUID {
        switch self {
        case .approval(let chatID, _): chatID
        case .surface(let chatID, _): chatID
        case .chat(let chatID): chatID
        }
    }
}

public struct TakeoverOpenRequest: Codable, Sendable, Equatable {
    public let target: TakeoverTargetRef
    public let viewportWidth: Int
    public let viewportHeight: Int
    public let prefersH264: Bool

    public init(
        target: TakeoverTargetRef,
        viewportWidth: Int,
        viewportHeight: Int,
        prefersH264: Bool = true
    ) {
        self.target = target
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.prefersH264 = prefersH264
    }
}

public struct TakeoverOpenResponse: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let geometryGeneration: Int
    public let contentWidth: Int
    public let contentHeight: Int
    public let siteHost: String
    public let title: String
    public let hostName: String
    public let isWaitingApproval: Bool
    public let signInNeed: SignInNeed?
    public let targetKind: RemoteAgentSurface.Kind
    public let initialCredits: Int

    public init(
        takeoverID: UUID,
        geometryGeneration: Int,
        contentWidth: Int,
        contentHeight: Int,
        siteHost: String,
        title: String,
        hostName: String,
        isWaitingApproval: Bool,
        signInNeed: SignInNeed? = nil,
        targetKind: RemoteAgentSurface.Kind = .tab,
        initialCredits: Int = TakeoverWire.maxUnackedFrames
    ) {
        self.takeoverID = takeoverID
        self.geometryGeneration = geometryGeneration
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight
        self.siteHost = siteHost
        self.title = title
        self.hostName = hostName
        self.isWaitingApproval = isWaitingApproval
        self.signInNeed = signInNeed
        self.targetKind = targetKind
        self.initialCredits = initialCredits
    }
}

/// Device-independent modifier bitmask carried on takeover input events.
public struct TakeoverModifiers: OptionSet, Codable, Sendable, Equatable, Hashable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)
}

/// One human input event normalized in top-left `[0, 1]` coordinates relative to the streamed target.
public struct TakeoverInputEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case pointerMove
        case pointerDown
        case pointerUp
        case scroll
        case keyDown
        case keyUp
        case text
    }

    public let kind: Kind
    public let u: Double?
    public let v: Double?
    public let button: Int?
    public let clickCount: Int?
    public let deltaX: Double?
    public let deltaY: Double?
    public let keyCode: UInt16?
    public let modifiers: UInt64
    public let text: String?

    public init(
        kind: Kind,
        u: Double? = nil,
        v: Double? = nil,
        button: Int? = nil,
        clickCount: Int? = nil,
        deltaX: Double? = nil,
        deltaY: Double? = nil,
        keyCode: UInt16? = nil,
        modifiers: TakeoverModifiers = [],
        text: String? = nil
    ) {
        self.kind = kind
        self.u = u
        self.v = v
        self.button = button
        self.clickCount = clickCount
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.keyCode = keyCode
        self.modifiers = modifiers.rawValue
        self.text = text
    }

    public var modifierSet: TakeoverModifiers { TakeoverModifiers(rawValue: modifiers) }

    public var hasValidNormalizedPoint: Bool {
        guard let u, let v else { return false }
        return u.isFinite && v.isFinite && u >= 0.0 && u <= 1.0 && v >= 0.0 && v <= 1.0
    }
}

public struct TakeoverUpdateRequest: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let geometryGeneration: Int
    public let ackedFrameSequence: Int?
    public let viewportWidth: Int?
    public let viewportHeight: Int?
    public let events: [TakeoverInputEvent]
    public let requestKeyFrame: Bool

    public init(
        takeoverID: UUID,
        geometryGeneration: Int,
        ackedFrameSequence: Int? = nil,
        viewportWidth: Int? = nil,
        viewportHeight: Int? = nil,
        events: [TakeoverInputEvent] = [],
        requestKeyFrame: Bool = false
    ) {
        self.takeoverID = takeoverID
        self.geometryGeneration = geometryGeneration
        self.ackedFrameSequence = ackedFrameSequence
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.events = events
        self.requestKeyFrame = requestKeyFrame
    }
}

public struct TakeoverUpdateResponse: Codable, Sendable, Equatable {
    public let accepted: Bool
    public let geometryGeneration: Int
    public let textInputFocused: Bool
    public let rejectedStaleGeometry: Bool

    public init(
        accepted: Bool,
        geometryGeneration: Int,
        textInputFocused: Bool = false,
        rejectedStaleGeometry: Bool = false
    ) {
        self.accepted = accepted
        self.geometryGeneration = geometryGeneration
        self.textInputFocused = textInputFocused
        self.rejectedStaleGeometry = rejectedStaleGeometry
    }
}

public struct TakeoverSubmitCodeRequest: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let approvalID: UUID
    public let code: String

    public init(chatID: UUID, approvalID: UUID, code: String) {
        self.chatID = chatID
        self.approvalID = approvalID
        self.code = code
    }
}

public struct TakeoverSubmitCodeResponse: Codable, Sendable, Equatable {
    public let accepted: Bool
    public let errorMessage: String?

    public init(accepted: Bool, errorMessage: String? = nil) {
        self.accepted = accepted
        self.errorMessage = errorMessage
    }
}

public struct TakeoverStopRequest: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let personDone: Bool

    public init(takeoverID: UUID, personDone: Bool = false) {
        self.takeoverID = takeoverID
        self.personDone = personDone
    }
}

public enum TakeoverFrameEncoding: String, Codable, Sendable, Equatable {
    /// Length-prefixed AVCC H.264 access unit (with `sps` & `pps` carried on keyframes).
    case h264AVCC
    /// Compact JPEG snapshot fallback for fast initial paint or low-rate still screens.
    case jpeg
}

public struct TakeoverFrameEvent: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let sequence: Int
    public let geometryGeneration: Int
    public let encoding: TakeoverFrameEncoding
    public let isKeyFrame: Bool
    public let width: Int
    public let height: Int
    public let sps: Data?
    public let pps: Data?
    public let payload: Data
    public let textInputFocused: Bool

    public init(
        takeoverID: UUID,
        sequence: Int,
        geometryGeneration: Int,
        encoding: TakeoverFrameEncoding,
        isKeyFrame: Bool,
        width: Int,
        height: Int,
        sps: Data? = nil,
        pps: Data? = nil,
        payload: Data,
        textInputFocused: Bool = false
    ) {
        self.takeoverID = takeoverID
        self.sequence = sequence
        self.geometryGeneration = geometryGeneration
        self.encoding = encoding
        self.isKeyFrame = isKeyFrame
        self.width = width
        self.height = height
        self.sps = sps
        self.pps = pps
        self.payload = payload
        self.textInputFocused = textInputFocused
    }
}

public enum TakeoverEndReason: String, Codable, Sendable, Equatable {
    case userDone
    case userClosed
    case hostStopped
    case targetClosed
    case permissionRevoked
    case spaceLocked
    case timedOut
    case sessionReplaced
    case disconnected
}

public struct TakeoverEndedEvent: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let reason: TakeoverEndReason
    public let message: String?

    public init(takeoverID: UUID, reason: TakeoverEndReason, message: String? = nil) {
        self.takeoverID = takeoverID
        self.reason = reason
        self.message = message
    }
}

public enum TakeoverStreamEvent: Sendable, Equatable {
    case frame(TakeoverFrameEvent)
    case ended(TakeoverEndedEvent)
}

public enum TakeoverWire {
    public static let capabilityID = "takeover"
    public static let frameKind = "takeover.frame"
    public static let endedKind = "takeover.ended"
    public static let maxFramePayloadBytes = 512 * 1024
    public static let maxPreviewPayloadBytes = 64 * 1024
    public static let maxUnackedFrames = 3
    public static let heartbeatInterval: Duration = .seconds(2)
    public static let leaseTimeout: Duration = .seconds(8)

    public static func encodeFrame(_ frame: TakeoverFrameEvent) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: capabilityID,
            sessionID: frame.takeoverID,
            kind: frameKind,
            payload: try DeviceLinkCodec.encode(frame),
            sequence: frame.sequence
        )
    }

    public static func encodeEnded(_ ended: TakeoverEndedEvent) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: capabilityID,
            sessionID: ended.takeoverID,
            kind: endedKind,
            payload: try DeviceLinkCodec.encode(ended)
        )
    }

    public static func decode(_ event: LinkStreamEvent) -> TakeoverStreamEvent? {
        guard event.capability == capabilityID else { return nil }
        switch event.kind {
        case frameKind:
            return (try? DeviceLinkCodec.decode(TakeoverFrameEvent.self, from: event.payload)).map { .frame($0) }
        case endedKind:
            return (try? DeviceLinkCodec.decode(TakeoverEndedEvent.self, from: event.payload)).map { .ended($0) }
        default:
            return nil
        }
    }
}

/// Credit-based flow controller bounding unacknowledged frames per takeover stream.
public struct TakeoverCreditWindow: Sendable, Equatable {
    // MARK: - Variables

    public let maxInFlight: Int
    public private(set) var lastSentSequence: Int = 0
    public private(set) var lastAckedSequence: Int = 0
    public private(set) var needsKeyFrame: Bool = true

    public var inFlightCount: Int { max(0, lastSentSequence - lastAckedSequence) }
    public var hasCredit: Bool { inFlightCount < maxInFlight }

    // MARK: - Initializers

    public init(maxInFlight: Int = TakeoverWire.maxUnackedFrames) {
        self.maxInFlight = max(1, maxInFlight)
    }

    // MARK: - Actions

    public mutating func acknowledge(_ sequence: Int) {
        if sequence > lastAckedSequence {
            lastAckedSequence = min(sequence, lastSentSequence)
        }
    }

    public mutating func requestKeyFrame() {
        needsKeyFrame = true
    }

    /// Consumes one send credit and returns the next frame sequence if budget allows.
    public mutating func consumeCredit(isKeyFrame: Bool) -> Int? {
        guard hasCredit else { return nil }
        lastSentSequence += 1
        if isKeyFrame { needsKeyFrame = false }
        return lastSentSequence
    }
}

// MARK: - DeviceLinkClient Takeover RPCs

extension DeviceLinkClient {
    public func listRemoteSurfaces(
        chatID: UUID, includePreviews: Bool = true
    ) async throws -> RemoteAgentSurfacesResponse {
        try await call(
            TakeoverWire.capabilityID, "surfaces",
            RemoteAgentSurfacesRequest(chatID: chatID, includePreviews: includePreviews),
            timeout: 8.0)
    }

    public func closeRemoteSurface(chatID: UUID, surfaceID: UUID) async throws -> Bool {
        try await call(
            TakeoverWire.capabilityID, "closeSurface",
            RemoteCloseSurfaceRequest(chatID: chatID, surfaceID: surfaceID),
            timeout: 8.0)
    }

    public func openTakeover(_ request: TakeoverOpenRequest) async throws -> TakeoverOpenResponse {
        try await call(TakeoverWire.capabilityID, "open", request, timeout: 10.0)
    }

    public func updateTakeover(_ request: TakeoverUpdateRequest) async throws -> TakeoverUpdateResponse {
        try await call(TakeoverWire.capabilityID, "update", request, timeout: 5.0)
    }

    public func submitTakeoverCode(_ request: TakeoverSubmitCodeRequest) async throws -> TakeoverSubmitCodeResponse {
        try await call(TakeoverWire.capabilityID, "submitCode", request, timeout: 10.0)
    }

    public func stopTakeover(_ request: TakeoverStopRequest) async throws {
        try await send(TakeoverWire.capabilityID, "stop", request, timeout: 5.0)
    }

    public func subscribeTakeoverEvents(takeoverID: UUID) async -> AsyncStream<TakeoverStreamEvent> {
        await mapEvents(capability: TakeoverWire.capabilityID, sessionID: takeoverID) {
            TakeoverWire.decode($0)
        }
    }
}
