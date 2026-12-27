import AVFoundation
import CoreGraphics
import CoreMedia
import CoreText
import Foundation
import ImageIO
import OhmAgentRuntime
import OhmPageProbe
import Speech
import Synchronization
import UniformTypeIdentifiers

/// Builds compact timestamped storyboard contact sheets and runs bounded on-device speech
/// transcription for web media without seeking, playing, muting, or persisting raw media to disk.
enum OhmMediaInspector {
    // MARK: - Types

    /// Where a storyboard's pixels came from.
    enum StoryboardSource: String, Codable, Sendable, Hashable {
        case directAsset = "direct_asset"
        case liveFallback = "live_fallback"
    }

    /// Parameters for building a multi-frame storyboard contact sheet.
    struct StoryboardRequest: Sendable, Hashable {
        let aroundSeconds: Double
        let windowSeconds: Double
        let durationSeconds: Double?
        let frameCount: Int
        let maxWidth: Int
        let jpegQuality: Double
        let maxBytes: Int
        let timeout: Duration

        init(
            aroundSeconds: Double = 0,
            windowSeconds: Double = 60,
            durationSeconds: Double? = nil,
            frameCount: Int = OhmMediaInspector.defaultFrameCount,
            maxWidth: Int = OhmMediaInspector.defaultMaxWidth,
            jpegQuality: Double = OhmMediaInspector.defaultJPEGQuality,
            maxBytes: Int = OhmMediaInspector.maxStoryboardBytes,
            timeout: Duration = OhmMediaInspector.defaultStoryboardTimeout
        ) {
            self.aroundSeconds = aroundSeconds.isFinite ? max(0, aroundSeconds) : 0
            self.windowSeconds = windowSeconds.isFinite ? min(max(windowSeconds, 1), 600) : 60
            if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 {
                self.durationSeconds = durationSeconds
            } else {
                self.durationSeconds = nil
            }
            self.frameCount = min(max(frameCount, 1), OhmMediaInspector.maxFrameCount)
            self.maxWidth = min(max(maxWidth, 256), OhmMediaInspector.defaultMaxWidth)
            self.jpegQuality = min(max(jpegQuality, 0.25), 0.92)
            self.maxBytes = min(max(maxBytes, 16_000), OhmMediaInspector.maxStoryboardBytes)
            self.timeout = min(timeout, OhmMediaInspector.hardStoryboardTimeout)
        }
    }

    /// Sendable snapshot of one recognized speech segment.
    struct WordSegment: Sendable, Hashable {
        let text: String
        let timestamp: Double
        let duration: Double
    }

    /// Encoded storyboard contact sheet and the timestamps shown in its tiles.
    struct StoryboardResult: Sendable, Hashable {
        let jpegData: Data
        let frameCount: Int
        let timestamps: [Double]
        let source: StoryboardSource
        let width: Int
        let height: Int
        let elapsedMs: Int

        var byteCount: Int { jpegData.count }
        var formattedTimestamps: [String] { timestamps.map(OhmMediaInspector.formatTimestamp) }
    }

    /// Self-describing outcome status for on-device audio transcription fallback.
    struct TranscriptionStatus: Hashable, Sendable, Codable {
        static let available = TranscriptionStatus(rawValue: "available", hasTranscript: true)
        static let speechPermissionRequired = TranscriptionStatus(
            rawValue: "speech_permission_required", hasTranscript: false)
        static let onDeviceUnavailable = TranscriptionStatus(rawValue: "on_device_unavailable", hasTranscript: false)
        static let noAudioTrack = TranscriptionStatus(rawValue: "no_audio_track", hasTranscript: false)
        static let noTranscript = TranscriptionStatus(rawValue: "no_transcript", hasTranscript: false)
        static let timedOut = TranscriptionStatus(rawValue: "timed_out", hasTranscript: false)
        static let privateBlocked = TranscriptionStatus(rawValue: "private_blocked", hasTranscript: false)
        static let failed = TranscriptionStatus(rawValue: "failed", hasTranscript: false)

        let rawValue: String
        let hasTranscript: Bool

        init(rawValue: String, hasTranscript: Bool) {
            self.rawValue = rawValue
            self.hasTranscript = hasTranscript
        }

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            self = TranscriptionStatus(rawValue: value, hasTranscript: value == Self.available.rawValue)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    /// Parameters for bounded on-device speech recognition over a media slice.
    struct TranscriptionRequest: Sendable, Hashable {
        let aroundSeconds: Double
        let windowSeconds: Double
        let durationSeconds: Double?
        let language: String?
        let maxChars: Int
        let timeout: Duration

        init(
            aroundSeconds: Double = 0,
            windowSeconds: Double = 60,
            durationSeconds: Double? = nil,
            language: String? = nil,
            maxChars: Int = 6_000,
            timeout: Duration = OhmMediaInspector.defaultTranscriptionTimeout
        ) {
            self.aroundSeconds = aroundSeconds.isFinite ? max(0, aroundSeconds) : 0
            let clampedWindow = windowSeconds.isFinite ? windowSeconds : 60
            self.windowSeconds = min(max(clampedWindow, 1), OhmMediaInspector.maxTranscriptionWindowSeconds)
            if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 {
                self.durationSeconds = durationSeconds
            } else {
                self.durationSeconds = nil
            }
            let trimmed = language?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.language = (trimmed?.isEmpty == false) ? trimmed : nil
            self.maxChars = min(max(maxChars, 200), 24_000)
            self.timeout = min(timeout, OhmMediaInspector.hardTranscriptionTimeout)
        }
    }

