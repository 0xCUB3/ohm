import Foundation
import WebKit

@MainActor
enum BrowserMediaSessionContentBridge {
    static let messageHandlerName = "ohmMediaSession"
    static let contentWorld = WKContentWorld.ohm

    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        let handshakeNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let proxy = BrowserScriptMessageProxy(receive: receive)
        userContentController.add(
            proxy,
            contentWorld: contentWorld,
            name: messageHandlerName
        )
        userContentController.addUserScript(
            WKUserScript(
                source: relaySource(handshakeNonce: handshakeNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: contentWorld
            )
        )
        userContentController.addUserScript(
            WKUserScript(
                source: pageSource(handshakeNonce: handshakeNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            )
        )
        return proxy
    }

    static func relaySource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("ohm-ms-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-ms-rdy-\(handshakeNonce)")
        return """
            (() => {
              "use strict";
              if (globalThis.__ohmMediaSessionRelayInstalled) return;
              globalThis.__ohmMediaSessionRelayInstalled = true;
              const HANDSHAKE_EVENT = \(handshakeEvent);
              const READY_EVENT = \(readyEvent);
              const handler = webkit.messageHandlers.ohmMediaSession;
              if (!handler || typeof handler.postMessage !== "function") return;
              const add = EventTarget.prototype.addEventListener;
              const remove = EventTarget.prototype.removeEventListener;
              const dispatch = EventTarget.prototype.dispatchEvent;
              const stop = Event.prototype.stopImmediatePropagation;
              const CE = CustomEvent;
              const parse = JSON.parse;
              const stringify = JSON.stringify;
              const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
              let resEvent = null;
              let active = false;
              const pendingToPage = [];

              const dispatchToPage = (payload) => {
                if (!resEvent) {
                  if (pendingToPage.length < 16) pendingToPage.push(payload);
                  return;
                }
                try {
                  dispatch.call(document, new CE(resEvent, { detail: stringify(payload) }));
                } catch (_) {}
              };

              const onHandshake = (ev) => {
                stop.call(ev);
                if (active) return;
                let info;
                try {
                  const raw = detailOf ? detailOf.call(ev) : ev.detail;
                  info = typeof raw === "string" ? parse(raw) : raw;
                } catch (_) {
                  return;
                }
                if (!info || typeof info.reqEvent !== "string" || !info.reqEvent) return;
                if (typeof info.resEvent !== "string" || !info.resEvent) return;
                resEvent = info.resEvent;
                active = true;
                remove.call(document, HANDSHAKE_EVENT, onHandshake, true);
                add.call(document, info.reqEvent, (reqEv) => {
                  stop.call(reqEv);
                  try {
                    const raw = detailOf ? detailOf.call(reqEv) : reqEv.detail;
                    const payload = typeof raw === "string" ? parse(raw) : raw;
                    if (payload && typeof payload === "object") handler.postMessage(payload);
                  } catch (_) {}
                }, { capture: true });
                dispatchToPage({ __ohmAck: true });
                while (pendingToPage.length) {
                  dispatchToPage(pendingToPage.shift());
                }
              };
              add.call(document, HANDSHAKE_EVENT, onHandshake, { capture: true });
              dispatch.call(document, new CE(READY_EVENT));

              Object.defineProperty(globalThis, "__ohmMediaSessionRelay", {
                value: Object.freeze({
                  activate(identifier) {
                    dispatchToPage({ command: "activate", documentIdentifier: identifier });
                  },
                  emit() {
                    dispatchToPage({ command: "emit" });
                  },
                  perform(action, expectedDocumentIdentifier) {
                    dispatchToPage({
                      command: "perform",
                      action,
                      documentIdentifier: expectedDocumentIdentifier
                    });
                  },
                  setMuted(muted, expectedDocumentIdentifier) {
                    dispatchToPage({
                      command: "setMuted",
                      muted: muted === true,
                      documentIdentifier: expectedDocumentIdentifier
                    });
                  }
                }),
                configurable: false,
                enumerable: false,
                writable: false
              });
            })();
            """
    }

