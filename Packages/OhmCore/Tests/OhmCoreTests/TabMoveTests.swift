import Foundation
import Testing
@testable import OhmCore

@MainActor
@Suite("BrowserStore.moveTab")
struct TabMoveTests {
    /// Personal Space with pinned P1, P2; folder F (collapsed) holding F1; loose A, B, C. Work Space holds W.
    @MainActor struct Fixture {
        let store = BrowserStore.sample()
        let personal: UUID
        let work: UUID
        let privateID: UUID
        let folder: TabFolder
        let p1, p2, f1, a, b, c, w: BrowserTab

        init() {
            personal = store.spaces[0].id
            work = store.spaces[1].id
            privateID = store.spaces[2].id
            folder = TabFolder(spaceID: personal, name: "Read", isExpanded: false)
            p1 = BrowserTab(spaceID: personal, kind: .pinned, title: "P1", urlString: "https://p1.test/")
            p2 = BrowserTab(spaceID: personal, kind: .pinned, title: "P2", urlString: "https://p2.test/")
            f1 = BrowserTab(spaceID: personal, kind: .folder, parentFolderID: folder.id, title: "F1", urlString: "https://f1.test/")
            a = BrowserTab(spaceID: personal, title: "A", urlString: "https://a.test/now", homeURLString: "https://a.test/opened")
            b = BrowserTab(spaceID: personal, title: "B", urlString: "https://b.test/")
            c = BrowserTab(spaceID: personal, title: "C", urlString: "https://c.test/")
            w = BrowserTab(spaceID: work, title: "W", urlString: "https://w.test/")
            store.tabs = [p1, a, w, f1, b, p2, c]
            store.folders = [folder]
        }

        func titles(_ section: TabSection, in space: UUID? = nil) -> [String] {
            store.tabs.filter { $0.spaceID == (space ?? personal) && store.section(of: $0) == section }.map(\.title)
        }
    }

    @Test("Reorders loose tabs up, down, and to the end")
    func reorderLoose() {
        let f = Fixture()
        #expect(f.store.moveTab(f.c.id, to: .loose, before: f.a.id))
        #expect(f.titles(.loose) == ["C", "A", "B"])
        #expect(f.store.moveTab(f.c.id, to: .loose, before: f.b.id))
        #expect(f.titles(.loose) == ["A", "C", "B"])
        #expect(f.store.moveTab(f.a.id, to: .loose))
        #expect(f.titles(.loose) == ["C", "B", "A"])
        #expect(f.titles(.loose, in: f.work) == ["W"])
    }

    @Test("Reorders pinned tabs")
    func reorderPinned() {
        let f = Fixture()
        #expect(f.store.moveTab(f.p2.id, to: .pinned, before: f.p1.id))
        #expect(f.titles(.pinned) == ["P2", "P1"])
        #expect(f.store.tab(f.p2.id)?.homeURLString == "https://p2.test/")
    }

    @Test("Dropping into a collapsed folder files the tab and opens the folder")
    func dropIntoFolder() {
        let f = Fixture()
        #expect(f.store.moveTab(f.b.id, to: .folder(f.folder.id)))
        #expect(f.titles(.folder(f.folder.id)) == ["F1", "B"])
        #expect(f.store.tab(f.b.id)?.kind == .folder)
        #expect(f.store.folders[0].isExpanded)
        #expect(f.store.moveTab(f.c.id, to: .folder(f.folder.id), before: f.f1.id))
        #expect(f.titles(.folder(f.folder.id)) == ["C", "F1", "B"])
    }

    @Test("Dragging a tab out of a folder makes it a loose tab")
    func dropOutOfFolder() {
        let f = Fixture()
        #expect(f.store.moveTab(f.f1.id, to: .loose, before: f.b.id))
        #expect(f.store.tab(f.f1.id)?.parentFolderID == nil)
        #expect(f.store.tab(f.f1.id)?.kind == .tab)
        #expect(f.titles(.loose) == ["A", "F1", "B", "C"])
        #expect(f.titles(.folder(f.folder.id)).isEmpty)
    }

