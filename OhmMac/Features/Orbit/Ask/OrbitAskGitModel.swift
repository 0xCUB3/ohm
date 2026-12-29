import Foundation
import Observation
import OhmAgentRuntime
import Synchronization

// MARK: - Types

/// What became of one line in a diff.
enum GitDiffLineKind: Hashable, Sendable { case context, added, removed, hunkHeader, note }

/// One line of a unified diff, with its number before and after the change.
struct GitDiffLine: Identifiable, Hashable, Sendable {
    /// Its place among all the lines of the file's diff.
    let id: Int
    let kind: GitDiffLineKind
    let text: String
    var old: Int?
    var new: Int?
}

/// One part of a file that changed. Its first line is its header.
struct GitDiffHunk: Hashable, Sendable {
    let oldStart: Int
    let newStart: Int
    var lines: [GitDiffLine]
}

/// The part of a chat's repository the review shows.
enum OrbitAskGitTab: Hashable, Sendable { case changes, worktrees, pullRequest }

/// What is known of the pull request of the branch a chat works on.
enum GitPullRequestLookup: Equatable, Sendable {
    case looking
    case notOnGitHub
    case toolMissing
    case signedOut
    case none
    case failed(String)
    case found(GitPullRequest)
}

// MARK: - Bytes

extension Data {
    /// The parts between each `byte`. A string would take a carriage return and its line feed for one character.
    fileprivate func texts(between byte: UInt8) -> [String] {
        split(separator: byte, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }
}

// MARK: - Command

/// Runs a tool in a folder, off the main thread, for no longer than it is given.
struct GitCommand: Sendable {
    // MARK: - Types

    struct Output: Sendable {
        let data: Data
        /// Whether the tool said more than was asked for.
        let isCut: Bool

        var text: String { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    enum Failure: LocalizedError, Equatable {
        case timedOut
        case exited(status: Int32, message: String)

        var errorDescription: String? {
            switch self {
            case .timedOut: String(localized: "It took too long.")
            case .exited(_, let message): message
            }
        }
    }

    /// The process while it runs, for whoever stops it.
    private final class Child: Sendable {
        private enum Phase {
            case waiting
            case running(pid_t)
            case stopped
            case ended
        }

        private let phase = Mutex(Phase.waiting)
        private let ranOut = Mutex(false)

        var hasTimedOut: Bool { ranOut.withLock { $0 } }

        func start(_ pid: pid_t) {
            phase.withLock {
                switch $0 {
                case .waiting: $0 = .running(pid)
                case .stopped: kill(pid, SIGTERM)
                case .running, .ended: break
                }
            }
        }

        func end() { phase.withLock { $0 = .ended } }

        func stop(with signal: Int32 = SIGTERM) {
            phase.withLock {
                switch $0 {
                case .waiting: $0 = .stopped
                case .running(let pid): kill(pid, signal)
                case .stopped, .ended: break
                }
            }
        }

        /// Asks it to end, which lets git take its lock away, then makes it.
        func end(after timeout: Duration) async throws {
            try await Task.sleep(for: timeout)
            ranOut.withLock { $0 = true }
            stop()
            try await Task.sleep(for: .seconds(2))
            stop(with: SIGKILL)
        }
    }

    // MARK: - Static Variables

    private static let folders = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        "\(NSHomeDirectory())/.local/bin",
    ]
    /// Nothing a repository's own settings name runs just because someone looks at it.
    private static let gitSettings = [
        "core.fsmonitor=false", "core.hooksPath=/dev/null", "core.quotePath=false", "color.ui=false",
    ]

    // MARK: - Variables

    let executable: String
    let folder: String
    var leading: [String] = []
    var environment: [String: String] = [:]

    // MARK: - Actions

    static func git(in folder: String) -> GitCommand {
        GitCommand(
            executable: "/usr/bin/git", folder: folder,
            leading: ["--no-pager"] + gitSettings.flatMap { ["-c", $0] },
            environment: [
                // A look never takes the lock an agent's own git waits for, and `[id].tsx` is a name, not a pattern.
                "GIT_OPTIONAL_LOCKS": "0", "GIT_LITERAL_PATHSPECS": "1", "GIT_TERMINAL_PROMPT": "0",
            ])
    }

