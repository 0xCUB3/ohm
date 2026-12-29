import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import Observation
import OhmCore
import OhmDeviceLink
import QuartzCore
import Synchronization

// MARK: - App-Level Remote Takeover & Surface Models

/// App-level descriptor of an agent tab, used app or simulator running on a paired Mac for a hosted Ask thread.
struct AskRemoteSurface: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case tab
        case app
        case device
    }

    private static let phoneAspect: CGFloat = 9 / 19.5

    let id: UUID
    let kind: Kind
    let title: String
    let siteHost: String?
    let urlString: String?
    let bundleID: String?
    let isWorking: Bool
    let isAgentTab: Bool
    let previewJPEG: Data?
    let symbol: String
    /// A simulator's width over its height, which its card takes the shape of. A tab or window fills any card.
    let aspect: CGFloat?

    /// Whether the system there has a Back button, as only Android does.
    var hasBackButton: Bool { kind == .device && bundleID == "android" }
    /// Whether the chat can let go of it from here.
    var canClose: Bool { isAgentTab || kind != .tab }

    init(_ wire: RemoteAgentSurface) {
        (id, title, urlString, bundleID) = (wire.id, wire.title, wire.urlString, wire.bundleID)
        (isWorking, isAgentTab, previewJPEG) = (wire.isWorking, wire.isAgentTab, wire.previewJPEG)
        switch wire.kind {
        case .tab: (kind, symbol, siteHost, aspect) = (.tab, "globe", wire.siteHost, nil)
        case .app: (kind, symbol, siteHost, aspect) = (.app, "macwindow", wire.siteHost, nil)
        case .device:
            // The viewer names a site or else the title, and a simulator is known by its name.
            (kind, symbol, siteHost) = (.device, Self.deviceSymbol(platform: wire.bundleID, name: wire.title), nil)
            aspect = wire.previewJPEG.flatMap(AskTakeoverDecoder.aspect) ?? Self.phoneAspect
        }
    }

    /// The largest size its picture has in `room`.
    func pictureSize(in room: CGSize) -> CGSize {
        guard let aspect else { return room }
        let width = min(room.width, room.height * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    private static func deviceSymbol(platform: String?, name: String) -> String {
        switch platform {
        case "android": "candybarphone"
        case "watchOS": "applewatch"
        case "tvOS": "appletv"
        case "visionOS": "visionpro"
        default: name.localizedCaseInsensitiveContains("iPad") ? "ipad" : "iphone"
        }
    }
}

/// Identifies a remote Live Page handoff presentation opened by the user on this device.
struct AskTakeoverRequest: Identifiable, Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case approval(approvalID: UUID)
        case surface(surfaceID: UUID)
        case chat
    }

    let id: UUID
    let hostDeviceID: UUID
    let hostName: String
    let chatID: UUID
    let remoteSessionID: UUID
    let target: Target
    let title: String
    let siteHost: String
    let isManualTakeover: Bool
    /// The remote simulator or emulator when opening a `.device` surface.
    let device: AskRemoteSurface?

    init(
        id: UUID = UUID(), hostDeviceID: UUID, hostName: String, chatID: UUID, remoteSessionID: UUID,
        target: Target, title: String, siteHost: String, isManualTakeover: Bool = false,
        device: AskRemoteSurface? = nil
    ) {
        (self.id, self.hostDeviceID, self.hostName, self.chatID) = (id, hostDeviceID, hostName, chatID)
        (self.remoteSessionID, self.target, self.title, self.siteHost) = (remoteSessionID, target, title, siteHost)
        (self.isManualTakeover, self.device) = (isManualTakeover, device)
    }

    fileprivate var wireTarget: TakeoverTargetRef {
        switch target {
        case .approval(let approvalID): .approval(chatID: remoteSessionID, approvalID: approvalID)
        case .surface(let surfaceID): .surface(chatID: remoteSessionID, surfaceID: surfaceID)
        case .chat: .chat(chatID: remoteSessionID)
        }
    }
}

/// Another Mac's screen the person asked to see, and the window they asked in when it is known.
struct AskScreenRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let hostDeviceID: UUID
    let hostName: String
    let windowID: UUID?
}

/// What the viewer shows: a page Ask handed over, or another Mac's screen.
enum AskLiveSession: Identifiable, Equatable, Sendable {
    case handoff(AskTakeoverRequest)
    case screen(AskScreenRequest)

    var id: UUID {
        switch self {
        case .handoff(let request): request.id
        case .screen(let request): request.id
        }
    }
    var hostName: String {
        switch self {
        case .handoff(let request): request.hostName
        case .screen(let request): request.hostName
        }
    }
    var windowID: UUID? { if case .screen(let request) = self { request.windowID } else { nil } }
    var isHandoff: Bool { if case .handoff = self { true } else { false } }
    /// The remote simulator or emulator this session shows, or nil for a tab, app or screen share.
    var remoteDevice: AskRemoteSurface? { if case .handoff(let request) = self { request.device } else { nil } }
    /// Whether this session opens inside the Mac device panel instead of the full-window live overlay.
    var opensInDevicePanel: Bool { remoteDevice != nil }
}

