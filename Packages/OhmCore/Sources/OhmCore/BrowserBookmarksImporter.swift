import Foundation

/// Result of one import, shown inline in the import sheet.
public struct ImportSummary: Equatable, Sendable {
    public var spacesCreated = 0
    public var foldersCreated = 0
    public var linksImported = 0
    public var skippedCount = 0

    public init() {}

    public var message: String {
        guard linksImported > 0 else {
            return skippedCount > 0
                ? "Nothing new to import. Those links are already in Ohm or can’t be opened safely."
                : "Ohm couldn’t find any links in that file."
        }
        var text = "Imported \(count(linksImported, "link"))"
        if foldersCreated > 0 { text += " across \(count(foldersCreated, "folder"))" }
        if spacesCreated > 0 { text += " into \(count(spacesCreated, "new Space"))" }
        text += "."
        if skippedCount > 0 { text += " Skipped \(skippedCount)." }
        return text
    }

    public func migrationMessage(sourceName: String?) -> String {
        let trimmed = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = (trimmed?.isEmpty == false) ? trimmed : nil
        guard linksImported > 0 else {
            if skippedCount > 0 {
                if let named {
                    return "Nothing new from \(named) — those bookmarks are already in Ohm."
                }
                return "Nothing new — those bookmarks are already in Ohm."
            }
            if let named {
                return "No bookmarks found in that \(named) file."
            }
            return "No bookmarks found in that file."
        }
        var parts = [count(linksImported, "bookmark")]
        if foldersCreated > 0 { parts.append(count(foldersCreated, "folder")) }
        var text = "Imported \(parts.joined(separator: " and "))"
        if spacesCreated > 0 { text += " into \(count(spacesCreated, "new Space"))" }
        if let named { text += " from \(named)" }
        text += "."
        return text
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

/// Imports a user-chosen bookmarks file: Netscape bookmark exports (Safari, Firefox, Chrome, Orion, Zen),
/// Safari's `Bookmarks.plist` (binary or XML), a Chromium `Bookmarks` file (Chrome, Brave, Edge, Dia),
/// Arc's `StorableSidebar.json`, or a Firefox `bookmarks-YYYY-MM-DD.json` backup. It only ever reads the file
/// the caller passes in, keeps cleaned http(s) links only, and never writes into a Private Space.
public enum BrowserBookmarksImporter {
    public static let maxFileBytes = 20 * 1024 * 1024
    public static let maxLinks = 500
    public static let maxNotes = 100
    public static let maxNoteLength = 500
    public static let maxDepth = 32
    public static let maxURLLength = 8192

    /// Metadata for browsers Ohm can help the user migrate from via an explicit file picker.
    /// Ohm never reads another browser's files without the user selecting them first.
    public struct MigrationBrowser: Identifiable, Equatable, Sendable {
        public enum Category: String, Sendable, Equatable {
            case agentic
            case traditional
        }

        public let id: String
        public let name: String
        public let category: Category
        public let bundleIDs: [String]
        public let relativeDataPath: String
        public let pickerHint: String

        public init(
            id: String,
            name: String,
            category: Category,
            bundleIDs: [String],
            relativeDataPath: String,
            pickerHint: String
        ) {
            self.id = id
            self.name = name
            self.category = category
            self.bundleIDs = bundleIDs
            self.relativeDataPath = relativeDataPath
            self.pickerHint = pickerHint
        }

        /// Nearest existing directory under `homeDirectory` to pre-navigate the file picker.
        /// Never reads any file contents.
        public func resolvedDirectoryURL(
            homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
            fileManager: FileManager = .default
        ) -> URL {
            var candidate = homeDirectory.appendingPathComponent(relativeDataPath, isDirectory: true)
            let homePath = homeDirectory.standardizedFileURL.path
            while candidate.standardizedFileURL.path.hasPrefix(homePath) {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                    return candidate
                }
                let parent = candidate.deletingLastPathComponent()
                if parent.path == candidate.path { break }
                candidate = parent
            }
            return homeDirectory
        }
    }

    public static let supportedBrowsers: [MigrationBrowser] = [
        // Agentic browsers
        MigrationBrowser(
            id: "aside",
            name: "Aside",
            category: .agentic,
            bundleIDs: ["at.studio.AsideBrowser"],
            relativeDataPath: "Library/Application Support/Aside/Default",
            pickerHint: "Select Aside’s Bookmarks file, an exported HTML file, or Markdown notes (.md / .txt)."
        ),
        MigrationBrowser(
            id: "dia",
            name: "Dia",
            category: .agentic,
            bundleIDs: ["company.thebrowser.dia", "company.thebrowser.Dia"],
            relativeDataPath: "Library/Application Support/Dia/User Data/Default",
            pickerHint: "Select Dia’s Bookmarks file, an exported HTML file, or Markdown notes (.md / .txt)."
        ),
        MigrationBrowser(
            id: "comet",
            name: "Comet",
            category: .agentic,
            bundleIDs: ["ai.perplexity.comet"],
            relativeDataPath: "Library/Application Support/Comet/Default",
            pickerHint: "Select Comet’s Bookmarks file, an exported HTML file, or Markdown notes (.md / .txt)."
        ),
        MigrationBrowser(
            id: "atlas",
            name: "ChatGPT Atlas",
            category: .agentic,
            bundleIDs: ["com.openai.atlas"],
            relativeDataPath: "Library/Application Support/com.openai.atlas",
            pickerHint: "Select ChatGPT Atlas bookmarks or Markdown notes (.md / .txt)."
        ),
        // Traditional browsers
        MigrationBrowser(
            id: "safari",
            name: "Safari",
            category: .traditional,
            bundleIDs: ["com.apple.Safari"],
            relativeDataPath: "Library/Safari",
            pickerHint: "Select Safari’s Bookmarks.plist or an exported bookmarks HTML file."
        ),
        MigrationBrowser(
            id: "chrome",
            name: "Chrome",
            category: .traditional,
            bundleIDs: ["com.google.Chrome", "com.google.Chrome.canary"],
            relativeDataPath: "Library/Application Support/Google/Chrome/Default",
            pickerHint: "Select Chrome’s Bookmarks file or an exported bookmarks HTML file."
        ),
        MigrationBrowser(
            id: "arc",
            name: "Arc",
            category: .traditional,
            bundleIDs: ["company.thebrowser.Browser"],
            relativeDataPath: "Library/Application Support/Arc",
            pickerHint: "Select Arc’s StorableSidebar.json file or an exported bookmarks HTML file."
        ),
        MigrationBrowser(
            id: "brave",
            name: "Brave",
            category: .traditional,
            bundleIDs: ["com.brave.Browser"],
            relativeDataPath: "Library/Application Support/BraveSoftware/Brave-Browser/Default",
            pickerHint: "Select Brave’s Bookmarks file or an exported bookmarks HTML file."
        ),
        MigrationBrowser(
            id: "edge",
            name: "Edge",
            category: .traditional,
            bundleIDs: ["com.microsoft.edgemac"],
            relativeDataPath: "Library/Application Support/Microsoft Edge/Default",
            pickerHint: "Select Edge’s Bookmarks file or an exported bookmarks HTML file."
        ),
        MigrationBrowser(
            id: "firefox",
            name: "Firefox",
            category: .traditional,
            bundleIDs: ["org.mozilla.firefox"],
            relativeDataPath: "Library/Application Support/Firefox/Profiles",
            pickerHint: "Select a Firefox bookmarks-*.json backup or exported bookmarks HTML file."
        ),
    ]
    /// Binary plists can reference one folder from many parents, so a small file could otherwise unfold into 2^depth nodes.
    static let maxNodes = 100_000

    public enum ImportError: LocalizedError, Equatable {
        case unreadable, tooLarge, unrecognized

        public var errorDescription: String? {
            switch self {
            case .unreadable: "Ohm couldn’t open that file."
            case .tooLarge: "That file is too large to import."
            case .unrecognized: "Ohm couldn’t find bookmarks or Spaces in that file."
            }
        }
    }

    /// A folder tree shared by every format. `role` decides how a folder's direct links land in Ohm.
    public struct Node: Equatable, Sendable {
        public enum Role: Sendable { case folder, group, toolbar, favorites }
        public var title: String
        public var url: String?
        public var role: Role
        public var children: [Node]

        public init(title: String, url: String? = nil, role: Role = .folder, children: [Node] = []) {
            self.title = title
            self.url = url
            self.role = role
            self.children = children
        }
    }

    /// `name == nil` imports into the current (non-private) Space; Arc Spaces carry their own name.
    public struct ImportedSpace: Equatable, Sendable {
        public var name: String?
        public var root: Node

        public init(name: String? = nil, root: Node) {
            self.name = name
            self.root = root
        }
    }

    // MARK: - Entry points

    /// Reads and parses off the main thread, then applies to the store and saves.
    @MainActor
    public static func importFile(at url: URL, into store: BrowserStore) async throws -> ImportSummary {
        let spaces = try await Task.detached(priority: .userInitiated) { try parse(contentsOf: url) }.value
        let summary = apply(spaces, to: store)
        if summary.linksImported > 0 { try? store.saveState() }
        return summary
    }

    public static func parse(contentsOf url: URL) throws -> [ImportedSpace] {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxFileBytes else { throw ImportError.tooLarge }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw ImportError.unreadable }
        return try parse(data)
    }

