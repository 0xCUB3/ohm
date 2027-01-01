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

    /// Origin/custom-script checks and composed-tree field helpers shared by all vault scripts.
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
            const composedParent = (node) => node ? (node.parentNode || (node instanceof ShadowRoot ? node.host : null)) : null;
            const isVisible = (el) => {
            if (!el || el.disabled || el.readOnly) return false;
            for (let cur = el; cur && cur.nodeType === 1; cur = composedParent(cur)) {
            if (cur.hasAttribute('hidden') || cur.hasAttribute('inert')) return false;
            const style = window.getComputedStyle(cur);
            if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) return false;
            if (cur !== el && (style.overflow === 'hidden' || style.overflow === 'clip' || style.overflowY === 'hidden' || style.overflowY === 'clip')) {
            const box = cur.getBoundingClientRect();
            if (box.width <= 0 || box.height <= 0) return false;
            }
            }
            const rect = el.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
            };
            const setNativeValue = (el, val) => {
            const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
            el.focus();
            if (setter) setter.call(el, val); else el.value = val;
            try {
            el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText' }));
            } catch (_) {
            el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            }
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
            const ALLOWED_ORIGIN = EXPECTED_ORIGIN || window.location.origin;
            const collectRoots = (root, out = [], seen = new Set()) => {
            if (!root || seen.has(root) || typeof root.querySelectorAll !== 'function') return out;
            seen.add(root);
            out.push(root);
            for (const node of root.querySelectorAll('*')) {
            if (node.shadowRoot) collectRoots(node.shadowRoot, out, seen);
            if (node.tagName === 'IFRAME') {
            try {
            if (node.contentWindow?.location?.origin === ALLOWED_ORIGIN && node.contentDocument) {
            collectRoots(node.contentDocument, out, seen);
            }
            } catch (_) {}
            }
            }
            return out;
            };
            const roots = collectRoots(document);
            const queryAll = (sel, scope = roots) => scope.flatMap((r) => Array.from(r.querySelectorAll(sel)));
            const allInputs = queryAll('input');
            const inputs = allInputs.filter(isVisible);
            const labelsOf = (el) => {
            const ids = (el.getAttribute('aria-labelledby') || '').split(/\\s+/).filter(Boolean);
            const root = el.getRootNode();
            return [
            el.name, el.id, el.placeholder, el.getAttribute('aria-label'),
            ...Array.from(el.labels || [], (l) => l.textContent),
            ...ids.map((id) => root.getElementById?.(id)?.textContent)
            ].filter(Boolean).map((s) => s.trim());
            };
            const enclosingForm = (el) => {
            if (el.form) return el.form;
            for (let cur = composedParent(el); cur; cur = composedParent(cur)) {
            if (cur.tagName === 'FORM' || cur.getAttribute?.('role') === 'form') return cur;
            }
            return null;
            };
            const findCodeTarget = (visibleInputs, codeLen) => {
            const tokens = (el, name) => (el.getAttribute(name) || '').split(/\\s+/).filter(Boolean);
            const declares = (el, token) => tokens(el, 'autocomplete').some((said) => token.test(said));
            const isCalled = (el, words) => labelsOf(el).some((said) => words.test(said));
            const CODE_TOKEN = /^one-time-code$/i;
            const OTHER_TOKEN = /^(username|email|(current|new)-password|postal-code|tel(-.+)?|cc-.+)$/i;
            const CALLED_CODE = /(^|[^a-z])(otp|mfa)|(otp|mfa)([^a-z]|$)|2fa|totp|one.?time|two.?factor|authenticator|passcode|security.?code|token|(verification|verify|auth|authentication).?code|^\\W*verification\\W*$/i;
            const CALLED_SHORT = /Otp|Mfa/;
            const CALLED_SOME_CODE = /(^|[^a-z])code([^a-z]|$)/i;
            const CALLED_OTHER = /coupon|promo|voucher|discount|referral|invit|gift|postal|post.?code|zip|pin.?code|(area|country|sort|dial(ing)?|product|item).?code|captcha|phone.?(num|no([^a-z]|$))|^\\W*(phone|mobile|tel)/i;
            const CALLED_CARD = /card.?(num|no([^a-z]|$)|security|verification|code|holder)|cc.?num|credit.?card|cvc|cvv|cvn/i;
            const hasCard = visibleInputs.some((el) => declares(el, /^cc-/i) || isCalled(el, CALLED_CARD));
            const candidates = visibleInputs.filter((el) => declares(el, CODE_TOKEN)
            ? ['text', 'tel', 'number', 'password'].includes(el.type)
            : ['text', 'tel', 'number'].includes(el.type)
            && !(hasCard || declares(el, OTHER_TOKEN) || isCalled(el, CALLED_OTHER)));
            const boxes = candidates.filter((el) => el.maxLength === 1);
            if (codeLen ? boxes.length === codeLen : boxes.length >= 4) return { boxes };
            const fits = candidates.filter((el) => el.maxLength < 0 || el.maxLength >= (codeLen || 4));
            const target = fits.find((el) => declares(el, CODE_TOKEN)) || fits.find((el) =>
            isCalled(el, CALLED_CODE) || isCalled(el, CALLED_SHORT)
            || ((el.type !== 'text' || el.inputMode === 'numeric') && el.maxLength <= 10 && isCalled(el, CALLED_SOME_CODE)));
            return target ? { target } : null;
            };
            const isUsernameField = (el, passwordInput) => {
            if (el === passwordInput) return false;
            const type = (el.type || 'text').toLowerCase();
            if (!['text', 'email', 'tel', 'search', ''].includes(type)) return false;
            const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
            if (ac.includes('one-time-code')) return false;
            const hint = labelsOf(el).join(' ').toLowerCase();
            if (/captcha|otp|2fa|verification code/.test(hint)) return false;
            return ac.includes('username') || ac.includes('email') || type === 'email'
            || /(user|email|login|account|identifier|handle|apple.?id)/i.test(hint);
            };
            const isPasswordField = (el) => {
            const type = (el.type || '').toLowerCase();
            const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
            return type === 'password' || ac.includes('current-password');
            };
            const PASSWORD_CHOICE_RE = /^(continue|sign\\s+in|log\\s+in|use|enter)\\s+(?:(?:with|using)\\s+)?(?:your\\s+)?password(?:\\s+instead)?$|^password\\s+instead$/i;
            const controlLabel = (el) => (el.getAttribute('aria-label') || el.innerText || el.textContent || el.value || '').replace(/\\s+/g, ' ').trim();
            const findPasswordChoice = () => queryAll('button, a, [role="button"]')
            .find((el) => isVisible(el) && !el.disabled && el.getAttribute('aria-disabled') !== 'true'
            && PASSWORD_CHOICE_RE.test(controlLabel(el))) || null;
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
            const passwordInput = inputs.find(isPasswordField) || null;
            const pwForm = passwordInput ? enclosingForm(passwordInput) : null;
            const formScope = pwForm ? inputs.filter((el) => enclosingForm(el) === pwForm) : inputs;
            const codeMatch = findCodeTarget(formScope, 0);
            const codeEls = new Set(codeMatch ? (codeMatch.boxes || [codeMatch.target]) : []);
            const usernameInput = formScope.find((el) => !codeEls.has(el) && isUsernameField(el, passwordInput))
            || formScope.find((el) => el !== passwordInput && !codeEls.has(el) && ['text', 'email'].includes((el.type || 'text').toLowerCase()))
            || null;
            const filled = [];
            if (USERNAME && USERNAME.length > 0 && usernameInput) {
            if (usernameInput.value !== USERNAME) {
            setNativeValue(usernameInput, USERNAME);
            filled.push('username');
            } else if (!passwordInput) {
            filled.push('username');
            }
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

    /// Reads the non-secret sign-in state of the document (including shadow roots and same-origin iframes).
    /// Never marks the document vault-filled and never returns any input value.
    public static func vaultSignInStateScript(expectedOrigin: String) -> String {
        return """
            (() => {
            \(vaultPreamble(expectedOrigin: expectedOrigin))
            const hasPassword = inputs.some(isPasswordField);
            const hasHiddenPassword = !hasPassword && allInputs.some((el) => (el.type || '').toLowerCase() === 'password');
            const codeMatch = findCodeTarget(inputs, 0);
            const hasCode = Boolean(codeMatch);
            const codeEls = new Set(codeMatch ? (codeMatch.boxes || [codeMatch.target]) : []);
            const hasUsername = inputs.some((el) => !codeEls.has(el) && isUsernameField(el, null));
            const hasContinueWithPassword = Boolean(findPasswordChoice());
            const isShown = (el) => {
            if (!el) return false;
            const s = getComputedStyle(el);
            if (s.display === 'none' || s.visibility === 'hidden' || parseFloat(s.opacity) === 0) return false;
            const r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
            };
            const secrets = allInputs.map((el) => typeof el.value === 'string' ? el.value : '').filter((v) => v.length >= 3);
            const scrub = (s) => {
            let out = String(s || '').replace(/\\s+/g, ' ').trim();
            for (const secret of secrets) out = out.split(secret).join('[REDACTED]');
            return out.slice(0, 160);
            };
            const bodyText = roots.map((r) => (r.body || r).innerText || '').join(' ');
            const hasCaptcha = queryAll('iframe').some((f) => isShown(f) && /recaptcha|hcaptcha|turnstile|captcha/i.test((f.src || '') + ' ' + (f.title || '')))
            || queryAll('[class*="captcha" i], [id*="captcha" i], .cf-turnstile, .g-recaptcha, .h-captcha').some(isShown)
            || /verify you are human|i['’]m not a robot/i.test(bodyText);
            const hasPasskeyPrompt = /use your passkey|sign in with a passkey|continue with passkey|touch id|face id|security key/i.test(bodyText)
            && queryAll('button, a, [role="button"]').some((el) => isShown(el) && /passkey|security key|touch id|face id/i.test(controlLabel(el)));
            const asksForDeviceCode = hasCode || /code sent to|sent a verification code|text message|\\bsms\\b|trusted device|check your phone|enter the code we sent|two-factor/i.test(bodyText);
            const REJECT_RE = /wrong|incorrect|invalid|didn['’]t match|does not match|couldn['’]t sign in|bad password|try again|locked|suspended|too many attempts|failed|rejected|not found|no account/i;
            let error = '';
            const errorNodes = queryAll('[role="alert"], [aria-live="assertive"], .error, .err, .alert-danger, .form-error, [data-error], [data-testid*="error" i], .si-error');
            for (const node of errorNodes) {
            if (!isShown(node)) continue;
            const text = scrub(node.innerText || node.textContent || '');
            if (text.length >= 3 && REJECT_RE.test(text)) { error = text; break; }
            }
            if (!error) {
            for (const node of queryAll('p, div, span, li')) {
            if (!isShown(node) || node.children.length > 2) continue;
            const text = scrub(node.innerText || node.textContent || '');
            if (text.length >= 4 && text.length <= 160 && REJECT_RE.test(text) && !/forgot|reset|create/i.test(text)) {
            error = text; break;
            }
            }
            }
            const isRejected = Boolean(error) && /wrong|incorrect|invalid|didn['’]t match|does not match|couldn['’]t sign in|bad password|try again|locked|suspended|too many attempts|failed|rejected/i.test(error);
            return {
            hasUsername, hasPassword, hasHiddenPassword, hasCode, hasContinueWithPassword,
            hasCaptcha, hasPasskeyPrompt, asksForDeviceCode, error, isRejected
            };
            })()
            """
    }

    /// Clicks a "Continue with Password" style chooser when a passkey prompt stands before the password field.
    public static func vaultClickPasswordChoiceScript(expectedOrigin: String) -> String {
        return """
            (() => {
            \(vaultPreamble(expectedOrigin: expectedOrigin))
            const choice = findPasswordChoice();
            if (!choice) return { clicked: false };
            choice.click();
            return { clicked: true };
            })()
            """
    }

    /// Submits the login or code form containing the focused/filled input across shadow roots and same-origin iframes.
    public static func vaultSubmitFormScript(expectedOrigin: String) -> String {
        return """
            (() => {
            \(vaultPreamble(expectedOrigin: expectedOrigin))
            let active = document.activeElement;
            while (active) {
            if (active.shadowRoot?.activeElement) { active = active.shadowRoot.activeElement; continue; }
            if (active.tagName === 'IFRAME') {
            try {
            if (active.contentWindow?.location?.origin === ALLOWED_ORIGIN && active.contentDocument?.activeElement) {
            active = active.contentDocument.activeElement; continue;
            }
            } catch (_) {}
            }
            break;
            }
            const field = (active instanceof HTMLInputElement && isVisible(active) ? active : null)
            || inputs.find(isPasswordField)
            || inputs.find((el) => /username|email|one-time-code/i.test(el.getAttribute('autocomplete') || ''))
            || inputs.find((el) => isUsernameField(el, null));
            if (!field) return { submitted: false };
            const form = enclosingForm(field);
            const scopeRoots = form ? collectRoots(form) : [field.getRootNode(), ...roots];
            const SKIP_RE = /passkey|security key|cancel|back|forgot|create|sign up|register|resend|help|show|google|apple|microsoft|github|sso/i;
            const SUBMIT_RE = /^(sign in|log in|login|continue|next|verify|submit|confirm|go|anmelden|weiter|se connecter|continuer|iniciar sesión|continuar|accedi|次へ|続行|登录|登入|继续|로그인|계속)$/i;
            const controls = queryAll('button, input[type="submit"], input[type="image"], [role="button"]', scopeRoots)
            .filter((el) => isVisible(el) && !el.disabled && el.getAttribute('aria-disabled') !== 'true')
            .filter((el) => {
            const label = controlLabel(el);
            return !SKIP_RE.test(label) || /^continue with password$/i.test(label);
            });
            const submit = controls.find((el) => el.type === 'submit')
            || controls.find((el) => SUBMIT_RE.test(controlLabel(el)))
            || controls.find((el) => {
            const meta = (el.id || '') + ' ' + (el.className?.toString?.() || '') + ' ' + (el.getAttribute('aria-label') || '');
            const text = (el.innerText || el.textContent || '').trim();
            return (/sign.?in|submit|arrow|next|continue/i.test(meta) || /^[→›>]$/.test(text) || (!text && el.querySelector('svg, i')));
            });
            if (submit) { submit.click(); return { submitted: true, method: 'click' }; }
            if (form && typeof form.requestSubmit === 'function') { form.requestSubmit(); return { submitted: true, method: 'requestSubmit' }; }
            for (const type of ['keydown', 'keypress', 'keyup']) {
            field.dispatchEvent(new KeyboardEvent(type, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, composed: true, cancelable: true }));
            }
            return { submitted: true, method: 'enter' };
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
            const match = findCodeTarget(inputs, CODE.length);
            if (!match) return { ok: false, filled: [] };
            if (match.boxes) {
            match.boxes.forEach((el, place) => setSecret(el, CODE[place]));
            } else {
            setSecret(match.target, CODE);
            }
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
    /// without exposing `globalThis.__ohm*` globals. A frame inside the page only signs in on request:
    /// making passkeys and field suggestions stay with the page itself. The wrappers are Proxy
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
            const isFramed = globalThis.top !== globalThis.self;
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
            if (!isFramed) override('isConditionalMediationAvailable', () => true);
            override('isUserVerifyingPlatformAuthenticatorAvailable', () => true);
            override('getClientCapabilities', async (support, native) => ({
            ...await native(),
            ...(support.system ? {} : {
            conditionalCreate: false, hybridTransport: false, relatedOrigins: false,
            'extension:prf': false, 'extension:largeBlob': false
            }),
            conditionalGet: !isFramed, passkeyPlatformAuthenticator: true, userVerifyingPlatformAuthenticator: true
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
            if (payload.mediation === 'conditional') {
            return isFramed ? origGet.call(this, options) : waitForChoice(this, options, payload);
            }
            const res = await askNative(payload, { signal: options.signal });
            if (!res || res.fallback) return origGet.call(this, options);
            if (res.refused) throw refusal(res.refused);
            return buildAssertionCredential(res);
            });
            if (!isFramed) defineMethod(createOwner, 'create', createDesc, async function create(options) {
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
    /// solely inside the isolated world. A request from a frame carries how the frame stands in its
    /// page, read here where no page script can change it.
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
            const isFramed = globalThis.top !== globalThis.self;
            \(postToNative)
            // WebKit keeps its Permissions Policy from scripts, but WebAuthn checks it before the site a request
            // names. Asked for a site no frame can be, the system's own `get` fails with NotAllowedError in a frame
            // that may not use passkeys and with SecurityError in one that may, and shows nothing either way.
            const standing = async () => ({
            isCrossOrigin: [...location.ancestorOrigins].some((origin) => origin !== location.origin),
            isDelegated: await navigator.credentials.get({
            publicKey: { challenge: new Uint8Array(16), rpId: ' ' }
            }).then(() => false, (error) => error?.name === 'SecurityError')
            });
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
            const send = (frame) => {
            if (!sendToBridge({ ...payload, frame })) {
            globalThis.__ohmResolveWebAuthnRelay(payload.requestId, { fallback: true });
            }
            };
            if (isFramed && payload.kind === 'get') standing().then(send);
            else send(null);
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
