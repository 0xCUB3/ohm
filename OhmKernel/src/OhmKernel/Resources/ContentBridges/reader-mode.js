const makeBridge = () => {
  const hostIdentifier = "ohm-reader-mode-host";
  const printLayout = typeof readerModePrintLayout !== "undefined" && readerModePrintLayout;
  let host = null;
  let shadow = null;
  let surface = null;
  let articleRoot = null;
  let savedPageState = null;

  // The Auto theme is the stylesheet's own colors, which follow the page's color scheme.
  const themes = {
    white: {
      scheme: "light", ground: "#ffffff", ink: "#1d1d1f", muted: "#6b6b70", link: "#0b5cad",
      quote: "#515156", bar: "#c7c7cc", code: "#f2f2f4", line: "#d6d6da"
    },
    sepia: {
      scheme: "light", ground: "#f6ecd9", ink: "#43321f", muted: "#75603f", link: "#8a4210",
      quote: "#614c33", bar: "#cdb994", code: "#ebdec5", line: "#d5c4a4"
    },
    gray: {
      scheme: "dark", ground: "#3b3a39", ink: "#ebe8e2", muted: "#b9b4ab", link: "#a3caff",
      quote: "#d3cec5", bar: "#7b766e", code: "#4a4846", line: "#66625c"
    },
    black: {
      scheme: "dark", ground: "#000000", ink: "#d8d5ce", muted: "#9b968d", link: "#8bbcff",
      quote: "#bab5ac", bar: "#58544d", code: "#1b1a19", line: "#403d39"
    }
  };
  const paletteNames = ["ground", "ink", "muted", "link", "quote", "bar", "code", "line"];
  const fonts = {
    serif: 'ui-serif, Georgia, Cambria, "Times New Roman", serif',
    sans: "ui-sans-serif, system-ui, -apple-system, sans-serif"
  };

  const normalizedText = (element) =>
    (element?.innerText || element?.textContent || "")
      .replace(/\s+/g, " ")
      .trim();

  const articleCandidate = () => {
    if (!document.body) return null;
    const preferred = Array.from(document.querySelectorAll(
      "article, main, [role='main'], [itemprop='articleBody']"
    ));
    const candidates = [...new Set([...preferred, document.body])];
    let best = null;
    let bestScore = -Infinity;

    for (const element of candidates) {
      const text = normalizedText(element);
      const paragraphs = Array.from(element.querySelectorAll("p"))
        .filter((paragraph) => normalizedText(paragraph).length >= 40);
      const linkTextLength = Array.from(element.querySelectorAll("a"))
        .reduce((total, link) => total + normalizedText(link).length, 0);
      const hasEnoughContent =
        (text.length >= 500 && paragraphs.length >= 2) ||
        (text.length >= 350 && paragraphs.length >= 3);
      if (!hasEnoughContent) continue;

      const linkDensity = linkTextLength / Math.max(text.length, 1);
      const semanticBonus = element.matches(
        "article, [itemprop='articleBody']"
      ) ? 900 : element.matches("main, [role='main']") ? 450 : 0;
      const score = text.length + paragraphs.length * 120
        + semanticBonus - linkDensity * text.length * 2;
      if (score > bestScore) {
        best = element;
        bestScore = score;
      }
    }
    return best;
  };

  const safeURL = (value, allowedSchemes) => {
    if (!value) return null;
    try {
      const resolved = new URL(value, document.baseURI);
      return allowedSchemes.has(resolved.protocol) ? resolved.href : null;
    } catch (_) {
      return null;
    }
  };

  const imageSchemes = new Set(["http:", "https:", "data:", "blob:"]);

  // An address can hold commas of its own, so only one after a space or a size parts two images.
  const srcsetAddresses = (image) =>
    ["srcset", "data-srcset"]
      .flatMap((name) => (image.getAttribute(name) || "").split(/,\s+|(?<=\s[\d.]+[wx]),/))
      .map((candidate) => candidate.trim().split(/\s+/))
      .map(([address, size]) => ({ address, size: Number.parseFloat(size) || 1 }))
      .sort((first, second) => second.size - first.size)
      .map(({ address }) => address);

  // What the page shows, unless that only holds the place of an image it has yet to load.
  const imageAddress = (image) => {
    const shown = image.currentSrc || image.getAttribute("src");
    const isPlaceholder = !shown || shown.startsWith("data:")
      || (image.complete && image.naturalWidth <= 48);
    const deferred = [
      ...["data-src", "data-original", "data-lazy-src"].map((name) => image.getAttribute(name)),
      ...srcsetAddresses(image)
    ];
    for (const address of isPlaceholder ? [...deferred, shown] : [shown, ...deferred]) {
      const resolved = safeURL(address, imageSchemes);
      if (resolved) return resolved;
    }
    return null;
  };

  const sanitize = (source, removedByline = null) => {
    const wrapper = document.createElement("div");
    const clone = source.cloneNode(true);
    // Only the page's own elements know what they show, so each is matched with its copy
    // before anything is removed. A custom element can add children to its copy.
    const originals = Array.from(source.querySelectorAll("*"));
    const copies = Array.from(clone.querySelectorAll("*"));
    const isPaired = originals.length === copies.length;
    const imageSources = new Map();
    copies.forEach((copy, index) => {
      const original = isPaired ? originals[index] : copy;
      if (isPaired && (getComputedStyle(original).display === "none" || original === removedByline)) {
        copy.remove();
      } else if (copy.tagName === "IMG") {
        imageSources.set(copy, imageAddress(original));
      }
    });
    // A section hidden until found is the article's own, folded up.
    clone.querySelectorAll(
      "script, style, noscript, template, iframe, frame, object, embed, " +
      "form, input, textarea, select, option, button, video, audio, canvas, " +
      "svg, dialog, nav, [role='navigation'], [contenteditable], " +
      "[hidden]:not([hidden='until-found' i])"
    ).forEach((element) => element.remove());
    wrapper.appendChild(clone);

    const allowedTags = new Set([
      "ARTICLE", "SECTION", "DIV", "HEADER", "FOOTER", "ASIDE",
      "H1", "H2", "H3", "H4", "H5", "H6", "P", "BR", "HR",
      "BLOCKQUOTE", "PRE", "CODE", "KBD", "SAMP", "STRONG", "B",
      "EM", "I", "U", "S", "MARK", "SMALL", "SUB", "SUP", "SPAN",
      "UL", "OL", "LI", "DL", "DT", "DD", "FIGURE", "FIGCAPTION",
      "IMG", "A", "TIME", "TABLE", "THEAD", "TBODY", "TFOOT", "TR",
      "TH", "TD", "CAPTION"
    ]);
    const elements = Array.from(wrapper.querySelectorAll("*")).reverse();
    for (const element of elements) {
      if (!allowedTags.has(element.tagName)) {
        element.replaceWith(...element.childNodes);
        continue;
      }

      const href = element.tagName === "A"
        ? safeURL(element.getAttribute("href"), new Set(["http:", "https:", "mailto:", "tel:"]))
        : null;
      const src = element.tagName === "IMG"
        ? imageSources.get(element)
        : null;
      const alt = element.tagName === "IMG" ? element.getAttribute("alt") : null;
      const dateTime = element.tagName === "TIME" ? element.getAttribute("datetime") : null;
      const colSpan = ["TH", "TD"].includes(element.tagName)
        ? element.getAttribute("colspan") : null;
      const rowSpan = ["TH", "TD"].includes(element.tagName)
        ? element.getAttribute("rowspan") : null;
      for (const attribute of Array.from(element.attributes)) {
        element.removeAttribute(attribute.name);
      }
      if (href) {
        element.setAttribute("href", href);
        element.setAttribute("rel", "noopener");
      } else if (element.tagName === "A") {
        element.removeAttribute("href");
      }
      if (src) {
        element.setAttribute("src", src);
        element.setAttribute("loading", "lazy");
      } else if (element.tagName === "IMG") {
        element.remove();
        continue;
      }
      if (alt) element.setAttribute("alt", alt);
      if (dateTime) element.setAttribute("datetime", dateTime);
      if (colSpan) element.setAttribute("colspan", colSpan);
      if (rowSpan) element.setAttribute("rowspan", rowSpan);
    }
    const fragment = document.createDocumentFragment();
    fragment.append(...wrapper.childNodes);
    return fragment;
  };

  const articleTitle = (candidate) => {
    const heading = candidate.querySelector("h1") || document.querySelector("h1");
    const value = normalizedText(heading) || document.title.trim();
    return value || location.hostname;
  };

  const isRemovableByline = (candidate, element) => {
    if (element.closest("blockquote, figure, figcaption, aside, footer, table, pre, li")) {
      return false;
    }
    const elementText = normalizedText(element);
    const parent = element.parentElement;
    if (parent && parent !== candidate) {
      const hasSiblingText = Array.from(parent.childNodes).some(
        (node) => node.nodeType === Node.TEXT_NODE && node.textContent.trim().length > 0
      );
      if (hasSiblingText) return false;
      if (
        ["P", "SPAN", "SMALL", "EM", "STRONG", "ADDRESS"].includes(parent.tagName) &&
        normalizedText(parent) !== elementText
      ) {
        return false;
      }
    }
    const header = element.closest("header");
    if (header && candidate.contains(header)) {
      const firstBody = Array.from(candidate.querySelectorAll("p"))
        .find((paragraph) => !header.contains(paragraph) && normalizedText(paragraph).length >= 40);
      return !firstBody || Boolean(header.compareDocumentPosition(firstBody) & Node.DOCUMENT_POSITION_FOLLOWING);
    }
    const firstBody = Array.from(candidate.querySelectorAll("p"))
      .find(
        (paragraph) =>
          !paragraph.contains(element) && paragraph !== element && normalizedText(paragraph).length >= 40
      );
    return !firstBody || Boolean(element.compareDocumentPosition(firstBody) & Node.DOCUMENT_POSITION_FOLLOWING);
  };

  const articleByline = (candidate) => {
    const element = candidate.querySelector(
      "[rel='author'], [itemprop='author'], .byline, .author"
    );
    const value = normalizedText(element);
    if (!element || !value || value.length > 160) {
      return { element: null, text: "", removable: false };
    }
    return { element, text: value, removable: isRemovableByline(candidate, element) };
  };

  const availability = () => articleCandidate() !== null;

  const restoreOverflow = (style, property, value, priority) => {
    if (!value) {
      style.removeProperty(property);
    } else {
      style.setProperty(property, value, priority || "");
    }
  };

  const applyStyle = (requested) => {
    if (!host?.isConnected || !surface) return false;
    const progress = host.scrollTop / Math.max(host.scrollHeight, 1);
    const palette = Object.hasOwn(themes, requested?.theme) ? themes[requested.theme] : null;
    // The page around the article, which shows behind a phone's bars, takes the theme with it.
    const paper = document.documentElement.style;
    paper.setProperty("--ohm-reader-paper", palette?.ground || "light-dark(#fbfaf7, #1d1d1c)");
    paper.setProperty("--ohm-reader-scheme", palette?.scheme || "light dark");
    for (const name of paletteNames) {
      if (palette) {
        surface.style.setProperty(`--reader-${name}`, palette[name]);
      } else {
        surface.style.removeProperty(`--reader-${name}`);
      }
    }
    surface.style.setProperty(
      "--reader-font", Object.hasOwn(fonts, requested?.font) ? fonts[requested.font] : fonts.serif
    );
    const scale = Number(requested?.scale) || 1;
    surface.style.setProperty("--reader-scale", String(Math.min(Math.max(scale, 0.5), 3)));
    if (progress > 0) host.scrollTop = progress * host.scrollHeight;
    return true;
  };

  const activate = (requested) => {
    if (host?.isConnected) return applyStyle(requested);
    if (savedPageState) deactivate();
    const candidate = articleCandidate();
    if (!candidate || !document.documentElement || !document.body) return false;

    const title = articleTitle(candidate);
    const byline = articleByline(candidate);
    const content = sanitize(candidate, byline.removable ? byline.element : null);
    const duplicateTitle = content.querySelector("h1");
    if (duplicateTitle && normalizedText(duplicateTitle) === title) {
      duplicateTitle.remove();
    }
    content.querySelectorAll("header").forEach((header) => {
      if (!normalizedText(header) && !header.querySelector("img, figure, time, picture, hr, table")) {
        header.remove();
      }
    });

    host = document.createElement("div");
    host.id = hostIdentifier;
    host.setAttribute("data-ohm-reader-mode", "active");
    const hostStyles = {
      position: "fixed", inset: "0", zIndex: "2147483647",
      overflow: "auto", background: "var(--ohm-reader-paper)", color: "CanvasText",
      colorScheme: "var(--ohm-reader-scheme)", contain: "strict", outline: "none"
    };
    if (printLayout) {
      // Keep the Reader pane fixed on screen and let the article paginate on paper.
      hostStyles.position = "var(--ohm-reader-position, fixed)";
      hostStyles.overflow = "var(--ohm-reader-overflow, auto)";
      hostStyles.contain = "var(--ohm-reader-containment, strict)";
    }
    for (const [property, value] of Object.entries(hostStyles)) {
      const cssName = property.replace(/[A-Z]/g, (letter) => `-${letter.toLowerCase()}`);
      host.style.setProperty(cssName, value, "important");
    }

    shadow = host.attachShadow({ mode: "closed" });
    const style = document.createElement("style");
    style.textContent = `
      :host { color-scheme: light dark; }
      * { box-sizing: border-box; }
      .surface {
        --reader-ground: #fbfaf7; --reader-ink: #25231f; --reader-muted: #6f6a60;
        --reader-link: #315f9a; --reader-quote: #58534c; --reader-bar: #c5bfb4;
        --reader-code: #efede8; --reader-line: #d5d0c7;
        min-height: 100%; padding: clamp(36px, 7vw, 96px) 24px 96px;
        background: var(--reader-ground); color: var(--reader-ink);
        font-family: var(--reader-font);
        font-size: calc(clamp(18px, 1.1vw + 14px, 23px) * var(--reader-scale)); line-height: 1.72;
      }
      main { max-width: 70ch; margin: 0 auto; }
      h1 {
        margin: 0 0 16px; color: inherit;
        font-family: ui-sans-serif, system-ui, -apple-system, sans-serif;
        font-size: calc(clamp(38px, 5vw, 68px) * var(--reader-scale)); line-height: 1.04;
        letter-spacing: -0.035em;
      }
      .byline {
        margin: 0 0 40px; color: var(--reader-muted);
        font-family: ui-sans-serif, system-ui, -apple-system, sans-serif;
        font-size: 0.76em; line-height: 1.4;
      }
      .article > :first-child { margin-top: 0; }
      p, ul, ol, blockquote, pre, figure, table { margin: 1.25em 0; }
      h2, h3, h4, h5, h6 {
        margin: 1.8em 0 0.55em; line-height: 1.18;
        font-family: ui-sans-serif, system-ui, -apple-system, sans-serif;
      }
      img { display: block; max-width: 100%; height: auto; margin: 1.6em auto; border-radius: 10px; }
      figure { margin-inline: 0; }
      figcaption { color: var(--reader-muted); font-size: 0.78em; line-height: 1.45; }
      a { color: var(--reader-link); text-decoration-thickness: 0.08em; text-underline-offset: 0.14em; }
      blockquote {
        margin-inline: 0; padding-left: 1.1em;
        border-left: 3px solid var(--reader-bar); color: var(--reader-quote);
      }
      code, kbd, samp { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.86em; }
      pre {
        overflow: auto; padding: 1em; border-radius: 8px;
        background: var(--reader-code); font-size: 0.78em; line-height: 1.5;
      }
      pre code { font-size: inherit; }
      /* Pages without a doctype keep a table from inheriting its color. */
      table { width: 100%; border-collapse: collapse; color: inherit; font-size: 0.82em; }
      th, td { padding: 0.55em; border: 1px solid var(--reader-line); text-align: start; }
      @media (prefers-color-scheme: dark) {
        .surface {
          --reader-ground: #1d1d1c; --reader-ink: #e9e6df; --reader-muted: #aaa49a;
          --reader-link: #8bbcff; --reader-quote: #c8c3ba; --reader-bar: #656057;
          --reader-code: #2a2927; --reader-line: #4c4944;
        }
      }
      @media (max-width: 600px) {
        .surface { padding: 32px 20px 72px; font-size: calc(19px * var(--reader-scale)); }
        h1 { font-size: calc(38px * var(--reader-scale)); }
      }
      ${printLayout ? `@media print {
        .surface {
          --reader-ground: white !important; --reader-ink: #25231f !important;
          --reader-muted: #6f6a60 !important; --reader-link: #315f9a !important;
          --reader-quote: #58534c !important; --reader-bar: #c5bfb4 !important;
          --reader-code: #efede8 !important; --reader-line: #d5d0c7 !important;
          min-height: 0; padding: 0; font-size: 12pt;
        }
        h1 { font-size: 26pt; }
      }` : ""}
    `;
    surface = document.createElement("div");
    surface.className = "surface";
    const main = document.createElement("main");
    main.setAttribute("role", "main");
    main.setAttribute("aria-label", readerModeLabel);
    const heading = document.createElement("h1");
    heading.textContent = title;
    main.appendChild(heading);
    if (byline.text) {
      const author = document.createElement("p");
      author.className = "byline";
      author.textContent = byline.text;
      main.appendChild(author);
    }
    articleRoot = document.createElement("div");
    articleRoot.className = "article";
    articleRoot.appendChild(content);
    main.appendChild(articleRoot);
    surface.appendChild(main);
    shadow.append(style, surface);

    const root = document.documentElement;
    const body = document.body;
    const pageSheet = printLayout ? new CSSStyleSheet() : null;
    if (pageSheet) {
      pageSheet.replaceSync(`
      html {
        background: var(--ohm-reader-paper) !important;
        color-scheme: var(--ohm-reader-scheme) !important;
      }
      @media print {
        html {
          --ohm-reader-root-overflow: visible !important;
          --ohm-reader-paper: white !important;
          --ohm-reader-scheme: light !important;
        }
        html > body[inert] { display: none !important; }
        #${hostIdentifier} {
          --ohm-reader-position: static !important;
          --ohm-reader-overflow: visible !important;
          --ohm-reader-containment: none !important;
        }
      }`);
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, pageSheet];
    }
    savedPageState = {
      root,
      pageSheet,
      overflowX: root.style.getPropertyValue("overflow-x"),
      overflowXPriority: root.style.getPropertyPriority("overflow-x"),
      overflowY: root.style.getPropertyValue("overflow-y"),
      overflowYPriority: root.style.getPropertyPriority("overflow-y"),
      body,
      bodyHadAriaHidden: body.hasAttribute("aria-hidden"),
      bodyAriaHidden: body.getAttribute("aria-hidden"),
      bodyInert: body.inert
    };
    body.setAttribute("aria-hidden", "true");
    body.inert = true;
    const overflow = printLayout ? "var(--ohm-reader-root-overflow, hidden)" : "hidden";
    root.style.setProperty("overflow-x", overflow, "important");
    root.style.setProperty("overflow-y", overflow, "important");
    root.appendChild(host);
    applyStyle(requested);
    host.scrollTop = 0;
    // Takes the keyboard, so Space, the arrows and Page Down scroll the article right away.
    host.tabIndex = -1;
    host.focus({ preventScroll: true });
    if (!matchMedia("(prefers-reduced-motion: reduce)").matches) {
      host.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 150, easing: "ease-out" });
    }
    addEventListener("pagehide", deactivate, { once: true });
    return true;
  };

  const deactivate = () => {
    removeEventListener("pagehide", deactivate);
    host?.remove();
    host = null;
    shadow = null;
    surface = null;
    articleRoot = null;
    const previous = savedPageState;
    if (!previous) return true;
    savedPageState = null;

    if (previous.pageSheet) {
      document.adoptedStyleSheets = document.adoptedStyleSheets.filter((sheet) => sheet !== previous.pageSheet);
    }

    previous.root.style.removeProperty("--ohm-reader-paper");
    previous.root.style.removeProperty("--ohm-reader-scheme");
    restoreOverflow(previous.root.style, "overflow-x", previous.overflowX, previous.overflowXPriority);
    restoreOverflow(previous.root.style, "overflow-y", previous.overflowY, previous.overflowYPriority);
    if (previous.bodyHadAriaHidden) {
      previous.body.setAttribute("aria-hidden", previous.bodyAriaHidden || "");
    } else {
      previous.body.removeAttribute("aria-hidden");
    }
    previous.body.inert = previous.bodyInert;
    return true;
  };

  const snapshot = () => ({
    isActive: Boolean(host?.isConnected && articleRoot),
    title: shadow?.querySelector("h1")?.textContent || "",
    text: articleRoot?.textContent?.replace(/\s+/g, " ").trim() || "",
    unsafeElementCount: articleRoot?.querySelectorAll(
      "script, style, iframe, frame, object, embed, form, input, textarea, " +
      "select, button, video, audio, canvas, svg, [onclick], [onload]"
    ).length || 0
  });

  return { document, availability, activate, applyStyle, deactivate, snapshot };
};

let bridge = globalThis.__ohmReaderModeBridge;
if (!bridge || bridge.document !== document) {
  globalThis.__ohmReaderModeBridge = makeBridge();
}
const current = globalThis.__ohmReaderModeBridge;
const requestedStyle = typeof readerModeStyle !== "undefined" ? readerModeStyle : null;
switch (action) {
  case "availability": return current.availability();
  case "activate": return current.activate(requestedStyle);
  case "style": return current.applyStyle(requestedStyle);
  case "deactivate": return current.deactivate();
  case "snapshot": return current.snapshot();
  default: return null;
}
