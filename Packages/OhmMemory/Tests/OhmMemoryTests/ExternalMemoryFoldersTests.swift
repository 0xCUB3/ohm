import Darwin
import Foundation
import Testing

@testable import OhmMemory

@Suite("ExternalMemoryFolders")
struct ExternalMemoryFoldersTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "ohm.memory.ext.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    @Test("Captures root device and inode on save and rejects symlink replacement")
    func rootPinRejectsSymlinkSwap() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-ext-mem-\(UUID().uuidString)", isDirectory: true)
        let notesDir = root.appendingPathComponent("notes", isDirectory: true)
        let decoyDir = root.appendingPathComponent("decoy", isDirectory: true)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: decoyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "# Alpha\nImportant alpha architecture note".write(
            to: notesDir.appendingPathComponent("alpha.md"), atomically: true, encoding: .utf8)
        try "# Alpha\nDecoy injected note".write(
            to: decoyDir.appendingPathComponent("alpha.md"), atomically: true, encoding: .utf8)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        ExternalMemoryPreferences.save([notesDir.path], to: defaults, notify: false)
        let pins = ExternalMemoryPreferences.loadPins(from: defaults)
        let savedPin = try #require(pins[notesDir.path])
        #expect(savedPin.matches(path: notesDir.path))

        let index = ExternalMemoryIndex(pinSuite: suite)
        let initial = await index.candidates(
            in: [notesDir.path], query: "alpha architecture", limit: 5)
        #expect(initial.count == 1)
        #expect(initial[0].excerpt.contains("Important alpha"))

        // Replace approved root directory with a symlink pointing to decoyDir.
        try FileManager.default.removeItem(at: notesDir)
        try FileManager.default.createSymbolicLink(atPath: notesDir.path, withDestinationPath: decoyDir.path)

        #expect(!savedPin.matches(path: notesDir.path))
        let afterSymlink = await index.candidates(
            in: [notesDir.path], query: "alpha decoy", limit: 5)
        #expect(afterSymlink.isEmpty)
    }

    @Test("Rejects root replaced by a different real directory with a new inode")
    func rootPinRejectsInodeSwap() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-ext-mem-ino-\(UUID().uuidString)", isDirectory: true)
        let notesDir = root.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "# Beta\nOriginal beta note".write(
            to: notesDir.appendingPathComponent("beta.md"), atomically: true, encoding: .utf8)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        ExternalMemoryPreferences.save([notesDir.path], to: defaults, notify: false)
        let index = ExternalMemoryIndex(pinSuite: suite)
        let first = await index.candidates(in: [notesDir.path], query: "beta", limit: 5)
        #expect(first.count == 1)

        // Move away and recreate a distinct directory at the same path.
        let moved = root.appendingPathComponent("notes-old", isDirectory: true)
        try FileManager.default.moveItem(at: notesDir, to: moved)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try "# Beta\nSwapped beta note".write(
            to: notesDir.appendingPathComponent("beta.md"), atomically: true, encoding: .utf8)

        let afterSwap = await index.candidates(in: [notesDir.path], query: "beta swapped", limit: 5)
        #expect(afterSwap.isEmpty)
    }

    @Test("Persists initial pin for legacy folders without stored pin across reloads")
    func legacyFolderPinPersistsAcrossReloads() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-ext-mem-legacy-\(UUID().uuidString)", isDirectory: true)
        let notesDir = root.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "# Gamma\nLegacy gamma note".write(
            to: notesDir.appendingPathComponent("gamma.md"), atomically: true, encoding: .utf8)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        // Simulate a legacy install with folders configured but no pin stored yet.
        defaults.set([notesDir.path], forKey: ExternalMemoryPreferences.foldersKey)
        #expect(ExternalMemoryPreferences.loadPins(from: defaults).isEmpty)

        let firstIndex = ExternalMemoryIndex(pinSuite: suite)
        let first = await firstIndex.candidates(
            in: [notesDir.path], query: "gamma", limit: 5)
        #expect(first.count == 1)
        let persistedPin = try #require(ExternalMemoryPreferences.loadPins(from: defaults)[notesDir.path])
        #expect(persistedPin.matches(path: notesDir.path))

        // Replace directory with a distinct inode and query from a fresh index instance.
        let moved = root.appendingPathComponent("notes-old", isDirectory: true)
        try FileManager.default.moveItem(at: notesDir, to: moved)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try "# Gamma\nSubstituted gamma note".write(
            to: notesDir.appendingPathComponent("gamma.md"), atomically: true, encoding: .utf8)

        let reloadedIndex = ExternalMemoryIndex(pinSuite: suite)
        let afterReload = await reloadedIndex.candidates(
            in: [notesDir.path], query: "gamma substituted", limit: 5)
        #expect(afterReload.isEmpty)
    }

    @Test("A vault of a named profile refuses a replaced folder after its index was let go")
    func vaultKeepsPinsAcrossIndexes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-ext-vault-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("notes", isDirectory: true)
        let note = folder.appendingPathComponent("delta.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "# Delta\nApproved delta note".write(to: note, atomically: true, encoding: .utf8)
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        ExternalMemoryPreferences.save([folder.path], to: defaults, notify: false)
        func vault(_ name: String, pinSuite: String?) -> MemoryVault {
            let home = root.appendingPathComponent(name, isDirectory: true)
            return MemoryVault(
                rootDirectory: home,
                searchIndex: MemorySearchIndex(databaseURL: home.appendingPathComponent(".index/memory.sqlite")),
                externalFoldersProvider: { [folder.path] }, externalPinSuite: pinSuite)
        }
        let context = MemoryAccessContext(isPrivateSpace: false)
        let profile = vault("profile", pinSuite: suite)
        let id = try #require(await profile.externalNoteSummaries(context: context).first?.id)

        // A vault that names no suite leaves the person's own preferences alone.
        #expect(await vault("other", pinSuite: nil).externalNoteSummaries(context: context).count == 1)
        #expect(ExternalMemoryPreferences.loadPins()[folder.path] == nil)

        await profile.relieveMemoryPressure()
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("moved"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# Delta\nSubstituted delta note".write(to: note, atomically: true, encoding: .utf8)
        #expect(await profile.externalNoteSummaries(context: context).isEmpty)
        #expect(await profile.readExternalNote(id: id, context: context) == nil)
        #expect(try await profile.recall(query: "delta", context: context).isEmpty)
    }

    #if os(macOS)
        @Test("An event that comes late never hides a note added since")
        func lateEventKeepsNewNote() async throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ohm-ext-late-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try "# Alpha\nFirst".write(
                to: root.appendingPathComponent("alpha.md"), atomically: true, encoding: .utf8)
            let index = ExternalMemoryIndex()
            #expect(await index.candidates(in: [root.path], query: "alpha", limit: 5).count == 1)

            try "# Epsilon\nSecond".write(
                to: root.appendingPathComponent("epsilon.md"), atomically: true, encoding: .utf8)
            // The callback of an earlier change runs before macOS says anything about this one.
            await index.drainPendingEvents(for: root.path)
            #expect(await index.candidates(in: [root.path], query: "epsilon", limit: 5).count == 1)
            await index.close()
        }
    #endif

    @Test("Isolated sessions route ExternalMemoryPreferences to an isolated defaults suite")
    func isolatedSessionDefaultsSuite() {
        #expect(ExternalMemoryPreferences.defaultsSuiteName(for: [:]) == "app.ohm.browser")
        #expect(
            ExternalMemoryPreferences.defaultsSuiteName(for: ["OHM_ISOLATED_PERSISTENCE_ID": "   "])
                == "app.ohm.browser")

        let ephemeral = ExternalMemoryPreferences.defaultsSuiteName(for: ["OHM_ISOLATED_SESSION": "1"])
        #expect(ephemeral.hasPrefix("app.ohm.browser.isolated.ephemeral-"))
        #expect(ephemeral == ExternalMemoryPreferences.defaultsSuiteName(for: ["OHM_ISOLATED_SESSION": "1"]))

        let persistent = ExternalMemoryPreferences.defaultsSuiteName(
            for: ["OHM_ISOLATED_PERSISTENCE_ID": "Bench-42"])
        #expect(persistent == "app.ohm.browser.isolated.bench-42")
        #expect(
            ExternalMemoryPreferences.defaultsSuiteName(
                for: ["OHM_ISOLATED_SESSION": "1", "OHM_ISOLATED_PERSISTENCE_ID": "Bench-42"])
                == persistent)

        let persistenceID = "ext-test-\(UUID().uuidString.lowercased())"
        let isolatedSuite = ExternalMemoryPreferences.defaultsSuiteName(
            for: ["OHM_ISOLATED_PERSISTENCE_ID": persistenceID])
        let isolatedDefaults = ExternalMemoryPreferences.defaults(
            for: ["OHM_ISOLATED_PERSISTENCE_ID": persistenceID])
        defer { isolatedDefaults.removePersistentDomain(forName: isolatedSuite) }

        let probePath = "/tmp/ohm-isolated-probe-\(persistenceID)"
        ExternalMemoryPreferences.save([probePath], to: isolatedDefaults, notify: false)
        #expect(ExternalMemoryPreferences.load(from: isolatedDefaults) == [probePath])
        let otherSuite = ExternalMemoryPreferences.defaultsSuiteName(
            for: ["OHM_ISOLATED_PERSISTENCE_ID": "other-\(persistenceID)"])
        let otherDefaults = UserDefaults(suiteName: otherSuite)!
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        #expect(ExternalMemoryPreferences.load(from: otherDefaults).isEmpty)
    }

    @Test("Cached folder scan reuses results until files are added, modified, or the root is swapped")
    func cachedScanInvalidatesOnAddModifyAndSymlinkSwap() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-ext-mem-cache-\(UUID().uuidString)", isDirectory: true)
        let notesDir = root.appendingPathComponent("notes", isDirectory: true)
        let subDir = notesDir.appendingPathComponent("nested", isDirectory: true)
        let decoyDir = root.appendingPathComponent("decoy", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: decoyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let alphaURL = notesDir.appendingPathComponent("alpha.md")
        try "# Alpha\nOriginal alpha guidance".write(to: alphaURL, atomically: true, encoding: .utf8)
        try "# Alpha\nDecoy injected guidance".write(
            to: decoyDir.appendingPathComponent("alpha.md"), atomically: true, encoding: .utf8)

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        ExternalMemoryPreferences.save([notesDir.path], to: defaults, notify: false)

        let index = ExternalMemoryIndex(pinSuite: suite)
        let first = await index.candidates(in: [notesDir.path], query: "alpha guidance", limit: 5)
        #expect(first.count == 1)
        #expect(first[0].verifiedOnDisk)
        #expect(await index.scanCount == 1)

        // Second query with unchanged directory tree reuses the cached scan without re-enumerating.
        let cached = await index.candidates(in: [notesDir.path], query: "alpha guidance", limit: 5)
        #expect(cached.count == 1)
        #expect(cached[0].verifiedOnDisk)
        #expect(await index.scanCount == 1)

        // Adding a file in root is picked up immediately without re-reading unchanged files.
        try "# Beta\nFresh beta note".write(
            to: notesDir.appendingPathComponent("beta.md"), atomically: true, encoding: .utf8)
        let afterAdd = await index.candidates(in: [notesDir.path], query: "fresh beta", limit: 5)
        #expect(afterAdd.count == 1)

        // Adding a file in a nested subdirectory is picked up incrementally by FSEvents (or subdir stamps off-macOS).
        try "# Nested\nDeep nested delta note".write(
            to: subDir.appendingPathComponent("delta.md"), atomically: true, encoding: .utf8)
        var afterNested: [MemoryRouteCandidate] = []
        for _ in 0..<40 {
            afterNested = await index.candidates(
                in: [notesDir.path], query: "deep nested delta", limit: 5)
            if !afterNested.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(afterNested.count == 1)

        // In-place modification (atomically: false) is picked up without full-vault rescanning.
        try Data("# Alpha\nUpdated in-place zirconium note".utf8).write(to: alphaURL, options: [])
        var afterModify: [MemoryRouteCandidate] = []
        for _ in 0..<40 {
            afterModify = await index.candidates(in: [notesDir.path], query: "zirconium", limit: 5)
            if !afterModify.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(afterModify.count == 1)
        #expect(afterModify[0].excerpt.contains("Updated in-place"))

        // Swapping the root directory for a symlink rejects immediately and never serves decoy or cached entries.
        try FileManager.default.removeItem(at: notesDir)
        try FileManager.default.createSymbolicLink(atPath: notesDir.path, withDestinationPath: decoyDir.path)
        let afterSymlink = await index.candidates(
            in: [notesDir.path], query: "alpha decoy zirconium", limit: 5)
        #expect(afterSymlink.isEmpty)
    }
}