/// A display, window or tab another Mac offers. Its target is good only for the catalog it came with.
struct AskScreenSource: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case display
        case window
        case tab
    }

    private struct DisplayIdentity: Hashable, Sendable {
        let name: String
        let width: Int
        let height: Int
        let builtIn: Bool
    }

    let kind: Kind
    let name: String
    let detail: String
    private var displayIdentity: DisplayIdentity? = nil
    fileprivate let target: ScreenShareTarget
    var id: ScreenShareTarget { target }

    func uniqueMatch(in sources: [Self]) -> Self? {
        let matches = sources.filter {
            guard kind == $0.kind else { return false }
            if kind == .display { return displayIdentity != nil && displayIdentity == $0.displayIdentity }
            return name == $0.name && detail == $0.detail
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func all(in catalog: ScreenShareSourcesResponse) -> [Self] {
        let displays = catalog.displays.filter(\.isMain) + catalog.displays.filter { !$0.isMain }
        let identities = displays.map {
            DisplayIdentity(name: $0.name, width: $0.pixelWidth, height: $0.pixelHeight, builtIn: $0.isBuiltIn)
        }
        let counts = Dictionary(grouping: identities, by: { $0 }).mapValues(\.count)
        return displays.enumerated().map { index, display in
            let pixels = "\(display.pixelWidth) × \(display.pixelHeight)"
            var details = [pixels]
            if display.isMain { details.append(String(localized: "Main")) }
            if display.isBuiltIn { details.append(String(localized: "Built-in")) }
            // Main can move between identical monitors. Neither it nor list order identifies a display.
            let identity = identities[index]
            let unique = !display.name.isEmpty && counts[identity] == 1
            let ordinal = String(localized: "Display \(index + 1)")
            if !unique && !display.name.isEmpty { details.append(ordinal) }
            return Self(
                kind: .display, name: display.name.isEmpty ? ordinal : display.name,
                detail: details.joined(separator: " · "), displayIdentity: unique ? identity : nil,
                target: .display(display.id))
        }
            + catalog.windows.map {
                Self(
                    kind: .window, name: $0.title.isEmpty ? $0.appName : $0.title, detail: $0.appName,
                    target: .window($0.id))
            }
            + catalog.tabs.map {
                Self(
                    kind: .tab, name: $0.title.isEmpty ? $0.siteHost : $0.title,
                    detail: [$0.siteHost, $0.spaceName].filter { !$0.isEmpty }.joined(separator: " · "),
                    target: .tab($0.id))
            }
    }
}

/// Where a live session is. Input goes out only while it is `live`.
enum AskLivePhase: Equatable, Sendable {
    case idle
    case connecting
    case waitingForApproval
    case live
    /// Another source was chosen, and its first picture hasn't come.
    case switching
    case stopped(AskLiveProblem)
}

/// Why nothing shows, and what the person can do about it.
struct AskLiveProblem: Error, Equatable, Sendable {
    // MARK: - Types

    /// A host condition Ohm checks on its own so the session continues without "Try Again".
    enum WaitCondition: Equatable, Sendable {
        case hostLocked
        case hostBusy
        case accessibility
        case screenRecording
    }

    // MARK: - Variables

    let title: String
    var detail: String?
    var symbol = "rectangle.on.rectangle.slash"
    var isRetryable = true
    /// Whether falling back to watch-only mode is useful for this failure (e.g. missing Accessibility).
    var canWatchOnly = false
    /// When set, Ohm polls the host automatically and resumes once cleared.
    var waitCondition: WaitCondition? = nil

    // MARK: - Initializers

    init(
        _ title: String, detail: String? = nil, symbol: String = "rectangle.on.rectangle.slash",
        isRetryable: Bool = true, canWatchOnly: Bool = false, waitCondition: WaitCondition? = nil
    ) {
        (self.title, self.detail, self.symbol, self.isRetryable, self.canWatchOnly, self.waitCondition) = (
            title, detail, symbol, waitCondition == nil ? isRetryable : false, canWatchOnly, waitCondition
        )
    }

    init(_ reason: ScreenShareAvailability, mac: String) {
        switch reason {
        case .disabled:
            self.init(
                String(localized: "Screen Sharing is off on \(mac)"),
                detail: String(
                    localized:
                        "Turn on Allow Screen Sharing for this device in Ohm Settings > Devices on \(mac)."))
        case .unauthorized:
            self.init(
                String(localized: "Screen Sharing isn’t allowed on \(mac)"),
                detail: String(
                    localized:
                        "Check that this device is allowed to view the screen in Ohm Settings > Devices on \(mac)."
                ))
        case .busy:
            self.init(
                String(localized: "\(mac) is already sharing its screen"),
                detail: String(localized: "It will open here automatically once that session ends."),
                symbol: "hourglass", waitCondition: .hostBusy)
        case .locked:
            self.init(
                String(localized: "\(mac) is locked or asleep"),
                detail: String(
                    localized:
                        "macOS hides the lock screen and password prompts from Screen Sharing. Unlock \(mac) there and sharing will continue automatically."
                ),
                symbol: "lock.fill", waitCondition: .hostLocked)
        case .screenRecordingRequired:
            let path = BrowserSystemPermission.screenRecording.settingsPath
            self.init(
                String(localized: "Screen Recording is off on \(mac)"),
                detail: String(
                    localized:
                        "Turn on Ohm in \(path) on \(mac) and reopen Ohm there; this view will reconnect automatically."
                ), symbol: "record.circle", waitCondition: .screenRecording)
        case .accessibilityRequired:
            let path = BrowserSystemPermission.macOSAccessibilityPath
            self.init(
                String(localized: "Accessibility is off on \(mac)"),
                detail: String(
                    localized:
                        "Turn on Ohm in \(path) on \(mac) and control will start automatically."
                ), symbol: "accessibility", canWatchOnly: true, waitCondition: .accessibility)
        case .declined:
            self.init(
                String(localized: "Control was declined on \(mac)"),
                detail: String(localized: "You can watch without controlling, or ask again later."),
                symbol: "hand.raised.fill", canWatchOnly: true)
        case .authenticationFailed:
            self.init(
                String(localized: "Verification wasn’t completed on \(mac)"),
                detail: String(localized: "Someone at \(mac) must approve control with Touch ID or its password."),
                symbol: "hand.raised.fill", canWatchOnly: true)
        case .cancelled:
            self.init(String(localized: "Canceled on \(mac)"), symbol: "xmark.circle")
        case .expired:
            self.init(
                String(localized: "Nobody answered on \(mac)"),
                detail: String(localized: "You can watch without controlling, or ask again when someone is there."),
                symbol: "clock", canWatchOnly: true)
        case .available, .staleCatalog, .targetUnavailable:
            self.init(String(localized: "That isn’t available on \(mac) any more"))
        }
    }

    init(unreachable mac: String, _ error: any Error) {
        self.init(
            String(localized: "Can’t connect to \(mac)"), detail: error.localizedDescription, symbol: "wifi.slash")
    }

    init(_ reason: TakeoverEndReason, session: AskLiveSession) {
        let mac = session.hostName
        if let device = session.remoteDevice {
            switch reason {
            case .permissionRevoked:
                self.init(
                    String(localized: "\(device.title) can’t be viewed on \(mac)"),
                    detail: String(localized: "Permission for this device changed on \(mac)."))
            case .spaceLocked:
                self.init(String(localized: "That Space was locked on \(mac)"), symbol: "lock.fill")
            case .timedOut:
                self.init(String(localized: "\(device.title) timed out"), symbol: "clock")
            case .targetClosed:
                self.init(String(localized: "\(device.title) closed on \(mac)"))
            case .userDone:
                self.init(String(localized: "Done"), symbol: "checkmark.circle", isRetryable: false)
            case .userClosed:
                self.init(String(localized: "Closed"), symbol: "checkmark.circle", isRetryable: false)
            case .hostStopped:
                self.init(String(localized: "Stopped on \(mac)"))
            case .sessionReplaced:
                self.init(String(localized: "Opened on another device"))
            case .disconnected:
                self.init(String(localized: "Lost connection to \(mac)"), symbol: "wifi.slash")
            }
            return
        }
        switch (reason, session.isHandoff) {
        case (.permissionRevoked, false):
            self.init(
                String(localized: "Screen Sharing stopped on \(mac)"),
                detail: String(localized: "Permission for this device changed on \(mac)."))
        case (.spaceLocked, false): self.init(.locked, mac: mac)
        case (.timedOut, false): self.init(String(localized: "Screen Sharing timed out"), symbol: "clock")
        case (.userDone, _): self.init(String(localized: "Done"), symbol: "checkmark.circle", isRetryable: false)
        case (.userClosed, _): self.init(String(localized: "Closed"), symbol: "checkmark.circle", isRetryable: false)
        case (.hostStopped, _): self.init(String(localized: "Stopped on \(mac)"))
        case (.targetClosed, _): self.init(String(localized: "That page or window closed on \(mac)"))
        case (.permissionRevoked, true):
            self.init(String(localized: "Live Page permission was turned off on \(mac)"))
        case (.spaceLocked, true):
            self.init(String(localized: "That Space was locked on \(mac)"), symbol: "lock.fill")
        case (.timedOut, true): self.init(String(localized: "Live Page timed out"), symbol: "clock")
        case (.sessionReplaced, _): self.init(String(localized: "Opened on another device"))
        case (.disconnected, _):
            self.init(String(localized: "Lost connection to \(mac)"), symbol: "wifi.slash")
        }
    }
}

/// App-level input event produced by the Mac/iOS Live Page canvas.
struct AskTakeoverInput: Sendable {
    enum Kind: Sendable {
        case pointerMove
        case pointerDown
        case pointerUp
        case scroll
        case keyDown
        case keyUp
        case text
    }

    let kind: Kind
    var u: Double?
    var v: Double?
    var button: Int?
    var clickCount: Int?
    var deltaX: Double?
    var deltaY: Double?
    var keyCode: UInt16?
    var modifiers: UInt64 = 0
    var text: String?
    /// The origin a saved secret in `text` was chosen for. The other Mac types it nowhere else.
    var secretOrigin: String?
    /// The role inside the focused form that `text` fills. Sent only to hosts advertising `supportsCredentialFill`.
    var secretRole: TakeoverSecretRole?

    /// The other Mac takes the Home key for a simulator's Home button, and ⌘⌫ for an emulator's Back.
    static let deviceHome = press(115)
    static let deviceBack = press(51, modifiers: 8)

    private static func press(_ keyCode: UInt16, modifiers: UInt64 = 0) -> [Self] {
        [.keyDown, .keyUp].map { Self(kind: $0, keyCode: keyCode, modifiers: modifiers) }
    }

    /// This event and the `earlier` one as one, when nothing is lost by it: only the last of several moves counts,
    /// scrolling adds up (tolerating sub-pixel trackpad jitter), and typing goes on.
    fileprivate func merged(after earlier: Self) -> Self? {
        guard kind == earlier.kind, modifiers == earlier.modifiers, button == earlier.button else { return nil }
        switch kind {
        case .pointerMove: return self
        case .scroll:
            let near = { (a: Double?, b: Double?) in
                guard let a, let b else { return a == b }
                return abs(a - b) <= 0.004
            }
            guard near(u, earlier.u), near(v, earlier.v) else { return nil }
            var sum = self
            sum.deltaX = (deltaX ?? 0) + (earlier.deltaX ?? 0)
            sum.deltaY = (deltaY ?? 0) + (earlier.deltaY ?? 0)
            return sum
        case .text:
            guard secretOrigin == nil, earlier.secretOrigin == nil, let text, let before = earlier.text,
                before.utf16.count + text.utf16.count <= AskTakeoverController.batchText
            else { return nil }
            var typed = self
            typed.text = before + text
            return typed
        default: return nil
        }
    }

    fileprivate var wire: TakeoverInputEvent {
        let k: TakeoverInputEvent.Kind =
            switch kind {
            case .pointerMove: .pointerMove
            case .pointerDown: .pointerDown
            case .pointerUp: .pointerUp
            case .scroll: .scroll
            case .keyDown: .keyDown
            case .keyUp: .keyUp
            case .text: .text
            }
        return TakeoverInputEvent(
            kind: k, u: u, v: v, button: button, clickCount: clickCount, deltaX: deltaX, deltaY: deltaY,
            keyCode: keyCode, modifiers: TakeoverModifiers(rawValue: modifiers), text: text,
            secretOrigin: secretOrigin, secretRole: secretRole)
    }
}

// MARK: - Live Picture

/// Reads the stills the other Mac sends: a surface's preview, and a frame its encoder couldn't compress.
enum AskTakeoverDecoder {
    static func decodeJPEG(_ data: Data) -> CGImage? {
        decodeJPEG(data, frame: nil)
    }

    static func decodePreview(_ data: Data, format: PreviewImageFormat) -> CGImage? {
        let expectedUTI = format == .heic ? "public.heic" : "public.jpeg"
        guard data.count <= TakeoverWire.maxPreviewPayloadBytes,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetType(source) as String? == expectedUTI,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...1024).contains(width),
            let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...1024).contains(height)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    @concurrent static func decodeStill(_ frame: TakeoverFrameEvent) async -> CGImage? {
        decodeJPEG(frame.payload, frame: frame)
    }

    /// A still's width over its height, read without decoding it.
    static func aspect(of data: Data) -> CGFloat? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
            let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height)
        else { return nil }
        return CGFloat(width) / CGFloat(height)
    }

    private static func decodeJPEG(_ data: Data, frame: TakeoverFrameEvent?) -> CGImage? {
        guard data.count <= TakeoverWire.maxFramePayloadBytes,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.jpeg",
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
            let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
            frame == nil || (frame?.width == width && frame?.height == height)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// Where incoming frames are drawn. Compressed H.264 goes to the display layer as it arrived, so the media engine
/// decodes it and the window server composites it: no pixel is copied, converted or handed to SwiftUI.
@MainActor
final class AskLivePicture {
    // MARK: - Static Variables

    private static let moveKey = "move"

    // MARK: - Variables

    let layer = CALayer()
    private let still = CALayer()
    private nonisolated(unsafe) let video = AVSampleBufferDisplayLayer()
    private let fastState = Mutex(
        (
            format: nil as CMVideoFormatDescription?,
            codec: MediaCodec.h264,
            paramSets: [] as [Data],
            needsKey: true
        ))
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    private var lastSequence = 0
    /// Whether what comes next can't be decoded without a key frame.
    private(set) var needsKeyFrame = true

    // MARK: - Initializers

    init() {
        still.contentsGravity = .resize
        video.videoGravity = .resize
        // A still lies under the video, which covers it once its own first frame is decoded.
        for sublayer in [still, video] { layer.addSublayer(sublayer) }
    }

    // MARK: - Actions

    /// Lays the picture out at `rect` of its view, at once or over `duration`.
    func place(in rect: CGRect, over duration: TimeInterval = 0) {
        guard layer.frame != rect else { return }
        let shown = layer.presentation()?.frame ?? layer.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: Self.moveKey)
        layer.frame = rect
        (still.frame, video.frame) = (layer.bounds, layer.bounds)
        CATransaction.commit()
        guard duration > 0, shown.width > 0, shown.height > 0, rect.width > 0, rect.height > 0 else { return }
        // The video has its new size already and only its layer moves, since a video resized as it plays jumps.
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = CATransform3DConcat(
            CATransform3DMakeScale(shown.width / rect.width, shown.height / rect.height, 1),
            CATransform3DMakeTranslation(shown.midX - rect.midX, shown.midY - rect.midY, 0))
        move.duration = duration
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(move, forKey: Self.moveKey)
    }

    /// Admit stills and video in wire order, including while a still is being decoded.
    func accept(_ frame: TakeoverFrameEvent) -> Bool {
        guard frame.follows(lastSequence) else {
            needsKeyFrame = true
            return false
        }
        let (next, overflow) = lastSequence.addingReportingOverflow(1)
        if overflow || next != frame.sequence || frame.encoding == .jpeg { needsKeyFrame = true }
        lastSequence = frame.sequence
        return true
    }

    /// Also check on heartbeat, since an asynchronous failure can follow the last frame on an idle screen.
    @discardableResult
    func recoverRenderer() -> Bool {
        let renderer = video.sampleBufferRenderer
        guard renderer.status == .failed || renderer.requiresFlushToResumeDecoding else { return false }
        renderer.flush()
        needsKeyFrame = true
        return true
    }

    /// Queue only complete dependency chains. A failed enqueue leaves the decoder waiting for an IDR.
    func show(_ frame: TakeoverFrameEvent) -> Bool {
        recoverRenderer()
        let renderer = video.sampleBufferRenderer
        let decodable = frame.isKeyFrame || !needsKeyFrame
        needsKeyFrame = true
        guard decodable, renderer.isReadyForMoreMediaData, frame.hasValidAVCC else { return false }
        if let sps = frame.sps, let pps = frame.pps, parameterSets != [sps, pps] {
            guard let made = try? CMVideoFormatDescription(h264ParameterSets: [sps, pps], nalUnitHeaderLength: 4)
            else { return false }
            if format != nil { renderer.flush() }
            (format, parameterSets) = (made, [sps, pps])
        }
        guard let format, format.dimensions.width == frame.width, format.dimensions.height == frame.height,
            let sample = Self.sample(of: frame, format: format), renderer.isReadyForMoreMediaData
        else { return false }
        renderer.enqueue(sample)
        needsKeyFrame = false
        return true
    }

    func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        still.contents = image
        CATransaction.commit()
        video.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        needsKeyFrame = true
    }

    /// Direct off-main-actor decode & display into `AVSampleBufferDisplayLayer` with `displayImmediately = true`.
    /// Zero `@MainActor` hop, zero pixel copy, zero SwiftUI invalidation, zero rAF queueing.
    nonisolated func showFast(_ frame: MediaFrame) -> Bool {
        let renderer = video.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            fastState.withLock { $0.needsKey = true }
        }
        guard renderer.isReadyForMoreMediaData else { return false }
        let format: CMVideoFormatDescription? = fastState.withLock { state in
            if !frame.isKeyFrame && state.needsKey { return nil }
            if !frame.parameterSets.isEmpty,
                state.paramSets != frame.parameterSets || state.codec != frame.codec || state.format == nil
            {
                let created: CMVideoFormatDescription?
                if frame.codec == .hevc, frame.parameterSets.count >= 3 {
                    created = try? CMVideoFormatDescription(
                        hevcParameterSets: frame.parameterSets, nalUnitHeaderLength: 4)
                } else if frame.codec == .h264, frame.parameterSets.count >= 2 {
                    created = try? CMVideoFormatDescription(
                        h264ParameterSets: frame.parameterSets, nalUnitHeaderLength: 4)
                } else {
                    created = nil
                }
                guard let created else {
                    state.needsKey = true
                    return nil
                }
                if state.format != nil { renderer.flush() }
                state.format = created
                state.codec = frame.codec
                state.paramSets = frame.parameterSets
            }
            guard let active = state.format,
                active.dimensions.width == frame.width, active.dimensions.height == frame.height
            else {
                state.needsKey = true
                return nil
            }
            state.needsKey = false
            return active
        }
        guard let format,
            let sample = Self.sample(of: frame.payload, isKeyFrame: frame.isKeyFrame, format: format)
        else {
            fastState.withLock { $0.needsKey = true }
            return false
        }
        renderer.enqueue(sample)
        return true
    }

    /// Takes the picture off the screen, so nothing old stays there.
    func clear() {
        still.contents = nil
        video.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        (format, parameterSets, lastSequence, needsKeyFrame) = (nil, [], 0, true)
        fastState.withLock { $0 = (nil, .h264, [], true) }
    }

    /// Wraps the bytes that came over the link without copying them. CoreMedia lets go of them on a thread of its own.
    nonisolated private static func sample(of payload: Data, isKeyFrame: Bool, format: CMVideoFormatDescription)
        -> CMSampleBuffer?
    {
        let bytes = payload as NSData
        guard bytes.length > 0,
            let block = try? CMBlockBuffer(
                buffer: UnsafeMutableRawBufferPointer(
                    start: UnsafeMutableRawPointer(mutating: bytes.bytes), count: bytes.length),
                deallocator: { _, _ in withExtendedLifetime(bytes) {} }),
            let sample = try? CMSampleBuffer(
                dataBuffer: block, formatDescription: format, numSamples: 1,
                sampleTimings: [
                    CMSampleTimingInfo(
                        duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                        decodeTimeStamp: .invalid)
                ], sampleSizes: [bytes.length])
        else { return nil }
        sample.sampleAttachments[0][.displayImmediately] = true
        if !isKeyFrame { sample.sampleAttachments[0][.notSync] = true }
        return sample
    }

    nonisolated private static func sample(of frame: TakeoverFrameEvent, format: CMVideoFormatDescription)
        -> CMSampleBuffer?
    {
        sample(of: frame.payload, isKeyFrame: frame.isKeyFrame, format: format)
    }
}

