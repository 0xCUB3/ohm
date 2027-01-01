import OhmCore
import OhmDeviceLink
import UIKit
import XCTest

@testable import OhmMobile

@MainActor
final class MobileAskPicturesTests: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-ask-pics-\(UUID().uuidString)")
    private lazy var archive = OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testPictureOnlyDraftSurvivesReloadAndQueuesAFollowUpWithItsOwnPicture() async throws {
        let first = try picture("first.png")
        let second = try picture("second.png")
        let spaceID = UUID()
        let draft = makeStore()
        draft.setAttachments([first, second], for: spaceID)
        draft.saveNow()
        let edited = makeStore()
        XCTAssertEqual(edited.attachments(for: spaceID), [first, second])
        edited.setAttachments([first], for: spaceID)
        edited.saveNow()

        var presentation = BrowserPresentation()
        _ = presentation.send(.moved(to: .init(spaceID: spaceID, tabID: nil, isLocked: false, canAsk: true)))
        let effects = presentation.send(.send(id: UUID(), text: "", isReady: true, steers: false, hasMore: true))
        guard case .ask(let prompt) = try XCTUnwrap(effects.first) else {
            return XCTFail("Expected .ask effect for picture-only send.")
        }
        XCTAssertEqual(prompt.text, "")

        let backend = CapturingAskBackend()
        let store = makeStore(backend)
        await store.refreshProviders()
        XCTAssertEqual(store.attachments(for: spaceID), [first])
        let thread = store.startThread(in: spaceID, adoptsUnsavedComposer: true)
        let pictures = store.attachments(for: thread.id)
        XCTAssertEqual(pictures, [first])
        XCTAssertTrue(store.submit(prompt: prompt.text, in: thread.id, attachments: pictures))
        try await waitUntil { backend.requests.count == 1 }
        store.saveNow()
        let sent = makeStore()
        XCTAssertTrue(sent.attachments(for: spaceID).isEmpty)
        XCTAssertTrue(sent.attachments(for: thread.id).isEmpty)
        XCTAssertEqual(sent.thread(thread.id)?.turns.last?.attachments, [first])

        // While the first turn is still working, a picture-only follow-up queues with its picture intact.
        XCTAssertTrue(store.submit(prompt: "", in: thread.id, attachments: [second]))
        XCTAssertEqual(store.queuedFollowUps(in: thread.id).count, 1)
        XCTAssertEqual(store.queuedFollowUps(in: thread.id).first?.attachments, [second])
        XCTAssertTrue(store.attachments(for: thread.id).isEmpty)

        backend.finish()
        try await waitUntil { backend.requests.count == 2 }
        XCTAssertEqual(backend.requests.map(\.attachments), [[first], [second]])
        backend.finish()
    }

    // MARK: - Fixtures

    private func makeStore(_ backend: CapturingAskBackend = CapturingAskBackend()) -> AskSessionStore {
        let store = AskSessionStore(
            local: backend, remote: backend,
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: archive)
        store.isSpaceLocked = { _ in false }
        return store
    }

    private func picture(_ name: String) throws -> BrowserAskAttachment {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: name)
        try UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { _ in }.write(to: file)
        return BrowserAskAttachment(fileURL: file)
    }
}

@MainActor
final class CapturingAskBackend: BrowserAskBackend {
    private var pending: AsyncStream<BrowserAskEvent>.Continuation?
    private(set) var requests: [BrowserAskTurnRequest] = []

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
        return AsyncStream { pending = $0 }
    }

    func finish() {
        pending?.yield(.textDelta("Done"))
        pending?.finish()
        pending = nil
    }

    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool { false }
    func shutdown() async { finish() }
}
