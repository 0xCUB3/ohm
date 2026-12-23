import ImageIO
import QuickLook
import SwiftUI

/// A picture in a reply. One on this device shows at once; one on the web waits for the person, since asking for it
/// could tell its site what the agent read.
struct OrbitAskPictureView: View {
    // MARK: - Types

    private enum Load {
        case waiting, loading, missing
        case shown(CGImage)
    }

    // MARK: - Variables

    let name: String
    let source: String
    var tallest: CGFloat = 420

    @Environment(\.displayScale) private var displayScale
    @State private var load = Load.waiting
    @State private var previewed: URL?

    private var url: URL? {
        source.hasPrefix("/") ? URL(fileURLWithPath: source.removingPercentEncoding ?? source) : URL(string: source)
    }
    private var isRemote: Bool { url?.scheme == "https" || url?.scheme == "http" }

    // MARK: - Body

    var body: some View {
        Group {
            switch load {
            case .shown(let image): picture(image)
            case .waiting where isRemote:
                Button("Load Image from \(url?.host() ?? "")", systemImage: "photo") { Task { await read() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            case .waiting, .loading: OrbitQuietProgressRing(size: 14)
            case .missing:
                Label(name.isEmpty ? String(localized: "Image isn’t available") : name, systemImage: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .task { if !isRemote { await read() } }
    }

    // MARK: - Actions - Subviews

    private func picture(_ image: CGImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let natural = CGSize(width: CGFloat(image.width) / displayScale, height: CGFloat(image.height) / displayScale)
        return Image(image, scale: displayScale, label: Text(verbatim: name))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: natural.width, maxHeight: min(tallest, natural.height), alignment: .leading)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            .contentShape(shape)
            .onTapGesture { if url?.isFileURL == true { previewed = url } }
            .quickLookPreview($previewed)
            .contextMenu {
                Button("Copy Image", systemImage: "doc.on.doc") {
                    if let png = image.ohmPNG { OrbitAskMarkdownView.copyImage(png) }
                }
                .labelStyle(.titleAndIcon)
            }
            #if os(macOS)
                .onDrag { url.flatMap { $0.isFileURL ? NSItemProvider(contentsOf: $0) : nil } ?? NSItemProvider() }
            #endif
    }

    // MARK: - Actions

    private func read() async {
        guard let url else {
            load = .missing
            return
        }
        load = .loading
        let isRemote = isRemote
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let data: Data?
            if isRemote {
                // None of the person's cookies go along.
                data = try? await URLSession(configuration: .ephemeral).data(from: url).0
            } else {
                data = try? Data(contentsOf: url)
            }
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_400,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        load = image.map(Load.shown) ?? .missing
    }
}
