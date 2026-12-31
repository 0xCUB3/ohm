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
        source.customUserAgent = BrowserPlatformUserAgent.customUserAgent(for: .desktop, idiom: .phone)
        let preview = MobileBrowserLinkPreviewController(
            url: url, source: source, contentMode: .desktop, isCurrent: { true })

        XCTAssertTrue(preview.webView.configuration.websiteDataStore === source.configuration.websiteDataStore)
        XCTAssertFalse(preview.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(
            preview.webView.configuration.userContentController === source.configuration.userContentController)
        XCTAssertFalse(preview.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertTrue(source.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertEqual(preview.webView.customUserAgent, source.customUserAgent)
        XCTAssertEqual(source.configuration.defaultWebpagePreferences.preferredContentMode, .recommended)
        XCTAssertNil(source.url)
    }

    func testPlatformUserAgentMatchesSafariTokensForPhoneAndPad() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let safari = "Version/\(version.majorVersion).\(version.minorVersion)"
        let mobile = "\(safari) Mobile/15E148 Safari/604.1"
        let desktop = "\(safari) Safari/605.1.15"
        XCTAssertEqual(BrowserPlatformUserAgent.applicationName(for: .phone), mobile)
        XCTAssertEqual(BrowserPlatformUserAgent.applicationName(for: .pad), desktop)
        for idiom in [UIUserInterfaceIdiom.phone, .pad] {
            XCTAssertNil(BrowserPlatformUserAgent.customUserAgent(for: .recommended, idiom: idiom))
            let device = idiom == .pad ? "iPad; CPU OS" : "iPhone; CPU iPhone OS"
            XCTAssertEqual(
                BrowserPlatformUserAgent.customUserAgent(for: .mobile, idiom: idiom),
                "Mozilla/5.0 (\(device) 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) \(mobile)")
            XCTAssertEqual(
                BrowserPlatformUserAgent.customUserAgent(for: .desktop, idiom: idiom),
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) \(desktop)")
        }
    }
}
