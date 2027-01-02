import Darwin
import Foundation
@_exported import OhmCore
import Synchronization

/// Shared process-group termination, reaping, pipe, path, and URL helpers for subprocess harness transports.
public enum SubprocessLifecycle {
    // MARK: - Types

    struct SpawnedChild: Sendable {
        let pid: pid_t
        let stdout: Int32
        let stdin: Int32?
        let stderr: Int32?
    }

    struct SpawnError: Error {
        let status: Int32
        var reason: String {
            status == ENOENT ? "the program it runs with is missing" : String(cString: strerror(status))
        }
    }

    struct PersistentChild: Sendable {
        let pid: pid_t
        let inWriteFD: Int32
        let outReadFD: Int32
        let stderr: StderrTail
    }

    /// Drains and closes a pipe on a background thread using non-blocking `poll()`.
    /// Without `headBytes`, keeps the first `cap` bytes; with `0 < headBytes < cap`, keeps a head + tail window.
    final class CappedOutput: Sendable {
        private struct State {
            var head = Data()
            var tail: [UInt8] = []
            var tailWrite = 0
            var dropped = 0
            var truncated = false
            var stop = false
        }

        private let headCap: Int
        private let tailCap: Int
        private let useHeadTail: Bool
        private let state = Mutex(State())

        init(fd: Int32, cap: Int, headBytes: Int? = nil, group: DispatchGroup) {
            let safeCap = max(0, cap)
            if let headBytes, headBytes > 0, headBytes < safeCap {
                (headCap, tailCap, useHeadTail) = (headBytes, safeCap - headBytes, true)
            } else {
                (headCap, tailCap, useHeadTail) = (safeCap, 0, false)
            }
            _ = SubprocessLifecycle.setNonBlocking(fd: fd)
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                var buffer = [UInt8](repeating: 0, count: 16 * 1024)
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                readLoop: while true {
                    let count = Darwin.read(fd, &buffer, buffer.count)
                    switch count {
                    case 1...: state.withLock { append(buffer[0..<count], to: &$0) }
                    case ..<0 where errno == EINTR: continue
                    case ..<0 where errno == EAGAIN || errno == EWOULDBLOCK:
                        if state.withLock({ $0.stop }) { break readLoop }
                        pfd.revents = 0
                        _ = Darwin.poll(&pfd, 1, 50)
                    default: break readLoop
                    }
                }
                close(fd)
                group.leave()
            }
        }

        private func append(_ bytes: ArraySlice<UInt8>, to output: inout State) {
            let taken = min(bytes.count, max(headCap - output.head.count, 0))
            let split = bytes.index(bytes.startIndex, offsetBy: taken)
            if taken > 0 { output.head.append(contentsOf: bytes[..<split]) }
            guard taken < bytes.count else { return }
            guard useHeadTail, tailCap > 0 else {
                output.truncated = true
                return
            }
            var rest = bytes[split...]
            if output.tail.count < tailCap {
                let end = rest.index(rest.startIndex, offsetBy: min(tailCap - output.tail.count, rest.count))
                output.tail.append(contentsOf: rest[..<end])
                rest = rest[end...]
            }
            guard !rest.isEmpty else { return }
            output.truncated = true
            output.dropped += rest.count
            if rest.count >= tailCap {
                output.tail.replaceSubrange(0..<tailCap, with: rest[rest.index(rest.endIndex, offsetBy: -tailCap)...])
                output.tailWrite = 0
                return
            }
            let first = min(tailCap - output.tailWrite, rest.count)
            let mid = rest.index(rest.startIndex, offsetBy: first)
            output.tail.replaceSubrange(output.tailWrite..<(output.tailWrite + first), with: rest[..<mid])
            if rest.count > first {
                output.tail.replaceSubrange(0..<(rest.count - first), with: rest[mid...])
            }
            output.tailWrite = (output.tailWrite + rest.count) % tailCap
        }

        func stopReading() { state.withLock { $0.stop = true } }

        var data: Data {
            state.withLock { output in
                guard useHeadTail else { return output.head }
                var combined = output.head
                if output.truncated {
                    combined.append(contentsOf: "\n...[truncated \(output.dropped) bytes]...\n".utf8)
                    combined.append(contentsOf: output.tail[output.tailWrite...])
                    combined.append(contentsOf: output.tail[..<output.tailWrite])
                } else {
                    combined.append(contentsOf: output.tail)
                }
                return combined
            }
        }

