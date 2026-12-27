import OhmAgentRuntime
import XCTest

@testable import Ohm

final class OrbitAskGitModelTests: XCTestCase {
    // MARK: - Reading

    func testWorktreeListTellsTheMainLinkedAndDetachedCheckoutsApart() {
        let output = """
            worktree /src/ohm
            HEAD 0123456789abcdef0123456789abcdef01234567
            branch refs/heads/main

            worktree /work/fix it
            HEAD 89abcdef0123456789abcdef0123456789abcdef
            branch refs/heads/ohm/fix-it
            locked in use

            worktree /work/look
            HEAD fedcba9876543210fedcba9876543210fedcba98
            detached
            prunable gitdir file points to non-existent location

            """
        let list = GitWorktree.list(from: output, current: "/work/fix it")
        XCTAssertEqual(list.map(\.path), ["/src/ohm", "/work/fix it", "/work/look"])
        XCTAssertEqual(list.map(\.name), ["main", "ohm/fix-it", "fedcba98"])
        XCTAssertEqual(list.map(\.isMain), [true, false, false])
        XCTAssertEqual(list.map(\.isCurrent), [false, true, false])
        XCTAssertEqual(list.map(\.isDetached), [false, false, true])
        XCTAssertEqual(list.map(\.isLocked), [false, true, false])
        XCTAssertEqual(list.map(\.isMissing), [false, false, true])
    }

    func testOnlyACheckoutNothingIsLostWithCanBeRemoved() {
        var worktree = GitWorktree(path: "/work/a", branch: "a")
        XCTAssertTrue(worktree.canRemove(changes: 0))
        XCTAssertFalse(worktree.canRemove(changes: 2))
        // Not counted yet.
        XCTAssertFalse(worktree.canRemove(changes: nil))
        worktree.isLocked = true
        XCTAssertFalse(worktree.canRemove(changes: 0))
        XCTAssertFalse(GitWorktree(path: "/work/a", isCurrent: true).canRemove(changes: 0))
        XCTAssertFalse(GitWorktree(path: "/work/a", isMain: true).canRemove(changes: 0))
    }

    func testStatusAndCountsDescribeEachFile() {
        let status =
            "## feature...origin/feature [ahead 2, behind 1]\0M  a.swift\0 M with space.txt\0R  new.md\0old.md\0"
            + "MD gone.txt\0UU both.txt\0?? app/[id].tsx\0"
        var snapshot = GitSnapshot(status: Data(status.utf8))
        snapshot.count(Data("3\t1\ta.swift\0-\t-\twith space.txt\05\t0\t\0old.md\0new.md\0".utf8))
        XCTAssertEqual(snapshot.branch, "feature")
        XCTAssertEqual([snapshot.ahead, snapshot.behind], [2, 1])
        XCTAssertEqual(
            snapshot.files.map(\.path), ["a.swift", "with space.txt", "new.md", "gone.txt", "both.txt", "app/[id].tsx"])
        XCTAssertEqual(String(snapshot.files.map(\.status.letter)), "MMRDU?")
        XCTAssertEqual(snapshot.files.map(\.isStaged), [true, false, true, true, false, false])
        XCTAssertEqual(snapshot.files.map(\.isWhollyStaged), [true, false, true, false, false, false])
        XCTAssertEqual(snapshot.files[2].oldPath, "old.md")
        XCTAssertNil(snapshot.files[1].additions)
        XCTAssertEqual([snapshot.additions, snapshot.deletions], [8, 1])
    }

    func testStatusNamesTheBranchBeforeAnyCommitAndNoneWhenDetached() {
        XCTAssertEqual(GitSnapshot(status: Data("## No commits yet on main\0".utf8)).branch, "main")
        XCTAssertEqual(GitSnapshot(status: Data("## v1.2\0".utf8)).branch, "v1.2")
        XCTAssertNil(GitSnapshot(status: Data("## HEAD (no branch)\0".utf8)).branch)
        // Cut in the middle of a name, which isn't one then.
        XCTAssertEqual(GitSnapshot(status: Data("## main\0 M a\0 M b".utf8), isCut: true).files.map(\.path), ["a"])
    }

