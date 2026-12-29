import AppKit
import SwiftUI

struct BrowserPopupWindowPresentation: ViewModifier {
    let pages: BrowserPagePool

    @Environment(\.browserMacWindows) private var windows

    func body(content: Content) -> some View {
        content.onAppear {
            pages.popupWindowPresenter = { [windows, weak pages] request in
                guard let pages else { return }
                windows?.openQuickWindow(request, from: pages)
            }
        }
    }
}

/// One Mini Window: the page it shows, or the field that asks for its address before there is one.
@Observable
@MainActor
final class BrowserQuickWindowModel {
    // MARK: - Types

    enum Phase {
        /// Waits for an address, and holds no page.
        case addressing
        case browsing
        /// The page is on its way into a tab.
        case promoting
        case closing
    }

    // MARK: - Variables

    @ObservationIgnored let chrome = BrowserChromeState()
    let assignment: BrowserSpaceRuntimeAssignment
    /// The pages of the window it opened over, or the app's own with none open.
    @ObservationIgnored private(set) var pool: BrowserPagePool
    @ObservationIgnored weak var controller: BrowserMacWindowController?
    private(set) var address: URL?
    private(set) var lease: BrowserTransientPageLease?
    private(set) var phase: Phase

    var page: BrowserPage? { lease?.page }
    var space: SpaceModel? { pool.browser.spaceModel(matching: assignment) }
    /// The page went for good, as with its Space, so nothing can bring it back.
    var lostPage: Bool { phase == .browsing && lease?.canBeReused != true }

    /// What the window list calls the window. The window itself shows only the site.
    var title: String {
        let title = page?.live.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { return title }
        let host = OrbitMiniBar.host(of: page, headedFor: address)
        return host.isEmpty ? String(localized: "Mini Window") : host
    }

    // MARK: - Initializers

    /// A window over `lease`'s page, or with none one that asks for an address.
    init(
        assignment: BrowserSpaceRuntimeAssignment, pool: BrowserPagePool, address: URL?,
        lease: BrowserTransientPageLease?
    ) {
        self.assignment = assignment
        self.pool = pool
        self.address = address
        self.lease = lease
        phase = lease == nil ? .addressing : .browsing
    }

    // MARK: - Actions - Page

    /// Opens what the person typed on a page of `pool`, and answers whether it names somewhere to go.
    func open(_ input: String, on pool: BrowserPagePool) -> Bool {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .addressing, !input.isEmpty, let space = pool.browser.spaceModel(matching: assignment),
            let url =
                (try? pool.browser.core.query(
                    ResolveAddress(workspaceID: pool.browser.family.workspaceID, spaceID: space.id, input: input)))?
                .url.flatMap(URL.init(string:)),
            ExternalWebLink.accepts(url),
            let lease = pool.makeTransientPageLease(url: url, in: space, presentation: .quickWindow)
        else { return false }
        self.pool = pool
        self.lease = lease
        address = url
        phase = .browsing
        return true
    }

    /// Keeps the page through `adopt`, which answers whether it became a tab.
    func promote(_ adopt: (BrowserPage, BrowserTransientPageLease) -> Bool) -> Bool {
        guard phase == .browsing, let lease, let page = lease.page else { return false }
        phase = .promoting
        guard adopt(page, lease) else {
            phase = .browsing
            return false
        }
        return true
    }

    func close() {
        guard phase != .closing else { return }
        phase = .closing
        controller?.window.closeAfterApproval()
    }

    /// Lets the page go once the window has.
    func release() {
        phase = .closing
        lease?.release()
    }
}

/// What a Mini Window holds: the bar it shares with Peek over one page's card.
struct BrowserQuickWindowView: View {
    // MARK: - Variables

    let model: BrowserQuickWindowModel
    let spaceAccess: BrowserSpaceAccessController
    weak var window: NSWindow?
    let navigate: (String) -> Bool
    let open: () -> Void
    let ask: () -> Void

    private var lockedSpace: SpaceModel? { model.space.flatMap { spaceAccess.isLocked($0) ? $0 : nil } }
    private var isPrivate: Bool { model.pool.browser.isPrivateBrowsing }

    // MARK: - Body

    var body: some View {
        let notices = model.chrome.notices
        let title = model.title
        VStack(spacing: 0) {
            if model.phase == .addressing || lockedSpace != nil {
                // The window's own title bar, which its close button lies in.
                Color.clear.frame(height: OrbitMiniBar.height)
            } else {
                OrbitMiniBar(
                    closing: .window, page: model.page, address: model.address,
                    spaceName: model.space?.settings.name ?? "", report: notices.show, open: open, ask: ask)
            }
            content.orbitMiniPageCard()
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) {
            if let notice = notices.shown {
                OrbitNoticeToastView(notice: notice) { notices.dismiss(notice) }
                    .allowsHitTesting(notice.action != nil)
                    .padding(.top, OrbitMiniBar.height + (model.page?.isFindPresented == true ? 56 : 10))
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(isPrivate ? .dark : BrowserDeviceAppearanceStore.shared.colorScheme)
        .onAppear {
            BrowserNoticeCenter.shared.register(notices) { [weak window] in window?.isKeyWindow == true }
        }
        .onChange(of: title, initial: true) { _, next in window?.title = next }
        .onChange(of: model.lostPage) { _, isLost in if isLost { model.close() } }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var content: some View {
        if let lockedSpace {
            OrbitLockedSpaceCard(space: lockedSpace, spaceAccess: spaceAccess) {}
        } else if model.phase == .addressing {
            BrowserQuickWindowAddressField(navigate: navigate) { model.close() }
        } else if let page = model.page {
            OrbitLiveWebPane(
                page: page,
                isPageActive: true,
                focusRestorationGate: BrowserWebFocusRestorationGate(
                    browserChromeOwnsFocus: false,
                    pageChromeOwnsFocus: page.isFindPresented || page.showsFailure
                ), report: model.chrome.notices.show)
        } else if let lease = model.lease, lease.wasReleasedForMemoryPressure {
            Button("Reload", systemImage: "arrow.clockwise") { lease.restore() }
        } else {
            Color.clear
        }
    }
}

/// Asks a new Mini Window where to go.
private struct BrowserQuickWindowAddressField: View {
    // MARK: - Variables

    let navigate: (String) -> Bool
    let cancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool
    @State private var input = ""

    // MARK: - Body

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.floatCornerRadius, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search or enter website name", text: $input)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($isFocused)
                .onSubmit { if !navigate(input) { NSSound.beep() } }
                .onExitCommand(perform: cancel)
                .accessibilityIdentifier("mini-window-address")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(OrbitTokens.fieldFill(for: colorScheme), in: shape)
        .overlay { shape.strokeBorder(OrbitTokens.fieldLine(for: colorScheme), lineWidth: 0.5) }
        .frame(maxWidth: 520)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            await Task.yield()
            isFocused = true
        }
    }
}