        var text: String { String(decoding: data, as: UTF8.self) }
        var truncated: Bool { state.withLock { $0.truncated } }
    }

    struct CapturedResult: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
        let stdoutTruncated: Bool
        let stderrTruncated: Bool
        let timedOut: Bool
        let cancelled: Bool
        let spawnError: String?

        var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
        var stderrText: String { String(decoding: stderr, as: UTF8.self) }

        static func failure(cancelled: Bool = false, spawnError: String? = nil) -> CapturedResult {
            CapturedResult(
                exitCode: -1, stdout: Data(), stderr: Data(), stdoutTruncated: false, stderrTruncated: false,
                timedOut: false, cancelled: cancelled, spawnError: spawnError)
        }
    }

    // MARK: - Static Variables

    private static let trackedPIDs = Mutex<Set<pid_t>>([])
    private static let reapedPIDs = Mutex<Set<pid_t>>([])
    private static let trackedSocketDirs = Mutex<Set<URL>>([])
    private static let responsiblePIDLookup: (@convention(c) (pid_t) -> pid_t)? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"
    ).map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }

    // MARK: - Actions

    static func registerTrackedPID(_ pid: pid_t) {
        guard pid > 0 else { return }
        reapedPIDs.withLock { _ = $0.remove(pid) }
        trackedPIDs.withLock { _ = $0.insert(pid) }
    }

    static func unregisterTrackedPID(_ pid: pid_t) {
        guard pid > 0 else { return }
        trackedPIDs.withLock { _ = $0.remove(pid) }
    }

    /// Whether process `pid` came from an agent this app started, however many shells down.
    static func belongsToAgent(_ pid: pid_t) -> Bool {
        let agents = trackedPIDs.withLock { $0 }
        var current = pid
        for _ in 0..<64 where current > 1 && current != getpid() {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            if agents.contains(current) || agents.contains(pid_t(info.pbi_pgid)) { return true }
            current = pid_t(info.pbi_ppid)
        }
        return pid != getpid() && responsiblePIDLookup?(pid) == getpid()
    }

    private static func markExited(_ pid: pid_t) {
        guard pid > 0 else { return }
        reapedPIDs.withLock { set in
            if set.count > 256 { set.removeAll() }
            set.insert(pid)
        }
        trackedPIDs.withLock { _ = $0.remove(pid) }
    }

    public static func trackSocketDirectory(_ url: URL) {
        trackedSocketDirs.withLock { _ = $0.insert(url.standardizedFileURL) }
    }

    public static func untrackSocketDirectory(_ url: URL) {
        trackedSocketDirs.withLock { _ = $0.remove(url.standardizedFileURL) }
    }

    /// Returns the oldest idle thread IDs to hibernate so at most `maxIdle` non-active, non-protected warm transports remain.
    public static func idleIDsToHibernate(
        lastUsed: [UUID: UInt64], activeIDs: Set<UUID>, protectedIDs: Set<UUID>, maxIdle: Int
    ) -> [UUID] {
        let candidates =
            lastUsed
            .filter { !activeIDs.contains($0.key) && !protectedIDs.contains($0.key) }
            .sorted { $0.value < $1.value }
        return Array(candidates.prefix(max(0, candidates.count - max(0, maxIdle))).map(\.key))
    }

    /// Synchronously terminates every tracked subprocess group in parallel and removes tracked ephemeral socket directories on shutdown.
    public static func terminateAllTrackedProcessGroupsSynchronously() {
        let pids = trackedPIDs.withLock { set -> [pid_t] in
            defer { set.removeAll() }
            return Array(set)
        }
        terminateProcessGroups(pids: pids)
        let dirs = trackedSocketDirs.withLock { set -> [URL] in
            defer { set.removeAll() }
            return Array(set)
        }
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
    }

    private static func waitPID(_ pid: pid_t, blocking: Bool) -> pid_t {
        var status: Int32 = 0
        var res: pid_t
        repeat { res = waitpid(pid, &status, blocking ? 0 : WNOHANG) } while blocking && res < 0 && errno == EINTR
        return res
    }

    /// SIGTERMs `pid`'s whole process group, then SIGKILLs whatever is left after ~100 ms.
    static func terminateProcessGroup(pid: pid_t) { terminateProcessGroups(pids: [pid]) }

    /// SIGTERMs all `pids`' process groups together, waits up to ~100 ms total, then SIGKILLs survivors.
    private static func terminateProcessGroups(pids: [pid_t]) {
        guard !pids.isEmpty else { return }
        let reaped = reapedPIDs.withLock { $0 }
        var remaining: [pid_t] = []
        func isGone(_ pid: pid_t) -> Bool {
            _ = waitPID(pid, blocking: false)
            return kill(-pid, 0) != 0 && errno == ESRCH
        }
        for pid in pids where pid > 0 && !reaped.contains(pid) {
            if isGone(pid) {
                markExited(pid)
            } else {
                _ = kill(-pid, SIGTERM)
                remaining.append(pid)
            }
        }
        guard !remaining.isEmpty else { return }
        for _ in 0..<10 {
            usleep(10_000)
            remaining.removeAll { pid in
                guard isGone(pid) else { return false }
                markExited(pid)
                return true
            }
            if remaining.isEmpty { return }
        }
        for pid in remaining { _ = kill(-pid, SIGKILL) }
        for pid in remaining {
            _ = waitPID(pid, blocking: true)
            markExited(pid)
        }
    }

    static func reap(pid: pid_t, blocking: Bool = false) {
        guard pid > 0, !reapedPIDs.withLock({ $0.contains(pid) }) else { return }
        let res = waitPID(pid, blocking: blocking)
        if res == pid || (res < 0 && errno == ECHILD) { markExited(pid) }
    }

    static func disableSigpipe(fd: Int32) { if fd >= 0 { _ = fcntl(fd, F_SETNOSIGPIPE, 1) } }

    static func configureBoundedSocket(fd: Int32, sendTimeoutSeconds: Int = 2) {
        guard fd >= 0 else { return }
        disableSigpipe(fd: fd)
        var one: Int32 = 1
        var timeout = timeval(tv_sec: max(1, sendTimeoutSeconds), tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Gives a child a short window to exit on its own, then tears down whatever is left of its process group.
    static func reapAfterGrace(pid: pid_t, graceSeconds: TimeInterval = 2.0) {
        guard pid > 0 else { return }
        let deadline = Date().addingTimeInterval(graceSeconds)
        while Date() < deadline && waitPID(pid, blocking: false) == 0 { usleep(10_000) }
        terminateProcessGroup(pid: pid)
        reap(pid: pid)
    }

    static func spawnJSONLChild(
        arguments: [String], environment: [String: String], workingDirectory: URL?
    ) -> Result<(pid: pid_t, output: FileHandle), SpawnError> {
        spawnChild(arguments: arguments, environment: environment, workingDirectory: workingDirectory).map {
            ($0.pid, FileHandle(fileDescriptor: $0.stdout, closeOnDealloc: true))
        }
    }

    /// Spawns `arguments` in its own process group with close-on-exec pipes and default signal mask.
    static func spawnChild(
        arguments: [String], environment: [String: String], workingDirectory: URL?,
        pipeStdin: Bool = false, separateStderr: Bool = false, ownSession: Bool = false
    ) -> Result<SpawnedChild, SpawnError> {
        guard let executable = arguments.first else { return .failure(SpawnError(status: EINVAL)) }
        let cwd = workingDirectory.map(\.path).flatMap { $0.isEmpty ? nil : $0 }
        if let cwd {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
                return .failure(SpawnError(status: ENOTDIR))
            }
        }
        var opened: [Int32] = []
        func closeAll(_ fds: [Int32]) { for fd in fds { close(fd) } }
        func makePipe() -> (read: Int32, write: Int32)? {
            var fds: [Int32] = [0, 0]
            guard pipe(&fds) == 0 else { return nil }
            for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            opened += fds
            return (fds[0], fds[1])
        }
        let out = makePipe()
        let input = pipeStdin ? makePipe() : nil
        let err = separateStderr ? makePipe() : nil
        guard let out, input != nil || !pipeStdin, err != nil || !separateStderr else {
            let status = errno
            closeAll(opened)
            return .failure(SpawnError(status: status))
        }
        let devNull = open("/dev/null", O_RDWR | O_CLOEXEC)
        defer { if devNull >= 0 { close(devNull) } }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_adddup2(&fileActions, input?.read ?? devNull, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, out.write, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, err?.write ?? out.write, STDERR_FILENO)
        if let cwd {
            let status = posix_spawn_file_actions_addchdir_np(&fileActions, cwd)
            guard status == 0 else {
                closeAll(opened)
                return .failure(SpawnError(status: status))
            }
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        let flag =
            (ownSession ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP) | POSIX_SPAWN_CLOEXEC_DEFAULT
            | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        posix_spawnattr_setflags(&attr, Int16(flag))
        posix_spawnattr_setpgroup(&attr, 0)
        var noSignals = sigset_t()
        var allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)

        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let status = withCStringArray(arguments) { argv in
            withCStringArray(envStrings) { envp in
                posix_spawn(&pid, executable, &fileActions, &attr, argv, envp)
            }
        }
        closeAll([out.write, input?.read, err?.write].compactMap { $0 })
        guard status == 0, pid > 0 else {
            closeAll([out.read, input?.write, err?.read].compactMap { $0 })
            return .failure(SpawnError(status: status))
        }
        registerTrackedPID(pid)
        return .success(SpawnedChild(pid: pid, stdout: out.read, stdin: input?.write, stderr: err?.read))
    }

    static func withCStringArray<R>(
        _ strings: [String], body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
    ) -> R {
        let cStrings: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
        defer { for ptr in cStrings where ptr != nil { free(ptr) } }
        return cStrings.withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    /// Creates a `0700` per-run temp directory tracked for synchronous quit-time cleanup.
    static func makePrivateTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        trackSocketDirectory(dir)
        return dir
    }

    static func removePrivateTempDir(_ dir: URL) {
        untrackSocketDirectory(dir)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Atomically writes a `0600` file inside a private temp directory.
    @discardableResult
    static func writePrivateFile(_ data: Data, named name: String, in dir: URL) throws -> URL {
        let fileURL = dir.appendingPathComponent(name)
        try data.write(to: fileURL, options: [.atomic])
        chmod(fileURL.path, 0o600)
        return fileURL
    }

    /// Reads newline-delimited output, touching `clock` per chunk. Returns `true` when `onLine` stopped early.
    static func pumpLines(
        from output: FileHandle, clock: ActivityClock, maxLineBytes: Int = LineBuffer.maxIncompleteLineBytes,
        onOverflow: ((Int) -> Void)? = nil, onLine: (Data) -> Bool
    ) async -> Bool {
        var lines = LineBuffer(maxLineBytes: maxLineBytes)
        while !Task.isCancelled {
            switch await lines.nextResult(from: output.fileDescriptor, clock: clock) {
            case .line(let line):
                if onLine(line) { return true }
            case .exceededLimit(let limit):
                onOverflow?(limit)
                return false
            case .eof:
                return false
            }
        }
        return false
    }

    static func spawnPersistentChild(
        arguments: [String], environment: [String: String], workingDirectory: URL?
    ) -> Result<PersistentChild, SpawnError> {
        spawnChild(
            arguments: arguments, environment: environment, workingDirectory: workingDirectory,
            pipeStdin: true, separateStderr: true
        ).map { spawned in
            guard let inFD = spawned.stdin, let errFD = spawned.stderr else {
                preconditionFailure("piped stdin/stderr")
            }
            disableSigpipe(fd: inFD)
            return PersistentChild(
                pid: spawned.pid, inWriteFD: inFD, outReadFD: spawned.stdout, stderr: StderrTail(fd: errFD))
        }
    }

    static func jsonLine(_ obj: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        data.append(0x0A)
        return data
    }

    static func writeJSONLine(_ obj: [String: Any], to fd: Int32) -> Bool {
        jsonLine(obj).map { PrivateFile.writeAll($0, to: fd) } ?? false
    }

    static func closeAndReap(_ child: PersistentChild) {
        close(child.inWriteFD)
        close(child.outReadFD)
        terminateProcessGroup(pid: child.pid)
        reap(pid: child.pid, blocking: true)
    }

    static func setNonBlocking(fd: Int32) -> Bool {
        var flags: Int32
        repeat { flags = fcntl(fd, F_GETFL, 0) } while flags < 0 && errno == EINTR
        guard flags >= 0 else { return false }
        if (flags & O_NONBLOCK) != 0 { return true }
        var result: Int32
        repeat { result = fcntl(fd, F_SETFL, flags | O_NONBLOCK) } while result < 0 && errno == EINTR
        return result >= 0
    }

    static func deadline(after timeoutSeconds: TimeInterval) -> ContinuousClock.Instant {
        let clamped = max(0, timeoutSeconds)
        let whole = Int64(clamped)
        return ContinuousClock.now.advanced(
            by: .seconds(whole) + .nanoseconds(Int64((clamped - Double(whole)) * 1_000_000_000)))
    }

    static func remainingMilliseconds(until target: ContinuousClock.Instant, cap: Int64) -> Int32 {
        let rem = ContinuousClock.now.duration(to: target).components
        return Int32(min(cap, max(1, rem.seconds * 1_000 + rem.attoseconds / 1_000_000_000_000_000)))
    }

    static func sanitizedNonEmpty(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    static func joinedNonEmpty(_ parts: [String?], separator: String = "\n\n") -> String? {
        let clean = parts.compactMap(sanitizedNonEmpty)
        return clean.isEmpty ? nil : clean.joined(separator: separator)
    }

    static func expandingTilde(
        _ path: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String { path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst() : path }

    static func abbreviateHome(_ path: String, home: String) -> String {
        let prefix = home.hasSuffix("/") ? home : home + "/"
        return path == home || path.hasPrefix(prefix) ? "~" + path.dropFirst(home.count) : path
    }

    /// Strips embedded userinfo, query parameters, and fragments from URLs (and optionally non-`git@` SCP remotes).
    static func scrubURL(
        _ raw: String, allowedSchemes: Set<String> = ["http", "https"],
        requireSchemePrefix: Bool = false, preserveGitSCP: Bool = false
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if requireSchemePrefix {
            let lower = trimmed.lowercased()
            guard allowedSchemes.contains(where: { lower.hasPrefix("\($0)://") }) else { return trimmed }
        }
        if trimmed.contains("://"), var comps = URLComponents(string: trimmed),
            let scheme = comps.scheme?.lowercased(), allowedSchemes.contains(scheme),
            !requireSchemePrefix || comps.host?.isEmpty == false
        {
            comps.user = nil
            comps.password = nil
            comps.query = nil
            comps.fragment = nil
            if let cleaned = comps.string { return cleaned }
        }
        var working = trimmed
        if let idx = working.firstIndex(where: { $0 == "?" || $0 == "#" }) { working = String(working[..<idx]) }
        if let schemeRange = working.range(of: "://") {
            let remainder = working[schemeRange.upperBound...]
            let authorityEnd = remainder.firstIndex(of: "/") ?? remainder.endIndex
            let authority = remainder[..<authorityEnd]
            guard let lastAt = authority.lastIndex(of: "@") else { return working }
            return String(working[..<schemeRange.upperBound]) + String(authority[authority.index(after: lastAt)...])
                + String(remainder[authorityEnd...])
        }
        guard preserveGitSCP else { return working }
        let firstSlash = working.firstIndex(of: "/") ?? working.endIndex
        guard let lastAt = working[..<firstSlash].lastIndex(of: "@") else { return working }
        let afterAt = working[working.index(after: lastAt)...]
        let afterAtSlash = afterAt.firstIndex(of: "/") ?? afterAt.endIndex
        if working[..<lastAt].lowercased() == "git", let colon = afterAt.firstIndex(of: ":"), colon < afterAtSlash {
            return working
        }
        return String(afterAt)
    }

    static func loginEnvironment(
        base: [String: String]? = nil, nonce: String? = nil, extra: [String: String] = [:],
        stripping: Set<String> = [], caseInsensitiveStrip: Bool = false
    ) -> [String: String] {
        var env = base ?? ProcessInfo.processInfo.environment
        if base == nil {
            let discoveryPath = HarnessDiscovery.captureLoginPATH(shell: HarnessDiscovery.resolveLoginShell())
            if !discoveryPath.isEmpty { env["PATH"] = discoveryPath.joined(separator: ":") }
        }
        if !stripping.isEmpty {
            let drop = caseInsensitiveStrip ? Set(stripping.map { $0.lowercased() }) : stripping
            env = env.filter { !drop.contains(caseInsensitiveStrip ? $0.key.lowercased() : $0.key) }
        }
        for (key, value) in extra { env[key] = value }
        if let nonce, !nonce.isEmpty { env["OHM_MCP_NONCE"] = nonce }
        return env
    }

    /// Checks liveness without reaping an exited leader (`WNOWAIT`).
    static func isRunning(_ pid: pid_t) -> Bool {
        guard pid > 0, !reapedPIDs.withLock({ $0.contains(pid) }) else { return false }
        while true {
            var info = siginfo_t()
            let res = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if res == 0 { return info.si_pid == 0 }
            if errno != EINTR { return false }
        }
    }

    static func fileStatStamp(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let m = "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
        let c = "\(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)"
        return "\(path)|\(m)|\(c)|\(st.st_size)"
    }

    /// Runs a subprocess in its own process group, draining stdout/stderr and writing stdin concurrently
    /// with deadline and task-cancellation teardown via `terminateProcessGroup`.
    static func runCaptured(
        executable: String, arguments: [String], cwd: URL? = nil, environment: [String: String]? = nil,
        stdinData: Data? = nil, timeoutSeconds: TimeInterval, maxOutputBytes: Int = 64 * 1024,
        headBytes: Int? = nil, terminateProcessGroupOnExit: Bool = false
    ) async -> CapturedResult {
        if Task.isCancelled { return .failure(cancelled: true) }
        let pidBox = LivePIDBox()
        let cancelledFlag = Mutex(false)
        let deadline = deadline(after: max(0.01, timeoutSeconds))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if cancelledFlag.withLock({ $0 }) {
                        continuation.resume(returning: .failure(cancelled: true))
                        return
                    }
                    let spawned = spawnChild(
                        arguments: [executable] + arguments,
                        environment: environment ?? ProcessInfo.processInfo.environment,
                        workingDirectory: cwd, pipeStdin: stdinData != nil, separateStderr: true)
                    guard case .success(let child) = spawned, let stderrFD = child.stderr else {
                        let reason = if case .failure(let err) = spawned { err.reason } else { "spawn failed" }
                        continuation.resume(returning: .failure(spawnError: reason))
                        return
                    }
                    pidBox.set(child.pid)
                    let readers = DispatchGroup()
                    let stdout = CappedOutput(
                        fd: child.stdout, cap: maxOutputBytes, headBytes: headBytes, group: readers)
                    let stderr = CappedOutput(fd: stderrFD, cap: maxOutputBytes, headBytes: headBytes, group: readers)
                    if let stdinFD = child.stdin {
                        let payload = stdinData ?? Data()
                        DispatchQueue.global(qos: .utility).async {
                            disableSigpipe(fd: stdinFD)
                            _ = PrivateFile.writeAll(payload, to: stdinFD)
                            close(stdinFD)
                        }
                    }
                    var status: Int32 = 0
                    var timedOut = false
                    var cancelled = false
                    while true {
                        if terminateProcessGroupOnExit {
                            var info = siginfo_t()
                            let peeked = waitid(P_PID, id_t(child.pid), &info, WEXITED | WNOHANG | WNOWAIT)
                            if peeked == 0 && info.si_pid == child.pid {
                                status =
                                    info.si_code == CLD_EXITED
                                    ? (info.si_status & 0xff) << 8 : info.si_status & 0x7f
                                terminateProcessGroup(pid: child.pid)
                                break
                            }
                            if peeked < 0 && errno == ECHILD {
                                markExited(child.pid)
                                break
                            }
                            if peeked < 0 && errno == EINTR { continue }
                        } else {
                            let waited = waitpid(child.pid, &status, WNOHANG)
                            if waited == child.pid || (waited < 0 && errno == ECHILD) {
                                if waited < 0 { status = 0 }
                                markExited(child.pid)
                                break
                            }
                            if waited < 0 && errno == EINTR { continue }
                        }
                        if cancelledFlag.withLock({ $0 }) {
                            cancelled = true
                        } else if ContinuousClock.now >= deadline {
                            timedOut = true
                        }
                        if cancelled || timedOut {
                            terminateProcessGroup(pid: child.pid)
                            break
                        }
                        usleep(10_000)
                    }
                    pidBox.clear(ifMatching: child.pid)
                    if timedOut || cancelled || terminateProcessGroupOnExit {
                        stdout.stopReading()
                        stderr.stopReading()
                    }
                    _ = readers.wait(timeout: .now() + 2)
                    var exitCode: Int32 = -1
                    if !timedOut && !cancelled {
                        exitCode = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
                    }
                    continuation.resume(
                        returning: CapturedResult(
                            exitCode: exitCode, stdout: stdout.data, stderr: stderr.data,
                            stdoutTruncated: stdout.truncated, stderrTruncated: stderr.truncated,
                            timedOut: timedOut, cancelled: cancelled, spawnError: nil))
                }
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
            pidBox.takeAndTerminate()
        }
    }
}

/// Splits a child's stdout into `\n`-terminated lines, buffering raw bytes until a newline.
struct LineBuffer: Sendable {
    // MARK: - Types

    enum ReadResult: Sendable, Equatable {
        case line(Data)
        case eof
        case exceededLimit(Int)
    }

    // MARK: - Static Variables

    static let maxIncompleteLineBytes = 1 << 30

    // MARK: - Variables

    let maxLineBytes: Int
    private var bytes: [UInt8] = []
    private var lineStart = 0
    private var scanned = 0
    private var incompleteLineBytes = 0
    private(set) var didExceedLimit = false

    // MARK: - Initializers

    init(maxLineBytes: Int = LineBuffer.maxIncompleteLineBytes) { self.maxLineBytes = max(1, maxLineBytes) }

    // MARK: - Actions

    @discardableResult
    mutating func append(_ chunk: some Collection<UInt8>) -> Bool {
        guard !didExceedLimit else { return false }
        if lineStart > 0, lineStart * 2 >= bytes.count {
            bytes.removeFirst(lineStart)
            scanned -= lineStart
            lineStart = 0
        }
        var slice = chunk[chunk.startIndex...]
        while !slice.isEmpty {
            let remaining = maxLineBytes - incompleteLineBytes
            if let newline = slice.firstIndex(of: 0x0A) {
                guard slice.distance(from: slice.startIndex, to: newline) <= remaining else { return failOverflow() }
                bytes.append(contentsOf: slice[...newline])
                incompleteLineBytes = 0
                slice = slice[slice.index(after: newline)...]
            } else {
                guard slice.count <= remaining else { return failOverflow() }
                bytes.append(contentsOf: slice)
                incompleteLineBytes += slice.count
                return true
            }
        }
        return true
    }

    private mutating func failOverflow() -> Bool {
        self = LineBuffer(maxLineBytes: maxLineBytes)
        didExceedLimit = true
        return false
    }

    mutating func nextLine() -> Data? {
        guard let newline = bytes[scanned...].firstIndex(of: 0x0A) else {
            scanned = bytes.count
            return nil
        }
        defer {
            lineStart = newline + 1
            scanned = lineStart
        }
        return Data(bytes[lineStart..<newline])
    }

    mutating func takeRemainder() -> Data? {
        defer { self = LineBuffer(maxLineBytes: maxLineBytes) }
        return lineStart < bytes.count ? Data(bytes[lineStart...]) : nil
    }

    /// A silent agent must leave the cooperative pool free to answer its tools. The source is cancelled
    /// on either readiness or task cancellation. Only its cancellation handler resumes the reader, so
    /// the descriptor can be closed or handed back to the idle reader as soon as this returns.
    private static func waitForInput(_ fd: Int32) async {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                source.setEventHandler { source.cancel() }
                source.setCancelHandler { continuation.resume() }
                source.activate()
            }
        } onCancel: {
            source.cancel()
        }
    }

    mutating func nextResult(from fd: Int32, clock: ActivityClock) async -> ReadResult {
        guard SubprocessLifecycle.setNonBlocking(fd: fd) else { return .eof }
        while !Task.isCancelled {
            if let result = nextAvailable(from: fd, clock: clock) { return result }
            await Self.waitForInput(fd)
        }
        return .eof
    }

    /// Drains a nonblocking descriptor. Nil means the next line needs more input.
    mutating func nextAvailable(from fd: Int32, clock: ActivityClock) -> ReadResult? {
        if didExceedLimit { return .exceededLimit(maxLineBytes) }
        var chunk: [UInt8] = []
        while !Task.isCancelled {
            if let line = nextLine() { return .line(line) }
            if chunk.isEmpty { chunk = [UInt8](repeating: 0, count: 64 * 1024) }
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            if n < 0, errno == EAGAIN || errno == EWOULDBLOCK { return nil }
            guard n > 0 else { return takeRemainder().map(ReadResult.line) ?? .eof }
            clock.touch()
            guard append(chunk[..<n]) else { return .exceededLimit(maxLineBytes) }
        }
        return .eof
    }

    mutating func next(from fd: Int32, clock: ActivityClock) async -> Data? {
        if case .line(let line) = await nextResult(from: fd, clock: clock) { return line }
        return nil
    }
}

