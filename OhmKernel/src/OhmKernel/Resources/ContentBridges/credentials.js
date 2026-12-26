(() => {
  "use strict";
  if (globalThis.__ohmCredentialBridge) return;
  // An about:srcdoc or about:blank frame has the origin of the page that made it.
  if (!/^https?:\/\//.test(self.origin)) return;

  const handler = webkit.messageHandlers.ohmCredentials;
  const maximumFields = 40;
  const maximumReadings = 32;
  const maximumText = 256;
  const maximumRules = 1024;
  let rootsByID;
  let idsByRoot;
  // The roots a watch of the document can't see into: shadow roots and
  // the forms inside them.
  let outerRoots;
  // Each recent reading's inputs, by the index the core names them
  // with, so a fill lands in the fields of the reading the core chose
  // them from, however the form changed since.
  let readings;
  const makeDocumentToken = () => {
    const bytes = new Uint8Array(16);
    if (globalThis.crypto?.getRandomValues) {
      globalThis.crypto.getRandomValues(bytes);
      return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
    }
    return Array.from({ length: 16 }, () => Math.floor(Math.random() * 256).toString(16).padStart(2, "0")).join("");
  };
  const makeInitialReadingID = () => {
    const value = new Uint32Array(1);
    if (globalThis.crypto?.getRandomValues) {
      globalThis.crypto.getRandomValues(value);
    } else {
      value[0] = Math.floor(Math.random() * 0x40000000);
    }
    // Keep reading IDs strictly positive Int32 values for both Swift and core decoders.
    return 1 + (value[0] & 0x3fffffff);
  };
  let documentToken = null;
  const getDocumentToken = () => (documentToken ??= makeDocumentToken());
  let nextReadingID = null;
  const takeReadingID = () => {
    if (nextReadingID === null) nextReadingID = makeInitialReadingID();
    const readingID = nextReadingID;
    nextReadingID = nextReadingID < 0x7fffffff ? nextReadingID + 1 : 1;
    return readingID;
  };
  // The value the person last typed, pasted or dictated into each
  // input, or took from a password Ohm made for them. A value the
  // page put there afterwards is not theirs.
  let enteredValues;
  // Inputs that were password fields, still read as ones after a
  // "Show password" button turns them into text fields.
  let seenPasswords;
  let seenPasswordReferences;
  let nextID = 1;
  let pendingSubmission = false;
  let fillingFocus = false;
  // The form whose focused field Ohm's popup is open for. Its arrow,
  // Return and Escape keys go to the popup instead of the page.
  let heldForm = null;
  // The form whose focus Ohm may answer with a popup, until the
  // person types in it. Only its popup may hold the keys.
  let offeredForm = null;
  // The agents' inputs Ohm is delivering to the page now, by the name
  // Ohm gave each. Until every one is through, nothing that happens in
  // the document is the person's own: no field offers Ohm's popup, and
  // no key reaches it.
  let agentInputs;
  let trackedField = null;
  let trackedFieldRect = null;
  let watchedFill = null;
  let lastSubmissionFingerprint = "";
  let lastSubmissionTime = 0;
  let watchDocument = () => {};

  const post = (body) => {
    try { handler.postMessage({ version: 2, ...body }); } catch (_) {}
  };

  const visibleWithRect = (element, rect) => {
    if (!isControl(element) || element.disabled) return false;
    const style = getComputedStyle(element);
    if (style.display === "none" || style.visibility === "hidden" || Number(style.opacity) === 0) return false;
    if (rect === undefined) rect = element.getBoundingClientRect();
    return !!rect && rect.width > 0 && rect.height > 0;
  };

  const isVisible = (element) => visibleWithRect(element);

  // Where the field sits in this frame's own viewport, in CSS pixels.
  // The host turns that into its own points; it is the only side that
  // knows the page's zoom, and the only side that knows whether this
  // frame is the one the prompt may be anchored inside.
  const rectOf = (element) => {
    const rect = element.getBoundingClientRect();
    if (!(rect.width > 0) || !(rect.height > 0)) return null;
    const values = [rect.left, rect.top, rect.width, rect.height];
    if (!values.every(Number.isFinite)) return null;
    return { x: rect.left, y: rect.top, width: rect.width, height: rect.height };
  };

  // The field's rect in the top page's viewport, adding the place of
  // each frame on the way up, as far as this frame can reach; the rect
  // in its own viewport, unmoved, from a frame it can't reach.
  // The pages around the frame that it follows, until it goes: one of them
  // would keep the whole frame in memory through a listener left behind.
  let followed = null;
  const placementOf = (rect) => {
    if (!rect) return null;
    let x = rect.x;
    let y = rect.y;
    let view = window;
    try {
      while (view !== view.top) {
        const frame = view.frameElement;
        if (!frame) return { rect, inTopViewport: false };
        const box = frame.getBoundingClientRect();
        x += box.left + frame.clientLeft;
        y += box.top + frame.clientTop;
        view = view.parent;
        // A page around the frame scrolling moves the field too.
        followed ??= { views: new WeakSet(), listeners: new AbortController() };
        if (!followed.views.has(view)) {
          followed.views.add(view);
          view.addEventListener("scroll", () => reportFieldGeometry(), { capture: true, passive: true, signal: followed.listeners.signal });
        }
      }
    } catch (_) {
      return { rect, inTopViewport: false };
    }
    return { rect: { x, y, width: rect.width, height: rect.height }, inTopViewport: true };
  };

  const rectsDiffer = (left, right) => !left || !right
    || Math.abs(left.x - right.x) >= 0.5
    || Math.abs(left.y - right.y) >= 0.5
    || Math.abs(left.width - right.width) >= 0.5
    || Math.abs(left.height - right.height) >= 0.5;

  // WebKit already delivers scroll events at most once per rendering
  // update, so the change gate below is the whole of the throttling:
  // a page that scrolls without moving the field posts nothing.
  // `frameMoved` is true when a page out of this frame's reach moved
  // it: the field stays put in the frame's own viewport, and the
  // engine adds the frame's new place to the rect.
  const reportFieldGeometry = (frameMoved) => {
    if (!trackedField) return;
    const input = trackedField.input.deref();
    const rect = input?.isConnected ? rectOf(input) : null;
    if (!rect || !visibleWithRect(input, rect)) {
      trackedField = null;
      trackedFieldRect = null;
      return;
    }
    const placement = placementOf(rect);
    const movedOutOfReach = frameMoved === true && !placement.inTopViewport;
    if (!movedOutOfReach && !rectsDiffer(placement.rect, trackedFieldRect)) return;
    trackedFieldRect = placement.rect;
    post({
      event: "fieldGeometry",
      trusted: false,
      formID: trackedField.formID,
      fieldRect: placement.rect,
      topViewport: placement.inTopViewport
    });
  };

  const rootFor = (element) => {
    if (element.form) return element.form;
    const semanticRoot = element.closest("form, [role='form']");
    if (semanticRoot) return semanticRoot;
    const treeRoot = element.getRootNode();
    return treeRoot instanceof ShadowRoot ? treeRoot : document.body;
  };

  const pathOf = (event) => typeof event.composedPath === "function" ? event.composedPath() : [];

  const elementFromEvent = (event) => {
    const target = event.target;
    if (target instanceof Element && !target.shadowRoot) return target;
    return pathOf(event).find((node) => node instanceof Element) || target;
  };

  const isControl = (node) =>
    node instanceof HTMLInputElement || node instanceof HTMLSelectElement || node instanceof HTMLTextAreaElement;

  const inputFromEvent = (event) => {
    const target = event.target;
    if (isControl(target)) return target;
    return target?.shadowRoot ? pathOf(event).find(isControl) || null : null;
  };

  const idFor = (root) => {
    let id = idsByRoot?.get(root);
    if (!id) {
      id = `form-${getDocumentToken()}-${nextID++}`;
      (idsByRoot ??= new WeakMap()).set(root, id);
      if (root.getRootNode() !== document) {
        (outerRoots ??= new Set()).add(new WeakRef(root));
        watchDocument(root);
      }
    }
    (rootsByID ??= new Map()).set(id, new WeakRef(root));
    return id;
  };

  const notePassword = (input) => {
    if (seenPasswords?.has(input)) return;
    (seenPasswords ??= new WeakSet()).add(input);
    (seenPasswordReferences ??= new Set()).add(new WeakRef(input));
  };

  const isPassword = (input) => input.type === "password" || seenPasswords?.has(input) === true;

  const autocompleteOf = (input) => (input.getAttribute("autocomplete") || "").trim().toLowerCase();

  // A control Ohm can read and fill: a text, email, phone, number,
  // month or password field, a select or a text area for addresses
  // and cards, or a hidden field the page declares to hold the
  // username, as a change-password form does.
  const fillableTypes = ["text", "email", "tel", "number", "month"];
  const isReadable = (input) => {
    if (input instanceof HTMLSelectElement) return !input.disabled;
    if (input instanceof HTMLTextAreaElement) return !input.disabled && !input.readOnly;
    if (!(input instanceof HTMLInputElement) || input.disabled) return false;
    if (input.type === "hidden") return /(^|\s)(username|email)(\s|$)/.test(autocompleteOf(input));
    if (input.readOnly) return false;
    return fillableTypes.includes(input.type) || isPassword(input);
  };

  const typeOf = (input) =>
    input instanceof HTMLSelectElement ? "select" : input instanceof HTMLTextAreaElement ? "textarea" : input.type;

  const maximumOptions = 400;
  const optionsOf = (input) => input instanceof HTMLSelectElement
    ? Array.from(input.options).slice(0, maximumOptions)
      .map((option) => ({ value: (option.value || "").slice(0, maximumText), text: textOf(option.text) }))
    : undefined;

  const isEntered = (input) => enteredValues?.get(input) === input.value;

  const textOf = (value, limit = maximumText) => (value || "").replace(/\s+/g, " ").trim().slice(0, limit);

  // The text of the elements `element` names with aria-labelledby.
  const labelledByOf = (element) => {
    const root = element.getRootNode();
    return (element.getAttribute("aria-labelledby") || "").split(/\s+/).filter(Boolean)
      .map((id) => root.getElementById?.(id)?.textContent || "").join(" ");
  };

  const labelOf = (input) => {
    const labels = input.labels ? Array.from(input.labels, (label) => label.textContent).join(" ") : "";
    return textOf(`${labels} ${input.getAttribute("aria-label") || ""} ${labelledByOf(input)}`);
  };

  // A control's name: the one it declares before its text, so a
  // button showing an arrow but labelled Sign in reads as Sign in.
  const controlLabelOf = (control) => !control ? "" : textOf(
    textOf(control.getAttribute("aria-label")) || textOf(labelledByOf(control)) || control.innerText
      || control.value || control.title || ""
  );

  const describe = (input, index, rect) => {
    const password = isPassword(input);
    if (password) notePassword(input);
    const field = {
      index,
      type: password ? "password" : typeOf(input),
      autocomplete: textOf(autocompleteOf(input)),
      name: textOf(input.name),
      id: textOf(input.id),
      label: labelOf(input),
      placeholder: textOf(input.placeholder),
      visible: visibleWithRect(input, rect),
      hasValue: password ? input.value.length > 0 : input.value.trim().length > 0,
      entered: isEntered(input),
      inputMode: textOf(input.getAttribute("inputmode"))
    };
    const options = optionsOf(input);
    if (options) field.options = options;
    if (input.minLength >= 0) field.minLength = input.minLength;
    if (input.maxLength >= 0) field.maxLength = input.maxLength;
    // Rules too long to read are left out whole, never cut short.
    const rules = password ? (input.getAttribute("passwordrules") || "").trim() : "";
    if (rules && rules.length <= maximumRules) field.passwordRules = rules;
    return field;
  };

  // The form's readable inputs, in the order the page shows them. A
  // scope that isn't a form leaves out the inputs of the forms inside it.
  // A form reads the controls it owns, its form attribute's too; any
  // other scope reads the inputs inside it.
  const read = (root, focused, rect) => {
    const controls = root instanceof HTMLFormElement ? root.elements : root.querySelectorAll("input, select, textarea");
    const inputs = [];
    for (const input of controls) {
      if (!isReadable(input) || rootFor(input) !== root) continue;
      inputs.push(input);
      if (inputs.length === maximumFields) break;
    }
    const formID = idFor(root);
    const readingID = takeReadingID();
    const fields = inputs.map((input, index) => describe(input, index, input === focused ? rect : undefined));
    (readings ??= new Map()).set(readingID, { formID, inputs: inputs.map((input) => new WeakRef(input)), fields });
    if (readings.size > maximumReadings) readings.delete(readings.keys().next().value);
    return { formID, readingID, inputs, fields };
  };

  // The values a reading holds, by index. `withPasswords` false leaves
  // every password out, as a focus must.
  const valuesOf = (reading, withPasswords) => {
    const values = {};
    reading.inputs.forEach((input, index) => {
      if (!withPasswords && isPassword(input)) return;
      const value = isPassword(input) ? input.value : input.value.trim();
      if (value) values[index] = value;
    });
    return values;
  };

  const digestOf = (text) => {
    let a = 0x811c9dc5;
    let b = 0x9e3779b9;
    for (let i = 0; i < text.length; i++) {
      const code = text.charCodeAt(i);
      a = Math.imul(a ^ code, 0x01000193);
      b = Math.imul(b ^ (code + i), 0x85ebca6b);
    }
    return `${text.length}:${(a >>> 0).toString(16)}:${(b >>> 0).toString(16)}`;
  };

  // A form being sent. The core decides whether it was, and what to
  // keep; this reports how it went and what the person entered.
  const capture = (root, trigger, control) => {
    const reading = read(root);
    const values = valuesOf(reading, true);
    const keys = Object.keys(values);
    if (!keys.length) return;
    const hasPassword = reading.inputs.some(isPassword);
    const now = Date.now();
    const fingerprint = [reading.formID, trigger, controlLabelOf(control),
      ...keys.map((key) => `${key}:${digestOf(values[key])}`)].join("\u0000");
    if (fingerprint === lastSubmissionFingerprint && now - lastSubmissionTime < 750) return;
    lastSubmissionFingerprint = fingerprint;
    lastSubmissionTime = now;
    if (hasPassword) {
      pendingSubmission = true;
      try { window.top.__ohmPendingSubframeLogin = true; } catch (_) {}
      watchDocument();
    }
    post({
      event: hasPassword ? "submit" : "username",
      trusted: true,
      formID: reading.formID,
      readingID: reading.readingID,
      fields: reading.fields,
      values,
      submission: { trigger, inForm: root instanceof HTMLFormElement, label: controlLabelOf(control) }
    });
  };

  const hasVisiblePasswordField = () => {
    const firstPassword = document.querySelector("input[type='password']");
    if (firstPassword && (isVisible(firstPassword)
        || Array.from(document.querySelectorAll("input[type='password']")).some(isVisible))) {
      return true;
    }
    for (const reference of seenPasswordReferences ?? []) {
      const input = reference.deref();
      if (!input || !input.isConnected) {
        seenPasswordReferences?.delete(reference);
        continue;
      }
      if (isVisible(input)) return true;
    }
    for (const [id, reference] of rootsByID ?? []) {
      const root = reference.deref();
      if (!root || !root.isConnected) {
        rootsByID?.delete(id);
        continue;
      }
      if (root instanceof ShadowRoot
          && Array.from(root.querySelectorAll("input[type='password']")).some(isVisible)) {
        return true;
      }
    }
    return false;
  };

  // Signing in with an account the person has elsewhere. Nothing here decides
  // what is remembered: it says what a page shows and what was pressed on it.
  // Most documents and frames never sign anyone in, so its names and patterns
  // are made for the first press or question that needs them.
  const pressable = "a[href], button, input[type='submit'], input[type='button'], input[type='image'], [role='button'], [role='link']";
  const makeSignIn = () => {
    const everyRoot = () => {
      const roots = [document];
      const walker = document.createTreeWalker(document, NodeFilter.SHOW_ELEMENT);
      for (let count = 0; count < 20000 && walker.nextNode(); count++) {
        if (walker.currentNode.shadowRoot) roots.push(walker.currentNode.shadowRoot);
      }
      return roots;
    };
    const queryRoots = (roots, selector) => roots.flatMap((root) => Array.from(root.querySelectorAll(selector)));
    const everywhere = (selector) => queryRoots(everyRoot(), selector);

    const isShown = (element) => {
      const rect = element.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0
        && element.checkVisibility({ opacityProperty: true, visibilityProperty: true });
    };

    const wayInAddress = /(^|[\/_.?&=-])(log[-_]?in|sign[-_]?in|signon|sso|saml2?|oauth2?|authorize)([\/_.?&=-]|$)/i;
    const wayOutAddress = /(^|[\/_.?&=-])(log|sign)[-_]?(out|off)([\/_.?&=-]|$)/i;
    const wayInNames = new Set([
      "sign in", "signin", "sign on", "log in", "login", "log on", "log in or sign up", "sign in or sign up",
      "log in / sign up", "sign in / sign up", "sign in / register", "anmelden", "einloggen", "login / registrieren",
      "se connecter", "connexion", "s'identifier", "iniciar sesión", "inicia sesión", "acceder", "ingresar", "entrar",
      "iniciar sessão", "fazer login", "accedi", "inloggen", "logga in", "logg inn", "log ind", "kirjaudu sisään",
      "kirjaudu", "zaloguj się", "zaloguj", "přihlásit se", "přihlásit", "bejelentkezés", "autentificare", "conectare",
      "вход", "войти", "увійти", "σύνδεση", "giriş yap", "oturum aç", "ログイン", "サインイン", "登录", "登入",
      "로그인", "đăng nhập", "masuk", "log masuk", "เข้าสู่ระบบ", "تسجيل الدخول", "התחברות", "लॉग इन करें"
    ]);

    // "Continue with Google" and the like: an account elsewhere, and going in.
    const elsewhere = /(^|[^a-z0-9])(google|apple|microsoft|facebook|github|gitlab|twitter|x|linkedin|amazon|slack|discord|okta|yahoo|paypal|sso|id)([^a-z0-9]|$)/i;
    const goingIn = /(^|[^a-z])(continue|sign ?in|sign ?on|log ?in|continuer|se connecter|connexion|s'identifier|continuar|iniciar|inicia|entrar|acceder|fazer login|continua|accedi)([^a-z]|$)|anmelden|einloggen|fortfahren|inloggen|doorgaan|logga in|fortsätt|logg inn|fortsett|log ind|fortsæt|kirjaudu|jatka|zaloguj|kontynuuj|přihlásit|pokračovat|войти|продолжить|увійти|продовжити|σύνδεση|συνέχεια|giriş|oturum|devam|ログイン|サインイン|続行|続ける|登录|登入|继续|繼續|로그인|계속|đăng nhập|tiếp tục|masuk|lanjutkan|เข้าสู่ระบบ|ดำเนินการต่อ|تسجيل الدخول|متابعة|התחברות|המשך|जारी रखें|साइन इन/i;

    const addressOf = (element) => element.getAttribute("href") || element.getAttribute("formaction")
      || (element.matches("button, input") && element.form?.getAttribute("action")) || "";
    const nameOf = (element) => controlLabelOf(element).toLowerCase();

    const isSignInField = (input) => {
      if (!(input instanceof HTMLInputElement)) return false;
      const matchesKind = isPassword(input)
        ? !/\bnew-password\b/.test(autocompleteOf(input))
        : /\b(username|current-password|webauthn)\b/.test(autocompleteOf(input));
      return matchesKind && isVisible(input);
    };

    // A control that leads to signing in: one named so, or a link to an
    // address that says so. A long text that links there, such as a news
    // story's, is none.
    const leadsToSignIn = (element) => {
      const name = nameOf(element);
      return wayInNames.has(name) || (name.length <= 40 && element.hasAttribute("href")
        && wayInAddress.test(element.getAttribute("href").split(/[?#]/)[0]));
    };

    const rawControlLabelOf = (control) => !control ? "" : textOf(
      textOf(control.getAttribute("aria-label")) || textOf(labelledByOf(control)) || control.textContent
        || control.value || control.title || ""
    );

    const mayBeWayIn = (element) => {
      const href = element.getAttribute("href");
      if (href && wayInAddress.test(href.split(/[?#]/)[0])) return true;
      const rough = rawControlLabelOf(element).toLowerCase();
      if (!rough) return false;
      if (wayInNames.has(rough)) return true;
      if (elsewhere.test(rough) && goingIn.test(rough)) return true;
      // If hidden children could pad textContent, fall back to the exact check.
      return element.childElementCount > 0 && Array.from(wayInNames).some((name) => rough.includes(name));
    };

    // Either that, or a button that goes in with an account elsewhere.
    const isWayIn = (element) => {
      const name = nameOf(element);
      return leadsToSignIn(element) || (name.length <= 60 && elsewhere.test(name) && goingIn.test(name));
    };

    const emailIn = (text) => /[^\s<>()"',:;]+@[^\s<>()"',:;]+\.[^\s<>()"',:;.]+/.exec(text || "")?.[0] || null;

    // The addresses `element` names, each from a text of its own: a name set
    // right before one would otherwise run into it.
    const emailsIn = (element) => {
      const texts = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
      const emails = [];
      while (texts.nextNode()) emails.push(emailIn(texts.currentNode.data));
      return emails.filter(Boolean);
    };

    // The account the page names: the one just pressed, the one typed, or the
    // only one shown on a page as small as a sign-in's.
    const accountShown = (pressed) => {
      const row = pressed?.closest(`${pressable}, li, [role='option'], [role='listitem'], [data-identifier]`);
      const pressedEmail = row && row.textContent.length <= 400 && emailsIn(row)[0];
      if (pressedEmail) return pressedEmail;
      const typed = Array.from(document.querySelectorAll("input")).find((input) => !isPassword(input) && isVisible(input)
        && input.value.trim() && (input.type === "email" || /\b(username|email)\b/.test(autocompleteOf(input))));
      if (typed) return textOf(typed.value);
      const login = document.querySelector("meta[name='user-login']")?.content;
      if (login) return textOf(login);
      if (document.getElementsByTagName("*").length > 3000) return null;
      if (!(document.body?.textContent || "").includes("@")) return null;
      const emails = new Set((document.body?.innerText || "").split("\n").map(emailIn).filter(Boolean));
      return emails.size === 1 ? [...emails][0] : null;
    };

    const signInSight = (pressed, roots = everyRoot()) => {
      const controls = queryRoots(roots, `${pressable}, form[action]`);
      const offersWayOut = controls.some((element) => wayOutAddress.test(element.getAttribute("href") || element.getAttribute("action") || ""));
      const asks = !offersWayOut && (queryRoots(roots, "input").some(isSignInField)
        || controls.some((element) => element.localName !== "form" && mayBeWayIn(element) && isWayIn(element) && isShown(element)));
      return { asks, offersWayOut, account: accountShown(pressed) };
    };

    // Presses `element`, or answers where it is for an engine that presses
    // there itself, as a window may only open from a press of its own.
    const press = (element, clicks) => {
      if (!element) return null;
      element.scrollIntoView({ block: "nearest", behavior: "instant" });
      const { left, top, width, height } = element.getBoundingClientRect();
      if (clicks) element.click();
      return { x: left + width / 2, y: top + height / 2 };
    };

    const reportPress = (control) => {
      const signIn = signInSight(control);
      const label = signIn.asks || window !== window.top ? controlLabelOf(control) || undefined : undefined;
      post({ event: "press", trusted: true, signIn, control: label });
    };

    // The page's button for signing in with a provider: the very one pressed
    // before, one that leads to the provider, or one that names it anywhere a
    // page names a button, which needs no translation.
    const providerButton = (provider) => {
      const controls = everywhere(pressable).filter(isShown);
      const named = new RegExp(`(^|[^a-z0-9])(${provider.names.map((name) => name.replace(/[^a-z0-9]/gi, "\\$&")).join("|")})([^a-z0-9]|$)`, "i");
      const marks = (element) => [element, ...element.querySelectorAll("img, svg, use, i, span")].flatMap((part) =>
        ["id", "class", "name", "value", "alt", "title", "aria-label", "data-provider", "href"].map((name) => part.getAttribute(name) || "")).join(" ");
      return [
        (element) => provider.control && controlLabelOf(element) === provider.control,
        (element) => provider.addresses.some((address) => addressOf(element).includes(address)),
        (element) => nameOf(element).length <= 60 && named.test(nameOf(element)),
        (element) => nameOf(element).length <= 60 && named.test(`${marks(element)} ${addressOf(element)}`)
      ].reduce((found, test) => found || controls.find(test), null) || null;
    };

    const checks = "iframe[src*='recaptcha/api2/bframe'], iframe[src*='recaptcha/enterprise/bframe'], iframe[src*='hcaptcha.com'][src*='challenge'], iframe[src*='challenges.cloudflare.com'], iframe[src*='arkoselabs'], iframe[src*='funcaptcha'], iframe[src*='captcha-delivery.com'], iframe[src*='px-captcha']";
    // What a check keeps its answer in once the person passed it.
    const checkAnswers = "[name='cf-turnstile-response'], [name^='g-recaptcha-response'], [name='h-captcha-response'], [name='fc-token']";
    const hasCheckAnswer = (roots) =>
      queryRoots(roots, checkAnswers).some((field) => typeof field.value === "string" && field.value.trim().length > 0);
    const checkFrameKind = (frame) => {
      const src = (frame.getAttribute("src") || "").toLowerCase();
      if (src.includes("challenges.cloudflare.com")) return "turnstile";
      if (src.includes("recaptcha")) return "recaptcha";
      if (src.includes("hcaptcha.com")) return "hcaptcha";
      if (src.includes("arkoselabs") || src.includes("funcaptcha")) return "arkose";
      if (src.includes("captcha-delivery.com")) return "datadome";
      if (src.includes("px-captcha")) return "perimeterx";
      return "interstitial";
    };
    // Read-only detection of active human-verification widgets or interstitials.
    // Never clicks, focuses, solves, or mutates any challenge element.
    const activeCheck = (roots = everyRoot()) => {
      if (hasCheckAnswer(roots)) return null;
      for (const frame of queryRoots(roots, checks)) {
        if (isShown(frame) && frame.getBoundingClientRect().height > 40) {
          return { kind: checkFrameKind(frame) };
        }
      }
      const title = textOf(document.title).toLowerCase();
      const isCloudflareTitle = /^just a moment\.{0,3}$/.test(title)
        || title.includes("attention required! | cloudflare");
      const hasCloudflareScript = Boolean(document.querySelector("script[src*='/cdn-cgi/challenge-platform']"));
      const hasCloudflareContainer = queryRoots(
        roots, "#cf-challenge-running, #challenge-stage, #cf-please-wait, [id^='cf-chl-widget']"
      ).some(isShown);
      const hasChallengeForm = queryRoots(roots, "#challenge-running, #challenge-form").some(isShown);
      if (hasCloudflareContainer
          || (hasCloudflareScript && (isCloudflareTitle || hasChallengeForm))
          || (isCloudflareTitle && hasChallengeForm)) {
        return { kind: "turnstile" };
      }
      if (queryRoots(roots, "#px-captcha").some((el) => isShown(el) && el.getBoundingClientRect().height > 40)) {
        return { kind: "perimeterx" };
      }
      if (queryRoots(roots, "#dd_captcha_container").some((el) => isShown(el) && el.getBoundingClientRect().height > 40)) {
        return { kind: "datadome" };
      }
      if (queryRoots(roots, "iframe[src*='_incapsula_resource']").some(isShown)) {
        return { kind: "interstitial" };
      }
      return null;
    };
    const passkeyNames = /passkey|security key|face id|touch id|windows hello|パスキー|密钥登录|通行密钥|패스키|clé d.accès|llave de acceso|clave de acceso|chave de acesso|passkey|zugangsschlüssel/i;
    // Whether this document was told to go on once already.
    let hasReturned = false;
    const goOnNames = new Set(["continue", "weiter", "continuer", "continuar", "continua", "doorgaan", "fortsätt", "fortsæt", "fortsett", "jatka", "kontynuuj", "pokračovat", "devam", "devam et", "продолжить", "продовжити", "συνέχεια", "続行", "次へ", "继续", "繼續", "계속", "tiếp tục", "lanjutkan", "ดำเนินการต่อ", "متابعة", "המשך", "जारी रखें"]);

    const isCodeField = (input) => input instanceof HTMLInputElement && isVisible(input) && (/\bone-time-code\b/.test(autocompleteOf(input))
      || !isPassword(input) && ["text", "tel", "number"].includes(input.type)
        && /(^|[^a-z])(otp|mfa|totp|2fa)([^a-z]|$)|one.?time|two.?factor|authenticator|passcode|(verification|verify|auth|security).?code/i.test(
          [input.name, input.id, input.placeholder, labelOf(input)].join(" ")));

    const passkeyButton = (roots = everyRoot()) => queryRoots(roots, pressable).find((element) => isShown(element) && passkeyNames.test(nameOf(element)));

    // What the page asks for to sign in, one thing or several.
    const signInStep = () => {
      const roots = everyRoot();
      const { asks, offersWayOut } = signInSight(null, roots);
      const inputs = queryRoots(roots, "input").filter(isVisible);
      const password = inputs.some((input) => isPassword(input) && isSignInField(input));
      const code = inputs.some(isCodeField);
      const username = inputs.some((input) => !isPassword(input) && !isCodeField(input) && (isSignInField(input)
        || asks && (input.type === "email" || /user|email|login|account|identifier/i.test([input.name, input.id].join(" ")))));
      return { asks: asks || username && password, offersWayOut, username, password, code,
        check: Boolean(activeCheck(roots)),
        passkey: Boolean(passkeyButton(roots)) };
    };

    // The button that sends the sign-in form the page shows.
    const submitButton = () => {
      const inputs = everywhere("input");
      const field = inputs.find((input) => isCodeField(input) || isSignInField(input))
        || inputs.find((input) => isVisible(input) && input.type === "email");
      const root = field && rootFor(field);
      if (!root) return null;
      const controls = Array.from(root.querySelectorAll("button, input[type='submit'], input[type='image'], [role='button']"))
        .filter((control) => isShown(control) && !control.disabled && control.getAttribute("aria-disabled") !== "true");
      return controls.find((control) => control.type === "submit" && !passkeyNames.test(nameOf(control)))
        || controls.find((control) => wayInNames.has(nameOf(control)) || goOnNames.has(nameOf(control)) || nameOf(control) === "next")
        || null;
    };

    return {
      mayBeWayIn,
      reportPress,
      signInSight,
      signInStep,
      activeCheck,
      // Presses what leads on from here: to the page's sign-in, past the form
      // it shows, to a passkey, or through what a provider asks again of a
      // site the person already signed in to with it.
      pressWayIn(clicks) {
        return press(everywhere(pressable).find((element) => isShown(element) && leadsToSignIn(element)
          && !elsewhere.test(nameOf(element))), clicks);
      },
      pressSubmit(clicks) {
        return press(submitButton(), clicks);
      },
      pressPasskey(clicks) {
        return press(passkeyButton(), clicks);
      },
      pressReturning(clicks) {
        const isAskedAgain = location.hostname === "accounts.google.com" && location.pathname.startsWith("/signin/oauth/id");
        if (!isAskedAgain || hasReturned) return null;
        hasReturned = true;
        return press(everywhere("button, [role='button']").find((element) => isShown(element) && goOnNames.has(nameOf(element))), clicks);
      },
      // Presses the page's button for a provider. In the provider's own
      // frame, which is nothing but its button, that is the one there is.
      pressProvider(provider, clicks) {
        return press(provider.isFrame ? everywhere(pressable).find(isShown) : providerButton(provider), clicks);
      },
      // Presses the row of a provider's account chooser that names `account`.
      // A page that only says who is signed in has no other row beside it.
      pressAccount(account, clicks) {
        if (location.hostname === "accounts.google.com" && !/choose/i.test(location.pathname)) return null;
        const rows = everywhere(`${pressable}, li, [role='option'], [data-identifier]`).filter((row) =>
          isShown(row) && row.textContent.length <= 400);
        const wanted = account.toLowerCase();
        const named = rows.filter((row) => emailIn(account)
          ? emailsIn(row).some((email) => email.toLowerCase() === wanted) : row.textContent.toLowerCase().includes(wanted));
        const row = named.find((candidate) => !named.some((other) => other !== candidate && candidate.contains(other)));
        return row && rows.some((other) => !other.contains(row) && !row.contains(other)) ? press(row, clicks) : null;
      }
    };
  };
  let signInTools = null;
  const signIn = () => (signInTools ??= makeSignIn());

  const reportDocumentState = (hasPassword) => post({
    event: "documentState",
    trusted: false,
    hasVisiblePasswordField: hasPassword
  });

  const mutationOptions = {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ["hidden", "style", "class", "disabled", "type", "open"]
  };

  // The document is watched only while a change can matter: while a
  // popup open for a form's fields is watched, or a password form was
  // sent and its fields are still showing. A page that changes its
  // document all the time, such as one that animates, otherwise pays
  // for no watch at all.
  const isWatching = () => pendingSubmission || (watchedFill !== null && heldForm === watchedFill.formID);
  let watching = false;

  const mutationDidOccur = () => {
    if (watchedFill && heldForm === watchedFill.formID && watchedFill.inputs.some((reference) => {
      const input = reference.deref();
      return !input?.isConnected || !isVisible(input) || idsByRoot?.get(rootFor(input)) !== heldForm;
    })) dismissOffer();
    if (pendingSubmission && !hasVisiblePasswordField()) {
      pendingSubmission = false;
      reportDocumentState(false);
    }
    if (!isWatching()) {
      observer?.disconnect();
      watching = false;
    }
  };

  let observer = null;
  const ensureObserver = () => (observer ??= new MutationObserver(mutationDidOccur));

  // Starts watching the document and the roots it can't see into, or
  // adds `root` to a watch already on.
  watchDocument = (root) => {
    if (watching) {
      if (root) ensureObserver().observe(root, mutationOptions);
      return;
    }
    if (!isWatching()) return;
    watching = true;
    const activeObserver = ensureObserver();
    activeObserver.observe(document, mutationOptions);
    for (const reference of outerRoots ?? []) {
      const outer = reference.deref();
      if (outer) activeObserver.observe(outer, mutationOptions); else outerRoots?.delete(reference);
    }
  };

  // Asking the core what the focused field offers, and starting to
  // follow it. The listener and the testing hook go through here
  // together so the hook cannot drift away from the path a real focus
  // takes. A focus never carries a password.
  // Closes the popup open, or loading, for the focused form and gives
  // its keys back.
  const dismissOffer = () => {
    const formID = heldForm || offeredForm;
    heldForm = null;
    offeredForm = null;
    watchedFill = null;
    if (formID) post({ event: "key", trusted: true, formID, key: "dismiss" });
  };

  const reportFocus = (input) => {
    heldForm = null;
    offeredForm = null;
    const localRect = rectOf(input);
    const reading = read(rootFor(input), input, localRect);
    const index = reading.inputs.indexOf(input);
    if (index < 0) return false;
    offeredForm = reading.formID;
    const placement = placementOf(localRect);
    const rect = placement?.rect || null;
    trackedField = rect ? { input: new WeakRef(input), formID: reading.formID, readingID: reading.readingID } : null;
    trackedFieldRect = rect;
    post({
      event: "focus",
      topViewport: placement?.inTopViewport || false,
      trusted: true,
      formID: reading.formID,
      readingID: reading.readingID,
      fields: reading.fields,
      focusedField: index,
      values: valuesOf(reading, false),
      fieldRect: rect || undefined
    });
    return true;
  };

  const setInputValue = (input, value) => {
    const prototype = input instanceof HTMLSelectElement ? HTMLSelectElement.prototype
      : input instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(prototype, "value")?.set;
    if (setter) setter.call(input, value); else input.value = value;
    input.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertReplacementText", data: null }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
  };

  const matchesExpectedOrigin = (expectedOrigin) => {
    const currentOrigin = typeof self !== "undefined" && typeof self.origin === "string"
      ? self.origin
      : window.location.origin;
    return typeof expectedOrigin === "string" && currentOrigin === expectedOrigin;
  };

  const inputAt = (formID, readingID, index) => {
    const root = rootsByID?.get(formID)?.deref();
    if (!root || !root.isConnected) {
      rootsByID?.delete(formID);
      return null;
    }
    const reading = readings?.get(readingID);
    if (!reading || reading.formID !== formID) return null;
    const input = reading.inputs[index]?.deref();
    return input && input.isConnected && !input.disabled && rootFor(input) === root ? input : null;
  };

  const allowsVisibleLogin = () => {
    if (window !== window.top || agentInputs?.size) return false;
    if (location.protocol === "https:") return true;
    if (location.protocol !== "http:") return false;
    // The browser serializes IPv4 hostnames in dotted decimal and IPv6 in brackets.
    // Keep the loopback exception in step with SiteOrigin.IsLoopback.
    const host = location.hostname;
    return host === "localhost" || host.endsWith(".localhost") || host === "[::1]" || /^127(?:\.\d{1,3}){3}$/.test(host);
  };

  globalThis.__ohmCredentialBridge = Object.freeze({
    canSaveVisibleLogin() {
      return allowsVisibleLogin() && !hasVisiblePasswordField();
    },

    // The host addresses the active document and the core selects one section
    // from this reading. Recheck its controls before disclosing each value.
    fillVisibleAddress(formID, readingID, focusedIndex, entries) {
      if (!allowsVisibleLogin() || offeredForm !== formID || trackedField?.readingID !== readingID) return false;
      const original = readings?.get(readingID)?.fields;
      const currentField = (index) => {
        const input = inputAt(formID, readingID, index);
        if (!input || !isReadable(input) || isPassword(input) || !isVisible(input)
            || !input.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return null;
        const current = describe(input, index);
        const previous = original?.[index];
        if (!previous || !["type", "autocomplete", "name", "id", "label", "placeholder", "maxLength", "inputMode"]
            .every((key) => current[key] === previous[key])) return null;
        if (JSON.stringify(current.options) !== JSON.stringify(previous.options)) return null;
        return input;
      };
      const focused = currentField(focusedIndex);
      if (!focused || focused !== trackedField.input.deref() || focused.getRootNode().activeElement !== focused) return false;
      const targets = entries.map(({ field, value }) => ({ field, value, input: currentField(field) }));
      if (!targets.length || targets.some(({ input }) => !input)) return false;
      for (const { field, input, value } of targets) {
        if (currentField(focusedIndex) !== focused || focused.getRootNode().activeElement !== focused
            || currentField(field) !== input) return false;
        setInputValue(input, value);
        enteredValues?.delete(input);
      }
      heldForm = null;
      offeredForm = null;
      return true;
    },

    // A desktop login offer names the exact reading of the visible sign-in
    // form. The native host addresses this document, and only the bridge can
    // still resolve these fields after the person chooses an account.
    fillVisibleLogin(formID, readingID, usernameIndex, username, passwordIndex, password, fieldIndices = [], fillsCode = false) {
      if (!allowsVisibleLogin() || offeredForm !== formID) return false;
      const visibleInput = (index) => {
        const input = inputAt(formID, readingID, index);
        return input instanceof HTMLInputElement && !input.readOnly && isVisible(input)
          && input.checkVisibility({ opacityProperty: true, visibilityProperty: true }) ? input : null;
      };
      const visiblePassword = (index) => {
        const input = visibleInput(index);
        return input && (input.type === "text" || input.type === "password") && isPassword(input) ? input : null;
      };
      const secretField = () => {
        const input = visiblePassword(passwordIndex);
        return input && !/\bnew-password\b/.test(autocompleteOf(input)) ? input : null;
      };
      const focused = trackedField?.input.deref();
      if (!focused || !isVisible(focused) || trackedField.readingID !== readingID) return false;
      if (fillsCode) {
        if (focused.getRootNode().activeElement !== focused) return false;
        const original = readings?.get(readingID)?.fields;
        const codeField = (index) => {
          const input = visibleInput(index);
          if (!input) return null;
          const current = describe(input, index);
          return ["type", "autocomplete", "name", "id", "label", "placeholder", "maxLength", "inputMode"]
            .every((property) => current[property] === original?.[index]?.[property]) ? input : null;
        };
        const targets = fieldIndices.map(codeField);
        if (targets.some((target) => !target) || !targets.includes(focused)) return false;
        for (let position = 0; position < targets.length; position++) {
          const target = targets[position];
          if (codeField(fieldIndices[position]) !== target) return false;
          setInputValue(target, targets.length === 1 ? password : password[position]);
          enteredValues?.delete(target);
        }
        heldForm = null;
        offeredForm = null;
        return true;
      }
      if (fieldIndices.length) {
        const original = readings?.get(readingID)?.fields;
        const generatedField = (index) => {
          const input = visiblePassword(index);
          if (!input) return null;
          const current = describe(input, index);
          return ["type", "autocomplete", "name", "id", "label", "placeholder", "minLength", "maxLength", "passwordRules"]
            .every((property) => current[property] === original?.[index]?.[property]) ? input : null;
        };
        const targets = fieldIndices.map(generatedField);
        if (targets.some((target) => !target) || !targets.includes(focused)) return false;
        for (let position = 0; position < targets.length; position++) {
          const target = targets[position];
          if (generatedField(fieldIndices[position]) !== target) return false;
          setInputValue(target, password);
          (enteredValues ??= new WeakMap()).set(target, password);
        }
        heldForm = null;
        offeredForm = null;
        return true;
      }
      const target = passwordIndex >= 0 ? secretField() : null;
      if (passwordIndex >= 0 && !target || !target && usernameIndex === null) return false;
      if (usernameIndex !== null) {
        const account = visibleInput(usernameIndex);
        if (!account || isPassword(account) || !["text", "email", "tel"].includes(account.type)) return false;
        setInputValue(account, username);
        enteredValues?.delete(account);
      }
      // The account's input and change listeners may have changed the form.
      if (target) {
        if (secretField() !== target) return false;
        setInputValue(target, password);
        enteredValues?.delete(target);
      }
      heldForm = null;
      offeredForm = null;
      return true;
    },

    // Writes each entry's value into the field the core named. A
    // password Ohm made counts as the person's own; a saved one
    // doesn't, so sending it back unchanged asks nothing.
    fill(formID, readingID, entries, generated, expectedOrigin) {
      if (expectedOrigin !== undefined && (!matchesExpectedOrigin(expectedOrigin) || offeredForm !== formID)) return false;
      if (!Array.isArray(entries) || !entries.length) return false;
      const targets = entries.map((entry) => ({
        index: entry.index,
        input: inputAt(formID, readingID, entry.index),
        value: String(entry.value)
      }));
      if (targets.some((target) => !target.input)) return false;
      for (const { index, input, value } of targets) {
        // A page that rebuilt or moved the field while an earlier one filled
        // leaves this one no longer matching the selected form and reading.
        if (inputAt(formID, readingID, index) !== input) return false;
        setInputValue(input, value);
        if (generated) (enteredValues ??= new WeakMap()).set(input, value); else enteredValues?.delete(input);
      }
      heldForm = null;
      offeredForm = null;
      const last = targets[targets.length - 1].input;
      if (isVisible(last)) {
        fillingFocus = true;
        try { last.focus(); } finally { fillingFocus = false; }
      }
      return true;
    },
    // Offers the page's password field to Ohm as if it were focused,
    // for the password step after a username step where the person
    // chose a login, which fills it. It moves no focus itself.
    offerPasswordStep() {
      if (agentInputs?.size) return false;
      const input = Array.from(document.querySelectorAll("input[type='password']")).find((field) =>
        !field.disabled && !field.readOnly && isVisible(field)
          && !/new-password/i.test(field.getAttribute("autocomplete") || ""));
      return input ? reportFocus(input) : false;
    },
    signInSight() {
      return document.readyState === "loading" ? null : signIn().signInSight(null);
    },
    signInStep() {
      return document.readyState === "loading" ? null : signIn().signInStep();
    },
    humanChallenge() {
      return document.readyState === "loading" ? null : signIn().activeCheck();
    },
    pressWayIn(clicks) {
      return signIn().pressWayIn(clicks);
    },
    pressSubmit(clicks) {
      return signIn().pressSubmit(clicks);
    },
    pressPasskey(clicks) {
      return signIn().pressPasskey(clicks);
    },
    pressReturning(clicks) {
      return signIn().pressReturning(clicks);
    },
    pressProvider(provider, clicks) {
      return signIn().pressProvider(provider, clicks);
    },
    pressAccount(account, clicks) {
      return signIn().pressAccount(account, clicks);
    },
    // Sends the focused field's arrow, Return and Escape keys to
    // Ohm's popup while it is open for the form, or gives them back.
    holdKeys(formID, hold, watchFields = false, expectedOrigin = undefined) {
      if (expectedOrigin !== undefined && !matchesExpectedOrigin(expectedOrigin)) return false;
      if (hold) {
        // An offer the person typed past while it loaded takes no keys,
        // and none takes them while an agent's input is on its way.
        if (formID !== offeredForm || agentInputs?.size) return false;
        heldForm = formID;
        if (watchFields && trackedField?.formID === formID) {
          // A desktop popup also closes when fields from its reading change.
          const reading = readings?.get(trackedField.readingID);
          if (reading) {
            watchedFill = { formID, inputs: reading.inputs.filter((reference) => isVisible(reference.deref())) };
            watchDocument();
          }
        }
      } else {
        if (heldForm === formID) heldForm = null;
        if (watchedFill?.formID === formID) watchedFill = null;
      }
      return true;
    },
    // Tells the document that the agent's input Ohm named `name` is on
    // its way, or through. On its way, it closes the popup and gives its
    // keys back.
    agentInput(name, delivering) {
      if (typeof name !== "string" || !name) return false;
      if (delivering) {
        (agentInputs ??= new Set()).add(name);
        dismissOffer();
      } else {
        agentInputs?.delete(name);
      }
      return true;
    },
    valueOf(formID, readingID, index, expectedOrigin) {
      if (expectedOrigin !== undefined && !matchesExpectedOrigin(expectedOrigin)) return null;
      const input = inputAt(formID, readingID, index);
      return input && !isPassword(input) ? input.value.trim() : null;
    }
    /*__OHM_TESTING_HOOKS__*/
  });

  document.addEventListener("focusin", (event) => {
    if (!event.isTrusted || fillingFocus || agentInputs?.size) return;
    const input = inputFromEvent(event);
    if (!isReadable(input) || input.type === "hidden") return;
    reportFocus(input);
  }, { capture: true, passive: true });

  // The prompt is anchored under the focused field, so it stops
  // following once the page moves focus somewhere else. Focus leaving
  // the document orbitgether is the person reaching for the prompt
  // itself, which is exactly when it must keep following.
  document.addEventListener("focusout", (event) => {
    if (!offeredForm && !trackedField) return;
    if (event.relatedTarget instanceof Element) offeredForm = null;
    if (!trackedField || trackedField.input.deref() !== event.target) return;
    if (event.relatedTarget instanceof Element) {
      trackedField = null;
      trackedFieldRect = null;
      heldForm = null;
    }
  }, { capture: true, passive: true });

  // Recorded before the page's own handlers run, and for a field that
  // isn't a password, again after them in case they reformat what was
  // typed. A password the page rewrites is no longer the person's.
  const unfillableTypes = ["checkbox", "radio", "range", "button", "submit", "reset", "image", "file", "color"];
  const noteEntered = (event, afterHandlers = false) => {
    if (!event.isTrusted) return;
    const input = inputFromEvent(event);
    if (!input) return;
    if (!(input instanceof HTMLInputElement && unfillableTypes.includes(input.type))) {
      if (afterHandlers && isPassword(input)) return;
      (enteredValues ??= new WeakMap()).set(input, input.value);
    }
    // Typing in the field closes the popup, or the one still loading,
    // and gives its keys back, so Return sends what the person typed.
    const formID = heldForm || offeredForm;
    if (formID && idsByRoot?.get(rootFor(input)) === formID) dismissOffer();
  };
  document.addEventListener("input", noteEntered, { capture: true, passive: true });
  addEventListener("input", (event) => noteEntered(event, true), { passive: true });

  addEventListener("resize", reportFieldGeometry, { passive: true });

  // A frame from another site can't see the pages around it scroll,
  // though its fields move with them. The frame holding the focus
  // hears of each move, once an animation frame, and passes it down.
  const frameMovedSignal = "ohm-credential-frame-moved";
  const pressedOutsideSignal = "ohm-credential-pressed-outside";
  let frameMoveQueued = false;
  const tellFocusedFrame = () => {
    if (frameMoveQueued) return;
    const frame = document.activeElement;
    if (!(frame instanceof HTMLIFrameElement || frame instanceof HTMLFrameElement)) return;
    frameMoveQueued = true;
    requestAnimationFrame(() => {
      frameMoveQueued = false;
      try { frame.contentWindow?.postMessage(frameMovedSignal, "*"); } catch (_) {}
    });
  };
  addEventListener("scroll", () => {
    reportFieldGeometry();
    tellFocusedFrame();
  }, { capture: true, passive: true });
  if (window !== window.top) {
    addEventListener("message", (event) => {
      if (event.source !== window.parent) return;
      if (event.data === frameMovedSignal) {
        reportFieldGeometry(true);
        tellFocusedFrame();
      } else if (event.data === pressedOutsideSignal) {
        pressedOutside();
      }
    });
  }

  // A press anywhere but the focused field closes its popup, as a
  // menu closes. A frame holding the focus hears of presses around it.
  const pressedOutside = () => {
    if (heldForm || offeredForm) dismissOffer();
    const frame = document.activeElement;
    if (frame instanceof HTMLIFrameElement || frame instanceof HTMLFrameElement) {
      try { frame.contentWindow?.postMessage(pressedOutsideSignal, "*"); } catch (_) {}
    }
  };
  addEventListener("pointerdown", (event) => {
    if (!event.isTrusted) return;
    const focused = document.activeElement;
    const hasActiveFrame = focused instanceof HTMLIFrameElement || focused instanceof HTMLFrameElement;
    if (!heldForm && !offeredForm && !trackedField && !hasActiveFrame) return;
    const field = trackedField?.input.deref();
    if (event.target === field || (focused && focused !== document.body && event.target === focused)) return;
    const path = pathOf(event);
    if ((field && path.includes(field)) || (focused && focused !== document.body && path.includes(focused))) return;
    pressedOutside();
  }, { capture: true, passive: true });

  document.addEventListener("submit", (event) => {
    if (!event.isTrusted || !(event.target instanceof HTMLFormElement)) return;
    capture(event.target, "submit", event.submitter);
    if (!event.submitter) signIn().reportPress(event.target);
  }, { capture: true, passive: true });

  document.addEventListener("click", (event) => {
    if (!event.isTrusted) return;
    const target = elementFromEvent(event);
    if (!(target instanceof Element)) return;
    const pressed = target.closest(`${pressable}, li, [role='option'], [data-identifier]`);
    if (pressed && (pressed.matches(pressable) || pressed.hasAttribute("data-identifier")
        || pressed.closest("form") || (pressed.textContent || "").includes("@") || signIn().mayBeWayIn(pressed))) {
      signIn().reportPress(pressed);
    }
    const control = target.closest(
      "button, input[type='submit'], input[type='image'], input[type='button'], [role='button']"
    );
    if (!control) return;
    const sendsForm = (control instanceof HTMLButtonElement && control.type === "submit")
      || (control instanceof HTMLInputElement && (control.type === "submit" || control.type === "image"));
    const root = rootFor(control);
    queueMicrotask(() => capture(root, sendsForm ? "submitControl" : "button", control));
  }, { capture: true, passive: true });

  // Captured at the window, ahead of the page's document listeners and
  // of window listeners it adds later, so a held key never reaches
  // the page or the Return capture below.
  const popupKeys = { ArrowDown: "down", ArrowUp: "up", Enter: "choose", Escape: "dismiss" };
  addEventListener("keydown", (event) => {
    if (!heldForm || !event.isTrusted || event.isComposing || agentInputs?.size) return;
    const key = popupKeys[event.key];
    if (!key) return;
    const input = inputFromEvent(event);
    if (!input || idsByRoot?.get(rootFor(input)) !== heldForm) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    const formID = heldForm;
    if (key === "choose" || key === "dismiss") heldForm = null;
    post({ event: "key", trusted: true, formID, key });
  }, true);

  document.addEventListener("keydown", (event) => {
    if (!event.isTrusted || event.isComposing || event.key !== "Enter") return;
    const input = inputFromEvent(event);
    if (!input) return;
    capture(rootFor(input), "return", null);
  }, true);

  addEventListener("pagehide", (event) => {
    if (!event.isTrusted) return;
    dismissOffer();
    followed?.listeners.abort();
    followed = null;
    trackedField = null;
    trackedFieldRect = null;
    rootsByID?.clear();
    readings?.clear();
  });

  const isSameOriginWithTop = () => {
    try { return window.top.origin === self.origin; } catch (_) { return false; }
  };

  const hasPendingSubframeLogin = () => {
    try { return window.top.__ohmPendingSubframeLogin === true; } catch (_) { return false; }
  };

  const reportInitialDocumentState = () => {
    const hasPassword = hasVisiblePasswordField();
    if (!hasPassword && window !== window.top && isSameOriginWithTop() && !hasPendingSubframeLogin()) return;
    reportDocumentState(hasPassword);
  };

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", reportInitialDocumentState, { once: true });
  } else {
    reportInitialDocumentState();
  }
})();
