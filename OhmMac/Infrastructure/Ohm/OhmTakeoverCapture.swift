import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import IOKit.pwr_mgt
import IOSurface
import OSLog
import OhmAgentRuntime
import OhmDeviceLink
import OhmPageProbe
@preconcurrency import ScreenCaptureKit
import Synchronization
import VideoToolbox

// MARK: - Low-Latency Hardware VideoToolbox Encoder

/// Hardware H.264 VideoToolbox encoder with real-time encoding, zero frame reordering,
/// long GOP (keyframes on demand), dynamic bitrate scaling, and idle text paintover.
/// Allocated only while a live stream is active.
final class OhmTakeoverEncoder: @unchecked Sendable {
    // MARK: - Types

    struct EncodedFrame: Sendable {
        let isKeyFrame: Bool
        let width: Int
        let height: Int
        let parameterSets: [Data]
        let payload: Data
        let captureHostTimeNs: UInt64
    }

    struct DesktopSample: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let captureHostTimeNs: UInt64

        init(buffer: CVPixelBuffer, captureHostTimeNs: UInt64 = DispatchTime.now().uptimeNanoseconds) {
            self.buffer = buffer
            self.captureHostTimeNs = captureHostTimeNs
        }
    }

    // MARK: - Variables

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var configuredSize = (width: 0, height: 0)
    private var configuredFPS = 60
    private var targetBitrate = 0
    private var paintoverActive = false
    private var pool: CVPixelBufferPool?
    private var pooledSize = (0, 0)
    private var invalidated = false
    private var rateController: MediaRateController?

    // MARK: - Initializers

    deinit { invalidate() }

    // MARK: - Actions - Lifecycle

    func invalidate() {
        let active = lock.withLock {
            invalidated = true
            let current = session
            session = nil
            configuredSize = (0, 0)
            pool = nil
            return current
        }
        guard let active else { return }
        VTCompressionSessionInvalidate(active)
    }

    func recordFeedback(_ feedback: MediaFeedback) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            guard var rc = rateController, let session, !invalidated else { return }
            let isChanged = rc.recordFeedback(feedback, nowNs: nowNs)
            rateController = rc
            if isChanged {
                targetBitrate = rc.targetBitrate
                Self.applyBitrate(rc.targetBitrate, to: session)
            }
        }
    }

    // MARK: - Actions - Encoding

    /// Encodes a hardware `CVPixelBuffer` (zero-copy IOSurface) asynchronously via VideoToolbox.
    func encode(
        _ sample: DesktopSample, fps: Int = 60, forceKeyFrame: Bool, paintover: Bool = false
    ) async -> EncodedFrame? {
        let buffer = sample.buffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let session = ensureSession(width: width, height: height, fps: fps) else { return nil }
        lock.withLock {
            if paintoverActive != paintover {
                paintoverActive = paintover
                let bitrate = paintover ? min(45_000_000, targetBitrate * 2) : targetBitrate
                Self.applyBitrate(bitrate, to: session)
                Self.applyPaintover(paintover, to: session)
            }
        }
        let props: CFDictionary? =
            forceKeyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        let captureNs = sample.captureHostTimeNs
        return await withCheckedContinuation { continuation in
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: buffer, presentationTimeStamp: pts,
                duration: CMTime(value: 1, timescale: Int32(max(1, fps))),
                frameProperties: props, infoFlagsOut: nil
            ) { result, infoFlags, output in
                guard result == noErr, let output else {
                    if infoFlags.contains(.frameDropped) {
                        OhmTakeoverCapture.logger.debug(
                            "VideoToolbox dropped \(width)x\(height) @ \(fps)fps (forceKeyFrame=\(forceKeyFrame))")
                    }
                    return continuation.resume(returning: nil)
                }
                continuation.resume(
                    returning: Self.extractFrame(
                        from: output, width: width, height: height, captureHostTimeNs: captureNs))
            }
            if status != noErr { continuation.resume(returning: nil) }
        }
    }

    /// Encodes a `CGImage` (used for redacted browser tabs and Android emulators).
    func encodeImage(
        _ image: CGImage, fps: Int = 60, forceKeyFrame: Bool, paintover: Bool = false,
        captureHostTimeNs: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) async -> EncodedFrame? {
        let width = max(2, image.width / 2 * 2)
        let height = max(2, image.height / 2 * 2)
        guard let buffer = makePixelBuffer(from: image, width: width, height: height) else { return nil }
        return await encode(
            DesktopSample(buffer: buffer, captureHostTimeNs: captureHostTimeNs),
            fps: fps, forceKeyFrame: forceKeyFrame, paintover: paintover)
    }

    // MARK: - Actions - Session Setup

    private func ensureSession(width: Int, height: Int, fps: Int) -> VTCompressionSession? {
        let (existing, stale): (VTCompressionSession?, VTCompressionSession?) = lock.withLock {
            if let session, configuredSize == (width, height), configuredFPS == fps { return (session, nil) }
            let previous = session
            session = nil
            configuredSize = (0, 0)
            return (nil, previous)
        }
        if let existing { return existing }
        if let stale { VTCompressionSessionInvalidate(stale) }

        let spec: CFDictionary =
            [
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue!
            ] as CFDictionary
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: spec, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { return nil }

        let rc = MediaRateController(width: width, height: height, fps: fps)
        for (key, value): (CFString, CFTypeRef) in [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_MaxFrameDelayCount, 0 as CFNumber),
            (kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
            // Long GOP (10s @ 60fps, 5s @ 120fps); keyframes arrive on demand, resize, or loss.
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 600 as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber),
        ] { VTSessionSetProperty(created, key: key, value: value) }
        Self.applyBitrate(rc.targetBitrate, to: created)
        VTCompressionSessionPrepareToEncodeFrames(created)

        return lock.withLock {
            guard !invalidated else {
                VTCompressionSessionInvalidate(created)
                return nil
            }
            session = created
            configuredSize = (width, height)
            configuredFPS = fps
            rateController = rc
            targetBitrate = rc.targetBitrate
            paintoverActive = false
            return created
        }
    }

    private static func applyBitrate(_ bitrate: Int, to session: VTCompressionSession) {
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        // Generous burst allowance so IDR keyframes never stall or get dropped.
        let limits: [NSNumber] = [NSNumber(value: max(512_000, bitrate / 2)), 0.5]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
    }

    private static func applyPaintover(_ active: Bool, to session: VTCompressionSession) {
        VTSessionSetProperty(
            session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
            value: active ? kCFBooleanFalse : kCFBooleanTrue)
        let quality: Double = active ? 0.94 : 0.68
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: quality as CFNumber)
        let maxQP: Int = active ? 15 : 36
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxAllowedFrameQP, value: maxQP as CFNumber)
    }

    private static func extractFrame(
        from sampleBuffer: CMSampleBuffer, width: Int, height: Int, captureHostTimeNs: UInt64
    ) -> EncodedFrame? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        guard length > 0 else { return nil }
        var payload = Data(count: length)
        let status = payload.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return nil }
        let attachments =
            CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyFrame = !((attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        var params: [Data] = []
        if isKeyFrame, let desc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            for index in 0..<2 {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                let psStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    desc, parameterSetIndex: index, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if psStatus == noErr, let ptr, size > 0 { params.append(Data(bytes: ptr, count: size)) }
            }
        }
        return EncodedFrame(
            isKeyFrame: isKeyFrame, width: width, height: height, parameterSets: params,
            payload: payload, captureHostTimeNs: captureHostTimeNs)
    }

    private func makePixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        let current: CVPixelBufferPool? = lock.withLock {
            guard !invalidated else { return nil }
            if pooledSize == (width, height), let pool { return pool }
            let attrs: [CFString: Any] = [
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            ]
            var created: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &created) == kCVReturnSuccess else {
                return nil
            }
            pool = created
            pooledSize = (width, height)
            return created
        }
        var pixelBuffer: CVPixelBuffer?
        guard let current, CVPixelBufferPoolCreatePixelBuffer(nil, current, &pixelBuffer) == kCVReturnSuccess,
            let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
            Self.makeContext(
                data: base, width: width, height: height, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
                drawing: image) != nil
        else { return nil }
        return pixelBuffer
    }

    static func downscale(_ image: CGImage, factor: CGFloat) -> CGImage? {
        let width = max(2, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(2, Int((CGFloat(image.height) * factor).rounded()))
        return makeContext(
            data: nil, width: width, height: height, bytesPerRow: 0,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue, drawing: image)?.makeImage()
    }

    private static func makeContext(
        data: UnsafeMutableRawPointer?, width: Int, height: Int, bytesPerRow: Int, bitmapInfo: UInt32,
        drawing image: CGImage
    ) -> CGContext? {
        guard
            let context = CGContext(
                data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo)
        else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
}

// MARK: - Live Target Capture

/// A simulator or emulator a chat works in, as one viewer sees it.
struct OhmTakeoverDevice: Sendable {
    let id: String
    let name: String
    let isAppleSimulator: Bool
    let viewer: String
    let size: CGSize

    init(_ device: OhmDeviceInfo, viewer: String) {
        (id, name, isAppleSimulator, self.viewer) = (device.id, device.name, device.platform.isAppleSimulator, viewer)
        let surface = isAppleSimulator ? OhmDeviceController.shared.captureIOSurface(for: id) : nil
        let pixels =
            surface.map { CGSize(width: IOSurfaceGetWidth($0), height: IOSurfaceGetHeight($0)) }
            ?? device.screenSize ?? CGSize(width: 1080, height: 2400)
        size = Self.points(pixels)
    }

    func size(isWide: Bool?) -> CGSize {
        guard let isWide, isWide != (size.width > size.height) else { return size }
        return CGSize(width: size.height, height: size.width)
    }

    static func points(_ pixels: CGSize) -> CGSize {
        let isPhone = min(pixels.width, pixels.height) < 0.6 * max(pixels.width, pixels.height)
        let scale: CGFloat = isPhone ? 3 : 2
        return CGSize(width: max(1, pixels.width / scale), height: max(1, pixels.height / scale))
    }
}

/// Decides which pictures of a shared display may leave this Mac, off the main actor.
protocol OhmPictureGuard: AnyObject, Sendable {
    /// Lets a picture just taken be encoded, or answers nil when it may not be, or not yet.
    nonisolated func admit() -> UInt64?
    /// Runs `send` if what `admit` answered still holds, and answers whether that sent it.
    nonisolated func send(admittedAt ticket: UInt64, _ send: () -> Bool) -> Bool
}

/// Captures frames from displays, windows, browser tabs, and simulators over one low-latency VideoToolbox pipeline.
/// Holds zero resources when stopped.
@MainActor
final class OhmTakeoverCapture {
    // MARK: - Types

    enum Source {
        case browserPage(BrowserPage)
        case appWindow(OhmUsedApp?, OhmMacComputerWindow)
        case desktop(SCContentFilter)
        case device(OhmTakeoverDevice)
    }

    private struct DeviceFrame: Equatable {
        let surface: IOSurfaceID
        let seed: UInt32
    }

    private struct DeviceSurface: @unchecked Sendable {
        let surface: IOSurfaceRef
    }

    /// Where encoded frames go, and whether there is room for another.
    private struct Delivery: Sendable {
        let hasCapacity: @Sendable () -> Bool
        let emit: @Sendable (OhmTakeoverEncoder.EncodedFrame) -> Bool
    }

    /// Keeps the displays on while someone elsewhere watches them, for as long as it is kept.
    private final class AwakeHold {
        private var id = IOPMAssertionID(kIOPMNullAssertionID)

        init() {
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Ohm Screen Sharing" as CFString, &id)
        }

        deinit { IOPMAssertionRelease(id) }
    }

    private enum Capture {
        case picture(CGImage)
        case sample(OhmTakeoverEncoder.DesktopSample)
        case unchanged
        case unavailable
    }

    /// 1-slot latest-surface mailbox for ScreenCaptureKit (never queues old frames behind encode/send).
    /// Schedules one cancellable paintover refinement pass when the picture rests so text turns razor sharp.
    final class DesktopOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        let wake = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        private let lock = NSLock()
        private let refineQueue = DispatchQueue(label: "app.ohm.takeover-capture.refine", qos: .userInitiated)
        private var latest: OhmTakeoverEncoder.DesktopSample?
        private var dirty = false
        private var nextIsPaintover = false
        private var refineItem: DispatchWorkItem?
        private var stallItem: DispatchWorkItem?
        private var invalidated = false
        private let failed: @Sendable (DesktopOutput, _ byPerson: Bool) -> Void
        var isValid: Bool { lock.withLock { !invalidated } }

        init(failed: @escaping @Sendable (DesktopOutput, _ byPerson: Bool) -> Void) { self.failed = failed }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let userStopped = (error as? SCStreamError)?.code == .userStopped
            invalidate()
            if !userStopped { OhmTakeoverCapture.logger.error("Capture stream stopped: \(error.localizedDescription)") }
            failed(self, userStopped)
        }

        func invalidate() {
            lock.withLock {
                invalidated = true
                for item in [refineItem, stallItem] { item?.cancel() }
                (refineItem, stallItem) = (nil, nil)
                latest = nil
                dirty = false
            }
            wake.continuation.finish()
        }

        func stream(
            _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
        ) {
            guard type == .screen, sampleBuffer.isValid,
                let info =
                    (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]])?.first,
                let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
            else { return }
            if status == .stopped { return stall(for: .seconds(0)) }
            if status == .blank || status == .suspended { return stall(for: .seconds(1)) }
            guard status == .complete, (info[.dirtyRects] as? NSArray)?.count != 0,
                let buffer = sampleBuffer.imageBuffer, CVPixelBufferGetIOSurface(buffer) != nil,
                CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            else { return }
            store(.init(buffer: buffer, captureHostTimeNs: DispatchTime.now().uptimeNanoseconds))
        }

        /// The picture went away. Unless another comes within `patience`, the capture has to start over.
        private func stall(for patience: DispatchTimeInterval) {
            let item = DispatchWorkItem { [weak self] in
                guard let self, isValid else { return }
                invalidate()
                failed(self, false)
            }
            let isFirst = lock.withLock {
                guard !invalidated, stallItem == nil else { return false }
                stallItem = item
                return true
            }
            if isFirst { refineQueue.asyncAfter(deadline: .now() + patience, execute: item) }
        }

        func store(_ sample: OhmTakeoverEncoder.DesktopSample) {
            let work = DispatchWorkItem { [weak self] in self?.refine() }
            let isStored = lock.withLock {
                guard !invalidated else { return false }
                latest = sample
                dirty = true
                nextIsPaintover = false
                for item in [refineItem, stallItem] { item?.cancel() }
                (refineItem, stallItem) = (work, nil)
                return true
            }
            guard isStored else { return }
            refineQueue.asyncAfter(deadline: .now() + .milliseconds(160), execute: work)
            wake.continuation.yield()
        }

        private func refine() {
            lock.withLock {
                guard !invalidated, latest != nil else { return }
                dirty = true
                nextIsPaintover = true
                wake.continuation.yield()
            }
        }

        /// Puts back what was taken but may not be sent yet.
        func putBack() { lock.withLock { dirty = latest != nil } }

        func takeMarked(force: Bool) -> (sample: OhmTakeoverEncoder.DesktopSample, paintover: Bool)? {
            lock.withLock {
                guard !invalidated, dirty || force, let latest else { return nil }
                let paintover = dirty && nextIsPaintover && !force
                dirty = false
                nextIsPaintover = false
                return (latest, paintover)
            }
        }
    }

    // MARK: - Static Variables

    fileprivate nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "TakeoverCapture")
    private static let fallbackViewport = CGSize(width: 1280, height: 800)
    private static let devicePreviewWidth: CGFloat = 400
    /// macOS interrupts a capture for reasons that pass, such as a display that changes its mode.
    private static let restartDelays: [Duration] = [.milliseconds(100), .milliseconds(600), .seconds(2)]
    private nonisolated static let imageContext = CIContext(options: [.cacheIntermediates: false])

    // MARK: - Variables

    private let source: Source
    private let audience: SecretFieldCover.Audience
    private let encoder = OhmTakeoverEncoder()
    private let sampleQueue = DispatchQueue(label: "app.ohm.takeover-capture.stream", qos: .userInteractive)
    private let outputBox = Mutex<DesktopOutput?>(nil)
    private var desktopOutput: DesktopOutput? {
        get { outputBox.withLock { $0 } }
        set { outputBox.withLock { $0 = newValue } }
    }
    private var desktopConfiguration: SCStreamConfiguration?
    /// What the stream there is now was made with or changed to, or what the next one starts with.
    private var activeFilter: SCContentFilter?
    /// Whether that stream runs already. One that is still starting takes no change that can be relied on.
    private var isStreaming = false
    private let startCapture: @MainActor (SCStream, SCContentFilter) async throws -> Void
    private var stream: SCStream?
    private var streamTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var shownFingerprint: SHA256Digest?
    private var shownDeviceFrame: DeviceFrame?
    private(set) var deviceIsWide: Bool?
    private var isChanging = true
    private final class ForceKeyFlag: Sendable {
        private let state = Mutex(true)
        var value: Bool { state.withLock { $0 } }
        func set() { state.withLock { $0 = true } }
        func take() -> Bool {
            state.withLock {
                let current = $0
                $0 = false
                return current
            }
        }
    }

    private let forceKey = ForceKeyFlag()
    private var delivery: Delivery?
    private var awakeHold: AwakeHold?
    /// Starts since the last picture.
    private var restarts = 0
    /// Asked about each picture of a display once it is taken, and again once it is encoded.
    private var pictureGuard: (any OhmPictureGuard)?
    private var media: MediaHostSession?
    private var awaitsCapacity = false
    var onFailure: (@MainActor () -> Void)?
    private var maxWidth: CGFloat
    private var maxHeight: CGFloat?
    private var targetFPS: Int = 60
    private var residency: CorePage.ResidencyHold?
    private var rendering: EnginePage.RenderingHold?
    private let liveDirtyID = UUID()
    private var capturedBounds: CGRect?
    private var capturedDocument: Int?
    private var isStopped = false
    private var lastActivity: ContinuousClock.Instant = .now

    private var bounds: CGRect? {
        switch source {
        case .appWindow(_, let window): window.boundsNow
        case .browserPage(let page): CGRect(origin: .zero, size: page.viewportSize)
        case .desktop, .device: nil
        }
    }
    private var document: Int? {
        if case .browserPage(let page) = source { return page.committedNavigationCount }
        return nil
    }
    var isActive: Bool { !isStopped }
    /// Whether any picture of it ever reached the viewer.
    var hasDelivered: Bool { media?.hasDelivered == true }

    // MARK: - Initializers

    init(
        source: Source, maxWidth: CGFloat, maxHeight: CGFloat? = nil,
        audience: SecretFieldCover.Audience = .anyone,
        startCapture: @escaping @MainActor (SCStream, SCContentFilter) async throws -> Void = { stream, _ in
            try await stream.startCapture()
        }
    ) {
        self.source = source
        self.startCapture = startCapture
        self.audience = audience
        self.maxWidth = max(320, min(3840, maxWidth))
        self.maxHeight = maxHeight.map { max(240, min(3840, $0)) }
        if case .browserPage(let page) = source {
            residency = page.corePage.acquireResidencyHold()
            isStopped = residency == nil
        }
    }

    // MARK: - Actions - Lifecycle

    /// Starts the low-latency H.264 capture loop off the main actor. A display asks `pictureGuard` about each picture,
    /// and holds one back until `retryPicture` when it may not go out yet.
    func startFast(
        targetFPS: Int,
        pictureGuard: (any OhmPictureGuard)? = nil,
        hasCapacity: @escaping @Sendable () -> Bool,
        onFrame: @escaping @Sendable (OhmTakeoverEncoder.EncodedFrame) -> Bool
    ) {
        guard !isStopped, delivery == nil else {
            if isStopped { onFailure?() }
            return
        }
        self.targetFPS = targetFPS >= 120 ? 120 : 60
        self.pictureGuard = pictureGuard
        let delivery = Delivery(hasCapacity: hasCapacity, emit: onFrame)
        self.delivery = delivery
        switch source {
        case .desktop(let filter):
            awakeHold = AwakeHold()
            // It may have been replaced while the media session opened.
            startSCStream(filter: activeFilter ?? filter)
        case .appWindow(let usedApp, let window):
            guard CGPreflightScreenCaptureAccess() else { return fail() }
            awakeHold = AwakeHold()
            usedApp?.setRemoteStreamActive(true)
            startWindowStream(window)
        case .browserPage(let page):
            let size =
                page.viewportSize.width >= 320 && page.viewportSize.height >= 240
                ? page.viewportSize : Self.fallbackViewport
            rendering = page.enginePage.acquireRenderingHold(size: size)
            OhmPagePreviewCoordinator.shared.registerLiveDirtyListener(id: liveDirtyID, page: page) { [weak self] in
                self?.nudge()
            }
            captureTask = Task { [weak self] in await self?.runLoop(delivery) }
        case .device:
            captureTask = Task { [weak self] in await self?.runLoop(delivery) }
        }
    }

    private func startWindowStream(_ window: OhmMacComputerWindow) {
        streamTask = Task { [weak self] in
            let filter = try? await OhmWindowPictures.filter(of: window)
            guard let self, !Task.isCancelled, !isStopped else { return }
            if let filter { startSCStream(filter: filter) } else { restart() }
        }
    }

    private func startSCStream(filter: SCContentFilter) {
        guard let delivery else { return }
        let output = DesktopOutput { [weak self] output, byPerson in
            Task { @MainActor in
                guard let self, self.desktopOutput === output else { return }
                if byPerson { self.fail() } else { self.restart() }
            }
        }
        desktopOutput = output
        (activeFilter, isStreaming) = (filter, false)
        let config = SCStreamConfiguration()
        configureSize(config, filter: filter)
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(targetFPS))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 5
        config.showsCursor = true
        config.capturesAudio = false
        let scStream = SCStream(filter: filter, configuration: config, delegate: output)
        desktopConfiguration = config
        stream = scStream
        forceKey.set()
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                try scStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
                try await startCapture(scStream, filter)
                if stream === scStream { isStreaming = true } else { try? await scStream.stopCapture() }
            } catch {
                if stream === scStream { restart() }
            }
        }
        let encoder = self.encoder
        let fps = self.targetFPS
        let forceKey = self.forceKey
        let pictureGuard = self.pictureGuard
        captureTask = Task.detached(priority: .userInteractive) { [weak self, weak output] in
            guard let output else { return }
            var currentFPS = fps
            var drops = 0
            var isFirst = true
            for await _ in output.wake.stream {
                guard !Task.isCancelled, output.isValid else { return }
                guard delivery.hasCapacity(), let taken = output.takeMarked(force: forceKey.value) else { continue }
                let ticket = pictureGuard?.admit()
                guard pictureGuard == nil || ticket != nil else {
                    output.putBack()
                    continue
                }
                if isFirst { await self?.captured(output) }
                isFirst = false
                let force = forceKey.take()
                let frame = await encoder.encode(
                    taken.sample, fps: currentFPS, forceKeyFrame: force, paintover: taken.paintover && !force)
                guard !Task.isCancelled, output.isValid else { return }
                if let frame {
                    drops = 0
                    let isSent =
                        if let pictureGuard, let ticket {
                            pictureGuard.send(admittedAt: ticket) { delivery.emit(frame) }
                        } else { delivery.emit(frame) }
                    // The next one can't build on what never went out.
                    if !isSent {
                        forceKey.set()
                        output.putBack()
                    }
                } else {
                    drops += 1
                    if drops < 5 {
                        forceKey.set()
                    } else if currentFPS > 60 {
                        currentFPS = 60
                        drops = 0
                        forceKey.set()
                        Self.logger.warning(
                            "Hardware encoder dropped consecutive frames at \(fps) fps; stepping down to 60 fps")
                        Task { @MainActor [weak self] in self?.stepDownSCStreamFrameRate(to: 60) }
                    } else if drops == 5 {
                        Self.logger.warning("Hardware encoder dropped \(drops) consecutive frames at \(currentFPS) fps")
                    }
                }
            }
        }
    }

    private func captured(_ output: DesktopOutput) { if desktopOutput === output { restarts = 0 } }

    /// Starts a display's or window's capture over after macOS interrupted it. The session ends only when that keeps
    /// failing.
    private func restart() {
        guard !isStopped else { return }
        guard restarts < Self.restartDelays.count else { return fail() }
        let delay = Self.restartDelays[restarts]
        restarts += 1
        endSCStream()
        streamTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, let self, !isStopped else { return }
            switch source {
            case .desktop(let filter): startSCStream(filter: activeFilter ?? filter)
            case .appWindow(_, let window):
                OhmWindowPictures.invalidateFilter(for: window.id)
                startWindowStream(window)
            case .browserPage, .device: break
            }
        }
    }

    private func endSCStream() {
        streamTask?.cancel()
        captureTask?.cancel()
        (streamTask, captureTask) = (nil, nil)
        desktopOutput?.invalidate()
        let ended = stream
        (desktopOutput, desktopConfiguration, stream) = (nil, nil, nil)
        if let ended { Task { try? await ended.stopCapture() } }
    }

    /// Shows what `filter` does from when this returns, or throws and leaves the one before. With `discardingPictures`, no
    /// picture made with that one goes out any more. Those under way say nothing of which filter made them, so then a
    /// stream of its own starts for the new one, as it does when the one there is hasn't started yet.
    func replaceFilter(_ filter: SCContentFilter, discardingPictures: Bool) async throws {
        guard !isStopped, let current = stream else {
            // The next stream starts with it.
            activeFilter = filter
            return
        }
        guard isStreaming, !discardingPictures else {
            endSCStream()
            return startSCStream(filter: filter)
        }
        try await current.updateContentFilter(filter)
        // Another stream took its place meanwhile, with the filter before.
        guard stream === current else { throw CancellationError() }
        activeFilter = filter
        forceKey.set()
        if let config = desktopConfiguration, configureSize(config, filter: filter) { applyConfiguration() }
    }

    nonisolated func recordFeedback(_ feedback: MediaFeedback) {
        encoder.recordFeedback(feedback)
        if feedback.requestKeyFrame { forceKey.set() }
        signalCapacity()
    }

    /// There may be room for a frame again.
    nonisolated func signalCapacity() {
        retryPicture()
        Task { @MainActor [weak self] in if self?.awaitsCapacity == true { self?.sleepTask?.cancel() } }
    }

    /// Looks again at a picture that was held back.
    nonisolated func retryPicture() { outputBox.withLock { $0 }?.wake.continuation.yield() }

    private func fail() {
        guard !isStopped else { return }
        stop()
        onFailure?()
    }

    private func stepDownSCStreamFrameRate(to fps: Int) {
        guard !isStopped, targetFPS > fps else { return }
        targetFPS = fps
        guard let config = desktopConfiguration else { return }
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(fps))
        applyConfiguration()
    }

    private func applyConfiguration() {
        guard let config = desktopConfiguration, let stream else { return }
        Task { [weak self] in
            do { try await stream.updateConfiguration(config) } catch {
                if self?.stream === stream { self?.restart() }
            }
        }
    }

    /// Fits `config` to the viewer, and answers whether that changed its size.
    @discardableResult
    private func configureSize(_ config: SCStreamConfiguration, filter: SCContentFilter) -> Bool {
        let size = filter.contentRect.size
        let widthScale = maxWidth / max(1, size.width)
        let heightScale = maxHeight.map { $0 / max(1, size.height) } ?? .greatestFiniteMagnitude
        let scale = min(CGFloat(filter.pointPixelScale), widthScale, heightScale)
        let previous = (config.width, config.height)
        config.width = max(2, Int(size.width * scale) / 2 * 2)
        config.height = max(2, Int(size.height * scale) / 2 * 2)
        return previous != (config.width, config.height)
    }

    func updateViewport(width: CGFloat, height: CGFloat? = nil) {
        let clampedW = max(320, min(3840, width))
        let clampedH = height.map { max(240, min(3840, $0)) }
        let heightChanged =
            switch (clampedH, maxHeight) {
            case (let next?, let old?): abs(next - old) >= 24
            case (nil, nil): false
            default: true
            }
        guard abs(clampedW - maxWidth) >= 24 || heightChanged else { return }
        maxWidth = clampedW
        maxHeight = clampedH ?? maxHeight
        if let filter = activeFilter, let config = desktopConfiguration, configureSize(config, filter: filter) {
            applyConfiguration()
        }
        requestKeyFrame()
    }

    func nudge() {
        lastActivity = .now
        sleepTask?.cancel()
    }

    func requestKeyFrame() {
        forceKey.set()
        signalCapacity()
        nudge()
    }

    /// Thread-safe per-stream frame state shared off the main actor between host and capture.
    final class FastMediaState: Sendable {
        private let state = Mutex((authorized: true, generation: UInt32(1), sequence: UInt32(0), focused: false))
        var isAuthorized: Bool { state.withLock { $0.authorized } }
        func revoke() { state.withLock { $0.authorized = false } }
        func setFocused(_ focused: Bool) { state.withLock { $0.focused = focused } }
        /// Frames go on being counted from where they were, so no acknowledgment of one from before fits one after.
        func setGeneration(_ generation: Int) { state.withLock { $0.generation = UInt32(max(1, generation)) } }
        func nextMeta() -> (UInt32, UInt32, Bool)? {
            state.withLock { s in
                guard s.authorized else { return nil }
                s.sequence &+= 1
                if s.sequence == 0 { s.sequence = 1 }
                return (s.generation, s.sequence, s.focused)
            }
        }
    }

    /// Opens a media session of its own for `peer` and feeds it off the main actor. Only this capture can send into it.
    func startMediaSession(
        for peer: PeerContext, purpose: MediaPurpose, requestedMaxFPS: Int?, fastState: FastMediaState,
        pictureGuard: (any OhmPictureGuard)? = nil,
        onClosed: @escaping @Sendable () -> Void
    ) async -> MediaSessionOffer? {
        let hostMaxFPS = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let targetFPS = min(requestedMaxFPS ?? 60, hostMaxFPS) >= 120 ? 120 : 60
        let opened = await MediaHost.shared.open(
            for: peer, purpose: purpose, maxFPS: targetFPS, codec: .h264,
            onConnected: { [weak self] in
                self?.forceKey.set()
                self?.signalCapacity()
            },
            onFeedback: { [weak self] feedback in self?.recordFeedback(feedback) },
            onClosed: onClosed)
        guard let session = opened else { return nil }
        guard !isStopped else {
            session.close()
            return nil
        }
        media = session
        startFast(
            targetFPS: targetFPS, pictureGuard: pictureGuard,
            hasCapacity: { fastState.isAuthorized && session.hasCapacity },
            onFrame: { encoded in
                guard let (gen, seq, focused) = fastState.nextMeta() else { return false }
                return session.send(
                    MediaFrame(
                        codec: .h264, isKeyFrame: encoded.isKeyFrame, textInputFocused: focused,
                        width: encoded.width, height: encoded.height, geometryGeneration: gen, sequence: seq,
                        captureHostTimeNs: encoded.captureHostTimeNs, parameterSets: encoded.parameterSets,
                        payload: encoded.payload))
            })
        return session.offer
    }

    /// Ends the media session at once, so nothing more leaves this Mac even before the capture stops.
    func closeMedia() {
        media?.close()
        media = nil
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        closeMedia()
        shownFingerprint = nil
        shownDeviceFrame = nil
        sleepTask?.cancel()
        sleepTask = nil
        endSCStream()
        activeFilter = nil
        awakeHold = nil
        encoder.invalidate()
        switch source {
        case .browserPage(let page):
            OhmPagePreviewCoordinator.shared.unregisterLiveDirtyListener(id: liveDirtyID)
            if let rendering { page.enginePage.releaseRendering(rendering) }
            rendering = nil
            residency?.release()
            residency = nil
        case .desktop, .device: break
        case .appWindow(let usedApp, let window):
            if let usedApp {
                usedApp.setRemoteStreamActive(false)
            } else {
                OhmWindowPictures.removeQueue(for: window.pid)
            }
        }
    }

    // MARK: - Actions - Static Previews

    static func snapshotPreview(for source: Source, width: CGFloat = 640) async -> Data? {
        let clamped = max(64, Int(width.rounded()))
        guard let cgImage = await snapshotPreviewImage(for: source, pixelWidth: clamped, pixelHeight: nil) else {
            return nil
        }
        return await Task.detached(priority: .utility) { encodePreview(cgImage, format: .jpeg) }.value
    }

    static func snapshotPreviewImage(
        for source: Source, pixelWidth: Int, pixelHeight: Int?
    ) async -> CGImage? {
        let clampedWidth = max(64, min(1024, pixelWidth))
        let clampedHeight = pixelHeight.map { max(64, min(1024, $0)) }
        let pointWidth: CGFloat
        switch source {
        case .browserPage(let page):
            let hostScale = max(1, page.nativeView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
            let desired = CGFloat(clampedWidth) / hostScale
            let viewportWidth = page.viewportSize.width
            pointWidth = viewportWidth > 0 ? min(viewportWidth, max(1, desired)) : max(1, desired)
        case .appWindow: pointWidth = CGFloat(clampedWidth)
        case .device: pointWidth = min(CGFloat(clampedWidth), devicePreviewWidth)
        case .desktop: return nil
        }
        guard let captured = await captureOnce(for: source, width: pointWidth) else { return nil }
        guard let targetHeight = clampedHeight else { return captured }
        return await Task.detached(priority: .utility) {
            exactPreviewFit(captured, targetWidth: clampedWidth, targetHeight: targetHeight)
        }.value
    }

    nonisolated static func encodePreview(
        _ image: CGImage, format: PreviewImageFormat, maxBytes: Int = TakeoverWire.maxPreviewPayloadBytes
    ) -> Data? {
        let uti: CFString = format == .heic ? "public.heic" as CFString : "public.jpeg" as CFString
        var quality: CGFloat = format == .heic ? 0.75 : 0.78
        let minQuality: CGFloat = format == .heic ? 0.4 : 0.35
        let step: CGFloat = format == .heic ? 0.12 : 0.14
        var current = image
        for _ in 0..<4 {
            let output = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(output, uti, 1, nil) else { return nil }
            CGImageDestinationAddImage(
                dest, current, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(dest), output.length > 0, output.length <= maxBytes {
                return output as Data
            }
            quality = max(minQuality, quality - step)
            if format == .jpeg, current.width > 640, let scaled = OhmTakeoverEncoder.downscale(current, factor: 0.75) {
                current = scaled
            }
        }
        return nil
    }

    nonisolated static func exactPreviewFit(_ image: CGImage, targetWidth: Int, targetHeight: Int) -> CGImage? {
        guard image.width > 0, image.height > 0, targetWidth > 0, targetHeight > 0 else { return nil }
        if image.width <= targetWidth {
            let cropHeight = min(image.height, targetHeight)
            if image.width == targetWidth && image.height == cropHeight { return image }
            return image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: cropHeight)) ?? image
        }
        let scale = CGFloat(targetWidth) / CGFloat(image.width)
        let scaledHeight = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let outHeight = min(targetHeight, scaledHeight)
        let space =
            image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard
            let context = CGContext(
                data: nil, width: targetWidth, height: outHeight, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .high
        context.draw(
            image,
            in: CGRect(
                x: 0, y: CGFloat(outHeight - scaledHeight), width: CGFloat(targetWidth), height: CGFloat(scaledHeight)))
        return context.makeImage()
    }

    static func ensureDetachedBounds(for page: BrowserPage) {
        if page.nativeView.window == nil, page.nativeView.bounds.width < 1 || page.nativeView.bounds.height < 1 {
            page.nativeView.frame = CGRect(origin: .zero, size: fallbackViewport)
        }
    }

    private static func captureOnce(for source: Source, width: CGFloat) async -> CGImage? {
        switch source {
        case .browserPage(let page):
            ensureDetachedBounds(for: page)
            return await page.coveredPicture(width: width, for: .anyone)?.image
        case .desktop: return nil
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess(),
                var pictures = try? await OhmWindowPictures(window, side: width)
            else { return nil }
            return try? await pictures.next()
        case .device(let device): return await devicePicture(of: device, width: min(width, devicePreviewWidth))
        }
    }

    private static func devicePicture(of device: OhmTakeoverDevice, width: CGFloat) async -> CGImage? {
        let controller = OhmDeviceController.shared
        if device.isAppleSimulator, let surface = controller.captureIOSurface(for: device.id) {
            let source = DeviceSurface(surface: surface)
            return await Task.detached(priority: .userInitiated) {
                picture(of: CIImage(ioSurface: source.surface), width: width)
            }.value
        }
        guard let image = try? await controller.captureFrame(for: device.id) else { return nil }
        return await Task.detached(priority: .userInitiated) { picture(of: CIImage(cgImage: image), width: width) }
            .value
    }

    private nonisolated static func picture(of image: CIImage, width: CGFloat) -> CGImage? {
        let scale = min(1, width / max(1, image.extent.width))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        let size = CGSize(
            width: max(1, scaled.extent.width.rounded(.down)), height: max(1, scaled.extent.height.rounded(.down)))
        return imageContext.createCGImage(
            scaled, from: CGRect(origin: scaled.extent.origin, size: size), format: .BGRA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    // MARK: - Actions - Tab & Simulator Capture Loop (60 fps)

    private func runLoop(_ delivery: Delivery) async {
        let activeInterval: Duration = .nanoseconds(16_666_667)
        /// An acknowledgment ends the wait early.
        let capacityWait: Duration = .milliseconds(100)
        var sentFirst = false
        var drops = 0
        var paintoverDue: ContinuousClock.Instant?
        var lastCGImage: CGImage?
        var lastSample: OhmTakeoverEncoder.DesktopSample?

        while !Task.isCancelled && !isStopped {
            if !delivery.hasCapacity() {
                awaitsCapacity = true
                await rest(until: .now + capacityWait)
                awaitsCapacity = false
                continue
            }
            let started = ContinuousClock.now
            let captureNs = DispatchTime.now().uptimeNanoseconds
            let currentBounds = bounds
            if capturedBounds != currentBounds || capturedDocument != document { requestKeyFrame() }
            capturedBounds = currentBounds
            capturedDocument = document
            let force = forceKey.take()

            // Sharp text paintover pass when a browser tab comes to rest.
            if !force, let due = paintoverDue, due <= .now {
                paintoverDue = nil
                let refined: OhmTakeoverEncoder.EncodedFrame?
                if let lastSample {
                    refined = await encoder.encode(lastSample, fps: targetFPS, forceKeyFrame: false, paintover: true)
                } else if let lastCGImage {
                    refined = await encoder.encodeImage(
                        lastCGImage, fps: targetFPS, forceKeyFrame: false, paintover: true,
                        captureHostTimeNs: captureNs)
                } else {
                    refined = nil
                }
                if let frame = refined, !isStopped, !Task.isCancelled { _ = delivery.emit(frame) }
                continue
            }

            let capture = await captureTabOrDevice(refresh: force, captureNs: captureNs)
            guard !isStopped, !Task.isCancelled else { return }
            let encoded: OhmTakeoverEncoder.EncodedFrame?
            var attemptedEncode = false
            switch capture {
            case .sample(let sample):
                lastSample = sample
                lastCGImage = nil
                attemptedEncode = true
                encoded = await encoder.encode(
                    sample, fps: targetFPS, forceKeyFrame: force || !sentFirst, paintover: false)
            case .picture(let image):
                lastCGImage = image
                lastSample = nil
                attemptedEncode = true
                encoded = await encoder.encodeImage(
                    image, fps: targetFPS, forceKeyFrame: force || !sentFirst, paintover: false,
                    captureHostTimeNs: captureNs)
            case .unchanged:
                encoded = nil
            case .unavailable:
                encoded = nil
                if force { requestKeyFrame() }
            }

            if let frame = encoded, !isStopped, !Task.isCancelled {
                drops = 0
                if delivery.emit(frame) {
                    sentFirst = true
                    lastActivity = .now
                    paintoverDue = .now + .milliseconds(160)
                } else {
                    requestKeyFrame()
                }
            } else if attemptedEncode, !isStopped, !Task.isCancelled {
                drops += 1
                if drops < 5 {
                    forceKey.set()
                } else if targetFPS > 60 {
                    let previousFPS = targetFPS
                    targetFPS = 60
                    drops = 0
                    forceKey.set()
                    Self.logger.warning(
                        "Hardware encoder dropped consecutive frames at \(previousFPS) fps; stepping down to 60 fps")
                } else if drops == 5 {
                    let currentFPS = targetFPS
                    Self.logger.warning("Hardware encoder dropped \(drops) consecutive frames at \(currentFPS) fps")
                }
            }

            let quiet = ContinuousClock.now - lastActivity
            let interval = pace(after: quiet, activeInterval: activeInterval)
            let nextDeadline = started + interval
            if nextDeadline > .now {
                if interval == activeInterval {
                    try? await Task.sleep(until: nextDeadline, clock: .continuous)
                } else {
                    await rest(until: nextDeadline)
                }
            }
        }
    }

    /// Sleeps until `deadline`, or until something happens.
    private func rest(until deadline: ContinuousClock.Instant) async {
        let sleeper = Task<Void, Never> { try? await Task.sleep(until: deadline, clock: .continuous) }
        sleepTask = sleeper
        await sleeper.value
        sleepTask = nil
    }

    private func pace(after quiet: Duration, activeInterval: Duration) -> Duration {
        let base: Duration =
            quiet < .milliseconds(500)
            ? activeInterval
            : quiet < .seconds(2) ? .milliseconds(50) : .milliseconds(250)
        if case .browserPage = source, quiet >= .seconds(2) { return quiet < .seconds(10) ? .seconds(1) : .seconds(2) }
        guard case .device(let device) = source else { return base }
        return device.isAppleSimulator ? min(base, .milliseconds(50)) : max(base, .milliseconds(120))
    }

    private func captureTabOrDevice(refresh: Bool, captureNs: UInt64) async -> Capture {
        switch source {
        case .browserPage(let page):
            let hostScale = max(1, page.nativeView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
            let viewport = page.viewportSize
            let width: CGFloat
            if let maxHeight, viewport.width > 0, viewport.height > 0 {
                let fitScale = min(
                    1, min(maxWidth / (viewport.width * hostScale), maxHeight / (viewport.height * hostScale)))
                width = max(1, viewport.width * fitScale)
            } else if viewport.width > 0 {
                width = max(1, min(viewport.width, maxWidth / hostScale))
            } else {
                width = max(1, maxWidth / hostScale)
            }
            if !refresh, !isChanging, let shownFingerprint,
                await page.pictureFingerprint(width: width) == shownFingerprint
            {
                return .unchanged
            }
            guard !isStopped, let covered = await page.coveredPicture(width: width, for: audience, fingerprints: true),
                !isStopped
            else { return .unavailable }
            let previous = shownFingerprint
            shownFingerprint = covered.fingerprint
            if !refresh, let fp = covered.fingerprint, fp == previous {
                isChanging = false
                return .unchanged
            }
            isChanging = covered.fingerprint == nil || covered.fingerprint != previous
            return .picture(covered.image)

        case .device(let device):
            if device.isAppleSimulator, let surface = OhmDeviceController.shared.captureIOSurface(for: device.id) {
                let frame = DeviceFrame(surface: IOSurfaceGetID(surface), seed: IOSurfaceGetSeed(surface))
                if !refresh, frame == shownDeviceFrame { return .unchanged }
                // Wrap the simulator's live IOSurface directly in a CVPixelBuffer (zero CPU copy!).
                var unmanaged: Unmanaged<CVPixelBuffer>?
                let status = CVPixelBufferCreateWithIOSurface(nil, surface, nil, &unmanaged)
                if status == kCVReturnSuccess, let buffer = unmanaged?.takeRetainedValue() {
                    shownDeviceFrame = frame
                    deviceIsWide = CVPixelBufferGetWidth(buffer) > CVPixelBufferGetHeight(buffer)
                    return .sample(.init(buffer: buffer, captureHostTimeNs: captureNs))
                }
                guard let image = await Self.devicePicture(of: device, width: maxWidth) else { return .unavailable }
                shownDeviceFrame = frame
                deviceIsWide = image.width > image.height
                return .picture(image)
            }
            guard let image = await Self.devicePicture(of: device, width: maxWidth) else { return .unavailable }
            deviceIsWide = image.width > image.height
            return .picture(image)

        case .desktop, .appWindow:
            return .unavailable
        }
    }
}
