import Foundation
import OhmCore

// MARK: - Remote Agent Surfaces & Live Page Takeover DTOs

/// Descriptor of a browser tab, native app window, or simulator owned by a hosted Ask thread.
public struct RemoteAgentSurface: Identifiable, Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case tab
        case app
        /// An iOS Simulator or Android Emulator. `bundleID` names its platform and `siteHost` its system version.
        case device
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
        id: UUID, kind: Kind, title: String, siteHost: String? = nil, urlString: String? = nil,
        bundleID: String? = nil, isWorking: Bool = false, isAgentTab: Bool = false, previewJPEG: Data? = nil
    ) {
        (
            self.id, self.kind, self.title, self.siteHost, self.urlString, self.bundleID, self.isWorking,
            self.isAgentTab, self.previewJPEG
        ) = (id, kind, title, siteHost, urlString, bundleID, isWorking, isAgentTab, previewJPEG)
    }
}

public struct RemoteAgentSurfacesRequest: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let includePreviews: Bool
    /// Whether the asking device knows `RemoteAgentSurface.Kind.device`. An older one sends nothing, and a kind it
    /// can't read would cost it the whole list.
    public let acceptsDevices: Bool?

    public init(chatID: UUID, includePreviews: Bool = true, acceptsDevices: Bool? = true) {
        (self.chatID, self.includePreviews, self.acceptsDevices) = (chatID, includePreviews, acceptsDevices)
    }
}

public struct RemoteAgentSurfacesResponse: Codable, Sendable, Equatable {
    public let surfaces: [RemoteAgentSurface]

    public init(surfaces: [RemoteAgentSurface]) { self.surfaces = surfaces }
}

public struct RemoteCloseSurfaceRequest: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let surfaceID: UUID

    public init(chatID: UUID, surfaceID: UUID) {
        (self.chatID, self.surfaceID) = (chatID, surfaceID)
    }
}

/// Host-resolved target handle. Clients never pass raw PIDs, window IDs, or arbitrary tab IDs.
public enum TakeoverTargetRef: Codable, Sendable, Equatable, Hashable {
    case approval(chatID: UUID, approvalID: UUID)
    case surface(chatID: UUID, surfaceID: UUID)
    case chat(chatID: UUID)

    public var chatID: UUID {
        switch self {
        case .approval(let chatID, _), .surface(let chatID, _), .chat(let chatID): chatID
        }
    }
}

public struct TakeoverOpenRequest: Codable, Sendable, Equatable {
    public let target: TakeoverTargetRef
    public let viewportWidth: Int
    public let viewportHeight: Int
    public let prefersH264: Bool
    public let mediaVersion: Int?
    public let maxFPS: Int?

    public init(
        target: TakeoverTargetRef, viewportWidth: Int, viewportHeight: Int, prefersH264: Bool = true,
        mediaVersion: Int? = MediaWire.version, maxFPS: Int? = 60
    ) {
        (self.target, self.viewportWidth, self.viewportHeight, self.prefersH264, self.mediaVersion, self.maxFPS) = (
            target, viewportWidth, viewportHeight, prefersH264, mediaVersion, maxFPS
        )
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
    public let media: MediaSessionOffer?

    public init(
        takeoverID: UUID, geometryGeneration: Int, contentWidth: Int, contentHeight: Int, siteHost: String,
        title: String, hostName: String, isWaitingApproval: Bool, signInNeed: SignInNeed? = nil,
        targetKind: RemoteAgentSurface.Kind = .tab, initialCredits: Int = TakeoverWire.maxUnackedFrames,
        media: MediaSessionOffer? = nil
    ) {
        (
            self.takeoverID, self.geometryGeneration, self.contentWidth, self.contentHeight, self.siteHost, self.title,
            self.hostName, self.isWaitingApproval, self.signInNeed, self.targetKind, self.initialCredits, self.media
        ) = (
            takeoverID, geometryGeneration, contentWidth, contentHeight, siteHost, title, hostName, isWaitingApproval,
            signInNeed, targetKind, initialCredits, media
        )
    }
}

/// Which kind of text field holds the focus on the streamed page. Never carries what is typed in it.
public enum TakeoverFieldKind: String, Codable, Sendable, Equatable {
    case username
    case currentPassword
    case newPassword
    case oneTimeCode
    case other

