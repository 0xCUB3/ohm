import WebKit
import XCTest

@testable import OhmMobile

@MainActor
final class MobileBrowserPageConfigurationTests: XCTestCase {
    func testContextPreviewKeepsTheSourceProfileWithoutChangingItsPreferencesOrPage() throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let source = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
        let url = try XCTUnwrap(URL(string: "https://preview.ohm.test"))
        let preview = MobileBrowserLinkPreviewController(url: url, source: source, isCurrent: { true })

        XCTAssertTrue(preview.webView.configuration.websiteDataStore === source.configuration.websiteDataStore)
        XCTAssertFalse(preview.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(
            preview.webView.configuration.userContentController === source.configuration.userContentController)
        XCTAssertFalse(preview.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertTrue(source.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertNil(source.url)
    }

    func testPlatformUserAgentMatchesSafariTokensForPhoneAndPad() {
        let version = OperatingSystemVersion(majorVersion: 18, minorVersion: 4, patchVersion: 2)

        XCTAssertEqual(
            BrowserPlatformUserAgent.applicationName(version: version, idiom: .phone),
            "Version/18.4 Mobile/15E148 Safari/604.1"
        )
        XCTAssertEqual(
            BrowserPlatformUserAgent.applicationName(version: version, idiom: .pad),
            "Version/18.4 Safari/605.1.15"
        )
        XCTAssertEqual(
            BrowserPlatformUserAgent.applicationName(version: version, idiom: .pad, isMobileContentMode: true),
            "Version/18.4 Mobile/15E148 Safari/604.1"
        )
    }

    func testStorefrontInstallsOnMobileAndSkipsOtherHostsAndPrivatePages() async throws {
        let binding = WebKitEngineBinding(keepsProfilesInMemory: true, runsExtensions: true)
        let store = WebKitExtensionStore(binding: binding, folder: nil, windows: { [] }, isLocked: { _ in false })
        binding.extensions = store

        let other = makeEnginePage(binding: binding, isPrivate: false)
        store.prepareStorefront(for: URL(string: "https://example.com/")!, on: other)
        XCTAssertTrue(other.webView.configuration.userContentController.userScripts.isEmpty)

        let privatePage = makeEnginePage(binding: binding, isPrivate: true)
        store.prepareStorefront(
            for: URL(string: "https://chromewebstore.google.com/detail/\(String(repeating: "a", count: 32))")!,
            on: privatePage)
        XCTAssertTrue(privatePage.webView.configuration.userContentController.userScripts.isEmpty)

        let page = makeEnginePage(binding: binding, isPrivate: false)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view = page.webView
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let id = String(repeating: "a", count: 32)
        store.prepareStorefront(for: URL(string: "https://chromewebstore.google.com/category/extensions")!, on: page)
        XCTAssertEqual(page.webView.configuration.userContentController.userScripts.count, 1)

        let url = URL(string: "https://chromewebstore.google.com/detail/sample/\(id)")!
        page.webView.loadHTMLString(
            """
            <main><section>
              <h1>Mobile Sample</h1>
              <button disabled><span jsname="V67aGc">Add to Desktop</span></button>
            </section></main>
            """, baseURL: url)

        let world = WKContentWorld.world(name: "OhmExtensionStore")
        var state = ""
        for _ in 0..<50 where state != "Add to Ohm|false|Add to Ohm" {
            try await Task.sleep(for: .milliseconds(100))
            let result = try? await page.webView.callAsyncJavaScript(
                "const b = document.querySelector('button');"
                    + " return b ? b.textContent.trim() + '|' + b.disabled + '|' + b.getAttribute('aria-label') : '';",
                arguments: [:], in: nil, contentWorld: world)
            state = result as? String ?? ""
        }
        XCTAssertEqual(state, "Add to Ohm|false|Add to Ohm")
    }

    func testWKWebExtensionLoadsCRX3AndDirectoryOnIOS() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = Data(#"{"manifest_version":3,"name":"iOS Sample","version":"1.0"}"#.utf8)
        try manifest.write(to: root.appendingPathComponent("manifest.json"))

        let fromDir = try await WKWebExtension(resourceBaseURL: root)
        XCTAssertEqual(fromDir.displayName, "iOS Sample")

        // Stored minimal ZIP containing manifest.json (no compression).
        let zipData = storedZip(named: "manifest.json", content: manifest)
        let zipURL = root.appendingPathComponent("sample.zip")
        try zipData.write(to: zipURL)
        let fromZip = try await WKWebExtension(resourceBaseURL: zipURL)
        XCTAssertEqual(fromZip.displayName, "iOS Sample")

        // Minimal CRX3 envelope wrapping the same ZIP archive.
        let header = Data([0x0a, 0x10]) + Data(repeating: 0x01, count: 16)
        let proofs = Data([0xd2, 0xf8, 0x04, UInt8(header.count)]) + header
        var crx = Data("Cr24".utf8)
        for value in [UInt32(3), UInt32(proofs.count)] {
            withUnsafeBytes(of: value.littleEndian) { crx.append(contentsOf: $0) }
        }
        crx.append(proofs)
        crx.append(zipData)
        let crxURL = root.appendingPathComponent("sample.crx")
        try crx.write(to: crxURL)
        let fromCRX = try await WKWebExtension(resourceBaseURL: crxURL)
        XCTAssertEqual(fromCRX.displayName, "iOS Sample")
    }

    private func makeEnginePage(binding: WebKitEngineBinding, isPrivate: Bool) -> WebKitEnginePage {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        let page = WebKitEnginePage(
            id: UUID(), profileID: UUID(), webView: webView, contentRuleLists: [],
            ownsUserContentController: true, isPrivate: isPrivate)
        page.binding = binding
        return page
    }

    private func storedZip(named name: String, content: Data) -> Data {
        let nameData = Data(name.utf8)
        let crc = crc32(content)
        var local = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { local.append(contentsOf: $0) }
        }
        append(UInt32(0x0403_4b50))
        append(UInt16(20))
        append(UInt16(0))
        append(UInt16(0))
        append(UInt16(0))
        append(UInt16(0))
        append(crc)
        append(UInt32(content.count))
        append(UInt32(content.count))
        append(UInt16(nameData.count))
        append(UInt16(0))
        local.append(nameData)
        local.append(content)

        let centralOffset = UInt32(local.count)
        var central = Data()
        func appendC<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { central.append(contentsOf: $0) }
        }
        appendC(UInt32(0x0201_4b50))
        appendC(UInt16(20))
        appendC(UInt16(20))
        appendC(UInt16(0))
        appendC(UInt16(0))
        appendC(UInt16(0))
        appendC(UInt16(0))
        appendC(crc)
        appendC(UInt32(content.count))
        appendC(UInt32(content.count))
        appendC(UInt16(nameData.count))
        appendC(UInt16(0))
        appendC(UInt16(0))
        appendC(UInt16(0))
        appendC(UInt16(0))
        appendC(UInt32(0))
        appendC(UInt32(0))
        central.append(nameData)

        var end = Data()
        func appendE<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { end.append(contentsOf: $0) }
        }
        appendE(UInt32(0x0605_4b50))
        appendE(UInt16(0))
        appendE(UInt16(0))
        appendE(UInt16(1))
        appendE(UInt16(1))
        appendE(UInt32(central.count))
        appendE(centralOffset)
        appendE(UInt16(0))
        return local + central + end
    }

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb8_8320 : (crc >> 1) }
        }
        return ~crc
    }
}
