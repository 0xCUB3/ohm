import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// Two Macs' home folders and a remote both know, each a real repository in a scratch folder.
private struct TwoMacs {
    let root: URL
    let first: URL
    let second: URL
    var bundle: URL { root.appending(path: "folder.bundle") }

    init() throws {
        root = URL(filePath: OhmWorkspaceService.canonicalPath("/tmp")!).appending(
            path: "ohm-move-\(UUID().uuidString.prefix(8))")
        first = root.appending(path: "first")
        second = root.appending(path: "second")
        for home in [first, second] {
            try FileManager.default.createDirectory(at: home.appending(path: "Code"), withIntermediateDirectories: true)
        }
    }

    /// A checkout on the first Mac with one commit the remote has.
    func project() async throws -> String {
        let folder = first.appending(path: "Code/trip").path
        try await sh("git init -q --bare -b main remote.git && git init -q -b main \(folder)", in: root.path)
        try write(["a.txt": "a\n", "gone.txt": "x\n", ".gitignore": ".env\n", "App/b.txt": "b\n"], in: folder)
        try await sh("git add -A && git commit -qm one && git push -q ../../../remote.git main", in: folder)
        try await sh("git remote add origin https://example.com/me/trip.git", in: folder)
        try await sh("git update-ref refs/remotes/origin/main main", in: folder)
        return folder
    }

    /// The same repository on the second Mac.
    func clone() async throws -> String {
        let folder = second.appending(path: "Code/trip").path
        try await sh("git clone -q \(root.path)/remote.git \(folder)", in: root.path)
        try await sh("git remote set-url origin https://example.com/me/trip.git", in: folder)
        return folder
    }

    /// Work of every kind: a commit no remote has, and staged, changed, new, removed and secret files.
    func work(in folder: String) async throws {
        try write(["a.txt": "a\nmore\n"], in: folder)
        try await sh("git commit -qam two", in: folder)
        try write(["App/b.txt": "staged\n"], in: folder)
        try await sh("git add -A && rm gone.txt", in: folder)
        try write(["App/b.txt": "changed\n", "new folder/ü.txt": "new\n", ".env": "SECRET=1"], in: folder)
    }

    func mover(_ home: URL) -> FolderMover {
        FolderMover(home: home, elsewhere: home.appending(path: "Ohm/Workspaces"))
    }

    /// Moves `folder` from one Mac to the other, asking for everything when it has to.
    func move(_ folder: String, from: URL, to: URL, checkouts: [String] = [], isBusy: Bool = false) async throws
        -> (path: String, moved: MovedFolder, tookAll: Bool)
    {
        for isWhole in [false, true] {
            let id = UUID()
            try? FileManager.default.removeItem(at: bundle)
            let moved = try await mover(from).pack(folder, withWholeHistory: isWhole, id: id, to: bundle)
            do {
                let path = try await mover(to).unpack(
                    moved, id: id, from: bundle, checkouts: checkouts, isBusy: { _ in isBusy })
                await mover(from).keep(moved, in: folder)
                return (path, moved, isWhole)
            } catch FolderMover.Failure.needsWholeHistory where !isWhole { continue }
        }
        throw FolderMover.Failure.needsWholeHistory
    }

    /// Moves `folder` between Macs that first tell each other what they have. `bundles` is how many files went over.
    func negotiate(
        _ folder: String, from: URL, to: URL, checkouts: [String] = [], isBusy: Bool = false
    ) async throws -> (path: String, moved: MovedFolder, bundles: Int) {
        let offer = try #require(await mover(from).offer(folder))
        let terms = await mover(to).terms(for: offer, checkouts: checkouts)
        var bundles = 0
        for isWhole in [false, true] {
            let id = UUID()
            try? FileManager.default.removeItem(at: bundle)
            let moved = try await mover(from).pack(
                folder, withWholeHistory: isWhole, for: terms, offered: offer.tip, id: id, to: bundle)
            #expect(FileManager.default.fileExists(atPath: bundle.path) == (moved.hasBundle != false))
            if moved.hasBundle != false { bundles += 1 }
            do {
                let path = try await mover(to).unpack(
                    moved, id: id, from: bundle, checkouts: checkouts, isBusy: { _ in isBusy })
                await mover(from).keep(moved, in: folder)
                return (path, moved, bundles)
            } catch FolderMover.Failure.needsWholeHistory where !isWhole { continue }
        }
        throw FolderMover.Failure.needsWholeHistory
    }

