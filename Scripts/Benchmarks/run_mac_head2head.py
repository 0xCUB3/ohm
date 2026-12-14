#!/usr/bin/env python3
"""Live head-to-head on this Mac: Ohm vs Aside vs Safari.

Measures, on the machine it runs on:

  footprint   Ohm State-0 (Scripts/verify_state0_ohm.sh --first-install), installed .app bundle sizes, and the
              read-only live-session RSS + phys_footprint of Aside and Safari processes that are already running.
  speedometer Speedometer 3.1 in Ohm's engine (a WKWebView harness this script compiles; /tmp/ohm-bench/run_speedo_app
              segfaults on macOS 27.2) and in Aside (one temporary tab driven by `aside repl`, closed afterwards). Safari is recorded only if it can be
              measured without touching the user's windows; otherwise it gets a note.
  read        Page read + extraction on the same public pages: Ohm through its MCP tools (OhmBench --serve-mcp
              behind `ohm --socket … mcp`: browser_fetch, and browser_open with returnRead) vs Aside (`aside repl`
              openTab + snapshot in a temporary tab, closed afterwards).

It never quits or reloads the user's browsers and closes every temporary Aside tab it opened, even on error.
It does not touch port 8765 or any Ohm process it did not start. Results merge into
Scripts/Benchmarks/latest_mac_head2head.json, so steps can be re-run one at a time:

  python3 Scripts/Benchmarks/run_mac_head2head.py                    # everything
  python3 Scripts/Benchmarks/run_mac_head2head.py --only read        # one step (footprint|speedometer|read)
  python3 Scripts/Benchmarks/run_mac_head2head.py --reps 5 --pages https://example.com

Tokens are estimated as ceil(chars / 4) of the text each tool hands back to the model, the same rule for both
browsers. Python 3.9+ standard library only.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
import platform
import re
import secrets
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
OUT = os.path.join(HERE, "latest_mac_head2head.json")

OHM_APP = "/private/tmp/ohm-private-dd/Build/Products/Release/Ohm.app"
ASIDE_APP = "/Applications/Aside.app"
SAFARI_APP = "/Applications/Safari.app"
ASIDE = os.path.expanduser("~/.local/bin/aside")
OHM_CLI = os.path.join(REPO, "Packages/OhmAgentRuntime/.build/release/ohm")
OHM_BENCH = "/tmp/ohm-bench/OhmBench/.build/release/OhmBench"
STATE0_JSON = "/tmp/ohm-state0.json"

SPEEDO_URL = "https://browserbench.org/Speedometer3.1/?iterationCount={n}"
PAGES = ["https://example.com", "https://news.ycombinator.com", "https://en.wikipedia.org/wiki/WebKit"]
ASIDE_FLAGS = ["--agent", "claude-code", "--title", "Ohm vs Aside live benchmark (temporary tab, closed after)"]


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def now():
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def tokens(text):
    return math.ceil(len(text) / 4)


def sh(cmd, timeout=30):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def plist(app, key):
    return sh(["/usr/libexec/PlistBuddy", "-c", f"Print :{key}", os.path.join(app, "Contents", "Info.plist")]) or None


def machine():
    mem = sh(["sysctl", "-n", "hw.memsize"])
    return {
        "chip": sh(["sysctl", "-n", "machdep.cpu.brand_string"]),
        "model": sh(["sysctl", "-n", "hw.model"]),
        "cpu_cores": sh(["sysctl", "-n", "hw.ncpu"]),
        "ram_gb": round(int(mem) / 2**30) if mem.isdigit() else None,
        "macos": f"{platform.mac_ver()[0]} ({sh(['sw_vers', '-buildVersion'])})",
        "versions": {"ohm": plist(OHM_APP, "CFBundleShortVersionString"),
                     "aside": plist(ASIDE_APP, "CFBundleShortVersionString"),
                     "safari": plist(SAFARI_APP, "CFBundleShortVersionString")},
    }


# ---------------------------------------------------------------- footprint

def bundle_mb(path):
    path = os.path.realpath(path)
    total = 0
    for root, dirs, files in os.walk(path):
        for name in dirs + files:
            p = os.path.join(root, name)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if not os.path.isdir(p) or os.path.islink(p):
                total += st.st_blocks * 512
    return round(total / 1e6, 1)


def processes():
    out = sh(["ps", "-axo", "pid=,rss=,command="], timeout=10)
    rows = []
    for line in out.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) == 3 and parts[0].isdigit():
            rows.append((int(parts[0]), int(parts[1]), parts[2]))
    return rows


def footprint_mb(pids):
    """phys_footprint of a process group, shared pages counted once (footprint's Summary line)."""
    if not pids:
        return None
    args = ["footprint", "-f", "bytes", "--noCategories"]
    for p in pids:
        args += ["-p", str(p)]
    out = sh(args, timeout=60)
    m = re.search(r"Summary Footprint:\s+(\d+) B", out) or re.search(r"phys_footprint:\s+(\d+) B", out)
    return round(int(m[1]) / 2**20, 1) if m else None


def live_session(app, extra_names=()):
    """Read-only sample of an app's running processes: count, summed RSS and group phys_footprint."""
    roots = {app.rstrip("/") + "/", os.path.realpath(app).rstrip("/") + "/"}
    rows = [r for r in processes() if any(r[2].startswith(x) for x in roots)]
    extra = [r for r in processes() if r[2] in extra_names]
    main = [r for r in rows if "/Contents/MacOS/" in r[2] and "/Frameworks/" not in r[2]]
    entry = {
        "running": bool(main),
        "processes": len(rows),
        "rss_mb_sum": round(sum(r[1] for r in rows) / 1024, 1),
        "phys_footprint_mb": footprint_mb([r[0] for r in rows]),
        "sampled_at": now(),
        "label": "live session RSS (whatever the user has open; not State-0)",
    }
    if extra:
        entry["companions"] = [{"name": r[2], "rss_mb": round(r[1] / 1024, 1), "phys_footprint_mb": footprint_mb([r[0]])}
                               for r in extra]
    return entry


def shared_webkit_helpers():
    rows = [r for r in processes() if re.search(r"com\.apple\.WebKit\.(WebContent|Networking|GPU)", r[2])]
    return {"processes": len(rows), "rss_mb_sum": round(sum(r[1] for r in rows) / 1024, 1),
            "note": "system WebKit helpers shared by every WebKit app (Safari, Mail, Ohm, …); not attributable to Safari"}


def step_footprint(args):
    state0 = None
    if not args.reuse_state0:
        cmd = [os.path.join(REPO, "Scripts", "verify_state0_ohm.sh"), "--app", OHM_APP, "--first-install",
               "--json-out", STATE0_JSON]
        log("footprint: " + " ".join(cmd))
        code = subprocess.call(cmd, stdout=sys.stderr)
        log(f"footprint: verify_state0_ohm.sh exited {code}")
    if os.path.exists(STATE0_JSON):
        rep = json.load(open(STATE0_JSON))
        c = {x["check"]: x for x in rep["checks"]}
        net = c["no_network"]
        state0 = {
            "label": "State-0 idle RAM (phys_footprint, first install, T+12 s)",
            "pass": rep["pass"], "idle_ram_mb": c["phys_footprint"]["t12_mb"], "t3_mb": c["phys_footprint"]["t3_mb"],
            "peak_mb": c["phys_footprint"]["peak_mb"], "idle_cpu_percent": c["idle_cpu"]["cpu_percent_t8_t12"],
            "threads": c["idle_cpu"]["threads"], "inet_sockets": len(net["inet_sockets"]),
            "network_flows": len(net["flows"]), "bytes_in": net["bytes_in"], "bytes_out": net["bytes_out"],
            "webkit_helpers": len(c["no_webkit_helpers"]["helpers"]),
            "measured_at": dt.datetime.fromtimestamp(os.path.getmtime(STATE0_JSON)).astimezone().isoformat(timespec="seconds"),
            "source": f"Scripts/verify_state0_ohm.sh --app {OHM_APP} --first-install --json-out {STATE0_JSON}",
        }
    bundles = {k: {"path": p, "bundle_mb": bundle_mb(p) if os.path.isdir(p) else None}
               for k, p in (("ohm", OHM_APP), ("aside", ASIDE_APP), ("safari", SAFARI_APP))}
    bundles["safari"]["note"] = "Safari's WebKit ships inside macOS, so its bundle excludes its engine"
    aside = live_session(ASIDE_APP, extra_names=("Aside Daemon",))
    safari = live_session(SAFARI_APP)
    return {"ohm_state0": state0, "bundles": bundles,
            "live_sessions": {"aside": aside, "safari": safari, "system_webkit_helpers": shared_webkit_helpers()}}


# ---------------------------------------------------------------- aside repl

def aside_repl(code, timeout=150):
    """Runs one `aside repl` call. Returns (stdout text, CLI wall ms, REPL elapsedMs, error)."""
    t0 = time.perf_counter()
    try:
        p = subprocess.run([ASIDE, "repl", *ASIDE_FLAGS, "--json", code], capture_output=True, text=True,
                           timeout=timeout)
    except subprocess.TimeoutExpired:
        return "", (time.perf_counter() - t0) * 1000, None, "aside repl timed out"
    wall = (time.perf_counter() - t0) * 1000
    try:
        run = json.loads(p.stdout)["run"]
        text = "\n".join(c.get("text", "") for c in run.get("content", []))
        return text, wall, run.get("elapsedMs"), run.get("error")
    except (ValueError, KeyError, TypeError):
        return p.stdout, wall, None, (p.stderr.strip() or f"exit {p.returncode}")


def marked(text, tag):
    """The JSON a REPL script printed after `tag`."""
    for line in text.splitlines():
        if line.startswith(tag):
            return json.loads(line[len(tag):])
    return None


def aside_close(target_ids):
    """Closes the temporary tabs this runner opened, by targetId, if they are still open."""
    if not target_ids:
        return []
    code = f"""
const ids_c = {json.dumps(list(target_ids))};
const open_c = (await listBrowserTabs()).map(t => t.targetId);
const closed_c = [];
for (const id of ids_c) {{ if (open_c.includes(id)) {{ const pg = await attachBrowserTab(id); await closeTab(pg); closed_c.push(id); }} }}
const left_c = (await listBrowserTabs()).map(t => t.targetId).filter(id => ids_c.includes(id));
console.log('H2H_CLOSE' + JSON.stringify({{closed: closed_c, still_open: left_c}}));
"""
    text, *_ = aside_repl(code)
    res = marked(text, "H2H_CLOSE") or {}
    if res.get("still_open"):
        log(f"WARNING: temporary Aside tabs still open: {res['still_open']}")
    return res.get("closed", [])


OPEN_TRACKED = """
const before_o = new Set((await listBrowserTabs()).map(t => t.targetId));
const pg_o = await openTab({url});
const new_o = (await listBrowserTabs()).map(t => t.targetId).filter(id => !before_o.has(id));
"""


# ---------------------------------------------------------------- speedometer

SPEEDO_SWIFT = r"""
import AppKit
import WebKit

// Speedometer 3.1 in a plain system WKWebView: the engine every Ohm.app tab runs on.
// Visible, never-throttled window; an accessory app, so it does not take focus from the user.
let url = URL(string: CommandLine.arguments[1])!
let budget = Double(CommandLine.arguments[2]) ?? 240
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let cfg = WKWebViewConfiguration()
cfg.preferences.inactiveSchedulingPolicy = .none
let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: cfg)
let win = NSWindow(contentRect: CGRect(x: 60, y: 60, width: 1200, height: 800), styleMask: [.titled],
                   backing: .buffered, defer: false)
win.isReleasedWhenClosed = false
win.title = "Ohm engine Speedometer (benchmark, closes itself)"
win.contentView = web
win.orderFrontRegardless()
let started = Date()
web.load(URLRequest(url: url))
let js = "JSON.stringify({hash: location.hash, score: (document.querySelector('#result-number') || {}).textContent || '', vis: document.visibilityState})"
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
    MainActor.assumeIsolated {
        if Date().timeIntervalSince(started) > budget { print("TIMEOUT"); fflush(stdout); exit(3) }
        web.evaluateJavaScript(js) { value, _ in
            guard let s = value as? String, let d = s.data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return }
            if (j["hash"] ?? "").contains("summary"), let score = Double((j["score"] ?? "").trimmingCharacters(in: .whitespaces)) {
                print("SCORE \(score) SECONDS \(Int(Date().timeIntervalSince(started))) VIS \(j["vis"] ?? "")")
                fflush(stdout)
                exit(0)
            }
        }
    }
}
app.run()
"""


def build_speedo_harness():
    d = tempfile.mkdtemp(prefix="oh2h-speedo.")
    src, exe = os.path.join(d, "speedo.swift"), os.path.join(d, "speedo")
    with open(src, "w") as f:
        f.write(SPEEDO_SWIFT)
    p = subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "5", src, "-o", exe], capture_output=True, text=True)
    if p.returncode:
        raise RuntimeError(f"swiftc failed: {p.stderr[-600:]}")
    return d, exe


