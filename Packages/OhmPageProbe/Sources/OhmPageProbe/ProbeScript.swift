import CoreGraphics
import Foundation

/// Isolated-world JavaScript generators and Swift decoders for `OhmPageProbe`.
/// Never attaches internal probe state onto DOM nodes and always redacts sensitive fields.
public enum ProbeScript {
    // MARK: - Static Variables

    public static let redactedPlaceholder = "[REDACTED]"
    public static let defaultMaxOutlineChars = 16_000
    public static let hasCaughtFileField = "globalThis.__ohmFileField ? 'yes' : 'no'"

    /// Gives the caught file field the files handed over before it.
    public static let fillCaughtFileField = """
        (() => {
        const field = globalThis.__ohmFileField, data = new DataTransfer();
        for (const f of globalThis.__ohmFiles || []) data.items.add(new File(f.parts, f.name, { type: f.type }));
        globalThis.__ohmFiles = []; globalThis.__ohmFileField = null; field.files = data.files;
        for (const type of ['input', 'change']) field.dispatchEvent(new Event(type, { bubbles: true }));
        return 'ok';
        })()
        """

    /// Shared isolated-world helper identifying password, payment (`cc-*`), OTP, `otpauth://`, and sensitive fields.
    static let sensitiveElementJSHelper = """
        const SENSITIVE_HREF_RE = /^(?:otpauth:|apple-otpauth:|otpauth-migration:|apple-otpauth-migration:)/;
        const isSensitiveHref = (raw) => typeof raw === 'string' && SENSITIVE_HREF_RE.test(raw.trim().toLowerCase());
        const isElementLike = (n) => Boolean(n && n.nodeType === 1);
        const rawHrefOf = (el) => {
        if (!el) return '';
        const attr = typeof el.getAttribute === 'function' ? el.getAttribute('href') : '';
        const xlink = typeof el.getAttributeNS === 'function' ? el.getAttributeNS('http://www.w3.org/1999/xlink', 'href') : '';
        return (attr || xlink || (el.href && typeof el.href.baseVal === 'string' ? el.href.baseVal : '') || '').trim();
        };
        const hrefOf = (el) => {
        if (!el) return '';
        if (typeof el.href === 'string') return el.href;
        const raw = rawHrefOf(el);
        if (!raw) return '';
        try { return new URL(raw, el.baseURI || document.baseURI).href; } catch (_) { return raw; }
        };
        const SENSITIVE_ID_RE = /(password|passcode|passwd|otp|card.?number|card.?num|cvv|cvc|ssn)/i;
        const SENSITIVE_SHORT_RE = /(?:^|[_\\-\\s.])(?:pwd|pin|pass)(?:$|[_\\-\\s.\\d])/i;
        const SENSITIVE_CAMEL_RE = /(?:[a-z](?:Pwd|Pass|Pin)|^(?:[Pp]wd|[Pp]ass|[Pp]in)[A-Z])/;
        const isSensitiveIdentifier = (v) => SENSITIVE_ID_RE.test(v) || SENSITIVE_SHORT_RE.test(v) || SENSITIVE_CAMEL_RE.test(v);
        const isSensitiveElement = (el) => {
        if (!isElementLike(el)) return false;
        if (globalThis.__ohmVaultFilledElements instanceof WeakSet && globalThis.__ohmVaultFilledElements.has(el)) return true;
        if (el.hasAttribute('data-ohm-sensitive') || el.hasAttribute('data-ohm-vault-filled') ||
        (typeof el.closest === 'function' && el.closest('[data-ohm-sensitive], [data-ohm-vault-filled]'))) return true;
        if (isSensitiveHref(el.getAttribute('href')) || isSensitiveHref(hrefOf(el))) return true;
        if (typeof el.closest === 'function') {
        const anchor = el.closest('a[*|href], area[href]');
        if (anchor && (isSensitiveHref(anchor.getAttribute('href')) || isSensitiveHref(hrefOf(anchor)))) return true;
        }
        const tag = el.tagName ? el.tagName.toLowerCase() : '';
        if (tag === 'input' && String(el.getAttribute('type') || el.type || '').toLowerCase() === 'password') return true;
        const acRaw = (el.getAttribute('autocomplete') || '').trim().toLowerCase();
        if (acRaw && acRaw.split(/\\s+/).some((tok) =>
        tok.startsWith('cc-') || tok === 'one-time-code' || tok === 'current-password' || tok === 'new-password')) return true;
        return isSensitiveIdentifier(el.getAttribute('name') || '') || isSensitiveIdentifier(el.id || '');
        };
        """

    /// Ancestor-aware rendered visibility: false for content inside `display:none`, `visibility:hidden`,
    /// or `opacity:0` subtrees, while treating running opacity fade-in animations as visible for background tabs.
    static let renderedVisibilityJSHelper = """
        const isTransparent = (node, style) => {
        if (style.opacity !== '0') return false;
        try {
        return !node.getAnimations().some((a) => {
        const frames = a.effect && typeof a.effect.getKeyframes === 'function' ? a.effect.getKeyframes() : [];
        const last = frames[frames.length - 1];
        return a.playState === 'running' && last && last.opacity !== undefined && parseFloat(last.opacity) > 0;
        });
        } catch (_) { return true; }
        };
        const _ohmStyleCache = new Map(), _ohmVisCache = new WeakMap();
        const styleOf = (el, view) => {
        let st = _ohmStyleCache.get(el);
        if (st === undefined) _ohmStyleCache.set(el, st = (view || el.ownerDocument?.defaultView || window).getComputedStyle(el));
        return st;
        };
        const isRenderedVisible = (el) => {
        if (!el || el.nodeType !== 1) return false;
        const cached = _ohmVisCache.get(el);
        if (cached !== undefined) return cached;
        let ok = true;
        const checkAncestors = (checkHidden) => {
        const view = el.ownerDocument?.defaultView || window;
        for (let cur = el; cur && cur.nodeType === 1; cur = cur.parentElement) {
        const st = styleOf(cur, view);
        if ((checkHidden && (st.display === 'none' || (cur === el && st.visibility === 'hidden'))) || isTransparent(cur, st)) {
        ok = false; break;
        }
        }
        };
        if (typeof el.checkVisibility === 'function') {
        if (!el.checkVisibility({ checkVisibilityCSS: true, visibilityProperty: true })) ok = false;
        else if (!el.checkVisibility({ checkOpacity: true, opacityProperty: true })) checkAncestors(false);
        } else checkAncestors(true);
        _ohmVisCache.set(el, ok);
        return ok;
        };
        """

