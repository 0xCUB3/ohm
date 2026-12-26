(() => {
  "use strict";
  if (globalThis.__ohmCosmetics) return;
  const handler = globalThis.webkit?.messageHandlers?.ohmCosmetics;
  if (!handler || !/^https?:$/.test(location.protocol)) return;

  const maximumNames = 4000, maximumResources = 400, maximumSeen = 20000;
  // The survey looks at what appears a few milliseconds at a time, and
  // slows down on a page that keeps asking without anything to hide:
  // this many asks about names in a row, with nothing hidden for this
  // long. It looks sooner and gathers its asks for less time while the
  // page brings things to hide.
  const sliceBudget = 4, maximumFruitless = 16, fruitlessAfter = 12000;
  const fastSlowedFruitless = 32;
  const prompt = { look: 100, gather: 60 }, slowed = { look: 1000, gather: 500 };
  // Backoff between consecutive trailing sweeps that collapse nothing, and
  // how long mutations must settle before scanning all text nodes.
  const sweepBackoff = [2000, 8000, 30000];
  const textSweepQuietMs = 1000;
  // A page that changes this much of its document within this long, as
  // a script rebuilding a list does, is no longer recorded: the whole
  // document is looked at again after a rest. What it added and took
  // away meanwhile is never looked at. A page changing a little at a
  // time, such as a ticking clock, is looked at as promptly as ever.
  const burstLimit = { records: 8, within: 250 };
  // The sweep a changing page keeps asking for runs this long after the
  // first ask at the latest.
  const maximumSweepWait = 2000;
  // The fewest records the survey lets go for a look at the whole
  // document.
  const minimumResurvey = 2000;
  // How long the observer rests once a page outran it, doubling while
  // the page keeps doing so: the engine recording every change of a page
  // that rebuilds its document over and over costs the page more than
  // looking at the whole document now and then. A page that has stayed
  // calm this long starts again from the shortest rest.
  const rest = { first: 1500, limit: 8000, calm: 8000 };
  const watched = { childList: true, subtree: true, attributes: true, attributeFilter: ["class", "id", "src", "data"] };
  const childListOnly = { childList: true, subtree: true };
  // Elements that never carry anything the lists hide.
  const quiet = new Set(["SCRIPT", "STYLE", "LINK", "META", "NOSCRIPT", "TEMPLATE", "BR", "HEAD", "TITLE", "BASE"]);
  const kinds = { IFRAME: "frame", FRAME: "frame", IMG: "image", EMBED: "object", OBJECT: "object" };
  const loading = "iframe,frame,img,embed,object";
  // What the survey lists: looking at an element that names nothing and loads
  // nothing would only build an object for it.
  const telling = "[class],[id]," + loading;
  const seenClasses = new Set(), seenIds = new Set(), seenResources = new Set(), collapsed = new Set();
  const seenStyle = new Set(), seenProcedural = new Set();
  const pending = { classes: [], ids: [], resources: [] };
  const procedural = [];
  const isTop = globalThis.top === globalThis;
  const sameOriginSubframe = (() => {
    if (isTop) return false;
    try { return globalThis.top.location.origin === location.origin; } catch (_) { return false; }
  })();
  let stopped = false, first = true, blocking = false, surveying = false;
  let initialSurveyDone = false, matchedAny = false, currentWatch = watched;
  // Until when the page opens: what it shows first is asked about at once, so
  // it is hidden before it is seen, and later names are gathered for a moment.
  const openingTime = 1000;
  let openUntil = 0;
  let sendTimer = 0, proceduralTimer = 0, sweepTimer = 0, freshTimer = 0, sheet = null, observer = null, inserted = 0;
  // Whether the survey looked at an element, saw one or text removed,
  // or saw an ad label arrive since it last asked for a sweep.
  let sweepDue = false;
  // The first ask goes again if no answer comes, soon at first and then
  // less often, until the app answers or the document stops: the app
  // answers nothing while the filter still compiles, as on a cold start,
  // or while the device waits for its first lists, and neither a slow
  // compile nor a slow download leaves the document unfiltered.
  const firstRetryDelays = [250, 500, 1000, 2000, 4000, 8000];
  let firstRetry = 0, firstAsks = 0, pendingRetry = 0, pendingRetries = 0;
  // What the survey still has to look at: the observer's batches of
  // records, the subtrees that appeared, the elements of the current
  // one, and the elements whose names or sources changed.
  let batches = [], batchHead = 0, recordHead = 0, roots = [], listed = null, listedHead = 0;
  // How far the survey got through the current record's added and
  // removed nodes, and whether text other than an ad label arrived.
  let nodeHead = 0, removedHead = 0, textArrived = false;
  const changed = new Set();
  // Asks about names since something was last hidden, and when that was.
  let fruitless = 0, lastHidden = performance.now();
  // The survey's next turn: an idle callback, a frame or a timer.
  let turn = 0, turnKind = "", fallbackTurn = 0;
  // When the latest burst of changes started, and how many records it
  // brought so far.
  let burstStart = -Infinity, burst = 0;
  // The records waiting, the elements the document held when last
  // looked at whole, and whether the survey looks at it whole again.
  let queued = 0, documentSize = 0, resurvey = false;
  // How long the observer rests now, when it watches again, and when
  // a page last outran it.
  let restFor = 0, resumeAt = 0, lastOutrun = -Infinity;
  // When the sweep is due, when its timer fires and when it was first
  // asked for; whether only the survey asked for it, and whether it is
  // already waiting for the page to be idle.
  let sweepAt = 0, sweepArmedAt = 0, sweepFirstAsk = 0, sweepTrailing = false, sweepQueued = false;
  let emptySweeps = 0, loaded = document.readyState === "complete", pendingTextSweep = true;
  let lastMutationAt = 0;
  const idle = globalThis.requestIdleCallback?.bind(globalThis) ?? null;
  // An element is read through the prototypes: a page's named form
  // controls shadow a form's own properties, so a form holding an
  // input named "id" or "getAttribute" would answer with the input.
  const attribute = Element.prototype.getAttribute;
  const tagOf = Object.getOwnPropertyDescriptor(Element.prototype, "tagName").get;
  const parentOf = Object.getOwnPropertyDescriptor(Node.prototype, "parentElement").get;
  const connected = Object.getOwnPropertyDescriptor(Node.prototype, "isConnected").get;
  // A subtree's elements are listed once and looked at a slice at a
  // time. A walk through the live tree would lose its place when the
  // page replaced part of it between two slices.
  const selectAll = Element.prototype.querySelectorAll;
  const styleRules = [];
  // Chromium's renderer gives this world alone a way to add user style
  // sheets; WebKit has none.
  const userSheet = globalThis.__ohmUserSheet ?? null;
  let scratch = null;

  const post = (message) => { try { handler.postMessage(message); } catch (_) {} };
  const hide = (element) => { try { element.style.setProperty("display", "none", "important"); } catch (_) {} };

  function sourceOf(element) {
    const value = tagOf.call(element) === "OBJECT" ? element.data : (element.currentSrc || element.src);
    return typeof value === "string" && /^https?:/.test(value) ? value : null;
  }

  function note(element) {
    const tag = tagOf.call(element);
    if (quiet.has(tag)) return;
    const needNames = seenClasses.size + seenIds.size < maximumSeen;
    const names = needNames || !sweepDue ? attribute.call(element, "class") : null;
    const id = needNames || !sweepDue ? attribute.call(element, "id") : null;
    if (!sweepDue && ((id && slotWordPattern.test(id)) || (names && slotWordPattern.test(names)))) {
      sweepDue = true;
    }
    if (needNames) {
      // The attribute's text, which costs less to read than the class list.
      if (names) {
        for (const name of names.split(/\s+/)) {
          if (name && !seenClasses.has(name)) { seenClasses.add(name); pending.classes.push(name); }
        }
      }
      if (id && !seenIds.has(id)) { seenIds.add(id); pending.ids.push(id); }
    }
    const kind = kinds[tag];
    const url = kind ? sourceOf(element) : null;
    if (!url) return;
    if (collapsed.has(url)) { hide(element); sawHidden(); sweepDue = true; return; }
    if (!seenResources.has(kind + " " + url) && seenResources.size < maximumSeen) {
      seenResources.add(kind + " " + url);
      pending.resources.push({ kind, url });
    }
  }

  // An element the page made odd enough to throw is passed over.
  function look(element) {
    try { note(element); } catch (_) {}
  }

  function sawHidden() {
    matchedAny = true;
    fruitless = 0;
    emptySweeps = 0;
    lastHidden = performance.now();
    if (observer && !stopped) {
      if (resurvey && !lastOutrunIsRecent()) {
        resurvey = false;
        queued = 0;
        currentWatch = watched;
        observer.observe(document, currentWatch);
        // Nothing recorded what changed while the observer waited.
        const root = document.documentElement;
        if (root) roots.push(root);
      } else if (currentWatch !== watched) {
        observeDocument();
      }
    }
  }

  function lastOutrunIsRecent() {
    return lastOutrun !== -Infinity && performance.now() < resumeAt;
  }

  function watchOptions() {
    return sameOriginSubframe && !matchedAny && fruitless >= maximumFruitless ? childListOnly : watched;
  }

  function observeDocument() {
    if (!observer || resurvey || stopped) return;
    const next = watchOptions();
    if (currentWatch === next) return;
    currentWatch = next;
    observer.observe(document, currentWatch);
  }

  function pace() {
    return fruitless >= fastSlowedFruitless
      || (fruitless >= maximumFruitless && performance.now() - lastHidden > fruitlessAfter) ? slowed : prompt;
  }

  function sweepDelay() {
    if (emptySweeps > 0) return sweepBackoff[Math.min(emptySweeps - 1, sweepBackoff.length - 1)];
    return pace() === slowed ? 2000 : 500;
  }

  // The survey. The page's own work comes first: the observer only
  // queues what changed, and the elements are looked at once the page
  // is idle, a few milliseconds at a time, so a page that changes its
  // document never waits for the survey. Where the engine has no idle
  // callbacks, the survey runs just after the next frame: a frame
  // callback of a frame's document runs in the middle of the frame,
  // after the top document's, which may still be working on it. A page
  // that has slowed down is looked at a while later, and one that
  // outran the observer once its rest is over.
  function wake() {
    if (turn || !surveying) return;
    const resting = resurvey && !listed && !roots.length && batchHead >= batches.length && !changed.size
      ? resumeAt - performance.now() : 0;
    if (resting > 0) {
      turnKind = "timer";
      turn = setTimeout(() => { turn = 0; begin(); }, resting);
    } else if (pace() === slowed) {
      turnKind = "timer";
      turn = setTimeout(() => { turn = 0; begin(); }, slowed.look);
    } else {
      begin();
    }
  }

  function begin() {
    if (!surveying) return;
    if (idle) {
      turnKind = "idle";
      turn = idle(survey, { timeout: prompt.look });
    } else if (document.visibilityState === "hidden") {
      turnKind = "timer";
      turn = setTimeout(survey, 200);
    } else if (isTop && performance.now() < openUntil) {
      turnKind = "timer";
      turn = setTimeout(survey, 50);
    } else {
      turnKind = "timer";
      turn = setTimeout(survey, prompt.look);
    }
  }

  function cancelWake() {
    if (turnKind === "idle") cancelIdleCallback(turn);
    else if (turnKind === "frame") cancelAnimationFrame(turn);
    else clearTimeout(turn);
    clearTimeout(fallbackTurn);
    turn = 0;
    fallbackTurn = 0;
  }

  // Runs `task` when the page is idle, or at once where the engine
  // has no idle callbacks.
  function whenIdle(task, wait) {
    if (idle) idle(task, { timeout: wait }); else task();
  }

  function survey(deadline) {
    cancelWake();
    if (!surveying) return;
    const spare = deadline && !deadline.didTimeout ? deadline.timeRemaining() : sliceBudget;
    const end = performance.now() + Math.max(1, Math.min(sliceBudget, spare));
    const late = () => performance.now() >= end;
    let count = 0;
    if (resurvey && performance.now() >= resumeAt) {
      resurvey = false;
      queued = 0;
      currentWatch = watchOptions();
      observer.observe(document, currentWatch);
      const root = document.documentElement;
      if (root) { look(root); roots.push(root); }
    }
    slice: while (true) {
      if (listed) {
        if (listedHead < listed.length) {
          // An element the page removed meanwhile is passed over; put
          // back, it comes again as a record.
          const element = listed[listedHead++];
          try { if (connected.call(element)) look(element); } catch (_) {}
          if (++count % 32 === 0 && late()) break;
          continue;
        }
        listed = null;
        listedHead = 0;
      }
      if (roots.length) {
        const root = roots.pop();
        try { listed = selectAll.call(root, telling); } catch (_) {}
        if (listed && root === document.documentElement) documentSize = listed.length;
      } else if (batchHead < batches.length) {
        const batch = batches[batchHead];
        if (!take(batch[recordHead], end)) break;
        nodeHead = 0; removedHead = 0; textArrived = false;
        queued--;
        if (++recordHead >= batch.length) { batchHead++; recordHead = 0; }
      } else if (changed.size) {
        for (const element of changed) {
          changed.delete(element);
          try { if (element.isConnected) look(element); } catch (_) {}
          if (++count % 32 === 0 && late()) break slice;
        }
      } else {
        break;
      }
      if (late()) break;
    }
    if (batchHead === batches.length) { batches = []; batchHead = 0; recordHead = 0; queued = 0; }
    if (pending.classes.length || pending.ids.length || pending.resources.length) schedule();
    if (procedural.length) rerunProcedural();
    // Only a turn that saw an ad-slot candidate, a removed carrier or
    // slot child, or an ad label may have left a slot empty.
    if (sweepDue) { sweepDue = false; scheduleSweep(sweepDelay(), true); }
    adopt();
    if (listed || roots.length || batchHead < batches.length || changed.size || resurvey) wake();
  }

  // One of the observer's records: an element that appeared is looked
  // at, and its subtree walked; an element whose names or source
  // changed is looked at again. Nothing in or of a quiet element, such
  // as a script's text or id, is. A slot may be left empty by an
  // element that went, by text that went without any in its place, or
  // by an ad label that arrived; text replaced in place, such as a
  // ticking clock's, never is. A record that adds or removes many
  // nodes is taken a slice at a time; answers whether it is done.
  function take(record, end) {
    try {
      const target = record.target;
      if (target.nodeType === 1 && quiet.has(tagOf.call(target))) return true;
      if (record.type !== "childList") {
        if (target.nodeType === 1) changed.add(target);
        return true;
      }
      const added = record.addedNodes, removed = record.removedNodes;
      while (nodeHead < added.length) {
        const node = added[nodeHead++];
        try {
          if (node.nodeType === 1) {
            if (node.isConnected && !quiet.has(tagOf.call(node))) {
              look(node);
              if (node.firstElementChild) roots.push(node);
            }
          } else if (node.nodeType === 3) {
            if (node.data.length <= 120) {
              const text = node.data.trim();
              if (text) { if (adLabel.test(text)) { sweepDue = true; pendingTextSweep = true; } else textArrived = true; }
            } else {
              textArrived = true;
            }
          }
        } catch (_) {}
        if (nodeHead % 32 === 0 && performance.now() >= end) return false;
      }
      // Once a sweep is due, what went no longer matters.
      if (!sweepDue && removed.length && target.nodeType === 1 && insideSlot(target)) sweepDue = true;
      while (!sweepDue && removedHead < removed.length) {
        const node = removed[removedHead++];
        try {
          if (node.nodeType === 1) {
            const tag = tagOf.call(node);
            if (kinds[tag] || namedAsSlot(node)) sweepDue = true;
          }
        } catch (_) {}
        if (removedHead % 32 === 0 && performance.now() >= end) return false;
      }
    } catch (_) {}
    return true;
  }

  // The observer keeps each batch of records as it comes and reads
  // none of it: even looking at a node costs this world a wrapper of
  // its own for it, which the survey makes later. What can't wait is
  // done here: WebKit's sheet goes back if the page took it. A collapsed
  // slot that content fills has an observer of its own, which shows it
  // again before the page paints.
  // A burst of records, or more than the document's own size, is let
  // go, and the observer rests, longer each time the page outruns it
  // again, until the survey looks at the whole document again: that
  // costs less than the engine recording, and the survey reading, what
  // a page that rebuilds its document over and over did meanwhile.
  function observed(records) {
    const now = performance.now();
    lastMutationAt = now;
    if (now - burstStart > burstLimit.within) { burstStart = now; burst = 0; }
    burst += records.length;
    queued += records.length;
    if (burst >= burstLimit.records || queued > Math.max(minimumResurvey, documentSize)) {
      observer.disconnect();
      resurvey = true;
      restFor = now - lastOutrun > rest.calm ? rest.first : Math.min(restFor * 2, rest.limit);
      lastOutrun = now;
      resumeAt = now + restFor;
      burstStart = -Infinity;
      batches = []; batchHead = 0; recordHead = 0; nodeHead = 0; removedHead = 0; textArrived = false;
      changed.clear();
    } else {
      batches.push(records);
    }
    if (inserted > 0) adopt();
    if (hasHidden) keepHidden();
    wake();
  }

  // The survey starts once the first answer says the page blocks, from
  // the parsed document as it stands; site-level CSS from the first
  // answer is already applied before DOMContentLoaded, so deferring the
  // observer until parsing finishes avoids recording every parsed node.
  let waitingForDOM = false;
  function beginSurvey() {
    waitingForDOM = false;
    if (surveying || stopped) return;
    surveying = true;
    const root = document.documentElement;
    if (root && !initialSurveyDone) { look(root); roots.push(root); }
    currentWatch = watchOptions();
    observer = new MutationObserver(observed);
    if (sameOriginSubframe && !matchedAny) {
      // Defer attaching the observer in same-origin subframes until either a
      // cosmetic rule matches or the document settles, avoiding MutationRecord
      // overhead during rapid DOM churn while keeping the trailing resurvey.
      resurvey = true;
      resumeAt = performance.now() + rest.first;
    } else {
      observer.observe(document, currentWatch);
    }
    // A page that moves within itself starts afresh; coalesce back-to-back
    // popstate and currententrychange events into one survey.
    const fresh = () => {
      if (freshTimer || stopped) return;
      freshTimer = setTimeout(() => {
        freshTimer = 0;
        if (!stopped) { pendingTextSweep = true; sawHidden(); wake(); }
      }, 50);
    };
    addEventListener("popstate", fresh);
    try { globalThis.navigation?.addEventListener("currententrychange", fresh); } catch (_) {}
    if (isTop) openUntil = performance.now() + openingTime;
    survey();
  }

  function startSurvey() {
    if (surveying || waitingForDOM || stopped) return;
    if (document.readyState === "loading") {
      waitingForDOM = true;
      document.addEventListener("DOMContentLoaded", beginSurvey, { once: true });
      return;
    }
    beginSurvey();
  }

  function schedule() {
    if (sendTimer || stopped) return;
    if (performance.now() < openUntil && fruitless < maximumFruitless) { send(); return; }
    const gather = pace().gather;
    sendTimer = setTimeout(() => whenIdle(send, gather), gather);
  }

  function send() {
    sendTimer = 0;
    if (stopped) return;
    if (!first && !pending.classes.length && !pending.ids.length && !pending.resources.length) return;
    const names = pending.classes.length + pending.ids.length;
    post({
      version: 1, first, retry: first && firstAsks > 0, url: location.href,
      classes: pending.classes.splice(0, maximumNames), ids: pending.ids.splice(0, maximumNames),
      resources: pending.resources.splice(0, maximumResources),
    });
    // Only an ask about names counts toward slowing down: the app
    // answers only an ask that hides something, and most images are
    // never blocked.
    if (!first && names) {
      fruitless++;
      if (sameOriginSubframe && !matchedAny && fruitless === maximumFruitless) observeDocument();
    }
    if (first) {
      clearTimeout(firstRetry);
      const delay = firstRetryDelays[Math.min(firstAsks, firstRetryDelays.length - 1)];
      firstRetry = setTimeout(() => {
        if (!blocking && !stopped) {
          firstAsks++;
          first = true;
          if (initialSurveyDone) {
            initialSurveyDone = false;
            seenClasses.clear();
            seenIds.clear();
            seenResources.clear();
          }
          send();
        }
      }, delay);
    }
    first = false;
    if (pending.classes.length || pending.ids.length || pending.resources.length) schedule();
  }

  // Style rules go into one sheet this world adopts, put back if the
  // page replaces the document's adopted sheets, turns the sheet off
  // or deletes its rules.
  function adopt() {
    try {
      if (!sheet) return;
      if (sheet.disabled) sheet.disabled = false;
      if (sheet.cssRules.length !== inserted) {
        sheet.replaceSync(styleRules.join("\n"));
        inserted = sheet.cssRules.length;
      }
      if (!document.adoptedStyleSheets.includes(sheet)) {
        document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
      }
    } catch (_) {}
  }

  function addStyle(text) {
    let added = false;
    if (userSheet) {
      // Each rule is parsed alone and kept as the browser writes it
      // back, so a malformed one can't swallow the rules after it.
      try {
        scratch ??= new CSSStyleSheet();
        const rules = [];
        for (const rule of text.split("\n")) {
          if (!rule || seenStyle.has(rule)) continue;
          try {
            scratch.insertRule(rule, 0);
            seenStyle.add(rule);
            rules.push(scratch.cssRules[0].cssText);
            scratch.deleteRule(0);
          } catch (_) {}
        }
        if (rules.length) { userSheet.insert(rules.join("\n")); added = true; }
      } catch (_) {}
      return added;
    }
    try {
      sheet ??= new CSSStyleSheet();
      adopt();
      for (const rule of text.split("\n")) {
        if (!rule || seenStyle.has(rule)) continue;
        try {
          sheet.insertRule(rule, sheet.cssRules.length);
          seenStyle.add(rule);
          styleRules.push(rule);
          inserted = sheet.cssRules.length;
          added = true;
        } catch (_) {}
      }
      if (added) adopt();
    } catch (_) {}
    return added;
  }

  // Procedural filters: each is a chain of operators over the
  // document's elements, as the filter lists' extended syntax names
  // them. An operator this bridge does not know matches nothing.
  const pseudoElements = { "matches-css-before": "::before", "matches-css-after": "::after" };

  function tester(argument) {
    const pattern = /^\/(.*)\/([imsu]*)$/.exec(argument);
    if (pattern) {
      const expression = new RegExp(pattern[1], pattern[2]);
      return (value) => expression.test(value);
    }
    return null;
  }

  function relative(elements, argument) {
    const selector = argument.trim();
    const found = new Set();
    for (const element of elements) {
      try {
        if (selector.startsWith(">")) {
          for (const match of element.querySelectorAll(":scope " + selector)) found.add(match);
        } else if (selector.startsWith("+")) {
          const next = element.nextElementSibling;
          if (next?.matches(selector.slice(1).trim())) found.add(next);
        } else if (selector.startsWith("~")) {
          const rest = selector.slice(1).trim();
          for (let next = element.nextElementSibling; next; next = next.nextElementSibling) {
            if (next.matches(rest)) found.add(next);
          }
        } else if (/^\s/.test(argument)) {
          for (const match of element.querySelectorAll(selector)) found.add(match);
        } else if (element.matches(selector)) {
          found.add(element);
        }
      } catch (_) {}
    }
    return [...found];
  }

  function step(operator, elements) {
    const argument = String(operator.arg ?? "");
    const pool = () => elements ?? [...document.querySelectorAll("body *")];
    try {
      switch (operator.type) {
        case "css-selector":
          return elements ? relative(elements, argument) : [...document.querySelectorAll(argument)];
        case "has-text": {
          const test = tester(argument) ?? ((value) => value.includes(argument));
          return pool().filter((element) => test(element.textContent || ""));
        }
        case "has":
          return pool().filter((element) => {
            try { return !!element.querySelector(":scope " + argument.trim()); } catch (_) { return false; }
          });
        case "min-text-length": {
          const length = Number(argument);
          return pool().filter((element) => (element.textContent || "").length >= length);
        }
        case "upward": {
          const count = Number(argument);
          const found = new Set();
          for (const element of pool()) {
            let target = null;
            if (Number.isInteger(count) && count > 0) {
              target = element;
              for (let index = 0; index < count && target; index++) target = target.parentElement;
            } else {
              target = element.parentElement?.closest(argument) ?? null;
            }
            if (target) found.add(target);
          }
          return [...found];
        }
        case "matches-css":
        case "matches-css-before":
        case "matches-css-after": {
          const colon = argument.indexOf(":");
          if (colon < 1) return [];
          const name = argument.slice(0, colon).trim(), expected = argument.slice(colon + 1).trim();
          const test = tester(expected) ?? ((value) => value === expected);
          return pool().filter((element) =>
            test(getComputedStyle(element, pseudoElements[operator.type] ?? null).getPropertyValue(name).trim()));
        }
        case "matches-attr": {
          const parts = /^"?([^"=]+)"?(?:="?(.*?)"?)?$/.exec(argument);
          if (!parts) return [];
          const name = parts[1], expected = parts[2];
          const test = expected === undefined ? () => true : tester(expected) ?? ((value) => value === expected);
          return pool().filter((element) => element.hasAttribute(name) && test(element.getAttribute(name)));
        }
        case "matches-path": {
          const test = tester(argument) ?? ((value) => value.includes(argument));
          return test(location.pathname + location.search) ? pool() : [];
        }
        case "xpath": {
          const found = new Set();
          for (const context of elements ?? [document]) {
            const result = document.evaluate(argument, context, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null);
            for (let index = 0; index < result.snapshotLength; index++) {
              const node = result.snapshotItem(index);
              if (node.nodeType === 1) found.add(node);
            }
          }
          return [...found];
        }
        default:
          return [];
      }
    } catch (_) {
      return [];
    }
  }

  function act(filter, element) {
    const action = filter.action;
    if (!action) { hide(element); return; }
    if (action.type === "remove") {
      element.remove();
    } else if (action.type === "style") {
      for (const declaration of String(action.arg).split(";")) {
        const colon = declaration.indexOf(":");
        if (colon > 0) {
          // The value alone: one that says !important itself is none.
          const value = declaration.slice(colon + 1).replace(/!\s*important\s*$/i, "").trim();
          element.style.setProperty(declaration.slice(0, colon).trim(), value, "important");
        }
      }
    } else if (action.type === "remove-attr") {
      element.removeAttribute(action.arg);
    } else if (action.type === "remove-class") {
      element.classList.remove(action.arg);
    }
  }

  function runProcedural() {
    let acted = false;
    for (const filter of procedural) {
      let elements = null;
      for (const operator of filter.selector ?? []) {
        elements = step(operator, elements);
        if (!elements.length) break;
      }
      for (const element of elements ?? []) { try { act(filter, element); acted = true; } catch (_) {} }
    }
    if (acted) sawHidden();
  }

  // The procedural filters run again a moment after the document
  // changes, once the page is idle.
  function rerunProcedural() {
    if (proceduralTimer || stopped) return;
    proceduralTimer = setTimeout(() => whenIdle(() => {
      proceduralTimer = 0;
      if (!stopped) runProcedural();
    }, 500), 150);
  }

  // An ad slot left with nothing to show collapses: an element named as
  // one, or holding nothing but an ad label, that shows no text, image,
  // video, frame or control. Content never qualifies, since it is not
  // empty.
  const slotWordPattern = /(?:^|[\s_-])(?:ad|ads|adv|advert|adverts|advertisement|advertising|adslot|adunit|adbox|adwrap|adwrapper|adcontainer|dfp|gpt|billboard|leaderboard|mpu|skyscraper|sponsor|sponsored)(?:$|[\s_-])/i;
  const adLabel = /^(advertisement|advertisements|advertising|ad|ads|sponsored|sponsored content|story continues below advertisement|anzeige|publicité|publicidad|pubblicità)$/i;
  const shown = "img,video,iframe,canvas,svg,picture,object,embed,input,button,textarea,select";
  // An image still to load, which has no box yet.
  const lazy = "picture,img[loading=lazy],img:not([src]),img[data-src],img[data-srcset],img[data-lazy-src]";
  // What an ad brings into a slot, which the filter itself collapses;
  // anything else added to a collapsed slot shows it again.
  const carriers = new Set(["SCRIPT", "STYLE", "LINK", "META", "NOSCRIPT", "TEMPLATE", "IFRAME", "FRAME", "OBJECT", "EMBED"]);
  const maximumRestores = 3;
  // Each collapsed slot's own inline display, which showing it again
  // puts back, and how often each slot was shown again.
  const swept = new WeakMap(), restores = new WeakMap();
  // The collapsed slots, each watched on its own, so a change outside
  // every slot never costs a look.
  const sweptSlots = new Set();
  const slotWatch = { childList: true, subtree: true };
  let slotObserver = null;

  function slotsChanged(records) {
    for (const record of records) restoreIfFilled(record);
  }

  function namedAsSlot(element) {
    const id = attribute.call(element, "id");
    if (id && slotWordPattern.test(id)) return true;
    const cls = attribute.call(element, "class");
    return !!cls && slotWordPattern.test(cls);
  }

  function insideSlot(element) {
    for (let node = element, level = 0; node && node.nodeType === 1 && node !== document.body && level < 4; node = parentOf.call(node), level++) {
      if (namedAsSlot(node)) return true;
    }
    return false;
  }

  function paints(element) {
    const box = element.getBoundingClientRect();
    return box.width > 2 && box.height > 2 && getComputedStyle(element).backgroundImage !== "none";
  }

  // Whether the element shows nothing: no text but an ad label, no
  // image, video, frame or control with a box, no image still to
  // load, and no background image, such as a banner drawn in CSS.
  function showsNothing(element) {
    const text = (element.innerText || "").trim();
    if (text && !adLabel.test(text)) return false;
    for (const inner of element.querySelectorAll(shown)) {
      if (inner.tagName === "IMG" && !inner.complete) return false;
      const box = inner.getBoundingClientRect();
      if (box.width > 2 && box.height > 2) return false;
    }
    if (getComputedStyle(element).backgroundImage !== "none") return false;
    const inner = element.getElementsByTagName("*");
    for (let index = 0; index < inner.length && index < 200; index++) {
      if (paints(inner[index])) return false;
    }
    return true;
  }

  function collapseIfEmpty(element) {
    if (!element || swept.has(element) || element === document.body || element === document.documentElement) return false;
    if ((restores.get(element) ?? 0) >= maximumRestores) return false;
    if (element.childElementCount === 0) {
      const text = (element.textContent || "").trim();
      if (text && !adLabel.test(text)) return false;
    }
    if (element.querySelector(lazy)) return false;
    const box = element.getBoundingClientRect();
    if (box.height < 40 || box.width < 100 || !showsNothing(element)) return false;
    swept.set(element, [element.style.getPropertyValue("display"), element.style.getPropertyPriority("display")]);
    sweptSlots.add(new WeakRef(element));
    slotObserver ??= new MutationObserver(slotsChanged);
    slotObserver.observe(element, slotWatch);
    hide(element);
    return true;
  }

  // Shows a collapsed slot again once something it may show arrives
  // inside it; the next sweep looks at it afresh, a few times at most.
  // The slot is found first, so a change inside a script or a frame
  // never reads what arrived or shows it.
  function restoreIfFilled(record) {
    if (!record.addedNodes.length) return;
    let slot = null;
    for (let node = record.target, level = 0; node && node !== document.body && level < 256; node = parentOf.call(node), level++) {
      if (swept.has(node)) { slot = node; break; }
      if (node.nodeType === 1 && carriers.has(tagOf.call(node))) return;
    }
    if (!slot) return;
    const nodes = record.addedNodes;
    let fills = false;
    for (let index = 0; index < nodes.length && !fills; index++) {
      const node = nodes[index];
      fills = node.nodeType === 1 ? !carriers.has(tagOf.call(node))
        : node.nodeType === 3 && !!node.textContent.trim() && !adLabel.test(node.textContent.trim());
    }
    if (!fills) return;
    const kept = swept.get(slot);
    swept.delete(slot);
    // The slot shown again is no longer watched; the others still are.
    slotObserver.disconnect();
    for (const reference of sweptSlots) {
      const other = reference.deref();
      if (other && swept.has(other)) slotObserver.observe(other, slotWatch); else sweptSlots.delete(reference);
    }
    restores.set(slot, (restores.get(slot) ?? 0) + 1);
    emptySweeps = 0;
    try { slot.style.setProperty("display", kept[0], kept[1]); } catch (_) {}
    scheduleSweep(500);
  }

  function sweep() {
    sweepQueued = false;
    if (stopped || !blocking || !document.body) return;
    if (!loaded && document.readyState === "complete") loaded = true;
    let collapsedCount = 0;
    for (const element of document.body.querySelectorAll("[id],[class]")) {
      try { if (namedAsSlot(element) && collapseIfEmpty(element)) collapsedCount++; } catch (_) {}
    }
    const busy = resurvey || listed || roots.length || batchHead < batches.length;
    const quiet = performance.now() - lastMutationAt >= textSweepQuietMs;
    if (loaded && pendingTextSweep && !busy && quiet) {
      pendingTextSweep = false;
      const texts = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while (texts.nextNode()) {
        try {
          const raw = texts.currentNode.data;
          if (raw.length > 400 || !adLabel.test(raw.trim())) continue;
          let holder = parentOf.call(texts.currentNode);
          for (let level = 0; holder && holder !== document.body && holder !== document.documentElement && level < 3; level++, holder = parentOf.call(holder)) {
            if (swept.has(holder)) break;
            if (holder.childElementCount === 0) {
              const text = (holder.textContent || "").trim();
              if (text && !adLabel.test(text)) continue;
            }
            if (holder.getBoundingClientRect().height >= 40) {
              if (collapseIfEmpty(holder)) collapsedCount++;
              break;
            }
          }
        } catch (_) {}
      }
    }
    if (collapsedCount > 0) {
      sawHidden();
    } else {
      emptySweeps = Math.min(emptySweeps + 1, sweepBackoff.length);
      if (loaded && pendingTextSweep) scheduleSweep(Math.max(textSweepQuietMs, sweepDelay()), true);
    }
  }

  // The sweep reads layout, so it runs a while after the change that
  // prompted it, when the page is idle, or just after the next frame
  // where the engine has no idle callbacks. It runs no later than the
  // first ask wants, except that the survey's asks, `trailing`, push it
  // back while the page keeps changing, up to a limit: a page that
  // changes all the time is swept every few seconds, not twice a second.
  function scheduleSweep(delay, trailing = false) {
    if (sweepQueued || stopped || !blocking) return;
    const now = performance.now();
    if (!sweepTimer) { sweepFirstAsk = now; sweepAt = Infinity; sweepTrailing = true; }
    if (!trailing) {
      sweepTrailing = false;
      sweepAt = Math.min(sweepAt, now + delay);
    } else if (sweepTrailing) {
      sweepAt = Math.min(now + delay, sweepFirstAsk + Math.max(delay, maximumSweepWait));
    }
    // A timer due no later fires and waits again for what is left.
    if (sweepTimer && sweepArmedAt <= sweepAt) return;
    clearTimeout(sweepTimer);
    sweepArmedAt = sweepAt;
    sweepTimer = setTimeout(sweepWhenDue, sweepAt - now);
  }

  function sweepWhenDue() {
    const wait = sweepAt - performance.now();
    if (wait > 1) { sweepArmedAt = sweepAt; sweepTimer = setTimeout(sweepWhenDue, wait); return; }
    sweepTimer = 0;
    sweepQueued = true;
    if (idle) idle(sweep, { timeout: 1000 });
    else if (document.visibilityState === "hidden") sweep();
    else setTimeout(sweep, 16);
  }

  function collapseKnown() {
    for (const element of document.querySelectorAll(loading)) {
      const url = sourceOf(element);
      if (url && collapsed.has(url)) hide(element);
    }
  }

  function stop() {
    stopped = true;
    surveying = false;
    if (waitingForDOM) {
      waitingForDOM = false;
      document.removeEventListener("DOMContentLoaded", beginSurvey);
    }
    observer?.disconnect();
    observer = null;
    contextTarget = null;
    cancelWake();
    batches = []; batchHead = 0; recordHead = 0; roots = []; listed = null; listedHead = 0;
    nodeHead = 0; removedHead = 0; textArrived = false; queued = 0; resurvey = false;
    changed.clear();
    slotObserver?.disconnect();
    clearTimeout(sendTimer);
    clearTimeout(firstRetry);
    clearTimeout(pendingRetry);
    clearTimeout(proceduralTimer);
    clearTimeout(sweepTimer);
    clearTimeout(freshTimer);
    freshTimer = 0;
  }

  // Looks at the whole live document again, in budgeted slices, so every
  // name and resource it shows is asked about afresh.
  function lookAgain() {
    seenClasses.clear();
    seenIds.clear();
    seenResources.clear();
    const root = document.documentElement;
    if (root) { look(root); roots.push(root); }
    wake();
  }

  // The app has a new filter, as after a list arrived: the document asks
  // for its site's rules and about everything it shows again.
  function refresh() {
    if (stopped) return;
    first = true;
    firstAsks = Math.max(firstAsks, 1);
    send();
    if (surveying) lookAgain();
  }

  // A later batch sent while the filter was rebuilding gets `pending`.
  function retryPending() {
    if (pendingRetry || stopped) return;
    const delay = firstRetryDelays[Math.min(pendingRetries, firstRetryDelays.length - 1)];
    pendingRetries++;
    pendingRetry = setTimeout(() => {
      pendingRetry = 0;
      if (!stopped && surveying) lookAgain();
    }, delay);
  }

  function apply(answer) {
    if (stopped || !answer) return;
    if (!answer.blocks) { stop(); return; }
    if (answer.pending) {
      if (fruitless > 0) fruitless--;
      retryPending();
      return;
    }
    // Keep any armed `pendingRetry` so a reply for a different batch never
    // cancels the re-survey scheduled for an earlier dropped batch.
    pendingRetries = 0;
    const firstAnswer = !blocking;
    blocking = true;
    let hides = false;
    if (answer.style && addStyle(answer.style)) hides = true;
    let addedProcedural = false;
    for (const text of answer.procedural ?? []) {
      if (seenProcedural.has(text)) continue;
      try {
        procedural.push(JSON.parse(text));
        seenProcedural.add(text);
        addedProcedural = true;
      } catch (_) {}
    }
    if (addedProcedural) { runProcedural(); hides = true; }
    if (answer.collapse?.length) {
      for (const url of answer.collapse) collapsed.add(url);
      collapseKnown();
      hides = true;
    }
    if (hides) { pendingTextSweep = true; sawHidden(); scheduleSweep(200); }
    if (firstAnswer) {
      clearTimeout(firstRetry);
      scheduleSweep(600);
      if (!loaded && document.readyState === "complete") loaded = true;
      if (!loaded) {
        addEventListener("load", () => {
          loaded = true;
          pendingTextSweep = true;
          emptySweeps = 0;
          setTimeout(() => scheduleSweep(0), 1500);
        }, { once: true });
      }
      startSurvey();
    }
  }

  // Top-document-only helpers for hiding picked elements and running the
  // element picker. Subframes never allocate these closures, maps or listeners.
  let keepHidden = null, hasHidden = false, contextTarget = null;
  let pick = () => false, command = () => {}, reveal = () => true, describe = () => "[]";

  if (isTop) {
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
    keepHidden = () => {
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
    };

    // What `selector` matches dissolves, then stays hidden.
    function conceal(selector) {
      const entry = { settled: false, inline: [], fades: [] };
      hidden.set(selector, entry);
      hasHidden = true;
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
    reveal = (selector) => {
      const entry = hidden.get(selector);
      hidden.delete(selector);
      hasHidden = hidden.size > 0;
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

    describe = (selectors) => JSON.stringify(selectors.map((selector) => {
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
    addEventListener("contextmenu", (event) => {
      contextTarget = event.target instanceof Element ? event.target : null;
    }, { capture: true, passive: true });
    addEventListener("pagehide", () => { contextTarget = null; }, { passive: true });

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

    pick = (options) => {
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

    command = (name, selector) => { picker?.command(name, selector ?? undefined); };
  }

  globalThis.__ohmCosmetics = Object.freeze({ apply, refresh, pick, command, reveal, describe });

  function collectInitialDocument() {
    const root = document.documentElement;
    if (!root) return false;
    let elements = null;
    try { elements = selectAll.call(root, telling); } catch (_) { return false; }
    if (elements.length > maximumNames) return false;
    documentSize = elements.length;
    look(root);
    for (let index = 0; index < elements.length; index++) {
      try { if (connected.call(elements[index])) look(elements[index]); } catch (_) {}
    }
    initialSurveyDone = true;
    return true;
  }

  // The first ask names only the document when still loading, so the site's
  // filters can apply before it renders; when the DOM is already parsed,
  // batch its initial names into the first ask to avoid a second IPC.
  if (document.readyState !== "loading") collectInitialDocument();
  send();
})();
