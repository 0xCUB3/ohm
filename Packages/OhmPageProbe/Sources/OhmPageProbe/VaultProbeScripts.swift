import Foundation
import OhmCore

extension ProbeScript {
    // MARK: - Actions - Read-Back Redaction

    /// Wraps an arbitrary JS `expression` evaluated on a page so any live value held by
    /// `<input type="password">`, `autocomplete="current-password"|"new-password"|"one-time-code"`,
    /// or `[data-ohm-vault-filled]` elements is scrubbed to `[REDACTED]` before leaving the page.
    public static func redactedEvaluateScript(_ expression: String) -> String {
        let encodedExpr = encodeJSONLiteral(expression)
        return """
            (async () => {
              const REDACTED = '[REDACTED]';
              const collectSecretValues = () => {
                const secrets = new Set();
                const walk = (root) => {
                  if (!root || typeof root.querySelectorAll !== 'function') return;
                  const selector = [
                    'input[type="password"]',
                    'input[autocomplete~="current-password"]',
                    'input[autocomplete~="new-password"]',
                    'input[autocomplete~="one-time-code"]',
                    '[data-ohm-vault-filled]',
                    '[data-ohm-sensitive]'
                  ].join(', ');
                  const singleChars = [];
                  const flushSingleChars = () => {
                    if (singleChars.length >= 3) secrets.add(singleChars.join(''));
                    singleChars.length = 0;
                  };
                  for (const el of root.querySelectorAll(selector)) {
                    const val = typeof el.value === 'string' ? el.value : '';
                    if (val.length >= 3) {
                      flushSingleChars();
                      secrets.add(val);
                    } else if (val.length === 1 && el.hasAttribute('data-ohm-vault-filled')) {
                      singleChars.push(val);
                    } else {
                      flushSingleChars();
                    }
                  }
                  flushSingleChars();
                  for (const node of root.querySelectorAll('*')) {
                    if (node.shadowRoot) walk(node.shadowRoot);
                    try {
                      if (node.tagName === 'IFRAME' && node.contentDocument) walk(node.contentDocument);
                    } catch (_) {}
                  }
                };
                walk(document);
                return Array.from(secrets).sort((a, b) => b.length - a.length);
              };

              const scrubText = (text, secrets) => {
                let out = String(text ?? '');
                for (const s of secrets) {
                  if (s && out.includes(s)) out = out.split(s).join(REDACTED);
                  try {
                    const enc = encodeURIComponent(s);
                    if (enc && enc !== s && out.includes(enc)) out = out.split(enc).join(REDACTED);
                  } catch (_) {}
                }
                return out;
              };

              const scrubValue = (val, secrets) => {
                if (typeof val === 'string') return scrubText(val, secrets);
                if (Array.isArray(val)) return val.map((item) => scrubValue(item, secrets));
                if (val instanceof Map) {
                  return Array.from(val.entries()).map(([k, v]) => [scrubValue(k, secrets), scrubValue(v, secrets)]);
                }
                if (val instanceof Set) {
                  return Array.from(val.values()).map((v) => scrubValue(v, secrets));
                }
                if (ArrayBuffer.isView(val)) {
                  let text = '';
                  if (val instanceof Uint16Array || val instanceof Int16Array || val instanceof Uint32Array) {
                    text = Array.from(val).map((c) => String.fromCharCode(c)).join('');
                  } else {
                    const bytes = new Uint8Array(val.buffer, val.byteOffset, val.byteLength);
                    try {
                      text = new TextDecoder().decode(bytes);
                    } catch (_) {
                      text = Array.from(bytes).map((b) => String.fromCharCode(b)).join('');
                    }
                  }
                  const scrubbedText = scrubText(text, secrets);
                  if (scrubbedText !== text) return scrubbedText;
                  const items = val instanceof DataView
                    ? new Uint8Array(val.buffer, val.byteOffset, val.byteLength)
                    : val;
                  return scrubText(Array.from(items).join(','), secrets);
                }
                if (val && typeof val === 'object') {
                  const out = {};
                  for (const [k, v] of Object.entries(val)) out[k] = scrubValue(v, secrets);
                  return out;
                }
                return val;
              };

              const secretsBefore = collectSecretValues();
              const expr = \(encodedExpr);
              let result;
              try {
                result = await (0, eval)('(async () => { return (' + expr + '); })()');
              } catch (firstErr) {
                result = await (0, eval)('(async () => { ' + expr + ' })()');
              }
              const secretsAfter = collectSecretValues();
              const allSecrets = Array.from(new Set([...secretsBefore, ...secretsAfter])).sort((a, b) => b.length - a.length);
              const scrubbed = scrubValue(result, allSecrets);
              if (typeof scrubbed === 'string') return scrubbed;
              try {
                return JSON.stringify(scrubbed);
              } catch (_) {
                return scrubText(String(scrubbed), allSecrets);
              }
            })()
            """
    }

