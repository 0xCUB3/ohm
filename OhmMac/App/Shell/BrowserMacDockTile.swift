import AppKit
import Observation

/// The application's Dock tile, which the shell owns for either product: the
/// app icon the person picked, and while downloads are in progress, how many
/// and how far along. The engine that owns the process draws nothing there.
///
/// The Dock tile plug-in draws the icon the same way while the app is not
/// running. Clear and Tinted icons belong to Icon Services: passing their
/// rasterized preview back would lose the Dock's native resolution and
/// treatment, so the tile then draws nothing of its own.
@MainActor
final class BrowserMacDockTile {
    // MARK: - Static Variables

    /// The application's one Dock tile.
    static let shared = BrowserMacDockTile()

    // MARK: - Types

    /// What the tile shows, which it redraws only when it changes.
    private struct Face: Equatable {
        let drawsIcon: Bool
        let badge: String?
        let progress: Double?
    }

    // MARK: - Variables

    private let view = BrowserMacDockTileView()
    /// The read model whose downloads the tile shows.
    private weak var state: CoreState?
    private var appearanceObserver: BrowserMacAppIconAppearanceObserver?
    /// The face as last drawn.
    private var face: Face?
    /// Whether Ohm draws its icon, rather than leaving it to Icon Services.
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
        // The Dock shows the picked icon already, so drawing it here waits until the first window is up.
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            followIcon()
            followDownloads()
        }
    }

    // MARK: - Actions - Icon

    /// Draws the icon now and whenever the person picks another background,
    /// which the Dock tile plug-in then reads from the same defaults.
    private func followIcon() {
        refreshIcon()
        withObservationTracking {
            _ = BrowserDeviceAppearanceStore.shared.iconBackground
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.followIcon()
                let domain =
                    Bundle.main.object(forInfoDictionaryKey: BrowserMacAppIconAssets.preferenceDomainKey) as? String
                    ?? Bundle.main.bundleIdentifier
                DistributedNotificationCenter.default().postNotificationName(
                    BrowserMacAppIconAssets.changedNotification, object: domain, userInfo: nil,
                    deliverImmediately: true)
            }
        }
    }

    /// Makes the picked icon the application's, which the About panel and
    /// notifications show too, and redraws the tile.
    private func refreshIcon() {
        let image = BrowserMacAppIconAssets.image(
            on: BrowserDeviceAppearanceStore.shared.iconBackground, in: .main)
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
