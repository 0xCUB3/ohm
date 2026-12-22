import SwiftUI

/// Shared per-site Ad Blocker pause/resume action used consistently across
/// tab context menus, the Command Palette, and the WebKit page context menu.
@MainActor
struct OrbitAdBlockAction {
    let siteSwitch: SiteContentBlockingSwitch

    init?(core: OhmKernel, spaceID: UUID?, url: URL?) {
        guard let siteSwitch = SiteContentBlockingSwitch(core: core, spaceID: spaceID, url: url) else {
            return nil
        }
        self.siteSwitch = siteSwitch
    }

    var isBlocking: Bool { siteSwitch.blocks }
    var host: String { siteSwitch.origin.host }

    var title: String { siteSwitch.menuTitle }

    var systemImage: String { siteSwitch.menuSystemImage }

    /// Toggles per-site content blocking in `core`, reconciles blocking across
    /// active pages, and reloads the affected page.
    @discardableResult
    func perform(
        core: OhmKernel, pages: BrowserPagePool, targetPage: BrowserPage?,
        stillCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> Bool {
        if let targetPage {
            guard
                SiteContentBlockingSwitch(core: core, spaceID: siteSwitch.spaceID, url: targetPage.live.documentURL)
                    == siteSwitch
            else { return false }
        }
        guard (try? core.send(siteSwitch.intent)) != nil else { return false }
        let url = targetPage?.live.documentURL
        Task { @MainActor in
            await pages.reconcileContentBlocking()
            guard stillCurrent(), let target = targetPage, let url, target.live.documentURL == url,
                target.spaceID == siteSwitch.spaceID,
                SiteContentBlockingSwitch(core: core, spaceID: target.spaceID, url: url)?.blocks == !isBlocking
            else { return }
            target.performReload(.standard)
        }
        return true
    }
}

/// The page a popover opened for. Nothing in it owns a second copy of the site's blocking preference.
private struct BrowserShieldTarget: Hashable {
    let pageID: UUID
    let spaceID: UUID
    let url: URL
}

struct BrowserBlockingButton: View {
    // MARK: - Variables

    let model: BrowserRootModel
    @State private var isPresented = false

    private var target: BrowserShieldTarget? {
        guard !model.selectedSpaceIsLocked, let space = model.browser.shownSpace,
            model.browser.shownTab?.surface.showsPage == true, let assignment = model.browser.shownTabAssignment,
            let page = model.pages.activePage(matching: assignment),
            let url = page.live.documentURL, url.webScheme != nil, SiteOrigin(url: url) != nil
        else { return nil }
        return BrowserShieldTarget(pageID: page.corePage.id, spaceID: space.id, url: url)
    }

    var body: some View {
        if let target, let page = model.pages.activePage {
            let core = model.browser.core
            // Observe changes made in Settings and other windows.
            let _ = (core.state.blockingSites, core.state.filterLists)
            let blocks =
                core.state.filterLists.level.blocksContent
                && page.pageEngine.registration.supports(.contentBlocking)
                && OrbitAdBlockAction(core: core, spaceID: target.spaceID, url: target.url)?.isBlocking == true
            Button("Ad Blocker", systemImage: blocks ? "shield.lefthalf.filled" : "shield.slash") {
                isPresented.toggle()
            }
            .labelStyle(.iconOnly)
            .help("Ad Blocker")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                BrowserBlockingPopover(model: model, page: page, target: target) { isPresented = false }
            }
            .onChange(of: target) { isPresented = false }
        }
    }
}

/// What the Ad Blocker did on the page, and what it does on the site.
private struct BrowserBlockingPopover: View {
    // MARK: - Static Variables

    private static let shownSites = 5

    // MARK: - Variables

    let model: BrowserRootModel
    let page: BrowserPage
    let target: BrowserShieldTarget
    let close: () -> Void
    @Environment(\.browserMacWindows) private var windows
    @State private var showsSites = false
    @State private var failed = false

    private var core: OhmKernel { model.browser.core }
    private var action: OrbitAdBlockAction? {
        guard page.pageEngine.registration.supports(.contentBlocking) else { return nil }
        _ = core.state.blockingSites
        guard core.state.filterLists.level.blocksContent else { return nil }
        return OrbitAdBlockAction(core: core, spaceID: target.spaceID, url: target.url)
    }

