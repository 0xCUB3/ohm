import SwiftUI

/// What the Ad Blocker did on the page and what the person hid there, with the
/// site's own switch and the way to the Privacy Report, as the Mac's shield
/// popover has them.
struct OrbitMobileAdBlockerSheet: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let dismiss: () -> Void

    /// What the page's document says each hidden item is, by selector.
    @State private var descriptions: [String: BrowserHiddenElement] = [:]

    private var browser: BrowserStore { model.browser }

    private var blockingSwitch: SiteContentBlockingSwitch? {
        _ = browser.core.state.blockingSites
        return SiteContentBlockingSwitch(
            core: browser.core, spaceID: browser.shownSpace?.id, url: model.selectedPage?.live.documentURL)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            List {
                if let page = model.selectedPage {
                    let blockingSwitch = blockingSwitch
                    summary(page.corePage.blocking, blockingSwitch: blockingSwitch)
                    controls(page, blockingSwitch: blockingSwitch)
                    if !browser.isPrivateBrowsing {
                        hiddenElements(
                            BrowserBlockedElements(core: browser.core, pageURL: page.live.documentURL), on: page)
                    }
                    trackers(page.corePage.blocking.trackers)
                }
            }
            .navigationTitle("Ad Blocker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", action: dismiss)
                }
            }
        }
        .onChange(of: model.selectedPage == nil) { _, isGone in if isGone { dismiss() } }
    }

    // MARK: - Actions - Sections

    private func summary(_ blocking: PageBlocking, blockingSwitch: SiteContentBlockingSwitch?) -> some View {
        Section {
            HStack(spacing: 16) {
                Image(systemName: blockingSwitch?.blocks == true ? "shield.lefthalf.filled" : "shield.slash")
                    .font(.largeTitle)
                    .foregroundStyle(blockingSwitch?.blocks == true ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.addressTitle).font(.headline).lineLimit(1).truncationMode(.middle)
                    Group {
                        if blockingSwitch == nil {
                            Text("Blocking is off or unavailable on this page")
                        } else if blockingSwitch?.blocks == false {
                            Text("Blocking is off on this site")
                        } else if blocking.trackers.isEmpty {
                            Text("No trackers blocked on this page")
                        } else {
                            Text("\(blocking.trackers.count) trackers blocked on this page")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private func controls(_ page: MobileBrowserPage, blockingSwitch: SiteContentBlockingSwitch?) -> some View {
        Section {
            Toggle(
                "Block ads and trackers on this site",
                isOn: Binding(
                    get: { blockingSwitch?.blocks == true },
                    set: { _ in if let blockingSwitch { Task { await model.toggleAdBlocker(blockingSwitch) } } })
            )
            .disabled(blockingSwitch == nil)
            if model.canHideElements {
                Button("Hide Elements", systemImage: "eye.slash", action: model.hideElements)
            }
            if !browser.isPrivateBrowsing, let space = browser.shownSpace {
                NavigationLink {
                    OrbitMobilePrivacyReport(browser: browser, space: space)
                } label: {
                    Label("Privacy Report", systemImage: "chart.bar.xaxis")
                }
            }
        }
    }

    /// What the person hid on the site, each named by what it shows, with a
    /// way to show it again.
    @ViewBuilder
    private func hiddenElements(_ hidden: BrowserBlockedElements, on page: MobileBrowserPage) -> some View {
        let selectors = hidden.selectors
        if !selectors.isEmpty {
            Section("Hidden Elements") {
                ForEach(selectors, id: \.self) { selector in
                    let item = descriptions[selector]
                    let title = item?.title ?? String(localized: "Not on this page")
                    HStack {
                        Label(title, systemImage: (item?.kind ?? .section).symbol)
                            .foregroundStyle(item == nil ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer()
                        Button("Show") { show([selector], of: hidden) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Show \(title)"))
                    }
                }
                if selectors.count > 1 {
                    Button("Show All Hidden Elements") { show(nil, of: hidden) }
                }
            }
            .task(id: selectors) { descriptions = await page.cosmeticFilters?.describe(selectors) ?? [:] }
        }
    }

    @ViewBuilder
    private func trackers(_ trackers: [BlockedTracker]) -> some View {
        if !trackers.isEmpty {
            Section("Trackers on This Webpage") {
                ForEach(trackers, id: \.domain) { tracker in
                    LabeledContent {
                        Text(tracker.requests, format: .number).monospacedDigit()
                    } label: {
                        Text(verbatim: tracker.domain).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        }
    }

    // MARK: - Actions - Hidden Elements

    /// Shows `selectors`, or everything hidden on the site when nil, again.
    private func show(_ selectors: [String]?, of hidden: BrowserBlockedElements) {
        guard let actions = model.selectedPageActions, let page = actions.activePage else { return }
        Task {
            page.elementPicker.finish()
            await hidden.show(
                selectors, in: page.cosmeticFilters, refresh: { await actions.reloadContentBlocking() },
                reload: { actions.reload() })
        }
    }
}
