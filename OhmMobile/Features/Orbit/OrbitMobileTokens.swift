import SwiftUI
import UIKit

/// Design tokens, spring physics, warm atmospheric glass palette, and self-contained
/// UIKit/WebKit helpers for Orbit Browser on iPadOS and iOS.
/// Zero dependencies on legacy Ohm UI views or theme wrappers.
enum OrbitMobileTokens {
    // MARK: - iPadOS Geometry (Direct macOS Orbit Twin)

    /// Uniform outer frosted bezel on every non-chrome edge.
    static let ipadBezel: CGFloat = 5
    /// Exact Topbar height: 5 pt top + 30 pt controls + 5 pt bottom.
    static let ipadTopbarHeight: CGFloat = 40
    /// Exact Left Sidebar width.
    static let ipadSidebarWidth: CGFloat = 260
    /// Concentric continuous squircle corner radius for the rounded WebView.
    static let ipadWebViewCornerRadius: CGFloat = 10.5
    /// Standard control & tab pill height in both Topbar and Sidebar.
    static let ipadTabHeight: CGFloat = 30
    static let ipadControlSize: CGFloat = 30
    static let ipadTopbarTabMinWidth: CGFloat = 112
    static let ipadTopbarTabMaxWidth: CGFloat = 152
    static let ipadFavoriteTileHeight: CGFloat = 42
    static let ipadFavoriteTileRadius: CGFloat = 10
    static let ipadSplitGap: CGFloat = 5
    static let ipadCommandPaletteWidth: CGFloat = 456
    static let ipadCommandPaletteAskWidth: CGFloat = 540
    static let ipadPeekButtonSize: CGFloat = 32
    /// Shared fill for drag grabber capsules (Split resize, Peek, compact Command Palette).
    static let grabberFill = Color.secondary.opacity(0.45)

    // MARK: - iOS Geometry (Thumb-Zone Orbit Analog)

    /// Calm outer atmospheric frame around the rounded WebView on iPhone.
    static let iphoneBezel: CGFloat = 4
    /// Concentric continuous corner radii on iPhone (14 pt top, 32 pt bottom matching display curvature).
    static let iphoneWebViewCornerRadius: CGFloat = 14
    static let iphoneWebViewBottomCornerRadius: CGFloat = 32
    /// Floating bottom Liquid Glass Capsule dimensions.
    static let iphoneCapsuleHeight: CGFloat = 44
    /// Unboxed vertical tab row height in the frosted Tab & Space Drawer.
    static let iphoneDrawerTabHeight: CGFloat = 36

    // MARK: - Shared Tab Filtering & Domain Display

    /// Returns whether a tab should be shown in mobile Orbit chrome (retires `.gettingStarted`).
    @MainActor
    static func isVisibleMobileTab(_ tab: TabStateModel) -> Bool {
        tab.nativeView != .gettingStarted
    }

    /// Single source of truth for visible open tabs in a Space across iPhone & iPad.
    @MainActor
    static func orbitVisibleTabs(
        in space: SpaceModel,
        includeStartPage: Bool = false
    ) -> [TabStateModel] {
        space.tabs.models.filter { tab in
            guard isVisibleMobileTab(tab) else { return false }
            if !includeStartPage, tab.surface == .startPage { return false }
            return true
        }
    }

    /// Returns whether `space` requires authentication and lacks an unlock grant in `core`.
    @MainActor
    static func isSpaceLocked(_ space: SpaceModel, in core: OhmKernel) -> Bool {
        guard space.settings.requiresAuthentication else { return false }
        return core.state.spaceAccess.first { $0.key.spaceID == space.id }?.value.isUnlocked != true
    }

    /// Returns the set of Space IDs currently locked in `core`.
    @MainActor
    static func lockedSpaceIDs(in core: OhmKernel?) -> Set<UUID> {
        guard let core else { return [] }
        var locked = Set<UUID>()
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models where isSpaceLocked(space, in: core) {
                locked.insert(space.id)
            }
        }
        return locked
    }

    /// Resolves the Space ID that currently owns `tabID` in `core`.
    @MainActor
    static func spaceID(forTab tabID: UUID, in core: OhmKernel?) -> UUID? {
        guard let core else { return nil }
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models where space.tabs.model(tabID) != nil {
                return space.id
            }
        }
        return nil
    }

    /// Clean host/domain string (stripping `www.`) for consistent iPhone capsule titles.
    static func displayHost(for url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: - Motion Physics

    /// Signature Topbar ↔ Sidebar morph: snappy, plush, zero rubbery bounce.
    static let morphSpring = Animation.spring(response: 0.38, dampingFraction: 0.88)
    static let paletteSpring = Animation.spring(response: 0.28, dampingFraction: 0.90)
    static let capsuleSpring = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let drawerSpring = Animation.spring(response: 0.36, dampingFraction: 0.88)

    // MARK: - Layout Mode

    enum IPadLayoutMode: String {
        case topbar
        case sidebar

        var toggled: IPadLayoutMode {
            self == .topbar ? .sidebar : .topbar
        }
    }
}

