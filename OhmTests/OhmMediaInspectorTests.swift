import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import OhmPageProbe
import Speech
import XCTest

@testable import Ohm

final class OhmMediaInspectorTests: XCTestCase {
    // MARK: - Actions - Privacy & Bounds

    func testAllowedDirectURLPolicyEnforcesPrivacyAndOriginSafety() throws {
        let publicVideo = try XCTUnwrap(URL(string: "https://cdn.example.com/clip.mp4"))
        let localFile = URL(fileURLWithPath: "/tmp/sample.mp4")
        let blobURL = try XCTUnwrap(URL(string: "blob:https://x.com/1234"))
        let dashURL = try XCTUnwrap(URL(string: "https://cdn.example.com/stream.mpd"))
        let userInfoURL = try XCTUnwrap(URL(string: "https://user:pass@cdn.example.com/clip.mp4"))
        let loopbackURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8123/clip.mp4"))

        XCTAssertTrue(
            OhmMediaInspector.isAllowedDirectURL(
                publicVideo, pageOrigin: "https://example.com", crossOrigin: nil, isPrivate: false))
        XCTAssertFalse(
            OhmMediaInspector.isAllowedDirectURL(
                publicVideo, pageOrigin: "https://example.com", crossOrigin: nil, isPrivate: true))
        XCTAssertFalse(
            OhmMediaInspector.isAllowedDirectURL(
                publicVideo, pageOrigin: "https://example.com", crossOrigin: "use-credentials", isPrivate: false))
        XCTAssertFalse(
            OhmMediaInspector.isAllowedDirectURL(
                blobURL, pageOrigin: "https://x.com", crossOrigin: nil, isPrivate: false))
        XCTAssertFalse(
            OhmMediaInspector.isAllowedDirectURL(
                dashURL, pageOrigin: "https://example.com", crossOrigin: nil, isPrivate: false))
        XCTAssertFalse(
            OhmMediaInspector.isAllowedDirectURL(
                userInfoURL, pageOrigin: "https://example.com", crossOrigin: nil, isPrivate: false))
        XCTAssertFalse(
            OhmMediaInspector.isAllowedDirectURL(
                localFile, pageOrigin: "https://example.com", crossOrigin: nil, isPrivate: false, allowLocalFile: false)
        )
        XCTAssertTrue(
            OhmMediaInspector.isAllowedDirectURL(
                localFile, pageOrigin: nil, crossOrigin: nil, isPrivate: false, allowLocalFile: true))
        XCTAssertFalse(
            OhmMediaInspector.isAllowedDirectURL(
                loopbackURL, pageOrigin: "https://public.example", crossOrigin: nil, isPrivate: false))
        XCTAssertTrue(
            OhmMediaInspector.isAllowedDirectURL(
                loopbackURL, pageOrigin: "http://127.0.0.1:8123", crossOrigin: nil, isPrivate: false))
    }

