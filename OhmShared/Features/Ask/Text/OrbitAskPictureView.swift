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
    func file(
        _ path: String, pixels: Int?, onProgress: (@Sendable (_ received: Int, _ total: Int) -> Void)? = nil
    ) async -> AskFileCache.Answer {
        guard let chat else { return macName == nil ? .refused : .away }
        return await ask.files.file(
            path, of: chat, pixels: pixels,
            from: { [ask] in
                try await ask.remote.file($0, on: $1)
            },
            onProgress: onProgress)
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
        /// A picture, or only the top of a long one.
        case shown(CGImage, isTop: Bool)
        case video(AVPlayer, CGSize)
        /// A sound and how many seconds it lasts.
        case sound(AVPlayer, Double)
    }

    // MARK: - Variables

    let name: String
    let source: String
    var tallest: CGFloat = 420
    /// The page it is of.
    var page: URL?
    /// Whether it stands beside others, all of one shape.
    var isTile = false
    var hasCaption = true
    /// Pixel dimensions read when a step finished, so layouts reserve space before pixels decode.
    var knownSize: CGSize? = nil
    /// Changing this reloads a file that may have been updated at the same path.
    var refreshID: Date? = nil

    private struct LoadKey: Equatable {
        let files: OrbitAskHostFiles?
        let refreshID: Date?
    }

    @Environment(\.displayScale) private var displayScale
    @State private var load = Load.waiting
    @State private var previewed: URL?
    @State private var hasStarted = false
    @Environment(\.orbitAskHostFiles) private var files
    /// The copy that shows of a file on a paired Mac.
    @State private var copy: URL?
    @State private var isOpening = false
    @Environment(\.openURL) private var openURL
    @Environment(\.orbitAskLinks) private var links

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
            case .shown(let image, let isTop):
                VStack(alignment: .leading, spacing: 6) {
                    picture(image, isTop: isTop)
                    if hasCaption, let page { caption(of: page) }
                }
            case .video(let player, let size): video(player, size: size)
            case .sound(let player, let seconds): OrbitAskSoundView(player: player, seconds: seconds, title: title)
            case .waiting where isRemote:
                let host = url?.host() ?? ""
                Button(isPlayable ? "Load \(title) from \(host)" : "Load Image from \(host)", systemImage: symbol) {
                    Task { await read() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            case .waiting, .loading:
                if let knownSize, knownSize.width > 0, knownSize.height > 0 {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.fill.quaternary)
                        .modifier(
                            OrbitAskPictureFrame(size: knownSize, scale: displayScale, tallest: tallest)
                        )
                        .overlay { OrbitQuietProgressRing(size: 14) }
                        .modifier(OrbitAskPictureEdge())
                } else {
                    OrbitQuietProgressRing(size: 14)
                }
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
        .task(id: LoadKey(files: files, refreshID: refreshID)) { if !isRemote { await read() } }
    }

    // MARK: - Actions - Subviews

    /// The site's icon, the page's title and where it is, which open the page.
    private func caption(of page: URL) -> some View {
        let site = OrbitAskSites.host(of: page) ?? ""
        return Button {
            openURL(page)
        } label: {
            HStack(spacing: 5) {
                if let links { OrbitAskLinkIcon(site: site, sites: links.sites, size: 14) }
                if !name.isEmpty { Text(verbatim: name).lineLimit(1) }
                Text(verbatim: site).foregroundStyle(.tertiary).lineLimit(1).layoutPriority(1)
            }
            .font(.orbitAsk(12, iOS: .footnote))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { links?.sites.want(site) }
        .accessibilityLabel(Text("Open \(name.isEmpty ? site : name)"))
    }

    @ViewBuilder
    private func framed(_ image: CGImage, isTop: Bool) -> some View {
        let picture = Image(image, scale: displayScale, label: Text(verbatim: name)).resizable().interpolation(.high)
        if isTile {
            // A tall one, such as a phone's screen, stands whole in its tile.
            let isTall = image.height > image.width
            Rectangle().fill(isTall ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear))
                .aspectRatio(1.6, contentMode: .fit)
                .overlay(alignment: isTall ? .center : .top) {
                    picture.aspectRatio(contentMode: isTall ? .fit : .fill)
                }
                .clipped()
        } else {
            picture.modifier(
                OrbitAskPictureFrame(
                    size: CGSize(width: image.width, height: image.height), scale: displayScale, tallest: tallest))
        }
    }

    private func picture(_ image: CGImage, isTop: Bool) -> some View {
        framed(image, isTop: isTop)
            // There is more of it below.
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.86),
                        .init(color: .black.opacity(isTop ? 0.25 : 1), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .modifier(OrbitAskPictureEdge())
            .contentShape(OrbitAskPictureEdge.shape)
            .overlay {
                if isOpening { OrbitQuietProgressRing(size: 20).padding(8).background(.regularMaterial, in: Circle()) }
            }
            .onTapGesture { if path != nil { Task { previewed = await original() } } }
            .accessibilityAddTraits(path == nil ? [] : .isButton)
            #if os(macOS)
                .pointerStyle(path == nil ? nil : .zoomIn)
            #endif
            .quickLookPreview($previewed)
            .contextMenu {
                Group {
                    if let page { Button("Open Page", systemImage: "safari") { openURL(page) } }
                    Button("Copy Image", systemImage: "doc.on.doc") {
                        Task {
                            let whole = path == nil ? nil : await original().flatMap(Self.whole)
                            if let png = (whole ?? image).ohmPNG { OrbitAskMarkdownView.copyImage(png) }
                        }
                    }
                    #if os(macOS)
                        if path != nil {
                            Button("Save As…", systemImage: "square.and.arrow.down") { Task { await save() } }
                        }
                    #endif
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
        VideoPlayer(player: player)
            .modifier(OrbitAskPictureFrame(size: size, scale: displayScale, tallest: tallest))
            .overlay { if !hasStarted { playButton(player) } }
            .onReceive(player.publisher(for: \.timeControlStatus)) { if $0 != .paused { hasStarted = true } }
            .modifier(OrbitAskPictureEdge())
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
        let image = await Task.detached(priority: .userInitiated) { () -> (image: CGImage, isTop: Bool)? in
            // None of the person's cookies go along.
            isRemote
                ? (try? await URLSession(configuration: .ephemeral).data(from: file).0).flatMap {
                    Self.picture(in: CGImageSourceCreateWithData($0 as CFData, nil))
                } : Self.picture(in: CGImageSourceCreateWithURL(file as CFURL, nil))
        }.value
        load = image.map { .shown($0.image, isTop: $0.isTop) } ?? .missing
    }

    #if os(macOS)
        private func save() async {
            guard let file = await original() else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = file.lastPathComponent
            guard await panel.begin() == .OK, let place = panel.url else { return }
            do { try Data(contentsOf: file).write(to: place, options: .atomic) } catch {
                NSAlert(error: error).runModal()
            }
        }
    #endif

    nonisolated private static func whole(in file: URL) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex(
                $0, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary)
        }
    }

    /// The picture as large as it ever shows. Of one much longer than it is wide, such as a whole page, only the top,
    /// as sharp as the rest.
    nonisolated private static func picture(in source: CGImageSource?) -> (image: CGImage, isTop: Bool)? {
        guard let source else { return nil }
        let look = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let (width, height) = (
            look?[kCGImagePropertyPixelWidth] as? Double ?? 1, look?[kCGImagePropertyPixelHeight] as? Double ?? 1
        )
        let isLong = height > 2.6 * width
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: isLong ? 1_500 * height / width : 2_400,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        guard isLong, let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.width * 5 / 8))
        else { return (image, false) }
        return (top, true)
    }
}

