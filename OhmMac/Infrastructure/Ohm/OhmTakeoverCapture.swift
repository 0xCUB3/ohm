import AppKit
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import OhmAgentRuntime
import OhmDeviceLink
@preconcurrency import ScreenCaptureKit
import VideoToolbox

// MARK: - Hardware H.264 / JPEG Frame Encoder

/// Low-latency hardware H.264 encoder (`VTCompressionSession`, zero B-frames, IDR on start/resize/recovery)
/// with automatic JPEG fallback for fast initial frames or payloads exceeding the wire budget.
/// Created lazily only while an interactive takeover stream is active; released immediately on stop.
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
    private var frameIndex: Int64 = 0
    private var lastEncoded: EncodedFrame?

    // MARK: - Initializers

    init() {}

    deinit {
        invalidate()
    }

    // MARK: - Actions - Encoding

    func encode(
        image: CGImage,
        prefersH264: Bool,
        forceKeyFrame: Bool
    ) -> EncodedFrame? {
        let width = max(2, (image.width / 2) * 2)
        let height = max(2, (image.height / 2) * 2)
        if prefersH264, let h264 = encodeH264(image: image, width: width, height: height, forceKeyFrame: forceKeyFrame)
        {
            if h264.payload.count <= Self.maxPayloadBytes {
                return h264
            }
        }
        return encodeJPEG(image: image, maxBytes: Self.maxPayloadBytes)
    }

    func invalidate() {
        lock.lock()
        let active = session
        session = nil
        configuredSize = (0, 0)
        lastEncoded = nil
        lock.unlock()
        if let active {
            VTCompressionSessionCompleteFrames(active, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(active)
        }
    }

    /// Compresses `image` to a bounded JPEG thumbnail (used for on-demand remote agent surface cards
    /// and still fallback frames).
    static func encodeJPEG(image: CGImage, maxBytes: Int, initialQuality: CGFloat = 0.72) -> EncodedFrame? {
        var quality = initialQuality
        var currentImage = image
        for _ in 0..<4 {
            let output = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) {
                let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
                CGImageDestinationAddImage(destination, currentImage, options as CFDictionary)
                if CGImageDestinationFinalize(destination), output.length > 0, output.length <= maxBytes {
                    return EncodedFrame(
                        encoding: .jpeg,
                        isKeyFrame: true,
                        width: currentImage.width,
                        height: currentImage.height,
                        sps: nil,
                        pps: nil,
                        payload: output as Data
                    )
                }
            }
            quality = max(0.35, quality - 0.14)
            if currentImage.width > 640, let scaled = downscale(currentImage, factor: 0.75) {
                currentImage = scaled
            }
        }
        return nil
    }

    private func encodeJPEG(image: CGImage, maxBytes: Int) -> EncodedFrame? {
        Self.encodeJPEG(image: image, maxBytes: maxBytes)
    }

    private func encodeH264(
        image: CGImage,
        width: Int,
        height: Int,
        forceKeyFrame: Bool
    ) -> EncodedFrame? {
        guard let pixelBuffer = Self.makePixelBuffer(from: image, width: width, height: height) else { return nil }
        guard let session = ensureSession(width: width, height: height) else { return nil }

        let pts = CMTime(value: frameIndex, timescale: 30)
        frameIndex += 1
        var frameProps: [CFString: Any] = [:]
        if forceKeyFrame {
            frameProps[kVTEncodeFrameOptionKey_ForceKeyFrame] = kCFBooleanTrue
        }

        lock.lock()
        lastEncoded = nil
        lock.unlock()

        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: CMTime(value: 1, timescale: 30),
            frameProperties: frameProps.isEmpty ? nil : frameProps as CFDictionary,
            infoFlagsOut: nil
        ) { [weak self] callbackStatus, _, sampleBuffer in
            guard let self, callbackStatus == noErr, let sampleBuffer else { return }
            if let frame = Self.extractH264(from: sampleBuffer, width: width, height: height) {
                self.lock.lock()
                self.lastEncoded = frame
                self.lock.unlock()
            }
        }
        guard status == noErr else { return nil }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
        lock.lock()
        let result = lastEncoded
        lastEncoded = nil
        lock.unlock()
        return result
    }

    private func ensureSession(width: Int, height: Int) -> VTCompressionSession? {
        lock.lock()
        if let existing = session, configuredSize == (width, height) {
            lock.unlock()
            return existing
        }
        let stale = session
        session = nil
        configuredSize = (0, 0)
        lock.unlock()

        if let stale {
            VTCompressionSessionInvalidate(stale)
        }

        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let created else { return nil }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(
            created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 60 as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: 2_200_000 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(created)

        lock.lock()
        session = created
        configuredSize = (width, height)
        lock.unlock()
        return created
    }

    private static func extractH264(
        from sampleBuffer: CMSampleBuffer,
        width: Int,
        height: Int
    ) -> EncodedFrame? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard
            CMBlockBufferGetDataPointer(
                dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            ) == kCMBlockBufferNoErr, let dataPointer, totalLength > 0
        else { return nil }

        let attachments =
            CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyFrame = !notSync

        var spsData: Data?
        var ppsData: Data?
        if isKeyFrame, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var spsPtr: UnsafePointer<UInt8>?
            var spsSize = 0
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr,
                parameterSetSizeOut: &spsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ) == noErr, let spsPtr, spsSize > 0 {
                spsData = Data(bytes: spsPtr, count: spsSize)
            }
            var ppsPtr: UnsafePointer<UInt8>?
            var ppsSize = 0
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr,
                parameterSetSizeOut: &ppsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ) == noErr, let ppsPtr, ppsSize > 0 {
                ppsData = Data(bytes: ppsPtr, count: ppsSize)
            }
        }

        let payload = Data(bytes: dataPointer, count: totalLength)
        return EncodedFrame(
            encoding: .h264AVCC,
            isKeyFrame: isKeyFrame,
            width: width,
            height: height,
            sps: spsData,
            pps: ppsData,
            payload: payload
        )
    }

    private static func makePixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        guard
            CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer
            ) == kCVReturnSuccess, let pixelBuffer
        else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard
            let context = CGContext(
                data: baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }

    private static func downscale(_ image: CGImage, factor: CGFloat) -> CGImage? {
        let width = max(2, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(2, Int((CGFloat(image.height) * factor).rounded()))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

// MARK: - Live Target Capture

/// Captures redacted frames from either an Ohm `BrowserPage` (via `coveredPicture` + `holdRendering`,
/// requiring zero Screen Recording permission) or a native Mac app window (via `SCStream` +
/// `OhmWindowPictures` redaction). Zero resources exist when stopped.
@MainActor
final class OhmTakeoverCapture {
    // MARK: - Types

    enum Source {
        case browserPage(BrowserPage)
        case appWindow(OhmUsedApp, OhmMacComputerWindow)
    }

    // MARK: - Static Variables

    private static let activeInterval: Duration = .milliseconds(160)
    private static let idleInterval: Duration = .milliseconds(650)

    // MARK: - Variables

    private let source: Source
    private let encoder = OhmTakeoverEncoder()
    private var maxWidth: CGFloat
    private var prefersH264: Bool
    private var didHoldRendering = false
    private var windowPictures: OhmWindowPictures?
    private var captureTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var lastFrameDigest: Data?
    private var isStopped = false
    private var lastInputAt: ContinuousClock.Instant = .now

    // MARK: - Initializers

    init(source: Source, maxWidth: CGFloat, prefersH264: Bool) {
        self.source = source
        self.maxWidth = max(320, min(1440, maxWidth))
        self.prefersH264 = prefersH264
    }

    // MARK: - Actions - Lifecycle

    func start(
        onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool
    ) {
        guard captureTask == nil, !isStopped else { return }
        switch source {
        case .browserPage(let page):
            let size =
                page.viewportSize.width >= 320 && page.viewportSize.height >= 240
                ? page.viewportSize : CGSize(width: 1280, height: 800)
            if page.nativeView.window == nil || page.nativeView.isHiddenOrHasHiddenAncestor {
                didHoldRendering = page.enginePage.holdRendering(true, size: size)
            }
        case .appWindow(let usedApp, _):
            usedApp.setRemoteStreamActive(true)
        }

        captureTask = Task { [weak self] in
            await self?.runLoop(onFrame: onFrame)
        }
    }

    func updateViewport(width: CGFloat) {
        let clamped = max(320, min(1440, width))
        guard abs(clamped - maxWidth) >= 24 else { return }
        maxWidth = clamped
        lastFrameDigest = nil
        nudge()
    }

    func nudge() {
        lastInputAt = .now
        sleepTask?.cancel()
    }

    func requestKeyFrame() {
        lastFrameDigest = nil
        nudge()
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        sleepTask?.cancel()
        sleepTask = nil
        captureTask?.cancel()
        captureTask = nil
        encoder.invalidate()
        switch source {
        case .browserPage(let page):
            if didHoldRendering {
                _ = page.enginePage.holdRendering(false, size: .zero)
                didHoldRendering = false
            }
        case .appWindow(let usedApp, _):
            usedApp.setRemoteStreamActive(false)
        }
        windowPictures = nil
    }

    /// Captures a single redacted JPEG thumbnail for a remote agent surface card.
    static func snapshotPreview(for source: Source, width: CGFloat = 380) async -> Data? {
        guard let cgImage = await captureOnce(for: source, width: width) else { return nil }
        return await Task.detached(priority: .utility) {
            OhmTakeoverEncoder.encodeJPEG(
                image: cgImage, maxBytes: TakeoverWire.maxPreviewPayloadBytes, initialQuality: 0.65
            )?.payload
        }.value
    }

    private static func captureOnce(for source: Source, width: CGFloat) async -> CGImage? {
        switch source {
        case .browserPage(let page):
            let held: Bool
            if page.nativeView.window == nil || page.nativeView.isHiddenOrHasHiddenAncestor {
                held = page.enginePage.holdRendering(true, size: CGSize(width: 1280, height: 800))
            } else {
                held = false
            }
            defer {
                if held { _ = page.enginePage.holdRendering(false, size: .zero) }
            }
            guard let image = await page.coveredPicture(width: width) else { return nil }
            var rect = CGRect(origin: .zero, size: image.size)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess(),
                var pictures = try? await OhmWindowPictures(window, side: width)
            else { return nil }
            return try? await pictures.next()
        }
    }

    private func runLoop(
        onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool
    ) async {
        var sentFirst = false
        var forceKeyFrame = true

        while !Task.isCancelled && !isStopped {
            if let cgImage = await captureFrame() {
                let digest = Self.quickDigest(cgImage)
                let changed = (digest != lastFrameDigest) || forceKeyFrame || !sentFirst
                if changed {
                    let useH264 = sentFirst && prefersH264
                    let shouldForceKey = forceKeyFrame || !sentFirst
                    let encoder = self.encoder
                    let encoded = await Task.detached(priority: .userInitiated) {
                        encoder.encode(image: cgImage, prefersH264: useH264, forceKeyFrame: shouldForceKey)
                    }.value
                    guard !Task.isCancelled && !isStopped else { break }
                    if let encoded {
                        let delivered = await onFrame(encoded, !sentFirst)
                        if delivered {
                            lastFrameDigest = digest
                            sentFirst = true
                            forceKeyFrame = false
                        } else {
                            // Credit window saturated or transport busy: never drop an H.264 reference frame silently.
                            forceKeyFrame = true
                        }
                    }
                }
            }

            let isActive = (ContinuousClock.now - lastInputAt) < .seconds(3)
            let interval = isActive ? Self.activeInterval : Self.idleInterval
            let sleeper = Task<Void, Never> { try? await Task.sleep(for: interval) }
            sleepTask = sleeper
            await sleeper.value
            if sleepTask == sleeper { sleepTask = nil }
            guard !Task.isCancelled && !isStopped else { break }
        }
    }

    private func captureFrame() async -> CGImage? {
        switch source {
        case .browserPage(let page):
            guard let image = await page.coveredPicture(width: maxWidth) else { return nil }
            var rect = CGRect(origin: .zero, size: image.size)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess() else { return nil }
            var pictures =
                if let existing = windowPictures {
                    existing
                } else {
                    try? await OhmWindowPictures(window, side: maxWidth)
                }
            let image = try? await pictures?.next()
            windowPictures = pictures
            return image
        }
    }

    private static func quickDigest(_ image: CGImage) -> Data? {
        guard let data = image.dataProvider?.data as Data? else { return nil }
        let strideStep = max(1, data.count / 1024)
        var sample = Data()
        sample.reserveCapacity(1024)
        var idx = 0
        while idx < data.count && sample.count < 1024 {
            sample.append(data[idx])
            idx += strideStep
        }
        return Data(SHA256.hash(data: sample))
    }
}
