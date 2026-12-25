import Darwin
import Foundation
import OhmCore
import Synchronization

// MARK: - Types

/// Lifecycle hook events matching the Claude Code and T3 Code hook schema.
public enum OhmHookEvent: String, Codable, Sendable, CaseIterable {
    case sessionStart = "SessionStart"
    case userPromptSubmit = "UserPromptSubmit"
    case stop = "Stop"
}

/// Configuration source for a user-level hook; `.claudeSettings` is skipped on `.claudeCode` to avoid double-running.
public enum OhmHookSource: String, Sendable, Equatable {
    case claudeSettings
    case ohmHooks
}

/// Normalized lifecycle hook loaded from `~/.claude/settings.json` or `~/.ohm/hooks.json`.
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

/// Result of running a user-configured worktree `setupScript`.
public struct OhmWorktreeSetupResult: Sendable, Equatable {
    public let succeeded: Bool
    public let exitCode: Int32
    public let output: String
    public let recordedSettleScript: Bool
}

/// Cached view of user-level hooks and worktree setup script loaded strictly from `$HOME`.
public struct OhmHooksSnapshot: Sendable, Equatable {
    public let hooks: [OhmHookEvent: [OhmHookDefinition]]
    public let setupScript: String?
}

/// Zero-daemon, mtime-cached lifecycle hooks engine that loads hooks exclusively from `$HOME`.
public final class OhmHooksEngine: Sendable {
    // MARK: - Types

    private struct FileStamp: Sendable, Equatable {
        let exists: Bool
        let dev: dev_t
        let ino: ino_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
        let size: off_t
    }

    private final class RegexBox: @unchecked Sendable {
        let regex: NSRegularExpression?
        init(_ regex: NSRegularExpression?) { self.regex = regex }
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
    }

    // MARK: - Static Variables

    public static let defaultTimeoutSeconds: TimeInterval = 10
    public static let maxTimeoutSeconds: TimeInterval = 120
    private static let minTimeoutSeconds: TimeInterval = 0.05
    private static let blockExitCode: Int32 = 2
    private static let maxCapturedBytes = 64 * 1024
    private static let maxDiagnosticChars = 500
    private static let allowedEnvKeys = ["PATH", "HOME", "USER", "LANG", "TERM"]
    private static let maxRegexCacheEntries = 64
    private static let regexCache = Mutex<[String: RegexBox]>([:])

    // MARK: - Variables

    public let homeDirectory: URL
    public let defaultTimeout: TimeInterval
    private let cache = Mutex<CacheEntry?>(nil)

