import Darwin
import Foundation
import SQLite3
import Synchronization
import Testing

@testable import OhmMemory

@Suite("Context Awareness block storage")
struct ContextBlockStoreTests {
    // MARK: - Types

    private final class Spy: MemorySearchIndexSpy {
        let operations = Mutex<[String]>([])
        func recordIndexOperation(_ operation: String) { operations.withLock { $0.append(operation) } }
    }

    // MARK: - Variables

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let space = UUID()
    private var context: MemoryAccessContext {
        MemoryAccessContext(spaceID: space.uuidString.lowercased(), isPrivateSpace: false)
    }

    // MARK: - Actions - Fixtures

    private func store(
        spy: Spy? = nil, maxRevisions: Int = 50_000, maxBytes: Int = 250 * 1024 * 1024,
        preferences: ActivityWatcherPreferences = .init(isEnabled: true)
    ) -> ContextBlockStore {
        ContextBlockStore(
            databaseURL: directory.appendingPathComponent("blocks.sqlite"), maxRevisions: maxRevisions,
            maxCompressedBytes: maxBytes, spy: spy, preferencesProvider: { preferences })
    }

    private func capture(
        _ text: String, title: String = "Notes", spaceID: UUID? = nil, age: Double = 0,
        coverage: ContextCoverage = .full
    ) -> ContextCapture {
        ContextCapture(
            capturedAt: Date().addingTimeInterval(-age), spaceID: spaceID, kind: .draftInput,
            bundleID: "test.writer", appName: "Writer", title: title, text: text, coverage: coverage)
    }

    // MARK: - Actions - Persistence

