import Darwin
import Foundation
import Synchronization

/// Lightweight local-only `0600` Unix domain socket JSON-line server used by `Ohm.app`
/// and `ohmd` to let the `ohm` CLI configure Device Link hosting, pairing, and peer sync without UI clicks.
///
/// Security & concurrency properties:
/// - `0700` parent directory and `0600` socket file; `stop()` checks dev/inode before unlinking.
/// - Serves only the person's own account.
/// - Requires a constant-time match against the `0600` session nonce when `requiredNonce` is set.
/// - Dispatches each client off the accept queue with a bounded concurrency cap (16) and a
///   single `poll`-enforced total deadline across read + write so one slow client never stalls others.
public final class LocalUnixJSONControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (String, String) async -> String

    enum ControlError: LocalizedError {
        case socketCreationFailed(Int32)
        case pathTooLong
        case bindFailed(Int32)
        case listenFailed(Int32)

        var errorDescription: String? {
            switch self {
            case .socketCreationFailed(let e): return "socket() failed (errno \(e))"
            case .pathTooLong: return "control socket path exceeds sun_path limit"
            case .bindFailed(let e): return "bind() failed (errno \(e))"
            case .listenFailed(let e): return "listen() failed (errno \(e))"
            }
        }
    }

    private static let maxConcurrentClients = 16

    private let socketURL: URL
    private let requiredNonce: String?
    private let maxLineBytes: Int
    private let readTimeout: Duration
    private let handler: Handler
    private let acceptQueue = DispatchQueue(label: "app.ohm.local.control.accept", qos: .userInitiated)
    private let ioQueue = DispatchQueue(
        label: "app.ohm.local.control.io",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let state = Mutex<(stopped: Bool, fds: Set<Int32>)>((false, []))
    private var acceptSource: DispatchSourceRead?
    private var boundSocket: (path: String, dev: dev_t, ino: ino_t)?

    public init(
        socketURL: URL, requiredNonce: String? = nil, maxLineBytes: Int = 128 * 1024,
        readTimeout: Duration = .seconds(30), handler: @escaping Handler
    ) {
        self.socketURL = socketURL.standardizedFileURL
        self.requiredNonce = requiredNonce
        self.maxLineBytes = maxLineBytes
        self.readTimeout = readTimeout
        self.handler = handler
    }

    public func start() throws {
        let dir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        unlink(socketURL.path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError.socketCreationFailed(errno) }
        guard UnixSocket.fits(socketURL.path) else {
            Darwin.close(fd)
            throw ControlError.pathTooLong
        }
        SubprocessLifecycle.disableSigpipe(fd: fd)
        guard UnixSocket.bind(fd, to: socketURL.path) else {
            let err = errno
            Darwin.close(fd)
            throw ControlError.bindFailed(err)
        }
        chmod(socketURL.path, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            unlink(socketURL.path)
            throw ControlError.listenFailed(err)
        }
        var st = stat()
        if lstat(socketURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK {
            boundSocket = (socketURL.path, st.st_dev, st.st_ino)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let clientFD = Darwin.accept(fd, nil, nil)
            guard clientFD >= 0 else { return }
            SubprocessLifecycle.disableSigpipe(fd: clientFD)
            var uid: uid_t = 0
            var gid: gid_t = 0
            let flags = fcntl(clientFD, F_GETFL, 0)
            guard getpeereid(clientFD, &uid, &gid) == 0, uid == geteuid(),
                flags >= 0, fcntl(clientFD, F_SETFL, flags | O_NONBLOCK) == 0,
                self.registerClientFD(clientFD)
            else {
                Darwin.close(clientFD)
                return
            }
            self.ioQueue.async { [weak self] in
                self?.handleClientOffAcceptQueue(fd: clientFD)
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        acceptSource = source
        source.resume()
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        state.withLock { s in
            s.stopped = true
            for fd in s.fds {
                Darwin.shutdown(fd, SHUT_RDWR)
            }
        }
        if let bound = boundSocket {
            var st = stat()
            if lstat(bound.path, &st) == 0,
                (st.st_mode & S_IFMT) == S_IFSOCK,
                st.st_dev == bound.dev,
                st.st_ino == bound.ino
            {
                unlink(bound.path)
            }
            boundSocket = nil
        }
    }

    private func isStopped() -> Bool {
        state.withLock { $0.stopped }
    }

    private func registerClientFD(_ fd: Int32) -> Bool {
        state.withLock { s in
            guard !s.stopped, s.fds.count < Self.maxConcurrentClients else { return false }
            s.fds.insert(fd)
            return true
        }
    }

    private func closeClientFD(_ fd: Int32) {
        let shouldClose = state.withLock { $0.fds.remove(fd) != nil }
        if shouldClose {
            Darwin.close(fd)
        }
    }

    private func handleClientOffAcceptQueue(fd: Int32) {
        let deadline = ContinuousClock.now + readTimeout
        guard
            let line = Self.readLineBounded(
                fd: fd,
                maxBytes: maxLineBytes,
                deadline: deadline,
                isStopped: { self.isStopped() }
            ),
            let req = OhmJSON.parseObject(line),
            let action = req["action"] as? String
        else {
            closeClientFD(fd)
            return
        }

        if let expected = requiredNonce {
            let provided = (req["nonce"] as? String) ?? ""
            guard Self.constantTimeEqual(provided, expected) else {
                let denied = Data(
                    (OhmJSON.string([
                        "ok": false,
                        "error": "Unauthorized: missing or invalid Ohm session key.",
                    ]) + "\n").utf8
                )
                _ = Self.writeAllBounded(fd: fd, data: denied, deadline: deadline, isStopped: { self.isStopped() })
                closeClientFD(fd)
                return
            }
        }

        let handler = self.handler
        let writeQueue = self.ioQueue
        Task { [weak self] in
            let replyJSON = await handler(action, line)
            let data = Data((replyJSON + "\n").utf8)
            writeQueue.async { [weak self] in
                guard let self else { return }
                defer { self.closeClientFD(fd) }
                guard !self.isStopped() else { return }
                let writeDeadline = ContinuousClock.now + .seconds(10)
                _ = Self.writeAllBounded(
                    fd: fd,
                    data: data,
                    deadline: writeDeadline,
                    isStopped: { self.isStopped() }
                )
            }
        }
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private static func remainingMilliseconds(until deadline: ContinuousClock.Instant) -> Int32? {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return nil }
        let (seconds, attoseconds) = remaining.components
        let clampedSeconds = min(seconds, Int64(Int32.max / 1000))
        let ms = clampedSeconds * 1000 + (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
        return Int32(clamping: max(1, ms))
    }

    private static func readLineBounded(
        fd: Int32,
        maxBytes: Int,
        deadline: ContinuousClock.Instant,
        isStopped: () -> Bool
    ) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            guard !isStopped(), let timeoutMs = remainingMilliseconds(until: deadline) else { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, timeoutMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { return nil }
            guard !isStopped(), (pfd.revents & Int16(POLLIN | POLLHUP)) != 0 else { return nil }
            let remaining = maxBytes - data.count + 1
            let toRead = min(buffer.count, remaining)
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!, toRead)
            }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return nil
            }
            if n == 0 {
                return data.isEmpty ? nil : String(data: data, encoding: .utf8)
            }
            if let nl = buffer[..<n].firstIndex(of: 0x0A) {
                guard data.count + nl <= maxBytes else { return nil }
                data.append(contentsOf: buffer[..<nl])
                return String(data: data, encoding: .utf8)
            }
            if data.count + n > maxBytes { return nil }
            data.append(contentsOf: buffer[..<n])
        }
    }

    private static func writeAllBounded(
        fd: Int32,
        data: Data,
        deadline: ContinuousClock.Instant,
        isStopped: () -> Bool
    ) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                guard !isStopped(), let timeoutMs = remainingMilliseconds(until: deadline) else { return false }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = Darwin.poll(&pfd, 1, timeoutMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if ready == 0 { return false }
                guard !isStopped() else { return false }
                if (pfd.revents & Int16(POLLOUT)) == 0 {
                    if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 { return false }
                    continue
                }
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }
}
