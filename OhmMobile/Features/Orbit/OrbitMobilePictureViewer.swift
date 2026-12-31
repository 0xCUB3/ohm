import OhmCore
import SwiftUI
import VisionKit

/// Opens the pictures of a chat and its draft over the window that shows them.
struct OrbitMobilePicturePresenter: ViewModifier {
    // MARK: - Types

    private struct Gallery: Identifiable {
        let id = UUID()
        let pictures: [URL]
        let selected: Int
    }

    // MARK: - Variables

    @State private var preview = OrbitQuickLookPreview()
    @State private var gallery: Gallery?

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .environment(\.orbitQuickLookPreview, preview)
            .onAppear {
                preview.connect { [$gallery] selected, files in
                    // A reply can show a video or a sound beside its pictures, which play in place.
                    let pictures = files.filter { $0 == selected || ChatFileLink.isImagePath($0.lastPathComponent) }
                    guard let index = pictures.firstIndex(of: selected) else { return }
                    // The viewer grows in and carries itself off, so the cover itself never slides.
                    withTransaction(\.disablesAnimations, true) {
                        $gallery.wrappedValue = Gallery(pictures: pictures, selected: index)
                    }
                }
            }
            .fullScreenCover(item: $gallery) {
                OrbitMobilePictureViewer(pictures: $0.pictures, selected: $0.selected).presentationBackground(.clear)
            }
    }
}

/// Full-screen pictures that page sideways, zoom, and close with a swipe down, modeled on Photos and Messages.
private struct OrbitMobilePictureViewer: View {
    // MARK: - Types

    private enum Phase: Equatable {
        case hidden
        case shown
        case dragged(OrbitMobilePictureDrag)
    }

    // MARK: - Variables

    let pictures: [URL]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: Int
    @State private var phase = Phase.hidden
    @State private var showsControls = true

    private var drag: OrbitMobilePictureDrag? {
        if case .dragged(let drag) = phase { drag } else { nil }
    }
    private var backdropOpacity: CGFloat { phase == .hidden ? 0 : 1 - (drag?.progress ?? 0) }
    private var scale: CGFloat {
        if reduceMotion { return 1 }
        return phase == .hidden ? OhmMotion.entranceScale : drag?.scale ?? 1
    }
    private var areControlsVisible: Bool { showsControls && phase == .shown }

    // MARK: - Initializers

    init(pictures: [URL], selected: Int) {
        self.pictures = pictures
        _selected = State(initialValue: selected)
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { window in
            ZStack {
                Color.black.opacity(backdropOpacity)
                TabView(selection: $selected) {
                    ForEach(pictures.indices, id: \.self) { index in
                        OrbitMobileZoomablePicture(file: pictures[index], showsControls: areControlsVisible) {
                            withAnimation(OhmMotion.hoverFade) { showsControls.toggle() }
                        }
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .scaleEffect(scale, anchor: drag?.anchor ?? .center)
                .offset(drag?.translation ?? .zero)
                .opacity(phase == .hidden ? 0 : 1)
            }
            .gesture(
                OrbitMobilePictureDragGesture { drag in
                    // Animated once, as the controls fade, and then on the finger.
                    withAnimation(phase == .shown ? OhmMotion.hoverFade : nil) { phase = .dragged(drag) }
                } onEnd: { speed in
                    guard let drag else { return }
                    if drag.closes(at: speed) {
                        close(to: .dragged(drag.carriedOff(in: window.size.height)))
                    } else {
                        show()
                    }
                })
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) { controls.opacity(areControlsVisible ? 1 : 0) }
        .statusBarHidden(!showsControls)
        .preferredColorScheme(.dark)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .onAppear(perform: show)
    }

    // MARK: - Actions - Subviews

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                close()
            } label: {
                controlSymbol("xmark")
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(Text("Close"))

            Spacer()

            if pictures.count > 1 {
                Text("\(selected + 1) of \(pictures.count)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityLabel(Text("Picture \(selected + 1) of \(pictures.count)"))
            }

            Spacer()

            if pictures.indices.contains(selected) {
                ShareLink(item: pictures[selected]) { controlSymbol("square.and.arrow.up") }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(Text("Share"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func controlSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .contentShape(.circle)
    }

    // MARK: - Actions - Showing

    private func show() {
        withAnimation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion)) { phase = .shown }
    }

    private func close(to end: Phase = .hidden) {
        withAnimation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion), completionCriteria: .removed) {
            phase = end
        } completion: {
            withTransaction(\.disablesAnimations, true) { dismiss() }
        }
    }
}

/// Follows one finger down, leaving sideways movements to the pages and zoomed pictures to their own panning.
private struct OrbitMobilePictureDragGesture: UIGestureRecognizerRepresentable {
    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let touched = view.hitTest(pan.location(in: view), with: nil)
            let zoomScale = sequence(first: touched, next: { $0?.superview })
                .compactMap { ($0 as? UIScrollView)?.zoomScale }.max()
            return OrbitMobilePictureDrag.begins(at: pan.velocity(in: view), zoomScale: zoomScale ?? 1)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }

    // MARK: - Variables

