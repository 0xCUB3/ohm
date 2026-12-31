import UIKit
import WebKit

/// Shows a page's model-owned web view where SwiftUI placed this host.
///
/// SwiftUI can hold two hosts for one page at once, and either can be the one
/// it dismantles first. During an animated replacement it keeps updating the
/// outgoing host after the incoming one claimed the web view; during a removal
/// transition the outgoing view can even build a new host for a page it only
/// now shows. The newest claim shows the web view, and when the host showing
/// it lets go, the web view returns to the newest host still asking for it, so
/// it always ends up in whichever host survives.
@MainActor
final class MobileBrowserWebHostView: UIView {
    // MARK: - Static Variables

    /// Every host that asked for a web view and has not let it go.
    private static let claimants = NSHashTable<MobileBrowserWebHostView>.weakObjects()
    /// The number of claims made so far, which orders them.
    private static var claimCount = 0

    // MARK: - Variables

    private weak var hostedWebView: WKWebView?
    private var onWebViewAttached: (() -> Void)?
    private var viewport = MobileBrowserPageViewport.inline
    /// The viewport the hosted web view has had applied here.
    private var appliedViewport: MobileBrowserPageViewport?
    /// When this host claimed `hostedWebView`: the newest claim is the largest.
    private var claim = 0
    /// Whether this host took its web view before SwiftUI gave it a size. The
    /// web view keeps the size it had until the host has one, rather than
    /// being laid out at none for a frame as it moves between hosts, which
    /// shows its page narrower for a moment.
    private var awaitsSize = false
    /// Holds the previous bottom inset while the keyboard rises so WebKit's
    /// scroll-into-view doesn't clamp against a sudden inset drop.
    private var isHoldingBottomInset = false
    private var keyboardFrame: CGRect?
    private var heldViewport: MobileBrowserPageViewport?
    /// Whether an overlay covers this host; applied only while this host owns `hostedWebView`.
    private var isCovered = false

    // MARK: - Initializers

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerKeyboardObservers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerKeyboardObservers()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Actions - Hosting

    /// Claims `webView` and shows it here. Asking again for the web view this
    /// host already claimed changes nothing, even when a newer host took it
    /// meanwhile: that host shows it until it lets go.
    func attach(_ webView: WKWebView, onAttached: (() -> Void)? = nil) {
        guard hostedWebView !== webView else { return }
        detach(stopsLoading: false)
        Self.claimCount &+= 1
        claim = Self.claimCount
        hostedWebView = webView
        onWebViewAttached = onAttached
        Self.claimants.add(self)
        show(webView)
    }

    /// Lets go of the web view this host claimed. When it was showing it, the
    /// web view stops loading if `stopsLoading` asks, leaves, and moves to
    /// the newest other host that still claims it.
    func detach(stopsLoading: Bool) {
        guard let hostedWebView else { return }
        Self.claimants.remove(self)
        let showsHostedWebView = hostedWebView.superview === self
        if stopsLoading, showsHostedWebView {
            hostedWebView.stopLoading()
        }
        if showsHostedWebView {
            // It keeps its insets, which the next host replaces with its own.
            // Without them the page would scroll up under the status bar.
            hostedWebView.removeFromSuperview()
        }
        self.hostedWebView = nil
        onWebViewAttached = nil
        guard showsHostedWebView else { return }
        Self.claimants.allObjects
            .filter { $0.hostedWebView === hostedWebView }
            .max { $0.claim < $1.claim }?
            .show(hostedWebView)
    }

    /// Puts `webView`, which this host claimed, on screen here. The web view
    /// is placed by its frame, not by constraints: for element full screen
    /// WebKit lifts it into a window of its own, which sizes it by frame and
    /// autoresizing mask, and later puts it back here by frame. Constraints
    /// would leave it no size in full screen, and none once it came back.
    private func show(_ webView: WKWebView) {
        appliedViewport = nil
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.transform = .identity
        if bounds.isEmpty {
            awaitsSize = true
            clipsToBounds = true
        }
        addSubview(webView)
        applyCoverage()
        applyViewportInsets()
    }

    func setCovered(_ covered: Bool) {
        isCovered = covered
        applyCoverage()
    }

    private func applyCoverage() {
        guard let hostedWebView, hostedWebView.superview === self else { return }
        hostedWebView.accessibilityElementsHidden = isCovered
        hostedWebView.isUserInteractionEnabled = !isCovered
    }

