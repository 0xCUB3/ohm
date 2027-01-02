import Foundation

/// How sending what a message field holds went.
enum AskSubmission {
    /// It went to this chat, which a side question or a fork makes a new one.
    case sent(in: UUID)
    /// It stays in the field, with what to tell the person if they can't see why.
    case refused(String?)
}

/// What a message field starts and sends. A field goes by its chat, or by its Space while the chat isn't saved yet.
extension AskSessionStore {
    // MARK: - Actions - New Chats

    /// The chat that Space `spaceID`'s field would start, which goes by the Space's ID until it is saved.
    func unsavedChat(in spaceID: UUID?, on hostDeviceID: UUID? = nil) -> BrowserAskThread {
        let composer = composers[spaceID]
        return newChat(
            spaceID ?? UUID(), in: spaceID, on: newChatHostID(hostDeviceID, from: composer), from: composer)
    }

    /// The Mac a new chat runs on, nil being this device: `hostDeviceID`, else where the person said, even if that isn't
    /// there now, else this device or for one that runs none itself the first Mac paired.
    func newChatHostID(_ hostDeviceID: UUID?, from composer: AskComposer?) -> UUID? {
        if let hostDeviceID { return hostDeviceID }
        if let folder = composer?.destination.folder { return folder.hostID }
        return switch composer?.heldHost ?? .usual {
        case .usual: runsLocally ? nil : deviceLink.pairedMacs.first?.id
        case .thisDevice: nil
        case .mac(let id): id
        }
    }

    /// Whether `chat` isn't saved yet and was to start on a device that no longer can. It never starts on another one
    /// instead, which the person didn't choose.
    func isWithoutItsDevice(_ chat: BrowserAskThread) -> Bool {
        let hosts = hosts
        return !hosts.isEmpty && !hosts.contains { $0.id == chat.hostDeviceID } && threadMetadata(chat.id) == nil
    }

    /// A chat with nothing said in it, as `composer` has it. What was chosen for another Mac than `hostID` doesn't count.
    func newChat(
        _ id: UUID, in spaceID: UUID?, on hostID: UUID?, workspacePath: String? = nil, from composer: AskComposer?
    ) -> BrowserAskThread {
        var chosen = composer?.destination ?? .init()
        if let folder = chosen.folder, folder.hostID != hostID { chosen = .init() }
        let folder = AskFolder(hostID: hostID, path: workspacePath ?? chosen.folder?.path)
        let (providerID, modelID, effortID) =
            chosen.providerID == nil
            ? defaultSelection(for: folder) : (chosen.providerID, chosen.modelID, chosen.effortID)
        var chat = BrowserAskThread(
            id: id, title: String(localized: "New Chat"), hostDeviceID: hostID, workspacePath: folder.path,
            providerID: providerID, modelID: modelID, effortID: effortID, spaceID: spaceID, awaitsTitle: true)
        if let composer { (chat.omitsPage, chat.takenOut) = (composer.omitsPage, composer.takenOut) }
        return chat
    }

    /// Readies Space `spaceID`'s field for a new chat in `folder`, or wherever Ask would start one. What was written for
    /// another folder is set aside until a new chat starts there again.
    func prepareNew(in spaceID: UUID?, folder: AskFolder?) {
        let current = composers[spaceID] ?? .init()
        if current.destination.folder != folder {
            if !current.isEmpty { composersSetAside[spaceID, default: [:]][current.destination.folder] = current }
            let next = composersSetAside[spaceID]?.removeValue(forKey: folder)
            composers[spaceID] = next
            composerSwaps &+= 1
            // What was set aside stays saved until other words take its place.
            if next != nil { persistDraft(for: spaceID) }
        }
        guard folder != nil || composers[spaceID] != nil else { return }
        composers[spaceID, default: .init()].destination = .init(folder: folder)
    }

    /// Shows a new chat in `folder` with the passage and words of chat `id`'s field, after any words already there.
    func startNew(in folder: AskFolder, from id: UUID) {
        guard let chat = visibleThreadMetadata(id), let composer = composers[id] else { return }
        let spaceID = spaceID(of: chat)
        prepareNew(in: spaceID, folder: folder)
        composers[spaceID]?.page = composer.page
        let words = [draft(for: spaceID), composer.draft].filter { !$0.allSatisfy(\.isWhitespace) }
        setDraft(words.joined(separator: "\n\n"), for: spaceID)
        composers[id]?.page = nil
        setDraft("", for: id)
        showNew(in: spaceID)
    }

    // MARK: - Actions - Sending

    /// The files that go along with composer `id`'s prompt, the pictures of its elements among them.
    func filesToSend(from id: UUID?) -> [BrowserAskAttachment] {
        attachments(for: id) + elements(for: id).compactMap(\.picture)
    }

    /// Why `prompt` can't go from composer `id`, for a caller to ask before it saves a chat only to send it.
    func refusal(of prompt: String, from id: UUID?) -> String? {
        guard AskForkCommand(prompt) != nil, id.flatMap(threadMetadata)?.hasTurns != true else { return nil }
        return AskForkCommand.refusal
    }

    /// Sends all that chat `id`'s field holds with `prompt` as its words, and empties the field: beside the chat after
    /// `/btw`, in a fork of it after `/fork`, or else in the chat. `page` is the one that goes along unless the field has
    /// its own, `tabs` are the attached ones, and `files` take the place of the field's.
    func submitComposer(
        of id: UUID, saying prompt: String, steer: Bool = false, page: BrowserAskPageContext? = nil,
        tabs: [BrowserAskPageContext.Source] = [], files: [BrowserAskAttachment]? = nil, boundTabID: UUID? = nil,
        supportsHandwriting: Bool = false
    ) -> AskSubmission {
        guard let chat = threadMetadata(id), !hasLockedAttachedPage(for: id) else { return .refused(nil) }
        if let refusal = refusal(of: prompt, from: id) { return .refused(refusal) }
        let composer = composers[id] ?? .init()
        let files = files ?? filesToSend(from: id)
        let blank = BrowserAskPageContext(link: nil, title: "")
        var context = composer.page ?? page ?? blank
        let tabs = tabs.filter { $0.id != context.tabID }
        if !tabs.isEmpty { context.sources = context.excerpts + tabs }
        if !composer.quotes.isEmpty { context.quotes = composer.quotes }
        if !composer.elements.isEmpty {
            context.elements = composer.elements.map { element in
                var sent = element
                sent.picture = nil
                return sent
            }
        }
        if let errors = composer.errors { context.errors = errors }
        let sentPage = context == blank ? nil : context

        let submittedID: UUID
        if chat.hasTurns, let question = AskSideQuestion(prompt) {
            guard !question.words.isEmpty,
                let side = startSideChat(question.words, beside: id, page: sentPage, attachments: files)
            else { return .refused(nil) }
            submittedID = side.id
        } else if let fork = AskForkCommand(prompt) {
            guard let forked = forkChat(id, saying: fork.words, page: sentPage, attachments: files) else {
                return .refused(AskForkCommand.refusal)
            }
            submittedID = forked.id
        } else {
            guard
                submit(
                    prompt: prompt, steer: steer, in: id, page: sentPage, attachments: files, boundTabID: boundTabID,
                    supportsHandwriting: supportsHandwriting)
            else { return .refused(nil) }
            submittedID = id
        }
        composers[id] = nil
        persistDraft(for: id)
        return .sent(in: submittedID)
    }
}
