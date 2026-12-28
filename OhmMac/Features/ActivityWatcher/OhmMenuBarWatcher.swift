import AppKit
import Foundation
import OhmMemory
import SwiftUI

// MARK: - Types

/// What Context Awareness made of the last thing it looked at. It is held in memory only.
struct ActivityWatcherEvent: Equatable {
    enum Outcome: Equatable {
        case captured(ContextEntry, withheld: TextWithheld?)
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

/// Context Awareness: remembers the pages, apps and drafts a person uses, and what else they turn on, on this Mac only
/// and once they opt in.
///
/// It waits for macOS and Ohm to say that something changed, and one adapter reads each kind of source.
/// `ActivityWatcherGate` decides before each reading and again before each write, and what it decided last is
/// `lastEvent`, which the menu bar and Settings show. Everything goes to `ContextBlockStore`. What earlier versions
/// recorded stays readable in `ActivityMemoryStore` until it is as old as the person lets the history get.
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
        /// The document in Ohm's tab. Nil until a tab that was just restored has its page.
        var document: Int?
        var isLoading = false
    }

    /// The meeting being recorded: what it is kept as, and where its text went so far.
    private struct Meeting {
        let id = UUID()
        let app: ActivityApp
        let spaceID: UUID?
        let title: String
        var revisionID: ContextRevision.ID?
    }

    /// What became of the summary of the last meeting.
    enum MeetingSummary: Equatable {
        case none
        case writing
        case written(String)
        case failed

        var text: String? { if case .written(let text) = self { text } else { nil } }
    }

    /// A draft in another app when it was last kept.
    private struct KeptDraft: Equatable {
        let key: String
        let length: Int
    }

    // MARK: - Static Variables

    static let shared = OhmMenuBarWatcher()

    /// How long something has to stay in front to be worth remembering.
    private static let settleDelay: Duration = .milliseconds(2_500)
    /// The most a run of changes puts a reading off.
    private static let longestDelay: Duration = .seconds(10)
    /// The least time between two readings of one app that stays in front.
    private static let restBetweenReadings: Duration = .seconds(10)
    /// How much a draft in another app has to change to be kept again while the person writes it, and to be kept at all.
    private static let draftChange = 80
    private static let minimumDraftLength = 12

    // MARK: - Variables

    @ObservationIgnored let store: ContextBlockStore
    @ObservationIgnored let legacyStore: ActivityMemoryStore
    /// Supplies live Private Space and Locked Space state from Ohm's active window before every capture.
    @ObservationIgnored var browserPrivacyProvider: (@MainActor () -> (isPrivateSpace: Bool, isLockedSpace: Bool))?
    /// Opens Ohm Settings directly to the Agents pane.
    @ObservationIgnored var onOpenSettings: (@MainActor () -> Void)?
    /// Opens a new chat in Ohm with a prompt written in its field, for the person to send.
    @ObservationIgnored var onAskHistory: (@MainActor (_ prompt: String) -> Void)?
    /// The episode the history in Settings shows next, picked in the menu bar.
    var episodeToShow: ContextEpisode?

    private(set) var preferences: ActivityWatcherPreferences
    private(set) var lastEvent: ActivityWatcherEvent?
    private(set) var hasScreenRecording = ActivitySnapshotReader.hasScreenRecordingPermission()
    private(set) var hasAccessibility = ActivitySnapshotReader.hasAccessibilityPermission()
    private(set) var canPasteDictation =
        ActivitySnapshotReader.hasAccessibilityPermission() && CGPreflightPostEventAccess()
    private(set) var hasMicrophone = ContextMeetingAudioCapture.hasMicrophone
    private(set) var canAskForMicrophone = ContextMeetingAudioCapture.canAskForMicrophone
    private(set) var hasSpeechRecognition = ContextMeetingAudioCapture.hasSpeechRecognition
    private(set) var canAskForSpeechRecognition = ContextMeetingAudioCapture.canAskForSpeechRecognition
    /// The Space Ohm shows, whose pages the person sees in the history beside what the rest of the Mac left there.
    private(set) var shownSpaceID: UUID?
    private var gate = ActivityWatcherGate()
    /// Turns a meeting into text once the person presses Record Meeting.
    @ObservationIgnored private(set) lazy var meetingAudio = ContextMeetingAudioCapture { [weak self] in
        await self?.recordMeeting($0, isWhole: $1)
    }

