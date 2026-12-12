import Foundation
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
        #expect(try await vault.recall(query: "thesis", context: b).map(\.id).sorted() == [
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
}
