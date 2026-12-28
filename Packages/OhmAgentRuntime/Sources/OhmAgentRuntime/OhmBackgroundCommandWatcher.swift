import Darwin
import Dispatch
import Foundation
import Synchronization

// MARK: - Types

/// Persisted metadata for a detached shell command watched outside any agent turn.
public struct OhmWatchedCommand: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    public let threadID: UUID
    public let title: String
    public let command: String
    public let workingDirectory: String
    public let startedAt: Date
    public let timeoutSeconds: TimeInterval
    public var pid: pid_t?
    public var logPath: String?
    public var scratchPath: String?

    public init(
        id: UUID = UUID(),
        threadID: UUID,
        title: String,
        command: String,
        workingDirectory: String,
        startedAt: Date = Date(),
        timeoutSeconds: TimeInterval = OhmBackgroundCommandWatcher.defaultTimeoutSeconds,
        pid: pid_t? = nil,
        logPath: String? = nil,
        scratchPath: String? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.title = title
        self.command = command
        self.workingDirectory = workingDirectory
        self.startedAt = startedAt
        self.timeoutSeconds = timeoutSeconds
        self.pid = pid
        self.logPath = logPath
        self.scratchPath = scratchPath
    }
}

/// Live snapshot returned to the UI and `watch_background(action: "list")`.
public struct OhmWatchedCommandSnapshot: Sendable, Identifiable, Equatable {
    public let watch: OhmWatchedCommand
    public let output: String

    public var id: UUID { watch.id }
    public var threadID: UUID { watch.threadID }
    public var title: String { watch.title }
    public var command: String { watch.command }
    public var workingDirectory: String { watch.workingDirectory }
    public var startedAt: Date { watch.startedAt }
}

/// Outcome of a watched background command delivered once to its owning thread.
public struct OhmWatchedCommandEvent: Sendable, Equatable {
    public let watch: OhmWatchedCommand
    public let outcome: String
    public let exitCode: Int32?
    public let outputTail: String
    public let summary: String
    public let prompt: String
}

/// Everything needed to spawn a sandboxed or direct detached command without holding an actor lock.
public struct OhmBackgroundCommandSpec: Sendable {
    public let executable: String
    public let arguments: [String]
    public let workingDirectory: URL
    public let environment: [String: String]
    public let timeoutSeconds: TimeInterval
    public let scratchDirectory: URL?

    public init(
        executable: String,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval,
        scratchDirectory: URL? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.timeoutSeconds = timeoutSeconds
        self.scratchDirectory = scratchDirectory
    }
}

/// Runs detached commands outside agent turns, streams capped live output, and wakes the owning chat immediately
/// on process exit via kqueue (`DispatchSource.makeProcessSource`) without polling.
public final class OhmBackgroundCommandWatcher: Sendable {
    // MARK: - Types

    private struct RollingTail: Sendable {
        let cap: Int
        private(set) var bytes: [UInt8] = []
        private(set) var truncated = false

        mutating func append(_ chunk: ArraySlice<UInt8>) {
            guard cap > 0, !chunk.isEmpty else { return }
            if chunk.count >= cap {
                bytes = Array(chunk.suffix(cap))
                truncated = true
                return
            }
            let overflow = bytes.count + chunk.count - cap
            if overflow > 0 {
                bytes.removeFirst(overflow)
                truncated = true
            }
            bytes.append(contentsOf: chunk)
        }

        var text: String {
            var start = bytes.startIndex
            // Avoid leading UTF-8 continuation bytes after trimming from the front.
            while start < bytes.endIndex && (bytes[start] & 0xC0) == 0x80 { start += 1 }
            return String(decoding: bytes[start...], as: UTF8.self)
        }
    }

    private enum Settlement {
        case exited(Int32)
        case timedOut
        case stopped
        case interrupted
    }

    private final class LiveEntry: @unchecked Sendable {
        let watch: OhmWatchedCommand
        let pid: pid_t
        var logFD: Int32
        let stdoutFD: Int32
        let stderrFD: Int32
        var exitSource: (any DispatchSourceProcess)?
        var stdoutSource: (any DispatchSourceRead)?
        var stderrSource: (any DispatchSourceRead)?
        var timeoutItem: DispatchWorkItem?
        var tail = RollingTail(cap: OhmBackgroundCommandWatcher.maxOutputBytes)
        var stdoutClosed = false
        var stderrClosed = false
        var lastChangeNotification: ContinuousClock.Instant = .now
        var settled = false
        var finishedWaiters: [() -> Void] = []
        var drained = false

