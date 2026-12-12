import Foundation
import Testing
@testable import OhmCore

/// Opt-in latency benchmarks (`OHM_PERF=1`) for command-bar ranking and state persistence at a
/// realistic profile size: 300 tabs and 10k history entries.
@Suite("Core benchmarks", .serialized, .enabled(if: ProcessInfo.processInfo.environment["OHM_PERF"] != nil))
@MainActor
struct CoreBenchmarks {
    private static func median(_ runs: Int, _ body: () throws -> Void) rethrows -> Double {
        var samples: [Double] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now
            try body()
            let d = ContinuousClock.now - start
            samples.append(Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15)
        }
        return samples.sorted()[runs / 2]
    }

    private static func populatedStore(storage: OhmStorage? = nil) -> BrowserStore {
        let store = BrowserStore.sample(storage: storage)
        let space = store.activeSpaceID
        for i in 0..<300 {
            store.openTab(url: URL(string: "https://site\(i).example.com/articles/\(i)?ref=home")!, title: "Article number \(i) about swift concurrency")
        }
        store.history = (0..<10_000).map { i in
            HistoryEntry(urlString: "https://news\(i % 700).example.org/story/\(i)", title: "Story \(i): local weather and markets", etld1: "news\(i % 700).example.org", spaceID: space)
        }
        return store
    }

    @Test func commandBarAndPersistence() throws {
        let store = Self.populatedStore()
        for query in ["sw", "zzz-no-match", "story 42", "news12"] {
            print("PERF rankCommandBar q=\(query) ms=\(Self.median(15) { _ = store.rankCommandBar(query: query) })")
        }
        print("PERF enforceLivePageBudget ms=\(Self.median(15) { _ = store.enforceLivePageBudget(maxLivePages: 300) })")
        print("PERF CleanURL ms/1k=\(Self.median(15) { for i in 0..<1_000 { _ = CleanURL.clean(URL(string: "https://www.youtube.com/watch?v=\(i)&utm_source=x&si=abc&feature=share")!) } })")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-core-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("state.sqlite").path
        print("PERF storageOpen ms=\(try Self.median(5) { _ = try OhmStorage(path: path) })")
        let persisted = Self.populatedStore(storage: try OhmStorage(path: path))
        print("PERF saveState ms=\(try Self.median(9) { try persisted.saveState() })")
        let reloaded = BrowserStore.sample(storage: try OhmStorage(path: path))
        print("PERF loadState ms=\(try Self.median(9) { _ = try reloaded.loadState() })")
    }
}

/// Pure-browsing hot paths at the profile size the speed audit targets: 200 tabs and 5,000 history
/// entries with a realistic share of non-ASCII titles, plus 2,000 real-world URLs for cleaning.
@Suite("Pure-browser benchmarks", .serialized, .enabled(if: ProcessInfo.processInfo.environment["OHM_PERF"] != nil))
@MainActor
struct PureBrowserBenchmarks {
    private static func median(_ runs: Int, _ body: () throws -> Void) rethrows -> Double {
        var samples: [Double] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now
            try body()
            let d = ContinuousClock.now - start
            samples.append(Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15)
        }
        return samples.sorted()[runs / 2]
    }

    private static let titles = [
        "Swift concurrency deep dive", "Café Müller menu and reviews", "Zürich weather forecast",
        "Amazon.com: USB-C cable", "GitHub - apple/swift", "The New York Times - Breaking News",
        "YouTube - WWDC session", "Résumé tips for engineers", "東京 travel guide", "Hacker News"
    ]

    static let realisticURLs: [URL] = (0..<2_000).map { i in
        let raw: String
        switch i % 8 {
        case 0: raw = "https://www.youtube.com/watch?v=dQw4w9WgXc\(i % 10)&si=AbCdEf\(i)&feature=share&utm_source=x"
        case 1: raw = "https://www.amazon.com/Anker-Charger-Foldable/dp/B07DFWKBF\(i % 10)/ref=sr_1_\(i)?keywords=charger&qid=\(i)"
        case 2: raw = "https://x.com/swiftlang/status/17\(i)?s=20&t=abcDEF\(i)"
        case 3: raw = "https://www.nytimes.com/2026/11/\(i % 28 + 1)/technology/ai-browser.html?smid=nytcore-ios-share"
        case 4: raw = "https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fgithub.com%2Fapple%2Fswift%2Fpull%2F\(i)%3Futm_medium%3Demail&data=05&reserved=0"
        case 5: raw = "https://github.com/apple/swift/pull/\(i)/files"
        case 6: raw = "https://www.google.com/url?q=https://www.bbc.co.uk/news/articles/c\(i)&sa=D&usg=AOvVaw"
        default: raw = "https://news.ycombinator.com/item?id=\(40_000_000 + i)"
        }
        return URL(string: raw)!
    }

    private static func populatedStore(storage: OhmStorage? = nil) -> BrowserStore {
        let store = BrowserStore.sample(storage: storage)
        let space = store.activeSpaceID
        for i in 0..<200 {
            store.openTab(url: realisticURLs[i * 7 % realisticURLs.count], title: "\(titles[i % titles.count]) #\(i)")
        }
        store.history = (0..<5_000).map { i in
            let url = realisticURLs[i % realisticURLs.count]
            return HistoryEntry(urlString: url.absoluteString, title: "\(titles[i % titles.count]) \(i)", etld1: PublicSuffix.etldPlusOne(for: url), spaceID: space)
        }
        return store
    }

    @Test func pureBrowsingHotPaths() throws {
        let store = Self.populatedStore()
        for query in ["sw", "muller", "zzz-no-match", "café", "github 12", "nytimes"] {
            print("PERF2 rankCommandBar q=\(query) ms=\(Self.median(21) { _ = store.rankCommandBar(query: query) })")
        }
        let ids = store.tabs.map(\.id)
        print("PERF2 selectTab x200 ms=\(Self.median(11) { for id in ids { store.selectTab(id) } })")
        let openClose = Self.median(11) { for i in 0..<100 { store.closeTab(store.openTab(url: Self.realisticURLs[i]).id) } }
        print("PERF2 openTab+closeTab x100 ms=\(openClose)")
        print("PERF2 CleanURL x2000 ms=\(Self.median(21) { for url in Self.realisticURLs { _ = CleanURL.clean(url) } })")
        print("PERF2 etldPlusOne x2000 ms=\(Self.median(21) { for url in Self.realisticURLs { _ = PublicSuffix.etldPlusOne(for: url) } })")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-core-perf2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("state.sqlite").path
        print("PERF2 storageColdOpen ms=\(try Self.median(9) { _ = try OhmStorage(path: path) })")
        let persisted = Self.populatedStore(storage: try OhmStorage(path: path))
        print("PERF2 saveState ms=\(try Self.median(11) { try persisted.saveState() })")
        print("PERF2 coldOpen+loadState ms=\(try Self.median(11) { _ = try BrowserStore.sample(storage: try OhmStorage(path: path)).loadState() })")
        let reloaded = BrowserStore.sample(storage: try OhmStorage(path: path))
        print("PERF2 loadState ms=\(try Self.median(11) { _ = try reloaded.loadState() })")
    }
}

