import Darwin
import Dispatch
import Foundation
import OhmCore
import Synchronization

// MARK: - Types

/// Background process tracked by `OhmProcessWatcher` via kernel `EVFILT_PROC` events.
public struct OhmWatchedJob: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    public let threadID: UUID
    public let pid: pid_t
    public let label: String
    public let logFilePath: String?
    public let awaited: Bool
    public let timeoutSeconds: TimeInterval?
    public let startedAt: Date
    public let authorizedWorkspacePath: String?

    /// Whether this job holds turn completion until it exits or times out.
    public var holdsCompletion: Bool { awaited }

    /// Converts an arbitrary integer into a valid positive `pid_t` without trapping on overflow.
    public static func validatedPID(_ raw: Int) -> pid_t? {
        guard raw > 0, let pid = pid_t(exactly: raw), pid > 0, pid < pid_t.max else { return nil }
        return pid
    }

    public init(
        id: UUID = UUID(),
        threadID: UUID,
        pid: pid_t,
        label: String,
        logFilePath: String? = nil,
        awaited: Bool = true,
        timeoutSeconds: TimeInterval? = nil,
        startedAt: Date = Date(),
        authorizedWorkspacePath: String? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.pid = pid
        self.label = label
        self.logFilePath = logFilePath
        self.awaited = awaited
        self.timeoutSeconds = timeoutSeconds
        self.startedAt = startedAt
        self.authorizedWorkspacePath = authorizedWorkspacePath
    }
}

/// Reactive event emitted when a watched background process exits or hits its timeout.
public enum OhmWatchedJobEvent: Sendable, Equatable {
    case completed(job: OhmWatchedJob, exitCode: Int32?, logTail: String?, note: String?)
    case timedOut(job: OhmWatchedJob, logTail: String?)

    public var job: OhmWatchedJob {
        switch self {
        case .completed(let job, _, _, _), .timedOut(let job, _): job
        }
    }

    public var threadID: UUID { job.threadID }
}

// MARK: - Watcher

/// Zero-idle-CPU background process watcher powered by a single macOS `kqueue` (`EVFILT_PROC`).
///
/// Observes `NOTE_EXIT | NOTE_EXITSTATUS` without calling `waitpid`, so parents retain reaping
/// ownership. Arms one coalesced `DispatchSourceTimer` only while timed watches exist.
public final class OhmProcessWatcher: Sendable {
    // MARK: - Types

    private struct DirectoryIdentity: Sendable, Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    private struct Entry {
        let job: OhmWatchedJob
        let deadline: Date?
        let pinnedWorkspace: DirectoryIdentity?
    }

    private struct State {
        var kqueueFD: Int32 = -1
        var readSource: DispatchSourceRead?
        var timeoutTimer: DispatchSourceTimer?
        var armedDeadline: Date?
        var entries: [UUID: Entry] = [:]
        var jobIDsByPID: [pid_t: Set<UUID>] = [:]
    }

    // MARK: - Static Variables

    public static let maxLogTailChars = 2_000
    private static let logReadWindowBytes = 16_384
    private static let maxBatchEvents = 32
    private static let alreadyExitedNote = "already exited"
    private static let outsideWorkspaceNote = "log path outside workspace"
    private static let workspaceRootChangedNote = "workspace root changed"

