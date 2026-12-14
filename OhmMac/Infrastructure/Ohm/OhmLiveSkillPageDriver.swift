import Foundation
import OhmAgentRuntime
import OhmCore
import OhmMemory
import OhmPageProbe

// MARK: - Traces

/// The replayable steps one Ask turn took on one tab, kept in memory until
/// the turn ends.
struct OhmSkillTrace: Sendable {
    let startURL: URL
    var steps: [CompiledSkillTraceStep] = []
    /// False once the turn took a step a compiled skill can't replay, such
    /// as typing keys, navigating, running a script or switching tabs.
    var isReplayable = true
}

/// What one browser action adds to a trace.
enum OhmSkillTraceEvent {
    case record(CompiledSkillTraceStep)
    case ignore
    case poison
}

// MARK: - Store

/// Ohm's compiled site skills: one device-local store at
/// `Skills/compiled.json`, made the first time Ask or the palette needs it,
/// so launch reads nothing.
enum OhmCompiledSkills {
    static let store = CompiledSkillStore(
        fileURL: OhmLocalArchive<[CompiledSiteSkill]>("Skills", "compiled.json").url)

    /// The last replay time of each skill this launch, for the palette.
    @MainActor static var replayMilliseconds: [UUID: Int] = [:]

    /// Longest answer a replay shows.
    private static let answerLimit = 4_000

    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "can", "could", "do", "does", "for", "from", "give", "how", "i", "in", "is", "it",
        "me", "my", "of", "on", "please", "s", "show", "tell", "that", "the", "this", "to", "us", "what", "whats",
        "which", "who", "with", "would", "you",
    ]

    /// Whether `prompt` asks what a skill whose intent is `signature` does:
    /// the same words once filler such as "the" or "what" is dropped, so a
    /// prompt naming a different product or query never replays another's.
    static func asksSame(_ prompt: String, as signature: String) -> Bool {
        let (asked, known) = (contentWords(prompt), contentWords(signature))
        guard asked.isEmpty && known.isEmpty else { return asked == known }
        return words(prompt) == words(signature) && !words(prompt).isEmpty
    }

    /// The skill a successful turn's `trace` teaches for `prompt`, or nil
    /// unless it is at least two replayable steps ending in a read, that
    /// would replay with nobody asked. A read the agent took before acting
    /// again was an observation, not the answer, so it is dropped.
    static func distill(_ trace: OhmSkillTrace, prompt: String) -> CompiledSiteSkill? {
        guard trace.isReplayable, let host = trace.startURL.host(), !host.isEmpty else { return nil }
        var steps = trace.steps.filter(\.succeeded)
        if let lastChange = steps.lastIndex(where: { !isRead($0.action) && $0.action != .waitForSelector }) {
            steps = steps.indices.filter { $0 > lastChange || !isRead(steps[$0].action) }.map { steps[$0] }
        }
        guard steps.count >= 2, let last = steps.last, isRead(last.action) else { return nil }
        let intent = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let skill = CompiledSkillDistiller.distill(
            name: name(for: intent), domain: host, intentSignature: intent, trace: steps)
        guard skill.steps.count >= 2, !skill.intentSignature.isEmpty,
            OhmSkillExecutor.replaysSilently(skill, origin: origin(of: trace.startURL))
        else { return nil }
        return skill
    }

    /// Whether Ohm silently distills multi-step read-only Ask turns into
    /// local site skills (on by default; toggled in Ask Settings).
    static var isAutoLearnEnabled: Bool {
        UserDefaults.standard.object(forKey: "ohm.ask.autoLearnSiteSkills") as? Bool ?? true
    }

    /// Saves `skill`, replacing the one already taught for the same site and
    /// intent, whose runs it keeps.
    static func learn(_ skill: CompiledSiteSkill) async {
        guard isAutoLearnEnabled else { return }
        var skill = skill
        if let known = try? await store.loadAll().first(where: {
            $0.domain == skill.domain && $0.intentSignature == skill.intentSignature
        }) {
            skill.id = known.id
            skill.version = known.version + 1
            skill.runCount = known.runCount
            skill.healCount = known.healCount
            skill.createdAt = known.createdAt
        }
        try? await store.save(skill)
    }

    /// The answer a replay shows: the last value it read, JSON pretty
    /// printed, cut to a readable length; nil when it read nothing.
    static func answer(from report: SkillExecutionReport) -> String? {
        for step in report.updatedSkill.steps.reversed() {
            guard let raw = report.extractedValues[step.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty
            else { continue }
            var text = raw
            if step.action == .readNetworkJSON {
                if let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed),
                    let pretty = try? JSONSerialization.data(
                        withJSONObject: object, options: [.prettyPrinted, .fragmentsAllowed, .withoutEscapingSlashes])
                {
                    text = String(decoding: pretty, as: UTF8.self)
                }
                return "```json\n\(cut(text))\n```"
            }
            return cut(text)
        }
        return nil
    }

    static func origin(of url: URL) -> String {
        guard let scheme = url.scheme, let host = url.host() else { return url.absoluteString }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    private static func isRead(_ action: CompiledSkillAction) -> Bool {
        action == .extractText || action == .readNetworkJSON
    }

    private static func cut(_ text: String) -> String {
        text.count > answerLimit ? String(text.prefix(answerLimit - 1)) + "…" : text
    }

    private static func name(for intent: String) -> String {
        let short = intent.count > 60 ? String(intent.prefix(59)) + "…" : intent
        return short.prefix(1).uppercased() + short.dropFirst()
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func contentWords(_ text: String) -> Set<String> {
        Set(words(text).filter { !stopWords.contains($0) })
    }
}

// MARK: - Driver

struct OhmSkillReplayError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Replays a compiled skill's steps on one live tab through Ask's bridge:
/// each step finds its element by CSS selector first, then by ARIA role
/// and accessible name, in the page's agent world; clicks are the engine's
/// trusted input, and network reads come from the page-world network tap.
actor OhmLiveSkillPageDriver: SkillPageDriver {
    /// How long a step waits for its element to appear.
    private static let elementWaitMs = 3_000
    private static let networkWait: Duration = .seconds(3)

    private let bridge: OhmOhmBrowserBridge
    private let tabID: UUID
    /// The page clock at the last click, fill or choice, after which a
    /// network read takes only newer responses.
    private var changedAtMs: Double?

    init(bridge: OhmOhmBrowserBridge, tabID: UUID) {
        self.bridge = bridge
        self.tabID = tabID
    }

    func click(selector: String, fallbackRole: String?, fallbackName: String?) async throws {
        let located = try await run("locate", selector, fallbackRole, fallbackName)
        changedAtMs = located.now
        var clicked = false
        if let x = located.x, let y = located.y {
            clicked = try await bridge.clickForSkill(tabID: tabID, x: x, y: y) != nil
        }
        if !clicked { _ = try await run("click", selector, fallbackRole, fallbackName) }
        await bridge.waitForNavigationSettle(tabID: tabID, timeoutMs: Self.elementWaitMs)
    }

    func fill(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws {
        changedAtMs = try await run("fill", selector, fallbackRole, fallbackName, value: value).now
    }

    func select(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws {
        changedAtMs = try await run("select", selector, fallbackRole, fallbackName, value: value).now
    }

    func waitForSelector(_ selector: String, timeoutMs: Int) async throws {
        guard try await bridge.waitForSelector(tabID: tabID, selector: selector, timeoutMs: timeoutMs) else {
            throw OhmSkillReplayError(message: "No element matches \(selector)")
        }
    }

    func extractText(selector: String, fallbackRole: String?, fallbackName: String?) async throws -> String {
        let text = try await run("text", selector, fallbackRole, fallbackName).text ?? ""
        guard !text.isEmpty else { throw OhmSkillReplayError(message: "\(selector) shows no text") }
        return text
    }

    func readNetworkJSON(urlContains: String) async throws -> String {
        let deadline = ContinuousClock.now + Self.networkWait
        while true {
            let entries = try await bridge.networkTap(tabID: tabID, sinceMs: changedAtMs, urlContains: urlContains)
            if let latest = entries.last(where: { (200..<300).contains($0.status) }) ?? entries.last {
                return latest.bodyPreview
            }
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                throw OhmSkillReplayError(message: "No response from \(urlContains)")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func currentURL() async -> String {
        (try? await bridge.runSkillScript(tabID: tabID, "location.href")) ?? ""
    }

    func checkPostCondition(_ condition: SkillPostCondition) async -> Bool {
        switch condition {
        case .urlContains(let fragment):
            return await currentURL().contains(fragment)
        case .selectorExists(let selector):
            return (try? await run("text", selector, nil, nil, waitMs: 0)) != nil
        case .textContains(let selector, let expected):
            let text = (try? await run("text", selector, nil, nil, waitMs: 0))?.text ?? ""
            return text.localizedCaseInsensitiveContains(expected)
        case .networkStatusOK(let fragment):
            let entries = (try? await bridge.networkTap(tabID: tabID, sinceMs: nil, urlContains: fragment)) ?? []
            return entries.last.map { (200..<300).contains($0.status) } ?? false
        }
    }

    func captureRepairContext() async -> String {
        (try? await bridge.snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil).tree) ?? ""
    }

    // MARK: - Page Scripts

    private struct StepAnswer: Decodable {
        var ok: Bool
        var error: String?
        var now: Double?
        var x: Double?
        var y: Double?
        var text: String?
    }

    private func run(
        _ operation: String, _ selector: String, _ role: String?, _ name: String?, value: String? = nil,
        waitMs: Int = elementWaitMs
    ) async throws -> StepAnswer {
        let script = Self.stepScript(
            operation: operation, selector: selector, role: role, name: name, value: value, waitMs: waitMs)
        let json = try await bridge.runSkillScript(tabID: tabID, script)
        guard let answer = try? JSONDecoder().decode(StepAnswer.self, from: Data(json.utf8)) else {
            throw OhmSkillReplayError(message: "The page answered no result")
        }
        guard answer.ok else { throw OhmSkillReplayError(message: answer.error ?? "The step failed") }
        return answer
    }

    private static func literal(_ value: String?) -> String {
        guard let value,
            let data = try? JSONSerialization.data(withJSONObject: [value], options: .fragmentsAllowed)
        else { return "null" }
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    /// Finds one element by `selector`, else by `role` and accessible
    /// `name`, waiting up to `waitMs` for it, then does `operation` there:
    /// locate (scroll it into view and answer its center), click, fill,
    /// select or text. Answers JSON with the page clock as `now`.
    static func stepScript(
        operation: String, selector: String, role: String?, name: String?, value: String?, waitMs: Int
    ) -> String {
        """
        (async () => {
          const S = \(literal(selector.isEmpty ? nil : selector)), R = \(literal(role)), N = \(literal(name));
          const OP = \(literal(operation)), V = \(literal(value)), WAIT = \(max(0, waitMs));
          const norm = (s) => String(s || '').replace(/\\s+/g, ' ').trim().toLowerCase();
          const visible = (el) => {
            const r = el.getBoundingClientRect(), st = getComputedStyle(el);
            return (r.width > 0 || r.height > 0) && st.visibility !== 'hidden' && st.display !== 'none';
          };
          const ROLES = {
            button: 'button, input[type="button"], input[type="submit"], input[type="reset"], summary',
            link: 'a[href]',
            textbox: 'input:not([type]), input[type="text"], input[type="email"], input[type="url"], input[type="tel"], input[type="number"], textarea, [contenteditable="true"]',
            searchbox: 'input[type="search"], input:not([type]), input[type="text"]',
            combobox: 'select, input[list]',
            listbox: 'select',
            checkbox: 'input[type="checkbox"]',
            radio: 'input[type="radio"]',
            heading: 'h1, h2, h3, h4, h5, h6',
            option: 'option',
            img: 'img[alt]'
          };
          const textOfIds = (el, attr) => (el.getAttribute(attr) || '').split(/\\s+/)
            .map((id) => id && document.getElementById(id)).filter(Boolean).map((n) => n.textContent).join(' ');
          const nameOf = (el) => el.getAttribute('aria-label') || textOfIds(el, 'aria-labelledby')
            || (el.labels && el.labels.length ? Array.from(el.labels, (l) => l.textContent).join(' ') : '')
            || el.getAttribute('placeholder') || el.getAttribute('alt') || el.getAttribute('title')
            || (el.tagName === 'INPUT' && /^(button|submit|reset)$/i.test(el.type) ? el.value : '')
            || el.innerText || el.textContent || '';
          const pick = (list) => list.find(visible) || list[0] || null;
          const bySelector = () => {
            if (!S) return null;
            try { return pick(Array.from(document.querySelectorAll(S))); } catch (_) { return null; }
          };
          const byRole = () => {
            if (!R || !N) return null;
            const own = '[role="' + CSS.escape(R) + '"]';
            let all;
            try { all = Array.from(document.querySelectorAll(ROLES[R] ? ROLES[R] + ', ' + own : own)); } catch (_) { return null; }
            const want = norm(N);
            const exact = pick(all.filter((el) => norm(nameOf(el)) === want));
            if (exact) return exact;
            return pick(all.filter((el) => { const n = norm(nameOf(el)); return n && (n.includes(want) || want.includes(n)); }));
          };
          const deadline = Date.now() + WAIT;
          let el = null;
          for (;;) {
            el = bySelector() || byRole();
            if (el || Date.now() >= deadline) break;
            await new Promise((done) => setTimeout(done, 100));
          }
          const now = performance.timeOrigin + performance.now();
          const answer = (extra) => JSON.stringify(Object.assign({ ok: true, now }, extra || {}));
          const fail = (error) => JSON.stringify({ ok: false, error, now });
          if (!el) return fail('No element matches ' + (S || (R + ' "' + N + '"')));
          const changed = () => {
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          };
          switch (OP) {
            case 'locate': {
              el.scrollIntoView({ block: 'center', inline: 'center' });
              const r = el.getBoundingClientRect();
              if (r.width <= 0 && r.height <= 0) return answer();
              return answer({ x: r.left + r.width / 2, y: r.top + r.height / 2 });
            }
            case 'click':
              el.click();
              return answer();
            case 'fill': {
              el.focus();
              if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) {
                const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
                const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
                if (setter) setter.call(el, V); else el.value = V;
                changed();
              } else if (el.isContentEditable) {
                el.textContent = V;
                el.dispatchEvent(new InputEvent('input', { bubbles: true, data: V, inputType: 'insertText' }));
              } else {
                return fail('The element takes no text');
              }
              return answer();
            }
            case 'select': {
              if (!(el instanceof HTMLSelectElement)) return fail('The element is not a list');
              const options = Array.from(el.options);
              const option = options.find((o) => o.value === V) || options.find((o) => norm(o.textContent) === norm(V));
              if (!option) return fail('The list has no ' + V);
              el.value = option.value;
              changed();
              return answer();
            }
            case 'text': {
              const text = String(el.innerText || el.textContent || '').replace(/\\n{3,}/g, '\\n\\n').trim();
              return answer({ text: text.slice(0, 8000) });
            }
          }
          return fail('Unknown step ' + OP);
        })()
        """
    }

    /// A CSS selector that finds only the element snapshot ref `raw` names
    /// in the top document: its id, a telling attribute, or its path from the
    /// nearest stable id; empty when none is unique.
    static func selectorScript(forRef raw: String) -> String {
        """
        (() => {
          const map = globalThis.__ohmProbeMap;
          const entry = map instanceof Map ? map.get(\(literal(raw))) : null;
          const el = entry && entry.el;
          if (!el || !el.isConnected || el.ownerDocument !== document) return '';
          const stable = (v) => v && v.length <= 80 && !/\\d{4,}/.test(v) && !/^[0-9]/.test(v) && !/[:]{2}|__|^(ember|react|radix|headlessui|mui|css)-?/i.test(v);
          const unique = (sel) => {
            try { const all = document.querySelectorAll(sel); return all.length === 1 && all[0] === el; } catch (_) { return false; }
          };
          const tag = el.tagName.toLowerCase();
          if (stable(el.id) && unique('#' + CSS.escape(el.id))) return '#' + CSS.escape(el.id);
          for (const attr of ['data-testid', 'data-test', 'data-qa', 'name', 'aria-label', 'placeholder', 'title', 'href']) {
            const v = el.getAttribute(attr);
            if (!v || v.length > 120) continue;
            const sel = tag + '[' + attr + '="' + CSS.escape(v) + '"]';
            if (unique(sel)) return sel;
          }
          const parts = [];
          for (let node = el; node && node.nodeType === 1 && node !== document.documentElement; node = node.parentElement) {
            if (node !== el && stable(node.id) && unique('#' + CSS.escape(node.id))) {
              parts.unshift('#' + CSS.escape(node.id));
              break;
            }
            let part = node.tagName.toLowerCase();
            const parent = node.parentElement;
            if (parent) {
              const same = Array.from(parent.children).filter((c) => c.tagName === node.tagName);
              if (same.length > 1) part += ':nth-of-type(' + (same.indexOf(node) + 1) + ')';
            }
            parts.unshift(part);
          }
          const path = parts.join(' > ');
          return unique(path) ? path : '';
        })()
        """
    }
}
