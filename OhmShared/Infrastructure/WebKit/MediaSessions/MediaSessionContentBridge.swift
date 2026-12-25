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
          const maxSrc = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkSourceCharacters), maxPx = \#(BrowserMediaSessionPageEventDecoder.maximumOversizeArtworkPixelSize);
          const maxBytes = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes), maxInput = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkInputBytes), maxURL = \#(BrowserMediaSessionPageEventDecoder.maximumArtworkDataURLCharacters);
          const dataURLRe = /^data:image\/(?:png|jpeg|webp);base64,/i, mimeTypes = new Set(["image/png", "image/jpeg", "image/webp"]);
          const protocols = new Set(["http:", "https:", "blob:", "data:"]), previewEvents = new Set(["loadedmetadata", "play", "playing"]);
          const mediaEvents = ["play", "playing", "pause", "ended", "emptied", "volumechange", "loadedmetadata"], activationKeys = new Set([" ", "Enter", "k", "K"]);
          const actionHandlers = new Map(), knownElements = new Set(), qualifiedElements = new Map();
          const interacted = new WeakSet(), observedRoots = new WeakSet(), sounded = new WeakSet(), previews = new WeakSet();
          const observedRootList = new Set([document]), pendingRoots = new Set();
          let documentIdentifier = randomName(), sequence = 0, didObservePlayback = false, pageActive = true, scheduled = false;
          let explicitPlaybackQualified = false, holdTimer = null, previewed = null, observes = false, discoveryTimer = null;
          let shown = { title: null, artist: null, album: null }, shownArtworkGeneration = 0, shownArtworkDataURL = null;
          let artworkGeneration = 0, artworkSource = null, artworkDataURL = null, artworkAbort = null, lastPostedEmpty = false;
          \#(BrowserMediaPlayerPolicyScript.source)

          const cleanText = v => { if (typeof v !== "string") return null; const t = v.trim(); return t && t.length <= 512 ? t : null; };
          const hasSound = m => !m.muted && m.volume > 0;
          const hasExplicitAudioSession = () => actionHandlers.has("play") && actionHandlers.has("pause") && !!cleanText(session.metadata?.title);
          const toBlob = (c, type, q) => new Promise(r => c.toBlob(r, type, q));
          const toDataURL = blob => new Promise(r => { const f = new FileReader(); f.onerror = () => r(null); f.onload = () => r(f.result); f.readAsDataURL(blob); });
          const selectedArtworkSource = () => {
            const list = session.metadata?.artwork;
            if (!Array.isArray(list)) return null;
            let best = null, bestArea = -1;
            for (const item of list) {
              const src = item?.src;
              if (typeof src !== "string" || src.length > maxSrc) continue;
              const m = /^(\d+)x(\d+)$/i.exec(item?.sizes || ""), area = m ? Number(m[1]) * Number(m[2]) : 0;
              if (!best || area > bestArea) { best = src; bestArea = area; }
            }
            return best;
          };
          const boundedOversizeArtwork = async (blob, gen) => {
            let bmp;
            try { bmp = await createImageBitmap(blob); } catch (_) { return null; }
            if (gen !== artworkGeneration) { bmp.close?.(); return null; }
            const scale = Math.min(1, maxPx / Math.max(bmp.width, bmp.height)), canvas = document.createElement("canvas");
            canvas.width = Math.max(1, Math.round(bmp.width * scale)); canvas.height = Math.max(1, Math.round(bmp.height * scale));
            const ctx = canvas.getContext("2d", { alpha: true });
            if (!ctx) { bmp.close?.(); return null; }
            ctx.drawImage(bmp, 0, 0, canvas.width, canvas.height); bmp.close?.();
            let enc = await toBlob(canvas, blob.type === "image/jpeg" ? "image/jpeg" : "image/png", 0.92);
            if (enc?.size > maxBytes) enc = await toBlob(canvas, "image/jpeg", 0.86);
            return enc?.size <= maxBytes ? enc : null;
          };
          const readBoundedArtwork = async (res, gen) => {
            const type = res.headers.get("content-type")?.split(";", 1)[0]?.toLowerCase();
            const len = Number(res.headers.get("content-length")), reader = res.body?.getReader();
            if (!mimeTypes.has(type) || (Number.isFinite(len) && len > maxInput) || !reader) return;
            const chunks = [];
            for (let total = 0; ;) {
              const part = await reader.read();
              if (part.done) break;
              if ((total += part.value.byteLength) > maxInput) { await reader.cancel(); return; }
              chunks.push(part.value);
            }
            if (gen !== artworkGeneration) return;
            const sourceBlob = new Blob(chunks, { type });
            // Pass ordinary artwork byte-for-byte; rasterize only when over the native payload bound.
            const retained = sourceBlob.size <= maxBytes ? sourceBlob : await boundedOversizeArtwork(sourceBlob, gen);
            if (!retained || gen !== artworkGeneration) return;
            const dataURL = await toDataURL(retained);
            if (gen !== artworkGeneration || typeof dataURL !== "string" || dataURL.length > maxURL || !dataURLRe.test(dataURL)) return;
            artworkDataURL = dataURL;
            if (gen === shownArtworkGeneration) shownArtworkDataURL = dataURL;
            post({});
          };
          const refreshArtwork = () => {
            const src = selectedArtworkSource();
            if (src === artworkSource) return;
            artworkSource = src; artworkDataURL = null; artworkGeneration += 1; artworkAbort?.abort(); artworkAbort = null;
            if (!src) return;
            if (dataURLRe.test(src) && src.length <= maxURL) { artworkDataURL = src; return; }
            let url;
            try { url = new URL(src, globalThis.location.href); } catch (_) { return; }
            if (!protocols.has(url.protocol)) return;
            const gen = artworkGeneration; artworkAbort = new AbortController();
            fetch(url, { credentials: "same-origin", mode: "cors", signal: artworkAbort.signal })
              .then(r => (r.ok && gen === artworkGeneration) ? readBoundedArtwork(r, gen) : undefined).catch(() => {});
          };

          const forgetDisconnected = () => { for (const el of knownElements) if (!el.isConnected) { knownElements.delete(el); qualifiedElements.delete(el); } };
          const eligiblePlayer = el => {
            if (!el.isConnected || el.ended) return false;
            const controls = () => !isDecorative(el) && hasPlayerControls(el, interacted.has(el));
            return el instanceof HTMLVideoElement ? el.readyState >= 2 && el.videoWidth > 0 && el.videoHeight > 0 && controls() : controls() || hasExplicitAudioSession();
          };
          const syncPlayers = () => {
            forgetDisconnected();
            for (const el of knownElements) {
              const source = el.currentSrc || el.src || "", prior = qualifiedElements.get(el);
              if (previews.has(el) || !eligiblePlayer(el)) { qualifiedElements.delete(el); continue; }
              if (prior && (prior.source !== source || prior.stream !== el.srcObject)) qualifiedElements.delete(el);
              // Video keeps PiP eligibility (muted intentional video counts); audio needs audible playback to start.
              if (!el.paused && (el instanceof HTMLVideoElement || hasSound(el))) qualifiedElements.set(el, { source, stream: el.srcObject });
            }
            return qualifiedElements;
          };
          const hasExplicitNonElementPlayback = () => {
            if (didObservePlayback || knownElements.size > 0 || !hasExplicitAudioSession()) return (explicitPlaybackQualified = false);
            if (session.playbackState === "playing") explicitPlaybackQualified = true;
            else if (session.playbackState === "none") explicitPlaybackQualified = false;
            return explicitPlaybackQualified;
          };
          const show = () => {
            clearTimeout(holdTimer); holdTimer = null; previewed = null;
            const m = session.metadata;
            shown = { title: cleanText(m?.title), artist: cleanText(m?.artist), album: cleanText(m?.album) };
            shownArtworkGeneration = artworkGeneration; shownArtworkDataURL = artworkDataURL;
          };
          // Wait briefly so muted hover previews (e.g. YouTube thumbnails) do not overwrite metadata.
          const hold = () => { previewed = null; if (holdTimer === null) holdTimer = setTimeout(() => { show(); post({}); }, 2000); };
          const claim = (media, type) => {
            if (hasSound(media)) {
              sounded.add(media); previews.delete(media);
              if (!media.paused && (holdTimer !== null || previewed === media)) show();
            } else if (holdTimer !== null && media instanceof HTMLVideoElement && previewEvents.has(type) && !sounded.has(media) && !interacted.has(media)) {
              clearTimeout(holdTimer); holdTimer = null; previewed = media; previews.add(media);
            }
          };

          const post = extra => {
            if (discoveryTimer !== null) flushDiscovery();
            const players = syncPlayers(), count = players.size;
            let playing = false, audible = false, muted = count > 0;
            for (const el of players.keys()) { if (!el.paused) { playing = true; if (!el.ended && hasSound(el)) audible = true; } if (!el.muted) muted = false; }
            const explicit = hasExplicitNonElementPlayback(), active = pageActive && (count > 0 || explicit);
            const playbackState = count ? (playing ? "playing" : "paused") : (explicit ? session.playbackState : "none");
            const isEmpty = !active && !extra?.invalidated && !shown.title && !shown.artist && !shown.album
              && !shownArtworkDataURL && playbackState === "none" && actionHandlers.size === 0 && count === 0;
            if (isEmpty && lastPostedEmpty) return;
            lastPostedEmpty = isEmpty;
            const actions = Array.from(actionHandlers.keys());
            if (count) for (const name of ["play", "pause"]) if (!actionHandlers.has(name)) actions.push(name);
            sendToRelay({ version: 1, documentIdentifier, sequence: ++sequence, location: String(globalThis.location.href).slice(0, 4096),
              invalidated: false, active, ...shown, artworkDataURL: shownArtworkDataURL, playbackState, audible, muted, actions, ...extra });
          };

          const findDescriptor = (object, name) => {
            for (let owner = object; owner; owner = Object.getPrototypeOf(owner)) {
              const descriptor = Object.getOwnPropertyDescriptor(owner, name);
              if (descriptor) return { owner, descriptor };
            }
            return null;
          };
          const redefine = (owner, name, d, patch) => {
            try { Object.defineProperty(owner, name, { configurable: d.configurable, enumerable: d.enumerable, ...patch }); } catch (_) {}
          };
          const sessionProto = Object.getPrototypeOf(session) || session;
          for (const property of ["metadata", "playbackState"]) {
            const found = findDescriptor(sessionProto, property);
            if (!found?.descriptor.get || !found.descriptor.set) continue;
            const { owner, descriptor } = found;
            redefine(owner, property, descriptor, {
              get() { return descriptor.get.call(this); },
              set(v) { descriptor.set.call(this, v); if (this === session) queueMicrotask(() => { if (property === "metadata") { refreshArtwork(); hold(); } post({}); }); }
            });
          }
          const setActionFound = findDescriptor(sessionProto, "setActionHandler");
          if (typeof setActionFound?.descriptor.value === "function") {
            const { owner, descriptor } = setActionFound, nativeSet = descriptor.value;
            const wrapped = function setActionHandler(action, handler) {
              const result = Reflect.apply(nativeSet, this, arguments);
              if (this === session && typeof action === "string") {
                typeof handler === "function" ? actionHandlers.set(action, handler) : actionHandlers.delete(action);
                queueMicrotask(() => post({}));
              }
              return result;
            };
            redefine(wrapped, "length", { configurable: true, enumerable: false }, { value: nativeSet.length, writable: false });
            redefine(owner, "setActionHandler", descriptor, { writable: descriptor.writable, value: wrapped });
          }

          const schedule = () => { if (!scheduled) { scheduled = true; setTimeout(() => { scheduled = false; post({}); }, 100); } };
          // Observe mutations only once the page has a player, avoiding per-insertion cost on DOM-heavy pages.
          const observerOptions = { childList: true, subtree: true, attributes: true, attributeFilter: ["controls", "src", "hidden", "inert", "aria-hidden", "role", "class", "style"] };
          const syncObservation = () => {
            for (const root of observedRootList) if (root !== document && !root.host?.isConnected) { observedRootList.delete(root); observedRoots.delete(root); }
            const needed = knownElements.size > 0;
            if (needed === observes) return;
            observes = needed;
            if (!needed) observer.disconnect();
            else for (const root of observedRootList) observer.observe(root, observerOptions);
          };
          const observeMedia = event => {
            const media = event.target;
            if (!(media instanceof HTMLMediaElement)) return;
            if (event.type === "play" || event.type === "playing") didObservePlayback = true;
            if (event.type === "emptied" || event.type === "ended") { qualifiedElements.delete(media); forgetDisconnected(); }
            if (event.type === "emptied") { sounded.delete(media); previews.delete(media); }
            claim(media, event.type);
            if (knownElements.size < 32) knownElements.add(media);
            syncObservation(); post({});
          };
          const listenMedia = root => { for (const type of mediaEvents) root.addEventListener(type, observeMedia, { capture: true, passive: true }); };
          const enter = shadow => {
            if (!observedRoots.has(shadow)) { observedRoots.add(shadow); observedRootList.add(shadow); listenMedia(shadow); if (observes) observer.observe(shadow, observerOptions); }
            discover(shadow);
          };
          const discover = root => {
            if (!root.querySelectorAll) return;
            for (const el of root.querySelectorAll("video, audio")) { if (knownElements.size >= 32) break; knownElements.add(el); }
            if (root instanceof HTMLMediaElement && knownElements.size < 32) knownElements.add(root);
            for (const host of shadowHosts(root)) enter(host.shadowRoot);
          };
          // Batch added DOM subtrees outside the page's mutation turn.
          const flushDiscovery = () => { clearTimeout(discoveryTimer); discoveryTimer = null; forgetDisconnected(); for (const r of pendingRoots) if (r.isConnected) discover(r); pendingRoots.clear(); syncObservation(); };
          const queueDiscovery = node => {
            if ((node.nodeType !== Node.ELEMENT_NODE && node !== document) || pendingRoots.has(document)) return;
            if (pendingRoots.size >= 256) { pendingRoots.clear(); pendingRoots.add(document); } else pendingRoots.add(node);
            if (discoveryTimer === null) discoveryTimer = setTimeout(() => { flushDiscovery(); if (knownElements.size || qualifiedElements.size) schedule(); }, 100);
          };
          const observer = new MutationObserver(records => { for (const r of records) for (const n of r.addedNodes) queueDiscovery(n); schedule(); });
          if (document.readyState !== "loading") discover(document);
          syncObservation(); listenMedia(document);
          for (const type of ["DOMContentLoaded", "load"]) addEventListener(type, () => queueDiscovery(document), { once: true, passive: true });
          const observeInteraction = event => {
            if (!event.isTrusted || (event.type === "keydown" && !activationKeys.has(event.key))) return;
            const path = event.composedPath();
            // Walk only shadow roots along the event path instead of running a full XPath scan on every click.
            if (!knownElements.size) { let found = false; for (const n of path) if (n instanceof ShadowRoot) { enter(n); found = true; } if (found) syncObservation(); }
            for (const media of knownElements) {
              for (let el = media, d = 0; el && d < 4; d++, el = parentOf(el)) {
                if (el === document.body || el === document.documentElement) break;
                if (path.includes(el)) { interacted.add(media); break; }
              }
            }
            if (knownElements.size || hasExplicitAudioSession()) schedule();
          };
          for (const type of ["pointerdown", "keydown"]) document.addEventListener(type, observeInteraction, { capture: true, passive: true });
          const addressChanged = () => { if (previewed) hold(); if (knownElements.size || explicitPlaybackQualified || hasExplicitAudioSession()) schedule(); };
          for (const type of ["popstate", "hashchange"]) addEventListener(type, addressChanged, { passive: true });
          addEventListener("resize", schedule, { passive: true });
          document.addEventListener("visibilitychange", schedule, { passive: true });

          startRelay(message => {
            if (!message || typeof message !== "object") return;
            if (message.command === "activate") { if (documentIdentifier !== message.documentIdentifier) { documentIdentifier = message.documentIdentifier; sequence = 0; } pageActive = true; post({}); return; }
            if (message.command === "emit") { post({}); return; }
            if (message.documentIdentifier !== documentIdentifier || !pageActive || (message.command !== "perform" && message.command !== "setMuted")) return;
            const players = syncPlayers();
            if (message.command === "perform") {
              if (!players.size && !hasExplicitNonElementPlayback()) return;
              const action = message.action, handler = actionHandlers.get(action);
              if (typeof handler === "function") handler({ action });
              else if (action === "play" || action === "pause") for (const el of players.keys()) action === "play" ? el.play()?.catch(() => {}) : el.pause();
              else return;
            } else { const next = message.muted === true; for (const el of players.keys()) { try { el.muted = next; } catch (_) {} } }
            queueMicrotask(() => post({}));
          });
          addEventListener("pagehide", () => { pageActive = false; artworkGeneration += 1; artworkAbort?.abort(); post({ invalidated: true, active: false }); });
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
              for (let i = 0; i < found.snapshotLength && hosts.length < 10000; i++) { const el = found.snapshotItem(i); if (el.shadowRoot) hosts.push(el); }
            }
            return hosts;
          };
          const parentOf = el => el.parentElement || el.getRootNode()?.host;
          // Callers that know the video plays with sound pass `passesPointer` so overlay players still count.
          const isDecorative = (video, passesPointer = false) => {
            for (let el = video; el; el = parentOf(el)) {
              if (el.hidden || el.inert || el.getAttribute("aria-hidden") === "true" || el.getAttribute("role") === "presentation" || el.getAttribute("role") === "none") return true;
              const style = getComputedStyle(el);
              if (style.display === "none" || style.visibility !== "visible" || Number(style.opacity) === 0 || (!passesPointer && style.pointerEvents === "none")) return true;
            }
            return false;
          };
          const controlLabelPattern = /play|pause|mute|volume|fullscreen/i;
          const hasPlayerControls = (video, wasInteracted = false) => {
            if (video.controls) return true;
            const rect = video.getBoundingClientRect(), videoArea = rect.width * rect.height;
            for (let box = parentOf(video), d = 0; box && d < 6; d++, box = parentOf(box)) {
              if (box === document.body || box === document.documentElement) break;
              const b = box.getBoundingClientRect();
              if (b.width * b.height > Math.max(videoArea * 6, 4000000)) break;
              const exposed = c => { for (let el = c; el && el !== box; el = parentOf(el)) if (el.hidden || getComputedStyle(el).display === "none") return false; return true; };
              let buttons = 0, labels = 0;
              for (const btn of box.querySelectorAll('button, [role="button"]')) {
                if (!exposed(btn)) continue;
                buttons++;
                if (wasInteracted && controlLabelPattern.test(`${btn.getAttribute("aria-label") || ""} ${btn.title || ""} ${btn.textContent || ""}`)) labels++;
              }
              if (buttons < 2) continue;
              for (const c of box.querySelectorAll('input[type="range"], [role="slider"], progress')) if (exposed(c)) return true;
              if (wasInteracted && labels >= 2) return true;
            }
            return false;
          };
        """#
}