    // MARK: - Variables

    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "app.ohm.agent.process-watcher", qos: .utility)
    private let state = Mutex<State>(State())
    private let onEvent: @Sendable (OhmWatchedJobEvent) -> Void

    public var hasArmedTimer: Bool { state.withLock { $0.timeoutTimer != nil } }
    public var activeJobCount: Int { state.withLock { $0.entries.count } }

    // MARK: - Initializers

    public init(
        now: @escaping @Sendable () -> Date = Date.init,
        onEvent: @escaping @Sendable (OhmWatchedJobEvent) -> Void
    ) {
        self.now = now
        self.onEvent = onEvent
    }

    deinit { stop() }

    // MARK: - Actions - Watching

    /// Begins watching `job`; immediately emits `.completed` if its PID is invalid or already exited.
    public func watch(_ job: OhmWatchedJob) {
        let pinnedWorkspace = job.authorizedWorkspacePath.flatMap(Self.realDirectoryIdentity)
        guard let validPID = OhmWatchedJob.validatedPID(Int(job.pid)) else {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            onEvent(
                .completed(
                    job: job, exitCode: nil, logTail: log.tail,
                    note: log.rejectionNote ?? Self.alreadyExitedNote))
            return
        }
        let deadline = job.timeoutSeconds.flatMap { $0.isFinite ? job.startedAt.addingTimeInterval(max(0, $0)) : nil }
        let failureNote: String? = state.withLock { current in
            _ = removeLocked(id: job.id, state: &current)
            guard ensureKqueueLocked(&current) else { return "kqueue unavailable (errno \(errno))" }
            current.entries[job.id] = Entry(job: job, deadline: deadline, pinnedWorkspace: pinnedWorkspace)
            var ids = current.jobIDsByPID[validPID] ?? []
            let needsRegistration = ids.isEmpty
            ids.insert(job.id)
            current.jobIDsByPID[validPID] = ids
            if needsRegistration {
                if let error = registerPIDLocked(validPID, kqueueFD: current.kqueueFD) {
                    current.entries.removeValue(forKey: job.id)
                    current.jobIDsByPID.removeValue(forKey: validPID)
                    reconcileTimerLocked(&current)
                    return error == ESRCH ? Self.alreadyExitedNote : "kevent failed (errno \(error))"
                }
                SubprocessLifecycle.retainProtectedWatchedPID(validPID)
            }
            reconcileTimerLocked(&current)
            return nil
        }
        if let failureNote {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            onEvent(.completed(job: job, exitCode: nil, logTail: log.tail, note: log.rejectionNote ?? failureNote))
        }
    }

    @discardableResult
    public func unwatch(id: UUID) -> Bool {
        state.withLock { current in
            guard removeLocked(id: id, state: &current) else { return false }
            reconcileTimerLocked(&current)
            return true
        }
    }

    @discardableResult
    public func unwatchAll(forThread threadID: UUID) -> Int {
        state.withLock { current in
            let ids = current.entries.values.compactMap { $0.job.threadID == threadID ? $0.job.id : nil }
            guard !ids.isEmpty else { return 0 }
            for id in ids { _ = removeLocked(id: id, state: &current) }
            reconcileTimerLocked(&current)
            return ids.count
        }
    }

    public func pendingJobs(forThread threadID: UUID) -> [OhmWatchedJob] {
        state.withLock { current in
            current.entries.values.map(\.job).filter { $0.threadID == threadID }.sorted {
                $0.startedAt != $1.startedAt ? $0.startedAt < $1.startedAt : $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    public func holdsCompletion(forThread threadID: UUID) -> Bool {
        state.withLock { current in
            current.entries.values.contains { $0.job.threadID == threadID && $0.job.holdsCompletion }
        }
    }

    public func stop() {
        let (timer, readSource, fallbackFD, releasedPIDs) = state.withLock {
            current -> (DispatchSourceTimer?, DispatchSourceRead?, Int32, [pid_t]) in
            let pids = Array(current.jobIDsByPID.keys)
            let result = (
                current.timeoutTimer, current.readSource, current.readSource == nil ? current.kqueueFD : -1, pids
            )
            current.timeoutTimer = nil
            current.armedDeadline = nil
            current.readSource = nil
            current.kqueueFD = -1
            current.entries.removeAll()
            current.jobIDsByPID.removeAll()
            return result
        }
        for pid in releasedPIDs { SubprocessLifecycle.releaseProtectedWatchedPID(pid) }
        timer?.cancel()
        readSource?.cancel()
        if fallbackFD >= 0 { _ = Darwin.close(fallbackFD) }
    }

    // MARK: - Actions - Kernel Events

    private func ensureKqueueLocked(_ current: inout State) -> Bool {
        if current.kqueueFD >= 0, current.readSource != nil { return true }
        let fd = Darwin.kqueue()
        guard fd >= 0 else { return false }
        _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drainKqueueEvents() }
        source.setCancelHandler { _ = Darwin.close(fd) }
        current.kqueueFD = fd
        current.readSource = source
        source.resume()
        return true
    }

    private func registerPIDLocked(_ pid: pid_t, kqueueFD: Int32) -> Int32? {
        var change = kevent(
            ident: UInt(pid),
            filter: Int16(EVFILT_PROC),
            flags: UInt16(EV_ADD | EV_ONESHOT),
            fflags: UInt32(NOTE_EXIT) | UInt32(NOTE_EXITSTATUS),
            data: 0,
            udata: nil
        )
        while true {
            if kevent(kqueueFD, &change, 1, nil, 0, nil) == 0 { return nil }
            if errno == EINTR { continue }
            return errno
        }
    }

    private func unregisterPIDLocked(_ pid: pid_t, kqueueFD: Int32) {
        guard kqueueFD >= 0 else { return }
        var change = kevent(
            ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
        _ = kevent(kqueueFD, &change, 1, nil, 0, nil)
    }

    private func removeLocked(id: UUID, state current: inout State) -> Bool {
        guard let entry = current.entries.removeValue(forKey: id) else { return false }
        if var ids = current.jobIDsByPID[entry.job.pid] {
            ids.remove(id)
            if ids.isEmpty {
                current.jobIDsByPID.removeValue(forKey: entry.job.pid)
                unregisterPIDLocked(entry.job.pid, kqueueFD: current.kqueueFD)
                SubprocessLifecycle.releaseProtectedWatchedPID(entry.job.pid)
            } else {
                current.jobIDsByPID[entry.job.pid] = ids
            }
        }
        return true
    }

    private func drainKqueueEvents() {
        var events = Array(repeating: kevent(), count: Self.maxBatchEvents)
        var zeroTimeout = timespec(tv_sec: 0, tv_nsec: 0)
        var delivered: [(OhmWatchedJob, DirectoryIdentity?, Int32?, String?)] = []

        while true {
            let kqueueFD = state.withLock { $0.kqueueFD }
            guard kqueueFD >= 0 else { break }
            let count = events.withUnsafeMutableBufferPointer {
                kevent(kqueueFD, nil, 0, $0.baseAddress, Int32($0.count), &zeroTimeout)
            }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            state.withLock { current in
                for index in 0..<Int(count) {
                    let event = events[index]
                    let exitedPID = pid_t(event.ident)
                    guard let ids = current.jobIDsByPID.removeValue(forKey: exitedPID) else { continue }
                    SubprocessLifecycle.releaseProtectedWatchedPID(exitedPID)
                    let (exitCode, note) = Self.decodeExit(event)
                    for id in ids {
                        if let entry = current.entries.removeValue(forKey: id) {
                            delivered.append((entry.job, entry.pinnedWorkspace, exitCode, note))
                        }
                    }
                }
                reconcileTimerLocked(&current)
            }
        }
        for (job, pinnedWorkspace, exitCode, note) in delivered {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            let finalNote =
                log.rejectionNote.map { rejection in note.map { "\($0); \(rejection)" } ?? rejection } ?? note
            onEvent(.completed(job: job, exitCode: exitCode, logTail: log.tail, note: finalNote))
        }
    }

    private static func decodeExit(_ event: kevent) -> (exitCode: Int32?, note: String?) {
        if (event.flags & UInt16(EV_ERROR)) != 0 {
            let err = Int32(event.data)
            return (nil, err == ESRCH ? alreadyExitedNote : "kevent error (errno \(err))")
        }
        guard (event.fflags & UInt32(NOTE_EXITSTATUS)) != 0 else { return (nil, nil) }
        let status = Int32(truncatingIfNeeded: event.data)
        let termSignal = status & 0x7F
        if termSignal == 0 { return ((status >> 8) & 0xFF, nil) }
        return termSignal != 0x7F ? (nil, "terminated by signal \(termSignal)") : (nil, nil)
    }

    // MARK: - Actions - Timeout & Log Tail

    private func reconcileTimerLocked(_ current: inout State) {
        guard let earliest = current.entries.values.compactMap(\.deadline).min() else {
            current.timeoutTimer?.cancel()
            current.timeoutTimer = nil
            current.armedDeadline = nil
            return
        }
        if current.timeoutTimer != nil, current.armedDeadline == earliest { return }
        current.timeoutTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + max(0, earliest.timeIntervalSince(now())), repeating: .never, leeway: .milliseconds(25))
        timer.setEventHandler { [weak self] in self?.handleTimeoutFired() }
        current.timeoutTimer = timer
        current.armedDeadline = earliest
        timer.resume()
    }

    private func handleTimeoutFired() {
        let reference = now()
        let timedOutJobs: [(OhmWatchedJob, DirectoryIdentity?)] = state.withLock { current in
            let expired = current.entries.values.compactMap { entry -> (OhmWatchedJob, DirectoryIdentity?)? in
                guard let deadline = entry.deadline, deadline <= reference else { return nil }
                return (entry.job, entry.pinnedWorkspace)
            }
            for (job, _) in expired { _ = removeLocked(id: job.id, state: &current) }
            current.timeoutTimer?.cancel()
            current.timeoutTimer = nil
            current.armedDeadline = nil
            reconcileTimerLocked(&current)
            return expired
        }
        for (job, pinnedWorkspace) in timedOutJobs {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            onEvent(.timedOut(job: job, logTail: log.tail))
        }
    }

    private static func canonicalPath(_ path: String) -> String {
        if let resolved = Darwin.realpath(path, nil) {
            defer { Darwin.free(resolved) }
            return String(cString: resolved)
        }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func resolvedPath(forFD fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard Darwin.fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func isCanonicalPathInside(_ canonicalLog: String, root canonicalRoot: String) -> Bool {
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        return canonicalLog.hasPrefix(prefix)
    }

    private static func stripPrefix(_ path: String, prefix: String) -> Substring? {
        let normalized = prefix.hasSuffix("/") ? prefix : prefix + "/"
        guard path.hasPrefix(normalized) else { return nil }
        return path.dropFirst(normalized.count)
    }

    private static func relativeComponents(
        of rawPath: String,
        within workspacePath: String,
        canonicalRoot: String
    ) -> [String]? {
        let relative: Substring
        if !rawPath.hasPrefix("/") {
            relative = rawPath[...]
        } else if let stripped = stripPrefix(rawPath, prefix: workspacePath) {
            relative = stripped
        } else if let stripped = stripPrefix(rawPath, prefix: canonicalRoot) {
            relative = stripped
        } else if rawPath.hasPrefix("/tmp/"),
            let stripped = stripPrefix("/private" + rawPath, prefix: canonicalRoot)
        {
            relative = stripped
        } else if rawPath.hasPrefix("/var/"),
            let stripped = stripPrefix("/private" + rawPath, prefix: canonicalRoot)
        {
            relative = stripped
        } else {
            return nil
        }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty else { return nil }
        var result: [String] = []
        result.reserveCapacity(parts.count)
        for part in parts {
            if part == "." { continue }
            if part == ".." { return nil }
            result.append(String(part))
        }
        return result.isEmpty ? nil : result
    }

    private static func isCanonicalPathAuthorized(_ canonicalLog: String, workspacePath: String?) -> Bool {
        if let workspacePath, !workspacePath.isEmpty {
            return isCanonicalPathInside(canonicalLog, root: canonicalPath(workspacePath))
        }
        for tmpRoot in ["/private/tmp/", "/tmp/"] where canonicalLog.hasPrefix(tmpRoot) {
            let remainder = canonicalLog.dropFirst(tmpRoot.count)
            guard let slash = remainder.firstIndex(of: "/") else { continue }
            let dirName = remainder[..<slash]
            if dirName.hasPrefix("ohm-"), slash < remainder.endIndex {
                return true
            }
        }
        return false
    }

    private static func realDirectoryIdentity(_ path: String) -> DirectoryIdentity? {
        guard !path.isEmpty, !path.contains("\0") else { return nil }
        var info = stat()
        guard Darwin.lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return DirectoryIdentity(dev: info.st_dev, ino: info.st_ino)
    }

    private static func readAuthorizedLogTail(
        for job: OhmWatchedJob,
        pinnedWorkspace: DirectoryIdentity?
    ) -> (tail: String?, rejectionNote: String?) {
        guard let rawPath = job.logFilePath, !rawPath.isEmpty else { return (nil, nil) }
        guard !rawPath.contains("\0") else { return (nil, Self.outsideWorkspaceNote) }
        if let workspacePath = job.authorizedWorkspacePath, !workspacePath.isEmpty {
            return readWorkspaceLogTail(
                rawPath: rawPath, workspacePath: workspacePath, pinnedWorkspace: pinnedWorkspace)
        }
        let fd = Darwin.open(rawPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            let rejected =
                errno == ELOOP
                || !isCanonicalPathAuthorized(canonicalPath(rawPath), workspacePath: nil)
            return (nil, rejected ? Self.outsideWorkspaceNote : nil)
        }
        defer { _ = Darwin.close(fd) }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
            let fdPath = resolvedPath(forFD: fd),
            isCanonicalPathAuthorized(fdPath, workspacePath: nil)
        else { return (nil, Self.outsideWorkspaceNote) }
        return (readLogTail(from: fd, fileSize: Int64(info.st_size)), nil)
    }

    private static func readWorkspaceLogTail(
        rawPath: String,
        workspacePath: String,
        pinnedWorkspace: DirectoryIdentity?
    ) -> (tail: String?, rejectionNote: String?) {
        guard let pinnedWorkspace else { return (nil, Self.workspaceRootChangedNote) }
        let rootFD = Darwin.open(workspacePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return (nil, Self.workspaceRootChangedNote) }
        defer { _ = Darwin.close(rootFD) }
        var rootInfo = stat()
        guard Darwin.fstat(rootFD, &rootInfo) == 0,
            (rootInfo.st_mode & S_IFMT) == S_IFDIR,
            DirectoryIdentity(dev: rootInfo.st_dev, ino: rootInfo.st_ino) == pinnedWorkspace,
            let canonicalRoot = resolvedPath(forFD: rootFD)
        else { return (nil, Self.workspaceRootChangedNote) }
        guard let components = relativeComponents(of: rawPath, within: workspacePath, canonicalRoot: canonicalRoot)
        else { return (nil, Self.outsideWorkspaceNote) }

        var dirFD = rootFD
        var ownsDirFD = false
        for component in components.dropLast() {
            let nextFD = Darwin.openat(dirFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if ownsDirFD { _ = Darwin.close(dirFD) }
            ownsDirFD = false
            guard nextFD >= 0 else {
                let rejected = errno == ELOOP || errno == ENOTDIR
                return (nil, rejected ? Self.outsideWorkspaceNote : nil)
            }
            dirFD = nextFD
            ownsDirFD = true
        }
        let logFD = Darwin.openat(
            dirFD, components[components.count - 1], O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if ownsDirFD { _ = Darwin.close(dirFD) }
        guard logFD >= 0 else {
            return (nil, errno == ELOOP ? Self.outsideWorkspaceNote : nil)
        }
        defer { _ = Darwin.close(logFD) }

        var logInfo = stat()
        var rootInfoAfter = stat()
        guard Darwin.fstat(logFD, &logInfo) == 0,
            (logInfo.st_mode & S_IFMT) == S_IFREG,
            Darwin.fstat(rootFD, &rootInfoAfter) == 0,
            (rootInfoAfter.st_mode & S_IFMT) == S_IFDIR,
            DirectoryIdentity(dev: rootInfoAfter.st_dev, ino: rootInfoAfter.st_ino) == pinnedWorkspace,
            let fdPath = resolvedPath(forFD: logFD),
            let rootPathAfter = resolvedPath(forFD: rootFD),
            isCanonicalPathInside(fdPath, root: rootPathAfter)
        else { return (nil, Self.outsideWorkspaceNote) }
        return (readLogTail(from: logFD, fileSize: Int64(logInfo.st_size)), nil)
    }

    private static func readLogTail(from fd: Int32, fileSize size: Int64) -> String? {
        guard size > 0 else { return nil }
        let offset = max(0, size - Int64(logReadWindowBytes))
        if offset > 0, Darwin.lseek(fd, off_t(offset), SEEK_SET) < 0 { return nil }
        let toRead = Int(size - offset)
        var buffer = [UInt8](repeating: 0, count: toRead)
        var total = 0
        while total < toRead {
            let count = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base.advanced(by: total), toRead - total)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            total += count
        }
        guard total > 0 else { return nil }
        var slice = buffer[..<total]
        if offset > 0 {
            var skipped = 0
            while skipped < 3, let first = slice.first, (first & 0xC0) == 0x80 {
                slice = slice.dropFirst()
                skipped += 1
            }
        }
        let decoded = String(decoding: slice, as: UTF8.self)
        guard !decoded.isEmpty else { return nil }
        let scrubbed = SecretRedactor.redact(decoded)
        let tail = HarnessEvent.truncateTail(scrubbed, maxChars: maxLogTailChars)
        return "<untrusted-job-output>\n\(tail)\n</untrusted-job-output>"
    }
}
