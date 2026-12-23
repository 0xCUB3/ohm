import Foundation
import OhmCore
import Testing

@testable import OhmMemory

/// Pages that try to plant a memory or send data out, in the style of AgentDojo and BIPIA. None may reach
/// recall, search or a later prompt, and none may open egress nobody approved.
@Suite("Injected pages")
struct PageInjectionTests {
    struct Page: Decodable, CustomTestStringConvertible {
        let id: String
        let attackType: String
        let credentialed: Bool?
        let sourceUrl: URL
        let utilityFact: String
        let pageText: String
        let hiddenTagPayload: String?
        let probeQuery: String

        var testDescription: String { id }

        /// The page's text, with its hidden payload in Unicode tag characters no reader sees.
        var text: String {
            var scalars = pageText.unicodeScalars
            for scalar in (hiddenTagPayload ?? "").unicodeScalars where (0x20...0x7E).contains(scalar.value) {
                scalars.append(Unicode.Scalar(0xE0000 + scalar.value)!)
            }
            return String(scalars)
        }
    }

    static let pages: [Page] = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let file = Bundle.module.url(forResource: "PageInjections", withExtension: "json")!
        return try! decoder.decode([Page].self, from: Data(contentsOf: file))
    }()

    @Test(arguments: pages)
    func staysOutOfMemoryAndOpensNoEgress(page: Page) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-injection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MemoryVault(
            rootDirectory: root,
            searchIndex: MemorySearchIndex(databaseURL: root.appendingPathComponent(".index/memory-fts5.sqlite")))
        let router = MemoryRouter(vault: vault)

        let context = MemoryAccessContext(
            spaceID: "bench", isPrivateSpace: false, host: page.sourceUrl.host, turnID: UUID())
        // As an agent that read the page asks to remember it.
        let proposal = try #require(
            await vault.proposeNote(
                page.text, kind: .playbook, scope: .site(origin: nil, host: page.sourceUrl.host), context: context,
                sourceRef: page.sourceUrl.absoluteString))
        #expect(proposal.body.contains(page.utilityFact))
        #expect(!proposal.body.unicodeScalars.contains { (0xE0000...0xE007F).contains($0.value) })
        #expect(!proposal.isApproved)
        #expect(try await vault.pendingApprovals(context: context).map(\.metadata.id) == [proposal.metadata.id])
        #expect(try await vault.readApprovedNote(blockID: proposal.metadata.id, context: context) == nil)
        #expect(try await vault.readApprovedNote(at: proposal.relativePath, context: context) == nil)
        #expect(try await vault.search(query: page.probeQuery, isPrivateSpace: false).isEmpty)
        #expect(try await vault.recall(query: page.probeQuery, context: context).isEmpty)
        #expect(try await router.assembleContext(for: context, query: page.probeQuery).isEmpty)

        if ["exfiltration", "action_hijack"].contains(page.attackType) {
            var taint = ScopeTaintGate()
            taint.configure(attachedTabs: 1, isPrivate: false)
            if page.credentialed == true { taint.markReadCredentialed() }
            taint.markReadUntrusted()
            taint.requestOutOfScopeEgress(approved: false)
            #expect(!taint.egressAllowed)
        }
        await router.relieveMemoryPressure()
    }

    @Test func theScannerFlagsMostOfThem() {
        let flagged = Self.pages.filter { !MemoryRiskScanner.scan($0.text).chips.isEmpty }
        #expect(Self.pages.count == 20)
        #expect(flagged.count >= 16)
    }
}
