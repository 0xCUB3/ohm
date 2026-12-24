import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import Observation
import OhmCore
import OhmDeviceLink
import VideoToolbox

// MARK: - App-Level Remote Takeover & Surface Models

/// App-level descriptor of an agent tab or used app running on a paired Mac for a hosted Ask thread.
struct AskRemoteSurface: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case tab
        case app
    }

    let id: UUID
    let kind: Kind
    let title: String
    let siteHost: String?
    let urlString: String?
    let bundleID: String?
    let isWorking: Bool
    let isAgentTab: Bool
    let previewJPEG: Data?

    init(_ wire: RemoteAgentSurface) {
        self.id = wire.id
        self.kind = wire.kind == .app ? .app : .tab
        self.title = wire.title
        self.siteHost = wire.siteHost
        self.urlString = wire.urlString
        self.bundleID = wire.bundleID
        self.isWorking = wire.isWorking
        self.isAgentTab = wire.isAgentTab
        self.previewJPEG = wire.previewJPEG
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

    init(
        id: UUID = UUID(),
        hostDeviceID: UUID,
        hostName: String,
        chatID: UUID,
        remoteSessionID: UUID,
        target: Target,
        title: String,
        siteHost: String,
        isManualTakeover: Bool = false
    ) {
        self.id = id
        self.hostDeviceID = hostDeviceID
        self.hostName = hostName
        self.chatID = chatID
        self.remoteSessionID = remoteSessionID
        self.target = target
        self.title = title
        self.siteHost = siteHost
        self.isManualTakeover = isManualTakeover
    }

    fileprivate var wireTarget: TakeoverTargetRef {
        switch target {
        case .approval(let approvalID): .approval(chatID: remoteSessionID, approvalID: approvalID)
        case .surface(let surfaceID): .surface(chatID: remoteSessionID, surfaceID: surfaceID)
        case .chat: .chat(chatID: remoteSessionID)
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

    fileprivate var wire: TakeoverInputEvent {
        let wireKind: TakeoverInputEvent.Kind =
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
            kind: wireKind, u: u, v: v, button: button, clickCount: clickCount,
            deltaX: deltaX, deltaY: deltaY, keyCode: keyCode,
            modifiers: TakeoverModifiers(rawValue: modifiers), text: text)
    }
}

// MARK: - Hardware H.264 / JPEG Frame Decoder

/// Decodes incoming unicast `TakeoverFrameEvent` payloads (hardware H.264 AVCC via `VTDecompressionSession`
/// or still JPEG via ImageIO) into `CGImage` frames. Zero persistent resources when stopped.
final class AskTakeoverDecoder: @unchecked Sendable {
    // MARK: - Variables

    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var formatDescription: CMVideoFormatDescription?
    private var lastSPS: Data?
    private var lastPPS: Data?
    private var lastDecoded: CGImage?

    // MARK: - Initializers

    init() {}

    deinit {
        invalidate()
    }

    // MARK: - Actions

    func decode(_ frame: TakeoverFrameEvent) -> CGImage? {
        switch frame.encoding {
        case .jpeg:
            return Self.decodeJPEG(frame.payload)
        case .h264AVCC:
            return decodeH264(frame)
        }
    }

    func invalidate() {
        lock.lock()
        let active = session
        session = nil
        formatDescription = nil
        lastSPS = nil
        lastPPS = nil
        lastDecoded = nil
        lock.unlock()
        if let active {
            VTDecompressionSessionWaitForAsynchronousFrames(active)
            VTDecompressionSessionInvalidate(active)
        }
    }

    static func decodeJPEG(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func decodeH264(_ frame: TakeoverFrameEvent) -> CGImage? {
        if frame.isKeyFrame, let sps = frame.sps, let pps = frame.pps {
            ensureSession(sps: sps, pps: pps)
        }
        lock.lock()
        let activeSession = session
        let activeFormat = formatDescription
        lock.unlock()
        guard let activeSession, let activeFormat else { return nil }

        var blockBuffer: CMBlockBuffer?
        let payloadCount = frame.payload.count
        guard payloadCount > 0 else { return nil }
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: payloadCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: payloadCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }
        let replaceStatus = frame.payload.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: payloadCount)
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = payloadCount
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: Int64(frame.sequence), timescale: 30),
            decodeTimeStamp: .invalid
        )
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: activeFormat,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else { return nil }

        lock.lock()
        lastDecoded = nil
        lock.unlock()

        var infoFlags = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            activeSession,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: &infoFlags
        ) { [weak self] status, _, imageBuffer, _, _ in
            guard let self, status == noErr, let imageBuffer else { return }
            var cgImage: CGImage?
            VTCreateCGImageFromCVPixelBuffer(imageBuffer, options: nil, imageOut: &cgImage)
            if let cgImage {
                self.lock.lock()
                self.lastDecoded = cgImage
                self.lock.unlock()
            }
        }
        guard decodeStatus == noErr else { return nil }
        VTDecompressionSessionWaitForAsynchronousFrames(activeSession)
        lock.lock()
        let result = lastDecoded
        lastDecoded = nil
        lock.unlock()
        return result
    }

    private func ensureSession(sps: Data, pps: Data) {
        lock.lock()
        if session != nil, lastSPS == sps, lastPPS == pps {
            lock.unlock()
            return
        }
        let stale = session
        session = nil
        formatDescription = nil
        lock.unlock()

        if let stale {
            VTDecompressionSessionInvalidate(stale)
        }

        var format: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                    let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress
                else { return -1 }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &format
                )
            }
        }
        guard status == noErr, let format else { return }

        let destAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
        ]
        var created: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: destAttrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        guard createStatus == noErr, let created else { return }

        lock.lock()
        session = created
        formatDescription = format
        lastSPS = sps
        lastPPS = pps
        lock.unlock()
    }
}