/// Named box for indexed task-group results; avoids nested generic tuples like `(Int, (Int, String))`
/// whose layout can be miscompiled in unspecialized Swift Release builds.
private struct IndexedConcurrentValue<Value: Sendable>: Sendable {
    let index: Int
    let value: Value
}

extension Array where Element: Sendable {
    /// Runs `transform` on every element concurrently and returns the results in input order.
    func concurrentMap<T: Sendable>(
        maxConcurrency: Int? = nil, missing: T? = nil,
        _ transform: @escaping @Sendable (Element) async -> T
    ) async -> [T] {
        guard !isEmpty else { return [] }
        let limit = Swift.max(1, Swift.min(maxConcurrency ?? count, count))
        return await withTaskGroup(of: IndexedConcurrentValue<T>.self) { group in
            var nextIndex = 0
            var results = [T?](repeating: nil, count: count)
            func enqueueNext() {
                guard nextIndex < count else { return }
                let index = nextIndex
                let element = self[nextIndex]
                nextIndex += 1
                group.addTask { IndexedConcurrentValue(index: index, value: await transform(element)) }
            }
            for _ in 0..<limit { enqueueNext() }
            for await item in group {
                results[item.index] = item.value
                enqueueNext()
            }
            return missing.map { fallback in results.map { $0 ?? fallback } } ?? results.compactMap { $0 }
        }
    }
}