/// Adaptive Orbit atmospheric glass colors for Light and Dark appearance.
struct OrbitMobilePalette {
    let colorScheme: ColorScheme

    var isDark: Bool { colorScheme == .dark }

    /// Behind-chrome warm charcoal (Dark) or milky-warm luminous tint (Light).
    var chromeGlassTint: Color {
        isDark
            ? Color(red: 28 / 255, green: 28 / 255, blue: 32 / 255).opacity(0.58)
            : Color.white.opacity(0.28)
    }

    var primaryText: Color { Color(uiColor: .label) }

    var secondaryText: Color { Color(uiColor: .secondaryLabel) }

    var disabledIcon: Color { Color(uiColor: .tertiaryLabel) }

    /// Soft translucent pill fill used ONLY on the active tab (idle tabs stay 100% transparent).
    var activeTabFill: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.075)
    }

    /// Subtle translucent fill for Favorites tiles and Space Picker trigger.
    var subtleControlFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    var spacePickerFill: Color {
        Color(white: 0.5).opacity(0.14)
    }

    var hairline: Color { Color(uiColor: .separator) }

    var specularRim: Color {
        isDark ? Color.white.opacity(0.20) : Color.white.opacity(0.45)
    }

    /// Command Palette crisp white (Light) or deep translucent charcoal (Dark).
    var paletteSurface: Color {
        isDark
            ? Color(red: 26 / 255, green: 26 / 255, blue: 28 / 255).opacity(0.94)
            : Color.white
    }

    var paletteRim: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }

    var paletteShadow: Color {
        isDark ? Color.black.opacity(0.48) : Color.black.opacity(0.16)
    }

    var webViewAmbientShadow: Color {
        isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.10)
    }
}

/// Self-contained warm atmospheric backdrop subtly tinted by the active Space
/// and the active webpage's theme/under-page color, so the bezel breathes calmly
/// with the page instead of framing it in a flat black box.
struct OrbitAtmosphericBackdrop: View {
    let space: SpaceModel?
    var pageColor: UIColor? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        let tint = Self.spaceTintColor(for: space, isDark: palette.isDark)