    public var isCredentialField: Bool {
        switch self {
        case .username, .currentPassword, .newPassword, .oneTimeCode: true
        case .other: false
        }
    }

    public var isPassword: Bool {
        self == .currentPassword || self == .newPassword
    }
}

/// Which part of a saved login or code a host-checked secret fills inside the focused field's form.
public enum TakeoverSecretRole: String, Codable, Sendable, Equatable {
    case username
    case password
    case code
}

/// Device-independent modifier bitmask carried on takeover input events.
public struct TakeoverModifiers: OptionSet, Codable, Sendable, Equatable, Hashable {
    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)

    public let rawValue: UInt64

    public init(rawValue: UInt64) { self.rawValue = rawValue }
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
    /// The origin a saved secret in `text` was chosen for. The host types it only while the page is still there.
    public let secretOrigin: String?
    /// The role inside the focused form that `text` fills. Sent only to hosts that advertise `supportsCredentialFill`.
    public let secretRole: TakeoverSecretRole?

    public var modifierSet: TakeoverModifiers { TakeoverModifiers(rawValue: modifiers) }

    public var hasValidNormalizedPoint: Bool {
        guard let u, let v else { return false }
        return u.isFinite && v.isFinite && u >= 0.0 && u <= 1.0 && v >= 0.0 && v <= 1.0
    }

    public init(
        kind: Kind, u: Double? = nil, v: Double? = nil, button: Int? = nil, clickCount: Int? = nil,
        deltaX: Double? = nil, deltaY: Double? = nil, keyCode: UInt16? = nil, modifiers: TakeoverModifiers = [],
        text: String? = nil, secretOrigin: String? = nil, secretRole: TakeoverSecretRole? = nil
    ) {
        (self.kind, self.u, self.v, self.button, self.clickCount, self.deltaX, self.deltaY, self.keyCode) = (
            kind, u, v, button, clickCount, deltaX, deltaY, keyCode
        )
        (self.modifiers, self.text, self.secretOrigin, self.secretRole) = (
            modifiers.rawValue, text, secretOrigin, secretRole
        )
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
        takeoverID: UUID, geometryGeneration: Int, ackedFrameSequence: Int? = nil, viewportWidth: Int? = nil,
        viewportHeight: Int? = nil, events: [TakeoverInputEvent] = [], requestKeyFrame: Bool = false
    ) {
        (
            self.takeoverID, self.geometryGeneration, self.ackedFrameSequence, self.viewportWidth, self.viewportHeight,
            self.events, self.requestKeyFrame
        ) = (takeoverID, geometryGeneration, ackedFrameSequence, viewportWidth, viewportHeight, events, requestKeyFrame)
    }
}

/// A place on the streamed target, from its top left in `[0, 1]` each way.
public struct TakeoverPoint: Codable, Sendable, Equatable {
    public let u: Double
    public let v: Double

    public init(u: Double, v: Double) { (self.u, self.v) = (u, v) }
}

/// A rectangle on the streamed target, from its top left in `[0, 1]` each way.
public struct TakeoverRect: Codable, Sendable, Equatable {
    public let u: Double
    public let v: Double
    public let width: Double
    public let height: Double

    public init(u: Double, v: Double, width: Double, height: Double) {
        (self.u, self.v, self.width, self.height) = (u, v, width, height)
    }
}

/// Cursor shape reported by the host for low-latency local cursor rendering.
public enum TakeoverCursorShape: String, Codable, Sendable, Equatable {
    case arrow
    case iBeam
    case pointingHand
    case crosshair
    case resize
}

