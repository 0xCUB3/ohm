import AppKit
import OhmCore
import SwiftUI

/// The pages and apps a chat works in, which its previews show.
enum OrbitAskPageCards {
    // MARK: - Types

    @MainActor
    struct Page: Identifiable {
        let tab: TabStateModel
        let space: SpaceModel
        nonisolated var id: UUID { tab.id }
        var isAgents: Bool { tab.placement == .agent }

        func open(in model: BrowserRootModel) {
            if model.browser.shownSpace?.id != space.id { model.browser.selectSpace(space.id) }
            model.showAgentTab(id)
        }
    }

    @MainActor
    enum Item: Identifiable {
        case page(Page)
        case app(OhmUsedApp)
        case remote(AskRemoteSurface)

        nonisolated var id: String {
            switch self {
            case .page(let page): page.id.uuidString
            case .app(let app): app.id
            case .remote(let surface): "remote-\(surface.id.uuidString)"
            }
        }
    }

    // MARK: - Static Variables

    static let hiddenKey = "ohm.ask.pagesHidden"

    /// Tabs `thread` opened or works in (excluding locked Spaces) interleaved with its apps, newest first.
    @MainActor
    static func items(of thread: BrowserAskThread, workedTabIDs: [UUID], in model: BrowserRootModel) -> [Item] {
        guard !model.browser.isPrivateBrowsing else { return [] }
        let pages = model.browser.spaceModels.filter { !model.spaceAccess.isLocked($0) }.flatMap { space in
            space.tabs.models.filter { $0.agentID == thread.id || workedTabIDs.contains($0.id) }
                .map { Page(tab: $0, space: space) }
        }.reversed()
        var apps = OhmUsedApps.shared.apps(of: thread.id)[...]
        var items: [Item] = []
        for page in pages {
            while let app = apps.first, app.since >= page.tab.lastActivatedAt { items.append(.app(apps.removeFirst())) }
            items.append(.page(page))
        }
        return items + apps.map(Item.app)
    }

    /// Keep the most recent page above the composer between calls, unless it is already beside the chat.
    @MainActor
    static func compactItem(
        in items: [Item], for thread: BrowserAskThread, ask: AskSessionStore, model: BrowserRootModel
    ) -> Item? {
        guard thread.isRunning else { return nil }
        if thread.hostDeviceID != nil {
            return items.first { $0.isWorking(for: thread, in: ask) } ?? items.first
        }
        if let app = items.first(where: { if case .app(let app) = $0 { app.phase == .working } else { false } }) {
            return app
        }
        let recent = ask.previewTabIDs[thread.id]?.first
        let shown = model.browser.shownCards
        var fallback: Item?
        for item in items {
            guard case .page(let page) = item, !shown.contains(where: { $0.id == page.id }) else { continue }
            if item.isWorking(for: thread, in: ask) { return item }
            if page.id == recent { fallback = item }
        }
        return fallback
    }
}

/// Live view of the window Ask works in, falling back to its icon when capture is unavailable.
struct OrbitAskAppPicture: View {
    let app: OhmUsedApp
    let room: CGSize
    var pointerSize: CGFloat = 15