def ohm_speedometer(iterations):
    url = SPEEDO_URL.format(n=iterations) + "&startAutomatically=true"
    d, exe = build_speedo_harness()
    log(f"speedometer: Ohm engine harness (WKWebView window, accessory app) {url}")
    try:
        p = subprocess.run([exe, url, "300"], capture_output=True, text=True, timeout=330)
        out = p.stdout.strip()
    except subprocess.TimeoutExpired:
        out = "TIMEOUT"
    finally:
        shutil.rmtree(d, ignore_errors=True)
    m = re.search(r"SCORE ([\d.]+) SECONDS (\d+) VIS (\w*)", out)
    res = {"url": url, "iterations": iterations, "raw": out,
           "harness": "WKWebView (system WebKit, the engine Ohm.app tabs use), default configuration, "
                      "inactiveSchedulingPolicy=.none, visible 1200x800 window; built from SPEEDO_SWIFT in this runner"}
    if m:
        res.update(score=float(m[1]), seconds=int(m[2]), visibility=m[3])
    else:
        res.update(score=None, note=f"no score ({out[-200:]})")
    return res


def aside_speedometer(iterations):
    """One `aside repl` call (tabs opened by a REPL call close when it ends), so the whole run fits in 120 s."""
    url = SPEEDO_URL.format(n=iterations) + "&startAutomatically=true"
    code = OPEN_TRACKED.format(url=json.dumps(url)) + """
const t0_s = Date.now();
let r_s = null;
try {
  while (Date.now() - t0_s < 108000) {
    r_s = await pg_o.evaluate(() => { const s = document.querySelector('#result-number');
      return {hash: location.hash, score: s ? s.textContent.trim() : '', vis: document.visibilityState}; });
    if (r_s.hash.includes('summary') && r_s.score) break;
    await sleep(1000);
  }
} finally {
  await closeTab(pg_o);
}
const left_s = (await listBrowserTabs()).map(t => t.targetId).filter(id => new_o.includes(id));
console.log('H2H_SPEEDO' + JSON.stringify({...r_s, seconds: (Date.now() - t0_s) / 1000, ids: new_o, left: left_s}));
"""
    log(f"speedometer: Aside temporary tab {url}")
    text, wall, elapsed, err = aside_repl(code, timeout=140)
    res = marked(text, "H2H_SPEEDO")
    if res and res.get("left"):
        aside_close(res["left"])
    out = {"url": url, "iterations": iterations,
           "harness": "aside repl: openTab(url) in a fresh tab of the user's Aside, poll #result-number, closeTab"}
    if res and "summary" in res.get("hash", "") and res.get("score"):
        out.update(score=float(re.sub(r"[^\d.]", "", res["score"])), seconds=round(res["seconds"], 1),
                   visibility=res.get("vis"))
    else:
        out.update(score=None, note=f"no score ({res or err or text[-300:]})")
    return out


