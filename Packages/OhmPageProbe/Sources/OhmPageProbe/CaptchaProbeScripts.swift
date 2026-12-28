import Foundation

extension ProbeScript {
    // MARK: - Actions - Bot-Check Detection and Solving

    /// Detects and drives the common bot checks in every document of a page:
    /// Turnstile, reCAPTCHA, hCaptcha, Cloudflare interstitials, DataDome,
    /// PerimeterX, Arkose, GeeTest and text CAPTCHAs. The bridge runs in Ohm's
    /// isolated world and asks native code for vision and speech answers; the
    /// page never sees a global or handler it did not already have.
    public static let captchaChallengeScript = #"""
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
              const blob = await response.blob();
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
          const frameKind = (() => {
            const href = location.href;
            if (/recaptcha\/(api2|enterprise)\/bframe/.test(href) || document.querySelector("#rc-imageselect, .rc-imageselect")) return "recaptcha";
            if (/hcaptcha\.com/.test(href)) return "hcaptcha";
            if (/recaptcha\/(api2|enterprise)\/anchor/.test(href)) return "recaptcha-checkbox";
            if (/challenges\.cloudflare\.com/.test(href)) return "turnstile-checkbox";
            return "";
          })();

          // MARK: - Checkbox widgets and Cloudflare interstitials (top document)

          const challengeFrames = () => {
            const found = [];
            const add = (selector, kind) => {
              for (const element of document.querySelectorAll(selector)) {
                if (!isVisible(element)) continue;
                found.push({ kind, element });
              }
            };
            add('iframe[src*="challenges.cloudflare.com"]', "turnstile");
            add('.cf-turnstile', "turnstile");
            add('iframe[src*="recaptcha/api2/anchor"], iframe[src*="recaptcha/enterprise/anchor"]', "recaptcha");
            add('.g-recaptcha', "recaptcha");
            add('iframe[src*="hcaptcha.com"][src*="checkbox"], iframe[src*="hcaptcha.com"][src*="frame=checkbox"]', "hcaptcha");
            add('.h-captcha', "hcaptcha");
            add('iframe[src*="arkoselabs"], iframe[src*="funcaptcha"]', "arkose");
            add('iframe[src*="captcha-delivery.com"]', "datadome");
            add('#px-captcha, iframe[src*="px-captcha"]', "perimeterx");
            add('.geetest_panel, .geetest_slider', "geetest");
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
            if (element.tagName === "IFRAME") {
              const offset = kind === "turnstile" || kind === "hcaptcha" || kind === "recaptcha" ? 30 : 24;
              return {
                x: rect.left + Math.min(offset, rect.width / 2),
                y: rect.top + Math.min(offset, rect.height / 2)
              };
            }
            const iframe = element.querySelector?.("iframe");
            if (iframe) return clickPoint(iframe, kind);
            return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
          };
          const lastClick = new Map();
          const reported = new Set();
          const report = (challenge) => {
            if (reported.has(challenge)) return;
            reported.add(challenge);
            post({ kind: "detected", challenge });
          };
          const requestClick = (kind, point) => {
            if (!point) return;
            const now = Date.now();
            if (now - (lastClick.get(kind) || 0) < 2500) return;
            lastClick.set(kind, now);
            post({ kind: "click", challenge: kind, x: Math.max(0, point.x), y: Math.max(0, point.y) });
          };
          const handleTop = async () => {
            if (cloudflareInterstitial()) {
              report("cloudflare");
              const frames = challengeFrames();
              if (frames.length) requestClick(frames[0].kind, clickPoint(frames[0].element, frames[0].kind));
              return;
            }
            for (const frame of challengeFrames()) {
              report(frame.kind);
              requestClick(frame.kind, clickPoint(frame.element, frame.kind));
            }
            await handleTextCaptcha();
          };

          // MARK: - Text captchas

          const textCaptcha = () => {
            const images = [...document.querySelectorAll('img')].filter((img) => {
              if (!isVisible(img)) return false;
              const hint = [img.id, img.className, img.alt, img.name, img.src].join(" ").toLowerCase();
              return /captcha|verify|securimage|security.?code/.test(hint);
            });
            for (const image of images) {
              const scope = image.form || image.closest("form, section, div") || document;
              const input = [...scope.querySelectorAll("input, textarea")].find((candidate) => {
                if (!isVisible(candidate) || candidate.type === "hidden") return false;
                return ["text", "tel", "number", ""].includes((candidate.type || "").toLowerCase());
              });
              if (input) return { image, input, scope };
            }
            return null;
          };
          const handleTextCaptcha = async () => {
            const found = textCaptcha();
            if (!found) return;
            report("text");
            const now = Date.now();
            if (now - (lastClick.get("text") || 0) < 4000) return;
            lastClick.set("text", now);
            const url = await toDataUrl(elementImage(found.image));
            if (!url) return;
            const answer = await ask({ kind: "readText", url });
            if (!answer?.text) return;
            setInputValue(found.input, answer.text);
            const button = [...found.scope.querySelectorAll('button, input[type="submit"], [role="button"]')].find((candidate) => {
              if (!isVisible(candidate)) return false;
              const label = [candidate.textContent, candidate.value, candidate.getAttribute("aria-label")].join(" ").toLowerCase();
              return /verify|submit|continue|check|send|confirm|next/.test(label) || candidate.type === "submit";
            });
            if (button) clickElement(button);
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
                if (rounds >= 30) clearInterval(timer);
              }, 1500);
              window.addEventListener("pageshow", () => handleTop(), { once: true });
            } else if (frameKind) {
              handleFrame();
              let rounds = 0;
              const timer = setInterval(() => {
                rounds += 1;
                handleFrame();
                if (rounds >= 20) clearInterval(timer);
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