/// Optional bidirectional clipboard payload synced only in control mode and never for concealed items.
public struct TakeoverClipboardPayload: Codable, Sendable, Equatable {
    public let text: String?
    public let pngData: Data?
    public let fileURLs: [String]?

    public init(text: String? = nil, pngData: Data? = nil, fileURLs: [String]? = nil) {
        (self.text, self.pngData, self.fileURLs) = (text, pngData, fileURLs)
    }
}

public struct TakeoverUpdateResponse: Codable, Sendable, Equatable {
    public let accepted: Bool
    public let geometryGeneration: Int
    public let textInputFocused: Bool
    public let rejectedStaleGeometry: Bool
    /// Where the focused text field was when it took the focus. An older host sends none.
    public let textInputPoint: TakeoverPoint?
    /// The focused text field's bounds in `[0, 1]` viewport coordinates. An older host sends none.
    public let textInputRect: TakeoverRect?
    /// What kind of text field has the focus. An older host sends none.
    public let textInputKind: TakeoverFieldKind?
    /// Whether the focused field's form contains a visible editable username / password field.
    public let textInputHasUsername: Bool?
    public let textInputHasPassword: Bool?
    /// True when macOS secure input prevents typing into a non-page field on the host.
    public let textInputBlocked: Bool?
    /// The site the page is on now, which a sign-in moves on from. An older host sends neither.
    public let siteHost: String?
    public let siteOrigin: String?
    /// True when the host understands `TakeoverInputEvent.secretRole` and re-checks origins at fill time.
    public let supportsCredentialFill: Bool?
    /// Optional host cursor shape when reported.
    public let cursorShape: TakeoverCursorShape?
    /// Optional clipboard update from the host when in control mode.
    public let clipboard: TakeoverClipboardPayload?

    public init(
        accepted: Bool, geometryGeneration: Int, textInputFocused: Bool = false, rejectedStaleGeometry: Bool = false,
        textInputPoint: TakeoverPoint? = nil, textInputRect: TakeoverRect? = nil,
        textInputKind: TakeoverFieldKind? = nil, textInputHasUsername: Bool? = nil,
        textInputHasPassword: Bool? = nil, textInputBlocked: Bool? = nil,
        siteHost: String? = nil, siteOrigin: String? = nil, supportsCredentialFill: Bool? = nil,
        cursorShape: TakeoverCursorShape? = nil, clipboard: TakeoverClipboardPayload? = nil
    ) {
        (self.accepted, self.geometryGeneration, self.textInputFocused, self.rejectedStaleGeometry) = (
            accepted, geometryGeneration, textInputFocused, rejectedStaleGeometry
        )
        (self.textInputPoint, self.textInputRect, self.textInputKind, self.textInputBlocked) = (
            textInputPoint, textInputRect, textInputKind, textInputBlocked
        )
        (self.textInputHasUsername, self.textInputHasPassword) = (textInputHasUsername, textInputHasPassword)
        (self.siteHost, self.siteOrigin, self.supportsCredentialFill) = (siteHost, siteOrigin, supportsCredentialFill)
        (self.cursorShape, self.clipboard) = (cursorShape, clipboard)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accepted = try container.decode(Bool.self, forKey: .accepted)
        geometryGeneration = try container.decode(Int.self, forKey: .geometryGeneration)
        textInputFocused = try container.decode(Bool.self, forKey: .textInputFocused)
        rejectedStaleGeometry = try container.decode(Bool.self, forKey: .rejectedStaleGeometry)
        textInputPoint = try container.decodeIfPresent(TakeoverPoint.self, forKey: .textInputPoint)
        textInputRect = try container.decodeIfPresent(TakeoverRect.self, forKey: .textInputRect)
        // An unknown future field kind falls back to nil rather than breaking the live stream.
        textInputKind = try? container.decodeIfPresent(TakeoverFieldKind.self, forKey: .textInputKind)
        textInputHasUsername = try container.decodeIfPresent(Bool.self, forKey: .textInputHasUsername)
        textInputHasPassword = try container.decodeIfPresent(Bool.self, forKey: .textInputHasPassword)
        textInputBlocked = try container.decodeIfPresent(Bool.self, forKey: .textInputBlocked)
        siteHost = try container.decodeIfPresent(String.self, forKey: .siteHost)
        siteOrigin = try container.decodeIfPresent(String.self, forKey: .siteOrigin)
        supportsCredentialFill = try container.decodeIfPresent(Bool.self, forKey: .supportsCredentialFill)
        cursorShape = try? container.decodeIfPresent(TakeoverCursorShape.self, forKey: .cursorShape)
        clipboard = try? container.decodeIfPresent(TakeoverClipboardPayload.self, forKey: .clipboard)
    }
}