    /// Output of local on-device speech transcription.
    struct TranscriptionResult: Sendable, Hashable {
        static let onDeviceSource = "on_device_speech"

        let status: TranscriptionStatus
        let source: String
        let language: String?
        let cues: [PageTranscript.Cue]
        let isTruncated: Bool
        let elapsedMs: Int

        static func empty(
            _ status: TranscriptionStatus, language: String? = nil, elapsedMs: Int = 0
        ) -> TranscriptionResult {
            TranscriptionResult(
                status: status, source: onDeviceSource, language: language, cues: [], isTruncated: false,
                elapsedMs: elapsedMs)
        }
    }

    /// Direct DOM media metadata probed without playing, pausing, muting, or seeking the player.
    struct DirectMediaInfo: Codable, Sendable, Hashable {
        let kind: String?
        let src: String?
        let currentTime: Double
        let duration: Double?
        let crossOrigin: String?
        let isLive: Bool
        let hasAudioHint: Bool
        let hasVideo: Bool
        let pageOrigin: String?

        var sourceURL: URL? {
            guard let src, !src.isEmpty else { return nil }
            return URL(string: src)
        }

        var shouldBuildStoryboard: Bool {
            guard hasVideo, !isLive, let duration, duration.isFinite else { return false }
            return duration > OhmMediaInspector.minStoryboardDurationSeconds
        }

        init?(decoding raw: Any?) {
            guard let raw, JSONSerialization.isValidJSONObject(raw),
                let data = try? JSONSerialization.data(withJSONObject: raw),
                let value = try? JSONDecoder().decode(Self.self, from: data)
            else { return nil }
            self = value
        }
    }

    /// Combined media inspection output for callers that consume storyboard + transcript metadata together.
    struct InspectionResult: Sendable {
        let moment: PageMediaMoment
        let picture: BrowserPagePicture?
        let storyboard: StoryboardResult?
        let transcription: TranscriptionResult?
        let transcriptSource: String

        /// Structured JSON-safe metadata describing the upgraded storyboard and transcript fallback.
        func metadataDictionary() -> [String: Any] {
            var metadata: [String: Any] = ["transcriptSource": transcriptSource]
            if let storyboard {
                metadata["storyboardFrameCount"] = storyboard.frameCount
                metadata["storyboardTimestamps"] = storyboard.formattedTimestamps
                metadata["storyboardSource"] = storyboard.source.rawValue
                metadata["storyboardWidth"] = storyboard.width
                metadata["storyboardHeight"] = storyboard.height
                metadata["storyboardBytes"] = storyboard.byteCount
                metadata["storyboardElapsedMs"] = storyboard.elapsedMs
            }
            if let transcription {
                metadata["onDeviceTranscriptStatus"] = transcription.status.rawValue
                metadata["onDeviceTranscriptElapsedMs"] = transcription.elapsedMs
            }
            return metadata
        }
    }

    /// Enforces scheme, userinfo, and cross-origin-to-private redirect blocking for ephemeral media probes.
    private final class ProbeRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        private let pageOrigin: String?