        init(watch: OhmWatchedCommand, pid: pid_t, logFD: Int32, stdoutFD: Int32, stderrFD: Int32) {
            self.watch = watch
            self.pid = pid
            self.logFD = logFD
            self.stdoutFD = stdoutFD
            self.stderrFD = stderrFD
        }
    }

    private struct State {
        var loaded = false
        var watches: [UUID: OhmWatchedCommand] = [:]
        var live: [UUID: LiveEntry] = [:]
        var onChange: (@Sendable () -> Void)?
    }

    // MARK: - Static Variables

    public static let defaultStoreURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ohm/Ask/watched-commands.json")
    public static let maxOutputBytes = 8 * 1024
    public static let defaultTimeoutSeconds: TimeInterval = 3_600
    public static let maxTimeoutSeconds: TimeInterval = 86_400
    private static let outputNotifyInterval: Duration = .milliseconds(250)
    private static let pipeDrainGraceSeconds: TimeInterval = 0.25

    // MARK: - Variables

    public let storeURL: URL
    private let logDirectory: URL
    private let onEvent: @Sendable (OhmWatchedCommandEvent) -> Void
    private let queue = DispatchQueue(label: "app.ohm.agent.command-watcher", qos: .utility)
    private let state = Mutex(State())

    // MARK: - Initializers

    public init(
        storeURL: URL = OhmBackgroundCommandWatcher.defaultStoreURL,
        onEvent: @escaping @Sendable (OhmWatchedCommandEvent) -> Void
    ) {
        self.storeURL = storeURL
        self.logDirectory = storeURL.deletingLastPathComponent()
            .appendingPathComponent("watched-commands-logs", isDirectory: true)
        self.onEvent = onEvent
    }