    // MARK: - Initializers

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        defaultTimeout: TimeInterval = OhmHooksEngine.defaultTimeoutSeconds
    ) {
        self.homeDirectory = homeDirectory
        self.defaultTimeout = Self.clampTimeout(defaultTimeout)
    }

    // MARK: - Actions - Discovery

    /// Loads (or returns from mtime-validated cache) hooks strictly from `$HOME`. Repository files are never read.
    public func snapshot(workspacePath: String? = nil) -> OhmHooksSnapshot {
        let candidates = candidateFiles()
        let stamps = Dictionary(uniqueKeysWithValues: candidates.map { ($0.path, Self.fileStamp(at: $0.path)) })
        if let cached = cache.withLock({ $0 }), cached.stamps == stamps { return cached.snapshot }

        var grouped: [OhmHookEvent: [OhmHookDefinition]] = [:]
        var setupScript: String?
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
            }
        }
        let result = OhmHooksSnapshot(hooks: grouped, setupScript: setupScript)
        cache.withLock { $0 = CacheEntry(stamps: stamps, snapshot: result) }
        return result
    }

    /// Returns matching user-level hooks for `event`, skipping `.claude/settings.json` hooks on `.claudeCode`.
    public func matchingHooks(
        event: OhmHookEvent, workspacePath: String?, harnessKind: HarnessKind, toolName: String? = nil
    ) -> [OhmHookDefinition] {
        (snapshot().hooks[event] ?? []).filter { hook in
            !(harnessKind == .claudeCode && hook.source == .claudeSettings)
                && Self.matcherMatches(hook.matcher, toolName: toolName)
        }
    }

    // MARK: - Actions - Execution

    /// Runs matching user-level hooks for `event`, supporting exit-0 context injection, exit-2 blocking, and timeouts.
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
        var body = payload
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
            let env = sanitizedEnvironment(event: event, workspacePath: workspacePath)
            let res = await SubprocessLifecycle.runCaptured(
                executable: "/bin/sh", arguments: ["-c", hook.command], cwd: workDir, environment: env,
                stdinData: stdinData, timeoutSeconds: hook.timeoutSeconds, maxOutputBytes: Self.maxCapturedBytes)
            executed += 1
            if res.timedOut {
                failures.append("Hook timed out after \(hook.timeoutSeconds)s: \(hook.originPath)")
            } else if res.cancelled {
                failures.append("Hook cancelled: \(hook.originPath)")
                break
            } else if let err = res.spawnError {
                failures.append("Hook failed to start (\(Self.redactDiagnostic(err))): \(hook.originPath)")
            } else if res.exitCode == Self.blockExitCode {
                let rawReason =
                    Self.nonEmptyTrimmed(res.stderrText) ?? Self.nonEmptyTrimmed(res.stdoutText)
                    ?? "Blocked by \(event.rawValue) hook."
                return OhmHookDecision(
                    allowed: false, blockReason: Self.redactDiagnostic(rawReason),
                    injectedContext: contexts.isEmpty ? nil : contexts.joined(separator: "\n"),
                    executedCount: executed, failures: failures)
            } else if res.exitCode == 0 {
                if let out = Self.nonEmptyTrimmed(res.stdoutText) { contexts.append(out) }
            } else {
                let detail = Self.nonEmptyTrimmed(res.stderrText).map(Self.redactDiagnostic) ?? "exit \(res.exitCode)"
                failures.append("Hook failed (\(detail)): \(hook.originPath)")
            }
        }
        return OhmHookDecision(
            allowed: true, blockReason: nil,
            injectedContext: contexts.isEmpty ? nil : contexts.joined(separator: "\n"),
            executedCount: executed, failures: failures)
    }

    /// Runs the user's `~/.ohm/hooks.json` `setupScript` in `worktreePath` if configured.
    public func runWorktreeSetupScript(
        in worktreePath: String, repoRoot: String, timeout: TimeInterval = 60
    ) async -> OhmWorktreeSetupResult {
        guard let setupScript = snapshot().setupScript else {
            return OhmWorktreeSetupResult(succeeded: true, exitCode: 0, output: "", recordedSettleScript: false)
        }
        var env = sanitizedEnvironment(event: nil, workspacePath: worktreePath)
        env["OHM_WORKTREE_PATH"] = worktreePath
        env["OHM_REPO_ROOT"] = repoRoot
        let res = await SubprocessLifecycle.runCaptured(
            executable: "/bin/sh", arguments: ["-c", setupScript], cwd: Self.existingDirectory(worktreePath),
            environment: env, timeoutSeconds: Self.clampTimeout(timeout), maxOutputBytes: Self.maxCapturedBytes)
        let combined = [res.stdoutText, res.stderrText].filter { !$0.isEmpty }.joined(separator: "\n")
        let output = res.timedOut ? "Setup script timed out." : (res.spawnError ?? combined)
        return OhmWorktreeSetupResult(
            succeeded: res.exitCode == 0 && !res.timedOut && !res.cancelled && res.spawnError == nil,
            exitCode: res.exitCode, output: Self.redactDiagnostic(output), recordedSettleScript: false)
    }

    // MARK: - Actions - Helpers

    private func sanitizedEnvironment(event: OhmHookEvent?, workspacePath: String?) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in Self.allowedEnvKeys {
            if let value = current[key] { env[key] = value }
        }
        if env["HOME"] == nil { env["HOME"] = homeDirectory.path }
        if let event { env["OHM_HOOK_EVENT"] = event.rawValue }
        if let workspacePath { env["OHM_WORKSPACE_PATH"] = workspacePath }
        return env
    }

    private func candidateFiles() -> [(path: String, source: OhmHookSource)] {
        let home = homeDirectory.path as NSString
        return [
            (home.appendingPathComponent(".claude/settings.json"), .claudeSettings),
            (home.appendingPathComponent(".ohm/hooks.json"), .ohmHooks),
        ]
    }

    private static func redactDiagnostic(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let redacted = SecretRedactor.redact(trimmed)
        return redacted.count > maxDiagnosticChars ? String(redacted.prefix(maxDiagnosticChars)) + "…" : redacted
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func fileStamp(at path: String) -> FileStamp {
        var st = stat()
        guard stat(path, &st) == 0 else {
            return FileStamp(
                exists: false, dev: 0, ino: 0, mtimeSec: 0, mtimeNsec: 0, ctimeSec: 0, ctimeNsec: 0, size: 0)
        }
        return FileStamp(
            exists: true, dev: st.st_dev, ino: st.st_ino,
            mtimeSec: st.st_mtimespec.tv_sec, mtimeNsec: st.st_mtimespec.tv_nsec,
            ctimeSec: st.st_ctimespec.tv_sec, ctimeNsec: st.st_ctimespec.tv_nsec, size: st.st_size)
    }

    private static func matcherMatches(_ matcher: String?, toolName: String?) -> Bool {
        guard let matcher, !matcher.isEmpty, matcher != "*" else { return true }
        guard let toolName, !toolName.isEmpty else { return false }
        let box = regexCache.withLock { cache -> RegexBox in
            if let hit = cache[matcher] { return hit }
            let compiled = RegexBox(try? NSRegularExpression(pattern: matcher))
            if cache.count >= maxRegexCacheEntries { cache.removeAll(keepingCapacity: true) }
            cache[matcher] = compiled
            return compiled
        }
        if let regex = box.regex {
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
}
