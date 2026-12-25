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
        (id, kind, title, siteHost) = (wire.id, wire.kind == .app ? .app : .tab, wire.title, wire.siteHost)
        (urlString, bundleID, isWorking) = (wire.urlString, wire.bundleID, wire.isWorking)
        (isAgentTab, previewJPEG) = (wire.isAgentTab, wire.previewJPEG)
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
        id: UUID = UUID(), hostDeviceID: UUID, hostName: String, chatID: UUID, remoteSessionID: UUID,
        target: Target, title: String, siteHost: String, isManualTakeover: Bool = false
    ) {
        (self.id, self.hostDeviceID, self.hostName, self.chatID) = (id, hostDeviceID, hostName, chatID)
        (self.remoteSessionID, self.target, self.title, self.siteHost) = (remoteSessionID, target, title, siteHost)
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
            keyCode: keyCode, modifiers: TakeoverModifiers(rawValue: modifiers), text: text)
    }
}

// MARK: - Hardware H.264 / JPEG Frame Decoder

/// Decodes incoming `TakeoverFrameEvent` payloads (hardware H.264 AVCC or JPEG) into `CGImage` frames.
final class AskTakeoverDecoder: @unchecked Sendable {
    // MARK: - Variables

    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var formatDescription: CMVideoFormatDescription?
    private var lastSPS: Data?
    private var lastPPS: Data?
    private var lastDecoded: CGImage?

    // MARK: - Initializers

    deinit { invalidate() }

    // MARK: - Actions

    func decode(_ frame: TakeoverFrameEvent) -> CGImage? {
        switch frame.encoding {
        case .jpeg: Self.decodeJPEG(frame.payload)
        case .h264AVCC: decodeH264(frame)
        }
    }

    func invalidate() {
        let active = lock.withLock { () -> VTDecompressionSession? in
            defer { (session, formatDescription, lastSPS, lastPPS, lastDecoded) = (nil, nil, nil, nil, nil) }
            return session
        }
        if let active {
            VTDecompressionSessionWaitForAsynchronousFrames(active)
            VTDecompressionSessionInvalidate(active)
        }
    }

    static func decodeJPEG(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private func decodeH264(_ frame: TakeoverFrameEvent) -> CGImage? {
        if frame.isKeyFrame, let sps = frame.sps, let pps = frame.pps { ensureSession(sps: sps, pps: pps) }
        let (activeSession, activeFormat) = lock.withLock { (session, formatDescription) }
        let count = frame.payload.count
        guard let activeSession, let activeFormat, count > 0 else { return nil }

        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &blockBuffer)
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer,
            frame.payload.withUnsafeBytes({ bytes in
                bytes.baseAddress.map {
                    CMBlockBufferReplaceDataBytes(
                        with: $0, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: count)
                } ?? -1
            }) == kCMBlockBufferNoErr
        else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = count
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: Int64(frame.sequence), timescale: 30), decodeTimeStamp: .invalid)
        guard
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, formatDescription: activeFormat,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                sampleSizeArray: &sampleSize, sampleBufferOut: &sampleBuffer) == noErr, let sampleBuffer
        else { return nil }

        lock.withLock { lastDecoded = nil }
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            activeSession, sampleBuffer: sampleBuffer, flags: [], infoFlagsOut: &infoFlags
        ) { [weak self] status, _, imageBuffer, _, _ in
            guard let self, status == noErr, let imageBuffer else { return }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(imageBuffer, options: nil, imageOut: &image)
            if let image { self.lock.withLock { self.lastDecoded = image } }
        }
        guard status == noErr else { return nil }
        VTDecompressionSessionWaitForAsynchronousFrames(activeSession)
        return lock.withLock {
            defer { lastDecoded = nil }
            return lastDecoded
        }
    }

    private func ensureSession(sps: Data, pps: Data) {
        let (matches, stale) = lock.withLock { () -> (Bool, VTDecompressionSession?) in
            if session != nil, lastSPS == sps, lastPPS == pps { return (true, nil) }
            defer { (session, formatDescription) = (nil, nil) }
            return (false, session)
        }
        if matches { return }
        if let stale { VTDecompressionSessionInvalidate(stale) }

        var format: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                    let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress
                else { return -1 }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: [spsPtr, ppsPtr],
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard status == noErr, let format else { return }
        var created: VTDecompressionSession?
        let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        guard
            VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &created) == noErr,
            let created
        else { return }
        lock.withLock { (session, formatDescription, lastSPS, lastPPS) = (created, format, sps, pps) }
    }
}

