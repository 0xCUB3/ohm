import Foundation
import OhmMemory

/// Reads the web page Ohm shows, and the drafts in it, for Context Awareness on both engines.
///
/// One script reads the document once it settles, before the person leaves it, and as they pause writing or submit a
/// form. Between readings the page itself waits for one of those, so nothing here asks it again and again. A reading
/// never touches single-line fields, and leaves out any editor that looks like it holds a secret.
@MainActor
final class ContextWebPageCapture {
    // MARK: - Types

    /// The document a tab shows, as it was when Context Awareness looked.
    struct Source {
        weak var page: BrowserPage?
        let document: Int
        let tabID: UUID
        let spaceID: UUID
        let title: String
        /// The page's own address, which exclusions are checked against.
        let address: URL
        let core: OhmKernel

        /// The address without its trackers, as every address that leaves the browser goes, or what a form put in it.
        @MainActor var recordedAddress: String? {
            (core.linkToCopy(address).url?.absoluteString).map(ActivityPrivateText.redact(address:))
        }

        @MainActor func isSameDocument(as other: Source) -> Bool {
            page != nil && page === other.page && document == other.document
        }

        /// Whether the document's Space is neither private nor locked.
        @MainActor var isReadable: Bool { page?.isOpenToAsk == true }

        /// Whether the tab still shows this document, and it may be read.
        @MainActor var isOpen: Bool { page?.committedNavigationCount == document && isReadable }
    }

    private struct Reading: Decodable, Sendable {
        struct Draft: Decodable, Sendable {
            let key: String
            let label: String
            let text: String
        }

        /// Nil when the page went quiet and has nothing new to say.
        let trigger: ContextCaptureTrigger?
        let host: String
        let text: String
        let isWhole: Bool
        let drafts: [Draft]
    }

    // MARK: - Static Variables

    /// How long a page may take over one reading.
    private static let readingLimit: Duration = .seconds(2)
    /// How long the page waits for something to happen before it answers that nothing did.
    private static let quietMilliseconds = 30_000
    private static let typingIdleMilliseconds = 4_000
    /// Far more than a person reads, and enough to keep a runaway page out of memory.
    private static let maximumLength = 1_000_000
    /// A shorter draft is a word in passing.
    private static let minimumDraftLength = 12
    /// While the person stays, how much a text has to change to be worth keeping again.
    private static let significantChange = (page: 400, draft: 80)

