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

/// A menu is scoped to its page. Nothing in the toolbar owns a second copy
/// of the site's blocking preference.
private struct BrowserShieldTarget: Hashable {
    let pageID: UUID
    let spaceID: UUID
    let url: URL
}

struct BrowserBlockingMenu: View {
    let model: BrowserRootModel
    @Environment(\.browserMacWindows) private var windows
    @State private var failed = false

    private var target: BrowserShieldTarget? {
        guard !model.selectedSpaceIsLocked, let space = model.browser.shownSpace,
            model.browser.shownTab?.surface.showsPage == true, let assignment = model.browser.shownTabAssignment,
            let page = model.pages.activePage(matching: assignment),
            let url = page.live.documentURL, url.webScheme != nil, SiteOrigin(url: url) != nil
        else { return nil }
        return BrowserShieldTarget(pageID: page.corePage.id, spaceID: space.id, url: url)
    }

    private func action(for target: BrowserShieldTarget) -> OrbitAdBlockAction? {
        guard model.pages.activePage?.pageEngine.registration.supports(.contentBlocking) == true else { return nil }
        let core = model.browser.core
        // Observe changes made in Settings and other windows.
        _ = core.state.blockingSites
        guard core.state.filterLists.level.blocksContent else { return nil }
        return OrbitAdBlockAction(core: core, spaceID: target.spaceID, url: target.url)
    }

    var body: some View {
        if let current = target, let page = model.pages.activePage {
            let action = action(for: current)
            let hidden = BrowserBlockedElements(core: model.browser.core, pageURL: current.url)
            Menu {
                if let action {
                    Button(action.title, systemImage: action.systemImage) {
                        guard target == current, self.action(for: current)?.siteSwitch == action.siteSwitch else {
                            return
                        }
                        page.elementPicker.cancel()
                        failed = !action.perform(
                            core: model.browser.core, pages: model.pages, targetPage: page,
                            stillCurrent: { target == current })
                    }
                    if action.isBlocking && !model.browser.isPrivateBrowsing && page.cosmeticFilters != nil {
                        if page.elementPicker.isActive {
                            Button("Cancel Selection", systemImage: "xmark", action: page.elementPicker.cancel)
                        } else {
                            Button("Zap or Block Element…", systemImage: "scope") {
                                Task {
                                    guard target == current, !model.browser.isPrivateBrowsing,
                                        self.action(for: current)?.isBlocking == true
                                    else {
                                        return
                                    }
                                    let started = await page.pickElementToBlock()
                                    guard target == current, !model.browser.isPrivateBrowsing,
                                        self.action(for: current)?.isBlocking == true
                                    else {
                                        page.elementPicker.cancel()
                                        return
                                    }
                                    failed = !started
                                }
                            }
                        }
                    }
                    if !model.browser.isPrivateBrowsing && hidden.exist {
                        Button("Show Blocked Elements", systemImage: "eye") {
                            Task {
                                guard target == current, !model.browser.isPrivateBrowsing,
                                    self.action(for: current) != nil, hidden.exist
                                else { return }
                                page.elementPicker.cancel()
                                let shown = await hidden.show(
                                    refresh: { await model.pages.reloadContentBlocking() },
                                    reload: { if target == current { page.performReload(.standard) } })
                                if target == current { failed = !shown }
                            }
                        }
                    }
                } else {
                    Text("Blocking is off or unavailable on this page")
                }
                Divider()
                Button("Ad Blocker Settings…", systemImage: "gearshape") {
                    guard target == current, let space = model.browser.shownSpace else { return }
                    windows?.openSettings(
                        .adBlocking, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
                }
            } label: {
                Label("Ad Blocker", systemImage: action?.isBlocking == true ? "shield.lefthalf.filled" : "shield.slash")
                    .labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .help(action?.title ?? String(localized: "Ad Blocker Settings"))
            .id(current)
            .alert("Couldn’t update blocking on this page", isPresented: $failed) { Button("OK") {} }
        }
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
