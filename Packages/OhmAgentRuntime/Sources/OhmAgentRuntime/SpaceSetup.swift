import CryptoKit
import Foundation
import OhmCore
import OhmMemory

// MARK: - Types

/// What an unlocked Space holds now, as far as a setup needs it.
public struct AgentSpaceContents: Sendable, Equatable {
    public struct Page: Sendable, Equatable {
        public let id: UUID
        /// The address the tab was saved at and the one it shows.
        public let addresses: [String]
        public let place: SpaceSetup.Place
        public let folder: String?

        public init(id: UUID, addresses: [String], place: SpaceSetup.Place, folder: String? = nil) {
            self.id = id
            self.addresses = addresses
            self.place = place
            self.folder = folder
        }
    }

    public struct Chat: Sendable, Equatable {
        public let id: UUID
        public let folder: String?
        public let messages: [String]

        public init(id: UUID, folder: String?, messages: [String]) {
            self.id = id
            self.folder = folder
            self.messages = messages
        }
    }

    public let id: UUID
    public let name: String
    /// Nil while the Space wears its ohm instead.
    public let symbol: String?
    public let color: String
    public let pages: [Page]
    public let chats: [Chat]
    public let instructions: String
    public let folder: SpaceFolder?

    public init(
        id: UUID, name: String, symbol: String?, color: String, pages: [Page] = [], chats: [Chat] = [],
        instructions: String = "", folder: SpaceFolder? = nil
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.color = color
        self.pages = pages
        self.chats = chats
        self.instructions = instructions
        self.folder = folder
    }
}

/// Everything an agent wants of one Space, which it asks for in one `browser_spaces` call.
public struct SpaceSetup: Sendable, Equatable, Decodable {
    public enum Place: String, Sendable, Codable, CaseIterable {
        case pinned, saved, open
    }

    public struct Page: Sendable, Equatable, Decodable {
        /// A web address, or a file's path until `init(arguments:)` makes it one.
        public internal(set) var url: String
        public let title: String?
        public let folder: String?
        private let `as`: Place?

        /// Only saved tabs go in a folder here.
        public var place: Place { folder == nil ? `as` ?? .pinned : .saved }
    }

    public struct Chat: Sendable, Equatable, Decodable {
        public internal(set) var folder: String?
        public let message: String?
    }

    // MARK: - Static Variables

    private static let maximumPages = 400
    /// What fits in the one question the person answers, which leaves nothing out.
    static let maximumQuestion = 2_000
    /// The core holds no more.
    private static let maximumInstructions = 4_000

    // MARK: - Variables

    /// The Space's ID or name. A name no Space has makes one.
    public let space: String
    public let name: String?
    public let symbol: String?
    public let color: String?
    public private(set) var pages: [Page]?
    public internal(set) var chat: Chat?
    public let note: String?
    /// What every chat in the Space is told, or blank for nothing.
    public private(set) var instructions: String?
    /// The folder the Space's new chats work in on this Mac.
    public internal(set) var projectFolder: String?
    /// The note in that folder that keeps track of the work.
    public let tracker: String?
    /// Whether a new Space shares the sign-ins of the one the agent works in, as one the person makes does.
    public let sharesSignIns: Bool?

    // MARK: - Initializers

