import AppKit
import OhmCore
import SwiftUI

/// The pages a chat works in, as small live cards in a column beside it, the newest first. A card goes to its tab,
/// and its close button closes it. The one Ask works in now is pictured over and over while the cards are on screen,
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
    static let width: CGFloat = 290
    private static let pictureSize = CGSize(width: 266, height: 166)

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
            VStack(spacing: 12) {
                ForEach(pages) { page in
                    card(page).transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if !thread.isRunning, pages.count(where: \.isAgents) > 1 {
                    Button("Close All") { model.browser.closeAgentTabs(of: thread.id, keepingShown: false) }
                        .buttonStyle(.borderless)
                        .help("Close every tab this chat opened")
                        .accessibilityIdentifier("orbit-ask-close-agent-tabs")
                }
            }
            .padding(12)
            .animation(OrbitTokens.tabMotion, value: pages.map(\.id))
        }
        .frame(width: Self.width)
        .accessibilityIdentifier("orbit-ask-pages")
    }

    // MARK: - Subviews

    private func card(_ page: Page) -> some View {
        let title = page.tab.shownTitle(in: model.browser.core.state)
        let isWorking = thread.isRunning && page.id == workingID
        return Button {
            if model.browser.shownSpace?.id != page.space.id { model.browser.selectSpace(page.space.id) }
            model.showAgentTab(page.id)
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    OrbitTabFaviconView(
                        tab: page.tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
                    Text(verbatim: title).lineLimit(1)
                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(.fill.secondary)
                OrbitAskPagePicture(
                    model: model, entry: (page.tab, page.space), isLive: isWorking,
                    finishedSteps: isWorking ? thread.runningTurn?.steps.count { $0.isFinished } ?? 0 : 0
                )
                .frame(width: Self.pictureSize.width, height: Self.pictureSize.height, alignment: .top)
            }
            .background(.background)
            .clipShape(.rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if page.isAgents {
                Button("Close Tab", systemImage: "xmark") { model.closeAgentTab(page.id, in: page.space) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(BrowserFieldButtonStyle(symbolSize: 11, size: CGSize(width: 22, height: 22)))
                    .padding(4)
                    .help("Close Tab")
            }
        }
        .contextMenu {
            if page.isAgents { OrbitAgentTabMenu(tab: page.tab, space: page.space, model: model) }
        }
        .help("Go to This Tab")
        .accessibilityLabel(Text("Go to \(title)"))
        .accessibilityIdentifier("orbit-ask-page-card")
    }
}

/// A page as it looks now, taken again every moment while it is live, without the secrets in it.
struct OrbitAskPagePicture: View {
    let model: BrowserRootModel
    let entry: (tab: TabStateModel, space: SpaceModel)
    let isLive: Bool
    /// How many points of the page's width it draws, which is enough to read where it's large.
    var width: CGFloat = 760
    /// What a step did shows as soon as it is done, not at the next look.
    var finishedSteps = 0

    /// The picture's shape: the page's own, once there is one.
    private var ratio: CGFloat { picture.map { $0.size.width / max(1, $0.size.height) } ?? 1.6 }

    @State private var picture: NSImage?

    var body: some View {
        ZStack {
            if let picture {
                Image(nsImage: picture).resizable()
            } else {
                Rectangle().fill(.fill.tertiary)
                    .overlay { OrbitQuietProgressRing(size: 18) }
            }
        }
        .aspectRatio(ratio, contentMode: .fit)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: isLive) {
            repeat {
                await look()
                if isLive { try? await Task.sleep(for: .milliseconds(1_200)) }
            } while isLive && !Task.isCancelled
        }
        .task(id: finishedSteps) {
            if isLive, finishedSteps > 0 { await look() }
        }
        .onChange(of: model.spaceAccess.isLocked(entry.space)) { _, isLocked in if isLocked { picture = nil } }
    }

    private func look() async {
        guard let page = page(), !model.spaceAccess.isLocked(entry.space) else { return }
        let image = await page.coveredPicture(width: width)
        guard !Task.isCancelled, !model.spaceAccess.isLocked(entry.space) else { return }
        if let image { picture = image }
    }

    private func page() -> BrowserPage? {
        model.pages.residentPage(
            matching: .init(tabID: entry.tab.id, spaceID: entry.space.id, profileID: entry.space.profileID))
    }
}
