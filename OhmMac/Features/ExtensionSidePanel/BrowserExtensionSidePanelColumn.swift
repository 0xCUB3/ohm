import SwiftUI

/// The side panel an extension opened, beside the page it belongs to.
struct BrowserExtensionSidePanelColumn: View {
    // MARK: - Static Variables

    private static let width: CGFloat = 360

    // MARK: - Variables

    let host: BrowserExtensionSidePanelHost

    var body: some View {
        if let panel = host.panel {
            HStack(spacing: 0) {
                Divider()
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        BrowserExtensionIcon(image: panel.icon, size: 16)
                        Text(verbatim: panel.title).font(.headline).lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Close Side Panel", systemImage: "xmark", action: host.close)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Close Side Panel")
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    Divider()
                    PanelDocument(view: panel.view).id(ObjectIdentifier(panel.view))
                }
            }
            .frame(width: Self.width)
        }
    }

    // MARK: - Types

    /// The engine's own view of the panel's document, which fills the column.
    private struct PanelDocument: NSViewRepresentable {
        let view: NSView

        func makeNSView(context: Context) -> NSView {
            let container = NSView()
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
            return container
        }

        func updateNSView(_ container: NSView, context: Context) {}
    }
}
