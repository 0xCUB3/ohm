import CryptoKit
import Foundation
import SQLite3
import Synchronization
import Testing
@testable import OhmCore

private func url(_ string: String) -> URL {
    guard let url = URL(string: string) else { fatalError("bad test URL: \(string)") }
    return url
}

// MARK: - PublicSuffix

@Suite("PublicSuffix")
struct PublicSuffixTests {
    @Test("Registrable domain for multi-part and hosting suffixes")
    func registrableDomains() {
        let cases: [(input: String, expected: String)] = [
            ("www.bbc.co.uk", "bbc.co.uk"),
            ("news.bbc.co.uk", "bbc.co.uk"),
            ("bbc.co.uk", "bbc.co.uk"),
            ("www.bbc.org.uk", "bbc.org.uk"),
            ("shop.example.com.au", "example.com.au"),
            ("kyoto.example.co.jp", "example.co.jp"),
            ("www.uol.com.br", "uol.com.br"),
            ("a.b.co.in", "b.co.in"),
            ("nz.example.co.nz", "example.co.nz"),
            ("project.user.github.io", "user.github.io"),
            ("user.github.io", "user.github.io"),
            ("preview.myapp.vercel.app", "myapp.vercel.app"),
            ("site.netlify.app", "site.netlify.app"),
            ("a.pages.dev", "a.pages.dev"),
            ("api.myproj.appspot.com", "myproj.appspot.com"),
            ("bucket.s3.amazonaws.com", "bucket.s3.amazonaws.com"),
            ("www.example.com", "example.com"),
            ("example.com", "example.com"),
        ]
        for (input, expected) in cases {
            #expect(PublicSuffix.etldPlusOne(for: input) == expected, "input \(input)")
        }
    }

    @Test("Normalizes case, trailing dots, IP literals, and localhost")
    func normalization() {
        #expect(PublicSuffix.etldPlusOne(for: "WWW.Example.COM.") == "example.com")
        #expect(PublicSuffix.etldPlusOne(for: "localhost") == "localhost")
        #expect(PublicSuffix.etldPlusOne(for: "127.0.0.1") == "127.0.0.1")
        #expect(PublicSuffix.etldPlusOne(for: "[::1]") == "::1")
        #expect(PublicSuffix.etldPlusOne(for: url("https://www.bbc.co.uk/news")) == "bbc.co.uk")
    }
}

// MARK: - CleanURL

@Suite("CleanURL")
struct CleanURLTests {
    @Test("Strips global tracking parameters and keeps real ones")
    func globalTracking() {
        let result = CleanURL.clean(url("https://example.com/post?id=7&utm_source=news&utm_medium=email&fbclid=abc"))
        #expect(result.url.absoluteString == "https://example.com/post?id=7")
        #expect(result.removedCount == 3)

        let many = CleanURL.clean(url("https://shop.test/?gclid=1&msclkid=2&mc_eid=3&_hsenc=4&igshid=5&q=boots"))
        #expect(many.url.absoluteString == "https://shop.test/?q=boots")
        #expect(many.removedCount == 5)
    }

    @Test("Leaves URLs without tracking parameters untouched")
    func cleanURLIsUntouched() {
        let input = url("https://example.com/a?b=1")
        let result = CleanURL.clean(input)
        #expect(result.url == input)
        #expect(result.removedCount == 0)
    }

    @Test("YouTube keeps t= and strips si, pp, and feature")
    func youTube() {
        let result = CleanURL.clean(url("https://www.youtube.com/watch?v=abc123&t=42s&si=XYZ&feature=share&pp=ygU"))
        #expect(result.url.absoluteString == "https://www.youtube.com/watch?v=abc123&t=42s")
        #expect(result.removedCount == 3)

        let short = CleanURL.clean(url("https://youtu.be/abc123?si=XYZ&t=10"))
        #expect(short.url.absoluteString == "https://youtu.be/abc123?t=10")
    }

    @Test("si is stripped only on its own hosts")
    func siIsHostScoped() {
        let spotify = CleanURL.clean(url("https://open.spotify.com/track/xyz?si=abc"))
        #expect(spotify.url.absoluteString == "https://open.spotify.com/track/xyz")

        let elsewhere = CleanURL.clean(url("https://example.com/?si=keep"))
        #expect(elsewhere.url.absoluteString == "https://example.com/?si=keep")
        #expect(elsewhere.removedCount == 0)
    }

    @Test("X and Twitter strip s and t; NYTimes strips smid")
    func socialHosts() {
        let x = CleanURL.clean(url("https://x.com/user/status/1?s=20&t=abc"))
        #expect(x.url.absoluteString == "https://x.com/user/status/1")
        let twitter = CleanURL.clean(url("https://twitter.com/user?t=abc"))
        #expect(twitter.url.absoluteString == "https://twitter.com/user")
        let times = CleanURL.clean(url("https://www.nytimes.com/2026/01/01/story.html?smid=url-share"))
        #expect(times.url.absoluteString == "https://www.nytimes.com/2026/01/01/story.html")
    }

    @Test("Amazon product URLs canonicalize to /dp/ASIN")
    func amazonCanonical() {
        let result = CleanURL.clean(url("https://www.amazon.com/Some-Product-Name/dp/B08N5WRWNW/ref=sr_1_1?keywords=x&ref_=nav"))
        #expect(result.url.absoluteString == "https://www.amazon.com/dp/B08N5WRWNW")

        let gp = CleanURL.clean(url("https://www.amazon.co.uk/gp/product/B000000001/ref=ox_sc_act?th=1"))
        #expect(gp.url.absoluteString == "https://www.amazon.co.uk/dp/B000000001")
    }

    @Test("Amazon non-product URLs drop ref path segments and ref_ query items")
    func amazonRefs() {
        let result = CleanURL.clean(url("https://www.amazon.com/s/ref=nb_sb?k=desk&ref_=nav_logo"))
        #expect(result.url.absoluteString == "https://www.amazon.com/s?k=desk")
    }

    @Test("Unwraps Google, Facebook, and Outlook SafeLinks redirects before cleaning")
    func redirectUnwrap() {
        let google = CleanURL.clean(url("https://www.google.com/url?q=https://example.com/article&sa=D&usg=AOvVaw"))
        #expect(google.url.absoluteString == "https://example.com/article")
        #expect(google.removedCount == 1)

        let facebook = CleanURL.clean(url("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2Fpage&h=AT0x"))
        #expect(facebook.url.absoluteString == "https://example.org/page")

        let safelinks = CleanURL.clean(url("https://nam02.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.com%2Fdocs%3Futm_source%3Dmail&data=05"))
        #expect(safelinks.url.absoluteString == "https://example.com/docs")
        #expect(safelinks.removedCount == 2)

        let plainSearch = CleanURL.clean(url("https://www.google.com/search?q=swift"))
        #expect(plainSearch.url.absoluteString == "https://www.google.com/search?q=swift")
    }

    @Test("Strips 2025-2026 trackers (srsltid, _gl, igsh, utm_id, rdid) and keeps real params")
    func modernTrackers() {
        let cases: [(String, String, Int)] = [
            ("https://shop.test/item?srsltid=AfmBOoq1&color=red", "https://shop.test/item?color=red", 1),
            ("https://docs.test/page?_gl=1*abc*_ga*MTIz&lang=en", "https://docs.test/page?lang=en", 1),
            ("https://www.instagram.com/p/Cx1/?igsh=MWQ1ZGUx&img_index=2", "https://www.instagram.com/p/Cx1/?img_index=2", 1),
            ("https://news.test/a?utm_id=spring&id=42", "https://news.test/a?id=42", 1),
            ("https://news.test/a?rdid=x9Y&page=3", "https://news.test/a?page=3", 1),
            ("https://news.test/a?SRSLTID=1&_GL=2&rdid=3&utm_id=4&igsh=5", "https://news.test/a", 5)
        ]
        for (raw, expected, count) in cases {
            let cleaned = CleanURL.clean(url(raw))
            #expect(cleaned.url.absoluteString == expected, "\(raw)")
            #expect(cleaned.removedCount == count, "\(raw)")
        }
        // Look-alike names stay: only exact tracker names match.
        let lookalike = url("https://shop.test/?gl=us&srsltid_note=1&rd=2")
        #expect(CleanURL.clean(lookalike).url == lookalike)
    }

    @Test("Unwraps mobile Facebook and out.reddit.com redirects, then cleans the target")
    func modernRedirectUnwrap() {
        let mobileFacebook = CleanURL.clean(url("https://lm.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2Fpage%3Fid%3D7%26fbclid%3DIwAR&h=AT0x"))
        #expect(mobileFacebook.url.absoluteString == "https://example.org/page?id=7")
        #expect(mobileFacebook.removedCount == 2)

        let reddit = CleanURL.clean(url("https://out.reddit.com/t3_1abcde?url=https%3A%2F%2Fexample.com%2Fpost%3Fq%3Dswift%26utm_source%3Dreddit&token=AQAA&app_name=web"))
        #expect(reddit.url.absoluteString == "https://example.com/post?q=swift")
        #expect(reddit.removedCount == 2)

        // Only the link shim path unwraps, and a non-web target is left alone.
        let profile = url("https://lm.facebook.com/profile.php?u=https%3A%2F%2Fexample.org")
        #expect(CleanURL.clean(profile).url == profile)
        let script = url("https://out.reddit.com/t3_1?url=javascript%3Aalert(1)")
        #expect(CleanURL.clean(script).url == script)
        let lookalike = url("https://out.reddit.com.evil.test/?url=https%3A%2F%2Fexample.com")
        #expect(CleanURL.clean(lookalike).url == lookalike)
    }

    @Test("Google and Amazon rules match exact registrable domains, not look-alikes")
    func lookAlikeHostsIgnored() {
        for host in ["google.evil.com", "google.evil", "www.google.attacker.org"] {
            let link = "https://\(host)/url?q=https://example.com/"
            #expect(CleanURL.clean(url(link)).url.host == host, "unwrapped a redirect on \(host)")
        }
        let regional = CleanURL.clean(url("https://www.google.co.uk/url?q=https://example.com/a"))
        #expect(regional.url.absoluteString == "https://example.com/a")

        for host in ["amazon.evil.com", "amazon.evil", "www.amazon.attacker.org"] {
            let link = "https://\(host)/x/dp/B08N5WRWNW?ref=abc"
            #expect(CleanURL.clean(url(link)).url.absoluteString == link, "treated \(host) as Amazon")
        }
    }

