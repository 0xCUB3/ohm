import AppKit
import SwiftUI

// MARK: - Held ⌃Tab Recent-Tab Switcher

/// State for the held `⌃Tab` switcher: the window's recent tabs as the core orders them, which one
/// is chosen, and whether the strip shows yet (a quick tap switches without ever flashing it).
@Observable
@MainActor
final class OrbitQuickTabSwitcherController {
    // MARK: - Types

    private struct CachedSnapshot {
        let tabID: UUID
        let spaceID: UUID
        let url: URL?
        let image: NSImage
    }

    // MARK: - Static Variables

    private static let revealDelay: Duration = .milliseconds(140)
    private static let maxCachedSnapshots = 12
    private static let snapshotWidth: CGFloat = 384

    // MARK: - Variables

    private(set) var items: [RecentTabItem] = []
    private(set) var selectedIndex = 0
    private(set) var isActive = false
    private(set) var isVisible = false
    /// The pages left last, the latest at the end.
    private var cachedSnapshots: [CachedSnapshot] = []
    @ObservationIgnored private var pressureSource: (any DispatchSourceMemoryPressure)?
    /// The tab under the pointer, which a click opens.
    @ObservationIgnored private(set) var hoveredIndex: Int?
    /// Whether the pointer made the choice, whose tab then stays where it is.
    @ObservationIgnored private(set) var isFollowingPointer = false
    /// Where the pointer last was. The strip coming up or scrolling under it there chooses nothing.
    @ObservationIgnored private var pointerAtRest = CGPoint.zero
    @ObservationIgnored private var revealTask: Task<Void, Never>?

    // MARK: - Actions - Switching

    /// Starts a held switch on the tab after the shown one (or the oldest, backward).
    /// Answers false when there is no other tab to switch to.
    func begin(with items: [RecentTabItem], backward: Bool) -> Bool {
        guard items.count > 1 else { return false }
        self.items = items
        selectedIndex = backward ? items.count - 1 : 1
        isActive = true
        pointerAtRest = NSEvent.mouseLocation
        revealTask?.cancel()
        revealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.revealDelay)
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.isVisible = true
        }
        return true
    }

    /// Moves the choice one stop on each further press of Tab or an arrow while Control stays held.
    func advance(backward: Bool) {
        guard isActive, !items.isEmpty else { return }
        isFollowingPointer = false
        selectedIndex = (selectedIndex + (backward ? items.count - 1 : 1)) % items.count
        revealTask?.cancel()
        isVisible = true
    }

    /// Chooses the tab the pointer moves onto.
    func followPointer(to index: Int) {
        guard isActive, items.indices.contains(index) else { return }
        hoveredIndex = index
        let location = NSEvent.mouseLocation
        guard location != pointerAtRest else { return }
        pointerAtRest = location
        isFollowingPointer = true
        if selectedIndex != index { selectedIndex = index }
    }

    func pointerLeft(_ index: Int) {
        if hoveredIndex == index { hoveredIndex = nil }
    }

    /// Chooses the tab under the pointer, and answers whether there is one to open.
    func chooseHovered() -> Bool {
        guard isVisible, let hoveredIndex, items.indices.contains(hoveredIndex) else { return false }
        selectedIndex = hoveredIndex
        return true
    }

    /// Ends the switch and answers the chosen tab, or nil when the shown one stays.
    func commit() -> RecentTabItem? {
        defer { cancel() }
        guard isActive, selectedIndex != 0, items.indices.contains(selectedIndex) else { return nil }
        return items[selectedIndex]
    }

    func cancel() {
        revealTask?.cancel()
        revealTask = nil
        isActive = false
        isVisible = false
        items = []
        selectedIndex = 0
        hoveredIndex = nil
        isFollowingPointer = false
    }

    // MARK: - Actions - Snapshots

    /// The picture `tabID` was left with, while its page is still at `currentURL`.
    func snapshot(for tabID: UUID, currentURL: URL?) -> NSImage? {
        cachedSnapshots.first { $0.tabID == tabID && $0.url == currentURL }?.image
    }

    /// Pictures the page of `tabID` as the person leaves it, or as the switcher comes up over it.
    func capture(_ tabID: UUID, in model: BrowserRootModel) {
        guard let page = model.pages.host.page(for: tabID), !page.isPrivateBrowsing,
            Self.mayPicture(tabID, in: page.spaceID, of: model),
            page.nativeView.bounds.width >= 100, page.nativeView.bounds.height >= 100
        else { return }
        let (spaceID, url) = (page.spaceID, page.live.displayURL)
        page.captureViewport(width: Self.snapshotWidth) { [weak self, weak model] image in
            // The tab may have closed, or its Space locked, while the engine drew.
            guard let self, let model, let image, image.size.width > 0, image.size.height > 0,
                Self.mayPicture(tabID, in: spaceID, of: model)
            else { return }
            cachedSnapshots.removeAll { $0.tabID == tabID }
            cachedSnapshots.append(CachedSnapshot(tabID: tabID, spaceID: spaceID, url: url, image: image))
            if cachedSnapshots.count > Self.maxCachedSnapshots { cachedSnapshots.removeFirst() }
            watchMemoryPressure()
        }
    }

    /// The pictures of tabs that closed or whose Space locked since.
    func staleSnapshots(in model: BrowserRootModel) -> Set<UUID> {
        Set(cachedSnapshots.filter { !Self.mayPicture($0.tabID, in: $0.spaceID, of: model) }.map(\.tabID))
    }

    func forgetSnapshots(of tabIDs: Set<UUID>) {
        guard !tabIDs.isEmpty else { return }
        cachedSnapshots.removeAll { tabIDs.contains($0.tabID) }
    }

    /// Whether `tabID` is an open web tab of a Space that is neither private nor locked.
    private static func mayPicture(_ tabID: UUID, in spaceID: UUID, of model: BrowserRootModel) -> Bool {
        guard !model.browser.isPrivateBrowsing, let space = model.browser.spaceModel(spaceID),
            !model.spaceAccess.isLocked(space), let tab = space.shownTab(tabID)
        else { return false }
        return !tab.isStartPage && tab.nativeView == nil
    }

    private func watchMemoryPressure() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.cachedSnapshots.removeAll() }
        }
        pressureSource = source
        source.resume()
    }
}

