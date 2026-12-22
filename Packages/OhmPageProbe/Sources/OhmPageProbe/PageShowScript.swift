import Foundation

/// How showing a place in a page went.
public enum PageShowOutcome: String, Sendable, Codable, Hashable {
    case shown
    /// The person scrolled, clicked or typed while the page was moving, so it stopped where it was.
    case interrupted
    /// The words or element are not on the page now.
    case notFound = "not_found"
    /// The page has no video or audio, or none that has loaded.
    case noMedia = "no_media"
    /// The page's media ends before the moment.
    case pastEnd = "past_end"
    /// The page did not answer, or answered something else.
    case failed

    public init(decoding raw: Any?) {
        self = ((raw as? [String: Any])?["outcome"] as? String).flatMap(Self.init(rawValue:)) ?? .failed
    }
}

/// The scripts that move a page the person is looking at, always because they asked: each scrolls smoothly unless they
/// prefer less motion, and stops where it is as soon as they touch the page.
public enum PageShowScript {
    /// Glides `el` into view and says whether it got there undisturbed. A page nobody sees doesn't animate, so there
    /// it moves at once.
    static let glideJSHelper = """
          const glide = async (el, smooth) => {
            const win = el.ownerDocument?.defaultView || window;
            let touched = false;
            const stop = (e) => { if (e.isTrusted) touched = true; };
            const kinds = ['wheel', 'touchstart', 'pointerdown', 'keydown'];
            for (const kind of kinds) window.addEventListener(kind, stop, { capture: true, passive: true });
            const place = () => { const r = el.getBoundingClientRect(); return Math.round(r.x) + ',' + Math.round(r.y); };
            const pause = (ms) => new Promise((done) => setTimeout(done, ms));
            const animated = smooth && !document.hidden && !win.matchMedia('(prefers-reduced-motion: reduce)').matches;
            try {
              const before = place();
              el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: animated ? 'smooth' : 'instant' });
              if (!animated) return true;
              let last = before, still = 0;
              for (let i = 0; i < 40 && still < 3 && !touched; i++) {
                await pause(50);
                const now = place();
                still = now === last ? still + 1 : 0;
                last = now;
              }
              if (touched) {
                // An instant scroll to where each scroller is now ends the animation under way there.
                for (let n = el.parentElement; n; n = n.parentElement) n.scrollTo?.({ top: n.scrollTop, left: n.scrollLeft, behavior: 'instant' });
                win.scrollTo({ top: win.scrollY, left: win.scrollX, behavior: 'instant' });
                return false;
              }
              // Some pages cancel smooth scrolling; one that never moved is taken there directly.
              if (last === before) el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
              return true;
            } finally {
              for (const kind of kinds) window.removeEventListener(kind, stop, { capture: true });
            }
          };
        """

    /// Shows `place`: seeks the page's main media to a moment, or scrolls to a passage or element and marks it
    /// briefly. Every value reaches the page as JSON.
    public static func script(for place: PagePlace) -> String {
        let fields: [String: Any] =
            switch place {
            case .moment(let seconds): ["kind": "moment", "seconds": seconds]
            case .passage(let start, let end): ["kind": "passage", "start": start, "end": end ?? NSNull()]
            case .anchor(let id): ["kind": "anchor", "id": id]
            }
        return script(showing: fields)
    }

    /// Scrolls the page to its top or bottom.
    public static func script(toTop: Bool) -> String { script(showing: ["kind": toTop ? "top" : "bottom"]) }