    @Test("Redirect targets without a host are not unwrapped")
    func emptyHostRedirectRefused() {
        for target in ["https:///evil", "https:evil", "http://"] {
            let encoded = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? target
            let result = CleanURL.clean(url("https://www.google.com/url?q=\(encoded)"))
            #expect(result.url.host == "www.google.com", "unwrapped to \(target)")
            #expect(result.removedCount == 0)
        }
    }

    @Test("Markdown link escapes brackets in the title and parentheses in the URL")
    func markdownLink() {
        #expect(CleanURL.markdownLink(title: "Read [this]", url: url("https://swift.org/docs")) == "[Read [this\\]](https://swift.org/docs)")
        let wiki = url("https://en.wikipedia.org/wiki/Swift_(programming_language)")
        #expect(CleanURL.markdownLink(title: "Swift", url: wiki) == "[Swift](https://en.wikipedia.org/wiki/Swift_%28programming_language%29)")
    }
}

// MARK: - LinkRouter

@Suite("LinkRouter")
struct LinkRouterTests {
    let personal = BrowserSpace(profileID: UUID(), name: "Personal")
    let work = BrowserSpace(profileID: UUID(), name: "Work", kind: .project)
    let privateSpace = BrowserSpace(profileID: UUID(), name: "Private", kind: .private, isLocked: true)
    let now = Date()

    var spaces: [BrowserSpace] { [personal, work, privateSpace] }

    func visits(_ count: Int, in space: BrowserSpace, host: String, daysAgo: Double = 1) -> HistoryEntry {
        HistoryEntry(
            urlString: "https://\(host)/", title: host, etld1: host, spaceID: space.id,
            visitCount: count, lastVisit: now.addingTimeInterval(-daysAgo * 86_400)
        )
    }

    func route(
        _ link: String, bundle: String? = nil, rules: [RouteRule] = [], history: [HistoryEntry] = []
    ) -> UUID {
        LinkRouter.targetSpaceID(
            for: url(link), sourceBundleID: bundle, spaces: spaces, rules: rules, history: history,
            fallbackSpaceID: personal.id, now: now
        )
    }

    @Test("Explicit host rule beats app rule and affinity")
    func hostRuleWins() {
        let rules = [
            RouteRule(host: "github.com", spaceID: work.id),
            RouteRule(sourceBundleID: "com.apple.Safari", spaceID: personal.id),
        ]
        let history = [visits(10, in: personal, host: "gist.github.com")]
        #expect(route("https://gist.github.com/x", bundle: "com.apple.Safari", rules: rules, history: history) == work.id)
    }

    @Test("App rule beats affinity")
    func appRuleBeatsAffinity() {
        let rules = [RouteRule(sourceBundleID: "com.tinyspeck.slackmacgap", spaceID: work.id)]
        let history = [visits(10, in: personal, host: "example.org")]
        #expect(route("https://example.org/", bundle: "com.tinyspeck.slackmacgap", rules: rules, history: history) == work.id)
    }

    @Test("Affinity needs at least 5 visits and an 80% share in one Space")
    func affinityThresholds() {
        #expect(route("https://a.example.net/", history: [visits(4, in: work, host: "example.net")]) == personal.id)
        #expect(route("https://a.example.net/", history: [visits(5, in: work, host: "example.net")]) == work.id)
        // 5 of 7 visits is about 71%, below the 80% bar.
        let split = [visits(5, in: work, host: "example.net"), visits(2, in: personal, host: "example.net")]
        #expect(route("https://example.net/", history: split) == personal.id)
        // 8 of 10 is exactly 80%.
        let boundary = [visits(8, in: work, host: "example.net"), visits(2, in: personal, host: "example.net")]
        #expect(route("https://example.net/", history: boundary) == work.id)
    }

    @Test("Visits older than 30 days do not count toward affinity")
    func affinityWindow() {
        let stale = [visits(10, in: work, host: "example.net", daysAgo: 31)]
        #expect(route("https://example.net/", history: stale) == personal.id)
    }

    @Test("Private Spaces never receive app-rule or affinity routing")
    func privateExcludedFromRouting() {
        let rules = [RouteRule(sourceBundleID: "com.apple.Safari", spaceID: privateSpace.id)]
        #expect(route("https://example.org/", bundle: "com.apple.Safari", rules: rules) == personal.id)

        let privateHistory = [visits(10, in: privateSpace, host: "example.net")]
        #expect(route("https://example.net/", history: privateHistory) == personal.id)
    }

    @Test("Private visits never feed affinity toward a non-private Space")
    func privateVisitsDoNotCount() {
        // Five private visits plus one work visit is six total, but only one counts.
        let history = [visits(5, in: privateSpace, host: "example.net"), visits(1, in: work, host: "example.net")]
        #expect(route("https://example.net/", history: history) == personal.id)
    }

    @Test("No rule, not even a learned correction, routes into a Private Space")
    func rulesNeverReachPrivate() {
        let explicit = [RouteRule(host: "example.com", spaceID: privateSpace.id)]
        #expect(route("https://www.example.com/", rules: explicit) == personal.id)
        let correction = [RouteRule(host: "example.com", spaceID: privateSpace.id, isCorrection: true)]
        #expect(route("https://www.example.com/", rules: correction) == personal.id)
        // An older routable rule for the same host still applies when a newer one targets Private.
        let shadowed = [RouteRule(host: "example.com", spaceID: work.id)] + correction
        #expect(route("https://www.example.com/", rules: shadowed) == work.id)
    }

    @Test("Correction learning window is 10 minutes and only for external tabs")
    func correctionWindow() {
        let external = { (age: TimeInterval) in
            BrowserTab(spaceID: UUID(), title: "t", urlString: "https://example.com", openedBy: .external, openedAt: now.addingTimeInterval(-age))
        }
        #expect(LinkRouter.shouldLearnCorrection(tab: external(60), now: now))
        #expect(LinkRouter.shouldLearnCorrection(tab: external(600), now: now))
        #expect(!LinkRouter.shouldLearnCorrection(tab: external(601), now: now))
        #expect(!LinkRouter.shouldLearnCorrection(tab: external(-5), now: now))

        let user = BrowserTab(spaceID: UUID(), title: "t", urlString: "https://example.com", openedBy: .user, openedAt: now)
        #expect(!LinkRouter.shouldLearnCorrection(tab: user, now: now))
    }
}

// MARK: - EngineRouter

@Suite("EngineRouter")
struct EngineRouterTests {
    func policy(_ host: String, pin: BrowserEngine?) -> SitePolicy {
        SitePolicy(profileID: UUID(), etld1: host, enginePin: pin)
    }

    func engine(_ link: String, pin: BrowserEngine? = nil, capability: Bool = false) -> BrowserEngine {
        let site = pin.map { policy(PublicSuffix.etldPlusOne(for: url(link)), pin: $0) }
        return EngineRouter.engine(for: url(link), sitePolicy: site, requiresChromiumCapability: capability)
    }

    @Test("FairPlay DRM domains are always WebKit, even when pinned or capability-requested")
    func fairPlayInvariant() {
        let drm = [
            "https://www.netflix.com/watch/1", "https://tv.apple.com/show", "https://www.disneyplus.com/",
            "https://www.max.com/", "https://www.hulu.com/", "https://www.primevideo.com/",
        ]
        for link in drm {
            #expect(engine(link, pin: .compatibility, capability: true) == .webkit, "link \(link)")
            #expect(engine(link, capability: true) == .webkit, "link \(link)")
        }
    }

    @Test("A user pin decides for ordinary sites")
    func userPin() {
        #expect(engine("https://example.org/", pin: .compatibility) == .compatibility)
        #expect(engine("https://discord.com/channels/1", pin: .webkit) == .webkit)
        #expect(engine("https://example.org/", pin: .webkit, capability: true) == .webkit)
    }

    @Test("An explicit Chromium capability request selects compatibility")
    func capabilityRequest() {
        #expect(engine("https://example.org/", capability: true) == .compatibility)
    }

    @Test("Curated compatibility domains select compatibility")
    func curatedDomains() {
        #expect(engine("https://discord.com/channels/1") == .compatibility)
        #expect(engine("https://chromewebstore.google.com/") == .compatibility)
    }

    @Test("Matching is by domain boundary, not by substring")
    func domainBoundaries() {
        #expect(engine("https://maximum.com/", capability: true) == .compatibility)
        #expect(engine("https://notnetflix.com/") == .webkit)
    }

    @Test("Defaults to WebKit")
    func defaultWebKit() {
        #expect(engine("https://webkit.org") == .webkit)
        #expect(engine("https://google.com") == .webkit)
    }
}

// MARK: - Storage

@Suite("SitePolicy")
struct SitePolicyTests {
    @Test("Policies saved before the Doctor fields existed decode with both fixes off")
    func decodesLegacyPolicy() throws {
        let fresh = SitePolicy(profileID: UUID(), etld1: "example.com", cosmeticFiltersDisabled: true, allowThirdPartySignIn: true)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as? [String: Any])
        legacy["cosmeticFiltersDisabled"] = nil
        legacy["allowThirdPartySignIn"] = nil

        let decoded = try JSONDecoder().decode(SitePolicy.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.etld1 == "example.com")
        #expect(!decoded.cosmeticFiltersDisabled)
        #expect(!decoded.allowThirdPartySignIn)
    }

    @Test("Doctor fields survive a round trip")
    func roundTripsDoctorFields() throws {
        let policy = SitePolicy(profileID: UUID(), etld1: "example.com", cosmeticFiltersDisabled: true, allowThirdPartySignIn: true)
        let decoded = try JSONDecoder().decode(SitePolicy.self, from: JSONEncoder().encode(policy))
        #expect(decoded == policy)
    }
}