        init(pageOrigin: String?) {
            self.pageOrigin = pageOrigin
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let url = request.url,
                OhmMediaInspector.isAllowedDirectURL(
                    url, pageOrigin: pageOrigin, crossOrigin: nil, isPrivate: false, allowLocalFile: false)
            else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    // MARK: - Static Variables

    static let defaultFrameCount = 4
    static let maxFrameCount = 9
    static let defaultMaxWidth = 1_024
    static let defaultJPEGQuality = 0.72
    static let maxStoryboardBytes = 250_000
    static let maxRemoteBytes: Int64 = 80 * 1_024 * 1_024
    static let minStoryboardDurationSeconds: Double = 6
    static let maxFullClipDurationSeconds: Double = 120
    static let maxTranscriptionWindowSeconds: Double = 90
    static let defaultStoryboardTimeout: Duration = .seconds(6)
    static let hardStoryboardTimeout: Duration = .seconds(8)
    static let defaultTranscriptionTimeout: Duration = .seconds(12)
    static let hardTranscriptionTimeout: Duration = .seconds(12)
    private static let remoteProbeTimeout: TimeInterval = 2.0
    private static let tileGutter: CGFloat = 2
    private static let badgeFontSize: CGFloat = 12
    private static let audioSampleRate: Double = 16_000
    private static let maxPCMBytes = Int(maxTranscriptionWindowSeconds * audioSampleRate) * 2 + 65_536

    /// Reads direct source metadata for the main media element without playing, pausing, muting, or seeking it.
    static let probeDirectMediaScript = """
        (() => {
        const mediaStart = (m) => m.seekable && m.seekable.length ? m.seekable.start(0) : 0;
        const mediaEnd = (m) => Number.isFinite(m.duration) ? m.duration : (m.duration === Infinity && m.seekable && m.seekable.length ? m.seekable.end(m.seekable.length - 1) : 0);
        const found = [];
        const collect = (root) => {
        found.push(...root.querySelectorAll('video, audio'));
        for (const el of root.querySelectorAll('*')) {
        if (el.shadowRoot) collect(el.shadowRoot);
        if (el.tagName === 'IFRAME') { try { if (el.contentDocument) collect(el.contentDocument); } catch (_) {} }
        }
        };
        collect(document);
        if (!found.length) return null;
        const weight = (m) => { const r = m.getBoundingClientRect(); return (m.paused || m.ended ? 0 : 1e9) + (m.currentTime > 0 ? 1e8 : 0) + r.width * r.height + (mediaEnd(m) > 0 ? 1 : 0); };
        const sorted = found.map((m) => [m, weight(m)]).sort((a, b) => b[1] - a[1]).map((pair) => pair[0]);
        const media = sorted[0] && !sorted[0].paused && !sorted[0].muted ? sorted[0] : sorted.find((m) => m.textTracks && m.textTracks.length) || sorted[0];
        if (!media) return null;
        const rawSrc = media.currentSrc || media.getAttribute('src') || media.querySelector('source[src]')?.src || null;
        let src = null;
        if (rawSrc) {
        try { src = new URL(rawSrc, location.href).href; } catch (_) { src = null; }
        }
        const duration = Number.isFinite(media.duration) ? media.duration : null;
        const isLive = media.duration === Infinity;
        const hasAudioHint = media.tagName.toLowerCase() === 'audio'
        || Boolean(media.mozHasAudio)
        || (typeof media.webkitAudioDecodedByteCount === 'number' && media.webkitAudioDecodedByteCount > 0)
        || (media.audioTracks ? media.audioTracks.length > 0 : true);
        return {
        kind: media.tagName.toLowerCase(),
        src,
        currentTime: Number.isFinite(media.currentTime) ? media.currentTime : 0,
        duration,
        crossOrigin: media.crossOrigin || null,
        isLive,
        hasAudioHint,
        hasVideo: media.tagName.toLowerCase() === 'video',
        pageOrigin: location.origin && location.origin !== 'null' ? location.origin : null
        };
        })()
        """

    // MARK: - Actions - Direct Media Probe

    /// Checks whether `url` is safe to inspect directly via `AVURLAsset` without leaking credentials or local files.
    static func isAllowedDirectURL(
        _ url: URL,
        pageOrigin: String?,
        crossOrigin: String?,
        isPrivate: Bool,
        allowLocalFile: Bool = false
    ) -> Bool {
        guard !isPrivate else { return false }
        if crossOrigin?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "use-credentials" {
            return false
        }
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "file" {
            return allowLocalFile
        }
        guard scheme == "https" || scheme == "http" else { return false }
        guard url.user == nil, url.password == nil else { return false }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if url.pathExtension.lowercased() == "mpd" { return false }
        if isPrivateOrLoopbackHost(host) {
            return isSameOrigin(url, as: pageOrigin)
        }
        return true
    }

    static func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Computes evenly spaced sampling timestamps inside the requested window without seeking the live player.
    static func sampleTimestamps(
        aroundSeconds: Double,
        windowSeconds: Double,
        durationSeconds: Double?,
        frameCount: Int
    ) -> [Double] {
        let count = min(max(frameCount, 1), maxFrameCount)
        let safeAround = aroundSeconds.isFinite ? max(0, aroundSeconds) : 0
        guard let duration = durationSeconds, duration.isFinite, duration > 0 else {
            return [safeAround]
        }
        let clampedAround = min(safeAround, max(0, duration - 0.1))
        guard count > 1 else { return [clampedAround] }
        let window = windowSeconds.isFinite ? max(1, windowSeconds) : 60
        let rawStart: Double
        let rawEnd: Double
        if duration <= maxFullClipDurationSeconds && window >= duration {
            rawStart = 0
            rawEnd = duration
        } else {
            let span = min(window, duration)
            var start = clampedAround - span / 2
            var end = start + span
            if start < 0 {
                end = min(duration, end - start)
                start = 0
            }
            if end > duration {
                start = max(0, start - (end - duration))
                end = duration
            }
            rawStart = start
            rawEnd = end
        }
        let span = max(0, rawEnd - rawStart)
        let edgeInset = min(0.5, span * 0.04)
        let start = rawStart + edgeInset
        let end = max(start, rawEnd - edgeInset)
        guard end > start else { return [start] }
        return (0..<count).map { index in
            start + (end - start) * Double(index) / Double(count - 1)
        }
    }

    static func gridLayout(for frameCount: Int) -> (columns: Int, rows: Int) {
        switch min(max(frameCount, 1), maxFrameCount) {
        case 1: (1, 1)
        case 2: (2, 1)
        case 3: (3, 1)
        case 4: (2, 2)
        case 5...6: (3, 2)
        default: (3, 3)
        }
    }

    /// Probes a remote HTTP(S) URL with an ephemeral credential-free `Range` request to enforce the 80 MB cap.
    private static func verifyRemoteAsset(url: URL, pageOrigin: String?) async -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return url.isFileURL
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = remoteProbeTimeout
        configuration.timeoutIntervalForResource = remoteProbeTimeout + 1
        let delegate = ProbeRedirectDelegate(pageOrigin: pageOrigin)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        func checkResponse(_ response: URLResponse) -> Bool? {
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return false
            }
            if let finalURL = http.url,
                !isAllowedDirectURL(
                    finalURL, pageOrigin: pageOrigin, crossOrigin: nil, isPrivate: false, allowLocalFile: false)
            {
                return false
            }
            if let mime = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() {
                if mime.hasPrefix("text/") || mime.contains("json") || mime.contains("xml") {
                    return false
                }
            }
            if let total = totalLength(from: http) {
                return total > 0 && total <= maxRemoteBytes
            }
            return nil
        }