    var body: some View {
        let action = action
        let blocks = action?.isBlocking == true
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: target.url.host() ?? "")
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)

            if blocks { statistics }

            if let action {
                Toggle(
                    "Block ads and trackers on this site", isOn: Binding(get: { blocks }, set: { _ in toggle(action) })
                )
                .toggleStyle(.checkbox)
            } else {
                Text("Blocking is off or unavailable on this page")
                    .foregroundStyle(.secondary)
            }
            if page.corePage.unusualEngine == nil {
                // A page that looks broken here may be one its engine draws wrong.
                ForEach(page.corePage.engineRows.filter { $0.isOn == nil }) { row in
                    Button(row.title) {
                        close()
                        page.choose(row.choice)
                    }
                }
            }
            if failed { Text("Couldn’t update blocking on this page").foregroundStyle(.red) }

            HStack {
                if blocks, !model.browser.isPrivateBrowsing, page.cosmeticFilters != nil {
                    Button("Hide Element…", action: pick)
                }
                Spacer()
                Button("Settings…") {
                    guard let space = model.browser.shownSpace else { return }
                    close()
                    windows?.openSettings(
                        .adBlocking, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
                }
            }
            let hidden = BrowserBlockedElements(core: core, pageURL: target.url)
            if blocks, !model.browser.isPrivateBrowsing, hidden.exist {
                Button("Show Hidden Elements") { show(hidden) }
            }
        }
        .font(.system(size: 13))
        .padding(16)
        .frame(width: 320)
    }

    private var statistics: some View {
        let blocked = page.blockedRequests
        let sites = blocked.sites
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Blocked on this page")
                Spacer()
                Text(blocked.total, format: .number).monospacedDigit().contentTransition(.numericText())
            }
            if !sites.isEmpty {
                DisclosureGroup(isExpanded: $showsSites) {
                    VStack(spacing: 4) {
                        ForEach(sites.prefix(Self.shownSites)) { site in
                            HStack {
                                Text(verbatim: site.host).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(site.count, format: .number).monospacedDigit()
                            }
                        }
                        if sites.count > Self.shownSites {
                            Text("and \(sites.count - Self.shownSites) more")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                } label: {
                    Text("\(sites.count) sites")
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("Last 30 days")
                Spacer()
                Text(BrowserBlockingHistory.shared.total, format: .number).monospacedDigit()
            }
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Actions - Blocking

    private func toggle(_ action: OrbitAdBlockAction) {
        guard isCurrent, self.action?.siteSwitch == action.siteSwitch else { return }
        page.elementPicker.cancel()
        failed = !action.perform(
            core: core, pages: model.pages, targetPage: page, stillCurrent: { isCurrent })
    }

    private func pick() {
        close()
        Task {
            guard isCurrent, action?.isBlocking == true else { return }
            let started = await page.pickElementToBlock()
            if !isCurrent || action?.isBlocking != true {
                page.elementPicker.cancel()
            } else if !started {
                model.chrome.showNotice(
                    BrowserNotice(
                        message: String(localized: "Couldn’t update blocking on this page"),
                        systemImage: "shield.slash"))
            }
        }
    }

    private func show(_ hidden: BrowserBlockedElements) {
        Task {
            guard isCurrent, hidden.exist else { return }
            page.elementPicker.cancel()
            let shown = await hidden.show(
                refresh: { await model.pages.reloadContentBlocking() },
                reload: { if isCurrent { page.performReload(.standard) } })
            if isCurrent { failed = !shown }
        }
    }

    /// Whether the window still shows the page this popover opened for.
    private var isCurrent: Bool {
        !model.selectedSpaceIsLocked && model.browser.shownSpace?.id == target.spaceID
            && model.pages.activePage === page && page.live.documentURL == target.url
    }
}

struct BrowserElementPickerBar: View {
    let picker: BrowserElementPicker

    var body: some View {
        HStack(spacing: 10) {
            if picker.selector != nil {
                Button("Select Parent", systemImage: "plus.magnifyingglass", action: picker.widen)
                    .labelStyle(.iconOnly).disabled(!picker.canWiden)
                Button("Select Child", systemImage: "minus.magnifyingglass", action: picker.narrow)
                    .labelStyle(.iconOnly).disabled(!picker.canNarrow)
                Divider().frame(height: 16)
                Button("Zap", action: picker.zap).help("Hide until the page reloads")
                Button("Block", action: picker.block).help("Always hide on this site")
            } else {
                Text("Select an element to hide")
            }
            Button("Cancel", action: picker.cancel)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(.bottom, 16)
        .onDisappear { if picker.isActive { picker.cancel() } }
    }
}
