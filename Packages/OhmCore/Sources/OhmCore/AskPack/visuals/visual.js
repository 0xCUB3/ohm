// The page and its native bridge belong exclusively to Ohm. An opt-in
// program runs in a separate worker and returns untrusted markup.
"use strict";
(() => {

/** Reads DOM members past any element that names itself after one. */
class Safe {
  static get(type, name, node) {
    for (let owner = type.prototype; owner; owner = Object.getPrototypeOf(owner)) {
      const found = Object.getOwnPropertyDescriptor(owner, name);
      if (found) return found.get ? found.get.call(node) : found.value;
    }
    return undefined;
  }
  static all(root, selector) {
    const type = root.nodeType === Node.DOCUMENT_NODE ? Document : Element;
    return [...type.prototype.querySelectorAll.call(root, selector)];
  }
}

/** Turns what a model wrote into nodes that can neither run nor load anything. */
class Cleaner {
  // Simple strokes inherit the surrounding type size, color and contrast.
  static icons = new Map(Object.entries({
    check: "M3 8l3 3 7-7",
    up: "M3 8l5-5 5 5M8 3v10",
    down: "M3 8l5 5 5-5M8 3v10",
    next: "M8 3l5 5-5 5M3 8h10",
    back: "M8 3L3 8l5 5M3 8h10",
    reset: "M2 7a6 6 0 1 1 1.6 5.2M2 3v4h4",
    play: "M4 2l9 6-9 6Z",
    pause: "M5 3v10M11 3v10",
    clock: "M14 8a6 6 0 1 1-12 0 6 6 0 1 1 12 0M8 4v4l3 1.5",
    warning: "M8 2l6.5 12h-13ZM8 6v3m0 2.5v.1",
    trend: "M2 12l4-5 3 2 5-6M10 3h4v4",
  }));

  static blocked = new Set([
    "script", "link", "meta", "base", "title", "iframe", "frame", "frameset", "object", "embed", "applet",
    "portal", "noscript", "template", "audio", "video", "source", "track", "param", "fencedframe", "webview",
  ]);
  static dropped = new Set([
    "ping", "srcdoc", "action", "formaction", "target", "autofocus", "autoplay", "contenteditable", "accesskey",
    "nonce", "http-equiv", "is", "slot", "popovertarget", "download", "archive", "codebase", "manifest", "data",
  ]);
  static resources = new Set(["src", "poster", "background", "srcset", "lowsrc", "dynsrc", "longdesc", "cite"]);

  /** The cleaned nodes. The parser's document has no window, so nothing in it loads. */
  static nodes(source, scripts) {
    // WebKit strips every script, including inert types, when page JavaScript
    // is disabled. Keep only opt-in bodies with a real element in the parsed tree.
    const programs = new Map();
    if (scripts && source.includes("text/glsl")) {
      // A shader's canvas stands where its script does, with the script's own attributes.
      source = source.replace(/<script\s([^>]*?)type\s*=\s*(["'])text\/glsl\2([^>]*)>([\s\S]*?)<\/script\s*>/gi,
        (_, before, quote, after, body) => `<canvas ${before} ${after} data-shader="${(scripts.shaders ??= []).push(body) - 1}"></canvas>`);
    }
    if (scripts && source.includes("text/ohm")) {
      source = source.replace(/<script\s+type\s*=\s*(["'])text\/ohm\1\s*>([\s\S]*?)<\/script\s*>/gi,
        (_, quote, body) => {
          const key = crypto.getRandomValues(new Uint32Array(4)).join("-");
          programs.set(key, body);
          return `<template data-program="${key}"></template>`;
        });
    }
    const parsed = new DOMParser().parseFromString(source, "text/html");
    if (programs.size) for (const node of Safe.all(parsed, "template[data-program]")) {
      const program = programs.get(node.dataset.program);
      if (typeof program === "string") scripts.push(program);
    }
    for (const form of Safe.all(parsed, "form")) {
      const div = Document.prototype.createElement.call(parsed, "div");
      for (const name of Element.prototype.getAttributeNames.call(form)) {
        if (name === "class" || name === "style" || name === "id") {
          div.setAttribute(name, Element.prototype.getAttribute.call(form, name));
        }
      }
      div.append(...Safe.get(Node, "childNodes", form));
      Element.prototype.replaceWith.call(form, div);
    }
    for (const element of Safe.all(parsed, "*")) this.#clean(element);
    const head = Safe.get(Document, "head", parsed), body = Safe.get(Document, "body", parsed);
    const page = document.createDocumentFragment();
    page.append(...Safe.all(head, "style"), ...(body ? Safe.get(Node, "childNodes", body) : []));
    for (const holder of page.querySelectorAll("i[data-icon]")) {
      const path = this.icons.get(holder.dataset.icon);
      if (path) holder.replaceWith(Ink.node("svg", {
        viewBox: "0 0 16 16", class: "ohm-icon", stroke: "currentColor", "stroke-width": 1.5, fill: "none",
        "stroke-linejoin": "round", "stroke-linecap": "round", "aria-hidden": "true",
      }, Ink.node("path", { d: path })));
    }
    return page;
  }

  static #clean(element) {
    const tag = element.localName.toLowerCase();
    const type = (element.getAttribute("type") ?? "").toLowerCase();
    if (this.blocked.has(tag) || (tag === "input" && (type === "password" || type === "file" || type === "image"))) {
      element.remove();
      return;
    }
    const animated = (element.getAttribute("attributeName") ?? "").toLowerCase();
    if (/^(animate|set)/.test(tag) && (animated.endsWith("href") || animated.startsWith("on"))) {
      element.remove();
      return;
    }
    for (const name of element.getAttributeNames()) {
      const key = name.toLowerCase(), value = element.getAttribute(name).trim();
      const isLink = (tag === "a" || tag === "area") && (key === "href" || key === "xlink:href");
      const keeps = key.startsWith("on") || this.dropped.has(key) ? false
        : key === "name" ? ["input", "select", "textarea", "output", "details"].includes(tag)
        : isLink ? /^(https?:\/\/|#)/i.test(value)
        : key === "href" || key === "xlink:href" || this.resources.has(key) ? /^(#|data:image\/)/i.test(value)
        : true;
      if (!keeps) element.removeAttribute(name);
    }
    if (tag === "input" || tag === "textarea") {
      element.setAttribute("autocomplete", "off");
    }
  }
}

/** Arithmetic a visual can write in an attribute, parsed here and never run as code. */
class Expression {
  static #functions = {
    min: Math.min, max: Math.max, abs: Math.abs, floor: Math.floor, ceil: Math.ceil, sqrt: Math.sqrt,
    exp: Math.exp, ln: Math.log, log: Math.log10, log2: Math.log2, sin: Math.sin, cos: Math.cos, tan: Math.tan,
    asin: Math.asin, acos: Math.acos, atan: Math.atan, sign: Math.sign, pow: Math.pow,
    round: (value, places = 0) => Math.round(value * 10 ** places) / 10 ** places,
    if: (test, yes, no = 0) => (test ? yes : no), clamp: (value, low, high) => Math.min(Math.max(value, low), high),
  };
  static #constants = { pi: Math.PI, e: Math.E, tau: 2 * Math.PI };
  static #levels = [["||"], ["&&"], ["==", "!="], ["<", "<=", ">", ">="], ["+", "-"], ["*", "/", "%"]];
  static #operators = {
    "||": (a, b) => a || b, "&&": (a, b) => a && b, "==": (a, b) => +(a === b), "!=": (a, b) => +(a !== b),
    "<": (a, b) => +(a < b), "<=": (a, b) => +(a <= b), ">": (a, b) => +(a > b), ">=": (a, b) => +(a >= b),
    "+": (a, b) => a + b, "-": (a, b) => a - b, "*": (a, b) => a * b, "/": (a, b) => a / b, "%": (a, b) => a % b,
  };

  #tokens;
  #at = 0;
  #run;

  constructor(text) {
    const tokens = text.slice(0, 600).match(/\d+\.?\d*(?:e[+-]?\d+)?|\.\d+|[a-z_][\w-]*(?<!-)|\|\||&&|[=!<>]=|\S/gi);
    this.#tokens = (tokens ?? []).flatMap((token) => this.#split(token));
    this.#run = this.#ternary();
    if (this.#at < this.#tokens.length) throw new Error("Unreadable expression");
  }

  value(names) { return this.#run(names); }

  /** `a-b` is a subtraction: names in expressions never hold a hyphen. */
  #split(token) { return /^[a-z_]/i.test(token) ? token.split(/(-)/).filter(Boolean) : [token]; }
  #takes(token) { return this.#tokens[this.#at] === token && Boolean(++this.#at); }
  #expects(token) { if (!this.#takes(token)) throw new Error("Unreadable expression"); }

  #ternary() {
    const test = this.#binary(0);
    if (!this.#takes("?")) return test;
    const yes = this.#ternary();
    this.#expects(":");
    const no = this.#ternary();
    return (names) => (test(names) ? yes(names) : no(names));
  }

  #binary(level) {
    if (level === Expression.#levels.length) return this.#unary();
    let left = this.#binary(level + 1);
    while (Expression.#levels[level].includes(this.#tokens[this.#at])) {
      const apply = Expression.#operators[this.#tokens[this.#at++]], first = left, second = this.#binary(level + 1);
      left = (names) => apply(first(names), second(names));
    }
    return left;
  }

  #unary() {
    if (this.#takes("-")) { const value = this.#unary(); return (names) => -value(names); }
    if (this.#takes("+")) return this.#unary();
    if (this.#takes("!")) { const value = this.#unary(); return (names) => +!value(names); }
    const base = this.#primary();
    if (!this.#takes("^")) return base;
    const power = this.#unary();
    return (names) => base(names) ** power(names);
  }

  #primary() {
    const token = this.#tokens[this.#at++];
    if (token === "(") { const inner = this.#ternary(); this.#expects(")"); return inner; }
    if (/^[\d.]/.test(token ?? "")) { const value = Number(token); return () => value; }
    if (!/^[a-z_]/i.test(token ?? "")) throw new Error("Unreadable expression");
    if (this.#takes("(")) {
      if (!Object.hasOwn(Expression.#functions, token)) throw new Error("Unknown function");
      const apply = Expression.#functions[token], values = [];
      if (!this.#takes(")")) {
        do values.push(this.#ternary()); while (this.#takes(","));
        this.#expects(")");
      }
      return (names) => apply(...values.map((value) => value(names)));
    }
    return (names) => names.has(token) ? names.get(token)
      : Object.hasOwn(Expression.#constants, token) ? Expression.#constants[token] : NaN;
  }
}

/** A number as a person reads it. */
class NumberText {
  static of(value, style = "") {
    if (!Number.isFinite(value)) return "–";
    const [kind, detail] = style.split(":").map((part) => part.trim());
    if (kind === "date" && Number.isFinite(new Date(value).getTime())) return new Intl.DateTimeFormat(undefined, { dateStyle: "medium" }).format(value);
    const options = { maximumFractionDigits: Math.abs(value) < 10 ? 2 : Math.abs(value) < 1000 ? 1 : 0 };
    if (/^\d+$/.test(kind)) options.minimumFractionDigits = options.maximumFractionDigits = Math.min(+kind, 12);
    if (kind === "percent") options.style = "percent";
    if (kind === "compact") options.notation = "compact";
    if (kind === "currency") {
      Object.assign(options, { style: "currency", currency: /^[A-Z]{3}$/i.test(detail ?? "") ? detail : "USD" });
      options.maximumFractionDigits = Math.abs(value) < 100 ? 2 : 0;
    }
    return new Intl.NumberFormat(undefined, options).format(value);
  }

  /** What a table cell sorts by: a number, a date, or its text. */
  static sortKey(text) {
    const plain = text.trim();
    const amount = plain.replace(/[\s,_$€£¥%]|(?<=\d)(st|nd|rd|th|x|ms|s|kg|km|mi|°[CF]?|[KMGT]B)$/gi, "").replace("−", "-");
    const scale = { k: 1e3, m: 1e6, b: 1e9, bn: 1e9, t: 1e12 }[/^[-+]?[\d.]+(k|m|bn?|t)$/i.exec(amount)?.[1].toLowerCase()];
    const number = Number(scale ? amount.replace(/[a-z]+$/i, "") : amount);
    if (amount && Number.isFinite(number)) return number * (scale ?? 1);
    const date = /\d{4}|\d[/.-]\d/.test(plain) ? Date.parse(plain) : NaN;
    return Number.isNaN(date) ? plain.toLowerCase() : date;
  }
}

/** Builds SVG in the chat's own ink. */
class Ink {
  static node(tag, attributes = {}, ...children) {
    const node = document.createElementNS("http://www.w3.org/2000/svg", tag);
    for (const [name, value] of Object.entries(attributes)) node.setAttribute(name, value);
    node.append(...children);
    return node;
  }
  static canvas(width, height, label) {
    const svg = this.node("svg", {
      viewBox: `0 0 ${Math.ceil(width)} ${Math.ceil(height)}`, width: Math.ceil(width), role: "img",
      class: "ohm-figure ohm-diagram", "aria-label": label,
    });
    return svg;
  }
  static color(index) { return `var(--chart-${(index % 6) + 1})`; }
  static width(text, font = "13px -apple-system") {
    this.context ??= document.createElement("canvas").getContext("2d");
    this.context.font = font;
    return this.context.measureText(text).width;
  }
  /** `text` in lines of about `limit` letters, where it says to break and between words. */
  static lines(text, limit = 24) {
    return text.replace(/^["']|["']$/g, "").split(/<br\s*\/?>|\\n|\n/i).flatMap((part) => {
      const lines = [""];
      for (const word of part.trim().split(/\s+/)) {
        const last = lines.length - 1;
        if (lines[last] && lines[last].length + word.length > limit) lines.push(word);
        else lines[last] += (lines[last] ? " " : "") + word;
      }
      return lines;
    });
  }
  static text(lines, x, y, attributes = {}) {
    const text = this.node("text", { x, y: y - (lines.length - 1) * 8.5 + 4.5, "text-anchor": "middle", ...attributes });
    lines.forEach((line, index) => text.append(this.node("tspan", { x, dy: index ? 17 : 0 }, line)));
    return text;
  }
}

/** Mermaid text, drawn by Ohm: flowcharts, states, classes, entities, sequences, pies and timelines. */
class Diagram {
  static #kinds = [
    [/^(flowchart|graph)\b/i, () => new FlowDiagram()],
    [/^stateDiagram/i, () => new StateDiagram()],
    [/^(classDiagram|erDiagram)/i, () => new RecordDiagram()],
    [/^sequenceDiagram/i, () => new SequenceDiagram()],
    [/^pie\b/i, () => new PieDiagram()],
    [/^timeline\b/i, () => new TimelineDiagram()],
  ];

  /** The drawing of `source` for a column `width` wide, or nil when Ohm can't draw its kind. */
  static drawing(source, width) {
    const lines = source.replace(/^---[\s\S]*?\n---\s*\n/, "").replace(/%%.*$/gm, "").split(/\n/)
      .map((line) => line.trimEnd()).filter((line) => line.trim());
    const kind = this.#kinds.find(([pattern]) => pattern.test(lines[0]?.trim() ?? ""));
    if (!kind) return null;
    const diagram = kind[1]();
    try {
      diagram.read(lines[0].trim(), lines.slice(1));
      return diagram.draw(width);
    } catch {
      return null;
    }
  }
}

/** Boxes and arrows, laid out in ranks by dagre. */
class GraphDiagram {
  static count = 0;

  nodes = new Map();
  edges = [];
  groups = [];
  direction = "TB";

  node(id, label, shape, rows) {
    const known = this.nodes.get(id) ?? { id, label: id, shape: "box", rows: [], group: this.groups.at(-1) };
    if (label !== undefined) known.label = label;
    if (shape) known.shape = shape;
    if (rows) known.rows.push(...rows);
    this.nodes.set(id, known);
    return id;
  }

  draw(width) {
    if (!this.nodes.size) throw new Error("Empty diagram");
    // As written when it fits, then downward, then with narrower boxes.
    const down = this.direction === "BT" ? "BT" : "TB";
    let layout = null;
    for (const [direction, letters, gap] of [[this.direction, 24, 22], [down, 24, 22], [down, 13, 12]]) {
      const next = this.#layout(direction, letters, gap);
      if (!layout || next.graph().width < layout.graph().width) layout = next;
      if (layout.graph().width <= width * 1.15) break;
    }
    const svg = this.#paint(layout);
    // Text shrinks a little at most. A wider diagram scrolls sideways.
    svg.style.minWidth = `${Math.round(layout.graph().width * 0.85)}px`;
    // Where a reader starts, for one that scrolls.
    svg.dataset.start = layout.node(this.nodes.keys().next().value).x / layout.graph().width;
    return svg;
  }

  #layout(direction, letters, gap) {
    const graph = new dagre.graphlib.Graph({ compound: true, multigraph: true });
    graph.setGraph({ rankdir: direction, nodesep: gap, ranksep: 34, edgesep: 12, marginx: 1, marginy: 1 });
    graph.setDefaultEdgeLabel(() => ({}));
    const groups = new Set();
    for (const node of this.nodes.values()) {
      const lines = node.shape === "dot" || node.shape === "end" ? [] : Ink.lines(node.label, node.shape === "diamond" ? Math.max(letters, 17) : letters);
      const text = Math.max(0, ...lines.map((line) => Ink.width(line)), ...node.rows.map((row) => Ink.width(row, "12px Menlo")));
      const slack = node.shape === "diamond" ? 1.55 : 1;
      const size = lines.length ? { width: Math.max(44, text * slack + 26), height: lines.length * 17 * slack + 16 } : { width: 14, height: 14 };
      if (node.rows.length) size.height += node.rows.length * 17 + 10;
      if (node.shape === "circle") size.width = size.height = Math.max(size.width, size.height);
      graph.setNode(node.id, { ...size, node, lines });
      if (node.group) {
        for (let group = node.group, child = node.id; group; child = group.key, group = group.parent) {
          if (!groups.has(group)) { groups.add(group); graph.setNode(group.key, { group }); }
          graph.setParent(child, group.key);
        }
      }
    }
    this.edges.forEach((edge, index) => {
      const lines = edge.label ? Ink.lines(edge.label, letters) : [];
      graph.setEdge(edge.from, edge.to, {
        edge, lines, labelpos: "c", height: lines.length * 15,
        width: lines.length ? Math.max(...lines.map((line) => Ink.width(line, "11.5px -apple-system"))) + 10 : 0,
      }, String(index));
    });
    dagre.layout(graph);
    return graph;
  }

  #paint(graph) {
    const { width, height } = graph.graph();
    const label = [...this.nodes.values()].map((node) => node.label).filter(Boolean).slice(0, 12).join(", ");
    const svg = Ink.canvas(width, height, label);
    const names = graph.nodes().map((id) => graph.node(id));
    for (const box of names.filter((node) => node.group)) {
      svg.append(
        Ink.node("rect", { x: box.x - box.width / 2, y: box.y - box.height / 2, width: box.width, height: box.height, rx: 10, fill: "var(--surface)" }),
        Ink.text([box.group.label], box.x, box.y - box.height / 2 + 11, { class: "label" }));
    }
    // A line stops short of its label, whatever the chat lies on.
    const labels = [], gaps = Ink.node("mask", { id: `ohm-gaps-${++GraphDiagram.count}`, maskUnits: "userSpaceOnUse", x: 0, y: 0, width, height },
      Ink.node("rect", { width, height, fill: "white" }));
    const links = Ink.node("g", { mask: `url(#${gaps.id})` });
    for (const key of graph.edges()) {
      const { edge, lines, points, x, y } = graph.edge(key);
      points[0] = this.#edge(graph.node(key.v), points[1]);
      points[points.length - 1] = this.#edge(graph.node(key.w), points.at(-2));
      links.append(this.#line(edge, points));
      if (!lines.length) continue;
      const wide = Math.max(...lines.map((line) => Ink.width(line, "11.5px -apple-system"))) + 6, tall = lines.length * 17;
      gaps.append(Ink.node("rect", { x: x - wide / 2, y: y - tall / 2, width: wide, height: tall, fill: "black" }));
      labels.push(Ink.text(lines, x, y, { class: "label" }));
    }
    svg.append(gaps, links);
    for (const box of names.filter((node) => node.node)) svg.append(...this.#box(box));
    svg.append(...labels);
    return svg;
  }

  /** Where a line toward `point` leaves `box`, on the box's own shape. */
  #edge({ x, y, width, height, node }, point) {
    const dx = point.x - x, dy = point.y - y, half = [width / 2, height / 2];
    const reach = node?.shape === "diamond" ? Math.abs(dx) / half[0] + Math.abs(dy) / half[1]
      : node?.shape === "circle" || node?.shape === "dot" || node?.shape === "end" ? Math.hypot(dx, dy) / half[0]
      : Math.max(Math.abs(dx) / half[0], Math.abs(dy) / half[1]);
    return reach ? { x: x + dx / reach, y: y + dy / reach } : { x, y };
  }

  #line(edge, points) {
    const [first, ...rest] = points;
    let path = `M${first.x},${first.y}`;
    rest.forEach((point, index) => {
      const next = rest[index + 1];
      path += next ? ` Q${point.x},${point.y} ${(point.x + next.x) / 2},${(point.y + next.y) / 2}` : ` L${point.x},${point.y}`;
    });
    const group = Ink.node("g", { fill: "none", stroke: "var(--muted)", "stroke-width": edge.thick ? 2.4 : 1.3, "stroke-linecap": "round" });
    group.append(Ink.node("path", { d: path, ...(edge.dashed ? { "stroke-dasharray": "3 4" } : {}) }));
    if (edge.arrow !== false) group.append(GraphDiagram.arrow(points.at(-2), points.at(-1)));
    if (edge.back) group.append(GraphDiagram.arrow(points[1], points[0]));
    return group;
  }

  static arrow(from, to) {
    const angle = Math.atan2(to.y - from.y, to.x - from.x);
    const wing = (turn) => `${to.x - 7 * Math.cos(angle + turn)},${to.y - 7 * Math.sin(angle + turn)}`;
    return Ink.node("path", { d: `M${wing(0.48)} L${to.x},${to.y} L${wing(-0.48)}` });
  }

  #box({ x, y, width, height, node, lines }) {
    const left = x - width / 2, top = y - height / 2;
    const style = { fill: "var(--surface-strong)", stroke: "var(--border)", "stroke-width": 1 };
    if (node.shape === "dot" || node.shape === "end") {
      const dot = Ink.node("circle", { cx: x, cy: y, r: node.shape === "end" ? 4 : 6, fill: "var(--fg)" });
      return node.shape === "end" ? [Ink.node("circle", { cx: x, cy: y, r: 6.5, fill: "none", stroke: "var(--fg)" }), dot] : [dot];
    }
    if (node.shape === "diamond") {
      const points = `${x},${top} ${x + width / 2},${y} ${x},${top + height} ${left},${y}`;
      return [Ink.node("polygon", { points, ...style, "stroke-linejoin": "round" }), Ink.text(lines, x, y)];
    }
    if (node.shape === "circle") return [Ink.node("circle", { cx: x, cy: y, r: width / 2, ...style }), Ink.text(lines, x, y)];
    const radius = node.shape === "round" ? Math.min(height / 2, 20) : 8;
    const parts = [Ink.node("rect", { x: left, y: top, width, height, rx: radius, ...style })];
    if (!node.rows.length) return [...parts, Ink.text(lines, x, y)];
    const head = lines.length * 17 + 12;
    parts.push(
      Ink.text(lines, x, top + head / 2, { "font-weight": 600 }),
      Ink.node("path", { d: `M${left},${top + head} h${width}`, stroke: "var(--border)" }));
    node.rows.forEach((row, index) => parts.push(Ink.node("text", {
      x: left + 12, y: top + head + 18 + index * 17, style: "font: 12px var(--mono); fill: var(--muted)",
    }, row)));
    return parts;
  }
}

class FlowDiagram extends GraphDiagram {
  static #shapes = [
    [/^\(\(\(?([\s\S]*?)\)?\)\)/, "circle"], [/^\(\[([\s\S]*?)\]\)/, "round"], [/^\[\[([\s\S]*?)\]\]/, "box"],
    [/^\[\(([\s\S]*?)\)\]/, "round"], [/^\[[/\\]([\s\S]*?)[/\\]\]/, "box"], [/^\{\{([\s\S]*?)\}\}/, "round"],
    [/^\{([\s\S]*?)\}/, "diamond"], [/^\[([\s\S]*?)\]/, "box"], [/^\(([\s\S]*?)\)/, "round"], [/^>([\s\S]*?)\]/, "box"],
  ];
  static #link = /^\s*(<|o|x)?(--+|==+|-\.+-?)(?:\s*("[^"]*"|[^-=.>|\s][^|>]*?)\s*(--+|==+|\.+-))?(>|o\b|x\b)?(?:\|([^|]*)\|)?\s*/;

  read(first, lines) {
    this.direction = { TD: "TB" }[/\b(TB|TD|BT|LR|RL)\b/.exec(first)?.[1]] ?? /\b(TB|BT|LR|RL)\b/.exec(first)?.[1] ?? "TB";
    for (const line of lines.flatMap((text) => text.split(/;(?=(?:[^"]*"[^"]*")*[^"]*$)/)).map((text) => text.trim())) {
      const group = /^subgraph\s+([^\s[]+)?\s*(?:\[(.*)\]|(.*))?$/.exec(line);
      if (group) {
        const label = (group[2] ?? [group[1], group[3]].filter(Boolean).join(" ")).replace(/^"|"$/g, "");
        this.groups.push({ key: `group ${group[1]} ${this.nodes.size}`, label, parent: this.groups.at(-1) });
      } else if (/^end$/i.test(line)) this.groups.pop();
      else if (line && !/^(classDef|class|style|click|linkStyle|direction|accTitle|accDescr)\b/.test(line)) this.#chain(line);
    }
  }

  #chain(text) {
    let rest = text, from = null, link = null;
    while (rest) {
      const ends = [];
      do {
        const id = /^\s*([\p{L}\p{N}_.]+(?:-[\p{L}\p{N}_.]+)*)/u.exec(rest);
        if (!id) throw new Error("Unreadable line");
        rest = rest.slice(id[0].length);
        const shape = FlowDiagram.#shapes.map(([pattern, name]) => [pattern.exec(rest), name]).find(([found]) => found);
        if (shape) rest = rest.slice(shape[0][0].length);
        rest = rest.replace(/^:::[\w-]+/, "");
        ends.push(this.node(id[1], shape?.[0][1].trim(), shape?.[1]));
        const and = /^\s*&/.exec(rest);
        rest = and ? rest.slice(and[0].length) : rest;
        if (!and) break;
      } while (true);
      if (from && link) for (const start of from) for (const end of ends) this.edges.push({ from: start, to: end, ...link });
      const found = FlowDiagram.#link.exec(rest);
      if (!found || !rest.trim()) break;
      rest = rest.slice(found[0].length);
      from = ends;
      link = {
        label: (found[3] ?? found[6] ?? "").replace(/^"|"$/g, ""), arrow: Boolean(found[5]), back: found[1] === "<",
        dashed: found[2].includes("."), thick: found[2].includes("="),
      };
    }
  }
}

class StateDiagram extends GraphDiagram {
  read(_, lines) {
    for (const line of lines.map((text) => text.trim())) {
      const move = /^(\S+)\s*-->\s*(\S+?)\s*(?::\s*(.*))?$/.exec(line);
      const alias = /^state\s+"([^"]+)"\s+as\s+(\S+)/.exec(line);
      const group = /^state\s+(\S+)\s*\{/.exec(line);
      const note = /^([^\s:]+)\s*:\s*(.+)$/.exec(line);
      if (move) this.edges.push({ from: this.#state(move[1], "start"), to: this.#state(move[2], "end"), label: move[3] });
      else if (/^direction\s/.test(line)) this.direction = line.split(/\s+/)[1] === "LR" ? "LR" : "TB";
      else if (alias) this.node(alias[2], alias[1], "round");
      else if (group) this.groups.push({ key: `group ${group[1]}`, label: group[1], parent: this.groups.at(-1) });
      else if (line === "}") this.groups.pop();
      else if (note && !/^note\b/.test(line)) this.node(note[1], note[2], "round");
    }
  }
  #state(name, role) {
    if (name !== "[*]") return this.node(name, undefined, "round");
    return this.node(`${role} ${this.groups.at(-1)?.key ?? ""}`, "", role === "end" ? "end" : "dot");
  }
}

class RecordDiagram extends GraphDiagram {
  read(first, lines) {
    const entities = /^er/i.test(first);
    let open = null;
    for (const line of lines.map((text) => text.trim())) {
      if (line === "}") { open = null; continue; }
      if (open) { this.node(open, undefined, undefined, [line]); continue; }
      const start = /^(?:class\s+)?([\w-]+)(?:\s*\[?"?[^{]*)?\s*\{\s*(\})?$/.exec(line);
      const link = entities
        ? /^([\w-]+)\s+([|}o][|o{}]?)(--|\.\.)([|o{}][|{o]?)\s+([\w-]+)\s*:?\s*(.*)$/.exec(line)
        : /^([\w~]+)\s*(?:"([^"]*)")?\s*(<\|--|\*--|o--|<--|-->|--\*|--o|--\|>|<\|\.\.|\.\.\|>|\.\.>|<\.\.|--|\.\.)\s*(?:"([^"]*)")?\s*([\w~]+)\s*:?\s*(.*)$/.exec(line);
      const member = /^(\w+)\s*:\s*(.+)$/.exec(line);
      if (link && entities) {
        const count = (mark) => `${mark.includes("o") ? "0" : "1"}${/[{}]/.test(mark) ? "…n" : ""}`;
        this.edges.push({ from: this.node(link[1]), to: this.node(link[5]), dashed: link[3] === "..", arrow: false,
          label: `${count(link[2])} ${link[6].replace(/"/g, "")} ${count(link[4])}`.trim() });
      } else if (link) {
        this.edges.push({ from: this.node(link[1]), to: this.node(link[5]), label: link[6], dashed: link[3].includes(".."),
          back: /^[<*o]/.test(link[3]), arrow: /[>*o]$/.test(link[3]) });
      } else if (start) open = start[2] ? (this.node(start[1]), null) : this.node(start[1]);
      else if (member) this.node(member[1], undefined, undefined, [member[2]]);
      else if (/^class\s+\w+$/.test(line)) this.node(line.split(/\s+/)[1]);
      else if (/^direction\s/.test(line)) this.direction = line.split(/\s+/)[1] === "LR" ? "LR" : "TB";
    }
  }
}

class SequenceDiagram {
  #people = new Map();
  #steps = [];

  #person(id, label) {
    if (!this.#people.has(id)) this.#people.set(id, { label: label ?? id, x: 0 });
    else if (label) this.#people.get(id).label = label;
    return id;
  }

  read(_, lines) {
    let depth = 0;
    for (const line of lines.map((text) => text.trim())) {
      const person = /^(?:create\s+)?(?:participant|actor)\s+(.+?)(?:\s+as\s+(.+))?$/.exec(line);
      const message = /^(.+?)\s*(<<)?(--?)(>>?|x|\))([+-])?\s*(.+?)\s*:\s*(.*)$/.exec(line);
      const note = /^note\s+(?:left of|right of|over)\s+([^:]+):\s*(.*)$/i.exec(line);
      const frame = /^(loop|alt|opt|par|critical|break|else|and|option)\b\s*(.*)$/.exec(line);
      if (person) this.#person(person[1], person[2]);
      else if (note) {
        const over = note[1].split(",").map((name) => this.#person(name.trim()));
        this.#steps.push({ over, lines: Ink.lines(note[2], 26), height: 34 + (Ink.lines(note[2], 26).length - 1) * 17 });
      } else if (message) {
        const text = Ink.lines(message[7], 30);
        this.#steps.push({ from: this.#person(message[1]), to: this.#person(message[6]), lines: text, dashed: message[3] === "--",
          height: 26 + text.length * 15 + (message[1] === message[6] ? 14 : 0) });
      } else if (frame) {
        const divides = /^(else|and|option)$/.test(frame[1]);
        if (!divides) depth += 1;
        this.#steps.push({ frame: divides ? "divide" : "open", depth, title: divides ? frame[2] : `${frame[1]} ${frame[2]}`, height: 26 });
      } else if (/^end$/.test(line) && depth) this.#steps.push({ frame: "close", depth: depth--, height: 10 });
    }
  }

  draw(width) {
    const people = [...this.#people.values()], ids = [...this.#people.keys()];
    if (!people.length) throw new Error("Empty diagram");
    const widths = people.map((person) => Math.max(56, Math.max(...Ink.lines(person.label, 16).map((line) => Ink.width(line))) + 22));
    const gaps = people.slice(1).map((_, index) => (widths[index] + widths[index + 1]) / 2 + 14);
    for (const step of this.#steps.filter((step) => step.from && step.from !== step.to)) {
      const [low, high] = [ids.indexOf(step.from), ids.indexOf(step.to)].sort((a, b) => a - b);
      const need = Math.max(...step.lines.map((line) => Ink.width(line, "11.5px -apple-system"))) + 18;
      const have = gaps.slice(low, high).reduce((sum, gap) => sum + gap, 0);
      if (need > have) for (let index = low; index < high; index += 1) gaps[index] += (need - have) / (high - low);
    }
    people.forEach((person, index) => { person.x = index ? people[index - 1].x + gaps[index - 1] : widths[0] / 2 + 1; });
    const loop = this.#steps.some((step) => step.from && step.from === step.to && step.from === ids.at(-1));
    const total = people.at(-1).x + widths.at(-1) / 2 + (loop ? 80 : 1);
    const head = 17 * Math.max(...people.map((person) => Ink.lines(person.label, 16).length)) + 14;
    const height = head + this.#steps.reduce((sum, step) => sum + step.height, 0) + 18;
    const svg = Ink.canvas(total, height, people.map((person) => person.label).join(", "));
    people.forEach((person, index) => svg.append(
      Ink.node("path", { d: `M${person.x},${head} V${height}`, stroke: "var(--border)", "stroke-width": 1 }),
      Ink.node("rect", { x: person.x - widths[index] / 2, y: 1, width: widths[index], height: head - 1, rx: 8, fill: "var(--surface-strong)", stroke: "var(--border)" }),
      Ink.text(Ink.lines(person.label, 16), person.x, head / 2)));
    let y = head + 6;
    const frames = [];
    for (const step of this.#steps) {
      if (step.from) svg.append(...this.#message(step, y));
      else if (step.over) svg.append(...this.#note(step, y));
      else if (step.frame === "open") {
        frames.push({ y: y + 2, step });
        svg.append(Ink.node("text", { x: step.depth * 6 + 4, y: y + 17, class: "label", "font-weight": 600 }, step.title));
      } else if (step.frame === "divide") {
        svg.append(Ink.node("path", { d: `M${step.depth * 6 - 4},${y + 4} H${total - step.depth * 6 + 4}`, stroke: "var(--border)", "stroke-dasharray": "4 4" }),
          Ink.node("text", { x: step.depth * 6 + 4, y: y + 19, class: "label" }, step.title));
      } else {
        const open = frames.pop(), inset = step.depth * 6 - 5;
        svg.prepend(Ink.node("rect", { x: inset, y: open.y, width: total - 2 * inset, height: y + 6 - open.y, rx: 8, fill: "var(--surface)", stroke: "var(--border)" }));
      }
      y += step.height;
    }
    return svg;
  }

  #message(step, y) {
    const from = this.#people.get(step.from).x, to = this.#people.get(step.to).x;
    const line = y + step.lines.length * 15 + 8, stroke = { fill: "none", stroke: "var(--muted)", "stroke-width": 1.3, ...(step.dashed ? { "stroke-dasharray": "3 4" } : {}) };
    if (from === to) {
      return [
        Ink.node("path", { d: `M${from},${line} h24 v14 h-22`, ...stroke }),
        Ink.node("g", { fill: "none", stroke: "var(--muted)", "stroke-width": 1.3 }, GraphDiagram.arrow({ x: from + 24, y: line + 14 }, { x: from + 2, y: line + 14 })),
        Ink.text(step.lines, from + 4, y + step.lines.length * 7.5 + 2, { class: "label", "text-anchor": "start" })];
    }
    const end = to + (to > from ? -2 : 2);
    return [
      Ink.node("path", { d: `M${from},${line} H${end}`, ...stroke }),
      Ink.node("g", { fill: "none", stroke: "var(--muted)", "stroke-width": 1.3 }, GraphDiagram.arrow({ x: from, y: line }, { x: end, y: line })),
      Ink.text(step.lines, (from + to) / 2, y + step.lines.length * 7.5 + 2, { class: "label" })];
  }

  #note(step, y) {
    const xs = step.over.map((name) => this.#people.get(name).x), middle = (Math.min(...xs) + Math.max(...xs)) / 2;
    const width = Math.max(Math.max(...step.lines.map((line) => Ink.width(line))) + 18, Math.max(...xs) - Math.min(...xs) + 40);
    return [
      Ink.node("rect", { x: Math.max(1, middle - width / 2), y: y + 3, width, height: step.height - 8, rx: 7, fill: "color-mix(in srgb, var(--accent) 16%, transparent)" }),
      Ink.text(step.lines, Math.max(1 + width / 2, middle), y + step.height / 2 - 1)];
  }
}

class PieDiagram {
  #parts = [];
  #title = "";
  read(first, lines) {
    this.#title = /\btitle\s+(.+)$/.exec(first)?.[1] ?? "";
    for (const line of lines) {
      const part = /^\s*"([^"]+)"\s*:\s*([\d.]+)/.exec(line), title = /^\s*title\s+(.+)$/.exec(line);
      if (part) this.#parts.push({ name: part[1], value: +part[2] });
      else if (title) this.#title = title[1];
    }
  }
  draw() {
    const total = this.#parts.reduce((sum, part) => sum + part.value, 0);
    if (!total) throw new Error("Empty diagram");
    const height = Math.max(160, this.#parts.length * 22 + 20), middle = height / 2;
    const svg = Ink.canvas(320, height, this.#title || this.#parts.map((part) => part.name).join(", "));
    let turn = -Math.PI / 2;
    this.#parts.forEach((part, index) => {
      const share = part.value / total, sweep = Math.min(share, 0.9999) * 2 * Math.PI;
      const at = (angle, radius) => `${80 + radius * Math.cos(angle)},${middle + radius * Math.sin(angle)}`;
      const far = sweep > Math.PI ? 1 : 0, gap = this.#parts.length > 1 ? 0.018 : 0;
      svg.append(
        Ink.node("path", {
          d: `M${at(turn + gap, 70)} A70,70 0 ${far} 1 ${at(turn + sweep - gap, 70)} L${at(turn + sweep - gap * 1.6, 43)} A43,43 0 ${far} 0 ${at(turn + gap * 1.6, 43)} Z`,
          fill: Ink.color(index), "data-tip": `${part.name}\n${NumberText.of(part.value)} (${NumberText.of(share, "percent")})`,
        }),
        Ink.node("rect", { x: 172, y: middle - this.#parts.length * 11 + index * 22 + 5, width: 10, height: 10, rx: 3, fill: Ink.color(index) }),
        Ink.node("text", { x: 190, y: middle - this.#parts.length * 11 + index * 22 + 15 }, `${part.name}  `,
          Ink.node("tspan", { class: "label" }, NumberText.of(share, "percent"))));
      turn += sweep;
    });
    return svg;
  }
}

class TimelineDiagram {
  #events = [];
  read(_, lines) {
    for (const line of lines.map((text) => text.trim())) {
      if (/^title\s/.test(line)) continue;
      const section = /^section\s+(.+)$/.exec(line);
      const [time, ...details] = line.split(/\s+:\s+|^:\s+/);
      if (section) this.#events.push({ section: section[1] });
      else if (!time && this.#events.length) this.#events.at(-1).details.push(...details);
      else this.#events.push({ time, details });
    }
  }
  draw(width) {
    const total = Math.min(Math.max(width, 280), 560);
    const inset = Math.min(120, Math.max(40, ...this.#events.filter((event) => event.time).map((event) => Ink.width(event.time, "600 13px -apple-system"))) + 8);
    const rows = this.#events.map((event) => ({ ...event, lines: (event.details ?? []).flatMap((detail) => Ink.lines(detail, (total - inset - 34) / 6.8)) }));
    const height = rows.reduce((sum, row) => sum + (row.section ? 30 : Math.max(1, row.lines.length) * 17 + 14), 0);
    const svg = Ink.canvas(total, height, rows.map((row) => row.section ?? row.time).join(", "));
    svg.append(Ink.node("path", { d: `M${inset + 12},8 V${height - 8}`, stroke: "var(--border)", "stroke-width": 2 }));
    let y = 0;
    for (const row of rows) {
      if (row.section) {
        svg.append(Ink.node("text", { x: inset + 28, y: y + 19, class: "label", "font-weight": 600 }, row.section));
        y += 30;
        continue;
      }
      svg.append(
        Ink.node("circle", { cx: inset + 12, cy: y + 12, r: 4.5, fill: "var(--accent)" }),
        Ink.node("text", { x: inset, y: y + 16.5, "text-anchor": "end", "font-weight": 600 }, row.time),
        ...row.lines.map((line, index) => Ink.node("text", { x: inset + 28, y: y + 16.5 + index * 17 }, line)));
      y += Math.max(1, row.lines.length) * 17 + 14;
    }
    return svg;
  }
}

/** The world without tiles: outlines Ohm ships, with places and shaded countries. */
class WorldMap {
  static world = null;

  static drawing(spec, width) {
    const { world } = this;
    const total = Math.min(Math.max(width, 280), 736), height = total * 0.5;
    const places = (spec.places ?? []).filter((place) => Number.isFinite(place.lat) && Number.isFinite(place.lon)).map((place) => ({ ...place }));
    const view = this.#view(places, spec.route), size = total / view.width;
    const project = ([longitude, latitude]) => [(longitude - view.left) * size, (view.top - latitude) * size];
    const svg = Ink.canvas(total, height, spec.title ?? "Map");
    const shaded = new Map(Object.entries(spec.countries ?? {}).map(([name, value]) => [name.toLowerCase(), value]));
    const values = [...shaded.values()].filter(Number.isFinite), low = Math.min(...values), high = Math.max(...values);
    for (const country of world.countries) {
      const found = [...country.names].find((name) => shaded.has(name)), value = found && shaded.get(found);
      const strength = Number.isFinite(value) && high > low ? 30 + 45 * (value - low) / (high - low) : 60;
      // Repeat only the land crossing the edge of a Pacific-centered view.
      const path = country.rings.flatMap((ring) => {
        const west = Math.min(...ring.map(([lon]) => lon)), east = Math.max(...ring.map(([lon]) => lon));
        return [-360, 0, 360].filter((offset) => east + offset >= view.left && west + offset <= view.left + view.width)
          .map((offset) => ring.map(([lon, lat]) => [lon + offset, lat]));
      }).map((ring) => {
        let previous = null;
        return ring.map((point) => {
          const [x, y] = project(point), jumps = previous !== null && Math.abs(x - previous) > 180 * size;
          const step = `${previous === null || jumps ? "M" : "L"}${x.toFixed(1)},${y.toFixed(1)}`;
          previous = x;
          return step;
        }).join("");
      }).join("");
      svg.append(Ink.node("path", {
        d: path, stroke: "var(--map-line)", "stroke-width": 0.5, "stroke-linejoin": "round",
        fill: found ? `color-mix(in srgb, var(--accent) ${strength}%, var(--map-land))` : "var(--map-land)",
        ...(found ? { "data-tip": Number.isFinite(value) ? `${country.name}\n${NumberText.of(value)}` : country.name } : {}),
      }));
    }
    for (const place of places) place.at = project([place.lon, place.lat]);
    if (spec.route) svg.append(Ink.node("path", {
      d: places.map(({ at }, index) => {
        if (!index) return `M${at}`;
        const from = places[index - 1].at, bend = Math.hypot(at[0] - from[0], at[1] - from[1]) * 0.18;
        return `Q${(from[0] + at[0]) / 2},${(from[1] + at[1]) / 2 - bend} ${at}`;
      }).join(" "), fill: "none", stroke: "var(--fg)", "stroke-opacity": 0.65, "stroke-width": 1.4, "stroke-dasharray": "4 4",
    }));
    const taken = places.map(({ at: [x, y] }) => [x - 6, y - 6, 12, 12]);
    const priority = places.length < 3 ? places : [places[0], places.at(-1), ...places.slice(1, -1)];
    for (const place of priority) {
      const [x, y] = place.at, name = String(place.name ?? ""), text = Ink.width(name, "11.5px -apple-system"), flips = x + text + 12 > total;
      const left = Math.max(1, Math.min(total - text - 1, x - text / 2));
      const box = [[flips ? x - text - 8 : x + 8, y - 7], [left, y - 23], [left, y + 9]]
        .find(([a, b]) => name && a >= 0 && b >= 0 && b + 14 <= height && a + text <= total &&
          !taken.some(([u, v, w, h]) => a < u + w && u < a + text && b < v + h && v < b + 14));
      svg.append(Ink.node("circle", { cx: x, cy: y, r: 4, fill: "var(--accent)", stroke: "var(--accent-fg)", "stroke-width": 1.2, "data-tip": [name, place.note].filter(Boolean).join("\n") }));
      if (box) {
        taken.push([...box, text, 14]);
        svg.append(Ink.node("text", { x: box[0], y: box[1] + 11, class: "label place" }, name));
      }
    }
    return svg;
  }

  /** The part of the world, twice as wide as tall, that holds every place with air around it. */
  static #view(places, route) {
    // Cut through the largest empty longitude interval, never across the subject.
    if (route && places.length > 1) {
      const sorted = places.map(({ lon }) => lon).sort((a, b) => a - b);
      let gap = sorted[0] + 360 - sorted.at(-1), start = sorted[0];
      for (let i = 1; i < sorted.length; i++) {
        if (sorted[i] - sorted[i - 1] > gap) {
          gap = sorted[i] - sorted[i - 1];
          start = sorted[i];
        }
      }
      for (const place of places) if (place.lon < start) place.lon += 360;
    }
    if (places.length < 2) return { left: -180, top: 84, width: 360 };
    const longitudes = places.map((place) => place.lon), latitudes = places.map((place) => place.lat);
    const [west, east] = [Math.min(...longitudes), Math.max(...longitudes)], [south, north] = [Math.min(...latitudes), Math.max(...latitudes)];
    const width = Math.min(360, Math.max(24, (east - west) * 1.35, (north - south) * 2.7));
    const center = (west + east - width) / 2;
    const left = route ? center : Math.min(Math.max(-180, center), 180 - width);
    return { left, width, top: Math.max(width / 2 - 90, Math.min(84, (north + south + width / 2) / 2)) };
  }

  /** Reads the outlines, kept as TopoJSON arcs that neighbors share. */
  static load(topology) {
    const { scale, translate } = topology.transform;
    const arcs = topology.arcs.map((arc) => {
      let x = 0, y = 0;
      return arc.map(([dx, dy]) => [(x += dx) * scale[0] + translate[0], (y += dy) * scale[1] + translate[1]]);
    });
    const ring = (indexes) => indexes.flatMap((index, order) => {
      const points = index < 0 ? [...arcs[~index]].reverse() : arcs[index];
      return order ? points.slice(1) : points;
    });
    const spare = { "united states of america": ["united states", "usa", "us"], "united kingdom": ["uk", "great britain"], czechia: ["czech republic"],
      "dem. rep. congo": ["democratic republic of the congo", "drc"], "côte d'ivoire": ["ivory coast"], "bosnia and herz.": ["bosnia and herzegovina"],
      "dominican rep.": ["dominican republic"], "s. sudan": ["south sudan"], "central african rep.": ["central african republic"], macedonia: ["north macedonia"], eswatini: ["swaziland"], turkey: ["türkiye"] };
    this.world = { countries: topology.countries.map((shape) => {
      const name = shape.name, key = name.toLowerCase();
      return { name, names: new Set([key, ...(spare[key] ?? [])]), rings: (shape.type === "Polygon" ? [shape.arcs] : shape.arcs ?? []).flat().map(ring) };
    }) };
  }
}

/** A trace keeps its one control and focus while values move between slots. */
function walkthrough(root) {
  const {frames, labels = [], start = 0} = JSON.parse(root.dataset.steps);
  if (!Array.isArray(frames) || !frames.length || frames.some(f => !Array.isArray(f?.cells))) throw new Error("Expected frames with cells");
  // Keep a pointer or other annotation below its value on a narrow screen.
  for (const frame of frames) {
    frame.labels = [...(frame.labels ?? labels)];
    frame.cells = frame.cells.map((raw, j) => {
      if (raw == null || frame.labels[j]) return raw;
      const [value, label] = String(raw).split(/\s+·\s+(.+)/);
      if (label) frame.labels[j] = label;
      return value;
    });
  }
  const node = (tag, text = "", name = "") => Object.assign(document.createElement(tag), { textContent: text, className: name });
  const position = Object.assign(node("input"), { type: "hidden", value: start });
  const strip = node("div", "", "sequence"), row = node("div", "", "slots"), note = node("div", "", "change");
  note.setAttribute("aria-live", "polite");
  const controls = node("div", "", "stepper"), progress = node("small");
  const back = node("button", "‹"), next = node("button", "›");
  back.setAttribute("aria-label", "Back");
  controls.append(back, progress, next);
  // Short steps, such as A B C A, all show, so it's clear where the current one is. Longer ones show one at a time.
  const names = frames.map((frame, i) => String(frame.step ?? i + 1).replace(/^\d+\s+·\s+/, ""));
  const steps = names.every(name => name.length < 4) ? names.map(name => node("span", name)) : null;
  strip.append(...(steps ?? []));
  const head = node("div", "", "walkthrough");
  head.append(controls, strip);
  root.replaceChildren(position, head, row, note);
  root.tabIndex = 0;
  root.addEventListener("click", () => root.focus({preventScroll:true}));
  const draw = (index) => {
    const previous = frames[+position.value];
    const i = Math.max(0, Math.min(frames.length - 1, Math.trunc(index) || 0)), frame = frames[i];
    position.value = i;
    if (steps) steps.forEach((step, j) => {
      step.className = j < i ? "done" : "";
      step.setAttribute("aria-current", j === i ? "step" : "false");
    });
    else strip.textContent = names[i];
    const old = [...row.children], motion = old.length && !matchMedia("(prefers-reduced-motion: reduce)").matches;
    const before = motion ? old.map(cell => cell.offsetLeft) : [];
    const cells = frame.cells.map((value, j) => {
      const from = previous?.cells.indexOf(value) ?? -1;
      const active = [frame.active].flat().includes(j);
      const cell = node("div", "", value == null ? "empty" : active ? "active" : from < 0 ? "new" : "");
      cell.append(node("b", value ?? "–"), node("small", frame.labels[j] ?? ""));
      return cell;
    });
    row.replaceChildren(...cells);
    if (motion) {
      const duration = { duration: 230, easing: "ease-out" };
      cells.forEach((cell, j) => {
        const value = frame.cells[j], from = previous.cells.indexOf(value);
        if (value == null || (from === j && frame.labels[j] === previous.labels[j])) return;
        const x = before[from] - cell.offsetLeft;
        const origin = from < 0 || from === j ? { transform: "translateY(8px)", opacity: 0 } : { transform: `translateX(${x}px)` };
        cell.firstChild.animate([origin, { transform: "none", opacity: 1 }], duration);
      });
      previous.cells.forEach((value, j) => {
        if (value == null || frame.cells.includes(value) || !cells[j]) return;
        const ghost = node("b", value, "leaving");
        ghost.setAttribute("aria-hidden", "true");
        cells[j].append(ghost);
        ghost.animate([{opacity: 1}, {transform: "translateY(-1.25em)", opacity: 0}], duration).onfinish = () => ghost.remove();
      });
    }
    note.textContent = frame.note ?? "";
    const isLast = i === frames.length - 1;
    progress.textContent = `${i + 1} of ${frames.length}`;
    back.disabled = i === 0;
    next.textContent = isLast ? "↺" : "›";
    next.setAttribute("aria-label", isLast ? "Start Over" : "Next");
  };
  back.addEventListener("click", () => draw(+position.value - 1));
  next.addEventListener("click", () => draw((+position.value + 1) % frames.length));
  root.addEventListener("keydown", e => {
    if (e.metaKey || e.ctrlKey || e.altKey || !["ArrowLeft", "ArrowRight"].includes(e.key)) return;
    e.preventDefault();
    draw(+position.value + (e.key === "ArrowRight" ? 1 : -1));
  });
  return () => draw(+position.value);
}

function ticks(low, high, count = 5) {
  const rough = (high - low) / count, power = 10 ** Math.floor(Math.log10(rough));
  const step = [1, 2, 5, 10].map((unit) => unit * power).find((unit) => unit >= rough);
  const ticks = [];
  if (!(step > 0 && Number.isFinite(step))) return ticks;
  const start = Math.ceil(low / step) * step;
  for (let i = 0; i <= count + 1; i++) {
    const at = start + i * step;
    if (at > high + step / 1e6) break;
    ticks.push(Math.abs(at) < step / 1e6 ? 0 : at);
  }
  return ticks;
}

/** A function of x, drawn again whenever a control it reads moves. */
class Plot {
  #svg;
  #curves;
  #mark;
  #range;
  #names;
  #values = new Map();
  #frame = { inset: 0, width: 1, height: 1 };
  #cursor = Ink.node("path", { stroke: "var(--muted)", "stroke-width": 1 });

  constructor(svg) {
    this.#svg = svg;
    if (svg.dataset.mark) this.#mark = new Expression(svg.dataset.mark);
    this.#curves = svg.getAttribute("data-plot").split(";").filter((text) => text.trim()).slice(0, 6).map((text) => new Expression(text));
    const range = (name) => svg.getAttribute(name)?.split(",").map(Number).filter(Number.isFinite);
    this.#range = { x: range("data-x")?.length === 2 ? range("data-x") : [-10, 10], y: range("data-y")?.length === 2 ? range("data-y") : null };
    svg.setAttribute("class", `${svg.getAttribute("class") ?? ""} ohm-figure ohm-diagram`);
    svg.style.cssText = "display: block; width: 100%; height: auto";
    this.#names = (svg.getAttribute("data-names") ?? "").split(";").map((name) => name.trim());
    if (this.#names.some(Boolean) && this.#curves.length > 1) {
      const legend = document.createElement("div");
      legend.className = "ohm-legend";
      legend.append(...this.#curves.map((_, index) => {
        const name = document.createElement("span");
        name.style.setProperty("--mark", Ink.color(index));
        name.textContent = this.#names[index] ?? "";
        return name;
      }));
      svg.after(legend);
    }
    svg.addEventListener("pointermove", (event) => this.#read(event));
    svg.addEventListener("pointerleave", () => this.#cursor.remove());
  }

  /** Says each curve's value under the pointer. */
  #read(event) {
    const frame = this.#svg.getBoundingClientRect(), scale = this.#svg.viewBox.baseVal.width / frame.width;
    const { inset, width, height } = this.#frame, [left, right] = this.#range.x;
    const at = Math.min(Math.max((event.clientX - frame.left) * scale, inset), width - 8);
    const x = left + (at - inset) / (width - inset - 8) * (right - left);
    const values = this.#curves.map((curve, index) => `${this.#names[index] ? `${this.#names[index]} ` : ""}${NumberText.of(curve.value(new Map([...this.#values, ["x", x]])))}`);
    this.#cursor.setAttribute("d", `M${at},8 V${height - 26}`);
    this.#svg.append(this.#cursor);
    this.#svg.setAttribute("data-tip", [NumberText.of(x), ...values].join("\n"));
  }

  update(names, width) {
    const height = Math.min(260, Math.max(180, width * 0.5));
    this.#svg.setAttribute("viewBox", `0 0 ${width} ${height}`);
    const [left, right] = this.#range.x, points = this.#curves.map((curve) => Array.from({ length: 301 }, (_, index) => {
      const x = left + (right - left) * index / 300;
      return [x, curve.value(new Map([...names, ["x", x]]))];
    }));
    const mark = this.#mark?.value(names);
    const marked = mark >= left && mark <= right ? this.#curves.map((curve) => curve.value(new Map([...names, ["x", mark]]))) : [];
    const finite = points.flat().map(([, y]) => y).filter(Number.isFinite).sort((a, b) => a - b);
    const cut = (share) => finite[Math.floor((finite.length - 1) * share)] ?? 0;
    let [low, high] = this.#range.y ?? [cut(0.01), cut(0.99)];
    if (!this.#range.y) for (const value of marked.filter(Number.isFinite)) {
      low = Math.min(low, value);
      high = Math.max(high, value);
    }
    if (!(high > low)) [low, high] = [low - 1, high + 1];
    if (!this.#range.y) [low, high] = [low - (high - low) * 0.06, high + (high - low) * 0.06];
    const marks = ticks(low, high), label = (tick) => NumberText.of(tick, Math.abs(high) >= 10000 ? "compact" : "");
    const inset = Math.max(0, ...marks.map((tick) => Ink.width(label(tick), "11.5px -apple-system"))) + 8;
    this.#frame = { inset, width, height };
    this.#values = names;
    const place = ([x, y]) => [inset + (x - left) / (right - left) * (width - inset - 8), height - 26 - (y - low) / (high - low) * (height - 36)];
    const parts = [];
    for (const tick of marks) {
      const y = place([0, tick])[1];
      parts.push(Ink.node("path", { d: `M${inset},${y} H${width - 8}`, stroke: "var(--border)", "stroke-width": tick === 0 ? 1.4 : 0.6 }),
        Ink.node("text", { x: inset - 6, y: y + 4, class: "label", "text-anchor": "end" }, label(tick)));
    }
    for (const tick of ticks(left, right, Math.min(8, width / 70))) {
      parts.push(Ink.node("text", { x: place([tick, 0])[0], y: height - 6, class: "label", "text-anchor": "middle" }, NumberText.of(tick)));
    }
    points.forEach((curve, index) => {
      let path = "", drawing = false;
      for (const point of curve) {
        const [x, y] = place(point), shows = Number.isFinite(y) && y > -height && y < height * 2;
        if (shows) path += `${drawing ? "L" : "M"}${x.toFixed(1)},${y.toFixed(1)}`;
        drawing = shows;
      }
      parts.push(Ink.node("path", { d: path, fill: "none", stroke: Ink.color(index), "stroke-width": 2, "stroke-linejoin": "round" }));
    });
    marked.forEach((value, index) => {
      if (!Number.isFinite(value) || value < low || value > high) return;
      const [x, y] = place([mark, value]);
      if (!index) parts.push(Ink.node("path", { d: `M${x},10 V${height - 26}`, stroke: "var(--muted)", "stroke-dasharray": "3 4" }));
      parts.push(Ink.node("circle", { cx: x, cy: y, r: 4.5, fill: Ink.color(index), stroke: "var(--fg)", "stroke-width": 1.5,
        "data-tip": [NumberText.of(mark), label(value)].join(" · ") }));
    });
    this.#svg.replaceChildren(...parts);
  }
}

/** Only the worker sees the program. Its output goes through exactly the same
 * parser as the initial reply. There is no message route from it to Swift. */
class Program {
  #worker;
  #timer;
  #heartbeat;
  #ping = false;
  #pending;
  #next = [];
  #frame;
  #lifetime = new AbortController();
  #root;
  #output;
  #ready;
  #failed;
  #colors;
  #running = false;
  state;

  constructor(root, colors, state, failed) {
    this.#root = root;
    this.#colors = colors;
    this.state = state;
    this.#failed = failed;
    this.#output = root.querySelector("[data-output]") ?? root.appendChild(document.createElement("div"));
  }

  async start(source) {
    if (self.origin !== "null") throw new Error("Expected isolated drawing");
    const body = `"use strict";
      // An isolated WebKit content world may bypass the page CSP. WebKit's
      // offline rules are mandatory. Remove network APIs at their definitions
      // too, including inherited methods, before evaluating any drawing.
      for (const name of ["Worker", "SharedWorker", "fetch", "XMLHttpRequest", "WebSocket",
        "WebTransport", "EventSource", "importScripts", "BroadcastChannel", "RTCPeerConnection"]) {
        for (let owner = self; owner; owner = Object.getPrototypeOf(owner)) {
          if (Object.hasOwn(owner, name)) Object.defineProperty(owner, name, { value: undefined, configurable: false });
        }
      }
      ${ticks.toString()}
      let state, canvas;
      onmessage = ({data}) => {
        if (data === null) return postMessage(null);
        state ??= data.saved ? JSON.parse(data.saved) : {};
        canvas ??= data.canvas;
        const {width, values, event, colors, reducedMotion, time} = data;
        let again = false;
        const animate = () => { again = true; };
        const html = (() => {
          ${source}
        })();
        postMessage({ html, state: JSON.stringify(state), again });
      };`;
    const url = URL.createObjectURL(new Blob([body], { type: "text/javascript" }));
    try { this.#worker = new Worker(url); } finally { URL.revokeObjectURL(url); }
    this.#worker.onerror = (event) => this.#fail(event.message);
    this.#worker.onmessage = ({data}) => {
      if (!this.#running) return;
      if (data === null && this.#ping) {
        this.#ping = false;
        return;
      }
      if (!this.#pending || !data || typeof data.state !== "string" || data.state.length > 65536 ||
          (data.html != null && typeof data.html !== "string")) return this.#fail("Invalid drawing");
      clearTimeout(this.#timer);
      this.#pending = false;
      this.state = data.state;
      try {
        if (data.html != null) this.#output.replaceChildren(document.importNode(Cleaner.nodes(data.html), true));
      } catch { return this.#fail("Invalid output"); }
      this.#ready?.(true);
      this.#ready = null;
      if (this.#next.length) this.#send(this.#next.shift());
      else if (data.again === true) this.#frame = requestAnimationFrame(() => this.#send({ type: "frame" }));
    };
    const surface = this.#root.querySelector("canvas");
    const canvas = surface?.transferControlToOffscreen();
    const ready = new Promise((resolve) => { this.#ready = resolve; });
    this.#running = true;
    // A timer or a promise in the program can also hang between input events.
    this.#heartbeat = setInterval(() => {
      if (this.#pending) return;
      if (this.#ping) return this.#fail("Drawing timed out");
      this.#ping = true;
      this.#worker.postMessage(null);
    }, 2000);
    this.#send({ type: "start" }, canvas);
    const handle = (e) => {
      if (!e.isTrusted) return;
      const target = e.target.closest("[data-action], canvas, input, select, textarea");
      if (!target || !this.#root.contains(target)) return;
      if (e.type.startsWith("pointer") && target.localName !== "canvas" && !target.hasAttribute("data-drag")) return;
      if (e.type === "pointerdown") target.setPointerCapture(e.pointerId);
      const box = target.getBoundingClientRect();
      this.#send({ type: e.type, action: target.dataset.action ?? target.name, key: e.key, buttons: e.buttons,
        x: (e.clientX - box.left) * (target.width || box.width) / box.width,
        y: (e.clientY - box.top) * (target.height || box.height) / box.height });
    };
    for (const name of ["click", "input", "keydown", "pointerdown", "pointermove", "pointerup", "pointercancel"]) {
      this.#root.addEventListener(name, handle, { signal: this.#lifetime.signal });
    }
    return ready;
  }

  refresh(colors) {
    this.#colors = colors ?? this.#colors;
    this.#send({type: "resize"});
  }

  #send(event, canvas) {
    if (!this.#running) return;
    cancelAnimationFrame(this.#frame);
    if (this.#pending) {
      if (["pointermove", "resize", "input"].includes(event.type) && this.#next.at(-1)?.type === event.type) this.#next.pop();
      this.#next.push(event);
      return;
    }
    this.#pending = true;
    const fields = [...this.#root.querySelectorAll("input[name], select[name], textarea[name]")];
    const values = Object.fromEntries(fields.filter((e) => e.type !== "radio" || e.checked)
      .map((e) => [e.name, e.type === "checkbox" ? e.checked : /^(range|number)$/.test(e.type) ? e.valueAsNumber : e.value]));
    this.#worker.postMessage({ event, values, canvas, colors: this.#colors, width: this.#root.clientWidth,
      time: performance.now(), reducedMotion: matchMedia("(prefers-reduced-motion: reduce)").matches,
      saved: event.type === "start" ? this.state : undefined }, canvas ? [canvas] : []);
    this.#timer = setTimeout(() => this.#fail("Drawing timed out"), 2000);
  }

  #fail(reason) {
    if (!this.#running) return;
    this.#failed(reason);
    this.stop();
  }

  stop() {
    this.#running = false;
    clearInterval(this.#heartbeat);
    this.#worker?.terminate();
    this.#lifetime.abort();
    cancelAnimationFrame(this.#frame);
    clearTimeout(this.#timer);
    this.#ready?.(false);
  }
}

/** Runs a fragment shader written as on Shadertoy, `mainImage` and all, for what only the GPU draws in time, such as
 * traced rays. It keeps to what the GPU manages, and rests when nothing changes or no one can see it. */
class Shader {
  static #vertex = `#version 300 es
    void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 4. - 1., 0., 1.); }`;
  /** Enough samples that more show no difference. */
  static #samples = 1200;

  #canvas;
  #source;
  #names;
  #values;
  #gl;
  #program;
  #present;
  #average;
  #light;
  #format;
  #sync;
  #frame;
  #late = 0;
  #scale = Math.max(1, devicePixelRatio);
  #count = 0;
  #start = performance.now();
  #orbit = [0, 0];
  #pointer = [0, 0, 0, 0];
  #isSeen = true;
  #observer = new IntersectionObserver(([entry]) => { this.#isSeen = entry.isIntersecting; if (this.#isSeen) this.#wake(); });

  /** `names` answers what the visual's inputs hold now, which are uniforms under their names. */
  constructor(canvas, source, names) {
    this.#canvas = canvas;
    // What Ohm declares itself, which shaders from elsewhere often declare again.
    this.#source = source.replace(/^[ \t]*(#version.*|precision\s.*;|uniform\s+\w+\s+\w+\s*;)[ \t]*$/gm, "");
    this.#names = names;
    this.#average = canvas.hasAttribute("data-average");
    this.#gl = canvas.getContext("webgl2", { antialias: false, alpha: false, powerPreference: "high-performance" });
    if (!this.#gl) throw new Error("WebGL is not available");
    this.#build();
    canvas.tabIndex = 0;
    if (canvas.hasAttribute("aria-label")) canvas.setAttribute("role", "img");
    canvas.addEventListener("pointerdown", (event) => {
      canvas.setPointerCapture(event.pointerId);
      this.#point(event, true);
    });
    canvas.addEventListener("pointermove", (event) => { if (event.buttons) this.#point(event); });
    canvas.addEventListener("keydown", (event) => {
      const step = { ArrowLeft: [-0.1, 0], ArrowRight: [0.1, 0], ArrowUp: [0, 0.1], ArrowDown: [0, -0.1] }[event.key];
      if (!step) return;
      event.preventDefault();
      this.#turn(...step);
    });
    canvas.addEventListener("webglcontextlost", (event) => { event.preventDefault(); cancelAnimationFrame(this.#frame); this.#frame = null; });
    canvas.addEventListener("webglcontextrestored", () => { this.#build(); this.changed(); });
    this.#observer.observe(canvas);
    this.changed();
  }

  /** What it draws is another picture now, so nothing drawn before counts. */
  changed() {
    this.#count = 0;
    this.#values = this.#names();
    this.#wake();
  }

  stop() {
    this.#observer.disconnect();
    cancelAnimationFrame(this.#frame);
    this.#isSeen = false;
    this.#gl.getExtension("WEBGL_lose_context")?.loseContext();
  }

  #build() {
    const inputs = [...this.#names().keys()].filter((name) => /^[a-z]\w*$/i.test(name));
    this.#sync = null;
    this.#program = this.#link(`#version 300 es
      precision highp float; precision highp int;
      uniform vec3 iResolution; uniform float iTime; uniform int iFrame; uniform vec4 iMouse; uniform vec2 iOrbit;
      ${inputs.map((name) => `uniform float ${name};`).join(" ")}
      out vec4 ohm_color;
      uint ohm_seed;
      uint ohm_mix(uint value) {
        value = value * 747796405u + 2891336453u;
        value = ((value >> ((value >> 28u) + 4u)) ^ value) * 277803737u;
        return (value >> 22u) ^ value;
      }
      float random() { ohm_seed = ohm_mix(ohm_seed); return float(ohm_seed) / 4294967296.; }
      vec3 orbit(vec3 eye, vec3 target) {
        vec3 arm = eye - target;
        float reach = length(arm), turn = atan(arm.x, arm.z) - iOrbit.x;
        float rise = clamp(asin(arm.y / reach) + iOrbit.y, -1.5, 1.5);
        return target + reach * vec3(cos(rise) * sin(turn), sin(rise), cos(rise) * cos(turn));
      }
      #line 1
      ${this.#source}
      void main() {
        ohm_seed = ohm_mix(uint(gl_FragCoord.x) + ohm_mix(uint(gl_FragCoord.y) + ohm_mix(uint(iFrame))));
        vec4 color = vec4(0., 0., 0., 1.);
        mainImage(color, gl_FragCoord.xy);
        // One sample that isn’t a number would keep its pixel black for good.
        ohm_color = vec4(any(isnan(color.rgb)) || any(isinf(color.rgb)) ? vec3(0.) : color.rgb, 1.);
      }`);
    if (!this.#average) return;
    // Light adds up in even steps, and is told in the eye's only once it is shown.
    if (!this.#gl.getExtension("EXT_color_buffer_float")) throw new Error("This GPU can’t average frames");
    this.#present = this.#link(`#version 300 es
      precision highp float; uniform sampler2D light; out vec4 color;
      void main() {
        vec3 c = clamp(texelFetch(light, ivec2(gl_FragCoord.xy), 0).rgb, 0., 1.);
        color = vec4(mix(12.92 * c, 1.055 * pow(c, vec3(1. / 2.4)) - .055, step(.0031308, c)), 1.);
      }`);
    this.#gl.bindTexture(this.#gl.TEXTURE_2D, this.#gl.createTexture());
    this.#light = this.#gl.createFramebuffer();
    // Half as many bits stop telling late samples apart, but every GPU can add them up.
    this.#format = this.#gl.getExtension("EXT_float_blend") ? [this.#gl.RGBA32F, this.#gl.FLOAT] : [this.#gl.RGBA16F, this.#gl.HALF_FLOAT];
    this.#gl.blendFunc(this.#gl.CONSTANT_ALPHA, this.#gl.ONE_MINUS_CONSTANT_ALPHA);
  }

  #link(fragment) {
    const gl = this.#gl, program = gl.createProgram();
    for (const [type, source] of [[gl.VERTEX_SHADER, Shader.#vertex], [gl.FRAGMENT_SHADER, fragment]]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader) || "The shader doesn’t compile");
      gl.attachShader(program, shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program) || "The shader doesn’t link");
    return program;
  }

  get #moves() { return /\biTime\b/.test(this.#source) && !matchMedia("(prefers-reduced-motion: reduce)").matches; }

  #wake() {
    if (this.#isSeen && !this.#gl.isContextLost()) this.#frame ??= requestAnimationFrame(() => this.#draw());
  }

  #draw() {
    this.#frame = null;
    const gl = this.#gl;
    if (this.#sync && gl.getSyncParameter(this.#sync, gl.SYNC_STATUS) !== gl.SIGNALED) {
      // The GPU is still at the last frame. A picture that keeps being late gets fewer pixels.
      if (++this.#late > 6 && this.#scale > 0.5) {
        this.#scale = Math.max(0.5, this.#scale * 0.75);
        this.#late = 0;
        this.#count = 0;
      }
      return this.#wake();
    }
    this.#late = Math.max(0, this.#late - 0.5);
    const width = Math.max(1, Math.round(this.#canvas.clientWidth * this.#scale));
    const height = Math.max(1, Math.round(this.#canvas.clientHeight * this.#scale));
    if (this.#canvas.width !== width || this.#canvas.height !== height) {
      Object.assign(this.#canvas, { width, height });
      this.#count = 0;
    }
    gl.viewport(0, 0, width, height);
    if (this.#average && !this.#count) {
      gl.texImage2D(gl.TEXTURE_2D, 0, this.#format[0], width, height, 0, gl.RGBA, this.#format[1], null);
      // A texture this precise can’t be smoothed, and one that asks to be reads as black.
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.#light);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, gl.getParameter(gl.TEXTURE_BINDING_2D), 0);
    }
    gl.useProgram(this.#program);
    const at = (name) => gl.getUniformLocation(this.#program, name);
    gl.uniform3f(at("iResolution"), width, height, 1);
    gl.uniform1f(at("iTime"), this.#moves ? (performance.now() - this.#start) / 1000 : 0);
    gl.uniform1i(at("iFrame"), this.#count);
    gl.uniform2f(at("iOrbit"), ...this.#orbit);
    gl.uniform4f(at("iMouse"), ...this.#pointer.map((value) => value * this.#scale));
    for (const [name, value] of this.#values) if (at(name)) gl.uniform1f(at(name), value);
    if (this.#average) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.#light);
      gl.enable(gl.BLEND);
      gl.blendColor(0, 0, 0, 1 / (this.#count + 1));
    }
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    if (this.#average) {
      gl.disable(gl.BLEND);
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      gl.useProgram(this.#present);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    }
    if (this.#sync) gl.deleteSync(this.#sync);
    this.#sync = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
    gl.flush();
    this.#count += 1;
    if (this.#average ? this.#count < Shader.#samples : this.#moves) this.#wake();
  }

  #point(event, isPress = false) {
    const [x, y] = [event.offsetX, this.#canvas.clientHeight - event.offsetY];
    if (isPress) this.#pointer = [x, y, x, y];
    else this.#turn((x - this.#pointer[0]) * 0.01, (this.#pointer[1] - y) * 0.01);
    this.#pointer[0] = x;
    this.#pointer[1] = y;
  }

  #turn(right, up) {
    this.#orbit = [this.#orbit[0] + right, Math.min(1.5, Math.max(-1.5, this.#orbit[1] + up))];
    this.changed();
  }
}

/** One visual in the page. */
class Visual {
  #root = document.getElementById("ohm-root");
  #style = document.getElementById("ohm-theme");
  #tip = document.createElement("div");
  #outputs = [];
  #height = 0;
  #width = 0;
  #measured = 0;
  #redraws = [];
  #save;
  #generation = 0;
  #request;
  #program;
  #shaders = [];

  constructor() {
    this.#tip.id = "ohm-tip";
    document.addEventListener("click", (event) => this.#click(event), true);
    for (const name of ["input", "click", "toggle", "pointerup", "keydown"]) {
      this.#root.addEventListener(name, (event) => {
        if (!event.isTrusted || !Visual.#chat) return;
        clearTimeout(this.#save);
        this.#save = setTimeout(() => this.#post({ state: this.state() }), 300);
      }, true);
    }
    document.addEventListener("keydown", (event) => this.#key(event), true);
    document.addEventListener("input", (event) => this.#input(event), true);
    document.addEventListener("pointermove", (event) => this.#point(event), true);
    document.addEventListener("pointerleave", () => this.#tip.classList.remove("shown"), true);
    document.addEventListener("dragstart", (event) => event.preventDefault(), true);
    new ResizeObserver(() => this.#resized()).observe(this.#root);
  }

  // Actions - Rendering

  /** Shows `source`, answering what the chat needs to know about it. */
  async render({ source, kind, theme, state, moments, full, map, generation: request }) {
    this.clear();
    this.#request = request;
    const generation = this.#generation, scripts = [];
    this.theme(theme);
    document.documentElement.classList.toggle("ohm-full", Boolean(full));
    if (map && !WorldMap.world) WorldMap.load(JSON.parse(map));
    this.#outputs = [];
    this.#redraws = [];
    this.#tip.classList.remove("shown");
    this.#width = this.#root.clientWidth;
    if (kind === "mermaid") {
      const holder = document.createElement("pre");
      holder.className = "mermaid";
      holder.textContent = source;
      this.#root.replaceChildren(holder);
      if (!this.#diagram(holder)) return { failure: "diagram" };
    } else {
      this.#root.replaceChildren(document.importNode(Cleaner.nodes(source, kind === "html" ? scripts : null), true));
      if (kind === "html") this.#settle(full);
      for (const holder of this.#root.querySelectorAll("pre.mermaid, pre > code.language-mermaid, [data-diagram]")) this.#diagram(holder);
    }
    try {
      for (const canvas of this.#root.querySelectorAll("canvas[data-shader]")) {
        this.#shaders.push(new Shader(canvas, scripts.shaders?.[canvas.dataset.shader] ?? "", () => this.#names()));
      }
    } catch (error) { return { failure: "program", reason: error.message }; }
    if (!scripts.length && !this.#root.querySelector("*:not(style)") && !this.#root.textContent.trim()) return { failure: "empty" };
    for (const figure of this.#root.querySelectorAll("[data-map]")) this.#map(figure);
    for (const table of this.#root.querySelectorAll("table")) this.#table(table);
    for (const strip of this.#root.querySelectorAll("[data-spark]")) {
      const series = strip.dataset.spark.split(",").map(Number);
      if (series.length < 2 || !series.every(Number.isFinite)) continue;
      const low = Math.min(...series), span = Math.max(...series) - low || 1;
      const points = series.map((v, i) => [3 + i * 114 / (series.length - 1), 25 - (v - low) * 22 / span]);
      const svg = Ink.canvas(120, 28, strip.getAttribute("aria-label") || series.join(", "));
      svg.append(Ink.node("polyline", { points: points.join(" "), stroke: "currentColor", "stroke-width": 1.7, fill: "none" }),
        Ink.node("circle", { cx: 117, cy: points.at(-1)[1], r: 2.8, fill: "currentColor" }));
      strip.replaceChildren(svg);
    }
    for (const link of this.#root.querySelectorAll("a[href^='http' i]")) link.setAttribute("title", link.getAttribute("href"));
    this.#tabs();
    this.#bind();
    if (moments) this.#moments();
    // There is no chat to ask in a tab.
    if (!Visual.#chat) for (const button of this.#root.querySelectorAll("[data-ask]")) button.hidden = true;
    let steps;
    try { steps = [...this.#root.querySelectorAll("[data-steps]")].map(walkthrough); }
    catch { return { failure: "program", reason: "data-steps needs JSON frames with cells" }; }
    if (state) this.#restore(state);
    for (const draw of steps) draw();
    if (scripts.length) {
      let error = null;
      this.#program = new Program(this.#root, theme.values, state?.program, (reason) => { error = reason; });
      try {
        if (!await this.#program.start(scripts.join("\n"))) return { failure: "program", reason: error };
      } catch {
        this.#program.stop();
        return { failure: "program" };
      }
      if (generation !== this.#generation) return null;
    }
    this.#update();
    if (!full) for (const [side, next] of [["top", "firstElementChild"], ["bottom", "lastElementChild"]]) this.#trim(side, next);
    this.#root.append(this.#tip);
    await Promise.all([...this.#root.querySelectorAll("img")].map((image) => image.decode().catch(() => {})));
    if (generation !== this.#generation) return null;
    for (const scroller of this.#root.querySelectorAll(".ohm-scroll")) this.#hint(scroller);
    this.#height = 0;
    this.#resized();
    const drawings = [...this.#root.querySelectorAll("svg")].filter((svg) => !svg.closest("button, a, .ohm-icon"));
    return {
      height: this.#height,
      width: this.#root.clientWidth,
      drawing: drawings.length === 1,
      moving: document.getAnimations().some((animation) => animation.effect?.getTiming().iterations === Infinity)
        || Boolean(this.#root.querySelector("animate, animateTransform, animateMotion, set")),
    };
  }

  theme({ scheme, values }) {
    const rules = Object.entries(values).map(([name, value]) => `--${name}: ${value} !important;`).join("");
    this.#program?.refresh(values);
    this.#style.textContent = `:root { color-scheme: ${scheme} !important; ${rules} }`;
  }

  clear() {
    clearTimeout(this.#save);
    this.#generation += 1;
    this.#request = null;
    this.#program?.stop();
    this.#program = null;
    for (const shader of this.#shaders) shader.stop();
    this.#shaders = [];
    this.#root.replaceChildren();
  }

  /** Takes out what would show as a box in the chat: page-sized heights, scrollers, and one card around it all. */
  #settle(full) {
    const viewport = /(-?\d*\.?\d+)([sdl]?v(?:h|b|max))\b/gi;
    const fit = (style) => {
      for (const name of [...style]) {
        const value = style.getPropertyValue(name);
        if (!viewport.test(value)) continue;
        viewport.lastIndex = 0;
        if (/height|block-size/.test(name) && /^\s*-?(9\d|100)/.test(value)) style.setProperty(name, name.startsWith("max") ? "none" : "auto", "important");
        else style.setProperty(name, value.replace(viewport, (_, amount) => `${amount * 6}px`), style.getPropertyPriority(name));
      }
      if (style.position === "fixed" || style.position === "sticky") style.position = style.position === "fixed" ? "absolute" : "static";
    };
    const walk = (rules) => { for (const rule of rules) { if (rule.style) fit(rule.style); if (rule.cssRules) walk(rule.cssRules); } };
    if (!full) {
      for (const sheet of this.#root.querySelectorAll("style")) if (sheet.sheet) walk(sheet.sheet.cssRules);
      for (const element of this.#root.querySelectorAll("[style]")) fit(element.style);
    }
    // Headings keep to the chat's sizes; a large number that isn't one stays large.
    const base = parseFloat(getComputedStyle(this.#root).fontSize);
    for (const heading of full ? [] : this.#root.querySelectorAll("h1, h2, h3")) {
      const size = base * { h1: 1.43, h2: 1.29, h3: 1.14 }[heading.localName];
      if (parseFloat(getComputedStyle(heading).fontSize) <= size * 1.1) continue;
      heading.style.setProperty("font-size", `${size}px`, "important");
      heading.style.setProperty("line-height", "1.3", "important");
    }
    for (const element of this.#root.querySelectorAll("*")) {
      const style = getComputedStyle(element);
      if (!full && /auto|scroll/.test(style.overflowY) && element.scrollHeight > element.clientHeight + 1 && style.display !== "inline") {
        element.style.setProperty("max-height", "none", "important");
        if (element.scrollHeight > element.clientHeight + 1) element.style.setProperty("height", "auto", "important");
      }
    }
    this.#unwrap(this.#root, 0);
  }

  /** Fades the side of a wide table or diagram that has more, and starts a diagram at its first box. */
  #hint(scroller) {
    const start = Number(scroller.querySelector("svg")?.dataset.start);
    if (start) scroller.scrollLeft = scroller.scrollWidth * start - scroller.clientWidth / 2;
    const show = () => {
      const hidden = scroller.scrollWidth - scroller.clientWidth;
      scroller.classList.toggle("more-before", scroller.scrollLeft > 2);
      scroller.classList.toggle("more-after", scroller.scrollLeft < hidden - 2);
    };
    scroller.addEventListener("scroll", show, { passive: true });
    new ResizeObserver(show).observe(scroller);
    show();
  }

  /** Lets the chat alone decide what lies above and below the visual. */
  #trim(side, next) {
    const sibling = side === "top" ? "nextElementSibling" : "previousElementSibling";
    for (let at = this.#root[next]; at; at = at[next]) {
      while (at && (at.localName === "style" || at.hidden)) at = at[sibling];
      if (!(at instanceof HTMLElement)) return;
      at.style.setProperty(`margin-${side}`, "0", "important");
      const style = getComputedStyle(at);
      if (style.display !== "block" || parseFloat(style.getPropertyValue(`padding-${side}`)) || parseFloat(style.getPropertyValue(`border-${side}-width`))) return;
    }
  }

  #unwrap(parent, depth) {
    const children = [...parent.children].filter((child) => child.localName !== "style" && child.id !== "ohm-tip");
    const [only] = children, bare = [...parent.childNodes].some((node) => node.nodeType === Node.TEXT_NODE && node.data.trim());
    if (depth > 3 || children.length !== 1 || bare || !(only instanceof HTMLElement) || !["div", "section", "main", "article", "figure"].includes(only.localName)) return;
    const style = getComputedStyle(only), ground = this.#luminance(style.backgroundColor), ink = this.#luminance(style.color, true);
    const dark = getComputedStyle(document.documentElement).colorScheme === "dark";
    const readable = !ink || (dark ? ink.light > 0.45 : ink.light < 0.5);
    const plain = style.backgroundImage === "none" && (!ground || ground.gray);
    if (plain && readable) {
      const bare = { background: "none", border: "0", "box-shadow": "none", outline: "0", "border-radius": "0", margin: "0", padding: "0", "max-width": "none", width: "auto", "min-height": "0", "backdrop-filter": "none" };
      for (const [name, value] of Object.entries(bare)) only.style.setProperty(name, value, "important");
      this.#unwrap(only, depth + 1);
    }
  }

  /** How light a color is and whether it is close to gray, or nil when it is clear. */
  #luminance(color) {
    const context = (Visual.swatch ??= new OffscreenCanvas(1, 1).getContext("2d", { willReadFrequently: true }));
    context.clearRect(0, 0, 1, 1);
    context.fillStyle = color;
    context.fillRect(0, 0, 1, 1);
    const [red, green, blue, alpha] = context.getImageData(0, 0, 1, 1).data;
    if (!alpha) return null;
    return { light: (0.2126 * red + 0.7152 * green + 0.0722 * blue) / 255, gray: Math.max(red, green, blue) - Math.min(red, green, blue) < 28 };
  }

  #diagram(holder) {
    const source = holder.textContent, figure = document.createElement("figure"), drawing = Diagram.drawing(source, this.#width);
    if (!drawing) return false;
    figure.className = "ohm-scroll";
    figure.append(drawing);
    (holder.localName === "code" ? holder.parentElement : holder).replaceWith(figure);
    this.#redraws.push(() => { const next = Diagram.drawing(source, this.#width); if (next) figure.replaceChildren(next); });
    return true;
  }

  #map(figure) {
    let spec = null;
    try { spec = JSON.parse(figure.getAttribute("data-map")); } catch { return; }
    if (!WorldMap.world || !spec || typeof spec !== "object") return;
    const caption = figure.querySelector("figcaption");
    const redraw = () => figure.replaceChildren(WorldMap.drawing(spec, figure.clientWidth || this.#width), ...(caption ? [caption] : []));
    redraw();
    this.#redraws.push(redraw);
  }

  // Actions - Controls

  #table(table) {
    if (!table.closest(".ohm-scroll")) {
      const scroller = document.createElement("div");
      scroller.className = "ohm-scroll";
      table.replaceWith(scroller);
      scroller.append(table);
    }
    const headers = table.tHead?.rows.length === 1 ? [...table.tHead.rows[0].cells] : [], body = table.tBodies[0];
    if (body && table.hasAttribute("data-chart")) this.#bars(table, headers, body);
    if (!body || body.rows.length < 3 || table.getAttribute("data-sort") === "off" || table.querySelector("tbody [rowspan], tbody [colspan]")) return;
    for (const header of headers) {
      if (header.colSpan > 1 || !header.textContent.trim()) continue;
      header.classList.add("ohm-sort");
      header.tabIndex = 0;
      header.setAttribute("role", "columnheader");
      header.setAttribute("aria-sort", "none");
    }
  }

  /** A numeric column as bars in the table's current order, including filters. */
  #bars(table, headers, body) {
    const read = (cell) => NumberText.sortKey(cell?.dataset.value ?? cell?.textContent ?? "");
    const columns = headers.filter((header, i) => i > 0 && [...body.rows].some((row) => typeof read(row.cells[i]) === "number"));
    if (!columns.length) return;
    const view = document.createElement("div"), select = document.createElement("select");
    select.setAttribute("aria-label", table.getAttribute("aria-label") || "Chart");
    select.add(new Option("Table", ""));
    for (const column of columns) select.add(new Option(column.textContent.trim(), column.cellIndex));
    const scroller = table.closest(".ohm-scroll");
    scroller.before(select, view);
    const draw = () => {
      view.hidden = !select.value;
      scroller.hidden = !!select.value;
      if (view.hidden) return;
      const rows = [...body.rows].filter((row) => !row.hidden);
      const points = rows.map((row) => read(row.cells[select.value]));
      const numbers = points.filter(Number.isFinite);
      const low = Math.min(0, ...numbers), high = Math.max(0, ...numbers);
      const scale = (value) => (value - low) / (high - low || 1) * 100;
      view.replaceChildren(...rows.map((row, i) => {
        const line = document.createElement("div"), label = document.createElement("span"), mark = document.createElement("div");
        const value = points[i], text = row.cells[select.value]?.textContent.trim();
        line.className = "ohm-bar";
        label.textContent = row.cells[0].textContent.trim();
        if (Number.isFinite(value)) {
          const from = scale(Math.min(0, value)), to = scale(Math.max(0, value));
          mark.style.background = `linear-gradient(to right, transparent ${from}%, var(--chart-${value < 0 ? 2 : 1}) ${from}% ${to}%, transparent ${to}%)`;
        }
        line.append(label, mark, text || "–");
        return line;
      }));
    };
    select.addEventListener("change", draw);
    new MutationObserver(draw).observe(body, { subtree: true, attributes: true, attributeFilter: ["hidden"], childList: true });
    this.#outputs.push(draw);
  }

  #sort(header, direction) {
    const table = header.closest("table"), body = table.tBodies[0], column = header.cellIndex;
    const next = direction ?? (header.getAttribute("aria-sort") === "ascending" ? "descending" : "ascending");
    for (const other of table.tHead.rows[0].cells) if (other.classList.contains("ohm-sort")) other.setAttribute("aria-sort", "none");
    header.setAttribute("aria-sort", next);
    const order = next === "ascending" ? 1 : -1;
    const rows = [...body.rows].map((row) => {
      const cell = row.cells[column];
      return { row, key: NumberText.sortKey(cell?.getAttribute("data-value") ?? cell?.textContent ?? "") };
    });
    rows.sort((a, b) => order * (typeof a.key === "number" && typeof b.key === "number" ? a.key - b.key
      : typeof a.key === typeof b.key ? String(a.key).localeCompare(String(b.key)) : typeof a.key === "number" ? -1 : 1));
    body.append(...rows.map(({ row }) => row));
  }

  #target(element, name) {
    const id = element.getAttribute(name)?.replace(/^#/, "");
    return id ? this.#root.querySelector(`#${CSS.escape(id)}`) : null;
  }

  #tabs() {
    const seen = new Set();
    for (const button of this.#root.querySelectorAll("[data-show]")) {
      const strip = button.parentElement;
      if (seen.has(strip)) continue;
      seen.add(strip);
      const buttons = [...strip.querySelectorAll("[data-show]")];
      this.#show(buttons.find((each) => each.getAttribute("aria-selected") === "true") ?? button);
    }
  }

  #show(button) {
    for (const other of button.parentElement.querySelectorAll("[data-show]")) {
      other.setAttribute("aria-selected", String(other === button));
      this.#target(other, "data-show")?.toggleAttribute("hidden", other !== button);
    }
    this.#target(button, "data-show")?.removeAttribute("hidden");
  }

  #filter(field) {
    const target = this.#target(field, "data-filter"), wanted = field.value.trim().toLowerCase();
    const table = target?.localName === "table" ? target : target?.querySelector("table");
    for (const row of table ? table.tBodies[0]?.rows ?? [] : target?.children ?? []) row.hidden = !row.textContent.toLowerCase().includes(wanted);
  }

  #names() {
    const names = new Map();
    for (const field of this.#root.querySelectorAll("input[name], select[name]")) {
      if (field.type === "radio" && !field.checked) continue;
      names.set(field.name, field.type === "checkbox" ? +field.checked : Number(field.value));
    }
    return names;
  }

  #bind() {
    const attempt = (make) => { try { this.#outputs.push(make()); } catch { /* An attribute Ohm can't read leaves its element as written. */ } };
    for (const output of this.#root.querySelectorAll("[data-value]:not(td, th)")) attempt(() => {
      const expression = new Expression(output.getAttribute("data-value")), style = output.getAttribute("data-format") ?? "";
      return (names) => { output.textContent = NumberText.of(expression.value(names), style); };
    });
    for (const element of this.#root.querySelectorAll("[data-set]")) attempt(() => {
      const pairs = element.getAttribute("data-set").split(";").filter((text) => text.trim()).map((text) => {
        const [, name, value] = /^\s*(--[\w-]+)\s*:\s*(.+)$/.exec(text) ?? [];
        return [name, new Expression(value)];
      });
      return (names) => { for (const [name, expression] of pairs) element.style.setProperty(name, String(expression.value(names))); };
    });
    for (const svg of this.#root.querySelectorAll("svg[data-plot]")) attempt(() => { const plot = new Plot(svg); return (names) => plot.update(names, this.#width); });
  }

  #update() {
    for (const shader of this.#shaders) shader.changed();
    if (!this.#outputs.length) return;
    const names = this.#names();
    for (const output of this.#outputs) output(names);
  }

  /** Makes a video's times seek to them, with the card each one heads. */
  #moments() {
    const time = /^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})$/, found = [];
    for (const element of this.#root.querySelectorAll("*")) {
      if (element.childElementCount || element.closest("a, button, svg")) continue;
      const parts = time.exec(element.textContent.trim());
      if (parts) found.push({ element, seconds: (+(parts[1] ?? 0)) * 3600 + +parts[2] * 60 + +parts[3] });
    }
    const holds = (box) => found.filter(({ element }) => box.contains(element)).length;
    for (const { element, seconds } of found) {
      let card = element;
      while (card.parentElement !== this.#root && holds(card.parentElement) === 1) card = card.parentElement;
      if (found.length === 1 || card.querySelector("a, button, input") || card.localName === "td") card = element;
      card.classList.add("ohm-moment");
      card.setAttribute("data-moment", seconds);
      card.setAttribute("role", "link");
      card.tabIndex = 0;
    }
  }

  // Actions - Input

  static #chat = window.webkit?.messageHandlers?.ohmVisual;
  #post(message) { Visual.#chat?.postMessage({ generation: this.#request, ...message }); }

  /** Every request a visual can make starts here, with a press only a person can make. */
  #click(event) {
    if (!event.isTrusted) return;
    const at = event.composedPath().find((node) => node instanceof Element && node.matches("a, button, [data-ask], [data-show], [data-moment], .ohm-sort"));
    if (!at || !this.#root.contains(at)) return;
    const link = at.closest("a");
    if (link) {
      if (Visual.#chat) event.preventDefault();
      else Object.assign(link, { target: "_blank", rel: "noopener noreferrer" });
      const href = (link.getAttribute("href") ?? link.getAttribute("xlink:href") ?? "").trim();
      if (/^https?:\/\//i.test(href)) this.#post({ open: href });
      else if (href.startsWith("#") && href.length > 1) this.#root.querySelector(`#${CSS.escape(href.slice(1))}`)?.scrollIntoView({ block: "nearest" });
    }
    if (at.classList.contains("ohm-sort")) this.#sort(at);
    else if (at.hasAttribute("data-show")) this.#show(at);
    else if (at.hasAttribute("data-moment")) this.#post({ seek: Number(at.getAttribute("data-moment")) });
    else if (at.hasAttribute("data-ask")) {
      const fields = new Map([...this.#root.querySelectorAll("[name]")].filter((field) => field.type !== "radio" || field.checked).map((field) => [field.name ?? field.getAttribute("name"), field.value ?? field.textContent]));
      const prompt = at.getAttribute("data-ask").replace(/\{(\w+)\}/g, (text, name) => fields.get(name) ?? text).trim();
      if (prompt) this.#post({ ask: prompt.slice(0, 2000) });
    }
  }

  #key(event) {
    const at = event.target;
    if (!event.isTrusted || !(at instanceof HTMLElement || at instanceof SVGElement)) return;
    if ((event.key === "Enter" || event.key === " ") && at.matches(".ohm-sort, [data-moment]")) {
      event.preventDefault();
      if (at.matches(".ohm-sort")) this.#sort(at);
      else this.#post({ seek: Number(at.getAttribute("data-moment")) });
    }
  }

  #input(event) {
    if (event.target.matches?.("[data-filter]")) this.#filter(event.target);
    this.#update();
  }

  #point(event) {
    const at = event.target instanceof Element ? event.target.closest("[data-tip]") : null;
    this.#tip.classList.toggle("shown", Boolean(at));
    if (!at) return;
    this.#tip.textContent = at.getAttribute("data-tip");
    const frame = this.#root.getBoundingClientRect(), x = event.clientX - frame.left, y = event.clientY - frame.top;
    const below = y < this.#tip.offsetHeight + 14;
    this.#tip.style.left = `${Math.min(Math.max(0, x - this.#tip.offsetWidth / 2), frame.width - this.#tip.offsetWidth)}px`;
    this.#tip.style.top = `${below ? y + 18 : y - this.#tip.offsetHeight - 10}px`;
  }

  #resized() {
    const width = this.#root.clientWidth, isWider = width !== this.#measured;
    if (Math.abs(width - this.#width) > 8) {
      this.#width = width;
      this.#program?.refresh();
      for (const redraw of this.#redraws) redraw();
      this.#update();
    }
    const height = Math.min(20000, Math.ceil(this.#root.getBoundingClientRect().height));
    if (height <= 0 || (height === this.#height && !isWider)) return;
    this.#height = height;
    this.#measured = width;
    this.#post({ height, width });
  }

  // Actions - Keeping and exporting

  /** What the person changed, so a visual that was put away comes back the same. */
  state() {
    return {
      text: this.#root.innerText.replace(/\s+/g, " ").trim(),
      program: this.#program?.state ?? null,
      fields: [...this.#root.querySelectorAll("input, select, textarea")].map((field) => (/checkbox|radio/.test(field.type) ? field.checked : field.value)),
      open: [...this.#root.querySelectorAll("details")].map((details) => details.open),
      shown: [...this.#root.querySelectorAll("[data-show]")].map((button) => button.getAttribute("aria-selected") === "true"),
      sorted: [...this.#root.querySelectorAll(".ohm-sort")].map((header) => header.getAttribute("aria-sort")),
    };
  }

  #restore({ fields, open, shown, sorted }) {
    this.#root.querySelectorAll("input, select, textarea").forEach((field, index) => {
      if (/checkbox|radio/.test(field.type)) field.checked = Boolean(fields[index]);
      else if (fields[index] !== undefined) field.value = fields[index];
      if (field.matches("[data-filter]")) this.#filter(field);
    });
    this.#root.querySelectorAll("details").forEach((details, index) => { details.open = Boolean(open[index]); });
    this.#root.querySelectorAll("[data-show]").forEach((button, index) => { if (shown[index]) this.#show(button); });
    this.#root.querySelectorAll(".ohm-sort").forEach((header, index) => { if (sorted[index] !== "none" && sorted[index]) this.#sort(header, sorted[index]); });
  }

  /** The one drawing in the visual as a file that needs nothing else, or nil. */
  drawing() {
    const svg = [...this.#root.querySelectorAll("svg")].find((each) => !each.closest("button, a, .ohm-icon"));
    if (!svg) return null;
    const copy = svg.cloneNode(true), box = svg.viewBox.baseVal, frame = svg.getBoundingClientRect();
    copy.setAttribute("xmlns", "http://www.w3.org/2000/svg");
    copy.setAttribute("width", box?.width || frame.width);
    copy.setAttribute("height", box?.height || frame.height);
    copy.prepend(Ink.node("style", {}, this.#style.textContent.replaceAll(":root", "svg")
      + "text{font-family:var(--font);font-size:13px;fill:var(--fg)}.label{font-size:11.5px;fill:var(--muted)}"
      + [...this.#root.querySelectorAll("style")].filter((style) => !svg.contains(style)).map((style) => style.textContent).join("\n")));
    return new XMLSerializer().serializeToString(copy);
  }
}

const visual = new Visual();
globalThis.ohmVisual = visual;

// A visual opened in a tab carries its own source, which goes through the same cleaning.
const page = document.getElementById("ohm-page");
if (page) {
  const request = JSON.parse(page.textContent), dark = matchMedia("(prefers-color-scheme: dark)");
  dark.addEventListener("change", () => visual.theme(dark.matches ? request.dark : request.light));
  visual.render({ ...request, theme: dark.matches ? request.dark : request.light });
}
})();
