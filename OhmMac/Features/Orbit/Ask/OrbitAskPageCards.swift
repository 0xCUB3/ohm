import AppKit
import OhmCore
import SwiftUI

/// The pages a chat works in, as Safari's Tab Overview draws tabs, in a column beside it, the newest first. One opens
/// into its tab, and closes from the button the pointer brings up. The one Ask works in now is pictured over and over while the cards are on screen,
/// and the others once.
struct OrbitAskPageCards: View {
    // MARK: - Types

    @MainActor
    struct Page: Identifiable {
        let tab: TabStateModel
        let space: SpaceModel
        nonisolated var id: UUID { tab.id }
        var isAgents: Bool { tab.placement == .agent }
    }

    // MARK: - Static Variables

    static let hiddenKey = "ohm.ask.pagesHidden"
    static let width: CGFloat = 208

    /// The tabs `thread` opened and the person's it works in, newest first, without a locked Space's.
    static func pages(
        of thread: BrowserAskThread, workedTabIDs: [UUID], in model: BrowserRootModel
    ) -> [Page] {
        guard !model.browser.isPrivateBrowsing else { return [] }
        return model.browser.spaceModels.filter { !model.spaceAccess.isLocked($0) }.flatMap { space in
            space.tabs.models.filter { $0.agentID == thread.id || workedTabIDs.contains($0.id) }
                .map { Page(tab: $0, space: space) }
        }.reversed()
    }

    // MARK: - Variables

    let model: BrowserRootModel
    let thread: BrowserAskThread
    let pages: [Page]
    /// The tab Ask works in now.
    let workingID: UUID?

    // MARK: - Body

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                ForEach(pages) { page in
                    OrbitAskPageCard(
                        model: model, thread: thread, page: page, isWorking: thread.isRunning && page.id == workingID
                    )
                    .transition(.scale(scale: 0.86).combined(with: .opacity))
                }
                if !thread.isRunning, pages.count(where: \.isAgents) > 1 {
                    Button("Close All") { model.browser.closeAgentTabs(of: thread.id, keepingShown: false) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Close every tab this chat opened")
                        .accessibilityIdentifier("orbit-ask-close-agent-tabs")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .animation(.spring(duration: 0.35, bounce: 0.15), value: pages.map(\.id))
        }
        .frame(width: Self.width)
        .accessibilityIdentifier("orbit-ask-pages")
    }
}

private struct OrbitAskPageCard: View {
    // MARK: - Static Variables

    private static let size = CGSize(width: OrbitAskPageCards.width - 24, height: 115)
    private static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    // MARK: - Variables

