@testable import OhmMemory

extension MemorySearchIndex {
    /// Fills the table v1 wrote for its cards, which Ohm now only searches.
    func seedLegacyCards(_ cards: [(path: String, section: String, id: String, text: String)]) throws {
        let handle = try openIfNeeded()
        try inImmediateTransaction(handle) {
            for card in cards {
                try write(handle, "INSERT INTO doc_fts (path, section, block_id, content) VALUES (?, ?, ?, ?)") {
                    bindText($0, 1, card.path)
                    bindText($0, 2, card.section)
                    bindText($0, 3, card.id)
                    bindText($0, 4, card.text)
                }
            }
        }
    }
}