    @Test func largeDocumentRoundTripAndEdit() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let paragraph = String(repeating: "A line with whitespace, café 👩🏽‍🚀 and punctuation.  ", count: 65)
        let original = (0..<300).map { "\($0) \(paragraph)\r\n\n" }.joined() + "Tailmarker"
        #expect(original.utf8.count > 1_000_000)
        let first = try #require(try await store.record(capture(original, spaceID: space, age: 310)))
        let stats = try await store.stats()
        #expect(stats.blockCount > 200)
        #expect(stats.compressedBytes < original.utf8.count)
        var info = stat()
        for suffix in ["", "-wal", "-shm"] {
            #expect(lstat(store.databaseURL.path + suffix, &info) == 0)
            #expect(info.st_mode & 0o777 == 0o600)
        }
        await store.relieveMemoryPressure()
        #expect(await !store.isOpen)
        let hits = try await store.search(query: "Tailmarker", context: context)
        #expect(hits.map(\.revision.id) == [first.id])
        var offset = 0
        var result = ""
        while true {
            let page = try #require(
                try await store.readRevision(id: first.id, offset: offset, maxChars: 11_971, context: context))
            result += page.text
            #expect(page.offset == offset && page.totalChars == first.totalChars)
            #expect(page.hasMore == (page.nextOffset != nil))
            guard let next = page.nextOffset else { break }
            try #require(next > offset)
            offset = next
        }
        #expect(result.utf8.elementsEqual(original.utf8))
        let edit = original.replacingOccurrences(of: "\n160 ", with: "\nRevised paragraph 160 ")
        let second = try #require(try await store.record(capture(edit, spaceID: space)))
        #expect(first.id != second.id && first.sourceID == second.sourceID)
        let changed = try await store.stats()
        #expect(changed.blockCount == stats.blockCount + 1)
        try await store.forgetRevision(id: first.id)
        #expect(try await store.stats().blockCount == stats.blockCount)
        #expect(try await store.search(query: "Tailmarker", context: context).map(\.revision.id) == [second.id])
    }

    @Test func typingBurstAndClearedDraft() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        var text = "The first paragraph"
        for pause in 0..<10 {
            text += " draftword\(pause)"
            let seen = try #require(try await store.record(capture(text, age: Double(10 - pause) * 10)))
            #expect(seen.seenCount == pause + 1)
        }
        let draft = try #require(try await store.recent(context: context).first)
        let stats = try await store.stats()
        #expect(stats.revisionCount == 1 && stats.blockCount == 1)
        #expect(stats.compressedBytes == (try (Data(text.utf8) as NSData).compressed(using: .zlib)).length)
        #expect(draft.dwellSeconds >= 90 && draft.previewText == text && draft.totalChars == text.count)
        let revised = text.replacingOccurrences(of: "draftword9", with: "finalmarker")
        #expect(try await store.record(capture(revised))?.id == draft.id)
        #expect(try await store.search(query: "draftword9", context: context).isEmpty)
        #expect(try await store.search(query: "finalmarker", context: context).first?.revision.id == draft.id)
        #expect(try await store.record(capture("")) == nil)
        let short = try #require(try await store.record(capture("The first")))
        #expect(short.id != draft.id)
        #expect(try await store.readRevision(id: draft.id, context: context)?.text == revised)
        #expect(try await store.readRevision(id: short.id, context: context)?.text == "The first")
    }

    @Test func pageRefinementsReuseOnlyTheCurrentRevision() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        func page(_ body: String, trigger: ContextCaptureTrigger) -> ContextCapture {
            ContextCapture(
                spaceID: space, kind: .webPage, bundleID: "test.reader", appName: "Reader",
                canonicalURL: "https://example.org/doc", title: "Doc", text: body, trigger: trigger)
        }
        let prefix = String(repeating: "The first section of the document.\n", count: 260)
        let first = try #require(try await store.record(page(prefix + "firstmarker", trigger: .navigation)))
        let next = try #require(try await store.record(page(prefix + "secondmarker", trigger: .navigation)))
        let edited = try #require(try await store.record(page(prefix + "thirdmarker", trigger: .typingIdle)))
        #expect(first.id != next.id && next.id == edited.id)
        #expect(try await store.search(query: "secondmarker", context: context).isEmpty)
        #expect(
            try await store.readRevision(id: first.id, maxChars: Int.max, context: context)?.text == prefix
                + "firstmarker")
        #expect(
            try await store.readRevision(id: edited.id, maxChars: Int.max, context: context)?.text == prefix
                + "thirdmarker")
    }

    @Test func nativeClockTicksKeepVerbatimSnapshot() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        func native(_ text: String, age: Double) -> ContextCapture {
            ContextCapture(
                capturedAt: Date().addingTimeInterval(-age), kind: .nativeApp, bundleID: "test.timer",
                appName: "Timer", title: "Work", text: text, coverage: .visible)
        }
        let original = "Meet at 4:55 PM\n4:55 PM\n12:03:45\nWorking for 3s\nJust now"
        let next = "Meet at 4:55 PM\n5:02 PM\n12:10:45\nWorking for 7m 3s\n2m ago"
        let first = try #require(try await store.record(native(original, age: 900)))
        #expect(try await store.record(native(next, age: 450))?.id == first.id)
        let edited = next.replacingOccurrences(of: "Meet at 4:55", with: "Meet at 5:30")
        let second = try #require(try await store.record(native(edited, age: 0)))
        #expect(second.id != first.id)
        #expect(try await store.readRevision(id: first.id, context: context)?.text == original)
        #expect(try await store.readRevision(id: second.id, context: context)?.text == edited)
    }

    @Test func migratesStoredBodiesWithoutLosingRevisions() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let paragraph = String(repeating: "Engineering considerations for incremental document updates. ", count: 1000)
        var revisions: [ContextRevision] = []
        for n in 1...12 {
            let revision = try #require(
                try await store.record(capture(paragraph + "marker\(n)", age: Double(13 - n) * 400)))
            revisions.append(revision)
        }
        await store.relieveMemoryPressure()
        let url = store.databaseURL
        func installLegacyIndex() throws {
            var db: OpaquePointer?
            try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            let legacy = """
                DROP TABLE context_fts;
                CREATE VIRTUAL TABLE context_fts USING fts5(title,app_name,canonical_url,preview_text,body,
                    tokenize='porter unicode61 remove_diacritics 2');
                INSERT INTO context_fts(rowid,title,app_name,canonical_url,preview_text,body)
                    SELECT r.id,s.title,s.app_name,s.canonical_url,r.preview_text,'\(paragraph)marker'||r.id
                    FROM context_revision r JOIN context_source s ON r.source_id=s.id;
                INSERT INTO context_fts(context_fts) VALUES('optimize');
                VACUUM;
                """
            try #require(sqlite3_exec(db, legacy, nil, nil, nil) == SQLITE_OK)
        }
        try installLegacyIndex()
        let before = try Data(contentsOf: url).count
        for (index, revision) in revisions.enumerated() {
            let term = "marker\(index+1)"
            #expect(try await store.search(query: term, context: context).first?.revision == revision)
            let page = try await store.readRevision(id: revision.id, maxChars: Int.max, context: context)
            #expect(page?.text == paragraph + term)
        }
        await store.relieveMemoryPressure()
        let after = try Data(contentsOf: url).count
        print("[bench] 12 revisions, stored FTS bodies \(before) bytes, contentless \(after) bytes")
        #expect(after * 2 < before)
    }

    @Test func scopeAndAccess() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = Spy()
        let store = store(spy: spy)
        let other = UUID()
        let a = try #require(try await store.record(capture("sharedword", spaceID: space)))
        let b = try #require(try await store.record(capture("sharedword", spaceID: other)))
        let mac = try #require(try await store.record(capture("sharedword")))
        #expect(try await store.stats().blockCount == 3)
        #expect(try await store.readRevision(id: b.id, context: context) == nil)
        #expect(try await store.recent(spaceID: other, context: context).isEmpty)
        #expect(try await store.recent(includeMacWide: false, context: context).map(\.id) == [a.id])
        #expect(
            try await store.search(query: "sharedword", context: context).map(\.revision.id).sorted() == [a.id, mac.id])
        #expect(try await store.overview(context: context).total == 2)
        let unbound = MemoryAccessContext(isPrivateSpace: false)
        #expect(try await store.recent(context: unbound).map(\.id) == [mac.id])
        #expect(try await store.search(query: "sharedword", spaceID: space, context: unbound).isEmpty)
        await store.relieveMemoryPressure()
        spy.operations.withLock { $0.removeAll() }
        let blocked = MemoryAccessContext(spaceID: space.uuidString, isPrivateSpace: true)
        #expect(try await store.recent(context: blocked).isEmpty)
        #expect(try await store.search(query: "sharedword", context: blocked).isEmpty)
        #expect(try await store.overview(context: blocked) == .empty)
        #expect(try await store.readRevision(id: a.id, context: blocked) == nil)
        for locked in [false, true] {
            let denied = ContextCapture(
                spaceID: space, kind: .webPage, bundleID: "app.ohm.browser", appName: "Ohm",
                title: "Secret", text: "private", isPrivateSpace: !locked, isLockedSpace: locked)
            #expect(try await store.record(denied) == nil)
        }
        #expect(spy.operations.withLock { $0.isEmpty })
    }

    @Test func redactionAcrossBoundaryAndMetadata() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let secret = "ghp_" + String(repeating: "Z", count: 35)
        let input = ContextCapture(
            spaceID: space, kind: .webPage, bundleID: "app.ohm.browser", appName: "Ohm",
            canonicalURL: "https://example.org/?token=sensitivedata", title: secret,
            text: String(repeating: "x", count: 3993) + " " + secret + " endmarker")
        let revision = try #require(try await store.record(input))
        #expect(!revision.title.contains(secret))
        #expect(revision.canonicalURL?.contains("sensitivedata") == false)
        let page = try #require(try await store.readRevision(id: revision.id, context: context))
        #expect(page.text.hasSuffix("[REDACTED:github_token] endmarker"))
        #expect(try await store.search(query: String(secret.dropFirst(4)), context: context).isEmpty)
        #expect(try await store.search(query: "endmarker", context: context).count == 1)
    }

    @Test func forgetSuppressesOnlyTheForgottenScope() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let old = try #require(try await store.record(capture("oldmarker")))
        let current = try #require(try await store.record(capture("currentmarker")))
        try await store.forgetRevision(id: old.id)
        #expect(try await store.record(capture("oldmarker")) == nil)
        #expect(try await store.search(query: "oldmarker", context: context).isEmpty)
        #expect(try await store.stats().blockCount == 1)
        // Earlier versions could forget a whole source, and what they forgot stays out.
        let earlier = SQLiteHandleBox()
        try earlier.connect(to: store.databaseURL.path, flags: SQLITE_OPEN_READWRITE)
        try earlier.exec("INSERT INTO context_tombstone SELECT source_key,0 FROM context_source")
        earlier.close()
        try await store.forgetRevision(id: current.id)
        await store.relieveMemoryPressure()
        #expect(try await store.record(capture("newmarker")) == nil)
        #expect(try await store.stats().blockCount == 0)
        #expect(try await store.search(query: "currentmarker", context: context).isEmpty)
        #expect(try await store.record(capture("currentmarker", spaceID: space)) != nil)
        try await store.delete(since: nil)
        #expect(try await store.record(capture("oldmarker")) != nil)
    }

    @Test func textPastANULSurvives() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let revision = try #require(try await store.record(capture("before\0aftermarker", title: "Head\0Tail")))
        #expect(revision.title == "Head\0Tail" && revision.previewText == "before\0aftermarker")
        #expect(try await store.search(query: "aftermarker", context: context).map(\.revision.id) == [revision.id])
    }

    @Test func partialCapturesAndDwell() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let first = try #require(try await store.record(capture("alpha\n", age: 120, coverage: .partial)))
        let seen = try #require(try await store.record(capture("alpha\n", age: 5, coverage: .partial)))
        #expect(seen.seenCount == 2 && seen.dwellSeconds == 60)
        let next = try #require(try await store.record(capture("beta", coverage: .partial)))
        #expect(first.id == next.id && next.seenCount == 3)
        #expect(try await store.readRevision(id: first.id, context: context)?.text == "alpha\nbeta")
        #expect(try await store.search(query: "beta", app: "Writer", kinds: [.draftInput], context: context).count == 1)
        #expect(try await store.search(query: "beta", kinds: [.meetingAudio], context: context).isEmpty)
        #expect(try await store.recent(before: first.capturedAt, context: context).isEmpty)
    }

    @Test func pruneAndDeleteCollectOrphans() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(maxRevisions: 2)
        try await store.record(capture("expiredmarker", age: 90_000))
        try await store.record(capture("first", age: 3600), retentionDays: 1)
        #expect(try await store.stats().blockCount == 1)
        try await store.record(capture("middle", age: 500))
        try await store.record(capture("latest"))
        #expect(try await store.stats().blockCount == 2)
        try await store.delete(since: Date().addingTimeInterval(-300))
        #expect(try await store.stats().blockCount == 1)
        #expect(try await store.recent(context: context).map(\.previewText) == ["middle"])
        await store.relieveMemoryPressure()
        let limited = self.store(maxBytes: 20)
        #expect(try await limited.record(capture("this document is larger than the whole budget")) == nil)
        #expect(try await limited.recent(context: context).map(\.previewText) == ["middle"])
        try await limited.record(capture("replacement"))
        #expect(try await limited.recent(context: context).map(\.previewText) == ["replacement"])
        #expect(try await limited.stats().blockCount == 1)
    }

    @Test func optInAndExclusions() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        defaults.set(true, forKey: ActivityWatcherPreferences.enabledKey)
        var prefs = ActivityWatcherPreferences.load(from: defaults)
        #expect(prefs.webPageCaptureEnabled && prefs.nativeAppCaptureEnabled)
        #expect(
            !prefs.clipboardCaptureEnabled && !prefs.notificationsCaptureEnabled && !prefs.meetingAudioCaptureEnabled)
        prefs.nativeAppCaptureEnabled = false
        prefs.webPageCaptureEnabled = false
        prefs.clipboardCaptureEnabled = true
        prefs.notificationsCaptureEnabled = true
        prefs.meetingAudioCaptureEnabled = true
        prefs.save(to: defaults, notify: false)
        #expect(ActivityWatcherPreferences.load(from: defaults) == prefs)
        #expect(try await store(preferences: prefs).record(capture("private")) == nil)
        let store = store()
        for kind in [ContextCaptureKind.clipboard, .notification, .meetingAudio, .webPage] {
            #expect(
                try await store.record(
                    ContextCapture(kind: kind, bundleID: "test", appName: "Test", title: "", text: "content")) == nil)
        }
        for domain in ["online.chase.com", "mychart.example.org", "login.example.com", "wallet.example.net"] {
            #expect(ActivityWatcherExclusion.isExcluded(bundleID: nil, appName: nil, url: "https://\(domain)/"))
        }
        #expect(!ActivityWatcherExclusion.isExcluded(bundleID: nil, appName: nil, url: "https://notchase.com/"))
        #expect(ActivityWatcherExclusion.isExcluded(bundleID: "com.duosecurity.helper", appName: nil))
        #expect(await !store.isOpen)
    }

    @Test func clearedAndForgottenWordsAreScrubbedFromDisk() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        func rawDiskContains(_ needle: String) -> Bool {
            let targets = [Data(needle.utf8), Data(needle.lowercased().utf8)]
            for suffix in ["", "-wal", "-shm"] {
                let path = store.databaseURL.path + suffix
                if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                    targets.contains(where: { data.range(of: $0) != nil })
                {
                    return true
                }
            }
            return false
        }
        _ = try #require(try await store.record(capture("stillhere", title: "Retained")))
        let expired = try #require(
            try await store.record(capture("zzexpiredmarker", title: "Past", age: 100000), retentionDays: 7))
        #expect(try await store.pruneExpired(retentionDays: 1) == 1)
        #expect(!rawDiskContains(expired.previewText))
        let body = "zzforgotmarker " + String(repeating: "word ", count: 100) + "zzbodymarker"
        let forgot = try #require(try await store.record(capture(body)))
        #expect(try await store.search(query: "zzbodymarker", context: context).count == 1)
        #expect(rawDiskContains("zzforgotmarker"))
        try await store.forgetRevision(id: forgot.id)
        #expect(!rawDiskContains("zzforgotmarker") && !rawDiskContains("zzbodymarker"))
        #expect(try await store.search(query: "zzbodymarker", context: context).isEmpty)
        #expect(try await store.search(query: "stillhere", context: context).count == 1)

        let recent = try #require(try await store.record(capture("zzrecentmarker unique word")))
        #expect(recent.id > 0 && rawDiskContains("zzrecentmarker"))
        try await store.delete(since: Date().addingTimeInterval(-60))
        #expect(!rawDiskContains("zzrecentmarker"))

        _ = try #require(try await store.record(capture("zzclearmarker unique word")))
        #expect(rawDiskContains("zzclearmarker"))
        try await store.clearAll()
        #expect(!rawDiskContains("zzclearmarker"))
        #expect(try await store.stats().compressedBytes == 0)
    }

    @Test func boundaryGraphemeClustersReadCleanly() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let first = try #require(
            try await store.record(
                ContextCapture(
                    spaceID: space, kind: .webPage, bundleID: "test", appName: "Test",
                    canonicalURL: "https://example.org/doc", title: "Doc", text: "Line one\r",
                    trigger: .scroll, coverage: .partial)))
        let appended = try #require(
            try await store.record(
                ContextCapture(
                    spaceID: space, kind: .webPage, bundleID: "test", appName: "Test",
                    canonicalURL: "https://example.org/doc", title: "Doc", text: "\nLine two e",
                    trigger: .scroll, coverage: .partial)))
        #expect(appended.id == first.id)
        let accented = try #require(
            try await store.record(
                ContextCapture(
                    spaceID: space, kind: .webPage, bundleID: "test", appName: "Test",
                    canonicalURL: "https://example.org/doc", title: "Doc", text: "\u{0301} end",
                    trigger: .scroll, coverage: .partial)))
        let read = try #require(try await store.readRevision(id: accented.id, context: context))
        #expect(read.text == "Line one\r\nLine two e\u{0301} end")
    }

    @Test func deleteBySpaceAndPruneExpired() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store()
        let spaceA = UUID()
        let spaceB = UUID()
        let ctxA = MemoryAccessContext(spaceID: spaceA.uuidString, isPrivateSpace: false)
        let ctxB = MemoryAccessContext(spaceID: spaceB.uuidString, isPrivateSpace: false)
        _ = try #require(try await store.record(capture("SPACE_A_ONLY", spaceID: spaceA)))
        _ = try #require(try await store.record(capture("SPACE_B_KEEP", spaceID: spaceB)))
        _ = try #require(try await store.record(capture("EXPIRED_OLD", age: 10 * 86_400), retentionDays: 30))
        try await store.delete(spaceID: spaceA)
        #expect(try await store.recent(spaceID: spaceA, includeMacWide: false, context: ctxA).isEmpty)
        #expect(try await store.recent(spaceID: spaceB, includeMacWide: false, context: ctxB).count == 1)
        let pruned = try await store.pruneExpired(retentionDays: 7)
        #expect(pruned == 1)
        #expect(try await store.search(query: "EXPIRED_OLD", context: context).isEmpty)
    }

    @Test func activityGenerationAndDigestCacheInvalidateOnChanges() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = Spy()
        let state = Mutex<(now: Date, prefs: ActivityWatcherPreferences)>(
            (Date(), ActivityWatcherPreferences(isEnabled: true)))
        let store = ContextBlockStore(
            databaseURL: directory.appendingPathComponent("gen-blocks.sqlite"), spy: spy,
            nowProvider: { state.withLock { $0.now } },
            preferencesProvider: { state.withLock { $0.prefs } })
        let learning = MemoryLearningPreferences(learnFromActivity: true)
        let baseNow = state.withLock { $0.now }

        func recordVisit(dayOffset: Double, url: String = "https://example.org/work") async throws {
            let capture = ContextCapture(
                capturedAt: baseNow.addingTimeInterval(dayOffset * 86_400), spaceID: space, kind: .webPage,
                bundleID: "app.ohm.browser", appName: "Ohm", canonicalURL: url, title: "Atlas", text: "raw")
            _ = try #require(try await store.record(capture))
        }

        try await recordVisit(dayOffset: -2)
        try await recordVisit(dayOffset: -1)

        // First call scans metadata once; second unchanged call hits cache with zero scan.
        let gen1 = try await store.activityGeneration()
        let first = try await store.activityDigest(context: context, preferences: learning)
        let second = try await store.activityDigest(context: context, preferences: learning)
        #expect(!first.items.isEmpty)
        #expect(first.fingerprint == second.fingerprint)
        #expect(spy.operations.withLock { $0.filter { $0 == "context:digest-scan" }.count } == 1)
        #expect(spy.operations.withLock { $0.filter { $0 == "context:digest-cache-hit" }.count } == 1)

        // Private and locked contexts never touch cache or leak metadata.
        let privateCtx = MemoryAccessContext(spaceID: space.uuidString, isPrivateSpace: true)
        let lockedCtx = MemoryAccessContext(spaceID: space.uuidString, isPrivateSpace: false, isLockedSpace: true)
        #expect(try await store.activityDigest(context: privateCtx, preferences: learning).items.isEmpty)
        #expect(try await store.activityDigest(context: lockedCtx, preferences: learning).items.isEmpty)
        #expect(spy.operations.withLock { $0.filter { $0 == "context:digest-cache-hit" }.count } == 1)

        // Capture insert bumps generation and forces recomputation.
        try await recordVisit(dayOffset: 0, url: "https://swift.org/docs")
        let gen2 = try await store.activityGeneration()
        #expect(gen2 > gen1)
        _ = try await store.activityDigest(context: context, preferences: learning)
        #expect(spy.operations.withLock { $0.filter { $0 == "context:digest-scan" }.count } == 2)

        // Exclusion change bumps generation and invalidates cache.
        state.withLock { $0.prefs.excludedDomains = ["example.org"] }
        let gen3 = try await store.activityGeneration()
        #expect(gen3 > gen2)
        _ = try await store.activityDigest(context: context, preferences: learning)
        #expect(spy.operations.withLock { $0.filter { $0 == "context:digest-scan" }.count } == 3)

        // Retention rollover across UTC days invalidates cache even without a DB write.
        state.withLock { $0.now = baseNow.addingTimeInterval(2 * 86_400) }
        _ = try await store.activityDigest(context: context, preferences: learning)
        #expect(spy.operations.withLock { $0.filter { $0 == "context:digest-scan" }.count } == 4)

        // Deletion bumps generation and invalidates cache.
        try await store.delete(spaceID: space)
        let gen4 = try await store.activityGeneration()
        #expect(gen4 > gen3)
        let empty = try await store.activityDigest(context: context, preferences: learning)
        #expect(empty.items.isEmpty)
    }
}
