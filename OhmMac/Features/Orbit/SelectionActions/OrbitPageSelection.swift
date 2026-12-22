import CoreGraphics
import Foundation

/// The text a person selected on a page, and where its live end is: the end
/// the pointer let go of or the keyboard moved, which for a backward drag is
/// the start of the text.
///
/// Read on demand from the page's main document or a same-origin frame in it.
/// Nothing stays in the page between readings.
struct OrbitPageSelection: Decodable, Equatable {
    // MARK: - Types

    /// The page did not answer, because it is busy or going away.
    struct Unanswered: Error {}

    // MARK: - Static Variables

    /// A selection longer than this is a page, not a passage.
    static let maximumLength = 4096
    /// The space between the actions and the selection, and the page's edge.
    static let gap: CGFloat = 8

    private static let answerTimeout = Duration.milliseconds(800)
    /// How long one wait for a change lasts before the selection is read
    /// again anyway, for a page that moved its text without an event.
    private static let watchMilliseconds = 2000

    /// Finds the document that holds the selection, following focus into
    /// frames. Fields and editors are left out, so no secure field is read.
    private static let locate = """
        const views = [window];
        let clip = { left: 0, top: 0, right: innerWidth, bottom: innerHeight }, dx = 0, dy = 0;
        const narrow = box => {
          clip = { left: Math.max(clip.left, box.left), top: Math.max(clip.top, box.top),
                   right: Math.min(clip.right, box.right), bottom: Math.min(clip.bottom, box.bottom) };
        };
        const shifted = r => ({ left: r.left + dx, top: r.top + dy, right: r.right + dx, bottom: r.bottom + dy });
        for (;;) {
          let active = views.at(-1).document.activeElement;
          while (active?.shadowRoot?.activeElement) active = active.shadowRoot.activeElement;
          if (!active) break;
          if (active.isContentEditable || active.matches('input,textarea,select')) return null;
          if (!active.matches('iframe,frame')) break;
          let inner = null;
          try { inner = active.contentDocument?.defaultView; } catch {}
          if (!inner) return null;
          const box = shifted(active.getBoundingClientRect());
          narrow(box);
          dx = box.left + active.clientLeft;
          dy = box.top + active.clientTop;
          views.push(inner);
        }
        const doc = views.at(-1).document, selection = doc.getSelection();
        if (!selection?.rangeCount) return null;
        // A selection inside a shadow root is reported as a point at its host.
        const range = selection.getRangeAt(0).cloneRange(), roots = [];
        for (let depth = 0; range.collapsed && depth < 8; depth++) {
          const host = range.startContainer.childNodes[range.startOffset];
          if (!host?.shadowRoot || !selection.getComposedRanges) return null;
          roots.push(host.shadowRoot);
          const inner = selection.getComposedRanges({ shadowRoots: roots })[0];
          range.setStart(inner.startContainer, inner.startOffset);
          range.setEnd(inner.endContainer, inner.endOffset);
        }
        if (range.collapsed) return null;
        """

