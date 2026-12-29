import Darwin
import Foundation
import SQLite3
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

        // Warm reload against the persisted SQLite DB reconciles the manifest via stat scan without re-reading unchanged files.
        await index.close()
        let reloaded = ExternalMemoryIndex(databaseURL: dbURL)
        let reloadedHits = await reloaded.candidates(
            in: [vaultDir.path], query: "hyperbolic quantum lattice", limit: 5, pins: pins)
        #expect(reloadedHits.first?.title == "Hyperbolic Quantum Lattice")
        #expect(await reloaded.fileIndexCount == 0)
        #expect(await reloaded.scanCount == 1)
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

    @Test("Reopening detects offline nested additions and in-place edits without re-reading unchanged files")
    func offlineNestedEditsDetectedOnReopenWithoutRereadingUnchangedFiles() async throws {
        let root = try makeTempRoot("offline-nested")
        defer { try? FileManager.default.removeItem(at: root) }
        let vaultDir = root.appendingPathComponent("vault", isDirectory: true)
        let nestedDir = vaultDir.appendingPathComponent("projects/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let totalFiles = 20
        for index in 0..<totalFiles {
            let url = nestedDir.appendingPathComponent(String(format: "note-%02d.md", index))
            let body =
                index == 5
                ? "# Note 5\nStable offlineoldquartz5 content.\n"
                : "# Note \(index)\nStable offline baseline content \(index).\n"
            try body.write(to: url, atomically: true, encoding: .utf8)
        }
        let targetURL = nestedDir.appendingPathComponent("note-05.md")
        let addedURL = nestedDir.appendingPathComponent("note-added.md")

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        ExternalMemoryPreferences.save([vaultDir.path], to: defaults, notify: false)
        let pins = ExternalMemoryPreferences.loadPins(from: defaults)
        let dbURL = root.appendingPathComponent("external-folders.sqlite")

        let first = ExternalMemoryIndex(databaseURL: dbURL)
        let initialHits = await first.candidates(
            in: [vaultDir.path], query: "offlineoldquartz5", limit: 5, pins: pins)
        #expect(initialHits.count == 1)
        #expect(await first.fileIndexCount == totalFiles)
        await first.close()

        // Capture root directory mtime before making nested offline edits while the index is closed.
        var beforeStat = stat()
        #expect(lstat(vaultDir.path, &beforeStat) == 0)

        // Modify nested file in-place and add a new nested file.
        try Data("# Note 5\nEdited offlineamberbeacon content.\n".utf8).write(to: targetURL, options: [])
        try "# Added Offline\nBrand new offlinecobaltprism entry.\n".write(
            to: addedURL, atomically: true, encoding: .utf8)

        var afterStat = stat()
        #expect(lstat(vaultDir.path, &afterStat) == 0)
        #expect(afterStat.st_mtimespec.tv_sec == beforeStat.st_mtimespec.tv_sec)
        #expect(afterStat.st_mtimespec.tv_nsec == beforeStat.st_mtimespec.tv_nsec)

        // Reopen: manifest stat scan runs once, detects BOTH offline edits, and reads ONLY those 2 files.
        let reopened = ExternalMemoryIndex(databaseURL: dbURL)
        let editedHits = await reopened.candidates(
            in: [vaultDir.path], query: "offlineamberbeacon", limit: 5, pins: pins)
        let addedHits = await reopened.candidates(
            in: [vaultDir.path], query: "offlinecobaltprism", limit: 5, pins: pins)
        let staleHits = await reopened.candidates(
            in: [vaultDir.path], query: "offlineoldquartz5", limit: 5, pins: pins)
        #expect(editedHits.count == 1)
        #expect(addedHits.count == 1)
        #expect(staleHits.isEmpty)
        #expect(await reopened.scanCount == 1)
        #expect(await reopened.fileIndexCount == 2)
        await reopened.close()
    }

    @Test("Unlinking a folder immediately stops its watcher and prunes SQLite rows including when empty")
    func unlinkStopsWatcherAndPrunesSQLiteRows() async throws {
        let root = try makeTempRoot("unlink-prune")
        defer { try? FileManager.default.removeItem(at: root) }
        let vaultA = root.appendingPathComponent("vaultA", isDirectory: true)
        let vaultB = root.appendingPathComponent("vaultB", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vaultB, withIntermediateDirectories: true)
        try "# Alpha\nUnique alphaprunetoken note.\n".write(
            to: vaultA.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try "# Beta\nUnique betaprunetoken note.\n".write(
            to: vaultB.appendingPathComponent("b.md"), atomically: true, encoding: .utf8)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        ExternalMemoryPreferences.save([vaultA.path, vaultB.path], to: defaults, notify: false)

        let dbURL = root.appendingPathComponent("external-folders.sqlite")
        let index = ExternalMemoryIndex(
            databaseURL: dbURL,
            foldersProvider: {
                ExternalMemoryPreferences.load(from: UserDefaults(suiteName: suite) ?? .standard)
            })

        let initialA = await index.candidates(
            in: [vaultA.path, vaultB.path], query: "alphaprunetoken", limit: 5, defaultsSuite: suite)
        let initialB = await index.candidates(
            in: [vaultA.path, vaultB.path], query: "betaprunetoken", limit: 5, defaultsSuite: suite)
        #expect(initialA.count == 1)
        #expect(initialB.count == 1)
        #if os(macOS)
            #expect(await index.activeWatcherCount == 2)
        #endif
        #expect(tableCount(dbURL: dbURL, table: "ext_roots") == 2)
        #expect(tableCount(dbURL: dbURL, table: "ext_files") == 2)
        #expect(ftsMatchCount(dbURL: dbURL, query: "alphaprunetoken") == 1)
        #expect(ftsMatchCount(dbURL: dbURL, query: "betaprunetoken") == 1)

        // Unlink vaultA while keeping vaultB active.
        ExternalMemoryPreferences.save([vaultB.path], to: defaults, notify: true)
        var prunedOne = false
        for _ in 0..<80 {
            let roots = tableCount(dbURL: dbURL, table: "ext_roots")
            let files = tableCount(dbURL: dbURL, table: "ext_files")
            let ftsA = ftsMatchCount(dbURL: dbURL, query: "alphaprunetoken")
            #if os(macOS)
                let watchers = await index.activeWatcherCount
                if watchers == 1 && roots == 1 && files == 1 && ftsA == 0 {
                    prunedOne = true
                    break
                }
            #else
                if roots == 1 && files == 1 && ftsA == 0 {
                    prunedOne = true
                    break
                }
            #endif
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(prunedOne)
        #expect(ftsMatchCount(dbURL: dbURL, query: "betaprunetoken") == 1)

        // Unlink the final folder so the active list becomes empty.
        ExternalMemoryPreferences.save([], to: defaults, notify: true)
        var prunedAll = false
        for _ in 0..<80 {
            let roots = tableCount(dbURL: dbURL, table: "ext_roots")
            let files = tableCount(dbURL: dbURL, table: "ext_files")
            let ftsB = ftsMatchCount(dbURL: dbURL, query: "betaprunetoken")
            #if os(macOS)
                let watchers = await index.activeWatcherCount
                if watchers == 0 && roots == 0 && files == 0 && ftsB == 0 {
                    prunedAll = true
                    break
                }
            #else
                if roots == 0 && files == 0 && ftsB == 0 {
                    prunedAll = true
                    break
                }
            #endif
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(prunedAll)
        await index.close()
    }

    private func tableCount(dbURL: URL, table: String) -> Int {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            return -1
        }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM \(table)", -1, &stmt, nil) == SQLITE_OK, let stmt
        else { return -1 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : -1
    }

    private func ftsMatchCount(dbURL: URL, query: String) -> Int {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            return -1
        }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        guard
            sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM ext_fts WHERE ext_fts MATCH ?1", -1, &stmt, nil)
                == SQLITE_OK, let stmt
        else { return -1 }
        defer { sqlite3_finalize(stmt) }
        SQLiteHandleBox.bindText(stmt, 1, query)
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : -1
    }
}