    /// Defines `read(trigger)`, which describes the document and changes nothing in it.
    ///
    /// The text comes from the largest parts of the page that hold no field, editor, frame or shadow tree, because
    /// `innerText` leaves out what is hidden and keeps the lines a person sees.
    private static let reader = #"""
        const limit = \#(maximumLength);
        const editable = '[contenteditable]:not([contenteditable="false" i])';
        const guarded = '[data-ohm-sensitive],[data-ohm-vault-filled]';
        const secretAutocomplete = ['password', 'cc-', 'one-time-code', 'webauthn']
          .map(token => `[autocomplete*="${token}" i]`).join();
        const secretName = new RegExp([
          'pass.?(word|code|phrase|wd)', '\\bpwd\\b', '\\botp\\b', 'one.?time', '(verification|security|auth\\w*).?code',
          'card.?(number|num|no\\b)', 'credit.?card', '\\bcvv', '\\bcvc', '\\bcsc\\b', '\\bssn\\b', 'social.?security',
          '\\bpin\\b', 'pin.?code', 'secret', 'api.?key', 'access.?token', '(seed|recovery).?(phrase|word|code|key)',
        ].join('|'), 'i');
        const read = trigger => {
          let room = limit, isWhole = true;
          const parts = [], editors = [], cuts = new Map(), above = new Set();
          const cut = (node, inside) => {
            cuts.set(node, inside);
            for (let up = node.parentNode; up && !above.has(up); up = up.parentNode) above.add(up);
          };
          const survey = root => {
            for (const el of root.querySelectorAll('*')) {
              if (el.matches(`input,textarea,select,${editable},${guarded}`)) {
                cut(el, []);
                if (el.matches(`textarea,${editable}`) && !el.parentElement?.closest(editable)) editors.push(el);
              } else if (el.shadowRoot) {
                cut(el, [el.shadowRoot]);
                survey(el.shadowRoot);
              } else if (el.localName === 'slot' && el.assignedNodes().length) {
                cut(el, el.assignedNodes());
              } else if (el.matches('iframe,frame')) {
                let body = null;
                try { body = el.contentDocument?.body; } catch {}
                cut(el, body ? [body] : []);
                if (body) survey(body.ownerDocument);
              }
            }
          };
          const isShown = el => el.ownerDocument.defaultView?.getComputedStyle(el).display !== 'none';
          const take = text => {
            text = text.trim();
            if (!text) return;
            if (text.length > room) isWhole = false;
            text = text.slice(0, Math.max(0, room));
            room -= text.length + 1;
            if (text) parts.push(text);
          };
          const visit = node => {
            if (room <= 0) return void (isWhole = false);
            if (node.nodeType === 3) return take(node.data.replace(/\s+/g, ' '));
            if (node.nodeType === 11) return node.childNodes.forEach(visit);
            if (node.nodeType !== 1 || !isShown(node)) return;
            if (cuts.has(node)) cuts.get(node).forEach(visit);
            else if (above.has(node)) node.childNodes.forEach(visit);
            else take(node.innerText ?? '');
          };
          survey(document);
          if (document.body) visit(document.body);

          // A list that draws only the rows on screen is a part of itself.
          const drawsPart = document.querySelector('[role="feed"],[aria-setsize="-1"]')
            || [...document.querySelectorAll('[aria-rowcount]')].some(grid => {
              const rows = Number(grid.getAttribute('aria-rowcount'));
              return rows < 0 || rows > grid.querySelectorAll('[role="row"],tr').length;
            });

          const isSecret = el => {
            if (el.closest(`${guarded},${secretAutocomplete},[hidden],[inert],[aria-hidden="true"]`)) return true;
            const labels = (el.getAttribute('aria-labelledby') ?? '').split(/\s+/)
              .map(id => id && el.getRootNode().getElementById?.(id)?.textContent);
            const names = ['name', 'id', 'placeholder', 'aria-label', 'title', 'data-testid']
              .map(name => el.getAttribute(name)).concat(labels, [...(el.labels ?? [])].map(label => label.textContent));
            if (names.some(name => name && secretName.test(name.replace(/([a-z])([A-Z])/g, '$1 $2')))) return true;
            const style = el.ownerDocument.defaultView?.getComputedStyle(el);
            return (style?.webkitTextSecurity ?? 'none') !== 'none';
          };
          const isUsable = el => {
            const box = el.getBoundingClientRect();
            return box.width >= 8 && box.height >= 8 && !el.disabled && !el.readOnly
              && el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true });
          };
          const known = new Map();
          const drafts = editors.filter(el => isUsable(el) && !isSecret(el)).map(el => {
            const label = el.getAttribute('aria-label') || el.labels?.[0]?.innerText || el.placeholder || '';
            const name = el.getAttribute('name') || el.id || label || el.localName;
            const count = known.get(name) ?? 0;
            known.set(name, count + 1);
            const text = (el.localName === 'textarea' ? el.value : el.innerText) ?? '';
            return { key: count ? `${name}#${count}` : name, label: label.trim().slice(0, 80), text: text.slice(0, limit) };
          });
          return JSON.stringify({
            trigger, host: location.hostname, text: parts.join('\n'), isWhole: isWhole && !drawsPart, drafts
          });
        };

        """#

    /// Reads the document now, after what `reader` defines.
    private static func readNow(_ trigger: ContextCaptureTrigger) -> String {
        reader + "return read('\(trigger.rawValue)');"
    }

    /// Waits in the page until the person pauses writing, submits a form or has scrolled, and reads it then. It hears
    /// that something was written, never what.
    private static let readNext =
        reader + #"""
            return await new Promise(resolve => {
              const stop = new AbortController();
              let idle, hasWritten = false, hasScrolled = false;
              const end = trigger => {
                stop.abort();
                clearTimeout(idle);
                clearTimeout(quiet);
                resolve(trigger ? read(trigger)
                  : JSON.stringify({ trigger: null, host: location.hostname, text: '', isWhole: false, drafts: [] }));
              };
              const quiet = setTimeout(
                () => end(hasWritten ? 'typingIdle' : hasScrolled ? 'scroll' : null), \#(quietMilliseconds));
              const listen = (kind, act) =>
                addEventListener(kind, act, { capture: true, passive: true, signal: stop.signal });
              listen('submit', () => end('formSubmit'));
              listen('scroll', () => { hasScrolled = true; });
              listen('input', () => {
                hasWritten = true;
                clearTimeout(idle);
                idle = setTimeout(() => end('typingIdle'), \#(typingIdleMilliseconds));
              });
            });
            """#

    // MARK: - Variables

    /// Whether a page may be read now, by the gate and the exclusions.
    private let permits: @MainActor (Source) -> Bool
    private let record: @MainActor (ContextCapture) async -> Void
    private var current: Source?
    private var watching: Task<Void, Never>?
    /// How long each text of the current document was when it was last kept, by its draft's key. The page's is "".
    private var keptLengths: [String: Int] = [:]

    // MARK: - Initializers

    init(
        permits: @escaping @MainActor (Source) -> Bool, record: @escaping @MainActor (ContextCapture) async -> Void
    ) {
        (self.permits, self.record) = (permits, record)
    }

    // MARK: - Actions - Following

    /// Keeps what `source` shows and follows it until the person leaves it.
    func follow(_ source: Source) async {
        let isKnown = current.map(source.isSameDocument) ?? false
        if !isKnown {
            leave()
            keptLengths = [:]
        }
        current = source
        await keep(source, trigger: isKnown ? .navigation : .loadSettled)
        // The person may have moved on while the page answered.
        if watching == nil, let current, current.isSameDocument(as: source) { watch() }
    }

    /// Reads the document a last time, unless `source` still shows it.
    func leave(for source: Source? = nil) {
        guard let current else { return }
        if let source, current.isSameDocument(as: source) { return }
        self.current = nil
        watching?.cancel()
        watching = nil
        Task(priority: .utility) { await keep(current, trigger: .tabBlur) }
    }

    /// Reads the document before the navigation the page just started replaces it.
    func navigationDidStart() {
        guard let current else { return }
        Task(priority: .utility) { await keep(current, trigger: .navigation) }
    }

    /// Stops at once, reading nothing more.
    func stop() {
        current = nil
        watching?.cancel()
        watching = nil
        keptLengths = [:]
    }

    private func watch() {
        watching = Task(priority: .utility) { [weak self] in
            let limit = Self.readingLimit + .milliseconds(Self.quietMilliseconds)
            while !Task.isCancelled, let source = self?.current, source.isOpen, let page = source.page {
                guard let reading = await Self.decode(await page.readDocument(Self.readNext, within: limit)) else {
                    try? await Task.sleep(for: .milliseconds(Self.quietMilliseconds))
                    continue
                }
                // A form that was submitted answers on its way out, so what it held is kept though the page is gone.
                guard !Task.isCancelled, let self, source.isReadable, permits(source) else { continue }
                await keep(reading, of: source)
            }
        }
    }

    // MARK: - Actions - Reading

    private func keep(_ source: Source, trigger: ContextCaptureTrigger) async {
        guard source.isOpen, permits(source), let page = source.page else { return }
        let answer = await page.readDocument(Self.readNow(trigger), within: Self.readingLimit)
        // The page may have become another one, or its Space may have locked, while it answered.
        guard let reading = await Self.decode(answer), source.isOpen, permits(source) else { return }
        await keep(reading, of: source)
    }

    private nonisolated static func decode(_ answer: String?) async -> Reading? {
        answer.flatMap { try? JSONDecoder().decode(Reading.self, from: Data($0.utf8)) }
    }

    private func keep(_ reading: Reading, of source: Source) async {
        guard let trigger = reading.trigger, reading.host == source.address.host() ?? "" else { return }
        let secrets = OhmAgentVaultController.active?.recentSecrets(forTab: source.tabID) ?? []
        func capture(
            _ kind: ContextCaptureKind, _ text: String, title: String, coverage: ContextCoverage, key: String? = nil
        ) async {
            await record(
                ContextCapture(
                    spaceID: source.spaceID, kind: kind, bundleID: Bundle.main.bundleIdentifier ?? "",
                    appName: ProductIdentity.name, canonicalURL: source.recordedAddress, title: title,
                    text: await ActivityPrivateText.redact(text, knownSecrets: secrets), trigger: trigger,
                    coverage: coverage, sourceKey: key))
        }
        if reading.text.isEmpty {
            await capture(.webPage, source.title, title: source.title, coverage: .visible)
        } else if isWorthKeeping(reading.text, as: "", trigger: trigger, change: Self.significantChange.page) {
            await capture(
                .webPage, reading.text, title: source.title, coverage: reading.isWhole ? .full : .partial)
        }
        for draft in reading.drafts where draft.text.count >= Self.minimumDraftLength {
            guard isWorthKeeping(draft.text, as: draft.key, trigger: trigger, change: Self.significantChange.draft)
            else { continue }
            await capture(
                .draftInput, draft.text, title: draft.label.isEmpty ? source.title : draft.label, coverage: .full,
                key: draft.key)
        }
    }

    /// Everything read as a page settles or goes is kept. While the person stays on it, only a real change is.
    private func isWorthKeeping(_ text: String, as key: String, trigger: ContextCaptureTrigger, change: Int) -> Bool {
        let isStaying = [.typingIdle, .scroll].contains(trigger)
        if isStaying, let kept = keptLengths[key], abs(text.utf16.count - kept) < change { return false }
        keptLengths[key] = text.utf16.count
        return true
    }
}
