import Foundation
import Observation
import OhmCore
import OhmPageProbe
import SwiftUI

/// What Ohm already knows of the sites replies link to: their icons, from open tabs and what it kept of others, and
/// what a page is called. It never asks a site for anything, since a model's link isn't the person's visit.
@MainActor
@Observable
final class OrbitAskSites {
    // MARK: - Static Variables

    private static let iconLimit = 256
    private static let nameLimit = 512

    // MARK: - Variables

    /// The icon of each site looked for, by host, and nil for one Ohm has none of.
    @ObservationIgnored private var _icons: [String: FaviconAssets.Image?] = [:]
    var icons: [String: FaviconAssets.Image?] {
        _ = iconRevision
        return _icons
    }
    /// Bumps only when a real site icon arrives or goes, so prose blocks only rebuild when a mark of theirs changes.
    private(set) var iconRevision = 0
    @ObservationIgnored private weak var core: OhmKernel?
    @ObservationIgnored private let isLocked: (SpaceModel) -> Bool
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var wanted: Set<String> = []
    @ObservationIgnored private var search: Task<Void, Never>?
    /// What each bare address was called when it first showed, so its words never change under the person.
    @ObservationIgnored private var names: [String: String] = [:]

    // MARK: - Initializers

    init(core: OhmKernel, isLocked: @escaping (SpaceModel) -> Bool) {
        self.core = core
        self.isLocked = isLocked
        folder = OhmLocalArchive<Data>("Ask", "Sites").cachesURL
    }

    // MARK: - Actions - Eviction

    /// Drops cached site icons and resolved page titles under memory pressure.
    func relieveMemoryPressure() {
        search?.cancel()
        search = nil
        wanted.removeAll()
        _icons.removeAll()
        iconRevision += 1
        names.removeAll()
    }

    /// Forgets every icon once a new `host` would be one too many, and has prose that shows one drop its mark.
    private func makeRoom(for host: String) {
        guard _icons[host] == nil, _icons.count >= Self.iconLimit else { return }
        if _icons.values.contains(where: { $0 != nil }) { iconRevision += 1 }
        _icons.removeAll()
    }

    // MARK: - Actions - Icons

    static func host(of url: URL) -> String? {
        guard url.webScheme != nil, let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Looks for the icon of `host` from now on.
    func want(_ host: String) {
        guard _icons[host].flatMap(\.self) == nil else { return }
        if let live = iconOfTab(for: host) {
            makeRoom(for: host)
            _icons[host] = .some(live)
            iconRevision += 1
            return
        }
        guard wanted.insert(host).inserted else { return }
        look()
    }

    /// Whether Ohm currently has a real cached favicon for `host` (never a placeholder globe).
    func hasIcon(for host: String) -> Bool {
        _icons[host].flatMap(\.self) != nil
    }

    private func look(after delay: Duration = .zero) {
        guard search == nil else { return }
        search = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self else { return }
            search = nil
            let found = withObservationTracking {
                iconsOfTabs()
            } onChange: { [weak self] in
                // A page that opens brings its icon a moment later, and a restart brings many.
                Task { @MainActor in self?.look(after: .milliseconds(400)) }
            }
            for host in wanted {
                let file = folder.appending(path: BrowserAskPageContext.fingerprint(of: host))
                if let icon = found[host] {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? icon.data.write(to: file)
                }
                var icon = found[host] ?? (try? Data(contentsOf: file)).map(FaviconAssets.Image.init)
                if icon == nil {
                    icon = await BrowserSiteIconStore.shared.keptIcon(of: host).map(FaviconAssets.Image.init)
                }
                if icon != nil { wanted.remove(host) }
                makeRoom(for: host)
                let hadRealIcon = _icons[host].flatMap(\.self) != nil
                if _icons[host] != .some(icon) {
                    _icons[host] = .some(icon)
                    if icon != nil, !hadRealIcon { iconRevision += 1 }
                }
            }
        }
    }

    /// The icon of `host` if an open tab in an unlocked Space already wears it.
    private func iconOfTab(for host: String) -> FaviconAssets.Image? {
        guard let core else { return nil }
        for tab in spaces.flatMap(\.tabs.models) {
            guard let tabHost = tab.url.flatMap(URL.init(string:)).flatMap(Self.host), tabHost == host else { continue }
            if let icon = core.state.favicons.icon(of: tab.id) { return icon }
        }
        return nil
    }

    /// The icons of the sites looked for that a tab of an open Space wears.
    private func iconsOfTabs() -> [String: FaviconAssets.Image] {
        guard let core, !wanted.isEmpty else { return [:] }
        var found: [String: FaviconAssets.Image] = [:]
        for tab in spaces.flatMap(\.tabs.models) {
            guard let host = tab.url.flatMap(URL.init(string:)).flatMap(Self.host), wanted.contains(host),
                found[host] == nil
            else { continue }
            found[host] = core.state.favicons.icon(of: tab.id)
        }
        return found
    }

    private var spaces: [SpaceModel] {
        core?.state.workspaces.values.filter { !$0.kind.isPrivate }.flatMap(\.spaces.models).filter { !isLocked($0) }
            ?? []
    }

    // MARK: - Actions - Pages

    /// Prepares an address leaving Ask prose through Super Copy.
    func linkToCopy(_ url: URL) -> BrowserCopiedLink? {
        core?.linkToCopy(url)
    }