    var body: some View {
        let size = app.window?.bounds.size ?? CGSize(width: 16, height: 10)
        let scale = min(room.width / size.width, room.height / size.height)
        ZStack {
            if let picture = app.picture {
                Image(nsImage: picture).resizable().transition(.opacity)
            } else if let icon = app.icon {
                Image(nsImage: icon).resizable().frame(width: 32, height: 32).opacity(0.6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay { OhmAgentPointerView(mark: app.mark, size: pointerSize, stays: true) }
        .frame(width: size.width * scale, height: size.height * scale)
        .animation(OhmMotion.hoverFade, value: app.picture == nil)
        .task(id: Follow(window: app.window?.id, size: app.window?.bounds.size, phase: app.phase)) {
            await app.follow()
        }
    }

    private struct Follow: Equatable {
        let window: CGWindowID?
        let size: CGSize?
        let phase: OhmUsedApp.Phase
    }
}

/// Compact live card shown above the composer when the side column does not fit.
struct OrbitAskWorkingCard: View {
    // MARK: - Variables

    let model: BrowserRootModel
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let item: OrbitAskPageCards.Item
    var isWatched: Bool = true
    @State private var picture: CGImage?
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        let title = item.title(in: model)
        Button {
            item.open(for: thread, in: model, ask: ask)
        } label: {
            HStack(spacing: 10) {
                Group {
                    switch item {
                    case .page(let page):
                        OrbitAskPagePicture(
                            picture: $picture, model: model, entry: (page.tab, page.space), isWatched: isWatched,
                            room: CGSize(width: 84, height: 52), isLive: item.isWorking(for: thread, in: ask),
                            pointerSize: 11
                        ).frame(width: 84, height: 52)
                    case .app(let app):
                        OrbitAskAppPicture(app: app, room: CGSize(width: 84, height: 52), pointerSize: 11)
                    case .remote(let surface):
                        let size = surface.pictureSize(in: CGSize(width: 84, height: 52))
                        OrbitAskRemotePreviewImage(
                            surface: surface, symbolSize: 13, placeholderRingSize: 12, takeover: ask.takeover,
                            threadID: thread.id, hostDeviceID: thread.hostDeviceID,
                            remoteSessionID: thread.remoteSessionID, isWatched: isWatched
                        )
                        .frame(width: size.width, height: size.height)
                    }
                }
                .background(.background).clipShape(.rect(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                OrbitAgentPreviewIcon(item: item, model: model)
                Text(verbatim: title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(6)
            .background(.fill.quaternary.opacity(isHovered ? 1.6 : 1), in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(OhmMotion.hoverFade) { isHovered = inside } }
        .help("Go to \(title)").accessibilityLabel(Text("Go to \(title)"))
        .accessibilityIdentifier("orbit-ask-working-card")
    }
}

/// Event-driven redacted picture of a local page supplied by `OhmPagePreviewCoordinator`.
/// Takes zero captures when `isWatched` is false or while the page stands still.
struct OrbitAskPagePicture: View {
    // MARK: - Types

    private struct WatchKey: Equatable {
        let tabID: UUID
        /// Another one once the tab's page loads, or starts again.
        let pageID: UUID?
        let isWatched: Bool
        let isLocked: Bool
        let pixelWidth: Int
        let pixelHeight: Int
    }

    // MARK: - Variables

    @Binding var picture: CGImage?
    let model: BrowserRootModel
    let entry: (tab: TabStateModel, space: SpaceModel)
    let isWatched: Bool
    let room: CGSize
    let isLive: Bool
    var pointerSize: CGFloat = 15

    @Environment(\.displayScale) private var displayScale
    @State private var watchID = UUID()

    private var watchKey: WatchKey {
        let scale = max(1, displayScale)
        return WatchKey(
            tabID: entry.tab.id, pageID: page()?.enginePage.id, isWatched: isWatched,
            isLocked: model.spaceAccess.isLocked(entry.space),
            pixelWidth: max(64, Int((room.width * scale).rounded())),
            pixelHeight: max(64, Int((room.height * scale).rounded())))
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if let picture {
                Color.clear.overlay(alignment: .top) {
                    Image(decorative: picture, scale: max(1, displayScale))
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .overlay {
                            if isLive {
                                OhmAgentPointerView(
                                    mark: OhmPageMarks.shared.marks[entry.tab.id], size: pointerSize, stays: true)
                            }
                        }
                }.transition(.opacity)
            } else {
                OrbitTabFaviconView(
                    tab: entry.tab, favicons: model.browser.core.state.favicons, size: 28, cornerRadius: 6
                ).opacity(0.5).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: watchKey) {
            let key = watchKey
            guard key.isWatched, !key.isLocked, let targetPage = page(), !targetPage.isPrivateBrowsing else {
                OhmPagePreviewCoordinator.shared.unregisterLocal(watchID: watchID)
                if key.isLocked { picture = nil }
                return
            }
            let space = entry.space
            OhmPagePreviewCoordinator.shared.registerLocal(
                watchID: watchID, page: targetPage, pixelWidth: key.pixelWidth, pixelHeight: key.pixelHeight,
                isAllowed: { [model] in !model.spaceAccess.isLocked(space) && !model.browser.isPrivateBrowsing },
                deliver: { [self] image in
                    withAnimation(picture == nil ? OhmMotion.hoverFade : nil) { picture = image }
                })
        }
        .onDisappear {
            OhmPagePreviewCoordinator.shared.unregisterLocal(watchID: watchID)
        }
        .onChange(of: model.spaceAccess.isLocked(entry.space)) { _, isLocked in
            if isLocked {
                OhmPagePreviewCoordinator.shared.unregisterLocal(watchID: watchID)
                picture = nil
            }
        }
    }

    // MARK: - Actions

    private func page() -> BrowserPage? {
        model.pages.residentPage(
            matching: .init(tabID: entry.tab.id, spaceID: entry.space.id, profileID: entry.space.profileID))
    }
}
