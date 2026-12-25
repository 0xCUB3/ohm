import AppKit
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import OSLog
import OhmAgentRuntime
import OhmDeviceLink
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
    private var frameIndex: Int64 = 0
    private var lastEncoded: EncodedFrame?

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
            let current = session
            session = nil
            configuredSize = (0, 0)
            lastEncoded = nil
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
        guard let pixelBuffer = Self.makePixelBuffer(from: image, width: width, height: height),
            let session = ensureSession(width: width, height: height)
        else { return nil }

        let pts = CMTime(value: frameIndex, timescale: 30)
        frameIndex += 1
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

    private func ensureSession(width: Int, height: Int) -> VTCompressionSession? {
        let (existing, stale): (VTCompressionSession?, VTCompressionSession?) = lock.withLock {
            if let session, configuredSize == (width, height) { return (session, nil) }
            let previous = session
            session = nil
            configuredSize = (0, 0)
            return (nil, previous)
        }
        if let existing { return existing }
        if let stale { VTCompressionSessionInvalidate(stale) }

        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { return nil }

        for (key, value): (CFString, CFTypeRef) in [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 60 as CFNumber),
            (kVTCompressionPropertyKey_AverageBitRate, 2_200_000 as CFNumber),
        ] { VTSessionSetProperty(created, key: key, value: value) }
        VTCompressionSessionPrepareToEncodeFrames(created)
        return lock.withLock {
            session = created
            configuredSize = (width, height)
            return created
        }
    }

    private static func extractH264(from sampleBuffer: CMSampleBuffer, width: Int, height: Int) -> EncodedFrame? {
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer),
            CMBlockBufferGetDataPointer(
                dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer) == kCMBlockBufferNoErr, let dataPointer, totalLength > 0
        else { return nil }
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
            payload: Data(bytes: dataPointer, count: totalLength))
    }

    private static func makePixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs =
            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
            as CFDictionary
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
            makeContext(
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
        case appWindow(OhmUsedApp, OhmMacComputerWindow)
    }

    private final class StreamDelegate: NSObject, SCStreamDelegate, SCStreamOutput {
        private let onStop: @Sendable (Bool) -> Void

        init(onStop: @escaping @Sendable (Bool) -> Void) { self.onStop = onStop }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let isPersons = (error as? SCStreamError)?.code == .userStopped
            if !isPersons {
                OhmTakeoverCapture.logger.error("Takeover keep-alive stream stopped: \(error.localizedDescription)")
            }
            onStop(isPersons)
        }

        func stream(
            _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
        ) {}
    }

    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "TakeoverCapture")
    private static let activeInterval: Duration = .milliseconds(160)
    private static let idleInterval: Duration = .milliseconds(650)
    private static let fallbackViewport = CGSize(width: 1280, height: 800)

    // MARK: - Variables

    private let source: Source
    private let encoder = OhmTakeoverEncoder()
    private let sampleQueue = DispatchQueue(label: "app.ohm.takeover-capture.stream", qos: .utility)
    private var maxWidth: CGFloat
    private var prefersH264: Bool
    private var didHoldRendering = false
    private var windowPictures: OhmWindowPictures?
    private var keepAliveStream: SCStream?
    private var streamDelegate: StreamDelegate?
    private var streamTask: Task<Void, Never>?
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

    func start(onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool) {
        guard captureTask == nil, !isStopped else { return }
        switch source {
        case .browserPage(let page):
            let size =
                page.viewportSize.width >= 320 && page.viewportSize.height >= 240
                ? page.viewportSize : Self.fallbackViewport
            if Self.shouldHold(page) { didHoldRendering = page.enginePage.holdRendering(true, size: size) }
        case .appWindow(let usedApp, let window):
            startKeepAliveStream(for: window, usedApp: usedApp)
        }
        captureTask = Task { [weak self] in await self?.runLoop(onFrame: onFrame) }
    }

    private func startKeepAliveStream(for window: OhmMacComputerWindow, usedApp: OhmUsedApp) {
        guard CGPreflightScreenCaptureAccess() else { return }
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let filter = try await OhmWindowPictures.filter(of: window)
                guard !Task.isCancelled, !self.isStopped else { return }
                let configuration = SCStreamConfiguration()
                (configuration.width, configuration.height) = (16, 16)
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                configuration.showsCursor = false
                let delegate = StreamDelegate { [weak self] isPersons in
                    Task { @MainActor in self?.stop(stoppedByUser: isPersons) }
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
                usedApp.setRemoteStreamActive(true)
            } catch {
                Self.logger.error(
                    "Failed to start takeover keep-alive stream for window \(window.id): \(error.localizedDescription)")
            }
        }
    }

    func updateViewport(width: CGFloat) {
        let clamped = max(320, min(1440, width))
        guard abs(clamped - maxWidth) >= 24 else { return }
        maxWidth = clamped
        requestKeyFrame()
    }
    func nudge() {
        lastInputAt = .now
        sleepTask?.cancel()
    }
    func requestKeyFrame() {
        lastFrameDigest = nil
        nudge()
    }

    func stop() { stop(stoppedByUser: false) }

    private func stop(stoppedByUser: Bool) {
        guard !isStopped else { return }
        isStopped = true
        streamTask?.cancel()
        streamTask = nil
        sleepTask?.cancel()
        sleepTask = nil
        captureTask?.cancel()
        captureTask = nil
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
            if didHoldRendering {
                _ = page.enginePage.holdRendering(false, size: .zero)
                didHoldRendering = false
            }
        case .appWindow(let usedApp, _):
            if stoppedByUser {
                OhmUsedApps.shared.remove(usedApp)
            } else {
                usedApp.setRemoteStreamActive(false)
            }
        }
        windowPictures = nil
    }

    /// Captures a single redacted JPEG thumbnail for a remote agent surface card.
    static func snapshotPreview(for source: Source, width: CGFloat = 380) async -> Data? {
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
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess(),
                var pictures = try? await OhmWindowPictures(window, side: width)
            else { return nil }
            return try? await pictures.next()
        }
    }

    private func runLoop(onFrame: @escaping @MainActor (OhmTakeoverEncoder.EncodedFrame, Bool) async -> Bool) async {
        var sentFirst = false
        var forceKeyFrame = true
        while !Task.isCancelled && !isStopped {
            if let cgImage = await captureFrame() {
                let digest = Self.quickDigest(cgImage)
                if digest != lastFrameDigest || forceKeyFrame || !sentFirst {
                    let encoder = self.encoder
                    let (useH264, forceKey) = (sentFirst && prefersH264, forceKeyFrame || !sentFirst)
                    let encoded = await Task.detached(priority: .userInitiated) {
                        encoder.encode(image: cgImage, prefersH264: useH264, forceKeyFrame: forceKey)
                    }.value
                    guard !Task.isCancelled && !isStopped else { break }
                    if let encoded, await onFrame(encoded, !sentFirst) {
                        lastFrameDigest = digest
                        sentFirst = true
                        forceKeyFrame = false
                    } else if encoded != nil {
                        // Never drop an H.264 reference frame silently when transport credit is full.
                        forceKeyFrame = true
                    }
                }
            }
            let interval = (ContinuousClock.now - lastInputAt) < .seconds(3) ? Self.activeInterval : Self.idleInterval
            let sleeper = Task<Void, Never> { try? await Task.sleep(for: interval) }
            sleepTask = sleeper
            await sleeper.value
            if sleepTask == sleeper { sleepTask = nil }
        }
    }

    private func captureFrame() async -> CGImage? {
        switch source {
        case .browserPage(let page):
            return await Self.browserCGImage(from: page, width: maxWidth)
        case .appWindow(_, let window):
            guard CGPreflightScreenCaptureAccess() else { return nil }
            var pictures =
                windowPictures != nil ? windowPictures : try? await OhmWindowPictures(window, side: maxWidth)
            let image = try? await pictures?.next()
            windowPictures = pictures
            return image
        }
    }

    private static func browserCGImage(from page: BrowserPage, width: CGFloat) async -> CGImage? {
        guard let image = await page.coveredPicture(width: width) else { return nil }
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
    private static func shouldHold(_ page: BrowserPage) -> Bool {
        page.nativeView.window == nil || page.nativeView.isHiddenOrHasHiddenAncestor
    }
    private static func quickDigest(_ image: CGImage) -> Data? {
        guard let data = image.dataProvider?.data as Data? else { return nil }
        let sample = Data(stride(from: 0, to: data.count, by: max(1, data.count / 1024)).prefix(1024).map { data[$0] })
        return Data(SHA256.hash(data: sample))
    }
}
