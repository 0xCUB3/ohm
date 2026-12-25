import Foundation
import OhmCore
import OhmMemory

// MARK: - Types

/// What an unlocked Space holds now, as far as a setup needs it.
public struct AgentSpaceContents: Sendable, Equatable {
    public struct Page: Sendable, Equatable {
        public let id: UUID
        public let addresses: [String]
        public let place: SpaceSetup.Place
        public let folder: String?
        public init(id: UUID, addresses: [String], place: SpaceSetup.Place, folder: String? = nil) {
            (self.id, self.addresses, self.place, self.folder) = (id, addresses, place, folder)
        }
    }
    public struct Chat: Sendable, Equatable {
        public let id: UUID
        public let folder: String?
        public let messages: [String]
        public init(id: UUID, folder: String?, messages: [String]) {
            (self.id, self.folder, self.messages) = (id, folder, messages)
        }
    }
    public let id: UUID
    public let name: String
    public let symbol: String?
    public let color: String
    public let pages: [Page]
    public let chats: [Chat]
    public init(id: UUID, name: String, symbol: String?, color: String, pages: [Page] = [], chats: [Chat] = []) {
        (self.id, self.name, self.symbol, self.color, self.pages, self.chats) = (id, name, symbol, color, pages, chats)
    }
}

/// Everything an agent wants of one Space, which it asks for in one `browser_spaces` call.
public struct SpaceSetup: Sendable, Equatable, Decodable {
    public enum Place: String, Sendable, Codable, CaseIterable {
        case pinned
        case saved
        case open
    }
    public struct Page: Sendable, Equatable, Decodable {
        public internal(set) var url: String
        public let title: String?
        public let folder: String?
        private let `as`: Place?
        public var place: Place { folder == nil ? `as` ?? .pinned : .saved }
    }
    public struct Chat: Sendable, Equatable, Decodable {
        public internal(set) var folder: String?
        public let message: String?
    }

    // MARK: - Static Variables

    private static let maximumPages = 400
    static let maximumQuestion = 2_000

    // MARK: - Variables

    public let space: String
    public let name: String?
    public let symbol: String?
    public let color: String?
    public private(set) var pages: [Page]?
    public internal(set) var chat: Chat?
    public let note: String?
    public let sharesSignIns: Bool?

    // MARK: - Initializers

    init(arguments: [String: Any]) throws {
        do {
            self = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: arguments))
        } catch {
            throw AgentDispatchError.invalidArguments(
                "A setup is {space, name?, symbol?, color?, pages?: [{url, as?: pinned|saved|open, folder?, title?}], chat?: {folder?, message?}, note?, sharesSignIns?}."
            )
        }
        guard !space.allSatisfy(\.isWhitespace), name?.allSatisfy(\.isWhitespace) != true else {
            throw AgentDispatchError.invalidArguments("Name the Space.")
        }
        guard pages?.count ?? 0 <= Self.maximumPages else {
            throw AgentDispatchError.invalidArguments("Set up at most \(Self.maximumPages) pages at a time.")
        }
        var known: Set<String> = []
        pages = try pages?.map { page in
            var page = page
            page.url = try Self.address(page.url)
            return page
        }.filter { known.insert(Self.key($0.url)).inserted }
    }

    // MARK: - Actions - Pages

    public static func path(of address: String) -> String {
        URL(string: address).flatMap { $0.isFileURL ? $0.path : nil } ?? address
    }

    // MARK: - Actions - Notes

    func memoryNote(in spaceID: UUID) -> (
        id: String, text: String, scope: MemoryBlockMetadata.Scope, access: MemoryAccessContext
    )? {
        guard let note else { return nil }
        let space = spaceID.uuidString.lowercased()
        let project = chat?.folder.map { (slug: ($0 as NSString).lastPathComponent.lowercased(), path: $0) }
        let id =
            "setup-"
            + MemoryVault.sha256Hex(Data([space, project?.path ?? "", note].joined(separator: "\n").utf8)).prefix(16)
        let scope: MemoryBlockMetadata.Scope =
            project.map { .project(slug: $0.slug, path: $0.path) } ?? .space(id: space)
        let access = MemoryAccessContext(
            spaceID: space, isPrivateSpace: false, projectSlug: project?.slug, projectPath: project?.path)
        return (id, note, scope, access)
    }

    // MARK: - Actions - Addresses

    private static func address(_ raw: String) throws -> String {
        let path = raw.hasPrefix("file://") ? URL(string: raw)?.path : (raw as NSString).expandingTildeInPath
        if let path, path.hasPrefix("/") {
            let file = URL(filePath: path).standardizedFileURL
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                throw AgentDispatchError.invalidArguments("There is no file at \(path).")
            }
            return file.absoluteString
        }
        guard let url = OhmCLIArgParser.normalizedOpenURL(raw) else {
            throw AgentDispatchError.invalidArguments("“\(raw)” is neither a web address nor the full path of a file.")
        }
        return url.absoluteString
    }

    static func key(_ address: String) -> String {
        guard var parts = URLComponents(string: address) else { return address }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        parts.path = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        return parts.string ?? address
    }
}

