import Foundation
import SQLite3
import Testing
@testable import OhmCore

/// Storage must survive locks, damaged files, and unreadable snapshots, and importers must stay bounded on hostile files.
@Suite("Durability")
@MainActor
struct DurabilityTests {
    private func withPath(_ body: (String) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-durable-\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm", ".corrupt", ".corrupt-wal", ".corrupt-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }
        try body(path)
    }

    /// Saves one recognizable visit, then checks a fresh store can save and reload through the same file.
    private func expectRoundTrip(_ path: String) throws {
        let writer = BrowserStore.sample(storage: try OhmStorage(path: path))
        writer.recordVisit(title: "Fresh", urlString: "https://fresh.example", spaceID: writer.spaces[0].id)
        try writer.saveState()
        let reader = BrowserStore.sample(storage: try OhmStorage(path: path))
        #expect(try reader.loadState())
        #expect(reader.history.first?.title == "Fresh")
    }

    @Test("Opening waits out another connection's lock instead of failing at once with SQLITE_BUSY")
    func openWaitsForLock() throws {
        try withPath { path in
            var db: OpaquePointer?
            #expect(sqlite3_open(path, &db) == SQLITE_OK)
            #expect(sqlite3_exec(db, "CREATE TABLE t(a); BEGIN EXCLUSIVE; INSERT INTO t VALUES (1);", nil, nil, nil) == SQLITE_OK)
            nonisolated(unsafe) let holder = db
            let released = DispatchSemaphore(value: 0)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                sqlite3_exec(holder, "COMMIT", nil, nil, nil)
                sqlite3_close(holder)
                released.signal()
            }
            defer { released.wait() }
            _ = try OhmStorage(path: path)
        }
    }

    @Test("A garbage or zeroed database file is kept as .corrupt and replaced, so storage still works", arguments: [0x41, 0x00] as [UInt8])
    func unreadableFileIsQuarantined(byte: UInt8) throws {
        try withPath { path in
            let junk = Data(repeating: byte, count: 8192)
            try junk.write(to: URL(fileURLWithPath: path))
            try expectRoundTrip(path)
            #expect(FileManager.default.contents(atPath: path + ".corrupt") == junk)
        }
    }

    @Test("Damaged data pages behind a valid header reset storage on load instead of failing every later save")
    func damagedPagesRecoverOnLoad() throws {
        try withPath { path in
            do {
                let store = BrowserStore.sample(storage: try OhmStorage(path: path))
                for i in 0..<300 { store.recordVisit(title: "t\(i)", urlString: "https://e\(i).example/", spaceID: store.spaces[0].id) }
                try store.saveState()
            }
            let size = try #require(try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int)
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            try handle.seek(toOffset: 4096)  // keep page 1, so the schema still reads
            handle.write(Data(repeating: 0xA5, count: size - 4096))
            try handle.close()

            let store = BrowserStore.sample(storage: try OhmStorage(path: path))
            #expect(try store.loadState() == false)
            try store.saveState()
            #expect(FileManager.default.fileExists(atPath: path + ".corrupt"))
            try expectRoundTrip(path)
        }
    }

    @Test("An undecodable snapshot is kept aside and the history table survives the next save")
    func undecodableSnapshotKeepsHistory() throws {
        try withPath { path in
            do {
                let store = BrowserStore.sample(storage: try OhmStorage(path: path))
                store.history = []
                store.recordVisit(title: "Keep me", urlString: "https://keep.example", spaceID: store.spaces[0].id)
                try store.saveState()
            }
            let storage = try OhmStorage(path: path)
            let partial = Data(#"{"profiles": ["#.utf8)
            try storage.saveSnapshot(partial, key: "browser-state")

            let store = BrowserStore.sample(storage: storage)
            #expect(throws: DecodingError.self) { try store.loadState() }
            #expect(try storage.loadSnapshot(key: "browser-state.corrupt") == partial)
            try store.saveState()
            #expect(try storage.loadHistory().map(\.entry.title) == ["Keep me"])
        }
    }

    @Test("Saving to Later reuses only the same Space's item, so a Private match never swallows a regular save")
    func laterDedupesPerSpace() throws {
        try withPath { path in
            let store = BrowserStore.sample(storage: try OhmStorage(path: path))
            let (personal, privateID) = (store.spaces[0].id, store.spaces[2].id)
            store.unlockPrivateSpace(privateID)
            let secret = store.openTab(url: URL(string: "https://shared.example/a")!, space: privateID)
            let open = store.openTab(url: URL(string: "https://shared.example/a")!, space: personal)
            let hidden = try #require(store.saveToLater(secret.id))
            let saved = try #require(store.saveToLater(open.id))
            #expect(saved.id != hidden.id)
            #expect(saved.spaceID == personal)
            #expect(store.saveToLater(open.id)?.id == saved.id)
            try store.saveState()

            let reader = BrowserStore.sample(storage: try OhmStorage(path: path))
            #expect(try reader.loadState())
            #expect(reader.laterItems.contains { $0.spaceID == personal && $0.urlString == "https://shared.example/a" })
        }
    }

    // MARK: - Importers

    @Test("An Arc item listing itself unfolds once instead of 2^depth times")
    func arcCycleIsBounded() throws {
        let json: [String: Any] = ["sidebar": ["containers": [[
            "items": [["id": "a", "title": "A", "data": [:], "childrenIds": ["a", "a"]]],
            "spaces": [["title": "Loop", "containerIDs": ["pinned", "a"]]]
        ]]]]
        let spaces = try BrowserBookmarksImporter.parse(JSONSerialization.data(withJSONObject: json))
        #expect(spaces.map(\.name) == ["Loop"])
        #expect(spaces[0].root.children.first?.children.isEmpty == true)
    }

    @Test("A binary plist that shares one folder between parents stops at the node budget")
    func safariSharedFoldersAreBounded() throws {
        let spaces = try BrowserBookmarksImporter.parse(Self.sharedFolderPlist(levels: 30))
        func count(_ node: BrowserBookmarksImporter.Node) -> Int { 1 + node.children.reduce(0) { $0 + count($1) } }
        let nodes = count(spaces[0].root)
        #expect(nodes > 1_000)  // the sharing really unfolds
        #expect(nodes <= BrowserBookmarksImporter.maxNodes + 1)
    }

    @Test("Unclosed <a tags scan linearly instead of rescanning to the end of the file")
    func netscapeUnclosedTagsAreLinear() throws {
        let html = "<DL>" + String(repeating: "<a x", count: 100_000)
        let elapsed = try ContinuousClock().measure { _ = try BrowserBookmarksImporter.parse(Data(html.utf8)) }
        #expect(elapsed < .seconds(2))  // was ~30 s for 40,000 tags
    }

    /// A Safari `Bookmarks.plist` where each folder lists the same child folder twice, written by hand because
    /// the system writer never shares objects. `levels` folders reach the one leaf by 2^levels paths.
    private static func sharedFolderPlist(levels: Int) -> Data {
        var objects: [[UInt8]] = []
        func add(_ bytes: [UInt8]) -> UInt8 { objects.append(bytes); return UInt8(objects.count - 1) }
        func string(_ s: String) -> UInt8 {
            let utf8 = Array(s.utf8)
            return add((utf8.count < 15 ? [0x50 | UInt8(utf8.count)] : [0x5F, 0x10, UInt8(utf8.count)]) + utf8)
        }
        func dict(_ pairs: [(UInt8, UInt8)]) -> UInt8 { add([0xD0 | UInt8(pairs.count)] + pairs.map(\.0) + pairs.map(\.1)) }
        let (type, list, leaf) = (string("WebBookmarkType"), string("WebBookmarkTypeList"), string("WebBookmarkTypeLeaf"))
        let (children, urlKey) = (string("Children"), string("URLString"))
        var node = dict([(type, leaf), (urlKey, string("https://a.ex"))])
        for _ in 0..<levels { node = dict([(type, list), (children, add([0xA2, node, node]))]) }
        let root = dict([(type, list), (children, add([0xA1, node]))])

        var out = Array("bplist00".utf8)
        var offsets: [Int] = []
        for object in objects { offsets.append(out.count); out += object }
        let tableOffset = out.count
        for offset in offsets { out += [UInt8(offset >> 8), UInt8(offset & 0xFF)] }
        func be64(_ value: Int) -> [UInt8] { (0..<8).reversed().map { UInt8((value >> ($0 * 8)) & 0xFF) } }
        out += [0, 0, 0, 0, 0, 0, 2, 1] + be64(objects.count) + be64(Int(root)) + be64(tableOffset)
        return Data(out)
    }
}
