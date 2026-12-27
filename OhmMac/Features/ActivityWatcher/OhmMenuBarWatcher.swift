import AppKit
import Foundation
import OhmMemory
import SwiftUI

// MARK: - Types

/// What Context Awareness made of the last thing it looked at. It is held in memory only.
struct ActivityWatcherEvent: Equatable {
    enum Outcome: Equatable {
        case captured(ActivityRecord, withheld: TextWithheld?)
        case skipped(ActivitySkipReason)
        case failed
    }

    /// Why a record has no text though the person asked for text.
    enum TextWithheld: Equatable {
        case screenRecordingOff
        case unknownAddress
    }

    let date: Date
    let app: ActivityApp
    let outcome: Outcome
}

// MARK: - OhmMenuBarWatcher

/// Context Awareness: remembers the apps, windows and pages a person uses, on this Mac only and once they opt in.
///
/// It waits for macOS and Ohm to say that something changed and never polls. `ActivityWatcherGate` decides before each
/// reading and again before each write, and what it decided last is `lastEvent`, which the menu bar and Settings show.
@MainActor
@Observable
final class OhmMenuBarWatcher: NSObject {
    // MARK: - Types

    private typealias Observer = (center: NotificationCenter, token: NSObjectProtocol)

    /// What was read last, to tell a real change from a title that only ticks.
    private struct Sight: Equatable {
        let pid: pid_t
        let title: String
        var url: String?
    }

    // MARK: - Static Variables

    static let shared = OhmMenuBarWatcher()

    /// How long something has to stay in front to be worth remembering.
    private static let settleDelay: Duration = .milliseconds(2_500)
    /// The most a run of changes puts a reading off.
    private static let longestDelay: Duration = .seconds(10)
    /// The least time between two readings of one app that stays in front.
    private static let restBetweenReadings: Duration = .seconds(10)

    // MARK: - Variables

    @ObservationIgnored let store: ActivityMemoryStore
    /// Supplies live Private Space and Locked Space state from Ohm's active window before every capture.
    @ObservationIgnored var browserPrivacyProvider: (@MainActor () -> (isPrivateSpace: Bool, isLockedSpace: Bool))?
    /// Opens Ohm Settings directly to the Agents pane.
    @ObservationIgnored var onOpenSettings: (@MainActor () -> Void)?

    private(set) var preferences: ActivityWatcherPreferences
    private(set) var lastEvent: ActivityWatcherEvent?
    private(set) var hasScreenRecording = ActivitySnapshotReader.hasScreenRecordingPermission()
    private(set) var hasAccessibility = ActivitySnapshotReader.hasAccessibilityPermission()
    private var gate = ActivityWatcherGate()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored private var outsideClicks: Any?
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var firstChange: ContinuousClock.Instant?
    @ObservationIgnored private var lastReading: ContinuousClock.Instant?
    @ObservationIgnored private var lastSight: Sight?
    @ObservationIgnored private var follower: ActivityWindowFollower?
    @ObservationIgnored private var pageWatch = 0
    @ObservationIgnored private var systemObservers: [Observer] = []
    @ObservationIgnored private var preferenceObservers: [Observer] = []
    @ObservationIgnored private var isStarted = false

    var status: ContextAwarenessStatus {
        if !gate.enabled { return .off }
        if gate.isPrivateSpace { return .privateSpace }
        if gate.isLockedSpace { return .lockedSpace }
        if gate.paused, let end = preferences.pausedUntil { return .paused(until: end) }
        return needsScreenRecording ? .needsScreenRecording : .active
    }

    /// Without Screen Recording, macOS keeps the titles of other apps' windows, and the text of apps that share none.
    var needsScreenRecording: Bool {
        !hasScreenRecording && (preferences.screenTextCaptureEnabled || !hasAccessibility)
    }

    /// What reads the history for the person here. A Private Space reads nothing.
    var accessContext: MemoryAccessContext { MemoryAccessContext(isPrivateSpace: gate.isPrivateSpace) }

    // MARK: - Initializers

    init(store: ActivityMemoryStore = .shared, defaults: UserDefaults = ActivityWatcherPreferences.sharedDefaults) {
        self.store = store
        self.defaults = defaults
        preferences = ActivityWatcherPreferences.load(from: defaults)
        super.init()
        applyPreferences()
    }

