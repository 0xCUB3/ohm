import OhmCore
import OhmDeviceLink
import XCTest

@testable import Ohm

/// Reaches no device.
private struct DeadTransport: LinkTransport {
    let supportedKinds: Set<OhmCore.LinkRouteKind> = []
    func dial(_: OhmCore.LinkRoute) async throws -> any LinkPipe { throw URLError(.cannotConnectToHost) }
}

/// The folder Ask offers for a message, which is always one that chats the person may see already work in.
@MainActor
final class AskFolderSuggestionTests: XCTestCase {
    // MARK: - Variables

    private let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let (space, hidden, mini, studio) = (UUID(), UUID(), UUID(), UUID())
    private let confidential = "Look at /work/confidential/a.swift"
    private let pull = URL(string: "https://github.com/Team/ohm-browser/pull/12/files")

    // MARK: - Actions - Setup

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore(
        macs: [UUID] = [], remote: TestBrowserAskBackend = TestBrowserAskBackend()
    ) -> AskSessionStore {
        let bridge = OhmDeviceLinkBridge(
            archive: .init(url: dir.appending(path: "paired.json")), lanTransport: DeadTransport())
        for id in macs {
            let identity = DeviceIdentity(name: "Mini", kind: .macDesktop)
            bridge.remember(
                LinkedDevice(
                    id: id, name: identity.name, kind: identity.kind, publicKeyFingerprint: identity.fingerprint,
                    publicKeyData: identity.publicKeyData, grantedScope: .approve))
        }
        let store = AskSessionStore(
            local: TestBrowserAskBackend(takesAnswers: true), remote: remote,
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive(url: dir.appending(path: "threads.json")))
        store.isSpaceLocked = { _ in false }
        store.localHostLoadProvider = { DeviceHostLoad(loadRatio: 0.1) }
        for id in macs { tell(.ask, of: id, in: store) }
        return store
    }

    /// Has Mac `mac` say how far agents may go there.
    private func tell(_ dial: TrustDialMode, of mac: UUID, in store: AskSessionStore) {
        store.macModels[mac, default: .init()].snapshot = RemoteProviderSettingsSnapshot()
            .with(AskPermissions(dial: dial, editsFiles: true))
    }

    /// Has a chat work in `path`, later than the ones before it.
    @discardableResult
    private func use(
        _ path: String, of repository: String? = nil, on mac: UUID? = nil, in spaceID: UUID? = nil,
        for store: AskSessionStore
    ) -> UUID {
        let id = UUID()
        let used = Date(timeIntervalSinceReferenceDate: Double(store.threads.count))
        store.threads.append(
            BrowserAskThread(
                id: id, title: path, hostDeviceID: mac, remoteSessionID: mac == nil ? nil : id, workspacePath: path,
                turns: [BrowserAskTurn(id: UUID(), prompt: "Hi", reply: "Hello", state: .done)], updatedAt: used,
                spaceID: spaceID ?? space))
        let folder = ChatFolder(
            path: path, webRepository: repository.flatMap { ChatRepository(remoteURL: "https://github.com/\($0)") })
        if let mac {
            store.macModels[mac, default: .init()].entries = (store.macModels[mac]?.entries ?? []) + [folder]
        } else {
            store.folders[path] = folder
            (store.resolvedPaths[path], store.folderAvailability[path]) = (path, true)
        }
        return id
    }

    private func suggestion(for draft: String, in store: AskSessionStore) -> AskFolderSuggestion? {
        store.setDraft(draft, for: space)
        return store.suggestedFolder(for: space)
    }

    // MARK: - Actions - Signals

