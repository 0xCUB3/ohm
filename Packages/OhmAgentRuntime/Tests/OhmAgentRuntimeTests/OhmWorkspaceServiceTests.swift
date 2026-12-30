import Darwin
import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// A scratch home with its own projects folder and search roots, so nothing touches the user's folders or defaults.
private struct Sandbox {
    let root: URL
    let home: URL
    let projects: URL
    let store = InMemoryWorkspaceApprovalStore()

    init() throws {
        root = URL(fileURLWithPath: "/tmp/ohm-ws-\(UUID().uuidString.prefix(8))", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        projects = home.appendingPathComponent("Ohm/Workspaces", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func service(searchRoots: [URL]? = nil) -> OhmWorkspaceService {
        OhmWorkspaceService(
            projectsRoot: projects, searchRoots: searchRoots ?? [home], approvalStore: store, homeDirectory: home)
    }

    func dispatcher(searchRoots: [URL]? = nil) -> AgentToolDispatcher {
        AgentToolDispatcher(workspaceService: service(searchRoots: searchRoots))
    }

    @discardableResult
    func folder(_ relative: String, files: [String: String] = [:]) throws -> String {
        let url = home.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, text) in files {
            let file = url.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return canonical(url.path)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func canonical(_ path: String) -> String { OhmWorkspaceService.canonicalPath(path) ?? path }

private actor Recorder {
    var requests: [WorkspaceApprovalRequest] = []
    var bindings: [WorkspaceBindingEvent] = []
    func record(_ request: WorkspaceApprovalRequest) { requests.append(request) }
    func record(_ event: WorkspaceBindingEvent) { bindings.append(event) }
}

private func policy(
    _ recorder: Recorder, isPrivateSpace: Bool = false, answer: WorkspaceApprovalDecision? = nil
) -> AgentPolicyContext {
    var handler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)?
    if let answer {
        handler = { request in
            await recorder.record(request)
            return answer
        }
    }
    return AgentPolicyContext(
        isPrivateSpace: isPrivateSpace, workspaceApprovalHandler: handler,
        onWorkspaceBound: { await recorder.record($0) })
}

private func call(
    _ dispatcher: AgentToolDispatcher, _ name: String, _ args: [String: Any],
    _ context: AgentPolicyContext = AgentPolicyContext()
) async -> (isError: Bool, json: [String: Any]) {
    let result = await dispatcher.dispatch(
        AgentToolCall(name: name, argumentsJSON: OhmJSON.string(args)), context: context)
    return (result.isError, OhmJSON.parseObject(result.contentJSON) ?? [:])
}

private func errorText(_ reply: (isError: Bool, json: [String: Any])) -> String { reply.json["error"] as? String ?? "" }

@Suite("Workspace tools: host-enforced project folders")
struct OhmWorkspaceServiceTests {
    @Test("A linked device sees and makes folders of the person's own, and only the one it chooses is approved")
    func browsing() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let trip = try box.folder("Trip 2/Photos", files: ["a.txt": "a"]).replacing("/Photos", with: "")
        try box.folder("Trip 10")
        try box.folder(".ssh")
        try box.folder("Library/Keychains")
        try box.folder("Game.app/Contents")
        let home = canonical(box.home.path)
        try FileManager.default.createSymbolicLink(atPath: home + "/Outside", withDestinationPath: "/etc")
        let service = box.service()

        let start = try #require(await service.browse(.open(path: nil)))
        #expect(start.path == home && !start.isChoosable)
        #expect(start.folders.map(\.name) == ["Trip 2", "Trip 10"])
        #expect(await service.browse(.open(path: trip))?.folders.map(\.name) == ["Photos"])
        for path in [
            "/", "/etc", home + "/.ssh", home + "/Library/Keychains", home + "/Outside", trip + "/../..", trip + "/a",
        ] {
            #expect(await service.browse(.open(path: path)) == nil, "\(path)")
        }

        let made = try #require(await service.browse(.create(name: "New", inside: trip)))
        #expect(made == FolderListing(path: trip + "/New") && made.isChoosable)
        for name in ["New", "../Up", ".hidden", " "] {
            #expect(await service.browse(.create(name: name, inside: trip)) == nil, "\(name)")
        }
        #expect(await service.browse(.create(name: "New", inside: "/tmp")) == nil)

        #expect(box.store.approvedPaths().isEmpty)
        #expect(await service.browse(.choose(path: home)) == nil)
        #expect(await service.browse(.choose(path: made.path))?.path == made.path)
        #expect(box.store.approvedPaths() == [made.path])
    }

    @Test("workspace_create makes an exclusive new folder, never reusing one, and binds it without asking")
    func exclusiveCreate() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let existing = try box.folder("Ohm/Workspaces/snake", files: ["keep.txt": "mine"])
        let recorder = Recorder()
        let dispatcher = box.dispatcher()

        let first = await call(dispatcher, "workspace_create", ["name": "snake"], policy(recorder))
        #expect(!first.isError)
        #expect(first.json["name"] as? String == "snake-2" && first.json["created"] as? Bool == true)
        let second = await call(dispatcher, "workspace_create", ["name": " snake "], policy(recorder))
        #expect(second.json["name"] as? String == "snake-3")
        #expect(try String(contentsOfFile: existing + "/keep.txt", encoding: .utf8) == "mine")
        #expect(try FileManager.default.contentsOfDirectory(atPath: existing) == ["keep.txt"])

        let created = try #require(second.json["path"] as? String)
        #expect(await dispatcher.workspaceService.boundWorkspaceURL?.path == created)
        #expect(await dispatcher.workspaceService.isWriteAuthorized)
        #expect(await recorder.bindings.map(\.created) == [true, true])
        #expect(await recorder.requests.isEmpty)
        #expect(box.store.approvedPaths().contains(created))

        for bad in ["", ".", "..", "a/b", "a\\b", ".hidden"] {
            #expect(throws: WorkspaceError.invalidName(bad)) { try OhmWorkspaceService.sanitizedFolderName(bad) }
        }
    }

    @Test("workspace_locate finds git and plain folders read-only, ranks by remote, branch, file and name")
    func locateGitAndPlainFolders() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let widget = try box.folder(
            "Projects/widget",
            files: [
                ".git/HEAD": "ref: refs/heads/feature/login\n",
                ".git/config": "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = git@github.com:Acme/Widget.git\n",
            ])
        let hack = try box.folder("Desktop/hack", files: ["notes.txt": "todo"])
        try box.folder("Projects/node_modules/dep", files: [".git/HEAD": "ref: refs/heads/main\n"])
        try box.folder("Projects/.secret/repo", files: [".git/HEAD": "ref: refs/heads/main\n"])
        let service = box.service()
        let context = AgentPolicyContext()

        let byRemote = try await service.locate(
            query: nil, explicitPath: nil, gitRemote: "https://github.com/acme/widget", branch: "feature/login",
            filename: nil, context: context)
        let top = try #require(byRemote.candidates.first)
        #expect(top.path == widget && top.hasGit && top.remote == "git@github.com:Acme/Widget.git")
        #expect(top.branch == "feature/login" && top.requiresWriteConfirmation && top.score == 130)
        #expect(!byRemote.candidates.contains { $0.path.contains("node_modules") || $0.path.contains(".secret") })

        let byFile = try await service.locate(
            query: nil, explicitPath: nil, gitRemote: nil, branch: nil, filename: "notes.txt", context: context)
        #expect(byFile.candidates.map(\.path) == [hack])
        #expect(byFile.candidates.first?.hasGit == false)
        let byName = try await service.locate(
            query: "HACK", explicitPath: nil, gitRemote: nil, branch: nil, filename: nil, context: context)
        #expect(byName.candidates.first?.path == hack)
        #expect(await service.boundWorkspaceURL == nil, "discovery never binds an unapproved folder")

        // An explicit, previously approved folder binds at once; an unapproved one only becomes a candidate.
        let recorder = Recorder()
        let unapproved = try await service.locate(
            query: nil, explicitPath: "~/Desktop/hack", gitRemote: nil, branch: nil, filename: nil,
            context: policy(recorder))
        #expect(unapproved.candidates.first?.requiresWriteConfirmation == true && unapproved.boundPath == nil)
        box.store.approve(hack)
        let approved = try await service.locate(
            query: nil, explicitPath: "~/Desktop/hack", gitRemote: nil, branch: nil, filename: nil,
            context: policy(recorder))
        #expect(approved.boundPath == hack && approved.candidates.first?.isPreviouslyApproved == true)
        #expect(await recorder.bindings == [WorkspaceBindingEvent(path: hack, created: false)])
        await #expect(throws: WorkspaceError.sensitiveLocation("~")) {
            try await service.locate(
                query: nil, explicitPath: "~", gitRemote: nil, branch: nil, filename: nil, context: context)
        }
    }

