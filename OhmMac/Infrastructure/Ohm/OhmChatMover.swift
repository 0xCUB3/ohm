import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink

/// Moves this Mac's chats to other Macs, and takes theirs: what was said, the files it shows, and the work in its
/// folder. The Mac a chat leaves sends all of it, and lets go of the chat once the other one has it.
@MainActor
final class OhmChatMover {
    // MARK: - Types

    /// A chat on its way, with where each file that came along was.
    private struct Parcel: Codable, Sendable {
        var chat: BrowserAskThread
        var pictures: String
        var files: [String: String]
        /// What its steps did, which is kept apart from the chat. Nil from a Mac that leaves it out.
        var works: [UUID: AgentStepWork]?
    }

    /// How a chat reaches another Mac.
    struct Link {
        /// What the Mac has of the chat already. Nil from one that only takes files whole, in order and every time.
        let offerChat: @MainActor (ChatMoveOffer, UUID) async throws -> ChatMoveTerms?
        /// Sends a part of a file, as plain bytes to a Mac that gave terms.
        let sendPiece: @MainActor (_ piece: ChatMovePiece, _ asBytes: Bool, UUID) async throws -> Void
        /// Asks again after a lost connection where the Mac takes each chat once.
        let takeChat: @MainActor (_ arrival: ChatMoveArrival, _ isAskedAgain: Bool, UUID) async throws -> ChatMoveAnswer
        let dropMove: @MainActor (UUID, UUID) async -> Void
        /// This Mac as others know it.
        let deviceID: @MainActor () async -> UUID
    }

    /// The Mac a chat came from.
    struct Origin {
        let id: UUID
        let name: String
    }

    /// A chat on its way out, and how much of it arrived.
    @MainActor
    private final class Departure {
        let task: Task<ChatMoveAnswer, Never>
        var isOpening = false

        init(_ task: Task<ChatMoveAnswer, Never>) { self.task = task }
    }

    @MainActor
    private final class Meter {
        private let tell: @MainActor (ChatMoveProgress) -> Void
        private var (total, sent) = (0, 0)
        private var told: ChatMoveProgress?
        var isPacking = true { didSet { update() } }

        init(_ tell: @escaping @MainActor (ChatMoveProgress) -> Void) {
            self.tell = tell
            update()
        }

        func expect(_ files: some Sequence<URL>) {
            total += files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        }

        func add(_ count: Int) {
            sent += count
            update()
        }

        func open() { say(.opening) }

        private func update() {
            guard !isPacking else { return say(.packing) }
            say(
                .init(
                    .sending, fraction: total > 0 ? (min(1, Double(sent) / Double(total)) * 100).rounded() / 100 : nil))
        }

        private func say(_ progress: ChatMoveProgress) {
            guard progress != told else { return }
            told = progress
            tell(progress)
        }
    }

    // MARK: - Static Variables

    nonisolated private static let bundleName = "folder.bundle"
    nonisolated private static let chatName = "chat.json"

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let link: Link
    private let ask: @MainActor () -> AskSessionStore?
    private var departures: [UUID: Departure] = [:]
    /// Chats that left, for a device that lost the answer and asks again.
    private var departed: [UUID: ChatMoveAnswer] = [:]
    private var arrivals: [UUID: Task<ChatMoveAnswer, Never>] = [:]
    /// The checkouts found for each chat that is about to come, besides those its other chats work in.
    private var found: [UUID: [String]] = [:]
    /// One folder is unpacked at a time, as two chats may have worked in the same one.
    private var unpacking: Task<Void, Never>?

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

    /// How the move of chat `id` ended or will end, when it was asked for before.
    func answer(of id: UUID) async -> ChatMoveAnswer? {
        if let answer = departed[id] { return answer }
        return await departures[id]?.task.value
    }

    /// Sends the chat to its new Mac, whatever becomes of the task that asks. The caller lets go of it here.
    func send(
        _ request: ChatMoveRequest, onProgress: @escaping @MainActor (ChatMoveProgress) -> Void = { _ in }
    ) async -> ChatMoveAnswer {
        let id = request.sessionID
        if let answer = await answer(of: id) { return answer }
        let departure = Departure(Task { await self.depart(request, Meter(onProgress)) })
        departures[id] = departure
        let answer = await departure.task.value
        departures[id] = nil
        if case .moved = answer { departed[id] = answer }
        return answer
    }

