import Foundation
import Observation
import Sparkle

@MainActor
@Observable
final class BrowserSoftwareUpdateService {
    // MARK: - Types

    @MainActor
    private final class GuardedSparkleUserDriver: SPUStandardUserDriver {
        private let isAcceptableUpdate: (SUAppcastItem) -> Bool

        init(hostBundle: Bundle, isAcceptableUpdate: @escaping (SUAppcastItem) -> Bool) {
            self.isAcceptableUpdate = isAcceptableUpdate
            super.init(hostBundle: hostBundle, delegate: nil)
        }

        override func showUpdateFound(
            with appcastItem: SUAppcastItem,
            state: SPUUserUpdateState,
            reply: @escaping (SPUUserUpdateChoice) -> Void
        ) {
            // Resumed updates bypass shouldProceedWithUpdate in SPUBasicUpdateDriver.m,
            // so guard against downgrades here too. Skip cancels staged installs and
            // clears stale downloads.
            guard isAcceptableUpdate(appcastItem) else {
                reply(.skip)
                return
            }
            guard state.userInitiated else {
                reply(.dismiss)
                return
            }
            super.showUpdateFound(with: appcastItem, state: state, reply: reply)
        }
    }

    @MainActor
    private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
        nonisolated static var bundleVersion: String? {
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        }

        var channel: BrowserSoftwareUpdateChannel
        var updateCycleDidFinish: (() -> Void)?
        private let feedURLOverride: URL?
        private let runningVersion: String?
        private let runningBuild: Int64?

        init(
            channel: BrowserSoftwareUpdateChannel,
            feedURLOverride: URL?,
            runningVersion: String? = UpdaterDelegate.bundleVersion,
            runningBuild: Int64? = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(
                Int64.init)
        ) {
            self.channel = channel
            self.feedURLOverride = feedURLOverride
            self.runningVersion = runningVersion
            self.runningBuild = runningBuild
            super.init()
        }

        func allowedChannels(for updater: SPUUpdater) -> Set<String> {
            channel.allowedSparkleChannels
        }

        func feedURLString(for updater: SPUUpdater) -> String? {
            feedURLOverride?.absoluteString ?? channel.customFeedURL?.absoluteString
        }

        func updater(
            _ updater: SPUUpdater,
            didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
            error: (any Error)?
        ) {
            updateCycleDidFinish?()
        }

        /// Refuses cached updates older than the running build so Sparkle discards them
        /// instead of offering a downgrade.
        func updater(
            _ updater: SPUUpdater,
            shouldProceedWithUpdate updateItem: SUAppcastItem,
            updateCheck: SPUUpdateCheck
        ) throws {
            guard isNewerThanRunning(updateItem) else {
                throw NSError(
                    domain: "app.ohm.browser.software-update",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Ohm \(updateItem.displayVersionString) is older than the running \(runningVersion ?? "build") and was discarded."
                    ]
                )
            }
        }

        func isNewerThanRunning(_ item: SUAppcastItem) -> Bool {
            if let runningBuild, let offeredBuild = Int64(item.versionString) {
                let comparison = UpdateIsNewer(
                    platform: .desktop, runningBuild: runningBuild, runningVersion: runningVersion,
                    offeredBuild: offeredBuild, offeredVersion: item.displayVersionString)
                guard (try? OhmKernel.answer(comparison)) == true else { return false }
            }
            let offered = item.displayVersionString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard
                !offered.isEmpty,
                let running = runningVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
                !running.isEmpty
            else { return true }
            return offered.compare(running, options: .numeric) == .orderedDescending
        }
    }

    // MARK: - Static Variables

    static let channelPreferenceKey = "ohm.software-update.channel"

    // MARK: - Variables

    let offeredChannels: [BrowserSoftwareUpdateChannel]
    private(set) var isEnabled: Bool
    private(set) var startErrorDescription: String?
    var channel: BrowserSoftwareUpdateChannel {
        didSet {
            updaterDelegate.channel = channel
            preferences?.set(channel.name, forKey: Self.channelPreferenceKey)
            guard isEnabled else { return }
            refreshCoordinator.channelDidChange()
        }
    }

    @ObservationIgnored private let preferences: UserDefaults?
    @ObservationIgnored private let userDriver: SPUStandardUserDriver
    @ObservationIgnored private let updaterDelegate: UpdaterDelegate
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
        let updaterDelegate = UpdaterDelegate(channel: channel, feedURLOverride: feedURLOverride)
        let userDriver = GuardedSparkleUserDriver(hostBundle: .main) { [weak updaterDelegate] item in
            updaterDelegate?.isNewerThanRunning(item) ?? false
        }
        let updater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: userDriver,
            delegate: updaterDelegate
        )
        let refreshCoordinator = BrowserSoftwareUpdateRefreshCoordinator(updater: updater)

        self.offeredChannels =
            selection?.offered.compactMap(BrowserSoftwareUpdateChannel.init) ?? [bundledDefaultChannel]
        self.isEnabled = isEnabled
        self.preferences = preferences
        self.channel = channel
        self.userDriver = userDriver
        self.updaterDelegate = updaterDelegate
        self.updater = updater
        self.refreshCoordinator = refreshCoordinator
        updaterDelegate.updateCycleDidFinish = { [weak refreshCoordinator] in
            refreshCoordinator?.updateCycleDidFinish()
        }

        guard isEnabled else { return }
        startUpdater()
    }

    // MARK: - Actions - Checking

    func checkForUpdates() {
        guard isEnabled else { return }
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
