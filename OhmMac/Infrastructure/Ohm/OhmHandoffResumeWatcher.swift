import AppKit
import Foundation
import OhmAgentRuntime
import OhmCore

/// Watches a tab handed to the person via `browser_show(reason:)` and automatically resumes the chat once the page
/// settles after a meaningful change (closing a confirmation dialog, solving a CAPTCHA, or completing sign-in).
@MainActor
final class OhmHandoffResumeWatcher {
    // MARK: - Types

    /// Lightweight, secret-free snapshot of a handed-off page used to detect changes without reading input values.
    struct PageState: Equatable, Sendable {
        let url: String
        let navigationCount: Int
        let dialogCount: Int
        let textLength: Int
        let textHead: String
        let textTail: String
        let isLoading: Bool
        let isTypingInTextField: Bool
        let hasVisibleAuthInput: Bool
        let hasUnsolvedCaptcha: Bool
        let hasDigest: Bool

        static func fallback(url: String, navigationCount: Int, isLoading: Bool) -> Self {
            Self(
                url: url, navigationCount: navigationCount, dialogCount: 0, textLength: 0, textHead: "",
                textTail: "", isLoading: isLoading, isTypingInTextField: false, hasVisibleAuthInput: false,
                hasUnsolvedCaptcha: false, hasDigest: false)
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
        let generation: UInt64?
    }

    private struct DigestPayload: Decodable {
        let href: String?
        let dialogs: Int?
        let len: Int?
        let head: String?
        let tail: String?
        let typing: Bool?
        let visibleAuth: Bool?
        let unsolvedCaptcha: Bool?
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
        var didTurnComplete = false
        var isPolling = false
        var baseline: PageState?
        var userInteractedOnPage = false
        var lastInteractionAt: ContinuousClock.Instant?
        var navigationChangedAt: ContinuousClock.Instant?
        var lastObservedURL = ""
        var lastObservedNavCount = 0
        var baselineTask: Task<Void, Never>?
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
    private static let baselineRetryInterval: Duration = .milliseconds(250)
    private static let maxWatchDuration: Duration = .seconds(600)
    private nonisolated static let interactionSettleSeconds: TimeInterval = 1.5
    private nonisolated static let typingSettleSeconds: TimeInterval = 4.0
    private nonisolated static let navigationSettleSeconds: TimeInterval = 1.2
    private nonisolated static let minimumTextDelta = 16
    private static let digestTimeout: Duration = .milliseconds(500)
    private static let events: NSEvent.EventTypeMask = [
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown,
    ]

