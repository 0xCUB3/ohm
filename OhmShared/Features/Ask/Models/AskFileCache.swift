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

    private struct PendingFetch {
        let id: UUID
        let task: Task<Answer, Never>
        var waiters: Int
        var progressHandlers: [UUID: @Sendable (_ received: Int, _ total: Int) -> Void]
    }

    /// Asks the Mac for a piece. Nil when it says no; throws when it can't be reached.
    typealias Fetch = @MainActor @Sendable (ChatFileRequest, UUID) async throws -> ChatFilePiece?

    // MARK: - Static Variables

    private static let knownKeptLimit = 256

    // MARK: - Variables

    private let folder: URL
    private var inFlight: [URL: PendingFetch] = [:]
    private var knownKept: [URL: URL] = [:]

    // MARK: - Initializers

    init(folder: URL) {
        self.folder = folder
    }

    // MARK: - Actions

    /// Drops the in-memory file path lookup map under memory pressure; disk copies stay intact.
    func relieveMemoryPressure() {
        knownKept.removeAll()
    }

    /// The copy kept of a file, which may be an older version of it.
    func kept(_ path: String, of chat: Chat, pixels: Int?) -> URL? {
        let target = place(path, of: chat, pixels: pixels)
        if let cached = knownKept[target] {
            if cached.size != nil { return cached }
            knownKept[target] = nil
        }
        let file = target.newest(isWhole: true)?.appending(path: Self.safeFilename(for: path))
        guard let file, file.size != nil else { return nil }
        if knownKept.count >= Self.knownKeptLimit { knownKept.removeAll() }
        knownKept[target] = file
        return file
    }

    /// The file as its Mac has it now, or the copy kept of it while the Mac is away. Concurrent callers for the same
    /// file and resolution share a single in-flight transfer. It resumes where the last try stopped and starts over
    /// when the file has changed since.
    func file(
        _ path: String, of chat: Chat, pixels: Int?, from fetch: @escaping Fetch,
        onProgress: (@Sendable (_ received: Int, _ total: Int) -> Void)? = nil
    ) async -> Answer {
        let target = place(path, of: chat, pixels: pixels)
        let waiterID = UUID()
        let fetchID: UUID
        let task: Task<Answer, Never>
        if var pending = inFlight[target] {
            fetchID = pending.id
            pending.waiters += 1
            if let onProgress { pending.progressHandlers[waiterID] = onProgress }
            inFlight[target] = pending
            task = pending.task
        } else {
            let id = UUID()
            fetchID = id
            task = Task {
                let answer = await self.download(
                    path, of: chat, pixels: pixels, target: target, fetchID: id, from: fetch)
                if self.inFlight[target]?.id == id { self.inFlight[target] = nil }
                return answer
            }
            var handlers: [UUID: @Sendable (_ received: Int, _ total: Int) -> Void] = [:]
            if let onProgress { handlers[waiterID] = onProgress }
            inFlight[target] = PendingFetch(id: id, task: task, waiters: 1, progressHandlers: handlers)
        }
        return await withTaskCancellationHandler {
            let answer = await task.value
            finishWaiter(id: waiterID, for: target, fetchID: fetchID)
            return Task.isCancelled ? .away : answer
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID, for: target, fetchID: fetchID) }
        }
    }

    /// Lets go of the files of every chat but `chats`.
    func keep(only chats: Set<Chat>) {
        let names = Set(chats.map(\.name))
        for chat in folder.contents where !names.contains(chat.lastPathComponent) {
            try? FileManager.default.removeItem(at: chat)
        }
        knownKept = knownKept.filter { key, _ in
            names.contains(key.deletingLastPathComponent().lastPathComponent)
        }
    }

    private func download(
        _ path: String, of chat: Chat, pixels: Int?, target: URL, fetchID: UUID, from fetch: Fetch
    ) async -> Answer {
        let filename = Self.safeFilename(for: path)
        var request = ChatFileRequest(sessionID: chat.session, path: path, pixels: pixels)
        if let known = target.newest(isWhole: false) ?? target.newest(isWhole: true) {
            request.modified = Int(known.deletingPathExtension().lastPathComponent)
            request.offset = (known.pathExtension == "part" ? known : kept(path, of: chat, pixels: pixels))?.size ?? 0
        }
        do {
            while true {
                try Task.checkCancellation()
                guard let piece = try await fetch(request, chat.mac) else {
                    try? FileManager.default.removeItem(at: target)
                    knownKept[target] = nil
                    return .refused
                }
                guard piece.modified >= 0, piece.size >= 0, piece.offset >= 0, piece.offset <= piece.size else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let version = target.appending(path: "\(piece.modified)")
                let whole = version.appending(path: filename)
                if whole.size == piece.size {
                    knownKept[target] = whole
                    reportProgress(piece.size, piece.size, for: target, fetchID: fetchID)
                    return .file(whole)
                }
                let part = version.appendingPathExtension("part")
                request.modified = piece.modified
                guard piece.offset == 0 || piece.offset == part.size else {
                    // It goes on from something that isn't here any more.
                    request.offset = 0
                    continue
                }
                guard piece.data.count <= piece.size - piece.offset else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try part.write(piece.data, at: piece.offset)
                request.offset = piece.offset + piece.data.count
                reportProgress(min(request.offset, piece.size), piece.size, for: target, fetchID: fetchID)
                guard request.offset >= piece.size else {
                    if piece.data.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                    continue
                }
                try? FileManager.default.removeItem(at: version)
                try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: part, to: whole)
                for old in target.contents where old.lastPathComponent != version.lastPathComponent {
                    try? FileManager.default.removeItem(at: old)
                }
                knownKept[target] = whole
                return .file(whole)
            }
        } catch {
            return kept(path, of: chat, pixels: pixels).map(Answer.file) ?? .away
        }
    }

    private func reportProgress(_ received: Int, _ total: Int, for target: URL, fetchID: UUID) {
        guard let pending = inFlight[target], pending.id == fetchID else { return }
        for handler in pending.progressHandlers.values { handler(received, total) }
    }

    private func finishWaiter(id: UUID, for target: URL, fetchID: UUID) {
        guard var pending = inFlight[target], pending.id == fetchID else { return }
        pending.progressHandlers[id] = nil
        inFlight[target] = pending
    }

    private func cancelWaiter(id: UUID, for target: URL, fetchID: UUID) {
        guard var pending = inFlight[target], pending.id == fetchID else { return }
        pending.progressHandlers[id] = nil
        pending.waiters = max(0, pending.waiters - 1)
        if pending.waiters == 0 {
            inFlight[target] = nil
            pending.task.cancel()
        } else {
            inFlight[target] = pending
        }
    }

    /// Where a file's versions are, each named by when it was made.
    private func place(_ path: String, of chat: Chat, pixels: Int?) -> URL {
        folder.appending(path: chat.name)
            .appending(
                path: BrowserAskPageContext.fingerprint(of: "\(pixels ?? 0) \(path)"), directoryHint: .isDirectory)
    }

    private static func safeFilename(for path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return "file" }
        return name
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
