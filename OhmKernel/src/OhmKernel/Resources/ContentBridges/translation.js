const makeBridge = () => {
  let current = null;
  const excluded = "script,style,noscript,template,input,textarea,select,option,pre," +
    "svg,canvas,iframe,object,embed,[contenteditable],[role='textbox'],[hidden]";
  // Stays as it is, inside a sentence that is translated around it.
  const kept = "code,kbd,samp,[translate='no'],.notranslate";
  // What ends a sentence although it holds no words of its own.
  const breaks = new Set(["BR","HR","INPUT","TEXTAREA","SELECT","IFRAME","VIDEO","AUDIO","CANVAS","PRE"]);
  const isVisibleText = (node, parent) => {
    if (parent.checkVisibility({checkVisibilityCSS:true,checkOpacity:true})) return true;
    const style = getComputedStyle(parent);
    if (style.display !== "contents" || style.visibility !== "visible" || Number(style.opacity) === 0) return false;
    let ancestor = parent.parentElement;
    while (ancestor) {
      if (ancestor.checkVisibility({checkVisibilityCSS:true,checkOpacity:true})) {
        const range = document.createRange();
        range.selectNode(node);
        return range.getClientRects().length > 0;
      }
      const ancestorStyle = getComputedStyle(ancestor);
      if (ancestorStyle.display !== "contents" || ancestorStyle.visibility !== "visible"
          || Number(ancestorStyle.opacity) === 0) {
        return false;
      }
      ancestor = ancestor.parentElement;
    }
    return false;
  };
  const readable = node => {
    const parent = node.parentElement;
    return node.isConnected && parent && !parent.isContentEditable && !parent.closest(excluded)
      && isVisibleText(node, parent);
  };
  // A footnote's number and the 2 in m² are part of what they follow.
  const isKept = node => node.parentElement.translate === false || node.parentElement.closest(kept) !== null
    || (!/\p{L}/u.test(node.data) && node.parentElement.closest("sup,sub") !== null);
  const route = () => location.href.split("#")[0];
  const walker = shown => document.body && document.contentType === "text/html"
    ? document.createTreeWalker(document.body, shown) : null;
  // Lets the page work between slices of a long walk.
  const pacer = () => {
    let start = performance.now();
    return async () => {
      if (performance.now() - start < 8) return;
      await new Promise(resolve => setTimeout(resolve, 0));
      start = performance.now();
    };
  };
  // Something the page added may hold words to translate. A page adds things
  // in bursts, so whoever waits hears once the burst is over.
  const noteAdditions = state => {
    state.grew = true;
    if (!state.waiting || state.settling) return;
    state.settling = setTimeout(() => {
      state.settling = null;
      answerWait(state, true);
    }, 400);
  };
  const answerWait = (state, grew) => {
    const waiting = state.waiting;
    state.waiting = null;
    waiting?.(grew);
  };
  const noteSiteChanges = records => {
    if (!current) return;
    for (const mutation of records) {
      if (mutation.type === "childList") {
        if (mutation.addedNodes.length) noteAdditions(current);
        continue;
      }
      const piece = current.byNode.get(mutation.target);
      if (piece) piece.disowned = true;
    }
  };
  const observe = state => state.observer.observe(document.body, {subtree:true,characterData:true,childList:true});
  const restore = id => {
    if (!current || current.id !== id) return false;
    const state = current;
    noteSiteChanges(state.observer.takeRecords());
    state.observer.disconnect();
    clearTimeout(state.settling);
    current = null;
    answerWait(state, false);
    for (const piece of state.pieces) {
      if (!piece.disowned && piece.translated !== null && piece.node.data === piece.translated) {
        piece.node.data = piece.original;
      }
    }
    return true;
  };
  // The page's language as it declares it, and enough of its words to tell.
  const sample = async () => {
    const tree = walker(NodeFilter.SHOW_TEXT);
    if (!tree) return {text:"",language:""};
    let node, visited = 0, text = "";
    const pace = pacer();
    while (text.length < 2000 && ++visited <= 6000 && (node = tree.nextNode())) {
      const words = node.data.trim();
      if (words.length > 1 && readable(node) && !isKept(node)) text += words.slice(0, 500) + "\n";
      await pace();
    }
    return {text, language:document.documentElement.lang || ""};
  };
  // Takes up the passages the page has and none was made of yet. A passage is
  // what reads as one, a paragraph or a heading, in pieces: the text nodes its
  // links and styles split it into.
  const collect = async state => {
    const tree = walker(NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    if (!tree) return;
    state.grew = false;
    const blocks = new Map(), pace = pacer();
    const blockOf = element => {
      let block = blocks.get(element);
      if (!block) {
        const display = getComputedStyle(element).display;
        block = (display === "inline" || display === "contents") && element.parentElement
          ? blockOf(element.parentElement) : element;
        blocks.set(element, block);
      }
      return block;
    };
    let node, visited = 0, open = null, pieces = [], length = 0;
    const close = () => {
      while (pieces.length && !pieces[0].text.trim()) pieces.shift();
      while (pieces.length && !pieces[pieces.length - 1].text.trim()) pieces.pop();
      if (pieces.some(p => !p.kept && /\p{L}/u.test(p.text))) add(state, pieces);
      pieces = [];
      length = 0;
    };
    while (state.pieces.length < 20000 && ++visited <= 200000 && (node = tree.nextNode())) {
      await pace();
      if (current !== state || state.route !== route()) return;
      if (node.nodeType === Node.ELEMENT_NODE) {
        if (breaks.has(node.tagName)) close();
        continue;
      }
      // Words nobody sees don't end the sentence they are in.
      if (!node.data || !readable(node)) continue;
      const parent = node.parentElement;
      const block = blockOf(parent);
      if (block !== open || state.byNode.has(node) || length + node.data.length > 5000) close();
      open = block;
      if (state.byNode.has(node) || node.data.length > 5000) continue;
      const isPreformatted = getComputedStyle(parent).whiteSpace.startsWith("pre");
      pieces.push({
        node, original:node.data, text:isPreformatted ? node.data : node.data.replace(/[ \t\n\r\f]+/g, " "),
        kept:isKept(node), linked:parent.closest("a,button") !== null, translated:null, disowned:false,
      });
      length += node.data.length;
    }
    close();
  };
  // The same words need translating once, wherever the page repeats them.
  const add = (state, pieces) => {
    for (const piece of pieces) {
      state.pieces.push(piece);
      state.byNode.set(piece.node, piece);
    }
    const key = JSON.stringify(pieces.map(p => [p.text, p.kept]));
    let passage = state.byKey.get(key);
    if (!passage) {
      passage = {index:state.passages.length, places:[], runs:null, tries:0};
      state.byKey.set(key, passage);
      state.passages.push(passage);
    }
    passage.places.push(pieces);
    if (passage.runs) silently(state, () => write(pieces, passage.runs));
  };
  const begin = async id => {
    if (current) restore(current.id);
    if (!document.body) return false;
    const state = {id, route:route(), pieces:[], byNode:new WeakMap(), passages:[], byKey:new Map(),
      observer:new MutationObserver(noteSiteChanges)};
    current = state;
    observe(state);
    await collect(state);
    return current === state;
  };
  // How far a passage is from the reader: what is on screen comes first, then
  // what is below it, then what they went past.
  const distance = passage => {
    let nearest = Infinity;
    for (const [piece] of passage.places.slice(0, 8)) {
      if (!piece.node.isConnected) continue;
      const box = piece.node.parentElement.getBoundingClientRect();
      nearest = Math.min(nearest, box.bottom < 0 ? 1e9 - box.bottom : Math.max(0, box.top));
    }
    return nearest;
  };
  // The next passages to translate, nearest to the reader first, and how many
  // the page has in all. One that came back without a translation gets a
  // second try, and no more.
  const next = async (id, limit) => {
    const state = current;
    if (!state || state.id !== id) return null;
    if (state.grew) await collect(state);
    if (current !== state || state.route !== route()) return null;
    const passages = state.passages.filter(p => !p.runs && p.tries < 2)
      .map(passage => ({passage, distance:distance(passage)})).filter(p => p.distance < Infinity)
      .sort((a, b) => a.passage.tries - b.passage.tries || a.distance - b.distance).slice(0, limit);
    for (const {passage} of passages) passage.tries++;
    return {
      total:state.passages.length,
      passages:passages.map(({passage}) => ({
        index:passage.index, texts:passage.places[0].map(p => p.text), kept:passage.places[0].map(p => p.kept),
      })),
    };
  };
  // Resolves true once the page has gained something, and false once there is
  // nothing to wait for.
  const wait = id => new Promise(resolve => {
    if (!current || current.id !== id || current.waiting) return resolve(false);
    current.waiting = resolve;
    if (current.grew) noteAdditions(current);
  });
  const release = id => {
    if (current && current.id === id) answerWait(current, false);
    return true;
  };
  // A translation may order a sentence's pieces differently, while the page's
  // links and styles stay where they are. This keeps the pieces that go in
  // page order, links before plain words, and gives the words of the others
  // to a piece beside them, so the sentence always reads as translated.
  const arrange = (pieces, runs) => {
    const worth = run => pieces[run.piece].kept ? 1e6 : run.text.length + (pieces[run.piece].linked ? 1e3 : 0);
    const known = runs.map(run => run.piece >= 0 && run.piece < pieces.length);
    const best = [], from = [];
    let last = -1;
    runs.forEach((run, i) => {
      if (!known[i]) return;
      best[i] = worth(run);
      from[i] = -1;
      for (let j = 0; j < i; j++) {
        if (known[j] && runs[j].piece <= run.piece && best[j] + worth(run) > best[i]) {
          best[i] = best[j] + worth(run);
          from[i] = j;
        }
      }
      if (last < 0 || best[i] > best[last]) last = i;
    });
    const inOrder = new Set();
    for (let i = last; i >= 0; i = from[i]) inOrder.add(i);
    const isPlain = piece => !piece.kept && !piece.linked;
    const texts = pieces.map(() => "");
    let host = -1, ahead = "";
    runs.forEach((run, i) => {
      const isKeptPiece = known[i] && pieces[run.piece].kept;
      if (inOrder.has(i)) {
        host = isKeptPiece ? -1 : run.piece;
        if (isKeptPiece) return;
        texts[host] += ahead + run.text;
        ahead = "";
      } else if (!isKeptPiece) {
        // A link keeps to its own words where plain text near it can take these.
        if (host >= 0 && pieces[host].linked) {
          const later = runs.findIndex((other, j) => j > i && inOrder.has(j));
          const end = later < 0 ? pieces.length : runs[later].piece;
          const plain = pieces.findIndex((p, k) => k > host && k < end && isPlain(p));
          if (plain >= 0) host = plain;
          else if (later >= 0 && isPlain(pieces[end])) host = -1;
        }
        if (host < 0) ahead += run.text; else texts[host] += run.text;
      }
    });
    const open = pieces.map((p, i) => i).filter(i => !pieces[i].kept);
    if (ahead) texts[open[open.length - 1]] += ahead;
    // The space after a link is the sentence's.
    for (let i = 0; i + 1 < pieces.length; i++) {
      if (!pieces[i].linked || !isPlain(pieces[i + 1])) continue;
      const space = texts[i].match(/\s*$/)[0];
      texts[i] = texts[i].slice(0, texts[i].length - space.length);
      if (!/^\s/.test(texts[i + 1])) texts[i + 1] = space + texts[i + 1];
    }
    const first = open[0], final = open[open.length - 1];
    if (first === 0) texts[0] = pieces[0].original.match(/^\s*/)[0] + texts[0].trimStart();
    if (final === pieces.length - 1) texts[final] = texts[final].trimEnd() + pieces[final].original.match(/\s*$/)[0];
    return texts;
  };
  const write = (pieces, runs) => {
    const isAsFound = piece => !piece.disowned && piece.node.isConnected && piece.node.data === piece.original
      && !piece.node.parentElement.isContentEditable;
    if (!pieces.every(isAsFound)) return false;
    const texts = arrange(pieces, runs);
    pieces.forEach((piece, i) => {
      if (piece.kept) return;
      piece.translated = texts[i];
      piece.node.data = texts[i];
    });
    return true;
  };
  // Runs `change` without taking it for the page's own doing.
  const silently = (state, change) => {
    noteSiteChanges(state.observer.takeRecords());
    state.observer.disconnect();
    const result = change();
    observe(state);
    return result;
  };
  const apply = (id, updates) => {
    const state = current;
    if (!state || state.id !== id || state.route !== route()) return 0;
    return silently(state, () => {
      let count = 0;
      for (const update of updates) {
        const passage = state.passages[update.index];
        if (!passage || passage.runs) continue;
        passage.runs = update.pieces.map((piece, i) => ({piece, text:update.texts[i]}));
        for (const pieces of passage.places) if (write(pieces, passage.runs)) count++;
      }
      return count;
    });
  };
  // Restore before WebKit freezes a document in its back/forward cache.
  window.addEventListener("pagehide", () => { if (current) restore(current.id); });
  return {sample,begin,next,wait,release,apply,restore};
};
const bridge = window.__ohmPageTranslation ??= makeBridge();
if (action === "sample") return await bridge.sample();
if (action === "begin") return await bridge.begin(token);
if (action === "next") return await bridge.next(token, limit);
if (action === "wait") return await bridge.wait(token);
if (action === "release") return bridge.release(token);
if (action === "apply") return bridge.apply(token, updates);
if (action === "restore") return bridge.restore(token);
return null;