/// Persistence at a heavy profile: 200 tabs and 10,000 history entries. Cold save writes a fresh
/// database; incremental save follows one `recordVisit`; load restores into a fresh store.
@Suite("Persistence benchmarks", .serialized, .enabled(if: ProcessInfo.processInfo.environment["OHM_PERF"] != nil))
@MainActor
struct PersistenceBenchmarks {
    private static func ms(_ body: () throws -> Void) rethrows -> Double {
        let start = ContinuousClock.now
        try body()
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15
    }

    private static func median(_ samples: [Double]) -> Double { samples.sorted()[samples.count / 2] }

    private static func populatedStore(storage: OhmStorage) -> BrowserStore {
        let store = BrowserStore.sample(storage: storage)
        let space = store.activeSpaceID
        let urls = PureBrowserBenchmarks.realisticURLs
        for i in 0..<200 {
            store.openTab(url: urls[i * 7 % urls.count], title: "Tab \(i)")
        }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        store.history = (0..<10_000).map { i in
            let url = urls[i % urls.count]
            return HistoryEntry(
                urlString: url.absoluteString + "#\(i)", title: "Visited page \(i)", etld1: PublicSuffix.etldPlusOne(for: url),
                spaceID: space, visitCount: 1 + i % 9, lastVisit: base.addingTimeInterval(Double(10_000 - i))
            )
        }
        return store
    }

    @Test func saveAndLoad10kHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-core-perf3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var cold: [Double] = []
        for run in 0..<9 {
            let store = Self.populatedStore(storage: try OhmStorage(path: dir.appendingPathComponent("cold\(run).sqlite").path))
            cold.append(try Self.ms { try store.saveState() })
        }
        print("PERF3 saveState cold ms=\(Self.median(cold))")

        let path = dir.appendingPathComponent("state.sqlite").path
        let store = Self.populatedStore(storage: try OhmStorage(path: path))
        try store.saveState()
        var visit: [Double] = []
        var tabSwitch: [Double] = []
        for i in 0..<21 {
            store.recordVisit(title: "Fresh \(i)", urlString: "https://fresh.example.com/\(i)", spaceID: store.activeSpaceID, maxEntries: 20_000)
            visit.append(try Self.ms { try store.saveState() })
            store.selectTab(store.tabs[i].id)
            tabSwitch.append(try Self.ms { try store.saveState() })
        }
        print("PERF3 saveState after 1 visit ms=\(Self.median(visit))")
        print("PERF3 saveState after tab switch ms=\(Self.median(tabSwitch))")

        var load: [Double] = []
        for _ in 0..<11 {
            let reader = BrowserStore.sample(storage: try OhmStorage(path: path))
            var loaded = false
            load.append(try Self.ms { loaded = try reader.loadState() })
            #expect(loaded)
            #expect(reader.history.count == 10_021)
        }
        print("PERF3 loadState ms=\(Self.median(load))")
    }
}
