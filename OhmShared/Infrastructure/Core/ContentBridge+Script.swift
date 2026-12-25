import Foundation
#if canImport(WebKit)
    import WebKit
#endif

extension ContentBridge {
    // MARK: - Actions - Script

    /// Returns this bridge's canonical JavaScript source from the portable
    /// core, including debug testing hooks when requested.
    nonisolated func script(includeTestingHooks: Bool = false) -> ContentBridgeScript {
        do {
            return try OhmKernel.answer(
                ContentBridgeSource(bridge: self, includeTestingHooks: includeTestingHooks))
        } catch {
            preconditionFailure("The core could not serve the '\(name)' content bridge: \(error)")
        }
    }

    /// The bridge packaged as a `BrowserContentScript` for any engine running
    /// Ohm's isolated content bridges.
    nonisolated func contentScript(includeTestingHooks: Bool = false) -> BrowserContentScript {
        let resolved = script(includeTestingHooks: includeTestingHooks)
        return BrowserContentScript(
            source: resolved.source,
            handlerName: resolved.handlerName,
            mainFrameOnly: resolved.mainFrameOnly
        )
    }
}

#if canImport(WebKit)
    /// Pairs an isolated-world `WKScriptMessageHandler` relay with a page-world
    /// shim that communicates over randomized per-install DOM CustomEvents, so
    /// page script never sees `webkit.messageHandlers`.
    @MainActor
    struct WebKitScriptMessageRelay {
        // MARK: - Static Variables

        static let pageHandshakePlaceholder = "__OHM_RELAY_PAGE_HANDSHAKE__"

        // MARK: - Variables

        let messageHandlerName: String
        let contentWorld = WKContentWorld.ohm
        let eventPrefix: String
        let installedFlag: String
        let forMainFrameOnly: Bool
        let relayGlobal: String?
        let relayQueueLimit: Int
        let relayMethods: String?
        let pageQueueLimit: Int
        let dropsOldestWhenFull: Bool
        let source: String

        // MARK: - Initializers

        init(
            messageHandlerName: String,
            eventPrefix: String,
            installedFlag: String,
            forMainFrameOnly: Bool = true,
            relayGlobal: String? = nil,
            relayQueueLimit: Int = 32,
            relayMethods: String? = nil,
            pageQueueLimit: Int,
            dropsOldestWhenFull: Bool = false,
            source: String
        ) {
            self.messageHandlerName = messageHandlerName
            self.eventPrefix = eventPrefix
            self.installedFlag = installedFlag
            self.forMainFrameOnly = forMainFrameOnly
            self.relayGlobal = relayGlobal
            self.relayQueueLimit = relayQueueLimit
            self.relayMethods = relayMethods
            self.pageQueueLimit = pageQueueLimit
            self.dropsOldestWhenFull = dropsOldestWhenFull
            self.source = source
        }

        // MARK: - Actions - Installation

        func install(
            in userContentController: WKUserContentController,
            receive: @escaping @MainActor (WKScriptMessage) -> Void
        ) -> BrowserScriptMessageProxy {
            let handshakeNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let proxy = BrowserScriptMessageProxy(receive: receive)
            userContentController.add(proxy, contentWorld: contentWorld, name: messageHandlerName)
            userContentController.addUserScript(
                WKUserScript(
                    source: relaySource(handshakeNonce: handshakeNonce),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: forMainFrameOnly,
                    in: contentWorld
                )
            )
            userContentController.addUserScript(
                WKUserScript(
                    source: pageSource(handshakeNonce: handshakeNonce),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: forMainFrameOnly,
                    in: .page
                )
            )
            return proxy
        }

        // MARK: - Actions - Script Generation

        func relaySource(handshakeNonce: String) -> String {
            let handshakeEvent = jsonStringLiteral("\(eventPrefix)-hs-\(handshakeNonce)")
            let readyEvent = jsonStringLiteral("\(eventPrefix)-rdy-\(handshakeNonce)")
            let pageDispatchSetup: String
            let onAck: String
            let exposeGlobal: String
            if let relayGlobal {
                let methods = relayMethods ?? "receive: dispatchToPage"
                pageDispatchSetup = """
                      let resEvent = null;
                      const pendingToPage = [];
                      const dispatchToPage = (payload) => {
                        if (!resEvent) {
                          if (pendingToPage.length < \(relayQueueLimit)) pendingToPage.push(payload);
                          return;
                        }
                        try { dispatch.call(document, new CE(resEvent, { detail: stringify(payload) })); } catch (_) {}
                      };
                    """
                onAck = """
                        resEvent = info.resEvent;
                        dispatchToPage({ __ohmAck: true });
                        while (pendingToPage.length) dispatchToPage(pendingToPage.shift());
                    """
                exposeGlobal = """
                      Object.defineProperty(globalThis, \(jsonStringLiteral(relayGlobal)), {
                        value: Object.freeze({
                          \(methods)
                        }),
                        configurable: false,
                        enumerable: false,
                        writable: false
                      });
                    """
            } else {
                pageDispatchSetup = ""
                onAck =
                    "    dispatch.call(document, new CE(info.resEvent, { detail: stringify({ __ohmAck: true }) }));"
                exposeGlobal = ""
            }
            return """
                (() => {
                  "use strict";
                  if (globalThis.\(installedFlag)) return;
                  globalThis.\(installedFlag) = true;
                  const HANDSHAKE_EVENT = \(handshakeEvent);
                  const READY_EVENT = \(readyEvent);
                  const handler = webkit.messageHandlers.\(messageHandlerName);
                  if (!handler || typeof handler.postMessage !== "function") return;
                  const add = EventTarget.prototype.addEventListener;
                  const remove = EventTarget.prototype.removeEventListener;
                  const dispatch = EventTarget.prototype.dispatchEvent;
                  const stop = Event.prototype.stopImmediatePropagation;
                  const CE = CustomEvent;
                  const parse = JSON.parse;
                  const stringify = JSON.stringify;
                  const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
                  const readDetail = (ev) => {
                    const raw = detailOf ? detailOf.call(ev) : ev.detail;
                    return typeof raw === "string" ? parse(raw) : raw;
                  };
                  let active = false;
                \(pageDispatchSetup)
                  const forwardRequest = (reqEv) => {
                    stop.call(reqEv);
                    try {
                      const payload = readDetail(reqEv);
                      if (payload && typeof payload === "object") handler.postMessage(payload);
                    } catch (_) {}
                  };
                  const onHandshake = (ev) => {
                    stop.call(ev);
                    if (active) return;
                    let info;
                    try { info = readDetail(ev); } catch (_) { return; }
                    if (!info || typeof info.reqEvent !== "string" || !info.reqEvent) return;
                    if (typeof info.resEvent !== "string" || !info.resEvent) return;
                    active = true;
                    remove.call(document, HANDSHAKE_EVENT, onHandshake, true);
                    add.call(document, info.reqEvent, forwardRequest, { capture: true });
                \(onAck)
                  };
                  add.call(document, HANDSHAKE_EVENT, onHandshake, { capture: true });
                  dispatch.call(document, new CE(READY_EVENT));
                \(exposeGlobal)
                })();
                """
        }

        func pageSource(handshakeNonce: String) -> String {
            let handshakeEvent = jsonStringLiteral("\(eventPrefix)-hs-\(handshakeNonce)")
            let readyEvent = jsonStringLiteral("\(eventPrefix)-rdy-\(handshakeNonce)")
            let overflowBranch =
                dropsOldestWhenFull
                ? "if (pendingToRelay.length >= \(pageQueueLimit)) pendingToRelay.shift(); pendingToRelay.push(payload);"
                : "if (pendingToRelay.length < \(pageQueueLimit)) pendingToRelay.push(payload);"
            let handshake = """
                const HANDSHAKE_EVENT = \(handshakeEvent);
                  const READY_EVENT = \(readyEvent);
                  const add = EventTarget.prototype.addEventListener;
                  const remove = EventTarget.prototype.removeEventListener;
                  const dispatch = EventTarget.prototype.dispatchEvent;
                  const stop = Event.prototype.stopImmediatePropagation;
                  const CE = CustomEvent;
                  const stringify = JSON.stringify;
                  const parse = JSON.parse;
                  const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
                  const randomName = () => {
                    if (typeof globalThis.crypto?.randomUUID === "function") return globalThis.crypto.randomUUID();
                    const bytes = new Uint8Array(16);
                    globalThis.crypto.getRandomValues(bytes);
                    return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
                  };
                  const reqEvent = randomName();
                  const resEvent = randomName();
                  let relayReady = false;
                  const pendingToRelay = [];
                  const dispatchToRelay = (payload) => {
                    try { dispatch.call(document, new CE(reqEvent, { detail: stringify(payload) })); } catch (_) {}
                  };
                  const sendToRelay = (payload) => {
                    if (!relayReady) { \(overflowBranch) return; }
                    dispatchToRelay(payload);
                  };
                  const startRelay = (onMessage) => {
                    const sendHandshake = () => {
                      dispatch.call(document, new CE(HANDSHAKE_EVENT, { detail: stringify({ reqEvent, resEvent }) }));
                    };
                    const onRelayReady = (ev) => {
                      stop.call(ev);
                      remove.call(document, READY_EVENT, onRelayReady, true);
                      if (!relayReady) sendHandshake();
                    };
                    const onResponse = (ev) => {
                      stop.call(ev);
                      try {
                        const raw = detailOf ? detailOf.call(ev) : ev.detail;
                        const message = typeof raw === "string" ? parse(raw) : raw;
                        if (message && message.__ohmAck === true) {
                          relayReady = true;
                          remove.call(document, READY_EVENT, onRelayReady, true);
                          if (!onMessage) remove.call(document, resEvent, onResponse, true);
                          while (pendingToRelay.length) dispatchToRelay(pendingToRelay.shift());
                          return;
                        }
                        if (onMessage) onMessage(message);
                      } catch (_) {}
                    };
                    add.call(document, READY_EVENT, onRelayReady, { capture: true });
                    add.call(document, resEvent, onResponse, { capture: true });
                    sendHandshake();
                  };
                """
            return source.replacingOccurrences(of: Self.pageHandshakePlaceholder, with: handshake)
        }

        private func jsonStringLiteral(_ value: String) -> String {
            BrowserContentMessage.jsonStringLiteral(value) ?? "\"\""
        }
    }
#endif