    /// `inOrder` and `partlyKnown`, for virtualized lists that place rows visually with CSS.
    static let placedRowsJSHelper = """
        const inOrder = (el) => {
        const kids = el.children, last = kids[kids.length - 1];
        if (kids.length < 3 || kids[0].tagName !== last.tagName) return kids;
        if (![kids[0], last].every((k) => styleOf(k).position === 'absolute') && !/reverse$/.test(styleOf(el).flexDirection)) return kids;
        return Array.from(kids, (k) => [k, k.getBoundingClientRect()])
        .sort(([, a], [, b]) => Math.round(a.top) - Math.round(b.top) || a.left - b.left).map(([k]) => k);
        };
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

    static let resolveProbeEntryJSHelper = """
        const frameInsets = (st) => ({
        l: (parseFloat(st.borderLeftWidth) || 0) + (parseFloat(st.paddingLeft) || 0),
        t: (parseFloat(st.borderTopWidth) || 0) + (parseFloat(st.paddingTop) || 0),
        r: (parseFloat(st.borderRightWidth) || 0) + (parseFloat(st.paddingRight) || 0),
        b: (parseFloat(st.borderBottomWidth) || 0) + (parseFloat(st.paddingBottom) || 0)
        });
        const resolveProbeEntry = (map, rawRef) => {
        if (!(map instanceof Map) || typeof rawRef !== 'string' || !rawRef) return null;
        if (map.has(rawRef)) return map.get(rawRef);
        const latestGen = globalThis.__ohmLatestGen;
        if (typeof latestGen !== 'number') return null;
        const m = /^(?:e(\\d+)|f(\\d+)e(\\d+))$/.exec(rawRef);
        return m ? map.get('g' + latestGen + '-f' + (m[2] || '0') + '-e' + (m[1] || m[3])) || null : null;
        };
        const viewportOffsetForFrameChain = (frameChain) => {
        let x = 0, y = 0;
        if (!Array.isArray(frameChain)) return { x, y };
        for (const frameEl of frameChain) {
        if (!frameEl || !frameEl.isConnected) continue;
        const fr = frameEl.getBoundingClientRect(), ins = frameInsets((frameEl.ownerDocument?.defaultView || window).getComputedStyle(frameEl));
        x += fr.left + ins.l; y += fr.top + ins.t;
        }
        return { x, y };
        };
        const originForDocument = (doc, fallbackOrigin) => {
        try {
        const loc = doc?.location || doc?.defaultView?.location || location;
        if (loc.origin && loc.origin !== 'null') return loc.origin;
        return loc.protocol && loc.host ? loc.protocol + '//' + loc.host : (fallbackOrigin || 'null');
        } catch (_) { return fallbackOrigin || 'null'; }
        };
        """

    static let cleanJSHelper = "const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();"

    static let roleJSHelper = """
        const TAG_ROLES = { a: 'link', button: 'button', textarea: 'textbox', option: 'option', img: 'img', nav: 'navigation' };
        const INPUT_ROLES = { submit: 'button', reset: 'button', button: 'button', checkbox: 'checkbox', radio: 'radio', search: 'searchbox', range: 'slider' };
        const inputType = (el) => String(el.getAttribute('type') || el.type || 'text').toLowerCase();
        const roleOf = (el) => {
        const explicit = clean(el.getAttribute('role')).toLowerCase();
        if (explicit) return explicit;
        const tag = el.tagName.toLowerCase();
        if (TAG_ROLES[tag]) return TAG_ROLES[tag];
        if (tag === 'select') return el.multiple ? 'listbox' : 'combobox';
        if (/^h[1-6]$/.test(tag)) return 'heading';
        if (tag === 'input') {
        const t = inputType(el);
        if (t === 'file') return 'file';
        return INPUT_ROLES[t] || 'textbox';
        }
        return el.isContentEditable ? 'textbox' : tag;
        };
        """

    private static let roleAndFingerprintJSHelper = """
        \(roleJSHelper)
        const fileInputFor = (el) => {
        const isFile = (n) => Boolean(n && n.tagName && n.tagName.toLowerCase() === 'input' && inputType(n) === 'file');
        if (isFile(el)) return el;
        const tag = el.tagName.toLowerCase();
        if (tag !== 'label' && tag !== 'button' && (el.getAttribute('role') || '').toLowerCase() !== 'button') return null;
        if (tag === 'label' && isFile(el.control)) return el.control;
        const inner = el.querySelectorAll('input[type="file" i]');
        return inner.length === 1 ? inner[0] : null;
        };
        const reacquireDetached = (entry) => {
        const old = entry.el, doc = old?.ownerDocument, win = doc?.defaultView;
        if (!old || old.isConnected || typeof entry.text !== 'string' || typeof entry.docX !== 'number' || !win) return null;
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
        const type = tag === 'input' ? inputType(el) : '';
        const sibIndex = el.parentElement ? Math.max(0, Array.prototype.indexOf.call(el.parentElement.children, el)) : 0;
        return [tag, role, el.id || '', el.getAttribute('name') || '', type, sibIndex].join('|');
        };
        """

    /// Whether an element's middle shows in the viewport, clear of clipping scrollers and fixed/sticky bars.
    private static let inViewJSHelper = """
        const inView = (el, chain) => {
        const doc = el.ownerDocument || document, win = doc.defaultView || window, r = el.getBoundingClientRect();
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
        const frames = (chain || []).filter(Boolean), frame = frames[frames.length - 1];
        return !frame || inView(frame, frames.slice(0, -1));
        };
        """

    /// Global the compiled snapshot walker is cached under; the source hash keeps a stale walker from running.
    private static let snapshotWalkerName = "__ohmSnapshotWalker_" + fnv1aHex(snapshotWalkerSource)
    /// The snapshot walker. Every piece of per-run state is declared inside it, so a cached walker starts fresh.
    private static let snapshotWalkerSource = """
        (GEN, INTERACTIVE_ONLY, SHOW_HIDDEN, SELECTOR, PREV_TREE, ROOT_REF, FRAME_BASE, ASKED, MAX_CHARS_RAW) => {
        const REDACTED = "[REDACTED]", MAX_CHARS = Math.max(1000, Number(MAX_CHARS_RAW) || 16000);
        const MAX_REFS = 1500, MAX_CONTENT_LINES = 1500, MAX_SUMMARY_LINES = 15, MAX_PRIORITY_SUMMARY = 12, MAX_SAME_PARENT_ROWS = 40;
        if (!(globalThis.__ohmProbeMap instanceof Map)) globalThis.__ohmProbeMap = new Map();
        const map = globalThis.__ohmProbeMap;
        const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();
        const sanitizeAttr = (v) => clean(v).replace(/"/g, '\\\\"');
        const sanitizeId = (v) => clean(v).replace(/[\\s"'#]+/g, '');
        const escQuote = (v) => v.replace(/"/g, '\\\\"');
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
        if (PREV_TREE === null || PREV_TREE === tree) return '';
        const oldLines = PREV_TREE.length ? PREV_TREE.split('\\n') : [], newLines = tree.length ? tree.split('\\n') : [];
        const oldSet = new Set(oldLines), newSet = new Set(newLines), diffLines = [];
        for (const l of oldLines) if (!newSet.has(l)) diffLines.push('- ' + l);
        for (const l of newLines) if (!oldSet.has(l)) diffLines.push('+ ' + l);
        return diffLines.join('\\n');
        };
        const _rectCache = new Map(), _hiddenAttrCache = new Map(), _inControlCache = new Map(), _safeTextCache = new Map(), calendarTables = new Map();
        const rectOf = (el) => { let r = _rectCache.get(el); if (r === undefined) _rectCache.set(el, r = el.getBoundingClientRect()); return r; };
        const underHiddenAttr = (el) => {
        if (!el) return false;
        let v = _hiddenAttrCache.get(el);
        if (v === undefined) _hiddenAttrCache.set(el, v = el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true' || underHiddenAttr(el.parentElement));
        return v;
        };
        const CONTROL_SEL = 'button, a[href], [role="button"], [role="link"]';
        const inControl = (el) => {
        if (!el) return false;
        let v = _inControlCache.get(el);
        if (v === undefined) _inControlCache.set(el, v = el.matches(CONTROL_SEL) || inControl(el.parentElement));
        return v;
        };
        const HEADING_TAG = /^h[1-6]$/;
        const isVisibleEl = (el, win) => {
        if (!isElementLike(el)) return false;
        const tag = el.tagName ? el.tagName.toLowerCase() : '';
        if (SKIP_TAGS.has(tag)) return false;
        if (SHOW_HIDDEN) return true;
        if (el.hidden || el.getAttribute('aria-hidden') === 'true' || underHiddenAttr(el)) return false;
        const style = styleOf(el, win || el.ownerDocument?.defaultView || window);
        if (style.display === 'none' || style.visibility === 'hidden') return false;
        if (tag === 'option' || style.display === 'contents') return true;
        const r = rectOf(el);
        return r.width > 0 || r.height > 0;
        };
        const isScrollableContainer = (el, win) => {
        const tag = el.tagName ? el.tagName.toLowerCase() : '';
        if (tag === 'body' || tag === 'html' || tag === 'select' || tag === 'textarea' || el.scrollHeight <= el.clientHeight + 20) return false;
        try { const ov = (styleOf(el, win || window).overflowY || '').toLowerCase(); return ov === 'auto' || ov === 'scroll'; }
        catch (_) { return false; }
        };
        const STATE_CLASSES = new Set(['selected', 'active', 'current', 'chosen', 'check-in', 'checkin', 'check-out',
        'checkout', 'in-range', 'range-start', 'range-end', 'unavailable', 'sold-out', 'booked', 'today']);
        const isDisabled = (el) => el.matches(':disabled') || Boolean(el.closest('[aria-disabled="true"]'));
        const stateFlagsFor = (el) => {
        const flags = [], add = (f) => { if (!flags.includes(f)) flags.push(f); };
        if (isDisabled(el)) add('disabled');
        if (el.getAttribute('aria-busy') === 'true') add('busy');
        if (el.readOnly && !el.disabled) add('readonly');
        if (el.getAttribute('aria-selected') === 'true') add('selected');
        const pressed = el.getAttribute('aria-pressed');
        if (pressed) add(pressed === 'false' ? 'unpressed' : (pressed === 'mixed' ? 'mixed' : 'pressed'));
        const current = el.getAttribute('aria-current');
        if (current && current !== 'false') add('current');
        const disclosure = el.tagName === 'SUMMARY' && el.parentElement?.tagName === 'DETAILS' ? el.parentElement : null;
        const expanded = el.getAttribute('aria-expanded') ?? (disclosure ? String(disclosure.open) : null);
        if (expanded === 'true' || expanded === 'false') add(expanded === 'true' ? 'expanded' : 'collapsed');
        for (const tok of el.classList || []) {
        const t = tok.toLowerCase().replace(/^is-/, '');
        if (STATE_CLASSES.has(t)) add(t);
        else if (t === 'disabled') add('disabled');
        else if (/(other|outside)-?month|^(prev|next)monthday$/.test(t) || ((t === 'old' || t === 'new') && el.tagName === 'TD')) add('other-month');
        }
        return flags;
        };
        const INTERACTIVE_ANCESTOR = 'a[href], button, label, summary, select, [role="button"], [role="link"], [role="option"], [role="menuitem"], [role="tab"], [role="checkbox"], [role="radio"], [role="switch"]';
        const NATIVE_TARGET_TAGS = new Set(['a', 'button', 'input', 'textarea', 'select', 'option', 'summary']);
        const TARGET_ROLES = new Set(['button', 'link', 'textbox', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'combobox', 'option', 'searchbox', 'treeitem', 'slider', 'spinbutton']);
        const CONTAINER_TAGS = new Set(['body', 'html', 'main', 'section', 'article', 'form']);
        const WEEKDAY = /^(su(n(day)?)?|mo(n(day)?)?|tu(e(s(day)?)?)?|we(d(nesday)?)?|th(u(r(s(day)?)?)?)?|fr(i(day)?)?|sa(t(urday)?)?)\\.?$/i;
        const isCalendarDayCell = (el, tag) => {
        if (tag !== 'td' || !/^\\d{1,2}$/.test(clean(el.textContent))) return false;
        const table = el.closest('table');
        if (!table) return false;
        if (!calendarTables.has(table)) {
        const days = new Set();
        for (const th of table.querySelectorAll('th')) { const t = clean(th.textContent).toLowerCase(); if (WEEKDAY.test(t)) days.add(t.slice(0, 2)); }
        calendarTables.set(table, days.size === 7);
        }
        return calendarTables.get(table);
        };
        const isInteractiveEl = (el, win) => {
        const tag = el.tagName ? el.tagName.toLowerCase() : '';
        if (NATIVE_TARGET_TAGS.has(tag)) {
        if (tag === 'a' && !el.hasAttribute('href') && !el.hasAttributeNS?.('http://www.w3.org/1999/xlink', 'href')) return false;
        if (tag === 'input' && (el.getAttribute('type') || '').toLowerCase() === 'hidden') return false;
        if (tag === 'option' && el.closest('select')) return false;
        return true;
        }
        if (tag === 'label' && el.hasAttribute('for')) {
        const root = (typeof el.getRootNode === 'function' ? el.getRootNode() : el.ownerDocument) || document;
        const target = root.getElementById ? root.getElementById(el.getAttribute('for')) : null;
        if (target && ['input', 'select', 'textarea'].includes((target.tagName || '').toLowerCase())) {
        return ['radio', 'checkbox'].includes(inputType(target)) && !(isRenderedVisible(target) && rectOf(target).width > 0);
        }
        }
        if (el.isContentEditable) { const er = rectOf(el); return !el.parentElement?.isContentEditable && er.width > 0 && er.height > 0; }
        if (TARGET_ROLES.has((el.getAttribute('role') || '').toLowerCase())) return true;
        const ti = el.getAttribute('tabindex');
        if (ti !== null && ti !== '-1') { const tr = rectOf(el); return tr.width > 0 && tr.height > 0; }
        if (el.hasAttribute('onclick') || el.hasAttribute('onmouseover') || el.hasAttribute('onmouseenter') || isScrollableContainer(el, win)) return true;
        if (!CONTAINER_TAGS.has(tag)) {
        try {
        const st = styleOf(el, win || window);
        if (st.pointerEvents === 'none') return false;
        if (isCalendarDayCell(el, tag)) return true;
        const parent = el.parentElement;
        if (st.cursor === 'pointer' && parent && styleOf(parent, win || window).cursor !== 'pointer' && !parent.closest(INTERACTIVE_ANCESTOR)) {
        const r = rectOf(el), vw = (win || window).innerWidth || 1280;
        if (r.width > 0 && r.height > 0 && r.height <= 260 && r.width < vw * 0.92 &&
        !el.querySelector('a[href], button, input, select, textarea, [onclick]')) return true;
        }
        } catch (_) {}
        }
        return false;
        };
        const extractSafeText = (node, win) => {
        if (!node) return '';
        if (node.nodeType === 3) return node.textContent || '';
        if (!isElementLike(node)) return '';
        let text = _safeTextCache.get(node);
        if (text === undefined) {
        const tag = node.tagName ? node.tagName.toLowerCase() : '';
        if (SKIP_TAGS.has(tag) || tag === 'input' || tag === 'textarea' || tag === 'select' || isEditorRoot(node)) text = '';
        else if (isSensitiveElement(node)) text = REDACTED;
        else if (!isVisibleEl(node, win) || (!SHOW_HIDDEN && isTransparent(node, styleOf(node, win || window)))) text = '';
        else {
        let out = '';
        const placed = inOrder(node);
        for (const child of placed === node.children ? node.childNodes : placed) {
        const part = extractSafeText(child, win);
        if (part) out += (out ? ' ' : '') + part;
        }
        text = clean(out);
        }
        _safeTextCache.set(node, text);
        }
        return text;
        };
        const hasDirectText = (el) => { for (const n of el.childNodes) if (n.nodeType === 3 && clean(n.textContent).length > 0) return true; return false; };
        const containsSensitiveDescendant = (el) => Boolean(
        el.querySelector('[type="password"], [data-ohm-vault-filled], [data-ohm-sensitive], [autocomplete*="password"], [autocomplete="one-time-code"]') ||
        Array.from(el.querySelectorAll('*')).some(isSensitiveElement));
        const textOfIds = (el, attr) => {
        const root = el.getRootNode();
        return clean((el.getAttribute(attr) || '').split(/\\s+/).filter(Boolean)
        .map((id) => {
        const ref = (root.getElementById && root.getElementById(id)) || el.ownerDocument.getElementById(id);
        if (!ref || isSensitiveElement(ref) || containsSensitiveDescendant(ref)) return '';
        return ref.textContent || '';
        }).join(' '));
        };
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
        if (stag === 'label') { const t = sib.htmlFor ? lookupById(sib.htmlFor) : null; return t && t !== el && shownField(t) ? '' : text; }
        return (stag === 'legend' || lone) && !sib.querySelector('a[href], button') ? text : '';
        }
        if (!lone || ['form', 'fieldset', 'body', 'td', 'th', 'li', 'dialog'].includes(box.tagName.toLowerCase())) return '';
        }
        return '';
        };
        const ICON_CLASS = /^(?:ql|fa|bi|mdi|icon|glyphicon)-(?!picker|formats|toolbar|active|stroke|fill|even|transparent|solid|regular|light|brands|lg|sm|xs|fw)([a-z][a-z-]*)$/;
        const iconClassName = (el) => {
        for (const n of [el, el.firstElementChild, el.parentElement]) for (const t of n?.classList || []) {
        const m = ICON_CLASS.exec(t); if (m) return m[1].replace(/-/g, ' ');
        }
        return '';
        };
        const contextNameFor = (el, win) => {
        const title = clean(el.getAttribute('title'));
        if (title) return title;
        const inner = el.querySelector('[aria-label], img[alt]:not([alt=""]), [title], svg title');
        const innerName = inner ? clean(inner.getAttribute('aria-label') || inner.getAttribute('alt') || inner.getAttribute('title') || inner.textContent) : '';
        if (innerName) return innerName.slice(0, 80);
        const icon = iconClassName(el);
        if (icon) return icon;
        const cell = el.closest('td, th');
        if (cell) { const head = cell.closest('table')?.tHead?.rows[0]?.cells[cell.cellIndex]; return head && head !== cell ? extractSafeText(head, win).slice(0, 60) : ''; }
        const around = el.parentElement ? extractSafeText(el.parentElement, win) : '';
        return around.length <= 60 ? around : '';
        };
        const labelFor = (el, doc, win) => {
        const ownerDoc = doc || el.ownerDocument || document, ownerWin = win || ownerDoc.defaultView || window;
        const rootNode = (typeof el.getRootNode === 'function' ? el.getRootNode() : ownerDoc) || ownerDoc;
        const lookupById = (id) => (rootNode && typeof rootNode.getElementById === 'function' ? rootNode.getElementById(id) : null) || ownerDoc.getElementById(id);
        const cssEscape = ownerWin.CSS?.escape || CSS.escape;
        const aria = clean(el.getAttribute('aria-label')) || textOfIds(el, 'aria-labelledby');
        if (aria) return aria;
        const tag = el.tagName.toLowerCase();
        if (el.id) {
        const forSel = 'label[for="' + cssEscape(el.id) + '"]';
        const lbl = (rootNode && typeof rootNode.querySelector === 'function' ? rootNode.querySelector(forSel) : null) || ownerDoc.querySelector(forSel);
        if (lbl) { const t = clean(lbl.textContent); if (t) return t; }
        }
        const wrap = typeof el.closest === 'function' ? el.closest('label') : null;
        if (wrap && (tag === 'input' || tag === 'select' || tag === 'textarea')) {
        const clone = wrap.cloneNode(true);
        clone.querySelectorAll('input, select, textarea').forEach((n) => n.remove());
        const t = clean(clone.textContent);
        if (t) return t;
        }
        if (tag === 'input') {
        const t = inputType(el);
        if (t === 'submit' || t === 'button' || t === 'reset') return clean(el.value) || clean(el.getAttribute('placeholder')) || t;
        }
        const textField = el.isContentEditable || ['textbox', 'searchbox'].includes(clean(el.getAttribute('role')).toLowerCase());
        if (tag === 'input' || tag === 'textarea' || tag === 'select' || textField) {
        const choice = tag === 'input' && ['checkbox', 'radio'].includes((el.getAttribute('type') || '').toLowerCase());
        return (choice ? '' : fieldCaptionFor(el, lookupById, ownerWin)) ||
        clean(el.getAttribute('placeholder')) || clean(el.getAttribute('aria-placeholder')) ||
        clean((el.isContentEditable && !el.hasAttribute('data-placeholder') ? el.querySelector('[data-placeholder]') : el)?.getAttribute('data-placeholder')) ||
        clean(el.getAttribute('name')) || clean(el.id) || contextNameFor(el, ownerWin);
        }
        if (tag === 'img') return clean(el.getAttribute('alt'));
        const own = clean(el.getAttribute('role')).toLowerCase() === 'treeitem'
        ? clean(Array.from(el.childNodes, (n) => n.nodeType === 1 && n.getAttribute('role') === 'group' ? '' : extractSafeText(n, ownerWin)).join(' '))
        : extractSafeText(el, ownerWin);
        if (own) return own.slice(0, 120);
        const role = clean(el.getAttribute('role')).toLowerCase();
        const holdsSecret = () => el.querySelector('[type="password"], [data-ohm-vault-filled], [autocomplete*="password"], [autocomplete="one-time-code"]') ||
        Array.from(el.querySelectorAll('*')).some(isSensitiveElement);
        if (!isSensitiveElement(el) && (tag === 'button' || tag === 'a' || role === 'button' || role === 'link' || role === 'menuitem' || role === 'tab') && !holdsSecret()) {
        const visibleText = clean(el.innerText);
        if (visibleText) return visibleText.slice(0, 120);
        }
        return contextNameFor(el, ownerWin);
        };
        const formatContentLine = (el, txt, kindOverride) => {
        const tag = el.tagName.toLowerCase(), explicitRole = clean(el.getAttribute('role')).toLowerCase();
        const kind = kindOverride || ((HEADING_TAG.test(tag) || explicitRole === 'heading') ? 'heading'
        : ((explicitRole === 'status' || explicitRole === 'alert') ? explicitRole : (el.hasAttribute('aria-live') ? 'status' : tag)));
        const cleanId = sanitizeId(el.id);
        return kind + (cleanId ? '#' + cleanId : '') + ' "' + escQuote(txt) + '"';
        };
        const dataItems = new Set();
        const isDataItem = (el, tag, role) => !inControl(el) && ((tag === 'tr' || role === 'row')
        ? !el.querySelector('tr, [role="row"]')
        : (tag === 'li' || role === 'listitem') && !el.querySelector('li, [role="listitem"]'));
        const LINK_LIKE = 'a[href], button, [role="button"], [role="link"], [role="menuitem"], [role="tab"]';
        const onlyControlText = (el, win) => {
        for (const n of el.childNodes) {
        if (n.nodeType === 3) { if (clean(n.textContent)) return false; }
        else if (isElementLike(n) && !n.matches(LINK_LIKE) && extractSafeText(n, win) && !onlyControlText(n, win)) return false;
        }
        return true;
        };
        const inDataItem = (el) => { if (!dataItems.size) return false; for (let p = el.parentElement; p; p = p.parentElement) if (dataItems.has(p)) return true; return false; };
        const NON_CONTENT_TAGS = new Set(['html', 'body', 'input', 'textarea', 'select', 'option', 'button', 'a', 'iframe']);
        const TEXT_BLOCK_TAGS = new Set(['p', 'strong', 'b', 'em', 'li', 'td', 'th', 'dt', 'dd', 'blockquote', 'figcaption', 'pre']);
        const SUMMARY_HINT = /(status|price|total|subtotal|summary|count|result|message|error|alert|notice|badge|cart|heading|title)/i;
        const shouldEmitContentEl = (el, summaryMode) => {
        const tag = el.tagName.toLowerCase();
        if (SKIP_TAGS.has(tag) || NON_CONTENT_TAGS.has(tag) || inControl(el) || (summaryMode && el.isContentEditable)) return false;
        const explicitRole = clean(el.getAttribute('role')).toLowerCase();
        if (HEADING_TAG.test(tag) || explicitRole === 'heading' || explicitRole === 'status' || explicitRole === 'alert' || el.hasAttribute('aria-live')) return true;
        const isLeaf = el.children.length === 0;
        if (TEXT_BLOCK_TAGS.has(tag)) return isLeaf || !summaryMode || hasDirectText(el);
        if (el.id && (isLeaf || hasDirectText(el))) return true;
        return (tag === 'div' || tag === 'span' || tag === 'section') && isLeaf &&
        (!summaryMode || SUMMARY_HINT.test((el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '')));
        };
        let startRoot = null, startDoc = document, startWin = window, startFrameID = FRAME_BASE, startFrameChain = [], startOffset = { x: 0, y: 0 }, scopeEl = null;
        if (ROOT_REF !== null) {
        const scoped = resolveProbeEntry(map, ROOT_REF);
        if (!scoped?.el?.isConnected || (Array.isArray(scoped.frameChain) && !scoped.frameChain.every((f) => f && f.isConnected))) {
        return { error: 'Ref not found or expired: ' + ROOT_REF + '; earlier refs still work' };
        }
        scopeEl = scoped.el; startDoc = scopeEl.ownerDocument || document; startWin = startDoc.defaultView || window;
        startFrameID = typeof scoped.frameID === 'number' ? scoped.frameID : 0;
        startFrameChain = Array.isArray(scoped.frameChain) ? scoped.frameChain : [];
        startOffset = viewportOffsetForFrameChain(startFrameChain);
        }
        if (SELECTOR) {
        try { startRoot = scopeEl?.matches?.(SELECTOR) ? scopeEl : (scopeEl || document).querySelector(SELECTOR); startRoot = editorOf(startRoot) || startRoot; }
        catch (_) { return { error: 'Invalid CSS selector: ' + SELECTOR }; }
        if (!startRoot) return { error: 'No element matches selector ' + SELECTOR + (scopeEl ? ' inside ' + ROOT_REF : '') + '; earlier refs still work' };
        } else startRoot = scopeEl || document.body || document.documentElement;
        const SCOPED = ROOT_REF !== null && typeof globalThis.__ohmLatestGen === 'number';
        const REF_GEN = SCOPED ? globalThis.__ohmLatestGen : GEN;
        const knownRefs = new Map(), knownFrames = new Map(), nextIndexByFrame = new Map();
        let nextFrameID = startFrameID;
        if (SCOPED) {
        for (const [key, entry] of map) {
        const m = typeof key === 'string' ? /^g(\\d+)-f(\\d+)-e(\\d+)$/.exec(key) : null;
        if (!m || Number(m[1]) !== REF_GEN) continue;
        const frameID = Number(m[2]), idx = Number(m[3]);
        if (entry?.el) knownRefs.set(entry.el, { frameID, idx });
        const chain = entry?.frameChain;
        if (frameID > 0 && Array.isArray(chain) && chain.length) knownFrames.set(chain[chain.length - 1], frameID);
        nextIndexByFrame.set(frameID, Math.max(nextIndexByFrame.get(frameID) || 0, idx));
        nextFrameID = Math.max(nextFrameID, frameID);
        }
        } else { map.clear(); globalThis.__ohmLatestGen = GEN; }
        const entries = [], summaryEntries = [], prioritySummaryLines = [], summaryLines = [], seenTexts = new Set(), summaryEls = [], controlRows = new Set(), hinted = new Set();
        const seenRowsByParent = new WeakMap(), tierBytes = [0, 0, 0, 0, 0];
        const omitted = { rows: 0, controls: 0, links: 0, headings: 0, text: 0, items: 0 };
        let contentLineCount = 0, refCount = 0, busyLines = 0, partLines = 0, orderSeq = 0, truncated = false, omittedChars = 0;
        const recordEntry = (tier, kind, line, extraLines, refObj, mapEntry, isSummary = false) => {
        const extraCost = extraLines ? extraLines.reduce((s, l) => s + l.length + 1, 0) : 0;
        const cost = line.length + 1 + extraCost;
        const entry = { order: orderSeq++, tier, kind, line, extraLines, refObj, mapEntry, cost, isSummary };
        if (isSummary) summaryEntries.push(entry); else entries.push(entry);
        tierBytes[tier] += cost;
        return entry;
        };
        const recordMeta = (line) => recordEntry(0, 'meta', line, null, null, null, false);
        const hintOnce = (key, text) => { if (!hinted.has(key)) { hinted.add(key); recordMeta('# ' + key + ': ' + text); } };
        const roughInView = (r, win, ox, oy) => {
        const vw = win.innerWidth || 0, vh = win.innerHeight || 0;
        if (vw <= 0 || vh <= 0 || (r.width <= 0 && r.height <= 0)) return false;
        const x = r.x + ox, y = r.y + oy;
        return y + r.height >= 0 && y <= vh && x + r.width >= 0 && x <= vw;
        };
        const FORM_ROLES = new Set(['textbox', 'searchbox', 'combobox', 'listbox', 'checkbox', 'radio', 'switch', 'slider', 'spinbutton', 'file', 'editor']);
        const PRIORITY_ROW_SEL = 'textarea, select, [contenteditable="true"], input[type="text"], input[type="email"], input[type="search"], input[type="number"], input[type="password"], input[type="url"], input[type="tel"], button[type="submit"], h1, h2, h3, [role="alert"], [role="status"], .monaco-editor, .cm-editor, .CodeMirror, .ace_editor';
        const isRepeatedRowEl = (el, tag, explicitRole) => (tag === 'tr' || explicitRole === 'row' || tag === 'li' || explicitRole === 'listitem') && !el.closest('thead');
        const rowSkipCandidate = (el, tag, explicitRole, win, ox, oy) => {
        if (!isRepeatedRowEl(el, tag, explicitRole) || !el.parentElement) return false;
        const count = (seenRowsByParent.get(el.parentElement) || 0) + 1;
        seenRowsByParent.set(el.parentElement, count);
        const highBytes = tierBytes[0] + tierBytes[1] + tierBytes[2];
        const cap = highBytes >= MAX_CHARS ? 20 : MAX_SAME_PARENT_ROWS;
        if (count <= cap) return false;
        if (roughInView(rectOf(el), win, ox, oy)) return false;
        if (el.querySelector(PRIORITY_ROW_SEL)) return false;
        return true;
        };
        const chosen = SELECTOR && ROOT_REF === null ? startRoot : null;
        const cut = (text) => text.length > 120 ? text.slice(0, 120) + '… (' + (text.length - 120) + ' more characters)' : text;
        const STATUS_WORD = /^(results?|success[a-z]*|confirm[a-z]*|submitted|thank[a-z]*|errors?|alerts?|status|toasts?|banners?|notices?|messages?|total|subtotal|grandtotal|balance|due)$/;
        const isPriorityStatusEl = (el) => {
        const explicitRole = clean(el.getAttribute('role')).toLowerCase();
        if (explicitRole === 'alert' || explicitRole === 'status' || el.hasAttribute('aria-live')) return true;
        if ((el.tagName ? el.tagName.toLowerCase() : '') === 'output') return true;
        const cls = typeof el.className === 'string' ? el.className : '';
        if (!el.id && !cls) return false;
        const hint = ((el.id || '') + ' ' + cls).replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase();
        return hint.split(/[^a-z]+/).some((w) => STATUS_WORD.test(w)) && !el.querySelector('input, select, textarea');
        };
        const walkDocument = (rootEl, frameID, doc, win, offsetX, offsetY, frameChain) => {
        if (!rootEl) return;
        const docOrigin = originForDocument(doc, topOriginStr);
        const visit = (el, parentTransparent) => {
        if (!isElementLike(el)) return;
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
        let childDoc = null, childWin = null;
        try {
        childDoc = el.contentDocument; childWin = el.contentWindow;
        if (childDoc && childWin) { void childDoc.documentElement; void childWin.location.href; }
        } catch (_) { childDoc = null; childWin = null; }
        const childRoot = childDoc ? (childDoc.body || childDoc.documentElement) : null;
        if (childDoc && childWin && childRoot) {
        const ir = rectOf(el), ins = frameInsets(styleOf(el, win));
        walkDocument(childRoot, knownFrames.get(el) ?? ++nextFrameID, childDoc, childWin, offsetX + ir.left + ins.l, offsetY + ir.top + ins.t, [...frameChain, el]);
        }
        }
        return;
        }
        const explicitRole = clean(el.getAttribute('role')).toLowerCase();
        if (!SHOW_HIDDEN && rowSkipCandidate(el, tag, explicitRole, win, offsetX, offsetY)) {
        omitted.rows += 1;
        omittedChars += 90;
        truncated = true;
        return;
        }
        if (isVisibleEl(el, win)) {
        const r = rectOf(el);
        const inViewport = roughInView(r, win, offsetX, offsetY);
        const scrollableBox = isScrollableContainer(el, win), isEditor = isEditorRoot(el);
        const interactive = isEditor || el === chosen || isInteractiveEl(el, win);
        const part = isEditor ? '' : partlyKnown(el);
        if (part && partLines++ < 5) recordMeta('# only ' + part + ' are known; scroll it for others');
        if (tag === 'canvas' && styleOf(el, win).pointerEvents !== 'none' && r.width * r.height > win.innerWidth * win.innerHeight / 4) {
        hintOnce('canvas', 'the page draws part of itself, which this outline has no text of; browser_screenshot shows it');
        }
        const isHeading = HEADING_TAG.test(tag) || explicitRole === 'heading';
        const budgetFullHigh = tierBytes[0] + tierBytes[1] + tierBytes[2] >= MAX_CHARS;
        let emitAsRef = interactive;
        if (!interactive && !transparent) {
        const sensitiveNonInteractive = isSensitiveElement(el);
        if (INTERACTIVE_ONLY && tag === 'tr' && refCount < MAX_REFS && !el.closest('thead') &&
        !el.querySelector('tr') && el.querySelector('a[href], button, input, select, textarea')) {
        if (!inViewport && budgetFullHigh) { omitted.rows += 1; omittedChars += 70; truncated = true; }
        else {
        const txt = sensitiveNonInteractive ? REDACTED : extractSafeText(el, win).slice(0, 80);
        if (txt) { controlRows.add(el); recordEntry(inViewport ? 2 : 4, 'rows', 'row "' + escQuote(txt) + '"', null, null, null); }
        }
        } else if (INTERACTIVE_ONLY) {
        const isPriority = isPriorityStatusEl(el);
        if (((isPriority && prioritySummaryLines.length < MAX_PRIORITY_SUMMARY) ||
        (summaryLines.length < MAX_SUMMARY_LINES && shouldEmitContentEl(el, true))) &&
        !(controlRows.size && controlRows.has(el.closest('tr')))) {
        const txt = sensitiveNonInteractive ? REDACTED : extractSafeText(el, win).slice(0, 180);
        if (txt && !seenTexts.has(txt) && !summaryEls.some(([s, t]) => s.contains(el) && t.includes(txt))) {
        seenTexts.add(txt); summaryEls.push([el, txt]);
        const line = formatContentLine(el, txt);
        if (isPriority && prioritySummaryLines.length < MAX_PRIORITY_SUMMARY) {
        prioritySummaryLines.push(line);
        recordEntry(0, 'text', line, null, null, null, true);
        } else if (summaryLines.length < MAX_SUMMARY_LINES) {
        summaryLines.push(line);
        recordEntry(inViewport ? 2 : 4, 'text', line, null, null, null, true);
        }
        }
        }
        } else if (tag === 'img' && clean(el.getAttribute('alt')).length > 0 && refCount < MAX_REFS) {
        emitAsRef = true;
        } else if (!isHeading && inDataItem(el)) {
        } else if (isDataItem(el, tag, explicitRole)) {
        dataItems.add(el);
        const isRow = tag === 'tr' || explicitRole === 'row';
        if (!inViewport && (contentLineCount >= MAX_CONTENT_LINES || budgetFullHigh)) {
        omitted[isRow ? 'rows' : 'items'] += 1; omittedChars += 90; truncated = true;
        } else {
        const cells = isRow ? Array.from(inOrder(el)) : [];
        const txt = sensitiveNonInteractive ? REDACTED : (cells.length > 1 ? cells.map((c) => extractSafeText(c, win)).join(' | ') : extractSafeText(el, win)).slice(0, 400);
        if (txt.replace(/[\\s|]/g, '') && (isRow || (!seenTexts.has(txt) && !onlyControlText(el, win)))) {
        seenTexts.add(txt);
        contentLineCount += 1;
        recordEntry(inViewport ? 2 : 4, isRow ? 'rows' : 'items', formatContentLine(el, txt, isRow ? 'row' : 'listitem'), null, null, null);
        }
        }
        } else if (shouldEmitContentEl(el, false)) {
        if (!isHeading && !inViewport && (contentLineCount >= MAX_CONTENT_LINES || budgetFullHigh)) {
        omitted.text += 1; omittedChars += 80; truncated = true;
        } else {
        const txt = sensitiveNonInteractive ? REDACTED : extractSafeText(el, win).slice(0, 200);
        if (txt && !seenTexts.has(txt)) {
        seenTexts.add(txt);
        if (isHeading && refCount < MAX_REFS) emitAsRef = true;
        else { contentLineCount += 1; recordEntry(inViewport ? 2 : 4, 'text', formatContentLine(el, txt), null, null, null); }
        }
        }
        }
        }
        if (emitAsRef) {
        const typeLower = tag === 'input' ? inputType(el) : '';
        const plainScroller = scrollableBox && roleOf(el) === tag && !el.isContentEditable;
        const proxied = tag === 'label' && el.control && ['radio', 'checkbox'].includes((el.control.type || '').toLowerCase()) ? el.control : null;
        const stateEl = proxied || el, choiceType = proxied ? proxied.type.toLowerCase() : typeLower;
        const role = isEditor ? 'editor' : plainScroller ? 'scrollbox' : roleOf(stateEl);
        const submitLike = (tag === 'button' && !!el.form && (el.getAttribute('type') || 'submit').toLowerCase() === 'submit') ||
        (tag === 'input' && (typeLower === 'submit' || typeLower === 'image'));
        const inTableCell = (role === 'checkbox' || role === 'radio') && Boolean(el.closest('td, th'));
        const isFormControl = !inTableCell && (FORM_ROLES.has(role) || submitLike || (role === 'button' && Boolean(el.form)));
        const isStrongControl = isEditor || isFormControl || (role === 'button' && /^(save|submit|apply|send|delete|remove|post|place|confirm|checkout|next|continue|compose|export|archive|reply|approve|merge|search)\\b/i.test(clean(el.textContent || el.getAttribute('aria-label') || '')));
        const tier = isEditor ? 0 : (inViewport && (isStrongControl || role === 'heading' || role === 'link' || role === 'button' || role === 'checkbox' || role === 'radio')) ? 0 : isStrongControl ? 1 : (role === 'heading' || inViewport) ? 2 : 3;
        const omitKind = role === 'heading' ? 'headings' : (isFormControl || role === 'button' ? 'controls' : 'links');
        if (tier >= 3 && (budgetFullHigh || refCount >= MAX_REFS)) {
        omitted[omitKind] += 1; omittedChars += 70; truncated = true;
        } else if (refCount >= MAX_REFS && tier >= 2) {
        omitted[omitKind] += 1; omittedChars += 70; truncated = true;
        } else {
        refCount += 1;
        const known = knownRefs.get(el), idx = known?.frameID === frameID ? known.idx : (nextIndexByFrame.get(frameID) || 0) + 1;
        if (idx > (nextIndexByFrame.get(frameID) || 0)) nextIndexByFrame.set(frameID, idx);
        const shortRef = frameID === 0 ? ('e' + idx) : ('f' + frameID + 'e' + idx);
        const raw = 'g' + REF_GEN + '-f' + frameID + '-e' + idx;
        const rawHref = tag === 'a' ? (hrefOf(el) || null) : null;
        const sensitive = isSensitiveElement(el) || isSensitiveHref(rawHref);
        const rawHrefTrimmed = rawHref ? clean(rawHref) : null;
        const href = (rawHrefTrimmed && sensitive) ? REDACTED : ((rawHrefTrimmed && /^(?:javascript:|#$)/i.test(rawHrefTrimmed)) ? null : rawHrefTrimmed);
        const name = sensitive
        ? (clean(el.getAttribute('aria-label')) || clean(el.getAttribute('placeholder')) || clean(el.getAttribute('name')) || (tag === 'a' ? 'Sensitive link' : 'Password'))
        : isEditor ? (clean(el.getAttribute('aria-label')) || clean(el.id) || 'Code editor')
        : plainScroller ? (clean(el.getAttribute('aria-label')) || clean(el.id) || extractSafeText(el, win).slice(0, 40))
        : labelFor(el, doc, win);
        const absRect = { x: r.x + offsetX, y: r.y + offsetY, width: r.width, height: r.height };
        const ariaRange = tag !== 'input' && ['slider', 'spinbutton'].includes(role) && el.hasAttribute('aria-valuenow');
        const held = !sensitive && (isEditor || (tag === 'textarea' && /\\n/.test(el.value))) ? heldBy(el) : null;
        const editable = !isDisabled(el) && !el.readOnly && !held?.locked && (isEditor || ariaRange || tag === 'textarea' || el.isContentEditable ||
        (tag === 'input' && !['button', 'submit', 'reset', 'checkbox', 'radio', 'hidden', 'file', 'image'].includes(typeLower)));
        let val = null;
        if (sensitive) { if (typeof el.value !== 'string' || el.value) val = REDACTED; }
        else if (held) {}
        else if (tag === 'select' && el.multiple) { const picked = Array.from(el.selectedOptions, (o) => clean(o.textContent)).join(', '); if (picked) val = picked.slice(0, 120); }
        else if ((typeLower === 'checkbox' || typeLower === 'radio') && (el.value === 'on' || el.value === name)) {}
        else if (tag === 'input' || tag === 'textarea' || tag === 'select') { const rawVal = el.value ?? ''; if (rawVal.length > 0) val = cut(String(rawVal)); }
        else if (el.isContentEditable) { const rawVal = extractSafeText(el, win); if (rawVal.length > 0) val = cut(rawVal); }
        else if (ariaRange) { const now = clean(el.getAttribute('aria-valuenow')), text = clean(el.getAttribute('aria-valuetext')); val = (text && text !== now ? now + ' (' + text + ')' : now).slice(0, 120); }
        const actions = [];
        if (interactive) actions.push('click', 'focus', 'hover');
        if (scrollableBox) actions.push('scroll');
        if (editable) actions.push('type');
        if (tag === 'select') actions.push('select');
        const ownsHiddenFileInput = !(tag === 'input' && typeLower === 'file') && Boolean(fileInputFor(el));
        if ((tag === 'input' && typeLower === 'file') || ownsHiddenFileInput) actions.push('upload');
        const fp = fingerprintFor(el, roleOf(el));
        const mapEntry = { el, fingerprint: fp, origin: docOrigin, frameID, frameChain, text: clean(el.textContent).slice(0, 160), docX: r.x + win.scrollX, docY: r.y + win.scrollY };
        const refObj = { raw, generation: REF_GEN, frameID, elementIndex: idx, role, name, tag, rect: absRect, fingerprint: fp, origin: docOrigin, isSensitive: sensitive, isEditable: editable, isSubmitLike: submitLike, actions };
        if (href != null) refObj.href = href;
        if (val != null) refObj.value = val;
        let line = '[' + shortRef + '] ' + role + (name ? ' "' + escQuote(name) + '"' : '');
        if (stateEl.required || el.getAttribute('aria-required') === 'true') line += ' required';
        let userInvalid = false;
        try { userInvalid = stateEl.matches(':user-invalid'); } catch (_) {}
        if (stateEl.getAttribute('aria-invalid') === 'true' || userInvalid) {
        const why = sensitive ? '' : (textOfIds(stateEl, 'aria-errormessage') || clean(stateEl.validationMessage) || textOfIds(stateEl, 'aria-describedby'));
        line += ' invalid' + (why ? '="' + escQuote(why.slice(0, 100)) + '"' : '');
        }
        if ((tag === 'input' || proxied) && (choiceType === 'checkbox' || choiceType === 'radio')) line += stateEl.checked ? ' checked' : ' unchecked';
        else if (el.hasAttribute('aria-checked')) line += ({ true: ' checked', mixed: ' mixed' })[el.getAttribute('aria-checked')] || ' unchecked';
        const states = stateFlagsFor(el);
        if (states.length) line += ' ' + states.join(' ');
        if (val !== null) line += ' value="' + sanitizeAttr(val) + '"';
        if (tag === 'input' && ['date', 'time', 'datetime-local', 'month', 'week'].includes(typeLower)) line += ' type=' + typeLower;
        if (tag === 'input' && ['range', 'number', 'date', 'time', 'datetime-local', 'month', 'week'].includes(typeLower)) {
        const mn = sanitizeAttr(el.getAttribute('min')), mx = sanitizeAttr(el.getAttribute('max'));
        if (mn !== '') line += ' min=' + mn;
        if (mx !== '') line += ' max=' + mx;
        }
        if (ariaRange) for (const [k, a] of [['min', 'aria-valuemin'], ['max', 'aria-valuemax']]) { const av = sanitizeAttr(el.getAttribute(a)); if (av) line += ' ' + k + '=' + av; }
        if (tag === 'select' && el.multiple) line += ' multiple';
        if (el.isContentEditable) line += ' richtext';
        if (tag === 'select' && el.options && el.options.length > 0) {
        const opts = [];
        for (let oi = 0; oi < el.options.length && opts.length < 8; oi++) {
        const opt = el.options[oi], ot = clean(opt.textContent || opt.label || opt.value);
        if (ot && (opt.value || oi > 0)) opts.push(ot.slice(0, 40));
        }
        if (opts.length > 0) line += ' options=' + JSON.stringify(opts);
        }
        if (ownsHiddenFileInput) line += ' upload';
        if (href) line += ' href="' + escQuote(href) + '"';
        if (role === 'treeitem' && el.hasAttribute('aria-expanded')) hintOnce('tree', 'press ArrowRight on a collapsed treeitem to expand it, ArrowLeft to collapse (clicking one may only select or navigate)');
        if (ariaRange && editable) hintOnce(role, 'type a number into it to set its value');
        const extraLines = [];
        if (held) for (const [number, text] of held.rows) extraLines.push(String(number).padStart(4) + '| ' + text);
        if (held?.note) extraLines.push('# ' + held.note);
        recordEntry(tier, omitKind, line + (held?.about || '') + (held?.locked && !states.includes('readonly') ? ' readonly' : ''), extraLines.length ? extraLines : null, refObj, mapEntry);
        }
        } else if (el.getAttribute('aria-busy') === 'true' && !transparent && busyLines++ < 3) {
        const label = clean(el.getAttribute('aria-label')) || textOfIds(el, 'aria-labelledby'), busyId = sanitizeId(el.id);
        recordMeta('# busy ' + (explicitRole || tag) + (busyId ? '#' + busyId : '') + (label ? ' "' + escQuote(label.slice(0, 60)) + '"' : '') + ': still loading; wait before acting on it');
        }
        }
        if (isEditorRoot(el)) {
        for (const n of el.querySelectorAll('.find-widget, .suggest-widget, .zone-widget, .cm-panel, .CodeMirror-dialog, .ace_search')) visit(n, transparent);
        return;
        }
        if (el.shadowRoot) for (const sc of el.shadowRoot.children) visit(sc, transparent);
        for (const child of inOrder(el)) visit(child, transparent);
        };
        visit(rootEl, false);
        };
        const hitIn = (box, x, y) => { const hit = document.elementFromPoint(x, y); return Boolean(hit && box.contains(hit)); };
        const shownBox = (n) => { const r = n.getBoundingClientRect(); return r.width > 0 && r.height > 0 && isRenderedVisible(n); };
        const MODAL_TARGETS = 'a[href], button, input:not([type="hidden"]), select, textarea, summary, [role="button"], [role="link"], [tabindex]:not([tabindex="-1"]), [contenteditable="true"]';
        const usableModal = (m) => shownBox(m) && !m.closest('[inert], [aria-hidden="true"]') && Array.from(m.querySelectorAll(MODAL_TARGETS)).some(shownBox);
        const isBackdrop = (n) => {
        for (; n && n !== document.body && n !== document.documentElement; n = n.parentElement) {
        if (styleOf(n, window).position !== 'fixed') continue;
        const b = n.getBoundingClientRect();
        return b.width >= innerWidth * 0.9 && b.height >= innerHeight * 0.9;
        }
        return false;
        };
        const onTop = (n) => {
        const r = n.getBoundingClientRect(), x0 = Math.max(r.left, 0), x1 = Math.min(r.right, innerWidth), y0 = Math.max(r.top, 0), y1 = Math.min(r.bottom, innerHeight);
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
        const modal = nativeModal || qsa('[aria-modal="true"]:is([role="dialog"], [role="alertdialog"], dialog)').filter((m) => usableModal(m) && blocksPage(m)).pop();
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
        recordMeta('# modal' + (name ? ' "' + escQuote(name.slice(0, 80)) + '"' : '') + ' open: the page behind it is blocked; close or finish it first');
        }
        }
        for (const root of walkRoots) walkDocument(root, startFrameID, startDoc, startWin, startOffset.x, startOffset.y, startFrameChain);
        const allEntries = [...summaryEntries, ...entries];
        const totalAll = allEntries.reduce((s, e) => s + e.cost, 0) + (summaryEntries.length ? 10 : 0);
        const noteReserve = (truncated || totalAll > MAX_CHARS) ? 180 : 0;
        const limit = Math.max(400, MAX_CHARS - noteReserve);
        let used = summaryEntries.length ? 10 : 0;
        const kept = new Set();
        const byTier = [[], [], [], [], []];
        for (const e of allEntries) byTier[e.tier].push(e);
        for (let t = 0; t <= 4; t++) {
        for (const e of byTier[t]) {
        if (e.cost <= limit - used) {
        kept.add(e);
        used += e.cost;
        } else if (e.tier === 0 && e.extraLines && e.extraLines.length && used + e.line.length + 120 < limit) {
        const room = limit - used - e.line.length - 80;
        const keptExtra = [];
        let extraUsed = 0;
        for (const l of e.extraLines) {
        if (extraUsed + l.length + 1 > room) break;
        keptExtra.push(l); extraUsed += l.length + 1;
        }
        keptExtra.push('# editor lines cut to fit; browser_evaluate with world "page" can read the rest');
        e.extraLines = keptExtra;
        kept.add(e);
        used += e.line.length + 1 + extraUsed;
        truncated = true;
        omittedChars += e.cost - (e.line.length + 1 + extraUsed);
        } else {
        if (e.kind !== 'meta') omitted[e.kind] = (omitted[e.kind] || 0) + 1;
        omittedChars += e.cost;
        truncated = true;
        }
        }
        }
        const finalSummary = [
        ...summaryEntries.filter((e) => kept.has(e) && e.tier === 0),
        ...summaryEntries.filter((e) => kept.has(e) && e.tier !== 0)
        ];
        const finalBody = entries.filter((e) => kept.has(e)).sort((a, b) => a.order - b.order);
        const refs = [];
        const treeLines = [];
        if (finalSummary.length) {
        treeLines.push('# summary');
        for (const e of finalSummary) treeLines.push(e.line);
        }
        for (const e of finalBody) {
        treeLines.push(e.line);
        if (e.extraLines) for (const xl of e.extraLines) treeLines.push(xl);
        if (e.refObj && e.mapEntry) {
        refs.push(e.refObj);
        map.set(e.refObj.raw, e.mapEntry);
        }
        }
        if (truncated) {
        const parts = [];
        if (omitted.rows) parts.push(omitted.rows + (omitted.rows === 1 ? ' row' : ' rows'));
        if (omitted.controls) parts.push(omitted.controls + (omitted.controls === 1 ? ' control' : ' controls'));
        if (omitted.headings) parts.push(omitted.headings + (omitted.headings === 1 ? ' heading' : ' headings'));
        if (omitted.links) parts.push(omitted.links + (omitted.links === 1 ? ' link' : ' links'));
        if (omitted.items) parts.push(omitted.items + (omitted.items === 1 ? ' list item' : ' list items'));
        if (omitted.text) parts.push(omitted.text + (omitted.text === 1 ? ' text line' : ' text lines'));
        const summary = parts.length ? parts.join(', ') : 'additional lines';
        treeLines.push('# omitted ' + summary + '; scroll to reveal more, pass selector or rootRef to narrow, or use browser_read for full text');
        }
        const tree = treeLines.join('\\n');
        return { generation: REF_GEN, url: location.href || '', title: clean(document.title), origin: topOriginStr, tree, diff: computeDiff(tree), refs, truncated };
        }
        """

    private static let actRunnerName = "__ohmActRunner_" + fnv1aHex(actRunnerSource)
    private static let actRunnerSource = """
        async (REF, ACTION, EXPECTED_ORIGIN, PREPARE_ONLY) => {
        const REDACTED = "[REDACTED]";
        const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();
        const emit = (node, win, ...events) => { for (const type of events) node.dispatchEvent(new win.Event(type, { bubbles: true })); };
        \(sensitiveElementJSHelper)
        \(resolveProbeEntryJSHelper)
        const map = globalThis.__ohmProbeMap, entry = resolveProbeEntry(map, REF);
        if (!entry) return { succeeded: false, error: 'Ref not found or expired: ' + REF };
        \(roleAndFingerprintJSHelper)
        \(PageEditors.listJSHelper)
        const chainValid = !Array.isArray(entry.frameChain) || entry.frameChain.every((f) => f && f.isConnected);
        if (chainValid && entry.el && !entry.el.isConnected) { const twin = reacquireDetached(entry); if (twin) entry.el = twin; }
        const listed = entry.el;
        if (!listed || !listed.isConnected || !chainValid) return { succeeded: false, error: 'Element is disconnected from DOM' };
        const topOrigin = originForDocument(document, 'null'), elOrigin = originForDocument(listed.ownerDocument, topOrigin);
        if (EXPECTED_ORIGIN !== null && topOrigin !== EXPECTED_ORIGIN) return { succeeded: false, error: 'Origin mismatch: expected ' + EXPECTED_ORIGIN + ', got ' + topOrigin };
        if (entry.origin && entry.origin !== elOrigin) return { succeeded: false, error: 'Ref origin changed since snapshot' };
        const fp = fingerprintFor(listed, roleOf(listed));
        const moved = (entry.fingerprint || '').replace(/\\|\\d+$/, '') === fp.replace(/\\|\\d+$/, '') && entry.text === clean(listed.textContent).slice(0, 160);
        if (entry.fingerprint && entry.fingerprint !== fp && !moved && !REF.includes('-p')) return { succeeded: false, error: 'Element fingerprint mutated since snapshot' };
        const isTextField = (node) => {
        const t = (node.tagName || '').toLowerCase();
        return t === 'textarea' || (t === 'input' && !['button', 'submit', 'reset', 'checkbox', 'radio', 'file', 'image', 'range', 'color', 'hidden'].includes(inputType(node)));
        };
        const takesText = (n) => isEditorRoot(n) || n.isContentEditable || /^(input|textarea)$/i.test(n.tagName) || (['slider', 'spinbutton'].includes(roleOf(n)) && n.hasAttribute('aria-valuenow'));
        const isShownField = (n) => (isTextField(n) || (n.isContentEditable && !n.parentElement?.isContentEditable)) && n.getClientRects().length > 0 &&
        (typeof n.checkVisibility !== 'function' || n.checkVisibility({ visibilityProperty: true }));
        const fieldInside = (node) => {
        const isLabel = node.tagName.toLowerCase() === 'label';
        if (takesText(node) || (!isLabel && !['textbox', 'searchbox', 'combobox'].includes(roleOf(node)))) return null;
        if (isLabel && node.control && (isTextField(node.control) || inputType(node.control) === 'range')) return node.control;
        const fields = Array.from(node.querySelectorAll('input, textarea, [contenteditable]')).filter(isShownField);
        return fields.length === 1 ? fields[0] : null;
        };
        const el = (ACTION.kind === 'type' && fieldInside(listed)) || listed;
        const tag = el.tagName.toLowerCase(), role = roleOf(el);
        \(inViewJSHelper)
        if (!ACTION.at && !inView(el, entry.frameChain)) {
        for (const f of entry.frameChain || []) f?.scrollIntoView?.({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
        el.scrollIntoView?.({ block: 'center', inline: 'center', behavior: 'instant' });
        }
        const r = el.getBoundingClientRect(), off = viewportOffsetForFrameChain(entry.frameChain);
        const rectObj = ACTION.at ? { x: ACTION.at.x, y: ACTION.at.y, width: 0, height: 0 } : { x: r.x + off.x, y: r.y + off.y, width: r.width, height: r.height };
        const elWin = el.ownerDocument?.defaultView || window;
        const spot = ACTION.at ? { x: ACTION.at.x - off.x, y: ACTION.at.y - off.y } : { x: r.left + r.width / 2, y: r.top + r.height / 2 };
        const GATE = { click: 'aria', drag: 'native', select: 'aria', upload: 'aria', type: 'write', focus: 'native', press: 'native' }[ACTION.kind];
        const holdsSecret = () => isSensitiveElement(el) || Array.from(el.querySelectorAll('*')).some(isSensitiveElement);
        const label = () => role + ' "' + (holdsSecret() ? REDACTED : clean(el.getAttribute('aria-label') || el.innerText || el.getAttribute('name') || el.id).slice(0, 60).replace(/"/g, '\\\\"')) + '"';
        const notEditable = () => ({ succeeded: false, error: tag === 'select' ? 'Element is a <select>; use action "select"' : 'Element is not editable: ' + label(), rect: rectObj });
        // The outline lists a secret field as one, and typing into it is accounted for by that ref alone.
        if (el !== listed && isSensitiveElement(el) && !isSensitiveElement(listed)) return { ...notEditable(), error: 'Element is not editable: ' + label() + '; use the ref of the field inside it' };
        if (GATE) {
        const target = ACTION.kind === 'upload' ? (fileInputFor(el) || el) : el;
        const reason = target.matches(':disabled') ? (target.disabled ? 'disabled' : 'inside a disabled fieldset') : (GATE !== 'native' && el.closest('[aria-disabled="true"]')) ? 'aria-disabled' : null;
        if (reason) return { succeeded: false, error: 'Element is disabled: ' + label() + ' (' + reason + ')', rect: rectObj };
        if (GATE === 'write' && el.readOnly === true) return { succeeded: false, error: 'Element is read-only: ' + label(), rect: rectObj };
        if (ACTION.kind === 'click' && typeof el.checkVisibility === 'function' && !el.checkVisibility({ visibilityProperty: true })) {
        return { succeeded: false, error: 'Element is no longer shown (hidden or closed), so it cannot be clicked: ' + label() + '; take a fresh snapshot', rect: rectObj };
        }
        }
        const applySelectValue = (selectEl, rawWanted, win) => {
        const wanted = rawWanted == null ? '' : String(rawWanted), lower = wanted.trim().toLowerCase(), opts = Array.from(selectEl.options || []);
        const pick = (w, l) => opts.find((o) => o.value === w) || opts.find((o) => String(o.value || '').toLowerCase() === l)
        || opts.find((o) => clean(o.textContent).toLowerCase() === l) || (l ? opts.find((o) => clean(o.textContent).toLowerCase().includes(l)) : null);
        const matched = pick(wanted, lower);
        if (selectEl.multiple) {
        (matched ? [matched] : wanted.split(',').map((w) => pick(w.trim(), w.trim().toLowerCase()))).forEach((o) => { if (o) o.selected = true; });
        } else if (matched) { selectEl.value = matched.value; matched.selected = true; }
        else selectEl.value = wanted;
        emit(selectEl, win, 'input', 'change');
        };
        const applyFileUpload = (target, actionObj, win) => {
        const fileEl = fileInputFor(target);
        if (!fileEl) return { succeeded: false, error: 'Element is not an <input type="file"> or a label/button for one', rect: rectObj };
        const dt = new win.DataTransfer();
        for (const f of globalThis.__ohmFiles || []) dt.items.add(new win.File(f.parts, f.name, { type: f.type }));
        globalThis.__ohmFiles = []; fileEl.files = dt.files;
        emit(fileEl, win, 'input', 'change');
        return { succeeded: true, rect: rectObj, navigatedURL: location.href };
        };
        const applyScrollAction = (target, dx, dy, win) => {
        const doc = win.document, scrollable = (ov) => /^(auto|scroll|overlay)$/.test(ov);
        const canScroll = (n) => {
        const yRoom = dy !== 0 && n.scrollHeight > n.clientHeight + 4, xRoom = dx !== 0 && n.scrollWidth > n.clientWidth + 4;
        if (!yRoom && !xRoom) return false;
        const st = win.getComputedStyle(n);
        return (yRoom && scrollable(st.overflowY)) || (xRoom && scrollable(st.overflowX));
        };
        let t = null;
        for (let cur = target; cur && cur !== doc.body && cur !== doc.documentElement && !t; cur = cur.parentElement) if (canScroll(cur)) t = cur;
        if (!t && target.scrollHeight > target.clientHeight + 4) t = target;
        const page = doc.scrollingElement || doc.documentElement;
        const pageMoves = (d, axis, size, view) => d !== 0 && size > view + 4 && ![doc.documentElement, doc.body].some((n) => n && /hidden|clip/.test(win.getComputedStyle(n)['overflow' + axis]));
        if (!t && !pageMoves(dy, 'Y', page.scrollHeight, win.innerHeight) && !pageMoves(dx, 'X', page.scrollWidth, win.innerWidth)) {
        const queue = doc.body ? [doc.body] : [];
        let best = 0;
        for (let i = 0; i < queue.length && i < 200; i += 1) {
        const n = queue[i];
        if (n !== doc.body && canScroll(n)) {
        const r = n.getBoundingClientRect();
        const area = Math.max(0, Math.min(r.right, win.innerWidth) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, win.innerHeight) - Math.max(r.top, 0));
        if (area > best) { best = area; t = n; }
        }
        for (let c = n.firstElementChild; c && queue.length < 200; c = c.nextElementSibling) queue.push(c);
        }
        }
        if (t) {
        if (dy >= 99999) t.scrollTop = t.scrollHeight;
        else if (dy <= -99999) t.scrollTop = 0;
        else t.scrollTop += dy;
        if (dx) t.scrollLeft += dx;
        } else if (dy >= 99999) win.scrollTo(0, (doc.documentElement || doc.body).scrollHeight);
        else if (dy <= -99999) win.scrollTo(0, 0);
        else win.scrollBy(dx, dy);
        };
        const pointerSender = (win, extra) => (type, target, at, buttons, more) => {
        const isPointer = type.startsWith('pointer');
        if (isPointer && typeof win.PointerEvent !== 'function') return true;
        const Kind = isPointer ? win.PointerEvent : win.MouseEvent;
        return target.dispatchEvent(new Kind(type, Object.assign({ bubbles: true, cancelable: true, composed: true, view: win,
        clientX: at.x, clientY: at.y, screenX: at.x, screenY: at.y, buttons }, isPointer ? { pointerId: 1, isPrimary: true, pointerType: 'mouse', pressure: buttons ? 0.5 : 0 } : {}, extra, more)));
        };
        const applyHoverAction = (target, win) => {
        const b = target.getBoundingClientRect(), at = { x: b.left + b.width / 2, y: b.top + b.height / 2 };
        const send = pointerSender(win, { button: 0 }), nonBubble = { bubbles: false, cancelable: false };
        for (const type of ['pointerover', 'pointerenter', 'pointermove', 'mouseover', 'mouseenter', 'mousemove']) {
        send(type, target, at, 0, type.endsWith('enter') ? nonBubble : undefined);
        }
        };
        const activeIn = (doc) => {
        let a = doc.activeElement;
        while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
        return a && a !== doc.body ? a : null;
        };
        const focusWithEvents = (target, win) => {
        if (!target || typeof target.focus !== 'function') return;
        const doc = target.ownerDocument || document, prev = activeIn(doc);
        if (prev === target) return;
        const seen = new Set(), watch = [[target, 'focus'], [target, 'focusin']];
        if (prev) watch.push([prev, 'blur'], [prev, 'focusout']);
        const marks = watch.map(([node, type]) => {
        const mark = () => seen.add(type); node.addEventListener(type, mark, true); return () => node.removeEventListener(type, mark, true);
        });
        try { target.focus({ preventScroll: true }); } catch (_) {}
        marks.forEach((unmark) => unmark());
        if (activeIn(doc) !== target) return;
        const send = (node, type, bubbles, related) => { if (!seen.has(type)) node.dispatchEvent(new win.FocusEvent(type, { bubbles, relatedTarget: related })); };
        if (prev) { send(prev, 'blur', false, target); send(prev, 'focusout', true, target); }
        send(target, 'focus', false, prev); send(target, 'focusin', true, prev);
        };
        const editRichText = (host, win, text, clearFirst) => {
        const doc = host.ownerDocument, sel = win.getSelection();
        const select = (all) => {
        const range = doc.createRange(); range.selectNodeContents(host);
        if (!all) range.collapse(false);
        sel.removeAllRanges(); sel.addRange(range); return range;
        };
        const step = (inputType, data) => {
        const range = select(!data), before = host.textContent;
        let fired = null;
        const spy = (e) => { fired = e; };
        win.addEventListener('beforeinput', spy, true);
        try { doc.execCommand(data ? 'insertText' : 'delete', false, data); } catch (_) {}
        win.removeEventListener('beforeinput', spy, true);
        if (fired?.defaultPrevented || (data ? host.textContent !== before : !host.textContent)) return;
        const InputEvt = win.InputEvent || win.Event;
        if (!host.dispatchEvent(new InputEvt('beforeinput', { bubbles: true, cancelable: true, inputType, data }))) return;
        if (data) { const node = doc.createTextNode(data); range.insertNode(node); sel.collapse(node, data.length); }
        else host.replaceChildren();
        host.dispatchEvent(new InputEvt('input', { bubbles: true, inputType, data }));
        };
        focusWithEvents(host, win); select(false);
        if (clearFirst && host.textContent) step('deleteContentBackward', null);
        if (text) step('insertText', text);
        };
        const realisticClick = (target, win, at, button, count) => {
        const send = pointerSender(win, { button }), held = button === 2 ? 2 : 1;
        for (const type of ['pointerover', 'mouseover', 'pointermove', 'mousemove']) send(type, target, at, 0, { button: 0 });
        for (let detail = 1; detail <= count; detail++) {
        send('pointerdown', target, at, held);
        if (send('mousedown', target, at, held, { detail })) focusWithEvents(target, win);
        send('pointerup', target, at, 0); send('mouseup', target, at, 0, { detail });
        if (button === 2) send('contextmenu', target, at, 0, { detail });
        else if (ACTION.at || detail > 1) send('click', target, at, 0, { detail });
        else target.click();
        }
        if (count === 2) send('dblclick', target, at, 0, { detail: 2 });
        };
        const dragTo = async (target, win, from, to) => {
        const doc = target.ownerDocument, tick = () => new Promise((done) => setTimeout(done, 16));
        const under = (p) => {
        let n = doc.elementFromPoint(p.x, p.y);
        while (n?.shadowRoot?.elementFromPoint(p.x, p.y) && n.shadowRoot.elementFromPoint(p.x, p.y) !== n) n = n.shadowRoot.elementFromPoint(p.x, p.y);
        return n || doc.documentElement;
        };
        const send = pointerSender(win, { button: 0 }), at = (i) => ({ x: from.x + (to.x - from.x) * i / 12, y: from.y + (to.y - from.y) * i / 12 });
        const source = target.closest?.('[draggable="true"]') || (target.matches?.('a[href], img') ? target : null);
        send('pointerover', target, from, 0); send('pointermove', target, from, 0); send('mousemove', target, from, 0);
        send('pointerdown', target, from, 1); send('mousedown', target, from, 1, { detail: 1 });
        if (source && source.draggable) {
        const data = new win.DataTransfer();
        const drag = (type, node, p) => node.dispatchEvent(new win.DragEvent(type, { bubbles: true, cancelable: true, composed: true, view: win, clientX: p.x, clientY: p.y, dataTransfer: data }));
        if (drag('dragstart', source, from)) {
        let over = null, accepted = false;
        for (let i = 1; i <= 12; i++) {
        const p = at(i), node = under(p); drag('drag', source, p);
        if (node !== over) { if (over) drag('dragleave', over, p); drag('dragenter', node, p); over = node; }
        accepted = !drag('dragover', node, p); await tick();
        }
        if (accepted) drag('drop', over, to);
        drag('dragend', source, to);
        return accepted ? null : 'nothing there takes what was dragged';
        }
        }
        for (let i = 1; i <= 12; i++) {
        const p = at(i), node = target.hasPointerCapture?.(1) ? target : under(p);
        send('pointermove', node, p, 1); send('mousemove', node, p, 1); await tick();
        }
        const end = target.hasPointerCapture?.(1) ? target : under(to);
        send('pointerup', end, to, 0); send('mouseup', end, to, 0, { detail: 1 });
        return null;
        };
        const KEY_ALIASES = { enter: 'Enter', return: 'Enter', tab: 'Tab', escape: 'Escape', esc: 'Escape', space: ' ', spacebar: ' ',
        backspace: 'Backspace', delete: 'Delete', del: 'Delete', home: 'Home', end: 'End', pageup: 'PageUp', pagedown: 'PageDown',
        arrowleft: 'ArrowLeft', left: 'ArrowLeft', arrowright: 'ArrowRight', right: 'ArrowRight', arrowup: 'ArrowUp', up: 'ArrowUp', arrowdown: 'ArrowDown', down: 'ArrowDown' };
        const KEY_CODES = { Enter: 13, Tab: 9, Escape: 27, ' ': 32, Backspace: 8, Delete: 46, Home: 36, End: 35,
        PageUp: 33, PageDown: 34, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40 };
        const DATE_FORMATS = { date: 'YYYY-MM-DD', time: 'HH:MM (24h)', 'datetime-local': 'YYYY-MM-DDTHH:MM', month: 'YYYY-MM' };
        const coerceDateLike = (kind, raw) => {
        const pad = (n) => String(n).padStart(2, '0'), trimmed = raw.trim();
        const d = /^(\\d{1,2})[\\/.-](\\d{1,2})[\\/.-](\\d{4})/.exec(trimmed), t = /(\\d{1,2}):(\\d{2})(?::\\d{2})?\\s*([ap])?\\.?m?\\.?$/i.exec(trimmed);
        const date = d ? d[3] + '-' + pad(d[1]) + '-' + pad(d[2]) : '';
        const time = t ? pad((+t[1] % (t[3] ? 12 : 24)) + (/p/i.test(t[3] || '') ? 12 : 0)) + ':' + t[2] : '';
        return { date, time, 'datetime-local': date && time ? date + 'T' + time : '', month: date.slice(0, 7) }[kind] || '';
        };
        const nextFocusable = (from, backwards) => {
        const doc = from.ownerDocument || document;
        const all = Array.from(doc.querySelectorAll('a[href], button, input, select, textarea, [tabindex], [contenteditable="true"]'))
        .filter((n) => !n.disabled && n.getAttribute('tabindex') !== '-1' && n.getClientRects().length > 0);
        return all[(all.indexOf(from) + (backwards ? -1 : 1) + all.length) % all.length] || null;
        };
        const pressKeys = (target, spec, win) => {
        const doc = target.ownerDocument || document;
        if (activeIn(doc) !== target) {
        focusWithEvents(target, win);
        if (isTextField(target) && typeof target.setSelectionRange === 'function') try { target.setSelectionRange(target.value.length, target.value.length); } catch (_) {}
        }
        for (const token of String(spec || '').trim().split(/\\s+/).filter(Boolean)) {
        const parts = token.length > 1 ? token.split('+') : [token], rawKey = parts.pop() || '+';
        const mods = parts.map((m) => m.toLowerCase()), key = KEY_ALIASES[rawKey.toLowerCase()] || rawKey, printable = key.length === 1;
        const keyCode = KEY_CODES[key] || (printable ? key.toUpperCase().charCodeAt(0) : 0);
        const code = printable ? (/[a-z]/i.test(key) ? 'Key' + key.toUpperCase() : (/[0-9]/.test(key) ? 'Digit' + key : (key === ' ' ? 'Space' : ''))) : key;
        const init = { key, code, keyCode, which: keyCode, bubbles: true, cancelable: true, composed: true, view: win,
        ctrlKey: mods.includes('ctrl') || mods.includes('control'), shiftKey: mods.includes('shift'),
        altKey: mods.includes('alt') || mods.includes('option'), metaKey: mods.includes('meta') || mods.includes('cmd') || mods.includes('command') };
        const node = activeIn(doc) || target, valueBefore = isTextField(node) ? node.value : null;
        let submitted = false;
        const onSubmit = () => { submitted = true; };
        if (node.form) node.form.addEventListener('submit', onSubmit, true);
        let proceed = node.dispatchEvent(new win.KeyboardEvent('keydown', init));
        if (proceed && (printable || key === 'Enter') && !init.ctrlKey && !init.metaKey) {
        const charCode = key === 'Enter' ? 13 : key.charCodeAt(0);
        proceed = node.dispatchEvent(new win.KeyboardEvent('keypress', Object.assign({}, init, { charCode, keyCode: charCode, which: charCode })));
        }
        if (node.form) node.form.removeEventListener('submit', onSubmit, true);
        if (proceed && !(submitted || (valueBefore !== null && node.value !== valueBefore))) {
        const ntag = (node.tagName || '').toLowerCase();
        if (key === 'Tab') { const next = nextFocusable(node, init.shiftKey); if (next) focusWithEvents(next, win); }
        else if (key === 'Enter' && ntag === 'input' && isTextField(node) && node.form) { if (typeof node.form.requestSubmit === 'function') node.form.requestSubmit(); else node.form.submit(); }
        else if ((key === 'Enter' && (ntag === 'button' || ntag === 'a' || (node.getAttribute('role') || '') === 'button')) ||
        (key === ' ' && (ntag === 'button' || (ntag === 'input' && !isTextField(node))))) node.click();
        else if (isTextField(node) && (printable || key === 'Backspace') && !init.ctrlKey && !init.metaKey) {
        const start = node.selectionStart ?? node.value.length, end = node.selectionEnd ?? start;
        if (printable) node.setRangeText(key, start, end, 'end');
        else if (start !== end) node.setRangeText('', start, end, 'end');
        else if (start > 0) node.setRangeText('', start - 1, start, 'end');
        node.dispatchEvent(new (win.InputEvent || win.Event)('input', { bubbles: true, data: printable ? key : null, inputType: printable ? 'insertText' : 'deleteContentBackward' }));
        }
        }
        node.dispatchEvent(new win.KeyboardEvent('keyup', init));
        }
        };
        const stepAriaRange = (target, raw, win) => {
        const now = () => parseFloat(target.getAttribute('aria-valuenow'));
        const lo = parseFloat(target.getAttribute('aria-valuemin')), hi = parseFloat(target.getAttribute('aria-valuemax')), want = parseFloat(raw);
        const span = Number.isFinite(lo) && Number.isFinite(hi) ? ' (' + lo + '-' + hi + ')' : '';
        if (!Number.isFinite(want)) return 'needs a number' + span + ', got "' + raw + '"';
        if (want < lo || want > hi) return 'value ' + want + ' is outside' + span;
        let keys = null;
        for (let i = 0; i < 2000 && now() !== want; i++) {
        const before = now(), up = want > before;
        for (const k of keys ? [keys[up ? 0 : 1]] : (up ? ['ArrowUp', 'ArrowRight'] : ['ArrowDown', 'ArrowLeft'])) {
        pressKeys(target, k, win);
        if (now() !== before) { if (!keys) keys = k === 'ArrowUp' || k === 'ArrowDown' ? ['ArrowUp', 'ArrowDown'] : ['ArrowRight', 'ArrowLeft']; break; }
        }
        if (now() === before) return 'did not respond to arrow keys at ' + before + '; try press';
        if ((now() > want) === up && now() !== want) return 'steps past ' + want + '; it is now ' + now();
        }
        return null;
        };
        const isEditor = isEditorRoot(el);
        const field = isEditor ? el.querySelector('.cm-content, .native-edit-context, textarea, [contenteditable="true"]') || el : el;
        if (isEditor && ['type', 'press', 'focus'].includes(ACTION.kind)) focusWithEvents(field, elWin);
        if (isEditor && ACTION.kind === 'type' && PREPARE_ONLY) {
        return { succeeded: true, rect: rectObj, navigatedURL: location.href, editor: editorsIn(document).indexOf(el) };
        }
        if (isEditor && ACTION.kind === 'type') {
        if (ACTION.clearFirst) pressKeys(field, 'Meta+a', elWin);
        const data = new elWin.DataTransfer();
        data.setData('text/plain', ACTION.text);
        field.dispatchEvent(new elWin.ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        const ASKED = [];
        \(PageEditors.heldJSHelper)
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
        if (PREPARE_ONLY && ACTION.kind === 'press') { pressKeys(field, ACTION.keys, elWin); return { succeeded: true, rect: rectObj, navigatedURL: location.href }; }
        if (PREPARE_ONLY) {
        let focusedField = null;
        if (ACTION.kind === 'type') {
        // Focus that stays in another field would send the text there, so only a field this one hands focus to counts.
        const handsOver = !takesText(el) && !ACTION.at && tag !== 'iframe', focusedHere = () => activeIn(el.ownerDocument);
        if (handsOver && focusedHere() !== el) focusedHere()?.blur?.();
        if (el.isContentEditable) editRichText(el, elWin, '', ACTION.clearFirst);
        else { focusWithEvents(el, elWin); if (ACTION.clearFirst && isTextField(el)) { el.value = ''; emit(el, elWin, 'input'); } }
        const active = activeIn(document);
        focusedField = !active ? 'none' : active.isContentEditable ? 'contenteditable' : active.tagName === 'IFRAME' ? 'iframe'
        : active.tagName === 'INPUT' ? (active.type || 'text').toLowerCase() : active.tagName === 'TEXTAREA' ? 'textarea' : 'none';
        if (handsOver && !(focusedHere() && (takesText(focusedHere()) || focusedHere().tagName === 'IFRAME'))) return notEditable();
        } else if (ACTION.kind === 'focus') focusWithEvents(field, elWin);
        else if (ACTION.kind === 'select') { if (tag !== 'select') return { succeeded: false, error: 'Element is not a <select>', rect: rectObj }; applySelectValue(el, ACTION.value, elWin); }
        else if (ACTION.kind === 'upload') return applyFileUpload(el, ACTION, elWin);
        else if (ACTION.kind === 'scroll') applyScrollAction(el, ACTION.deltaX || 0, ACTION.deltaY || 0, elWin);
        return { succeeded: true, rect: rectObj, navigatedURL: location.href, focusedField };
        }
        switch (ACTION.kind) {
        case 'click': realisticClick(el, elWin, spot, ACTION.button, ACTION.count); break;
        case 'type': {
        focusWithEvents(el, elWin);
        const text = ACTION.text || '';
        if (tag === 'input' || tag === 'textarea') {
        const proto = tag === 'input' ? elWin.HTMLInputElement.prototype : elWin.HTMLTextAreaElement.prototype;
        const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set, kind = tag === 'input' ? (el.type || '').toLowerCase() : '';
        const set = (v) => { if (setter) setter.call(el, v); else el.value = v; };
        if (kind === 'range') {
        const n = parseFloat(text);
        if (!Number.isFinite(n)) return { succeeded: false, error: 'input type=range needs a number' + (el.min || el.max ? ' (' + (el.min || '0') + '-' + (el.max || '100') + ')' : '') + ', got "' + text + '"', rect: rectObj };
        set(String(n)); emit(el, elWin, 'input', 'change'); break;
        }
        const next = ACTION.clearFirst ? text : ((el.value || '') + text);
        set(next);
        if (next && !el.value && DATE_FORMATS[kind]) {
        set(coerceDateLike(kind, next));
        if (!el.value) return { succeeded: false, error: 'input type=' + kind + ' rejected "' + next + '"; use ' + DATE_FORMATS[kind], rect: rectObj };
        }
        emit(el, elWin, 'input');
        const lastKey = next ? next.slice(-1) : 'Backspace';
        el.dispatchEvent(new elWin.KeyboardEvent('keyup', { key: lastKey, bubbles: true, cancelable: true, view: elWin, keyCode: KEY_CODES[lastKey] || lastKey.toUpperCase().charCodeAt(0) }));
        emit(el, elWin, 'change');
        } else if (el.isContentEditable) editRichText(el, elWin, text, ACTION.clearFirst);
        else if (['slider', 'spinbutton'].includes(role) && el.hasAttribute('aria-valuenow')) {
        const err = stepAriaRange(el, text, elWin); if (err) return { succeeded: false, error: role + ' ' + err, rect: rectObj };
        } else return notEditable();
        break;
        }
        case 'drag': {
        let to = { x: ACTION.toX - off.x, y: ACTION.toY - off.y };
        if (ACTION.toRef) {
        const end = resolveProbeEntry(map, ACTION.toRef);
        if (!end?.el?.isConnected) return { succeeded: false, error: 'Ref not found or expired: ' + ACTION.toRef };
        const b = end.el.getBoundingClientRect(); to = { x: b.left + b.width / 2, y: b.top + b.height / 2 };
        }
        const err = await dragTo(el, elWin, spot, to); if (err) return { succeeded: false, error: err, rect: rectObj };
        break;
        }
        case 'select': if (tag !== 'select') return { succeeded: false, error: 'Element is not a <select>', rect: rectObj }; applySelectValue(el, ACTION.value, elWin); break;
        case 'upload': return applyFileUpload(el, ACTION, elWin);
        case 'scroll': applyScrollAction(el, ACTION.deltaX || 0, ACTION.deltaY || 0, elWin); break;
        case 'focus': focusWithEvents(field, elWin); break;
        case 'hover': applyHoverAction(el, elWin); break;
        case 'press': pressKeys(field, ACTION.keys, elWin); break;
        default: return { succeeded: false, error: 'Unsupported action kind', rect: rectObj };
        }
        return { succeeded: true, rect: rectObj, navigatedURL: location.href };
        }
        """

    private static let readableRunnerName = "__ohmReadableRunner_" + fnv1aHex(readableRunnerSource)
    private static let readableRunnerSource = #"""
        (MAX_CHARS, MAX_LINKS, OFFSET, WITH_HIDDEN, FROM_TOP, ASKED) => {
        const clean = (s) => (s ?? '').replace(/\s+/g, ' ').trim();
        const SKIP_CONTAINER = 'script, style, noscript, template, [aria-hidden="true"], [hidden]';
        const BOILERPLATE = 'nav, footer, aside, [role="navigation"], [role="banner"], [role="contentinfo"], .navbox, .reflist, .mw-editsection, .vector-sidebar, .vector-toc, .sidebar, .sphinxsidebar, .cookie-banner';
        const UNIT = 'h1, h2, h3, h4, h5, h6, p, li, tr, pre, dt, dd, blockquote, figcaption, [role="status"], [role="alert"], [aria-live]';
        const NOISE = 'button, sup.reference, a.headerlink, a.pilcrow, a.anchor, .doc-anchor';
        const PHRASING = /^(A|ABBR|B|BR|CITE|CODE|DATA|DFN|EM|FONT|I|IMG|KBD|MARK|Q|S|SAMP|SMALL|SPAN|STRONG|SUB|SUP|SVG|TIME|U|VAR|WBR)$/;
        const tagOf = (el) => (el.localName || el.tagName || '').toUpperCase();
        \#(renderedVisibilityJSHelper)
        \#(PageMediaScript.mainMediaJSHelper)
        \#(PageMediaScript.summaryJSHelper)
        \#(placedRowsJSHelper)
        \#(PageEditors.listJSHelper)
        \#(PageEditors.heldJSHelper)
        \#(sensitiveElementJSHelper)
        const isVisible = (el) => Boolean(el) && (WITH_HIDDEN ? !el.closest('script, style, noscript, template') : !el.closest(SKIP_CONTAINER) && isRenderedVisible(el));
        const containsSensitiveInput = (el) => Boolean(
        el.matches('input, textarea, select, [data-ohm-sensitive], [data-ohm-vault-filled]') ||
        el.closest('[data-ohm-sensitive], [data-ohm-vault-filled]') ||
        el.querySelector('input[type="password"], input[autocomplete*="cc-"], input[autocomplete*="one-time"], [data-ohm-vault-filled]'));
        const OTPAUTH_RE = /(?:apple-)?otpauth(?:-migration)?:\/\/[^\s"'<>]+/gi;
        const redactText = (s) => String(s || '').replace(OTPAUTH_RE, '[REDACTED]');
        const DECORATIVE_ALT_RE = /^(?:(?:site|company|brand|user|profile|default|decorative|header|footer|app|page|channel|author|loading|spinner)\s+)*(?:icon|logo|avatar|loading|spinner|advertisement|ad|spacer|pixel|tracking|blank|empty|placeholder|divider|separator|bullet|thumbnail|image|img|photo|picture|arrow|close|menu|search)(?:\s*(?:image|icon|logo|\d+))?$/i;
        const FILENAME_ALT_RE = /\.(?:png|jpe?g|gif|svg|webp|bmp|ico|avif|tiff?)(?:[?#]\S*)?$/i;
        const containsToken = (haystack, needle) => {
        const h = clean(haystack).replace(/^(?:#{1,6}\s+|-\s+)/, '');
        if (!h || !needle) return false;
        if (h.toLowerCase() === needle.toLowerCase()) return true;
        return new RegExp('(?:^|[^a-z0-9\\p{L}\\p{N}])' + needle.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '(?:$|[^a-z0-9\\p{L}\\p{N}])', 'iu').test(h);
        };
        const meaningfulMediaLabel = (el) => {
        if (!el || el.nodeType !== 1) return '';
        const tag = tagOf(el).toLowerCase(), role = (el.getAttribute('role') || '').trim().toLowerCase();
        if ((tag !== 'img' && tag !== 'svg') || role === 'presentation' || role === 'none' || el.closest(NOISE) || el.closest('[data-ohm-sensitive]')) return '';
        if (tag === 'img') { const anchor = el.closest('a[*|href]'); if (anchor && (isSensitiveHref(rawHrefOf(anchor)) || isSensitiveHref(hrefOf(anchor)))) return ''; }
        const r = el.getBoundingClientRect();
        if (r.width < 12 || r.height < 12) return '';
        const raw = tag === 'img' ? el.getAttribute('alt') : (el.getAttribute('aria-label') || el.querySelector(':scope > title')?.textContent);
        const txt = clean(redactText(raw));
        return (txt.length < 2 || !/[\p{L}\p{N}]/u.test(txt) || DECORATIVE_ALT_RE.test(txt) || FILENAME_ALT_RE.test(txt)) ? '' : txt;
        };
        const handledMedia = new WeakSet();
        const isTextDiv = (el) => {
        if ((tagOf(el) !== 'DIV' && !tagOf(el).includes('-')) || el.closest('tr')) return false;
        for (const n of el.childNodes) if (n.nodeType === 3 && /\S/.test(n.data)) return true;
        if (!/\S/.test(el.textContent)) return false;
        for (const c of el.children) if (!PHRASING.test(tagOf(c))) return false;
        return true;
        };
        const isLooseText = (el) => /^(SPAN|B|STRONG|EM|I|SMALL)$/.test(tagOf(el)) && Boolean(el.parentElement) && tagOf(el.parentElement).includes('-') &&
        /\S/.test(el.textContent) && !isTextDiv(el.parentElement) && !el.closest(UNIT);
        const isUnit = (el) => el.matches(UNIT) || isTextDiv(el) || isLooseText(el);
        let mainRoot = null;
        const asideVerdicts = new Map();
        const isContentAside = (el) => {
        if (tagOf(el) !== 'ASIDE' || !mainRoot?.contains(el)) return false;
        if (!asideVerdicts.has(el)) {
        const len = clean(el.innerText).length;
        let linkLen = 0; for (const a of el.querySelectorAll('a')) linkLen += clean(a.innerText).length;
        asideVerdicts.set(el, len > 0 && linkLen / len < 0.6);
        }
        return asideVerdicts.get(el);
        };
        const inChrome = (el) => { for (let b = el.closest(BOILERPLATE); b; b = b.parentElement?.closest(BOILERPLATE)) if (!isContentAside(b)) return true; return false; };
        const isDuplicateMediaLabel = (el, label) => {
        for (let i = Math.max(0, blocks.length - 2); i < blocks.length; i++) if (containsToken(blocks[i], label)) return true;
        const scope = el.closest('a, figure, h1, h2, h3, h4, h5, h6, p, li, td, th, dt, dd') || el.parentElement;
        return Boolean(scope && !scope.matches('body, html, main, article, [role="main"]') && scope.querySelectorAll('*').length <= 12 && containsToken(scope.innerText || scope.textContent, label));
        };
        const textOf = (el) => {
        if (!el.querySelector(NOISE) && !el.querySelector('img[alt], svg') && !Array.from(el.querySelectorAll(UNIT + ', div')).some(isUnit)) return el.innerText || el.textContent || '';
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
        if (label) { handledMedia.add(n); if (!isDuplicateMediaLabel(n, label) && !containsToken(out, label)) out += (out && !/\s$/.test(out) ? ' ' : '') + label + ' '; }
        }
        return NodeFilter.FILTER_REJECT;
        }
        if (!(st.display === 'inline' && tag !== 'BR')) out += ' ';
        return NodeFilter.FILTER_ACCEPT;
        } });
        while (walker.nextNode()) if (walker.currentNode.nodeType === 3) out += walker.currentNode.data;
        return out;
        };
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
        walk(pre); return out;
        };
        const docType = String(document.contentType || '').toLowerCase();
        const isNonXhtmlXml = docType.includes('xml') && document.documentElement?.namespaceURI !== 'http://www.w3.org/1999/xhtml';
        if (isNonXhtmlXml || docType.includes('json') || docType.includes('text/plain') || !document.body) {
        const rootEl = document.documentElement, rawLinks = [];
        if (rootEl && isNonXhtmlXml) {
        for (const loc of Array.from(rootEl.getElementsByTagName('loc')).slice(0, MAX_LINKS)) {
        const u = clean(loc.textContent); if (u) rawLinks.push({ text: u.split('/').filter(Boolean).pop() || u, url: u });
        }
        }
        const rawText = redactText((rootEl?.textContent || '').trim()), next = OFFSET + MAX_CHARS - 1;
        const part = rawText.slice(OFFSET, next), more = next < rawText.length, capped = more ? part + '…' : part;
        const xmlBlocks = rawLinks.length > 0 ? ['XML sitemap (' + rawLinks.length + ' entries):', ...rawLinks.map(l => l.url)] : (capped ? [capped] : []);
        return { title: clean(document.title) || location.pathname, blocks: xmlBlocks, links: rawLinks, nextOffset: more && !rawLinks.length ? next : null };
        }
        let start = null;
        try {
        const id = FROM_TOP ? '' : decodeURIComponent(location.hash.slice(1));
        const target = id ? (document.getElementById(id) || document.getElementsByName(id)[0]) : null;
        start = target ? (target.closest(UNIT) || target) : null;
        } catch (_) {}
        const hostOf = (el) => { for (let r = el.getRootNode(); r.host || (r !== document && r.defaultView?.frameElement); r = el.getRootNode()) el = r.host || r.defaultView.frameElement; return el; };
        const frameBody = (el) => { try { return tagOf(el) === 'IFRAME' && isVisible(el) && el.contentDocument?.body; } catch (_) { return null; } };
        function* elementsIn(root) {
        const next = [], add = (parent) => { const kids = parent.host ? parent.children : inOrder(parent); for (let i = kids.length - 1; i >= 0; i--) next.push(kids[i]); };
        add(root);
        while (next.length) { const el = next.pop(); yield el; add(el); const inner = el.shadowRoot || frameBody(el); if (inner) add(inner); }
        }
        const fromStart = (el) => !start || el === start || Boolean(start.compareDocumentPosition(hostOf(el)) & Node.DOCUMENT_POSITION_FOLLOWING);
        const blocks = [], seenText = new Set(), pushed = new Set();
        let totalChars = 0, position = 0, nextOffset = null;
        const pushText = (raw, maxLen, keepLines = false, fenced = false) => {
        const step = Math.min(maxLen, MAX_CHARS - 10) - 1;
        if (nextOffset !== null) return;
        const redacted = redactText(raw), whole = keepLines ? (fenced ? redacted : redacted.trim()) : clean(redacted);
        if (!whole || seenText.has(whole)) return;
        seenText.add(whole);
        for (let from = 0; from < whole.length;) {
        let to = Math.min(whole.length, from + step);
        if (to < whole.length) { const space = whole.lastIndexOf(keepLines ? '\n' : ' ', to); if (space > from + step / 2) to = space; }
        const isRest = from > 0, txt = fenced ? whole.slice(from, to).replace(isRest ? /^\n/ : '', '') : whole.slice(from, to).trim();
        from = to;
        if (!txt) continue;
        const block = fenced ? '```\n' + txt + '\n```' : txt;
        if (position + txt.length + 1 > OFFSET) {
        if (blocks.length >= 300 || totalChars + block.length > MAX_CHARS) {
        nextOffset = position;
        if (isRest && blocks.length && !blocks[blocks.length - 1].endsWith('```')) blocks[blocks.length - 1] += '…';
        return;
        }
        blocks.push(block); totalChars += block.length + 1;
        }
        position += txt.length + 1;
        }
        };
        const pushEditor = (el) => {
        if (pushed.has(el) || !isVisible(el) || isSensitiveElement(el) || (el.tagName === 'TEXTAREA' && !el.value.trim())) return;
        const { rows, about, note } = heldBy(el), text = rows.map(([, row]) => row).join('\n');
        pushText((el.tagName === 'TEXTAREA' ? 'Text field' : 'Code editor') + about + (note ? '. ' + note : '') + ':', 400);
        pushed.add(el); seenText.delete(text); pushText(text, MAX_CHARS, true, true);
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
        if (!handledMedia.has(el) && fromStart(el) && !(skipBoilerplate && (inChrome(el) || inChrome(hostOf(el)))) &&
        isVisible(el) && !containsSensitiveInput(el) && !el.closest('pre') && !el.closest(NOISE)) {
        const label = meaningfulMediaLabel(el);
        if (label) { handledMedia.add(el); if (!isDuplicateMediaLabel(el, label)) pushText(label, 600); }
        }
        continue;
        }
        if (!isUnit(el) || !fromStart(el) || (skipBoilerplate && (inChrome(el) || inChrome(hostOf(el)))) ||
        !isVisible(el) || containsSensitiveInput(el) || el.parentElement?.closest('pre') || (tag === 'pre' && el.closest(GUTTER))) continue;
        if (tag === 'tr') {
        if (el.querySelector('tr')) continue;
        const cells = Array.from(el.querySelectorAll(':scope > th, :scope > td')).filter(c => !c.matches(GUTTER) && isVisible(c)).map(c => clean(textOf(c)));
        const filled = cells.filter(Boolean), row = filled.length > 2 ? cells : filled;
        if (filled.length) pushText(row.join(row.length > 2 ? ' | ' : ': '), 1200);
        continue;
        }
        if (tag === 'pre') {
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
        const isInFront = (el) => { const r = hostOf(el).getBoundingClientRect(); return isEditorRoot(el) && r.bottom > 0 && r.top < innerHeight && r.width * r.height > innerWidth * innerHeight / 8; };
        for (const el of start ? [] : [...editorsIn(document), ...document.querySelectorAll('textarea')]) {
        if (isInFront(el) || (mainRoot && !mainRoot.contains(hostOf(el)) && (isEditorRoot(el) || !editorOf(el)))) pushEditor(el);
        }
        if (mainRoot) collectFrom(mainRoot, true);
        if (start && position === 0) { start = null; if (mainRoot) collectFrom(mainRoot, true); }
        if (position < 240) collectFrom(document.body || document.documentElement, false);
        if (position < 600) {
        const leafRoot = mainRoot || document.body || document.documentElement;
        if (leafRoot) for (const el of leafRoot.querySelectorAll('div, span, strong')) {
        if (nextOffset !== null || blocks.length >= 160) break;
        if (el.children.length === 0 && !el.closest('pre') && !editorOf(el) && fromStart(el) && isVisible(el) && !containsSensitiveInput(el)) pushText(el.innerText || el.textContent, 240);
        }
        }
        const links = [], seenURLs = new Set(), linkRoot = mainRoot || document.body || document.documentElement;
        if (linkRoot && OFFSET === 0) {
        for (const a of linkRoot.querySelectorAll('a[*|href]')) {
        if (links.length >= MAX_LINKS) break;
        if (!isVisible(a) || (mainRoot && inChrome(a)) || !fromStart(a)) continue;
        const rawHref = rawHrefOf(a);
        if (!rawHref || rawHref.startsWith('#cite_') || rawHref.startsWith('#')) continue;
        const href = hrefOf(a) || rawHref;
        if (/^(javascript|data):$/i.test(String(a.protocol || '')) || /^(javascript|data):/i.test(rawHref) || /^(javascript|data):/i.test(href)) continue;
        const text = clean(a.innerText || a.textContent);
        if (!text || text.length < 2 || seenURLs.has(href)) continue;
        seenURLs.add(href);
        links.push({ text: text.slice(0, 100), url: (isSensitiveHref(href) || isSensitiveHref(rawHref)) ? '[REDACTED]' : href });
        }
        }
        const said = (names) => { for (const name of names) { const text = clean(document.querySelector(`meta[name="${name}" i], meta[property="${name}" i], meta[itemprop="${name}" i]`)?.content); if (text) return redactText(text).slice(0, 500); } return null; };
        const metadata = { description: said(['description', 'og:description']), author: said(['author', 'article:author']),
        published: said(['article:published_time', 'datePublished', 'date']), modified: said(['article:modified_time', 'dateModified']), site: said(['og:site_name']) };
        return { title: clean(document.title) || clean(document.querySelector('h1')?.textContent) || '', blocks, links, nextOffset,
        startsAtFragment: Boolean(start) && OFFSET === 0, media: OFFSET === 0 ? describeMedia() : [],
        metadata: OFFSET === 0 && Object.values(metadata).some(Boolean) ? metadata : null };
        }
        """#

    // MARK: - Script Generation

    /// Canonical origin string (`scheme://host[:port]`) matching browser `location.origin`.
    public static func originString(scheme rawScheme: String, host rawHost: String, port: Int?) -> String? {
        let scheme = rawScheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !scheme.isEmpty, scheme != "null" else { return nil }
        if scheme == "about" || scheme == "data" || scheme == "javascript" { return "null" }
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return nil }
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        if let port, port > 0, !(scheme == "https" && port == 443), !(scheme == "http" && port == 80) {
            return "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    /// Canonical origin string (`scheme://host[:port]`) matching browser `location.origin`.
    public static func originString(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme else { return nil }
        return originString(scheme: scheme, host: url.host ?? "", port: url.port)
    }

    /// Generates the isolated-world snapshot script producing Aside-style tree text, line diff, and live refs.
    /// The walker is compiled once per page/world and cached under a source-hash global name.
    public static func snapshotScript(
        generation: Int, interactiveOnly: Bool = false, showHidden: Bool = false, selector: String? = nil,
        previousTree: String? = nil, rootRef: String? = nil, frameBase: Int = 0, editors: String = "[]",
        maxChars: Int = defaultMaxOutlineChars
    ) -> String {
        """
        (() => {
        const GEN = \(generation), INTERACTIVE_ONLY = \(interactiveOnly), SHOW_HIDDEN = \(showHidden);
        const SELECTOR = \(encodeJSONString(selector)), PREV_TREE = \(encodeJSONString(previousTree));
        const ROOT_REF = \(encodeJSONString(rootRef));
        const MAX_CHARS = \(max(1_000, maxChars));
        const snapshotWalker = globalThis.\(snapshotWalkerName) ??= \(snapshotWalkerSource);
        return snapshotWalker(GEN, INTERACTIVE_ONLY, SHOW_HIDDEN, SELECTOR, PREV_TREE, ROOT_REF, \(frameBase), \(editors), MAX_CHARS);
        })()
        """
    }

    /// Brings `ref` into view as the person watches before an action on it. Answers a `PageShowOutcome`.
    public static func revealScript(ref: String) -> String {
        """
            (async () => {
            const REF = \(encodeJSONString(ref));
            \(resolveProbeEntryJSHelper)
            \(inViewJSHelper)
            \(PageShowScript.glideJSHelper)
            const entry = resolveProbeEntry(globalThis.__ohmProbeMap, REF);
            if (!entry?.el?.isConnected || inView(entry.el, entry.frameChain)) return { outcome: 'shown' };
            for (const f of entry.frameChain || []) if (f && !(await glide(f, true))) return { outcome: 'interrupted' };
            return { outcome: (await glide(entry.el, true)) ? 'shown' : 'interrupted' };
            })()
        """
    }

    /// Generates an isolated-world script to validate and optionally execute an action on `ref`.
    /// When `prepareOnly == true`, validates ref/fingerprint/origin and returns live rect coordinates for native dispatch.
    public static func actOnRefScript(
        ref: String, action: PageActionKind, expectedOrigin: String? = nil,
        prepareOnly: Bool = false, point: CGPoint? = nil
    ) -> String {
        var actionDict: [String: Any]
        switch action {
        case .click, .doubleClick, .rightClick:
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
        case .focus: actionDict = ["kind": "focus"]
        case .hover: actionDict = ["kind": "hover"]
        case .upload: actionDict = ["kind": "upload"]
        case .press(let keys): actionDict = ["kind": "press", "keys": keys]
        }
        if let point { actionDict["at"] = ["x": point.x, "y": point.y] }
        return """
            (async () => {
            const REF = \(encodeJSONString(ref)), ACTION = \(encodeJSON(actionDict)), EXPECTED_ORIGIN = \(encodeJSONString(expectedOrigin)), PREPARE_ONLY = \(prepareOnly);
            const actRunner = globalThis.\(actRunnerName) ??= \(actRunnerSource);
            return await actRunner(REF, ACTION, EXPECTED_ORIGIN, PREPARE_ONLY);
            })()
            """
    }

    /// Returns the ref at a viewport point (or of the focused element when `nil`), reusing an outline ref or creating one.
    public static func refAtPointScript(_ point: CGPoint?) -> String {
        """
            (() => {
            const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();
            const X = \(point?.x ?? 0), Y = \(point?.y ?? 0), FOCUSED = \(point == nil);
            \(resolveProbeEntryJSHelper)
            \(roleAndFingerprintJSHelper)
            \(PageEditors.listJSHelper)
            const map = globalThis.__ohmProbeMap instanceof Map ? globalThis.__ohmProbeMap : (globalThis.__ohmProbeMap = new Map());
            const gen = globalThis.__ohmLatestGen ??= 0, chain = [];
            let doc = document, x = X, y = Y, el = null;
            for (;;) {
            el = FOCUSED ? doc.activeElement || doc.body : doc.elementFromPoint(x, y);
            while (FOCUSED && el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
            while (!FOCUSED && el?.shadowRoot) { const inner = el.shadowRoot.elementFromPoint(x, y); if (!inner || inner === el) break; el = inner; }
            let inside = null; try { inside = el?.tagName === 'IFRAME' ? el.contentDocument : null; } catch (_) {}
            if (!inside) break;
            chain.push(el);
            const o = viewportOffsetForFrameChain(chain);
            doc = inside; x = X - o.x; y = Y - o.y;
            }
            if (!el) return null;
            el = editorOf(el) || el;
            const known = new Map(); let last = 0;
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
            name: clean(el.getAttribute('aria-label') || el.getAttribute('title')).slice(0, 80), rect: { x: r.x, y: r.y, width: r.width, height: r.height } };
            })()
        """
    }

    /// Resolves a visible element by CSS `selector`, or by unambiguous accessible `role` and/or `name`, and describes it
    /// as it is now. Reuses its `globalThis.__ohmProbeMap` ref (`known`) while its fingerprint holds, or registers a new
    /// one. With `exactName`, a name that only contains `name` matches nothing.
    public static func refForSelectorScript(
        _ selector: String?, role: String?, name: String?, exactName: Bool = false
    ) -> String {
        """
            (() => {
            const clean = (s) => (s ?? '').replace(/\\s+/g, ' ').trim();
            const REDACTED = "\(redactedPlaceholder)";
            const SELECTOR = \(encodeJSONString(selector));
            const WANT_ROLE = clean(\(encodeJSONString(role))).toLowerCase();
            const WANT_NAME = clean(\(encodeJSONString(name))).toLowerCase(), EXACT_NAME = \(exactName);
            \(sensitiveElementJSHelper)
            \(resolveProbeEntryJSHelper)
            \(roleAndFingerprintJSHelper)
            \(renderedVisibilityJSHelper)
            \(PageEditors.listJSHelper)
            const SKIP_TAGS = new Set(['script', 'style', 'noscript', 'template', 'head', 'meta', 'link', 'br', 'hr']);
            const INTERACTIVE_TAGS = new Set(['a', 'button', 'input', 'textarea', 'select', 'option', 'summary']);
            const INTERACTIVE_ROLES = new Set(['button', 'link', 'textbox', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'combobox', 'option', 'searchbox', 'treeitem', 'slider', 'spinbutton']);
            const isShown = (el) => {
            if (!isElementLike(el)) return false;
            const tag = el.tagName.toLowerCase();
            if (SKIP_TAGS.has(tag)) return false;
            if (tag === 'input' && inputType(el) === 'hidden') return false;
            if (el.hidden || el.getAttribute('aria-hidden') === 'true' || el.hasAttribute('inert')) return false;
            if (tag === 'option') { const sel = el.closest('select'); return Boolean(sel && isShown(sel)); }
            if (!isRenderedVisible(el)) return false;
            const r = el.getBoundingClientRect();
            return r.width > 0 || r.height > 0;
            };
            const isInteractiveCandidate = (el) => {
            const tag = el.tagName.toLowerCase();
            if (INTERACTIVE_TAGS.has(tag)) {
            if (tag === 'a' && !el.hasAttribute('href') && !el.hasAttributeNS?.('http://www.w3.org/1999/xlink', 'href')) return false;
            return true;
            }
            if (INTERACTIVE_ROLES.has(clean(el.getAttribute('role')).toLowerCase())) return true;
            if (el.isContentEditable && !el.parentElement?.isContentEditable) return true;
            const ti = el.getAttribute('tabindex');
            if (ti !== null && ti !== '-1') return true;
            return el.hasAttribute('onclick');
            };
            const safeLabelText = (node) => {
            if (!node) return '';
            if (node.nodeType === 3) return node.textContent || '';
            if (!isElementLike(node)) return '';
            const tag = node.tagName.toLowerCase();
            if (SKIP_TAGS.has(tag) || tag === 'input' || tag === 'textarea' || tag === 'select') return '';
            if (isSensitiveElement(node)) return REDACTED;
            let out = '';
            for (const c of node.childNodes) {
            const p = safeLabelText(c);
            if (p) out += (out ? ' ' : '') + p;
            }
            return clean(out);
            };
            const accessibleNameFor = (el) => {
            if (isSensitiveElement(el)) {
            return clean(el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.getAttribute('name') || 'Password');
            }
            const doc = el.ownerDocument || document;
            const root = (typeof el.getRootNode === 'function' ? el.getRootNode() : doc) || doc;
            const win = doc.defaultView || window;
            const cssEsc = win.CSS?.escape || CSS.escape;
            const aria = clean(el.getAttribute('aria-label'));
            if (aria) return aria;
            const labelledBy = clean(el.getAttribute('aria-labelledby'));
            if (labelledBy) {
            const t = clean(labelledBy.split(/\\s+/).map((id) => {
            const ref = (root.getElementById && root.getElementById(id)) || doc.getElementById?.(id);
            return ref && !isSensitiveElement(ref) ? safeLabelText(ref) : '';
            }).join(' '));
            if (t) return t;
            }
            const tag = el.tagName.toLowerCase();
            if (el.id) {
            const sel = 'label[for="' + cssEsc(el.id) + '"]';
            const lbl = (root.querySelector && root.querySelector(sel)) || doc.querySelector?.(sel);
            if (lbl) { const t = clean(lbl.textContent); if (t) return t; }
            }
            if (tag === 'input' || tag === 'select' || tag === 'textarea') {
            const wrap = typeof el.closest === 'function' ? el.closest('label') : null;
            if (wrap) {
            const clone = wrap.cloneNode(true);
            clone.querySelectorAll('input, select, textarea').forEach((n) => n.remove());
            const t = clean(clone.textContent);
            if (t) return t;
            }
            }
            if (tag === 'input') {
            const t = inputType(el);
            if (t === 'submit' || t === 'button' || t === 'reset') return clean(el.value) || clean(el.getAttribute('placeholder')) || t;
            return clean(el.getAttribute('placeholder') || el.getAttribute('aria-placeholder') || el.getAttribute('name') || el.id || el.getAttribute('title'));
            }
            if (tag === 'textarea' || tag === 'select') {
            return clean(el.getAttribute('placeholder') || el.getAttribute('aria-placeholder') || el.getAttribute('name') || el.id || el.getAttribute('title'));
            }
            if (tag === 'img') return clean(el.getAttribute('alt') || el.getAttribute('title'));
            const own = safeLabelText(el);
            if (own) return own.slice(0, 120);
            if (el.isContentEditable) return clean(el.getAttribute('data-placeholder') || el.getAttribute('title'));
            return clean(el.getAttribute('title'));
            };
            const map = globalThis.__ohmProbeMap instanceof Map ? globalThis.__ohmProbeMap : (globalThis.__ohmProbeMap = new Map());
            const gen = globalThis.__ohmLatestGen ??= 0;
            let picked = null, chain = [];
            if (SELECTOR && clean(SELECTOR)) {
            let matches;
            try { matches = document.querySelectorAll(SELECTOR); }
            catch (_) { return { error: 'Invalid CSS selector: ' + SELECTOR }; }
            if (!matches.length) return { error: 'No element matches selector: ' + SELECTOR };
            const visible = Array.from(new Set(Array.from(matches, (m) => editorOf(m) || m))).filter(isShown);
            if (!visible.length) return { error: 'Element matching selector is not visible: ' + SELECTOR };
            if (visible.length > 1) return { error: 'Ambiguous match: ' + visible.length + ' visible elements match selector: ' + SELECTOR };
            picked = visible[0];
            } else if (WANT_ROLE || WANT_NAME) {
            const exact = [], partial = [];
            const walk = (root, frameChain) => {
            if (!root) return;
            const els = root.querySelectorAll ? root.querySelectorAll('*') : [];
            for (const el of els) {
            const tag = el.tagName.toLowerCase();
            if (tag === 'iframe') {
            if (isShown(el)) {
            let innerDoc = null;
            try { innerDoc = el.contentDocument; if (innerDoc) void innerDoc.documentElement; } catch (_) { innerDoc = null; }
            if (innerDoc) walk(innerDoc, [...frameChain, el]);
            }
            continue;
            }
            if (el.shadowRoot) walk(el.shadowRoot, frameChain);
            if (!WANT_ROLE && !isInteractiveCandidate(el)) continue;
            if (!isShown(el)) continue;
            const r = roleOf(el).toLowerCase();
            if (WANT_ROLE && r !== WANT_ROLE) continue;
            const nm = clean(accessibleNameFor(el));
            if (!WANT_NAME) {
            exact.push({ el, frameChain });
            } else {
            const lower = nm.toLowerCase();
            if (lower === WANT_NAME) exact.push({ el, frameChain });
            else if (!EXACT_NAME && lower.includes(WANT_NAME)) partial.push({ el, frameChain });
            }
            }
            };
            walk(document, []);
            const desc = (WANT_ROLE ? 'role="' + WANT_ROLE + '"' : '') + (WANT_ROLE && WANT_NAME ? ' ' : '') + (WANT_NAME ? 'name="' + clean(\(encodeJSONString(name))) + '"' : '');
            if (exact.length === 1) { picked = exact[0].el; chain = exact[0].frameChain; }
            else if (exact.length > 1) return { error: 'Ambiguous match: ' + exact.length + ' visible elements match ' + desc };
            else if (WANT_NAME && partial.length === 1) { picked = partial[0].el; chain = partial[0].frameChain; }
            else if (WANT_NAME && partial.length > 1) return { error: 'Ambiguous match: ' + partial.length + ' visible elements contain ' + desc };
            else return { error: 'No visible element matches ' + desc };
            } else {
            return { error: 'Provide selector, role, or name.' };
            }
            const known = new Map(); let last = 0;
            for (const [raw, entry] of map) {
            const m = /^g(\\d+)-f(\\d+)-e(\\d+)$/.exec(raw);
            if (!m || Number(m[1]) !== gen) continue;
            if (entry?.el) known.set(entry.el, raw);
            if (m[2] === '0') last = Math.max(last, Number(m[3]));
            }
            const roleStr = roleOf(picked), tag = picked.tagName.toLowerCase();
            const r = picked.getBoundingClientRect(), off = viewportOffsetForFrameChain(chain);
            const origin = originForDocument(picked.ownerDocument, 'null'), fingerprint = fingerprintFor(picked, roleStr);
            const listed = known.get(picked), entry = listed ? map.get(listed) : null;
            const reused = entry && entry.fingerprint === fingerprint && entry.origin === origin ? listed : null;
            const raw = reused || 'g' + gen + '-f0-e' + (last + 1), at = /-f(\\d+)-e(\\d+)$/.exec(raw);
            const rawHref = tag === 'a' ? clean(hrefOf(picked)) : '';
            const sensitive = isSensitiveElement(picked) || isSensitiveHref(rawHref);
            const typeLower = tag === 'input' ? inputType(picked) : '';
            const editable = !picked.disabled && !picked.readOnly && (tag === 'textarea' || picked.isContentEditable ||
            (tag === 'input' && !['button', 'submit', 'reset', 'checkbox', 'radio', 'hidden', 'file', 'image'].includes(typeLower)));
            const submitLike = (tag === 'button' && !!picked.form && (picked.getAttribute('type') || 'submit').toLowerCase() === 'submit') ||
            (tag === 'input' && (typeLower === 'submit' || typeLower === 'image'));
            const actions = ['click', 'focus', 'hover'];
            if (editable) actions.push('type');
            if (tag === 'select') actions.push('select');
            if (fileInputFor(picked)) actions.push('upload');
            if (!reused) map.set(raw, { el: picked, fingerprint, origin, frameID: 0, frameChain: chain, text: clean(picked.textContent).slice(0, 160) });
            const found = { raw, generation: gen, frameID: Number(at[1]), elementIndex: Number(at[2]), role: roleStr, tag, origin, fingerprint,
            name: clean(accessibleNameFor(picked)).slice(0, 80),
            rect: { x: r.x + off.x, y: r.y + off.y, width: r.width, height: r.height },
            isSensitive: sensitive, isEditable: editable, isSubmitLike: submitLike, actions };
            if (reused) found.known = reused;
            if (rawHref && !/^(?:javascript:|#$)/i.test(rawHref)) found.href = sensitive ? REDACTED : rawHref;
            return found;
            })()
        """
    }

    /// For the next second, remembers a file field created or clicked in the isolated agent world until it has files,
    /// and unless the chooser `opens` keeps it from opening. Never writes `globalThis.__ohm*` or `stand.__ohm` into
    /// the page's world.
    public static func catchFileField(opens: Bool) -> String {
        """
            (() => {
            const kept = {};
            const wrappers = globalThis.__ohmFileWrappers instanceof WeakSet ? globalThis.__ohmFileWrappers : (globalThis.__ohmFileWrappers = new WeakSet());
            globalThis.__ohmFileField = null;
            for (const name of ['click', 'showPicker']) {
            const own = HTMLInputElement.prototype[name];
            if (typeof own !== 'function' || wrappers.has(own)) continue;
            kept[name] = own;
            const stand = function (...values) {
            if (this.type !== 'file') return own.apply(this, values);
            globalThis.__ohmFileField = this;
            this.addEventListener('change', () => { globalThis.__ohmFileField = null; }, { capture: true, once: true });
            if (\(opens)) return own.apply(this, values);
            };
            wrappers.add(stand); HTMLInputElement.prototype[name] = stand;
            }
            setTimeout(() => Object.assign(HTMLInputElement.prototype, kept), 1000);
            return 'ok';
            })()
        """
    }

    /// Hands the page's agent world one piece of a file for the upload that follows.
    public static func filePartScript(
        _ base64: String, name: String, type: String, startsFile: Bool, startsUpload: Bool
    ) -> String {
        """
            (() => {
            if (\(startsUpload)) globalThis.__ohmFiles = [];
            if (\(startsFile)) globalThis.__ohmFiles.push({ name: \(encodeJSONString(name)), type: \(encodeJSONString(type)), parts: [] });
            globalThis.__ohmFiles.at(-1).parts.push(Uint8Array.from(atob("\(base64)"), (c) => c.charCodeAt(0)));
            return true;
            })()
        """
    }

    /// Token-efficient readable-page extraction script used by `browser_read`.
    public static func readableContentScript(
        maxChars: Int = 14_000, maxLinks: Int = 45, offset: Int = 0, includesHidden: Bool = false,
        fromTop: Bool = false, editors: String = "[]"
    ) -> String {
        """
        (() => {
        const MAX_CHARS = \(max(1_000, maxChars));
        const MAX_LINKS = \(max(5, maxLinks));
        const ASKED = \(editors);
        const OFFSET = \(max(0, offset)), WITH_HIDDEN = \(includesHidden), FROM_TOP = \(fromTop);
        const readableRunner = globalThis.\(readableRunnerName) ??= \(readableRunnerSource);
        return readableRunner(MAX_CHARS, MAX_LINKS, OFFSET, WITH_HIDDEN, FROM_TOP, ASKED);
        })()
        """
    }

    /// Resolves the visible content-box `{ x, y, width, height, scaleX, scaleY }` of the child `<iframe>`/`<frame>`
    /// matching `origin` (preferring an exact `url` match when provided), or `null` if missing or ambiguous.
    public static func frameViewportOffsetScript(
        origin: String, url: String? = nil, scrollIntoView: Bool = false
    ) -> String {
        """
        (() => {
        const targetOrigin = \(encodeJSONString(origin.lowercased()));
        const targetURL = \(encodeJSONString(url)), scroll = \(scrollIntoView);
        let targetNoHash = null, targetPath = null;
        if (targetURL) {
        try { const p = new URL(targetURL); targetNoHash = p.origin + p.pathname + p.search; targetPath = p.pathname; } catch (_) {}
        }
        const frames = [];
        const collect = (root) => {
        if (!root || typeof root.querySelectorAll !== 'function') return;
        for (const el of root.querySelectorAll('iframe, frame')) frames.push(el);
        for (const node of root.querySelectorAll('*')) if (node.shadowRoot) collect(node.shadowRoot);
        };
        collect(document);
        let bestLevel = -1, matches = [];
        for (const el of frames) {
        if (!el.isConnected) continue;
        const rawSrc = el.getAttribute('src') || el.src || '';
        if (!rawSrc) continue;
        let resolved; try { resolved = new URL(rawSrc, el.baseURI || document.baseURI); } catch (_) { continue; }
        if (String(resolved.origin || '').toLowerCase() !== targetOrigin) continue;
        const r = el.getBoundingClientRect(), st = getComputedStyle(el);
        if (r.width <= 1 || r.height <= 1 || st.display === 'none' || st.visibility === 'hidden' || st.opacity === '0') continue;
        const noHash = resolved.origin + resolved.pathname + resolved.search;
        const level = targetURL && resolved.href === targetURL ? 3 : targetNoHash && noHash === targetNoHash ? 2 : targetPath && resolved.pathname === targetPath ? 1 : 0;
        if (level > bestLevel) { bestLevel = level; matches = [el]; }
        else if (level === bestLevel) matches.push(el);
        }
        if (matches.length !== 1) return null;
        const el = matches[0];
        let r = el.getBoundingClientRect();
        if (scroll && (r.bottom <= 0 || r.top >= window.innerHeight || r.right <= 0 || r.left >= window.innerWidth)) {
        try { el.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' }); } catch (_) {}
        r = el.getBoundingClientRect();
        }
        const st = getComputedStyle(el);
        const insL = (parseFloat(st.borderLeftWidth) || 0) + (parseFloat(st.paddingLeft) || 0);
        const insT = (parseFloat(st.borderTopWidth) || 0) + (parseFloat(st.paddingTop) || 0);
        const insR = (parseFloat(st.borderRightWidth) || 0) + (parseFloat(st.paddingRight) || 0);
        const insB = (parseFloat(st.borderBottomWidth) || 0) + (parseFloat(st.paddingBottom) || 0);
        const sx = el.offsetWidth > 0 && Number.isFinite(r.width / el.offsetWidth) && r.width > 0 ? r.width / el.offsetWidth : 1;
        const sy = el.offsetHeight > 0 && Number.isFinite(r.height / el.offsetHeight) && r.height > 0 ? r.height / el.offsetHeight : 1;
        return { x: r.left + insL * sx, y: r.top + insT * sy, width: Math.max(0, r.width - (insL + insR) * sx), height: Math.max(0, r.height - (insT + insB) * sy), scaleX: sx, scaleY: sy };
        })()
        """
    }

    /// Computes a deterministic line-level diff between two snapshot trees.
    public static func computeLineDiff(previous: String?, current: String) -> String {
        guard let previous, previous != current else { return "" }
        let oldLines = previous.isEmpty ? [] : previous.split(separator: "\n", omittingEmptySubsequences: false)
        let newLines = current.isEmpty ? [] : current.split(separator: "\n", omittingEmptySubsequences: false)
        let oldSet = Set(oldLines)
        let newSet = Set(newLines)
        var diffLines: [String] = []
        for line in oldLines where !newSet.contains(line) { diffLines.append("- \(line)") }
        for line in newLines where !oldSet.contains(line) { diffLines.append("+ \(line)") }
        return diffLines.joined(separator: "\n")
    }

    /// Offsets a child-frame rect into its parent or top viewport coordinates, applying optional content scale.
    public static func offsetRect(
        _ rect: CGRect, by origin: CGPoint, scale: CGPoint = CGPoint(x: 1, y: 1)
    ) -> CGRect {
        let sx = scale.x.isFinite && scale.x > 0 ? scale.x : 1
        let sy = scale.y.isFinite && scale.y > 0 ? scale.y : 1
        return CGRect(
            x: origin.x + rect.origin.x * sx, y: origin.y + rect.origin.y * sy,
            width: rect.size.width * sx, height: rect.size.height * sy)
    }

    // MARK: - Decoders

    public static func decodeSnapshot(from raw: Any?, previousTree: String? = nil) -> PageSnapshot? {
        guard let dict = raw as? [String: Any],
            let generation = intValue(dict["generation"]),
            let url = dict["url"] as? String,
            let title = dict["title"] as? String,
            let origin = dict["origin"] as? String,
            let tree = dict["tree"] as? String
        else { return nil }
        let jsDiff = dict["diff"] as? String ?? ""
        let diff =
            (!jsDiff.isEmpty || previousTree == nil) ? jsDiff : computeLineDiff(previous: previousTree, current: tree)
        let refs = (dict["refs"] as? [[String: Any]] ?? []).compactMap(decodeRef)
        return PageSnapshot(
            generation: generation, url: url, title: title, origin: origin,
            tree: tree, diff: diff, refs: refs, truncated: dict["truncated"] as? Bool ?? false)
    }

    public static func decodeActionResult(from raw: Any?) -> PageActionResult {
        guard let dict = raw as? [String: Any] else {
            return PageActionResult(succeeded: false, error: "Invalid probe response")
        }
        return PageActionResult(
            succeeded: dict["succeeded"] as? Bool ?? false, error: dict["error"] as? String,
            rect: decodeRect(dict["rect"]), navigatedURL: dict["navigatedURL"] as? String,
            editor: intValue(dict["editor"]), focusedField: dict["focusedField"] as? String)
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
        else { return nil }
        return PageRef(
            raw: rawID, generation: generation, frameID: frameID, elementIndex: elementIndex,
            role: role, name: name, tag: tag, rect: rect, fingerprint: fingerprint, origin: origin,
            isSensitive: dict["isSensitive"] as? Bool ?? false, isEditable: dict["isEditable"] as? Bool ?? false,
            isSubmitLike: dict["isSubmitLike"] as? Bool ?? false, href: dict["href"] as? String,
            value: dict["value"] as? String, actions: dict["actions"] as? [String] ?? [])
    }

    private static func decodeRect(_ raw: Any?) -> CGRect? {
        guard let dict = raw as? [String: Any],
            let x = doubleValue(dict["x"]), let y = doubleValue(dict["y"]),
            let width = doubleValue(dict["width"]), let height = doubleValue(dict["height"])
        else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func intValue(_ raw: Any?) -> Int? { raw as? Int ?? (raw as? NSNumber)?.intValue }

    private static func doubleValue(_ raw: Any?) -> Double? {
        raw as? Double ?? (raw as? Int).map(Double.init) ?? (raw as? NSNumber)?.doubleValue
    }

    private static func fnv1aHex(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    static func encodeJSON(_ value: Any, sortedKeys: Bool = false) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: sortedKeys ? [.sortedKeys] : [])
        else { return "{}" }
        var text = String(decoding: data, as: UTF8.self)
        if text.contains("\u{2028}") { text = text.replacingOccurrences(of: "\u{2028}", with: "\\u2028") }
        if text.contains("\u{2029}") { text = text.replacingOccurrences(of: "\u{2029}", with: "\\u2029") }
        return text
    }

    static func encodeJSONString(_ string: String?) -> String {
        guard let string else { return "null" }
        let encoded = encodeJSON([string])
        return encoded.count >= 2 ? String(encoded.dropFirst().dropLast()) : "null"
    }
}