    /// Ends the move of chat `id`, which stays here. False once the other Mac takes the chat.
    func stop(_ id: UUID) -> Bool {
        guard let departure = departures[id], !departure.isOpening else { return false }
        departure.task.cancel()
        return true
    }

    private func depart(_ request: ChatMoveRequest, _ meter: Meter) async -> ChatMoveAnswer {
        guard let ask = ask(), let mac = request.destination, let chat = ask.thread(request.sessionID),
            chat.hostDeviceID == nil, !chat.isRunning
        else { return .refused(String(localized: "The chat can’t move while its agent works.")) }
        var id = UUID()
        var terms: ChatMoveTerms?
        defer { ChatMoveScratch.leaving.drop(id) }
        Task.detached(priority: .utility) { ChatMoveScratch.leaving.sweep() }
        do {
            let folder = request.bringsFolder ? chat.workspacePath : nil
            let mover = await FolderMover(elsewhere: OhmWorkspaceService().projectsRoot)
            let repository = if let folder { await mover.offer(folder) } else { ChatMoveOffer.Repository?.none }
            terms = try await link.offerChat(.init(moveID: id, spaceID: chat.spaceID, repository: repository), mac)
            if let refusal = terms?.refusal { return .refused(refusal) }
            let works = terms == nil ? nil : await ask.works(of: chat)
            var sent: [ChatMoveFile] = []
            for isWhole in [false, true] {
                // A Mac that gave terms still has what was said, and only the folder goes again.
                let sendsChat = !isWhole || terms == nil
                if isWhole, terms == nil {
                    ChatMoveScratch.leaving.drop(id)
                    id = UUID()
                }
                let (moveID, agreed) = (id, terms)
                let bundle = try ChatMoveScratch.leaving.folder(for: id).appending(path: Self.bundleName)
                try? FileManager.default.removeItem(at: bundle)
                meter.isPacking = folder != nil
                async let words = sendsChat ? send(chat, works, as: moveID, to: mac, agreed, meter) : []
                var moved: MovedFolder?
                if let folder {
                    moved = try await mover.pack(folder, withWholeHistory: isWhole, for: terms, id: id, to: bundle)
                }
                if let moved, moved.hasBundle != false { meter.expect([bundle]) }
                meter.isPacking = false
                sent += try await words
                if let moved, moved.hasBundle != false {
                    sent += try await upload([Self.bundleName: bundle], as: id, to: mac, terms, meter)
                }
                guard let now = ask.thread(chat.id), now.turns.count == chat.turns.count, !now.isRunning else {
                    drop(id, on: mac, terms)
                    return .refused(String(localized: "The chat went on while it was moving."))
                }
                try Task.checkCancellation()
                departures[chat.id]?.isOpening = true
                meter.open()
                let arrival = ChatMoveArrival(
                    moveID: id, folder: moved, path: request.path, files: terms == nil ? nil : sent)
                // From here on only the other Mac says how it ends.
                let isAskedAgain = terms != nil
                let answer = try await Task { [link] in try await link.takeChat(arrival, isAskedAgain, mac) }.value
                if answer == .needsWholeHistory, !isWhole {
                    departures[chat.id]?.isOpening = false
                    sent.removeAll { $0.name == Self.bundleName }
                    continue
                }
                if case .moved = answer, let moved, let folder { await mover.keep(moved, in: folder) }
                if answer == .needsWholeHistory { break }
                return answer
            }
            drop(id, on: mac, terms)
            return .refused(FolderMover.Failure.needsWholeHistory.localizedDescription)
        } catch {
            drop(id, on: mac, terms)
            return .refused(Self.reason(for: error))
        }
    }

    private static func reason(for error: any Error) -> String {
        switch error {
        case is CancellationError: String(localized: "The move was canceled.")
        case let failure as FolderMover.Failure: failure.localizedDescription
        case _ where OhmDeviceLinkBridge.wasRefused(error): String(localized: "Update Ohm on the other Mac first.")
        case OhmDeviceLinkBridge.Failure.unknownDevice:
            String(localized: "The two Macs aren’t linked with each other.")
        default: String(localized: "The other Mac couldn’t be reached.")
        }
    }

    /// Has the other Mac forget what it was sent, even after the move was cancelled, without waiting for it to.
    private func drop(_ id: UUID, on mac: UUID, _ terms: ChatMoveTerms?) {
        guard terms != nil else { return }
        Task { [link] in await link.dropMove(id, mac) }
    }

