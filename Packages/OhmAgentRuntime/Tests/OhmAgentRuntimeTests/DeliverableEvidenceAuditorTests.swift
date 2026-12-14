import Foundation
import Testing
@testable import OhmAgentRuntime

@Suite("DeliverableEvidenceAuditor")
struct DeliverableEvidenceAuditorTests {
    private func deliverable(_ files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-deliverable-\(UUID().uuidString)")
        for (name, text) in files {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return dir
    }

    private func audit(_ files: [String: String], keyColumns: [String: [String]] = [:]) throws -> DeliverableAuditReport {
        let dir = try deliverable(files)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try DeliverableEvidenceAuditor().auditDirectory(at: dir, keyColumns: keyColumns)
    }

    @Test("Clean deliverable passes with no issues, quoted cells included")
    func cleanDeliverablePasses() throws {
        let report = try audit([
            "gpu_offers.csv": #"""
            vendor,sku,price,notes
            Acme,A100-80,"1,299.00","Ships in 2 days, ""refurb"""
            Acme,H100-80,2499.00,"Line one
            line two"
            Zeta,A100-80,1350.00,New
            """#,
            "summary.md": "# Summary\n\nVerified 3 GPU offers; 2 of the offers are from Acme.\n",
            "sources/meta.json": #"{"retrieved": "2026-12-01", "count": 3}"#
        ], keyColumns: ["gpu_offers.csv": ["vendor", "sku"]])

        #expect(report.issues.isEmpty, "\(report.formattedSummary)")
        #expect(report.passed)
        #expect(report.filesScanned == ["gpu_offers.csv", "sources/meta.json", "summary.md"])
        #expect(report.formattedSummary == "Deliverable audit passed: 3 files, no issues.")
    }

    @Test("Unfinished fetch placeholders fail the audit")
    func catchesPlaceholders() throws {
        let report = try audit([
            "prices.csv": "listing,price_history\nRTX 4090,history not retrieved\nRTX 4080,$999 -> $949\n",
            "summary.md": "Price trends: TBD\n\nAll listings collected.\n"
        ])

        #expect(!report.passed)
        let placeholders = report.issues.filter { $0.check == .unfinishedPlaceholder }
        #expect(placeholders.map(\.file).sorted() == ["prices.csv", "summary.md"])
        #expect(placeholders.contains { $0.message.contains("\"history not retrieved\" on line 2") })
        #expect(placeholders.allSatisfy { $0.severity == .error })
        #expect(report.formattedSummary.hasPrefix("Deliverable audit failed: 2 errors"))
    }

    @Test("Scraped HTML markup and entities in CSV cells fail the audit")
    func catchesHTMLJunk() throws {
        let report = try audit([
            "laptops.csv": "model,memory,price\nX1,<span>16 GB</span>,999\nX2,32&nbsp;GB,1299\nX3,8 GB,<5 hundred\n"
        ])

        #expect(!report.passed)
        let junk = report.issues.filter { $0.check == .htmlJunk }
        #expect(junk.count == 1)
        #expect(junk.first?.message.contains("Column 'memory'") == true)
        #expect(junk.first?.message.contains("2 rows (row 2: \"<span>16 GB</span>\")") == true)
    }

    @Test("Duplicate rows and duplicate composite keys fail the audit; empty cells only warn")
    func catchesDuplicates() throws {
        let csv = """
        store,sku,price
        Alpha,111,10
        Beta,111,12
        Alpha,111,11
        Beta,111,12
        Gamma,222,
        """
        let report = try audit(["offers.csv": csv], keyColumns: ["offers.csv": ["Store", "SKU"]])

        #expect(!report.passed)
        let duplicateRow = try #require(report.issues.first { $0.check == .duplicateRow })
        #expect(duplicateRow.message.contains("row 5 repeats row 3"))
        let duplicateKey = try #require(report.issues.first { $0.check == .duplicateKey })
        #expect(duplicateKey.message.hasPrefix("1 duplicate key"))
        #expect(duplicateKey.message.contains("row 4 repeats row 2 (Alpha / 111)"))
        let empty = try #require(report.issues.first { $0.check == .emptyCells })
        #expect(empty.severity == .warning)

        let missing = try audit(["offers.csv": csv], keyColumns: ["offers.csv": ["store", "region"]])
        #expect(missing.issues.contains { $0.check == .missingKeyColumn && $0.message.contains("'region'") })
    }

    @Test("Summary row counts that contradict the matching CSV fail the audit")
    func catchesCountMismatch() throws {
        let report = try audit([
            "offers.csv": "vendor,price\nA,1\nB,2\nC,3\n",
            "candidates.csv": "name\nAda\nGrace\n",
            "summary.md": "We verified 40 offers across 5 of the vendors and kept 2 candidates.\n"
        ])

        #expect(!report.passed)
        let mismatches = report.issues.filter { $0.check == .countMismatch }
        #expect(mismatches.count == 1)
        #expect(mismatches.first?.file == "summary.md")
        #expect(mismatches.first?.message == "Claims 40 offers, but offers.csv has 3 data rows.")
    }

    @Test("A missing deliverable directory throws")
    func missingDirectoryThrows() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-missing-\(UUID().uuidString)")
        #expect(throws: CocoaError.self) { try DeliverableEvidenceAuditor().auditDirectory(at: missing) }
    }
}
