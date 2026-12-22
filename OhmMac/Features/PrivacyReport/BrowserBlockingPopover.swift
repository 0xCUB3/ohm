import SwiftUI

/// What the Ad Blocker did on the page, and what it does on the site, laid
/// out as Safari's Privacy Report popover.
///
/// The popover never changes size while it is open. AppKit resizes a popover
/// a frame behind the content SwiftUI lays out in it, centered, so anything
/// that grows in it throws the rest around. What was blocked opens and scrolls
/// inside an area of its own instead, as Safari's list does.
struct BrowserBlockingPopover: View {
    // MARK: - Static Variables

    private static let width: CGFloat = 320
    private static let headerHeight: CGFloat = 74
    private static let listHeight: CGFloat = 184

    // MARK: - Variables

    let model: BrowserRootModel
    let page: BrowserPage
    let target: BrowserShieldTarget
    let close: () -> Void
    @Environment(\.browserMacWindows) private var windows
    @State private var showsTrackers = true
    @State private var showsHidden = false
    /// What the page's document says each hidden item is, by selector.
    @State private var descriptions: [String: BrowserHiddenElement] = [:]
    /// The report as it stood when the popover opened, so a page that loads
    /// changes nothing below its own count. None in a private window.
    @State private var report: PrivacyReport?
    @State private var failed = false
    /// Whether anything was blocked or hidden when the popover opened, which
    /// the list then shows for as long as it stays open: without a list, what
    /// is blocked meanwhile only changes the count above.
    @State private var showsList: Bool

    private var core: OhmKernel { model.browser.core }
    private var action: OrbitAdBlockAction? {
        guard page.pageEngine.registration.supports(.contentBlocking) else { return nil }
        _ = core.state.blockingSites
        guard core.state.filterLists.level.blocksContent else { return nil }
        return OrbitAdBlockAction(core: core, spaceID: target.spaceID, url: target.url)
    }

    // MARK: - Initializers

    init(model: BrowserRootModel, page: BrowserPage, target: BrowserShieldTarget, close: @escaping () -> Void) {
        self.model = model
        self.page = page
        self.target = target
        self.close = close
        let browser = model.browser
        let hides =
            !browser.isPrivateBrowsing
            && BrowserBlockedElements(core: browser.core, pageURL: target.url).exist
        _showsList = State(initialValue: hides || !page.corePage.blocking.trackers.isEmpty)
        _report = State(
            initialValue: browser.isPrivateBrowsing
                ? nil
                : try? browser.core.query(
                    GetPrivacyReport(workspaceID: browser.family.workspaceID, spaceID: target.spaceID)))
    }

    var body: some View {
        let action = action
        let blocks = action?.isBlocking == true
        let blocking = page.corePage.blocking
        VStack(alignment: .leading, spacing: 0) {
            header(blocking, blocks: blocks)
            Divider()
            if showsList {
                list(blocking)
                    .frame(height: Self.listHeight)
                Divider()
            }
            controls(action, blocks: blocks).padding(12)
        }
        .font(.system(size: 13))
        .frame(width: Self.width)
    }

    // MARK: - Actions - Layout

