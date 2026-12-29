import SwiftUI

/// What the Ad Blocker does on the site, first of all the switch that stops it
/// there, then what else a person comes for: hiding something it missed, and
/// what it blocked.
///
/// AppKit resizes a popover a frame behind the content SwiftUI lays out in it,
/// so the content keeps to the top, and only what is under an opened row moves.
struct BrowserBlockingPopover: View {
    // MARK: - Types

    private enum Details { case trackers, hidden }

    // MARK: - Static Variables

    private static let width: CGFloat = 300
    /// The names in sight at once, before their list scrolls.
    private static let mostNames = 7

    // MARK: - Variables

    let model: BrowserRootModel
    let page: BrowserPage
    let target: BrowserShieldTarget
    let close: () -> Void
    @Environment(\.browserMacWindows) private var windows
    @State private var opened: Details?
    /// What the page's document says each hidden item is, by selector.
    @State private var descriptions: [String: BrowserHiddenElement] = [:]
    @State private var failed = false

    private var core: OhmKernel { model.browser.core }
    private var action: OrbitAdBlockAction? {
        guard page.pageEngine.registration.supports(.contentBlocking) else { return nil }
        _ = core.state.blockingSites
        guard core.state.filterLists.isOn else { return nil }
        return OrbitAdBlockAction(core: core, spaceID: target.spaceID, url: target.url)
    }