    let onChange: (OrbitMobilePictureDrag) -> Void
    /// Takes the downward speed the finger left at.
    let onEnd: (CGFloat) -> Void

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard let view = pan.view else { return }
        let (moved, place) = (pan.translation(in: view), pan.location(in: view))
        switch pan.state {
        case .began, .changed:
            onChange(
                OrbitMobilePictureDrag(
                    anchor: UnitPoint(
                        x: (place.x - moved.x) / max(view.bounds.width, 1),
                        y: (place.y - moved.y) / max(view.bounds.height, 1)),
                    translation: CGSize(width: moved.x, height: moved.y)))
        case .ended: onEnd(pan.velocity(in: view).y)
        case .cancelled, .failed: onEnd(-.infinity)
        default: break
        }
    }
}

/// Decodes an oriented picture within the viewer's pixel budget, and holds it only while its page shows.
private struct OrbitMobileZoomablePicture: View {
    // MARK: - Types

    private enum Load {
        case loading
        case missing
        case shown(UIImage, animates: Bool)
    }

    // MARK: - Variables

    let file: URL
    let showsControls: Bool
    let onTap: () -> Void
    @State private var load = Load.loading

    // MARK: - Body

    var body: some View {
        Group {
            switch load {
            case .loading:
                ProgressView()
                    .tint(.white)
                    .accessibilityLabel(Text("Loading picture"))
            case .missing:
                ContentUnavailableView("Image isn’t available", systemImage: "photo.badge.exclamationmark")
            case .shown(let image, let animates):
                ZoomableImageView(
                    image: image, file: file, animates: animates, showsControls: showsControls, onTap: onTap
                )
                .id(ObjectIdentifier(image))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: file) {
            let loaded = await Self.read(file)
            guard !Task.isCancelled else { return }
            load = loaded
        }
        .onDisappear { load = .loading }
    }

    // MARK: - Actions

    @concurrent
    nonisolated private static func read(_ file: URL) async -> Load {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let extent = OrbitMobilePictureExtent(source),
            let image = OrbitMobileAskAttachmentImporter.decodeImage(from: source, maxPixels: extent.decodedSide)
        else { return .missing }
        return .shown(image, animates: extent.animates)
    }
}

private struct ZoomableImageView: UIViewRepresentable {
    // MARK: - Variables

    let image: UIImage
    let file: URL
    let animates: Bool
    let showsControls: Bool
    let onTap: () -> Void

    // MARK: - Actions

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ scroll: PictureScrollView, coordinator: Coordinator) {
        coordinator.analysis?.cancel()
    }

    func makeUIView(context: Context) -> PictureScrollView {
        let coordinator = context.coordinator
        let scroll = PictureScrollView()
        scroll.pictureSize = image.size
        scroll.delegate = coordinator
        scroll.minimumZoomScale = 1
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear

        let imageView = coordinator.imageView
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = file.lastPathComponent
        imageView.accessibilityTraits = .image
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap))
        tap.require(toFail: doubleTap)
        tap.delegate = coordinator
        imageView.addGestureRecognizer(doubleTap)
        imageView.addGestureRecognizer(tap)
        coordinator.scrollView = scroll

        if animates {
            CGAnimateImageAtURLWithBlock(file as CFURL, nil) { [weak imageView] _, frame, stop in
                imageView?.image = UIImage(cgImage: frame)
                stop.pointee = imageView == nil
            }
        } else if ImageAnalyzer.isSupported {
            coordinator.liveText.preferredInteractionTypes = .automatic
            imageView.addInteraction(coordinator.liveText)
            coordinator.analysis = Task { [weak coordinator] in
                let analysis = try? await ImageAnalyzer().analyze(
                    image, configuration: .init([.text, .machineReadableCode]))
                guard !Task.isCancelled, let coordinator, coordinator.imageView.image === image else { return }
                coordinator.liveText.analysis = analysis
            }
        }
        return scroll
    }

    func updateUIView(_ scroll: PictureScrollView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.liveText.setSupplementaryInterfaceHidden(!showsControls, animated: true)
    }

    // MARK: - Types

    /// Zooms as far as its picture needs in the room it has, and shows it whole again when turning the device changes that.
    final class PictureScrollView: UIScrollView {
        var pictureSize = CGSize.zero
        private var room = CGSize.zero

        /// How far a picture taller than the view zooms to be as wide as it.
        var widthFillingZoom: CGFloat {
            guard pictureSize.width > 0, bounds.height > 0 else { return 1 }
            return bounds.width / bounds.height * pictureSize.height / pictureSize.width
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard room != bounds.size else { return }
            room = bounds.size
            zoomScale = 1
            contentOffset = .zero
            maximumZoomScale = max(4, 2 * widthFillingZoom)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let imageView = UIImageView()
        let liveText = ImageAnalysisInteraction()
        var analysis: Task<Void, Never>?
        weak var scrollView: PictureScrollView?
        var onTap: () -> Void = {}

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        /// Leaves taps on Live Text and its button to them.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            let point = recognizer.location(in: imageView)
            return !liveText.hasActiveTextSelection && !liveText.hasInteractiveItem(at: point)
                && !liveText.hasSupplementaryInterface(at: point)
        }

        @objc func handleTap() { onTap() }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let zoom = max(2.2, scrollView.widthFillingZoom)
                let size = CGSize(width: scrollView.bounds.width / zoom, height: scrollView.bounds.height / zoom)
                let rect = CGRect(
                    x: point.x - size.width / 2, y: point.y - size.height / 2,
                    width: size.width, height: size.height)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}
