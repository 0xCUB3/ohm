import Foundation
import Observation
import Sparkle

@MainActor
@Observable
final class BrowserSoftwareUpdateService {
    // MARK: - Types

    /// Where the next update stands.
    enum Status: Equatable {
        case idle
        case checking
        case upToDate(checkedAt: Date)
        case available(version: String, notesSummary: String?)
        /// `fraction` is nil while there is nothing to measure, as when the update unpacks.
        case downloading(version: String, fraction: Double?)
        /// Installs when Ohm quits, or at once with `restartToInstall()`.
        case readyToInstall(version: String)
        case failed(message: String)

        /// Whether the updater is busy, so another status is sure to follow.
        var isWorking: Bool {
            switch self {
            case .checking, .downloading: true
            case .idle, .upToDate, .available, .readyToInstall, .failed: false
            }
        }
    }

    /// The version and build number that order one copy of Ohm against another.
    struct Release: Equatable {
        // MARK: - Variables

        let version: String?
        let build: Int64?

        // MARK: - Initializers

        init(version: String?, build: String?) {
            let version = version?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.version = version?.isEmpty == true ? nil : version
            self.build = build.flatMap(Int64.init)
        }

        // MARK: - Actions - Ordering

        /// Whether an update may replace `running` with this release. An older version never may, whatever its build.
        func isNewer(than running: Self) -> Bool {
            if let build, let runningBuild = running.build {
                // The core refuses an equal shown version, so for a rebuild of one version it compares builds alone.
                let isRebuild = version == running.version
                let comparison = UpdateIsNewer(
                    platform: .desktop, runningBuild: runningBuild, runningVersion: isRebuild ? nil : running.version,
                    offeredBuild: build, offeredVersion: isRebuild ? nil : version)
                return (try? OhmKernel.answer(comparison)) == true
            }
            guard let version, let runningVersion = running.version else { return false }
            return version.compare(runningVersion, options: .numeric) == .orderedDescending
        }
    }

    /// Sparkle's own windows for what the person asked for, and only a status for what Ohm does by itself.
    @MainActor
    private final class GuardedSparkleUserDriver: SPUStandardUserDriver {
        // MARK: - Variables

        var statusDidChange: ((Status) -> Void)?
        /// Whether the person already chose to install, so the next offer needs no question.
        var installsNextOffer = false
        private let isAcceptableUpdate: (SUAppcastItem) -> Bool
        /// Installs the update that waits for Ohm to quit.
        private var restart: (() -> Void)?
        private var version = ""
        private var expectedLength: UInt64 = 0
        private var receivedLength: UInt64 = 0

        // MARK: - Initializers

        init(hostBundle: Bundle, isAcceptableUpdate: @escaping (SUAppcastItem) -> Bool) {
            self.isAcceptableUpdate = isAcceptableUpdate
            super.init(hostBundle: hostBundle, delegate: nil)
        }

        // MARK: - Actions - Checking