    /// Where `tool` is, in the first of `folders` that has it.
    static func find(_ tool: String, in folders: [String]) -> String? {
        folders.map { "\($0)/\(tool)" }.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// GitHub's own tool, where it is installed.
    static func gitHub(in folder: String) -> GitCommand? {
        guard let tool = find("gh", in: folders) else { return nil }
        return GitCommand(
            executable: tool, folder: folder,
            environment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"])
    }

    @discardableResult
    func callAsFunction(_ arguments: String...) async throws -> Output { try await run(arguments) }

    /// What the tool prints, up to `limit` bytes. Output goes through files, so no pipe fills up and none is left open
    /// by a process the tool started.
    @discardableResult
    func run(
        _ arguments: [String], timeout: Duration = .seconds(15), limit: Int = 2 << 20
    ) async throws -> Output {
        try Task.checkCancellation()
        let scratch = FileManager.default.temporaryDirectory.appending(path: "ohm-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let (out, err) = (scratch.appending(path: "out"), scratch.appending(path: "err"))
        for file in [out, err] { try Data().write(to: file) }

        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.currentDirectoryURL = URL(filePath: folder, directoryHint: .isDirectory)
        process.arguments = leading + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["PATH": Self.folders.joined(separator: ":"), "LC_ALL": "C"]) { $1 }.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: err)

        let child = Child()
        let clock = Task { try await child.end(after: timeout) }
        defer { clock.cancel() }
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = {
                    child.end()
                    continuation.resume(returning: $0.terminationStatus)
                }
                do {
                    try process.run()
                    child.start(process.processIdentifier)
                } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            child.stop()
        }
        try Task.checkCancellation()
        if child.hasTimedOut { throw Failure.timedOut }
        guard status == 0 else {
            let said = try Self.read(err, limit: 64 << 10).text
            let reason = said.split(whereSeparator: \.isNewline).last.map(String.init)
            throw Failure.exited(status: status, message: reason ?? String(localized: "It gave no reason."))
        }
        return try Self.read(out, limit: limit)
    }

    private static func read(_ file: URL, limit: Int) throws -> Output {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        return Output(data: data.prefix(limit), isCut: data.count > limit)
    }
}

// MARK: - Worktrees

/// One checkout of a repository, as `git worktree list --porcelain` tells of it.
struct GitWorktree: Identifiable, Hashable, Sendable {
    // MARK: - Variables

    let path: String
    /// The commit it has checked out, shortened.
    var head = ""
    var branch: String?
    /// Whether it is the checkout the others belong to.
    var isMain = false
    /// Whether the chat works in it.
    var isCurrent = false
    var isBare = false
    var isLocked = false
    /// Whether its folder is gone.
    var isMissing = false
    /// Whether the main checkout's branch has everything its branch has, and more.
    var isMerged = false

    var id: String { path }
    var isDetached: Bool { branch == nil && !isBare }
    var name: String { branch ?? (isBare ? URL(filePath: path).lastPathComponent : head) }
    var canOpen: Bool { !isBare && !isMissing }

    // MARK: - Actions

    /// The checkouts `output` lists, the main one first, of which the one at `current` is the chat's.
    static func list(from output: String, current: String? = nil) -> [GitWorktree] {
        var worktrees: [GitWorktree] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let key = parts.first else { continue }
            let value = parts.count > 1 ? parts[1] : ""
            if key == "worktree" {
                worktrees.append(
                    GitWorktree(path: value, isMain: worktrees.isEmpty, isCurrent: value == current))
                continue
            }
            guard let last = worktrees.indices.last else { continue }
            switch key {
            case "HEAD": worktrees[last].head = String(value.prefix(8))
            case "branch": worktrees[last].branch = value.replacing(/^refs\/heads\//, with: "")
            case "bare": worktrees[last].isBare = true
            case "locked": worktrees[last].isLocked = true
            case "prunable": worktrees[last].isMissing = true
            default: break
            }
        }
        return worktrees
    }

    /// Whether its folder can go without anything in it being lost, once `changes` counted what isn't committed.
    func canRemove(changes: Int?) -> Bool {
        !isMain && !isCurrent && !isLocked && (isMissing || changes == 0)
    }
}

// MARK: - Changes

/// What happened to a file, by the letter git gives it.
struct GitFileStatus: Hashable, Sendable {
    // MARK: - Static Variables

    static let modified = Self(letter: "M", title: String(localized: "Modified"))
    static let added = Self(letter: "A", title: String(localized: "Added"), tone: .success)
    static let deleted = Self(letter: "D", title: String(localized: "Deleted"), tone: .danger)
    static let renamed = Self(letter: "R", title: String(localized: "Renamed"))
    static let copied = Self(letter: "C", title: String(localized: "Copied"), tone: .success)
    static let retyped = Self(letter: "T", title: String(localized: "Type Changed"))
    static let conflicted = Self(letter: "U", title: String(localized: "Conflicted"), tone: .danger)
    static let untracked = Self(letter: "?", title: String(localized: "Untracked"), tone: .success)
    static let all = [modified, added, deleted, renamed, copied, retyped, conflicted, untracked]

    // MARK: - Variables

    let letter: Character
    let title: String
    var tone = OhmStatusTone.warning

    // MARK: - Actions

    static func named(_ letter: Character) -> Self { all.first { $0.letter == letter } ?? modified }
}

/// A file that isn't as the last commit has it.
struct GitChangedFile: Identifiable, Hashable, Sendable {
    // MARK: - Variables