    private static func script(showing fields: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return """
            (async () => {
              const PLACE = \(json);
            \(glideJSHelper)
            \(PageMediaScript.mainMediaJSHelper)
              const answer = (outcome) => ({ outcome });

              if (PLACE.kind === 'moment') {
                let media = pageMedia();
                for (let i = 0; i < 20 && media.length && !media.some((m) => mediaEnd(m) > 0); i++) {
                  await new Promise((done) => setTimeout(done, 100));
                  media = pageMedia();
                }
                const ready = media.filter((m) => mediaEnd(m) > 0);
                if (!ready.length) return answer('no_media');
                const target = ready.find((m) => mediaEnd(m) >= PLACE.seconds);
                if (!target) return answer('past_end');
                target.currentTime = PLACE.seconds;
                const r = target.getBoundingClientRect();
                if (r.height > 0 && (r.bottom < 40 || r.top > innerHeight - 40) && !(await glide(target, true))) return answer('interrupted');
                return answer('shown');
              }

              if (PLACE.kind === 'top' || PLACE.kind === 'bottom') {
                const root = document.scrollingElement || document.documentElement;
                const mark = document.createElement('div');
                mark.style.cssText = 'position:absolute;left:0;width:1px;height:1px;pointer-events:none;top:' + (PLACE.kind === 'top' ? 0 : root.scrollHeight - 1) + 'px';
                document.documentElement.append(mark);
                try { return answer((await glide(mark, true)) ? 'shown' : 'interrupted'); } finally { mark.remove(); }
              }

              // Words are compared without their spacing, case or quote style, which markup and typography change.
              const plain = (s) => s.normalize('NFKC').replace(/\\s+/g, '').replace(/[\\u2018\\u2019]/g, "'").replace(/[\\u201c\\u201d]/g, '"').toLowerCase();
              const find = () => {
                if (PLACE.kind === 'anchor') {
                  const el = document.getElementById(PLACE.id) || document.getElementsByName(PLACE.id)[0];
                  if (!el) return null;
                  const range = document.createRange();
                  range.selectNodeContents(el);
                  return { el, range };
                }
                let text = '';
                const spots = [];
                const skipped = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'TEXTAREA']);
                const walk = (root) => {
                  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, { acceptNode: (n) =>
                    n.nodeType === 1 && (skipped.has(n.tagName) || (n.checkVisibility && !n.checkVisibility({ visibilityProperty: true }) && getComputedStyle(n).display !== 'contents'))
                      ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT });
                  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
                    if (n.nodeType === 1) { if (n.shadowRoot) walk(n.shadowRoot); continue; }
                    for (let i = 0; i < n.data.length; i++) {
                      const c = plain(n.data[i]);
                      for (let k = 0; k < c.length; k++) spots.push(n, i);
                      text += c;
                    }
                  }
                };
                walk(document.body || document.documentElement);
                const locate = (words, from) => {
                  const parts = words.trim().split(/\\s+/);
                  // A quote whose tail was reworded is still found by how it begins.
                  for (let count = parts.length; count >= Math.min(parts.length, 3); count--) {
                    const needle = plain(parts.slice(0, count).join(' '));
                    const at = needle ? text.indexOf(needle, from) : -1;
                    if (at >= 0) return [at, at + needle.length];
                  }
                  return null;
                };
                const start = locate(PLACE.start, 0);
                if (!start) return null;
                const end = PLACE.end ? locate(PLACE.end, start[1]) : null;
                const last = (end || start)[1] - 1;
                const range = document.createRange();
                range.setStart(spots[start[0] * 2], spots[start[0] * 2 + 1]);
                range.setEnd(spots[last * 2], spots[last * 2 + 1] + 1);
                return { el: range.startContainer.parentElement, range };
              };

              const found = find();
              if (!found) return answer('not_found');
              if (!(await glide(found.el, true))) return answer('interrupted');
              // The mark lies over the page without changing its elements, takes no clicks, and leaves on its own.
              const veil = document.createElement('div');
              veil.setAttribute('aria-hidden', 'true');
              veil.style.cssText = 'all:initial;position:absolute;left:0;top:0;pointer-events:none;z-index:2147483647';
              const boxes = Array.from(found.range.getClientRects()).filter((r) => r.width > 1 && r.height > 1).slice(0, 200);
              for (const r of boxes.length ? boxes : [found.el.getBoundingClientRect()]) {
                const box = document.createElement('div');
                box.style.cssText = 'position:absolute;border-radius:3px;background:rgba(255,196,0,.38);left:' + (r.left + scrollX - 2) + 'px;top:' + (r.top + scrollY - 1) + 'px;width:' + (r.width + 4) + 'px;height:' + (r.height + 2) + 'px';
                veil.append(box);
              }
              document.documentElement.append(veil);
              veil.animate?.([{ opacity: 0 }, { opacity: 1, offset: 0.12 }, { opacity: 1, offset: 0.7 }, { opacity: 0 }], { duration: 2200, fill: 'forwards' });
              setTimeout(() => veil.remove(), 2200);
              return answer('shown');
            })()
            """
    }
}
