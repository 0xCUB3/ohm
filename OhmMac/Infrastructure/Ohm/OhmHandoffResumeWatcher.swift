import AppKit
import Foundation
import OhmAgentRuntime
import OhmCore

/// Watches a tab handed to the person via `browser_show(reason:)` and automatically resumes the chat once they finish
/// the requested step (clicking a confirmation button, completing 2FA/CAPTCHA, or signing in).
@MainActor
final class OhmHandoffResumeWatcher {
    // MARK: - Types

    /// Lightweight, secret-free snapshot of a handed-off page used to detect completion without reading input values.
    struct PageState: Equatable, Sendable {
        let url: String
        let navigationCount: Int
        let dialogCount: Int
        let textLength: Int
        let textHead: String
        let textTail: String
        let isLoading: Bool
        let isTypingInTextField: Bool
        let isFocusedOnAuthOrCodeField: Bool
        let hasDigest: Bool

        static func fallback(url: String, navigationCount: Int, isLoading: Bool) -> Self {
            Self(
                url: url, navigationCount: navigationCount, dialogCount: 0, textLength: 0, textHead: "",
                textTail: "", isLoading: isLoading, isTypingInTextField: false, isFocusedOnAuthOrCodeField: false,
                hasDigest: false)
        }
    }

    struct ReadinessInput: Equatable, Sendable {
        let baseline: PageState
        let current: PageState
        let userInteractedOnPage: Bool
        let secondsSinceLastInteraction: TimeInterval?
        let secondsSinceNavigation: TimeInterval?
        let isTurnIdle: Bool
    }

    enum ReadinessDecision: Equatable, Sendable {
        case wait
        case resume(changeDescription: String)
    }

    struct PendingWatch: Identifiable, Equatable, Sendable {
        let id: UUID
        let threadID: UUID
        let tabID: UUID
        let host: String
        let reason: String
        let startedAt: Date

        var title: String {
            host.isEmpty ? String(localized: "Waiting on page") : String(localized: "Waiting on \(host)")
        }
    }

    struct WakeEvent: Sendable {
        let id: UUID
        let threadID: UUID
        let tabID: UUID
        let host: String
        let reason: String
        let changeDescription: String
        let url: String
        let generation: UInt64?
    }

    private struct DigestPayload: Decodable {
        let href: String?
        let dialogs: Int?
        let len: Int?
        let head: String?
        let tail: String?
        let typing: Bool?
        let authField: Bool?
        let ready: String?
    }

    private final class Watch {
        let id = UUID()
        let threadID: UUID
        let turnID: UUID
        let tabID: UUID
        let host: String
        let reason: String
        let generation: UInt64?
        let startedAt = Date.now
        let createdMonotonic = ContinuousClock.now
        var isTurnIdle = false
        var baseline: PageState?
        var userInteractedOnPage = false
        var lastInteractionAt: ContinuousClock.Instant?
        var navigationChangedAt: ContinuousClock.Instant?
        var lastObservedURL = ""
        var lastObservedNavCount = 0
        var pollTask: Task<Void, Never>?

        init(threadID: UUID, turnID: UUID, tabID: UUID, host: String, reason: String, generation: UInt64?) {
            self.threadID = threadID
            self.turnID = turnID
            self.tabID = tabID
            self.host = host
            self.reason = reason
            self.generation = generation
        }
    }

    // MARK: - Static Variables

    private static let pollInterval: Duration = .milliseconds(500)
    private static let maxWatchDuration: Duration = .seconds(600)
    private nonisolated static let interactionSettleSeconds: TimeInterval = 1.5
    private nonisolated static let typingSettleSeconds: TimeInterval = 4.0
    private nonisolated static let navigationSettleSeconds: TimeInterval = 1.2
    private nonisolated static let minimumTextDelta = 16
    private static let digestTimeout: Duration = .milliseconds(500)
    private static let events: NSEvent.EventTypeMask = [
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown,
    ]