    /// Where it is from the top of the checkout.
    let path: String
    /// What a renamed file was called.
    var oldPath: String?
    /// What the index says became of it, and then the folder.
    let index: Character
    let worktree: Character
    /// How many lines came and went, or nil for a file that isn't text.
    var additions: Int?
    var deletions: Int?

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
    var isUntracked: Bool { index == "?" }
    var isConflicted: Bool {
        index == "U" || worktree == "U" || (index == worktree && (index == "A" || index == "D"))
    }
    /// Whether some of the change goes into the next commit.
    var isStaged: Bool { !isUntracked && !isConflicted && index != " " }
    /// Whether all of it does.
    var isWhollyStaged: Bool { isStaged && worktree == " " }
    var status: GitFileStatus {
        if isConflicted { return .conflicted }
        return .named(worktree == "D" || index == " " ? worktree : index)
    }
    /// Every name git knows the change by.
    var paths: [String] { [path] + (oldPath.map { [$0] } ?? []) }
}

/// How a checkout differs from its last commit.
struct GitSnapshot: Equatable, Sendable {
    // MARK: - Static Variables

    /// More files than this and the change is no longer one a person reads.
    static let maximumFiles = 2_000

    // MARK: - Variables

    var branch: String?
    /// The commit checked out, shortened, or nil before the first one.
    var head: String?
    var ahead = 0
    var behind = 0
    var files: [GitChangedFile] = []
    /// Whether there are more files than it lists.
    var isCut = false

    var name: String { branch ?? head ?? "HEAD" }
    var additions: Int { files.reduce(0) { $0 + ($1.additions ?? 0) } }
    var deletions: Int { files.reduce(0) { $0 + ($1.deletions ?? 0) } }

    /// What to ask an agent for to have it read all of this.
    var reviewPrompt: String {
        String(
            localized:
                "Review the uncommitted changes on \(name). Read git diff HEAD and the untracked files, then list bugs, risks and missing tests with file and line. Don’t change anything yet."
        )
    }
    /// What to ask an agent for to have it offer the branch to the others.
    var openPullRequestPrompt: String {
        String(
            localized:
                "Open a pull request for \(name). Commit what belongs to it, push the branch, and write a short title and description of what changed and why."
        )
    }

    // MARK: - Initializers

    /// Reads what `git status --porcelain=v1 -z --branch` says.
    init(status: Data, isCut: Bool = false) {
        var entries = status.texts(between: 0)
        // The last one ends with a zero too, unless it was cut in the middle.
        entries.removeLast()
        var next = entries.startIndex
        while next < entries.endIndex, files.count < Self.maximumFiles {
            let entry = entries[next]
            next += 1
            if entry.hasPrefix("## ") {
                readBranch(entry.dropFirst(3))
                continue
            }
            let codes = Array(entry.prefix(2))
            guard entry.count > 3, codes.count == 2 else { continue }
            var file = GitChangedFile(path: String(entry.dropFirst(3)), index: codes[0], worktree: codes[1])
            if codes.contains("R") || codes.contains("C"), next < entries.endIndex {
                file.oldPath = entries[next]
                next += 1
            }
            files.append(file)
        }
        self.isCut = isCut || next < entries.endIndex
    }

    // MARK: - Actions - Reading

    private mutating func readBranch(_ line: Substring) {
        if let unborn = line.wholeMatch(of: /(?:No commits yet on|Initial commit on) (.+)/) {
            branch = String(unborn.1)
            return
        }
        guard !line.hasPrefix("HEAD (") else { return }
        let words = line.split(separator: " ", maxSplits: 1)
        // No branch has two dots in its name.
        branch = words.first.map { $0.firstRange(of: "...").map { String(line[..<$0.lowerBound]) } ?? String($0) }
        guard words.count > 1 else { return }
        ahead = words[1].firstMatch(of: /ahead (\d+)/).flatMap { Int($0.1) } ?? 0
        behind = words[1].firstMatch(of: /behind (\d+)/).flatMap { Int($0.1) } ?? 0
    }

    /// Adds the lines that `git diff --numstat -z` counts to their files.
    mutating func count(_ numstat: Data) {
        var counts: [String: (Int?, Int?)] = [:]
        let entries = numstat.texts(between: 0)
        var next = entries.startIndex
        while next < entries.endIndex {
            let fields = entries[next].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            next += 1
            guard fields.count == 3 else { continue }
            var path = String(fields[2])
            // A renamed file has its two names after the counts.
            if path.isEmpty, next + 1 < entries.endIndex {
                path = entries[next + 1]
                next += 2
            }
            counts[path] = (Int(fields[0]), Int(fields[1]))
        }
        for place in files.indices {
            guard let count = counts[files[place].path] else { continue }
            (files[place].additions, files[place].deletions) = count
        }
    }
}

// MARK: - Diff

/// The lines of one file that changed.
struct GitFileDiff: Equatable, Sendable {
    // MARK: - Static Variables

    static let maximumLines = 6_000
    /// A longer line is one a tool wrote, and takes seconds to lay out.
    private static let maximumLineLength = 2_000

    // MARK: - Variables

