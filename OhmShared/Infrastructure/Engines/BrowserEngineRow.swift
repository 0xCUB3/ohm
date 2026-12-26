import Foundation

/// One of the core's rows for the engine a page and its site use, as every
/// menu that offers them shows it.
struct BrowserEngineRow: Identifiable, Equatable {
    // MARK: - Variables

    let title: String
    let symbol: String
    let choice: MenuChoice
    /// Whether a checkable row is checked; nil for a row that only acts.
    let isOn: Bool?

    var id: String { "\(symbol):\(title)" }

    // MARK: - Initializers

    /// The row as `PageEngineMenu` answers it, or nil for a kind of row that
    /// menu never holds.
    init?(_ row: MenuRow) {
        switch row {
        case .menuActionRow(let action):
            guard case .symbolMenuIcon(let icon) = action.icon else { return nil }
            (title, symbol, choice, isOn) = (action.title, icon.symbol, action.choice, nil)
        case .menuToggleRow(let toggle):
            guard case .symbolMenuIcon(let icon) = toggle.icon else { return nil }
            (title, symbol, choice, isOn) = (toggle.title, icon.symbol, toggle.choice, toggle.isChecked)
        case .menuNoteRow, .menuSectionHeaderRow, .menuSeparatorRow, .menuSubmenuRow:
            return nil
        }
    }
}
