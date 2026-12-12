import Foundation
import Testing
@testable import OhmCore

/// Synthetic fixtures only. These tests never read a real browser profile.
@MainActor
@Suite("Browser bookmarks importer")
struct BookmarksImporterTests {
    typealias Importer = BrowserBookmarksImporter

    // MARK: - Fixtures

    private static func leaf(_ url: String, _ title: String) -> [String: Any] {
        ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": url, "URIDictionary": ["title": title]]
    }

    private static func list(_ title: String, _ children: [[String: Any]]) -> [String: Any] {
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": title, "Children": children]
    }

    private static let safari: [String: Any] = list("", [
        ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History", "WebBookmarkIdentifier": "History"],
        list("BookmarksBar", [
            leaf("https://apple.com/?utm_source=bar", "Apple"),
            leaf("javascript:alert(1)", "Bookmarklet")
        ]),
        list("BookmarksMenu", [
            leaf("https://swift.org", "Swift"),
            list("Work", [
                leaf("https://example.com/docs", "Docs"),
                list("Deep", [leaf("https://deep.example", "Deep link")])
            ])
        ]),
        list("com.apple.ReadingList", [leaf("https://read.example/later", "Later")])
    ])

    private static func plist(_ format: PropertyListSerialization.PropertyListFormat) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: safari, format: format, options: 0)
    }

    private static let chromium = Data("""
    {"roots": {
      "bookmark_bar": {"type": "folder", "name": "Bookmarks bar", "children": [
        {"type": "url", "name": "GitHub", "url": "https://github.com"},
        {"type": "folder", "name": "Dev", "children": [
          {"type": "url", "name": "MDN", "url": "https://developer.mozilla.org"},
          {"type": "folder", "name": "Rust", "children": [{"type": "url", "name": "Crates", "url": "https://crates.io"}]}
        ]}
      ]},
      "other": {"type": "folder", "name": "Other bookmarks", "children": [
        {"type": "url", "name": "News", "url": "https://news.example"},
        {"type": "url", "name": "Local", "url": "file:///etc/hosts"}
      ]}
    }, "version": 1}
    """.utf8)

    private static let arc = Data("""
    {"sidebar": {"containers": [{}, {
      "topAppsContainerIDs": ["fav1"],
      "spaces": [
        {"id": "s1", "title": "Research", "newContainerIDs": [{"pinned": {}}, "pinA", {"unpinned": {}}, "unpinA"]},
        {"id": "s2", "title": "Shopping", "containerIDs": ["pinned", "pinB", "unpinned", "unpinB"]}
      ],
      "items": [
        {"id": "fav1", "data": {"tab": {"savedURL": "https://mail.example", "savedTitle": "Mail"}}},
        {"id": "pinA", "childrenIds": ["tabA", "folderA"], "data": {"itemContainer": {}}},
        {"id": "tabA", "title": "Paper", "data": {"tab": {"savedURL": "https://arxiv.org/abs/1"}}},
        {"id": "folderA", "title": "Reading", "childrenIds": ["tabA2"], "data": {"list": {}}},
        {"id": "tabA2", "data": {"tab": {"savedURL": "https://blog.example", "savedTitle": "Blog"}}},
        {"id": "unpinA", "childrenIds": ["looseA"], "data": {"itemContainer": {}}},
        {"id": "looseA", "data": {"tab": {"savedURL": "https://loose.example", "savedTitle": "Loose"}}},
        {"id": "pinB", "childrenIds": ["tabB"], "data": {"itemContainer": {}}},
        {"id": "tabB", "title": "Store", "data": {"tab": {"savedURL": "https://store.example"}}}
      ]
    }]}}
    """.utf8)

    private static let netscape = Data("""
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
    <TITLE>Bookmarks</TITLE>
    <DL><p>
      <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks Toolbar</H3>
      <DL><p>
        <DT><A HREF="https://toolbar.example/?a=1&amp;b=2">Tom &amp; Jerry&#39;s</A>
      </DL><p>
      <DT><H3>Recipes</H3>
      <DL><p>
        <DT><A HREF='https://food.example'>Food</A>
        <DT><H3>Desserts</H3>
        <DL><p>
          <DT><A HREF="https://cake.example">Cake &lt;3</A>
        </DL><p>
      </DL><p>
      <DT><A HREF="javascript:void(0)">Script</A>
      <DT><A HREF="file:///Users/me/secret.txt">File</A>
      <DT><A HREF="data:text/html,hi">Data</A>
    </DL><p>
    """.utf8)

    private static func moz(_ title: String, _ uri: String) -> [String: Any] {
        ["typeCode": 1, "type": "text/x-moz-place", "title": title, "uri": uri]
    }

    private static func mozFolder(_ title: String, _ children: [[String: Any]], guid: String? = nil, root: String? = nil) -> [String: Any] {
        var dict: [String: Any] = ["typeCode": 2, "type": "text/x-moz-place-container", "title": title, "children": children]
        dict["guid"] = guid
        dict["root"] = root
        return dict
    }

    private static func firefoxData(_ roots: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: mozFolder("", roots, guid: "root________", root: "placesRoot"))
    }

    private static let separator: [String: Any] = ["typeCode": 3, "type": "text/x-moz-place-separator", "title": ""]

    private static let firefox = try! firefoxData([
        mozFolder("menu", [
            moz("Firefox", "https://firefox.example/?utm_campaign=x"), separator,
            mozFolder("Work", [moz("Docs", "https://docs.example"), mozFolder("Deep", [moz("", "https://deep.example/path")])])
        ], guid: "menu________", root: "bookmarksMenuFolder"),
        mozFolder("toolbar", [
            moz("Pinned", "https://pinned.example"), moz("Most Visited", "place:sort=8&maxResults=10"),
            mozFolder("Dev", [moz("MDN", "https://developer.mozilla.org"), moz("Bookmarklet", "javascript:alert(1)")])
        ], guid: "toolbar_____", root: "bookmarksToolbarFolder"),
        mozFolder("unfiled", [moz("Later", "https://later.example"), moz("Blank", "about:blank")], guid: "unfiled_____"),
        mozFolder("mobile", [moz("Phone", "https://phone.example")], root: "mobileBookmarksFolder")
    ])

    // MARK: - Helpers

    private func freshStore() -> BrowserStore {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        store.tabs = []
        store.folders = []
        return store
    }

    private func importData(_ data: Data, into store: BrowserStore) throws -> ImportSummary {
        Importer.apply(try Importer.parse(data), to: store)
    }

    private func titles(_ store: BrowserStore, kind: TabKind, folder: String? = nil, space: UUID? = nil) -> [String] {
        let folderID = folder.map { name in store.folders.first { $0.name == name }?.id }
        return store.tabs.filter { tab in
            tab.kind == kind && (space == nil || tab.spaceID == space)
                && (folderID == nil || tab.parentFolderID == folderID!)
        }.map(\.title)
    }

    // MARK: - Safari

    @Test("Safari binary and XML plists import Favorites, nested folders and Reading List", arguments: [
        PropertyListSerialization.PropertyListFormat.binary, .xml
    ])
    func safariPlist(format: PropertyListSerialization.PropertyListFormat) throws {
        let data = try Self.plist(format)
        #expect(format == .binary ? data.starts(with: Array("bplist".utf8)) : String(decoding: data, as: UTF8.self).contains("<plist"))
        let store = freshStore()
        let summary = try importData(data, into: store)

        #expect(summary.linksImported == 5)
        #expect(summary.skippedCount == 1)  // javascript: bookmarklet; the History proxy never becomes a node.
        #expect(titles(store, kind: .pinned) == ["Apple"])
        #expect(store.tabs.first { $0.title == "Apple" }?.urlString == "https://apple.com/")  // utm_ stripped by CleanURL
        #expect(titles(store, kind: .folder, folder: "Bookmarks Menu") == ["Swift"])
        #expect(titles(store, kind: .folder, folder: "Work") == ["Docs"])
        #expect(titles(store, kind: .folder, folder: "Work / Deep") == ["Deep link"])
        #expect(titles(store, kind: .folder, folder: "Reading List") == ["Later"])
        #expect(!store.tabs.contains { $0.urlString.hasPrefix("javascript") || $0.title == "History" })
        #expect(store.tabs.allSatisfy { $0.spaceID == store.activeSpaceID && $0.isHibernated })
    }

    @Test("Safari leaves prefer URIDictionary.title and a plist that is not Safari's is rejected")
    func safariTitlesAndForeignPlist() throws {
        let root = Self.list("", [[
            "WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://a.example", "Title": "Fallback",
            "URIDictionary": ["title": "Preferred"]
        ]])
        let spaces = try Importer.parse(PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0))
        #expect(spaces.first?.root.children.first?.title == "Preferred")

        let foreign = try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Thing"], format: .binary, options: 0)
        #expect(throws: Importer.ImportError.unrecognized) { try Importer.parse(foreign) }
        #expect(throws: Importer.ImportError.unrecognized) { try Importer.parse(Data("bplist00garbage".utf8)) }
    }

    // MARK: - Chromium

    @Test("Chromium Bookmarks import the bar as pinned tabs, nested folders by path, and Other Bookmarks")
    func chromium() throws {
        let store = freshStore()
        let summary = try importData(Self.chromium, into: store)
        #expect(summary.linksImported == 4)
        #expect(summary.skippedCount == 1)  // file:
        #expect(titles(store, kind: .pinned) == ["GitHub"])
        #expect(titles(store, kind: .folder, folder: "Dev") == ["MDN"])
        #expect(titles(store, kind: .folder, folder: "Dev / Rust") == ["Crates"])
        #expect(titles(store, kind: .folder, folder: "Other bookmarks") == ["News"])
    }

    // MARK: - Arc

    @Test("Arc sidebar imports each Space with pinned tabs and folders, plus Favorites")
    func arc() throws {
        let spaces = try Importer.parse(Self.arc)
        #expect(spaces.map(\.name) == ["Research", "Shopping"])

        let store = freshStore()
        let before = store.spaces.count
        let summary = Importer.apply(spaces, to: store)
        #expect(summary.spacesCreated == 2)
        #expect(store.spaces.count == before + 2)
        let research = try #require(store.spaces.first { $0.name == "Research" }).id
        let shopping = try #require(store.spaces.first { $0.name == "Shopping" }).id
        #expect(titles(store, kind: .favorite, space: research) == ["Mail"])
        #expect(titles(store, kind: .pinned, space: research) == ["Paper"])
        #expect(titles(store, kind: .folder, folder: "Reading", space: research) == ["Blog"])
        #expect(titles(store, kind: .pinned, space: shopping) == ["Store"])
        // Unpinned (Today) tabs are transient in Arc and are left behind.
        #expect(!store.tabs.contains { $0.title == "Loose" })
        #expect(summary.linksImported == 4)
    }

    // MARK: - Firefox JSON

    @Test("Firefox JSON backups import the toolbar as pinned tabs and every other root as folders")
    func firefox() throws {
        let store = freshStore()
        let summary = try importData(Self.firefox, into: store)
        #expect(summary.linksImported == 7)
        #expect(summary.skippedCount == 3)  // place:, javascript:, about:; the separator never becomes a node.
        #expect(titles(store, kind: .pinned) == ["Pinned"])
        #expect(titles(store, kind: .folder, folder: "Dev") == ["MDN"])
        #expect(titles(store, kind: .folder, folder: "Bookmarks Menu") == ["Firefox"])
        #expect(store.tabs.first { $0.title == "Firefox" }?.urlString == "https://firefox.example/")
        #expect(titles(store, kind: .folder, folder: "Work") == ["Docs"])
        #expect(titles(store, kind: .folder, folder: "Work / Deep") == ["deep.example"])  // Empty title falls back to host.
        #expect(titles(store, kind: .folder, folder: "Other Bookmarks") == ["Later"])
        #expect(titles(store, kind: .folder, folder: "Mobile Bookmarks") == ["Phone"])
        #expect(store.tabs.allSatisfy { $0.spaceID == store.activeSpaceID && $0.isHibernated })
    }

    @Test("Firefox detection leaves Chromium, Arc and foreign JSON alone")
    func firefoxDetection() throws {
        #expect(try Importer.parse(Self.chromium).first?.root.children.first?.role == .toolbar)
        #expect(try Importer.parse(Self.arc).map(\.name) == ["Research", "Shopping"])
        let typeOnly = try JSONSerialization.data(withJSONObject: ["type": "text/x-moz-place-container", "children": [Self.moz("A", "https://a.example")]])
        #expect(try Importer.parse(typeOnly).first?.root.children.map(\.title) == ["A"])
        #expect(throws: Importer.ImportError.unrecognized) { try Importer.parse(Data("{\"guid\": \"root________\"}".utf8)) }
        #expect(throws: Importer.ImportError.unrecognized) { try Importer.parse(Data("{\"children\": []}".utf8)) }
    }

    @Test("Firefox trees past maxNodes stop growing")
    func firefoxNodeBudget() throws {
        let leaves = (0..<(Importer.maxNodes + 50)).map { Self.moz("", "https://n\($0).example") }
        let spaces = try Importer.parse(Self.firefoxData([Self.mozFolder("menu", leaves, guid: "menu________")]))
        let links = try #require(spaces.first?.root.children.first).children.count
        #expect(links == Importer.maxNodes - 1)  // The menu folder spends one node.
        let summary = Importer.apply(spaces, to: freshStore())
        #expect(summary.linksImported == Importer.maxLinks)
        #expect(summary.skippedCount == links - Importer.maxLinks)
    }

    // MARK: - Netscape HTML

    @Test("Netscape HTML imports nested folders, decodes entities, and drops unsafe schemes")
    func netscape() throws {
        let store = freshStore()
        let summary = try importData(Self.netscape, into: store)
        #expect(summary.linksImported == 3)
        #expect(summary.skippedCount == 3)
        #expect(titles(store, kind: .pinned) == ["Tom & Jerry's"])
        #expect(store.tabs.first { $0.kind == .pinned }?.urlString == "https://toolbar.example/?a=1&b=2")
        #expect(titles(store, kind: .folder, folder: "Recipes") == ["Food"])
        #expect(titles(store, kind: .folder, folder: "Recipes / Desserts") == ["Cake <3"])
        #expect(!store.tabs.contains { ["javascript", "file", "data"].contains(URL(string: $0.urlString)?.scheme ?? "") })
    }

    @Test("safeURL keeps cleaned http(s) only and caps length")
    func safeURL() {
        #expect(Importer.safeURL(" https://a.example/?fbclid=x&q=1 ")?.absoluteString == "https://a.example/?q=1")
        for raw in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "about:blank", "https://", "ftp://a.example"] {
            #expect(Importer.safeURL(raw) == nil, "\(raw)")
        }
        let long = "https://a.example/" + String(repeating: "a", count: Importer.maxURLLength)
        #expect(Importer.safeURL(long) == nil)
    }

    // MARK: - Safety and hygiene

    @Test("Importing the same file twice adds nothing the second time", arguments: [0, 1, 2, 3, 4])
    func repeatImportIsIdempotent(fixture: Int) throws {
        let data = try [Self.plist(.binary), Self.chromium, Self.arc, Self.netscape, Self.firefox][fixture]
        let store = freshStore()
        let first = try importData(data, into: store)
        let tabCount = store.tabs.count, folderCount = store.folders.count, spaceCount = store.spaces.count
        let second = try importData(data, into: store)
        #expect(first.linksImported > 0)
        #expect(second.linksImported == 0 && second.spacesCreated == 0 && second.foldersCreated == 0)
        #expect(second.skippedCount == first.linksImported + first.skippedCount)
        #expect(store.tabs.count == tabCount && store.folders.count == folderCount && store.spaces.count == spaceCount)
        #expect(second.message.hasPrefix("Nothing new to import"))
    }

    @Test("Links that only differ by tracking parameters dedupe within one import")
    func trackingDuplicatesCollapse() throws {
        let root = Self.list("", [Self.list("BookmarksBar", [
            Self.leaf("https://a.example/?utm_source=x", "A"), Self.leaf("https://a.example/", "A again")
        ])])
        let firefox = try Self.firefoxData([Self.mozFolder("toolbar", [
            Self.moz("A", "https://a.example/?fbclid=x"), Self.moz("A again", "https://a.example/")
        ], root: "bookmarksToolbarFolder")])
        for data in [try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0), firefox] {
            let summary = try importData(data, into: freshStore())
            #expect(summary.linksImported == 1 && summary.skippedCount == 1)
        }
    }

    @Test("Folders deeper than maxDepth are cut off in every format")
    func maxDepth() throws {
        let depth = Importer.maxDepth + 8
        var safari = Self.list("Level", [Self.leaf("https://bottom.example", "Bottom")])
        var chrome: [String: Any] = ["type": "folder", "name": "Level", "children": [["type": "url", "name": "Bottom", "url": "https://bottom.example"]]]
        var firefox = Self.mozFolder("Level", [Self.moz("Bottom", "https://bottom.example")])
        for _ in 0..<depth {
            safari = Self.list("Level", [safari])
            chrome = ["type": "folder", "name": "Level", "children": [chrome]]
            firefox = Self.mozFolder("Level", [firefox])
        }
        let html = String(repeating: "<DT><H3>Level</H3><DL>", count: depth)
            + "<DT><A HREF=\"https://bottom.example\">Bottom</A>" + String(repeating: "</DL>", count: depth)
        let inputs = [
            try PropertyListSerialization.data(fromPropertyList: Self.list("", [safari]), format: .binary, options: 0),
            try JSONSerialization.data(withJSONObject: ["roots": ["other": chrome]]),
            try Self.firefoxData([Self.mozFolder("menu", [firefox], guid: "menu________")]),
            Data(html.utf8)
        ]
        for data in inputs {
            let store = freshStore()
            _ = try importData(data, into: store)
            let deepestFolder = store.folders.map { $0.name.components(separatedBy: " / ").count }.max() ?? 0
            #expect(deepestFolder <= Importer.maxDepth)
            if !store.tabs.isEmpty {
                // Netscape flattens overflow into the deepest allowed folder instead of dropping it.
                #expect(store.tabs.map(\.title) == ["Bottom"])
            }
        }
    }

    @Test("At most maxLinks links are imported and the rest are counted as skipped")
    func maxLinks() throws {
        let extra = 25
        let range = 0..<(Importer.maxLinks + extra)
        let safari = range.map { Self.leaf("https://site\($0).example", "Site \($0)") }
        let firefox = range.map { Self.moz("Site \($0)", "https://site\($0).example") }
        for data in [
            try PropertyListSerialization.data(fromPropertyList: Self.list("", [Self.list("BookmarksMenu", safari)]), format: .binary, options: 0),
            try Self.firefoxData([Self.mozFolder("menu", firefox, guid: "menu________")])
        ] {
            let store = freshStore()
            let summary = try importData(data, into: store)
            #expect(summary.linksImported == Importer.maxLinks)
            #expect(summary.skippedCount == extra)
            #expect(store.tabs.count == Importer.maxLinks)
        }
    }

    @Test("Files over maxFileBytes are refused before parsing")
    func maxFileBytes() throws {
        let big = Data(count: Importer.maxFileBytes + 1)
        #expect(throws: Importer.ImportError.tooLarge) { try Importer.parse(big) }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-import-\(UUID().uuidString).html")
        try big.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: Importer.ImportError.tooLarge) { try Importer.parse(contentsOf: url) }
        #expect(throws: Importer.ImportError.unreadable) {
            try Importer.parse(contentsOf: url.deletingLastPathComponent().appendingPathComponent("missing-\(UUID().uuidString)"))
        }
        #expect(throws: Importer.ImportError.unrecognized) { try Importer.parse(Data("just some text".utf8)) }
        #expect(throws: Importer.ImportError.unrecognized) { try Importer.parse(Data("{\"hello\": 1}".utf8)) }
    }

    @Test("importFile reads only the given file and lands links in the active Space")
    func importFileFromDisk() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-import-\(UUID().uuidString).plist")
        try Self.plist(.xml).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = freshStore()
        let summary = try await Importer.importFile(at: url, into: store)
        #expect(summary.linksImported == 5)
        #expect(store.tabs.count == 5)
    }

    @Test("A Private active Space is never written into, even for same-named Arc Spaces")
    func privateSpaceIsNeverTargeted() throws {
        let store = freshStore()
        let privateSpace = try #require(store.spaces.first { $0.kind == .private })
        store.activeSpaceID = privateSpace.id

        let summary = try importData(Self.chromium, into: store)
        #expect(summary.linksImported == 4)
        #expect(try importData(Self.firefox, into: store).linksImported == 6)  // MDN already sits in Chromium's "Dev" folder.
        #expect(!store.tabs.contains { $0.spaceID == privateSpace.id })
        #expect(!store.folders.contains { $0.spaceID == privateSpace.id })
        #expect(store.activeSpaceID == privateSpace.id)  // Import never switches Space.

        let named = Importer.ImportedSpace(name: privateSpace.name, root: .init(title: privateSpace.name, role: .group, children: [
            .init(title: "Pinned", role: .toolbar, children: [.init(title: "Secret", url: "https://secret.example")])
        ]))
        let arcSummary = Importer.apply([named], to: store)
        #expect(arcSummary.spacesCreated == 1)
        let target = try #require(store.tabs.first { $0.title == "Secret" }).spaceID
        #expect(target != privateSpace.id)
        #expect(store.spaces.first { $0.id == target }?.kind != .private)
    }

    @Test("Summary messages read naturally")
    func summaryMessage() {
        var summary = ImportSummary()
        #expect(summary.message == "Ohm couldn’t find any links in that file.")
        summary.linksImported = 1
        summary.foldersCreated = 2
        summary.spacesCreated = 1
        summary.skippedCount = 3
        #expect(summary.message == "Imported 1 link across 2 folders into 1 new Space. Skipped 3.")

        var asideSummary = ImportSummary()
        asideSummary.linksImported = 42
        asideSummary.foldersCreated = 4
        #expect(asideSummary.migrationMessage(sourceName: "Aside") == "Imported 42 bookmarks and 4 folders from Aside.")

        var fileSummary = ImportSummary()
        fileSummary.linksImported = 3
        #expect(fileSummary.migrationMessage(sourceName: nil) == "Imported 3 bookmarks.")
        #expect(ImportSummary().migrationMessage(sourceName: nil) == "No bookmarks found in that file.")
        var skippedFile = ImportSummary()
        skippedFile.skippedCount = 2
        #expect(skippedFile.migrationMessage(sourceName: nil) == "Nothing new — those bookmarks are already in Ohm.")
        #expect(skippedFile.migrationMessage(sourceName: "Aside") == "Nothing new from Aside — those bookmarks are already in Ohm.")
    }

    @Test("Supported migration catalog includes agentic and traditional browsers and resolves safe directory fallback")
    func supportedBrowsersAndDirectoryFallback() throws {
        let ids = Importer.supportedBrowsers.map(\.id)
        for expected in ["aside", "dia", "comet", "atlas", "safari", "chrome", "arc", "brave", "edge", "firefox"] {
            #expect(ids.contains(expected))
        }
        let agentic = Set(Importer.supportedBrowsers.filter { $0.category == .agentic }.map(\.id))
        #expect(agentic == ["aside", "dia", "comet", "atlas"])

        let aside = try #require(Importer.supportedBrowsers.first { $0.id == "aside" })
        #expect(aside.bundleIDs == ["at.studio.AsideBrowser"])

        let arc = try #require(Importer.supportedBrowsers.first { $0.id == "arc" })
        #expect(arc.relativeDataPath == "Library/Application Support/Arc")

        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-mig-\(UUID().uuidString)", isDirectory: true)
        let asideParent = tempHome.appendingPathComponent("Library/Application Support/Aside", isDirectory: true)
        try FileManager.default.createDirectory(at: asideParent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        #expect(aside.resolvedDirectoryURL(homeDirectory: tempHome).standardizedFileURL == asideParent.standardizedFileURL)

        let safari = try #require(Importer.supportedBrowsers.first { $0.id == "safari" })
        #expect(safari.resolvedDirectoryURL(homeDirectory: tempHome).standardizedFileURL
            == tempHome.appendingPathComponent("Library", isDirectory: true).standardizedFileURL)

        let missingHome = tempHome.appendingPathComponent("nonexistent", isDirectory: true)
        #expect(safari.resolvedDirectoryURL(homeDirectory: missingHome).standardizedFileURL == missingHome.standardizedFileURL)
    }

    @Test("Markdown notes parser strips frontmatter, splits bullets and paragraphs, and bounds output")
    func markdownNotesParsing() throws {
        let md = """
        ---
        title: Aside Preferences
        ---
        # Instructions

        - Always summarize release notes in 3 bullet points.
        * [x] Prefer concise answers without filler.
        1. Cite official documentation links first.

        ```bash
        echo "ignored code block"
        ```

        When booking flights, prefer morning departures
        and aisle seats.
        """
        let notes = try Importer.parseMarkdownNotes(Data(md.utf8))
        #expect(notes == [
            "Always summarize release notes in 3 bullet points.",
            "Prefer concise answers without filler.",
            "Cite official documentation links first.",
            "When booking flights, prefer morning departures and aisle seats."
        ])

        let oversized = Data(count: Importer.maxFileBytes + 1)
        #expect(throws: Importer.ImportError.tooLarge) {
            try Importer.parseMarkdownNotes(oversized)
        }
    }

    @Test("Markdown notes parser never exceeds maxNotes when a bullet follows 100th paragraph")
    func markdownNotesMaxNotesCapWithBulletAfterParagraphs() throws {
        // 99 blank-separated paragraphs + 100th paragraph immediately followed by a bullet (flushParagraph hits cap)
        var lines: [String] = []
        for i in 1...99 {
            lines.append("Paragraph \(i)")
            lines.append("")
        }
        lines.append("Paragraph 100")
        lines.append("- Bullet 101 that must be dropped")
        lines.append("- Bullet 102 that must be dropped")

        let notes = try Importer.parseMarkdownNotes(Data(lines.joined(separator: "\n").utf8))
        #expect(notes.count == Importer.maxNotes)
        #expect(notes.last == "Paragraph 100")
    }

    @Test("Markdown notes parser decodes BOM-marked UTF-16 and rejects invalid non-UTF-8 bytes")
    func markdownNotesTextEncodings() throws {
        let text = "- Prefer dark mode for docs.\n\nKeep summaries concise."
        let utf16LE = try #require(text.data(using: .utf16LittleEndian))
        let utf16LEWithBOM = Data([0xFF, 0xFE]) + utf16LE
        #expect(try Importer.parseMarkdownNotes(utf16LEWithBOM) == [
            "Prefer dark mode for docs.",
            "Keep summaries concise."
        ])

        let utf16BE = try #require(text.data(using: .utf16BigEndian))
        let utf16BEWithBOM = Data([0xFE, 0xFF]) + utf16BE
        #expect(try Importer.parseMarkdownNotes(utf16BEWithBOM) == [
            "Prefer dark mode for docs.",
            "Keep summaries concise."
        ])

        // Invalid UTF-8 without a UTF-16 BOM must be rejected cleanly instead of producing replacement characters.
        let invalidBytes = Data([0x80, 0xFF, 0xFE, 0x81, 0x20, 0x61])
        #expect(throws: Importer.ImportError.unreadable) {
            try Importer.parseMarkdownNotes(invalidBytes)
        }
    }
}