    static func pageSource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("ohm-ms-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-ms-rdy-\(handshakeNonce)")
        return
            source
            .replacingOccurrences(of: "__OHM_MS_HANDSHAKE_EVENT__", with: handshakeEvent)
            .replacingOccurrences(of: "__OHM_MS_READY_EVENT__", with: readyEvent)
    }

    private static func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
            let array = String(data: data, encoding: .utf8),
            array.count >= 2
        else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    static let source = #"""
        (() => {
          "use strict";
          const session = globalThis.navigator?.mediaSession;
          if (!session) return;

          const HANDSHAKE_EVENT = __OHM_MS_HANDSHAKE_EVENT__;
          const READY_EVENT = __OHM_MS_READY_EVENT__;
          const add = EventTarget.prototype.addEventListener;
          const remove = EventTarget.prototype.removeEventListener;
          const dispatch = EventTarget.prototype.dispatchEvent;
          const stop = Event.prototype.stopImmediatePropagation;
          const CE = CustomEvent;
          const stringify = JSON.stringify;
          const parse = JSON.parse;
          const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
          const randomName = () => {
            if (typeof globalThis.crypto?.randomUUID === "function") {
              return globalThis.crypto.randomUUID();
            }
            const bytes = new Uint8Array(16);
            globalThis.crypto.getRandomValues(bytes);
            return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
          };
          const reqEvent = randomName();
          const resEvent = randomName();
          let documentIdentifier = randomName();
          let relayReady = false;
          const pendingToRelay = [];
          const flushToRelay = () => {
            while (relayReady && pendingToRelay.length) {
              try {
                dispatch.call(document, new CE(reqEvent, {
                  detail: stringify(pendingToRelay.shift())
                }));
              } catch (_) {}
            }
          };
          const actionHandlers = new Map();
          const knownElements = new Set();
          let sequence = 0;
          let didObservePlayback = false;
          const qualifiedElements = new Map();
          const interacted = new WeakSet();
          const observedRoots = new WeakSet();
          let pageActive = true;
          let scheduled = false;
          let explicitPlaybackQualified = false;
          // What the page names waits a moment for the player it belongs to. A
          // site names its media for a preview too, as YouTube does for a
          // thumbnail the pointer rests on, and then plays that video muted.
          const holdMilliseconds = 2000;
          const sounded = new WeakSet();
          const previews = new WeakSet();
          let holdTimer = null;
          let previewed = null;
          let shown = { title: null, artist: null, album: null };
          let shownArtworkGeneration = 0;
          let shownArtworkDataURL = null;
          \#(BrowserMediaPlayerPolicyScript.source)
          let artworkGeneration = 0;
          let artworkSource = null;
          let artworkDataURL = null;
          let artworkAbortController = null;

          const cleanText = value => {
            if (typeof value !== "string") return null;
            const trimmed = value.trim();
            return trimmed && trimmed.length <= 512 ? trimmed : null;
          };

          const selectedArtworkSource = () => {
            const artwork = session.metadata?.artwork;
            if (!Array.isArray(artwork)) return null;
            let selected = null;
            let selectedArea = -1;
            for (const item of artwork) {
              const source = item?.src;
              if (typeof source === "string" && source.length <=
                  \#(BrowserMediaSessionPageEventDecoder.maximumArtworkSourceCharacters)) {
                const match = /^(\d+)x(\d+)$/i.exec(item?.sizes || "");
                const area = match ? Number(match[1]) * Number(match[2]) : 0;
                if (!selected || area > selectedArea) {
                  selected = source;
                  selectedArea = area;
                }
              }
            }
            return selected;
          };

          const encodedArtworkBlob = (canvas, type, quality) =>
            new Promise(resolve => canvas.toBlob(resolve, type, quality));

          const artworkDataURLFromBlob = blob => new Promise(resolve => {
            const fileReader = new FileReader();
            fileReader.onerror = () => resolve(null);
            fileReader.onload = () => resolve(fileReader.result);
            fileReader.readAsDataURL(blob);
          });

          const boundedOversizeArtwork = async (sourceBlob, generation) => {
            let bitmap;
            try {
              bitmap = await createImageBitmap(sourceBlob);
            } catch (_) {
              return null;
            }
            if (generation !== artworkGeneration) {
              bitmap.close?.();
              return null;
            }
            const scale = Math.min(
              1,
              \#(BrowserMediaSessionPageEventDecoder.maximumOversizeArtworkPixelSize)
                / Math.max(bitmap.width, bitmap.height)
            );
            const canvas = document.createElement("canvas");
            canvas.width = Math.max(1, Math.round(bitmap.width * scale));
            canvas.height = Math.max(1, Math.round(bitmap.height * scale));
            const context = canvas.getContext("2d", { alpha: true });
            if (!context) {
              bitmap.close?.();
              return null;
            }
            context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
            bitmap.close?.();
            let encoded = await encodedArtworkBlob(
              canvas,
              sourceBlob.type === "image/jpeg" ? "image/jpeg" : "image/png",
              0.92
            );
            if (encoded?.size > \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes)) {
              encoded = await encodedArtworkBlob(canvas, "image/jpeg", 0.86);
            }
            return encoded?.size <= \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes)
              ? encoded : null;
          };

          const readBoundedArtwork = async (response, generation) => {
            const type = response.headers.get("content-type")?.split(";", 1)[0]?.toLowerCase();
            if (!["image/png", "image/jpeg", "image/webp"].includes(type)) return;
            const declaredLength = Number(response.headers.get("content-length"));
            if (Number.isFinite(declaredLength)
                && declaredLength > \#(BrowserMediaSessionPageEventDecoder.maximumArtworkInputBytes)) return;
            const reader = response.body?.getReader();
            if (!reader) return;
            const chunks = [];
            let total = 0;
            while (true) {
              const part = await reader.read();
              if (part.done) break;
              total += part.value.byteLength;
              if (total > \#(BrowserMediaSessionPageEventDecoder.maximumArtworkInputBytes)) {
                await reader.cancel();
                return;
              }
              chunks.push(part.value);
            }
            if (generation !== artworkGeneration) return;
            const sourceBlob = new Blob(chunks, { type });
            // Ordinary artwork crosses the bridge byte-for-byte. Rasterize only
            // when the original cannot fit the bounded native payload.
            const retainedBlob = sourceBlob.size
              <= \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes)
              ? sourceBlob
              : await boundedOversizeArtwork(sourceBlob, generation);
            if (!retainedBlob || generation !== artworkGeneration) return;
            const dataURL = await artworkDataURLFromBlob(retainedBlob);
            if (generation !== artworkGeneration
                || typeof dataURL !== "string"
                || dataURL.length >
                    \#(BrowserMediaSessionPageEventDecoder.maximumArtworkDataURLCharacters)
                || !/^data:image\/(?:png|jpeg|webp);base64,/i.test(dataURL)) return;
            artworkDataURL = dataURL;
            if (generation === shownArtworkGeneration) shownArtworkDataURL = dataURL;
            post({});
          };

          const refreshArtwork = () => {
            const source = selectedArtworkSource();
            if (source === artworkSource) return;
            artworkSource = source;
            artworkDataURL = null;
            artworkGeneration += 1;
            artworkAbortController?.abort();
            artworkAbortController = null;
            if (!source) return;
            if (/^data:image\/(?:png|jpeg|webp);base64,/i.test(source)
                && source.length <=
                    \#(BrowserMediaSessionPageEventDecoder.maximumArtworkDataURLCharacters)) {
              artworkDataURL = source;
              return;
            }
            let url;
            try { url = new URL(source, globalThis.location.href); } catch (_) { return; }
            if (!["http:", "https:", "blob:", "data:"].includes(url.protocol)) return;
            const generation = artworkGeneration;
            artworkAbortController = new AbortController();
            fetch(url, {
              credentials: "same-origin",
              mode: "cors",
              signal: artworkAbortController.signal
            }).then(response => {
              if (!response.ok || generation !== artworkGeneration) return;
              return readBoundedArtwork(response, generation);
            }).catch(() => {});
          };

          const hasTransportHandlers = () => actionHandlers.has("play") && actionHandlers.has("pause");
          const hasExplicitAudioSession = () => hasTransportHandlers() && !!cleanText(session.metadata?.title);
          const mediaSource = element => element.currentSrc || element.src || "";
          const eligiblePlayer = element => {
            if (!element.isConnected || element.ended) return false;
            if (element instanceof HTMLVideoElement) {
              return element.readyState >= 2 && element.videoWidth > 0 && element.videoHeight > 0
                && !isDecorative(element) && hasPlayerControls(element, interacted.has(element));
            }
            return (!isDecorative(element) && hasPlayerControls(element, interacted.has(element)))
              || hasExplicitAudioSession();
          };
          const currentPlayers = () => {
            for (const element of knownElements) {
              if (!element.isConnected) {
                knownElements.delete(element);
                qualifiedElements.delete(element);
                continue;
              }
              if (previews.has(element)) {
                qualifiedElements.delete(element);
                continue;
              }
              const source = mediaSource(element);
              const prior = qualifiedElements.get(element);
              if (prior && (prior.source !== source || prior.stream !== element.srcObject)) {
                qualifiedElements.delete(element);
              }
              if (!eligiblePlayer(element)) {
                qualifiedElements.delete(element);
                continue;
              }
              // Video control eligibility is the same as PiP. Muted intentional
              // video remains valid; audio still needs audible playback to start.
              if (!element.paused && (element instanceof HTMLVideoElement || (!element.muted && element.volume > 0))) {
                qualifiedElements.set(element, { source, stream: element.srcObject });
              }
            }
            return Array.from(qualifiedElements.keys());
          };
          const hasExplicitNonElementPlayback = () => {
            if (didObservePlayback || knownElements.size > 0 || !hasExplicitAudioSession()) {
              explicitPlaybackQualified = false;
              return false;
            }
            if (session.playbackState === "playing") explicitPlaybackQualified = true;
            if (session.playbackState === "none") explicitPlaybackQualified = false;
            return explicitPlaybackQualified;
          };
          const isAudible = players => players.some(element =>
            !element.paused && !element.ended && !element.muted && element.volume > 0);

          const show = () => {
            clearTimeout(holdTimer);
            holdTimer = null;
            previewed = null;
            const metadata = session.metadata;
            shown = {
              title: cleanText(metadata?.title),
              artist: cleanText(metadata?.artist),
              album: cleanText(metadata?.album)
            };
            shownArtworkGeneration = artworkGeneration;
            shownArtworkDataURL = artworkDataURL;
          };
          // No player claimed what the page named within the hold, as when the
          // page names the next song of a stream that plays on, so it shows.
          const hold = () => {
            previewed = null;
            if (holdTimer === null) {
              holdTimer = setTimeout(() => { show(); post({}); }, holdMilliseconds);
            }
          };
          const hasSound = media => !media.muted && media.volume > 0;
          // A player with sound shows what the page named for it. A video that
          // loads or starts without sound, never had any and was never used is a
          // preview: what the page named just before it is the preview's, until
          // the person gives that video sound or the page opens it in place.
          const claim = (media, type) => {
            if (hasSound(media)) {
              sounded.add(media);
              previews.delete(media);
              if (!media.paused && (holdTimer !== null || previewed === media)) show();
            } else if (holdTimer !== null && media instanceof HTMLVideoElement
                && ["loadedmetadata", "play", "playing"].includes(type)
                && !sounded.has(media) && !interacted.has(media)) {
              clearTimeout(holdTimer);
              holdTimer = null;
              previewed = media;
              previews.add(media);
            }
          };

          let lastPostedSignature = "";
          const post = extra => {
            // A player inserted since the last batch counts at once.
            if (discoveryTimer !== null) flushDiscovery();
            const players = currentPlayers();
            const explicit = hasExplicitNonElementPlayback();
            const active = pageActive && (players.length > 0 || explicit);
            const playbackState = players.length
              ? (players.some(element => !element.paused) ? "playing" : "paused")
              : (explicit ? session.playbackState : "none");
            const actions = new Set(actionHandlers.keys());
            if (players.length) { actions.add("play"); actions.add("pause"); }
            const isEmpty = !active && !extra?.invalidated && !shown.title && !shown.artist && !shown.album
              && !shownArtworkDataURL && playbackState === "none" && actions.size === 0;
            if (isEmpty && lastPostedSignature === "empty") return;
            lastPostedSignature = isEmpty ? "empty" : "";
            const payload = {
              version: 1,
              documentIdentifier,
              sequence: ++sequence,
              location: String(globalThis.location.href).slice(0, 4096),
              invalidated: false,
              active,
              title: shown.title,
              artist: shown.artist,
              album: shown.album,
              artworkDataURL: shownArtworkDataURL,
              playbackState,
              audible: isAudible(players),
              muted: players.length > 0 && players.every(element => element.muted),
              actions: Array.from(actions),
              ...extra
            };
            if (!relayReady) {
              if (pendingToRelay.length >= 16) pendingToRelay.shift();
              pendingToRelay.push(payload);
              return;
            }
            try {
              dispatch.call(document, new CE(reqEvent, { detail: stringify(payload) }));
            } catch (_) {}
          };

          const sessionProto = Object.getPrototypeOf(session);
          const wrapProperty = property => {
            let owner = sessionProto || session;
            let descriptor;
            while (owner && !descriptor) {
              descriptor = Object.getOwnPropertyDescriptor(owner, property);
              if (descriptor) break;
              owner = Object.getPrototypeOf(owner);
            }
            if (!owner || !descriptor?.get || !descriptor?.set) return;
            try {
              Object.defineProperty(owner, property, {
                configurable: descriptor.configurable,
                enumerable: descriptor.enumerable,
                get() { return descriptor.get.call(this); },
                set(value) {
                  descriptor.set.call(this, value);
                  if (this !== session) return;
                  queueMicrotask(() => {
                    if (property === "metadata") {
                      refreshArtwork();
                      hold();
                    }
                    post({});
                  });
                }
              });
            } catch (_) {}
          };

          let setActionOwner = sessionProto || session;
          let setActionDescriptor;
          while (setActionOwner && !setActionDescriptor) {
            setActionDescriptor = Object.getOwnPropertyDescriptor(setActionOwner, "setActionHandler");
            if (setActionDescriptor) break;
            setActionOwner = Object.getPrototypeOf(setActionOwner);
          }
          if (setActionOwner && typeof setActionDescriptor?.value === "function") {
            const nativeSetActionHandler = setActionDescriptor.value;
            const observedSetActionHandler = function setActionHandler(action, handler) {
              const result = Reflect.apply(nativeSetActionHandler, this, arguments);
              if (this === session && typeof action === "string") {
                if (typeof handler === "function") actionHandlers.set(action, handler);
                else actionHandlers.delete(action);
                queueMicrotask(() => post({}));
              }
              return result;
            };
            try {
              Object.defineProperty(observedSetActionHandler, "length", {
                value: nativeSetActionHandler.length,
                configurable: true,
                enumerable: false,
                writable: false
              });
              Object.defineProperty(setActionOwner, "setActionHandler", {
                configurable: setActionDescriptor.configurable,
                enumerable: setActionDescriptor.enumerable,
                writable: setActionDescriptor.writable,
                value: observedSetActionHandler
              });
            } catch (_) {}
          }

          wrapProperty("metadata");
          wrapProperty("playbackState");

          const schedule = () => {
            if (scheduled) return;
            scheduled = true;
            setTimeout(() => { scheduled = false; post({}); }, 100);
          };
          const mediaEvents = ["play", "playing", "pause", "ended", "emptied", "volumechange", "loadedmetadata"];
          const observeMedia = event => {
            const media = event.target;
            if (!(media instanceof HTMLMediaElement)) return;
            if (["play", "playing"].includes(event.type)) didObservePlayback = true;
            if (event.type === "emptied" || event.type === "ended") {
              qualifiedElements.delete(media);
              forgetDisconnected();
            }
            if (event.type === "emptied") {
              sounded.delete(media);
              previews.delete(media);
            }
            claim(media, event.type);
            if (knownElements.size < 32 || knownElements.has(media)) knownElements.add(media);
            syncObservation();
            post({});
          };
          // Watching a page that keeps rebuilding its DOM costs it every
          // insertion, so nothing is watched until the page has a player. One
          // in the document announces itself through the media events captured
          // below; the page is walked for those in open shadow roots when it
          // loads and when the person presses something.
          const observerOptions = { childList:true, subtree:true, attributes:true,
            attributeFilter:["controls", "src", "hidden", "inert", "aria-hidden", "role", "class", "style"] };
          const observedRootList = new Set([document]);
          let observes = false;
          const syncObservation = () => {
            for (const root of observedRootList) {
              if (root !== document && !root.host?.isConnected) {
                observedRootList.delete(root);
                observedRoots.delete(root);
              }
            }
            const needed = knownElements.size > 0;
            if (needed === observes) return;
            observes = needed;
            if (!needed) observer.disconnect();
            else for (const root of observedRootList) observer.observe(root, observerOptions);
          };
          const forgetDisconnected = () => {
            for (const element of knownElements) {
              if (element.isConnected) continue;
              knownElements.delete(element);
              qualifiedElements.delete(element);
            }
          };
          const enter = shadow => {
            if (!observedRoots.has(shadow)) {
              observedRoots.add(shadow);
              observedRootList.add(shadow);
              for (const type of mediaEvents) shadow.addEventListener(type, observeMedia, { capture:true, passive:true });
              if (observes) observer.observe(shadow, observerOptions);
            }
            // A known root is walked again: nothing may have watched it since.
            discover(shadow);
          };
          const discover = root => {
            if (!root.querySelectorAll) return;
            const found = Array.from(root.querySelectorAll('video, audio'));
            if (root instanceof HTMLMediaElement) found.push(root);
            for (const element of found) if (knownElements.size < 32) knownElements.add(element);
            for (const host of shadowHosts(root)) enter(host.shadowRoot);
          };
          // What the page inserts is looked at once it pauses, as one batch:
          // the walk for players and shadow roots never runs inside the page's
          // own mutation, and a subtree removed meanwhile is never walked. The
          // document's own media events reach the capture listeners at once.
          const pendingRoots = new Set();
          let discoveryTimer = null;
          const flushDiscovery = () => {
            clearTimeout(discoveryTimer);
            discoveryTimer = null;
            const roots = Array.from(pendingRoots);
            pendingRoots.clear();
            forgetDisconnected();
            for (const root of roots) if (root.isConnected) discover(root);
            syncObservation();
          };
          const queueDiscovery = node => {
            if ((node.nodeType !== Node.ELEMENT_NODE && node !== document) || pendingRoots.has(document)) return;
            if (pendingRoots.size >= 256) { pendingRoots.clear(); pendingRoots.add(document); }
            else pendingRoots.add(node);
            if (discoveryTimer !== null) return;
            discoveryTimer = setTimeout(() => {
              flushDiscovery();
              if (knownElements.size || qualifiedElements.size) schedule();
            }, 100);
          };
          const observer = new MutationObserver(records => {
            for (const record of records) for (const node of record.addedNodes) queueDiscovery(node);
            schedule();
          });
          if (document.readyState !== "loading") discover(document);
          syncObservation();
          for (const type of ['DOMContentLoaded', 'load']) {
            addEventListener(type, () => queueDiscovery(document), { once: true, passive: true });
          }
          for (const type of mediaEvents) document.addEventListener(type, observeMedia, { capture:true, passive:true });
          const observeInteraction = event => {
            if (!event.isTrusted || (event.type === 'keydown' && ![' ', 'Enter', 'k', 'K'].includes(event.key))) return;
            // A press may be the first sign of a player in a shadow root: walk
            // only shadow roots along the event path instead of running a full
            // XPath scan of the document synchronously inside every click.
            if (!knownElements.size) {
              let foundShadow = false;
              for (const node of event.composedPath()) {
                if (node instanceof ShadowRoot) { enter(node); foundShadow = true; }
              }
              if (foundShadow) syncObservation();
            }
            for (const media of knownElements) {
              let container = media;
              for (let depth = 0; container && depth < 4; depth++, container = parentOf(container)) {
                if (container === document.body || container === document.documentElement) break;
                if (event.composedPath().includes(container)) { interacted.add(media); break; }
              }
            }
            if (knownElements.size || hasExplicitAudioSession()) schedule();
          };
          document.addEventListener('pointerdown', observeInteraction, { capture: true, passive: true });
          document.addEventListener('keydown', observeInteraction, { capture: true, passive: true });
          // Opening the video a preview showed may name nothing new, so what the
          // page named for the preview waits for its player again.
          const addressChanged = () => {
            if (previewed) hold();
            if (knownElements.size || explicitPlaybackQualified || hasExplicitAudioSession()) schedule();
          };
          addEventListener('popstate', addressChanged, { passive: true });
          addEventListener('hashchange', addressChanged, { passive: true });
          addEventListener('resize', schedule, { passive: true });
          document.addEventListener('visibilitychange', schedule, { passive: true });

          const receiveFromNative = message => {
            if (!message || typeof message !== "object") return;
            if (message.command === "activate") {
              if (documentIdentifier !== message.documentIdentifier) {
                documentIdentifier = message.documentIdentifier;
                sequence = 0;
              }
              pageActive = true;
              post({});
              return;
            }
            if (message.command === "emit") {
              post({});
              return;
            }
            if (message.command === "perform") {
              if (message.documentIdentifier !== documentIdentifier) return;
              const players = currentPlayers();
              if (!pageActive || (!players.length && !hasExplicitNonElementPlayback())) return;
              const action = message.action;
              const handler = actionHandlers.get(action);
              if (typeof handler === "function") handler({ action });
              else if (action === "play" || action === "pause") {
                for (const element of players) {
                  if (action === "play") element.play()?.catch(() => {});
                  else element.pause();
                }
              } else return;
              queueMicrotask(() => post({}));
              return;
            }
            if (message.command === "setMuted") {
              if (message.documentIdentifier !== documentIdentifier) return;
              if (!pageActive) return;
              const next = message.muted === true;
              for (const element of currentPlayers()) {
                try { element.muted = next; } catch (_) {}
              }
              queueMicrotask(() => post({}));
            }
          };

          const sendHandshake = () => {
            dispatch.call(document, new CE(HANDSHAKE_EVENT, {
              detail: stringify({ reqEvent, resEvent })
            }));
          };

          const onRelayReady = (ev) => {
            stop.call(ev);
            remove.call(document, READY_EVENT, onRelayReady, true);
            if (!relayReady) sendHandshake();
          };

          add.call(document, READY_EVENT, onRelayReady, { capture: true });
          add.call(document, resEvent, (ev) => {
            stop.call(ev);
            try {
              const raw = detailOf ? detailOf.call(ev) : ev.detail;
              const message = typeof raw === "string" ? parse(raw) : raw;
              if (message && message.__ohmAck === true) {
                relayReady = true;
                remove.call(document, READY_EVENT, onRelayReady, true);
                flushToRelay();
                return;
              }
              receiveFromNative(message);
            } catch (_) {}
          }, { capture: true });

          sendHandshake();
          addEventListener("pagehide", () => {
            pageActive = false;
            artworkGeneration += 1;
            artworkAbortController?.abort();
            post({ invalidated: true, active: false });
          });
          addEventListener("pageshow", () => { pageActive = true; schedule(); });
          queueMicrotask(() => {
            refreshArtwork();
            show();
            post({});
          });
        })();
        """#
}

/// Shared DOM policy for recognizing an intentional player. PiP adds its own
/// presentation capability and viewport requirements; Now Playing also retains
/// paused and background playback while the same player still exists.
enum BrowserMediaPlayerPolicyScript {
    static let source = #"""
          // The elements in `root` with an open shadow root. The engine finds
          // those that may have one: custom elements, and boxes with nothing in
          // them. Looking at every element from here would build an object for
          // each, megabytes in every frame of a page. The rest are found once
          // they are pressed.
          const findElements = Document.prototype.evaluate;
          const mayHost = "descendant-or-self::*[contains(local-name(), '-')"
            + " or ((self::div or self::section) and not(node()))]";
          const shadowHosts = root => {
            const hosts = [];
            for (const top of root instanceof ShadowRoot ? root.children : [root]) {
              const found = findElements.call(document, mayHost, top, null,
                XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null);
              for (let index = 0; index < found.snapshotLength && hosts.length < 10000; index++) {
                const element = found.snapshotItem(index);
                if (element.shadowRoot) hosts.push(element);
              }
            }
            return hosts;
          };
          const parentOf = element => element.parentElement || element.getRootNode()?.host;
          // A player whose own overlay takes the pointer sets pointer-events:
          // none on the video; a caller that knows the video plays with sound
          // passes `passesPointer` so that still counts.
          const isDecorative = (video, passesPointer = false) => {
            for (let element = video; element; element = parentOf(element)) {
              const style = getComputedStyle(element);
              if (element.hidden || element.inert || element.getAttribute('aria-hidden') === 'true'
                  || ['presentation', 'none'].includes(element.getAttribute('role'))
                  || style.display === 'none' || style.visibility !== 'visible'
                  || Number(style.opacity) === 0 || (!passesPointer && style.pointerEvents === 'none')) return true;
            }
            return false;
          };
          const hasPlayerControls = (video, wasInteracted = false) => {
            if (video.controls) return true;
            const videoArea = video.getBoundingClientRect().width * video.getBoundingClientRect().height;
            let container = parentOf(video);
            for (let depth = 0; container && depth < 6; depth++, container = parentOf(container)) {
              if (container === document.body || container === document.documentElement) break;
              const bounds = container.getBoundingClientRect();
              if (bounds.width * bounds.height > Math.max(videoArea * 6, 4000000)) break;
              // A lone "pause background animation" control is deliberately not a
              // player. Seek/volume sliders plus transport buttons identify a real
              // control surface without depending on the language of its labels.
              const exposed = control => {
                for (let element = control; element && element !== container; element = parentOf(element)) {
                  if (element.hidden || getComputedStyle(element).display === 'none') return false;
                }
                return true;
              };
              const buttons = Array.from(container.querySelectorAll('button, [role="button"]')).filter(exposed);
              const timeline = Array.from(container.querySelectorAll('input[type="range"], [role="slider"], progress')).some(exposed);
              if (buttons.length >= 2 && timeline) return true;
              // Players without a seek bar (live streams) can qualify after a real
              // click/key interaction and with multiple actual playback controls.
              if (wasInteracted && buttons.length >= 2) {
                const controls = Array.from(buttons).filter(button =>
                  /play|pause|mute|volume|fullscreen/i.test(
                    [button.getAttribute('aria-label'), button.title, button.textContent].join(' ')
                  ));
                if (controls.length >= 2) return true;
              }
            }
            return false;
          };
        """#
}
