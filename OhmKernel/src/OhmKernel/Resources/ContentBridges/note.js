(() => {
  "use strict";
  const handler = globalThis.webkit?.messageHandlers?.ohmNote;
  if (!handler || location.protocol !== "file:" || globalThis.__ohmNote) return;
  let path = location.pathname;
  try { path = decodeURIComponent(path); } catch (_) {}
  if (!/\.(md|markdown|txt|text)$/i.test(path) || !document.contentType?.startsWith("text/")) return;

  const css = `
    :root { color-scheme: light dark; --text: #1d1d1f; --quiet: #6e6e73; --line: #d9d9de; --fill: #f2f2f4;
      --paper: #fff; --link: #0068da; }
    @media (prefers-color-scheme: dark) { :root { --text: #e9e7e4; --quiet: #a09d98; --line: #3b3936; --fill: #2a2826;
      --paper: #1b1a19; --link: #6cb4ff; } }
    html { background: var(--paper); -webkit-text-size-adjust: 100%; }
    body { font: 17px/1.62 -apple-system, system-ui, sans-serif; color: var(--text); margin: 0 auto; max-width: 720px;
      padding: 52px 32px 120px; overflow-wrap: break-word; text-rendering: optimizeLegibility; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.7em 0 .55em; font-weight: 650; text-wrap: balance; }
    h1 { font-size: 34px; font-weight: 700; letter-spacing: -.012em; margin-top: 0; }
    h2 { font-size: 24px; letter-spacing: -.008em; } h3 { font-size: 19.5px; } h4 { font-size: 17px; }
    h5, h6 { font-size: 15px; color: var(--quiet); }
    p { margin: 0 0 .95em; } hr { border: 0; border-top: 1px solid var(--line); margin: 2.4em 0; }
    a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
    ul, ol { margin: 0 0 1em; padding-left: 1.55em; } li { margin: .32em 0; } li > ul, li > ol { margin: .32em 0; }
    li::marker { color: var(--quiet); font-variant-numeric: tabular-nums; } li.loose { margin-top: .9em; }
    li.task { list-style: none; position: relative; }
    li.task > input { position: absolute; left: -24px; top: .42em; width: 15px; height: 15px; margin: 0; }
    li.done > .words { color: var(--quiet); }
    code { font: .86em/1.5 ui-monospace, Menlo, monospace; background: var(--fill); border-radius: 5px;
      padding: .14em .36em; } a > code { color: inherit; }
    pre { background: var(--fill); border-radius: 10px; padding: 14px 16px; overflow-x: auto; margin: 0 0 1.15em; }
    pre > code { background: none; padding: 0; font-size: 13.5px; }
    pre.plain { background: none; padding: 0; font: inherit; white-space: pre-wrap; tab-size: 4; }
    pre.facts { background: none; padding: 0; color: var(--quiet); font: 14px/1.5 -apple-system, system-ui; }
    blockquote { margin: 0 0 1em; padding-left: 1em; border-left: 3px solid var(--line); color: var(--quiet); }
    .table { overflow-x: auto; margin: 0 0 1.25em; } table { border-collapse: collapse; font-size: 15.5px; line-height: 1.45; }
    th, td { padding: 8px 16px 8px 0; text-align: start; vertical-align: top; border-bottom: 1px solid var(--line); }
    th { font-weight: 600; } tr:last-child > td { border-bottom: 0; }
    img { max-width: 100%; border-radius: 8px; }
    .math { display: inline-block; background: currentColor; -webkit-mask: var(--glyphs) 0 0 / 100% 100% no-repeat;
      mask: var(--glyphs) 0 0 / 100% 100% no-repeat; }
    .math > span { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
    .display { text-align: center; margin: 1.1em 0; overflow-x: auto; }
    :focus-visible { outline: 3px solid var(--link); outline-offset: 2px;
      border-radius: 4px; }
    @media print { body { max-width: none; padding: 0; } }`;

  // The raw text never shows: only what Ohm draws of it, or, should Ohm not answer, the text after a moment.
  const cover = document.createElement("style");
  cover.textContent = ":root { color-scheme: light dark; } body { visibility: hidden; }";
  (document.head ?? document.documentElement)?.append(cover);
  const uncover = () => cover.remove();
  const post = (message) => { try { handler.postMessage(message); } catch (_) { uncover(); } };

  let style = null;
  let shown = null;
  globalThis.__ohmNote = {
    show(html, title) {
      if (html === shown) return true;
      const place = [scrollX, scrollY];
      if (!style) {
        style = document.createElement("style");
        style.textContent = css;
        document.head.replaceChildren(style);
        const view = document.createElement("meta");
        view.name = "viewport";
        view.content = "width=device-width";
        document.head.append(view);
      }
      document.title = title;
      document.body.innerHTML = html;
      document.body.removeAttribute("style");
      uncover();
      if (shown === null && location.hash) document.getElementById(decodeURIComponent(location.hash.slice(1)))?.scrollIntoView();
      else scrollTo(...place);
      shown = html;
      return true;
    },
    leave() { uncover(); return true; },
  };

  addEventListener("click", (event) => {
    const link = event.target?.closest?.("a[href]");
    if (!link || event.button !== 0 || !link.href.startsWith("file:")) return;
    // A place in this note is the page's own; any other file is Ohm's to open.
    if (link.getAttribute("href").startsWith("#")) return;
    event.preventDefault();
    post({ kind: "open", address: link.href, inNewTab: event.metaKey });
  }, true);

  const ready = () => { post({ kind: "ready" }); setTimeout(() => { if (shown === null) uncover(); }, 1500); };
  if (document.readyState === "loading") addEventListener("DOMContentLoaded", ready, { once: true });
  else ready();
})();
