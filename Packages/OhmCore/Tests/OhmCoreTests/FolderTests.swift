import Foundation
import Testing
@testable import OhmCore

@MainActor
@Suite("BrowserStore folders")
struct FolderTests {
    private static func withStorage(_ body: (OhmStorage) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-folders-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        try body(try OhmStorage(path: path))
    }

    @Test("A blank name becomes New Folder in the active Space; names are trimmed and capped")
    func createBlank() throws {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let folder = try #require(store.createFolder(name: "  \n "))
        #expect(folder.name == "New Folder")
        #expect(folder.spaceID == personal)
        #expect(folder.isExpanded)
        #expect(store.folders.last == folder)

        #expect(store.createFolder(name: "  Research ")?.name == "Research")
        let long = String(repeating: "x", count: 200)
        #expect(store.createFolder(name: long)?.name.count == BrowserStore.maxFolderNameLength)
    }

    @Test("An initial tab in the same Space is filed into the new folder")
    func createWithTab() throws {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let loose = try #require(store.tabs.first { $0.spaceID == personal && $0.kind == .tab })
        let pinned = try #require(store.tabs.first { $0.spaceID == personal && $0.kind == .pinned })

        let folder = try #require(store.createFolder(name: "News", initialTabID: loose.id))
        #expect(store.tab(loose.id)?.kind == .folder)
        #expect(store.tab(loose.id)?.parentFolderID == folder.id)

        // A pinned tab can be filed too, and leaves the pinned section.
        let other = try #require(store.createFolder(name: "Pins", initialTabID: pinned.id))
        #expect(store.tab(pinned.id)?.parentFolderID == other.id)
        #expect(store.section(of: store.tab(pinned.id)!) == .folder(other.id))
    }

    @Test("Cross-Space, favorite, and archived initial tabs are ignored but the folder is still made")
    func createIgnoresIneligibleTab() throws {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        let workTab = BrowserTab(spaceID: work, title: "W", urlString: "https://w.test/")
        let favorite = BrowserTab(spaceID: personal, kind: .favorite, title: "F", urlString: "https://f.test/")
        var archived = BrowserTab(spaceID: personal, title: "A", urlString: "https://a.test/")
        archived.archivedAt = Date()
        store.tabs += [workTab, favorite, archived]
        let before = store.tabs

        for id in [workTab.id, favorite.id, archived.id] {
            let folder = try #require(store.createFolder(name: "X", spaceID: personal, initialTabID: id))
            #expect(folder.spaceID == personal)
        }
        #expect(store.tabs == before)
    }

    @Test("A locked or missing Space refuses new folders")
    func createRefusedWhenLocked() {
        let store = BrowserStore.sample()
        let privateID = store.spaces[2].id
        let count = store.folders.count
        #expect(store.createFolder(name: "Secret", spaceID: privateID) == nil)
        #expect(store.createFolder(name: "Nowhere", spaceID: UUID()) == nil)
        #expect(store.folders.count == count)
    }

    @Test("Renames trim, cap, and refuse blank or unchanged names and missing folders")
    func rename() throws {
        let store = BrowserStore.sample()
        let folder = try #require(store.createFolder(name: "Old"))
        #expect(store.renameFolder(folder.id, name: "  New  "))
        #expect(store.folders.first { $0.id == folder.id }?.name == "New")
        #expect(!store.renameFolder(folder.id, name: "New"))
        #expect(!store.renameFolder(folder.id, name: " New\n"))
        #expect(!store.renameFolder(folder.id, name: "   "))
        #expect(!store.renameFolder(UUID(), name: "Ghost"))
        #expect(store.renameFolder(folder.id, name: String(repeating: "y", count: 120)))
        #expect(store.folders.first { $0.id == folder.id }?.name.count == BrowserStore.maxFolderNameLength)
    }

    @Test("A locked Space refuses renames; unlocking allows them")
    func renameRefusedWhenLocked() throws {
        let store = BrowserStore.sample()
        let privateID = store.spaces[2].id
        store.unlockPrivateSpace(privateID)
        let folder = try #require(store.createFolder(name: "Mine", spaceID: privateID))
        store.lockPrivateSpaces()
        #expect(!store.renameFolder(folder.id, name: "Other"))
        #expect(store.folders.first { $0.id == folder.id }?.name == "Mine")
        store.unlockPrivateSpace(privateID)
        #expect(store.renameFolder(folder.id, name: "Other"))
    }

    @Test("Created and renamed folders survive a save and load with their tabs")
    func renameRoundTrip() throws {
        try Self.withStorage { storage in
            let store = BrowserStore.sample(storage: storage)
            let personal = store.spaces[0].id
            let loose = try #require(store.tabs.first { $0.spaceID == personal && $0.kind == .tab })
            let folder = try #require(store.createFolder(name: "Draft", initialTabID: loose.id))
            #expect(store.renameFolder(folder.id, name: "Final"))
            try store.saveState()

            let reader = BrowserStore.sample(storage: storage)
            #expect(try reader.loadState())
            let restored = try #require(reader.folders.first { $0.id == folder.id })
            #expect(restored.name == "Final")
            #expect(restored.spaceID == personal)
            #expect(reader.tab(loose.id)?.parentFolderID == folder.id)
            #expect(reader.tab(loose.id)?.kind == .folder)
        }
    }

    @Test("Private Space folders and their tabs never reach disk")
    func privateFoldersNotPersisted() throws {
        try Self.withStorage { storage in
            let store = BrowserStore.sample(storage: storage)
            let privateID = store.spaces[2].id
            store.unlockPrivateSpace(privateID)
            let secret = BrowserTab(spaceID: privateID, title: "S", urlString: "https://secret.test/")
            store.tabs.append(secret)
            let folder = try #require(store.createFolder(name: "Secret Plans", spaceID: privateID, initialTabID: secret.id))
            #expect(store.tab(secret.id)?.parentFolderID == folder.id)
            try store.saveState()

            let reader = BrowserStore.sample(storage: storage)
            #expect(try reader.loadState())
            #expect(!reader.folders.contains { $0.id == folder.id || $0.spaceID == privateID })
            #expect(reader.tab(secret.id) == nil)
            #expect(reader.space(privateID)?.isLocked == true)
            let raw = try #require(try storage.loadSnapshot(key: "browser-state"))
            #expect(String(decoding: raw, as: UTF8.self).range(of: "Secret Plans") == nil)
        }
    }
}
