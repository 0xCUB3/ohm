import XCTest

@testable import Ohm

/// A note opened in Ohm draws as a page that can run nothing, and whose links lead to the files beside it.
@MainActor
final class BrowserNoteTests: XCTestCase {
    func testANoteDrawsAsAPageThatRunsNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Hello".utf8).write(to: folder.appending(path: "Sites.md"))
        let text = """
            ---
            tags: [a]
            ---
            # Trip <b>now</b>
            <!-- not
            shown --> <script>alert(1)</script>

            - [ ] Book `Sites.md`
              - [x] **Ask** [Ann](javascript:alert(2))
            1. See https://example.com/a?b=1&c=2.

            | A | B |
            |---|:-:|
            | 1 | [here](Sites.md) |

            ```html
            - [ ] <i>not a task</i>
            ```

            ![Map](map.png)
            """
        let note = BrowserNoteHTML(text, of: folder.appending(path: "Plan.md"))
        XCTAssertEqual(note.title, "Trip <b>now</b>")
        for running in ["<script", "javascript:", "<b>now", "<i>not", "not\nshown"] {
            XCTAssertFalse(note.html.contains(running), "\(running) in \(note.html)")
        }
        XCTAssertEqual(note.html.components(separatedBy: "type=\"checkbox\"").count, 3)
        let map = folder.appending(path: "map.png").absoluteString
        XCTAssertTrue(note.html.contains("<img src=\"\(map)\" alt=\"Map\">"), note.html)
        let sites = folder.appending(path: "Sites.md").absoluteString
        XCTAssertEqual(note.html.components(separatedBy: "href=\"\(sites)\"").count, 3, note.html)
        XCTAssertTrue(note.html.contains("<a href=\"https://example.com/a?b=1&amp;c=2\">"), note.html)

        let plain = BrowserNoteHTML("<a>\n# b", of: folder.appending(path: "a.txt"))
        XCTAssertEqual(plain.html, "<pre class=\"plain\">&lt;a&gt;\n# b</pre>")
    }

    func testNoteFileWatcherTearsDownCleanlyAndWakesOnChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Live.md")
        try Data("# Initial\n".utf8).write(to: file)

        // Rapid creation and deallocation without calling stop() must never abort in deinit.
        for _ in 0..<8 {
            var watcher: BrowserPage.NoteFileWatcher? = BrowserPage.NoteFileWatcher(fileURL: file) {}
            _ = watcher
            watcher = nil
        }

        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let watcher = BrowserPage.NoteFileWatcher(fileURL: file) {
            continuation.yield(())
        }
        defer {
            continuation.finish()
            watcher.stop()
        }

        // Wait for kernel registration to complete before mutating, then verify the write wakes immediately.
        let isReady = await watcher.ready()
        XCTAssertTrue(isReady)
        var iterator = changes.makeAsyncIterator()
        try Data("# Updated\n".utf8).write(to: file, options: .atomic)
        let writeWake = await iterator.next()
        XCTAssertNotNil(writeWake)

        // Watching a missing directory reports readiness false without hanging.
        let missingWatcher = BrowserPage.NoteFileWatcher(
            fileURL: folder.appending(path: "missing-dir/Note.md"), onChange: {})
        let missingReady = await missingWatcher.ready()
        XCTAssertFalse(missingReady)
        missingWatcher.stop()
    }

    func testNoteFollowingPreservesFragmentJumpsAndStopsOnOtherDocuments() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let note = folder.appending(path: "Plan.md")
        let other = folder.appending(path: "Other.md")
        var fragmentComponents = try XCTUnwrap(URLComponents(url: note, resolvingAgainstBaseURL: false))
        fragmentComponents.fragment = "section-2"
        let fragmentURL = try XCTUnwrap(fragmentComponents.url)

        XCTAssertTrue(BrowserPage.stillFollowsNote(path: note.path, at: note))
        XCTAssertTrue(BrowserPage.stillFollowsNote(path: note.path, at: fragmentURL))
        XCTAssertFalse(BrowserPage.stillFollowsNote(path: note.path, at: other))
        XCTAssertFalse(BrowserPage.stillFollowsNote(path: note.path, at: URL(string: "https://example.com/Plan.md")))
        XCTAssertFalse(BrowserPage.stillFollowsNote(path: note.path, at: nil))
    }
}