    // MARK: - Actions - Lifecycle

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let changed = ActivityWatcherPreferences.didChangeNotification
        preferenceObservers = [
            observe(.default, changed) { $0.reloadPreferences() },
            observe(DistributedNotificationCenter.default(), changed) { $0.reloadPreferences() },
        ]
        reloadPreferences()
        scheduleCapture()
    }

    func stop() {
        isStarted = false
        resumeTask?.cancel()
        stopWatching()
        removeObservers(&preferenceObservers)
        removeStatusItem()
    }

    func relieveMemoryPressure() async {
        gate.closeStore()
        ActivityApp.forgetIcons()
        await store.relieveMemoryPressure()
    }

    /// Looks again at what can change without a word: the Space Ohm shows, a pause that ended, the permissions.
    func refresh() {
        let page = Self.isOhmInFront ? OhmPage.inFront : nil
        let told = browserPrivacyProvider?() ?? (isPrivateSpace: false, isLockedSpace: false)
        let isPrivate = told.isPrivateSpace || page?.isPrivate == true
        let isLocked = told.isLockedSpace || page?.isLocked == true
        if isPrivate != gate.isPrivateSpace || isLocked != gate.isLockedSpace {
            updateGate(privateSpace: isPrivate, lockedSpace: isLocked)
        }
        if gate.paused != (preferences.pauseEnd() != nil) { applyPreferences() }
        let (recording, access) = (
            ActivitySnapshotReader.hasScreenRecordingPermission(), ActivitySnapshotReader.hasAccessibilityPermission()
        )
        if hasScreenRecording != recording { hasScreenRecording = recording }
        if hasAccessibility != access { hasAccessibility = access }
        if gate.isPrivateSpace || gate.isLockedSpace || gate.paused { cancelCapture() }
        updateStatusIcon()
    }

    // MARK: - Actions - Preferences

    /// Changes the saved settings, which the `ohm` command shares, and follows them at once.
    func update(_ change: (inout ActivityWatcherPreferences) -> Void) {
        var updated = ActivityWatcherPreferences.load(from: defaults)
        change(&updated)
        updated.save(to: defaults)
        reloadPreferences()
    }

    func setEnabled(_ isEnabled: Bool) {
        update {
            $0.isEnabled = isEnabled
            $0.pausedUntil = nil
            if isEnabled { $0.showsMenuBarItem = true }
        }
    }

    func pause(_ pause: ActivityPause) { update { $0.pausedUntil = pause.end(from: Date()) } }
    func resume() { update { $0.pausedUntil = nil } }

    func isExcluded(_ subject: ActivitySubject) -> Bool { subject.isExcluded(by: preferences) }

    func setExcluded(_ isExcluded: Bool, _ subject: ActivitySubject) {
        update { subject.setExcluded(isExcluded, in: &$0) }
    }

    private func reloadPreferences() {
        let previous = preferences
        preferences = ActivityWatcherPreferences.load(from: defaults)
        applyPreferences()
        guard isStarted else { return }
        resumeWhenPauseEnds()
        if preferences.isEnabled || preferences.showsMenuBarItem { installStatusItem() } else { removeStatusItem() }
        if preferences.isEnabled { startWatching() } else { stopWatching() }
        refresh()
        // What was refused may be allowed now, or the other way around.
        if preferences != previous, gate.enabled { scheduleCapture() }
    }

    private func applyPreferences() {
        gate.configure(
            enabled: preferences.isEnabled, paused: preferences.pauseEnd() != nil,
            screenTextEnabled: preferences.screenTextCaptureEnabled)
    }

    private func resumeWhenPauseEnds() {
        resumeTask?.cancel()
        guard let end = preferences.pauseEnd() else { return }
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
            if !Task.isCancelled { self?.reloadPreferences() }
        }
    }

    // MARK: - Actions - History

    func clearHistory(_ range: ActivityClearRange) async {
        try? await range.clear(store)
        if case .captured = lastEvent?.outcome { lastEvent = nil }
        historyDidChange()
    }

    func delete(_ record: ActivityRecord) async {
        _ = try? await store.delete(id: record.id)
        if case .captured(record, _) = lastEvent?.outcome { lastEvent = nil }
        historyDidChange()
    }

    private func historyDidChange() {
        NotificationCenter.default.post(name: ActivityWatcherPreferences.historyDidChangeNotification, object: nil)
    }

    // MARK: - Actions - Watching

    private func startWatching() {
        guard systemObservers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        systemObservers = [
            observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.appDidChange() },
            observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.screenDidChange(asleep: true) },
            observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.screenDidChange(asleep: false) },
            observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.screenDidChange(locked: true) },
            observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) {
                $0.screenDidChange(locked: false, asleep: false)
            },
            observe(distributed, .init("com.apple.screenIsLocked")) { $0.screenDidChange(locked: true) },
            observe(distributed, .init("com.apple.screenIsUnlocked")) {
                $0.screenDidChange(locked: false, asleep: false)
            },
            observe(.default, NSWindow.didBecomeKeyNotification) { $0.ohmPageDidChange() },
            observe(.default, NSWindow.didBecomeMainNotification) { $0.ohmPageDidChange() },
            observe(.default, NSWindow.didResignKeyNotification) { $0.ohmPageDidChange() },
            observe(.default, NSWindow.willCloseNotification) { watcher in
                Task { @MainActor in watcher.ohmPageDidChange() }
            },
            // macOS names the next app while a private window of Ohm's still has the keyboard.
            observe(.default, NSApplication.didResignActiveNotification) { $0.appDidChange() },
            observe(.default, .NSSystemClockDidChange) { $0.reloadPreferences() },
        ]
        followOhmPage()
    }

    private func stopWatching() {
        cancelCapture()
        (follower, lastSight) = (nil, nil)
        pageWatch &+= 1
        removeObservers(&systemObservers)
        gate.closeStore()
        Task { [store] in await store.relieveMemoryPressure() }
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        _ handler: @escaping @MainActor (OhmMenuBarWatcher) -> Void
    ) -> Observer {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { handler(self) } }
        }
        return (center, token)
    }

    private func removeObservers(_ observers: inout [Observer]) {
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers.removeAll()
    }

    private func screenDidChange(locked: Bool? = nil, asleep: Bool? = nil) {
        updateGate(locked: locked, asleep: asleep)
        if gate.screenLocked || gate.screenAsleep { cancelCapture() } else { scheduleCapture() }
    }

    private func updateGate(
        locked: Bool? = nil, asleep: Bool? = nil, privateSpace: Bool? = nil, lockedSpace: Bool? = nil
    ) {
        gate.updateEnvironment(
            screenLocked: locked ?? gate.screenLocked, screenAsleep: asleep ?? gate.screenAsleep,
            isPrivateSpace: privateSpace ?? gate.isPrivateSpace, isLockedSpace: lockedSpace ?? gate.isLockedSpace)
    }

    private func appDidChange() {
        (follower, lastReading) = (nil, nil)
        followOhmPage()
        scheduleCapture()
    }

    private func windowDidChange(to title: String) {
        guard let lastSight, lastSight.title != ActivitySnapshotReader.stableTitle(title) else { return }
        scheduleCapture()
    }

    // MARK: - Actions - Ohm's Page

    private static var isOhmInFront: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
    }

    /// Follows the tab Ohm shows through the state that already tells its windows what to draw.
    private func followOhmPage() {
        pageWatch &+= 1
        guard gate.enabled, Self.isOhmInFront else { return }
        let watch = pageWatch
        withObservationTracking {
            _ = OhmPage.inFront
        } onChange: { [weak self] in
            Task { @MainActor in if let self, self.pageWatch == watch { self.ohmPageDidChange() } }
        }
    }

    private func ohmPageDidChange() {
        guard Self.isOhmInFront else { return }
        followOhmPage()
        refresh()
        let page = OhmPage.inFront
        let wasSkipped: Bool = if case .skipped = lastEvent?.outcome { true } else { false }
        let sight = page.map { Sight(pid: getpid(), title: $0.title, url: $0.address?.absoluteString) }
        guard wasSkipped || sight != lastSight else { return }
        scheduleCapture()
    }

    // MARK: - Actions - Capture

    /// Reads once what is in front has settled. Changes that keep coming put the reading off, but not for long.
    private func scheduleCapture() {
        refresh()
        settleTask?.cancel()
        guard let app = NSWorkspace.shared.frontmostApplication.flatMap(ActivityApp.init) else { return }
        guard permits(app, addresses: []) else { return }
        let now = ContinuousClock.now
        let first = firstChange ?? now
        firstChange = first
        var due = min(now + Self.settleDelay, first + Self.longestDelay)
        if let lastReading, !Self.isOhmInFront { due = max(due, lastReading + Self.restBetweenReadings) }
        settleTask = Task { [weak self] in
            try? await Task.sleep(until: due)
            if !Task.isCancelled { self?.capture() }
        }
    }

    private func capture() {
        firstChange = nil
        refresh()
        guard let running = NSWorkspace.shared.frontmostApplication, let app = ActivityApp(running) else { return }
        guard permits(app, addresses: []) else { return }
        lastReading = .now
        captureTask?.cancel()
        let pid = running.processIdentifier
        captureTask = Task(priority: .utility) { [weak self] in
            if pid == getpid() { await self?.captureOhm(app) } else { await self?.capture(app, pid: pid) }
        }
    }

    /// Ohm already knows its page, so its own window is never read or recognized.
    private func captureOhm(_ app: ActivityApp) async {
        let page = OhmPage.inFront
        lastSight = Sight(pid: getpid(), title: page?.title ?? "", url: page?.address?.absoluteString)
        let address = page?.addressToRecord
        guard permits(app, addresses: [page?.address?.absoluteString, address]) else { return }
        await record(app, title: page?.title ?? NSApp.mainWindow?.title ?? "", address: address)
    }

    private func capture(_ app: ActivityApp, pid: pid_t) async {
        let window = await ActivitySnapshotReader.window(of: pid)
        guard !Task.isCancelled, permits(app, addresses: [window.url]) else { return }
        lastSight = Sight(pid: pid, title: window.title)
        if follower?.pid != pid {
            follower = ActivityWindowFollower(pid: pid) { [weak self] in self?.windowDidChange(to: $0) }
        }
        var text = ""
        var withheld: ActivityWatcherEvent.TextWithheld?
        if preferences.screenTextCaptureEnabled {
            if window.url == nil, ActivitySnapshotReader.isWebBrowser(app.bundleID) {
                // An excluded website could be on screen, and nothing here can tell.
                withheld = .unknownAddress
            } else {
                (text, withheld) = await readText(of: window, pid: pid)
            }
        }
        // The page may have become an excluded one while its text was read.
        let after = await ActivitySnapshotReader.window(of: pid)
        guard !Task.isCancelled else { return }
        guard after.url == window.url, after.id == window.id else { return scheduleCapture() }
        refresh()
        guard permits(app, addresses: [after.url]) else { return }
        await record(app, title: window.title, address: window.url, text: text, withheld: withheld)
    }

    /// The window's text from Accessibility, or recognized from the screen when the app shares next to none.
    private func readText(
        of window: ActivityWindow, pid: pid_t
    ) async -> (String, ActivityWatcherEvent.TextWithheld?) {
        var text = ""
        if gate.lastAccessibilityTextAllowed { text = await ActivitySnapshotReader.accessibilityText(of: pid) }
        guard !Task.isCancelled, ActivitySnapshotReader.isBlind(text) else { return (text, nil) }
        guard gate.lastScreenTextAllowed, let id = window.id else {
            return (text, hasScreenRecording ? nil : .screenRecordingOff)
        }
        let recognized = await ActivitySnapshotReader.recognizeWindowText(windowID: id, pid: pid)
        return (recognized.count > text.count ? recognized : text, nil)
    }

    private func record(
        _ app: ActivityApp, title: String, address: String?, text: String = "",
        withheld: ActivityWatcherEvent.TextWithheld? = nil
    ) async {
        let observation = ActivityObservation(
            bundleID: app.bundleID, appName: app.name, windowTitle: title, url: address, summaryText: text)
        do {
            let record = try await store.record(observation, retentionDays: preferences.retentionPeriod.days)
            guard let record else { return }
            note(app, .captured(record, withheld: withheld))
            historyDidChange()
        } catch {
            note(app, .failed)
        }
    }

    /// Asks the gate whether `app` may be read now, and keeps the reason when it may not.
    private func permits(_ app: ActivityApp, addresses: [String?]) -> Bool {
        let match = ([nil] + addresses).lazy.compactMap { [preferences] address in
            ActivityWatcherExclusion.match(
                bundleID: app.bundleID, appName: app.name, url: address,
                userExcludedBundleIDs: preferences.excludedApps, userExcludedDomains: preferences.excludedDomains)
        }.first
        let isAllowed = gate.evaluateCapture(
            secureInputActive: ActivitySnapshotReader.isSecureInputActive(), excluded: match != nil,
            screenRecordingGranted: hasScreenRecording, accessibilityGranted: hasAccessibility)
        if let reason = gate.skipReason(excludedBy: match) {
            lastSight = nil
            note(app, .skipped(reason))
        }
        return isAllowed
    }

    private func note(_ app: ActivityApp, _ outcome: ActivityWatcherEvent.Outcome) {
        lastEvent = ActivityWatcherEvent(date: Date(), app: app, outcome: outcome)
    }

    private func cancelCapture() {
        settleTask?.cancel()
        captureTask?.cancel()
        firstChange = nil
    }

    // MARK: - Actions - Menu Bar

    private func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem = item
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        popover?.close()
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let status = status
        let title = "\(String(localized: "Context Awareness")) · \(status.title(at: Date()))"
        let image = NSImage(systemSymbolName: status.menuBarSymbol, accessibilityDescription: title)
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = !status.isWatching
        button.toolTip = title
    }

    @objc private func togglePopover() {
        if let popover { return popover.close() }
        guard let button = statusItem?.button else { return }
        refresh()
        let popover = NSPopover()
        let host = NSHostingController(
            rootView: BrowserToolbarPopover.Content { [self] in ContextAwarenessPopoverView(watcher: self) })
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self
        // The menu bar's own appearance follows the desktop picture.
        popover.appearance = NSApp.effectiveAppearance
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        // Ohm stays in the background, where a transient popover does not hear a click in another app.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak popover] _ in MainActor.assumeIsolated { popover?.close() }
        }
    }

    // MARK: - Actions - Settings

    /// Opens Context Awareness in Ohm's Settings, over the Agents pane that lists it.
    func openSettings() {
        popover?.close()
        NSApp.activate()
        onOpenSettings?()
        guard
            let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "orbit.settings" && $0.isVisible }),
            window.attachedSheet == nil
        else { return }
        let presenter = NSHostingView(rootView: ContextAwarenessSheetPresenter())
        presenter.rootView.closed = { [weak presenter] in presenter?.removeFromSuperview() }
        window.contentView?.addSubview(presenter)
    }

    /// Opens the list in System Settings that Ohm has to be turned on in, with a guide beside it.
    func openSystemSettings(for permission: BrowserPermissionGuide.Permission = .screenRecording) {
        popover?.close()
        BrowserPermissionGuide.shared.show(permission)
    }
}