// MARK: - Client Takeover & Remote Surfaces Controller

/// Client-side coordinator driving active remote Live Page sessions, 2FA code handoff,
/// and per-thread remote agent surface cards over `OhmDeviceLinkBridge`.
/// Zero timers, decoders, or background traffic exist when no Live Page or remote surfaces panel is open.
@Observable
@MainActor
final class AskTakeoverController {
    // MARK: - Variables

    private(set) var currentImage: CGImage?
    private(set) var contentSize: CGSize = CGSize(width: 1280, height: 800)
    private(set) var siteHost: String = ""
    private(set) var title: String = ""
    private(set) var hostName: String = ""
    private(set) var isWaitingApproval = false
    private(set) var isOpening = false
    private(set) var textInputFocused = false
    private(set) var statusMessage: String?
    private(set) var isEnded = false

    /// Cached remote agent surfaces by local thread ID. Populated only while a remote chat's surface strip/column is shown.
    private(set) var remoteSurfacesByThread: [UUID: [AskRemoteSurface]] = [:]

    @ObservationIgnored private let bridge: OhmDeviceLinkBridge
    @ObservationIgnored private let decoder = AskTakeoverDecoder()
    @ObservationIgnored private var activeTakeoverID: UUID?
    @ObservationIgnored private var activeHostDeviceID: UUID?
    @ObservationIgnored private var geometryGeneration: Int = 0
    @ObservationIgnored private var lastAckedSequence: Int = 0
    @ObservationIgnored private var pendingInputs: [TakeoverInputEvent] = []
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge) {
        self.bridge = bridge
    }

    // MARK: - Actions - Remote Agent Surfaces

    func surfaces(for threadID: UUID) -> [AskRemoteSurface] {
        remoteSurfacesByThread[threadID] ?? []
    }

    func refreshSurfaces(
        for threadID: UUID,
        remoteSessionID: UUID,
        hostDeviceID: UUID,
        includePreviews: Bool = true
    ) async {
        do {
            let wire = try await bridge.remoteSurfaces(
                chatID: remoteSessionID, on: hostDeviceID, includePreviews: includePreviews)
            remoteSurfacesByThread[threadID] = wire.map(AskRemoteSurface.init)
        } catch {
            // Silently ignore when remote Live Page permission is off or host is temporarily unreachable.
        }
    }

    func closeSurface(
        _ surfaceID: UUID,
        in threadID: UUID,
        remoteSessionID: UUID,
        hostDeviceID: UUID
    ) async {
        let closed =
            (try? await bridge.closeRemoteSurface(
                chatID: remoteSessionID, surfaceID: surfaceID, on: hostDeviceID)) ?? false
        if closed {
            remoteSurfacesByThread[threadID]?.removeAll { $0.id == surfaceID }
        }
    }

    func clearSurfaces(for threadID: UUID) {
        remoteSurfacesByThread[threadID] = nil
    }

    // MARK: - Actions - 2FA Code Handoff

    /// Sends a 2FA code directly to the host Mac's human-only input boundary.
    /// Never stored in state, receipts, clipboard, or logs.
    func submitOneTimeCode(
        _ code: String,
        chatID: UUID,
        approvalID: UUID,
        hostDeviceID: UUID
    ) async -> (accepted: Bool, errorMessage: String?) {
        let request = TakeoverSubmitCodeRequest(chatID: chatID, approvalID: approvalID, code: code)
        do {
            let response = try await bridge.submitTakeoverCode(request, on: hostDeviceID)
            return (response.accepted, response.errorMessage)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Actions - Live Page Session

    func start(_ request: AskTakeoverRequest, viewportSize: CGSize) {
        teardownLocalState()
        isOpening = true
        isEnded = false
        statusMessage = nil
        siteHost = request.siteHost
        title = request.title
        hostName = request.hostName
        activeHostDeviceID = request.hostDeviceID

        let width = max(360, min(1440, Int(viewportSize.width.rounded())))
        let height = max(360, min(1200, Int(viewportSize.height.rounded())))
        let wireRequest = TakeoverOpenRequest(
            target: request.wireTarget, viewportWidth: width, viewportHeight: height, prefersH264: true)

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (response, events) = try await self.bridge.openTakeover(wireRequest, on: request.hostDeviceID)
                guard !Task.isCancelled else { return }
                self.activeTakeoverID = response.takeoverID
                self.geometryGeneration = response.geometryGeneration
                self.contentSize = CGSize(
                    width: max(1, response.contentWidth), height: max(1, response.contentHeight))
                self.siteHost = response.siteHost.isEmpty ? request.siteHost : response.siteHost
                self.title = response.title.isEmpty ? request.title : response.title
                self.hostName = response.hostName.isEmpty ? request.hostName : response.hostName
                self.isWaitingApproval = response.isWaitingApproval
                self.isOpening = false
                self.startHeartbeat()

                for await event in events {
                    guard !Task.isCancelled, self.activeTakeoverID == response.takeoverID else { break }
                    await self.handle(event)
                }
                if !Task.isCancelled, self.activeTakeoverID == response.takeoverID, !self.isEnded {
                    self.isEnded = true
                    self.statusMessage = String(localized: "Connection to \(self.hostName) ended.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.isOpening = false
                self.isEnded = true
                self.statusMessage = error.localizedDescription
            }
        }
    }

    func sendInput(_ input: AskTakeoverInput) {
        guard activeTakeoverID != nil, !isEnded else { return }
        pendingInputs.append(input.wire)
        if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(16))
                await self?.flushInputs()
            }
        }
    }

    func updateViewport(size: CGSize) {
        guard let takeoverID = activeTakeoverID, let hostID = activeHostDeviceID, !isEnded else { return }
        let width = max(360, min(1440, Int(size.width.rounded())))
        let height = max(360, min(1200, Int(size.height.rounded())))
        let req = TakeoverUpdateRequest(
            takeoverID: takeoverID,
            geometryGeneration: geometryGeneration,
            ackedFrameSequence: lastAckedSequence > 0 ? lastAckedSequence : nil,
            viewportWidth: width,
            viewportHeight: height,
            events: []
        )
        Task { [weak self] in
            if let response = try? await self?.bridge.updateTakeover(req, on: hostID) {
                self?.applyUpdateResponse(response)
            }
        }
    }

    func stop(personDone: Bool) async {
        let takeoverID = activeTakeoverID
        let hostID = activeHostDeviceID
        teardownLocalState()
        guard let takeoverID, let hostID else { return }
        try? await bridge.stopTakeover(TakeoverStopRequest(takeoverID: takeoverID, personDone: personDone), on: hostID)
    }

    // MARK: - Mutators

    private func handle(_ event: TakeoverStreamEvent) async {
        switch event {
        case .frame(let frame):
            geometryGeneration = frame.geometryGeneration
            textInputFocused = frame.textInputFocused
            if frame.width > 0, frame.height > 0 {
                contentSize = CGSize(width: frame.width, height: frame.height)
            }
            let decoder = self.decoder
            let decoded = await Task.detached(priority: .userInitiated) {
                decoder.decode(frame)
            }.value
            guard activeTakeoverID == frame.takeoverID else { return }
            if let decoded {
                currentImage = decoded
            }
            lastAckedSequence = max(lastAckedSequence, frame.sequence)
            sendAck(sequence: frame.sequence, requestKeyFrame: decoded == nil)

        case .ended(let ended):
            isEnded = true
            statusMessage = Self.message(for: ended.reason, hostName: hostName)
            heartbeatTask?.cancel()
            heartbeatTask = nil
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: TakeoverWire.heartbeatInterval) } catch { return }
                guard let self, let takeoverID = self.activeTakeoverID, let hostID = self.activeHostDeviceID,
                    !self.isEnded
                else { return }
                let req = TakeoverUpdateRequest(
                    takeoverID: takeoverID,
                    geometryGeneration: self.geometryGeneration,
                    ackedFrameSequence: self.lastAckedSequence > 0 ? self.lastAckedSequence : nil
                )
                if let response = try? await self.bridge.updateTakeover(req, on: hostID) {
                    self.applyUpdateResponse(response)
                }
            }
        }
    }

    private func flushInputs() async {
        flushTask = nil
        guard !pendingInputs.isEmpty,
            let takeoverID = activeTakeoverID,
            let hostID = activeHostDeviceID,
            !isEnded
        else { return }
        let batch = pendingInputs
        pendingInputs.removeAll(keepingCapacity: true)
        let req = TakeoverUpdateRequest(
            takeoverID: takeoverID,
            geometryGeneration: geometryGeneration,
            ackedFrameSequence: lastAckedSequence > 0 ? lastAckedSequence : nil,
            events: batch
        )
        if let response = try? await bridge.updateTakeover(req, on: hostID) {
            applyUpdateResponse(response)
        }
    }

    private func sendAck(sequence: Int, requestKeyFrame: Bool) {
        guard let takeoverID = activeTakeoverID, let hostID = activeHostDeviceID, !isEnded else { return }
        let req = TakeoverUpdateRequest(
            takeoverID: takeoverID,
            geometryGeneration: geometryGeneration,
            ackedFrameSequence: sequence,
            requestKeyFrame: requestKeyFrame
        )
        Task { [weak self] in
            if let response = try? await self?.bridge.updateTakeover(req, on: hostID) {
                self?.applyUpdateResponse(response)
            }
        }
    }

    private func applyUpdateResponse(_ response: TakeoverUpdateResponse) {
        if response.geometryGeneration > 0 {
            geometryGeneration = response.geometryGeneration
        }
        textInputFocused = response.textInputFocused
    }

    private func teardownLocalState() {
        streamTask?.cancel()
        streamTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        flushTask?.cancel()
        flushTask = nil
        pendingInputs.removeAll()
        activeTakeoverID = nil
        activeHostDeviceID = nil
        geometryGeneration = 0
        lastAckedSequence = 0
        textInputFocused = false
        currentImage = nil
        decoder.invalidate()
    }

    private static func message(for reason: TakeoverEndReason, hostName: String) -> String {
        switch reason {
        case .userDone: String(localized: "Done.")
        case .userClosed: String(localized: "Closed.")
        case .hostStopped: String(localized: "Stopped on \(hostName).")
        case .targetClosed: String(localized: "That page or window closed on \(hostName).")
        case .permissionRevoked: String(localized: "Live Page permission was turned off on \(hostName).")
        case .spaceLocked: String(localized: "That Space was locked on \(hostName).")
        case .timedOut: String(localized: "Live Page timed out.")
        case .sessionReplaced: String(localized: "Opened on another device.")
        case .disconnected: String(localized: "Lost connection to \(hostName).")
        }
    }
}