def frontmost_is(name):
    asn = sh(["lsappinfo", "front"])
    return bool(asn) and f'"{name}"' in sh(["lsappinfo", "info", "-only", "name", asn])


def runs_summary(runs):
    scores = [r["score"] for r in runs if r.get("score") is not None]
    return {**{k: v for k, v in runs[-1].items() if k not in ("score", "seconds", "raw", "visibility")},
            "score": round(statistics.median(scores), 1) if scores else None,
            "scores": scores, "runs": runs}


def step_speedometer(args):
    n = args.speedo_iterations
    ohm = runs_summary([ohm_speedometer(n) for _ in range(args.speedo_runs)])
    aside_runs = []
    for _ in range(args.speedo_runs):
        front = frontmost_is("Aside")
        aside_runs.append({**aside_speedometer(n), "aside_was_frontmost_app": front})
    aside = runs_summary(aside_runs)
    if not any(r["aside_was_frontmost_app"] for r in aside_runs):
        aside["caveat"] = ("Aside was not the frontmost app (the user was working in another app, which this runner "
                           "does not change), and the tab was driven over the REPL's CDP connection. This is how an "
                           "agent-driven tab in a background Aside window performs, not Aside's foreground peak; "
                           "the vendor-run foreground figure for Aside 1.0 on an M4 Pro is 52.0.")
    running = live_session(SAFARI_APP)["running"]
    safari = {
        "score": None,
        "note": ("Not run. Safari " + ("is open with the user's windows" if running else "is not running")
                 + "; scoring it needs safaridriver --enable (admin) or 'Allow JavaScript from Apple Events', and "
                 "launching it would restore the user's last session, so it was left untouched. Ohm's score runs on "
                 "the same system WebKit framework Safari uses."),
    }
    return {"ohm": ohm, "aside": aside, "safari": safari,
            "note": f"Same Speedometer 3.1 build, {n} iterations, startAutomatically, run one after the other on this "
                    "Mac; higher is better (runs per minute)."}


