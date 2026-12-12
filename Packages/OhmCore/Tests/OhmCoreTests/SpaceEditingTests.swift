import Foundation
import SQLite3
import Testing
@testable import OhmCore

/// Seeded Spaces from `BrowserStore.sample()`: [0] Personal, [1] Work (holds the folder, Later item, route rule), [2] Private (locked).
@MainActor
@Suite("Space rename, delete, and clear history")
struct SpaceEditingTests {
    private static func withDatabase(_ body: (String) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-spaces-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        try body(path)
    }

    /// Counts `history_entries` rows on a second connection, the way an outside reader sees the file.
    private static func historyRowCount(_ path: String) throws -> Int {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw StorageError.sqlite(code: 0, message: "open") }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM history_entries", -1, &stmt, nil) == SQLITE_OK else {
            throw StorageError.sqlite(code: 0, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private static func reload(_ path: String) throws -> BrowserStore {
        let reader = BrowserStore.sample(storage: try OhmStorage(path: path))
        #expect(try reader.loadState())
        return reader
    }

    // MARK: - Rename

    @Test("Rename trims, caps at 60 characters, and refuses blank or unchanged names")
    func renameTrimsAndCaps() {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        #expect(store.renameSpace(personal, name: "  Home \n"))
        #expect(store.space(personal)?.name == "Home")
        #expect(!store.renameSpace(personal, name: "Home"))
        #expect(!store.renameSpace(personal, name: " \n\t "))
        #expect(store.space(personal)?.name == "Home")

        #expect(store.renameSpace(personal, name: String(repeating: "y", count: 200)))
        #expect(store.space(personal)?.name.count == BrowserStore.maxSpaceNameLength)
    }

    @Test("Rename refuses missing, Private, and locked Spaces, unlocked Private included")
    func renameRefusals() {
        let store = BrowserStore.sample()
        let privateID = store.spaces[2].id
        #expect(!store.renameSpace(UUID(), name: "Ghost"))
        #expect(!store.renameSpace(privateID, name: "Secret"))
        store.unlockPrivateSpace(privateID)
        #expect(!store.renameSpace(privateID, name: "Secret"))
        #expect(store.space(privateID)?.name == "Private")

        let work = store.spaces[1].id
        store.spaces[1].isLocked = true
        #expect(!store.renameSpace(work, name: "Office"))
        #expect(store.space(work)?.name == "Work")
    }

    // MARK: - Delete

    @Test("Delete removes the Space's tabs, folders, Later items, rules, split, selection, and history")
    func deleteCleansUp() throws {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let workTabs = store.tabs.filter { $0.spaceID == work }
        let extra = store.openTab(url: URL(string: "https://swift.org/blog")!, space: work)
        store.selectTab(workTabs[0].id)
        store.openInSplit(workTabs[1].id)
        #expect(store.splitSessionBySpace[work] != nil)
        store.closeTab(extra.id)
        #expect(store.splitSessionBySpace[work] != nil)
        store.selectSpace(personal)
        let personalTabs = store.tabs.filter { $0.spaceID == personal }.map(\.id)
        let personalHistory = store.history.filter { $0.spaceID == personal }.map(\.id)

        #expect(store.deleteSpace(work))
        #expect(store.space(work) == nil)
        #expect(!store.tabs.contains { $0.spaceID == work })
        #expect(!store.folders.contains { $0.spaceID == work })
        #expect(!store.laterItems.contains { $0.spaceID == work })
        #expect(!store.routeRules.contains { $0.spaceID == work })
        #expect(!store.history.contains { $0.spaceID == work })
        #expect(store.activeTabIDBySpace[work] == nil)
        #expect(store.splitSessionBySpace[work] == nil)
        #expect(store.activeSpaceID == personal)
        // Other Spaces are untouched, and a closed tab from the deleted Space never comes back.
        #expect(store.tabs.map(\.id) == personalTabs)
        #expect(store.history.map(\.id) == personalHistory)
        #expect(store.reopenLastClosedTab() == nil)
    }

    @Test("Deleting the active Space selects the nearest remaining regular Space, never a Private one")
    func deleteActiveSwitches() {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let privateID = store.spaces[2].id
        store.unlockPrivateSpace(privateID)
        store.selectSpace(work)
        // Work sits between Personal and the Private Space; Private is never the fallback.
        #expect(store.deleteSpace(work))
        #expect(store.activeSpaceID == personal)
        #expect(!store.privateSpaceGate.isPrivate)

        let profile = store.profiles[0].id
        let a = BrowserSpace(profileID: profile, name: "A")
        let b = BrowserSpace(profileID: profile, name: "B")
        store.spaces.insert(contentsOf: [a, b], at: 1)  // Personal, A, B, Private
        store.selectSpace(a.id)
        #expect(store.deleteSpace(a.id))
        #expect([personal, b.id].contains(store.activeSpaceID))
        store.selectSpace(b.id)
        #expect(store.deleteSpace(b.id))
        #expect(store.activeSpaceID == personal)
    }

    @Test("Delete refuses the last regular Space, Private and locked Spaces, and missing ids")
    func deleteRefusals() {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let privateID = store.spaces[2].id
        #expect(!store.deleteSpace(UUID()))
        #expect(!store.deleteSpace(privateID))
        store.unlockPrivateSpace(privateID)
        #expect(!store.deleteSpace(privateID))

        store.spaces[1].isLocked = true
        #expect(!store.deleteSpace(work))
        store.spaces[1].isLocked = false

        #expect(store.deleteSpace(work))
        // Personal is now the only regular Space; the Private Space does not count toward the minimum.
        #expect(!store.deleteSpace(personal))
        #expect(store.spaces.map(\.id) == [personal, privateID])
        #expect(store.spaces.filter { $0.kind != .private }.count == 1)
    }

    @Test("A deleted Space stays deleted across save and reload, history rows included")
    func deleteRoundTrip() throws {
        try Self.withDatabase { path in
            let store = BrowserStore.sample(storage: try OhmStorage(path: path))
            let work = store.spaces[1].id
            try store.saveState()
            #expect(try Self.historyRowCount(path) == 3)

            #expect(store.renameSpace(store.spaces[0].id, name: "Home"))
            #expect(store.deleteSpace(work))
            try store.saveState()
            #expect(try Self.historyRowCount(path) == 1)

            let reader = try Self.reload(path)
            #expect(reader.space(work) == nil)
            #expect(reader.spaces.first?.name == "Home")
            #expect(!reader.tabs.contains { $0.spaceID == work })
            #expect(!reader.folders.contains { $0.spaceID == work })
            #expect(!reader.laterItems.contains { $0.spaceID == work })
            #expect(!reader.routeRules.contains { $0.spaceID == work })
            #expect(reader.history.map(\.id) == store.history.map(\.id))
        }
    }

    // MARK: - Clear history

    @Test("Clearing one Space's history leaves the others and returns the removed count")
    func clearOneSpace() {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let personalIDs = store.history.filter { $0.spaceID == personal }.map(\.id)
        #expect(store.clearHistory(spaceID: work) == 2)
        #expect(store.history.map(\.id) == personalIDs)
        #expect(store.clearHistory(spaceID: work) == 0)
        #expect(store.clearHistory(spaceID: UUID()) == 0)
        #expect(store.clearHistory() == 1)
        #expect(store.history.isEmpty)
        #expect(store.clearHistory() == 0)
    }

    @Test("Cleared history is deleted from history_entries and stays gone after reload")
    func clearRoundTrip() throws {
        try Self.withDatabase { path in
            let store = BrowserStore.sample(storage: try OhmStorage(path: path))
            let personal = store.spaces[0].id
            let work = store.spaces[1].id
            store.recordVisit(title: "Docs", urlString: "https://docs.swift.org/", spaceID: personal)
            try store.saveState()
            #expect(try Self.historyRowCount(path) == 4)

            #expect(store.clearHistory(spaceID: work) == 2)
            try store.saveState()
            #expect(try Self.historyRowCount(path) == 2)
            #expect(try Self.reload(path).history.map(\.id) == store.history.map(\.id))

            #expect(store.clearHistory() == 2)
            try store.saveState()
            #expect(try Self.historyRowCount(path) == 0)
            #expect(try Self.reload(path).history.isEmpty)

            // History recorded after a clear persists normally.
            store.recordVisit(title: "Swift", urlString: "https://swift.org/", spaceID: personal)
            try store.saveState()
            #expect(try Self.historyRowCount(path) == 1)
            #expect(try Self.reload(path).history.map(\.urlString) == ["https://swift.org/"])
        }
    }

    @Test("Clearing history on a freshly loaded store deletes the rows it loaded")
    func clearAfterLoad() throws {
        try Self.withDatabase { path in
            try BrowserStore.sample(storage: try OhmStorage(path: path)).saveState()
            let reader = try Self.reload(path)
            #expect(reader.clearHistory() == 3)
            try reader.saveState()
            #expect(try Self.historyRowCount(path) == 0)
            #expect(try Self.reload(path).history.isEmpty)
        }
    }
}