    func testDiffNumbersItsLinesAndKeepsThoseThatLookLikeHeaders() {
        let patch = [
            "diff --git a/f b/f", "--- a/f", "+++ b/f", "@@ -3,3 +3,3 @@ func a()", " same\r", "--- comment",
            "+++ plus", " end", "@@ -20 +20,2 @@", "-last", "+last", "+more", "\\ No newline at end of file", "",
        ].joined(separator: "\n")
        let diff = GitFileDiff(patch: Data(patch.utf8))
        XCTAssertEqual(diff.hunks.map(\.oldStart), [3, 20])
        XCTAssertEqual(
            diff.lines.map(\.kind),
            [.hunkHeader, .context, .removed, .added, .context, .hunkHeader, .removed, .added, .added, .note])
        XCTAssertEqual(diff.lines.map(\.old), [nil, 3, 4, nil, 5, nil, 20, nil, nil, nil])
        XCTAssertEqual(diff.lines.map(\.new), [nil, 3, nil, 4, 5, nil, nil, 20, 21, nil])
        XCTAssertEqual(diff.lines[1].text, "same")
        XCTAssertEqual(diff.lines[2].text, "-- comment")
        XCTAssertTrue(GitFileDiff(patch: Data("Binary files a/x and b/x differ\n".utf8)).isBinary)
    }

    func testPullRequestReadsItsStandingChecksAndRemarks() throws {
        let json = """
            {"number":88,"title":"Fix it","url":"https://github.com/o/r/pull/88","state":"OPEN","isDraft":true,
             "reviewDecision":"CHANGES_REQUESTED","headRefName":"fix","baseRefName":"main","additions":42,
             "deletions":11,"changedFiles":3,
             "statusCheckRollup":[
              {"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"SUCCESS"},
              {"__typename":"StatusContext","context":"build","state":"FAILURE","targetUrl":"https://ci/1"}],
             "reviews":[{"id":"r","author":{"login":"ann"},"state":"CHANGES_REQUESTED","body":"No",
              "submittedAt":"2026-12-01T10:00:00Z"},{"id":"e","author":{"login":"bob"},"state":"COMMENTED","body":""}],
             "comments":[{"id":"c","author":{"login":"bot"},"body":"<!-- x -->Hi","createdAt":"2026-12-02T10:00:00Z"}]}
            """
        let request = try JSONDecoder().decode(GitPullRequest.self, from: Data(json.utf8))
        XCTAssertEqual(request.standing, .draft)
        XCTAssertEqual(request.decision, .changesRequested)
        XCTAssertEqual(request.checksTone, .danger)
        XCTAssertEqual(request.checks.map(\.displayName), ["build", "lint"])
        XCTAssertEqual(request.remarks.map(\.id), ["c", "r"])
        XCTAssertEqual(request.remarks.first?.text, "Hi")
    }

    // MARK: - A Real Repository

