import CoreGraphics
import Foundation

/// Isolated-world JavaScript generators and Swift decoders for `OhmPageProbe`.
/// Never attaches internal probe state onto DOM nodes and always redacts sensitive fields.
public enum ProbeScript {
    public static let redactedPlaceholder = "[REDACTED]"

    /// Canonical origin string (`scheme://host[:port]`) matching browser `location.origin`.
    public static func originString(scheme rawScheme: String, host rawHost: String, port: Int?) -> String? {
        let scheme = rawScheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !scheme.isEmpty, scheme != "null" else {
            return nil
        }
        if scheme == "about" || scheme == "data" || scheme == "javascript" {
            return "null"
        }
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else {
            return nil
        }
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        if let port,
            port > 0,
            !(scheme == "https" && port == 443),
            !(scheme == "http" && port == 80)
        {
            return "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    /// Canonical origin string (`scheme://host[:port]`) matching browser `location.origin`.
    public static func originString(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme else {
            return nil
        }
        return originString(scheme: scheme, host: url.host ?? "", port: url.port)
    }

    /// Shared isolated-world helper identifying password, payment (`cc-*`), OTP, `otpauth://`, and sensitive fields.
    private static let sensitiveElementJSHelper = """
                  const isSensitiveHref = (rawHref) => {
                    if (typeof rawHref !== 'string') return false;
                    const trimmed = rawHref.trim().toLowerCase();
                    return trimmed.startsWith('otpauth:') ||
                      trimmed.startsWith('apple-otpauth:') ||
                      trimmed.startsWith('otpauth-migration:') ||
                      trimmed.startsWith('apple-otpauth-migration:');
                  };

                  const isElementLike = (node) => Boolean(node && node.nodeType === 1);

                  const isSensitiveElement = (el) => {
                    if (!isElementLike(el)) return false;
                    if (
                      el.hasAttribute('data-ohm-sensitive') ||
                      el.hasAttribute('data-ohm-vault-filled') ||
                      (typeof el.closest === 'function' && el.closest('[data-ohm-sensitive], [data-ohm-vault-filled]'))
                    ) {
                      return true;
                    }
                    if (isSensitiveHref(el.getAttribute('href')) || isSensitiveHref(el.href)) {
                      return true;
                    }
                    if (typeof el.closest === 'function') {
                      const anchor = el.closest('a[href], area[href]');
                      if (anchor && (isSensitiveHref(anchor.getAttribute('href')) || isSensitiveHref(anchor.href))) {
                        return true;
                      }
                    }
                    const tag = el.tagName ? el.tagName.toLowerCase() : '';
                    const type = (el.getAttribute('type') || el.type || '').toLowerCase();
                    if (tag === 'input' && type === 'password') return true;
                    const acRaw = (el.getAttribute('autocomplete') || '').trim().toLowerCase();
                    if (acRaw) {
                      const tokens = acRaw.split(/\\s+/);
                      for (const tok of tokens) {
                        if (tok.startsWith('cc-') || tok === 'one-time-code' || tok === 'current-password' || tok === 'new-password') {
                          return true;
                        }
                      }
                    }
                    const nameAttr = el.getAttribute('name') || '';
                    const idAttr = el.id || '';
                    const isSensitiveIdentifier = (value) =>
                      /(password|passcode|passwd|otp|card.?number|card.?num|cvv|cvc|ssn)/i.test(value) ||
                      /(?:^|[_\\-\\s.])(?:pwd|pin|pass)(?:$|[_\\-\\s.\\d])/i.test(value) ||
                      /(?:[a-z](?:Pwd|Pass|Pin)|^(?:[Pp]wd|[Pp]ass|[Pp]in)[A-Z])/.test(value);
                    if (isSensitiveIdentifier(nameAttr) || isSensitiveIdentifier(idAttr)) {
                      return true;
                    }
                    return false;
                  };
        """

    /// Ancestor-aware rendered visibility: false for content inside `display:none`, `visibility:hidden`,
    /// or `opacity:0` subtrees, so pre-rendered success/error banners never read as shown. An element
    /// whose running animation ends at non-zero opacity counts as visible, because transitions stall
    /// at their start value in windows that are not rendering (background agent tabs).
    static let renderedVisibilityJSHelper = """
                  const isTransparent = (node, style) => {
                    if (style.opacity !== '0') return false;
                    try {
                      return !node.getAnimations().some((a) => {
                        const frames = a.effect && typeof a.effect.getKeyframes === 'function' ? a.effect.getKeyframes() : [];
                        const last = frames[frames.length - 1];
                        return a.playState === 'running' && last && last.opacity !== undefined && parseFloat(last.opacity) > 0;
                      });
                    } catch (_) {
                      return true;
                    }
                  };
                  // One script run never mutates the DOM, so each element's computed style is fetched once.
                  const _ohmStyleCache = new Map();
                  const styleOf = (el, view) => {
                    let st = _ohmStyleCache.get(el);
                    if (st === undefined) {
                      st = (view || el.ownerDocument?.defaultView || window).getComputedStyle(el);
                      _ohmStyleCache.set(el, st);
                    }
                    return st;
                  };
                  const _ohmVisCache = new WeakMap();
                  const isRenderedVisible = (el) => {
                    if (!el || el.nodeType !== 1) return false;
                    const cached = _ohmVisCache.get(el);
                    if (cached !== undefined) return cached;
                    let ok = true;
                    if (typeof el.checkVisibility === 'function') {
                      if (!el.checkVisibility({ checkVisibilityCSS: true, visibilityProperty: true })) {
                        ok = false;
                      } else if (!el.checkVisibility({ checkOpacity: true, opacityProperty: true })) {
                        const view = el.ownerDocument?.defaultView || window;
                        for (let cur = el; cur && cur.nodeType === 1; cur = cur.parentElement) {
                          const st = styleOf(cur, view);
                          if (isTransparent(cur, st)) { ok = false; break; }
                        }
                      }
                    } else {
                      const view = el.ownerDocument?.defaultView || window;
                      for (let cur = el; cur && cur.nodeType === 1; cur = cur.parentElement) {
                        const st = styleOf(cur, view);
                        if (st.display === 'none' || (cur === el && st.visibility === 'hidden') || isTransparent(cur, st)) { ok = false; break; }
                      }
                    }
                    _ohmVisCache.set(el, ok);
                    return ok;
                  };
        """

    private static let resolveProbeEntryJSHelper = """
                  const resolveProbeEntry = (map, rawRef) => {
                    if (!(map instanceof Map) || typeof rawRef !== 'string' || !rawRef) return null;
                    if (map.has(rawRef)) return map.get(rawRef);
                    const latestGen = globalThis.__ohmLatestGen;
                    if (typeof latestGen !== 'number') return null;
                    const topMatch = /^e(\\d+)$/.exec(rawRef);
                    if (topMatch) {
                      return map.get('g' + latestGen + '-f0-e' + topMatch[1]) || null;
                    }
                    const frameMatch = /^f(\\d+)e(\\d+)$/.exec(rawRef);
                    if (frameMatch) {
                      return map.get('g' + latestGen + '-f' + frameMatch[1] + '-e' + frameMatch[2]) || null;
                    }
                    return null;
                  };

                  const viewportOffsetForFrameChain = (frameChain) => {
                    let ox = 0;
                    let oy = 0;
                    if (!Array.isArray(frameChain)) return { x: 0, y: 0 };
                    for (const frameEl of frameChain) {
                      if (!frameEl || !frameEl.isConnected) continue;
                      const fr = frameEl.getBoundingClientRect();
                      const fWin = frameEl.ownerDocument?.defaultView || window;
                      const st = fWin.getComputedStyle(frameEl);
                      const bl = parseFloat(st.borderLeftWidth) || 0;
                      const bt = parseFloat(st.borderTopWidth) || 0;
                      const pl = parseFloat(st.paddingLeft) || 0;
                      const pt = parseFloat(st.paddingTop) || 0;
                      ox += fr.left + bl + pl;
                      oy += fr.top + bt + pt;
                    }
                    return { x: ox, y: oy };
                  };

                  const originForDocument = (doc, fallbackOrigin) => {
                    try {
                      const loc = doc?.location || doc?.defaultView?.location || location;
                      const o = loc.origin;
                      if (o && o !== 'null') return o;
                      if (loc.protocol && loc.host) return loc.protocol + '//' + loc.host;
                      return fallbackOrigin || 'null';
                    } catch (_) {
                      return fallbackOrigin || 'null';
                    }
                  };
        """

    private static let roleAndFingerprintJSHelper = """
                  const roleOf = (el) => {
                    const explicit = clean(el.getAttribute('role')).toLowerCase();
                    if (explicit) return explicit;
                    const tag = el.tagName.toLowerCase();
                    if (tag === 'a') return 'link';
                    if (tag === 'button') return 'button';
                    if (tag === 'textarea') return 'textbox';
                    if (tag === 'select') return el.multiple ? 'listbox' : 'combobox';
                    if (tag === 'option') return 'option';
                    if (tag === 'img') return 'img';
                    if (tag === 'nav') return 'navigation';
                    if (/^h[1-6]$/.test(tag)) return 'heading';
                    if (tag === 'input') {
                      const t = (el.getAttribute('type') || el.type || 'text').toLowerCase();
                      if (t === 'submit' || t === 'reset' || t === 'button') return 'button';
                      if (t === 'checkbox') return 'checkbox';
                      if (t === 'radio') return 'radio';
                      if (t === 'search') return 'searchbox';
                      if (t === 'range') return 'slider';
                      if (t === 'file') return 'file';
                      return 'textbox';
                    }
                    if (el.isContentEditable) return 'textbox';
                    return tag;
                  };

                  // The file input an element uploads to: itself, or the (often hidden) input that a
                  // label/button wraps or labels, e.g. MUI `<Button component="label"><input hidden>`.
                  const fileInputFor = (el) => {
                    const isFile = (n) => Boolean(n && n.tagName && n.tagName.toLowerCase() === 'input' &&
                      (n.getAttribute('type') || n.type || '').toLowerCase() === 'file');
                    if (isFile(el)) return el;
                    const tag = el.tagName.toLowerCase();
                    if (tag !== 'label' && tag !== 'button' && (el.getAttribute('role') || '').toLowerCase() !== 'button') return null;
                    if (tag === 'label' && isFile(el.control)) return el.control;
                    const inner = el.querySelectorAll('input[type="file" i]');
                    return inner.length === 1 ? inner[0] : null;
                  };

                  // Vanilla widgets (calendars, lists) often re-render via innerHTML, detaching every ref after
                  // one click. Re-acquire only an unambiguous twin: same fingerprint, text, and position (±2px).
                  const reacquireDetached = (entry) => {
                    const old = entry.el;
                    if (!old || old.isConnected || typeof entry.text !== 'string' || typeof entry.docX !== 'number') return null;
                    const doc = old.ownerDocument;
                    const win = doc && doc.defaultView;
                    if (!win) return null;
                    let match = null;
                    for (const c of doc.getElementsByTagName(old.tagName)) {
                      if (clean(c.textContent).slice(0, 160) !== entry.text || fingerprintFor(c, roleOf(c)) !== entry.fingerprint) continue;
                      const cr = c.getBoundingClientRect();
                      if (Math.abs(cr.x + win.scrollX - entry.docX) > 2 || Math.abs(cr.y + win.scrollY - entry.docY) > 2) continue;
                      if (match) return null;
                      match = c;
                    }
                    return match;
                  };

                  const fingerprintFor = (el, role) => {
                    const tag = el.tagName.toLowerCase();
                    const id = el.id || '';
                    const name = el.getAttribute('name') || '';
                    const type = tag === 'input' ? ((el.getAttribute('type') || el.type || 'text').toLowerCase()) : '';
                    let sibIndex = 0;
                    if (el.parentElement) {
                      const siblings = el.parentElement.children;
                      for (let i = 0; i < siblings.length; i++) {
                        if (siblings[i] === el) { sibIndex = i; break; }
                      }
                    }
                    return [tag, role, id, name, type, sibIndex].join('|');
                  };
        """

    /// Generates the isolated-world snapshot script producing Aside-style tree text, line diff, and live refs.
    ///
    /// The walker itself is compiled once per page and world and cached under a name derived from its source,
    /// so repeat snapshots (every agent step) run already-compiled code instead of re-parsing and interpreting it.
    public static func snapshotScript(
        generation: Int,
        interactiveOnly: Bool = false,
        showHidden: Bool = false,
        selector: String? = nil,
        previousTree: String? = nil,
        rootRef: String? = nil
    ) -> String {
        let selectorJSON = encodeJSONString(selector)
        let prevTreeJSON = encodeJSONString(previousTree)
        let rootRefJSON = encodeJSONString(rootRef)
        let interactiveFlag = interactiveOnly ? "true" : "false"
        let hiddenFlag = showHidden ? "true" : "false"

        return """
            (() => {
              const GEN = \(generation);
              const INTERACTIVE_ONLY = \(interactiveFlag);
              const SHOW_HIDDEN = \(hiddenFlag);
              const SELECTOR = \(selectorJSON);
              const PREV_TREE = \(prevTreeJSON);
              const ROOT_REF = \(rootRefJSON);
              const snapshotWalker = globalThis.\(snapshotWalkerName) ??= \(snapshotWalkerSource);
              return snapshotWalker(GEN, INTERACTIVE_ONLY, SHOW_HIDDEN, SELECTOR, PREV_TREE, ROOT_REF);
            })()
            """
    }

    /// Global the compiled snapshot walker is cached under; the source hash keeps a stale walker from running.
    private static let snapshotWalkerName = "__ohmSnapshotWalker_" + fnv1aHex(snapshotWalkerSource)

    /// The snapshot walker. Every piece of per-run state is declared inside it, so a cached walker starts fresh.
    private static let snapshotWalkerSource = """
        (GEN, INTERACTIVE_ONLY, SHOW_HIDDEN, SELECTOR, PREV_TREE, ROOT_REF) => {
          const REDACTED = "[REDACTED]";
          const MAX_REFS = 400;
          const MAX_CONTENT_LINES = 250;
          const MAX_SUMMARY_LINES = 15;

          if (!(globalThis.__ohmProbeMap instanceof Map)) {
            globalThis.__ohmProbeMap = new Map();
          }
          const map = globalThis.__ohmProbeMap;
          const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();
          const sanitizeAttr = (v) => clean(v).replace(/"/g, '\\\\"');
          const sanitizeId = (v) => clean(v).replace(/[\\s"'#]+/g, '');

        \(sensitiveElementJSHelper)

        \(resolveProbeEntryJSHelper)

        \(roleAndFingerprintJSHelper)

        \(renderedVisibilityJSHelper)

          const topOriginStr = originForDocument(document, 'null');
          const SKIP_TAGS = new Set(['script', 'style', 'noscript', 'template', 'head', 'meta', 'link', 'br', 'hr']);

          const computeDiff = (tree) => {
            if (PREV_TREE === null) return '';
            const oldLines = PREV_TREE.length ? PREV_TREE.split('\\n') : [];
            const newLines = tree.length ? tree.split('\\n') : [];
            const oldSet = new Set(oldLines);
            const newSet = new Set(newLines);
            const diffLines = [];
            for (const l of oldLines) {
              if (!newSet.has(l)) diffLines.push('- ' + l);
            }
            for (const l of newLines) {
              if (!oldSet.has(l)) diffLines.push('+ ' + l);
            }
            return diffLines.join('\\n');
          };

          // Per-run caches: the walk, text extraction, and labeling ask the same elements for their box,
          // hidden ancestry, and control ancestry many times, and nothing mutates the DOM mid-run.
          const _rectCache = new Map();
          const rectOf = (el) => {
            let r = _rectCache.get(el);
            if (r === undefined) {
              r = el.getBoundingClientRect();
              _rectCache.set(el, r);
            }
            return r;
          };
          // `el.closest('[aria-hidden="true"], [hidden]')`, memoized up the tree.
          const _hiddenAttrCache = new Map();
          const underHiddenAttr = (el) => {
            if (!el) return false;
            let v = _hiddenAttrCache.get(el);
            if (v === undefined) {
              v = el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true' || underHiddenAttr(el.parentElement);
              _hiddenAttrCache.set(el, v);
            }
            return v;
          };
          // `el.closest(CONTROL_SEL)`, memoized up the tree.
          const CONTROL_SEL = 'button, a[href], [role="button"], [role="link"]';
          const _inControlCache = new Map();
          const inControl = (el) => {
            if (!el) return false;
            let v = _inControlCache.get(el);
            if (v === undefined) {
              v = el.matches(CONTROL_SEL) || inControl(el.parentElement);
              _inControlCache.set(el, v);
            }
            return v;
          };
          const HEADING_TAG = /^h[1-6]$/;

          const isVisibleEl = (el, win) => {
            if (!isElementLike(el)) return false;
            const tag = el.tagName ? el.tagName.toLowerCase() : '';
            if (SKIP_TAGS.has(tag)) return false;
            if (SHOW_HIDDEN) return true;
            if (el.hidden || el.getAttribute('aria-hidden') === 'true') return false;
            if (underHiddenAttr(el)) return false;
            const style = styleOf(el, win || el.ownerDocument?.defaultView || window);
            if (style.display === 'none' || style.visibility === 'hidden') return false;
            if (tag === 'option') return true;
            const r = rectOf(el);
            return r.width > 0 || r.height > 0;
          };

          const isScrollableContainer = (el, win) => {
            const tag = el.tagName ? el.tagName.toLowerCase() : '';
            if (tag === 'body' || tag === 'html' || tag === 'select' || tag === 'textarea') return false;
            if (el.scrollHeight <= el.clientHeight + 20) return false;
            try {
              const ov = (styleOf(el, win || window).overflowY || '').toLowerCase();
              return ov === 'auto' || ov === 'scroll';
            } catch (_) {
              return false;
            }
          };

          // Widget state that otherwise lives only in ARIA or CSS classes (calendar days, tabs, chips),
          // so a state change after an action shows up in the snapshot diff.
          const STATE_CLASSES = new Set(['selected', 'active', 'current', 'chosen', 'check-in', 'checkin', 'check-out',
            'checkout', 'in-range', 'range-start', 'range-end', 'unavailable', 'sold-out', 'booked', 'today']);
          // Exactly what act refuses to activate: fieldset[disabled] inheritance and aria-disabled ancestors too.
          const isDisabled = (el) => el.matches(':disabled') || Boolean(el.closest('[aria-disabled="true"]'));
          const stateFlagsFor = (el) => {
            const flags = [];
            const add = (f) => { if (!flags.includes(f)) flags.push(f); };
            if (isDisabled(el)) add('disabled');
            if (el.getAttribute('aria-busy') === 'true') add('busy');
            if (el.readOnly && !el.disabled) add('readonly');
            if (el.getAttribute('aria-selected') === 'true') add('selected');
            // A toggle reads as one even while off; a plain button never carries aria-pressed.
            const pressed = el.getAttribute('aria-pressed');
            if (pressed) add(pressed === 'false' ? 'unpressed' : (pressed === 'mixed' ? 'mixed' : 'pressed'));
            const current = el.getAttribute('aria-current');
            if (current && current !== 'false') add('current');
            const disclosure = el.tagName === 'SUMMARY' && el.parentElement?.tagName === 'DETAILS' ? el.parentElement : null;
            const expanded = el.getAttribute('aria-expanded') ?? (disclosure ? String(disclosure.open) : null);
            if (expanded === 'true') add('expanded');
            else if (expanded === 'false') add('collapsed');
            for (const tok of el.classList || []) {
              const t = tok.toLowerCase().replace(/^is-/, '');
              if (STATE_CLASSES.has(t)) add(t);
              else if (t === 'disabled') add('disabled');
              // Spill-over days from the adjacent month repeat this month's numbers.
              else if (/(other|outside)-?month|^(prev|next)monthday$/.test(t) || ((t === 'old' || t === 'new') && el.tagName === 'TD')) add('other-month');
            }
            return flags;
          };

          const INTERACTIVE_ANCESTOR = 'a[href], button, label, summary, select, [role="button"], [role="link"], [role="option"], [role="menuitem"], [role="tab"], [role="checkbox"], [role="radio"], [role="switch"]';
          const NATIVE_TARGET_TAGS = new Set(['a', 'button', 'input', 'textarea', 'select', 'option', 'summary']);
          const TARGET_ROLES = new Set(['button', 'link', 'textbox', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'combobox', 'option', 'searchbox',
            'treeitem', 'slider', 'spinbutton']);
          const CONTAINER_TAGS = new Set(['body', 'html', 'main', 'section', 'article', 'form']);

          const isInteractiveEl = (el, win) => {
            const tag = el.tagName ? el.tagName.toLowerCase() : '';
            if (NATIVE_TARGET_TAGS.has(tag)) {
              if (tag === 'a' && !el.hasAttribute('href')) return false;
              if (tag === 'input' && (el.getAttribute('type') || '').toLowerCase() === 'hidden') return false;
              // Native <select> options are already listed on the combobox line; use the select action.
              if (tag === 'option' && el.closest('select')) return false;
              return true;
            }
            if (tag === 'label' && el.hasAttribute('for')) {
              const root = (typeof el.getRootNode === 'function' ? el.getRootNode() : el.ownerDocument) || document;
              const target = root.getElementById ? root.getElementById(el.getAttribute('for')) : null;
              // Only custom-styled controls need their label as the click target; a visible control is its
              // own ref, so its label is a duplicate even when styled cursor:pointer.
              if (target && ['input', 'select', 'textarea'].includes((target.tagName || '').toLowerCase())) {
                return ['radio', 'checkbox'].includes((target.getAttribute('type') || target.type || '').toLowerCase()) &&
                  !(isRenderedVisible(target) && rectOf(target).width > 0);
              }
            }
            // Only the editing host is a target: its paragraphs inherit isContentEditable, and editors
            // keep zero-area helper hosts offscreen (Quill's .ql-clipboard).
            if (el.isContentEditable) {
              if (el.parentElement?.isContentEditable) return false;
              const er = rectOf(el);
              return er.width > 0 && er.height > 0;
            }
            const role = (el.getAttribute('role') || '').toLowerCase();
            // Roving-tabindex widgets (APG trees, sliders) leave all but one item at tabindex=-1.
            if (TARGET_ROLES.has(role)) return true;
            const ti = el.getAttribute('tabindex');
            if (ti !== null && ti !== '-1') {
              // Zero-area focus-trap sentinels (MUI/Radix modals) are not click targets.
              const tr = rectOf(el);
              return tr.width > 0 && tr.height > 0;
            }
            if (el.hasAttribute('onclick') || el.hasAttribute('onmouseover') || el.hasAttribute('onmouseenter')) {
              return true;
            }
            if (isScrollableContainer(el, win)) return true;
            if (!CONTAINER_TAGS.has(tag)) {
              try {
                const st = styleOf(el, win || window);
                if (st.pointerEvents === 'none') return false;
                if (isCalendarDayCell(el, tag)) return true;
                // cursor is inherited: only its origin counts, never inside an existing control, and
                // never on pointer-events:none cells (e.g. greyed-out other-month calendar days).
                // A pointer wrapper around an explicit click target (swatch with onclick) is not one itself.
                const parent = el.parentElement;
                if (st.cursor === 'pointer' && parent &&
                    styleOf(parent, win || window).cursor !== 'pointer' &&
                    !parent.closest(INTERACTIVE_ANCESTOR)) {
                  const r = rectOf(el);
                  const vw = (win || window).innerWidth || 1280;
                  if (r.width > 0 && r.height > 0 && r.height <= 260 && r.width < vw * 0.92 &&
                      !el.querySelector('a[href], button, input, select, textarea, [onclick]')) {
                    return true;
                  }
                }
              } catch (_) {}
            }
            return false;
          };

          // Datepicker day cells (bootstrap-datepicker, many vanilla calendars) take clicks through a
          // delegated handler and get cursor:pointer only on :hover, so nothing at rest marks them
          // clickable: treat a day number in a weekday-headed table as a target.
          const WEEKDAY = /^(su(n(day)?)?|mo(n(day)?)?|tu(e(s(day)?)?)?|we(d(nesday)?)?|th(u(r(s(day)?)?)?)?|fr(i(day)?)?|sa(t(urday)?)?)\\.?$/i;
          const calendarTables = new Map();
          const isCalendarDayCell = (el, tag) => {
            if (tag !== 'td' || !/^\\d{1,2}$/.test(clean(el.textContent))) return false;
            const table = el.closest('table');
            if (!table) return false;
            if (!calendarTables.has(table)) {
              const days = new Set();
              for (const th of table.querySelectorAll('th')) {
                const t = clean(th.textContent).toLowerCase();
                if (WEEKDAY.test(t)) days.add(t.slice(0, 2));
              }
              calendarTables.set(table, days.size === 7);
            }
            return calendarTables.get(table);
          };

          // Memoized per element: rows, labels, and summaries re-read the same subtrees.
          const _safeTextCache = new Map();
          const extractSafeText = (node, win) => {
            if (!node) return '';
            if (node.nodeType === 3) return node.textContent || '';
            if (!isElementLike(node)) return '';
            let text = _safeTextCache.get(node);
            if (text === undefined) {
              text = extractElementSafeText(node, win);
              _safeTextCache.set(node, text);
            }
            return text;
          };
          const extractElementSafeText = (node, win) => {
            const tag = node.tagName ? node.tagName.toLowerCase() : '';
            if (SKIP_TAGS.has(tag)) return '';
            if (isSensitiveElement(node)) return REDACTED;
            if (!isVisibleEl(node, win)) return '';
            if (!SHOW_HIDDEN && isTransparent(node, styleOf(node, win || window))) return '';
            if (tag === 'input' || tag === 'textarea' || tag === 'select') return '';
            let out = '';
            for (const child of node.childNodes) {
              const part = extractSafeText(child, win);
              if (part) out += (out ? ' ' : '') + part;
            }
            return clean(out);
          };

          const hasDirectText = (el) => {
            for (const n of el.childNodes) {
              if (n.nodeType === 3 && clean(n.textContent).length > 0) return true;
            }
            return false;
          };

          const textOfIds = (el, attr) => {
            const root = el.getRootNode();
            return clean((el.getAttribute(attr) || '').split(/\\s+/).filter(Boolean)
              .map((id) => ((root.getElementById && root.getElementById(id)) || el.ownerDocument.getElementById(id))?.textContent).join(' '));
          };

          const labelFor = (el, doc, win) => {
            const ownerDoc = doc || el.ownerDocument || document;
            const ownerWin = win || ownerDoc.defaultView || window;
            const rootNode = (typeof el.getRootNode === 'function' ? el.getRootNode() : ownerDoc) || ownerDoc;
            const lookupById = (id) => (rootNode && typeof rootNode.getElementById === 'function' ? rootNode.getElementById(id) : null) || ownerDoc.getElementById(id);
            const cssEscape = ownerWin.CSS?.escape || CSS.escape;
            const aria = clean(el.getAttribute('aria-label'));
            if (aria) return aria;
            const labelledBy = textOfIds(el, 'aria-labelledby');
            if (labelledBy) return labelledBy;
            const tag = el.tagName.toLowerCase();
            if (el.id) {
              const forSel = 'label[for="' + cssEscape(el.id) + '"]';
              const lbl = (rootNode && typeof rootNode.querySelector === 'function' ? rootNode.querySelector(forSel) : null) || ownerDoc.querySelector(forSel);
              if (lbl) {
                const t = clean(lbl.textContent);
                if (t) return t;
              }
            }
            const wrappingLabel = typeof el.closest === 'function' ? el.closest('label') : null;
            if (wrappingLabel && (tag === 'input' || tag === 'select' || tag === 'textarea')) {
              const clone = wrappingLabel.cloneNode(true);
              clone.querySelectorAll('input, select, textarea').forEach((n) => n.remove());
              const t = clean(clone.textContent);
              if (t) return t;
            }
            if (tag === 'input') {
              const t = (el.getAttribute('type') || el.type || 'text').toLowerCase();
              if (t === 'submit' || t === 'button' || t === 'reset') {
                return clean(el.value) || clean(el.getAttribute('placeholder')) || t;
              }
            }
            // A rich-text editor's text is its value, never its name.
            const textField = el.isContentEditable || ['textbox', 'searchbox'].includes(clean(el.getAttribute('role')).toLowerCase());
            if (tag === 'input' || tag === 'textarea' || tag === 'select' || textField) {
              const choice = tag === 'input' && ['checkbox', 'radio'].includes((el.getAttribute('type') || '').toLowerCase());
              return (choice ? '' : fieldCaptionFor(el, lookupById, ownerWin)) ||
                clean(el.getAttribute('placeholder')) || clean(el.getAttribute('aria-placeholder')) ||
                clean((el.isContentEditable && !el.hasAttribute('data-placeholder') ? el.querySelector('[data-placeholder]') : el)?.getAttribute('data-placeholder')) ||
                clean(el.getAttribute('name')) || clean(el.id) || contextNameFor(el, ownerWin);
            }
            if (tag === 'img') return clean(el.getAttribute('alt'));
            // An expanded treeitem holds its child group; its name is its own label only.
            const own = clean(el.getAttribute('role')).toLowerCase() === 'treeitem'
              ? clean(Array.from(el.childNodes, (n) => n.nodeType === 1 && n.getAttribute('role') === 'group' ? '' : extractSafeText(n, ownerWin)).join(' '))
              : extractSafeText(el, ownerWin);
            return own.slice(0, 120) || contextNameFor(el, ownerWin);
          };

          // Hand-rolled forms put a <label> with no (or a stale) `for` beside the field, often around a
          // wrapper (Quill's toolbar + .ql-container), or a short caption in the field's own group. Take the
          // nearest preceding sibling text while climbing, but never across another field, prose, or a table
          // cell; a non-label caption only counts while the group holds this field alone.
          const FIELD_SEL = 'input:not([type="hidden"]):not([type="submit"]):not([type="button"]):not([type="reset"]):not([type="image"]), select, textarea, [contenteditable=""], [contenteditable="true"], [role="textbox"], [role="searchbox"], [role="combobox"]';
          const shownField = (f) => rectOf(f).width > 0;
          const fieldCaptionFor = (el, lookupById, win) => {
            const holdsField = (root) => (root.matches(FIELD_SEL) && shownField(root)) || Array.from(root.querySelectorAll(FIELD_SEL)).some(shownField);
            for (let node = el, depth = 0; node.parentElement && depth < 5; node = node.parentElement, depth++) {
              const box = node.parentElement;
              const lone = !Array.from(box.querySelectorAll(FIELD_SEL)).some((f) => f !== el && !f.contains(el) && !el.contains(f) && shownField(f));
              for (let sib = node.previousElementSibling, hops = 0; sib && hops < 4; sib = sib.previousElementSibling, hops++) {
                if (holdsField(sib)) return '';
                const text = extractSafeText(sib, win);
                if (!text) continue;
                if (text.length > 80 || text.includes(REDACTED)) return '';
                const stag = sib.tagName.toLowerCase();
                if (stag === 'label') {
                  const target = sib.htmlFor ? lookupById(sib.htmlFor) : null;
                  return target && target !== el && shownField(target) ? '' : text;
                }
                return (stag === 'legend' || lone) && !sib.querySelector('a[href], button') ? text : '';
              }
              if (!lone || ['form', 'fieldset', 'body', 'td', 'th', 'li', 'dialog'].includes(box.tagName.toLowerCase())) return '';
            }
            return '';
          };

          // Nameless controls (colour swatches, inline-edit cells) borrow a title, their column header,
          // or short parent text, so they are not anonymous `div` / `textbox` lines.
          const contextNameFor = (el, win) => {
            const title = clean(el.getAttribute('title'));
            if (title) return title;
            // Icon-only links and buttons (logos, vote arrows, close buttons) carry their name inside.
            const inner = el.querySelector('[aria-label], img[alt]:not([alt=""]), [title], svg title');
            const innerName = inner ? clean(inner.getAttribute('aria-label') || inner.getAttribute('alt') || inner.getAttribute('title') || inner.textContent) : '';
            if (innerName) return innerName.slice(0, 80);
            const icon = iconClassName(el);
            if (icon) return icon;
            const cell = el.closest('td, th');
            if (cell) {
              const head = cell.closest('table')?.tHead?.rows[0]?.cells[cell.cellIndex];
              return head && head !== cell ? extractSafeText(head, win).slice(0, 60) : '';
            }
            const around = el.parentElement ? extractSafeText(el.parentElement, win) : '';
            return around.length <= 60 ? around : '';
          };

          // Icon-only toolbar buttons (Quill's .ql-bold, Font Awesome's fa-trash) say what they do in a class.
          const ICON_CLASS = /^(?:ql|fa|bi|mdi|icon|glyphicon)-(?!picker|formats|toolbar|active|stroke|fill|even|transparent|solid|regular|light|brands|lg|sm|xs|fw)([a-z][a-z-]*)$/;
          const iconClassName = (el) => {
            for (const n of [el, el.firstElementChild, el.parentElement]) {
              for (const t of n?.classList || []) {
                const m = ICON_CLASS.exec(t);
                if (m) return m[1].replace(/-/g, ' ');
              }
            }
            return '';
          };

          const formatContentLine = (el, txt, kindOverride) => {
            const tag = el.tagName.toLowerCase();
            const explicitRole = clean(el.getAttribute('role')).toLowerCase();
            const kind = kindOverride || ((HEADING_TAG.test(tag) || explicitRole === 'heading')
              ? 'heading'
              : ((explicitRole === 'status' || explicitRole === 'alert')
                ? explicitRole
                : (el.hasAttribute('aria-live') ? 'status' : tag)));
            const cleanId = sanitizeId(el.id);
            const idSuffix = cleanId ? ('#' + cleanId) : '';
            return kind + idSuffix + ' "' + txt.replace(/"/g, '\\\\"') + '"';
          };

          // Full reads keep table rows and list items whole: the innermost `tr` / `li` (or ARIA row / listitem)
          // is one line, and its cells and spans are not read again.
          const dataItems = new Set();
          const isDataItem = (el, tag, role) => {
            if (inControl(el)) return false;
            if (tag === 'tr' || role === 'row') return !el.querySelector('tr, [role="row"]');
            return (tag === 'li' || role === 'listitem') && !el.querySelector('li, [role="listitem"]');
          };
          // A list item that only wraps links or buttons (nav menus) reads as those refs; its line would repeat them.
          const LINK_LIKE = 'a[href], button, [role="button"], [role="link"], [role="menuitem"], [role="tab"]';
          const onlyControlText = (el, win) => {
            for (const n of el.childNodes) {
              if (n.nodeType === 3) {
                if (clean(n.textContent)) return false;
              } else if (isElementLike(n) && !n.matches(LINK_LIKE) && extractSafeText(n, win) && !onlyControlText(n, win)) {
                return false;
              }
            }
            return true;
          };
          const inDataItem = (el) => {
            if (!dataItems.size) return false;
            for (let p = el.parentElement; p; p = p.parentElement) if (dataItems.has(p)) return true;
            return false;
          };

          const NON_CONTENT_TAGS = new Set(['html', 'body', 'input', 'textarea', 'select', 'option', 'button', 'a', 'iframe']);
          const TEXT_BLOCK_TAGS = new Set(['p', 'strong', 'b', 'em', 'li', 'td', 'th', 'dt', 'dd', 'blockquote', 'figcaption', 'pre']);
          const SUMMARY_HINT = /(status|price|total|subtotal|summary|count|result|message|error|alert|notice|badge|cart|heading|title)/i;
          const shouldEmitContentEl = (el, summaryMode) => {
            const tag = el.tagName.toLowerCase();
            if (SKIP_TAGS.has(tag) || NON_CONTENT_TAGS.has(tag)) {
              return false;
            }
            if (inControl(el)) {
              return false;
            }
            // An editor's paragraphs already read as its textbox value.
            if (summaryMode && el.isContentEditable) return false;
            const explicitRole = clean(el.getAttribute('role')).toLowerCase();
            const isHeading = HEADING_TAG.test(tag) || explicitRole === 'heading';
            const isStatus = explicitRole === 'status' || explicitRole === 'alert' || el.hasAttribute('aria-live');
            if (isHeading || isStatus) return true;
            const isLeaf = el.children.length === 0;
            if (TEXT_BLOCK_TAGS.has(tag)) {
              return isLeaf || !summaryMode || hasDirectText(el);
            }
            if (el.id && (isLeaf || hasDirectText(el))) return true;
            if ((tag === 'div' || tag === 'span' || tag === 'section') && isLeaf) {
              if (!summaryMode) return true;
              const hint = (el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '');
              return SUMMARY_HINT.test(hint);
            }
            return false;
          };

          let startRoot = null;
          let startDoc = document;
          let startWin = window;
          let startFrameID = 0;
          let startFrameChain = [];
          let startOffset = { x: 0, y: 0 };

          // A scope that resolves to nothing fails before touching the generation or ref map, so earlier
          // refs keep working. The payload has no `tree`, so decodeSnapshot returns nil and engines keep
          // their diff baseline.
          let scopeEl = null;
          if (ROOT_REF !== null) {
            const scoped = resolveProbeEntry(map, ROOT_REF);
            if (!scoped?.el?.isConnected || (Array.isArray(scoped.frameChain) && !scoped.frameChain.every((f) => f && f.isConnected))) {
              return { error: 'Ref not found or expired: ' + ROOT_REF + '; earlier refs still work' };
            }
            scopeEl = scoped.el;
            startDoc = scopeEl.ownerDocument || document;
            startWin = startDoc.defaultView || window;
            startFrameID = typeof scoped.frameID === 'number' ? scoped.frameID : 0;
            startFrameChain = Array.isArray(scoped.frameChain) ? scoped.frameChain : [];
            startOffset = viewportOffsetForFrameChain(startFrameChain);
          }
          if (SELECTOR) {
            try {
              startRoot = scopeEl?.matches?.(SELECTOR) ? scopeEl : (scopeEl || document).querySelector(SELECTOR);
            } catch (_) {
              return { error: 'Invalid CSS selector: ' + SELECTOR };
            }
            if (!startRoot) {
              return { error: 'No element matches selector ' + SELECTOR + (scopeEl ? ' inside ' + ROOT_REF : '') + '; earlier refs still work' };
            }
          } else {
            startRoot = scopeEl || document.body || document.documentElement;
          }

          // A ref scope reads part of the current generation instead of starting one: its elements keep the refs
          // the last snapshot gave them, new ones continue that numbering, and short refs elsewhere stay valid.
          const SCOPED = ROOT_REF !== null && typeof globalThis.__ohmLatestGen === 'number';
          const REF_GEN = SCOPED ? globalThis.__ohmLatestGen : GEN;
          const knownRefs = new Map();
          const knownFrames = new Map();
          const nextIndexByFrame = new Map();
          let nextFrameID = startFrameID;
          if (SCOPED) {
            for (const [key, entry] of map) {
              const m = typeof key === 'string' ? /^g(\\d+)-f(\\d+)-e(\\d+)$/.exec(key) : null;
              if (!m || Number(m[1]) !== REF_GEN) continue;
              const frameID = Number(m[2]);
              const idx = Number(m[3]);
              if (entry?.el) knownRefs.set(entry.el, { frameID, idx });
              const chain = entry?.frameChain;
              if (frameID > 0 && Array.isArray(chain) && chain.length) knownFrames.set(chain[chain.length - 1], frameID);
              nextIndexByFrame.set(frameID, Math.max(nextIndexByFrame.get(frameID) || 0, idx));
              nextFrameID = Math.max(nextFrameID, frameID);
            }
          } else {
            map.clear();
            globalThis.__ohmLatestGen = GEN;
          }

          const refs = [];
          const treeLines = [];
          const summaryLines = [];
          const prioritySummaryLines = [];
          const MAX_PRIORITY_SUMMARY = 8;
          const seenTexts = new Set();
          const summaryEls = [];
          const controlRows = new Set();
          let contentLineCount = 0;
          let busyLines = 0;
          let truncated = false;
          const hinted = new Set();
          const hintOnce = (key, text) => { if (!hinted.has(key)) { hinted.add(key); treeLines.push('# ' + key + ': ' + text); } };

          const CAMEL_BOUNDARY = /([a-z])([A-Z])/g;
          const NON_LETTERS = /[^a-z]+/;
          const STATUS_WORD = /^(results?|success[a-z]*|confirm[a-z]*|submitted|thank[a-z]*|errors?|alerts?|status|toasts?|banners?|notices?|messages?)$/;
          const isPriorityStatusEl = (el) => {
            const explicitRole = clean(el.getAttribute('role')).toLowerCase();
            if (explicitRole === 'alert' || explicitRole === 'status' || el.hasAttribute('aria-live')) return true;
            const tag = el.tagName ? el.tagName.toLowerCase() : '';
            if (tag === 'output') return true;
            const cls = typeof el.className === 'string' ? el.className : '';
            if (!el.id && !cls) return false;
            // Whole words only (camelCase split): `#team-project-labels-and-statuses` is a heading anchor, not a banner.
            const hint = ((el.id || '') + ' ' + cls).replace(CAMEL_BOUNDARY, '$1 $2').toLowerCase();
            if (!hint.split(NON_LETTERS).some((w) => STATUS_WORD.test(w))) return false;
            // A class like "message-input" marks a composer, not a banner.
            return !el.querySelector('input, select, textarea');
          };

          const walkDocument = (rootEl, frameID, doc, win, offsetX, offsetY, frameChain) => {
            if (!rootEl || truncated) return;
            const docOrigin = originForDocument(doc, topOriginStr);

            // `transparent` marks an opacity:0 subtree: its controls stay actionable refs (custom-styled
            // inputs are often transparent), but its text never reads as a shown banner.
            const visit = (el, parentTransparent) => {
              if (!isElementLike(el) || truncated) return;
              const tag = el.tagName ? el.tagName.toLowerCase() : '';
              if (SKIP_TAGS.has(tag)) return;

              let transparent = false;
              if (!SHOW_HIDDEN) {
                if (el.hidden || el.getAttribute('aria-hidden') === 'true' || el.hasAttribute('inert')) return;
                const style = styleOf(el, win);
                if (style.display === 'none') return;
                transparent = parentTransparent || isTransparent(el, style);
              }

              if (tag === 'iframe') {
                if (isVisibleEl(el, win)) {
                  let childDoc = null;
                  let childWin = null;
                  try {
                    childDoc = el.contentDocument;
                    childWin = el.contentWindow;
                    if (childDoc && childWin) {
                      void childDoc.documentElement;
                      void childWin.location.href;
                    }
                  } catch (_) {
                    childDoc = null;
                    childWin = null;
                  }
                  const childRoot = childDoc ? (childDoc.body || childDoc.documentElement) : null;
                  if (childDoc && childWin && childRoot) {
                    const ir = rectOf(el);
                    const st = styleOf(el, win);
                    const bl = parseFloat(st.borderLeftWidth) || 0;
                    const bt = parseFloat(st.borderTopWidth) || 0;
                    const pl = parseFloat(st.paddingLeft) || 0;
                    const pt = parseFloat(st.paddingTop) || 0;
                    const childFrameID = knownFrames.get(el) ?? ++nextFrameID;
                    walkDocument(
                      childRoot,
                      childFrameID,
                      childDoc,
                      childWin,
                      offsetX + ir.left + bl + pl,
                      offsetY + ir.top + bt + pt,
                      [...frameChain, el]
                    );
                  }
                }
                return;
              }

              if (isVisibleEl(el, win)) {
                const scrollableBox = isScrollableContainer(el, win);
                const interactive = isInteractiveEl(el, win);
                const explicitRole = clean(el.getAttribute('role')).toLowerCase();
                const isHeading = HEADING_TAG.test(tag) || explicitRole === 'heading';
                let emitAsRef = interactive;

                if (!interactive && !transparent) {
                  const sensitiveNonInteractive = isSensitiveElement(el);
                  // Layout tables (Hacker News) nest rows: only the innermost one is a data row.
                  if (INTERACTIVE_ONLY && tag === 'tr' && refs.length < MAX_REFS && !el.closest('thead') &&
                      !el.querySelector('tr') && el.querySelector('a[href], button, input, select, textarea')) {
                    // Repeated row controls (checkbox, Edit, Delete) only make sense next to their row's data.
                    const txt = sensitiveNonInteractive ? REDACTED : extractSafeText(el, win).slice(0, 80);
                    if (txt) {
                      controlRows.add(el);
                      treeLines.push('row "' + txt.replace(/"/g, '\\\\"') + '"');
                    }
                  } else if (INTERACTIVE_ONLY) {
                    const isPriority = isPriorityStatusEl(el);
                    if (((isPriority && prioritySummaryLines.length < MAX_PRIORITY_SUMMARY) ||
                        (summaryLines.length < MAX_SUMMARY_LINES && shouldEmitContentEl(el, true))) &&
                        !(controlRows.size && controlRows.has(el.closest('tr')))) {
                      const txt = sensitiveNonInteractive ? REDACTED : extractSafeText(el, win).slice(0, 180);
                      // Nested wrappers (chat bubbles, cards) repeat their parent's text piecewise.
                      if (txt && !seenTexts.has(txt) && !summaryEls.some(([s, t]) => s.contains(el) && t.includes(txt))) {
                        seenTexts.add(txt);
                        summaryEls.push([el, txt]);
                        const line = formatContentLine(el, txt);
                        if (isPriority && prioritySummaryLines.length < MAX_PRIORITY_SUMMARY) {
                          prioritySummaryLines.push(line);
                        } else if (summaryLines.length < MAX_SUMMARY_LINES) {
                          summaryLines.push(line);
                        }
                      }
                    }
                  } else if (tag === 'img' && clean(el.getAttribute('alt')).length > 0 && refs.length < MAX_REFS) {
                    emitAsRef = true;
                  } else if (!isHeading && inDataItem(el)) {
                    // Already read as part of its table row or list item.
                  } else if (isDataItem(el, tag, explicitRole)) {
                    // A row reads as one `|`-joined line and is never deduped: repeated cell values are real data.
                    dataItems.add(el);
                    const isRow = tag === 'tr' || explicitRole === 'row';
                    const cells = isRow ? Array.from(el.children) : [];
                    const txt = sensitiveNonInteractive ? REDACTED : (cells.length > 1
                      ? cells.map((c) => extractSafeText(c, win)).join(' | ')
                      : extractSafeText(el, win)).slice(0, 400);
                    if (txt.replace(/[\\s|]/g, '') && (isRow || (!seenTexts.has(txt) && !onlyControlText(el, win)))) {
                      seenTexts.add(txt);
                      if (contentLineCount >= MAX_CONTENT_LINES) {
                        truncated = true;
                      } else {
                        contentLineCount += 1;
                        treeLines.push(formatContentLine(el, txt, isRow ? 'row' : 'listitem'));
                      }
                    }
                  } else if (shouldEmitContentEl(el, false)) {
                    const txt = sensitiveNonInteractive ? REDACTED : extractSafeText(el, win).slice(0, 200);
                    if (txt && !seenTexts.has(txt)) {
                      seenTexts.add(txt);
                      if (isHeading && refs.length < MAX_REFS) {
                        emitAsRef = true;
                      } else if (contentLineCount >= MAX_CONTENT_LINES) {
                        truncated = true;
                      } else {
                        contentLineCount += 1;
                        treeLines.push(formatContentLine(el, txt));
                      }
                    }
                  }
                }

                if (emitAsRef) {
                  if (refs.length >= MAX_REFS) {
                    truncated = true;
                    return;
                  }

                  const known = knownRefs.get(el);
                  const idx = known?.frameID === frameID ? known.idx : (nextIndexByFrame.get(frameID) || 0) + 1;
                  if (idx > (nextIndexByFrame.get(frameID) || 0)) nextIndexByFrame.set(frameID, idx);
                  const shortRef = frameID === 0 ? ('e' + idx) : ('f' + frameID + 'e' + idx);
                  const raw = 'g' + REF_GEN + '-f' + frameID + '-e' + idx;
                  // A plain scrolling container (chat log, table viewport) reads as a scrollbox named by
                  // its label or id; its whole text would repeat every row and message inside it.
                  const typeLower = tag === 'input' ? (el.getAttribute('type') || el.type || 'text').toLowerCase() : '';
                  const plainScroller = scrollableBox && roleOf(el) === tag && !el.isContentEditable;
                  // A label standing in for a hidden custom radio/checkbox reads as that control, with its state.
                  const proxied = tag === 'label' && el.control && ['radio', 'checkbox'].includes((el.control.type || '').toLowerCase()) ? el.control : null;
                  const stateEl = proxied || el;
                  const choiceType = proxied ? proxied.type.toLowerCase() : typeLower;
                  const role = plainScroller ? 'scrollbox' : roleOf(stateEl);
                  const rawHref = tag === 'a' ? (el.href || el.getAttribute('href') || null) : null;
                  const sensitive = isSensitiveElement(el) || isSensitiveHref(rawHref);
                  const href = (rawHref && sensitive) ? REDACTED : (rawHref ? clean(rawHref) : null);
                  const name = sensitive
                    ? (clean(el.getAttribute('aria-label')) || clean(el.getAttribute('placeholder')) || clean(el.getAttribute('name')) || (tag === 'a' ? 'Sensitive link' : 'Password'))
                    : (plainScroller
                      ? (clean(el.getAttribute('aria-label')) || clean(el.id) || extractSafeText(el, win).slice(0, 40))
                      : labelFor(el, doc, win));
                  const r = rectOf(el);
                  const absRect = { x: r.x + offsetX, y: r.y + offsetY, width: r.width, height: r.height };
                  // APG sliders and spinbuttons are divs that hold their value in aria-valuenow and take keys.
                  const ariaRange = tag !== 'input' && ['slider', 'spinbutton'].includes(role) && el.hasAttribute('aria-valuenow');
                  const editable = !isDisabled(el) && !el.readOnly && (
                    ariaRange ||
                    tag === 'textarea' ||
                    el.isContentEditable ||
                    (tag === 'input' && !['button', 'submit', 'reset', 'checkbox', 'radio', 'hidden', 'file', 'image'].includes((el.getAttribute('type') || el.type || 'text').toLowerCase()))
                  );
                  const submitLike = (tag === 'button' && (el.getAttribute('type') || 'submit').toLowerCase() === 'submit') ||
                    (tag === 'input' && (typeLower === 'submit' || typeLower === 'image'));

                  let val = null;
                  if (sensitive) {
                    val = REDACTED;
                  } else if (tag === 'select' && el.multiple) {
                    const picked = Array.from(el.selectedOptions, (o) => clean(o.textContent)).join(', ');
                    if (picked) val = picked.slice(0, 120);
                  } else if ((typeLower === 'checkbox' || typeLower === 'radio') && (el.value === 'on' || el.value === name)) {
                    // The implicit "on" (or a value equal to the label) says nothing the checked flag does not.
                  } else if (tag === 'input' || tag === 'textarea' || tag === 'select') {
                    const rawVal = el.value ?? '';
                    if (rawVal.length > 0) val = String(rawVal).slice(0, 120);
                  } else if (el.isContentEditable) {
                    const rawVal = extractSafeText(el, win);
                    if (rawVal.length > 0) val = rawVal.slice(0, 120);
                  } else if (ariaRange) {
                    const now = clean(el.getAttribute('aria-valuenow')), text = clean(el.getAttribute('aria-valuetext'));
                    val = (text && text !== now ? now + ' (' + text + ')' : now).slice(0, 120);
                  }

                  const actions = [];
                  if (interactive) actions.push('click', 'focus', 'hover');
                  if (scrollableBox) actions.push('scroll');
                  if (editable) actions.push('type');
                  if (tag === 'select') actions.push('select');
                  const ownsHiddenFileInput = !(tag === 'input' && typeLower === 'file') && Boolean(fileInputFor(el));
                  if ((tag === 'input' && typeLower === 'file') || ownsHiddenFileInput) actions.push('upload');

                  // Act/verify re-derive the fingerprint from the element itself, never the display role
                  // (scrollbox, or radio for a proxy label).
                  const fp = fingerprintFor(el, roleOf(el));
                  map.set(raw, {
                    el, fingerprint: fp, origin: docOrigin, frameID, frameChain,
                    text: clean(el.textContent).slice(0, 160), docX: r.x + win.scrollX, docY: r.y + win.scrollY
                  });

                  refs.push({
                    raw,
                    generation: REF_GEN,
                    frameID,
                    elementIndex: idx,
                    role,
                    name,
                    tag,
                    rect: absRect,
                    fingerprint: fp,
                    origin: docOrigin,
                    isSensitive: sensitive,
                    isEditable: editable,
                    isSubmitLike: submitLike,
                    href,
                    value: val,
                    actions
                  });

                  let line = '[' + shortRef + '] ' + role;
                  if (name) line += ' "' + name.replace(/"/g, '\\\\"') + '"';
                  if (stateEl.required || el.getAttribute('aria-required') === 'true') line += ' required';
                  // aria-invalid, or :user-invalid (only after an edit or a failed submit), never a fresh required field.
                  let userInvalid = false;
                  try { userInvalid = stateEl.matches(':user-invalid'); } catch (_) {}
                  if (stateEl.getAttribute('aria-invalid') === 'true' || userInvalid) {
                    const why = sensitive ? '' : (textOfIds(stateEl, 'aria-errormessage') || clean(stateEl.validationMessage) || textOfIds(stateEl, 'aria-describedby'));
                    line += ' invalid' + (why ? '="' + why.slice(0, 100).replace(/"/g, '\\\\"') + '"' : '');
                  }
                  if ((tag === 'input' || proxied) && (choiceType === 'checkbox' || choiceType === 'radio')) {
                    line += stateEl.checked ? ' checked' : ' unchecked';
                  } else if (el.hasAttribute('aria-checked')) {
                    line += ({ true: ' checked', mixed: ' mixed' })[el.getAttribute('aria-checked')] || ' unchecked';
                  }
                  const states = stateFlagsFor(el);
                  if (states.length) line += ' ' + states.join(' ');
                  if (val !== null) line += ' value="' + sanitizeAttr(val) + '"';
                  if (tag === 'input' && ['date', 'time', 'datetime-local', 'month', 'week'].includes(typeLower)) line += ' type=' + typeLower;
                  if (tag === 'input' && ['range', 'number', 'date', 'time', 'datetime-local', 'month', 'week'].includes(typeLower)) {
                    const mn = sanitizeAttr(el.getAttribute('min')), mx = sanitizeAttr(el.getAttribute('max'));
                    if (mn !== '') line += ' min=' + mn;
                    if (mx !== '') line += ' max=' + mx;
                  }
                  if (ariaRange) {
                    for (const [k, a] of [['min', 'aria-valuemin'], ['max', 'aria-valuemax']]) {
                      const av = sanitizeAttr(el.getAttribute(a));
                      if (av) line += ' ' + k + '=' + av;
                    }
                  }
                  if (tag === 'select' && el.multiple) line += ' multiple';
                  // Without it, agents read a labeled editor as a plain input and go hunting for "the rich text editor".
                  if (el.isContentEditable) line += ' richtext';
                  if (tag === 'select' && el.options && el.options.length > 0) {
                    const opts = [];
                    for (let oi = 0; oi < el.options.length && opts.length < 8; oi++) {
                      const opt = el.options[oi];
                      const ot = clean(opt.textContent || opt.label || opt.value);
                      if (ot && (opt.value || oi > 0)) opts.push(ot.slice(0, 40));
                    }
                    if (opts.length > 0) {
                      line += ' options=' + JSON.stringify(opts);
                    }
                  }
                  if (ownsHiddenFileInput) line += ' upload';
                  if (href) line += ' href="' + href.replace(/"/g, '\\\\"') + '"';
                  // Keyboard-driven ARIA widgets: say once how to operate them, so agents skip a wasted click.
                  if (role === 'treeitem' && el.hasAttribute('aria-expanded')) {
                    hintOnce('tree', 'press ArrowRight on a collapsed treeitem to expand it, ArrowLeft to collapse (clicking one may only select or navigate)');
                  }
                  if (ariaRange && editable) hintOnce(role, 'type a number into it to set its value');
                  treeLines.push(line);
                } else if (el.getAttribute('aria-busy') === 'true' && !transparent && busyLines++ < 3) {
                  const label = clean(el.getAttribute('aria-label')) || textOfIds(el, 'aria-labelledby');
                  const busyId = sanitizeId(el.id);
                  treeLines.push('# busy ' + (explicitRole || tag) + (busyId ? '#' + busyId : '') +
                    (label ? ' "' + label.slice(0, 60).replace(/"/g, '\\\\"') + '"' : '') + ': still loading; wait before acting on it');
                }
              }

              if (el.shadowRoot) {
                for (const sc of el.shadowRoot.children) {
                  if (truncated) break;
                  visit(sc, transparent);
                }
              }
              for (const child of el.children) {
                if (truncated) break;
                visit(child, transparent);
              }
            };

            visit(rootEl, false);
          };

          // A blocking modal (native showModal(), or a visible role=dialog aria-modal over a full-viewport
          // backdrop) leaves the page behind it unclickable, so its refs only bait clicks on occluded
          // controls. Hidden, empty, covered, or non-blocking aria-modal elements never scope the walk.
          const hitIn = (box, x, y) => { const hit = document.elementFromPoint(x, y); return Boolean(hit && box.contains(hit)); };
          const shownBox = (n) => { const r = n.getBoundingClientRect(); return r.width > 0 && r.height > 0 && isRenderedVisible(n); };
          const MODAL_TARGETS = 'a[href], button, input:not([type="hidden"]), select, textarea, summary, [role="button"], [role="link"], [tabindex]:not([tabindex="-1"]), [contenteditable="true"]';
          const usableModal = (m) => shownBox(m) && !m.closest('[inert], [aria-hidden="true"]') &&
            Array.from(m.querySelectorAll(MODAL_TARGETS)).some(shownBox);
          const isBackdrop = (n) => {
            for (; n && n !== document.body && n !== document.documentElement; n = n.parentElement) {
              if (styleOf(n, window).position !== 'fixed') continue;
              const b = n.getBoundingClientRect();
              return b.width >= innerWidth * 0.9 && b.height >= innerHeight * 0.9;
            }
            return false;
          };
          // The box's on-screen center (clipped to the viewport) hits the box itself, i.e. nothing covers it.
          const onTop = (n) => {
            const r = n.getBoundingClientRect();
            const x0 = Math.max(r.left, 0), x1 = Math.min(r.right, innerWidth), y0 = Math.max(r.top, 0), y1 = Math.min(r.bottom, innerHeight);
            return x1 > x0 && y1 > y0 && hitIn(n, (x0 + x1) / 2, (y0 + y1) / 2);
          };
          const blocksPage = (m) => {
            const r = m.getBoundingClientRect();
            return onTop(m) && [[2, 2], [innerWidth - 3, 2], [2, innerHeight - 3], [innerWidth - 3, innerHeight - 3]]
              .filter(([x, y]) => x < r.left || x > r.right || y < r.top || y > r.bottom)
              .every(([x, y]) => hitIn(m, x, y) || isBackdrop(document.elementFromPoint(x, y)));
          };
          const qsa = (sel) => { try { return Array.from(document.querySelectorAll(sel)); } catch (_) { return []; } };
          let walkRoots = startRoot ? [startRoot] : [];
          if (startRoot && ROOT_REF === null && !SELECTOR && !SHOW_HIDDEN) {
            const nativeModal = qsa('dialog:modal').filter(usableModal).pop();
            const modal = nativeModal ||
              qsa('[aria-modal="true"]:is([role="dialog"], [role="alertdialog"], dialog)').filter((m) => usableModal(m) && blocksPage(m)).pop();
            // showModal() inerts everything else; an aria-modal backdrop still lets menus, toasts, and popovers
            // opened from the modal (portaled to <body>) render above it.
            if (nativeModal) walkRoots = [nativeModal];
            else if (modal) {
              const roots = [...new Set([modal, ...Array.from(document.body?.children || []).filter((s) => !s.contains(modal) && shownBox(s) && onTop(s)), ...qsa(':popover-open')])];
              walkRoots = roots.filter((n) => !roots.some((o) => o !== n && o.contains(n)));
            }
            if (modal) {
              const lb = modal.getAttribute('aria-labelledby');
              const name = clean(modal.getAttribute('aria-label')) ||
                (lb ? lb.split(/\\s+/).map((id) => clean(document.getElementById(id)?.textContent)).filter(Boolean).join(' ') : '') ||
                clean(modal.querySelector('h1, h2, h3, h4, [role="heading"]')?.textContent);
              treeLines.push('# modal' + (name ? ' "' + name.slice(0, 80).replace(/"/g, '\\\\"') + '"' : '') +
                ' open: the page behind it is blocked; close or finish it first');
            }
          }
          for (const root of walkRoots) {
            walkDocument(root, startFrameID, startDoc, startWin, startOffset.x, startOffset.y, startFrameChain);
          }

          const allSummary = [...prioritySummaryLines, ...summaryLines];
          const combinedLines = allSummary.length > 0
            ? ['# summary', ...allSummary, ...treeLines]
            : treeLines;
          const tree = combinedLines.join('\\n');
          const diff = computeDiff(tree);

          return {
            generation: REF_GEN,
            url: location.href || '',
            title: clean(document.title),
            origin: topOriginStr,
            tree,
            diff,
            refs,
            truncated
          };
        }
        """

    private static func fnv1aHex(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// Generates the isolated-world hit-testing script at viewport CSS point `(x, y)`.
    public static func elementAtPointScript(x: Double, y: Double, generation: Int) -> String {
        return """
            (() => {
              const GEN = \(generation);
              const REDACTED = "[REDACTED]";
              const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();

              if (!(globalThis.__ohmProbeMap instanceof Map)) {
                globalThis.__ohmProbeMap = new Map();
              }

            \(sensitiveElementJSHelper)

            \(resolveProbeEntryJSHelper)

              let curDoc = document;
              let curWin = window;
              let ptX = \(x);
              let ptY = \(y);
              let frameID = 0;
              const frameChain = [];
              let el = null;

              for (let depth = 0; depth < 8; depth++) {
                el = curDoc.elementFromPoint(ptX, ptY);
                while (el && el.shadowRoot) {
                  const deeper = el.shadowRoot.elementFromPoint(ptX, ptY);
                  if (!deeper || deeper === el) break;
                  el = deeper;
                }
                if (!el) return null;
                if (el.tagName && el.tagName.toLowerCase() === 'iframe') {
                  let childDoc = null;
                  let childWin = null;
                  try {
                    childDoc = el.contentDocument;
                    childWin = el.contentWindow;
                    if (childDoc && childWin) {
                      void childDoc.documentElement;
                      void childWin.location.href;
                    }
                  } catch (_) {
                    childDoc = null;
                    childWin = null;
                  }
                  if (childDoc && childWin) {
                    const ir = el.getBoundingClientRect();
                    const st = curWin.getComputedStyle(el);
                    ptX -= ir.left + (parseFloat(st.borderLeftWidth) || 0) + (parseFloat(st.paddingLeft) || 0);
                    ptY -= ir.top + (parseFloat(st.borderTopWidth) || 0) + (parseFloat(st.paddingTop) || 0);
                    frameChain.push(el);
                    frameID += 1;
                    curDoc = childDoc;
                    curWin = childWin;
                    continue;
                  }
                }
                break;
              }
              if (!el) return null;

              const tag = el.tagName.toLowerCase();
              const role = clean(el.getAttribute('role')).toLowerCase() || (tag === 'a' ? 'link' : tag);
              const originStr = originForDocument(curDoc, originForDocument(document, 'null'));

              const anchor = (tag === 'a' || tag === 'area') ? el : (typeof el.closest === 'function' ? el.closest('a[href], area[href]') : null);
              const rawHref = anchor ? (anchor.href || anchor.getAttribute('href') || null) : null;
              const sensitive = isSensitiveElement(el) || isSensitiveHref(rawHref);
              const href = (rawHref && sensitive) ? REDACTED : rawHref;

              const cssSelectorFor = (node) => {
                const cssEscape = curWin.CSS?.escape || CSS.escape;
                if (node.id) return '#' + cssEscape(node.id);
                const parts = [];
                let cur = node;
                while (cur && cur.nodeType === 1 && cur !== curDoc.documentElement) {
                  let seg = cur.tagName.toLowerCase();
                  if (cur.id) {
                    parts.unshift('#' + cssEscape(cur.id));
                    break;
                  }
                  if (cur.parentElement) {
                    const sameTag = Array.from(cur.parentElement.children).filter((c) => c.tagName === cur.tagName);
                    if (sameTag.length > 1) {
                      seg += ':nth-of-type(' + (sameTag.indexOf(cur) + 1) + ')';
                    }
                  }
                  parts.unshift(seg);
                  cur = cur.parentElement;
                }
                return parts.join(' > ');
              };

              const style = curWin.getComputedStyle(el);
              const computedStyles = {
                display: style.display,
                position: style.position,
                color: style.color,
                backgroundColor: style.backgroundColor,
                fontSize: style.fontSize,
                fontWeight: style.fontWeight,
                visibility: style.visibility,
                cursor: style.cursor
              };

              let frameworkHint = null;
              const keys = Object.keys(el);
              if (keys.some((k) => k.startsWith('__reactFiber$') || k.startsWith('__reactProps$'))) {
                frameworkHint = 'React';
              } else if (el.__vueParentComponent || el.__vue_app__ || curDoc.querySelector('[data-v-app]')) {
                frameworkHint = 'Vue';
              } else if (keys.some((k) => k.startsWith('__svelte'))) {
                frameworkHint = 'Svelte';
              } else if (el.hasAttribute('ng-version') || keys.some((k) => k.startsWith('__ng'))) {
                frameworkHint = 'Angular';
              }

              const rawIdx = (globalThis.__ohmPickCounter = (globalThis.__ohmPickCounter || 0) + 1);
              const raw = 'g' + GEN + '-f' + frameID + '-p' + rawIdx;
              const r = el.getBoundingClientRect();
              const off = viewportOffsetForFrameChain(frameChain);
              const absRect = { x: r.x + off.x, y: r.y + off.y, width: r.width, height: r.height };
              const name = sensitive
                ? (clean(el.getAttribute('aria-label')) || clean(el.getAttribute('placeholder')) || clean(el.getAttribute('name')) || (tag === 'a' ? 'Sensitive link' : 'Password'))
                : (clean(el.getAttribute('aria-label')) || clean(el.innerText || el.textContent).slice(0, 120) || clean(el.getAttribute('placeholder')) || clean(el.getAttribute('name')));
              const textPreview = sensitive ? REDACTED : clean(el.innerText || el.textContent || el.value || '').slice(0, 160);
              const val = sensitive ? REDACTED : ((tag === 'input' || tag === 'textarea' || tag === 'select') ? String(el.value ?? '').slice(0, 120) : null);
              const editable = !el.disabled && !el.readOnly && (tag === 'textarea' || el.isContentEditable || tag === 'input');
              const fp = [tag, role, el.id || '', el.getAttribute('name') || '', ''].join('|');

              globalThis.__ohmProbeMap.set(raw, { el, fingerprint: fp, origin: originStr, frameID, frameChain });

              return {
                ref: {
                  raw,
                  generation: GEN,
                  frameID,
                  elementIndex: rawIdx,
                  role,
                  name,
                  tag,
                  rect: absRect,
                  fingerprint: fp,
                  origin: originStr,
                  isSensitive: sensitive,
                  isEditable: editable,
                  isSubmitLike: tag === 'button' || (tag === 'input' && (el.type || '').toLowerCase() === 'submit'),
                  href,
                  value: val,
                  actions: editable ? ['click', 'focus', 'hover', 'type'] : ['click', 'focus', 'hover']
                },
                computedStyles,
                cssSelector: cssSelectorFor(el),
                textPreview,
                frameworkHint,
                isSensitive: sensitive
              };
            })()
            """
    }

    /// Isolated-world script for a coordinate (viewport CSS point) click.
    /// Descends same-origin iframes and open shadow roots, then activates the hit element.
    public static func coordinateClickScript(x: Double, y: Double) -> String {
        """
        (() => {
          const X = \(x), Y = \(y);
          const hitAt = (startDoc, startX, startY) => {
            let doc = startDoc;
            let px = startX, py = startY;
            let el = null;
            for (let depth = 0; depth < 8; depth++) {
              el = doc.elementFromPoint(px, py);
              while (el && el.shadowRoot) {
                const deeper = el.shadowRoot.elementFromPoint(px, py);
                if (!deeper || deeper === el) break;
                el = deeper;
              }
              if (!el) return null;
              if (el.tagName && el.tagName.toLowerCase() === 'iframe') {
                let childDoc = null;
                try {
                  childDoc = el.contentDocument;
                  if (childDoc) void childDoc.documentElement;
                } catch (_) {
                  childDoc = null;
                }
                if (childDoc && doc.defaultView) {
                  const ir = el.getBoundingClientRect();
                  const st = doc.defaultView.getComputedStyle(el);
                  px -= ir.left + (parseFloat(st.borderLeftWidth) || 0) + (parseFloat(st.paddingLeft) || 0);
                  py -= ir.top + (parseFloat(st.borderTopWidth) || 0) + (parseFloat(st.paddingTop) || 0);
                  doc = childDoc;
                  continue;
                }
              }
              break;
            }
            return el;
          };

          const el = hitAt(document, X, Y);
          if (!el) return { succeeded: false, error: 'no element at point' };

          const box = el.getBoundingClientRect();
          const rect = { x: box.left, y: box.top, width: box.width, height: box.height };
          const tag = (el.tagName || '').toLowerCase();
          try {
            if (typeof el.focus === 'function' && document.activeElement !== el) el.focus();
          } catch (_) {}
          try {
            el.click();
          } catch (_) {
            return { succeeded: false, error: 'click() failed', rect: rect };
          }
          return { succeeded: true, rect: rect, navigatedURL: document.URL || null };
        })()
        """
    }

    /// Isolated-world script for a slider/puzzle drag between two viewport CSS points.
    /// Synthesizes a stepped pointer/mouse sequence on the element under the start point.
    public static func coordinateDragScript(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        steps: Int = 20
    ) -> String {
        let count = max(2, min(steps, 60))
        return """
            (() => {
              const X0 = \(fromX), Y0 = \(fromY), X1 = \(toX), Y1 = \(toY), STEPS = \(count);
              const el = document.elementFromPoint(X0, Y0);
              if (!el) return { succeeded: false, error: 'no element at drag start' };
              const box = el.getBoundingClientRect();
              const point = (x, y) => ({
                identifier: 1, bubbles: true, cancelable: true,
                clientX: x, clientY: y, pageX: x, pageY: y,
                screenX: x, screenY: y, offsetX: x, offsetY: y
              });
              const send = (type, x, y, mousedown) => {
                const init = Object.assign(point(x, y), { buttons: mousedown ? 1 : 0 });
                try {
                  el.dispatchEvent(new PointerEvent(type, Object.assign({ pointerId: 1, isPrimary: true, pointerType: 'mouse' }, init)));
                } catch (_) {}
                if (type.indexOf('pointer') === 0 && mousedown !== undefined) {
                  try { el.dispatchEvent(new MouseEvent(type.replace('pointer', 'mouse'), init)); } catch (_) {}
                }
              };
              try {
                if (typeof el.focus === 'function' && document.activeElement !== el) el.focus();
              } catch (_) {}
              send('pointerdown', X0, Y0, 1);
              for (let i = 1; i <= STEPS; i++) {
                const t = i / STEPS;
                send('pointermove', X0 + (X1 - X0) * t, Y0 + (Y1 - Y0) * t, 1);
              }
              send('pointerup', X1, Y1, 0);
              const rect = { x: box.left, y: box.top, width: box.width, height: box.height };
              return { succeeded: true, rect: rect, navigatedURL: document.URL || null };
            })()
            """
    }

    /// Read-only detection script for interstitial bot challenges. Returns the first matched
    /// `{ kind, ref, rect }` or `null`; never mutates the page, so it is safe on any document.
    public static let challengeDetectionScript: String = """
        (() => {
          const q = (sel) => { try { return document.querySelector(sel); } catch (_) { return null; } };
          const frameWith = (frag) => {
            const list = Array.from(document.querySelectorAll('iframe'));
            return list.find((f) => (f.src || '').indexOf(frag) !== -1) || null;
          };
          const refFor = (el) => {
            if (!(globalThis.__ohmProbeMap instanceof Map)) return null;
            for (const [raw, entry] of globalThis.__ohmProbeMap) {
              if (entry && entry.el === el) return raw;
            }
            return null;
          };
          const match = () => {
            let el = q('#g-recaptcha-response') || q('.g-recaptcha') || q('#recaptcha-anchor')
              || q('.grecaptcha-badge') || frameWith('google.com/recaptcha');
            if (el) return { kind: 'recaptcha', el };
            el = q('#cf-chl') || q('#cf-chl-widget') || q('[id^="cf-chl-widget"]')
              || q('#challenge-running') || frameWith('challenges.cloudflare.com');
            if (el) return { kind: 'turnstile', el };
            el = q('.h-captcha') || q('[id^="hcaptcha"]') || frameWith('hcaptcha.com');
            if (el) return { kind: 'hcaptcha', el };
            el = q('#t-captcha') || q('.tcaptcha-transform') || q('#TCaptcha_iframe') || frameWith('tcaptcha');
            if (el) return { kind: 'tencent', el };
            el = Array.from(document.querySelectorAll('iframe')).find((f) => (f.src || '').indexOf('captcha') !== -1) || null;
            if (el) return { kind: 'image_text', el };
            const bodyText = document.body ? (document.body.innerText || '') : '';
            if (/verify you are human|protected by|checking your browser/i.test(bodyText)) {
              return { kind: 'image_text', el: document.body };
            }
            return null;
          };

          const hit = match();
          if (!hit || !hit.el) return null;
          const box = hit.el.getBoundingClientRect();
          return {
            kind: hit.kind,
            ref: refFor(hit.el),
            rect: { x: box.left, y: box.top, width: box.width, height: box.height }
          };
        })()
        """

    /// Decodes `challengeDetectionScript` output; `null`, a missing kind, or a zero-area rect
    /// all mean no challenge on the page.
    public static func decodeChallenge(from raw: Any?) -> ChallengeDescriptor? {
        guard let dict = raw as? [String: Any], let kind = dict["kind"] as? String, !kind.isEmpty else {
            return nil
        }
        let ref = (dict["ref"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let rect = decodeRect(dict["rect"]).flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
        return ChallengeDescriptor(kind: kind, ref: ref, rect: rect)
    }

    /// Fallback scanner over an already-captured accessibility tree, used when a bridge has no
    /// dedicated challenge probe. Matched in vendor order, first hit wins.
    public static func detectChallenge(inTree tree: String) -> ChallengeDescriptor? {
        let lowered = tree.lowercased()
        let pairs: [([String], String)] = [
            (["g-recaptcha-response", "g-recaptcha", "recaptcha-anchor", "grecaptcha"], "recaptcha"),
            (["cf-chl", "challenge-running", "challenges.cloudflare.com"], "turnstile"),
            (["h-captcha", "hcaptcha"], "hcaptcha"),
            (["t-captcha", "tcaptcha"], "tencent"),
        ]
        for (tokens, kind) in pairs where tokens.contains(where: { lowered.contains($0) }) {
            return ChallengeDescriptor(kind: kind, ref: nil, rect: nil)
        }
        if lowered.contains("verify you are human") || lowered.contains("checking your browser")
            || lowered.contains("protected by")
        {
            return ChallengeDescriptor(kind: "image_text", ref: nil, rect: nil)
        }
        return nil
    }

    /// Generates an isolated-world script to validate and optionally execute an action on `ref`.
    /// When `prepareOnly == true`, validates ref/fingerprint/origin, scrolls into view, and returns
    /// live rect coordinates for native CDP event dispatch.
    public static func actOnRefScript(
        ref: String,
        action: PageActionKind,
        expectedOrigin: String? = nil,
        prepareOnly: Bool = false
    ) -> String {
        let actionDict: [String: Any]
        switch action {
        case .click:
            actionDict = ["kind": "click"]
        case .type(let text, let clearFirst):
            actionDict = ["kind": "type", "text": text, "clearFirst": clearFirst]
        case .select(let value):
            actionDict = ["kind": "select", "value": value]
        case .scroll(let deltaX, let deltaY):
            actionDict = ["kind": "scroll", "deltaX": deltaX, "deltaY": deltaY]
        case .focus:
            actionDict = ["kind": "focus"]
        case .hover:
            actionDict = ["kind": "hover"]
        case .upload(let fileName, let content, let mimeType):
            actionDict = ["kind": "upload", "fileName": fileName, "content": content, "mimeType": mimeType]
        case .press(let keys):
            actionDict = ["kind": "press", "keys": keys]
        }
        let actionJSON = encodeJSONDictionary(actionDict)
        let refJSON = encodeJSONString(ref)
        let originJSON = encodeJSONString(expectedOrigin)
        let prepareFlag = prepareOnly ? "true" : "false"

        return """
            (() => {
              const REF = \(refJSON);
              const ACTION = \(actionJSON);
              const EXPECTED_ORIGIN = \(originJSON);
              const PREPARE_ONLY = \(prepareFlag);
              const REDACTED = "[REDACTED]";
              const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();

            \(sensitiveElementJSHelper)

            \(resolveProbeEntryJSHelper)

              const map = globalThis.__ohmProbeMap;
              const entry = resolveProbeEntry(map, REF);
              if (!entry) {
                return { succeeded: false, error: 'Ref not found or expired: ' + REF };
              }
            \(roleAndFingerprintJSHelper)

              const chainValid = !Array.isArray(entry.frameChain) || entry.frameChain.every((f) => f && f.isConnected);
              if (chainValid && entry.el && !entry.el.isConnected) {
                const twin = reacquireDetached(entry);
                if (twin) entry.el = twin;
              }
              const el = entry.el;
              if (!el || !el.isConnected || !chainValid) {
                return { succeeded: false, error: 'Element is disconnected from DOM' };
              }

              const topOrigin = originForDocument(document, 'null');
              const elOrigin = originForDocument(el.ownerDocument, topOrigin);

              if (EXPECTED_ORIGIN !== null && topOrigin !== EXPECTED_ORIGIN) {
                return { succeeded: false, error: 'Origin mismatch: expected ' + EXPECTED_ORIGIN + ', got ' + topOrigin };
              }
              if (entry.origin && entry.origin !== elOrigin) {
                return { succeeded: false, error: 'Ref origin changed since snapshot' };
              }

              const tag = el.tagName.toLowerCase();
              const role = roleOf(el);
              const fp = fingerprintFor(el, role);
              if (entry.fingerprint && entry.fingerprint !== fp && !REF.includes('-p')) {
                return { succeeded: false, error: 'Element fingerprint mutated since snapshot' };
              }

              if (Array.isArray(entry.frameChain)) {
                for (const f of entry.frameChain) {
                  if (f && typeof f.scrollIntoView === 'function') {
                    f.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
                  }
                }
              }
              if (typeof el.scrollIntoView === 'function') {
                el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
              }

              const r = el.getBoundingClientRect();
              const off = viewportOffsetForFrameChain(entry.frameChain);
              const rectObj = { x: r.x + off.x, y: r.y + off.y, width: r.width, height: r.height };
              const elWin = el.ownerDocument?.defaultView || window;

              // One gate ahead of both paths: Compatibility mode's prepare pass hands these coordinates to
              // trusted CDP input, so it must refuse exactly what Fast mode's execute pass refuses.
              // `:disabled` covers the attribute and fieldset[disabled] inheritance (minus the first-legend
              // exemption). aria-disabled blocks activation but, per ARIA, not focus or keys.
              const GATE = { click: 'aria', select: 'aria', upload: 'aria', type: 'write', focus: 'native', press: 'native' }[ACTION.kind];
              if (GATE) {
                const target = ACTION.kind === 'upload' ? (fileInputFor(el) || el) : el;
                const reason = target.matches(':disabled') ? (target.disabled ? 'disabled' : 'inside a disabled fieldset')
                  : (GATE !== 'native' && el.closest('[aria-disabled="true"]')) ? 'aria-disabled' : null;
                const label = isSensitiveElement(el)
                  ? (role + ' "' + REDACTED + '"')
                  : (role + ' "' + clean(el.getAttribute('aria-label') || el.innerText || el.getAttribute('name') || el.id).slice(0, 60).replace(/"/g, '\\\\"') + '"');
                if (reason) return { succeeded: false, error: 'Element is disabled: ' + label + ' (' + reason + ')', rect: rectObj };
                if (GATE === 'write' && el.readOnly === true) return { succeeded: false, error: 'Element is read-only: ' + label, rect: rectObj };
                // el.click() still fires on unrendered nodes, e.g. a stale batched ref to the OK button of a dialog
                // the previous click already closed (APG datepicker), which silently re-applies the dialog's state.
                // Opacity is ignored: custom-styled controls are often transparent inputs.
                if (ACTION.kind === 'click' && typeof el.checkVisibility === 'function' && !el.checkVisibility({ visibilityProperty: true })) {
                  return { succeeded: false, error: 'Element is no longer shown (hidden or closed), so it cannot be clicked: ' + label + '; take a fresh snapshot', rect: rectObj };
                }
              }

              const applySelectValue = (selectEl, rawWanted, win) => {
                const wanted = rawWanted == null ? '' : String(rawWanted);
                const lower = wanted.trim().toLowerCase();
                const opts = Array.from(selectEl.options || []);
                const pick = (w, l) => opts.find((o) => o.value === w)
                  || opts.find((o) => String(o.value || '').toLowerCase() === l)
                  || opts.find((o) => clean(o.textContent).toLowerCase() === l)
                  || (l ? opts.find((o) => clean(o.textContent).toLowerCase().includes(l)) : null);
                const matched = pick(wanted, lower);
                if (selectEl.multiple) {
                  // Additive, so repeated calls or one comma-separated list build up a multi-selection.
                  const parts = matched ? [matched] : wanted.split(',').map((w) => pick(w.trim(), w.trim().toLowerCase()));
                  parts.forEach((o) => { if (o) o.selected = true; });
                } else if (matched) {
                  selectEl.value = matched.value;
                  matched.selected = true;
                } else {
                  selectEl.value = wanted;
                }
                selectEl.dispatchEvent(new win.Event('input', { bubbles: true }));
                selectEl.dispatchEvent(new win.Event('change', { bubbles: true }));
              };

              const applyFileUpload = (target, actionObj, win) => {
                const fileEl = fileInputFor(target);
                if (!fileEl) {
                  return { succeeded: false, error: 'Element is not an <input type="file"> or a label/button for one', rect: rectObj };
                }
                const dt = new win.DataTransfer();
                // Binary files arrive as a base64 `data:` URL; text arrives as is.
                const raw = actionObj.content ?? 'Sample document';
                const encoded = /^data:[^,]*;base64,/.exec(raw);
                const body = encoded
                  ? win.Uint8Array.from(win.atob(raw.slice(encoded[0].length)), (c) => c.charCodeAt(0))
                  : raw;
                const file = new win.File(
                  [body],
                  actionObj.fileName || 'document.txt',
                  { type: actionObj.mimeType || 'text/plain' }
                );
                dt.items.add(file);
                fileEl.files = dt.files;
                fileEl.dispatchEvent(new win.Event('input', { bubbles: true }));
                fileEl.dispatchEvent(new win.Event('change', { bubbles: true }));
                return { succeeded: true, rect: rectObj, navigatedURL: location.href };
              };

              // Scrolls the nearest container that can move along the requested axis (chat logs, document panes,
              // modal bodies), else the window; when the window cannot scroll either (100vh app shells such as
              // Gmail, Notion, Slack), the largest on-screen scroller is the real page.
              const applyScrollAction = (target, dx, dy, win) => {
                const doc = win.document;
                const canScroll = (n) => {
                  const st = win.getComputedStyle(n);
                  const room = (ov, size, client) => /^(auto|scroll|overlay)$/.test(ov) && size > client + 4;
                  return (dy !== 0 && room(st.overflowY, n.scrollHeight, n.clientHeight)) ||
                    (dx !== 0 && room(st.overflowX, n.scrollWidth, n.clientWidth));
                };
                let t = null;
                for (let cur = target; cur && cur !== doc.body && cur !== doc.documentElement && !t; cur = cur.parentElement) {
                  if (canScroll(cur)) t = cur;
                }
                if (!t && target.scrollHeight > target.clientHeight + 4) t = target;
                const page = doc.scrollingElement || doc.documentElement;
                const pageMoves = (d, axis, size, view) => d !== 0 && size > view + 4 &&
                  ![doc.documentElement, doc.body].some((n) => n && /hidden|clip/.test(win.getComputedStyle(n)['overflow' + axis]));
                if (!t && !pageMoves(dy, 'Y', page.scrollHeight, win.innerHeight) && !pageMoves(dx, 'X', page.scrollWidth, win.innerWidth)) {
                  let best = 0;
                  for (const n of doc.querySelectorAll('body *')) {
                    const r = n.getBoundingClientRect();
                    const area = Math.max(0, Math.min(r.right, win.innerWidth) - Math.max(r.left, 0)) *
                      Math.max(0, Math.min(r.bottom, win.innerHeight) - Math.max(r.top, 0));
                    if (area > best && canScroll(n)) { best = area; t = n; }
                  }
                }
                if (t) {
                  if (dy >= 99999) t.scrollTop = t.scrollHeight;
                  else if (dy <= -99999) t.scrollTop = 0;
                  else t.scrollTop += dy;
                  if (dx) t.scrollLeft += dx;
                  t.dispatchEvent(new win.Event('scroll', { bubbles: false }));
                } else {
                  if (dy >= 99999) win.scrollTo(0, (win.document.documentElement || win.document.body).scrollHeight);
                  else if (dy <= -99999) win.scrollTo(0, 0);
                  else win.scrollBy(dx, dy);
                  win.dispatchEvent(new win.Event('scroll', { bubbles: false }));
                }
              };

              const applyHoverAction = (target, win) => {
                const b = target.getBoundingClientRect();
                const cx = b.left + b.width / 2;
                const cy = b.top + b.height / 2;
                const common = { bubbles: true, cancelable: true, clientX: cx, clientY: cy, view: win };
                const nonBubble = { bubbles: false, cancelable: false, clientX: cx, clientY: cy, view: win };
                if (typeof win.PointerEvent === 'function') {
                  target.dispatchEvent(new win.PointerEvent('pointerover', Object.assign({ pointerId: 1, isPrimary: true, pointerType: 'mouse' }, common)));
                  target.dispatchEvent(new win.PointerEvent('pointerenter', Object.assign({ pointerId: 1, isPrimary: true, pointerType: 'mouse' }, nonBubble)));
                  target.dispatchEvent(new win.PointerEvent('pointermove', Object.assign({ pointerId: 1, isPrimary: true, pointerType: 'mouse' }, common)));
                }
                target.dispatchEvent(new win.MouseEvent('mouseover', common));
                target.dispatchEvent(new win.MouseEvent('mouseenter', nonBubble));
                target.dispatchEvent(new win.MouseEvent('mousemove', common));
              };

              // The focused element itself, never the open shadow host that document.activeElement reports.
              const activeIn = (doc) => {
                let a = doc.activeElement;
                while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
                return a && a !== doc.body ? a : null;
              };

              // WebKit skips focus/blur (it still sends focusin/focusout) when the window lacks system focus,
              // as in agent-driven background tabs, so page focus handlers never run. Synthesize whatever is missing.
              const focusWithEvents = (target, win) => {
                if (!target || typeof target.focus !== 'function') return;
                const doc = target.ownerDocument || document;
                const prev = activeIn(doc);
                if (prev === target) return;
                const seen = new Set();
                const watch = [[target, 'focus'], [target, 'focusin']];
                if (prev) watch.push([prev, 'blur'], [prev, 'focusout']);
                const marks = watch.map(([node, type]) => {
                  const mark = () => seen.add(type);
                  node.addEventListener(type, mark, true);
                  return () => node.removeEventListener(type, mark, true);
                });
                try { target.focus({ preventScroll: true }); } catch (_) {}
                marks.forEach((unmark) => unmark());
                if (activeIn(doc) !== target) return;
                const send = (node, type, bubbles, related) => {
                  if (!seen.has(type)) node.dispatchEvent(new win.FocusEvent(type, { bubbles, relatedTarget: related }));
                };
                if (prev) {
                  send(prev, 'blur', false, target);
                  send(prev, 'focusout', true, target);
                }
                send(target, 'focus', false, prev);
                send(target, 'focusin', true, prev);
              };

              // Rich-text editors (Lexical, Slate, ProseMirror, Quill, Draft.js) own their DOM. Edit through the browser's
              // editing commands so their beforeinput handlers run first and their <p>/<span> nodes survive; touch the DOM
              // only when nothing handled the edit, and never after a handler called preventDefault().
              const editRichText = (host, win, text, clearFirst) => {
                const doc = host.ownerDocument;
                const sel = win.getSelection();
                const select = (all) => {
                  const range = doc.createRange();
                  range.selectNodeContents(host);
                  if (!all) range.collapse(false);
                  sel.removeAllRanges();
                  sel.addRange(range);
                  return range;
                };
                const step = (inputType, data) => {
                  const range = select(!data);
                  const before = host.textContent;
                  let fired = null;
                  const spy = (e) => { fired = e; };
                  win.addEventListener('beforeinput', spy, true);
                  try { doc.execCommand(data ? 'insertText' : 'delete', false, data); } catch (_) {}
                  win.removeEventListener('beforeinput', spy, true);
                  // Handled: a handler took over (Slate re-renders later) or the browser edited the DOM itself.
                  if (fired?.defaultPrevented || (data ? host.textContent !== before : !host.textContent)) return;
                  const InputEvt = win.InputEvent || win.Event;
                  if (!host.dispatchEvent(new InputEvt('beforeinput', { bubbles: true, cancelable: true, inputType, data }))) return;
                  if (data) {
                    const node = doc.createTextNode(data);
                    range.insertNode(node);
                    sel.collapse(node, data.length);
                  } else {
                    host.replaceChildren();
                  }
                  host.dispatchEvent(new InputEvt('input', { bubbles: true, inputType, data }));
                };
                focusWithEvents(host, win);
                select(false);
                if (clearFirst && host.textContent) step('deleteContentBackward', null);
                if (text) step('insertText', text);
              };

              // Mirrors a real primary click: pointer/mouse down (focus unless prevented), up, then click.
              // Widgets such as MUI Select or RNW Pressables open on mousedown/pointerdown, not click.
              const realisticClick = (target, win) => {
                const b = target.getBoundingClientRect();
                const base = { bubbles: true, cancelable: true, composed: true, view: win, button: 0,
                  clientX: b.left + b.width / 2, clientY: b.top + b.height / 2 };
                const pointer = (type, buttons) => {
                  if (typeof win.PointerEvent === 'function') {
                    target.dispatchEvent(new win.PointerEvent(type, Object.assign({ pointerId: 1, isPrimary: true, pointerType: 'mouse', buttons }, base)));
                  }
                };
                pointer('pointerover', 0);
                target.dispatchEvent(new win.MouseEvent('mouseover', base));
                pointer('pointerdown', 1);
                if (target.dispatchEvent(new win.MouseEvent('mousedown', Object.assign({ buttons: 1 }, base)))) {
                  focusWithEvents(target, win);
                }
                pointer('pointerup', 0);
                target.dispatchEvent(new win.MouseEvent('mouseup', base));
                target.click();
              };

              const KEY_ALIASES = { enter: 'Enter', return: 'Enter', tab: 'Tab', escape: 'Escape', esc: 'Escape',
                space: ' ', spacebar: ' ', backspace: 'Backspace', delete: 'Delete', del: 'Delete', home: 'Home', end: 'End',
                pageup: 'PageUp', pagedown: 'PageDown', arrowleft: 'ArrowLeft', left: 'ArrowLeft', arrowright: 'ArrowRight',
                right: 'ArrowRight', arrowup: 'ArrowUp', up: 'ArrowUp', arrowdown: 'ArrowDown', down: 'ArrowDown' };
              const KEY_CODES = { Enter: 13, Tab: 9, Escape: 27, ' ': 32, Backspace: 8, Delete: 46, Home: 36, End: 35,
                PageUp: 33, PageDown: 34, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40 };
              const DATE_FORMATS = { date: 'YYYY-MM-DD', time: 'HH:MM (24h)', 'datetime-local': 'YYYY-MM-DDTHH:MM', month: 'YYYY-MM' };
              // Converts US-style dates (12/15/2026) and 12-hour times (2:30 PM) to the ISO forms date/time inputs accept.
              const coerceDateLike = (kind, raw) => {
                const pad = (n) => String(n).padStart(2, '0');
                const d = /^(\\d{1,2})[\\/.-](\\d{1,2})[\\/.-](\\d{4})/.exec(raw.trim());
                const t = /(\\d{1,2}):(\\d{2})(?::\\d{2})?\\s*([ap])?\\.?m?\\.?$/i.exec(raw.trim());
                const date = d ? d[3] + '-' + pad(d[1]) + '-' + pad(d[2]) : '';
                const time = t ? pad((+t[1] % (t[3] ? 12 : 24)) + (/p/i.test(t[3] || '') ? 12 : 0)) + ':' + t[2] : '';
                return { date, time, 'datetime-local': date && time ? date + 'T' + time : '', month: date.slice(0, 7) }[kind] || '';
              };
              const isTextField = (node) => {
                const t = (node.tagName || '').toLowerCase();
                if (t === 'textarea') return true;
                if (t !== 'input') return false;
                return !['button', 'submit', 'reset', 'checkbox', 'radio', 'file', 'image', 'range', 'color', 'hidden']
                  .includes((node.getAttribute('type') || node.type || 'text').toLowerCase());
              };
              const nextFocusable = (from, backwards) => {
                const doc = from.ownerDocument || document;
                const all = Array.from(doc.querySelectorAll('a[href], button, input, select, textarea, [tabindex], [contenteditable="true"]'))
                  .filter((n) => !n.disabled && n.getAttribute('tabindex') !== '-1' && n.getClientRects().length > 0);
                const i = all.indexOf(from);
                return all[(i + (backwards ? -1 : 1) + all.length) % all.length] || null;
              };
              // Dispatches keydown/keypress/keyup on the focused element and applies the browser default
              // (implicit form submit, button activation, caret editing, Tab focus) unless the page prevents
              // it or the engine already applied it (WebKit honors untrusted keypress on form controls).
              const pressKeys = (target, spec, win) => {
                const doc = target.ownerDocument || document;
                if (activeIn(doc) !== target) {
                  focusWithEvents(target, win);
                  if (isTextField(target) && typeof target.setSelectionRange === 'function') {
                    try { target.setSelectionRange(target.value.length, target.value.length); } catch (_) {}
                  }
                }
                for (const token of String(spec || '').trim().split(/\\s+/).filter(Boolean)) {
                  const parts = token.length > 1 ? token.split('+') : [token];
                  const rawKey = parts.pop() || '+';
                  const mods = parts.map((m) => m.toLowerCase());
                  const key = KEY_ALIASES[rawKey.toLowerCase()] || rawKey;
                  const printable = key.length === 1;
                  const keyCode = KEY_CODES[key] || (printable ? key.toUpperCase().charCodeAt(0) : 0);
                  const code = printable
                    ? (/[a-z]/i.test(key) ? 'Key' + key.toUpperCase() : (/[0-9]/.test(key) ? 'Digit' + key : (key === ' ' ? 'Space' : '')))
                    : key;
                  const init = { key, code, keyCode, which: keyCode, bubbles: true, cancelable: true, composed: true, view: win,
                    ctrlKey: mods.includes('ctrl') || mods.includes('control'), shiftKey: mods.includes('shift'),
                    altKey: mods.includes('alt') || mods.includes('option'),
                    metaKey: mods.includes('meta') || mods.includes('cmd') || mods.includes('command') };
                  const node = activeIn(doc) || target;
                  const valueBefore = isTextField(node) ? node.value : null;
                  let submitted = false;
                  const onSubmit = () => { submitted = true; };
                  if (node.form) node.form.addEventListener('submit', onSubmit, true);
                  let proceed = node.dispatchEvent(new win.KeyboardEvent('keydown', init));
                  if (proceed && (printable || key === 'Enter') && !init.ctrlKey && !init.metaKey) {
                    const charCode = key === 'Enter' ? 13 : key.charCodeAt(0);
                    proceed = node.dispatchEvent(new win.KeyboardEvent('keypress', Object.assign({}, init, { charCode, keyCode: charCode, which: charCode })));
                  }
                  if (node.form) node.form.removeEventListener('submit', onSubmit, true);
                  const engineApplied = submitted || (valueBefore !== null && node.value !== valueBefore);
                  if (proceed && !engineApplied) {
                    const ntag = (node.tagName || '').toLowerCase();
                    if (key === 'Tab') {
                      const next = nextFocusable(node, init.shiftKey);
                      if (next) focusWithEvents(next, win);
                    } else if (key === 'Enter' && ntag === 'input' && isTextField(node) && node.form) {
                      if (typeof node.form.requestSubmit === 'function') node.form.requestSubmit();
                      else node.form.submit();
                    } else if ((key === 'Enter' && (ntag === 'button' || ntag === 'a' || (node.getAttribute('role') || '') === 'button')) ||
                               (key === ' ' && (ntag === 'button' || (ntag === 'input' && !isTextField(node))))) {
                      node.click();
                    } else if (isTextField(node) && (printable || key === 'Backspace') && !init.ctrlKey && !init.metaKey) {
                      const start = node.selectionStart ?? node.value.length;
                      const end = node.selectionEnd ?? start;
                      if (printable) node.setRangeText(key, start, end, 'end');
                      else if (start !== end) node.setRangeText('', start, end, 'end');
                      else if (start > 0) node.setRangeText('', start - 1, start, 'end');
                      node.dispatchEvent(new (win.InputEvent || win.Event)('input', { bubbles: true, data: printable ? key : null,
                        inputType: printable ? 'insertText' : 'deleteContentBackward' }));
                    }
                  }
                  node.dispatchEvent(new win.KeyboardEvent('keyup', init));
                }
              };

              // ARIA sliders/spinbuttons only move by keys: step toward the number one arrow press at a time
              // (Up/Right raise, Down/Left lower; whichever the widget handles) until aria-valuenow lands on it.
              const stepAriaRange = (target, raw, win) => {
                const now = () => parseFloat(target.getAttribute('aria-valuenow'));
                const lo = parseFloat(target.getAttribute('aria-valuemin')), hi = parseFloat(target.getAttribute('aria-valuemax'));
                const want = parseFloat(raw);
                const span = Number.isFinite(lo) && Number.isFinite(hi) ? ' (' + lo + '-' + hi + ')' : '';
                if (!Number.isFinite(want)) return 'needs a number' + span + ', got "' + raw + '"';
                if (want < lo || want > hi) return 'value ' + want + ' is outside' + span;
                let keys = null;
                for (let i = 0; i < 2000 && now() !== want; i++) {
                  const before = now(), up = want > before;
                  for (const k of keys ? [keys[up ? 0 : 1]] : (up ? ['ArrowUp', 'ArrowRight'] : ['ArrowDown', 'ArrowLeft'])) {
                    pressKeys(target, k, win);
                    if (now() !== before) {
                      if (!keys) keys = k === 'ArrowUp' || k === 'ArrowDown' ? ['ArrowUp', 'ArrowDown'] : ['ArrowRight', 'ArrowLeft'];
                      break;
                    }
                  }
                  if (now() === before) return 'did not respond to arrow keys at ' + before + '; try press';
                  if ((now() > want) === up && now() !== want) return 'steps past ' + want + '; it is now ' + now();
                }
                return null;
              };

              if (PREPARE_ONLY && ACTION.kind === 'press') {
                pressKeys(el, ACTION.keys, elWin);
                return { succeeded: true, rect: rectObj, navigatedURL: location.href };
              }

              if (PREPARE_ONLY) {
                if (ACTION.kind === 'type') {
                  if (el.isContentEditable) {
                    // Leaves the caret inside the cleared editor for the native keystrokes that follow.
                    editRichText(el, elWin, '', ACTION.clearFirst);
                  } else {
                    focusWithEvents(el, elWin);
                    if (ACTION.clearFirst && isTextField(el)) {
                      // Clearing a range or color input would reset it and fire a spurious input event.
                      el.value = '';
                      el.dispatchEvent(new elWin.Event('input', { bubbles: true }));
                    }
                  }
                } else if (ACTION.kind === 'focus') {
                  focusWithEvents(el, elWin);
                } else if (ACTION.kind === 'select') {
                  if (tag === 'select') {
                    applySelectValue(el, ACTION.value, elWin);
                  } else {
                    return { succeeded: false, error: 'Element is not a <select>', rect: rectObj };
                  }
                } else if (ACTION.kind === 'upload') {
                  return applyFileUpload(el, ACTION, elWin);
                } else if (ACTION.kind === 'scroll') {
                  applyScrollAction(el, ACTION.deltaX || 0, ACTION.deltaY || 0, elWin);
                }
                return { succeeded: true, rect: rectObj, navigatedURL: location.href };
              }

              switch (ACTION.kind) {
                case 'click':
                  realisticClick(el, elWin);
                  break;
                case 'type': {
                  focusWithEvents(el, elWin);
                  const text = ACTION.text || '';
                  if (tag === 'input' || tag === 'textarea') {
                    const proto = tag === 'input' ? elWin.HTMLInputElement.prototype : elWin.HTMLTextAreaElement.prototype;
                    const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
                    const kind = tag === 'input' ? (el.type || '').toLowerCase() : '';
                    const set = (v) => { if (setter) setter.call(el, v); else el.value = v; };
                    if (kind === 'range') {
                      // The native setter clamps to min/max and snaps to step; text would silently reset it to the midpoint.
                      const n = parseFloat(text);
                      if (!Number.isFinite(n)) return { succeeded: false, error: 'input type=range needs a number' + (el.min || el.max ? ' (' + (el.min || '0') + '-' + (el.max || '100') + ')' : '') + ', got "' + text + '"', rect: rectObj };
                      set(String(n));
                      el.dispatchEvent(new elWin.Event('input', { bubbles: true }));
                      el.dispatchEvent(new elWin.Event('change', { bubbles: true }));
                      break;
                    }
                    const next = ACTION.clearFirst ? text : ((el.value || '') + text);
                    set(next);
                    // <input type=date|time> silently drops anything but its ISO wire format.
                    if (next && !el.value && DATE_FORMATS[kind]) {
                      set(coerceDateLike(kind, next));
                      if (!el.value) return { succeeded: false, error: 'input type=' + kind + ' rejected "' + next + '"; use ' + DATE_FORMATS[kind], rect: rectObj };
                    }
                    el.dispatchEvent(new elWin.Event('input', { bubbles: true }));
                    // Typing ends in a keyup, which is when datepickers and masks parse the text; without it
                    // bootstrap-datepicker wipes the value on its next hide. (No keydown: the value is already set.)
                    const lastKey = next ? next.slice(-1) : 'Backspace';
                    el.dispatchEvent(new elWin.KeyboardEvent('keyup', { key: lastKey, bubbles: true, cancelable: true, view: elWin,
                      keyCode: KEY_CODES[lastKey] || lastKey.toUpperCase().charCodeAt(0) }));
                    el.dispatchEvent(new elWin.Event('change', { bubbles: true }));
                  } else if (el.isContentEditable) {
                    // No synthetic blur: it would close Slack/Linear/Notion composers and mention menus mid-edit.
                    editRichText(el, elWin, text, ACTION.clearFirst);
                  } else if (['slider', 'spinbutton'].includes(role) && el.hasAttribute('aria-valuenow')) {
                    const err = stepAriaRange(el, text, elWin);
                    if (err) return { succeeded: false, error: role + ' ' + err, rect: rectObj };
                  } else {
                    return { succeeded: false, error: 'Element is not editable', rect: rectObj };
                  }
                  break;
                }
                case 'select':
                  if (tag !== 'select') return { succeeded: false, error: 'Element is not a <select>', rect: rectObj };
                  applySelectValue(el, ACTION.value, elWin);
                  break;
                case 'upload':
                  return applyFileUpload(el, ACTION, elWin);
                case 'scroll':
                  applyScrollAction(el, ACTION.deltaX || 0, ACTION.deltaY || 0, elWin);
                  break;
                case 'focus':
                  focusWithEvents(el, elWin);
                  break;
                case 'hover':
                  applyHoverAction(el, elWin);
                  break;
                case 'press':
                  pressKeys(el, ACTION.keys, elWin);
                  break;
                default:
                  return { succeeded: false, error: 'Unsupported action kind', rect: rectObj };
              }

              return { succeeded: true, rect: rectObj, navigatedURL: location.href };
            })()
            """
    }

    /// Generates an isolated-world script verifying that `ref` still matches its generation,
    /// fingerprint, bounding rect, document URL/origin, and optional focus state before CDP input delivery.
    public static func verifyRefScript(
        ref: String,
        expectedGeneration: Int? = nil,
        expectedOrigin: String? = nil,
        expectedURL: String? = nil,
        expectedRect: CGRect? = nil,
        requireFocused: Bool = false
    ) -> String {
        let refJSON = encodeJSONString(ref)
        let originJSON = encodeJSONString(expectedOrigin)
        let urlJSON = encodeJSONString(expectedURL)
        let genJSON = expectedGeneration.map(String.init) ?? "null"
        let rectJSON: String
        if let r = expectedRect {
            rectJSON = encodeJSONDictionary([
                "x": Double(r.origin.x),
                "y": Double(r.origin.y),
                "width": Double(r.size.width),
                "height": Double(r.size.height),
            ])
        } else {
            rectJSON = "null"
        }
        let requireFocusedFlag = requireFocused ? "true" : "false"

        return """
            (() => {
              const REF = \(refJSON);
              const EXPECTED_GEN = \(genJSON);
              const EXPECTED_ORIGIN = \(originJSON);
              const EXPECTED_URL = \(urlJSON);
              const EXPECTED_RECT = \(rectJSON);
              const REQUIRE_FOCUSED = \(requireFocusedFlag);
              const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();

              if (EXPECTED_GEN !== null) {
                const m = /^g(\\d+)-/.exec(REF);
                if (m && Number(m[1]) !== EXPECTED_GEN) {
                  return { succeeded: false, error: 'Ref generation mismatch for ' + REF };
                }
              }

            \(resolveProbeEntryJSHelper)

              const map = globalThis.__ohmProbeMap;
              const entry = resolveProbeEntry(map, REF);
              if (!entry) {
                return { succeeded: false, error: 'Ref not found or expired: ' + REF };
              }
            \(roleAndFingerprintJSHelper)

              const chainValid = !Array.isArray(entry.frameChain) || entry.frameChain.every((f) => f && f.isConnected);
              if (chainValid && entry.el && !entry.el.isConnected) {
                const twin = reacquireDetached(entry);
                if (twin) entry.el = twin;
              }
              const el = entry.el;
              if (!el || !el.isConnected || !chainValid) {
                return { succeeded: false, error: 'Element is disconnected from DOM' };
              }

              const topOrigin = originForDocument(document, 'null');
              const elOrigin = originForDocument(el.ownerDocument, topOrigin);

              if (EXPECTED_ORIGIN !== null && topOrigin !== EXPECTED_ORIGIN) {
                return { succeeded: false, error: 'Origin mismatch: expected ' + EXPECTED_ORIGIN + ', got ' + topOrigin };
              }
              if (entry.origin && entry.origin !== elOrigin) {
                return { succeeded: false, error: 'Ref origin changed since snapshot' };
              }
              if (EXPECTED_URL !== null && (location.href || '') !== EXPECTED_URL) {
                return { succeeded: false, error: 'Document URL changed before input delivery' };
              }

              const role = roleOf(el);
              const fp = fingerprintFor(el, role);
              if (entry.fingerprint && entry.fingerprint !== fp && !REF.includes('-p')) {
                return { succeeded: false, error: 'Element fingerprint mutated before input delivery' };
              }

              const r = el.getBoundingClientRect();
              const off = viewportOffsetForFrameChain(entry.frameChain);
              const rectObj = { x: r.x + off.x, y: r.y + off.y, width: r.width, height: r.height };
              if (r.width <= 0 || r.height <= 0) {
                return { succeeded: false, error: 'Target element has zero bounding rect', rect: rectObj };
              }
              if (EXPECTED_RECT !== null) {
                const dx = Math.abs(rectObj.x - EXPECTED_RECT.x);
                const dy = Math.abs(rectObj.y - EXPECTED_RECT.y);
                const dw = Math.abs(rectObj.width - EXPECTED_RECT.width);
                const dh = Math.abs(rectObj.height - EXPECTED_RECT.height);
                if (dx > 2 || dy > 2 || dw > 2 || dh > 2) {
                  return { succeeded: false, error: 'Target element moved before input delivery', rect: rectObj };
                }
              }

              if (REQUIRE_FOCUSED) {
                const elDoc = el.ownerDocument || document;
                const rootNode = typeof el.getRootNode === 'function' ? el.getRootNode() : elDoc;
                const active = (rootNode && 'activeElement' in rootNode) ? rootNode.activeElement : elDoc.activeElement;
                if (active !== el && elDoc.activeElement !== el) {
                  return { succeeded: false, error: 'Target element lost focus before typing', rect: rectObj };
                }
              }

              return { succeeded: true, rect: rectObj, navigatedURL: location.href };
            })()
            """
    }

    /// Generates an isolated-world script checking whether `selector` matches an element in the document.
    public static func waitForSelectorScript(_ selector: String) -> String {
        let selectorJSON = encodeJSONString(selector)
        return """
            (() => {
              try {
                const sel = \(selectorJSON);
                return typeof sel === 'string' && sel.length > 0 ? Boolean(document.querySelector(sel)) : false;
              } catch (_) {
                return false;
              }
            })()
            """
    }

    /// Generates an isolated-world script that finds the normalized quote in the DOM and highlights it.
    public static func highlightQuoteScript(quote: String, scroll: Bool = true) -> String {
        let quoteJSON = encodeJSONString(quote)
        let scrollFlag = scroll ? "true" : "false"

        return """
            (() => {
              const RAW_QUOTE = \(quoteJSON);
              const SHOULD_SCROLL = \(scrollFlag);
              const normalize = (s) => (s ?? '').replace(/\\s+/g, ' ').trim().toLowerCase();
              const target = normalize(RAW_QUOTE);
              if (!target) return false;

              if (globalThis.__ohmQuoteHighlight) {
                globalThis.__ohmQuoteHighlight.style.backgroundColor = '';
                globalThis.__ohmQuoteHighlight.style.outline = '';
                globalThis.__ohmQuoteHighlight = null;
              }

              const root = document.body || document.documentElement;
              if (!root) return false;

              const blocks = [...root.querySelectorAll('p, li, blockquote, h1, h2, h3, h4, td, pre, article, section, div')];
              let best = null;
              let bestLen = Infinity;
              for (const el of blocks) {
                const norm = normalize(el.textContent);
                if (norm.includes(target) && norm.length < bestLen) {
                  best = el;
                  bestLen = norm.length;
                }
              }
              if (!best) return false;

              globalThis.__ohmQuoteHighlight = best;
              best.style.backgroundColor = 'rgba(255, 230, 120, 0.38)';
              best.style.outline = '2px solid rgba(245, 158, 11, 0.65)';
              if (SHOULD_SCROLL && typeof best.scrollIntoView === 'function') {
                best.scrollIntoView({ block: 'center', behavior: 'smooth' });
              }
              return true;
            })()
            """
    }

    /// Computes a deterministic line-level diff between two snapshot trees.
    public static func computeLineDiff(previous: String?, current: String) -> String {
        guard let previous else { return "" }
        let oldLines = previous.isEmpty ? [] : previous.components(separatedBy: "\n")
        let newLines = current.isEmpty ? [] : current.components(separatedBy: "\n")
        let oldSet = Set(oldLines)
        let newSet = Set(newLines)
        var diffLines: [String] = []
        for line in oldLines where !newSet.contains(line) {
            diffLines.append("- \(line)")
        }
        for line in newLines where !oldSet.contains(line) {
            diffLines.append("+ \(line)")
        }
        return diffLines.joined(separator: "\n")
    }

    // MARK: - WebMCP Discovery & Invocation

    /// Page-context script discovering `navigator.modelContext` tools,
    /// `<script type="application/webmcp+json">` manifests, and declarative `<form toolname="...">` forms.
    public static let webMCPListScript: String = """
        (async () => {
          const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();
          const seen = new Map();
          const addTool = (tool, defaultSource) => {
            if (!tool || typeof tool !== 'object') return;
            const name = clean(tool.name);
            if (!name || seen.has(name)) return;
            const description = clean(tool.description || tool.tooldescription || '');
            let schemaStr = '{"type":"object","properties":{}}';
            if (typeof tool.inputSchemaJSON === 'string' && tool.inputSchemaJSON.trim()) {
              schemaStr = tool.inputSchemaJSON;
            } else if (typeof tool.inputSchema === 'string' && tool.inputSchema.trim()) {
              schemaStr = tool.inputSchema;
            } else if (tool.inputSchema && typeof tool.inputSchema === 'object') {
              try { schemaStr = JSON.stringify(tool.inputSchema); } catch (_) {}
            } else if (tool.parameters && typeof tool.parameters === 'object') {
              try { schemaStr = JSON.stringify(tool.parameters); } catch (_) {}
            }
            const readOnlyHint = Boolean(
              tool.readOnlyHint ?? tool.annotations?.readOnlyHint ?? false
            );
            seen.set(name, {
              name,
              description,
              inputSchemaJSON: schemaStr,
              source: String(tool.source || defaultSource),
              readOnlyHint
            });
          };

          // 1. navigator.modelContext
          try {
            const mc = navigator.modelContext;
            if (mc) {
              let rawTools = null;
              if (typeof mc.getTools === 'function') {
                rawTools = await mc.getTools();
              } else if (typeof mc.listTools === 'function') {
                rawTools = await mc.listTools();
              } else if (mc.__tools) {
                if (Array.isArray(mc.__tools)) rawTools = mc.__tools;
                else if (mc.__tools instanceof Map) rawTools = Array.from(mc.__tools.values());
                else if (typeof mc.__tools === 'object') rawTools = Object.values(mc.__tools);
              }
              if (rawTools instanceof Map) rawTools = Array.from(rawTools.values());
              else if (rawTools && !Array.isArray(rawTools) && Array.isArray(rawTools.tools)) rawTools = rawTools.tools;
              if (Array.isArray(rawTools)) {
                for (const t of rawTools) addTool(t, 'modelContext');
              }
            }
          } catch (_) {}

          // 2. <script type="application/webmcp+json">
          try {
            const manifests = document.querySelectorAll('script[type="application/webmcp+json"]');
            for (const scriptEl of manifests) {
              const text = (scriptEl.textContent || '').trim();
              if (!text) continue;
              try {
                const parsed = JSON.parse(text);
                if (Array.isArray(parsed)) {
                  for (const t of parsed) addTool(t, 'webmcp+json');
                } else if (parsed && Array.isArray(parsed.tools)) {
                  for (const t of parsed.tools) addTool(t, 'webmcp+json');
                } else if (parsed && typeof parsed === 'object') {
                  addTool(parsed, 'webmcp+json');
                }
              } catch (_) {}
            }
          } catch (_) {}

          // 3. Declarative <form toolname="..." tooldescription="...">
          try {
            const forms = document.querySelectorAll('form[toolname]');
            for (const form of forms) {
              const name = clean(form.getAttribute('toolname'));
              if (!name || seen.has(name)) continue;
              const description = clean(form.getAttribute('tooldescription') || '');
              const properties = {};
              const required = [];
              const controls = form.querySelectorAll('input, select, textarea');
              for (const ctrl of controls) {
                const fieldName = clean(ctrl.getAttribute('name'));
                if (!fieldName) continue;
                const tag = ctrl.tagName.toLowerCase();
                const type = tag === 'input' ? (ctrl.getAttribute('type') || ctrl.type || 'text').toLowerCase() : tag;
                if (['submit', 'button', 'reset', 'image'].includes(type)) continue;
                let jsonType = 'string';
                if (type === 'number' || type === 'range') jsonType = 'number';
                else if (type === 'checkbox') jsonType = 'boolean';
                const prop = { type: jsonType };
                if (tag === 'select') {
                  const opts = Array.from(ctrl.querySelectorAll('option'))
                    .map((o) => o.getAttribute('value') ?? o.textContent ?? '')
                    .filter((v) => v.length > 0);
                  if (opts.length > 0) prop.enum = opts;
                }
                const fieldDesc = clean(ctrl.getAttribute('aria-label') || ctrl.getAttribute('placeholder') || '');
                if (fieldDesc) prop.description = fieldDesc;
                properties[fieldName] = prop;
                if (ctrl.required || ctrl.hasAttribute('required')) {
                  if (!required.includes(fieldName)) required.push(fieldName);
                }
              }
              const schema = { type: 'object', properties };
              if (required.length > 0) schema.required = required;
              const method = (form.getAttribute('method') || '').toLowerCase();
              const readOnlyAttr = form.getAttribute('toolreadonly');
              const readOnlyHint = readOnlyAttr !== null ? readOnlyAttr !== 'false' : (method === 'get');
              seen.set(name, {
                name,
                description,
                inputSchemaJSON: JSON.stringify(schema),
                source: 'form',
                readOnlyHint
              });
            }
          } catch (_) {}

          return Array.from(seen.values());
        })()
        """

    /// Page-context script invoking a registered `navigator.modelContext` tool or filling and submitting
    /// a declarative `form[toolname="..."]`, redacting any `otpauth://` URIs or password values from output.
    public static func webMCPCallScript(name: String, argumentsJSON: String) -> String {
        let nameJSON = encodeJSONString(name)
        let argsJSON = encodeJSONString(argumentsJSON)
        return """
            (async () => {
              const TOOL_NAME = \(nameJSON);
              const RAW_ARGS_JSON = \(argsJSON);
              const REDACTED = "[REDACTED]";
              const SENSITIVE_KEY = /^(password|passcode|secret|otp|cvv|cvc|ssn|token|api_?key|current.?password|new.?password)$/i;
              const OTPAUTH_RE = /(?:apple-)?otpauth(?:-migration)?:\\/\\/[^\\s"'<>]+/gi;

              let args = {};
              if (typeof RAW_ARGS_JSON === 'string' && RAW_ARGS_JSON.trim().length > 0) {
                try {
                  const parsed = JSON.parse(RAW_ARGS_JSON);
                  if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
                    args = parsed;
                  }
                } catch (e) {
                  return { succeeded: false, outputJSON: 'null', error: 'Invalid argumentsJSON: ' + String(e) };
                }
              }

              const secretValues = new Set();
              try {
                const sensitiveEls = document.querySelectorAll(
                  'input[type="password"], input[autocomplete="current-password"], input[autocomplete="new-password"], input[autocomplete="one-time-code"]'
                );
                for (const el of sensitiveEls) {
                  if (typeof el.value === 'string' && el.value.length >= 3) {
                    secretValues.add(el.value);
                  }
                }
              } catch (_) {}
              for (const [k, v] of Object.entries(args)) {
                if (SENSITIVE_KEY.test(k) && typeof v === 'string' && v.length >= 3) {
                  secretValues.add(v);
                }
              }

              const redactString = (str) => {
                if (typeof str !== 'string') return str;
                let out = str.replace(OTPAUTH_RE, REDACTED);
                for (const sec of secretValues) {
                  if (sec && out.includes(sec)) {
                    out = out.split(sec).join(REDACTED);
                  }
                }
                return out;
              };

              const redactValue = (val, depth = 0) => {
                if (depth > 20 || val === null || val === undefined) return val;
                if (typeof val === 'string') return redactString(val);
                if (Array.isArray(val)) return val.map((item) => redactValue(item, depth + 1));
                if (typeof val === 'object') {
                  const out = {};
                  for (const [k, v] of Object.entries(val)) {
                    out[k] = SENSITIVE_KEY.test(k) ? REDACTED : redactValue(v, depth + 1);
                  }
                  return out;
                }
                return val;
              };

              const encodeOutput = (raw) => {
                if (raw === undefined) return 'null';
                try {
                  const json = JSON.stringify(redactValue(raw));
                  return redactString(json ?? 'null');
                } catch (_) {
                  return JSON.stringify(redactString(String(raw)));
                }
              };

              try {
                const mc = navigator.modelContext;
                if (mc) {
                  let tools = null;
                  let hasToolRegistry = false;
                  if (typeof mc.getTools === 'function') {
                    tools = await mc.getTools();
                    hasToolRegistry = true;
                  } else if (typeof mc.listTools === 'function') {
                    tools = await mc.listTools();
                    hasToolRegistry = true;
                  } else if (mc.__tools) {
                    hasToolRegistry = true;
                    if (Array.isArray(mc.__tools)) tools = mc.__tools;
                    else if (mc.__tools instanceof Map) tools = Array.from(mc.__tools.values());
                    else if (typeof mc.__tools === 'object') tools = Object.values(mc.__tools);
                  }
                  if (tools instanceof Map) tools = Array.from(tools.values());
                  else if (tools && !Array.isArray(tools) && Array.isArray(tools.tools)) tools = tools.tools;

                  const matched = Array.isArray(tools)
                    ? tools.find((t) => t && String(t.name || '').trim() === TOOL_NAME)
                    : null;

                  const hasMatchingForm = Array.from(document.querySelectorAll('form[toolname]'))
                    .some((f) => (f.getAttribute('toolname') || '').trim() === TOOL_NAME);

                  if (matched || (!hasToolRegistry && !hasMatchingForm)) {
                    if (matched && typeof matched.execute === 'function') {
                      const res = await matched.execute(args);
                      return { succeeded: true, outputJSON: encodeOutput(res), error: null };
                    }
                    if (matched && typeof matched.handler === 'function') {
                      const res = await matched.handler(args);
                      return { succeeded: true, outputJSON: encodeOutput(res), error: null };
                    }
                    if (typeof mc.executeTool === 'function') {
                      const res = await mc.executeTool(TOOL_NAME, args);
                      return { succeeded: true, outputJSON: encodeOutput(res), error: null };
                    }
                    if (typeof mc.callTool === 'function') {
                      const res = await mc.callTool(TOOL_NAME, args);
                      return { succeeded: true, outputJSON: encodeOutput(res), error: null };
                    }
                  }
                }
              } catch (err) {
                return { succeeded: false, outputJSON: 'null', error: redactString(err?.message || String(err)) };
              }

              try {
                const forms = Array.from(document.querySelectorAll('form[toolname]'));
                const form = forms.find((f) => (f.getAttribute('toolname') || '').trim() === TOOL_NAME);
                if (form) {
                  const filled = [];
                  for (const [key, val] of Object.entries(args)) {
                    const matching = Array.from(form.querySelectorAll('input, select, textarea'))
                      .filter((el) => el.getAttribute('name') === key);
                    for (const el of matching) {
                      const tag = el.tagName.toLowerCase();
                      const type = tag === 'input' ? (el.getAttribute('type') || el.type || 'text').toLowerCase() : tag;
                      if (type === 'password') {
                        secretValues.add(String(val ?? ''));
                      }
                      if (type === 'checkbox') {
                        el.checked = Boolean(val);
                      } else if (type === 'radio') {
                        if (el.value === String(val ?? '')) el.checked = true;
                      } else if (tag === 'select') {
                        el.value = String(val ?? '');
                      } else {
                        const proto = tag === 'textarea' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
                        const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
                        if (setter) setter.call(el, String(val ?? ''));
                        else el.value = String(val ?? '');
                      }
                      el.dispatchEvent(new Event('input', { bubbles: true }));
                      el.dispatchEvent(new Event('change', { bubbles: true }));
                      if (!filled.includes(key)) filled.push(key);
                    }
                  }
                  if (typeof form.requestSubmit === 'function') {
                    form.requestSubmit();
                  } else {
                    const evt = new Event('submit', { bubbles: true, cancelable: true });
                    if (form.dispatchEvent(evt)) {
                      form.submit();
                    }
                  }
                  return {
                    succeeded: true,
                    outputJSON: encodeOutput({ submitted: true, toolName: TOOL_NAME, filledFields: filled }),
                    error: null
                  };
                }
              } catch (err) {
                return { succeeded: false, outputJSON: 'null', error: redactString(err?.message || String(err)) };
              }

              return { succeeded: false, outputJSON: 'null', error: 'WebMCP tool not found: ' + TOOL_NAME };
            })()
            """
    }

    /// Decodes an array of `WebMCPToolDescriptor` values returned by `webMCPListScript`.
    public static func decodeWebMCPTools(from raw: Any?) -> [WebMCPToolDescriptor] {
        guard let items = raw as? [[String: Any]] else { return [] }
        return items.compactMap { dict in
            guard let name = dict["name"] as? String, !name.isEmpty else { return nil }
            let description = dict["description"] as? String ?? ""
            let schemaJSON = dict["inputSchemaJSON"] as? String ?? #"{"type":"object","properties":{}}"#
            let source = dict["source"] as? String ?? "unknown"
            let readOnlyHint = dict["readOnlyHint"] as? Bool ?? false
            return WebMCPToolDescriptor(
                name: name,
                description: description,
                inputSchemaJSON: schemaJSON,
                source: source,
                readOnlyHint: readOnlyHint
            )
        }
    }

    /// Decodes a `WebMCPCallResult` returned by `webMCPCallScript`.
    public static func decodeWebMCPCallResult(from raw: Any?) -> WebMCPCallResult {
        guard let dict = raw as? [String: Any] else {
            return WebMCPCallResult(succeeded: false, outputJSON: "null", error: "Invalid WebMCP response")
        }
        let succeeded = dict["succeeded"] as? Bool ?? false
        let outputJSON = dict["outputJSON"] as? String ?? "null"
        let error = dict["error"] as? String
        return WebMCPCallResult(succeeded: succeeded, outputJSON: outputJSON, error: error)
    }

    // MARK: - Decoders

    public static func decodeSnapshot(from raw: Any?, previousTree: String? = nil) -> PageSnapshot? {
        guard let dict = raw as? [String: Any],
            let generation = intValue(dict["generation"]),
            let url = dict["url"] as? String,
            let title = dict["title"] as? String,
            let origin = dict["origin"] as? String,
            let tree = dict["tree"] as? String
        else {
            return nil
        }
        let jsDiff = dict["diff"] as? String ?? ""
        let diff =
            (!jsDiff.isEmpty || previousTree == nil) ? jsDiff : computeLineDiff(previous: previousTree, current: tree)
        let rawRefs = dict["refs"] as? [[String: Any]] ?? []
        let refs = rawRefs.compactMap(decodeRef)
        let truncated = dict["truncated"] as? Bool ?? false
        return PageSnapshot(
            generation: generation,
            url: url,
            title: title,
            origin: origin,
            tree: tree,
            diff: diff,
            refs: refs,
            truncated: truncated
        )
    }

    public static func decodeElementPick(from raw: Any?) -> ElementPickResult? {
        guard let dict = raw as? [String: Any],
            let ref = decodeRef(dict["ref"]),
            let cssSelector = dict["cssSelector"] as? String
        else {
            return nil
        }
        let styles = dict["computedStyles"] as? [String: String] ?? [:]
        let textPreview = dict["textPreview"] as? String ?? ""
        let frameworkHint = dict["frameworkHint"] as? String
        let isSensitive = dict["isSensitive"] as? Bool ?? ref.isSensitive
        return ElementPickResult(
            ref: ref,
            computedStyles: styles,
            cssSelector: cssSelector,
            textPreview: textPreview,
            frameworkHint: frameworkHint,
            isSensitive: isSensitive
        )
    }

    public static func decodeActionResult(from raw: Any?) -> PageActionResult {
        guard let dict = raw as? [String: Any] else {
            return PageActionResult(succeeded: false, error: "Invalid probe response")
        }
        let succeeded = dict["succeeded"] as? Bool ?? false
        let error = dict["error"] as? String
        let rect = decodeRect(dict["rect"])
        let navigatedURL = dict["navigatedURL"] as? String
        return PageActionResult(succeeded: succeeded, error: error, rect: rect, navigatedURL: navigatedURL)
    }

    public static func decodeRef(_ raw: Any?) -> PageRef? {
        guard let dict = raw as? [String: Any],
            let rawID = dict["raw"] as? String,
            let generation = intValue(dict["generation"]),
            let frameID = intValue(dict["frameID"]),
            let elementIndex = intValue(dict["elementIndex"]),
            let role = dict["role"] as? String,
            let name = dict["name"] as? String,
            let tag = dict["tag"] as? String,
            let rect = decodeRect(dict["rect"]),
            let fingerprint = dict["fingerprint"] as? String,
            let origin = dict["origin"] as? String
        else {
            return nil
        }
        let isSensitive = dict["isSensitive"] as? Bool ?? false
        let isEditable = dict["isEditable"] as? Bool ?? false
        let isSubmitLike = dict["isSubmitLike"] as? Bool ?? false
        let href = dict["href"] as? String
        let value = dict["value"] as? String
        let actions = dict["actions"] as? [String] ?? []
        return PageRef(
            raw: rawID,
            generation: generation,
            frameID: frameID,
            elementIndex: elementIndex,
            role: role,
            name: name,
            tag: tag,
            rect: rect,
            fingerprint: fingerprint,
            origin: origin,
            isSensitive: isSensitive,
            isEditable: isEditable,
            isSubmitLike: isSubmitLike,
            href: href,
            value: value,
            actions: actions
        )
    }

    /// Token-efficient readable-page extraction script used by `browser_read`.
    /// Prioritizes `<main>`/`<article>`/`[role="main"]` over chrome boilerplate (`nav`/`footer`/`aside`/`.navbox`/`.reflist`),
    /// emits each text unit once (headings, paragraphs, `- ` list items, `|`-joined table rows, fenced `<pre>` code,
    /// `dt`/`dd`, and bare-text `<div>`s) without self-link, copy-button, or footnote noise, starts at the URL `#fragment`
    /// target when present, redacts sensitive inputs and `otpauth:` URIs, and enforces strict character and link budgets.
    public static func readableContentScript(maxChars: Int = 14_000, maxLinks: Int = 45) -> String {
        let charBudget = max(1_000, min(maxChars, 40_000))
        let linkBudget = max(5, min(maxLinks, 120))
        return #"""
            (() => {
              const MAX_CHARS = __OHM_MAX_CHARS__;
              const MAX_LINKS = __OHM_MAX_LINKS__;
              const clean = (s) => (s ?? '').replace(/\s+/g, ' ').trim();
              const SKIP_CONTAINER = 'script, style, noscript, template, [aria-hidden="true"], [hidden]';
              const BOILERPLATE = 'nav, footer, aside, [role="navigation"], [role="banner"], [role="contentinfo"], .navbox, .reflist, .mw-editsection, .vector-sidebar, .vector-toc, .sidebar, .sphinxsidebar, .cookie-banner';
              const UNIT = 'h1, h2, h3, h4, h5, h6, p, li, tr, pre, dt, dd, blockquote, figcaption, [role="status"], [role="alert"], [aria-live]';
              // In-content chrome: heading/paragraph self-links (¶ §), copy/edit buttons, and footnote markers.
              const NOISE = 'button, sup.reference, a.headerlink, a.pilcrow, a.anchor, .doc-anchor';
              const PHRASING = /^(A|ABBR|B|BR|CITE|CODE|DATA|DFN|EM|FONT|I|IMG|KBD|MARK|Q|S|SAMP|SMALL|SPAN|STRONG|SUB|SUP|SVG|TIME|U|VAR|WBR)$/;
            __OHM_VISIBILITY_HELPER__
              const isVisible = (el) => Boolean(el) && !el.closest(SKIP_CONTAINER) && isRenderedVisible(el);
              const containsSensitiveInput = (el) => Boolean(
                el.matches('input, textarea, select, [data-ohm-sensitive], [data-ohm-vault-filled]') ||
                el.closest('[data-ohm-sensitive], [data-ohm-vault-filled]') ||
                el.querySelector('input[type="password"], input[autocomplete*="cc-"], input[autocomplete*="one-time"], [data-ohm-vault-filled]')
              );
              const isOTPAuth = (raw) => {
                const lower = String(raw || '').trim().toLowerCase();
                return lower.startsWith('otpauth:') ||
                  lower.startsWith('apple-otpauth:') ||
                  lower.startsWith('otpauth-migration:') ||
                  lower.startsWith('apple-otpauth-migration:');
              };
              const OTPAUTH_RE = /(?:apple-)?otpauth(?:-migration)?:\/\/[^\s"'<>]+/gi;
              const redactText = (s) => String(s || '').replace(OTPAUTH_RE, '[REDACTED]');
              const DECORATIVE_ALT_RE = /^(?:(?:site|company|brand|user|profile|default|decorative|header|footer|app|page|channel|author|loading|spinner)\s+)*(?:icon|logo|avatar|loading|spinner|advertisement|ad|spacer|pixel|tracking|blank|empty|placeholder|divider|separator|bullet|thumbnail|image|img|photo|picture|arrow|close|menu|search)(?:\s*(?:image|icon|logo|\d+))?$/i;
              const FILENAME_ALT_RE = /\.(?:png|jpe?g|gif|svg|webp|bmp|ico|avif|tiff?)(?:[?#]\S*)?$/i;
              const containsToken = (haystack, needle) => {
                const h = clean(haystack).replace(/^(?:#{1,6}\s+|-\s+)/, '');
                if (!h || !needle) return false;
                if (h.toLowerCase() === needle.toLowerCase()) return true;
                const escaped = needle.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
                return new RegExp('(?:^|[^a-z0-9\\p{L}\\p{N}])' + escaped + '(?:$|[^a-z0-9\\p{L}\\p{N}])', 'iu').test(h);
              };
              const meaningfulMediaLabel = (el) => {
                if (!el || el.nodeType !== 1) return '';
                const tag = el.tagName.toLowerCase();
                if (tag !== 'img' && tag !== 'svg') return '';
                const role = (el.getAttribute('role') || '').trim().toLowerCase();
                if (role === 'presentation' || role === 'none') return '';
                if (el.closest(NOISE) || el.closest('[data-ohm-sensitive]')) return '';
                if (tag === 'img') {
                  const anchor = el.closest('a[href]');
                  if (anchor && (isOTPAuth(anchor.getAttribute('href')) || isOTPAuth(anchor.href))) return '';
                }
                const r = el.getBoundingClientRect();
                if (r.width < 12 || r.height < 12) return '';
                const raw = tag === 'img'
                  ? el.getAttribute('alt')
                  : (el.getAttribute('aria-label') || el.querySelector(':scope > title')?.textContent);
                const txt = clean(redactText(raw));
                if (txt.length < 2 || !/[\p{L}\p{N}]/u.test(txt)) return '';
                if (DECORATIVE_ALT_RE.test(txt) || FILENAME_ALT_RE.test(txt)) return '';
                return txt;
              };
              const handledMedia = new WeakSet();
              // Bare-text divs (arXiv dateline, comment bodies) are units too, except inside table rows, which read per cell.
              const isTextDiv = (el) => el.tagName === 'DIV' && !el.closest('tr') && (
                Array.from(el.childNodes).some(n => n.nodeType === 3 && /\S/.test(n.data)) ||
                (/\S/.test(el.textContent) && Array.from(el.children).every(c => PHRASING.test(c.tagName)))
              );
              const isUnit = (el) => el.matches(UNIT) || isTextDiv(el);
              // An <aside> inside the main content is a fact sidebar (npm's Version/License/Weekly Downloads) or a
              // callout unless most of its text is links (an "In this article" TOC).
              let mainRoot = null;
              const asideVerdicts = new Map();
              const isContentAside = (el) => {
                if (el.tagName !== 'ASIDE' || !mainRoot?.contains(el)) return false;
                if (!asideVerdicts.has(el)) {
                  const len = clean(el.innerText).length;
                  const linkLen = Array.from(el.querySelectorAll('a')).reduce((n, a) => n + clean(a.innerText).length, 0);
                  asideVerdicts.set(el, len > 0 && linkLen / len < 0.6);
                }
                return asideVerdicts.get(el);
              };
              const inChrome = (el) => {
                for (let b = el.closest(BOILERPLATE); b; b = b.parentElement?.closest(BOILERPLATE)) if (!isContentAside(b)) return true;
                return false;
              };
              const isDuplicateMediaLabel = (el, label) => {
                for (let i = Math.max(0, blocks.length - 2); i < blocks.length; i++) {
                  if (containsToken(blocks[i], label)) return true;
                }
                const scope = el.closest('a, figure, h1, h2, h3, h4, h5, h6, p, li, td, th, dt, dd') || el.parentElement;
                if (scope && !scope.matches('body, html, main, article, [role="main"]') && scope.querySelectorAll('*').length <= 12) {
                  if (containsToken(scope.innerText || scope.textContent, label)) return true;
                }
                return false;
              };
              // Own text only: nested units are emitted on their own, so parents never repeat them.
              const textOf = (el) => {
                if (!el.querySelector(NOISE) && !el.querySelector('img[alt], svg') && !Array.from(el.querySelectorAll(UNIT + ', div')).some(isUnit)) {
                  return el.innerText || el.textContent || '';
                }
                let out = '';
                const walker = document.createTreeWalker(el, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, { acceptNode: (n) => {
                  if (n.nodeType === 3) return NodeFilter.FILTER_ACCEPT;
                  const tag = n.tagName;
                  if (n.matches(NOISE) || n.matches(SKIP_CONTAINER) || isUnit(n)) return NodeFilter.FILTER_REJECT;
                  const st = styleOf(n, window);
                  if (st.display === 'none' || st.visibility === 'hidden') return NodeFilter.FILTER_REJECT;
                  if (tag === 'IMG' || tag === 'SVG') {
                    if (isVisible(n)) {
                      const label = meaningfulMediaLabel(n);
                      if (label) {
                        handledMedia.add(n);
                        if (!isDuplicateMediaLabel(n, label) && !containsToken(out, label)) {
                          out += (out && !/\s$/.test(out) ? ' ' : '') + label + ' ';
                        }
                      }
                    }
                    return NodeFilter.FILTER_REJECT;
                  }
                  out += ' ';
                  if (st.display === 'inline' && tag !== 'BR') out = out.slice(0, -1);
                  return NodeFilter.FILTER_ACCEPT;
                } });
                while (walker.nextNode()) if (walker.currentNode.nodeType === 3) out += walker.currentNode.data;
                return out;
              };

              // Line-number gutters (Pygments/Sphinx, Prism, highlight.js, Rouge, GitHub) would prefix code with `1 2 3`.
              const GUTTER = '.linenos, .linenodiv, .line-numbers-rows, .hljs-ln-numbers, .gutter, .rouge-gutter, .lineno, td.blob-num, [data-line-number]:empty';
              const codeText = (pre) => {
                if (!pre.querySelector(GUTTER)) return pre.innerText || pre.textContent || '';
                let out = '';
                const walk = (node) => {
                  for (const n of node.childNodes) {
                    if (n.nodeType === 3 && !/^(TABLE|THEAD|TBODY|TFOOT|TR)$/.test(node.tagName)) out += n.data;
                    if (n.nodeType !== 1 || n.matches(GUTTER)) continue;
                    const display = styleOf(n, window).display;
                    if (display === 'none') continue;
                    if (n.tagName === 'BR') out += '\n';
                    walk(n);
                    if (/^(block|flex|list-item|table-row)$/.test(display) && !out.endsWith('\n')) out += '\n';
                  }
                };
                walk(pre);
                return out;
              };

              // Fast-path for XML sitemaps, RSS/Atom feeds, JSON, and plain-text documents where document.body may be absent or XSLT-wrapped.
              const docType = String(document.contentType || '').toLowerCase();
              if (docType.includes('xml') || docType.includes('json') || docType.includes('text/plain') || !document.body) {
                const rootEl = document.documentElement;
                const rawLinks = [];
                if (rootEl && docType.includes('xml')) {
                  const locs = Array.from(rootEl.getElementsByTagName('loc')).slice(0, MAX_LINKS);
                  for (const loc of locs) {
                    const u = clean(loc.textContent);
                    if (u) rawLinks.push({ text: u.split('/').filter(Boolean).pop() || u, url: u });
                  }
                }
                const rawText = redactText((rootEl?.textContent || '').trim());
                const capped = rawText.length > MAX_CHARS ? rawText.slice(0, MAX_CHARS - 1) + '…' : rawText;
                const xmlBlocks = rawLinks.length > 0
                  ? ['XML sitemap (' + rawLinks.length + ' entries):', ...rawLinks.map(l => l.url)]
                  : (capped ? [capped] : []);
                return { title: clean(document.title) || location.pathname, blocks: xmlBlocks, links: rawLinks };
              }

              // `page#section-15.5.19` reads from that section instead of the top of a long document.
              let start = null;
              try {
                const id = decodeURIComponent(location.hash.slice(1));
                const target = id ? (document.getElementById(id) || document.getElementsByName(id)[0]) : null;
                start = target ? (target.closest(UNIT) || target) : null;
              } catch (_) {}
              // Open shadow roots (MDN's <mdn-code-example>) and visible same-origin iframes are read in place, nested
              // either way; their hosts stand in for order and chrome checks.
              const hostOf = (el) => {
                for (let r = el.getRootNode(); r.host || (r !== document && r.defaultView?.frameElement); r = el.getRootNode()) el = r.host || r.defaultView.frameElement;
                return el;
              };
              const frameBody = (el) => { try { return el.tagName === 'IFRAME' && isVisible(el) && el.contentDocument?.body; } catch (_) { return null; } };
              const elementsIn = (root) => Array.from(root.querySelectorAll('*')).flatMap(el => {
                const inner = el.shadowRoot || frameBody(el);
                return inner ? [el, ...elementsIn(inner)] : [el];
              });
              const fromStart = (el) => !start || el === start || Boolean(start.compareDocumentPosition(hostOf(el)) & Node.DOCUMENT_POSITION_FOLLOWING);

              const blocks = [];
              const seenText = new Set();
              let totalChars = 0;
              const pushText = (raw, maxLen, keepLines = false) => {
                if (totalChars >= MAX_CHARS || blocks.length >= 300) return;
                const redacted = redactText(raw);
                let txt = keepLines ? redacted.trim() : clean(redacted);
                if (!txt || seenText.has(txt)) return;
                if (txt.length > maxLen) txt = txt.slice(0, maxLen).trim() + '…';
                const remaining = MAX_CHARS - totalChars;
                if (remaining <= 24) return;
                if (txt.length > remaining) txt = txt.slice(0, remaining).trim() + '…';
                seenText.add(txt);
                blocks.push(txt);
                totalChars += txt.length + 1;
              };

              const collectFrom = (root, skipBoilerplate) => {
                if (!root) return;
                for (const el of elementsIn(root)) {
                  if (totalChars >= MAX_CHARS || blocks.length >= 300) break;
                  const tag = el.tagName.toLowerCase();
                  if (tag === 'img' || tag === 'svg') {
                    if (handledMedia.has(el)) continue;
                    if (!fromStart(el) || (skipBoilerplate && (inChrome(el) || inChrome(hostOf(el))))) continue;
                    if (!isVisible(el) || containsSensitiveInput(el) || el.closest('pre') || el.closest(NOISE)) continue;
                    const label = meaningfulMediaLabel(el);
                    if (label) {
                      handledMedia.add(el);
                      if (!isDuplicateMediaLabel(el, label)) pushText(label, 600);
                    }
                    continue;
                  }
                  if (!isUnit(el)) continue;
                  if (!fromStart(el) || (skipBoilerplate && (inChrome(el) || inChrome(hostOf(el))))) continue;
                  if (!isVisible(el) || containsSensitiveInput(el)) continue;
                  // A <pre> reads as one block (highlight.js line tables included); gutter <pre>s are line numbers.
                  if (el.parentElement?.closest('pre') || (tag === 'pre' && el.closest(GUTTER))) continue;
                  if (tag === 'tr') {
                    // Layout tables nest rows; read only innermost ones, including single-cell rows (HN subtext).
                    if (el.querySelector('tr')) continue;
                    const cells = Array.from(el.querySelectorAll(':scope > th, :scope > td'))
                      .filter(c => !c.matches(GUTTER) && isVisible(c)).map(c => clean(textOf(c)));
                    const filled = cells.filter(Boolean);
                    // Data rows keep blank cells so each value stays under its column header.
                    const row = filled.length > 2 ? cells : filled;
                    if (filled.length) pushText(row.join(row.length > 2 ? ' | ' : ': '), 1200);
                    continue;
                  }
                  if (tag === 'pre') {
                    // Code keeps its lines; a lone <pre> is a raw JSON/text document and may use the whole budget.
                    const code = codeText(el).replace(/[ \t]+$/gm, '').replace(/\n{3,}/g, '\n\n').trim();
                    const whole = el.parentElement === document.body && document.body.childElementCount === 1;
                    if (code) pushText(whole ? code : '```\n' + code + '\n```', whole ? MAX_CHARS : 2400, true);
                    continue;
                  }
                  const prefix = /^h[1-6]$/.test(tag) ? ('#'.repeat(Number(tag[1])) + ' ') : (tag === 'li' ? '- ' : '');
                  const txt = clean(textOf(el));
                  if (txt) pushText(prefix + txt, 1200);
                }
              };

              for (const sel of ['main', 'article', '#mw-content-text', '#bodytext', '#main-content-td', '#main-content', '#content', '#main', '.main-content', '[role="main"]']) {
                const cand = document.querySelector(sel);
                if (cand && (cand.innerText || '').trim().length >= 80) { mainRoot = cand; break; }
              }
              if (mainRoot) {
                collectFrom(mainRoot, true);
              }
              if (start && totalChars === 0) {
                // The fragment pointed at chrome or a stub (e.g. `#References`): read the page from the top instead.
                start = null;
                if (mainRoot) collectFrom(mainRoot, true);
              }
              if (totalChars < 240) {
                collectFrom(document.body || document.documentElement, false);
              }
              if (totalChars < 600) {
                const leafRoot = mainRoot || document.body || document.documentElement;
                if (leafRoot) {
                  for (const el of leafRoot.querySelectorAll('div, span, strong')) {
                    if (totalChars >= MAX_CHARS || blocks.length >= 160) break;
                    if (el.children.length !== 0 || el.closest('pre') || !fromStart(el) || !isVisible(el) || containsSensitiveInput(el)) continue;
                    pushText(el.innerText || el.textContent, 240);
                  }
                }
              }

              const links = [];
              const seenURLs = new Set();
              const linkRoot = mainRoot || document.body || document.documentElement;
              if (linkRoot) {
                for (const a of linkRoot.querySelectorAll('a[href]')) {
                  if (links.length >= MAX_LINKS) break;
                  if (!isVisible(a)) continue;
                  if ((mainRoot && inChrome(a)) || !fromStart(a)) continue;
                  const rawHref = (a.getAttribute('href') || '').trim();
                  if (!rawHref || rawHref.startsWith('#cite_') || rawHref.startsWith('#') || rawHref.startsWith('javascript:') || rawHref.startsWith('data:')) continue;
                  const href = a.href || rawHref;
                  const text = clean(a.innerText || a.textContent);
                  if (!text || text.length < 2 || seenURLs.has(href)) continue;
                  seenURLs.add(href);
                  const safeHref = (isOTPAuth(href) || isOTPAuth(rawHref)) ? '[REDACTED]' : href;
                  links.push({ text: text.slice(0, 100), url: safeHref });
                }
              }

              return {
                title: clean(document.title) || clean(document.querySelector('h1')?.textContent) || '',
                blocks,
                links,
              };
            })()
            """#
            .replacingOccurrences(of: "__OHM_MAX_CHARS__", with: "\(charBudget)")
            .replacingOccurrences(of: "__OHM_MAX_LINKS__", with: "\(linkBudget)")
            .replacingOccurrences(of: "__OHM_VISIBILITY_HELPER__", with: renderedVisibilityJSHelper)
    }

    private static func decodeRect(_ raw: Any?) -> CGRect? {
        guard let dict = raw as? [String: Any],
            let x = doubleValue(dict["x"]),
            let y = doubleValue(dict["y"]),
            let width = doubleValue(dict["width"]),
            let height = doubleValue(dict["height"])
        else {
            return nil
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        return nil
    }

    private static func encodeJSONString(_ string: String?) -> String {
        guard let string else { return "null" }
        guard let data = try? JSONSerialization.data(withJSONObject: [string], options: []),
            let encoded = String(data: data, encoding: .utf8),
            encoded.count >= 2
        else {
            return "null"
        }
        return String(encoded.dropFirst().dropLast())
    }

    private static func encodeJSONDictionary(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
            let encoded = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return encoded
    }
}