// MARK: - NSPopoverDelegate

extension OhmMenuBarWatcher: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        (outsideClicks, popover) = (nil, nil)
        if !gate.enabled { Task { [store] in await store.relieveMemoryPressure() } }
    }
}

// MARK: - Ohm's Page

/// The tab in Ohm's front window, straight from the browser's own state.
@MainActor
private struct OhmPage {
    // MARK: - Static Variables

    static var inFront: OhmPage? {
        guard let application = (NSApp.mainMenu as? BrowserMacMainMenu)?.shell?.application else { return nil }
        let pools = [application.privatePages] + application.windowCoordinator.openWindowPages
        let ordered = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self) + NSApp.orderedWindows
        let front = ordered.lazy.filter(\.isVisible).compactMap { window in
            pools.first { $0.presentationWindow === window }.map { (window: window, pool: $0) }
        }.first
        guard let front else { return nil }
        let model = application.windowCoordinator.existingModel(for: front.pool.windowID)
        guard front.pool !== application.privatePages, let model, !model.browser.isPrivateBrowsing else {
            return OhmPage(isPrivate: true)
        }
        // A window whose Space cannot be told is treated as locked.
        guard let space = model.browser.shownSpace, !application.spaceAccess.isLocked(space) else {
            return OhmPage(isLocked: true)
        }
        // Settings and other windows of Ohm's own stand for themselves.
        if let main = NSApp.mainWindow, main !== front.window { return OhmPage(title: main.title) }
        guard let tab = model.browser.shownTab else { return OhmPage() }
        let address = tab.url.flatMap(URL.init(string:)).flatMap { $0.webScheme == nil ? nil : $0 }
        return OhmPage(
            title: ActivitySnapshotReader.stableTitle(tab.displayTitle), address: address, core: model.browser.core)
    }

    // MARK: - Variables

    var isPrivate = false
    var isLocked = false
    var title = ""
    var address: URL?
    var core: OhmKernel?

    /// The address without its trackers, as every address that leaves the browser goes.
    var addressToRecord: String? {
        address.flatMap { core?.linkToCopy($0).url?.absoluteString }
    }
}