    // MARK: - Actions - Blind Vault Injection

    /// Injects `username` and/or `password` natively into the page's login form, stamping filled
    /// password fields with `data-ohm-vault-filled="1"` and `data-ohm-sensitive="1"`, and returns
    /// ONLY `{ ok, filled: [...] }` with zero secret values.
    public static func vaultFillLoginScript(
        username: String?,
        password: String?,
        expectedOrigin: String? = nil
    ) -> String {
        let userLiteral = encodeJSONLiteral(username)
        let passLiteral = encodeJSONLiteral(password)
        let originLiteral = encodeJSONLiteral(expectedOrigin)
        return """
            (() => {
              const EXPECTED_ORIGIN = \(originLiteral);
              if (EXPECTED_ORIGIN && window.location.origin !== EXPECTED_ORIGIN) {
                return { ok: false, filled: [], error: 'origin_mismatch' };
              }
              if (window.__ohmCustomScriptRan === true) {
                return { ok: false, filled: [], error: 'custom_script_ran' };
              }
              if (window.__ohmVaultDocumentFilled !== true) {
                Object.defineProperty(window, '__ohmVaultDocumentFilled', {
                  value: true, writable: false, configurable: false
                });
              }
              const USERNAME = \(userLiteral);
              const PASSWORD = \(passLiteral);
              const isVisible = (el) => {
                if (!el || el.disabled || el.readOnly) return false;
                const style = window.getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return false;
                const rect = el.getBoundingClientRect();
                return rect.width > 0 && rect.height > 0;
              };
              const setNativeValue = (el, val) => {
                const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
                const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
                el.focus();
                if (setter) setter.call(el, val); else el.value = val;
                el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
                el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
              };
              const collectInputs = (root, out = []) => {
                if (!root || typeof root.querySelectorAll !== 'function') return out;
                for (const el of root.querySelectorAll('input')) out.push(el);
                for (const node of root.querySelectorAll('*')) {
                  if (node.shadowRoot) collectInputs(node.shadowRoot, out);
                }
                return out;
              };
              const inputs = collectInputs(document).filter(isVisible);
              const passwordInput = inputs.find((el) => {
                const type = (el.type || '').toLowerCase();
                const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
                return type === 'password' || ac.includes('current-password');
              }) || null;

              const formScope = passwordInput?.form
                ? inputs.filter((el) => el.form === passwordInput.form)
                : inputs;

              const usernameInput = formScope.find((el) => {
                if (el === passwordInput) return false;
                const type = (el.type || 'text').toLowerCase();
                if (!['text', 'email', 'tel', 'search', ''].includes(type)) return false;
                const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
                const hint = [el.name, el.id, el.placeholder, el.getAttribute('aria-label')].filter(Boolean).join(' ').toLowerCase();
                return ac.includes('username') || ac.includes('email') || type === 'email' ||
                  /(user|email|login|account|identifier|handle)/i.test(hint);
              }) || formScope.find((el) => {
                if (el === passwordInput) return false;
                const type = (el.type || 'text').toLowerCase();
                return ['text', 'email'].includes(type);
              }) || null;

              const filled = [];
              if (USERNAME && USERNAME.length > 0 && usernameInput) {
                setNativeValue(usernameInput, USERNAME);
                filled.push('username');
              }
              if (PASSWORD && PASSWORD.length > 0 && passwordInput) {
                passwordInput.setAttribute('data-ohm-vault-filled', '1');
                passwordInput.setAttribute('data-ohm-sensitive', '1');
                // Dots even where the page reveals its password, for a picture an agent takes.
                passwordInput.style.setProperty('-webkit-text-security', 'disc', 'important');
                setNativeValue(passwordInput, PASSWORD);
                filled.push('password');
              }
              return { ok: filled.length > 0, filled };
            })()
            """
    }

