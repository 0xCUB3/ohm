import Darwin
import Foundation
import Synchronization

/// Where an agent's offers go, heard while its turns run and between them.
public final class HarnessOffers: Sendable {
    private let listener = Mutex<(@Sendable (HarnessOffer) -> Void)?>(nil)

    public init() {}

    public func listen(_ listener: @escaping @Sendable (HarnessOffer) -> Void) {
        self.listener.withLock { $0 = listener }
    }

    /// Passes `offer` on. Only Full Access has commands, which can name another agent or run a shell of their own.
    func take(_ offer: HarnessOffer, in mode: HarnessPermissionMode) {
        if case .commands = offer, mode != .fullAccess { return }
        listener.withLock { $0 }?(offer)
    }
}

/// Reads what a kept agent says between turns, when an offer often comes, and keeps the rest for the next turn.
final class IdleReader: Sendable {
    private struct State {
        var incoming: LineBuffer
        var kept = LineBuffer()
        var keptBytes = 0
    }

    /// What it keeps before it leaves the rest with the agent.
    private static let maxKeptBytes = 1024 * 1024

    private let source: any DispatchSourceRead
    private let state: Mutex<State>
    private let hears: @Sendable ([String: Any]) -> Bool

    /// `hears` answers whether a message was an offer, and so nothing the next turn needs.
    init(fd: Int32, unread: LineBuffer, hears: @escaping @Sendable ([String: Any]) -> Bool) {
        // Its own descriptor, since the session may close the other while the source still watches it.
        let watched = dup(fd)
        source = DispatchSource.makeReadSource(
            fileDescriptor: watched, queue: DispatchQueue(label: "app.ohm.agent.idle", qos: .utility))
        state = Mutex(State(incoming: unread))
        self.hears = hears
        state.withLock { sort(&$0) }
        source.setEventHandler { [weak self] in self?.read(watched) }
        source.setCancelHandler { close(watched) }
        source.resume()
    }

    /// Stops reading, and answers with what the next turn has yet to read.
    func stop() -> LineBuffer {
        source.cancel()
        return state.withLock { state in
            guard !state.incoming.didExceedLimit else { return state.incoming }
            if let rest = state.incoming.takeRemainder() { state.kept.append(rest) }
            return state.kept
        }
    }

    private func read(_ fd: Int32) {
        state.withLock { state in
            guard !source.isCancelled else { return }
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { return }
            guard count > 0, state.incoming.append(chunk[..<count]) else { return source.cancel() }
            sort(&state)
            if state.keptBytes > Self.maxKeptBytes { source.cancel() }
        }
    }

    private func sort(_ state: inout State) {
        while let line = state.incoming.nextLine() {
            if let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], hears(message) {
                continue
            }
            state.kept.append(line + [0x0A])
            state.keptBytes += line.count
        }
    }
}
