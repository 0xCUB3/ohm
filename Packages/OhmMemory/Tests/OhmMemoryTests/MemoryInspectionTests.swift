import Foundation
import Synchronization
import Testing

@testable import OhmMemory

@Suite("Vault inspection and recall stay inside the caller's Space")
struct MemoryInspectionTests {
    private let root = URL(fileURLWithPath: "/tmp/ohm-inspect-\(UUID().uuidString.prefix(8))", isDirectory: true)
    private let a = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)
    private let b = MemoryAccessContext(spaceID: "space-b", isPrivateSpace: false)

    private func seed() async throws -> (MemoryVault, MemorySearchIndex) {
        let index = MemorySearchIndex(databaseURL: root.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: root, searchIndex: index)
        try await vault.rememberNote(
            "Overleaf thesis: compile with latexmk.", kind: .playbook,
            scope: .site(origin: "https://www.overleaf.com", host: nil), context: a, id: "a-thesis", pin: true)
        try await vault.proposeNote("Thesis rule an agent saw", kind: .rule, scope: .space(id: "space-a"), context: a)
        try await vault.rememberNote(
            "SPACE B thesis", kind: .note, scope: .space(id: "space-b"), context: b, id: "b-thesis")
        try await vault.rememberNote(
            "Shared thesis template", kind: .preference, scope: .global,
            context: MemoryAccessContext(isPrivateSpace: false), id: "shared-thesis")
        return (vault, index)
    }

    @Test("recall returns approved notes of the Space and shared memory only, as memory:<id>")
    func recallIsScoped() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (vault, _) = try await seed()
        let hits = try await vault.recall(query: "thesis", context: a)
        #expect(Set(hits.map(\.id)) == ["memory:a-thesis", "memory:shared-thesis"])
        #expect(hits.allSatisfy { $0.source == .memoryBlock })
        #expect(
            try await vault.recall(query: "thesis", context: b).map(\.id).sorted() == [
                "memory:b-thesis", "memory:shared-thesis",
            ])
    }

    @Test("Listings and counts include pending notes but never another Space's")
    func listingsAndCounts() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (vault, _) = try await seed()
        let all = try await vault.noteSummaries(context: a)
        #expect(all.count == 3)
        #expect(all.first?.id == "a-thesis")
        #expect(all.contains { !$0.isApproved && $0.kind == .rule })
        #expect(!all.contains { $0.id == "b-thesis" })
        #expect(try await vault.noteSummaries(context: a, query: "latexmk").map(\.id) == ["a-thesis"])
        #expect(try await vault.noteSummaries(context: a, owner: .shared).map(\.id) == ["shared-thesis"])

        let stats = try await vault.statistics(context: a)
        #expect(stats.countsByOwner[.space("space-a")]?.total == 2)
        #expect(stats.countsByOwner[.space("space-a")]?.pending == 1)
        #expect(stats.countsByOwner[.space("space-a")]?.pinned == 1)
        #expect(stats.countsByOwner[.shared]?.total == 1)
        #expect(stats.countsByOwner[.space("space-b")] == nil)
        #expect(stats.indexBytes > 0)
    }

    @Test("A Private Space inspects nothing and never opens SQLite")
    func privateInspectsNothing() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (vault, index) = try await seed()
        await index.close()
        let hidden = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: true)
        #expect(try await vault.recall(query: "thesis", context: hidden).isEmpty)
        #expect(try await vault.noteSummaries(context: hidden).isEmpty)
        #expect(try await vault.statistics(context: hidden) == .empty)
        #expect(await index.isOpen == false)
    }

    @Test("Expired approved notes are excluded by deliverable summary filtering just like readApprovedNote")
    func expiredNoteExcludedFromDeliverableSummary() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(start)
        let index = MemorySearchIndex(databaseURL: root.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(
            rootDirectory: root, searchIndex: index, nowProvider: { clock.withLock { $0 } })
        try await vault.rememberNote(
            "Temporary note.", kind: .note, scope: .space(id: "space-a"), context: a, id: "temp-note", ttlDays: 1)
        try await vault.rememberNote(
            "Pinned note.", kind: .note, scope: .space(id: "space-a"), context: a, id: "pinned-note", ttlDays: 1,
            pin: true)

        let later = start.addingTimeInterval(2 * 86_400)
        clock.withLock { $0 = later }
        let summaries = try await vault.noteSummaries(context: a)
        #expect(Set(summaries.map(\.id)) == ["temp-note", "pinned-note"])
        #expect(summaries.filter { $0.isDeliverableApproved(at: later) }.map(\.id) == ["pinned-note"])
        #expect(try await vault.readApprovedNote(blockID: "temp-note", context: a) == nil)
        #expect(try await vault.readApprovedNote(blockID: "pinned-note", context: a) != nil)
    }
}
