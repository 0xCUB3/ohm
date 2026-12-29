import WebKit

/// Makes the Chrome Web Store's install button work in WebKit's pages: it
/// reads Add to Ohm, or Remove once the page's Space has the extension.
/// The script runs in a world of its own, which the store's scripts cannot
/// reach, and does nothing on any other site.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionStorefront {
    // MARK: - Types

    private struct Request {
        let command: String
        let extensionID: String

        @MainActor init?(_ message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
                let command = body["command"] as? String, let id = body["id"] as? String,
                id == WebKitExtensionStorefront.listing(at: message.webView?.url)
            else { return nil }
            self.command = command
            extensionID = id
        }
    }

    // MARK: - Static Variables

    private nonisolated static let host = "chromewebstore.google.com"
    private static let handlerName = "ohmExtensionStore"
    private static let world = WKContentWorld.world(name: "OhmExtensionStore")
    private static let userScript = WKUserScript(
        source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)

    // MARK: - Variables

    private unowned let store: WebKitExtensionStore
    private let installed = NSHashTable<WKUserContentController>.weakObjects()

    // MARK: - Initializers

    init(store: WebKitExtensionStore) {
        self.store = store
    }

    // MARK: - Actions - Pages

    func install(in controller: WKUserContentController) {
        guard !installed.contains(controller) else { return }
        installed.add(controller)
        let proxy = BrowserScriptMessageProxy { [weak self] in self?.receive($0) }
        controller.add(proxy, contentWorld: Self.world, name: Self.handlerName)
        controller.addUserScript(Self.userScript)
    }

    /// Installs the storefront bridge on demand for Chrome Web Store pages and
    /// runs it immediately if the document is already loaded.
    func installIfNeeded(for url: URL?, on page: WebKitEnginePage) {
        guard url?.scheme == "https", url?.host() == Self.host else { return }
        let controller = page.webView.configuration.userContentController
        let wasInstalled = installed.contains(controller)
        if page.ownsUserContentController { install(in: controller) }
        guard !wasInstalled, installed.contains(controller) else { return }
        page.webView.evaluateJavaScript(Self.script, in: nil, in: Self.world) { _ in }
    }

    /// The extension a listing's address names: `/detail/<id>`, or
    /// `/detail/<name>/<id>` with its reviews or support page after it.
    nonisolated static func listing(at url: URL?) -> String? {
        guard let url, url.scheme == "https", url.host() == host else { return nil }
        let parts = url.pathComponents.dropFirst()
        guard parts.first == "detail" else { return nil }
        return parts.dropFirst().prefix(2).last { part in
            part.count == 32 && part.unicodeScalars.allSatisfy { ("a"..."p").contains($0) }
        }
    }

    private func receive(_ message: WKScriptMessage) {
        guard let request = Request(message), let webView = message.webView, let page = store.page(showing: webView)
        else { return }
        guard request.command != "show" else { return show(page) }
        Task {
            await store.extensions?.answerListing(
                request.extensionID, removes: request.command == "remove", on: page.id)
            show(page)
        }
    }

    /// Restates the button of every open listing.
    func refresh() {
        for page in store.livePages where Self.listing(at: page.webView.url) != nil { show(page) }
    }

    private func show(_ page: WebKitEnginePage) {
        guard let id = Self.listing(at: page.webView.url) else { return }
        guard let core = store.core, let extensions = store.extensions, let spaceID = core.state.pages[page.id]?.spaceID
        else { return }
        let installed = core.state.installedExtensions[page.profileID]?.contains { $0.id == id } == true
        page.webView.callAsyncJavaScript(
            "window.__ohmStore && window.__ohmStore.apply({ id, installed, busy })",
            arguments: ["id": id, "installed": installed, "busy": extensions.isInstalling(id, in: spaceID)], in: nil,
            in: Self.world)
    }

    // MARK: - Script

    private static let script = #"""
        (function() {
          if (location.hostname !== 'chromewebstore.google.com' || window.__ohmStore) { return; }
          function post(command, id) {
            try { webkit.messageHandlers.ohmExtensionStore.postMessage({ command: command, id: id }); } catch (_) {}
          }
          var labels = { install: 'Add to Ohm', installed: 'Added to Ohm',
                         remove: 'Remove from Ohm', busy: 'Installing…' };
          var state = { id: '', installed: false, busy: false };
          var adopted = null, hovering = false, pending = false;
          // The host's listing rule: /detail/<id> or /detail/<name>/<id>, optionally
          // followed by the listing's reviews or support page.
          function detailID() {
            var match = /^\/detail\/(?:[^\/]+\/)?([a-p]{32})(?:\/|$)/.exec(location.pathname);
            return match ? match[1] : '';
          }
          function label(button) { return button.querySelector('span[jsname="V67aGc"]') || button; }
          function text(node) { return (node.textContent || '').replace(/\s+/g, ' ').trim(); }
          // The store keeps the listing it navigated away from in the document and
          // only hides it, so anything that is not actually rendered is stale.
          function shown(element) {
            if (!element || !element.isConnected) return false;
            var rect = element.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
          }
          // The store words its button in the page's language, and some languages
          // leave Chrome out of it, so the button is known by what the store does
          // with it: it is the labelled control the store disables for a browser that
          // is not Chrome, or the one that names Chrome, Desktop (on narrow mobile
          // pages) or, once adopted, Ohm.
          function installButton(button) {
            var value = text(label(button));
            return value !== '' && (button.disabled || /chrome|desktop|ohm/i.test(value));
          }
          // The listing's own install button: the one in the section that carries the
          // extension's title, so a related listing's button is never adopted.
          function locate() {
            if (shown(adopted)) return adopted;
            adopted = null; hovering = false;
            if (!detailID()) return null;
            var headings = document.querySelectorAll('h1'), scope = null;
            for (var heading = 0; heading < headings.length; heading++) {
              if (!shown(headings[heading])) continue;
              scope = headings[heading].closest('section');
              break;
            }
            if (!scope) return null;
            var buttons = scope.querySelectorAll('button');
            for (var index = 0; index < buttons.length; index++) {
              var button = buttons[index];
              if (!shown(button) || !installButton(button)) continue;
              adopted = button;
              button.addEventListener('pointerenter', function() { hovering = true; render(); });
              button.addEventListener('pointerleave', function() { hovering = false; render(); });
              button.addEventListener('focus', function() { hovering = true; render(); });
              button.addEventListener('blur', function() { hovering = false; render(); });
              return button;
            }
            return null;
          }
          // The store's desktop layout keeps a minimum width wider than a Ohm page
          // card, which pushes the listing and its install button past the card's
          // edge. Releasing that minimum lets the store use its own narrow layout.
          function relax() {
            // The store keeps the listing it navigated away from, so each document can
            // hold more than one of these; every one of them has to be released.
            var elements = [document.body].concat(
                Array.prototype.slice.call(document.querySelectorAll('header, main')));
            for (var index = 0; index < elements.length; index++) {
              var element = elements[index];
              if (!element) continue;
              var minimum = parseFloat(getComputedStyle(element).minWidth);
              if (minimum > 0 && minimum > window.innerWidth) element.style.minWidth = 'auto';
            }
          }
          // Ohm installs extensions itself, so the store's prompts to switch to
          // Chrome are noise. Their wording follows the page's language, so each is
          // found from the action it offers: the dialog links to Chrome's download
          // page, and the listing's notice holds the store's Install Chrome button,
          // which the store's own analytics name 276336.
          var promptActions = '[role="dialog"] a[href^="https://www.google.com/chrome/"], ' +
                              'button[jslog^="276336;"]';
          // The outermost element around a notice's action that holds no other
          // control and no heading, so the listing around it is never affected.
          function notice(action) {
            var box = action;
            for (var parent = box.parentElement; parent && parent !== document.body;
                 parent = parent.parentElement) {
              if (parent.querySelector('h1, h2, h3') ||
                  parent.querySelectorAll('a[href], button').length > 1) break;
              box = parent;
            }
            return box;
          }
          function hidePrompts() {
            var actions = document.querySelectorAll(promptActions);
            for (var index = 0; index < actions.length; index++) {
              var box = actions[index].closest('[role="dialog"]') || notice(actions[index]);
              if (box.style.display !== 'none') box.style.display = 'none';
            }
            // Google's own bar adds a card for Chrome over the install button.
            var callout = document.querySelector('header iframe[name="callout"]');
            if (callout) callout.parentElement.style.display = 'none';
          }
          function render() {
            // The store moves between listings without a new document.
            var id = detailID();
            if (id !== state.id) { state.id = id; state.installed = false; state.busy = false; if (id) post('show', id); }
            relax();
            hidePrompts();
            var button = locate();
            if (!button) return;
            var wanted = state.busy ? labels.busy
                : (state.installed ? (hovering ? labels.remove : labels.installed) : labels.install);
            var span = label(button);
            if (text(span) !== wanted) span.textContent = wanted;
            if (button.disabled) button.disabled = false;
            button.removeAttribute('disabled');
            button.setAttribute('aria-disabled', state.busy ? 'true' : 'false');
            button.setAttribute('aria-label', wanted);
            // The labels are Ohm's English, whatever the store's language, so
            // assistive technology reads them as English and a right-to-left page
            // keeps the progress label's ellipsis at its end.
            if (button.lang !== 'en') button.lang = 'en';
            if (button.dir !== 'ltr') button.dir = 'ltr';
          }
          function schedule() {
            if (pending) return;
            pending = true;
            var flush = function() { pending = false; render(); };
            if (document.hidden) setTimeout(flush, 0);
            else requestAnimationFrame(flush);
          }
          // Ohm asks before it adds anything, so the click never reaches the store's
          // own handler. The host checks the extension's name against the page's address.
          function request() {
            var id = detailID();
            if (!id || state.busy) return;
            var command = state.installed ? 'remove' : 'install';
            if (!state.installed) { state.busy = true; render(); }
            post(command, id);
          }
          document.addEventListener('click', function(event) {
            if (!event.isTrusted) return;
            var button = locate();
            var target = event.target;
            if (!button || !target || !(target === button || (target.nodeType === 1 && button.contains(target)))) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            request();
          }, true);
          window.addEventListener('resize', function() { schedule(); });
          window.addEventListener('popstate', function() { schedule(); });
          new MutationObserver(schedule).observe(document.documentElement,
              { childList: true, subtree: true, characterData: true });
          window.__ohmStore = {
            apply: function(next) {
              if (!next || next.id !== detailID()) return;
              state.id = next.id;
              state.installed = !!next.installed;
              state.busy = !!next.busy;
              render();
            }
          };
          render();
        })();
        """#
}
