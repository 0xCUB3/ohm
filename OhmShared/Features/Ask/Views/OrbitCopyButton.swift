import SwiftUI

/// Minimal copy button shared across macOS and iOS Ask replies, code blocks, and context menus.
struct OrbitCopyButton: View {
    // MARK: - Variables

    let text: String
    var label: String = "Copy"
    var copiedLabel: String = "Copied"
    var compact: Bool = false
    var onCopied: (() -> Void)? = nil

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    private var activeLabel: String {
        copied ? copiedLabel : label
    }

    // MARK: - Body

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: compact ? 10 : 11, weight: .medium))
                if !compact || copied {
                    Text(verbatim: activeLabel)
                        .font(.system(size: compact ? 11 : 11.5, weight: .medium))
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, compact ? 4 : 6)
            .frame(minHeight: compact ? 18 : 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: activeLabel))
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }

    // MARK: - Actions

    private func copy() {
        OrbitAskMarkdownView.copyString(text)
        copied = true
        onCopied?()
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}
