import CoreGraphics
import Foundation

/// What a picture of a page needs to know of it: where the part to show is, and which of its words lead back there.
public struct PagePart: Decodable, Equatable, Sendable {
    // MARK: - Variables

    /// The part to show, from the document's top left in CSS pixels. Nil for all that is in view.
    public let box: [Double]?
    /// How far the page is scrolled, and how large its view and its whole document are.
    public let scroll: [Double]
    public let view: [Double]
    public let document: [Double]
    /// The first words shown there.
    public let words: String

    public var area: CGRect? {
        box.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
    }

    // MARK: - Initializers

    /// The answer of `script`, or nil when the page gave none that can be trusted.
    public init?(answer: String?) {
        guard let data = answer?.data(using: .utf8), let found = try? JSONDecoder().decode(Self.self, from: data),
            found.box.map({ $0.count == 4 && $0[2] >= 1 && $0[3] >= 1 }) ?? true,
            [found.scroll, found.view, found.document].allSatisfy({ $0.count == 2 }),
            (found.scroll + found.view + found.document + (found.box ?? [])).allSatisfy(\.isFinite),
            found.view.allSatisfy({ $0 > 0 })
        else { return nil }
        self = found
    }

    // MARK: - Actions

    /// Waits up to `seconds` for the pictures and fonts of the part `ref` or `selector` names, or of what is in view, and
    /// answers where it is. It scrolls nothing and changes nothing.
    public static func script(ref: String?, selector: String?, seconds: Double = 2.5) -> String {
        """
        (async () => {
          const REF = \(ProbeScript.encodeJSONString(ref ?? ""));
          const SELECTOR = \(ProbeScript.encodeJSONString(selector ?? ""));
        \(ProbeScript.resolveProbeEntryJSHelper)
          const entry = REF ? resolveProbeEntry(globalThis.__ohmProbeMap, REF) : null;
          let el = entry?.el ?? null;
          if (SELECTOR) try { el = document.querySelector(SELECTOR); } catch { el = null; }
          if ((REF || SELECTOR) && !el?.isConnected) return JSON.stringify({ missing: true });
          const place = () => {
            if (!el) return { left: 0, top: 0, right: innerWidth, bottom: innerHeight };
            const rect = el.getBoundingClientRect();
            const at = viewportOffsetForFrameChain(entry?.frameChain);
            return { left: rect.left + at.x, top: rect.top + at.y, right: rect.right + at.x, bottom: rect.bottom + at.y };
          };
          const area = place();
          const shows = (rect) => rect.width > 1 && rect.height > 1 && rect.right > area.left && rect.left < area.right
            && rect.bottom > area.top && rect.top < area.bottom;
          const pictures = Array.from(document.images).filter((image) => !image.complete && shows(image.getBoundingClientRect()));
          const wait = (ms) => new Promise((done) => setTimeout(done, ms));
          const settle = async () => {
            await Promise.all([document.fonts?.ready, ...pictures.map((image) => image.decode().catch(() => {}))]);
            // Pictures often fade in once they are there. What goes on for longer is meant to move.
            await wait(60);
            const fades = document.getAnimations().filter((one) => one.effect?.getComputedTiming().endTime < 1500);
            await Promise.all(fades.map((one) => one.finished.catch(() => {})));
          };
          await Promise.race([wait(\(Int(seconds * 1000))), settle()]);
          const root = el ?? document.body ?? document.documentElement;
          const texts = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          let words = '';
          for (let node = texts.nextNode(), left = 4000; node && left > 0; node = texts.nextNode(), left--) {
            const text = node.data.replace(/\\s+/g, ' ').trim();
            const parent = node.parentElement;
            if (text.length < 12 || !parent || parent.closest('nav, header, script, style, noscript, [aria-hidden="true"]')) continue;
            if (!parent.checkVisibility?.({ opacityProperty: true, visibilityProperty: true })) continue;
            const rect = parent.getBoundingClientRect();
            if (!el && (rect.top < 0 || !shows(rect))) continue;
            words = text.split(' ').slice(0, 8).join(' ');
            break;
          }
          const { left, top, right, bottom } = place();
          const page = document.documentElement;
          return JSON.stringify({
            box: el ? [left + scrollX, top + scrollY, right - left, bottom - top] : null,
            scroll: [scrollX, scrollY], view: [innerWidth, innerHeight],
            document: [Math.max(page.scrollWidth, innerWidth), Math.max(page.scrollHeight, document.body?.scrollHeight ?? 0, innerHeight)],
            words,
          });
        })()
        """
    }
}