    /// Sends what was said and every file it shows.
    private func send(
        _ chat: BrowserAskThread, _ works: [UUID: AgentStepWork]?, as id: UUID, to mac: UUID, _ terms: ChatMoveTerms?,
        _ meter: Meter
    ) async throws -> [ChatMoveFile] {
        let scratch = try ChatMoveScratch.leaving.folder(for: id)
        let files = try await Self.parcel(chat, works, pictures: Self.pictures(of: chat.id), in: scratch)
        meter.expect(files.values)
        return try await upload(files, as: id, to: mac, terms, meter)
    }

    private func upload(
        _ files: [String: URL], as id: UUID, to mac: UUID, _ terms: ChatMoveTerms?, _ meter: Meter
    ) async throws -> [ChatMoveFile] {
        let sendPiece = link.sendPiece
        let isParallel = terms != nil
        let upload = ChatMoveUpload(moveID: id, isParallel: isParallel) { try await sendPiece($0, isParallel, mac) }
        return try await upload.send(files) { await meter.add($0) }
    }

    /// Writes the chat to `scratch`, and answers it and every file it shows by the name each goes as.
    @concurrent
    private static func parcel(
        _ chat: BrowserAskThread, _ works: [UUID: AgentStepWork]?, pictures: URL, in scratch: URL
    ) async throws -> [String: URL] {
        var files: [String: URL] = [:]
        for file in (try? FileManager.default.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil)) ?? []
        {
            files[file.lastPathComponent] = file
        }
        var parcel = Parcel(chat: chat, pictures: pictures.path, files: [:], works: works)
        for attachment in chat.turns.flatMap(\.attachments)
        where FileManager.default.fileExists(atPath: attachment.path) {
            let name = "\(attachment.id.uuidString) \(attachment.filename)"
            files[name] = URL(filePath: attachment.path)
            parcel.files[name] = attachment.path
        }
        let written = scratch.appending(path: chatName)
        try JSONEncoder().encode(parcel).write(to: written)
        files[chatName] = written
        return files
    }

    // MARK: - Actions - Taking

    /// What this Mac has of a chat that is about to come, or why it can't.
    func weigh(_ offer: ChatMoveOffer) async -> ChatMoveTerms {
        Task.detached(priority: .utility) { ChatMoveScratch.arriving.sweep() }
        if let refusal = refusal(of: offer.spaceID) { return ChatMoveTerms(refusal: refusal) }
        guard let repository = offer.repository else { return ChatMoveTerms() }
        let workspaces = OhmWorkspaceService()
        let mover = await FolderMover(elsewhere: workspaces.projectsRoot)
        found[offer.moveID] = []
        let terms = await mover.terms(for: repository, checkouts: knownCheckouts)
        guard !terms.hasRepository, repository.remote != nil else { return terms }
        // Looking through the home folder takes long, and may have the person asked for access.
        let checkouts = await workspaces.checkouts(of: repository.remote)
        found[offer.moveID] = checkouts
        return await mover.terms(for: repository, checkouts: checkouts)
    }

    /// The folders this Mac's own chats work in.
    private var knownCheckouts: [String] {
        Set((ask()?.threads ?? []).filter { $0.hostDeviceID == nil }.compactMap(\.workspacePath)).sorted()
    }

    private func refusal(of spaceID: UUID?) -> String? {
        guard ask() != nil else { return String(localized: "Agents aren’t in use there.") }
        guard let spaceID, application.browser.core.state.space(spaceID) != nil,
            !OhmMacDeviceLinkHost.isShareableSpace(
                spaceID, in: application.browser.core, spaceAccess: application.spaceAccess)
        else { return nil }
        return String(localized: "Unlock the chat’s Space on the other Mac first.")
    }

    /// Keeps a part of a file until its chat arrives. A part that comes again changes nothing.
    nonisolated static func take(_ piece: ChatMovePiece) -> Bool { ChatMoveScratch.arriving.take(piece) }

    /// Lets go of what came of a chat that won't. One that is being taken stays.
    func drop(_ id: UUID) {
        guard arrivals[id] == nil else { return }
        found[id] = nil
        ChatMoveScratch.arriving.drop(id)
    }

    /// Makes the chat that came one of this Mac's, once however often it is asked to. It runs to its end even if the
    /// connection goes away.
    func take(_ arrival: ChatMoveArrival, from origin: Origin?) async -> ChatMoveAnswer {
        if let underway = arrivals[arrival.moveID] { return await underway.value }
        let task = Task { await self.receive(arrival, from: origin) }
        arrivals[arrival.moveID] = task
        let answer = await task.value
        if case .moved = answer {} else { arrivals[arrival.moveID] = nil }
        return answer
    }

    private func receive(_ arrival: ChatMoveArrival, from origin: Origin?) async -> ChatMoveAnswer {
        let (scratch, id) = (ChatMoveScratch.arriving, arrival.moveID)
        var keepsFiles = false
        defer {
            if !keepsFiles {
                found[id] = nil
                scratch.drop(id)
            }
        }
        guard let folder = try? scratch.folder(for: id), let parcel = await Self.parcel(arrival, in: folder) else {
            return .refused(String(localized: "The chat didn’t arrive whole."))
        }
        if let refusal = refusal(of: parcel.chat.spaceID) { return .refused(refusal) }
        let workspaces = OhmWorkspaceService()
        var path = arrival.path
        if let moved = arrival.folder {
            do {
                path = try await unpack(moved, id: id, from: folder.appending(path: Self.bundleName), workspaces)
            } catch FolderMover.Failure.needsWholeHistory {
                // Only the bundle comes again from a Mac that says what it sent.
                keepsFiles = arrival.files != nil
                scratch.drop(Self.bundleName, of: id)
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
        guard let ask = ask() else { return .refused(String(localized: "Agents aren’t in use there.")) }
        let session = UUID()
        var chat = await Self.settle(
            parcel, files: arrival.files?.map(\.name), from: folder, to: Self.pictures(of: session))
        let own = await link.deviceID()
        for turn in chat.turns.indices {
            // Here, no device means this Mac. What ran on the one it came from says so from now on.
            let ran = chat.turns[turn].host?.deviceID ?? origin?.id
            chat.turns[turn].host = .init(deviceID: ran == own ? nil : ran)
        }
        chat.movedFrom = .init(
            macName: origin.map { AuthenticatedPeer.displayName($0.name) } ?? "", folder: parcel.chat.workspacePath,
            bringsFolder: arrival.folder != nil)
        ask.receive(chat, as: session, in: path, works: parcel.works ?? [:])
        return .moved(
            sessionID: session, leftBehind: arrival.folder?.leftBehind ?? [],
            chat: .init(path: path, turnIDs: ask.thread(session)?.turns.map(\.id) ?? []))
    }

    private func unpack(
        _ folder: MovedFolder, id: UUID, from bundle: URL, _ workspaces: OhmWorkspaceService
    ) async throws -> String {
        let earlier = unpacking
        let task = Task {
            await earlier?.value
            var checkouts = self.knownCheckouts
            if let found = self.found[id] {
                checkouts += found
            } else {
                checkouts += await workspaces.checkouts(of: folder.checkout?.remote)
            }
            return try await FolderMover(elsewhere: workspaces.projectsRoot).unpack(
                folder, id: id, from: bundle, checkouts: checkouts,
                isBusy: { [weak self] top in await self?.ask()?.works(in: top) ?? true })
        }
        unpacking = Task { _ = await task.result }
        return try await task.value
    }

    /// The chat that came as `arrival`, or nil when any of it is missing.
    @concurrent
    private static func parcel(_ arrival: ChatMoveArrival, in folder: URL) async -> Parcel? {
        if let files = arrival.files, !ChatMoveScratch.arriving.isWhole(files, of: arrival.moveID) { return nil }
        return (try? Data(contentsOf: folder.appending(path: chatName))).flatMap {
            try? JSONDecoder().decode(Parcel.self, from: $0)
        }
    }

    /// The chat with its files in this Mac's keeping, and what names them naming them here.
    @concurrent
    private static func settle(
        _ parcel: Parcel, files: [String]?, from scratch: URL, to pictures: URL
    ) async -> BrowserAskThread {
        let manager = FileManager.default
        let names = (files ?? (try? manager.contentsOfDirectory(atPath: scratch.path)) ?? []).filter {
            $0 != chatName && $0 != bundleName
        }
        if !names.isEmpty { try? manager.createDirectory(at: pictures, withIntermediateDirectories: true) }
        for name in names {
            try? manager.moveItem(at: scratch.appending(path: name), to: pictures.appending(path: name))
        }
        let nameByPath = Dictionary(parcel.files.map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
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
                guard let name = nameByPath[path] else { continue }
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

    private static func pictures(of id: UUID) -> URL { OhmLocalArchive<Data>("Ask", "Pictures", id.uuidString).url }
}
