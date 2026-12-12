import AppKit
import Observation

/// The application's Dock tile, which the shell owns for either product: the
/// app icon the person picked, and while downloads are in progress, how many
/// and how far along. The engine that owns the process draws nothing there.
///
/// The icon choice is kept in `defaults`, where the Dock tile plug-in reads it
/// while the app is not running and draws it the same way. Clear and Tinted
/// icons belong to Icon Services: passing their rasterized preview back would
/// lose the Dock's native resolution and treatment, so the tile then draws
/// nothing of its own and shows only the count of downloads.
@MainActor
final class BrowserMacDockTile {
    // MARK: - Static Variables

    /// The application's one Dock tile.
    static let shared = BrowserMacDockTile()

    private static let systemDockIdentifier = "com.apple.dock"
    private static let systemDockPath = "/System/Library/CoreServices/Dock.app"

    // MARK: - Types

    /// What the tile shows, which it redraws only when it changes.
    private struct Face: Equatable {
        let drawsIcon: Bool
        let badge: String?
        let progress: Double?
    }

    // MARK: - Variables

    /// Where the icon choice is kept. A composition whose Dock plug-in reads
    /// another domain names it before the tile starts.
    var defaults = UserDefaults.standard
    private let view = BrowserMacDockTileView()
    /// The read model whose downloads the tile shows.
    private weak var state: CoreState?
    private var appearanceObserver: BrowserMacAppIconAppearanceObserver?
    /// The face as last drawn.
    private var face: Face?
    /// Whether Ohm draws its own icon, a palette's or its own kept light or
    /// dark, rather than leaving it to Icon Services.
    private var drawsOwnIcon = false

    // MARK: - Initializers

    private init() {}

    // MARK: - Actions - Starting

    /// Draws the picked icon, and from now on again whenever the choice, the
    /// system's appearance or `core`'s downloads change.
    func start(following core: OhmKernel) {
        guard state == nil else { return }
        state = core.state
        appearanceObserver = BrowserMacAppIconAppearanceObserver { [weak self] in self?.refreshIcon() }
        refreshIcon()
        followDownloads()
    }

    // MARK: - Actions - Icon

    /// Picks the palette icon `name`, or Ohm's own icon for an empty name,
    /// and tells the Dock tile plug-in. False when there is no such icon.
    @discardableResult
    func select(_ name: String) -> Bool {
        guard name.isEmpty || BrowserMacAppIconAssets.image(named: name, in: .main, defaults: defaults) != nil else {
            return false
        }
        defaults.set(name, forKey: BrowserMacAppIconAssets.preferenceKey)
        announce()
        return true
    }

    /// Picks Ohm's own icon again and forgets the custom icon's colors, so
    /// a later custom icon starts from Ohm's own banners. The choice goes
    /// first, so a reset cut short never leaves the custom icon picked
    /// without its colors.
    func resetIcon() {
        select("")
        BrowserMacCustomAppIcon.forget(in: defaults)
    }

    /// Keeps every icon to `appearance`, or lets it follow the system's, and
    /// tells the Dock tile plug-in.
    func keep(_ appearance: BrowserAppearanceMode) {
        defaults.set(appearance.name, forKey: BrowserMacAppIconAssets.appearancePreferenceKey)
        announce()
    }

    /// Keeps `icon`'s colors and picks the custom icon, which the Dock and
    /// the Dock tile plug-in draw from them. False when it can't be drawn.
    @discardableResult
    func wear(_ icon: BrowserMacCustomAppIcon) -> Bool {
        icon.store(in: defaults)
        return select(BrowserMacCustomAppIcon.name)
    }

    /// Lets launchd relaunch the system Dock so it loads the installed plug-in.
    func refreshDock() {
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: Self.systemDockIdentifier)
            .first { $0.bundleURL?.path == Self.systemDockPath }
        _ = dock?.forceTerminate()
    }

    /// Redraws the icon from the choice just kept, and tells the Dock tile
    /// plug-in, which reads it from the same defaults.
    private func announce() {
        defaults.synchronize()
        refreshIcon()
        let domain =
            Bundle.main.object(forInfoDictionaryKey: BrowserMacAppIconAssets.preferenceDomainKey) as? String
            ?? Bundle.main.bundleIdentifier
        DistributedNotificationCenter.default().postNotificationName(
            BrowserMacAppIconAssets.changedNotification, object: domain, userInfo: nil, deliverImmediately: true)
    }

    /// Makes the picked icon the application's, which the About panel and
    /// notifications show too, and redraws the tile.
    private func refreshIcon() {
        let name = defaults.string(forKey: BrowserMacAppIconAssets.preferenceKey) ?? ""
        let image =
            BrowserMacAppIconAssets.usesSystemAppearance
            ? nil : BrowserMacAppIconAssets.image(named: name, in: .main, defaults: defaults)
        drawsOwnIcon = image != nil
        NSApp.applicationIconImage = image
        view.image = NSApp.applicationIconImage
        face = nil
        redraw()
    }

    // MARK: - Actions - Downloads

    /// Redraws the tile now and whenever the downloads change.
    private func followDownloads() {
        withObservationTracking {
            redraw()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followDownloads() }
        }
    }

    /// Draws the downloads in progress: their count as the badge, and a bar
    /// for how far along they are once every one knows its size. The tile
    /// draws the icon itself only when it draws its own icon or a bar to show,
    /// and takes the tile back if anything else drew there.
    private func redraw() {
        let live = state?.downloads.filter(\.phase.isLive) ?? []
        let systemRendered = BrowserMacAppIconAssets.usesSystemAppearance
        let progress = systemRendered ? nil : live.notificationProgress
        let next = Face(
            drawsIcon: !systemRendered && (drawsOwnIcon || progress != nil),
            badge: live.isEmpty ? nil : live.count.formatted(), progress: progress)
        let tile = NSApp.dockTile
        let ownsTile = next.drawsIcon ? tile.contentView === view : tile.contentView == nil
        guard next != face || !ownsTile else { return }
        face = next
        view.frame = NSRect(origin: .zero, size: tile.size)
        view.progress = next.progress
        tile.contentView = next.drawsIcon ? view : nil
        tile.badgeLabel = next.badge
        tile.display()
    }
}
