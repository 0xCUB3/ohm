import WebKit

@MainActor
enum BrowserLinkDragContentBridge {
    // MARK: - Static Variables

    static let name = "ohmLinkDrag"
    static let world = WKContentWorld.ohm
    private static let userScript = WKUserScript(
        source: source, injectionTime: .atDocumentStart,
        forMainFrameOnly: false, in: world
    )

    // MARK: - Actions

    static func install(in controller: WKUserContentController) {
        controller.add(
            BrowserScriptMessageProxy { message in
                guard let webView = message.webView as? BrowserDesktopWebView else { return }
                if let body = message.body as? [String: Any],
                    body["phase"] as? String == "externalDrag",
                    let href = body["href"] as? String,
                    let url = URL(string: href, encodingInvalidCharacters: false)
                        ?? URL(dataRepresentation: Data(href.utf8), relativeTo: nil),
                    ExternalWebLink.accepts(url)
                {
                    let label = (body["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    webView.recordExternalLinkDrag(url: url, label: label)
                    return
                }
                webView.linkDrag?.receive(message)
            },
            contentWorld: world, name: name
        )
        controller.addUserScript(userScript)
    }

    static let source = #"""
        (() => {
          "use strict";
          if (globalThis.__ohmLinkDrag) return;
          let documentID = null, enabled = null, down = null, active = false, suppressClick = false, didSignalReady = false;
          const post = (phase, fields = {}) => {
            documentID ??= `${Date.now()}-${Math.random()}`;
            try { webkit.messageHandlers.ohmLinkDrag.postMessage({
              version: 1, document: documentID, phase, ...fields
            }); } catch (_) {}
          };
          const ensureReady = () => {
            if (didSignalReady) return;
            didSignalReady = true;
            post('ready');
          };
          const destination = link => {
            try {
              const url = new URL(link.href, link.baseURI);
              if (!['https:', 'http:'].includes(url.protocol) || url.href.length > 8192) return null;
              return url.href;
            } catch (_) { return null; }
          };
          const isAnchor = node =>
            node.nodeType === 1 && (node.localName === 'a' || node.localName === 'area') && node.hasAttribute('href');
          const draggedLink = event => {
            if (event.target instanceof Element) {
              const direct = event.target.closest('a[href], area[href]');
              if (direct) return direct;
            }
            return event.composedPath().find(isAnchor) || null;
          };
          globalThis.__ohmLinkDrag = {
            configure: (value, available) => {
              enabled = available ? value === true : null;
              didSignalReady = true;
            }
          };
          addEventListener('pointerover', event => {
            if (didSignalReady || !event.isTrusted || event.pointerType !== 'mouse') return;
            if (draggedLink(event)) ensureReady();
          }, { capture: true, passive: true });
          addEventListener('mousedown', event => {
            if (!event.isTrusted || event.button !== 0) return;
            down = null; active = false; suppressClick = false;
            if (event.metaKey || event.ctrlKey) return;
            const path = event.composedPath();
            // Linked images retain WebKit's image drag, as do selections and editors.
            if (path.some(node => node.nodeType === 1 &&
                (node.matches('img, picture, svg, canvas, video, audio, input, textarea, select') ||
                 node.isContentEditable))) return;
            if (!getSelection()?.isCollapsed) return;
            const link = path.find(isAnchor);
            if (!link || link.hasAttribute('download')) return;
            const href = destination(link);
            if (!href) return;
            ensureReady();
            if (enabled !== null && enabled === event.altKey) return;
            down = { linkRef: new WeakRef(link), href, x: event.clientX, y: event.clientY, altKey: event.altKey };
          }, { capture: true, passive: true });
          addEventListener('dragstart', event => {
            if (!event.isTrusted) return;
            const downLink = down?.linkRef?.deref() ?? null;
            if (down && enabled !== null && enabled !== down.altKey &&
                downLink && downLink.isConnected && destination(downLink) === down.href &&
                !(event.target instanceof HTMLImageElement) && getSelection()?.isCollapsed) {
              // Cancel only the chosen link's native URL drag, before AppKit starts it.
              event.preventDefault();
              if (active) return;
              active = true; suppressClick = true;
              ensureReady();
              post('begin', { href: down.href, label: (downLink.textContent || '').trim().slice(0, 160),
                deltaX: event.clientX - down.x, deltaY: event.clientY - down.y });
              return;
            }
            const link = draggedLink(event);
            const href = link && destination(link);
            if (!href) return;
            post('externalDrag', { href, label: (link.textContent || '').trim().slice(0, 160) });
          }, { capture: true, passive: false });
          addEventListener('mouseup', () => { if (!active) down = null; }, { capture: true, passive: true });
          addEventListener('dragend', () => { down = null; active = false; }, { capture: true, passive: true });
          addEventListener('click', event => {
            if (!event.isTrusted || !suppressClick) return;
            event.preventDefault();
            event.stopImmediatePropagation();
          }, { capture: true, passive: false });
          addEventListener('pagehide', () => {
            if (didSignalReady || active) post('retire');
            didSignalReady = false; down = null; active = false;
          }, { capture: true, passive: true });
          addEventListener('pageshow', event => {
            if (event.persisted) { didSignalReady = false; enabled = null; }
          }, { capture: true, passive: true });
        })();
        """#
}
