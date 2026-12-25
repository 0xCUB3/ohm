import Foundation
import WebKit

@MainActor
enum BrowserMediaSessionContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = "ohmMediaSession"
    static let contentWorld = WKContentWorld.ohm

    private static let relay = WebKitScriptMessageRelay(
        messageHandlerName: messageHandlerName,
        eventPrefix: "ohm-ms",
        installedFlag: "__ohmMediaSessionRelayInstalled",
        relayGlobal: "__ohmMediaSessionRelay",
        relayQueueLimit: 16,
        relayMethods: """
            activate(identifier) { dispatchToPage({ command: "activate", documentIdentifier: identifier }); },
            emit() { dispatchToPage({ command: "emit" }); },
            perform(action, expectedDocumentIdentifier) { dispatchToPage({ command: "perform", action, documentIdentifier: expectedDocumentIdentifier }); },
            setMuted(muted, expectedDocumentIdentifier) { dispatchToPage({ command: "setMuted", muted: muted === true, documentIdentifier: expectedDocumentIdentifier }); }
            """,
        pageQueueLimit: 16,
        dropsOldestWhenFull: true,
        source: source
    )

    private static let sharedPageScript = WKUserScript(
        source: relay.sharedPageBodySource(),
        injectionTime: .atDocumentStart,
        forMainFrameOnly: relay.forMainFrameOnly,
        in: .page
    )

    // MARK: - Actions

    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        relay.install(in: userContentController, sharedPageScript: sharedPageScript, receive: receive)
    }

    static func relaySource(handshakeNonce: String) -> String { relay.relaySource(handshakeNonce: handshakeNonce) }

    static func pageSource(handshakeNonce: String) -> String { relay.pageSource(handshakeNonce: handshakeNonce) }

    static let source = #"""
        (() => {
          "use strict";
          __OHM_RELAY_PAGE_HANDSHAKE__
          const session = globalThis.navigator?.mediaSession;
          if (!session) return;
          const maxArtworkSrc = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkSourceCharacters);
          const maxArtworkPx = \#(BrowserMediaSessionPageEventDecoder.maximumOversizeArtworkPixelSize);
          const maxArtworkBytes = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes);
          const maxArtworkInput = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkInputBytes);
          const maxArtworkURL = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkDataURLCharacters);
          const imageDataURLPattern = /^data:image\/(?:png|jpeg|webp);base64,/i;
          const imageMimeTypes = new Set(["image/png", "image/jpeg", "image/webp"]);
          const artworkProtocols = new Set(["http:", "https:", "blob:", "data:"]);
          const mediaEvents = ["play", "playing", "pause", "ended", "emptied", "volumechange", "loadedmetadata"];
          const previewEvents = new Set(["loadedmetadata", "play", "playing"]);
          const activationKeys = new Set([" ", "Enter", "k", "K"]);
          const holdMilliseconds = 2000;
          const actionHandlers = new Map();
          const knownElements = new Set();
          const qualifiedElements = new Map();
          const interacted = new WeakSet();
          const observedRoots = new WeakSet();
          const sounded = new WeakSet();
          const previews = new WeakSet();
          let documentIdentifier = randomName();
          let sequence = 0, didObservePlayback = false, pageActive = true, scheduled = false;
          let explicitPlaybackQualified = false, holdTimer = null, previewed = null;
          let shown = { title: null, artist: null, album: null };
          let shownArtworkGeneration = 0, shownArtworkDataURL = null;
          let artworkGeneration = 0, artworkSource = null, artworkDataURL = null, artworkAbortController = null;
          let lastPostedSignature = "";
          \#(BrowserMediaPlayerPolicyScript.source)

          const cleanText = value => {
            if (typeof value !== "string") return null;
            const trimmed = value.trim();
            return trimmed && trimmed.length <= 512 ? trimmed : null;
          };
          const selectedArtworkSource = () => {
            const artwork = session.metadata?.artwork;
            if (!Array.isArray(artwork)) return null;
            let selected = null, selectedArea = -1;
            for (const item of artwork) {
              const src = item?.src;
              if (typeof src !== "string" || src.length > maxArtworkSrc) continue;
              const match = /^(\d+)x(\d+)$/i.exec(item?.sizes || "");
              const area = match ? Number(match[1]) * Number(match[2]) : 0;
              if (!selected || area > selectedArea) { selected = src; selectedArea = area; }
            }
            return selected;
          };
          const encodedArtworkBlob = (canvas, type, quality) =>
            new Promise(resolve => canvas.toBlob(resolve, type, quality));
          const artworkDataURLFromBlob = blob => new Promise(resolve => {
            const reader = new FileReader();
            reader.onerror = () => resolve(null);
            reader.onload = () => resolve(reader.result);
            reader.readAsDataURL(blob);
          });
          const boundedOversizeArtwork = async (sourceBlob, generation) => {
            let bitmap;
            try { bitmap = await createImageBitmap(sourceBlob); } catch (_) { return null; }
            if (generation !== artworkGeneration) { bitmap.close?.(); return null; }
            const scale = Math.min(1, maxArtworkPx / Math.max(bitmap.width, bitmap.height));
            const canvas = document.createElement("canvas");
            canvas.width = Math.max(1, Math.round(bitmap.width * scale));
            canvas.height = Math.max(1, Math.round(bitmap.height * scale));
            const context = canvas.getContext("2d", { alpha: true });
            if (!context) { bitmap.close?.(); return null; }
            context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
            bitmap.close?.();
            let encoded = await encodedArtworkBlob(
              canvas, sourceBlob.type === "image/jpeg" ? "image/jpeg" : "image/png", 0.92);
            if (encoded?.size > maxArtworkBytes) encoded = await encodedArtworkBlob(canvas, "image/jpeg", 0.86);
            return encoded?.size <= maxArtworkBytes ? encoded : null;
          };
          const readBoundedArtwork = async (response, generation) => {
            const type = response.headers.get("content-type")?.split(";", 1)[0]?.toLowerCase();
            if (!imageMimeTypes.has(type)) return;
            const declaredLength = Number(response.headers.get("content-length"));
            if (Number.isFinite(declaredLength) && declaredLength > maxArtworkInput) return;
            const reader = response.body?.getReader();
            if (!reader) return;
            const chunks = [];
            let total = 0;
            while (true) {
              const part = await reader.read();
              if (part.done) break;
              total += part.value.byteLength;
              if (total > maxArtworkInput) { await reader.cancel(); return; }
              chunks.push(part.value);
            }
            if (generation !== artworkGeneration) return;
            const sourceBlob = new Blob(chunks, { type });
            // Pass ordinary artwork byte-for-byte; rasterize only when over the native payload bound.
            const retainedBlob = sourceBlob.size <= maxArtworkBytes
              ? sourceBlob : await boundedOversizeArtwork(sourceBlob, generation);
            if (!retainedBlob || generation !== artworkGeneration) return;
            const dataURL = await artworkDataURLFromBlob(retainedBlob);
            if (generation !== artworkGeneration || typeof dataURL !== "string"
                || dataURL.length > maxArtworkURL || !imageDataURLPattern.test(dataURL)) return;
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
            if (imageDataURLPattern.test(source) && source.length <= maxArtworkURL) { artworkDataURL = source; return; }
            let url;
            try { url = new URL(source, globalThis.location.href); } catch (_) { return; }
            if (!artworkProtocols.has(url.protocol)) return;
            const generation = artworkGeneration;
            artworkAbortController = new AbortController();
            fetch(url, { credentials: "same-origin", mode: "cors", signal: artworkAbortController.signal })
              .then(response => (response.ok && generation === artworkGeneration) ? readBoundedArtwork(response, generation) : undefined)
              .catch(() => {});
          };

          const hasExplicitAudioSession = () =>
            actionHandlers.has("play") && actionHandlers.has("pause") && !!cleanText(session.metadata?.title);
          const mediaSource = element => element.currentSrc || element.src || "";
          const hasSound = media => !media.muted && media.volume > 0;
          const eligiblePlayer = element => {
            if (!element.isConnected || element.ended) return false;
            const hasControls = () => !isDecorative(element) && hasPlayerControls(element, interacted.has(element));
            if (element instanceof HTMLVideoElement) {
              return element.readyState >= 2 && element.videoWidth > 0 && element.videoHeight > 0 && hasControls();
            }
            return hasControls() || hasExplicitAudioSession();
          };
          const currentPlayers = () => {
            for (const element of knownElements) {
              if (!element.isConnected) { knownElements.delete(element); qualifiedElements.delete(element); continue; }
              if (previews.has(element)) { qualifiedElements.delete(element); continue; }
              const source = mediaSource(element);
              const prior = qualifiedElements.get(element);
              if (prior && (prior.source !== source || prior.stream !== element.srcObject)) qualifiedElements.delete(element);
              if (!eligiblePlayer(element)) { qualifiedElements.delete(element); continue; }
              // Video keeps PiP eligibility (muted intentional video counts); audio needs audible playback to start.
              if (!element.paused && (element instanceof HTMLVideoElement || hasSound(element))) {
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

          const show = () => {
            clearTimeout(holdTimer);
            holdTimer = null;
            previewed = null;
            const metadata = session.metadata;
            shown = { title: cleanText(metadata?.title), artist: cleanText(metadata?.artist), album: cleanText(metadata?.album) };
            shownArtworkGeneration = artworkGeneration;
            shownArtworkDataURL = artworkDataURL;
          };
          // Wait briefly so muted hover previews (e.g. YouTube thumbnails) do not overwrite metadata.
          const hold = () => {
            previewed = null;
            if (holdTimer === null) holdTimer = setTimeout(() => { show(); post({}); }, holdMilliseconds);
          };
          const claim = (media, type) => {
            if (hasSound(media)) {
              sounded.add(media);
              previews.delete(media);
              if (!media.paused && (holdTimer !== null || previewed === media)) show();
            } else if (holdTimer !== null && media instanceof HTMLVideoElement && previewEvents.has(type)
                && !sounded.has(media) && !interacted.has(media)) {
              clearTimeout(holdTimer);
              holdTimer = null;
              previewed = media;
              previews.add(media);
            }
          };

          const post = extra => {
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
            sendToRelay({
              version: 1, documentIdentifier, sequence: ++sequence,
              location: String(globalThis.location.href).slice(0, 4096),
              invalidated: false, active,
              title: shown.title, artist: shown.artist, album: shown.album,
              artworkDataURL: shownArtworkDataURL, playbackState,
              audible: players.some(element => !element.paused && !element.ended && hasSound(element)),
              muted: players.length > 0 && players.every(element => element.muted),
              actions: Array.from(actions), ...extra
            });
          };

          const findDescriptor = (object, name) => {
            for (let owner = object; owner; owner = Object.getPrototypeOf(owner)) {
              const descriptor = Object.getOwnPropertyDescriptor(owner, name);
              if (descriptor) return { owner, descriptor };
            }
            return null;
          };
          const sessionProto = Object.getPrototypeOf(session) || session;
          const wrapProperty = property => {
            const found = findDescriptor(sessionProto, property);
            if (!found?.descriptor.get || !found.descriptor.set) return;
            const { owner, descriptor } = found;
            try {
              Object.defineProperty(owner, property, {
                configurable: descriptor.configurable, enumerable: descriptor.enumerable,
                get() { return descriptor.get.call(this); },
                set(value) {
                  descriptor.set.call(this, value);
                  if (this !== session) return;
                  queueMicrotask(() => {
                    if (property === "metadata") { refreshArtwork(); hold(); }
                    post({});
                  });
                }
              });
            } catch (_) {}
          };
          const setActionFound = findDescriptor(sessionProto, "setActionHandler");
          if (typeof setActionFound?.descriptor.value === "function") {
            const { owner, descriptor } = setActionFound;
            const nativeSetActionHandler = descriptor.value;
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
                value: nativeSetActionHandler.length, configurable: true, enumerable: false, writable: false
              });
              Object.defineProperty(owner, "setActionHandler", {
                configurable: descriptor.configurable, enumerable: descriptor.enumerable,
                writable: descriptor.writable, value: observedSetActionHandler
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
          const observeMedia = event => {
            const media = event.target;
            if (!(media instanceof HTMLMediaElement)) return;
            if (event.type === "play" || event.type === "playing") didObservePlayback = true;
            if (event.type === "emptied" || event.type === "ended") { qualifiedElements.delete(media); forgetDisconnected(); }
            if (event.type === "emptied") { sounded.delete(media); previews.delete(media); }
            claim(media, event.type);
            if (knownElements.size < 32 || knownElements.has(media)) knownElements.add(media);
            syncObservation();
            post({});
          };
          // Observe mutations only once the page has a player, avoiding per-insertion cost on DOM-heavy pages.
          const observerOptions = { childList: true, subtree: true, attributes: true,
            attributeFilter: ["controls", "src", "hidden", "inert", "aria-hidden", "role", "class", "style"] };
          const observedRootList = new Set([document]);
          let observes = false;
          const syncObservation = () => {
            for (const root of observedRootList) {
              if (root !== document && !root.host?.isConnected) { observedRootList.delete(root); observedRoots.delete(root); }
            }
            const needed = knownElements.size > 0;
            if (needed === observes) return;
            observes = needed;
            if (!needed) observer.disconnect();
            else for (const root of observedRootList) observer.observe(root, observerOptions);
          };
          const forgetDisconnected = () => {
            for (const element of knownElements) {
              if (!element.isConnected) { knownElements.delete(element); qualifiedElements.delete(element); }
            }
          };
          const enter = shadow => {
            if (!observedRoots.has(shadow)) {
              observedRoots.add(shadow);
              observedRootList.add(shadow);
              for (const type of mediaEvents) shadow.addEventListener(type, observeMedia, { capture: true, passive: true });
              if (observes) observer.observe(shadow, observerOptions);
            }
            discover(shadow);
          };
          const discover = root => {
            if (!root.querySelectorAll) return;
            for (const element of root.querySelectorAll("video, audio")) {
              if (knownElements.size >= 32) break;
              knownElements.add(element);
            }
            if (root instanceof HTMLMediaElement && knownElements.size < 32) knownElements.add(root);
            for (const host of shadowHosts(root)) enter(host.shadowRoot);
          };
          // Batch added DOM subtrees outside the page's mutation turn.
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
          for (const type of ["DOMContentLoaded", "load"]) addEventListener(type, () => queueDiscovery(document), { once: true, passive: true });
          for (const type of mediaEvents) document.addEventListener(type, observeMedia, { capture: true, passive: true });
          const observeInteraction = event => {
            if (!event.isTrusted || (event.type === "keydown" && !activationKeys.has(event.key))) return;
            const path = event.composedPath();
            // Walk only shadow roots along the event path instead of running a full XPath scan on every click.
            if (!knownElements.size) {
              let foundShadow = false;
              for (const node of path) if (node instanceof ShadowRoot) { enter(node); foundShadow = true; }
              if (foundShadow) syncObservation();
            }
            for (const media of knownElements) {
              for (let container = media, depth = 0; container && depth < 4; depth++, container = parentOf(container)) {
                if (container === document.body || container === document.documentElement) break;
                if (path.includes(container)) { interacted.add(media); break; }
              }
            }
            if (knownElements.size || hasExplicitAudioSession()) schedule();
          };
          document.addEventListener("pointerdown", observeInteraction, { capture: true, passive: true });
          document.addEventListener("keydown", observeInteraction, { capture: true, passive: true });
          const addressChanged = () => {
            if (previewed) hold();
            if (knownElements.size || explicitPlaybackQualified || hasExplicitAudioSession()) schedule();
          };
          addEventListener("popstate", addressChanged, { passive: true });
          addEventListener("hashchange", addressChanged, { passive: true });
          addEventListener("resize", schedule, { passive: true });
          document.addEventListener("visibilitychange", schedule, { passive: true });

          const receiveFromNative = message => {
            if (!message || typeof message !== "object") return;
            if (message.command === "activate") {
              if (documentIdentifier !== message.documentIdentifier) { documentIdentifier = message.documentIdentifier; sequence = 0; }
              pageActive = true;
              post({});
              return;
            }
            if (message.command === "emit") { post({}); return; }
            if (message.documentIdentifier !== documentIdentifier || !pageActive) return;
            if (message.command === "perform") {
              const players = currentPlayers();
              if (!players.length && !hasExplicitNonElementPlayback()) return;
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
            } else if (message.command === "setMuted") {
              const next = message.muted === true;
              for (const element of currentPlayers()) { try { element.muted = next; } catch (_) {} }
              queueMicrotask(() => post({}));
            }
          };

          startRelay(receiveFromNative);
          addEventListener("pagehide", () => {
            pageActive = false;
            artworkGeneration += 1;
            artworkAbortController?.abort();
            post({ invalidated: true, active: false });
          });
          addEventListener("pageshow", () => { pageActive = true; schedule(); });
          queueMicrotask(() => { refreshArtwork(); show(); post({}); });
        })();
        """#
}

/// Shared DOM policy for recognizing an intentional player. PiP adds its own
/// presentation capability and viewport requirements; Now Playing also retains
/// paused and background playback while the same player still exists.
enum BrowserMediaPlayerPolicyScript {
    static let source = #"""
          // Match elements that may hold an open shadow root (custom elements and empty div/section nodes).
          const findElements = Document.prototype.evaluate;
          const mayHost = "descendant-or-self::*[contains(local-name(), '-') or ((self::div or self::section) and not(node()))]";
          const shadowHosts = root => {
            const hosts = [];
            for (const top of root instanceof ShadowRoot ? root.children : [root]) {
              const found = findElements.call(document, mayHost, top, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null);
              for (let index = 0; index < found.snapshotLength && hosts.length < 10000; index++) {
                const element = found.snapshotItem(index);
                if (element.shadowRoot) hosts.push(element);
              }
            }
            return hosts;
          };
          const parentOf = element => element.parentElement || element.getRootNode()?.host;
          // Callers that know the video plays with sound pass `passesPointer` so overlay players still count.
          const isDecorative = (video, passesPointer = false) => {
            for (let element = video; element; element = parentOf(element)) {
              const style = getComputedStyle(element);
              if (element.hidden || element.inert || element.getAttribute("aria-hidden") === "true"
                  || element.getAttribute("role") === "presentation" || element.getAttribute("role") === "none"
                  || style.display === "none" || style.visibility !== "visible"
                  || Number(style.opacity) === 0 || (!passesPointer && style.pointerEvents === "none")) return true;
            }
            return false;
          };
          const controlLabelPattern = /play|pause|mute|volume|fullscreen/i;
          const hasPlayerControls = (video, wasInteracted = false) => {
            if (video.controls) return true;
            const videoRect = video.getBoundingClientRect();
            const videoArea = videoRect.width * videoRect.height;
            for (let container = parentOf(video), depth = 0; container && depth < 6; depth++, container = parentOf(container)) {
              if (container === document.body || container === document.documentElement) break;
              const bounds = container.getBoundingClientRect();
              if (bounds.width * bounds.height > Math.max(videoArea * 6, 4000000)) break;
              const exposed = control => {
                for (let element = control; element && element !== container; element = parentOf(element)) {
                  if (element.hidden || getComputedStyle(element).display === "none") return false;
                }
                return true;
              };
              const buttons = Array.from(container.querySelectorAll('button, [role="button"]')).filter(exposed);
              if (buttons.length < 2) continue;
              for (const control of container.querySelectorAll('input[type="range"], [role="slider"], progress')) {
                if (exposed(control)) return true;
              }
              if (wasInteracted) {
                let matches = 0;
                for (const button of buttons) {
                  if (controlLabelPattern.test(`${button.getAttribute("aria-label") || ""} ${button.title || ""} ${button.textContent || ""}`) && ++matches >= 2) return true;
                }
              }
            }
            return false;
          };
        """#
}
