import Foundation
import OhmCore
import OhmDeviceLink
import XCTest

@testable import OhmMobile

/// A phone has one Mac move a chat to another, and only ever holds copies of it.
@MainActor
final class MobileAskMovingTests: XCTestCase {
    private final class TwoMacsBackend: BrowserAskBackend {
        var answer: CheckedContinuation<ChatMoveAnswer, Never>?
        var tell: (@MainActor (ChatMoveProgress) -> Void)?
        var asked: (request: ChatMoveRequest, mac: UUID)?
        var stopped: [UUID] = []

        func providers() async -> [BrowserAskProvider] { [] }
        func run(_: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> { AsyncStream { $0.finish() } }
        func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
        func answer(approvalID _: UUID, allowed _: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool { false }
        func shutdown() async {}

        func moveChat(
            _ request: ChatMoveRequest, on mac: UUID, onProgress: @escaping @MainActor (ChatMoveProgress) -> Void
        ) async throws -> ChatMoveAnswer {
            (asked, tell) = ((request, mac), onProgress)
            return await withCheckedContinuation { answer = $0 }
        }

        func stopMove(of sessionID: UUID, on _: UUID) async -> Bool {
            stopped.append(sessionID)
            answer?.resume(returning: .refused("Canceled"))
            return true
        }
    }

    private let directory = FileManager.default.temporaryDirectory.appending(path: "moving-\(UUID().uuidString)")
    private let (book, mini, session) = (UUID(), UUID(), UUID())
    private let backend = TwoMacsBackend()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func makeStore() -> (AskSessionStore, BrowserAskThread) {
        let bridge = OhmDeviceLinkBridge(archive: .init(url: directory.appending(path: "paired.json")))
        for id in [book, mini] {
            let identity = DeviceIdentity(name: "Mac", kind: .macDesktop)
            bridge.remember(
                LinkedDevice(
                    id: id, name: identity.name, kind: identity.kind, publicKeyFingerprint: identity.fingerprint,
                    publicKeyData: identity.publicKeyData, grantedScope: .approve))
        }
        let store = AskSessionStore(
            local: nil, remote: backend, deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: .init(url: directory.appending(path: "threads.json")))
        let turn = BrowserAskTurn(
            id: UUID(), prompt: "Plan", reply: "Done", state: .done, host: .init(deviceID: book))
        let chat = BrowserAskThread(
            id: session, title: "Trip", hostDeviceID: book, remoteSessionID: session, turns: [turn], hasUnread: true)
        store.threads = [chat]
        return (store, chat)
    }

    private func settle(_ isDone: () -> Bool) async {
        for _ in 0..<200 where !isDone() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone())
    }

    func testAChatMovesBetweenTwoMacsAndOpensAtOnce() async throws {
        let (store, chat) = makeStore()
        store.setDraft("And then", for: chat.id)
        store.move(chat.id, to: .init(id: mini, name: "Mini", symbol: "macmini", isReachable: true))
        // A Mac that hasn't said how the move goes may be one that can't be told to stop.
        XCTAssertEqual(store.transit(of: chat.id)?.canStop, false)
        await settle { backend.tell != nil }
        XCTAssertEqual(backend.asked?.mac, book)
        XCTAssertEqual(backend.asked?.request.destination, mini)
        backend.tell?(.init(.sending, fraction: 0.25))
        XCTAssertEqual(store.transit(of: chat.id)?.canStop, true)
        backend.tell?(.opening)
        XCTAssertEqual(store.transit(of: chat.id)?.canStop, false)

        let (there, turn) = (UUID(), UUID())
        backend.answer?.resume(
            returning: .moved(sessionID: there, leftBehind: [], chat: .init(path: "/trip", turnIDs: [turn])))
        await settle { store.moves[chat.id] == .done(there) }
        XCTAssertEqual(store.threads.map(\.id), [there])
        let arrived = try XCTUnwrap(store.thread(there))
        XCTAssertEqual(arrived.hostDeviceID, mini)
        XCTAssertEqual(arrived.turns.first?.host?.deviceID, book)
        XCTAssertEqual(store.draft(for: there), "And then")
    }

    func testACanceledMoveKeepsTheCopy() async throws {
        let (store, chat) = makeStore()
        store.move(chat.id, to: .init(id: mini, name: "Mini", symbol: "macmini", isReachable: true))
        await settle { backend.tell != nil }
        XCTAssertEqual(AgentRun(chat, in: store, isHidden: false)?.state, .finished)
        XCTAssertEqual(store.shellSummary(for: chat.id)?.canSettle, false)
        XCTAssertFalse(store.canSettle(chat))
        XCTAssertFalse(store.settleThread(chat.id))
        XCTAssertFalse(
            AskChatSwipes.standard.buttons(for: chat, settleBlocker: store.settleBlocker(for: chat)).contains(.settle)
        )
        store.stopMove(of: chat.id)
        XCTAssertTrue(backend.stopped.isEmpty)
        backend.tell?(.packing)
        store.stopMove(of: chat.id)
        await settle { store.moves[chat.id] == nil }
        XCTAssertEqual(backend.stopped, [session])
        XCTAssertTrue(store.canSettle(chat))
        XCTAssertEqual(store.threads.map(\.id), [chat.id])
    }
}
