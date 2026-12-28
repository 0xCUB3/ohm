import Foundation

extension ProbeScript {
    // MARK: - Actions - Verification Challenges

    /// Detects and drives the common page verification challenges in every
    /// document of a page: Turnstile, reCAPTCHA, hCaptcha, Cloudflare
    /// interstitials, Arkose, DataDome, PerimeterX, GeeTest, text challenges
    /// and generic image grids or sliders. The bridge runs in Ohm's isolated
    /// world and asks native code for image and speech answers.
    public static let challengeScript = #"""
        (() => {
          "use strict";
          if (globalThis.__ohmChallengeInstalled) return;
          const handler = globalThis.webkit?.messageHandlers?.ohmChallenge;
          if (!handler || typeof handler.postMessage !== "function") return;
          globalThis.__ohmChallengeInstalled = true;
          const post = (body) => {
            try { handler.postMessage(body); } catch (_) {}
          };
          const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
          const pending = new Map();
          let nextRequest = 1;
          globalThis.__ohmChallengeAnswer = (id, value) => {
            const resolve = pending.get(id);
            if (!resolve) return;
            pending.delete(id);
            resolve(value);
          };
          const ask = (body, timeout = 30000) => new Promise((resolve) => {
            const id = nextRequest++;
            const timer = setTimeout(() => {
              pending.delete(id);
              resolve(null);
            }, timeout);
            pending.set(id, (value) => {
              clearTimeout(timer);
              resolve(value);
            });
            post({ ...body, id });
          });
          const textOf = (element) => (element?.innerText || element?.textContent || "").replace(/\s+/g, " ").trim();
          const isVisible = (element) => {
            if (!element || !(element instanceof Element)) return false;
            const rect = element.getBoundingClientRect();
            if (rect.width <= 0 || rect.height <= 0) return false;
            const style = getComputedStyle(element);
            return style.visibility !== "hidden" && style.display !== "none" && style.opacity !== "0";
          };
          const absoluteUrl = (value) => {
            if (!value) return "";
            try { return new URL(value, location.href).href; } catch (_) { return value; }
          };
          const backgroundUrl = (element) => {
            const match = (getComputedStyle(element).backgroundImage || "").match(/url\(["']?(.*?)["']?\)/);
            return match ? absoluteUrl(match[1]) : "";
          };
          const elementImage = (element) => {
            const img = element.matches?.("img") ? element : element.querySelector?.("img");
            if (img?.currentSrc || img?.src) return absoluteUrl(img.currentSrc || img.src);
            const child = element.querySelector?.("div, span, .image");
            return backgroundUrl(child || element);
          };
          const toDataUrl = async (url) => {
            if (!url || !url.startsWith("blob:")) return url;
            try {
              const response = await fetch(url);
              if (!response.ok) return "";
              const chunks = [];
              let total = 0;
              const reader = response.body?.getReader?.();
              if (reader) {
                while (true) {
                  const { done, value } = await reader.read();
                  if (done) break;
                  total += value.byteLength;
                  if (total > 6_000_000) {
                    try { await reader.cancel(); } catch (_) {}
                    return "";
                  }
                  chunks.push(value);
                }
              } else {
                const blob = await response.blob();
                if (blob.size > 6_000_000) return "";
                const bytes = new Uint8Array(await blob.arrayBuffer());
                total = bytes.byteLength;
                chunks.push(bytes);
              }
              const bytes = new Uint8Array(total);
              let offset = 0;
              for (const chunk of chunks) {
                bytes.set(chunk, offset);
                offset += chunk.byteLength;
              }
              const blob = new Blob([bytes]);
              return await new Promise((resolve) => {
                const reader = new FileReader();
                reader.onload = () => resolve(typeof reader.result === "string" ? reader.result : "");
                reader.onerror = () => resolve("");
                reader.readAsDataURL(blob);
              });
            } catch (_) { return ""; }
          };
          const setInputValue = (input, value) => {
            if (!input) return;
            const prototype = input instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(prototype, "value")?.set;
            if (setter) setter.call(input, value);
            else input.value = value;
            input.dispatchEvent(new Event("input", { bubbles: true }));
            input.dispatchEvent(new Event("change", { bubbles: true }));
          };
          const clickElement = (element) => {
            if (!element) return false;
            try { element.click(); return true; } catch (_) { return false; }
          };
          const inTop = window === window.top;
          const providerPattern = /arkoselabs|funcaptcha|captcha-delivery|px-captcha|perimeterx|datadome|geetest|hcaptcha|recaptcha|turnstile|challenges\.cloudflare\.com|captcha\.com/i;
          const frameKind = (() => {
            const href = location.href;
            if (/recaptcha\/(api2|enterprise)\/bframe/.test(href) || document.querySelector("#rc-imageselect, .rc-imageselect")) return "recaptcha";
            if (/hcaptcha\.com/.test(href)) return "hcaptcha";
            if (/recaptcha\/(api2|enterprise)\/anchor/.test(href)) return "recaptcha-checkbox";
            if (/challenges\.cloudflare\.com/.test(href)) return "turnstile-checkbox";
            if (providerPattern.test(href)) return "generic";
            return "";
          })();

          // MARK: - Checkbox widgets and Cloudflare interstitials (top document)

          const challengeFrames = () => {
            const found = [];
            const seen = new Set();
            const add = (element, kind) => {
              if (!isVisible(element) || seen.has(element)) return;
              seen.add(element);
              found.push({ kind, element });
            };
            const addAll = (selector, kind) => {
              for (const element of document.querySelectorAll(selector)) add(element, kind);
            };
            const addContainer = (selector, kind) => {
              for (const element of document.querySelectorAll(selector)) {
                if (element.matches("button, input, a, [role='button']") && !element.querySelector("iframe")) continue;
                add(element, kind);
              }
            };
            addAll('iframe[src*="challenges.cloudflare.com"]', "turnstile");
            addContainer('.cf-turnstile', "turnstile");
            addAll('iframe[src*="recaptcha/api2/anchor"], iframe[src*="recaptcha/enterprise/anchor"]', "recaptcha");
            addContainer('.g-recaptcha', "recaptcha");
            addAll('iframe[src*="hcaptcha.com"][src*="checkbox"], iframe[src*="hcaptcha.com"][src*="frame=checkbox"]', "hcaptcha");
            addContainer('.h-captcha', "hcaptcha");
            addAll('iframe[src*="arkoselabs"], iframe[src*="funcaptcha"]', "arkose");
            addAll('iframe[src*="captcha-delivery.com"]', "datadome");
            addContainer('#px-captcha', "perimeterx");
            addAll('iframe[src*="px-captcha"]', "perimeterx");
            addContainer('.geetest_panel, .geetest_slider', "geetest");
            for (const element of document.querySelectorAll("iframe")) {
              const hint = [element.src, element.title, element.name, element.id, element.className].join(" ");
              if (providerPattern.test(hint)) add(element, "generic");
            }
            return found;
          };
          const cloudflareInterstitial = () => {
            const title = (document.title || "").toLowerCase();
            if (title.includes("just a moment") || title.includes("attention required")) return true;
            return !!document.querySelector("#challenge-running, #challenge-stage, #cf-chl-widget, #cf-please-wait");
          };
          const clickPoint = (element, kind) => {
            const rect = element.getBoundingClientRect();
            if (rect.width <= 0 || rect.height <= 0) return null;
            if (rect.bottom <= 0 || rect.right <= 0 || rect.top >= window.innerHeight || rect.left >= window.innerWidth) {
              return null;
            }
            let point;
            if (element.tagName === "IFRAME") {
              if (kind === "generic" && (rect.width > 500 || rect.height > 220)) {
                point = { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
              } else {
                const offset = kind === "turnstile" || kind === "hcaptcha" || kind === "recaptcha" ? 30 : 24;
                point = {
                  x: rect.left + Math.min(offset, rect.width / 2),
                  y: rect.top + Math.min(offset, rect.height / 2)
                };
              }
            } else {
              const iframe = element.querySelector?.("iframe");
              if (iframe) return clickPoint(iframe, kind);
              point = { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
            }
            if (point.x < 0 || point.y < 0 || point.x >= window.innerWidth || point.y >= window.innerHeight) return null;
            const hit = document.elementFromPoint(point.x, point.y);
            if (!hit || (hit !== element && !element.contains(hit))) return null;
            if (element.tagName !== "IFRAME") {
              const interactive = hit.closest?.("button, input, a, select, textarea, [role='button']");
              if (interactive && interactive !== element) return null;
            }
            return point;
          };
          const lastClick = new Map();
          const clickCounts = new Map();
          const reported = new Set();
          const report = (challenge) => {
            if (reported.has(challenge)) return;
            reported.add(challenge);
            post({ kind: "detected", challenge });
          };
          const requestClick = (kind, point) => {
            if (!point) return;
            const now = Date.now();
            if ((clickCounts.get(kind) || 0) >= 2) return;
            if (now - (lastClick.get(kind) || 0) < 4000) return;
            lastClick.set(kind, now);
            clickCounts.set(kind, (clickCounts.get(kind) || 0) + 1);
            post({ kind: "click", challenge: kind, x: Math.max(0, point.x), y: Math.max(0, point.y) });
          };
          const handleTop = async () => {
            if (cloudflareInterstitial()) {
              report("cloudflare");
              const frames = challengeFrames();
              if (frames.length) requestClick(frames[0].kind, clickPoint(frames[0].element, frames[0].kind));
              if (frames.length) await dragSlider();
              return;
            }
            const frames = challengeFrames();
            for (const frame of frames) {
              report(frame.kind);
              requestClick(frame.kind, clickPoint(frame.element, frame.kind));
            }
            await handleTextCaptcha();
            if (frames.length) await dragSlider();
          };

          // MARK: - Text captchas

          const textCaptcha = () => {
            const images = [...document.querySelectorAll('img')].filter((img) => {
              if (!isVisible(img)) return false;
              const rect = img.getBoundingClientRect();
              if (rect.width < 40 || rect.height < 16) return false;
              const hint = [img.id, img.className, img.alt, img.name, img.src].join(" ").toLowerCase();
              return /captcha|securimage|security.?code|verification.?code|human.?check/.test(hint);
            });
            for (const image of images) {
              const scope = image.form || image.closest("form, section, div") || document;
              const inputs = [...scope.querySelectorAll("input, textarea")].filter((candidate) => {
                if (!isVisible(candidate) || candidate.type === "hidden") return false;
                if (!["text", "tel", "number", ""].includes((candidate.type || "").toLowerCase())) return false;
                return !candidate.value.trim();
              });
              const input = inputs.find((candidate) => {
                const hint = [candidate.name, candidate.id, candidate.placeholder, candidate.getAttribute("aria-label")].join(" ").toLowerCase();
                return /\b(captcha|verify|verification|answer|response|human|challenge)\b|security.?code|securimage/.test(hint);
              });
              if (input) return { image, input, scope };
            }
            return null;
          };
          const attemptedText = new Set();
          const handleTextCaptcha = async () => {
            const found = textCaptcha();
            if (!found) return;
            const key = elementImage(found.image) + "|" + (found.input.name || found.input.id || "");
            if (attemptedText.has(key)) return;
            attemptedText.add(key);
            report("text");
            const url = await toDataUrl(elementImage(found.image));
            if (!url) return;
            const answer = await ask({ kind: "readText", url });
            if (!answer?.text) return;
            if (!found.input.isConnected || found.input.value.trim()) return;
            setInputValue(found.input, answer.text);
          };

          // MARK: - Challenge frames

          const solveRecaptchaGrid = async () => {
            const promptElement = document.querySelector("#rc-imageselect .rc-imageselect-desc, #rc-imageselect .rc-imageselect-desc-no-canonical, #rc-imageselect .rc-imageselect-desc-wrapper, #rc-imageselect-instructions, .rc-imageselect-desc");
            let prompt = textOf(promptElement);
            if (!prompt) prompt = textOf(document.querySelector("#rc-imageselect")).slice(0, 200);
            const tiles = [...document.querySelectorAll("#rc-imageselect-target td.rc-imageselect-tile, #rc-imageselect-target .rc-imageselect-tile, #rc-imageselect-target td, #rc-imageselect-target [role='button']")]
              .filter((tile, index, all) => isVisible(tile) && all.indexOf(tile) === index)
              .slice(0, 16);
            if (!prompt || !tiles.length) return false;
            const images = [];
            for (const tile of tiles) images.push(await toDataUrl(elementImage(tile)));
            if (images.some((image) => !image)) return false;
            const answer = await ask({ kind: "solveGrid", challenge: "recaptcha", prompt, images });
            const indices = Array.isArray(answer?.indices) ? answer.indices : [];
            if (!indices.length) return false;
            for (const index of indices) if (tiles[index]) clickElement(tiles[index]);
            await wait(350);
            const verify = document.querySelector("#recaptcha-verify-button, #rc-imageselect .rc-imageselect-verify-button");
            if (verify) clickElement(verify);
            await wait(1300);
            return true;
          };

          const solveRecaptchaAudio = async () => {
            let source = document.querySelector("#audio-source");
            if (!source) {
              const tab = document.querySelector("#audio-btn, .rc-audiochallenge-tabtrigger");
              if (tab) {
                clickElement(tab);
                await wait(600);
                source = document.querySelector("#audio-source");
              }
            }
            const audio = source || document.querySelector("audio");
            const url = absoluteUrl(audio?.src || audio?.currentSrc || "");
            if (!url) return false;
            const answer = await ask({ kind: "transcribeAudio", url });
            if (!answer?.text) return false;
            const input = document.querySelector("#audio-response");
            if (!input) return false;
            setInputValue(input, answer.text);
            const verify = document.querySelector("#recaptcha-verify-button");
            if (verify) clickElement(verify);
            await wait(1300);
            return true;
          };

          const solveRecaptchaFrame = async () => {
            for (let round = 0; round < 6; round++) {
              if (document.querySelector("#rc-imageselect-target, .rc-imageselect-tile")) {
                if (await solveRecaptchaGrid()) continue;
              }
              if (document.querySelector("#audio-source, .rc-audiochallenge-response-field, #audio-response")) {
                if (await solveRecaptchaAudio()) continue;
              }
              const imageTab = document.querySelector("#rc-imageselect-tab, .rc-imageselect-tabtrigger");
              if (imageTab) {
                clickElement(imageTab);
                await wait(600);
                if (await solveRecaptchaGrid()) continue;
              }
              break;
            }
          };

          const solveHcaptchaFrame = async () => {
            for (let round = 0; round < 6; round++) {
              const promptElement = document.querySelector(".prompt-text, .challenge-prompt, [class*='prompt']");
              const prompt = textOf(promptElement);
              let tiles = [...document.querySelectorAll(".task-image")].filter(isVisible);
              if (!tiles.length) {
                tiles = [...document.querySelectorAll(".task-image .image")].filter(isVisible);
              }
              tiles = tiles.slice(0, 16);
              if (!prompt || !tiles.length) break;
              const images = [];
              for (const tile of tiles) images.push(await toDataUrl(elementImage(tile)));
              if (images.some((image) => !image)) break;
              const answer = await ask({ kind: "solveGrid", challenge: "hcaptcha", prompt, images });
              const indices = Array.isArray(answer?.indices) ? answer.indices : [];
              if (!indices.length) break;
              for (const index of indices) if (tiles[index]) clickElement(tiles[index]);
              await wait(350);
              const submit = document.querySelector(".button-submit, .challenge-submit, button[type='submit']");
              if (submit) clickElement(submit);
              await wait(1300);
            }
          };

          const genericTiles = () => {
            const candidates = [...document.querySelectorAll("img, div, td, span, [role='img']")]
              .filter((element) => {
                if (element.matches("button, a, [role='button'], label, input, select, textarea")) return false;
                if (element.closest("button, a, [role='button'], label, summary, select, option")) return false;
                if (!isVisible(element)) return false;
                const rect = element.getBoundingClientRect();
                if (rect.width < 40 || rect.height < 40 || rect.width > 220 || rect.height > 220) return false;
                const ratio = rect.width / rect.height;
                if (ratio < 0.65 || ratio > 1.5) return false;
                return !!elementImage(element);
              });
            return candidates
              .filter((element) => !candidates.some((other) => other !== element && element.contains(other)))
              .slice(0, 16);
          };
          const genericPrompt = () => {
            const candidates = [...document.querySelectorAll('h1, h2, h3, [role="heading"], [class*="prompt"], [class*="instruction"], [class*="question"]')]
              .filter((element) => isVisible(element) && /[a-z]/i.test(textOf(element)));
            const text = candidates.map(textOf).find((value) => value.length >= 4 && value.length <= 180);
            return text || "";
          };
          const genericSubmit = () => {
            return [...document.querySelectorAll('button, input[type="submit"], [role="button"]')].find((candidate) => {
              if (!isVisible(candidate) || candidate.disabled) return false;
              const label = [candidate.textContent, candidate.value, candidate.getAttribute("aria-label")].join(" ").toLowerCase();
              if (/\b(checkout|purchase|order|payment|pay|buy|cart|book|subscribe|sign.?in|sign.?up|delete|deletion|transfer|send|continue|submit)\b/.test(label)) return false;
              return /\b(verify|check|captcha)\b/.test(label);
            });
          };
          const solveGenericGrid = async () => {
            for (let round = 0; round < 4; round++) {
              const prompt = genericPrompt();
              const tiles = genericTiles();
              if (!prompt || tiles.length < 4) return false;
              const images = [];
              for (const tile of tiles) images.push(await toDataUrl(elementImage(tile)));
              if (images.some((image) => !image)) return false;
              const answer = await ask({ kind: "solveGrid", challenge: "generic", prompt, images });
              const indices = Array.isArray(answer?.indices) ? answer.indices : [];
              if (!indices.length) return false;
              for (const index of indices) if (tiles[index]) clickElement(tiles[index]);
              await wait(350);
              const submit = genericSubmit();
              if (submit) clickElement(submit);
              await wait(1300);
            }
            return true;
          };

          const dragSlider = async () => {
            const handles = [...document.querySelectorAll('.geetest_slider_button, .geetest_panel [class*="slider"] [class*="button"], .geetest_panel [class*="slider"] [class*="handle"], [class*="captcha"] [class*="slider"] [class*="button"], [class*="captcha"] [class*="slider"] [class*="handle"], [class*="challenge"] [class*="slider"] [class*="button"], [class*="challenge"] [class*="slider"] [class*="handle"], [class*="captcha"] [role="slider"], [class*="challenge"] [role="slider"]')]
              .filter((element) => isVisible(element) && element.tagName !== "INPUT" && !element.closest("audio, video"));
            const handle = handles[0];
            if (!handle) return false;
            const now = Date.now();
            if (now - (lastClick.get("slider") || 0) < 3000) return true;
            lastClick.set("slider", now);
            report("slider");
            const rect = handle.getBoundingClientRect();
            const track = handle.closest('[class*="slider"], [class*="track"], [class*="drag"]') || handle.parentElement;
            const trackRect = track?.getBoundingClientRect();
            const start = { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
            const endX = trackRect && trackRect.width > rect.width ? trackRect.right - rect.width / 2 : start.x + 220;
            const end = { x: endX, y: start.y };
            const fire = (type, x, y, target) => {
              const base = {
                bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0,
                buttons: type === "mouseup" || type === "pointerup" ? 0 : 1, view: window
              };
              if (typeof PointerEvent === "function") {
                target.dispatchEvent(new PointerEvent(type.replace("mouse", "pointer"), {
                  ...base, pointerId: 1, pointerType: "mouse", isPrimary: true
                }));
              }
              target.dispatchEvent(new MouseEvent(type, base));
            };
            fire("mousedown", start.x, start.y, handle);
            for (let step = 1; step <= 20; step++) {
              const t = step / 20;
              const x = start.x + (end.x - start.x) * t;
              const y = start.y + Math.sin(t * Math.PI) * 2;
              await wait(8 + Math.random() * 12);
              fire("mousemove", x, y, document);
            }
            fire("mouseup", end.x, end.y, document);
            await wait(800);
            return true;
          };

          const handleFrame = async () => {
            if (frameKind === "recaptcha-checkbox") {
              await wait(1500);
              const anchor = document.querySelector("#recaptcha-anchor");
              if (anchor && anchor.getAttribute("aria-checked") !== "true") clickElement(anchor);
              return;
            }
            if (frameKind === "turnstile-checkbox") {
              await wait(1500);
              const checkbox = document.querySelector("input[type='checkbox'], [role='checkbox'], #challenge-stage input");
              if (checkbox && checkbox.checked !== true) clickElement(checkbox);
              return;
            }
            if (frameKind === "recaptcha") {
              await solveRecaptchaFrame();
              return;
            }
            if (frameKind === "hcaptcha") {
              await solveHcaptchaFrame();
              return;
            }
            if (frameKind === "generic") {
              if (await solveGenericGrid()) return;
              await dragSlider();
            }
          };

          // MARK: - Scheduling

          const start = () => {
            if (inTop) {
              handleTop();
              let rounds = 0;
              const timer = setInterval(() => {
                rounds += 1;
                handleTop();
                if (rounds >= 20) clearInterval(timer);
              }, 1500);
              window.addEventListener("pageshow", () => handleTop(), { once: true });
            } else if (frameKind) {
              handleFrame();
              let rounds = 0;
              const timer = setInterval(() => {
                rounds += 1;
                handleFrame();
                if (rounds >= 15) clearInterval(timer);
              }, 1500);
            }
          };
          if (document.readyState === "loading") {
            document.addEventListener("DOMContentLoaded", start, { once: true });
          } else {
            start();
          }
        })();
        """#
}