public struct TakeoverSubmitCodeRequest: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let approvalID: UUID
    public let code: String

    public init(chatID: UUID, approvalID: UUID, code: String) {
        (self.chatID, self.approvalID, self.code) = (chatID, approvalID, code)
    }
}

public struct TakeoverSubmitCodeResponse: Codable, Sendable, Equatable {
    public let accepted: Bool
    public let errorMessage: String?

    public init(accepted: Bool, errorMessage: String? = nil) {
        (self.accepted, self.errorMessage) = (accepted, errorMessage)
    }
}

public struct TakeoverStopRequest: Codable, Sendable, Equatable {
    public let takeoverID: UUID
    public let personDone: Bool

    public init(takeoverID: UUID, personDone: Bool = false) {
        (self.takeoverID, self.personDone) = (takeoverID, personDone)
    }
}

public enum TakeoverFrameEncoding: String, Codable, Sendable, Equatable {
    case h264AVCC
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
        takeoverID: UUID, sequence: Int, geometryGeneration: Int, encoding: TakeoverFrameEncoding, isKeyFrame: Bool,
        width: Int, height: Int, sps: Data? = nil, pps: Data? = nil, payload: Data, textInputFocused: Bool = false
    ) {
        (
            self.takeoverID, self.sequence, self.geometryGeneration, self.encoding, self.isKeyFrame, self.width,
            self.height, self.sps, self.pps, self.payload, self.textInputFocused
        ) = (
            takeoverID, sequence, geometryGeneration, encoding, isKeyFrame, width, height, sps, pps, payload,
            textInputFocused
        )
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
        (self.takeoverID, self.reason, self.message) = (takeoverID, reason, message)
    }
}

public enum PreviewImageFormat: String, Codable, Sendable, Equatable, Hashable {
    case jpeg
    case heic
}

public struct PreviewWatchEntry: Codable, Sendable, Equatable, Hashable {
    public let surfaceID: UUID
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Content key the viewer already holds for this surface at this size, if any.
    public let knownKey: String?
    public let preferredFormat: PreviewImageFormat?

    public init(
        surfaceID: UUID, pixelWidth: Int, pixelHeight: Int, knownKey: String? = nil,
        preferredFormat: PreviewImageFormat? = nil
    ) {
        (self.surfaceID, self.pixelWidth, self.pixelHeight, self.knownKey, self.preferredFormat) = (
            surfaceID, pixelWidth, pixelHeight, knownKey, preferredFormat
        )
    }
}

public struct PreviewWatchRequest: Codable, Sendable, Equatable {
    public let chatID: UUID
    /// Empty list unsubscribes this peer from previews for `chatID`.
    public let entries: [PreviewWatchEntry]

    public init(chatID: UUID, entries: [PreviewWatchEntry]) {
        (self.chatID, self.entries) = (chatID, entries)
    }
}

