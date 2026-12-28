import Foundation
import OhmCore
import OhmDeviceLink
import XCTest

@testable import OhmMobile

@MainActor
final class MobileAskPicturesTests: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-ask-pics-\(UUID().uuidString)")
    private lazy var archive = OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testDraftKeepsAndForgetsAttachmentsAcrossReload() throws {
        let firstFile = try makePNG(named: "first.png")
        let secondFile = try makePNG(named: "second.png")
        let first = BrowserAskAttachment(fileURL: firstFile)
        let second = BrowserAskAttachment(fileURL: secondFile)
        let spaceID = UUID()

        let backend = CapturingAskBackend()
        let firstStore = makeStore(remote: backend)
        firstStore.setAttachments([first, second], for: spaceID)
        firstStore.saveNow()

        let reloaded = makeStore(remote: CapturingAskBackend())
        XCTAssertEqual(reloaded.attachments(for: spaceID), [first, second])

        // Removing a draft attachment forgets it on reload.
        reloaded.setAttachments([second], for: spaceID)
        reloaded.saveNow()
        let afterRemove = makeStore(remote: CapturingAskBackend())
        XCTAssertEqual(afterRemove.attachments(for: spaceID), [second])

        // Sending adopts the draft into the thread, keeps it on the turn, and forgets it from the draft.
        let thread = afterRemove.startThread(in: spaceID, on: nil, adoptsUnsavedComposer: true)
        XCTAssertEqual(afterRemove.attachments(for: thread.id), [second])
        XCTAssertTrue(afterRemove.submit(prompt: "", in: thread.id, attachments: [second]))
        afterRemove.saveNow()

        let afterSend = makeStore(remote: CapturingAskBackend())
        XCTAssertTrue(afterSend.attachments(for: spaceID).isEmpty)
        XCTAssertTrue(afterSend.attachments(for: thread.id).isEmpty)
        XCTAssertEqual(afterSend.thread(thread.id)?.turns.last?.attachments, [second])
    }

    func testPictureOnlyTurnAndQueuedFollowUpCarryPicturesToBackend() async throws {
        let firstFile = try makePNG(named: "shot-1.png")
        let secondFile = try makePNG(named: "shot-2.png")
        let first = BrowserAskAttachment(fileURL: firstFile)
        let second = BrowserAskAttachment(fileURL: secondFile)
        let spaceID = UUID()

        var presentation = BrowserPresentation()
        _ = presentation.apply(.moved(to: .init(spaceID: spaceID, tabID: nil, isLocked: false, canAsk: true)))
        _ = presentation.apply(.ask(at: .new, about: nil, takesKeyboard: false))
        let effects = presentation.apply(
            .send(id: UUID(), isReady: true, steers: false, hasQuotes: false, hasAttachments: true))
        guard case .ask(let prompt) = try XCTUnwrap(effects.first) else {
            return XCTFail("Expected .ask effect for picture-only send.")
        }
        XCTAssertEqual(prompt.text, "")

        let backend = CapturingAskBackend(holdsOpen: true)
        let store = makeStore(remote: backend)
        await store.refreshProviders()
        let thread = store.startThread(in: spaceID, on: nil, adoptsUnsavedComposer: true)

        XCTAssertTrue(store.submit(prompt: prompt.text, in: thread.id, attachments: [first]))
        await Task.yield()
        XCTAssertEqual(backend.requests.count, 1)
        XCTAssertEqual(backend.requests.first?.attachments, [first])
        XCTAssertEqual(store.thread(thread.id)?.turns.last?.attachments, [first])
        XCTAssertEqual(store.thread(thread.id)?.title, String(localized: "New Chat"))

        // While the first turn is still working, a picture-only follow-up queues with its picture intact.
        XCTAssertTrue(store.submit(prompt: "", in: thread.id, attachments: [second]))
        XCTAssertEqual(store.queuedFollowUps(in: thread.id).count, 1)
        XCTAssertEqual(store.queuedFollowUps(in: thread.id).first?.attachments, [second])
        XCTAssertTrue(store.attachments(for: thread.id).isEmpty)

        backend.finishAll()
        for _ in 0..<80 where backend.requests.count < 2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(backend.requests.count, 2)
        if backend.requests.count >= 2 {
            XCTAssertEqual(backend.requests[1].attachments, [second])
        }
    }

    // MARK: - Fixtures

    private func makeStore(remote: CapturingAskBackend) -> AskSessionStore {
        let store = AskSessionStore(
            local: remote, remote: remote,
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: archive)
        store.isSpaceLocked = { _ in false }
        return store
    }

    private func makePNG(named name: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: name)
        // Minimal valid 1x1 PNG.
        let bytes: [UInt8] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ]
        try Data(bytes).write(to: file)
        return file
    }
}

@MainActor
private final class CapturingAskBackend: BrowserAskBackend {
    private let holdsOpen: Bool
    private var continuations: [AsyncStream<BrowserAskEvent>.Continuation] = []
    private(set) var requests: [BrowserAskTurnRequest] = []

    init(holdsOpen: Bool = false) { self.holdsOpen = holdsOpen }

    func providers() async -> [BrowserAskProvider] {
        [
            BrowserAskProvider(
                id: "test", title: "Test", symbol: "cpu",
                models: [
                    BrowserAskModel(id: "default", title: "Default", efforts: [], defaultEffortID: nil, isDefault: true)
                ],
                isReady: true, status: nil)
        ]
    }

    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        requests.append(request)
        return AsyncStream { continuation in
            if holdsOpen {
                continuations.append(continuation)
            } else {
                continuation.yield(.textDelta("OK"))
                continuation.finish()
            }
        }
    }

    func finishAll() {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.yield(.textDelta("Done"))
            continuation.finish()
        }
    }

    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool { false }
    func shutdown() async {}
}
