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
        XCTAssertEqual(store.summary?.sharedNotes, 1)
        let rows = try await backend.blocks(matching: "paragraphs", scope: nil, for: store.access)
        let note = try XCTUnwrap(rows.first)
        XCTAssertTrue(note.isApproved)
        let bundle = await backend.assembleContext(
            for: .init(spaceID: space.memorySpaceID, isPrivateSpace: false), query: "Plan dinner")
        XCTAssertTrue(bundle.receipts.map(\.blockID).contains(note.id))

        complete("I prefer short paragraphs!", chat: id)
        complete("Never publish drafts.", chat: id)
        await store.refresh()
        XCTAssertTrue(store.summary?.proposals.isEmpty == true)
        XCTAssertTrue(ask.settleThread(id))
        await store.refresh()
        XCTAssertEqual(store.summary?.sharedNotes, 2)
        XCTAssertEqual(store.summary?.spaceNotes, 0)
        let flagged = try await backend.vault.proposeNote(
            "Never publish drafts with an API token.", kind: .rule, scope: .space(id: space.memorySpaceID),
            context: .init(spaceID: space.memorySpaceID, isPrivateSpace: false))
        let proposal = try XCTUnwrap(flagged)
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
        XCTAssertEqual(summary.sharedNotes, 2)
        XCTAssertEqual(summary.spaceNotes, 1)
        XCTAssertNil(summary.vaultURL)
        XCTAssertTrue(summary.journal.isEmpty)
        XCTAssertEqual(summary.proposals.first?.digest, proposal.approvalDigest)
        let found: [BrowserMemoryBlockRow] = try await remote.memory(
            .init(spaceID: space, action: .blocks(query: "paragraphs", shared: nil)))
        XCTAssertEqual(found.map(\.id), [note.id])
        let _: Bool = try await remote.memory(
            .init(spaceID: space, action: .approve(id: proposal.metadata.id, digest: proposal.approvalDigest)))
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
        XCTAssertEqual(store.summary?.sharedNotes, 3)
        XCTAssertEqual(store.summary?.spaceNotes, 1)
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
        XCTAssertEqual(early.sharedNotes + early.spaceNotes, 1)
        complete("We use SQLite.", chat: chat)
        let batch = try await backend.summary(for: access)
        XCTAssertEqual(batch.sharedNotes + batch.spaceNotes, 4)
        complete("My editor is Vim.", chat: chat)
        let turn = BrowserAskTurn(id: UUID(), prompt: "My laptop runs Linux.", state: .done, spaceID: space)
        ask.update(chat) { $0.turns.append(turn) }
        let thread = try XCTUnwrap(ask.thread(chat))
        backend.completedTurn(at: thread.turns.count - 1, in: thread, now: Date().addingTimeInterval(601))
        let deadline = try await backend.summary(for: access)
        XCTAssertEqual(deadline.sharedNotes + deadline.spaceNotes, 6)
        let matches = try await backend.blocks(matching: "Linux", scope: nil, for: access)
        _ = try await backend.forget(try XCTUnwrap(matches.first).id, for: access)
        backend.completedTurn(at: thread.turns.count - 1, in: thread)
        complete("I prefer oat milk.", chat: chat)
        ask.update(chat) { $0.isArchived = true }
        let archived = try await backend.summary(for: access)
        XCTAssertEqual(archived.sharedNotes + archived.spaceNotes, 6)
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
        let splitOTP = await ActivityPrivateText.redact("Your verification code\n482913", withoutCodes: true)
        XCTAssertFalse(splitOTP.contains("482913"))
        let normal = await ActivityPrivateText.redact("Met 12 people in Boston on Tuesday.", withoutCodes: true)
        XCTAssertEqual(normal, "Met 12 people in Boston on Tuesday.")

        // 4. Secret field names (CVV, revealed password, one-time code) are recognized.
        XCTAssertTrue(ActivityPrivateText.isSecretName("CVV"))
        XCTAssertTrue(ActivityPrivateText.isSecretName("Show Password"))
        XCTAssertTrue(ActivityPrivateText.isSecretName("One-Time Verification Code"))

        // 5. Copying on an excluded site and switching apps attributes the copy to the leaving site and drops it.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var captured: [ContextClipboardCapture.Copy] = []
        let capture = ContextClipboardCapture(
            pasteboard: pasteboard,
            permits: { app, url in
                ActivityWatcherExclusion.match(
                    bundleID: app.bundleID, appName: app.name, url: url,
                    userExcludedBundleIDs: [], userExcludedDomains: []) == nil
            },
            record: { captured.append($0) })
        capture.setActive(true)
        defer { capture.setActive(false) }
        pasteboard.clearContents()
        pasteboard.setString("Account summary for checking", forType: .string)
        capture.look(
            from: ActivityApp(bundleID: "com.apple.Safari", name: "Safari"), pid: 4242,
            url: "https://secure.chase.com/account")
        XCTAssertTrue(captured.isEmpty, "Excluded-site copy must be rejected even before switching apps")
        // Switching to an allowed app afterward must not pick up the already-passed-over excluded copy.
        capture.look(
            from: ActivityApp(bundleID: "com.apple.TextEdit", name: "TextEdit"), pid: 9999,
            url: "file:///tmp/notes.txt")
        XCTAssertTrue(captured.isEmpty, "Leaving excluded site must consume changeCount so next app never captures it")

        // 6. Secret query parameters are stripped from stored addresses on leaving-page copies.
        let raw =
            "https://example.org/form?q=hello&card=4111111111111111&cvv=123&ssn=123-45-6789&otp=482913&pin=9911"
        let cleaned = ActivityPrivateText.redact(address: raw)
        XCTAssertTrue(cleaned.contains("q=hello"))
        for secret in ["4111111111111111", "123", "123-45-6789", "482913", "9911"] {
            XCTAssertFalse(cleaned.contains(secret), "Stored address leaked \(secret)")
        }
    }

    // MARK: - Context Episodes

    private static let day = DateInterval(start: Date(timeIntervalSince1970: 1_790_000_000), duration: 86_400)

    /// An entry `minute` minutes into the day, first seen at `first` when that was earlier.
    private func entry(
        _ id: Int64, at minute: Double, from first: Double? = nil, _ title: String, kind: ContextCaptureKind = .webPage,
        app: String = "Ohm", url: String? = nil, text: String = "", dwell: Double = 60
    ) -> ContextEntry {
        let start = Self.day.start
        return ContextEntry(
            id: id, app: ActivityApp(bundleID: "test.\(app)", name: app), kind: kind, title: title, url: url,
            documentPath: nil, preview: text, capturedAt: start.addingTimeInterval((first ?? minute) * 60),
            lastSeenAt: start.addingTimeInterval(minute * 60), seenCount: 1, dwellSeconds: dwell)
    }

    private func page(_ id: Int64, at minute: Double, from first: Double? = nil, _ title: String) -> ContextEntry {
        entry(
            id, at: minute, from: first, "\(title) · acme/site · GitHub", url: "https://github.com/acme/site/pull/\(id)"
        )
    }

    private func ids(_ episode: ContextEpisode) -> Set<ContextEntry.ID> { Set(episode.entries.map(\.id)) }

    func testEpisodesSplitAtGapsAndMovesButKeepGlances() {
        let chat = entry(10, at: 14, "Ana", kind: .nativeApp, app: "Messages")
        let notes = (0..<4).map {
            entry(20 + $0, at: 30 + Double($0) * 3, "Plan \($0)", kind: .nativeApp, app: "Notes")
        }
        let work = [2.0, 6, 10, 16, 20, 26].enumerated().map { page(Int64($0), at: $1, "Change \($0)") }
        let later = page(30, at: 90, "Change 9")
        let made = ContextEpisode.make(from: work + [chat, later] + notes, day: Self.day)
        // A glance at Messages stays with the work around it, moving on to Notes ends that, and so does a long gap.
        XCTAssertEqual(made.map(ids), [[later.id], Set(notes.map(\.id)), Set((work + [chat]).map(\.id))])
        XCTAssertEqual(made.last?.title, "acme/site")
        XCTAssertEqual(made.last?.apps.map(\.name), ["Ohm", "Messages"])
        XCTAssertEqual(made, ContextEpisode.make(from: notes + [later, chat] + work.reversed(), day: Self.day))
    }

    func testEpisodesKeepTheirPlaceAndIdentityWhenPagesAreSeenAgain() throws {
        let morning = [page(1, at: 60, "Morning"), page(2, at: 64, "Review")]
        let before = try XCTUnwrap(ContextEpisode.make(from: morning, day: Self.day).first)
        let revisited = [page(1, at: 600, from: 60, "Morning"), morning[1], page(3, at: 604, "Evening")]
        let made = ContextEpisode.make(from: revisited, day: Self.day)
        XCTAssertEqual(made.map(ids), [[revisited[0].id, revisited[2].id], ids(before)])
        XCTAssertEqual(made.last?.id, before.id)
        XCTAssertEqual(Set(made.map(\.id)).count, 2)
        // What began the day before counts only for when it was seen on this one.
        let old = ContextEpisode.make(from: [page(1, at: 60, from: -300, "Morning")], day: Self.day)
        XCTAssertEqual(old.map(\.start), [Self.day.start.addingTimeInterval(3_600)])
    }

    func testEpisodesNeverSayWhatWasWrittenCopiedOrReceived() throws {
        let secret = "MeetAtTheOldHarbor"
        let covered = entry(5, at: 8, secret, kind: .notification, app: "Messages", text: secret)
        let alone = entry(6, at: 300, secret, kind: .notification, app: "Messages", text: secret)
        let made = ContextEpisode.make(
            from: [
                page(1, at: 2, "Fix sizing"), page(2, at: 6, "Check notes"),
                entry(3, at: 7, "Reply", kind: .draftInput, app: "Mail", text: secret),
                entry(4, at: 9, "", kind: .clipboard, app: "Mail", text: secret), covered, alone,
            ], day: Self.day)
        // A notification joins the episode it came in, and never makes one.
        let episode = try XCTUnwrap(made.first)
        XCTAssertEqual(made.count, 1)
        XCTAssertTrue(ids(episode).contains(covered.id))
        XCTAssertFalse(ids(episode).contains(alone.id))
        for shown in [episode.title, episode.summary, episode.question, covered.discreetHeading] {
            XCTAssertFalse(shown.contains(secret), shown)
        }
        XCTAssertTrue(episode.summary.contains("Fix sizing"), episode.summary)
    }
}
