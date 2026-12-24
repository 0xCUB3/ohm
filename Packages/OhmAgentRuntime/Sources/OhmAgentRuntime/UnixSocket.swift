import Darwin
import Foundation
import OhmCore
import Synchronization

/// `AF_UNIX` addresses, which C hands over as a fixed array of bytes.
enum UnixSocket {
    /// Whether `path` fits in an address.
    static func fits(_ path: String) -> Bool {
        path.utf8CString.count <= MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    }

    static func bind(_ fd: Int32, to path: String) -> Bool { call(Darwin.bind, fd, path) }
    static func connect(_ fd: Int32, to path: String) -> Bool { call(Darwin.connect, fd, path) }

    private static func call(
        _ body: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32, _ fd: Int32, _ path: String
    ) -> Bool {
        guard fits(path) else {
            errno = ENAMETOOLONG
            return false
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            path.utf8CString.withUnsafeBytes { bytes.copyMemory(from: $0) }
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }
}

/// A connected socket several threads use, whose descriptor closes once, after the last call on it returned.
final class SharedSocket: Sendable {
    /// How far it is shut, which only grows.
    private enum Phase: Int {
        case open, writeShut, shut, closed
    }

    let fd: Int32
    private let writeLock = Mutex<Void>(())
    /// The calls in `uses` keep the descriptor open until they return.
    private let state = Mutex<(phase: Phase, uses: Int)>((.open, 0))

    init(fd: Int32) { self.fd = fd }

    /// Whether nothing more goes either way.
    var isDown: Bool { state.withLock { $0.phase.rawValue >= Phase.shut.rawValue } }

    /// Writes all of `data`, one caller at a time, or shuts the socket down once `beforeShutdown` ran.
    @discardableResult
    func write(_ data: Data, beforeShutdown: (() -> Void)? = nil) -> Bool {
        writeLock.withLock { _ in
            let isOpen = state.withLock { state in
                if state.phase == .open { state.uses += 1 }
                return state.phase == .open
            }
            guard isOpen else { return false }
            defer { end() }
            if PrivateFile.writeAll(data, to: fd) { return true }
            beforeShutdown?()
            shutdown()
            return false
        }
    }

    func shutdownWrite() { shut(to: .writeShut, SHUT_WR) }
    func shutdown() { shut(to: .shut, SHUT_RDWR) }

    func close() {
        let was = state.withLock { state in
            defer { state.phase = .closed }
            if state.phase != .closed { state.uses += 1 }
            return state.phase
        }
        guard was != .closed else { return }
        if was != .shut { _ = Darwin.shutdown(fd, SHUT_RDWR) }
        end()
    }

    private func shut(to phase: Phase, _ how: Int32) {
        let isFurther = state.withLock { state in
            guard state.phase.rawValue < phase.rawValue else { return false }
            state.phase = phase
            state.uses += 1
            return true
        }
        guard isFurther else { return }
        _ = Darwin.shutdown(fd, how)
        end()
    }

    private func end() {
        let closes = state.withLock { state in
            state.uses -= 1
            return state.phase == .closed && state.uses == 0
        }
        if closes { _ = Darwin.close(fd) }
    }
}