    init(arguments: [String: Any]) throws {
        do {
            self = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: arguments))
        } catch {
            throw AgentDispatchError.invalidArguments(
                "A setup is {space, name?, symbol?, color?, pages?: [{url, as?: pinned|saved|open, folder?, title?}], chat?: {folder?, message?}, note?, instructions?, projectFolder?, tracker?, sharesSignIns?}."
            )
        }
        guard !space.allSatisfy(\.isWhitespace), name?.allSatisfy(\.isWhitespace) != true else {
            throw AgentDispatchError.invalidArguments("Name the Space.")
        }
        guard pages?.count ?? 0 <= Self.maximumPages else {
            throw AgentDispatchError.invalidArguments("Set up at most \(Self.maximumPages) pages at a time.")
        }
        instructions = instructions.map(Self.visible)
        guard instructions?.utf16.count ?? 0 <= Self.maximumInstructions else {
            throw AgentDispatchError.invalidArguments(
                "Instructions can have up to \(Self.maximumInstructions) characters. Keep the rest in the project's files."
            )
        }
        var known: Set<String> = []
        pages = try pages?.map { page in
            var page = page
            page.url = try Self.address(page.url)
            return page
        }.filter { known.insert(Self.key($0.url)).inserted }
    }

    // MARK: - Actions - Instructions

    /// `text` without the characters a person reading it wouldn't see, so what they allow is all that is kept.
    private static func visible(_ text: String) -> String {
        let shown = text.replacing("\r\n", with: "\n").unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control: scalar == "\n"
            case .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: false
            default: !scalar.properties.isDefaultIgnorableCodePoint
            }
        }
        return String(String.UnicodeScalarView(shown)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Actions - Pages

    /// A page by its address, a file by its path.
    public static func path(of address: String) -> String {
        URL(string: address).flatMap { $0.isFileURL ? $0.path : nil } ?? address
    }

    // MARK: - Actions - Notes

    /// The note as memory keeps it in Space `spaceID`: about the chat's project, or else the whole Space. The same note
    /// always has the same ID.
    func memoryNote(in spaceID: UUID) -> (
        id: String, text: String, scope: MemoryBlockMetadata.Scope, access: MemoryAccessContext
    )? {
        guard let note else { return nil }
        let space = spaceID.uuidString.lowercased()
        let project = chat?.folder.map { (slug: ($0 as NSString).lastPathComponent.lowercased(), path: $0) }
        let digest = SHA256.hash(data: Data([space, project?.path ?? "", note].joined(separator: "\n").utf8))
        return (
            "setup-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined(), note,
            project.map { .project(slug: $0.slug, path: $0.path) } ?? .space(id: space),
            MemoryAccessContext(
                spaceID: space, isPrivateSpace: false, projectSlug: project?.slug, projectPath: project?.path)
        )
    }

    // MARK: - Actions - Addresses

    /// `raw` as an address a tab can keep: a web page's, or that of a file that is there.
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

    /// What two spellings of one address share.
    static func key(_ address: String) -> String {
        guard var parts = URLComponents(string: address) else { return address }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        // Read and written back decoded, so an escaped letter is the letter.
        parts.path = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        return parts.string ?? address
    }
}

/// What a setup still has to do in its Space. It is both what the person is asked and all that is done, so a setup asked
/// for again, which has nothing left to do, asks nothing and changes nothing.
public struct SpaceSetupChanges: Sendable, Equatable {
    /// A page and the tab that shows it.
    public struct Placed: Sendable, Equatable {
        public let id: UUID
        public let page: SpaceSetup.Page
    }

    // MARK: - Variables

    /// The Space, or nil to make one.
    public let spaceID: UUID?
    public let spaceName: String
    public let newName: String?
    public let symbol: String?
    public let color: String?
    public let added: [SpaceSetup.Page]
    public let moved: [Placed]
    public let kept: [Placed]
    /// The chat to start, or nil when there is one, `chatID`, or none was asked for.
    public let chat: SpaceSetup.Chat?
    public let chatID: UUID?
    public let note: String?
    /// The note memory has already.
    let noteID: String?
    /// The instructions to set, blank to clear them.
    public let instructions: String?
    public let folder: SpaceFolder?
    /// The Space a new one shares its sign-ins, history and lock with.
    public let partner: AgentSpaceSummary?

    public var isEmpty: Bool {
        isOnlyLook && newName == nil && symbol == nil && color == nil
    }

    /// Whether it only names or dresses a Space that is there, which Undo puts back.
    var isOnlyLook: Bool {
        spaceID != nil && added.isEmpty && moved.isEmpty && chat == nil && note == nil && instructions == nil
            && folder == nil
    }

