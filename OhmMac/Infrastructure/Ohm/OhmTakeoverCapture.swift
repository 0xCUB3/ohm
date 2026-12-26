import AppKit
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import OSLog
import OhmAgentRuntime
import OhmDeviceLink
import OhmPageProbe
@preconcurrency import ScreenCaptureKit
import VideoToolbox

// MARK: - Hardware H.264 / JPEG Frame Encoder

/// Low-latency hardware H.264 encoder with JPEG fallback, allocated only while a takeover stream is active.
final class OhmTakeoverEncoder: @unchecked Sendable {
    // MARK: - Types

    struct EncodedFrame: Sendable {
        let encoding: TakeoverFrameEncoding
        let isKeyFrame: Bool
        let width: Int
        let height: Int
        let sps: Data?
        let pps: Data?
        let payload: Data
    }

    // MARK: - Static Variables

    private static let maxPayloadBytes = TakeoverWire.maxFramePayloadBytes

    // MARK: - Variables

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var configuredSize: (width: Int, height: Int) = (0, 0)
    private var desktopBitrate = 0
    private var pool: CVPixelBufferPool?
    private var pooledSize = (0, 0)
    private var expectedRate = 0
    private var lastEncoded: EncodedFrame?
    private var invalidated = false

    // MARK: - Initializers

    deinit { invalidate() }

    // MARK: - Actions - Encoding

    func encode(image: CGImage, prefersH264: Bool, forceKeyFrame: Bool) -> EncodedFrame? {
        let width = max(2, (image.width / 2) * 2)
        let height = max(2, (image.height / 2) * 2)
        if prefersH264,
            let h264 = encodeH264(image: image, width: width, height: height, forceKeyFrame: forceKeyFrame),
            h264.payload.count <= Self.maxPayloadBytes
        {
            return h264
        }
        return Self.encodeJPEG(image: image, maxBytes: Self.maxPayloadBytes)
    }

    func invalidate() {
        let active = lock.withLock {
            invalidated = true
            let current = session
            session = nil
            configuredSize = (0, 0)
            lastEncoded = nil
            pool = nil
            return current
        }
        guard let active else { return }
        VTCompressionSessionCompleteFrames(active, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(active)
    }

    /// Compresses `image` to a bounded JPEG thumbnail or fallback frame.
    static func encodeJPEG(image: CGImage, maxBytes: Int, initialQuality: CGFloat = 0.72) -> EncodedFrame? {
        var quality = initialQuality
        var current = image
        for _ in 0..<4 {
            let output = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) {
                let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
                CGImageDestinationAddImage(dest, current, options as CFDictionary)
                if CGImageDestinationFinalize(dest), output.length > 0, output.length <= maxBytes {
                    return EncodedFrame(
                        encoding: .jpeg, isKeyFrame: true, width: current.width, height: current.height,
                        sps: nil, pps: nil, payload: output as Data)
                }
            }
            quality = max(0.35, quality - 0.14)
            if current.width > 640, let scaled = downscale(current, factor: 0.75) { current = scaled }
        }
        return nil
    }