struct AskViewerInputGate {
    // gdp: law Ordinary input requires a live control session: result implies (live && connected && controlling)
    // gdp: law Only Watch immediately blocks commands: relinquishing implies !result
    // gdp: law Reconnecting blocks input: reconnecting implies !result
    // gdp: law Stale pictures block input: !currentPicture implies !result
    // gdp: law Terminal sessions block input: !live implies !result
    // gdp: law Fresh authorized control works: (live && connected && controlling && !relinquishing && !reconnecting && currentPicture) implies result
    func allowsInput(
        live: Bool, connected: Bool, controlling: Bool, relinquishing: Bool, reconnecting: Bool, currentPicture: Bool
    ) -> Bool {
        return live && connected && controlling && !relinquishing && !reconnecting && currentPicture
    }
}

// MARK: - Live Session Controller

/// Runs the one live session this device has, a page Ask handed over or another Mac's screen, and keeps the remote
/// surfaces Ask's chats show.
///
/// Frames go straight to `picture`. What SwiftUI observes changes only when the session does, never with a frame.
@Observable
@MainActor
final class AskTakeoverController {
    // MARK: - Types

    struct PreviewSnapshot {
        let contentKey: String
        let width: Int
        let height: Int
        let requestedWidth: Int
        let requestedHeight: Int
        let image: CGImage
        let data: Data
    }

    private struct PreviewInterestKey: Hashable {
        let threadID: UUID
        let surfaceID: UUID
    }

    private struct PreviewInterest: Equatable {
        let hostDeviceID: UUID
        let remoteSessionID: UUID
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private struct ThreadSurfaceState {
        let hostDeviceID: UUID
        let remoteSessionID: UUID
        var surfaces: [AskRemoteSurface]
    }

    private struct WireSize: Equatable {
        let width: Int
        let height: Int
    }

    private struct Owner: Equatable {
        let sessionID: UUID
        let windowID: UUID
    }

    /// Key and button presses the other Mac has and no release for yet.
    private struct HeldInputs {
        var keys: Set<UInt16> = []
        var buttons: Set<Int> = []
        var u: Double?
        var v: Double?

        /// Whether `input` may go out. A release without its press may not.
        mutating func take(_ input: AskTakeoverInput) -> Bool {
            if let u = input.u, let v = input.v { (self.u, self.v) = (u, v) }
            switch input.kind {
            case .keyDown: input.keyCode.map { _ = keys.insert($0) }
            case .keyUp: return input.keyCode.map { keys.remove($0) != nil } ?? false
            case .pointerDown: buttons.insert(input.button ?? 0)
            case .pointerUp: return buttons.remove(input.button ?? 0) != nil
            case .pointerMove, .scroll, .text: break
            }
            return true
        }

        var releases: [AskTakeoverInput] {
            keys.map { AskTakeoverInput(kind: .keyUp, keyCode: $0) }
                + buttons.map { AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: $0, clickCount: 1) }
        }
    }

    /// Filters pasteboard items so passwords and other concealed entries are never sent over Screen Sharing.
    enum Clipboard {
        static let concealedTypes: Set<String> = [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "com.agilebits.onepassword",
            "com.apple.uikit.pasteboard.sensitive",
        ]

        static func isConcealed(types: some Sequence<String>) -> Bool {
            types.contains { concealedTypes.contains($0) }
        }
    }

    /// Track presses handed to the link separately from gestures still queued locally.
    struct InputQueue {
        private var sent = HeldInputs()
        private var pending: [AskTakeoverInput] = []
        private var residual: AskTakeoverInput?
        var isEmpty: Bool { pending.isEmpty }
        var hasDiscretePending: Bool {
            pending.contains { $0.kind != .pointerMove && $0.kind != .scroll }
        }

        mutating func append(_ input: AskTakeoverInput) {
            var input = input
            if input.kind == .scroll {
                var total = residual.flatMap { input.merged(after: $0) } ?? input
                let x = total.deltaX ?? 0
                let y = total.deltaY ?? 0
                let dx = x.rounded(.towardZero)
                let dy = y.rounded(.towardZero)
                (total.deltaX, total.deltaY) = (x - dx, y - dy)
                residual = total
                guard dx != 0 || dy != 0 else { return }
                (input.deltaX, input.deltaY) = (dx, dy)
            } else {
                residual = nil
            }
            if let last = pending.last, let merged = input.merged(after: last) {
                pending[pending.count - 1] = merged
            } else {
                pending.append(input)
            }
        }

        mutating func relinquishControl() {
            residual = nil
            pending = sent.releases
        }

        mutating func takeBatch(desktop: Bool) -> [TakeoverInputEvent]? {
            var (count, text) = (0, 0)
            for input in pending.prefix(AskTakeoverController.batchEvents) {
                text += input.text?.utf16.count ?? 0
                if count > 0, text > AskTakeoverController.batchText { break }
                _ = sent.take(input)
                count += 1
                if desktop && input.wire.endsDesktopBatch { break }
            }
            guard count > 0 else { return nil }
            defer { pending.removeFirst(count) }
            return pending.prefix(count).map(\.wire)
        }
    }

    // MARK: - Static Variables

    /// What the host takes in one update.
    nonisolated private static let batchEvents = 64
    nonisolated fileprivate static let batchText = 4_000
    /// More than this would keep the other Mac typing for a long time.
    private static let longestText = 20_000
    /// The largest picture a host sends.
    private static let largestPicture = CGSize(width: 3_840, height: 2_560)
    /// Per-frame coalescing window for continuous pointer moves and scrolls while input is flowing.
    private static let continuousCoalesce: Duration = .milliseconds(8)
    /// Quiet reconnect schedule for transient network drops before showing an error screen.
    private static let reconnectDelays: [Duration] = [.milliseconds(300), .milliseconds(800), .seconds(2)]
    private final class FastMetaBox: Sendable {
        private let state = Mutex((shown: false, width: 0, height: 0, generation: 0, focused: false))
        func record(_ frame: MediaFrame) -> (Int, Int, Int, Bool)? {
            state.withLock { meta in
                let gen = Int(frame.geometryGeneration)
                guard
                    !meta.shown || meta.width != frame.width || meta.height != frame.height
                        || meta.generation != gen || meta.focused != frame.textInputFocused
                else { return nil }
                meta = (true, frame.width, frame.height, gen, frame.textInputFocused)
                return (frame.width, frame.height, gen, frame.textInputFocused)
            }
        }
        func reset() { state.withLock { $0 = (false, 0, 0, 0, false) } }
    }

    private static let viewerMaxFPS = 120
    private let fastMeta = FastMetaBox()
    private static var startsInControl: Bool {
        #if os(macOS)
            true
        #else
            false
        #endif
    }

    // MARK: - Variables

