import AVKit
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The files a turn shows that are on the paired Mac it ran on.
struct OrbitAskHostFiles: Equatable {
    let ask: AskSessionStore
    /// Nil when that Mac doesn't have the chat, such as one that went on elsewhere.
    let chat: AskFileCache.Chat?
    /// Nil when the Mac is no longer linked.
    let macName: String?
    let isReachable: Bool
    let isRunning: Bool

    static func == (one: Self, other: Self) -> Bool {
        one.chat == other.chat && one.macName == other.macName && one.isReachable == other.isReachable
            && one.isRunning == other.isRunning
    }

    @MainActor
    func kept(_ path: String, pixels: Int?) async -> URL? {
        guard let chat else { return nil }
        return await ask.files.kept(path, of: chat, pixels: pixels)
    }

    @MainActor
    func file(_ path: String, pixels: Int?) async -> AskFileCache.Answer {
        guard let chat else { return macName == nil ? .refused : .away }
        return await ask.files.file(path, of: chat, pixels: pixels) { [ask] in
            try await ask.remote.file($0, on: $1)
        }
    }
}

extension EnvironmentValues {
    /// Nil where a turn's files are on this device.
    @Entry var orbitAskHostFiles: OrbitAskHostFiles?
}

/// A picture, video or sound in a reply. One on this device or on the paired Mac the chat runs on shows at once; one on the web waits for the person, since
/// asking for it could tell its site what the agent read. Nothing plays by itself.
struct OrbitAskPictureView: View {
    // MARK: - Types

    private enum Load {
        case waiting, loading, missing
        /// It is on a paired Mac that is away.
        case away(String)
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
    @Environment(\.orbitAskHostFiles) private var files
    /// The copy that shows of a file on a paired Mac.
    @State private var copy: URL?
    @State private var isOpening = false

    private var path: String? { OrbitAskMarkdown.path(of: source) }
    private var url: URL? { path.map { URL(filePath: $0) } ?? URL(string: source) }
    /// As many as the picture ever shows.
    private var pixels: Int? { isPlayable ? nil : Int(800 * displayScale) }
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
            case .away(let mac):
                Label("On \(mac)", systemImage: symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(name.isEmpty ? Text("On \(mac)") : Text("\(name), on \(mac)"))
            }
        }
        // Again once its Mac is back, and once the turn that may still be making it is over.
        .task(id: files) { if !isRemote { await read() } }
    }

    // MARK: - Actions - Subviews

    private func picture(_ image: CGImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Image(image, scale: displayScale, label: Text(verbatim: name))
            .resizable()
            .modifier(
                OrbitAskPictureFrame(
                    size: CGSize(width: image.width, height: image.height), scale: displayScale, tallest: tallest)
            )
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            .contentShape(shape)
            .overlay {
                if isOpening { OrbitQuietProgressRing(size: 20).padding(8).background(.regularMaterial, in: Circle()) }
            }
            .onTapGesture { if path != nil { Task { previewed = await original() } } }
            .quickLookPreview($previewed)
            .contextMenu {
                Button("Copy Image", systemImage: "doc.on.doc") {
                    Task {
                        let whole = path == nil ? nil : await original().flatMap { Self.picture(in: $0) }
                        if let png = (whole ?? image).ohmPNG { OrbitAskMarkdownView.copyImage(png) }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            #if os(macOS)
                .onDrag {
                    url.flatMap { $0.isFileURL && files == nil ? NSItemProvider(contentsOf: $0) : nil }
                        ?? NSItemProvider()
                }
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
            .modifier(OrbitAskPictureFrame(size: size, scale: displayScale, tallest: tallest))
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

    /// The file as it is, brought from its Mac when it has to be, or the copy that shows while that is away.
    private func original() async -> URL? {
        guard let files, let path else { return url }
        isOpening = true
        defer { isOpening = false }
        guard case .file(let whole) = await files.file(path, pixels: nil) else { return copy }
        return whole
    }

    private func read() async {
        if case .waiting = load { load = .loading }
        guard let files, let path else { return await show(url) }
        if copy == nil, let kept = await files.kept(path, pixels: pixels) { await show(kept, asCopy: true) }
        let answer = await files.file(path, pixels: pixels)
        guard !Task.isCancelled else { return }
        switch answer {
        case .file(let file): if file != copy { await show(file, asCopy: true) }
        case .away:
            if copy == nil { load = files.macName.map(Load.away) ?? .missing }
            // One that is there may only have been busy. One that isn't is asked once it is back.
            guard files.isReachable, (try? await Task.sleep(for: .seconds(10))) != nil else { return }
            await read()
        // The Mac may not have it yet while the reply is still coming.
        case .refused: if !files.isRunning { (copy, load) = (nil, .missing) }
        }
    }

    private func show(_ file: URL?, asCopy: Bool = false) async {
        guard let file else {
            load = .missing
            return
        }
        if asCopy { copy = file }
        if isPlayable {
            load = await readPlayable(at: file)
            return
        }
        let isRemote = isRemote
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            // None of the person's cookies go along.
            isRemote
                ? (try? await URLSession(configuration: .ephemeral).data(from: file).0).flatMap {
                    Self.picture(in: CGImageSourceCreateWithData($0 as CFData, nil), pixels: 2_400)
                } : Self.picture(in: file, pixels: 2_400)
        }.value
        load = image.map(Load.shown) ?? .missing
    }

    nonisolated private static func picture(in file: URL, pixels: Int? = nil) -> CGImage? {
        picture(in: CGImageSourceCreateWithURL(file as CFURL, nil), pixels: pixels)
    }

    nonisolated private static func picture(in source: CGImageSource?, pixels: Int?) -> CGImage? {
        guard let source else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        options[kCGImageSourceThumbnailMaxPixelSize] = pixels
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// As large as a picture is, in the room there is, and never larger than it on any side.
private struct OrbitAskPictureFrame: ViewModifier {
    /// In pixels.
    let size: CGSize
    let scale: CGFloat
    let tallest: CGFloat

    func body(content: Content) -> some View {
        let shape = size.width / max(size.height, 1)
        content
            .aspectRatio(shape, contentMode: .fit)
            .frame(maxWidth: min(size.width / scale, tallest * shape))
            .fixedSize(horizontal: false, vertical: true)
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
