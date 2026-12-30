import Foundation
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserContentBlockingTests: XCTestCase {
    func testTurningOffOhmProtectionPreservesAnotherInstalledRuleList() async throws {
        let ohmIdentifier = "com.pauldavis.ohm.tests.owned-rules.\(UUID().uuidString)"
        let extensionIdentifier = "com.pauldavis.ohm.tests.extension-rules.\(UUID().uuidString)"
        let ohmRuleList = try await BrowserContentRuleListCompiler.compile(
            identifier: ohmIdentifier,
            source: blockingRuleSource(matching: "ohm-script\\.js$")
        )
        let extensionRuleList = try await BrowserContentRuleListCompiler.compile(
            identifier: extensionIdentifier,
            source: blockingRuleSource(matching: "extension-script\\.js$")
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-exact-rule-removal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            let documentURL = directory.appendingPathComponent("index.html")
            try Data(
                #"""
                <!doctype html><html><body>
                  <script src="ohm-script.js"></script>
                  <script src="extension-script.js"></script>
                </body></html>
                """#.utf8
            ).write(to: documentURL)
            try Data("window.ohmOwnedScriptLoaded = true;".utf8).write(
                to: directory.appendingPathComponent("ohm-script.js")
            )
            try Data("window.ohmExtensionScriptLoaded = true;".utf8).write(
                to: directory.appendingPathComponent("extension-script.js")
            )

            let space = try XCTUnwrap(SessionState.Seed.preview.spaces.first)
            let browser = BrowserStore.hostingPages(.preview)
            let opener = try XCTUnwrap(
                browser.openWebKitPage(in: space.id, for: try XCTUnwrap(space.tabs.first).id))
            defer { opener.core.release(keepingState: false) }
            let configuration = BrowserPageConfiguration.make(
                forProfile: space.profileID,
                websiteDataStore: .nonPersistent()
            )
            let page = try XCTUnwrap(
                browser.openWebKitPopup(
                    from: opener.webKit, configuration: configuration,
                    loading: URLRequest(url: try XCTUnwrap(URL(string: "about:blank")))
                ).map {
                    opened in
                    BrowserPage(
                        corePage: opened.core,
                        webKitPage: opened.webKit,
                        dialogPresenter: BrowserDialogPresenter(),
                        downloadCenter: BrowserDownloadCenter(),
                        permissionCenter: BrowserSitePermissionCenter(),
                        spaceID: space.id,
                        profileID: space.profileID,
                        spaceName: space.settings.name,
                        contentRuleList: ohmRuleList
                    )
                })
            defer { page.release(keepingState: false) }

            // The controller also holds a rule list Ohm did not install.
            for ruleList in [ohmRuleList, extensionRuleList] {
                page.webView.configuration.userContentController.add(ruleList)
            }

            page.applyContentBlocking(policy: .off, balancedRuleList: ohmRuleList)
            let startingNavigationCount = page.completedNavigationCount
            page.webView.loadFileURL(documentURL, allowingReadAccessTo: directory)
            try await waitForNavigation(after: startingNavigationCount, on: page)

            let ohmScriptLoaded =
                try await page.webView.evaluateJavaScript(
                    "window.ohmOwnedScriptLoaded === true"
                ) as? Bool
            let extensionScriptLoaded =
                try await page.webView.evaluateJavaScript(
                    "window.ohmExtensionScriptLoaded === true"
                ) as? Bool
            XCTAssertEqual(ohmScriptLoaded, true)
            XCTAssertEqual(extensionScriptLoaded, false)
        } catch {
            await BrowserContentRuleListCompiler.remove(identifier: ohmIdentifier)
            await BrowserContentRuleListCompiler.remove(identifier: extensionIdentifier)
            throw error
        }
        await BrowserContentRuleListCompiler.remove(identifier: ohmIdentifier)
        await BrowserContentRuleListCompiler.remove(identifier: extensionIdentifier)
    }

    func testFilterListUpdateSwapsRulesWithoutReloadingResidentPages() async throws {
        let documents = try TrackerDocuments()
        defer { documents.remove() }
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let firstGeneration = try await BrowserContentRuleListCompiler.compile(
            identifier: "com.pauldavis.ohm.tests.first-generation.\(UUID().uuidString)",
            source: blockingRuleSource(matching: "first-tracker\\.js$"),
            store: store.store
        )
        let secondGeneration = try await BrowserContentRuleListCompiler.compile(
            identifier: "com.pauldavis.ohm.tests.second-generation.\(UUID().uuidString)",
            source: blockingRuleSource(matching: "second-tracker\\.js$"),
            store: store.store
        )
        let provider = StubContentRuleListProvider(
            generations: [[firstGeneration], [secondGeneration]]
        )
        let activeTab = TabState.Seed.startPage()
        let backgroundTab = TabState.Seed.startPage()
        let space = contentBlockingSpace(
            name: "Protected",
            tabs: [activeTab, backgroundTab]
        )
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: backgroundTab.id],
            core: .hostingPages(contentRuleLists: provider))
        let pool = BrowserPagePool(browser: browser, workspaceKind: .private)
        defer {
            for tabID in pool.retainedTabIDs {
                pool.unloadPage(for: tabID)
            }
        }

        await pool.prepareContentBlocking()
        pool.select()
        let backgroundPage = try XCTUnwrap(pool.activePage)
        pool.present(tab: activeTab.id, in: space.id)
        let activePage = try XCTUnwrap(pool.activePage)
        XCTAssertFalse(activePage === backgroundPage)

        for page in [activePage, backgroundPage] {
            try await documents.load(into: page)
            let trackers = try await documents.trackerState(in: page)
            XCTAssertEqual(trackers, [false, true])
            try await documents.markSentinel(in: page)
        }
        let activeNavigationCount = activePage.completedNavigationCount
        let backgroundNavigationCount = backgroundPage.completedNavigationCount

        await pool.reloadContentBlocking()

        // The swap must reach both pages without disturbing either document.
        try await Task.sleep(for: .milliseconds(400))
        for (page, navigationCount) in [
            (activePage, activeNavigationCount),
            (backgroundPage, backgroundNavigationCount),
        ] {
            let keptSentinel = try await documents.hasSentinel(in: page)
            let trackers = try await documents.trackerState(in: page)
            XCTAssertEqual(page.completedNavigationCount, navigationCount)
            XCTAssertFalse(page.live.isLoading)
            XCTAssertTrue(keptSentinel)
            XCTAssertEqual(trackers, [false, true])
            XCTAssertEqual(page.isContentBlockingActive, true)
        }

        // The next navigation in each page is the one that answers to the new
        // rules: the first tracker is allowed again and the second is blocked.
        for page in [activePage, backgroundPage] {
            try await documents.load(into: page)
            let trackers = try await documents.trackerState(in: page)
            XCTAssertEqual(trackers, [true, false])
        }
    }

    func testScriptletsStayInstalledAcrossPagesOfOneSite() throws {
        var sources = ["https://a.example/one": "a();", "https://a.example/two": "a();", "https://b.example/": "b();"]
        let session = BrowserPageScriptletSession { _, document in
            DocumentScriptlets(page: sources[document.absoluteString] ?? "", isolated: "")
        }
        let controller = WKUserContentController()
        let before = WKUserScript(source: "before();", injectionTime: .atDocumentStart, forMainFrameOnly: false)
        controller.addUserScript(before)

        session.navigating(to: URL(string: "https://a.example/one")!, in: controller)
        let installed = try XCTUnwrap(controller.userScripts.last)
        XCTAssertEqual(installed.source, "a();")
        let after = WKUserScript(source: "after();", injectionTime: .atDocumentStart, forMainFrameOnly: false)
        controller.addUserScript(after)

        // The same scriptlets on another page of the site leave every script
        // where it was: none is removed and added again.
        session.navigating(to: URL(string: "https://a.example/two")!, in: controller)
        XCTAssertTrue(controller.userScripts.elementsEqual([before, installed, after], by: ===))

        // Another site's scriptlets replace the script, and the others stay.
        session.navigating(to: URL(string: "https://b.example/")!, in: controller)
        XCTAssertEqual(controller.userScripts.map(\.source), ["before();", "after();", "b();"])
        XCTAssertTrue(controller.userScripts.prefix(2).elementsEqual([before, after], by: ===))

        // A site without scriptlets removes the script.
        sources["https://b.example/"] = nil
        session.navigating(to: URL(string: "https://b.example/")!, in: controller)
        XCTAssertTrue(controller.userScripts.elementsEqual([before, after], by: ===))
    }

    func testFramesRunTheirHostsScriptletsUnderThePagesSite() throws {
        // The page's site decides whether a frame runs any, not the frame's.
        let session = BrowserPageScriptletSession { site, document in
            site.host() == "off.example"
                ? .none : DocumentScriptlets(page: "page('\(document.host()!)');", isolated: "isolated();")
        }
        let controller = WKUserContentController()
        let other = WKUserScript(source: "other();", injectionTime: .atDocumentStart, forMainFrameOnly: false)
        controller.addUserScript(other)
        let site = URL(string: "https://a.example/")!
        let frame = URL(string: "https://video.example/embed/1")!

        session.navigating(to: site, in: controller)
        let main = Array(controller.userScripts.dropFirst())
        XCTAssertEqual(main.map(\.isForMainFrameOnly), [true, true])
        session.navigatingFrame(to: frame, in: controller)
        session.navigatingFrame(to: URL(string: "https://video.example/embed/2")!, in: controller)
        let framed = Array(controller.userScripts.dropFirst(3))
        XCTAssertEqual(framed.map(\.isForMainFrameOnly), [false, false])
        XCTAssertTrue(framed.allSatisfy { $0.source.contains("location.hostname === 'video.example'") })

        // A navigation takes the frames' scripts away and leaves the rest.
        session.navigating(to: site, in: controller)
        XCTAssertTrue(controller.userScripts.elementsEqual([other] + main, by: ===))
        session.navigating(to: URL(string: "https://off.example/")!, in: controller)
        session.navigatingFrame(to: frame, in: controller)
        XCTAssertTrue(controller.userScripts.elementsEqual([other], by: ===))
    }

    func testScriptletsDifferingOnlyInUnicodeNormalizationReplaceTheScript() throws {
        // Swift's String equality holds these the same; JavaScript does not.
        let composed = "label('caf\u{00E9}');"
        let decomposed = "label('cafe\u{0301}');"
        var source = composed
        let session = BrowserPageScriptletSession { _, _ in DocumentScriptlets(page: source, isolated: "") }
        let controller = WKUserContentController()
        let url = URL(string: "https://a.example/")!

        session.navigating(to: url, in: controller)
        let first = try XCTUnwrap(controller.userScripts.first)
        source = decomposed
        session.navigating(to: url, in: controller)

        let second = try XCTUnwrap(controller.userScripts.first)
        XCTAssertEqual(controller.userScripts.count, 1)
        XCTAssertFalse(second === first)
        XCTAssertEqual(Array(second.source.utf8), Array(decomposed.utf8))
    }

    func testRuleListProviderSweepsOnlyItsOwnStaleLists() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let suffix = UUID().uuidString
        let kept = "app.ohm.browser.content-filter.kept-\(suffix)"
        let stale = [
            "app.ohm.browser.content-filter.stale-\(suffix)",
            "com.pauldavis.ohm.content-filter.stale-\(suffix)",
            "com.pauldavis.ohm.content-blocking.stale-\(suffix)",
        ]
        let foreign = "com.example.extension.rules-\(suffix)"
        for identifier in [kept, foreign] + stale {
            _ = try await BrowserContentRuleListCompiler.compile(
                identifier: identifier, source: blockingRuleSource(matching: "tracker\\.js$"), store: store.store)
        }
        let core = OhmKernel()
        core.state.contentRuleLists = ContentRuleListSet(identifiers: [kept])
        let provider = BrowserContentRuleListProvider(core: core, ruleListStore: store.store)

        let lists = try await provider.balancedRuleLists()

        XCTAssertEqual(lists.map(\.identifier), [kept])
        await provider.staleCleanupTask?.value
        let available = await store.availableIdentifiers()
        XCTAssertEqual(Set(available), [kept, foreign])
    }

    func testCosmeticSurveyCoversNestedAdditionsAndKeepsBackoffAcrossRoutes() async throws {
        let web = try await surveyPage()

        // Advance the bridge clock without waiting for real observer rests or idle periods.
        let result = try await web.callAsyncJavaScript(
            """
            \(Self.bridgeClock)
            const iterator = document.createNodeIterator.bind(document);
            document.createNodeIterator = (root, ...args) => {
              walks.push(root.tagName);
              return iterator(root, ...args);
            };
            \(BrowserCosmeticFilterContentBridge.source)
            const immediate = asks.length === 1 && asks[0].first;
            await advance(250);
            const retried = asks.length === 2 && asks[1].first && asks[1].retry;
            globalThis.__ohmCosmetics.apply({ blocks: true });
            const deferred = walks.length === 0;
            await advance(0);
            walks.length = 0;
            const parent = document.createElement("section"), child = document.createElement("article");
            document.body.append(parent);
            parent.append(child);
            child.innerHTML = '<div class="nested"></div>';
            await advance(1000);
            const nested = walks.join() === "SECTION" && asks.at(-1).classes.includes("nested");
            for (let i = 0; i < 16; i++) {
              child.className = "name" + i;
              await advance(2000);
            }
            walks.length = 0;
            history.pushState({}, "", "/next");
            history.replaceState({}, "", "/last");
            if (!window.navigation) window.dispatchEvent(new Event("hashchange"));
            await advance(200);
            const before = asks.length;
            child.className = "route";
            await advance(300);
            const backedOff = walks.length === 0 && asks.length === before;
            await advance(2000);
            const refreshed = walks.join() === "HTML" && asks.at(-1).classes.includes("route");
            for (let i = 0; i < 10; i++) child.id = "burst" + i;
            await advance(100);
            child.className = "late-ad";
            await advance(4000);
            const trailing = asks.at(-1).classes.includes("late-ad");
            child.id = "later-ad";
            await advance(2000);
            const late = asks.at(-1).ids.includes("later-ad");
            return { immediate, retried, deferred, nested, backedOff, refreshed, trailing, late };
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let checks = try XCTUnwrap(result as? [String: Bool])
        for key in ["immediate", "retried", "deferred", "nested", "backedOff", "refreshed", "trailing", "late"] {
            XCTAssertEqual(checks[key], true, key)
        }
    }

    /// A web page for `bridgeClock`'s bridge to run in.
    private func surveyPage() async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.loadSimulatedRequest(
            URLRequest(url: URL(string: "https://survey.ohm.test/")!),
            responseHTML: "<!doctype html><main id='start'></main>")
        for _ in 0..<100 {
            if !web.isLoading, web.url != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        return web
    }

    /// Runs the cosmetic bridge on a clock `advance` moves, in place of the
    /// page's own, with the messages it posts in `asks`.
    private static let bridgeClock = """
        let now = 0, serial = 0;
        const performance = { now: () => now };
        const timers = new Map(), asks = [], walks = [];
        const setTimeout = (run, delay = 0) => {
          timers.set(++serial, { run, at: now + delay });
          return serial;
        };
        const clearTimeout = id => timers.delete(id);
        const cancelIdleCallback = clearTimeout;
        const globalThis = {
          navigation: window.navigation,
          requestIdleCallback: run => setTimeout(run),
          webkit: { messageHandlers: { ohmCosmetics: { postMessage: message => asks.push(message) } } }
        };
        globalThis.top = globalThis;
        const advance = async duration => {
          await Promise.resolve();
          const until = now + duration;
          for (;;) {
            const [id, task] = [...timers].sort((a, b) => a[1].at - b[1].at)[0] || [];
            if (!task || task.at > until) break;
            timers.delete(id);
            now = task.at;
            task.run();
            await Promise.resolve();
          }
          now = until;
        };
        """

    func testCosmeticBridgeOutlivesBadFiltersBusyPagesAndBlockingTurnedOff() async throws {
        let web = try await surveyPage()
        let result = try await web.callAsyncJavaScript(
            """
            \(Self.bridgeClock)
            const busy = async count => {
              for (let i = 0; i < count; i++) main.id = "busy" + serial + i;
              await advance(10);
            };
            const main = document.querySelector("main");
            main.innerHTML = '<p class="ad">Ad</p><p class="late">Late</p>';
            const shows = name => getComputedStyle(document.querySelector("." + name)).display !== "none";
            const filter = (...selector) => JSON.stringify({ selector });
            \(BrowserCosmeticFilterContentBridge.source)
            const bridge = globalThis.__ohmCosmetics;

            // Filters that can't run cost neither the others nor the survey.
            bridge.apply({
              blocks: true, style: "p:has-text(x){display:none!important}\\n.ad{display:none!important}",
              procedural: ["null", '{"selector":7}', "{", filter({ type: "css-selector", arg: ".late" })]
            });
            await advance(1000);
            const survived = !shows("ad") && !shows("late") && asks.some(ask => ask.classes.includes("ad"));

            // A page that takes the sheet away and shows an ad again while its
            // changes outrun the observer has both put right before it calms down.
            await busy(8);
            document.adoptedStyleSheets = [];
            document.querySelector(".late").style.display = "";
            const undone = shows("ad") && shows("late");
            await advance(800);
            const restored = !shows("ad") && !shows("late");

            // One whose changes bring ads is looked at again within the first rest.
            bridge.apply({ blocks: true, style: ".brought{display:none!important}" });
            for (let i = 0; i < 4; i++) { await advance(1600); await busy(8); }
            main.className = "feed-ad";
            await advance(1700);
            const prompt = asks.at(-1).classes.includes("feed-ad");

            // Blocking off stops the document, and back on starts it again.
            bridge.apply({ blocks: false });
            main.className = "while-off";
            await advance(5000);
            const quiet = !asks.some(ask => ask.classes.includes("while-off"));
            bridge.refresh();
            const asked = asks.at(-1).first && asks.at(-1).retry;
            bridge.apply({ blocks: true });
            await advance(1000);
            const restarted = asks.some(ask => ask.classes.includes("while-off"));
            return { survived, undone, restored, prompt, quiet, asked, restarted };
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let checks = try XCTUnwrap(result as? [String: Bool])
        for key in ["survived", "undone", "restored", "prompt", "quiet", "asked", "restarted"] {
            XCTAssertEqual(checks[key], true, key)
        }
    }

    func testCosmeticPickerInstallsOnDemandAndKeepsTheRightClickedTarget() async throws {
        typealias Bridge = BrowserCosmeticFilterContentBridge
        let canonical = ContentBridge.cosmeticFilter.script().source
        XCTAssertGreaterThan(canonical.utf8.count - Bridge.source.utf8.count, 20_000)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        let web = WKWebView(frame: .zero, configuration: configuration)
        let session = BrowserCosmeticFilterSession(
            webView: web, core: OhmKernel(), spaceID: UUID(), picker: BrowserElementPicker())
        _ = Bridge.install(in: controller, receive: session.receive)
        // Run the full script as the desktop shell does, in a separate world.
        controller.add(
            BrowserScriptMessageProxy { _ in }, contentWorld: .defaultClient, name: Bridge.messageHandlerName)
        controller.addUserScript(
            WKUserScript(
                source: canonical, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))

        func loadPage(_ path: String) async throws {
            let url = try XCTUnwrap(URL(string: "https://picker.ohm.test/\(path)"))
            web.loadSimulatedRequest(
                URLRequest(url: url),
                responseHTML: "<!doctype html><button id='promo'>Offer</button><aside hidden id='ad'>Ad</aside>")
            for _ in 0..<100 {
                if !web.isLoading, web.url == url { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            throw ContentBlockingTestError.navigationTimedOut
        }

        try await loadPage("pick")
        let desktop = try await web.callAsyncJavaScript(
            """
            const started = __ohmCosmetics.pick({});
            __ohmCosmetics.command("done");
            return started;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        XCTAssertEqual(desktop as? Bool, true)

        // Record which element the picker consults on its first frame, even
        // though an offscreen web view may never get an animation frame.
        let eager = try await web.callAsyncJavaScript(
            """
            const target = document.querySelector("#promo");
            target.getBoundingClientRect = () => { window.pickedTarget = target.id; return new DOMRect(); };
            window.requestAnimationFrame = run => { run(); return 1; };
            target.dispatchEvent(new MouseEvent("contextmenu", { bubbles: true }));
            return __ohmCosmetics.pick({});
            """, arguments: [:], in: nil, contentWorld: Bridge.contentWorld)
        XCTAssertEqual(eager as? Bool, false)
        let started = await session.pickElement(fromContextMenu: true)
        XCTAssertTrue(started)
        let target = try await web.callAsyncJavaScript(
            "return window.pickedTarget;", arguments: [:], in: nil, contentWorld: Bridge.contentWorld)
        XCTAssertEqual(target as? String, "promo")
        let duplicate = await session.pickElement(fromContextMenu: false)
        XCTAssertFalse(duplicate)

        // Either hidden-element action can be the first request in a new document.
        try await loadPage("describe")
        let descriptions = await session.describe(["#promo", "#missing"])
        XCTAssertEqual(descriptions["#promo"]?.words, "Offer")
        XCTAssertNil(descriptions["#missing"])

        try await loadPage("reveal")
        let revealed = await session.reveal(["#ad"])
        XCTAssertFalse(revealed)
        let visible = await session.reveal(["#promo"])
        XCTAssertTrue(visible)
        let restarted = await session.pickElement(fromContextMenu: false)
        XCTAssertTrue(restarted)
    }

    func testCosmeticSessionReadsBridgeMessagesAndSkipsEmptyBatches() async {
        let picker = BrowserElementPicker()
        var answered: [ObjectIdentifier] = []
        let retryAsked = expectation(description: "Answered cold-start retry")
        let asked = expectation(description: "Answered every batch that asks")
        asked.expectedFulfillmentCount = 4
        var awaitingRetry = false
        let core = OhmKernel()
        // Off, so each ask is answered at once rather than once the filter compiles.
        _ = try? core.send(SetContentBlocking(isOn: false))
        let session = BrowserCosmeticFilterSession(
            core: core, spaceID: UUID(), picker: picker,
            siteURL: { URL(string: "https://site.example/") },
            evaluate: { _, _, frame in
                answered.append(ObjectIdentifier(frame.handle))
                if awaitingRetry {
                    awaitingRetry = false
                    retryAsked.fulfill()
                } else {
                    asked.fulfill()
                }
                return true
            })
        let url = "https://site.example/"
        func frame(main: Bool = false) -> BrowserContentFrame {
            BrowserContentFrame(
                isMainFrame: main, securityProtocol: "https", host: "site.example", port: 443, handle: NSObject())
        }

        // The top document's picker reports update the bar and get no answer.
        let top = frame(main: true)
        session.receive(["url": url, "picker": ["active": true, "hidden": 1, "canRedo": true]], from: top)
        XCTAssertTrue(picker.isActive)
        XCTAssertEqual(picker.hiddenCount, 1)
        XCTAssertTrue(picker.canRedo)

        // A number where a boolean belongs rejects the report, as JSON decoding would.
        session.receive(["url": url, "picker": ["active": true, "hidden": 2, "canRedo": 1]], from: top)
        XCTAssertEqual(picker.hiddenCount, 1)

        // What the person hides is kept as a rule for the site, and undoing it takes the rule back.
        let hidden = BrowserBlockedElements(core: core, pageURL: URL(string: url))
        session.receive(["url": url, "block": "#promo"], from: top)
        session.receive(["url": url, "block": "#other"], from: top)
        XCTAssertEqual(hidden.selectors, ["#promo", "#other"])
        session.receive(["url": url, "unblock": "#other"], from: top)
        XCTAssertEqual(hidden.selectors, ["#promo"])

        // A message with a field of the wrong type gets no answer.
        let image = ["kind": "image", "url": "https://ads.example/a.png"]
        session.receive(["url": url, "first": 1, "classes": ["ad"]], from: frame())
        session.receive(["url": url, "first": true, "retry": 1, "classes": ["ad"]], from: frame())
        session.receive(["url": url, "classes": "ad"], from: frame())
        session.receive(["url": url, "ids": ["sponsor"], "block": 123], from: frame())
        session.receive(["url": url, "resources": [image, "https://ads.example/b.png"]], from: frame())
        session.receive(["url": url, "resources": [["kind": 1, "url": "https://ads.example/b.png"]]], from: frame())

        // A later batch that names nothing the core could hide, and a message
        // without a document, get no answer.
        let unknown = ["kind": "unknown", "url": "https://ads.example/a.js"]
        session.receive(["url": url, "first": false, "classes": [], "ids": [], "resources": []], from: frame())
        session.receive(["url": url, "resources": [unknown]], from: frame())
        session.receive(["first": true, "classes": ["ad"]], from: frame())

        // A cold-start retry from the same top document keeps the active picker
        // while still asking; a fresh top document ends it and supersedes any
        // in-flight answer from the previous document.
        let retryTop = frame(main: true)
        awaitingRetry = true
        session.receive(
            ["url": url, "first": true, "retry": true, "classes": [], "ids": [], "resources": []], from: retryTop)
        XCTAssertTrue(picker.isActive)
        await fulfillment(of: [retryAsked], timeout: 5)
        session.receive(["url": url, "first": true, "classes": [], "ids": [], "resources": []], from: top)
        XCTAssertFalse(picker.isActive)
        let classes = frame()
        let ids = frame()
        let resources = frame()
        session.receive(["url": url, "classes": ["ad-banner"]], from: classes)
        session.receive(["url": url, "ids": ["sponsor"], "block": NSNull()], from: ids)
        session.receive(["url": url, "resources": [unknown, image]], from: resources)

        await fulfillment(of: [asked], timeout: 5)
        XCTAssertEqual(
            Set(answered), Set([retryTop, top, classes, ids, resources].map { ObjectIdentifier($0.handle) }))
    }

    /// Reddit moves from post to post in one document, so an answer still under
    /// way as its address changes is for a document that is still there.
    func testCosmeticAnswersReachADocumentWhoseAddressChangedAndHearWhenBlockingReturns() async throws {
        let core = OhmKernel()
        // Off, so each ask is answered at once rather than once the filter compiles.
        _ = try core.send(SetContentBlocking(isOn: false))
        var address = "https://www.reddit.com/"
        var evaluated: [String] = []
        let session = BrowserCosmeticFilterSession(
            core: core, spaceID: UUID(), picker: BrowserElementPicker(), siteURL: { URL(string: address) },
            evaluate: { body, _, _ in
                evaluated.append(body)
                return true
            })
        let top = BrowserContentFrame(
            isMainFrame: true, securityProtocol: "https", host: "www.reddit.com", port: 443, handle: NSObject())
        func ask(first: Bool = false, _ name: String) {
            session.receive(["url": address, "first": first, "documentID": "1-2-3-4", "classes": [name]], from: top)
        }
        func evaluations(reach count: Int) async throws {
            for _ in 0..<200 where evaluated.count < count { try await Task.sleep(for: .milliseconds(10)) }
        }

        ask(first: true, "feed")
        try await evaluations(reach: 1)
        // The second waits behind the first; both outlast the move to a post.
        ask("promoted")
        ask("sidebar")
        address = "https://www.reddit.com/r/test/comments/1/"
        try await evaluations(reach: 3)
        XCTAssertEqual(evaluated, Array(repeating: BrowserCosmeticFilterContentBridge.applyBody, count: 3))

        // An answer about a site the page left goes nowhere.
        ask("other")
        address = "https://elsewhere.example/"
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(evaluated.count, 3)

        _ = try core.send(SetContentBlocking(isOn: true))
        try await evaluations(reach: 4)
        XCTAssertEqual(evaluated.last, BrowserCosmeticFilterContentBridge.refreshBody)
    }

    /// WebKit refuses a whole list for one rule it can't read, and the filter
    /// lists hold tens of thousands.
    func testOneRefusedRuleCostsNeitherItsListNorTheOthers() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let documents = try TrackerDocuments()
        defer { documents.remove() }
        func rule(_ filter: String, _ action: String = "block") -> String {
            #"{"trigger":{"url-filter":"\#(filter)"},"action":{"type":"\#(action)"}}"#
        }
        let harmless = (0..<40).map { rule("harmless-\($0)") }
        let around = [
            rule("(unclosed"), rule("tracker"), rule("a{2,3}"), rule("first-", "ignore-previous-rules"),
        ]
        let sources = [
            "first": "[" + rule("first-tracker") + "]",
            "refused": "[" + (harmless + around).joined(separator: ",") + "]",
        ]
        let compiler = BrowserContentRuleListCompilerAdapter()
        func compiled(_ identifiers: [String]) async throws -> [WKContentRuleList] {
            try await compiler.compile(
                identifiers: identifiers,
                source: { identifier in
                    guard let source = sources[identifier] else {
                        throw ContentBlockingTestError.unavailableRuleListStore
                    }
                    return source
                }, store: store.store)
        }

        let lists = try await compiled(["missing", "refused", "first"])
        XCTAssertEqual(lists.map(\.identifier), ["refused", "first"])
        let available = await store.availableIdentifiers()
        XCTAssertEqual(Set(available), ["refused", "first"])
        do {
            _ = try await compiled(["missing"])
            XCTFail("Lists that all fail must say so.")
        } catch {}

        // The rules around the refused ones still block, the exception last.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(lists[0])
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.loadFileURL(documents.documentURL, allowingReadAccessTo: documents.directory)
        try await finishLoading(web)
        let loaded = try await web.evaluateJavaScript(
            "[window.ohmFirstTrackerLoaded === true, window.ohmSecondTrackerLoaded === true]")
        XCTAssertEqual(loaded as? [Bool], [true, false])
    }

    func testRulesFollowTheCoreAloneAndReachAPageThatLoadedBeforeTheFirst() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let documents = try TrackerDocuments()
        defer { documents.remove() }
        // Not named as Ohm's own, which the provider would sweep before the core names them.
        let identifiers = ["first", "second"].map { "app.ohm.tests.\($0)-\(UUID().uuidString)" }
        for (identifier, tracker) in zip(identifiers, ["first", "second"]) {
            _ = try await BrowserContentRuleListCompiler.compile(
                identifier: identifier, source: blockingRuleSource(matching: "\(tracker)-tracker\\.js$"),
                store: store.store)
        }
        let core = OhmKernel()
        core.state.contentRuleLists = ContentRuleListSet(identifiers: [])
        let rules = WebKitContentRules(provider: BrowserContentRuleListProvider(core: core, ruleListStore: store.store))
        await rules.prepare()
        XCTAssertEqual(rules.balancedRuleLists?.count, 0)

        // The page loads, and is given what there is, before the core has any rules.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.loadFileURL(documents.documentURL, allowingReadAccessTo: documents.directory)
        try await finishLoading(web)
        let session = BrowserPageContentRuleSession(ruleLists: [], additionalRuleList: nil)
        func apply() {
            session.apply(
                policy: .balanced, balancedRuleLists: rules.balancedRuleLists ?? [], to: web, reloadsImmediately: false)
        }
        func trackers() async throws -> [Bool]? {
            try await finishLoading(web)
            return try await web.evaluateJavaScript(
                "[window.ohmFirstTrackerLoaded === true, window.ohmSecondTrackerLoaded === true]") as? [Bool]
        }
        apply()

        // Each set the core announces compiles with no window asking for it.
        for (identifier, expected) in zip(identifiers, [[false, true], [false, true]]) {
            core.state.contentRuleLists = ContentRuleListSet(identifiers: [identifier])
            for _ in 0..<200 where rules.balancedRuleLists?.map(\.identifier) != [identifier] {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(rules.balancedRuleLists?.map(\.identifier), [identifier])
            // The first rules load the page again; later ones leave it alone.
            apply()
            try await Task.sleep(for: .milliseconds(100))
            let state = try await trackers()
            XCTAssertEqual(state, expected)
        }
    }

    private func finishLoading(_ web: WKWebView) async throws {
        for _ in 0..<200 {
            if !web.isLoading, web.url != nil { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ContentBlockingTestError.navigationTimedOut
    }

    func testCosmeticSessionSendsNoAnswerWhileTheFilterCompiles() {
        func answer(blocks: Bool = true, style: String = "", pending: Bool = false) -> CosmeticFilters {
            CosmeticFilters(blocks: blocks, style: style, procedural: [], collapse: [], pending: pending)
        }
        typealias Session = BrowserCosmeticFilterSession

        // A pending first ask gets no reply so its first-ask retry goes again;
        // a pending later ask gets `pending: true` so the bridge re-surveys
        // once the rebuilt filter is ready.
        XCTAssertNil(Session.reply(to: answer(pending: true), first: true))
        let pendingLater = Session.reply(to: answer(pending: true), first: false)
        XCTAssertEqual(pendingLater?["blocks"] as? Bool, true)
        XCTAssertEqual(pendingLater?["pending"] as? Bool, true)

        // A blocking document's first answer always goes back; a later one
        // only with something new to hide.
        XCTAssertEqual(Session.reply(to: answer(), first: true)?["blocks"] as? Bool, true)
        XCTAssertNil(Session.reply(to: answer(), first: false))
        let style = ".ad{display:none!important}\n"
        XCTAssertEqual(Session.reply(to: answer(style: style), first: false)?["style"] as? String, style)

        // A page that blocks nothing hears so, which stops its bridge.
        XCTAssertEqual(Session.reply(to: .none, first: false)?["blocks"] as? Bool, false)
    }

    func testWebKitContentRulesKeepsActiveRulesOnInvalidateAndDiscardsStaleCompilation() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let first = try await BrowserContentRuleListCompiler.compile(
            identifier: "app.ohm.browser.content-filter.first-\(UUID().uuidString)",
            source: blockingRuleSource(matching: "first\\.js$"),
            store: store.store
        )
        let stale = try await BrowserContentRuleListCompiler.compile(
            identifier: "app.ohm.browser.content-filter.stale-\(UUID().uuidString)",
            source: blockingRuleSource(matching: "stale\\.js$"),
            store: store.store
        )
        let current = try await BrowserContentRuleListCompiler.compile(
            identifier: "app.ohm.browser.content-filter.current-\(UUID().uuidString)",
            source: blockingRuleSource(matching: "current\\.js$"),
            store: store.store
        )

        var gate: CheckedContinuation<Void, Never>?
        var callCount = 0
        let provider = GatedContentRuleListProvider {
            callCount += 1
            if callCount == 1 { return [first] }
            if callCount == 2 {
                await withCheckedContinuation { continuation in gate = continuation }
                return [stale]
            }
            return [current]
        }
        let rules = WebKitContentRules(provider: provider)

        await rules.prepare()
        XCTAssertEqual(rules.balancedRuleLists?.map(\.identifier), [first.identifier])

        // Invalidation leaves active rules in force while the replacement compiles.
        rules.invalidate()
        XCTAssertEqual(rules.balancedRuleLists?.map(\.identifier), [first.identifier])

        let prepareTask = Task { await rules.prepare() }
        for _ in 0..<200 where gate == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let resumeGate = try XCTUnwrap(gate, "invalidate() must trigger a replacement prepare()")

        // A second invalidation mid-compile makes the in-flight result stale.
        rules.invalidate()
        resumeGate.resume()
        await prepareTask.value

        XCTAssertEqual(callCount, 3)
        XCTAssertEqual(rules.balancedRuleLists?.map(\.identifier), [current.identifier])
    }

    func testConcurrentPreparesCoalesceAndClearErrorsAfterRetry() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let compiled = try await BrowserContentRuleListCompiler.compile(
            identifier: "app.ohm.browser.content-filter.coalesce-\(UUID().uuidString)",
            source: blockingRuleSource(matching: "coalesce\\.js$"),
            store: store.store
        )

        var released = false
        var gates: [CheckedContinuation<Void, Never>] = []
        var callCount = 0
        let provider = GatedContentRuleListProvider {
            callCount += 1
            let currentCall = callCount
            if !released {
                await withCheckedContinuation { continuation in gates.append(continuation) }
            }
            if currentCall == 1 {
                throw ContentBlockingTestError.unavailableRuleListStore
            }
            return [compiled]
        }
        let rules = WebKitContentRules(provider: provider)

        // Two concurrent callers on the same generation share one compile.
        let firstA = Task { await rules.prepare() }
        let firstB = Task { await rules.prepare() }
        for _ in 0..<200 where gates.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(gates.isEmpty, "prepare() must invoke provider")
        // Open the gate before resuming so any late duplicate call returns
        // immediately and fails cleanly on the call-count assertion.
        released = true
        for continuation in gates { continuation.resume() }
        gates.removeAll()
        await firstA.value
        await firstB.value
        XCTAssertEqual(callCount, 1)
        XCTAssertNotNil(rules.errorDescription)

        // A subsequent retry shares one compile and clears the prior error.
        released = false
        let retryA = Task { await rules.prepare() }
        let retryB = Task { await rules.prepare() }
        for _ in 0..<200 where gates.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(gates.isEmpty, "retry prepare() must invoke provider")
        released = true
        for continuation in gates { continuation.resume() }
        gates.removeAll()
        await retryA.value
        await retryB.value
        XCTAssertEqual(callCount, 2)
        XCTAssertNil(rules.errorDescription)
        XCTAssertEqual(rules.balancedRuleLists?.map(\.identifier), [compiled.identifier])
    }

    func testPagesWaitForTheFirstRulesOnlyUntilTheLimit() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let compiled = try await BrowserContentRuleListCompiler.compile(
            identifier: "app.ohm.browser.content-filter.wait-\(UUID().uuidString)",
            source: blockingRuleSource(matching: "wait\\.js$"),
            store: store.store
        )
        let clock = ContinuousClock()

        // Ready: a page loads at once.
        let ready = WebKitContentRules(provider: GatedContentRuleListProvider { [compiled] })
        await ready.prepare()
        XCTAssertTrue(ready.isSettled)

        // Not ready, then ready: the core first answers no rules, and a page
        // waits until it answers some.
        var answer: [WKContentRuleList] = []
        let late = WebKitContentRules(provider: GatedContentRuleListProvider { answer })
        let page = Task { await late.settle(within: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(late.isSettled)
        answer = [compiled]
        late.invalidate()
        await page.value
        XCTAssertTrue(late.isSettled)
        XCTAssertEqual(late.balancedRuleLists?.count, 1)

        // Limit reached: the page loads without rules, no later page waits
        // again, and the rules still arrive.
        var gate: CheckedContinuation<Void, Never>?
        let slow = WebKitContentRules(
            provider: GatedContentRuleListProvider {
                await withCheckedContinuation { gate = $0 }
                return [compiled]
            })
        let waited = await clock.measure { await slow.settle(within: .milliseconds(100)) }
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(100))
        XCTAssertTrue(slow.isSettled)
        XCTAssertNil(slow.balancedRuleLists)
        await slow.settle(within: .seconds(60))
        try XCTUnwrap(gate).resume()
        await slow.prepare()
        XCTAssertEqual(slow.balancedRuleLists?.count, 1)

        // Rules that cannot be compiled hold nothing up.
        let failing = WebKitContentRules(
            provider: GatedContentRuleListProvider { throw ContentBlockingTestError.unavailableRuleListStore })
        await failing.settle(within: .seconds(60))
        XCTAssertTrue(failing.isSettled)
    }

    func testOlderReconciliationCannotUndoNewerPolicy() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let compiled = try await BrowserContentRuleListCompiler.compile(
            identifier: "app.ohm.browser.content-filter.reconcile-\(UUID().uuidString)",
            source: blockingRuleSource(matching: "reconcile\\.js$"),
            store: store.store
        )
        var gate: CheckedContinuation<Void, Never>?
        let provider = GatedContentRuleListProvider {
            await withCheckedContinuation { continuation in gate = continuation }
            return [compiled]
        }
        let controller = BrowserContentBlockingController(rules: WebKitContentRules(provider: provider))
        let space = contentBlockingSpace(name: "Protected", tab: TabState.Seed.startPage())
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))

        var policy = ContentBlockingPolicy.balanced
        let olderReconcile = Task {
            await controller.reconcile(in: browser.workspaceModel, policy: policy)
        }
        for _ in 0..<200 where gate == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let resumeGate = try XCTUnwrap(gate)

        // Turning blocking off completes immediately, and the reconciliation
        // still under way then answers it too rather than Balanced.
        policy = .off
        let offUpdate = await controller.reconcile(in: browser.workspaceModel, policy: policy)
        XCTAssertEqual(offUpdate.policy(for: space.id), .off)

        resumeGate.resume()
        let olderUpdate = await olderReconcile.value
        XCTAssertEqual(olderUpdate.policy(for: space.id), .off)
    }

    func testAPageBuiltWithRulesLoadsAPausedSiteWithoutThem() async throws {
        let site = try await PausableSite()
        defer { site.close() }
        try site.setBlocks(false)
        let page = try site.openPage()
        XCTAssertEqual(page.contentRules?.ruleLists.count, 1)

        try await site.load(site.url, in: page)
        var hidden = try await site.hidesAd(in: page)
        XCTAssertFalse(hidden)
        XCTAssertEqual(page.contentRules?.ruleLists.count, 0)

        // Another site in the same page blocks again.
        try await site.load(site.otherURL, in: page)
        hidden = try await site.hidesAd(in: page)
        XCTAssertTrue(hidden)
    }

    func testReloadingFollowsAPauseNoReconciliationApplied() async throws {
        let site = try await PausableSite()
        defer { site.close() }
        let page = try site.openPage()
        try await site.load(site.url, in: page)
        for blocks in [true, false, true] {
            try site.setBlocks(blocks)
            let count = page.completedNavigationCount
            page.reload()
            try await waitForNavigation(after: count, on: page)
            let hidden = try await site.hidesAd(in: page)
            XCTAssertEqual(hidden, blocks)
        }
    }

    func testPausingWhileRulesCompileReloadsWithoutRulesOrScriptlets() async throws {
        let site = try await PausableSite()
        defer { site.close() }
        try await site.compileScriptlets()
        let page = try site.openPage()
        try await site.load(site.url, in: page)
        var hidden = try await site.hidesAd(in: page)
        XCTAssertTrue(hidden)
        XCTAssertTrue(site.hasScriptlets(in: page))

        for blocks in [false, true] {
            // The action's reconciliation waits for the compile, and the
            // window's own, which follows the same change, overlaps it.
            site.provider.holds = true
            site.pool.contentBlocking.invalidateRuleLists()
            let count = page.completedNavigationCount
            let action = try XCTUnwrap(
                OrbitAdBlockAction(core: site.core, spaceID: page.spaceID, url: page.live.documentURL))
            XCTAssertTrue(action.perform(core: site.core, pages: site.pool, targetPage: page))
            try await site.provider.waitUntilHeld()
            let follower = Task { await site.pool.reconcileContentBlocking() }
            await Task.yield()
            site.provider.release()

            try await waitForNavigation(after: count, on: page)
            await follower.value
            hidden = try await site.hidesAd(in: page)
            XCTAssertEqual(hidden, blocks)
            XCTAssertEqual(page.contentRules?.ruleLists.isEmpty, !blocks)
            XCTAssertEqual(site.hasScriptlets(in: page), blocks)
        }

        // Reconciling alone takes both out, before anything reloads.
        try site.setBlocks(false)
        await site.pool.reconcileContentBlocking()
        XCTAssertEqual(page.contentRules?.ruleLists.count, 0)
        XCTAssertFalse(site.hasScriptlets(in: page))
    }

    /// WebKit hands a popup its opener's content controller, which would have
    /// a site paused in one page decide what blocks in the other.
    func testAPopupAndItsOpenerBlockEachForItsOwnSite() async throws {
        let site = try await PausableSite()
        defer { site.close() }
        try await site.compileScriptlets()
        let opener = try site.openPage()
        try await site.load(site.url, in: opener)
        let popup = try await site.openPopup(at: site.otherURL, from: opener)
        func assertBlocks(opener openerBlocks: Bool, popup popupBlocks: Bool, line: UInt = #line) async throws {
            for (page, blocks) in [(opener, openerBlocks), (popup, popupBlocks)] {
                let hidden = try await site.hidesAd(in: page)
                XCTAssertEqual(hidden, blocks, line: line)
                XCTAssertEqual(page.isContentBlockingActive, blocks, line: line)
                XCTAssertEqual(site.hasScriptlets(in: page), blocks, line: line)
            }
        }
        try await assertBlocks(opener: true, popup: true)

        // With the popup's site paused, the opener loads again and goes on
        // blocking, and neither that nor a frame of its own reaches the popup.
        try site.setBlocks(false, at: site.otherURL)
        await site.pool.reconcileContentBlocking()
        try await site.reload(popup)
        try await site.reload(opener)
        try await site.addFrame(at: site.url, to: opener)
        try await site.reload(popup)
        try await assertBlocks(opener: true, popup: false)

        // The other way around, and both pages are still connected.
        try site.setBlocks(true, at: site.otherURL)
        try site.setBlocks(false)
        await site.pool.reconcileContentBlocking()
        try await site.reload(opener)
        try await site.reload(popup)
        try await assertBlocks(opener: false, popup: true)
        let heard = try await opener.webView.callAsyncJavaScript(
            """
            const heard = new Promise(resolve => addEventListener("message", event => resolve(event.data)));
            window.open("", "opened").postMessage("hello", "*");
            return await heard;
            """, contentWorld: .page)
        XCTAssertEqual(heard as? String, "hello back")

        // Closing the popup leaves the opener's blocking as it was.
        try site.setBlocks(true)
        await site.pool.reconcileContentBlocking()
        popup.release(keepingState: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(site.hasScriptlets(in: opener))
        XCTAssertEqual(opener.contentRules?.ruleLists.count, 1)
        try await site.reload(opener)
        let hidden = try await site.hidesAd(in: opener)
        XCTAssertTrue(hidden)
    }

    func testPausingLeavesADocumentThePageMovedToMeanwhileAlone() async throws {
        let site = try await PausableSite()
        defer { site.close() }
        let page = try site.openPage()
        try await site.load(site.url, in: page)
        let paused = try XCTUnwrap(SiteContentBlockingSwitch(core: site.core, spaceID: page.spaceID, url: site.url))
        _ = try site.core.send(paused.intent)

        try await site.load(site.otherURL, in: page)
        let count = page.completedNavigationCount
        page.reload(after: paused, at: site.url, in: site.core)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(page.completedNavigationCount, count)

        // Nor does it reload the site once blocking is back on there.
        try await site.load(site.url, in: page)
        try site.setBlocks(true)
        let returned = page.completedNavigationCount
        page.reload(after: paused, at: site.url, in: site.core)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(page.completedNavigationCount, returned)
    }

    /// WebKit names the site a page is heading to before it leaves the last
    /// one, and reloading then would load the last one again.
    func testPausingASiteThePageIsHeadingToReloadsThatSiteOnceItCommits() async throws {
        for isCommitted in [false, true] {
            let site = try await PausableSite()
            defer { site.close() }
            try await site.compileScriptlets()
            let page = try site.openPage()
            try await site.load(site.url, in: page)

            // The document waits for its response, or once there, its image does.
            site.delay(isCommitted ? "/image" : "/", by: 0.5)
            let count = page.completedNavigationCount
            page.corePage.load(site.otherURL)
            func isReached() -> Bool {
                site.loads(of: site.otherURL) == 1 && page.live.documentURL == site.otherURL && page.live.isLoading
                    && (page.navigationReporter?.pendingURL == nil) == isCommitted
            }
            for _ in 0..<200 where !isReached() { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertTrue(isReached())
            let action = try XCTUnwrap(
                OrbitAdBlockAction(core: site.core, spaceID: page.spaceID, url: page.live.documentURL))
            XCTAssertTrue(action.perform(core: site.core, pages: site.pool, targetPage: page))
            try await waitForNavigation(after: count, on: page)

            XCTAssertEqual(page.webView.url, site.otherURL)
            XCTAssertEqual(site.loads(of: site.url), 1)
            XCTAssertEqual(site.loads(of: site.otherURL), 2)
            let hidden = try await site.hidesAd(in: page)
            XCTAssertFalse(hidden)
            XCTAssertFalse(site.hasScriptlets(in: page))
        }
    }

    func testAReloadWaitingForACommitFollowsOnlyThePausedSite() async throws {
        let site = try await PausableSite()
        defer { site.close() }
        let page = try site.openPage()
        site.delay("/redirect", by: 0.3)
        /// Pauses the other site while a page of it is on its way to `target`,
        /// and answers how often `target` then loaded.
        func loads(redirectingTo target: URL, resuming: Bool = false) async throws -> Int {
            try site.setBlocks(true, at: site.otherURL)
            try await site.load(site.url, in: page)
            let (loaded, count) = (site.loads(of: target), page.completedNavigationCount)
            let redirect = site.redirect(to: target)
            page.corePage.load(redirect)
            for _ in 0..<100 where page.live.documentURL != redirect { try await Task.sleep(for: .milliseconds(2)) }
            let paused = try XCTUnwrap(
                SiteContentBlockingSwitch(core: site.core, spaceID: page.spaceID, url: page.live.documentURL))
            XCTAssertEqual(paused.origin, SiteOrigin(url: site.otherURL))
            _ = try site.core.send(paused.intent)
            await site.pool.reconcileContentBlocking()
            page.reload(after: paused, at: redirect, in: site.core)
            if resuming { try site.setBlocks(true, at: site.otherURL) }
            try await waitForNavigation(after: count, on: page)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(page.webView.url, target)
            return site.loads(of: target) - loaded
        }

        let elsewhere = try await loads(redirectingTo: site.url)
        XCTAssertEqual(elsewhere, 1)
        let resumed = try await loads(redirectingTo: site.otherURL, resuming: true)
        XCTAssertEqual(resumed, 1)
        let within = try await loads(redirectingTo: site.otherURL)
        XCTAssertEqual(within, 2)
        let hidden = try await site.hidesAd(in: page)
        XCTAssertFalse(hidden)
    }

    func testPausingWhileAFormIsSentNeverSendsItTwice() async throws {
        let site = try await PausableSite()
        defer { site.close() }
        let page = try site.openPage()
        try await site.load(site.url, in: page)

        site.delay("/", by: 0.5)
        let count = page.completedNavigationCount
        _ = try await page.webView.callAsyncJavaScript(
            """
            const form = Object.assign(document.createElement("form"), { method: "post", action: url });
            document.body.append(form);
            form.submit();
            """, arguments: ["url": site.otherURL.absoluteString], contentWorld: .page)
        for _ in 0..<200 where site.loads(of: site.otherURL) == 0 || page.live.documentURL != site.otherURL {
            try await Task.sleep(for: .milliseconds(2))
        }
        let action = try XCTUnwrap(
            OrbitAdBlockAction(core: site.core, spaceID: page.spaceID, url: page.live.documentURL))
        XCTAssertEqual(page.live.documentURL, site.otherURL)
        XCTAssertTrue(action.perform(core: site.core, pages: site.pool, targetPage: page))
        try await waitForNavigation(after: count, on: page)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(page.webView.url, site.otherURL)
        XCTAssertEqual(site.loads(of: site.otherURL), 1)
    }

    private func isolatedRuleListStore() throws -> IsolatedRuleListStore {
        try IsolatedRuleListStore()
    }

    private func blockingRuleSource(matching urlFilter: String) -> String {
        let rules: [[String: Any]] = [
            [
                "trigger": [
                    "url-filter": urlFilter,
                    "resource-type": ["script"],
                ],
                "action": ["type": "block"],
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: rules)
        return String(decoding: data, as: UTF8.self)
    }

    private func contentBlockingSpace(
        name: String,
        tab: TabState.Seed
    ) -> SpaceState.Seed {
        contentBlockingSpace(name: name, tabs: [tab])
    }

    private func contentBlockingSpace(
        name: String,
        tabs: [TabState.Seed]
    ) -> SpaceState.Seed {
        SpaceState.Seed(
            name: name,
            symbol: "shield",
            accent: .indigo,
            folders: [],
            tabs: tabs
        )
    }

    private func waitForNavigation(
        after startingCount: Int,
        on page: BrowserPage
    ) async throws {
        for _ in 0..<100 {
            if page.completedNavigationCount > startingCount { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out waiting for the local content-blocking document")
    }
}

private enum ContentBlockingTestError: Error {
    case unavailableRuleListStore
    case navigationTimedOut
}

/// A rule-list store of its own, so a test never sweeps or reads compiled lists
/// belonging to the app or to another test.
@MainActor
private struct IsolatedRuleListStore {
    let store: WKContentRuleListStore
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "ohm-rule-list-store-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        guard let store = WKContentRuleListStore(url: directory) else {
            throw ContentBlockingTestError.unavailableRuleListStore
        }
        self.store = store
    }

    func availableIdentifiers() async -> [String] {
        await BrowserContentRuleListCompiler.availableIdentifiers(store: store)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// A local document with two tracker scripts and a sentinel a reload would wipe,
/// which is how these tests tell a rule-list swap from a reload.
@MainActor
private struct TrackerDocuments {
    let directory: URL
    let documentURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "ohm-content-blocking-swap-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        documentURL = directory.appendingPathComponent("index.html")
        try Data(
            #"""
            <!doctype html><html><body>
              <p id="status">ready</p>
              <script src="first-tracker.js"></script>
              <script src="second-tracker.js"></script>
            </body></html>
            """#.utf8
        ).write(to: documentURL)
        try Data("window.ohmFirstTrackerLoaded = true;".utf8).write(
            to: directory.appendingPathComponent("first-tracker.js")
        )
        try Data("window.ohmSecondTrackerLoaded = true;".utf8).write(
            to: directory.appendingPathComponent("second-tracker.js")
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func load(into page: BrowserPage) async throws {
        let startingCount = page.completedNavigationCount
        page.webView.loadFileURL(documentURL, allowingReadAccessTo: directory)
        for _ in 0..<200 {
            if page.completedNavigationCount > startingCount { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ContentBlockingTestError.navigationTimedOut
    }

    /// Whether each tracker script ran in the document that is loaded now.
    func trackerState(in page: BrowserPage) async throws -> [Bool] {
        [
            try await boolean("window.ohmFirstTrackerLoaded === true", in: page),
            try await boolean("window.ohmSecondTrackerLoaded === true", in: page),
        ]
    }

    func markSentinel(in page: BrowserPage) async throws {
        _ = try await page.webView.evaluateJavaScript(
            "window.ohmSentinel = 'kept'; true"
        )
    }

    func hasSentinel(in page: BrowserPage) async throws -> Bool {
        try await boolean("window.ohmSentinel === 'kept'", in: page)
    }

    private func boolean(_ script: String, in page: BrowserPage) async throws -> Bool {
        try await page.webView.evaluateJavaScript(script) as? Bool ?? false
    }
}

/// A window whose pages load a local site the person can pause, under a rule
/// that hides the document's ad, which tells whether it was in force as the
/// document loaded.
@MainActor
private struct PausableSite {
    private static let document = """
        <!doctype html><p class='ad'>Ad</p><img src='/image'>
        <script>
        if (window.opener) addEventListener("message", event => opener.postMessage(event.data + " back", "*"));
        </script>
        """
    private static let hidesAd = "getComputedStyle(document.querySelector('.ad')).display === 'none'"
    private static let hidingRule =
        #"[{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":".ad"}}]"#
    private static let scriptletMarker = "scriptlet-only-ad"

    let core: OhmKernel
    let pool: BrowserPagePool
    let provider: HeldContentRuleListProvider
    let url: URL
    let otherURL: URL
    private let server: BrowserPrivacyHTTPServer
    private let store: IsolatedRuleListStore
    private let spaceID: UUID

    init() async throws {
        server = try BrowserPrivacyHTTPServer()
        server.overrideResponse = { request in
            if request.path == "/redirect" { return ("302 Found", "Location: \(request.query ?? "")\r\n", Data()) }
            return ("200 OK", "Content-Type: text/html\r\nCache-Control: no-cache\r\n", Data(Self.document.utf8))
        }
        try await server.start()
        url = server.url(host: "127.0.0.1", path: "/")
        otherURL = server.url(host: "localhost", path: "/")
        store = try IsolatedRuleListStore()
        provider = HeldContentRuleListProvider(
            rules: try await BrowserContentRuleListCompiler.compile(
                identifier: "pausable-\(UUID().uuidString)", source: Self.hidingRule, store: store.store))
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Protected", symbol: "shield", accent: .indigo, folders: [], tabs: [tab])
        spaceID = space.id
        core = .hostingPages(contentRuleLists: provider)
        pool = BrowserPagePool(
            browser: .hostingPages(
                SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: tab.id], core: core),
            workspaceKind: .private)
        await pool.prepareContentBlocking()
    }

    func close() {
        for tabID in pool.retainedTabIDs { pool.unloadPage(for: tabID) }
        server.stop()
        store.remove()
    }

    func delay(_ path: String, by delay: TimeInterval) {
        server.delay = { $0.path == path ? delay : 0 }
    }

    /// An address of the other site that sends the page on to `url`.
    func redirect(to url: URL) -> URL {
        server.url(host: "localhost", path: "/redirect?\(url)")
    }

    /// How often a page asked for the document at `url`.
    func loads(of url: URL) -> Int {
        server.requests.count { $0.path == "/" && $0.host.hasPrefix(url.host()! + ":") }
    }

    func openPage() throws -> BrowserPage {
        pool.select()
        return try XCTUnwrap(pool.activePage)
    }

    /// The page of the window the document in `opener` opens at `url`.
    func openPopup(at url: URL, from opener: BrowserPage) async throws -> BrowserPage {
        opener.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        _ = try await opener.webView.evaluateJavaScript("window.open('\(url)', 'opened'); true")
        let popup = try XCTUnwrap(pool.host.livePages.first { $0 !== opener })
        try await finish(popup, after: 0)
        return popup
    }

    func reload(_ page: BrowserPage) async throws {
        let count = page.completedNavigationCount
        page.reload()
        try await finish(page, after: count)
    }

    func addFrame(at url: URL, to page: BrowserPage) async throws {
        _ = try await page.webView.callAsyncJavaScript(
            """
            const frame = document.createElement("iframe");
            const loaded = new Promise(resolve => frame.onload = resolve);
            frame.src = url;
            document.body.append(frame);
            await loaded;
            return true;
            """, arguments: ["url": url.absoluteString], contentWorld: .page)
    }

    func setBlocks(_ blocks: Bool, at url: URL? = nil) throws {
        let origin = try XCTUnwrap(SiteOrigin(url: url ?? self.url))
        _ = try core.send(SetSiteContentBlocking(spaceID: spaceID, origin: origin, blocks: blocks))
    }

    func load(_ url: URL, in page: BrowserPage) async throws {
        let count = page.completedNavigationCount
        page.corePage.load(url)
        try await finish(page, after: count)
    }

    private func finish(_ page: BrowserPage, after count: Int) async throws {
        for _ in 0..<200 where page.completedNavigationCount == count {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard page.completedNavigationCount > count else { throw ContentBlockingTestError.navigationTimedOut }
    }

    func hidesAd(in page: BrowserPage) async throws -> Bool {
        try await page.webView.evaluateJavaScript(Self.hidesAd) as? Bool ?? false
    }

    /// Gives the site a scriptlet of the core's, once its filter compiles.
    func compileScriptlets() async throws {
        _ = try core.send(SetCustomFilters(text: "127.0.0.1,localhost##.\(Self.scriptletMarker)"))
        let query = PageScriptlets(spaceID: spaceID, siteURL: url.absoluteString, documentURL: url.absoluteString)
        for _ in 0..<600 {
            if try core.query(query).isolated.contains(Self.scriptletMarker) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("The core never compiled the site's filter")
    }

    func hasScriptlets(in page: BrowserPage) -> Bool {
        page.webView.configuration.userContentController.userScripts.contains {
            $0.source.contains(Self.scriptletMarker)
        }
    }
}

/// Hands out `rules`, once released where it `holds` the request.
@MainActor
private final class HeldContentRuleListProvider: BrowserContentRuleListProviding {
    var holds = false
    private let rules: WKContentRuleList
    private var held: CheckedContinuation<Void, Never>?

    init(rules: WKContentRuleList) { self.rules = rules }

    func balancedRuleLists() async throws -> [WKContentRuleList] {
        if holds { await withCheckedContinuation { held = $0 } }
        return [rules]
    }

    func waitUntilHeld() async throws {
        for _ in 0..<200 where held == nil { try await Task.sleep(for: .milliseconds(5)) }
        _ = try XCTUnwrap(held)
    }

    func release() {
        holds = false
        held?.resume()
        held = nil
    }
}

/// Hands out one rule-list generation per request, standing in for the provider
/// recompiling after a filter-list update.
@MainActor
private final class StubContentRuleListProvider: BrowserContentRuleListProviding {
    private let generations: [[WKContentRuleList]]
    private var requestCount = 0

    init(generations: [[WKContentRuleList]]) {
        precondition(!generations.isEmpty)
        self.generations = generations
    }

    func balancedRuleLists() async throws -> [WKContentRuleList] {
        defer { requestCount += 1 }
        return generations[min(requestCount, generations.count - 1)]
    }
}

@MainActor
private final class GatedContentRuleListProvider: BrowserContentRuleListProviding {
    private let next: @MainActor () async throws -> [WKContentRuleList]

    init(next: @escaping @MainActor () async throws -> [WKContentRuleList]) {
        self.next = next
    }

    func balancedRuleLists() async throws -> [WKContentRuleList] {
        try await next()
    }
}

extension BrowserStore {
    /// The page WebKit builds from `configuration` for a popup `opener`, a
    /// tab's page this window opened, offers the core, as a popup WebKit made
    /// would be, for a test that hosts the page itself. Nil when the core
    /// refuses it.
    fileprivate func openWebKitPopup(
        from opener: WebKitEnginePage, configuration: WKWebViewConfiguration, loading request: URLRequest
    ) -> (core: CorePage, webKit: WebKitEnginePage)? {
        guard let popup = opener.offer(WebKitPopup(configuration: configuration), for: request, foreground: false),
            let opened = core.engines.host(popup.id)
        else { return nil }
        return (opened.page, popup)
    }
}
