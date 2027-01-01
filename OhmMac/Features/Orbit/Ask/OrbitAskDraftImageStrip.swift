import ImageIO
import OhmCore
import SwiftUI

/// The pictures the next prompt goes with, side by side as thumbnails that open in Quick Look and can be removed.
struct OrbitAskDraftImageStrip: View {
    // MARK: - Variables

    let pictures: [BrowserAskAttachment]
    let selectedID: String?
    /// Whether someone can see the pictures, which are only kept up with their files while so.
    let isWatched: Bool
    let onOpen: (BrowserAskAttachment) -> Void
    let onRemove: (BrowserAskAttachment) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        let ids = pictures.map(\.id.uuidString)
        OrbitAskDraftScroller(axis: .horizontal, ids: ids, selectedID: selectedID, fadeLength: 28) {
            LazyHStack(spacing: 6) {
                ForEach(pictures) { picture in
                    OrbitAskDraftImageTile(
                        picture: picture, isSelected: picture.id.uuidString == selectedID, isWatched: isWatched,
                        onOpen: { onOpen(picture) }, onRemove: { onRemove(picture) }
                    )
                    .id(picture.id.uuidString)
                    .transition(OhmMotion.inPlaceTransition)
                }
            }
            .frame(height: OrbitAskDraftImageTile.size)
            .animation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: ids)
        }
        .accessibilityIdentifier("orbit-ask-draft-pictures")
    }
}

// MARK: - Tile

private struct OrbitAskDraftImageTile: View {
    // MARK: - Types

    private enum Load {
        case waiting
        case shown(CGImage)
        /// The file is gone or isn't a picture that can be read.
        case missing
    }

    private struct Watch: Equatable {
        let path: String
        let pixels: Int
        let isWatched: Bool
    }

    /// Which bytes a path leads to, through any link, so a file replaced in place is read again.
    nonisolated private struct FileVersion: Hashable, Sendable {
        let device: Int32
        let file: UInt64
        let size: Int64
        let changedSeconds: Int
        let changedNanoseconds: Int

        var cacheKey: String { "\(device)|\(file)|\(size)|\(changedSeconds)|\(changedNanoseconds)" }

        init?(of path: String) {
            var info = stat()
            guard !path.isEmpty, stat(path, &info) == 0 else { return nil }
            (device, file, size) = (info.st_dev, info.st_ino, info.st_size)
            (changedSeconds, changedNanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }

        @concurrent
        static func read(of path: String) async -> Self? { Self(of: path) }
    }

    // MARK: - Static Variables

    static let size: CGFloat = 48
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
    let isWatched: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var load = Load.waiting
    @State private var isRemoveHovered = false

    private var pixels: Int { Int((Self.size * displayScale).rounded(.up)) }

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
        .task(id: Watch(path: picture.path, pixels: pixels, isWatched: isWatched)) { await follow() }
        .onDisappear { load = .waiting }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var thumbnail: some View {
        switch load {
        case .shown(let image):
            Image(decorative: image, scale: displayScale).resizable().interpolation(.high).scaledToFill()
        case .waiting: Rectangle().fill(.fill.tertiary)
        case .missing:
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

    /// Shows the file as it is now, and again whenever it changes while the tile is in view, since it is read again to
    /// be sent.
    private func follow() async {
        guard isWatched else { return }
        var (isFirst, shown) = (true, FileVersion?.none)
        while !Task.isCancelled {
            let version = await FileVersion.read(of: picture.path)
            if isFirst || version != shown {
                let image: CGImage? =
                    if let version { await Self.decode(version, at: picture.path, pixels: pixels) } else { nil }
                guard !Task.isCancelled else { return }
                load = image.map(Load.shown) ?? .missing
                (isFirst, shown) = (false, version)
            }
            try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(500))
        }
    }

    /// Decodes just enough of the picture to fill a tile. A long screenshot keeps its short side sharp, up to a limit.
    @concurrent
    nonisolated private static func decode(_ version: FileVersion, at path: String, pixels: Int) async -> CGImage? {
        let key = "\(version.cacheKey)|\(pixels)" as NSString
        if let kept = cache.object(forKey: key) { return kept }
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil) else {
            return nil
        }
        let look = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let (width, height) = (
            look?[kCGImagePropertyPixelWidth] as? Double ?? 1, look?[kCGImagePropertyPixelHeight] as? Double ?? 1
        )
        let stretch = min(max(width, height) / max(min(width, height), 1), 4)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int((Double(pixels) * stretch).rounded(.up)),
        ]
        guard !Task.isCancelled, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