    private static let describe = """
        const text = selection.toString().trim().slice(0, \(maximumLength));
        if (!text) return null;
        const backward = selection.direction === 'backward'
          || (selection.focusNode === range.startContainer && selection.focusOffset === range.startOffset);

        // Walks the selected text from its live end, so the first line found
        // is the one the person stopped on. A triple click ends at the start
        // of the next paragraph, which holds no selected text and is passed.
        const root = range.commonAncestorContainer;
        const walker = doc.createTreeWalker(root.nodeType === 3 ? root.parentNode : root, NodeFilter.SHOW_TEXT);
        const [edge, offset] = backward
          ? [range.startContainer, range.startOffset] : [range.endContainer, range.endOffset];
        const step = () => backward ? walker.nextNode() : walker.previousNode();
        let node;
        if (edge.nodeType === 3) {
          node = walker.currentNode = edge;
        } else {
          let at = edge.childNodes[offset];
          const isPastEnd = !at;
          if (!at) for (at = edge; at.lastChild;) at = at.lastChild;
          walker.currentNode = at;
          node = at.nodeType === 3 && backward !== isPastEnd ? at : step();
        }
        const boxes = (from, to) => {
          const part = doc.createRange();
          part.setStart(node, from);
          part.setEnd(node, to);
          return [...part.getClientRects()].filter(r => r.width > 0 && r.height > 0).map(shifted);
        };
        const lines = [];
        let caret = null;
        for (let count = 0; node && count < 300 && range.intersectsNode(node); node = step(), count++) {
          const from = node === range.startContainer ? range.startOffset : 0;
          const to = node === range.endContainer ? range.endOffset : node.length;
          if (from >= to) continue;
          const found = boxes(from, to);
          if (!found.length) continue;
          const holder = node.parentElement, style = holder && doc.defaultView.getComputedStyle(holder);
          if ((style?.webkitTextSecurity ?? 'none') !== 'none') return null;
          lines.push(...found);
          if (caret) continue;
          const chosen = node.data.slice(from, to);
          const at = backward ? from + chosen.search(/\\S|$/) : from + chosen.trimEnd().length - 1;
          const letter = node.data[at] ?? '';
          const box = (at >= from && at < to ? boxes(at, at + 1)[0] : null) ?? found.at(backward ? 0 : -1);
          const rightToLeft = /[\\u0590-\\u08FF\\uFB1D-\\uFDFF\\uFE70-\\uFEFC]/.test(letter)
            || (!/[\\p{L}\\p{N}]/u.test(letter) && style?.direction === 'rtl');
          caret = { x: backward !== rightToLeft ? box.left : box.right, top: box.top, bottom: box.bottom, rightToLeft };
          for (let el = holder; el && el !== doc.body && el !== doc.documentElement; el = el.parentElement) {
            const box = doc.defaultView.getComputedStyle(el);
            if (box.overflowX !== 'visible' || box.overflowY !== 'visible') narrow(shifted(el.getBoundingClientRect()));
            if (box.position === 'fixed') break;
          }
        }
        if (!caret) return null;
        const middle = (caret.top + caret.bottom) / 2;
        const rect = r => [[r.left, r.top], [r.right - r.left, r.bottom - r.top]];
        return {
          text, isBackward: backward, isRightToLeft: caret.rightToLeft,
          isEndVisible: caret.x >= clip.left - 1 && caret.x <= clip.right + 1 && middle > clip.top && middle < clip.bottom,
          end: rect({ left: caret.x, right: caret.x, top: caret.top, bottom: caret.bottom }),
          lines: lines.filter(r => r.bottom > 0 && r.top < innerHeight && r.right > 0 && r.left < innerWidth).map(rect),
          viewport: [innerWidth, innerHeight]
        };
        """

    // MARK: - Variables

    let text: String
    /// The selected lines the window shows, in the page's own coordinates.
    let lines: [CGRect]
    /// The live end, as tall as its line and no wider than a caret.
    let end: CGRect
    let viewport: CGSize
    let isBackward: Bool
    let isRightToLeft: Bool
    /// Whether the live end is inside the window and every scroller around it.
    let isEndVisible: Bool

    // MARK: - Actions - Reading

    /// Reads the page's selection, or nil when nothing readable is selected.
    /// With `settling`, waits for scrolling and selecting to pause first.
    @MainActor
    static func read(in page: BrowserPage, settling: Bool = false) async throws -> OrbitPageSelection? {
        let pause = """
            await new Promise(resolve => {
              const stop = new AbortController();
              const rest = () => { stop.abort(); resolve(); };
              let timer = setTimeout(rest, 120);
              const again = () => { clearTimeout(timer); timer = setTimeout(rest, 120); };
              for (const kind of ['scroll', 'selectionchange', 'resize'])
                addEventListener(kind, again, { capture: true, passive: true, signal: stop.signal });
              setTimeout(rest, 600);
            });
            """
        return try await evaluate((settling ? pause : "") + locate + describe, in: page, timeout: answerTimeout)
    }

