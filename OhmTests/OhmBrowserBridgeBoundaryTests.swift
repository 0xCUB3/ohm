import AppKit
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import OhmMemory
import SwiftUI
import Synchronization
import WebKit
import XCTest

@testable import Ohm

/// What Ask's agents and the `ohm` command may reach through the browser
/// bridge: the person's own unlocked Spaces, never a locked Space's tabs or a
/// private window's, and never Ohm's password suggestions.
@MainActor
final class OhmBrowserBridgeBoundaryTests: XCTestCase {
    // MARK: - Static Variables

    private static let signInAddress = URL(string: "https://login.ohm.test/")!
    private static let signInDocument = """
        <!doctype html>
        <style>input { display: block; width: 220px; height: 32px; margin: 12px; }</style>
        <form onsubmit="event.preventDefault(); this.hidden = true">
          <input id="email" aria-label="Email" autocomplete="username">
          <input id="password" aria-label="Password" type="password" autocomplete="current-password">
          <button>Sign In</button>
        </form>
        """

    // MARK: - Actions - Targets

    /// The menu tool accepts the command title as well as its ID, even when the person uses different labels.
    func testAgentMenuCommandsKeepTheirNamesInClankerMode() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let names = AgentTerminology.shared
        let original = names.clankerMode
        defer {
            names.clankerMode = original
            bridge.release()
        }
        try await withNormalWindow(in: app) { model in
            names.clankerMode = true
            for presented in [false, true] {
                model.chrome.isAskDrawerPresented = presented
                let commands = try await bridge.menuCommands(tabID: nil)
                XCTAssertEqual(
                    commands.first { $0.name == ShortcutCommand.toggleAskPanel.name }?.title,
                    presented ? String(localized: "Hide Agents") : String(localized: "Show Agents"))
                XCTAssertEqual(
                    commands.first { $0.name == ShortcutCommand.openAsk.name }?.title,
                    String(localized: ShortcutCommand.openAsk.title))
            }
        }
    }

    func testAFrameThatNeverAnswersDoesNotHoldTheAgent() async throws {
        struct SilentFrame: EnginePageFrame {
            let origin = "https://ad.example"
            func evaluate(_ source: String) async throws -> Any? {
                try await Task.sleep(for: .seconds(3600))
                return nil
            }
        }
        let scripts = OhmFrameScripts(frame: SilentFrame(), timeout: .milliseconds(50))
        do {
            _ = try await scripts.runProbe("return 1")
            XCTFail("A frame that says nothing has no answer")
        } catch let failure as OhmPageScriptFailure {
            XCTAssertFalse(failure.message.isEmpty)
        }
        let answered = await Duration.seconds(5).awaitAnswer { $0("here") }
        XCTAssertEqual(answered, "here")
    }

    func testASilentEngineNeverHoldsPageOrDeskWaits() async throws {
        @MainActor
        final class SilentPages: EnginePages {
            func request<Request: PageRequest>(_ request: Request) -> Request.Answer {
                if Request.Answer.self == Bool.self { return true as! Request.Answer }
                fatalError("Unexpected request \(Request.self)")
            }
            func attach(_ page: EnginePage) {}
            func agentFrames(in pageID: UUID) async -> [any EnginePageFrame] {
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
                return []
            }
        }
        let page = EnginePage(
            id: UUID(), pages: SilentPages(), historyFamily: .webKit, historyVersion: { nil },
            inspectorPanels: [])
        defer { page.close() }
        let frames = await page.agentFrames(within: .milliseconds(50))
        XCTAssertTrue(frames.isEmpty)
        let evaluated = await page.evaluate("return 1", in: .agent, timeout: .milliseconds(50))
        XCTAssertNil(evaluated)
        let delivered = await page.deliver(.hover(at: PagePoint(x: 0, y: 0)), timeout: .milliseconds(50))
        XCTAssertNil(delivered)
        await page.inputsDelivered(within: .milliseconds(50))
        let captured = await Duration.milliseconds(50).awaitAnswer { page.capture(completion: $0) }
        XCTAssertNil(captured)

        let desk = OhmPageDesk { true }
        desk.give([URL(fileURLWithPath: "/tmp/file.txt")])
        await desk.waitForFilesTaken(timeout: .milliseconds(50))
        let actingTask = Task {
            try await desk.whileActing {
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
                return 1
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        actingTask.cancel()
        do {
            _ = try await actingTask.value
            XCTFail("Cancelled whileActing should throw")
        } catch is CancellationError {}

        let closingDesk = OhmPageDesk { true }
        var workSawCancel = false
        let closingTask = Task {
            try await closingDesk.whileActing {
                try? await Task.sleep(for: .seconds(10))
                workSawCancel = Task.isCancelled
                return 1
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        closingDesk.close()
        let closedOutcome = try await closingTask.value
        XCTAssertNil(closedOutcome)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(workSawCancel, "Closing the desk must cancel running page work")
    }

    func testAgentAndTabCaptureIndependentlyKeepAnOrdinaryPageResident() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Shared</title>")
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let id = try Self.openTab(server.url.absoluteString, in: space, of: app.browser)
        let page = try bridge.page(id, reading: true)
        await bridge.settle(page)
        let other = try Self.openTab(server.url.absoluteString, in: space, of: app.browser)
        func unloaded() throws -> Bool {
            try app.browser.core.send(ReportMemoryPressure(level: .critical)).contains { $0.pageUnloaded?.tabID == id }
        }
        bridge.releaseRenderingHolds()
        XCTAssertFalse(try unloaded())
        app.browser.selectTab(id)
        let capture = OhmTakeoverCapture(source: .browserPage(page), maxWidth: 640)
        capture.startFast(targetFPS: 60, hasCapacity: { false }, onFrame: { _ in false })
        defer { capture.stop() }
        app.browser.selectTab(other)
        bridge.release()
        XCTAssertFalse(try unloaded())
        capture.stop()
        XCTAssertTrue(try unloaded())
    }

    func testAMessageJoiningARunningTurnGivesTheAgentItsPagesBack() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Shared</title>")
        defer { server.listener.cancel() }
        bridge.begin(for: "Find it")
        bridge.release()
        let refused = try? await bridge.openTab(url: server.url, background: true)
        XCTAssertNil(refused, "A tab that never loads must not pass for an open one.")
        bridge.goOn()
        let opened = try await bridge.openTab(url: server.url, background: true)
        XCTAssertNoThrow(try bridge.page(opened.id))
        XCTAssertEqual(opened.title, "Shared")

        // A page the agent then shows is the person's own tab, in front.
        let space = try XCTUnwrap(app.browser.shownSpace)
        XCTAssertEqual(space.tabs.model(opened.id)?.placement, .agent)
        _ = try await bridge.showToPerson(tabID: opened.id, reason: nil)
        XCTAssertEqual(space.tabs.model(opened.id)?.placement, .current)
        XCTAssertEqual(app.browser.selectedTabID(in: space.id), opened.id)
    }

    func testAskBridgeTargetsActiveNormalWindowAndRespectsExplicitPageAndLocks() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        try await withNormalWindow(in: app) { model in
            let firstTabID = try Self.openTab("https://example.com/first", in: space, of: model.browser)
            let videoTabID = try Self.openTab("https://video.example/watch?v=1", in: space, of: model.browser)
            app.browser.selectSpace(space.id)
            app.browser.selectTab(firstTabID)

            // Active tab follows the normal window model, not the headless application.browser store.
            let activeID = await bridge.activeTabID()
            XCTAssertEqual(activeID, videoTabID)
            let listed = await bridge.listTabs(includePrivate: false)
            XCTAssertTrue(listed.contains { $0.id == videoTabID && $0.isActive })
            XCTAssertFalse(listed.contains { $0.id == firstTabID && $0.isActive })

            // Focusing mutates the normal window model instead of only application.browser.
            let focused = await bridge.focusTab(id: firstTabID)
            XCTAssertTrue(focused)
            XCTAssertEqual(model.browser.selectedTabID(in: space.id), firstTabID)

            // Shared pinned tabs selected in a Sub-Space resolve as active and return metadata.
            let pinnedID = try Self.openTab(
                "https://video.example/pinned", in: space, of: model.browser, selecting: false)
            model.browser.selectSpace(space.id)
            XCTAssertTrue(try model.browser.togglePin(pinnedID))
            XCTAssertEqual(space.tabs.model(pinnedID)?.placement, .pinned)
            let beforeIDs = Set(model.browser.spaceModels.map(\.id))
            try model.browser.addSpace(sharingWith: space.id)
            let subSpace = try XCTUnwrap(model.browser.spaceModels.first { !beforeIDs.contains($0.id) })
            XCTAssertEqual(subSpace.profileID, space.profileID)
            XCTAssertTrue(
                subSpace.shownPins.isEmpty, "A new Space starts with none of the pins of the one it shares with.")
            try model.browser.family.commit(
                SetSeparatePinnedTabs(
                    workspaceID: model.browser.family.workspaceID, spaceID: subSpace.id, separates: false),
                from: model.browser)
            model.browser.selectSpace(subSpace.id)
            model.browser.selectTab(pinnedID)
            let subActiveID = await bridge.activeTabID()
            XCTAssertEqual(subActiveID, pinnedID)
            let subMeta = bridge.tabMetadata(for: pinnedID, in: subSpace.id)
            XCTAssertEqual(subMeta.address, "https://video.example/pinned")
            XCTAssertEqual(bridge.pageToName(ofTab: pinnedID, in: subSpace.id).address, subMeta.address)

            // A page no chip shows, such as a local file, gives nothing away, its title included.
            let fileID = try XCTUnwrap(
                model.browser.openNewTab(
                    url: URL(fileURLWithPath: "/tmp/Private Plans.html"), in: subSpace.id, selecting: false))
            let filePage = bridge.pageToName(ofTab: fileID, in: subSpace.id)
            XCTAssertNil(filePage.title)
            XCTAssertNil(filePage.address)

            // Locked Space suppresses activeTabID and tabMetadata.
            app.browser.setSpaceLock(true, in: subSpace.id)
            let lockedActiveID = await bridge.activeTabID()
            XCTAssertNil(lockedActiveID)
            let lockedMeta = bridge.tabMetadata(for: pinnedID, in: subSpace.id)
            XCTAssertNil(lockedMeta.title)
            XCTAssertNil(lockedMeta.address)
            app.browser.unlockForTesting(subSpace.value.seed)
            app.browser.setSpaceLock(false, in: subSpace.id)

            // Explicit per-turn attached page overrides a stale thread boundTabID.
            let explicitLink = app.browser.core.linkToCopy(
                try Self.url("https://video.example/watch?v=1"), title: "Video")
            let explicitPage = BrowserAskPageContext(
                link: explicitLink, title: "Video", tabID: videoTabID, spaceID: space.id)
            let turnWithPage = Self.turnRequest("reload", page: explicitPage, boundTabID: firstTabID, spaceID: space.id)
            XCTAssertEqual(OhmMacAskBackend.targetTabID(for: turnWithPage), videoTabID)
            let turnWithoutPage = Self.turnRequest("reload", boundTabID: firstTabID, spaceID: space.id)
            XCTAssertEqual(OhmMacAskBackend.targetTabID(for: turnWithoutPage), firstTabID)

            // A prompt without a page names no site, however the window looks, so no note for one goes with it.
            model.browser.selectSpace(space.id)
            model.browser.selectTab(videoTabID)
            let turnWithoutAnyPage = Self.turnRequest("hello", spaceID: space.id)
            XCTAssertNil(OhmMacAskBackend.targetTabID(for: turnWithoutAnyPage))
            XCTAssertNil(bridge.memoryOrigin(for: turnWithoutAnyPage).access.origin)
            XCTAssertNotNil(bridge.memoryOrigin(for: turnWithPage).access.origin)
        }
    }

    /// A chat is told the pages its own Space keeps, and nothing of a locked Space, of a private one, or when it
    /// names no Space. A paired device's prompt for a Space this Mac has locked starts nothing.
    func testOnlyAChatsOwnUnlockedSpaceTellsItAnything() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let kept = try Self.openTab("https://trains.ohm.test/", in: space, of: app.browser)
        XCTAssertTrue(app.browser.moveSessionTab(kept, in: space.id, to: .saved, folderID: nil))
        let bridge = OhmOhmBrowserBridge(application: app)
        func told(_ spaceID: UUID?) -> String? { bridge.spaceContext(for: Self.turnRequest(spaceID: spaceID)) }

        XCTAssertEqual(told(space.id)?.contains("https://trains.ohm.test/"), true)
        XCTAssertNil(told(nil))
        try await withPrivateSpace(in: app) { privateSpace in
            XCTAssertNil(told(privateSpace.id))
        }

        app.browser.setSpaceLock(true, in: space.id)
        XCTAssertNil(told(space.id))
        await assertRefused("spaceContents") {
            _ = try await bridge.spaceContents(of: space.id.uuidString, includingChats: false)
        }
        let host = OhmMacDeviceLinkHost(
            application: app, bridge: OhmDeviceLinkBridge(), ask: { app.ohm.activate().ask })
        for spaceID in [space.id, UUID()] {
            let reply = await host.send(RemoteChatSendRequest(prompt: "Hi", spaceID: spaceID))
            XCTAssertNotNil(reply?.messages.last?.errorMessage)
        }
        XCTAssertEqual(app.ohm.activate().ask.threads.count, 0)
    }

    /// A chat arrives with its words, files and folder as this Mac's own, and one that can't leaves nothing.
    func testAChatFromAnotherMacGoesOnHereWithItsFilesAndFolder() async throws {
        let app = try BrowserMacApplication()
        let ask = app.ohm.activate().ask
        let place = "ohm-moved-\(UUID().uuidString.prefix(8))"
        let folder = FileManager.default.temporaryDirectory.appending(path: place)
        let picture = folder.appending(path: "plan.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("plan".utf8).write(to: picture)
        let (landed, restoreWorkspaces) = try Self.isolateWorkspaces(landing: place)
        defer { restoreWorkspaces() }
        var turn = BrowserAskTurn(id: UUID(), prompt: "Plan it", reply: "Done", state: .done)
        turn.attachments = [BrowserAskAttachment(fileURL: picture)]
        let chat = BrowserAskThread(id: UUID(), title: "Trip", workspacePath: folder.path, turns: [turn])
        ask.threads = [chat]
        defer { ask.threads.map(\.id).forEach(ask.deleteThread) }
        let (source, own) = (UUID(), UUID())
        var isReachable = false
        var taking: OhmChatMover?
        let mover = OhmChatMover(
            application: app,
            link: .init(
                offerChat: { offer, _ in await taking?.weigh(offer) },
                sendPiece: { piece, _, _ in XCTAssertTrue(OhmChatMover.take(piece)) },
                takeChat: { arrival, _ in
                    guard isReachable, let taking else { throw URLError(.timedOut) }
                    return await taking.take(arrival, from: .init(id: source, name: "Mini"))
                },
                dropMove: { id, _ in taking?.drop(id) }, deviceID: { own }), retryDelays: [], ask: { ask })
        taking = mover

        let request = ChatMoveRequest(sessionID: chat.id, destination: UUID(), bringsFolder: true)
        guard case .refused = await mover.send(request) else { return XCTFail("It never arrived") }
        XCTAssertEqual(ask.threads.count, 1)

        isReachable = true
        let answer = await mover.send(request)
        guard case .moved(let id, _, let told) = answer else { return XCTFail("\(answer)") }
        let moved = try XCTUnwrap(ask.thread(id))
        XCTAssertEqual(told, .init(path: landed, turnIDs: moved.turns.map(\.id)))
        XCTAssertEqual(moved.turns.first?.host, .init(deviceID: source))
        XCTAssertEqual(moved.movedFrom?.macName, "Mini")
        XCTAssertEqual(moved.movedFrom?.folder, folder.path)
        XCTAssertNotNil(moved.movedFrom?.moveID)
        // Asked again, as after a lost connection, it says the same and moves nothing twice.
        let again = await mover.send(request)
        XCTAssertEqual(again, answer)
        XCTAssertEqual(ask.threads.count, 2)
        XCTAssertEqual(moved.turns.map(\.reply), ["Done"])
        XCTAssertNotEqual(moved.turns.first?.id, turn.id)
        XCTAssertEqual(moved.workspacePath, landed)
        let kept = UserDefaults.standard.persistentDomain(forName: try XCTUnwrap(Bundle.main.bundleIdentifier))
        let approved = kept?[UserDefaultsWorkspaceApprovalStore.key] as? [String] ?? []
        XCTAssertFalse(approved.contains(landed), "A test never adds to the person's own approved folders.")
        let path = try XCTUnwrap(moved.turns.first?.attachments.first?.path)
        XCTAssertNotEqual(path, picture.path)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "plan")
        XCTAssertFalse(OhmChatMover.take(ChatMovePiece(moveID: UUID(), name: "../up", offset: 0, data: Data())))
    }

    /// Another Mac's side of a move, with a list of chats of its own.
    private func otherMac(in folder: URL) -> AskSessionStore {
        AskSessionStore(
            local: nil, remote: TestBrowserAskBackend(),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: .init(url: folder.appending(path: "threads.json")))
    }

    private func runGit(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", folder.path, "-c", "user.name=A", "-c", "user.email=a@example.com"] + arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
    }

    /// A Mac that lacks the history gets that alone, and one with an older Ohm gets everything again, as it expects.
    func testAskingForMoreHistoryNeverSendsTheChatAgain() async throws {
        let app = try BrowserMacApplication()
        let ask = app.ohm.activate().ask
        let place = "ohm-moved-\(UUID().uuidString.prefix(8))"
        let folder = FileManager.default.temporaryDirectory.appending(path: place)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (landed, restoreWorkspaces) = try Self.isolateWorkspaces(landing: place)
        defer { restoreWorkspaces() }
        try runGit(["init", "-q", "-b", "main"], in: folder)
        try Data("plan".utf8).write(to: folder.appending(path: "plan.txt"))
        try runGit(["add", "-A"], in: folder)
        try runGit(["commit", "-qm", "one"], in: folder)
        // Without a remote, as with one this Mac's home folder would be searched for other checkouts.
        var turn = BrowserAskTurn(
            id: UUID(), prompt: "Plan", reply: String(repeating: "Done. ", count: 9_000), state: .done)
        turn.attachments = [BrowserAskAttachment(fileURL: folder.appending(path: "plan.txt"))]
        let attached = "\(turn.attachments[0].id.uuidString) plan.txt"

        for isOlder in [false, true] {
            try? FileManager.default.removeItem(atPath: landed)
            let chat = BrowserAskThread(id: UUID(), title: "Trip", workspacePath: folder.path, turns: [turn])
            ask.threads = [chat]
            defer { ask.threads.map(\.id).forEach(ask.deleteThread) }
            let store = folder.deletingLastPathComponent().appending(path: place + "-store")
            let there = otherMac(in: store)
            defer {
                there.saveNow()
                try? FileManager.default.removeItem(at: store)
            }
            var pieces: [ChatMovePiece] = []
            var arrivals: [ChatMoveArrival] = []
            var taking: OhmChatMover?
            let link = OhmChatMover.Link(
                offerChat: { _, _ in isOlder ? nil : ChatMoveTerms() },
                sendPiece: { piece, asBytes, _ in
                    XCTAssertEqual(asBytes, !isOlder)
                    pieces.append(piece)
                    XCTAssertTrue(OhmChatMover.take(piece))
                },
                takeChat: { arrival, _ in
                    arrivals.append(arrival)
                    var arrival = arrival
                    // As if the first bundle left out what this Mac turned out not to have.
                    if arrivals.count == 1 { arrival.folder?.checkout?.isPartial = true }
                    return await taking?.take(arrival, from: nil) ?? .refused("Gone")
                },
                dropMove: { _, _ in }, deviceID: { UUID() })
            taking = OhmChatMover(application: app, link: link, ask: { there })
            let mover = OhmChatMover(application: app, link: link, ask: { ask })
            let answer = await mover.send(
                .init(sessionID: chat.id, destination: UUID(), bringsFolder: true))
            guard case .moved(let id, _, _) = answer else { return XCTFail("\(answer)") }
            XCTAssertEqual(there.thread(id)?.workspacePath, landed)
            XCTAssertEqual(there.thread(id)?.turns.first?.reply, turn.reply)
            let path = try XCTUnwrap(there.thread(id)?.turns.first?.attachments.first?.path)
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "plan")
            there.deleteThread(id)

            XCTAssertEqual(arrivals.map(\.folder?.checkout?.isPartial), [false, false])
            let names = pieces.map(\.name).sorted()
            if isOlder {
                XCTAssertEqual(
                    names, [attached, attached, "chat.json", "chat.json", "folder.bundle", "folder.bundle"].sorted())
                XCTAssertTrue(pieces.allSatisfy { $0.isCompressed == nil } && arrivals.allSatisfy { $0.files == nil })
            } else {
                XCTAssertEqual(names, [attached, "chat.json", "folder.bundle", "folder.bundle"].sorted())
                let words = try XCTUnwrap(pieces.first { $0.name == "chat.json" })
                XCTAssertEqual(words.isCompressed, true)
                XCTAssertLessThan(words.data.count, 10_000)
            }
            XCTAssertEqual(Set(pieces.map(\.moveID)).count, 1)
        }
    }

    /// Two Macs with a chat on the first, whose folder has no Git and whose turn has a file and a step to keep.
    private struct MovingFixture {
        let app: BrowserMacApplication
        let root: URL
        let landed: String
        let chat: BrowserAskThread
        let work = AgentStepWork(output: "All passed")
        var attempts: OhmLocalArchive<[OhmChatMover.Attempt]> { .init(url: root.appending(path: "moves.json")) }
        var store: URL { root.appending(path: "there") }
        var source: URL { root.appending(path: "here") }
        let restore: () -> Void
    }

    private func movingFixture() async throws -> (MovingFixture, AskSessionStore) {
        let app = try BrowserMacApplication()
        let root = FileManager.default.temporaryDirectory.appending(path: "ohm-moving-\(UUID().uuidString)")
        let place = "trip-\(UUID().uuidString.prefix(8))"
        let folder = root.appending(path: place)
        for path in [folder, root.appending(path: "there"), root.appending(path: "here")] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
        try Data("plan".utf8).write(to: folder.appending(path: "plan.txt"))
        let (landed, restore) = try Self.isolateWorkspaces(landing: place)
        // Longer than what a list of chats says of it.
        var turn = BrowserAskTurn(
            id: UUID(), prompt: "Plan", reply: String(repeating: "Done. ", count: 200), state: .done)
        turn.attachments = [BrowserAskAttachment(fileURL: folder.appending(path: "plan.txt"))]
        var step = BrowserAskStep(id: "1", toolName: "shell")
        step.workID = UUID()
        turn.steps = [step]
        let chat = BrowserAskThread(id: UUID(), title: "Trip", workspacePath: folder.path, turns: [turn])
        let fixture = MovingFixture(app: app, root: root, landed: landed, chat: chat, restore: restore)
        let ask = otherMac(in: fixture.source)
        ask.threads = [chat]
        ask.markDirty(chat.id)
        try await ask.keep([XCTUnwrap(step.workID): fixture.work])
        ask.saveNow()
        return (fixture, ask)
    }

    /// The other Mac lets go of a chat that is said to be here, so one that isn't on the disk never is.
    func testAChatThatCannotBeSavedStaysOnItsMac() async throws {
        let (fixture, ask) = try await movingFixture()
        defer {
            ask.threads.map(\.id).forEach(ask.deleteThread)
            fixture.restore()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        // A file where a folder should be, as good as a full disk: of the chats, of their files, or of their steps.
        for blocked in ["threads", "Pictures", "Work"] {
            let block = fixture.store.appending(path: blocked)
            try? FileManager.default.removeItem(at: block)
            try Data().write(to: block)
            let there = otherMac(in: fixture.store)
            var taking: OhmChatMover?
            let link = OhmChatMover.Link(
                offerChat: { offer, _ in await taking?.weigh(offer) },
                sendPiece: { piece, _, _ in XCTAssertTrue(OhmChatMover.take(piece)) },
                takeChat: { arrival, _ in await taking?.take(arrival, from: nil) ?? .refused("Gone") },
                dropMove: { id, _ in taking?.drop(id) }, deviceID: { UUID() })
            taking = OhmChatMover(application: fixture.app, link: link, attempts: fixture.attempts, ask: { there })
            let mover = OhmChatMover(application: fixture.app, link: link, attempts: fixture.attempts, ask: { ask })
            let request = ChatMoveRequest(sessionID: fixture.chat.id, destination: UUID(), bringsFolder: true)
            let refusal = await mover.send(request)
            guard case .refused = refusal else { return XCTFail("\(blocked): \(refusal)") }
            XCTAssertEqual(ask.threads.map(\.id), [fixture.chat.id], blocked)
            XCTAssertTrue(there.threads.isEmpty, blocked)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.landed), blocked)

            try FileManager.default.removeItem(at: block)
            let answer = await mover.send(request)
            guard case .moved(let id, _, _) = answer else { return XCTFail("\(blocked): \(answer)") }
            let arrived = try XCTUnwrap(there.thread(id))
            XCTAssertTrue(there.isSaved(id))
            XCTAssertEqual(there.threads.count, 1)
            let path = try XCTUnwrap(arrived.turns.first?.attachments.first?.path)
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "plan")
            let step = try XCTUnwrap(arrived.turns.first?.steps.first)
            let work = await there.work(of: step, in: id)
            XCTAssertEqual(work, fixture.work)
            there.deleteThread(id)
            there.saveNow()
            try FileManager.default.removeItem(atPath: fixture.landed)
        }
    }

    /// Both Macs of `fixture` over a link that works, and what went over it.
    @MainActor
    private final class MovingLink {
        private(set) var (pieces, asked, dropped) = (0, 0, 0)
        private var taking: OhmChatMover?

        func mover(_ fixture: MovingFixture, from here: AskSessionStore, to there: AskSessionStore) -> OhmChatMover {
            let link = OhmChatMover.Link(
                offerChat: { offer, _ in await self.taking?.weigh(offer) },
                sendPiece: { piece, _, _ in
                    self.pieces += 1
                    XCTAssertTrue(OhmChatMover.take(piece))
                },
                takeChat: { arrival, _ in
                    self.asked += 1
                    return await self.taking?.take(arrival, from: nil) ?? .refused("Gone")
                },
                dropMove: { id, _ in
                    self.dropped += 1
                    self.taking?.drop(id)
                }, deviceID: { UUID() })
            taking = OhmChatMover(application: fixture.app, link: link, attempts: fixture.attempts, ask: { there })
            return OhmChatMover(application: fixture.app, link: link, attempts: fixture.attempts, ask: { here })
        }
    }

    /// A chat of which only the summary can be read stays, since the other Mac would get no more than that.
    func testAChatWhoseHistoryCannotBeReadStays() async throws {
        let (fixture, _) = try await movingFixture()
        defer {
            fixture.restore()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let file = fixture.source.appending(path: "threads/\(fixture.chat.id.uuidString).json")
        let saved = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file)
        let (here, there, link) = (otherMac(in: fixture.source), otherMac(in: fixture.store), MovingLink())
        let mover = link.mover(fixture, from: here, to: there)
        let request = ChatMoveRequest(sessionID: fixture.chat.id, destination: UUID(), bringsFolder: true)
        guard case .refused = await mover.send(request) else { return XCTFail("Only its summary is there") }
        XCTAssertEqual(link.pieces, 0)
        XCTAssertEqual(here.threads.map(\.id), [fixture.chat.id])

        // It is read again each time, as what kept it from being read may be over.
        try saved.write(to: file)
        guard case .moved(let id, _, _) = await mover.send(request) else { return XCTFail("It can be read") }
        XCTAssertEqual(there.thread(id)?.turns.map(\.reply), fixture.chat.turns.map(\.reply))
    }

    /// Without a note of the move, a lost answer would end in a second chat, so the other Mac isn't asked to take it.
    func testAMoveThatCannotBeWrittenDownIsNeverMade() async throws {
        let (fixture, here) = try await movingFixture()
        let journal = fixture.attempts.url
        defer {
            fixture.restore()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let (there, link) = (otherMac(in: fixture.store), MovingLink())
        let request = ChatMoveRequest(sessionID: fixture.chat.id, destination: UUID(), bringsFolder: true)
        // A folder in the file's place can neither be written over nor read.
        try FileManager.default.createDirectory(
            at: journal.appending(path: "in the way"), withIntermediateDirectories: true)
        guard case .refused = await link.mover(fixture, from: here, to: there).send(request) else {
            return XCTFail("It can't be read")
        }
        try FileManager.default.removeItem(at: journal)
        // Nor does one that is cut short count as empty, or get written over.
        let damaged = Data(#"[{"moveID":"#.utf8)
        try damaged.write(to: journal)
        guard case .refused = await link.mover(fixture, from: here, to: there).send(request) else {
            return XCTFail("It says nothing")
        }
        XCTAssertEqual(try Data(contentsOf: journal), damaged)
        XCTAssertEqual(link.pieces + link.asked, 0)
        try FileManager.default.removeItem(at: journal)
        // Read as empty, and in the way only once there is something to write.
        let mover = link.mover(fixture, from: here, to: there)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.root.path)
        let refusal = await mover.send(request)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.root.path)
        guard case .refused = refusal else { return XCTFail("It can't be written") }
        XCTAssertGreaterThan(link.pieces, 0)
        XCTAssertEqual(link.asked, 0)
        try await waitUntil("the other Mac to hear") { link.dropped == 1 }
        XCTAssertTrue(there.threads.isEmpty)
        XCTAssertEqual(here.threads.map(\.id), [fixture.chat.id])
        guard case .moved = await mover.send(request) else { return XCTFail("It can be written") }
        XCTAssertEqual(there.threads.count, 1)
    }

    /// What is there and can't be read keeps the chat here, where it would be deleted. What is gone is told of.
    func testAChatLeavesNothingBehindUnsaid() async throws {
        let (fixture, here) = try await movingFixture()
        defer {
            fixture.restore()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let picture = fixture.root.appending(path: "picture.png")
        try Data("PNG".utf8).write(to: picture)
        here.threads[0].turns[0].attachments = [BrowserAskAttachment(fileURL: picture)]
        // A second step with details, one without, and one that another Mac ran for the chat and has the details of.
        var (second, plain, lent) = (
            BrowserAskStep(id: "2", toolName: "shell"), BrowserAskStep(id: "3", toolName: "read"),
            BrowserAskStep(id: "4", toolName: "shell")
        )
        (second.workID, plain.workID, lent.workID) = (UUID(), nil, UUID())
        here.threads[0].turns[0].steps += [second, plain]
        var offloaded = BrowserAskTurn(id: UUID(), prompt: "Check", reply: "Fine", state: .done)
        offloaded.host = .init(deviceID: UUID(), isOffloaded: true)
        offloaded.steps = [lent]
        here.threads[0].turns.append(offloaded)
        here.markDirty(fixture.chat.id)
        try await here.keep([XCTUnwrap(second.workID): fixture.work])
        here.saveNow()
        let first = try XCTUnwrap(fixture.chat.turns.first?.steps.first?.workID)
        let details = fixture.source.appending(path: "Work/\(first.uuidString).json")
        let (there, link) = (otherMac(in: fixture.store), MovingLink())
        let mover = link.mover(fixture, from: here, to: there)
        let request = ChatMoveRequest(sessionID: fixture.chat.id, destination: UUID(), bringsFolder: false)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: picture.path)
        guard case .refused(let reason) = await mover.send(request) else { return XCTFail("It can't be read") }
        XCTAssertTrue(reason.contains("picture.png"), reason)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: picture.path)

        let saved = try Data(contentsOf: details)
        try Data("{".utf8).write(to: details)
        guard case .refused = await mover.send(request) else { return XCTFail("The details can't be read") }
        XCTAssertEqual(link.pieces, 0)
        XCTAssertEqual(here.threads.map(\.id), [fixture.chat.id])
        XCTAssertTrue(there.threads.isEmpty)
        try saved.write(to: details)

        // Pasted pictures go after a while, and what another Mac ran is told there. Both are told of.
        try FileManager.default.removeItem(at: picture)
        guard case .moved(let id, let leftBehind, _) = await mover.send(request) else { return XCTFail("It can go") }
        XCTAssertEqual(leftBehind.count, 2)
        XCTAssertEqual(leftBehind.first, "picture.png")
        let arrived = try XCTUnwrap(there.thread(id))
        XCTAssertEqual(arrived.turns.map(\.reply), fixture.chat.turns.map(\.reply) + ["Fine"])
        XCTAssertEqual(
            arrived.turns.flatMap(\.steps).map { $0.workID == nil }, [false, false, true, true])
    }

    /// Details a step names are here unless another Mac ran it, so without them the chat stays, whichever are missing
    /// and wherever the chat began.
    func testAChatWithMissingStepDetailsStays() async throws {
        let (fixture, here) = try await movingFixture()
        defer {
            fixture.restore()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let (there, link) = (otherMac(in: fixture.store), MovingLink())
        let request = ChatMoveRequest(sessionID: fixture.chat.id, destination: UUID(), bringsFolder: false)
        func assertStays(_ request: ChatMoveRequest, from: AskSessionStore, to: AskSessionStore, _ why: String) async {
            let sent = link.pieces
            let chats = (from.threads.map(\.id), to.threads.map(\.id))
            let answer = await link.mover(fixture, from: from, to: to).send(request)
            guard case .refused = answer else { return XCTFail("\(why): \(answer)") }
            XCTAssertEqual(link.pieces, sent, why)
            XCTAssertEqual(from.threads.map(\.id), chats.0, why)
            XCTAssertEqual(to.threads.map(\.id), chats.1, why)
        }
        let first = try XCTUnwrap(fixture.chat.turns.first?.steps.first?.workID)
        let record = fixture.source.appending(path: "Work/\(first.uuidString).json")
        let saved = try Data(contentsOf: record)
        try FileManager.default.removeItem(at: record)
        await assertStays(request, from: here, to: there, "Its only details are missing")

        var step = BrowserAskStep(id: "2", toolName: "shell")
        step.workID = UUID()
        var later = BrowserAskTurn(id: UUID(), prompt: "Check", reply: "Fine", state: .done)
        later.steps = [step]
        here.threads[0].turns.append(later)
        here.markDirty(fixture.chat.id)
        try await here.keep([XCTUnwrap(step.workID): fixture.work])
        await assertStays(request, from: here, to: there, "Its first details are missing and later ones are there")

        try saved.write(to: record)
        let answer = await link.mover(fixture, from: here, to: there).send(request)
        guard case .moved(let id, let leftBehind, _) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(leftBehind, [])
        // The details that came along are the other Mac's own now.
        try FileManager.default.removeItem(at: fixture.store.appending(path: "Work/\(first.uuidString).json"))
        let third = fixture.root.appending(path: "third")
        try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
        await assertStays(
            ChatMoveRequest(sessionID: id, destination: UUID(), bringsFolder: false), from: there,
            to: otherMac(in: third), "Details that came with the chat are missing")
    }

    /// A turn another Mac ran for the chat has its details there, which costs the chat none of its own.
    func testAChatWithATurnRunElsewhereMovesWithItsOwnDetails() async throws {
        let (fixture, here) = try await movingFixture()
        defer {
            fixture.restore()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        var step = BrowserAskStep(id: "2", toolName: "shell")
        step.workID = UUID()
        var offloaded = BrowserAskTurn(id: UUID(), prompt: "Check", reply: "Fine", state: .done)
        offloaded.host = .init(deviceID: UUID(), isOffloaded: true)
        offloaded.steps = [step]
        here.threads[0].turns.append(offloaded)
        here.markDirty(fixture.chat.id)
        let (there, link) = (otherMac(in: fixture.store), MovingLink())
        let request = ChatMoveRequest(sessionID: fixture.chat.id, destination: UUID(), bringsFolder: false)
        let answer = await link.mover(fixture, from: here, to: there).send(request)
        guard case .moved(let id, let leftBehind, _) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(leftBehind.count, 1)
        let steps = try XCTUnwrap(there.thread(id)).turns.flatMap(\.steps)
        XCTAssertEqual(steps.map { $0.workID == nil }, [false, true])
        let work = await there.work(of: steps[0], in: id)
        XCTAssertEqual(work, fixture.work)
    }

    /// A Mac that took a chat and then went silent has it once, however often and after whatever restarts it is asked.
    func testALostAnswerNeverMakesASecondChat() async throws {
        let (fixture, ask) = try await movingFixture()
        defer {
            ask.threads.map(\.id).forEach(ask.deleteThread)
            fixture.restore()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let request = ChatMoveRequest(sessionID: fixture.chat.id, destination: UUID(), bringsFolder: true)
        var (lost, asked, pieces) = (0, 0, 0)
        var (turnsOff, isOff, isSilent) = (false, false, false)
        /// Both Macs just after Ohm opened on each.
        func macs(retries: Int) -> (mover: OhmChatMover, there: AskSessionStore) {
            let there = otherMac(in: fixture.store)
            var taking: OhmChatMover?
            let link = OhmChatMover.Link(
                offerChat: { offer, _ in isSilent ? nil : await taking?.weigh(offer) },
                sendPiece: { piece, _, _ in
                    pieces += 1
                    XCTAssertTrue(OhmChatMover.take(piece))
                },
                takeChat: { arrival, _ in
                    asked += 1
                    let answer = await taking?.take(arrival, from: nil)
                    guard lost == 0 else {
                        lost -= 1
                        isOff = turnsOff
                        throw DeviceLinkError.transportClosed
                    }
                    return answer ?? .refused("Gone")
                },
                dropMove: { id, _ in taking?.drop(id) }, deviceID: { UUID() })
            taking = OhmChatMover(
                application: fixture.app, link: link, attempts: fixture.attempts, ask: { isOff ? nil : there })
            let delays = Array(repeating: Duration.milliseconds(1), count: retries)
            let mover = OhmChatMover(
                application: fixture.app, link: link, attempts: fixture.attempts, retryDelays: delays, ask: { ask })
            return (mover, there)
        }

        // It never says so: the chat stays here as well.
        lost = 3
        var (mover, there) = macs(retries: 2)
        guard case .refused = await mover.send(request) else { return XCTFail("Nobody said it arrived") }
        XCTAssertEqual(asked, 3)
        let session = try XCTUnwrap(there.threads.first?.id)
        XCTAssertEqual(there.threads.count, 1)
        XCTAssertEqual(ask.threads.map(\.id), [fixture.chat.id])

        // While its file can't be read there, it is still that chat: neither taken for deleted nor for safely there.
        let file = fixture.store.appending(path: "threads/\(session.uuidString).json")
        let saved = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file)
        for silence in [false, true] {
            isSilent = silence
            (mover, there) = macs(retries: 0)
            guard case .refused = await mover.send(request) else { return XCTFail("It can't be read there") }
            XCTAssertEqual(there.threads.map(\.id), [session])
            XCTAssertEqual(ask.threads.map(\.id), [fixture.chat.id])
        }
        isSilent = false
        try saved.write(to: file)

        // A list of moves from before it told what stayed behind still names this one.
        let list = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.attempts.url)) as? [[String: Any]]
        let older = try XCTUnwrap(list).map { $0.filter { $0.key != "leftBehind" } }
        XCTAssertEqual(older.count, 1)
        try JSONSerialization.data(withJSONObject: older).write(to: fixture.attempts.url)

        // Asked again after both restarted, it says that it has the chat, and is sent nothing.
        pieces = 0
        (mover, there) = macs(retries: 0)
        guard case .moved(session, _, let told) = await mover.send(request) else { return XCTFail("It was there") }
        XCTAssertEqual(told?.turnIDs, there.thread(session)?.turns.map(\.id))
        XCTAssertEqual(pieces, 0)
        XCTAssertEqual(there.threads.map(\.id), [session])

        // A chat that was deleted there meanwhile is sent again, as this Mac has the only one left.
        there.deleteThread(session)
        there.saveNow()
        lost = 1
        (mover, there) = macs(retries: 1)
        guard case .moved(let again, _, _) = await mover.send(request) else { return XCTFail("It was deleted") }
        XCTAssertGreaterThan(pieces, 0)
        XCTAssertEqual(there.threads.map(\.id), [again])

        // A Mac that took it, and can't look at its chats when it is asked again, says no and still has it once.
        there.deleteThread(again)
        there.saveNow()
        (lost, turnsOff) = (1, true)
        (mover, there) = macs(retries: 1)
        guard case .refused = await mover.send(request) else { return XCTFail("It can't look") }
        let last = try XCTUnwrap(there.threads.first?.id)
        (isOff, pieces) = (false, 0)
        (mover, there) = macs(retries: 0)
        guard case .moved(last, _, _) = await mover.send(request) else { return XCTFail("It was there") }
        XCTAssertEqual(pieces, 0)
        XCTAssertEqual(there.threads.map(\.id), [last])
        there.deleteThread(last)
        there.saveNow()
    }

    /// A move that is called off while it is sent leaves the chat here and nothing on either Mac.
    func testACanceledMoveLeavesTheChatWhereItIs() async throws {
        let app = try BrowserMacApplication()
        let ask = app.ohm.activate().ask
        let chat = BrowserAskThread(
            id: UUID(), title: "Trip", turns: [BrowserAskTurn(id: UUID(), prompt: "Plan", reply: "Done", state: .done)])
        ask.threads = [chat]
        defer { ask.threads.map(\.id).forEach(ask.deleteThread) }
        var (isSending, dropped, offered) = (false, UUID?.none, UUID?.none)
        let mover = OhmChatMover(
            application: app,
            link: .init(
                offerChat: { offer, _ in
                    offered = offer.moveID
                    return ChatMoveTerms()
                },
                sendPiece: { _, _, _ in
                    isSending = true
                    try await Task.sleep(for: .seconds(60))
                },
                takeChat: { _, _ in
                    XCTFail("Nothing may arrive.")
                    return .refused("")
                },
                dropMove: { id, _ in dropped = id }, deviceID: { UUID() }), ask: { ask })
        XCTAssertFalse(mover.stop(chat.id))
        var steps: [ChatMoveProgress] = []
        let move = Task {
            await mover.send(.init(sessionID: chat.id, destination: UUID(), bringsFolder: true)) { steps.append($0) }
        }
        try await waitUntil("it to be sent") { isSending }
        XCTAssertTrue(mover.stop(chat.id))
        guard case .refused = await move.value else { return XCTFail("It went on") }
        try await waitUntil("the other Mac to hear") { dropped != nil }
        XCTAssertEqual(dropped, offered)
        XCTAssertEqual(steps.first, .packing)
        XCTAssertFalse(steps.contains(.opening))
        XCTAssertEqual(ask.threads.map(\.id), [chat.id])
        let sent = FileManager.default.temporaryDirectory.appending(path: "Ohm Moves Sent/\(try XCTUnwrap(offered))")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sent.path))
    }

    /// An agent's setup makes a Space once, moves the person nowhere, never reaches a locked Space, and goes with Undo.
    func testASetUpSpaceIsMadeOnceBehindThePersonAndUndoTakesItBack() async throws {
        let app = try BrowserMacApplication()
        try await withNormalWindow(in: app) { model in
            let window = NSWindow()
            model.pages.bindNativeWindow(window)
            let home = try XCTUnwrap(model.browser.shownSpace)
            let mine = try Self.openTab("https://mine.ohm.test/", in: home, of: model.browser)
            let file = FileManager.default.temporaryDirectory.appending(path: "Big O \(UUID().uuidString).pdf")
            try Data("%PDF-1.4".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let dispatcher = AgentToolDispatcher(bridge: OhmOhmBrowserBridge(application: app))
            func setUp(_ arguments: [String: Any]) async -> AgentToolResult {
                await dispatcher.dispatchFromREPL(
                    AgentToolCall(name: "browser_spaces", argumentsJSON: OhmJSON.string(arguments)),
                    context: AgentPolicyContext(trustDialMode: .handsFree))
            }
            let setup: [String: Any] = [
                "space": "Interview Prep", "symbol": "book", "color": "rose",
                "pages": [
                    ["url": "https://LeetCode.com"], ["url": file.path, "as": "saved"],
                    ["url": "https://neetcode.io/roadmap", "folder": "Reading"],
                ],
            ]
            let first = await setUp(setup)
            XCTAssertFalse(first.isError, first.contentJSON)
            // Edit › Undo still has it once the notice is gone.
            model.chrome.notices.dismiss(try XCTUnwrap(model.chrome.notices.shown))
            let space = try XCTUnwrap(model.browser.spaceModels.first { $0.settings.name == "Interview Prep" })
            let made = space.tabs.models.filter { !$0.isStartPage }
            XCTAssertEqual(made.filter { $0.placement == .pinned }.count, 1)
            XCTAssertEqual(made.filter { $0.placement == .saved }.count, 2)
            XCTAssertEqual(space.folders.models.map(\.title), ["Reading"])
            XCTAssertEqual(space.settings.accent, .rose)
            XCTAssertEqual(space.settings.symbol, "book")

            let second = await setUp(setup)
            XCTAssertTrue(second.contentJSON.contains(#""changed":false"#), second.contentJSON)
            XCTAssertEqual(space.tabs.models.filter { !$0.isStartPage }.map(\.id), made.map(\.id))
            XCTAssertEqual(model.browser.shownSpace?.id, home.id)
            XCTAssertEqual(model.browser.selectedTabID(in: home.id), mine)

            app.browser.setSpaceLock(true, in: space.id)
            let locked = await setUp(["space": "interview prep", "pages": [["url": "https://other.ohm.test"]]])
            XCTAssertTrue(locked.isError)
            XCTAssertEqual(model.browser.spaceModels.filter { $0.settings.name == "Interview Prep" }.count, 1)
            app.browser.unlockForTesting(space.value.seed)

            XCTAssertEqual(window.undoManager?.canUndo, true)
            window.undoManager?.undo()
            try await waitUntil("the Space to go") { model.browser.spaceModel(space.id) == nil }
            XCTAssertEqual(model.browser.selectedTabID(in: home.id), mine)
        }
    }

    func testAChatsTabsAreItsOwnAndTakeNothingFromThePerson() async throws {
        let app = try BrowserMacApplication()
        try await withNormalWindow(in: app) { model in
            let space = try XCTUnwrap(app.browser.shownSpace)
            let page = try Self.url("about:blank")
            let mine = try Self.openTab("about:blank", in: space, of: model.browser)
            let order = space.sidebar.section(.current).rows.map(\.id)

            let chat = UUID()
            let bridge = OhmOhmBrowserBridge(application: app).hand(for: chat)
            let other = OhmOhmBrowserBridge(application: app).hand(for: UUID())
            bridge.homeSpaceID = space.id
            let first = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))
            let second = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))

            XCTAssertEqual(model.browser.selectedTabID(in: space.id), mine)
            XCTAssertEqual(space.sidebar.section(.current).rows.map(\.id), order)
            let own = await bridge.listTabs(includePrivate: false).filter(\.isAgentTab).map(\.id)
            XCTAssertEqual(Set(own), [first, second])
            let seenByOther = await other.listTabs(includePrivate: false).map(\.id)
            XCTAssertFalse(seenByOther.contains(first), "Another chat's tabs are neither its own nor the person's")

            // The person looks at one and keeps the other: neither closes with the chat.
            model.browser.selectTab(first)
            let closedWhileShown = await bridge.closeTab(id: first)
            XCTAssertFalse(closedWhileShown)
            XCTAssertTrue(model.browser.keepAgentTab(second, in: space.id))
            let third = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))
            XCTAssertTrue(model.browser.closeAgentTabs(of: chat, keepingShown: true))
            XCTAssertNil(space.tabs.model(third))
            XCTAssertEqual(space.tabs.model(first)?.placement, .agent)
            XCTAssertEqual(space.tabs.model(first)?.agentID, chat)
            XCTAssertEqual(space.tabs.model(second)?.placement, .current)
            XCTAssertNil(space.tabs.model(second)?.agentID)
            XCTAssertEqual(model.browser.selectedTabID(in: space.id), first)
            let left = await bridge.listTabs(includePrivate: false).filter(\.isAgentTab)
            XCTAssertEqual(left.map(\.id), [first])
        }
    }

    func testATurnThePersonBeganClosesTheTabsItLeftAlone() async throws {
        let app = try BrowserMacApplication()
        try await withNormalWindow(in: app) { model in
            let space = try XCTUnwrap(app.browser.shownSpace)
            let page = try Self.url("about:blank")
            let chat = UUID()
            let bridge = OhmOhmBrowserBridge(application: app).hand(for: chat)
            bridge.homeSpaceID = space.id
            let old = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))
            let used = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))

            // Ohm woke the chat, so what waits for the person stays.
            bridge.begin()
            bridge.release()
            bridge.closeTabsLeftAlone()
            XCTAssertNotNil(space.tabs.model(old))

            bridge.begin(for: "Now the other one")
            _ = try? bridge.page(used)
            bridge.release()
            bridge.closeTabsLeftAlone()
            XCTAssertNil(space.tabs.model(old))
            XCTAssertNotNil(space.tabs.model(used))
        }
    }

    func testMemoryPressureLeavesTheTabsOfALockedSpaceAsTheyWere() async throws {
        let app = try BrowserMacApplication()
        try await withNormalWindow(in: app) { model in
            let space = try XCTUnwrap(app.browser.shownSpace)
            let page = try Self.url("about:blank")
            let agent = UUID()
            let bridge = OhmOhmBrowserBridge(application: app).hand(for: agent)
            @MainActor func open() throws -> UUID {
                let opened = model.browser.openAgentTab(page, for: agent, in: space.id)
                return try XCTUnwrap(opened)
            }
            let kept = try open()
            bridge.keepWarm([kept])
            // As many as an agent may have besides the one it keeps.
            let others = try (0..<6).map { _ in try open() }

            _ = try app.browser.core.send(
                SetSpaceAccess(
                    workspaceID: app.browser.family.workspaceID, spaceID: space.id,
                    policy: .deviceOwnerAuthentication))
            XCTAssertTrue(app.spaceAccess.isLocked(space))
            OhmOhmBrowserBridge.reapAgentTabsUnderPressure(in: app)
            XCTAssertTrue(([kept] + others).allSatisfy { space.tabs.model($0) != nil }, "None of it closes unseen.")

            let request = UUID()
            _ = try app.browser.core.send(
                BeginUnlockingSpace(
                    workspaceID: app.browser.family.workspaceID, spaceID: space.id, requestID: request))
            _ = try app.browser.core.send(
                FinishUnlockingSpace(spaceID: space.id, requestID: request, authenticated: true))
            XCTAssertFalse(app.spaceAccess.isLocked(space))
            bridge.reapIdleAgentTabs()
            XCTAssertTrue(
                ([kept] + others).allSatisfy { space.tabs.model($0) != nil }, "The kept one doesn't count as idle.")
        }
    }

    func testModifiedLinksFollowTheOpeningTabsAgentUntilThePersonKeepsIt() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let mine = try Self.openTab("about:blank", in: space, of: app.browser)
        let agent = UUID()
        let source = try XCTUnwrap(app.browser.openAgentTab(try Self.url("about:blank"), for: agent, in: space.id))
        let opener = try XCTUnwrap(space.tabs.model(source))
        let page = try XCTUnwrap(app.pages.agentPage(for: opener, in: space))
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Link</title>")
        defer { server.listener.cancel() }

        func openLink(_ modifiers: NSEvent.ModifierFlags) throws -> TabStateModel {
            let before = Set(space.tabs.models.map(\.id))
            let click = StubPopupNavigationAction(
                url: server.url, navigationType: .linkActivated, modifierFlags: modifiers)
            page.decideLinkPolicy(for: click, in: page.webView) { XCTAssertEqual($0, .cancel) }
            return try XCTUnwrap(space.tabs.models.first { !before.contains($0.id) })
        }

        let background = try openLink(.command)
        XCTAssertEqual(background.placement, .agent)
        XCTAssertEqual(background.agentID, agent)
        XCTAssertEqual(app.browser.selectedTabID(in: space.id), mine)

        let foreground = try openLink([.command, .shift])
        XCTAssertEqual(foreground.placement, .agent)
        XCTAssertEqual(foreground.agentID, agent)
        XCTAssertEqual(app.browser.selectedTabID(in: space.id), foreground.id)

        XCTAssertTrue(app.browser.keepAgentTab(source, in: space.id))
        let personal = try openLink(.command)
        XCTAssertTrue(personal.placement.isPersons)
        XCTAssertNil(personal.agentID)
    }

    // MARK: - Actions - Locked Spaces

    /// A Space that locks takes its tabs out of every listing and refuses
    /// every way to read or act on one, whichever ID the agent kept.
    func testTheBridgeRefusesEveryToolOnALockedSpacesTab() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let tabID = try Self.openTab("https://locked.ohm.test/", in: space, of: app.browser)
        let listed = await bridge.listTabs(includePrivate: true)
        XCTAssertTrue(listed.contains { $0.id == tabID })

        app.browser.setSpaceLock(true, in: space.id)

        await assertOutOfReach(tabID, of: bridge)
        let spaces = await bridge.listSpaces()
        XCTAssertFalse(spaces.contains { $0.id == space.id })
        let before = space.tabs.models.map(\.id)
        await assertRefused("openTab") {
            _ = try await bridge.openTab(url: try Self.url("https://opened.ohm.test/"), background: false)
        }
        XCTAssertEqual(space.tabs.models.map(\.id), before)
    }

    /// Another device that names a locked Space's tab, by its ID or the start of one, hears that the Space is out of
    /// reach. A tab it may use, or one that isn't there, isn't called that.
    func testARemoteCallOnALockedSpacesTabIsRestrictedHoweverItIsNamed() throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let tabID = try Self.openTab("https://locked.ohm.test/", in: space, of: app.browser)
        let names = [tabID.uuidString, tabID.uuidString.lowercased(), String(tabID.uuidString.prefix(8))]
        func isRestricted(_ name: String) -> Bool {
            OhmMacDeviceLinkHost.isRestricted(tab: name, in: app.browser.core, spaceAccess: app.spaceAccess)
        }
        for name in names { XCTAssertFalse(isRestricted(name), name) }

        app.browser.setSpaceLock(true, in: space.id)

        for name in names { XCTAssertTrue(isRestricted(name), name) }
        XCTAssertFalse(isRestricted(UUID().uuidString))
    }

    /// Another device lists and reaches the tabs the Mac shares with it, and no other: not one an agent keeps apart, its
    /// own included. A page it opens is the person's, behind what they look at, so it can go on using it.
    func testAnotherDeviceReachesOnlyTheTabsTheMacShares() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Opened</title><main><p>Hello.</p></main>")
        defer { server.listener.cancel() }
        let device = UUID()
        let bridge = OhmOhmBrowserBridge(
            application: app, agentClient: "ohm-device-link", agentID: device,
            keepsBackgroundAgentTabs: true)
        let dispatcher = AgentToolDispatcher(bridge: bridge, remote: AgentRemoteServing(linkToShare: { $0 }))
        let policy = AgentPolicyContext(permissions: { AgentPermissions(mode: .handsFree) })
        func call(_ tool: String, _ arguments: [String: Any] = [:]) async -> AgentToolResult {
            let toolCall = AgentToolCall(name: tool, argumentsJSON: OhmJSON.string(arguments))
            return AgentToolCatalog.replOnlyToolNames.contains(tool)
                ? await dispatcher.dispatchFromREPL(toolCall, context: policy)
                : await dispatcher.dispatch(toolCall, context: policy)
        }
        func listed() async throws -> Set<String> {
            let json = await call("browser_tabs").contentJSON
            let tabs = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
            return Set(try XCTUnwrap(tabs, json).compactMap { $0["id"] as? String })
        }
        func shared() -> Set<String> {
            Set(
                OhmMacDeviceLinkHost.shareableTabs(in: app.browser, spaceAccess: app.spaceAccess).map(\.id.uuidString))
        }
        let shownID = try Self.openTab("https://shown.ohm.test/", in: space, of: app.browser)
        for agent in [device, UUID()] {
            let hidden = try XCTUnwrap(
                app.browser.openAgentTab(try Self.url("https://agent.ohm.test/"), for: agent, in: space.id))
            let tabs = try await listed()
            XCTAssertEqual(tabs, shared())
            XCTAssertTrue(tabs.contains(shownID.uuidString))
            for name in [hidden.uuidString, String(hidden.uuidString.prefix(8))] {
                let answer = await call("browser_snapshot", ["tabID": name])
                XCTAssertTrue(answer.isError, answer.contentJSON)
            }
        }

        let sameURLHidden = try XCTUnwrap(app.browser.openAgentTab(server.url, for: device, in: space.id))
        let opened = await call("browser_open", ["url": server.url.absoluteString, "returnSnapshot": false])
        XCTAssertFalse(opened.isError, opened.contentJSON)
        let id = try XCTUnwrap(OhmJSON.parseObject(opened.contentJSON)?["id"] as? String)
        XCTAssertNotEqual(id, sameURLHidden.uuidString)
        XCTAssertEqual(space.tabs.model(sameURLHidden)?.placement, .agent)
        XCTAssertEqual(app.browser.selectedTabID(in: space.id), shownID)
        let tabs = try await listed()
        XCTAssertTrue(tabs.contains(id))
        XCTAssertFalse(tabs.contains(sameURLHidden.uuidString))
        XCTAssertEqual(tabs, shared())
        let read = await call("browser_read", ["tabID": id])
        XCTAssertTrue(read.contentJSON.contains("Hello."), read.contentJSON)
    }

    /// A chat that runs on another Mac works in the tab attached here, where it is signed in. That Mac knows whose it is
    /// by the link alone, and opens no page of its own when the tab can't be reached.
    func testAChatOnAnotherMacUsesTheAttachedTabWhereItIsSignedIn() async throws {
        let (book, mini) = (try LinkedMac(), try LinkedMac())
        defer { for mac in [book, mini] { mac.remove() } }
        try await LinkedMac.link(book, mini)
        let server = try await OhmHiddenCopyTests.Server(
            html: """
                <title>App Store Connect</title><main><p>Build 42 is Ready to Submit.</p><button>Submit</button></main>
                """)
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(book.app.browser.shownSpace)
        let tabID = try Self.openTab(server.url.absoluteString, in: space, of: book.app.browser)
        let reader = OhmOhmBrowserBridge(application: book.app)
        _ = try await reader.readPage(tabID: tabID)
        reader.release()
        let page = BrowserAskPageContext(
            link: book.app.browser.core.linkToCopy(server.url, title: "App Store Connect"), title: "App Store Connect",
            tabID: tabID, spaceID: space.id)
        let miniTabs = mini.app.browser.spaceModels.flatMap(\.tabs.models).map(\.id)

        // The message, from the composer's backend on one Mac to the chat on the other.
        let asked = BrowserAskTurnRequest(
            threadID: UUID(), turnID: UUID(), prompt: "What does it say?", steer: false, providerID: nil, modelID: nil,
            effortID: nil, workspacePath: nil, clearWorkspace: false, hostDeviceID: mini.id, remoteSessionID: nil,
            page: page)
        for await event in OhmRemoteAskBackend(bridge: book.bridge).run(asked) {
            if case .remoteSession = event { break }
            if case .failed(let message) = event { return XCTFail(message) }
        }
        let run = try XCTUnwrap(mini.backend.requests.first)
        let attached = try XCTUnwrap(run.page?.peerTabs?.first)
        XCTAssertEqual([attached.id, attached.macID], [tabID, book.id])
        XCTAssertEqual(attached.excerpt?.contains("Build 42 is Ready to Submit."), true)
        let kept = try JSONEncoder().encode(XCTUnwrap(run.page))
        XCTAssertFalse(String(decoding: kept, as: UTF8.self).contains("Build 42"), "What it said isn't kept on disk.")

        // The agent there, whose own Mac shows a Start Page.
        let hand = OhmOhmBrowserBridge(application: mini.app, agentID: asked.threadID)
        hand.link = mini.bridge
        defer { hand.release() }
        let dispatcher = AgentToolDispatcher(bridge: hand)
        await dispatcher.resetScopeForNewRun(personRequest: run.personRequest)
        await dispatcher.setPeerTabs(OhmMacAskBackend.peerTabs(for: run, takenOut: []))
        let policy = AgentPolicyContext(
            approvalHandler: { _ in true }, permissions: { AgentPermissions(mode: .handsFree) })
        func call(_ tool: String, _ arguments: [String: Any] = [:]) async -> AgentToolResult {
            let toolCall = AgentToolCall(name: tool, argumentsJSON: OhmJSON.string(arguments))
            return AgentToolCatalog.replOnlyToolNames.contains(tool)
                ? await dispatcher.dispatchFromREPL(toolCall, context: policy)
                : await dispatcher.dispatch(toolCall, context: policy)
        }
        let read = await call("browser_read")
        XCTAssertFalse(read.isError, read.contentJSON)
        XCTAssertTrue(read.contentJSON.contains("Build 42 is Ready to Submit."), read.contentJSON)
        let outline = await call("browser_snapshot", ["tabID": tabID.uuidString])
        XCTAssertTrue(outline.contentJSON.contains("Submit"), outline.contentJSON)
        let shot = await call("browser_screenshot")
        XCTAssertTrue(shot.contentJSON.contains("base64"), String(shot.contentJSON.prefix(300)))
        let pressed = await call("browser_act", ["action": "hover", "role": "button", "name": "Submit"])
        XCTAssertFalse(pressed.isError, pressed.contentJSON)

        // Its Space locks, then its Mac goes away. Neither has the chat's Mac open the page itself.
        book.app.browser.setSpaceLock(true, in: space.id)
        let offered = await OhmMacDeviceLinkHost.attachedTabs(of: page, in: book.app)
        XCTAssertTrue(offered.isEmpty)
        let locked = await call("browser_read")
        XCTAssertTrue(locked.isError)
        XCTAssertTrue(
            locked.contentJSON.contains(BrowserToolsLinkCapability.restrictedSpaceMessage), locked.contentJSON)
        book.app.browser.setSpaceLock(false, in: space.id)
        await book.host.stop()
        await mini.bridge.closeAll()
        for tool in ["browser_read", "browser_copy"] {
            let away = await call(tool)
            XCTAssertTrue(away.isError, away.contentJSON)
            XCTAssertTrue(away.contentJSON.contains("when the message was sent"), away.contentJSON)
        }
        mini.bridge.detach(book.id)
        let unlinked = await call("browser_read")
        XCTAssertTrue(unlinked.isError)
        XCTAssertEqual(mini.app.browser.spaceModels.flatMap(\.tabs.models).map(\.id), miniTabs)
        XCTAssertTrue(hand.hiddenCopies.ids.isEmpty)
    }

    /// Linked devices with approval access hand off attached tabs (Macs live, iPhone/iPad snapshot-only), and nothing of
    /// a private window ever leaves.
    func testAttachedTabsComeOnlyFromALinkedMacAndNeverFromAPrivateWindow() async throws {
        let tab = try XCTUnwrap(RemoteChatAttachedTab(tabID: UUID(), url: "https://a.ohm.test/", title: "A"))
        func peer(_ kind: DeviceKind, _ scope: DeviceLinkScope) -> PeerContext {
            PeerContext(
                peerID: UUID(), peerName: "Sender", peerKind: kind, publicKeyFingerprint: "key", effectiveScope: scope)
        }
        let mac = peer(.macBook, .approve)
        let macTabs = OhmMacDeviceLinkHost.peerTabs([tab], from: mac)
        XCTAssertEqual(macTabs.map(\.macID), [mac.peerID])
        XCTAssertEqual(macTabs.map(\.isLive), [true])
        let phone = peer(.iPhone, .approve)
        let phoneTabs = OhmMacDeviceLinkHost.peerTabs([tab], from: phone)
        XCTAssertEqual(phoneTabs.map(\.macID), [phone.peerID])
        XCTAssertEqual(phoneTabs.map(\.isLive), [false])
        for sender in [nil, peer(.macBook, .tabsOnly), peer(.iPhone, .tabsOnly)] {
            XCTAssertTrue(OhmMacDeviceLinkHost.peerTabs([tab], from: sender).isEmpty)
        }

        let app = try BrowserMacApplication()
        try await withPrivateSpace(in: app) { space in
            let id = try Self.openTab("https://secret.ohm.test/", in: space, of: app.privateBrowser)
            let page = BrowserAskPageContext(
                link: nil, title: "", sources: [.init(id: id, address: "https://secret.ohm.test/", title: "Secret")])
            let offered = await OhmMacDeviceLinkHost.attachedTabs(of: page, in: app)
            XCTAssertTrue(offered.isEmpty)
        }
    }

    func testCompactPreviewReceivesItsPictureAfterNavigationHasFinished() async throws {
        let mac = try LinkedMac()
        defer { mac.remove() }
        let app = mac.app
        let id = mac.ask.startThread(in: nil).id
        mac.ask.send("Read the page", in: id)
        await mac.backend.waitForRun()
        defer { mac.ask.stop(id) }

        let server = try await OhmHiddenCopyTests.Server(html: "<title>Report</title><p>Results</p>")
        defer { server.listener.cancel() }
        let tabID = try XCTUnwrap(app.browser.openNewTab())
        let hand = OhmOhmBrowserBridge(application: app, agentID: id)
        defer { hand.release() }
        var activity: [Set<UUID>] = []
        hand.onWork = { mac.backend.emit(.previewTabs([$0])) }
        hand.onActivePageTabs = { tabs in
            activity.append(tabs)
            mac.backend.emit(.activePageTabs(tabs))
        }
        _ = try await hand.navigate(tabID: tabID, action: "goto", url: server.url)
        XCTAssertEqual(activity, [[tabID], []])
        try await waitUntil("the idle page in the chat") {
            mac.ask.previewTabIDs[id] == [tabID] && mac.ask.activePageTabIDs[id] == nil
        }

        // Reopen the chat after the tool returned, with the page no longer beside it.
        _ = app.browser.openNewTab()
        let model = BrowserRootModel(
            browser: app.browser, pages: app.pages, chrome: BrowserChromeState(), spaceAccess: app.spaceAccess,
            windowState: nil, startupBehavior: .lastActiveTab)
        let thread = try XCTUnwrap(mac.ask.thread(id))
        let items = model.agentPreviews(of: thread, in: mac.ask)
        let item = try XCTUnwrap(OrbitAskPageCards.compactItem(in: items, for: thread, ask: mac.ask, model: model))
        XCTAssertEqual(item.id, tabID.uuidString)
        XCTAssertFalse(item.isWorking(for: thread, in: mac.ask))
        guard case .page(let page) = item else { return XCTFail("Expected a page") }

        var picture: CGImage?
        let preview = OrbitAskPagePicture(
            picture: Binding(get: { picture }, set: { picture = $0 }), model: model, entry: (page.tab, page.space),
            isWatched: true, room: CGSize(width: 84, height: 52), isLive: false)
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: preview)
        try await waitUntil("the idle card's initial picture") { picture != nil }
    }

    /// A Start Page has nothing to watch, so it is neither noted as worked in, listed for a linked device, nor opened.
    /// A page behind it is, and its picture shows it.
    func testAStartPageIsNeverALivePage() async throws {
        let (book, mini) = (try LinkedMac(), try LinkedMac())
        defer { for mac in [book, mini] { mac.remove() } }
        try await LinkedMac.link(book, mini)
        let server = try await OhmHiddenCopyTests.Server(
            html: "<title>Report</title><style>html{background:linear-gradient(red,blue);height:100%}</style>")
        defer { server.listener.cancel() }
        let browser = mini.app.browser
        let space = try XCTUnwrap(browser.shownSpace)
        let pageID = try Self.openTab(server.url.absoluteString, in: space, of: browser, selecting: false)
        let startID = try XCTUnwrap(space.tabs.models.first(where: \.isStartPage)?.id ?? browser.openNewTab())
        XCTAssertEqual(space.tabs.model(startID)?.isStartPage, true)

        let chat = mini.ask.startThread(in: nil)
        mini.ask.send("Look", in: chat.id)
        await mini.backend.waitForRun()
        let hand = OhmOhmBrowserBridge(application: mini.app, agentID: chat.id)
        defer { hand.release() }
        var worked: [UUID] = []
        hand.onWork = { worked.append($0) }
        _ = try? await hand.readPage(tabID: startID)
        _ = try await hand.readPage(tabID: pageID)
        XCTAssertEqual(Set(worked), [pageID])

        // An earlier Ohm may have noted one.
        mini.backend.emit(.previewTabs([startID, pageID]))
        while mini.ask.previewTabIDs[chat.id] == nil { try await Task.sleep(for: .milliseconds(10)) }
        let surfaces = try await book.bridge.remoteSurfaces(chatID: chat.id, on: mini.id)
        XCTAssertEqual(surfaces.map(\.id), [pageID])
        XCTAssertEqual(surfaces.first?.isWorking, false)
        mini.backend.emit(.activePageTabs([pageID]))
        try await waitUntil("the page is in use") { mini.ask.activePageTabIDs[chat.id] == [pageID] }
        let active = try await book.bridge.remoteSurfaces(chatID: chat.id, on: mini.id)
        XCTAssertEqual(active.first?.isWorking, true)
        mini.backend.emit(.activePageTabs([]))
        let picture = try XCTUnwrap(surfaces.first?.previewJPEG.flatMap(NSBitmapImageRep.init(data:)))
        let (top, bottom) = (
            try XCTUnwrap(picture.colorAt(x: picture.pixelsWide / 2, y: 4)),
            try XCTUnwrap(picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh - 5))
        )
        XCTAssertGreaterThan(top.redComponent, top.blueComponent)
        XCTAssertGreaterThan(bottom.blueComponent, bottom.redComponent)

        func open(_ id: UUID) async throws -> TakeoverOpenResponse {
            try await DeviceLinkClient(session: book.bridge.link(with: mini.id)).openTakeover(
                TakeoverOpenRequest(
                    target: .surface(chatID: chat.id, surfaceID: id), viewportWidth: 640, viewportHeight: 400))
        }
        do {
            _ = try await open(startID)
            XCTFail("A Start Page opened")
        } catch {}
        let opened = try await open(pageID)
        XCTAssertEqual(opened.title, "Report")
        await mini.host.stop()
    }

    /// A tab keeps its ID in another Space, where a picture taken of it before has no place.
    func testAPreviewStaysInTheSpaceItWasTakenIn() async throws {
        let (book, mini) = (try LinkedMac(), try LinkedMac())
        defer { for mac in [book, mini] { mac.remove() } }
        try await LinkedMac.link(book, mini)
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Report</title>")
        defer { server.listener.cancel() }
        let browser = mini.app.browser
        let home = try XCTUnwrap(browser.shownSpace)
        let otherID = UUID()
        try browser.addSpace(otherID, sharingWith: home.id, shows: false)
        let tabID = try Self.openTab(server.url.absoluteString, in: home, of: browser, selecting: false)
        let chat = mini.ask.startThread(in: nil)
        mini.ask.send("Look", in: chat.id)
        await mini.backend.waitForRun()
        let hand = OhmOhmBrowserBridge(application: mini.app, agentID: chat.id)
        defer { hand.release() }
        _ = try await hand.readPage(tabID: tabID)
        mini.backend.emit(.previewTabs([tabID]))
        while mini.ask.previewTabIDs[chat.id] == nil { try await Task.sleep(for: .milliseconds(10)) }

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        mini.host.takeover.takePreview = { _ in jpeg }
        let stayed = try await book.bridge.remoteSurfaces(chatID: chat.id, on: mini.id)
        XCTAssertEqual(stayed.map(\.previewJPEG), [jpeg])

        // One that is watched goes out until its tab moves too.
        let previews = try await book.bridge.subscribePreviewEvents(on: mini.id)
        let received = Mutex(0)
        let reader = Task { for await _ in previews { received.withLock { $0 += 1 } } }
        defer { reader.cancel() }
        let isWatching = try await book.bridge.watchPreviews(
            .init(chatID: chat.id, entries: [.init(surfaceID: tabID, pixelWidth: 256, pixelHeight: 160)]), on: mini.id)
        XCTAssertTrue(isWatching)
        try await waitUntil("the first watched picture") { received.withLock { $0 } == 1 }

        let page = try XCTUnwrap(mini.app.pages.residentPage(ofTab: tabID))
        mini.host.takeover.takePreview = { _ in
            XCTAssertTrue(browser.moveTab(tabID, from: home.id, into: otherID))
            return jpeg
        }
        let moved = try await book.bridge.remoteSurfaces(chatID: chat.id, on: mini.id)
        XCTAssertEqual(moved.map(\.id), [tabID])
        XCTAssertEqual(moved.map(\.previewJPEG), [nil])
        _ = try? await page.webView.callAsyncJavaScript("document.body.style.background = 'red'", contentWorld: .page)
        OhmPagePreviewCoordinator.shared.markPageDirty(page.enginePage.id)
        try await Task.sleep(for: .milliseconds(1_600))
        XCTAssertEqual(received.withLock { $0 }, 1)
        await mini.host.stop()
    }

    /// Each `ohm` command is a connection of its own, and the refs one lists stay good for the next ones until the tab
    /// shows another document. A connection that lasts keeps to its own.
    func testOneShotCommandsShareWhatTheyWereShown() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let server = try await OhmHiddenCopyTests.Server(
            html: """
                <title>Rules</title><h1>Create rule</h1><input name="description" aria-label="Rule name">
                <h2>When</h2><textarea aria-label="Expression"></textarea>
                """)
        defer { server.listener.cancel() }
        let id = try Self.openTab(server.url.absoluteString, in: space, of: app.browser)
        let outlines = OhmOhmBrowserBridge.Outlines()
        let policy = AgentPolicyContext(permissions: { AgentPermissions(mode: .handsFree) })
        func command(_ tool: String, _ arguments: [String: Any]) async throws -> [String: Any] {
            let bridge = OhmOhmBrowserBridge(application: app, agentClient: "ohm-cli", sharing: outlines)
            defer { bridge.release() }
            let answer = await AgentToolDispatcher(bridge: bridge).dispatch(
                AgentToolCall(
                    name: tool,
                    argumentsJSON: OhmJSON.string(arguments.merging(["tabID": id.uuidString]) { $1 })),
                context: policy)
            XCTAssertFalse(answer.isError, answer.contentJSON)
            return try XCTUnwrap(OhmJSON.parseObject(answer.contentJSON))
        }
        let shown = try await command("browser_snapshot", ["interactiveOnly": false])
        let tree = try XCTUnwrap(shown["tree"] as? String)
        for (name, text) in [("Rule name", "Cache pages"), ("Expression", "(http.host)")] {
            let ref = try XCTUnwrap(Self.ref(of: name, in: tree), tree)
            let filled = try await command("browser_act", ["ref": ref, "action": "fill", "text": text])
            let diff = try XCTUnwrap(filled["diff"] as? String, "\(filled)")
            XCTAssertEqual(diff.split(separator: "\n").count, 2, diff)
            XCTAssertTrue(diff.contains("+ [\(ref)] textbox \"\(name)\" value=\"\(text)\""), diff)
        }

        let reader = OhmOhmBrowserBridge(application: app, agentClient: "ohm-cli", sharing: outlines)
        defer { reader.release() }
        let lasting = OhmOhmBrowserBridge(application: app)
        let kept = await reader.cachedSnapshot(for: id)
        XCTAssertEqual(kept?.interactiveOnly, false)
        let own = await lasting.cachedSnapshot(for: id)
        XCTAssertNil(own)
        let page = try reader.page(id)
        let document = page.committedNavigationCount
        page.webView.reload()
        try await waitUntil("the reload") { page.committedNavigationCount > document }
        let left = await reader.cachedSnapshot(for: id)
        XCTAssertNil(left)
    }

    /// Keys left when a call is cancelled are never pressed, by the engine or by a script in its place.
    func testCancellingAPressLeavesTheOtherKeysUnpressed() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let (tabID, page) = try await signInPage(in: space, of: app)
        let outline = try await bridge.snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
            .tree
        let email = try XCTUnwrap(Self.ref(of: "Email", in: outline), outline)
        _ = try await page.webView.evaluateJavaScript(
            "window.pressed = 0; addEventListener('keydown', () => { window.pressed += 1; }, true); 0")
        func pressed() async throws -> Int {
            try await page.webView.evaluateJavaScript("window.pressed") as? Int ?? 0
        }
        let keys = Array(repeating: "a", count: 60).joined(separator: " ")
        let press = Task { try await bridge.act(tabID: tabID, ref: email, action: "press", text: keys) }
        try await waitUntil("the first keys") { try await pressed() > 0 }
        press.cancel()
        do {
            let result = try await press.value
            XCTFail("A cancelled press should throw: \(result)")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        try await Task.sleep(for: .milliseconds(200))
        let count = try await pressed()
        XCTAssertLessThan(count, 60)
        try await Task.sleep(for: .milliseconds(300))
        let later = try await pressed()
        XCTAssertEqual(later, count)
    }

    // MARK: - Actions - Pages taken out

    /// A tab the person took out of the chat leaves every listing and refuses every tool, until it is back.
    func testTheBridgeRefusesEveryToolOnATabTakenOutOfTheChat() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let tabID = try Self.openTab("https://out.ohm.test/", in: space, of: app.browser)
        app.browser.selectTab(try Self.openTab("https://in.ohm.test/", in: space, of: app.browser))
        let bridge = OhmOhmBrowserBridge(application: app).hand(for: UUID())
        var takenOut: Set<UUID> = [tabID]
        bridge.takenOut = { takenOut }

        await assertOutOfReach(tabID, of: bridge)

        takenOut = []
        let listed = await bridge.listTabs(includePrivate: false).map(\.id)
        XCTAssertTrue(listed.contains(tabID))
    }

    /// What a step was already reading of the page as the person took it out never reaches the agent.
    func testAStepUnderWayAsItsTabIsTakenOutAnswersNothingOfIt() async throws {
        let app = try BrowserMacApplication()
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Opened</title><p>Private words</p>")
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let bridge = OhmOhmBrowserBridge(application: app).hand(for: UUID())
        var takenOut: Set<UUID> = []
        bridge.takenOut = { takenOut }
        let tabID = try await bridge.openTab(url: server.url, background: true).id
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        await dispatcher.resetScopeForNewRun(personWords: "", personRequest: "", attachedTabs: [tabID])
        await dispatcher.startDriving(attachedTabs: 1)
        let script =
            "document.title = 'Running'; await new Promise((r) => setTimeout(r, 2000)); return document.body.innerText"
        let call = AgentToolCall(
            name: "browser_evaluate",
            argumentsJSON: OhmJSON.string(["tabID": tabID.uuidString, "expression": script]))
        let context = AgentPolicyContext(
            trustDialMode: .ask, approvalHandler: { _ in true }, permissions: { AgentPermissions(mode: .handsFree) })

        let whole = await dispatcher.dispatchFromREPL(call, context: context)
        XCTAssertTrue(whole.contentJSON.contains("Private words"), whole.contentJSON)

        let reset = try await bridge.evaluateScript(tabID: tabID, expression: "document.title = 'Waiting'")
        XCTAssertTrue(reset.contains("Waiting"))
        try await waitUntil("the title to change back") { space.tabs.model(tabID)?.displayTitle == "Waiting" }
        let running = Task { await dispatcher.dispatchFromREPL(call, context: context) }
        try await waitUntil("the script to start") { space.tabs.model(tabID)?.displayTitle == "Running" }
        takenOut = [tabID]
        let refused = await running.value
        XCTAssertTrue(refused.isError)
        XCTAssertFalse(refused.contentJSON.contains("Private words"), refused.contentJSON)
        XCTAssertTrue(refused.contentJSON.contains("You took this page out of the chat."), refused.contentJSON)
    }

    // MARK: - Actions - Private windows

    /// A private window's tab is never listed, even to an agent that asks for
    /// private ones, and refuses every way to read or act on it.
    func testTheBridgeRefusesEveryToolOnAPrivateWindowsTab() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        try await withPrivateSpace(in: app) { privateSpace in
            let tabID = try Self.openTab("https://private.ohm.test/", in: privateSpace, of: app.privateBrowser)
            await assertOutOfReach(tabID, of: bridge)
            let spaces = await bridge.listSpaces()
            XCTAssertFalse(spaces.contains { $0.id == privateSpace.id })
            let before = privateSpace.tabs.models.map(\.id)
            _ = try? await bridge.openTab(url: try Self.url("https://opened.ohm.test/"), background: false)
            XCTAssertEqual(
                privateSpace.tabs.models.map(\.id), before, "An agent's tab must never open in a private window.")
        }
    }

    // MARK: - Actions - Command line

    /// The `ohm` command reaches the same tabs over its socket: one it can
    /// list and not once its Space locks, and never a private window's.
    func testTheCommandLineReachesNeitherALockedSpaceNorAPrivateWindow() async throws {
        let app = try BrowserMacApplication()
        let (host, socket) = try await commandLine(of: app)
        defer { host.stop() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let tabID = try Self.openTab("https://locked.ohm.test/", in: space, of: app.browser)
        try await withPrivateSpace(in: app) { privateSpace in
            let privateTabID = try Self.openTab("https://private.ohm.test/", in: privateSpace, of: app.privateBrowser)
            let open = try await Self.callOhm(socket, "browser_tabs")
            XCTAssertTrue(open.contains(tabID.uuidString))
            XCTAssertFalse(open.contains(privateTabID.uuidString))

            app.browser.setSpaceLock(true, in: space.id)
            let locked = try await Self.callOhm(socket, "browser_tabs")
            XCTAssertFalse(locked.contains(tabID.uuidString))
            let spaces = try await Self.callOhm(socket, "browser_repl", ["code": "await spaces({})"])
            XCTAssertFalse(spaces.contains(space.id.uuidString))
            for refused in [tabID, privateTabID] {
                for tool in ["browser_snapshot", "browser_read", "browser_screenshot", "browser_login"] {
                    await assertRefused("\(tool) on \(refused)") {
                        _ = try await Self.callOhm(socket, tool, ["tabID": refused.uuidString])
                    }
                }
                for helper in ["console", "network"] {
                    let arg = OhmJSON.string(["tabID": refused.uuidString])
                    await assertRefused("\(helper) on \(refused)") {
                        _ = try await Self.callOhm(socket, "browser_repl", ["code": "await \(helper)(\(arg))"])
                    }
                }
                _ = try? await Self.callOhm(socket, "browser_close", ["tabID": refused.uuidString])
            }
            XCTAssertNotNil(space.tabs.model(tabID))
            XCTAssertNotNil(privateSpace.tabs.model(privateTabID))
        }
    }

    func testNeverKeepsDisconnectedTabsWhilePressureUnloadsTheirPages() async throws {
        let app = try BrowserMacApplication()
        app.ohm.activate()
        let defaults = try tabPreferences(for: app)
        defaults.set(AgentTabLifetime.never.rawValue, forKey: AgentTabLifetime.storageKey)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Restored</title>")
        defer { server.listener.cancel() }
        let active = OhmOhmBrowserBridge(application: app, agentClient: "ohm-cli")
        defer { active.endConnection() }
        active.renderingHoldIdleTimeout = .zero
        let working = try await active.openTab(url: server.url, background: true)
        try await waitUntil { !active.hasResidencyHold(for: working.id) }
        let original = try XCTUnwrap(app.pages.residentPage(ofTab: working.id)?.corePage.id)

        var idle: [UUID] = []
        for _ in 0..<16 {
            let bridge = OhmOhmBrowserBridge(application: app, agentClient: "ohm-cli")
            let opened = try await bridge.openTab(url: server.url, background: true)
            idle.append(opened.id)
            XCTAssertNotNil(bridge.observed[opened.id])
            bridge.endConnection()
            XCTAssertNil(bridge.observed[opened.id])
        }
        // The live page budget already reclaimed some of the finished agents' pages.
        let warm = idle.filter { app.pages.residentPage(ofTab: $0) != nil }
        XCTAssertLessThan(warm.count, idle.count)
        XCTAssertFalse(warm.isEmpty)
        OhmOhmBrowserBridge.reapAgentTabsUnderPressure(in: app)
        _ = try app.browser.core.send(ReportMemoryPressure(level: .critical))
        XCTAssertEqual(app.pages.residentPage(ofTab: working.id)?.corePage.id, original)
        for id in idle {
            XCTAssertEqual(space.tabs.model(id)?.placement, .agent)
            XCTAssertNil(app.pages.residentPage(ofTab: id))
        }

        let first = try XCTUnwrap(idle.first)
        app.browser.selectTab(first)
        app.pages.select()
        try await waitUntil("the unloaded agent tab to reload") {
            app.pages.activePage?.live.title == "Restored"
                && app.pages.activePage?.live.url == server.url.absoluteString
        }
    }

    func testDisconnectedAgentReleasesItsHoldsAndItsTabsKeepTheirOriginalIdleTime() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = AgentTabLifetime.storageKey
        XCTAssertEqual(AgentTabLifetime.current(in: defaults).delay, .seconds(900))
        defaults.set(AgentTabLifetime.oneHour.rawValue, forKey: key)
        XCTAssertEqual(AgentTabLifetime.current(in: try XCTUnwrap(UserDefaults(suiteName: suite))), .oneHour)

        let app = try BrowserMacApplication()
        var now = ContinuousClock.now
        app.agentTabCleanup = AgentTabCleanup(application: app, defaults: defaults, now: { now })
        let space = try XCTUnwrap(app.browser.shownSpace)
        let owner = UUID()
        let tab = try XCTUnwrap(app.browser.openAgentTab(try Self.url("about:blank"), for: owner, in: space.id))
        weak var released: OhmOhmBrowserBridge?
        do {
            let bridge = OhmOhmBrowserBridge(application: app, agentClient: "ohm-cli", agentID: owner)
            released = bridge
            _ = try bridge.page(tab)
            XCTAssertTrue(bridge.hasRenderingHold(for: tab))
            bridge.endConnection()
            XCTAssertFalse(bridge.hasRenderingHold(for: tab))
            XCTAssertFalse(bridge.hasResidencyHold(for: tab))
        }
        XCTAssertNil(released)
        XCTAssertNotNil(space.tabs.model(tab))
        now += .seconds(360)
        defaults.set(AgentTabLifetime.never.rawValue, forKey: key)
        XCTAssertNotNil(space.tabs.model(tab))
        defaults.set(AgentTabLifetime.fifteenMinutes.rawValue, forKey: key)
        XCTAssertNotNil(space.tabs.model(tab))
        defaults.set(AgentTabLifetime.fiveMinutes.rawValue, forKey: key)
        XCTAssertNil(space.tabs.model(tab), "The tab has already been idle for six minutes")
    }

    func testNeverCancelsAnExistingDeadlineAndKeepsNewlyIdleTabsUntilTheSettingChanges() async throws {
        let app = try BrowserMacApplication()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = ContinuousClock.now
        var wake: CheckedContinuation<Void, Never>?
        var woke = false
        app.agentTabCleanup = AgentTabCleanup(
            application: app, defaults: defaults, now: { start },
            sleepUntil: { deadline in
                if woke {
                    XCTAssertEqual(deadline - start, .seconds(3600))
                    return
                }
                XCTAssertEqual(deadline - start, .seconds(900))
                await withCheckedContinuation { wake = $0 }
                woke = true
            })
        let space = try XCTUnwrap(app.browser.shownSpace)
        let page = try Self.url("about:blank")
        let first = UUID()
        let tab = try XCTUnwrap(app.browser.openAgentTab(page, for: first, in: space.id))
        app.agentTabCleanup.finished(first)
        try await waitUntil { wake != nil }
        defaults.set(AgentTabLifetime.never.rawValue, forKey: AgentTabLifetime.storageKey)
        let second = UUID()
        let other = try XCTUnwrap(app.browser.openAgentTab(page, for: second, in: space.id))
        app.agentTabCleanup.finished(second)
        wake?.resume()
        try await waitUntil { woke }
        XCTAssertNotNil(space.tabs.model(tab))
        XCTAssertNotNil(space.tabs.model(other))
        defaults.set(AgentTabLifetime.oneHour.rawValue, forKey: AgentTabLifetime.storageKey)
        try await waitUntil { space.tabs.model(tab) == nil && space.tabs.model(other) == nil }
    }

    func testOverlappingCommandsShareOneDeadlineAndRespectExplicitlyKeptTabs() throws {
        let app = try BrowserMacApplication()
        let defaults = try tabPreferences(for: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let owner = UUID()
        let page = try Self.url("about:blank")
        let first = OhmOhmBrowserBridge(application: app, agentID: owner, keepsBackgroundAgentTabs: true)
        let kept = try XCTUnwrap(app.browser.openAgentTab(page, for: owner, in: space.id))
        let idle = try XCTUnwrap(app.browser.openAgentTab(page, for: owner, in: space.id))
        first.keepWarm([kept])
        first.endConnection()
        let second = OhmOhmBrowserBridge(application: app, agentID: owner, keepsBackgroundAgentTabs: true)
        let third = OhmOhmBrowserBridge(application: app, agentID: owner, keepsBackgroundAgentTabs: true)
        defaults.set(AgentTabLifetime.immediately.rawValue, forKey: AgentTabLifetime.storageKey)
        second.endConnection()
        XCTAssertNotNil(space.tabs.model(idle))
        third.endConnection()
        XCTAssertNil(space.tabs.model(idle))
        XCTAssertEqual(space.tabs.model(kept)?.agentID, owner)
        XCTAssertTrue(app.browser.closeAgentTabs(of: owner, keepingShown: false))
        XCTAssertNil(space.tabs.model(kept))
    }

    /// One-shot commands share background tabs. A lasting connection owns its own tabs,
    /// and disconnecting closes the unseen ones without giving the others to the person.
    func testATabOneCommandOpensIsThereForTheNextAndALastingAgentLeavesItsOwn() async throws {
        let app = try BrowserMacApplication()
        let defaults = try tabPreferences(for: app)
        let (host, socket) = try await commandLine(of: app)
        defer { host.stop() }
        let client = OhmSocketClient(target: OhmLiveTarget(socketPath: socket.path), timeoutSeconds: 20)
        func ohm(_ tool: String, _ arguments: [String: any Sendable] = [:]) async throws -> String {
            try await Self.callOhm(socket, tool, arguments)
        }
        let server = try await OhmHiddenCopyTests.Server(
            html:
                "<title>Opened</title><main><p>Hello.</p><button onclick=\"document.title='Pressed'\">More</button></main>"
        )
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let known = Set(space.tabs.models.map(\.id))
        let opened = { space.tabs.models.filter { !known.contains($0.id) } }

        _ = try await ohm("browser_open", ["url": server.url.absoluteString, "returnSnapshot": false])
        let tab = try XCTUnwrap(opened().first)
        let cli = try XCTUnwrap(tab.agentID)
        XCTAssertEqual(tab.placement, .agent)
        let id = tab.id.uuidString
        let tabs = try await ohm("browser_tabs")
        XCTAssertTrue(tabs.contains(id))
        let outline = try await ohm("browser_snapshot", ["tabID": id])
        XCTAssertTrue(outline.contains("More"), outline)
        _ = try await ohm("browser_act", ["tabID": id, "ref": "e1", "action": "click"])
        let title = try await Self.callOhm(
            socket, "browser_repl",
            ["code": "await evaluate(\(OhmJSON.string(["tabID": id, "query": "title"])))"])
        XCTAssertTrue(title.contains("Pressed"), title)
        let picture = try await ohm("browser_screenshot", ["tabID": id])
        XCTAssertTrue(picture.contains("base64"))

        // Background opens reuse an existing tab at the same URL. Borrow a different page.
        let address = server.url.absoluteString
        let read = try await ohm(
            "browser_repl", ["code": "await withTab('\(address)/borrowed', (p) => p.title())"])
        XCTAssertTrue(read.contains("Opened"), read)
        XCTAssertEqual(opened().map(\.id), [tab.id], "A script's borrowed tab goes with it")
        XCTAssertEqual(tab.agentID, cli)
        _ = try await ohm("browser_repl", ["code": "(await openBackgroundTab('\(address)/script')).id"])
        XCTAssertEqual(opened().map(\.agentID), [cli, cli])
        XCTAssertEqual(opened().map(\.placement), [.agent, .agent])
        _ = try await ohm("browser_close", ["tabID": id])
        XCTAssertFalse(opened().contains { $0.id == tab.id })

        // Switching to immediate cleanup also retires the previous command's idle tab.
        defaults.set(AgentTabLifetime.immediately.rawValue, forKey: AgentTabLifetime.storageKey)
        try await waitUntil("the command's idle tabs to close") { opened().isEmpty }

        // An agent's lasting connection, as `ohm mcp` holds.
        let left = Set(space.tabs.models.map(\.id))
        let key = try XCTUnwrap(client.resolvedNonce())
        let connection = try XCTUnwrap(OhmMCPStdioBridge.connectUnixSocket(path: socket.path))
        _ = try await rpc(connection, "ohm_auth", ["nonce": key, "clientName": "claude-code"])
        _ = try await rpc(
            connection, "tools/call",
            ["name": "browser_open", "arguments": ["url": server.url.absoluteString, "returnSnapshot": false]])
        let own = try XCTUnwrap(space.tabs.models.first { !left.contains($0.id) })
        XCTAssertFalse(own.placement.isPersons)
        let mine = try await rpc(connection, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
        XCTAssertTrue(mine.contains(own.id.uuidString))
        let others = try await ohm("browser_tabs")
        XCTAssertFalse(others.contains(own.id.uuidString))
        let owner = try XCTUnwrap(own.agentID)
        app.browser.selectTab(own.id)
        _ = try await rpc(
            connection, "tools/call",
            ["name": "browser_open", "arguments": ["url": "\(address)/unseen", "returnSnapshot": false]])
        let unseen = try XCTUnwrap(space.tabs.models.first { $0.agentID == owner && $0.id != own.id })
        Darwin.close(connection)
        try await waitUntil("the unseen tab to close") { space.tabs.model(unseen.id) == nil }
        XCTAssertEqual(Set(space.tabs.models.map(\.id)), left.union([own.id]))
        XCTAssertEqual(space.tabs.model(own.id)?.agentID, owner)
        XCTAssertEqual(space.tabs.model(own.id)?.placement, .agent)
        XCTAssertTrue(app.browser.keepAgentTab(own.id, in: space.id))
        XCTAssertEqual(space.tabs.model(own.id)?.placement, .current)
        XCTAssertNil(space.tabs.model(own.id)?.agentID)

        // Disconnecting during a script closes all its unseen tabs, including the borrowed one.
        let before = Set(space.tabs.models.map(\.id))
        let busy = try XCTUnwrap(OhmMCPStdioBridge.connectUnixSocket(path: socket.path))
        let script = """
            await openBackgroundTab('\(address)/first');
            await withTab('\(address)/borrowed', async () => {
              await openBackgroundTab('\(address)/last');
              await sleep(20000);
            });
            """
        for (id, method, params) in [
            (1, "ohm_auth", ["nonce": key, "clientName": "claude-code"] as [String: Any]),
            (2, "tools/call", ["name": "browser_repl", "arguments": ["code": script]]),
        ] {
            var line = try JSONSerialization.data(
                withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            line.append(0x0A)
            XCTAssertTrue(OhmMCPStdioBridge.writeAll(fd: busy, data: line))
        }
        let scripts = { space.tabs.models.filter { !before.contains($0.id) } }
        try await waitUntil("the script's three tabs") {
            scripts().count == 3 && scripts().allSatisfy { $0.title != "" }
        }
        XCTAssertTrue(scripts().allSatisfy { $0.placement == .agent })
        Darwin.close(busy)
        try await waitUntil("the disconnected script's tabs to close") { scripts().isEmpty }
        XCTAssertEqual(Set(space.tabs.models.map(\.id)), before)
    }

    // MARK: - Actions - Password suggestions

    /// Only the person's own input opens Ohm's password suggestions or answers
    /// them. Ask's click and typing close the suggestions the person opened and
    /// open none of their own; the person's next focus opens them again.
    func testAsksInputNeverOpensPasswordSuggestionsButThePersonsStillDoes() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let (tabID, page) = try await signInPage(in: space, of: app)
        let outline = try await bridge.snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
            .tree
        let password = try XCTUnwrap(Self.ref(of: "Password", in: outline), outline)
        let email = try XCTUnwrap(Self.ref(of: "Email", in: outline), outline)

        // Each is checked on its own: an agent's input closes the suggestions
        // on show, so a later one would hide an earlier one's.
        for (ref, action, text) in [
            (password, "click", nil), (email, "type", "agent@example.com"), (password, "type", "x"),
        ] {
            try await waitUntil("the person's suggestions before \(action)") {
                try await focus("#email", in: page)
                return page.credentialState.fillRequest != nil
            }
            let acted = try await bridge.act(tabID: tabID, ref: ref, action: action, text: text)
            XCTAssertTrue(acted.ok, acted.detail)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(page.credentialState.fillRequest, "Ask's \(action) must not open Ohm's suggestions.")
        }
        let typed = try await page.webView.evaluateJavaScript("document.getElementById('email').value")
        XCTAssertEqual(typed as? String, "agent@example.com")
        try await waitUntil("the person's suggestions after Ask's input") {
            try await focus("#password", in: page)
            return page.credentialState.fillRequest != nil
        }
    }

    /// Stopping the agents ends what one runs and refuses every later command, whatever was allowed before, until the
    /// person lets them continue.
    func testStoppedCommandLineAgentsDoNothingUntilThePersonLetsThemContinue() async throws {
        let app = try BrowserMacApplication()
        let defaults = try tabPreferences(for: app)
        defaults.set(AgentTabLifetime.immediately.rawValue, forKey: AgentTabLifetime.storageKey)
        try await withNormalWindow(in: app) { model in
            model.pages.bindNativeWindow(NSWindow())
            let (host, socket) = try await commandLine(of: app)
            defer { host.stop() }
            func ohm(_ tool: String, _ arguments: [String: any Sendable] = [:]) async -> String {
                do { return try await Self.callOhm(socket, tool, arguments) } catch { return "refused: \(error)" }
            }
            let space = try XCTUnwrap(app.browser.shownSpace)
            let before = space.tabs.models.map(\.id)
            let server = try await OhmHiddenCopyTests.Server(html: "<title>Opened</title><p>Hello.</p>")
            defer { server.listener.cancel() }
            let open = "await openBackgroundTab('\(server.url.absoluteString)');"
            let script = Task { await ohm("browser_repl", ["code": "\(open) await sleep(15000); \(open)"]) }
            try await waitUntil("the script's first tab") { space.tabs.models.count > before.count }

            await host.stopAgents()
            XCTAssertTrue(host.isStopped)
            let ended = await script.value
            XCTAssertTrue(ended.contains("stopped"), ended)
            XCTAssertEqual(space.tabs.models.map(\.id), before)
            for (tool, args) in [("browser_open", ["url": server.url.absoluteString]), ("browser_tabs", [:])] {
                let answer = await ohm(tool, args)
                XCTAssertTrue(answer.contains("stopped"), answer)
            }
            XCTAssertEqual(space.tabs.models.map(\.id), before)

            host.letAgentsContinue()
            XCTAssertFalse(host.isStopped)
            let again = await ohm("browser_tabs")
            XCTAssertFalse(again.contains("stopped"), again)
        }
    }

    /// Stopping the agents takes back at once all that an `ohm exec` run was allowed, and every task it gave.
    func testStoppingCommandLineAgentsEndsTheirRuns() async throws {
        let app = try BrowserMacApplication()
        let (host, socket) = try await commandLine(of: app)
        defer { host.stop() }
        let run = MCPAgentRun(
            title: "Run", providerID: "codex", effortID: nil,
            request: HarnessRequest(prompt: "", policyContext: AgentPolicyContext(trustDialMode: .ask)))
        let connection = try XCTUnwrap(OhmMCPStdioBridge.connectUnixSocket(path: socket.path))
        defer { close(connection) }
        let key = try XCTUnwrap(
            OhmUnixMCPServer.readPersistentKey(at: socket.deletingLastPathComponent().appending(path: "mcp.key")))
        _ = try await rpc(connection, "ohm_auth", ["nonce": key, "clientName": "codex", "run": run.argument])
        _ = try await rpc(connection, "tools/call", ["name": "orchestrator_capabilities", "arguments": [:]])

        let ask = app.ohm.activate().ask
        ask.orchestration.runs[run.id] = AskRunGrant(skillFolders: [])
        var chat = BrowserAskThread(id: run.id, title: run.title)
        let child = BrowserAskThread(id: UUID(), title: "Task")
        chat.delegatedTasks = [
            DelegatedTask(
                id: UUID(), childThreadID: child.id, parentTurnID: run.id, title: "Task", providerID: nil, modelID: nil,
                hostDeviceID: nil, macName: nil, worktreePath: nil)
        ]
        ask.threads = [chat, child]
        ask.update(child.id) { $0.parentThreadID = run.id }

        await host.stopAgents()
        XCTAssertTrue(ask.orchestration.runs.isEmpty)
        XCTAssertEqual(ask.thread(run.id)?.delegatedTasks.map(\.isOpen), [false])
    }

    // MARK: - Actions - Memory

    /// A note an agent forgets comes back with the window's Undo, once the notice that offers it is gone too.
    func testUndoBringsBackANoteAnAgentForgot() async throws {
        let app = try BrowserMacApplication()
        try await withNormalWindow(in: app) { model in
            let folder = FileManager.default.temporaryDirectory.appending(path: "ohm-forget-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let vault = MemoryVault(
                rootDirectory: folder,
                searchIndex: MemorySearchIndex(databaseURL: folder.appending(path: "index.sqlite")))
            let access = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)
            _ = try await vault.rememberNote(
                "Prefers aisle seats", kind: .preference, scope: .space(id: "space-a"), context: access, id: "seats")
            let bridge = OhmOhmBrowserBridge(application: app)
            let withoutWindow = await bridge.offersUndo
            XCTAssertFalse(withoutWindow)
            let window = NSWindow()
            model.pages.bindNativeWindow(window)

            let forgot = await AgentToolDispatcher(bridge: bridge, memoryVault: vault).dispatch(
                AgentToolCall(name: "memory", argumentsJSON: #"{"action":"forget","id":"seats"}"#),
                context: AgentPolicyContext(memoryAccess: access, approvalHandler: { $0.reversibility == .ohmCanUndo }))
            XCTAssertFalse(forgot.isError, forgot.contentJSON)
            let gone = try await vault.readNote(blockID: "seats", context: access)
            XCTAssertNil(gone)
            let notice = try XCTUnwrap(model.chrome.notices.shown)
            XCTAssertNotNil(notice.action)
            model.chrome.notices.dismiss(notice)

            XCTAssertEqual(window.undoManager?.canUndo, true)
            window.undoManager?.undo()
            try await waitUntil("the note to come back") {
                try await vault.readNote(blockID: "seats", context: access)?.isApproved == true
            }
        }
    }

    // MARK: - Actions - Vault

    func testLocalMCPLoginFollowsTheDialAndPerLoginChoices() async throws {
        let suite = "ohm.tests.local-login.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = DeviceOwner()
        let vault = OhmAgentVaultController(isolated: true, defaults: defaults, deviceAuthenticator: owner)
        vault.isDeviceUnlocked = { true }
        let app = try BrowserMacApplication(vault: vault)
        let (host, socket) = try await commandLine(of: app)
        let original = OhmAskTrust.saved
        defer {
            host.stop()
            original.save()
        }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let password = "local-test-password"
        let login = try await app.browser.saveCredential(
            username: "person@example.com", password: password, for: Self.signInAddress, in: space.id)
        let (tabID, page) = try await signInPage(in: space, of: app)
        let list = ["tabID": tabID.uuidString]
        let fill = ["tabID": tabID.uuidString, "id": login.id.uuidString]
        func call(_ arguments: [String: String]) async throws -> String {
            let reply = try await Self.callOhm(socket, "browser_login", arguments)
            XCTAssertFalse(reply.contains(password))
            return reply
        }

        OhmAskTrust(dial: .look).save()
        await assertRefused("Read Only") { _ = try await call(fill) }
        OhmAskTrust(dial: .ask).save()
        let listed = try await call(list)
        XCTAssertTrue(listed.contains(login.id.uuidString))
        let local = OhmOhmBrowserBridge(application: app, agentClient: "ohm-cli")
        let dispatcher = AgentToolDispatcher(bridge: local, allowedToolNames: AgentToolCatalog.mcpToolNames)
        let request = AgentToolCall(name: "browser_login", argumentsJSON: OhmJSON.string(fill))
        let declined = await dispatcher.dispatch(
            request, context: AgentPolicyContext(approvalHandler: { _ in false }))
        XCTAssertTrue(declined.isError)
        let empty = try await page.webView.evaluateJavaScript("document.getElementById('password').value")
        XCTAssertEqual(empty as? String, "")
        let approved = await dispatcher.dispatch(
            request, context: AgentPolicyContext(approvalHandler: { $0.toolName == "browser_login" }))
        XCTAssertFalse(approved.isError, approved.contentJSON)
        XCTAssertFalse(approved.contentJSON.contains(password))
        let typed = try await page.webView.evaluateJavaScript("document.getElementById('password').value")
        XCTAssertEqual(typed as? String, password)
        XCTAssertEqual(owner.asked, 0)

        func resetForm() async throws {
            _ = try await page.webView.evaluateJavaScript("document.forms[0].reset(); document.forms[0].hidden = false")
        }
        try await resetForm()
        OhmAskTrust(dial: .handsFree).save()
        let remote = OhmOhmBrowserBridge(application: app, agentClient: "ohm-device-link")
        XCTAssertEqual(remote.vaultAsker, .agent)
        vault.setOwnPolicy(.never, of: login.id)
        let hidden = try await call(list)
        XCTAssertFalse(hidden.contains(login.id.uuidString))
        await assertRefused("Never") { _ = try await call(fill) }
        XCTAssertEqual(owner.asked, 0)
        vault.setOwnPolicy(nil, of: login.id)
        let filled = try await call(fill)
        XCTAssertTrue(filled.contains("password"), filled)
        XCTAssertEqual(owner.asked, 1)
        try await resetForm()
        vault.setOwnPolicy(.ask, of: login.id)
        owner.approves = false
        await assertRefused("Ask even in Full Access") { _ = try await call(fill) }
        XCTAssertEqual(owner.asked, 2)
    }

    func testAutoApprovalForAPasswordChangeBelongsToTheLocalMCPClient() async throws {
        let vault = OhmAgentVaultController(isolated: true)
        vault.isDeviceUnlocked = { true }
        let app = try BrowserMacApplication(vault: vault)
        let (host, _) = try await commandLine(of: app)
        let original = OhmAskTrust.saved
        defer {
            host.stop()
            original.save()
        }
        OhmAskTrust(dial: .ask).save()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let login = try await app.browser.saveCredential(
            username: "person@example.com", password: "current-test-password", for: Self.signInAddress, in: space.id)
        let (tabID, page) = try await signInPage(in: space, of: app)
        _ = try await page.webView.evaluateJavaScript(
            """
            document.forms[0].insertAdjacentHTML('beforeend',
                '<input id="new" type="password" autocomplete="new-password">')
            """)
        let local = OhmOhmBrowserBridge(application: app, agentClient: "ohm-cli")
        let dispatcher = AgentToolDispatcher(bridge: local, allowedToolNames: AgentToolCatalog.mcpToolNames)
        let request = AgentToolCall(
            name: "vault_new_password", argumentsJSON: OhmJSON.string(["tabID": tabID.uuidString]))
        let result = await dispatcher.dispatchFromREPL(
            request, context: AgentPolicyContext(approvalHandler: { $0.toolName == "vault_new_password" }))
        XCTAssertFalse(result.isError, result.contentJSON)
        let fields = try await page.webView.evaluateJavaScript(
            "[document.getElementById('password').value, document.getElementById('new').value]")
        let passwords = try XCTUnwrap(fields as? [String])
        XCTAssertEqual(passwords.first, "current-test-password")
        let generated = try XCTUnwrap(passwords.last)
        XCTAssertFalse(generated.isEmpty || generated == passwords.first)
        let events = await vault.auditLog.recent()
        let savedID = try XCTUnwrap(events.first { $0.action == .savePassword && $0.outcome == .allowed }?.credentialID)
        let saved = try await app.browser.credentialVault.credential(id: savedID)
        XCTAssertEqual(saved?.password, generated)
        XCTAssertFalse(result.contentJSON.contains(generated) || result.contentJSON.contains("current-test-password"))
        let askNeedsApproval = await vault.asksFirst(for: login.id, asker: .ask)
        XCTAssertTrue(askNeedsApproval)
    }

    /// An agent's use of the vault fills only a page of the login's own site, never one its own script ran in, and the
    /// log keeps each use and refusal without the secret.
    func testTheVaultFillsOnlyItsOwnSitesPageAndLogsEveryUse() async throws {
        let suite = "ohm.tests.bridge-vault.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = try BrowserMacApplication(vault: OhmAgentVaultController(isolated: true, defaults: defaults))
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let own = try await app.browser.saveCredential(
            username: "person@example.com", password: "test-only", for: Self.signInAddress, in: space.id)
        let other = try await app.browser.saveCredential(
            username: "person", password: "other-only", for: try Self.url("https://other.test/"), in: space.id)
        try await app.browser.credentialVault.saveExtras(
            BrowserCredentialExtras(
                notes: "", codeLink: "otpauth://totp/Ohm:person?secret=JBSWY3DPEHPK3PXP&issuer=Ohm"),
            for: own)
        for login in [own, other] { app.vault.setOwnPolicy(.always, of: login.id) }
        let (tabID, page) = try await signInPage(in: space, of: app)
        let site = "https://login.ohm.test"

        let target = try bridge.committedVaultTarget(tabID: tabID)
        let filled = try await bridge.fillLogin(own.id, into: target)
        XCTAssertTrue(filled.ok)
        let typed = try await page.webView.evaluateJavaScript("document.getElementById('password').value")
        XCTAssertEqual(typed as? String, "test-only")
        // The password field still has focus, and no code goes there.
        let filledCode = try await bridge.fillCode(own.id, into: target)
        XCTAssertFalse(filledCode.ok)
        let kept = try await page.webView.evaluateJavaScript("document.getElementById('password').value")
        XCTAssertEqual(kept as? String, "test-only")
        await assertThrows(OhmVaultError.originMismatch(tabOrigin: site, expectedOrigin: "https://other.test")) {
            _ = try await bridge.fillLogin(other.id, into: target)
        }
        app.vault.setOwnPolicy(.never, of: own.id)
        await assertThrows(OhmVaultError.deniedByPolicy(.never)) {
            _ = try await bridge.fillLogin(own.id, into: target)
        }
        app.vault.setOwnPolicy(.always, of: own.id)
        let (scriptedTabID, _) = try await signInPage(in: space, of: app)
        _ = try await bridge.evaluateScript(tabID: scriptedTabID, expression: "1")
        let scriptedTarget = try bridge.committedVaultTarget(tabID: scriptedTabID)
        let scripted = OhmVaultError.fillFailed(
            "Refused to autofill into a document where custom agent JavaScript has run. Reload the page first.")
        for fill in [bridge.fillLogin, bridge.fillCode] {
            await assertThrows(scripted) { _ = try await fill(own.id, scriptedTarget) }
        }

        let log = await app.vault.auditLog.recent()
        XCTAssertTrue(log.allSatisfy { $0.origin == site && $0.spaceID == space.id && $0.actor == "Ask" })
        XCTAssertEqual(
            log.reversed().map { "\($0.action.rawValue) \($0.outcome.rawValue) \($0.detail ?? "")" },
            [
                "fill_password allowed filled=username,password", "fill_totp failed filled=",
                "fill_password denied Origin mismatch",
                "fill_password denied Policy is never",
                "fill_password denied Custom script previously ran in document",
                "fill_totp denied Custom script previously ran in document",
            ])
    }

    // MARK: - Mutators

    private func tabPreferences(for app: BrowserMacApplication) throws -> UserDefaults {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        app.agentTabCleanup = AgentTabCleanup(application: app, defaults: defaults)
        return defaults
    }

    /// The command line letting agents into `app`, and the socket of this test's own it listens on.
    private func commandLine(of app: BrowserMacApplication) async throws -> (OhmMacExternalAgentHost, URL) {
        guard BrowserLaunchEnvironment.current.requiresIsolation else {
            XCTFail("Only an isolated run may listen, or the test would take the person's own socket.")
            throw CancellationError()
        }
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "ohm-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let socket = folder.appending(path: "mcp.sock")
        setenv("OHM_ENABLE_EXTERNAL_CLI", "1", 1)
        setenv("OHM_MCP_SOCKET", socket.path, 1)
        addTeardownBlock {
            unsetenv("OHM_ENABLE_EXTERNAL_CLI")
            unsetenv("OHM_MCP_SOCKET")
            try? FileManager.default.removeItem(at: folder)
        }
        let host = OhmMacExternalAgentHost(application: app)
        host.start()
        try await waitUntil("the command line's socket") { OhmSocketClient.isOwnedLiveSocket(at: socket) }
        return (host, socket)
    }

    /// A tab of `space` showing the sign-in page, and its page.
    private func signInPage(in space: SpaceModel, of app: BrowserMacApplication) async throws -> (UUID, BrowserPage) {
        let tabID = try Self.openTab(Self.signInAddress.absoluteString, in: space, of: app.browser)
        let tab = try XCTUnwrap(space.tabs.model(tabID))
        let page = try XCTUnwrap(app.pages.agentPage(for: tab, in: space))
        page.webView.loadSimulatedRequest(URLRequest(url: Self.signInAddress), responseHTML: Self.signInDocument)
        try await waitUntil("the sign-in page") {
            let shown = try? await page.webView.evaluateJavaScript("document.getElementById('email') !== null")
            return shown as? Bool == true && !page.live.isLoading
        }
        return (tabID, page)
    }

    private func withNormalWindow(
        in app: BrowserMacApplication, _ body: (BrowserMacWindowModel) async throws -> Void
    ) async throws {
        let request = BrowserMacWindowRequest.normal(sourceWindowID: app.browser.windowID)
        let model = try XCTUnwrap(app.windowCoordinator.model(for: request))
        defer { app.windowCoordinator.closeWindow(request.id) }
        try await body(model)
    }

    private func withPrivateSpace(
        in app: BrowserMacApplication, _ body: (SpaceModel) async throws -> Void
    ) async throws {
        let windows = BrowserMacWindows(application: app, engineHost: WebKitShellHost())
        windows.openPrivateWindow()
        defer { app.closePrivateBrowsingWindow() }
        try await body(try XCTUnwrap(app.privateBrowser.shownSpace))
    }

    private nonisolated static func callOhm(
        _ socket: URL, _ tool: String, _ arguments: [String: any Sendable] = [:]
    ) async throws -> String {
        let client = OhmSocketClient(target: OhmLiveTarget(socketPath: socket.path), timeoutSeconds: 20)
        return try await Task.detached { try client.callTool(tool, arguments: arguments) }.value
    }

    private func rpc(_ connection: Int32, _ method: String, _ params: [String: Any]) async throws -> String {
        var line = try JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        line.append(0x0A)
        let request = line
        return try await Task.detached {
            XCTAssertTrue(OhmMCPStdioBridge.writeAll(fd: connection, data: request))
            return try XCTUnwrap(OhmMCPStdioBridge.readLineFromFD(connection))
        }.value
    }

    /// Fails the test unless `bridge` neither lists tab `tabID` nor lets any tool read or act on it.
    private func assertOutOfReach(
        _ tabID: UUID, of bridge: OhmOhmBrowserBridge, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let listed = await bridge.listTabs(includePrivate: true)
        XCTAssertFalse(listed.contains { $0.id == tabID }, file: file, line: line)
        let active = await bridge.activeTabID()
        XCTAssertNotEqual(active, tabID, file: file, line: line)
        let closed = await bridge.closeTab(id: tabID)
        XCTAssertFalse(closed, file: file, line: line)
        let focused = await bridge.focusTab(id: tabID)
        XCTAssertFalse(focused, file: file, line: line)
        let switched = await bridge.switchEngine(tabID: tabID, compatibility: true)
        XCTAssertFalse(switched, file: file, line: line)
        let tools: [(String, () async throws -> Void)] = [
            (
                "snapshot",
                {
                    _ = try await bridge.snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
                }
            ),
            ("readPage", { _ = try await bridge.readPage(tabID: tabID) }),
            ("mediaMoment", { _ = try await bridge.mediaMoment(tabID: tabID, .init()) }),
            ("videoFrame", { _ = try await bridge.videoFrame(tabID: tabID) }),
            ("act", { _ = try await bridge.act(tabID: tabID, ref: "e1", action: "click", text: nil) }),
            ("navigate", { _ = try await bridge.navigate(tabID: tabID, action: "reload", url: nil) }),
            ("screenshot", { _ = try await bridge.screenshot(tabID: tabID, annotated: false) }),
            ("evaluateReadOnly", { _ = try await bridge.evaluateReadOnly(tabID: tabID, expression: "title") }),
            ("evaluateScript", { _ = try await bridge.evaluateScript(tabID: tabID, expression: "1") }),
            ("console", { _ = try await bridge.consoleEntries(tabID: tabID, level: nil, limit: 10, clear: false) }),
            (
                "network",
                {
                    _ = try await bridge.networkEntries(
                        tabID: tabID, statusMin: nil, urlContains: nil, limit: 10, clear: false)
                }
            ),
            ("loginList", { _ = try await bridge.loginList(tabID: tabID) }),
        ]
        for (name, run) in tools { await assertRefused(name, file: file, line: line, run) }
    }

    private func assertRefused(
        _ name: String, file: StaticString = #filePath, line: UInt = #line, _ run: () async throws -> Void
    ) async {
        do {
            try await run()
            XCTFail("\(name) should be refused.", file: file, line: line)
        } catch {}
    }

    private func assertThrows(
        _ expected: OhmVaultError, file: StaticString = #filePath, line: UInt = #line, _ run: () async throws -> Void
    ) async {
        do {
            try await run()
            XCTFail("\(expected) should be thrown.", file: file, line: line)
        } catch { XCTAssertEqual(error as? OhmVaultError, expected, file: file, line: line) }
    }

    /// Focuses the field `selector` names as the person's own click would, which the page counts as theirs.
    private func focus(_ selector: String, in page: BrowserPage) async throws {
        _ = try await page.webView.callAsyncJavaScript(
            "const input = document.querySelector(selector); input.blur(); input.focus();",
            arguments: ["selector": selector], in: nil, contentWorld: .page)
    }

    /// Keeps chats' folders under a temporary root until the returned action runs, and has the one that will land there
    /// as `place` approved already. Both are said in memory only, so approving it writes nothing to the person's list.
    private static func isolateWorkspaces(landing place: String) throws -> (landed: String, restore: () -> Void) {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "Ohm Test Workspaces \(UUID().uuidString)")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let landed = try XCTUnwrap(root.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) + "/" + place
        let (defaults, domain) = (UserDefaults.standard, UserDefaults.argumentDomain)
        let arguments = defaults.volatileDomain(forName: domain)
        func say(_ values: [String: Any]) {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(values, forName: domain)
        }
        say(
            arguments.merging([
                OhmWorkspaceService.projectsRootDefaultsKey: root.path,
                UserDefaultsWorkspaceApprovalStore.key: [landed],
            ]) { $1 })
        return (
            landed,
            {
                say(arguments)
                try? manager.removeItem(at: root)
            }
        )
    }

    private static func turnRequest(
        _ prompt: String = "Hi", page: BrowserAskPageContext? = nil, boundTabID: UUID? = nil, spaceID: UUID? = nil
    ) -> BrowserAskTurnRequest {
        BrowserAskTurnRequest(
            threadID: UUID(), turnID: UUID(), prompt: prompt, steer: false, providerID: nil, modelID: nil,
            effortID: nil, workspacePath: nil, clearWorkspace: false, hostDeviceID: nil, remoteSessionID: nil,
            page: page, boundTabID: boundTabID, spaceID: spaceID)
    }

    private static func openTab(
        _ address: String, in space: SpaceModel, of browser: BrowserStore, selecting: Bool = true
    ) throws -> UUID {
        try XCTUnwrap(browser.openNewTab(url: try url(address), in: space.id, selecting: selecting))
    }

    private static func url(_ address: String) throws -> URL { try XCTUnwrap(URL(string: address)) }

    /// The ref the outline gives the field named `name`, as in `[e2] textbox "Name"`.
    private static func ref(of name: String, in outline: String) -> String? {
        guard let line = outline.split(separator: "\n").first(where: { $0.contains("\"\(name)\"") }),
            let start = line.firstIndex(of: "["), let end = line[start...].firstIndex(of: "]")
        else { return nil }
        return String(line[line.index(after: start)..<end])
    }
}

