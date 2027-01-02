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
    private let (space, hidden, mini) = (UUID(), UUID(), UUID())
    private let pull = URL(string: "https://github.com/Team/ohm-browser/pull/12/files")

    // MARK: - Actions - Setup

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore(macs: [UUID] = []) -> AskSessionStore {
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
            local: TestBrowserAskBackend(takesAnswers: true), remote: TestBrowserAskBackend(),
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive(url: dir.appending(path: "threads.json")))
        store.isSpaceLocked = { _ in false }
        store.localHostLoadProvider = { DeviceHostLoad(loadRatio: 0.1) }
        return store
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
        let (store, book) = (makeStore(macs: [mini]), UUID())
        use("/work/old", of: "Team/ohm-browser", for: store)
        use("/work/new", of: "team/Ohm-Browser", for: store)
        use("/Users/them/app", of: "Team/ohm-browser", on: mini, for: store)
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull)?.folder, AskFolder(path: "/work/new"))
        let there = AskFolder(hostID: mini, path: "/Users/them/app")
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull, on: mini)?.folder, there)

        // For a chat on a third Mac the one used last goes first, unless it has no room.
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull, on: book)?.folder, there)
        store.macModels[mini]?.hostLoad = DeviceHostLoad(loadRatio: 1)
        XCTAssertEqual(store.suggestedFolder(for: space, page: pull, on: book)?.folder, AskFolder(path: "/work/new"))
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
            // The linked Mac told of it, without whose Space it is of.
            store.macModels[mini]?.folders = ["/Users/them/app": .now]
            XCTAssertNil(store.suggestedFolder(for: space, page: pull))

            use("/work/ohm-browser", of: "Team/ohm-browser", for: store)
            XCTAssertNotNil(store.suggestedFolder(for: space, page: pull))
            XCTAssertNil(store.suggestedFolder(for: hidden, page: pull), "Nor is one named there.")
        }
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
    }
}