# ---------------------------------------------------------------- page read

class OhmMCP:
    """OhmBench --serve-mcp (real Ohm tool dispatcher over live WKWebView tabs) behind `ohm --socket … mcp`."""

    def __init__(self):
        self.dir = tempfile.mkdtemp(prefix="oh2h.", dir="/tmp")  # unix socket paths must stay short
        self.sock, self.nonce = os.path.join(self.dir, "m.sock"), secrets.token_hex(32)
        self.server = subprocess.Popen([OHM_BENCH, "--serve-mcp", self.sock, self.nonce], stdout=subprocess.PIPE,
                                       stderr=subprocess.STDOUT, text=True)
        line = self.server.stdout.readline()
        if "OHM_MCP_READY" not in line:
            raise RuntimeError(f"OhmBench did not start: {line}")
        self.cli = subprocess.Popen([OHM_CLI, "--socket", self.sock, "--nonce", self.nonce, "mcp"],
                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.next_id = 0
        self.call_raw("initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                     "clientInfo": {"name": "run_mac_head2head", "version": "1"}})
        self.cli.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        self.cli.stdin.flush()

    def call_raw(self, method, params, timeout=60):
        self.next_id += 1
        rid = self.next_id
        self.cli.stdin.write(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}) + "\n")
        self.cli.stdin.flush()
        box = {}

        def read():
            while True:
                line = self.cli.stdout.readline()
                if not line:
                    return
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if msg.get("id") == rid:
                    box["msg"] = msg
                    return
        t = threading.Thread(target=read, daemon=True)
        t.start()
        t.join(timeout)
        if "msg" not in box:
            raise TimeoutError(f"{method} timed out")
        return box["msg"]

    def tool(self, name, arguments):
        t0 = time.perf_counter()
        msg = self.call_raw("tools/call", {"name": name, "arguments": arguments})
        ms = (time.perf_counter() - t0) * 1000
        res = msg.get("result", {})
        text = "\n".join(c.get("text", "") for c in res.get("content", []))
        return text, ms, bool(res.get("isError") or msg.get("error"))

    def close(self):
        for p in (self.cli, self.server):
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(5)
                except subprocess.TimeoutExpired:
                    p.kill()
        shutil.rmtree(self.dir, ignore_errors=True)