    /// Types what the person says into any app, on its own switch.
    @ObservationIgnored private(set) lazy var dictation = OhmVoiceDictationController(
        watcher: self, defaults: voiceDefaults)
    /// Shows dictations and meetings over the app in front.
    @ObservationIgnored private(set) lazy var voiceOverlay = OhmVoiceOverlayPanel(watcher: self)
    private(set) var showsMeetingOverlay = false
    private(set) var meetingSummary = MeetingSummary.none

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let voiceDefaults: UserDefaults
    @ObservationIgnored private var summarizing: Task<Void, Never>?
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored private var outsideClicks: Any?
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var firstChange: ContinuousClock.Instant?
    @ObservationIgnored private var lastReading: ContinuousClock.Instant?
    @ObservationIgnored private var lastSight: Sight?
    @ObservationIgnored private var lastObservedOhmPage: (raw: String?, recorded: String?) = (nil, nil)
    @ObservationIgnored private var frontApp: (app: ActivityApp, pid: pid_t)?
    @ObservationIgnored private var keptDraft: KeptDraft?
    @ObservationIgnored private var meeting: Meeting?
    @ObservationIgnored private lazy var webPages = ContextWebPageCapture { [weak self] source in
        guard let self, preferences.webPageCaptureEnabled else { return false }
        return permits(.current, addresses: [source.address.absoluteString, source.recordedAddress])
    } record: { [weak self] in
        await self?.save($0, from: .current)
    }
    @ObservationIgnored private lazy var clipboard = ContextClipboardCapture { [weak self] app, url in
        self?.allowsClipboard(from: app, url: url) ?? false
    } record: { [weak self] in
        self?.record($0)
    }
    @ObservationIgnored private lazy var notifications = ContextNotificationCapture { [weak self] in
        self?.record($0)
    }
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
        !hasScreenRecording && preferences.nativeAppCaptureEnabled
            && (preferences.screenTextCaptureEnabled || !hasAccessibility)
    }

    var canRecordMeetings: Bool { status.isWatching && preferences.meetingAudioCaptureEnabled }

    /// Whether the apps the person lets this read have the permissions that takes.
    var hasNeededPermissions: Bool {
        !preferences.nativeAppCaptureEnabled || hasAccessibility && !needsScreenRecording
    }

    /// Whether dictation and meetings, as far as the person turned them on, have the permissions they need.
    var hasNeededVoicePermissions: Bool {
        !dictation.preferences.isDictationEnabled && !preferences.meetingAudioCaptureEnabled
            || hasMicrophone && hasSpeechRecognition
    }

    var canAskHistory: Bool {
        onAskHistory != nil && OhmAIFeatures.shared.isEnabled && !gate.isPrivateSpace && !gate.isLockedSpace
    }

    /// What reads the history for the person here. A Private Space reads nothing.
    var accessContext: MemoryAccessContext {
        MemoryAccessContext(spaceID: shownSpaceID?.uuidString, isPrivateSpace: gate.isPrivateSpace)
    }

    /// Whether anything may be recorded at all now, whatever is in front.
    private var isOpen: Bool {
        isStarted && gate.enabled && !gate.paused && !gate.screenLocked && !gate.screenAsleep && !gate.isPrivateSpace
            && !gate.isLockedSpace
    }

    // MARK: - Initializers

    init(
        store: ContextBlockStore = .shared, legacyStore: ActivityMemoryStore = .shared,
        defaults: UserDefaults = ActivityWatcherPreferences.sharedDefaults,
        voiceDefaults: UserDefaults = ExternalMemoryPreferences.sharedDefaults
    ) {
        self.store = store
        self.legacyStore = legacyStore
        self.defaults = defaults
        self.voiceDefaults = voiceDefaults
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
        dictation.start()
        scheduleCapture()
    }

    func stop() {
        isStarted = false
        dictation.stop()
        hideMeetingOverlay()
        resumeTask?.cancel()
        stopWatching()
        removeObservers(&preferenceObservers)
        removeStatusItem()
    }

    func relieveMemoryPressure() async {
        gate.closeStore()
        ActivityApp.forgetIcons()
        await closeStores()
    }

    private func closeStores() async {
        await store.relieveMemoryPressure()
        await legacyStore.relieveMemoryPressure()
    }

    /// Looks again at what can change without a word: the Space Ohm shows, a pause that ended, the permissions.
    func refresh() {
        let shown = OhmPage.inFront
        if shownSpaceID != shown?.spaceID { shownSpaceID = shown?.spaceID }
        let page = Self.isOhmInFront ? shown : nil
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
        let pasteAllowed = access && CGPreflightPostEventAccess()
        if canPasteDictation != pasteAllowed { canPasteDictation = pasteAllowed }
        let (microphone, askMic, speech, askSpeech) = (
            ContextMeetingAudioCapture.hasMicrophone, ContextMeetingAudioCapture.canAskForMicrophone,
            ContextMeetingAudioCapture.hasSpeechRecognition, ContextMeetingAudioCapture.canAskForSpeechRecognition
        )
        if hasMicrophone != microphone { hasMicrophone = microphone }
        if canAskForMicrophone != askMic { canAskForMicrophone = askMic }
        if hasSpeechRecognition != speech { hasSpeechRecognition = speech }
        if canAskForSpeechRecognition != askSpeech { canAskForSpeechRecognition = askSpeech }
        if gate.isPrivateSpace || gate.isLockedSpace || gate.paused { cancelCapture() }
        followSources()
        updateStatusIcon()
    }

    /// Starts and stops the sources that wait for something of their own, by what may be recorded now.
    private func followSources() {
        clipboard.setActive(isOpen && preferences.clipboardCaptureEnabled)
        notifications.setActive(isOpen && preferences.notificationsCaptureEnabled)
        if !isOpen || !preferences.webPageCaptureEnabled { webPages.stop() }
        if !isOpen || !preferences.meetingAudioCaptureEnabled, meetingAudio.isActive || meetingAudio.isBusy {
            stopMeeting()
        }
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
        followStatusItem()
        if preferences.isEnabled { startWatching() } else { stopWatching() }
        refresh()
        // What was refused may be allowed now, or the other way around.
        if preferences != previous, gate.enabled { scheduleCapture() }
    }

    private func followStatusItem() {
        if preferences.isEnabled || preferences.showsMenuBarItem || dictation.preferences.isDictationEnabled {
            installStatusItem()
        } else {
            removeStatusItem()
        }
    }

    /// Follows the switch and the shortcut that the person changed for dictation.
    func dictationDidChange() {
        guard isStarted else { return }
        followStatusItem()
        updateStatusIcon()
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

    /// What the history holds, newest first, last seen between `start` and `date` when they are given, or what matches
    /// `query` best.
    func entries(
        matching query: String = "", kinds: Set<ContextCaptureKind>? = nil, limit: Int, since start: Date? = nil,
        before date: Date? = nil
    ) async -> [ContextEntry] {
        let context = accessContext
        let found: [ContextEntry]
        let legacy: [ContextEntry]
        if query.isEmpty {
            found =
                ((try? await store.recent(limit: limit, since: start, before: date, kinds: kinds, context: context))
                ?? []).map(ContextEntry.init)
            legacy =
                ((try? await legacyStore.recent(limit: limit, since: start, before: date, context: context)) ?? [])
                .map(ContextEntry.init)
        } else {
            found =
                ((try? await store.search(query: query, limit: limit, kinds: kinds, context: context)) ?? [])
                .map { ContextEntry($0.revision) }
            legacy =
                ((try? await legacyStore.search(query: query, limit: limit, context: context)) ?? [])
                .map(ContextEntry.init)
        }
        let merged = found + legacy.filter { kinds?.contains($0.kind) ?? true }
        return Array(merged.sorted { $0.lastSeenAt > $1.lastSeenAt }.prefix(limit))
    }

    /// A part of what `entry` holds, word for word, from `offset` on.
    func text(of entry: ContextEntry, from offset: Int = 0, length: Int = 12_000) async -> ContextEntryText? {
        switch entry.id {
        case .revision(let id):
            (try? await store.readRevision(id: id, offset: offset, maxChars: length, context: accessContext))
                .map { ContextEntryText(text: $0.text, nextOffset: $0.nextOffset) }
        case .legacy: ContextEntryText(text: entry.preview, nextOffset: nil)
        }
    }

    /// Copies all of `entry`. What goes on the pasteboard is in the history already.
    func copyText(of entry: ContextEntry) async {
        guard let whole = await text(of: entry, length: .max), !whole.text.isEmpty else { return }
        OrbitAskMarkdownView.copyString(whole.text)
        clipboard.passOver()
    }

    func stats() async -> ContextHistoryStats {
        ContextHistoryStats(try? await store.stats(), legacy: try? await legacyStore.stats())
    }

    /// Clears both stores.
    func clearHistory(_ range: ActivityClearRange) async {
        forgetMeeting()
        try? await range.clear(legacyStore)
        if case .captured = lastEvent?.outcome { lastEvent = nil }
        historyDidChange()
    }

    /// Deletes `entry` and keeps the same text from the same place out of the history from now on.
    func forget(_ entry: ContextEntry) async {
        switch entry.id {
        case .revision(let id):
            if id == meeting?.revisionID { forgetMeeting() }
            try? await store.forgetRevision(id: id)
        case .legacy(let id): _ = try? await legacyStore.delete(id: id)
        }
        if case .captured(entry, _) = lastEvent?.outcome { lastEvent = nil }
        historyDidChange()
    }

    /// Forgets the meeting where it is not in the history: what is being said, what was, and its summary.
    private func forgetMeeting() {
        summarizing?.cancel()
        meetingSummary = .none
        meetingAudio.forgetTranscript()
    }

    /// Nothing is added to the earlier store any more, so its old entries go here.
    private func removeOutdatedLegacyEntries() {
        let oldest = Date().addingTimeInterval(-Double(preferences.retentionPeriod.days) * 24 * 60 * 60)
        Task { [legacyStore] in _ = try? await legacyStore.clear(olderThan: oldest) }
    }

    private func historyDidChange() {
        NotificationCenter.default.post(name: ActivityWatcherPreferences.historyDidChangeNotification, object: nil)
    }

    // MARK: - Actions - Watching

    private func startWatching() {
        removeOutdatedLegacyEntries()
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
        frontApp = Self.appInFront
        followOhmPage()
    }

    private func stopWatching() {
        cancelCapture()
        followSources()
        (follower, lastSight, frontApp, keptDraft) = (nil, nil, nil, nil)
        pageWatch &+= 1
        removeObservers(&systemObservers)
        gate.closeStore()
        Task { await closeStores() }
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
        followSources()
        if gate.screenLocked || gate.screenAsleep { cancelCapture() } else { scheduleCapture() }
    }

    private func updateGate(
        locked: Bool? = nil, asleep: Bool? = nil, privateSpace: Bool? = nil, lockedSpace: Bool? = nil
    ) {
        gate.updateEnvironment(
            screenLocked: locked ?? gate.screenLocked, screenAsleep: asleep ?? gate.screenAsleep,
            isPrivateSpace: privateSpace ?? gate.isPrivateSpace, isLockedSpace: lockedSpace ?? gate.isLockedSpace)
    }

    private static var appInFront: (app: ActivityApp, pid: pid_t)? {
        NSWorkspace.shared.frontmostApplication.flatMap { running in
            ActivityApp(running).map { ($0, running.processIdentifier) }
        }
    }

    private func appDidChange() {
        let next = Self.appInFront
        if let frontApp, frontApp.pid != next?.pid {
            // Attribute any pending copy strictly to the app and page the person is leaving.
            let leavingURL =
                frontApp.app == .current
                ? lastObservedOhmPage.raw
                : (lastSight?.pid == frontApp.pid ? lastSight?.url : nil)
            let leavingRecorded = frontApp.app == .current ? lastObservedOhmPage.recorded : nil
            clipboard.look(from: frontApp.app, pid: frontApp.pid, url: leavingURL, recordedURL: leavingRecorded)
            leave(frontApp.app, pid: frontApp.pid)
        }
        frontApp = next
        if next?.pid == getpid(), let page = OhmPage.inFront {
            lastObservedOhmPage = (page.address?.absoluteString, page.source?.recordedAddress)
        }
        (follower, lastReading) = (nil, nil)
        followOhmPage()
        scheduleCapture()
    }

    /// Reads the app the person leaves a last time, for what they finished there.
    private func leave(_ app: ActivityApp, pid: pid_t) {
        let wasRead = lastSight?.pid == pid
        lastSight = nil
        if pid == getpid() { return webPages.leave() }
        guard wasRead else { return }
        guard preferences.nativeAppCaptureEnabled, allows(app), gate.lastAccessibilityTextAllowed else { return }
        Task(priority: .utility) {
            let window = await ActivitySnapshotReader.window(of: pid)
            guard mayReadText(of: window, in: app), allows(app, addresses: [window.url]) else { return }
            let content = await ActivitySnapshotReader.accessibilityText(of: pid)
            guard !ActivitySnapshotReader.isBlind(content.text), await isUnchanged(window, pid: pid),
                allows(app, addresses: [window.url])
            else { return }
            await record(app, window: window, content: content, trigger: .appSwitch)
        }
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
        guard Self.isOhmInFront else { return refresh() }
        followOhmPage()
        let page = OhmPage.inFront
        let nextRaw = page?.address?.absoluteString
        let nextRecorded = page?.source?.recordedAddress
        // Attribute any pending clipboard copy to the Ohm page being left (even if that page was excluded).
        if lastObservedOhmPage.raw != nextRaw {
            clipboard.look(
                from: .current, pid: getpid(), url: lastObservedOhmPage.raw, recordedURL: lastObservedOhmPage.recorded)
            lastObservedOhmPage = (nextRaw, nextRecorded)
        } else if nextRecorded != nil {
            lastObservedOhmPage.recorded = nextRecorded
        }
        // The tab left behind is read before anything about the new one is decided.
        if let source = page?.source { webPages.leave(for: source) } else { webPages.leave() }
        if page?.isNavigating == true { webPages.navigationDidStart() }
        refresh()
        let wasSkipped: Bool = if case .skipped = lastEvent?.outcome { true } else { false }
        guard wasSkipped || page.map(Self.sight) != lastSight else { return }
        scheduleCapture()
    }

    private static func sight(of page: OhmPage) -> Sight {
        Sight(
            pid: getpid(), title: page.title, url: page.address?.absoluteString, document: page.source?.document,
            isLoading: page.isLoading)
    }

    // MARK: - Actions - Capture

    /// Reads once what is in front has settled. Changes that keep coming put the reading off, but not for long.
    private func scheduleCapture() {
        refresh()
        settleTask?.cancel()
        guard let app = NSWorkspace.shared.frontmostApplication.flatMap(ActivityApp.init) else { return }
        guard mayFollow(app) else { return }
        let now = ContinuousClock.now
        let first = firstChange ?? now
        firstChange = first
        // A page that still loads is read once it is done, or as it is when that takes too long.
        let isLoading = Self.isOhmInFront && OhmPage.inFront?.isLoading == true
        var due = min(now + (isLoading ? Self.longestDelay : Self.settleDelay), first + Self.longestDelay)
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
        guard mayFollow(app) else { return }
        lastReading = .now
        captureTask?.cancel()
        let pid = running.processIdentifier
        captureTask = Task(priority: .utility) { [weak self] in
            if pid == getpid() { await self?.captureOhm(app) } else { await self?.capture(app, pid: pid) }
        }
    }

    /// Ohm reads its page itself, so its own window is never read or recognized.
    private func captureOhm(_ app: ActivityApp) async {
        let page = OhmPage.inFront
        lastSight = page.map(Self.sight)
        guard preferences.webPageCaptureEnabled, let source = page?.source else { return }
        guard mayFollow(app, addresses: [source.address.absoluteString, source.recordedAddress]) else { return }
        await webPages.follow(source)
    }

    private func capture(_ app: ActivityApp, pid: pid_t) async {
        guard preferences.nativeAppCaptureEnabled else { return }
        let window = await ActivitySnapshotReader.window(of: pid)
        guard !Task.isCancelled, permits(app, addresses: [window.url]) else { return }
        let trigger: ContextCaptureTrigger = lastSight?.pid == pid ? .windowChange : .appSwitch
        lastSight = Sight(pid: pid, title: window.title)
        if follower?.pid != pid {
            follower = ActivityWindowFollower(pid: pid, readsText: gate.lastAccessibilityTextAllowed) {
                [weak self] change in
                switch change {
                case .window(let title): self?.windowDidChange(to: title)
                case .paused(let field): self?.keepDraft(in: field, of: app, pid: pid)
                case .selected(let field): self?.keepSelection(in: field, of: app, pid: pid)
                }
            }
        }
        var content = ActivityText.empty
        var withheld: ActivityWatcherEvent.TextWithheld?
        if preferences.screenTextCaptureEnabled {
            if mayReadText(of: window, in: app) {
                (content, withheld) = await readText(of: window, pid: pid)
            } else {
                withheld = .unknownAddress
            }
        }
        // The page may have become an excluded one while its text was read.
        let isUnchanged = await isUnchanged(window, pid: pid)
        guard !Task.isCancelled else { return }
        guard isUnchanged else { return scheduleCapture() }
        refresh()
        guard permits(app, addresses: [window.url]) else { return }
        await record(app, window: window, content: content, trigger: trigger, withheld: withheld)
    }

    /// An excluded website could be on screen in another browser that doesn't say its address, and nothing here can
    /// tell.
    private func mayReadText(of window: ActivityWindow, in app: ActivityApp) -> Bool {
        window.url != nil || !ActivitySnapshotReader.isWebBrowser(app.bundleID)
    }

    private func isUnchanged(_ window: ActivityWindow, pid: pid_t) async -> Bool {
        let after = await ActivitySnapshotReader.window(of: pid)
        return after.url == window.url && after.id == window.id
    }

    /// The window's text from Accessibility, or recognized from the screen when the app shares next to none.
    private func readText(
        of window: ActivityWindow, pid: pid_t
    ) async -> (ActivityText, ActivityWatcherEvent.TextWithheld?) {
        // Another reading may ask the gate while this one waits.
        let (readsApp, readsScreen) = (gate.lastAccessibilityTextAllowed, gate.lastScreenTextAllowed)
        var content = ActivityText.empty
        if readsApp { content = await ActivitySnapshotReader.accessibilityText(of: pid) }
        guard !Task.isCancelled, ActivitySnapshotReader.isBlind(content.text) else { return (content, nil) }
        guard readsScreen, let id = window.id else {
            return (content, hasScreenRecording ? nil : .screenRecordingOff)
        }
        let recognized = await ActivitySnapshotReader.recognizeWindowText(windowID: id, pid: pid)
        return (
            recognized.count > content.text.count ? ActivityText(text: recognized, coverage: .visible) : content, nil
        )
    }

    /// Keeps a window's text, or its title when it shares none.
    private func record(
        _ app: ActivityApp, window: ActivityWindow, content: ActivityText, trigger: ContextCaptureTrigger,
        withheld: ActivityWatcherEvent.TextWithheld? = nil
    ) async {
        let name = window.title.isEmpty ? app.name : window.title
        await save(
            ContextCapture(
                kind: .nativeApp, bundleID: app.bundleID, appName: app.name, canonicalURL: window.webAddress,
                documentPath: window.filePath, title: window.title,
                text: content.text.isEmpty ? name : await ActivityPrivateText.redact(content.text), trigger: trigger,
                coverage: content.text.isEmpty ? .visible : content.coverage),
            from: app, withheld: withheld)
    }

    private func keepDraft(in field: ActivityElement, of app: ActivityApp, pid: pid_t) {
        keep(of: app, pid: pid) { window in
            guard let draft = await ActivitySnapshotReader.field(field),
                draft.content.text.count >= Self.minimumDraftLength
            else { return nil }
            let kept = KeptDraft(key: "\(pid) \(window.title) \(draft.key)", length: draft.content.text.count)
            if let last = self.keptDraft, last.key == kept.key, abs(last.length - kept.length) < Self.draftChange {
                return nil
            }
            self.keptDraft = kept
            return ContextCapture(
                kind: .draftInput, bundleID: app.bundleID, appName: app.name, canonicalURL: window.webAddress,
                documentPath: window.filePath, title: window.title.isEmpty ? draft.label : window.title,
                text: await ActivityPrivateText.redact(draft.content.text), trigger: .typingIdle,
                coverage: draft.content.coverage, sourceKey: draft.key)
        }
    }

    private func keepSelection(in field: ActivityElement, of app: ActivityApp, pid: pid_t) {
        keep(of: app, pid: pid) { window in
            guard let selection = await ActivitySnapshotReader.selection(in: field) else { return nil }
            return ContextCapture(
                kind: .selection, bundleID: app.bundleID, appName: app.name, canonicalURL: window.webAddress,
                documentPath: window.filePath, title: window.title,
                text: await ActivityPrivateText.redact(selection), trigger: .selection, coverage: .visible)
        }
    }

    /// Keeps what `read` finds in the window `pid` has in front, when that window may be read before and after.
    private func keep(
        of app: ActivityApp, pid: pid_t, _ read: @escaping @MainActor (ActivityWindow) async -> ContextCapture?
    ) {
        Task(priority: .utility) {
            let window = await ActivitySnapshotReader.window(of: pid)
            guard mayReadText(of: window, in: app), permits(app, addresses: [window.url]),
                gate.lastAccessibilityTextAllowed, let capture = await read(window),
                await isUnchanged(window, pid: pid), permits(app, addresses: [window.url])
            else { return }
            await save(capture, from: app)
        }
    }

    private func allowsClipboard(from app: ActivityApp, url: String?) -> Bool {
        if let url, !url.isEmpty {
            return allows(app, addresses: [url])
        }
        if app == .current {
            guard let page = OhmPage.inFront else { return allows(app) }
            return allows(app, addresses: [page.address?.absoluteString, page.source?.recordedAddress])
        }
        return allows(app, addresses: [lastSight?.url])
    }

    private func record(_ copy: ContextClipboardCapture.Copy) {
        let isOhm = copy.app == .current
        let spaceID = isOhm ? shownSpaceID : nil
        let ohmPage = isOhm && copy.sourceURL == nil ? OhmPage.inFront : nil
        let sourcePID = copy.pid
        let isOtherBrowser = !isOhm && ActivitySnapshotReader.isWebBrowser(copy.app.bundleID)
        Task(priority: .utility) {
            var addresses: [String?] = [
                copy.sourceURL, ohmPage?.address?.absoluteString, ohmPage?.source?.recordedAddress,
            ]
            var canonicalURL =
                copy.recordedURL ?? ohmPage?.source?.recordedAddress
                ?? (copy.sourceURL ?? ohmPage?.address?.absoluteString).map(ActivityPrivateText.redact(address:))
            if isOtherBrowser {
                // Always inspect the leaving browser's own PID, never the newly focused app.
                if let knownURL = copy.sourceURL, !knownURL.isEmpty {
                    canonicalURL = ActivityPrivateText.redact(address: knownURL)
                } else {
                    guard let sourcePID else { return }
                    let window = await ActivitySnapshotReader.window(of: sourcePID)
                    guard let url = window.url, !url.isEmpty else { return }
                    addresses.append(url)
                    canonicalURL = ActivityPrivateText.redact(address: url)
                }
            }
            let permitted = await MainActor.run { self.allows(copy.app, addresses: addresses) }
            guard permitted else { return }
            let text = await ActivityPrivateText.redact(copy.text, withoutCodes: true)
            // A copied card number leaves nothing else to keep.
            guard text.trimmingCharacters(in: .whitespacesAndNewlines) != ActivityPrivateText.placeholder else {
                return
            }
            await save(
                ContextCapture(
                    spaceID: spaceID, kind: .clipboard, bundleID: copy.app.bundleID, appName: copy.app.name,
                    canonicalURL: canonicalURL, title: "", text: text, trigger: .clipboard),
                from: copy.app)
        }
    }

    /// Resolves a Notification Center display name to a real app bundle ID,
    /// returning nil if unknown so exclusions fail closed.
    static func resolveNotificationApp(named appName: String, among candidates: [ActivityApp]) -> ActivityApp? {
        let needle = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let matched = candidates.first {
            !$0.bundleID.isEmpty
                && $0.name.compare(needle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return matched.map { ActivityApp(bundleID: $0.bundleID, name: needle) }
    }

    private func record(_ notice: ContextNotificationCapture.Notice) {
        let running = NSWorkspace.shared.runningApplications.compactMap(ActivityApp.init)
        Task(priority: .utility) {
            let candidates: [ActivityApp]
            if let resolved = Self.resolveNotificationApp(named: notice.appName, among: running) {
                candidates = [resolved]
            } else {
                candidates = await ActivityApp.installed()
            }
            guard let app = Self.resolveNotificationApp(named: notice.appName, among: candidates) else { return }
            let permitted = await MainActor.run { self.allows(app) }
            guard permitted else { return }
            let text = [notice.title, notice.body].filter { !$0.isEmpty }.joined(separator: "\n")
            await save(
                ContextCapture(
                    kind: .notification, bundleID: app.bundleID, appName: app.name,
                    title: await ActivityPrivateText.redact(notice.title, withoutCodes: true),
                    text: await ActivityPrivateText.redact(text, withoutCodes: true), trigger: .notification),
                from: app)
        }
    }

    @discardableResult
    private func save(
        _ capture: ContextCapture, from app: ActivityApp, withheld: ActivityWatcherEvent.TextWithheld? = nil
    ) async -> ContextRevision? {
        do {
            let revision = try await store.record(capture, retentionDays: preferences.retentionPeriod.days)
            guard let revision else { return nil }
            note(app, .captured(ContextEntry(revision), withheld: withheld))
            historyDidChange()
            return revision
        } catch {
            note(app, .failed)
            return nil
        }
    }

    /// Asks the gate whether `app` may be read now, and keeps the reason when it may not.
    private func permits(_ app: ActivityApp, addresses: [String?]) -> Bool {
        let (isAllowed, match) = decide(app, addresses: addresses)
        if let reason = gate.skipReason(excludedBy: match) {
            lastSight = nil
            note(app, .skipped(reason))
        }
        return isAllowed
    }

    /// Whether `app` may be read now or once a password is entered. Ohm's page is followed until then, for what the
    /// person writes on it next, and nothing is kept of it before.
    private func mayFollow(_ app: ActivityApp, addresses: [String?] = []) -> Bool {
        permits(app, addresses: addresses) || app == .current && lastEvent?.outcome == .skipped(.secureInput)
    }

    /// Asks the gate about something other than what is in front, so the answer isn't what the person sees.
    private func allows(_ app: ActivityApp, addresses: [String?] = []) -> Bool {
        decide(app, addresses: addresses).isAllowed
    }

    private func decide(
        _ app: ActivityApp, addresses: [String?]
    ) -> (isAllowed: Bool, match: ActivityExclusionMatch?) {
        let match = ([nil] + addresses).lazy.compactMap { [preferences] address in
            ActivityWatcherExclusion.match(
                bundleID: app.bundleID, appName: app.name, url: address,
                userExcludedBundleIDs: preferences.excludedApps, userExcludedDomains: preferences.excludedDomains)
        }.first
        let isAllowed = gate.evaluateCapture(
            secureInputActive: ActivitySnapshotReader.isSecureInputActive(), excluded: match != nil,
            screenRecordingGranted: hasScreenRecording, accessibilityGranted: hasAccessibility)
        return (isAllowed, match)
    }

    private func note(_ app: ActivityApp, _ outcome: ActivityWatcherEvent.Outcome) {
        lastEvent = ActivityWatcherEvent(date: Date(), app: app, outcome: outcome)
    }

    private func cancelCapture() {
        settleTask?.cancel()
        captureTask?.cancel()
        firstChange = nil
    }

    // MARK: - Actions - Meetings

    /// Starts to turn what the microphone hears into text. Only the person's own click leads here.
    func recordMeeting() {
        refresh()
        guard canRecordMeetings, !meetingAudio.isActive, !meetingAudio.isBusy else { return }
        summarizing?.cancel()
        meetingSummary = .none
        // The meeting belongs to the app it is held in: a page's to its Space, and any other to this Mac.
        let front = frontApp?.app
        let isInOhm = front == nil || front == .current
        let isNamed = front.map { allows($0) } ?? false && (!isInOhm || shownSpaceID != nil)
        let app = isNamed ? front ?? .current : .microphone
        let date = Date().formatted(date: .abbreviated, time: .shortened)
        meeting = Meeting(
            app: app, spaceID: isInOhm && isNamed ? shownSpaceID : nil, title: String(localized: "Meeting on \(date)"))
        Task {
            await meetingAudio.start(with: dictation.preferences)
            updateStatusIcon()
            // A pause or a Private Space may have come while macOS asked for the microphone.
            refresh()
        }
    }

    func stopMeeting() {
        Task {
            await meetingAudio.stop()
            updateStatusIcon()
        }
    }

    func pauseMeeting() {
        meetingAudio.pause()
        updateStatusIcon()
    }

    func resumeMeeting() {
        meetingAudio.resume()
        updateStatusIcon()
    }

    func showMeetingOverlay() {
        popover?.close()
        showsMeetingOverlay = true
        voiceOverlay.update()
    }

    func hideMeetingOverlay() {
        showsMeetingOverlay = false
        voiceOverlay.update()
    }

    func copyMeeting() {
        guard let text = meetingSummary.text ?? meetingAudio.finished?.text else { return }
        OrbitAskMarkdownView.copyString(text)
        clipboard.passOver()
    }

    /// Whether there is a finished meeting, and Apple Intelligence or a chat to summarize it.
    var canSummarizeMeeting: Bool {
        meetingAudio.finished != nil
            && (dictation.preferences.engine == .appleIntelligence || canAskHistory)
    }

    /// Summarizes the last meeting on this Mac when the person writes with Apple Intelligence. Otherwise it goes into
    /// a new chat, which sends nothing until the person does.
    func summarizeMeeting() {
        guard let transcript = meetingAudio.finished?.text, meetingSummary != .writing else { return }
        summarize(transcript)
    }

    private func summarize(_ transcript: String) {
        guard dictation.preferences.engine == .appleIntelligence else {
            guard canAskHistory else { return }
            popover?.close()
            onAskHistory?(OhmVoiceFormatter.summaryQuestion(about: transcript))
            return
        }
        meetingSummary = .writing
        showMeetingOverlay()
        let formatter = dictation.formatter()
        summarizing = Task {
            let summary = await formatter.summary(of: transcript)
            guard !Task.isCancelled else { return }
            meetingSummary = summary.map(MeetingSummary.written) ?? .failed
        }
    }

    /// Adds a stretch of the meeting to the history, or puts the finished meeting in place of its stretches.
    private func recordMeeting(_ text: String, isWhole: Bool) async {
        guard let meeting else { return }
        let revision = await save(
            ContextCapture(
                spaceID: meeting.spaceID, kind: .meetingAudio, bundleID: meeting.app.bundleID,
                appName: meeting.app.name, title: meeting.title, text: await ActivityPrivateText.redact(text),
                trigger: .meetingChunk, coverage: isWhole ? .full : .partial, sourceKey: meeting.id.uuidString),
            from: meeting.app)
        guard let revision else { return }
        if isWhole, let stretches = meeting.revisionID, stretches != revision.id {
            try? await store.forgetRevision(id: stretches)
            historyDidChange()
        }
        self.meeting?.revisionID = revision.id
    }

    // MARK: - Actions - Dictation

    /// Starts to dictate into the app in front, from the menu bar.
    func dictate() {
        popover?.close()
        dictation.begin()
    }

    /// Where dictated words are about to go. A Private Space, a Locked Space and whatever the person excluded say
    /// nothing about themselves.
    func voiceContext(readsSelection: Bool = false) async -> OhmVoiceContext {
        refresh()
        guard let running = NSWorkspace.shared.frontmostApplication, let app = ActivityApp(running) else {
            return OhmVoiceContext(isClosed: true)
        }
        let pid = running.processIdentifier
        let closed = OhmVoiceContext(app: app, pid: pid, isClosed: true)
        guard pid != getpid() else {
            guard !gate.isPrivateSpace, !gate.isLockedSpace else { return closed }
            guard let page = OhmPage.inFront else { return OhmVoiceContext(app: app, pid: pid) }
            guard !page.isPrivate, !page.isLocked,
                decide(app, addresses: [page.address?.absoluteString, page.source?.recordedAddress]).match == nil
            else { return closed }
            var context = OhmVoiceContext(
                app: app, pid: pid, title: await ActivityPrivateText.redact(page.title),
                address: page.source?.recordedAddress ?? page.address?.absoluteString)
            if readsSelection, let source = page.source, source.isReadable, let shown = source.page,
                let selection = try? await OrbitPageSelection.read(in: shown)
            {
                context.selection = await ActivityPrivateText.redact(selection.text)
            }
            return context
        }
        guard decide(app, addresses: []).match == nil else { return closed }
        let window = await ActivitySnapshotReader.window(of: pid)
        guard decide(app, addresses: [window.url]).match == nil else { return closed }
        var context = OhmVoiceContext(
            app: app, pid: pid, title: await ActivityPrivateText.redact(window.title), address: window.webAddress)
        if readsSelection, mayReadText(of: window, in: app), ActivitySnapshotReader.hasAccessibilityPermission(),
            let field = ActivitySnapshotReader.focusedElement(of: ActivitySnapshotReader.application(pid))
        {
            context.selection = await ActivitySnapshotReader.selection(in: ActivityElement(element: field))
            if let selection = context.selection { context.selection = await ActivityPrivateText.redact(selection) }
        }
        return context
    }

    /// Adds what the person dictated to the history, when the history keeps voice and may keep that place.
    @discardableResult
    func keepDictation(_ text: String, in context: OhmVoiceContext) async -> ContextRevision? {
        refresh()
        guard !context.isClosed, preferences.meetingAudioCaptureEnabled, !context.app.id.isEmpty,
            allows(context.app, addresses: [context.address])
        else { return nil }
        return await save(
            ContextCapture(
                spaceID: context.app == .current ? shownSpaceID : nil, kind: .meetingAudio,
                bundleID: context.app.bundleID, appName: context.app.name, canonicalURL: context.address,
                title: context.title.isEmpty ? String(localized: "Dictation") : context.title,
                text: await ActivityPrivateText.redact(text, withoutCodes: true), trigger: .manual,
                coverage: .full, sourceKey: UUID().uuidString),
            from: context.app)
    }

    /// Writes what `entry` holds again as `mode` wants it, and copies that.
    func rewrite(_ entry: ContextEntry, as mode: OhmVoiceMode) async {
        guard let whole = await text(of: entry, length: .max), !whole.text.isEmpty else { return }
        dictation.copy(await dictation.formatter().write(whole.text, as: mode))
    }

    func summarize(_ entry: ContextEntry) async {
        guard let whole = await text(of: entry, length: .max), !whole.text.isEmpty else { return }
        summarize(whole.text)
    }

    /// Leaves out of the history what Ohm itself put on the clipboard.
    func passOverClipboard() { clipboard.passOver() }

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
        let isRecording = meetingAudio.isActive
        let state = isRecording ? meetingAudio.liveStatus ?? "" : status.title(at: Date())
        let recordingSymbol = meetingAudio.isPaused ? "pause.circle" : "record.circle"
        let title = "\(String(localized: "Context Awareness")) · \(state)"
        let image = NSImage(
            systemSymbolName: isRecording ? recordingSymbol : status.menuBarSymbol, accessibilityDescription: title)
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = !status.isWatching && !dictation.preferences.isDictationEnabled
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

    /// Opens Context Awareness in Ohm's Settings, over the Agents pane that lists it, at `episode` when there is one.
    func openSettings(showing episode: ContextEpisode? = nil) {
        popover?.close()
        episodeToShow = episode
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

    /// Writes a question about the history, or about one episode of it, into a new chat. The person sends it.
    func askHistory(about episode: ContextEpisode? = nil) {
        guard canAskHistory else { return }
        popover?.close()
        onAskHistory?(
            episode?.question
                ?? String(localized: "Using my Context Awareness history, what was I working on today?"))
    }

    /// Opens the list in System Settings that Ohm has to be turned on in, with a guide beside it.
    func openSystemSettings(for permission: BrowserPermissionGuide.Permission = .screenRecording) {
        popover?.close()
        BrowserPermissionGuide.shared.show(permission)
    }

    /// Asks for the microphone, or opens the list in System Settings once macOS won't ask again.
    func allowMicrophone() {
        Task {
            let wasNotDetermined = ContextMeetingAudioCapture.canAskForMicrophone
            let isAllowed = await ContextMeetingAudioCapture.requestMicrophone()
            refresh()
            if !isAllowed, !wasNotDetermined, let settings = BrowserSystemSettingsPage.microphone {
                NSWorkspace.shared.open(settings)
            }
        }
    }

    func allowSpeechRecognition() {
        Task {
            let wasNotDetermined = ContextMeetingAudioCapture.canAskForSpeechRecognition
            let isAllowed = await ContextMeetingAudioCapture.requestSpeechRecognition()
            refresh()
            if !isAllowed, !wasNotDetermined, let settings = BrowserSystemSettingsPage.speechRecognition {
                NSWorkspace.shared.open(settings)
            }
        }
    }
}

// MARK: - NSPopoverDelegate

extension OhmMenuBarWatcher: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        (outsideClicks, popover) = (nil, nil)
        if !gate.enabled { Task { await closeStores() } }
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
        if let main = NSApp.mainWindow, main !== front.window {
            return OhmPage(title: main.title, spaceID: space.id)
        }
        guard let tab = model.browser.shownTab else { return OhmPage(spaceID: space.id) }
        let address = tab.url.flatMap(URL.init(string:)).flatMap { $0.webScheme == nil ? nil : $0 }
        let page = front.pool.presentedPage(for: tab.id).flatMap { $0.spaceID == space.id ? $0 : nil }
        var shown = OhmPage(
            title: ActivitySnapshotReader.stableTitle(tab.displayTitle), address: address, spaceID: space.id)
        guard let address, let page else { return shown }
        shown.isLoading = page.live.isLoading
        shown.isNavigating = page.live.pendingNavigationURL != nil
        shown.source = ContextWebPageCapture.Source(
            page: page, document: page.committedNavigationCount, tabID: tab.id, spaceID: space.id, title: shown.title,
            address: address, core: model.browser.core)
        return shown
    }

    // MARK: - Variables

    var isPrivate = false
    var isLocked = false
    var title = ""
    var address: URL?
    /// The Space the window shows, unless it is private or locked.
    var spaceID: UUID?
    var isLoading = false
    /// Whether the page is about to become another one.
    var isNavigating = false
    /// The document in the tab, once its page is there to read.
    var source: ContextWebPageCapture.Source?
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

    static let current = ActivityApp(bundleID: Bundle.main.bundleIdentifier ?? "", name: ProductIdentity.name)
    /// Where a meeting comes from that is held in no app.
    static let microphone = ActivityApp(bundleID: "", name: String(localized: "Microphone"))

    // MARK: - Variables

    let bundleID: String
    let name: String

    var id: String { bundleID.isEmpty ? name : bundleID }

    @MainActor var icon: NSImage {
        if let cached = Self.icons.object(forKey: id as NSString) { return cached }
        let raw: NSImage
        if bundleID == Bundle.main.bundleIdentifier {
            raw = NSApp.applicationIconImage
        } else {
            raw =
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
                    NSWorkspace.shared.icon(forFile: $0.path)
                } ?? NSWorkspace.shared.icon(for: .applicationBundle)
        }
        let sized = Self.rasterizeIcon(raw, points: 24)
        Self.icons.setObject(sized, forKey: id as NSString)
        return sized
    }

    /// Pre-rasterizes app icons at 2x so scrolling lists never resample 1024 px multi-rep NSImages on the main thread.
    @MainActor private static func rasterizeIcon(_ source: NSImage, points: CGFloat) -> NSImage {
        let size = NSSize(width: points, height: points)
        let image = NSImage(size: size, flipped: false) { rect in
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = source.isTemplate
        return image
    }

    // MARK: - Initializers

    init(bundleID: String, name: String) {
        (self.bundleID, self.name) = (bundleID, name)
    }

    init?(_ running: NSRunningApplication) {
        self.init(bundleID: running.bundleIdentifier ?? "", name: running.localizedName ?? "")
        if id.isEmpty { return nil }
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

    init(_ entry: ContextEntry) {
        self.init(
            app: entry.app,
            host: entry.webAddress == nil ? nil : entry.url.flatMap(ActivityWatcherExclusion.normalizedDomain))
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

// MARK: - History

/// One thing in the history, whichever store keeps it.
struct ContextEntry: Identifiable, Equatable, Sendable {
    // MARK: - Types

    enum ID: Hashable, Sendable {
        case revision(ContextRevision.ID)
        /// Recorded by a version that kept titles and short texts only.
        case legacy(ActivityRecord.ID)
    }

    // MARK: - Variables

    let id: ID
    let app: ActivityApp
    let kind: ContextCaptureKind
    let title: String
    let url: String?
    let documentPath: String?
    let preview: String
    let capturedAt: Date
    let lastSeenAt: Date
    let seenCount: Int
    let dwellSeconds: Double
    /// The page, field or window it comes from, which other entries can share. Earlier versions kept none.
    let sourceID: Int64?
    /// Whether the person dictated it into an app, where it counts as written there and not as a meeting.
    var isDictation = false

    /// Its address, when that is a website.
    var webAddress: URL? { url.flatMap(URL.init(string:)).flatMap { $0.webScheme == nil ? nil : $0 } }

    /// What the person was looking at, by the best name there is.
    var heading: String {
        if !title.isEmpty { return title }
        let firstLine = kind == .clipboard ? preview.split(whereSeparator: \.isNewline).first.map(String.init) : nil
        return firstLine?.trimmingCharacters(in: .whitespaces) ?? ActivitySubject(self).name
    }

    /// A heading for where it can be on screen unasked, which never says what was copied or who wrote.
    var discreetHeading: String { kind == .clipboard || kind == .notification ? kind.title : heading }

    /// What it is, the app, and the website when there is one, beside a heading that names neither.
    var place: String { place(beside: heading) }

    // MARK: - Actions - Wording

    func place(beside heading: String) -> String {
        let subject = ActivitySubject(self)
        return [isDictation ? String(localized: "Dictation") : kind.title, subject.app.name, subject.host].compactMap(
            \.self
        ).filter { $0 != heading }
            .joined(separator: " · ")
    }
}

extension ContextEntry {
    // MARK: - Initializers

    init(_ revision: ContextRevision) {
        id = .revision(revision.id)
        app = ActivityApp(
            bundleID: revision.bundleID, name: revision.appName.isEmpty ? revision.bundleID : revision.appName)
        isDictation = revision.kind == .meetingAudio && revision.trigger != .meetingChunk
        (title, url) = (revision.title, revision.canonicalURL)
        kind = isDictation ? .draftInput : revision.kind
        (documentPath, sourceID, preview) = (revision.documentPath, revision.sourceID, revision.previewText)
        (capturedAt, lastSeenAt) = (revision.capturedAt, revision.lastSeenAt)
        (seenCount, dwellSeconds) = (revision.seenCount, revision.dwellSeconds)
    }

    init(_ record: ActivityRecord) {
        id = .legacy(record.id)
        app = ActivityApp(
            bundleID: record.bundleID, name: record.appName.isEmpty ? record.bundleID : record.appName)
        kind = record.bundleID == ActivityApp.current.bundleID ? .webPage : .nativeApp
        (title, url, preview) = (record.windowTitle, record.url, record.summaryText)
        (documentPath, sourceID) = (nil, nil)
        (capturedAt, lastSeenAt) = (record.timestamp, record.lastSeenAt)
        (seenCount, dwellSeconds) = (record.seenCount, 0)
    }
}

/// A part of what an entry holds, and where the next one starts.
struct ContextEntryText: Equatable, Sendable {
    let text: String
    let nextOffset: Int?
}

/// How much both stores hold.
struct ContextHistoryStats: Equatable {
    // MARK: - Variables

    var entryCount = 0
    var blockCount = 0
    var bytes: Int64 = 0

    /// The entries, the blocks their text is kept in, and the room those take once compressed.
    var summary: String {
        let entries = entryCount == 1 ? String(localized: "1 entry") : String(localized: "\(entryCount) entries")
        let blocks = blockCount == 1 ? String(localized: "1 block") : String(localized: "\(blockCount) blocks")
        return [entries, blocks, ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)]
            .joined(separator: " · ")
    }

    // MARK: - Initializers

    init() {}

    init(_ stats: ContextStoreStats?, legacy: ActivityStoreStats?) {
        entryCount = (stats?.revisionCount ?? 0) + (legacy?.rowCount ?? 0)
        blockCount = stats?.blockCount ?? 0
        bytes = (stats?.compressedBytes ?? 0) + (legacy.map { $0.rowCount > 0 ? $0.databaseBytes : 0 } ?? 0)
    }
}

extension ContextCaptureKind {
    // MARK: - Actions - Wording

    var title: String {
        switch self {
        case .webPage: String(localized: "Page")
        case .draftInput: String(localized: "Draft")
        case .selection: String(localized: "Selection")
        case .nativeApp: String(localized: "App")
        case .clipboard: String(localized: "Clipboard")
        case .notification: String(localized: "Notification")
        case .meetingAudio: String(localized: "Meeting")
        }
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

/// Pauses Context Awareness for a while, or ends the pause it is in.
struct ContextAwarenessPauseMenu: View {
    let watcher: OhmMenuBarWatcher

    var body: some View {
        if watcher.preferences.pausedUntil != nil, case .paused = watcher.status {
            Button("Resume", systemImage: "play.fill") { watcher.resume() }
        } else {
            Menu("Pause", systemImage: "pause.fill") {
                Group {
                    ForEach(ActivityPause.all) { pause in
                        Button(pause.title, systemImage: "clock") { watcher.pause(pause) }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .disabled(!watcher.preferences.isEnabled)
        }
    }
}

/// Turns Context Awareness on and off.
struct ContextAwarenessSwitch: View {
    let watcher: OhmMenuBarWatcher

    var body: some View {
        Toggle(
            "Context Awareness",
            isOn: Binding {
                watcher.preferences.isEnabled
            } set: {
                watcher.setEnabled($0)
            }
        )
        .toggleStyle(.switch).labelsHidden()
        .help("Turn Context Awareness on or off")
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

/// One episode on the rail of its day: when it began, what it was about, and the apps it was in.
struct ContextEpisodeRow: View, Equatable {
    // MARK: - Static Variables

    private static let timeWidth: CGFloat = 64
    private static let railWidth: CGFloat = 16
    private static let dotSize: CGFloat = 7
    private static let spacing: CGFloat = 8
    /// How far down the dot's middle is, beside the first line.
    private static let dotCenter: CGFloat = 16
    private static let shownApps = 5
    /// Where the text begins, and what opens under a row with it.
    static let textInset = timeWidth + railWidth + 2 * spacing
    /// The rail's line, for what lies between two rows to draw behind itself.
    static var line: some View {
        Rectangle().fill(.separator).frame(width: 1).frame(width: railWidth).padding(.leading, timeWidth + spacing)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    // MARK: - Variables

    let watcher: OhmMenuBarWatcher
    let episode: ContextEpisode
    /// Whether the rail goes on above and below.
    let isFirst: Bool
    let isLast: Bool
    var isExpanded = false
    var summaryLines = 3
    var iconSize: CGFloat = 18
    let ask: () -> Void
    let action: () -> Void

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Self.spacing) {
                Text(verbatim: Self.timeFormatter.string(from: episode.start))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    .frame(width: Self.timeWidth, alignment: .trailing)
                    .padding(.top, 1)
                Color.clear.frame(width: Self.railWidth, height: 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: episode.title).fontWeight(.semibold).lineLimit(1)
                    if !episode.summary.isEmpty {
                        Text(verbatim: episode.summary)
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(summaryLines)
                            .multilineTextAlignment(.leading)
                    }
                    icons.padding(.top, 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 8).padding(.trailing, 10)
            .background(alignment: .topLeading) { rail }
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 1, cornerRadius: 8, showsHoverFill: true))
        .contextMenu {
            if watcher.canAskHistory {
                Button("Ask About This Session", systemImage: "sparkles", action: ask)
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    private var icons: some View {
        HStack(spacing: 4) {
            ForEach(episode.apps.prefix(Self.shownApps)) { ActivityAppIcon(app: $0, size: iconSize).help($0.name) }
            if episode.apps.count > Self.shownApps {
                Text(verbatim: "+\(episode.apps.count - Self.shownApps)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(episode.apps.map(\.name).formatted(.list(type: .and)))
    }

    private var rail: some View {
        ZStack(alignment: .topLeading) {
            Self.line
                .padding(.top, isFirst ? Self.dotCenter : 0)
                .frame(maxHeight: isLast ? Self.dotCenter : .infinity, alignment: .top)
            Circle().fill(isExpanded ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: Self.dotSize, height: Self.dotSize)
                .frame(width: Self.railWidth)
                .padding(.leading, Self.timeWidth + Self.spacing)
                .padding(.top, Self.dotCenter - Self.dotSize / 2)
        }
    }

    // MARK: - Actions - Comparing

    nonisolated static func == (first: Self, second: Self) -> Bool {
        first.episode == second.episode && first.isFirst == second.isFirst && first.isLast == second.isLast
            && first.isExpanded == second.isExpanded
    }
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

/// What Context Awareness does now, what it last saw, and what the day went to so far.
struct ContextAwarenessPopoverView: View {
    // MARK: - Types

    /// What a change of makes the popover read the history again.
    private struct Request: Equatable {
        let context: MemoryAccessContext
        let isWatching: Bool
        var revision = 0
    }

    // MARK: - Static Variables

    private static let entryLimit = 60
    private static let episodeLimit = 3
    /// How long a run of changes to the history has to rest before it is read again.
    static let changeDelay: Duration = .milliseconds(300)

    // MARK: - Variables

    let watcher: OhmMenuBarWatcher
    @State private var latest: ContextEntry?
    @State private var episodes: [ContextEpisode] = []
    @State private var revision = 0

    /// Why there is nothing to show, while Context Awareness isn't watching.
    private var closedMessage: LocalizedStringKey? {
        switch watcher.status {
        case .off: "Remember your recent pages, apps, and drafts locally on this Mac."
        case .paused: "Nothing is recorded during a pause."
        case .privateSpace: "The history stays closed in a Private Space."
        case .lockedSpace: "The history stays closed in a Locked Space."
        case .needsScreenRecording, .active: nil
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let closedMessage {
                Text(closedMessage).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                if watcher.status == .needsScreenRecording { ContextAwarenessPermissionBanner(watcher: watcher) }
                TimelineView(.everyMinute) { _ in now(at: Date()) }
                if !episodes.isEmpty { today }
                actions
            }
            if watcher.dictation.preferences.isDictationEnabled { ContextDictationControl(watcher: watcher) }
            Divider()
            HStack {
                ContextAwarenessPauseMenu(watcher: watcher)
                Spacer()
                Button("Open History…") { watcher.openSettings() }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .task(
            id: Request(context: watcher.accessContext, isWatching: watcher.status.isWatching, revision: revision)
        ) { await load() }
        .onReceive(
            NotificationCenter.default.publisher(for: ActivityWatcherPreferences.historyDidChangeNotification)
        ) { _ in revision &+= 1 }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Context Awareness").font(.headline).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            // The banner below says it at length, and there is no room for both.
            if watcher.status != .needsScreenRecording { ContextAwarenessStatusPill(watcher: watcher) }
            ContextAwarenessSwitch(watcher: watcher).controlSize(.small)
        }
    }

    /// The last thing recorded, or why the last thing looked at wasn't.
    private func now(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let event = watcher.lastEvent { ActivityEventRow(event: event, now: date) }
            if let latest {
                ContextAwarenessLatestRow(watcher: watcher, entry: latest, now: date)
            } else if watcher.lastEvent?.explanation == nil {
                Text("What you use next appears here.").foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var today: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Today").font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 2)
            ForEach(episodes) { episode in
                ContextEpisodeRow(
                    watcher: watcher, episode: episode, isFirst: episode.id == episodes.first?.id,
                    isLast: episode.id == episodes.last?.id, summaryLines: 1, iconSize: 16,
                    ask: { watcher.askHistory(about: episode) }
                ) { watcher.openSettings(showing: episode) }
            }
            .padding(.leading, -10)
        }
    }

    @ViewBuilder
    private var actions: some View {
        let showsMeeting = watcher.canRecordMeetings || watcher.meetingAudio.liveStatus != nil
        if watcher.canAskHistory || showsMeeting {
            VStack(alignment: .leading, spacing: 0) {
                if watcher.canAskHistory {
                    ContextAwarenessActionRow {
                        watcher.askHistory()
                    } label: {
                        Label("Ask About Your History", systemImage: "sparkles")
                    }
                }
                if showsMeeting { ContextMeetingControl(watcher: watcher) }
            }
            .padding(.horizontal, -10)
        }
    }

    // MARK: - Actions - Data

    private func load() async {
        guard watcher.status.isWatching else {
            (latest, episodes) = (nil, [])
            return
        }
        if revision > 0 { try? await Task.sleep(for: Self.changeDelay) }
        guard !Task.isCancelled, let day = Calendar.current.dateInterval(of: .day, for: Date()) else { return }
        let entries = await watcher.entries(limit: Self.entryLimit, since: day.start)
        var made = await ContextEpisode.makeInBackground(from: entries, day: day)
        guard !Task.isCancelled else { return }
        // The oldest may have begun before the entries read here.
        if entries.count == Self.entryLimit, made.count > 1 { made.removeLast() }
        (latest, episodes) = (entries.first, Array(made.prefix(Self.episodeLimit)))
    }
}

/// The last thing recorded, which one click keeps out from now on.
private struct ContextAwarenessLatestRow: View {
    // MARK: - Variables

    let watcher: OhmMenuBarWatcher
    let entry: ContextEntry
    let now: Date

    // MARK: - Body

    var body: some View {
        let subject = ActivitySubject(entry)
        let isExcluded = watcher.isExcluded(subject)
        let heading = entry.discreetHeading
        HStack(spacing: 8) {
            ActivityAppIcon(app: entry.app, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: heading).fontWeight(.medium).lineLimit(1)
                HStack(spacing: 4) {
                    Text(verbatim: entry.place(beside: heading)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: "· \(entry.lastSeenAt.ago(at: now))").monospacedDigit().fixedSize()
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button(isExcluded ? "Include" : "Exclude") { watcher.setExcluded(!isExcluded, subject) }
                .controlSize(.small)
                .help(isExcluded ? "Include \(subject.name)" : "Exclude \(subject.name)")
        }
    }
}

/// Something to do from the menu bar, as wide as the popover.
private struct ContextAwarenessActionRow<Content: View>: View {
    // MARK: - Variables

    let action: () -> Void
    @ViewBuilder let label: () -> Content
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        OrbitFlyoutRow(isSelected: false, isHighlighted: isHovered, isAction: true, action: action, leading: label) {
            EmptyView()
        }
        .labelStyle(ContextAwarenessActionLabel())
        .onHover { isHovered = $0 }
    }
}

/// Lines the titles up under each other, whatever the width of their symbols.
private struct ContextAwarenessActionLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: 18)
            configuration.title
        }
    }
}

/// Records a meeting, and holds what can be done with it while it lasts and once it ended.
private struct ContextMeetingControl: View {
    // MARK: - Variables

    let watcher: OhmMenuBarWatcher

    // MARK: - Body

    var body: some View {
        let audio = watcher.meetingAudio
        ContextAwarenessActionRow {
            if audio.isActive { watcher.stopMeeting() } else { watcher.recordMeeting() }
        } label: {
            Label {
                HStack(spacing: 6) {
                    if audio.isActive {
                        Text("Stop Meeting")
                        if let start = audio.startedAt {
                            Text(start, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                            OhmVoiceLevelBars(isActive: true, label: "Microphone level") { audio.microphoneLevel }
                        }
                    } else {
                        Text(verbatim: audio.isBusy ? audio.liveStatus ?? "" : String(localized: "Record Meeting"))
                    }
                }
            } icon: {
                Image(systemName: audio.isActive ? "stop.fill" : "record.circle")
                    .foregroundStyle(OhmStatusTone.danger.color)
            }
        }
        .disabled(audio.isBusy)
        if audio.isActive {
            ContextAwarenessActionRow {
                if audio.isPaused { watcher.resumeMeeting() } else { watcher.pauseMeeting() }
            } label: {
                Label(
                    audio.isPaused ? "Resume Meeting" : "Pause Meeting",
                    systemImage: audio.isPaused ? "play.fill" : "pause.fill")
            }
        }
        if audio.isActive || audio.finished != nil {
            ContextAwarenessActionRow {
                watcher.showMeetingOverlay()
            } label: {
                Label("Show Transcript", systemImage: "text.bubble")
            }
        }
        if watcher.canSummarizeMeeting {
            ContextAwarenessActionRow {
                watcher.summarizeMeeting()
            } label: {
                Label("Summarize Meeting", systemImage: "list.bullet.clipboard")
            }
        }
        if audio.isActive { OhmVoiceSystemAudioHint(watcher: watcher).padding(.horizontal, 10) }
        if let message = audio.errorMessage {
            Text(verbatim: message).font(.subheadline).foregroundStyle(OhmStatusTone.warning.color)
                .padding(.horizontal, 10)
        }
    }
}

/// Starts a dictation, with the mode it begins in and the shortcut that does the same.
private struct ContextDictationControl: View {
    // MARK: - Variables

    let watcher: OhmMenuBarWatcher

    // MARK: - Body

    var body: some View {
        let dictation = watcher.dictation
        HStack(spacing: 8) {
            ContextAwarenessActionRow {
                watcher.dictate()
            } label: {
                Label {
                    HStack(spacing: 6) {
                        Text("Dictate")
                        Text(verbatim: dictation.preferences.shortcut.title).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "mic")
                }
            }
            .disabled(dictation.phase.isLive)
            OhmVoiceModeMenu(dictation: dictation)
        }
        .padding(.leading, -10)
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
