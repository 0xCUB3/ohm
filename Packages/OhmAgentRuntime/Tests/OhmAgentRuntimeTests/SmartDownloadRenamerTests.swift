import Foundation
import Testing
@testable import OhmAgentRuntime

private typealias Context = SmartDownloadRenamer.DownloadContext

private struct ModelDown: Error {}

private actor CallCounter {
    private(set) var calls = 0
    func hit() { calls += 1 }
}

/// 2026-12-12 12:00 UTC, rendered in UTC so the date stamp is stable on any machine.
private let renamer = SmartDownloadRenamer(
    now: { Date(timeIntervalSince1970: 1_797_076_800) }, timeZone: TimeZone(identifier: "UTC")!)

@Suite("Smart download renamer")
struct SmartDownloadRenamerTests {
    // MARK: - Pre-filter

    @Test("Clean, human-readable names skip renaming", arguments: [
        "Quarterly-Report-2026.pdf", "ohm-architecture.md", "Resume.pdf", "Aurora 16 Pro Spec Sheet.pdf",
        "tax_return_2025.PDF", "Windows11Pro.iso", "Project Backup.tar.gz", "Next.js Handbook.epub",
    ])
    func cleanNamesPass(_ name: String) {
        #expect(!renamer.needsRenaming(name))
    }

    @Test("Cryptic, generic and unsafe names need renaming", arguments: [
        "a4e165a8-b23e.pdf", "0b0b0b0b-0000-4000-8000-000000000000.zip", "IMG_4821.PNG", "DSC01234.JPG",
        "PXL_20261212_183012345.jpg", "CleanShot 2026-12-12 at 5.21.32 PM.png", "Screenshot 2026-12-12 at 09.14.02.png",
        "download.pdf", "download (2).pdf", "document (3).pdf", "export.csv", "file.zip", "untitled",
        "20261212_00049182_v2(1).pdf", "8f3a9c2e7b1d.pdf", "report_8f3a9c2e7b1d4f6a9e0c.pdf", "Xk92jfLq0aZ7.bin",
        "../../etc/passwd", ".hidden.pdf", "a:b.pdf", "",
    ])
    func crypticNamesNeedRenaming(_ name: String) {
        #expect(renamer.needsRenaming(name))
    }

    @Test("A clean name returns instantly without calling the model")
    func cleanNameIsANoOp() async {
        let counter = CallCounter()
        let result = await renamer.suggestFilename(
            for: Context(originalFilename: "Quarterly-Report-2026.pdf", pageTitle: "Something Else"),
            onDeviceGenerator: { _ in await counter.hit(); return "Model Title" })
        #expect(result == .init(suggestedFilename: "Quarterly-Report-2026.pdf", wasRenamed: false, reason: "already clean"))
        #expect(await counter.calls == 0)
    }

    // MARK: - Pipeline

    @Test("A UUID name takes the page title, minus the site's own suffix")
    func uuidUsesPageTitle() async {
        let result = await renamer.suggestFilename(for: Context(
            originalFilename: "a4e165a8-b23e.pdf", sourceURL: URL(string: "https://www.shopco.com/files/a4e165a8"),
            pageTitle: "Aurora 16 Pro Spec Sheet | ShopCo"))
        #expect(result == .init(suggestedFilename: "Aurora 16 Pro Spec Sheet.pdf", wasRenamed: true, reason: "page title"))
    }

    @Test("A title suffix that isn't the site's name is kept")
    func unrelatedSuffixKept() async {
        let result = await renamer.suggestFilename(for: Context(
            originalFilename: "20261212_00049182_v2(1).pdf", sourceURL: URL(string: "https://board.example.org/d/1"),
            pageTitle: "Board Deck - Q3 Results"))
        #expect(result.suggestedFilename == "Board Deck - Q3 Results.pdf")
    }

    @Test("The on-device model wins over the page title, and the extension is normalized")
    func cameraNameUsesModel() async {
        let result = await renamer.suggestFilename(
            for: Context(originalFilename: "IMG_4821.PNG", pageTitle: "Photos"),
            onDeviceGenerator: { context in
                #expect(context.originalFilename == "IMG_4821.PNG")
                return "  \"Sunset over Golden Gate\"\n"
            })
        #expect(result == .init(suggestedFilename: "Sunset over Golden Gate.png", wasRenamed: true, reason: "on-device model"))
    }