@Suite("OhmStorage")
struct OhmStorageTests {
    func tempPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("ohm-\(UUID().uuidString).sqlite").path
    }

    func removeDatabase(_ path: String) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    /// Reads a PRAGMA through an independent connection, so the assertion does not trust OhmStorage.
    func pragma(_ path: String, _ name: String) -> String {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return "open failed" }
        defer { sqlite3_close_v2(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA \(name)", -1, &stmt, nil) == SQLITE_OK else { return "prepare failed" }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return "no row" }
        return sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
    }

    /// Stored (compressed) size of every blob, read through an independent connection.
    func storedSizes(_ path: String) -> [String: Int64] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_close_v2(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT sha256, stored_size FROM blobs", -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var sizes: [String: Int64] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            sizes[String(cString: sqlite3_column_text(stmt, 0))] = sqlite3_column_int64(stmt, 1)
        }
        return sizes
    }

    func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    @Test("Opens in WAL mode with incremental auto-vacuum")
    func walMode() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        _ = try OhmStorage(path: path)
        #expect(pragma(path, "journal_mode") == "wal")
        #expect(pragma(path, "auto_vacuum") == "2")
    }

    @Test("Snapshots and drafts round-trip, and drafts upsert on the same key")
    func snapshotsAndDrafts() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        let storage = try OhmStorage(path: path)

        #expect(try storage.loadSnapshot(key: "state") == nil)
        let json = Data(#"{"tabs":[]}"#.utf8)
        try storage.saveSnapshot(json, key: "state")
        #expect(try storage.loadSnapshot(key: "state") == json)

        let draft = SavedDraft(origin: "https://forms.example", urlString: "https://forms.example/a", fieldSignature: "comment", text: "first")
        try storage.saveDraft(draft)
        var revised = draft
        revised.text = "second"
        try storage.saveDraft(revised)
        let loaded = try storage.loadDraft(origin: draft.origin, urlString: draft.urlString, fieldSignature: draft.fieldSignature)
        #expect(loaded?.text == "second")
    }

    @Test("Blob store round-trips content and reports its SHA-256 digest")
    func blobRoundTrip() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        let storage = try OhmStorage(path: path)

        let compressible = Data(String(repeating: "ohm browser state ", count: 4_000).utf8)
        let sha = try storage.putBlob(compressible)
        let expected = SHA256.hash(data: compressible).map { String(format: "%02x", $0) }.joined()
        #expect(sha == expected)
        #expect(try storage.getBlob(sha256: sha) == compressible)
        #expect(try storage.putBlob(compressible) == sha)

        let random = randomBytes(50_000)
        let randomSHA = try storage.putBlob(random)
        #expect(try storage.getBlob(sha256: randomSHA) == random)

        let empty = try storage.putBlob(Data())
        #expect(try storage.getBlob(sha256: empty) == Data())
        #expect(try storage.getBlob(sha256: String(repeating: "0", count: 64)) == nil)
    }

    @Test("LRU eviction removes the least recently accessed blob first")
    func lruEviction() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        let storage = try OhmStorage(path: path)

        let a = try storage.putBlob(randomBytes(20_000))
        let b = try storage.putBlob(randomBytes(20_000))
        let c = try storage.putBlob(randomBytes(20_000))
        _ = try storage.getBlob(sha256: a)  // touch A, leaving B as the oldest

        let sizes = storedSizes(path)
        let budget = (sizes[a] ?? 0) + (sizes[c] ?? 0)
        try storage.evictIfNeeded(maxBytes: budget)

        #expect(try storage.getBlob(sha256: b) == nil)
        #expect(try storage.getBlob(sha256: a) != nil)
        #expect(try storage.getBlob(sha256: c) != nil)
    }

    /// Reads one blob's refcount through an independent connection.
    func refcount(_ path: String, _ sha: String) -> Int64? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close_v2(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT refcount FROM blobs WHERE sha256 = '\(sha)'", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    @Test("Concurrent puts of the same bytes from two connections upsert one row")
    func atomicBlobUpsert() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        let first = try OhmStorage(path: path)
        let second = try OhmStorage(path: path)
        let payload = randomBytes(4_096)
        let writers = 40
        let failures = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: writers) { index in
            do { _ = try (index.isMultiple(of: 2) ? first : second).putBlob(payload) } catch { failures.withLock { $0 += 1 } }
        }
        let sha = OhmStorage.digest(payload)
        #expect(failures.withLock { $0 } == 0)
        #expect(refcount(path, sha) == Int64(writers))
        #expect(try first.getBlob(sha256: sha) == payload)
    }

    @Test("A stored raw_size over 64 MB is rejected as corrupt before any buffer is allocated")
    func oversizedRawSizeRejected() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        let storage = try OhmStorage(path: path)
        let sha = try storage.putBlob(Data("small".utf8))

        var db: OpaquePointer?
        #expect(sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        for size in [Int64(64 * 1024 * 1024 + 1), Int64.max, -1] {
            #expect(sqlite3_exec(db, "UPDATE blobs SET raw_size = \(size) WHERE sha256 = '\(sha)'", nil, nil, nil) == SQLITE_OK)
            #expect(throws: StorageError.corruptBlob(sha256: sha)) { try storage.getBlob(sha256: sha) }
        }
        sqlite3_close_v2(db)
    }

    @Test("Blobs over 64 MB are refused on write")
    func oversizedPutRefused() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        let storage = try OhmStorage(path: path)
        #expect(throws: StorageError.blobTooLarge) { try storage.putBlob(Data(count: 64 * 1024 * 1024 + 1)) }
    }

    @Test("Eviction does nothing when the store is within budget")
    func evictionWithinBudget() throws {
        let path = tempPath()
        defer { removeDatabase(path) }
        let storage = try OhmStorage(path: path)
        let sha = try storage.putBlob(randomBytes(5_000))
        try storage.evictIfNeeded(maxBytes: 1_000_000)
        #expect(try storage.getBlob(sha256: sha) != nil)
    }
}

// MARK: - BrowserStore

@MainActor
@Suite("BrowserStore")
struct BrowserStoreTests {
    let day: TimeInterval = 86_400
    let now = Date()

    /// A store with no seeded tabs, so each test controls the tab set exactly.
    func emptyStore() -> BrowserStore {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        store.tabs = []
        store.splitSessionBySpace = [:]
        store.activeTabIDBySpace = [:]
        return store
    }

    func tab(
        _ title: String, in spaceID: UUID, daysIdle: Double = 30, kind: TabKind = .tab,
        customize: (inout BrowserTab) -> Void = { _ in }
    ) -> BrowserTab {
        var tab = BrowserTab(
            spaceID: spaceID, kind: kind, title: title, urlString: "https://\(title.lowercased()).example",
            lastActiveAt: now.addingTimeInterval(-daysIdle * day)
        )
        customize(&tab)
        return tab
    }

    // MARK: Auto-archive

    @Test("Auto-archive skips pinned, favorite, live-media, dirty-form, split, private, and recent tabs")
    func archiveEligibility() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let privateID = store.spaces[2].id

        let stale = tab("Stale", in: personal)
        let pinned = tab("Pinned", in: personal, kind: .pinned)
        let favorite = tab("Favorite", in: personal, kind: .favorite)
        let audio = tab("Audio", in: personal) { $0.isPlayingAudio = true }
        let mic = tab("Mic", in: personal) { $0.isCapturingMic = true }
        let camera = tab("Camera", in: personal) { $0.isCapturingCamera = true }
        let dirty = tab("Dirty", in: personal) { $0.hasDirtyForm = true }
        let secret = tab("Secret", in: privateID)
        let recent = tab("Recent", in: personal, daysIdle: 1)
        let workStale = tab("WorkStale", in: work)
        let splitA = tab("SplitA", in: personal)
        let splitB = tab("SplitB", in: personal)

        store.tabs = [stale, pinned, favorite, audio, mic, camera, dirty, secret, recent, workStale, splitA, splitB]
        store.splitSessionBySpace = [personal: SplitSession(primaryTabID: splitA.id, secondaryTabID: splitB.id)]