/// Centered Liquid Glass strip of recent tabs as 16:10 preview cards over a soft blurred scrim,
/// shown while `⌃Tab` is held.
struct OrbitQuickTabSwitcherOverlay: View {
    // MARK: - Static Variables

    private static let cardWidth: CGFloat = 176
    private static let cardHeight: CGFloat = 110
    private static let cardCornerRadius: CGFloat = OrbitTokens.floatCornerRadius
    private static let cardSpacing: CGFloat = 12
    private static let stripPadding: CGFloat = 14
    private static let stripCornerRadius: CGFloat = cardCornerRadius + stripPadding
    private static let maxStripWidth: CGFloat = 980

    // MARK: - Variables

    let model: BrowserRootModel
    let controller: OrbitQuickTabSwitcherController

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var scrimTint: Color {
        if colorScheme == .dark {
            return BrowserStartPageCard.ground.opacity(reduceTransparency ? 0.88 : 0.46)
        }
        return Color.white.opacity(reduceTransparency ? 0.82 : 0.24)
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let maxAllowedWidth = min(
                Self.maxStripWidth,
                max(Self.cardWidth + Self.stripPadding * 2, proxy.size.width - 48)
            )
            let count = CGFloat(controller.items.count)
            let stripWidth = min(
                maxAllowedWidth,
                count * Self.cardWidth + max(0, count - 1) * Self.cardSpacing + Self.stripPadding * 2
            )

            ZStack {
                scrim
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                ScrollViewReader { scrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Self.cardSpacing) {
                            ForEach(Array(controller.items.enumerated()), id: \.offset) { index, item in
                                card(for: item, isSelected: index == controller.selectedIndex)
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active: controller.followPointer(to: index)
                                        case .ended: controller.pointerLeft(index)
                                        }
                                    }
                                    .id(index)
                            }
                        }
                        .padding(Self.stripPadding)
                    }
                    .frame(width: stripWidth)
                    .onChange(of: controller.selectedIndex, initial: true) { _, index in
                        if reduceMotion {
                            scrollProxy.scrollTo(index, anchor: controller.isFollowingPointer ? nil : .center)
                        } else {
                            withAnimation(OhmMotion.micro) {
                                scrollProxy.scrollTo(index, anchor: controller.isFollowingPointer ? nil : .center)
                            }
                        }
                    }
                }
                .orbitFloatingSurface(
                    in: RoundedRectangle(cornerRadius: Self.stripCornerRadius, style: .continuous),
                    prominence: .commandBar
                )
                .overlay {
                    RoundedRectangle(cornerRadius: Self.stripCornerRadius, style: .continuous)
                        .strokeBorder(specularBorderGradient, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("orbit-quick-tab-switcher")
                .accessibilityLabel("Recent tabs")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: controller.items.first?.focusedTabID) {
            if let shown = controller.items.first?.focusedTabID { controller.capture(shown, in: model) }
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var scrim: some View {
        if reduceTransparency {
            Rectangle().fill(scrimTint)
        } else {
            OrbitVisualEffectRepresentable(material: .popover, blendingMode: .withinWindow)
                .overlay { Rectangle().fill(scrimTint) }
        }
    }

    private var specularBorderGradient: LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: [Color.white.opacity(0.20), Color.white.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color.white.opacity(0.75), Color.black.opacity(0.10)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var blankCardFill: Color {
        if colorScheme == .dark {
            return BrowserStartPageCard.surface.opacity(0.88)
        }
        return BrowserStartPageCard.surface.opacity(0.78)
    }

    @ViewBuilder
    private func card(for item: RecentTabItem, isSelected: Bool) -> some View {
        let space = model.browser.spaceModel(item.spaceID)
        let isLocked = space.map(model.spaceAccess.isLocked) ?? false
        let tab = isLocked ? nil : space?.shownTab(item.focusedTabID)
        let title: String = {
            if isLocked { return space?.settings.name ?? String(localized: "Untitled") }
            let resolved = tab?.shownTitle(in: model.browser.core.state) ?? ""
            return resolved.isEmpty ? String(localized: "Untitled") : resolved
        }()
        let currentURL = tab.flatMap { model.pages.host.page(for: $0.id)?.live.displayURL ?? $0.address }
        let snapshot = tab.flatMap {
            $0.isStartPage ? nil : controller.snapshot(for: $0.id, currentURL: currentURL)
        }
        let shape = RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)

        VStack(spacing: 8) {
            ZStack {
                if let snapshot {
                    Image(nsImage: snapshot)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        // A page is known by its top.
                        .frame(width: Self.cardWidth, height: Self.cardHeight, alignment: .top)
                        .clipped()
                } else {
                    blankCardBackground(shape: shape)
                    centeredIcon(for: tab, isLocked: isLocked)
                }
            }
            .frame(width: Self.cardWidth, height: Self.cardHeight)
            .clipShape(shape)
            .overlay(alignment: .bottomLeading) {
                if snapshot != nil {
                    faviconBadge(for: tab)
                        .padding(7)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.tabIDs.count > 1 {
                    splitBadge
                        .padding(7)
                }
            }
            .overlay {
                shape.strokeBorder(specularBorderGradient, lineWidth: 0.75)
            }
            .overlay {
                if isSelected {
                    shape.strokeBorder(Color.accentColor, lineWidth: 2.25)
                        .overlay {
                            shape
                                .inset(by: 2)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.28) : Color.white.opacity(0.75),
                                    lineWidth: 0.75
                                )
                        }
                }
            }
            .shadow(
                color: .black.opacity(
                    isSelected ? (colorScheme == .dark ? 0.44 : 0.18) : (colorScheme == .dark ? 0.24 : 0.08)
                ),
                radius: isSelected ? 12 : 6,
                x: 0,
                y: isSelected ? 5 : 2
            )

            Text(verbatim: title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.primary.opacity(isSelected ? 1 : 0.88))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Self.cardWidth - 4)
        }
        .scaleEffect(isSelected && !reduceMotion ? 1.03 : 1.0)
        .animation(reduceMotion ? nil : OhmMotion.micro, value: isSelected)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func blankCardBackground(shape: RoundedRectangle) -> some View {
        if reduceTransparency {
            shape.fill(colorScheme == .dark ? BrowserStartPageCard.surface : Color(nsColor: .controlBackgroundColor))
        } else {
            shape
                .fill(.thinMaterial)
                .overlay { shape.fill(blankCardFill) }
        }
    }

    @ViewBuilder
    private func centeredIcon(for tab: TabStateModel?, isLocked: Bool) -> some View {
        if isLocked {
            Image(systemName: "lock.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
        } else if let tab {
            OrbitTabFaviconView(
                tab: tab,
                favicons: model.browser.core.state.favicons,
                size: 30,
                cornerRadius: 7
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.08), radius: 6, y: 2)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func faviconBadge(for tab: TabStateModel?) -> some View {
        let badgeShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Group {
            if let tab {
                OrbitTabFaviconView(
                    tab: tab,
                    favicons: model.browser.core.state.favicons,
                    size: 16,
                    cornerRadius: 4
                )
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 24, height: 24)
        .background {
            if reduceTransparency {
                badgeShape.fill(
                    colorScheme == .dark ? BrowserStartPageCard.surface : Color(nsColor: .windowBackgroundColor))
            } else {
                badgeShape.fill(.ultraThinMaterial)
                    .overlay {
                        badgeShape.fill(
                            colorScheme == .dark
                                ? BrowserStartPageCard.surface.opacity(0.65) : Color.white.opacity(0.55)
                        )
                    }
            }
        }
        .overlay {
            badgeShape.strokeBorder(specularBorderGradient, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 4, y: 1.5)
    }

    private var splitBadge: some View {
        let badgeShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Image(systemName: "rectangle.split.2x1.fill")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 20)
            .background {
                if reduceTransparency {
                    badgeShape.fill(
                        colorScheme == .dark ? BrowserStartPageCard.surface : Color(nsColor: .windowBackgroundColor))
                } else {
                    badgeShape.fill(.ultraThinMaterial)
                        .overlay {
                            badgeShape.fill(
                                colorScheme == .dark
                                    ? BrowserStartPageCard.surface.opacity(0.65) : Color.white.opacity(0.55)
                            )
                        }
                }
            }
            .overlay {
                badgeShape.strokeBorder(specularBorderGradient, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.12), radius: 3, y: 1)
    }
}
