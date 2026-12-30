import Foundation
import Testing

@testable import OhmCore

@Suite("Chat repository links")
struct ChatRepositoryTests {
    // MARK: - Actions - Origins

    @Test(
        "Only the web destination survives parsing and sync",
        arguments: [
            "https://user:secret@GitHub.com:443/Team/Project.git", "https://secret@github.com/Team/Project",
            "ssh://git@github.com:22/Team/Project.git", "git@github.com:Team/Project.git",
        ])
    func origin(_ address: String) throws {
        let repo = try #require(ChatRepository(remoteURL: address))
        #expect(repo.forge == .github)
        #expect(repo.host == "github.com")
        #expect(repo.namespace == "Team")
        #expect(repo.name == "Project")
        let folder = ChatFolder(path: "/project", repository: "opaque", webRepository: repo)
        let data = try JSONEncoder().encode(folder)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
        #expect(try JSONDecoder().decode(ChatFolder.self, from: data) == folder)
    }

    @Test("Folders from older peers still carry their repository fingerprint")
    func legacyFolder() throws {
        let data = Data(#"{"path":"/work","repository":"opaque","rules":[],"settings":{}}"#.utf8)
        let folder = try JSONDecoder().decode(ChatFolder.self, from: data)
        #expect(folder.repository == "opaque")
        #expect(folder.webRepository == nil)
    }

    @Test("A peer cannot supply arbitrary link destinations")
    func invalidMetadata() {
        let data = Data(#"{"forge":"github","host":"github.com@bad.test","namespace":"a","name":"b"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ChatRepository.self, from: data) }
    }

    @Test(
        "Rejects unknown hosts, unsafe paths and unsupported transports",
        arguments: [
            "https://github.io/a/b", "/tmp/repo.git", "file:///tmp/repo", "http://github.com/a/b",
            "git@example.org:a/b.git",
            "https://notgithub.com/team/repo", "https://github.com.evil.test/team/repo", "https://github.com/a/b/c",
            "https://gitlab.com/a//repo",
            "git@gitlab.com:a/../repo", "https://gitlab.com/a/%2e%2e/repo", "https://github.com/a/b?token=x",
            "https://github.com/a/b#main", "ssh://git@github.com:2222/a/b", "https://gitlab.com:8443/a/b",
            "https://github.com/a/repo@user", "https://gitlab.com/a/.git", "https://gitlab.com/a/./repo",
        ])
    func rejectedOrigin(_ address: String) {
        #expect(ChatRepository(remoteURL: address) == nil)
    }

    // MARK: - Actions - References

    @Test("GitHub references retain their original ranges and resolve against the checkout")
    func github() throws {
        let repo = try #require(ChatRepository(remoteURL: "https://work.github.com/Team/App.git"))
        let text = "👩🏽‍💻 (#1303), owner/repo#42 owner#9 GH-123 gh-5."
        let matches = repo.matches(in: text)
        #expect(matches.map { String(text[$0.range]) } == ["#1303", "owner/repo#42", "owner#9", "GH-123", "gh-5"])
        #expect(
            matches.map { $0.url.absoluteString } == [
                "https://work.github.com/Team/App/issues/1303", "https://work.github.com/owner/repo/issues/42",
                "https://work.github.com/owner/App/issues/9", "https://work.github.com/Team/App/issues/123",
                "https://work.github.com/Team/App/issues/5",
            ])
        #expect(repo.matches(in: "!45 GL-123 a/b/c#1").isEmpty)
    }

    @Test(
        "GitLab resolves projects in nested groups and distinguishes merge requests",
        arguments: [
            "git@gitlab.example.org:Group/Sub/Project.git", "https://gitlab.com/Group/Sub/Project.git",
            "ssh://git@gitlab.com/Group/Sub/Project",
        ])
    func gitlab(_ address: String) throws {
        let repo = try #require(ChatRepository(remoteURL: address))
        #expect(repo.forge == .gitlab)
        #expect(repo.namespace == "Group/Sub")
        let matches = repo.matches(in: "#1 !45 GL-12 other/app#2 a/b/c!3 app#4 app!5 GH-6")
        #expect(
            matches.map { $0.url.path } == [
                "/Group/Sub/Project/-/issues/1", "/Group/Sub/Project/-/merge_requests/45",
                "/Group/Sub/Project/-/issues/12", "/other/app/-/issues/2", "/a/b/c/-/merge_requests/3",
                "/Group/Sub/app/-/issues/4", "/Group/Sub/app/-/merge_requests/5",
            ])
    }

    @Test("Escapes, URLs, colors and invalid numbers stay plain")
    func boundaries() throws {
        let repo = try #require(ChatRepository(remoteURL: "https://gitlab.com/a/b"))
        let text = ##"""
            #0 #012 #fff #123abc #1234567890 #１２ #section #123é \#123 \!123 &#45 /#4 .#3 -#2
            https://x.com/#123 https://example.com/a#123 https://example.com/owner/repo#1 https://x.com/?a=repo#4
            color: #123456; background: #000000; stroke: #123; border: 1px solid #987654; hex #123456
            """##
        #expect(repo.matches(in: text).isEmpty)
        #expect(repo.matches(in: "Issue #123456").count == 1)
    }
}