    var hunks: [GitDiffHunk] = []
    var isBinary = false
    /// Whether the file has more changes than it holds.
    var isCut = false

    var lines: [GitDiffLine] { hunks.flatMap(\.lines) }

    // MARK: - Initializers

    /// Reads a unified diff of one file.
    init(patch: Data, isCut: Bool = false) {
        self.isCut = isCut
        var (old, new) = (0, 0)
        // What the header says is left of the hunk, by which a removed `-- ` line isn't taken for the next file.
        var (oldLeft, newLeft) = (0, 0)
        var count = 0
        for raw in patch.texts(between: 0x0A) {
            guard count < Self.maximumLines else {
                self.isCut = true
                break
            }
            if oldLeft <= 0, newLeft <= 0 {
                if let header = raw.prefixMatch(of: /@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/) {
                    (old, new) = (Int(header.1) ?? 0, Int(header.3) ?? 0)
                    oldLeft = header.2.map { Int($0) ?? 0 } ?? 1
                    newLeft = header.4.map { Int($0) ?? 0 } ?? 1
                    let line = GitDiffLine(id: count, kind: .hunkHeader, text: Self.shown(raw))
                    hunks.append(GitDiffHunk(oldStart: old, newStart: new, lines: [line]))
                    count += 1
                    continue
                }
                if hunks.isEmpty, raw.hasPrefix("Binary files ") || raw.hasPrefix("GIT binary patch") {
                    isBinary = true
                }
            }
            guard !hunks.isEmpty, let mark = raw.utf8.first else { continue }
            let text = Self.shown(raw.dropFirst())
            var line: GitDiffLine
            switch mark {
            case UInt8(ascii: "+") where newLeft > 0:
                line = GitDiffLine(id: count, kind: .added, text: text, new: new)
                (new, newLeft) = (new + 1, newLeft - 1)
            case UInt8(ascii: "-") where oldLeft > 0:
                line = GitDiffLine(id: count, kind: .removed, text: text, old: old)
                (old, oldLeft) = (old + 1, oldLeft - 1)
            case UInt8(ascii: " ") where oldLeft > 0 && newLeft > 0:
                line = GitDiffLine(id: count, kind: .context, text: text, old: old, new: new)
                (old, new, oldLeft, newLeft) = (old + 1, new + 1, oldLeft - 1, newLeft - 1)
            case UInt8(ascii: "\\"):
                line = GitDiffLine(id: count, kind: .note, text: String(localized: "No newline at end of file"))
            default: continue
            }
            hunks[hunks.count - 1].lines.append(line)
            count += 1
        }
    }

    /// A file git doesn't have yet, all of whose lines are new.
    init(newFile contents: Data, isCut: Bool = false) {
        self.isCut = isCut
        guard !contents.prefix(8_000).contains(0) else {
            isBinary = true
            return
        }
        guard !contents.isEmpty else { return }
        var texts = contents.texts(between: 0x0A)
        if texts.last?.isEmpty == true { texts.removeLast() }
        if texts.count > Self.maximumLines { self.isCut = true }
        let shown = texts.prefix(Self.maximumLines)
        let header = GitDiffLine(id: 0, kind: .hunkHeader, text: "@@ -0,0 +1,\(texts.count) @@")
        hunks = [
            GitDiffHunk(
                oldStart: 0, newStart: 1,
                lines: [header]
                    + shown.enumerated().map { place, text in
                        GitDiffLine(id: place + 1, kind: .added, text: Self.shown(text), new: place + 1)
                    })
        ]
    }

    // MARK: - Actions

    private static func shown(_ text: some StringProtocol) -> String {
        // A line of a Windows file ends with a carriage return.
        let line = text.hasSuffix("\r") ? String(text.dropLast()) : String(text)
        return line.utf8.count > maximumLineLength ? String(line.prefix(maximumLineLength)) + "…" : line
    }
}

// MARK: - Pull Request

/// How a pull request stands.
struct GitPullRequestStanding: Hashable, Sendable {
    // MARK: - Static Variables

    static let draft = Self(title: String(localized: "Draft"), symbol: "pencil.circle", tone: nil)
    static let open = Self(title: String(localized: "Open"), symbol: "arrow.triangle.pull", tone: .success)
    static let merged = Self(title: String(localized: "Merged"), symbol: "arrow.triangle.merge", tone: .info)
    static let closed = Self(title: String(localized: "Closed"), symbol: "xmark.circle", tone: .danger)

    // MARK: - Variables

    let title: String
    let symbol: String
    let tone: OhmStatusTone?
}

/// What the reviewers of a pull request decided, or how one of them put it.
struct GitReviewVerdict: Hashable, Sendable {
    // MARK: - Static Variables

