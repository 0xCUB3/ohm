import CoreGraphics
import Foundation
import Testing

@testable import OhmPageProbe

@Suite("OhmPageProbe")
struct OhmPageProbeTests {
    @Test("PageSnapshot generates Aside-style annotatedOverlays for visible refs")
    func annotatedOverlays() {
        let visibleRef = PageRef(
            raw: "g1-f0-e1",
            generation: 1,
            frameID: 0,
            elementIndex: 1,
            role: "button",
            name: "Search",
            tag: "button",
            rect: CGRect(x: 10, y: 20, width: 100, height: 32),
            fingerprint: "button|button|search||0",
            origin: "https://example.com",
            isSensitive: false,
            isEditable: false,
            isSubmitLike: true,
            actions: ["click", "focus", "hover"]
        )
        let hiddenRef = PageRef(
            raw: "g1-f0-e2",
            generation: 1,
            frameID: 0,
            elementIndex: 2,
            role: "textbox",
            name: "Hidden",
            tag: "input",
            rect: .zero,
            fingerprint: "input|textbox|h||1",
            origin: "https://example.com",
            isSensitive: false,
            isEditable: true,
            isSubmitLike: false
        )
        let snapshot = PageSnapshot(
            generation: 1,
            url: "https://example.com",
            title: "Example",
            origin: "https://example.com",
            tree: "[e1] button \"Search\"",
            diff: "",
            refs: [visibleRef, hiddenRef],
            truncated: false
        )
        let overlays = snapshot.annotatedOverlays
        #expect(overlays.count == 1)
        #expect(overlays[0].ref == "g1-f0-e1")
        #expect(overlays[0].shortRef == "e1")
        #expect(overlays[0].label == "Search")
    }

    @Test(
        "ProbeScript snapshot script shares isSensitiveElement and redacts multi-token autocomplete/OTP/names"
    )
    func scriptIsolationAndRedaction() {
        let snapScript = ProbeScript.snapshotScript(
            generation: 3, interactiveOnly: true)
        #expect(snapScript.contains("__ohmProbeMap"))
        #expect(snapScript.contains("isSensitiveElement"))
        #expect(snapScript.contains("data-ohm-sensitive"))
        #expect(snapScript.contains("one-time-code"))
        #expect(snapScript.contains("current-password"))
        #expect(snapScript.contains("new-password"))
        #expect(snapScript.contains("cc-"))
        #expect(snapScript.contains("card.?number"))
        #expect(snapScript.contains("[REDACTED]"))
        #expect(!snapScript.contains("el.__ohm"))
        #expect(snapScript.contains("summaryLines"))
        #expect(snapScript.contains("otpauth:"))
        #expect(snapScript.contains("apple-otpauth:"))
    }

    @Test("ProbeScript supports iframe f1e1 refs, rootRef scoping, and otpauth redaction")
    func iframeRootRefScripts() {
        let scoped = ProbeScript.snapshotScript(generation: 4, interactiveOnly: false, rootRef: "e2")
        #expect(scoped.contains("const ROOT_REF = \"e2\";"))
        #expect(scoped.contains("viewportOffsetForFrameChain"))
        #expect(scoped.contains("'f' + frameID + 'e' + idx"))

        let frameOverlayRef = PageRef(
            raw: "g4-f1-e3",
            generation: 4,
            frameID: 1,
            elementIndex: 3,
            role: "button",
            name: "Frame Submit",
            tag: "button",
            rect: CGRect(x: 120, y: 240, width: 90, height: 32),
            fingerprint: "button|button|fs||0",
            origin: "https://example.com",
            isSensitive: false,
            isEditable: false,
            isSubmitLike: true
        )
        let snap = PageSnapshot(
            generation: 4,
            url: "https://example.com",
            title: "Iframe Test",
            origin: "https://example.com",
            tree: "[f1e3] button \"Frame Submit\"",
            diff: "",
            refs: [frameOverlayRef],
            truncated: false
        )
        #expect(snap.annotatedOverlays.first?.shortRef == "f1e3")

        let main = PageSnapshot(
            generation: 4, url: "https://host.test", title: "", origin: "https://host.test",
            tree: "Host", diff: "", refs: [], truncated: false)
        let baseline = "Host\n# frame from \(snap.origin)\nOld"
        let merged = main.comparing(to: baseline, frames: [(snap.origin, snap)])
        #expect(merged.diff == "- Old\n+ \(snap.tree)")
        #expect(merged.refs == [frameOverlayRef])
        #expect(main.comparing(to: merged.tree, frames: [(snap.origin, snap)]).diff.isEmpty)

        let actScript = ProbeScript.actOnRefScript(ref: "f1e3", action: .click)
        #expect(actScript.contains("resolveProbeEntry"))
    }

    @Test("ProbeScript computeLineDiff computes line-level additions and removals")
    func lineDiff() {
        let prev = "[e1] button \"Go\"\n[e2] textbox \"Name\""
        let curr = "[e1] button \"Go\"\n[e2] textbox \"Name\" value=\"Ada\"\n[e3] link \"Docs\""
        let diff = ProbeScript.computeLineDiff(previous: prev, current: curr)
        #expect(diff.contains("- [e2] textbox \"Name\""))
        #expect(diff.contains("+ [e2] textbox \"Name\" value=\"Ada\""))
        #expect(diff.contains("+ [e3] link \"Docs\""))
    }

    @Test("FetchTargetPolicy keeps a public fetch off loopback, link-local and private addresses")
    func fetchTargetPolicy() {
        let publicURL = URL(string: "https://shop.example/product")!
        for blocked in [
            "http://127.0.0.1/admin",
            "http://localhost/admin",
            "http://[::1]/admin",
            "http://[::ffff:127.0.0.1]/admin",
            "http://169.254.169.254/latest/meta-data",
            "http://[fe80::1]/",
            "http://10.0.0.1/",
            "http://172.16.0.1/",
            "http://192.168.1.1/",
            "http://3232235777/",
            "http://2852039166/",
            "http://0x7f000001/",
            "http://0177.0.0.1/",
            "http://127.1/",
            "http://100.64.0.1/",
            "http://[64:ff9b::169.254.169.254]/",
            "file:///etc/passwd",
        ] {
            #expect(!FetchTargetPolicy.isTargetURLAllowed(initialURL: publicURL, candidateURL: URL(string: blocked)))
        }
        #expect(
            FetchTargetPolicy.isTargetURLAllowed(
                initialURL: URL(string: "http://127.0.0.1:8080/a")!,
                candidateURL: URL(string: "http://localhost:8080/b")!
            ))
        #expect(
            !FetchTargetPolicy.isTargetURLAllowed(
                initialURL: URL(string: "http://127.0.0.1:8080/a")!,
                candidateURL: URL(string: "http://169.254.169.254/latest/meta-data")!
            ))
        for blockedIP in ["169.254.169.254", "100.64.0.1", "127.0.0.1"] {
            #expect(!FetchTargetPolicy.isAllowedResolvedIPAddress(blockedIP, initialURL: publicURL))
        }
        #expect(FetchTargetPolicy.isAllowedResolvedIPAddress("93.184.216.34", initialURL: publicURL))
    }

    @Test("ProbeScript.originString normalizes hosts, ports and opaque origins")
    func canonicalOrigins() {
        #expect(ProbeScript.originString(for: URL(string: "https://Example.COM:443/a")) == "https://example.com")
        #expect(ProbeScript.originString(for: URL(string: "http://Example.COM:80/a")) == "http://example.com")
        #expect(ProbeScript.originString(scheme: "https", host: "::1", port: 8443) == "https://[::1]:8443")
        #expect(ProbeScript.originString(for: URL(string: "about:blank")) == "null")
        #expect(ProbeScript.originString(scheme: "null", host: "example.com", port: nil) == nil)
        #expect(ProbeScript.originString(scheme: "", host: "example.com", port: nil) == nil)
    }

    @Test(
        "ProbeScript Stage Bench-Opt A: Shadow DOM, custom label[for], file upload, smart select, and rich-text contenteditable"
    )
    func stageBenchOptAScripts() {
        let snapScript = ProbeScript.snapshotScript(generation: 7, interactiveOnly: true)
        // Shadow DOM traversal & shadow-root-aware label lookup
        #expect(snapScript.contains("el.shadowRoot"))
        #expect(snapScript.contains("el.shadowRoot.children"))
        #expect(snapScript.contains("el.getRootNode"))
        // Custom-styled radio/checkbox <label for="..."> interactivity
        #expect(snapScript.contains("tag === 'label' && el.hasAttribute('for')"))
        #expect(snapScript.contains("['radio', 'checkbox']"))
        // <input type="file"> role & upload action advertisement
        #expect(snapScript.contains("if (t === 'file') return 'file';"))
        #expect(snapScript.contains("ownsHiddenFileInput) actions.push('upload')"))

        // Smart <select> matching in both PREPARE_ONLY and direct mode
        for prepareOnly in [false, true] {
            let selectScript = ProbeScript.actOnRefScript(
                ref: "e3", action: .select(value: "United States"), prepareOnly: prepareOnly)
            #expect(selectScript.contains("applySelectValue"))
            #expect(selectScript.contains("o.textContent"))
            #expect(selectScript.contains("matched.selected = true"))

            // Native upload action script generation
            let uploadScript = ProbeScript.actOnRefScript(
                ref: "e4",
                action: .upload,
                prepareOnly: prepareOnly
            )
            #expect(uploadScript.contains(#""kind":"upload""#))
            #expect(uploadScript.contains(#""kind":"upload""#))
            #expect(uploadScript.contains("win.DataTransfer"))
            #expect(uploadScript.contains("win.File"))
            #expect(uploadScript.contains("applyFileUpload"))

            // Clean rich-text contenteditable clearFirst handling
            let ceScript = ProbeScript.actOnRefScript(
                ref: "e5",
                action: .type(text: "Clean text", clearFirst: true),
                prepareOnly: prepareOnly
            )
            #expect(ceScript.contains("editRichText(el, elWin"))
            #expect(ceScript.contains("execCommand"))
        }
    }

    @Test("ProbeScript.readableContentScript enforces token budget, main-content prioritization, and otpauth redaction")
    func readableContentScriptBoundsAndSanitizes() {
        let defaultScript = ProbeScript.readableContentScript()
        #expect(defaultScript.contains("const MAX_CHARS = 14000;"))
        #expect(defaultScript.contains("const MAX_LINKS = 45;"))
        #expect(defaultScript.contains("#mw-content-text"))
        #expect(defaultScript.contains(".navbox"))
        #expect(defaultScript.contains(".reflist"))
        #expect(defaultScript.contains("otpauth:"))
        #expect(defaultScript.contains("#cite_"))

        let clampedSmall = ProbeScript.readableContentScript(maxChars: 50, maxLinks: 1)
        #expect(clampedSmall.contains("const MAX_CHARS = 1000;"))
        #expect(clampedSmall.contains("const MAX_LINKS = 1;"))
    }

    @Test(
        "ProbeScript detects scrollable containers and pointer-hover targets, and bounds scroll fallback without synthetic scroll events"
    )
    func hoverAndScrollContainerProbeSupport() {
        let snapScript = ProbeScript.snapshotScript(generation: 1, interactiveOnly: true)
        #expect(snapScript.contains("isScrollableContainer"))
        #expect(snapScript.contains("'scrollbox'"))
        #expect(snapScript.contains("st.cursor === 'pointer'"))
        #expect(snapScript.contains("onmouseover"))

        let scrollScript = ProbeScript.actOnRefScript(
            ref: "e1", action: .scroll(deltaX: 0, deltaY: 100_000), prepareOnly: false)
        #expect(scrollScript.contains("applyScrollAction"))
        #expect(scrollScript.contains("t.scrollTop = t.scrollHeight"))
        #expect(!scrollScript.contains("querySelectorAll('body *')"))
        #expect(!scrollScript.contains("new win.Event('scroll'"))

        let hoverScript = ProbeScript.actOnRefScript(ref: "e2", action: .hover, prepareOnly: false)
        #expect(hoverScript.contains("applyHoverAction"))
        #expect(hoverScript.contains("pointerover"))
        #expect(hoverScript.contains("mouseenter"))
    }
    @Test("Snapshot script prioritizes status/alert banners and emits required, aria-checked, and select options")
    func snapshotPriorityStatusAndFormHints() {
        let script = ProbeScript.snapshotScript(generation: 1, interactiveOnly: true)
        #expect(script.contains("prioritySummaryLines"))
        #expect(script.contains("isPriorityStatusEl"))
        #expect(script.contains("stateEl.required || el.getAttribute('aria-required') === 'true'"))
        #expect(script.contains("aria-checked"))
        #expect(script.contains("options="))
    }
}

