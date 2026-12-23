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
}