        let archived = Set(store.archiveStaleTabs(threshold: 7 * day, now: now))
        #expect(archived == [stale.id, workStale.id])
        #expect(store.tab(stale.id)?.archivedAt == now)
        #expect(store.tab(pinned.id)?.archivedAt == nil)
        #expect(store.tab(splitA.id)?.archivedAt == nil)
        #expect(store.tab(secret.id)?.archivedAt == nil)
    }

    @Test("Archiving the active tab repairs the Space's active selection")
    func archiveRepairsActiveTab() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let stale = tab("Stale", in: personal)
        let fresh = tab("Fresh", in: personal, daysIdle: 0)
        store.tabs = [stale, fresh]
        store.activeTabIDBySpace = [personal: stale.id]

        store.archiveStaleTabs(threshold: 7 * day, now: now)
        #expect(store.activeTabIDBySpace[personal] == fresh.id)
    }

    // MARK: Command bar

    func tabID(_ result: CommandBarResult) -> UUID? {
        if case .openTab(let id) = result.kind { return id }
        if case .archivedTab(let id) = result.kind { return id }
        return nil
    }

    @Test("Exact title match outranks prefix match")
    func exactBeatsPrefix() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let exact = tab("WebKit", in: personal, daysIdle: 0)
        let prefix = tab("WebKit blog", in: personal, daysIdle: 0)
        store.tabs = [prefix, exact]

        let results = store.rankCommandBar(query: "webkit")
        #expect(tabID(results[0]) == exact.id)
        #expect(tabID(results[1]) == prefix.id)
    }

    @Test("Ranking keeps exact > prefix > word prefix > substring tiers and drops non-matches")
    func scoreTiers() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let substring = tab("Typeswift", in: personal, daysIdle: 0)
        let word = tab("Learn Swift", in: personal, daysIdle: 0)
        let prefix = tab("Swiftly", in: personal, daysIdle: 0)
        let exact = tab("Swift", in: personal, daysIdle: 0)
        let miss = tab("Kettle", in: personal, daysIdle: 0)
        store.tabs = [miss, substring, word, prefix, exact]

        let ranked = store.rankCommandBar(query: "swift").compactMap(tabID)
        #expect(ranked == [exact.id, prefix.id, word.id, substring.id])
    }

    @Test("Open tab in the active Space outranks an equal match elsewhere")
    func activeSpaceBonus() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        store.activeSpaceID = personal
        let here = tab("Swift Evolution", in: personal, daysIdle: 0)
        let there = tab("Swift Evolution", in: work, daysIdle: 0)
        store.tabs = [there, here]

        let results = store.rankCommandBar(query: "swift evolution")
        #expect(tabID(results[0]) == here.id)
    }

    @Test("Archived tabs rank below open ones and are labeled as archived")
    func archivedRanksLower() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let open = tab("Kettle", in: personal, daysIdle: 0)
        let archived = tab("Kettle", in: personal) { $0.archivedAt = self.now }
        store.tabs = [archived, open]

        let results = store.rankCommandBar(query: "kettle")
        #expect(tabID(results[0]) == open.id)
        if case .archivedTab(let id) = results[1].kind {
            #expect(id == archived.id)
        } else {
            Issue.record("expected the archived tab second")
        }
    }

    @Test("Private Space tabs and history stay out of results unless that Space is active and unlocked")
    func privateHiddenUnlessActive() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let privateID = store.spaces[2].id
        let secret = tab("Vault", in: privateID, daysIdle: 0)
        store.tabs = [secret]
        store.history = [HistoryEntry(urlString: "https://vault.example/", title: "Vault history", etld1: "vault.example", spaceID: privateID)]

        // The only result allowed while hidden is the trailing web-search fallback.
        func isSearchOnly(_ results: [CommandBarResult]) -> Bool {
            results.allSatisfy { if case .search = $0.kind { return true } else { return false } }
        }
        store.activeSpaceID = personal
        #expect(isSearchOnly(store.rankCommandBar(query: "vault")))

        store.activeSpaceID = privateID
        #expect(isSearchOnly(store.rankCommandBar(query: "vault")), "a locked Private Space leaked into results")

        store.spaces[2].isLocked = false
        let visible = store.rankCommandBar(query: "vault")
        #expect(visible.contains { tabID($0) == secret.id })
        #expect(!isSearchOnly(visible))
    }

    @Test("Empty query lists open tabs by recency, then commands, and omits archived tabs")
    func emptyQueryRecency() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let older = tab("Older", in: personal, daysIdle: 2)
        let newer = tab("Newer", in: personal, daysIdle: 0)
        let archived = tab("Gone", in: personal, daysIdle: 0) { $0.archivedAt = self.now }
        store.tabs = [older, newer, archived]

        let results = store.rankCommandBar(query: "")
        #expect(results.prefix(2).map(\.title) == ["Newer", "Older"])
        #expect(results.dropFirst(2).allSatisfy { if case .command = $0.kind { true } else { false } })

        let tabsOnly = store.rankCommandBar(query: "", scope: .tabs)
        #expect(tabsOnly.map(\.title) == ["Newer", "Older"])
    }

    @Test("The Commands scope lists every command before anything is typed")
    func emptyCommandScope() {
        let results = emptyStore().rankCommandBar(query: "", scope: .commands)
        #expect(!results.isEmpty)
        #expect(results.allSatisfy { if case .command = $0.kind { true } else { false } })
    }

    @Test("Typed domains offer navigation, and search is always last")
    func navigateAndSearch() {
        let store = emptyStore()
        let results = store.rankCommandBar(query: "example.org")
        #expect(results.contains { if case .navigate("https://example.org") = $0.kind { true } else { false } })
        if case .search = results.last?.kind {} else { Issue.record("search should rank last") }

        let nothing = store.rankCommandBar(query: "qqq zzz")
        #expect(nothing.count == 1)
    }

    @Test("Scope filters results to commands")
    func commandScope() {
        let store = emptyStore()
        let results = store.rankCommandBar(query: "archive", scope: .commands)
        #expect(!results.isEmpty)
        #expect(results.allSatisfy { if case .command = $0.kind { true } else { false } })
    }

    // MARK: Routing and correction learning

    @Test("A tab moved within 10 minutes of an external open teaches a host rule")
    func correctionLearned() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let opened = now.addingTimeInterval(-120)
        let external = BrowserTab(
            spaceID: personal, title: "Doc", urlString: "https://docs.example.com/a",
            openedBy: .external, openedAt: opened, lastActiveAt: opened
        )
        store.tabs = [external]

        store.moveTabToSpace(external.id, to: work, now: now)
        #expect(store.tab(external.id)?.spaceID == work)
        #expect(store.routeRules.contains { $0.host == "example.com" && $0.spaceID == work && $0.isCorrection })

        // A later user-opened tab moved elsewhere teaches nothing new.
        let user = BrowserTab(spaceID: personal, title: "Other", urlString: "https://other.test/", openedBy: .user, openedAt: opened)
        store.tabs.append(user)
        let before = store.routeRules.count
        store.moveTabToSpace(user.id, to: work, now: now)
        #expect(store.routeRules.count == before)
    }

    @Test("Moves into or out of a Private Space never teach a routing rule")
    func noCorrectionLearnedAcrossPrivate() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let privateID = store.spaces[2].id
        let opened = now.addingTimeInterval(-60)
        func external(_ host: String, in space: UUID) -> BrowserTab {
            BrowserTab(spaceID: space, title: host, urlString: "https://\(host)/", openedBy: .external, openedAt: opened, lastActiveAt: opened)
        }
        let intoPrivate = external("secret.example", in: personal)
        let outOfPrivate = external("other.example", in: privateID)
        store.tabs = [intoPrivate, outOfPrivate]
        store.routeRules = []

        store.moveTabToSpace(intoPrivate.id, to: privateID, now: now)
        store.moveTabToSpace(outOfPrivate.id, to: personal, now: now)
        #expect(store.tab(intoPrivate.id)?.spaceID == privateID)
        #expect(store.tab(outOfPrivate.id)?.spaceID == personal)
        #expect(store.routeRules.isEmpty)
    }

    @Test("Selecting a tab outside the split pair ends split view; selecting inside keeps it")
    func selectOutsideSplitClearsIt() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let a = tab("A", in: personal, daysIdle: 0)
        let b = tab("B", in: personal, daysIdle: 0)
        let c = tab("C", in: personal, daysIdle: 0)
        store.tabs = [a, b, c]
        store.selectTab(a.id)
        store.openInSplit(b.id)

        store.selectTab(b.id)
        #expect(store.splitSessionBySpace[personal] != nil)
        store.selectTab(c.id)
        #expect(store.splitSessionBySpace[personal] == nil)
        #expect(store.activeTab?.id == c.id)
    }

    @Test("Reopen skips tabs closed in a Private Space that has been locked again")
    func reopenSkipsLockedPrivate() throws {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let privateID = store.spaces[2].id
        let normal = tab("Normal", in: personal)
        let secret = tab("Secret", in: privateID)
        store.tabs = [normal, secret]
        store.spaces[2].isLocked = false
        store.closeTab(normal.id)
        store.closeTab(secret.id)

        #expect(store.lockPrivateSpaces())
        #expect(store.spaces[2].isLocked)
        let reopened = try #require(store.reopenLastClosedTab())
        #expect(reopened.id == normal.id)
        #expect(store.reopenLastClosedTab() == nil)
        #expect(store.tab(secret.id) == nil)
    }

    @Test("openExternal cleans the URL and routes it by the learned rule")
    func openExternalRoutes() {
        let store = emptyStore()
        let work = store.spaces[1].id
        store.routeRules = [RouteRule(host: "example.com", spaceID: work)]

        let tab = store.openExternal(url: url("https://www.example.com/page?utm_source=mail&fbclid=1"), sourceBundleID: nil, now: now)
        #expect(tab.urlString == "https://www.example.com/page")
        #expect(tab.spaceID == work)
        #expect(tab.openedBy == .external)
    }

    @Test("openExternal creates and selects a fresh everyday Space when every existing Space is private")
    func openExternalAllPrivateFallback() {
        let store = emptyStore()
        let privateSpace = store.spaces[2]
        store.spaces = [privateSpace]
        store.unlockPrivateSpace(privateSpace.id)
        store.selectSpace(privateSpace.id)
        store.routeRules = [RouteRule(host: "example.com", spaceID: privateSpace.id)]

        let opened = store.openExternal(url: url("https://www.example.com/landing?utm_source=test"), sourceBundleID: nil, now: now)
        #expect(opened.urlString == "https://www.example.com/landing")
        #expect(opened.spaceID != privateSpace.id)
        let targetSpace = store.space(opened.spaceID)
        #expect(targetSpace?.kind == .everyday)
        #expect(store.activeSpaceID == opened.spaceID)
        #expect(!store.privateSpaceGate.isPrivate)
    }

    @Test("Closing and reopening a tab restores it, and closing the active tab picks a sibling")
    func closeAndReopen() throws {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let first = tab("First", in: personal)
        let second = tab("Second", in: personal, daysIdle: 0)
        store.tabs = [first, second]
        store.activeTabIDBySpace = [personal: second.id]

        store.closeTab(second.id)
        #expect(store.activeTabIDBySpace[personal] == first.id)

        let reopened = try #require(store.reopenLastClosedTab())
        #expect(reopened.id == second.id)
        #expect(store.tab(second.id) != nil)
    }

    @Test("Shields toggle per tab and record a site policy for its domain")
    func shieldsToggle() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let page = tab("Shop", in: personal)
        store.tabs = [page]

        #expect(store.toggleShields(for: page.id) == false)
        #expect(store.tab(page.id)?.shieldsEnabled == false)
        #expect(store.sitePolicies.contains { $0.etld1 == "shop.example" && !$0.shieldsEnabled })
    }

    @Test("Sample remote fixtures are off by default and toggle cleanly without touching paired devices")
    func sampleRemoteToggle() {
        let defaultStore = BrowserStore.sample()
        #expect(defaultStore.remoteDevices.isEmpty)
        #expect(!defaultStore.hasSampleRemoteDevices)

        let store = BrowserStore.sample(includeSampleRemoteDevices: true)
        #expect(store.hasSampleRemoteDevices)
        let paired = RemoteDeviceState(name: "Studio", modelSymbol: "Mac13,1", linkQuality: .lan, memoryFootprintMB: 1, reclaimableMB: 0)
        store.remoteDevices.append(paired)

        store.setSampleRemoteDevices(false)
        #expect(!store.hasSampleRemoteDevices)
        #expect(store.remoteDevices.map(\.id) == [paired.id])
    }

    @Test("Saved state round-trips through OhmStorage")
    func stateRoundTrip() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-state-\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        let storage = try OhmStorage(path: path)
        let writer = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
        writer.saveToLater(writer.tabs[0].id, now: now)
        writer.layoutMode = .toolbar
        try writer.saveState()

        let reader = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
        #expect(try reader.loadState())
        #expect(reader.layoutMode == .toolbar)
        #expect(reader.laterItems.map(\.urlString) == writer.laterItems.map(\.urlString))
        #expect(reader.tabs == writer.tabs)
    }

    func withTempStorage(_ body: (OhmStorage) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-private-\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        try body(try OhmStorage(path: path))
    }

    @Test("Private tabs, folders, Later items, history, rules, split, selection, and closed tabs never reach disk")
    func privateStateNeverPersists() throws {
        try withTempStorage { storage in
            let writer = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
            let personal = writer.spaces[0].id
            let privateID = writer.spaces[2].id
            writer.spaces[2].isLocked = false
            writer.selectSpace(privateID)
            let first = writer.openTab(url: url("https://secret.example/a"))
            let second = writer.openTab(url: url("https://secret.example/b"))
            let closed = writer.openTab(url: url("https://secret.example/closed"))
            writer.closeTab(closed.id)
            writer.selectTab(first.id)
            writer.openInSplit(second.id)
            writer.folders.append(TabFolder(spaceID: privateID, name: "Hidden"))
            writer.saveToLater(first.id, now: now)
            writer.history.append(HistoryEntry(urlString: "https://secret.example/a", title: "S", etld1: "secret.example", spaceID: privateID))
            writer.routeRules.append(RouteRule(host: "secret.example", spaceID: privateID, isCorrection: true))
            #expect(writer.activeSpaceID == privateID)
            try writer.saveState()

            // The in-memory session is untouched by saving.
            #expect(writer.tab(first.id) != nil)
            #expect(!writer.spaces[2].isLocked)

            let raw = try #require(try storage.loadSnapshot(key: "browser-state"))
            #expect(!String(decoding: raw, as: UTF8.self).contains("secret.example"))

            let reader = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
            #expect(try reader.loadState())
            #expect(reader.activeSpaceID == personal)
            #expect(!reader.tabs.contains { $0.spaceID == privateID })
            #expect(!reader.folders.contains { $0.spaceID == privateID })
            #expect(!reader.laterItems.contains { $0.spaceID == privateID })
            #expect(!reader.history.contains { $0.spaceID == privateID })
            #expect(!reader.routeRules.contains { $0.spaceID == privateID })
            #expect(reader.activeTabIDBySpace[privateID] == nil)
            #expect(reader.splitSessionBySpace[privateID] == nil)
            #expect(reader.reopenLastClosedTab() == nil)
            #expect(reader.spaces[2].isLocked)
            #expect(reader.tabs.count == writer.tabs.filter { $0.spaceID != privateID }.count)
        }
    }

    @Test("Legacy snapshots holding private state are scrubbed and locked on load")
    func legacyPrivateSnapshotScrubbed() throws {
        try withTempStorage { storage in
            // Simulate an older build that saved everything verbatim.
            let legacy = BrowserStore.sample(includeSampleRemoteDevices: false)
            let privateID = legacy.spaces[2].id
            legacy.spaces[2].isLocked = false
            let secret = BrowserTab(spaceID: privateID, title: "Secret", urlString: "https://secret.example/")
            legacy.tabs.append(secret)
            legacy.activeSpaceID = privateID
            legacy.activeTabIDBySpace[privateID] = secret.id
            var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(LegacySnapshot(legacy))) as? [String: Any])
            json["recentlyClosed"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([secret]))
            try storage.saveSnapshot(JSONSerialization.data(withJSONObject: json), key: "browser-state")

            let reader = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
            #expect(try reader.loadState())
            #expect(reader.activeSpaceID != privateID)
            #expect(reader.tab(secret.id) == nil)
            #expect(reader.activeTabIDBySpace[privateID] == nil)
            #expect(reader.spaces.first { $0.id == privateID }?.isLocked == true)
            #expect(reader.reopenLastClosedTab() == nil)
        }
    }

    @Test("Private ask messages and timeline entries never persist to disk")
    func privateTimelineAndAskMessagesNeverPersist() throws {
        try withTempStorage { storage in
            let writer = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
            let personal = writer.spaces[0].id
            let privateID = writer.spaces[2].id
            writer.unlockPrivateSpace(privateID)
            writer.selectSpace(privateID)
            let secretTab = writer.openTab(url: url("https://secret-chat.example/"), title: "Secret Chat", space: privateID)
            writer.askMessages.append(
                AskMessage(
                    role: .assistant,
                    text: "Private answer",
                    citations: [PageCitation(index: 0, tabID: secretTab.id, tabTitle: "Secret Chat", excerpt: "hidden")],
                    spaceID: privateID
                )
            )
            writer.askMessages.append(AskMessage(role: .user, text: "Public question", spaceID: personal))
            writer.switchEngine(for: secretTab.id, to: .compatibility)
            let publicTab = writer.tabs.first { $0.spaceID == personal }!
            writer.switchEngine(for: publicTab.id, to: .compatibility)

            try writer.saveState()

            let raw = try #require(try storage.loadSnapshot(key: "browser-state"))
            let text = String(decoding: raw, as: UTF8.self)
            #expect(!text.contains("secret-chat.example"))
            #expect(!text.contains("Private answer"))

            let reader = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
            #expect(try reader.loadState())
            #expect(reader.askMessages.map(\.text) == ["Public question"])
            #expect(reader.actionTimeline.count == 1)
            #expect(reader.actionTimeline.first?.spaceID == personal)
        }
    }

    @Test("ActionTimeline undo executes real inverse mutations and refuses irreversible external actions")
    func actionTimelineUndo() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let first = tab("First", in: personal, daysIdle: 0)
        store.tabs = [first]
        store.selectTab(first.id)

        // 1. Reopen closed tab
        store.closeTab(first.id)
        let closeEntry = store.recordAction(title: "Closed First", detail: "first.example", undoKind: .reopenTab(first))
        #expect(store.tab(first.id) == nil)
        #expect(store.undoAction(closeEntry.id) != nil)
        #expect(store.tab(first.id) != nil)
        #expect(store.actionTimeline.first { $0.id == closeEntry.id }?.isUndone == true)

        // 2. Toggle shields
        let initialShields = store.tab(first.id)?.shieldsEnabled ?? true
        _ = store.toggleShields(for: first.id)
        let shieldEntry = store.recordAction(title: "Shields toggled", detail: "first.example", undoKind: .toggleShields(tabID: first.id))
        #expect(store.undoAction(shieldEntry.id) != nil)
        #expect(store.tab(first.id)?.shieldsEnabled == initialShields)

        // 3. Switch engine
        store.switchEngine(for: first.id, to: .compatibility)
        #expect(store.tab(first.id)?.engine == .compatibility)
        let switchEntry = store.actionTimeline.first!
        #expect(store.undoAction(switchEntry.id) != nil)
        #expect(store.tab(first.id)?.engine == .webkit)

        // 4. Navigate back
        store.mutateForTestURL(first.id, urlString: "https://first.example/page2")
        let navEntry = store.recordAction(title: "Navigated", detail: "page2", undoKind: .navigateBack(tabID: first.id, previousURL: "https://first.example"))
        #expect(store.undoAction(navEntry.id) != nil)
        #expect(store.tab(first.id)?.urlString == "https://first.example")

        // 5. Move space
        store.moveTabToSpace(first.id, to: work)
        #expect(store.tab(first.id)?.spaceID == work)
        let moveEntry = store.recordAction(title: "Moved tab", detail: "Work", undoKind: .moveSpace(tabID: first.id, previousSpaceID: personal))
        #expect(store.undoAction(moveEntry.id) != nil)
        #expect(store.tab(first.id)?.spaceID == personal)

        // 6. Irreversible external action cannot be undone
        let irreversible = store.recordAction(title: "Submitted order", detail: "shop.example", source: "Agent", undoKind: .externalIrreversible(note: "Cannot undo"))
        #expect(store.undoAction(irreversible.id) == nil)
        #expect(store.actionTimeline.first { $0.id == irreversible.id }?.isUndone == false)
    }

    @Test("enforceLivePageBudget hibernates LRU tabs while preserving active and split-view tabs")
    func enforceLivePageBudgetLRU() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let t1 = tab("Oldest", in: personal, daysIdle: 5)
        let t2 = tab("Older", in: personal, daysIdle: 4)
        let t3 = tab("SplitPrimary", in: personal, daysIdle: 3)
        let t4 = tab("SplitSecondary", in: personal, daysIdle: 2)
        let t5 = tab("Active", in: personal, daysIdle: 0)
        store.tabs = [t1, t2, t3, t4, t5]
        store.selectTab(t5.id)
        store.splitSessionBySpace[personal] = SplitSession(primaryTabID: t3.id, secondaryTabID: t4.id)

        let evicted = store.enforceLivePageBudget(maxLivePages: 4)
        #expect(evicted == [t1.id])
        #expect(store.tab(t1.id)?.isHibernated == true)
        #expect(store.tab(t5.id)?.isHibernated == false)
        #expect(store.tab(t3.id)?.isHibernated == false)
        #expect(store.tab(t4.id)?.isHibernated == false)
        #expect(store.livePageBudget.livePages == 4)
        #expect(store.livePageBudget.pinnedPages <= store.livePageBudget.livePages)
    }

    @Test("switchEngine respects FairPlay DRM host invariant and updates SitePolicy")
    func switchEngineRespectsFairPlay() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let netflix = BrowserTab(spaceID: personal, title: "Netflix", urlString: "https://www.netflix.com/watch/1")
        let docs = BrowserTab(spaceID: personal, title: "Docs", urlString: "https://example.org/docs")
        store.tabs = [netflix, docs]

        store.switchEngine(for: netflix.id, to: .compatibility)
        #expect(store.tab(netflix.id)?.engine == .webkit)

        store.switchEngine(for: docs.id, to: .compatibility)
        #expect(store.tab(docs.id)?.engine == .compatibility)
        #expect(store.sitePolicies.contains { $0.etld1 == "example.org" && $0.enginePin == .compatibility })
    }

    @Test("completeApproval ignores cancelled or unstarted workflows and executes no side effects")
    func completeApprovalAfterCancel() {
        let store = BrowserStore.sample(includeSampleRemoteDevices: true)
        let request = RemoteApprovalRequest(
            domain: "shop.example",
            actionTitle: "Submit order",
            impactSummary: "Places order",
            reversibility: .irreversible
        )
        store.remoteDevices[0].pendingApprovals.append(request)

        // Calling completeApproval while idle must do nothing.
        store.completeApproval(for: request, now: now)
        #expect(store.approvalWorkflow(for: request).phase == .idle)
        #expect(store.remoteDevices[0].pendingApprovals.contains { $0.id == request.id })
        #expect(store.actionTimeline.isEmpty)

        // Cancelling during countdown prevents completeApproval from executing side effects.
        store.startApprovalCountdown(for: request)
        store.tickApprovalCountdown(for: request.id)
        store.cancelApproval(for: request.id)
        store.completeApproval(for: request, now: now)
        #expect(store.approvalWorkflow(for: request).phase == .cancelled)
        #expect(!store.approvalWorkflow(for: request).executed)
        #expect(store.remoteDevices[0].pendingApprovals.contains { $0.id == request.id })
        #expect(store.actionTimeline.isEmpty)

        // A valid countdown completes, removes the request, and records an irreversible entry.
        let validRequest = RemoteApprovalRequest(
            domain: "github.com",
            actionTitle: "Delete branch",
            impactSummary: "Deletes branch",
            reversibility: .irreversible
        )
        store.remoteDevices[0].pendingApprovals.append(validRequest)
        store.startApprovalCountdown(for: validRequest)
        store.tickApprovalCountdown(for: validRequest.id)
        store.tickApprovalCountdown(for: validRequest.id)
        store.tickApprovalCountdown(for: validRequest.id)
        store.completeApproval(for: validRequest, now: now)
        #expect(store.approvalWorkflow(for: validRequest).phase == .completed)
        #expect(!store.remoteDevices[0].pendingApprovals.contains { $0.id == validRequest.id })
        #expect(store.actionTimeline.count == 1)
    }

    @Test("enforceLivePageBudget evicts background split pairs and archived unhibernated tabs first")
    func enforceLivePageBudgetBackgroundAndArchived() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id

        let active = tab("Active", in: personal, daysIdle: 0)
        let bgSplitA = tab("WorkSplitA", in: work, daysIdle: 0)
        let bgSplitB = tab("WorkSplitB", in: work, daysIdle: 0)
        let archivedLive = tab("ArchivedLive", in: personal, daysIdle: 0) {
            $0.archivedAt = self.now
            $0.isHibernated = false
        }
        store.tabs = [active, bgSplitA, bgSplitB, archivedLive]
        store.selectTab(active.id)
        store.splitSessionBySpace[work] = SplitSession(primaryTabID: bgSplitA.id, secondaryTabID: bgSplitB.id)

        let evicted = store.enforceLivePageBudget(maxLivePages: 2)
        // Archived unhibernated tab must be evicted first, and background split pair is not protected.
        #expect(evicted.first == archivedLive.id)
        #expect(evicted.count == 2)
        #expect(store.tab(archivedLive.id)?.isHibernated == true)
        #expect(store.tab(active.id)?.isHibernated == false)
        #expect(store.tabs.filter { !$0.isHibernated }.count == 2)
        #expect(store.livePageBudget.livePages <= 2)

        // Memory pressure also evicts background split pairs while protecting only active Space's active/split tabs.
        let pressureEvicted = store.reclaimMemoryPressure()
        #expect(pressureEvicted.count == 1)
        #expect(store.tab(active.id)?.isHibernated == false)
        #expect(store.tabs.filter { !$0.isHibernated }.count == 1)
    }

    @Test("archiveStaleTabs marks archived tabs as hibernated")
    func archiveMarksHibernated() {
        let store = emptyStore()
        let personal = store.spaces[0].id
        let stale = tab("Stale", in: personal, daysIdle: 14)
        let fresh = tab("Fresh", in: personal, daysIdle: 0)
        store.tabs = [stale, fresh]
        store.selectTab(fresh.id)

        let archived = store.archiveStaleTabs(threshold: 7 * day, now: now)
        #expect(archived == [stale.id])
        #expect(store.tab(stale.id)?.isHibernated == true)
    }

    @Test("Private Space timeline filtering, watchedURLs guard, and backward-compatible ActionTimelineEntry decode")
    func privateTimelineAndWatchedURLsIsolation() throws {
        try withTempStorage { storage in
            let writer = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
            let personal = writer.spaces[0].id
            let privateID = writer.spaces[2].id

            writer.unlockPrivateSpace(privateID)
            writer.selectSpace(privateID)
            let secretTab = writer.openTab(url: url("https://secret-watch.example/doc"), title: "Secret Doc", space: privateID)

            // Watching a Private Space tab is refused.
            #expect(writer.toggleWatch(for: secretTab.id) == nil)
            #expect(!writer.watchedURLs.contains("https://secret-watch.example/doc"))

            // Even if inserted directly, saveState strips private-only watchedURLs and private timeline entries.
            writer.watchedURLs.insert("https://secret-watch.example/doc")
            writer.recordAction(
                title: "Private irreversible",
                detail: "secret-watch.example",
                source: "Agent",
                undoKind: .externalIrreversible(note: "Private action"),
                spaceID: privateID,
                now: now
            )
            writer.selectSpace(personal)
            let personalTab = writer.tabs.first { $0.spaceID == personal }!
            #expect(writer.toggleWatch(for: personalTab.id) == true)
            writer.recordAction(
                title: "Personal action",
                detail: personalTab.hostDisplay,
                source: "You",
                undoKind: .toggleShields(tabID: personalTab.id),
                spaceID: personal,
                now: now
            )

            // Strict spaceID filtering never leaks private entries into Personal.
            let personalTimeline = writer.actionTimeline.filter { $0.spaceID == personal }
            #expect(personalTimeline.count == 1)
            #expect(personalTimeline.first?.title == "Personal action")

            try writer.saveState()
            let reader = BrowserStore.sample(storage: storage, includeSampleRemoteDevices: false)
            #expect(try reader.loadState())
            #expect(!reader.watchedURLs.contains("https://secret-watch.example/doc"))
            #expect(reader.watchedURLs.contains(personalTab.urlString))
            #expect(reader.actionTimeline.map(\.title) == ["Personal action"])

            // Backward-compatible decoding of ActionTimelineEntry without spaceID.
            let legacyJSON: [String: Any] = [
                "id": UUID().uuidString,
                "title": "Legacy entry",
                "detail": "example.com",
                "source": "You",
                "timestamp": Date().timeIntervalSinceReferenceDate,
                "undoKind": ["externalIrreversible": ["note": "legacy"]],
                "isUndone": false
            ]
            let data = try JSONSerialization.data(withJSONObject: legacyJSON)
            let decoded = try JSONDecoder().decode(ActionTimelineEntry.self, from: data)
            #expect(decoded.spaceID == nil)
            #expect(decoded.title == "Legacy entry")
        }
    }
}