        override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
            guard !installsNextOffer else { return }
            super.showUserInitiatedUpdateCheck(cancellation: cancellation)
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
                installsNextOffer = false
                reply(.skip)
                return
            }
            version = appcastItem.shownVersion
            statusDidChange?(
                state.stage == .installing
                    ? .readyToInstall(version: version)
                    : .available(
                        version: version,
                        // Notes in HTML are for Sparkle's own window, which can draw them.
                        notesSummary: appcastItem.itemDescriptionFormat == "plain-text"
                            ? appcastItem.itemDescription : nil))
            guard state.userInitiated else {
                reply(.dismiss)
                return
            }
            let installs = installsNextOffer && !appcastItem.isInformationOnlyUpdate
            installsNextOffer = false
            if installs {
                reply(.install)
            } else {
                super.showUpdateFound(with: appcastItem, state: state, reply: reply)
            }
        }

        override func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
            installsNextOffer = false
            super.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
        }

        override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
            installsNextOffer = false
            super.showUpdaterError(error, acknowledgement: acknowledgement)
        }

        override func showUpdateInFocus() {
            let installs = installsNextOffer
            installsNextOffer = false
            if installs, let restart {
                restart()
            } else {
                super.showUpdateInFocus()
            }
        }

        // MARK: - Actions - Downloading

        override func showDownloadInitiated(cancellation: @escaping () -> Void) {
            (expectedLength, receivedLength) = (0, 0)
            statusDidChange?(.downloading(version: version, fraction: nil))
            super.showDownloadInitiated(cancellation: cancellation)
        }

        override func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
            expectedLength = expectedContentLength
            super.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
        }

        override func showDownloadDidReceiveData(ofLength length: UInt64) {
            receivedLength += length
            if expectedLength > 0 {
                let fraction = min(Double(receivedLength) / Double(expectedLength), 1)
                statusDidChange?(.downloading(version: version, fraction: fraction))
            }
            super.showDownloadDidReceiveData(ofLength: length)
        }

        override func showDownloadDidStartExtractingUpdate() {
            statusDidChange?(.downloading(version: version, fraction: nil))
            super.showDownloadDidStartExtractingUpdate()
        }

        // MARK: - Actions - Installing

        override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
            restart = { reply(.install) }
            statusDidChange?(.readyToInstall(version: version))
            super.showReady(toInstallAndRelaunch: reply)
        }

        override func showInstallingUpdate(
            withApplicationTerminated applicationTerminated: Bool,
            retryTerminatingApplication: @escaping () -> Void
        ) {
            restart = applicationTerminated ? nil : retryTerminatingApplication
            super.showInstallingUpdate(
                withApplicationTerminated: applicationTerminated,
                retryTerminatingApplication: retryTerminatingApplication)
        }

        override func dismissUpdateInstallation() {
            restart = nil
            super.dismissUpdateInstallation()
        }
    }

    @MainActor
    private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
        // MARK: - Static Variables

        private static let refusalDomain = "app.ohm.browser.software-update"

        // MARK: - Variables

        var channel: BrowserSoftwareUpdateChannel
        var checkDidStart: ((SPUUpdateCheck) -> Void)?
        var statusDidChange: ((Status) -> Void)?
        /// Hears how a check ended, with the status it ends in, or nil when it leaves things as they were.
        var updateCycleDidFinish: ((SPUUpdateCheck, Status?) -> Void)?
        private let feedURLOverride: URL?
        private let running: Release

        // MARK: - Initializers

        init(channel: BrowserSoftwareUpdateChannel, feedURLOverride: URL?) {
            self.channel = channel
            self.feedURLOverride = feedURLOverride
            running = Release(
                version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            super.init()
        }

        // MARK: - Actions - Feed

        func allowedChannels(for updater: SPUUpdater) -> Set<String> {
            channel.allowedSparkleChannels
        }

        func feedURLString(for updater: SPUUpdater) -> String? {
            feedURLOverride?.absoluteString ?? channel.customFeedURL?.absoluteString
        }

        // MARK: - Actions - Choosing

        /// Refuses cached updates older than the running build so Sparkle discards them
        /// instead of offering a downgrade.
        func updater(
            _ updater: SPUUpdater,
            shouldProceedWithUpdate updateItem: SUAppcastItem,
            updateCheck: SPUUpdateCheck
        ) throws {
            guard isNewerThanRunning(updateItem) else {
                throw NSError(
                    domain: Self.refusalDomain,
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Ohm \(updateItem.displayVersionString) is older than the running \(running.version ?? "build") and was discarded."
                    ]
                )
            }
        }

        func isNewerThanRunning(_ item: SUAppcastItem) -> Bool {
            Release(version: item.displayVersionString, build: item.versionString).isNewer(than: running)
        }

        // MARK: - Actions - Progress

        func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
            checkDidStart?(updateCheck)
        }

        func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
            statusDidChange?(.downloading(version: item.shownVersion, fraction: nil))
        }

        /// Leaves the install to Sparkle, which finishes it when Ohm quits and lets later checks run.
        func updater(
            _ updater: SPUUpdater,
            willInstallUpdateOnQuit item: SUAppcastItem,
            immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
        ) -> Bool {
            statusDidChange?(.readyToInstall(version: item.shownVersion))
            return false
        }

        func updater(
            _ updater: SPUUpdater,
            userDidMake choice: SPUUserUpdateChoice,
            forUpdate updateItem: SUAppcastItem,
            state: SPUUserUpdateState
        ) {
            if choice == .skip { statusDidChange?(.idle) }
        }

        func updater(
            _ updater: SPUUpdater,
            didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
            error: (any Error)?
        ) {
            updateCycleDidFinish?(updateCheck, error.flatMap { status(endingWith: $0 as NSError) })
        }

        private func status(endingWith error: NSError) -> Status? {
            if error.domain == Self.refusalDomain { return .upToDate(checkedAt: .now) }
            guard error.domain == SUSparkleErrorDomain, let code = SUError(rawValue: OSStatus(error.code)) else {
                return .failed(message: error.localizedDescription)
            }
            switch code {
            case .installationCanceledError, .installationAuthorizeLaterError: return nil
            case .noUpdateError:
                let reason = (error.userInfo[SPUNoUpdateFoundReasonKey] as? OSStatus)
                    .flatMap(SPUNoUpdateFoundReason.init)
                // A newer Ohm this Mac can't run is no reason to say it is up to date.
                switch reason {
                case .systemIsTooOld, .systemIsTooNew, .hardwareDoesNotSupportARM64:
                    return .failed(message: error.localizedRecoverySuggestion ?? error.localizedDescription)
                default: return .upToDate(checkedAt: .now)
                }
            default: return .failed(message: error.localizedDescription)
            }
        }
    }

    // MARK: - Static Variables

    static let channelPreferenceKey = "ohm.software-update.channel"

    // MARK: - Variables

    let offeredChannels: [BrowserSoftwareUpdateChannel]
    private(set) var isEnabled: Bool
    private(set) var startErrorDescription: String?
    private(set) var status = Status.idle
    var channel: BrowserSoftwareUpdateChannel {
        didSet {
            updaterDelegate.channel = channel
            preferences?.set(channel.name, forKey: Self.channelPreferenceKey)
            guard isEnabled else { return }
            userDriver.installsNextOffer = false
            // What the last channel offered says nothing of this one; an update under way or staged stays.
            switch status {
            case .upToDate, .available, .failed: show(.idle)
            case .idle, .checking, .downloading, .readyToInstall: break
            }
            refreshCoordinator.channelDidChange()
        }
    }

    @ObservationIgnored private let preferences: UserDefaults?
    @ObservationIgnored private let userDriver: GuardedSparkleUserDriver
    @ObservationIgnored private let updaterDelegate: UpdaterDelegate
    @ObservationIgnored private let updater: SPUUpdater
    @ObservationIgnored private let refreshCoordinator: BrowserSoftwareUpdateRefreshCoordinator
    @ObservationIgnored private var announcedNoticeKey: String?

    /// The last status the updater rested in, which a canceled check or download returns to.
    @ObservationIgnored private var restingStatus = Status.idle

    var automaticallyChecksForUpdates: Bool {
        get {
            access(keyPath: \.automaticallyChecksForUpdates)
            return updater.automaticallyChecksForUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyChecksForUpdates) {
                updater.automaticallyChecksForUpdates = newValue
            }
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        get {
            access(keyPath: \.automaticallyDownloadsUpdates)
            return updater.automaticallyDownloadsUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyDownloadsUpdates) {
                updater.automaticallyDownloadsUpdates = newValue
            }
        }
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
        if selection?.forgetsSaved == true {
            preferences?.removeObject(forKey: Self.channelPreferenceKey)
        }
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
        userDriver.statusDidChange = { [weak self] in self?.show($0) }
        updaterDelegate.statusDidChange = { [weak self] in self?.show($0) }
        updaterDelegate.checkDidStart = { [weak self] in self?.checkDidStart($0) }
        updaterDelegate.updateCycleDidFinish = { [weak self] in self?.checkDidFinish($0, endingIn: $1) }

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

    private func checkDidStart(_ check: SPUUpdateCheck) {
        switch status {
        case .readyToInstall: return
        case .available where check != .updates: return
        default: show(.checking)
        }
    }

    private func checkDidFinish(_ check: SPUUpdateCheck, endingIn ending: Status?) {
        switch (status, ending) {
        // A background check that fails takes no offer away.
        case (.available, .failed) where check != .updates: break
        case (_, let ending?): show(ending)
        case (_, nil): if status.isWorking { show(restingStatus) }
        }
        refreshCoordinator.updateCycleDidFinish()
    }

    private func show(_ status: Status) {
        if !status.isWorking { restingStatus = status }
        self.status = status
    }

    // MARK: - Actions - Indicator

    /// Whether the window chrome should show the subtle update button.
    var showsIndicator: Bool {
        guard isEnabled else { return false }
        switch status {
        case .available, .downloading, .readyToInstall: return true
        case .idle, .checking, .upToDate, .failed: return false
        }
    }

    /// Consumes a one-time gentle top-of-window notice message when a new update becomes available or ready.
    func consumePendingUpdateNotice() -> String? {
        guard isEnabled else { return nil }
        let key: String
        let message: String
        switch status {
        case .available(let version, _):
            key = "available:\(version)"
            message = String(localized: "Ohm \(version) is available")
        case .readyToInstall(let version):
            key = "ready:\(version)"
            message = String(localized: "Ohm \(version) is ready to install")
        case .idle, .checking, .upToDate, .downloading, .failed:
            return nil
        }
        guard announcedNoticeKey != key else { return nil }
        announcedNoticeKey = key
        return message
    }

    // MARK: - Actions - Installing

    /// Downloads and installs the update on offer, without asking again whether to.
    func installAvailableUpdate() {
        guard isEnabled, case .available = status else { return }
        installNextOffer()
    }

    /// Quits Ohm, installs the staged update and opens Ohm again.
    func restartToInstall() {
        guard isEnabled, case .readyToInstall = status else { return }
        installNextOffer()
    }

    /// Sparkle takes an install up again only through a check, which finds what it staged.
    private func installNextOffer() {
        userDriver.installsNextOffer = true
        refreshCoordinator.checkForUpdates()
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
}

extension SUAppcastItem {
    // MARK: - Variables

    /// The version with its build, since most updates change only the build.
    fileprivate var shownVersion: String { "\(displayVersionString) (\(versionString))" }
}
