import WebKit

@MainActor
enum BrowserLinkHoverContentBridge {
    static let name = "ohmLinkHover"
    static let world = WKContentWorld.ohm
    private static let userScript = WKUserScript(
        source: source, injectionTime: .atDocumentStart,
        forMainFrameOnly: false, in: world
    )

    static func install(in controller: WKUserContentController) {
        // A popup shares this controller. Route by the sending web view rather
        // than retaining the opener, so either page may close independently.
        controller.add(
            BrowserScriptMessageProxy { message in
                (message.webView as? BrowserDesktopWebView)?.linkHover?.receive(message)
            },
            contentWorld: world,
            name: name
        )
        controller.addUserScript(userScript)
    }

    static let validation = #"""
        return globalThis.__ohmLinkHover?.validate(documentID, sequence, href) === true;
        """#

    static let source = #"""
        (() => {
          "use strict";
          if (globalThis.__ohmLinkHover !== undefined) return;
          globalThis.__ohmLinkHover = null;
          const options = { capture: true, passive: true };
          const start = (firstEvent) => {
            const documentID = `${Date.now()}-${Math.random()}`;
            let sequence = 0, linkRef = null, href = null, point = null, scheduled = false;
            let lastTarget = null, observer = null;
            const currentLink = () => {
              const element = linkRef?.deref() ?? null;
              if (element && !element.isConnected) {
                linkRef = null;
                return null;
              }
              return element;
            };
            const destination = (element) => {
              if (!element?.isConnected) return null;
              const raw = typeof element.href === "string" ? element.href : element.getAttribute("href");
              if (raw === null) return null;
              try {
                const url = new URL(raw, element.baseURI);
                url.username = "";
                url.password = "";
                return url.href.length <= 8192 ? url.href : null;
              } catch (_) { return null; }
            };
            const isAnchor = (node) =>
              node.nodeType === 1 && (node.localName === "a" || node.localName === "area") && node.hasAttribute("href");
            const anchor = (nodes) => nodes.find(isAnchor) ?? null;
            const atPoint = () => {
              if (!point) return null;
              let element = document.elementFromPoint(point.x, point.y);
              for (let depth = 0; element?.shadowRoot && depth < 16; depth++) {
                const inner = element.shadowRoot.elementFromPoint(point.x, point.y);
                if (!inner || inner === element) break;
                element = inner;
              }
              return element?.closest("a[href], area[href]") ?? null;
            };
            const post = () => {
              try {
                webkit.messageHandlers.ohmLinkHover.postMessage({
                  version: 1, document: documentID, sequence: ++sequence, href
                });
              } catch (_) {}
            };
            // While a link is hovered, a change anywhere in the document may move
            // it from under the pointer. The first change stops the observer and
            // schedules a hit test with backoff (100ms -> 500ms -> stop) until the
            // next pointermove or scroll, so resting over a link during heavy DOM
            // churn does not force layout every 100ms.
            const recheckDelays = [100, 500];
            let watching = false, recheck = 0, unchangedHits = 0, mutationRecheck = false;
            const ensureObserver = () => {
              if (!observer) {
                observer = new MutationObserver(() => {
                  unwatch();
                  if (recheck || unchangedHits >= recheckDelays.length) return;
                  const delay = recheckDelays[unchangedHits];
                  recheck = setTimeout(() => { recheck = 0; mutationRecheck = true; schedule(); }, delay);
                });
              }
              return observer;
            };
            const watch = () => {
              const link = currentLink();
              if (watching || !link || unchangedHits >= recheckDelays.length) return;
              watching = true;
              const config = { subtree: true, childList: true, attributes: true,
                attributeFilter: ["href", "style", "class", "hidden"] };
              const activeObserver = ensureObserver();
              activeObserver.observe(document, config);
              const root = link.getRootNode();
              if (root !== document) activeObserver.observe(root, config);
            };
            const unwatch = () => {
              if (!watching) return;
              watching = false;
              observer?.disconnect();
            };
            const update = (next, fromMutation = false) => {
              const link = currentLink();
              const value = destination(next);
              if (next === link && value === href) {
                if (fromMutation) unchangedHits++;
                watch();
                return;
              }
              unchangedHits = 0;
              unwatch();
              clearTimeout(recheck);
              recheck = 0;
              linkRef = value && next ? new WeakRef(next) : null;
              href = value;
              post();
              watch();
            };
            const schedule = () => {
              if (scheduled) return;
              scheduled = true;
              requestAnimationFrame(() => {
                scheduled = false;
                const fromMutation = mutationRecheck;
                mutationRecheck = false;
                update(atPoint(), fromMutation);
              });
            };
            const clear = () => { unchangedHits = 0; mutationRecheck = false; point = null; lastTarget = null; update(null); };
            globalThis.__ohmLinkHover = {
              retire: (expectedDocument, expectedSequence) => {
                if (expectedDocument !== documentID || expectedSequence !== sequence) return;
                unwatch();
                clearTimeout(recheck);
                recheck = 0;
                unchangedHits = 0;
                mutationRecheck = false;
                point = null;
                lastTarget = null;
                linkRef = null;
                href = null;
                sequence++;
              },
              validate: (expectedDocument, expectedSequence, expectedHref) => {
                const link = currentLink();
                return expectedDocument === documentID && expectedSequence === sequence
                  && expectedHref === href && !!link
                  && link.matches(":hover") && destination(link) === href
                  && (link.localName === "area" || atPoint() === link);
              }
            };
            const onPointerOver = event => {
              if (!event.isTrusted || event.pointerType !== "mouse" || event.buttons) return;
              unchangedHits = 0;
              point = { x: event.clientX, y: event.clientY };
              lastTarget = event.target ? new WeakRef(event.target) : null;
              const next = anchor(event.composedPath());
              if (next !== currentLink()) update(next);
              else watch();
            };
            addEventListener("pointerover", onPointerOver, options);
            addEventListener("pointermove", event => {
              if (!event.isTrusted || event.pointerType !== "mouse" || event.buttons) return;
              point = { x: event.clientX, y: event.clientY };
              const target = event.target;
              if (target && target === lastTarget?.deref()) {
                if (unchangedHits > 0 || (!watching && currentLink())) {
                  unchangedHits = 0;
                  watch();
                }
                return;
              }
              unchangedHits = 0;
              lastTarget = target ? new WeakRef(target) : null;
              // Reading the composed path is cheap; DOM hit tests happen only
              // after a layout change or before publishing a delayed preview.
              const next = anchor(event.composedPath());
              if (next !== currentLink()) update(next);
              else watch();
            }, options);
            addEventListener("pointerout", event => {
              if (!event.isTrusted || event.pointerType !== "mouse") return;
              unchangedHits = 0;
              lastTarget = null;
              const next = event.relatedTarget instanceof Element
                ? event.relatedTarget.closest("a[href], area[href]") : null;
              if (next !== currentLink()) update(null);
              if (!event.relatedTarget) point = null;
            }, options);
            // What the pointer rests on is looked up once the page stands still: a
            // lookup during a scroll costs each of its frames a layout.
            const moved = () => {
              unchangedHits = 0;
              mutationRecheck = false;
              update(null);
              clearTimeout(recheck);
              recheck = point ? setTimeout(() => { recheck = 0; schedule(); }, 100) : 0;
            };
            addEventListener("scroll", moved, options);
            for (const name of ["pointerdown", "pointercancel", "dragstart", "keydown", "pagehide", "blur"]) {
              addEventListener(name, clear, options);
            }
            addEventListener("visibilitychange", () => { if (document.hidden) clear(); }, options);
            addEventListener("resize", moved, options);
            onPointerOver(firstEvent);
          };
          const wake = event => {
            if (!event.isTrusted || event.pointerType !== "mouse" || event.buttons) return;
            removeEventListener("pointerover", wake, options);
            removeEventListener("pointermove", wake, options);
            start(event);
          };
          addEventListener("pointerover", wake, options);
          addEventListener("pointermove", wake, options);
        })();
        """#
}