    /// What the page at `url` was called when the person last saw it in Space `spaceID`.
    func title(of url: URL, in spaceID: UUID?) -> String? {
        guard let space = spaces.first(where: { $0.id == spaceID }) else { return nil }
        let address = Self.plain(url.absoluteString)
        let title =
            space.tabs.models.first { $0.url.map(Self.plain) == address }?.displayTitle
            ?? space.history.entries.first { Self.plain($0.url) == address }?.title
        return title.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `make()` the first time `url` shows in turn `turnID`, and the same from then on.
    fileprivate func name(of url: URL, in turnID: UUID, _ make: () -> String) -> String {
        let key = "\(turnID) \(url.absoluteString)"
        if let known = names[key] { return known }
        let name = make()
        if names.count >= Self.nameLimit { names.removeAll() }
        names[key] = name
        return name
    }

    /// `address` without what two addresses of one page may differ in.
    fileprivate static func plain(_ address: String) -> String {
        let page = String(address.prefix { $0 != "#" }).replacing(/^https?:\/\/(www\.)?/.ignoresCase(), with: "")
        return page.hasSuffix("/") ? String(page.dropLast()) : page
    }
}

/// How the links of one turn show.
struct OrbitAskLinks: Equatable {
    // MARK: - Types

    /// What the card over a link says.
    struct About: Equatable {
        var title: String
        /// The host and path.
        let place: String
        var excerpt: String?
    }

    // MARK: - Variables

    let sites: OrbitAskSites
    let ask: AskSessionStore
    let turn: BrowserAskTurn
    let threadID: UUID
    let spaceID: UUID?
    var workspacePath: String? = nil
    var isRemote: Bool = false
    var repository: ChatRepository?

    // MARK: - Actions

    static func == (one: Self, other: Self) -> Bool {
        one.turn.id == other.turn.id && one.turn.citedPage == other.turn.citedPage && one.spaceID == other.spaceID
            && one.workspacePath == other.workspacePath && one.isRemote == other.isRemote
            && one.repository == other.repository
    }

    /// The site whose icon goes before a link to `url`: only when Ohm has a real favicon for that site, and never for
    /// a place in the page the turn is about.
    @MainActor
    func site(of url: URL) -> String? {
        let page = turn.citedPage.flatMap { URL(string: $0.address) }
        if let page, PageReference(link: url, in: page)?.isPage(page) == true { return nil }
        guard let host = OrbitAskSites.host(of: url) else { return nil }
        sites.want(host)
        return sites.hasIcon(for: host) ? host : nil
    }

    /// What stands for an address nobody named: its page's title where Ohm knows it, else its site.
    @MainActor
    func name(of url: URL) -> String {
        sites.name(of: url, in: turn.id) {
            let title = title(of: url) ?? OrbitAskSites.host(of: url) ?? url.absoluteString
            return title.count > 60 ? title.prefix(59).trimmingCharacters(in: .whitespaces) + "…" : title
        }
    }

    @MainActor
    private func title(of url: URL) -> String? {
        let address = OrbitAskSites.plain(url.absoluteString)
        let read = turn.steps.lazy.compactMap(\.page).first { $0.address.map(OrbitAskSites.plain) == address }?.title
        return read.flatMap { $0.isEmpty ? nil : $0 } ?? sites.title(of: url, in: spaceID)
    }

    /// What Ohm has on the page at `url`, with what a search of this turn said of it.
    @MainActor
    func about(_ url: URL) async -> About {
        let address = OrbitAskSites.plain(url.absoluteString)
        var about = About(
            title: title(of: url) ?? "", place: address.removingPercentEncoding ?? address, excerpt: nil)
        for step in turn.steps where step.kind == .webSearch {
            guard
                let link = await ask.work(of: step, in: threadID)?.links.first(where: {
                    OrbitAskSites.plain($0.address) == address
                })
            else { continue }
            if about.title.isEmpty { about.title = link.title }
            about.excerpt = link.excerpt.flatMap { $0.isEmpty ? nil : $0 }
            break
        }
        return about
    }
}

extension AskSessionStore {
    func links(of turn: BrowserAskTurn, in thread: BrowserAskThread) -> OrbitAskLinks? {
        sites.map { sites in
            let folder = AskFolder(hostID: thread.hostDeviceID, path: thread.workspacePath)
            return OrbitAskLinks(
                sites: sites, ask: self, turn: turn, threadID: thread.id, spaceID: turn.spaceID ?? thread.spaceID,
                workspacePath: thread.workspacePath, isRemote: thread.hostDeviceID != nil,
                repository: entry(of: folder).webRepository)
        }
    }
}

extension EnvironmentValues {
    /// Nil where links are only links.
    @Entry var orbitAskLinks: OrbitAskLinks?
}

/// A site's icon as Ohm knows it, or a quiet globe.
struct OrbitAskLinkIcon: View {
    // MARK: - Variables

    let site: String
    let sites: OrbitAskSites
    let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        Group {
            if let icon = sites.icons[site].flatMap(\.self),
                let image = OrbitFaviconCache.shared.image(for: icon, targetPoints: size)
            {
                #if os(macOS)
                    let picture = Image(nsImage: image)
                #else
                    let picture = Image(uiImage: image)
                #endif
                picture
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .background { if colorScheme == .dark, OrbitFaviconCache.shared.isDarkMark(icon) { Color.white } }
                    .clipShape(.rect(cornerRadius: size / 5, style: .continuous))
            } else {
                Image(systemName: "globe").font(.system(size: size * 0.85)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