    /// What git says of `folder`: its branch, its last commit, and every change with its contents.
    func state(_ folder: String) async throws -> String {
        try await sh(
            "git symbolic-ref --short HEAD; git log -1 --format=%H; git status --porcelain; git diff; git diff --cached",
            in: folder)
    }

    func write(_ files: [String: String], in folder: String) throws {
        for (name, text) in files {
            let file = URL(filePath: folder).appending(path: name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    @discardableResult
    func sh(_ command: String, in folder: String) async throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "cd '\(folder)' && \(command)"]
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "A",
            "GIT_AUTHOR_EMAIL": "a@example.com", "GIT_COMMITTER_NAME": "A", "GIT_COMMITTER_EMAIL": "a@example.com",
        ]
        let output = root.appending(path: "output-\(UUID().uuidString)")
        try Data().write(to: output)
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = process.standardOutput
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in done.resume() }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
        let text = try String(contentsOf: output, encoding: .utf8)
        guard process.terminationStatus == 0 else { throw WorkspaceError.io("\(command): \(text)") }
        return text
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite("Moving a chat's folder to another Mac")
struct FolderMoverTests {
    @Test("Work goes into the clean checkout there exactly as it was, and comes back into the one it left")
    func thereAndBack() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        try await macs.work(in: own)
        let before = try await macs.state(own)

        let there = try await macs.move(own + "/App", from: macs.first, to: macs.second)
        #expect(there.path == other + "/App" && !there.tookAll)
        #expect(there.moved.leftBehind == [".env"])
        #expect(!FileManager.default.fileExists(atPath: other + "/.env"))
        #expect(try await macs.state(other) == before)
        #expect(try await macs.state(own) == before)
        #expect(try await macs.sh("git for-each-ref refs/ohm", in: other).isEmpty)

        try await macs.sh("git add -A && git commit -qm three && rm a.txt", in: other)
        try macs.write(["later.txt": "later\n"], in: other)
        let after = try await macs.state(other)
        let back = try await macs.move(other, from: macs.second, to: macs.first)
        #expect(back.path == own)
        #expect(try await macs.state(own) == after)
        #expect(try String(contentsOfFile: own + "/.env", encoding: .utf8) == "SECRET=1")
    }

    @Test("A checkout with work of its own, or an agent in it, is left alone for a worktree beside it")
    func besideOtherWork() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        try await macs.work(in: own)
        let busy = try await macs.move(own, from: macs.first, to: macs.second, isBusy: true)
        #expect(busy.path == macs.second.path + "/Ohm/Workspaces/trip-main-moved")

