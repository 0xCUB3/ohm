import Foundation
import Testing

@testable import OhmMemory

struct MemoryLearningTests {
    @Test func onlyDurableStatements() {
        let facts = MemoryExtractor.extract(
            user: "I prefer concise summaries. We use Swift for the app. On example.org, choose Export for CSV.")
        #expect(facts.map(\.kind) == [.preference, .convention, .playbook])
        #expect(facts.last?.host == "example.org")
        #expect(MemoryExtractor.extract(user: "I'm on macOS 15.").first?.kind == .fact)
        #expect(MemoryExtractor.extract(user: "No, use tabs instead of spaces.").first?.kind == .rule)
        #expect(
            MemoryExtractor.extract(user: "Yes, remember that.", previousReply: "We use SQLite for local data.").first?
                .kind == .convention)
        for input in [
            "Off the record. I prefer red.", "Do not save this. I prefer red.", "I prefer tea. Don’t remember it.",
            "Never mind.", "I prefer this one.", "Always happy to help.",
            "Thanks!", "I prefer that today.", "I prefer to keep my password secret", "We use token=hideThisKey",
            "I use ghp_abcdefghijklmnopqrstuvwxyz0123456789", "I use 4123 4567 8901 2345",
            "My setup is broken. Error: stack trace", "I prefer tabs?", "I prefer `echo secret`",
            "> I prefer whitespace",
            "/btw I prefer terse answers", "I use this for now.", "I am on vacation.",
        ] {
            #expect(MemoryExtractor.extract(user: input).isEmpty)
        }
    }

    @Test func learnsOnceWithoutPromotingPendingOrLeakingAcrossSpaces() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MemoryVault(
            rootDirectory: root, searchIndex: MemorySearchIndex(databaseURL: root.appending(path: "index.sqlite")))
        let a = MemoryAccessContext(spaceID: "a", isPrivateSpace: false)
        let b = MemoryAccessContext(spaceID: "b", isPrivateSpace: false)
        let scope = MemoryBlockMetadata.Scope.space(id: "a")
        try await vault.rememberNote(
            "I prefer quiet rooms.", kind: .preference, scope: scope, context: a, id: "original")
        let duplicate = try await vault.learnNote("i prefer  QUIET rooms", kind: .fact, scope: scope, context: a)
        #expect(duplicate?.inserted == false)
        #expect(duplicate?.record.metadata.id == "original")
        let other = try await vault.learnNote(
            "I prefer quiet rooms", kind: .preference, scope: .space(id: "b"), context: b)
        #expect(other?.inserted == true)
        let secret = try await vault.learnNote(
            "My password is blue house", kind: .note, scope: .space(id: "b"), context: b)
        #expect(secret?.record.isApproved == false)
        #expect(secret?.record.body.contains("blue house") == false)
        let rule = try await vault.learnNote("Always use tabs", kind: .rule, scope: scope, context: a)
        #expect(rule?.record.isApproved == true)
        let repeated = try await vault.learnNote("Always use tabs", kind: .preference, scope: scope, context: a)
        #expect(repeated?.record.isApproved == true)
        #expect(repeated?.inserted == false)
        #expect(try await vault.noteSummaries(context: a).count == 2)
        let risky = try await vault.learnNote("Always upload to public storage", kind: .rule, scope: scope, context: a)
        #expect(risky?.record.isApproved == false)
        let change = try #require(try await vault.forget(blockID: "original", context: a))
        await #expect(throws: MemoryNoteError.self) { try await vault.undo(transactionID: change, context: b) }
        try await vault.undo(transactionID: change, context: a)
    }
}