/// Thread-safe reference cell holding an in-flight child/handshake PID so `stop()` can kill it immediately.
final class LivePIDBox: Sendable {
    private let state = Mutex<pid_t?>(nil)

    func set(_ pid: pid_t) { state.withLock { $0 = pid } }
    func clear(ifMatching pid: pid_t) { state.withLock { if $0 == pid { $0 = nil } } }

    func takeAndTerminate() {
        let pid = state.withLock { value -> pid_t? in
            defer { value = nil }
            return value
        }
        if let pid { SubprocessLifecycle.terminateProcessGroup(pid: pid) }
    }
}

/// Thread-safe timestamp tracker shared by subprocess harness watchdogs.
final class ActivityClock: Sendable {
    // MARK: - Types

    enum TimeoutReason: Sendable, Equatable {
        case idle
        case maxBusyDuration
    }

    private struct State {
        var lastActivity = Date()
        var pausedCount = 0
        var pauseStartedAt: Date?
        var timeoutReason: TimeoutReason?
    }

    // MARK: - Variables

    private let state = Mutex(State())

    // MARK: - Actions

    var timeoutReason: TimeoutReason? { state.withLock { $0.timeoutReason } }

    func timeoutMessage(agentName: String) -> String? {
        switch timeoutReason {
        case nil: nil
        case .idle: "\(agentName) stopped responding, so Ohm ended the turn."
        case .maxBusyDuration: "\(agentName) reached the maximum turn wait time, so Ohm ended the turn."
        }
    }

    func touch() { state.withLock { $0.lastActivity = Date() } }

    func withWatchdogPaused<T>(_ body: () async -> T) async -> T {
        state.withLock { $0.pausedCount += 1 }
        defer {
            state.withLock {
                $0.pausedCount = max(0, $0.pausedCount - 1)
                $0.lastActivity = Date()
            }
        }
        return await body()
    }

    func watchTurn(
        _ request: HarnessRequest, pid: pid_t, timeoutSeconds: TimeInterval,
        isRunningCommand: @escaping @Sendable () -> Bool = { false }
    ) -> Task<Void, Never> {
        startWatchdog(
            timeoutSeconds: timeoutSeconds, isBusy: request.isToolCallBusy,
            isWaitingForPerson: { request.isWaitingForPerson?() == true || isRunningCommand() },
            onTimeout: { SubprocessLifecycle.terminateProcessGroup(pid: pid) })
    }

