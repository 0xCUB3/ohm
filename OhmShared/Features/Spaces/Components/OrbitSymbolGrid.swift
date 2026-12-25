import SwiftUI

/// Every icon at once, the chosen one marked, as Safari shows a profile's.
struct OrbitSymbolGrid: View {
    // MARK: - Static Variables

    private static let symbols = [
        "house", "briefcase", "book", "graduationcap", "airplane", "cart", "hammer", "heart", "leaf", "music.note",
        "gamecontroller", "star",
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
        let isKnown = selection.isEmpty || Self.symbols.contains(selection)
        LazyVGrid(columns: Self.gridColumns, spacing: 6) {
            ForEach(isKnown ? Self.symbols : [selection] + Self.symbols.dropLast(), id: \.self) { name in
                let isChosen = name == selection
                Button {
                    selection = name
                } label: {
                    Image(systemName: name)
                        .frame(maxWidth: .infinity, minHeight: Self.height)
                        .foregroundStyle(isChosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .background(
                            isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.quaternary),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: name))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Icon")
    }
}