    static let approved = Self(name: "APPROVED", title: String(localized: "Approved"), tone: .success)
    static let changesRequested = Self(
        name: "CHANGES_REQUESTED", title: String(localized: "Changes Requested"), tone: .danger)
    static let reviewRequired = Self(
        name: "REVIEW_REQUIRED", title: String(localized: "Review Required"), tone: .warning)
    static let commented = Self(name: "COMMENTED", title: String(localized: "Commented"), tone: nil)
    static let dismissed = Self(name: "DISMISSED", title: String(localized: "Dismissed"), tone: nil)
    static let all = [approved, changesRequested, reviewRequired, commented, dismissed]

    // MARK: - Variables

    let name: String
    let title: String
    let tone: OhmStatusTone?

    // MARK: - Actions

    static func named(_ name: String?) -> Self? { all.first { $0.name == name } }
}

/// Something a person or a bot said on a pull request.
struct GitPullRequestRemark: Identifiable, Hashable, Sendable {
    let id: String
    let author: String
    let verdict: GitReviewVerdict?
    let text: String
    let date: Date?
}

/// The pull request of a branch, as `gh pr view --json` tells of it.
struct GitPullRequest: Decodable, Equatable, Sendable {
    // MARK: - Types

    private enum CodingKeys: String, CodingKey {
        case number, title, url, isDraft, reviewDecision, headRefName, baseRefName, additions, deletions, changedFiles
    }

    // MARK: - Static Variables

    static let fields =
        "number,title,url,state,isDraft,reviewDecision,headRefName,baseRefName,additions,deletions,changedFiles,"
        + "statusCheckRollup,reviews,comments"

    // MARK: - Variables

    let number: Int
    let title: String
    let url: URL
    let isDraft: Bool
    let decision: GitReviewVerdict?
    let head: String
    let base: String
    let additions: Int
    let deletions: Int
    let changedFiles: Int
    /// Its state, checks, reviews and comments, as the watcher of pull requests reads them.
    let activity: OhmPRSnapshot

    var standing: GitPullRequestStanding {
        switch activity.state {
        case .merged: .merged
        case .closed: .closed
        case .open, .unknown: isDraft ? .draft : .open
        }
    }
    var checksTone: OhmStatusTone? {
        switch activity.checkOutcome {
        case .none: nil
        case .pending: .warning
        case .passed: .success
        case .failed: .danger
        }
    }
    /// The checks, with those that need someone first.
    var checks: [OhmPRCheckRun] {
        let all = activity.statusCheckRollup
        return all.filter(\.isFailure) + all.filter { !$0.isFailure && $0.isPending }
            + all.filter { !$0.isFailure && !$0.isPending }
    }
    /// The reviews and comments with words or a verdict in them, newest first.
    var remarks: [GitPullRequestRemark] {
        let reviews = activity.reviews.enumerated().map { place, review in
            GitPullRequestRemark(
                id: review.id ?? "review-\(place)", author: review.author?.login ?? "",
                verdict: .named(review.state), text: Self.words(of: review.body), date: Self.date(review.submittedAt))
        }
        let comments = activity.comments.enumerated().map { place, comment in
            GitPullRequestRemark(
                id: comment.id ?? "comment-\(place)", author: comment.author?.login ?? "", verdict: nil,
                text: Self.words(of: comment.body), date: Self.date(comment.createdAt))
        }
        return (reviews.filter { !$0.text.isEmpty || $0.verdict?.tone != nil } + comments.filter { !$0.text.isEmpty })
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    // Its title and comments are other people's words, so the prompts leave them for the agent to look up.
    var reviewPrompt: String {
        String(
            localized:
                "Review pull request #\(String(number)) (\(url.absoluteString)). Read its diff, then list bugs, risks and missing tests with file and line. Don’t post anything yet."
        )
    }
    var feedbackPrompt: String {
        String(
            localized:
                "Address the feedback on pull request #\(String(number)) (\(url.absoluteString)). Read its reviews, comments and failing checks, fix what is right, and tell me what you left out and why."
        )
    }
    var watchPrompt: String {
        String(
            localized:
                "Watch pull request #\(String(number)) (\(url.absoluteString)). Tell me when its checks finish, someone reviews it, or it merges."
        )
    }

    // MARK: - Initializers

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        number = try values.decode(Int.self, forKey: .number)
        title = try values.decode(String.self, forKey: .title)
        url = try values.decode(URL.self, forKey: .url)
        isDraft = try values.decodeIfPresent(Bool.self, forKey: .isDraft) ?? false
        decision = .named(try values.decodeIfPresent(String.self, forKey: .reviewDecision))
        head = try values.decode(String.self, forKey: .headRefName)
        base = try values.decode(String.self, forKey: .baseRefName)
        additions = try values.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try values.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
        changedFiles = try values.decodeIfPresent(Int.self, forKey: .changedFiles) ?? 0
        activity = try OhmPRSnapshot(from: decoder)
    }

    // MARK: - Actions

