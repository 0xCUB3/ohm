import SwiftUI

/// The shown web tab, its bar and what rises over them. It stays mounted under every other stage, so a page keeps its
/// place and its sound while the window shows tabs or agents.
struct VersoWebView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let privateBrowsing: MobilePrivateBrowsingSwitch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var scroll = OrbitWebViewScrollObserver()
    /// The safe areas with the keyboard down, which the page keeps while the keyboard comes and goes.
    @State private var safeArea = EdgeInsets()
    @State private var controlsHeight: CGFloat = 0

    private var zoom: VersoTabsZoom { .of(model) }
    private var drag: VersoPillDrag { zoom.drag }
    private var isInFront: Bool { if case .web = model.stage { true } else { false } }
    private var isEditing: Bool { model.presentation.bars == .field }
    /// A phone on its side has its bar along the top, as Safari's does. The address field lies over it there, and opens
    /// out of the one along the bottom.
    private var barIsOnTop: Bool { verticalSizeClass == .compact }
    private var showsBar: Bool { model.presentation.bars != .hidden && !(isEditing && barIsOnTop) }

    /// A narrow iPad window has its controls over the top of the content.
    private var topBarInset: CGFloat {
        if barIsOnTop { return OrbitMobileTokens.landscapeBarHeight }
        return UIDevice.current.userInterfaceIdiom == .pad ? max(0, controlsHeight - safeArea.top) : 0
    }

    /// Constant while the bar tucks, hides or makes way for the keyboard, so nothing re-insets the page mid-scroll or
    /// while someone types.
    private var pageBottomInset: CGFloat { barIsOnTop ? 0 : OrbitMobileTokens.iphoneCapsuleHeight + 18 }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: barIsOnTop ? .top : .bottom) {
            Color(uiColor: OrbitMobileTokens.canvas).ignoresSafeArea()
            pages
            if isInFront {
                if showsBar { bar }
                VersoApprovalLip(model: model) { scroll.staysFull = $0 }
                    .padding(.horizontal, 18).padding(.bottom, barIsOnTop ? 8 : pageBottomInset - 10)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .animation(OrbitMobileTokens.contentMotion) { $0.opacity(drag.phase == .lifted ? 0 : 1) }
            }
            OrbitMobilePeekOverlay(
                browser: model.browser, pages: model.pages, coordinator: transientBrowsing,
                spaceAccess: model.spaceAccess, supportsSplit: false, onPromoted: { model.pages.select() },
                onAsk: model.askAboutPage)
        }
        .onGeometryChange(for: CGFloat.self, of: \.containerCornerInsets.topLeading.height) { controlsHeight = $0 }
        .background {
            // Measured inside the view that ignores the keyboard: outside it, the insets still count the keyboard.
            Color.clear.onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeArea = $0 }
                .ignoresSafeArea(.keyboard)
        }
        .allowsHitTesting(isInFront).accessibilityHidden(!isInFront)
        .onChange(of: model.selectedPage?.tabID, initial: true) { scroll.observe(model.selectedPage?.webView) }
    }

    // MARK: - Actions - Pages

    private var pages: some View {
        let makesRoomForField = isEditing && model.browser.shownTab.map(OrbitMobileTokens.isStartSurface) ?? true
        return ZStack {
            ForEach(drag.slots(in: model)) { slot in
                page(in: slot).modifier(VersoDraggedPage(drag: drag, side: slot.side)).transition(.identity)
            }
        }
        .modifier(VersoDraggedPage(drag: drag, side: nil))
        .background { VersoAnchor { zoom.pageView = $0 } }
        .onGeometryChange(for: CGSize.self, of: \.size) { drag.window = $0 }
        .gesture(pinch).ignoresSafeArea(.container)
        .opacity(makesRoomForField ? 0 : 1)
        .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: isEditing)
        .environment(\.orbitPageIsCovered, !isInFront || isEditing)
        .onChange(of: drag.beside.map(\.id)) { model.tabPictures.prefetch(drag.beside.compactMap { $0.tab?.id }) }
    }

    private func page(in slot: VersoPillDrag.Slot) -> some View {
        OrbitMobileStagePage(
            model: model, tab: slot.tab, isShown: slot.side == 0, isLeaving: slot.id == drag.leftID,
            isArriving: slot.side == 0 && drag.leftID != nil, topInset: safeArea.top + topBarInset, safeArea: safeArea,
            bottomInset: pageBottomInset, yieldsBottomToKeyboard: model.presentation.isKeyboardShown && !isEditing)
    }

    private var pinch: OrbitMobilePagePinch {
        OrbitMobilePagePinch(
            page: model.selectedPage, canOpen: { isInFront && !model.selectedSpaceIsLocked },
            follow: { drag.pinch(to: $0, in: model) },
            end: { speed in
                let velocity = CGSize(width: 0, height: speed * drag.window.height * VersoPagePlacement.shrinkHeights)
                if let frame = drag.end(velocity: velocity, in: model) { zoom.open(from: frame) }
            }, cancel: { drag.cancel() })
    }

    // MARK: - Actions - Bar

    private var bar: some View {
        let page = model.selectedPage
        return VersoBar(
            model: model, scroll: scroll, drag: drag, isOnTop: barIsOnTop, isEditing: isEditing,
            roomBelow: safeArea.bottom, privateBrowsing: privateBrowsing
        )
        .padding(.horizontal, barIsOnTop ? 8 : 18).padding(.vertical, barIsOnTop ? 10 : 0)
        // A phone with a Home button has no room of its own under the bar.
        .padding(.bottom, !barIsOnTop && safeArea.bottom == 0 ? 8 : 0)
        .background {
            if barIsOnTop, page != nil {
                Rectangle().fill(.bar).ignoresSafeArea()
            } else if colorScheme == .dark, page != nil, page?.live.failure == nil {
                // Softens a bright page before it crosses the edge of the dark glass.
                LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                    .padding(.top, -48).ignoresSafeArea().allowsHitTesting(false)
                    .opacity(drag.phase == .lifted || isEditing ? 0 : 1)
            }
        }
        .frame(maxHeight: .infinity, alignment: barIsOnTop ? .top : .bottom)
        .ignoresSafeArea(.keyboard)
    }
}

/// Moves a page with the drag without making it again. Without a side it moves them all, which step back a little while
/// they slide past each other.
private struct VersoDraggedPage: ViewModifier {
    let drag: VersoPillDrag
    let side: CGFloat?

    func body(content: Content) -> some View {
        if let side {
            content
                .clipShape(.rect(cornerRadius: drag.phase == .resting ? 0 : OrbitMobileTokens.pageCornerRadius))
                .modifier(
                    VersoPagePlacement(
                        position: side + drag.travel, lift: drag.lift, drawn: side == 0 ? drag.drawn : nil
                    ).ignoredByLayout())
        } else {
            let lift = drag.phase == .sliding ? drag.window.height * 0.067 : 0
            content.animation(OhmMotion.tabs) {
                $0.modifier(VersoPagePlacement(position: 0, lift: lift).ignoredByLayout())
            }
        }
    }
}
