import SwiftUI

struct BrowserExtensionSpaceSelectionList: View {
    let spaces: [BrowserSpaceIdentity]
    @Binding var selection: Set<UUID>

    private var availableIDs: Set<UUID> { Set(spaces.map(\.id)) }
    private var selectedCount: Int { selection.intersection(availableIDs).count }
    private var allSelected: Bool { !spaces.isEmpty && selectedCount == spaces.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if spaces.isEmpty {
                Text(
                    "No other Spaces are available. Unlock a Space to include it; Spaces that already have this extension are excluded."
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("\(selectedCount) of \(spaces.count) selected")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        if allSelected {
                            selection.subtract(availableIDs)
                        } else {
                            selection.formUnion(availableIDs)
                        }
                    } label: {
                        if allSelected { Text("Deselect All") } else { Text("Select All") }
                    }
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(spaces) { space in
                            Toggle(
                                isOn: Binding(
                                    get: { selection.contains(space.id) },
                                    set: { selected in
                                        if selected { selection.insert(space.id) } else { selection.remove(space.id) }
                                    }
                                )
                            ) {
                                HStack(spacing: 8) {
                                    Image(
                                        systemName: space.symbol.isEmpty
                                            ? "circle.grid.2x2" : space.symbol
                                    )
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                                    .accessibilityHidden(true)
                                    Text(verbatim: space.name)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 8)
                            if space.id != spaces.last?.id { Divider() }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
            }
        }
    }
}
