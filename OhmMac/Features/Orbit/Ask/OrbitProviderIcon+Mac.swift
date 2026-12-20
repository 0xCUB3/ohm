import AppKit
import SwiftUI

extension OrbitProviderIcon {
    // MARK: - Actions

    @MainActor
    static func macBrandImage(for kind: String, size: CGFloat, muted: Bool) -> Image? {
        OrbitProviderIconCache.image(for: kind, size: size, muted: muted).map(Image.init(nsImage:))
    }
}

// MARK: - Cached Retina NSImage Renderer

@MainActor
private enum OrbitProviderIconCache {
    // MARK: - Types

    private struct Key: Hashable {
        let kind: String
        let tenthsOfPoint: Int
        let muted: Bool
        let scaleTenths: Int
    }

    // MARK: - Static Variables

    private static let supportedKinds: Set<String> = ["antigravity", "claude", "codex", "pi", "fx"]
    private static var cache: [Key: NSImage] = [:]

    // MARK: - Actions

    static func image(for kind: String, size: CGFloat, muted: Bool) -> NSImage? {
        guard supportedKinds.contains(kind) else { return nil }
        let scale = max(2.0, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2.0)
        let key = Key(
            kind: kind,
            tenthsOfPoint: Int((size * 10).rounded()),
            muted: muted,
            scaleTenths: Int((scale * 10).rounded())
        )
        if let existing = cache[key] { return existing }

        let renderer = ImageRenderer(
            content: OrbitProviderIcon.brandView(for: kind, size: size, muted: muted)
                .frame(width: size, height: size)
        )
        renderer.scale = scale
        guard let image = renderer.nsImage else { return nil }
        image.size = NSSize(width: size, height: size)
        let isColoredBrand = !muted && (kind == "antigravity" || kind == "claude")
        image.isTemplate = !isColoredBrand
        cache[key] = image
        return image
    }
}