    func testTimestampSamplingFormattingAndRequestClamping() {
        XCTAssertEqual(OhmMediaInspector.formatTimestamp(0), "0:00")
        XCTAssertEqual(OhmMediaInspector.formatTimestamp(65.9), "1:05")
        XCTAssertEqual(OhmMediaInspector.formatTimestamp(3_725), "1:02:05")

        let grid4 = OhmMediaInspector.gridLayout(for: 4)
        XCTAssertEqual(grid4.columns, 2)
        XCTAssertEqual(grid4.rows, 2)
        let grid6 = OhmMediaInspector.gridLayout(for: 6)
        XCTAssertEqual(grid6.columns, 3)
        XCTAssertEqual(grid6.rows, 2)
        let grid9 = OhmMediaInspector.gridLayout(for: 99)
        XCTAssertEqual(grid9.columns, 3)
        XCTAssertEqual(grid9.rows, 3)

        let shortClip = OhmMediaInspector.sampleTimestamps(
            aroundSeconds: 1, windowSeconds: 60, durationSeconds: 10, frameCount: 4)
        XCTAssertEqual(shortClip.count, 4)
        XCTAssertGreaterThan(shortClip[0], 0)
        XCTAssertLessThan(shortClip[3], 10)
        XCTAssertTrue(zip(shortClip, shortClip.dropFirst()).allSatisfy { $0 < $1 })

        let longClip = OhmMediaInspector.sampleTimestamps(
            aroundSeconds: 300, windowSeconds: 60, durationSeconds: 600, frameCount: 4)
        XCTAssertEqual(longClip.count, 4)
        XCTAssertGreaterThanOrEqual(longClip[0], 270)
        XCTAssertLessThanOrEqual(longClip[3], 330)

        let clampedStoryboard = OhmMediaInspector.StoryboardRequest(
            frameCount: 42, maxWidth: 4_096, maxBytes: 9_999_999, timeout: .seconds(60))
        XCTAssertEqual(clampedStoryboard.frameCount, 9)
        XCTAssertEqual(clampedStoryboard.maxWidth, 1_024)
        XCTAssertEqual(clampedStoryboard.maxBytes, 250_000)
        XCTAssertEqual(clampedStoryboard.timeout, .seconds(8))

        let clampedTranscription = OhmMediaInspector.TranscriptionRequest(
            windowSeconds: 500, maxChars: 99_999, timeout: .seconds(60))
        XCTAssertEqual(clampedTranscription.windowSeconds, 90)
        XCTAssertEqual(clampedTranscription.maxChars, 24_000)
        XCTAssertEqual(clampedTranscription.timeout, .seconds(12))
    }

