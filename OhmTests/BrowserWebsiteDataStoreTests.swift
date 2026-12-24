import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserWebsiteDataStoreTests: XCTestCase {
    /// A review that opens a copy of the installed session carries the
    /// installed profile IDs. The stores it opens and removes must never be the
    /// installed app's, and relaunching the same review finds its own again.
    func testNamedIsolatedLaunchNeverOpensOrRemovesTheInstalledProfileStores() async throws {
        let profile = UUID()
        let installed = BrowserLaunchEnvironment(values: [:], isXCTestRuntime: false)
        let review = Self.namedIsolatedLaunch("review-a")
        let reviewStore = review.websiteDataStoreIdentifier(forProfileID: profile)

        XCTAssertEqual(installed.websiteDataStoreIdentifier(forProfileID: profile), profile)
        XCTAssertNotEqual(reviewStore, profile)
        XCTAssertEqual(
            Self.namedIsolatedLaunch("review-a").websiteDataStoreIdentifier(forProfileID: profile), reviewStore)
        XCTAssertNotEqual(
            Self.namedIsolatedLaunch("review-b").websiteDataStoreIdentifier(forProfileID: profile), reviewStore)
        XCTAssertNotEqual(review.websiteDataStoreIdentifier(forProfileID: UUID()), reviewStore)

        let installedStores = [profile, BrowserLegacyExtensionWebsiteDataStore.identifier(forProfileID: profile)]
        var removed: [UUID] = []
        let remover = WebKitBrowserWebsiteDataStoreRemover(
            identifierProvider: { installedStores + [reviewStore] },
            removeDataStore: { removed.append($0) },
            clearDataStore: { _ in XCTFail("No fallback should be needed") },
            completeCleanup: { _ in },
            storeIdentifier: { review.websiteDataStoreIdentifier(forProfileID: $0) })
        try await remover.removeProfile(profile, ephemeral: false)
        XCTAssertEqual(removed, [reviewStore])
    }

    func testSiteDataMatchingIncludesTheHostAndItsParentRecords() {
        XCTAssertTrue(
            BrowserWebsiteDataStore.matchesDataRecord(
                displayName: "localhost",
                host: "api.localhost"
            )
        )
        XCTAssertTrue(
            BrowserWebsiteDataStore.matchesDataRecord(
                displayName: "api.localhost",
                host: "api.localhost"
            )
        )
        XCTAssertFalse(
            BrowserWebsiteDataStore.matchesDataRecord(
                displayName: "notlocalhost.example",
                host: "localhost"
            )
        )
    }

    func testSiteCookieRemovalIncludesParentDomainsButNotUnrelatedSites() {
        XCTAssertTrue(BrowserWebsiteDataStore.includesCookieDomainForRemoval("localhost", host: "api.localhost"))
        XCTAssertTrue(
            BrowserWebsiteDataStore.includesCookieDomainForRemoval(
                ".localhost",
                host: "api.localhost"
            )
        )
        XCTAssertTrue(
            BrowserWebsiteDataStore.includesCookieDomainForRemoval(
                "api.localhost",
                host: "api.localhost"
            )
        )
        XCTAssertFalse(
            BrowserWebsiteDataStore.includesCookieDomainForRemoval(
                ".example.com",
                host: "api.localhost"
            )
        )
    }

    /// A page that moves between engines takes its site's cookies along, whole,
    /// and no other site's.
    func testASitesCookiesLeaveAndEnterAStoreWholeAndAloneInIt() async throws {
        func cookie(
            _ name: String, _ domain: String, hostOnly: Bool = false, expires: Date? = nil, httpOnly: Bool = true,
            sameSite: CookieSameSite = .lax, partition: String? = nil
        ) -> SiteCookie {
            SiteCookie(
                name: name, value: "v-\(name)", domain: domain, hostOnly: hostOnly, path: "/", expires: expires,
                secure: true, httpOnly: httpOnly, sameSite: sameSite, partition: partition)
        }
        // Whole seconds, and within the 400 days an engine keeps any cookie.
        let expiry = Date(
            timeIntervalSinceReferenceDate: (Date.now.timeIntervalSinceReferenceDate + 2_592_000).rounded())
        let site = [
            cookie("session", "example.com"),
            cookie("__Host-id", "www.example.com", hostOnly: true, sameSite: .strict),
            cookie("kept", "mail.example.com", expires: expiry, httpOnly: false),
            cookie("widget", "chat.test", hostOnly: true, sameSite: .none, partition: "https://example.com"),
            cookie("SID", "accounts.test"),
        ]
        let others = [
            cookie("other", "example.org"), cookie("lookalike", "notexample.com"),
            cookie("widget", "chat.test", hostOnly: true, sameSite: .none),
            cookie("mail", "mail.accounts.test", hostOnly: true),
        ]
        let store = WKWebsiteDataStore.nonPersistent()
        await withCheckedContinuation { continuation in
            BrowserWebsiteDataStore.keep(site + others, in: store) { continuation.resume() }
        }
        let carried = await BrowserWebsiteDataStore.siteCookies(
            of: "www.example.com", signingInAt: ["accounts.test"], in: store)
        XCTAssertEqual(carried.sorted { $0.name < $1.name }, site.sorted { $0.name < $1.name })

        let unrelated = await BrowserWebsiteDataStore.siteCookies(of: "example.net", signingInAt: [], in: store)
        XCTAssertEqual(unrelated, [])
    }

    func testRemovingAProfileAlsoRemovesItsLegacyHostedExtensionStore() async throws {
        let profile = UUID()
        let hostedID = BrowserLegacyExtensionWebsiteDataStore.identifier(forProfileID: profile)
        var removed: [UUID] = []
        let remover = WebKitBrowserWebsiteDataStoreRemover(
            identifierProvider: { [profile, hostedID] },
            removeDataStore: { removed.append($0) },
            clearDataStore: { _ in XCTFail("No fallback should be needed") })
        try await remover.removePersistentDataStore(forProfile: profile)
        XCTAssertEqual(removed, [profile, hostedID])
        XCTAssertNotEqual(hostedID, profile)
    }

    private static func namedIsolatedLaunch(_ isolationID: String) -> BrowserLaunchEnvironment {
        BrowserLaunchEnvironment(
            values: ["OHM_ISOLATED_SESSION": "1", "OHM_ISOLATED_PERSISTENCE_ID": isolationID],
            isXCTestRuntime: false)
    }
}