    @Test("Without a title, a generic name falls back to the source domain and date")
    func genericNameUsesDomainAndDate() async {
        let result = await renamer.suggestFilename(for: Context(
            originalFilename: "download (2).pdf", sourceURL: URL(string: "https://www.example.com/get?id=9")))
        #expect(result == .init(
            suggestedFilename: "example.com 2026-12-12.pdf", wasRenamed: true, reason: "source domain and date"))
    }

    @Test("With no usable context the original name is kept silently")
    func nothingBetterIsANoOp() async {
        for name in ["IMG_4821.PNG", "export.csv"] {
            let result = await renamer.suggestFilename(for: Context(originalFilename: name, pageTitle: "download"))
            #expect(result == .init(suggestedFilename: name, wasRenamed: false, reason: "no better name"))
        }
    }

    @Test("A model failure or a junk answer falls back without throwing")
    func modelFailureFallsBack() async {
        let thrown = await renamer.suggestFilename(
            for: Context(originalFilename: "document (3).pdf", pageTitle: "Lease Agreement"),
            onDeviceGenerator: { _ in throw ModelDown() })
        #expect(thrown == .init(suggestedFilename: "Lease Agreement.pdf", wasRenamed: true, reason: "page title"))

        for junk: String? in [nil, "", "Document", "IMG_0001", "a4e165a8-b23e", "../.."] {
            let result = await renamer.suggestFilename(
                for: Context(originalFilename: "document (3).pdf", pageTitle: "Lease Agreement"),
                onDeviceGenerator: { _ in junk })
            #expect(result.reason == "page title")
        }

        let bare = await renamer.suggestFilename(
            for: Context(originalFilename: "file.zip"), onDeviceGenerator: { _ in throw ModelDown() })
        #expect(bare == .init(suggestedFilename: "file.zip", wasRenamed: false, reason: "no better name"))
    }

    // MARK: - Safety

    @Test("Path traversal and illegal characters in a page title are stripped")
    func maliciousTitleSanitized() async {
        let result = await renamer.suggestFilename(for: Context(
            originalFilename: "download.pdf", pageTitle: "../../etc/passwd: \u{202E}fdp.exe\u{0007} <x>|\\ Invoice"))
        let name = result.suggestedFilename
        #expect(result.wasRenamed)
        #expect(name.hasSuffix(".pdf"))
        #expect(!name.hasPrefix("."))
        for bad in ["/", "\\", "..", ":", "<", ">", "|", "\u{202E}", "\u{0007}"] {
            #expect(!name.contains(bad), "\(bad) leaked into \(name)")
        }
        #expect(name == "etc passwd fdp.exe x Invoice.pdf")
    }

    @Test("Model output is sanitized: separators, colons, control chars, leading dots, stray extensions")
    func maliciousModelOutputSanitized() async {
        let cases: [(String, String)] = [
            ("../../Library/LaunchAgents/evil", "Library LaunchAgents evil.png"),
            (".bashrc Backup", "bashrc Backup.png"),
            ("Trip: Day 1\tBeach\u{0000}", "Trip Day 1 Beach.png"),
            ("Golden Gate Sunset.exe", "Golden Gate Sunset.png"),
            ("Golden Gate Sunset.PNG", "Golden Gate Sunset.png"),
            ("C:\\Windows\\System32 Photo", "C Windows System32 Photo.png"),
        ]
        for (output, expected) in cases {
            let result = await renamer.suggestFilename(
                for: Context(originalFilename: "IMG_4821.PNG"), onDeviceGenerator: { _ in output })
            #expect(result.suggestedFilename == expected)
        }
    }

    @Test("A malicious original name with no context is still made safe")
    func unsafeOriginalSanitized() async {
        let result = await renamer.suggestFilename(for: Context(originalFilename: "../../etc/passwd"))
        #expect(result == .init(suggestedFilename: "etc passwd", wasRenamed: true, reason: "sanitized unsafe name"))
    }

    @Test("Names are capped at 64 characters before the extension, at a word break")
    func lengthCapped() async {
        let title = String(repeating: "Annual Shareholder Letter ", count: 10)
        let result = await renamer.suggestFilename(for: Context(originalFilename: "download.pdf", pageTitle: title))
        let stem = String(result.suggestedFilename.dropLast(4))
        #expect(result.suggestedFilename.hasSuffix(".pdf"))
        #expect(stem.count <= SmartDownloadRenamer.maxStemLength)
        #expect(stem.hasPrefix("Annual Shareholder Letter"))
        #expect(!stem.hasSuffix(" "))
        #expect(SmartDownloadRenamer.sanitize(String(repeating: "x", count: 200))?.count == 64)
    }

    // MARK: - Extensions

    @Test("The original extension is always kept, compound ones included")
    func extensionPreserved() async {
        let cases: [(String, String)] = [
            ("8f3a9c2e7b1d.tar.gz", "Release Notes.tar.gz"),
            ("export.CSV", "Release Notes.csv"),
            ("download.TAR.BZ2", "Release Notes.tar.bz2"),
            ("a4e165a8-b23e.pdf", "Release Notes.pdf"),
        ]
        for (original, expected) in cases {
            let result = await renamer.suggestFilename(
                for: Context(originalFilename: original), onDeviceGenerator: { _ in "Release Notes" })
            #expect(result.suggestedFilename == expected)
        }
    }

    @Test("A name with no extension borrows one from the MIME type")
    func extensionFromMIMEType() async {
        let result = await renamer.suggestFilename(for: Context(
            originalFilename: "download", pageTitle: "Lease Agreement", mimeType: "application/pdf; charset=binary"))
        #expect(result.suggestedFilename == "Lease Agreement.pdf")
    }

    // MARK: - Destination

    @Test("uniqueDestinationURL never overwrites and stays inside the directory")
    func uniqueDestination() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SmartDownloadRenamerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func touch(_ url: URL) throws { try Data("x".utf8).write(to: url) }

        let first = renamer.uniqueDestinationURL(in: dir, filename: "Report.pdf")
        #expect(first.lastPathComponent == "Report.pdf")
        try touch(first)
        let second = renamer.uniqueDestinationURL(in: dir, filename: "Report.pdf")
        #expect(second.lastPathComponent == "Report 2.pdf")
        try touch(second)
        #expect(renamer.uniqueDestinationURL(in: dir, filename: "Report.pdf").lastPathComponent == "Report 3.pdf")

        try touch(dir.appendingPathComponent("Backup.tar.gz"))
        #expect(renamer.uniqueDestinationURL(in: dir, filename: "Backup.tar.gz").lastPathComponent == "Backup 2.tar.gz")

        try touch(dir.appendingPathComponent("README"))
        #expect(renamer.uniqueDestinationURL(in: dir, filename: "README").lastPathComponent == "README 2")

        let escaped = renamer.uniqueDestinationURL(in: dir, filename: "../../etc/passwd")
        #expect(escaped.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(escaped.lastPathComponent == "etc passwd")
    }
}