    /// Read-only isolated-world probe capturing page structure and focus state without reading form input values.
    static let digestScript = """
        return (() => {
          const dialogs = document.querySelectorAll(
            'dialog[open],[role="dialog"],[role="alertdialog"],[aria-modal="true"]'
          ).length;
          const text = (document.body?.innerText || '').replace(/\\s+/g, ' ').trim();
          const el = document.activeElement;
          const tag = (el?.tagName || '').toUpperCase();
          const type = (el?.getAttribute?.('type') || '').toLowerCase();
          const nonTextTypes = new Set(['button','submit','reset','checkbox','radio','file','hidden','image','range','color']);
          const typing = !!(el && (
            (tag === 'INPUT' && !nonTextTypes.has(type)) || tag === 'TEXTAREA' || el.isContentEditable
          ));
          const ac = (el?.getAttribute?.('autocomplete') || '').toLowerCase();
          const hint = ((el?.name || '') + ' ' + (el?.id || '') + ' ' + (el?.getAttribute?.('aria-label') || '')).toLowerCase();
          const hasCaptcha = !!document.querySelector(
            'iframe[src*="recaptcha"],iframe[src*="hcaptcha"],iframe[src*="turnstile"],iframe[src*="challenges.cloudflare"]'
          );
          const authField = hasCaptcha || (typing && (
            type === 'password' || ac.includes('one-time-code') || ac.includes('current-password')
            || /\\b(otp|2fa|mfa|passcode|verification.?code|security.?code)\\b/.test(hint)
          ));
          return JSON.stringify({
            href: location.href,
            dialogs,
            len: text.length,
            head: text.slice(0, 800),
            tail: text.slice(-400),
            typing,
            authField,
            ready: document.readyState
          });
        })();
        """

    // MARK: - Variables

    private let resolvePage: @MainActor (UUID) -> BrowserPage?
    private let isPageAllowed: @MainActor (UUID) -> Bool
    private let isThreadIdle: @MainActor (UUID) -> Bool
    private let onChanged: @MainActor () -> Void
    private let onReady: @MainActor (WakeEvent) -> Void
    private var watchesByThread: [UUID: Watch] = [:]
    private var monitor: Any?

    // MARK: - Initializers

    init(
        resolvePage: @escaping @MainActor (UUID) -> BrowserPage?,
        isPageAllowed: @escaping @MainActor (UUID) -> Bool,
        isThreadIdle: @escaping @MainActor (UUID) -> Bool,
        onChanged: @escaping @MainActor () -> Void,
        onReady: @escaping @MainActor (WakeEvent) -> Void
    ) {
        self.resolvePage = resolvePage
        self.isPageAllowed = isPageAllowed
        self.isThreadIdle = isThreadIdle
        self.onChanged = onChanged
        self.onReady = onReady
    }

    // MARK: - Actions - Pure Evaluation

    /// Decides whether a watched handoff page has settled after a meaningful user-completed change.
    nonisolated static func evaluate(_ input: ReadinessInput) -> ReadinessDecision {
        guard input.isTurnIdle, !input.current.isLoading else { return .wait }
        if let sinceInteraction = input.secondsSinceLastInteraction, sinceInteraction < interactionSettleSeconds {
            return .wait
        }
        if input.current.isTypingInTextField {
            guard let sinceInteraction = input.secondsSinceLastInteraction, sinceInteraction >= typingSettleSeconds
            else { return .wait }
        }

        let navigated =
            input.current.navigationCount > input.baseline.navigationCount || input.current.url != input.baseline.url
        if navigated {
            guard (input.secondsSinceNavigation ?? 0) >= navigationSettleSeconds else { return .wait }
            // Multi-step sign-in (e.g. password -> 2FA code screen): keep waiting while an auth/CAPTCHA challenge is
            // active unless the user interacted and settled past it.
            if input.current.isFocusedOnAuthOrCodeField { return .wait }
            return .resume(changeDescription: "navigated to \(input.current.url)")
        }

        guard input.userInteractedOnPage,
            let sinceInteraction = input.secondsSinceLastInteraction,
            sinceInteraction >= interactionSettleSeconds,
            !input.current.isTypingInTextField,
            !input.current.isFocusedOnAuthOrCodeField,
            input.baseline.hasDigest, input.current.hasDigest
        else { return .wait }

        if input.current.dialogCount != input.baseline.dialogCount {
            let detail =
                input.current.dialogCount < input.baseline.dialogCount ? "confirmation completed" : "dialog updated"
            return .resume(changeDescription: detail)
        }
        let textChanged =
            input.current.textHead != input.baseline.textHead
            || input.current.textTail != input.baseline.textTail
            || abs(input.current.textLength - input.baseline.textLength) >= minimumTextDelta
        if textChanged {
            return .resume(changeDescription: "page updated")
        }
        return .wait
    }

