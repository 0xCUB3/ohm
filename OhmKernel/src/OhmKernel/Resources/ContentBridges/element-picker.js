(() => {
  "use strict";
  globalThis.__ohmCosmetics?.installPicker(({ post, hide, attribute, tagOf, carriers }) => {
    // What the person hid in this document, by the selector of its rule. It
    // stays apart from the lists' styles, which nothing takes back, so
    // undoing one shows it again at once. The rule itself is the app's to
    // keep, and hides the element from the next document on.
    const hidden = new Map();
    let hiddenSheet = null;
    const still = () => matchMedia("(prefers-reduced-motion: reduce)").matches;
    const gone = { opacity: 0, filter: "blur(10px)", transform: "scale(0.97)" };
    const there = { opacity: 1, filter: "blur(0)", transform: "scale(1)" };

    function fade(element, from, to) {
      return element.animate(still() ? [{ opacity: from.opacity }, { opacity: to.opacity }] : [from, to],
        { duration: still() ? 150 : 320, easing: "ease-out", fill: "forwards" });
    }

    // Puts the sheet back if the page dropped it, turned it off or emptied it.
    function keepHidden() {
      try {
        hiddenSheet ??= new CSSStyleSheet();
        if (hiddenSheet.disabled) hiddenSheet.disabled = false;
        const settled = [...hidden].filter(([, entry]) => entry.settled).map(([selector]) => selector);
        if (hiddenSheet.cssRules.length !== settled.length || hiddenSheet.holds !== settled.join()) {
          hiddenSheet.replaceSync(settled.map((selector) => selector + "{display:none!important}").join("\n"));
          hiddenSheet.holds = settled.join();
        }
        if (!document.adoptedStyleSheets.includes(hiddenSheet)) {
          document.adoptedStyleSheets = [...document.adoptedStyleSheets, hiddenSheet];
        }
      } catch (_) {}
    }

    // What `selector` matches dissolves, then stays hidden.
    function conceal(selector) {
      const entry = { settled: false, inline: [], fades: [] };
      hidden.set(selector, entry);
      const targets = matching(selector);
      const settle = () => {
        if (entry.settled || hidden.get(selector) !== entry) return;
        entry.settled = true;
        for (const element of targets) {
          entry.inline.push([element, element.style.getPropertyValue("display"), element.style.getPropertyPriority("display")]);
          hide(element);
        }
        for (const fade of entry.fades) fade.cancel();
        keepHidden();
      };
      for (const element of targets) { try { entry.fades.push(fade(element, there, gone)); } catch (_) {} }
      Promise.all(entry.fades.map((fade) => fade.finished)).then(settle, settle);
      // A page that draws no frames for a while, busy or out of sight, never
      // ends its fades.
      setTimeout(settle, 500);
    }

    // Shows what `selector` matches again. Answers whether it shows now,
    // which it cannot while a style this document loaded with still hides
    // it; the app then loads the page again.
    const reveal = (selector) => {
      const entry = hidden.get(selector);
      hidden.delete(selector);
      if (entry) {
        for (const fade of entry.fades) fade.cancel();
        for (const [element, value, priority] of entry.inline) {
          try { element.style.setProperty("display", value, priority); } catch (_) {}
        }
        keepHidden();
      }
      const targets = matching(selector);
      if (targets.some((element) => getComputedStyle(element).display === "none")) return false;
      for (const element of targets) {
        try { fade(element, gone, there).finished.then((shown) => shown.cancel(), () => {}); } catch (_) {}
      }
      return true;
    };

    // What each of `selectors` hides here, for the app to name it: what kind
    // of thing it is and the words it shows, or null for one not in this
    // document.
    const things = { IMG: "image", PICTURE: "image", SVG: "image", CANVAS: "image", VIDEO: "video", AUDIO: "video",
      IFRAME: "frame", EMBED: "frame", OBJECT: "frame", BUTTON: "button", A: "link", FORM: "form", NAV: "menu",
      HEADER: "header", FOOTER: "footer", ASIDE: "sidebar", DIALOG: "dialog" };
    const maximumWords = 80;

    function wordsOf(element) {
      const named = (from) => ["aria-label", "alt", "title"].map((name) => attribute.call(from, name)?.trim()).find(Boolean);
      const own = named(element);
      if (own) return own;
      const texts = document.createTreeWalker(element, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, (node) =>
        node.nodeType === 1 && carriers.has(tagOf.call(node)) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT);
      let words = "";
      while (words.length < maximumWords && texts.nextNode()) {
        if (texts.currentNode.nodeType === 3) words = (words + " " + texts.currentNode.data).replace(/\s+/g, " ").trim();
      }
      if (words) return words;
      for (const inner of element.querySelectorAll("[aria-label],[alt],[title]")) {
        const name = named(inner);
        if (name) return name;
      }
      const frame = element.matches("iframe") ? element : element.querySelector("iframe");
      try { return frame ? new URL(frame.src).hostname : ""; } catch (_) { return ""; }
    }

    const describe = (selectors) => JSON.stringify(selectors.map((selector) => {
      const element = matching(selector)[0];
      if (!element) return null;
      let only = element;
      while (!things[tagOf.call(only).toUpperCase()] && only.children.length === 1) only = only.firstElementChild;
      return { kind: things[tagOf.call(element).toUpperCase()] ?? things[tagOf.call(only).toUpperCase()] ?? "section",
        words: wordsOf(element).slice(0, maximumWords) };
    }));

    // The element picker, in the top document alone. A click hides the item
    // under the pointer at once. Pressing and dragging away from it takes in
    // the blocks around it, one after the other, dragging back lets them go,
    // and letting go hides what is outlined. Each hide can be undone and
    // redone; the app's own bar shows the buttons, and the app keeps the
    // rules. A pane over the page, in a closed shadow root, takes the
    // person's input, so nothing in the page selects, drags or follows a link.
    // The longest selector the core keeps in a rule.
    const maximumSelector = 1024;
    let picker = null;

    function stableName(value) {
      return value.length <= 40 && !/\d{3,}/.test(value) && !/^(css|sc|jsx|emotion|svelte)-/.test(value);
    }

    // The element's id, or its tag and up to three classes, numbered
    // among its kind when a sibling shares them.
    function selectorPart(element) {
      if (element.id && stableName(element.id)) return "#" + CSS.escape(element.id);
      const classes = [...element.classList].filter(stableName).slice(0, 3)
        .map((value) => "." + CSS.escape(value)).join("");
      let part = element.localName + classes;
      const parent = element.parentElement;
      if (parent) {
        const alike = [...parent.children].filter((child) => {
          try { return child.matches(part); } catch (_) { return false; }
        });
        if (alike.length > 1) {
          const same = [...parent.children].filter((child) => child.localName === element.localName);
          part += ":nth-of-type(" + (same.indexOf(element) + 1) + ")";
        }
      }
      return part;
    }

    function matching(selector) {
      try { return [...document.querySelectorAll(selector)]; } catch (_) { return []; }
    }

    // The element's unique id, or its tag and place among its parent's
    // children.
    function anchoredPart(element) {
      if (element.id && stableName(element.id) && matching("#" + CSS.escape(element.id)).length === 1) {
        return "#" + CSS.escape(element.id);
      }
      const parent = element.parentElement;
      return element.localName + (parent ? ":nth-child(" + ([...parent.children].indexOf(element) + 1) + ")" : "");
    }

    // The shortest chain of `partOf` parts, up to `limit`, that matches
    // the element alone, or null.
    function chainFor(element, partOf, limit) {
      const parts = [];
      for (let node = element; node && node.nodeType === 1 && parts.length < limit; node = node.parentElement) {
        if (node === document.documentElement) break;
        parts.unshift(node === document.body ? "body" : partOf(node));
        const chain = parts.join(" > "), found = matching(chain);
        if (found.length === 1 && found[0] === element) return chain;
        if (node === document.body) break;
      }
      return null;
    }

    // A selector that matches the element alone and that a rule can
    // hold: its names where they are unique, otherwise its place in
    // the page. Nothing else is blocked, since the rule hides every
    // element its selector matches on the site.
    function selectorFor(element) {
      if (element === document.body || element === document.documentElement) return null;
      const chain = chainFor(element, selectorPart, 6) ?? chainFor(element, anchoredPart, 40);
      return chain && chain.length <= maximumSelector ? chain : null;
    }

    // The element under the pointer that the picker offers: the first,
    // from the innermost, big enough to be an item rather than a word,
    // short of the page itself unless it floats over the page, as a
    // pop-up does.
    function itemAt(x, y, host) {
      let element = document.elementFromPoint(x, y);
      if (!element || element === host) return null;
      for (let node = element; node && node !== document.body && node !== document.documentElement;
           node = node.parentElement) {
        const box = node.getBoundingClientRect();
        const style = getComputedStyle(node);
        const floats = style.position === "fixed" || style.position === "sticky";
        if (!floats && isPage(node)) return element === node ? null : element;
        if (style.display !== "inline" && box.width >= 48 && box.height >= 28) return node;
      }
      return element === document.body || element === document.documentElement ? null : element;
    }

    function make(className) {
      const element = document.createElement("div");
      element.className = className;
      return element;
    }

    // Whether hiding `element` would take the page's own content along: the
    // main part of the page or what holds it, most of the window, or most of
    // the page's `words`, when given how many it has.
    function isPage(element, words = Infinity) {
      if (element.matches("main,[role=main]") || element.querySelector("main,[role=main]")) return true;
      const box = element.getBoundingClientRect();
      const wide = Math.min(box.right, innerWidth) - Math.max(box.left, 0);
      const high = Math.min(box.bottom, innerHeight) - Math.max(box.top, 0);
      return Math.max(wide, 0) * Math.max(high, 0) > innerWidth * innerHeight * 0.85
        || element.textContent.length > words / 2;
    }

    // `element` and the blocks around it that a drag takes in: each clearly
    // bigger than the one before, up to the page's own content. What floats
    // over the page, as a pop-up does, may cover it all.
    function blocksAround(element) {
      const blocks = [element], words = document.body.textContent.length;
      const area = (box) => box.width * box.height;
      let size = area(element.getBoundingClientRect()), overlay = null;
      for (let node = element; node && node !== document.body; node = node.parentElement) {
        if (/^(fixed|sticky)$/.test(getComputedStyle(node).position)) overlay = node;
      }
      for (let node = element.parentElement; node && node !== document.body && node !== document.documentElement;
           node = node.parentElement) {
        if (!overlay?.contains(node) && isPage(node, words)) break;
        const bigger = area(node.getBoundingClientRect());
        if (bigger < size * 1.1 || !selectorFor(node)) continue;
        size = bigger;
        blocks.push(node);
      }
      return blocks;
    }

    // How far the pointer moves before a press is a drag, how far each block
    // around takes, and how far back it goes before letting one go. A finger
    // that holds still this long drags; one that moves sooner scrolls.
    const drag = { start: 10, step: 44, slack: 8, hold: 250 };

    const pick = (options, contextTarget) => {
      if (picker || !document.documentElement || !options) return false;
      const host = document.createElement("ohm-element-picker");
      host.style.cssText = "all:initial;position:fixed;inset:0;z-index:2147483647;cursor:crosshair;";
      const root = host.attachShadow({ mode: "closed" });
      try {
        const style = new CSSStyleSheet();
        style.replaceSync(":host{all:initial}" +
          ".mark{position:fixed;box-sizing:border-box;border:2px solid " + options.accent + ";border-radius:6px;" +
          "background:color-mix(in srgb," + options.accent + " 12%,transparent);pointer-events:none;" +
          "transition:left .12s,top .12s,width .12s,height .12s}" +
          "@media (prefers-reduced-motion:reduce){.mark{transition:none}}");
        root.adoptedStyleSheets = [style];
      } catch (_) {}
      const mark = make("mark");

      // The selectors hidden since the picker started, and those undone.
      const zapped = [], undone = [];
      let marked = null, press = null, frame = 0;

      // Reads what lies under the pane.
      function under(read) {
        host.style.setProperty("pointer-events", "none");
        try { return read(); } finally { host.style.removeProperty("pointer-events"); }
      }

      function draw() {
        frame = 0;
        if (!marked?.isConnected) { mark.remove(); return; }
        const box = marked.getBoundingClientRect();
        mark.style.left = box.left - 2 + "px";
        mark.style.top = box.top - 2 + "px";
        mark.style.width = box.width + 4 + "px";
        mark.style.height = box.height + 4 + "px";
        if (!mark.isConnected) root.append(mark);
      }
      const redraw = () => { if (!frame) frame = requestAnimationFrame(draw); };
      function outline(element) {
        if (element === marked) return;
        marked = element;
        redraw();
      }

      // The bar the app shows follows what can be undone and redone.
      function report() {
        post({ url: location.href, picker: { active: true, hidden: zapped.length, canRedo: undone.length > 0 } });
      }

      function zap(element) {
        const selector = element?.isConnected ? selectorFor(element) : null;
        outline(null);
        if (!selector) return;
        zapped.push(selector);
        undone.length = 0;
        conceal(selector);
        post({ url: location.href, block: selector });
        report();
      }

      // Only the person's own input picks: an event the page makes up passes
      // through as if the picker were not there.
      function swallow(event) {
        if (!event.isTrusted) return;
        event.preventDefault();
        event.stopImmediatePropagation();
      }

      function drop() {
        clearTimeout(press?.holding);
        press = null;
        outline(null);
      }

      // Takes in as many blocks as the pointer went away from where the
      // press began.
      function stretch(x, y) {
        press.at = { x, y };
        const away = Math.hypot(x - press.x, y - press.y);
        if (away >= drag.start) press.blocks ??= blocksAround(press.blocks0);
        if (!press.blocks) return;
        const edge = (level) => drag.start + (level - 1) * drag.step;
        while (press.level < press.blocks.length - 1 && away >= edge(press.level + 1)) press.level++;
        while (press.level > 0 && away < edge(press.level) - drag.slack) press.level--;
        outline(press.blocks[press.level]);
      }

      const listeners = {
        pointerdown: (event) => {
          if (!event.isTrusted) return;
          swallow(event);
          if (event.button !== 0 || !event.isPrimary) return;
          const item = under(() => itemAt(event.clientX, event.clientY, host));
          if (!item) return;
          const touch = event.pointerType === "touch";
          press = { id: event.pointerId, x: event.clientX, y: event.clientY, at: null, blocks0: item, blocks: null, level: 0,
            held: !touch, holding: 0 };
          if (touch) press.holding = setTimeout(() => { if (press) { press.held = true; outline(item); } }, drag.hold);
          else outline(item);
          try { host.setPointerCapture(event.pointerId); } catch (_) {}
        },
        pointermove: (event) => {
          if (!event.isTrusted) return;
          event.stopImmediatePropagation();
          if (press?.id === event.pointerId) {
            if (press.held) stretch(event.clientX, event.clientY);
            else if (Math.hypot(event.clientX - press.x, event.clientY - press.y) >= drag.start) drop();
          } else if (!press && event.pointerType === "mouse") {
            outline(under(() => itemAt(event.clientX, event.clientY, host)));
          }
        },
        pointerup: (event) => {
          if (!event.isTrusted) return;
          swallow(event);
          if (press?.id !== event.pointerId) return;
          const element = press.blocks?.[press.level] ?? press.blocks0;
          drop();
          zap(element);
        },
        pointercancel: (event) => { if (event.isTrusted && press?.id === event.pointerId) drop(); },
        touchmove: (event) => { if (event.isTrusted && press?.held) swallow(event); },
        mousedown: swallow, mouseup: swallow, click: swallow, auxclick: swallow, dblclick: swallow, contextmenu: swallow,
        selectstart: swallow, dragstart: swallow,
        // The pane keeps the wheel from what scrolls inside the page.
        wheel: (event) => {
          if (!event.isTrusted || event.ctrlKey) return;
          let node = under(() => document.elementFromPoint(event.clientX, event.clientY));
          for (; node && node !== document.body && node !== document.documentElement; node = node.parentElement) {
            const style = getComputedStyle(node), before = [node.scrollLeft, node.scrollTop];
            if (!/auto|scroll/.test(style.overflowX + style.overflowY)) continue;
            node.scrollBy({ left: event.deltaX, top: event.deltaY, behavior: "instant" });
            if (node.scrollLeft !== before[0] || node.scrollTop !== before[1]) { swallow(event); return; }
          }
        },
        keydown: (event) => {
          if (!event.isTrusted) return;
          const undoes = (event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "z";
          if (event.key === "Escape") { swallow(event); commands.escape(); }
          else if (undoes) { swallow(event); if (event.shiftKey) commands.redo(); else commands.undo(); }
        },
        scroll: redraw, resize: redraw,
      };

      function close() {
        if (picker === null) return;
        globalThis.navigation?.removeEventListener("currententrychange", close);
        for (const [name, listener] of Object.entries(listeners)) removeEventListener(name, listener, true);
        drop();
        cancelAnimationFrame(frame);
        host.remove();
        picker = null;
        post({ url: location.href, picker: { active: false } });
      }

      function takeBack() {
        const selector = zapped.pop();
        if (!selector) return null;
        reveal(selector);
        post({ url: location.href, unblock: selector });
        return selector;
      }

      const commands = {
        undo() {
          const selector = takeBack();
          if (selector) { undone.push(selector); report(); }
        },
        redo() {
          const selector = undone.pop();
          if (!selector) return;
          zapped.push(selector);
          conceal(selector);
          post({ url: location.href, block: selector });
          report();
        },
        // Goes back to the item the drag began on, then lets it go, then stops.
        escape() {
          if (!press) { close(); return; }
          if (press.level === 0) { drop(); return; }
          Object.assign(press, press.at, { level: 0 });
          outline(press.blocks0);
        },
        // Takes back all that was hidden since the picker started.
        cancel() {
          while (takeBack());
          close();
        },
        // The app could not keep what `selector` hides, or the newest hide
        // when it names none, so it shows again. More may be hidden since.
        refuse(selector = zapped.at(-1)) {
          const at = zapped.lastIndexOf(selector);
          if (at < 0) return;
          zapped.splice(at, 1);
          reveal(selector);
          report();
        },
        done: close,
      };

      // The page leaving, into the back-forward cache or to another
      // entry of its history, ends the pick: what it outlined is gone.
      const ends = { pagehide: close, popstate: close, hashchange: close };
      Object.assign(listeners, ends);
      globalThis.navigation?.addEventListener("currententrychange", close);
      for (const [name, listener] of Object.entries(listeners)) {
        addEventListener(name, listener, { capture: true, passive: false });
      }
      document.documentElement.append(host);
      picker = { command: (name, selector) => commands[name]?.(selector) };
      // From the context menu, the item right-clicked is outlined first.
      if (options.fromContextMenu && contextTarget?.isConnected && contextTarget !== document.body
        && contextTarget !== document.documentElement) outline(contextTarget);
      report();
      return true;
    };

    const command = (name, selector) => { picker?.command(name, selector ?? undefined); };

    return {
      pick, command, reveal, describe,
      restoreHidden() { if (hidden.size) keepHidden(); },
    };
  });
})();