    @Test("Reads, lists and writes stay inside the bound folder: `..` and symlinks can't escape")
    func confinement() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Projects/app", files: ["README.md": "hello"])
        let outside = try box.folder("Private", files: ["secret.txt": "keys"])
        try FileManager.default.createSymbolicLink(
            atPath: root + "/leak.txt", withDestinationPath: outside + "/secret.txt")
        try FileManager.default.createSymbolicLink(atPath: root + "/escape", withDestinationPath: outside)
        box.store.approve(root)
        let dispatcher = box.dispatcher()
        await dispatcher.workspaceService.setPreboundWorkspace(root)

        #expect(await call(dispatcher, "workspace_read", ["path": "README.md"]).json["content"] as? String == "hello")
        for path in ["../../Private/secret.txt", "leak.txt", "escape/secret.txt", outside + "/secret.txt"] {
            let reply = await call(dispatcher, "workspace_read", ["path": path])
            #expect(reply.isError && errorText(reply).contains("escapes the workspace"), "\(path)")
        }
        #expect(await call(dispatcher, "workspace_list", ["path": "escape"]).isError)
        for path in ["escape/new.txt", "leak.txt", "missing/../../../Private/x.txt", "../x.txt"] {
            let reply = await call(dispatcher, "workspace_write", ["path": path, "content": "pwned"])
            #expect(reply.isError && errorText(reply).contains("escapes the workspace"), "\(path)")
        }
        #expect(try String(contentsOfFile: outside + "/secret.txt", encoding: .utf8) == "keys")
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside) == ["secret.txt"])

        let nested = await call(dispatcher, "workspace_write", ["path": "src/lib/new.swift", "content": "let x = 1"])
        #expect(!nested.isError && nested.json["created"] as? Bool == true)
        #expect(nested.json["path"] as? String == root + "/src/lib/new.swift")
        let listing = await call(dispatcher, "workspace_list", [:])
        let names = (listing.json["entries"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(names == ["escape", "leak.txt", "README.md", "src"])
    }

    @Test("workspace_write refuses to clobber a file that changed on disk since it was read")
    func conflictDetection() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Projects/app", files: ["main.swift": "print(1)\nprint(2)\n"])
        box.store.approve(root)
        let dispatcher = box.dispatcher()
        await dispatcher.workspaceService.setPreboundWorkspace(root)

        let read = await call(dispatcher, "workspace_read", ["path": "main.swift", "startLine": 2, "endLine": 2])
        #expect(read.json["content"] as? String == "print(2)" && read.json["lineCount"] as? Int == 3)
        try "print(\"someone else\")\n".write(toFile: root + "/main.swift", atomically: true, encoding: .utf8)
        let stale = await call(
            dispatcher, "workspace_write", ["path": "main.swift", "oldText": "print(2)", "newText": "print(3)"])
        #expect(stale.isError && errorText(stale) == WorkspaceError.conflict.description)
        #expect(try String(contentsOfFile: root + "/main.swift", encoding: .utf8) == "print(\"someone else\")\n")

        let fresh = await call(dispatcher, "workspace_read", ["path": "main.swift"])
        let edited = await call(
            dispatcher, "workspace_write", ["path": "main.swift", "oldText": "someone else", "newText": "me"])
        #expect(!edited.isError)
        #expect(try String(contentsOfFile: root + "/main.swift", encoding: .utf8) == "print(\"me\")\n")
        let wrongHash = await call(
            dispatcher, "workspace_write",
            [
                "path": "main.swift", "content": "x", "expectedSha256": fresh.json["sha256"] as? String ?? "",
            ])
        #expect(wrongHash.isError && errorText(wrongHash) == WorkspaceError.conflict.description)
    }

    @Test(
        "First change in an unestablished folder asks once: confirm, choose another, choose folder, deny, or skip when approved"
    )
    func midTurnApproval() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let hack = try box.folder("Desktop/hack")
        let other = try box.folder("Projects/other")

        // Confirm the candidate: binds, persists, notifies, and later writes don't ask again.
        let recorder = Recorder()
        let dispatcher = box.dispatcher()
        let allow = policy(recorder, answer: WorkspaceApprovalDecision(allowed: true))
        #expect(
            !(await call(
                dispatcher, "workspace_write", ["path": "a.txt", "content": "1", "candidatePath": hack], allow)).isError
        )
        #expect(!(await call(dispatcher, "workspace_write", ["path": "b.txt", "content": "2"], allow)).isError)
        let asked = await recorder.requests
        #expect(asked.count == 1)
        #expect(asked.first?.kind == .confirmCandidate && asked.first?.candidatePath == hack)
        #expect(
            asked.first?.actionSummary == "Make these changes in ~/Desktop/hack?"
                && asked.first?.toolName == "workspace_write")
        #expect(await recorder.bindings == [WorkspaceBindingEvent(path: hack, created: false)])
        #expect(box.store.approvedPaths() == [hack])

        // "Choose another…": the chosen folder wins over the candidate.
        let chooser = Recorder()
        let rebound = box.dispatcher()
        let chooseOther = policy(chooser, answer: WorkspaceApprovalDecision(allowed: true, chosenWorkspacePath: other))
        let unknown = try box.folder("Projects/unknown")
        let written = await call(
            rebound, "workspace_write", ["path": "c.txt", "content": "3", "candidatePath": unknown], chooseOther)
        #expect(written.json["path"] as? String == other + "/c.txt")
        #expect(!FileManager.default.fileExists(atPath: unknown + "/c.txt"))

        // Nothing found and nothing bound: ask to choose a folder, never invent one; a denial writes nothing.
        let empty = Recorder()
        let fresh = box.dispatcher()
        let denied = await call(
            fresh, "workspace_write", ["path": "d.txt", "content": "4"],
            policy(empty, answer: WorkspaceApprovalDecision(allowed: false)))
        #expect(denied.isError && errorText(denied) == "Write cancelled: no authorized workspace folder.")
        let request = try #require(await empty.requests.first)
        #expect(request.kind == .chooseFolder && request.candidatePath == nil)
        #expect(request.actionSummary == "Choose a folder for these changes")
        #expect(await fresh.workspaceService.boundWorkspaceURL == nil)
        #expect(!FileManager.default.fileExists(atPath: box.projects.path), "no folder silently created")
        let noHandler = await call(
            fresh, "workspace_write", ["path": "d.txt", "content": "4", "candidatePath": unknown])
        #expect(noHandler.isError && errorText(noHandler) == WorkspaceError.writeCancelled.description)

        // workspace_run shares the gate: denied runs nothing; an approved folder runs without asking, in that folder.
        let marker = unknown + "/ran.txt"
        let deniedRun = await call(
            fresh, "workspace_run", ["command": "touch ran.txt", "candidatePath": unknown],
            policy(empty, answer: WorkspaceApprovalDecision(allowed: false)))
        #expect(deniedRun.isError && !FileManager.default.fileExists(atPath: marker))
        let skip = Recorder()
        let run = await call(
            fresh, "workspace_run", ["command": "pwd -P; echo oops >&2; exit 3", "candidatePath": hack],
            policy(skip, answer: WorkspaceApprovalDecision(allowed: false)))
        #expect(await skip.requests.isEmpty, "a folder approved earlier on this Mac skips the question")
        #expect(run.json["exitCode"] as? Int == 3 && run.json["timedOut"] as? Bool == false)
        #expect((run.json["stdout"] as? String ?? "").contains(hack), "\(run.json)")
        #expect((run.json["stderr"] as? String ?? "").contains("oops"))
        #expect(run.json["workingDirectory"] as? String == hack)
        let slow = await call(fresh, "workspace_run", ["command": "sleep 20", "timeoutSeconds": 1])
        #expect(slow.json["timedOut"] as? Bool == true)
    }

    @Test("workspace_run runs in a Seatbelt sandbox: writes stay in the workspace, home secrets and env stay out")
    func sandboxedRun() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Projects/app")
        let secrets = try box.folder(".ssh", files: ["id_ed25519": "PRIVATE-KEY"])
        let outside = canonical(box.home.path) + "/pwned.txt"
        let realLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        box.store.approve(root)
        let dispatcher = box.dispatcher()
        #expect(await dispatcher.workspaceService.setPreboundWorkspace(root)?.path == root)

        let script = [
            "echo inside > inside.txt", "cat '\(secrets)/id_ed25519'", "echo pwned > '\(outside)'",
            "ls '\(realLibrary)'", "echo \"user=$USER home=$HOME\"", "mkdir -p sub && echo ok > sub/x && cat sub/x",
        ].joined(separator: "; ")
        let run = await call(dispatcher, "workspace_run", ["command": script])
        let stdout = run.json["stdout"] as? String ?? ""
        let stderr = run.json["stderr"] as? String ?? ""
        #expect(!run.isError)
        #expect(try String(contentsOfFile: root + "/inside.txt", encoding: .utf8) == "inside\n")
        #expect(stdout.contains("user= home=\(root)") && stdout.contains("ok"), "\(stdout)")
        #expect(!stdout.contains("PRIVATE-KEY") && !FileManager.default.fileExists(atPath: outside))
        #expect(stderr.contains("id_ed25519: Operation not permitted"), "\(stderr)")
        #expect(stderr.contains("Library: Operation not permitted"), "\(stderr)")

        // The profile quotes paths safely and refuses control characters; a missing sandbox fails closed.
        #expect(try OhmWorkspaceService.seatbeltString(#"/a"b\c"#) == #""/a\"b\\c""#)
        #expect(throws: WorkspaceError.self) { try OhmWorkspaceService.seatbeltString("/a\n(allow default)") }
        await #expect(throws: WorkspaceError.sandboxUnavailable) {
            try await OhmWorkspaceService.runSandboxed(
                "touch x", in: root, home: box.home.path, timeout: 5, outputCap: 1024,
                sandboxExecutable: "/nonexistent/sandbox-exec")
        }
        #expect(!FileManager.default.fileExists(atPath: root + "/x"))

        // Cancelling the request stops the command and everything in its process group at once.
        let started = Date()
        let task = Task {
            try await dispatcher.workspaceService.run(
                command: "echo $$ > pid.txt; sleep 30", candidatePath: nil, timeoutSeconds: 60,
                context: AgentPolicyContext())
        }
        while !FileManager.default.fileExists(atPath: root + "/pid.txt"), Date().timeIntervalSince(started) < 10 {
            try await Task.sleep(for: .milliseconds(20))
        }
        task.cancel()
        await #expect(throws: WorkspaceError.cancelled) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 10)
        let pid = try #require(
            Int32(
                String(contentsOfFile: root + "/pid.txt", encoding: .utf8).trimmingCharacters(
                    in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) != 0)
    }

    @Test("workspace_list never follows symlinks; workspace_read refuses FIFOs and symlinks and reads at most 512 KB")
    func descriptorReads() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let big = String(repeating: "x", count: OhmWorkspaceService.maxReadBytes + 4096)
        let root = try box.folder("Projects/app", files: ["big.txt": big])
        let outside = try box.folder("Outside", files: ["huge.bin": String(repeating: "y", count: 9999)])
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: outside)
        try FileManager.default.createSymbolicLink(
            atPath: root + "/file-link", withDestinationPath: outside + "/huge.bin")
        #expect(mkfifo(root + "/pipe", 0o600) == 0)
        box.store.approve(root)
        let dispatcher = box.dispatcher()
        await dispatcher.workspaceService.setPreboundWorkspace(root)

        let listing = await call(dispatcher, "workspace_list", [:])
        let entries = Dictionary(
            uniqueKeysWithValues: (listing.json["entries"] as? [[String: Any]] ?? []).map {
                ($0["name"] as? String ?? "", $0)
            })
        for name in ["link", "file-link"] {
            #expect(entries[name]?["isSymlink"] as? Bool == true && entries[name]?["isDirectory"] as? Bool == false)
            #expect(entries[name]?["size"] == nil, "a symlink's target size never shows")
        }
        #expect(entries["big.txt"]?["size"] as? Int == big.utf8.count)

        let fifo = await call(dispatcher, "workspace_read", ["path": "pipe"])
        #expect(fifo.isError && errorText(fifo) == "pipe is not a regular file.")
        for path in ["file-link", "link/huge.bin"] {
            let reply = await call(dispatcher, "workspace_read", ["path": path])
            #expect(reply.isError && errorText(reply).contains("through a symlink"), "\(path)")
        }
        let read = await call(dispatcher, "workspace_read", ["path": "big.txt"])
        #expect(read.json["truncated"] as? Bool == true)
        #expect((read.json["content"] as? String)?.utf8.count == OhmWorkspaceService.maxDefaultReadBytes)
        let ranged = await call(dispatcher, "workspace_read", ["path": "big.txt", "startLine": 1, "endLine": 1])
        #expect(ranged.json["truncated"] as? Bool == true)
        #expect((ranged.json["content"] as? String)?.utf8.count == OhmWorkspaceService.maxReadBytes)
        let fingerprint = try #require(await dispatcher.workspaceService.fileSnapshots[root + "/big.txt"])
        #expect(fingerprint.truncated && fingerprint.version.size == Int64(big.utf8.count))
        #expect(fingerprint.sha256 == read.json["sha256"] as? String)
    }

    @Test("workspace_write fails closed when a read file was deleted or changed in place, and never writes into .git")
    func writeVerifiesDescriptorSnapshot() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder(
            "Projects/app", files: ["gone.txt": "a", "same.txt": "abc", "run.sh": "echo 1\n", ".git/HEAD": "ref: x\n"])
        chmod(root + "/run.sh", 0o755)
        box.store.approve(root)
        let dispatcher = box.dispatcher()
        await dispatcher.workspaceService.setPreboundWorkspace(root)

        _ = await call(dispatcher, "workspace_read", ["path": "gone.txt"])
        try FileManager.default.removeItem(atPath: root + "/gone.txt")
        let deleted = await call(dispatcher, "workspace_write", ["path": "gone.txt", "content": "b"])
        #expect(deleted.isError && errorText(deleted) == "Conflict: file was deleted on disk since last read.")
        #expect(!FileManager.default.fileExists(atPath: root + "/gone.txt"))
        let expectedMissing = await call(
            dispatcher, "workspace_write", ["path": "new.txt", "content": "b", "expectedSha256": "00"])
        #expect(expectedMissing.isError && errorText(expectedMissing) == WorkspaceError.deletedSinceRead.description)

        // Changed in place (same inode): size, mtime, and hash all come from the descriptor that reads it.
        _ = await call(dispatcher, "workspace_read", ["path": "same.txt"])
        let handle = try #require(FileHandle(forWritingAtPath: root + "/same.txt"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("d".utf8))
        try handle.close()
        let changed = await call(
            dispatcher, "workspace_write", ["path": "same.txt", "oldText": "abc", "newText": "xyz"])
        #expect(changed.isError && errorText(changed) == WorkspaceError.conflict.description)
        #expect(try String(contentsOfFile: root + "/same.txt", encoding: .utf8) == "abcd")

        // A verified rewrite keeps the file's mode and leaves no temp file behind.
        _ = await call(dispatcher, "workspace_read", ["path": "run.sh"])
        #expect(!(await call(dispatcher, "workspace_write", ["path": "run.sh", "content": "echo 2\n"])).isError)
        let mode = try #require(
            try FileManager.default.attributesOfItem(atPath: root + "/run.sh")[.posixPermissions] as? Int)
        #expect(mode == 0o755)
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: root)).contains { $0.hasPrefix(".ohm-write-") })

        for path in [".git/hooks/pre-commit", ".git/HEAD", "src/.ssh/authorized_keys"] {
            let reply = await call(dispatcher, "workspace_write", ["path": path, "content": "x"])
            #expect(reply.isError && errorText(reply).contains("Refusing"), "\(path)")
        }
        #expect(!FileManager.default.fileExists(atPath: root + "/.git/hooks"))
    }

    @Test("setPreboundWorkspace binds only folders approved on this Mac that pass the path policy, and pins them")
    func preboundValidation() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let approved = try box.folder("Projects/approved")
        let unapproved = try box.folder("Projects/remote-sent")
        let ssh = try box.folder(".ssh")
        let library = try box.folder("Library/app")
        for path in [approved, ssh, library, canonical(box.home.path)] { box.store.approve(path) }
        let service = box.service()

        #expect(await service.setPreboundWorkspace(approved)?.path == approved)
        #expect(await service.isWriteAuthorized)
        #expect(await service.boundWorkspaceIdentity != nil)
        for path in [unapproved, ssh, library, "~", "/", "/private/etc", "/tmp/missing-\(UUID())", ""] {
            await service.setPreboundWorkspace(approved)
            #expect(await service.setPreboundWorkspace(path) == nil, "\(path)")
            let (url, authorized) = (await service.boundWorkspaceURL, await service.isWriteAuthorized)
            #expect(url == nil && !authorized, "\(path)")
        }
        #expect(await service.setPreboundWorkspace(nil) == nil)

        // A bound folder swapped for another at the same path fails closed and unbinds.
        let dispatcher = AgentToolDispatcher(workspaceService: service)
        await service.setPreboundWorkspace(approved)
        try FileManager.default.moveItem(atPath: approved, toPath: approved + "-moved")
        try FileManager.default.createDirectory(atPath: approved, withIntermediateDirectories: false)
        let swapped = await call(dispatcher, "workspace_write", ["path": "a.txt", "content": "x"])
        #expect(swapped.isError && errorText(swapped) == WorkspaceError.workspaceReplaced(approved).description)
        #expect(await service.boundWorkspaceURL == nil)
        #expect(!FileManager.default.fileExists(atPath: approved + "/a.txt"))
    }

    @Test("workspace_locate refuses escaping filename probes and never trusts a symlinked .git")
    func locateProbeConfinement() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let config = "[remote \"origin\"]\n\turl = git@github.com:acme/widget.git\n"
        let real = try box.folder(
            "Projects/widget", files: [".git/HEAD": "ref: refs/heads/main\n", ".git/config": config])
        let evil = try box.folder("Projects/evil", files: ["notes.txt": "x"])
        try FileManager.default.createSymbolicLink(atPath: evil + "/.git", withDestinationPath: real + "/.git")
        let trap = try box.folder("Projects/trap", files: [".git/HEAD": "ref: refs/heads/main\n"])
        try FileManager.default.createSymbolicLink(
            atPath: trap + "/.git/config", withDestinationPath: real + "/.git/config")
        try box.folder("Secret", files: ["Package.swift": "x"])
        try FileManager.default.createSymbolicLink(
            atPath: evil + "/Package.swift", withDestinationPath: canonical(box.home.path) + "/Secret/Package.swift")
        let service = box.service()
        let context = AgentPolicyContext()

        for filename in ["../Secret/Package.swift", "/etc/hosts", "~/Secret/Package.swift", "a/../../x"] {
            await #expect(throws: WorkspaceError.self, "\(filename)") {
                try await service.locate(
                    query: nil, explicitPath: nil, gitRemote: nil, branch: nil, filename: filename, context: context)
            }
        }
        let byRemote = try await service.locate(
            query: nil, explicitPath: nil, gitRemote: "github.com/acme/widget", branch: nil, filename: nil,
            context: context)
        #expect(byRemote.candidates.map(\.path) == [real])
        let trapInfo = await service.gitInfo(at: trap)
        #expect(trapInfo.hasGit && trapInfo.branch == "main" && trapInfo.remote == nil)
        #expect(await !service.gitInfo(at: evil).hasGit)
        let byFile = try await service.locate(
            query: nil, explicitPath: nil, gitRemote: nil, branch: nil, filename: "Package.swift", context: context)
        #expect(!byFile.candidates.contains { $0.path == evil }, "a symlinked probe file never matches")
    }

    @Test("A lookup that finds nothing unbinds the thread and blocks workspace_create until the user chooses")
    func unresolvedExistingLookup() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let previous = try box.folder("Projects/previous")
        let mine = try box.folder("Desktop/mine")
        box.store.approve(previous)
        let service = box.service()
        let dispatcher = AgentToolDispatcher(workspaceService: service)
        await service.setPreboundWorkspace(previous)

        let miss = await call(dispatcher, "workspace_locate", ["query": "zzz-no-such-project"])
        #expect(miss.json["boundPath"] == nil && miss.json["unresolvedExistingLookup"] as? Bool == true)
        let (url, authorized) = (await service.boundWorkspaceURL, await service.isWriteAuthorized)
        #expect(url == nil && !authorized)
        let created = await call(dispatcher, "workspace_create", ["name": "zzz-no-such-project"])
        #expect(created.isError && errorText(created) == WorkspaceError.existingProjectNotFound.description)
        #expect(!FileManager.default.fileExists(atPath: box.projects.path))

        // A write now asks the user to choose rather than landing in the stale folder.
        let asked = Recorder()
        let denied = await call(
            dispatcher, "workspace_write", ["path": "a.txt", "content": "x"],
            policy(asked, answer: WorkspaceApprovalDecision(allowed: false)))
        #expect(denied.isError && !FileManager.default.fileExists(atPath: previous + "/a.txt"))
        #expect(await asked.requests.map(\.kind) == [.chooseFolder])

        // chooseFolderIfMissing asks right away and binds the folder the user picks.
        let chooser = Recorder()
        let chosen = await call(
            dispatcher, "workspace_locate", ["query": "zzz-no-such-project", "chooseFolderIfMissing": true],
            policy(chooser, answer: WorkspaceApprovalDecision(allowed: true, chosenWorkspacePath: mine)))
        #expect(
            chosen.json["boundPath"] as? String == mine && chosen.json["unresolvedExistingLookup"] as? Bool == false)
        #expect(await chooser.requests.map(\.toolName) == ["workspace_locate"])
        #expect(await chooser.bindings == [WorkspaceBindingEvent(path: mine, created: false)])
        #expect(!(await call(dispatcher, "workspace_create", ["name": "fresh"])).isError)

        // An approval answered after the request was cancelled binds nothing.
        await service.setPreboundWorkspace(nil)
        let slow: AgentPolicyContext = AgentPolicyContext(workspaceApprovalHandler: { _ in
            try? await Task.sleep(for: .seconds(5))
            return WorkspaceApprovalDecision(allowed: true, chosenWorkspacePath: previous)
        })
        let task = Task {
            try await service.write(
                path: "late.txt", content: "x", oldText: nil, newText: nil, candidatePath: nil, expectedSha256: nil,
                context: slow)
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: WorkspaceError.cancelled) { try await task.value }
        #expect(await service.boundWorkspaceURL == nil)
        #expect(!FileManager.default.fileExists(atPath: previous + "/late.txt"))
    }

    @Test("Private Space blocks every workspace tool before it touches disk")
    func privateSpaceBlocked() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Projects/app", files: ["a.txt": "x"])
        let dispatcher = box.dispatcher()
        let recorder = Recorder()
        let context = policy(recorder, isPrivateSpace: true, answer: WorkspaceApprovalDecision(allowed: true))
        let calls: [(String, [String: Any])] = [
            ("workspace_create", ["name": "p"]), ("workspace_locate", ["query": "app"]),
            ("workspace_list", ["candidatePath": root]), ("workspace_read", ["path": "a.txt", "candidatePath": root]),
            ("workspace_write", ["path": "b.txt", "content": "y", "candidatePath": root]),
            ("workspace_run", ["command": "touch c.txt", "candidatePath": root]),
        ]
        for (name, args) in calls {
            let reply = await call(dispatcher, name, args, context)
            #expect(reply.isError && errorText(reply) == "\(AgentDispatchError.privateSpaceReadBlocked)", "\(name)")
        }
        #expect(await recorder.requests.isEmpty)
        #expect(await recorder.bindings.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root) == ["a.txt"])
        #expect(!FileManager.default.fileExists(atPath: box.projects.path))
    }

    @Test("External MCP sockets never list or run workspace tools")
    func externalExclusionAskInclusion() async throws {
        #expect(AgentToolCatalog.mcpToolNames.isDisjoint(with: AgentToolCatalog.workspaceToolNames))
        #expect(AgentToolCatalog.askMCPToolNames.isDisjoint(with: AgentToolCatalog.workspaceToolNames))
        #expect(AgentToolCatalog.mcpToolNames.isDisjoint(with: AgentToolCatalog.orchestrationToolNames))
        #expect(
            AgentToolCatalog.askMCPToolNames
                == AgentToolCatalog.mcpToolNames.union(AgentToolCatalog.orchestrationToolNames)
                .union(AgentToolCatalog.selfHealToolNames)
                .union([AgentToolCatalog.askQuestionToolName, AgentToolCatalog.visualsGuideToolName])
        )
        #expect(Set(AgentToolCatalog.workspaceTools.map(\.name)) == AgentToolCatalog.workspaceToolNames)

        let box = try Sandbox()
        defer { box.remove() }
        func serve(allowWorkspaceTools: Bool) async throws -> (names: Set<String>, call: [String: Any]) {
            let socket = box.root.appendingPathComponent(allowWorkspaceTools ? "ask/mcp.sock" : "ext/mcp.sock")
            let server = OhmUnixMCPServer(
                socketURL: socket, dispatcher: box.dispatcher(),
                allowWorkspaceTools: allowWorkspaceTools)
            try await server.start()
            defer { Task { await server.stop() } }
            let fd = try #require(OhmMCPStdioBridge.connectUnixSocket(path: socket.path))
            defer { close(fd) }
            func rpc(_ object: [String: Any]) async throws -> [String: Any] {
                var data = try JSONSerialization.data(withJSONObject: object)
                data.append(0x0A)
                _ = OhmMCPStdioBridge.writeAll(fd: fd, data: data)
                let line = try #require(await readLineOffPool(fd))
                return try #require(OhmJSON.parseObject(line))
            }
            _ = try await rpc([
                "jsonrpc": "2.0", "id": 0, "method": "ohm_auth", "params": ["nonce": await server.sessionNonce],
            ])
            let list = try await rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
            let tools = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
            let reply = try await rpc([
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": ["name": "workspace_locate", "arguments": ["query": "nothing"]],
            ])
            return (Set(tools.compactMap { $0["name"] as? String }), reply)
        }

        let external = try await serve(allowWorkspaceTools: false)
        #expect(external.names == AgentToolCatalog.eagerToolNames.intersection(AgentToolCatalog.mcpToolNames))
        #expect(external.names.isDisjoint(with: AgentToolCatalog.orchestrationToolNames))
        #expect((external.call["error"] as? [String: Any])?["message"] as? String == "Tool not found: workspace_locate")
        let ask = try await serve(allowWorkspaceTools: true)
        #expect(ask.names == AgentToolCatalog.eagerToolNames)
        #expect(ask.names.contains("browser_login"))
        #expect(ask.names.subtracting(external.names) == ["delegate_task", "orchestrator_capabilities", "task_status"])
        #expect((ask.call["error"] as? [String: Any])?["message"] as? String == "Tool not found: workspace_locate")
    }

    @Test("`ohm mcp` lists exactly the tools its socket accepts, and only external tools while Ohm is closed")
    func stdioBridgeMirrorsSocketToolList() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        func bridgeToolNames(socket: String, server: OhmUnixMCPServer?) async throws -> Set<String> {
            if let server { try await server.start() }
            defer { if let server { Task { await server.stop() } } }
            let bridge = StdioHarness(
                options: .init(socketPath: socket, socketIsExplicit: true, nonce: await server?.sessionNonce))
            let reply = try await bridge.request(1, "tools/list")
            _ = await bridge.finish()
            let tools = ((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
            return Set(tools.compactMap { $0["name"] as? String })
        }
        for allow in [false, true] {
            let socket = box.root.appendingPathComponent(allow ? "ask/mcp.sock" : "ext/mcp.sock").path
            let server = OhmUnixMCPServer(
                socketURL: URL(fileURLWithPath: socket), dispatcher: box.dispatcher(),
                allowWorkspaceTools: allow)
            let names = try await bridgeToolNames(socket: socket, server: server)
            let allowed = allow ? AgentToolCatalog.askMCPToolNames : AgentToolCatalog.mcpToolNames
            #expect(names == AgentToolCatalog.eagerToolNames.intersection(allowed), "\(allow)")
        }
        let closed = try await bridgeToolNames(socket: box.root.appendingPathComponent("none.sock").path, server: nil)
        #expect(closed == AgentToolCatalog.eagerToolNames.intersection(AgentToolCatalog.mcpToolNames))
    }

    @Test(
        "Harnesses launch in the chat's folder in every mode, and from the neutral temp folder without one"
    )
    func neutralLaunchDirectory() async throws {
        let neutral = FileManager.default.temporaryDirectory
        let repo = URL(fileURLWithPath: "/tmp/ohm-repo", isDirectory: true)
        let unbound = HarnessRequest(prompt: "Go", permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock")
        #expect(unbound.effectivePermissionMode == .guardMode && unbound.spawnDirectory == neutral)
        #expect(
            !ClaudeCodeHarness.buildArguments(executablePath: "claude", request: unbound, mcpConfigPath: "/tmp/m.json")
                .contains("bypassPermissions"))
        #expect(
            !CodexHarness.buildArguments(executablePath: "codex", request: unbound).contains(
                "--dangerously-bypass-approvals-and-sandbox"))
        let codexArgs = CodexHarness.buildArguments(executablePath: "codex", request: unbound)
        #expect(codexArgs.contains(#"mcp_servers.ohm.tools.device.approval_mode="approve""#))
        #expect(!codexArgs.contains(#"mcp_servers.ohm.tools.workspace_write.approval_mode="approve""#))
        let bound = HarnessRequest(
            prompt: "Go", workingDirectory: repo, permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock")
        #expect(bound.effectivePermissionMode == .fullAccess && bound.spawnDirectory == repo)
        #expect(HarnessRequest(prompt: "Go", permissionMode: .fullAccess).spawnDirectory == neutral)
        #expect(HarnessRequest(prompt: "Go", workingDirectory: repo).spawnDirectory == neutral)

        // Read only works in the folder, without what changes it.
        let readOnly = HarnessRequest(
            prompt: "Go", workingDirectory: repo, policyContext: AgentPolicyContext(trustDialMode: .look),
            permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock")
        #expect(readOnly.effectivePermissionMode == .readFolder && readOnly.spawnDirectory == repo)
        #expect(
            !ClaudeCodeHarness.buildArguments(executablePath: "claude", request: readOnly, mcpConfigPath: "/tmp/m.json")
                .contains("bypassPermissions"))
        #expect(
            !CodexHarness.buildArguments(executablePath: "codex", request: readOnly).contains(
                "--dangerously-bypass-approvals-and-sandbox"))

        // Full Access without a bound folder is Guard even with no MCP attached: no unscoped bypass flags.
        let unboundNoMCP = HarnessRequest(prompt: "Go", permissionMode: .fullAccess)
        #expect(unboundNoMCP.effectivePermissionMode == .guardMode)
        #expect(
            !ClaudeCodeHarness.buildArguments(executablePath: "claude", request: unboundNoMCP, mcpConfigPath: nil)
                .contains("bypassPermissions"))
        #expect(
            !CodexHarness.buildArguments(executablePath: "codex", request: unboundNoMCP).contains(
                "--dangerously-bypass-approvals-and-sandbox"))

        // A child given a folder that doesn't exist fails to spawn instead of running in Ohm's own folder.
        let missing = URL(fileURLWithPath: "/tmp/ohm-missing-\(UUID().uuidString)", isDirectory: true)
        guard
            case .failure = SubprocessLifecycle.spawnChild(
                arguments: ["/bin/pwd"], environment: [:], workingDirectory: missing)
        else {
            Issue.record("spawned in a missing folder")
            return
        }

        // An ACP agent with no bound folder runs from the temp folder, never Ohm's own working directory.
        let box = try Sandbox()
        defer { box.remove() }
        let script = box.root.appendingPathComponent("acp.py")
        try """
        import json, os, sys
        for raw in sys.stdin:
            req = json.loads(raw)
            rid, method = req.get("id"), req.get("method")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "session/new":
                cwd = req["params"]["cwd"]
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "s"}}), flush=True)
            elif method == "session/prompt":
                text = cwd + "|" + os.getcwd()
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": text}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        let harness = ACPHarness(
            executablePath: "/usr/bin/python3", arguments: [script.path], displayName: "CwdACP", idleTimeoutSeconds: 10,
            guardSetup: ACPGuard())
        var final: String?
        for await event in await harness.start(request: HarnessRequest(prompt: "where", permissionMode: .fullAccess)) {
            if case .completed(let text) = event { final = text }
        }
        await harness.stop()
        #expect(final == "\(neutral.path)|\(canonical(neutral.path))")
    }

    @Test(
        "Case-insensitive .git guard, Seatbelt .git deny, unlocated read block, read-before-overwrite, and detached child safety"
    )
    func pass2SecurityHardening() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let app = try box.folder(
            "Projects/demo",
            files: [
                "existing.txt": "v1", ".env": "SECRET=1", ".git/config": "[core]\n",
                ".git/hooks/pre-commit": "#!/bin/sh\n",
            ])
        let unlocated = try box.folder("Unlocated/other", files: ["note.txt": "private"])
        let service = box.service()

        // Unlocated arbitrary candidatePath is refused by workspace_read and workspace_list.
        await #expect(throws: WorkspaceError.sensitiveLocation(unlocated)) {
            _ = try await service.read(path: "note.txt", candidatePath: unlocated, startLine: nil, endLine: nil)
        }
        await #expect(throws: WorkspaceError.sensitiveLocation(unlocated)) {
            _ = try await service.list(path: nil, candidatePath: unlocated, maxEntries: nil)
        }

        // Located but unapproved candidate allows normal reads while refusing `.env`.
        let located = try await service.locate(
            query: "demo", explicitPath: nil, gitRemote: nil, branch: nil, filename: nil, context: AgentPolicyContext())
        #expect(located.candidates.contains { $0.path == app })
        await #expect(throws: WorkspaceError.sensitiveLocation(".env")) {
            _ = try await service.read(path: ".env", candidatePath: app, startLine: nil, endLine: nil)
        }

        // Bind with approval, then verify case-insensitive `.GIT` write block and read-before-overwrite.
        let recorder = Recorder()
        let allowPolicy = policy(recorder, answer: WorkspaceApprovalDecision(allowed: true))
        await #expect(throws: WorkspaceError.sensitiveLocation(".GIT/hooks/pre-commit")) {
            _ = try await service.write(
                path: ".GIT/hooks/pre-commit", content: "pwn", oldText: nil, newText: nil, candidatePath: app,
                expectedSha256: nil, context: allowPolicy)
        }
        await #expect(throws: WorkspaceError.readBeforeOverwrite("existing.txt")) {
            _ = try await service.write(
                path: "existing.txt", content: "v2", oldText: nil, newText: nil, candidatePath: app,
                expectedSha256: nil, context: allowPolicy)
        }

        // Seatbelt denies writing `.git/hooks`, `.git/config`, `.git/commondir`, and renaming `.git`.
        let hookWrite = try await service.run(
            command: "echo bad > .git/hooks/pre-commit 2>&1; echo $?", candidatePath: app, timeoutSeconds: 10,
            context: allowPolicy)
        #expect(hookWrite.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "0")
        let configWrite = try await service.run(
            command: "echo bad >> .git/config 2>&1; echo $?", candidatePath: app, timeoutSeconds: 10,
            context: allowPolicy)
        #expect(configWrite.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "0")
        let renameGit = try await service.run(
            command: "mv .git .gitx 2>&1; echo $?", candidatePath: app, timeoutSeconds: 10,
            context: allowPolicy)
        #expect(renameGit.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "0")
        let commondirWrite = try await service.run(
            command: "echo evil > .git/commondir 2>&1; echo $?", candidatePath: app, timeoutSeconds: 10,
            context: allowPolicy)
        #expect(commondirWrite.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "0")

        // A child that calls setpgrp and keeps stdout open does not hang workspace_run past return.
        let start = Date()
        let detached = try await service.run(
            command: "/usr/bin/perl -e 'if (fork() == 0) { setpgrp(0,0); sleep 5; exit 0; } print \"ok\\n\"'",
            candidatePath: app, timeoutSeconds: 5, context: allowPolicy)
        #expect(detached.exitCode == 0)
        #expect(Date().timeIntervalSince(start) < 2.5)
    }

    @Test("workspace_run kills backgrounded descendants in the process group on normal exit")
    func sandboxedRunKillsDescendantsOnExit() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Projects/app")
        box.store.approve(root)
        let dispatcher = box.dispatcher()
        await dispatcher.workspaceService.setPreboundWorkspace(root)

        let run = await call(dispatcher, "workspace_run", ["command": "(sleep 0.3; echo leaked > leak.txt) & echo ok"])
        #expect(!run.isError)
        #expect(run.json["exitCode"] as? Int == 0)
        #expect((run.json["stdout"] as? String ?? "").contains("ok"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: root + "/leak.txt"))
    }

    @Test("workspace_write refuses full overwrite after truncated default read while oldText edit still works")
    func writeRefusesOverwriteAfterTruncatedRead() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let line = String(repeating: "a", count: 99) + "\n"
        let original = "MARKER_START\n" + String(repeating: line, count: 550) + "MARKER_END\n"
        #expect(original.utf8.count > OhmWorkspaceService.maxDefaultReadBytes)
        let root = try box.folder("Projects/app", files: ["large.txt": original])
        box.store.approve(root)
        let dispatcher = box.dispatcher()
        await dispatcher.workspaceService.setPreboundWorkspace(root)

        let read = await call(dispatcher, "workspace_read", ["path": "large.txt"])
        #expect(read.json["truncated"] as? Bool == true)
        let snapshot = try #require(await dispatcher.workspaceService.fileSnapshots[root + "/large.txt"])
        #expect(!snapshot.isComplete)

        let overwrite = await call(dispatcher, "workspace_write", ["path": "large.txt", "content": "short"])
        #expect(overwrite.isError)
        #expect(errorText(overwrite) == WorkspaceError.partialReadBeforeOverwrite("large.txt").description)
        #expect(try String(contentsOfFile: root + "/large.txt", encoding: .utf8) == original)

        let edited = await call(
            dispatcher, "workspace_write",
            ["path": "large.txt", "oldText": "MARKER_START", "newText": "MARKER_UPDATED"])
        #expect(!edited.isError)
        let afterEdit = try String(contentsOfFile: root + "/large.txt", encoding: .utf8)
        #expect(afterEdit.hasPrefix("MARKER_UPDATED\n") && afterEdit.hasSuffix("MARKER_END\n"))

        let overwriteAfterEdit = await call(dispatcher, "workspace_write", ["path": "large.txt", "content": "short"])
        #expect(overwriteAfterEdit.isError)
        #expect(errorText(overwriteAfterEdit) == WorkspaceError.partialReadBeforeOverwrite("large.txt").description)
    }
}
