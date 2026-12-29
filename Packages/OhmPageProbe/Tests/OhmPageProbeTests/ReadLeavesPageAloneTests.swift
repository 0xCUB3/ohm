#if canImport(WebKit) && canImport(AppKit)
    import AppKit
    import Testing
    import WebKit

    @testable import OhmPageProbe

    /// A page someone is in the middle of using, and everything they could notice changing in it.
    @MainActor
    final class WatchedPage: NSObject, WKNavigationDelegate {
        // MARK: - Types

        /// What the person sees and has going on in the page.
        struct View: Equatable {
            let state: String
            let pixels: Data?
        }

        // MARK: - Static Variables

        /// Kept, since WebKit forgets a world, and the refs in it, once nothing holds it.
        private static let agentWorld = WKContentWorld.world(name: "Agent")
        /// Notes, among the page's own scripts, each event and DOM change since `__watch()`.
        private static let watcher = """
            window.__log = [];
            window.__watch = () => {
              __log.length = 0;
              for (const kind of ['scroll', 'focus', 'blur', 'focusin', 'focusout', 'selectionchange', 'pointerover', 'mouseover',
                'mousemove', 'pointerdown', 'click', 'keydown', 'input', 'change', 'toggle', 'play', 'pause', 'seeking', 'resize'])
                addEventListener(kind, (e) => __log.push(kind), true);
              for (const m of document.querySelectorAll('video, audio')) m.textTracks.addEventListener('change', () => __log.push('track'));
              new MutationObserver((all) => all.forEach((m) => __log.push('mutation:' + m.type)))
                .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
            };
            window.__view = () => {
              const field = document.activeElement, picked = getSelection();
              return JSON.stringify({
                scrolls: [[scrollX, scrollY], ...[...document.querySelectorAll('*')].filter((e) => e.scrollTop || e.scrollLeft).map((e) => [e.tagName, e.scrollTop, e.scrollLeft])],
                focus: [field?.tagName, field?.id, field?.selectionStart, field?.selectionEnd, field?.value],
                selection: [picked.anchorNode?.nodeName, picked.anchorOffset, picked.focusOffset, String(picked)],
                media: [...document.querySelectorAll('video, audio')].map((m) => [m.paused, m.currentTime, m.muted, [...m.textTracks].map((t) => t.mode)]),
                open: document.querySelectorAll('details[open]').length, items: document.querySelectorAll('*').length, address: location.href,
              });
            };
            """

        // MARK: - Variables

        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
        /// Off screen, but a window: WebKit loads no media for a page in none.
        private let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 900, height: 700), styleMask: .borderless,
            backing: .buffered,
            defer: false)
        private var loaded: CheckedContinuation<Void, Never>?

        // MARK: - Initializers

        /// Loads `html`, then does `using`, as the person did before they asked.
        init(html: String, using: String = "") async throws {
            super.init()
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(web)
            window.orderFrontRegardless()
            web.navigationDelegate = self
            web.configuration.userContentController.addUserScript(
                WKUserScript(source: Self.watcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            await withCheckedContinuation { continuation in
                loaded = continuation
                web.loadHTMLString(html, baseURL: URL(string: "https://watched.test/page"))
            }
            _ = try await page("\(using); await new Promise((r) => setTimeout(r, 250)); __watch(); return true")
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                loaded?.resume()
                loaded = nil
            }
        }

        // MARK: - Actions

        func page(_ body: String) async throws -> Any? {
            try await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
        }

        /// Runs `script` where agents' scripts run.
        func agent(_ script: String) async throws -> Any? {
            try await web.callAsyncJavaScript(
                "return await (\(script));", arguments: [:], in: nil, contentWorld: Self.agentWorld)
        }

        /// WebKit treats the offscreen fixture as hidden. Only the probe's isolated world sees it as active.
        func simulateVisiblePage() async throws {
            _ = try await agent("Object.defineProperty(document, 'hidden', { value: false }), true")
        }

        func capturePlace() async throws -> PagePlace? {
            let script = PagePlace.captureScript(at: URL(string: "https://watched.test/page")!)
            return try await PagePlace(captured: agent(script))
        }

        func view() async throws -> View {
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = true
            let image = try? await web.takeSnapshot(configuration: configuration)
            return View(state: try await page("return __view()") as? String ?? "", pixels: image?.tiffRepresentation)
        }

        func log() async throws -> [String] {
            try await page("await new Promise((r) => setTimeout(r, 120)); return __log") as? [String] ?? []
        }
    }

    /// Reading a page the person is looking at must leave it exactly as it was. Every read tool's script runs here on
    /// the kinds of page where one is likeliest to move something.
    @Suite("Reading leaves the page alone", .serialized, .timeLimit(.minutes(2)))
    @MainActor
    struct ReadLeavesPageAloneTests {
        // MARK: - Types

        struct Fixture: Sendable, CustomTestStringConvertible {
            let testDescription: String
            let html: String
            let using: String
            /// Words only a complete read finds.
            let holds: String
        }

        // MARK: - Static Variables

        nonisolated private static let words = String(
            repeating: "The quick brown fox jumps over the lazy dog. ", count: 6)

        nonisolated static let fixtures = [
            Fixture(
                testDescription: "a long article under a sticky header",
                html: """
                    <style>header { position: sticky; top: 0; height: 60px; background: teal; }</style><header><a href="/home">Home</a></header>
                    <main><h1>Tides</h1>\((1...160).map { "<h2>Part \($0)</h2><p>Paragraph \($0). \(words)</p>" }.joined())
                    <p>The very last line of the article.</p></main>
                    """,
                using: "scrollTo(0, 5000)", holds: "The very last line of the article."),
            Fixture(
                testDescription: "an endless feed that loads as it scrolls",
                html: """
                    <main id="feed"></main><div id="end" style="height:10px"></div><script>
                    let n = 0; const add = () => { for (let i = 0; i < 12; i++) feed.insertAdjacentHTML('beforeend', `<article><h2>Post ${++n}</h2><p>Something someone wrote, number ${n}.</p><button>Show more</button></article>`); };
                    add(); add(); new IntersectionObserver((e) => { if (e[0].isIntersecting && n < 400) add(); }).observe(end);
                    </script>
                    """,
                using: "scrollTo(0, 300)", holds: "number 24"),
            Fixture(
                testDescription: "a form being typed into",
                html: """
                    <main><h1>Apply</h1><form><label for="name">Name</label><input id="name"><label for="why">Why</label><textarea id="why" rows="4"></textarea>
                    <button>Send</button></form><div style="height:3000px"></div><p>Closing date Friday.</p></main>
                    <script>window.addEventListener('blur', () => document.title = 'left');</script>
                    """,
                using: "why.focus(); why.value = 'Because I have always'; why.setSelectionRange(8, 14)",
                holds: "Closing date Friday."),
            Fixture(
                testDescription: "text the person selected, with folded sections and an inner scroller",
                html: """
                    <main><h1>Manual</h1><p id="p">Hold the lever down until it clicks into place.</p><details><summary>More</summary><p>The folded warranty terms.</p></details><step-row><div aria-hidden="true">0:01</div><div>one</div><span>Words in a site's own element.</span></step-row>
                    <div id="log" style="height:120px;overflow:auto">\((1...80).map { "<p>Entry \($0)</p>" }.joined())</div></main>
                    """,
                using:
                    "const r = document.createRange(); r.setStart(p.firstChild, 5); r.setEnd(p.firstChild, 14); getSelection().addRange(r); log.scrollTop = 400",
                holds: "The folded warranty terms."),
            Fixture(
                testDescription: "a video with captions and a closed transcript panel",
                html: """
                    <main><h1>Talk</h1><video id="v" muted width="600" height="340"><track kind="captions" srclang="en" label="English"
                    src="data:text/vtt,WEBVTT%0A%0A00:01.000 --> 00:03.000%0AHello there%0A%0A00:25.000 --> 00:28.000%0A<b>Second</b> thought%0A"></video>
                    <button onclick="document.title='opened'">Show transcript</button>
                    <div style="height:2000px"></div><p>Recorded in Boston.</p></main><script>\(silentWAV)</script>
                    """,
                using:
                    "for (let i = 0; i < 100 && !(v.duration > 0); i++) await new Promise((r) => setTimeout(r, 50)); v.currentTime = 7; scrollTo(0, 40)",
                holds: "Recorded in Boston."),
            Fixture(
                testDescription: "an editor and a table under a fixed bar",
                html: """
                    <nav style="position:fixed;bottom:0;width:100%;height:50px;background:navy"></nav><main><div id="ed" contenteditable><p>Draft of a note</p></div>
                    <table><tr><th>City</th><th>Rain</th></tr>\((1...90).map { "<tr><td>City \($0)</td><td>\($0) mm</td></tr>" }.joined())</table></main>
                    """,
                using:
                    "ed.focus(); const r = document.createRange(); r.setStart(ed.querySelector('p').firstChild, 6); getSelection().removeAllRanges(); getSelection().addRange(r)",
                holds: "City 90: 90 mm"),
        ]

        /// Gives `v` forty seconds of silence, so the page has real media without a file or a network.
        nonisolated static let silentWAV = """
            { const rate = 8000, n = rate * 40, b = new DataView(new ArrayBuffer(44 + n)); const s = (o, t) => [...t].forEach((c, i) => b.setUint8(o + i, c.charCodeAt(0)));
              s(0, 'RIFF'); b.setUint32(4, 36 + n, true); s(8, 'WAVEfmt '); b.setUint32(16, 16, true); b.setUint16(20, 1, true); b.setUint16(22, 1, true);
              b.setUint32(24, rate, true); b.setUint32(28, rate, true); b.setUint16(32, 1, true); b.setUint16(34, 8, true); s(36, 'data'); b.setUint32(40, n, true);
              for (let i = 0; i < n; i++) b.setUint8(44 + i, 128); v.src = URL.createObjectURL(new Blob([b], { type: 'audio/wav' })); }
            """

        /// Every script a read tool runs in the page.
        nonisolated static let reads: [(name: String, script: String)] = [
            ("snapshot", ProbeScript.snapshotScript(generation: 1, interactiveOnly: true)),
            ("full snapshot", ProbeScript.snapshotScript(generation: 2, interactiveOnly: false, showHidden: true)),
            ("read", ProbeScript.readableContentScript()),
            (
                "read on",
                ProbeScript.readableContentScript(maxChars: 40_000, offset: 14_000, includesHidden: true, fromTop: true)
            ),
            ("transcript", PageMediaScript.transcriptScript(language: nil, offset: 0, maxChars: 20_000)),
            ("media length", PageMediaScript.longestDurationScript),
            ("media moment", PageMediaScript.momentScript(.init(around: 25))),
            ("main video", PagePart.mainVideoScript),
            ("reading position", PagePlace.captureScript(at: URL(string: "https://watched.test/page")!)),
        ]

        // MARK: - Tests

        @Test(
            "Scroll, focus, selection, media, DOM, events and pixels are untouched by every read", arguments: fixtures)
        func readsChangeNothing(_ fixture: Fixture) async throws {
            let page = try await WatchedPage(html: fixture.html, using: fixture.using)
            try await page.simulateVisiblePage()
            // A caret drawn or not between two pictures is not the read's doing.
            page.web.evaluateJavaScript(
                "document.documentElement.style.caretColor = 'transparent'", completionHandler: nil)
            _ = try await page.log()
            _ = try await page.page("__log.length = 0; return true")
            let before = try await page.view()
            for read in Self.reads {
                _ = try await page.agent(read.script)
                let after = try await page.view()
                #expect(after.state == before.state, "\(read.name) moved something")
                #expect(after.pixels == before.pixels, "\(read.name) changed what shows")
                #expect(try await page.log().isEmpty, "\(read.name) was noticed by the page")
            }

            // Leaving it alone is no use unless the reads still reach all of it.
            var text = ""
            var offset: Int? = 0
            while let from = offset {
                let part = try #require(
                    try await page.agent(ProbeScript.readableContentScript(offset: from, includesHidden: true))
                        as? [String: Any])
                text += (part["blocks"] as? [String] ?? []).joined(separator: "\n") + "\n"
                offset = part["nextOffset"] as? Int
            }
            #expect(text.contains(fixture.holds))
            #expect(!fixture.html.contains("step-row") || text.contains("Words in a site's own element."))
        }

        /// The control: the same watch does notice a page that moves, so its silence above means something.
        @Test("The watch notices a page that scrolls and a field that takes focus")
        func watchNoticesActions() async throws {
            let page = try await WatchedPage(html: Self.fixtures[2].html, using: Self.fixtures[2].using)
            let before = try await page.view()
            _ = try await page.agent(PageShowScript.script(for: .passage(start: "Closing date Friday", end: nil)))
            let after = try await page.view()
            #expect(after.state != before.state)
            #expect(after.pixels != before.pixels)
            #expect(try await page.log().contains("scroll"))
        }

        @Test("An action on an element already in view leaves the scroll where it is; one out of view is brought in")
        func actsWhereThePersonLooks() async throws {
            let page = try await WatchedPage(
                html: """
                    <style>header { position: fixed; top: 0; width: 100%; height: 80px; background: teal }</style><header></header>
                    <div style="height:1000px"></div><button id="near">Near</button><div style="height:3000px"></div><button id="far">Far</button><div style="height:900px"></div>
                    """,
                using: "scrollTo(0, 900)")
            _ = try await page.agent(ProbeScript.snapshotScript(generation: 1))
            _ = try await page.agent(ProbeScript.revealScript(ref: "e1"))
            _ = try await page.agent(ProbeScript.actOnRefScript(ref: "e1", action: .click))
            #expect(try await page.page("return scrollY") as? Double == 900)
            // Under the header the button is on screen but covered, so it is brought clear of it.
            _ = try await page.page("scrollTo(0, 980); return true")
            _ = try await page.agent(ProbeScript.actOnRefScript(ref: "e1", action: .click))
            #expect(try await page.page("return near.getBoundingClientRect().top") as? Double ?? 0 > 80)
            let shown = PageShowOutcome(decoding: try await page.agent(ProbeScript.revealScript(ref: "e2")))
            #expect(shown == .shown)
            let top = try await page.page("return far.getBoundingClientRect().top") as? Double ?? -1
            #expect(top > 80 && top < 700)
        }

        @Test("Parts of a page stay within the limit asked for and together hold all of it, even as the limit changes")
        func readsInParts() async throws {
            let words = (1...900).map { "w\($0)" }
            let page = try await WatchedPage(
                html:
                    "<main><h1>Long</h1><p>\(words[..<400].joined(separator: " "))</p><pre>\(words[400...].joined(separator: "\n"))</pre></main>"
            )
            var seen: Set<String> = []
            var offset: Int? = 0
            var limit = 1_000
            var parts = 0
            while let from = offset, parts < 40 {
                let raw = try await page.agent(ProbeScript.readableContentScript(maxChars: limit, offset: from))
                let part = try #require(raw as? [String: Any])
                let text = (part["blocks"] as? [String] ?? []).joined(separator: "\n")
                #expect(text.count <= limit + 1)
                seen.formUnion(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                offset = part["nextOffset"] as? Int
                limit = limit == 1_000 ? 1_700 : 1_000
                parts += 1
            }
            #expect(words.filter { !seen.contains($0) } == [])
        }

        @Test("Captions read with their times from the track's own file, and the track stays off")
        func transcript() async throws {
            let page = try await WatchedPage(html: Self.fixtures[4].html, using: Self.fixtures[4].using)
            let raw = try await page.agent(
                PageMediaScript.transcriptScript(language: "en-US", offset: 0, maxChars: 9_000))
            let transcript = try #require(PageTranscript(decoding: raw))
            #expect(transcript.cues == [.init(at: 1, text: "Hello there"), .init(at: 25, text: "Second thought")])
            #expect(transcript.duration == 40)
            #expect(transcript.nextOffset == nil)
            #expect(try await page.page("return v.textTracks[0].mode") as? String == "disabled")
        }

        @Test("A media moment holds what is said within its window, and says why when that is nothing")
        func mediaMoment() async throws {
            let page = try await WatchedPage(html: Self.fixtures[4].html, using: Self.fixtures[4].using)
            func moment(_ request: PageMediaMoment.Request) async throws -> PageMediaMoment {
                let raw = try await page.agent(PageMediaScript.momentScript(request))
                return try #require(PageMediaMoment(decoding: raw))
            }
            let here = try await moment(.init(language: "en-US"))
            #expect(here.around == 7, "Where the media is, unless another moment is named.")
            #expect(here.cues == [.init(at: 1, text: "Hello there"), .init(at: 25, text: "Second thought")])
            #expect(here.transcriptStatus == .available && here.language == "en" && !here.isTruncated)
            let video = try #require(here.media.first)
            #expect(video.kind == "video" && video.position == 7 && video.duration == 40)
            #expect(video.isPaused && video.isMuted && video.tracks.count == 1)

            #expect(try await moment(.init(around: 7, window: 10)).cues.map(\.at) == [1], "Still being said at 2.")
            #expect(try await moment(.init(around: 25, window: 1)).cues.map(\.at) == [25], "Ten seconds at least.")
            let quiet = try await moment(.init(around: 15, window: 10))
            #expect(quiet.cues.isEmpty && quiet.transcriptStatus == .nothingSaidHere)

            _ = try await page.page("v.querySelector('track').src = 'data:text/vtt,WEBVTT'; return true")
            #expect(try await moment(.init()).transcriptStatus == .unreadable)
            _ = try await page.page("v.outerHTML = '<audio></audio>'; return true")
            let sound = try await moment(.init())
            #expect(sound.transcriptStatus == .noCaptionTracks && sound.media.map(\.kind) == ["audio"])
            #expect(!sound.hasVideo)
            _ = try await page.page("document.querySelector('audio').remove(); return true")
            #expect(try await moment(.init()).transcriptStatus == .noMedia)
        }

        @Test("A moment with more said than fits keeps what is nearest to it")
        func longMediaMoment() async throws {
            let cues = (0..<300).map { second in
                "\(second / 60):\(second % 60).000 --> \(second / 60):\(second % 60).900\nWord\(second) \(String(repeating: "a", count: 90))"
            }
            let vtt = "WEBVTT\n\n" + cues.joined(separator: "\n\n")
            let source = Data(vtt.utf8).base64EncodedString()
            let page = try await WatchedPage(
                html:
                    "<main><video><track kind=captions srclang=en src='data:text/vtt;base64,\(source)'></video></main>")
            let raw = try await page.agent(
                PageMediaScript.momentScript(.init(around: 150, window: 600, maxChars: 600)))
            let moment = try #require(PageMediaMoment(decoding: raw))
            #expect(moment.isTruncated)
            #expect(moment.cues.reduce(0) { $0 + $1.text.count + 1 } <= 600)
            #expect(moment.cues.contains { $0.text.contains("Word150 ") })
            #expect(!moment.cues.contains { $0.text.contains("Word0 ") || $0.text.contains("Word299 ") })
        }

        @Test("The main video is found where it lies, in a frame too, and a hidden one or sound alone is not")
        func mainVideoPlace() async throws {
            func area(_ html: String, using: String = "") async throws -> CGRect? {
                let page = try await WatchedPage(html: html, using: using)
                return PagePart(answer: try await page.agent(PagePart.mainVideoScript) as? String)?.area
            }
            let style =
                "<style>* { margin: 0; border: 0 } video { display: block; width: 320px; height: 180px }</style>"
            let above = "\(style)<div style='height:100px'></div>"
            #expect(
                try await area("\(above)<video></video><div style='height:3000px'></div>", using: "scrollTo(0, 40)")
                    == CGRect(x: 0, y: 100, width: 320, height: 180))
            #expect(
                try await area(
                    "\(above)<iframe style='display:block;margin-left:50px;width:400px;height:300px' srcdoc=\"\(style)<video></video>\"></iframe>"
                ) == CGRect(x: 50, y: 100, width: 320, height: 180))
            #expect(try await area("\(above)<video style='visibility:hidden'></video>") == nil)
            #expect(try await area("<audio controls></audio>") == nil)
        }

        @Test("A reading position never includes editable, masked or form text")
        func capturePlace() async throws {
            let page = try await WatchedPage(
                html: "<main><p style='font-size:24px'>\(String(repeating: Self.words, count: 12))</p></main>")
            try await page.simulateVisiblePage()
            guard case .passage(let text, nil) = try await page.capturePlace() else {
                Issue.record("No reading passage")
                return
            }
            #expect(Self.words.contains(text))
            #expect(PagePlace(captured: String(repeating: "x", count: 401)) == nil)
            let other = PagePlace.captureScript(at: URL(string: "https://watched.test/elsewhere")!)
            #expect(try await PagePlace(captured: page.agent(other)) == nil)
            let words = String(repeating: Self.words, count: 10)
            for content in [
                "<div contenteditable><p>\(words)</p></div>", "<div role='textbox'><p>\(words)</p></div>",
                "<p style='-webkit-text-security:disc'>\(words)</p>", "<form><p>\(words)</p></form>",
                "<textarea style='width:100%;height:100vh'>\(words)</textarea>",
                "<input type=password style='width:100%;height:100vh' value='\(words)'>",
            ] {
                _ = try await page.page("document.body.innerHTML = `<main>\(content)</main>`; return true")
                #expect(try await page.capturePlace() == nil)
            }
        }

        @Test(
            "A moment seeks media long enough for it, one past the end does not, and a passage is found through markup")
        func showsPlaces() async throws {
            let page = try await WatchedPage(html: Self.fixtures[4].html, using: Self.fixtures[4].using)
            func show(_ place: PagePlace) async throws -> PageShowOutcome {
                PageShowOutcome(decoding: try await page.agent(PageShowScript.script(for: place)))
            }
            try await page.simulateVisiblePage()
            #expect(try await page.capturePlace() == .moment(seconds: 7))
            #expect(try await show(.moment(seconds: 25)) == .shown)
            #expect(try await page.page("return v.currentTime") as? Double == 25)
            #expect(try await show(.moment(seconds: 1501)) == .pastEnd)
            #expect(try await page.page("return v.currentTime") as? Double == 25)
            #expect(try await show(.passage(start: "recorded  in boston", end: nil)) == .shown)
            #expect(try await page.page("return scrollY") as? Double ?? 0 > 500)
            #expect(try await show(.passage(start: "Recorded in Paris last spring", end: nil)) == .notFound)
            // A quote is only ever compared with the page's words, whatever it holds.
            #expect(try await show(.passage(start: "'); document.title = 'ran'; ('", end: nil)) == .notFound)
            #expect(try await show(.anchor("\"]);document.title='ran';([\"")) == .notFound)
            #expect(try await page.page("return document.title") as? String != "ran")

            let silent = try await WatchedPage(html: "<main><p>No media here at all.</p></main>")
            #expect(
                PageShowOutcome(decoding: try await silent.agent(PageShowScript.script(for: .moment(seconds: 3))))
                    == .noMedia)
        }
    }
#endif
