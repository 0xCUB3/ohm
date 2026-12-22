import AppKit
import OhmCore
import SwiftUI

/// What Ask is doing in the browser, large enough to follow: a live picture of the page it works in, as wide as the
/// chat gives it, under the page's title and state, and the chat's other tabs beneath. A click on the picture goes to
/// the tab, and once the chat is done its tabs are kept or closed from here. The person folds it away with one click.
/// Pictures are taken only while the view is on screen, and only over and over while Ask works.
struct OrbitAskLiveView: View {
    // MARK: - Static Variables

    static let foldedKey = "ohm.ask.liveViewFolded"
    // MARK: - Variables

    let model: BrowserRootModel
    let thread: BrowserAskThread
    /// The tabs Ask worked in this session, the one it works in now first.
    let workedTabIDs: [UUID]
    let isCompact: Bool

    @AppStorage(OrbitAskLiveView.foldedKey) private var isFolded = false
    /// The tab the person picked to watch, until Ask moves on to one they haven't seen.
    @State private var pickedID: UUID?

    @MainActor
    private struct Entry: Identifiable {
        let tab: TabStateModel
        let space: SpaceModel
        nonisolated var id: UUID { tab.id }
        var isAgents: Bool { tab.placement == .agent }
    }

    /// The chat's own tabs and the person's it works in, wherever they are, without a locked Space's.
    private var entries: [Entry] {
        guard !model.browser.isPrivateBrowsing else { return [] }
        return model.browser.spaceModels.filter { !model.spaceAccess.isLocked($0) }.flatMap { space in
            space.tabs.models.compactMap { tab in
                tab.agentID == thread.id || workedTabIDs.contains(tab.id) ? Entry(tab: tab, space: space) : nil
            }
        }
    }

    // MARK: - Body

    var body: some View {
        let entries = entries
        let working = workedTabIDs.first { id in entries.contains { $0.id == id } }
        if let shown = entries.first(where: { $0.id == (pickedID ?? working) }) ?? entries.last {
            VStack(alignment: .leading, spacing: 8) {
                header(shown, all: entries)
                if !isFolded {
                    // Beside the page itself, its picture would only repeat it.
                    if !isCompact || model.browser.selectedTabID(in: shown.space.id) != shown.id { picture(of: shown) }
                    if entries.count > 1 { otherTabs(entries, shown: shown.id) }
                }
            }
            .padding(10)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onChange(of: working) { pickedID = nil }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("orbit-ask-live-view")
        }
    }

    // MARK: - Subviews

    private func header(_ entry: Entry, all entries: [Entry]) -> some View {
        HStack(spacing: 8) {
            OrbitTabFaviconView(tab: entry.tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: entry.tab.shownTitle(in: model.browser.core.state))
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(verbatim: status(of: entry))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if thread.isRunning { OrbitQuietProgressRing(size: 12) }
            Spacer(minLength: 4)
            if !thread.isRunning, entries.contains(where: \.isAgents) {
                Button("Close Tabs") { model.browser.closeAgentTabs(of: thread.id, keepingShown: false) }
                    .help("Close every tab this chat opened")
                    .accessibilityIdentifier("orbit-ask-close-agent-tabs")
            }
            Menu("Tab Actions", systemImage: "ellipsis") {
                Group {
                    if entry.isAgents {
                        OrbitAgentTabMenu(tab: entry.tab, space: entry.space, model: model)
                    } else {
                        Button("Show Tab", systemImage: "arrow.up.forward.square") { show(entry) }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .labelStyle(.iconOnly)
            .fixedSize()
            Button(isFolded ? "Show Page" : "Hide Page", systemImage: "chevron.up") {
                withAnimation(OrbitTokens.tabMotion) { isFolded.toggle() }
            }
            .labelStyle(.iconOnly)
            .rotationEffect(.degrees(isFolded ? 180 : 0))
            .help(isFolded ? "Show Page" : "Hide Page")
        }
        .buttonStyle(.borderless)
    }

    private func picture(of entry: Entry) -> some View {
        Button {
            show(entry)
        } label: {
            OrbitAskPagePicture(
                model: model, entry: (entry.tab, entry.space), isLive: thread.isRunning, isCompact: isCompact,
                maximumHeight: isCompact ? 240 : 420,
                finishedSteps: thread.runningTurn?.steps.count { $0.isFinished } ?? 0
            )
            .id(entry.id)
        }
        .buttonStyle(.plain)
        .help("Go to This Tab")
        .accessibilityLabel(Text("Go to \(entry.tab.shownTitle(in: model.browser.core.state))"))
        .accessibilityIdentifier("orbit-ask-live-picture")
    }

    private func otherTabs(_ entries: [Entry], shown: UUID) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(entries) { entry in
                    Button {
                        pickedID = entry.id
                    } label: {
                        HStack(spacing: 6) {
                            OrbitTabFaviconView(
                                tab: entry.tab, favicons: model.browser.core.state.favicons, size: 14, cornerRadius: 3)
                            Text(verbatim: entry.tab.shownTitle(in: model.browser.core.state))
                                .font(.subheadline)
                                .lineLimit(1)
                                .frame(maxWidth: 130, alignment: .leading)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .background(.primary.opacity(entry.id == shown ? 0.12 : 0.04), in: Capsule())
                    .contextMenu {
                        if entry.isAgents { OrbitAgentTabMenu(tab: entry.tab, space: entry.space, model: model) }
                    }
                    .accessibilityAddTraits(entry.id == shown ? .isSelected : [])
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    // MARK: - Actions

    private func status(of entry: Entry) -> String {
        let site = entry.tab.url.flatMap { URL(string: $0)?.host() } ?? ""
        let state =
            thread.pendingApproval != nil
            ? String(localized: "Waiting for you") : thread.isRunning ? String(localized: "Working") : ""
        return [state, site].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func show(_ entry: Entry) {
        if model.browser.shownSpace?.id != entry.space.id { model.browser.selectSpace(entry.space.id) }
        model.showAgentTab(entry.id)
    }
}

/// A page as it looks now, taken again every moment while it is live, without the secrets in it.
struct OrbitAskPagePicture: View {
    let model: BrowserRootModel
    let entry: (tab: TabStateModel, space: SpaceModel)
    let isLive: Bool
    /// Little room, so the picture shows the part of the page in use rather than all of it too small to read.
    let isCompact: Bool
    let maximumHeight: CGFloat
    /// What a step did shows as soon as it is done, not at the next look.
    var finishedSteps = 0

    private static let compactColumns = 640.0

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
        .frame(maxWidth: maximumHeight * ratio)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator, lineWidth: 0.5) }
        .frame(maxWidth: .infinity)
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
        let image = await page.coveredPicture(
            width: isCompact ? 760 : 1200, columns: isCompact ? Self.compactColumns : nil)
        guard !Task.isCancelled, !model.spaceAccess.isLocked(entry.space) else { return }
        if let image { picture = image }
    }

    private func page() -> BrowserPage? {
        model.pages.residentPage(
            matching: .init(tabID: entry.tab.id, spaceID: entry.space.id, profileID: entry.space.profileID))
    }
}