private extension BrowserStore {
    func mutateForTestURL(_ id: UUID, urlString: String) {
        if let idx = tabs.firstIndex(where: { $0.id == id }) {
            tabs[idx].urlString = urlString
        }
    }
}

// MARK: - Proven State Machines & Ohm Visual Tokens

@Suite("StateMachinesAndOhmTokens")
struct StateMachinesAndOhmTokensTests {
    @Test("LivePageBudget enforces live, pinned, snapshot, and reclaim invariants")
    func livePageBudget() {
        var budget = LivePageBudget(maxLivePages: 4, maxSnapshotKB: 1024)
        for _ in 0..<10 { budget.openPage() }
        #expect(budget.livePages == 4)
        for _ in 0..<6 { budget.pinPage() }
        #expect(budget.pinnedPages == 4)
        budget.unpinPage()
        #expect(budget.pinnedPages == 3)
        budget.storeSnapshot(kb: 600)
        budget.storeSnapshot(kb: 600)
        #expect(budget.snapshotKB == 1024)
        budget.memoryPressureReclaim()
        #expect(budget.snapshotKB == 0)
        #expect(budget.livePages == budget.pinnedPages)
        budget.closePage()
        #expect(budget.pinnedPages <= budget.livePages)
    }

    @Test("PrivateSpaceGate locks on select/resign and blocks persistence and drafts while private")
    func privateSpaceGate() {
        var gate = PrivateSpaceGate()
        gate.selectSpace(privateSpace: true)
        #expect(gate.isPrivate && gate.isLocked && !gate.exposed)
        gate.attemptPersist()
        gate.attemptSaveDraft()
        #expect(!gate.persisted && !gate.draftSaved)
        gate.authenticateUnlock()
        #expect(!gate.isLocked && gate.exposed)
        gate.resignActive()
        #expect(gate.isLocked && !gate.exposed)
    }

