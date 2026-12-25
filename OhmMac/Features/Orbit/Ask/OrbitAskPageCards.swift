import AppKit
import OhmCore
import SwiftUI

/// Column of pages and apps a chat works in, newest first; the active one stays live while visible.
struct OrbitAskPageCards: View {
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
    static let width: CGFloat = 208

    /// Tabs `thread` opened or works in (excluding locked Spaces) interleaved with its apps, newest first.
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

    // MARK: - Variables

    let model: BrowserRootModel
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let items: [Item]
    let workingID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var agentTabCount: Int {
        items.count { if case .page(let page) = $0 { page.isAgents } else { false } }
    }

    private var worksInApp: Bool {
        items.contains { if case .app(let app) = $0 { app.phase == .working } else { false } }
    }

    // MARK: - Body

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                ForEach(items) { item in card(item).transition(OhmMotion.inPlaceTransition) }
                if !thread.isRunning, agentTabCount > 1 {
                    Button("Close All") { model.browser.closeAgentTabs(of: thread.id, keepingShown: false) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Close every tab this chat opened")
                        .accessibilityIdentifier("orbit-ask-close-agent-tabs")
                }
            }
            .padding(12)
            .animation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion), value: items.map(\.id))
        }
        .frame(width: Self.width)
        .accessibilityIdentifier("orbit-ask-pages")
    }

    @ViewBuilder
    private func card(_ item: Item) -> some View {
        switch item {
        case .page(let page):
            OrbitAskPageCard(
                model: model, thread: thread, page: page,
                isWorking: thread.isRunning && page.id == workingID && !worksInApp)
        case .app(let app): OrbitAskAppCard(app: app)
        case .remote(let surface): OrbitAskRemoteSurfaceCard(surface: surface, thread: thread, ask: ask)
        }
    }
}

private struct OrbitAskRemoteSurfaceCard: View {
    let surface: AskRemoteSurface
    let thread: BrowserAskThread
    let ask: AskSessionStore

    private var canClose: Bool { surface.isAgentTab || surface.kind == .app }
    private var closeLabel: LocalizedStringKey {
        if surface.kind == .app { "Stop Using \(surface.title)" } else { "Close Tab" }
    }

    var body: some View {
        OrbitAskCard(
            title: surface.title, openLabel: "Open \(surface.title)",
            close: canClose ? (closeLabel, { closeSurface() }) : nil, open: { openSurface() }
        ) {
            OrbitAskRemotePicture(surface: surface, symbolSize: 24)
                .frame(width: OrbitAskPageCards.width - 24, height: 115)
        } icon: {
            if surface.isWorking {
                OrbitQuietProgressRing(size: 12)
            } else {
                Image(systemName: surface.kind == .app ? "macwindow" : "globe").font(.system(size: 12))
            }
        }
        .contextMenu {
            Group {
                Button("Open Live Page", systemImage: "macwindow") { openSurface() }
                if canClose {
                    Divider()
                    Button(closeLabel, systemImage: "xmark") { closeSurface() }
                }
            }.labelStyle(.titleAndIcon)
        }
        .accessibilityIdentifier("orbit-ask-remote-surface-card")
    }

    private func openSurface() { ask.openRemoteTakeover(for: surface, in: thread) }
    private func closeSurface() {
        guard let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID else { return }
        Task {
            await ask.takeover.closeSurface(surface.id, in: thread.id, remoteSessionID: sessionID, hostDeviceID: hostID)
        }
    }
}

private struct OrbitAskRemotePicture: View {
    // MARK: - Static Variables

    private static let previewCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    // MARK: - Variables

    let surface: AskRemoteSurface
    let symbolSize: CGFloat
    @State private var picture: CGImage?

    // MARK: - Body

    var body: some View {
        let key = surface.previewJPEG.flatMap { data in
            data.isEmpty ? nil : Self.previewCacheKey(surfaceID: surface.id, data: data)
        }
        let shown = key.flatMap { Self.previewCache.object(forKey: $0) ?? picture }
        Color.clear
            .overlay(alignment: shown == nil ? .center : .top) {
                if let shown {
                    Image(decorative: shown, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: surface.kind == .app ? "macwindow" : "globe")
                        .font(.system(size: symbolSize)).foregroundStyle(.secondary).opacity(0.55)
                }
            }
            .task(id: key) {
                guard let key, let data = surface.previewJPEG, !data.isEmpty else {
                    picture = nil
                    return
                }
                if let cached = Self.previewCache.object(forKey: key) {
                    picture = cached
                    return
                }
                let decoded = await Task.detached(priority: .utility) {
                    AskTakeoverDecoder.decodeJPEG(data)
                }.value
                guard !Task.isCancelled else { return }
                if let decoded {
                    let cost = max(data.count, decoded.bytesPerRow * decoded.height)
                    Self.previewCache.setObject(decoded, forKey: key, cost: cost)
                }
                picture = decoded
            }
    }

    // MARK: - Actions

    private static func previewCacheKey(surfaceID: UUID, data: Data) -> NSString {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        data.withUnsafeBytes { buffer in
            let count = buffer.count
            let step = max(1, count / 64)
            var index = 0
            while index < count {
                hash ^= UInt64(buffer[index])
                hash &*= prime
                index += step
            }
            if count > 1 {
                hash ^= UInt64(buffer[count - 1])
                hash &*= prime
            }
        }
        return "\(surfaceID.uuidString)-\(data.count)-\(String(hash, radix: 16))" as NSString
    }
}

private struct OrbitAskCard<Picture: View, Icon: View>: View {
    // MARK: - Variables