    private func list(_ blocking: PageBlocking) -> some View {
        ScrollView {
            if !model.browser.isPrivateBrowsing {
                hiddenItems(BrowserBlockedElements(core: core, pageURL: target.url))
            }
            if !blocking.trackers.isEmpty {
                BrowserBlockingGroup(
                    title: "Trackers on This Webpage", count: blocking.trackers.count,
                    isExpanded: $showsTrackers
                ) {
                    ForEach(blocking.trackers, id: \.domain) { tracker in
                        HStack {
                            Text(verbatim: tracker.domain).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(tracker.requests, format: .number).monospacedDigit().foregroundStyle(
                                .secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            Text(verbatim: "\(tracker.domain), ") + Text("\(tracker.requests) requests blocked")
                        )
                        .accessibilityAddTraits(.isStaticText)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func header(_ blocking: PageBlocking, blocks: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: blocks ? "shield.fill" : "shield.slash.fill")
                .font(.system(size: 42))
                .foregroundStyle(blocks ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .overlay {
                    if blocks {
                        Text(blocking.trackers.count, format: .number)
                            .font(.custom("DINCondensed-Bold", fixedSize: 29))
                            .minimumScaleFactor(0.5)
                            .lineLimit(1)
                            .foregroundStyle(.white)
                            .frame(width: 32)
                            .offset(y: 2)
                    }
                }
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: target.url.host() ?? "").bold().lineLimit(1).truncationMode(.middle)
                Group {
                    if failed {
                        Text("Couldn’t update blocking on this page").foregroundStyle(.red)
                    } else if action == nil {
                        Text("Blocking is off or unavailable on this page")
                    } else if !blocks {
                        Text("Blocking is off on this site")
                    } else if blocking.trackers.isEmpty {
                        Text("No trackers blocked on this page")
                    } else {
                        Text("\(blocking.trackers.count) trackers blocked on this page")
                    }
                }
                .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if report != nil {
                Button("Privacy Report", systemImage: "info.circle", action: showReport)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Privacy Report")
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 12)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.headerHeight)
    }

    /// What the person hid on the site with the zapper, each named by what it
    /// shows, with a way to show it again.
    @ViewBuilder
    private func hiddenItems(_ hidden: BrowserBlockedElements) -> some View {
        let selectors = hidden.selectors
        if !selectors.isEmpty {
            BrowserBlockingGroup(title: "Hidden Elements", count: selectors.count, isExpanded: $showsHidden) {
                ForEach(selectors, id: \.self) { selector in
                    let item = descriptions[selector]
                    let title = item?.title ?? String(localized: "Not on this page")
                    HStack(spacing: 6) {
                        Image(systemName: (item?.kind ?? .section).symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                            .accessibilityHidden(true)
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
            .padding(.top, 6)
            .task(id: selectors) { descriptions = await page.cosmeticFilters?.describe(selectors) ?? [:] }
        }
    }

    private func controls(_ action: OrbitAdBlockAction?, blocks: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report {
                Text("Ohm blocked \(report.trackers.count) trackers in the last 30 days.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(
                "Block ads and trackers on this site",
                isOn: Binding(get: { blocks }, set: { _ in if let action { toggle(action) } })
            )
            .toggleStyle(.checkbox)
            .disabled(action == nil)
            if page.corePage.unusualEngine == nil {
                // A page that looks broken here may be one its engine draws wrong.
                ForEach(page.corePage.engineRows.filter { $0.isOn == nil }) { row in
                    Button(row.title) {
                        close()
                        page.choose(row.choice)
                    }
                }
            }
            HStack {
                if !model.browser.isPrivateBrowsing, page.cosmeticFilters != nil {
                    Button("Hide Elements", action: pick).disabled(!blocks)
                }
                Spacer()
                Button("Settings…") {
                    guard let space = model.browser.shownSpace else { return }
                    close()
                    windows?.openSettings(
                        .adBlocking, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
                }
            }
        }
    }

    // MARK: - Actions - Report

    private func showReport() {
        guard let space = model.browser.shownSpace, space.id == target.spaceID else { return }
        close()
        windows?.openPrivacyReport(for: space, in: model.browser)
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

/// A group of rows in the popover's list, which its title opens and closes.
struct BrowserBlockingGroup<Rows: View>: View {
    // MARK: - Variables

    let title: LocalizedStringKey
    let count: Int
    @Binding var isExpanded: Bool
    @ViewBuilder let rows: Rows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded && count > 0 ? 90 : 0))
                        .opacity(count > 0 ? 1 : 0.4)
                        .frame(width: 12)
                    Text(title)
                    Spacer()
                    Text(count, format: .number).monospacedDigit().foregroundStyle(.secondary)
                }
                .frame(height: 24)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(isExpanded && count > 0 ? "\(count), expanded" : "\(count), collapsed"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { isExpanded.toggle() }
            if isExpanded {
                LazyVStack(spacing: 0) {
                    Group { rows }.frame(minHeight: 24).padding(.leading, 18)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .clipped()
    }
}