    @Test("ApprovalWorkflow enforces countdown bounds, cancel safety, and reversibility on undo")
    func approvalWorkflow() {
        var cancellable = ApprovalWorkflow(reversible: true)
        cancellable.startCountdown()
        #expect(cancellable.countdown == 3)
        cancellable.tick()
        #expect(cancellable.countdown == 2)
        cancellable.cancel()
        cancellable.complete()
        #expect(cancellable.phase == .cancelled && !cancellable.executed)

        var irreversible = ApprovalWorkflow(reversible: false)
        irreversible.startCountdown()
        irreversible.tick(); irreversible.tick(); irreversible.tick()
        irreversible.complete()
        #expect(irreversible.phase == .completed && irreversible.executed)
        irreversible.undo()
        #expect(irreversible.phase == .completed)

        var reversible = ApprovalWorkflow(reversible: true)
        reversible.startCountdown()
        reversible.tick(); reversible.tick(); reversible.tick()
        reversible.complete()
        reversible.undo()
        #expect(reversible.phase == .undone)
    }

    @Test("EnginePolicyGuard never routes FairPlay hosts to compatibility")
    func enginePolicyGuard() {
        var guardState = EnginePolicyGuard()
        guardState.route(fairPlay: true, pinnedCompat: true, needsCompat: true)
        #expect(!guardState.selectedCompatibility)
        guardState.setPin(compat: true)
        #expect(!guardState.selectedCompatibility)
        guardState.route(fairPlay: false, pinnedCompat: false, needsCompat: true)
        #expect(guardState.selectedCompatibility)
        guardState.resetToFast()
        #expect(!guardState.selectedCompatibility)
    }

    @Test("ChromiumProcessLifecycle stops helper at zero tabs and blocks private cookie sync")
    func chromiumProcessLifecycle() {
        var lifecycle = ChromiumProcessLifecycle()
        #expect(lifecycle.activeCompatTabs == 0)
        #expect(!lifecycle.helperRunning)

        lifecycle.openCompatTab(isPrivate: false)
        #expect(lifecycle.activeCompatTabs == 1)
        #expect(lifecycle.privateCompatTabs == 0)
        #expect(lifecycle.helperRunning)
        #expect(lifecycle.syncCookiesIfAllowed(isPrivate: false) == true)
        #expect(lifecycle.syncCookiesIfAllowed(isPrivate: true) == false)
        #expect(!lifecycle.privateCookiesSynced)

        lifecycle.openCompatTab(isPrivate: true)
        #expect(lifecycle.activeCompatTabs == 2)
        #expect(lifecycle.privateCompatTabs == 1)
        #expect(lifecycle.privateUsesEphemeralContext)
        #expect(!lifecycle.privateCookiesSynced)

        lifecycle.closeCompatTab(isPrivate: true)
        #expect(lifecycle.activeCompatTabs == 1)
        #expect(lifecycle.privateCompatTabs == 0)
        #expect(lifecycle.helperRunning)

        lifecycle.closeCompatTab(isPrivate: false)
        #expect(lifecycle.activeCompatTabs == 0)
        #expect(!lifecycle.helperRunning)

        // Clamping when closing past zero
        lifecycle.closeCompatTab(isPrivate: true)
        #expect(lifecycle.activeCompatTabs == 0)
        #expect(lifecycle.privateCompatTabs == 0)
        #expect(!lifecycle.helperRunning)

        lifecycle.openCompatTab(isPrivate: true)
        lifecycle.reclaimAll()
        #expect(lifecycle.activeCompatTabs == 0)
        #expect(lifecycle.privateCompatTabs == 0)
        #expect(!lifecycle.helperRunning)
        #expect(!lifecycle.privateCookiesSynced)
    }

