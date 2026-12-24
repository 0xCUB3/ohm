import Foundation
import Sparkle

@MainActor
protocol BrowserSoftwareUpdateChecking: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var sessionInProgress: Bool { get }
    var canCheckForUpdates: Bool { get }
    var lastUpdateCheckDate: Date? { get }

    func checkForUpdates()
    func checkForUpdatesInBackground()
    func resetUpdateCycleAfterShortDelay()
}

extension SPUUpdater: BrowserSoftwareUpdateChecking {}

/// Keeps Ohm's refresh intent separate from Sparkle's download, validation,
/// and installation ownership. Sparkle remains the only component that selects,
/// verifies, downloads, resumes, skips, or installs an update.
@MainActor
final class BrowserSoftwareUpdateRefreshCoordinator {
    // MARK: - Static Variables

    static let minimumAutomaticCheckInterval: TimeInterval = 60 * 60

    // MARK: - Variables

    private let updater: any BrowserSoftwareUpdateChecking
    private var pendingCheck: BrowserSoftwareUpdateCheck?
    private var lastAutomaticRefreshRequestDate: Date?

    // MARK: - Initializers

    init(updater: any BrowserSoftwareUpdateChecking) {
        self.updater = updater
    }

    // MARK: - Actions

    func updaterDidStart(at date: Date = Date()) {
        requestAutomaticRefreshIfDue(at: date)
    }

    func applicationDidBecomeActive(at date: Date = Date()) {
        requestAutomaticRefreshIfDue(at: date)
    }

    func checkForUpdates() {
        _ = request(.userInitiated)
    }

    func channelDidChange() {
        updater.resetUpdateCycleAfterShortDelay()
        guard updater.sessionInProgress else { return }
        pendingCheck = updater.automaticallyChecksForUpdates ? .background : nil
    }

    func updateCycleDidFinish() {
        guard let pendingCheck else { return }
        self.pendingCheck = nil
        _ = start(pendingCheck)
    }

    private func requestAutomaticRefreshIfDue(at date: Date) {
        guard updater.automaticallyChecksForUpdates else { return }
        let mostRecentCheck = [
            updater.lastUpdateCheckDate,
            lastAutomaticRefreshRequestDate,
        ].compactMap { $0 }.max()
        if let mostRecentCheck {
            guard
                date.timeIntervalSince(mostRecentCheck)
                    >= Self.minimumAutomaticCheckInterval
            else { return }
        }

        guard request(.background) else { return }
        lastAutomaticRefreshRequestDate = date
    }

    @discardableResult
    private func request(_ check: BrowserSoftwareUpdateCheck) -> Bool {
        if updater.sessionInProgress, check.isUserInitiated, updater.canCheckForUpdates {
            pendingCheck = nil
            updater.checkForUpdates()
            return true
        }
        if let pendingCheck {
            if check.replaces(pendingCheck) {
                self.pendingCheck = check
            }
            return true
        }
        if updater.sessionInProgress {
            pendingCheck = check
            return false
        }

        return start(check)
    }

    private func start(_ check: BrowserSoftwareUpdateCheck) -> Bool {
        guard !updater.sessionInProgress, updater.canCheckForUpdates else {
            return false
        }
        check.start(on: updater)
        return true
    }
}
