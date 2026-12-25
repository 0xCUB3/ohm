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

        let index = ExternalMemoryIndex()
        let initial = await index.candidates(
            in: [notesDir.path], query: "alpha architecture", limit: 5, pins: pins)
        #expect(initial.count == 1)
        #expect(initial[0].excerpt.contains("Important alpha"))

        // Replace approved root directory with a symlink pointing to decoyDir.
        try FileManager.default.removeItem(at: notesDir)
        try FileManager.default.createSymbolicLink(atPath: notesDir.path, withDestinationPath: decoyDir.path)

        #expect(!savedPin.matches(path: notesDir.path))
        let afterSymlink = await index.candidates(
            in: [notesDir.path], query: "alpha decoy", limit: 5, pins: pins)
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
        let pins = ExternalMemoryPreferences.loadPins(from: defaults)
        let index = ExternalMemoryIndex()
        let first = await index.candidates(in: [notesDir.path], query: "beta", limit: 5, pins: pins)
        #expect(first.count == 1)

        // Move away and recreate a distinct directory at the same path.
        let moved = root.appendingPathComponent("notes-old", isDirectory: true)
        try FileManager.default.moveItem(at: notesDir, to: moved)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try "# Beta\nSwapped beta note".write(
            to: notesDir.appendingPathComponent("beta.md"), atomically: true, encoding: .utf8)

        let afterSwap = await index.candidates(in: [notesDir.path], query: "beta swapped", limit: 5, pins: pins)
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

        let firstIndex = ExternalMemoryIndex()
        let first = await firstIndex.candidates(
            in: [notesDir.path], query: "gamma", limit: 5, defaultsSuite: suite)
        #expect(first.count == 1)
        let persistedPin = try #require(ExternalMemoryPreferences.loadPins(from: defaults)[notesDir.path])
        #expect(persistedPin.matches(path: notesDir.path))

        // Replace directory with a distinct inode and query from a fresh index instance.
        let moved = root.appendingPathComponent("notes-old", isDirectory: true)
        try FileManager.default.moveItem(at: notesDir, to: moved)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try "# Gamma\nSubstituted gamma note".write(
            to: notesDir.appendingPathComponent("gamma.md"), atomically: true, encoding: .utf8)

        let reloadedIndex = ExternalMemoryIndex()
        let afterReload = await reloadedIndex.candidates(
            in: [notesDir.path], query: "gamma substituted", limit: 5, defaultsSuite: suite)
        #expect(afterReload.isEmpty)
    }
}
