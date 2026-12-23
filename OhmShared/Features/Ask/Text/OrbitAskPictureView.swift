import AVKit
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// A picture, video or sound in a reply. One on this device shows at once; one on the web waits for the person, since
/// asking for it could tell its site what the agent read. Nothing plays by itself.
struct OrbitAskPictureView: View {
    // MARK: - Types

    private enum Load {
        case waiting, loading, missing
        case shown(CGImage)
        /// A video as large as its picture, or a sound, which has none.
        case playable(AVPlayer, CGSize?)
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
    private var type: UTType { url.flatMap { UTType(filenameExtension: $0.pathExtension) } ?? .image }
    private var title: String {
        if !name.isEmpty { return name }
        return isPlayable ? url?.lastPathComponent ?? "" : String(localized: "Image isn’t available")
    }
    private var isPlayable: Bool { type.conforms(to: .audiovisualContent) }
    private var symbol: String { !isPlayable ? "photo" : type.conforms(to: .audio) ? "waveform" : "video" }

    // MARK: - Body

    var body: some View {
        Group {
            switch load {
            case .shown(let image): picture(image)
            case .playable(let player, let size): self.player(player, size: size)
            case .waiting where isRemote:
                let host = url?.host() ?? ""
                Button(isPlayable ? "Load \(title) from \(host)" : "Load Image from \(host)", systemImage: symbol) {
                    Task { await read() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            case .waiting, .loading: OrbitQuietProgressRing(size: 14)
            case .missing:
                Label(title, systemImage: symbol)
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

    private func player(_ player: AVPlayer, size: CGSize?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        #if os(macOS)
            let bar: CGFloat = 44
        #else
            let bar: CGFloat = 88
        #endif
        let screen = VideoPlayer(player: player)
        return Group {
            if let size {
                screen.aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
                    .frame(
                        maxWidth: size.width / displayScale, maxHeight: min(tallest, size.height / displayScale),
                        alignment: .leading)
            } else {
                screen.frame(maxWidth: 420).frame(height: bar)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
        .accessibilityLabel(Text(verbatim: title))
        .onDisappear { player.pause() }
    }

    // MARK: - Actions

    private func readPlayable(at url: URL) async -> Load {
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isPlayable)) == true else { return .missing }
        let track = try? await asset.loadTracks(withMediaType: .video).first
        let (size, turn) = (try? await track?.load(.naturalSize, .preferredTransform)) ?? (.zero, .identity)
        let shown = CGRect(origin: .zero, size: size).applying(turn).size
        return .playable(AVPlayer(playerItem: AVPlayerItem(asset: asset)), shown == .zero ? nil : shown)
    }

    private func read() async {
        guard let url else {
            load = .missing
            return
        }
        load = .loading
        if isPlayable {
            load = await readPlayable(at: url)
            return
        }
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