// MARK: - Apps

/// An app as the history names it, with the icon macOS shows for it.
struct ActivityApp: Hashable, Identifiable, Sendable {
    // MARK: - Static Variables

    @MainActor private static let icons: NSCache<NSString, NSImage> = {
        let icons = NSCache<NSString, NSImage>()
        icons.countLimit = 64
        return icons
    }()

    // MARK: - Variables

    let bundleID: String
    let name: String

    var id: String { bundleID.isEmpty ? name : bundleID }

    @MainActor var icon: NSImage {
        if bundleID == Bundle.main.bundleIdentifier { return NSApp.applicationIconImage }
        if let icon = Self.icons.object(forKey: id as NSString) { return icon }
        let icon =
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
                NSWorkspace.shared.icon(forFile: $0.path)
            } ?? NSWorkspace.shared.icon(for: .applicationBundle)
        Self.icons.setObject(icon, forKey: id as NSString)
        return icon
    }

    // MARK: - Initializers

    init(bundleID: String, name: String) {
        (self.bundleID, self.name) = (bundleID, name)
    }

    init?(_ running: NSRunningApplication) {
        self.init(bundleID: running.bundleIdentifier ?? "", name: running.localizedName ?? "")
        if id.isEmpty { return nil }
    }

    init(_ record: ActivityRecord) {
        self.init(bundleID: record.bundleID, name: record.appName.isEmpty ? record.bundleID : record.appName)
    }

    /// The app a person excluded, by the bundle identifier or the name they gave.
    @MainActor
    init(excluded entry: String) {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry)
        self.init(bundleID: url == nil ? "" : entry, name: url.map(Self.name) ?? entry)
    }

    // MARK: - Actions - Apps

    @MainActor static func forgetIcons() { icons.removeAllObjects() }

    private static func name(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// The apps in the Applications folders and those that run now, by name.
    @MainActor
    static func installed() async -> [ActivityApp] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap(ActivityApp.init)
        return await Task.detached(priority: .userInitiated) {
            let files = FileManager.default
            let folders =
                files.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask, .systemDomainMask])
                + [URL(filePath: "/System/Applications"), URL(filePath: "/System/Applications/Utilities")]
            var found = Dictionary(running.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            func add(_ folder: URL, depth: Int) {
                let items = try? files.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
                for item in items ?? [] {
                    if item.pathExtension == "app" {
                        guard let bundleID = Bundle(url: item)?.bundleIdentifier else { continue }
                        found[bundleID] = ActivityApp(bundleID: bundleID, name: name(of: item))
                    } else if depth > 0, item.hasDirectoryPath {
                        add(item, depth: depth - 1)
                    }
                }
            }
            for folder in Set(folders.map(\.standardizedFileURL)) { add(folder, depth: 1) }
            return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
    }
}