    /// Waits until the selection changes or moves in the window, and answers
    /// whether it did before the wait ran out.
    @MainActor
    static func waitForChange(in page: BrowserPage) async throws -> Bool {
        let watch = """
            const holder = selection.focusNode;
            const known = [range.startContainer, range.startOffset, range.endContainer, range.endOffset];
            return await new Promise(resolve => {
              const stop = new AbortController();
              const settle = changed => { stop.abort(); resolve(changed); };
              const listen = (target, kind, act) =>
                target.addEventListener(kind, act, { capture: true, passive: true, signal: stop.signal });
              for (const view of views) {
                listen(view, 'resize', () => settle(true));
                listen(view, 'scroll', event => {
                  if (view !== views.at(-1) || event.target.contains?.(holder)) settle(true);
                });
              }
              listen(doc, 'selectionchange', () => {
                const next = selection.rangeCount ? selection.getRangeAt(0) : null;
                const now = [next?.startContainer, next?.startOffset, next?.endContainer, next?.endOffset];
                if (now.some((value, index) => value !== known[index])) settle(true);
              });
              setTimeout(() => settle(false), \(watchMilliseconds));
            });
            """
        return try await evaluate(
            locate + watch, in: page, timeout: answerTimeout + .milliseconds(watchMilliseconds)) ?? true
    }

    @MainActor
    private static func evaluate<Answer: Decodable>(
        _ source: String, in page: BrowserPage, timeout: Duration
    ) async throws -> Answer? {
        guard let answer = await page.enginePage.evaluate(source, in: .agent, timeout: timeout), answer.error == nil
        else { throw Unanswered() }
        guard let json = answer.json else { return nil }
        return try JSONDecoder().decode(Answer?.self, from: Data(json.utf8))
    }

    // MARK: - Actions - Placement

    /// Where actions of `size` go beside the live end, with the page drawn in
    /// `page`: past the end of the text in the direction it was selected, and
    /// clear of every selected line while the page has room for that.
    func frame(for size: CGSize, in page: CGRect) -> CGRect {
        let scale = page.width / max(1, viewport.width)
        // Whatever covers the top of the page, such as a toolbar, takes the
        // height its viewport doesn't report.
        let top = page.maxY - min(page.height, viewport.height * scale)
        func placed(_ rect: CGRect) -> CGRect {
            CGRect(
                x: page.minX + rect.minX * scale, y: top + rect.minY * scale,
                width: rect.width * scale, height: rect.height * scale)
        }
        let end = placed(end)
        let lines = lines.map(placed)
        let text = lines.reduce(end) { $0.union($1) }
        let bounds = CGRect(x: page.minX, y: top, width: page.width, height: page.maxY - top)
            .insetBy(dx: Self.gap, dy: Self.gap)

        let column = min(max(end.midX - size.width / 2, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let above = { (rect: CGRect) in CGPoint(x: column, y: rect.minY - Self.gap - size.height) }
        let below = { (rect: CGRect) in CGPoint(x: column, y: rect.maxY + Self.gap) }
        let side = CGPoint(
            x: isBackward == isRightToLeft ? end.maxX + Self.gap : end.minX - Self.gap - size.width,
            y: end.midY - size.height / 2)
        let candidates =
            (isBackward ? [above(end), side, above(text), below(text)] : [below(end), side, below(text), above(text)])
            .map { CGRect(origin: $0, size: size) }
        if let clear = candidates.first(where: { frame in
            bounds.contains(frame) && !lines.contains { $0.intersects(frame) }
        }) {
            return clear
        }
        var frame = candidates[0]
        frame.origin.y = min(max(frame.minY, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
        return frame
    }
}
