import AVKit
import ImageIO
import OhmCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Types

/// The files a turn shows that live on the paired Mac it ran on.
struct OrbitAskHostFiles: Equatable {
    let ask: AskSessionStore
    let chat: AskFileCache.Chat?
    let macName: String?
    let isReachable: Bool
    let isRunning: Bool

    static func == (one: Self, other: Self) -> Bool {
        one.chat == other.chat && one.macName == other.macName && one.isReachable == other.isReachable
            && one.isRunning == other.isRunning
    }
    @MainActor func kept(_ path: String, pixels: Int?) async -> URL? {
        guard let chat else { return nil }
        return await ask.files.kept(path, of: chat, pixels: pixels)
    }
    @MainActor func file(
        _ path: String, pixels: Int?, onProgress: (@Sendable (_ received: Int, _ total: Int) -> Void)? = nil
    ) async -> AskFileCache.Answer {
        guard let chat else { return macName == nil ? .refused : .away }
        return await ask.files.file(
            path, of: chat, pixels: pixels, from: { [ask] in try await ask.remote.file($0, on: $1) },
            onProgress: onProgress)
    }
}

/// Presents selected files in the window's shared Quick Look panel.
/// Held as a stable reference so SwiftUI environment dependents do not invalidate on every shell update.
@MainActor
final class OrbitQuickLookPreview {
    private var handler: ((URL, [URL]) -> Void)?

    func connect(_ handler: @escaping (URL, [URL]) -> Void) {
        self.handler = handler
    }

    func disconnect() {
        handler = nil
    }

    func callAsFunction(_ selected: URL, in items: [URL]) {
        handler?(selected, items)
    }
}

extension EnvironmentValues {
    /// Nil where a turn's files are on this device.
    @Entry var orbitAskHostFiles: OrbitAskHostFiles?
    /// Nil on iOS, where Quick Look views fall back to SwiftUI's `.quickLookPreview`.
    @Entry var orbitQuickLookPreview: OrbitQuickLookPreview?
}

/// One picture shown in a chat: inspected by an agent, attached, made, captured from a page, or linked in a reply.
struct OrbitAskPictureItem: Identifiable, Equatable {
    let name: String
    let source: String
    var page: URL? = nil
    var knownSize: CGSize? = nil
    var refreshID: Date? = nil
    var id: String { source }
}

// MARK: - Picture View

/// A picture, video or sound in a reply. Local and paired-Mac files load immediately; web media waits for the user.
struct OrbitAskPictureView: View {
    // MARK: - Types

    private enum Load {
        case waiting
        case loading
        case missing
        case away(String)
        case shown(Shown)
        case video(AVPlayer, CGSize)
        case sound(AVPlayer, Double)
    }

    private struct LoadKey: Equatable {
        let files: OrbitAskHostFiles?
        let refreshID: Date?
        let scale: CGFloat
    }

    /// A decoded image (or top crop of a long page) paired with its source path and file modification date.
    private final class Shown: Sendable {
        let image: CGImage
        let isTop: Bool
        let sourcePath: String?
        let changed: Date?

        init(_ image: CGImage, isTop: Bool, sourcePath: String? = nil, changed: Date?) {
            (self.image, self.isTop, self.sourcePath, self.changed) = (image, isTop, sourcePath, changed)
        }
    }

    // MARK: - Static Variables

    fileprivate static let edgeShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    fileprivate static let cutMask = LinearGradient(
        stops: [.init(color: .black, location: 0.86), .init(color: .black.opacity(0.25), location: 1)],
        startPoint: .top, endPoint: .bottom)
    nonisolated private static let maxWholePixels = 4_096
    /// What a picture from another Mac is enlarged at: all a screen shows, in a piece or two instead of the whole file.
    fileprivate static let enlargedPixels = 2_560
    nonisolated(unsafe) private static let kept: NSCache<NSString, Shown> = {
        let cache = NSCache<NSString, Shown>()
        #if os(macOS)
            cache.totalCostLimit = 24 << 20
        #else
            cache.totalCostLimit = 12 << 20
        #endif
        return cache
    }()
    nonisolated(unsafe) private static let wholeOptions: CFDictionary =
        [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxWholePixels,
        ] as CFDictionary
    nonisolated private static let remoteSession = URLSession(configuration: .ephemeral)
    nonisolated private static let rgbSpace = CGColorSpaceCreateDeviceRGB()