    /// `body` without the comments a bot hides in it.
    private static func words(of body: String?) -> String {
        (body ?? "").replacing(/<!--(?:.|\n)*?-->/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func date(_ text: String?) -> Date? { text.flatMap { try? Date($0, strategy: .iso8601) } }
}

// MARK: - Repository

/// One checkout, which answers what is in it and changes it, always off the main thread.
struct GitRepository: Hashable, Sendable {
    // MARK: - Static Variables

    /// Reads no more than this of a file git doesn't have yet.
    private static let maximumFileSize = 512 << 10
    private static let maximumCountedFiles = 200

    // MARK: - Variables

    /// The top of the checkout.
    let root: String

    private var git: GitCommand { .git(in: root) }

    // MARK: - Initializers

    /// The checkout `folder` is in, or nil outside of one.
    init?(containing folder: String) async {
        // Without one above it, git isn't asked: a Mac without developer tools offers to install them instead.
        guard Self.hasRepository(above: folder),
            let top = try? await GitCommand.git(in: folder)("rev-parse", "--show-toplevel").text, !top.isEmpty
        else { return nil }
        root = top
    }

    private static func hasRepository(above folder: String) -> Bool {
        guard folder.hasPrefix("/") else { return false }
        var place = URL(filePath: folder, directoryHint: .isDirectory).standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: place.appending(path: ".git").path) { return true }
            let parent = place.deletingLastPathComponent()
            if parent.path == place.path { return false }
            place = parent
        }
    }

    // MARK: - Actions - Changes

    func snapshot() async throws -> GitSnapshot {
        let status = try await git("status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all")
        var snapshot = GitSnapshot(status: status.data, isCut: status.isCut)
        // Git lists untracked files last, and staging one would move it from under the pointer.
        snapshot.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        snapshot.head = try? await git("rev-parse", "--verify", "--quiet", "--short", "HEAD").text
        if snapshot.files.contains(where: { !$0.isUntracked }) {
            let base = try await base(isUnborn: snapshot.head == nil)
            snapshot.count(try await git("diff", "--numstat", "-z", "-M", "--no-ext-diff", "--no-textconv", base).data)
        }
        for place in snapshot.files.indices.filter({ snapshot.files[$0].isUntracked }).prefix(Self.maximumCountedFiles)
        {
            guard let (contents, isCut) = contents(of: snapshot.files[place].path), !isCut else { continue }
            let diff = GitFileDiff(newFile: contents)
            guard !diff.isBinary, !diff.isCut else { continue }
            (snapshot.files[place].additions, snapshot.files[place].deletions) = (max(0, diff.lines.count - 1), 0)
        }
        return snapshot
    }

    /// How `file` differs from the last commit, whatever of it is staged.
    func diff(of file: GitChangedFile) async throws -> GitFileDiff {
        if file.isUntracked {
            guard let (contents, isCut) = contents(of: file.path) else { return GitFileDiff(newFile: Data([0])) }
            return GitFileDiff(newFile: contents, isCut: isCut)
        }
        let isUnborn = (try? await git("rev-parse", "--verify", "--quiet", "HEAD")) == nil
        let output = try await git.run(
            ["diff", "-M", "--no-color", "--no-ext-diff", "--no-textconv", try await base(isUnborn: isUnborn), "--"]
                + file.paths)
        return GitFileDiff(patch: output.data, isCut: output.isCut)
    }

    /// What changes are measured from: the last commit, or nothing before the first one.
    private func base(isUnborn: Bool) async throws -> String {
        isUnborn ? try await git("hash-object", "-t", "tree", "/dev/null").text : "HEAD"
    }

    /// The start of a file in the checkout, or where a link points, which isn't followed out of it.
    private func contents(of path: String) -> (data: Data, isCut: Bool)? {
        let file = URL(filePath: root, directoryHint: .isDirectory).appending(path: path)
        let kind = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType
        if kind == .typeSymbolicLink {
            return (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)).map {
                (Data($0.utf8), false)
            }
        }
        guard kind == .typeRegular, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maximumFileSize + 1) ?? Data() else { return nil }
        return (data.prefix(Self.maximumFileSize), data.count > Self.maximumFileSize)
    }

    // MARK: - Actions - Staging

    func stage(_ files: [GitChangedFile]) async throws {
        try await git.run(["add", "--"] + files.map(\.path))
    }

    func unstage(_ files: [GitChangedFile]) async throws {
        let paths = files.flatMap(\.paths)
        if (try? await git("rev-parse", "--verify", "--quiet", "HEAD")) == nil {
            try await git.run(["rm", "--cached", "--quiet", "--"] + paths)
        } else {
            try await git.run(["restore", "--staged", "--"] + paths)
        }
    }

    // MARK: - Actions - Worktrees

    /// The repository's checkouts, the chat's own first.
    func worktrees() async throws -> [GitWorktree] {
        var worktrees = GitWorktree.list(from: try await git("worktree", "list", "--porcelain").text, current: root)
        if let main = worktrees.first, let trunk = main.branch,
            let merged = try? await git("for-each-ref", "--merged=\(trunk)", "--format=%(refname:short)", "refs/heads")
        {
            let names = Set(merged.text.split(whereSeparator: \.isNewline).map(String.init))
            for place in worktrees.indices where place > 0 {
                // One that was only just made has nothing to merge.
                worktrees[place].isMerged =
                    worktrees[place].head != main.head && worktrees[place].branch.map(names.contains) == true
            }
        }
        return worktrees.filter(\.isCurrent) + worktrees.filter { !$0.isCurrent }
    }

