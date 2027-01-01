import SwiftUI

/// Isolates extension toolbar queries from shell body passes so Space/tab switches skip re-querying within a profile.
struct OrbitIPadToolbarExtensionsObserver: View, Equatable {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel?
    let profileID: UUID?
    @Binding var pinnedIDs: [String]

    // MARK: - Equatable

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.browser === rhs.browser && lhs.profileID == rhs.profileID
    }

    // MARK: - Body

    var body: some View {
        let ids =
            space.flatMap { space in
                browser.core.engines.browserExtensions?.installed(in: space)
                    .compactMap { $0.enabled && $0.pinned ? $0.id : nil }
            } ?? []
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onChange(of: ids, initial: true) { _, next in
                if pinnedIDs != next { pinnedIDs = next }
            }
    }
}

/// Opens the sheet that arranges the toolbar.
struct OrbitIPadCustomizeToolbarButton: View {
    let model: MobileBrowserRootModel
    var body: some View {
        Button("Customize Toolbar…", systemImage: "slider.horizontal.3") {
            model.send(.present(.customizeToolbar))
        }.labelStyle(.titleAndIcon)
    }
}

/// Back or Forward, whose menu goes further.
struct OrbitIPadHistoryButton: View {
    let model: MobileBrowserRootModel
    let isForward: Bool
    private var title: LocalizedStringKey { isForward ? "Forward" : "Back" }
    private var symbol: String { isForward ? "chevron.right" : "chevron.left" }

    var body: some View {
        let page = model.selectedPage
        let isEnabled = (isForward ? page?.live.canGoForward : page?.live.canGoBack) == true
        if let page, !(isForward ? page.forwardHistory : page.backHistory).isEmpty {
            Menu {
                Group { OrbitMobileHistoryItems(model: model, page: page, isForward: isForward) }
                    .labelStyle(.titleAndIcon)
            } label: {
                Label(title, systemImage: symbol)
            } primaryAction: {
                go()
            }
            .disabled(!isEnabled)
        } else {
            Button(title, systemImage: symbol, action: go).disabled(!isEnabled)
                .contextMenu { if !model.showsSidebar { OrbitIPadCustomizeToolbarButton(model: model) } }
        }
    }

    private func go() { if isForward { model.selectedPage?.goForward() } else { model.selectedPage?.goBack() } }
}

/// One thing the person has in the toolbar, there or in its overflow menu.
struct OrbitIPadToolbarItem: View {
    let id: String
    let model: MobileBrowserRootModel
    let isInMenu: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    var body: some View {
        if let builtIn = OrbitIPadToolbarArrangement.BuiltIn(rawValue: id) {
            if builtIn == .spaces {
                OrbitSpacePickerButton(
                    model: model, privateBrowsing: privateBrowsing, isInToolbar: !isInMenu, isInMenu: isInMenu)
            } else if isInMenu {
                button(builtIn)
            } else {
                button(builtIn).contextMenu {
                    Group {
                        if builtIn == .newTab {
                            OrbitMobileRecentlyClosedMenu(model: model)
                            Divider()
                        }
                        OrbitIPadCustomizeToolbarButton(model: model)
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        } else if let space = model.browser.shownSpace, let extensions = model.browser.core.engines.browserExtensions,
            let item = extensions.installed(in: space).first(where: {
                $0.enabled && $0.id == OrbitIPadToolbarArrangement.extensionID(of: id)
            })
        {
            if isInMenu {
                OrbitMobileExtensionMenuButton(item: item, model: model, extensions: extensions, space: space)
            } else {
                OrbitIPadExtensionButton(item: item, model: model, extensions: extensions, space: space)
            }
        }
    }

    @ViewBuilder
    private func button(_ builtIn: OrbitIPadToolbarArrangement.BuiltIn) -> some View {
        switch builtIn {
        case .newTab:
            Button(builtIn.title, systemImage: builtIn.symbol, action: model.openNewTabAndSearch)
                .disabled(model.selectedSpaceIsLocked)
        case .spaces: EmptyView()
        case .share:
            if let page = model.selectedPage, let url = page.live.displayURL,
                let cleanURL = model.browser.core.linkToCopy(url, title: page.live.title).url
            {
                ShareLink(item: cleanURL) { Label(builtIn.title, systemImage: builtIn.symbol) }
            } else {
                Button(builtIn.title, systemImage: builtIn.symbol) {}.disabled(true)
            }
        case .downloads:
            Button(
                builtIn.title,
                systemImage: model.selectedUtilityDownloads.isEmpty ? builtIn.symbol : "arrow.down.circle.fill",
                action: model.presentDownloads)
        case .adBlocker:
            Button(builtIn.title, systemImage: builtIn.symbol) { model.send(.present(.adBlocker)) }
                .disabled(
                    SiteContentBlockingSwitch(
                        core: model.browser.core, spaceID: model.browser.shownSpace?.id,
                        url: model.selectedPage?.live.documentURL) == nil)
        case .reader:
            let page = model.selectedPage
            Button(
                page?.readerModeState.isActive == true ? String(localized: "Hide Reader") : builtIn.title,
                systemImage: builtIn.symbol
            ) { page?.toggleReaderMode() }.disabled(page?.readerModeState.canToggle != true)
        }
    }
}

/// An extension the person pinned to the toolbar.
private struct OrbitIPadExtensionButton: View {
    let item: InstalledExtension
    let model: MobileBrowserRootModel
    let extensions: BrowserExtensions
    let space: SpaceModel

    var body: some View {
        let action = extensions.action(of: item, in: model.pages, space: space)
        Button(action: { if action.isEnabled { extensions.perform(item, in: model.pages, space: space) } }) {
            Group {
                if let icon = action.icon {
                    Image(uiImage: icon).renderingMode(.original).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22).clipShape(.rect(cornerRadius: 4))
                } else {
                    Image(systemName: "puzzlepiece.extension").frame(width: 22, height: 22)
                }
            }
            .opacity(action.isEnabled ? 1 : 0.4)
            .overlay(alignment: .bottomTrailing) {
                if !action.badge.isEmpty {
                    Text(verbatim: action.badge).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 3.5).frame(minWidth: 14, minHeight: 13)
                        .background(OhmStatusTone.danger.color, in: .capsule).offset(x: 4, y: 3)
                }
            }
        }
        .accessibilityLabel(Text(verbatim: action.label))
        .background { MobileExtensionAnchor(extensionID: item.id) }
        .task(id: item.version) { await extensions.loadIcon(of: item, in: space) }
        .contextMenu {
            Group {
                Button("Unpin from Toolbar", systemImage: "pin.slash") { extensions.change(item, .unpin, in: space) }
                if item.optionsURL != nil {
                    Button("Extension Settings…", systemImage: "gearshape") {
                        extensions.openOptions(item, in: space, page: model.pages.activePage)
                    }
                }
                Button("Manage Extension…", systemImage: "puzzlepiece.extension") {
                    model.openSettings(section: .extensions)
                }
                Divider()
                OrbitIPadCustomizeToolbarButton(model: model)
            }.labelStyle(.titleAndIcon)
        }
    }
}