    /// Read-only isolated-world probe capturing page structure and challenge state without reading input values.
    static let digestScript = """
        return (() => {
          const isShown = (el) => {
            if (!el || !el.isConnected) return false;
            const style = getComputedStyle(el);
            if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return false;
            const r = el.getBoundingClientRect();
            return r.width > 1 && r.height > 1;
          };
          const dialogs = Array.from(document.querySelectorAll(
            'dialog[open],[role="dialog"],[role="alertdialog"],[aria-modal="true"]'
          )).filter(isShown).length;
          const text = (document.body?.innerText || '').replace(/\\s+/g, ' ').trim();
          const el = document.activeElement;
          const tag = (el?.tagName || '').toUpperCase();
          const type = (el?.getAttribute?.('type') || '').toLowerCase();
          const nonTextTypes = new Set(['button','submit','reset','checkbox','radio','file','hidden','image','range','color']);
          const typing = !!(el && (
            (tag === 'INPUT' && !nonTextTypes.has(type)) || tag === 'TEXTAREA' || el.isContentEditable
          ));
          const authRe = /(^|[^a-z])(otp|totp|2fa|mfa|passcode|verification.?code|security.?code|one.?time)([^a-z]|$)/;
          const visibleAuth = Array.from(document.querySelectorAll('input')).some((input) => {
            if (!isShown(input)) return false;
            const t = (input.getAttribute('type') || 'text').toLowerCase();
            if (t === 'password') return true;
            if (nonTextTypes.has(t)) return false;
            const ac = (input.getAttribute('autocomplete') || '').toLowerCase();
            if (ac.includes('one-time-code') || ac.includes('current-password')) return true;
            const rawHint = (input.name || '') + ' ' + (input.id || '') + ' ' + (input.getAttribute('aria-label') || '');
            const hint = rawHint.replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase();
            return authRe.test(hint);
          });
          const captchaKind = (src) => {
            if (src.includes('recaptcha')) return 'recaptcha';
            if (src.includes('hcaptcha')) return 'hcaptcha';
            if (src.includes('turnstile') || src.includes('challenges.cloudflare')) return 'turnstile';
            return null;
          };
          const tokenSelector = {
            recaptcha: 'textarea[name="g-recaptcha-response"]',
            hcaptcha: 'textarea[name="h-captcha-response"]',
            turnstile: 'input[name="cf-turnstile-response"]'
          };
          const captchaIframes = Array.from(document.querySelectorAll(
            'iframe[src*="recaptcha"],iframe[src*="hcaptcha"],iframe[src*="turnstile"],iframe[src*="challenges.cloudflare"]'
          )).filter((frame) => {
            if (!isShown(frame)) return false;
            const src = (frame.getAttribute('src') || '').toLowerCase();
            if (src.includes('size=invisible') || src.includes('/badge')) return false;
            const r = frame.getBoundingClientRect();
            return r.width >= 120 && r.height >= 50;
          });
          const framesByKind = { recaptcha: 0, hcaptcha: 0, turnstile: 0 };
          let unsolvedCaptcha = false;
          for (const frame of captchaIframes) {
            const kind = captchaKind((frame.getAttribute('src') || '').toLowerCase());
            if (!kind) continue;
            framesByKind[kind] += 1;
            const scope = frame.closest('form') || frame.parentElement;
            const scoped = scope ? Array.from(scope.querySelectorAll(tokenSelector[kind])) : [];
            if (scoped.length > 0 && !scoped.some((f) => ((f.value || '').trim().length > 0))) {
              unsolvedCaptcha = true;
            }
          }
          if (!unsolvedCaptcha) {
            for (const kind of Object.keys(framesByKind)) {
              if (framesByKind[kind] === 0) continue;
              const solvedCount = Array.from(document.querySelectorAll(tokenSelector[kind]))
                .filter((f) => ((f.value || '').trim().length > 0)).length;
              if (solvedCount < framesByKind[kind]) {
                unsolvedCaptcha = true;
                break;
              }
            }
          }
          return JSON.stringify({
            href: location.href,
            dialogs,
            len: text.length,
            head: text.slice(0, 800),
            tail: text.slice(-400),
            typing,
            visibleAuth,
            unsolvedCaptcha,
            ready: document.readyState
          });
        })();
        """

    // MARK: - Variables

    private let resolvePage: @MainActor (UUID) -> BrowserPage?
    private let isPageAllowed: @MainActor (_ threadID: UUID, _ tabID: UUID) -> Bool
    private let isThreadIdle: @MainActor (UUID) -> Bool
    private let onChanged: @MainActor () -> Void
    private let onReady: @MainActor (WakeEvent) -> Void
    private var watchesByThread: [UUID: Watch] = [:]
    private nonisolated(unsafe) var monitor: Any?

    // MARK: - Initializers

