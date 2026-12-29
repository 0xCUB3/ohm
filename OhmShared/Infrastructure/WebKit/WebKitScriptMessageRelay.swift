import Foundation
import WebKit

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
        sharedPageScript: WKUserScript? = nil,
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
        if let sharedPageScript {
            userContentController.addUserScript(
                WKUserScript(
                    source: pageHandshakePreamble(handshakeNonce: handshakeNonce),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: forMainFrameOnly,
                    in: .page
                )
            )
            userContentController.addUserScript(sharedPageScript)
        } else {
            userContentController.addUserScript(
                WKUserScript(
                    source: pageSource(handshakeNonce: handshakeNonce),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: forMainFrameOnly,
                    in: .page
                )
            )
        }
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

    func pageHandshakePreamble(handshakeNonce: String) -> String {
        let initEvent = jsonStringLiteral("\(eventPrefix)-init")
        let handshakeEvent = jsonStringLiteral("\(eventPrefix)-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("\(eventPrefix)-rdy-\(handshakeNonce)")
        return """
            (() => {
              "use strict";
              const INIT_EVENT = \(initEvent);
              const HANDSHAKE_EVENT = \(handshakeEvent);
              const READY_EVENT = \(readyEvent);
              const add = EventTarget.prototype.addEventListener;
              const remove = EventTarget.prototype.removeEventListener;
              const stop = Event.prototype.stopImmediatePropagation;
              const detailOf = Object.getOwnPropertyDescriptor(CustomEvent.prototype, "detail")?.get;
              const onInit = (ev) => {
                stop.call(ev);
                remove.call(document, INIT_EVENT, onInit, true);
                const deliver = detailOf ? detailOf.call(ev) : ev.detail;
                if (typeof deliver === "function") deliver(HANDSHAKE_EVENT, READY_EVENT);
              };
              add.call(document, INIT_EVENT, onInit, { capture: true });
            })();
            """
    }

    func sharedPageBodySource() -> String {
        let initEvent = jsonStringLiteral("\(eventPrefix)-init")
        let setup = """
            const INIT_EVENT = \(initEvent);
              let HANDSHAKE_EVENT = null;
              let READY_EVENT = null;
              const add = EventTarget.prototype.addEventListener;
              const remove = EventTarget.prototype.removeEventListener;
              const dispatch = EventTarget.prototype.dispatchEvent;
              const stop = Event.prototype.stopImmediatePropagation;
              const CE = CustomEvent;
              const stringify = JSON.stringify;
              const parse = JSON.parse;
              const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
              dispatch.call(document, new CE(INIT_EVENT, {
                detail(handshake, ready) {
                  HANDSHAKE_EVENT = handshake;
                  READY_EVENT = ready;
                }
              }));
              if (!HANDSHAKE_EVENT || !READY_EVENT) return;
            """
        return source.replacingOccurrences(of: Self.pageHandshakePlaceholder, with: pageRelayBody(setup: setup))
    }

    func pageSource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("\(eventPrefix)-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("\(eventPrefix)-rdy-\(handshakeNonce)")
        let setup = """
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
            """
        return source.replacingOccurrences(of: Self.pageHandshakePlaceholder, with: pageRelayBody(setup: setup))
    }

    private func pageRelayBody(setup: String) -> String {
        let overflowBranch =
            dropsOldestWhenFull
            ? "if (pendingToRelay.length >= \(pageQueueLimit)) pendingToRelay.shift(); pendingToRelay.push(payload);"
            : "if (pendingToRelay.length < \(pageQueueLimit)) pendingToRelay.push(payload);"
        return """
            \(setup)
              // Bound before any page script runs: a relay may start long after, and
              // a page that replaced `crypto` by then must not choose its channels.
              const nativeCrypto = globalThis.crypto;
              const nativeUUID = nativeCrypto.randomUUID?.bind(nativeCrypto);
              const fillRandom = nativeUUID ? null : nativeCrypto.getRandomValues.bind(nativeCrypto);
              const Bytes = Uint8Array;
              const randomName = () => {
                if (nativeUUID) return nativeUUID();
                const bytes = fillRandom(new Bytes(16)), digits = "0123456789abcdef";
                let name = "";
                for (let i = 0; i < 16; i++) name += digits[bytes[i] >> 4] + digits[bytes[i] & 15];
                return name;
              };
              let reqEvent = null;
              let resEvent = null;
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
                reqEvent = randomName();
                resEvent = randomName();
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
    }

    private func jsonStringLiteral(_ value: String) -> String {
        BrowserContentMessage.jsonStringLiteral(value) ?? "\"\""
    }
}
