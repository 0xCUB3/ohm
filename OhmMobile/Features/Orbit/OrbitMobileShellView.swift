import SwiftUI
import UIKit

/// Top-level Orbit Browser mobile shell switching cleanly between `OrbitIPadShellView`
/// (`.regular` width) and `OrbitIPhoneShellView` (`.compact` width) while preserving
/// all Core lifecycle, content blocking, downloads, Settings, private browsing,
/// onboarding handoff, and hardware keyboard command integration.
struct OrbitMobileShellView: View {
    let model: MobileBrowserRootModel
    let dataDeleter: any BrowserSpaceDataDeleting
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let holdsStartup: Bool
    let togglePrivateBrowsing: () -> Void
    let closePrivateBrowsing: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileOpenInPrivateBrowsing) private var openInPrivateBrowsing

    @State private var storedSidebarWidth: Double = Double(OrbitMobileTokens.ipadSidebarWidth)
    @State private var availableRootSize = CGSize.zero
    @State private var ipadLayoutMode: OrbitMobileTokens.IPadLayoutMode
    @State private var hasSyncedInitialIPadLayout = false

    init(
        model: MobileBrowserRootModel,
        dataDeleter: any BrowserSpaceDataDeleting,
        transientBrowsing: BrowserTransientBrowsingCoordinator,
        holdsStartup: Bool,
        togglePrivateBrowsing: @escaping () -> Void,
        closePrivateBrowsing: @escaping () -> Void
    ) {
        self.model = model
        self.dataDeleter = dataDeleter
        self.transientBrowsing = transientBrowsing
        self.holdsStartup = holdsStartup
        self.togglePrivateBrowsing = togglePrivateBrowsing
        self.closePrivateBrowsing = closePrivateBrowsing
        _ipadLayoutMode = State(
            initialValue: model.windowState?.sidebarIsPresented == true ? .sidebar : .topbar
        )
    }

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }

    private var isCompact: Bool {
        horizontalSizeClass != .regular
    }

    private var presentation: MobileBrowserPresentation {
        MobileBrowserPresentation.fitting(availableWidth: availableRootSize.width)
    }

    private var hasActiveOrRecentDownloads: Bool {
        !model.selectedUtilityDownloads.isEmpty
    }

    var body: some View {
        let commandContext = buildCommandContext()
        shellStack
            .animation(reduceMotion ? nil : OrbitMobileTokens.microSpring, value: model.presentation.isComposing)
            .animation(
                reduceMotion ? nil : OrbitMobileTokens.morphSpring, value: model.presentation.surface == .overview
            )
            .focusedSceneValue(\.mobileBrowserCommandContext, commandContext)
            .environment(\.mobileBrowserCommandContext, commandContext)
            .sheet(item: sheet) { sheetContent(for: $0) }
            .onAppear {
                guard !hasSyncedInitialIPadLayout else { return }
                hasSyncedInitialIPadLayout = true
                if ipadLayoutMode == .sidebar {
                    model.navigation.dockRegularSidebar()
                } else {
                    model.navigation.hideRegularSidebar()
                }
            }
            .modifier(
                MobileDownloadRiskConfirmationModifier(
                    confirmation: pages.downloadRiskConfirmation,
                    profileIDs: Set(browser.spaceModels.map(\.profileID)),
                    asks: true
                )
            )
            .modifier(
                MobileBrowserRootLifecycleModifier(
                    model: model,
                    presentation: presentation,
                    openNewTab: model.openNewTabAndSearch,
                    holdsStartup: holdsStartup,
                    storedSidebarWidth: $storedSidebarWidth
                )
            )
            .modifier(shellObservers)
    }

    private var shellStack: some View {
        ZStack {
            Group {
                if isCompact {
                    OrbitIPhoneShellView(
                        model: model,
                        transientBrowsing: transientBrowsing,
                        hasActiveDownloads: hasActiveOrRecentDownloads,
                        onTogglePrivateBrowsing: togglePrivateBrowsing
                    )
                } else {
                    OrbitIPadShellView(
                        model: model,
                        transientBrowsing: transientBrowsing,
                        hasActiveDownloads: hasActiveOrRecentDownloads,
                        layoutMode: ipadLayoutMode,
                        onToggleLayout: toggleIPadLayout,
                        onTogglePrivateBrowsing: togglePrivateBrowsing
                    )
                }
            }
            .accessibilityHidden(model.presentation.isComposing)
            .allowsHitTesting(!model.presentation.isComposing)

            if !model.selectedSpaceIsLocked, !model.presentation.isComposing,
                let picker = pages.activePage?.elementPicker, picker.isActive
            {
                BrowserElementPickerBar(picker: picker)
                    .id(ObjectIdentifier(picker))
                    .padding(.bottom, isCompact ? 64 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .zIndex(20)
            }

            if model.presentation.isComposing {
                OrbitMobileAddressView(
                    model: model,
                    isCompact: isCompact && verticalSizeClass != .compact,
                    floatsOverPage: !isCompact && ipadLayoutMode == .sidebar,
                    toggleLayout: isCompact ? nil : { toggleIPadLayout() },
                    togglePrivateBrowsing: togglePrivateBrowsing,
                    promoteToSplit: promoteAskToSplit
                )
                .zIndex(30)
                .transition(.opacity)
            }

            Group {
                if !model.selectedSpaceIsLocked, let notice = pages.notices.shown {
                    OrbitMobileNoticeToastView(notice: notice)
                        .padding(.horizontal, 16)
                        .padding(
                            .top,
                            isCompact ? 10 : (ipadLayoutMode == .topbar ? OrbitMobileTokens.ipadTopbarHeight + 8 : 12)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(notice.action != nil)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .zIndex(40)
                }
            }
            .animation(reduceMotion ? nil : OrbitMobileTokens.microSpring, value: pages.notices.shown)
        }
    }

    private var shellObservers: some ViewModifier {
        OrbitMobileShellObservers(
            model: model,
            browser: browser,
            pages: pages,
            transientBrowsing: transientBrowsing,
            availableRootSize: $availableRootSize
        )
    }

    // MARK: - Actions - Sheets

    /// The one sheet up. SwiftUI clears it when the person drags it away,
    /// which ends that sheet and never one that replaced it.
    private var sheet: Binding<BrowserPresentation.Sheet?> {
        let shown = model.presentation.sheet
        return Binding(
            get: { model.presentation.sheet },
            set: { if $0 == nil, let shown { model.send(.dismissed(shown)) } }
        )
    }

    @ViewBuilder
    private func sheetContent(for sheet: BrowserPresentation.Sheet) -> some View {
        let dismiss = { model.send(.dismissed(sheet)) }
        switch sheet {
        case .settings(let section):
            OrbitSettingsView(
                browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter, initialSection: section,
                onDismiss: dismiss
            )
            .presentationSizing(.page)
        case .agents:
            OrbitMobileAgentsSheet(model: model)
                .presentationDetents([.medium, .large])
        case .threads:
            OrbitMobileAskChatSheet(model: model)
        case .downloads:
            if let space = browser.shownSpace {
                MobileDownloadsView(
                    browser: browser, pages: pages, assignment: BrowserSpaceRuntimeAssignment(space: space),
                    spaceAccess: spaceAccess)
            }
        case .history:
            OrbitMobileLibrarySheet(title: "History", prompt: "Search History", dismiss: dismiss) {
                OrbitMobileHistoryList(model: model, query: $0)
            }
        case .archive:
            OrbitMobileLibrarySheet(title: "Archive", prompt: "Search Archive", dismiss: dismiss) {
                OrbitMobileArchiveList(model: model, query: $0)
            }
        }
    }

    // MARK: - Actions

    private func toggleIPadLayout() {
        let next = ipadLayoutMode.toggled
        withAnimation(reduceMotion ? nil : OrbitMobileTokens.morphSpring) {
            ipadLayoutMode = next
        }
        if next == .sidebar {
            model.navigation.dockRegularSidebar()
        } else {
            model.navigation.hideRegularSidebar()
        }
        model.windowState?.captureSidebar(isPresented: next == .sidebar)
    }

    private func promoteAskToSplit() {
        guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
        guard let space = browser.shownSpace else {
            model.openAskTab()
            return
        }
        let previousTabID = browser.shownTab?.id
        model.send(.close)
        guard let askTabID = browser.openAsk() else { return }
        if let previousTabID, previousTabID != askTabID {
            let assignment = BrowserSpaceRuntimeAssignment(space: space)
            if browser.canSplitTabWithSelectedTab(previousTabID, matching: assignment) {
                _ = browser.splitTabWithSelectedTab(previousTabID, matching: assignment)
                model.prepareSplitCardPages()
                return
            }
        }
        pages.select()
    }

    private func buildCommandContext() -> MobileBrowserCommandContext {
        model.commandContext(
            transientBrowsing: transientBrowsing,
            layoutDirection: layoutDirection,
            usesPageToolbars: false,
            togglePrivateBrowsing: togglePrivateBrowsing,
            openInPrivateBrowsing: { url in openInPrivateBrowsing?(url) },
            openNewTab: model.openNewTabAndSearch,
            openLocation: model.editAddress,
            prepareForSelectionSynchronization: {},
            toggleSidebar: {
                if !isCompact { toggleIPadLayout() }
            },
            presentHistory: { model.send(.present(.history)) },
            presentArchive: { model.send(.present(.archive)) },
            presentDownloads: model.presentDownloads
        )
    }
}

private struct OrbitMobileShellObservers: ViewModifier {
    let model: MobileBrowserRootModel
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    @Binding var availableRootSize: CGSize

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.scenePhase) private var scenePhase

    /// What the store holds for the chat on screen that this window has to
    /// take back or let go of.
    private var chatState: [String?] {
        guard let id = model.presentation.threadID else { return [] }
        return [id.uuidString, model.shownChat == nil ? nil : "", ohm?.intelligence?.ask.draft(for: id)]
    }

    func body(content: Content) -> some View {
        content
            .onChange(
                of: model.hasPreparedBrowser
                    && (browser.shownTab?.surface.showsPage == true || model.presentation.isComposing),
                initial: true
            ) { _, wantsRules in
                guard wantsRules else { return }
                Task { await model.prepareContentBlockingIfNeeded() }
            }
            .onAppear { model.ohm = ohm }
            .onChange(of: model.selectionSnapshot, initial: true) { model.followSelection() }
            .onChange(of: model.lockedSpaceIDs, initial: true) { _, locked in
                model.tabPictures.forget(spaces: locked)
                model.followSelection()
            }
            .onChange(of: model.selectedSpaceIsLocked) { _, isLocked in
                if isLocked, let notice = pages.notices.shown { pages.notices.dismiss(notice) }
            }
            .onChange(of: model.selectedPage?.find.isPresented == true) { _, isPresented in
                model.send(.findChanged(isPresented: isPresented))
            }
            .onChange(of: chatState) { model.reconcileChat() }
            .onChange(of: scenePhase) { _, phase in if phase == .background { model.send(.sceneChanged) } }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                model.send(.keyboardChanged(isShown: true))
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                model.send(.keyboardChanged(isShown: false))
            }
            .onChange(of: transientBrowsing.orphanedPeeks(in: browser), initial: true) {
                transientBrowsing.reconcilePeeks(in: browser)
            }
            .onChange(of: transientBrowsing.peekRequests, initial: true) {
                pages.retainPeekPages(for: transientBrowsing.peekRequests)
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                availableRootSize = size
                guard size.width > 0 else { return }
                model.send(.sceneChanged)
                model.presentationChanged(to: MobileBrowserPresentation.fitting(availableWidth: size.width))
            }
    }
}

private struct OrbitMobileNoticeToastView: View {
    let notice: BrowserNotice

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.systemImage)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text(verbatim: notice.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .accessibilityLabel(notice.accessibilityLabel ?? notice.message)
            if let action = notice.action {
                Button(action.title, action: action.perform)
                    .font(.system(size: 12.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: notice.action == nil ? .combine : .contain)
    }
}