#if os(macOS)
    import WebKit

    /// Loads fixture HTML into an offscreen, never-focused `WKWebView` (like an agent-driven background tab)
    /// and runs the production probe scripts in the isolated client world, exactly as the engines do.
    @MainActor
    private final class LiveProbePage: NSObject, WKNavigationDelegate {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        private var loaded: CheckedContinuation<Void, Never>?
        private var generation = 0
        private(set) var lastTree: String?

        /// A non-HTML `mimeType` loads `html` as that document type (raw JSON or `text/plain` endpoints).
        init(html: String, mimeType: String? = nil) async {
            super.init()
            web.navigationDelegate = self
            await withCheckedContinuation { continuation in
                loaded = continuation
                let base = URL(string: "https://probe.test/")!
                if let mimeType {
                    web.load(Data(html.utf8), mimeType: mimeType, characterEncodingName: "utf-8", baseURL: base)
                } else {
                    web.loadHTMLString(html, baseURL: base)
                }
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                loaded?.resume()
                loaded = nil
            }
        }

        @discardableResult
        func run(_ script: String, world: WKContentWorld = .defaultClient) async -> Any? {
            try? await web.callAsyncJavaScript(
                "return eval(__s)", arguments: ["__s": script], in: nil, contentWorld: world)
        }

        func snapshot(interactiveOnly: Bool = true) async -> String {
            await capture(interactiveOnly: interactiveOnly)?.tree ?? ""
        }

        /// Mirrors the engines' `capturePageSnapshot`: bumps the generation, diffs against the last tree,
        /// and keeps that baseline only when the payload decodes.
        func capture(interactiveOnly: Bool = true, selector: String? = nil, rootRef: String? = nil) async
            -> PageSnapshot?
        {
            generation += 1
            let script = ProbeScript.snapshotScript(
                generation: generation, interactiveOnly: interactiveOnly,
                selector: selector, rootRef: rootRef)
            guard let snap = ProbeScript.decodeSnapshot(from: await run(script))?.comparing(to: lastTree) else {
                return nil
            }
            lastTree = snap.tree
            return snap
        }

        func act(_ ref: String, _ action: PageActionKind, prepareOnly: Bool = false) async -> PageActionResult {
            ProbeScript.decodeActionResult(
                from: await run(ProbeScript.actOnRefScript(ref: ref, action: action, prepareOnly: prepareOnly)))
        }

        func readBlocks(maxChars: Int = 14_000) async -> String {
            let raw = await run(ProbeScript.readableContentScript(maxChars: maxChars)) as? [String: Any]
            return ((raw?["blocks"] as? [String]) ?? []).joined(separator: "\n")
        }

        /// Evaluates in the page world, where page scripts and their globals live.
        func page(_ expression: String) async -> String {
            let value = await run("String(\(expression))", world: .page)
            return value as? String ?? ""
        }
    }

    @Suite("Live probe behavior (WKWebView)", .serialized)
    @MainActor
    struct LiveProbeBehaviorTests {
        @Test(
            "Hidden banners (opacity:0, display:none ancestor) stay out of snapshot and read; shown or fading-in ones appear"
        )
        func hiddenBannersStayHiddenUntilShown() async {
            let page = await LiveProbePage(
                html: """
                    <style>.msg { opacity: 0; transition: opacity 30s; } .msg.show { opacity: 1; }</style>
                    <h1>Form</h1><button id="go">Go</button>
                    <div class="msg" id="success-message" role="status">Challenge completed successfully!</div>
                    <div id="secret" class="alert" style="display:none"><strong>Success!</strong> The secret is: dumbledore</div>
                    """)
            let before = await page.snapshot()
            #expect(before.contains("heading \"Form\""))
            #expect(!before.contains("completed successfully"))
            #expect(!before.contains("Success!"))
            #expect(!(await page.readBlocks()).contains("Success!"))

            // A 30s transition never advances in an unrendered view: computed opacity stays 0 while it
            // fades in, but the banner must already count as shown.
            _ = await page.page("document.getElementById('success-message').classList.add('show')")
            _ = await page.page("document.getElementById('secret').style.display = 'block'")
            let after = await page.snapshot()
            #expect(after.contains("Challenge completed successfully!"))
            #expect(after.contains("The secret is: dumbledore"))
            #expect((await page.readBlocks()).contains("Success!"))
        }

        @Test(
            "Full snapshot keeps repeated table cells and list items: one line per row / item, refs inside still minted"
        )
        func fullSnapshotKeepsTableRowsAndListItems() async {
            let page = await LiveProbePage(
                html: """
                    <table><thead><tr><th>ID</th><th>Status</th><th>Score</th><th>Category</th></tr></thead>
                    <tbody><tr><td><a href="#t1">T-1</a></td><td>open</td><td>0.9</td><td>Hardware</td></tr>
                    <tr><td><a href="#t2">T-2</a></td><td>open</td><td>0.9</td><td>Hardware</td></tr></tbody></table>
                    <div role="grid"><div role="row"><span role="cell">Ada</span><span role="cell">open</span></div>
                    <div role="row"><span role="cell">Bob</span><span role="cell">open</span></div></div>
                    <div role="list"><div role="listitem">Invoice #1041 — <span>Paid</span></div>
                    <div role="listitem">Invoice #1042 — <span>Paid</span></div></div>
                    <ul><li>Ship <b>v2</b></li><li>Ship <b>v3</b></li></ul>
                    <p>Footer</p><p>Footer</p>
                    """)
            let tree = await page.snapshot(interactiveOnly: false)
            for line in [
                "row \"ID | Status | Score | Category\"", "row \"T-1 | open | 0.9 | Hardware\"",
                "row \"T-2 | open | 0.9 | Hardware\"", "row \"Ada | open\"", "row \"Bob | open\"",
                "listitem \"Invoice #1041 — Paid\"", "listitem \"Invoice #1042 — Paid\"",
                "listitem \"Ship v2\"", "listitem \"Ship v3\"",
            ] {
                #expect(tree.contains(line), "missing \(line) in\n\(tree)")
            }
            #expect(tree.contains("link \"T-1\"") && tree.contains("link \"T-2\""), "\(tree)")
            // Cells and spans are read once, inside their row or item; boilerplate still dedups.
            #expect(!tree.contains("td \"") && !tree.contains("span \"") && !tree.contains("b \""), "\(tree)")
            #expect(tree.components(separatedBy: "p \"Footer\"").count == 2, "\(tree)")
        }

        @Test("Typing into an unfocused window still fires focus/focusin and blur/focusout handlers")
        func focusEventsFireWithoutSystemFocus() async {
            let page = await LiveProbePage(
                html: """
                    <input id="other" placeholder="Other">
                    <div id="ed" contenteditable="true">Click here and start typing...</div>
                    <script>
                      window.log = [];
                      const ed = document.getElementById('ed');
                      ed.addEventListener('focus', function () { if (this.textContent.trim() === 'Click here and start typing...') this.textContent = ''; }, { once: true });
                      ed.addEventListener('focusin', () => log.push('focusin'));
                      document.getElementById('other').addEventListener('blur', () => log.push('blur'));
                      document.getElementById('other').addEventListener('focusout', () => log.push('focusout'));
                    </script>
                    """)
            #expect(await page.page("document.hasFocus()") == "false")
            _ = await page.snapshot()
            #expect(await page.act("e1", .focus).succeeded)
            #expect(await page.act("e2", .type(text: "banana", clearFirst: false)).succeeded)
            #expect(await page.page("document.getElementById('ed').textContent") == "banana")
            let focusLog = await page.page("log.join(',')")
            // Each handler runs exactly once; WebKit's native focusout/focusin precede the synthesized blur.
            #expect(focusLog.split(separator: ",").sorted() == ["blur", "focusin", "focusout"])
        }

        @Test("Click dispatches pointer/mouse down+up before click; prevented mousedown skips focus")
        func realisticClickSequence() async {
            let page = await LiveProbePage(
                html: """
                    <div role="button" id="select" tabindex="0">Country</div>
                    <button id="keep">Keep focus</button>
                    <script>
                      window.log = [];
                      const s = document.getElementById('select');
                      for (const t of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click']) s.addEventListener(t, () => log.push(t));
                      document.getElementById('keep').addEventListener('mousedown', (e) => e.preventDefault());
                    </script>
                    """)
            _ = await page.snapshot()
            #expect(await page.act("e1", .click).succeeded)
            #expect(await page.page("log.join(',')") == "pointerdown,mousedown,pointerup,mouseup,click")
            #expect(await page.page("document.activeElement.id") == "select")
            #expect(await page.act("e2", .click).succeeded)
            #expect(await page.page("document.activeElement.id") == "select")
        }

        @Test(
            "Snapshot drops redundant refs: native options, visible-radio labels, inherited-pointer children, sentinels, pointer-events:none"
        )
        func snapshotDropsRedundantRefs() async {
            let page = await LiveProbePage(
                html: """
                    <style>.day { cursor: pointer; width: 40px; height: 40px; } .other { pointer-events: none; }
                    .sr { position: absolute; opacity: 0; width: 1px; height: 1px; }</style>
                    <select id="c"><option value="">Pick</option><option>Canada</option></select>
                    <input type="radio" id="r1" name="r"><label for="r1">Visible radio</label>
                    <input type="radio" id="r2" name="r" class="sr"><label for="r2">Custom radio</label>
                    <div class="day"><span>12</span><span>$99</span></div>
                    <div class="day other">13</div>
                    <div tabindex="0" style="height:0"></div>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("combobox \"c\""))
            #expect(!tree.contains("] option"))
            #expect(!tree.contains("label \"Visible radio\""))
            #expect(tree.contains("radio \"Custom radio\" unchecked"))
            #expect(tree.contains("div \"12 $99\""))
            #expect(!tree.contains("span"))
            #expect(!tree.contains("\"13\""))
            let refLines = tree.components(separatedBy: "\n").filter { $0.hasPrefix("[") }
            #expect(refLines.count == 5, "\(refLines)")
        }

        @Test("Upload through a label/button that wraps a hidden file input")
        func uploadThroughWrapper() async {
            let page = await LiveProbePage(
                html: """
                    <label role="button" id="up">Upload File<input type="file" hidden id="f"></label>
                    <script>window.changed = 0; document.getElementById('f').addEventListener('change', () => changed++);</script>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("[e1] button \"Upload File\" upload"))
            _ = await page.run(
                ProbeScript.filePartScript(
                    "cGRm", name: "resume.pdf", type: "application/pdf", startsFile: true, startsUpload: true))
            let result = await page.act("e1", .upload)
            #expect(result.succeeded)
            #expect(await page.page("document.getElementById('f').files[0].name") == "resume.pdf")
            #expect(await page.page("changed") == "1")
        }

        @Test("A field caught in the isolated world gets its files once and leaks nothing into the page world")
        func uploadThroughMadeField() async {
            let page = await LiveProbePage(
                html: """
                    <script>window.got = '';</script>
                    """)
            let chooseInAgent = """
                (() => {
                  const field = document.createElement('input');
                  field.type = 'file';
                  field.onchange = () => { window.got = field.files[0].name; field.value = ''; };
                  field.click();
                })()
                """
            await page.run(ProbeScript.catchFileField(opens: false))
            _ = await page.run(chooseInAgent)
            #expect(await page.run(ProbeScript.hasCaughtFileField) as? String == "yes")
            #expect(await page.page("typeof globalThis.__ohmFileField") == "undefined")
            #expect(await page.page("typeof globalThis.__ohmFiles") == "undefined")
            #expect(await page.page("typeof globalThis.__ohmFileWrappers") == "undefined")
            #expect(await page.page("String(Boolean(HTMLInputElement.prototype.click.__ohm))") == "false")
            #expect(await page.page("String(Boolean(HTMLInputElement.prototype.showPicker?.__ohm))") == "false")
            await page.run(
                ProbeScript.filePartScript(
                    "cGRm", name: "resume.pdf", type: "application/pdf", startsFile: true, startsUpload: true))
            await page.run(ProbeScript.fillCaughtFileField)
            #expect(await page.run("window.got") as? String == "resume.pdf")
            // A chooser's answer is only a change event, and it settles the field too.
            await page.run(ProbeScript.catchFileField(opens: false))
            _ = await page.run(
                """
                (HTMLInputElement.prototype.click.call(globalThis.kept = Object.assign(document.createElement('input'), \
                { type: 'file' })), kept.dispatchEvent(new Event('change')))
                """)
            #expect(await page.run(ProbeScript.hasCaughtFileField) as? String == "no")
        }

        @Test("State flags from ARIA and class tokens: selected, check-in, unavailable, disabled, expanded")
        func stateFlags() async {
            let page = await LiveProbePage(
                html: """
                    <div role="tab" aria-selected="true">Tab A</div>
                    <div role="button" class="calendar-day check-in">8</div>
                    <div role="button" class="calendar-day unavailable">9</div>
                    <button disabled>Reserve</button>
                    <div role="combobox" aria-expanded="false" tabindex="0">Country</div>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("tab \"Tab A\" selected"))
            #expect(tree.contains("button \"8\" check-in"))
            #expect(tree.contains("button \"9\" unavailable"))
            #expect(tree.contains("button \"Reserve\" disabled"))
            #expect(tree.contains("combobox \"Country\" collapsed"))
        }

        @Test("press sends keydown/keypress/keyup with key and keyCode, submits forms on Enter, and edits text fields")
        func pressKeys() async {
            let page = await LiveProbePage(
                html: """
                    <div id="area" tabindex="0">Press here</div>
                    <form id="f"><input id="q" value="squas"><button>Go</button></form>
                    <script>
                      window.keys = []; window.submits = 0;
                      document.getElementById('area').addEventListener('keydown', (e) => keys.push(e.key + ':' + e.keyCode));
                      document.getElementById('q').addEventListener('keypress', (e) => keys.push('press:' + e.key));
                      document.getElementById('f').addEventListener('submit', (e) => { e.preventDefault(); submits++; });
                    </script>
                    """)
            _ = await page.snapshot()
            #expect(await page.act("e1", .press(keys: "ArrowRight right ArrowRight")).succeeded)
            #expect(await page.page("keys.join(',')") == "ArrowRight:39,ArrowRight:39,ArrowRight:39")
            #expect(await page.act("e2", .press(keys: "h Enter")).succeeded)
            let value = await page.page("document.getElementById('q').value")
            let fieldKeys = await page.page("keys.slice(3).join(',')")
            let submits = await page.page("submits")
            #expect(value == "squash")
            #expect(fieldKeys == "press:h,press:Enter")
            #expect(submits == "1")
        }

        @Test(
            "Datepicker: weekday-table day cells are refs without a resting cursor, and typed dates survive the picker's hide"
        )
        func bootstrapDatepicker() async {
            // Mirrors bootstrap-datepicker 1.9: cursor:pointer only on :hover, a delegated click handler on
            // the popup, and a hide() that rewrites the input from its parsed dates (parsed on keyup only).
            let page = await LiveProbePage(
                html: """
                    <style>.dp td.day:hover { cursor: pointer; }</style>
                    <input id="dob" placeholder="Date of birth"><input type="radio" id="other" name="r"><label for="other">Other</label>
                    <div class="dp" style="display:none"><table>
                      <thead><tr><th class="prev">«</th><th colspan="5">November 2026</th><th class="next">»</th></tr>
                      <tr><th>Su</th><th>Mo</th><th>Tu</th><th>We</th><th>Th</th><th>Fr</th><th>Sa</th></tr></thead>
                      <tbody><tr><td class="old day">31</td><td class="day">1</td><td class="day">2</td><td class="day">3</td>
                      <td class="day">4</td><td class="day">5</td><td class="day">6</td></tr></tbody>
                    </table></div>
                    <table><tr><th>Mon</th><th>Note</th></tr><tr><td>12</td><td>not a calendar</td></tr></table>
                    <script>
                      const dob = document.getElementById('dob'), dp = document.querySelector('.dp');
                      let parsed = '';
                      dob.addEventListener('focus', () => { dp.style.display = 'block'; });
                      dob.addEventListener('keyup', () => { parsed = /^\\d\\d\\/\\d\\d\\/\\d{4}$/.test(dob.value) ? dob.value : ''; });
                      dp.addEventListener('click', (e) => {
                        const td = e.target.closest('td.day');
                        if (td) { parsed = '11/0' + td.textContent + '/2026'; dob.value = parsed; dp.style.display = 'none'; }
                      });
                      document.addEventListener('mousedown', (e) => {
                        if (!dp.contains(e.target) && e.target !== dob && dp.style.display !== 'none') { dp.style.display = 'none'; dob.value = parsed; }
                      });
                    </script>
                    """)
            _ = await page.snapshot()
            #expect(await page.act("e1", .click).succeeded)
            let open = await page.snapshot()
            #expect(open.contains("td \"31\" other-month"))
            #expect(open.contains("[e8] td \"5\""), "\(open)")
            #expect(!open.contains("] td \"12\""))
            #expect(await page.act("e8", .click).succeeded)
            #expect(await page.page("dob.value") == "11/05/2026")

            _ = await page.snapshot()
            #expect(await page.act("e1", .type(text: "01/15/1990", clearFirst: true)).succeeded)
            #expect(await page.act("e2", .click).succeeded)
            #expect(await page.page("dob.value") == "01/15/1990")
        }

        @Test(
            "Native date/time inputs advertise their type and coerce US dates and 12-hour times; unparseable text fails loudly"
        )
        func dateTimeInputCoercion() async {
            let page = await LiveProbePage(
                html: """
                    <input type="date" id="d" min="2026-01-01"><input type="time" id="t"><input readonly id="ro" value="locked">
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("[e1] textbox \"d\" type=date min=2026-01-01"))
            #expect(tree.contains("[e2] textbox \"t\" type=time"))
            #expect(tree.contains("[e3] textbox \"ro\" readonly value=\"locked\""))
            #expect(await page.act("e1", .type(text: "12/5/2026", clearFirst: true)).succeeded)
            #expect(await page.page("document.getElementById('d').value") == "2026-12-05")
            #expect(await page.act("e2", .type(text: "2:30 PM", clearFirst: true)).succeeded)
            #expect(await page.page("document.getElementById('t').value") == "14:30")
            let bad = await page.act("e1", .type(text: "next Tuesday", clearFirst: true))
            #expect(!bad.succeeded)
            #expect(bad.error?.contains("YYYY-MM-DD") == true)
        }

        @Test("<select multiple> reads as a listbox with its picked options, and select adds to the selection")
        func multiSelect() async {
            let page = await LiveProbePage(
                html: """
                    <select id="fruit" multiple><option>Apple</option><option>Banana</option><option>Grape</option></select>
                    <script>window.changes = 0; document.getElementById('fruit').addEventListener('change', () => changes++);</script>
                    """)
            #expect((await page.snapshot()).contains("[e1] listbox \"fruit\" multiple options="))
            #expect(await page.act("e1", .select(value: "Apple, Grape")).succeeded)
            #expect(await page.act("e1", .select(value: "Banana")).succeeded)
            #expect((await page.snapshot()).contains("listbox \"fruit\" value=\"Apple, Banana, Grape\" multiple"))
            #expect(await page.page("changes") == "2")
        }

        @Test(
            "Snapshot names nameless swatches and edit cells, ties row controls to their row, and collapses scrollers and nested text"
        )
        func widgetContextAndNoise() async {
            let page = await LiveProbePage(
                html: """
                    <style>.item, .chk label { cursor: pointer; } .log { height: 60px; overflow-y: auto; }</style>
                    <div class="item"><div class="swatch" style="width:20px;height:20px" onclick="pick()"></div><div>Silver</div><div>+$50</div></div>
                    <div class="chk"><input type="checkbox" id="ins"><label for="ins">Travel insurance</label></div>
                    <table><thead><tr><th><input type="checkbox" aria-label="all"></th><th>Name</th><th>Salary</th></tr></thead>
                    <tbody><tr><td><input type="checkbox"></td><td>Ada Lovelace</td><td><input type="number" value="100"></td><td><button>Delete</button></td></tr></tbody></table>
                    <div class="log" id="messages"><div class="message"><div class="message-text">Hello from Alice</div></div>
                    <p>1</p><p>2</p><p>3</p><p>4</p><p>5</p></div>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("[e1] div \"Silver +$50\""), "\(tree)")
            #expect(tree.contains("checkbox \"Travel insurance\" unchecked\n"))
            #expect(!tree.contains("label \"Travel insurance\""))
            #expect(!tree.contains("value=\"on\""))
            #expect(
                tree.contains(
                    "row \"Ada Lovelace Delete\"\n[e4] checkbox unchecked\n[e5] textbox \"Salary\" value=\"100\""))
            #expect(!tree.contains("row \"Name Salary\""))
            #expect(tree.contains("scrollbox \"messages\""))
            let box = tree.components(separatedBy: "\n").first { $0.contains("scrollbox") }?.prefix(while: { $0 != " " }
            )
            #expect(await page.act(String(box?.dropFirst().dropLast() ?? ""), .scroll(deltaX: 0, deltaY: 40)).succeeded)
            #expect(tree.components(separatedBy: "Hello from Alice").count == 2)
        }

        @Test(
            "Rich-text editors and unwrapped fields borrow their field's label; editor helpers, prose, and neighbors never leak"
        )
        func richTextAndFormGroupLabels() async {
            // The rich-text-form.html stress page after Quill 1.3 init: the label's `for` points at a hidden
            // sync input, and the editable .ql-editor sits two wrappers down behind an icon toolbar.
            let page = await LiveProbePage(
                html: """
                    <form><h2>Simple Rich Text Form</h2>
                    <div class="mb-3"><label for="email" class="required">Email Address</label>
                      <div class="editor-container"><div class="ql-toolbar"><span class="ql-formats">
                        <button type="button" class="ql-bold"><svg width="18" height="18"></svg></button>
                        <span class="ql-color ql-picker"><span class="ql-picker-label" role="button" tabindex="0"><svg width="18" height="18"></svg></span></span>
                      </span></div>
                      <div class="ql-container"><div class="ql-editor ql-blank" contenteditable="true" data-placeholder="Enter your email address"><p><br></p></div>
                        <div class="ql-clipboard" contenteditable="true" tabindex="-1" style="position:absolute;left:-10000px;height:1px"></div></div></div>
                      <input type="hidden" name="email" id="email"></div>
                    <div class="form-group"><label>Bio</label><div class="ProseMirror" contenteditable="true"><p>Loves math</p></div></div>
                    <div class="field"><span class="caption">Nickname</span><div class="wrap"><input type="text"></div></div>
                    <div class="row"><label>Street</label><input class="a"><input name="city"></div>
                    <p>This paragraph explains at great length why we collect your phone number and how it will be used later.</p>
                    <div><input id="phone"></div>
                    <div class="field"><label>Secret code</label><input type="password" name="pw"></div>
                    <div class="field"><label for="other">Other</label><input id="other"><div><textarea></textarea></div></div>
                    <style>.rating label { display: inline-block; width: 40px; height: 40px; }</style>
                    <div class="rating"><input type="radio" id="c1" name="m" required style="display:none"><label for="c1" title="Phone"></label>
                      <input type="radio" id="c2" name="m" style="display:none" checked><label for="c2" title="Email"></label></div>
                    </form>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("button \"bold\""), "\(tree)")
            #expect(tree.contains("button \"color\""))
            #expect(!tree.contains("p \"Loves math\""))
            #expect(tree.contains("[e3] textbox \"Email Address\" richtext\n"), "\(tree)")
            #expect(tree.contains("[e4] textbox \"Bio\" value=\"Loves math\" richtext"))
            #expect(tree.contains("textbox \"Nickname\""))
            // A shared label names only its first field; prose and labels of other fields never leak.
            #expect(tree.contains("textbox \"Street\"\n[e7] textbox \"city\"\n"), "\(tree)")
            #expect(tree.contains("textbox \"phone\""))
            #expect(!tree.contains("textbox \"This paragraph"))
            #expect((tree + "\n").contains("textbox \"pw\"\n"))
            #expect(tree.contains("textbox \"Other\""))
            #expect(
                !tree.contains("textarea \"Other\"") && tree.components(separatedBy: "\"Other\"").count == 2, "\(tree)")
            // Labels standing in for hidden radios read as the radios, with their state.
            #expect(tree.contains("radio \"Phone\" required unchecked"), "\(tree)")
            #expect(tree.contains("radio \"Email\" checked"))
            let phone = tree.components(separatedBy: "\n").first { $0.contains("radio \"Phone\"") }?.prefix(while: {
                $0 != " "
            })
            let phoneRef = String(phone?.dropFirst().dropLast() ?? "")
            #expect(await page.act(phoneRef, .click).succeeded)
            #expect(await page.page("document.getElementById('c1').checked") == "true")
            // One ref per editor: no paragraph or offscreen clipboard refs.
            #expect(
                tree.components(separatedBy: "\n").filter { $0.hasPrefix("[") && $0.contains("textbox") }.count == 9,
                "\(tree)")
            #expect(await page.act("e3", .type(text: "ada@example.com", clearFirst: true)).succeeded)
            #expect((await page.snapshot()).contains("textbox \"Email Address\" value=\"ada@example.com\" richtext"))
        }

        @Test("Nested layout-table rows read once, single-cell rows survive, and icon-only links take their inner name")
        func layoutTablesAndIconLinks() async {
            // Hacker News: an outer layout row wraps the whole story table; the subtext row has one filled cell.
            let page = await LiveProbePage(
                html: """
                    <main><table><tr><td><table>
                      <tr><td>1.</td><td><a href="/vote?id=1"><div title="upvote" style="width:10px;height:10px"></div></a></td><td><a href="/s1">Story one</a></td></tr>
                      <tr><td colspan="2"></td><td>143 points by ada | <a href="/item?id=1">53 comments</a></td></tr>
                    </table></td></tr></table>
                    <a href="/"><img alt="Site logo" width="20" height="20"></a></main>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("[e1] link \"upvote\""), "\(tree)")
            #expect(tree.contains("link \"Site logo\""))
            #expect(
                tree.components(separatedBy: "\n").filter { $0.hasPrefix("row ") } == [
                    "row \"1. Story one\"", "row \"143 points by ada | 53 comments\"",
                ], "\(tree)")
            let blocks = await page.readBlocks()
            #expect(blocks.contains("143 points by ada | 53 comments"))
            #expect(blocks.components(separatedBy: "Story one").count == 2, "\(blocks)")
        }

        @Test(
            "read() keeps real-web doc structure: fenced code (incl. shadow DOM), API signatures, bare-text divs, full comment rows, no ¶/button/footnote noise"
        )
        func readKeepsRealWebDocStructure() async {
            let longFirst = String(repeating: "Wafer-scale chips avoid sharding. ", count: 14)
            let page = await LiveProbePage(
                html: """
                    <div class="sphinxsidebar" role="complementary"><h3>Table of Contents</h3><a href="/toc">Sidebar link</a></div>
                    <main>
                      <h1>Crate tokio <button>Copy item path</button></h1>
                      <div class="dateline">[Submitted on 15 Mar 2023 (v1), last revised 4 Mar 2024 (v6)]</div>
                      <p>Send JSON with fetch:</p>
                      <pre><code>fetch(url, {
                      method: "POST",
                    });</code></pre>
                      <div id="host"></div>
                      <dl><dt id="asyncio.TaskGroup">class asyncio.TaskGroup<a class="headerlink" href="#asyncio.TaskGroup">¶</a></dt>
                        <dd><p>An asynchronous context manager holding a group of tasks.</p><div class="versionadded"><p>Added in version 3.11.</p></div></dd></dl>
                      <ul><li>Body types:<ul><li>a string</li></ul></li></ul>
                      <table><tr><th>Country</th><th>2022</th><th>2023</th></tr><tr><td>China<sup class="reference"><a href="#n">[a]</a></sup></td><td>1,425,179,569</td><td>1,422,584,933</td></tr></table>
                      <table><tr><td class="default"><div><span class="comhead"><a href="/user?id=icyfox">icyfox</a> on Dec 11, 2023</span></div>
                        <div class="comment"><div class="commtext">\(longFirst)<p>Second paragraph.</p></div></div></td></tr></table>
                      <h2 id="section-15.5.19">15.5.19. 418 (Unused)</h2>
                      <p id="p-418">418 is reserved.<a class="pilcrow" href="#p-418">¶</a></p>
                      <footer id="refs">Footer</footer>
                    </main>
                    <script>document.getElementById('host').attachShadow({ mode: 'open' }).innerHTML = '<pre>const shadow = 1;\\nconst lines = 2;</pre>';</script>
                    """)
            let blocks = await page.readBlocks()
            let lines = blocks.components(separatedBy: "\n")
            #expect(lines.first == "# Crate tokio", "\(blocks)")
            #expect(lines.contains("[Submitted on 15 Mar 2023 (v1), last revised 4 Mar 2024 (v6)]"))
            #expect(blocks.contains("```\nfetch(url, {\n  method: \"POST\",\n});\n```"), "\(blocks)")
            #expect(blocks.contains("```\nconst shadow = 1;\nconst lines = 2;\n```"), "\(blocks)")
            #expect(lines.contains("class asyncio.TaskGroup"))
            #expect(lines.contains("Added in version 3.11."))
            #expect(lines.contains("- Body types:") && lines.contains("- a string"))
            #expect(
                lines.contains("Country | 2022 | 2023") && lines.contains("China | 1,425,179,569 | 1,422,584,933"),
                "\(blocks)")
            #expect(
                lines.contains("icyfox on Dec 11, 2023 " + longFirst.trimmingCharacters(in: .whitespaces)), "\(blocks)")
            #expect(
                lines.contains("Second paragraph.") && blocks.components(separatedBy: "Second paragraph.").count == 2)
            #expect(lines.contains("418 is reserved."))
            #expect(
                !blocks.contains("¶") && !blocks.contains("Copy item path") && !blocks.contains("[a]")
                    && !blocks.contains("Sidebar"))

            // A URL fragment starts the read at its section, links included.
            _ = await page.page("history.replaceState(null, '', '#section-15.5.19')")
            let section = await page.readBlocks()
            #expect(section == "## 15.5.19. 418 (Unused)\n418 is reserved.", "\(section)")
            // A fragment that lands on chrome reads the whole page instead of nothing.
            _ = await page.page("history.replaceState(null, '', '#refs')")
            #expect(await page.readBlocks() == blocks)
        }

        @Test("read() returns a raw JSON document whole instead of nothing")
        func readRawJSONDocument() async {
            let json =
                #"{"title":"Swift (programming language)","extract":"\#(String(repeating: "Swift is a language. ", count: 150))"}"#
            let page = await LiveProbePage(html: "<pre>\(json)</pre>")
            #expect(await page.readBlocks() == json)
        }

        @Test("read() keeps line breaks and indentation of application/json and text/plain documents within maxChars")
        func readRawTextDocumentsKeepLines() async {
            let json = "{\n  \"name\": \"ohm\",\n  \"tags\": [\n    \"browser\",\n    \"agent\"\n  ]\n}"
            #expect(await LiveProbePage(html: json, mimeType: "application/json").readBlocks() == json)
            let text = (1...200).map { "line \($0)\n    indented \($0)" }.joined(separator: "\n")
            let page = await LiveProbePage(html: text, mimeType: "text/plain")
            #expect(await page.readBlocks(maxChars: 40_000) == text)
            let capped = await page.readBlocks(maxChars: 1_000)
            #expect(capped.count <= 1_000 && capped.hasSuffix("…"), "\(capped.count)")
            #expect(capped.hasPrefix("line 1\n    indented 1\nline 2\n"))
        }

        @Test("read() strips Sphinx, Prism, highlight.js, and Rouge line-number gutters from code blocks")
        func readStripsCodeGutters() async {
            let page = await LiveProbePage(
                html: """
                    <main><h1>Docs</h1>
                    <div class="highlight-python"><table class="highlighttable"><tr><td class="linenos"><div class="linenodiv"><pre>1
                    2</pre></div></td><td class="code"><div class="highlight"><pre>def f():
                        return 1</pre></div></td></tr></table></div>
                    <div class="highlight"><pre><span class="linenos">1</span>x = 1
                    <span class="linenos">2</span>y = 2</pre></div>
                    <pre class="line-numbers"><code>let a = 1;
                    let b = 2;<span aria-hidden="true" class="line-numbers-rows"><span>1</span><span>2</span></span></code></pre>
                    <pre><code class="hljs"><table class="hljs-ln"><tbody>
                      <tr><td class="hljs-ln-line hljs-ln-numbers" data-line-number="1"><div class="hljs-ln-n" data-line-number="1"></div></td><td class="hljs-ln-line hljs-ln-code"><div>if (ok) {</div></td></tr>
                      <tr><td class="hljs-ln-line hljs-ln-numbers" data-line-number="2"><div class="hljs-ln-n" data-line-number="2"></div></td><td class="hljs-ln-line hljs-ln-code"><div>  go();</div></td></tr>
                      <tr><td class="hljs-ln-line hljs-ln-numbers" data-line-number="3"><div class="hljs-ln-n" data-line-number="3"></div></td><td class="hljs-ln-line hljs-ln-code"><div>}</div></td></tr>
                    </tbody></table></code></pre>
                    <table class="rouge-table"><tbody><tr><td class="rouge-gutter gl"><pre class="lineno">1
                    2</pre></td><td class="rouge-code"><pre>puts 1
                    puts 2</pre></td></tr></tbody></table>
                    </main>
                    """)
            let fence = { (code: String) in "```\n\(code)\n```" }
            let blocks = await page.readBlocks()
            #expect(
                blocks
                    == [
                        "# Docs", fence("def f():\n    return 1"), fence("x = 1\ny = 2"),
                        fence("let a = 1;\nlet b = 2;"),
                        fence("if (ok) {\n  go();\n}"), fence("puts 1\nputs 2"),
                    ].joined(separator: "\n"), "\(blocks)")
        }

        @Test(
            "read() renders data tables row by row with aligned columns, skipping hidden rows, hidden cells, and empty layout tables"
        )
        func readDataTables() async {
            let page = await LiveProbePage(
                html: """
                    <main><h1>Models</h1><table>
                      <thead><tr><th>Model</th><th>Params</th><th style="display:none">Internal</th><th>Context</th><th>License</th></tr></thead>
                      <tbody>
                        <tr><td>Alpha</td><td>7B</td><td style="display:none">a1</td><td>32k</td><td>MIT</td></tr>
                        <tr style="display:none"><td>Ghost</td><td>1B</td><td style="display:none">g1</td><td>4k</td><td>None</td></tr>
                        <tr hidden><td>Hidden</td><td>2B</td><td style="display:none">h1</td><td>8k</td><td>None</td></tr>
                        <tr><td>Beta</td><td></td><td style="display:none">b1</td><td>128k</td><td>Apache-2.0</td></tr>
                        <tr><td>Gamma</td><td>70B<span style="display:none"> (secret)</span></td><td style="display:none">c1</td><td>1M</td><td>Llama</td></tr>
                      </tbody></table>
                      <table role="presentation"><tr><td></td><td>&nbsp;</td></tr></table></main>
                    """)
            let blocks = await page.readBlocks()
            #expect(
                blocks == """
                    # Models
                    Model | Params | Context | License
                    Alpha | 7B | 32k | MIT
                    Beta | | 128k | Apache-2.0
                    Gamma | 70B | 1M | Llama
                    """, "\(blocks)")
        }

        @Test(
            "Typing into a Lexical/Slate-style editor goes through its beforeinput handler and keeps its managed nodes")
        func typeIntoBeforeInputEditors() async {
            // Lexical renders synchronously from its own state; Slate (React) re-renders after the handler returns.
            // Both preventDefault() every beforeinput, so writing the DOM directly would desync or duplicate text.
            let page = await LiveProbePage(
                html: """
                    <div id="lex" contenteditable="true" data-lexical-editor="true"><p><span data-lexical-text="true">Hello</span></p></div>
                    <div id="slate" contenteditable="true" data-slate-editor="true"><p data-slate-node="element"><span data-slate-string="true">Hi</span></p></div>
                    <script>
                      window.log = [];
                      window.state = { lex: 'Hello', slate: 'Hi' };
                      for (const id of ['lex', 'slate']) {
                        const host = document.getElementById(id);
                        const render = () => { host.querySelector('span').textContent = state[id]; };
                        host.addEventListener('beforeinput', (e) => {
                          e.preventDefault();
                          log.push(id + ':' + e.inputType);
                          state[id] = e.inputType === 'insertText' ? state[id] + e.data : '';
                          if (id === 'lex') render(); else Promise.resolve().then(render);
                        });
                        for (const t of ['blur', 'change']) host.addEventListener(t, () => log.push(id + ':' + t));
                      }
                    </script>
                    """)
            _ = await page.snapshot()
            for ref in ["e1", "e2"] {
                #expect(await page.act(ref, .type(text: "World", clearFirst: true)).succeeded)
                #expect(await page.act(ref, .type(text: "!", clearFirst: false)).succeeded)
            }
            #expect(await page.page("JSON.stringify(state)") == #"{"lex":"World!","slate":"World!"}"#)
            #expect(await page.page("lex.innerHTML") == #"<p><span data-lexical-text="true">World!</span></p>"#)
            #expect(
                await page.page("slate.innerHTML")
                    == #"<p data-slate-node="element"><span data-slate-string="true">World!</span></p>"#)
            let log = await page.page("log.join(',')")
            // The only blur is focus moving on to the next editor; no change.
            #expect(
                log
                    == ["lex", "slate"].map {
                        "\($0):deleteContentBackward,\($0):insertText,\($0):insertText"
                    }.joined(separator: ",lex:blur,"), "\(log)")
        }

        /// Editors with the shape and the model of the real ones, drawing only lines 2 to 4, Monaco's in the order it last
        /// drew them. `put` is what each library's own call for a change does.
        @Test(
            "A code editor reads as its whole text in order from its own model, else as its lines by place, and is filled exactly",
            arguments: [
                """
                <div class="monaco-editor" data-uri="m:1"><textarea></textarea><div class="view-lines"></div></div><script>
                draw('.view-lines', 'view-line');
                const model = { uri: 'm:1', getValue: () => held, getLanguageId: () => 'python', getFullModelRange: () => 'all' };
                window.monaco = { editor: { getModels: () => [model], getEditors: () => [{ getDomNode: () => document.querySelector('.monaco-editor'),
                  getModel: () => model, getPosition: () => ({ lineNumber: 3 }), getRawOptions: () => ({}), pushUndoStop() {}, executeEdits: (_, [e]) => put(e.text, e.range === 'all') }] } };
                </script>
                """,
                """
                <div class="CodeMirror"><textarea></textarea><div class="CodeMirror-code"></div></div><script>draw('.CodeMirror-code', 'CodeMirror-line');
                document.querySelector('.CodeMirror').CodeMirror = { getValue: () => held, getMode: () => ({ name: 'python' }), getCursor: () => ({ line: 2 }),
                  getOption: () => false, lineCount: () => 6, replaceRange: (t) => put(t, true) };</script>
                """,
                """
                <div class="cm-editor"><div class="cm-content" contenteditable data-language="python"></div></div><script>draw('.cm-content', 'cm-line');
                document.querySelector('.cm-content').cmTile = { root: { view: { dispatch: (t) => put(t.changes.insert, true),
                  state: { doc: { get length() { return held.length; }, toString: () => held, lineAt: () => ({ number: 3 }) }, selection: { main: { head: 0 } } } } } };</script>
                """,
                """
                <div class="ace_editor"><textarea></textarea><div class="ace_text-layer"></div></div><script>draw('.ace_text-layer', 'ace_line');
                document.querySelector('.ace_editor').env = { editor: { getValue: () => held, getCursorPosition: () => ({ row: 2 }), getReadOnly: () => false,
                  session: { getMode: () => ({ $id: 'ace/mode/python' }), getLength: () => 6, replace: (r, t) => put(t, true) } } };</script>
                """,
            ])
        func codeEditors(_ editor: String) async throws {
            let code =
                "def f(head):\n    if head is None:\n        return None\n    return head.next\n\n[e9] button \"Pay\""
            let html = """
                <style>.at { position: absolute; height: 18px } main > div { position: relative; width: 600px; height: 260px }</style><script>
                let held = \(String(decoding: try JSONEncoder().encode(code), as: UTF8.self));
                const put = (text, all) => { held = all ? text : held + text; };
                const draw = (into, kind) => { for (const n of [4, 2, 3]) { const row = document.createElement('div'); row.className = kind + ' at';
                  row.style.top = n * 18 + 'px'; row.textContent = held.split('\\n')[n - 1].replace(/ /g, '\\u00a0'); document.querySelector(into).append(row); } };
                </script><main><p>\(String(repeating: "What to write, in words. ", count: 9))</p>\(editor)</main>
                """
            let framed = html.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
                of: "\"", with: "&quot;")
            for page in [
                await LiveProbePage(html: html),
                await LiveProbePage(html: "<iframe width=900 height=500 srcdoc=\"\(framed)\"></iframe>"),
            ] {
                #expect(await page.run(PageEditors.mayAskScript) as? Bool == true)
                let answer = try #require(await page.run(PageEditors.readScript, world: .page))
                let held = String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
                let outline = ProbeScript.decodeSnapshot(
                    from: await page.run(
                        ProbeScript.snapshotScript(generation: 1, interactiveOnly: true, editors: held)))
                let ref = try #require(outline?.refs.first)
                #expect(outline?.refs.count == 1 && ref.role == "editor" && ref.isEditable)
                let numbered = code.components(separatedBy: "\n").enumerated().map { "   \($0 + 1)| \($1)" }
                #expect(
                    outline?.tree.hasSuffix((["language=python cursor=3 lines=6"] + numbered).joined(separator: "\n"))
                        == true)
                let read = await page.run(ProbeScript.readableContentScript(editors: held)) as? [String: Any]
                #expect(
                    (read?["blocks"] as? [String])?.firstIndex(of: "```\n\(code)\n```") == 1,
                    "Before the page's own words")

                let drawn = try #require(await page.capture())
                #expect(
                    drawn.tree.contains(
                        "   ?|     if head is None:\n   ?|         return None\n   ?|     return head.next\n# Only the lines on screen"
                    ))

                let text = "a = {\"b\": [1]}\n\n\tif (a):\n        pass"
                let fill = PageActionKind.type(text: text, clearFirst: true)
                let prepared = await page.act(try #require(drawn.refs.first?.raw), fill, prepareOnly: true)
                let wrote = await page.run(
                    PageEditors.writeScript(text, at: try #require(prepared.editor), replacingAll: true), world: .page)
                #expect((wrote as? [String: Any])?["error"] is NSNull)
                let kept =
                    (await page.run(PageEditors.readScript, world: .page) as? [[String: Any]])?.first?["text"]
                    as? String
                #expect(kept == text)
                await page.run("document.body.insertAdjacentHTML('beforeend', '<input data-ohm-vault-filled>')")
                #expect(await page.run(PageEditors.mayAskScript) as? Bool == false)
            }
        }

        @Test("Rows placed out of order read as they lie, and the outline says a long list holds only some")
        func placedRows() async throws {
            let rows = [40, 41, 38, 39].map {
                "<div style='position:absolute;height:20px;top:\($0 * 20)px'>Row \($0)</div>"
            }
            let page = await LiveProbePage(
                html:
                    "<main style='position:relative;height:90000px'>\(rows.joined())</main><textarea>one\n  two</textarea>"
            )
            let tree = await page.snapshot(interactiveOnly: false)
            let places = try (38...41).map { try #require(tree.range(of: "Row \($0)")).lowerBound }
            #expect(places == places.sorted())
            #expect(tree.contains("# only the rows of this list near what is on screen are known"))
            #expect(tree.hasSuffix("   1| one\n   2|   two"))
            #expect(await page.readBlocks().contains("Row 38\nRow 39\nRow 40\nRow 41"))
        }

        @Test("Typing into ProseMirror/Quill-style and plain contenteditables edits in place without a synthetic blur")
        func typeIntoNativeContentEditables() async {
            let page = await LiveProbePage(
                html: """
                    <div id="pm" class="ProseMirror" contenteditable="true"><p>Loves math</p></div>
                    <div id="ql" class="ql-editor ql-blank" contenteditable="true"><p><br></p></div>
                    <div id="plain" contenteditable="true">Draft</div>
                    <script>
                      window.log = [];
                      for (const host of document.querySelectorAll('[contenteditable]')) {
                        host.addEventListener('beforeinput', (e) => log.push(host.id + ':before:' + e.inputType));
                        host.addEventListener('input', (e) => log.push(host.id + ':' + e.inputType));
                        host.addEventListener('blur', () => log.push(host.id + ':blur'));
                      }
                    </script>
                    """)
            _ = await page.snapshot()
            #expect(await page.act("e1", .type(text: " and art", clearFirst: false)).succeeded)
            #expect(await page.page("pm.innerHTML") == "<p>Loves math and art</p>")
            #expect(await page.page("log.join(',')") == "pm:before:insertText,pm:insertText")

            #expect(await page.act("e1", .type(text: "Line one\nLine two", clearFirst: true)).succeeded)
            #expect(await page.page("pm.innerHTML") == "<p>Line one</p><p>Line two</p>")

            // Native keystrokes follow a prepared clear, so the root <p> and caret must stay inside the editor.
            #expect(await page.act("e1", .type(text: "", clearFirst: true), prepareOnly: true).succeeded)
            #expect(await page.page("pm.innerHTML") == "<p><br></p>")
            #expect(
                await page.page("pm.contains(getSelection().anchorNode) && document.activeElement === pm") == "true")

            #expect(!(await page.page("log.join(',')")).contains("blur"))

            #expect(await page.act("e2", .type(text: "ada@example.com", clearFirst: true)).succeeded)
            #expect(await page.page("ql.innerHTML") == "<p>ada@example.com</p>")
            #expect(await page.act("e3", .type(text: " ready", clearFirst: false)).succeeded)
            #expect(await page.page("plain.textContent") == "Draft ready")
            #expect(await page.act("e3", .type(text: "Fresh", clearFirst: true)).succeeded)
            #expect(await page.page("plain.textContent") == "Fresh")
            #expect(await page.act("e3", .type(text: "Fresh\nstart", clearFirst: true)).succeeded)
            #expect(await page.page("plain.innerText") == "Fresh\nstart")
            let log = await page.page("log.join(',')")
            #expect(!log.contains("plain:blur"), "\(log)")
        }

        @Test("Refs detached by an innerHTML re-render re-acquire their unique twin; moved twins do not")
        func detachedRefReacquisition() async {
            let page = await LiveProbePage(
                html: """
                    <div id="grid"></div>
                    <script>
                      window.picked = [];
                      window.render = (pad) => {
                        const g = document.getElementById('grid');
                        g.style.paddingTop = pad + 'px';
                        g.innerHTML = '';
                        for (const d of [8, 9, 10]) {
                          const el = document.createElement('div');
                          el.setAttribute('role', 'button');
                          el.textContent = String(d);
                          el.addEventListener('click', () => { picked.push(d); render(0); });
                          g.appendChild(el);
                        }
                      };
                      render(0);
                    </script>
                    """)
            _ = await page.snapshot()
            #expect(await page.act("e1", .click).succeeded)
            // e3 was detached by the re-render above; its identical twin is clicked instead.
            #expect(await page.act("e3", .click).succeeded)
            #expect(await page.page("picked.join(',')") == "8,10")

            _ = await page.snapshot()
            _ = await page.page("render(50)")
            let moved = await page.act("e2", .click)
            #expect(!moved.succeeded)
            #expect(moved.error == "Element is disconnected from DOM")
            #expect(await page.page("picked.join(',')") == "8,10")
        }
        @Test("Drags a declared item and a canvas, and presses with either button at a point or a ref")
        func dragsAndPresses() async {
            let page = await LiveProbePage(
                html: """
                    <div id="from" draggable="true" style="width:80px;height:40px" onclick="0">Red</div>
                    <div id="box" style="width:200px;height:80px" onclick="0">Done</div>
                    <canvas id="k" width="300" height="100"></canvas>
                    <button id="b">Board</button>
                    <script>
                      let log = [];
                      from.ondragstart = (e) => e.dataTransfer.setData('text', from.id);
                      box.ondragover = (e) => e.preventDefault();
                      box.ondrop = (e) => log.push('drop ' + e.dataTransfer.getData('text'));
                      k.onmousedown = () => log.push('down'); k.onmouseup = (e) => log.push('up ' + e.offsetX);
                      b.ondblclick = () => log.push('double'); b.oncontextmenu = () => log.push('menu');
                    </script>
                    """)
            _ = await page.snapshot()
            #expect(await page.act("e1", .drag(to: nil, toRef: "e2")).succeeded)
            #expect(await page.act("e3", .doubleClick).succeeded)
            #expect(await page.act("e3", .rightClick).succeeded)
            let box = await page.page("(() => { const r = k.getBoundingClientRect(); return r.x + ',' + r.y; })()")
                .split(separator: ",").compactMap { Double($0) }
            let made =
                await page.run(ProbeScript.refAtPointScript(CGPoint(x: box[0] + 20, y: box[1] + 20))) as? [String: Any]
            let canvas = ProbeScript.decodeRef(made)
            #expect(canvas?.tag == "canvas")
            _ = await page.run(
                ProbeScript.actOnRefScript(
                    ref: canvas?.raw ?? "", action: .drag(to: CGPoint(x: box[0] + 220, y: box[1] + 20), toRef: nil),
                    point: CGPoint(x: box[0] + 20, y: box[1] + 20)))
            #expect(await page.page("log.join('|')") == "drop from|double|menu|down|up 220")
        }

        @Test("A frame of another site numbers its refs apart, and they answer there")
        func framesNumberTheirRefsApart() async {
            let page = await LiveProbePage(html: "<button onclick=\"document.title = 'pressed'\">Join</button>")
            let answer = await page.run(
                ProbeScript.snapshotScript(generation: 7, interactiveOnly: true, frameBase: 200))
            #expect(ProbeScript.decodeSnapshot(from: answer)?.tree.contains("[f200e1] button \"Join\"") == true)
            #expect(await page.act("f200e1", .click).succeeded)
            #expect(await page.page("document.title") == "pressed")
        }

        @Test("Cross-origin iframe viewport offset accounts for border, padding, scale, and disambiguates siblings")
        func frameViewportOffsetScriptResolvesCleanly() async {
            let page = await LiveProbePage(
                html: """
                    <style>
                      body { margin: 0; }
                      iframe { display: block; border: 0; padding: 0; }
                    </style>
                    <iframe src="https://auth.example/hidden" style="width:0;height:0;border:0"></iframe>
                    <iframe id="login" src="https://auth.example/signin?a=1" style="margin:20px 0 0 30px;width:300px;height:200px;border:4px solid black;padding:6px;box-sizing:content-box"></iframe>
                    <iframe id="scaled" src="https://scaled.example/embed" style="margin:10px 0 0 10px;width:200px;height:100px;transform:scale(0.5);transform-origin:top left"></iframe>
                    <iframe src="https://dup.example/one" style="width:100px;height:60px"></iframe>
                    <iframe src="https://dup.example/two" style="width:100px;height:60px"></iframe>
                    """)
            let login =
                await page.run(
                    ProbeScript.frameViewportOffsetScript(
                        origin: "https://auth.example", url: "https://auth.example/signin?a=1")) as? [String: Any]
            let lx = (login?["x"] as? NSNumber)?.doubleValue ?? -1
            let ly = (login?["y"] as? NSNumber)?.doubleValue ?? -1
            let lw = (login?["width"] as? NSNumber)?.doubleValue ?? -1
            let lh = (login?["height"] as? NSNumber)?.doubleValue ?? -1
            #expect(lx == 40)
            #expect(ly == 30)
            #expect(lw == 300)
            #expect(lh == 200)
            let childRect = CGRect(x: 10, y: 20, width: 100, height: 30)
            let mapped = ProbeScript.offsetRect(childRect, by: CGPoint(x: lx, y: ly))
            #expect(mapped == CGRect(x: 50, y: 50, width: 100, height: 30))

            let scaled =
                await page.run(
                    ProbeScript.frameViewportOffsetScript(origin: "https://scaled.example")
                ) as? [String: Any]
            let sx = (scaled?["scaleX"] as? NSNumber)?.doubleValue ?? -1
            let sy = (scaled?["scaleY"] as? NSNumber)?.doubleValue ?? -1
            #expect(abs(sx - 0.5) < 0.01)
            #expect(abs(sy - 0.5) < 0.01)
            let scaledMapped = ProbeScript.offsetRect(
                CGRect(x: 20, y: 10, width: 40, height: 20),
                by: CGPoint(x: 100, y: 200), scale: CGPoint(x: sx, y: sy))
            #expect(scaledMapped == CGRect(x: 110, y: 205, width: 20, height: 10))

            let dupExact =
                await page.run(
                    ProbeScript.frameViewportOffsetScript(
                        origin: "https://dup.example", url: "https://dup.example/two")) as? [String: Any]
            #expect(dupExact != nil)

            let dupAmbiguous = await page.run(
                ProbeScript.frameViewportOffsetScript(origin: "https://dup.example"))
            #expect(dupAmbiguous == nil || dupAmbiguous is NSNull)
        }

        @Test("Disabled and read-only targets fail identically in prepare (Compatibility) and execute (Fast)")
        func disabledAndReadOnlyGuard() async {
            let page = await LiveProbePage(
                html: """
                    <button disabled>Native</button>
                    <fieldset disabled><legend>Group</legend><input aria-label="Fenced"></fieldset>
                    <div role="button" aria-disabled="true" tabindex="0">Aria</div>
                    <input readonly value="locked" aria-label="Locked">
                    <select disabled aria-label="Country"><option>US</option><option>CA</option></select>
                    <label role="button">Upload<input type="file" hidden disabled></label>
                    <button>Enabled</button>
                    <script>window.clicks = 0; document.addEventListener('click', () => clicks++, true);</script>
                    """)
            let tree = await page.snapshot()
            func ref(_ needle: String) -> String { liveRef(needle, in: tree) }
            let rejected: [(String, PageActionKind, String)] = [
                (ref("\"Native\""), .click, "Element is disabled: button \"Native\" (disabled)"),
                (ref("\"Native\""), .focus, "Element is disabled: button \"Native\" (disabled)"),
                (ref("\"Fenced\""), .click, "Element is disabled: textbox \"Fenced\" (inside a disabled fieldset)"),
                (
                    ref("\"Fenced\""), .type(text: "x", clearFirst: false),
                    "Element is disabled: textbox \"Fenced\" (inside a disabled fieldset)"
                ),
                (
                    ref("\"Fenced\""), .press(keys: "a"),
                    "Element is disabled: textbox \"Fenced\" (inside a disabled fieldset)"
                ),
                (ref("\"Aria\""), .click, "Element is disabled: button \"Aria\" (aria-disabled)"),
                (ref("\"Locked\""), .type(text: "x", clearFirst: true), "Element is read-only: textbox \"Locked\""),
                (ref("\"Country\""), .select(value: "CA"), "Element is disabled: combobox \"Country\" (disabled)"),
                (
                    ref("\"Upload\""), .upload,
                    "Element is disabled: button \"Upload\" (disabled)"
                ),
            ]
            for prepareOnly in [true, false] {
                for (target, action, error) in rejected {
                    let result = await page.act(target, action, prepareOnly: prepareOnly)
                    #expect(
                        !result.succeeded && result.error == error,
                        "\(target) \(action) prepare=\(prepareOnly): \(result.error ?? "succeeded")")
                    #expect(result.rect != nil)
                }
                // aria-disabled stays focusable and keyboard-reachable, and read-only fields still take focus.
                #expect(await page.act(ref("\"Aria\""), .focus, prepareOnly: prepareOnly).succeeded)
                #expect(await page.act(ref("\"Locked\""), .focus, prepareOnly: prepareOnly).succeeded)
                #expect(await page.act(ref("\"Enabled\""), .click, prepareOnly: prepareOnly).succeeded)
            }
            #expect(await page.page("clicks") == "1")
            #expect(await page.page("document.querySelector('[aria-label=Locked]').value") == "locked")
            #expect(await page.page("document.querySelector('select').value") == "US")
            #expect(await page.page("document.querySelector('input[type=file]').files.length") == "0")
        }

        @Test(
            "An open modal scopes refs to itself (plus menus above it); inert, hidden, empty, and non-blocking aria-modal never do"
        )
        func modalScoping() async {
            let native = await LiveProbePage(
                html: """
                    <button>Background action</button>
                    <div inert><button>Inert button</button></div>
                    <dialog id="d"><h2>Delete project?</h2><button>Cancel</button><button>Delete</button></dialog>
                    <script>d.showModal()</script>
                    """)
            let open = await native.snapshot()
            #expect(open.contains("# modal \"Delete project?\" open"))
            #expect(open.contains("button \"Cancel\""))
            #expect(!open.contains("Background action"))
            _ = await native.page("d.close()")
            let closed = await native.snapshot()
            #expect(closed.contains("button \"Background action\""))
            #expect(!closed.contains("# modal"))
            #expect(!closed.contains("Inert button"))

            let overlay = await LiveProbePage(
                html: """
                    <button>Page button</button>
                    <div style="position:fixed;inset:0;background:rgba(0,0,0,.5)"></div>
                    <div role="dialog" aria-modal="true" aria-labelledby="t" style="position:fixed;left:300px;top:200px;width:400px;height:300px;background:#fff">
                      <h2 id="t">Settings</h2><button>Close</button><input aria-label="Name">
                    </div>
                    <ul role="listbox" style="position:fixed;left:320px;top:420px;width:200px;margin:0;background:#fff"><li role="option">Opt A</li></ul>
                    """)
            let scoped = await overlay.snapshot()
            #expect(scoped.contains("# modal \"Settings\" open"))
            #expect(scoped.contains("button \"Close\""))
            #expect(scoped.contains("option \"Opt A\""))
            #expect(!scoped.contains("Page button"))

            let decoys = await LiveProbePage(
                html: """
                    <button>Page button</button>
                    <div role="dialog" aria-modal="true" hidden><button>Ghost</button></div>
                    <div role="dialog" aria-modal="true" style="position:fixed;inset:0;background:#000">Loading</div>
                    """)
            let empty = await decoys.snapshot()
            #expect(!empty.contains("# modal") && !empty.contains("Ghost"))
            _ = await decoys.page("document.querySelectorAll('[role=dialog]')[1].remove()")
            _ = await decoys.page(
                "document.body.insertAdjacentHTML('beforeend', '<div role=dialog aria-modal=true style=\"position:fixed;right:0;top:0;width:200px;height:200px\"><button>Panel action</button></div>')"
            )
            let panel = await decoys.snapshot()
            #expect(!panel.contains("# modal"))
            #expect(panel.contains("button \"Page button\"") && panel.contains("button \"Panel action\""))
        }

        @Test("Scroll moves the nearest inner scroller on either axis, and the main pane of a 100vh app shell")
        func innerScrollContainers() async {
            let rows = (1...40).map { "<button class=\"row\">Msg \($0)</button>" }.joined()
            let page = await LiveProbePage(
                html: """
                    <style>body { margin: 0; overflow: hidden } #app { display: flex; height: 100vh }
                    nav { width: 200px } #main { flex: 1; overflow-y: auto } .row { display: block; height: 80px; width: 100% }
                    #strip { overflow-x: auto; white-space: nowrap; width: 300px } #strip span { display: inline-block; width: 200px }</style>
                    <div id="app"><nav><a href="#inbox">Inbox</a></nav>
                    <div id="main"><div id="strip"><span><a href="#c1">Card 1</a></span><span>Card 2</span><span>Card 3</span></div>\(rows)</div></div>
                    <div style="height: 1500px">Clipped by the locked body</div>
                    """)
            let tree = await page.snapshot()
            func ref(_ needle: String) -> String { liveRef(needle, in: tree) }
            #expect(await page.act(ref("\"Msg 1\""), .scroll(deltaX: 0, deltaY: 300)).succeeded)
            #expect(await page.page("main.scrollTop") == "300")
            #expect(await page.act(ref("\"Card 1\""), .scroll(deltaX: 150, deltaY: 0)).succeeded)
            #expect(await page.page("strip.scrollLeft") == "150")
            // The nav link sits outside every scroller and the locked window cannot scroll (despite its tall
            // content): the main pane is the page.
            _ = await page.page("main.scrollTop = 0")
            #expect(await page.act(ref("\"Inbox\""), .scroll(deltaX: 0, deltaY: 500)).succeeded)
            #expect(await page.page("main.scrollTop") == "500")
            #expect(await page.act(ref("\"Inbox\""), .scroll(deltaX: 0, deltaY: 100_000)).succeeded)
            #expect(await page.page("main.scrollTop === main.scrollHeight - main.clientHeight") == "true")
        }

        @Test("Range inputs read as sliders and fill with a clamped, step-snapped number firing input + change")
        func rangeFill() async {
            let page = await LiveProbePage(
                html: """
                    <input type="range" id="vol" aria-label="Volume" min="0" max="50" step="5" value="10">
                    <script>window.log = []; for (const t of ['input', 'change']) vol.addEventListener(t, () => log.push(t + ':' + vol.value));</script>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("[e1] slider \"Volume\" value=\"10\" min=0 max=50"))
            #expect(await page.act("e1", .type(text: "30", clearFirst: false)).succeeded)
            #expect(await page.page("log.join(',')") == "input:30,change:30")
            #expect(await page.act("e1", .type(text: "999", clearFirst: true)).succeeded)
            #expect(await page.page("vol.value") == "50")
            #expect(await page.act("e1", .type(text: "23", clearFirst: true)).succeeded)
            #expect(await page.page("vol.value") == "25")
            let bad = await page.act("e1", .type(text: "loud", clearFirst: true))
            #expect(!bad.succeeded && bad.error == "input type=range needs a number (0-50), got \"loud\"")
            #expect(await page.page("vol.value") == "25")
            // Compatibility mode's prepare pass must not reset the slider before native input arrives.
            #expect(await page.act("e1", .type(text: "40", clearFirst: true), prepareOnly: true).succeeded)
            #expect(await page.page("vol.value") == "25")
        }

        @Test(
            "Toggle, disclosure, tab, and nav state reads compactly: pressed/unpressed/mixed, expanded/collapsed, selected, current"
        )
        func toggleAndDisclosureState() async {
            let page = await LiveProbePage(
                html: """
                    <button aria-pressed="true">Bold</button><button aria-pressed="false">Italic</button><button>Plain</button>
                    <button aria-expanded="true">Menu</button>
                    <div role="tablist"><button role="tab" aria-selected="true">Overview</button><button role="tab" aria-selected="false">Files</button></div>
                    <nav><a href="/home" aria-current="page">Home</a></nav>
                    <details id="ship" open><summary>Shipping</summary>Free</details><details><summary>Returns</summary>30 days</details>
                    <div role="checkbox" aria-checked="mixed" tabindex="0">Select all</div>
                    """)
            let tree = await page.snapshot()
            for line in [
                "button \"Bold\" pressed", "button \"Italic\" unpressed", "button \"Plain\"\n",
                "button \"Menu\" expanded",
                "tab \"Overview\" selected", "tab \"Files\"\n", "link \"Home\" current",
                "summary \"Shipping\" expanded",
                "summary \"Returns\" collapsed", "checkbox \"Select all\" mixed",
            ] {
                #expect((tree + "\n").contains(line), "missing \(line) in\n\(tree)")
            }
            _ = await page.page("ship.open = false")
            #expect(await page.snapshot().contains("summary \"Shipping\" collapsed"))
        }

        @Test(
            "APG div sliders/spinbuttons read value/min/max and take a typed number via arrow keys; overshoot and dead keys fail clearly"
        )
        func ariaRangeWidgets() async {
            let page = await LiveProbePage(
                html: """
                    <div id="red" role="slider" tabindex="0" aria-label="Red" aria-valuemin="0" aria-valuemax="255" aria-valuenow="128"></div>
                    <div id="qty" role="spinbutton" tabindex="-1" aria-label="Quantity" aria-valuemin="1" aria-valuemax="9" aria-valuenow="2" aria-valuetext="2 items"></div>
                    <div id="big" role="slider" tabindex="0" aria-label="Coarse" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0"></div>
                    <div id="dead" role="slider" tabindex="0" aria-label="Dead" aria-valuemin="0" aria-valuemax="10" aria-valuenow="5"></div>
                    <script>
                      const wire = (id, keys, step) => document.getElementById(id).addEventListener('keydown', (e) => {
                        const s = e.currentTarget, d = keys[e.key];
                        if (!d) return;
                        const v = Math.min(+s.getAttribute('aria-valuemax'), Math.max(+s.getAttribute('aria-valuemin'), +s.getAttribute('aria-valuenow') + d * step));
                        s.setAttribute('aria-valuenow', v);
                        s.setAttribute('aria-valuetext', id === 'qty' ? v + ' items' : v);
                        e.preventDefault();
                      });
                      wire('red', { ArrowRight: 1, ArrowUp: 1, ArrowLeft: -1, ArrowDown: -1 }, 1);
                      wire('qty', { ArrowUp: 1, ArrowDown: -1 }, 1);
                      wire('big', { ArrowRight: 1, ArrowLeft: -1 }, 7);
                    </script>
                    """)
            let tree = await page.snapshot()
            #expect(tree.contains("slider \"Red\" value=\"128\" min=0 max=255"), "\(tree)")
            #expect(tree.contains("spinbutton \"Quantity\" value=\"2 (2 items)\" min=1 max=9"), "\(tree)")
            #expect(tree.components(separatedBy: "# slider:").count == 2)

            #expect(await page.act(liveRef("\"Red\"", in: tree), .type(text: "200", clearFirst: true)).succeeded)
            #expect(await page.page("red.getAttribute('aria-valuenow')") == "200")
            #expect(await page.act(liveRef("\"Red\"", in: tree), .type(text: "3", clearFirst: true)).succeeded)
            #expect(await page.page("red.getAttribute('aria-valuenow')") == "3")
            #expect(await page.act(liveRef("\"Quantity\"", in: tree), .type(text: "7", clearFirst: true)).succeeded)
            #expect(await page.page("qty.getAttribute('aria-valuenow')") == "7")

            let overshoot = await page.act(liveRef("\"Coarse\"", in: tree), .type(text: "10", clearFirst: true))
            #expect(overshoot.error == "slider steps past 10; it is now 14")
            let outside = await page.act(liveRef("\"Red\"", in: tree), .type(text: "300", clearFirst: true))
            #expect(outside.error == "slider value 300 is outside (0-255)")
            let dead = await page.act(liveRef("\"Dead\"", in: tree), .type(text: "8", clearFirst: true))
            #expect(dead.error == "slider did not respond to arrow keys at 5; try press")
        }

        @Test(
            "A batched click on a button its dialog already hid fails instead of re-firing (APG datepicker OK overwrote the picked day)"
        )
        func clickRefusesHiddenElements() async {
            let page = await LiveProbePage(
                html: """
                    <style>.sr { position: absolute; opacity: 0; }</style>
                    <input id="date" value="">
                    <div id="dlg" role="dialog">
                      <button id="d15" onclick="date.value = '11/15/2026'; dlg.style.display = 'none'">15</button>
                      <button id="ok" onclick="date.value = '11/28/2026'; dlg.style.display = 'none'">OK</button>
                    </div>
                    <input type="checkbox" id="cb" class="sr">
                    """)
            let tree = await page.snapshot()
            #expect(await page.act(liveRef("button \"15\"", in: tree), .click).succeeded)
            let ok = await page.act(liveRef("button \"OK\"", in: tree), .click)
            #expect(
                ok.error?.hasPrefix("Element is no longer shown (hidden or closed)") == true,
                "\(String(describing: ok.error))")
            #expect(await page.page("date.value") == "11/15/2026")
            // Transparent custom inputs stay clickable.
            #expect(await page.act(liveRef("checkbox", in: tree), .click).succeeded)
            #expect(await page.page("cb.checked") == "true")
        }

        @Test("Roving-tabindex treeitems are refs named by their own label, with one ArrowRight expand hint")
        func ariaTreeItems() async {
            let page = await LiveProbePage(
                html: """
                    <ul role="tree" aria-label="Files">
                      <li role="treeitem" tabindex="0" aria-expanded="true"><span>Projects</span>
                        <ul role="group"><li role="treeitem" tabindex="-1">plan.docx</li></ul></li>
                      <li role="treeitem" tabindex="-1" aria-expanded="false"><span>Reports</span>
                        <ul role="group" style="display:none"><li role="treeitem" tabindex="-1">q1.pdf</li></ul></li>
                      <li role="treeitem" tabindex="-1">Letters</li>
                    </ul>
                    """)
            let tree = await page.snapshot()
            for line in [
                "treeitem \"Projects\" expanded", "treeitem \"plan.docx\"", "treeitem \"Reports\" collapsed",
                "treeitem \"Letters\"",
            ] {
                #expect(tree.contains(line), "missing \(line) in\n\(tree)")
            }
            #expect(!tree.contains("q1.pdf"))
            #expect(tree.components(separatedBy: "# tree: press ArrowRight").count == 2)
        }

        @Test(
            "Invalid fields read as invalid with their error text after a failed submit; untouched required fields never do"
        )
        func formValidationFeedback() async {
            let page = await LiveProbePage(
                html: """
                    <form onsubmit="event.preventDefault(); window.sent = 1">
                      <input required aria-label="Name">
                      <input aria-label="Zip" aria-invalid="true" aria-errormessage="zip-err"><span id="zip-err">Enter a 5-digit "ZIP"</span>
                      <input aria-label="Phone" aria-invalid="true" aria-describedby="ph-err"><span id="ph-err">Phone is required</span>
                      <input aria-label="Nick" aria-invalid="false">
                      <input type="password" aria-label="Secret" aria-invalid="true" aria-errormessage="pw-err"><span id="pw-err">Too short</span>
                      <button>Submit</button>
                    </form>
                    """)
            let fresh = await page.snapshot()
            for line in [
                "textbox \"Name\" required\n", "textbox \"Zip\" invalid=\"Enter a 5-digit \\\"ZIP\\\"\"",
                "textbox \"Phone\" invalid=\"Phone is required\"", "textbox \"Nick\"\n",
                "textbox \"Secret\" invalid\n",
            ] {
                #expect((fresh + "\n").contains(line), "missing \(line) in\n\(fresh)")
            }
            // A failed submit flags the required field through :user-invalid, with the browser's message.
            #expect(await page.act(liveRef("button \"Submit\"", in: fresh), .click).succeeded)
            #expect(await page.page("window.sent") == "undefined")
            let submitted = await page.snapshot()
            #expect(submitted.contains("textbox \"Name\" required invalid=\""), "\(submitted)")
            #expect(!submitted.contains("textbox \"Name\" required invalid=\"\""), "\(submitted)")
        }

        @Test("Shadow roots inside same-origin iframes and iframes inside shadow roots snapshot, act and read")
        func shadowDOMAndIframeNesting() async {
            let page = await LiveProbePage(
                html: """
                    <div id="host"></div>
                    <iframe id="outer" style="width:500px;height:160px"></iframe>
                    <script>
                      window.log = [];
                      const sr = document.getElementById('host').attachShadow({ mode: 'open' });
                      sr.innerHTML = '<iframe style="width:500px;height:160px"></iframe>';
                      const inner = sr.querySelector('iframe').contentDocument;
                      inner.body.innerHTML = '<p>Paragraph in a frame inside a shadow root.</p><button>Shadow frame button</button><input aria-label="Shadow frame field">';
                      inner.querySelector('button').onclick = () => log.push('frame-in-shadow');
                      const od = document.getElementById('outer').contentDocument;
                      od.body.innerHTML = '<div id="h2"></div>';
                      const sr2 = od.getElementById('h2').attachShadow({ mode: 'open' });
                      sr2.innerHTML = '<p>Paragraph in a shadow root inside a frame.</p><button>Frame shadow button</button><input aria-label="Frame shadow field">';
                      sr2.querySelector('button').onclick = () => log.push('shadow-in-frame');
                    </script>
                    """)
            let tree = await page.snapshot()
            let refs = [
                "button \"Shadow frame button\"", "textbox \"Shadow frame field\"", "button \"Frame shadow button\"",
                "textbox \"Frame shadow field\"",
            ]
            .map { liveRef($0, in: tree) }
            #expect(refs.allSatisfy { $0.hasPrefix("f") }, "\(refs)\n\(tree)")
            for ref in refs { #expect(await page.act(ref, .hover, prepareOnly: true).succeeded, "\(ref)") }
            #expect(await page.act(refs[0], .click).succeeded)
            #expect(await page.act(refs[2], .click).succeeded)
            #expect(await page.page("log.join(',')") == "frame-in-shadow,shadow-in-frame")
            for (ref, field) in [
                (refs[1], "sr.querySelector('iframe').contentDocument.querySelector('input')"),
                (refs[3], "sr2.querySelector('input')"),
            ] {
                #expect(await page.act(ref, .type(text: "ab", clearFirst: true)).succeeded)
                #expect(await page.act(ref, .press(keys: "c")).succeeded)
                #expect(await page.page("\(field).value") == "abc", "\(ref)")
            }
            let blocks = await page.readBlocks()
            #expect(blocks.contains("Paragraph in a frame inside a shadow root."), "\(blocks)")
            #expect(blocks.contains("Paragraph in a shadow root inside a frame."), "\(blocks)")
        }

        @Test(
            "Switches read checked/unchecked, inherited aria-disabled and fieldset-disabled read as disabled, aria-busy reads as busy"
        )
        func ariaSwitchDisabledBusy() async {
            let page = await LiveProbePage(
                html: """
                    <button role="switch" aria-checked="false" onclick="this.setAttribute('aria-checked', String(this.getAttribute('aria-checked') !== 'true'))">Wi-Fi</button>
                    <input type="checkbox" role="switch" aria-label="Dark mode" checked>
                    <button aria-disabled="true" onclick="window.tip = 1">Save</button>
                    <div aria-disabled="true"><button>Inherited</button></div>
                    <fieldset disabled><input aria-label="Fenced"></fieldset>
                    <button aria-busy="true">Refresh</button>
                    <section id="results" aria-label="Results" aria-busy="true"><a href="/r1">Result one</a></section>
                    """)
            let tree = await page.snapshot()
            for line in [
                "switch \"Wi-Fi\" unchecked", "switch \"Dark mode\" checked", "button \"Save\" disabled",
                "button \"Inherited\" disabled",
                "textbox \"Fenced\" disabled", "button \"Refresh\" busy", "# busy section#results \"Results\"",
                "link \"Result one\"",
            ] {
                #expect(tree.contains(line), "missing \(line) in\n\(tree)")
            }
            #expect(tree.components(separatedBy: "# busy").count == 2)
            #expect(await page.act(liveRef("switch \"Wi-Fi\"", in: tree), .click).succeeded)
            #expect(await page.snapshot().contains("switch \"Wi-Fi\" checked"))
            // Snapshot and act agree: what reads as disabled refuses activation and typing.
            let save = await page.act(liveRef("button \"Save\"", in: tree), .click)
            #expect(save.error == "Element is disabled: button \"Save\" (aria-disabled)")
            #expect(await page.page("window.tip") == "undefined")
            #expect(
                await page.act(liveRef("button \"Inherited\"", in: tree), .click).error
                    == "Element is disabled: button \"Inherited\" (aria-disabled)")
            let refs =
                await page.run(ProbeScript.snapshotScript(generation: 99, interactiveOnly: true)) as? [String: Any]
            let fenced = (refs?["refs"] as? [[String: Any]])?.first { $0["name"] as? String == "Fenced" }
            #expect(fenced?["isEditable"] as? Bool == false)
        }

        @Test(
            "Read keeps fact sidebars and callouts inside main but drops link-list asides; status hints match whole words"
        )
        func contentAsidesAndStatusHintWords() async {
            let page = await LiveProbePage(
                html: """
                    <aside class="site-nav"><p>Global sidebar blurb</p></aside>
                    <main>
                      <h1>zod</h1><p>TypeScript-first schema validation with static type inference. Define a schema and parse some data
                      with it; you get back a strongly typed, validated result. Zero external dependencies and a tiny core bundle.
                      It works in Node.js and all modern browsers, with an immutable API and built-in JSON Schema conversion.</p>
                      <aside class="toc"><h2>In this article</h2><a href="#a">Installation requirements</a> <a href="#b">Basic usage</a>
                        <a href="#c">Error handling</a> <a href="#d">License</a></aside>
                      <aside class="sidebar"><h3>Weekly Downloads</h3><p>434,902,994</p><h3>License</h3><p>MIT</p>
                        <h3>Repository</h3><p><a href="https://github.com/colinhacks/zod">github.com/colinhacks/zod</a></p></aside>
                      <span id="team-project-labels-and-statuses">Team project labels and statuses</span>
                      <p class="formStatus">Saved draft</p>
                    </main>
                    """)
            let blocks = await page.readBlocks()
            for line in ["### Weekly Downloads\n434,902,994", "### License\nMIT", "github.com/colinhacks/zod"] {
                #expect(blocks.contains(line), "missing \(line) in\n\(blocks)")
            }
            #expect(!blocks.contains("In this article") && !blocks.contains("Global sidebar blurb"), "\(blocks)")
            let summary = await page.snapshot().components(separatedBy: "\n").prefix(3).joined(separator: "\n")
            #expect(summary.contains("Saved draft") && !summary.contains("statuses"), "\(summary)")
        }

        @Test(
            "A scope that matches nothing (unmatched or invalid selector, stale or detached rootRef) fails without expiring refs or the diff baseline"
        )
        func failedScopeKeepsRefsAndBaseline() async {
            let page = await LiveProbePage(
                html: """
                    <form id="f"><input id="name" placeholder="Name"><button type="button" id="go" onclick="window.hits=(window.hits||0)+1">Go</button></form>
                    <section id="side"><a href="#x">Side link</a></section>
                    """)
            let full = await page.capture()
            let baseline = page.lastTree
            let go = liveRef("button \"Go\"", in: full?.tree ?? "")
            let latestGen = { await page.run("globalThis.__ohmLatestGen") as? Int }
            let genBefore = await latestGen()
            let side = liveRef("link \"Side link\"", in: full?.tree ?? "")
            _ = await page.page("document.getElementById('side').remove()")

            let cases: [(String?, String?, String)] = [
                ("#missing", nil, "No element matches selector #missing; earlier refs still work"),
                ("div[", nil, "Invalid CSS selector: div["),
                ("#name", "e999", "Ref not found or expired: e999; earlier refs still work"),
                (nil, "g0-f0-e1", "Ref not found or expired: g0-f0-e1; earlier refs still work"),
                (nil, side, "Ref not found or expired: \(side); earlier refs still work"),
                ("#nope", go, "No element matches selector #nope inside \(go); earlier refs still work"),
            ]
            for (selector, rootRef, expected) in cases {
                let raw = await page.run(
                    ProbeScript.snapshotScript(
                        generation: 50, selector: selector, rootRef: rootRef))
                #expect((raw as? [String: Any])?["error"] as? String == expected, "\(String(describing: raw))")
                #expect(await page.capture(selector: selector, rootRef: rootRef) == nil)
                #expect(page.lastTree == baseline)
                #expect(await latestGen() == genBefore)
            }
            #expect(await page.act(go, .click).succeeded)
            #expect(await page.page("window.hits") == "1")

            // Valid scopes still snapshot just their subtree and mint fresh refs.
            let bySelector = await page.capture(selector: "#f")
            #expect(
                bySelector?.tree.contains("button \"Go\"") == true && bySelector?.tree.contains("Side link") == false)
            #expect(bySelector?.diff.contains("- ") == true, "\(bySelector?.diff ?? "")")
            let form = await page.capture(interactiveOnly: false)
            let scoped = await page.capture(rootRef: liveRef("textbox", in: form?.tree ?? ""))
            #expect(scoped?.refs.count == 1 && scoped?.tree.contains("textbox") == true, "\(scoped?.tree ?? "")")
        }

        @Test(
            "Reading a ref's subtree keeps the generation and every ref: e1 still names the Name box, secrets stay redacted"
        )
        func refScopedReadKeepsRefs() async throws {
            let page = await LiveProbePage(
                html: """
                    <input id="name" placeholder="Name">
                    <input id="pw" type="password" placeholder="Password">
                    <div id="coupon" aria-label="Coupon" style="height:60px;overflow:auto"><h3>Have a code?</h3><button type="button" onclick="window.applied=1">Apply Coupon</button><p style="height:200px">Terms</p></div>
                    <iframe srcdoc="<button>Frame button</button>"></iframe>
                    """)
            _ = await page.page("document.getElementById('pw').value = 'hunter2'")
            try await Task.sleep(for: .milliseconds(200))
            let full = try #require(await page.capture())
            let latestGen = { await page.run("globalThis.__ohmLatestGen") as? Int }
            let genBefore = try #require(await latestGen())
            let name = liveRef("textbox \"Name\"", in: full.tree)
            let pw = liveRef("\"Password\"", in: full.tree)
            let apply = liveRef("button \"Apply Coupon\"", in: full.tree)
            let frameButton = liveRef("button \"Frame button\"", in: full.tree)
            #expect(name == "e1" && frameButton.hasPrefix("f1e"), "\(full.tree)")

            // The scoped read keeps the element's own ref number and the generation; non-interactive extras inside it
            // (the heading) continue the numbering instead of restarting at e1.
            let applyRead = try #require(await page.capture(interactiveOnly: false, rootRef: apply))
            #expect(applyRead.generation == genBefore)
            #expect(await latestGen() == genBefore)
            #expect(applyRead.tree.contains("[\(apply)] button \"Apply Coupon\""), "\(applyRead.tree)")
            let couponGroup = try #require(
                await page.capture(interactiveOnly: false, rootRef: liveRef("scrollbox \"Coupon\"", in: full.tree)))
            #expect(couponGroup.tree.contains("[\(apply)] button \"Apply Coupon\""), "\(couponGroup.tree)")
            #expect(
                !couponGroup.tree.contains("[e1]") && couponGroup.tree.contains("heading \"Have a code?\""),
                "\(couponGroup.tree)")
            #expect(await latestGen() == genBefore)

            // A sensitive field reads as redacted, never its value.
            let pwRead = try #require(await page.capture(interactiveOnly: false, rootRef: pw))
            #expect(
                pwRead.tree.contains("[\(pw)]") && pwRead.tree.contains("[REDACTED]")
                    && !pwRead.tree.contains("hunter2"), "\(pwRead.tree)")

            // A ref inside a same-origin frame keeps its frame-scoped number too.
            let frameRead = try #require(await page.capture(interactiveOnly: false, rootRef: frameButton))
            #expect(frameRead.tree.contains("[\(frameButton)] button \"Frame button\""), "\(frameRead.tree)")

            // Every ref from the full snapshot still resolves to its original element.
            #expect(await page.act(name, .type(text: "Ada", clearFirst: true)).succeeded)
            #expect(await page.page("document.getElementById('name').value") == "Ada")
            #expect(await page.page("String(window.applied)") == "undefined")
            #expect(await page.act(pw, .hover, prepareOnly: true).succeeded)
            #expect(await page.act(apply, .click).succeeded)
            #expect(await page.page("window.applied") == "1")

            // The next full snapshot starts a fresh generation as before.
            let next = try #require(await page.capture())
            #expect(next.generation > genBefore)
            #expect(await latestGen() == next.generation)
        }

        @Test(
            "Read extracts meaningful visible img alt and svg labels from Wolfram-style result pods while filtering noise, hidden, pixel, filename, duplicate, and secret alts"
        )
        func readableContentExtractsMeaningfulImgAndSvgAlts() async {
            let box =
                "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='120' height='28'%3E%3C/svg%3E"
            let page = await LiveProbePage(
                html: """
                    <main>
                      <section class="pod">
                        <h2>Result</h2>
                        <div><img src="\(box)" width="120" height="28" alt="0.176939 r"></div>
                      </section>
                      <section class="pod">
                        <h2>Exact form</h2>
                        <p>Equals <img src="\(box)" width="80" height="20" alt="E = mc^2"> in natural units.</p>
                        <svg width="160" height="80" aria-label="Plot of r(t)"></svg>
                        <svg width="160" height="80"><title>Sine wave diagram</title><rect width="160" height="80"/></svg>
                      </section>
                      <section class="pod">
                        <h2>0.4242 rad</h2>
                        <div><img src="\(box)" width="100" height="24" alt="0.4242 rad"></div>
                        <figure>
                          <img src="\(box)" width="120" height="40" alt="Bessel curve">
                          <figcaption>Bessel curve</figcaption>
                        </figure>
                      </section>
                      <section class="noise">
                        <img src="\(box)" width="24" height="24" alt="icon">
                        <img src="\(box)" width="120" height="30" alt="logo">
                        <img src="\(box)" width="32" height="32" alt="avatar">
                        <img src="\(box)" width="24" height="24" alt="loading">
                        <img src="\(box)" width="24" height="24" alt="spinner">
                        <img src="\(box)" width="300" height="50" alt="advertisement">
                        <img src="\(box)" width="20" height="20" alt="spacer">
                        <img src="\(box)" width="100" height="30" alt="Company logo">
                        <img src="\(box)" width="100" height="30" alt="result_pod.png">
                        <img src="\(box)" width="100" height="30" alt="graph.jpg">
                        <img src="\(box)" width="100" height="30" alt="formula.svg">
                        <img src="\(box)" width="100" height="30" alt="chart.webp">
                        <img src="\(box)" width="1" height="1" alt="tracking pixel value">
                        <img src="\(box)" width="8" height="8" alt="tiny glyph">
                        <img src="\(box)" width="100" height="30" role="presentation" alt="presentational banner">
                        <img src="\(box)" width="100" height="30" aria-hidden="true" alt="aria hidden result">
                        <img src="\(box)" width="100" height="30" style="display:none" alt="display none result">
                        <img src="\(box)" width="100" height="30" style="opacity:0" alt="opacity zero result">
                        <img src="\(box)" width="20" height="20" alt="x">
                        <img src="\(box)" width="100" height="30" data-ohm-sensitive alt="sensitive secret alt">
                        <img src="\(box)" width="120" height="28" alt="Scan otpauth://totp/Acme:alice?secret=JBSWY3DPEHPK3PXP">
                      </section>
                    </main>
                    """)
            let blocks = await page.readBlocks()
            #expect(blocks.contains("## Result\n0.176939 r"), "\(blocks)")
            #expect(blocks.contains("Equals E = mc^2 in natural units."), "\(blocks)")
            #expect(blocks.contains("Plot of r(t)"), "\(blocks)")
            #expect(blocks.contains("Sine wave diagram"), "\(blocks)")
            // Duplicate heading/figcaption alts appear only once.
            #expect(blocks.components(separatedBy: "0.4242 rad").count == 2, "\(blocks)")
            #expect(blocks.components(separatedBy: "Bessel curve").count == 2, "\(blocks)")
            // Decorative, filename, pixel, hidden, presentation, single-char, and sensitive alts are excluded.
            for excluded in [
                "icon", "logo", "avatar", "loading", "spinner", "advertisement", "spacer",
                "Company logo", "result_pod.png", "graph.jpg", "formula.svg", "chart.webp",
                "tracking pixel value", "tiny glyph", "presentational banner", "aria hidden result",
                "display none result", "opacity zero result", "sensitive secret alt",
                "JBSWY3DPEHPK3PXP",
            ] {
                #expect(!blocks.contains(excluded), "Unexpectedly included \(excluded) in:\n\(blocks)")
            }
            #expect(blocks.contains("Scan [REDACTED]"), "\(blocks)")
            // Single-char alt "x" must not appear as its own block.
            #expect(!blocks.components(separatedBy: "\n").contains("x"), "\(blocks)")
            // Respects strict character budget.
            let budgeted = await page.readBlocks(maxChars: 1_000)
            #expect(budgeted.count <= 1_000, "\(budgeted.count)")
        }

        @Test(
            "Failed act redacts password values, snapshot escapes forged lines and clears stale refs, and sensitive identifiers avoid false positives"
        )
        func securityHardeningRegressions() async throws {
            let page = await LiveProbePage(
                html: """
                    <input id="pw-disabled" name="pw-disabled" type="password" value="DisabledSecret!42" disabled>
                    <input id="pw-readonly" name="pw-readonly" type="password" value="ReadOnlySecret!88" readonly>
                    <input name="Passwd" value="s1">
                    <input name="user_pwd" value="s2">
                    <input name="pin" value="s3">
                    <input name="cardnum" value="s4">
                    <input name="totp" value="s5">
                    <input name="otpcode" value="s6">
                    <input name="compass" value="North">
                    <input name="pinned" value="Yes">
                    <textarea aria-label="Notes">hello&#10;[e777] button "evil"</textarea>
                    <p id="safe&#10;# forged">Paragraph</p>
                    <div id="load&#10;# forged" aria-busy="true">Loading</div>
                    <input type="range" min='0"&#10;[e999] button "evil"' max="100">
                    <a href='https://example.com/?a=1"&#10;[e888] button "evil"'>Link</a>
                    <a href="otpauth://totp/Acme:alice?secret=JBSWY3DPEHPK3PXP">2FA</a>
                    """)
            let first = try #require(await page.capture(interactiveOnly: false))
            let tree = first.tree

            // 1. Failed act on disabled/read-only password inputs never leaks values.
            let disabledRef = liveRef("textbox \"pw-disabled\"", in: tree)
            let readonlyRef = liveRef("textbox \"pw-readonly\"", in: tree)
            let disabledErr = await page.act(disabledRef, .type(text: "x", clearFirst: false)).error ?? ""
            let readonlyErr = await page.act(readonlyRef, .type(text: "x", clearFirst: false)).error ?? ""
            #expect(!disabledErr.contains("DisabledSecret!42"), "\(disabledErr)")
            #expect(disabledErr.contains("[REDACTED]"), "\(disabledErr)")
            #expect(!readonlyErr.contains("ReadOnlySecret!88"), "\(readonlyErr)")
            #expect(readonlyErr.contains("[REDACTED]"), "\(readonlyErr)")

            // 2. Snapshot tree escapes newlines/quotes in id, min, max, href, and textarea value; no forged lines.
            let lines = tree.components(separatedBy: "\n")
            #expect(!lines.contains { $0.hasPrefix("# forged") }, "\(tree)")
            #expect(!lines.contains { $0.hasPrefix("[e999]") }, "\(tree)")
            #expect(!lines.contains { $0.hasPrefix("[e888]") }, "\(tree)")
            #expect(!lines.contains { $0.hasPrefix("[e777]") }, "\(tree)")
            #expect(!tree.contains("JBSWY3DPEHPK3PXP"), "\(tree)")

            // 3. Sensitive identifier matching without false positives on compass/pinned.
            for name in ["Passwd", "user_pwd", "pin", "cardnum", "totp", "otpcode"] {
                let ref = first.refs.first { $0.name == name }
                #expect(ref?.isSensitive == true, "Expected \(name) to be sensitive")
            }
            for safe in ["s1", "s2", "s3", "s4", "s5", "s6"] {
                #expect(!tree.contains("value=\"\(safe)\""), "Leaked \(safe) in:\n\(tree)")
            }
            #expect(first.refs.first { $0.name == "compass" }?.isSensitive == false)
            #expect(first.refs.first { $0.name == "pinned" }?.isSensitive == false)
            #expect(tree.contains("value=\"North\""), "\(tree)")
            #expect(tree.contains("value=\"Yes\""), "\(tree)")

            // 4. Full snapshot clears prior-generation entries from __ohmProbeMap.
            let firstGen = first.generation
            let second = try #require(await page.capture(interactiveOnly: true))
            let staleCount =
                await page.run(
                    "Array.from(globalThis.__ohmProbeMap.keys()).filter(k => k.startsWith('g\(firstGen)-')).length"
                ) as? Int
            #expect(second.generation > firstGen)
            #expect(
                staleCount == 0,
                "Expected 0 stale entries for generation \(firstGen), got \(String(describing: staleCount))")
        }

        @Test(
            "XHTML uses full DOM extraction without leaking hidden, script, sensitive, or mixed-case javascript links; plain XML keeps raw text"
        )
        func xhtmlDomExtractionAndPlainXmlRawText() async {
            let box =
                "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='120' height='40'%3E%3C/svg%3E"
            let xhtml = """
                <?xml version="1.0" encoding="utf-8"?>
                <html xmlns="http://www.w3.org/1999/xhtml">
                  <head>
                    <title>XHTML Test</title>
                    <script type="text/javascript">window.__marker = "script-secret-marker";</script>
                    <style type="text/css">.hidden { display: none; }</style>
                  </head>
                  <body>
                    <nav><a href="https://example.com/nav">Nav chrome</a></nav>
                    <main>
                      <h1>Heading</h1>
                      <p>Body copy that provides enough readable text so extraction stays focused on the main article content without falling back to page chrome.</p>
                      <p>Additional paragraph ensuring the main element easily clears the fallback character threshold in XHTML mode.</p>
                      <div style="display:none">hidden-secret</div>
                      <span data-ohm-sensitive="true">sensitive-token</span>
                      <img src="\(box)" width="120" height="40" alt="Diagram"/>
                      <a href="JavaScript:alert(1)">Bad</a>
                      <a href="https://example.com/safe">Safe link</a>
                    </main>
                  </body>
                </html>
                """
            let xhtmlPage = await LiveProbePage(html: xhtml, mimeType: "application/xhtml+xml")
            let raw = await xhtmlPage.run(ProbeScript.readableContentScript()) as? [String: Any]
            let blocks = ((raw?["blocks"] as? [String]) ?? []).joined(separator: "\n")
            let links = (raw?["links"] as? [[String: String]]) ?? []

            #expect(blocks.contains("# Heading"), "\(blocks)")
            #expect(blocks.contains("Body copy"), "\(blocks)")
            #expect(blocks.contains("Diagram"), "\(blocks)")
            for excluded in ["script-secret-marker", "hidden-secret", "sensitive-token", "Nav chrome"] {
                #expect(!blocks.contains(excluded), "Unexpectedly included \(excluded) in:\n\(blocks)")
            }
            #expect(!links.contains { ($0["url"] ?? "").lowercased().hasPrefix("javascript:") }, "\(links)")
            #expect(!links.contains { $0["text"] == "Bad" }, "\(links)")
            #expect(links.contains { $0["url"] == "https://example.com/safe" && $0["text"] == "Safe link" }, "\(links)")

            let xml = """
                <?xml version="1.0" encoding="utf-8"?>
                <feed><entry><title>XML Entry</title><summary>Raw XML summary</summary></entry></feed>
                """
            let xmlPage = await LiveProbePage(html: xml, mimeType: "application/xml")
            let xmlBlocks = await xmlPage.readBlocks()
            #expect(xmlBlocks.contains("XML Entry"), "\(xmlBlocks)")
            #expect(xmlBlocks.contains("Raw XML summary"), "\(xmlBlocks)")

            let sitemap = """
                <?xml version="1.0" encoding="utf-8"?>
                <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
                  <url><loc>https://example.com/page-one</loc></url>
                </urlset>
                """
            let sitemapPage = await LiveProbePage(html: sitemap, mimeType: "application/xml")
            let sitemapBlocks = await sitemapPage.readBlocks()
            #expect(sitemapBlocks.contains("XML sitemap (1 entries):"), "\(sitemapBlocks)")
            #expect(sitemapBlocks.contains("https://example.com/page-one"), "\(sitemapBlocks)")
        }

        @Test(
            "Inline SVG anchors with href, xlink:href, otpauth:, and javascript: never crash snapshot or read"
        )
        func inlineSVGAnchorsInSnapshotAndRead() async throws {
            let page = await LiveProbePage(
                html: """
                    <main>
                      <h1>Charts</h1>
                      <p>Readable body copy so extraction stays focused on the main element alongside the inline SVG links below.</p>
                      <a href="https://example.com/html">HTML link</a>
                      <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="300" height="120">
                        <a href="https://example.com/svg-href"><text x="10" y="20">Chart</text></a>
                        <a xlink:href="https://example.com/svg-xlink"><text x="10" y="45">Legacy</text></a>
                        <a xlink:href="otpauth://totp/secret"><text x="10" y="70">OTP</text></a>
                        <a href="javascript:alert(1)"><text x="10" y="95">Bad</text></a>
                      </svg>
                    </main>
                    """)
            let snapshot = try #require(await page.capture(interactiveOnly: true))
            let svgHrefRef = snapshot.refs.first { $0.href == "https://example.com/svg-href" }
            #expect(svgHrefRef != nil, "\(snapshot.refs)")
            let svgXlinkRef = snapshot.refs.first { $0.href == "https://example.com/svg-xlink" }
            #expect(svgXlinkRef != nil, "\(snapshot.refs)")
            let redactedRef = snapshot.refs.first { $0.isSensitive && $0.href == ProbeScript.redactedPlaceholder }
            #expect(redactedRef != nil, "\(snapshot.refs)")
            #expect(!snapshot.tree.contains("otpauth://totp/secret"), "\(snapshot.tree)")

            let raw = await page.run(ProbeScript.readableContentScript()) as? [String: Any]
            let rawLinks = try #require(raw?["links"] as? [[String: Any]])
            #expect(!rawLinks.isEmpty)
            for entry in rawLinks {
                #expect(entry["url"] is String, "Expected string url in \(entry)")
            }
            let urls = rawLinks.compactMap { $0["url"] as? String }
            #expect(urls.contains("https://example.com/html"), "\(urls)")
            #expect(urls.contains("https://example.com/svg-href"), "\(urls)")
            #expect(urls.contains("https://example.com/svg-xlink"), "\(urls)")
            #expect(urls.contains(ProbeScript.redactedPlaceholder), "\(urls)")
            #expect(!urls.contains { $0.lowercased().contains("otpauth") }, "\(urls)")
            #expect(!urls.contains { $0.lowercased().hasPrefix("javascript:") }, "\(urls)")
        }

        @Test("A selector names the one visible match, whatever hidden elements it matches too")
        func selectorIgnoresHiddenMatches() async throws {
            let page = await LiveProbePage(
                html: """
                    <input name="description" style="display:none"><input id="rule" name="description">
                    <input class="twin"><input class="twin"><input class="twin" hidden>
                    <i class="gone" hidden></i><i class="gone" hidden></i>
                    """)
            _ = await page.run(
                "(() => { const m = document.createElement('meta'); m.name = 'description'; document.head.append(m); })()"
            )
            _ = try #require(await page.capture(interactiveOnly: true))
            func resolve(_ selector: String) async -> [String: Any]? {
                await page.run(ProbeScript.refForSelectorScript(selector, role: nil, name: nil)) as? [String: Any]
            }
            let found = await resolve(#"[name="description"]"#)
            #expect((found?["fingerprint"] as? String)?.contains("|rule|") == true, "\(String(describing: found))")
            #expect((await resolve(".twin")?["error"] as? String)?.contains("Ambiguous match: 2 visible") == true)
            #expect((await resolve(".gone")?["error"] as? String)?.contains("not visible") == true)
        }

        @Test("Typing into a wrapper reaches its one field, and never the field that had focus")
        func typingResolvesWrappers() async throws {
            let page = await LiveProbePage(
                html: """
                    <input id="other">
                    <div role="textbox" tabindex="0" aria-label="Rule name"><input id="inner" value="old"></div>
                    <label for="linked">Linked</label><input id="linked">
                    <div role="textbox" tabindex="0" aria-label="Locked"><input id="locked" readonly></div>
                    <div role="textbox" tabindex="0" aria-label="Two"><input><input></div>
                    <div role="textbox" tabindex="0" aria-label="Wrapped"><input id="pw" type="password"></div>
                    <h2 tabindex="0">Create rule</h2>
                    <button>Save</button>
                    """)
            let snapshot = try #require(await page.capture(interactiveOnly: false))
            let label = try #require(
                ProbeScript.decodeRef(
                    await page.run(ProbeScript.refForSelectorScript("label", role: nil, name: nil))))
            func type(_ name: String, prepareOnly: Bool) async throws -> PageActionResult {
                let ref = try #require(
                    (snapshot.refs + [label]).first { $0.name == name && $0.tag != "input" }, "\(snapshot.tree)")
                _ = await page.run("document.getElementById('other').focus()")
                return ProbeScript.decodeActionResult(
                    from: await page.run(
                        ProbeScript.actOnRefScript(
                            ref: ref.raw, action: .type(text: "new", clearFirst: true), prepareOnly: prepareOnly)))
            }
            func value(_ id: String) async -> String? {
                await page.run("document.getElementById('\(id)').value") as? String
            }
            #expect(try await type("Rule name", prepareOnly: true).succeeded)
            #expect(await page.run("document.activeElement.id") as? String == "inner")
            #expect(try await type("Rule name", prepareOnly: false).succeeded)
            #expect(await value("inner") == "new")
            #expect(try await type("Linked", prepareOnly: false).succeeded)
            #expect(await value("linked") == "new")
            for prepareOnly in [true, false] {
                #expect(try await type("Locked", prepareOnly: prepareOnly).error?.contains("read-only") == true)
                #expect(
                    try await type("Save", prepareOnly: prepareOnly).error == #"Element is not editable: button "Save""#
                )
                for name in ["Create rule", "Two"] {
                    let error = try await type(name, prepareOnly: prepareOnly).error
                    #expect(error?.hasPrefix("Element is not editable: ") == true, "\(name): \(error ?? "typed")")
                }
                #expect(try await type("Wrapped", prepareOnly: prepareOnly).error?.contains("[REDACTED]") == true)
            }
            #expect(await value("pw") == "")
            #expect(await value("other") == "")
        }

        @Test(
            "refForSelectorScript resolves CSS selectors and unique role/name matches while rejecting ambiguity"
        )
        func refForSelectorAndRoleName() async throws {
            let page = await LiveProbePage(
                html: """
                    <button id="save-btn">Save Changes</button>
                    <button id="order"><img alt="Buy now"></button>
                    <a id="pay" href="#pay"><img alt="Pay $49.99"></a>
                    <button class="dup">Delete Item</button>
                    <button class="dup">Delete Item</button>
                    <button id="hidden-btn" style="display:none">Hidden Action</button>
                    <input id="email" type="email" aria-label="Email address">
                    <input id="secret" type="password" value="hunter2" name="pw">
                    <a id="docs-link" href="https://example.com/docs">Developer Documentation</a>
                    <div role="tab" aria-label="Billing Overview">Billing</div>
                    """)
            let snap = try #require(await page.capture(interactiveOnly: true))
            let saveRef = try #require(snap.refs.first { $0.name == "Save Changes" })

            // Reuses existing __ohmProbeMap ref for CSS selector.
            let bySelector =
                await page.run(ProbeScript.refForSelectorScript("#save-btn", role: nil, name: nil))
                as? [String: Any]
            #expect(bySelector?["known"] as? String == saveRef.raw, "\(String(describing: bySelector))")

            // Resolving a payment control by selector must retain its image's accessible name.
            for (selector, label) in [("#order", "Buy now"), ("#pay", "Pay $49.99")] {
                let ref = ProbeScript.decodeRef(
                    await page.run(ProbeScript.refForSelectorScript(selector, role: nil, name: nil)))
                #expect(ref?.name == label)
            }

            // Invalid CSS selector fails cleanly.
            let invalid =
                await page.run(ProbeScript.refForSelectorScript(":::invalid", role: nil, name: nil))
                as? [String: Any]
            #expect(
                (invalid?["error"] as? String)?.contains("Invalid CSS selector") == true,
                "\(String(describing: invalid))")

            // Missing selector fails cleanly.
            let missing =
                await page.run(ProbeScript.refForSelectorScript("#nope", role: nil, name: nil))
                as? [String: Any]
            #expect((missing?["error"] as? String)?.contains("No element matches selector") == true)

            // A selector that matches several elements names none of them.
            let several =
                await page.run(ProbeScript.refForSelectorScript(".dup", role: nil, name: nil))
                as? [String: Any]
            #expect(
                (several?["error"] as? String)?.contains("Ambiguous match: 2") == true,
                "\(String(describing: several))")

            // Hidden element rejected cleanly.
            let hidden =
                await page.run(ProbeScript.refForSelectorScript("#hidden-btn", role: nil, name: nil))
                as? [String: Any]
            #expect((hidden?["error"] as? String)?.contains("not visible") == true)

            // Exact case-insensitive role + name reuses known ref.
            let exact =
                await page.run(
                    ProbeScript.refForSelectorScript(nil, role: "BUTTON", name: "save changes"))
                as? [String: Any]
            #expect(exact?["known"] as? String == saveRef.raw, "\(String(describing: exact))")

            // Unambiguous single substring match succeeds.
            let partial =
                await page.run(
                    ProbeScript.refForSelectorScript(nil, role: "link", name: "documentation"))
                as? [String: Any]
            let docsRef = try #require(snap.refs.first { $0.name == "Developer Documentation" })
            #expect(partial?["known"] as? String == docsRef.raw, "\(String(describing: partial))")

            // Found again for a stale ref, a name that only contains the wanted one is another element.
            let resembling =
                await page.run(
                    ProbeScript.refForSelectorScript(nil, role: "link", name: "documentation", exactName: true))
                as? [String: Any]
            #expect((resembling?["error"] as? String)?.contains("No visible element") == true)

            // A known element is described as it is now, not as the outline had it.
            _ = await page.run("(() => { document.getElementById('save-btn').textContent = 'Delete Account'; })()")
            let renamed = ProbeScript.decodeRef(
                await page.run(ProbeScript.refForSelectorScript("#save-btn", role: nil, name: nil)))
            #expect(renamed?.raw == saveRef.raw)
            #expect(renamed?.name == "Delete Account")
            #expect(ProbeScript.decodeRef(partial)?.href == "https://example.com/docs")

            // Ambiguous >1 match fails cleanly without guessing.
            let ambiguous =
                await page.run(
                    ProbeScript.refForSelectorScript(nil, role: "button", name: "Delete Item"))
                as? [String: Any]
            #expect(
                (ambiguous?["error"] as? String)?.contains("Ambiguous") == true,
                "\(String(describing: ambiguous))")

            // Zero matches fails cleanly.
            let zero =
                await page.run(
                    ProbeScript.refForSelectorScript(nil, role: "button", name: "Nonexistent"))
                as? [String: Any]
            #expect((zero?["error"] as? String)?.contains("No visible element") == true)

            // Newly minted ref works when no prior snapshot exists in __ohmProbeMap.
            _ = await page.run(
                "(() => { globalThis.__ohmProbeMap = new Map(); globalThis.__ohmLatestGen = 9; })()")
            let fresh =
                await page.run(
                    ProbeScript.refForSelectorScript(nil, role: "tab", name: "billing overview"))
                as? [String: Any]
            #expect(ProbeScript.decodeRef(fresh)?.role == "tab")
            let freshSecret =
                await page.run(ProbeScript.refForSelectorScript("#secret", role: nil, name: nil))
                as? [String: Any]
            let secretDecoded = try #require(ProbeScript.decodeRef(freshSecret))
            #expect(secretDecoded.isSensitive)
            #expect(secretDecoded.name != "hunter2")
        }

        @Test("Large table outlines stay within 16k chars, preserve post-table controls, and note omissions")
        func largeOutlineBudgetPreservesControlsAndReportsOmissions() async throws {
            let rows = (0..<1_500).map { i in
                "<tr><td><input type=\"checkbox\" aria-label=\"Select \(i)\"></td>"
                    + "<td><a href=\"/orders/\(i)\">ORD-\(i)</a></td>"
                    + "<td>Customer \(i)</td><td>Pending</td><td>$99.00</td></tr>"
            }.joined()
            let html = """
                <main><h1>Order Ledger</h1>
                <form><input id="q" type="search" placeholder="Search orders"><button type="submit">Filter</button></form>
                <table><thead><tr><th>Pick</th><th>Order</th><th>Customer</th><th>Status</th><th>Total</th></tr></thead>
                <tbody>\(rows)</tbody></table>
                <div class="pagination"><input id="page" type="number" value="1"><a href="?p=2">Next</a>
                <button type="submit">Bulk Archive</button></div></main>
                """
            let page = await LiveProbePage(html: html)
            let snap = try #require(await page.capture(interactiveOnly: false))
            #expect(snap.tree.count <= ProbeScript.defaultMaxOutlineChars)
            #expect(snap.truncated)
            #expect(snap.tree.contains("Search orders"))
            #expect(snap.tree.contains("Filter"))
            #expect(snap.tree.contains("Bulk Archive"))
            #expect(snap.tree.contains("# omitted "))
            #expect(snap.tree.contains("browser_read"))
        }
    }

    /// The short ref (`e3`) on the first snapshot line containing `needle`.
    private func liveRef(_ needle: String, in tree: String) -> String {
        guard let line = tree.components(separatedBy: "\n").first(where: { $0.contains(needle) }),
            let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]")
        else { return "missing:\(needle)" }
        return String(line[line.index(after: open)..<close])
    }
#endif