        var rangeRequest = URLRequest(url: url, timeoutInterval: remoteProbeTimeout)
        rangeRequest.httpMethod = "GET"
        rangeRequest.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        if let (bytes, response) = try? await session.bytes(for: rangeRequest) {
            bytes.task.cancel()
            if let decision = checkResponse(response) { return decision }
        }

        var headRequest = URLRequest(url: url, timeoutInterval: remoteProbeTimeout)
        headRequest.httpMethod = "HEAD"
        if let (_, response) = try? await session.data(for: headRequest),
            let decision = checkResponse(response)
        {
            return decision
        }
        // Fail closed when remote size cannot be verified within budget.
        return false
    }

    private static func totalLength(from response: HTTPURLResponse) -> Int64? {
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
            let slash = contentRange.lastIndex(of: "/")
        {
            let suffix = contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if let total = Int64(suffix) { return total }
        }
        if let length = response.value(forHTTPHeaderField: "Content-Length"),
            let total = Int64(length.trimmingCharacters(in: .whitespaces))
        {
            return total
        }
        return nil
    }

    private static func isSameOrigin(_ url: URL, as pageOrigin: String?) -> Bool {
        guard let pageOrigin, let originURL = URL(string: pageOrigin),
            let originScheme = originURL.scheme?.lowercased(),
            let originHost = originURL.host?.lowercased(),
            let targetScheme = url.scheme?.lowercased(),
            let targetHost = url.host?.lowercased()
        else { return false }
        let originPort = originURL.port ?? (originScheme == "https" ? 443 : 80)
        let targetPort = url.port ?? (targetScheme == "https" ? 443 : 80)
        return originScheme == targetScheme && originHost == targetHost && originPort == targetPort
    }

    private static func isPrivateOrLoopbackHost(_ host: String) -> Bool {
        let stripped = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if stripped == "localhost" || stripped.hasSuffix(".localhost") || stripped == "::1" || stripped == "0.0.0.0" {
            return true
        }
        let octets = stripped.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else {
            return stripped.hasPrefix("fe80:") || stripped.hasPrefix("fc") || stripped.hasPrefix("fd")
        }
        let (a, b) = (octets[0], octets[1])
        return a == 127 || a == 10 || a == 0 || (a == 169 && b == 254) || (a == 192 && b == 168)
            || (a == 172 && (16...31).contains(b))
    }

    // MARK: - Actions - Storyboard