// MARK: - Client Takeover & Remote Surfaces Controller

/// Client coordinator driving remote Live Page sessions, 2FA handoff, and remote surface cards.
@Observable
@MainActor
final class AskTakeoverController {
    // MARK: - Types

    private struct ThreadSurfaceState {
        let hostDeviceID: UUID
        let remoteSessionID: UUID
        var surfaces: [AskRemoteSurface]
    }

    // MARK: - Variables

    private(set) var currentImage: CGImage?
    private(set) var contentSize: CGSize = CGSize(width: 1280, height: 800)
    private(set) var siteHost = ""
    private(set) var title = ""
    private(set) var hostName = ""
    private(set) var isWaitingApproval = false
    private(set) var isOpening = false
    private(set) var textInputFocused = false
    private(set) var statusMessage: String?
    private(set) var isEnded = false
    private var surfaceStateByThread: [UUID: ThreadSurfaceState] = [:]

    @ObservationIgnored private let bridge: OhmDeviceLinkBridge
    @ObservationIgnored private let decoder = AskTakeoverDecoder()
    @ObservationIgnored private var refreshGenerationByThread: [UUID: UInt64] = [:]
    @ObservationIgnored private var activeTakeoverID: UUID?
    @ObservationIgnored private var activeHostDeviceID: UUID?
    @ObservationIgnored private var geometryGeneration = 0
    @ObservationIgnored private var lastAckedSequence = 0
    @ObservationIgnored private var pendingInputs: [TakeoverInputEvent] = []
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge) { self.bridge = bridge }

    // MARK: - Actions - Remote Agent Surfaces

    func surfaces(for threadID: UUID) -> [AskRemoteSurface] { surfaceStateByThread[threadID]?.surfaces ?? [] }

    func surfaces(for threadID: UUID, hostDeviceID: UUID?, remoteSessionID: UUID?) -> [AskRemoteSurface] {
        guard let hostDeviceID, let remoteSessionID, let state = surfaceStateByThread[threadID],
            state.hostDeviceID == hostDeviceID, state.remoteSessionID == remoteSessionID
        else { return [] }
        return state.surfaces
    }

    @discardableResult
    func refreshSurfaces(
        for threadID: UUID, remoteSessionID: UUID, hostDeviceID: UUID, includePreviews: Bool = true
    ) async -> Bool {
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
            surfaceStateByThread[threadID] = ThreadSurfaceState(
                hostDeviceID: hostDeviceID, remoteSessionID: remoteSessionID,
                surfaces: wire.map(AskRemoteSurface.init))
            return true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                refreshGenerationByThread[threadID] == generation
            else { return false }
            surfaceStateByThread[threadID] = nil
            return false
        }
    }

    func closeSurface(_ surfaceID: UUID, in threadID: UUID, remoteSessionID: UUID, hostDeviceID: UUID) async {
        guard
            (try? await bridge.closeRemoteSurface(chatID: remoteSessionID, surfaceID: surfaceID, on: hostDeviceID))
                == true
        else { return }
        _ = nextRefreshGeneration(for: threadID)
        guard var state = surfaceStateByThread[threadID],
            state.hostDeviceID == hostDeviceID, state.remoteSessionID == remoteSessionID
        else { return }
        state.surfaces.removeAll { $0.id == surfaceID }
        surfaceStateByThread[threadID] = state.surfaces.isEmpty ? nil : state
    }

    func clearSurfaces(for threadID: UUID) {
        _ = nextRefreshGeneration(for: threadID)
        surfaceStateByThread[threadID] = nil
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

    // MARK: - Actions - Live Page Session

    func start(_ request: AskTakeoverRequest, viewportSize: CGSize) {
        teardownLocalState()
        (isOpening, isEnded, statusMessage) = (true, false, nil)
        (siteHost, title, hostName, activeHostDeviceID) = (
            request.siteHost, request.title, request.hostName, request.hostDeviceID
        )

        let (width, height) = Self.clampedViewport(viewportSize)
        let wireRequest = TakeoverOpenRequest(
            target: request.wireTarget, viewportWidth: width, viewportHeight: height, prefersH264: true)

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (response, events) = try await self.bridge.openTakeover(wireRequest, on: request.hostDeviceID)
                guard !Task.isCancelled else { return }
                (self.activeTakeoverID, self.geometryGeneration) = (response.takeoverID, response.geometryGeneration)
                self.contentSize = CGSize(width: max(1, response.contentWidth), height: max(1, response.contentHeight))
                if !response.siteHost.isEmpty { self.siteHost = response.siteHost }
                if !response.title.isEmpty { self.title = response.title }
                if !response.hostName.isEmpty { self.hostName = response.hostName }
                (self.isWaitingApproval, self.isOpening) = (response.isWaitingApproval, false)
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
                (self.isOpening, self.isEnded, self.statusMessage) = (false, true, error.localizedDescription)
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
        let (width, height) = Self.clampedViewport(size)
        Task { [weak self] in await self?.sendUpdate(viewportWidth: width, viewportHeight: height) }
    }

    @discardableResult
    func stop(personDone: Bool) async -> Bool {
        let (takeoverID, hostID) = (activeTakeoverID, activeHostDeviceID)
        teardownLocalState()
        guard let takeoverID, let hostID else { return false }
        do {
            try await bridge.stopTakeover(
                TakeoverStopRequest(takeoverID: takeoverID, personDone: personDone), on: hostID)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Mutators

    private func handle(_ event: TakeoverStreamEvent) async {
        switch event {
        case .frame(let frame):
            geometryGeneration = frame.geometryGeneration
            textInputFocused = frame.textInputFocused
            if frame.width > 0, frame.height > 0 { contentSize = CGSize(width: frame.width, height: frame.height) }
            let decoder = self.decoder
            let decoded = await Task.detached(priority: .userInitiated) { decoder.decode(frame) }.value
            guard activeTakeoverID == frame.takeoverID else { return }
            if let decoded { currentImage = decoded }
            lastAckedSequence = max(lastAckedSequence, frame.sequence)
            Task { [weak self] in await self?.sendUpdate(acked: frame.sequence, requestKeyFrame: decoded == nil) }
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
                guard let self, self.activeTakeoverID != nil, self.activeHostDeviceID != nil, !self.isEnded else {
                    return
                }
                await self.sendUpdate()
            }
        }
    }

    private func flushInputs() async {
        flushTask = nil
        guard !pendingInputs.isEmpty else { return }
        let batch = pendingInputs
        pendingInputs.removeAll(keepingCapacity: true)
        await sendUpdate(events: batch)
    }

    private func sendUpdate(
        acked: Int? = nil, requestKeyFrame: Bool = false, viewportWidth: Int? = nil, viewportHeight: Int? = nil,
        events: [TakeoverInputEvent] = []
    ) async {
        guard let takeoverID = activeTakeoverID, let hostID = activeHostDeviceID, !isEnded else { return }
        let req = TakeoverUpdateRequest(
            takeoverID: takeoverID, geometryGeneration: geometryGeneration,
            ackedFrameSequence: acked ?? (lastAckedSequence > 0 ? lastAckedSequence : nil),
            viewportWidth: viewportWidth, viewportHeight: viewportHeight, events: events,
            requestKeyFrame: requestKeyFrame)
        if let response = try? await bridge.updateTakeover(req, on: hostID) {
            if response.geometryGeneration > 0 { geometryGeneration = response.geometryGeneration }
            textInputFocused = response.textInputFocused
        }
    }

    private func teardownLocalState() {
        streamTask?.cancel()
        heartbeatTask?.cancel()
        flushTask?.cancel()
        (streamTask, heartbeatTask, flushTask) = (nil, nil, nil)
        pendingInputs.removeAll()
        (activeTakeoverID, activeHostDeviceID, currentImage) = (nil, nil, nil)
        (geometryGeneration, lastAckedSequence, textInputFocused) = (0, 0, false)
        decoder.invalidate()
    }

    private static func clampedViewport(_ size: CGSize) -> (Int, Int) {
        (max(360, min(1440, Int(size.width.rounded()))), max(360, min(1200, Int(size.height.rounded()))))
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