/// What a setup still has to do in its Space: both what the person is asked and all that is done.
public struct SpaceSetupChanges: Sendable, Equatable {
    public struct Placed: Sendable, Equatable {
        public let id: UUID
        public let page: SpaceSetup.Page
    }

    // MARK: - Static Variables

    private static let hiddenCharacters = CharacterSet.controlCharacters.union(.newlines)

    // MARK: - Variables

    public let spaceID: UUID?
    public let spaceName: String
    public let newName: String?
    public let symbol: String?
    public let color: String?
    public let added: [SpaceSetup.Page]
    public let moved: [Placed]
    public let kept: [Placed]
    public let chat: SpaceSetup.Chat?
    public let chatID: UUID?
    public let note: String?
    let noteID: String?
    public let partner: AgentSpaceSummary?

    public var isEmpty: Bool { isOnlyLook && newName == nil && symbol == nil && color == nil }
    var isOnlyLook: Bool { spaceID != nil && added.isEmpty && moved.isEmpty && chat == nil && note == nil }
    var question: String {
        let title = Self.shown(newName ?? spaceName)
        var lines = [spaceID == nil ? "Set up a new Space, “\(title)”" : "Change the Space “\(Self.shown(spaceName))”"]
        if let partner { lines.append("• Share sign-ins, history and the lock with “\(Self.shown(partner.name))”") }
        if newName != nil, spaceID != nil { lines.append("• Rename it “\(title)”") }
        if let symbol { lines.append("• Give it the icon “\(Self.shown(symbol))”") }
        if let color { lines.append("• Make it \(color)") }
        for (verb, pages) in [("Add", added), ("Move", moved.map(\.page))] {
            var places: [(name: String, pages: [String])] = []
            for page in pages {
                let place = page.folder.map { "the folder “\(Self.shown($0))”" } ?? "\(page.place.rawValue) tabs"
                if places.last?.name != place { places.append((place, [])) }
                places[places.count - 1].pages.append(Self.shown(page: page.url))
            }
            lines += places.map { "• \(verb) to \($0.name): \($0.pages.joined(separator: ", "))" }
        }
        if let chat {
            let folder = chat.folder.map { " that can work in \(Self.shown(path: $0))" } ?? ""
            lines.append("• Start a chat\(folder)" + (chat.message.map { ": “\(Self.shown($0))”" } ?? ""))
        }
        if let note { lines.append("• Remember “\(Self.shown(note))”") }
        return lines.joined(separator: "\n")
    }

    // MARK: - Initializers

