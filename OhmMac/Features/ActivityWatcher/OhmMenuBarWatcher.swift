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
    private var systemObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var preferenceObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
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

        preferenceObservers = [
            observe(NotificationCenter.default, name: ActivityWatcherPreferences.didChangeNotification) { [weak self] in
                self?.reloadPreferences()
            },
            observe(DistributedNotificationCenter.default(), name: ActivityWatcherPreferences.didChangeNotification) {
                [weak self] in
                self?.reloadPreferences()
            },
        ]

        syncPresentationAndObservers()
    }

    /// Stops all observation, removes the menu bar item, and closes SQLite cleanly.
    func stop() {
        isStarted = false
        cancelAllTasks()
        removeObservers(&systemObservers)
        removeObservers(&preferenceObservers)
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
            cancelCaptureTasks()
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
            removeObservers(&systemObservers)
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

        addMenuItem(
            menu,
            title: statusHeadline,
            symbol: (preferences.isEnabled && !gate.paused) ? "eye" : "eye.slash",
            enabled: false
        )
        menu.addItem(.separator())

        if preferences.isEnabled {
            addMenuItem(
                menu,
                title: isPaused ? String(localized: "Resume") : String(localized: "Pause"),
                symbol: isPaused ? "play.circle" : "pause.circle",
                action: #selector(togglePause)
            )
            addMenuItem(
                menu, title: String(localized: "Pause for 15 Minutes"), symbol: "clock",
                action: #selector(pauseForFifteenMinutes))
            addMenuItem(
                menu, title: String(localized: "Pause for 1 Hour"), symbol: "hourglass",
                action: #selector(pauseForOneHour))
            menu.addItem(.separator())
            addMenuItem(
                menu, title: String(localized: "Capture Now"), symbol: "camera.viewfinder",
                action: #selector(captureNow))
        } else {
            addMenuItem(
                menu, title: String(localized: "Turn On Activity Watcher"), symbol: "eye",
                action: #selector(turnOn))
            menu.addItem(.separator())
        }

        let countTitle =
            cachedObservationCount == 1
            ? String(localized: "Recent Activity: 1 observation")
            : String(localized: "Recent Activity: \(cachedObservationCount) observations")
        addMenuItem(menu, title: countTitle, symbol: "clock.arrow.circlepath", enabled: false)
        addClearHistorySubmenu(menu, enabled: cachedObservationCount > 0)
        menu.addItem(.separator())
        addMenuItem(menu, title: String(localized: "Settings…"), symbol: "gearshape", action: #selector(openSettings))

        if preferences.isEnabled || preferences.showsMenuBarItem {
            addMenuItem(menu, title: String(localized: "Turn Off"), symbol: "power", action: #selector(turnOff))
        }
    }

    private func addClearHistorySubmenu(_ menu: NSMenu, enabled: Bool) {
        let submenu = NSMenu()
        addMenuItem(
            submenu, title: String(localized: "Last 10 Minutes"), symbol: "clock",
            action: #selector(clearLastTenMinutes))
        addMenuItem(
            submenu, title: String(localized: "Last Hour"), symbol: "hourglass",
            action: #selector(clearLastHour))
        addMenuItem(submenu, title: String(localized: "Today"), symbol: "calendar", action: #selector(clearToday))
        submenu.addItem(.separator())
        addMenuItem(
            submenu, title: String(localized: "All History"), symbol: "trash.fill",
            action: #selector(clearAllHistory))
        let parent = makeMenuItem(title: String(localized: "Clear History"), symbol: "trash", enabled: enabled)
        parent.submenu = enabled ? submenu : nil
        menu.addItem(parent)
    }

    private func addMenuItem(
        _ menu: NSMenu, title: String, symbol: String, action: Selector? = nil, enabled: Bool = true
    ) {
        menu.addItem(makeMenuItem(title: title, symbol: symbol, action: action, enabled: enabled))
    }

    private func makeMenuItem(
        title: String, symbol: String, action: Selector? = nil, enabled: Bool = true
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = action == nil ? nil : self
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        item.image = image
        item.isEnabled = enabled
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
            cancelCaptureTasks()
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

    @objc private func clearLastTenMinutes() { clearHistory(since: Date().addingTimeInterval(-10 * 60)) }
    @objc private func clearLastHour() { clearHistory(since: Date().addingTimeInterval(-60 * 60)) }
    @objc private func clearToday() { clearHistory(since: Calendar.current.startOfDay(for: Date())) }
    @objc private func clearAllHistory() { clearHistory(since: nil) }

    private func clearHistory(since cutoff: Date?) {
        let store = store
        Task {
            if let cutoff { _ = try? await store.clear(since: cutoff) } else { _ = try? await store.clear() }
            let remaining = cutoff == nil ? 0 : ((try? await store.stats().rowCount) ?? 0)
            await MainActor.run {
                self.cachedObservationCount = remaining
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
        cancelCaptureTasks()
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

    private func observe(
        _ center: NotificationCenter,
        name: Notification.Name,
        handler: @escaping @MainActor () -> Void
    ) -> (center: NotificationCenter, token: NSObjectProtocol) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor in handler() }
        }
        return (center, token)
    }

    private func removeObservers(_ observers: inout [(center: NotificationCenter, token: NSObjectProtocol)]) {
        for entry in observers { entry.center.removeObserver(entry.token) }
        observers.removeAll()
    }

    private func installSystemObserversIfNeeded() {
        guard systemObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let dist = DistributedNotificationCenter.default()
        systemObservers = [
            observe(ws, name: NSWorkspace.didActivateApplicationNotification) { [weak self] in
                self?.scheduleSettleCapture()
            },
            observe(ws, name: NSWorkspace.screensDidSleepNotification) { [weak self] in
                self?.handleScreenChange(locked: self?.gate.screenLocked ?? false, asleep: true)
            },
            observe(ws, name: NSWorkspace.screensDidWakeNotification) { [weak self] in
                self?.handleScreenChange(locked: self?.gate.screenLocked ?? false, asleep: false)
            },
            observe(ws, name: NSWorkspace.sessionDidResignActiveNotification) { [weak self] in
                self?.handleScreenChange(locked: true, asleep: self?.gate.screenAsleep ?? false)
            },
            observe(ws, name: NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] in
                self?.handleScreenChange(locked: false, asleep: false)
            },
            observe(dist, name: Notification.Name("com.apple.screenIsLocked")) { [weak self] in
                self?.handleScreenChange(locked: true, asleep: self?.gate.screenAsleep ?? false)
            },
            observe(dist, name: Notification.Name("com.apple.screenIsUnlocked")) { [weak self] in
                self?.handleScreenChange(locked: false, asleep: false)
            },
        ]
    }

    private func handleScreenChange(locked: Bool, asleep: Bool) {
        gate.updateEnvironment(
            screenLocked: locked,
            screenAsleep: asleep,
            isPrivateSpace: gate.isPrivateSpace,
            isLockedSpace: gate.isLockedSpace
        )
        if locked || asleep {
            cancelCaptureTasks()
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

    private func refreshPrivacyState() {
        guard let privacy = browserPrivacyProvider?() else { return }
        gate.updateEnvironment(
            screenLocked: gate.screenLocked,
            screenAsleep: gate.screenAsleep,
            isPrivateSpace: privacy.isPrivateSpace,
            isLockedSpace: privacy.isLockedSpace
        )
    }

    private func captureFrontmost() {
        refreshPrivacyState()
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
                self.refreshPrivacyState()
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

    private func cancelCaptureTasks() {
        settleTask?.cancel()
        settleTask = nil
        captureTask?.cancel()
        captureTask = nil
    }

    private func cancelAllTasks() {
        clearPauseTimer()
        cancelCaptureTasks()
    }
}

// MARK: - NSMenuDelegate

extension OhmMenuBarWatcher: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        refreshPrivacyState()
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