    // MARK: - Actions - Lifecycle

    /// Captures the pre-handoff baseline for `tabID` while `turnID` is still running. Polling starts once
    /// `markTurnCompleted(threadID:turnID:)` fires.
    func arm(threadID: UUID, turnID: UUID, tabID: UUID, reason: String, generation: UInt64?) {
        cancel(threadID: threadID)
        guard isPageAllowed(tabID), let page = resolvePage(tabID) else { return }
        let host = page.live.documentURL?.host() ?? ""
        let watch = Watch(
            threadID: threadID, turnID: turnID, tabID: tabID, host: host, reason: reason, generation: generation)
        watch.lastObservedURL = page.live.url ?? ""
        watch.lastObservedNavCount = page.committedNavigationCount
        watchesByThread[threadID] = watch
        installEventMonitorIfNeeded()
        Task { @MainActor [weak self, weak watch] in
            guard let self, let watch, self.watchesByThread[threadID] === watch else { return }
            let state = await self.sample(tabID: tabID)
            guard self.watchesByThread[threadID] === watch else { return }
            if let state, !state.isLoading {
                watch.baseline = state
                watch.lastObservedURL = state.url
                watch.lastObservedNavCount = state.navigationCount
            }
        }
    }

    /// Activates polling for an armed handoff watch once the agent's handoff turn finishes cleanly.
    func markTurnCompleted(threadID: UUID, turnID: UUID) {
        guard let watch = watchesByThread[threadID], watch.turnID == turnID, !watch.isTurnIdle else { return }
        guard isPageAllowed(watch.tabID), resolvePage(watch.tabID) != nil else {
            cancel(threadID: threadID)
            return
        }
        watch.isTurnIdle = true
        onChanged()
        startPolling(watch)
    }

    /// Drops an armed watch whose turn ended without completing (stopped, failed, or redirected).
    func cancelIfNotTurnIdle(threadID: UUID, turnID: UUID) {
        guard let watch = watchesByThread[threadID], watch.turnID == turnID, !watch.isTurnIdle else { return }
        cancel(threadID: threadID)
    }

    func pendingWatches(in threadID: UUID) -> [PendingWatch] {
        guard let watch = watchesByThread[threadID], watch.isTurnIdle else { return [] }
        return [
            PendingWatch(
                id: watch.id, threadID: watch.threadID, tabID: watch.tabID, host: watch.host, reason: watch.reason,
                startedAt: watch.startedAt)
        ]
    }

    @discardableResult
    func cancel(id taskID: String, in threadID: UUID) -> Bool {
        guard let id = UUID(uuidString: taskID), let watch = watchesByThread[threadID], watch.id == id else {
            return false
        }
        cancel(threadID: threadID)
        return true
    }

    func cancel(threadID: UUID) {
        guard let watch = watchesByThread.removeValue(forKey: threadID) else { return }
        let wasVisible = watch.isTurnIdle
        watch.pollTask?.cancel()
        watch.pollTask = nil
        removeEventMonitorIfUnused()
        if wasVisible { onChanged() }
    }

    func cancelAll() {
        let hadVisible = watchesByThread.values.contains(where: \.isTurnIdle)
        for watch in watchesByThread.values {
            watch.pollTask?.cancel()
            watch.pollTask = nil
        }
        watchesByThread.removeAll()
        removeEventMonitorIfUnused()
        if hadVisible { onChanged() }
    }

    // MARK: - Actions - Polling & Sampling