    func testARealRepositoryIsReadStagedAndGivenAWorktree() async throws {
        let top = FileManager.default.temporaryDirectory.appending(path: "ohm-git-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: top) }
        let folder = top.appending(path: "repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let outside = await GitRepository(containing: folder.path)
        XCTAssertNil(outside)

        let git = GitCommand.git(in: folder.path)
        func write(_ text: String, to name: String) throws {
            try Data(text.utf8).write(to: folder.appending(path: name))
        }
        try await git("init", "--quiet", "--initial-branch=main")
        try write("one\ntwo\nthree\n", to: "[id].txt")
        let found = await GitRepository(containing: folder.path)
        let repository = try XCTUnwrap(found)
        let unborn = try await repository.snapshot()
        XCTAssertNil(unborn.head)
        try await repository.stage(unborn.files)
        try await repository.unstage(unborn.files)
        try await repository.stage(unborn.files)
        try await git(
            "-c", "user.name=Test", "-c", "user.email=test@localhost", "-c", "commit.gpgSign=false", "commit",
            "--quiet", "-m", "First")

        try write("one\n2\nthree\n", to: "[id].txt")
        try write("new\n", to: "i.txt")
        var snapshot = try await repository.snapshot()
        XCTAssertEqual(snapshot.branch, "main")
        XCTAssertEqual(snapshot.files.map(\.path), ["[id].txt", "i.txt"])
        XCTAssertEqual([snapshot.additions, snapshot.deletions], [2, 1])
        let diff = try await repository.diff(of: snapshot.files[0])
        XCTAssertEqual(diff.lines.filter { $0.kind == .added }.map(\.text), ["2"])
        XCTAssertEqual(diff.lines.filter { $0.kind == .removed }.map(\.old), [2])
        let made = try await repository.diff(of: snapshot.files[1])
        XCTAssertEqual(made.lines.map(\.kind), [.hunkHeader, .added])

        try await repository.stage([snapshot.files[0]])
        snapshot = try await repository.snapshot()
        XCTAssertEqual(snapshot.files.map(\.isWhollyStaged), [true, false])
        try await repository.unstage([snapshot.files[0]])
        snapshot = try await repository.snapshot()
        XCTAssertEqual(snapshot.files.map(\.isStaged), [false, false])

        let worktree = try await repository.addWorktree(
            named: "Try It", from: .head, in: top.appending(path: "worktrees"))
        let place = AgentWorktreeManager.canonicalPath(worktree.path)
        var worktrees = try await repository.worktrees()
        XCTAssertEqual(worktrees.map(\.branch), ["main", worktree.branch])
        XCTAssertEqual(worktrees.map(\.isCurrent), [true, false])
        XCTAssertEqual(worktrees[1].path, place)

        // Git itself keeps a checkout with something in it.
        let stray = URL(filePath: place).appending(path: "stray.txt")
        try Data("x".utf8).write(to: stray)
        let changes = try await GitRepository.changeCount(in: place)
        XCTAssertEqual(changes, 1)
        do {
            try await repository.remove(worktrees[1])
            XCTFail("A checkout with changes was removed")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path))

        try FileManager.default.removeItem(at: stray)
        // Nor does a commit only this folder knows go with it.
        try await GitCommand.git(in: place)("checkout", "--quiet", "--detach")
        try await GitCommand.git(in: place)(
            "-c", "user.name=Test", "-c", "user.email=test@localhost", "-c", "commit.gpgSign=false", "commit",
            "--quiet", "--allow-empty", "-m", "Loose")
        worktrees = try await repository.worktrees()
        do {
            try await repository.remove(worktrees[1])
            XCTFail("A checkout with loose commits was removed")
        } catch { XCTAssertEqual(error as? OrbitAskGitFailure, .commitsWouldBeLost) }

        try await GitCommand.git(in: place)("checkout", "--quiet", worktree.branch)
        worktrees = try await repository.worktrees()
        try await repository.remove(worktrees[1])
        worktrees = try await repository.worktrees()
        XCTAssertEqual(worktrees.map(\.branch), ["main"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: place))
    }

    func testAToolIsFoundInTheFirstFolderThatHasIt() {
        XCTAssertEqual(GitCommand.find("git", in: ["/nowhere", "/usr/bin"]), "/usr/bin/git")
        XCTAssertNil(GitCommand.find("git", in: ["/nowhere"]))
    }

    func testACommandThatTakesTooLongIsStopped() async throws {
        let command = GitCommand(executable: "/bin/sleep", folder: "/")
        do {
            try await command.run(["30"], timeout: .milliseconds(200))
            XCTFail("It was waited for")
        } catch { XCTAssertEqual(error as? GitCommand.Failure, .timedOut) }
    }
}