    /// Injects a TOTP `code` natively into a single OTP input or split single-digit OTP boxes,
    /// marking every filled field with `data-ohm-vault-filled="1"` and `data-ohm-sensitive="1"`,
    /// and returns ONLY `{ ok, filled: ["totp"] }` without echoing the code.
    public static func vaultFillTOTPScript(code: String, expectedOrigin: String? = nil) -> String {
        let codeLiteral = encodeJSONLiteral(code)
        let originLiteral = encodeJSONLiteral(expectedOrigin)
        return """
            (() => {
              const EXPECTED_ORIGIN = \(originLiteral);
              if (EXPECTED_ORIGIN && window.location.origin !== EXPECTED_ORIGIN) {
                return { ok: false, filled: [], error: 'origin_mismatch' };
              }
              if (window.__ohmCustomScriptRan === true) {
                return { ok: false, filled: [], error: 'custom_script_ran' };
              }
              if (window.__ohmVaultDocumentFilled !== true) {
                Object.defineProperty(window, '__ohmVaultDocumentFilled', {
                  value: true, writable: false, configurable: false
                });
              }
              const CODE = \(codeLiteral);
              if (!CODE) return { ok: false, filled: [] };
              const isVisible = (el) => {
                if (!el || el.disabled || el.readOnly) return false;
                const style = window.getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return false;
                const rect = el.getBoundingClientRect();
                return rect.width > 0 && rect.height > 0;
              };
              const setNativeValue = (el, val) => {
                const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
                el.setAttribute('data-ohm-vault-filled', '1');
                el.setAttribute('data-ohm-sensitive', '1');
                el.style.setProperty('-webkit-text-security', 'disc', 'important');
                el.focus();
                if (setter) setter.call(el, val); else el.value = val;
                el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
                el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
              };
              const collectInputs = (root, out = []) => {
                if (!root || typeof root.querySelectorAll !== 'function') return out;
                for (const el of root.querySelectorAll('input')) out.push(el);
                for (const node of root.querySelectorAll('*')) {
                  if (node.shadowRoot) collectInputs(node.shadowRoot, out);
                }
                return out;
              };
              const inputs = collectInputs(document).filter(isVisible);

              // 1. Prefer split single-character OTP inputs if their count matches CODE.length.
              const singleCharInputs = inputs.filter((el) => {
                const type = (el.type || 'text').toLowerCase();
                if (!['text', 'tel', 'number', 'password', ''].includes(type)) return false;
                return el.maxLength === 1;
              });
              if (singleCharInputs.length === CODE.length) {
                for (let i = 0; i < CODE.length; i++) {
                  setNativeValue(singleCharInputs[i], CODE[i]);
                }
                return { ok: true, filled: ['totp'] };
              }

              // 2. Single OTP input matched by autocomplete, name/id/aria-label, or numeric inputmode.
              const scoreOTP = (el) => {
                const type = (el.type || 'text').toLowerCase();
                if (!['text', 'tel', 'number', 'password', ''].includes(type)) return -1;
                const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
                if (ac.includes('one-time-code')) return 100;
                const hint = [el.name, el.id, el.placeholder, el.getAttribute('aria-label')].filter(Boolean).join(' ').toLowerCase();
                if (/(otp|totp|2fa|mfa|passcode|verification|auth.?code|security.?code|token)/i.test(hint)) return 80;
                if ((el.getAttribute('inputmode') || '').toLowerCase() === 'numeric') return 50;
                if (document.activeElement === el) return 20;
                return 0;
              };
              const target = inputs
                .map((el) => ({ el, score: scoreOTP(el) }))
                .filter((item) => item.score > 0)
                .sort((a, b) => b.score - a.score)[0]?.el || null;

              if (!target) return { ok: false, filled: [] };
              setNativeValue(target, CODE);
              return { ok: true, filled: ['totp'] };
            })()
            """
    }

