import Foundation
import OhmAgentRuntime
import OhmCore

/// Moves this Mac's chats to other Macs, and takes theirs: what was said, the files it shows, and the work in its
/// folder. The Mac a chat leaves sends all of it, and lets go of the chat once the other one has it.
@MainActor
final class OhmChatMover {
    // MARK: - Types

    /// A chat on its way, with where each file that came along was.
    private struct Parcel: Codable {
        var chat: BrowserAskThread
        var pictures: String
        var files: [String: String]
    }

    /// How a chat reaches another Mac.
    struct Link {
        let sendPiece: @MainActor (ChatMovePiece, UUID) async throws -> Void
        let takeChat: @MainActor (ChatMoveArrival, UUID) async throws -> ChatMoveAnswer
    }

    // MARK: - Static Variables

    private static let bundleName = "folder.bundle"
    private static let chatName = "chat.json"
    private static let pieceSize = 512 * 1024
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let link: Link
    private let ask: @MainActor () -> AskSessionStore?

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, link: Link,
        ask: @escaping @MainActor () -> AskSessionStore?
    ) {
        self.application = application
        self.link = link
        self.ask = ask
    }

    // MARK: - Actions - Sending

    /// Sends the chat to its new Mac. The caller lets go of it here.
    func send(_ request: ChatMoveRequest) async -> ChatMoveAnswer {
        guard let ask = ask(), let mac = request.destination, let chat = ask.thread(request.sessionID),
            chat.hostDeviceID == nil, !chat.isRunning
        else { return .refused(String(localized: "The chat can’t move while its agent works.")) }
        let folder = request.bringsFolder ? chat.workspacePath : nil
        let mover = await FolderMover(elsewhere: OhmWorkspaceService().projectsRoot)
        do {
            for isWhole in [false, true] {
                let id = UUID()
                let scratch = try Self.scratch(for: id)
                defer { try? FileManager.default.removeItem(at: scratch) }
                let bundle = scratch.appending(path: Self.bundleName)
                let moved =
                    if let folder {
                        try await mover.pack(folder, withWholeHistory: isWhole, id: id, to: bundle)
                    } else { MovedFolder?.none }
                var files = try parcel(chat, in: scratch)
                if moved != nil { files[Self.bundleName] = bundle }
                for (name, file) in files { try await send(file, as: name, of: id, to: mac) }
                guard ask.thread(chat.id)?.turns.count == chat.turns.count else {
                    return .refused(String(localized: "The chat went on while it was moving."))
                }
                let arrival = ChatMoveArrival(moveID: id, folder: moved, path: request.path)
                let answer = try await link.takeChat(arrival, mac)
                if answer == .needsWholeHistory, !isWhole { continue }
                if case .moved = answer, let moved, let folder { await mover.keep(moved, in: folder) }
                return answer
            }
            return .refused(FolderMover.Failure.needsWholeHistory.localizedDescription)
        } catch let failure as FolderMover.Failure {
            return .refused(failure.localizedDescription)
        } catch  where OhmDeviceLinkBridge.wasRefused(error) {
            return .refused(String(localized: "Update Ohm on the other Mac first."))
        } catch OhmDeviceLinkBridge.Failure.unknownDevice {
            return .refused(String(localized: "The two Macs aren’t linked with each other."))
        } catch {
            return .refused(String(localized: "The other Mac couldn’t be reached."))
        }
    }

    /// Writes the chat to `scratch`, and answers it and every file it shows by the name each goes as.
    private func parcel(_ chat: BrowserAskThread, in scratch: URL) throws -> [String: URL] {
        let pictures = Self.pictures(of: chat.id)
        var files: [String: URL] = [:]
        for file in (try? FileManager.default.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil)) ?? []
        {
            files[file.lastPathComponent] = file
        }
        var parcel = Parcel(chat: chat, pictures: pictures.path, files: [:])
        for attachment in chat.turns.flatMap(\.attachments)
        where FileManager.default.fileExists(atPath: attachment.path) {
            let name = "\(attachment.id.uuidString) \(attachment.filename)"
            files[name] = URL(filePath: attachment.path)
            parcel.files[name] = attachment.path
        }
        let written = scratch.appending(path: Self.chatName)
        try Self.encoder.encode(parcel).write(to: written)
        files[Self.chatName] = written
        return files
    }

    private func send(_ file: URL, as name: String, of id: UUID, to mac: UUID) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = 0
        repeat {
            let data = try handle.read(upToCount: Self.pieceSize) ?? Data()
            let piece = ChatMovePiece(moveID: id, name: name, offset: offset, data: data)
            try await link.sendPiece(piece, mac)
            offset += data.count
            if data.count < Self.pieceSize { return }
        } while true
    }

    // MARK: - Actions - Taking

    /// Keeps a part of a file until its chat arrives. A part that comes again changes nothing.
    nonisolated static func take(_ piece: ChatMovePiece) -> Bool {
        guard !piece.name.hasPrefix("."), !piece.name.contains("/"), !piece.name.contains("\0"),
            let scratch = try? scratch(for: piece.moveID)
        else { return false }
        let file = scratch.appending(path: piece.name)
        if piece.offset == 0 { try? Data().write(to: file) }
        guard let handle = try? FileHandle(forUpdating: file), let end = try? handle.seekToEnd() else { return false }
        defer { try? handle.close() }
        guard piece.offset >= 0, piece.offset <= end else { return false }
        return (try? handle.seek(toOffset: UInt64(piece.offset))) != nil
            && (try? handle.write(contentsOf: piece.data)) != nil
    }

    /// Makes the chat that came one of this Mac's.
    func take(_ arrival: ChatMoveArrival) async -> ChatMoveAnswer {
        guard let ask = ask(), let scratch = try? Self.scratch(for: arrival.moveID) else {
            return .refused(String(localized: "Agents aren’t in use there."))
        }
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let data = try? Data(contentsOf: scratch.appending(path: Self.chatName)),
            let parcel = try? Self.decoder.decode(Parcel.self, from: data)
        else { return .refused(String(localized: "The chat didn’t arrive whole.")) }
        if let spaceID = parcel.chat.spaceID, application.browser.core.state.space(spaceID) != nil,
            !OhmMacDeviceLinkHost.isShareableSpace(
                spaceID, in: application.browser.core, spaceAccess: application.spaceAccess)
        {
            return .refused(String(localized: "Unlock the chat’s Space on the other Mac first."))
        }
        let workspaces = OhmWorkspaceService()
        var path = arrival.path
        if let folder = arrival.folder {
            do {
                let remote = folder.checkout?.remote
                let known = ask.threads.filter { $0.hostDeviceID == nil }.compactMap(\.workspacePath)
                let checkouts = await workspaces.checkouts(of: remote) + Set(known).sorted()
                path = try await FolderMover(elsewhere: workspaces.projectsRoot).unpack(
                    folder, id: arrival.moveID, from: scratch.appending(path: Self.bundleName), checkouts: checkouts,
                    isBusy: { [weak ask] top in await ask?.works(in: top) ?? true })
            } catch FolderMover.Failure.needsWholeHistory {
                return .needsWholeHistory
            } catch {
                return .refused(error.localizedDescription)
            }
        }
        if let wanted = path {
            guard let approved = await workspaces.approveUserSelectedFolder(wanted) else {
                return .refused(String(localized: "Agents can’t work in that folder."))
            }
            path = approved
        }
        let id = UUID()
        ask.receive(settle(parcel, as: id, from: scratch), as: id, in: path)
        return .moved(sessionID: id, leftBehind: arrival.folder?.leftBehind ?? [])
    }

    /// The chat with its files in this Mac's keeping, and what names them naming them here.
    private func settle(_ parcel: Parcel, as id: UUID, from scratch: URL) -> BrowserAskThread {
        let pictures = Self.pictures(of: id)
        let manager = FileManager.default
        let names = ((try? manager.contentsOfDirectory(atPath: scratch.path)) ?? []).filter {
            $0 != Self.chatName && $0 != Self.bundleName
        }
        if !names.isEmpty { try? manager.createDirectory(at: pictures, withIntermediateDirectories: true) }
        for name in names {
            try? manager.moveItem(at: scratch.appending(path: name), to: pictures.appending(path: name))
        }
        let places = [parcel.pictures, URL(filePath: parcel.pictures).path(percentEncoded: true)]
        let here = [pictures.path, pictures.path(percentEncoded: true)]
        var chat = parcel.chat
        for turn in chat.turns.indices {
            // The chat only claims where these are open. The person attaches them here again.
            chat.turns[turn].attachedPage?.peerTabs = nil
            for (place, new) in zip(places, here) {
                chat.turns[turn].reply = chat.turns[turn].reply.replacing(place, with: new)
            }
            for index in chat.turns[turn].attachments.indices {
                let path = chat.turns[turn].attachments[index].path
                guard let name = parcel.files.first(where: { $0.value == path })?.key else { continue }
                chat.turns[turn].attachments[index].path = pictures.appending(path: name).path
            }
            for index in chat.turns[turn].steps.indices {
                guard let kept = chat.turns[turn].steps[index].keptPicture else { continue }
                for (place, new) in zip(places, here) where kept.hasPrefix(place + "/") {
                    chat.turns[turn].steps[index].keptPicture = new + kept.dropFirst(place.count)
                    break
                }
            }
        }
        return chat
    }

    // MARK: - Actions - Places

    nonisolated private static func scratch(for id: UUID) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Ohm Moves/\(id.uuidString)")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    private static func pictures(of id: UUID) -> URL { OhmLocalArchive<Data>("Ask", "Pictures", id.uuidString).url }
}