/// What a person excludes with one click: the website a record is of, or else its app.
struct ActivitySubject: Hashable, Identifiable {
    // MARK: - Variables

    let app: ActivityApp
    let host: String?

    var id: String { host ?? app.id }
    var name: String { host ?? app.name }

    // MARK: - Initializers

    init(app: ActivityApp, host: String? = nil) {
        (self.app, self.host) = (app, host)
    }

    init(_ record: ActivityRecord) {
        let address = record.url.flatMap(URL.init(string:))
        self.init(
            app: ActivityApp(record),
            host: address?.webScheme == nil ? nil : record.url.flatMap(ActivityWatcherExclusion.normalizedDomain))
    }

    // MARK: - Actions - Excluding

    func isExcluded(by preferences: ActivityWatcherPreferences) -> Bool {
        ActivityWatcherExclusion.match(
            bundleID: app.bundleID, appName: app.name, url: host, userExcludedBundleIDs: preferences.excludedApps,
            userExcludedDomains: preferences.excludedDomains) != nil
    }

    func setExcluded(_ isExcluded: Bool, in preferences: inout ActivityWatcherPreferences) {
        if let host {
            preferences.excludedDomains.removeAll { host == $0 || (!isExcluded && host.hasSuffix("." + $0)) }
            if isExcluded { preferences.excludedDomains = (preferences.excludedDomains + [host]).sorted() }
        } else {
            let names = [app.bundleID, app.name].map { $0.lowercased() }
            preferences.excludedApps.removeAll { names.contains($0.lowercased()) }
            if isExcluded { preferences.excludedApps = (preferences.excludedApps + [app.id]).sorted() }
        }
    }
}

