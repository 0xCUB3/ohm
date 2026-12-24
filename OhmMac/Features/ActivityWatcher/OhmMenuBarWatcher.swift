import AppKit
import Foundation
import OhmMemory

/// Opt-in, 100% event-driven macOS menu bar watcher for Ohm's Persistent Activity Timeline.
///
/// Stays completely idle (no `NSStatusItem`, no workspace observers, no SQLite opens) until the person opts in.
/// When active, observes app switches after a short settle delay, enforces `ActivityWatcherGate` before every
/// capture, scrubs all secrets before touching SQLite, and retains zero image buffers in memory.
@MainActor
final class OhmMenuBarWatcher: NSObject {
    // MARK: - Static Variables

    static let shared = OhmMenuBarWatcher()
    private static let settleDelay: Duration = .milliseconds(2_500)

    // MARK: - Variables

    let store: ActivityMemoryStore

    /// Supplies live Private Space and Locked Space state from Ohm's active window before every capture.
    var browserPrivacyProvider: (@MainActor () -> (isPrivateSpace: Bool, isLockedSpace: Bool))?

    /// Opens Ohm Settings directly to the Ask & Memory pane when the person chooses "Settings…" from the menu.
    var onOpenSettings: (@MainActor () -> Void)?

    private let defaults: UserDefaults
    private var preferences: ActivityWatcherPreferences
    private var gate = ActivityWatcherGate()
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var pausedUntil: Date?
    private var pauseTimerTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var preferencesObserver: NSObjectProtocol?
    private var distributedPreferencesObserver: NSObjectProtocol?
    private var cachedObservationCount = 0
    private var isStarted = false

    private var isPaused: Bool { gate.paused }

    // MARK: - Initializers

    init(
        store: ActivityMemoryStore = .shared,
        defaults: UserDefaults = ActivityWatcherPreferences.sharedDefaults
    ) {
        self.store = store
        self.defaults = defaults
        preferences = ActivityWatcherPreferences.load(from: defaults)
        super.init()
        applyPreferencesToGate()
    }

    // MARK: - Actions - Lifecycle

    /// Begins observing preference changes and activates the menu bar item / workspace hooks if opted in.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        preferences = ActivityWatcherPreferences.load(from: defaults)
        applyPreferencesToGate()

