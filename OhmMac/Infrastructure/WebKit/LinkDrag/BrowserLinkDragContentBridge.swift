import WebKit

@MainActor
enum BrowserLinkDragContentBridge {
    static let name = "ohmLinkDrag"
    static let world = WKContentWorld.world(name: "com.pauldavis.ohm.link-drag")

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
        controller.addUserScript(
            WKUserScript(
                source: source, injectionTime: .atDocumentStart,
                forMainFrameOnly: false, in: world
            ))
    }

    static let source = #"""
        (() => {
          "use strict";
          if (globalThis.__ohmLinkDrag) return;
          const documentID = `${Date.now()}-${Math.random()}`;
          let enabled = null, down = null, active = false, suppressClick = false;
          const post = (phase, fields = {}) => {
            try { webkit.messageHandlers.ohmLinkDrag.postMessage({
              version: 1, document: documentID, phase, ...fields
            }); } catch (_) {}
          };
          const destination = link => {
            try {
              const url = new URL(link.href, link.baseURI);
              if (!['https:', 'http:'].includes(url.protocol) || url.href.length > 8192) return null;
              return url.href;
            } catch (_) { return null; }
          };
          const draggedLink = event => {
            if (event.target instanceof Element) {
              const direct = event.target.closest('a[href], area[href]');
              if (direct) return direct;
            }
            return event.composedPath().find(
              node => node instanceof Element && node.matches('a[href], area[href]')
            ) || null;
          };
          globalThis.__ohmLinkDrag = {
            configure: (value, available) => { enabled = available ? value === true : null; }
          };
          addEventListener('mousedown', event => {
            if (!event.isTrusted || event.button !== 0) return;
            down = null; active = false; suppressClick = false;
            if (enabled === null || event.metaKey || event.ctrlKey) return;
            const path = event.composedPath();
            // Linked images retain WebKit's image drag, as do selections and editors.
            if (path.some(node => node instanceof Element &&
                (node.matches('img, picture, svg, canvas, video, audio, input, textarea, select') ||
                 node.isContentEditable))) return;
            if (!getSelection()?.isCollapsed) return;
            const link = path.find(node => node instanceof Element && node.matches('a[href], area[href]'));
            if (!link || link.hasAttribute('download')) return;
            const href = destination(link);
            if (!href || (enabled === event.altKey)) return;
            down = { link, href, x: event.clientX, y: event.clientY };
          }, { capture: true, passive: true });
          addEventListener('dragstart', event => {
            if (!event.isTrusted) return;
            if (down && down.link.isConnected && destination(down.link) === down.href &&
                !(event.target instanceof HTMLImageElement) && getSelection()?.isCollapsed) {
              // Cancel only the chosen link's native URL drag, before AppKit starts it.
              event.preventDefault();
              if (active) return;
              active = true; suppressClick = true;
              post('begin', { href: down.href, label: (down.link.textContent || '').trim().slice(0, 160),
                deltaX: event.clientX - down.x, deltaY: event.clientY - down.y });
              return;
            }
            const link = draggedLink(event);
            const href = link && destination(link);
            if (!href) return;
            post('externalDrag', { href, label: (link.textContent || '').trim().slice(0, 160) });
          }, { capture: true, passive: false });
          addEventListener('click', event => {
            if (!event.isTrusted || !suppressClick) return;
            event.preventDefault();
            event.stopImmediatePropagation();
          }, { capture: true, passive: false });
          addEventListener('pagehide', () => { post('retire'); down = null; active = false; },
            { capture: true, passive: true });
          addEventListener('pageshow', () => post('ready'), { capture: true, passive: true });
          post('ready');
        })();
        """#
}
