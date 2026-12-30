import CryptoKit
import Security
import WebKit
import XCTest

@testable import Ohm

@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionTests: XCTestCase {
    // MARK: - Types

    /// A Chrome Web Store package signed by keys of its own.
    private struct SignedPackage {
        let own: SecKey
        let store = P256.Signing.PrivateKey()
        let identity: Data
        var storeKey: Data { Data(SHA256.hash(data: store.publicKey.derRepresentation)) }
        var extensionID: String {
            String(decoding: identity.flatMap { [97 + $0 >> 4, 97 + $0 & 15] }, as: UTF8.self)
        }
        private let ownKey: Data

        init() throws {
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary
            own = try XCTUnwrap(SecKeyCreateRandomKey(attributes, nil))
            let key = try XCTUnwrap(SecKeyCopyPublicKey(own))
            ownKey = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil)) as Data
            identity = Data(SHA256.hash(data: ownKey).prefix(16))
        }

        func data(archive: Data, signing signed: Data? = nil, includesStore: Bool = true) throws -> Data {
            let header = Self.field(1, identity)
            let message =
                Data("CRX3 SignedData\0".utf8) + Self.integer(header.count) + header + (signed ?? archive)
            let ownSignature = try XCTUnwrap(
                SecKeyCreateSignature(own, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil) as Data?)
            var proofs = Self.field(2, Self.field(1, ownKey) + Self.field(2, ownSignature))
            if includesStore {
                let signature = try store.signature(for: message).derRepresentation
                proofs += Self.field(3, Self.field(1, store.publicKey.derRepresentation) + Self.field(2, signature))
            }
            proofs += Self.field(10000, header)
            return Data("Cr24".utf8) + Self.integer(3) + Self.integer(proofs.count) + proofs + archive
        }

        private static func integer(_ value: Int) -> Data {
            withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
        }

        private static func field(_ number: Int, _ data: Data) -> Data {
            varint(number << 3 | 2) + varint(data.count) + data
        }

        private static func varint(_ value: Int) -> Data {
            var value = value
            var bytes = Data()
            while value >= 0x80 {
                bytes.append(UInt8(value & 0x7f | 0x80))
                value >>= 7
            }
            return bytes + [UInt8(value)]
        }
    }

    /// Hears which extensions opened a tab, by their stored identifier.
    private final class Delegate: NSObject, WKWebExtensionControllerDelegate {
        private(set) var opened: [String] = []

        func webExtensionController(
            _ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
            for context: WKWebExtensionContext
        ) async throws -> (any WKWebExtensionTab)? {
            opened.append(context.uniqueIdentifier)
            return nil
        }
    }

    // MARK: - Variables

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let delegate = Delegate()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    // MARK: - Actions - Packages

    func testOnlyAPackageBothKeysSignedForItsOwnIdentifierVerifies() throws {
        let package = try SignedPackage()
        let archive = Data("the extension's files".utf8)
        func verify(_ data: Data, as id: String? = nil) throws -> Data {
            try ChromeExtensionPackage(verifying: data, as: id ?? package.extensionID, storeKey: package.storeKey)
                .archive
        }

        XCTAssertEqual(try verify(package.data(archive: archive)), archive)
        XCTAssertThrowsError(try verify(package.data(archive: Data("changed".utf8), signing: archive)))
        XCTAssertThrowsError(try verify(package.data(archive: archive, includesStore: false)))
        XCTAssertThrowsError(try verify(package.data(archive: archive), as: String(repeating: "a", count: 32)))
        XCTAssertThrowsError(try verify(package.data(archive: archive).prefix(40)))
        XCTAssertThrowsError(
            try ChromeExtensionPackage(verifying: package.data(archive: archive), as: package.extensionID),
            "Only the store's own key counts outside tests")
    }

    // MARK: - Actions - Profiles

    func testListingAndPreparingPagesShareOneManifestReadPerProfile() throws {
        let binding = WebKitEngineBinding(keepsProfilesInMemory: true, runsExtensions: true)
        let installed = UUID()
        let empty = UUID()
        let folder = root.appendingPathComponent(installed.uuidString)
        let manifest = folder.appendingPathComponent("extensions.json")
        let record = WebKitExtensionRecord(
            id: String(repeating: "a", count: 32), name: "Sample", version: "1.0", summary: "",
            permissions: [], sites: [])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([record]).write(to: manifest)
        var reads: [String] = []
        let store = WebKitExtensionStore(
            binding: binding, folder: root, windows: { [] }, isLocked: { _ in false },
            loadRecords: { directory in
                reads.append(directory.lastPathComponent)
                let records = WebKitExtensionProfile.loadRecords(from: directory)
                // A second read during profile construction would lose the installed extension.
                if !records.isEmpty { try? FileManager.default.removeItem(at: manifest) }
                return records
            })
        func configuration(for id: UUID) -> WKWebViewConfiguration {
            let configuration = WKWebViewConfiguration()
            store.prepare(configuration, for: id, store: binding.store(for: id))
            return configuration
        }

        store.list(ListEngineExtensions(profileID: installed))
        let first = configuration(for: installed)
        let controller = try XCTUnwrap(first.webExtensionController)
        XCTAssertFalse(first.userContentController.userScripts.isEmpty)
        XCTAssertTrue(configuration(for: installed).webExtensionController === controller)
        store.list(ListEngineExtensions(profileID: empty))
        XCTAssertNil(configuration(for: empty).webExtensionController)
        XCTAssertEqual(reads, [installed.uuidString, empty.uuidString])
        store.erase(installed)
        XCTAssertNil(configuration(for: installed).webExtensionController)
    }

    func testEachProfileKeepsItsOwnExtensionsBetweenLaunches() async throws {
        let archive = try archive(
            [
                "manifest.json":
                    #"{"manifest_version":3,"name":"Sample","version":"1.0","host_permissions":["https://example.com/*"]}"#
            ])
        let id = String(repeating: "b", count: 32)
        let first = profile("first")
        let web = try await WKWebExtension(resourceBaseURL: archive)
        await first.start()
        try await first.install(WebKitExtensionRecord(id: id, granting: web, package: archive.lastPathComponent))
        let other = profile("other")
        await other.start()
        XCTAssertNotNil(first.contexts[id])
        XCTAssertTrue(other.records.isEmpty)

        first.setPinned(false, id)
        let relaunched = profile("first")
        await relaunched.start()
        let context = try XCTUnwrap(relaunched.contexts[id])
        XCTAssertEqual(relaunched.record(id)?.pinned, false)
        XCTAssertTrue(context.hasAccess(to: URL(string: "https://example.com/page")!))
        XCTAssertFalse(context.hasAccess(to: URL(string: "https://example.org/")!))

        // Kept to the websites the person allows, it runs again on those alone.
        await relaunched.setAccess(ExtensionSiteAccess(onlyOnSites: true, sites: ["example.org"]), id)
        let kept = try XCTUnwrap(relaunched.contexts[id])
        XCTAssertFalse(kept.hasAccess(to: URL(string: "https://example.com/page")!))
        XCTAssertEqual(relaunched.record(id)?.siteAccess?.sites, ["example.org"])
        await relaunched.setAccess(ExtensionSiteAccess(onlyOnSites: false, sites: []), id)
        XCTAssertTrue(try XCTUnwrap(relaunched.contexts[id]).hasAccess(to: URL(string: "https://example.com/page")!))

        await relaunched.setEnabled(false, id)
        XCTAssertTrue(relaunched.contexts.isEmpty)
        await relaunched.remove(id)
        let removed = profile("first")
        await removed.start()
        XCTAssertTrue(removed.records.isEmpty)
    }

    /// WebKit takes any extension that starts late for one just installed,
    /// which opened every first-run page again.
    func testOnlyAnExtensionThatNeverRanStartsAsInstalled() async throws {
        let archive = try archive([
            "manifest.json":
                #"{"manifest_version":3,"name":"Sample","version":"1.0","background":{"service_worker":"worker.js"}}"#,
            "worker.js": #"""
            chrome.runtime.onInstalled.addListener(() => chrome.tabs.create({url: "https://example.com/"}));
            """#,
        ])
        let (had, added) = (String(repeating: "a", count: 32), String(repeating: "b", count: 32))
        let web = try await WKWebExtension(resourceBaseURL: archive)
        func record(_ id: String) -> WebKitExtensionRecord {
            WebKitExtensionRecord(id: id, granting: web, package: archive.lastPathComponent)
        }
        let folder = root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([record(had)]).write(to: folder.appendingPathComponent("extensions.json"))

        let profile = profile("profile")
        try await profile.install(record(added))
        XCTAssertTrue(profile.contexts.isEmpty)
        // A Space's first page can come long after its profile was read.
        try await Task.sleep(for: .seconds(6))
        await profile.start()
        XCTAssertEqual(Array(profile.contexts.keys), [had])
        for _ in 0..<150 where delegate.opened.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(delegate.opened, [added])
        XCTAssertTrue(profile.mayRepeatFirstRun(try XCTUnwrap(profile.contexts[added])))
        XCTAssertNil(profile.record(added)?.isNew)
    }

    /// What an earlier release kept still runs: its own copy of the archive,
    /// and a record that says nothing of packages or websites allowed.
    func testAnExtensionAnEarlierReleaseKeptStillRuns() async throws {
        let id = String(repeating: "d", count: 32)
        let archive = try archive(
            [
                "manifest.json":
                    #"{"manifest_version":3,"name":"Old","version":"1.0","host_permissions":["https://example.com/*"]}"#
            ])
        let folder = root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: archive, to: folder.appendingPathComponent("\(id).zip"))
        let kept = #"[{"id":"\#(id)","name":"Old","version":"1.0","summary":"","enabled":true,"pinned":false,"#
        try Data((kept + #""permissions":[],"sites":["https://example.com/*"]}]"#).utf8).write(
            to: folder.appendingPathComponent("extensions.json"))

        let profile = profile("profile")
        await profile.start()
        XCTAssertNotNil(profile.contexts[id])
        XCTAssertEqual(profile.record(id)?.pinned, false)
        XCTAssertEqual(profile.record(id)?.siteAccess, ExtensionSiteAccess(onlyOnSites: false, sites: []))
    }

    // MARK: - Actions - Pages

    func testWebViewLookupRejectsReplacedAndReleasedPages() {
        let binding = WebKitEngineBinding(keepsProfilesInMemory: true)
        let original = binding.keep(makePage(binding: binding, isPrivate: false))
        let replacement = binding.keep(makePage(binding: binding, isPrivate: true, id: original.id))
        XCTAssertNil(binding.page(showing: original.webView))
        XCTAssertTrue(binding.page(showing: replacement.webView) === replacement)

        var transient: WebKitEnginePage? = binding.keep(makePage(binding: binding, isPrivate: false))
        guard let view = transient?.webView, let id = transient?.id else { return XCTFail("Missing page") }
        XCTAssertTrue(binding.page(showing: view) === transient)
        transient = nil
        XCTAssertNil(binding.page(showing: view))
        XCTAssertNil(binding.pages[id])
        XCTAssertTrue(binding.page(showing: replacement.webView) === replacement)
    }

    /// `strict-dynamic` makes WebKit refuse an extension's script without an
    /// event, which left Return YouTube Dislike waiting on YouTube.
    func testAnExtensionsListedScriptsRunOnceUnderAStrictPagePolicy() async throws {
        let archive = try archive(
            [
                "manifest.json": #"""
                {"manifest_version":3,"name":"Sample","version":"1.0","host_permissions":["*://*.example.com/*"],
                 "content_scripts":[{"matches":["https://example.com/*","https://www.example.com/*"],"js":["content.js"]}],
                 "web_accessible_resources":[{"resources":["listed.js"],"matches":["*://*.example.com/*"]}]}
                """#,
                "content.js": #"""
                const root = document.documentElement;
                root.dataset.content = Number(root.dataset.content || 0) + 1;
                function add(file, done) {
                  const script = document.createElement("script");
                  script.src = chrome.runtime.getURL(file);
                  script.onload = () => { root.dataset[file.split(".")[0]] += " load"; done?.(); };
                  script.onerror = () => { root.dataset[file.split(".")[0]] = "error"; done?.(); };
                  document.head.append(script);
                }
                add("listed.js", () => add("unlisted.js"));
                """#,
                "listed.js": "document.documentElement.dataset.listed = 'ran as ' + window.pageOwned;",
                "unlisted.js": "document.documentElement.dataset.unlisted = 'ran';",
            ])
        let profile = profile("profile")
        await profile.start()
        let web = try await WKWebExtension(resourceBaseURL: archive)
        try await profile.install(
            WebKitExtensionRecord(
                id: String(repeating: "c", count: 32), granting: web, package: archive.lastPathComponent))

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.webExtensionController = profile.controller
        WebKitExtensionPageScripts.install(in: configuration.userContentController)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString(
            """
            <head><meta http-equiv="Content-Security-Policy" content="script-src 'nonce-a' 'strict-dynamic'">
            <meta http-equiv="Content-Security-Policy" content="script-src 'self' 'nonce-a'">
            <script nonce="a">window.pageOwned = "page"</script></head>
            """, baseURL: URL(string: "https://www.example.com/")!)

        var found: [String: String] = [:]
        for _ in 0..<50 where found["unlisted"] == nil {
            try await Task.sleep(for: .milliseconds(100))
            let value = try? await webView.evaluateJavaScript("Object.assign({}, document.documentElement.dataset)")
            found = value as? [String: String] ?? [:]
        }
        XCTAssertEqual(found, ["content": "1", "listed": "ran as page load", "unlisted": "error"])
    }

    func testStorefrontInstallsOnlyOnNormalChromeWebStorePagesAndRewritesAddToDesktop() async throws {
        let binding = WebKitEngineBinding(keepsProfilesInMemory: true, runsExtensions: true)
        let store = WebKitExtensionStore(binding: binding, folder: root, windows: { [] }, isLocked: { _ in false })
        binding.extensions = store

        let otherPage = makePage(binding: binding, isPrivate: false)
        store.prepareStorefront(for: URL(string: "https://example.com/")!, on: otherPage)
        XCTAssertTrue(otherPage.webView.configuration.userContentController.userScripts.isEmpty)

        let privatePage = makePage(binding: binding, isPrivate: true)
        store.prepareStorefront(
            for: URL(string: "https://chromewebstore.google.com/detail/\(String(repeating: "a", count: 32))")!,
            on: privatePage)
        XCTAssertTrue(privatePage.webView.configuration.userContentController.userScripts.isEmpty)

        let storePage = makePage(binding: binding, isPrivate: false)
        store.prepareStorefront(
            for: URL(string: "https://chromewebstore.google.com/category/extensions")!, on: storePage)
        XCTAssertEqual(storePage.webView.configuration.userContentController.userScripts.count, 1)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 844), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.contentView = storePage.webView
        defer { window.contentView = nil }

        let listingID = String(repeating: "a", count: 32)
        let categoryURL = URL(string: "https://chromewebstore.google.com/category/extensions")!
        storePage.webView.loadHTMLString(
            """
            <main><section>
              <h1>Sample Extension</h1>
              <button disabled><span jsname="V67aGc">Add to Desktop</span></button>
            </section></main>
            """, baseURL: categoryURL)

        let world = WKContentWorld.world(name: "OhmExtensionStore")
        var loaded = false
        for _ in 0..<50 where !loaded {
            try await Task.sleep(for: .milliseconds(100))
            loaded =
                (try? await storePage.webView.callAsyncJavaScript(
                    "return Boolean(window.__ohmStore);", arguments: [:], in: nil, contentWorld: world)) as? Bool
                == true
        }
        XCTAssertTrue(loaded)

        // Simulate CWS SPA navigation to a listing detail page.
        _ = try await storePage.webView.callAsyncJavaScript(
            """
            history.pushState({}, '', '/detail/sample/\(listingID)');
            const span = document.querySelector('span[jsname="V67aGc"]');
            if (span) span.textContent = 'Add to Desktop';
            """, arguments: [:], in: nil, contentWorld: world)

        var state = ""
        for _ in 0..<50 where state != "Add to Ohm|false|Add to Ohm" {
            try await Task.sleep(for: .milliseconds(100))
            let result = try? await storePage.webView.callAsyncJavaScript(
                """
                const b = document.querySelector('button');
                return b ? b.textContent.trim() + '|' + b.disabled + '|' + b.getAttribute('aria-label') : '';
                """, arguments: [:], in: nil, contentWorld: world)
            state = result as? String ?? ""
        }
        XCTAssertEqual(state, "Add to Ohm|false|Add to Ohm")

        let installedLabel =
            try await storePage.webView.callAsyncJavaScript(
                """
                window.__ohmStore.apply({ id: '\(listingID)', installed: true, busy: false });
                return document.querySelector('button')?.textContent.trim() ?? '';
                """, arguments: [:], in: nil, contentWorld: world) as? String
        XCTAssertEqual(installedLabel, "Added to Ohm")
    }

    func testCRX3PackageLoadsInWKWebExtension() async throws {
        let zipURL = try archive([
            "manifest.json": #"{"manifest_version":3,"name":"CRX Sample","version":"1.0"}"#
        ])
        let zipData = try Data(contentsOf: zipURL)
        let signed = try SignedPackage()
        let crxData = try signed.data(archive: zipData)
        let crxURL = root.appendingPathComponent("\(signed.extensionID).crx")
        try crxData.write(to: crxURL)

        let web = try await WKWebExtension(resourceBaseURL: crxURL)
        XCTAssertEqual(web.displayName, "CRX Sample")
    }

    /// Real tabs opened through the core must still receive the profile's `WKWebExtensionController`, while
    /// `.hidden` transient copies stay detached so background fetches do not flood `WebExtensionContext`.
    func testNewCoreTabGetsExtensionControllerWhileHiddenTransientCopySkipsIt() throws {
        let tab = TabState.Seed.startPage()
        let spaceSeed = SpaceState.Seed(name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [tab])
        let webKit = WebKitEngineBinding(keepsProfilesInMemory: true, runsExtensions: true)
        let core = OhmKernel()
        core.engines.register(webKit, isDefault: true)
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [spaceSeed]), core: core)
        let space = try XCTUnwrap(browser.shownSpace)
        let record = WebKitExtensionRecord(
            id: String(repeating: "e", count: 32), name: "Sample", version: "1.0", summary: "",
            permissions: [], sites: [])
        let folder = root.appendingPathComponent(space.profileID.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([record]).write(to: folder.appendingPathComponent("extensions.json"))

        let pool = BrowserPagePool(browser: browser)
        let extStore = WebKitExtensionStore(
            binding: webKit, folder: root, windows: { [pool] }, isLocked: { _ in false })
        webKit.extensions = extStore

        // Opening a normal tab through the real core attaches WKWebExtensionController.
        let newTabID = try XCTUnwrap(browser.openNewTab(url: URL(string: "https://example.com/")!, in: space.id))
        pool.present(tab: newTabID, in: space.id)
        let tabPage = try XCTUnwrap(pool.residentPage(ofTab: newTabID))
        XCTAssertNotNil(
            tabPage.webView.configuration.webExtensionController,
            "Normal tabs opened through the core must receive WKWebExtensionController.")
        XCTAssertTrue(
            extStore.hasRegisteredTab(for: tabPage.corePage.id, in: space.profileID),
            "Normal tabs opened through the core must register with WebKitExtensionProfile.")

        // A window a page opens has its own content controller and keeps its opener's extensions.
        let popup = try XCTUnwrap(
            tabPage.webKitEnginePage?.offer(
                WebKitPopup(configuration: tabPage.webView.configuration),
                for: URLRequest(url: URL(string: "about:blank")!), foreground: false))
        let (kept, given) = (popup.webView.configuration, tabPage.webView.configuration)
        XCTAssertTrue(kept.webExtensionController === given.webExtensionController)
        XCTAssertFalse(kept.userContentController === given.userContentController)

        // Opening a `.hidden` transient copy skips both WKWebExtensionController and tab registration.
        let hiddenLease = try XCTUnwrap(
            pool.makeTransientPageLease(
                url: URL(string: "https://example.org/")!, in: space, presentation: .hidden, opener: nil))
        defer { hiddenLease.release() }
        let hiddenPage = try XCTUnwrap(hiddenLease.page)
        XCTAssertNil(
            hiddenPage.webView.configuration.webExtensionController,
            "Hidden transient copies must not attach to WKWebExtensionController.")
        XCTAssertFalse(
            extStore.hasRegisteredTab(for: hiddenPage.corePage.id, in: space.profileID),
            "Hidden transient copies must not register with WebKitExtensionProfile.")
    }

    // MARK: - Actions - Fixtures

    private func makePage(binding: WebKitEngineBinding, isPrivate: Bool, id: UUID = UUID()) -> WebKitEnginePage {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        let page = WebKitEnginePage(
            id: id, profileID: UUID(), webView: webView, contentRuleLists: [], isPrivate: isPrivate)
        page.binding = binding
        return page
    }

    private func profile(_ name: String) -> WebKitExtensionProfile {
        let folder = root.appendingPathComponent(name)
        return WebKitExtensionProfile(
            id: UUID(), folder: folder, records: WebKitExtensionProfile.loadRecords(from: folder),
            packages: WebKitExtensionPackages(folder: root),
            store: .nonPersistent(), delegate: delegate, pools: { [] })
    }

    private func archive(_ files: [String: String]) throws -> URL {
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: source.appendingPathComponent(name)) }
        let archive = root.appendingPathComponent("sample.zip")
        let zip = try Process.run(
            URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-c", "-k", source.path, archive.path])
        zip.waitUntilExit()
        return archive
    }
}