    private func encodeH264(image: CGImage, width: Int, height: Int, forceKeyFrame: Bool) -> EncodedFrame? {
        guard let pixelBuffer = makePixelBuffer(from: image, width: width, height: height),
            let session = ensureSession(width: width, height: height)
        else { return nil }

        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        let props: CFDictionary? =
            forceKeyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        lock.withLock { lastEncoded = nil }

        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
            duration: CMTime(value: 1, timescale: 30), frameProperties: props, infoFlagsOut: nil
        ) { [weak self] callbackStatus, _, sampleBuffer in
            guard let self, callbackStatus == noErr, let sampleBuffer,
                let frame = Self.extractH264(from: sampleBuffer, width: width, height: height)
            else { return }
            self.lock.withLock { self.lastEncoded = frame }
        }
        guard status == noErr else { return nil }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
        return lock.withLock {
            defer { lastEncoded = nil }
            return lastEncoded
        }
    }

    /// Streaming waits for the output callback without draining VideoToolbox between frames.
    func encodePicture(_ image: CGImage, prefersH264: Bool, forceKeyFrame: Bool, rate: Int) async -> EncodedFrame? {
        let width = max(2, image.width / 2 * 2)
        let height = max(2, image.height / 2 * 2)
        if prefersH264, let buffer = makePixelBuffer(from: image, width: width, height: height),
            case .frame(let frame) = await encode(.init(buffer: buffer), forceKeyFrame: forceKeyFrame, rate: rate),
            !forceKeyFrame || frame.isKeyFrame
        {
            return frame
        }
        return Self.encodeJPEG(image: image, maxBytes: Self.maxPayloadBytes)
    }

    /// Keep the IOSurface alive without ever locking, drawing or copying its pixels.
    struct DesktopSample: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    enum DesktopResult: Sendable {
        case frame(EncodedFrame)
        case oversized
        case dropped
    }

    func encode(_ sample: DesktopSample, forceKeyFrame: Bool, rate: Int? = nil) async -> DesktopResult {
        let buffer = sample.buffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let session = ensureSession(width: width, height: height, desktop: rate == nil) else { return .dropped }
        if let rate, expectedRate != rate {
            expectedRate = rate
            let bitrate = min(12_000_000, max(1_000_000, width * height * (rate + 10) / 8))
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: rate as CFNumber)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        }
        let props: CFDictionary? =
            forceKeyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        return await withCheckedContinuation { continuation in
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: buffer, presentationTimeStamp: pts,
                duration: CMTime(value: 1, timescale: Int32(rate ?? 60)), frameProperties: props, infoFlagsOut: nil
            ) { result, _, output in
                guard result == noErr, let output else { return continuation.resume(returning: .dropped) }
                guard CMSampleBufferGetTotalSampleSize(output) <= Self.maxPayloadBytes else {
                    return continuation.resume(returning: .oversized)
                }
                let frame = Self.extractH264(from: output, width: width, height: height)
                continuation.resume(returning: frame.map(DesktopResult.frame) ?? .dropped)
            }
            if status != noErr { continuation.resume(returning: .dropped) }
        }
    }

    private func ensureSession(width: Int, height: Int, desktop: Bool = false) -> VTCompressionSession? {
        let (existing, stale): (VTCompressionSession?, VTCompressionSession?) = lock.withLock {
            if let session, configuredSize == (width, height) { return (session, nil) }
            let previous = session
            session = nil
            configuredSize = (0, 0)
            return (nil, previous)
        }
        if let existing { return existing }
        if let stale { VTCompressionSessionInvalidate(stale) }

        let specification: CFDictionary? =
            desktop
            ? [
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
            ] as CFDictionary : nil
        let bitrate = min(20_000_000, max(4_500_000, width * height * 5))
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: specification, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { return nil }

        for (key, value): (CFString, CFTypeRef) in [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_MaxFrameDelayCount, 0 as CFNumber),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 60 as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, (desktop ? 60 : 30) as CFNumber),
        ] { VTSessionSetProperty(created, key: key, value: value) }
        if desktop {
            Self.configureDesktopRate(created, bitrate: bitrate)
        } else {
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: 2_200_000 as CFNumber)
        }
        VTCompressionSessionPrepareToEncodeFrames(created)
        return lock.withLock {
            guard !invalidated else {
                VTCompressionSessionInvalidate(created)
                return nil
            }
            session = created
            expectedRate = 0
            desktopBitrate = bitrate
            configuredSize = (width, height)
            return created
        }
    }

    private static func configureDesktopRate(_ session: VTCompressionSession, bitrate: Int) {
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        // A fifth of a second at 20 Mbps fits even if a single IDR uses the entire allowance.
        let limits: [NSNumber] = [NSNumber(value: min(maxPayloadBytes, bitrate / 40)), 0.2]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
    }

    func reduceDesktopRate() -> Bool {
        lock.withLock {
            let minimum = 1_000_000
            guard let session, !invalidated, desktopBitrate > minimum else { return false }
            desktopBitrate = max(minimum, desktopBitrate * 3 / 4)
            Self.configureDesktopRate(session, bitrate: desktopBitrate)
            return true
        }
    }

    private static func extractH264(from sampleBuffer: CMSampleBuffer, width: Int, height: Int) -> EncodedFrame? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        guard length > 0, length <= maxPayloadBytes else { return nil }
        var payload = Data(count: length)
        let status = payload.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return nil }
        let attachments =
            CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyFrame = !((attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        func param(_ index: Int, in desc: CMFormatDescription) -> Data? {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            guard
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    desc, parameterSetIndex: index, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let ptr, size > 0
            else { return nil }
            return Data(bytes: ptr, count: size)
        }
        let desc = isKeyFrame ? CMSampleBufferGetFormatDescription(sampleBuffer) : nil
        return EncodedFrame(
            encoding: .h264AVCC, isKeyFrame: isKeyFrame, width: width, height: height,
            sps: desc.flatMap { param(0, in: $0) }, pps: desc.flatMap { param(1, in: $0) },
            payload: payload)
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

    private static func downscale(_ image: CGImage, factor: CGFloat) -> CGImage? {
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

/// Captures redacted frames from a `BrowserPage` or native Mac app window. Holds zero resources when stopped.
@MainActor
final class OhmTakeoverCapture {
    // MARK: - Types

    enum Source {
        case browserPage(BrowserPage)
        case appWindow(OhmUsedApp?, OhmMacComputerWindow)
        case desktop(SCContentFilter)
    }

    private enum Capture {
        case picture(CGImage)
        /// It looks as it did in the last picture.
        case unchanged
        case unavailable
    }

    /// Only the newest dirty surface waits behind the encoder or the peer's three credits.
    final class DesktopOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        let wake = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        private let lock = NSLock()
        private var latest: OhmTakeoverEncoder.DesktopSample?
        private var dirty = false
        private var refinement: Task<Void, Never>?
        private var invalidated = false
        private let failed: @Sendable () -> Void
        var isValid: Bool { lock.withLock { !invalidated } }

        init(failed: @escaping @Sendable () -> Void) { self.failed = failed }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            invalidate()
            failed()
        }

        func invalidate() {
            lock.withLock {
                invalidated = true
                refinement?.cancel()
                refinement = nil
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
            if status == .blank || status == .suspended || status == .stopped {
                invalidate()
                return failed()
            }
            guard status == .complete, (info[.dirtyRects] as? NSArray)?.count != 0,
                let buffer = sampleBuffer.imageBuffer, CVPixelBufferGetIOSurface(buffer) != nil,
                CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            else { return }
            store(.init(buffer: buffer))
        }

        func store(_ sample: OhmTakeoverEncoder.DesktopSample) {
            lock.withLock {
                guard !invalidated else { return }
                latest = sample
                dirty = true
                refinement?.cancel()
                // Never retain a surface in a timer. Each pass needs the usual credit and protection checks.
                refinement = Task { [weak self] in
                    for pass in 0..<3 {
                        let delay: Duration = pass == 0 ? .milliseconds(150) : .milliseconds(35)
                        guard (try? await Task.sleep(for: delay)) != nil else { return }
                        self?.refine()
                    }
                }
            }
            wake.continuation.yield()
        }

        private func refine() {
            lock.withLock {
                guard !Task.isCancelled, !invalidated, latest != nil else { return }
                dirty = true
                wake.continuation.yield()
            }
        }

        func take(force: Bool) -> OhmTakeoverEncoder.DesktopSample? {
            lock.withLock {
                guard !invalidated, dirty || force else { return nil }
                dirty = false
                return latest
            }
        }
    }

    private final class StreamDelegate: NSObject, SCStreamDelegate, SCStreamOutput {
        private let onStop: @Sendable (Bool) -> Void

        private let dirty: @Sendable () -> Void

        init(dirty: @escaping @Sendable () -> Void, onStop: @escaping @Sendable (Bool) -> Void) {
            self.dirty = dirty
            self.onStop = onStop
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let isPersons = (error as? SCStreamError)?.code == .userStopped
            if !isPersons {
                OhmTakeoverCapture.logger.error("Takeover keep-alive stream stopped: \(error.localizedDescription)")
            }
            onStop(isPersons)
        }

        func stream(
            _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
        ) {
            guard type == .screen, sampleBuffer.isValid,
                let info =
                    (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]])?.first,
                let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                (info[.dirtyRects] as? NSArray)?.count != 0
            else { return }
            // Only a wake signal. The pixels must still go through both AX probes.
            dirty()
        }
    }

    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "TakeoverCapture")
    private static let activeInterval: Duration = .nanoseconds(33_333_334)
    private static let fallbackViewport = CGSize(width: 1280, height: 800)

    // MARK: - Variables

    private let source: Source
    /// Who watches, which decides what a page's pictures keep covered.
    private let audience: SecretFieldCover.Audience
    /// How the page looked in the last picture, before anything was covered.
    private var shownFingerprint: SHA256Digest?
    /// Whether the last picture differed from the one before, so the next one likely does too.
    private var isChanging = true
    private let encoder = OhmTakeoverEncoder()
    private let sampleQueue = DispatchQueue(label: "app.ohm.takeover-capture.stream", qos: .utility)
    private var desktopOutput: DesktopOutput?
    private var desktopConfiguration: SCStreamConfiguration?
    private var forceNextKeyFrame = true
    var onFailure: (@MainActor () -> Void)?
    private var maxWidth: CGFloat
    private var prefersH264: Bool
    private var residency: CorePage.ResidencyHold?
    private var rendering: EnginePage.RenderingHold?
    private var windowPictures: OhmWindowPictures?
    private var keepAliveStream: SCStream?
    private var streamDelegate: StreamDelegate?
    private var streamTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var waitingForCredit: CheckedContinuation<Void, Never>?
    private var lastPicture: CGImage?
    private var needsIDR = true
    private var capturedBounds: CGRect?
    private var capturedDocument: Int?
    private var bounds: CGRect? {
        switch source {
        case .appWindow(_, let window): window.boundsNow
        case .browserPage(let page): CGRect(origin: .zero, size: page.viewportSize)
        case .desktop: nil
        }
    }
    private var document: Int? {
        if case .browserPage(let page) = source { return page.committedNavigationCount }
        return nil
    }
    var frameIsCurrent: Bool {
        if case .desktop = source { return isActive }
        return isActive && !forceNextKeyFrame && capturedBounds == bounds && capturedDocument == document
    }
    private var isStopped = false
    var isActive: Bool { !isStopped && desktopOutput?.isValid != false }
    private var lastActivity: ContinuousClock.Instant = .now

    // MARK: - Initializers

    init(
        source: Source, maxWidth: CGFloat, prefersH264: Bool, audience: SecretFieldCover.Audience = .anyone
    ) {
        self.source = source
        self.audience = audience
        self.maxWidth = max(320, min(2560, maxWidth))
        self.prefersH264 = prefersH264
        if case .browserPage(let page) = source {
            residency = page.corePage.acquireResidencyHold()
            isStopped = residency == nil
        }
    }

    // MARK: - Actions - Lifecycle

    func start(
        hasCredit: @escaping @MainActor () -> Bool = { true },
        onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool
    ) {
        guard !isStopped else {
            onFailure?()
            return
        }
        guard captureTask == nil else { return }
        switch source {
        case .browserPage(let page):
            let size =
                page.viewportSize.width >= 320 && page.viewportSize.height >= 240
                ? page.viewportSize : Self.fallbackViewport
            // An agent that waits for the person lets its own hold go, and the page has to go on rendering then.
            rendering = page.enginePage.acquireRenderingHold(size: size)
        case .desktop(let filter):
            let output = DesktopOutput { [weak self] in Task { @MainActor in self?.streamFailed() } }
            startDesktop(filter, output: output, hasCredit: hasCredit, onFrame: onFrame)
            return
        case .appWindow(let usedApp, let window):
            startKeepAliveStream(for: window, usedApp: usedApp)
        }
        captureTask = Task { [weak self] in await self?.runLoop(hasCredit: hasCredit, onFrame: onFrame) }
    }

    private func startDesktop(
        _ filter: SCContentFilter, output: DesktopOutput, hasCredit: @escaping @MainActor () -> Bool,
        onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool
    ) {
        desktopOutput = output
        let config = SCStreamConfiguration()
        configureSize(config, filter: filter)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 4
        config.showsCursor = true
        config.capturesAudio = false
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        desktopConfiguration = config
        keepAliveStream = stream
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
                try await stream.startCapture()
                if isStopped { try? await stream.stopCapture() }
            } catch { streamFailed() }
        }
        captureTask = Task { [weak self] in
            var first = true
            var drops = 0
            for await _ in output.wake.stream {
                guard let self, !isStopped, !Task.isCancelled else { return }
                guard hasCredit(), let sample = output.take(force: forceNextKeyFrame) else { continue }
                let force = forceNextKeyFrame
                forceNextKeyFrame = false
                let result = await encoder.encode(sample, forceKeyFrame: force)
                guard !isStopped, !Task.isCancelled, output.isValid else { return }
                switch result {
                case .oversized:
                    // The peer never saw this reference. Give the rate window time to clear before a fresh IDR.
                    drops = 0
                    guard encoder.reduceDesktopRate() else { return streamFailed() }
                    guard (try? await Task.sleep(for: .milliseconds(200))) != nil, output.isValid else { return }
                    requestKeyFrame()
                case .dropped:
                    // A real-time encoder can drop a sample. Retry a bounded number of times even on a static screen.
                    drops += 1
                    guard drops < 3 else { return streamFailed() }
                    requestKeyFrame()
                case .frame(let frame):
                    drops = 0
                    if await onFrame(frame, first) { first = false } else { forceNextKeyFrame = true }
                }
            }
        }
    }

    func creditAvailable() {
        desktopOutput?.wake.continuation.yield()
        sleepTask?.cancel()
        waitingForCredit?.resume()
        waitingForCredit = nil
    }

    private func streamFailed(stoppedByUser: Bool = false) {
        guard !isStopped else { return }
        stop(stoppedByUser: stoppedByUser)
        onFailure?()
    }

    private func startKeepAliveStream(for window: OhmMacComputerWindow, usedApp: OhmUsedApp?) {
        guard CGPreflightScreenCaptureAccess() else { return }
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let filter = try await OhmWindowPictures.filter(of: window)
                guard !Task.isCancelled, !self.isStopped else { return }
                let configuration = SCStreamConfiguration()
                (configuration.width, configuration.height) = (16, 16)
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                configuration.showsCursor = false
                let delegate = StreamDelegate(dirty: { [weak self] in
                    Task { @MainActor in self?.nudge() }
                }) { [weak self] isPersons in
                    Task { @MainActor in self?.streamFailed(stoppedByUser: isPersons) }
                }
                let stream = SCStream(filter: filter, configuration: configuration, delegate: delegate)
                try stream.addStreamOutput(delegate, type: .screen, sampleHandlerQueue: self.sampleQueue)
                try await stream.startCapture()
                guard !Task.isCancelled, !self.isStopped else {
                    try? await stream.stopCapture()
                    return
                }
                self.streamDelegate = delegate
                self.keepAliveStream = stream
                usedApp?.setRemoteStreamActive(true)
            } catch {
                if usedApp == nil { streamFailed() }
                Self.logger.error(
                    "Failed to start takeover keep-alive stream for window \(window.id): \(error.localizedDescription)")
            }
        }
    }

    private func configureSize(_ config: SCStreamConfiguration, filter: SCContentFilter) {
        let size = filter.contentRect.size
        let scale = min(CGFloat(filter.pointPixelScale), maxWidth / max(1, size.width))
        config.width = max(2, Int(size.width * scale) / 2 * 2)
        config.height = max(2, Int(size.height * scale) / 2 * 2)
    }

    func updateViewport(width: CGFloat) {
        let clamped = max(320, min(2560, width))
        guard abs(clamped - maxWidth) >= 24 else { return }
        maxWidth = clamped
        windowPictures = nil
        if case .desktop(let filter) = source, let config = desktopConfiguration, let stream = keepAliveStream {
            configureSize(config, filter: filter)
            Task { [weak self] in
                do { try await stream.updateConfiguration(config) } catch { self?.streamFailed() }
            }
        }
        requestKeyFrame()
    }
    func nudge() {
        lastActivity = .now
        sleepTask?.cancel()
    }
    func requestKeyFrame() {
        forceNextKeyFrame = true
        desktopOutput?.wake.continuation.yield()
        lastPicture = nil
        nudge()
    }

    func stop() { stop(stoppedByUser: false) }

    private func stop(stoppedByUser: Bool) {
        guard !isStopped else { return }
        isStopped = true
        creditAvailable()
        lastPicture = nil
        shownFingerprint = nil
        streamTask?.cancel()
        streamTask = nil
        sleepTask?.cancel()
        sleepTask = nil
        captureTask?.cancel()
        captureTask = nil
        desktopOutput?.invalidate()
        desktopOutput = nil
        desktopConfiguration = nil
        encoder.invalidate()
        let activeStream = keepAliveStream
        keepAliveStream = nil
        streamDelegate = nil
        if let activeStream {
            Task {
                do {
                    try await activeStream.stopCapture()
                } catch {
                    Self.logger.error("Failed to stop takeover keep-alive stream: \(error.localizedDescription)")
                }
            }
        }
        switch source {
        case .browserPage(let page):
            if let rendering { page.enginePage.releaseRendering(rendering) }
            rendering = nil
            residency?.release()
            residency = nil
        case .desktop: break
        case .appWindow(let usedApp, let window):
            guard let usedApp else {
                OhmWindowPictures.removeQueue(for: window.pid)
                break
            }
            if stoppedByUser {
                OhmUsedApps.shared.remove(usedApp)
            } else {
                usedApp.setRemoteStreamActive(false)
            }
        }
        windowPictures = nil
    }

    /// Captures a single redacted JPEG thumbnail for a remote agent surface card.
    static func snapshotPreview(for source: Source, width: CGFloat = 640) async -> Data? {
        guard let cgImage = await captureOnce(for: source, width: width) else { return nil }
        return await Task.detached(priority: .utility) {
            OhmTakeoverEncoder.encodeJPEG(
                image: cgImage, maxBytes: TakeoverWire.maxPreviewPayloadBytes, initialQuality: 0.65)?.payload
        }.value
    }

    private static func captureOnce(for source: Source, width: CGFloat) async -> CGImage? {
        switch source {
        case .browserPage(let page):
            let held = shouldHold(page) && page.enginePage.holdRendering(true, size: fallbackViewport)
            defer { if held { _ = page.enginePage.holdRendering(false, size: .zero) } }
            return await browserCGImage(from: page, width: width)
        case .desktop: return nil
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess(),
                var pictures = try? await OhmWindowPictures(window, side: width)
            else { return nil }
            return try? await pictures.next()
        }
    }

    private func runLoop(
        hasCredit: @escaping @MainActor () -> Bool,
        onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool
    ) async {
        var sentFirst = false
        while !Task.isCancelled && !isStopped {
            guard hasCredit() else {
                guard !isStopped else { return }
                await withCheckedContinuation { waitingForCredit = $0 }
                continue
            }
            let started = ContinuousClock.now
            let currentBounds = bounds
            if capturedBounds != currentBounds || capturedDocument != document {
                windowPictures = nil
                requestKeyFrame()
            }
            capturedBounds = currentBounds
            capturedDocument = document
            let refresh = forceNextKeyFrame
            forceNextKeyFrame = false
            let capture = await captureFrame(refresh: refresh)
            if case .picture(let image) = capture, frameIsCurrent, hasCredit() {
                let previous = refresh ? nil : lastPicture
                let useH264 = sentFirst && prefersH264
                let force = refresh || needsIDR
                let rate = started - lastActivity < .seconds(1) ? 30 : 8
                let result = await Task.detached(priority: .userInitiated) { [encoder] in
                    if let previous, Self.identical(previous, image) {
                        return (changed: false, frame: nil as OhmTakeoverEncoder.EncodedFrame?)
                    }
                    let frame = await encoder.encodePicture(
                        image, prefersH264: useH264, forceKeyFrame: force, rate: rate)
                    return (changed: true, frame: frame)
                }.value
                guard !isStopped, !Task.isCancelled else { return }
                if result.changed {
                    if let encoded = result.frame, frameIsCurrent, await onFrame(encoded, !sentFirst) {
                        if !forceNextKeyFrame { lastPicture = image }
                        needsIDR = encoded.encoding == .jpeg
                        sentFirst = true
                        lastActivity = .now
                    } else {
                        forceNextKeyFrame = true
                    }
                }
            } else {
                // A picture that couldn't go out was never seen, so the next one can't count as the same.
                if case .picture = capture { shownFingerprint = nil }
                if refresh { forceNextKeyFrame = true }
            }
            guard !isStopped, !Task.isCancelled else { return }
            let quiet = ContinuousClock.now - lastActivity
            let interval: Duration =
                quiet < .milliseconds(500)
                ? Self.activeInterval
                : quiet < .seconds(1)
                    ? .milliseconds(80)
                    : quiet < .seconds(2) ? .milliseconds(200) : .milliseconds(650)
            let nextDeadline = started + interval
            if nextDeadline > .now {
                if interval == Self.activeInterval {
                    try? await Task.sleep(until: nextDeadline, clock: .continuous)
                    continue
                }
                let sleeper = Task<Void, Never> {
                    try? await Task.sleep(until: nextDeadline, clock: .continuous)
                }
                sleepTask = sleeper
                await sleeper.value
                sleepTask = nil
                // A dirty or input wake can shorten idle sleep, never exceed the active rate.
                if !isStopped && .now < started + Self.activeInterval {
                    try? await Task.sleep(until: started + Self.activeInterval, clock: .continuous)
                }
            }
        }
    }

    private func captureFrame(refresh: Bool) async -> Capture {
        switch source {
        case .browserPage(let page): return await capturePage(page, refresh: refresh)
        case .desktop: return .unavailable
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess() else { return .unavailable }
            let width = maxWidth
            var pictures =
                windowPictures != nil ? windowPictures : try? await OhmWindowPictures(window, side: width)
            guard !isStopped else { return .unavailable }
            let image = try? await pictures?.next()
            guard !isStopped, width == maxWidth else { return .unavailable }
            windowPictures = pictures
            return image.map(Capture.picture) ?? .unavailable
        }
    }

    /// Finding a page's secrets reads its whole document, twice for each picture. While the page looks the same, the
    /// last picture still covers them, so a page at rest is only looked at and never asked.
    private func capturePage(_ page: BrowserPage, refresh: Bool) async -> Capture {
        // The viewer asks for pixels, and an engine takes points.
        let width = maxWidth / max(1, page.nativeView.window?.backingScaleFactor ?? 1)
        if !refresh, !isChanging, let shownFingerprint,
            await page.pictureFingerprint(width: width) == shownFingerprint
        {
            return .unchanged
        }
        guard !isStopped, let covered = await page.coveredPicture(width: width, for: audience, fingerprints: true),
            !isStopped
        else { return .unavailable }
        isChanging = covered.fingerprint == nil || covered.fingerprint != shownFingerprint
        shownFingerprint = covered.fingerprint
        return .picture(covered.image)
    }

    private static func browserCGImage(from page: BrowserPage, width: CGFloat) async -> CGImage? {
        await page.coveredPicture(width: width, for: .anyone)?.image
    }
    private static func shouldHold(_ page: BrowserPage) -> Bool {
        page.nativeView.window == nil || page.nativeView.isHiddenOrHasHiddenAncestor
    }
    /// Compare every visible byte. Unsupported formats always publish.
    nonisolated static func identical(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height,
            a.bitsPerPixel == 32, b.bitsPerPixel == 32, a.bitsPerComponent == 8, b.bitsPerComponent == 8,
            a.bitmapInfo == b.bitmapInfo, a.colorSpace == b.colorSpace, a.decode == nil, b.decode == nil,
            let left = a.dataProvider?.data, let right = b.dataProvider?.data,
            CFDataGetLength(left) >= a.bytesPerRow * a.height,
            CFDataGetLength(right) >= b.bytesPerRow * b.height,
            let x = CFDataGetBytePtr(left), let y = CFDataGetBytePtr(right)
        else { return false }
        defer { withExtendedLifetime((left, right)) {} }
        let count = a.width * 4
        if a.bytesPerRow == count && b.bytesPerRow == count {
            return memcmp(x, y, count * a.height) == 0
        }
        for row in 0..<a.height where memcmp(x + row * a.bytesPerRow, y + row * b.bytesPerRow, count) != 0 {
            return false
        }
        return true
    }
}