/// An Ohm of its own with its chats, which another reaches over an encrypted link that never leaves this process.
@MainActor
private final class LinkedMac {
    // MARK: - Variables

    let app: BrowserMacApplication
    let bridge: OhmDeviceLinkBridge
    let backend = TestBrowserAskBackend()
    let ask: AskSessionStore
    let host: OhmMacDeviceLinkHost
    private(set) var id = UUID()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "ohm-linked-\(UUID().uuidString)")
    private let own = LoopbackTransport()
    private let dialer: LoopbackTransport

    // MARK: - Initializers

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        app = try BrowserMacApplication()
        let peer = LoopbackTransport()
        let bridge = OhmDeviceLinkBridge(archive: .init(url: folder.appending(path: "paired.json")), lanTransport: peer)
        let ask = AskSessionStore(
            local: backend, remote: OhmRemoteAskBackend(bridge: bridge),
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: .init(url: folder.appending(path: "threads.json")))
        (self.bridge, self.ask, dialer) = (bridge, ask, peer)
        host = OhmMacDeviceLinkHost(
            application: app, bridge: bridge, ask: { [weak ask] in ask }, transport: { [own] _ in own })
    }

    // MARK: - Actions

    static func link(_ one: LinkedMac, _ other: LinkedMac) async throws {
        for (mac, peer) in [(one, other), (other, one)] {
            let identity = await peer.bridge.identity()
            peer.id = identity.deviceID
            mac.dialer.reach(peer.own)
            mac.bridge.remember(
                LinkedDevice(
                    id: identity.deviceID, name: identity.name, kind: identity.kind,
                    publicKeyFingerprint: identity.fingerprint, publicKeyData: identity.publicKeyData,
                    grantedScope: .approve, allowsRemoteTakeover: true))
        }
        for mac in [one, other] { try await mac.host.start() }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

/// Hands each dialed pipe to the listener it reaches, in place of the network.
private final class LoopbackTransport: LinkListenerTransport {
    let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    let listeningPort: UInt16? = nil
    private let peer = Mutex<LoopbackTransport?>(nil)
    private let arrivals = Mutex<AsyncThrowingStream<any LinkPipe, Error>.Continuation?>(nil)

    func reach(_ transport: LoopbackTransport) { peer.withLock { $0 = transport } }
    func waitUntilListeningPortReady(timeout: Duration) async -> UInt16? { nil }
    func listen(
        serviceName: String, deviceKind: DeviceKind, fingerprintPrefix: String
    ) -> AsyncThrowingStream<any LinkPipe, Error> {
        AsyncThrowingStream { continuation in arrivals.withLock { $0 = continuation } }
    }
    func stopListening() async {
        arrivals.withLock {
            $0?.finish()
            $0 = nil
        }
    }
    func dial(_: OhmCore.LinkRoute) async throws -> any LinkPipe {
        guard let listener = peer.withLock({ $0?.arrivals.withLock { $0 } }) else {
            throw DeviceLinkError.transportClosed
        }
        let (client, server) = await InMemoryLinkPipe.makePair()
        listener.yield(server)
        return client
    }
}
