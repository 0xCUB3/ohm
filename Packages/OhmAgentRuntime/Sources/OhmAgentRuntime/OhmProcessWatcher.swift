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
    /// When the kernel says `pid` started, which tells the process apart from a later one given the same number.
    public private(set) var processStartTimeSec: Int64?
    public private(set) var processStartTimeUsec: Int32?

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

    /// The job with the start time of the process that has its PID now.
    fileprivate func identified() -> OhmWatchedJob {
        let start = Self.startTime(of: pid)
        var copy = self
        copy.processStartTimeSec = start?.sec
        copy.processStartTimeUsec = start?.usec
        return copy
    }

    /// Whether the process that was watched still runs, rather than another one that got its PID.
    fileprivate var isSameProcessAlive: Bool {
        guard let processStartTimeSec, let processStartTimeUsec, let now = Self.startTime(of: pid) else { return false }
        return now.sec == processStartTimeSec && now.usec == processStartTimeUsec
    }

    private static func startTime(of pid: pid_t) -> (sec: Int64, usec: Int32)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB),
            let sec = Int64(exactly: info.pbi_start_tvsec), let usec = Int32(exactly: info.pbi_start_tvusec)
        else { return nil }
        return (sec, usec)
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
/// ownership. Arms one coalesced `DispatchSourceTimer` only while timed watches exist. With a
/// `storeURL`, watches are kept in an atomic `0600` file, so a job goes on being watched after a restart.
public final class OhmProcessWatcher: Sendable {
    // MARK: - Types

    private struct DirectoryIdentity: Sendable, Equatable, Codable {
        let dev: dev_t
        let ino: ino_t
    }

    /// A watched job and the workspace folder it was authorized for, as they are saved.
    private struct Entry: Codable {
        var job: OhmWatchedJob
        let pinnedWorkspace: DirectoryIdentity?

        var deadline: Date? {
            job.timeoutSeconds.flatMap { $0.isFinite ? job.startedAt.addingTimeInterval(max(0, $0)) : nil }
        }
    }

    private struct State {
        var loaded = false
        var kqueueFD: Int32 = -1
        var readSource: DispatchSourceRead?
        var timeoutTimer: DispatchSourceTimer?
        var armedDeadline: Date?
        var entries: [UUID: Entry] = [:]
        var jobIDsByPID: [pid_t: Set<UUID>] = [:]
        var onChange: (@Sendable () -> Void)?
    }

    // MARK: - Static Variables

    public static let defaultStoreURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ohm/Ask/process-watches.json")
    public static let maxLogTailChars = 2_000
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // One job with an endless timeout must not keep the others from being saved.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }()
    private static let logReadWindowBytes = 16_384
    private static let maxBatchEvents = 32
    private static let alreadyExitedNote = "already exited"
    private static let finishedWhileClosedNote = "finished while Ohm was closed"
    private static let outsideWorkspaceNote = "log path outside workspace"
    private static let workspaceRootChangedNote = "workspace root changed"

    // MARK: - Variables

