import SwiftUI
import XCTest

@testable import OhmMobile

@MainActor
final class BrowserSitePermissionAlertTests: XCTestCase {
    /// A page on screen asks the person and waits for them, past the time a
    /// page nobody shows is given, and its question goes when the page does.
    func testAPageOnScreenAsksThePersonAndWaitsForTheirAnswer() async throws {
        let tab = TabState.Seed(title: "Maps", url: nil, placement: .current)
        let space = SpaceState.Seed(
            profileID: UUID(), name: "Home", symbol: "house", accent: .teal, folders: [], tabs: [tab])
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let permissionCenter = BrowserSitePermissionCenter(core: browser.core)
        let downloads = MobileBrowserDownloads(core: browser.core, permissionCenter: permissionCenter)
        let opened = try XCTUnwrap(browser.openWebKitPage(in: space.id, for: tab.id))
        let page = MobileBrowserPage(
            corePage: opened.core, webKitPage: opened.webKit, tab: browser.pageTab(tab.id, in: space.id),
            space: browser.hostedSpace(space.id), downloadCenter: downloads.center,
            permissionCenter: permissionCenter)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: OrbitMobileWebHostRepresentable(page: page).modifier(BrowserSitePermissionHost(page: page)))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))

        let origin = SiteOrigin(scheme: "https", host: "maps.example", port: 443)
        var answers: [BrowserSitePermissionPromptResponse?] = []
        page.sitePermissionRequests.request(.location, origin: origin, topLevelOrigin: origin, spaceName: "Home") {
            answers.append($0)
        }
        try await Task.sleep(for: BrowserPagePermissionController.defaultHostGrace + .milliseconds(500))
        let alert = try XCTUnwrap(window.rootViewController?.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title?.contains("maps.example"), true)
        XCTAssertTrue(answers.isEmpty)

        page.sitePermissionRequests.cancelAll()
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(window.rootViewController?.presentedViewController)
        XCTAssertEqual(answers, [nil])
    }
}