    /// The page's text a person could read now, with what its fields show, for a check that no filled
    /// secret stands in plain sight. Fields that draw dots are left out.
    public static let plainlyVisibleText = """
        (() => {
          const fields = [...document.querySelectorAll('input, textarea')].filter((el) =>
            (el.type || '').toLowerCase() !== 'password'
              && (getComputedStyle(el).webkitTextSecurity || 'none') === 'none');
          return [document.body?.innerText || '', ...fields.map((el) => el.value)].join('\\n');
        })()
        """

    /// Fills `password` into a form's new password fields, its repeat included, and leaves the current one
    /// alone. With no password it only says whether there are any, and the account the form names.
    public static func vaultNewPasswordScript(password: String?, expectedOrigin: String) -> String {
        """
        (() => {
          if (window.location.origin !== \(encodeJSONLiteral(expectedOrigin))) return { ok: false, error: 'origin_mismatch' };
          if (window.__ohmCustomScriptRan === true) return { ok: false, error: 'custom_script_ran' };
          const PASSWORD = \(encodeJSONLiteral(password));
          const isVisible = (el) => {
            const style = getComputedStyle(el);
            const rect = el.getBoundingClientRect();
            return !el.disabled && !el.readOnly && style.display !== 'none' && style.visibility !== 'hidden'
              && style.opacity !== '0' && rect.width > 0 && rect.height > 0;
          };
          const says = (el, words) => words.test(
            [el.autocomplete, el.name, el.id, el.placeholder, el.getAttribute('aria-label')].join(' '));
          const all = [...document.querySelectorAll('input[type=password]')].filter(isVisible);
          const marked = all.filter((el) => (el.autocomplete || '').includes('new-password'));
          const rest = all.filter((el) => !says(el, /current|old|existing/i));
          const fields = marked.length ? marked : rest.length > 2 ? rest.slice(1) : rest;
          if (!fields.length) return { ok: false };
          const scope = fields[0].form || document;
          const named = [...scope.querySelectorAll('input')].find((el) =>
            ['text', 'email', 'tel', ''].includes((el.type || 'text').toLowerCase())
              && says(el, /user|email|login|account/i) && el.value);
          if (PASSWORD === null) return { ok: true, account: named?.value || '' };
          if (window.__ohmVaultDocumentFilled !== true) {
            Object.defineProperty(window, '__ohmVaultDocumentFilled', { value: true, writable: false, configurable: false });
          }
          const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
          for (const el of fields) {
            el.setAttribute('data-ohm-vault-filled', '1');
            el.setAttribute('data-ohm-sensitive', '1');
            el.style.setProperty('-webkit-text-security', 'disc', 'important');
            el.focus();
            if (set) set.call(el, PASSWORD); else el.value = PASSWORD;
            el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
          }
          return { ok: true, filled: ['new_password'] };
        })()
        """
    }

    // MARK: - Actions - WebAuthn Virtual Authenticator Bridge

