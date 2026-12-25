import SwiftUI

/// Every icon at once, the chosen one marked, as Safari shows a profile's.
struct OrbitSymbolGrid: View {
    // MARK: - Static Variables

    private static let symbols: [(name: String, label: String)] = [
        ("house", "Home"), ("briefcase", "Work"), ("book", "Reading"), ("graduationcap", "School"),
        ("airplane", "Travel"), ("cart", "Shopping"), ("hammer", "Projects"), ("heart", "Favorites"),
        ("leaf", "Nature"), ("music.note", "Music"), ("gamecontroller", "Gaming"), ("star", "Star"),
    ]
    #if os(macOS)
        private static let height: CGFloat = 28
        private static let columns = symbols.count
    #else
        private static let height: CGFloat = 44
        private static let columns = symbols.count / 2
    #endif
    private static let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: columns)

    // MARK: - Variables

    @Binding var selection: String

    // MARK: - Body

    var body: some View {
        let isKnown = selection.isEmpty || Self.symbols.contains { $0.name == selection }
        let items = isKnown ? Self.symbols : [(selection, Self.fallbackLabel(for: selection))] + Self.symbols.dropLast()
        LazyVGrid(columns: Self.gridColumns, spacing: 6) {
            ForEach(items, id: \.name) { item in
                let isChosen = item.name == selection
                Button {
                    selection = item.name
                } label: {
                    Image(systemName: item.name)
                        .frame(maxWidth: .infinity, minHeight: Self.height)
                        .foregroundStyle(isChosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .background(
                            isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.quaternary),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(item.label))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Icon")
    }

    // MARK: - Actions - Helpers

    private static func fallbackLabel(for symbolName: String) -> String {
        symbolName.replacingOccurrences(of: ".", with: " ").localizedCapitalized
    }
}
