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
        case video(AVPlayer, CGSize)
        /// A sound and how many seconds it lasts.
        case sound(AVPlayer, Double)
    }

    // MARK: - Variables

    let name: String
    let source: String
    var tallest: CGFloat = 420

    @Environment(\.displayScale) private var displayScale
    @State private var load = Load.waiting
    @State private var previewed: URL?
    @State private var hasStarted = false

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
            case .video(let player, let size): video(player, size: size)
            case .sound(let player, let seconds): OrbitAskSoundView(player: player, seconds: seconds, title: title)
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

    /// The player's own controls hide until they are reached for.
    private func playButton(_ player: AVPlayer) -> some View {
        Button("Play", systemImage: "play.fill") { player.play() }
            .labelStyle(.iconOnly)
            .font(.title2)
            .buttonStyle(.plain)
            .frame(width: 56, height: 56)
            .contentShape(Circle())
            .background(.regularMaterial, in: Circle())
    }

    private func video(_ player: AVPlayer, size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VideoPlayer(player: player)
            .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
            .frame(
                maxWidth: size.width / displayScale, maxHeight: min(tallest, size.height / displayScale),
                alignment: .leading
            )
            .overlay { if !hasStarted { playButton(player) } }
            .onReceive(player.publisher(for: \.timeControlStatus)) { if $0 != .paused { hasStarted = true } }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5).allowsHitTesting(false) }
            .accessibilityLabel(Text(verbatim: title))
            .onDisappear { player.pause() }
    }

    // MARK: - Actions

    private func readPlayable(at url: URL) async -> Load {
        let asset = AVURLAsset(url: url)
        guard let (canPlay, length) = try? await asset.load(.isPlayable, .duration), canPlay else { return .missing }
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
            let (size, turn) = try? await track.load(.naturalSize, .preferredTransform)
        else { return .sound(player, length.seconds) }
        return .video(player, CGRect(origin: .zero, size: size).applying(turn).size)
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

/// A sound in a reply, in one row.
private struct OrbitAskSoundView: View {
    // MARK: - Variables

    let player: AVPlayer
    let seconds: Double
    let title: String

    @State private var isPlaying = false

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            VideoPlayer(player: player)
                .frame(maxWidth: 420)
                .frame(height: 44)
                .clipShape(.rect(cornerRadius: 10, style: .continuous))
                .accessibilityLabel(Text(verbatim: title))
                .onDisappear { player.pause() }
        #else
            // The system's player has no such row here, only a black screen.
            TimelineView(.animation(minimumInterval: 0.2, paused: !isPlaying)) { _ in
                HStack(spacing: 12) {
                    Button(
                        isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill", action: turn
                    )
                    .labelStyle(.iconOnly)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 24, height: 44)
                    Slider(value: place, in: 0...max(seconds, 0.1)).accessibilityLabel(Text(verbatim: title))
                    Text(
                        Duration.seconds(isPlaying ? place.wrappedValue : seconds),
                        format: .time(pattern: .minuteSecond)
                    )
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .background(.fill.tertiary, in: .rect(cornerRadius: 14, style: .continuous))
            .onReceive(player.publisher(for: \.timeControlStatus)) { isPlaying = $0 != .paused }
            .onDisappear { player.pause() }
        #endif
    }

    // MARK: - Actions

    private var place: Binding<Double> {
        Binding {
            min(player.currentTime().seconds, seconds)
        } set: {
            player.seek(to: CMTime(seconds: $0, preferredTimescale: 600))
        }
    }

    private func turn() {
        if isPlaying { return player.pause() }
        if place.wrappedValue >= seconds - 0.05 { player.seek(to: .zero) }
        player.play()
    }
}