    let title: String
    let openLabel: LocalizedStringKey
    let close: (label: LocalizedStringKey, action: () -> Void)?
    let open: () -> Void
    @ViewBuilder let picture: Picture
    @ViewBuilder let icon: Icon

    @State private var isHovered = false
    private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    // MARK: - Body

    var body: some View {
        VStack(spacing: 7) {
            Button(action: open) {
                picture.background(.background).clipShape(shape)
                    .overlay { shape.strokeBorder(.primary.opacity(isHovered ? 0.2 : 0.1), lineWidth: 0.5) }
                    .shadow(color: .black.opacity(isHovered ? 0.16 : 0.09), radius: isHovered ? 9 : 6, y: 2)
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topLeading) {
                if let close {
                    Button(close.label, systemImage: "xmark", action: close.action)
                        .labelStyle(.iconOnly)
                        .buttonStyle(BrowserFieldButtonStyle(symbolSize: 10, size: CGSize(width: 22, height: 22)))
                        .background(.regularMaterial, in: .circle).padding(6).help(close.label)
                        .opacity(isHovered ? 1 : 0)
                }
            }
            HStack(spacing: 6) {
                icon
                Text(verbatim: title).font(.subheadline).lineLimit(1)
            }.foregroundStyle(.secondary)
        }
        .onHover { inside in withAnimation(OhmMotion.hoverFade) { isHovered = inside } }
        .accessibilityElement(children: .combine).accessibilityLabel(Text(openLabel))
        .accessibilityAction(.default, open)
        .accessibilityActions { if let close { Button(close.label, action: close.action) } }
    }
}

private struct OrbitAskPageCard: View {
    // MARK: - Variables

    let model: BrowserRootModel
    let thread: BrowserAskThread
    let page: OrbitAskPageCards.Page
    let isWorking: Bool
    @State private var picture: NSImage?

    // MARK: - Body

    var body: some View {
        let title = page.tab.shownTitle(in: model.browser.core.state)
        OrbitAskCard(
            title: title, openLabel: "Go to \(title)",
            close: page.isAgents ? ("Close Tab", { model.closeAgentTab(page.id, in: page.space) }) : nil,
            open: { page.open(in: model) }
        ) {
            OrbitAskPagePicture(
                picture: $picture, model: model, entry: (page.tab, page.space), isLive: isWorking,
                finishedSteps: isWorking ? thread.runningTurn?.steps.count { $0.isFinished } ?? 0 : 0
            ).frame(width: OrbitAskPageCards.width - 24, height: 115)
        } icon: {
            OrbitTabFaviconView(
                tab: page.tab, favicons: model.browser.core.state.favicons, size: 14, cornerRadius: 3,
                isLoading: isWorking)
        }
        .contextMenu { if page.isAgents { OrbitAgentTabMenu(tab: page.tab, space: page.space, model: model) } }
        .accessibilityIdentifier("orbit-ask-page-card")
    }
}

private struct OrbitAskAppCard: View {
    let app: OhmUsedApp

    private var closeLabel: LocalizedStringKey {
        if app.phase == .working { "Stop Using \(app.app.name)" } else { "Remove" }
    }

    var body: some View {
        OrbitAskCard(
            title: app.app.name, openLabel: "Go to \(app.app.name)",
            close: (closeLabel, { OhmUsedApps.shared.remove(app) }), open: app.open
        ) {
            OrbitAskAppPicture(app: app, room: CGSize(width: OrbitAskPageCards.width - 24, height: 176))
        } icon: {
            OrbitAskAppIcon(app: app, size: 16)
        }
        .contextMenu {
            Group {
                Button("Show \(app.app.name)", systemImage: "macwindow", action: app.open)
                Button(closeLabel, systemImage: app.phase == .working ? "stop.circle" : "xmark") {
                    OhmUsedApps.shared.remove(app)
                }
            }.labelStyle(.titleAndIcon)
        }
        .accessibilityIdentifier("orbit-ask-app-card")
    }
}

private struct OrbitAskAppIcon: View {
    let app: OhmUsedApp
    let size: CGFloat

    var body: some View {
        if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: size, height: size) }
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
            } else {
                OrbitAskAppIcon(app: app, size: 32).opacity(0.6).frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private var title: String {
        switch item {
        case .page(let page): page.tab.shownTitle(in: model.browser.core.state)
        case .app(let app): app.app.name
        case .remote(let surface): surface.title
        }
    }

    // MARK: - Body

    var body: some View {
        Button(action: open) {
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
                        OrbitAskRemotePicture(surface: surface, symbolSize: 13).frame(width: 84, height: 52)
                    }
                }
                .background(.background).clipShape(.rect(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                switch item {
                case .page(let page):
                    OrbitTabFaviconView(
                        tab: page.tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 3)
                case .app(let app): OrbitAskAppIcon(app: app, size: 18)
                case .remote(let surface):
                    Image(systemName: surface.kind == .app ? "macwindow" : "globe")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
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

    // MARK: - Actions

    private func open() {
        switch item {
        case .page(let page): page.open(in: model)
        case .app(let app): app.open()
        case .remote(let surface): ask.openRemoteTakeover(for: surface, in: thread)
        }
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
        .task(id: finishedSteps) { if isLive, finishedSteps > 0 { await look() } }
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
        guard let page = page(), !model.spaceAccess.isLocked(entry.space),
            let image = await page.coveredPicture(width: width),
            !Task.isCancelled, !model.spaceAccess.isLocked(entry.space)
        else { return }
        withAnimation(picture == nil ? OhmMotion.hoverFade : nil) { picture = image }
    }

    private func page() -> BrowserPage? {
        model.pages.residentPage(
            matching: .init(tabID: entry.tab.id, spaceID: entry.space.id, profileID: entry.space.profileID))
    }
}
