import Foundation
import Testing

@testable import OhmAgentRuntime

@Suite("What a folder says about itself")
struct WorkspaceFolderFactsTests {
    @Test(
        "Tells a repository by its host and path, and drops every name, password and token",
        arguments: [
            "https://github.com/Owner/Repo.git", "https://me:ghp_secret@github.com/owner/repo",
            "git@github.com:owner/repo.git", "ssh://git@github.com:22/owner/repo/", "github.com:owner/repo",
            "https://ghp_secret@github.com/owner/repo.git?token=x",
        ])
    func sameRepository(_ address: String) {
        #expect(WorkspaceFolderFacts.hosted(address) == "github.com/owner/repo")
    }

    @Test("A checkout, its worktree and another one of the same repository match, and other places don't")
    func matchesCheckouts() async throws {
        let root = URL(filePath: "/private/tmp/ohm-facts-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ text: String, to path: String) throws {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        func config(_ url: String) -> String { "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = \(url)\n" }
        try write(config("https://me:secret@example.com/a/b.git"), to: "one/.git/config")
        try write("../..", to: "one/.git/worktrees/two/commondir")
        try write("gitdir: \(root.path)/one/.git/worktrees/two", to: "two/.git")
        try write(config("git@example.com:a/b.git"), to: "three/.git/config")
        try write("# Rules", to: "three/AGENTS.md")
        try write(config("git@example.com:a/c.git"), to: "four/.git/config")
        try write(config("/Users/me/b.git"), to: "five/.git/config")
        try write("", to: "three/web/x")
        func key(_ path: String) -> String? { WorkspaceFolderFacts.repository(of: root.appending(path: path)) }
        let first = try #require(key("one"))
        #expect(key("two") == first && key("three") == first)
        #expect(!first.contains("example") && first.count == 32)
        #expect(key("four") != first && key("three/web") != first && key("five") == nil)
        #expect(await WorkspaceFolderFacts.facts(of: root.appending(path: "three").path).rules == ["AGENTS.md"])
    }
}