    @Test("ShieldsPipelineGate enforces never-break bypass, disabled tiers, cosmetic toggle, and private persistence")
    func shieldsPipelineGate() {
        var gate = ShieldsPipelineGate()
        #expect(gate.blocksNetwork && gate.injectsScriptlets && gate.rewritesResponse && gate.hidesCosmetics)
        #expect(!gate.persistsFilterData)

        gate.configure(neverBreak: true, shieldsEnabled: true, cosmeticDisabled: false, isPrivate: false)
        #expect(!gate.blocksNetwork && !gate.injectsScriptlets && !gate.rewritesResponse)

        gate.configure(neverBreak: false, shieldsEnabled: false, cosmeticDisabled: false, isPrivate: false)
        #expect(!gate.blocksNetwork && !gate.injectsScriptlets && !gate.rewritesResponse && !gate.hidesCosmetics)

        gate.configure(neverBreak: false, shieldsEnabled: true, cosmeticDisabled: true, isPrivate: false)
        #expect(gate.blocksNetwork && gate.injectsScriptlets && gate.rewritesResponse && !gate.hidesCosmetics)
        let normalPersist = gate.attemptPersistFilterData()
        #expect(normalPersist)
        #expect(gate.persistsFilterData)

        gate.configure(neverBreak: false, shieldsEnabled: true, cosmeticDisabled: false, isPrivate: true)
        #expect(!gate.persistsFilterData)
        let privatePersist = gate.attemptPersistFilterData()
        #expect(!privatePersist)
        #expect(!gate.persistsFilterData)

        gate.resetToDefault()
        #expect(!gate.isNeverBreakHost && gate.shieldsEnabled && !gate.cosmeticFiltersDisabled && !gate.isPrivateSpace)
        #expect(gate.blocksNetwork && gate.injectsScriptlets && gate.rewritesResponse && gate.hidesCosmetics && !gate.persistsFilterData)
    }

    @Test("ExtensionPolicyGate enforces install, enable, private opt-in, and permission revocation invariants")
    func extensionPolicyGate() {
        var gate = ExtensionPolicyGate()
        #expect(!gate.extensionInstalled && !gate.extensionActive && !gate.hasHostPermission)

        // Cannot enable before install
        gate.setEnabled(true)
        #expect(!gate.extensionEnabled && !gate.extensionActive)

        // Install enabled, not allowed in private
        gate.install(enabled: true, allowedInPrivate: false, grantHostPermission: true)
        #expect(gate.extensionInstalled && gate.extensionEnabled && gate.hasHostPermission && gate.extensionActive)

        // Entering private space disables active state without opt-in
        gate.enterSpace(isPrivate: true)
        #expect(!gate.extensionActive)

        // Opting in activates in private space
        gate.setAllowedInPrivate(true)
        #expect(gate.extensionActive)

        // Disabling deactivates
        gate.setEnabled(false)
        #expect(!gate.extensionActive)

        // Revoking permissions clears host permission
        gate.revokePermissions()
        #expect(!gate.hasHostPermission)

        // Re-enable in regular space, then uninstall clears everything
        gate.enterSpace(isPrivate: false)
        gate.setEnabled(true)
        #expect(gate.extensionActive)
        gate.uninstall()
        #expect(!gate.extensionInstalled && !gate.extensionEnabled && !gate.extensionActive && !gate.hasHostPermission)
    }

    @Test("DrivingSession enforces session, human takeover, kill switch, and attached tab invariants")
    func drivingSession() {
        var session = DrivingSession()
        #expect(!session.sessionActive && !session.agentCanDispatch)

        session.start(attachedTabs: 0)
        #expect(session.sessionActive && !session.agentCanDispatch)

        session.start(attachedTabs: 2)
        #expect(session.sessionActive && session.agentCanDispatch && session.attachedTabCount == 2)

        session.humanTakeover()
        #expect(session.humanDriving && !session.agentCanDispatch)

        session.handBack(attachedTabs: 2)
        #expect(!session.humanDriving && session.agentCanDispatch)

        let prevGen = session.stopGeneration
        session.hardwareKill()
        #expect(session.killRevoked && !session.agentCanDispatch && !session.sessionActive)
        #expect(session.stopGeneration == prevGen + 1)

        session.handBack(attachedTabs: 1)
        #expect(!session.agentCanDispatch)

        session.start(attachedTabs: 1)
        #expect(session.agentCanDispatch)
        session.stop()
        #expect(!session.sessionActive && !session.agentCanDispatch && session.attachedTabCount == 0)
    }

    @Test("ScopeTaintGate isolates Private Spaces, keepOnThisMac, and tainted credentialed egress")
    func scopeTaintGate() {
        var gate = ScopeTaintGate()
        gate.configure(attachedTabs: 3, isPrivate: true, keepOnThisMac: true)
        #expect(gate.isPrivateSpace && gate.readGrants == 0)
        gate.requestCloudDispatch()
        #expect(!gate.cloudDispatchAllowed)

        gate.configure(attachedTabs: 2, isPrivate: false, keepOnThisMac: false)
        #expect(gate.readGrants == 2)
        gate.requestCloudDispatch()
        #expect(gate.cloudDispatchAllowed)
        gate.requestOutOfScopeEgress(approved: true)
        #expect(gate.egressAllowed)

        gate.markReadUntrusted()
        #expect(gate.readUntrusted && gate.egressAllowed)
        gate.markReadCredentialed()
        #expect(gate.readUntrusted && gate.readCredentialed && !gate.egressAllowed)
        gate.requestOutOfScopeEgress(approved: true)
        #expect(!gate.egressAllowed)

        // Taint persists across configure until resetForNewRun
        gate.configure(attachedTabs: 1, isPrivate: false, keepOnThisMac: false)
        #expect(gate.readUntrusted && gate.readCredentialed)

        gate.resetForNewRun(isPrivate: false, keepOnThisMac: true)
        #expect(!gate.readUntrusted && !gate.readCredentialed && !gate.egressAllowed)
        gate.requestCloudDispatch()
        #expect(!gate.cloudDispatchAllowed)
    }

    @Test("DispatchGrantGate enforces single-use dispatch, mutation invalidation, expiry, and stop revocation")
    func dispatchGrantGate() {
        var gate = DispatchGrantGate()
        let emptyAttempt = gate.attemptDispatch()
        #expect(!emptyAttempt)

        gate.issueGrant(bindingValid: false)
        let invalidAttempt = gate.attemptDispatch()
        #expect(!invalidAttempt)
        #expect(!gate.dispatched)

        gate.issueGrant(bindingValid: true)
        let firstAttempt = gate.attemptDispatch()
        #expect(firstAttempt)
        #expect(gate.dispatched)
        // Replay attempt must fail and consume the grant
        let replayAttempt = gate.attemptDispatch()
        #expect(!replayAttempt)
        #expect(gate.grantConsumed && !gate.grantIssued && !gate.dispatched)

        gate.issueGrant(bindingValid: true)
        gate.invalidateOnMutation()
        let mutatedAttempt = gate.attemptDispatch()
        #expect(!mutatedAttempt)

        gate.issueGrant(bindingValid: true)
        gate.expire()
        let expiredAttempt = gate.attemptDispatch()
        #expect(!expiredAttempt)

        gate.issueGrant(bindingValid: true)
        gate.revokeByStop()
        let revokedAttempt = gate.attemptDispatch()
        #expect(!revokedAttempt)
    }

    @Test("SpendGovernor enforces reserve-then-settle cap, non-negativity, and period reset")
    func spendGovernor() {
        var governor = SpendGovernor(capMicros: 1_000)
        #expect(governor.capMicros == 1_000)
        let overCap = governor.reserve(micros: 1_200)
        #expect(!overCap)
        let reserved400 = governor.reserve(micros: 400)
        #expect(reserved400)
        #expect(governor.hasPendingReservation && governor.reservedMicros == 400)
        // Cannot reserve twice or reset period while pending
        let secondReserve = governor.reserve(micros: 100)
        #expect(!secondReserve)
        governor.resetPeriod(newCapMicros: 2_000)
        #expect(governor.capMicros == 1_000)

        governor.settle(actualMicros: 250)
        #expect(governor.committedMicros == 250 && governor.reservedMicros == 0 && !governor.hasPendingReservation)

        let reserved750 = governor.reserve(micros: 750)
        #expect(reserved750)
        governor.releaseUncancelled()
        #expect(governor.reservedMicros == 0 && !governor.hasPendingReservation)

        governor.resetPeriod(newCapMicros: 2_000)
        #expect(governor.capMicros == 2_000 && governor.committedMicros == 0)
    }

    @Test("HarnessLifecycleGate enforces channel-bind ordering, child cap, and idle reap guards")
    func harnessLifecycleGate() {
        var gate = HarnessLifecycleGate(maxChildren: 2)
        gate.dispatchTurn()
        #expect(!gate.turnDispatched)

        gate.bindChannel()
        gate.dispatchTurn()
        #expect(gate.turnDispatched && gate.channelBound)

        gate.spawnChild()
        gate.spawnChild()
        gate.spawnChild()
        #expect(gate.activeChildren == 2)

        gate.beginApproval()
        gate.beginTask()
        let reapWithPending = gate.attemptIdleReap()
        #expect(!reapWithPending)
        #expect(!gate.reaped)

        gate.finishApproval()
        gate.finishTask()
        let reapWithChildren = gate.attemptIdleReap()
        #expect(!reapWithChildren) // activeChildren still 2

        gate.forceKillAll()
        #expect(gate.reaped && gate.activeChildren == 0 && gate.pendingApprovals == 0 && gate.pendingTasks == 0)
        let reapAfterKill = gate.attemptIdleReap()
        #expect(reapAfterKill)
    }

