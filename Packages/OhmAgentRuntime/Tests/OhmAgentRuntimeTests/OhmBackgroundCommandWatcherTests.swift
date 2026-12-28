import Darwin
import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("OhmBackgroundCommandWatcher contracts")
struct OhmBackgroundCommandWatcherTests {
    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func waitUntil(
        timeout: Duration = .seconds(5), _ condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    private static func processExists(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    @Test("Command completion wakes its chat immediately and exactly once with exit code and output tail")
    func commandCompletionWakesOnce() async throws {
        let dir = try Self.makeTempDir("ohm-cmd-wake")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("watched-commands.json")
        let events = Mutex<[OhmWatchedCommandEvent]>([])
        let watcher = OhmBackgroundCommandWatcher(storeURL: storeURL) { event in
            events.withLock { $0.append(event) }
        }
        let threadID = UUID()
        let start = ContinuousClock.now
        let spec = OhmBackgroundCommandSpec(
            executable: "/bin/sh",
            arguments: ["-c", "echo first; sleep 0.15; echo done-marker; exit 3"],
            workingDirectory: dir,
            environment: ["PATH": "/usr/bin:/bin"],
            timeoutSeconds: 10)

        let watch = try watcher.start(threadID: threadID, title: "Build check", command: "echo done", spec: spec)
        #expect(watcher.watches(forThread: threadID).map(\.id) == [watch.id])

        let woke = await Self.waitUntil(timeout: .seconds(3)) {
            events.withLock { !$0.isEmpty }
        }
        let elapsed = ContinuousClock.now - start
        #expect(woke)
        #expect(elapsed < .seconds(2))

        // Give any duplicate source callback a moment to misbehave.
        try? await Task.sleep(for: .milliseconds(100))
        let recorded = events.withLock { $0 }
        #expect(recorded.count == 1)
        #expect(recorded[0].outcome == "failed")
        #expect(recorded[0].exitCode == 3)
        #expect(recorded[0].outputTail.contains("done-marker"))
        #expect(recorded[0].summary == "Build check exited (3)")
        #expect(watcher.watches(forThread: threadID).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }

    @Test("Stop ends the entire process group and emits no wake event")
    func stopTerminatesProcessGroup() async throws {
        let dir = try Self.makeTempDir("ohm-cmd-stop")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("watched-commands.json")
        let parentPIDFile = dir.appendingPathComponent("parent.pid")
        let childPIDFile = dir.appendingPathComponent("child.pid")
        let events = Mutex<[OhmWatchedCommandEvent]>([])
        let watcher = OhmBackgroundCommandWatcher(storeURL: storeURL) { event in
            events.withLock { $0.append(event) }
        }
        let script = """
            echo $$ > '\(parentPIDFile.path)'
            sleep 60 &
            echo $! > '\(childPIDFile.path)'
            wait
            """
        let spec = OhmBackgroundCommandSpec(
            executable: "/bin/sh",
            arguments: ["-c", script],
            workingDirectory: dir,
            environment: ["PATH": "/usr/bin:/bin"],
            timeoutSeconds: 60)

        let threadID = UUID()
        let watch = try watcher.start(threadID: threadID, title: "Sleeper", command: "sleep 60", spec: spec)
        let started = await Self.waitUntil(timeout: .seconds(3)) {
            FileManager.default.fileExists(atPath: parentPIDFile.path)
                && FileManager.default.fileExists(atPath: childPIDFile.path)
        }
        #expect(started)
        let parentPID =
            try pid_t(
                String(contentsOf: parentPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let childPID =
            try pid_t(
                String(contentsOf: childPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        #expect(parentPID > 0)
        #expect(childPID > 0)

        #expect(!watcher.stop(id: watch.id, forThread: UUID()), "Another chat can't stop it.")
        #expect(watcher.stop(id: watch.id, forThread: threadID))
        let dead = await Self.waitUntil(timeout: .seconds(2)) {
            !Self.processExists(parentPID) && !Self.processExists(childPID)
        }
        #expect(dead)
        #expect(watcher.watches().isEmpty)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(events.withLock { $0.isEmpty })
    }

    @Test("Restart settles persisted commands immediately instead of leaving the chat waiting")
    func restartSettlesPersistedCommands() async throws {
        let dir = try Self.makeTempDir("ohm-cmd-restart")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("watched-commands.json")
        let logURL = dir.appendingPathComponent("leftover.log")
        try Data("last output line\n".utf8).write(to: logURL)
        let persisted = [
            OhmWatchedCommand(
                id: UUID(),
                threadID: UUID(),
                title: "Long build",
                command: "swift build",
                workingDirectory: dir.path,
                startedAt: Date().addingTimeInterval(-120),
                timeoutSeconds: 600,
                pid: nil,
                logPath: logURL.path)
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(persisted).write(to: storeURL)

        let events = Mutex<[OhmWatchedCommandEvent]>([])
        let watcher = OhmBackgroundCommandWatcher(storeURL: storeURL) { event in
            events.withLock { $0.append(event) }
        }
        watcher.loadIfNeeded()

        let recorded = events.withLock { $0 }
        #expect(recorded.count == 1)
        #expect(recorded[0].watch.id == persisted[0].id)
        #expect(recorded[0].outcome == "interrupted")
        #expect(recorded[0].outputTail == "last output line")
        #expect(watcher.watches().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
        #expect(!FileManager.default.fileExists(atPath: logURL.path))
    }

    @Test("Quitting keeps a running command on file, and the next launch says it was cut short")
    func quittingIsReportedAtTheNextLaunch() async throws {
        let dir = try Self.makeTempDir("ohm-cmd-quit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("watched-commands.json")
        let events = Mutex<[OhmWatchedCommandEvent]>([])
        let quitting = OhmBackgroundCommandWatcher(storeURL: storeURL) { event in events.withLock { $0.append(event) } }
        let spec = OhmBackgroundCommandSpec(
            executable: "/bin/sh", arguments: ["-c", "sleep 60"], workingDirectory: dir,
            environment: ["PATH": "/usr/bin:/bin"], timeoutSeconds: 60)
        let watch = try quitting.start(threadID: UUID(), title: "Build", command: "sleep 60", spec: spec)
        quitting.suspend()
        kill(-(try #require(watch.pid)), SIGKILL)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(events.withLock { $0.isEmpty })

        OhmBackgroundCommandWatcher(storeURL: storeURL) { event in events.withLock { $0.append(event) } }.loadIfNeeded()
        #expect(events.withLock { $0.map(\.outcome) } == ["interrupted"])
    }

    @Test("Only Full Access runs a command outside the sandbox")
    func onlyFullAccessLeavesTheSandbox() async throws {
        let dir = try Self.makeTempDir("ohm-cmd-access")
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = OhmWorkspaceService()
        let context = AgentPolicyContext(isPrivateSpace: false, trustDialMode: .ask)
        let free = try await service.prepareBackgroundCommand(
            command: "true", candidatePath: dir.path, timeoutSeconds: nil, context: context, isSandboxed: false)
        #expect(free.executable == "/bin/zsh" && free.scratchDirectory == nil)
        await #expect(throws: WorkspaceError.self) {
            try await service.prepareBackgroundCommand(
                command: "true", candidatePath: dir.path, timeoutSeconds: nil, context: context, isSandboxed: true)
        }
    }
}
