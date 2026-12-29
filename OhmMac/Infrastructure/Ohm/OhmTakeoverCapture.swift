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
import Synchronization
import VideoToolbox

// MARK: - Low-Latency Hardware VideoToolbox Encoder

/// Hardware VideoToolbox encoder (H.264 / HEVC) with low-latency rate control, zero frame reordering,
/// long GOP (keyframes on demand), dynamic bitrate scaling, and idle text paintover.
/// Allocated only while a live stream is active.
final class OhmTakeoverEncoder: @unchecked Sendable {
    // MARK: - Types

    struct EncodedFrame: Sendable {
        let encoding: TakeoverFrameEncoding
        let codec: MediaCodec
        let isKeyFrame: Bool
        let width: Int
        let height: Int
        let sps: Data?
        let pps: Data?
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

    enum EncodeResult: Sendable {
        case frame(EncodedFrame)
        case oversized
        case dropped
    }

    // MARK: - Variables

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var configuredSize = (width: 0, height: 0)
    private var configuredCodec: MediaCodec = .h264
    private var configuredFPS = 60
    private var targetBitrate = 0
    private var paintoverActive = false
    private var pool: CVPixelBufferPool?
    private var pooledSize = (0, 0)
    private var lastEncoded: EncodedFrame?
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
            lastEncoded = nil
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
            let result = rc.recordFeedback(feedback, nowNs: nowNs)
            rateController = rc
            if result.bitrateChanged {
                targetBitrate = rc.targetBitrate
                Self.applyBitrate(rc.targetBitrate, to: session)
            }
        }
    }

    func reduceDesktopRate() -> Bool {
        lock.withLock {
            guard let session, !invalidated else { return false }
            if var rc = rateController {
                let changed = rc.recordSendDrop()
                rateController = rc
                targetBitrate = rc.targetBitrate
                Self.applyBitrate(rc.targetBitrate, to: session)
                return changed
            }
            let minimum = MediaRateController.minBitrate
            guard targetBitrate > minimum else { return false }
            targetBitrate = max(minimum, targetBitrate * 3 / 4)
            Self.applyBitrate(targetBitrate, to: session)
            return true
        }
    }

    // MARK: - Actions - Encoding

    /// Synchronous convenience used by unit tests.
    func encode(image: CGImage, prefersH264: Bool, forceKeyFrame: Bool) -> EncodedFrame? {
        let width = max(2, (image.width / 2) * 2)
        let height = max(2, (image.height / 2) * 2)
        if prefersH264,
            let buffer = makePixelBuffer(from: image, width: width, height: height),
            let session = ensureSession(width: width, height: height, codec: .h264, fps: 60)
        {
            let pts = CMClockGetTime(CMClockGetHostTimeClock())
            let props: CFDictionary? =
                forceKeyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
            lock.withLock { lastEncoded = nil }
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: buffer, presentationTimeStamp: pts,
                duration: CMTime(value: 1, timescale: 60), frameProperties: props, infoFlagsOut: nil
            ) { [weak self] callbackStatus, _, sampleBuffer in
                guard let self, callbackStatus == noErr, let sampleBuffer,
                    let frame = Self.extractFrame(
                        from: sampleBuffer, codec: .h264, width: width, height: height,
                        maxPayloadBytes: TakeoverWire.maxFramePayloadBytes,
                        captureHostTimeNs: DispatchTime.now().uptimeNanoseconds)
                else { return }
                self.lock.withLock { self.lastEncoded = frame }
            }
            if status == noErr {
                VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
                if let encoded = lock.withLock({
                    defer { lastEncoded = nil }
                    return lastEncoded
                }) {
                    return encoded
                }
            }
        }
        return Self.encodeJPEG(image: image, maxBytes: TakeoverWire.maxFramePayloadBytes)
    }

    /// Encodes a hardware `CVPixelBuffer` (zero-copy IOSurface) asynchronously via VideoToolbox.
    func encode(
        _ sample: DesktopSample, codec: MediaCodec = .h264, fps: Int = 60,
        forceKeyFrame: Bool, paintover: Bool = false, maxPayloadBytes: Int? = nil
    ) async -> EncodeResult {
        let buffer = sample.buffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let session = ensureSession(width: width, height: height, codec: codec, fps: fps) else {
            return .dropped
        }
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
            ) { result, _, output in
                guard result == noErr, let output else { return continuation.resume(returning: .dropped) }
                if let maxPayloadBytes, CMSampleBufferGetTotalSampleSize(output) > maxPayloadBytes {
                    return continuation.resume(returning: .oversized)
                }
                let frame = Self.extractFrame(
                    from: output, codec: codec, width: width, height: height,
                    maxPayloadBytes: maxPayloadBytes, captureHostTimeNs: captureNs)
                continuation.resume(returning: frame.map(EncodeResult.frame) ?? .dropped)
            }
            if status != noErr { continuation.resume(returning: .dropped) }
        }
    }

    /// Encodes a `CGImage` (used only for redacted browser tabs and Android emulators).
    func encodeImage(
        _ image: CGImage, codec: MediaCodec = .h264, fps: Int = 60,
        forceKeyFrame: Bool, paintover: Bool = false, maxPayloadBytes: Int? = nil,
        captureHostTimeNs: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) async -> EncodeResult {
        let width = max(2, image.width / 2 * 2)
        let height = max(2, image.height / 2 * 2)
        guard let buffer = makePixelBuffer(from: image, width: width, height: height) else { return .dropped }
        return await encode(
            DesktopSample(buffer: buffer, captureHostTimeNs: captureHostTimeNs),
            codec: codec, fps: fps, forceKeyFrame: forceKeyFrame, paintover: paintover,
            maxPayloadBytes: maxPayloadBytes)
    }

    /// Static JPEG thumbnail helper (used only by surface preview cards, never on the live stream).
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
                        encoding: .jpeg, codec: .h264, isKeyFrame: true,
                        width: current.width, height: current.height, sps: nil, pps: nil,
                        parameterSets: [], payload: output as Data,
                        captureHostTimeNs: DispatchTime.now().uptimeNanoseconds)
                }
            }
            quality = max(0.35, quality - 0.14)
            if current.width > 640, let scaled = downscale(current, factor: 0.75) { current = scaled }
        }
        return nil
    }

    // MARK: - Actions - Session Setup

    private func ensureSession(width: Int, height: Int, codec: MediaCodec, fps: Int) -> VTCompressionSession? {
        let (existing, stale): (VTCompressionSession?, VTCompressionSession?) = lock.withLock {
            if let session, configuredSize == (width, height), configuredCodec == codec, configuredFPS == fps {
                return (session, nil)
            }
            let previous = session
            session = nil
            configuredSize = (0, 0)
            return (nil, previous)
        }
        if let existing { return existing }
        if let stale { VTCompressionSessionInvalidate(stale) }

        let spec: CFDictionary =
            [
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue!,
                kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue!,
            ] as CFDictionary
        let codecType: CMVideoCodecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
            codecType: codecType, encoderSpecification: spec, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { return nil }

        let rc = MediaRateController(width: width, height: height, fps: fps)
        let profile: CFString =
            codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
        for (key, value): (CFString, CFTypeRef) in [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_MaxFrameDelayCount, 0 as CFNumber),
            (kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue),
            (kVTCompressionPropertyKey_ProfileLevel, profile),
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
            configuredCodec = codec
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
        from sampleBuffer: CMSampleBuffer, codec: MediaCodec, width: Int, height: Int,
        maxPayloadBytes: Int?, captureHostTimeNs: UInt64
    ) -> EncodedFrame? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        guard length > 0, maxPayloadBytes == nil || length <= maxPayloadBytes! else { return nil }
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
            let count = codec == .hevc ? 3 : 2
            for index in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                let psStatus =
                    codec == .hevc
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                        desc, parameterSetIndex: index, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        desc, parameterSetIndex: index, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if psStatus == noErr, let ptr, size > 0 { params.append(Data(bytes: ptr, count: size)) }
            }
        }
        let sps = codec == .h264 && params.count >= 2 ? params[0] : nil
        let pps = codec == .h264 && params.count >= 2 ? params[1] : nil
        return EncodedFrame(
            encoding: .h264AVCC, codec: codec, isKeyFrame: isKeyFrame, width: width, height: height,
            sps: sps, pps: pps, parameterSets: params, payload: payload, captureHostTimeNs: captureHostTimeNs)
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
        private var invalidated = false
        private let failed: @Sendable () -> Void
        var isValid: Bool { lock.withLock { !invalidated } }

        init(failed: @escaping @Sendable () -> Void) { self.failed = failed }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let userStopped = (error as? SCStreamError)?.code == .userStopped
            invalidate()
            if !userStopped { OhmTakeoverCapture.logger.error("Capture stream stopped: \(error.localizedDescription)") }
            failed()
        }

        func invalidate() {
            lock.withLock {
                invalidated = true
                refineItem?.cancel()
                refineItem = nil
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
            store(.init(buffer: buffer, captureHostTimeNs: DispatchTime.now().uptimeNanoseconds))
        }

        func store(_ sample: OhmTakeoverEncoder.DesktopSample) {
            let work = DispatchWorkItem { [weak self] in self?.refine() }
            lock.withLock {
                guard !invalidated else { return }
                latest = sample
                dirty = true
                nextIsPaintover = false
                refineItem?.cancel()
                refineItem = work
            }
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

    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "TakeoverCapture")
    private static let fallbackViewport = CGSize(width: 1280, height: 800)
    private static let devicePreviewWidth: CGFloat = 400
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
    private var activeFilter: SCContentFilter?
    private var stream: SCStream?
    private var streamTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var waitingForCredit: CheckedContinuation<Void, Never>?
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
    var onFailure: (@MainActor () -> Void)?
    private var maxWidth: CGFloat
    private var maxHeight: CGFloat?
    private var targetFPS: Int = 60
    private var activeCodec: MediaCodec = .h264
    private let prefersH264: Bool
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
    var frameIsCurrent: Bool {
        switch source {
        case .desktop, .appWindow: return isActive
        case .browserPage, .device:
            return isActive && !forceKey.value && capturedBounds == bounds && capturedDocument == document
        }
    }
    var isActive: Bool { !isStopped && desktopOutput?.isValid != false }

    // MARK: - Initializers

    init(
        source: Source, maxWidth: CGFloat, maxHeight: CGFloat? = nil, prefersH264: Bool,
        audience: SecretFieldCover.Audience = .anyone
    ) {
        self.source = source
        self.audience = audience
        self.maxWidth = max(320, min(3840, maxWidth))
        self.maxHeight = maxHeight.map { max(240, min(3840, $0)) }
        self.prefersH264 = prefersH264
        self.activeCodec = .h264
        if case .browserPage(let page) = source {
            residency = page.corePage.acquireResidencyHold()
            isStopped = residency == nil
        }
    }

    // MARK: - Actions - Lifecycle

    /// Legacy v1 start (MainActor callback + credit gating).
    func start(
        hasCredit: @escaping @MainActor () -> Bool = { true },
        onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool
    ) {
        guard !isStopped, captureTask == nil else {
            if isStopped { onFailure?() }
            return
        }
        startInternal(
            targetFPS: 60, codec: .h264, maxPayloadBytes: TakeoverWire.maxFramePayloadBytes,
            hasCapacity: { true },
            hasCredit: hasCredit,
            emitFast: nil,
            emitLegacy: onFrame)
    }

    /// High-speed QUIC start: encode + send execute off the main actor with zero credit stall and no payload cap.
    func startFast(
        targetFPS: Int, codec: MediaCodec = .h264,
        hasCapacity: @escaping @Sendable () -> Bool,
        onFrame: @escaping @Sendable (OhmTakeoverEncoder.EncodedFrame) -> Bool
    ) {
        guard !isStopped, captureTask == nil else {
            if isStopped { onFailure?() }
            return
        }
        startInternal(
            targetFPS: targetFPS >= 120 ? 120 : 60, codec: codec, maxPayloadBytes: nil,
            hasCapacity: hasCapacity,
            hasCredit: { true },
            emitFast: onFrame,
            emitLegacy: nil)
    }

    private func startInternal(
        targetFPS: Int, codec: MediaCodec, maxPayloadBytes: Int?,
        hasCapacity: @escaping @Sendable () -> Bool,
        hasCredit: @escaping @MainActor () -> Bool,
        emitFast: (@Sendable (OhmTakeoverEncoder.EncodedFrame) -> Bool)?,
        emitLegacy: (@MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool)?
    ) {
        self.targetFPS = targetFPS
        self.activeCodec = codec
        switch source {
        case .desktop(let filter):
            let output = DesktopOutput { [weak self] in Task { @MainActor in self?.streamFailed() } }
            startSCStream(
                filter: filter, output: output, usedApp: nil, maxPayloadBytes: maxPayloadBytes,
                hasCapacity: hasCapacity, hasCredit: hasCredit, emitFast: emitFast, emitLegacy: emitLegacy)
        case .appWindow(let usedApp, let window):
            guard CGPreflightScreenCaptureAccess() else { return streamFailed() }
            let output = DesktopOutput { [weak self] in Task { @MainActor in self?.streamFailed() } }
            desktopOutput = output
            streamTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let filter = try await OhmWindowPictures.filter(of: window)
                    guard !Task.isCancelled, !self.isStopped else { return }
                    usedApp?.setRemoteStreamActive(true)
                    self.startSCStream(
                        filter: filter, output: output, usedApp: usedApp, maxPayloadBytes: maxPayloadBytes,
                        hasCapacity: hasCapacity, hasCredit: hasCredit, emitFast: emitFast, emitLegacy: emitLegacy)
                } catch {
                    self.streamFailed()
                }
            }
        case .browserPage(let page):
            let size =
                page.viewportSize.width >= 320 && page.viewportSize.height >= 240
                ? page.viewportSize : Self.fallbackViewport
            rendering = page.enginePage.acquireRenderingHold(size: size)
            OhmPagePreviewCoordinator.shared.registerLiveDirtyListener(id: liveDirtyID, page: page) { [weak self] in
                self?.nudge()
            }
            captureTask = Task { [weak self] in
                await self?.runLoop(
                    maxPayloadBytes: maxPayloadBytes, hasCapacity: hasCapacity, hasCredit: hasCredit,
                    emitFast: emitFast, emitLegacy: emitLegacy)
            }
        case .device:
            captureTask = Task { [weak self] in
                await self?.runLoop(
                    maxPayloadBytes: maxPayloadBytes, hasCapacity: hasCapacity, hasCredit: hasCredit,
                    emitFast: emitFast, emitLegacy: emitLegacy)
            }
        }
    }

    private func startSCStream(
        filter: SCContentFilter, output: DesktopOutput, usedApp: OhmUsedApp?, maxPayloadBytes: Int?,
        hasCapacity: @escaping @Sendable () -> Bool,
        hasCredit: @escaping @MainActor () -> Bool,
        emitFast: (@Sendable (OhmTakeoverEncoder.EncodedFrame) -> Bool)?,
        emitLegacy: (@MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool)?
    ) {
        desktopOutput = output
        activeFilter = filter
        let config = SCStreamConfiguration()
        configureSize(config, filter: filter)
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(targetFPS))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 2
        config.showsCursor = true
        config.capturesAudio = false
        let scStream = SCStream(filter: filter, configuration: config, delegate: output)
        desktopConfiguration = config
        stream = scStream
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                try scStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
                try await scStream.startCapture()
                if isStopped { try? await scStream.stopCapture() }
            } catch {
                streamFailed()
            }
        }
        let encoder = self.encoder
        let codec = self.activeCodec
        let fps = self.targetFPS
        let forceKey = self.forceKey
        if let emitFast {
            // Fast QUIC path: encode + send completely off the main actor.
            captureTask = Task.detached(priority: .userInteractive) { [weak output] in
                guard let output else { return }
                var drops = 0
                for await _ in output.wake.stream {
                    guard !Task.isCancelled, output.isValid else { return }
                    guard hasCapacity(), let taken = output.takeMarked(force: forceKey.value) else {
                        continue
                    }
                    let force = forceKey.take()
                    let result = await encoder.encode(
                        taken.sample, codec: codec, fps: fps, forceKeyFrame: force,
                        paintover: taken.paintover && !force, maxPayloadBytes: nil)
                    guard !Task.isCancelled, output.isValid else { return }
                    switch result {
                    case .frame(let frame):
                        drops = 0
                        if !emitFast(frame) { forceKey.set() }
                    case .oversized, .dropped:
                        drops += 1
                        if drops < 5 { forceKey.set() }
                    }
                }
            }
            return
        }
        // Legacy v1 path.
        captureTask = Task { [weak self] in
            var first = true
            var drops = 0
            for await _ in output.wake.stream {
                guard let self, !isStopped, !Task.isCancelled else { return }
                guard hasCredit(), let taken = output.takeMarked(force: forceKey.value) else { continue }
                let force = forceKey.take()
                let result = await encoder.encode(
                    taken.sample, codec: codec, fps: fps, forceKeyFrame: force,
                    paintover: taken.paintover && !force, maxPayloadBytes: maxPayloadBytes)
                guard !isStopped, !Task.isCancelled, output.isValid else { return }
                switch result {
                case .oversized:
                    drops = 0
                    guard encoder.reduceDesktopRate() else { return streamFailed() }
                    requestKeyFrame()
                case .dropped:
                    drops += 1
                    guard drops < 3 else { return streamFailed() }
                    requestKeyFrame()
                case .frame(let frame):
                    drops = 0
                    if let emitLegacy, await emitLegacy(frame, first) { first = false } else { requestKeyFrame() }
                }
            }
        }
    }

    nonisolated func recordFeedback(_ feedback: MediaFeedback) {
        encoder.recordFeedback(feedback)
        if feedback.requestKeyFrame {
            forceKey.set()
            outputBox.withLock { $0 }?.wake.continuation.yield()
        }
    }

    nonisolated func signalCapacity() {
        outputBox.withLock { $0 }?.wake.continuation.yield()
    }

    func creditAvailable() {
        signalCapacity()
        sleepTask?.cancel()
        waitingForCredit?.resume()
        waitingForCredit = nil
    }

    private func streamFailed() {
        guard !isStopped else { return }
        stop()
        onFailure?()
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
        if let filter = activeFilter, let config = desktopConfiguration, let stream {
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
        func setGeneration(_ generation: Int) {
            state.withLock {
                $0.generation = UInt32(max(1, generation))
                $0.sequence = 0
            }
        }
        func nextMeta() -> (UInt32, UInt32, Bool)? {
            state.withLock { s in
                guard s.authorized else { return nil }
                s.sequence &+= 1
                if s.sequence == 0 { s.sequence = 1 }
                return (s.generation, s.sequence, s.focused)
            }
        }
    }

    /// Starts the shared QUIC media pipeline off the main actor (zero per-frame `@MainActor` hops).
    func startMediaSession(
        requestedMaxFPS: Int?,
        fastState: FastMediaState,
        checkAuthorized: @escaping @Sendable () -> Bool = { true },
        onClosed: @escaping @Sendable () -> Void
    ) async -> MediaSessionOffer? {
        let hostMaxFPS = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let targetFPS = min(requestedMaxFPS ?? 60, hostMaxFPS) >= 120 ? 120 : 60
        guard
            let offer = await MediaQUICHost.shared.openSession(
                maxFPS: targetFPS, codec: .h264,
                onConnected: { [weak self] in
                    self?.forceKey.set()
                    self?.signalCapacity()
                },
                onFeedback: { [weak self] feedback in self?.recordFeedback(feedback) },
                onClosed: onClosed)
        else { return nil }
        startFast(
            targetFPS: targetFPS, codec: .h264,
            hasCapacity: {
                fastState.isAuthorized && checkAuthorized()
                    && (!MediaQUICHost.shared.isConnected || MediaQUICHost.shared.hasSendCapacity)
            },
            onFrame: { [weak self] encoded in
                guard MediaQUICHost.shared.isConnected, let (gen, seq, focused) = fastState.nextMeta() else {
                    return false
                }
                let frame = MediaFrame(
                    codec: encoded.codec, isKeyFrame: encoded.isKeyFrame, textInputFocused: focused,
                    width: encoded.width, height: encoded.height, geometryGeneration: gen, sequence: seq,
                    captureHostTimeNs: encoded.captureHostTimeNs, parameterSets: encoded.parameterSets,
                    payload: encoded.payload)
                return MediaQUICHost.shared.sendFrame(frame) { [weak self] in self?.signalCapacity() }
            })
        return offer
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        creditAvailable()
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
        activeFilter = nil
        encoder.invalidate()
        let activeStream = stream
        stream = nil
        if let activeStream {
            Task {
                try? await activeStream.stopCapture()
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

    private func runLoop(
        maxPayloadBytes: Int?,
        hasCapacity: @escaping @Sendable () -> Bool,
        hasCredit: @escaping @MainActor () -> Bool,
        emitFast: (@Sendable (OhmTakeoverEncoder.EncodedFrame) -> Bool)?,
        emitLegacy: (@MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool)?
    ) async {
        let activeInterval: Duration = .nanoseconds(16_666_667)
        var sentFirst = false
        var paintoverDue: ContinuousClock.Instant?
        var lastCGImage: CGImage?
        var lastSample: OhmTakeoverEncoder.DesktopSample?

        while !Task.isCancelled && !isStopped {
            if emitFast == nil && !hasCredit() {
                await withCheckedContinuation { waitingForCredit = $0 }
                continue
            }
            if !hasCapacity() {
                try? await Task.sleep(for: .milliseconds(4))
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
                let refined: OhmTakeoverEncoder.EncodeResult?
                if let lastSample {
                    refined = await encoder.encode(
                        lastSample, codec: activeCodec, fps: targetFPS, forceKeyFrame: false, paintover: true,
                        maxPayloadBytes: maxPayloadBytes)
                } else if let lastCGImage {
                    refined = await encoder.encodeImage(
                        lastCGImage, codec: activeCodec, fps: targetFPS, forceKeyFrame: false, paintover: true,
                        maxPayloadBytes: maxPayloadBytes, captureHostTimeNs: captureNs)
                } else {
                    refined = nil
                }
                if case .frame(let frame) = refined, !isStopped, !Task.isCancelled {
                    if let emitFast {
                        _ = emitFast(frame)
                    } else if let emitLegacy {
                        _ = await emitLegacy(frame, false)
                    }
                }
                continue
            }

            let capture = await captureTabOrDevice(refresh: force, captureNs: captureNs)
            guard !isStopped, !Task.isCancelled else { return }
            let encoded: OhmTakeoverEncoder.EncodeResult?
            switch capture {
            case .sample(let sample):
                lastSample = sample
                lastCGImage = nil
                encoded = await encoder.encode(
                    sample, codec: activeCodec, fps: targetFPS, forceKeyFrame: force || !sentFirst,
                    paintover: false, maxPayloadBytes: maxPayloadBytes)
            case .picture(let image):
                lastCGImage = image
                lastSample = nil
                encoded = await encoder.encodeImage(
                    image, codec: activeCodec, fps: targetFPS, forceKeyFrame: force || !sentFirst,
                    paintover: false, maxPayloadBytes: maxPayloadBytes, captureHostTimeNs: captureNs)
            case .unchanged:
                encoded = nil
            case .unavailable:
                encoded = nil
                if force { requestKeyFrame() }
            }

            if case .frame(let frame) = encoded, !isStopped, !Task.isCancelled {
                let delivered: Bool
                if let emitFast {
                    delivered = emitFast(frame)
                } else if let emitLegacy {
                    delivered = await emitLegacy(frame, !sentFirst)
                } else {
                    delivered = false
                }
                if delivered {
                    sentFirst = true
                    lastActivity = .now
                    if prefersH264 { paintoverDue = .now + .milliseconds(160) }
                } else {
                    requestKeyFrame()
                }
            }

            let quiet = ContinuousClock.now - lastActivity
            let interval = pace(after: quiet, activeInterval: activeInterval)
            let nextDeadline = started + interval
            if nextDeadline > .now {
                if interval == activeInterval {
                    try? await Task.sleep(until: nextDeadline, clock: .continuous)
                } else {
                    let sleeper = Task<Void, Never> { try? await Task.sleep(until: nextDeadline, clock: .continuous) }
                    sleepTask = sleeper
                    await sleeper.value
                    sleepTask = nil
                }
            }
        }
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
