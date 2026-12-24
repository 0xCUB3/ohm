import Foundation
import OhmCore

/// The pictures, videos and sounds that chats running on paired Macs show, kept in the caches folder so they show while
/// their Mac is away too. Each chat has a folder, which goes once the chat does.
actor AskFileCache {
    // MARK: - Types

    /// A chat as its Mac knows it.
    struct Chat: Hashable, Sendable {
        let mac: UUID
        let session: UUID

        fileprivate var name: String { "\(mac.uuidString) \(session.uuidString)" }

        /// Nil for a chat no paired Mac runs.
        init?(_ thread: BrowserAskThread) {
            guard let mac = thread.hostDeviceID, let session = thread.remoteSessionID else { return nil }
            (self.mac, self.session) = (mac, session)
        }
    }

    enum Answer: Sendable {
        case file(URL)
        /// The Mac can't be reached, and nothing is kept.
        case away
        /// The Mac says no: the file is gone, or the chat may not be read any more.
        case refused
    }

    /// Asks the Mac for a piece. Nil when it says no; throws when it can't be reached.
    typealias Fetch = @MainActor @Sendable (ChatFileRequest, UUID) async throws -> ChatFilePiece?

    // MARK: - Variables

    private let folder: URL
    private var busy: Set<URL> = []

    // MARK: - Initializers

    init(folder: URL) {
        self.folder = folder
    }

    // MARK: - Actions

    /// The copy kept of a file, which may be an older version of it.
    func kept(_ path: String, of chat: Chat, pixels: Int?) -> URL? {
        let versions = place(path, of: chat, pixels: pixels)
        let file = versions.newest(isWhole: true)?.appending(path: (path as NSString).lastPathComponent)
        return file?.size == nil ? nil : file
    }

    /// The file as its Mac has it now, or the copy kept of it while the Mac is away. It goes on from where the last try
    /// stopped, and starts over when the file has changed since.
    func file(
        _ path: String, of chat: Chat, pixels: Int?, from fetch: Fetch,
        onProgress: (@Sendable (_ received: Int, _ total: Int) -> Void)? = nil
    ) async -> Answer {
        let place = place(path, of: chat, pixels: pixels)
        while busy.contains(place) {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return .away }
        }
        busy.insert(place)
        defer { busy.remove(place) }
        var request = ChatFileRequest(sessionID: chat.session, path: path, pixels: pixels)
        if let known = place.newest(isWhole: false) ?? place.newest(isWhole: true) {
            request.modified = Int(known.deletingPathExtension().lastPathComponent)
            request.offset = (known.pathExtension == "part" ? known : kept(path, of: chat, pixels: pixels))?.size ?? 0
        }
        do {
            while true {
                try Task.checkCancellation()
                guard let piece = try await fetch(request, chat.mac) else {
                    try? FileManager.default.removeItem(at: place)
                    return .refused
                }
                let version = place.appending(path: "\(piece.modified)")
                let whole = version.appending(path: (path as NSString).lastPathComponent)
                if whole.size == piece.size {
                    onProgress?(piece.size, piece.size)
                    return .file(whole)
                }
                let part = version.appendingPathExtension("part")
                request.modified = piece.modified
                guard piece.offset == 0 || piece.offset == part.size else {
                    // It goes on from something that isn't here any more.
                    request.offset = 0
                    continue
                }
                try part.write(piece.data, at: piece.offset)
                request.offset = piece.offset + piece.data.count
                onProgress?(min(request.offset, piece.size), piece.size)
                guard request.offset >= piece.size else {
                    if piece.data.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                    continue
                }
                try? FileManager.default.removeItem(at: version)
                try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: part, to: whole)
                for old in place.contents where old.lastPathComponent != version.lastPathComponent {
                    try? FileManager.default.removeItem(at: old)
                }
                return .file(whole)
            }
        } catch {
            return kept(path, of: chat, pixels: pixels).map(Answer.file) ?? .away
        }
    }

    /// Lets go of the files of every chat but `chats`.
    func keep(only chats: Set<Chat>) {
        let names = Set(chats.map(\.name))
        for chat in folder.contents where !names.contains(chat.lastPathComponent) {
            try? FileManager.default.removeItem(at: chat)
        }
    }

    /// Where a file's versions are, each named by when it was made.
    private func place(_ path: String, of chat: Chat, pixels: Int?) -> URL {
        folder.appending(path: chat.name)
            .appending(
                path: BrowserAskPageContext.fingerprint(of: "\(pixels ?? 0) \(path)"), directoryHint: .isDirectory)
    }
}

extension URL {
    fileprivate var contents: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: self, includingPropertiesForKeys: nil)) ?? []
    }

    fileprivate var size: Int? {
        (try? FileManager.default.attributesOfItem(atPath: path(percentEncoded: false))[.size]) as? Int
    }

    /// The last version in this folder that is all there, or that isn't yet.
    fileprivate func newest(isWhole: Bool) -> URL? {
        contents.filter { ($0.pathExtension != "part") == isWhole }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Puts `data` at `offset` of the file here, and nothing after it.
    fileprivate func write(_ data: Data, at offset: Int) throws {
        let path = path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: path) {
            try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: self)
        }
        let handle = try FileHandle(forWritingTo: self)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }
}