    // MARK: - Actions - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        if awaitsSize, !bounds.isEmpty {
            awaitsSize = false
            clipsToBounds = false
        }
        if appliedViewport == nil || keyboardFrame != nil {
            applyViewportInsets()
        } else {
            placeHostedWebView()
        }
    }

    /// WebKit puts the web view back here when its page leaves full screen.
    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        guard subview === hostedWebView else { return }
        onWebViewAttached?()
        // WebKit restores its saved insets after adding the view. Apply the
        // current viewport on the next layout, once that restore is complete.
        appliedViewport = nil
        applyCoverage()
        setNeedsLayout()
    }

    /// Fits the web view this host shows to the host, clear of the viewport's
    /// frame insets. It is placed by bounds and centre rather than frame, which
    /// stay true while a history swipe shifts the page aside.
    private func placeHostedWebView() {
        guard let hostedWebView, hostedWebView.superview === self, !awaitsSize else { return }
        let frame = pageFrame
        hostedWebView.bounds = CGRect(
            origin: .zero,
            size: CGSize(width: max(frame.width, 0), height: max(frame.height, 0))
        )
        hostedWebView.center = CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Where the page sits in this host, clear of the viewport's frame insets
    /// and unshifted: the edges a history swipe comes in from.
    var pageFrame: CGRect {
        bounds.inset(by: viewport.webViewFrameInsets)
    }

    // MARK: - Actions - Viewport

    private var effectiveViewport: MobileBrowserPageViewport {
        guard isHoldingBottomInset,
            let held = heldViewport,
            held.obscuresSystemSafeAreas,
            viewport.obscuresSystemSafeAreas,
            viewport.chromeOverlayInsets.bottom < held.chromeOverlayInsets.bottom
        else { return viewport }
        return MobileBrowserPageViewport(
            obscuresSystemSafeAreas: true,
            systemSafeAreaInsets: UIEdgeInsets(
                top: viewport.systemSafeAreaInsets.top,
                left: viewport.systemSafeAreaInsets.left,
                bottom: max(viewport.systemSafeAreaInsets.bottom, held.systemSafeAreaInsets.bottom),
                right: viewport.systemSafeAreaInsets.right
            ),
            bottomChromeHeight: max(viewport.bottomChromeHeight, held.bottomChromeHeight)
        )
    }

    func configureViewport(_ viewport: MobileBrowserPageViewport) {
        guard self.viewport != viewport else { return }
        self.viewport = viewport
        applyViewportInsets()
    }

    /// The viewport is applied from the value SwiftUI hands down rather than
    /// from this view's own `safeAreaInsets`. `MobileBrowserPageViewport`
    /// carries the reasoning.
    private func applyViewportInsets() {
        guard let hostedWebView, hostedWebView.superview === self else { return }
        let target = effectiveViewport
        var overlayInsets = target.chromeOverlayInsets
        // WebKit shrinks the visual viewport for the keyboard, but fixed
        // controls also need the covered part of this host in the layout viewport.
        if let keyboardFrame, let screen = window?.windowScene?.screen {
            let frame = convert(keyboardFrame, from: screen.coordinateSpace)
            if frame.maxY >= bounds.maxY, frame.width >= bounds.width {
                overlayInsets.bottom = max(overlayInsets.bottom, bounds.intersection(frame).height)
            }
        }
        let viewportRange = target.viewportRangeInsets
        let scrollView = hostedWebView.scrollView

        // Keep the WebKit surface full-height so ordinary scrolling content
        // remains visible below Liquid Glass. The bottom-only content inset
        // extends the terminal scroll range without changing the web view's
        // frame or the viewport range WebKit reports to fixed, sticky, svh,
        // and lvh layouts.
        placeHostedWebView()
        guard
            scrollView.contentInset != overlayInsets || hostedWebView.obscuredContentInsets != overlayInsets
                || appliedViewport != target
        else { return }
        appliedViewport = target
        let restsAtTop = scrollView.contentOffset.y <= -scrollView.contentInset.top
        hostedWebView.setMinimumViewportInset(
            viewportRange.minimum,
            maximumViewportInset: viewportRange.maximum
        )
        hostedWebView.obscuredContentInsets = overlayInsets
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.contentInset = overlayInsets
        scrollView.verticalScrollIndicatorInsets = overlayInsets
        if restsAtTop { scrollView.contentOffset.y = -overlayInsets.top }
    }

    private func registerKeyboardObservers() {
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil
        )
        for name in [
            UIResponder.keyboardDidShowNotification, UIResponder.keyboardWillChangeFrameNotification,
            UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification,
            UIWindow.didBecomeKeyNotification,
        ] {
            center.addObserver(self, selector: #selector(keyboardChanged), name: name, object: nil)
        }
    }

    @objc private func keyboardWillShow(_ notification: Notification) {
        guard !isHoldingBottomInset, let window, window.keyboardOverlap(from: notification) > 0 else { return }
        isHoldingBottomInset = true
        heldViewport = appliedViewport ?? viewport
    }

    @objc private func keyboardChanged(_ notification: Notification) {
        switch notification.name {
        case UIWindow.didBecomeKeyNotification:
            guard notification.object as? UIWindow === window, window?.hasDockedKeyboard == false else { return }
            keyboardFrame = nil
        case UIResponder.keyboardWillChangeFrameNotification:
            // WebKit accounts for the initial rise while it scrolls the field into view.
            guard keyboardFrame != nil || (isHoldingBottomInset && window?.keyboardOverlap(from: notification) == 0)
            else { return }
            fallthrough
        case UIResponder.keyboardDidShowNotification:
            keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        default:
            keyboardFrame = nil
        }
        isHoldingBottomInset = false
        heldViewport = nil
        applyViewportInsets()
    }
}

extension UIWindow {
    /// With the keyboard down, the guide covers only the bottom safe area.
    var hasDockedKeyboard: Bool {
        guard let view = rootViewController?.viewIfLoaded else { return false }
        return view.keyboardLayoutGuide.layoutFrame.height > view.safeAreaInsets.bottom
    }

    func keyboardOverlap(from notification: Notification) -> CGFloat {
        guard notification.name != UIResponder.keyboardWillHideNotification,
            let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return 0 }
        let converted: CGRect
        if let screen = windowScene?.screen {
            converted = convert(endFrame, from: screen.coordinateSpace)
        } else {
            converted = convert(endFrame, from: nil)
        }
        // Ignore floating or undocked keyboards that don't cover the bottom edge.
        return converted.maxY >= bounds.maxY - 2 ? bounds.intersection(converted).height : 0
    }
}