    public let storeURL: URL?
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "app.ohm.agent.process-watcher", qos: .utility)
    private let state = Mutex<State>(State())
    private let onEvent: @Sendable (OhmWatchedJobEvent) -> Void

    public var hasArmedTimer: Bool { state.withLock { $0.timeoutTimer != nil } }
    public var activeJobCount: Int { state.withLock { $0.entries.count } }

    // MARK: - Initializers

    public init(
        storeURL: URL? = nil,
        now: @escaping @Sendable () -> Date = Date.init,
        onEvent: @escaping @Sendable (OhmWatchedJobEvent) -> Void
    ) {
        self.storeURL = storeURL
        self.now = now
        self.onEvent = onEvent
    }

    deinit { stop() }

    // MARK: - Actions - Watching

    /// Installs what to call after the watched set changes. It runs on whichever thread changed it.
    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onChange = handler }
    }

    private func notifyChange() {
        let handler = state.withLock { $0.onChange }
        handler?()
    }

    /// Takes up the jobs saved before a restart and returns them all. One whose process still runs is watched again;
    /// one that ended, ran out of time or lost its PID to another process emits its event once and is forgotten.
    @discardableResult
    public func loadIfNeeded() -> [OhmWatchedJob] {
        var ended: [(entry: Entry, timedOut: Bool)] = []
        let saved: [Entry] = state.withLock { current in
            guard !current.loaded else { return [] }
            current.loaded = true
            let saved = readStore()
            let reference = now()
            for entry in saved where current.entries[entry.job.id] == nil {
                if let deadline = entry.deadline, deadline <= reference {
                    ended.append((entry, true))
                } else if attachLocked(entry, state: &current) == nil {
                    // Asked after the kernel holds the PID, so it can't change hands in between.
                    if !entry.job.isSameProcessAlive {
                        _ = removeLocked(id: entry.job.id, state: &current)
                        ended.append((entry, false))
                    }
                } else {
                    ended.append((entry, false))
                }
            }
            reconcileTimerLocked(&current)
            if !ended.isEmpty { persistLocked(current) }
            return saved
        }
        for (entry, timedOut) in ended {
            let log = Self.readAuthorizedLogTail(for: entry.job, pinnedWorkspace: entry.pinnedWorkspace)
            let note = [Self.finishedWhileClosedNote, log.rejectionNote].compactMap(\.self).joined(separator: "; ")
            onEvent(
                timedOut
                    ? .timedOut(job: entry.job, logTail: log.tail)
                    : .completed(job: entry.job, exitCode: nil, logTail: log.tail, note: note))
        }
        if !saved.isEmpty { notifyChange() }
        return saved.map(\.job)
    }

    /// Begins watching `job`; immediately emits `.completed` if its PID is invalid or already exited.
    public func watch(_ job: OhmWatchedJob) {
        let pinnedWorkspace = job.authorizedWorkspacePath.flatMap(Self.realDirectoryIdentity)
        guard OhmWatchedJob.validatedPID(Int(job.pid)) != nil else {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            onEvent(
                .completed(
                    job: job, exitCode: nil, logTail: log.tail,
                    note: log.rejectionNote ?? Self.alreadyExitedNote))
            return
        }
        loadIfNeeded()
        let failureNote: String? = state.withLock { current in
            let replaced = removeLocked(id: job.id, state: &current)
            var entry = Entry(job: job, pinnedWorkspace: pinnedWorkspace)
            if let error = attachLocked(entry, state: &current) {
                reconcileTimerLocked(&current)
                if replaced { persistLocked(current) }
                return error == ESRCH ? Self.alreadyExitedNote : "kevent failed (errno \(error))"
            }
            entry.job = job.identified()
            current.entries[job.id] = entry
            reconcileTimerLocked(&current)
            persistLocked(current)
            return nil
        }
        if let failureNote {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            onEvent(.completed(job: job, exitCode: nil, logTail: log.tail, note: log.rejectionNote ?? failureNote))
        }
        notifyChange()
    }

    @discardableResult
    public func unwatch(id: UUID) -> Bool {
        let removed = state.withLock { current in
            guard removeLocked(id: id, state: &current) else { return false }
            reconcileTimerLocked(&current)
            persistLocked(current)
            return true
        }
        if removed { notifyChange() }
        return removed
    }

    @discardableResult
    public func unwatchAll(forThread threadID: UUID) -> Int {
        let count = state.withLock { current in
            let ids = current.entries.values.compactMap { $0.job.threadID == threadID ? $0.job.id : nil }
            guard !ids.isEmpty else { return 0 }
            for id in ids { _ = removeLocked(id: id, state: &current) }
            reconcileTimerLocked(&current)
            persistLocked(current)
            return ids.count
        }
        if count > 0 { notifyChange() }
        return count
    }

    public func pendingJobs(forThread threadID: UUID? = nil) -> [OhmWatchedJob] {
        state.withLock { current in
            current.entries.values.map(\.job).filter { threadID == nil || $0.threadID == threadID }.sorted {
                $0.startedAt != $1.startedAt ? $0.startedAt < $1.startedAt : $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    public func holdsCompletion(forThread threadID: UUID) -> Bool {
        state.withLock { current in
            current.entries.values.contains { $0.job.threadID == threadID && $0.job.holdsCompletion }
        }
    }

    /// Lets go of every process without forgetting the jobs, which stay saved for the next launch.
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
            current.loaded = false
            return result
        }
        for pid in releasedPIDs { SubprocessLifecycle.releaseProtectedWatchedPID(pid) }
        timer?.cancel()
        readSource?.cancel()
        if fallbackFD >= 0 { _ = Darwin.close(fallbackFD) }
    }

    // MARK: - Actions - Persistence

    private func readStore() -> [Entry] {
        guard let storeURL, let data = try? Data(contentsOf: storeURL) else { return [] }
        guard let entries = try? Self.decoder.decode([Entry].self, from: data) else {
            try? FileManager.default.removeItem(at: storeURL)
            return []
        }
        return entries.filter { OhmWatchedJob.validatedPID(Int($0.job.pid)) != nil }
    }

    /// Saves the watched jobs, or removes the file once none is left. A stopped watcher leaves it alone.
    private func persistLocked(_ current: State) {
        guard let storeURL, current.loaded else { return }
        guard !current.entries.isEmpty else {
            try? FileManager.default.removeItem(at: storeURL)
            return
        }
        let folder = storeURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = Darwin.chmod(folder.path, 0o700)
        }
        let sorted = current.entries.values.sorted { $0.job.id.uuidString < $1.job.id.uuidString }
        guard let data = try? Self.encoder.encode(sorted) else { return }
        try? PrivateFile.replace(storeURL, with: data)
    }

    // MARK: - Actions - Kernel Events

    /// Watches the process of `entry`, or answers the `errno` that says why it can't.
    private func attachLocked(_ entry: Entry, state current: inout State) -> Int32? {
        guard ensureKqueueLocked(&current) else { return errno }
        let pid = entry.job.pid
        if current.jobIDsByPID[pid] == nil {
            if let error = registerPIDLocked(pid, kqueueFD: current.kqueueFD) { return error }
            SubprocessLifecycle.retainProtectedWatchedPID(pid)
        }
        current.entries[entry.job.id] = entry
        current.jobIDsByPID[pid, default: []].insert(entry.job.id)
        return nil
    }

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
                persistLocked(current)
            }
        }
        for (job, pinnedWorkspace, exitCode, note) in delivered {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            let finalNote =
                log.rejectionNote.map { rejection in note.map { "\($0); \(rejection)" } ?? rejection } ?? note
            onEvent(.completed(job: job, exitCode: exitCode, logTail: log.tail, note: finalNote))
        }
        // After the event, so the chat is already woken when it no longer waits.
        if !delivered.isEmpty { notifyChange() }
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
            persistLocked(current)
            return expired
        }
        for (job, pinnedWorkspace) in timedOutJobs {
            let log = Self.readAuthorizedLogTail(for: job, pinnedWorkspace: pinnedWorkspace)
            onEvent(.timedOut(job: job, logTail: log.tail))
        }
        if !timedOutJobs.isEmpty { notifyChange() }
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