    /// Generates a timestamped JPEG contact sheet from a direct media URL without touching any live DOM video.
    static func storyboard(
        from url: URL,
        pageOrigin: String? = nil,
        crossOrigin: String? = nil,
        isPrivate: Bool = false,
        allowLocalFile: Bool = false,
        request: StoryboardRequest = StoryboardRequest()
    ) async -> StoryboardResult? {
        guard
            isAllowedDirectURL(
                url, pageOrigin: pageOrigin, crossOrigin: crossOrigin, isPrivate: isPrivate,
                allowLocalFile: allowLocalFile)
        else { return nil }
        let clock = ContinuousClock()
        let started = clock.now
        return await withTimeout(request.timeout) {
            if !url.isFileURL, !(await verifyRemoteAsset(url: url, pageOrigin: pageOrigin)) {
                return nil
            }
            guard !Task.isCancelled else { return nil }
            let asset = AVURLAsset(url: url)
            let loadedDuration = (try? await asset.load(.duration))?.seconds
            let duration =
                loadedDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? request.durationSeconds
            let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            guard !tracks.isEmpty, !Task.isCancelled else { return nil }

            let timestamps = sampleTimestamps(
                aroundSeconds: request.aroundSeconds,
                windowSeconds: request.windowSeconds,
                durationSeconds: duration,
                frameCount: request.frameCount)
            guard !timestamps.isEmpty else { return nil }

            let (columns, _) = gridLayout(for: timestamps.count)
            let maxTileWidth = max(120, CGFloat(request.maxWidth) / CGFloat(columns))
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxTileWidth * 1.5, height: maxTileWidth * 1.5)
            // Use exact frame seeking on short clips so adjacent tiles never collapse to one keyframe.
            if let duration, duration > 30 {
                let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
            } else {
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
            }

            let generatorBox = GeneratorBox(generator)
            let tiles = await withTaskCancellationHandler(
                operation: {
                    var extracted: [(image: CGImage, timestamp: Double)] = []
                    extracted.reserveCapacity(timestamps.count)
                    for targetSeconds in timestamps {
                        guard !Task.isCancelled else { break }
                        let time = CMTime(seconds: targetSeconds, preferredTimescale: 600)
                        guard let pair = try? await generatorBox.generator.image(at: time) else { continue }
                        let actualSeconds = pair.actualTime.seconds
                        let badgeTime =
                            (actualSeconds.isFinite && actualSeconds >= 0) ? actualSeconds : targetSeconds
                        extracted.append((pair.image, badgeTime))
                    }
                    return extracted
                },
                onCancel: {
                    generatorBox.cancel()
                })
            guard !tiles.isEmpty, !Task.isCancelled else { return nil }
            let elapsedMs = milliseconds(since: started, clock: clock)
            return renderContactSheet(
                tiles: tiles,
                source: .directAsset,
                request: request,
                elapsedMs: elapsedMs)
        }
    }

    /// Fallback path for `blob:` / MSE streams: encodes a live captured frame as a compact single-tile JPEG.
    static func storyboardFromSingleFrame(
        _ frameData: Data,
        timestamp: Double?,
        request: StoryboardRequest = StoryboardRequest(),
        elapsedMs: Int = 0
    ) -> StoryboardResult? {
        guard !frameData.isEmpty,
            let source = CGImageSourceCreateWithData(frameData as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let badgeTime = timestamp.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0
        return renderContactSheet(
            tiles: [(image, badgeTime)],
            source: .liveFallback,
            request: request,
            elapsedMs: elapsedMs,
            drawBadge: timestamp != nil)
    }

    private static func renderContactSheet(
        tiles: [(image: CGImage, timestamp: Double)],
        source: StoryboardSource,
        request: StoryboardRequest,
        elapsedMs: Int,
        drawBadge: Bool = true
    ) -> StoryboardResult? {
        guard let first = tiles.first, first.image.width > 0, first.image.height > 0 else { return nil }
        let (columns, rows) = gridLayout(for: tiles.count)
        let gutter = tiles.count > 1 ? tileGutter : 0
        let aspect = max(0.35, min(3.0, CGFloat(first.image.height) / CGFloat(first.image.width)))
        let totalGutterX = gutter * CGFloat(max(0, columns - 1))
        let totalGutterY = gutter * CGFloat(max(0, rows - 1))
        let tileWidth = max(64, floor((CGFloat(request.maxWidth) - totalGutterX) / CGFloat(columns)))
        let tileHeight = max(48, floor(tileWidth * aspect))
        let sheetWidth = Int(tileWidth * CGFloat(columns) + totalGutterX)
        let sheetHeight = Int(tileHeight * CGFloat(rows) + totalGutterY)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: sheetWidth,
                height: sheetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight))
        context.interpolationQuality = .high

        for (index, tile) in tiles.enumerated() {
            let column = index % columns
            let row = index / columns
            let x = CGFloat(column) * (tileWidth + gutter)
            let y = CGFloat(sheetHeight) - CGFloat(row + 1) * tileHeight - CGFloat(row) * gutter
            let tileRect = CGRect(x: x, y: y, width: tileWidth, height: tileHeight)
            drawAspectFill(tile.image, in: tileRect, context: context)
            if drawBadge {
                drawTimestampBadge(formatTimestamp(tile.timestamp), in: tileRect, context: context)
            }
        }

        guard let sheetImage = context.makeImage(),
            let encoded = encodeCompactJPEG(
                sheetImage, initialQuality: request.jpegQuality, maxBytes: request.maxBytes)
        else { return nil }
        return StoryboardResult(
            jpegData: encoded.data,
            frameCount: tiles.count,
            timestamps: tiles.map(\.timestamp),
            source: source,
            width: encoded.width,
            height: encoded.height,
            elapsedMs: elapsedMs)
    }

    private static func drawAspectFill(_ image: CGImage, in target: CGRect, context: CGContext) {
        let sourceWidth = CGFloat(image.width)
        let sourceHeight = CGFloat(image.height)
        guard sourceWidth > 0, sourceHeight > 0 else { return }
        let scale = max(target.width / sourceWidth, target.height / sourceHeight)
        let drawWidth = sourceWidth * scale
        let drawHeight = sourceHeight * scale
        let drawRect = CGRect(
            x: target.midX - drawWidth / 2,
            y: target.midY - drawHeight / 2,
            width: drawWidth,
            height: drawHeight)
        context.saveGState()
        context.clip(to: target)
        context.draw(image, in: drawRect)
        context.restoreGState()
    }

    private static func drawTimestampBadge(_ label: String, in tileRect: CGRect, context: CGContext) {
        let fontSize = max(10, min(badgeFontSize, floor(tileRect.height * 0.065)))
        let font = CTFontCreateWithName("SFMono-Semibold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.96),
        ]
        let attributed = NSAttributedString(string: label, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let padX: CGFloat = 6
        let padY: CGFloat = 3
        let margin: CGFloat = 6
        let badgeRect = CGRect(
            x: tileRect.minX + margin,
            y: tileRect.minY + margin,
            width: ceil(textWidth) + padX * 2,
            height: ceil(ascent + descent) + padY * 2)
        let radius = min(4, badgeRect.height / 2)
        let path = CGPath(roundedRect: badgeRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.72))
        context.addPath(path)
        context.fillPath()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY + descent)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func encodeCompactJPEG(
        _ image: CGImage, initialQuality: Double, maxBytes: Int
    ) -> (data: Data, width: Int, height: Int)? {
        func encode(_ candidate: CGImage, quality: Double) -> Data? {
            let output = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    output, UTType.jpeg.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(
                destination, candidate,
                [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }

        let qualities = [initialQuality, 0.60, 0.50, 0.40, 0.32].filter { $0 <= initialQuality + 0.001 }
        var smallest: (data: Data, width: Int, height: Int)?
        for quality in qualities {
            if let data = encode(image, quality: quality) {
                smallest = (data, image.width, image.height)
                if data.count <= maxBytes { return smallest }
            }
        }
        // If high-frequency detail keeps the JPEG above budget, downscale once to 75%.
        let scaledWidth = max(256, Int(CGFloat(image.width) * 0.75))
        let scaledHeight = max(144, Int(CGFloat(image.height) * 0.75))
        if let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: scaledWidth, height: scaledHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: scaledWidth, height: scaledHeight))
            if let resized = context.makeImage(), let data = encode(resized, quality: 0.55) {
                return (data, resized.width, resized.height)
            }
        }
        return smallest
    }

    // MARK: - Actions - On-Device Speech Transcription

    /// Transcribes a bounded audio slice entirely on-device without prompting for permission or writing temp files.
    static func transcribeAudioOnDevice(
        from url: URL,
        pageOrigin: String? = nil,
        crossOrigin: String? = nil,
        isPrivate: Bool = false,
        allowLocalFile: Bool = false,
        request: TranscriptionRequest = TranscriptionRequest()
    ) async -> TranscriptionResult {
        let clock = ContinuousClock()
        let started = clock.now

        guard !isPrivate else {
            return .empty(.privateBlocked, elapsedMs: milliseconds(since: started, clock: clock))
        }
        guard
            isAllowedDirectURL(
                url, pageOrigin: pageOrigin, crossOrigin: crossOrigin, isPrivate: false,
                allowLocalFile: allowLocalFile)
        else { return .empty(.failed, elapsedMs: milliseconds(since: started, clock: clock)) }

        // Never pop a blocking permission prompt from a background agent tool.
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return .empty(.speechPermissionRequired, elapsedMs: milliseconds(since: started, clock: clock))
        }
        guard let initialRecognizer = speechRecognizer(for: request.language),
            initialRecognizer.supportsOnDeviceRecognition,
            initialRecognizer.isAvailable
        else {
            return .empty(
                .onDeviceUnavailable, language: request.language, elapsedMs: milliseconds(since: started, clock: clock)
            )
        }
        let resolvedLocale = initialRecognizer.locale.identifier

        let result = await withTimeout(request.timeout) {
            var localTempURL: URL?
            defer {
                if let localTempURL { try? FileManager.default.removeItem(at: localTempURL) }
            }
            var targetURL = url
            if !url.isFileURL {
                guard await verifyRemoteAsset(url: url, pageOrigin: pageOrigin) else {
                    return TranscriptionResult.empty(
                        .failed, language: resolvedLocale, elapsedMs: milliseconds(since: started, clock: clock))
                }
                // AVAssetReader handles local files reliably; remote assets fall back to a strictly bounded
                // ephemeral file deleted via defer before returning.
                if let downloaded = await downloadBoundedRemoteMedia(url: url, pageOrigin: pageOrigin) {
                    localTempURL = downloaded
                    targetURL = downloaded
                }
            }
            guard !Task.isCancelled else {
                return TranscriptionResult.empty(
                    .timedOut, language: resolvedLocale, elapsedMs: milliseconds(since: started, clock: clock))
            }
            let asset = AVURLAsset(url: targetURL)
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            guard let audioTrack = audioTracks.first else {
                return TranscriptionResult.empty(
                    .noAudioTrack, language: resolvedLocale, elapsedMs: milliseconds(since: started, clock: clock))
            }
            guard let recognizer = speechRecognizer(for: resolvedLocale),
                recognizer.supportsOnDeviceRecognition,
                recognizer.isAvailable
            else {
                return TranscriptionResult.empty(
                    .onDeviceUnavailable, language: resolvedLocale,
                    elapsedMs: milliseconds(since: started, clock: clock))
            }
            let assetDuration =
                ((try? await asset.load(.duration))?.seconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                ?? request.durationSeconds
            let slice = audioSliceRange(
                around: request.aroundSeconds, window: request.windowSeconds, duration: assetDuration)
            return await recognizeAudioSlice(
                asset: asset,
                track: audioTrack,
                slice: slice,
                recognizer: recognizer,
                request: request,
                started: started,
                clock: clock)
        }
        return result
            ?? .empty(.timedOut, language: resolvedLocale, elapsedMs: milliseconds(since: started, clock: clock))
    }

    private static func downloadBoundedRemoteMedia(url: URL, pageOrigin: String?) async -> URL? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 8
        let delegate = ProbeRedirectDelegate(pageOrigin: pageOrigin)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let request = URLRequest(url: url, timeoutInterval: 4)
        guard let (bytes, response) = try? await session.bytes(for: request),
            let http = response as? HTTPURLResponse,
            (200...299).contains(http.statusCode),
            let finalURL = http.url,
            isAllowedDirectURL(
                finalURL, pageOrigin: pageOrigin, crossOrigin: nil, isPrivate: false, allowLocalFile: false)
        else { return nil }
        if let length = totalLength(from: http), length > maxRemoteBytes { return nil }

        let ext = finalURL.pathExtension.isEmpty ? "mp4" : finalURL.pathExtension
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-media-\(UUID().uuidString).\(ext)")
        FileManager.default.createFile(
            atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        guard let handle = try? FileHandle(forWritingTo: tempURL) else {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
        var succeeded = false
        defer {
            try? handle.close()
            if !succeeded { try? FileManager.default.removeItem(at: tempURL) }
        }
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var totalWritten: Int64 = 0
        do {
            for try await byte in bytes {
                if Task.isCancelled { return nil }
                buffer.append(byte)
                totalWritten += 1
                if totalWritten > maxRemoteBytes { return nil }
                if buffer.count >= 65_536 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            succeeded = totalWritten > 0
            return succeeded ? tempURL : nil
        } catch {
            return nil
        }
    }

    private static func speechRecognizer(for requestedLanguage: String?) -> SFSpeechRecognizer? {
        if let requestedLanguage {
            if let exact = SFSpeechRecognizer(locale: Locale(identifier: requestedLanguage)),
                exact.supportsOnDeviceRecognition
            {
                return exact
            }
            let base = requestedLanguage.split(separator: "-").first.map(String.init)
            if let base, let matched = SFSpeechRecognizer(locale: Locale(identifier: base)),
                matched.supportsOnDeviceRecognition
            {
                return matched
            }
            return nil
        }
        return SFSpeechRecognizer()
    }

    private static func audioSliceRange(
        around: Double, window: Double, duration: Double?
    ) -> (startSeconds: Double, durationSeconds: Double) {
        let clampedWindow = min(max(window, 1), maxTranscriptionWindowSeconds)
        guard let duration, duration.isFinite, duration > 0 else {
            return (0, clampedWindow)
        }
        let span = min(clampedWindow, duration)
        let center = min(max(around, 0), duration)
        var start = center - span / 2
        if start < 0 { start = 0 }
        if start + span > duration { start = max(0, duration - span) }
        return (start, max(0.5, min(span, duration - start)))
    }

    /// Allows cancelling `AVAssetImageGenerator` cleanly across Swift 6 task-cancellation boundaries.
    private final class GeneratorBox: @unchecked Sendable {
        let generator: AVAssetImageGenerator

        init(_ generator: AVAssetImageGenerator) {
            self.generator = generator
        }

        func cancel() {
            generator.cancelAllCGImageGeneration()
        }
    }

    /// Sends `AVAssetReader` buffers and cancels cleanly across concurrency boundaries without writing temp files.
    private final class AudioStreamRelay: @unchecked Sendable {
        private struct TaskBox: @unchecked Sendable {
            let value: SFSpeechRecognitionTask
        }

        let reader: AVAssetReader
        let trackOutput: AVAssetReaderTrackOutput
        let request: SFSpeechAudioBufferRecognitionRequest
        private let task = Mutex<TaskBox?>(nil)

        init(
            reader: AVAssetReader,
            trackOutput: AVAssetReaderTrackOutput,
            request: SFSpeechAudioBufferRecognitionRequest
        ) {
            self.reader = reader
            self.trackOutput = trackOutput
            self.request = request
        }

        func setTask(_ recognitionTask: SFSpeechRecognitionTask) {
            let box = TaskBox(value: recognitionTask)
            task.withLock { $0 = box }
        }

        func cancelAll() {
            reader.cancelReading()
            request.endAudio()
            task.withLock { $0?.value.cancel() }
        }
    }

    private static func recognizeAudioSlice(
        asset: AVURLAsset,
        track: AVAssetTrack,
        slice: (startSeconds: Double, durationSeconds: Double),
        recognizer: SFSpeechRecognizer,
        request: TranscriptionRequest,
        started: ContinuousClock.Instant,
        clock: ContinuousClock
    ) async -> TranscriptionResult {
        func elapsed() -> Int { milliseconds(since: started, clock: clock) }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            return .empty(.failed, language: recognizer.locale.identifier, elapsedMs: elapsed())
        }
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: slice.startSeconds, preferredTimescale: 600),
            duration: CMTime(seconds: slice.durationSeconds, preferredTimescale: 600))
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            return .empty(.failed, language: recognizer.locale.identifier, elapsedMs: elapsed())
        }
        reader.add(trackOutput)
        guard reader.startReading() else {
            return .empty(.failed, language: recognizer.locale.identifier, elapsedMs: elapsed())
        }

        let recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        recognitionRequest.requiresOnDeviceRecognition = true
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.addsPunctuation = true

        guard
            let pcmFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: audioSampleRate, channels: 1, interleaved: false)
        else {
            reader.cancelReading()
            return .empty(.failed, language: recognizer.locale.identifier, elapsedMs: elapsed())
        }

        let relay = AudioStreamRelay(reader: reader, trackOutput: trackOutput, request: recognitionRequest)
        let latestSegments = Mutex<[WordSegment]>([])
        let finished = Mutex(false)

        let segments: [WordSegment] = await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { (continuation: CheckedContinuation<[WordSegment], Never>) in
                    func finishOnce(_ values: [WordSegment]) {
                        let shouldResume = finished.withLock { isDone in
                            if isDone { return false }
                            isDone = true
                            return true
                        }
                        if shouldResume { continuation.resume(returning: values) }
                    }

                    let task = recognizer.recognitionTask(with: relay.request) { result, error in
                        if let result {
                            let current = result.bestTranscription.segments.map {
                                WordSegment(text: $0.substring, timestamp: $0.timestamp, duration: $0.duration)
                            }
                            latestSegments.withLock { $0 = current }
                            if result.isFinal {
                                finishOnce(current)
                            }
                        } else if error != nil {
                            let kept = latestSegments.withLock { $0 }
                            finishOnce(kept)
                        }
                    }
                    relay.setTask(task)

                    var totalBytes = 0
                    while !Task.isCancelled, relay.reader.status == .reading,
                        let sampleBuffer = relay.trackOutput.copyNextSampleBuffer()
                    {
                        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
                        let byteLength = CMBlockBufferGetDataLength(blockBuffer)
                        guard byteLength > 0 else { continue }
                        if totalBytes + byteLength > maxPCMBytes { break }
                        let frameCount = AVAudioFrameCount(byteLength / MemoryLayout<Int16>.stride)
                        guard frameCount > 0,
                            let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount),
                            let destination = pcmBuffer.int16ChannelData?[0]
                        else { continue }
                        let copyStatus = CMBlockBufferCopyDataBytes(
                            blockBuffer, atOffset: 0, dataLength: byteLength, destination: destination)
                        guard copyStatus == kCMBlockBufferNoErr else { continue }
                        pcmBuffer.frameLength = frameCount
                        totalBytes += byteLength
                        relay.request.append(pcmBuffer)
                    }
                    relay.reader.cancelReading()
                    relay.request.endAudio()
                    if Task.isCancelled {
                        relay.cancelAll()
                        finishOnce(latestSegments.withLock { $0 })
                    }
                }
            },
            onCancel: {
                relay.cancelAll()
            })

        let rawCues = buildCues(from: segments, offsetSeconds: slice.startSeconds)
        guard !rawCues.isEmpty else {
            return .empty(
                Task.isCancelled ? .timedOut : .noTranscript,
                language: recognizer.locale.identifier,
                elapsedMs: elapsed())
        }
        let (boundedCues, isTruncated) = truncateCues(
            rawCues, around: request.aroundSeconds, maxChars: request.maxChars)
        return TranscriptionResult(
            status: .available,
            source: TranscriptionResult.onDeviceSource,
            language: recognizer.locale.identifier,
            cues: boundedCues,
            isTruncated: isTruncated,
            elapsedMs: elapsed())
    }

    static func buildCues(from segments: [WordSegment], offsetSeconds: Double) -> [PageTranscript.Cue] {
        guard !segments.isEmpty else { return [] }
        let safeOffset = offsetSeconds.isFinite ? max(0, offsetSeconds) : 0
        var cues: [PageTranscript.Cue] = []
        var runStart: Double?
        var lastEnd: Double = 0
        var runText = ""

        func flush() {
            let trimmed = runText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let start = runStart, !trimmed.isEmpty {
                cues.append(PageTranscript.Cue(at: start, text: trimmed))
            }
            runStart = nil
            runText = ""
        }

        for segment in segments {
            let word = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            let start = safeOffset + max(0, segment.timestamp)
            let end = start + max(0, segment.duration)
            if let currentStart = runStart {
                let gap = start - lastEnd
                if gap >= 1.5 || start - currentStart >= 12 || runText.count + 1 + word.count >= 240 {
                    flush()
                    runStart = start
                    runText = word
                } else {
                    runText += " " + word
                }
            } else {
                runStart = start
                runText = word
            }
            lastEnd = end
        }
        flush()
        return cues
    }

    /// Trims cues farthest from `around` until the combined text fits within `maxChars`.
    static func truncateCues(
        _ cues: [PageTranscript.Cue], around: Double, maxChars: Int
    ) -> (cues: [PageTranscript.Cue], isTruncated: Bool) {
        guard !cues.isEmpty else { return ([], false) }
        var kept = cues
        var size = kept.reduce(0) { $0 + $1.text.count + 1 }
        var isTruncated = false
        while kept.count > 1, size > maxChars {
            let firstDistance = abs(around - kept[0].at)
            let lastDistance = abs(kept[kept.count - 1].at - around)
            let removed = firstDistance > lastDistance ? kept.removeFirst() : kept.removeLast()
            size -= removed.text.count + 1
            isTruncated = true
        }
        if let only = kept.first, only.text.count > maxChars {
            kept[0] = PageTranscript.Cue(at: only.at, text: String(only.text.prefix(maxChars)))
            isTruncated = true
        }
        return (kept, isTruncated)
    }

    // MARK: - Actions - Concurrency

    private static func withTimeout<T: Sendable>(
        _ timeout: Duration,
        operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Int {
        let elapsed = start.duration(to: clock.now)
        let components = elapsed.components
        return Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }
}
