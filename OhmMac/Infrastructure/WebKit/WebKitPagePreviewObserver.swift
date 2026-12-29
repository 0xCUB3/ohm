import Foundation
import WebKit

/// WebKit adapter installing and tearing down the lightweight isolated-world dirty observer
/// used by `OhmPagePreviewCoordinator` only while a non-private, unlocked page is watched.
@MainActor
final class WebKitPagePreviewObserver {
    // MARK: - Types

    private struct WeakWebView {
        weak var view: WKWebView?
        init(_ view: WKWebView) { self.view = view }
    }

    private final class ControllerDirtyHandler: NSObject, WKScriptMessageHandler {
        private var views: [UUID: WeakWebView] = [:]
        private var onDirty: (@MainActor (UUID) -> Void)?

        init(onDirty: @escaping @MainActor (UUID) -> Void) {
            self.onDirty = onDirty
        }

        var isEmpty: Bool {
            prune()
            return views.isEmpty
        }

        func register(pageID: UUID, webView: WKWebView) {
            views[pageID] = WeakWebView(webView)
        }

        func unregister(pageID: UUID) {
            views.removeValue(forKey: pageID)
            prune()
        }

        private func prune() {
            views = views.filter { $0.value.view != nil }
        }

        func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            MainActor.assumeIsolated {
                guard let onDirty, message.frameInfo.isMainFrame, let sourceView = message.webView else { return }
                prune()
                for (pageID, box) in views where box.view === sourceView {
                    onDirty(pageID)
                    return
                }
            }
        }

        func stop() {
            views.removeAll()
            onDirty = nil
        }
    }

    // MARK: - Static Variables

    static let shared = WebKitPagePreviewObserver()
    static let handlerName = "ohmPreviewDirty"

    /// Reports only a coalesced boolean dirty signal (never DOM contents, text, or URLs).
    private static let observerScript = """
        (() => {
          if (window.__ohmPreviewObserver) return;
          const post = () => {
            try { window.webkit?.messageHandlers?.ohmPreviewDirty?.postMessage(true); } catch (_) {}
          };
          let mutTimer = null;
          const scheduleMut = () => {
            if (mutTimer) return;
            mutTimer = setTimeout(() => { mutTimer = null; post(); }, 250);
          };
          let mediaTimer = null;
          const onTimeUpdate = (e) => {
            const el = e && e.target;
            if (!el || el.paused || el.ended) return;
            if (mediaTimer) return;
            mediaTimer = setTimeout(() => { mediaTimer = null; post(); }, 500);
          };
          const armedAt = Date.now() + 400;
          const onResize = () => {
            if (Date.now() < armedAt) return;
            scheduleMut();
          };
          const mo = new MutationObserver(scheduleMut);
          if (document.documentElement) {
            mo.observe(document.documentElement, { subtree: true, childList: true, characterData: true, attributes: true });
          }
          window.addEventListener('scroll', scheduleMut, { passive: true, capture: true });
          window.addEventListener('resize', onResize, { passive: true });
          document.addEventListener('timeupdate', onTimeUpdate, { passive: true, capture: true });
          window.__ohmPreviewObserver = {
            stop() {
              try { mo.disconnect(); } catch (_) {}
              if (mutTimer) clearTimeout(mutTimer);
              if (mediaTimer) clearTimeout(mediaTimer);
              window.removeEventListener('scroll', scheduleMut, { capture: true });
              window.removeEventListener('resize', onResize);
              document.removeEventListener('timeupdate', onTimeUpdate, { capture: true });
              delete window.__ohmPreviewObserver;
            }
          };
        })();
        """

    private static let teardownScript = "try { window.__ohmPreviewObserver?.stop(); } catch (_) {}"

    // MARK: - Variables

    private var observedPages: [UUID: WKWebView] = [:]
    private var controllerHandlers: [ObjectIdentifier: ControllerDirtyHandler] = [:]

    // MARK: - Actions

    func observe(_ page: BrowserPage, onDirty: @escaping @MainActor (UUID) -> Void) {
        let pageID = page.enginePage.id
        guard !page.isPrivateBrowsing, let webView = page.webKitView else {
            stopObserving(pageID)
            return
        }
        if observedPages[pageID] === webView { return }
        if observedPages[pageID] != nil { stopObserving(pageID) }
        let controller = webView.configuration.userContentController
        let key = ObjectIdentifier(controller)
        let handler: ControllerDirtyHandler
        if let existing = controllerHandlers[key] {
            handler = existing
        } else {
            handler = ControllerDirtyHandler(onDirty: onDirty)
            controllerHandlers[key] = handler
            controller.removeScriptMessageHandler(
                forName: Self.handlerName, contentWorld: WebKitPageAgents.agentWorld)
            controller.add(handler, contentWorld: WebKitPageAgents.agentWorld, name: Self.handlerName)
        }
        handler.register(pageID: pageID, webView: webView)
        observedPages[pageID] = webView
        inject(into: webView)
    }

    func reinstall(for pageID: UUID) {
        guard let webView = observedPages[pageID] else { return }
        inject(into: webView)
    }

    func stopObserving(_ pageID: UUID) {
        guard let existing = observedPages.removeValue(forKey: pageID) else { return }
        let controller = existing.configuration.userContentController
        let key = ObjectIdentifier(controller)
        if let handler = controllerHandlers[key] {
            handler.unregister(pageID: pageID)
            if handler.isEmpty {
                handler.stop()
                controllerHandlers.removeValue(forKey: key)
                controller.removeScriptMessageHandler(
                    forName: Self.handlerName, contentWorld: WebKitPageAgents.agentWorld)
            }
        }
        existing.evaluateJavaScript(Self.teardownScript, in: nil, in: WebKitPageAgents.agentWorld) { _ in }
    }

    private func inject(into webView: WKWebView) {
        webView.evaluateJavaScript(Self.observerScript, in: nil, in: WebKitPageAgents.agentWorld) { _ in }
    }
}
