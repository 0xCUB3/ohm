import Darwin
import Foundation
@_exported import OhmCore
import Synchronization

/// Shared process-group termination and reaping helpers for subprocess harness transports.
public enum SubprocessLifecycle {
    private static let trackedPIDs = Mutex<Set<pid_t>>([])
    private static let reapedPIDs = Mutex<Set<pid_t>>([])
    private static let trackedSocketDirs = Mutex<Set<URL>>([])

    static func registerTrackedPID(_ pid: pid_t) {
        guard pid > 0 else { return }
        reapedPIDs.withLock { _ = $0.remove(pid) }
        trackedPIDs.withLock { _ = $0.insert(pid) }
    }

    static func unregisterTrackedPID(_ pid: pid_t) {
        guard pid > 0 else { return }
        trackedPIDs.withLock { _ = $0.remove(pid) }
    }

    /// Whether process `pid` came from an agent this app started, however many shells down. A process its parent left
    /// behind still shares the agent's group, or this app stays the one macOS holds responsible for it.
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
        return pid != getpid() && responsibleProcess(for: pid) == getpid()
    }

    private static let responsiblePIDLookup: (@convention(c) (pid_t) -> pid_t)? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"
    ).map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }

    private static func responsibleProcess(for pid: pid_t) -> pid_t? {
        responsiblePIDLookup?(pid)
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

    /// Returns the oldest idle thread IDs to hibernate so at most `maxIdle`
    /// non-active, non-protected warm transports remain resident.
    public static func idleIDsToHibernate(
        lastUsed: [UUID: UInt64],
        activeIDs: Set<UUID>,
        protectedIDs: Set<UUID>,
        maxIdle: Int
    ) -> [UUID] {
        let candidates =
            lastUsed
            .filter { !activeIDs.contains($0.key) && !protectedIDs.contains($0.key) }
            .sorted { $0.value < $1.value }
        let overflow = max(0, candidates.count - max(0, maxIdle))
        return Array(candidates.prefix(overflow).map(\.key))
    }

    /// Synchronously terminates every tracked subprocess group and removes tracked ephemeral socket
    /// directories during app shutdown (`applicationWillTerminate` / `shutDownAndExit`).
    public static func terminateAllTrackedProcessGroupsSynchronously() {
        let pids = trackedPIDs.withLock { set -> [pid_t] in
            let copy = Array(set)
            set.removeAll()
            return copy
        }
        for pid in pids {
            terminateProcessGroup(pid: pid)
        }
        let dirs = trackedSocketDirs.withLock { set -> [URL] in
            let copy = Array(set)
            set.removeAll()
            return copy
        }
        for dir in dirs {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// SIGTERMs `pid`'s whole process group, then SIGKILLs whatever is left after ~100 ms. The group's own liveness
    /// decides, not the leader's: a leader that exits first (a launcher shim, a CLI dying on SIGTERM) must not
    /// strand descendants like an MCP server. The leader is reaped on the way, since a zombie still counts.
    static func terminateProcessGroup(pid: pid_t) {
        guard pid > 0 else { return }
        if reapedPIDs.withLock({ $0.contains(pid) }) { return }
        func groupGone() -> Bool {
            var status: Int32 = 0
            _ = waitpid(pid, &status, WNOHANG)
            return kill(-pid, 0) != 0 && errno == ESRCH
        }
        if groupGone() {
            markExited(pid)
            return
        }
        _ = kill(-pid, SIGTERM)
        for _ in 0..<10 {
            usleep(10_000)
            if groupGone() {
                markExited(pid)
                return
            }
        }
        _ = kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        markExited(pid)
    }

    static func reap(pid: pid_t, blocking: Bool = false) {
        guard pid > 0 else { return }
        if reapedPIDs.withLock({ $0.contains(pid) }) { return }
        var status: Int32 = 0
        var res: pid_t
        repeat {
            res = waitpid(pid, &status, blocking ? 0 : WNOHANG)
        } while blocking && res < 0 && errno == EINTR
        if res == pid || (res < 0 && errno == ECHILD) {
            markExited(pid)
        }
    }

    static func disableSigpipe(fd: Int32) {
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    static func configureBoundedSocket(fd: Int32, sendTimeoutSeconds: Int = 2) {
        guard fd >= 0 else { return }
        disableSigpipe(fd: fd)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: max(1, sendTimeoutSeconds), tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Gives a child that already delivered its final event a short window to exit on its own
    /// (flushing session state), then tears down whatever is left of its process group.
    static func reapAfterGrace(pid: pid_t, graceSeconds: TimeInterval = 2.0) {
        guard pid > 0 else { return }
        let deadline = Date().addingTimeInterval(graceSeconds)
        var status: Int32 = 0
        while Date() < deadline {
            if waitpid(pid, &status, WNOHANG) != 0 { break }
            usleep(10_000)
        }
        terminateProcessGroup(pid: pid)
        reap(pid: pid)
    }

    /// Spawns `arguments` in its own process group with stdin on `/dev/null` and stdout+stderr
    /// merged into one pipe. Returns the child PID and the read end, or the `posix_spawn` error.
    static func spawnJSONLChild(
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL?
    ) -> Result<(pid: pid_t, output: FileHandle), SpawnError> {
        spawnChild(arguments: arguments, environment: environment, workingDirectory: workingDirectory).map {
            ($0.pid, FileHandle(fileDescriptor: $0.stdout, closeOnDealloc: true))
        }
    }

    /// Parent-side ends of a spawned child's pipes.
    struct SpawnedChild: Sendable {
        let pid: pid_t
        let stdout: Int32
        let stdin: Int32?
        let stderr: Int32?
    }

    /// Spawns `arguments` in its own process group with stdout on a pipe. `pipeStdin` gives the parent the write end
    /// of the child's stdin (otherwise `/dev/null`); `separateStderr` gives stderr its own pipe (otherwise merged into
    /// stdout). The child inherits only these three descriptors (`POSIX_SPAWN_CLOEXEC_DEFAULT`), and the parent's
    /// pipe ends are close-on-exec, so concurrent spawns can't leak them into each other's children and hold off EOF.
    /// `ownSession` leaves the child without a terminal, which an interactive shell would stop to wait for.
    static func spawnChild(
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL?,
        pipeStdin: Bool = false,
        separateStderr: Bool = false,
        ownSession: Bool = false
    ) -> Result<SpawnedChild, SpawnError> {
        guard let executable = arguments.first else { return .failure(SpawnError(status: EINVAL)) }
        // A child given a folder runs there or not at all, never silently in the app's own working directory.
        let cwd = workingDirectory.map(\.path).flatMap { $0.isEmpty ? nil : $0 }
        if let cwd {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
                return .failure(SpawnError(status: ENOTDIR))
            }
        }
        var opened: [Int32] = []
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
            for fd in opened { close(fd) }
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
                for fd in opened { close(fd) }
                return .failure(SpawnError(status: status))
            }
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(
            &attr,
            Int16(
                (ownSession ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP) | POSIX_SPAWN_CLOEXEC_DEFAULT
                    | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attr, 0)
        // Swift's worker threads block signals, and a child inherits that. Without SIGCHLD an agent never hears that
        // a hook or command it ran has ended, and sits out that command's whole time limit.
        var noSignals = sigset_t()
        var allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)

        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let status = Self.withCStringArray(arguments) { argv in
            Self.withCStringArray(envStrings) { envp in
                posix_spawn(&pid, executable, &fileActions, &attr, argv, envp)
            }
        }
        for fd in [out.write, input?.read, err?.write].compactMap({ $0 }) { close(fd) }
        guard status == 0, pid > 0 else {
            for fd in [out.read, input?.write, err?.read].compactMap({ $0 }) { close(fd) }
            return .failure(SpawnError(status: status))
        }
        registerTrackedPID(pid)
        return .success(SpawnedChild(pid: pid, stdout: out.read, stdin: input?.write, stderr: err?.read))
    }

    struct SpawnError: Error {
        let status: Int32

        var reason: String {
            status == ENOENT ? "the program it runs with is missing" : String(cString: strerror(status))
        }
    }

    static func withCStringArray<R>(
        _ strings: [String],
        body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
    ) -> R {
        var cStrings: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
        cStrings.append(nil)
        defer {
            for ptr in cStrings where ptr != nil {
                free(ptr)
            }
        }
        return cStrings.withUnsafeBufferPointer { buf in
            body(buf.baseAddress!)
        }
    }

    /// Creates a `0700` per-run temp directory for harness config files (MCP config, instructions) and tracks it
    /// for synchronous quit-time cleanup.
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

    /// Reads newline-delimited output, touching `clock` on every chunk. Stops at EOF, on task
    /// cancellation, when an incomplete line exceeds `maxLineBytes`, or as soon as `onLine` reports a terminal event
    /// (returns `true`). A final line with no trailing newline is still delivered at EOF.
    /// Returns `true` when a terminal event ended the read early.
    static func pumpLines(
        from output: FileHandle,
        clock: ActivityClock,
        maxLineBytes: Int = LineBuffer.maxIncompleteLineBytes,
        onOverflow: ((Int) -> Void)? = nil,
        onLine: (Data) -> Bool
    ) -> Bool {
        var lines = LineBuffer(maxLineBytes: maxLineBytes)
        while !Task.isCancelled {
            switch lines.nextResult(from: output.fileDescriptor, clock: clock) {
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

    /// A live bidirectional stdio JSON-lines child process shared by persistent warm harnesses.
    struct PersistentChild: Sendable {
        let pid: pid_t
        let inWriteFD: Int32
        let outReadFD: Int32
        let stderr: StderrTail
    }

    static func spawnPersistentChild(
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL?
    ) -> Result<PersistentChild, SpawnError> {
        spawnChild(
            arguments: arguments,
            environment: environment,
            workingDirectory: workingDirectory,
            pipeStdin: true,
            separateStderr: true
        ).map { spawned in
            guard let inFD = spawned.stdin, let errFD = spawned.stderr else {
                preconditionFailure("piped stdin/stderr")
            }
            disableSigpipe(fd: inFD)
            return PersistentChild(
                pid: spawned.pid,
                inWriteFD: inFD,
                outReadFD: spawned.stdout,
                stderr: StderrTail(fd: errFD)
            )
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

    /// Merges the user's login `PATH` (when `base` isn't explicitly overridden) and attaches `OHM_MCP_NONCE`.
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
        let nanos = Int64((clamped - Double(whole)) * 1_000_000_000)
        return ContinuousClock.now.advanced(by: .seconds(whole) + .nanoseconds(nanos))
    }

    static func remainingMilliseconds(until target: ContinuousClock.Instant, cap: Int64) -> Int32 {
        let remaining = ContinuousClock.now.duration(to: target)
        let ms = remaining.components.seconds * 1_000 + remaining.components.attoseconds / 1_000_000_000_000_000
        return Int32(min(cap, max(1, ms)))
    }

    static func sanitizedNonEmpty(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    static func loginEnvironment(
        base: [String: String]? = nil,
        nonce: String? = nil,
        extra: [String: String] = [:],
        stripping: Set<String> = [],
        caseInsensitiveStrip: Bool = false
    ) -> [String: String] {
        var env = base ?? ProcessInfo.processInfo.environment
        if base == nil {
            let discoveryPath = HarnessDiscovery.captureLoginPATH(shell: HarnessDiscovery.resolveLoginShell())
            if !discoveryPath.isEmpty {
                env["PATH"] = discoveryPath.joined(separator: ":")
            }
        }
        if !stripping.isEmpty {
            if caseInsensitiveStrip {
                let lower = Set(stripping.map { $0.lowercased() })
                env = env.filter { !lower.contains($0.key.lowercased()) }
            } else {
                for key in stripping { env.removeValue(forKey: key) }
            }
        }
        for (key, value) in extra { env[key] = value }
        if let nonce, !nonce.isEmpty {
            env["OHM_MCP_NONCE"] = nonce
        }
        return env
    }

    /// Checks liveness without reaping an exited leader (`WNOWAIT`), so a zombie still returns `false` while
    /// leaving reaping and group termination to `terminateProcessGroup` / `reap`.
    static func isRunning(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if reapedPIDs.withLock({ $0.contains(pid) }) { return false }
        while true {
            var info = siginfo_t()
            let res = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if res == 0 {
                return info.si_pid == 0
            }
            if errno == EINTR { continue }
            return false
        }
    }

    /// Returns a process-local cache stamp combining resolved path, mtime, ctime, and file size.
    /// Returns `nil` when the file cannot be stat'd.
    static func fileStatStamp(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return
            "\(path)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)|\(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)|\(st.st_size)"
    }
}

/// Splits a child's stdout into `\n`-terminated lines. Raw bytes are buffered until a newline, so a JSON event split
/// across reads, mid-codepoint or past 64 KB, reassembles intact; each byte is scanned once however long the line.
/// A line may be as long as an agent needs, since a picture it makes is one. The cap of `maxLineBytes` only keeps a
/// subprocess that never ends a line from exhausting memory.
struct LineBuffer: Sendable {
    static let maxIncompleteLineBytes = 1 << 30

    enum ReadResult: Sendable, Equatable {
        case line(Data)
        case eof
        case exceededLimit(Int)
    }

    let maxLineBytes: Int
    private var bytes: [UInt8] = []
    private var lineStart = 0
    private var scanned = 0
    private var incompleteLineBytes = 0
    private(set) var didExceedLimit = false

    init(maxLineBytes: Int = LineBuffer.maxIncompleteLineBytes) {
        self.maxLineBytes = max(1, maxLineBytes)
    }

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
        didExceedLimit = true
        bytes.removeAll(keepingCapacity: false)
        lineStart = 0
        scanned = 0
        incompleteLineBytes = 0
        return false
    }

    /// The next complete line, without its `\n`.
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

    /// Whatever follows the last newline (a final line the writer never terminated), emptying the buffer.
    mutating func takeRemainder() -> Data? {
        let limit = maxLineBytes
        defer { self = LineBuffer(maxLineBytes: limit) }
        return lineStart < bytes.count ? Data(bytes[lineStart...]) : nil
    }

    /// The next line from `fd`, reading as needed (retrying `EINTR`) and touching `clock` per chunk.
    mutating func nextResult(from fd: Int32, clock: ActivityClock) -> ReadResult {
        if didExceedLimit { return .exceededLimit(maxLineBytes) }
        var chunk: [UInt8] = []
        while !Task.isCancelled {
            if let line = nextLine() { return .line(line) }
            if chunk.isEmpty { chunk = [UInt8](repeating: 0, count: 64 * 1024) }
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else {
                return takeRemainder().map(ReadResult.line) ?? .eof
            }
            clock.touch()
            guard append(chunk[..<n]) else {
                return .exceededLimit(maxLineBytes)
            }
        }
        return .eof
    }

    /// The next line from `fd`, reading as needed (retrying `EINTR`) and touching `clock` per chunk. At EOF, a read
    /// error, or buffer overflow (`didExceedLimit == true`), returns the unterminated remainder once (except on
    /// overflow), then `nil`.
    mutating func next(from fd: Int32, clock: ActivityClock) -> Data? {
        switch nextResult(from: fd, clock: clock) {
        case .line(let line): return line
        case .eof, .exceededLimit: return nil
        }
    }
}

extension Array where Element: Sendable {
    /// Runs `transform` on every element concurrently and returns the results in input order. The only task-group
    /// fan-out in this module: it awaits into a local before pairing with the index, because `-c release` builds
    /// lose the index in `return (index, await …)`.
    func concurrentMap<T: Sendable>(
        maxConcurrency: Int? = nil,
        _ transform: @escaping @Sendable (Element) async -> T
    ) async -> [T] {
        guard !isEmpty else { return [] }
        let limit = Swift.max(1, Swift.min(maxConcurrency ?? count, count))
        return await withTaskGroup(of: (Int, T).self) { group in
            var nextIndex = 0
            var results = [T?](repeating: nil, count: count)
            func enqueueNext() {
                guard nextIndex < count else { return }
                let index = nextIndex
                let element = self[index]
                nextIndex += 1
                group.addTask {
                    let value = await transform(element)
                    return (index, value)
                }
            }
            for _ in 0..<limit { enqueueNext() }
            for await (index, value) in group {
                results[index] = value
                enqueueNext()
            }
            return results.compactMap { $0 }
        }
    }
}

/// Thread-safe reference cell holding an in-flight child/handshake PID so `stop()` can kill it immediately.
final class LivePIDBox: Sendable {
    private let state = Mutex<pid_t?>(nil)

    func set(_ pid: pid_t) {
        state.withLock { $0 = pid }
    }

    func clear(ifMatching pid: pid_t) {
        state.withLock { if $0 == pid { $0 = nil } }
    }

    func takeAndTerminate() {
        if let pid = state.withLock({
            let p = $0
            $0 = nil
            return p
        }) {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
        }
    }
}

/// Thread-safe timestamp tracker shared by subprocess harness watchdogs.
final class ActivityClock: Sendable {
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

    private let state = Mutex(State())

    var timeoutReason: TimeoutReason? {
        state.withLock { $0.timeoutReason }
    }

    /// What to tell the person when this clock ended the turn.
    func timeoutMessage(agentName: String) -> String? {
        switch timeoutReason {
        case nil: nil
        case .idle:
            "\(agentName) stopped responding, so Ohm ended the turn."
        case .maxBusyDuration:
            "\(agentName) reached the maximum turn wait time, so Ohm ended the turn."
        }
    }

    func touch() {
        state.withLock { $0.lastActivity = Date() }
    }

    /// Suspends watchdog timeout firing while awaiting an external decision (for example, user approval),
    /// then resets the idle clock so the post-approval window starts fresh.
    func withWatchdogPaused<T>(_ body: () async -> T) async -> T {
        state.withLock {
            $0.pausedCount += 1
        }
        defer {
            state.withLock {
                $0.pausedCount = max(0, $0.pausedCount - 1)
                $0.lastActivity = Date()
            }
        }
        return await body()
    }

    /// Watches a turn's process and ends its group once the agent stops responding.
    func watchTurn(_ request: HarnessRequest, pid: pid_t, timeoutSeconds: TimeInterval) -> Task<Void, Never> {
        startWatchdog(
            timeoutSeconds: timeoutSeconds, isBusy: request.isToolCallBusy,
            isWaitingForPerson: request.isWaitingForPerson
        ) {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
        }
    }

    func startWatchdog(
        timeoutSeconds: TimeInterval,
        maxBusyPauseSeconds: TimeInterval = 600.0,
        isBusy: (@Sendable () -> Bool)? = nil,
        isWaitingForPerson: (@Sendable () -> Bool)? = nil,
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
                    // The person takes as long as they like to answer.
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
                    if now.timeIntervalSince(state.lastActivity) >= timeoutSeconds {
                        state.timeoutReason = .idle
                        return true
                    }
                    return false
                }
                if timedOut {
                    onTimeout()
                    break
                }
            }
        }
    }
}

/// The last few KB of a child's stderr, drained on a dispatch queue so a chatty child never blocks on a full pipe
/// (and no cooperative thread is parked on a read). Failure messages append it so an early exit is actionable.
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

    deinit {
        handle.readabilityHandler = nil
    }

    /// `message` plus the stderr tail, once the pipe hits EOF (the child is gone) or `wait` elapses.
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
    /// `claude --effort` accepts low|medium|high|xhigh|max. Claude has no "off".
    public var claudeFlag: String {
        self < .low ? Self.low.rawValue : rawValue
    }

    /// Codex accepts none|minimal|low|medium|high|xhigh|max.
    public var codexValue: String {
        switch self {
        case .off: return "none"
        default: return rawValue
        }
    }
}

public enum HarnessToolKind: String, Sendable, Codable, Equatable, Hashable {
    case read, edit, command, webSearch, codeSearch, fetch, browser, memory, reasoning, agent, mcp, other

    private static let ohmToolPrefixes = ["mcp__ohm__", "ohm/", "ohm__"]
    private static let knownOhmFamilies = [
        "browser_", "vault_", "memory_", "workspace_", "thread_", "orchestrator_",
    ]
    private static let exactOhmToolNames: Set<String> = [
        "computer", "delegate_task", "task_status", "task_cancel",
    ]
    private static let agentRuntimePathFragments = [
        "/ohm/ask/providers/",
        "/antigravity-acp/",
        "/providers/antigravity/",
        "/.gemini/antigravity/",
    ]

    /// Returns whether `rawPath` points inside an agent harness's internal runtime, MCP schema, or provider directory.
    public static func isAgentRuntimePath(_ rawPath: String) -> Bool {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/").lowercased()
        return agentRuntimePathFragments.contains(where: { normalized.contains($0) })
    }

    /// Strips any Ohm MCP server prefix (`mcp__ohm__`, `ohm/`, `ohm__`) and returns the canonical bare tool name.
    /// Non-Ohm tool names are returned trimmed as-is.
    public static func canonicalOhmToolName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        for prefix in ohmToolPrefixes where lower.hasPrefix(prefix) {
            let bare = String(lower.dropFirst(prefix.count))
            return bare.isEmpty ? trimmed : bare
        }
        return trimmed
    }

    /// Returns whether `raw` names an Ohm MCP tool. When `server` is non-nil and non-empty,
    /// only tools served by `"ohm"` match.
    public static func isOhmToolName(_ raw: String, server: String? = nil) -> Bool {
        if let trimmedServer = server?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedServer.isEmpty {
            return trimmedServer.lowercased() == "ohm"
        }
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ohmToolPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        return knownOhmFamilies.contains(where: { lower.hasPrefix($0) }) || exactOhmToolNames.contains(lower)
    }

    /// Maps an Ohm MCP tool name (with or without `mcp__ohm__`, `ohm/`, or `ohm__` prefix) to a canonical
    /// `HarnessToolKind` shared across Claude, Codex, and ACP. Returns `nil` for non-Ohm tools.
    public static func ohmToolKind(for rawToolName: String, server: String? = nil) -> HarnessToolKind? {
        guard isOhmToolName(rawToolName, server: server) else { return nil }
        let name = canonicalOhmToolName(rawToolName).lowercased()
        switch name {
        case "browser_search": return .webSearch
        case "browser_fetch": return .fetch
        case "workspace_read", "workspace_list", "workspace_locate": return .read
        case "workspace_write", "workspace_edit", "workspace_create": return .edit
        case "workspace_run": return .command
        case "orchestrator_capabilities", "delegate_task", "task_status", "task_cancel": return .agent
        case "computer": return .other
        default: break
        }
        if name.hasPrefix("browser_") { return .browser }
        if name.hasPrefix("thread_") { return .agent }
        if name.hasPrefix("vault_") || name.hasPrefix("memory_") { return .memory }
        if name.hasPrefix("workspace_") { return .read }
        return .mcp
    }

    /// Extracts the leading executable token (basename without path) from a shell command string,
    /// unwrapping outer shell wrappers (`sh`, `bash`, `zsh`, `env`, ...) and skipping `KEY=VALUE` assignments.
    public static func firstProgramToken(from command: String) -> String? {
        // A folder it only moves to first says nothing of what it did.
        var tokens = shellTokens(from: AgentStepWork(command: innerCommand(command)).headline ?? command)
        let shellNames: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh"]
        for _ in 0..<4 {
            var idx = 0
            while idx < tokens.count && isEnvAssignment(tokens[idx]) {
                idx += 1
            }
            guard idx < tokens.count else { return nil }
            let rawProg = tokens[idx]
            let base = (rawProg as NSString).lastPathComponent
            let progName = base.isEmpty ? rawProg : base

            if progName == "env" {
                idx += 1
                while idx < tokens.count {
                    let arg = tokens[idx]
                    if arg == "--" {
                        idx += 1
                        break
                    }
                    if arg == "-u" || arg == "-C" {
                        idx += 2
                        continue
                    }
                    if arg == "-S", idx + 1 < tokens.count {
                        let splitArg = shellTokens(from: tokens[idx + 1])
                        tokens = splitArg + Array(tokens.dropFirst(idx + 2))
                        idx = 0
                        break
                    }
                    if arg.hasPrefix("-") {
                        idx += 1
                        continue
                    }
                    break
                }
                if idx > 0 {
                    tokens = Array(tokens.dropFirst(min(idx, tokens.count)))
                }
                continue
            }

            if shellNames.contains(progName.lowercased()) {
                var argIdx = idx + 1
                var innerCommand: String?
                while argIdx < tokens.count {
                    let arg = tokens[argIdx]
                    if arg == "--" { break }
                    if arg == "-o" || arg == "+o" {
                        argIdx += 2
                        continue
                    }
                    if arg.hasPrefix("-"), !arg.hasPrefix("--"), !arg.contains("="), arg.dropFirst().contains("c") {
                        if argIdx + 1 < tokens.count {
                            innerCommand = tokens[argIdx + 1]
                        }
                        break
                    }
                    if arg.hasPrefix("-") || arg.hasPrefix("+") {
                        argIdx += 1
                        continue
                    }
                    break
                }
                if let innerCommand {
                    tokens = shellTokens(from: innerCommand)
                    continue
                }
            }

            return progName
        }
        return nil
    }

    /// `command` without the shell an agent hands it to, such as `/bin/zsh -lc '…'` or `/bin/zsh -l -c '…'`.
    public static func innerCommand(_ command: String) -> String {
        let tokens = shellTokens(from: command)
        guard tokens.count >= 3,
            ["sh", "bash", "zsh", "fish", "dash", "ksh"].contains(
                ((tokens[0] as NSString).lastPathComponent).lowercased())
        else { return command }
        var idx = 1
        while idx < tokens.count {
            let arg = tokens[idx]
            if arg == "--" { return command }
            if arg == "-o" || arg == "+o" {
                idx += 2
                continue
            }
            if arg.hasPrefix("-"), !arg.hasPrefix("--"), !arg.contains("="), arg.dropFirst().contains("c") {
                guard idx + 1 < tokens.count else { return command }
                let rest = tokens[(idx + 1)...]
                return rest.count == 1 ? rest[rest.startIndex] : rest.joined(separator: " ")
            }
            if arg.hasPrefix("-") || arg.hasPrefix("+") {
                idx += 1
                continue
            }
            return command
        }
        return command
    }

    /// Concise single-line label for a shell command step (strips `/bin/zsh -lc` wrapper, leading
    /// `cd`/env noise, surrounding quotes, and collapses whitespace).
    public static func readableCommandTitle(_ command: String, maxLength: Int = 120) -> String {
        let unwrapped = innerCommand(command.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = AgentStepWork(command: unwrapped).headline ?? unwrapped
        var single = base.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if single.count >= 2,
            (single.first == "'" && single.last == "'") || (single.first == "\"" && single.last == "\"")
        {
            single = String(single.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard single.count > maxLength else { return single }
        return String(single.prefix(max(1, maxLength - 1))) + "…"
    }

    /// The `intent` an agent gave a tool call, found wherever it hands its arguments over, cut to one short line.
    static func intent(in call: [String: Any]?) -> String? {
        guard let call else { return nil }
        if let raw = call["intent"] as? String {
            let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let text = ApprovalTextSanitizer.bounded(line, limit: 80).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        for key in ["arguments", "input", "rawInput", "args", "Arguments", "tool_input"] {
            if let nested = call[key] as? [String: Any] {
                if let intent = intent(in: nested) { return intent }
            } else if let json = call[key] as? String, let intent = intent(in: OhmJSON.parseObject(json)) {
                return intent
            }
        }
        return nil
    }

    /// Extracts the first non-empty string (or first element of a `urls` array) from tool arguments and scrubs URLs.
    static func extractTarget(
        from input: [String: Any]?,
        keys: [String]
    ) -> (target: String?, count: Int?) {
        guard let input else { return (nil, nil) }
        for key in keys {
            if key == "urls", let urls = input["urls"] as? [String] {
                let clean = urls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if let first = clean.first {
                    return (scrubURLTarget(first), clean.count > 1 ? clean.count : nil)
                }
            } else if let raw = (input[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty
            {
                return (scrubURLTarget(raw), nil)
            }
        }
        return (nil, nil)
    }

    /// Strips `?query`, `#fragment`, and userinfo from HTTP(S) URLs so secrets in URL targets never leak to UI labels.
    public static func scrubURLTarget(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else {
            return trimmed
        }
        if var comps = URLComponents(string: trimmed), comps.host?.isEmpty == false {
            comps.query = nil
            comps.fragment = nil
            comps.user = nil
            comps.password = nil
            if let cleaned = comps.string {
                return cleaned
            }
        }
        if let idx = trimmed.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            return String(trimmed[..<idx])
        }
        return trimmed
    }

    private static func isEnvAssignment(_ token: String) -> Bool {
        guard let eqIndex = token.firstIndex(of: "="), eqIndex != token.startIndex else {
            return false
        }
        let key = token[..<eqIndex]
        return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func shellTokens(from command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        for ch in command {
            if escaped {
                current.append(ch)
                escaped = false
                inToken = true
                continue
            }
            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    current.append(ch)
                }
                inToken = true
                continue
            }
            if inDoubleQuote {
                if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                } else {
                    current.append(ch)
                }
                inToken = true
                continue
            }
            if ch == "\\" {
                escaped = true
                inToken = true
            } else if ch == "'" {
                inSingleQuote = true
                inToken = true
            } else if ch == "\"" {
                inDoubleQuote = true
                inToken = true
            } else if ch.isWhitespace {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
            } else {
                current.append(ch)
                inToken = true
            }
        }
        if inToken {
            tokens.append(current)
        }
        return tokens
    }
}

public enum HarnessEvent: Sendable, Equatable {
    case textDelta(String)
    case reasoningDelta(String)
    case modelResolved(String)
    case toolCallStarted(name: String, callID: String)
    /// `intent` is the agent's own short name for what the call is for, shown as it is and never acted on.
    case toolCallDetail(callID: String, kind: HarnessToolKind, target: String?, count: Int?, intent: String? = nil)
    /// `failure` is what a failed call told the agent, as `failureText` cuts it.
    case toolCallFinished(name: String, callID: String, isError: Bool, failure: String? = nil)
    /// What a call ran, changed or found, as far as its agent has said, for the person to open.
    case toolCallWork(callID: String, AgentStepWork)
    /// What a running command printed since the last of these.
    case toolCallOutput(callID: String, String)
    case approvalRequired(AgentApprovalRequest)
    /// What the agent counts for its session so far, which `ohm exec --json` prints.
    case usage(inputTokens: Int, outputTokens: Int, costMicros: Int64)
    case completed(finalText: String)
    case failed(message: String)
}

extension HarnessEvent {
    /// The message in a failed tool call's `output`, whichever shape an agent hands it on in, short enough for a row.
    static func failureText(_ output: Any?) -> String? {
        let text: String?
        switch output {
        case let string as String: text = string
        case let list as [Any]: text = list.lazy.compactMap { failureText($0) }.first
        case let object as [String: Any]:
            if let message = object["message"] as? String {
                text = message
            } else {
                text =
                    ["text", "error", "content", "structured_content"].lazy.compactMap { failureText(object[$0]) }
                    .first
            }
        default: text = nil
        }
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.hasPrefix("{"), let object = OhmJSON.parseObject(text), let inner = failureText(object) { return inner }
        return ApprovalTextSanitizer.bounded(text, limit: 600)
    }
}

/// How an agent runs, which its chat's folder and the person's permission mode decide together.
public enum HarnessPermissionMode: String, Sendable, Codable, Equatable, CaseIterable {
    /// Without a folder: only Ohm's tools.
    case guardMode = "guard"
    /// In the folder, whose files and rules it reads and never changes.
    case readFolder = "read-folder"
    /// In the folder, asking before it changes or runs anything.
    case askInFolder = "ask-in-folder"
    /// In the folder, with every tool of its own.
    case fullAccess = "full-access"

    public init(_ gate: AgentFolderGate) {
        self = gate.changes ? .fullAccess : gate.asks ? .askInFolder : gate.reads ? .readFolder : .guardMode
    }
}

public struct HarnessRequest: Sendable {
    public let sessionID: UUID
    public private(set) var prompt: String
    /// Optional handoff-wrapped prompt used only when resuming a saved session fails and the harness
    /// falls back to a fresh session before producing any output.
    public let resumeFallbackPrompt: String?
    public let systemPrompt: String?
    /// Optional per-turn dynamic browser context (active tab, snapshot, memory recall) passed in the
    /// user turn when reusing a pre-warmed persistent harness whose static system prompt is already loaded.
    public private(set) var dynamicContextPrompt: String?
    public let model: String?
    public let reasoningEffort: HarnessReasoningEffort
    public let fastMode: Bool
    public let fastTierID: String?
    public let workingDirectory: URL?
    /// What the folder tells the agent, read once so that everything the turn says of it agrees.
    public private(set) var folderInstructions: FolderInstructions?
    public let policyContext: AgentPolicyContext
    public let permissionMode: HarnessPermissionMode
    public let mcpSocketPath: String?
    public let mcpNonce: String?
    public let resumeSessionID: String?
    public let persistSession: Bool
    /// The words of the prompt when they run a command of the agent's, which reads one only on its own, and
    /// everything the prompt says besides.
    public private(set) var command: (words: String, rest: String)?
    /// Whether someone is there to see what the agent suggests they say next, which costs it a little work.
    private let showsSuggestions: Bool
    /// Whether the turn only writes text: the agent runs with its own tools
    /// off, no MCP server, and none of the person's instruction files.
    public let forbidsTools: Bool
    /// What Ohm tells the agent. A chat's turns share the pack it began with.
    public let pack: AskPack
    public let isToolCallBusy: (@Sendable () -> Bool)?
    /// Whether one of the turn's tool calls waits for the person, which never counts as an agent that stopped.
    public let isWaitingForPerson: (@Sendable () -> Bool)?

    /// A private Space is always Guard, and so is any turn without a folder: a CLI's own tools need one the person
    /// chose, and otherwise it reaches files only through Ohm's host-confined `workspace_*` tools. Read only and a turn
    /// nobody can answer change nothing there.
    public var effectivePermissionMode: HarnessPermissionMode {
        guard !policyContext.isPrivateSpace, workingDirectory != nil, permissionMode != .guardMode else {
            return .guardMode
        }
        if policyContext.trustDialMode == .look { return .readFolder }
        return permissionMode == .askInFolder && policyContext.approvalHandler == nil ? .readFolder : permissionMode
    }

    /// What every agent in every mode is told of the chat's folder: where it is, what the agent can do there, and its
    /// instructions in full. A mode that keeps the agent's tools out of the folder keeps none of this from it.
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
        return [
            "This chat's folder is \(folder.folder). \(access)",
            folder.text.map { "Follow the folder's instructions below from your first reply on.\n\n\($0)" },
            missing.isEmpty ? nil : "Left out, since they may hold secrets, aren't text or are too long: \(missing)",
        ].compactMap(\.self).joined(separator: "\n\n")
    }

    /// The same turn for a session that was told `told` of its folder when it began and has heard of every change up to
    /// `known`. What it was told then stays as it was, since an agent takes other instructions only by starting over
    /// with all of them, and the news comes with the person's words.
    public func keeping(_ told: FolderInstructions, known: FolderInstructions) -> HarnessRequest {
        guard let now = folderInstructions, now.folder == told.folder else { return self }
        var request = self
        request.folderInstructions = told
        if let news = now.changes(since: known) {
            request.dynamicContextPrompt = [news, dynamicContextPrompt].compactMap(\.self).joined(separator: "\n\n")
        }
        return request
    }

    /// The same turn with the folder's brief ahead of the person's words, for a session that began without it.
    func tellingFolder() -> HarnessRequest {
        guard let folderBrief else { return self }
        let news = "\(folderBrief)\n\nThis takes the place of anything you were told of this chat's folder before."
        var request = withPrompt("\(news)\n\n## User Request\n\(prompt)")
        request.command = command.map { ($0.words, "\(news)\n\n\($0.rest)") }
        return request
    }

    /// Whether the person lets the agent's own tool do what `approval` says in the folder, once they answer.
    func allows(_ approval: AgentApprovalRequest?, clock: ActivityClock) async -> Bool {
        guard effectivePermissionMode != .readFolder, !policyContext.isPrivateSpace,
            policyContext.trustDialMode != .look, let handler = policyContext.approvalHandler, var approval
        else { return false }
        approval.folder = effectivePermissionMode == .guardMode ? nil : workingDirectory?.path
        let allowed = await clock.withWatchdogPaused { await handler(approval) }
        return allowed && !Task.isCancelled
    }

    /// The saved session the request names, if any.
    var explicitResumeID: String? { resumeSessionID?.isEmpty == false ? resumeSessionID : nil }

    /// Whether the agent gets Ohm's tools.
    var hasOhmMCP: Bool { mcpSocketPath?.isEmpty == false }

    /// Guard-mode browser turn (Ohm MCP attached, no workspace access): CLI harnesses swap their
    /// coding-agent system prompt and user-global context for `leanBrowserInstructions`.
    var isGuardBrowserTurn: Bool {
        effectivePermissionMode == .guardMode && hasOhmMCP
    }

    /// Whether the agent runs with Ohm's instructions in place of its own coding ones.
    var usesLeanProfile: Bool { isGuardBrowserTurn || forbidsTools }

    /// Where a CLI harness runs: the chat's folder, or without one a neutral folder, so nothing of another leaks in.
    public static func spawnDirectory(for folder: URL?, in mode: HarnessPermissionMode) -> URL {
        folder.flatMap { mode == .guardMode ? nil : $0 } ?? FileManager.default.temporaryDirectory
    }

    var spawnDirectory: URL { Self.spawnDirectory(for: workingDirectory, in: effectivePermissionMode) }

    /// Combined `systemPrompt` and `dynamicContextPrompt` for cold spawns that take the full system prompt at startup.
    var combinedSystemPrompt: String? {
        let parts = [systemPrompt, dynamicContextPrompt]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private var browserGuide: String { "\(pack[.math]) \(pack[.visuals]) \(pack[.web])" }

    private var fullAccessPreamble: String { "\(pack[.fullAccessAgent]) \(browserGuide)" }

    /// The role preamble; Private Space never mentions local project folders.
    private var preamble: String {
        let agent = "\(pack[.browserAgent]) \(pack[.guardShell]) \(browserGuide)"
        return policyContext.isPrivateSpace ? agent : "\(agent) \(pack[.codingTask])"
    }

    /// Everything an agent is told at the start of a cold or single-shot turn, whichever it is.
    var resolvedSystemInstructions: String? { withFolderBrief(ownInstructions(base: combinedSystemPrompt)) }

    /// Everything an agent is told at the start of a persistent warm session, whichever it is.
    var staticResolvedSystemInstructions: String? {
        withFolderBrief(ownInstructions(base: SubprocessLifecycle.sanitizedNonEmpty(systemPrompt)))
    }

    private func withFolderBrief(_ instructions: String?) -> String? {
        let parts = [instructions, folderBrief].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private func ownInstructions(base: String?) -> String? {
        let prefix: String? =
            isGuardBrowserTurn
            ? preamble : (effectivePermissionMode != .guardMode && hasOhmMCP ? fullAccessPreamble : nil)
        guard let prefix else { return base }
        return base.map { "\(prefix)\n\n\($0)" } ?? prefix
    }

    /// User-turn message for a pre-warmed persistent session: prepends `dynamicContextPrompt` when present.
    var userMessageForPersistentTurn: String {
        guard let dyn = dynamicContextPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !dyn.isEmpty else {
            return prompt
        }
        return "\(dyn)\n\n## User Request\n\(prompt)"
    }

    var fallbackPrompt: String {
        resumeFallbackPrompt ?? prompt
    }

    /// The person's command, and what Ohm says beside it in a part of its own. A command can run a shell of its
    /// own, so only Full Access has them.
    var commandParts: (words: String, context: String?)? {
        guard let command, effectivePermissionMode == .fullAccess else { return nil }
        let context = [dynamicContextPrompt, command.rest]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return (command.words, context.isEmpty ? nil : context.joined(separator: "\n\n"))
    }

    /// Only a kept session can still say something once its turn is over.
    var asksForSuggestion: Bool { showsSuggestions && persistSession && !forbidsTools }

    func withPrompt(_ newPrompt: String) -> HarnessRequest {
        var request = self
        request.prompt = newPrompt
        return request
    }

    public init(
        sessionID: UUID = UUID(),
        prompt: String,
        resumeFallbackPrompt: String? = nil,
        systemPrompt: String? = nil,
        dynamicContextPrompt: String? = nil,
        model: String? = nil,
        reasoningEffort: HarnessReasoningEffort = .low,
        fastMode: Bool = false,
        fastTierID: String? = nil,
        workingDirectory: URL? = nil,
        policyContext: AgentPolicyContext = AgentPolicyContext(),
        permissionMode: HarnessPermissionMode = .guardMode,
        mcpSocketPath: String? = nil,
        mcpNonce: String? = nil,
        resumeSessionID: String? = nil,
        persistSession: Bool = false,
        command: (words: String, rest: String)? = nil,
        showsSuggestions: Bool = false,
        forbidsTools: Bool = false,
        pack: AskPack = .current,
        isToolCallBusy: (@Sendable () -> Bool)? = nil,
        isWaitingForPerson: (@Sendable () -> Bool)? = nil
    ) {
        self.sessionID = sessionID
        self.prompt = prompt
        self.resumeFallbackPrompt = policyContext.isPrivateSpace ? nil : resumeFallbackPrompt
        self.systemPrompt = systemPrompt
        self.dynamicContextPrompt = policyContext.isPrivateSpace ? nil : dynamicContextPrompt
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.fastMode = fastMode
        self.fastTierID = fastTierID
        self.workingDirectory = workingDirectory
        folderInstructions = forbidsTools ? nil : workingDirectory.map { FolderInstructions(of: $0) }
        self.policyContext = policyContext
        self.permissionMode = permissionMode
        self.mcpSocketPath = mcpSocketPath
        self.mcpNonce = mcpNonce
        self.resumeSessionID = policyContext.isPrivateSpace ? nil : resumeSessionID
        self.persistSession = policyContext.isPrivateSpace ? false : persistSession
        self.command = command
        self.showsSuggestions = showsSuggestions
        self.forbidsTools = forbidsTools
        self.pack = pack
        self.isToolCallBusy = isToolCallBusy
        self.isWaitingForPerson = isWaitingForPerson
    }
}

public protocol HarnessTransport: AnyObject, Sendable {
    var kind: HarnessKind { get }
    /// What the agent offers the person who writes to it.
    var offers: HarnessOffers { get }
    var hasWarmSession: Bool { get async }
    var lastSessionID: String? { get async }
    func canResumeSession(sessionID: UUID) async -> Bool
    func prewarm(request: HarnessRequest) async
    func interrupt() async -> Bool
    func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent>
    func stop() async
}

extension HarnessTransport {
    public var offers: HarnessOffers { HarnessOffers() }
    public var hasWarmSession: Bool {
        get async { false }
    }
    public var lastSessionID: String? {
        get async { nil }
    }
    public func canResumeSession(sessionID: UUID) async -> Bool { false }
    public func prewarm(request: HarnessRequest) async {}
    public func interrupt() async -> Bool { false }
}