    /// Shared WebAuthn `navigator.credentials.get` / `.create` override that constructs
    /// prototype-linked `PublicKeyCredential` and `AuthenticatorAssertionResponse` /
    /// `AuthenticatorAttestationResponse` objects and delegates transport to `sendPayload`.
    private static func webAuthnOverrideBody(transportSetupJS: String) -> String {
        """
        (() => {
          if (globalThis.__ohmWebAuthnInstalled) return;
          if (!navigator.credentials || typeof navigator.credentials.get !== 'function') return;
          globalThis.__ohmWebAuthnInstalled = true;

          const origGet = navigator.credentials.get.bind(navigator.credentials);
          const origCreate = navigator.credentials.create.bind(navigator.credentials);
          const pending = new Map();
          let seq = 0;

          const toBase64URL = (buf) => {
            if (!buf) return '';
            const bytes = ArrayBuffer.isView(buf) ? new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength) : new Uint8Array(buf);
            let bin = '';
            for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
            return btoa(bin).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
          };

          const fromBase64URL = (str) => {
            if (!str) return new ArrayBuffer(0);
            let b64 = String(str).replace(/-/g, '+').replace(/_/g, '/');
            while (b64.length % 4) b64 += '=';
            const bin = atob(b64);
            const bytes = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
            return bytes.buffer;
          };

          const resolvePending = (requestId, response) => {
            const cb = pending.get(requestId);
            if (!cb) return;
            pending.delete(requestId);
            cb(response);
          };

          globalThis.__ohmResolveWebAuthn = resolvePending;

          \(transportSetupJS)

          // Asks Ohm, which may ask the person: a password typed instead of a
          // fingerprint takes its time, so only an Ohm that never answers is
          // given up on. A page that stops waiting tells Ohm.
          const askNative = (payload, { patience = 300000, signal } = {}) => new Promise((resolve, reject) => {
            if (signal?.aborted) { reject(signal.reason); return; }
            const requestId = 'webauthn-' + (++seq) + '-' + Date.now();
            const settle = (finish) => {
              clearTimeout(timer);
              pending.delete(requestId);
              finish();
            };
            const timer = setTimeout(() => settle(() => resolve({ fallback: true })), patience);
            signal?.addEventListener('abort', () => {
              if (pending.has(requestId)) settle(() => reject(signal.reason));
            }, { once: true });
            pending.set(requestId, (response) => settle(() => resolve(response || { fallback: true })));
            if (!sendToBridge({ ...payload, requestId })) settle(() => resolve({ fallback: true }));
          });

          // What Ohm said no to, as the error a page expects for it.
          const refusal = (name) => new DOMException(
            name === 'InvalidStateError'
              ? 'A passkey for this account is already saved.'
              : 'The operation either timed out or was not allowed.', name);

          const buildAssertionCredential = (res) => {
            const rawId = fromBase64URL(res.credentialID);
            const clientDataJSON = fromBase64URL(res.clientDataJSON);
            const authenticatorData = fromBase64URL(res.authenticatorData);
            const signature = fromBase64URL(res.signature);
            const userHandle = res.userHandle ? fromBase64URL(res.userHandle) : null;

            const responseProto = typeof AuthenticatorAssertionResponse !== 'undefined'
              ? AuthenticatorAssertionResponse.prototype
              : Object.prototype;
            const response = Object.create(responseProto);
            Object.defineProperties(response, {
              clientDataJSON: { value: clientDataJSON, enumerable: true },
              authenticatorData: { value: authenticatorData, enumerable: true },
              signature: { value: signature, enumerable: true },
              userHandle: { value: userHandle, enumerable: true }
            });

            const credProto = typeof PublicKeyCredential !== 'undefined'
              ? PublicKeyCredential.prototype
              : Object.prototype;
            const cred = Object.create(credProto);
            Object.defineProperties(cred, {
              id: { value: res.credentialID, enumerable: true },
              rawId: { value: rawId, enumerable: true },
              type: { value: 'public-key', enumerable: true },
              authenticatorAttachment: { value: 'platform', enumerable: true },
              response: { value: response, enumerable: true },
              getClientExtensionResults: { value: () => ({}), enumerable: false },
              toJSON: {
                value: () => ({
                  id: res.credentialID,
                  rawId: res.credentialID,
                  type: 'public-key',
                  authenticatorAttachment: 'platform',
                  response: {
                    clientDataJSON: res.clientDataJSON,
                    authenticatorData: res.authenticatorData,
                    signature: res.signature,
                    userHandle: res.userHandle || null
                  },
                  clientExtensionResults: {}
                }),
                enumerable: false
              }
            });
            return cred;
          };

          // A request the page leaves waiting for the person to pick a passkey
          // from a field's suggestions. The system's own wait runs beside
          // Ohm's, and the page hears only of a passkey the person chose:
          // never whether Ohm keeps one, nor that nothing was found. Ohm hears
          // when the page stops waiting, so it offers no passkey after that.
          const waitForChoice = (options, payload) => new Promise((resolve, reject) => {
            const signal = options.signal;
            if (signal?.aborted) { reject(signal.reason); return; }
            const system = new AbortController();
            const requestId = 'webauthn-' + (++seq) + '-' + Date.now();
            const settle = (finish) => {
              if (pending.delete(requestId)) sendToBridge({ kind: 'cancel', requestId });
              finish();
            };
            signal?.addEventListener('abort', () => {
              system.abort(signal.reason);
              settle(() => reject(signal.reason));
            }, { once: true });
            pending.set(requestId, (response) => {
              if (!response || response.fallback) return;
              system.abort();
              resolve(buildAssertionCredential(response));
            });
            sendToBridge({ ...payload, requestId });
            origGet({ ...options, signal: system.signal }).then(
              (credential) => settle(() => resolve(credential)),
              (error) => {
                if (error?.name !== 'NotAllowedError' && error?.name !== 'AbortError') settle(() => reject(error));
              });
          });

          // Without passkeys of the system's own, the engine tells sites that
          // nothing here verifies a person or suggests a passkey, and they
          // never ask. Ohm does both, so where it can, the page hears so.
          // Whether Ohm keeps a passkey for the site stays out of it.
          const answers = async (native, ours) => {
            const support = await askNative({ kind: 'support' }, { patience: 2000 });
            return support.supported ? ours(support, native) : await native();
          };
          const override = (name, ours) => {
            const native = PublicKeyCredential[name]?.bind(PublicKeyCredential);
            if (!native) return;
            Object.defineProperty(PublicKeyCredential, name, {
              value: { async [name]() { return await answers(native, ours); } }[name],
              configurable: true, enumerable: true, writable: true
            });
          };
          if (typeof PublicKeyCredential === 'function') {
            override('isConditionalMediationAvailable', () => true);
            override('isUserVerifyingPlatformAuthenticatorAvailable', () => true);
            override('getClientCapabilities', async (support, native) => ({
              ...await native(),
              // What only the system can do, it does only for an app it lets.
              ...(support.system ? {} : {
                conditionalCreate: false, hybridTransport: false, relatedOrigins: false,
                'extension:prf': false, 'extension:largeBlob': false
              }),
              conditionalGet: true, passkeyPlatformAuthenticator: true, userVerifyingPlatformAuthenticator: true
            }));
          }

          const buildAttestationCredential = (res) => {
            const rawId = fromBase64URL(res.credentialID);
            const attestationObject = fromBase64URL(res.attestationObject);
            const clientDataJSON = fromBase64URL(res.clientDataJSON);
            const authenticatorData = fromBase64URL(res.authenticatorData);
            const publicKeySPKI = res.publicKeySPKI ? fromBase64URL(res.publicKeySPKI) : null;
            const extensions = res.isDiscoverable ? { credProps: { rk: true } } : {};

            const responseProto = typeof AuthenticatorAttestationResponse !== 'undefined'
              ? AuthenticatorAttestationResponse.prototype
              : Object.prototype;
            const response = Object.create(responseProto);
            Object.defineProperties(response, {
              clientDataJSON: { value: clientDataJSON, enumerable: true },
              attestationObject: { value: attestationObject, enumerable: true },
              getAuthenticatorData: { value: () => authenticatorData, enumerable: false },
              getTransports: { value: () => ['internal'], enumerable: false },
              getPublicKey: { value: () => publicKeySPKI, enumerable: false },
              getPublicKeyAlgorithm: { value: () => -7, enumerable: false }
            });

            const credProto = typeof PublicKeyCredential !== 'undefined'
              ? PublicKeyCredential.prototype
              : Object.prototype;
            const cred = Object.create(credProto);
            Object.defineProperties(cred, {
              id: { value: res.credentialID, enumerable: true },
              rawId: { value: rawId, enumerable: true },
              type: { value: 'public-key', enumerable: true },
              authenticatorAttachment: { value: 'platform', enumerable: true },
              response: { value: response, enumerable: true },
              getClientExtensionResults: { value: () => extensions, enumerable: false },
              toJSON: {
                value: () => ({
                  id: res.credentialID,
                  rawId: res.credentialID,
                  type: 'public-key',
                  authenticatorAttachment: 'platform',
                  response: {
                    clientDataJSON: res.clientDataJSON,
                    attestationObject: res.attestationObject,
                    authenticatorData: res.authenticatorData,
                    publicKey: res.publicKeySPKI,
                    publicKeyAlgorithm: -7,
                    transports: ['internal']
                  },
                  clientExtensionResults: extensions
                }),
                enumerable: false
              }
            });
            return cred;
          };

          navigator.credentials.get = async function(options) {
            const pk = options && options.publicKey;
            if (!pk) return origGet(options);
            const named = Array.isArray(pk.allowCredentials) ? pk.allowCredentials : [];
            const payload = {
              kind: 'get',
              rpId: pk.rpId || location.hostname,
              origin: location.origin,
              challenge: toBase64URL(pk.challenge),
              allowCredentials: named.map((c) => toBase64URL(c.id)).filter(Boolean),
              // Whether only a security key could answer.
              isForSecurityKey: named.length > 0 && named.every((c) => c.transports?.length
                && c.transports.every((t) => ['usb', 'nfc', 'ble', 'smart-card'].includes(t))),
              isActivated: navigator.userActivation?.isActive ?? true,
              mediation: options.mediation || 'optional',
              userVerification: pk.userVerification || 'preferred'
            };
            if (payload.mediation === 'conditional') return waitForChoice(options, payload);
            const res = await askNative(payload, { signal: options.signal });
            if (!res || res.fallback) return origGet(options);
            if (res.refused) throw refusal(res.refused);
            return buildAssertionCredential(res);
          };

          navigator.credentials.create = async function(options) {
            const pk = options && options.publicKey;
            if (!pk) return origCreate(options);
            const res = await askNative({
              kind: 'create',
              rpId: pk.rp?.id || location.hostname,
              origin: location.origin,
              challenge: toBase64URL(pk.challenge),
              userHandle: toBase64URL(pk.user?.id),
              userName: pk.user?.name || '',
              userDisplayName: pk.user?.displayName || pk.user?.name || '',
              algorithms: (pk.pubKeyCredParams || []).map((parameter) => Number(parameter.alg)),
              excludeCredentials: (pk.excludeCredentials || []).map((c) => toBase64URL(c.id)).filter(Boolean),
              isForSecurityKey: pk.authenticatorSelection?.authenticatorAttachment === 'cross-platform',
              asksForProperties: pk.extensions?.credProps === true,
              isActivated: navigator.userActivation?.isActive ?? true,
              mediation: options.mediation || 'optional'
            }, { signal: options.signal });
            if (!res || res.fallback) return origCreate(options);
            if (res.refused) throw refusal(res.refused);
            return buildAttestationCredential(res);
          };
        })();
        """
    }

