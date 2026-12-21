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
    let suspendsCompactPagePresentation: Bool
    let holdsStartup: Bool
    let togglePrivateBrowsing: () -> Void
    let closePrivateBrowsing: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileOpenInPrivateBrowsing) private var openInPrivateBrowsing

    @State private var paletteRequest: OrbitCommandPaletteRequest?
    @State private var paletteSession = OrbitMobilePaletteSession()
    @State private var isAgentsSheetPresented = false
    @State private var downloadsAssignment: BrowserSpaceRuntimeAssignment?
    @State private var historyAssignment: BrowserSpaceRuntimeAssignment?
    @State private var archiveAssignment: BrowserSpaceRuntimeAssignment?
    @State private var isAddressEditing = false
    @State private var storedSidebarWidth: Double = Double(OrbitMobileTokens.ipadSidebarWidth)
    @State private var availableRootSize = CGSize.zero
    @State private var ipadLayoutMode: OrbitMobileTokens.IPadLayoutMode
    @State private var hasSyncedInitialIPadLayout = false

    init(
        model: MobileBrowserRootModel,
        dataDeleter: any BrowserSpaceDataDeleting,
        transientBrowsing: BrowserTransientBrowsingCoordinator,
        suspendsCompactPagePresentation: Bool,
        holdsStartup: Bool,
        togglePrivateBrowsing: @escaping () -> Void,
        closePrivateBrowsing: @escaping () -> Void
    ) {
        self.model = model
        self.dataDeleter = dataDeleter
        self.transientBrowsing = transientBrowsing
        self.suspendsCompactPagePresentation = suspendsCompactPagePresentation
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
            .animation(reduceMotion ? nil : OrbitMobileTokens.microSpring, value: paletteRequest != nil)
            .focusedSceneValue(\.mobileBrowserCommandContext, commandContext)
            .environment(\.mobileBrowserCommandContext, commandContext)
            .sheet(isPresented: settingsSheetBinding) {
                OrbitSettingsView(
                    browser: browser,
                    spaceAccess: spaceAccess,
                    dataDeleter: dataDeleter,
                    initialSection: model.settings.initialSection,
                    onDismiss: { model.showsSettings = false }
                )
                .presentationSizing(.page)
            }
            .sheet(isPresented: $isAgentsSheetPresented) {
                OrbitMobileAgentsSheet(
                    model: model,
                    onOpenAsk: {
                        isAgentsSheetPresented = false
                        model.openAskTab()
                    },
                    onDismiss: { isAgentsSheetPresented = false }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .onAppear {
                guard !hasSyncedInitialIPadLayout else { return }
                hasSyncedInitialIPadLayout = true
                if ipadLayoutMode == .sidebar {
                    model.navigation.dockRegularSidebar()
                } else {
                    model.navigation.hideRegularSidebar()
                }
            }
            .sheet(item: $downloadsAssignment) { assignment in
                MobileDownloadsView(
                    browser: browser,
                    pages: pages,
                    assignment: assignment,
                    spaceAccess: spaceAccess
                )
            }
            .sheet(item: $historyAssignment) { assignment in
                OrbitMobileHistorySheet(
                    model: model,
                    assignment: assignment
                )
            }
            .sheet(item: $archiveAssignment) { assignment in
                OrbitMobileArchiveSheet(
                    model: model,
                    assignment: assignment
                )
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
                    openNewTab: model.openNewTab,
                    holdsStartup: holdsStartup,
                    isAddressEditing: $isAddressEditing,
                    storedSidebarWidth: $storedSidebarWidth
                )
            )
            .modifier(shellObservers)
    }

    private var shellStack: some View {
        ZStack {
            if isCompact {
                OrbitIPhoneShellView(
                    model: model,
                    transientBrowsing: transientBrowsing,
                    hasActiveDownloads: hasActiveOrRecentDownloads,
                    isPalettePresented: paletteRequest != nil,
                    onOpenPalette: { openPalette($0) },
                    onOpenSettings: { model.openSettings() },
                    onOpenDevicesSettings: { model.openSettings(section: .devices) },
                    onOpenDownloads: { presentDownloads() },
                    onPresentAgents: { presentAgents() },
                    onTogglePrivateBrowsing: { togglePrivateBrowsing() },
                    onToggleAdBlockerForTab: { tab, blockingSwitch in
                        Task { await model.toggleAdBlocker(blockingSwitch, for: tab.id) }
                    }
                )
                .accessibilityHidden(paletteRequest != nil)
                .allowsHitTesting(paletteRequest == nil)
            } else {
                OrbitIPadShellView(
                    model: model,
                    transientBrowsing: transientBrowsing,
                    hasActiveDownloads: hasActiveOrRecentDownloads,
                    isPalettePresented: paletteRequest != nil,
                    layoutMode: ipadLayoutMode,
                    onToggleLayout: { toggleIPadLayout() },
                    onOpenPalette: { openPalette($0) },
                    onOpenSettings: { model.openSettings() },
                    onOpenDevicesSettings: { model.openSettings(section: .devices) },
                    onOpenDownloads: { presentDownloads() },
                    onPresentAgents: { presentAgents() },
                    onTogglePrivateBrowsing: { togglePrivateBrowsing() },
                    onToggleAdBlockerForTab: { tab, blockingSwitch in
                        Task { await model.toggleAdBlocker(blockingSwitch, for: tab.id) }
                    }
                )
            }

            if let request = paletteRequest {
                commandPaletteView(for: request)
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

    private func commandPaletteView(for request: OrbitCommandPaletteRequest) -> some View {
        OrbitMobileCommandPalette(
            request: request,
            model: model,
            session: paletteSession,
            isCompact: isCompact,
            ipadLayoutMode: ipadLayoutMode,
            supportsSplit: !isCompact,
            pageContext: model.askPageContext,
            onDismiss: { dismissPalette() },
            onOpenSettings: { openSettingsFromPalette(.general) },
            onOpenDevicesSettings: { openSettingsFromPalette(.devices) },
            onToggleLayout: isCompact ? nil : { toggleIPadLayout() },
            onTogglePrivateBrowsing: { togglePrivateBrowsing() },
            onToggleAdBlocker: { blockingSwitch in
                await model.toggleAdBlocker(blockingSwitch)
            },
            onDidNavigate: { model.activateSelectedTab() },
            onPromoteAskToTab: { model.openAskTab() },
            onPromoteAskToSplit: { promoteAskToSplit() }
        )
    }

    private var shellObservers: some ViewModifier {
        OrbitMobileShellObservers(
            model: model,
            browser: browser,
            pages: pages,
            transientBrowsing: transientBrowsing,
            suspendsCompactPagePresentation: suspendsCompactPagePresentation,
            paletteRequest: $paletteRequest,
            paletteSession: paletteSession,
            isAgentsSheetPresented: $isAgentsSheetPresented,
            downloadsAssignment: $downloadsAssignment,
            historyAssignment: $historyAssignment,
            archiveAssignment: $archiveAssignment,
            availableRootSize: $availableRootSize
        )
    }

    // MARK: - Actions

    private var settingsSheetBinding: Binding<Bool> {
        Binding(
            get: { model.showsSettings },
            set: { model.showsSettings = $0 }
        )
    }

    private func dismissPalette() {
        paletteRequest = nil
        paletteSession.reset()
    }

    private func openSettingsFromPalette(_ section: OrbitSettingsView.SectionID) {
        dismissPalette()
        model.openSettings(section: section)
    }

    private func presentAgents() {
        guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
        isAgentsSheetPresented = true
    }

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

    private func presentDownloads() {
        guard let space = browser.shownSpace, !model.selectedSpaceIsLocked else { return }
        _ = pages.downloadCenter.acknowledgeItems(for: space.profileID)
        downloadsAssignment = BrowserSpaceRuntimeAssignment(space: space)
    }

    private func presentHistory() {
        guard let space = browser.shownSpace, !model.selectedSpaceIsLocked else { return }
        dismissPalette()
        historyAssignment = BrowserSpaceRuntimeAssignment(space: space)
    }

    private func presentArchive() {
        guard let space = browser.shownSpace, !model.selectedSpaceIsLocked else { return }
        dismissPalette()
        archiveAssignment = BrowserSpaceRuntimeAssignment(space: space)
    }

    private func openNewTabAndEdit() {
        guard !model.selectedSpaceIsLocked else { return }
        let before = browser.shownTab?.id
        model.openNewTab()
        guard !model.selectedSpaceIsLocked,
            let tab = browser.shownTab,
            OrbitMobileTokens.isStartSurface(tab) || tab.id != before
        else { return }
        paletteSession.focusRevision &+= 1
        openPalette(.editLocation(""))
    }

    private func openPalette(_ request: OrbitCommandPaletteRequest) {
        guard !model.selectedSpaceIsLocked else { return }
        if case .ask = request, browser.isPrivateBrowsing { return }
        paletteRequest = request
    }

    private func promoteAskToSplit() {
        guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
        guard let space = browser.shownSpace else {
            model.openAskTab()
            return
        }
        let previousTabID = browser.shownTab?.id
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
            openNewTab: openNewTabAndEdit,
            openLocation: {
                guard !model.selectedSpaceIsLocked else { return }
                let address = pages.activePage?.live.displayURL?.absoluteString ?? browser.shownTab?.url ?? ""
                openPalette(.editLocation(address))
            },
            prepareForSelectionSynchronization: {},
            toggleSidebar: {
                if !isCompact { toggleIPadLayout() }
            },
            presentHistory: presentHistory,
            presentArchive: presentArchive,
            presentDownloads: presentDownloads
        )
    }
}

private struct OrbitMobileShellObservers: ViewModifier {
    let model: MobileBrowserRootModel
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let suspendsCompactPagePresentation: Bool
    @Binding var paletteRequest: OrbitCommandPaletteRequest?
    let paletteSession: OrbitMobilePaletteSession
    @Binding var isAgentsSheetPresented: Bool
    @Binding var downloadsAssignment: BrowserSpaceRuntimeAssignment?
    @Binding var historyAssignment: BrowserSpaceRuntimeAssignment?
    @Binding var archiveAssignment: BrowserSpaceRuntimeAssignment?
    @Binding var availableRootSize: CGSize

    func body(content: Content) -> some View {
        content
            .onChange(
                of: model.hasPreparedBrowser
                    && (browser.shownTab?.surface.showsPage == true || paletteRequest != nil),
                initial: true
            ) { _, wantsRules in
                guard wantsRules else { return }
                Task { await model.prepareContentBlockingIfNeeded() }
            }
            .onChange(of: model.selectionSnapshot, initial: true) { _, _ in
                model.settings.reconcile()
                model.routeSelectedSettingsAction()
            }
            .onChange(of: suspendsCompactPagePresentation) { _, isSuspended in
                if isSuspended { model.settings.dismissSheet() }
            }
            .onChange(of: model.lockedSpaceIDs) {
                model.settings.reconcile()
            }
            .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, isLocked in
                if isLocked {
                    if let notice = pages.notices.shown {
                        pages.notices.dismiss(notice)
                    }
                    paletteSession.clearSensitiveContent()
                    paletteRequest = nil
                    isAgentsSheetPresented = false
                    downloadsAssignment = nil
                    historyAssignment = nil
                    archiveAssignment = nil
                }
            }
            .onChange(of: browser.isPrivateBrowsing) { _, isPrivate in
                if isPrivate {
                    isAgentsSheetPresented = false
                }
            }
            .onChange(of: paletteRequest == nil) { _, isNil in
                if isNil {
                    paletteSession.reset()
                }
            }
            .onChange(of: model.ask.isPresented) { _, isPresented in
                guard isPresented else { return }
                let attachesPage = model.ask.attachesPage
                model.ask.isPresented = false
                guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
                paletteRequest = .ask(attachingPage: attachesPage)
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

private struct OrbitMobileHistorySheet: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let assignment: BrowserSpaceRuntimeAssignment

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var browser: BrowserStore { model.browser }
    private var space: SpaceModel? {
        browser.selectedUnlockedSpace(matching: assignment, accessController: model.spaceAccess)
    }

    private var filteredEntries: [HistoryEntryState] {
        guard let space else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return space.groupHistory.filter { entry in
            guard URL(string: entry.url)?.webScheme != nil else { return false }
            guard !query.isEmpty else { return true }
            return entry.title.lowercased().contains(query) || entry.url.lowercased().contains(query)
        }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if filteredEntries.isEmpty {
                    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView("No History", systemImage: "clock")
                    } else {
                        ContentUnavailableView.search(text: searchText)
                    }
                } else {
                    List(filteredEntries) { entry in
                        historyRow(entry)
                    }
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: Text("Search History"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onChange(of: space == nil) { _, gone in
            if gone { dismiss() }
        }
    }

    // MARK: - Actions - Rows

    private func historyRow(_ entry: HistoryEntryState) -> some View {
        let host = OrbitMobileTokens.displayHost(for: URL(string: entry.url))
        let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? (host ?? entry.url) : trimmedTitle

        return Button {
            guard let space, let url = URL(string: entry.url), url.webScheme != nil else { return }
            if browser.openAddress(url, in: space.id, placesAsNewTab: true) {
                model.activateSelectedTab()
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let host {
                        Text(verbatim: host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(entry.lastVisitedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct OrbitMobileArchiveSheet: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let assignment: BrowserSpaceRuntimeAssignment

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var browser: BrowserStore { model.browser }
    private var space: SpaceModel? {
        browser.selectedUnlockedSpace(matching: assignment, accessController: model.spaceAccess)
    }

    private var filteredEntries: [ArchivedTabState] {
        guard let space else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return space.archive.entries
            .sorted { $0.archivedAt > $1.archivedAt }
            .filter { entry in
                guard !query.isEmpty else { return true }
                return entry.tab.title.lowercased().contains(query)
                    || (entry.tab.url?.lowercased().contains(query) == true)
            }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if filteredEntries.isEmpty {
                    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView("No Archived Tabs", systemImage: "archivebox")
                    } else {
                        ContentUnavailableView.search(text: searchText)
                    }
                } else {
                    List(filteredEntries, id: \.tab.id) { entry in
                        archiveRow(entry)
                    }
                }
            }
            .navigationTitle("Archive")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: Text("Search Archive"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onChange(of: space == nil) { _, gone in
            if gone { dismiss() }
        }
    }

    // MARK: - Actions - Rows

    private func archiveRow(_ entry: ArchivedTabState) -> some View {
        let host = entry.tab.url.flatMap { OrbitMobileTokens.displayHost(for: URL(string: $0)) }
        let trimmedTitle = entry.tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? (host ?? String(localized: "Archived Tab")) : trimmedTitle

        return Button {
            guard space != nil else { return }
            if browser.restoreArchivedTab(entry.tab.id, matching: assignment) {
                model.activateSelectedTab()
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.reason.symbol)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let host {
                        Text(verbatim: host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(entry.reason.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(entry.archivedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
