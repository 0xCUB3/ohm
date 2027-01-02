import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import Synchronization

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
        let takeChat: @MainActor (ChatMoveArrival, UUID) async throws -> ChatMoveAnswer
        let dropMove: @MainActor (UUID, UUID) async -> Void
        /// This Mac as others know it.
        let deviceID: @MainActor () async -> UUID
    }

    /// The Mac a chat came from.
    struct Origin {
        let id: UUID
        let name: String
    }

    /// Why a chat can't leave whole, or can't be told apart from a second one.
    private enum Obstacle: Error {
        case chat, steps
        case file(String)
        case record
        case journal

        var reason: String {
            switch self {
            case .chat: String(localized: "What was said in the chat can’t be read right now.")
            case .steps: String(localized: "The details of its steps can’t be read right now.")
            case .file(let name): String(localized: "“\(name)” can’t be read right now.")
            case .record: String(localized: "The move can’t be written down. Check that this Mac has free space.")
            case .journal:
                String(localized: "Ohm’s list of unfinished moves can’t be read, so the chat could end up there twice.")
            }
        }
    }

    /// Every file a chat goes with, and the names of those it shows that are gone from this Mac.
    private struct Baggage: Sendable {
        var files: [String: URL] = [:]
        var gone: [String] = []
    }

    /// A chat another Mac was told to take. Until that Mac says how it went, it may have it.
    struct Attempt: Codable, Sendable {
        let moveID: UUID
        let chat: UUID
        let destination: UUID
        /// What the chat was made of. One that went on since is another.
        let turns: [UUID]
        let folder: MovedFolder?
        /// What the person hears wasn't copied, once it is known that the rest was.
        let leftBehind: [String]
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

    static let attemptsArchive = OhmLocalArchive<[Attempt]>("Ask", "moves.json")
    /// Spread over about a minute, in which a Mac that lost its connection is usually back.
    static let retryDelays: [Duration] = [.seconds(1), .seconds(3), .seconds(8), .seconds(20), .seconds(30)]
    /// The moves whose files are in use, which nothing may write over.
    nonisolated private static let opening = Mutex<Set<UUID>>([])
    nonisolated private static let bundleName = "folder.bundle"
    nonisolated private static let chatName = "chat.json"

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let link: Link
    private let ask: @MainActor () -> AskSessionStore?
    private let archive: OhmLocalArchive<[Attempt]>
    private let retryDelays: [Duration]
    /// Nil until they were read.
    private var attempts: [Attempt]?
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
        attempts: OhmLocalArchive<[Attempt]> = attemptsArchive, retryDelays: [Duration] = retryDelays,
        ask: @escaping @MainActor () -> AskSessionStore?
    ) {
        archive = attempts
        self.retryDelays = retryDelays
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
        guard let ask = ask(), let mac = request.destination, let known = ask.threadMetadata(request.sessionID),
            known.hostDeviceID == nil, !known.isRunning
        else { return .refused(String(localized: "The chat can’t move while its agent works.")) }
        guard let chat = ask.wholeThread(known.id) else { return .refused(Obstacle.chat.reason) }
        let turns = chat.turns.map(\.id)
        guard let attempts = try? recorded() else { return .refused(Obstacle.journal.reason) }
        let earlier = attempts.first { $0.chat == chat.id && $0.destination == mac && $0.turns == turns }
        let id = earlier?.moveID ?? UUID()
        var terms: ChatMoveTerms?
        /// Whether a no is the end of it. One that comes after a lost answer may be from a Mac that has the chat and
        /// can't look, and the move keeps its name until that Mac says more.
        var isSure = earlier == nil
        defer { ChatMoveScratch.leaving.drop(id) }
        Task.detached(priority: .utility) { ChatMoveScratch.leaving.sweep() }
        do {
            let folder = request.bringsFolder ? chat.workspacePath : nil
            let mover = await FolderMover(elsewhere: OhmWorkspaceService().projectsRoot)
            let repository = if let folder { await mover.offer(folder) } else { ChatMoveOffer.Repository?.none }
            terms = try await link.offerChat(.init(moveID: id, spaceID: chat.spaceID, repository: repository), mac)
            if let arrived = terms?.arrived {
                if let moved = earlier?.folder, let left = chat.workspacePath { await mover.keep(moved, in: left) }
                return .moved(
                    sessionID: arrived.sessionID, leftBehind: earlier?.leftBehind ?? [], chat: arrived.chat)
            }
            if let refusal = terms?.refusal { return .refused(refusal) }
            // What is left there of the last try could be longer than what comes now.
            if earlier != nil { await link.dropMove(id, mac) }
            guard let (works, elsewhere) = try? await ask.works(of: chat) else { throw Obstacle.steps }
            var baggage = try await Self.pack(
                chat.withoutDetails(of: elsewhere), works, pictures: ask.picturesDirectory(for: chat.id),
                in: ChatMoveScratch.leaving.folder(for: id))
            if !elsewhere.isEmpty { baggage.gone.append(String(localized: "the details of some steps")) }
            let files = baggage.files
            var sent: [ChatMoveFile] = []
            for isWhole in [false, true] {
                // A Mac that gave terms still has what was said, and only the folder goes again.
                let sendsChat = !isWhole || terms == nil
                let agreed = terms
                let bundle = try ChatMoveScratch.leaving.folder(for: id).appending(path: Self.bundleName)
                try? FileManager.default.removeItem(at: bundle)
                meter.isPacking = folder != nil
                if sendsChat { meter.expect(files.values) }
                async let words = sendsChat ? upload(files, as: id, to: mac, agreed, meter) : []
                var moved: MovedFolder?
                if let folder {
                    moved = try await mover.pack(
                        folder, withWholeHistory: isWhole, for: terms, offered: repository?.tip, id: id, to: bundle)
                }
                if let moved, moved.hasBundle != false { meter.expect([bundle]) }
                meter.isPacking = false
                sent += try await words
                if let moved, moved.hasBundle != false {
                    sent += try await upload([Self.bundleName: bundle], as: id, to: mac, terms, meter)
                }
                guard let now = ask.wholeThread(chat.id) else { throw Obstacle.chat }
                guard now.turns.count == chat.turns.count, !now.isRunning else {
                    drop(id, on: mac, terms)
                    return .refused(String(localized: "The chat went on while it was moving."))
                }
                try Task.checkCancellation()
                departures[chat.id]?.isOpening = true
                meter.open()
                let arrival = ChatMoveArrival(
                    moveID: id, folder: moved, path: request.path, files: terms == nil ? nil : sent)
                // From here on only the other Mac says how it ends.
                try note(
                    .init(
                        moveID: id, chat: chat.id, destination: mac, turns: turns, folder: moved,
                        leftBehind: baggage.gone + (moved?.leftBehind ?? [])))
                guard let (answer, isFirst) = try await open(arrival, on: mac, asksAgain: terms != nil) else {
                    return .refused(
                        String(
                            localized:
                                "The other Mac stopped answering before it said whether it has the chat. Move it again once it’s back."
                        ))
                }
                isSure = isSure && isFirst
                if answer == .needsWholeHistory, !isWhole {
                    departures[chat.id]?.isOpening = false
                    sent.removeAll { $0.name == Self.bundleName }
                    continue
                }
                if answer == .needsWholeHistory { break }
                if case .moved(let session, let leftBehind, let chat) = answer {
                    // Without terms it may have been an earlier try that arrived, with the folder as it was then.
                    if let moved, let folder, terms != nil || earlier == nil { await mover.keep(moved, in: folder) }
                    return .moved(sessionID: session, leftBehind: baggage.gone + leftBehind, chat: chat)
                }
                if isSure {
                    forget(id)
                }
                return answer
            }
            if isSure { forget(id) }
            drop(id, on: mac, terms)
            return .refused(FolderMover.Failure.needsWholeHistory.localizedDescription)
        } catch {
            if isSure { forget(id) }
            drop(id, on: mac, terms)
            return .refused(Self.reason(for: error))
        }
    }

    /// Has the other Mac take the chat, and asks again when its answer is lost, unless it would take the chat twice. Nil
    /// when it never says, and not sure when a yes may have been lost before. It goes on in a cancelled task.
    private func open(
        _ arrival: ChatMoveArrival, on mac: UUID, asksAgain: Bool
    ) async throws -> (answer: ChatMoveAnswer, isSure: Bool)? {
        try await Task { [link, retryDelays] in
            do { return (try await link.takeChat(arrival, mac), true) } catch  where Self.saysNo(error) {
                throw error
            } catch {
            }
            for delay in asksAgain ? retryDelays : [] {
                try? await Task.sleep(for: delay)
                if let answer = try? await link.takeChat(arrival, mac) { return (answer, false) }
            }
            return nil
        }.value
    }

    /// Whether `error` means the other Mac has nothing of what it was asked to take.
    private static func saysNo(_ error: any Error) -> Bool {
        if case OhmDeviceLinkBridge.Failure.unknownDevice = error { return true }
        return OhmDeviceLinkBridge.wasRefused(error)
    }

    /// Writes down that the other Mac may have the chat from now on, for when Ohm quits before it hears. Chats that are
    /// gone from here need no answer.
    private func note(_ attempt: Attempt) throws {
        var attempts = try recorded()
        attempts.removeAll { other in
            other.chat == attempt.chat && other.destination == attempt.destination
                || ask()?.threadMetadata(other.chat) == nil
        }
        attempts.append(attempt)
        do { try archive.commit(attempts) } catch { throw Obstacle.record }
        self.attempts = attempts
    }

    private func forget(_ moveID: UUID) {
        guard var attempts, attempts.contains(where: { $0.moveID == moveID }) else { return }
        attempts.removeAll { $0.moveID == moveID }
        self.attempts = attempts
        archive.write(attempts)
    }

    /// The moves nobody answered for yet. Throws when their file is there and says nothing that can be read, as one of
    /// them may be this very move.
    private func recorded() throws -> [Attempt] {
        if let attempts { return attempts }
        do {
            let read = try archive.load() ?? []
            attempts = read
            return read
        } catch { throw Obstacle.journal }
    }

    private static func reason(for error: any Error) -> String {
        switch error {
        case is CancellationError: String(localized: "The move was canceled.")
        case let failure as FolderMover.Failure: failure.localizedDescription
        case let obstacle as Obstacle: obstacle.reason
        // Files were all there when they were packed, so one went away or broke since.
        case is CocoaError: String(localized: "A file of the chat can’t be read right now.")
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

    private func upload(
        _ files: [String: URL], as id: UUID, to mac: UUID, _ terms: ChatMoveTerms?, _ meter: Meter
    ) async throws -> [ChatMoveFile] {
        let sendPiece = link.sendPiece
        let isParallel = terms != nil
        let upload = ChatMoveUpload(moveID: id, isParallel: isParallel) { try await sendPiece($0, isParallel, mac) }
        return try await upload.send(files) { await meter.add($0) }
    }

    /// Writes the chat to `scratch`, and answers it and every file it shows by the name each goes as. Throws for a file
    /// that is there and can't be read, since the chat is deleted here once it moved.
    @concurrent
    private static func pack(
        _ chat: BrowserAskThread, _ works: [UUID: AgentStepWork], pictures: URL, in scratch: URL
    ) async throws -> Baggage {
        var baggage = Baggage()
        let kept: [URL]
        do {
            kept = try FileManager.default.contentsOfDirectory(
                at: pictures, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile { kept = [] }
        for file in kept where try isThere(file) { baggage.files[file.lastPathComponent] = file }
        var parcel = Parcel(chat: chat, pictures: pictures.path, files: [:], works: works)
        // One without a path was never on this Mac.
        for attachment in chat.turns.flatMap(\.attachments) where !attachment.path.isEmpty {
            let file = URL(filePath: attachment.path)
            guard try isThere(file) else {
                if !baggage.gone.contains(attachment.filename) { baggage.gone.append(attachment.filename) }
                continue
            }
            let name = "\(attachment.id.uuidString) \(attachment.filename)"
            baggage.files[name] = file
            parcel.files[name] = attachment.path
        }
        let written = scratch.appending(path: chatName)
        try JSONEncoder().encode(parcel).write(to: written)
        baggage.files[chatName] = written
        return baggage
    }

    /// Whether `file` can go along. Not when it was deleted, as pasted pictures are after a while, which costs the chat
    /// nothing it still has. One that is there and can't be read throws, and so does one on a disk that isn't connected.
    private nonisolated static func isThere(_ file: URL) throws -> Bool {
        let opened = Darwin.open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard opened >= 0 else {
            let isMissing = errno == ENOENT || errno == ENOTDIR
            let volume = file.pathComponents.prefix(3)
            let isAway =
                volume.count == 3 && volume[1] == "Volumes"
                && !FileManager.default.fileExists(atPath: "/Volumes/" + volume[2])
            guard isMissing, !isAway else { throw Obstacle.file(file.lastPathComponent) }
            return false
        }
        defer { Darwin.close(opened) }
        var info = stat()
        guard fstat(opened, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw Obstacle.file(file.lastPathComponent)
        }
        return true
    }

    // MARK: - Actions - Taking

    /// What this Mac has of a chat that is about to come, or why it can't.
    func weigh(_ offer: ChatMoveOffer) async -> ChatMoveTerms {
        Task.detached(priority: .utility) { ChatMoveScratch.arriving.sweep() }
        if arrivals[offer.moveID] != nil {
            return ChatMoveTerms(refusal: String(localized: "The chat is still opening there."))
        }
        if let (session, chat) = arrived(as: offer.moveID) {
            guard let chat else { return ChatMoveTerms(refusal: Self.unreadable) }
            return ChatMoveTerms(arrived: .init(sessionID: session, chat: chat))
        }
        if let refusal = refusal(of: offer.spaceID) { return ChatMoveTerms(refusal: refusal) }
        guard let repository = offer.repository else { return ChatMoveTerms() }
        let workspaces = OhmWorkspaceService()
        let mover = await FolderMover(elsewhere: workspaces.projectsRoot)
        let terms = await mover.terms(for: repository, checkouts: knownCheckouts)
        guard !terms.hasRepository, repository.remote != nil else {
            found[offer.moveID] = []
            return terms
        }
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
    nonisolated static func take(_ piece: ChatMovePiece) -> Bool {
        opening.withLock { !$0.contains(piece.moveID) } && ChatMoveScratch.arriving.take(piece)
    }

    /// Lets go of what came of a chat that won't. One that is being taken stays.
    func drop(_ id: UUID) {
        guard arrivals[id] == nil else { return }
        found[id] = nil
        ChatMoveScratch.arriving.drop(id)
    }

    /// Makes the chat that came one of this Mac's, once however often it is asked to. It runs to its end even if the
    /// connection goes away.
    func take(_ arrival: ChatMoveArrival, from origin: Origin?) async -> ChatMoveAnswer {
        let id = arrival.moveID
        if let underway = arrivals[id] { return await underway.value }
        // The chat itself tells that it came, so one that was deleted here since never costs the other Mac its own.
        if let (session, chat) = arrived(as: id) {
            drop(id)
            guard let chat else { return .refused(Self.unreadable) }
            return .moved(sessionID: session, leftBehind: arrival.folder?.leftBehind ?? [], chat: chat)
        }
        Self.opening.withLock { _ = $0.insert(id) }
        let task = Task { await self.receive(arrival, from: origin) }
        arrivals[id] = task
        let answer = await task.value
        arrivals[id] = nil
        Self.opening.withLock { _ = $0.remove(id) }
        return answer
    }

    /// The chat that move `id` brought before, while this Mac still has it. It has no `chat` while its file can't be
    /// read, when the other Mac does well to keep its own and nothing else may take its place here.
    private func arrived(as id: UUID) -> (session: UUID, chat: MovedChat?)? {
        guard let ask = ask(), let session = ask.movedChat(by: id) else { return nil }
        let chat = ask.wholeThread(session)
        return (session, chat.map { MovedChat(path: $0.workspacePath, turnIDs: $0.turns.map(\.id)) })
    }

    private static var unreadable: String {
        String(localized: "The chat is there already, but what was said in it can’t be read right now.")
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
        let mover = await FolderMover(elsewhere: workspaces.projectsRoot)
        var path = arrival.path
        if let moved = arrival.folder {
            do {
                let bundle = folder.appending(path: Self.bundleName)
                path = try await unpack(moved, id: id, from: bundle, with: mover, workspaces)
            } catch FolderMover.Failure.needsWholeHistory {
                // Only the bundle comes again from a Mac that says what it sent.
                keepsFiles = arrival.files != nil
                scratch.drop(Self.bundleName, of: id)
                return .needsWholeHistory
            } catch {
                return .refused(error.localizedDescription)
            }
        }
        /// Leaves nothing here of a chat that stays where it was.
        func undo() async {
            if let moved = arrival.folder { await mover.undo(moved) }
        }
        if let wanted = path {
            guard let approved = await workspaces.approveUserSelectedFolder(wanted) else {
                await undo()
                return .refused(String(localized: "Agents can’t work in that folder."))
            }
            path = approved
        }
        guard let ask = ask() else {
            await undo()
            return .refused(String(localized: "Agents aren’t in use there."))
        }
        let unsaved = String(localized: "The chat couldn’t be saved there. Check that the Mac has free space.")
        let session = UUID()
        let pictures = ask.picturesDirectory(for: session)
        var chat: BrowserAskThread
        do {
            chat = try await Self.settle(parcel, files: arrival.files?.map(\.name), from: folder, to: pictures)
        } catch {
            try? FileManager.default.removeItem(at: pictures)
            await undo()
            return .refused(unsaved)
        }
        let own = await link.deviceID()
        for turn in chat.turns.indices {
            // Here, no device means this Mac. What ran on the one it came from says so from now on.
            let ran = chat.turns[turn].host?.deviceID ?? origin?.id
            chat.turns[turn].host = .init(deviceID: ran == own ? nil : ran)
        }
        chat.movedFrom = .init(
            macName: origin.map { AuthenticatedPeer.displayName($0.name) } ?? "", folder: parcel.chat.workspacePath,
            bringsFolder: arrival.folder != nil, moveID: id)
        guard await ask.receive(chat, as: session, in: path, works: parcel.works ?? [:]) else {
            try? FileManager.default.removeItem(at: pictures)
            await undo()
            return .refused(unsaved)
        }
        return .moved(
            sessionID: session, leftBehind: arrival.folder?.leftBehind ?? [],
            chat: .init(path: path, turnIDs: ask.thread(session)?.turns.map(\.id) ?? []))
    }

    private func unpack(
        _ folder: MovedFolder, id: UUID, from bundle: URL, with mover: FolderMover, _ workspaces: OhmWorkspaceService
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
            return try await mover.unpack(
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

    /// The chat with its files in this Mac's keeping, and what names them naming them here. Throws when any file isn't.
    @concurrent
    private static func settle(
        _ parcel: Parcel, files: [String]?, from scratch: URL, to pictures: URL
    ) async throws -> BrowserAskThread {
        let manager = FileManager.default
        let names = try (files ?? manager.contentsOfDirectory(atPath: scratch.path)).filter {
            $0 != chatName && $0 != bundleName
        }
        if !names.isEmpty { try manager.createDirectory(at: pictures, withIntermediateDirectories: true) }
        for name in names {
            try manager.moveItem(at: scratch.appending(path: name), to: pictures.appending(path: name))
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
}

extension OhmChatMover.Attempt {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        moveID = try values.decode(UUID.self, forKey: .moveID)
        chat = try values.decode(UUID.self, forKey: .chat)
        destination = try values.decode(UUID.self, forKey: .destination)
        turns = try values.decode([UUID].self, forKey: .turns)
        folder = try values.decodeIfPresent(MovedFolder.self, forKey: .folder)
        // Earlier lists don't have it.
        leftBehind = try values.decodeIfPresent([String].self, forKey: .leftBehind) ?? []
    }
}

extension BrowserAskThread {
    /// The chat without the names of step details that aren't there to be opened.
    fileprivate func withoutDetails(of steps: Set<UUID>) -> BrowserAskThread {
        guard !steps.isEmpty else { return self }
        var chat = self
        for turn in chat.turns.indices {
            for step in chat.turns[turn].steps.indices
            where chat.turns[turn].steps[step].workID.map(steps.contains) == true {
                chat.turns[turn].steps[step].workID = nil
            }
        }
        return chat
    }
}