    @Test("Pinning by drag captures the current link; unpinning by drag keeps the tab in place")
    func pinAndUnpin() {
        let f = Fixture()
        #expect(f.store.moveTab(f.a.id, to: .pinned, before: f.p2.id))
        #expect(f.titles(.pinned) == ["P1", "A", "P2"])
        #expect(f.store.tab(f.a.id)?.homeURLString == "https://a.test/now")
        #expect(f.store.tab(f.a.id)?.hasDriftedFromHome == false)

        #expect(f.store.moveTab(f.f1.id, to: .pinned))
        #expect(f.store.tab(f.f1.id)?.parentFolderID == nil)
        #expect(f.titles(.pinned) == ["P1", "A", "P2", "F1"])

        #expect(f.store.moveTab(f.p1.id, to: .loose, before: f.c.id))
        #expect(f.store.tab(f.p1.id)?.kind == .tab)
        #expect(f.titles(.loose) == ["B", "P1", "C"])
    }

    @Test("No-op moves report no change and leave state untouched")
    func noOps() {
        let f = Fixture()
        let before = f.store.tabs
        #expect(!f.store.moveTab(f.a.id, to: .loose, before: f.a.id))
        #expect(!f.store.moveTab(f.a.id, to: .loose, before: f.b.id))
        #expect(!f.store.moveTab(f.c.id, to: .loose))
        #expect(!f.store.moveTab(UUID(), to: .loose))
        #expect(!f.store.moveTab(f.a.id, to: .loose, before: UUID()))
        #expect(!f.store.moveTab(f.a.id, to: .folder(UUID())))
        #expect(f.store.tabs == before)
    }

    @Test("A target in another section, another Space, or a folder from another Space is refused")
    func crossSectionAndSpaceRejected() {
        let f = Fixture()
        let workFolder = TabFolder(spaceID: f.work, name: "Work folder")
        f.store.folders.append(workFolder)
        let before = f.store.tabs
        #expect(!f.store.moveTab(f.a.id, to: .loose, before: f.w.id))
        #expect(!f.store.moveTab(f.w.id, to: .loose, before: f.a.id))
        #expect(!f.store.moveTab(f.a.id, to: .pinned, before: f.b.id))
        #expect(!f.store.moveTab(f.a.id, to: .folder(workFolder.id)))
        #expect(f.store.tabs == before)
        #expect(f.store.tab(f.w.id)?.spaceID == f.work)
    }

    @Test("Archived tabs and favorites never move, and archived targets are refused")
    func archivedAndFavoritesRejected() {
        let f = Fixture()
        let fav = BrowserTab(spaceID: f.personal, kind: .favorite, title: "Fav", urlString: "https://fav.test/")
        var archived = BrowserTab(spaceID: f.personal, title: "Old", urlString: "https://old.test/")
        archived.archivedAt = Date()
        f.store.tabs += [fav, archived]
        let before = f.store.tabs
        #expect(!f.store.moveTab(fav.id, to: .loose))
        #expect(!f.store.moveTab(archived.id, to: .loose, before: f.a.id))
        #expect(!f.store.moveTab(f.a.id, to: .loose, before: archived.id))
        #expect(f.store.tabs == before)
    }

    @Test("A locked Private Space refuses moves; an unlocked one reorders but never reaches disk")
    func privateSpace() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-move-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let storage = try OhmStorage(path: path)
        let store = BrowserStore.sample(storage: storage)
        let privateID = store.spaces[2].id
        let x = BrowserTab(spaceID: privateID, title: "X", urlString: "https://x.test/")
        let y = BrowserTab(spaceID: privateID, title: "Y", urlString: "https://y.test/")
        store.tabs += [x, y]

        #expect(!store.moveTab(y.id, to: .loose, before: x.id))
        store.unlockPrivateSpace(privateID)
        #expect(store.moveTab(y.id, to: .loose, before: x.id))
        #expect(store.tabs.filter { $0.spaceID == privateID }.map(\.title) == ["Y", "X"])

        try store.saveState()
        let reader = BrowserStore.sample(storage: storage)
        #expect(try reader.loadState())
        #expect(!reader.tabs.contains { $0.spaceID == privateID })
    }
}