def summarize(samples):
    ok = [s for s in samples if not s.get("error")]
    if not ok:
        return {"median_ms": None, "tokens": None, "samples": samples}
    warm = [s["ms"] for s in ok[1:]] or [ok[0]["ms"]]
    return {"median_ms": round(statistics.median(s["ms"] for s in ok), 1),
            "cold_ms": ok[0]["ms"], "warm_median_ms": round(statistics.median(warm), 1),
            "min_ms": round(min(s["ms"] for s in ok), 1),
            "tokens": round(statistics.median(s["tokens"] for s in ok)),
            "chars": round(statistics.median(s["chars"] for s in ok)),
            "reps": len(ok), "samples": samples}


def ohm_read(pages, reps):
    mcp = OhmMCP()
    out = {}
    try:
        for url in pages:
            fetch, opened = [], []
            for _ in range(reps):
                text, ms, err = mcp.tool("browser_fetch", {"url": url})
                fetch.append({"ms": round(ms, 1), "chars": len(text), "tokens": tokens(text), "error": err})
                text, ms, err = mcp.tool("browser_open", {"url": url, "returnRead": True, "returnSnapshot": False})
                opened.append({"ms": round(ms, 1), "chars": len(text), "tokens": tokens(text), "error": err})
                try:
                    tid = json.loads(text).get("id")
                    if tid:
                        mcp.tool("browser_close", {"tabID": tid})
                except ValueError:
                    pass
            out[url] = {"browser_fetch": summarize(fetch), "browser_open_read": summarize(opened)}
            log(f"read: Ohm {url} fetch {out[url]['browser_fetch']['median_ms']} ms / "
                f"open+read {out[url]['browser_open_read']['median_ms']} ms")
    finally:
        mcp.close()
    return out