/// One image an agent read during a work step, shown inline below its work group.
struct OrbitAskViewedImage: Identifiable, Equatable {
    let path: String
    let size: CGSize?
    let finishedAt: Date?

    var id: String { path }
}

/// Inline wrapping gallery of images the agent inspected during a work group.
struct OrbitAskViewedImagesView: View {
    // MARK: - Static Variables

    private static let maxHeight: CGFloat = 160

    // MARK: - Variables

    let images: [OrbitAskViewedImage]

    // MARK: - Body

    var body: some View {
        OrbitAskWrapLayout(spacing: 8) {
            ForEach(images) { image in
                OrbitAskPictureView(
                    name: (image.path as NSString).lastPathComponent,
                    source: image.path,
                    tallest: Self.maxHeight,
                    hasCaption: false,
                    knownSize: image.size,
                    refreshID: image.finishedAt
                )
                .id(image.path)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Horizontal wrapping layout matching T3 Code's `flex flex-wrap items-start gap-2` image gallery.
private struct OrbitAskWrapLayout: Layout {
    // MARK: - Variables

    var spacing: CGFloat = 8

    // MARK: - Actions - Layout

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        var totalHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if rowWidth > 0, rowWidth + spacing + size.width > maxWidth {
                totalWidth = max(totalWidth, rowWidth)
                totalHeight += rowHeight + spacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = rowWidth == 0 ? size.width : rowWidth + spacing + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalWidth = max(totalWidth, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: proposal.width ?? totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// What stands one after another in a reply: one picture as large as it is, and several side by side.
struct OrbitAskPicturesView: View {
    // MARK: - Variables

    let pictures: [BrowserAskMathParser.Picture]
    var isInTable = false

    // MARK: - Body

    var body: some View {
        if isInTable {
            grid(columns: 1)
        } else if pictures.count == 1 {
            view(of: pictures[0], isTile: false)
        } else {
            ViewThatFits(in: .horizontal) {
                if pictures.count != 2, pictures.count != 4 { grid(columns: 3).frame(minWidth: 540) }
                grid(columns: 2)
            }
        }
    }

    // MARK: - Actions - Subviews

    private func grid(columns: Int) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: columns),
            alignment: .leading, spacing: 14
        ) {
            ForEach(Array(pictures.enumerated()), id: \.offset) { view(of: $1, isTile: true) }
        }
    }

    private func view(of picture: BrowserAskMathParser.Picture, isTile: Bool) -> some View {
        OrbitAskPictureView(
            name: picture.name, source: picture.source, page: picture.page.flatMap(URL.init(string:)), isTile: isTile,
            hasCaption: !isInTable
        )
        .id(picture.source)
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

/// The rounded corners of a picture, and a hairline that keeps a white one apart from a white page.
private struct OrbitAskPictureEdge: ViewModifier {
    static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    func body(content: Content) -> some View {
        content.clipShape(Self.shape)
            .overlay { Self.shape.strokeBorder(.separator, lineWidth: 1).allowsHitTesting(false) }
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