    init(
        _ setup: SpaceSetup, in space: AgentSpaceContents?, noteID: String? = nil, partner: AgentSpaceSummary? = nil
    ) {
        self.partner = space == nil && setup.sharesSignIns != false ? partner : nil
        spaceID = space?.id
        spaceName = space?.name ?? setup.name ?? setup.space
        newName = space.flatMap { setup.name == $0.name ? nil : setup.name }
        symbol = setup.symbol == space?.symbol ? nil : setup.symbol
        color = setup.color == space?.color ? nil : setup.color

        var added: [SpaceSetup.Page] = []
        var moved: [Placed] = []
        var kept: [Placed] = []
        for page in setup.pages ?? [] {
            let key = SpaceSetup.key(page.url)
            let same = space?.pages.filter { $0.addresses.contains { SpaceSetup.key($0) == key } } ?? []
            if let tab = same.first(where: {
                $0.place == page.place && (page.folder == nil || $0.folder == page.folder)
            }) {
                kept.append(Placed(id: tab.id, page: page))
            } else if let tab = same.first {
                moved.append(Placed(id: tab.id, page: page))
            } else {
                added.append(page)
            }
        }
        (self.added, self.moved, self.kept) = (added, moved, kept)

        chatID = setup.chat.flatMap { chat in
            space?.chats.first {
                (chat.folder == nil || $0.folder == chat.folder) && (chat.message.map($0.messages.contains) ?? true)
            }?.id
        }
        chat = chatID == nil ? setup.chat : nil
        note = noteID == nil ? setup.note : nil
        self.noteID = noteID
    }

    // MARK: - Actions - Words

    private static func shown(page url: String) -> String {
        if let file = URL(string: url), file.isFileURL { return shown(path: file.path) }
        guard url.hasPrefix("https://") else { return shown(url) }
        let rest = url.dropFirst("https://".count)
        let address = rest.hasPrefix("www.") ? rest.dropFirst(4) : rest
        return shown(String(address.hasSuffix("/") ? address.dropLast() : address))
    }

    private static func shown(path: String) -> String { shown((path as NSString).abbreviatingWithTildeInPath) }
    private static func shown(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: Self.hiddenCharacters.contains) else { return text }
        let cleaned = text.unicodeScalars.map { Self.hiddenCharacters.contains($0) ? " " : $0 }
        return String(String.UnicodeScalarView(cleaned))
    }
}

/// What a setup did, which an agent checks its work by.
public struct SpaceSetupReport: Sendable, Encodable {
    public struct Page: Sendable, Encodable {
        public let url: String
        public let tabID: UUID?
        public let place: SpaceSetup.Place
        public let folder: String?
        public let status: String
        public init(_ page: SpaceSetup.Page, tabID: UUID?, status: String) {
            (url, self.tabID, place, folder, self.status) = (page.url, tabID, page.place, page.folder, status)
        }
    }
    public struct Item: Sendable, Encodable {
        public let id: String
        public let status: String
        public init(id: String, status: String) { (self.id, self.status) = (id, status) }
    }

    public private(set) var changed = false
    public private(set) var space: Item
    public var pages: [Page]
    public var chat: Item?
    public var note: Item?
    public let keeps: [String]?
    init(_ changes: SpaceSetupChanges, of current: AgentSpaceContents? = nil) {
        keeps =
            changes.isEmpty && changes.kept.isEmpty
            ? current?.pages.filter { $0.place != .open }.compactMap(\.addresses.first).map(SpaceSetup.path(of:)) : nil
        space = Item(id: changes.spaceID?.uuidString ?? "", status: "unchanged")
        pages = changes.kept.map { Page($0.page, tabID: $0.id, status: "unchanged") }
        chat = changes.chatID.map { Item(id: $0.uuidString, status: "unchanged") }
        note = changes.noteID.map { Item(id: $0, status: "unchanged") }
    }
    public init(_ changes: SpaceSetupChanges, in spaceID: UUID) {
        self.init(changes)
        changed = true
        let changesSpace = changes.newName != nil || changes.symbol != nil || changes.color != nil
        space = Item(
            id: spaceID.uuidString, status: changes.spaceID == nil ? "created" : changesSpace ? "changed" : "unchanged")
    }
}
