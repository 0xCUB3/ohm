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
  // A page whose changes bring things to hide, as a feed with ads in it
  // does, never rests longer than the first time. While a page rests,
  // what it may have undone is still put right this often.
  const rest = { first: 1500, limit: 8000, calm: 8000, upkeep: 500 };
  const watched = { childList: true, subtree: true, attributes: true, attributeFilter: ["class", "id", "src", "data"] };
  // Elements that never carry anything the lists hide.
  const quiet = new Set(["SCRIPT", "STYLE", "LINK", "META", "NOSCRIPT", "TEMPLATE", "BR", "HEAD", "TITLE", "BASE"]);
  const kinds = { IFRAME: "frame", FRAME: "frame", IMG: "image", EMBED: "object", OBJECT: "object" };
  const loading = "iframe,frame,img,embed,object";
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
  let matchedAny = false, bringsAds = false, followsRoutes = false;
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
  let batches = [], batchHead = 0, recordHead = 0, nextRoot = null, walk = null, walked = 0;
  // How far the survey got through the current record's added and
  // removed nodes, and whether text other than an ad label arrived.
  let nodeHead = 0, removedHead = 0, textArrived = false;
  const roots = new Set(), changed = new Set();
  // Asks about names since something was last hidden, and when that was.
  let fruitless = 0, lastHidden = performance.now();
  // The survey's next turn: an idle callback or a timer.
  let turn = 0, turnKind = "";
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
  // An iterator adjusts its cursor when nodes are removed between slices.
  // Added subtrees also arrive through the observer, even behind the cursor.
  const matches = Element.prototype.matches;
  const telling = "[class],[id]," + loading;
  const styleRules = [];
  // Chromium's renderer gives this world alone a way to add user style
  // sheets; WebKit has none.
  const userSheet = globalThis.__ohmUserSheet ?? null;
  let scratch = null;

  // WebKit may hand the host a different frame object for every message.
  const documentID = Array.from(crypto.getRandomValues(new Uint32Array(4))).join("-");
  const post = (message) => { try { handler.postMessage({ ...message, documentID }); } catch (_) {} };
  addEventListener("pagehide", (event) => {
    if (event.isTrusted && !event.persisted) post({ url: location.href, retired: true });
  }, { passive: true });
  // The app forgot this document once another took its place, along with
  // any filter that arrived and any answer under way meanwhile.
  addEventListener("pageshow", (event) => {
    if (event.isTrusted && event.persisted) refresh();
  }, { passive: true });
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
    // A real match ends the initial wait in a same-origin frame, but
    // never interrupts a rest caused by a burst of mutations.
    if (resurvey && lastOutrun === -Infinity) {
      resumeAt = lastHidden;
      cancelWake();
      wake();
    }
  }

  // A full pass supersedes unfinished walks. Changes behind its cursor
  // arrive in later observer batches, including attribute-only changes.
  function queueDocument() {
    roots.clear();
    walk = null;
    const root = document.documentElement;
    if (root) roots.add(root);
    nextRoot = roots.values();
  }

  // Keep the whole batch until traversal ends, even when a parent was
  // visited before its children or was added after them.
  function covered(root) {
    if (roots.size < 2) return false;
    for (let parent = parentOf.call(root); parent; parent = parentOf.call(parent)) {
      if (roots.has(parent)) return true;
    }
    return false;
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
  // document never waits for the survey. A short timer stands in for
  // idle callbacks where unavailable. A page that outran the observer
  // gets a full survey once its rest is over.
  function wake() {
    if (turn || !surveying) return;
    const resting = resurvey && !walk && !roots.size && batchHead >= batches.length && !changed.size
      ? resumeAt - performance.now() : 0;
    if (resting > 0) {
      turnKind = "timer";
      turn = setTimeout(() => {
        turn = 0;
        if (resumeAt > performance.now()) { upkeep(); wake(); } else begin();
      }, Math.min(resting, rest.upkeep));
    } else if (pace() === slowed) {
      turnKind = "timer";
      turn = setTimeout(() => { turn = 0; begin(); }, slowed.look);
    } else {
      begin();
    }
  }

  // What can't wait for a page to calm down: WebKit's sheet, which the
  // page may have taken away unseen, and the procedural filters.
  function upkeep() {
    adopt();
    if (procedural.length) rerunProcedural();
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
    else clearTimeout(turn);
    turn = 0;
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
    if (resurvey && performance.now() >= resumeAt && walk?.root !== document.documentElement) {
      resurvey = false;
      queued = 0;
      observer.observe(document, watched);
      queueDocument();
    }
    slice: while (true) {
      if (walk) {
        const element = walk.nextNode();
        if (element && connected.call(element)) {
          if (matches.call(element, telling)) { look(element); walked++; }
          if (++count % 32 === 0 && late()) break;
          continue;
        }
        if (walk.root === document.documentElement) documentSize = walked;
        walk = null;
      }
      if (nextRoot) {
        const root = nextRoot.next().value;
        if (!root) {
          roots.clear();
          nextRoot = null;
        } else if (connected.call(root) && !covered(root)) {
          if (root.firstElementChild) {
            walk = document.createNodeIterator(root, NodeFilter.SHOW_ELEMENT);
            walked = 0;
          } else {
            look(root);
          }
        }
      } else if (batchHead < batches.length) {
        const batch = batches[batchHead];
        if (!take(batch[recordHead], end)) break;
        nodeHead = 0; removedHead = 0; textArrived = false;
        queued--;
        if (++recordHead >= batch.length) {
          batchHead++;
          recordHead = 0;
          if (roots.size) nextRoot = roots.values();
        }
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
    if (walk || roots.size || batchHead < batches.length || changed.size || resurvey) wake();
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
              roots.add(node);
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
      restFor = bringsAds || now - lastOutrun > rest.calm ? rest.first : Math.min(restFor * 2, rest.limit);
      lastOutrun = now;
      resumeAt = now + restFor;
      burstStart = -Infinity;
      batches = []; batchHead = 0; recordHead = 0; nodeHead = 0; removedHead = 0; textArrived = false;
      changed.clear();
      roots.clear();
      nextRoot = null;
      // Let an active document pass finish so repeated bursts cannot
      // starve the tail of a large page. Discard stale subtree walks.
      if (walk?.root !== document.documentElement) walk = null;
    } else {
      batches.push(records);
    }
    if (inserted > 0) adopt();
    elementPicker?.restoreHidden();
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
    queueDocument();
    observer = new MutationObserver(observed);
    if (sameOriginSubframe && !matchedAny) {
      // Defer attaching the observer in same-origin subframes until either a
      // cosmetic rule matches or the document settles, avoiding MutationRecord
      // overhead during rapid DOM churn while keeping the trailing resurvey.
      resurvey = true;
      resumeAt = performance.now() + rest.first;
    } else {
      observer.observe(document, watched);
    }
    followRoutes();
    if (isTop) openUntil = performance.now() + openingTime;
    if (matchedAny) survey(); else wake();
  }

  // currententrychange covers pushState and replaceState. A route
  // change can expose new candidates without hiding anything.
  function followRoutes() {
    if (followsRoutes) return;
    followsRoutes = true;
    const fresh = () => {
      if (freshTimer || stopped || !surveying) return;
      freshTimer = setTimeout(() => {
        freshTimer = 0;
        if (stopped) return;
        pendingTextSweep = true;
        scheduleSweep(textSweepQuietMs);
        if (!resurvey && walk?.root !== document.documentElement) queueDocument();
        wake();
      }, 50);
    };
    addEventListener("popstate", fresh);
    addEventListener("hashchange", fresh);
    try { globalThis.navigation?.addEventListener("currententrychange", fresh); } catch (_) {}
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
    // Gather opening slices until the next task, including overflow
    // from a full message. Resource requests use the same short delay.
    if (pending.resources.length || (performance.now() < openUntil && fruitless < maximumFruitless)) {
      sendTimer = setTimeout(send, 0);
      return;
    }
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
    if (!first && names) fruitless++;
    if (first) {
      clearTimeout(firstRetry);
      const delay = firstRetryDelays[Math.min(firstAsks, firstRetryDelays.length - 1)];
      firstRetry = setTimeout(() => {
        if (!blocking && !stopped) {
          firstAsks++;
          first = true;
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
        const rules = new Map();
        for (const rule of text.split("\n")) {
          if (!rule || seenStyle.has(rule)) continue;
          try {
            scratch.insertRule(rule, 0);
            rules.set(rule, scratch.cssRules[0].cssText);
            scratch.deleteRule(0);
          } catch (_) {}
        }
        if (rules.size) {
          userSheet.insert([...rules.values()].join("\n"));
          // Only rules the document has are never added again.
          for (const rule of rules.keys()) seenStyle.add(rule);
          added = true;
        }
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
      // A filter that can't run costs only itself.
      try {
        let elements = null;
        for (const operator of filter.selector ?? []) {
          elements = step(operator, elements);
          if (!elements.length) break;
        }
        for (const element of elements ?? []) { try { act(filter, element); acted = true; } catch (_) {} }
      } catch (_) {}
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
    const busy = resurvey || walk || roots.size || batchHead < batches.length;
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
    batches = []; batchHead = 0; recordHead = 0; roots.clear(); nextRoot = null; walk = null; walked = 0;
    nodeHead = 0; removedHead = 0; textArrived = false; queued = 0; resurvey = false;
    changed.clear();
    slotObserver?.disconnect();
    clearTimeout(sendTimer);
    clearTimeout(firstRetry);
    clearTimeout(pendingRetry);
    clearTimeout(proceduralTimer);
    clearTimeout(sweepTimer);
    clearTimeout(freshTimer);
    sendTimer = firstRetry = pendingRetry = proceduralTimer = sweepTimer = freshTimer = 0;
    sweepQueued = false;
  }

  // Looks at the whole live document again, in budgeted slices, so every
  // name and resource it shows is asked about afresh.
  function lookAgain() {
    seenClasses.clear();
    seenIds.clear();
    seenResources.clear();
    queueDocument();
    wake();
  }

  // The app has a new filter, as after a list arrived: the document asks
  // for its site's rules and about everything it shows again.
  // One that stopped, as while blocking was off, asks whether it starts again.
  function refresh() {
    if (stopped) { stopped = false; blocking = false; }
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
    if (hides) {
      bringsAds ||= !firstAnswer;
      pendingTextSweep = true;
      sawHidden();
      scheduleSweep(200);
    }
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

  // Hide Element starts from a right-click that precedes the first picker request.
  let contextTarget = null, elementPicker = null;
  if (isTop) {
    addEventListener("contextmenu", (event) => {
      contextTarget = event.target instanceof Element ? event.target : null;
    }, { capture: true, passive: true });
    addEventListener("pagehide", () => { contextTarget = null; }, { passive: true });
  }

  // The desktop shell installs the picker with the bridge. Other hosts can
  // supply it with each request without replacing this document's state.
  globalThis.__ohmCosmetics = Object.freeze({
    apply, refresh,
    installPicker(create) {
      if (isTop) elementPicker ??= create({ post, hide, attribute, tagOf, carriers });
    },
    pick: (options) => elementPicker?.pick(options, contextTarget) ?? false,
    command: (name, selector) => elementPicker?.command(name, selector),
    reveal: (selector) => elementPicker?.reveal(selector) ?? true,
    describe: (selectors) => elementPicker?.describe(selectors) ?? "[]",
  });

  // Ask for the site's rules immediately. Once they arrive, even an already
  // parsed document gets the same observed, time-sliced survey as a new one.
  send();
})();