    init(
        resolvePage: @escaping @MainActor (UUID) -> BrowserPage?,
        isPageAllowed: @escaping @MainActor (_ threadID: UUID, _ tabID: UUID) -> Bool,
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

    deinit {
        if let monitor {
            DispatchQueue.main.async { NSEvent.removeMonitor(monitor) }
        }
    }

    // MARK: - Actions - Pure Evaluation

    /// Decides whether a watched handoff page has settled after a meaningful user-driven change.
    nonisolated static func evaluate(_ input: ReadinessInput) -> ReadinessDecision {
        guard input.isTurnIdle, !input.current.isLoading, input.current.hasDigest else { return .wait }
        if let sinceInteraction = input.secondsSinceLastInteraction, sinceInteraction < interactionSettleSeconds {
            return .wait
        }
        if input.current.isTypingInTextField {
            guard let sinceInteraction = input.secondsSinceLastInteraction, sinceInteraction >= typingSettleSeconds
            else { return .wait }
        }
        // Keep waiting while an unsolved CAPTCHA challenge is still on screen.
        if input.current.hasUnsolvedCaptcha { return .wait }

        let navigated =
            input.current.navigationCount > input.baseline.navigationCount || input.current.url != input.baseline.url
        if navigated {
            guard (input.secondsSinceNavigation ?? 0) >= navigationSettleSeconds else { return .wait }
            // Ignore unattended background redirects unless the baseline was an auth/CAPTCHA challenge (for passkeys
            // or OS-sheet logins that complete without clicking inside the web view).
            let mayCompleteWithoutWebClick = input.baseline.hasVisibleAuthInput || input.baseline.hasUnsolvedCaptcha
            guard input.userInteractedOnPage || mayCompleteWithoutWebClick else { return .wait }
            // Multi-step sign-in (e.g. email -> password -> 2FA code screen): keep waiting while an auth form is still
            // visible on the new page.
            if input.current.hasVisibleAuthInput { return .wait }
            return .resume(changeDescription: "the page navigated")
        }

        // Same-page CAPTCHA solved (challenge disappeared or response token populated), unless an auth form remains.
        if input.baseline.hasUnsolvedCaptcha, !input.current.hasUnsolvedCaptcha,
            !input.current.hasVisibleAuthInput, !input.current.isTypingInTextField,
            input.userInteractedOnPage, (input.secondsSinceLastInteraction ?? 0) >= interactionSettleSeconds
        {
            return .resume(changeDescription: "the verification challenge updated")
        }

        guard input.userInteractedOnPage,
            let sinceInteraction = input.secondsSinceLastInteraction,
            sinceInteraction >= interactionSettleSeconds,
            !input.current.isTypingInTextField,
            !input.current.hasVisibleAuthInput,
            input.baseline.hasDigest
        else { return .wait }

        if input.current.dialogCount < input.baseline.dialogCount {
            return .resume(changeDescription: "a dialog closed")
        }
        // Opening a new dialog (such as a confirmation or error modal) is never completion.
        if input.current.dialogCount > input.baseline.dialogCount {
            return .wait
        }
        let textChanged =
            input.current.textHead != input.baseline.textHead
            || input.current.textTail != input.baseline.textTail
            || abs(input.current.textLength - input.baseline.textLength) >= minimumTextDelta
        if textChanged {
            return .resume(changeDescription: "the page updated")
        }
        return .wait
    }

    // MARK: - Actions - Lifecycle

    /// Captures the pre-handoff baseline for `tabID` while `turnID` is still running. Polling begins only after
    /// `markTurnCompleted` and `activateOrCancelOnFinish` run cleanly.
    func arm(threadID: UUID, turnID: UUID, tabID: UUID, reason: String, generation: UInt64?) {
        cancel(threadID: threadID)
        guard isPageAllowed(threadID, tabID), let page = resolvePage(tabID) else { return }
        let host = page.live.documentURL?.host() ?? ""
        let watch = Watch(
            threadID: threadID, turnID: turnID, tabID: tabID, host: host, reason: reason, generation: generation)
        let initialURL = page.live.url ?? page.live.pendingURL ?? ""
        let initialNav = page.committedNavigationCount
        let initialLoading = page.live.isLoading || page.live.pendingURL != nil
        watch.lastObservedURL = initialURL
        watch.lastObservedNavCount = initialNav
        watch.baseline = .fallback(url: initialURL, navigationCount: initialNav, isLoading: initialLoading)
        watchesByThread[threadID] = watch
        installEventMonitorIfNeeded()
        // Capture full DOM digest immediately, retrying briefly while loading or before the user clicks.
        watch.baselineTask = Task { @MainActor [weak self, weak watch] in
            for _ in 0..<8 {
                guard !Task.isCancelled, let self, let watch, self.watchesByThread[threadID] === watch else { return }
                guard !watch.userInteractedOnPage else { return }
                if let state = await self.sample(threadID: threadID, tabID: tabID),
                    self.watchesByThread[threadID] === watch,
                    !watch.userInteractedOnPage,
                    !state.isLoading, state.hasDigest
                {
                    watch.baseline = state
                    watch.lastObservedURL = state.url
                    watch.lastObservedNavCount = state.navigationCount
                    return
                }
                try? await Task.sleep(for: Self.baselineRetryInterval)
            }
        }
    }

    /// Marks that `turnID` completed cleanly; polling starts once `activateOrCancelOnFinish` runs after post-turn
    /// hooks and cleanup finish.
    func markTurnCompleted(threadID: UUID, turnID: UUID) {
        guard let watch = watchesByThread[threadID], watch.turnID == turnID else { return }
        watch.didTurnComplete = true
    }

    /// Starts polling for a completed handoff turn, or drops the watch if the turn failed, stopped, or was redirected.
    func activateOrCancelOnFinish(threadID: UUID, turnID: UUID) {
        guard let watch = watchesByThread[threadID], watch.turnID == turnID else { return }
        guard watch.didTurnComplete, isPageAllowed(threadID, watch.tabID), resolvePage(watch.tabID) != nil else {
            cancel(threadID: threadID)
            return
        }
        guard !watch.isPolling else { return }
        watch.isPolling = true
        onChanged()
        startPolling(watch)
    }

    func pendingWatches(in threadID: UUID) -> [PendingWatch] {
        guard let watch = watchesByThread[threadID], watch.isPolling else { return [] }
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
        let wasVisible = watch.isPolling
        watch.baselineTask?.cancel()
        watch.baselineTask = nil
        watch.pollTask?.cancel()
        watch.pollTask = nil
        removeEventMonitorIfUnused()
        if wasVisible { onChanged() }
    }

    func cancelAll() {
        let hadVisible = watchesByThread.values.contains(where: \.isPolling)
        for watch in watchesByThread.values {
            watch.baselineTask?.cancel()
            watch.baselineTask = nil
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
                guard OhmAIFeatures.shared.isEnabled, self.isPageAllowed(watch.threadID, watch.tabID) else {
                    self.cancel(threadID: watch.threadID)
                    return
                }
                // Post-turn hooks or visual repair may still be finishing briefly; wait rather than cancelling.
                guard self.isThreadIdle(watch.threadID) else { continue }
                guard let current = await self.sample(threadID: watch.threadID, tabID: watch.tabID) else {
                    self.cancel(threadID: watch.threadID)
                    return
                }
                guard self.watchesByThread[watch.threadID] === watch else { return }
                guard self.isPageAllowed(watch.threadID, watch.tabID) else {
                    self.cancel(threadID: watch.threadID)
                    return
                }
                guard self.isThreadIdle(watch.threadID) else { continue }
                // Upgrade a fallback baseline once the first full digest arrives before any user interaction.
                if let existing = watch.baseline, !existing.hasDigest, !watch.userInteractedOnPage,
                    !current.isLoading, current.hasDigest
                {
                    watch.baseline = current
                    watch.lastObservedURL = current.url
                    watch.lastObservedNavCount = current.navigationCount
                    watch.navigationChangedAt = nil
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
                        isTurnIdle: true))
                if case .resume(let changeDescription) = decision {
                    let event = WakeEvent(
                        id: watch.id, threadID: watch.threadID, tabID: watch.tabID, host: watch.host,
                        reason: watch.reason, changeDescription: changeDescription, generation: watch.generation)
                    self.cancel(threadID: watch.threadID)
                    self.onReady(event)
                    return
                }
            }
        }
    }