    // MARK: - Variables

    let name: String
    let source: String
    var tallest: CGFloat = 320
    var page: URL?
    var hasCaption = true
    var knownSize: CGSize? = nil
    var refreshID: Date? = nil
    /// When set, opens the full-size image inside a sibling gallery so arrow keys navigate through the other pictures.
    var onOpen: ((URL, OrbitAskHostFiles?) -> Void)? = nil

    @Environment(\.displayScale) private var displayScale
    @Environment(\.orbitAskHostFiles) private var files
    @Environment(\.openURL) private var openURL
    @Environment(\.orbitAskLinks) private var links
    @Environment(\.orbitQuickLookPreview) private var quickLookPreview
    @State private var load = Load.waiting
    @State private var previewed: URL?
    @State private var hasStarted = false
    @State private var copy: URL?
    @State private var isOpening = false

    private var path: String? {
        if let local = OrbitAskMarkdown.path(of: source) { return local }
        if files != nil, !isRemote, let link = ChatFileLink(target: source) { return link.path }
        return nil
    }
    private var url: URL? {
        if let local = OrbitAskMarkdown.path(of: source) { return URL(filePath: local) }
        return URL(string: source)
    }
    /// Bucketed thumbnail bound so inline previews fit in a single host RPC and share cache entries across displays.
    private var pixels: Int? {
        isPlayable ? nil : Self.thumbnailPixels(for: tallest)
    }
    fileprivate static func thumbnailPixels(for tallest: CGFloat) -> Int {
        if tallest <= 120 { return 480 }
        if tallest <= 200 { return 640 }
        if tallest <= 300 { return 800 }
        return 960
    }
    private var isRemote: Bool { url?.scheme == "https" || url?.scheme == "http" }
    private var type: UTType { url.flatMap { UTType(filenameExtension: $0.pathExtension) } ?? .image }
    private var isPlayable: Bool { type.conforms(to: .audiovisualContent) }
    private var symbol: String { !isPlayable ? "photo" : type.conforms(to: .audio) ? "waveform" : "video" }
    private var missingSymbol: String {
        !isPlayable ? "photo.badge.exclamationmark" : type.conforms(to: .audio) ? "waveform" : "video.slash"
    }
    private var title: String {
        if !name.isEmpty { return name }
        return isPlayable ? url?.lastPathComponent ?? "" : String(localized: "Image")
    }
    private var missingLabel: String {
        if !name.isEmpty { return String(localized: "\(name) isn’t available") }
        return isPlayable
            ? String(localized: "Media isn’t available")
            : String(localized: "Image isn’t available")
    }
    private var current: Load {
        guard case .waiting = load, let path,
            let shown = Self.kept.object(forKey: key(of: path) as NSString)
        else { return load }
        return .shown(shown)
    }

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
            case .sound(let player, let seconds):
                OrbitAskSoundView(player: player, seconds: seconds, title: title) {
                    player.pause()
                    player.replaceCurrentItem(with: nil)
                    load = .waiting
                }
            case .waiting where isRemote:
                let host = url?.host() ?? ""
                Button(isPlayable ? "Load \(title) from \(host)" : "Load Image from \(host)", systemImage: symbol) {
                    Task { await read() }
                }
                .buttonStyle(.bordered).controlSize(.small)
            case .waiting, .loading:
                if let knownSize, knownSize.width > 0, knownSize.height > 0 {
                    Self.edgeShape.fill(.fill.quaternary)
                        .pictureFrame(size: knownSize, scale: displayScale, tallest: tallest)
                        .overlay { OrbitQuietProgressRing(size: 14) }.pictureEdge()
                } else {
                    OrbitQuietProgressRing(size: 14)
                }
            case .missing:
                Label {
                    Text(verbatim: missingLabel)
                } icon: {
                    Image(systemName: missingSymbol)
                }
                .font(.orbitAsk(12, iOS: .caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.fill.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel(Text(verbatim: missingLabel))
            case .away(let mac):
                Label("On \(mac)", systemImage: symbol).foregroundStyle(.secondary)
                    .accessibilityLabel(name.isEmpty ? Text("On \(mac)") : Text("\(name), on \(mac)"))
            }
        }
        .task(id: LoadKey(files: files, refreshID: refreshID, scale: displayScale)) { if !isRemote { await read() } }
    }

    // MARK: - Actions - Subviews

    /// Drops decoded Ask pictures on warning or critical memory pressure.
    static func relieveMemoryPressure() {
        kept.removeAllObjects()
    }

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
            .font(.orbitAsk(12, iOS: .footnote)).foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onAppear { links?.sites.want(site) }
        .accessibilityLabel(Text("Open \(name.isEmpty ? site : name)"))
    }

    @ViewBuilder
    private func framed(_ image: CGImage) -> some View {
        Image(image, scale: displayScale, label: Text(verbatim: name))
            .resizable()
            .interpolation(.high)
            .pictureFrame(
                size: CGSize(width: image.width, height: image.height), scale: displayScale, tallest: tallest)
    }

    private func picture(_ image: CGImage, isTop: Bool) -> some View {
        let hasPath = path != nil
        return framed(image).pictureCut(isTop).pictureEdge().contentShape(Self.edgeShape)
            .overlay {
                if isOpening { OrbitQuietProgressRing(size: 20).padding(8).background(.regularMaterial, in: Circle()) }
            }
            .onTapGesture {
                guard hasPath else { return }
                Task {
                    guard let file = await enlarged() else { return }
                    if let onOpen {
                        onOpen(file, files)
                    } else if let quickLookPreview {
                        quickLookPreview(file, in: [file])
                    } else {
                        previewed = file
                    }
                }
            }
            .accessibilityAddTraits(hasPath ? .isButton : [])
            #if os(macOS)
                .pointerStyle(hasPath ? .zoomIn : nil)
                .onDrag {
                    url.flatMap { $0.isFileURL && files == nil ? NSItemProvider(contentsOf: $0) : nil }
                        ?? NSItemProvider()
                }
            #endif
            .askQuickLookPreview($previewed, isEnabled: onOpen == nil)
            .contextMenu {
                Group {
                    if let page { Button("Open Page", systemImage: "safari") { openURL(page) } }
                    Button("Copy Image", systemImage: "doc.on.doc") {
                        Task {
                            let whole = hasPath ? await original().flatMap(Self.whole) : nil
                            if let png = (whole ?? image).ohmPNG { OrbitAskMarkdownView.copyImage(png) }
                        }
                    }
                    #if os(macOS)
                        if hasPath {
                            Button("Save As…", systemImage: "square.and.arrow.down") { Task { await save() } }
                        }
                    #endif
                }
                .labelStyle(.titleAndIcon)
            }
    }

    private func video(_ player: AVPlayer, size: CGSize) -> some View {
        VideoPlayer(player: player).pictureFrame(size: size, scale: displayScale, tallest: tallest)
            .overlay {
                if !hasStarted {
                    Button("Play", systemImage: "play.fill") { player.play() }.labelStyle(.iconOnly)
                        .font(.title2).buttonStyle(.plain).frame(width: 56, height: 56)
                        .contentShape(Circle()).background(.regularMaterial, in: Circle())
                }
            }
            .onReceive(player.publisher(for: \.timeControlStatus)) { if $0 != .paused { hasStarted = true } }
            .pictureEdge().accessibilityLabel(Text(verbatim: title))
            .onDisappear {
                player.pause()
                player.replaceCurrentItem(with: nil)
                hasStarted = false
                load = .waiting
            }
    }

    // MARK: - Actions - Loading

    private func readPlayable(at url: URL) async -> Load {
        let asset = AVURLAsset(url: url)
        guard let (canPlay, length) = try? await asset.load(.isPlayable, .duration), canPlay else { return .missing }
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
            let (size, turn) = try? await track.load(.naturalSize, .preferredTransform)
        else { return .sound(player, length.seconds) }
        return .video(player, CGRect(origin: .zero, size: size).applying(turn).size)
    }

    /// What opens when the picture is enlarged, which was fetched along with the small one unless the click came first.
    private func enlarged() async -> URL? {
        guard let files, let path else { return url }
        if let ready = await files.kept(path, pixels: Self.enlargedPixels) { return ready }
        return await fetch(path, from: files, pixels: Self.enlargedPixels)
    }

    private func original() async -> URL? {
        guard let files, let path else { return url }
        return await fetch(path, from: files, pixels: nil)
    }

    private func fetch(_ path: String, from files: OrbitAskHostFiles, pixels: Int?) async -> URL? {
        isOpening = true
        defer { isOpening = false }
        if case .file(let file) = await files.file(path, pixels: pixels) { return file }
        return copy
    }

    private func read() async {
        if case .waiting = load { load = if case .shown = current { current } else { .loading } }
        guard let files, let path else { return await show(url) }
        if copy == nil, let kept = await files.kept(path, pixels: pixels) { await show(kept, asCopy: true) }
        switch await files.file(path, pixels: pixels) {
        case _ where Task.isCancelled: return
        case .file(let file):
            if file != copy { await show(file, asCopy: true) }
            if !isPlayable, !Task.isCancelled { _ = await files.file(path, pixels: Self.enlargedPixels) }
        case .away:
            if copy == nil { load = files.macName.map(Load.away) ?? .missing }
            guard files.isReachable, (try? await Task.sleep(for: .seconds(10))) != nil else { return }
            await read()
        case .refused: (copy, load) = (nil, .missing)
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
        let cacheKey = key(of: path ?? file.path)
        let shown =
            isRemote
            ? await Self.picture(from: file)
            : await Self.picture(at: file, key: cacheKey, tallest: tallest, scale: displayScale)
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

    private func key(of path: String) -> String {
        let scope = files?.chat.map { "\($0.mac.uuidString)|\($0.session.uuidString)|" } ?? ""
        return "\(scope)\(path)|\(tallest)|\(displayScale)"
    }

    nonisolated private static func whole(in file: URL) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, wholeOptions)
        }
    }

    @concurrent
    nonisolated private static func picture(from address: URL) async -> Shown? {
        let data = try? await remoteSession.data(from: address).0
        return data.flatMap { picture(in: CGImageSourceCreateWithData($0 as CFData, nil)) }
    }

    @concurrent
    nonisolated private static func picture(
        at file: URL, key: String, tallest: CGFloat, scale: CGFloat
    ) async -> Shown? {
        let filePath = file.path
        let changed = try? FileManager.default.attributesOfItem(atPath: filePath)[.modificationDate] as? Date
        if let shown = kept.object(forKey: key as NSString), shown.sourcePath == filePath, shown.changed == changed {
            return shown
        }
        guard
            let shown = picture(
                in: CGImageSourceCreateWithURL(file as CFURL, nil), sourcePath: filePath, changed: changed,
                room: { size in
                    let room = CGSize(width: tallest * size.width / max(size.height, 1), height: tallest)
                    return min(room.width * scale / max(size.width, 1), room.height * scale / max(size.height, 1))
                })
        else { return nil }
        kept.setObject(shown, forKey: key as NSString, cost: shown.image.bytesPerRow * shown.image.height)
        return shown
    }

    nonisolated private static func picture(
        in source: CGImageSource?, sourcePath: String? = nil, changed: Date? = nil,
        room: (CGSize) -> CGFloat = { 2_400 / max($0.width, $0.height) }
    ) -> Shown? {
        guard let source else { return nil }
        let look = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let (width, height) = (
            look?[kCGImagePropertyPixelWidth] as? Double ?? 1, look?[kCGImagePropertyPixelHeight] as? Double ?? 1
        )
        let isTurned = (look?[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        let size = isTurned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let isLong = size.height > 2.6 * size.width
        let part = min(1, room(isLong ? CGSize(width: size.width, height: size.width * 5 / 8) : size))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: (max(size.width, size.height) * part).rounded(.up),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let cropped = isLong ? top(of: image) : nil
        return Shown(cropped ?? image, isTop: cropped != nil, sourcePath: sourcePath, changed: changed)
    }

    /// Copies the top slice so the full screenshot bitmap is not retained in memory.
    nonisolated private static func top(of image: CGImage) -> CGImage? {
        let size = CGRect(x: 0, y: 0, width: image.width, height: image.width * 5 / 8)
        guard let part = image.cropping(to: size),
            let context = CGContext(
                data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: part.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? rgbSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(part, in: size)
        return context.makeImage()
    }
}

// MARK: - Galleries

/// Tidy wrapping row of rounded thumbnails sharing one Quick Look gallery so arrow keys step through all pictures.
struct OrbitAskViewedImagesView: View {
    let images: [OrbitAskPictureItem]
    /// Full set included when Quick Look opens, so folded rows still let arrow keys step through hidden items.
    var allImages: [OrbitAskPictureItem]? = nil
    var maxHeight: CGFloat = 112
    var singleMaxHeight: CGFloat = 160
    var hasCaption = false
    var spacing: CGFloat = 8

    @Environment(\.orbitQuickLookPreview) private var quickLookPreview
    @State private var previewed: URL?
    @State private var previewItems: [URL] = []

    private var gallery: [OrbitAskPictureItem] { allImages ?? images }
    private var itemHeight: CGFloat { gallery.count == 1 ? singleMaxHeight : maxHeight }

    var body: some View {
        OrbitAskWrapLayout(spacing: spacing) {
            ForEach(images) { image in
                OrbitAskPictureView(
                    name: image.name, source: image.source, tallest: itemHeight, page: image.page,
                    hasCaption: hasCaption, knownSize: image.knownSize, refreshID: image.refreshID,
                    onOpen: { resolved, files in
                        Task { await open(image, resolved: resolved, files: files) }
                    }
                )
                .id(image.source)
            }
        }
        .padding(.vertical, 2)
        .askQuickLookPreview($previewed, in: previewItems)
    }

    @MainActor
    private func open(_ selected: OrbitAskPictureItem, resolved: URL, files: OrbitAskHostFiles?) async {
        let thumbPixels = OrbitAskPictureView.thumbnailPixels(for: itemHeight)
        var items: [URL] = []
        for item in gallery {
            if item.source == selected.source {
                items.append(resolved)
                continue
            }
            if let files {
                let path = OrbitAskMarkdown.path(of: item.source) ?? ChatFileLink(target: item.source)?.path
                guard let path else { continue }
                if let large = await files.kept(path, pixels: OrbitAskPictureView.enlargedPixels) {
                    items.append(large)
                } else if let thumb = await files.kept(path, pixels: thumbPixels) {
                    items.append(thumb)
                }
            } else if let local = OrbitAskMarkdown.path(of: item.source),
                FileManager.default.fileExists(atPath: local)
            {
                items.append(URL(filePath: local))
            }
        }
        if !items.contains(resolved) { items.append(resolved) }
        if let quickLookPreview {
            quickLookPreview(resolved, in: items)
        } else {
            previewItems = items
            previewed = resolved
        }
    }
}

/// Zero-allocation horizontal wrapping layout for inline image thumbnails.
private struct OrbitAskWrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let extent = layout(subviews: subviews, width: proposal.width ?? .infinity, origin: nil)
        return CGSize(width: min(proposal.width ?? extent.width, extent.width), height: extent.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = layout(subviews: subviews, width: bounds.width, origin: bounds.origin)
    }
    private func layout(subviews: Subviews, width: CGFloat, origin: CGPoint?) -> CGSize {
        var (place, rowHeight, maxX, maxY) = (CGPoint.zero, CGFloat.zero, CGFloat.zero, CGFloat.zero)
        let proposed = ProposedViewSize(width: width.isFinite ? width : nil, height: nil)
        for subview in subviews {
            let size = subview.sizeThatFits(proposed)
            if place.x > 0, place.x + size.width > width + 0.5 {
                (place, rowHeight) = (CGPoint(x: 0, y: place.y + rowHeight + spacing), 0)
            }
            let frameSize = CGSize(width: min(size.width, width), height: size.height)
            if let origin {
                subview.place(
                    at: CGPoint(x: origin.x + place.x, y: origin.y + place.y), proposal: ProposedViewSize(frameSize))
            }
            (maxX, maxY) = (max(maxX, place.x + frameSize.width), max(maxY, place.y + frameSize.height))
            (place.x, rowHeight) = (place.x + size.width + spacing, max(rowHeight, size.height))
        }
        return CGSize(width: maxX, height: maxY)
    }
}

/// Shows one picture at its natural cap or multiple pictures as a tidy row of rounded thumbnails.
struct OrbitAskPicturesView: View {
    let pictures: [BrowserAskMathParser.Picture]
    var isInTable = false

    private var items: [OrbitAskPictureItem] {
        pictures.map {
            OrbitAskPictureItem(name: $0.name, source: $0.source, page: $0.page.flatMap(URL.init(string:)))
        }
    }

    var body: some View {
        OrbitAskViewedImagesView(
            images: items,
            maxHeight: 120,
            singleMaxHeight: isInTable ? 160 : 220,
            hasCaption: !isInTable,
            spacing: 8
        )
    }
}

// MARK: - Helpers & Sound

extension View {
    fileprivate func pictureFrame(size: CGSize, scale: CGFloat, tallest: CGFloat) -> some View {
        let shape = size.width / max(size.height, 1)
        return aspectRatio(shape, contentMode: .fit)
            .frame(maxWidth: min(size.width / max(scale, 1), tallest * shape), maxHeight: tallest)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    fileprivate func pictureCut(_ isCut: Bool) -> some View {
        if isCut { mask { OrbitAskPictureView.cutMask } } else { self }
    }
    fileprivate func pictureEdge() -> some View {
        clipShape(OrbitAskPictureView.edgeShape)
            .overlay {
                OrbitAskPictureView.edgeShape.strokeBorder(.separator, lineWidth: 0.5).allowsHitTesting(false)
            }
    }

    @ViewBuilder
    fileprivate func askQuickLookPreview(
        _ item: Binding<URL?>, isEnabled: Bool = true, in items: [URL]? = nil
    ) -> some View {
        #if os(macOS)
            self
        #else
            if !isEnabled {
                self
            } else if let items {
                quickLookPreview(item, in: items)
            } else {
                quickLookPreview(item)
            }
        #endif
    }
}

private struct OrbitAskSoundView: View {
    let player: AVPlayer
    let seconds: Double
    let title: String
    let onRelease: () -> Void
    @State private var isPlaying = false

    var body: some View {
        #if os(macOS)
            VideoPlayer(player: player).frame(maxWidth: 420).frame(height: 44)
                .clipShape(.rect(cornerRadius: 10, style: .continuous))
                .accessibilityLabel(Text(verbatim: title)).onDisappear(perform: onRelease)
        #else
            TimelineView(.animation(minimumInterval: 0.2, paused: !isPlaying)) { _ in
                let currentTime = min(player.currentTime().seconds, seconds)
                HStack(spacing: 12) {
                    Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") {
                        if isPlaying { return player.pause() }
                        if currentTime >= seconds - 0.05 { player.seek(to: .zero) }
                        player.play()
                    }
                    .labelStyle(.iconOnly).contentTransition(.symbolEffect(.replace)).frame(width: 24, height: 44)
                    Slider(
                        value: Binding(
                            get: { currentTime },
                            set: { player.seek(to: CMTime(seconds: $0, preferredTimescale: 600)) }),
                        in: 0...max(seconds, 0.1)
                    )
                    .accessibilityLabel(Text(verbatim: title))
                    Text(Duration.seconds(isPlaying ? currentTime : seconds), format: .time(pattern: .minuteSecond))
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).background(.fill.tertiary, in: .rect(cornerRadius: 14, style: .continuous))
            .onReceive(player.publisher(for: \.timeControlStatus)) { isPlaying = $0 != .paused }
            .onDisappear(perform: onRelease)
        #endif
    }
}
