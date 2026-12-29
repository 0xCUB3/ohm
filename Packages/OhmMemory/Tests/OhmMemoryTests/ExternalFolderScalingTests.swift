import Darwin
import Foundation
import Testing

@testable import OhmMemory

@Suite("ExternalFolderScaling")
struct ExternalFolderScalingTests {
    private func makeTempRoot(_ prefix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "ohm.memory.ext.scale.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    @Test("Indexes and searches 600+ Markdown files via SQLite FTS5 with BM25 ranking")
    func indexesAndSearchesBeyondLegacy200FileCap() async throws {
        let root = try makeTempRoot("scale-600")
        defer { try? FileManager.default.removeItem(at: root) }
        let vaultDir = root.appendingPathComponent("vault", isDirectory: true)
        let folders = ["Engineering", "Projects", "Research", "Meetings", "Archive", "Journal"]
        for name in folders {
            try FileManager.default.createDirectory(
                at: vaultDir.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }

        let totalFiles = 600
        for index in 0..<totalFiles {
            let folder = folders[index % folders.count]
            let fileURL = vaultDir.appendingPathComponent(folder).appendingPathComponent(
                String(format: "note-%04d.md", index))
            let body =
                switch index {
                case 575:
                    "# Hyperbolic Quantum Lattice\nThis note defines the canonical hyperbolic quantum lattice protocol for distributed consensus.\n"
                case 412:
                    "# Weekly Sync\nBriefly mentioned quantum lattice performance metrics alongside other backlog items.\n"
                default:
                    "# Note \(index)\nRoutine documentation entry number \(index) covering \(folder.lowercased()) workflows and milestone tracking.\n"
                }
            try body.write(to: fileURL, atomically: true, encoding: .utf8)
        }

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        ExternalMemoryPreferences.save([vaultDir.path], to: defaults, notify: false)
        let pins = ExternalMemoryPreferences.loadPins(from: defaults)

        let dbURL = root.appendingPathComponent("external-folders.sqlite")
        let index = ExternalMemoryIndex(databaseURL: dbURL)

        let indexStart = ContinuousClock.now
        let initialHits = await index.candidates(
            in: [vaultDir.path], query: "hyperbolic quantum lattice", limit: 5, pins: pins)
        let indexElapsed = ContinuousClock.now - indexStart

        #expect(await index.indexedFileCount(in: [vaultDir.path]) == totalFiles)
        #expect(await index.scanCount == 1)
        #expect(await index.fileIndexCount == totalFiles)
        #expect(initialHits.count >= 1)
        #expect(initialHits[0].title == "Hyperbolic Quantum Lattice")
        #expect(initialHits[0].file.hasSuffix("note-0575.md"))
        #expect(initialHits[0].verifiedOnDisk)

        // Benchmark warm FTS5 queries across the 600-note vault.
        var queryTimesMS: [Double] = []
        let queries = [
            "hyperbolic quantum lattice",
            "quantum lattice metrics",
            "note 0599 milestone",
            "note 0450 archive",
            "note 0320 engineering",
        ]
        for query in queries {
            let start = ContinuousClock.now
            let found = await index.candidates(in: [vaultDir.path], query: query, limit: 5, pins: pins)
            let elapsed = ContinuousClock.now - start
            #expect(!found.isEmpty)
            let (sec, atto) = elapsed.components
            queryTimesMS.append(Double(sec) * 1_000 + Double(atto) / 1e15)
        }
        let sortedMS = queryTimesMS.sorted()
        let medianMS = sortedMS[sortedMS.count / 2]
        let (idxSec, idxAtto) = indexElapsed.components
        let indexMS = Double(idxSec) * 1_000 + Double(idxAtto) / 1e15
        print(
            String(
                format: "BENCH external_fts5 files=%d index_ms=%.2f median_query_ms=%.3f queries_ms=%@",
                totalFiles, indexMS, medianMS, sortedMS.map { String(format: "%.3f", $0) }.joined(separator: ",")))
        #expect(await index.scanCount == 1)

        // Warm reload against the persisted SQLite DB reuses the manifest without re-reading unchanged files.
        await index.close()
        let reloaded = ExternalMemoryIndex(databaseURL: dbURL)
        let reloadedHits = await reloaded.candidates(
            in: [vaultDir.path], query: "hyperbolic quantum lattice", limit: 5, pins: pins)
        #expect(reloadedHits.first?.title == "Hyperbolic Quantum Lattice")
        #expect(await reloaded.fileIndexCount == 0)
        #expect(await reloaded.scanCount == 0)
        await reloaded.close()
    }

    @Test("Incremental update re-indexes modified file and removes deleted file without rescanning unchanged notes")
    func incrementalUpdateWithoutFullRescan() async throws {
        let root = try makeTempRoot("incremental-520")
        defer { try? FileManager.default.removeItem(at: root) }
        let vaultDir = root.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let totalFiles = 520
        for index in 0..<totalFiles {
            let fileURL = vaultDir.appendingPathComponent(String(format: "item-%04d.md", index))
            let text =
                index == 300
                ? "# Target Note\nOriginal token obsidianbeaconalpha.\n"
                : "# Item \(index)\nUnchanged filler content number \(index).\n"
            try text.write(to: fileURL, atomically: true, encoding: .utf8)
        }

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        ExternalMemoryPreferences.save([vaultDir.path], to: defaults, notify: false)
        let pins = ExternalMemoryPreferences.loadPins(from: defaults)

        let dbURL = root.appendingPathComponent("external-folders.sqlite")
        let index = ExternalMemoryIndex(databaseURL: dbURL)

        let initial = await index.candidates(
            in: [vaultDir.path], query: "obsidianbeaconalpha", limit: 5, pins: pins)
        #expect(initial.count == 1)
        #expect(await index.scanCount == 1)
        #expect(await index.fileIndexCount == totalFiles)

        let targetURL = vaultDir.appendingPathComponent("item-0300.md")
        try "# Target Note\nUpdated token zirconhelixbeta.\n".write(
            to: targetURL, atomically: true, encoding: .utf8)

        let addedURL = vaultDir.appendingPathComponent("item-new.md")
        try "# Added Note\nBrand new emeraldprismgamma entry.\n".write(
            to: addedURL, atomically: true, encoding: .utf8)

        let deleteURL = vaultDir.appendingPathComponent("item-0410.md")
        try FileManager.default.removeItem(at: deleteURL)

        let afterModify = await index.candidates(
            in: [vaultDir.path], query: "zirconhelixbeta", limit: 5, pins: pins)
        #expect(afterModify.count == 1)
        #expect(afterModify[0].title == "Target Note")

        let afterOldTerm = await index.candidates(
            in: [vaultDir.path], query: "obsidianbeaconalpha", limit: 5, pins: pins)
        #expect(afterOldTerm.isEmpty)

        let afterAdd = await index.candidates(
            in: [vaultDir.path], query: "emeraldprismgamma", limit: 5, pins: pins)
        #expect(afterAdd.count == 1)
        #expect(afterAdd[0].title == "Added Note")

        let afterDelete = await index.candidates(
            in: [vaultDir.path], query: "filler content number 410", limit: 5, pins: pins)
        #expect(afterDelete.allSatisfy { !$0.file.hasSuffix("item-0410.md") })

        #expect(await index.indexedFileCount(in: [vaultDir.path]) == totalFiles)
        // Only the modified and added files should have been read; unchanged 518+ notes were untouched.
        #expect(await index.fileIndexCount <= totalFiles + 4)
        await index.close()
    }

    #if os(macOS)
        @Test("FSEvents incrementally updates nested modified and deleted files with zero full rescan")
        func fsEventsIncrementalNestedUpdates() async throws {
            let root = try makeTempRoot("fsevents-nested")
            defer { try? FileManager.default.removeItem(at: root) }
            let vaultDir = root.appendingPathComponent("vault", isDirectory: true)
            let deepDir = vaultDir.appendingPathComponent("topics/architecture", isDirectory: true)
            try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)

            let totalFiles = 50
            for index in 0..<totalFiles {
                let url = deepDir.appendingPathComponent(String(format: "doc-%03d.md", index))
                try "# Doc \(index)\nStable body text \(index).\n".write(to: url, atomically: true, encoding: .utf8)
            }
            let targetURL = deepDir.appendingPathComponent("doc-010.md")
            let deleteURL = deepDir.appendingPathComponent("doc-020.md")

            let (defaults, suite) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            ExternalMemoryPreferences.save([vaultDir.path], to: defaults, notify: false)
            let pins = ExternalMemoryPreferences.loadPins(from: defaults)

            let index = ExternalMemoryIndex()
            let warm = await index.candidates(in: [vaultDir.path], query: "stable body text 10", limit: 5, pins: pins)
            #expect(!warm.isEmpty)
            #expect(await index.scanCount == 1)
            #expect(await index.fileIndexCount == totalFiles)

            // Allow FSEventStream registration to settle before issuing nested mutations.
            try await Task.sleep(for: .milliseconds(100))

            // Modify nested file in-place (root dir mtime stays untouched) and delete another nested file.
            try Data("# Doc 10\nFresh fseventsignalzeta content.\n".utf8).write(to: targetURL, options: [])
            try FileManager.default.removeItem(at: deleteURL)

            var foundUpdated = false
            for _ in 0..<60 {
                let hits = await index.candidates(in: [vaultDir.path], query: "fseventsignalzeta", limit: 5, pins: pins)
                let count = await index.indexedFileCount(in: [vaultDir.path])
                if hits.count == 1 && count == totalFiles - 1 {
                    foundUpdated = true
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(foundUpdated)
            #expect(await index.scanCount == 1)
            #expect(await index.fileIndexCount == totalFiles + 1)
            #expect(await index.incrementalUpdateCount >= 1)

            // Removing the folder tears down the watcher cleanly and drops its rows.
            let empty = await index.candidates(in: [], query: "fseventsignalzeta", limit: 5, pins: pins)
            #expect(empty.isEmpty)
            #expect(await index.indexedFileCount() == 0)
            await index.close()
        }
    #endif

    @Test("Indexes content up to 128 KiB, bounds excerpts, rejects symlinks, and scrubs secrets")
    func ceilingBoundsSymlinksAndSecretScrubbing() async throws {
        let root = try makeTempRoot("security-128k")
        defer { try? FileManager.default.removeItem(at: root) }
        let vaultDir = root.appendingPathComponent("vault", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        let realSubdir = vaultDir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: realSubdir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let secret = "ghp_" + String(repeating: "A1b2", count: 9)
        let padding = String(repeating: "paragraph filler words for testing. ", count: 2_300)  // ~82 KiB
        let bigNote =
            "# Large Vault Note\n\(padding)\nDeep landmark token titaniumneedle99 with key \(secret).\n"
            + String(repeating: "trailing text block. ", count: 2_800)  // pushes past 128 KiB
            + "\nBeyond limit token unreachablehorizon88.\n"
        try bigNote.write(to: vaultDir.appendingPathComponent("large.md"), atomically: true, encoding: .utf8)

        let outsideFile = outsideDir.appendingPathComponent("secret.md")
        try "# Outside\nForbidden escapeclue77 content.".write(
            to: outsideFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: vaultDir.appendingPathComponent("leaf-link.md"), withDestinationURL: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: realSubdir.appendingPathComponent("dir-link"), withDestinationURL: outsideDir)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        ExternalMemoryPreferences.save([vaultDir.path], to: defaults, notify: false)
        let pins = ExternalMemoryPreferences.loadPins(from: defaults)

        let index = ExternalMemoryIndex()
        let deepHits = await index.candidates(
            in: [vaultDir.path], query: "titaniumneedle99", limit: 5, pins: pins)
        #expect(deepHits.count == 1)
        #expect(deepHits[0].excerpt.contains("titaniumneedle99"))
        #expect(deepHits[0].excerpt.count <= ExternalMemoryIndex.maxExcerptChars)
        #expect(!deepHits[0].excerpt.contains(secret))
        #expect(deepHits[0].excerpt.contains("[REDACTED:github_token]"))

        let beyondHits = await index.candidates(
            in: [vaultDir.path], query: "unreachablehorizon88", limit: 5, pins: pins)
        #expect(beyondHits.isEmpty)

        let escapeHits = await index.candidates(
            in: [vaultDir.path], query: "escapeclue77", limit: 5, pins: pins)
        #expect(escapeHits.isEmpty)

        let fullRead = await index.note(id: deepHits[0].id, in: [vaultDir.path], pins: pins)
        let readBody = try #require(fullRead?.body)
        #expect(!readBody.contains(secret))
        #expect(readBody.contains("[REDACTED:github_token]"))
        #expect(!readBody.contains("unreachablehorizon88"))

        // Hidden files (e.g. .obsidian / .git) must stay excluded.
        let hiddenDir = vaultDir.appendingPathComponent(".obsidian", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try "# Internal\nHidden workspaceclue55 data.".write(
            to: hiddenDir.appendingPathComponent("workspace.md"), atomically: true, encoding: .utf8)
        let hiddenHits = await index.candidates(
            in: [vaultDir.path], query: "workspaceclue55", limit: 5, pins: pins)
        #expect(hiddenHits.isEmpty)
        await index.close()
    }
}