    /// Direct page-world bridge script (used on WebKit where the message handler is registered
    /// in `.page` world). Intercepts `navigator.credentials.get` / `.create`, queries Ohm Vault,
    /// and transparently falls back to macOS `ASAuthorization` when Ohm Vault returns `{ fallback: true }`.
    public static func webAuthnPageBridgeScript(handlerName: String = "ohmWebAuthn") -> String {
        let handlerLiteral = encodeJSONLiteral(handlerName)
        let transport = """
              const HANDLER = \(handlerLiteral);
              const sendToBridge = (payload) => {
                const wk = globalThis.webkit?.messageHandlers?.[HANDLER];
                if (wk && typeof wk.postMessage === 'function') {
                  wk.postMessage(payload);
                  return true;
                }
                const ohmPost = globalThis.__ohmPostMessage;
                if (typeof ohmPost === 'function') {
                  ohmPost(HANDLER, payload);
                  return true;
                }
                return false;
              };
            """
        return webAuthnOverrideBody(transportSetupJS: transport)
    }

    /// Main-world bridge script for engines whose content scripts run in an isolated world
    /// (such as Chromium). Communicates with `webAuthnIsolatedRelayScript` over a per-page
    /// random-nonce `CustomEvent` pair and also accepts direct `globalThis.__ohmResolveWebAuthn` calls.
    public static func webAuthnMainWorldRelayBridgeScript(channelNonce: String) -> String {
        let reqEvent = encodeJSONLiteral("__ohm_webauthn_req_\(channelNonce)")
        let resEvent = encodeJSONLiteral("__ohm_webauthn_res_\(channelNonce)")
        let transport = """
              const REQ_EVENT = \(reqEvent);
              const RES_EVENT = \(resEvent);
              document.addEventListener(RES_EVENT, (ev) => {
                try {
                  const data = typeof ev.detail === 'string' ? JSON.parse(ev.detail) : ev.detail;
                  if (data && data.requestId) resolvePending(data.requestId, data.response);
                } catch (_) {}
              });
              const sendToBridge = (payload) => {
                try {
                  document.dispatchEvent(new CustomEvent(REQ_EVENT, { detail: JSON.stringify(payload) }));
                  return true;
                } catch (_) {
                  return false;
                }
              };
            """
        return webAuthnOverrideBody(transportSetupJS: transport)
    }