    /// Every change, one a line. The instructions themselves go with the question, whole.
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
        if let folder {
            let note = folder.note.map { " and keep \(Self.shown($0)) current" } ?? ""
            lines.append("• Have new chats work in \(Self.shown(path: folder.path))\(note)")
        }
        if let instructions {
            lines.append(
                instructions.isEmpty
                    ? "• Clear the instructions its chats follow" : "• Have every chat in it follow these instructions:"
            )
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Initializers

    /// What `setup` changes in `space`, or makes when there is none. `noteID` is its note's when memory has it.
    init(
        _ setup: SpaceSetup, in space: AgentSpaceContents?, noteID: String? = nil, partner: AgentSpaceSummary? = nil
    ) {
        self.partner = space == nil && setup.sharesSignIns != false ? partner : nil
        func new(_ wanted: String?, from current: String?) -> String? { wanted == current ? nil : wanted }
        spaceID = space?.id
        spaceName = space?.name ?? setup.name ?? setup.space
        newName = space.flatMap { new(setup.name, from: $0.name) }
        symbol = new(setup.symbol, from: space?.symbol)
        color = new(setup.color, from: space?.color)

        var added: [SpaceSetup.Page] = []
        var moved: [Placed] = []
        var kept: [Placed] = []
        for page in setup.pages ?? [] {
            let key = SpaceSetup.key(page.url)
            let same = space?.pages.filter { $0.addresses.contains { SpaceSetup.key($0) == key } } ?? []
            // A tab where the page belongs already is it, before any other tab that shows the page.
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

        if let path = setup.projectFolder ?? (setup.tracker == nil ? nil : space?.folder?.path) {
            let current = space?.folder?.path == path ? space?.folder : nil
            let wanted = SpaceFolder(path: path, note: setup.tracker ?? current?.note)
            folder = wanted == current ? nil : wanted
        } else {
            folder = nil
        }
        instructions = new(setup.instructions, from: space?.instructions ?? "")

        // A chat that names no folder works in the Space's.
        var wantedChat = setup.chat
        wantedChat?.folder = setup.chat?.folder ?? folder?.path ?? space?.folder?.path
        chatID = wantedChat.flatMap { chat in
            space?.chats.first {
                $0.folder == chat.folder && (chat.message.map($0.messages.contains) ?? true)
            }?.id
        }
        chat = chatID == nil ? wantedChat : nil
        note = noteID == nil ? setup.note : nil
        self.noteID = noteID
    }

    // MARK: - Actions - Words

    /// `url` as an address field shows it, or the path of a file.
    private static func shown(page url: String) -> String {
        if let file = URL(string: url), file.isFileURL { return shown(path: file.path) }
        guard url.hasPrefix("https://") else { return shown(url) }
        let rest = url.dropFirst("https://".count)
        let address = rest.hasPrefix("www.") ? rest.dropFirst(4) : rest
        return shown(String(address.hasSuffix("/") ? address.dropLast() : address))
    }

    private static func shown(path: String) -> String { shown((path as NSString).abbreviatingWithTildeInPath) }

    /// `text` on one line, without the characters that would let it pass for another line or read backwards.
    private static func shown(_ text: String) -> String {
        String(
            String.UnicodeScalarView(
                text.unicodeScalars.map {
                    CharacterSet.controlCharacters.union(.newlines).contains($0) ? " " : $0
                }))
    }
}

/// What a setup did, which an agent checks its work by.
public struct SpaceSetupReport: Sendable, Encodable {
    public struct Page: Sendable, Encodable {
        public let url: String
        public let tabID: UUID?
        public let place: SpaceSetup.Place
        public let folder: String?
        /// `added`, `moved`, `unchanged`, or why it couldn't be.
        public let status: String

        public init(_ page: SpaceSetup.Page, tabID: UUID?, status: String) {
            url = page.url
            self.tabID = tabID
            place = page.place
            folder = page.folder
            self.status = status
        }
    }

    public struct Item: Sendable, Encodable {
        public let id: String
        public let status: String

        public init(id: String, status: String) {
            self.id = id
            self.status = status
        }
    }

    public private(set) var changed = false
    public private(set) var space: Item
    public var pages: [Page]
    public var chat: Item?
    public var note: Item?
    /// What the Space holds now.
    public let instructions: String?
    public let projectFolder: String?
    public let tracker: String?
    /// The pages and files it keeps, pinned or saved, when nothing was asked of it but how it stands.
    public let keeps: [String]?

    /// How things stand when `changes` leaves everything as it is.
    init(_ changes: SpaceSetupChanges, of current: AgentSpaceContents? = nil) {
        let folder = changes.folder ?? current?.folder
        instructions = changes.instructions ?? current?.instructions
        projectFolder = folder?.path
        tracker = folder?.note
        keeps =
            changes.isEmpty && changes.kept.isEmpty
            ? current?.pages.filter { $0.place != .open }.compactMap(\.addresses.first).map(SpaceSetup.path(of:)) : nil
        space = Item(id: changes.spaceID?.uuidString ?? "", status: "unchanged")
        pages = changes.kept.map { Page($0.page, tabID: $0.id, status: "unchanged") }
        chat = changes.chatID.map { Item(id: $0.uuidString, status: "unchanged") }
        note = changes.noteID.map { Item(id: $0, status: "unchanged") }
    }

    /// The start of a report on `changes`, made in Space `spaceID`.
    public init(_ changes: SpaceSetupChanges, in spaceID: UUID) {
        self.init(changes)
        changed = true
        let changesSpace =
            changes.newName != nil || changes.symbol != nil || changes.color != nil
            || changes.instructions != nil || changes.folder != nil
        space = Item(
            id: spaceID.uuidString,
            status: changes.spaceID == nil ? "created" : changesSpace ? "changed" : "unchanged")
    }
}
