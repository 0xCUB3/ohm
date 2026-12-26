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

    /// Waits up to `seconds` for the page's pictures and fonts, and answers where the part `ref` or `selector` names is. It scrolls nothing and changes nothing.
    public static func script(ref: String?, selector: String?, seconds: Double = 4) -> String {
        script(
            finding: """
                const REF = \(ProbeScript.encodeJSONString(ref ?? ""));
                const SELECTOR = \(ProbeScript.encodeJSONString(selector ?? ""));
                const entry = REF ? resolveProbeEntry(globalThis.__ohmProbeMap, REF) : null;
                let el = entry?.el ?? null;
                if (SELECTOR) try { el = document.querySelector(SELECTOR); } catch { el = null; }
                if ((REF || SELECTOR) && !el?.isConnected) return JSON.stringify({ missing: true });
                """, seconds: seconds)
    }

    /// Answers at once where the page's main video is, as it plays on meanwhile. There is none to show when the main
    /// media is sound alone or its video is hidden.
    public static let mainVideoScript = script(
        finding: """
            \(PageMediaScript.mainMediaJSHelper)
            const el = mainMedia(pageMedia());
            if (el?.tagName !== 'VIDEO' || !el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return JSON.stringify({ missing: true });
            const entry = { frameChain: [] };
            for (let view = el.ownerDocument.defaultView; view?.frameElement; view = view.parent) entry.frameChain.push(view.frameElement);
            """, seconds: 0)

    /// `finding` sets `el` to the element to show, or null for all in view, and `entry` to the frames it lies in.
    private static func script(finding: String, seconds: Double) -> String {
        """
            (async () => {
            \(ProbeScript.resolveProbeEntryJSHelper)
            \(finding)
            const place = () => {
            if (!el) return { left: 0, top: 0, right: innerWidth, bottom: innerHeight };
            const rect = el.getBoundingClientRect();
            const chain = entry?.frameChain ?? [];
            const at = viewportOffsetForFrameChain(chain);
            let box = { left: rect.left + at.x, top: rect.top + at.y, right: rect.right + at.x, bottom: rect.bottom + at.y };
            for (let i = 0; i < chain.length; i++) {
            const f = chain[i].getBoundingClientRect();
            const fa = viewportOffsetForFrameChain(chain.slice(i + 1));
            box = {
            left: Math.max(box.left, f.left + fa.x), top: Math.max(box.top, f.top + fa.y),
            right: Math.min(box.right, f.right + fa.x), bottom: Math.min(box.bottom, f.bottom + fa.y),
            };
            }
            return box;
            };
            const area = place();
            const shows = (rect) => rect.width > 1 && rect.height > 1 && rect.right > area.left && rect.left < area.right
            && rect.bottom > area.top && rect.top < area.bottom;
            const pictures = Array.from(document.images).filter((image) => !image.complete && shows(image.getBoundingClientRect()));
            const wait = (ms) => new Promise((done) => setTimeout(done, ms));
            const settle = async () => {
            await Promise.all([document.fonts?.ready, ...pictures.map((image) => image.decode().catch(() => {}))]);
            for (let still = 0, had = -1; still < 3;) {
            await wait(120);
            const has = performance.getEntriesByType('resource').length;
            const fades = document.getAnimations().some((one) => one.playState === 'running'
            && one.effect?.getComputedTiming().endTime < 1500);
            still = document.readyState === 'complete' && has === had && !fades ? still + 1 : 0;
            had = has;
            }
            };
            const SECONDS = \(seconds);
            if (SECONDS > 0) await Promise.race([wait(SECONDS * 1000), settle()]);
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