// MARK: - Status

/// What Context Awareness is doing now.
enum ContextAwarenessStatus: Equatable {
    case off
    case privateSpace
    case lockedSpace
    case paused(until: Date)
    case needsScreenRecording
    case active

    var isWatching: Bool { self == .active || self == .needsScreenRecording }
    var menuBarSymbol: String { self == .needsScreenRecording ? "exclamationmark.triangle" : "square.3.layers.3d" }

    var color: Color {
        switch self {
        case .active: OhmStatusTone.success.color
        case .needsScreenRecording: OhmStatusTone.warning.color
        case .off, .privateSpace, .lockedSpace, .paused: .secondary
        }
    }

    func title(at now: Date) -> String {
        switch self {
        case .off: String(localized: "Off")
        case .privateSpace: String(localized: "Private Space")
        case .lockedSpace: String(localized: "Locked Space")
        case .needsScreenRecording: String(localized: "Needs Screen Recording")
        case .active: String(localized: "Active")
        case .paused(let end):
            if end.timeIntervalSince(now) <= 60 * 60 {
                String(localized: "Paused · \(max(1, Int((end.timeIntervalSince(now) / 60).rounded(.up))))m left")
            } else if Calendar.current.isDateInTomorrow(end) {
                String(localized: "Paused until tomorrow")
            } else {
                String(localized: "Paused until \(end.formatted(date: .omitted, time: .shortened))")
            }
        }
    }
}

extension ActivityWatcherEvent {
    // MARK: - Actions - Wording

    /// Why nothing was recorded, or why what was has no text. Nil when everything asked for was recorded.
    var explanation: String? {
        switch outcome {
        case .failed: String(localized: "Couldn’t save to the history on this Mac")
        case .captured(_, withheld: .screenRecordingOff): String(localized: "Text skipped · Screen Recording off")
        case .captured(_, withheld: .unknownAddress): String(localized: "Text skipped · Website address unknown")
        case .captured(_, withheld: nil): nil
        case .skipped(let reason): String(localized: "Skipped · \(name(of: reason))")
        }
    }

    private func name(of reason: ActivitySkipReason) -> String {
        switch reason {
        case .off: String(localized: "Off")
        case .paused: String(localized: "Paused")
        case .screenLocked: String(localized: "Screen locked")
        case .privateSpace: String(localized: "Private Space")
        case .lockedSpace: String(localized: "Locked Space")
        case .secureInput: String(localized: "Password entry")
        case .excluded(.passwordManager): String(localized: "\(app.name) (password manager)")
        case .excluded(.signInPrompt): String(localized: "Password prompt")
        case .excluded(.app): String(localized: "\(app.name) (excluded)")
        case .excluded(.domain(let host)): String(localized: "\(host) (excluded)")
        }
    }
}