        try macs.write(["mine.txt": "mine\n"], in: other)
        try await macs.sh("git add -A && git commit -qm mine", in: other)
        let theirs = try await macs.state(other)
        let beside = try await macs.move(own, from: macs.first, to: macs.second)
        #expect(beside.path == macs.second.path + "/Ohm/Workspaces/trip-main-moved-2")
        #expect(try await macs.state(other) == theirs)
        #expect(
            try await macs.state(beside.path).replacing("main-moved-2\n", with: "main\n") == macs.state(own))
    }

    @Test("A Mac without the repository gets all of it, in the same place")
    func wholeHistory() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        try await macs.work(in: own)
        let moved = try await macs.move(own, from: macs.first, to: macs.second)
        #expect(moved.tookAll && moved.path == macs.second.path + "/Code/trip")
        #expect(try await macs.state(moved.path) == macs.state(own))
        #expect(try await macs.sh("git log --format=%s", in: moved.path) == "two\none\n")
        #expect(try await macs.sh("git remote get-url origin", in: moved.path) == "https://example.com/me/trip.git\n")
    }

    @Test("A repository without a remote comes back into the folder it left, and leaves nothing of the move there")
    func noRemote() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        try await macs.sh("git remote remove origin", in: own)
        try await macs.work(in: own)
        let there = try await macs.move(own, from: macs.first, to: macs.second)
        #expect(there.path == macs.second.path + "/Code/trip")
        #expect(try await macs.sh("git for-each-ref refs/ohm", in: there.path).isEmpty)
        try await macs.write(["later.txt": "later\n"], in: there.path)
        let after = try await macs.state(there.path)
        let back = try await macs.move(there.path, from: macs.second, to: macs.first)
        #expect(back.path == own)
        #expect(try await macs.state(own) == after)
    }

    @Test("A folder without Git arrives as files alone, never over another, and without what is made again or secret")
    func plainFolder() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = macs.first.path + "/Code/notes"
        try macs.write(["one.md": "1", "in/two.md": "2", ".env": "S", "node_modules/x/i.js": "x"], in: own)
        for place in ["/Code/notes", "/Ohm/Workspaces/notes"] {
            let moved = try await macs.move(own, from: macs.first, to: macs.second)
            #expect(moved.path == macs.second.path + place && moved.moved.leftBehind == [".env"])
            #expect(try await macs.sh("find . -type f | sort", in: moved.path) == "./in/two.md\n./one.md\n")
        }
        try await macs.sh("git init -q inner && cd inner && git commit -q --allow-empty -m x", in: own)
        await #expect(throws: FolderMover.Failure.self) {
            try await macs.move(own, from: macs.first, to: macs.second)
        }
    }

    @Test("Half a merge stays put, and a bundle that isn't the one described leaves nothing behind")
    func refusals() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        try await macs.work(in: own)
        let id = UUID()
        var moved = try await macs.mover(macs.first).pack(own, withWholeHistory: false, id: id, to: macs.bundle)
        moved.snapshot = moved.checkout?.tip ?? ""
        let theirs = try await macs.state(other)
        await #expect(throws: FolderMover.Failure.self) {
            try await macs.mover(macs.second).unpack(moved, id: id, from: macs.bundle, checkouts: [])
        }
        #expect(try await macs.state(other) == theirs)
        #expect(try await macs.sh("git for-each-ref refs/ohm", in: other).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: macs.second.path + "/Ohm"))

        try await macs.sh(
            "git stash -qu && git checkout -qb side HEAD~1 && echo z > a.txt && git commit -qam z", in: own)
        try await macs.sh("git merge main || true", in: own)
        await #expect(throws: FolderMover.Failure.self) {
            try await macs.move(own, from: macs.first, to: macs.second)
        }
    }

    @Test("A clean checkout moves without a bundle, a snapshot or a trace, into the checkout or a worktree there")
    func cleanCheckout() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        let before = try await macs.state(own)
        let objects = try await macs.sh("git count-objects", in: own)

        let there = try await macs.negotiate(own + "/App", from: macs.first, to: macs.second)
        #expect(there.path == other + "/App" && there.bundles == 0)
        #expect(there.moved.snapshot == there.moved.checkout?.tip)
        #expect(try await macs.state(other) == before)
        #expect(try await macs.sh("git count-objects", in: own) == objects)

        // A Mac that gives no terms expects a bundle with a snapshot on top.
        let older = try await macs.move(own, from: macs.first, to: macs.second)
        #expect(older.path == other && older.moved.hasBundle == nil)
        #expect(older.moved.snapshot != older.moved.checkout?.tip)
        #expect(try await macs.state(other) == before)

        let beside = try await macs.negotiate(own, from: macs.first, to: macs.second, isBusy: true)
        #expect(beside.path == macs.second.path + "/Ohm/Workspaces/trip-main-moved" && beside.bundles == 0)
        #expect(try await macs.state(beside.path).replacing("main-moved\n", with: "main\n") == before)
        // It goes home under its own name, into the checkout it left.
        try await macs.sh("echo b >> a.txt && git commit -qam three", in: beside.path)
        let back = try await macs.negotiate(beside.path, from: macs.second, to: macs.first, checkouts: [own])
        #expect(back.path == own && back.bundles == 1)
        #expect(try await macs.sh("git log -1 --format=%s", in: own) == "three\n")
    }

    @Test("A Mac behind the remote gets what it lacks from there, or else from the other Mac")
    func behindTheRemote() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        try await macs.sh("echo b >> a.txt && git commit -qam two && git push -q ../../../remote.git main", in: own)
        try await macs.sh("git update-ref refs/remotes/origin/main main", in: own)
        // Nobody answers at the address both have, so all of it comes along after all.
        try await macs.sh("git config http.proxy http://127.0.0.1:1", in: other)
        let sent = try await macs.negotiate(own, from: macs.first, to: macs.second)
        #expect(sent.path == other && sent.bundles == 1 && sent.moved.checkout?.isPartial == false)
        #expect(try await macs.state(other) == macs.state(own))

        // With the remote in reach, the next one comes from there.
        try await macs.sh("echo c >> a.txt && git commit -qam three && git push -q ../../../remote.git main", in: own)
        try await macs.sh("git update-ref refs/remotes/origin/main main", in: own)
        let (id, mover) = (UUID(), macs.mover(macs.first))
        var moved = try await mover.pack(
            own, withWholeHistory: false, for: .init(hasRepository: true), id: id, to: macs.bundle)
        #expect(moved.hasBundle == false && moved.snapshot == moved.checkout?.tip)
        try await macs.sh("git remote set-url origin \(macs.root.path)/remote.git", in: other)
        moved.checkout?.remote = nil
        moved.checkout?.root = try await macs.sh("git rev-list --max-parents=0 HEAD", in: other)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let path = try await macs.mover(macs.second).unpack(moved, id: id, from: macs.bundle, checkouts: [other])
        #expect(path == other)
        #expect(try await macs.state(other) == macs.state(own))
    }

    @Test("Changed work goes there and back between Macs that negotiate, with or without a branch")
    func negotiatedThereAndBack() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        try await macs.work(in: own)
        let before = try await macs.state(own)
        let there = try await macs.negotiate(own + "/App", from: macs.first, to: macs.second)
        #expect(there.path == other + "/App" && there.bundles == 1 && there.moved.leftBehind == [".env"])
        #expect(try await macs.state(other) == before)
        try macs.write(["later.txt": "later\n"], in: other)
        let after = try await macs.state(other)
        let back = try await macs.negotiate(other, from: macs.second, to: macs.first)
        #expect(back.path == own)
        #expect(try await macs.state(own) == after)
        #expect(try await macs.sh("git for-each-ref refs/ohm/move", in: own).isEmpty)

        try await macs.sh("git stash -qu && git checkout -q --detach", in: own)
        let away = try await macs.negotiate(own, from: macs.first, to: macs.second)
        #expect(away.path != other && away.moved.checkout?.branch == nil)
        try macs.write(["a.txt": "detached\n"], in: away.path)
        let home = try await macs.negotiate(away.path, from: macs.second, to: macs.first, checkouts: [own])
        #expect(home.path == own)
        #expect(try String(contentsOfFile: own + "/a.txt", encoding: .utf8) == "detached\n")
    }

    @Test("What was staged since a chat left is never written over when it comes back", arguments: [false, true])
    func stagedSince(leavesChanged: Bool) async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        if leavesChanged { try await macs.work(in: own) }
        let there = try await macs.negotiate(own, from: macs.first, to: macs.second)
        #expect(there.path == other)
        // Only the index holds the edit, as the file is put back as it was.
        try await macs.sh(
            "cp App/b.txt ../kept && echo precious > App/b.txt && git add App/b.txt && cp ../kept App/b.txt", in: own)
        let before = try await macs.state(own)
        try macs.write(["later.txt": "later\n"], in: other)
        let back = try await macs.negotiate(other, from: macs.second, to: macs.first, checkouts: [own])
        #expect(back.path != own)
        #expect(try await macs.state(own) == before)
        #expect(try await macs.sh("git show :App/b.txt", in: own) == "precious\n")
        #expect(try String(contentsOfFile: back.path + "/later.txt", encoding: .utf8) == "later\n")
    }

    @Test("A commit made after the Macs compared what they have comes along, at once or with everything")
    func commitSinceTheOffer() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        let mover = macs.mover(macs.first)
        let offer = try #require(await mover.offer(own))
        let terms = await macs.mover(macs.second).terms(for: offer, checkouts: [])
        #expect(terms.hasTip)
        try await macs.sh("echo b >> a.txt && git commit -qam two", in: own)
        for isWhole in [true, false] {
            let id = UUID()
            try? FileManager.default.removeItem(at: macs.bundle)
            let moved = try await mover.pack(
                own, withWholeHistory: isWhole, for: terms, offered: offer.tip, id: id, to: macs.bundle)
            #expect(moved.hasBundle != false && moved.checkout?.isPartial == !isWhole)
            #expect(FileManager.default.fileExists(atPath: macs.bundle.path))
            let path = try await macs.mover(macs.second).unpack(moved, id: id, from: macs.bundle, checkouts: [])
            #expect(path == other)
            #expect(try await macs.state(other) == macs.state(own))
            try await macs.sh("git reset -q --hard origin/main", in: other)
        }
        // Terms that are right about the commit still give way to a Mac that turned out to lack it.
        let now = try #require(await mover.offer(own))
        let whole = try await mover.pack(
            own, withWholeHistory: true, for: .init(hasRepository: true, hasTip: true), offered: now.tip, id: UUID(),
            to: macs.bundle)
        #expect(whole.hasBundle != false && whole.checkout?.isPartial == false)
    }

    @Test("A folder whose chat couldn't be kept goes again, and a checkout that was there is put back as it was")
    func undone() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        try await macs.work(in: own)
        let mover = macs.mover(macs.second)
        func move(isBusy: Bool = false) async throws -> (String, MovedFolder) {
            let id = UUID()
            try? FileManager.default.removeItem(at: macs.bundle)
            let moved = try await macs.mover(macs.first).pack(own, withWholeHistory: true, id: id, to: macs.bundle)
            let path = try await mover.unpack(
                moved, id: id, from: macs.bundle, checkouts: [], isBusy: { _ in isBusy })
            return (path, moved)
        }
        let (fresh, first) = try await move()
        await mover.undo(first)
        #expect(!FileManager.default.fileExists(atPath: fresh))

        let other = try await macs.clone()
        let (beside, second) = try await move(isBusy: true)
        await mover.undo(second)
        #expect(beside != other && !FileManager.default.fileExists(atPath: beside))
        // One that was there is as it was: first clean, then with the changes an earlier chat left with.
        let clean = try await macs.state(other)
        let (reused, third) = try await move()
        #expect(reused == other)
        #expect(try await macs.state(other) == macs.state(own))
        await mover.undo(third)
        #expect(try await macs.state(other) == clean)
        #expect(try await macs.sh("git status --porcelain --ignored; git stash list", in: other).isEmpty)

        try await macs.work(in: other)
        try await macs.sh("git reset -q --soft HEAD~1 && git commit -qm two", in: other)
        let changed = try await macs.state(other)
        let away = try await macs.mover(macs.second).pack(
            other, withWholeHistory: true, id: UUID(), to: macs.root.appending(path: "away.bundle"))
        await mover.keep(away, in: other)
        try await macs.sh("git fetch -q \(other) main && git reset -q --hard FETCH_HEAD && git clean -qfd", in: own)
        try await macs.sh("echo new > fresh.txt && echo more >> a.txt && git add a.txt && rm App/b.txt", in: own)
        let (again, fourth) = try await move()
        #expect(again == other)
        #expect(try await macs.state(other) == macs.state(own))
        await mover.undo(fourth)
        #expect(try await macs.state(other) == changed)
        #expect(try String(contentsOfFile: other + "/.env", encoding: .utf8) == "SECRET=1")

        // Whoever worked in it since keeps what they did.
        let (_, fifth) = try await move()
        try macs.write(["a.txt": "mine\n"], in: other)
        let mine = try await macs.state(other)
        await mover.undo(fifth)
        #expect(try await macs.state(other) == mine)
    }

    @Test(
        "A checkout someone worked in since is never put back, whatever they did there",
        arguments: [
            "echo mine > gone.txt", "echo mine > gone.txt && echo gone.txt >> .git/info/exclude",
            "echo mine > brought.txt", "echo mine >> App/b.txt",
            "echo mine > a.txt && git add a.txt && echo more > a.txt",
            "rm a.txt", "git commit -qam mine",
        ], [false, true])
    func workedInSince(edit: String, isCommitted: Bool) async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        // What comes has deleted `gone.txt`, in a commit or only in the files.
        try await macs.work(in: own)
        if isCommitted { try await macs.sh("git add -A && git commit -qm three && echo b >> a.txt", in: own) }
        let (id, mover) = (UUID(), macs.mover(macs.second))
        let moved = try await macs.mover(macs.first).pack(own, withWholeHistory: true, id: id, to: macs.bundle)
        #expect(try await mover.unpack(moved, id: id, from: macs.bundle, checkouts: []) == other)
        #expect(!FileManager.default.fileExists(atPath: other + "/gone.txt"))
        let files = #"git ls-files -co | sort | while read -r f; do echo "$f"; cat "$f" 2>/dev/null || true; done"#
        let came = try await macs.state(other) + macs.sh(files, in: other)
        try await macs.sh(edit, in: other)
        let (before, contents) = (try await macs.state(other), try await macs.sh(files, in: other))
        #expect(before + contents != came || edit.contains("exclude"))
        await mover.undo(moved)
        #expect(try await macs.state(other) == before)
        #expect(try await macs.sh(files, in: other) == contents)
        if edit.contains("gone.txt") {
            #expect(try String(contentsOfFile: other + "/gone.txt", encoding: .utf8) == "mine\n")
        }
    }

    @Test("An ignored file in the way of the work that comes is never written over")
    func ignoredInTheWay() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let other = try await macs.clone()
        try await macs.sh("git add -f .gitignore && echo mine > .env && git add -f .env && git commit -qm env", in: own)
        try macs.write([".env": "theirs"], in: other)
        let moved = try await macs.negotiate(own, from: macs.first, to: macs.second)
        #expect(moved.path != other)
        #expect(try String(contentsOfFile: other + "/.env", encoding: .utf8) == "theirs")
    }

    @Test("A cancelled pack ends at once and leaves nothing in the repository")
    func cancelledPack() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        try await macs.work(in: own)
        let before = try await macs.state(own)
        let pack = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await macs.mover(macs.first).pack(own, withWholeHistory: false, id: UUID(), to: macs.bundle)
        }
        await #expect(throws: (any Error).self) { try await pack.value }
        #expect(try await macs.state(own) == before)
        #expect(try await macs.sh("git for-each-ref refs/ohm; ls .git | grep ohm || true", in: own).isEmpty)
    }

    @Test("Exact-commit worktree creation pins to the commit and leaves the primary checkout untouched")
    func exactCommitWorktree() async throws {
        let macs = try TwoMacs()
        defer { macs.remove() }
        let own = try await macs.project()
        let baseCommit = try await DelegatedGitTransfer.headCommit(in: own)
        try await macs.work(in: own)
        let primaryBefore = try await macs.state(own)

        let mover = macs.mover(macs.first)
        let detachedPath = try await mover.createWorktree(in: own, baseCommit: baseCommit)
        #expect(try await DelegatedGitTransfer.headCommit(in: detachedPath) == baseCommit)
        #expect(await !DelegatedGitTransfer.hasUncommittedChanges(in: detachedPath))
        #expect(try String(contentsOfFile: detachedPath + "/a.txt", encoding: .utf8) == "a\n")
        #expect(!FileManager.default.fileExists(atPath: detachedPath + "/.env"))
        #expect(try await macs.state(own) == primaryBefore)

        let branchPath = try await mover.createWorktree(
            in: own, baseCommit: baseCommit, branch: "ohm/pinned-base")
        #expect(try await DelegatedGitTransfer.headCommit(in: branchPath) == baseCommit)
        #expect(
            try await macs.sh("git symbolic-ref --short HEAD", in: branchPath)
                .trimmingCharacters(in: .whitespacesAndNewlines) == "ohm/pinned-base")
        #expect(await !DelegatedGitTransfer.hasUncommittedChanges(in: branchPath))
        #expect(try await macs.state(own) == primaryBefore)

        // Existing branch is never overwritten.
        await #expect(throws: FolderMover.Failure.self) {
            try await mover.createWorktree(in: own, baseCommit: baseCommit, branch: "ohm/pinned-base")
        }
        // Missing valid commit is rejected.
        let missingSHA = String(repeating: "0", count: 40)
        await #expect(throws: FolderMover.Failure.self) {
            try await mover.createWorktree(in: own, baseCommit: missingSHA)
        }
        // Invalid SHAs, branch names, and traversal folder names are rejected.
        await #expect(throws: FolderMover.Failure.self) {
            try await mover.createWorktree(in: own, baseCommit: "--detach")
        }
        await #expect(throws: FolderMover.Failure.self) {
            try await mover.createWorktree(in: own, baseCommit: baseCommit, branch: "../escape")
        }
        await #expect(throws: FolderMover.Failure.self) {
            try await mover.createWorktree(in: own, baseCommit: baseCommit, name: "../escape")
        }
        #expect(try await macs.state(own) == primaryBefore)
    }
}