        preferencesObserver = NotificationCenter.default.addObserver(
            forName: ActivityWatcherPreferences.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadPreferences()
            }
        }
        distributedPreferencesObserver = DistributedNotificationCenter.default().addObserver(
            forName: ActivityWatcherPreferences.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadPreferences()
            }
        }

        syncPresentationAndObservers()
    }

    /// Stops all observation, removes the menu bar item, and closes SQLite cleanly.
    func stop() {
        isStarted = false
        cancelAllTasks()
        removeSystemObservers()
        if let preferencesObserver {
            NotificationCenter.default.removeObserver(preferencesObserver)
            self.preferencesObserver = nil
        }
        if let distributedPreferencesObserver {
            DistributedNotificationCenter.default().removeObserver(distributedPreferencesObserver)
            self.distributedPreferencesObserver = nil
        }
        removeStatusItem()
        gate.closeStore()
        let store = store
        Task { await store.relieveMemoryPressure() }
    }

    /// Releases SQLite handles and cached statements under system memory pressure.
    func relieveMemoryPressure() async {
        gate.closeStore()
        await store.relieveMemoryPressure()
    }

    /// Updates Ohm's active Space privacy state immediately when the person switches spaces or windows.
    func updateBrowserPrivacyState(isPrivateSpace: Bool, isLockedSpace: Bool) {
        gate.updateEnvironment(
            screenLocked: gate.screenLocked,
            screenAsleep: gate.screenAsleep,
            isPrivateSpace: isPrivateSpace,
            isLockedSpace: isLockedSpace
        )
        if isPrivateSpace || isLockedSpace {
            settleTask?.cancel()
            settleTask = nil
            captureTask?.cancel()
            captureTask = nil
        }
        updateStatusIcon()
    }

    /// Reloads persisted preferences after Settings changes.
    func reloadPreferences() {
        let updated = ActivityWatcherPreferences.load(from: defaults)
        let wasEnabled = preferences.isEnabled
        preferences = updated
        if !updated.isEnabled {
            clearPauseTimer()
        }
        applyPreferencesToGate(paused: updated.isEnabled ? gate.paused : false)
        syncPresentationAndObservers()
        if !wasEnabled && updated.isEnabled {
            scheduleSettleCapture()
        }
    }

    // MARK: - Actions - Menu Bar

    private func syncPresentationAndObservers() {
        let shouldShowStatusItem = preferences.isEnabled || preferences.showsMenuBarItem
        if shouldShowStatusItem {
            installStatusItemIfNeeded()
            updateStatusIcon()
        } else {
            removeStatusItem()
        }

        if preferences.isEnabled {
            installSystemObserversIfNeeded()
        } else {
            cancelAllTasks()
            removeSystemObservers()
            gate.closeStore()
            let store = store
            Task { await store.relieveMemoryPressure() }
        }
    }

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        statusMenu = menu
        updateStatusIcon()
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
        statusMenu = nil
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let isEffectivelyActive =
            preferences.isEnabled
            && !gate.paused
            && !gate.screenLocked
            && !gate.screenAsleep
            && !gate.isPrivateSpace
            && !gate.isLockedSpace
        let symbolName = isEffectivelyActive ? "eye" : "eye.slash"
        let description =
            isEffectivelyActive
            ? String(localized: "Ohm Activity Watcher Active")
            : String(localized: "Ohm Activity Watcher Paused")
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
        image?.isTemplate = true
        button.image = image
        button.toolTip = statusHeadline
    }

    private var statusHeadline: String {
        if !preferences.isEnabled {
            return String(localized: "Activity Watcher — Off")
        }
        if gate.paused {
            if let pausedUntil {
                let formatted = pausedUntil.formatted(date: .omitted, time: .shortened)
                return String(localized: "Activity Watcher — Paused until \(formatted)")
            }
            return String(localized: "Activity Watcher — Paused")
        }
        if gate.isPrivateSpace {
            return String(localized: "Activity Watcher — Private Space")
        }
        if gate.isLockedSpace {
            return String(localized: "Activity Watcher — Locked Space")
        }
        return String(localized: "Activity Watcher — Active")
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = makeMenuItem(
            title: statusHeadline,
            symbol: (preferences.isEnabled && !gate.paused) ? "eye" : "eye.slash",
            action: nil
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        if preferences.isEnabled {
            menu.addItem(
                makeMenuItem(
                    title: isPaused ? String(localized: "Resume") : String(localized: "Pause"),
                    symbol: isPaused ? "play.circle" : "pause.circle",
                    action: #selector(togglePause)
                ))
            menu.addItem(
                makeMenuItem(
                    title: String(localized: "Pause for 15 Minutes"),
                    symbol: "clock",
                    action: #selector(pauseForFifteenMinutes)
                ))
            menu.addItem(
                makeMenuItem(
                    title: String(localized: "Pause for 1 Hour"),
                    symbol: "hourglass",
                    action: #selector(pauseForOneHour)
                ))
            menu.addItem(.separator())
            menu.addItem(
                makeMenuItem(
                    title: String(localized: "Capture Now"),
                    symbol: "camera.viewfinder",
                    action: #selector(captureNow)
                ))
        } else {
            menu.addItem(
                makeMenuItem(
                    title: String(localized: "Turn On Activity Watcher"),
                    symbol: "eye",
                    action: #selector(turnOn)
                ))
            menu.addItem(.separator())
        }

        let countTitle =
            cachedObservationCount == 1
            ? String(localized: "Recent Activity: 1 observation")
            : String(localized: "Recent Activity: \(cachedObservationCount) observations")
        let countItem = makeMenuItem(title: countTitle, symbol: "clock.arrow.circlepath", action: nil)
        countItem.isEnabled = false
        menu.addItem(countItem)

        let clearItem = makeMenuItem(
            title: String(localized: "Clear Recent Activity"),
            symbol: "trash",
            action: #selector(clearRecentActivity)
        )
        clearItem.isEnabled = cachedObservationCount > 0
        menu.addItem(clearItem)

        menu.addItem(.separator())

        menu.addItem(
            makeMenuItem(
                title: String(localized: "Settings…"),
                symbol: "gearshape",
                action: #selector(openSettings)
            ))

        if preferences.isEnabled || preferences.showsMenuBarItem {
            menu.addItem(
                makeMenuItem(
                    title: String(localized: "Turn Off"),
                    symbol: "power",
                    action: #selector(turnOff)
                ))
        }
    }

    private func makeMenuItem(title: String, symbol: String, action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = action == nil ? nil : self
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        item.image = image
        return item
    }

    // MARK: - Actions - Menu Handlers

    @objc private func turnOn() {
        preferences.isEnabled = true
        preferences.showsMenuBarItem = true
        preferences.save(to: defaults)
    }

    @objc private func togglePause() {
        clearPauseTimer()
        applyPreferencesToGate(paused: !gate.paused)
        if gate.paused {
            settleTask?.cancel()
            settleTask = nil
            captureTask?.cancel()
            captureTask = nil
        } else {
            scheduleSettleCapture()
        }
        updateStatusIcon()
    }

    @objc private func pauseForFifteenMinutes() {
        pause(for: .seconds(15 * 60))
    }

    @objc private func pauseForOneHour() {
        pause(for: .seconds(60 * 60))
    }

    @objc private func captureNow() {
        captureFrontmost()
    }

    @objc private func clearRecentActivity() {
        let store = store
        Task {
            _ = try? await store.clear()
            await MainActor.run {
                self.cachedObservationCount = 0
                NotificationCenter.default.post(
                    name: ActivityWatcherPreferences.historyDidChangeNotification, object: nil)
            }
        }
    }

    @objc private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        onOpenSettings?()
    }

    @objc private func turnOff() {
        clearPauseTimer()
        preferences.isEnabled = false
        preferences.showsMenuBarItem = false
        applyPreferencesToGate(paused: false)
        preferences.save(to: defaults)
    }

    private func pause(for duration: Duration) {
        clearPauseTimer()
        applyPreferencesToGate(paused: true)
        settleTask?.cancel()
        settleTask = nil
        captureTask?.cancel()
        captureTask = nil
        let seconds = Double(duration.components.seconds)
        pausedUntil = Date().addingTimeInterval(seconds)
        updateStatusIcon()
        pauseTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.pausedUntil = nil
            self.applyPreferencesToGate(paused: false)
            self.updateStatusIcon()
            self.scheduleSettleCapture()
        }
    }

    private func clearPauseTimer() {
        pauseTimerTask?.cancel()
        pauseTimerTask = nil
        pausedUntil = nil
    }

    // MARK: - Actions - System Observers

    private func installSystemObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let addWS: (Notification.Name, @escaping @MainActor () -> Void) -> NSObjectProtocol = { name, handler in
            ws.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in handler() }
            }
        }
        workspaceObservers = [
            addWS(NSWorkspace.didActivateApplicationNotification) { [weak self] in
                self?.scheduleSettleCapture()
            },
            addWS(NSWorkspace.screensDidSleepNotification) { [weak self] in
                self?.handleScreenChange(locked: self?.gate.screenLocked ?? false, asleep: true)
            },
            addWS(NSWorkspace.screensDidWakeNotification) { [weak self] in
                self?.handleScreenChange(locked: self?.gate.screenLocked ?? false, asleep: false)
            },
            addWS(NSWorkspace.sessionDidResignActiveNotification) { [weak self] in
                self?.handleScreenChange(locked: true, asleep: self?.gate.screenAsleep ?? false)
            },
            addWS(NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] in
                self?.handleScreenChange(locked: false, asleep: false)
            },
        ]

        let dist = DistributedNotificationCenter.default()
        let addDist: (String, @escaping @MainActor () -> Void) -> NSObjectProtocol = { name, handler in
            dist.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                Task { @MainActor in handler() }
            }
        }
        distributedObservers = [
            addDist("com.apple.screenIsLocked") { [weak self] in
                self?.handleScreenChange(locked: true, asleep: self?.gate.screenAsleep ?? false)
            },
            addDist("com.apple.screenIsUnlocked") { [weak self] in
                self?.handleScreenChange(locked: false, asleep: false)
            },
        ]
    }

    private func removeSystemObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { ws.removeObserver(observer) }
        workspaceObservers.removeAll()

        let dist = DistributedNotificationCenter.default()
        for observer in distributedObservers { dist.removeObserver(observer) }
        distributedObservers.removeAll()
    }

    private func handleScreenChange(locked: Bool, asleep: Bool) {
        gate.updateEnvironment(
            screenLocked: locked,
            screenAsleep: asleep,
            isPrivateSpace: gate.isPrivateSpace,
            isLockedSpace: gate.isLockedSpace
        )
        if locked || asleep {
            settleTask?.cancel()
            settleTask = nil
            captureTask?.cancel()
            captureTask = nil
        }
        updateStatusIcon()
    }

    // MARK: - Actions - Capture

    private func scheduleSettleCapture() {
        settleTask?.cancel()
        guard gate.enabled, !gate.paused, !gate.screenLocked, !gate.screenAsleep else { return }
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard let self, !Task.isCancelled else { return }
            self.captureFrontmost()
        }
    }

    private func captureFrontmost() {
        if let privacy = browserPrivacyProvider?() {
            gate.updateEnvironment(
                screenLocked: gate.screenLocked,
                screenAsleep: gate.screenAsleep,
                isPrivateSpace: privacy.isPrivateSpace,
                isLockedSpace: privacy.isLockedSpace
            )
        }
        updateStatusIcon()

        guard let metadata = ActivitySnapshotReader.readFrontmostMetadata() else { return }
        let excluded = ActivityWatcherExclusion.isExcluded(
            bundleID: metadata.bundleID,
            appName: metadata.appName,
            url: metadata.url,
            userExcludedBundleIDs: preferences.excludedApps,
            userExcludedDomains: preferences.excludedDomains
        )
        let secureInput = ActivitySnapshotReader.isSecureInputActive()
        let screenRecordingGranted = ActivitySnapshotReader.hasScreenRecordingPermission()

        guard
            gate.evaluateCapture(
                secureInputActive: secureInput,
                excluded: excluded,
                screenRecordingGranted: screenRecordingGranted
            )
        else {
            return
        }

        let allowScreenText = gate.lastScreenTextAllowed
        let retentionDays = preferences.retentionPeriod.days
        let store = store

        captureTask?.cancel()
        captureTask = Task(priority: .utility) { [weak self] in
            var ocrText = ""
            if allowScreenText, let windowID = metadata.windowID {
                ocrText = await ActivitySnapshotReader.recognizeWindowText(
                    windowID: windowID, pid: metadata.pid)
            }
            guard !Task.isCancelled else { return }

            // Re-verify privacy state on the main actor after OCR before writing anything to SQLite.
            let stillPermitted = await MainActor.run { () -> Bool in
                guard let self else { return false }
                if let privacy = self.browserPrivacyProvider?() {
                    self.gate.updateEnvironment(
                        screenLocked: self.gate.screenLocked,
                        screenAsleep: self.gate.screenAsleep,
                        isPrivateSpace: privacy.isPrivateSpace,
                        isLockedSpace: privacy.isLockedSpace
                    )
                }
                return self.gate.evaluateCapture(
                    secureInputActive: ActivitySnapshotReader.isSecureInputActive(),
                    excluded: excluded,
                    screenRecordingGranted: screenRecordingGranted
                )
            }
            guard stillPermitted, !Task.isCancelled else { return }

            let observation = ActivityObservation(
                timestamp: Date(),
                bundleID: metadata.bundleID,
                appName: metadata.appName,
                windowTitle: metadata.windowTitle,
                url: metadata.url,
                summaryText: ocrText
            )
            if (try? await store.record(observation, retentionDays: retentionDays)) != nil {
                await MainActor.run {
                    NotificationCenter.default.post(
                        name: ActivityWatcherPreferences.historyDidChangeNotification, object: nil)
                }
            }
        }
    }

    private func applyPreferencesToGate(paused: Bool? = nil) {
        gate.configure(
            enabled: preferences.isEnabled,
            paused: paused ?? gate.paused,
            screenTextEnabled: preferences.screenTextCaptureEnabled
        )
    }

    private func cancelAllTasks() {
        clearPauseTimer()
        settleTask?.cancel()
        settleTask = nil
        captureTask?.cancel()
        captureTask = nil
    }
}

// MARK: - NSMenuDelegate

extension OhmMenuBarWatcher: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        if let privacy = browserPrivacyProvider?() {
            gate.updateEnvironment(
                screenLocked: gate.screenLocked,
                screenAsleep: gate.screenAsleep,
                isPrivateSpace: privacy.isPrivateSpace,
                isLockedSpace: privacy.isLockedSpace
            )
        }
        rebuildMenu(menu)
        let store = store
        Task {
            let count = (try? await store.stats().rowCount) ?? 0
            await MainActor.run {
                self.cachedObservationCount = count
                if self.statusMenu === menu {
                    self.rebuildMenu(menu)
                }
            }
        }
    }
}
