import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension BrowserAskInlineMathCache {
    // MARK: - Actions

    @MainActor
    static func renderImage<Content: View>(from renderer: ImageRenderer<Content>) -> Image? {
        renderer.nsImage.map(Image.init(nsImage:))
    }
}

extension OrbitAskMarkdownView {
    // MARK: - Static Variables

    @MainActor
    static var cardBackground: Color {
        Color(nsColor: .controlBackgroundColor)
    }

    // MARK: - Actions

    @MainActor
    static func copyString(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension OrbitAskChartCard {
    // MARK: - Actions

    @MainActor
    static func savePNG<ChartContent: View>(
        spec: OrbitAskChartSpec,
        chart: ChartContent,
        colorScheme: ColorScheme
    ) -> Bool {
        let renderTarget = VStack(alignment: .leading, spacing: 10) {
            if let title = spec.title {
                Text(verbatim: title)
                    .font(.system(size: 15, weight: .semibold))
            }
            if let subtitle = spec.subtitle {
                Text(verbatim: subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            chart
                .frame(width: 600, height: 280)
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, colorScheme)

        let renderer = ImageRenderer(content: renderTarget)
        renderer.scale = 2.0
        guard let image = renderer.nsImage,
            let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff),
            let pngData = rep.representation(using: .png, properties: [:])
        else { return false }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let slug = (spec.title ?? "ohm-chart")
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        panel.nameFieldStringValue = "\(slug.isEmpty ? "ohm-chart" : slug).png"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        try? pngData.write(to: url, options: .atomic)
        return true
    }
}