public struct PreviewImageEvent: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let surfaceID: UUID
    public let contentKey: String
    public let format: PreviewImageFormat
    public let width: Int
    public let height: Int
    public let payload: Data

    public init(
        chatID: UUID, surfaceID: UUID, contentKey: String, format: PreviewImageFormat, width: Int, height: Int,
        payload: Data
    ) {
        (self.chatID, self.surfaceID, self.contentKey, self.format, self.width, self.height, self.payload) = (
            chatID, surfaceID, contentKey, format, width, height, payload
        )
    }
}

public enum TakeoverStreamEvent: Sendable, Equatable {
    case frame(TakeoverFrameEvent)
    case ended(TakeoverEndedEvent)
    case preview(PreviewImageEvent)
}

public enum TakeoverWire {
    public static let capabilityID = "takeover"
    public static let frameKind = "takeover.frame"
    public static let endedKind = "takeover.ended"
    public static let previewKind = "takeover.preview"
    public static let maxFramePayloadBytes = 512 * 1024
    public static let maxPreviewPayloadBytes = 128 * 1024
    public static let maxUnackedFrames = 3
    public static let heartbeatInterval: Duration = .seconds(2)
    public static let leaseTimeout: Duration = .seconds(8)
    public static let previewHeartbeatInterval: Duration = .seconds(15)
    public static let previewLeaseTimeout: Duration = .seconds(45)

    public static func encodeFrame(_ frame: TakeoverFrameEvent) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: capabilityID, sessionID: frame.takeoverID, kind: frameKind,
            payload: try DeviceLinkCodec.encode(frame), sequence: frame.sequence)
    }

    public static func encodeEnded(_ ended: TakeoverEndedEvent) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: capabilityID, sessionID: ended.takeoverID, kind: endedKind,
            payload: try DeviceLinkCodec.encode(ended))
    }

    public static func encodePreview(_ preview: PreviewImageEvent) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: capabilityID, sessionID: preview.chatID, kind: previewKind,
            payload: try DeviceLinkCodec.encode(preview))
    }

    public static func decode(_ event: LinkStreamEvent) -> TakeoverStreamEvent? {
        guard event.capability == capabilityID else { return nil }
        switch event.kind {
        case frameKind:
            return (try? DeviceLinkCodec.decode(TakeoverFrameEvent.self, from: event.payload)).map { .frame($0) }
        case endedKind:
            return (try? DeviceLinkCodec.decode(TakeoverEndedEvent.self, from: event.payload)).map { .ended($0) }
        case previewKind:
            return (try? DeviceLinkCodec.decode(PreviewImageEvent.self, from: event.payload)).map { .preview($0) }
        default: return nil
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

    public init(maxInFlight: Int = TakeoverWire.maxUnackedFrames) { self.maxInFlight = max(1, maxInFlight) }

    // MARK: - Actions

    public mutating func acknowledge(_ sequence: Int) {
        if sequence > lastAckedSequence { lastAckedSequence = min(sequence, lastSentSequence) }
    }

    public mutating func requestKeyFrame() { needsKeyFrame = true }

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
            RemoteAgentSurfacesRequest(chatID: chatID, includePreviews: includePreviews), timeout: 8.0)
    }

    public func closeRemoteSurface(chatID: UUID, surfaceID: UUID) async throws -> Bool {
        try await call(
            TakeoverWire.capabilityID, "closeSurface",
            RemoteCloseSurfaceRequest(chatID: chatID, surfaceID: surfaceID), timeout: 8.0)
    }

    public func watchPreviews(_ request: PreviewWatchRequest) async throws -> Bool {
        try await call(TakeoverWire.capabilityID, "watchPreviews", request, timeout: 8.0)
    }

    public func subscribePreviewEvents(chatID: UUID? = nil) async -> AsyncStream<PreviewImageEvent> {
        await mapEvents(capability: TakeoverWire.capabilityID, sessionID: chatID) { event in
            guard case .preview(let preview) = TakeoverWire.decode(event) else { return nil }
            return preview
        }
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
        await mapEvents(capability: TakeoverWire.capabilityID, sessionID: takeoverID) { TakeoverWire.decode($0) }
    }
}
