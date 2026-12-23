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

                  const hrefOf = (el) => {
                    if (!el) return '';
                    if (typeof el.href === 'string') return el.href;
                    const raw = (el.href && typeof el.href.baseVal === 'string' && el.href.baseVal) ||
                      (typeof el.getAttribute === 'function' ? el.getAttribute('href') : '') ||
                      (typeof el.getAttributeNS === 'function' ? el.getAttributeNS('http://www.w3.org/1999/xlink', 'href') : '') ||
                      '';
                    if (!raw) return '';
                    try { return new URL(raw, el.baseURI || document.baseURI).href; } catch (_) { return raw; }
                  };

                  const isSensitiveElement = (el) => {
                    if (!isElementLike(el)) return false;
                    if (
                      el.hasAttribute('data-ohm-sensitive') ||
                      el.hasAttribute('data-ohm-vault-filled') ||
                      (typeof el.closest === 'function' && el.closest('[data-ohm-sensitive], [data-ohm-vault-filled]'))
                    ) {
                      return true;
                    }
                    if (isSensitiveHref(el.getAttribute('href')) || isSensitiveHref(hrefOf(el))) {
                      return true;
                    }
                    if (typeof el.closest === 'function') {
                      const anchor = el.closest('a[*|href], area[href]');
                      if (anchor && (isSensitiveHref(anchor.getAttribute('href')) || isSensitiveHref(hrefOf(anchor)))) {
                        return true;
                      }
                    }
                    const tag = el.tagName ? el.tagName.toLowerCase() : '';
                    const type = String(el.getAttribute('type') || el.type || '').toLowerCase();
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

    /// `inOrder` and `partlyKnown`, for the lists that keep only the rows near what is on screen: such a list holds them
    /// in the order they were last drawn and places each with CSS, so a person reads them by where they lie.
    static let placedRowsJSHelper = """
                  const inOrder = (el) => {
                    const kids = el.children, last = kids[kids.length - 1];
                    if (kids.length < 3 || kids[0].tagName !== last.tagName) return kids;
                    if (![kids[0], last].every((k) => styleOf(k).position === 'absolute') && !/reverse$/.test(styleOf(el).flexDirection)) return kids;
                    return Array.from(kids, (k) => [k, k.getBoundingClientRect()])
                      .sort(([, a], [, b]) => Math.round(a.top) - Math.round(b.top) || a.left - b.left).map(([k]) => k);
                  };
                  // What of a list, table or terminal the page holds, when it isn't all.
                  const partlyKnown = (el) => {
                    if (el.matches('.xterm')) return 'the lines of this terminal on screen';
                    const total = Number(el.getAttribute('aria-rowcount')) || 0, have = total ? el.querySelectorAll('tr, [role="row"]').length : 0;
                    if (total && (total < 0 || total > have)) return have + ' of ' + (total < 0 ? 'an unknown number of' : total) + ' rows';
                    const view = el.ownerDocument.defaultView || window, box = el.getBoundingClientRect();
                    if (el.children.length < 3 || box.height < view.innerHeight * 2) return '';
                    const rows = inOrder(el), blank = box.height - (rows[rows.length - 1].getBoundingClientRect().bottom - rows[0].getBoundingClientRect().top);
                    return blank > view.innerHeight ? 'the rows of this list near what is on screen' : '';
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
                      const t = String(el.getAttribute('type') || el.type || 'text').toLowerCase();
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
                      String(n.getAttribute('type') || n.type || '').toLowerCase() === 'file');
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
                    const type = tag === 'input' ? (String(el.getAttribute('type') || el.type || 'text').toLowerCase()) : '';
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
    /// `editors` is the JSON `PageEditors.readScript` answered.
    public static func snapshotScript(
        generation: Int,
        interactiveOnly: Bool = false,
        showHidden: Bool = false,
        selector: String? = nil,
        previousTree: String? = nil,
        rootRef: String? = nil,
        frameBase: Int = 0,
        editors: String = "[]"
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
              return snapshotWalker(GEN, INTERACTIVE_ONLY, SHOW_HIDDEN, SELECTOR, PREV_TREE, ROOT_REF, \(frameBase), \(editors));
            })()
            """
    }

    /// Global the compiled snapshot walker is cached under; the source hash keeps a stale walker from running.
    private static let snapshotWalkerName = "__ohmSnapshotWalker_" + fnv1aHex(snapshotWalkerSource)

    /// The snapshot walker. Every piece of per-run state is declared inside it, so a cached walker starts fresh.
    private static let snapshotWalkerSource = """
        (GEN, INTERACTIVE_ONLY, SHOW_HIDDEN, SELECTOR, PREV_TREE, ROOT_REF, FRAME_BASE, ASKED) => {
          const REDACTED = "[REDACTED]";
          const MAX_REFS = 20000;
          const MAX_CONTENT_LINES = 20000;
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
        \(placedRowsJSHelper)
        \(PageEditors.listJSHelper)
        \(PageEditors.heldJSHelper)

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
              if (tag === 'a' && !el.hasAttribute('href') && !el.hasAttributeNS?.('http://www.w3.org/1999/xlink', 'href')) return false;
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
                return ['radio', 'checkbox'].includes(String(target.getAttribute('type') || target.type || '').toLowerCase()) &&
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
            if (tag === 'input' || tag === 'textarea' || tag === 'select' || isEditorRoot(node)) return '';
            if (isSensitiveElement(node)) return REDACTED;
            if (!isVisibleEl(node, win)) return '';
            if (!SHOW_HIDDEN && isTransparent(node, styleOf(node, win || window))) return '';
            let out = '';
            const placed = inOrder(node);
            for (const child of placed === node.children ? node.childNodes : placed) {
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
              const t = String(el.getAttribute('type') || el.type || 'text').toLowerCase();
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
          let startFrameID = FRAME_BASE;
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
              startRoot = editorOf(startRoot) || startRoot;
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
          let partLines = 0;
          let truncated = false;
          const hinted = new Set();
          const hintOnce = (key, text) => { if (!hinted.has(key)) { hinted.add(key); treeLines.push('# ' + key + ': ' + text); } };

          // The element the agent asked for by selector gets a ref whatever it is, to act on.
          const chosen = SELECTOR && ROOT_REF === null ? startRoot : null;
          const cut = (text) => text.length > 120 ? text.slice(0, 120) + '… (' + (text.length - 120) + ' more characters)' : text;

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
                const isEditor = isEditorRoot(el);
                const interactive = isEditor || el === chosen || isInteractiveEl(el, win);
                const part = isEditor ? '' : partlyKnown(el);
                if (part && partLines++ < 5) treeLines.push('# only ' + part + ' are known; scroll it for others');
                if (tag === 'canvas' && styleOf(el, win).pointerEvents !== 'none' && rectOf(el).width * rectOf(el).height > win.innerWidth * win.innerHeight / 4) {
                  hintOnce('canvas', 'the page draws part of itself, which this outline has no text of; browser_screenshot shows it');
                }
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
                    const cells = isRow ? Array.from(inOrder(el)) : [];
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
                  const typeLower = tag === 'input' ? String(el.getAttribute('type') || el.type || 'text').toLowerCase() : '';
                  const plainScroller = scrollableBox && roleOf(el) === tag && !el.isContentEditable;
                  // A label standing in for a hidden custom radio/checkbox reads as that control, with its state.
                  const proxied = tag === 'label' && el.control && ['radio', 'checkbox'].includes((el.control.type || '').toLowerCase()) ? el.control : null;
                  const stateEl = proxied || el;
                  const choiceType = proxied ? proxied.type.toLowerCase() : typeLower;
                  const role = isEditor ? 'editor' : plainScroller ? 'scrollbox' : roleOf(stateEl);
                  const rawHref = tag === 'a' ? (hrefOf(el) || null) : null;
                  const sensitive = isSensitiveElement(el) || isSensitiveHref(rawHref);
                  const href = (rawHref && sensitive) ? REDACTED : (rawHref ? clean(rawHref) : null);
                  const name = sensitive
                    ? (clean(el.getAttribute('aria-label')) || clean(el.getAttribute('placeholder')) || clean(el.getAttribute('name')) || (tag === 'a' ? 'Sensitive link' : 'Password'))
                    : isEditor ? (clean(el.getAttribute('aria-label')) || clean(el.id) || 'Code editor')
                    : (plainScroller
                      ? (clean(el.getAttribute('aria-label')) || clean(el.id) || extractSafeText(el, win).slice(0, 40))
                      : labelFor(el, doc, win));
                  const r = rectOf(el);
                  const absRect = { x: r.x + offsetX, y: r.y + offsetY, width: r.width, height: r.height };
                  // APG sliders and spinbuttons are divs that hold their value in aria-valuenow and take keys.
                  const ariaRange = tag !== 'input' && ['slider', 'spinbutton'].includes(role) && el.hasAttribute('aria-valuenow');
                  // Text of more than one line is written out under its control, each line numbered, so nothing in it can
                  // pass for a line of the outline.
                  const held = !sensitive && (isEditor || (tag === 'textarea' && /\\n/.test(el.value))) ? heldBy(el) : null;
                  const editable = !isDisabled(el) && !el.readOnly && !held?.locked && (
                    isEditor ||
                    ariaRange ||
                    tag === 'textarea' ||
                    el.isContentEditable ||
                    (tag === 'input' && !['button', 'submit', 'reset', 'checkbox', 'radio', 'hidden', 'file', 'image'].includes(String(el.getAttribute('type') || el.type || 'text').toLowerCase()))
                  );
                  // A button outside a form submits nothing, whatever its type says.
                  const submitLike = (tag === 'button' && !!el.form && (el.getAttribute('type') || 'submit').toLowerCase() === 'submit') ||
                    (tag === 'input' && (typeLower === 'submit' || typeLower === 'image'));

                  let val = null;
                  if (sensitive) {
                    // An empty one holds nothing to hide, and says nobody has filled it.
                    if (typeof el.value !== 'string' || el.value) val = REDACTED;
                  } else if (held) {
                    // Written out below.
                  } else if (tag === 'select' && el.multiple) {
                    const picked = Array.from(el.selectedOptions, (o) => clean(o.textContent)).join(', ');
                    if (picked) val = picked.slice(0, 120);
                  } else if ((typeLower === 'checkbox' || typeLower === 'radio') && (el.value === 'on' || el.value === name)) {
                    // The implicit "on" (or a value equal to the label) says nothing the checked flag does not.
                  } else if (tag === 'input' || tag === 'textarea' || tag === 'select') {
                    const rawVal = el.value ?? '';
                    if (rawVal.length > 0) val = cut(String(rawVal));
                  } else if (el.isContentEditable) {
                    const rawVal = extractSafeText(el, win);
                    if (rawVal.length > 0) val = cut(rawVal);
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
                  treeLines.push(line + (held?.about || '') + (held?.locked && !states.includes('readonly') ? ' readonly' : ''));
                  if (held) for (const [number, text] of held.rows) treeLines.push(String(number).padStart(4) + '| ' + text);
                  if (held?.note) treeLines.push('# ' + held.note);
                } else if (el.getAttribute('aria-busy') === 'true' && !transparent && busyLines++ < 3) {
                  const label = clean(el.getAttribute('aria-label')) || textOfIds(el, 'aria-labelledby');
                  const busyId = sanitizeId(el.id);
                  treeLines.push('# busy ' + (explicitRole || tag) + (busyId ? '#' + busyId : '') +
                    (label ? ' "' + label.slice(0, 60).replace(/"/g, '\\\\"') + '"' : '') + ': still loading; wait before acting on it');
                }
              }

              // The rest of an editor is how it draws its text, but for what it opens over it.
              if (isEditorRoot(el)) {
                for (const n of el.querySelectorAll('.find-widget, .suggest-widget, .zone-widget, .cm-panel, .CodeMirror-dialog, .ace_search')) visit(n, transparent);
                return;
              }
              if (el.shadowRoot) {
                for (const sc of el.shadowRoot.children) {
                  if (truncated) break;
                  visit(sc, transparent);
                }
              }
              for (const child of inOrder(el)) {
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

    /// Whether an element's middle shows in the viewport, clear of the edges its scrollers clip and of a sticky or fixed
    /// bar lying over it.
    private static let inViewJSHelper = """
          const inView = (el, chain) => {
            const doc = el.ownerDocument || document;
            const win = doc.defaultView || window;
            const r = el.getBoundingClientRect();
            const x = r.x + r.width / 2, y = r.y + r.height / 2;
            if (x < 0 || y < 0 || x > win.innerWidth || y > win.innerHeight) return false;
            if (r.height <= win.innerHeight && (r.top < -1 || r.bottom > win.innerHeight + 1)) return false;
            const root = el.getRootNode();
            const top = (typeof root.elementFromPoint === 'function' ? root : doc).elementFromPoint(x, y);
            for (let n = top; n && n !== el && !n.contains(el) && !el.contains(n); n = n.parentElement) {
              if (/^(fixed|sticky)$/.test(win.getComputedStyle(n).position)) return false;
            }
            for (let n = el.parentElement; n && n !== doc.body && n !== doc.documentElement; n = n.parentElement) {
              if (!/(auto|scroll|hidden|clip)/.test(win.getComputedStyle(n).overflow)) continue;
              const box = n.getBoundingClientRect();
              if (x < box.left || x > box.right || y < box.top || y > box.bottom) return false;
            }
            const frames = (chain || []).filter(Boolean);
            const frame = frames[frames.length - 1];
            return !frame || inView(frame, frames.slice(0, -1));
          };
        """

    /// Brings `ref` into view as the person watches, before an action on it: nothing moves when it already shows, and
    /// the page glides rather than jumps. Answers a `PageShowOutcome`.
    public static func revealScript(ref: String) -> String {
        """
        (async () => {
          const REF = \(encodeJSONString(ref));
        \(resolveProbeEntryJSHelper)
        \(inViewJSHelper)
        \(PageShowScript.glideJSHelper)
          const entry = resolveProbeEntry(globalThis.__ohmProbeMap, REF);
          // A ref that is gone is the action's to report, with what to do about it.
          if (!entry?.el?.isConnected || inView(entry.el, entry.frameChain)) return { outcome: 'shown' };
          for (const f of entry.frameChain || []) if (f && !(await glide(f, true))) return { outcome: 'interrupted' };
          return { outcome: (await glide(entry.el, true)) ? 'shown' : 'interrupted' };
        })()
        """
    }

    /// Generates an isolated-world script to validate and optionally execute an action on `ref`.
    /// When `prepareOnly == true`, validates ref/fingerprint/origin, brings it into view if it isn't, and returns
    /// live rect coordinates for native CDP event dispatch.
    ///
    /// `point`, in the page's viewport, is where in the element a press goes instead of its middle.
    public static func actOnRefScript(
        ref: String,
        action: PageActionKind,
        expectedOrigin: String? = nil,
        prepareOnly: Bool = false,
        point: CGPoint? = nil
    ) -> String {
        var actionDict: [String: Any]
        switch action {
        case .click, .doubleClick, .rightClick:
            // The DOM numbers the right button 2.
            actionDict = [
                "kind": "click", "button": action == .rightClick ? 2 : 0, "count": action == .doubleClick ? 2 : 1,
            ]
        case .drag(let to, let toRef):
            actionDict = ["kind": "drag", "toRef": toRef ?? "", "toX": to?.x ?? 0, "toY": to?.y ?? 0]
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
        case .upload:
            actionDict = ["kind": "upload"]
        case .press(let keys):
            actionDict = ["kind": "press", "keys": keys]
        }
        if let point { actionDict["at"] = ["x": point.x, "y": point.y] }
        let actionJSON = encodeJSONDictionary(actionDict)
        let refJSON = encodeJSONString(ref)
        let originJSON = encodeJSONString(expectedOrigin)
        let prepareFlag = prepareOnly ? "true" : "false"

        return """
            (async () => {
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
            \(PageEditors.listJSHelper)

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
              // One that only moved among its siblings is still the same control.
              const moved = (entry.fingerprint || '').replace(/\\|\\d+$/, '') === fp.replace(/\\|\\d+$/, '') &&
                entry.text === clean(el.textContent).slice(0, 160);
              if (entry.fingerprint && entry.fingerprint !== fp && !moved && !REF.includes('-p')) {
                return { succeeded: false, error: 'Element fingerprint mutated since snapshot' };
              }

            \(inViewJSHelper)
              // An element the person can already see is acted on where it is; the page moves only for one they can't.
              if (!ACTION.at && !inView(el, entry.frameChain)) {
                for (const f of entry.frameChain || []) f?.scrollIntoView?.({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
                el.scrollIntoView?.({ block: 'center', inline: 'center', behavior: 'instant' });
              }

              const r = el.getBoundingClientRect();
              const off = viewportOffsetForFrameChain(entry.frameChain);
              const rectObj = { x: r.x + off.x, y: r.y + off.y, width: r.width, height: r.height };
              const elWin = el.ownerDocument?.defaultView || window;
              // Where a press lands, in the element's own document.
              const spot = ACTION.at ? { x: ACTION.at.x - off.x, y: ACTION.at.y - off.y } : { x: r.left + r.width / 2, y: r.top + r.height / 2 };
              if (ACTION.at) { rectObj.x = ACTION.at.x; rectObj.y = ACTION.at.y; rectObj.width = 0; rectObj.height = 0; }

              // One gate ahead of both paths: Compatibility mode's prepare pass hands these coordinates to
              // trusted CDP input, so it must refuse exactly what Fast mode's execute pass refuses.
              // `:disabled` covers the attribute and fieldset[disabled] inheritance (minus the first-legend
              // exemption). aria-disabled blocks activation but, per ARIA, not focus or keys.
              const GATE = { click: 'aria', drag: 'native', select: 'aria', upload: 'aria', type: 'write', focus: 'native', press: 'native' }[ACTION.kind];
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
                for (const f of globalThis.__ohmFiles || []) dt.items.add(new win.File(f.parts, f.name, { type: f.type }));
                globalThis.__ohmFiles = [];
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

              // Mirrors a real press: pointer/mouse down (focus unless prevented), up, then what the button means.
              // Widgets such as MUI Select or RNW Pressables open on mousedown/pointerdown, not click.
              const pointerSender = (win, extra) => (type, target, at, buttons, more) => {
                const isPointer = type.startsWith('pointer');
                if (isPointer && typeof win.PointerEvent !== 'function') return true;
                const Kind = isPointer ? win.PointerEvent : win.MouseEvent;
                return target.dispatchEvent(new Kind(type, Object.assign({ bubbles: true, cancelable: true, composed: true, view: win,
                  clientX: at.x, clientY: at.y, screenX: at.x, screenY: at.y, buttons }, isPointer ? { pointerId: 1, isPrimary: true, pointerType: 'mouse', pressure: buttons ? 0.5 : 0 } : {}, extra, more)));
              };
              const realisticClick = (target, win, at, button, count) => {
                const send = pointerSender(win, { button });
                const held = button === 2 ? 2 : 1;
                for (const type of ['pointerover', 'mouseover', 'pointermove', 'mousemove']) send(type, target, at, 0, { button: 0 });
                for (let detail = 1; detail <= count; detail++) {
                  send('pointerdown', target, at, held);
                  if (send('mousedown', target, at, held, { detail })) focusWithEvents(target, win);
                  send('pointerup', target, at, 0);
                  send('mouseup', target, at, 0, { detail });
                  if (button === 2) send('contextmenu', target, at, 0, { detail });
                  else if (ACTION.at || detail > 1) send('click', target, at, 0, { detail });
                  else target.click();
                }
                if (count === 2) send('dblclick', target, at, 0, { detail: 2 });
              };

              // Takes what is at one place to another: HTML drag and drop where the page declares it, and otherwise the
              // pointer moves with its button held, as canvases, sliders and sortable lists follow.
              const dragTo = async (target, win, from, to) => {
                const doc = target.ownerDocument, tick = () => new Promise((done) => setTimeout(done, 16));
                const under = (p) => { let n = doc.elementFromPoint(p.x, p.y); while (n?.shadowRoot?.elementFromPoint(p.x, p.y) && n.shadowRoot.elementFromPoint(p.x, p.y) !== n) n = n.shadowRoot.elementFromPoint(p.x, p.y); return n || doc.documentElement; };
                const send = pointerSender(win, { button: 0 });
                const at = (i) => ({ x: from.x + (to.x - from.x) * i / 12, y: from.y + (to.y - from.y) * i / 12 });
                const source = target.closest?.('[draggable="true"]') || (target.matches?.('a[href], img') ? target : null);
                send('pointerover', target, from, 0); send('pointermove', target, from, 0); send('mousemove', target, from, 0);
                send('pointerdown', target, from, 1); send('mousedown', target, from, 1, { detail: 1 });
                if (source && source.draggable) {
                  const data = new win.DataTransfer();
                  const drag = (type, node, p) => node.dispatchEvent(new win.DragEvent(type, { bubbles: true, cancelable: true, composed: true, view: win, clientX: p.x, clientY: p.y, dataTransfer: data }));
                  if (drag('dragstart', source, from)) {
                    let over = null, accepted = false;
                    for (let i = 1; i <= 12; i++) {
                      const p = at(i), node = under(p);
                      drag('drag', source, p);
                      if (node !== over) { if (over) drag('dragleave', over, p); drag('dragenter', node, p); over = node; }
                      accepted = !drag('dragover', node, p);
                      await tick();
                    }
                    if (accepted) drag('drop', over, to);
                    drag('dragend', source, to);
                    return accepted ? null : 'nothing there takes what was dragged';
                  }
                }
                // A target that captures the pointer goes on hearing of it wherever it is.
                for (let i = 1; i <= 12; i++) {
                  const p = at(i), node = target.hasPointerCapture?.(1) ? target : under(p);
                  send('pointermove', node, p, 1); send('mousemove', node, p, 1);
                  await tick();
                }
                const end = target.hasPointerCapture?.(1) ? target : under(to);
                send('pointerup', end, to, 0); send('mouseup', end, to, 0, { detail: 1 });
                return null;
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
                  .includes(String(node.getAttribute('type') || node.type || 'text').toLowerCase());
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

              // An editor takes the keyboard in a field of its own.
              const isEditor = isEditorRoot(el);
              const field = isEditor ? el.querySelector('.cm-content, .native-edit-context, textarea, [contenteditable="true"]') || el : el;
              if (isEditor && ['type', 'press', 'focus'].includes(ACTION.kind)) focusWithEvents(field, elWin);
              if (isEditor && ACTION.kind === 'type' && PREPARE_ONLY) {
                return { succeeded: true, rect: rectObj, navigatedURL: location.href, editor: editorsIn(document).indexOf(el) };
              }
              if (isEditor && ACTION.kind === 'type') {
                // Its model is out of reach, so the text goes in the way a person pastes it.
                if (ACTION.clearFirst) pressKeys(field, 'Meta+a', elWin);
                const data = new elWin.DataTransfer();
                data.setData('text/plain', ACTION.text);
                field.dispatchEvent(new elWin.ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
                const ASKED = [];
                \(PageEditors.heldJSHelper)
                // An editor may draw a tab as spaces.
                const bare = (line) => line.replace(/\\s/g, ''), wanted = ACTION.text.split(/\\r\\n?|\\n/).map(bare);
                let took = false;
                for (let i = 0; i < 10 && !took; i++) {
                  await new Promise((done) => setTimeout(done, 100));
                  const rows = heldBy(el).rows.map(([n, row]) => [n, bare(row)]);
                  took = rows.length > 0 && (ACTION.clearFirst ? rows.every(([n, row]) => n === '?' ? wanted.includes(row) : wanted[n - 1] === row) : rows.some(([, row]) => row.includes(wanted[0])));
                }
                return took ? { succeeded: true, rect: rectObj, navigatedURL: location.href, error: 'Only the lines on screen could be checked.' }
                  : { succeeded: false, rect: rectObj, error: 'This editor did not take the text as it is. Read it again, then click in it and press keys instead.' };
              }

              if (PREPARE_ONLY && ACTION.kind === 'press') {
                pressKeys(field, ACTION.keys, elWin);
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
                  focusWithEvents(field, elWin);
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
                  realisticClick(el, elWin, spot, ACTION.button, ACTION.count);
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
                case 'drag': {
                  let to = { x: ACTION.toX - off.x, y: ACTION.toY - off.y };
                  if (ACTION.toRef) {
                    const end = resolveProbeEntry(map, ACTION.toRef);
                    if (!end?.el?.isConnected) return { succeeded: false, error: 'Ref not found or expired: ' + ACTION.toRef };
                    const b = end.el.getBoundingClientRect();
                    to = { x: b.left + b.width / 2, y: b.top + b.height / 2 };
                  }
                  const err = await dragTo(el, elWin, spot, to);
                  if (err) return { succeeded: false, error: err, rect: rectObj };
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
                  focusWithEvents(field, elWin);
                  break;
                case 'hover':
                  applyHoverAction(el, elWin);
                  break;
                case 'press':
                  pressKeys(field, ACTION.keys, elWin);
                  break;
                default:
                  return { succeeded: false, error: 'Unsupported action kind', rect: rectObj };
              }

              return { succeeded: true, rect: rectObj, navigatedURL: location.href };
            })()
            """
    }

    /// The ref of what is at a point of the viewport, or without one of what has the keyboard: the control the last outline lists there, or a ref made for whatever
    /// else it is, such as a canvas or another site's frame.
    public static func refAtPointScript(_ point: CGPoint?) -> String {
        """
        (() => {
          const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();
          const X = \(point?.x ?? 0), Y = \(point?.y ?? 0), FOCUSED = \(point == nil);
        \(resolveProbeEntryJSHelper)
        \(roleAndFingerprintJSHelper)
        \(PageEditors.listJSHelper)
          const map = globalThis.__ohmProbeMap instanceof Map ? globalThis.__ohmProbeMap : (globalThis.__ohmProbeMap = new Map());
          const gen = globalThis.__ohmLatestGen ??= 0;
          const chain = [];
          let doc = document, x = X, y = Y, el = null;
          for (;;) {
            el = FOCUSED ? doc.activeElement || doc.body : doc.elementFromPoint(x, y);
            while (FOCUSED && el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
            while (!FOCUSED && el?.shadowRoot) { const inner = el.shadowRoot.elementFromPoint(x, y); if (!inner || inner === el) break; el = inner; }
            let inside = null;
            try { inside = el?.tagName === 'IFRAME' ? el.contentDocument : null; } catch (_) {}
            if (!inside) break;
            chain.push(el);
            const o = viewportOffsetForFrameChain(chain);
            doc = inside; x = X - o.x; y = Y - o.y;
          }
          if (!el) return null;
          el = editorOf(el) || el;
          const known = new Map();
          let last = 0;
          for (const [raw, entry] of map) {
            const m = /^g(\\d+)-f(\\d+)-e(\\d+)$/.exec(raw);
            if (!m || Number(m[1]) !== gen) continue;
            known.set(entry.el, raw);
            if (m[2] === '0') last = Math.max(last, Number(m[3]));
          }
          for (let n = el; n; n = FOCUSED ? null : n.parentElement || n.getRootNode()?.host) if (known.has(n)) return { known: known.get(n) };
          const role = roleOf(el), raw = 'g' + gen + '-f0-e' + (last + 1), r = el.getBoundingClientRect();
          const origin = originForDocument(el.ownerDocument, 'null'), fingerprint = fingerprintFor(el, role);
          map.set(raw, { el, fingerprint, origin, frameID: 0, frameChain: chain });
          return { raw, generation: gen, frameID: 0, elementIndex: last + 1, role, tag: el.tagName.toLowerCase(), origin, fingerprint,
            name: clean(el.getAttribute('aria-label') || el.getAttribute('title')).slice(0, 80),
            rect: { x: r.x, y: r.y, width: r.width, height: r.height } };
        })()
        """
    }

    /// For the next second, remembers a file field the page's own scripts press until it has files, and unless the chooser
    /// `opens` keeps it from opening. A page may hold such a field nowhere else, and one nothing holds can go before its
    /// files come. It runs in the page's world, whose scripts press it.
    public static func catchFileField(opens: Bool) -> String {
        """
        (() => {
          const kept = {};
          globalThis.__ohmFileField = null;
          for (const name of ['click', 'showPicker']) {
            const own = HTMLInputElement.prototype[name];
            if (typeof own !== 'function' || own.__ohm) continue;
            kept[name] = own;
            const stand = function (...values) {
              if (this.type !== 'file') return own.apply(this, values);
              globalThis.__ohmFileField = this;
              // The page may empty the field as it takes the files, so their count says nothing.
              this.addEventListener('change', () => { globalThis.__ohmFileField = null; }, { capture: true, once: true });
              if (\(opens)) return own.apply(this, values);
            };
            stand.__ohm = true;
            HTMLInputElement.prototype[name] = stand;
          }
          setTimeout(() => Object.assign(HTMLInputElement.prototype, kept), 1000);
          return 'ok';
        })()
        """
    }

    public static let hasCaughtFileField = "globalThis.__ohmFileField ? 'yes' : 'no'"
    /// Gives the field the files handed over before it.
    public static let fillCaughtFileField = """
        (() => {
          const field = globalThis.__ohmFileField, data = new DataTransfer();
          for (const f of globalThis.__ohmFiles || []) data.items.add(new File(f.parts, f.name, { type: f.type }));
          globalThis.__ohmFiles = [];
          globalThis.__ohmFileField = null;
          field.files = data.files;
          for (const type of ['input', 'change']) field.dispatchEvent(new Event(type, { bubbles: true }));
          return 'ok';
        })()
        """

    /// Hands the page's agent world one piece of a file, for the upload that follows. The first of a file starts it.
    public static func filePartScript(
        _ base64: String, name: String, type: String, startsFile: Bool, startsUpload: Bool
    )
        -> String
    {
        """
        (() => {
          if (\(startsUpload)) globalThis.__ohmFiles = [];
          if (\(startsFile)) globalThis.__ohmFiles.push({ name: \(encodeJSONString(name)), type: \(encodeJSONString(type)), parts: [] });
          globalThis.__ohmFiles.at(-1).parts.push(Uint8Array.from(atob("\(base64)"), (c) => c.charCodeAt(0)));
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

    public static func decodeActionResult(from raw: Any?) -> PageActionResult {
        guard let dict = raw as? [String: Any] else {
            return PageActionResult(succeeded: false, error: "Invalid probe response")
        }
        let succeeded = dict["succeeded"] as? Bool ?? false
        let error = dict["error"] as? String
        let rect = decodeRect(dict["rect"])
        let navigatedURL = dict["navigatedURL"] as? String
        return PageActionResult(
            succeeded: succeeded, error: error, rect: rect, navigatedURL: navigatedURL,
            editor: intValue(dict["editor"]))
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
    ///
    /// It only reads: a long page continues from `offset`, the `nextOffset` of the part before, rather than by scrolling,
    /// and `includesHidden` adds what the page already holds but keeps folded, rather than unfolding it. `fromTop`
    /// ignores the `#fragment`.
    public static func readableContentScript(
        maxChars: Int = 14_000, maxLinks: Int = 45, offset: Int = 0, includesHidden: Bool = false,
        fromTop: Bool = false,
        editors: String = "[]"
    ) -> String {
        let charBudget = max(1_000, maxChars)
        let linkBudget = max(5, maxLinks)
        return #"""
            (() => {
              const MAX_CHARS = __OHM_MAX_CHARS__;
              const MAX_LINKS = __OHM_MAX_LINKS__;
              const ASKED = __OHM_EDITORS__;
              const OFFSET = __OHM_OFFSET__, WITH_HIDDEN = __OHM_WITH_HIDDEN__, FROM_TOP = __OHM_FROM_TOP__;
              const clean = (s) => (s ?? '').replace(/\s+/g, ' ').trim();
              const SKIP_CONTAINER = 'script, style, noscript, template, [aria-hidden="true"], [hidden]';
              const BOILERPLATE = 'nav, footer, aside, [role="navigation"], [role="banner"], [role="contentinfo"], .navbox, .reflist, .mw-editsection, .vector-sidebar, .vector-toc, .sidebar, .sphinxsidebar, .cookie-banner';
              const UNIT = 'h1, h2, h3, h4, h5, h6, p, li, tr, pre, dt, dd, blockquote, figcaption, [role="status"], [role="alert"], [aria-live]';
              // In-content chrome: heading/paragraph self-links (¶ §), copy/edit buttons, and footnote markers.
              const NOISE = 'button, sup.reference, a.headerlink, a.pilcrow, a.anchor, .doc-anchor';
              const PHRASING = /^(A|ABBR|B|BR|CITE|CODE|DATA|DFN|EM|FONT|I|IMG|KBD|MARK|Q|S|SAMP|SMALL|SPAN|STRONG|SUB|SUP|SVG|TIME|U|VAR|WBR)$/;
              // XML/XHTML documents preserve lowercase tagName; localName normalized to uppercase works for both HTML and XML.
              const tagOf = (el) => (el.localName || el.tagName || '').toUpperCase();
            __OHM_VISIBILITY_HELPER__
            __OHM_MEDIA_HELPER__
            __OHM_ORDER_HELPER__
            __OHM_EDITORS_HELPER__
              const isSensitiveElement = (() => {
            __OHM_SENSITIVE_HELPER__
                return isSensitiveElement;
              })();
              const isVisible = (el) => Boolean(el) && (WITH_HIDDEN ? !el.closest('script, style, noscript, template') : !el.closest(SKIP_CONTAINER) && isRenderedVisible(el));
              const containsSensitiveInput = (el) => Boolean(
                el.matches('input, textarea, select, [data-ohm-sensitive], [data-ohm-vault-filled]') ||
                el.closest('[data-ohm-sensitive], [data-ohm-vault-filled]') ||
                el.querySelector('input[type="password"], input[autocomplete*="cc-"], input[autocomplete*="one-time"], [data-ohm-vault-filled]')
              );
              const rawHrefOf = (el) => {
                if (!el) return '';
                const attr = typeof el.getAttribute === 'function' ? el.getAttribute('href') : '';
                const xlink = typeof el.getAttributeNS === 'function' ? el.getAttributeNS('http://www.w3.org/1999/xlink', 'href') : '';
                const baseVal = el.href && typeof el.href.baseVal === 'string' ? el.href.baseVal : '';
                return (attr || xlink || baseVal || '').trim();
              };
              const hrefOf = (el) => {
                if (!el) return '';
                if (typeof el.href === 'string') return el.href;
                const raw = rawHrefOf(el);
                if (!raw) return '';
                try { return new URL(raw, el.baseURI || document.baseURI).href; } catch (_) { return raw; }
              };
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
                const tag = tagOf(el).toLowerCase();
                if (tag !== 'img' && tag !== 'svg') return '';
                const role = (el.getAttribute('role') || '').trim().toLowerCase();
                if (role === 'presentation' || role === 'none') return '';
                if (el.closest(NOISE) || el.closest('[data-ohm-sensitive]')) return '';
                if (tag === 'img') {
                  const anchor = el.closest('a[*|href]');
                  if (anchor && (isOTPAuth(rawHrefOf(anchor)) || isOTPAuth(hrefOf(anchor)))) return '';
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
              const isTextDiv = (el) => (tagOf(el) === 'DIV' || tagOf(el).includes('-')) && !el.closest('tr') && (
                Array.from(el.childNodes).some(n => n.nodeType === 3 && /\S/.test(n.data)) ||
                (Array.from(el.children).every(c => PHRASING.test(tagOf(c))) && /\S/.test(el.textContent))
              );
              // Words in a span beside boxes, straight inside a site's own element (YouTube's transcript rows), belong to no
              // unit, so the span is one, in its place among them.
              const isLooseText = (el) => /^(SPAN|B|STRONG|EM|I|SMALL)$/.test(tagOf(el)) && Boolean(el.parentElement) && tagOf(el.parentElement).includes('-') &&
                /\S/.test(el.textContent) && !isTextDiv(el.parentElement) && !el.closest(UNIT);
              const isUnit = (el) => el.matches(UNIT) || isTextDiv(el) || isLooseText(el);
              // An <aside> inside the main content is a fact sidebar (npm's Version/License/Weekly Downloads) or a
              // callout unless most of its text is links (an "In this article" TOC).
              let mainRoot = null;
              const asideVerdicts = new Map();
              const isContentAside = (el) => {
                if (tagOf(el) !== 'ASIDE' || !mainRoot?.contains(el)) return false;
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
                  const tag = tagOf(n);
                  if (n.matches(NOISE) || n.matches(WITH_HIDDEN ? 'script, style, noscript, template' : SKIP_CONTAINER) || isUnit(n)) return NodeFilter.FILTER_REJECT;
                  const st = styleOf(n, window);
                  if (!WITH_HIDDEN && (st.display === 'none' || st.visibility === 'hidden')) return NodeFilter.FILTER_REJECT;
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
                    if (n.nodeType === 3 && !/^(TABLE|THEAD|TBODY|TFOOT|TR)$/.test(tagOf(node))) out += n.data;
                    if (n.nodeType !== 1 || n.matches(GUTTER)) continue;
                    const display = styleOf(n, window).display;
                    if (display === 'none') continue;
                    if (tagOf(n) === 'BR') out += '\n';
                    walk(n);
                    if (/^(block|flex|list-item|table-row)$/.test(display) && !out.endsWith('\n')) out += '\n';
                  }
                };
                walk(pre);
                return out;
              };

              // Fast-path for non-XHTML XML (sitemaps, RSS/Atom feeds), JSON, and plain-text documents where document.body may be absent.
              const docType = String(document.contentType || '').toLowerCase();
              const isNonXhtmlXml = docType.includes('xml') && document.documentElement?.namespaceURI !== 'http://www.w3.org/1999/xhtml';
              if (isNonXhtmlXml || docType.includes('json') || docType.includes('text/plain') || !document.body) {
                const rootEl = document.documentElement;
                const rawLinks = [];
                if (rootEl && isNonXhtmlXml) {
                  const locs = Array.from(rootEl.getElementsByTagName('loc')).slice(0, MAX_LINKS);
                  for (const loc of locs) {
                    const u = clean(loc.textContent);
                    if (u) rawLinks.push({ text: u.split('/').filter(Boolean).pop() || u, url: u });
                  }
                }
                const rawText = redactText((rootEl?.textContent || '').trim());
                const next = OFFSET + MAX_CHARS - 1;
                const part = rawText.slice(OFFSET, next);
                const more = next < rawText.length;
                const capped = more ? part + '…' : part;
                const xmlBlocks = rawLinks.length > 0
                  ? ['XML sitemap (' + rawLinks.length + ' entries):', ...rawLinks.map(l => l.url)]
                  : (capped ? [capped] : []);
                return { title: clean(document.title) || location.pathname, blocks: xmlBlocks, links: rawLinks, nextOffset: more && !rawLinks.length ? next : null };
              }

              // `page#section-15.5.19` reads from that section instead of the top of a long document.
              let start = null;
              try {
                const id = FROM_TOP ? '' : decodeURIComponent(location.hash.slice(1));
                const target = id ? (document.getElementById(id) || document.getElementsByName(id)[0]) : null;
                start = target ? (target.closest(UNIT) || target) : null;
              } catch (_) {}
              // Open shadow roots (MDN's <mdn-code-example>) and visible same-origin iframes are read in place, nested
              // either way; their hosts stand in for order and chrome checks.
              const hostOf = (el) => {
                for (let r = el.getRootNode(); r.host || (r !== document && r.defaultView?.frameElement); r = el.getRootNode()) el = r.host || r.defaultView.frameElement;
                return el;
              };
              const frameBody = (el) => { try { return tagOf(el) === 'IFRAME' && isVisible(el) && el.contentDocument?.body; } catch (_) { return null; } };
              function* elementsIn(root) {
                const next = [];
                const add = (parent) => { const kids = parent.host ? parent.children : inOrder(parent); for (let i = kids.length - 1; i >= 0; i--) next.push(kids[i]); };
                add(root);
                while (next.length) {
                  const el = next.pop();
                  yield el;
                  add(el);
                  const inner = el.shadowRoot || frameBody(el);
                  if (inner) add(inner);
                }
              }
              const fromStart = (el) => !start || el === start || Boolean(start.compareDocumentPosition(hostOf(el)) & Node.DOCUMENT_POSITION_FOLLOWING);

              const blocks = [];
              const seenText = new Set();
              let totalChars = 0;
              // How far into the page's text this part has come, and where the next one starts once this one is full.
              let position = 0;
              let nextOffset = null;
              const pushText = (raw, maxLen, keepLines = false, fenced = false) => {
                const step = Math.min(maxLen, MAX_CHARS - 10) - 1;
                if (nextOffset !== null) return;
                const redacted = redactText(raw);
                const whole = keepLines ? (fenced ? redacted : redacted.trim()) : clean(redacted);
                if (!whole || seenText.has(whole)) return;
                seenText.add(whole);
                // A long passage reads as several blocks rather than losing its end.
                for (let from = 0; from < whole.length;) {
                  let to = Math.min(whole.length, from + step);
                  if (to < whole.length) { const space = whole.lastIndexOf(keepLines ? '\n' : ' ', to); if (space > from + step / 2) to = space; }
                  const isRest = from > 0;
                  const txt = fenced ? whole.slice(from, to).replace(isRest ? /^\n/ : '', '') : whole.slice(from, to).trim();
                  from = to;
                  if (!txt) continue;
                  const block = fenced ? '```\n' + txt + '\n```' : txt;
                  // A block the last part ended inside is read again, never skipped.
                  if (position + txt.length + 1 > OFFSET) {
                    if (blocks.length >= 300 || totalChars + block.length > MAX_CHARS) {
                      nextOffset = position;
                      if (isRest && blocks.length && !blocks[blocks.length - 1].endsWith('```')) blocks[blocks.length - 1] += '…';
                      return;
                    }
                    blocks.push(block);
                    totalChars += block.length + 1;
                  }
                  position += txt.length + 1;
                }
              };

              // A code editor or a text area reads as one block, in its own lines.
              const pushed = new Set();
              const pushEditor = (el) => {
                if (pushed.has(el) || !isVisible(el) || isSensitiveElement(el) || (el.tagName === 'TEXTAREA' && !el.value.trim())) return;
                const { rows, about, note } = heldBy(el), text = rows.map(([, row]) => row).join('\n');
                pushText((el.tagName === 'TEXTAREA' ? 'Text field' : 'Code editor') + about + (note ? '. ' + note : '') + ':', 400);
                pushed.add(el);
                seenText.delete(text);
                pushText(text, MAX_CHARS, true, true);
              };
              const collectFrom = (root, skipBoilerplate) => {
                if (!root) return;
                for (const el of elementsIn(root)) {
                  if (nextOffset !== null) break;
                  const tag = tagOf(el).toLowerCase(), editor = editorOf(el);
                  if (editor || tag === 'textarea') {
                    if ((!editor || editor === el) && fromStart(el) && (!mainRoot || mainRoot.contains(hostOf(el)))) pushEditor(el);
                    continue;
                  }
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
                    if (code) pushText(code, whole ? MAX_CHARS : 2400, true, !whole);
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
              // The editor a person has in front of them comes first, before what a short excerpt may be cut after, and so do
              // the fields beside the main content.
              const isInFront = (el) => { const r = hostOf(el).getBoundingClientRect(); return isEditorRoot(el) && r.bottom > 0 && r.top < innerHeight && r.width * r.height > innerWidth * innerHeight / 8; };
              for (const el of start ? [] : [...editorsIn(document), ...document.querySelectorAll('textarea')]) {
                if (isInFront(el) || (mainRoot && !mainRoot.contains(hostOf(el)) && (isEditorRoot(el) || !editorOf(el)))) pushEditor(el);
              }
              if (mainRoot) {
                collectFrom(mainRoot, true);
              }
              if (start && position === 0) {
                // The fragment pointed at chrome or a stub (e.g. `#References`): read the page from the top instead.
                start = null;
                if (mainRoot) collectFrom(mainRoot, true);
              }
              if (position < 240) {
                collectFrom(document.body || document.documentElement, false);
              }
              if (position < 600) {
                const leafRoot = mainRoot || document.body || document.documentElement;
                if (leafRoot) {
                  for (const el of leafRoot.querySelectorAll('div, span, strong')) {
                    if (nextOffset !== null || blocks.length >= 160) break;
                    if (el.children.length !== 0 || el.closest('pre') || editorOf(el) || !fromStart(el) || !isVisible(el) || containsSensitiveInput(el)) continue;
                    pushText(el.innerText || el.textContent, 240);
                  }
                }
              }

              const links = [];
              const seenURLs = new Set();
              const linkRoot = mainRoot || document.body || document.documentElement;
              if (linkRoot && OFFSET === 0) {
                for (const a of linkRoot.querySelectorAll('a[*|href]')) {
                  if (links.length >= MAX_LINKS) break;
                  if (!isVisible(a)) continue;
                  if ((mainRoot && inChrome(a)) || !fromStart(a)) continue;
                  const rawHref = rawHrefOf(a);
                  if (!rawHref || rawHref.startsWith('#cite_') || rawHref.startsWith('#')) continue;
                  const href = hrefOf(a) || rawHref;
                  if (/^(javascript|data):$/i.test(String(a.protocol || '')) || /^(javascript|data):/i.test(rawHref) || /^(javascript|data):/i.test(href)) continue;
                  const text = clean(a.innerText || a.textContent);
                  if (!text || text.length < 2 || seenURLs.has(href)) continue;
                  seenURLs.add(href);
                  const safeHref = (isOTPAuth(href) || isOTPAuth(rawHref)) ? '[REDACTED]' : href;
                  links.push({ text: text.slice(0, 100), url: safeHref });
                }
              }

              // What the page says about itself in its head, which no scrolling would show.
              const said = (names) => { for (const name of names) { const text = clean(document.querySelector(`meta[name="${name}" i], meta[property="${name}" i], meta[itemprop="${name}" i]`)?.content); if (text) return redactText(text).slice(0, 500); } return null; };
              const metadata = { description: said(['description', 'og:description']), author: said(['author', 'article:author']),
                published: said(['article:published_time', 'datePublished', 'date']), modified: said(['article:modified_time', 'dateModified']), site: said(['og:site_name']) };

              return {
                title: clean(document.title) || clean(document.querySelector('h1')?.textContent) || '',
                blocks,
                links,
                nextOffset,
                startsAtFragment: Boolean(start) && OFFSET === 0,
                media: OFFSET === 0 ? describeMedia() : [],
                metadata: OFFSET === 0 && Object.values(metadata).some(Boolean) ? metadata : null,
              };
            })()
            """#
            .replacingOccurrences(of: "__OHM_MAX_CHARS__", with: "\(charBudget)")
            .replacingOccurrences(of: "__OHM_MAX_LINKS__", with: "\(linkBudget)")
            .replacingOccurrences(of: "__OHM_OFFSET__", with: "\(max(0, offset))")
            .replacingOccurrences(of: "__OHM_WITH_HIDDEN__", with: includesHidden ? "true" : "false")
            .replacingOccurrences(of: "__OHM_FROM_TOP__", with: fromTop ? "true" : "false")
            .replacingOccurrences(of: "__OHM_VISIBILITY_HELPER__", with: renderedVisibilityJSHelper)
            .replacingOccurrences(of: "__OHM_ORDER_HELPER__", with: placedRowsJSHelper)
            .replacingOccurrences(
                of: "__OHM_EDITORS_HELPER__", with: PageEditors.listJSHelper + PageEditors.heldJSHelper
            )
            .replacingOccurrences(of: "__OHM_SENSITIVE_HELPER__", with: sensitiveElementJSHelper)
            .replacingOccurrences(
                of: "__OHM_MEDIA_HELPER__",
                with: PageMediaScript.mainMediaJSHelper + "\n" + PageMediaScript.summaryJSHelper
            )
            // Last, so nothing the page says in an editor is taken for one of these names.
            .replacingOccurrences(of: "__OHM_EDITORS__", with: editors)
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

    static func encodeJSONString(_ string: String?) -> String {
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
