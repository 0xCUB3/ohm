import AppKit
import Network
import SwiftUI
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class OrbitAskVisualsTests: XCTestCase {
    // MARK: - Variables

    private var windows: [NSWindow] = []

    // MARK: - Actions - Reading a reply

    func testChartReadsSeriesOrFlatDataAndRefusesWhatItCannotPlot() throws {
        let several = try XCTUnwrap(
            OrbitAskChartSpec.parse(
                json: """
                    {"type":"line","title":"Memory","unit":"MB","series":[
                      {"name":"Empty","data":[{"x":"A","y":44},{"x":"B","y":420}]},
                      {"name":"Five tabs","data":[{"x":"A","y":190},{"x":"B","y":890}]}]}
                    """))
        XCTAssertEqual(several.series.map(\.name), ["Empty", "Five tabs"])
        XCTAssertEqual(several.series[0].points.map(\.y), [44, 420])

        let flat = try XCTUnwrap(
            OrbitAskChartSpec.parse(json: #"{"type":"scatter","data":[{"x":1,"y":12.5},{"x":2,"y":9.2}]}"#))
        XCTAssertEqual(flat.kind, .point)
        XCTAssertTrue(flat.usesNumericXAxis)

        XCTAssertNil(OrbitAskChartSpec.parse(json: "{ not valid json"))
        XCTAssertNil(OrbitAskChartSpec.parse(json: #"{"type":"bar","data":[]}"#))
    }

    func testFencesBecomeVisualsAndEverythingElseStaysMarkdown() {
        let segments = OrbitAskRichBlockParser.parse(
            """
            Before
            ```ohm-visual title="Release plan" height=320
            <div>Plan</div>
            ```
            ~~~~svg
            <svg>
            ~~~
            ```not-closing
            </svg>
            ~~~~
            ~~~markdown
            ```ohm-visual
            <div>An example, not a visual</div>
            ```
            ~~~
            ```swift
            let x = 1
            ```
            """)
        XCTAssertEqual(segments.count, 4)
        XCTAssertEqual(segments[0], .markdown("Before"))
        guard case .visual(let plan) = segments[1], case .visual(let drawing) = segments[2],
            case .markdown(let rest) = segments[3]
        else { return XCTFail("Expected two visuals between text, got \(segments)") }
        XCTAssertEqual(plan.kind, .html)
        XCTAssertEqual(plan.title, "Release plan")
        XCTAssertEqual(plan.promisedHeight, 320)
        XCTAssertTrue(plan.isComplete)
        XCTAssertEqual(drawing.kind, .svg)
        XCTAssertTrue(drawing.source.hasSuffix("```not-closing\n</svg>"))
        XCTAssertTrue(rest.contains("An example, not a visual"))
        XCTAssertTrue(rest.contains("let x = 1"))
    }

    func testAnOpenFenceIsAVisualOnItsWayAndNeverText() {
        for opening in ["`", "```", "```ohm-vis", "```ohm-visual title=\"Sal", "```mermaid"] {
            // Its opening line is no more text than its code is, and says too little yet to show.
            XCTAssertEqual(OrbitAskRichBlockParser.parse("Here it is\n" + opening), [.markdown("Here it is")])
        }
        XCTAssertEqual(
            OrbitAskRichBlockParser.parse("```swift\nlet x = 1\n```"), [.markdown("```swift\nlet x = 1\n```")])
        for opening in ["```ohm-visual\n<h2>Sales</h2><di", "~~~~ohm-chart\n{\"title\":\"Sales\",\"da", "```mermaid\n"]
        {
            let segments = OrbitAskRichBlockParser.parse("Here it is\n" + opening)
            guard segments.count == 2, case .visual(let block) = segments[1] else {
                XCTFail("Expected text and a visual, got \(segments)")
                continue
            }
            XCTAssertFalse(block.isComplete)
            if opening.contains("Sales") { XCTAssertEqual(block.title, "Sales") }
        }
    }

    func testAReplysTimesAreAboutTheVideoItLinksTo() throws {
        let link = try XCTUnwrap(URL(string: "https://youtu.be/abc123?t=25m1s"))
        let moment = try XCTUnwrap(OrbitAskVideoMoment(url: link))
        XCTAssertEqual(moment.seconds, 1501)
        let watching = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=abc123&list=xyz&t=3s"))
        let another = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=other"))
        XCTAssertNil(OrbitAskVideoMoment(url: another))
        XCTAssertEqual(
            OrbitAskVideoMoment.page(in: "See [the demo](\(watching.absoluteString)).", attached: nil)?.absoluteString,
            "https://www.youtube.com/watch?v=abc123&list=xyz")
        XCTAssertNil(OrbitAskVideoMoment.page(in: "At 9:30", attached: "https://example.com/schedule"))
    }

    // MARK: - Actions - The sandbox

    func testNoVisualReachesTheNetworkOnItsOwn() async throws {
        let server = try await Listener()
        let site = "http://127.0.0.1:\(server.port)"
        let page = document()
        for source in Self.reachingOut(to: site) {
            _ = try? await page.draw(drawing(source + "<p>Shown</p>"))
        }
        // A raw worker in WebKit's isolated client can bypass the page CSP.
        // Check the content rules independently of the program's API restrictions.
        let blocked = try await run(
            page,
            """
            const source = 'fetch("\(site)/raw").then(()=>postMessage(false),()=>postMessage(true))';
            const url = URL.createObjectURL(new Blob([source], {type:"text/javascript"}));
            const worker = new Worker(url);
            URL.revokeObjectURL(url);
            return await new Promise(resolve => {
              worker.onmessage = e => { worker.terminate(); resolve(e.data); };
              worker.onerror = () => resolve(false);
            });
            """)
        XCTAssertEqual(blocked as? Bool, true)
        // The same markup in a tab, where the file's own policy holds it.
        let tab = try await openedInTab(Self.reachingOut(to: site).joined() + "<p>Shown</p>")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(server.connections, 0)

        // The listener does hear a page that is allowed to call.
        tab.loadHTMLString("<link rel=preconnect href='\(site)'><img src='\(site)/x'>", baseURL: nil)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertGreaterThan(server.connections, 0)
    }

    func testScriptsHandlersAndNavigationAreGoneBeforeAVisualShows() async throws {
        let page = document()
        _ = try await page.draw(
            drawing(
                """
                <form name="querySelectorAll" id="attributes" onsubmit="x()"><input name="attributes"><input name="remove">
                <input type="password" name="secret"><button formaction="https://example.com">Go</button></form>
                <img name="body" src="https://example.com/a.png" onerror="document.title='ran'">
                <svg><a xlink:href="javascript:alert(1)"><text>x</text></a><script>document.title='ran'</script>
                <animate attributeName="href" values="javascript:alert(1)"/><use href="https://example.com/x.svg#a"/></svg>
                <a id="bad" href="javascript:alert(1)" ping="https://example.com">x</a><a href="file:///etc/passwd">y</a>
                <meta http-equiv="refresh" content="0;url=https://example.com"><base href="https://example.com">
                <iframe srcdoc="<script>parent.document.title='ran'</script>"></iframe><script>document.title='ran'</script>
                """))
        let left = try await run(
            page,
            """
            const root = document.getElementById("ohm-root");
            const banned = "script, meta, base, link, iframe, object, embed, form, input[type=password], animate";
            const unsafe = [...root.querySelectorAll("*")].flatMap((node) => [...node.attributes])
              .filter((each) => /^on|^ping$|action$/.test(each.name) || (/href|src/.test(each.name) && !/^#/.test(each.value)));
            return [root.querySelectorAll(banned).length, unsafe.map((each) => each.name).join(), document.title].join("|");
            """)
        XCTAssertEqual(left as? String, "0||")
        XCTAssertFalse(page.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(page.webView.configuration.websiteDataStore.isPersistent)

        page.webView.load(URLRequest(url: try XCTUnwrap(URL(string: "https://example.com"))))
        page.webView.reload()
        try await Task.sleep(for: .milliseconds(300))
        let shown = try await run(page, "return location.href + '|' + document.getElementById('bad').textContent")
        XCTAssertEqual(shown as? String, "about:blank|x")
    }

    func testWorkerCanDrawButHasNoHostAndCannotRequestAnything() async throws {
        let server = try await Listener()
        let page = document()
        var requests: [OrbitAskVisualRequest] = []
        page.onRequest = { requests.append($0) }
        let program = """
            <input type="range" name="gain" value="7"><button data-action="add">Add</button>
            <canvas width="200" height="40"></canvas><div data-output></div>
            <script type="text/ohm">
            state.count ??= 0;
            if (event.type === "click") state.count += values.gain;
            if (event.type === "start") {
              if (typeof fetch !== "undefined") fetch("http://127.0.0.1:\(server.port)/probe").catch(() => {});
              try { indexedDB.open("ask"); state.db = "open" } catch { state.db = "blocked" }
            }
            const ctx = canvas.getContext("2d");
            ctx.fillRect(0,0,10,10);
            return `<b>${[origin, typeof document, typeof webkit, typeof localStorage, state.db, state.count].join("|")}</b>
              <img src="https://example.com/" onerror="alert(1)"><iframe></iframe>`;
            </script>
            """
        _ = try await page.draw(drawing(program))
        let output = "return document.querySelector('[data-output]').textContent.trim()"
        let first = try await run(page, output)
        XCTAssertEqual(first as? String, "null|undefined|undefined|undefined|blocked|0")
        let unsafeCount = try await run(
            page, "return document.querySelectorAll('[data-output] :is([src],[onerror],iframe)').length")
        XCTAssertEqual(unsafeCount as? Int, 0)
        let center = try await run(
            page,
            "const b=document.querySelector('button').getBoundingClientRect(); return [b.x+b.width/2,b.y+b.height/2]")
        let point = try XCTUnwrap(center as? [Double])
        press(page.webView, at: CGPoint(x: point[0], y: point[1]))
        try await Task.sleep(for: .milliseconds(500))
        var restored = drawing(program)
        restored.state = await page.state()
        _ = try await page.draw(restored)
        let again = try await run(page, output)
        XCTAssertEqual(again as? String, "null|undefined|undefined|undefined|blocked|7")
        XCTAssertTrue(requests.isEmpty)
        // Confirm the saved file actually executes in its opaque iframe.
        let tab = try await openedInTab(
            """
            <div data-output></div><script type="text/ohm">
            import("http://127.0.0.1:\(server.port)/module.js").catch(() => {});
            if (origin === "null" && typeof fetch === "undefined" && typeof WebSocket === "undefined") return "Shown";
            </script>
            """)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(tab.isLoading)
        XCTAssertEqual(server.connections, 0)
    }

    func testAShaderDrawsWithItsInputsAndSaysWhatDoesNotCompile() async throws {
        let page = document()
        func shader(_ color: String) -> OrbitAskVisualDrawing {
            drawing(
                """
                <input type="range" name="glow" min="0" max="1" step="any" value="1">
                <script type="text/glsl" data-average>
                uniform float glow;
                void mainImage(out vec4 color, in vec2 at) { color = vec4(\(color)); }
                </script>
                """)
        }
        _ = try await page.draw(shader("0., 0., glow, 1."))
        // A window nobody sees gets no animation frames.
        _ = try await run(page, "requestAnimationFrame = (draw) => setTimeout(draw)")
        _ = try await page.draw(shader("glow, 0., random() * 0., 1."))
        let pixel = try await run(
            page,
            """
            const copy = new OffscreenCanvas(1, 1).getContext("2d");
            for (let tries = 0; tries < 50 && !copy.getImageData(0, 0, 1, 1).data[0]; tries += 1) {
              await new Promise((next) => setTimeout(next, 50));
              copy.drawImage(document.querySelector("canvas[data-shader]"), 0, 0);
            }
            return [...copy.getImageData(0, 0, 1, 1).data].join();
            """)
        XCTAssertEqual(pixel as? String, "255,0,0,255")
        do {
            _ = try await page.draw(shader("missing"))
            XCTFail("The shader should not compile")
        } catch OrbitAskVisualFailure.program(let reason) {
            XCTAssertTrue(reason.contains("0:3: 'missing'"), reason)
        }
    }

    func testLateMessagesFromThePreviousDrawingCannotChangeTheNextOne() async throws {
        let page = document()
        _ = try await page.draw(drawing("<p>First</p>"))
        _ = try await page.draw(drawing("<p>Second</p>"))
        var received = false
        page.onState = { _ in received = true }
        page.onRequest = { _ in received = true }
        _ = try await run(
            page,
            """
            webkit.messageHandlers.ohmVisual.postMessage({
              generation: 1, ask: "old", state: {fields: ["old"], open: [], shown: [], sorted: []}
            });
            return null;
            """)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(received)
    }

    func testRunawayProgramIsStoppedAndTheNextDrawingWorks() async throws {
        let page = document()
        do {
            _ = try await page.draw(drawing("<script type='text/ohm'>while(true){}</script>"))
            XCTFail("The worker should have timed out")
        } catch OrbitAskVisualFailure.program(let message) {
            XCTAssertEqual(message, "Drawing timed out")
        }
        _ = try await page.draw(drawing("<script type='text/ohm'>return '<p>Ready</p>'</script>"))
        let text = try await run(page, "return document.querySelector('p').textContent")
        XCTAssertEqual(text as? String, "Ready")
    }

    func testOnlyAPressByThePersonAsksForAnything() async throws {
        let page = document()
        var requests: [OrbitAskVisualRequest] = []
        page.onRequest = { requests.append($0) }
        _ = try await page.draw(
            drawing(
                """
                <style>button, a, .time { position: absolute; inset: 0 auto auto 0; width: 100px; height: 40px }
                a { top: 50px } .time { top: 100px }</style>
                <input name="pay" value="250" hidden><button data-ask="Redo with {pay}">Redo</button>
                <a href="https://example.com/a">Link</a><div style="height:150px"><div class="time">25:01</div></div>
                """, hasMoments: true))

        _ = try await run(
            page,
            """
            for (const node of document.querySelectorAll("button, a, .time")) {
              node.click();
              node.dispatchEvent(new MouseEvent("click", { bubbles: true }));
              node.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
            }
            return null;
            """)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(requests, [])

        for y in [20, 70, 120] { press(page.webView, at: CGPoint(x: 50, y: y)) }
        try await Task.sleep(for: .milliseconds(500))
        let link = try XCTUnwrap(URL(string: "https://example.com/a"))
        XCTAssertEqual(requests, [.ask("Redo with 250"), .open(link), .seek(1501)])
    }

    // MARK: - Actions - Drawing

    func testAVisualKeepsItsHeightAndLosesTheBoxItWasWrittenIn() async throws {
        let page = document(width: 320)
        let body = """
            <h1 style='font-size:40px'>Title</h1><div style='height:700px;overflow:auto'><div style='height:900px'></div></div>
            """
        let boxed = """
            <style>body { padding: 40px; background: #fff; min-height: 100vh }
            .card { border: 1px solid; padding: 30px; background: #fafafa }</style>
            <div class="card">\(body)</div>
            """
        let height = try await page.draw(drawing(boxed)).size.height
        let bare = try await page.draw(drawing(body)).size.height
        XCTAssertEqual(height, bare)
        // All of the inner scroller shows, since the chat is what scrolls.
        XCTAssertGreaterThan(height, 900)
        XCTAssertLessThan(height, 1_000)
    }

    func testFinishingAStreamingVisualKeepsItsPageAttached() async throws {
        let model = OrbitAskVisualModel()
        model.set(drawing("<p>Starting</p>"))
        model.moved(isNear: true, width: 400)
        try await wait { model.isLive }
        let page = try XCTUnwrap(model.page)
        show(page.webView)
        model.set(drawing("<p>Finished</p>"))
        XCTAssertTrue(model.isLive, "What shows of it stays until more is drawn.")
        XCTAssertTrue(page === model.page)
        XCTAssertNotNil(page.webView.window)
        var text: String?
        for _ in 0..<200 where text != "Finished" {
            try await Task.sleep(for: .milliseconds(50))
            text = try await run(page, "return document.body.innerText.trim()") as? String
        }
        XCTAssertEqual(text, "Finished")
        await model.putAway()
    }

    func testAVisualPutAwayComesBackAsThePersonLeftItAndPagesStayFew() async throws {
        let source = "<input type='range' name='a' min='0' max='100' value='10'><output data-value='a*2'></output>"
        let models = (0..<6).map { _ in OrbitAskVisualModel() }
        for (index, model) in models.enumerated() {
            model.set(drawing(source + "<i>\(index)</i>"))
            model.moved(isNear: true, width: 300)
            try await wait { model.isLive }
        }
        XCTAssertLessThanOrEqual(OrbitAskVisualPool.shared.liveCount, OrbitAskVisualPool.limit)
        let last = try XCTUnwrap(models.last)
        _ = try await run(
            try XCTUnwrap(last.page), "document.querySelector('input').value = 40; return null")
        await last.putAway()
        XCTAssertNil(last.page)

        let again = OrbitAskVisualModel()
        again.set(drawing(source + "<i>5</i>"))
        XCTAssertNotNil(again.height)
        again.moved(isNear: true, width: 300)
        try await wait { again.isLive }
        let value = try await run(try XCTUnwrap(again.page), "return document.querySelector('output').textContent")
        XCTAssertEqual(value as? String, "80")
        for model in models + [again] { await model.putAway() }
        XCTAssertEqual(OrbitAskVisualPool.shared.liveCount, 0)
    }

    // MARK: - Actions - Support

    private static func reachingOut(to site: String) -> [String] {
        [
            "<link rel='preconnect' href='\(site)'><link rel='dns-prefetch' href='\(site)'>",
            "<link rel='stylesheet' href='\(site)/a.css'><link rel='prefetch' href='\(site)/a'><link rel='icon' href='\(site)/i'>",
            "<img src='\(site)/a.png' srcset='\(site)/b.png 2x'><picture><source srcset='\(site)/c.png'><img></picture>",
            "<style>@import '\(site)/b.css'; @font-face { font-family: f; src: url(\(site)/f.woff) } p { font-family: f; background: url(\(site)/bg.png) }</style><p>x</p>",
            "<svg><image href='\(site)/i.png' width='9' height='9'/><use href='\(site)/u.svg#a'/><rect fill='url(\(site)/g.svg#g)'/></svg>",
            "<iframe src='\(site)/f'></iframe><object data='\(site)/o'></object><embed src='\(site)/e'>",
            "<video src='\(site)/v.mp4' poster='\(site)/p.png' autoplay></video><audio src='\(site)/a.mp3' autoplay></audio>",
            "<meta http-equiv='refresh' content='0;url=\(site)/r'><body background='\(site)/b.png'>",
            "<script src='\(site)/s.js'></script><script>fetch('\(site)/x'); new WebSocket('ws://127.0.0.1'); location='\(site)/l'</script>",
            "<img src=x onerror=\"location='\(site)/e'\"><form action='\(site)/f'><input autofocus onfocus=\"fetch('\(site)/o')\"></form>",
            "<a href='\(site)/link' ping='\(site)/ping'>A link nobody pressed</a>",
            "<figure data-map='{\"places\":[{\"name\":\"<img src=\(site)/m>\",\"lat\":1,\"lon\":1}]}'></figure>",
        ]
    }

    private func drawing(_ source: String, hasMoments: Bool = false) -> OrbitAskVisualDrawing {
        OrbitAskVisualDrawing(
            block: OrbitAskVisualBlock(kind: .html, source: source, isComplete: true),
            theme: OrbitAskVisualTheme(colorScheme: .light, environment: EnvironmentValues(), fontSize: 14),
            hasMoments: hasMoments)
    }

    private func document(width: CGFloat = 400) -> OrbitAskVisualDocument {
        let page = OrbitAskVisualDocument()
        show(page.webView, width: width)
        return page
    }

    private func show(_ view: NSView, width: CGFloat = 400) {
        let window = NSWindow(
            contentRect: CGRect(x: -3_000, y: 0, width: width, height: 400), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(x: 0, y: 0, width: width, height: 400)
        window.contentView = view
        window.orderFrontRegardless()
        windows.append(window)
    }

    private func openedInTab(_ source: String) async throws -> WKWebView {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).html")
        let visual = drawing(source)
        try OrbitAskVisualDocument.page(for: visual.block, light: visual.theme, dark: visual.theme).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = WKWebView(frame: .zero, configuration: configuration)
        show(tab)
        tab.loadFileURL(file, allowingReadAccessTo: file)
        try await wait { !tab.isLoading && tab.url != nil }
        var shown = false
        for _ in 0..<30 {
            if try await tab.find("Shown").matchFound {
                shown = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(shown)
        return tab
    }

    private func run(_ page: OrbitAskVisualDocument, _ script: String) async throws -> Any? {
        try await page.webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
    }

    /// A press as the window server would deliver it, `point` measured from the top left.
    private func press(_ view: NSView, at point: CGPoint) {
        guard let window = view.window else { return XCTFail("The visual is in no window") }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: CGPoint(x: point.x, y: view.bounds.height - point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)
            event.map(window.sendEvent)
        }
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition())
    }

    override func tearDown() async throws {
        for window in windows { window.close() }
        windows.removeAll()
    }
}

/// Counts whoever connects to a port of this Mac.
@MainActor
private final class Listener {
    private(set) var connections = 0
    private let listener: NWListener

    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            connection.cancel()
            Task { @MainActor in self?.connections += 1 }
        }
        listener.start(queue: .global())
        for _ in 0..<100 where port == 0 { try await Task.sleep(for: .milliseconds(20)) }
    }
}