extension ActivityRecord {
    // MARK: - Actions - Wording

    /// What the person was looking at, by the best name there is.
    var heading: String { windowTitle.isEmpty ? ActivitySubject(self).name : windowTitle }

    /// The app, and the website when there is one, beside a heading that names neither.
    var place: String {
        let subject = ActivitySubject(self)
        return [subject.app.name, subject.host].compactMap { $0 }.filter { $0 != heading }.joined(separator: " · ")
    }
}

extension Date {
    /// How long ago this was, as `now` sees it.
    func ago(at now: Date) -> String {
        now.timeIntervalSince(self) < 60
            ? String(localized: "Just now")
            : RelativeDateTimeFormatter.localizedString(for: self, relativeTo: now)
    }
}

extension RelativeDateTimeFormatter {
    fileprivate static func localizedString(for date: Date, relativeTo now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - Shared Views

struct ActivityAppIcon: View {
    let app: ActivityApp
    var size: CGFloat = 20

    var body: some View {
        Image(nsImage: app.icon).resizable().interpolation(.high).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Whether Context Awareness works now, counting a pause down.
struct ContextAwarenessStatusPill: View {
    let watcher: OhmMenuBarWatcher

    var body: some View {
        let status = watcher.status
        TimelineView(.everyMinute) { _ in
            HStack(spacing: 5) {
                Circle().fill(status.color).frame(width: 7, height: 7)
                Text(verbatim: status.title(at: Date())).monospacedDigit()
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// What is lost without Screen Recording, and the way to turn it on.
struct ContextAwarenessPermissionBanner: View {
    let watcher: OhmMenuBarWatcher

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(OhmStatusTone.warning.color)
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    watcher.hasAccessibility
                        ? "Without Screen Recording, some apps are remembered by title only."
                        : "Without Screen Recording, other apps are remembered by name only."
                )
                .fixedSize(horizontal: false, vertical: true)
                Button("Open System Settings") { watcher.openSystemSettings() }.controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct ContextAwarenessPauseControls: View {
    let watcher: OhmMenuBarWatcher

    var body: some View {
        HStack(spacing: 6) {
            if watcher.preferences.pausedUntil != nil, case .paused = watcher.status {
                Button("Resume Now", systemImage: "play.fill") { watcher.resume() }
            } else {
                Text("Pause").foregroundStyle(.secondary)
                ForEach(ActivityPause.all) { pause in Button(pause.title) { watcher.pause(pause) } }
            }
        }
        .controlSize(.small)
        .lineLimit(1)
        .disabled(!watcher.preferences.isEnabled)
    }
}

struct ActivityClearMenu: View {
    let watcher: OhmMenuBarWatcher

    var body: some View {
        Menu("Clear History", systemImage: "trash") {
            Group {
                ForEach(ActivityClearRange.all) { range in
                    Button(
                        range.title, systemImage: range.symbol,
                        role: range.id == ActivityClearRange.allHistory.id ? .destructive : nil
                    ) {
                        Task { await watcher.clearHistory(range) }
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .fixedSize()
    }
}

/// The last thing Context Awareness looked at: what it recorded, or why it recorded nothing.
struct ActivityEventRow: View {
    let event: ActivityWatcherEvent
    let now: Date

    var body: some View {
        if let explanation = event.explanation {
            HStack(spacing: 6) {
                Image(systemName: isSkip ? "forward.end" : "exclamationmark.triangle")
                Text(verbatim: explanation).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(verbatim: event.date.ago(at: now)).monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }

    private var isSkip: Bool { if case .skipped = event.outcome { true } else { false } }
}

/// Presents Context Awareness over Settings through SwiftUI, which alone hears the sheet's Done.
private struct ContextAwarenessSheetPresenter: View {
    var closed: () -> Void = {}
    @State private var isShown = false

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onAppear { isShown = true }
            .sheet(isPresented: $isShown, onDismiss: closed) {
                OrbitSettingsSheet(height: nil) {
                    OrbitSettingsForm(margin: 0) { OrbitActivityWatcherSettingsRows() }
                }
            }
    }
}

// MARK: - Popover

/// What Context Awareness does now, what it last saw, and the controls a person reaches for in the menu bar.
struct ContextAwarenessPopoverView: View {
    // MARK: - Static Variables

    private static let recentCount = 6

    // MARK: - Variables

    let watcher: OhmMenuBarWatcher
    @State private var records: [ActivityRecord] = []

    /// The app or website of each recent record once, newest first.
    private var recent: [ActivityRecord] {
        var seen: Set<String> = []
        return Array(records.filter { seen.insert(ActivitySubject($0).id).inserted }.prefix(Self.recentCount))
    }

    // MARK: - Body

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date()
            VStack(alignment: .leading, spacing: 12) {
                header
                if watcher.status == .needsScreenRecording { ContextAwarenessPermissionBanner(watcher: watcher) }
                if watcher.status == .privateSpace {
                    Text("The history stays closed in a Private Space.").foregroundStyle(.secondary)
                } else {
                    insight(at: now)
                    if !recent.isEmpty { recentList(at: now) }
                }
                Divider()
                if watcher.preferences.isEnabled { ContextAwarenessPauseControls(watcher: watcher) }
                footer
            }
            .padding(14)
            .frame(width: 360, alignment: .leading)
        }
        .task { await load() }
        .onReceive(
            NotificationCenter.default.publisher(for: ActivityWatcherPreferences.historyDidChangeNotification)
        ) { _ in Task { await load() } }
        .onChange(of: watcher.accessContext) { Task { await load() } }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Label("Context Awareness", systemImage: "square.3.layers.3d").font(.headline).lineLimit(1)
            Spacer(minLength: 8)
            ContextAwarenessStatusPill(watcher: watcher)
        }
    }

    @ViewBuilder
    private func insight(at now: Date) -> some View {
        let event = watcher.preferences.isEnabled ? watcher.lastEvent : nil
        if event?.explanation != nil || records.first != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let event { ActivityEventRow(event: event, now: now) }
                if let record = records.first { lastCaptured(record, at: now) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            Text(
                watcher.preferences.isEnabled
                    ? "What you use next appears here."
                    : "Remember your recent apps, windows, and pages locally on this Mac."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func lastCaptured(_ record: ActivityRecord, at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Last Captured")
                Spacer(minLength: 0)
                Text(verbatim: record.lastSeenAt.ago(at: now)).monospacedDigit()
            }
            .font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 8) {
                ActivityAppIcon(app: ActivityApp(record), size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: record.heading).fontWeight(.medium).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(verbatim: record.place).lineLimit(1).truncationMode(.middle)
                        if record.seenCount > 1 { Text("· Seen \(record.seenCount) times").fixedSize() }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !record.summaryText.isEmpty {
                Text(verbatim: record.summaryText.replacing("\n", with: " "))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func recentList(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Recent").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                ActivityClearMenu(watcher: watcher).menuStyle(.borderlessButton).controlSize(.small)
            }
            ForEach(recent) { record in
                ContextAwarenessRecentRow(watcher: watcher, record: record, now: now)
            }
            .padding(.horizontal, -6)
        }
    }

    private var footer: some View {
        HStack {
            Toggle(
                "Context Awareness",
                isOn: Binding {
                    watcher.preferences.isEnabled
                } set: {
                    watcher.setEnabled($0)
                }
            )
            .toggleStyle(.switch).controlSize(.small).labelsHidden()
            .help("Turn Context Awareness on or off")
            Spacer()
            Button("Open Timeline & Settings…") { watcher.openSettings() }.controlSize(.small)
        }
    }

    // MARK: - Actions - Data

    private func load() async {
        records = (try? await watcher.store.recent(limit: 60, context: watcher.accessContext)) ?? []
    }
}

/// One app or website used lately, which one click keeps out from now on.
private struct ContextAwarenessRecentRow: View {
    // MARK: - Variables

    let watcher: OhmMenuBarWatcher
    let record: ActivityRecord
    let now: Date
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        let subject = ActivitySubject(record)
        let isExcluded = watcher.isExcluded(subject)
        HStack(spacing: 8) {
            ActivityAppIcon(app: subject.app)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: subject.name).lineLimit(1)
                if record.heading != subject.name {
                    Text(verbatim: record.heading).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if isHovered || isExcluded {
                Button(isExcluded ? "Include" : "Exclude") { watcher.setExcluded(!isExcluded, subject) }
                    .controlSize(.small)
                    .help(isExcluded ? "Include \(subject.name)" : "Exclude \(subject.name)")
            } else {
                Text(verbatim: record.lastSeenAt.ago(at: now))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .opacity(isExcluded ? 0.6 : 1)
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(
            isHovered ? OrbitFlyout.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            ActivityExcludeButton(watcher: watcher, subject: subject).labelStyle(.titleAndIcon)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: isExcluded ? "Include \(subject.name)" : "Exclude \(subject.name)") {
            watcher.setExcluded(!isExcluded, subject)
        }
    }
}

struct ActivityExcludeButton: View {
    let watcher: OhmMenuBarWatcher
    let subject: ActivitySubject

    var body: some View {
        let isExcluded = watcher.isExcluded(subject)
        Button(
            isExcluded ? "Include \(subject.name)" : "Exclude \(subject.name)",
            systemImage: isExcluded ? "plus.circle" : "minus.circle"
        ) { watcher.setExcluded(!isExcluded, subject) }
    }
}
