import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import IOSurface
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
    private var paintoverActive = false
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
    func encodePicture(
        _ image: CGImage, prefersH264: Bool, forceKeyFrame: Bool, rate: Int, paintover: Bool = false
    ) async -> EncodedFrame? {
        let width = max(2, image.width / 2 * 2)
        let height = max(2, image.height / 2 * 2)
        if prefersH264, let buffer = makePixelBuffer(from: image, width: width, height: height),
            case .frame(let frame) = await encode(
                .init(buffer: buffer), forceKeyFrame: forceKeyFrame, rate: rate, paintover: paintover),
            !forceKeyFrame || frame.isKeyFrame
        {
            return frame
        }
        return Self.encodeJPEG(
            image: image, maxBytes: Self.maxPayloadBytes, initialQuality: paintover ? 0.90 : 0.72)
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

    func encode(
        _ sample: DesktopSample, forceKeyFrame: Bool, rate: Int? = nil, paintover: Bool = false
    ) async -> DesktopResult {
        let buffer = sample.buffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let isDesktop = rate == nil
        guard let session = ensureSession(width: width, height: height, desktop: isDesktop) else { return .dropped }
        if let rate, expectedRate != rate || paintoverActive != paintover {
            expectedRate = rate
            paintoverActive = paintover
            let baseBitrate = min(12_000_000, max(1_000_000, width * height * (rate + 10) / 8))
            let bitrate = paintover ? min(24_000_000, baseBitrate * 3) : baseBitrate
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: rate as CFNumber)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
            Self.applyPaintover(paintover, to: session)
        } else if isDesktop && paintoverActive != paintover {
            paintoverActive = paintover
            let bitrate = paintover ? min(40_000_000, desktopBitrate * 3) : desktopBitrate
            Self.configureDesktopRate(session, bitrate: bitrate)
            Self.applyPaintover(paintover, to: session)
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

    private static func applyPaintover(_ active: Bool, to session: VTCompressionSession) {
        let quality: Double = active ? 0.95 : 0.65
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: quality as CFNumber)
        let maxQP: Int = active ? 14 : 38
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxAllowedFrameQP, value: maxQP as CFNumber)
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
            paintoverActive = false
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

/// A simulator or emulator a chat works in, as one viewer sees it.
struct OhmTakeoverDevice: Sendable {
    let id: String
    let name: String
    let isAppleSimulator: Bool
    /// The lease the viewer holds, so the chat's own stays the chat's.
    let viewer: String
    /// Its screen, in points.
    let size: CGSize

    init(_ device: OhmDeviceInfo, viewer: String) {
        (id, name, isAppleSimulator, self.viewer) = (device.id, device.name, device.platform.isAppleSimulator, viewer)
        let surface = isAppleSimulator ? OhmDeviceController.shared.captureIOSurface(for: id) : nil
        let pixels =
            surface.map { CGSize(width: IOSurfaceGetWidth($0), height: IOSurfaceGetHeight($0)) }
            ?? device.screenSize ?? CGSize(width: 1080, height: 2400)
        size = Self.points(pixels)
    }

    /// The screen's size once the device lies `isWide`, or as it opened while that isn't known.
    func size(isWide: Bool?) -> CGSize {
        guard let isWide, isWide != (size.width > size.height) else { return size }
        return CGSize(width: size.height, height: size.width)
    }

    /// Phones have three pixels to a point, and what is less tall has two.
    static func points(_ pixels: CGSize) -> CGSize {
        let isPhone = min(pixels.width, pixels.height) < 0.6 * max(pixels.width, pixels.height)
        let scale: CGFloat = isPhone ? 3 : 2
        return CGSize(width: max(1, pixels.width / scale), height: max(1, pixels.height / scale))
    }
}

/// Captures redacted frames from a `BrowserPage`, native Mac app window or simulator. Holds zero resources when stopped.
@MainActor
final class OhmTakeoverCapture {
    // MARK: - Types

    enum Source {
        case browserPage(BrowserPage)
        case appWindow(OhmUsedApp?, OhmMacComputerWindow)
        case desktop(SCContentFilter)
        case device(OhmTakeoverDevice)
    }

    /// Which framebuffer a simulator's last picture came from, and how often it had been drawn to.
    private struct DeviceFrame: Equatable {
        let surface: IOSurfaceID
        let seed: UInt32
    }

    /// Only read from, and kept alive while a picture is made of it.
    private struct DeviceSurface: @unchecked Sendable {
        let surface: IOSurfaceRef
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
        private var nextIsPaintover = false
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
            guard let frame = OhmTakeoverCapture.screenFrameInfo(sampleBuffer, of: type) else { return }
            if frame.status == .blank || frame.status == .suspended || frame.status == .stopped {
                invalidate()
                return failed()
            }
            guard frame.status == .complete, frame.hasDirtyRects,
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
                nextIsPaintover = false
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
                nextIsPaintover = true
                wake.continuation.yield()
            }
        }

        func take(force: Bool) -> OhmTakeoverEncoder.DesktopSample? {
            takeMarked(force: force)?.sample
        }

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
            guard let frame = OhmTakeoverCapture.screenFrameInfo(sampleBuffer, of: type),
                frame.status == .complete, frame.hasDirtyRects
            else { return }
            // Only a wake signal. The pixels must still go through both AX probes.
            dirty()
        }
    }

    private nonisolated static func screenFrameInfo(
        _ sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) -> (status: SCFrameStatus, hasDirtyRects: Bool)? {
        guard type == .screen, sampleBuffer.isValid,
            let info =
                (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
            let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
        else { return nil }
        return (status, (info[.dirtyRects] as? NSArray)?.count != 0)
    }

    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "TakeoverCapture")
    private static let activeInterval: Duration = .nanoseconds(33_333_334)
    private static let fallbackViewport = CGSize(width: 1280, height: 800)
    /// How wide a simulator's preview is, which a card shows no larger than a phone.
    private static let devicePreviewWidth: CGFloat = 400
    private nonisolated static let imageContext = CIContext(options: [.cacheIntermediates: false])

    // MARK: - Variables

    private let source: Source
    /// Who watches, which decides what a page's pictures keep covered.
    private let audience: SecretFieldCover.Audience
    /// How the page looked in the last picture, before anything was covered.
    private var shownFingerprint: SHA256Digest?
    private var shownDeviceFrame: DeviceFrame?
    /// Which way the simulator's screen lay in the last picture.
    private(set) var deviceIsWide: Bool?
    /// Whether the last picture differed from the one before, so the next one likely does too.
    private var isChanging = true
    private let encoder = OhmTakeoverEncoder()
    private let sampleQueue = DispatchQueue(label: "app.ohm.takeover-capture.stream", qos: .utility)
    private var desktopOutput: DesktopOutput?
    private var desktopConfiguration: SCStreamConfiguration?
    private var forceNextKeyFrame = true
    var onFailure: (@MainActor () -> Void)?
    private var maxWidth: CGFloat
    private var maxHeight: CGFloat?
    private var prefersH264: Bool
    private var residency: CorePage.ResidencyHold?
    private var rendering: EnginePage.RenderingHold?
    private let liveDirtyID = UUID()
    private var hasPendingPageChange = true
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
        case .desktop, .device: nil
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
        source: Source, maxWidth: CGFloat, maxHeight: CGFloat? = nil, prefersH264: Bool,
        audience: SecretFieldCover.Audience = .anyone
    ) {
        self.source = source
        self.audience = audience
        self.maxWidth = max(320, min(2560, maxWidth))
        self.maxHeight = maxHeight.map { max(240, min(2560, $0)) }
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
            hasPendingPageChange = true
            OhmPagePreviewCoordinator.shared.registerLiveDirtyListener(id: liveDirtyID, page: page) { [weak self] in
                self?.hasPendingPageChange = true
                self?.nudge()
            }
        case .desktop(let filter):
            let output = DesktopOutput { [weak self] in Task { @MainActor in self?.streamFailed() } }
            startDesktop(filter, output: output, hasCredit: hasCredit, onFrame: onFrame)
            return
        case .appWindow(let usedApp, let window):
            startKeepAliveStream(for: window, usedApp: usedApp)
        case .device: break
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
                guard hasCredit(), let taken = output.takeMarked(force: forceNextKeyFrame) else { continue }
                let force = forceNextKeyFrame
                forceNextKeyFrame = false
                let result = await encoder.encode(
                    taken.sample, forceKeyFrame: force, paintover: taken.paintover && !force)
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
        let widthScale = maxWidth / max(1, size.width)
        let heightScale = maxHeight.map { $0 / max(1, size.height) } ?? .greatestFiniteMagnitude
        let scale = min(CGFloat(filter.pointPixelScale), widthScale, heightScale)
        config.width = max(2, Int(size.width * scale) / 2 * 2)
        config.height = max(2, Int(size.height * scale) / 2 * 2)
    }

    func updateViewport(width: CGFloat, height: CGFloat? = nil) {
        let clampedW = max(320, min(2560, width))
        let clampedH = height.map { max(240, min(2560, $0)) }
        let heightChanged =
            switch (clampedH, maxHeight) {
            case (let next?, let old?): abs(next - old) >= 24
            case (nil, nil): false
            default: true
            }
        guard abs(clampedW - maxWidth) >= 24 || heightChanged else { return }
        maxWidth = clampedW
        maxHeight = clampedH ?? maxHeight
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
        if case .browserPage = source { hasPendingPageChange = true }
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
        shownDeviceFrame = nil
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
            OhmPagePreviewCoordinator.shared.unregisterLiveDirtyListener(id: liveDirtyID)
            if let rendering { page.enginePage.releaseRendering(rendering) }
            rendering = nil
            residency?.release()
            residency = nil
        case .desktop, .device: break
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

    /// Captures a single redacted thumbnail for a remote agent surface card without waking hidden pages.
    static func snapshotPreview(for source: Source, width: CGFloat = 640) async -> Data? {
        let clamped = max(64, Int(width.rounded()))
        guard let cgImage = await snapshotPreviewImage(for: source, pixelWidth: clamped, pixelHeight: nil) else {
            return nil
        }
        return await Task.detached(priority: .utility) {
            encodePreview(cgImage, format: .jpeg)
        }.value
    }

    /// Captures a single redacted `CGImage` sized to exact target card pixels (`pixelWidth × pixelHeight`),
    /// scaled once from the top without upscaling and without making hidden WebKit pages visible.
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
        case .appWindow:
            pointWidth = CGFloat(clampedWidth)
        case .device:
            pointWidth = min(CGFloat(clampedWidth), devicePreviewWidth)
        case .desktop:
            return nil
        }
        guard let captured = await captureOnce(for: source, width: pointWidth) else { return nil }
        guard let targetHeight = clampedHeight else { return captured }
        return await Task.detached(priority: .utility) {
            exactPreviewFit(captured, targetWidth: clampedWidth, targetHeight: targetHeight)
        }.value
    }

    /// Encodes a preview thumbnail at quality tuned for crisp UI text and low CPU cost.
    nonisolated static func encodePreview(
        _ image: CGImage, format: PreviewImageFormat, maxBytes: Int = TakeoverWire.maxPreviewPayloadBytes
    ) -> Data? {
        switch format {
        case .jpeg:
            return OhmTakeoverEncoder.encodeJPEG(image: image, maxBytes: maxBytes, initialQuality: 0.78)?.payload
        case .heic:
            var quality: CGFloat = 0.75
            for _ in 0..<4 {
                let output = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(output, "public.heic" as CFString, 1, nil) else {
                    return nil
                }
                CGImageDestinationAddImage(
                    dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(dest), output.length > 0, output.length <= maxBytes {
                    return output as Data
                }
                quality = max(0.4, quality - 0.12)
            }
            return nil
        }
    }

    /// Fits `image` to exact `targetWidth × targetHeight` pixels aligned at the top edge.
    /// Crops directly with zero resampling when already matching width; never upscales beyond source pixels.
    nonisolated static func exactPreviewFit(_ image: CGImage, targetWidth: Int, targetHeight: Int) -> CGImage? {
        guard image.width > 0, image.height > 0, targetWidth > 0, targetHeight > 0 else { return nil }
        if image.width <= targetWidth {
            let cropHeight = min(image.height, targetHeight)
            if image.width == targetWidth && image.height == cropHeight { return image }
            return image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: cropHeight)) ?? image
        }
        let scale = CGFloat(targetWidth) / CGFloat(image.width)
        let scaledHeight = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let outWidth = targetWidth
        let outHeight = min(targetHeight, scaledHeight)
        let space =
            image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard
            let context = CGContext(
                data: nil, width: outWidth, height: outHeight, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .high
        // Top-align in Core Graphics bottom-left coordinates so top of page fills the card.
        let drawY = CGFloat(outHeight) - CGFloat(scaledHeight)
        context.draw(image, in: CGRect(x: 0, y: drawY, width: CGFloat(outWidth), height: CGFloat(scaledHeight)))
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
            // Never flip a hidden WebKit page visible just to snapshot it: detached snapshots work directly
            // once the view has non-zero bounds.
            ensureDetachedBounds(for: page)
            return await browserCGImage(from: page, width: width)
        case .desktop: return nil
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess(),
                var pictures = try? await OhmWindowPictures(window, side: width)
            else { return nil }
            return try? await pictures.next()
        case .device(let device): return await devicePicture(of: device, width: min(width, devicePreviewWidth))
        }
    }

    /// A simulator's framebuffer is read where it is. An emulator has to be asked for a picture.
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

    private func runLoop(
        hasCredit: @escaping @MainActor () -> Bool,
        onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool
    ) async {
        var sentFirst = false
        var paintoverLeft = 0
        var paintoverAt: ContinuousClock.Instant?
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

            // For browser pages, once the frame and its sharp paint-over passes are sent, sleep silently
            // until a real engine/agent/mutation signal wakes us (no fingerprint polling).
            if case .browserPage = source, !refresh, !hasPendingPageChange {
                if paintoverLeft > 0, let due = paintoverAt, let image = lastPicture, sentFirst, prefersH264 {
                    if due > .now {
                        let sleeper = Task<Void, Never> { try? await Task.sleep(until: due, clock: .continuous) }
                        sleepTask = sleeper
                        await sleeper.value
                        sleepTask = nil
                        continue
                    }
                    paintoverLeft -= 1
                    paintoverAt = paintoverLeft > 0 ? .now + .milliseconds(35) : nil
                    let refined = await Task.detached(priority: .userInitiated) { [encoder] in
                        await encoder.encodePicture(
                            image, prefersH264: true, forceKeyFrame: false, rate: 8, paintover: true)
                    }.value
                    guard !isStopped, !Task.isCancelled else { return }
                    if let encoded = refined, frameIsCurrent, hasCredit() {
                        _ = await onFrame(encoded, false)
                    }
                    continue
                }
                let sleeper = Task<Void, Never> { try? await Task.sleep(for: .seconds(86_400)) }
                sleepTask = sleeper
                await sleeper.value
                sleepTask = nil
                continue
            }

            if case .browserPage = source { hasPendingPageChange = false }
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
                        image, prefersH264: useH264, forceKeyFrame: force, rate: rate, paintover: false)
                    return (changed: true, frame: frame)
                }.value
                guard !isStopped, !Task.isCancelled else { return }
                if result.changed {
                    if let encoded = result.frame, frameIsCurrent, await onFrame(encoded, !sentFirst) {
                        if !forceNextKeyFrame { lastPicture = image }
                        needsIDR = encoded.encoding == .jpeg
                        sentFirst = true
                        lastActivity = .now
                        if prefersH264, encoded.encoding == .h264AVCC {
                            paintoverLeft = 3
                            paintoverAt = .now + .milliseconds(150)
                        } else if case .browserPage = source, prefersH264 {
                            // First frame may be JPEG; schedule a sharp H.264 paint-over once settled.
                            paintoverLeft = 3
                            paintoverAt = .now + .milliseconds(150)
                        }
                    } else {
                        forceNextKeyFrame = true
                    }
                }
            } else {
                // A picture that couldn't go out was never seen, so the next one can't count as the same.
                if case .picture = capture { (shownFingerprint, shownDeviceFrame) = (nil, nil) }
                if refresh { forceNextKeyFrame = true }
            }
            guard !isStopped, !Task.isCancelled else { return }
            if case .browserPage = source { continue }
            let quiet = ContinuousClock.now - lastActivity
            let interval = pace(after: quiet)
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

    private func pace(after quiet: Duration) -> Duration {
        let pace: Duration =
            quiet < .milliseconds(500)
            ? Self.activeInterval
            : quiet < .seconds(1)
                ? .milliseconds(80)
                : quiet < .seconds(2) ? .milliseconds(200) : .milliseconds(650)
        guard case .device(let device) = source else { return pace }
        // A simulator's framebuffer says for nothing whether it changed. Each look at an emulator runs a command.
        return device.isAppleSimulator ? min(pace, .milliseconds(80)) : max(pace, .milliseconds(150))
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
        case .device(let device): return await captureDevice(device, refresh: refresh)
        }
    }

    private func captureDevice(_ device: OhmTakeoverDevice, refresh: Bool) async -> Capture {
        let surface = device.isAppleSimulator ? OhmDeviceController.shared.captureIOSurface(for: device.id) : nil
        // Read before the picture is made, so what is drawn meanwhile counts as new.
        let frame = surface.map { DeviceFrame(surface: IOSurfaceGetID($0), seed: IOSurfaceGetSeed($0)) }
        if !refresh, let frame, frame == shownDeviceFrame { return .unchanged }
        let width = maxWidth
        guard let image = await Self.devicePicture(of: device, width: width), !isStopped, width == maxWidth else {
            return .unavailable
        }
        shownDeviceFrame = frame
        deviceIsWide = image.width > image.height
        return .picture(image)
    }

    /// Finding a page's secrets reads its whole document, twice for each picture. Dirty signals guarantee this
    /// runs only when the page actually changed, scaled to fit the viewer's requested pixel dimensions.
    private func capturePage(_ page: BrowserPage, refresh: Bool) async -> Capture {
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
