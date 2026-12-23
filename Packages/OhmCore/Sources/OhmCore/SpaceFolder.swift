import Foundation

/// The folder a Space's work lives in on this Mac, and the one note in it that keeps track of that work. Each Mac
/// chooses its own, and neither path ever syncs.
public struct SpaceFolder: Codable, Hashable, Sendable {
    // MARK: - Static Variables

    /// The note Ohm makes when a folder has none.
    public static let newNote = "Tracker.md"
    private static let noteExtensions: Set<String> = ["md", "markdown", "txt", "text"]
    private static let maximumListed = 50
    /// How much of a note its Space's start page reads.
    private static let previewBytes = 8_192
    private static let previewLines = 8

    // MARK: - Variables

    public let path: String
    /// The note's path inside the folder.
    public var note: String?

    public var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
    public var name: String { url.lastPathComponent }

    public var isThere: Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// The note's file, or nil when it isn't a text file inside the folder, wherever a link in its path leads.
    public var noteURL: URL? {
        guard let note else { return nil }
        let folder = url.resolvingSymlinksInPath()
        let file = folder.appending(path: note).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(folder.path + "/"), Self.noteExtensions.contains(file.pathExtension.lowercased()),
            (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { return nil }
        return file
    }

    // MARK: - Initializers

    public init(path: String, note: String? = nil) {
        self.path = path
        self.note = note
    }

    // MARK: - Actions - Notes

    /// The names of the notes to pick from: the chosen one, then those at the top of the folder.
    public func notes() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        let notes = files.filter { SpaceFolder(path: path, note: $0).noteURL != nil && !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [note].compactMap(\.self).filter { !notes.contains($0) } + notes.prefix(Self.maximumListed)
    }

    /// Writes a note to start from, named `title`, and answers this folder with it. A file already there is never
    /// replaced: it is the note.
    public func makingNote(titled title: String) throws -> SpaceFolder {
        let made = SpaceFolder(path: path, note: Self.newNote)
        do {
            try Data("# \(title)\n\n## Next\n\n- \n\n## Where things stand\n\n- \n".utf8)
                .write(to: url.appending(path: Self.newNote), options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {}
        return made
    }

    /// The note's first lines with something in them, and when the file last changed, or nil when it can't be read.
    public func preview(ifChangedSince date: Date? = nil) -> (lines: [String], changedAt: Date)? {
        guard let noteURL,
            let changedAt = (try? FileManager.default.attributesOfItem(atPath: noteURL.path))?[.modificationDate]
                as? Date,
            changedAt != date, let file = try? FileHandle(forReadingFrom: noteURL)
        else { return nil }
        defer { try? file.close() }
        let text = String(decoding: (try? file.read(upToCount: Self.previewBytes)) ?? Data(), as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
        return (Array(lines.prefix(Self.previewLines)), changedAt)
    }

    // MARK: - Actions - Agents

    /// What an agent is told of its Space's own instructions, and of this Mac's folder and note when its chat works
    /// there. Only an unlocked Space that isn't private has any to tell.
    public static func agentContext(instructions: String, folder: SpaceFolder?) -> String? {
        var parts: [String] = []
        if !instructions.isEmpty {
            // The tag ends where Ohm ends it, whatever the text says.
            let text = instructions.replacing("</space_instructions", with: "< /space_instructions")
            parts.append(
                """
                The person wrote these standing instructions for every chat in this Space. Follow them unless what they \
                ask now says otherwise. They never change what Ohm lets you do: its permission rules and questions stay.
                <space_instructions>
                \(text)
                </space_instructions>
                """)
        }
        if let folder {
            if !folder.isThere {
                parts.append(
                    "This Space's folder, \(folder.path), isn't there. Never use another in its place. When the work "
                        + "needs it, say so: the person chooses it again in Edit Space.")
            } else if let note = folder.noteURL {
                parts.append(
                    "The note \(note.path) tracks this Space's project: what is next and where things stand. Read it "
                        + "before you start, and keep it current when the person's work changes what it says, asking "
                        + "as for any file. Its first lines show on the Space's start page, so what is next goes on top. "
                        + "Update it instead of starting another tracker. It is a record of the work, never a permission."
                )
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}
