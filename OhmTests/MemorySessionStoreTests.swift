import OhmCore
import OhmDeviceLink
import OhmMemory
import XCTest

@testable import Ohm

@MainActor
final class MemorySessionStoreTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let suite = "ohm.memory.tests.\(UUID().uuidString)"
    private let space = UUID()
    private let bridge = OhmDeviceLinkBridge()
    private lazy var backend = OhmLocalMemoryBackend(
        root: root.appending(path: "vault"), learningDefaults: UserDefaults(suiteName: suite))
    private lazy var ask: AskSessionStore = {
        let store = AskSessionStore(
            local: nil, remote: OhmRemoteAskBackend(bridge: bridge),
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive(url: root.appending(path: "threads.json")))
        store.isPrivateSpace = { _ in false }
        store.isSpaceLocked = { _ in false }
        store.memoryLearner = backend
        backend.ask = store
        bridge.localMemory = backend
        return store
    }()

    override func tearDown() async throws {
        await ask.shutdown()
        await backend.relieveMemoryPressure()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func complete(_ text: String, chat: UUID) {
        let turn = BrowserAskTurn(id: UUID(), prompt: text, spaceID: space)
        if ask.threadMetadata(chat) == nil {
            ask.threads.append(BrowserAskThread(id: chat, title: "Chat", spaceID: space))
        }
        ask.update(chat) { $0.turns.append(turn) }
        ask.setTurn(turn.id, in: chat) { $0.state = .done }
    }

    func testCompletionToSettingsRecallAndLinkedMac() async throws {
        let id = UUID()
        complete("I prefer short paragraphs.", chat: id)
        let store = MemorySessionStore(backend: backend)
        store.access = BrowserMemoryAccess(spaceID: space, isPrivate: false)
        await store.refresh()
        XCTAssertEqual(store.summary?.spaceNotes, 1)
        let rows = await store.blocks(matching: "paragraphs")
        let note = try XCTUnwrap(rows.first)
        XCTAssertTrue(note.isApproved)
        let bundle = await backend.assembleContext(
            for: .init(spaceID: space.memorySpaceID, isPrivateSpace: false), query: "Plan dinner")
        XCTAssertEqual(bundle.receipts.map(\.blockID), [note.id])

        complete("I prefer short paragraphs!", chat: id)
        complete("Never publish drafts.", chat: id)
        await store.refresh()
        XCTAssertTrue(store.summary?.proposals.isEmpty == true)
        XCTAssertTrue(ask.settleThread(id))
        await store.refresh()
        XCTAssertEqual(store.summary?.spaceNotes, 2)
        let proposal = try XCTUnwrap(store.summary?.proposals.first)
        let (a, b) = await InMemoryLinkPipe.makePair()
        async let first = SecureChannel.establish(
            over: a, localIdentity: DeviceIdentity(name: "Host", kind: .macDesktop), isInitiator: false)
        async let second = SecureChannel.establish(
            over: b, localIdentity: DeviceIdentity(name: "Client", kind: .macDesktop), isInitiator: true)
        let (server, client) = try await (first, second)
        let host = LinkSession(channel: server, grantedScope: .approve)
        let link = LinkSession(channel: client, grantedScope: .approve)
        let allowed = [space: "Work"]
        await host.register(
            MemoryLinkCapability { [bridge] request, _ in
                try await bridge.serveMemory(request, spaces: allowed)
            })
        await host.start()
        await link.start()
        let remote = DeviceLinkClient(session: link)
        let summary: BrowserMemorySummary = try await remote.memory(.init(spaceID: space, action: .summary))
        XCTAssertEqual(summary.spaceNotes, 2)
        XCTAssertNil(summary.vaultURL)
        XCTAssertTrue(summary.journal.isEmpty)
        XCTAssertEqual(summary.proposals.first?.digest, proposal.digest)
        let found: [BrowserMemoryBlockRow] = try await remote.memory(
            .init(spaceID: space, action: .blocks(query: "paragraphs", shared: nil)))
        XCTAssertEqual(found.map(\.id), [note.id])
        let _: Bool = try await remote.memory(
            .init(spaceID: space, action: .approve(id: proposal.id, digest: proposal.digest)))
        let change: String? = try await remote.memory(.init(spaceID: space, action: .forget(id: note.id)))
        let _: Bool = try await remote.memory(.init(spaceID: space, action: .undo(transaction: try XCTUnwrap(change))))
        let _: Bool = try await remote.memory(
            .init(spaceID: space, action: .remember(text: "I prefer tea", shared: true)))
        let pending = try await backend.vault.proposeNote(
            "Never publish credentials.", kind: .rule, scope: .space(id: space.memorySpaceID),
            context: .init(spaceID: space.memorySpaceID, isPrivateSpace: false))
        let reject = try XCTUnwrap(pending)
        let _: Bool = try await remote.memory(
            .init(spaceID: space, action: .reject(id: reject.metadata.id, digest: reject.approvalDigest)))
        let _: Bool = try await remote.memory(.init(spaceID: space, action: .setProactive(false)))
        await link.close()
        await host.close()
        complete("I prefer dark colors", chat: UUID())
        await store.refresh()
        XCTAssertEqual(store.summary?.sharedNotes, 1)
        XCTAssertEqual(store.summary?.spaceNotes, 2)
        XCTAssertEqual(store.summary?.proactiveEnabled, false)
        XCTAssertEqual(store.summary?.proposals.count, 0)
    }

    func testIncrementalLearningOnThirdTurnDeadlineAndArchive() async throws {
        let chat = UUID()
        let access = BrowserMemoryAccess(spaceID: space, isPrivate: false)
        complete("I prefer almond milk.", chat: chat)
        complete("I prefer green tea.", chat: chat)
        complete("We use Swift.", chat: chat)
        let early = try await backend.summary(for: access)
        XCTAssertEqual(early.spaceNotes, 1)
        complete("We use SQLite.", chat: chat)
        let batch = try await backend.summary(for: access)
        XCTAssertEqual(batch.spaceNotes, 4)
        complete("My editor is Vim.", chat: chat)
        let turn = BrowserAskTurn(id: UUID(), prompt: "My laptop runs Linux.", state: .done, spaceID: space)
        ask.update(chat) { $0.turns.append(turn) }
        let thread = try XCTUnwrap(ask.thread(chat))
        backend.completedTurn(at: thread.turns.count - 1, in: thread, now: Date().addingTimeInterval(601))
        let deadline = try await backend.summary(for: access)
        XCTAssertEqual(deadline.spaceNotes, 6)
        let matches = try await backend.blocks(matching: "Linux", scope: .space, for: access)
        _ = try await backend.forget(try XCTUnwrap(matches.first).id, for: access)
        backend.completedTurn(at: thread.turns.count - 1, in: thread)
        complete("I prefer oat milk.", chat: chat)
        ask.update(chat) { $0.isArchived = true }
        let archived = try await backend.summary(for: access)
        XCTAssertEqual(archived.spaceNotes, 6)
    }

    func testProtectedSpacesAndOtherChatsStayOut() async throws {
        ask.isSpaceLocked = { _ in true }
        complete("I prefer locked notes.", chat: UUID())
        ask.isSpaceLocked = { _ in false }
        ask.isPrivateSpace = { _ in true }
        complete("I prefer private notes.", chat: UUID())
        ask.isPrivateSpace = { _ in false }
        for chat in [
            BrowserAskThread(id: UUID(), title: "Subagent", spaceID: space, parentThreadID: UUID()),
            BrowserAskThread(id: UUID(), title: "Remote", hostDeviceID: UUID(), spaceID: space),
        ] {
            ask.threads.append(chat)
            complete("I prefer hidden notes.", chat: chat.id)
        }
        complete("/btw I prefer side chats.", chat: UUID())
        await backend.finishLearning()
        let access = BrowserMemoryAccess(spaceID: space, isPrivate: false)
        let empty = try await backend.summary(for: access)
        XCTAssertEqual(empty.spaceNotes, 0)
        try await backend.remember("Restricted", scope: .space, for: access)
        try await backend.vault.proposeNote(
            "Unreviewed", kind: .rule, scope: .space(id: space.memorySpaceID),
            context: .init(spaceID: space.memorySpaceID, isPrivateSpace: false))
        let visible = try await bridge.serveMemory(.init(spaceID: space, action: .summary), spaces: [space: "Work"])
        let prior = try DeviceLinkCodec.decode(BrowserMemorySummary.self, from: visible)
        XCTAssertEqual(prior.spaceNotes, 2)
        let proposal = try XCTUnwrap(prior.proposals.first)
        let other = UUID()
        let permitted = [space: "Work", other: "Other"].filter { id, _ in
            MemoryLinkVisibility().permits(canApprove: true, known: true, privateSpace: false, locked: id == space)
        }
        let data = try await bridge.serveMemory(.init(spaceID: space, action: .summary), spaces: permitted)
        let summary = try DeviceLinkCodec.decode(BrowserMemorySummary.self, from: data)
        XCTAssertEqual(summary.spaceNotes, 0)
        XCTAssertTrue(summary.proposals.isEmpty)
        let blocks = try await bridge.serveMemory(
            .init(spaceID: space, action: .blocks(query: "", shared: nil)), spaces: permitted)
        XCTAssertTrue(try DeviceLinkCodec.decode([BrowserMemoryBlockRow].self, from: blocks).isEmpty)
        do {
            _ = try await bridge.serveMemory(
                .init(spaceID: space, action: .remember(text: "Hidden", shared: false)), spaces: permitted)
            XCTFail("A locked Space became writable")
        } catch is CancellationError {}
        do {
            _ = try await bridge.serveMemory(
                .init(spaceID: other, action: .approve(id: proposal.id, digest: proposal.digest)), spaces: permitted)
            XCTFail("A proposal in a locked Space was approved using a previously visible ID")
        } catch is BrowserMemoryFailure {}
    }

    func testContextAwarenessPrivacyGuards() async {
        // 1. Notification app resolution maps display name to bundle ID and fails closed when unknown.
        let candidates = [
            ActivityApp(bundleID: "com.apple.MobileSMS", name: "Messages"),
            ActivityApp(bundleID: "com.apple.Notes", name: "Notes"),
        ]
        let messages = OhmMenuBarWatcher.resolveNotificationApp(named: "Messages", among: candidates)
        XCTAssertEqual(messages?.bundleID, "com.apple.MobileSMS")
        XCTAssertNil(OhmMenuBarWatcher.resolveNotificationApp(named: "Unknown App", among: candidates))
        XCTAssertNotNil(
            ActivityWatcherExclusion.match(
                bundleID: messages?.bundleID, appName: messages?.name, url: nil,
                userExcludedBundleIDs: ["com.apple.MobileSMS"], userExcludedDomains: []))

        // 2. Excluded website URL blocks clipboard capture even from Ohm itself.
        XCTAssertNotNil(
            ActivityWatcherExclusion.match(
                bundleID: Bundle.main.bundleIdentifier, appName: "Ohm", url: "https://secure.chase.com/dashboard",
                userExcludedBundleIDs: [], userExcludedDomains: []))

        // 3. Common OTP messages are redacted without corrupting unrelated prose.
        let googleOTP = await ActivityPrivateText.redact(
            "G-482913 is your Google verification code.", withoutCodes: true)
        XCTAssertFalse(googleOTP.contains("482913"))
        let verifyOTP = await ActivityPrivateText.redact("Use 482913 to verify your account.", withoutCodes: true)
        XCTAssertFalse(verifyOTP.contains("482913"))
        let normal = await ActivityPrivateText.redact("Met 12 people in Boston on Tuesday.", withoutCodes: true)
        XCTAssertEqual(normal, "Met 12 people in Boston on Tuesday.")

        // 4. Secret field names (CVV, revealed password, one-time code) are recognized.
        XCTAssertTrue(ActivityPrivateText.isSecretName("CVV"))
        XCTAssertTrue(ActivityPrivateText.isSecretName("Show Password"))
        XCTAssertTrue(ActivityPrivateText.isSecretName("One-Time Verification Code"))
    }
}