    var body: some View {
        let action = action
        let blocks = action?.isBlocking == true
        VStack(alignment: .leading, spacing: 0) {
            site(action, blocks: blocks).padding(12)
            Divider()
            VStack(spacing: 0) {
                if blocks, !model.browser.isPrivateBrowsing, page.cosmeticFilters != nil {
                    BrowserBlockingRow("Hide Something on This Page", symbol: "eye.slash", action: pick)
                }
                if !blocks, page.corePage.unusualEngine == nil {
                    // A page that looks wrong without blocking too may be one its engine draws wrong.
                    ForEach(page.corePage.engineRows.filter { $0.isOn == nil }) { row in
                        BrowserBlockingRow(row.title, symbol: "arrow.trianglehead.2.clockwise") {
                            close()
                            page.choose(row.choice)
                        }
                        .help("If the page still looks wrong")
                    }
                }
                trackers(page.corePage.blocking.trackers)
                if !model.browser.isPrivateBrowsing {
                    hiddenItems(BrowserBlockedElements(core: core, pageURL: target.url))
                }
            }
            .padding(6)
            Divider()
            HStack {
                if !model.browser.isPrivateBrowsing { Button("Privacy Report", action: showReport) }
                Spacer()
                Button("Settings…", action: showSettings)
            }
            .buttonStyle(.link)
            .foregroundStyle(.secondary)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .font(.system(size: 13))
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Actions - Layout

    private func site(_ action: OrbitAdBlockAction?, blocks: Bool) -> some View {
        Toggle(isOn: Binding(get: { blocks }, set: { _ in if let action { toggle(action) } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: target.url.host() ?? "").bold().lineLimit(1).truncationMode(.middle)
                Group {
                    if failed {
                        Text("Couldn’t update blocking on this page").foregroundStyle(OhmStatusTone.danger.color)
                    } else if action == nil {
                        Text("Blocking is off or unavailable on this page")
                    } else {
                        Text(blocks ? "Blocking ads and trackers" : "Blocking is off on this site")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(action == nil)
        .accessibilityLabel("Block ads and trackers on this site")
    }

    private func trackers(_ trackers: [BlockedTracker]) -> some View {
        let title: LocalizedStringKey =
            trackers.isEmpty ? "No trackers blocked" : "^[\(trackers.count) tracker](inflect: true) blocked"
        return details(.trackers, title: title, symbol: "shield", count: trackers.count) {
            ForEach(trackers, id: \.domain) { tracker in
                HStack {
                    Text(verbatim: tracker.domain).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(tracker.requests, format: .number).monospacedDigit().foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    Text(verbatim: "\(tracker.domain), ") + Text("\(tracker.requests) requests blocked")
                )
                .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    /// What the person hid on the site with the zapper, each named by what it
    /// shows, with a way to show it again.
    @ViewBuilder
    private func hiddenItems(_ hidden: BrowserBlockedElements) -> some View {
        let selectors = hidden.selectors
        if !selectors.isEmpty {
            details(.hidden, title: "\(selectors.count) hidden by you", symbol: "eye", count: selectors.count) {
                ForEach(selectors, id: \.self) { selector in
                    let item = descriptions[selector]
                    let title = item?.title ?? String(localized: "Not on this page")
                    HStack(spacing: 6) {
                        Text(verbatim: title)
                            .foregroundStyle(item == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .help(Text(verbatim: selector))
                        Spacer()
                        Button("Show") { show([selector], of: hidden) }
                            .buttonStyle(.link)
                            .accessibilityLabel(Text("Show \(title)"))
                    }
                }
                if selectors.count > 1 {
                    Button("Show All Hidden Elements") { show(nil, of: hidden) }
                        .buttonStyle(.link)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .task(id: selectors) { descriptions = await page.cosmeticFilters?.describe(selectors) ?? [:] }
        }
    }

    /// A row that opens what it counts under it, one at a time.
    @ViewBuilder
    private func details(
        _ kind: Details, title: LocalizedStringKey, symbol: String, count: Int, @ViewBuilder rows: () -> some View
    ) -> some View {
        let isOpen = opened == kind && count > 0
        BrowserBlockingRow(title, symbol: symbol, isOpen: count > 0 ? isOpen : nil) { opened = isOpen ? nil : kind }
            .disabled(count == 0)
        if isOpen {
            ScrollView {
                LazyVStack(spacing: 0) { rows().frame(minHeight: 22) }.padding(.leading, 32).padding(.trailing, 8)
            }
            .frame(height: 22 * CGFloat(min(count + (kind == .hidden && count > 1 ? 1 : 0), Self.mostNames)))
            .padding(.bottom, 4)
        }
    }

    // MARK: - Actions - Report

    private func showReport() {
        guard let space = model.browser.shownSpace, space.id == target.spaceID else { return }
        close()
        windows?.openPrivacyReport(for: space, in: model.browser)
    }

    private func showSettings() {
        guard let space = model.browser.shownSpace else { return }
        close()
        windows?.openSettings(.adBlocking, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
    }

    // MARK: - Actions - Blocking

    private func toggle(_ action: OrbitAdBlockAction) {
        guard isCurrent, self.action?.siteSwitch == action.siteSwitch else { return }
        page.elementPicker.finish()
        failed = !action.perform(
            core: core, pages: model.pages, targetPage: page, stillCurrent: { isCurrent })
    }

    private func pick() {
        close()
        Task {
            guard isCurrent, action?.isBlocking == true else { return }
            let started = await page.pickElementToBlock()
            if !isCurrent || action?.isBlocking != true {
                page.elementPicker.finish()
            } else if !started {
                model.chrome.showNotice(
                    BrowserNotice(
                        message: String(localized: "Couldn’t update blocking on this page"),
                        systemImage: "shield.slash"))
            }
        }
    }

    /// Shows `selectors`, or everything hidden on the site when nil, again.
    private func show(_ selectors: [String]?, of hidden: BrowserBlockedElements) {
        Task {
            guard isCurrent else { return }
            page.elementPicker.finish()
            let shown = await hidden.show(
                selectors, in: page.cosmeticFilters,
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

/// A row that does something, as wide as the popover, in a menu's looks.
struct BrowserBlockingRow: View {
    // MARK: - Variables

    let title: Text
    let symbol: String
    /// Whether what it opens is open, or nil where it opens nothing.
    let isOpen: Bool?
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    // MARK: - Initializers

    init(_ title: LocalizedStringKey, symbol: String, isOpen: Bool? = nil, action: @escaping () -> Void) {
        (self.title, self.symbol, self.isOpen, self.action) = (Text(title), symbol, isOpen, action)
    }

    init(_ title: some StringProtocol, symbol: String, action: @escaping () -> Void) {
        (self.title, self.symbol, self.isOpen, self.action) = (Text(verbatim: String(title)), symbol, nil, action)
    }

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
                title
                Spacer(minLength: 0)
                if let isOpen {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
            }
            .padding(.horizontal, 6)
            .frame(height: OrbitFlyout.rowHeight)
            .background(
                isHovered && isEnabled ? OrbitFlyout.hoverFill : .clear,
                in: RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityValue(isOpen.map { Text($0 ? "expanded" : "collapsed") } ?? Text(verbatim: ""))
    }
}