    func testBuildCuesAndTruncationRespectOffsetAndMaxChars() {
        let segments = [
            OhmMediaInspector.WordSegment(text: "Hello", timestamp: 0.2, duration: 0.3),
            OhmMediaInspector.WordSegment(text: "world", timestamp: 0.6, duration: 0.4),
            OhmMediaInspector.WordSegment(text: "Later", timestamp: 4.0, duration: 0.4),
            OhmMediaInspector.WordSegment(text: "line", timestamp: 4.5, duration: 0.3),
        ]
        let cues = OhmMediaInspector.buildCues(from: segments, offsetSeconds: 10.0)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].at, 10.2, accuracy: 0.01)
        XCTAssertEqual(cues[0].text, "Hello world")
        XCTAssertEqual(cues[1].at, 14.0, accuracy: 0.01)
        XCTAssertEqual(cues[1].text, "Later line")

        let longCues = (0..<6).map { index in
            PageTranscript.Cue(at: Double(index * 10), text: String(repeating: "a", count: 100))
        }
        let truncated = OhmMediaInspector.truncateCues(longCues, around: 30, maxChars: 250)
        XCTAssertTrue(truncated.isTruncated)
        XCTAssertTrue(truncated.cues.contains { $0.at == 30 })
        XCTAssertLessThanOrEqual(truncated.cues.reduce(0) { $0 + $1.text.count + 1 }, 250)
    }

    // MARK: - Actions - Storyboard & Speech Integration

    func testStoryboardGeneratesDistinctFourTileContactSheetUnder250KB() async throws {
        guard let clipURL = try makeSyntheticClip(durationSeconds: 10) else {
            throw XCTSkip("ffmpeg is unavailable for synthetic video fixture generation.")
        }
        defer { try? FileManager.default.removeItem(at: clipURL) }

        let result = await OhmMediaInspector.storyboard(
            from: clipURL,
            allowLocalFile: true,
            request: OhmMediaInspector.StoryboardRequest(
                aroundSeconds: 5, windowSeconds: 10, durationSeconds: 10, frameCount: 4))
        let sheet = try XCTUnwrap(result)

        XCTAssertEqual(sheet.frameCount, 4)
        XCTAssertEqual(sheet.source, .directAsset)
        XCTAssertLessThanOrEqual(sheet.width, 1_024)
        XCTAssertLessThan(sheet.byteCount, 250_000)
        XCTAssertEqual(sheet.timestamps.count, 4)
        XCTAssertTrue(zip(sheet.timestamps, sheet.timestamps.dropFirst()).allSatisfy { $0 < $1 })

        let source = try XCTUnwrap(CGImageSourceCreateWithData(sheet.jpegData as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let centers = [
            CGPoint(x: image.width / 4, y: image.height / 4),
            CGPoint(x: (image.width * 3) / 4, y: image.height / 4),
            CGPoint(x: image.width / 4, y: (image.height * 3) / 4),
            CGPoint(x: (image.width * 3) / 4, y: (image.height * 3) / 4),
        ]
        let colors = centers.compactMap { sampleRGB(image, at: $0) }
        XCTAssertEqual(colors.count, 4)
        // Verify each tile reflects a distinct segment color (red, green #008000, blue, yellow).
        XCTAssertGreaterThan(colors[0].r, 150)
        XCTAssertGreaterThan(colors[0].r, colors[0].g)
        XCTAssertGreaterThan(colors[1].g, 100)
        XCTAssertGreaterThan(colors[1].g, colors[1].r)
        XCTAssertGreaterThan(colors[1].g, colors[1].b)
        XCTAssertGreaterThan(colors[2].b, 120)
        XCTAssertGreaterThan(colors[2].b, colors[2].r)
        XCTAssertGreaterThan(colors[2].b, colors[2].g)
        XCTAssertGreaterThan(colors[3].r, 150)
        XCTAssertGreaterThan(colors[3].g, 150)

        let fallback = OhmMediaInspector.storyboardFromSingleFrame(
            sheet.jpegData, timestamp: 4.0, request: OhmMediaInspector.StoryboardRequest(frameCount: 1))
        XCTAssertEqual(fallback?.source, .liveFallback)
        XCTAssertEqual(fallback?.frameCount, 1)
    }

    func testTranscriptionNeverPromptsWhenUnauthorized() async throws {
        guard SFSpeechRecognizer.authorizationStatus() != .authorized else {
            throw XCTSkip("Speech recognition is already authorized in this host environment.")
        }
        let dummyURL = URL(fileURLWithPath: "/tmp/nonexistent-audio.mp4")
        let result = await OhmMediaInspector.transcribeAudioOnDevice(
            from: dummyURL, allowLocalFile: true, request: OhmMediaInspector.TranscriptionRequest())
        XCTAssertEqual(result.status, .speechPermissionRequired)
        XCTAssertTrue(result.cues.isEmpty)
        XCTAssertLessThan(result.elapsedMs, 1_000)
    }

    // MARK: - Actions - Fixtures

    private func makeSyntheticClip(durationSeconds: Int) throws -> URL? {
        let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        guard FileManager.default.isExecutableFile(atPath: ffmpeg.path) else { return nil }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-storyboard-test-\(UUID().uuidString).mp4")
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = [
            "-y",
            "-f", "lavfi", "-i", "color=c=red:s=640x360:d=2.5",
            "-f", "lavfi", "-i", "color=c=green:s=640x360:d=2.5",
            "-f", "lavfi", "-i", "color=c=blue:s=640x360:d=2.5",
            "-f", "lavfi", "-i", "color=c=yellow:s=640x360:d=2.5",
            "-filter_complex", "[0:v][1:v][2:v][3:v]concat=n=4:v=1:a=0[v]",
            "-map", "[v]",
            "-t", "\(durationSeconds)",
            "-c:v", "libx264",
            "-pix_fmt", "yuv420p",
            "-movflags", "+faststart",
            outURL.path,
        ]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? outURL : nil
    }

    private func sampleRGB(_ image: CGImage, at point: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8)? {
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Draw full image translated so requested top-left pixel lands at (0, 0).
        let yFromBottom = CGFloat(image.height - 1) - point.y
        context.draw(
            image, in: CGRect(x: -point.x, y: -yFromBottom, width: CGFloat(image.width), height: CGFloat(image.height)))
        return (pixel[0], pixel[1], pixel[2])
    }
}
