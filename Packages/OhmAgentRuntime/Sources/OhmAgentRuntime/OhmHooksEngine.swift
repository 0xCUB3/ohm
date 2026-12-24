import Darwin
import Foundation
import OhmCore
import Synchronization

// MARK: - Types

/// Lifecycle hook events matching the Claude Code and T3 Code hook schema.
public enum OhmHookEvent: String, Codable, Sendable, CaseIterable {
    case sessionStart = "SessionStart"
    case userPromptSubmit = "UserPromptSubmit"
    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"
    case stop = "Stop"
    case notification = "Notification"
}

/// Configuration source for a hook; `.claudeSettings` is skipped on `.claudeCode` to avoid double-running.
public enum OhmHookSource: String, Sendable, Equatable {
    case claudeSettings
    case ohmHooks
}

/// Normalized lifecycle hook loaded from `.claude/settings*.json` or `.ohm/hooks.json`.
public struct OhmHookDefinition: Sendable, Equatable {
    public let event: OhmHookEvent
    public let source: OhmHookSource
    public let originPath: String
    public let matcher: String?
    public let command: String
    public let timeoutSeconds: TimeInterval
}

/// Aggregated decision returned after executing matching hooks for an event.
public struct OhmHookDecision: Sendable, Equatable {
    public let allowed: Bool
    public let blockReason: String?
    public let injectedContext: String?
    public let executedCount: Int
    public let failures: [String]
}

/// Result of running a worktree `setupScript` or deferred `stopOnSettle` script.
public struct OhmWorktreeSetupResult: Sendable, Equatable {
    public let succeeded: Bool
    public let exitCode: Int32
    public let output: String
    public let recordedSettleScript: Bool
}

/// Cached view of hooks and worktree scripts resolved for a workspace.
public struct OhmHooksSnapshot: Sendable, Equatable {
    public let hooks: [OhmHookEvent: [OhmHookDefinition]]
    public let setupScript: String?
    public let stopOnSettle: String?
}

/// Durable `0600` JSON store for worktree `stopOnSettle` scripts; exists only while non-empty.
public struct PendingSettleScripts: Sendable {
    private static let ioLock = Mutex<Void>(())
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ohm/pending-settle-scripts.json")
    }

    public let fileURL: URL

    public init(fileURL: URL = PendingSettleScripts.defaultURL) { self.fileURL = fileURL }

    public func load() -> [String: String] { Self.ioLock.withLock { _ in Self.readMap(fileURL) } }

    public func record(worktreePath: String, script: String) throws {
        guard let trimmed = OhmHooksEngine.nonEmptyTrimmed(script) else { return }
        let key = OhmHooksEngine.canonicalPath(worktreePath)
        try Self.ioLock.withLock { _ in
            var map = Self.readMap(fileURL)
            map[key] = trimmed
            try Self.writeMap(map, to: fileURL)
        }
    }

    public func take(worktreePath: String) throws -> String? {
        let key = OhmHooksEngine.canonicalPath(worktreePath)
        return try Self.ioLock.withLock { _ in
            var map = Self.readMap(fileURL)
            guard let script = map.removeValue(forKey: key) else { return nil }
            try Self.writeMap(map, to: fileURL)
            return script
        }
    }

    private static func readMap(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
            let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return decoded
    }

    private static func writeMap(_ map: [String: String], to url: URL) throws {
        let fm = FileManager.default
        if map.isEmpty {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            return
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(map).write(to: url, options: [.atomic])
        chmod(url.path, 0o600)
    }
}

/// Zero-daemon, mtime-cached lifecycle hooks engine covering Claude Code settings and `.ohm/hooks.json`.
public final class OhmHooksEngine: Sendable {
    // MARK: - Types

    private struct FileStamp: Sendable, Equatable {
        let exists: Bool
        let mtime: Date?
        let size: UInt64?
    }