    private func startPolling(_ watch: Watch) {
        watch.pollTask?.cancel()
        watch.pollTask = Task { @MainActor [weak self, weak watch] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard !Task.isCancelled, let self, let watch, self.watchesByThread[watch.threadID] === watch else {
                    return
                }
                if watch.createdMonotonic.duration(to: .now) >= Self.maxWatchDuration {
                    self.cancel(threadID: watch.threadID)
                    return
                }
                guard OhmAIFeatures.shared.isEnabled, self.isPageAllowed(watch.tabID),
                    self.isThreadIdle(watch.threadID),
                    let current = await self.sample(tabID: watch.tabID)
                else {
                    self.cancel(threadID: watch.threadID)
                    return
                }
                guard self.watchesByThread[watch.threadID] === watch else { return }
                if watch.baseline == nil {
                    if !current.isLoading {
                        watch.baseline = current
                        watch.lastObservedURL = current.url
                        watch.lastObservedNavCount = current.navigationCount
                    }
                    continue
                }
                guard let baseline = watch.baseline else { continue }
                if current.url != watch.lastObservedURL || current.navigationCount != watch.lastObservedNavCount {
                    watch.lastObservedURL = current.url
                    watch.lastObservedNavCount = current.navigationCount
                    watch.navigationChangedAt = .now
                }
                let now = ContinuousClock.now
                let sinceInteraction = watch.lastInteractionAt.map { Self.seconds($0.duration(to: now)) }
                let sinceNavigation = watch.navigationChangedAt.map { Self.seconds($0.duration(to: now)) }
                let decision = Self.evaluate(
                    ReadinessInput(
                        baseline: baseline, current: current, userInteractedOnPage: watch.userInteractedOnPage,
                        secondsSinceLastInteraction: sinceInteraction, secondsSinceNavigation: sinceNavigation,
                        isTurnIdle: watch.isTurnIdle))
                if case .resume(let changeDescription) = decision {
                    let event = WakeEvent(
                        id: watch.id, threadID: watch.threadID, tabID: watch.tabID, host: watch.host,
                        reason: watch.reason, changeDescription: changeDescription, url: current.url,
                        generation: watch.generation)
                    self.cancel(threadID: watch.threadID)
                    self.onReady(event)
                    return
                }
            }
        }
    }

    private func sample(tabID: UUID) async -> PageState? {
        guard isPageAllowed(tabID), let page = resolvePage(tabID), !page.enginePage.closed else { return nil }
        let url = page.live.url ?? page.live.pendingURL ?? ""
        let navCount = page.committedNavigationCount
        let isLoading = page.live.isLoading || page.live.pendingURL != nil
        guard !isLoading else {
            return .fallback(url: url, navigationCount: navCount, isLoading: true)
        }
        guard
            let evaluated = await page.enginePage.evaluate(
                Self.digestScript, in: .agent, timeout: Self.digestTimeout),
            evaluated.error == nil,
            let raw = evaluated.json,
            let inner = (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? Optional(raw),
            let payload = try? JSONDecoder().decode(DigestPayload.self, from: Data(inner.utf8))
        else {
            return .fallback(url: url, navigationCount: navCount, isLoading: false)
        }
        let stillLoading = payload.ready == "loading"
        return PageState(
            url: payload.href ?? url,
            navigationCount: navCount,
            dialogCount: payload.dialogs ?? 0,
            textLength: payload.len ?? 0,
            textHead: payload.head ?? "",
            textTail: payload.tail ?? "",
            isLoading: stillLoading,
            isTypingInTextField: payload.typing ?? false,
            isFocusedOnAuthOrCodeField: payload.authField ?? false,
            hasDigest: true)
    }

    // MARK: - Actions - User Activity

    private func installEventMonitorIfNeeded() {
        guard monitor == nil, !watchesByThread.isEmpty else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: Self.events) { [weak self] event in
            MainActor.assumeIsolated { self?.noteUserEvent(event) }
            return event
        }
    }

    private func removeEventMonitorIfUnused() {
        guard watchesByThread.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    private func noteUserEvent(_ event: NSEvent) {
        guard !watchesByThread.isEmpty, let window = event.window else { return }
        let hitView: NSView? =
            event.type == .keyDown
            ? window.firstResponder as? NSView
            : window.contentView.flatMap {
                $0.hitTest($0.superview?.convert(event.locationInWindow, from: nil) ?? .zero)
            }
        guard let hitView else { return }
        let now = ContinuousClock.now
        for watch in watchesByThread.values {
            guard let page = resolvePage(watch.tabID), hitView.isDescendant(of: page.nativeView) else { continue }
            watch.userInteractedOnPage = true
            watch.lastInteractionAt = now
        }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
