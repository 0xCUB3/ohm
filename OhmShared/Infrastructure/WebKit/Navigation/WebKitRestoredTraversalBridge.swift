import WebKit

/// Lets a page that WebKit restored from saved history hear its own Back and
/// Forward. When a page moves within its document to an entry restored from
/// saved session state, WebKit sends `popstate` but no Navigation API
/// `navigate` event, so a site that routes on `navigate`, as Reddit does, keeps
/// showing the page it left while its address and history move back.
///
/// The bridge notices a `popstate` that no traverse announced and replays the
/// move as a replace to the same address, which the site's router intercepts
/// and renders. Its own listener, added after the site's, intercepts the
/// replay too, so the replay never reloads the page, and asks for no scroll or
/// focus change, so the page keeps the position WebKit restored and the focus
/// it set. A replace drops the entry's classic `history.state`, so an entry
/// that keeps some, as popstate routers do, is left as it is: those sites
/// render on `popstate` already.
///
/// It runs in Ohm's world, which the page's scripts cannot reach, and
/// only in web views that restore saved history, where WebKit drops the event.
@MainActor
enum WebKitRestoredTraversalBridge {
    // MARK: - Static Variables

    static let contentWorld = WKContentWorld.ohm

    static let source = #"""
        (() => {
          "use strict";
          const navigation = globalThis.navigation;
          if (!navigation) {
            return;
          }
          const addListener = EventTarget.prototype.addEventListener;
          const removeListener = EventTarget.prototype.removeEventListener;
          const normalizeURL = (raw) => {
            try {
              const parsed = new URL(raw, location.href);
              parsed.hash = "";
              return parsed.href;
            } catch (_) {
              return raw;
            }
          };
          // Capture restored keys eagerly at document start so entries pushed
          // before the first traversal never leak into the restored set.
          let restoredKeys;
          try {
            restoredKeys = new Set(navigation.entries().map((entry) => entry.key));
          } catch (_) {
            restoredKeys = new Set();
          }
          let previousURL = normalizeURL(location.href);
          let lastURL = previousURL;
          let announced = null;
          let replaying = false;
          addListener.call(navigation, "navigate", (event) => {
            if (event.navigationType !== "traverse") {
              return;
            }
            const traversal = { url: normalizeURL(event.destination.url) };
            announced = traversal;
            addListener.call(event.signal, "abort", () => {
              if (announced === traversal) {
                announced = null;
              }
            });
          });
          // currententrychange fires before popstate during a traversal; keep
          // previousURL pointing at the departed URL so popstate can detect
          // missed cross-URL traversals.
          addListener.call(navigation, "currententrychange", (event) => {
            if (replaying) {
              return;
            }
            const nextURL = normalizeURL(location.href);
            if (event.navigationType === "push" || event.navigationType === "replace") {
              previousURL = nextURL;
            } else if (event.from?.url) {
              previousURL = normalizeURL(event.from.url);
            } else if (nextURL !== lastURL) {
              previousURL = lastURL;
            }
            lastURL = nextURL;
          });
          let keepInDocument = null;
          const finish = () => {
            replaying = false;
            if (keepInDocument) {
              removeListener.call(navigation, "navigate", keepInDocument);
              keepInDocument = null;
            }
          };
          const cleanup = new MessageChannel();
          cleanup.port1.onmessage = finish;
          let missed = null;
          const replay = () => {
            const target = missed;
            missed = null;
            const current = navigation.currentEntry;
            if (
              replaying || !target || !current || current.id !== target.id
              || history.state !== null || navigation.transition
              || normalizeURL(location.href) !== target.url
              || !restoredKeys.has(current.key)
            ) {
              return;
            }
            const destination = location.href;
            keepInDocument = (event) => {
              if (!replaying || event.navigationType !== "replace" || normalizeURL(event.destination.url) !== target.url) {
                return;
              }
              finish();
              if (event.canIntercept) {
                event.intercept();
              } else {
                event.preventDefault();
              }
            };
            addListener.call(navigation, "navigate", keepInDocument);
            replaying = true;
            let state;
            try {
              state = current.getState();
            } catch (_) {}
            try {
              const result = navigation.navigate(destination, { history: "replace", state });
              result.committed.catch(() => {});
              result.finished.catch(() => {});
            } catch (_) {}
            cleanup.port2.postMessage(null);
          };
          const channel = new MessageChannel();
          channel.port1.onmessage = replay;
          addListener.call(globalThis, "popstate", (event) => {
            const currentURL = normalizeURL(location.href);
            const sameDocument = currentURL === previousURL;
            previousURL = currentURL;
            lastURL = currentURL;
            const wasMissed = !sameDocument && announced?.url !== currentURL;
            announced = null;
            const current = navigation.currentEntry;
            if (
              wasMissed && !event.defaultPrevented && event.state === null && history.state === null
              && !navigation.transition && current && restoredKeys.has(current.key)
            ) {
              missed = { id: current.id, url: currentURL };
              channel.port2.postMessage(null);
            }
          });
        })();
        """#

    // MARK: - Actions - Installing

    #if os(macOS)
        private static let removeUserScriptSelector = NSSelectorFromString("_removeUserScript:")
    #endif

    private static let userScript = WKUserScript(
        source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: contentWorld)

    /// Installs the bridge in `userContentController`, before its web view
    /// restores saved history, so the restored document runs it from its start.
    static func install(in userContentController: WKUserContentController) {
        userContentController.addUserScript(userScript)
    }

    /// Removes the bridge once the web view leaves its restored history.
    static func remove(from userContentController: WKUserContentController) {
        #if os(macOS)
            if userContentController.responds(to: removeUserScriptSelector) {
                userContentController.perform(removeUserScriptSelector, with: userScript)
                return
            }
        #endif
        let others = userContentController.userScripts.filter { $0 !== userScript }
        guard others.count != userContentController.userScripts.count else { return }
        userContentController.removeAllUserScripts()
        let kept = userContentController.userScripts
        others.filter { script in !kept.contains { $0 === script } }.forEach(userContentController.addUserScript)
    }
}