    private struct CacheEntry: Sendable {
        let stamps: [String: FileStamp]
        let snapshot: OhmHooksSnapshot
    }

    private struct RawHooksFile: Decodable {
        struct MatcherGroup: Decodable {
            struct CommandEntry: Decodable {
                let type: String?
                let command: String?
                let timeout: Double?
            }

            let matcher: String?
            let hooks: [CommandEntry]?
        }

        let hooks: [String: [MatcherGroup]]?
        let setupScript: String?
        let stopOnSettle: String?
    }

    private struct CommandResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let timedOut: Bool
        let cancelled: Bool
        let spawnError: String?
    }

    // MARK: - Static Variables

    public static let defaultTimeoutSeconds: TimeInterval = 10
    public static let maxTimeoutSeconds: TimeInterval = 120
    private static let minTimeoutSeconds: TimeInterval = 0.05
    private static let blockExitCode: Int32 = 2
    private static let maxCapturedBytes = 64 * 1024

    // MARK: - Variables

    public let homeDirectory: URL
    public let defaultTimeout: TimeInterval
    public let pendingSettleScripts: PendingSettleScripts
    private let cache = Mutex<[String: CacheEntry]>([:])

    // MARK: - Initializers

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        defaultTimeout: TimeInterval = OhmHooksEngine.defaultTimeoutSeconds,
        pendingSettleScripts: PendingSettleScripts = PendingSettleScripts()
    ) {
        self.homeDirectory = homeDirectory
        self.defaultTimeout = Self.clampTimeout(defaultTimeout)
        self.pendingSettleScripts = pendingSettleScripts
    }

    // MARK: - Actions - Discovery

    /// Loads (or returns from mtime-validated cache) all hooks and worktree scripts for `workspacePath`.
    public func snapshot(workspacePath: String?) -> OhmHooksSnapshot {
        let wsKey = workspacePath.map(Self.canonicalPath) ?? ""
        let candidates = candidateFiles(workspacePath: wsKey.isEmpty ? nil : wsKey)
        let stamps = Dictionary(uniqueKeysWithValues: candidates.map { ($0.path, Self.fileStamp(at: $0.path)) })
        if let cached = cache.withLock({ $0[wsKey] }), cached.stamps == stamps { return cached.snapshot }

        var grouped: [OhmHookEvent: [OhmHookDefinition]] = [:]
        var setupScript: String?
        var stopOnSettle: String?
        for candidate in candidates where stamps[candidate.path]?.exists == true {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: candidate.path)),
                let parsed = try? JSONDecoder().decode(RawHooksFile.self, from: data)
            else { continue }
            for (rawEvent, groups) in parsed.hooks ?? [:] {
                guard let event = OhmHookEvent(rawValue: rawEvent) else { continue }
                for group in groups {
                    let matcher = Self.nonEmptyTrimmed(group.matcher)
                    for entry in group.hooks ?? [] where entry.type == nil || entry.type == "command" {
                        guard let command = Self.nonEmptyTrimmed(entry.command) else { continue }
                        grouped[event, default: []].append(
                            OhmHookDefinition(
                                event: event, source: candidate.source, originPath: candidate.path,
                                matcher: matcher, command: command,
                                timeoutSeconds: entry.timeout.map(Self.clampTimeout) ?? defaultTimeout))
                    }
                }
            }
            if candidate.source == .ohmHooks {
                setupScript = Self.nonEmptyTrimmed(parsed.setupScript) ?? setupScript
                stopOnSettle = Self.nonEmptyTrimmed(parsed.stopOnSettle) ?? stopOnSettle
            }
        }
        let result = OhmHooksSnapshot(hooks: grouped, setupScript: setupScript, stopOnSettle: stopOnSettle)
        cache.withLock { $0[wsKey] = CacheEntry(stamps: stamps, snapshot: result) }
        return result
    }

    /// Returns matching hooks for `event`, skipping `.claude/settings*.json` hooks on `.claudeCode`.
    public func matchingHooks(
        event: OhmHookEvent, workspacePath: String?, harnessKind: HarnessKind, toolName: String? = nil
    ) -> [OhmHookDefinition] {
        (snapshot(workspacePath: workspacePath).hooks[event] ?? []).filter { hook in
            !(harnessKind == .claudeCode && hook.source == .claudeSettings)
                && Self.matcherMatches(hook.matcher, toolName: toolName)
        }
    }

    // MARK: - Actions - Execution

    /// Runs matching hooks for `event`, supporting exit-0 context injection, exit-2 blocking, and timeouts.
    public func runHooks(
        event: OhmHookEvent, workspacePath: String?, harnessKind: HarnessKind,
        toolName: String? = nil, payload: [String: String] = [:]
    ) async -> OhmHookDecision {
        let hooks = matchingHooks(
            event: event, workspacePath: workspacePath, harnessKind: harnessKind, toolName: toolName)
        guard !hooks.isEmpty else {
            return OhmHookDecision(
                allowed: true, blockReason: nil, injectedContext: nil, executedCount: 0, failures: [])
        }
        var body: [String: String] = payload
        body["hook_event_name"] = event.rawValue
        body["harness"] = harnessKind.rawValue
        if let workspacePath { body["cwd"] = workspacePath }
        if let toolName { body["tool_name"] = toolName }
        let stdinData = try? JSONSerialization.data(withJSONObject: body)
        let workDir = Self.existingDirectory(workspacePath)
        var contexts: [String] = []
        var failures: [String] = []
        var executed = 0

        for hook in hooks {
            guard !Task.isCancelled else {
                failures.append("\(event.rawValue) hook cancelled.")
                break
            }
            var env = ProcessInfo.processInfo.environment
            env["OHM_HOOK_EVENT"] = event.rawValue
            env["OHM_HARNESS"] = harnessKind.rawValue
            if let workspacePath { env["CLAUDE_PROJECT_DIR"] = workspacePath }
            if let toolName { env["OHM_TOOL_NAME"] = toolName }
            let res = await Self.executeShell(
                hook.command, cwd: workDir, env: env, stdin: stdinData, timeout: hook.timeoutSeconds)
            executed += 1
            if res.timedOut {
                failures.append("Hook timed out after \(hook.timeoutSeconds)s: \(hook.originPath)")
            } else if res.cancelled {
                failures.append("Hook cancelled: \(hook.originPath)")
                break
            } else if let err = res.spawnError {
                failures.append("Hook failed to start (\(err)): \(hook.originPath)")
            } else if res.exitCode == Self.blockExitCode {
                let reason =
                    Self.nonEmptyTrimmed(res.stderr) ?? Self.nonEmptyTrimmed(res.stdout)
                    ?? "Blocked by \(event.rawValue) hook."
                return OhmHookDecision(
                    allowed: false, blockReason: reason,
                    injectedContext: contexts.isEmpty ? nil : contexts.joined(separator: "\n"),
                    executedCount: executed, failures: failures)
            } else if res.exitCode == 0 {
                if let out = Self.nonEmptyTrimmed(res.stdout) { contexts.append(out) }
            } else {
                let detail = Self.nonEmptyTrimmed(res.stderr) ?? "exit \(res.exitCode)"
                failures.append("Hook failed (\(detail)): \(hook.originPath)")
            }
        }
        return OhmHookDecision(
            allowed: true, blockReason: nil,
            injectedContext: contexts.isEmpty ? nil : contexts.joined(separator: "\n"),
            executedCount: executed, failures: failures)
    }

    /// Runs `.ohm/hooks.json`'s `setupScript` in `worktreePath` and persists `stopOnSettle` if configured.
    public func runWorktreeSetupScript(
        in worktreePath: String, repoRoot: String, timeout: TimeInterval = 60
    ) async -> OhmWorktreeSetupResult {
        let wtSnap = snapshot(workspacePath: worktreePath)
        let repoSnap = snapshot(workspacePath: repoRoot)
        let setupScript = wtSnap.setupScript ?? repoSnap.setupScript
        let settleScript = wtSnap.stopOnSettle ?? repoSnap.stopOnSettle
        var recorded = false
        if let settleScript {
            do {
                try pendingSettleScripts.record(worktreePath: worktreePath, script: settleScript)
                recorded = true
            } catch {
                return OhmWorktreeSetupResult(
                    succeeded: false, exitCode: -1, output: "Failed to persist settle script: \(error)",
                    recordedSettleScript: false)
            }
        }
        guard let setupScript else {
            return OhmWorktreeSetupResult(succeeded: true, exitCode: 0, output: "", recordedSettleScript: recorded)
        }
        return await runScript(
            setupScript, worktreePath: worktreePath, repoRoot: repoRoot, timeout: timeout, recorded: recorded,
            timeoutLabel: "Setup script timed out.")
    }

    /// Consumes and runs any pending `stopOnSettle` script recorded for `worktreePath`.
    public func runPendingSettleScript(
        for worktreePath: String, timeout: TimeInterval = 30
    ) async -> OhmWorktreeSetupResult? {
        guard let script = try? pendingSettleScripts.take(worktreePath: worktreePath) else { return nil }
        return await runScript(
            script, worktreePath: worktreePath, repoRoot: nil, timeout: timeout, recorded: false,
            timeoutLabel: "Settle script timed out.")
    }

    // MARK: - Actions - Helpers

    fileprivate static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    fileprivate static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func runScript(
        _ script: String, worktreePath: String, repoRoot: String?, timeout: TimeInterval,
        recorded: Bool, timeoutLabel: String
    ) async -> OhmWorktreeSetupResult {
        var env = ProcessInfo.processInfo.environment
        env["OHM_WORKTREE_PATH"] = worktreePath
        if let repoRoot { env["OHM_REPO_ROOT"] = repoRoot }
        let res = await Self.executeShell(
            script, cwd: Self.existingDirectory(worktreePath), env: env, stdin: nil,
            timeout: Self.clampTimeout(timeout))
        let combined = [res.stdout, res.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        let output = res.timedOut ? timeoutLabel : (res.spawnError ?? combined)
        return OhmWorktreeSetupResult(
            succeeded: res.exitCode == 0 && !res.timedOut && !res.cancelled && res.spawnError == nil,
            exitCode: res.exitCode, output: output.trimmingCharacters(in: .whitespacesAndNewlines),
            recordedSettleScript: recorded)
    }

    private func candidateFiles(workspacePath: String?) -> [(path: String, source: OhmHookSource)] {
        let home = homeDirectory.path as NSString
        var list: [(String, OhmHookSource)] = [(home.appendingPathComponent(".claude/settings.json"), .claudeSettings)]
        if let ws = workspacePath.map({ $0 as NSString }) {
            list.append((ws.appendingPathComponent(".claude/settings.json"), .claudeSettings))
            list.append((ws.appendingPathComponent(".claude/settings.local.json"), .claudeSettings))
        }
        list.append((home.appendingPathComponent(".ohm/hooks.json"), .ohmHooks))
        if let ws = workspacePath.map({ $0 as NSString }) {
            list.append((ws.appendingPathComponent(".ohm/hooks.json"), .ohmHooks))
        }
        return list
    }

    private static func fileStamp(at path: String) -> FileStamp {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return FileStamp(exists: false, mtime: nil, size: nil)
        }
        return FileStamp(
            exists: true, mtime: attrs[.modificationDate] as? Date, size: (attrs[.size] as? NSNumber)?.uint64Value)
    }

    private static func matcherMatches(_ matcher: String?, toolName: String?) -> Bool {
        guard let matcher, !matcher.isEmpty, matcher != "*" else { return true }
        guard let toolName, !toolName.isEmpty else { return false }
        if let regex = try? NSRegularExpression(pattern: matcher) {
            return regex.firstMatch(in: toolName, range: NSRange(toolName.startIndex..., in: toolName)) != nil
        }
        return toolName.contains(matcher)
    }

    private static func clampTimeout(_ value: TimeInterval) -> TimeInterval {
        min(max(value.isFinite ? value : defaultTimeoutSeconds, minTimeoutSeconds), maxTimeoutSeconds)
    }

    private static func existingDirectory(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private final class Box<Value: Sendable>: Sendable {
        private let storage: Mutex<Value>
        init(_ initial: Value) { self.storage = Mutex(initial) }
        func get() -> Value { storage.withLock { $0 } }
        func set(_ value: Value) { storage.withLock { $0 = value } }
    }

    private static func readBounded(fd: Int32) -> Data {
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n > 0 {
                let room = maxCapturedBytes - result.count
                if room > 0 { result.append(contentsOf: chunk.prefix(min(room, n))) }
            } else if !(n < 0 && errno == EINTR) {
                break
            }
        }
        close(fd)
        return result
    }

    private static func executeShell(
        _ command: String, cwd: URL?, env: [String: String], stdin: Data?, timeout: TimeInterval
    ) async -> CommandResult {
        let cancelFlag = Box(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let spawned = SubprocessLifecycle.spawnChild(
                        arguments: ["/bin/sh", "-c", command], environment: env, workingDirectory: cwd,
                        pipeStdin: stdin != nil, separateStderr: true)
                    guard case .success(let child) = spawned else {
                        let reason = if case .failure(let err) = spawned { err.reason } else { "spawn failed" }
                        continuation.resume(
                            returning: CommandResult(
                                exitCode: -1, stdout: "", stderr: "", timedOut: false, cancelled: false,
                                spawnError: reason))
                        return
                    }
                    if let stdinFD = child.stdin {
                        stdin?.withUnsafeBytes { raw in
                            guard let base = raw.baseAddress else { return }
                            var off = 0
                            while off < raw.count {
                                let w = write(stdinFD, base.advanced(by: off), raw.count - off)
                                if w > 0 {
                                    off += w
                                } else if !(w < 0 && errno == EINTR) {
                                    break
                                }
                            }
                        }
                        close(stdinFD)
                    }
                    let out = Box(Data())
                    let err = Box(Data())
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        out.set(readBounded(fd: child.stdout))
                        group.leave()
                    }
                    if let errFD = child.stderr {
                        group.enter()
                        DispatchQueue.global(qos: .utility).async {
                            err.set(readBounded(fd: errFD))
                            group.leave()
                        }
                    }
                    let deadline = DispatchTime.now() + timeout
                    var status: Int32 = 0
                    var timedOut = false
                    var cancelled = false
                    while true {
                        let waited = waitpid(child.pid, &status, WNOHANG)
                        if waited == child.pid || (waited < 0 && errno == ECHILD) {
                            SubprocessLifecycle.unregisterTrackedPID(child.pid)
                            break
                        } else if cancelFlag.get() {
                            cancelled = true
                            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                            break
                        } else if DispatchTime.now() >= deadline {
                            timedOut = true
                            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                            break
                        }
                        usleep(10_000)
                    }
                    _ = group.wait(timeout: .now() + 1)
                    let exitCode: Int32 =
                        if timedOut || cancelled {
                            -1
                        } else if (status & 0x7f) == 0 {
                            (status >> 8) & 0xff
                        } else {
                            128 + (status & 0x7f)
                        }
                    continuation.resume(
                        returning: CommandResult(
                            exitCode: exitCode,
                            stdout: String(decoding: out.get(), as: UTF8.self),
                            stderr: String(decoding: err.get(), as: UTF8.self),
                            timedOut: timedOut, cancelled: cancelled, spawnError: nil))
                }
            }
        } onCancel: {
            cancelFlag.set(true)
        }
    }
}