    /// How many files in the checkout at `path` aren't committed.
    static func changeCount(in path: String) async throws -> Int {
        let status = try await GitCommand.git(in: path)("status", "--porcelain=v1", "-z")
        return GitSnapshot(status: status.data).files.count
    }

    /// A checkout of its own for `name`, on a new branch, which the person's setup script then prepares.
    func addWorktree(
        named name: String, from base: AgentWorktreeManager.Base, in folder: URL = AgentWorktreeManager.defaultRoot
    ) async throws -> (path: String, branch: String) {
        try await AgentWorktreeManager.createWorktree(
            repoPath: root, taskID: UUID(), title: name, from: base, root: folder)
    }

    /// Takes the folder of `worktree` away and leaves its branch. Git refuses one with changes, and this one with
    /// commits only its folder still knows.
    func remove(_ worktree: GitWorktree) async throws {
        if worktree.isDetached, !worktree.head.isEmpty, !worktree.isMissing {
            let holders = try await git("for-each-ref", "--count=1", "--contains", worktree.head).text
            guard !holders.isEmpty else { throw OrbitAskGitFailure.commitsWouldBeLost }
        }
        try await git.run(["worktree", "remove", "--", worktree.path], timeout: .seconds(60))
    }

    // MARK: - Actions - Pull Request