    // MARK: - Actions - Lifecycle

    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onChange = handler }
    }

    /// Settles any command persisted by a previous Ohm process so restarting never leaves a chat waiting forever.
    public func loadIfNeeded() {
        let interrupted: [OhmWatchedCommand] = state.withLock { s in
            guard !s.loaded else { return [] }
            s.loaded = true
            guard let data = try? Data(contentsOf: storeURL),
                let decoded = try? JSONDecoder.iso8601.decode([OhmWatchedCommand].self, from: data),
                !decoded.isEmpty
            else { return [] }
            // Keep nothing pending from a prior process; report every leftover once as interrupted.
            persistUnlocked([])
            return decoded
        }
        guard !interrupted.isEmpty else { return }
        var changeHandler: (@Sendable () -> Void)?
        changeHandler = state.withLock(\.onChange)
        changeHandler?()
        for watch in interrupted {
            let tail = Self.readAndRemoveLog(at: watch.logPath)
            if let scratch = watch.scratchPath {
                SubprocessLifecycle.removePrivateTempDir(URL(fileURLWithPath: scratch, isDirectory: true))
            }
            onEvent(Self.makeEvent(watch: watch, settlement: .interrupted, outputTail: tail))
        }
    }

    /// Spawns `command` detached from the active turn and wakes its thread immediately when it exits.
    @discardableResult
    public func start(
        threadID: UUID,
        title: String,
        command: String,
        spec: OhmBackgroundCommandSpec
    ) throws -> OhmWatchedCommand {
        loadIfNeeded()
        let cleanTitle = SubprocessLifecycle.sanitizedNonEmpty(title) ?? HarnessToolKind.readableCommandTitle(command)
        let timeout = min(max(spec.timeoutSeconds, 1), Self.maxTimeoutSeconds)
        let watchID = UUID()
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        chmod(logDirectory.path, 0o700)
        let logURL = logDirectory.appendingPathComponent("\(watchID.uuidString.lowercased()).log")
        let logFD = open(logURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)

        let spawned = SubprocessLifecycle.spawnChild(
            arguments: [spec.executable] + spec.arguments,
            environment: spec.environment,
            workingDirectory: spec.workingDirectory,
            pipeStdin: false,
            separateStderr: true)
        guard case .success(let child) = spawned, let stderrFD = child.stderr else {
            if logFD >= 0 { close(logFD) }
            try? FileManager.default.removeItem(at: logURL)
            if let scratch = spec.scratchDirectory { SubprocessLifecycle.removePrivateTempDir(scratch) }
            let reason = if case .failure(let err) = spawned { err.reason } else { "spawn failed" }
            throw WorkspaceError.io("Could not start background command: \(reason)")
        }

        let watch = OhmWatchedCommand(
            id: watchID,
            threadID: threadID,
            title: cleanTitle,
            command: command,
            workingDirectory: spec.workingDirectory.path,
            startedAt: Date(),
            timeoutSeconds: timeout,
            pid: child.pid,
            logPath: logFD >= 0 ? logURL.path : nil,
            scratchPath: spec.scratchDirectory?.path)
        let entry = LiveEntry(watch: watch, pid: child.pid, logFD: logFD, stdoutFD: child.stdout, stderrFD: stderrFD)
        _ = SubprocessLifecycle.setNonBlocking(fd: child.stdout)
        _ = SubprocessLifecycle.setNonBlocking(fd: stderrFD)

        let onChange = state.withLock { s -> (@Sendable () -> Void)? in
            s.watches[watch.id] = watch
            s.live[watch.id] = entry
            persistUnlocked(Array(s.watches.values))
            return s.onChange
        }

        attachSources(to: entry)
        onChange?()
        return watch
    }

    public func snapshots(forThread threadID: UUID? = nil) -> [OhmWatchedCommandSnapshot] {
        loadIfNeeded()
        return state.withLock { s in
            s.watches.values
                .filter { threadID == nil || $0.threadID == threadID }
                .sorted { $0.startedAt < $1.startedAt }
                .map { watch in
                    OhmWatchedCommandSnapshot(watch: watch, output: s.live[watch.id]?.tail.text ?? "")
                }
        }
    }

    public func watches(forThread threadID: UUID? = nil) -> [OhmWatchedCommand] {
        snapshots(forThread: threadID).map(\.watch)
    }

    /// Stops one watched command and terminates its entire process group. Never wakes the chat.
    @discardableResult
    public func stop(id: UUID) -> Bool {
        guard let entry = state.withLock({ $0.live[id] }) else { return false }
        settle(entry, as: .stopped)
        return true
    }

    /// Stops every watched command owned by `threadID`. Never wakes the chat.
    public func stopAll(forThread threadID: UUID) {
        let entries = state.withLock { s in
            s.live.values.filter { $0.watch.threadID == threadID }
        }
        for entry in entries { settle(entry, as: .stopped) }
    }

    /// Stops all live watchers during shutdown without sending wake notifications.
    public func stopAll() {
        let entries = state.withLock { Array($0.live.values) }
        for entry in entries { settle(entry, as: .stopped) }
    }

    // MARK: - Actions - Process Monitoring

    private func attachSources(to entry: LiveEntry) {
        let stdoutSource = makeReadSource(fd: entry.stdoutFD, entry: entry, isStdout: true)
        let stderrSource = makeReadSource(fd: entry.stderrFD, entry: entry, isStdout: false)
        let exitSource = DispatchSource.makeProcessSource(identifier: entry.pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self, weak entry] in
            guard let self, let entry else { return }
            self.handleExit(entry)
        }
        let timeoutItem = DispatchWorkItem { [weak self, weak entry] in
            guard let self, let entry else { return }
            self.settle(entry, as: .timedOut)
        }

        let alreadySettled = state.withLock { _ -> Bool in
            guard !entry.settled else { return true }
            entry.stdoutSource = stdoutSource
            entry.stderrSource = stderrSource
            entry.exitSource = exitSource
            entry.timeoutItem = timeoutItem
            return false
        }
        guard !alreadySettled else {
            stdoutSource.cancel()
            stderrSource.cancel()
            exitSource.cancel()
            return
        }

        stdoutSource.resume()
        stderrSource.resume()
        exitSource.resume()
        queue.asyncAfter(deadline: .now() + entry.watch.timeoutSeconds, execute: timeoutItem)

        // Guard against a fast command exiting before the exit source was registered.
        queue.async { [weak self, weak entry] in
            guard let self, let entry else { return }
            var status: Int32 = 0
            let waited = waitpid(entry.pid, &status, WNOHANG)
            if waited == entry.pid {
                SubprocessLifecycle.unregisterTrackedPID(entry.pid)
                self.settle(entry, as: .exited(Self.decodeExitCode(status)))
            } else if waited < 0 && errno == ECHILD {
                SubprocessLifecycle.unregisterTrackedPID(entry.pid)
                self.settle(entry, as: .exited(0))
            }
        }
    }

    private func makeReadSource(fd: Int32, entry: LiveEntry, isStdout: Bool) -> any DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self, weak entry] in
            guard let self, let entry else { return }
            self.drainFD(fd, entry: entry, isStdout: isStdout, source: source)
        }
        source.setCancelHandler {
            close(fd)
        }
        return source
    }

    private func drainFD(_ fd: Int32, entry: LiveEntry, isStdout: Bool, source: (any DispatchSourceRead)?) {
        var buffer = [UInt8](repeating: 0, count: 8 * 1024)
        var didRead = false
        var hitEOF = false
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                didRead = true
                let slice = buffer[0..<count]
                state.withLock { _ in
                    entry.tail.append(slice)
                    if entry.logFD >= 0 {
                        slice.withUnsafeBytes { raw in
                            guard let base = raw.baseAddress else { return }
                            _ = Darwin.write(entry.logFD, base, raw.count)
                        }
                    }
                }
            } else if count == 0 {
                hitEOF = true
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                hitEOF = true
                break
            }
        }
        if didRead {
            let onChange = state.withLock { s -> (@Sendable () -> Void)? in
                guard !entry.settled else { return nil }
                let now = ContinuousClock.now
                guard now - entry.lastChangeNotification >= Self.outputNotifyInterval else { return nil }
                entry.lastChangeNotification = now
                return s.onChange
            }
            onChange?()
        }
        if hitEOF {
            state.withLock { _ in
                if isStdout { entry.stdoutClosed = true } else { entry.stderrClosed = true }
            }
            source?.cancel()
        }
    }

    private func handleExit(_ entry: LiveEntry) {
        var status: Int32 = 0
        let waited = waitpid(entry.pid, &status, 0)
        SubprocessLifecycle.unregisterTrackedPID(entry.pid)
        let exitCode: Int32 = waited == entry.pid ? Self.decodeExitCode(status) : 0
        settle(entry, as: .exited(exitCode))
    }

    private func settle(_ entry: LiveEntry, as settlement: Settlement) {
        let transition = state.withLock {
            s -> (
                exitSource: (any DispatchSourceProcess)?,
                stdoutSource: (any DispatchSourceRead)?,
                stderrSource: (any DispatchSourceRead)?,
                timeoutItem: DispatchWorkItem?,
                onChange: (@Sendable () -> Void)?
            )? in
            guard !entry.settled else { return nil }
            entry.settled = true
            s.watches.removeValue(forKey: entry.watch.id)
            s.live.removeValue(forKey: entry.watch.id)
            persistUnlocked(Array(s.watches.values))
            let sources = (entry.exitSource, entry.stdoutSource, entry.stderrSource, entry.timeoutItem, s.onChange)
            entry.exitSource = nil
            entry.stdoutSource = nil
            entry.stderrSource = nil
            entry.timeoutItem = nil
            return sources
        }
        guard let transition else { return }

        transition.timeoutItem?.cancel()
        transition.exitSource?.cancel()

        switch settlement {
        case .stopped, .timedOut:
            SubprocessLifecycle.terminateProcessGroup(pid: entry.pid)
            SubprocessLifecycle.reap(pid: entry.pid, blocking: false)
        case .exited:
            break
        case .interrupted:
            break
        }

        let stdoutSource = transition.stdoutSource
        let stderrSource = transition.stderrSource
        let onChange = transition.onChange

        // Wait briefly for trailing pipe output so the final line of stdout/stderr arrives before waking.
        let finishCleanup: @Sendable () -> Void = { [self] in
            if case .exited = settlement {
                let deadline = Date().addingTimeInterval(Self.pipeDrainGraceSeconds)
                while Date() < deadline {
                    let bothClosed = state.withLock { _ in entry.stdoutClosed && entry.stderrClosed }
                    if bothClosed { break }
                    usleep(5_000)
                }
            }
            // Final non-blocking drain in case bytes are already queued in the kernel pipe buffer.
            if !state.withLock({ _ in entry.stdoutClosed }) {
                drainFD(entry.stdoutFD, entry: entry, isStdout: true, source: nil)
            }
            if !state.withLock({ _ in entry.stderrClosed }) {
                drainFD(entry.stderrFD, entry: entry, isStdout: false, source: nil)
            }
            stdoutSource?.cancel()
            stderrSource?.cancel()
            let (outputTail, logFD) = state.withLock { _ -> (String, Int32) in
                let fd = entry.logFD
                entry.logFD = -1
                return (entry.tail.text, fd)
            }
            if logFD >= 0 { close(logFD) }
            if let logPath = entry.watch.logPath { try? FileManager.default.removeItem(atPath: logPath) }
            if let scratch = entry.watch.scratchPath {
                SubprocessLifecycle.removePrivateTempDir(URL(fileURLWithPath: scratch, isDirectory: true))
            }
            onChange?()
            if case .stopped = settlement { return }
            onEvent(Self.makeEvent(watch: entry.watch, settlement: settlement, outputTail: outputTail))
        }

        if case .stopped = settlement {
            // Stop must tear down the process group synchronously before returning.
            stdoutSource?.cancel()
            stderrSource?.cancel()
            let logFD = state.withLock { _ -> Int32 in
                let fd = entry.logFD
                entry.logFD = -1
                return fd
            }
            if logFD >= 0 { close(logFD) }
            if let logPath = entry.watch.logPath { try? FileManager.default.removeItem(atPath: logPath) }
            if let scratch = entry.watch.scratchPath {
                SubprocessLifecycle.removePrivateTempDir(URL(fileURLWithPath: scratch, isDirectory: true))
            }
            onChange?()
        } else {
            queue.async(execute: finishCleanup)
        }
    }

    // MARK: - Actions - Persistence & Formatting

    private func persistUnlocked(_ watches: [OhmWatchedCommand]) {
        do {
            if watches.isEmpty {
                try? FileManager.default.removeItem(at: storeURL)
                return
            }
            try FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder.iso8601.encode(watches)
            try data.write(to: storeURL, options: [.atomic])
            chmod(storeURL.path, 0o600)
        } catch {}
    }

    private static func readAndRemoveLog(at path: String?) -> String {
        guard let path else { return "" }
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else { return "" }
        let suffix = data.suffix(maxOutputBytes)
        var start = suffix.startIndex
        while start < suffix.endIndex && (suffix[start] & 0xC0) == 0x80 { start += 1 }
        return String(decoding: suffix[start...], as: UTF8.self)
    }

    private static func decodeExitCode(_ status: Int32) -> Int32 {
        (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    }

    private static func makeEvent(
        watch: OhmWatchedCommand, settlement: Settlement, outputTail: String
    ) -> OhmWatchedCommandEvent {
        let trimmed = outputTail.trimmingCharacters(in: .whitespacesAndNewlines)
        let (outcome, exitCode, headline): (String, Int32?, String) =
            switch settlement {
            case .exited(let code):
                (code == 0 ? "completed" : "failed", code, "\(watch.title) exited (\(code))")
            case .timedOut:
                ("timedOut", nil, "\(watch.title) timed out")
            case .interrupted:
                ("interrupted", nil, "\(watch.title) interrupted when Ohm quit")
            case .stopped:
                ("stopped", nil, "\(watch.title) stopped")
            }
        let body =
            trimmed.isEmpty
            ? headline
            : "\(headline)\nCommand: \(watch.command)\nOutput ends with:\n\(String(trimmed.suffix(2_000)))"
        return OhmWatchedCommandEvent(
            watch: watch, outcome: outcome, exitCode: exitCode, outputTail: trimmed, summary: headline, prompt: body)
    }
}

extension JSONEncoder {
    fileprivate static var iso8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    fileprivate static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
