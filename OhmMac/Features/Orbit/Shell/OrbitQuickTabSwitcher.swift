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

    private struct CaptureTicket: Equatable {
        let tabID: UUID
        let spaceID: UUID
        let url: URL?
        let navigationCount: Int
        let generation: Int
    }

    private struct PendingCapture {
        let ticket: CaptureTicket
        weak var page: BrowserPage?
        weak var model: BrowserRootModel?
    }

    // MARK: - Static Variables

    private static let revealDelay: Duration = .milliseconds(140)
    private static let maxCachedSnapshots = 12
    private static let maxConcurrentCaptures = 2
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
    @ObservationIgnored private var captureGenerations: [UUID: Int] = [:]
    @ObservationIgnored private var inFlightCaptures: [UUID: CaptureTicket] = [:]
    @ObservationIgnored private var queuedCaptures: [PendingCapture] = []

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
    /// Bounds concurrent captures, coalesces duplicate requests for the same tab state, and guards
    /// completion with per-tab generations so stale frames never overwrite newer snapshots.
    func capture(_ tabID: UUID, in model: BrowserRootModel) {
        guard let page = model.pages.host.page(for: tabID),
            Self.mayCapture(page, tabID: tabID, in: model)
        else { return }
        let spaceID = page.spaceID
        let url = page.live.displayURL
        let navigationCount = page.committedNavigationCount

        // Coalesce duplicates when the exact same page state is already capturing or queued.
        if let active = inFlightCaptures[tabID],
            active.generation == captureGenerations[tabID],
            active.spaceID == spaceID, active.url == url, active.navigationCount == navigationCount
        {
            return
        }
        if queuedCaptures.contains(where: {
            let ticket = $0.ticket
            return ticket.tabID == tabID && ticket.generation == captureGenerations[tabID]
                && ticket.spaceID == spaceID && ticket.url == url && ticket.navigationCount == navigationCount
        }) {
            return
        }

        let generation = nextGeneration(for: tabID)
        queuedCaptures.removeAll { $0.ticket.tabID == tabID }
        let request = PendingCapture(
            ticket: CaptureTicket(
                tabID: tabID, spaceID: spaceID, url: url, navigationCount: navigationCount, generation: generation),
            page: page, model: model)
        if inFlightCaptures.count < Self.maxConcurrentCaptures, inFlightCaptures[tabID] == nil {
            startCapture(request)
        } else {
            queuedCaptures.append(request)
            if queuedCaptures.count > Self.maxCachedSnapshots { queuedCaptures.removeFirst() }
        }
    }

    /// The pictures of tabs that closed or whose Space locked since.
    func staleSnapshots(in model: BrowserRootModel) -> Set<UUID> {
        Set(cachedSnapshots.filter { !Self.mayPicture($0.tabID, in: $0.spaceID, of: model) }.map(\.tabID))
    }

    func forgetSnapshots(of tabIDs: Set<UUID>) {
        guard !tabIDs.isEmpty else { return }
        cachedSnapshots.removeAll { tabIDs.contains($0.tabID) }
        queuedCaptures.removeAll { tabIDs.contains($0.ticket.tabID) }
        for tabID in tabIDs { _ = nextGeneration(for: tabID) }
    }

    private func nextGeneration(for tabID: UUID) -> Int {
        let next = (captureGenerations[tabID] ?? 0) &+ 1
        captureGenerations[tabID] = next
        return next
    }

    private func isCurrent(_ ticket: CaptureTicket, page: BrowserPage?, model: BrowserRootModel?) -> Bool {
        guard captureGenerations[ticket.tabID] == ticket.generation,
            let model, let page,
            !page.isPrivateBrowsing,
            page.spaceID == ticket.spaceID,
            page.live.displayURL == ticket.url,
            page.committedNavigationCount == ticket.navigationCount,
            Self.mayPicture(ticket.tabID, in: ticket.spaceID, of: model)
        else { return false }
        return true
    }

    private func startCapture(_ request: PendingCapture) {
        let ticket = request.ticket
        guard let model = request.model, let page = request.page,
            Self.mayCapture(page, tabID: ticket.tabID, in: model),
            isCurrent(ticket, page: page, model: model)
        else {
            drainCaptureQueue()
            return
        }
        inFlightCaptures[ticket.tabID] = ticket
        page.captureViewport(
            width: Self.snapshotWidth,
            shouldDecode: { [weak self, weak page, weak model] in
                guard let self else { return false }
                return self.isCurrent(ticket, page: page, model: model)
            },
            completion: { [weak self, weak page, weak model] image in
                guard let self else { return }
                if self.inFlightCaptures[ticket.tabID]?.generation == ticket.generation {
                    self.inFlightCaptures.removeValue(forKey: ticket.tabID)
                }
                defer { self.drainCaptureQueue() }
                // The tab may have closed, navigated, changed privacy, or locked while the engine drew.
                guard let image, image.size.width > 0, image.size.height > 0,
                    self.isCurrent(ticket, page: page, model: model)
                else { return }
                self.cachedSnapshots.removeAll { $0.tabID == ticket.tabID }
                self.cachedSnapshots.append(
                    CachedSnapshot(tabID: ticket.tabID, spaceID: ticket.spaceID, url: ticket.url, image: image))
                if self.cachedSnapshots.count > Self.maxCachedSnapshots { self.cachedSnapshots.removeFirst() }
                self.watchMemoryPressure()
            }
        )
    }

    private func drainCaptureQueue() {
        queuedCaptures.removeAll { captureGenerations[$0.ticket.tabID] != $0.ticket.generation }
        while inFlightCaptures.count < Self.maxConcurrentCaptures,
            let index = queuedCaptures.firstIndex(where: { inFlightCaptures[$0.ticket.tabID] == nil })
        {
            let next = queuedCaptures.remove(at: index)
            startCapture(next)
        }
    }

    private static func mayCapture(_ page: BrowserPage, tabID: UUID, in model: BrowserRootModel) -> Bool {
        guard !page.isPrivateBrowsing,
            mayPicture(tabID, in: page.spaceID, of: model),
            let window = page.nativeView.window, window.isVisible, !window.isMiniaturized,
            window.occlusionState.contains(.visible),
            page.nativeView.bounds.width >= 100, page.nativeView.bounds.height >= 100
        else { return false }
        return true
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
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cachedSnapshots.removeAll()
                self.queuedCaptures.removeAll()
                for tabID in self.inFlightCaptures.keys { _ = self.nextGeneration(for: tabID) }
            }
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
            return OrbitGround.popover(for: colorScheme).opacity(reduceTransparency ? 0.88 : 0.46)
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
        OrbitGround.raised(for: colorScheme).opacity(colorScheme == .dark ? 0.88 : 0.78)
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
            shape.fill(
                colorScheme == .dark ? OrbitGround.raised(for: colorScheme) : Color(nsColor: .controlBackgroundColor))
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
                    colorScheme == .dark ? OrbitGround.raised(for: colorScheme) : Color(nsColor: .windowBackgroundColor)
                )
            } else {
                badgeShape.fill(.ultraThinMaterial)
                    .overlay {
                        badgeShape.fill(
                            colorScheme == .dark
                                ? OrbitGround.raised(for: colorScheme).opacity(0.65) : Color.white.opacity(0.55)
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
                        colorScheme == .dark
                            ? OrbitGround.raised(for: colorScheme) : Color(nsColor: .windowBackgroundColor))
                } else {
                    badgeShape.fill(.ultraThinMaterial)
                        .overlay {
                            badgeShape.fill(
                                colorScheme == .dark
                                    ? OrbitGround.raised(for: colorScheme).opacity(0.65) : Color.white.opacity(0.55)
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
