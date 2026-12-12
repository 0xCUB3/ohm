import Foundation
import Observation
import Sparkle

@MainActor
@Observable
final class BrowserSoftwareUpdateService {
    // MARK: - Static Variables

    static let channelPreferenceKey = "ohm.software-update.channel"

    // MARK: - Variables

    let model: BrowserSoftwareUpdateModel
    let offeredChannels: [BrowserSoftwareUpdateChannel]
    private(set) var isEnabled: Bool
    private(set) var startErrorDescription: String?
    var channel: BrowserSoftwareUpdateChannel {
        didSet {
            userDriver.channel = channel
            preferences?.set(channel.name, forKey: Self.channelPreferenceKey)
            guard isEnabled else { return }
            refreshCoordinator.channelDidChange()
        }
    }

    @ObservationIgnored private let preferences: UserDefaults?
    @ObservationIgnored private let userDriver: BrowserSoftwareUpdateUserDriver
    @ObservationIgnored private let updater: SPUUpdater
    @ObservationIgnored private let refreshCoordinator: BrowserSoftwareUpdateRefreshCoordinator

    var automaticallyChecksForUpdates: Bool {
        updater.automaticallyChecksForUpdates
    }

    var automaticallyDownloadsUpdates: Bool {
        updater.automaticallyDownloadsUpdates
    }

    // MARK: - Initializers

    init(
        isEnabled: Bool,
        preferences: UserDefaults? = .standard,
        defaultChannel: BrowserSoftwareUpdateChannel? = nil,
        feedURLOverride: URL? = nil
    ) {
        let bundledDefaultChannel = defaultChannel ?? BrowserSoftwareUpdateChannel.bundled ?? .stable
        let selection = try? OhmKernel.answer(
            UpdateChannels(
                platform: .desktop,
                published: BrowserSoftwareUpdateChannel.all.map(\.channel),
                packaged: bundledDefaultChannel.channel,
                previouslyPackaged: nil,
                saved: UpdateChannel.named(preferences?.string(forKey: Self.channelPreferenceKey)),
                fallback: nil)
        )
        let channel = selection?.followed.flatMap(BrowserSoftwareUpdateChannel.init) ?? bundledDefaultChannel
        let model = BrowserSoftwareUpdateModel()
        let userDriver = BrowserSoftwareUpdateUserDriver(
            model: model,
            channel: channel,
            feedURLOverride: feedURLOverride
        )
        self.model = model
        offeredChannels = selection?.offered.compactMap(BrowserSoftwareUpdateChannel.init) ?? [bundledDefaultChannel]
        self.isEnabled = isEnabled
        self.preferences = preferences
        self.channel = channel
        self.userDriver = userDriver
        let updater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: userDriver,
            delegate: userDriver
        )
        let refreshCoordinator = BrowserSoftwareUpdateRefreshCoordinator(
            updater: updater,
            model: model
        )
        self.updater = updater
        self.refreshCoordinator = refreshCoordinator
        userDriver.updateCycleDidFinish = { [weak refreshCoordinator] in
            refreshCoordinator?.updateCycleDidFinish()
        }
        userDriver.updateWasFound = { [weak refreshCoordinator] in
            refreshCoordinator?.updateWasFound()
        }

        guard isEnabled else { return }
        startUpdater()
    }

    // MARK: - Actions - Checking

    /// A check the person asked for, which also brings back a card they hid.
    func checkForUpdates() {
        guard isEnabled else {
            model.presentError(
                message: "Update checks are disabled in this isolated Ohm session.",
                acknowledgement: {}
            )
            return
        }
        model.reveal()
        refreshCoordinator.checkForUpdates()
    }

    func applicationDidBecomeActive() {
        guard isEnabled else { return }
        refreshCoordinator.applicationDidBecomeActive()
    }

    // MARK: - Actions - Launch

    private func startUpdater() {
        do {
            try updater.start()
            startErrorDescription = nil
            refreshCoordinator.updaterDidStart()
        } catch {
            isEnabled = false
            startErrorDescription = error.localizedDescription
            model.presentError(
                message: "Ohm could not start software updates: \(error.localizedDescription)",
                acknowledgement: {}
            )
        }
    }

    // MARK: - Mutators

    func setAutomaticallyChecksForUpdates(_ isEnabled: Bool) {
        updater.automaticallyChecksForUpdates = isEnabled
    }

    func setAutomaticallyDownloadsUpdates(_ isEnabled: Bool) {
        updater.automaticallyDownloadsUpdates = isEnabled
    }
}
