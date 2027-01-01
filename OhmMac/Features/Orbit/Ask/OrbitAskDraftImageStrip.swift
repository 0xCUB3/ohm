import ImageIO
import OhmCore
import SwiftUI

/// The pictures the next prompt goes with, side by side as thumbnails that open in Quick Look and can be removed.
struct OrbitAskDraftImageStrip: View {
    // MARK: - Variables

    let pictures: [BrowserAskAttachment]
    let selectedID: String?
    let onOpen: (BrowserAskAttachment) -> Void
    let onRemove: (BrowserAskAttachment) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        let ids = pictures.map(\.id.uuidString)
        OrbitAskDraftScroller(axis: .horizontal, ids: ids, selectedID: selectedID, fadeLength: 28) {
            HStack(spacing: 6) {
                ForEach(pictures) { picture in
                    OrbitAskDraftImageTile(
                        picture: picture, isSelected: picture.id.uuidString == selectedID,
                        onOpen: { onOpen(picture) }, onRemove: { onRemove(picture) }
                    )
                    .id(picture.id.uuidString)
                    .transition(OhmMotion.inPlaceTransition)
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: ids)
        }
        .accessibilityIdentifier("orbit-ask-draft-pictures")
    }
}

// MARK: - Tile

private struct OrbitAskDraftImageTile: View {
    // MARK: - Static Variables

    private static let size: CGFloat = 48
    private static let removeSize: CGFloat = 16
    private static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 6 << 20
        return cache
    }()

    // MARK: - Variables

    let picture: BrowserAskAttachment
    let isSelected: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var decoded: CGImage?
    @State private var isRemoveHovered = false

    private var pixels: Int { Int((Self.size * displayScale).rounded(.up)) }
    private var cacheKey: String { "\(picture.id)|\(pixels)" }

    // MARK: - Body

    var body: some View {
        Button(action: onOpen) {
            thumbnail
                .frame(width: Self.size, height: Self.size)
                .clipShape(Self.shape)
                .overlay {
                    Self.shape.strokeBorder(.separator, lineWidth: 0.5)
                    if isSelected { Self.shape.strokeBorder(Color.accentColor, lineWidth: 2) }
                }
        }
        .buttonStyle(OrbitPressButtonStyle(cornerRadius: 10))
        .pointerStyle(.zoomIn)
        .help(Text(verbatim: picture.filename))
        .accessibilityLabel(Text(verbatim: picture.filename))
        .accessibilityHint("Quick Look")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .topTrailing) { removeButton }
        .contextMenu {
            Group {
                Button("Quick Look", systemImage: "eye", action: onOpen)
                Button("Remove", systemImage: "xmark.circle", action: onRemove)
            }
            .labelStyle(.titleAndIcon)
        }
        .task(id: cacheKey) {
            let image = await Self.decode(at: picture.path, pixels: pixels, key: cacheKey)
            if !Task.isCancelled { decoded = image }
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var thumbnail: some View {
        if let image = decoded ?? Self.cache.object(forKey: cacheKey as NSString) {
            Image(decorative: image, scale: displayScale).resizable().interpolation(.high).scaledToFill()
        } else {
            Rectangle().fill(.fill.tertiary)
                .overlay { Image(systemName: picture.symbolName).foregroundStyle(.secondary) }
        }
    }

    private var removeButton: some View {
        Button(action: onRemove) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(isRemoveHovered ? .primary : .secondary)
                .frame(width: Self.removeSize, height: Self.removeSize)
                .background(.regularMaterial, in: .circle)
                .overlay { Circle().strokeBorder(.separator, lineWidth: 0.5) }
                .padding(3)
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94))
        .onHover { isRemoveHovered = $0 }
        .help("Remove")
        .accessibilityLabel("Remove \(picture.filename)")
    }

    // MARK: - Actions - Decoding

    /// Decodes just enough of the picture to fill a tile. A long screenshot keeps its short side sharp, up to a limit.
    @concurrent
    nonisolated private static func decode(at path: String, pixels: Int, key: String) async -> CGImage? {
        if let kept = cache.object(forKey: key as NSString) { return kept }
        guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil) else { return nil }
        let look = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let (width, height) = (
            look?[kCGImagePropertyPixelWidth] as? Double ?? 1, look?[kCGImagePropertyPixelHeight] as? Double ?? 1
        )
        let stretch = min(max(width, height) / max(min(width, height), 1), 4)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int((Double(pixels) * stretch).rounded(.up)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
    }
}
