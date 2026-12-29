import AppKit
import SwiftUI

/// The slim bar a Mini Window and an in-window Peek share: close, back and forward while they lead somewhere, the
/// site, and what keeps the page.
struct OrbitMiniBar: View {
    // MARK: - Types

    /// What closes what the bar heads.
    enum Closing {
        /// The window's own close button, which lies over the bar's leading edge.
        case window
        case button(() -> Void)
    }

    // MARK: - Static Variables

    static let height: CGFloat = 40
    /// Narrower than this, Open in Space shows only its symbol.
    private static let compactWidth: CGFloat = 560
    /// Narrower than this, the site takes the room of what the menus also hold.
    private static let narrowWidth: CGFloat = 380
    private static let controlSize: CGFloat = 26
    private static let pillHeight: CGFloat = 28

    // MARK: - Variables

    let closing: Closing
    let page: BrowserPage?
    /// Where the page is headed before it says so itself.
    let address: URL?
    let spaceName: String
    var allowsShortcut = true
    let report: (BrowserNotice) -> Void
    /// Keeps the live page as a tab of the Space.
    let open: () -> Void
    let ask: () -> Void
    var split: (() -> Void)?

    @State private var width: CGFloat = 0

    private var isCompact: Bool { width < Self.compactWidth }
    private var isNarrow: Bool { width < Self.narrowWidth }

    private var host: String { Self.host(of: page, headedFor: address) }

    private var blocksAds: Bool {
        guard let page else { return true }
        let core = page.downloadCenter.core
        // Observe changes made in Settings and other windows.
        let _ = (core.state.blockingSites, core.state.filterLists)
        guard let url = page.live.documentURL else { return true }
        return core.state.filterLists.isOn && page.pageEngine.registration.supports(.contentBlocking)
            && OrbitAdBlockAction(core: core, spaceID: page.spaceID, url: url)?.isBlocking == true
    }

    private var offersAsk: Bool {
        OhmAIFeatures.shared.isEnabled && page?.isPrivateBrowsing == false && BrowserAskPageContext(page: page) != nil
    }

    // MARK: - Body

    var body: some View {
        let link = page?.linkToCopy
        HStack(spacing: 2) {
            if case .button(let close) = closing {
                OrbitButton(
                    systemImage: "xmark", accessibilityLabel: "Close Peek", size: 22, iconSize: 10
                ) { close() }
            }
            if let page {
                if page.live.canGoBack {
                    control("chevron.left", "Back") { page.goBack() }
                }
                if page.live.canGoForward {
                    control("chevron.right", "Forward") { page.goForward() }
                }
            }
            site
            if let page, link != nil {
                control("link", "Copy Link") { if page.copyPageLink() { report(.urlCopied) } }
            }
            Spacer(minLength: 4)
            if !isNarrow {
                if offersAsk { control("sparkles", "Ask About This Page") { ask() } }
                if let url = link?.url {
                    ShareLink(item: url) { symbol("square.and.arrow.up") }
                        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94, showsHoverFill: true))
                        .accessibilityLabel("Share")
                        .help("Share")
                }
                if let split { control("rectangle.split.2x1", "Open in Split") { split() } }
            }
            openPill.padding(.leading, 4)
        }
        .padding(.leading, closing.leadingInset)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) {
            BrowserLoadingBar(page: page).frame(height: 1.5)
        }
        .background {
            OrbitMiniBarOpenShortcut(isActive: allowsShortcut && page != nil, perform: open)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-mini-bar")
    }

    // MARK: - Actions - Subviews

    /// The host loses its start before its end, where the name that owns the site is.
    private var site: some View {
        HStack(spacing: 6) {
            Image(systemName: blocksAds ? "shield.lefthalf.filled" : "shield.slash")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: host)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(Text(verbatim: host))
                .accessibilityIdentifier("orbit-mini-bar-site")
            if page?.isPrivateBrowsing == true {
                Text("Private Browsing")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 6)
        .layoutPriority(1)
    }

    private var openPill: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10.5, weight: .semibold))
                if !isCompact {
                    Text("Open in \(spaceName)")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 200)
                        .fixedSize()
                    Text(verbatim: OrbitMiniBarOpenShortcut.shortcut.displayString)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, isCompact ? 0 : 11)
            .frame(minWidth: Self.pillHeight)
            .frame(height: Self.pillHeight)
        }
        .buttonStyle(
            OrbitPressButtonStyle(pressedScale: 0.96, cornerRadius: Self.pillHeight / 2, showsHoverFill: true)
        )
        .orbitFloatingSurface(in: Capsule(), prominence: nil, interactive: true)
        .disabled(page == nil)
        .accessibilityLabel("Open in \(spaceName)")
        .help("Open in \(spaceName)")
        .accessibilityIdentifier("orbit-mini-bar-open")
    }

    private func control(
        _ systemImage: String, _ label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        OrbitButton(
            systemImage: systemImage, accessibilityLabel: label, size: Self.controlSize, iconSize: 12, action: action)
    }

    /// What `OrbitButton` draws, for a button that isn't one.
    private func symbol(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: Self.controlSize, height: Self.controlSize)
    }

    // MARK: - Actions - Site

    /// The site alone, never the page's title, which any page can set to another site's name.
    static func host(of page: BrowserPage?, headedFor address: URL?) -> String {
        guard let url = page?.live.displayURL ?? page?.live.pendingNavigationURL ?? address else { return "" }
        if let host = url.host(), !host.isEmpty { return OrbitPaletteNavigationItem.stripWWW(host) }
        guard let scheme = url.scheme?.lowercased() else { return "" }
        return scheme == "about" ? url.absoluteString : "\(scheme):"
    }

    // MARK: - Actions - Geometry

    /// The size of what holds the bar and a page of `size` below it.
    static func outerSize(showing size: CGSize) -> CGSize {
        CGSize(width: size.width + OrbitTokens.bezel * 2, height: size.height + height + OrbitTokens.bezel)
    }
}

extension OrbitMiniBar.Closing {
    fileprivate var leadingInset: CGFloat {
        switch self {
        // Past the close button.
        case .window: 34
        case .button: 9
        }
    }
}

extension View {
    /// Lays a page under an `OrbitMiniBar`: a rounded card inside the bezel.
    func orbitMiniPageCard() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
            .padding([.horizontal, .bottom], OrbitTokens.bezel)
    }
}

/// ⌘O while the bar's window has the keys, ahead of the page, which would otherwise see it first.
private struct OrbitMiniBarOpenShortcut: NSViewRepresentable {
    // MARK: - Static Variables

    static let shortcut = BrowserShortcut(key: .character("o"), modifiers: .command)

    // MARK: - Variables

    let isActive: Bool
    let perform: () -> Void

    // MARK: - Actions

    func makeNSView(context: Context) -> MonitorView { MonitorView(monitor: self) }
    func updateNSView(_ view: MonitorView, context: Context) { view.monitor = self }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: OrbitEventMonitorView {
        var monitor: OrbitMiniBarOpenShortcut

        override var events: NSEvent.EventTypeMask { .keyDown }

        init(monitor: OrbitMiniBarOpenShortcut) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func handle(_ event: NSEvent) -> Bool {
            guard monitor.isActive, let window, OrbitKeyMonitorRepresentable.canHandleKeyEvent(event, in: window),
                BrowserShortcut(event: event) == OrbitMiniBarOpenShortcut.shortcut
            else { return false }
            if !event.isARepeat { monitor.perform() }
            return true
        }
    }
}
