import Foundation
import Observation
import Testing
@testable import OhmCore

/// Pins the pure-browsing fast paths to the behavior of the slower code they replaced.
@Suite("Pure-browsing fast paths")
@MainActor
struct FastPathTests {
    /// Deterministic pseudo-random strings over an alphabet that mixes word bytes, separators, and CR/LF.
    private static func strings(count: Int, maxLength: Int, alphabet: [Character], seed: UInt64) -> [String] {
        var state = seed
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 33)
        }
        return (0..<count).map { _ in String((0..<(next() % (maxLength + 1))).map { _ in alphabet[next() % alphabet.count] }) }
    }

    @Test("ASCII byte matching agrees with Character-based contains and word-prefix split")
    func asciiMatchMatchesCharacterSemantics() {
        let alphabet: [Character] = ["a", "b", "S", "1", " ", "-", ".", "/", "_", "\r", "\n"]
        let values = Self.strings(count: 400, maxLength: 12, alphabet: alphabet, seed: 7)
        let queries = Self.strings(count: 120, maxLength: 3, alphabet: alphabet, seed: 11).filter { !$0.isEmpty }
        for value in values {
            for query in queries {
                guard let fast = BrowserStore.asciiMatch(value, query) else {
                    #expect(query.unicodeScalars.contains { $0 == "\r" || $0 == "\n" }, "unexpected fallback for \(query.debugDescription)")
                    continue
                }
                let found = value.contains(query)
                let wordPrefix = found && value.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(query) }
                #expect(fast.found == found && fast.wordPrefix == wordPrefix, "\(value.debugDescription) / \(query.debugDescription)")
            }
        }
        #expect(BrowserStore.asciiMatch("café", "caf") == nil)
        #expect(BrowserStore.asciiMatch("cafe", "") == nil)
    }

    @Test("Ranking keeps word-prefix over substring scoring and diacritic-insensitive titles")
    func rankingScoresSurviveFastPath() {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let space = store.activeSpaceID
        store.laterItems = []
        store.tabs = [
            BrowserTab(spaceID: space, title: "Answer key", urlString: "https://a.example"),
            BrowserTab(spaceID: space, title: "Docs: Swift guide", urlString: "https://b.example"),
            BrowserTab(spaceID: space, title: "Café Müller", urlString: "https://c.example")
        ]
        #expect(store.rankCommandBar(query: "sw", scope: .tabs).map(\.title) == ["Docs: Swift guide", "Answer key"])
        #expect(store.rankCommandBar(query: "muller", scope: .tabs).map(\.title) == ["Café Müller"])
    }

    @Test("Switching tabs does not republish an unchanged live-page budget")
    func unchangedBudgetIsNotRewritten() {
        final class Flag: @unchecked Sendable { var fired = false }
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let personal = store.tabs.filter { $0.spaceID == store.activeSpaceID }.map(\.id)
        store.selectTab(personal[0])
        let budget = store.livePageBudget
        let flag = Flag()
        withObservationTracking { _ = store.livePageBudget } onChange: { flag.fired = true }
        store.selectTab(personal[1])
        #expect(store.livePageBudget == budget)
        #expect(!flag.fired)
    }

    @Test("Snapshots skip slash escaping and still load older escaped snapshots")
    func snapshotSlashEscapingIsBackwardCompatible() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-fastpath-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = try OhmStorage(path: dir.appendingPathComponent("state.sqlite").path)
        let store = BrowserStore.sample(storage: storage)
        try store.saveState()

        let json = String(decoding: try #require(try storage.loadSnapshot(key: "browser-state")), as: UTF8.self)
        #expect(json.contains("https://example.com"))
        #expect(!json.contains("\\/"))

        try storage.saveSnapshot(Data(json.replacingOccurrences(of: "/", with: "\\/").utf8), key: "browser-state")
        let reloaded = BrowserStore.sample(storage: storage)
        #expect(try reloaded.loadState())
        #expect(reloaded.tabs.map(\.urlString) == store.tabs.map(\.urlString))
    }

    @Test("Already-clean URLs come back untouched; Amazon still drops a lone fragment")
    func cleanURLFastPaths() throws {
        for raw in ["https://news.ycombinator.com/item?id=1", "https://github.com/apple/swift/pull/1/files", "https://example.com/url?q=https://evil.example"] {
            let url = try #require(URL(string: raw))
            let result = CleanURL.clean(url)
            #expect(result.url.absoluteString == raw)
            #expect(result.removedCount == 0)
        }
        let amazon = CleanURL.clean(try #require(URL(string: "https://www.amazon.com/dp/B08N5WRWNW#reviews")))
        #expect(amazon.url.absoluteString == "https://www.amazon.com/dp/B08N5WRWNW")
    }

    @Test("Redirect unwrapping falls through to the next parameter and handles SafeLinks")
    func redirectUnwrapping() throws {
        let google = CleanURL.clean(try #require(URL(string: "https://www.google.co.uk/url?q=not-a-url&url=https://example.com/a")))
        #expect(google.url.absoluteString == "https://example.com/a")
        let safelinks = CleanURL.clean(try #require(URL(string:
            "https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fgithub.com%2Fa%3Futm_medium%3Demail&data=05")))
        #expect(safelinks.url.absoluteString == "https://github.com/a")
        #expect(safelinks.removedCount == 2)
    }

    @Test("Allocation-free host matching agrees with the string-concatenation rule")
    func isHostMatchesReference() {
        let hosts = Self.strings(count: 300, maxLength: 9, alphabet: ["a", "b", ".", "c"], seed: 3)
        for host in hosts {
            for domain in ["a", "b.c", "ab.c", "a.b.c", ".c"] {
                #expect(PublicSuffix.isHost(host, orUnder: domain) == (host == domain || host.hasSuffix("." + domain)), "\(host) / \(domain)")
            }
        }
        #expect(!PublicSuffix.isHost("evilgoogle.com", orUnder: "google.com"))
        #expect(PublicSuffix.isHost("mail.google.com", orUnder: "google.com"))
    }

    @Test("Host normalization fast path leaves only already-normal hosts untouched")
    func normalizedHost() {
        #expect(PublicSuffix.normalizedHost(" Example.COM. ") == "example.com")
        #expect(PublicSuffix.normalizedHost("[::1]") == "::1")
        #expect(PublicSuffix.normalizedHost("example.com..") == "example.com")
        #expect(PublicSuffix.normalizedHost("xn--bcher-kva.example") == "xn--bcher-kva.example")
    }
}