    let model: BrowserRootModel
    let thread: BrowserAskThread
    let page: OrbitAskPageCards.Page
    let isWorking: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var picture: NSImage?
    @State private var frame = CGRect.zero
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        let title = page.tab.shownTitle(in: model.browser.core.state)
        VStack(spacing: 7) {
            Button(action: open) {
                OrbitAskPagePicture(
                    picture: $picture, model: model, entry: (page.tab, page.space), isLive: isWorking,
                    finishedSteps: isWorking ? thread.runningTurn?.steps.count { $0.isFinished } ?? 0 : 0
                )
                .frame(width: Self.size.width, height: Self.size.height)
                .background(.background)
                .clipShape(Self.shape)
                .overlay { Self.shape.strokeBorder(.primary.opacity(isHovered ? 0.2 : 0.1), lineWidth: 0.5) }
                .shadow(color: .black.opacity(isHovered ? 0.16 : 0.09), radius: isHovered ? 9 : 6, y: 2)
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                frame = $0
            }
            .overlay(alignment: .topLeading) {
                if page.isAgents {
                    Button("Close Tab", systemImage: "xmark") { model.closeAgentTab(page.id, in: page.space) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(BrowserFieldButtonStyle(symbolSize: 10, size: CGSize(width: 22, height: 22)))
                        .background(.regularMaterial, in: .circle)
                        .padding(6)
                        .help("Close Tab")
                        .opacity(isHovered ? 1 : 0)
                }
            }
            HStack(spacing: 6) {
                OrbitTabFaviconView(
                    tab: page.tab, favicons: model.browser.core.state.favicons, size: 14, cornerRadius: 3,
                    isLoading: isWorking)
                Text(verbatim: title).font(.subheadline).lineLimit(1)
            }
            .foregroundStyle(.secondary)
        }
        .onHover { inside in withAnimation(OrbitTokens.hoverFade) { isHovered = inside } }
        .contextMenu {
            if page.isAgents { OrbitAgentTabMenu(tab: page.tab, space: page.space, model: model) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Go to \(title)"))
        .accessibilityAction(.default, open)
        .accessibilityAction(named: "Close Tab") {
            if page.isAgents { model.closeAgentTab(page.id, in: page.space) }
        }
        .accessibilityIdentifier("orbit-ask-page-card")
    }

    // MARK: - Actions

    /// Shows the tab, with its picture growing from here into the page.
    private func open() {
        if let picture, !reduceMotion { model.chrome.openingPicture = .init(image: picture, frame: frame) }
        if model.browser.shownSpace?.id != page.space.id { model.browser.selectSpace(page.space.id) }
        model.showAgentTab(page.id)
    }
}

/// A page as it looks now, taken again every moment while it is live, without the secrets in it.
struct OrbitAskPagePicture: View {
    @Binding var picture: NSImage?
    let model: BrowserRootModel
    let entry: (tab: TabStateModel, space: SpaceModel)
    let isLive: Bool
    /// How many points of the page's width it draws, which is enough to read where it's large.
    var width: CGFloat = 760
    /// What a step did shows as soon as it is done, not at the next look.
    var finishedSteps = 0

    private var isLoading: Bool { page()?.live.isLoading == true }

    var body: some View {
        ZStack {
            if let picture {
                // It fills its place from the top, whatever shape the page's window has.
                Color.clear.overlay(alignment: .top) {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                }
                .transition(.opacity)
            } else {
                OrbitTabFaviconView(
                    tab: entry.tab, favicons: model.browser.core.state.favicons, size: 28, cornerRadius: 6
                )
                .opacity(0.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: isLive) {
            repeat {
                await look()
                if isLive { try? await Task.sleep(for: .milliseconds(1_200)) }
            } while isLive && !Task.isCancelled
        }
        .task(id: finishedSteps) {
            if isLive, finishedSteps > 0 { await look() }
        }
        // The last look may have come before the page did.
        .task(id: isLoading) {
            guard !isLoading else { return }
            for wait in [0.3, 1.5] {
                try? await Task.sleep(for: .seconds(wait))
                if !Task.isCancelled { await look() }
            }
        }
        .onChange(of: model.spaceAccess.isLocked(entry.space)) { _, isLocked in if isLocked { picture = nil } }
    }

    private func look() async {
        guard let page = page(), !model.spaceAccess.isLocked(entry.space) else { return }
        let image = await page.coveredPicture(width: width)
        guard !Task.isCancelled, !model.spaceAccess.isLocked(entry.space), let image else { return }
        withAnimation(picture == nil ? .easeOut(duration: 0.2) : nil) { picture = image }
    }

    private func page() -> BrowserPage? {
        model.pages.residentPage(
            matching: .init(tabID: entry.tab.id, spaceID: entry.space.id, profileID: entry.space.profileID))
    }
}

/// A page's picture growing from its card to the page's place, as Safari opens a tab from its overview.
struct OrbitOpeningPicture: View {
    // MARK: - Types

    struct Source: Equatable {
        let id = UUID()
        let image: NSImage
        /// Where the card is, in the window.
        let frame: CGRect
    }

    // MARK: - Variables

    let source: Source
    let done: () -> Void
    @State private var isOpen = false

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let place = proxy.frame(in: .global)
            let end = CGRect(origin: .zero, size: place.size)
            let frame = isOpen ? end : source.frame.offsetBy(dx: -place.minX, dy: -place.minY)
            Image(nsImage: source.image).resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: frame.width, height: frame.height, alignment: .top)
                .clipShape(.rect(cornerRadius: isOpen ? 0 : 10))
                .offset(x: frame.minX, y: frame.minY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(.spring(duration: 0.34, bounce: 0.08)) {
                isOpen = true
            } completion: {
                done()
            }
        }
    }
}
