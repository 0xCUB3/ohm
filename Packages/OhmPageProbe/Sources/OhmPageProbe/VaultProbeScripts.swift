import Foundation
import OhmCore

extension ProbeScript {
    // MARK: - Actions - Read-Back Redaction

    /// Wraps an arbitrary JS `expression` evaluated on a page so any live value held by
    /// `<input type="password">`, `autocomplete="current-password"|"new-password"|"one-time-code"`,
    /// or vault-filled elements recorded in the isolated-world `WeakSet` is scrubbed to
    /// `[REDACTED]` before leaving the page.
    public static func redactedEvaluateScript(_ expression: String) -> String {
        let encodedExpr = ProbeScript.encodeJSONString(expression)
        return """
            (async () => {
            const REDACTED = '[REDACTED]';
            const vaultFilled = globalThis.__ohmVaultFilledElements instanceof WeakSet
              ? globalThis.__ohmVaultFilledElements : null;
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
            for (const el of root.querySelectorAll('input, textarea, [data-ohm-vault-filled], [data-ohm-sensitive]')) {
            const isVaultFilled = vaultFilled?.has(el) === true || el.hasAttribute('data-ohm-vault-filled');
            if (!isVaultFilled && !el.matches(selector)) continue;
            const val = typeof el.value === 'string' ? el.value : '';
            if (val.length >= 3) {
            flushSingleChars();
            secrets.add(val);
            } else if (val.length === 1 && isVaultFilled) {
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

    /// Origin/custom-script checks and field helpers shared by all vault fill scripts.
    private static func vaultPreamble(expectedOrigin: String?) -> String {
        """
            const EXPECTED_ORIGIN = \(ProbeScript.encodeJSONString(expectedOrigin));
            if (EXPECTED_ORIGIN && window.location.origin !== EXPECTED_ORIGIN) {
            return { ok: false, filled: [], error: 'origin_mismatch' };
            }
            if (window.__ohmCustomScriptRan === true) {
            return { ok: false, filled: [], error: 'custom_script_ran' };
            }
            const markVaultFilled = () => {
            if (window.__ohmVaultDocumentFilled !== true) {
            Object.defineProperty(window, '__ohmVaultDocumentFilled', { value: true, writable: false, configurable: false });
            }
            };
            const isVisible = (el) => {
            if (!el || el.disabled || el.readOnly) return false;
            const style = window.getComputedStyle(el);
            if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return false;
            const rect = el.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
            };
            const setNativeValue = (el, val) => {
            const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
            el.focus();
            if (setter) setter.call(el, val); else el.value = val;
            el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
            };
            const vaultFilledElements = (() => {
            if (globalThis.__ohmVaultFilledElements instanceof WeakSet) return globalThis.__ohmVaultFilledElements;
            const set = new WeakSet();
            try {
            Object.defineProperty(globalThis, '__ohmVaultFilledElements', {
            value: set,
            enumerable: false,
            writable: false,
            configurable: false
            });
            } catch (_) {}
            return set;
            })();
            const setSecret = (el, val) => {
            markVaultFilled();
            vaultFilledElements.add(el);
            el.style.setProperty('-webkit-text-security', 'disc', 'important');
            setNativeValue(el, val);
            };
            const collectInputs = (root, out = []) => {
            if (!root || typeof root.querySelectorAll !== 'function') return out;
            for (const el of root.querySelectorAll('input')) out.push(el);
            for (const node of root.querySelectorAll('*')) if (node.shadowRoot) collectInputs(node.shadowRoot, out);
            return out;
            };
            const inputs = collectInputs(document).filter(isVisible);
        """
    }

    private static func vaultFillHelpers(expectedOrigin: String?) -> String {
        vaultPreamble(expectedOrigin: expectedOrigin) + "\nmarkVaultFilled();"
    }

    /// Injects `username` and/or `password` natively into the page's login form, recording filled
    /// password fields in the isolated-world `WeakSet` without mutating DOM attributes, and returns
    /// ONLY `{ ok, filled: [...] }` with zero secret values.
    public static func vaultFillLoginScript(
        username: String?,
        password: String?,
        expectedOrigin: String? = nil
    ) -> String {
        let userLiteral = ProbeScript.encodeJSONString(username)
        let passLiteral = ProbeScript.encodeJSONString(password)
        return """
            (() => {
            \(vaultFillHelpers(expectedOrigin: expectedOrigin))
            const USERNAME = \(userLiteral);
            const PASSWORD = \(passLiteral);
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
            setSecret(passwordInput, PASSWORD);
            filled.push('password');
            }
            const missed = [];
            if (USERNAME && USERNAME.length > 0 && !usernameInput) missed.push('username');
            if (PASSWORD && PASSWORD.length > 0 && !passwordInput) missed.push('password');
            return { ok: filled.length > 0, filled, missed };
            })()
            """
    }

    /// Fills one specific field resolved from a snapshot `ref` inside the current document (main or child frame).
    /// Secret fields (`password`, `code`) are recorded in the isolated-world `WeakSet` and never echoed.
    public static func vaultFillFieldScript(
        ref: String,
        value: String,
        field: String,
        expectedOrigin: String
    ) -> String {
        let refLiteral = ProbeScript.encodeJSONString(ref)
        let valLiteral = ProbeScript.encodeJSONString(value)
        let fieldLiteral = ProbeScript.encodeJSONString(field)
        return """
            (() => {
            \(vaultFillHelpers(expectedOrigin: expectedOrigin))
            \(ProbeScript.resolveProbeEntryJSHelper)
            const entry = resolveProbeEntry(globalThis.__ohmProbeMap, \(refLiteral));
            const el = entry?.el;
            if (!el || !el.isConnected || el.disabled || el.readOnly) return { ok: false, filled: [], missed: [\(fieldLiteral)] };
            const FIELD = \(fieldLiteral);
            const VALUE = \(valLiteral);
            // A password goes only where a site takes one, never into a field whose text it would show or publish.
            const isInput = el instanceof HTMLInputElement;
            const tokens = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/);
            const takesPassword = isInput && (el.type === 'password' || tokens.includes('current-password'));
            if (!isInput || (FIELD === 'password' && !takesPassword)) {
            return { ok: false, filled: [], missed: [FIELD] };
            }
            if (FIELD === 'username') {
            setNativeValue(el, VALUE);
            } else {
            setSecret(el, VALUE);
            }
            return { ok: true, filled: [FIELD], missed: [] };
            })()
            """
    }

    /// Submits the login or code form containing the focused/filled input when a clear submit control exists.
    public static func vaultSubmitFormScript(expectedOrigin: String) -> String {
        return """
            (() => {
            \(vaultPreamble(expectedOrigin: expectedOrigin))
            const active = document.activeElement;
            const field = (active instanceof HTMLInputElement && isVisible(active) ? active : null)
              || inputs.find((el) => (el.type || '').toLowerCase() === 'password')
              || inputs.find((el) => /username|email|one-time-code/i.test(el.getAttribute('autocomplete') || ''));
            if (!field) return { submitted: false };
            const form = field.form || field.closest('form');
            const scope = form || document;
            const controls = [...scope.querySelectorAll('button, input[type="submit"], input[type="image"], [role="button"]')]
              .filter((el) => isVisible(el) && !el.disabled && el.getAttribute('aria-disabled') !== 'true');
            const submit = controls.find((el) => el.type === 'submit' && !/passkey|security key/i.test(el.textContent || ''))
              || controls.find((el) => /^(sign in|log in|login|continue|next|verify|submit|anmelden|weiter|se connecter|continuer|iniciar sesión|continuar|accedi|次へ|続行|登录|登入|继续|로그인|계속)$/i.test((el.getAttribute('aria-label') || el.innerText || el.value || '').trim()));
            if (submit) { submit.click(); return { submitted: true }; }
            if (form && typeof form.requestSubmit === 'function') { form.requestSubmit(); return { submitted: true }; }
            return { submitted: false };
            })()
            """
    }

    /// Injects a TOTP `code` natively into the one OTP input or the split single-digit OTP boxes the page has for one,
    /// recording every filled field in the isolated-world `WeakSet` without mutating DOM attributes,
    /// and returns ONLY `{ ok, filled: ["totp"] }` without echoing the code.
    public static func vaultFillTOTPScript(code: String, expectedOrigin: String? = nil) -> String {
        let codeLiteral = ProbeScript.encodeJSONString(code)
        return """
            (() => {
            \(vaultFillHelpers(expectedOrigin: expectedOrigin))
            const CODE = \(codeLiteral);
            if (!CODE) return { ok: false, filled: [] };
            const tokens = (el, name) => (el.getAttribute(name) || '').split(/\\s+/).filter(Boolean);
            const declares = (el, token) => tokens(el, 'autocomplete').some((said) => token.test(said));
            const isCalled = (el, words) => [
            el.name, el.id, el.placeholder, el.getAttribute('aria-label'), ...Array.from(el.labels || [], (l) => l.textContent),
            ...tokens(el, 'aria-labelledby').map((id) => el.getRootNode().getElementById?.(id)?.textContent)
            ].some((said) => said && words.test(said.trim()));
            const CODE_TOKEN = /^one-time-code$/i;
            const OTHER_TOKEN = /^(username|email|(current|new)-password|postal-code|tel(-.+)?|cc-.+)$/i;
            const CALLED_CODE = /(^|[^a-z])(otp|mfa)|(otp|mfa)([^a-z]|$)|2fa|totp|one.?time|two.?factor|authenticator|passcode|security.?code|token|(verification|verify|auth|authentication).?code|^\\W*verification\\W*$/i;
            const CALLED_SHORT = /Otp|Mfa/;
            const CALLED_SOME_CODE = /(^|[^a-z])code([^a-z]|$)/i;
            const CALLED_OTHER = /coupon|promo|voucher|discount|referral|invit|gift|postal|post.?code|zip|pin.?code|(area|country|sort|dial(ing)?|product|item).?code|captcha|phone.?(num|no([^a-z]|$))|^\\W*(phone|mobile|tel)/i;
            const CALLED_CARD = /card.?(num|no([^a-z]|$)|security|verification|code|holder)|cc.?num|credit.?card|cvc|cvv|cvn/i;
            const hasCard = inputs.some((el) => declares(el, /^cc-/i) || isCalled(el, CALLED_CARD));
            const candidates = inputs.filter((el) => declares(el, CODE_TOKEN)
            ? ['text', 'tel', 'number', 'password'].includes(el.type)
            : ['text', 'tel', 'number'].includes(el.type)
            && !(hasCard || declares(el, OTHER_TOKEN) || isCalled(el, CALLED_OTHER)));
            const boxes = candidates.filter((el) => el.maxLength === 1);
            if (boxes.length === CODE.length) {
            boxes.forEach((el, place) => setSecret(el, CODE[place]));
            return { ok: true, filled: ['totp'] };
            }
            const fits = candidates.filter((el) => el.maxLength < 0 || el.maxLength >= CODE.length);
            const target = fits.find((el) => declares(el, CODE_TOKEN)) || fits.find((el) =>
            isCalled(el, CALLED_CODE) || isCalled(el, CALLED_SHORT)
            || ((el.type !== 'text' || el.inputMode === 'numeric') && el.maxLength <= 10 && isCalled(el, CALLED_SOME_CODE)));
            if (!target) return { ok: false, filled: [] };
            setSecret(target, CODE);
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
    /// alone. With no password it only says whether there are any, whether the form asks for
    /// the current one too, and the account it names.
    public static func vaultNewPasswordScript(password: String?, expectedOrigin: String) -> String {
        """
            (() => {
            \(vaultPreamble(expectedOrigin: expectedOrigin))
            const PASSWORD = \(ProbeScript.encodeJSONString(password));
            const says = (el, words) => words.test([el.autocomplete, el.name, el.id, el.placeholder, el.getAttribute('aria-label')].join(' '));
            const all = inputs.filter((el) => (el.type || '').toLowerCase() === 'password');
            const marked = all.filter((el) => (el.autocomplete || '').includes('new-password'));
            const rest = all.filter((el) => !says(el, /current|old|existing/i));
            const fields = marked.length ? marked : rest.length > 2 ? rest.slice(1) : rest;
            if (!fields.length) return { ok: false };
            const scope = fields[0].form || document;
            const named = [...scope.querySelectorAll('input')].find((el) =>
            ['text', 'email', 'tel', ''].includes((el.type || 'text').toLowerCase()) && says(el, /user|email|login|account/i) && el.value);
            if (PASSWORD === null) return { ok: true, account: named?.value || '', asksForCurrent: all.length > fields.length };
            for (const el of fields) setSecret(el, PASSWORD);
            return { ok: true, filled: ['new_password'] };
            })()
        """
    }

    // MARK: - Actions - WebAuthn Virtual Authenticator Bridge

    /// Shared WebAuthn `CredentialsContainer.prototype.get` / `.create` override that constructs
    /// prototype-linked `PublicKeyCredential` and `AuthenticatorAssertionResponse` /
    /// `AuthenticatorAttestationResponse` objects and delegates transport to `sendPayload`
    /// without exposing `globalThis.__ohm*` globals. The wrappers are Proxy
    /// functions, so they keep the native `Function.prototype.toString` output
    /// without replacing any standard function on the page.
    private static func webAuthnOverrideBody(
        initSetupJS: String = "",
        transportSetupJS: String
    ) -> String {
        """
            (() => {
            \(initSetupJS)
            if (!navigator.credentials) return;
            const credsProto = globalThis.CredentialsContainer?.prototype;
            const getOwner = credsProto && Object.getOwnPropertyDescriptor(credsProto, 'get')
            ? credsProto : navigator.credentials;
            const createOwner = credsProto && Object.getOwnPropertyDescriptor(credsProto, 'create')
            ? credsProto : navigator.credentials;
            const getDesc = Object.getOwnPropertyDescriptor(getOwner, 'get');
            const createDesc = Object.getOwnPropertyDescriptor(createOwner, 'create');
            if (typeof getDesc?.value !== 'function' || typeof createDesc?.value !== 'function') return;
            const origGet = getDesc.value;
            const origCreate = createDesc.value;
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
            \(transportSetupJS)
            if (typeof sendToBridge !== 'function') return;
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
            const refusal = (name) => new DOMException(
            name === 'InvalidStateError'
            ? 'A passkey for this account is already saved.'
            : 'The operation either timed out or was not allowed.', name);
            const make = (type, values, calls = {}) => {
            const object = Object.create(globalThis[type]?.prototype ?? Object.prototype);
            for (const [name, value] of Object.entries(values)) {
            Object.defineProperty(object, name, { value, enumerable: true });
            }
            for (const [name, value] of Object.entries(calls)) {
            Object.defineProperty(object, name, { value, enumerable: false });
            }
            return object;
            };
            const buildCredential = (res, response, responseJSON, extensions = {}) => {
            const described = { type: 'public-key', authenticatorAttachment: 'platform' };
            return make('PublicKeyCredential', {
            id: res.credentialID, rawId: fromBase64URL(res.credentialID), ...described, response
            }, {
            getClientExtensionResults: () => extensions,
            toJSON: () => ({
            id: res.credentialID, rawId: res.credentialID, ...described,
            response: responseJSON, clientExtensionResults: extensions
            })
            });
            };
            const buildAssertionCredential = (res) => buildCredential(res, make('AuthenticatorAssertionResponse', {
            clientDataJSON: fromBase64URL(res.clientDataJSON),
            authenticatorData: fromBase64URL(res.authenticatorData),
            signature: fromBase64URL(res.signature),
            userHandle: res.userHandle ? fromBase64URL(res.userHandle) : null
            }), {
            clientDataJSON: res.clientDataJSON,
            authenticatorData: res.authenticatorData,
            signature: res.signature,
            userHandle: res.userHandle || null
            });
            const waitForChoice = (receiver, options, payload) => new Promise((resolve, reject) => {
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
            origGet.call(receiver, { ...options, signal: system.signal }).then(
            (credential) => settle(() => resolve(credential)),
            (error) => {
            if (error?.name !== 'NotAllowedError' && error?.name !== 'AbortError') settle(() => reject(error));
            });
            });
            const answers = async (native, ours) => {
            const support = await askNative({ kind: 'support' }, { patience: 2000 });
            return support.supported ? ours(support, native) : await native();
            };
            const override = (name, ours) => {
            // WebKit can inherit isConditionalMediationAvailable from Credential.
            // Shadow it only on PublicKeyCredential, leaving other credential types alone.
            const descriptor = Object.getOwnPropertyDescriptor(PublicKeyCredential, name)
            ?? Object.getOwnPropertyDescriptor(Object.getPrototypeOf(PublicKeyCredential), name);
            if (typeof descriptor?.value !== 'function') return;
            const original = descriptor.value;
            const wrapped = new Proxy(original, {
            apply(target, receiver, args) {
            return answers(() => Reflect.apply(target, PublicKeyCredential, args), ours);
            }
            });
            Object.defineProperty(PublicKeyCredential, name, {
            value: wrapped,
            configurable: descriptor.configurable,
            enumerable: descriptor.enumerable,
            writable: descriptor.writable
            });
            };
            if (typeof PublicKeyCredential === 'function') {
            override('isConditionalMediationAvailable', () => true);
            override('isUserVerifyingPlatformAuthenticatorAvailable', () => true);
            override('getClientCapabilities', async (support, native) => ({
            ...await native(),
            ...(support.system ? {} : {
            conditionalCreate: false, hybridTransport: false, relatedOrigins: false,
            'extension:prf': false, 'extension:largeBlob': false
            }),
            conditionalGet: true, passkeyPlatformAuthenticator: true, userVerifyingPlatformAuthenticator: true
            }));
            }
            const buildAttestationCredential = (res) => {
            const authenticatorData = fromBase64URL(res.authenticatorData);
            const publicKey = res.publicKeySPKI ? fromBase64URL(res.publicKeySPKI) : null;
            const response = make('AuthenticatorAttestationResponse', {
            clientDataJSON: fromBase64URL(res.clientDataJSON),
            attestationObject: fromBase64URL(res.attestationObject)
            }, {
            getAuthenticatorData: () => authenticatorData,
            getTransports: () => ['internal'],
            getPublicKey: () => publicKey,
            getPublicKeyAlgorithm: () => -7
            });
            return buildCredential(res, response, {
            clientDataJSON: res.clientDataJSON,
            attestationObject: res.attestationObject,
            authenticatorData: res.authenticatorData,
            publicKey: res.publicKeySPKI,
            publicKeyAlgorithm: -7,
            transports: ['internal']
            }, res.isDiscoverable ? { credProps: { rk: true } } : {});
            };
            const defineMethod = (owner, name, descriptor, fn) => {
            const wrapped = new Proxy(descriptor.value, {
            apply(target, receiver, args) {
            return fn.apply(receiver, args);
            }
            });
            Object.defineProperty(owner, name, {
            value: wrapped,
            configurable: descriptor.configurable,
            enumerable: descriptor.enumerable,
            writable: descriptor.writable
            });
            };
            defineMethod(getOwner, 'get', getDesc, async function get(options) {
            const pk = options && options.publicKey;
            if (!pk) return origGet.call(this, options);
            const named = Array.isArray(pk.allowCredentials) ? pk.allowCredentials : [];
            const payload = {
            kind: 'get',
            rpId: pk.rpId || location.hostname,
            origin: location.origin,
            challenge: toBase64URL(pk.challenge),
            allowCredentials: named.map((c) => toBase64URL(c.id)).filter(Boolean),
            isForSecurityKey: named.length > 0 && named.every((c) => c.transports?.length
            && c.transports.every((t) => ['usb', 'nfc', 'ble', 'smart-card'].includes(t))),
            isActivated: navigator.userActivation?.isActive ?? true,
            mediation: options.mediation || 'optional',
            userVerification: pk.userVerification || 'preferred'
            };
            if (payload.mediation === 'conditional') return waitForChoice(this, options, payload);
            const res = await askNative(payload, { signal: options.signal });
            if (!res || res.fallback) return origGet.call(this, options);
            if (res.refused) throw refusal(res.refused);
            return buildAssertionCredential(res);
            });
            defineMethod(createOwner, 'create', createDesc, async function create(options) {
            const pk = options && options.publicKey;
            if (!pk) return origCreate.call(this, options);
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
            if (!res || res.fallback) return origCreate.call(this, options);
            if (res.refused) throw refusal(res.refused);
            return buildAttestationCredential(res);
            });
            })();
        """
    }

    /// Direct page-world bridge script kept for source compatibility; WebKit and
    /// Chromium both route through `webAuthnIsolatedRelayScript` and
    /// `webAuthnMainWorldRelayBridgeScript` so `.page` exposes zero message handlers or globals.
    public static let webAuthnPageBridgeScript = webAuthnOverrideBody(transportSetupJS: postToNative)

    /// Defines `sendToBridge`, which posts a request to the native message handler and says whether
    /// there is one.
    private static let postToNative = """
        const sendToBridge = (payload) => {
        const handler = globalThis.webkit?.messageHandlers?.ohmWebAuthn;
        if (typeof handler?.postMessage === 'function') {
        handler.postMessage(payload);
        return true;
        }
        if (typeof globalThis.__ohmPostMessage === 'function') {
        globalThis.__ohmPostMessage('ohmWebAuthn', payload);
        return true;
        }
        return false;
        };
        """

    private static func webAuthnRelayTransportJS() -> String {
        """
        const randomName = () => {
        if (typeof globalThis.crypto?.randomUUID === 'function') return globalThis.crypto.randomUUID();
        const bytes = new Uint8Array(16);
        globalThis.crypto.getRandomValues(bytes);
        return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
        };
        const reqEvent = randomName();
        const resEvent = randomName();
        let relayReady = false;
        const pendingToRelay = [];
        const flushToRelay = () => {
        while (relayReady && pendingToRelay.length) {
        try { dispatch.call(document, new CE(reqEvent, { detail: stringify(pendingToRelay.shift()) })); } catch (_) {}
        }
        };
        let sendToBridge = null;
        const sendHandshake = () => dispatch.call(document, new CE(HANDSHAKE_EVENT, {
        detail: stringify({ reqEvent, resEvent }),
        cancelable: true
        }));
        const onRelayReady = (ev) => {
        stop.call(ev);
        remove.call(document, READY_EVENT, onRelayReady, true);
        if (!relayReady) sendHandshake();
        };
        add.call(document, resEvent, (ev) => {
        stop.call(ev);
        try {
        const raw = detailOf ? detailOf.call(ev) : ev.detail;
        const data = typeof raw === 'string' ? parse(raw) : raw;
        if (data && data.ack === true) {
        relayReady = true;
        remove.call(document, READY_EVENT, onRelayReady, true);
        flushToRelay();
        return;
        }
        if (data && data.requestId) resolvePending(data.requestId, data.response);
        } catch (_) {}
        }, { capture: true });
        add.call(document, READY_EVENT, onRelayReady, { capture: true });
        if (sendHandshake()) {
        sendToBridge = (payload) => {
        if (!relayReady) {
        if (pendingToRelay.length < 32) pendingToRelay.push(payload);
        return true;
        }
        try {
        dispatch.call(document, new CE(reqEvent, { detail: stringify(payload) }));
        return true;
        } catch (_) {
        return false;
        }
        };
        } else {
        remove.call(document, READY_EVENT, onRelayReady, true);
        }
        """
    }

    /// Tiny per-install handshake preamble paired with `webAuthnMainWorldSharedBodyScript`
    /// so WebKit caches compiled JSC bytecode for the large main-world override across tabs.
    public static func webAuthnMainWorldHandshakePreamble(channelNonce: String) -> String {
        let initEvent = ProbeScript.encodeJSONString("wa-init")
        let handshakeEvent = ProbeScript.encodeJSONString("wa-hs-\(channelNonce)")
        let readyEvent = ProbeScript.encodeJSONString("wa-rdy-\(channelNonce)")
        return """
            (() => {
            "use strict";
            const INIT_EVENT = \(initEvent);
            const HANDSHAKE_EVENT = \(handshakeEvent);
            const READY_EVENT = \(readyEvent);
            const add = EventTarget.prototype.addEventListener;
            const remove = EventTarget.prototype.removeEventListener;
            const stop = Event.prototype.stopImmediatePropagation;
            const detailOf = Object.getOwnPropertyDescriptor(CustomEvent.prototype, 'detail')?.get;
            const onInit = (ev) => {
            stop.call(ev);
            remove.call(document, INIT_EVENT, onInit, true);
            const deliver = detailOf ? detailOf.call(ev) : ev.detail;
            if (typeof deliver === 'function') deliver(HANDSHAKE_EVENT, READY_EVENT);
            };
            add.call(document, INIT_EVENT, onInit, { capture: true });
            })();
            """
    }

    /// Shared static main-world WebAuthn relay body paired with
    /// `webAuthnMainWorldHandshakePreamble(channelNonce:)`. Immediately consumes
    /// `wa-init` before any early return so no page script can harvest the nonce.
    public static let webAuthnMainWorldSharedBodyScript: String = {
        let initEvent = ProbeScript.encodeJSONString("wa-init")
        let initSetup = """
            "use strict";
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
            const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, 'detail')?.get;
            dispatch.call(document, new CE(INIT_EVENT, {
            detail(handshake, ready) {
            HANDSHAKE_EVENT = handshake;
            READY_EVENT = ready;
            }
            }));
            if (!HANDSHAKE_EVENT || !READY_EVENT) return;
            """
        return webAuthnOverrideBody(initSetupJS: initSetup, transportSetupJS: webAuthnRelayTransportJS())
    }()

    /// Main-world bridge script for engines with isolated content worlds (WebKit `.ohm`
    /// and Chromium). Negotiates a per-document random-nonce `CustomEvent` pair with
    /// `webAuthnIsolatedRelayScript` via a symmetric order-independent handshake.
    public static func webAuthnMainWorldRelayBridgeScript(channelNonce: String) -> String {
        let handshakeEvent = ProbeScript.encodeJSONString("wa-hs-\(channelNonce)")
        let readyEvent = ProbeScript.encodeJSONString("wa-rdy-\(channelNonce)")
        let transport = """
            const HANDSHAKE_EVENT = \(handshakeEvent);
            const READY_EVENT = \(readyEvent);
            const add = EventTarget.prototype.addEventListener;
            const remove = EventTarget.prototype.removeEventListener;
            const dispatch = EventTarget.prototype.dispatchEvent;
            const stop = Event.prototype.stopImmediatePropagation;
            const CE = CustomEvent;
            const stringify = JSON.stringify;
            const parse = JSON.parse;
            const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, 'detail')?.get;
            \(webAuthnRelayTransportJS())
            """
        return webAuthnOverrideBody(transportSetupJS: transport)
    }

    /// Isolated-world relay script installed in `WKContentWorld.ohm` on WebKit and via
    /// `BrowserPageContentScripting` on Chromium. Performs a symmetric order-independent
    /// handshake keyed by `channelNonce`, binds per-document random-nonce request/response
    /// events, forwards requests to native, and exposes `globalThis.__ohmResolveWebAuthnRelay`
    /// solely inside the isolated world.
    public static func webAuthnIsolatedRelayScript(channelNonce: String) -> String {
        let handshakeEvent = ProbeScript.encodeJSONString("wa-hs-\(channelNonce)")
        let readyEvent = ProbeScript.encodeJSONString("wa-rdy-\(channelNonce)")
        return """
            (() => {
            if (globalThis.__ohmWebAuthnRelayInstalled) return;
            globalThis.__ohmWebAuthnRelayInstalled = true;
            const HANDSHAKE_EVENT = \(handshakeEvent);
            const READY_EVENT = \(readyEvent);
            const add = EventTarget.prototype.addEventListener;
            const dispatch = EventTarget.prototype.dispatchEvent;
            const stop = Event.prototype.stopImmediatePropagation;
            const prevent = Event.prototype.preventDefault;
            const CE = CustomEvent;
            const stringify = JSON.stringify;
            const parse = JSON.parse;
            const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, 'detail')?.get;
            let resEvent = null;
            let claimed = false;
            \(postToNative)
            globalThis.__ohmResolveWebAuthnRelay = (requestId, response) => {
            if (!resEvent) return;
            try {
            dispatch.call(document, new CE(resEvent, { detail: stringify({ requestId, response }) }));
            } catch (_) {}
            };
            add.call(document, HANDSHAKE_EVENT, (ev) => {
            stop.call(ev);
            if (claimed) {
            prevent.call(ev);
            return;
            }
            let info;
            try {
            const raw = detailOf ? detailOf.call(ev) : ev.detail;
            info = typeof raw === 'string' ? parse(raw) : raw;
            } catch (_) {
            return;
            }
            if (!info || typeof info.reqEvent !== 'string' || !info.reqEvent) return;
            if (typeof info.resEvent !== 'string' || !info.resEvent) return;
            claimed = true;
            resEvent = info.resEvent;
            add.call(document, info.reqEvent, (reqEv) => {
            stop.call(reqEv);
            try {
            const raw = detailOf ? detailOf.call(reqEv) : reqEv.detail;
            const payload = typeof raw === 'string' ? parse(raw) : raw;
            if (!payload || !payload.requestId) return;
            if (!sendToBridge(payload)) globalThis.__ohmResolveWebAuthnRelay(payload.requestId, { fallback: true });
            } catch (_) {}
            }, { capture: true });
            try {
            dispatch.call(document, new CE(resEvent, { detail: stringify({ ack: true }) }));
            } catch (_) {}
            }, { capture: true });
            dispatch.call(document, new CE(READY_EVENT));
            })();
            """
    }
}
