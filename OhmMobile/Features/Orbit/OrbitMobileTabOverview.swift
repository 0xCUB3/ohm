import SwiftUI
import UIKit

/// The tab overview for iPhone and iPad, matching Safari on iOS and iPadOS 27.
///
/// Hosts a UIKit `UICollectionView` grid under a hardware-accelerated blur
/// backdrop so opening, closing, scrolling 60+ tabs, swiping cards left to
/// close, dragging to reorder, and switching Spaces run smoothly without
/// SwiftUI layout churn.
struct OrbitMobileTabOverview: View {
    // MARK: - Static Variables

    private static let controlSize: CGFloat = 44
    private static let padControlSize: CGFloat = 42

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transition: OrbitMobileOverviewTransition
    let hasDownloads: Bool
    let isPadLayout: Bool
    let togglePrivateBrowsing: () -> Void

    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isSearching = false
    @State private var query = ""
    @State private var shareItem: SharePayload?
    @FocusState private var isFieldFocused: Bool

    private var browser: BrowserStore { model.browser }
    private var barIsOnTop: Bool { verticalSizeClass == .compact }

    private struct SharePayload: Identifiable {
        let id = UUID()
        let url: URL
    }

    // MARK: - Body

    var body: some View {
        let topInset: CGFloat = isPadLayout ? 4 : 4
        let bottomInset: CGFloat = isPadLayout || barIsOnTop ? 16 : 8

        ZStack {
            // Warm neutral black in dark mode (never navy), soft grouped ground in light mode.
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()

            OrbitMobileOverviewGridRepresentable(
                model: model,
                sync: sync,
                transition: transition,
                isPad: isPadLayout,
                isCompactHeight: barIsOnTop,
                query: query,
                topInset: topInset,
                bottomInset: bottomInset,
                onSelectTab: { id in
                    endSearch()
                    transition.close(to: id, model: model)
                },
                onCloseOverview: {
                    endSearch()
                    transition.close(to: nil, model: model)
                },
                onShareURL: { url, _ in
                    shareItem = SharePayload(url: url)
                },
                onStepSpace: { delta in
                    stepSwitcher(by: delta)
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)

            // Hardware-accelerated blur layer driven by `UIViewPropertyAnimator`.
            OrbitMobileOverviewBlurOverlay(transition: transition)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Group {
                if isPadLayout {
                    iPadTopBar
                } else {
                    phoneTopBar
                }
            }
            .opacity(Double(transition.overviewBarOpacity))
            .accessibilityHidden(!transition.phase.isOpenOrOpening)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isPadLayout && !barIsOnTop {
                OrbitMobileOverviewBar(
                    model: model,
                    transition: transition,
                    onTogglePrivateBrowsing: togglePrivateBrowsing
                )
                .opacity(Double(transition.overviewBarOpacity))
                .accessibilityHidden(!transition.phase.isOpenOrOpening)
            }
        }
        .opacity(transition.phase.showsOverviewSurface ? 1 : 0)
        .allowsHitTesting(transition.phase.isOpenOrOpening)
        .accessibilityElement(children: .contain)
        .accessibilityHidden(!transition.phase.showsOverviewSurface)
        .accessibilityAction(.escape) {
            if isSearching {
                endSearch()
            } else {
                transition.close(to: nil, model: model)
            }
        }
        .sheet(item: $shareItem) { payload in
            OrbitActivityShareSheet(url: payload.url)
        }
        .onChange(of: transition.phase) { _, phase in
            if phase == .closed { endSearch() }
        }
    }

    // MARK: - Actions - Switcher Stepping

    /// Steps through `[Private, Space 1, Space 2, ...]`, matching Safari's tab group swipe.
    private func stepSwitcher(by delta: Int) {
        let items = OrbitMobileOverviewSwitcher.items(in: browser)
        guard items.count > 1 else { return }
        let currentIndex = OrbitMobileOverviewSwitcher.selectedIndex(in: browser)
        let targetIndex = max(0, min(items.count - 1, currentIndex + delta))
        guard targetIndex != currentIndex else { return }
        OrbitMobileOverviewSwitcher.activate(
            items[targetIndex],
            model: model,
            transition: transition,
            forward: targetIndex > currentIndex,
            togglePrivateBrowsing: togglePrivateBrowsing)
    }

    // MARK: - Actions - Phone Top Bar

    private var phoneTopBar: some View {
        GlassEffectContainer {
            if isSearching {
                searchBar
            } else {
                HStack(spacing: 10) {
                    if barIsOnTop {
                        moreMenu(size: Self.controlSize).glassEffect(.regular.interactive(), in: .circle)
                    }
                    Button("Search Tabs", systemImage: "magnifyingglass") {
                        isSearching = true
                        isFieldFocused = true
                    }
                    .frame(width: Self.controlSize, height: Self.controlSize)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
                    if hasDownloads {
                        Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                            .frame(width: Self.controlSize, height: Self.controlSize)
                            .contentShape(.circle)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    Spacer()
                    if barIsOnTop {
                        OrbitMobileOverviewSwitcher(
                            model: model,
                            transition: transition,
                            onTogglePrivateBrowsing: togglePrivateBrowsing
                        )
                        Spacer()
                        HStack(spacing: 10) {
                            Button("New Tab", systemImage: "plus") {
                                transition.dismissImmediately()
                                model.openNewTabAndSearch()
                            }
                            .frame(width: Self.controlSize, height: Self.controlSize)
                            .contentShape(.circle)
                            .glassEffect(.regular.interactive(), in: .circle)
                            doneButton(size: Self.controlSize)
                        }
                    } else {
                        moreMenu(size: Self.controlSize).glassEffect(.regular.interactive(), in: .circle)
                    }
                }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.title3)
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        .padding(.horizontal, 16)
        .padding(.top, barIsOnTop ? 8 : 4)
        .padding(.bottom, 8)
    }

    // MARK: - Actions - iPad Single Top Bar (matches iPadOS 27 Safari)

    private var iPadTopBar: some View {
        GlassEffectContainer {
            if isSearching {
                searchBar
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
            } else {
                ZStack {
                    OrbitMobileOverviewSwitcher(
                        model: model,
                        transition: transition,
                        onTogglePrivateBrowsing: togglePrivateBrowsing
                    )
                    HStack(spacing: 10) {
                        Button("Sidebar", systemImage: "sidebar.left") {
                            transition.close(to: nil, model: model) {
                                if !model.showsSidebar { model.toggleSidebar() }
                            }
                        }
                        .frame(width: Self.padControlSize, height: Self.padControlSize)
                        .contentShape(.circle)
                        .glassEffect(.regular.interactive(), in: .circle)

                        moreMenu(size: Self.padControlSize)
                            .glassEffect(.regular.interactive(), in: .circle)

                        if hasDownloads {
                            Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                                .frame(width: Self.padControlSize, height: Self.padControlSize)
                                .contentShape(.circle)
                                .glassEffect(.regular.interactive(), in: .circle)
                        }

                        Spacer()

                        HStack(spacing: 0) {
                            Button("New Tab", systemImage: "plus") {
                                transition.dismissImmediately()
                                model.openNewTabAndSearch()
                            }
                            .frame(width: Self.padControlSize, height: Self.padControlSize)
                            .contentShape(.rect)
                            Button("Search Tabs", systemImage: "magnifyingglass") {
                                isSearching = true
                                isFieldFocused = true
                            }
                            .frame(width: Self.padControlSize, height: Self.padControlSize)
                            .contentShape(.rect)
                        }
                        .glassEffect(.regular.interactive(), in: .capsule)

                        doneButton(size: Self.padControlSize)
                    }
                }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.body.weight(.medium))
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    // MARK: - Actions - Shared Controls

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search Tabs", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isFieldFocused)
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: Self.controlSize)
                        .contentShape(.rect)
                }
            }
            .font(.body)
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(height: Self.controlSize)
            .glassEffect(.regular.interactive(), in: .capsule)
            Button("Cancel", systemImage: "xmark", action: endSearch)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    private func endSearch() {
        guard isSearching || !query.isEmpty else { return }
        isFieldFocused = false
        isSearching = false
        query = ""
    }

    private func moreMenu(size: CGFloat) -> some View {
        Menu {
            Group {
                Button("History", systemImage: "clock") { model.send(.present(.history)) }
                Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
                Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                Divider()
                OrbitMobilePrivateBrowsingButton(isPrivate: browser.isPrivateBrowsing) {
                    togglePrivateBrowsing()
                }
                Button("Settings", systemImage: "gearshape") { model.openSettings() }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("More", systemImage: "ellipsis")
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
    }

    private func doneButton(size: CGFloat) -> some View {
        Button("Done", systemImage: "checkmark") {
            transition.close(to: nil, model: model)
        }
        .font(.title3.weight(.medium))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .contentShape(.circle)
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
        .contextMenu {
            if !model.selectedSpaceIsLocked {
                Button("Close All Tabs", systemImage: "xmark", role: .destructive) {
                    model.closeAllTabs()
                }
            }
        }
    }
}

/// Bottom toolbar on portrait iPhone matching iOS 27 Safari: `+`, scrollable/swipeable
/// `Private | Spaces` capsule switcher, and blue checkmark `Done` with long-press Close All.
struct OrbitMobileOverviewBar: View {
    // MARK: - Static Variables

    static let height: CGFloat = controlSize + 10
    private static let controlSize: CGFloat = 48

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transition: OrbitMobileOverviewTransition
    let onTogglePrivateBrowsing: () -> Void

    // MARK: - Body

    var body: some View {
        HStack(spacing: 12) {
            Button("New Tab", systemImage: "plus") {
                transition.dismissImmediately()
                model.openNewTabAndSearch()
            }
            .font(.title3)
            .frame(width: Self.controlSize, height: Self.controlSize)
            .contentShape(.circle)
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)

            Spacer(minLength: 0)

            OrbitMobileOverviewSwitcher(
                model: model,
                transition: transition,
                onTogglePrivateBrowsing: onTogglePrivateBrowsing
            )

            Spacer(minLength: 0)

            Button("Done", systemImage: "checkmark") {
                transition.close(to: nil, model: model)
            }
            .font(.title3.weight(.medium))
            .foregroundStyle(.white)
            .frame(width: Self.controlSize, height: Self.controlSize)
            .contentShape(.circle)
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
            .contextMenu {
                if !model.selectedSpaceIsLocked {
                    Button("Close All Tabs", systemImage: "xmark", role: .destructive) {
                        model.closeAllTabs()
                    }
                }
            }
        }
        .labelStyle(.iconOnly)
        .frame(maxWidth: OrbitMobileTokens.iphoneBarWidth + 24)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
    }
}

/// Safari-style capsule switcher containing Private Browsing plus every Space.
/// Supports tapping any segment or dragging sideways across the capsule to scrub.
struct OrbitMobileOverviewSwitcher: View {
    // MARK: - Types

    enum Entry: Identifiable, Equatable {
        case `private`
        case space(UUID)

        var id: String {
            switch self {
            case .private: "private"
            case .space(let id): id.uuidString
            }
        }
    }

    // MARK: - Static Variables

    private static let capsuleHeight: CGFloat = 46

    static func items(in browser: BrowserStore) -> [Entry] {
        [.private] + browser.spaceModels.map { .space($0.id) }
    }

    static func selectedIndex(in browser: BrowserStore) -> Int {
        if browser.isPrivateBrowsing { return 0 }
        let idx = browser.spaceModels.firstIndex(where: { $0.id == browser.selectedSpaceID }) ?? 0
        return idx + 1
    }

    @MainActor
    static func activate(
        _ entry: Entry,
        model: MobileBrowserRootModel,
        transition: OrbitMobileOverviewTransition,
        forward: Bool,
        togglePrivateBrowsing: () -> Void
    ) {
        switch entry {
        case .private:
            if !model.browser.isPrivateBrowsing {
                togglePrivateBrowsing()
                transition.overviewController?.animateSpaceSlide(forward: forward)
            }
        case .space(let id):
            if model.browser.isPrivateBrowsing {
                togglePrivateBrowsing()
                model.selectSpace(id)
                transition.overviewController?.animateSpaceSlide(forward: forward)
            } else if id != model.browser.selectedSpaceID {
                model.selectSpace(id)
                transition.overviewController?.animateSpaceSlide(forward: forward)
            }
        }
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transition: OrbitMobileOverviewTransition
    let onTogglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection
    @State private var editedSpace: SpaceSheet.Subject?
    @State private var scrubOffset: CGFloat = 0
    @State private var hapticCount = 0

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        let entries = Self.items(in: browser)
        let selectedIdx = Self.selectedIndex(in: browser)

        ViewThatFits(in: .horizontal) {
            row(entries: entries, selectedIdx: selectedIdx)
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    row(entries: entries, selectedIdx: selectedIdx)
                }
                .onAppear {
                    if entries.indices.contains(selectedIdx) {
                        scroll.scrollTo(entries[selectedIdx].id, anchor: .center)
                    }
                }
                .onChange(of: selectedIdx) { _, idx in
                    guard entries.indices.contains(idx) else { return }
                    withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                        scroll.scrollTo(entries[idx].id, anchor: .center)
                    }
                }
            }
        }
        .frame(height: Self.capsuleHeight)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .scaleEffect(scrubOffset == 0 || reduceMotion ? 1 : 1.03)
        .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: scrubOffset == 0)
        .simultaneousGesture(scrubGesture(entries: entries, selectedIdx: selectedIdx))
        .sensoryFeedback(.selection, trigger: hapticCount)
        .sheet(item: $editedSpace) { SpaceSheet($0, browser: browser, access: model.spaceAccess) }
    }

    private func row(entries: [Entry], selectedIdx: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                let isSelected = idx == selectedIdx
                Button {
                    withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                        Self.activate(
                            entry,
                            model: model,
                            transition: transition,
                            forward: idx > selectedIdx,
                            togglePrivateBrowsing: onTogglePrivateBrowsing)
                    }
                    hapticCount += 1
                } label: {
                    segmentLabel(entry: entry, isSelected: isSelected)
                        .padding(.horizontal, 14)
                        .frame(height: Self.capsuleHeight - 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                    .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "switcherPill", in: selection)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .contextMenu {
                    if case .space(let id) = entry, let space = browser.spaceModels.first(where: { $0.id == id }) {
                        Group {
                            if !browser.isPrivateBrowsing, !model.spaceAccess.isLocked(space) {
                                Button("Edit Space…", systemImage: "pencil") { editedSpace = .edit(space.id) }
                            }
                            Button("New Space…", systemImage: "plus") { editedSpace = .new }
                        }
                        .labelStyle(.titleAndIcon)
                    }
                }
                .id(entry.id)
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func segmentLabel(entry: Entry, isSelected: Bool) -> some View {
        switch entry {
        case .private:
            Text("Private")
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .accessibilityLabel(Text("Private Browsing"))
        case .space(let id):
            if let space = browser.spaceModels.first(where: { $0.id == id }) {
                let locked = model.spaceAccess.isLocked(space)
                let count = locked ? 0 : OrbitUnboxedTabListView.openTabs(in: space).count
                let text =
                    isSelected && !browser.isPrivateBrowsing && count > 0
                    ? String(localized: "\(space.settings.name), \(count)") : space.settings.name
                HStack(spacing: 5) {
                    if locked { Image(systemName: "lock.fill").font(.caption) }
                    Text(verbatim: text)
                }
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
            }
        }
    }

    private func scrubGesture(entries: [Entry], selectedIdx: Int) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                scrubOffset = value.translation.width
            }
            .onEnded { value in
                defer { scrubOffset = 0 }
                guard abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                let projected = value.translation.width + value.velocity.width * 0.12
                let delta = projected > 36 ? 1 : (projected < -36 ? -1 : 0)
                guard delta != 0 else { return }
                let nextIdx = max(0, min(entries.count - 1, selectedIdx + delta))
                guard nextIdx != selectedIdx else { return }
                withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                    Self.activate(
                        entries[nextIdx],
                        model: model,
                        transition: transition,
                        forward: delta > 0,
                        togglePrivateBrowsing: onTogglePrivateBrowsing)
                }
                hapticCount += 1
            }
    }
}