    /// Isolated-world relay script installed via `BrowserPageContentScripting` on Chromium.
    /// Listens for main-world WebAuthn requests keyed by `channelNonce`, forwards them to the
    /// native message handler, and exposes `globalThis.__ohmResolveWebAuthnRelay` for relaying
    /// responses back into the main world.
    public static func webAuthnIsolatedRelayScript(
        handlerName: String = "ohmWebAuthn",
        channelNonce: String
    ) -> String {
        let handlerLiteral = encodeJSONLiteral(handlerName)
        let reqEvent = encodeJSONLiteral("__ohm_webauthn_req_\(channelNonce)")
        let resEvent = encodeJSONLiteral("__ohm_webauthn_res_\(channelNonce)")
        return """
            (() => {
              if (globalThis.__ohmWebAuthnRelayInstalled) return;
              globalThis.__ohmWebAuthnRelayInstalled = true;
              const HANDLER = \(handlerLiteral);
              const REQ_EVENT = \(reqEvent);
              const RES_EVENT = \(resEvent);

              const postToNative = (payload) => {
                const wk = globalThis.webkit?.messageHandlers?.[HANDLER];
                if (wk && typeof wk.postMessage === 'function') {
                  wk.postMessage(payload);
                  return true;
                }
                const ohmPost = globalThis.__ohmPostMessage;
                if (typeof ohmPost === 'function') {
                  ohmPost(HANDLER, payload);
                  return true;
                }
                return false;
              };

              globalThis.__ohmResolveWebAuthnRelay = (requestId, response) => {
                document.dispatchEvent(new CustomEvent(RES_EVENT, {
                  detail: JSON.stringify({ requestId, response })
                }));
              };

              document.addEventListener(REQ_EVENT, (ev) => {
                try {
                  const payload = typeof ev.detail === 'string' ? JSON.parse(ev.detail) : ev.detail;
                  if (!payload || !payload.requestId) return;
                  if (!postToNative(payload)) {
                    globalThis.__ohmResolveWebAuthnRelay(payload.requestId, { fallback: true });
                  }
                } catch (_) {}
              });
            })();
            """
    }

    private static func encodeJSONLiteral(_ string: String?) -> String {
        guard let string else { return "null" }
        guard let data = try? JSONSerialization.data(withJSONObject: [string], options: []),
            let encoded = String(data: data, encoding: .utf8),
            encoded.count >= 2
        else {
            return "null"
        }
        return String(encoded.dropFirst().dropLast())
    }
}
