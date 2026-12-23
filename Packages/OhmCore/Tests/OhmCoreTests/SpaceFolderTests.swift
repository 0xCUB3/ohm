import Testing

@testable import OhmCore

@Suite("The note a Space's start page shows")
struct SpaceFolderTests {
    @Test(
        "Shows the title and what comes first under its headings",
        arguments: [
            (
                "# Tracker\nWhat this is for.\n## Now\n- Call\n---\n## Rules\n- Slowly",
                ["# Tracker", "## Now", "- Call"]
            ),
            ("---\ntags: [a]\n---\n# Trip\n\n## Next\n- Book", ["# Trip", "## Next", "- Book"]),
            ("# Trip\n---\nBuy tickets\nPack", ["# Trip", "Buy tickets", "Pack"]),
            ("milk\n- \neggs", ["milk", "eggs"]), ("---", []), ("", []),
        ])
    func preview(_ note: String, _ shown: [String]) {
        #expect(SpaceFolder.preview(of: note) == shown)
    }

    @Test("A chat hears of the pages its Space keeps, and nothing from a Space that keeps none")
    func keptPages() {
        let pages = ["https://cses.fi", "/prep/Book.pdf"]
        let told = SpaceFolder.agentContext(instructions: "", folder: nil, pages: pages)
        #expect(told?.contains("- https://cses.fi\n- /prep/Book.pdf") == true)
        #expect(SpaceFolder.agentContext(instructions: "", folder: nil) == nil)
    }
}