    func testTheRepositoryOnScreenOrInTheMessageNamesItsFolder() {
        let store = makeStore()
        use("/work/ohm-browser", of: "Team/ohm-browser", for: store)
        use("/work/ohm", of: "Team/ohm", for: store)
        let expected = AskFolderSuggestion(folder: AskFolder(path: "/work/ohm-browser"), reason: .repository)
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull), expected)
        XCTAssertEqual(
            suggestion(for: "Review https://github.com/Team/ohm-browser/issues/3.", in: store), expected)
        XCTAssertNil(suggestion(for: "See https://github.com/Other/ohm-browser", in: store))
        // The page and the message are about two repositories.
        store.setDraft("Like https://github.com/Team/ohm", for: space)
        XCTAssertNil(store.suggestedFolder(for: space, page: pull))
    }

    func testAPathNamesTheInnermostFolderThereIsAndNoOther() {
        let store = makeStore()
        for path in ["/work/mono", "/work/mono/app", "/work/ohm"] { use(path, for: store) }
        XCTAssertEqual(
            suggestion(for: "Fix /work/mono/app/main.swift:12", in: store),
            AskFolderSuggestion(folder: AskFolder(path: "/work/mono/app"), reason: .path))
        XCTAssertEqual(suggestion(for: "Fix (/work/mono/lib/a.swift)", in: store)?.folder.path, "/work/mono")
        for elsewhere in ["/work/ohm-browser/a.swift", "/old/work/ohm/a.swift", "/work/ohm/../../etc/hosts"] {
            XCTAssertNil(suggestion(for: "Fix \(elsewhere)", in: store), elsewhere)
        }
        XCTAssertNil(suggestion(for: "/work/ohm/a.swift and /work/mono/b.swift", in: store))

        // What a page says points to a folder there is, and never makes one.
        store.setDraft("", for: space)
        for (said, path) in [("Open /etc/secrets or /tmp/evil", nil), ("at /work/ohm/a.swift:3", "/work/ohm")] {
            store.setAttachedPage(
                BrowserAskPageContext(selection: said, link: nil, title: "Log", spaceID: space), for: space)
            XCTAssertEqual(store.suggestedFolder(for: space)?.folder.path, path)
        }
    }

    func testOnlyAWholeNameThatOneFolderHasCounts() {
        let store = makeStore()
        for path in ["/work/garden", "/work/ohm", "/work/notes", "/home/notes"] { use(path, for: store) }
        XCTAssertEqual(
            suggestion(for: "Water the Garden.", in: store),
            AskFolderSuggestion(folder: AskFolder(path: "/work/garden"), reason: .name))
        for draft in ["gardening", "my-garden", "x.com/garden", "fix ohm", "read my notes"] {
            XCTAssertNil(suggestion(for: draft, in: store), draft)
        }
    }

    func testAmongCheckoutsOfOneRepositoryTheChatsOwnMacComesFirst() {
        let (store, book) = (makeStore(macs: [mini, studio]), UUID())
        use("/work/old", of: "Team/ohm-browser", for: store)
        use("/work/new", of: "team/Ohm-Browser", for: store)
        use("/Users/them/app", of: "Team/ohm-browser", on: mini, for: store)
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull)?.folder, AskFolder(path: "/work/new"))
        let there = AskFolder(hostID: mini, path: "/Users/them/app")
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull, on: mini)?.folder, there)

        // For a chat on a Mac with none, the one with the least to do goes first, and then the one used last.
        use("/Users/it/app", of: "Team/ohm-browser", on: studio, for: store)
        let last = AskFolder(hostID: studio, path: "/Users/it/app")
        for (here, its, others, best) in [
            (0.9, 0.1, 0.8, there), (0.9, 0.5, 0.5, last), (0.1, 0.8, 0.9, AskFolder(path: "/work/new")),
        ] {
            store.localHostLoadProvider = { DeviceHostLoad(loadRatio: here) }
            store.macModels[mini]?.hostLoad = DeviceHostLoad(loadRatio: its)
            store.macModels[studio]?.hostLoad = DeviceHostLoad(loadRatio: others)
            XCTAssertEqual(store.suggestedFolder(for: space, page: pull, on: book)?.folder, best)
        }
    }

    // MARK: - Actions - Limits

    func testAFolderThePersonChoseOrTurnedDownStays() {
        let store = makeStore()
        use("/work/ohm-browser", of: "Team/ohm-browser", for: store)
        for chosen in [AskFolder(), AskFolder(path: "/work/ohm")] {
            store.setFolder(chosen, for: space)
            XCTAssertNil(store.suggestedFolder(for: space, page: pull))
        }
        store.composers[space] = nil
        XCTAssertNotNil(store.suggestedFolder(for: space, page: pull))
        let blank = store.startThread(in: space).id
        XCTAssertNotNil(store.suggestedFolder(for: blank, page: pull))
        store.setFolder(AskFolder(), for: blank)
        XCTAssertNil(store.suggestedFolder(for: blank, page: pull))
    }

    func testNoFolderOfAPrivateOrLockedSpaceIsNamed() {
        for isPrivate in [true, false] {
            let store = makeStore(macs: [mini])
            store.isPrivateSpace = { [hidden] in isPrivate && $0 == hidden }
            store.isSpaceLocked = { [hidden] in !isPrivate && $0 == hidden }
            use("/work/ohm-browser", of: "Team/ohm-browser", in: hidden, for: store)
            use("/Users/them/app", of: "Team/ohm-browser", on: mini, in: hidden, for: store)
            XCTAssertNil(store.suggestedFolder(for: space, page: pull))

            use("/work/ohm-browser", of: "Team/ohm-browser", for: store)
            XCTAssertNotNil(store.suggestedFolder(for: space, page: pull))
            XCTAssertNil(store.suggestedFolder(for: hidden, page: pull), "Nor is one named there.")
        }
    }

    /// What happened out of sight changes neither which checkout is offered nor which Mac runs the next chat.
    func testOnlyChatsInSightSayWhereTheNextOneGoes() throws {
        for isPrivate in [true, false] {
            let store = makeStore(macs: [mini, studio])
            store.isPrivateSpace = { [hidden] in isPrivate && $0 == hidden }
            store.isSpaceLocked = { [hidden] in !isPrivate && $0 == hidden }
            use("/one", of: "Team/ohm-browser", for: store)
            use("/two", of: "Team/ohm-browser", for: store)
            for (mac, other) in [(mini, studio), (studio, mini)] {
                use("/there", of: "Team/garden", on: mac, for: store)
                use("/one", of: "Team/ohm-browser", in: hidden, for: store)
                use("/there", of: "Team/garden", on: other, in: hidden, for: store)
                XCTAssertEqual(store.suggestedFolder(for: space, page: pull)?.folder.path, "/two")
                XCTAssertEqual(store.macForNewChat(in: space)?.id, mac)
            }
        }
        let store = makeStore(macs: [mini])
        let archived = use("/there", of: "Team/ohm-browser", on: mini, for: store)
        XCTAssertNotNil(store.suggestedFolder(for: space, page: pull))
        store.threads[try XCTUnwrap(store.threads.firstIndex { $0.id == archived })].isArchived = true
        XCTAssertNil(store.suggestedFolder(for: space, page: pull))
    }

    /// A chat its Mac says nothing more of can still be read, and tells of neither its folder nor its Mac, even after Ohm
    /// opens again. The list read for the folder picker says so as well as any other.
    func testAChatItsMacWithholdsSaysNothingOfWhereTheNextOneGoes() async throws {
        let (store, remote) = makeListing()
        await store.hearFolders()
        XCTAssertNil(suggestion(for: confidential, in: store), "Each Mac has one, and nothing says they are the same.")
        XCTAssertEqual(store.macForNewChat(in: nil)?.id, mini)

        remote.hosted[mini] = [listed(on: mini, in: nil)]
        await store.hearFolders()
        XCTAssertEqual(store.macForNewChat(in: nil)?.id, studio)
        XCTAssertEqual(suggestion(for: confidential, in: store)?.folder.hostID, studio)
        XCTAssertTrue(store.recentFolders(on: [mini]).isEmpty)
        let kept = try XCTUnwrap(store.threads.first { $0.id == mini })
        XCTAssertEqual(kept.title, "Plan")
        XCTAssertTrue(kept.hasTurns)
        XCTAssertTrue(
            try JSONDecoder().decode(BrowserAskThread.self, from: JSONEncoder().encode(kept)).isWithheld)

        // It comes back with the folder it has now, and not the one it had.
        remote.hosted[mini] = [listed(on: mini, in: "/work/new")]
        await store.hearFolders()
        XCTAssertEqual(store.macForNewChat(in: nil)?.id, mini)
        XCTAssertEqual(suggestion(for: confidential, in: store)?.folder.hostID, studio)
        XCTAssertEqual(suggestion(for: "Look at /work/new/a.swift", in: store)?.folder.hostID, mini)
    }

    /// One whose messages never came is a chat of that Mac all the same, and counts for nothing once its list has it no
    /// more, whether or not it was withheld before.
    func testAChatLeftOffTheListCountsForNothingEvenIfItsMessagesNeverCame() async {
        for isWithheldFirst in [false, true] {
            let (store, remote) = makeListing()
            remote.turnsHandler = { _, _ in throw DeviceLinkError.timeout }
            await store.hearFolders()
            XCTAssertEqual(store.threads.map(\.remoteVersion), [nil, nil])
            XCTAssertEqual(store.macForNewChat(in: nil)?.id, mini)
            for chats in isWithheldFirst ? [[listed(on: mini, in: nil)], []] : [[]] {
                remote.hosted[mini] = chats
                await store.hearFolders()
                XCTAssertEqual(store.macForNewChat(in: nil)?.id, studio)
                XCTAssertEqual(suggestion(for: confidential, in: store)?.folder.hostID, studio)
                XCTAssertTrue(store.recentFolders(on: [mini]).isEmpty)
            }
        }
    }

    /// A list that took its time never undoes what a later one said.
    func testALateListOfFoldersNeverBringsBackAWithheldChat() async {
        let (store, remote) = makeListing()
        await store.hearFolders()
        var late: CheckedContinuation<Void, Never>?
        var isLate = true
        remote.chatsHandler = { [mini] mac in
            let list = BrowserAskHostedChats(chats: remote.hosted[mac] ?? [])
            if mac == mini, isLate {
                isLate = false
                await withCheckedContinuation { late = $0 }
            }
            return list
        }
        let folders = Task { await store.hearFolders() }
        while late == nil { await Task.yield() }
        remote.hosted[mini] = [listed(on: mini, in: nil)]
        let sync = Task { await store.syncChats(with: mini) }
        for _ in 0..<20 { await Task.yield() }
        late?.resume()
        _ = await (folders.value, sync.value)
        XCTAssertEqual(store.macForNewChat(in: nil)?.id, studio)
        XCTAssertEqual(suggestion(for: confidential, in: store)?.folder.hostID, studio)
    }

    /// Two Macs with a chat each in a folder of the same path, the mini's used last.
    private func makeListing() -> (AskSessionStore, TestBrowserAskBackend) {
        let remote = TestBrowserAskBackend()
        let store = makeStore(macs: [mini, studio], remote: remote)
        store.threads = []
        store.homeSpaceID = { [space] in $0 ?? space }
        remote.hosted = [
            mini: [listed(on: mini, in: "/work/confidential")], studio: [listed(on: studio, in: "/work/confidential")],
        ]
        return (store, remote)
    }

    /// The one chat of Mac `mac` as it lists it, in no folder while it withholds it.
    private func listed(on mac: UUID, in folder: String?) -> BrowserAskHostedChat {
        BrowserAskHostedChat(
            thread: BrowserAskThread(
                id: mac, title: folder == nil ? "" : "Plan", hostDeviceID: mac, remoteSessionID: mac,
                remoteVersion: "1", workspacePath: folder,
                updatedAt: folder == nil ? .distantPast : Date(timeIntervalSinceReferenceDate: mac == mini ? 2 : 1)),
            isWithheld: folder == nil)
    }

    func testAFolderTakenOffTheListOrOutOfReachIsNotOffered() async {
        let store = makeStore(macs: [mini])
        use("/work/ohm-browser", of: "Team/ohm-browser", for: store)
        store.folders["/work/ohm-browser"]?.settings.isRemoved = true
        XCTAssertNil(store.suggestedFolder(for: space, page: pull))

        use("/Users/them/app", of: "Team/ohm-browser", on: mini, for: store)
        XCTAssertNotNil(store.suggestedFolder(for: space, page: pull))
        _ = try? await store.deviceLink.bridge.call(mini) { try await $0.stopChatSession(UUID()) }
        XCTAssertEqual(store.hosts.last?.isReachable, false)
        XCTAssertNil(store.suggestedFolder(for: space, page: pull))
    }

    // MARK: - Actions - Taking

    /// A passage from another repository starts a chat of its own, and the one under way keeps its folder.
    func testAPassageFromElsewhereMovesToANewChat() {
        let store = makeStore()
        use("/work/ohm-browser", of: "Team/ohm-browser", for: store)
        let chat = use("/work/garden", of: "Team/garden", for: store)
        XCTAssertNil(store.suggestedFolder(for: chat, page: pull), "Only a passage asks about somewhere else.")
        let passage = BrowserAskPageContext(selection: "Crashes", link: nil, title: "Bug", spaceID: space)
        store.setAttachedPage(passage, for: chat)
        store.setDraft("Why?", for: chat)
        XCTAssertNil(store.suggestedFolder(for: chat, page: URL(string: "https://github.com/Team/garden/pull/1")))
        let folder = AskFolder(path: "/work/ohm-browser")
        XCTAssertEqual(store.suggestedFolder(for: chat, page: pull)?.folder, folder)

        store.startNew(in: folder, from: chat)
        XCTAssertEqual(store.attachedPage(for: space), passage)
        XCTAssertEqual(store.draft(for: space), "Why?")
        XCTAssertEqual(store.composers[space]?.destination.folder, folder)
        XCTAssertNil(store.current(in: space))
        XCTAssertNil(store.attachedPage(for: chat))
        XCTAssertEqual(store.draft(for: chat), "")
        XCTAssertEqual(store.thread(chat)?.workspacePath, "/work/garden")
    }

    /// The mark beside an offered folder is what agents could do there, so taking it never comes as a surprise.
    func testAnOfferedFolderTellsWhatItsOwnMacLetsAgentsDo() {
        let store = makeStore(macs: [mini])
        let before = store.trust
        defer { store.trust = before }
        store.trust.dial = .look
        let there = AskFolder(hostID: mini, path: "/Users/them/app")
        use("/Users/them/app", of: "Team/ohm-browser", on: mini, for: store)
        store.macModels[mini]?.snapshot = nil
        XCTAssertNil(store.shownDial(in: there), "This Mac's own setting says nothing of another.")
        XCTAssertNil(store.suggestedFolder(for: space, page: pull))
        XCTAssertEqual(store.foundFolder(for: space, page: pull)?.folder, there, "Its Mac is asked meanwhile.")
        tell(.handsFree, of: mini, in: store)
        XCTAssertEqual(store.shownDial(in: there), .handsFree)
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull)?.folder, there)
        XCTAssertEqual(store.shownDial(in: AskFolder(path: "/work/app")), .look)
        var settings = ChatFolderSettings()
        settings.dial = .ask
        store.macModels[mini]?.entries = [ChatFolder(path: "/Users/them/app", settings: settings)]
        XCTAssertEqual(store.shownDial(in: there), .ask)
    }

    /// A folder picked by another way to it, such as a link, shows the permissions agents have there from the start.
    func testAFolderPickedThroughALinkShowsItsOwnPermissions() throws {
        let store = makeStore()
        let (real, link) = (dir.appending(path: "app").resolvingSymlinksInPath(), dir.appending(path: "link"))
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        store.folders[real.path] = ChatFolder(path: real.path)
        store.folders[real.path]?.settings.dial = .handsFree
        store.setFolder(AskFolder(path: link.path), for: space)
        XCTAssertEqual(store.shownDial(of: store.unsavedChat(in: space)), .handsFree)
    }

    /// One only known by a link waits for the folder it leads to, whose permissions it has.
    func testAFolderKnownByALinkIsOfferedAsTheFolderItLeadsTo() async throws {
        let store = makeStore()
        let before = store.trust
        defer { store.trust = before }
        store.trust.dial = .look
        let (real, link) = (dir.appending(path: "app").resolvingSymlinksInPath(), dir.appending(path: "link"))
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        use(link.path, of: "Team/ohm-browser", for: store)
        let entry = try XCTUnwrap(store.folders.removeValue(forKey: link.path))
        store.folders[real.path] = ChatFolder(path: real.path, webRepository: entry.webRepository)
        store.folders[real.path]?.settings.dial = .handsFree
        (store.resolvedPaths, store.folderAvailability) = ([:], [:])

        store.setDraft("Fix \(link.path)/a.swift in \(real.path)/a.swift", for: space)
        XCTAssertNil(store.suggestedFolder(for: space))
        for _ in 0..<100 where store.suggestedFolder(for: space) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let folder = try XCTUnwrap(store.suggestedFolder(for: space)?.folder)
        XCTAssertEqual(folder.path, real.path)
        XCTAssertEqual(store.shownDial(in: folder), .handsFree)
    }

    func testAChosenModelStaysWhereTheFoldersMacHasIt() {
        let store = makeStore(macs: [mini])
        let models = ["opus", "sonnet"].map { RemoteProviderModel(id: $0, title: $0) }
        store.macModels[mini, default: .init()].snapshot = RemoteProviderSettingsSnapshot(
            providers: [
                RemoteProviderStatus(
                    id: "claude", title: "Claude", symbol: "sparkles", isInstalled: true, isEnabled: true,
                    authStatus: "authenticated", models: models)
            ])
        for (model, kept) in [("sonnet", "sonnet"), ("elsewhere", nil)] {
            store.composers[space] = nil
            store.setModel(providerID: "claude", modelID: model, effortID: nil, for: space)
            store.setFolder(AskFolder(hostID: mini, path: "/Users/them/app"), for: space)
            XCTAssertEqual(store.composers[space]?.destination.modelID, kept)
        }

        // A saved chat nothing was said in goes by the same rule, and by the folder's own model where nobody chose.
        var settings = ChatFolderSettings()
        (settings.providerID, settings.modelID) = ("claude", "opus")
        store.macModels[mini]?.entries = [ChatFolder(path: "/Users/them/app", settings: settings)]
        for savesFirst in [true, false] {
            for (model, kept) in [("sonnet", "sonnet"), ("elsewhere", "opus"), (nil, "opus")] {
                store.composers[space] = nil
                func choose(for id: UUID) {
                    if let model { store.setModel(providerID: "claude", modelID: model, effortID: nil, for: id) }
                }
                if !savesFirst { choose(for: space) }
                let blank = store.startThread(in: space).id
                if savesFirst { choose(for: blank) }
                store.setFolder(AskFolder(hostID: mini, path: "/Users/them/app"), for: blank)
                XCTAssertEqual(store.thread(blank)?.modelID, kept)
                XCTAssertEqual(store.thread(blank)?.workspacePath, "/Users/them/app")
            }
        }
    }
}