    func startWatchdog(
        timeoutSeconds: TimeInterval, maxBusyPauseSeconds: TimeInterval = 600.0,
        isBusy: (@Sendable () -> Bool)? = nil, isWaitingForPerson: (@Sendable () -> Bool)? = nil,
        onTimeout: @escaping @Sendable () -> Void
    ) -> Task<Void, Never> {
        let pollNanoseconds = UInt64(min(0.5, max(0.01, timeoutSeconds / 4)) * 1_000_000_000)
        return Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: pollNanoseconds)
                if Task.isCancelled { break }
                let busy = isBusy?() == true
                let waiting = isWaitingForPerson?() == true
                let timedOut = self.state.withLock { state -> Bool in
                    let now = Date()
                    if waiting || state.pausedCount > 0 {
                        state.pauseStartedAt = nil
                        state.lastActivity = now
                        return false
                    }
                    if busy {
                        let start = state.pauseStartedAt ?? now
                        state.pauseStartedAt = start
                        if now.timeIntervalSince(start) >= maxBusyPauseSeconds {
                            state.timeoutReason = .maxBusyDuration
                            return true
                        }
                        state.lastActivity = now
                        return false
                    }
                    state.pauseStartedAt = nil
                    guard now.timeIntervalSince(state.lastActivity) >= timeoutSeconds else { return false }
                    state.timeoutReason = .idle
                    return true
                }
                if timedOut {
                    onTimeout()
                    break
                }
            }
        }
    }
}

/// The last few KB of a child's stderr, drained asynchronously so a chatty child never blocks on a full pipe.
final class StderrTail: Sendable {
    private static let limit = 4096
    private let handle: FileHandle
    private let state = Mutex((tail: Data(), closed: false))

    init(fd: Int32) {
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        handle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            self?.state.withLock { state in
                guard !chunk.isEmpty else {
                    state.closed = true
                    return
                }
                state.tail.append(chunk)
                if state.tail.count > Self.limit { state.tail.removeFirst(state.tail.count - Self.limit) }
            }
            if chunk.isEmpty || self == nil { handle.readabilityHandler = nil }
        }
    }

    deinit { handle.readabilityHandler = nil }

    func annotate(_ message: String, wait: TimeInterval = 0.5) -> String {
        let deadline = Date().addingTimeInterval(wait)
        while !state.withLock({ $0.closed }), Date() < deadline { usleep(5_000) }
        let text = state.withLock { String(decoding: $0.tail, as: UTF8.self) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let program = HarnessDiscovery.missingProgram(in: text) { return "\(message): \(program) is missing" }
        return text.isEmpty ? message : "\(message). stderr: \(text.suffix(1_000))"
    }
}

extension HarnessReasoningEffort {
    public var claudeFlag: String { self == .off || self == .minimal ? Self.low.rawValue : rawValue }
    public var codexValue: String { self == .off ? "none" : rawValue }
}

public enum HarnessToolKind: String, Sendable, Codable, Equatable, Hashable {
    case read
    case edit
    case command
    case webSearch
    case codeSearch
    case fetch
    case browser
    case memory
    case reasoning
    case agent
    case mcp
    case other

    // MARK: - Static Variables

    private static let ohmToolPrefixes = ["mcp__ohm__", "ohm/", "ohm__"]
    private static let knownOhmFamilies = [
        "browser_", "vault_", "memory_", "workspace_", "thread_", "orchestrator_", "device_", "activity_",
    ]
    private static let exactOhmToolNames: Set<String> = [
        "computer", "device", "thread", "watch", "memory", "activity", "visuals_guide",
        "delegate_task", "task_status", "task_cancel", "schedule_task", "request_secret", "ask_question",
    ]
    private static let shellNames: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh"]
    private static let agentRuntimePathFragments = [
        "/ohm/ask/providers/", "/antigravity-acp/", "/providers/antigravity/", "/.gemini/antigravity/",
    ]
    private static let intentArgumentKeys = ["arguments", "input", "rawInput", "args", "Arguments", "tool_input"]

    // MARK: - Actions

    public static func isAgentRuntimePath(_ rawPath: String) -> Bool {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/").lowercased()
        return agentRuntimePathFragments.contains { normalized.contains($0) }
    }

