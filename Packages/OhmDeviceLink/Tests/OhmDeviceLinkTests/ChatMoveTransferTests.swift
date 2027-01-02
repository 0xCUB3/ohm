import Foundation
import OhmCore
import OhmDeviceLinkHost
import Synchronization
import Testing

@testable import OhmDeviceLink

@Suite("Files of a chat that moves")
struct ChatMoveTransferTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ohm-transfer-\(UUID().uuidString)")
    private var scratch: ChatMoveScratch { ChatMoveScratch(root: root.appending(path: "arriving")) }

    private func bytes(_ count: Int, seed: UInt64) -> Data {
        var state = seed
        return Data(
            (0..<count).map { _ in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return UInt8(truncatingIfNeeded: state >> 33)
            })
    }

    private func write(_ files: [String: Data]) throws -> [String: URL] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try files.reduce(into: [:]) { urls, file in
            let url = root.appending(path: file.key)
            try file.value.write(to: url)
            urls[file.key] = url
        }
    }

    @Test("Parts that overtake each other make the same file, and a missing or changed one is noticed")
    func outOfOrder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let size = ChatMoveUpload.pieceSize
        let sent = [
            "noise": bytes(size * 5 + 77, seed: 3), "words": Data(repeating: 65, count: size * 2), "empty": Data(),
        ]
        let id = UUID()
        let pieces = Mutex<[ChatMovePiece]>([])
        let counted = Mutex(0)
        let files = try await ChatMoveUpload(moveID: id, isParallel: true) { piece in
            pieces.withLock { $0.append(piece) }
        }.send(try write(sent)) { count in counted.withLock { $0 += count } }
        #expect(counted.withLock { $0 } == sent.values.reduce(0) { $0 + $1.count })
        let all = pieces.withLock { $0 }
        #expect(all.filter { $0.isCompressed == true }.allSatisfy { $0.name == "words" && $0.data.count < 5_000 })

        for piece in all.reversed() + all.prefix(2) { #expect(scratch.take(piece)) }
        #expect(scratch.isWhole(files, of: id))
        for (name, data) in sent {
            #expect(try Data(contentsOf: scratch.folder(for: id).appending(path: name)) == data)
        }

        let other = UUID()
        for var piece in all where !(piece.name == "noise" && piece.offset == size) {
            piece.moveID = other
            #expect(scratch.take(piece))
        }
        // As long as it should be, with a hole where a part is missing.
        #expect(!scratch.isWhole(files, of: other))
        scratch.drop(other)
        #expect(!scratch.isWhole(files, of: other) && scratch.isWhole(files, of: id))
        for name in ["../up", ".hidden", "a/b", ""] {
            #expect(!scratch.take(.init(moveID: id, name: name, offset: 0, data: Data())))
        }
        #expect(!scratch.take(.init(moveID: id, name: "a", offset: -1, data: Data())))
        #expect(!scratch.take(.init(moveID: id, name: "a", offset: 0, data: Data([1, 2]), isCompressed: true)))
    }

    @Test("A Mac that takes files only in order gets them so, one part at a time and as they are")
    func inOrder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let pieces = Mutex<[ChatMovePiece]>([])
        let underway = Mutex(0)
        _ = try await ChatMoveUpload(moveID: UUID(), isParallel: false) { piece in
            #expect(
                underway.withLock {
                    $0 += 1
                    return $0
                } == 1)
            await Task.yield()
            pieces.withLock { $0.append(piece) }
            underway.withLock { $0 -= 1 }
        }.send(try write(["words": Data(repeating: 65, count: ChatMoveUpload.pieceSize * 3 + 1)]))
        let all = pieces.withLock { $0 }
        #expect(all.map(\.offset) == (0...3).map { $0 * ChatMoveUpload.pieceSize })
        #expect(all.allSatisfy { $0.isCompressed == nil })
    }

    @Test("A cancelled upload stops sending")
    func cancelled() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try write(["noise": bytes(ChatMoveUpload.pieceSize * 12, seed: 5)])
        let count = Mutex(0)
        let upload = Task {
            try await ChatMoveUpload(moveID: UUID(), isParallel: true) { _ in
                count.withLock { $0 += 1 }
                try await Task.sleep(for: .seconds(60))
            }.send(files)
        }
        while count.withLock({ $0 }) < ChatMoveUpload.window { await Task.yield() }
        upload.cancel()
        await #expect(throws: CancellationError.self) { try await upload.value }
        #expect(count.withLock { $0 } == ChatMoveUpload.window)
    }

    @Test("Only what a move left behind long ago is swept away")
    func sweep() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        #expect(scratch.take(.init(moveID: id, name: "a", offset: 0, data: Data([1]))))
        scratch.sweep()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "arriving").path).count == 1)
        scratch.sweep(now: .now + 7 * 3_600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "arriving").path).isEmpty)
    }

    @Test("Messages of a Mac that knows only the first way of moving still read, and so do newer ones there")
    func olderMacs() throws {
        struct FirstPiece: Codable, Equatable {
            var moveID: UUID
            var name: String
            var offset: Int
            var data: Data
        }
        enum FirstAnswer: Codable, Equatable {
            case moved(sessionID: UUID, leftBehind: [String])
            case needsWholeHistory
            case refused(String)
        }
        let (id, codec) = (UUID(), DeviceLinkCodec.self)
        let old = FirstPiece(moveID: id, name: "a", offset: 3, data: Data([1, 2]))
        let piece = try codec.decode(ChatMovePiece.self, from: codec.encode(old))
        #expect(piece == ChatMovePiece(moveID: id, name: "a", offset: 3, data: Data([1, 2])))
        #expect(try codec.decode(FirstPiece.self, from: codec.encode(piece)) == old)

        let answer = ChatMoveAnswer.moved(sessionID: id, leftBehind: ["x"], chat: .init(path: "/p", turnIDs: [id]))
        #expect(try codec.decode(ChatMoveAnswer.self, from: codec.encode(answer)) == answer)
        let first = FirstAnswer.moved(sessionID: id, leftBehind: ["x"])
        #expect(try codec.decode(FirstAnswer.self, from: codec.encode(answer)) == first)
        #expect(
            try codec.decode(ChatMoveAnswer.self, from: codec.encode(first)) == .moved(sessionID: id, leftBehind: ["x"])
        )

        let arrival = Data(#"{"moveID":"\#(id)","path":"/p"}"#.utf8)
        #expect(try codec.decode(ChatMoveArrival.self, from: arrival) == .init(moveID: id, folder: nil, path: "/p"))
    }

    @Test("A part goes over the link as it is, without growing")
    func plainBytes() throws {
        let data = bytes(512 * 1024, seed: 9)
        let piece = ChatMovePiece(moveID: UUID(), name: "a", offset: 512, data: data, isCompressed: true)
        let call = LinkCall(
            capability: "agents", method: ChatMoveWire.bytesMethod, payload: try ChatMoveWire.encode(piece))
        let frame = try LinkWireMessage.data(call).encoded()
        #expect(frame.count < data.count + 500)
        let read = try LinkWireMessage.decoded(from: frame)
        #expect(read == .data(call))
        guard case .data(let arrived) = read else { return }
        #expect(try ChatMoveWire.piece(from: arrived.payload) == piece)
        #expect(throws: (any Error).self) { try LinkWireMessage.decoded(from: frame.prefix(40)) }
        #expect(throws: (any Error).self) { try LinkWireMessage.decoded(from: Data([1])) }
    }
}