    /// The pull request of the branch checked out here.
    func pullRequest() async -> GitPullRequestLookup {
        let remotes = try? await git("config", "--get-regexp", "^remote\\..*\\.url$").text
        guard remotes?.localizedCaseInsensitiveContains("github") == true else { return .notOnGitHub }
        guard let gitHub = GitCommand.gitHub(in: root) else { return .toolMissing }
        do {
            let output = try await gitHub.run(
                ["pr", "view", "--json", GitPullRequest.fields], timeout: .seconds(20), limit: 8 << 20)
            return .found(try JSONDecoder().decode(GitPullRequest.self, from: output.data))
        } catch GitCommand.Failure.exited(let status, let message) {
            // The tool has a status of its own for a missing sign-in, and only words for a missing pull request.
            if status == 4 { return .signedOut }
            return message.hasPrefix("no pull requests found") ? .none : .failed(message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// Why something wasn't done, in words for the person.
enum OrbitAskGitFailure: LocalizedError {
    case commitsWouldBeLost
    case agentIsWorking

    var errorDescription: String? {
        switch self {
        case .commitsWouldBeLost:
            String(localized: "This worktree has commits no branch has. Give them a branch first.")
        case .agentIsWorking: String(localized: "An agent is working in this worktree.")
        }
    }
}

// MARK: - Model

/// The repository a chat works in: what its header says of it, and what the review shows.
@Observable
@MainActor
final class OrbitAskGitModel {
    // MARK: - Types

    private enum Reading { case idle, reading, readingAgain }

    private struct BranchKey: Hashable {
        let root: String
        let branch: String?
    }

    // MARK: - Static Variables

    /// How long an answer about a pull request stands before a look at the chat asks again.
    private static let pullRequestLife: Duration = .seconds(60)
    private static let maximumCounts = 4

    // MARK: - Variables

    private(set) var repository: GitRepository?
    private(set) var snapshot: GitSnapshot?
    private(set) var worktrees: [GitWorktree] = []
    /// How many files aren't committed in each checkout looked at so far, by its path.
    private(set) var changeCounts: [String: Int] = [:]
    private var pullRequests: [BranchKey: GitPullRequestLookup] = [:]
    /// Counts the times the checkout was read, for a diff to be read again too.
    private(set) var revision = 0
    /// The part of the review that shows, or nil while it is closed.
    var tab: OrbitAskGitTab? {
        didSet { if tab == nil { failure = nil } }
    }
    /// The file whose lines show.
    var selection: String?
    /// Why the last thing asked for wasn't done.
    var failure: String?

    @ObservationIgnored private var folder: String?
    @ObservationIgnored private var reading = Reading.idle
    @ObservationIgnored private var lookedAt: [BranchKey: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var staging: Task<Void, Never>?

    private var branchKey: BranchKey? { repository.map { BranchKey(root: $0.root, branch: snapshot?.branch) } }

    var lookup: GitPullRequestLookup { branchKey.flatMap { pullRequests[$0] } ?? .looking }
    var pullRequest: GitPullRequest? { if case .found(let request) = lookup { request } else { nil } }

    /// The tabs with something behind them. A repository that isn't on GitHub has no pull requests.
    var tabs: [OrbitAskGitTab] {
        lookup == .notOnGitHub ? [.changes, .worktrees] : [.changes, .worktrees, .pullRequest]
    }

    // MARK: - Actions - Following

    /// Reads the checkout `folder` is in, and forgets the one before. A chat without a folder on this Mac has none.
    func follow(_ folder: String?) {
        if folder != self.folder {
            self.folder = folder
            (repository, snapshot, worktrees, changeCounts) = (nil, nil, [], [:])
            selection = nil
            if folder == nil { tab = nil }
        }
        refresh()
    }

    /// Reads the checkout again, once more if something changed while it was being read.
    func refresh() {
        guard reading == .idle else {
            reading = .readingAgain
            return
        }
        reading = .reading
        Task {
            while true {
                await read()
                guard reading == .readingAgain else { break }
                reading = .reading
            }
            reading = .idle
        }
    }

    private func read() async {
        guard let folder else { return }
        let repository = await GitRepository(containing: folder)
        let snapshot = try? await repository?.snapshot()
        guard folder == self.folder else { return }
        if repository != self.repository { self.repository = repository }
        // One that took too long keeps what it last said.
        if repository == nil || snapshot != nil, snapshot != self.snapshot { self.snapshot = snapshot }
        revision += 1
        // GitHub takes its time, which nothing done here waits for.
        Task { await lookForPullRequest() }
    }

    /// Asks GitHub about the branch, unless it just did.
    func lookForPullRequest(again: Bool = false) async {
        guard let repository, let key = branchKey, snapshot != nil else { return }
        guard key.branch != nil else {
            pullRequests[key] = GitPullRequestLookup.none
            return
        }
        if !again, let last = lookedAt[key], last.duration(to: .now) < Self.pullRequestLife { return }
        lookedAt[key] = .now
        let found = await repository.pullRequest()
        // Being offline for a moment doesn't take back what is known.
        if case .failed = found, case .found = pullRequests[key] { return }
        if pullRequests[key] != found { pullRequests[key] = found }
    }

    // MARK: - Actions - Changes

    /// The change of the file at `url`, where it is in this checkout.
    func change(at url: URL) -> GitChangedFile? {
        guard let repository, let snapshot, !snapshot.files.isEmpty else { return nil }
        let root = URL(filePath: repository.root).resolvingSymlinksInPath().path + "/"
        guard url.path.hasPrefix(root) else { return nil }
        let path = url.path.dropFirst(root.count)
        return snapshot.files.first { $0.path == path }
    }

    func show(_ file: GitChangedFile) { (selection, tab) = (file.path, .changes) }

    /// Puts `files` into the next commit or takes them out, after whatever was asked for before.
    func setStaged(_ isStaged: Bool, _ files: [GitChangedFile]) {
        let files = isStaged ? files : files.filter(\.isStaged)
        guard let repository, !files.isEmpty else { return }
        let before = staging
        failure = nil
        staging = Task {
            await before?.value
            await attempt { isStaged ? try await repository.stage(files) : try await repository.unstage(files) }
            refresh()
        }
    }

    // MARK: - Actions - Worktrees

    func readWorktrees() async {
        guard let repository else { return }
        await attempt {
            let found = try await repository.worktrees()
            guard repository == self.repository else { return }
            worktrees = found
        }
    }

    /// Counts what isn't committed in every checkout, a few at a time, as each answers.
    func countChanges() async {
        let paths = worktrees.filter(\.canOpen).map(\.path)
        await withTaskGroup(of: (String, Int?).self) { group in
            for (place, path) in paths.enumerated() {
                if place >= Self.maximumCounts, let (path, count) = await group.next() { changeCounts[path] = count }
                group.addTask { (path, try? await GitRepository.changeCount(in: path)) }
            }
            for await (path, count) in group where !Task.isCancelled { changeCounts[path] = count }
        }
    }

    /// Makes a checkout of its own for `name`, and answers its folder once agents may work there.
    func addWorktree(named name: String, from base: AgentWorktreeManager.Base) async -> String? {
        guard let repository else { return nil }
        failure = nil
        var folder: String?
        await attempt {
            let made = try await repository.addWorktree(named: name, from: base)
            folder = await OhmWorkspaceService().approveUserSelectedFolder(made.path) ?? made.path
            let setup = await OhmHooksEngine().runWorktreeSetupScript(in: made.path, repoRoot: repository.root)
            // The worktree is there all the same, and the review may close to show a chat in it.
            if !setup.succeeded {
                BrowserNoticeCenter.shared.post(
                    .failure(String(localized: "The setup script of \(made.branch) exited with \(setup.exitCode).")))
            }
        }
        return folder
    }

    func remove(_ worktree: GitWorktree) async {
        guard let repository else { return }
        failure = nil
        await attempt { try await repository.remove(worktree) }
        await readWorktrees()
    }

    /// Does `work` and keeps what it says when it can't be done.
    private func attempt(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch is CancellationError {
        } catch { failure = error.localizedDescription }
    }
}