    /// Reads a user-chosen Markdown or plain-text notes/instructions file and splits it into individual
    /// reviewable entries (never touching credentials; callers must still scan through `MemoryRiskScanner`).
    public static func parseMarkdownNotes(contentsOf url: URL) throws -> [String] {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxFileBytes else { throw ImportError.tooLarge }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw ImportError.unreadable }
        return try parseMarkdownNotes(data)
    }

    public static func parseMarkdownNotes(_ data: Data) throws -> [String] {
        guard data.count <= maxFileBytes else { throw ImportError.tooLarge }
        let raw = try decodeText(data)
        var lines = raw.components(separatedBy: .newlines)

        // Strip leading YAML frontmatter block if present.
        if let first = lines.first?.trimmingCharacters(in: .whitespaces), first == "---" {
            if let endIdx = lines.dropFirst().firstIndex(where: {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return t == "---" || t == "..."
            }) {
                lines = Array(lines.dropFirst(endIdx + 1))
            }
        }

        var notes: [String] = []
        var paragraphBuffer: [String] = []
        var inCodeFence = false

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty, notes.count < maxNotes else {
                paragraphBuffer.removeAll()
                return
            }
            let joined = paragraphBuffer.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphBuffer.removeAll()
            guard !joined.isEmpty else { return }
            notes.append(String(joined.prefix(maxNoteLength)))
        }

        for rawLine in lines {
            guard notes.count < maxNotes else { break }
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }
            if trimmed.isEmpty || trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                continue
            }
            if trimmed.hasPrefix("#") {
                flushParagraph()
                let headingText = trimmed.drop(while: { $0 == "#" || $0 == " " })
                    .trimmingCharacters(in: .whitespaces)
                if !headingText.isEmpty && notes.count < maxNotes && headingText.count > 24 {
                    notes.append(String(headingText.prefix(maxNoteLength)))
                }
                continue
            }
            if let bullet = stripListPrefix(trimmed) {
                flushParagraph()
                if !bullet.isEmpty && notes.count < maxNotes {
                    notes.append(String(bullet.prefix(maxNoteLength)))
                }
                continue
            }
            let cleanLine = trimmed.hasPrefix(">")
                ? trimmed.drop(while: { $0 == ">" || $0 == " " }).trimmingCharacters(in: .whitespaces)
                : trimmed
            if !cleanLine.isEmpty {
                paragraphBuffer.append(cleanLine)
            }
        }
        flushParagraph()
        return notes
    }

    /// Decodes UTF-8 (stripping an optional BOM) or BOM-marked UTF-16/UTF-32 text, rejecting invalid byte streams.
    private static func decodeText(_ data: Data) throws -> String {
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            guard let utf32 = String(data: data, encoding: .utf32) else { throw ImportError.unreadable }
            return utf32
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let utf16 = String(data: data, encoding: .utf16) else { throw ImportError.unreadable }
            return utf16
        }
        guard let utf8 = String(data: data, encoding: .utf8) else { throw ImportError.unreadable }
        return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
    }

    private static func stripListPrefix(_ line: String) -> String? {
        for prefix in ["- ", "* ", "+ "] {
            if line.hasPrefix(prefix) {
                var rest = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("[ ] ") || rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") {
                    rest = String(rest.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                }
                return rest
            }
        }
        if let dot = line.firstIndex(of: "."), dot > line.startIndex, line[..<dot].allSatisfy(\.isNumber) {
            let afterDot = line.index(after: dot)
            if afterDot < line.endIndex && line[afterDot] == " " {
                return String(line[line.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    public static func parse(_ data: Data) throws -> [ImportedSpace] {
        guard data.count <= maxFileBytes else { throw ImportError.tooLarge }
        if isPropertyList(data) {
            guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  plist["WebBookmarkType"] as? String == "WebBookmarkTypeList" else { throw ImportError.unrecognized }
            return [parseSafari(plist)]
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let roots = json["roots"] as? [String: Any] { return [parseChromium(roots)] }
            if let sidebar = json["sidebar"] as? [String: Any] { return parseArc(sidebar) }
            if isFirefoxRoot(json) { return [parseFirefox(json)] }
            throw ImportError.unrecognized
        }
        let html = String(decoding: data, as: UTF8.self)
        guard html.range(of: "<a ", options: .caseInsensitive) != nil
                || html.range(of: "<dl", options: .caseInsensitive) != nil else { throw ImportError.unrecognized }
        return [parseNetscape(html)]
    }

    // MARK: - Formats

    /// Binary plists start with `bplist`; XML plists declare a `<plist` root near the top.
    private static func isPropertyList(_ data: Data) -> Bool {
        data.starts(with: Array("bplist".utf8))
            || String(decoding: data.prefix(512), as: UTF8.self).range(of: "<plist", options: .caseInsensitive) != nil
    }

    /// One step of the dictionary walk Safari and Firefox share: a link, a folder whose `key` names a top-level root, or skip.
    private enum TreeItem { case link(String, url: String), folder(String, key: String, children: [Any]) }

    /// Capped by depth and by a node budget, since binary plists can reference one folder from many parents.
    private static func tree(_ top: [Any], special: [String: (title: String, role: Node.Role)],
                             classify: ([String: Any]) -> TreeItem?) -> ImportedSpace {
        var budget = maxNodes
        func nodes(_ any: Any, depth: Int) -> [Node] {
            guard budget > 0, let dict = any as? [String: Any] else { return [] }
            budget -= 1
            switch classify(dict) {
            case let .link(title, url): return [Node(title: title, url: url)]
            case let .folder(title, key, kids):
                let children = depth < maxDepth ? kids.flatMap { nodes($0, depth: depth + 1) } : []
                let named = depth == 1 ? special[key] : nil
                return [Node(title: named?.title ?? (title.isEmpty ? "Folder" : title), role: named?.role ?? .folder, children: children)]
            case nil: return []
            }
        }
        return ImportedSpace(root: Node(title: "Bookmarks", role: .group, children: top.flatMap { nodes($0, depth: 1) }))
    }

    /// Safari nests `WebBookmarkTypeList` folders holding `WebBookmarkTypeLeaf` links. History and other
    /// proxies are skipped, Favorites (`BookmarksBar`) become pinned tabs, and the menu and Reading List
    /// keep their own folders.
    private static func parseSafari(_ root: [String: Any]) -> ImportedSpace {
        tree(root["Children"] as? [Any] ?? [], special: [
            "BookmarksBar": ("Favorites", .toolbar),
            "BookmarksMenu": ("Bookmarks Menu", .group),
            "com.apple.ReadingList": ("Reading List", .group)
        ]) { dict in
            let title = dict["Title"] as? String ?? ""
            switch dict["WebBookmarkType"] as? String {
            case "WebBookmarkTypeLeaf":
                let uri = dict["URIDictionary"] as? [String: Any]
                return .link(uri?["title"] as? String ?? title, url: dict["URLString"] as? String ?? "")
            case "WebBookmarkTypeList": return .folder(title, key: title, children: dict["Children"] as? [Any] ?? [])
            default: return nil
            }
        }
    }

    private static func isFirefoxRoot(_ json: [String: Any]) -> Bool {
        json["children"] is [Any] && (json["guid"] as? String == "root________" || json["typeCode"] as? Int == 2
            || json["type"] as? String == "text/x-moz-place-container")
    }

    /// Firefox `bookmarks-YYYY-MM-DD.json` backups: containers (typeCode 2) hold places (typeCode 1). The toolbar
    /// becomes pinned tabs, the other roots keep their own folders, and separators (typeCode 3) drop out.
    private static func parseFirefox(_ root: [String: Any]) -> ImportedSpace {
        let guids = ["bookmarksToolbarFolder": "toolbar_____", "bookmarksMenuFolder": "menu________",
                     "unfiledBookmarksFolder": "unfiled_____", "mobileBookmarksFolder": "mobile______"]
        return tree(root["children"] as? [Any] ?? [], special: [
            "toolbar_____": ("Bookmarks Toolbar", .toolbar), "menu________": ("Bookmarks Menu", .group),
            "unfiled_____": ("Other Bookmarks", .group), "mobile______": ("Mobile Bookmarks", .group)
        ]) { dict in
            let title = dict["title"] as? String ?? ""
            switch (dict["typeCode"] as? Int, dict["type"] as? String) {
            case (1, _), (_, "text/x-moz-place"): return .link(title, url: dict["uri"] as? String ?? "")
            case (2, _), (_, "text/x-moz-place-container"):
                let key = (dict["root"] as? String).flatMap { guids[$0] } ?? dict["guid"] as? String ?? ""
                return .folder(title, key: key, children: dict["children"] as? [Any] ?? [])
            default: return nil
            }
        }
    }

    private static func parseChromium(_ roots: [String: Any]) -> ImportedSpace {
        func node(_ dict: [String: Any], role: Node.Role, fallback: String, depth: Int) -> Node {
            let title = dict["name"] as? String ?? fallback
            if dict["type"] as? String == "url" { return Node(title: title, url: dict["url"] as? String ?? "") }
            let kids = depth < maxDepth ? (dict["children"] as? [[String: Any]] ?? []) : []
            return Node(title: title, role: role, children: kids.map { node($0, role: .folder, fallback: "Folder", depth: depth + 1) })
        }
        let order: [(key: String, role: Node.Role, title: String)] = [
            ("bookmark_bar", .toolbar, "Bookmarks Bar"), ("other", .group, "Other Bookmarks"), ("synced", .group, "Mobile Bookmarks")
        ]
        let children = order.compactMap { entry in
            (roots[entry.key] as? [String: Any]).map { node($0, role: entry.role, fallback: entry.title, depth: 0) }
        }
        return ImportedSpace(root: Node(title: "Bookmarks", role: .group, children: children))
    }

    private static func parseArc(_ sidebar: [String: Any]) -> [ImportedSpace] {
        var items: [String: [String: Any]] = [:]
        var arcSpaces: [[String: Any]] = []
        var topAppIDs: [String] = []
        for case let container as [String: Any] in sidebar["containers"] as? [Any] ?? [] {
            for case let item as [String: Any] in container["items"] as? [Any] ?? [] {
                if let id = item["id"] as? String { items[id] = item }
            }
            arcSpaces += (container["spaces"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            topAppIDs += (container["topAppsContainerIDs"] as? [Any] ?? []).compactMap { $0 as? String }
        }

        // Tabs become links, `list` items become folders, and anything else (split views, containers) is see-through.
        // Each item unfolds once: ids listed twice or in a cycle would otherwise multiply at every level.
        var visited = Set<String>()
        func nodes(_ id: String, depth: Int) -> [Node] {
            guard depth < maxDepth, let item = items[id], visited.insert(id).inserted else { return [] }
            let data = item["data"] as? [String: Any] ?? [:]
            if let tab = data["tab"] as? [String: Any] {
                let title = (item["title"] as? String) ?? (tab["savedTitle"] as? String) ?? ""
                return [Node(title: title, url: tab["savedURL"] as? String ?? "")]
            }
            let kids = (item["childrenIds"] as? [String] ?? []).flatMap { nodes($0, depth: depth + 1) }
            return data["list"] != nil ? [Node(title: item["title"] as? String ?? "Folder", children: kids)] : kids
        }

        let favorites = Node(title: "Favorites", role: .favorites, children: topAppIDs.flatMap { nodes($0, depth: 0) })
        var result = arcSpaces.map { space -> ImportedSpace in
            // Newer Arc builds mark containers with `{"pinned": {}}`, older ones with the string "pinned".
            let ids = (space["newContainerIDs"] ?? space["containerIDs"]) as? [Any] ?? []
            let marker = ids.firstIndex { ($0 as? String) == "pinned" || ($0 as? [String: Any])?["pinned"] != nil }
            let pinnedID = marker.flatMap { ids.indices.contains($0 + 1) ? ids[$0 + 1] as? String : nil }
            let pinned = Node(title: "Pinned", role: .toolbar, children: pinnedID.map { nodes($0, depth: 0) } ?? [])
            let name = (space["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Arc Space"
            return ImportedSpace(name: name, root: Node(title: name, role: .group, children: [pinned]))
        }
        if !favorites.children.isEmpty {
            if result.isEmpty { result.append(ImportedSpace(root: Node(title: "Bookmarks", role: .group))) }
            result[0].root.children.insert(favorites, at: 0)
        }
        return result
    }

    private static let netscapeTag = try! NSRegularExpression(
        pattern: #"<(/?)(DL|H3|A)\b([^<>]*)>([^<]*)"#, options: [.caseInsensitive]
    )
    private static let hrefAttribute = try! NSRegularExpression(
        pattern: #"\bHREF\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: [.caseInsensitive]
    )

    /// Walks `<DL>`, `<DT><H3>` and `<DT><A HREF>` tags in order. Forgiving of missing closing tags, and linear
    /// because a tag's attributes stop at the next `<`: with `[^>]*`, every unclosed `<a` rescanned to the end.
    private static func parseNetscape(_ html: String) -> ImportedSpace {
        let ns = html as NSString
        var stack = [Node(title: "Bookmarks", role: .group)]
        var pushed: [Bool] = []
        var pending: Node?

        func closeTop() {
            let done = stack.removeLast()
            stack[stack.count - 1].children.append(done)
        }

        for match in netscapeTag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let isClose = match.range(at: 1).length > 0
            let tag = ns.substring(with: match.range(at: 2)).uppercased()
            let attrs = ns.substring(with: match.range(at: 3))
            let text = decodeEntities(ns.substring(with: match.range(at: 4))).trimmingCharacters(in: .whitespacesAndNewlines)
            switch (tag, isClose) {
            case ("DL", false):
                let canNest = pending != nil && stack.count < maxDepth
                if canNest, let folder = pending { stack.append(folder) }
                pushed.append(canNest)
                pending = nil
            case ("DL", true):
                if pushed.popLast() == true { closeTop() }
            case ("H3", false):
                let upper = attrs.uppercased()
                let role: Node.Role = upper.contains("PERSONAL_TOOLBAR_FOLDER") ? .toolbar
                    : upper.contains("UNFILED_BOOKMARKS_FOLDER") ? .group : .folder
                pending = Node(title: text.isEmpty ? "Folder" : text, role: role)
            case ("A", false):
                let range = NSRange(location: 0, length: (attrs as NSString).length)
                guard let href = hrefAttribute.firstMatch(in: attrs, range: range) else { continue }
                let group = href.range(at: 1).location != NSNotFound ? 1 : 2
                let url = decodeEntities((attrs as NSString).substring(with: href.range(at: group)))
                stack[stack.count - 1].children.append(Node(title: text, url: url))
            default:
                break
            }
        }
        while stack.count > 1 { closeTop() }
        return ImportedSpace(root: stack[0])
    }

    // MARK: - Applying to the store

    /// Adds links as sleeping tabs in one batch. Never switches Space or tab, never targets a Private Space,
    /// reuses same-named Spaces and folders, and skips links already present in the same folder or row.
    @MainActor
    public static func apply(_ imported: [ImportedSpace], to store: BrowserStore, now: Date = Date()) -> ImportSummary {
        var summary = ImportSummary()
        var spaces = store.spaces
        var folders = store.folders
        var tabs = store.tabs
        var seen = Set(tabs.map { dedupKey($0.spaceID, $0.parentFolderID, $0.kind, $0.urlString) })
        let profileID = store.activeSpace?.profileID ?? store.profiles.first?.id ?? UUID()
        let tints = SpaceTint.allCases.filter { $0 != .graphite }

        func makeSpace(_ name: String, symbol: String) -> UUID {
            let space = BrowserSpace(profileID: profileID, name: name, symbolName: symbol, tint: tints[summary.spacesCreated % tints.count])
            let insertAt = spaces.lastIndex { $0.kind != .private }.map { $0 + 1 } ?? 0
            spaces.insert(space, at: insertAt)
            summary.spacesCreated += 1
            return space.id
        }

        func spaceID(named name: String?) -> UUID {
            if let name {
                return spaces.first { $0.kind != .private && $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id
                    ?? makeSpace(name, symbol: "square.grid.2x2")
            }
            if let active = store.activeSpace, active.kind != .private { return active.id }
            return spaces.first { $0.kind != .private }?.id ?? makeSpace("Personal", symbol: "person")
        }

        func folderID(_ name: String, in space: UUID) -> UUID {
            if let existing = folders.first(where: { $0.spaceID == space && $0.name == name }) { return existing.id }
            let folder = TabFolder(spaceID: space, name: name, isExpanded: false)
            folders.append(folder)
            summary.foldersCreated += 1
            return folder.id
        }

        func add(_ link: Node, kind: TabKind, folder: String?, space resolveSpace: () -> UUID) {
            guard summary.linksImported < maxLinks, let url = safeURL(link.url ?? "") else {
                summary.skippedCount += 1
                return
            }
            let space = resolveSpace()
            let parent = folder.map { folderID($0, in: space) }
            let tabKind: TabKind = parent == nil ? kind : .folder
            guard seen.insert(dedupKey(space, parent, tabKind, url.absoluteString)).inserted else {
                summary.skippedCount += 1
                return
            }
            let title = String(link.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
            tabs.append(BrowserTab(
                spaceID: space, kind: tabKind, parentFolderID: parent,
                title: title.isEmpty ? (url.host ?? url.absoluteString) : title,
                urlString: url.absoluteString, homeURLString: url.absoluteString,
                engine: EngineRouter.engine(for: url, sitePolicy: store.sitePolicy(for: url, spaceID: space), requiresChromiumCapability: false),
                openedAt: now, lastActiveAt: now, isHibernated: true
            ))
            summary.linksImported += 1
        }

        // Folders nest by path ("Work / Docs"). Toolbar, favorites, and group roots don't prefix their subfolders.
        func walk(_ node: Node, kind: TabKind, folder: String?, prefix: String, space: () -> UUID) {
            for child in node.children {
                if child.url != nil {
                    add(child, kind: kind, folder: folder, space: space)
                    continue
                }
                switch child.role {
                case .toolbar: walk(child, kind: .pinned, folder: nil, prefix: "", space: space)
                case .favorites: walk(child, kind: .favorite, folder: nil, prefix: "", space: space)
                case .group: walk(child, kind: .folder, folder: child.title, prefix: "", space: space)
                case .folder:
                    let name = prefix.isEmpty ? child.title : "\(prefix) / \(child.title)"
                    walk(child, kind: .folder, folder: name, prefix: name, space: space)
                }
            }
        }

        for entry in imported {
            var resolved: UUID?
            // Spaces are created on first imported link, so an empty Arc Space never shows up.
            let space = {
                if let resolved { return resolved }
                let id = spaceID(named: entry.name)
                resolved = id
                return id
            }
            walk(entry.root, kind: .folder, folder: entry.root.title, prefix: "", space: space)
        }

        if summary.linksImported > 0 {
            store.spaces = spaces
            store.folders = folders
            store.tabs = tabs
        }
        return summary
    }

    // MARK: - Helpers

    /// Only absolute http(s) URLs with a host survive, with tracking parameters and redirect wrappers removed.
    /// `javascript:`, `file:`, `data:`, `about:`, `chrome:`, `blob:` and junk are dropped.
    public static func safeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= maxURLLength,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return CleanURL.clean(url).url
    }

    private static func dedupKey(_ space: UUID, _ folder: UUID?, _ kind: TabKind, _ url: String) -> String {
        "\(space)|\(folder?.uuidString ?? "kind\(kind.rawValue)")|\(url)"
    }

    private static let namedEntities: [Substring: Character] = [
        "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " "
    ]

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            if let semi = tail.prefix(10).firstIndex(of: ";"), let char = entity(tail[..<semi]) {
                out.append(char)
                rest = tail[tail.index(after: semi)...]
            } else {
                out.append("&")
                rest = tail
            }
        }
        return out + rest
    }

    private static func entity(_ name: Substring) -> Character? {
        if let named = namedEntities[name] { return named }
        guard name.first == "#" else { return nil }
        let digits = name.dropFirst()
        let isHex = digits.first == "x" || digits.first == "X"
        let value = isHex ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return value.flatMap { Unicode.Scalar($0) }.map(Character.init)
    }
}