    @Test("MemoryQuarantineGate enforces Private Space silence, exact-hash gating, risk chips, and FTS invariance")
    func memoryQuarantineGate() {
        var gate = MemoryQuarantineGate()
        gate.propose(isPrivate: true, webDerived: true, riskChip: true)
        #expect(!gate.bulkKeepAllowed && !gate.publishedReadable && !gate.indexedInFTS)
        gate.acceptExactHash()
        gate.indexIfPublished()
        #expect(!gate.publishedReadable && !gate.indexedInFTS)

        gate.propose(isPrivate: false, webDerived: true, riskChip: true)
        #expect(!gate.bulkKeepAllowed && !gate.publishedReadable && !gate.indexedInFTS)
        gate.indexIfPublished()
        #expect(!gate.indexedInFTS)

        gate.acceptExactHash()
        #expect(gate.hashAccepted && gate.publishedReadable)
        gate.indexIfPublished()
        #expect(gate.indexedInFTS)

        gate.reject()
        #expect(!gate.hashAccepted && !gate.publishedReadable && !gate.indexedInFTS)
    }

    @Test("SiteMonogram produces deterministic 1-letter monograms and harmonious badge hexes")
    func siteMonogram() {
        let first = SiteMonogram.forHost("www.nytimes.com", title: "NYT")
        let second = SiteMonogram.forHost("www.nytimes.com", title: "NYT")
        #expect(first.letters == "N")
        #expect(first.letters == second.letters)
        #expect(first.badgeHex == second.badgeHex)

        let fallback = SiteMonogram.forHost("", title: "1945 Archive")
        #expect(fallback.letters == "1")
    }

    @Test("BrowserStore persists per-provider configs, custom binaries, and custom local agents")
    @MainActor
    func providerConfigsPersistenceRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-provider-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("ohm.sqlite")
        let storage = try OhmStorage(path: dbURL.path)
        let store = BrowserStore(storage: storage)

        store.setProviderEnabled("codex", enabled: false)
        store.updateProviderConfig(HarnessProviderConfig(
            id: "antigravity",
            isEnabled: true,
            customBinaryPath: "/usr/local/bin/antigravity-acp",
            hiddenModels: ["gemini-4-argon"],
            favoriteModels: ["gemini-4-neon"],
            customModels: ["gemini-4-lab"]
        ))
        store.updateProviderConfig(HarnessProviderConfig(
            id: "custom-goose",
            isEnabled: true,
            customBinaryPath: "/opt/homebrew/bin/goose",
            customArguments: ["acp"],
            displayNameOverride: "Goose",
            isCustom: true
        ))
        try store.saveState()

        let reloaded = BrowserStore(storage: try OhmStorage(path: dbURL.path))
        #expect(try reloaded.loadState())
        #expect(!reloaded.isProviderEnabled("codex"))
        #expect(reloaded.providerConfig(for: "agy").customBinaryPath == "/usr/local/bin/antigravity-acp")
        #expect(reloaded.providerConfig(for: "antigravity").favoriteModels == ["gemini-4-neon"])
        #expect(reloaded.providerConfig(for: "antigravity").customModels == ["gemini-4-lab"])
        #expect(reloaded.customProviderConfigs.count == 1)
        #expect(reloaded.customProviderConfigs.first?.displayNameOverride == "Goose")

        reloaded.resetProviderConfig("codex")
        #expect(reloaded.isProviderEnabled("codex"))
        reloaded.removeCustomProvider("custom-goose")
        #expect(reloaded.customProviderConfigs.isEmpty)
    }

    @Test("SpaceTint provides distinct dark and light Ohm ambient gradient stops")
    func spaceTintPalette() {
        for tint in SpaceTint.allCases {
            let light = tint.backdrop(isDark: false), dark = tint.backdrop(isDark: true)
            #expect(light[0] != light[1] && dark[0] != dark[1])
            #expect(dark[0] != light[0])
        }
    }

    @Test("RemoteApprovalRequest decodes legacy payloads without targetButtonTitle")
    func approvalRequestBackwardCompatibleDecode() throws {
        let legacy: [String: Any] = [
            "id": UUID().uuidString,
            "domain": "github.com",
            "actionTitle": "Merge PR #12",
            "impactSummary": "Merges branch",
            "reversibility": "siteCanUndo",
            "editableFields": [:],
            "modelNote": "",
            "requiresBiometry": true
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let decoded = try JSONDecoder().decode(RemoteApprovalRequest.self, from: data)
        #expect(decoded.targetButtonTitle == "Merge PR #12")
    }

    @Test("Command bar evaluates inline arithmetic, matches command initials, and honors @tabs/@history/@commands prefixes")
    @MainActor
    func commandBarMathInitialsAndPrefixes() throws {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let personal = store.spaces[0].id
        let t1 = BrowserTab(spaceID: personal, title: "Swift Docs", urlString: "https://swift.org/docs/")
        store.tabs = [t1]
        store.laterItems = []
        store.history = [HistoryEntry(urlString: "https://webkit.org/blog/", title: "WebKit Blog", etld1: "webkit.org", spaceID: personal)]

        // Inline math ranks first and never triggers on plain numbers or divide-by-zero
        let mathResults = store.rankCommandBar(query: "(42 * 18) / 3")
        guard case .calculation(_, let value)? = mathResults.first?.kind else {
            Issue.record("Expected calculation result at index 0, got \(String(describing: mathResults.first))")
            return
        }
        #expect(value == "252")
        #expect(BrowserStore.evaluateMathExpression("2^10 + 1") == "1025")
        #expect(BrowserStore.evaluateMathExpression("10 / 4") == "2.5")
        #expect(BrowserStore.evaluateMathExpression("10 / 0") == nil)
        #expect(BrowserStore.evaluateMathExpression("127.0.0.1") == nil)
        #expect(BrowserStore.evaluateMathExpression("42") == nil)

        // Command initials match Toggle Split View (`tsv`) and Reopen Closed Tab (`rct`)
        let tsv = store.rankCommandBar(query: "tsv")
        #expect(tsv.first?.id == "command-split-view")
        let rct = store.rankCommandBar(query: "rct")
        #expect(rct.first?.id == "command-reopen-closed")

        // @history prefix returns only history entries, not tabs or commands
        let histOnly = store.rankCommandBar(query: "@history webkit")
        #expect(histOnly.count == 1)
        if case .history(let u)? = histOnly.first?.kind {
            #expect(u == "https://webkit.org/blog/")
        } else {
            Issue.record("Expected history result for @history prefix")
        }

        // @tabs prefix returns matching tab only
        let tabsOnly = store.rankCommandBar(query: "@tabs swift")
        #expect(tabsOnly.count == 1)
        #expect(tabsOnly.first?.title == "Swift Docs")
    }

    @Test("Closing a tab selects the adjacent sibling, closeTabsBelow preserves pinned tabs, and recentVisibleTabs orders MRU")
    @MainActor
    func adjacentCloseTabsBelowAndMRU() {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let now = Date()
        let personal = store.spaces[0].id
        var pinned = BrowserTab(spaceID: personal, title: "Pinned", urlString: "https://pinned.example/")
        pinned.kind = .pinned
        let a = BrowserTab(spaceID: personal, title: "A", urlString: "https://a.example/")
        let b = BrowserTab(spaceID: personal, title: "B", urlString: "https://b.example/")
        let c = BrowserTab(spaceID: personal, title: "C", urlString: "https://c.example/")
        let d = BrowserTab(spaceID: personal, title: "D", urlString: "https://d.example/")
        store.tabs = [pinned, a, b, c, d]
        store.selectTab(b.id, now: now.addingTimeInterval(10))

        // Closing middle tab B selects adjacent tab C (not pinned/first!)
        store.closeTab(b.id)
        #expect(store.activeTabIDBySpace[personal] == c.id)

        // Reopen B, verify MRU ordering, then closeTabsBelow(a.id)
        _ = store.reopenLastClosedTab()
        store.selectTab(a.id, now: now.addingTimeInterval(20))
        let mru = store.recentVisibleTabs(in: personal, limit: 3)
        #expect(mru.first?.id == a.id)

        let closedCount = store.closeTabsBelow(a.id)
        #expect(closedCount == 3)
        #expect(store.tabs.filter { $0.spaceID == personal && $0.archivedAt == nil }.map(\.id) == [pinned.id, a.id])

        // openURLInSplit pairs a new tab with the active tab
        let splitTab = store.openURLInSplit("https://example.org", title: "Split Peer")
        #expect(store.splitSessionBySpace[personal]?.primaryTabID == a.id)
        #expect(store.splitSessionBySpace[personal]?.secondaryTabID == splitTab.id)
    }
}

/// Mirrors the persisted snapshot shape so a test can write one exactly as an older build did.
private struct LegacySnapshot: Encodable {
    var profiles: [BrowserProfile], spaces: [BrowserSpace], tabs: [BrowserTab], folders: [TabFolder]
    var laterItems: [LaterItem], history: [HistoryEntry], sitePolicies: [SitePolicy], routeRules: [RouteRule]
    var activeSpaceID: UUID, activeTabIDBySpace: [UUID: UUID], splitSessionBySpace: [UUID: SplitSession]
    var peekURL: URL?, layoutMode: LayoutMode, shortcutPreset: ShortcutPreset, trustDialMode: TrustDialMode
    var modelTier: ModelTier, keepOnThisMac: Bool, remoteDevices: [RemoteDeviceState], recentlyClosed: [BrowserTab]

    @MainActor init(_ store: BrowserStore) {
        (profiles, spaces, tabs, folders) = (store.profiles, store.spaces, store.tabs, store.folders)
        (laterItems, history, sitePolicies, routeRules) = (store.laterItems, store.history, store.sitePolicies, store.routeRules)
        (activeSpaceID, activeTabIDBySpace, splitSessionBySpace) = (store.activeSpaceID, store.activeTabIDBySpace, store.splitSessionBySpace)
        (peekURL, layoutMode, shortcutPreset, trustDialMode) = (store.peekURL, store.layoutMode, store.shortcutPreset, store.trustDialMode)
        (modelTier, keepOnThisMac, remoteDevices, recentlyClosed) = (store.modelTier, store.keepOnThisMac, store.remoteDevices, [])
    }
}