    /// The Mac whose screen the person asked for, until they are done with it.
    private(set) var screenRequest: AskScreenRequest?
    /// Counts the times the person asked again for the screen that is up already.
    private(set) var returnRequests = 0
    private(set) var phase = AskLivePhase.idle
    private(set) var isControlling = false
    /// A delayed key belongs only to the uninterrupted stretch of Control in which it went down.
    @ObservationIgnored private(set) var inputGeneration: UInt64 = 0
    private(set) var isReconnecting = false
    private(set) var isWaitingApproval = false
    private(set) var textInputFocused = false
    /// Where the field with the focus is on the picture, from 0 to 1 each way.
    private(set) var textInputPoint: CGPoint?
    /// The focused field's bounds on the picture, from 0 to 1 each way.
    private(set) var textInputRect: CGRect?
    /// What kind of field has the focus, or nil when none or an older host doesn't say.
    private(set) var textInputKind: TakeoverFieldKind?
    /// Whether the focused field's form contains a visible editable username / password field.
    private(set) var textInputHasUsername = false
    private(set) var textInputHasPassword = false
    /// True when macOS secure input blocks typing into a non-page field on the host.
    private(set) var textInputBlocked = false
    /// True when the host supports role-targeted form filling and exact-origin re-checking.
    private(set) var supportsCredentialFill = false
    /// The site a handed over page or shared browser tab is on now, which moves on as a sign-in does.
    private(set) var siteHost: String?
    /// Its whole origin, or nil when the other Mac's Ohm is too old to say or the target isn't a browser page.
    private(set) var siteOrigin: String?
    private(set) var hasPicture = false
    /// The picture's own size, in pixels.
    private(set) var pictureSize = CGSize(width: 1280, height: 800)
    /// The size what it shows has on the other Mac, in points.
    private(set) var remoteSize = CGSize(width: 1280, height: 800)
    private(set) var sources: [AskScreenSource] = []
    private(set) var source: AskScreenSource?
    /// Something to tell the person for a moment while the session goes on.
    private(set) var notice: String?
    /// True when the host only offered browser tabs because Screen Recording is off there.
    private(set) var hostScreenRecordingMissing = false
    private var owner: Owner?
    private var surfaceStateByThread: [UUID: ThreadSurfaceState] = [:]
    /// Per-host advertisement of whether Remote Live Page is enabled for this device (`nil` until reported).
    private(set) var hostAllowsRemoteTakeover: [UUID: Bool] = [:]
    /// Per-host preview stream capability (`false` only once an older host rejects `watchPreviews`).
    private var hostSupportsPreviewStream: [UUID: Bool] = [:]
    private var previewSnapshots: [PreviewInterestKey: PreviewSnapshot] = [:]
    @ObservationIgnored private var previewInterests: [PreviewInterestKey: PreviewInterest] = [:]
    @ObservationIgnored private var previewSyncTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var previewStreamTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var previewHeartbeatTasks: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored let picture = AskLivePicture()
    @ObservationIgnored private let bridge: OhmDeviceLinkBridge
    @ObservationIgnored private var refreshGenerationByThread: [UUID: UInt64] = [:]
    @ObservationIgnored private var session: AskLiveSession?
    @ObservationIgnored private var takeoverID: UUID?
    @ObservationIgnored private var grantID: UUID?
    @ObservationIgnored private var catalogID: UUID?
    @ObservationIgnored private var canControl = true
    private var generation = 0
    /// Frames before this one show the source the person left.
    @ObservationIgnored private var firstGeneration = 0
    /// The new source's generation, once the other Mac said it switched.
    @ObservationIgnored private var awaitedGeneration: Int?
    private var shownGeneration = 0
    @ObservationIgnored private var lastSequence = 0
    /// Tells a still that was decoded too late from the newest frame.
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private(set) var lastPictureAt: ContinuousClock.Instant?
    @ObservationIgnored private var latestStill: TakeoverFrameEvent?
    @ObservationIgnored private var decodingStill = false
    @ObservationIgnored private var viewport = CGSize(width: 1440, height: 900)
    /// The size the other Mac was last asked for, and nil before a stream is open.
    @ObservationIgnored private var sentSize: WireSize?
    @ObservationIgnored private var held = HeldInputs()
    @ObservationIgnored private var pending = InputQueue()
    private var downgrading: Task<Void, Never>?
    @ObservationIgnored private var wantsExplicitControl = false
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var switching: Task<Void, Never>?
    @ObservationIgnored private var resizing: Task<Void, Never>?
    private(set) var refreshing = false
    @ObservationIgnored private var pictureDeadline: Task<Void, Never>?
    @ObservationIgnored private var acknowledging: Task<Void, Never>?
    @ObservationIgnored private var credits = TakeoverWire.maxUnackedFrames
    @ObservationIgnored private var ackSent = 0
    @ObservationIgnored private var keyFrameRequested = false
    @ObservationIgnored private var noticing: Task<Void, Never>?
    @ObservationIgnored private var waitingToResume: Task<Void, Never>?
    @ObservationIgnored private var focusPoll: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectAttempts = 0
    @ObservationIgnored private var coalescing = false

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge) { self.bridge = bridge }

    // MARK: - Actions - Remote Agent Surfaces

    func allowsRemoteTakeover(on hostDeviceID: UUID?) -> Bool {
        guard let hostDeviceID else { return false }
        return hostAllowsRemoteTakeover[hostDeviceID] ?? true
    }

    func supportsPreviewStream(on hostDeviceID: UUID?) -> Bool {
        guard let hostDeviceID else { return false }
        return hostSupportsPreviewStream[hostDeviceID] ?? true
    }

    func previewSnapshot(for surfaceID: UUID, in threadID: UUID) -> PreviewSnapshot? {
        previewSnapshots[PreviewInterestKey(threadID: threadID, surfaceID: surfaceID)]
    }

    func previewData(for surfaceID: UUID, in threadID: UUID) -> Data? {
        previewSnapshots[PreviewInterestKey(threadID: threadID, surfaceID: surfaceID)]?.data
    }

    func setPreviewInterest(
        for surfaceID: UUID, in threadID: UUID, hostDeviceID: UUID, remoteSessionID: UUID,
        pixelWidth: Int, pixelHeight: Int
    ) {
        guard allowsRemoteTakeover(on: hostDeviceID), supportsPreviewStream(on: hostDeviceID) else { return }
        let key = PreviewInterestKey(threadID: threadID, surfaceID: surfaceID)
        let clampedW = max(64, min(1024, pixelWidth))
        let clampedH = max(64, min(1024, pixelHeight))
        let next = PreviewInterest(
            hostDeviceID: hostDeviceID, remoteSessionID: remoteSessionID, pixelWidth: clampedW, pixelHeight: clampedH)
        guard previewInterests[key] != next else { return }
        previewInterests[key] = next
        schedulePreviewSync(forHost: hostDeviceID, chatID: remoteSessionID)
    }

    func removePreviewInterest(for surfaceID: UUID, in threadID: UUID) {
        let key = PreviewInterestKey(threadID: threadID, surfaceID: surfaceID)
        guard let removed = previewInterests.removeValue(forKey: key) else { return }
        previewSnapshots.removeValue(forKey: key)
        schedulePreviewSync(forHost: removed.hostDeviceID, chatID: removed.remoteSessionID)
    }

    func applyPreviewEvent(_ event: PreviewImageEvent, on hostDeviceID: UUID) async {
        let matches = previewInterests.filter {
            $0.value.hostDeviceID == hostDeviceID && $0.value.remoteSessionID == event.chatID
                && $0.key.surfaceID == event.surfaceID
        }
        guard !matches.isEmpty else { return }
        if matches.allSatisfy({ previewSnapshots[$0.key]?.contentKey == event.contentKey }) { return }
        let decoded = await Task.detached(priority: .utility) {
            AskTakeoverDecoder.decodePreview(event.payload, format: event.format)
        }.value
        guard let decoded else { return }
        for (key, matched) in matches where previewInterests[key] != nil {
            let liveMatches = previewInterests[key] == matched
            previewSnapshots[key] = PreviewSnapshot(
                contentKey: event.contentKey, width: event.width, height: event.height,
                requestedWidth: liveMatches ? matched.pixelWidth : 0,
                requestedHeight: liveMatches ? matched.pixelHeight : 0,
                image: decoded, data: event.payload)
        }
    }

    private func schedulePreviewSync(forHost hostDeviceID: UUID, chatID: UUID) {
        let taskKey = chatID
        previewSyncTasks[taskKey]?.cancel()
        previewSyncTasks[taskKey] = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            guard let self else { return }
            self.previewSyncTasks[taskKey] = nil
            await self.sendPreviewInterests(forHost: hostDeviceID, chatID: chatID)
        }
    }

    private func sendPreviewInterests(forHost hostDeviceID: UUID, chatID: UUID) async {
        guard supportsPreviewStream(on: hostDeviceID), allowsRemoteTakeover(on: hostDeviceID) else { return }
        let entries = previewInterests.compactMap { key, interest -> PreviewWatchEntry? in
            guard interest.hostDeviceID == hostDeviceID, interest.remoteSessionID == chatID else { return nil }
            let existing = previewSnapshots[key]
            let knownKey =
                (existing?.requestedWidth == interest.pixelWidth && existing?.requestedHeight == interest.pixelHeight)
                ? existing?.contentKey : nil
            return PreviewWatchEntry(
                surfaceID: key.surfaceID, pixelWidth: interest.pixelWidth, pixelHeight: interest.pixelHeight,
                knownKey: knownKey, preferredFormat: .jpeg)
        }
        if !entries.isEmpty {
            await ensurePreviewStream(forHost: hostDeviceID)
            ensurePreviewHeartbeat(forHost: hostDeviceID)
        } else {
            stopPreviewStreamIfIdle(forHost: hostDeviceID)
        }
        do {
            _ = try await bridge.watchPreviews(PreviewWatchRequest(chatID: chatID, entries: entries), on: hostDeviceID)
        } catch {
            if Self.isUnknownTakeoverMethodError(error) {
                hostSupportsPreviewStream[hostDeviceID] = false
                stopPreviewStream(forHost: hostDeviceID)
            } else if Self.isRemoteTakeoverDisabledError(error) {
                setHostAllowsRemoteTakeover(false, for: hostDeviceID)
            }
        }
    }

    private func ensurePreviewStream(forHost hostDeviceID: UUID) async {
        guard previewStreamTasks[hostDeviceID] == nil else { return }
        guard let stream = try? await bridge.subscribePreviewEvents(on: hostDeviceID) else { return }
        guard previewStreamTasks[hostDeviceID] == nil,
            previewInterests.values.contains(where: { $0.hostDeviceID == hostDeviceID })
        else { return }
        previewStreamTasks[hostDeviceID] = Task { [weak self] in
            guard let self else { return }
            for await event in stream {
                guard !Task.isCancelled else { break }
                await self.applyPreviewEvent(event, on: hostDeviceID)
            }
            self.previewStreamTasks[hostDeviceID] = nil
        }
    }

    private func ensurePreviewHeartbeat(forHost hostDeviceID: UUID) {
        guard previewHeartbeatTasks[hostDeviceID] == nil else { return }
        previewHeartbeatTasks[hostDeviceID] = Task { [weak self] in
            while let self, !Task.isCancelled {
                do { try await Task.sleep(for: TakeoverWire.previewHeartbeatInterval) } catch { break }
                let chats = Set(
                    self.previewInterests.values.filter { $0.hostDeviceID == hostDeviceID }.map(\.remoteSessionID))
                guard !chats.isEmpty else { break }
                for chatID in chats {
                    await self.sendPreviewInterests(forHost: hostDeviceID, chatID: chatID)
                }
            }
            self?.previewHeartbeatTasks[hostDeviceID] = nil
        }
    }

    private func stopPreviewStreamIfIdle(forHost hostDeviceID: UUID) {
        let stillWatching = previewInterests.values.contains { $0.hostDeviceID == hostDeviceID }
        guard !stillWatching else { return }
        stopPreviewStream(forHost: hostDeviceID)
    }

    private func stopPreviewStream(forHost hostDeviceID: UUID) {
        previewStreamTasks.removeValue(forKey: hostDeviceID)?.cancel()
        previewHeartbeatTasks.removeValue(forKey: hostDeviceID)?.cancel()
    }

    private static func isUnknownTakeoverMethodError(_ error: Error) -> Bool {
        error.localizedDescription.localizedCaseInsensitiveContains("Unknown takeover method")
    }

    func setHostAllowsRemoteTakeover(_ allowed: Bool?, for hostDeviceID: UUID) {
        if let allowed {
            hostAllowsRemoteTakeover[hostDeviceID] = allowed
            if !allowed {
                surfaceStateByThread = surfaceStateByThread.filter { $0.value.hostDeviceID != hostDeviceID }
                let droppedKeys = previewInterests.filter { $0.value.hostDeviceID == hostDeviceID }.map(\.key)
                for key in droppedKeys {
                    previewInterests.removeValue(forKey: key)
                    previewSnapshots.removeValue(forKey: key)
                }
                stopPreviewStream(forHost: hostDeviceID)
            }
        } else {
            hostAllowsRemoteTakeover.removeValue(forKey: hostDeviceID)
        }
    }

    private static func isRemoteTakeoverDisabledError(_ error: Error) -> Bool {
        error.localizedDescription.localizedCaseInsensitiveContains("Remote Live Page is off")
    }

    func surfaces(for threadID: UUID) -> [AskRemoteSurface] { surfaceStateByThread[threadID]?.surfaces ?? [] }

    func surfaces(for threadID: UUID, hostDeviceID: UUID?, remoteSessionID: UUID?) -> [AskRemoteSurface] {
        guard let hostDeviceID, let remoteSessionID, allowsRemoteTakeover(on: hostDeviceID),
            let state = surfaceStateByThread[threadID],
            state.hostDeviceID == hostDeviceID, state.remoteSessionID == remoteSessionID
        else { return [] }
        return state.surfaces
    }

    @discardableResult
    func refreshSurfaces(
        for threadID: UUID, remoteSessionID: UUID, hostDeviceID: UUID, includePreviews: Bool = true
    ) async -> Bool {
        guard allowsRemoteTakeover(on: hostDeviceID) else {
            surfaceStateByThread[threadID] = nil
            return false
        }
        let generation = nextRefreshGeneration(for: threadID)
        if let existing = surfaceStateByThread[threadID],
            existing.hostDeviceID != hostDeviceID || existing.remoteSessionID != remoteSessionID
        {
            surfaceStateByThread[threadID] = nil
        }
        do {
            let wire = try await bridge.remoteSurfaces(
                chatID: remoteSessionID, on: hostDeviceID, includePreviews: includePreviews)
            guard !Task.isCancelled, refreshGenerationByThread[threadID] == generation else { return false }
            hostAllowsRemoteTakeover[hostDeviceID] = true
            let nextSurfaces = wire.map(AskRemoteSurface.init)
            let validIDs = Set(nextSurfaces.map(\.id))
            let droppedKeys = previewSnapshots.keys.filter {
                $0.threadID == threadID && !validIDs.contains($0.surfaceID)
            }
            for key in droppedKeys {
                previewSnapshots.removeValue(forKey: key)
                previewInterests.removeValue(forKey: key)
            }
            surfaceStateByThread[threadID] = ThreadSurfaceState(
                hostDeviceID: hostDeviceID, remoteSessionID: remoteSessionID,
                surfaces: nextSurfaces)
            if !droppedKeys.isEmpty {
                schedulePreviewSync(forHost: hostDeviceID, chatID: remoteSessionID)
            }
            return true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                refreshGenerationByThread[threadID] == generation
            else { return false }
            if Self.isRemoteTakeoverDisabledError(error) { setHostAllowsRemoteTakeover(false, for: hostDeviceID) }
            surfaceStateByThread[threadID] = nil
            return false
        }
    }

    func closeSurface(_ surfaceID: UUID, in threadID: UUID, remoteSessionID: UUID, hostDeviceID: UUID) async {
        _ = nextRefreshGeneration(for: threadID)
        if var state = surfaceStateByThread[threadID],
            state.hostDeviceID == hostDeviceID, state.remoteSessionID == remoteSessionID
        {
            state.surfaces.removeAll { $0.id == surfaceID }
            surfaceStateByThread[threadID] = state.surfaces.isEmpty ? nil : state
        }
        removePreviewInterest(for: surfaceID, in: threadID)
        let closed =
            (try? await bridge.closeRemoteSurface(chatID: remoteSessionID, surfaceID: surfaceID, on: hostDeviceID))
            ?? false
        if !closed {
            _ = await refreshSurfaces(
                for: threadID, remoteSessionID: remoteSessionID, hostDeviceID: hostDeviceID, includePreviews: false)
        }
    }

    func clearSurfaces(for threadID: UUID) {
        _ = nextRefreshGeneration(for: threadID)
        let removed = surfaceStateByThread.removeValue(forKey: threadID)
        let droppedKeys = Set(previewSnapshots.keys.filter { $0.threadID == threadID })
            .union(previewInterests.keys.filter { $0.threadID == threadID })
        for key in droppedKeys {
            previewSnapshots.removeValue(forKey: key)
            previewInterests.removeValue(forKey: key)
        }
        if let removed {
            schedulePreviewSync(forHost: removed.hostDeviceID, chatID: removed.remoteSessionID)
        }
    }

    private func nextRefreshGeneration(for threadID: UUID) -> UInt64 {
        let next = (refreshGenerationByThread[threadID] ?? 0) &+ 1
        refreshGenerationByThread[threadID] = next
        return next
    }

    // MARK: - Actions - 2FA Code Handoff

    /// Sends a 2FA code directly to the host Mac without storing or logging it.
    func submitOneTimeCode(
        _ code: String, chatID: UUID, approvalID: UUID, hostDeviceID: UUID
    ) async -> (accepted: Bool, errorMessage: String?) {
        do {
            let r = try await bridge.submitTakeoverCode(
                TakeoverSubmitCodeRequest(chatID: chatID, approvalID: approvalID, code: code), on: hostDeviceID)
            return (r.accepted, r.errorMessage)
        } catch { return (false, error.localizedDescription) }
    }

    // MARK: - Actions - Presentation

    /// Shows the screen of Mac `id` in window `windowID`, or in the one in front when that isn't known.
    func viewScreen(of id: UUID, named name: String, in windowID: UUID?) {
        if let screenRequest, screenRequest.hostDeviceID == id, owner?.sessionID == screenRequest.id {
            if case .stopped = phase { retry() }
            returnRequests &+= 1
            return
        }
        let request = AskScreenRequest(hostDeviceID: id, hostName: name, windowID: windowID)
        screenRequest = request
        // With no window to take it, it must not come up in one opened much later.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, screenRequest?.id == request.id, owner?.sessionID != request.id else { return }
            screenRequest = nil
        }
    }

    /// Gives `session` to window `windowID` unless another window has it or was asked for it.
    func claim(_ session: AskLiveSession, for windowID: UUID, isInFront: Bool) {
        guard owner?.sessionID != session.id, session.windowID.map({ $0 == windowID }) ?? isInFront else { return }
        owner = Owner(sessionID: session.id, windowID: windowID)
    }

    func isShowing(_ session: AskLiveSession, in windowID: UUID) -> Bool {
        owner == Owner(sessionID: session.id, windowID: windowID)
    }

    /// Ends screen sharing for good, wherever it shows.
    func dismissScreen(_ sessionID: UUID) {
        if screenRequest?.id == sessionID { screenRequest = nil }
        if owner?.sessionID == sessionID { owner = nil }
        if session?.id == sessionID { end() }
    }

    // MARK: - Actions - Session

    func start(_ session: AskLiveSession) {
        guard self.session?.id != session.id else { return }
        begin(session, controls: session.isHandoff || Self.startsInControl)
    }

    func retry() {
        guard let session else { return }
        begin(session, controls: isControlling, resuming: source, explicitControl: wantsExplicitControl)
    }

    func watchOnly() {
        guard let session else { return }
        begin(session, controls: false, resuming: source, explicitControl: false)
    }

    /// Ends session `id` if it is still the one that runs, and answers whether the other Mac heard.
    @discardableResult
    func stop(_ id: UUID, personDone: Bool = false) async -> Bool {
        guard session?.id == id else { return false }
        return await end(personDone: personDone).value
    }

    /// Takes the other Mac's pointer and keyboard, or only watches. Control nobody there allowed yet is asked for.
    func setControlling(_ controls: Bool) {
        guard let session, controls != isControlling, downgrading == nil else { return }
        guard controls else {
            releaseInputs(discardPending: true)
            downgrading = Task { [weak self] in
                guard let self else { return }
                await sending?.value
                guard !Task.isCancelled else { return }
                await switching?.value
                guard !Task.isCancelled else { return }
                if case .screen(let screen) = session {
                    guard let takeoverID, let grantID, let catalogID, let source else {
                        return begin(session, controls: false)
                    }
                    let request = ScreenShareSwitchRequest(
                        takeoverID: takeoverID, geometryGeneration: generation, grantID: grantID,
                        catalogID: catalogID, target: source.target, relinquishControl: true)
                    let reply = try? await bridge.switchScreenShare(on: screen.hostDeviceID, request: request)
                    guard !Task.isCancelled, self.takeoverID == takeoverID else { return }
                    guard reply?.mode == .view else {
                        isControlling = false
                        return fail(AskLiveProblem(.disconnected, session: session), in: session)
                    }
                }
                isControlling = false
                downgrading = nil
            }
            return
        }
        if session.isHandoff {
            guard canControl else {
                return tell(String(localized: "To control \(session.hostName), allow Accessibility for Ohm there."))
            }
            isControlling = true
        } else {
            // Explicitly request control on the host so missing Accessibility triggers the guided prompt there.
            begin(session, controls: true, resuming: source, explicitControl: true)
        }
    }

    /// Asks for a picture fit for `size` pixels, once the view stops changing size.
    func setViewport(_ size: CGSize) {
        guard size.width >= 1, size.height >= 1, size != viewport else { return }
        viewport = size
        resizing?.cancel()
        resizing = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil, let self else { return }
            resizing = nil
            await send()
        }
    }

    /// Asks for a whole picture again, as after the app was away.
    func refresh() { Task { await send(needsKeyFrame: true) } }

    private func begin(
        _ session: AskLiveSession, controls: Bool, resuming: AskScreenSource? = nil, explicitControl: Bool = false,
        keepingPicture: Bool = false
    ) {
        let closing = end(keepingPicture: keepingPicture)
        self.session = session
        wantsExplicitControl = explicitControl
        if keepingPicture {
            (phase, isControlling, source, isReconnecting) = (.live, controls, resuming, true)
        } else {
            reconnectAttempts = 0
            (phase, isControlling, source) = (.connecting, controls, resuming)
        }
        run = Task { [weak self] in
            // The other Mac shares with one at a time, so what ran before has to be over there first.
            _ = await closing.value
            guard let self, !Task.isCancelled else { return }
            do {
                switch session {
                case .handoff(let request): try await open(request)
                case .screen(let request): try await open(request, in: session)
                }
            } catch {
                guard !Task.isCancelled else { return }
                fail(error, in: session)
            }
        }
    }

    private func open(_ request: AskTakeoverRequest) async throws {
        let size = wireSize(for: .handoff(request))
        sentSize = size
        waitForPicture()
        let (response, events): (TakeoverOpenResponse, AsyncStream<TakeoverStreamEvent>)
        do {
            (response, events) = try await bridge.openTakeover(
                TakeoverOpenRequest(
                    target: request.wireTarget, viewportWidth: size.width, viewportHeight: size.height,
                    prefersH264: true, mediaVersion: MediaWire.version, maxFPS: Self.viewerMaxFPS),
                on: request.hostDeviceID,
                onMediaFrame: makeMediaHandler())
        } catch {
            if Self.isRemoteTakeoverDisabledError(error) {
                setHostAllowsRemoteTakeover(false, for: request.hostDeviceID)
            }
            throw error
        }
        hostAllowsRemoteTakeover[request.hostDeviceID] = true
        guard !Task.isCancelled else {
            try? await bridge.stopTakeover(
                TakeoverStopRequest(takeoverID: response.takeoverID, personDone: false), on: request.hostDeviceID)
            return
        }
        isWaitingApproval = response.isWaitingApproval
        siteHost = response.siteHost.nilIfEmpty
        opened(
            response.takeoverID, generation: response.geometryGeneration, width: response.contentWidth,
            height: response.contentHeight, credits: response.initialCredits)
        for await event in events {
            guard !Task.isCancelled, takeoverID == response.takeoverID else { return }
            switch event {
            case .frame(let frame): receive(frame)
            case .ended(let ended): finish(ended.reason, of: ended.takeoverID)
            case .preview: break
            }
        }
        if !Task.isCancelled { finish(.disconnected, of: response.takeoverID) }
    }

    private func open(_ request: AskScreenRequest, in session: AskLiveSession) async throws {
        let (host, mac) = (request.hostDeviceID, request.hostName)
        // A Mac that can't be reached or trusted is another matter than one whose Ohm doesn't know the question.
        do { _ = try await bridge.link(with: host) } catch { throw AskLiveProblem(unreachable: mac, error) }
        let status: ScreenShareStatusResponse
        do { status = try await bridge.screenShareStatus(on: host) } catch
            where OhmDeviceLinkBridge.wasRefused(error)
        {
            throw AskLiveProblem(
                String(localized: "Update Ohm on \(mac)"),
                detail: String(localized: "The Ohm on that Mac can’t share its screen yet."),
                symbol: "arrow.down.circle")
        }
        guard status.availability == .available else { throw status.availability }
        try Task.checkCancellation()
        canControl = status.canControl
        let controlAlreadyAllowed = status.controlAllowed == true && status.hasAccessibility != false
        let shouldRequestControl: Bool
        if wantsExplicitControl {
            shouldRequestControl = true
        } else if isControlling && status.controlAllowed != nil {
            shouldRequestControl = controlAlreadyAllowed
            if !shouldRequestControl { isControlling = false }
        } else {
            shouldRequestControl = isControlling && canControl
        }
        let requestedMode: ScreenShareMode = shouldRequestControl ? .control : .view
        // Only show "Waiting for approval" if the host actually pauses for a first-time consent prompt.
        let approvalDelay = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(450))) != nil, let self, self.session?.id == session.id,
                self.phase == .connecting
            else { return }
            self.phase = .waitingForApproval
        }
        let answer: ScreenShareRequestResponse
        do {
            answer = try await bridge.requestScreenShare(on: host, mode: requestedMode)
        } catch {
            approvalDelay.cancel()
            throw error
        }
        approvalDelay.cancel()
        try Task.checkCancellation()
        guard answer.availability == .available, let grant = answer.grantID else { throw answer.availability }
        grantID = grant
        isControlling = answer.mode == .control
        wantsExplicitControl = false
        phase = .connecting
        waitForPicture()
        try await loadSources(on: host, grantID: grant)
        try Task.checkCancellation()
        guard let first = sources.first else {
            if hostScreenRecordingMissing { throw ScreenShareAvailability.screenRecordingRequired }
            throw AskLiveProblem(String(localized: "Nothing to show on \(mac)"))
        }
        if let source, !sources.contains(source) {
            // Keep the grant and the menu available, but open nothing until the person chooses.
            phase = .live
            cancelDeadline()
            return
        }
        try await openSource(source ?? first, in: session, host: host, grant: grant)
    }

    private func openSource(_ chosen: AskScreenSource, in session: AskLiveSession, host: UUID, grant: UUID) async throws
    {
        guard let catalogID else { throw ScreenShareAvailability.staleCatalog }
        let size = wireSize(for: session)
        sentSize = size
        waitForPicture()
        let response = try await bridge.openScreenShare(
            on: host,
            request: ScreenShareOpenRequest(
                grantID: grant, catalogID: catalogID, target: chosen.target, viewportWidth: size.width,
                viewportHeight: size.height, mediaVersion: MediaWire.version, maxFPS: Self.viewerMaxFPS),
            onMediaFrame: makeMediaHandler(),
            onFrame: { [weak self] in self?.receive($0) },
            onEnded: { [weak self] in self?.finish($0.reason, of: $0.takeoverID) })
        try Task.checkCancellation()
        source = chosen
        phase = .connecting
        opened(
            response.takeoverID, generation: response.geometryGeneration, width: response.contentWidth,
            height: response.contentHeight, credits: response.initialCredits)
    }

    private func opened(_ id: UUID, generation: Int, width: Int, height: Int, credits: Int) {
        self.credits = max(1, min(credits, TakeoverWire.maxUnackedFrames))
        (takeoverID, self.generation) = (id, generation)
        remoteSize = CGSize(width: max(1, width), height: max(1, height))
        waitForPicture()
        heartbeat = Task { [weak self] in
            while (try? await Task.sleep(for: TakeoverWire.heartbeatInterval)) != nil {
                guard let self, takeoverID == id else { return }
                if picture.recoverRenderer() { interruptPicture(requestFrame: false) }
                await send(needsKeyFrame: !hasPicture || isReconnecting)
            }
        }
    }

    private func waitForPicture() {
        guard pictureDeadline == nil else { return }
        pictureDeadline = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(12))) != nil, let self, let session else { return }
            let problem =
                isReconnecting
                ? AskLiveProblem(.disconnected, session: session)
                : AskLiveProblem(String(localized: "Couldn’t get a picture from \(session.hostName)."))
            fail(problem, in: session)
        }
    }

    private func interruptPicture(requestFrame: Bool = true) {
        frameCount &+= 1
        latestStill = nil
        guard !isReconnecting else { return }
        isReconnecting = true
        releaseInputs(discardPending: true)
        waitForPicture()
        if requestFrame { refresh() }
    }

    func background(_ id: UUID) {
        guard let session, session.id == id else { return }
        if case .stopped = phase { return }
        fail(AskLiveProblem(String(localized: "Viewing paused while Ohm was in the background.")), in: session)
    }

    /// Forgets the session here at once, and closes it on the other Mac.
    @discardableResult
    private func end(personDone: Bool = false, keepingPicture: Bool = false) -> Task<Bool, Never> {
        let (closing, takeoverID, grantID) = (session, takeoverID, grantID)
        forgetStream(keepingPicture: keepingPicture)
        session = nil
        if !keepingPicture {
            (phase, isWaitingApproval, notice) = (.idle, false, nil)
            (sources, source) = ([], nil)
        }
        return Task { [bridge] in
            switch closing {
            case .handoff(let request):
                guard let takeoverID else { return false }
                let stop = TakeoverStopRequest(takeoverID: takeoverID, personDone: personDone)
                return (try? await bridge.stopTakeover(stop, on: request.hostDeviceID)) != nil
            case .screen(let request):
                if let takeoverID {
                    await bridge.stopScreenShare(on: request.hostDeviceID, takeoverID: takeoverID)
                } else {
                    await bridge.cancelScreenShare(on: request.hostDeviceID, requestID: nil, grantID: grantID)
                }
                return true
            case nil: return false
            }
        }
    }

    private func forgetStream(keepingPicture: Bool = false) {
        inputGeneration &+= 1
        for task in [
            run, heartbeat, sending, switching, resizing, downgrading, pictureDeadline, acknowledging,
            waitingToResume, focusPoll, reconnectTask,
        ] {
            task?.cancel()
        }
        (pictureDeadline, acknowledging, waitingToResume, focusPoll, reconnectTask) = (nil, nil, nil, nil, nil)
        (ackSent, keyFrameRequested, refreshing, coalescing) = (0, false, false, false)
        if !keepingPicture {
            sources = []
            notice = nil
            hostScreenRecordingMissing = false
        }
        if downgrading != nil { isControlling = false }
        downgrading = nil
        (run, heartbeat, sending, switching, resizing) = (nil, nil, nil, nil, nil)
        (takeoverID, grantID, catalogID) = (nil, nil, nil)
        canControl = true
        (generation, firstGeneration, shownGeneration, lastSequence) = (0, 0, 0, 0)
        (awaitedGeneration, sentSize) = (nil, nil)
        (pending, held, textInputFocused) = (InputQueue(), HeldInputs(), false)
        clearFieldState()
        (siteHost, siteOrigin, supportsCredentialFill) = (nil, nil, false)
        frameCount &+= 1
        latestStill = nil
        if !keepingPicture {
            (isReconnecting, lastPictureAt, hasPicture) = (false, nil, false)
            fastMeta.reset()
            picture.clear()
        }
    }

    /// The other Mac ended stream `id`.
    private func finish(_ reason: TakeoverEndReason, of id: UUID) {
        guard let session, takeoverID == id else { return }
        let wasControlling = isControlling
        let wasSource = source
        if reason == .disconnected, case .screen = session,
            scheduleQuietReconnect(in: session, controls: wasControlling, resuming: wasSource)
        {
            return
        }
        forgetStream()
        let initial = AskLiveProblem(reason, session: session)
        phase = .stopped(initial)
        if case .screen(let request) = session, reason == .permissionRevoked || reason == .spaceLocked {
            Task { [weak self] in
                guard let self, let status = try? await bridge.screenShareStatus(on: request.hostDeviceID),
                    self.session?.id == session.id
                else { return }
                let refined: AskLiveProblem
                if status.availability == .disabled {
                    refined = AskLiveProblem(.disabled, mac: session.hostName)
                } else if status.availability == .locked {
                    refined = AskLiveProblem(.locked, mac: session.hostName)
                } else if status.hasScreenRecording == false {
                    refined = AskLiveProblem(.screenRecordingRequired, mac: session.hostName)
                } else if wasControlling && status.hasAccessibility == false {
                    refined = AskLiveProblem(.accessibilityRequired, mac: session.hostName)
                } else {
                    refined = initial
                }
                phase = .stopped(refined)
                scheduleAutoResume(for: refined, in: session)
            }
            return
        }
        scheduleAutoResume(for: initial, in: session)
    }

    /// Retries a dropped screen-share stream quietly while keeping the last frame visible and input paused.
    @discardableResult
    private func scheduleQuietReconnect(
        in session: AskLiveSession, controls: Bool, resuming: AskScreenSource?
    ) -> Bool {
        guard reconnectAttempts < Self.reconnectDelays.count else { return false }
        let delay = Self.reconnectDelays[reconnectAttempts]
        reconnectAttempts += 1
        releaseInputs(discardPending: true)
        forgetStream(keepingPicture: hasPicture)
        isReconnecting = true
        phase = hasPicture ? .live : .connecting
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.session?.id == session.id else { return }
            self.begin(session, controls: controls, resuming: resuming, keepingPicture: self.hasPicture)
        }
        return true
    }

    private func scheduleAutoResume(for problem: AskLiveProblem, in session: AskLiveSession) {
        guard let condition = problem.waitCondition, case .screen(let request) = session else { return }
        waitingToResume?.cancel()
        waitingToResume = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                guard let self, self.session?.id == session.id else { return }
                guard let status = try? await bridge.screenShareStatus(on: request.hostDeviceID) else { continue }
                let ready: Bool
                switch condition {
                case .hostLocked, .hostBusy:
                    ready = status.availability == .available
                case .accessibility:
                    ready = status.availability == .available && status.hasAccessibility == true
                case .screenRecording:
                    ready = status.availability == .available && status.hasScreenRecording == true
                }
                if ready {
                    self.begin(
                        session,
                        controls: condition == .accessibility ? true : self.isControlling,
                        resuming: self.source,
                        explicitControl: condition == .accessibility)
                    return
                }
            }
        }
    }

    private func terminalProblem(_ error: any Error, in session: AskLiveSession) -> AskLiveProblem? {
        switch error {
        case DeviceLinkError.transportClosed, is CancellationError:
            return AskLiveProblem(.disconnected, session: session)
        case DeviceLinkError.peerRevoked, DeviceLinkError.unauthorizedScope:
            return AskLiveProblem(.permissionRevoked, session: session)
        case let reason as ScreenShareAvailability where ![.busy, .staleCatalog, .targetUnavailable].contains(reason):
            return AskLiveProblem(reason, mac: session.hostName)
        default: return nil
        }
    }

    private func fail(_ error: any Error, in session: AskLiveSession) {
        let mac = session.hostName
        let problem =
            switch error {
            case let problem as AskLiveProblem: problem
            case let reason as ScreenShareAvailability: AskLiveProblem(reason, mac: mac)
            case DeviceLinkError.peerRevoked, DeviceLinkError.unauthorizedScope:
                AskLiveProblem(ScreenShareAvailability.disabled, mac: mac)
            default:
                AskLiveProblem(unreachable: mac, error)
            }
        // Someone there said no to control, so trying again only asks to watch.
        if let reason = error as? ScreenShareAvailability,
            [.declined, .authenticationFailed].contains(reason)
        {
            isControlling = false
            wantsExplicitControl = false
        }
        let (unused, stream) = (grantID, takeoverID)
        let awaitingApproval = phase == .waitingForApproval
        forgetStream()
        if let stream {
            Task { [bridge] in
                switch session {
                case .screen(let request): await bridge.stopScreenShare(on: request.hostDeviceID, takeoverID: stream)
                case .handoff(let request):
                    try? await bridge.stopTakeover(
                        TakeoverStopRequest(takeoverID: stream, personDone: false), on: request.hostDeviceID)
                }
            }
        } else if case .screen(let request) = session, unused != nil || awaitingApproval {
            Task { await bridge.cancelScreenShare(on: request.hostDeviceID, requestID: nil, grantID: unused) }
        }
        phase = .stopped(problem)
        scheduleAutoResume(for: problem, in: session)
    }

    #if os(macOS)
        func showReleaseHint() {
            if notice == nil { tell(String(localized: "Hold Esc to release")) }
        }
    #endif

    func showWatchOnlyHint() {
        guard case .screen(let screen) = session, phase == .live, hasPicture, !isReconnecting, !isControlling,
            notice == nil
        else { return }
        tell(String(localized: "Only watching. Choose Take Control to use \(screen.hostName)."))
    }

    /// Tells the person `message` for a moment.
    func tell(_ message: String) {
        notice = message
        noticing?.cancel()
        noticing = Task { [weak self] in
            if (try? await Task.sleep(for: .seconds(4))) != nil { self?.notice = nil }
        }
    }

    private func wireSize(for session: AskLiveSession) -> WireSize {
        let most = Self.largestPicture
        let even = { (value: CGFloat) in max(360, Int(min(most.width, value).rounded()) / 2 * 2) }
        return WireSize(width: even(viewport.width), height: even(viewport.height))
    }

    // MARK: - Actions - Sources

    func refreshSources() {
        guard phase == .live, !refreshing, case .screen(let request) = session, let grantID else { return }
        refreshing = true
        Task { [weak self] in
            guard let self else { return }
            defer { if self.grantID == grantID { refreshing = false } }
            do {
                try await loadSources(on: request.hostDeviceID, grantID: grantID)
            } catch {
                guard self.grantID == grantID, let session else { return }
                if let problem = terminalProblem(error, in: session) {
                    fail(problem, in: session)
                } else {
                    tell(String(localized: "Couldn’t refresh the source list. Try again."))
                    if takeoverID != nil && !(error is ScreenShareAvailability) { interruptPicture() }
                }
            }
        }
    }

    private func loadSources(on host: UUID, grantID: UUID) async throws {
        let catalog = try await bridge.screenShareSources(on: host, grantID: grantID)
        guard self.grantID == grantID else { throw CancellationError() }
        hostScreenRecordingMissing = catalog.screenRecordingMissing == true
        (catalogID, sources) = (catalog.catalogID, AskScreenSource.all(in: catalog))
        guard let source else { return }
        if let match = source.uniqueMatch(in: sources) {
            self.source = match
        } else if phase == .live, source.kind == .display {
            tell(String(localized: "The displays changed. Choose a display again."))
        }
    }

    /// Shows `next` instead. No input goes out until its first picture is up.
    func show(_ next: AskScreenSource) {
        guard phase == .live, !refreshing, !isReconnecting, downgrading == nil,
            case .screen(let request) = session, let grantID, sources.contains(next), next != source
        else { return }
        releaseInputs(discardPending: true)
        phase = .switching
        waitForPicture()
        switching = Task { [weak self] in
            guard let self else { return }
            // What is left to release goes to the source it was pressed in.
            await sending?.value
            do {
                do {
                    try await change(to: next, on: request.hostDeviceID, grantID: grantID)
                } catch ScreenShareAvailability.staleCatalog {
                    try await loadSources(on: request.hostDeviceID, grantID: grantID)
                    guard let found = next.uniqueMatch(in: sources) else {
                        throw ScreenShareAvailability.targetUnavailable
                    }
                    try await change(to: found, on: request.hostDeviceID, grantID: grantID)
                }
            } catch {
                guard !Task.isCancelled, phase == .switching else { return }
                guard let session else { return }
                guard let reason = error as? ScreenShareAvailability,
                    reason == .targetUnavailable || reason == .staleCatalog
                else { return fail(error, in: session) }
                if !isReconnecting { cancelDeadline() }
                // The other Mac keeps the old source when it can't show the new one.
                phase = .live
                tell(String(localized: "“\(next.name)” isn’t available any more."))
            }
        }
    }

    private func change(to next: AskScreenSource, on host: UUID, grantID: UUID) async throws {
        try Task.checkCancellation()
        guard let session, let catalogID else { throw CancellationError() }
        guard let takeoverID else {
            return try await openSource(next, in: session, host: host, grant: grantID)
        }
        let size = wireSize(for: session)
        sentSize = size
        let response = try await bridge.switchScreenShare(
            on: host,
            request: ScreenShareSwitchRequest(
                takeoverID: takeoverID, geometryGeneration: generation, grantID: grantID, catalogID: catalogID,
                target: next.target, viewportWidth: size.width, viewportHeight: size.height),
            onMediaFrame: makeMediaHandler())
        try Task.checkCancellation()
        source = next
        clearFieldState()
        (siteHost, siteOrigin, supportsCredentialFill) = (nil, nil, false)
        remoteSize = CGSize(width: max(1, response.contentWidth), height: max(1, response.contentHeight))
        credits = max(1, min(response.initialCredits, TakeoverWire.maxUnackedFrames))
        firstGeneration = response.geometryGeneration
        generation = max(generation, response.geometryGeneration)
        // Its first frame can come before this answer does.
        if hasPicture && shownGeneration == generation && !isReconnecting {
            goLive()
        } else {
            awaitedGeneration = firstGeneration
            resetAcknowledgments()
            hasPicture = false
            frameCount &+= 1
            latestStill = nil
            picture.clear()
        }
    }

    // MARK: - Actions - Frames

    private func receive(_ frame: TakeoverFrameEvent) {
        guard frame.takeoverID == takeoverID, frame.geometryGeneration >= max(firstGeneration, generation) else {
            return
        }
        if phase == .switching, awaitedGeneration == nil, frame.geometryGeneration > generation {
            // The replacement stream can send sequence one before the switch reply arrives.
            resetAcknowledgments()
            picture.clear()
        }
        guard picture.accept(frame) else { return interruptPicture() }
        if generation != frame.geometryGeneration, phase == .live {
            releaseInputs(discardPending: true)
            waitForPicture()
        }
        if generation != frame.geometryGeneration { generation = frame.geometryGeneration }
        frameCount &+= 1
        latestStill = nil
        switch frame.encoding {
        case .h264AVCC:
            if picture.show(frame) { shown(frame) } else { acknowledge(frame, needsKeyFrame: true) }
        case .jpeg:
            latestStill = frame
            if !decodingStill {
                decodingStill = true
                Task { [weak self] in await self?.decodeStills() }
            }
        }
        if textInputFocused != frame.textInputFocused {
            textInputFocused = frame.textInputFocused
            scheduleFocusPoll(delay: .zero)
        }
    }

    /// One worker survives source changes. Only the latest pending still retains its bytes.
    private func decodeStills() async {
        defer { decodingStill = false }
        while let frame = latestStill {
            latestStill = nil
            let count = frameCount
            let image = await AskTakeoverDecoder.decodeStill(frame)
            guard frameCount == count, takeoverID == frame.takeoverID, generation == frame.geometryGeneration
            else { continue }
            guard let image else {
                acknowledge(frame, needsKeyFrame: true)
                continue
            }
            picture.show(image)
            shown(frame)
        }
    }

    private func shown(_ frame: TakeoverFrameEvent) {
        lastPictureAt = .now
        if isReconnecting { isReconnecting = false }
        if shownGeneration != frame.geometryGeneration { shownGeneration = frame.geometryGeneration }
        let size = CGSize(width: max(1, frame.width), height: max(1, frame.height))
        if pictureSize != size { pictureSize = size }
        if !hasPicture { hasPicture = true }
        // While switching, only the new source's own picture gives input back.
        if phase == .connecting || awaitedGeneration.map({ shownGeneration >= $0 }) == true { goLive() }
        if phase == .live { cancelDeadline() }
        acknowledge(frame, needsKeyFrame: false)
    }

    private func cancelDeadline() {
        pictureDeadline?.cancel()
        pictureDeadline = nil
    }

    private func goLive() {
        cancelDeadline()
        awaitedGeneration = nil
        reconnectAttempts = 0
        phase = .live
    }

    private func makeMediaHandler() -> @Sendable (MediaFrame) -> Void {
        let picture = self.picture
        let fastMeta = self.fastMeta
        return { [weak self] frame in
            guard picture.showFast(frame), let (width, height, gen, focused) = fastMeta.record(frame) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastPictureAt = .now
                if self.isReconnecting { self.isReconnecting = false }
                if self.generation != gen { self.generation = gen }
                if self.shownGeneration != gen { self.shownGeneration = gen }
                let size = CGSize(width: max(1, width), height: max(1, height))
                if self.pictureSize != size { self.pictureSize = size }
                if !self.hasPicture { self.hasPicture = true }
                if self.phase == .connecting || self.awaitedGeneration.map({ gen >= $0 }) == true { self.goLive() }
                if self.phase == .live { self.cancelDeadline() }
                if self.textInputFocused != focused {
                    self.textInputFocused = focused
                    self.scheduleFocusPoll(delay: .zero)
                }
            }
        }
    }

    private func acknowledge(_ frame: TakeoverFrameEvent, needsKeyFrame: Bool) {
        if needsKeyFrame { interruptPicture(requestFrame: false) }
        lastSequence = frame.sequence
        keyFrameRequested = keyFrameRequested || needsKeyFrame
        guard acknowledging == nil else { return }
        acknowledging = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, lastSequence > ackSent || keyFrameRequested {
                let request = keyFrameRequested
                keyFrameRequested = false
                await send(needsKeyFrame: request)
            }
            if !Task.isCancelled { acknowledging = nil }
        }
    }

    private func resetAcknowledgments() {
        acknowledging?.cancel()
        acknowledging = nil
        (lastSequence, ackSent, keyFrameRequested) = (0, 0, false)
    }

    // MARK: - Actions - Input

    var acceptsInput: Bool {
        AskViewerInputGate().allowsInput(
            live: phase == .live, connected: takeoverID != nil, controlling: isControlling,
            relinquishing: downgrading != nil, reconnecting: isReconnecting,
            currentPicture: hasPicture && generation == shownGeneration)
    }

    @discardableResult
    func sendInput(_ input: AskTakeoverInput) -> Bool {
        guard acceptsInput, held.take(input) else { return false }
        queue(input)
        return true
    }

    func sendInputs(_ inputs: [AskTakeoverInput]) { for input in inputs { sendInput(input) } }

    /// Types `text` on the other Mac, as the person asked with a click.
    func sendText(_ text: String) {
        guard acceptsInput, !text.isEmpty else { return }
        guard text.utf16.count <= Self.longestText else {
            return tell(String(localized: "That’s too much text to send at once."))
        }
        var part = ""
        for character in text {
            if part.utf16.count + String(character).utf16.count > Self.batchText {
                queue(AskTakeoverInput(kind: .text, text: part))
                part = ""
            }
            part.append(character)
        }
        queue(AskTakeoverInput(kind: .text, text: part))
    }

    /// Types a saved secret, as the person asked with a click, and only while the page is still at `origin`.
    func sendSecret(_ secret: String, for origin: String) {
        guard acceptsInput, origin == siteOrigin, !secret.isEmpty, secret.utf16.count <= Self.batchText else {
            return tell(Self.secretRefusal)
        }
        queue(AskTakeoverInput(kind: .text, text: secret, secretOrigin: origin))
    }

    /// Fills a saved login into the focused form at `origin`, sending both username and password only when the host
    /// supports role-targeted form filling and reports those fields exist. Older hosts receive at most the single field.
    @discardableResult
    func sendLogin(username: String, password: String, for origin: String) -> Bool {
        guard acceptsInput, origin == siteOrigin else {
            tell(Self.secretRefusal)
            return false
        }
        guard supportsCredentialFill else {
            if textInputKind == .username, !username.isEmpty {
                sendSecret(username, for: origin)
                return !username.isEmpty && username.utf16.count <= Self.batchText
            }
            sendSecret(password, for: origin)
            return !password.isEmpty && password.utf16.count <= Self.batchText
        }
        let wantsUsername = !username.isEmpty && (textInputHasUsername || textInputKind == .username)
        let wantsPassword = !password.isEmpty && (textInputHasPassword || textInputKind?.isPassword == true)
        guard wantsUsername || wantsPassword else {
            tell(Self.secretRefusal)
            return false
        }
        var sent = false
        if wantsUsername, username.utf16.count <= Self.batchText {
            queue(AskTakeoverInput(kind: .text, text: username, secretOrigin: origin, secretRole: .username))
            sent = true
        }
        if wantsPassword, password.utf16.count <= Self.batchText {
            queue(AskTakeoverInput(kind: .text, text: password, secretOrigin: origin, secretRole: .password))
            sent = true
        }
        return sent
    }

    /// Fills a one-time code into the focused code field at `origin`.
    @discardableResult
    func sendCode(_ code: String, for origin: String) -> Bool {
        guard acceptsInput, origin == siteOrigin, !code.isEmpty, code.utf16.count <= Self.batchText else {
            tell(Self.secretRefusal)
            return false
        }
        queue(
            AskTakeoverInput(
                kind: .text, text: code, secretOrigin: origin, secretRole: supportsCredentialFill ? .code : nil))
        return true
    }

    private func clearFieldState() {
        textInputPoint = nil
        textInputRect = nil
        textInputKind = nil
        textInputHasUsername = false
        textInputHasPassword = false
        textInputBlocked = false
    }

    private func scheduleFocusPoll(delay: Duration = .milliseconds(220)) {
        focusPoll?.cancel()
        focusPoll = Task { [weak self] in
            if delay > .zero {
                guard (try? await Task.sleep(for: delay)) != nil else { return }
            }
            guard let self, !Task.isCancelled, phase == .live, takeoverID != nil else { return }
            focusPoll = nil
            await send()
        }
    }

    private static var secretRefusal: String { String(localized: "Tap the field on the page, then choose again.") }

    /// Lets go of every key and button, as when the view loses the keyboard.
    func releaseInputs(discardPending: Bool = false) {
        inputGeneration &+= 1
        if discardPending {
            held = HeldInputs()
            pending.relinquishControl()
            drain()
            return
        }
        let releases = held.releases
        held = HeldInputs()
        for release in releases { queue(release) }
    }

    /// Sends one batch at a time, in order. What happens meanwhile waits, so a slow link gets fewer, fuller batches.
    private func queue(_ input: AskTakeoverInput) {
        pending.append(input)
        drain()
    }

    private func drain() {
        guard sending == nil, !pending.isEmpty else { return }
        coalescing = false
        sending = Task { [weak self] in
            while let self, !Task.isCancelled, !pending.isEmpty {
                // Discrete events flush immediately; continuous bursts coalesce across a frame while streaming.
                if !pending.hasDiscretePending && coalescing {
                    try? await Task.sleep(for: Self.continuousCoalesce)
                    guard !Task.isCancelled else { return }
                }
                guard let batch = pending.takeBatch(desktop: source?.kind == .display) else { break }
                coalescing = batch.allSatisfy { $0.kind == .pointerMove || $0.kind == .scroll }
                await send(events: batch)
            }
            if !Task.isCancelled {
                self?.sending = nil
                self?.coalescing = false
            }
        }
    }

    // MARK: - Actions - Updates

    private func send(
        events: [TakeoverInputEvent] = [], needsKeyFrame: Bool = false
    ) async {
        guard let session, let id = takeoverID else { return }
        let wanted = wireSize(for: session)
        let size = resizing == nil && wanted != sentSize ? wanted : nil
        if let size { sentSize = size }
        let request = TakeoverUpdateRequest(
            takeoverID: id, geometryGeneration: generation, ackedFrameSequence: lastSequence > 0 ? lastSequence : nil,
            viewportWidth: size?.width, viewportHeight: size?.height, events: events, requestKeyFrame: needsKeyFrame)
        ackSent = lastSequence
        let response: TakeoverUpdateResponse
        do {
            response =
                switch session {
                case .handoff(let handoff): try await bridge.updateTakeover(request, on: handoff.hostDeviceID)
                case .screen(let screen): try await bridge.updateScreenShare(on: screen.hostDeviceID, request: request)
                }
        } catch {
            guard !Task.isCancelled, takeoverID == id else { return }
            if let problem = terminalProblem(error, in: session) { return fail(problem, in: session) }
            // Attempt a quiet reconnect on transient errors; teardown releases held keys on the host.
            if case .screen = session,
                scheduleQuietReconnect(in: session, controls: isControlling, resuming: source)
            {
                return
            }
            if events.contains(where: { $0.kind == .keyUp || $0.kind == .pointerUp }) {
                return fail(AskLiveProblem(.disconnected, session: session), in: session)
            }
            return interruptPicture()
        }
        guard !Task.isCancelled, takeoverID == id else { return }
        if !response.accepted, response.geometryGeneration == 0 {
            return fail(AskLiveProblem(.disconnected, session: session), in: session)
        }
        if !response.accepted, events.contains(where: { $0.secretOrigin != nil }) { tell(Self.secretRefusal) }
        if !response.accepted && !response.rejectedStaleGeometry && !events.isEmpty {
            // A protected window can reject a single batch while the picture and grant stay live.
            if events.contains(where: { $0.kind != .pointerMove }) { releaseInputs(discardPending: true) }
            if response.geometryGeneration <= generation { return }
        }
        if response.geometryGeneration > generation {
            generation = response.geometryGeneration
            if phase == .live { interruptPicture() }
        }
        if response.accepted {
            take(response)
            if events.contains(where: { $0.kind == .pointerUp || ($0.kind == .keyDown && $0.keyCode == 48) }) {
                scheduleFocusPoll()
            }
        }
        guard response.geometryGeneration > request.geometryGeneration else { return }
        guard response.rejectedStaleGeometry, phase == .live else { return }
        // What it showed changed size, and it took nothing from this update. It waits for the acknowledgment, and a
        // press must not go without its release.
        let releases = events.filter { $0.kind == .keyUp || $0.kind == .pointerUp }
        if !releases.isEmpty || needsKeyFrame {
            await send(events: releases, needsKeyFrame: needsKeyFrame)
        }
    }

    /// What the other Mac says of the page. Each changes rarely, so a view follows none that stayed the same.
    private func take(_ page: TakeoverUpdateResponse) {
        // Where the field is comes first, since the keyboard opens for it as the focus does.
        let point = page.textInputPoint.map { CGPoint(x: $0.u, y: $0.v) }
        let rect = page.textInputRect.map { CGRect(x: $0.u, y: $0.v, width: $0.width, height: $0.height) }
        if textInputPoint != point { textInputPoint = point }
        if textInputRect != rect { textInputRect = rect }
        if textInputKind != page.textInputKind { textInputKind = page.textInputKind }
        let hasUser = page.textInputHasUsername ?? (page.textInputKind == .username)
        let hasPass = page.textInputHasPassword ?? (page.textInputKind?.isPassword == true)
        if textInputHasUsername != hasUser { textInputHasUsername = hasUser }
        if textInputHasPassword != hasPass { textInputHasPassword = hasPass }
        let blocked = page.textInputBlocked == true
        if textInputBlocked != blocked { textInputBlocked = blocked }
        let supportsFill = page.supportsCredentialFill == true
        if supportsCredentialFill != supportsFill { supportsCredentialFill = supportsFill }
        if textInputFocused != page.textInputFocused { textInputFocused = page.textInputFocused }
        let nextHost = page.siteHost?.nilIfEmpty
        if siteOrigin != page.siteOrigin { siteOrigin = page.siteOrigin }
        if let nextHost {
            if siteHost != nextHost { siteHost = nextHost }
        } else if page.siteOrigin == nil, session?.isHandoff != true {
            siteHost = nil
        }
    }
}

extension AskSessionStore {
    /// The one live session there is to show. A page Ask hands over goes before a screen the person opened.
    var liveSession: AskLiveSession? {
        activeTakeover.map(AskLiveSession.handoff) ?? takeover.screenRequest.map(AskLiveSession.screen)
    }

    /// Puts `session` away unless another took its place already.
    func dismiss(_ session: AskLiveSession) {
        if activeTakeover?.id == session.id { dismissRemoteTakeover() }
        takeover.dismissScreen(session.id)
    }
}