    private func sample(threadID: UUID, tabID: UUID) async -> PageState? {
        guard isPageAllowed(threadID, tabID), let page = resolvePage(tabID), !page.enginePage.closed else {
            return nil
        }
        let url = page.live.url ?? page.live.pendingURL ?? ""
        let navCount = page.committedNavigationCount
        let isLoading = page.live.isLoading || page.live.pendingURL != nil
        guard !isLoading else {
            return .fallback(url: url, navigationCount: navCount, isLoading: true)
        }
        guard
            let evaluated = await page.enginePage.evaluate(
                Self.digestScript, in: .agent, timeout: Self.digestTimeout),
            isPageAllowed(threadID, tabID),
            evaluated.error == nil,
            let raw = evaluated.json,
            let inner = (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? Optional(raw),
            let payload = try? JSONDecoder().decode(DigestPayload.self, from: Data(inner.utf8))
        else {
            guard isPageAllowed(threadID, tabID) else { return nil }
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
            hasVisibleAuthInput: payload.visibleAuth ?? false,
            hasUnsolvedCaptcha: payload.unsolvedCaptcha ?? false,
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

    func noteInteractionForTesting(threadID: UUID, at instant: ContinuousClock.Instant = .now) {
        guard let watch = watchesByThread[threadID] else { return }
        watch.userInteractedOnPage = true
        watch.lastInteractionAt = instant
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