        ZStack {
            LinearGradient(
                colors: palette.isDark
                    ? [
                        Color(red: 30 / 255, green: 30 / 255, blue: 34 / 255),
                        Color(red: 36 / 255, green: 35 / 255, blue: 40 / 255),
                    ]
                    : [
                        Color(red: 238 / 255, green: 236 / 255, blue: 232 / 255),
                        Color(red: 245 / 255, green: 244 / 255, blue: 240 / 255),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if !reduceTransparency {
                RadialGradient(
                    colors: [
                        tint.opacity(palette.isDark ? 0.22 : 0.16),
                        tint.opacity(0),
                    ],
                    center: .topLeading,
                    startRadius: 20,
                    endRadius: 560
                )

                if let pageColor {
                    Color(uiColor: pageColor)
                        .opacity(palette.isDark ? 0.14 : 0.12)
                        .animation(.easeInOut(duration: 0.45), value: pageColor)
                }

                LinearGradient(
                    colors: [
                        Color.white.opacity(palette.isDark ? 0.035 : 0.22),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    static func spaceTintColor(for space: SpaceModel?, isDark: Bool) -> Color {
        guard let space else {
            return isDark
                ? Color(red: 110 / 255, green: 118 / 255, blue: 138 / 255)
                : Color(red: 185 / 255, green: 175 / 255, blue: 162 / 255)
        }
        let c = space.settings.look.primaryColor
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

/// Self-contained favicon renderer reading raw bytes directly from `FaviconAssets`
/// with an in-memory `NSCache`, avoiding legacy Ohm favicon UI dependencies.
struct OrbitMobileTabFavicon: View {
    let tab: TabStateModel
    let favicons: FaviconAssets
    var size: CGFloat = 18
    var cornerRadius: CGFloat = 4

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        Group {
            if let asset = favicons.icon(of: tab.id),
                let image = OrbitMobileFaviconCache.shared.image(for: asset)
            {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else if tab.nativeView == .ask {
                Image(systemName: "sparkles")
                    .font(.system(size: size * 0.72, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            } else if tab.nativeView == .settings {
                Image(systemName: "gearshape")
                    .font(.system(size: size * 0.72, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            } else if !tab.symbol.isEmpty, tab.symbol != "globe" {
                Image(systemName: tab.symbol)
                    .font(.system(size: size * 0.72, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: size * 0.72, weight: .regular))
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@MainActor
private final class OrbitMobileFaviconCache {
    static let shared = OrbitMobileFaviconCache()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 256
        return c
    }()

    func image(for asset: FaviconAssets.Image) -> UIImage? {
        let key = "\(asset.identity.hashValue):\(asset.data.count)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let decoded = UIImage(data: asset.data) else { return nil }
        cache.setObject(decoded, forKey: key)
        return decoded
    }
}

/// Self-contained SwiftUI wrapper hosting a `MobileBrowserPage`'s `WKWebView`
/// directly inside `MobileBrowserWebHostView`, with zero dependency on legacy
/// Ohm detail/toolbar/translation UI wrappers.
struct OrbitMobileWebHostRepresentable: UIViewRepresentable {
    let page: MobileBrowserPage
    var bottomOverlayInset: CGFloat = 0
    var systemSafeAreaBottom: CGFloat = 0
    var onFocusTap: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MobileBrowserWebHostView {
        let host = MobileBrowserWebHostView()
        host.configureViewport(viewport)
        host.attach(page.webView)
        context.coordinator.onFocusTap = onFocusTap
        installFocusTapIfNeeded(on: host, coordinator: context.coordinator)
        return host
    }

    func updateUIView(_ host: MobileBrowserWebHostView, context: Context) {
        host.configureViewport(viewport)
        host.attach(page.webView)
        context.coordinator.onFocusTap = onFocusTap
        installFocusTapIfNeeded(on: host, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ host: MobileBrowserWebHostView, coordinator: Coordinator) {
        host.detach(stopsLoading: false)
    }

    private var viewport: MobileBrowserPageViewport {
        guard bottomOverlayInset > 0 || systemSafeAreaBottom > 0 else { return .inline }
        return MobileBrowserPageViewport(
            obscuresSystemSafeAreas: true,
            systemSafeAreaInsets: UIEdgeInsets(top: 0, left: 0, bottom: systemSafeAreaBottom, right: 0),
            bottomChromeHeight: bottomOverlayInset
        )
    }

    private func installFocusTapIfNeeded(on host: MobileBrowserWebHostView, coordinator: Coordinator) {
        guard onFocusTap != nil, coordinator.tapRecognizer.view == nil else { return }
        host.addGestureRecognizer(coordinator.tapRecognizer)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onFocusTap: (() -> Void)?

        lazy var tapRecognizer: UITapGestureRecognizer = {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delegate = self
            return recognizer
        }()

        @objc private func handleTap() {
            onFocusTap?()
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

/// Self-contained page content stage rendering live WebView, native Ask/Settings,
/// minimal navigation failure, locked Space, or Orbit's frosted Empty State.
struct OrbitMobilePageCardView: View {
    let tab: TabStateModel?
    let space: SpaceModel?
    let page: MobileBrowserPage?
    let spaceAccess: BrowserSpaceAccessController
    var isPrivateBrowsing: Bool = false
    let cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat? = nil
    let emptyEmblemSize: CGFloat
    var bottomOverlayInset: CGFloat = 0
    var systemSafeAreaBottom: CGFloat = 0
    var askPageContext: BrowserAskPageContext? = nil
    var onFocusTap: (() -> Void)? = nil
    let onOpenPalette: () -> Void
    let onOpenSettings: () -> Void
    var onOpenDevicesSettings: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var effectiveBottomCornerRadius: CGFloat {
        bottomCornerRadius ?? cornerRadius
    }

    private var cardShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: cornerRadius,
            bottomLeadingRadius: effectiveBottomCornerRadius,
            bottomTrailingRadius: effectiveBottomCornerRadius,
            topTrailingRadius: cornerRadius,
            style: .continuous
        )
    }

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        ZStack {
            if let space, spaceAccess.isLocked(space) {
                OrbitMobileLockedSpaceView(space: space, spaceAccess: spaceAccess, cornerRadius: cornerRadius)
            } else if let tab {
                if tab.surface == .startPage {
                    OrbitMobileEmptyView(
                        space: space,
                        cornerRadius: cornerRadius,
                        bottomCornerRadius: effectiveBottomCornerRadius,
                        emblemSize: emptyEmblemSize,
                        onTap: onOpenPalette
                    )
                } else if tab.surface == .nativeView {
                    nativeSurface(for: tab)
                } else {
                    webSurface(for: page)
                }
            } else {
                OrbitMobileEmptyView(
                    space: space,
                    cornerRadius: cornerRadius,
                    bottomCornerRadius: effectiveBottomCornerRadius,
                    emblemSize: emptyEmblemSize,
                    onTap: onOpenPalette
                )
            }
        }
        .clipShape(cardShape)
        .shadow(color: palette.webViewAmbientShadow, radius: 4, x: 0, y: 1)
    }

    @ViewBuilder
    private func nativeSurface(for tab: TabStateModel) -> some View {
        switch tab.nativeView {
        case .ask?:
            OrbitMobileAskView(
                showsHeader: true,
                space: space,
                isPrivateBrowsing: isPrivateBrowsing,
                pageContext: isPrivateBrowsing ? nil : askPageContext,
                bottomOverlayInset: bottomOverlayInset + systemSafeAreaBottom,
                onOpenDevicesSettings: onOpenDevicesSettings ?? onOpenSettings
            )
        case .settings?:
            OrbitMobileEmptyView(
                space: space,
                cornerRadius: cornerRadius,
                bottomCornerRadius: effectiveBottomCornerRadius,
                emblemSize: emptyEmblemSize,
                onTap: onOpenSettings
            )
        default:
            OrbitMobileEmptyView(
                space: space,
                cornerRadius: cornerRadius,
                bottomCornerRadius: effectiveBottomCornerRadius,
                emblemSize: emptyEmblemSize,
                onTap: onOpenPalette
            )
        }
    }

    @ViewBuilder
    private func webSurface(for page: MobileBrowserPage?) -> some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        if let page {
            if let failure = page.live.failure, page.committedNavigationCount == 0 {
                VStack(spacing: 14) {
                    Image(systemName: failure.error.symbol)
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.secondaryText)
                    Text(failure.error.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.center)
                    Text(failure.error.message)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                    HStack(spacing: 10) {
                        Button("Try Again") { page.retryAfterNavigationFailure() }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        if page.canReturnFromNavigationFailure {
                            Button("Go Back") { page.returnFromNavigationFailure() }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.isDark ? Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255) : Color.white)
                .onTapGesture { onFocusTap?() }
            } else {
                ZStack {
                    Color(uiColor: page.themeColor ?? page.underPageColor ?? .systemBackground)
                    OrbitMobileWebHostRepresentable(
                        page: page,
                        bottomOverlayInset: bottomOverlayInset,
                        systemSafeAreaBottom: systemSafeAreaBottom,
                        onFocusTap: onFocusTap
                    )
                    .id(page.tabID)
                }
            }
        } else {
            OrbitMobileEmptyView(
                space: space,
                cornerRadius: cornerRadius,
                emblemSize: emptyEmblemSize,
                onTap: onOpenPalette
            )
        }
    }
}

/// Minimal frosted lock view for biometric-protected Spaces.
struct OrbitMobileLockedSpaceView: View {
    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @State private var isUnlocking = false

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        ZStack {
            OrbitMobileEmptyView(
                space: space,
                cornerRadius: cornerRadius,
                emblemSize: 64,
                onTap: unlock
            )
            .opacity(0.35)

            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Text(space.settings.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Button(isUnlocking ? "Unlocking…" : "Unlock Space", action: unlock)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(isUnlocking)
            }
        }
    }

    private func unlock() {
        guard !isUnlocking else { return }
        isUnlocking = true
        Task {
            _ = await spaceAccess.unlock(space)
            isUnlocking = false
        }
    }
}

/// Minimal floating frosted Find-in-Page pill tucked 8 pt from top-right of the active WebView.
struct OrbitMobileFindPill: View {
    let page: MobileBrowserPage
    var isObscuredByOverlay: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.secondaryText)

            TextField("Find in page", text: $query)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.primaryText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isFocused)
                .onSubmit { page.find(query, direction: .forward) }
                .onChange(of: query) { _, value in
                    page.find(value, direction: .forward)
                }
                .frame(minWidth: 120, maxWidth: 190)

            Button {
                page.find(query, direction: .backward)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Previous Match"))

            Button {
                page.find(query, direction: .forward)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Next Match"))

            Button {
                page.dismissFind()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(isObscuredByOverlay ? nil : .cancelAction)
            .accessibilityLabel(Text("Close Find"))
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.specularRim, lineWidth: 0.5))
        .shadow(color: palette.paletteShadow, radius: 12, x: 0, y: 4)
        .onAppear {
            query = page.findQuery
            isFocused = true
        }
    }
}

/// Shared circular Liquid Glass icon button used by Peek and Command Palette actions.
struct OrbitMobileCircleIconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: OrbitMobileTokens.ipadPeekButtonSize, height: OrbitMobileTokens.ipadPeekButtonSize)
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

/// Self-contained Orbit Peek modal overlay with centered rounded card and 3 floating
/// circular glass buttons (`×` Close, `⤢` Expand to Tab, `▯` Open in Split).
struct OrbitMobilePeekOverlay: View {
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let coordinator: BrowserTransientBrowsingCoordinator
    let spaceAccess: BrowserSpaceAccessController
    let supportsSplit: Bool
    let onPromoted: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeLease: MobileBrowserTransientPageLease?
    @GestureState private var peekDragOffset: CGFloat = 0
    @State private var dismissHapticCount = 0
    @State private var promoteHapticCount = 0

    private var activeRequest: BrowserPeekRequest? {
        coordinator.peekRequests.last { $0.isSelected(in: browser) }
    }

    var body: some View {
        ZStack {
            if let request = activeRequest,
                let space = browser.spaceModel(matching: request.assignment),
                !spaceAccess.isLocked(space)
            {
                let palette = OrbitMobilePalette(colorScheme: colorScheme)
                let dismissProgress = min(1, max(0, peekDragOffset / 240))
                ZStack {
                    Color.black.opacity(0.32 * (1 - dismissProgress * 0.6))
                        .ignoresSafeArea()
                        .onTapGesture {
                            dismissHapticCount += 1
                            coordinator.dismissPeek(request)
                        }

                    GeometryReader { proxy in
                        let isCompact = proxy.size.width < 600
                        let cardWidth = isCompact ? proxy.size.width - 24 : min(proxy.size.width * 0.85, 920)
                        let cardHeight = isCompact ? proxy.size.height * 0.82 : proxy.size.height * 0.88

                        HStack(alignment: .top, spacing: 10) {
                            ZStack {
                                Color(uiColor: activeLease?.page?.themeColor ?? .systemBackground)
                                if let page = activeLease?.page {
                                    OrbitMobileWebHostRepresentable(page: page)
                                        .id(page.tabID)
                                } else {
                                    ProgressView()
                                }
                            }
                            .overlay(alignment: .top) {
                                Capsule()
                                    .fill(OrbitMobileTokens.grabberFill)
                                    .frame(width: 36, height: 5)
                                    .frame(width: 60, height: 28)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 12)
                                            .updating($peekDragOffset) { value, state, _ in
                                                guard
                                                    abs(value.translation.height)
                                                        > abs(value.translation.width) * 1.2
                                                else { return }
                                                state = value.translation.height
                                            }
                                            .onEnded { value in
                                                guard
                                                    abs(value.translation.height)
                                                        > abs(value.translation.width) * 1.2
                                                else { return }
                                                let dy = value.translation.height
                                                let vy = value.velocity.height
                                                if dy > 80 || vy > 600 {
                                                    dismissHapticCount += 1
                                                    coordinator.dismissPeek(request)
                                                } else if dy < -72 || vy < -600 {
                                                    promoteHapticCount += 1
                                                    expandToTab(request: request, space: space)
                                                }
                                            }
                                    )
                                    .accessibilityLabel(Text("Drag down to close or up to open as tab"))
                            }
                            .frame(width: cardWidth, height: cardHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: palette.paletteShadow, radius: 24, x: 0, y: 12)
                            .offset(y: peekDragOffset * 0.85)
                            .animation(
                                reduceMotion || peekDragOffset != 0 ? nil : OrbitMobileTokens.paletteSpring,
                                value: peekDragOffset
                            )

                            if !isCompact {
                                VStack(spacing: 8) {
                                    OrbitMobileCircleIconButton(systemImage: "xmark", label: "Close Peek") {
                                        dismissHapticCount += 1
                                        coordinator.dismissPeek(request)
                                    }
                                    .keyboardShortcut(.cancelAction)
                                    OrbitMobileCircleIconButton(
                                        systemImage: "arrow.up.left.and.arrow.down.right",
                                        label: "Expand to Tab"
                                    ) {
                                        promoteHapticCount += 1
                                        expandToTab(request: request, space: space)
                                    }
                                    if supportsSplit {
                                        OrbitMobileCircleIconButton(
                                            systemImage: "rectangle.split.2x1",
                                            label: "Open in Split"
                                        ) {
                                            openInSplit(request: request, space: space)
                                        }
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if isCompact {
                                HStack(spacing: 8) {
                                    OrbitMobileCircleIconButton(
                                        systemImage: "arrow.up.left.and.arrow.down.right",
                                        label: "Open as Tab"
                                    ) {
                                        promoteHapticCount += 1
                                        expandToTab(request: request, space: space)
                                    }
                                    OrbitMobileCircleIconButton(systemImage: "xmark", label: "Close Peek") {
                                        dismissHapticCount += 1
                                        coordinator.dismissPeek(request)
                                    }
                                    .keyboardShortcut(.cancelAction)
                                }
                                .padding(10)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .accessibilityAddTraits(.isModal)
                .task(id: request.id) {
                    prepareLease(for: request, in: space)
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: dismissHapticCount)
        .sensoryFeedback(.selection, trigger: promoteHapticCount)
    }

    private func prepareLease(for request: BrowserPeekRequest, in space: SpaceModel) {
        activeLease = pages.host.peekPageLease(for: request) {
            pages.makeTransientPageLease(
                url: request.url,
                in: space,
                presentation: .peek,
                engineNavigation: nil,
                opener: request.sourceTabID,
                onUserActivity: {},
                onDownloadOnlyNavigation: nil
            )
        }
    }

    private func expandToTab(request: BrowserPeekRequest, space: SpaceModel) {
        let targetURL = activeLease?.page?.live.displayURL ?? request.url
        coordinator.dismissPeek(request)
        _ = browser.openNewTab(url: targetURL, in: space.id)
        pages.select()
        onPromoted()
    }

    private func openInSplit(request: BrowserPeekRequest, space: SpaceModel) {
        let targetURL = activeLease?.page?.live.displayURL ?? request.url
        let sourceTabID = browser.shownTab?.id ?? request.sourceTabID
        coordinator.dismissPeek(request)
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        if browser.openLinkInSplit(url: targetURL, joining: sourceTabID, matching: assignment) == nil {
            _ = browser.openNewTab(url: targetURL, in: space.id)
        }
        pages.select()
        onPromoted()
    }
}

/// Minimalist monochrome Ohm (Ω) emblem watermark for Orbit's frosted Empty State.
struct OrbitOhmEmblem: View {
    var size: CGFloat = 92

    var body: some View {
        OrbitOhmShape()
            .stroke(
                style: StrokeStyle(
                    lineWidth: max(2.2, size * 0.068),
                    lineCap: .round,
                    lineJoin: .round
                )
            )
            .frame(width: size, height: size * 0.88)
            .accessibilityHidden(true)
    }
}

private struct OrbitOhmShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let width = rect.width
        let height = rect.height
        let center = CGPoint(x: rect.midX, y: rect.minY + height * 0.46)
        let radius = min(width * 0.36, height * 0.42)
        let footY = rect.minY + height * 0.88

        let startAngle = Angle.degrees(132)
        let endAngle = Angle.degrees(48)

        let leftArcEnd = CGPoint(
            x: center.x + radius * CGFloat(cos(startAngle.radians)),
            y: center.y + radius * CGFloat(sin(startAngle.radians))
        )
        let rightArcEnd = CGPoint(
            x: center.x + radius * CGFloat(cos(endAngle.radians)),
            y: center.y + radius * CGFloat(sin(endAngle.radians))
        )

        path.move(to: CGPoint(x: rect.minX + width * 0.10, y: footY))
        path.addLine(to: CGPoint(x: leftArcEnd.x, y: footY))
        path.addLine(to: leftArcEnd)
        path.addArc(
            center: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rightArcEnd.x, y: footY))
        path.addLine(to: CGPoint(x: rect.maxX - width * 0.10, y: footY))
        return path
    }
}
