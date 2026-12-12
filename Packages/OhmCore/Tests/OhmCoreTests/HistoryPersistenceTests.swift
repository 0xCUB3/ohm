import Foundation
import SQLite3
import Testing
@testable import OhmCore

/// History persists as `history_entries` rows written incrementally, never inside the snapshot JSON.
@Suite("Relational history persistence")
@MainActor
struct HistoryPersistenceTests {
    private func withDatabase(_ body: (String) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-history-\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        try body(path)
    }

    /// Runs raw SQL on a second connection, the way an outside reader would see the file.
    private func sql(_ path: String, _ statement: String) throws -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw StorageError.sqlite(code: 0, message: "open") }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, statement, -1, &stmt, nil) == SQLITE_OK else {
            throw StorageError.sqlite(code: 0, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var rows: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "")
        }
        return rows
    }

    private func reload(_ path: String) throws -> BrowserStore {
        let reader = BrowserStore.sample(storage: try OhmStorage(path: path))
        #expect(try reader.loadState())
        return reader
    }

    private func snapshotHistory(_ storage: OhmStorage) throws -> [Any] {
        let raw = try #require(try storage.loadSnapshot(key: "browser-state"))
        let json = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        return try #require(json["history"] as? [Any])
    }

    @Test("Every HistoryEntry field and the list order round-trip losslessly through history_entries")
    func losslessRoundTrip() throws {
        try withDatabase { path in
            let storage = try OhmStorage(path: path)
            let writer = BrowserStore.sample(storage: storage)
            let personal = writer.spaces[0].id
            let work = writer.spaces[1].id
            // Order deliberately disagrees with lastVisit, and dates carry sub-microsecond fractions.
            writer.history = [
                HistoryEntry(urlString: "https://café.example/ü?q=1#frag", title: "Café Müller 東京 🚀", etld1: "café.example", spaceID: personal, visitCount: 1, lastVisit: Date(timeIntervalSinceReferenceDate: 12.345678901234)),
                HistoryEntry(urlString: "https://swift.org/", title: "", etld1: "swift.org", spaceID: work, visitCount: Int(Int32.max) + 7, lastVisit: Date()),
                HistoryEntry(urlString: "https://webkit.org/blog/", title: "WebKit", etld1: "webkit.org", spaceID: personal, visitCount: 3, lastVisit: Date(timeIntervalSince1970: 1_800_000_000.123456789))
            ]
            try writer.saveState()
            #expect(try snapshotHistory(storage).isEmpty)
            #expect(try reload(path).history == writer.history)

            // Title edits in place (what the apps do on page load), revisits, and a mid-list delete.
            writer.history[2].title = "WebKit Blog"
            writer.recordVisit(title: "Swift.org", urlString: "https://swift.org/", spaceID: work, now: Date(timeIntervalSinceReferenceDate: 99.5), maxEntries: 50)
            writer.history.remove(at: 1)
            try writer.saveState()
            let reloaded = try reload(path)
            #expect(reloaded.history == writer.history)
            #expect(reloaded.history.map(\.title) == ["Swift.org", "WebKit Blog"])
            #expect(reloaded.history[0].visitCount == Int(Int32.max) + 8)

            writer.history.removeAll()
            try writer.saveState()
            #expect(try storage.loadHistory().isEmpty)
            #expect(try reload(path).history.isEmpty)
        }
    }

    @Test("A legacy snapshot with inline history loads as-is and migrates into history_entries on the next save")
    func legacySnapshotMigrates() throws {
        try withDatabase { path in
            let legacyStorage = try OhmStorage(path: path)
            let scratchPath = path + ".scratch"
            defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: scratchPath + suffix) } }
            let scratch = BrowserStore.sample(storage: try OhmStorage(path: scratchPath))
            let personal = scratch.spaces[0].id
            let privateID = scratch.spaces[2].id
            let secret = HistoryEntry(urlString: "https://secret.example/", title: "Secret", etld1: "secret.example", spaceID: privateID)
            let legacyHistory = (0..<50).map { i in
                HistoryEntry(urlString: "https://site\(i).example/", title: "Site \(i)", etld1: "site\(i).example", spaceID: personal, visitCount: i + 1, lastVisit: Date(timeIntervalSince1970: Double(1_000 + i)))
            }
            // Write the snapshot exactly as a pre-table build did: history inline, table empty.
            try scratch.saveState()
            let scratchRaw = try #require(try OhmStorage(path: scratchPath).loadSnapshot(key: "browser-state"))
            var json = try #require(try JSONSerialization.jsonObject(with: scratchRaw) as? [String: Any])
            json["history"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyHistory + [secret]))
            try legacyStorage.saveSnapshot(JSONSerialization.data(withJSONObject: json), key: "browser-state")
            #expect(try legacyStorage.loadHistory().isEmpty)

            let store = try reload(path)
            #expect(store.history == legacyHistory)

            try store.saveState()
            #expect(try legacyStorage.loadHistory().map(\.entry) == legacyHistory)
            #expect(try snapshotHistory(legacyStorage).isEmpty)
            #expect(try sql(path, "SELECT url FROM history_entries WHERE url LIKE '%secret%'").isEmpty)
            #expect(try reload(path).history == legacyHistory)
        }
    }

    @Test("Saving after one visit writes only that row and keeps the rest of history intact")
    func incrementalSaveTouchesOneRow() throws {
        try withDatabase { path in
            let storage = try OhmStorage(path: path)
            let store = BrowserStore.sample(storage: storage)
            let personal = store.spaces[0].id
            store.history = []
            for i in 0..<20 {
                store.recordVisit(title: "Page \(i)", urlString: "https://p\(i).example/", spaceID: personal, now: Date(timeIntervalSince1970: Double(i)))
            }
            try store.saveState()
            // Plant a sentinel no save would write; it survives only if untouched rows are left alone.
            _ = try sql(path, "UPDATE history_entries SET title = 'sentinel'")

            store.recordVisit(title: "Fresh", urlString: "https://fresh.example/", spaceID: personal, now: Date(timeIntervalSince1970: 100))
            try store.saveState()
            #expect(try sql(path, "SELECT title FROM history_entries ORDER BY seq DESC") == ["Fresh"] + Array(repeating: "sentinel", count: 20))

            // A revisit moves an entry to the front by rewriting just that row.
            store.recordVisit(title: "Page 5 again", urlString: "https://p5.example/", spaceID: personal, now: Date(timeIntervalSince1970: 200))
            try store.saveState()
            let titles = try sql(path, "SELECT title FROM history_entries ORDER BY seq DESC")
            #expect(titles == ["Page 5 again", "Fresh"] + Array(repeating: "sentinel", count: 19))
            #expect(try reload(path).history.map(\.urlString) == store.history.map(\.urlString))
        }
    }

    @Test("The diff emits one write per changed row and replaces the table when it is unknown or emptied")
    func historyDiffIsMinimal() {
        let space = UUID()
        let hidden: Set<UUID> = [UUID()]
        var history = (0..<5).map { HistoryEntry(urlString: "https://e\($0).example/", title: "E\($0)", etld1: "e\($0).example", spaceID: space) }
        var rows: [UUID: HistoryRow]?
        let cold = BrowserStore.historyChanges(history, hidden: hidden, rows: &rows)
        #expect(cold.replace && cold.upserts.count == 5 && cold.deletes.isEmpty)
        #expect(BrowserStore.historyChanges(history, hidden: hidden, rows: &rows) == .init(upserts: [], deletes: [], replace: false))

        history.insert(HistoryEntry(urlString: "https://new.example/", title: "New", etld1: "new.example", spaceID: space), at: 0)
        let insert = BrowserStore.historyChanges(history, hidden: hidden, rows: &rows)
        #expect(insert.upserts.map(\.entry.title) == ["New"] && insert.deletes.isEmpty && !insert.replace)

        let movedSeq = rows?[history[3].id]?.seq
        history.insert(history.remove(at: 3), at: 0)
        let move = BrowserStore.historyChanges(history, hidden: hidden, rows: &rows)
        #expect(move.upserts.count == 1 && move.deletes == [movedSeq].compactMap { $0 })

        let droppedSeq = rows?[history.last!.id]?.seq
        history.removeLast()
        let drop = BrowserStore.historyChanges(history, hidden: hidden, rows: &rows)
        #expect(drop.upserts.isEmpty && drop.deletes == [droppedSeq].compactMap { $0 })
        // Seqs strictly fall along the list, so ORDER BY seq DESC reproduces it.
        let seqs = history.compactMap { rows?[$0.id]?.seq }
        #expect(seqs == seqs.sorted(by: >) && Set(seqs).count == seqs.count)

        let cleared = BrowserStore.historyChanges([], hidden: hidden, rows: &rows)
        #expect(cleared.replace && cleared.deletes.isEmpty && rows?.isEmpty == true)
    }

    @Test("A store that never loaded replaces history_entries instead of merging into stale rows")
    func unloadedStoreReplacesTable() throws {
        try withDatabase { path in
            let first = BrowserStore.sample(storage: try OhmStorage(path: path))
            first.recordVisit(title: "Old", urlString: "https://old.example/", spaceID: first.spaces[0].id)
            try first.saveState()
            let fresh = BrowserStore.sample(storage: try OhmStorage(path: path))
            try fresh.saveState()
            #expect(try reload(path).history == fresh.history)
            #expect(try sql(path, "SELECT url FROM history_entries WHERE url LIKE '%old.example%'").isEmpty)
        }
    }

    @Test("Private Space history never reaches history_entries, even when injected or when a Space turns private")
    func privateHistoryNeverPersists() throws {
        try withDatabase { path in
            let storage = try OhmStorage(path: path)
            let store = BrowserStore.sample(storage: storage)
            let work = store.spaces[1].id
            let privateID = store.spaces[2].id
            store.unlockPrivateSpace(privateID)
            store.selectSpace(privateID)
            store.recordVisit(title: "Secret", urlString: "https://secret.example/visit", spaceID: privateID)
            store.history.append(HistoryEntry(urlString: "https://secret.example/injected", title: "Injected", etld1: "secret.example", spaceID: privateID))
            store.recordVisit(title: "Work page", urlString: "https://work.example/", spaceID: work)
            try store.saveState()
            #expect(try sql(path, "SELECT url FROM history_entries WHERE url LIKE '%secret%'").isEmpty)
            #expect(try !storage.loadHistory().contains { $0.entry.spaceID == privateID })
            #expect(store.history.contains { $0.spaceID == privateID })  // the live session keeps it

            // Work rows already on disk vanish once their Space becomes private.
            store.spaces[1].kind = .private
            try store.saveState()
            #expect(try sql(path, "SELECT url FROM history_entries WHERE url LIKE '%work.example%'").isEmpty)
        }
    }
}
