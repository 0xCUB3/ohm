import Foundation

enum BrowserPictureInPictureScript {
    // MARK: - Static Variables

    static let source = #"""
        (() => {
          'use strict';
          if (globalThis.__ohmPictureInPicture) return;
          const handler = globalThis.webkit?.messageHandlers?.ohmPictureInPicture;
          if (!handler) return;
          let activated = false;
          const removeWakeListeners = () => {
            for (const type of ['play', 'playing', 'loadedmetadata']) {
              document.removeEventListener(type, onDeferredPlay, true);
            }
            removeEventListener('message', onDeferredMessage);
          };
          const wake = (initialMediaEvent = null, initialMessageEvent = null) => {
            if (activated) return;
            activated = true;
            removeWakeListeners();
            activate(initialMediaEvent, initialMessageEvent);
          };
          const onDeferredPlay = event => {
            if (event.target instanceof HTMLVideoElement) wake(event);
          };
          const onDeferredMessage = event => {
            if (event.data?.ohmPiPFrame === 'interest' && event.data.interested === true) wake(null, event);
          };
          function activate(initialMediaEvent = null, initialMessageEvent = null) {
          const documentID = crypto.randomUUID?.() || `${Date.now()}-${Math.random()}`;
          const ids = new WeakMap();
          const interacted = new WeakSet();
          const makeElementPool = () => {
            const seen = new WeakSet();
            const refs = new Set();
            return {
              get size() { return refs.size; },
              add(element, limit = Infinity) {
                if (seen.has(element) || refs.size >= limit) return;
                seen.add(element);
                refs.add(new WeakRef(element));
              },
              delete(element) {
                seen.delete(element);
                for (const ref of refs) {
                  const live = ref.deref();
                  if (!live || live === element) refs.delete(ref);
                }
              },
              values() {
                const live = [];
                for (const ref of refs) {
                  const element = ref.deref();
                  if (!element || !element.isConnected) {
                    if (element) seen.delete(element);
                    refs.delete(ref);
                    continue;
                  }
                  live.push(element);
                }
                return live;
              }
            };
          };
          const knownVideos = makeElementPool();
          const knownFrames = makeElementPool();
          const interestedFrames = makeElementPool();
          const frameVisibility = new WeakMap();
          const observedRoots = new WeakSet();
          let discoveryPending = false;
          let discoveryTimer = null;
          let lastObservedRefs = [];
          let reportedInterest = false;
          let publishedActive = false;
          let nextID = 0;
          let scheduled = false;
          let lastState = '';
          let automatic = null;
          let parentAllows = window === top;
          const idFor = video => {
            if (!ids.has(video)) {
              ids.set(video, String(++nextID));
              for (const type of ['playing', 'pause', 'ended', 'emptied', 'loadedmetadata', 'resize', 'volumechange',
                                  'enterpictureinpicture', 'leavepictureinpicture', 'webkitpresentationmodechanged']) {
                video.addEventListener(type, schedule);
              }
              video.addEventListener('leavepictureinpicture', () => {
                if (automatic?.video === video && automatic.settled) automatic = null;
              });
              // Enabling or adding an audio track gives the video sound
              // without a volume change.
              for (const type of ['change', 'addtrack', 'removetrack']) {
                video.audioTracks?.addEventListener(type, schedule);
              }
            }
            return ids.get(video);
          };
          const send = payload => handler.postMessage({ documentID, ...payload });
          const connected = elements => elements.values();
          const videos = () => connected(knownVideos);
          \#(BrowserMediaPlayerPolicyScript.source)
          // A video floats only while it plays, and plays with sound unless the
          // person lets muted video float too. A muted video, or one without an
          // enabled audio track, is otherwise a preview or decoration.
          const hasSound = video => !video.muted && video.volume > 0
            && (video.audioTracks ? Array.from(video.audioTracks).some(track => track.enabled) : true);
          const potentiallyPlayable = video => !video.paused && !video.ended && video.readyState >= 2
            && video.videoWidth > 0 && video.videoHeight > 0
            && !video.disablePictureInPicture && !video.controlsList?.contains('nopictureinpicture');
          const hasInterest = () => videos().some(video => potentiallyPlayable(video) || isActive(video))
            || connected(interestedFrames).length > 0;
          const reportInterest = () => {
            const interested = hasInterest();
            if (window !== top && interested !== reportedInterest) {
              reportedInterest = interested;
              parent.postMessage({ ohmPiPFrame: 'interest', interested }, '*');
            }
            return interested;
          };
          const candidate = video => {
            const videoID = idFor(video);
            // Layout reads can synchronously flush an otherwise unrelated page
            // mutation. A paused, unloaded or disallowed player needs none.
            if (!parentAllows || !potentiallyPlayable(video)) return { videoID, eligible: false, sounded: false, score: 0 };
            const bounds = video.getBoundingClientRect();
            const inViewport = bounds.bottom > 0 && bounds.right > 0
              && bounds.top < innerHeight && bounds.left < innerWidth;
            const eligible = bounds.width >= 160 && bounds.height >= 90 && inViewport
              && video.webkitSupportsPresentationMode?.('picture-in-picture') === true
              && !isDecorative(video, true);
            return { videoID, eligible, sounded: hasSound(video),
              score: bounds.width * bounds.height + (interacted.has(video) ? 100000000 : 0) };
          };
          const isActive = video => document.pictureInPictureElement === video
            || video.webkitPresentationMode === 'picture-in-picture';
          const snapshot = () => {
            flushDiscovery();
            const found = videos();
            // A video playing with sound comes before any muted one.
            const candidates = found.map(candidate).filter(item => item.eligible)
              .sort((a, b) => (b.sounded - a.sounded) || (b.score - a.score));
            return { kind: 'state', ...candidates[0], eligible: candidates.length > 0,
              active: found.some(isActive) };
          };
          const publish = (refreshFrames = false) => {
            scheduled = false;
            flushDiscovery();
            reportInterest();
            publishFrameEligibility(refreshFrames);
            const state = snapshot();
            publishedActive = state.eligible || state.active;
            const encoded = JSON.stringify(state);
            if (encoded === lastState) return;
            lastState = encoded;
            send(state);
          };
          const schedule = () => {
            if (!knownVideos.size && !interestedFrames.size && !publishedActive) return;
            const interested = reportInterest();
            if ((!interested && !publishedActive) || scheduled) return;
            scheduled = true;
            setTimeout(publish, 100);
          };
          // The parent can see whether an iframe is decorative; a cross-origin
          // child cannot inspect that DOM. Propagate only this boolean, never media
          // URLs or page contents. Each hop validates the sending Window identity.
          const publishFrameEligibility = (refresh = false) => {
            for (const frame of connected(interestedFrames)) {
              const bounds = frame.getBoundingClientRect();
              const allowed = parentAllows && !isDecorative(frame, true)
                && bounds.width >= 160 && bounds.height >= 90
                && bounds.bottom > 0 && bounds.right > 0
                && bounds.top < innerHeight && bounds.left < innerWidth;
              if (!refresh && frameVisibility.get(frame) === allowed) continue;
              frameVisibility.set(frame, allowed);
              frame.contentWindow?.postMessage({ ohmPiPFrame: 'visibility', allowed, refresh }, '*');
            }
          };
          const handleMessage = event => {
            if (event.data?.ohmPiPFrame === 'visibility' && window !== top && event.source === parent) {
              const allowed = event.data.allowed === true;
              if (parentAllows === allowed && event.data.refresh !== true) return;
              parentAllows = allowed;
              if (event.data.refresh === true) { lastState = ''; publish(true); return; }
              schedule();
            }
            if (event.data?.ohmPiPFrame === 'interest') {
              if (event.data.interested === true) {
                // Find the sending iframe in light DOM first; scan shadow roots only if not found.
                discover(document, new WeakSet(), false);
                if (!connected(knownFrames).some(frame => frame.contentWindow === event.source)) {
                  discover(document, new WeakSet(), true);
                }
              }
              const frame = connected(knownFrames).find(frame => frame.contentWindow === event.source);
              if (!frame) return;
              if (event.data.interested === true) interestedFrames.add(frame);
              else interestedFrames.delete(frame);
              frameVisibility.delete(frame);
              updateObservation();
              schedule();
            }
          };
          addEventListener('message', handleMessage);
          const settle = (request, succeeded) => {
            request.settled = true;
            if (automatic !== request) {
              // A timed-out request has no outcome to report. If WebKit
              // still floated its video, return it unless a newer request
              // already owns that video.
              if (succeeded && automatic?.video !== request.video) request.video.webkitSetPresentationMode('inline');
              return;
            }
            if (request.cancelled) {
              if (succeeded) request.video.webkitSetPresentationMode('inline');
              succeeded = false;
            }
            if (!succeeded && automatic === request) automatic = null;
            send({ kind: 'request', requestID: request.requestID, succeeded });
            publish();
          };
          const cancel = requestID => {
            const request = automatic;
            if (request?.requestID !== requestID) return false;
            request.cancelled = true;
            if (request.settled) settle(request, true);
            else if (isActive(request.video)) request.video.webkitSetPresentationMode('inline');
            return true;
          };
          const retire = requestID => {
            const request = automatic;
            if (request?.requestID !== requestID) return;
            automatic = null;
            // A manual presentation may have reached the same video while
            // the automatic request was still pending.
            if (request.settled && isActive(request.video)) request.video.webkitSetPresentationMode('inline');
          };
          const enter = (expectedDocumentID, videoID, requestID, includesMuted) => {
            if (expectedDocumentID !== documentID || document.pictureInPictureElement
                || (automatic && !automatic.settled)) return false;
            const video = videos().find(video => idFor(video) === videoID);
            const current = video && candidate(video);
            if (!current?.eligible || !(current.sounded || includesMuted === true)) return false;
            const request = { requestID, video, cancelled: false, settled: false };
            automatic = request;
            try {
              video.requestPictureInPicture().then(() => settle(request, true), () => settle(request, false));
              return true;
            } catch (_) {
              automatic = null;
              return false;
            }
          };
          const observeInteraction = event => {
            if (!event.isTrusted || (event.type === 'keydown' && ![' ', 'Enter', 'k', 'K'].includes(event.key))) return;
            const path = event.composedPath();
            // Walk only shadow roots along the event path instead of scanning
            // the whole document with XPath on every click.
            for (const node of path) if (node instanceof ShadowRoot) walkInto(node);
            for (const video of videos()) {
              let container = video;
              for (let depth = 0; container && depth < 4; depth++, container = parentOf(container)) {
                if (container === document.body || container === document.documentElement) break;
                if (path.includes(container)) { interacted.add(video); break; }
              }
            }
            schedule();
          };
          const observeMedia = event => {
            if (!(event.target instanceof HTMLVideoElement)) return;
            if (event.type === 'emptied' || event.type === 'ended') connected(knownVideos);
            knownVideos.add(event.target, 32);
            idFor(event.target);
            updateObservation();
            schedule();
          };
          for (const type of ['play', 'playing', 'pause', 'ended', 'emptied', 'loadedmetadata', 'resize', 'volumechange',
                              'enterpictureinpicture', 'leavepictureinpicture', 'webkitpresentationmodechanged']) {
            document.addEventListener(type, observeMedia, { capture: true, passive: true });
          }
          document.addEventListener('pointerdown', observeInteraction, { capture: true, passive: true });
          document.addEventListener('keydown', observeInteraction, { capture: true, passive: true });
          document.addEventListener('visibilitychange', () => { lastState = ''; schedule(); }, { passive: true });
          addEventListener('resize', schedule, { passive: true });
          addEventListener('scroll', schedule, { passive: true, capture: true });
          addEventListener('pageshow', () => { lastState = ''; schedule(); }, { passive: true });
          addEventListener('pagehide', () => send({ kind: 'removed' }), { passive: true });
          // No observer watches the document: one on a page that keeps
          // rebuilding its DOM costs every insertion and removal, in every
          // frame, whether or not the page has media. Players in the light DOM
          // announce themselves through the media events captured above, and a
          // shadow root discovery found keeps its own capture listeners.
          // Attribute observation is strictly scoped to discovered videos,
          // interested frames, and their ancestor chains (depth <= 6).
          const ancestorObserverOptions = { attributes: true,
            attributeFilter: ['controls', 'autoplay', 'loop', 'muted', 'hidden', 'inert', 'aria-hidden',
                             'disablepictureinpicture', 'role', 'class', 'style'] };
          const discover = (root, scannedRoots = new WeakSet(), includeShadow = true) => {
            // `root` is the document or a shadow root, each walked once a pass.
            if (!root.querySelectorAll || scannedRoots.has(root)) return;
            scannedRoots.add(root);
            connected(knownVideos);
            connected(knownFrames);
            for (const element of root.querySelectorAll('video, iframe')) {
              if (element instanceof HTMLVideoElement) knownVideos.add(element, 32);
              if (element instanceof HTMLIFrameElement) knownFrames.add(element, 64);
            }
            if (!includeShadow) return;
            for (const host of shadowHosts(root)) walkInto(host.shadowRoot, scannedRoots);
          };
          const walkInto = (shadow, scannedRoots) => {
            if (!observedRoots.has(shadow)) {
              observedRoots.add(shadow);
              for (const type of ['play', 'playing', 'loadedmetadata']) {
                shadow.addEventListener(type, observeMedia, { capture: true, passive: true });
              }
            }
            // A known root is walked again: nothing watches it for new players or roots.
            discover(shadow, scannedRoots);
          };
          const collectAttributeTargets = () => {
            const targets = new Set();
            for (const seed of [...connected(knownVideos), ...connected(interestedFrames)]) {
              for (let el = seed, depth = 0; el && el.nodeType === 1 && depth <= 6; depth++, el = parentOf(el)) {
                targets.add(el);
              }
            }
            return targets;
          };
          const updateObservation = () => {
            const targets = collectAttributeTargets();
            const same = targets.size === lastObservedRefs.length
              && lastObservedRefs.every(ref => { const el = ref.deref(); return el && targets.has(el); });
            if (same) return;
            attributeObserver.disconnect();
            lastObservedRefs = [];
            for (const el of targets) {
              attributeObserver.observe(el, ancestorObserverOptions);
              lastObservedRefs.push(new WeakRef(el));
            }
          };
          const flushDiscovery = () => {
            if (discoveryTimer !== null) clearTimeout(discoveryTimer);
            discoveryTimer = null;
            if (!discoveryPending) return;
            discoveryPending = false;
            discover(document);
            updateObservation();
          };
          const queueDiscovery = () => {
            discoveryPending = true;
            if (discoveryTimer !== null) return;
            discoveryTimer = setTimeout(() => { flushDiscovery(); schedule(); }, 100);
          };
          const attributeObserver = new MutationObserver(schedule);
          globalThis.__ohmPictureInPicture = Object.freeze({ enter, cancel, retire, snapshot,
            emit() { lastState = ''; queueDiscovery(); publish(true); } });
          if (initialMediaEvent) observeMedia(initialMediaEvent);
          if (initialMessageEvent) handleMessage(initialMessageEvent);
          }
          globalThis.__ohmPictureInPicture = Object.freeze({
            enter: () => false,
            cancel: () => false,
            retire: () => {},
            snapshot: () => ({ kind: 'state', eligible: false, active: false }),
            emit() {
              wake();
              globalThis.__ohmPictureInPicture.emit();
            }
          });
          for (const type of ['play', 'playing', 'loadedmetadata']) {
            document.addEventListener(type, onDeferredPlay, { capture: true, passive: true });
          }
          addEventListener('message', onDeferredMessage, { passive: true });
        })();
        """#
}