    public static func canonicalOhmToolName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        for prefix in ohmToolPrefixes where lower.hasPrefix(prefix) {
            let bare = String(lower.dropFirst(prefix.count))
            return bare.isEmpty ? trimmed : bare
        }
        return trimmed
    }

    /// The name a call's step goes by: what a tool of several actions is asked to do, as `memory_remember`.
    static func stepName(_ raw: String, _ arguments: [String: Any]?, server: String? = nil) -> String {
        guard let arguments, isOhmToolName(raw, server: server) else { return raw }
        let tool = canonicalOhmToolName(raw).lowercased()
        let action = arguments["action"] as? String
        switch tool {
        case "memory": return "memory_\(action ?? "recall")"
        case "activity": return "activity_\(action ?? "recent")"
        case "thread": return action.map { "thread_\($0)" } ?? raw
        case "watch": return action?.hasPrefix("pr_") == true ? "watch_pull_request" : "watch_background"
        case "device":
            guard let action else { return raw }
            let ownStep = ["list", "open", "snapshot", "screenshot", "logs", "close"].contains(action)
            return "device_\(ownStep ? action : "act")"
        default: return raw
        }
    }

    public static func isOhmToolName(_ raw: String, server: String? = nil) -> Bool {
        if let trimmedServer = SubprocessLifecycle.sanitizedNonEmpty(server) {
            return trimmedServer.lowercased() == "ohm"
        }
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ohmToolPrefixes.contains { lower.hasPrefix($0) }
            || knownOhmFamilies.contains { lower.hasPrefix($0) }
            || exactOhmToolNames.contains(lower)
    }

    public static func ohmToolKind(for rawToolName: String, server: String? = nil) -> HarnessToolKind? {
        guard isOhmToolName(rawToolName, server: server) else { return nil }
        let name = canonicalOhmToolName(rawToolName).lowercased()
        switch name {
        case "browser_search": return .webSearch
        case "browser_fetch": return .fetch
        case "workspace_read", "workspace_list", "workspace_locate": return .read
        case "workspace_write", "workspace_edit", "workspace_create": return .edit
        case "workspace_run": return .command
        case "orchestrator_capabilities", "delegate_task", "task_status", "task_cancel", "thread": return .agent
        case "memory": return .memory
        case "computer": return .other
        default: break
        }
        if name.hasPrefix("browser_") { return .browser }
        if name.hasPrefix("thread_") { return .agent }
        if name.hasPrefix("vault_") || name.hasPrefix("memory_") { return .memory }
        if name.hasPrefix("workspace_") { return .read }
        return .mcp
    }

    /// Extracts the leading executable basename from a shell command, unwrapping shell and `env` wrappers.
    public static func firstProgramToken(from command: String) -> String? {
        var tokens = shellTokens(from: AgentStepWork(command: innerCommand(command)).headline ?? command)
        for _ in 0..<4 {
            var idx = 0
            while idx < tokens.count && isEnvAssignment(tokens[idx]) { idx += 1 }
            guard idx < tokens.count else { return nil }
            let base = (tokens[idx] as NSString).lastPathComponent
            let progName = base.isEmpty ? tokens[idx] : base
            if progName == "env" {
                idx += 1
                envLoop: while idx < tokens.count {
                    switch tokens[idx] {
                    case "--":
                        idx += 1
                        break envLoop
                    case "-u", "-C":
                        idx += 2
                    case "-S" where idx + 1 < tokens.count:
                        tokens = shellTokens(from: tokens[idx + 1]) + Array(tokens.dropFirst(idx + 2))
                        idx = 0
                        break envLoop
                    case let arg where arg.hasPrefix("-"):
                        idx += 1
                    default:
                        break envLoop
                    }
                }
                if idx > 0 { tokens = Array(tokens.dropFirst(min(idx, tokens.count))) }
                continue
            }
            if shellNames.contains(progName.lowercased()), let inner = shellCommandArgument(in: tokens, from: idx + 1) {
                tokens = shellTokens(from: inner.command)
                continue
            }
            return progName
        }
        return nil
    }

    /// `command` without an outer shell wrapper such as `/bin/zsh -lc '…'` or `/bin/zsh -l -c '…'`.
    public static func innerCommand(_ command: String) -> String {
        let tokens = shellTokens(from: command)
        guard tokens.count >= 3,
            shellNames.contains(((tokens[0] as NSString).lastPathComponent).lowercased()),
            let inner = shellCommandArgument(in: tokens, from: 1)
        else { return command }
        return inner.rest.count == 1 ? inner.command : inner.rest.joined(separator: " ")
    }

    private static func shellCommandArgument(
        in tokens: [String], from startIndex: Int
    ) -> (command: String, rest: ArraySlice<String>)? {
        var idx = startIndex
        while idx < tokens.count {
            let arg = tokens[idx]
            switch arg {
            case "--": return nil
            case "-o", "+o": idx += 2
            case let a where a.hasPrefix("-") && !a.hasPrefix("--") && !a.contains("=") && a.dropFirst().contains("c"):
                return idx + 1 < tokens.count ? (tokens[idx + 1], tokens[(idx + 1)...]) : nil
            case _ where arg.hasPrefix("-") || arg.hasPrefix("+"): idx += 1
            default: return nil
            }
        }
        return nil
    }

    public static func readableCommandTitle(_ command: String, maxLength: Int = 120) -> String {
        let unwrapped = innerCommand(command.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = AgentStepWork(command: unwrapped).headline ?? unwrapped
        var single = base.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if single.count >= 2,
            (single.first == "'" && single.last == "'") || (single.first == "\"" && single.last == "\"")
        {
            single = String(single.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return single.count > maxLength ? String(single.prefix(max(1, maxLength - 1))) + "…" : single
    }

    /// What the agent says a call is for. A command's own description says it better than its code.
    static func intent(in input: [String: Any]?, of kind: HarnessToolKind) -> String? {
        intent(in: input) ?? (kind == .command ? intent(in: ["intent": input?["description"] ?? ""]) : nil)
    }

    static func intent(in call: [String: Any]?) -> String? {
        guard let call else { return nil }
        if let raw = call["intent"] as? String {
            let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return SubprocessLifecycle.sanitizedNonEmpty(ApprovalTextSanitizer.bounded(line, limit: 80))
        }
        for key in intentArgumentKeys {
            if let nested = call[key] as? [String: Any], let found = intent(in: nested) { return found }
            if let json = call[key] as? String, let found = intent(in: OhmJSON.parseObject(json)) { return found }
        }
        return nil
    }

    static func extractTarget(from input: [String: Any]?, keys: [String]) -> (target: String?, count: Int?) {
        guard let input else { return (nil, nil) }
        for key in keys {
            if key == "urls", let urls = input["urls"] as? [String] {
                let clean = urls.compactMap(SubprocessLifecycle.sanitizedNonEmpty)
                if let first = clean.first { return (scrubURLTarget(first), clean.count > 1 ? clean.count : nil) }
            } else if let raw = SubprocessLifecycle.sanitizedNonEmpty(input[key] as? String) {
                return (scrubURLTarget(raw), nil)
            }
        }
        return (nil, nil)
    }

    /// Strips `?query`, `#fragment`, and userinfo from HTTP(S) URLs so secrets never leak to UI labels.
    public static func scrubURLTarget(_ raw: String) -> String {
        SubprocessLifecycle.scrubURL(raw, allowedSchemes: ["http", "https"], requireSchemePrefix: true)
    }

    private static func isEnvAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
        return token[..<eq].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    static func shellTokens(from command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quote: Character?
        var escaped = false
        for ch in command {
            switch (escaped, quote, ch) {
            case (true, _, _):
                current.append(ch)
                escaped = false
            case (false, "'", "'"), (false, "\"", "\""):
                quote = nil
            case (false, "\"", "\\"), (false, nil, "\\"):
                escaped = true
            case (false, "'", _), (false, "\"", _):
                current.append(ch)
            case (false, nil, "'"), (false, nil, "\""):
                quote = ch
            case (false, nil, let c) where c.isWhitespace:
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
                continue
            default:
                current.append(ch)
            }
            inToken = true
        }
        if inToken { tokens.append(current) }
        return tokens
    }
}

public enum HarnessEvent: Sendable, Equatable {
    /// Public prose, including progress. A later tool start anchors it in the work log.
    case textDelta(String)
    case reasoningDelta(String)
    case modelResolved(String)
    case toolCallStarted(name: String, callID: String)
    case toolCallDetail(callID: String, kind: HarnessToolKind, target: String?, count: Int?, intent: String? = nil)
    case toolCallFinished(name: String, callID: String, isError: Bool, failure: String? = nil)
    case toolCallWork(callID: String, AgentStepWork)
    case toolCallOutput(callID: String, String)
    case approvalRequired(AgentApprovalRequest)
    /// What the turn has used so far, so one cut short keeps its count.
    case usage(HarnessUsage)
    case completed(finalText: String)
    case failed(message: String)
}

extension HarnessEvent {
    /// The event as `ohm exec --json` prints it: one object whose `event` names it, beside what it says.
    public var json: [String: Any] {
        let said: [String: Any?] =
            switch self {
            case .textDelta(let text): ["event": "textDelta", "text": text]
            case .reasoningDelta(let text): ["event": "reasoningDelta", "text": text]
            case .modelResolved(let model): ["event": "modelResolved", "model": model]
            case .toolCallStarted(let name, let id): ["event": "toolCallStarted", "name": name, "callID": id]
            case .toolCallDetail(let id, let kind, let target, let count, let intent):
                [
                    "event": "toolCallDetail", "callID": id, "kind": kind.rawValue, "target": target, "count": count,
                    "intent": intent,
                ]
            case .toolCallFinished(let name, let id, let isError, let failure):
                ["event": "toolCallFinished", "name": name, "callID": id, "isError": isError, "failure": failure]
            case .toolCallWork(let id, let work): ["event": "toolCallWork", "callID": id, "work": OhmJSON.object(work)]
            case .toolCallOutput(let id, let text): ["event": "toolCallOutput", "callID": id, "text": text]
            case .approvalRequired(let approval): ["event": "approvalRequired", "approval": OhmJSON.object(approval)]
            case .usage(let usage): ["event": "usage", "usage": OhmJSON.object(usage)]
            case .completed(let text): ["event": "completed", "text": text]
            case .failed(let message): ["event": "failed", "message": message]
            }
        return said.compactMapValues(\.self)
    }

    private static let failureKeys = ["text", "error", "content", "structured_content"]

    /// Some agents send a whole message after streaming any number of its leading characters.
    static func unseenSuffix(of text: String, after prefix: String) -> String? {
        guard !text.isEmpty, text != prefix, text.hasPrefix(prefix) else { return nil }
        return String(text.dropFirst(prefix.count))
    }

    static func failureText(_ output: Any?) -> String? {
        let raw: String? =
            switch output {
            case let string as String: string
            case let list as [Any]: list.lazy.compactMap { failureText($0) }.first
            case let object as [String: Any]:
                (object["message"] as? String)
                    ?? failureKeys.lazy.compactMap { failureText(object[$0]) }.first
            default: nil
            }
        guard let text = SubprocessLifecycle.sanitizedNonEmpty(raw) else { return nil }
        if text.hasPrefix("{"), let object = OhmJSON.parseObject(text), let inner = failureText(object) { return inner }
        return ApprovalTextSanitizer.bounded(text, limit: 600)
    }
}

/// How far the commands an agent runs on its own reach.
public enum HarnessSandbox: String, Sendable, Equatable, CaseIterable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"
    case fullAccess = "danger-full-access"
}

public enum HarnessPermissionMode: String, Sendable, Codable, Equatable, CaseIterable {
    case guardMode = "guard"
    case readFolder = "read-folder"
    /// How Auto works in a folder with an agent that only knows to ask. No chat is set to it.
    case askInFolder = "ask-in-folder"
    case fullAccess = "full-access"

    public init(_ gate: AgentFolderGate) {
        self = gate.changes ? .fullAccess : gate.reads ? .readFolder : .guardMode
    }
}

/// Process settings shared by every warm agent. Each provider adds only its own reuse constraints.
struct HarnessProcessIdentity: Equatable, Sendable {
    let permissionMode: HarnessPermissionMode
    let sandbox: HarnessSandbox
    let confinesCommands: Bool
    let workingDirectory: String
    let skillFolders: [URL]
    let mcpSocketPath: String?
    let mcpNonce: String?
    let mcpServers: String
}

public struct HarnessRequest: Sendable {
    // MARK: - Variables

    public let sessionID: UUID
    public private(set) var prompt: String
    public let resumeFallbackPrompt: String?
    public let systemPrompt: String?
    public private(set) var dynamicContextPrompt: String?
    public let model: String?
    public let reasoningEffort: HarnessReasoningEffort
    public let fastMode: Bool
    public let fastTierID: String?
    /// Nil leaves the agent to go by its model's own window.
    public let compactLimit: AskCompactionLimit?
    public let workingDirectory: URL?
    /// Folders elsewhere that the person named for this run, such as skills its folder only links to. The agent reads them
    /// and changes nothing there. No link adds one.
    public let skillFolders: [URL]
    public private(set) var folderInstructions: FolderInstructions?
    public let policyContext: AgentPolicyContext
    public let permissionMode: HarnessPermissionMode
    public let mcpSocketPath: String?
    public let mcpNonce: String?
    public let resumeSessionID: String?
    public let persistSession: Bool
    public private(set) var command: (words: String, rest: String)?
    private let showsSuggestions: Bool
    public let forbidsTools: Bool
    public var hasOrchestrationTools = false
    /// Whether commands run unasked in the agent's own sandbox, as in `ohm exec` and the tasks it gives away. In the
    /// person's own chats they ask as each agent does.
    public var sandboxesCommands = false
    public let pack: AskPack
    public let isToolCallBusy: (@Sendable () -> Bool)?
    public let isWaitingForPerson: (@Sendable () -> Bool)?
    /// Runs one of Ohm's tools under the turn's current policy, for a harness inside Ohm that needs no MCP socket.
    public let runTool: (@Sendable (AgentToolCall) async -> AgentToolResult)?
    /// Shows the questions an agent asks in its own words, not through Ohm's `ask_question`.
    public var questionHandler: UserQuestionHandler?
    /// The person's own MCP servers, which `activeMCPServers` offers the agent when the turn may have them.
    public var userMCPServers: [OhmUserMCPServer] = []

    // MARK: - Initializers

    public init(
        sessionID: UUID = UUID(), prompt: String, resumeFallbackPrompt: String? = nil,
        systemPrompt: String? = nil, dynamicContextPrompt: String? = nil, model: String? = nil,
        reasoningEffort: HarnessReasoningEffort = .low, fastMode: Bool = false, fastTierID: String? = nil,
        compactLimit: AskCompactionLimit? = nil, workingDirectory: URL? = nil, skillFolders: [URL] = [],
        includeFolderInstructions: Bool = true,
        policyContext: AgentPolicyContext = AgentPolicyContext(),
        permissionMode: HarnessPermissionMode = .guardMode, mcpSocketPath: String? = nil,
        mcpNonce: String? = nil, resumeSessionID: String? = nil, persistSession: Bool = false,
        command: (words: String, rest: String)? = nil, showsSuggestions: Bool = false,
        forbidsTools: Bool = false, pack: AskPack = .current,
        isToolCallBusy: (@Sendable () -> Bool)? = nil, isWaitingForPerson: (@Sendable () -> Bool)? = nil,
        runTool: (@Sendable (AgentToolCall) async -> AgentToolResult)? = nil,
        questionHandler: UserQuestionHandler? = nil
    ) {
        let isPrivate = policyContext.isPrivateSpace
        (self.sessionID, self.prompt, self.resumeFallbackPrompt, self.systemPrompt) = (
            sessionID, prompt, isPrivate ? nil : resumeFallbackPrompt, systemPrompt
        )
        (self.dynamicContextPrompt, self.model, self.reasoningEffort, self.fastMode, self.fastTierID) = (
            isPrivate ? nil : dynamicContextPrompt, model, reasoningEffort, fastMode, fastTierID
        )
        self.compactLimit = compactLimit
        self.skillFolders =
            isPrivate ? [] : skillFolders.compactMap { OhmWorkspaceService.skillFolder(at: $0.path) }
        (self.workingDirectory, self.policyContext, self.permissionMode, self.mcpSocketPath, self.mcpNonce) = (
            workingDirectory, policyContext, permissionMode, mcpSocketPath, mcpNonce
        )
        self.folderInstructions =
            forbidsTools || !includeFolderInstructions
            ? nil
            : workingDirectory.flatMap {
                FolderInstructions.isHomeDirectory($0) ? nil : FolderInstructions(of: $0)
            }
        (self.resumeSessionID, self.persistSession, self.command, self.showsSuggestions, self.forbidsTools) = (
            isPrivate ? nil : resumeSessionID, isPrivate ? false : persistSession, command, showsSuggestions,
            forbidsTools
        )
        (self.pack, self.isToolCallBusy, self.isWaitingForPerson) = (pack, isToolCallBusy, isWaitingForPerson)
        self.runTool = isPrivate || forbidsTools ? nil : runTool
        self.questionHandler = questionHandler
    }

    // MARK: - Actions

    public var effectivePermissionMode: HarnessPermissionMode {
        guard !policyContext.isPrivateSpace, workingDirectory != nil, permissionMode != .guardMode else {
            return .guardMode
        }
        return policyContext.trustDialMode == .look ? .readFolder : permissionMode
    }

    /// Only Full Access (`.handsFree`) with an attached folder lifts the sandbox. Auto (`.ask`) stays in the folder.
    public var sandbox: HarnessSandbox {
        guard effectivePermissionMode == .fullAccess else { return .readOnly }
        return policyContext.trustDialMode == .handsFree ? .fullAccess : .workspaceWrite
    }

    var confinesCommands: Bool { sandboxesCommands && sandbox == .workspaceWrite }

    /// The mode for an agent that only knows to ask or not to. In Auto it asks, and Ohm answers what needs nobody.
    var askingMode: HarnessPermissionMode {
        sandbox == .workspaceWrite ? .askInFolder : effectivePermissionMode
    }

    /// What an agent is told of a call that nobody allowed.
    var refusalNote: String {
        policyContext.isUnattended
            ? "Nobody is here to approve this. Go on without it, and say at the end what you left undone."
            : "The user didn't allow this. Don't try it another way."
    }

    var folderBrief: String? {
        guard let folder = folderInstructions else { return nil }
        let access =
            switch effectivePermissionMode {
            case .fullAccess, .askInFolder: "Work in it."
            case .readFolder: "You can read it and can't change or run anything in it."
            case .guardMode where policyContext.isPrivateSpace:
                "This is a private Space, where you can't open its files. Say so when the request needs one."
            case .guardMode: "Only Ohm's workspace_* tools reach its files."
            }
        let missing = folder.leftOut.joined(separator: ", ")
        let skills = skillFolders.map(\.path).joined(separator: ", ")
        return SubprocessLifecycle.joinedNonEmpty([
            "This chat's folder is \(folder.folder). \(access)",
            skills.isEmpty || effectivePermissionMode == .guardMode
                ? nil : "You can also read the skills in \(skills), and change nothing there.",
            folder.text.map { "Follow the folder's instructions below from your first reply on.\n\n\($0)" },
            missing.isEmpty ? nil : "Left out, since they may hold secrets, aren't text or are too long: \(missing)",
        ])
    }

    public func keeping(_ told: FolderInstructions, known: FolderInstructions) -> HarnessRequest {
        guard let now = folderInstructions, now.folder == told.folder else { return self }
        var request = self
        request.folderInstructions = told
        if let news = now.changes(since: known) {
            request.dynamicContextPrompt = SubprocessLifecycle.joinedNonEmpty([news, dynamicContextPrompt])
        }
        return request
    }

    func tellingFolder() -> HarnessRequest {
        guard let folderBrief else { return self }
        let news = "\(folderBrief)\n\nThis takes the place of anything you were told of this chat's folder before."
        var request = withPrompt("\(news)\n\n## User Request\n\(prompt)")
        request.command = command.map { ($0.words, "\(news)\n\n\($0.rest)") }
        return request
    }

    func allows(_ approval: AgentApprovalRequest?, clock: ActivityClock) async -> Bool {
        guard effectivePermissionMode != .readFolder, !policyContext.isPrivateSpace,
            policyContext.trustDialMode != .look, let handler = policyContext.approvalHandler, var approval
        else { return false }
        approval.folder = effectivePermissionMode == .guardMode ? nil : workingDirectory?.path
        let allowed = await clock.withWatchdogPaused { await handler(approval) }
        return allowed && !Task.isCancelled
    }

    /// Puts `questions` to the person. Unlike an approval this changes nothing, so an agent may ask in every mode.
    func askUser(_ questions: UserQuestionRequest, clock: ActivityClock) async -> UserQuestionResponse {
        guard let questionHandler else { return .cancelled }
        let response = await clock.withWatchdogPaused { await questionHandler(questions) }
        return Task.isCancelled ? .cancelled : response
    }

    var explicitResumeID: String? { resumeSessionID?.isEmpty == false ? resumeSessionID : nil }
    /// The person's MCP servers this turn gets, beside Ohm's own. An agent starts them before any tool of theirs is
    /// asked for, so a turn gets them only where it could use them: never in a private or locked Space, without tools,
    /// while it may only look, or with nobody to ask outside Full Access.
    var activeMCPServers: [OhmUserMCPServer] {
        guard hasOhmMCP, !forbidsTools, !policyContext.isPrivateSpace, policyContext.trustDialMode != .look,
            effectivePermissionMode != .readFolder, isFullAccess || policyContext.approvalHandler != nil
        else { return [] }
        return userMCPServers.filter { $0.isEnabled && !$0.hasReservedName }
    }
    /// Whether the person can be asked before a tool of theirs runs.
    var asksForMCPTools: Bool {
        !activeMCPServers.isEmpty && policyContext.approvalHandler != nil
    }
    var hasOhmMCP: Bool { mcpSocketPath?.isEmpty == false }
    var isGuardBrowserTurn: Bool { effectivePermissionMode == .guardMode && hasOhmMCP }
    var usesLeanProfile: Bool { isGuardBrowserTurn || forbidsTools }
    func processIdentity(includingUserServers: Bool = true) -> HarnessProcessIdentity {
        HarnessProcessIdentity(
            permissionMode: effectivePermissionMode, sandbox: sandbox,
            confinesCommands: confinesCommands, workingDirectory: spawnDirectory.path, skillFolders: skillFolders,
            mcpSocketPath: mcpSocketPath, mcpNonce: mcpNonce,
            mcpServers: OhmUserMCPServer.fingerprint(of: includingUserServers ? activeMCPServers : []))
    }

    var spawnDirectory: URL { Self.spawnDirectory(for: workingDirectory, in: effectivePermissionMode) }
    var combinedSystemPrompt: String? { SubprocessLifecycle.joinedNonEmpty([systemPrompt, dynamicContextPrompt]) }

    private var browserGuide: String {
        let guide = "\(pack[.math]) \(pack[.visuals]) \(pack[.web])"
        return hasOrchestrationTools && !forbidsTools ? "\(guide)\n\(pack[.orchestration])" : guide
    }
    private var folderPreamble: String {
        let agent = "\(pack[.fullAccessAgent]) \(browserGuide)"
        return isFullAccess ? "\(agent) \(pack[.fullAccessYes])" : agent
    }
    var isFullAccess: Bool { sandbox == .fullAccess }
    private var preamble: String {
        let agent = "\(pack[.browserAgent]) \(pack[.guardShell]) \(browserGuide)"
        return policyContext.isPrivateSpace ? agent : "\(agent) \(pack[.codingTask])"
    }

    var resolvedSystemInstructions: String? { withFolderBrief(ownInstructions(base: combinedSystemPrompt)) }
    var staticResolvedSystemInstructions: String? {
        withFolderBrief(ownInstructions(base: SubprocessLifecycle.sanitizedNonEmpty(systemPrompt)))
    }
    var userMessageForPersistentTurn: String {
        guard let dyn = SubprocessLifecycle.sanitizedNonEmpty(dynamicContextPrompt) else { return prompt }
        return "\(dyn)\n\n## User Request\n\(prompt)"
    }
    var fallbackPrompt: String { resumeFallbackPrompt ?? prompt }
    var commandParts: (words: String, context: String?)? {
        guard let command, isFullAccess else { return nil }
        return (command.words, SubprocessLifecycle.joinedNonEmpty([dynamicContextPrompt, command.rest]))
    }
    var asksForSuggestion: Bool { showsSuggestions && persistSession && !forbidsTools }

    func withPrompt(_ newPrompt: String) -> HarnessRequest {
        var request = self
        request.prompt = newPrompt
        return request
    }

    private func withFolderBrief(_ instructions: String?) -> String? {
        SubprocessLifecycle.joinedNonEmpty([instructions, folderBrief])
    }

    private func ownInstructions(base: String?) -> String? {
        let prefix =
            isGuardBrowserTurn
            ? preamble : (effectivePermissionMode != .guardMode && hasOhmMCP ? folderPreamble : nil)
        guard let prefix else { return base }
        return base.map { "\(prefix)\n\n\($0)" } ?? prefix
    }

    public static func spawnDirectory(for folder: URL?, in mode: HarnessPermissionMode) -> URL {
        folder.flatMap { mode == .guardMode ? nil : $0 } ?? FileManager.default.temporaryDirectory
    }
}

/// A job an agent's own tools left running, which outlives the turn that began it.
public struct HarnessPendingBackgroundTask: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let kind: String
    public let startedAt: Date
    public let command: String?
    public let output: String?

    public init(
        id: String, title: String, kind: String, startedAt: Date, command: String? = nil, output: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.startedAt = startedAt
        self.command = command
        self.output = output
    }
}

