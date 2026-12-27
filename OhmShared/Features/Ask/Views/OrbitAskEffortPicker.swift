import SwiftUI

/// Flyout picker for choosing an Agents model's reasoning effort. Filled in by W47B.
struct OrbitAskEffortPicker: View {
    // MARK: - Variables

    let efforts: [BrowserAskEffort]
    let selectedEffortID: String?
    let onSelect: (BrowserAskEffort) -> Void
    var onDismiss: (() -> Void)?

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(efforts) { effort in
                OrbitFlyoutRow(
                    isSelected: effort.id == selectedEffortID,
                    isHighlighted: false,
                    action: {
                        onSelect(effort)
                        onDismiss?()
                    }
                ) {
                    Text(verbatim: effort.title)
                } trailing: {
                    EmptyView()
                }
            }
        }
        .padding(OrbitFlyout.inset)
        .frame(width: 184)
    }
}
