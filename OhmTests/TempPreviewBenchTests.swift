import AVFoundation
import AppKit
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class TempPreviewBenchTests: XCTestCase {
    @MainActor
    private final class ProbeState {
        var savedAfter = false
        var changeAt: ContinuousClock.Instant?
        var changeLatencies: [Double] = []
    }

    func testMeasureAfterPreviews() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-178-previews-pages")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let videoURL = dir.appending(path: "silent.mp4")
        try Self.writeSilentVideo(to: videoURL)
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let urls = try Self.writePages(in: dir)

        let baselineWebKitPIDs = Self.currentWebKitPIDs()
        var tabIDs: [UUID] = []
        for url in urls {
            guard let id = app.browser.openNewTab(url: url, in: space.id, selecting: false) else {
                XCTFail("Failed to open tab")
                return
            }
            tabIDs.append(id)
        }
        var pages: [BrowserPage] = []
        for id in tabIDs {
            let tab = try XCTUnwrap(space.tabs.model(id))
            let page = try XCTUnwrap(app.pages.agentPage(for: tab, in: space))
            pages.append(page)
        }
        try await Task.sleep(for: .seconds(2.5))
        let ownedWebKitPIDs = Self.currentWebKitPIDs().subtracting(baselineWebKitPIDs)
        print("BENCH_INFO | ownedWebKitPIDs=\(ownedWebKitPIDs.count) tabs=\(pages.count)")

        let phaseSeconds = Double(ProcessInfo.processInfo.environment["BENCH_SECONDS"] ?? "60") ?? 60.0
        let shotsDir = "/tmp/ohm-178-shots/previews"
        try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)

        let r1 = await Self.measure(
            "looking", looking: true, activePages: pages, allPages: pages,
            ownedWebKitPIDs: ownedWebKitPIDs, phaseSeconds: phaseSeconds, shotsDir: shotsDir)
        print(r1)
        let r2 = await Self.measure(
            "not_looking", looking: false, activePages: pages, allPages: pages,
            ownedWebKitPIDs: ownedWebKitPIDs, phaseSeconds: phaseSeconds, shotsDir: shotsDir)
        print(r2)
        let r3 = await Self.measure(
            "still_pages", looking: true, activePages: Array(pages.prefix(4)), allPages: pages,
            ownedWebKitPIDs: ownedWebKitPIDs, phaseSeconds: phaseSeconds, shotsDir: shotsDir)
        print(r3)
        let summary = [r1, r2, r3].joined(separator: "\n")
        try? summary.write(toFile: "/tmp/ohm-178-previews-after.txt", atomically: true, encoding: .utf8)
    }

    private static func measure(
        _ label: String,
        looking: Bool,
        activePages: [BrowserPage],
        allPages: [BrowserPage],
        ownedWebKitPIDs: Set<Int32>,
        phaseSeconds: Double,
        shotsDir: String
    ) async -> String {
        await resetFlips(allPages)
        let coordinator = OhmPagePreviewCoordinator.shared
        coordinator.clearAllRemote()
        let startCaptures = coordinator.captureCount
        let startBytes = coordinator.emittedByteCount
        let state = ProbeState()

        if looking {
            let chatID = UUID()
            let sessionID = UUID()
            let entries = activePages.map {
                PreviewWatchEntry(surfaceID: $0.enginePage.id, pixelWidth: 512, pixelHeight: 308)
            }
            let pageMap = Dictionary(uniqueKeysWithValues: activePages.map { ($0.enginePage.id, $0) })
            let tickingID = activePages.last?.enginePage.id
            coordinator.updateRemoteChat(
                peerFingerprint: "bench-peer", sessionID: sessionID, chatID: chatID, entries: entries
            ) { surfaceID in
                guard let page = pageMap[surfaceID] else { return nil }
                return (
                    pageID: page.enginePage.id,
                    target: .init(
                        source: .browserPage(page), validate: { true },
                        emit: { event in
                            if event.surfaceID == tickingID {
                                if let t0 = state.changeAt {
                                    let dur = t0.duration(to: .now)
                                    let ms =
                                        Double(dur.components.seconds) * 1000
                                        + Double(dur.components.attoseconds) / 1e15
                                    state.changeLatencies.append(ms)
                                    state.changeAt = nil
                                }
                                if !state.savedAfter, label == "looking",
                                    let rep = NSBitmapImageRep(data: event.payload),
                                    let png = rep.representation(using: .png, properties: [:])
                                {
                                    try? png.write(to: URL(fileURLWithPath: "\(shotsDir)/card-after.png"))
                                    state.savedAfter = true
                                }
                            }
                            return true
                        })
                )
            }
            try? await Task.sleep(for: .milliseconds(800))
        }

        let webStart = webKitCPUTime(pids: ownedWebKitPIDs)
        let appStart = selfCPUTime()
        let wallStart = ContinuousClock.now
        let steadyStartCaptures = coordinator.captureCount
        let steadyStartBytes = coordinator.emittedByteCount

        if looking && label == "looking" {
            try? await Task.sleep(for: .seconds(min(2.0, phaseSeconds / 4)))
            if let ticking = activePages.last, let wv = ticking.webKitView {
                state.changeAt = .now
                _ = try? await wv.evaluateJavaScript("document.getElementById('tick').textContent = 'PROBE';")
                coordinator.markPageDirty(ticking.enginePage.id)
            }
            let remaining = (wallStart + .seconds(phaseSeconds)) - .now
            if remaining > .zero { try? await Task.sleep(for: remaining) }
        } else {
            try? await Task.sleep(for: .seconds(phaseSeconds))
        }

        let wall =
            Double((ContinuousClock.now - wallStart).components.seconds)
            + Double((ContinuousClock.now - wallStart).components.attoseconds) / 1e18
        let appCPU = (selfCPUTime() - appStart) / max(0.1, wall) * 100.0
        let webCPU = (webKitCPUTime(pids: ownedWebKitPIDs) - webStart) / max(0.1, wall) * 100.0
        let flips = await totalFlips(allPages)
        let steadyPics = coordinator.captureCount - steadyStartCaptures
        let steadyBytes = coordinator.emittedByteCount - steadyStartBytes
        let totalPics = coordinator.captureCount - startCaptures
        let totalBytes = coordinator.emittedByteCount - startBytes
        let avgLat =
            state.changeLatencies.isEmpty
            ? 0 : state.changeLatencies.reduce(0, +) / Double(state.changeLatencies.count)
        coordinator.clearAllRemote()
        let padded = label.padding(toLength: 11, withPad: " ", startingAt: 0)
        return "BENCH_AFTER  | \(padded) | wall=\(String(format: "%5.1f", wall))s"
            + " | appCPU=\(String(format: "%5.2f", appCPU))% | webCPU=\(String(format: "%5.2f", webCPU))%"
            + " | steadyPics=\(String(format: "%4d", steadyPics)) (tot \(totalPics))"
            + " | steadyBytes=\(String(format: "%7d", steadyBytes)) (tot \(totalBytes))"
            + " | flips=\(String(format: "%4d", flips)) | changeLat=\(String(format: "%5.1f", avgLat))ms"
    }

    private static func totalFlips(_ pages: [BrowserPage]) async -> Int {
        var sum = 0
        for p in pages {
            if let wv = p.webKitView, let n = try? await wv.evaluateJavaScript("window.__flips || 0") as? Int {
                sum += n
            }
        }
        return sum
    }

    private static func resetFlips(_ pages: [BrowserPage]) async {
        for p in pages { _ = try? await p.webKitView?.evaluateJavaScript("window.__flips = 0") }
    }

    private static func writePages(in dir: URL) throws -> [URL] {
        func htmlBody(title: String, extra: String, script: String = "") -> String {
            """
            <!doctype html><html><head><meta charset="utf-8"><style>
            body { margin:0; font-family:-apple-system,sans-serif; background:#fff; color:#111; padding:24px; }
            h1 { font-size:32px; margin:0 0 10px; }
            p { font-size:16px; line-height:1.45; }
            .badge { display:inline-block; padding:6px 12px; border-radius:8px; background:#0a58ca; color:#fff; font-weight:600; }
            .row { display:flex; gap:14px; margin-top:16px; }
            .card { flex:1; padding:12px; border:1px solid #d0d7de; border-radius:10px; background:#f6f8fa; }
            </style></head><body>
            <h1>\(title)</h1>
            <p>The quick brown fox jumps over the lazy dog. Crisp UI text 0123456789.</p>
            <div class="badge">Preview Card Benchmark</div>
            <div class="row"><div class="card">Status: <strong>Ready</strong></div><div class="card">Visibility: <span id="vis">?</span> · Flips: <span id="flips">0</span></div></div>
            \(extra)
            <script>
            window.__flips = 0;
            window.__tick = 0;
            document.getElementById('vis').textContent = document.visibilityState;
            document.addEventListener('visibilitychange', () => {
              window.__flips++;
              document.getElementById('vis').textContent = document.visibilityState;
              document.getElementById('flips').textContent = String(window.__flips);
            });
            \(script)
            </script></body></html>
            """
        }
        return try (0..<6).map { idx in
            let file = dir.appending(path: "page-\(idx).html")
            let content: String
            if idx == 4 {
                content = htmlBody(
                    title: "Video Page",
                    extra:
                        "<video id='v' src='silent.mp4' muted autoplay loop playsinline width='320' height='180' style='margin-top:12px;border-radius:8px'></video>"
                )
            } else if idx == 5 {
                content = htmlBody(
                    title: "Ticking Page",
                    extra:
                        "<div style='margin-top:12px;font-size:28px;font-weight:700;color:#2563eb' id='tick'>TICK 0</div>",
                    script: """
                        setInterval(() => {
                          window.__tick++;
                          document.getElementById('tick').textContent = 'TICK ' + window.__tick;
                        }, 1000);
                        """)
            } else {
                content = htmlBody(title: "Still Page \(idx + 1)", extra: "")
            }
            try content.write(to: file, atomically: true, encoding: .utf8)
            return file
        }
    }

    private static func selfCPUTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private static func currentWebKitPIDs() -> Set<Int32> {
        let pipe = Pipe()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-ax", "-o", "pid=,command="]
        proc.standardOutput = pipe
        try? proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var pids: Set<Int32> = []
        for line in text.split(separator: "\n") where line.contains("com.apple.WebKit") {
            if let first = line.split(whereSeparator: \.isWhitespace).first, let pid = Int32(first) {
                pids.insert(pid)
            }
        }
        return pids
    }

    private static func webKitCPUTime(pids: Set<Int32>) -> Double {
        guard !pids.isEmpty else { return 0 }
        let pipe = Pipe()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-p", pids.map(String.init).joined(separator: ","), "-o", "cputime="]
        proc.standardOutput = pipe
        try? proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return 0 }
        var total = 0.0
        for line in text.split(separator: "\n") {
            total += parseCPUTime(line.trimmingCharacters(in: .whitespaces))
        }
        return total
    }

    private static func parseCPUTime(_ s: String) -> Double {
        let cols = s.split(separator: ":")
        if cols.count == 2, let m = Double(cols[0]), let sec = Double(cols[1]) { return m * 60 + sec }
        if cols.count == 3, let h = Double(cols[0]), let m = Double(cols[1]), let sec = Double(cols[2]) {
            return h * 3600 + m * 60 + sec
        }
        return 0
    }

    private static func writeSilentVideo(to url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 180,
            ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let colors: [(UInt8, UInt8, UInt8)] = [(220, 40, 40), (40, 200, 40), (40, 80, 230)]
        for i in 0..<20 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            guard let buf = pb else { continue }
            CVPixelBufferLockBaseAddress(buf, [])
            let ptr = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(buf)
            let (r, g, b) = colors[(i / 7) % 3]
            for y in 0..<180 {
                for x in 0..<320 {
                    let o = y * bpr + x * 4
                    ptr[o] = b
                    ptr[o + 1] = g
                    ptr[o + 2] = r
                    ptr[o + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: Int64(i), timescale: 5))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
    }
}