/// How such a job ended, in the agent's words.
public struct HarnessBackgroundTaskCompletion: Sendable, Equatable {
    public let taskID: String
    public let title: String
    public let outcome: String
    public let summary: String

    public init(taskID: String, title: String, outcome: String, summary: String) {
        self.taskID = taskID
        self.title = title
        self.outcome = outcome
        self.summary = summary
    }
}

/// Who hears of an agent's background jobs. Either call may come on any thread.
public struct HarnessBackgroundTaskObserver: Sendable {
    /// Jobs came or went.
    public let onChanged: @Sendable () -> Void
    /// A job ended that no turn will tell of, so its chat has to be woken for it.
    public let onCompletedWhileIdle: @Sendable (HarnessBackgroundTaskCompletion) -> Void

    public init(
        onChanged: @escaping @Sendable () -> Void,
        onCompletedWhileIdle: @escaping @Sendable (HarnessBackgroundTaskCompletion) -> Void
    ) {
        self.onChanged = onChanged
        self.onCompletedWhileIdle = onCompletedWhileIdle
    }
}

public protocol HarnessTransport: AnyObject, Sendable {
    var kind: HarnessKind { get }
    var offers: HarnessOffers { get }
    var hasWarmSession: Bool { get async }
    var lastSessionID: String? { get async }
    /// The jobs the agent runs on past its turns. These calls answer at once, so a list on screen can ask them.
    var pendingBackgroundTasks: [HarnessPendingBackgroundTask] { get }
    func setBackgroundTaskObserver(_ observer: HarnessBackgroundTaskObserver?)
    /// Ends job `id`, which then wakes nobody. An agent that can only stop them all ends the others with it. False when
    /// the agent runs no such job.
    @discardableResult
    func stopBackgroundTask(id: String) -> Bool
    func stopAllBackgroundTasks()
    func canResumeSession(sessionID: UUID) async -> Bool
    func prewarm(request: HarnessRequest) async
    func interrupt() async -> Bool
    /// Injects `prompt` directly into the active turn (such as Codex `turn/steer`), returning the stream of
    /// subsequent events for that live turn, or `nil` when the transport must interrupt and start a new turn.
    func steer(prompt: String) async -> AsyncStream<HarnessEvent>?
    func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent>
    func stop() async
}

extension HarnessTransport {
    public var offers: HarnessOffers { HarnessOffers() }
    public var hasWarmSession: Bool { get async { false } }
    public var lastSessionID: String? { get async { nil } }
    public var pendingBackgroundTasks: [HarnessPendingBackgroundTask] { [] }
    public func setBackgroundTaskObserver(_ observer: HarnessBackgroundTaskObserver?) {}
    public func stopBackgroundTask(id: String) -> Bool { false }
    public func stopAllBackgroundTasks() { for task in pendingBackgroundTasks { stopBackgroundTask(id: task.id) } }
    public func canResumeSession(sessionID: UUID) async -> Bool { false }
    public func prewarm(request: HarnessRequest) async {}
    public func interrupt() async -> Bool { false }
    public func steer(prompt: String) async -> AsyncStream<HarnessEvent>? { nil }
}