ASIDE_READ = """
const rows_r = [];
for (let i = 0; i < {reps}; i++) {{
  const before_r = new Set((await listBrowserTabs()).map(t => t.targetId));
  const t0_r = performance.now();
  const pg_r = await openTab({url});
  const t1_r = performance.now();
  const s_r = await snapshot(pg_r);
  const t2_r = performance.now();
  const ids_r = (await listBrowserTabs()).map(t => t.targetId).filter(id => !before_r.has(id));
  await closeTab(pg_r);
  rows_r.push({{open_ms: t1_r - t0_r, snapshot_ms: t2_r - t1_r, ms: t2_r - t0_r, chars: s_r.tree.length, ids: ids_r}});
}}
console.log('H2H_READ' + JSON.stringify(rows_r));
"""


def aside_read(pages, reps):
    out = {}
    for url in pages:
        text, wall, elapsed, err = aside_repl(ASIDE_READ.format(reps=reps, url=json.dumps(url)), timeout=170)
        rows = marked(text, "H2H_READ") or []
        leaked = [i for r in rows for i in r.get("ids", [])]
        aside_close(leaked)  # each rep closes its own tab; this is a no-op unless one survived
        samples = [{"ms": round(r["ms"], 1), "open_ms": round(r["open_ms"], 1), "snapshot_ms": round(r["snapshot_ms"], 1),
                    "chars": r["chars"], "tokens": math.ceil(r["chars"] / 4)} for r in rows]
        if not samples:
            samples = [{"error": err or text[-300:]}]
        out[url] = {"openTab_snapshot": summarize(samples), "cli_wall_ms_all_reps": round(wall, 1),
                    "repl_elapsed_ms_all_reps": elapsed}
        log(f"read: Aside {url} openTab+snapshot {out[url]['openTab_snapshot']['median_ms']} ms")
    return out


def step_read(args):
    ohm = ohm_read(args.pages, args.reps)
    aside = aside_read(args.pages, args.reps)
    return {"pages": args.pages, "reps": args.reps, "ohm": ohm, "aside": aside,
            "method": {
                "ohm_browser_fetch": "MCP tools/call round trip through `ohm --socket … mcp` to OhmBench --serve-mcp "
                                     "(Ohm's AgentToolDispatcher): HTTP fetch + text extraction, no tab",
                "ohm_browser_open_read": "same path: browser_open in a background WKWebView tab with returnRead=true "
                                         "(load + readable paragraphs + links), tab closed after each rep",
                "aside": "`aside repl`: performance.now() around openTab(url) + snapshot(page) inside Aside "
                         "(excludes the CLI round trip, recorded separately), tab closed after each rep",
                "tokens": "ceil(chars / 4) of the text returned to the agent",
                "aggregate": "cold_ms = rep 1 (first load in a fresh process/session); warm_median_ms = median of later reps, which can hit each browser's HTTP cache; median_ms = all reps",
            }}


# ---------------------------------------------------------------- main

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--only", choices=["footprint", "speedometer", "read"], action="append",
                    help="run only these steps (repeatable); results merge into the existing JSON")
    ap.add_argument("--pages", nargs="+", default=PAGES)
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--speedo-iterations", type=int, default=10, help="Speedometer iterationCount (10 = official)")
    ap.add_argument("--speedo-runs", type=int, default=2, help="Speedometer runs per browser (median reported)")
    ap.add_argument("--reuse-state0", action="store_true", help=f"read {STATE0_JSON} instead of re-running the gate")
    ap.add_argument("--out", default=OUT)
    args = ap.parse_args(argv)

    for tool in (ASIDE, OHM_CLI, OHM_BENCH):
        if not os.access(tool, os.X_OK):
            log(f"missing {tool}")
    result = json.load(open(args.out)) if os.path.exists(args.out) else {}
    result.update({"schema": 1, "generated_at": now(), "machine": machine(),
                   "runner": "Scripts/Benchmarks/run_mac_head2head.py"})
    steps = args.only or ["footprint", "speedometer", "read"]
    for name, fn in (("footprint", step_footprint), ("speedometer", step_speedometer), ("read", step_read)):
        if name in steps:
            log(f"== {name}")
            result[name] = {"measured_at": now(), **fn(args)}
            with open(args.out, "w") as f:
                json.dump(result, f, indent=2, ensure_ascii=False)
                f.write("\n")
    print(json.dumps({k: result[k] for k in steps if k in result}, indent=2, ensure_ascii=False)[:6000])
    log(f"wrote {args.out}")


if __name__ == "__main__":
    main()
