import SwiftUI

/// Minimal copy button shared across macOS and iOS Ask replies, code blocks, and context menus.
struct OrbitCopyButton: View {
    // MARK: - Variables

    let text: String
    var onCopied: (Bool) -> Void = { _ in }

    @State private var copied = false
    @State private var isHovering = false

    // MARK: - Body

    var body: some View {
        Button {
            OrbitAskMarkdownView.copyString(text)
            copied = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                if copied {
                    Text("Copied")
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .foregroundStyle(isHovering ? .primary : .secondary)
            #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            #else
                .padding(.horizontal, 4)
                .frame(minHeight: 18)
                .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : "Copy")
        #if os(macOS)
            .onHover { isHovering = $0 }
            .help(copied ? String(localized: "Copied") : String(localized: "Copy"))
        #endif
        #if os(iOS)
            .sensoryFeedback(.impact(weight: .light), trigger: copied) { _, isCopied in isCopied }
        #endif
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            copied = false
        }
        .onChange(of: copied) { onCopied(copied) }
    }
}
