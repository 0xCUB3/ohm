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
    @State private var picture: NSImage?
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
                            picture: $picture, model: model, entry: (page.tab, page.space), isLive: true, width: 400,
                            finishedSteps: thread.runningTurn?.steps.count { $0.isFinished } ?? 0, pointerSize: 11
                        ).frame(width: 84, height: 52)
                    case .app(let app):
                        OrbitAskAppPicture(app: app, room: CGSize(width: 84, height: 52), pointerSize: 11)
                    case .remote(let surface):
                        let size = surface.pictureSize(in: CGSize(width: 84, height: 52))
                        OrbitAskRemotePreviewImage(surface: surface, symbolSize: 13, placeholderRingSize: 12)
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

/// Periodically refreshed redacted picture of a page while it is live.
struct OrbitAskPagePicture: View {
    @Binding var picture: NSImage?
    let model: BrowserRootModel
    let entry: (tab: TabStateModel, space: SpaceModel)
    let isLive: Bool
    var width: CGFloat = 760
    var finishedSteps = 0
    var pointerSize: CGFloat = 15
    @State private var lastCaptureUptime: TimeInterval = 0

    private var isLoading: Bool { page()?.live.isLoading == true }

    var body: some View {
        ZStack {
            if let picture {
                Color.clear.overlay(alignment: .top) {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).overlay {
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
        .task(id: isLive) {
            repeat {
                await look()
                if isLive { try? await Task.sleep(for: .milliseconds(1_200)) }
            } while isLive && !Task.isCancelled
        }
        .task(id: finishedSteps) {
            guard isLive, finishedSteps > 0, ProcessInfo.processInfo.systemUptime - lastCaptureUptime >= 0.8 else {
                return
            }
            await look()
        }
        .task(id: isLoading) {
            guard isLive || picture == nil, !isLoading else { return }
            for wait in [0.3, 1.5] {
                try? await Task.sleep(for: .seconds(wait))
                if !Task.isCancelled, isLive || picture == nil { await look() }
            }
        }
        .onChange(of: model.spaceAccess.isLocked(entry.space)) { _, isLocked in if isLocked { picture = nil } }
    }

    private func look() async {
        guard let page = page(), !model.spaceAccess.isLocked(entry.space),
            let image = await page.coveredPicture(width: width),
            !Task.isCancelled, !model.spaceAccess.isLocked(entry.space)
        else { return }
        lastCaptureUptime = ProcessInfo.processInfo.systemUptime
        withAnimation(picture == nil ? OhmMotion.hoverFade : nil) { picture = image }
    }

    private func page() -> BrowserPage? {
        model.pages.residentPage(
            matching: .init(tabID: entry.tab.id, spaceID: entry.space.id, profileID: entry.space.profileID))
    }
}
