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
        case shown(Shown)
        case video(AVPlayer, CGSize)
        /// A sound and how many seconds it lasts.
        case sound(AVPlayer, Double)
    }

    /// A picture as it shows, or only the top of a long one, with when its file was last changed.
    private final class Shown: Sendable {
        let image: CGImage
        let isTop: Bool
        let changed: Date?

        init(_ image: CGImage, isTop: Bool, changed: Date?) {
            (self.image, self.isTop, self.changed) = (image, isTop, changed)
        }
    }

    // MARK: - Static Variables

    /// The pictures on this device shown last, so one scrolled back to is there at once, at its height. What no view
    /// shows goes once they take more than this.
    nonisolated(unsafe) private static let kept: NSCache<NSString, Shown> = {
        let cache = NSCache<NSString, Shown>()
        cache.totalCostLimit = 32 << 20
        return cache
    }()
    /// The most a tile shows of a picture, as wide as a table's only column.
    nonisolated private static let tile = CGSize(width: 736, height: 460)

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
        let scale: CGFloat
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
    /// What shows: until the file is read again, the picture that showed last.
    private var current: Load {
        guard case .waiting = load, files == nil, let path,
            let shown = Self.kept.object(forKey: key(of: path) as NSString)
        else {
            return load
        }
        return .shown(shown)
    }
    private var isPlayable: Bool { type.conforms(to: .audiovisualContent) }
    private var symbol: String { !isPlayable ? "photo" : type.conforms(to: .audio) ? "waveform" : "video" }

    // MARK: - Body

    var body: some View {
        Group {
            switch current {
            case .shown(let shown):
                VStack(alignment: .leading, spacing: 6) {
                    picture(shown.image, isTop: shown.isTop)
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
        .task(id: LoadKey(files: files, refreshID: refreshID, scale: displayScale)) { if !isRemote { await read() } }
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
            .modifier(OrbitAskPictureCut(isCut: isTop))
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
        if case .waiting = load { if case .shown = current { load = current } else { load = .loading } }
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
        let shown =
            isRemote
            ? await Self.picture(from: file)
            : await Self.picture(
                at: file, key: key(of: file.path), tallest: isTile ? nil : tallest, scale: displayScale)
        load = shown.map(Load.shown) ?? .missing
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

    private func key(of path: String) -> String { "\(path)|\(isTile ? 0 : tallest)|\(displayScale)" }

    /// The picture at `address` on the web, which none of the person's cookies go to.
    @concurrent
    nonisolated private static func picture(from address: URL) async -> Shown? {
        let data = try? await URLSession(configuration: .ephemeral).data(from: address).0
        return data.flatMap { picture(in: CGImageSourceCreateWithData($0 as CFData, nil)) }
    }

    /// The picture in `file` as it shows, read again only once the file has changed.
    @concurrent
    nonisolated private static func picture(at file: URL, key: String, tallest: CGFloat?, scale: CGFloat) async
        -> Shown?
    {
        let changed = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        if let shown = kept.object(forKey: key as NSString), shown.changed == changed { return shown }
        guard
            let shown = picture(
                in: CGImageSourceCreateWithURL(file as CFURL, nil), changed: changed,
                room: { size in
                    let room = tallest.map { CGSize(width: $0 * size.width / size.height, height: $0) } ?? tile
                    return max(room.width * scale / size.width, room.height * scale / size.height)
                })
        else { return nil }
        kept.setObject(shown, forKey: key as NSString, cost: shown.image.bytesPerRow * shown.image.height)
        return shown
    }

    /// The picture as large as it ever shows, which `room` gives in parts of its size. Of one much longer than it is
    /// wide, such as a whole page, only the top, as sharp as the rest.
    nonisolated private static func picture(
        in source: CGImageSource?, changed: Date? = nil,
        room: (CGSize) -> CGFloat = { 2_400 / max($0.width, $0.height) }
    ) -> Shown? {
        guard let source else { return nil }
        let look = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let (width, height) = (
            look?[kCGImagePropertyPixelWidth] as? Double ?? 1, look?[kCGImagePropertyPixelHeight] as? Double ?? 1
        )
        // A camera held upright writes its picture lying down, and says so.
        let isTurned = (look?[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        let size = isTurned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let isLong = size.height > 2.6 * size.width
        let part = min(1, room(isLong ? CGSize(width: size.width, height: size.width * 5 / 8) : size))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: (max(size.width, size.height) * part).rounded(.up),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        guard isLong, let top = top(of: image) else { return Shown(image, isTop: false, changed: changed) }
        return Shown(top, isTop: true, changed: changed)
    }

    /// The top of `image` by itself, as a part cut out of it would keep all of it in memory.
    nonisolated private static func top(of image: CGImage) -> CGImage? {
        let size = CGRect(x: 0, y: 0, width: image.width, height: image.width * 5 / 8)
        guard let part = image.cropping(to: size),
            let context = CGContext(
                data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: part.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(part, in: size)
        return context.makeImage()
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
        let frames = frames(of: subviews, in: proposal.width ?? .infinity)
        return CGSize(
            width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(of: subviews, in: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(of subviews: Subviews, in width: CGFloat) -> [CGRect] {
        var (place, rowHeight) = (CGPoint.zero, CGFloat.zero)
        return subviews.map { subview in
            let size = subview.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if place.x > 0, place.x + size.width > width + 0.5 {
                (place, rowHeight) = (CGPoint(x: 0, y: place.y + rowHeight + spacing), 0)
            }
            defer { (place.x, rowHeight) = (place.x + size.width + spacing, max(rowHeight, size.height)) }
            return CGRect(origin: place, size: CGSize(width: min(size.width, width), height: size.height))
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

/// Fades the end of a picture there is more of below.
private struct OrbitAskPictureCut: ViewModifier {
    let isCut: Bool

    func body(content: Content) -> some View {
        if isCut {
            content.mask {
                LinearGradient(
                    stops: [.init(color: .black, location: 0.86), .init(color: .black.opacity(0.25), location: 1)],
                    startPoint: .top, endPoint: .bottom)
            }
        } else {
            content
        }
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