/// Bridges `OrbitMobileTabOverviewController` into SwiftUI and binds it to
/// `OrbitMobileOverviewTransition`.
private struct OrbitMobileOverviewGridRepresentable: UIViewControllerRepresentable {
    let model: MobileBrowserRootModel
    let sync: BrowserSync?
    let transition: OrbitMobileOverviewTransition
    let isPad: Bool
    let isCompactHeight: Bool
    let query: String
    let topInset: CGFloat
    let bottomInset: CGFloat
    let onSelectTab: (UUID) -> Void
    let onCloseOverview: () -> Void
    let onShareURL: (URL, String) -> Void
    let onStepSpace: (Int) -> Void

    func makeUIViewController(context: Context) -> OrbitMobileTabOverviewController {
        let controller = OrbitMobileTabOverviewController()
        transition.overviewController = controller
        transition.overviewRootView = controller.view
        return controller
    }

    func updateUIViewController(_ controller: OrbitMobileTabOverviewController, context: Context) {
        transition.overviewController = controller
        transition.overviewRootView = controller.view
        let isShown = transition.phase.showsOverviewSurface
        controller.view.isHidden = !isShown
        controller.view.accessibilityElementsHidden = !isShown
        controller.view.isUserInteractionEnabled = transition.phase.isOpenOrOpening
        // Observe live tab/space changes so the diffable data source stays current.
        _ = model.browser.shownTab?.id
        _ = model.browser.shownSpace?.sidebar
        _ = model.browser.shownSpace?.tabs.models.count
        _ = model.browser.isPrivateBrowsing
        _ = model.selectedSpaceIsLocked
        controller.setContentInsets(top: topInset, bottom: bottomInset)
        let gridContext = OrbitMobileTabOverviewController.Context(
            model: model,
            sync: sync,
            isPad: isPad,
            isCompactHeight: isCompactHeight,
            query: query,
            onSelectTab: onSelectTab,
            onCloseOverview: onCloseOverview,
            onShareURL: onShareURL,
            onStepSpace: onStepSpace)
        controller.apply(context: gridContext, animated: transition.phase.isOpenOrOpening)
    }
}

/// Hardware-accelerated `UIVisualEffectView` overlay controlled by
/// `OrbitMobileOverviewTransition`'s `UIViewPropertyAnimator`.
private struct OrbitMobileOverviewBlurOverlay: UIViewRepresentable {
    let transition: OrbitMobileOverviewTransition

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: nil)
        view.isHidden = true
        view.alpha = 0
        view.isUserInteractionEnabled = false
        transition.blurView = view
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        transition.blurView = view
    }
}

/// Hosts UIKit view pointers for `OrbitMobileOverviewTransition` without
/// affecting SwiftUI layout.
struct OrbitMobileTransitionAnchor: UIViewRepresentable {
    let attach: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        attach(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        attach(view)
    }
}

/// Native iOS Share Sheet wrapper for context menu sharing via `BrowserCopiedLink`.
private struct OrbitActivityShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
