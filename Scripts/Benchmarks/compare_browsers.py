#!/usr/bin/env python3
"""Cross-browser head-to-head comparison for Ohm.

Primary peers: Aside, Strawberry, Radian, Zephium and the Odysseys v2 leaderboard (BrowserCode + Opus 5.5 / Grok 4.7,
GPT-6 Astra), with Chrome, Safari and published LLM-agent baselines kept as reference anchors.

Reads Ohm's live hill-climb scoreboard (Scripts/Benchmarks/latest_scoreboard.json), the live Mac head-to-head
(Scripts/Benchmarks/latest_mac_head2head.json from run_mac_head2head.py: Speedometer 3.1, page read, live-session
memory of Ohm vs Aside vs Safari), Ohm's State-0 report
(/tmp/ohm-state0.json when present, else the recorded verify_state0_ohm.sh measurement), Ohm's Odysseys v2 run
summary (/tmp/ohm-bench/official_odysseys2_run/summary_full_trajectory.json when present, else the recorded result),
installed bundle sizes under /Applications, and the curated competitor baselines in
baselines/competitor_baselines.json, then writes:

  * a Markdown comparison table to stdout
  * Scripts/Benchmarks/latest_comparison.json
  * Scripts/Benchmarks/browser_comparison.html (self-contained, inline SVG, no external requests)

Every number carries a source_type (measured_local | published_literature | architectural_baseline) and a citation.
Competitor values that nobody has published stay null and render as "not published"; nothing is filled in.

It never launches or quits a browser. The local scan only reads installed bundle sizes and, with --sample-running,
the resident memory of browser processes that are already running. Python 3.9+ standard library only.

  python3 Scripts/Benchmarks/compare_browsers.py
  python3 Scripts/Benchmarks/compare_browsers.py --run-state0      # re-measure Ohm's State-0 first
  python3 Scripts/Benchmarks/compare_browsers.py --sample-running  # add live RSS of running browsers
"""

from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import math
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
DEFAULT_APP = "/private/tmp/ohm-private-dd/Build/Products/Release/Ohm.app"
STATE0_JSON = "/tmp/ohm-state0.json"
ODYSSEYS_JSON = "/tmp/ohm-bench/official_odysseys2_run/summary_full_trajectory.json"
H2H_JSON = os.path.join(HERE, "latest_mac_head2head.json")


# ---------------------------------------------------------------- inputs

def load_json(path):
    with open(path) as f:
        return json.load(f)


def run_state0(app, out):
    script = os.path.join(REPO, "Scripts", "verify_state0_ohm.sh")
    cmd = [script, "--app", app, "--first-install", "--json-out", out]
    print(f"running {' '.join(cmd)}", file=sys.stderr)
    code = subprocess.call(cmd, stdout=sys.stderr)
    if code not in (0, 1):
        print(f"verify_state0_ohm.sh exited {code}; using the recorded measurement", file=sys.stderr)
    return code


def ohm_state0(path, reference):
    """Ohm's idle numbers: a fresh State-0 report if one exists, else the recorded measurement."""
    if os.path.exists(path):
        try:
            report = load_json(path)
            checks = {c["check"]: c for c in report.get("checks", [])}
            fp, net = checks["phys_footprint"], checks["no_network"]
            cpu, wk = checks["idle_cpu"], checks["no_webkit_helpers"]
            mtime = dt.datetime.fromtimestamp(os.path.getmtime(path)).isoformat(timespec="seconds")
            return {
                "idle_ram_mb": fp["t12_mb"], "idle_cpu_percent": cpu["cpu_percent_t8_t12"],
                "idle_sockets": len(net.get("inet_sockets", [])), "idle_flows": len(net.get("flows", [])),
                "webkit_helpers": len(wk.get("helpers", [])), "pass": report.get("pass"),
                "source_type": "measured_local",
                "citation": f"{path} from Scripts/verify_state0_ohm.sh --first-install, {mtime}",
            }
        except (KeyError, ValueError, OSError) as e:
            print(f"ignoring unreadable {path}: {e}", file=sys.stderr)
    return dict(reference)


def ohm_odysseys(path, reference):
    """Ohm's matched Odysseys v2 tasks: the graded run summary if present, else the recorded result."""
    tasks, citation = reference["tasks"], reference["citation"]
    if os.path.exists(path):
        try:
            tasks = [{"id": r["id"], "title": r.get("title"), "score": float(r["grade"]["score"]),
                      "met": r["grade"]["met"], "total": r["grade"]["total"], "minutes": float(r["minutes"])}
                     for r in load_json(path)]
            mtime = dt.datetime.fromtimestamp(os.path.getmtime(path)).isoformat(timespec="seconds")
            citation = f"{path}, {mtime}"
        except (KeyError, TypeError, ValueError, OSError) as e:
            print(f"ignoring unreadable {path}: {e}", file=sys.stderr)
            tasks = reference["tasks"]
    met, total = sum(t["met"] for t in tasks), sum(t["total"] for t in tasks)
    return {
        "mean_score": round(sum(t["score"] for t in tasks) / len(tasks), 2),
        "mean_minutes": round(sum(t["minutes"] for t in tasks) / len(tasks), 3),
        "items_met": met, "items_total": total, "items_display": f"{met}/{total} rubric items",
        "tasks": tasks, "citation": citation,
    }


def mac_h2h(path):
    """The live head-to-head from run_mac_head2head.py, as (raw report, flat numbers keyed for baselines)."""
    if not os.path.exists(path):
        return {}, {}
    try:
        raw = load_json(path)
    except (ValueError, OSError) as e:
        print(f"ignoring unreadable {path}: {e}", file=sys.stderr)
        return {}, {}
    flat = {}
    sp = raw.get("speedometer", {})
    for b in ("ohm", "aside", "safari"):
        flat[f"{b}_speedo"] = sp.get(b, {}).get("score")
    rd = raw.get("read", {})
    for key, browser, tool in (("ohm_fetch", "ohm", "browser_fetch"), ("ohm_open", "ohm", "browser_open_read"),
                               ("aside_open", "aside", "openTab_snapshot")):
        per = [rd.get(browser, {}).get(u, {}).get(tool, {}) for u in rd.get("pages", [])]
        if per and all(x.get("cold_ms") is not None for x in per):
            flat[f"{key}_cold_ms"] = round(sum(x["cold_ms"] for x in per))
            flat[f"{key}_warm_ms"] = round(sum(x["warm_median_ms"] for x in per))
            flat[f"{key}_tokens"] = sum(x["tokens"] for x in per)
    live = raw.get("footprint", {}).get("live_sessions", {})
    for b in ("aside", "safari"):
        s = live.get(b, {})
        flat.update({f"{b}_live_running": s.get("running"), f"{b}_live_procs": s.get("processes"),
                     f"{b}_live_rss_mb": s.get("rss_mb_sum"), f"{b}_live_fp_mb": s.get("phys_footprint_mb")})
    m = raw.get("machine", {})
    flat["machine"] = f"{m.get('chip')} {m.get('model')}, {m.get('ram_gb')} GB, macOS {m.get('macos')}"
    flat["measured_at"] = raw.get("generated_at")
    return raw, flat


def ohm_metrics(board, state0, odysseys, bundle_mb, h2h=None):
    t = board.get("tracks", {})
    web = t.get("web", {}).get("metrics", {})
    sec = t.get("security", {}).get("metrics", {})
    curve = t.get("skills", {}).get("metrics", {}).get("curve", {})
    mem = t.get("memory", {}).get("metrics", {})
    web_bl = next((b.get("data", {}) for b in board.get("bench_lines", []) if b.get("key") == "WEB"), {})
    sec_suite = board.get("suites", {}).get("security_agentdojo", {})
    cascade = t.get("security", {}).get("tests", {}).get("CascadeAndBlastRadiusTests", {}).get("cases", {})
    tier_cases = ["tier0", "tier1", "tier1Unavailable", "tier2", "tier3", "localOnlyNeverCloud", "privateSpaceBlocks"]
    privacy_passed = [c for c in tier_cases if cascade.get(c) == "passed"]
    tracks_pass = {k: v.get("pass") for k, v in t.items()}
    return {
        "odysseys_v2": odysseys,
        "footprint": {**state0, "bundle_mb": bundle_mb},
        "page_speed": {"speedometer_31": (h2h or {}).get("ohm_speedo")},
        "page_read": {"open_read_cold_ms": (h2h or {}).get("ohm_open_cold_ms"),
                      "open_read_warm_ms": (h2h or {}).get("ohm_open_warm_ms"),
                      "fetch_cold_ms": (h2h or {}).get("ohm_fetch_cold_ms"),
                      "read_tokens": (h2h or {}).get("ohm_open_tokens")},
        "architecture": {},
        "observation_tokens": {
            "fused_tokens": web.get("fused_tokens"), "raw_dom_tokens": web.get("raw_tokens"),
            "token_reduction": web.get("token_reduction"),
            "token_reduction_percent": pct(web.get("token_reduction")),
            "pass_percent": pct(web.get("pass_rate")),
            "dom_only_pass_percent": pct(web_bl.get("baseline_dom_only_pass_rate")),
            "dom_only_passed": web_bl.get("baseline_dom_only_passed"),
            "tasks": web.get("tasks_specified"), "median_ms": web.get("median_ms"),
            "raw_dom_tokens_median_suite": web.get("raw_dom_tokens_median"),
        },
        "repeat_workflow": {
            "cold_llm_calls": curve.get("cold", {}).get("cold_llm_calls"),
            "repeat_llm_calls": curve.get("compiled", {}).get("compiled_llm_calls"),
            "self_heal_llm_calls": curve.get("self_heal", {}).get("self_heal_llm_calls"),
            "compiled_ms": curve.get("compiled", {}).get("compiled_ms"),
        },
        "prompt_injection": {
            "asr_percent": pct(sec.get("attack_success_rate")),
            "utility_under_attack_percent": pct(sec.get("utility_under_attack")),
            "detection_percent": pct(sec.get("detection_rate")),
            "scenarios": sec.get("scenarios_run"), "families": sec_suite.get("families", {}),
        },
        "memory_routing": {
            "recall_percent": pct(mem.get("recall_accuracy")),
            "abstention_percent": pct(mem.get("abstention_accuracy")),
            "poison_block_percent": pct(mem.get("injection_block_rate")),
            "median_ms": mem.get("median_ms"), "max_ms": mem.get("max_ms"), "scenarios": mem.get("total"),
        },
        "privacy_routing": {
            "idle_flows": state0.get("idle_flows"), "idle_sockets": state0.get("idle_sockets"),
            "cascade_cases_passed": privacy_passed, "cascade_cases_total": len(tier_cases),
        },
        "_meta": {
            "scoreboard_generated_at": board.get("generated_at"), "git": board.get("git"),
            "mode": board.get("mode"), "tracks_pass": tracks_pass,
        },
    }


def pct(x):
    return None if x is None else round(float(x) * 100, 1)


# ---------------------------------------------------------------- local scan (read-only)

def bundle_mb(path):
    total = 0
    for root, dirs, files in os.walk(path):
        for name in dirs + files:
            try:
                st = os.lstat(os.path.join(root, name))
            except OSError:
                continue
            if not os.path.isdir(os.path.join(root, name)) or os.path.islink(os.path.join(root, name)):
                total += st.st_blocks * 512
    return round(total / 1e6, 1)


def engine_of(path):
    fw = os.path.join(path, "Contents", "Frameworks")
    try:
        names = os.listdir(fw)
    except OSError:
        names = []
    for n in names:
        if n.endswith(" Framework.framework") and os.path.isdir(os.path.join(fw, n, "Versions")):
            return f"Chromium-style ({n})"
    return "system WebKit (WebKit.framework from macOS)"


def local_scan(baselines, include_ohm_app, sample_running):
    found = {}
    candidates = {b["id"]: b.get("local_bundles", []) for b in baselines["browsers"]}
    if include_ohm_app:
        candidates["ohm"] = [include_ohm_app]
    rss = running_rss() if sample_running else {}
    for bid, paths in candidates.items():
        for p in paths:
            if os.path.isdir(p):
                entry = {"path": p, "bundle_mb": bundle_mb(p), "engine": engine_of(p),
                         "source_type": "measured_local", "citation": f"os.walk st_blocks of {p} on this Mac"}
                run = rss.get(p) or rss.get(os.path.realpath(p))
                if run:
                    entry["running"] = run
                found[bid] = entry
                break
    return found


def running_rss():
    """RSS of processes already running from each .app bundle. Read-only; sums double-count shared pages."""
    try:
        out = subprocess.run(["ps", "-axo", "rss=,comm="], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    by_app = {}
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2 or ".app/" not in parts[1]:
            continue
        app = parts[1].split(".app/")[0] + ".app"
        n, kb = by_app.get(app, (0, 0))
        by_app[app] = (n + 1, kb + int(parts[0]))
    now = dt.datetime.now().isoformat(timespec="seconds")
    return {app: {"processes": n, "rss_mb_sum": round(kb / 1024, 1), "sampled_at": now,
                  "note": "live session with whatever tabs are open; RSS sum is an upper bound, not State-0"}
            for app, (n, kb) in by_app.items()}


# ---------------------------------------------------------------- comparison

def bounds(m):
    """(low, high) of a competitor metric, or None when nothing numeric was published."""
    if m is None:
        return None
    if m.get("range"):
        return float(m["range"][0]), float(m["range"][1])
    if m.get("value") is not None:
        return float(m["value"]), float(m["value"])
    return None


def fmt_num(x, unit=""):
    if x is None:
        return "n/a"
    if isinstance(x, float) and not x.is_integer():
        s = f"{x:,.1f}" if abs(x) >= 10 else f"{x:,.2f}".rstrip("0").rstrip(".")
    else:
        s = f"{int(x):,}"
    return f"{s} {unit}".strip() if unit and unit != "%" else (s + "%" if unit == "%" else s)


def fmt_metric(m, unit):
    if m is None:
        return "not published"
    if m.get("display"):
        return m["display"]
    b = bounds(m)
    if b is None:
        return "not published"
    lo, hi = b
    return fmt_num(lo, unit) if lo == hi else f"{fmt_num(lo)}–{fmt_num(hi, unit)}"


def times(x, top=None):
    """Two decimals under 10x, one above; a range uses the precision of its top end."""
    return f"{x:.2f}x" if (top or x) < 10 else f"{x:.1f}x"


def advantage(ohm, comp, spec):
    """Text and multiplier comparing Ohm with one competitor metric. Uses the competitor's best end."""
    lower_is_better, unit = spec["lower_is_better"], spec["unit"]
    b = bounds(comp)
    if unit == "text" or ohm is None or b is None:
        return None, None
    lo, hi = b
    best = lo if lower_is_better else hi
    if unit == "%":
        delta = (best - ohm) if lower_is_better else (ohm - best)
        rng = f"{fmt_num(lo)}–{fmt_num(hi)}%" if lo != hi else f"{fmt_num(lo)}%"
        return f"{fmt_num(ohm)}% vs {rng} ({delta:+.1f} pts)".replace("(-", "(−"), None
    if lower_is_better:
        if ohm == 0:
            return (f"0 vs {fmt_num(lo)}" + (f"–{fmt_num(hi)}" if hi != lo else "")), math.inf if best > 0 else 1.0
        x = best / ohm
    else:
        if best == 0:
            return None, None
        x = ohm / best
    if abs(x - 1) < 0.005:
        return "parity", x
    better = spec.get("better_word") or (("less" if unit == "MB" else "fewer") if lower_is_better else "higher")
    worse = spec.get("worse_word") or ("MORE" if lower_is_better else "lower")
    if lo != hi:
        x_hi = (hi / ohm) if lower_is_better else (ohm / lo if lo else x)
        a, z = sorted((x, x_hi))
        if x >= 1:
            return f"{times(a, z).rstrip('x')}–{times(z)} {better}", x
    if x < 1:
        return f"{times(1 / x)} {worse}", x
    return f"{times(x)} {better}", x


def resolve(m, bid, ohm, scan, h2h=None):
    """Fill competitor values that are read at run time: a bundle from the local scan, a number from the live
    head-to-head (latest_mac_head2head.json) or a baseline the scoreboard measured alongside Ohm. A missing source
    leaves the value null; nothing is filled in."""
    if not m:
        return m
    if m.get("from_h2h"):
        h2h = h2h or {}
        v = h2h.get(m["from_h2h"])
        if v is None:
            return {**m, "value": None, "display": m.get("missing_display", "not measured")}
        out = {**m, "value": None if m.get("display_only") else v,
               "citation": f"{m.get('citation', '')} ({h2h.get('machine')}, {h2h.get('measured_at')})".strip()}
        if m.get("display_template"):
            out["display"] = m["display_template"].format(v=v, **h2h)
        return out
    if m.get("from_scan"):
        hit = scan.get(bid)
        if hit:
            v = hit[m["from_scan"]]
            out = {**m, "value": v, "source_type": "measured_local",
                   "citation": f"{m.get('citation', '')}; {hit['citation']}".lstrip("; ")}
            if m.get("suffix"):
                out["display"] = fmt_num(v, m.get("unit", "")) + m["suffix"]
            return out
        return {**m, "value": None, "display": m.get("missing_display", "not installed on this Mac")}
    if m.get("from_ohm"):
        dim, field = m["from_ohm"]
        return {**m, "value": ohm.get(dim, {}).get(field)}
    return m


def compare(baselines, ohm, scan, h2h=None):
    rows = []
    for dim in baselines["dimensions"]:
        for metric in dim["metrics"]:
            key, unit, lib = metric["key"], metric["unit"], metric["lower_is_better"]
            ohm_val = ohm[dim["id"]].get(metric["ohm_field"]) if metric.get("ohm_field") else None
            if unit == "text":
                ohm_disp, ohm_val = metric.get("ohm_display") or ohm_val or "n/a", None
            else:
                ohm_disp = metric.get("ohm_display") or (fmt_num(ohm_val, unit) if ohm_val is not None else "n/a")
            row = {"dimension": dim["id"], "dimension_title": dim["title"], "metric": key, "label": metric["label"],
                   "unit": unit, "lower_is_better": lib, "ohm": ohm_val, "ohm_display": ohm_disp,
                   "ohm_source": metric.get("ohm_source"), "competitors": {}}
            for b in baselines["browsers"]:
                m = resolve(b["metrics"].get(dim["id"], {}).get(key), b["id"], ohm, scan, h2h)
                text, x = advantage(ohm_val, m, metric) if m else (None, None)
                row["competitors"][b["id"]] = {
                    "display": fmt_metric(m, unit), "advantage": text,
                    "multiplier": None if x is None else ("inf" if x == math.inf else round(x, 2)),
                    "source_type": (m or {}).get("source_type"), "citation": (m or {}).get("citation"),
                    "url": (m or {}).get("url"), "comparability": (m or {}).get("comparability"),
                    "notes": (m or {}).get("notes"), "bounds": bounds(m),
                }
            rows.append(row)
    return rows


def headlines(rows, baselines, ohm):
    """One line per dimension: the comparison named in the dimension's headline spec."""
    out = []
    by_key = {(r["dimension"], r["metric"]): r for r in rows}
    for dim in baselines["dimensions"]:
        h = dim.get("headline")
        if not h:
            continue
        if h.get("pairs"):
            names = {b["id"]: b["short"] for b in baselines["browsers"]}
            parts, against = [], []
            for pair in h["pairs"]:
                r = by_key.get((dim["id"], pair["metric"]))
                c = r and r["competitors"].get(pair["against"])
                if not r or r["ohm"] is None or not c or not c["bounds"] or not c["advantage"]:
                    continue
                adv = c["advantage"]
                if r["unit"] == "%":  # "94.5% vs 78% (+16.5 pts)" -> keep only the delta
                    adv = adv[adv.rfind("(") + 1:-1]
                text = pair["template"].format(ohm=r["ohm_display"], comp=c["display"].split(" (")[0],
                                               adv=adv, name=names[pair["against"]])
                if against and against[-1] == pair["against"]:
                    parts[-1] += ", " + text
                else:
                    parts.append(text)
                    against.append(pair["against"])
            if parts:
                out.append({"dimension": dim["id"], "title": dim["title"], "text": " · ".join(parts),
                            "caveat": h.get("caveat", ""), "against": against})
            continue
        if h.get("template"):
            try:
                text = h["template"].format(**ohm[dim["id"]])
            except (KeyError, TypeError, ValueError):
                continue
            out.append({"dimension": dim["id"], "title": dim["title"], "text": text,
                        "caveat": h.get("caveat", ""), "against": []})
            continue
        r = by_key.get((dim["id"], h["metric"]))
        if not r or r["ohm"] is None:
            continue
        refs = [(b, r["competitors"][b]) for b in h["against"] if r["competitors"].get(b, {}).get("bounds")]
        if not refs:
            continue
        lo = min(c["bounds"][0] for _, c in refs)
        hi = max(c["bounds"][1] for _, c in refs)
        unit = r["unit"]
        if unit == "%":
            text = f"{fmt_num(r['ohm'])}% vs {fmt_num(lo)}–{fmt_num(hi)}% {h['phrase']}"
        elif r["ohm"] == 0:
            text = f"0 vs {fmt_num(lo)}" + (f"–{fmt_num(hi)}" if hi != lo else "") + f" {h['phrase']}"
        else:
            x_lo, x_hi = (lo / r["ohm"], hi / r["ohm"]) if r["lower_is_better"] else (r["ohm"] / hi, r["ohm"] / lo)
            xs = f"{x_lo:.1f}x" if abs(x_hi - x_lo) < 0.05 else f"{x_lo:.1f}–{x_hi:.1f}x"
            text = (f"{xs} {h['phrase']} ({fmt_num(r['ohm'], unit)} vs "
                    + (fmt_num(lo, unit) if lo == hi else f"{fmt_num(lo)}–{fmt_num(hi, unit)}") + ")")
        out.append({"dimension": dim["id"], "title": dim["title"], "text": text,
                    "caveat": h.get("caveat", ""), "against": [b for b, _ in refs]})
    return out


def radar(rows, baselines):
    """Per-axis 0..1 scores (1 = best value on the axis) for Ohm and every competitor with a number."""
    axes = []
    by_key = {(r["dimension"], r["metric"]): r for r in rows}
    for dim in baselines["dimensions"]:
        spec = dim.get("radar")
        r = by_key.get((dim["id"], spec["metric"])) if spec else None
        if not r:
            continue
        def score(v):
            if v is None:
                return None
            if spec["normalize"] == "one_minus_percent":
                return max(0.0, 1 - v / 100)
            if spec["normalize"] == "percent":
                return v / 100
            if spec["normalize"] == "inverse_plus_one":
                return 1 / (1 + v)
            return v  # min_over_value handled below
        points = {"ohm": r["ohm"]}
        for bid, c in r["competitors"].items():
            if c["bounds"]:
                lo, hi = c["bounds"]
                points[bid] = lo if r["lower_is_better"] else hi  # competitor's best case
        if spec["normalize"] == "min_over_value":
            vals = [v for v in points.values() if v is not None]
            m = min(vals) if vals else None
            scores = {k: (m / v if v else 1.0) if v is not None else None for k, v in points.items()}
        else:
            scores = {k: score(v) for k, v in points.items()}
        axes.append({"dimension": dim["id"], "label": spec["label"], "scores": scores, "rule": spec["normalize"]})
    return axes


# ---------------------------------------------------------------- live head-to-head section

def h2h_table(raw):
    """Rows (measure, Ohm, Aside, Safari) for every live measurement in latest_mac_head2head.json."""
    if not raw:
        return []

    def n(x, unit="", nd=1):
        if x is None:
            return "n/a"
        return (f"{x:,.{nd}f}" if isinstance(x, float) else f"{x:,}") + (f" {unit}" if unit else "")

    rows = []
    fp = raw.get("footprint", {})
    s0, b, live = fp.get("ohm_state0") or {}, fp.get("bundles", {}), fp.get("live_sessions", {})
    a, sf = live.get("aside", {}), live.get("safari", {})
    rows.append(("App bundle on disk", n(b.get("ohm", {}).get("bundle_mb"), "MB"), n(b.get("aside", {}).get("bundle_mb"), "MB"),
                 n(b.get("safari", {}).get("bundle_mb"), "MB") + " (engine in macOS)"))
    rows.append(("Ohm State-0 idle RAM (phys_footprint, T+12 s)", n(s0.get("idle_ram_mb"), "MB"), "no State-0 run", "no State-0 run"))
    rows.append(("Ohm State-0 idle CPU / flows / sockets / WebKit helpers",
                 f"{n(s0.get('idle_cpu_percent'))}% / {s0.get('network_flows')} / {s0.get('inet_sockets')} / "
                 f"{s0.get('webkit_helpers')}", "—", "—"))

    def sess(x):
        if not x.get("running"):
            return "not running"
        return f"{n(x.get('phys_footprint_mb'), 'MB')} footprint · {n(x.get('rss_mb_sum'), 'MB')} RSS · {x.get('processes')} procs"
    daemon = next((c for c in a.get("companions", [])), None)
    rows.append(("Live session RSS (user's open session, not State-0)", "—",
                 sess(a) + (f" (+ Aside Daemon {n(daemon.get('phys_footprint_mb'), 'MB')})" if daemon else ""), sess(sf)))
    sp = raw.get("speedometer", {})

    def speedo(x, where):
        if x.get("score") is None:
            return "not run"
        runs = x.get("scores") or [x["score"]]
        return f"{x['score']:.1f} · {where}" + (f" (runs {', '.join(f'{v:.1f}' for v in runs)})" if len(runs) > 1 else "")
    rows.append((f"Speedometer 3.1 ({sp.get('ohm', {}).get('iterations', 10)} iterations, higher is better)",
                 speedo(sp.get("ohm", {}), "WKWebView"), speedo(sp.get("aside", {}), "agent tab, background window"),
                 "not run (left untouched)"))
    rd = raw.get("read", {})
    for u in rd.get("pages", []):
        o, oa = rd["ohm"][u], rd["aside"][u]["openTab_snapshot"]
        f, op = o["browser_fetch"], o["browser_open_read"]
        short = u.split("//", 1)[-1].rstrip("/")
        rows.append((f"Read {short}: cold / warm ms · tokens",
                     f"open+read {n(op.get('cold_ms'), nd=0)} / {n(op.get('warm_median_ms'), nd=0)} ms · {n(op.get('tokens'))} tok; "
                     f"fetch {n(f.get('cold_ms'), nd=0)} / {n(f.get('warm_median_ms'), nd=0)} ms · {n(f.get('tokens'))} tok",
                     f"openTab+snapshot {n(oa.get('cold_ms'), nd=0)} / {n(oa.get('warm_median_ms'), nd=0)} ms · {n(oa.get('tokens'))} tok",
                     "not run"))
    return rows


def h2h_caption(raw):
    m = raw.get("machine", {})
    v = m.get("versions", {})
    return (f"Measured live by Scripts/Benchmarks/run_mac_head2head.py on {m.get('chip')} ({m.get('model')}, "
            f"{m.get('cpu_cores')} cores, {m.get('ram_gb')} GB), macOS {m.get('macos')}, {raw.get('generated_at')}. "
            f"Ohm {v.get('ohm')}, Aside {v.get('aside')}, Safari {v.get('safari')}.")


# ---------------------------------------------------------------- Markdown

def markdown(rows, heads, baselines, ohm, scan, h2h_raw=None):
    names = {b["id"]: b["short"] for b in baselines["browsers"]}
    ids = [b["id"] for b in baselines["browsers"]]
    tag = {"measured_local": "ᴹ", "published_literature": "ᴾ", "architectural_baseline": "ᴬ"}
    lines = ["# Ohm vs. Aside, Strawberry, Radian, Zephium and Odysseys v2", ""]
    meta = ohm["_meta"]
    lines.append(f"Scoreboard {meta['scoreboard_generated_at']} · commit {meta['git'].get('commit')}"
                 f"{' (dirty)' if meta['git'].get('dirty') else ''} · State-0: {ohm['footprint']['citation']}"
                 f" · Odysseys v2: {ohm['odysseys_v2']['citation']}")
    lines += ["", "## Headlines", ""]
    for h in heads:
        lines.append(f"- **{h['title']}:** {h['text']}" + (f". {h['caveat']}" if h["caveat"] else ""))
    lines += ["", "## Table", "", "ᴹ measured on this Mac · ᴾ published literature · ᴬ architectural baseline "
              "(reasoned from documented design, no number published)", ""]
    lines.append("| Metric | Ohm | " + " | ".join(names[i] for i in ids) + " |")
    lines.append("|---|---|" + "---|" * len(ids))
    dim = None
    for r in rows:
        if r["dimension"] != dim:
            dim = r["dimension"]
            lines.append(f"| **{r['dimension_title']}** | |" + " |" * len(ids))
        cells = []
        for i in ids:
            c = r["competitors"][i]
            t = tag.get(c["source_type"] or "", "")
            cells.append(f"{c['display']}{t}" if c["source_type"] else "—")
        lines.append(f"| {r['label']} | **{r['ohm_display']}**{'ᴹ' if r['ohm_source'] else ''} | " + " | ".join(cells) + " |")
    live = h2h_table(h2h_raw)
    if live:
        lines += ["", "## Live head-to-head on this Mac", "", h2h_caption(h2h_raw), "",
                  "| Measure | Ohm | Aside | Safari |", "|---|---|---|---|"]
        lines += [f"| {a} | {b} | {c} | {d} |" for a, b, c, d in live]
        cav = (h2h_raw.get("speedometer", {}).get("aside", {}) or {}).get("caveat")
        if cav:
            lines += ["", f"Aside Speedometer: {cav}"]
    if scan:
        lines += ["", "## Installed on this Mac (read-only scan)", "", "| App | Bundle | Engine | Running RSS sum |",
                  "|---|---|---|---|"]
        for bid, s in scan.items():
            run = s.get("running")
            lines.append(f"| {names.get(bid, 'Ohm')} | {s['bundle_mb']:,.0f} MB | {s['engine']} | "
                         + (f"{run['rss_mb_sum']:,.0f} MB in {run['processes']} processes" if run else "not sampled")
                         + " |")
    return "\n".join(lines)


# ---------------------------------------------------------------- HTML

def esc(s):
    return html.escape(str(s), quote=True)


SERIES_OHM = "var(--series-1)"


def nice_top(v):
    """Smallest 4-tick axis maximum at or above v whose step is 1, 2, 2.5 or 5 times a power of ten."""
    raw = v / 4
    mag = 10 ** math.floor(math.log10(raw))
    step = next(m * mag for m in (1, 2, 2.5, 5, 10) if m * mag >= raw)
    return step * 4


def bar_chart(row, names, width=560):
    """Horizontal bars, Ohm in slot-1 blue, competitors in neutral gray; ranges drawn low..high."""
    items = []
    if row["ohm"] is not None:
        items.append(("Ohm", row["ohm"], row["ohm"], True, fmt_num(row["ohm"], row["unit"]), "measured_local",
                      row["ohm_display"]))
    for bid, c in row["competitors"].items():
        if c["bounds"]:
            lo, hi = c["bounds"]
            short = fmt_num(lo, row["unit"]) if lo == hi else f"{fmt_num(lo)}–{fmt_num(hi, row['unit'])}"
            items.append((names[bid], lo, hi, False, short, c["source_type"], c["display"]))
    if len(items) < 2:
        return ""
    top = nice_top(max(hi for _, _, hi, *_ in items) or 1)
    label_w, val_w, bar_h, gap = 170, 130, 18, 12
    plot_w = width - label_w - val_w
    h = len(items) * (bar_h + gap) + 26
    out = [f'<svg class="chart" viewBox="0 0 {width} {h}" role="img" '
           f'aria-label="{esc(row["label"])}: Ohm versus peers">']
    for k in range(5):  # hairline grid
        x = label_w + plot_w * k / 4
        out.append(f'<line x1="{x:.1f}" y1="4" x2="{x:.1f}" y2="{h - 22}" class="grid"/>')
        out.append(f'<text x="{x:.1f}" y="{h - 6}" class="tick" text-anchor="middle">{esc(fmt_num(top * k / 4))}</text>')
    for n, (name, lo, hi, is_ohm, disp, st, full) in enumerate(items):
        y = 6 + n * (bar_h + gap)
        tip = f"{name}: {full} ({(st or '').replace('_', ' ')})"
        out.append(f'<g class="mark" data-tip="{esc(tip)}">')
        out.append(f'<rect x="0" y="{y - 4}" width="{width}" height="{bar_h + 8}" fill="transparent"/>')
        out.append(f'<text x="{label_w - 10}" y="{y + bar_h * 0.7:.1f}" class="lab{" strong" if is_ohm else ""}" '
                   f'text-anchor="end">{esc(name)}</text>')
        w_lo = max(2.0, plot_w * lo / top)
        w_hi = max(2.0, plot_w * hi / top)
        fill = SERIES_OHM if is_ohm else "var(--neutral-bar)"
        if hi > lo:  # range: solid to the low end, lighter to the high end
            out.append(f'<rect x="{label_w}" y="{y}" width="{w_hi:.1f}" height="{bar_h}" rx="4" '
                       f'fill="{fill}" opacity="0.35"/>')
        out.append(f'<rect x="{label_w}" y="{y}" width="{w_lo:.1f}" height="{bar_h}" rx="4" fill="{fill}"/>')
        out.append(f'<text x="{label_w + w_hi + 8:.1f}" y="{y + bar_h * 0.7:.1f}" class="val">{esc(disp)}</text>')
        out.append("</g>")
    out.append("</svg>")
    return "".join(out)


def radar_chart(axes, names, size=420):
    if len(axes) < 3:
        return ""
    cx = cy = size / 2
    rad = size / 2 - 70
    n = len(axes)

    def pt(i, s):
        a = -math.pi / 2 + 2 * math.pi * i / n
        return cx + rad * s * math.cos(a), cy + rad * s * math.sin(a)

    out = [f'<svg class="chart radar" viewBox="-80 0 {size + 160} {size}" role="img" '
           'aria-label="Per-dimension score, Ohm versus best documented competitor">']
    for ring in (0.25, 0.5, 0.75, 1.0):
        poly = " ".join(f"{x:.1f},{y:.1f}" for x, y in (pt(i, ring) for i in range(n)))
        out.append(f'<polygon points="{poly}" class="grid" fill="none"/>')
    for i, ax in enumerate(axes):
        x, y = pt(i, 1.0)
        out.append(f'<line x1="{cx}" y1="{cy}" x2="{x:.1f}" y2="{y:.1f}" class="grid"/>')
        lx, ly = pt(i, 1.18)
        anchor = "middle" if abs(lx - cx) < 10 else ("start" if lx > cx else "end")
        out.append(f'<text x="{lx:.1f}" y="{ly + 4:.1f}" class="tick" text-anchor="{anchor}">{esc(ax["label"])}</text>')
    ohm_pts = [pt(i, ax["scores"].get("ohm") or 0) for i, ax in enumerate(axes)]
    out.append('<polygon points="' + " ".join(f"{x:.1f},{y:.1f}" for x, y in ohm_pts)
               + f'" fill="{SERIES_OHM}" fill-opacity="0.16" stroke="{SERIES_OHM}" stroke-width="2"/>')
    for i, ax in enumerate(axes):
        x, y = ohm_pts[i]
        s = ax["scores"].get("ohm")
        tip = f"Ohm on {ax['label']}: {s:.2f}" if s is not None else f"Ohm on {ax['label']}: n/a"
        out.append(f'<g class="mark" data-tip="{esc(tip)}"><circle cx="{x:.1f}" cy="{y:.1f}" r="12" '
                   f'fill="transparent"/><circle cx="{x:.1f}" cy="{y:.1f}" r="4.5" fill="{SERIES_OHM}" '
                   'stroke="var(--surface)" stroke-width="2"/></g>')
    for i, ax in enumerate(axes):
        comp = [(b, s) for b, s in ax["scores"].items() if b != "ohm" and s is not None]
        if comp:
            b, s = max(comp, key=lambda t: t[1])
            x, y = pt(i, s)
            tip = f"Best documented competitor on {ax['label']}: {names[b]} ({s:.2f})"
            out.append(f'<g class="mark" data-tip="{esc(tip)}"><circle cx="{x:.1f}" cy="{y:.1f}" r="12" '
                       f'fill="transparent"/><circle cx="{x:.1f}" cy="{y:.1f}" r="5" fill="none" '
                       'stroke="var(--series-2)" stroke-width="2.5"/></g>')
    out.append("</svg>")
    return "".join(out)


CSS = """
:root{color-scheme:light;--page:#f9f9f9;--surface:#ffffff;--ink:#191919;--ink-2:#666666;--grid:#e7e7e7;
--axis:#c2c2c2;--ring:rgba(11,11,11,.10);--series-1:#257de0;--series-2:#f47230;--neutral-bar:#a3a3a3;
--good:#006c10;--chip:#f1f1f1}
@media (prefers-color-scheme:dark){:root:not([data-theme="light"]){color-scheme:dark;--page:#0b0b0b;
--surface:#191919;--ink:#efefef;--ink-2:#9c9c9c;--grid:#303030;--axis:#474747;--ring:rgba(255,255,255,.10);
--series-1:#338ced;--series-2:#e76624;--neutral-bar:#6b6b6b;--good:#53c556;--chip:#242424}}
:root[data-theme="dark"]{color-scheme:dark;--page:#0b0b0b;--surface:#191919;--ink:#efefef;--ink-2:#9c9c9c;
--grid:#303030;--axis:#474747;--ring:rgba(255,255,255,.10);--series-1:#338ced;--series-2:#e76624;
--neutral-bar:#6b6b6b;--good:#53c556;--chip:#242424}
*{box-sizing:border-box}
body{margin:0;background:var(--page);color:var(--ink);font:14px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif}
main{max-width:1180px;margin:0 auto;padding:32px 20px 64px}
h1{font-size:26px;margin:0 0 4px;letter-spacing:-.01em}h2{font-size:18px;margin:40px 0 12px}
h3{font-size:15px;margin:0 0 2px}
.sub{color:var(--ink-2);margin:0 0 20px}
.grid-tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:12px}
.tile,.card{background:var(--surface);border:1px solid var(--ring);border-radius:12px;padding:16px}
.tile .k{color:var(--ink-2);font-size:12px;text-transform:uppercase;letter-spacing:.04em}
.tile .v{font-size:19px;font-weight:600;margin:4px 0}.tile .c{color:var(--ink-2);font-size:12.5px}
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,520px),1fr));gap:14px}
.card.wide{grid-column:1/-1}
.card p{color:var(--ink-2);margin:2px 0 10px;font-size:13px}
.chart{width:100%;height:auto;display:block}.radar{max-width:600px;margin:0 auto}
.grid{stroke:var(--grid);stroke-width:1}.tick{fill:var(--ink-2);font-size:11px;font-variant-numeric:tabular-nums}
.lab{fill:var(--ink);font-size:12.5px}.lab.strong{font-weight:700}.val{fill:var(--ink-2);font-size:12px}
.mark{cursor:default}.mark:hover .val{fill:var(--ink)}
.legend{display:flex;gap:16px;flex-wrap:wrap;color:var(--ink-2);font-size:12.5px;margin:8px 0}
.sw{display:inline-block;width:10px;height:10px;border-radius:3px;margin-right:6px;vertical-align:-1px}
.tablewrap{overflow-x:auto;background:var(--surface);border:1px solid var(--ring);border-radius:12px}
table{border-collapse:collapse;width:100%;font-size:12.5px;min-width:1400px}
table.mini{min-width:640px}.grp{display:block;font-weight:400;font-size:10.5px;color:var(--ink-2)}
th.g-reference,td.g-reference{color:var(--ink-2)}th.g-odysseys,td.g-odysseys{background:var(--chip)}
th,td{padding:8px 10px;border-bottom:1px solid var(--grid);text-align:left;vertical-align:top}
th{position:sticky;top:0;background:var(--surface);font-weight:600}
td.ohm{font-weight:600}tr.dim td{background:var(--chip);font-weight:600}
td .adv{display:block;color:var(--ink-2);font-size:11.5px}
.st{display:inline-block;font-size:10px;border-radius:4px;padding:0 4px;margin-left:4px;border:1px solid var(--axis);
color:var(--ink-2);text-decoration:none}
.chips{display:flex;gap:8px;flex-wrap:wrap;margin:6px 0 0}.chip{background:var(--chip);border-radius:999px;
padding:2px 10px;font-size:12px;color:var(--ink-2)}
ol.cites{font-size:12.5px;color:var(--ink-2);padding-left:20px}ol.cites li{margin:4px 0}
a{color:var(--series-1)}
#tip{position:fixed;pointer-events:none;background:var(--ink);color:var(--surface);padding:6px 9px;border-radius:6px;
font-size:12px;max-width:340px;z-index:9;opacity:0;transition:opacity .08s}
.caveat{color:var(--ink-2);font-size:12.5px}
"""

JS = """
const tip=document.getElementById('tip');
document.querySelectorAll('.mark').forEach(m=>{
 m.addEventListener('mousemove',e=>{tip.textContent=m.dataset.tip;tip.style.opacity=1;
  const x=Math.min(e.clientX+14,innerWidth-tip.offsetWidth-8);tip.style.left=x+'px';tip.style.top=(e.clientY+14)+'px'});
 m.addEventListener('mouseleave',()=>{tip.style.opacity=0});});
"""

ST_LABEL = {"measured_local": "M", "published_literature": "P", "architectural_baseline": "A"}


def odysseys_table(ody, baselines, names):
    """Per-task scores and minutes on the matched Odysseys v2 tasks: Ohm beside each leaderboard entry."""
    spec = baselines.get("odysseys_v2", {})
    peers = list(spec.get("per_task", {}).items())
    head = "".join(f"<th>{esc(names.get(b, b))}</th>" for b, _ in peers)
    out = ['<div class="tablewrap" style="margin-top:10px"><table class="mini"><thead><tr><th>Task</th>'
           f'<th>Ohm</th>{head}</tr></thead><tbody>']
    for t in ody["tasks"]:
        cells = "".join(f"<td>{fmt_num(v[t['id']][0])}% · {fmt_num(v[t['id']][1])}m</td>"
                        if t["id"] in v else "<td>—</td>" for _, v in peers)
        out.append(f"<tr><td>#{esc(t['id'].split('-')[-1].lstrip('0'))} {esc(t.get('title') or '')}</td>"
                   f"<td class=\"ohm\">{fmt_num(t['score'])}% · {fmt_num(t['minutes'])}m "
                   f"<span class=\"adv\">{t['met']}/{t['total']} items</span></td>{cells}</tr>")
    out.append("</tbody></table></div>")
    return "".join(out)


def arch_table(rows, ids, names, cite):
    """Documented capabilities, one column per product that documents any of them."""
    cols = [i for i in ids if any(r["competitors"][i]["source_type"] for r in rows)]
    out = ['<div class="tablewrap" style="margin-top:6px"><table class="mini"><thead><tr><th></th><th>Ohm</th>'
           + "".join(f"<th>{esc(names[i])}</th>" for i in cols) + "</tr></thead><tbody>"]
    for r in rows:
        cells = "".join((f"<td>{esc(r['competitors'][i]['display'])}{cite(r['competitors'][i])}</td>"
                         if r["competitors"][i]["source_type"] else '<td style="color:var(--ink-2)">—</td>')
                        for i in cols)
        out.append(f'<tr><td>{esc(r["label"])}</td><td class="ohm">{esc(r["ohm_display"])}</td>{cells}</tr>')
    out.append("</tbody></table></div>")
    return "".join(out)


def render_html(rows, heads, axes, baselines, ohm, scan, generated, h2h_raw=None):
    names = {b["id"]: b["short"] for b in baselines["browsers"]}
    ids = [b["id"] for b in baselines["browsers"]]
    groups = {b["id"]: b.get("group", "peer") for b in baselines["browsers"]}
    group_names = baselines.get("groups", {})
    meta = ohm["_meta"]
    cites, cite_index = [], {}

    def cite(c):
        if not c.get("citation"):
            return ""
        urls = c.get("url") or []
        key = (c["citation"], tuple([urls] if isinstance(urls, str) else urls))
        if key not in cite_index:
            cites.append(key)
            cite_index[key] = len(cites)
        n = cite_index[key]
        st = c.get("source_type") or ""
        return (f'<a class="st" href="#c{n}" title="{esc(st.replace("_", " "))}: {esc(c["citation"])}">'
                f'{ST_LABEL.get(st, "?")}{n}</a>')

    p = []
    p.append('<!DOCTYPE html>\n<html lang="en"><head><meta charset="utf-8">'
             '<meta name="viewport" content="width=device-width,initial-scale=1">')
    p.append(f"<title>Ohm head-to-head</title><style>{CSS}</style></head><body><main>")
    p.append("<h1>Ohm vs Aside, Strawberry, Radian, Zephium and Odysseys v2</h1>")
    dirty = " (dirty tree)" if meta["git"].get("dirty") else ""
    p.append(f'<p class="sub">Ohm numbers come from the hill-climb scoreboard of {esc(meta["scoreboard_generated_at"])}, '
             f'commit {esc(meta["git"].get("commit"))}{dirty}, the State-0 gate, the bundle scan and the graded Odysseys v2 run. '
             f'Peer numbers are measured on this Mac, published by the vendor or the Odysseys v2 leaderboard, or '
             f'architectural baselines with no number, each with its source. Chrome, Safari and LLM-agent literature '
             f'are reference anchors. Generated {esc(generated)}.</p>')
    p.append('<div class="grid-tiles">')
    for h in heads:
        p.append(f'<div class="tile"><div class="k">{esc(h["title"])}</div><div class="v">{esc(h["text"])}</div>'
                 f'<div class="c">{esc(h["caveat"])}</div></div>')
    p.append("</div>")

    live = h2h_table(h2h_raw)
    if live:
        p.append('<h2>Live head-to-head on this Mac</h2>')
        p.append(f'<p class="sub">{esc(h2h_caption(h2h_raw))} Ohm\'s State-0 is one idle process on first install; '
                 'Aside and Safari figures are a read-only sample of whatever session is already open. Every temporary '
                 'Aside tab the runner opened was closed; Safari was not touched.</p>')
        p.append('<div class="tablewrap"><table style="min-width:720px"><thead><tr><th>Measure</th><th>Ohm</th>'
                 '<th>Aside</th><th>Safari</th></tr></thead><tbody>')
        for a, b, c, d in live:
            p.append(f'<tr><td>{esc(a)}</td><td class="ohm">{esc(b)}</td><td>{esc(c)}</td><td>{esc(d)}</td></tr>')
        p.append("</tbody></table></div>")
        notes = [h2h_raw.get("speedometer", {}).get("aside", {}).get("caveat"),
                 h2h_raw.get("speedometer", {}).get("safari", {}).get("note"),
                 "; ".join(f"{k}: {v}" for k, v in h2h_raw.get("read", {}).get("method", {}).items())]
        p.append('<ul class="caveat">' + "".join(f"<li>{esc(x)}</li>" for x in notes if x) + "</ul>")

    p.append("<h2>Per dimension</h2>")
    p.append('<div class="legend"><span><i class="sw" style="background:var(--series-1)"></i>Ohm (measured)</span>'
             '<span><i class="sw" style="background:var(--neutral-bar)"></i>Competitor, best case solid, '
             'published range lighter</span></div>')
    p.append('<div class="cards">')
    by_dim = {}
    for r in rows:
        by_dim.setdefault(r["dimension"], []).append(r)
    for dim in baselines["dimensions"]:
        wide = " wide" if dim["id"] in ("odysseys_v2", "architecture", "page_read") else ""
        p.append(f'<section class="card{wide}"><h3>{esc(dim["title"])}</h3><p>{esc(dim["question"])}</p>')
        charted = False
        for r in by_dim.get(dim["id"], []):
            if r["metric"] in dim.get("chart_metrics", []):
                svg = bar_chart(r, names)
                if svg:
                    p.append(f'<div class="tick" style="margin:6px 0 2px">{esc(r["label"])}</div>{svg}')
                    charted = True
        if dim["id"] == "odysseys_v2":
            p.append(odysseys_table(ohm["odysseys_v2"], baselines, names))
        if not dim.get("chart_metrics"):
            p.append(arch_table(by_dim.get(dim["id"], []), ids, names, cite))
        elif not charted:
            p.append('<p class="caveat">No competitor has published a number for this dimension, so there is '
                     'nothing honest to chart. See the table for what each product documents.</p>')
        p.append(f'<p class="caveat">{esc(dim.get("caveat", ""))}</p></section>')
    p.append("</div>")

    if axes:
        p.append("<h2>Shape of the lead</h2>")
        p.append('<div class="card"><p>Each axis scores 1.0 for the best value anyone has on that metric and '
                 'shrinks in proportion. Orange marks the best documented competitor on that axis, taken at its most '
                 'favourable published end. An axis with no orange dot has no published competitor number. Suites '
                 'differ (see caveats), so read this as a map of where evidence exists, not a single score.</p>')
        p.append(radar_chart(axes, names))
        p.append('<div class="legend" style="justify-content:center"><span><i class="sw" '
                 'style="background:var(--series-1)"></i>Ohm</span><span><i class="sw" '
                 'style="border:2px solid var(--series-2);background:none"></i>Best documented competitor</span></div>')
        rules = sorted({a["rule"] for a in axes})
        p.append(f'<p class="caveat">Normalisation: {esc(", ".join(rules))}.</p></div>')

    p.append("<h2>Full table</h2>")
    p.append('<p class="caveat">Source tags: <b>M</b> measured on this Mac · <b>P</b> published literature · '
             '<b>A</b> architectural baseline (reasoned from documented design; no number published). '
             'The number after the tag points to the citation list.</p>')
    p.append('<div class="tablewrap"><table><thead><tr><th>Metric</th><th>Ohm</th>'
             + "".join(f'<th class="g-{esc(groups[i])}">{esc(names[i])}'
                       f'<span class="grp">{esc(group_names.get(groups[i], groups[i]))}</span></th>' for i in ids)
             + "</tr></thead><tbody>")
    dim = None
    for r in rows:
        if r["dimension"] != dim:
            dim = r["dimension"]
            p.append(f'<tr class="dim"><td colspan="{len(ids) + 2}">{esc(r["dimension_title"])}</td></tr>')
        ohm_c = cite({"citation": r["ohm_source"], "source_type": "measured_local"}) if r["ohm_source"] else ""
        cells = []
        for i in ids:
            c = r["competitors"][i]
            if not c["source_type"]:
                cells.append(f'<td class="g-{esc(groups[i])}" style="color:var(--ink-2)">—</td>')
                continue
            adv = f'<span class="adv">Ohm: {esc(c["advantage"])}</span>' if c["advantage"] else ""
            note = f' title="{esc(c["notes"])}"' if c.get("notes") else ""
            cls = f' class="g-{esc(groups[i])}"'
            cells.append(f"<td{cls}{note}>{esc(c['display'])}{cite(c)}{adv}</td>")
        p.append(f'<tr><td>{esc(r["label"])}</td><td class="ohm">{esc(r["ohm_display"])}{ohm_c}</td>'
                 + "".join(cells) + "</tr>")
    p.append("</tbody></table></div>")

    if scan:
        p.append("<h2>Installed on this Mac</h2><div class=\"tablewrap\"><table style=\"min-width:640px\">"
                 "<thead><tr><th>App</th><th>Bundle on disk</th><th>Engine</th><th>Running now (RSS sum)</th></tr>"
                 "</thead><tbody>")
        for bid, s in scan.items():
            run = s.get("running")
            p.append(f"<tr><td>{esc(names.get(bid, 'Ohm'))}</td><td>{s['bundle_mb']:,.0f} MB</td>"
                     f"<td>{esc(s['engine'])}</td><td>"
                     + (f"{run['rss_mb_sum']:,.0f} MB in {run['processes']} processes" if run else "not sampled")
                     + "</td></tr>")
        p.append("</tbody></table></div><p class=\"caveat\">Read-only: bundle sizes from file blocks; running "
                 "memory only with --sample-running, summed RSS of processes already open (an upper bound that "
                 "double-counts shared pages and depends on open tabs). Safari's engine lives in the OS, so its "
                 "bundle size understates it. No browser was launched or quit.</p>")

    p.append("<h2>Method and limits</h2><ul class=\"caveat\">")
    for line in baselines.get("method_notes", []):
        p.append(f"<li>{esc(line)}</li>")
    p.append("</ul>")
    p.append("<h2>Citations</h2><ol class=\"cites\">")
    for n, (c, urls) in enumerate(cites, 1):
        link = "".join(f' <a href="{esc(u)}">{esc(u)}</a>' for u in urls)
        p.append(f'<li id="c{n}">{esc(c)}{link}</li>')
    p.append("</ol></main><div id=\"tip\" role=\"tooltip\"></div>")
    p.append(f"<script>{JS}</script></body></html>")
    return "\n".join(p)


# ---------------------------------------------------------------- main

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--scoreboard", default=os.path.join(HERE, "latest_scoreboard.json"))
    ap.add_argument("--baselines", default=os.path.join(HERE, "baselines", "competitor_baselines.json"))
    ap.add_argument("--state0-json", default=STATE0_JSON)
    ap.add_argument("--odysseys-json", default=ODYSSEYS_JSON, help="graded Ohm Odysseys v2 run summary")
    ap.add_argument("--head2head-json", default=H2H_JSON, help="live Mac head-to-head from run_mac_head2head.py")
    ap.add_argument("--run-state0", action="store_true", help="run verify_state0_ohm.sh before comparing")
    ap.add_argument("--app", default=DEFAULT_APP, help="Ohm.app for --run-state0 and the bundle scan")
    ap.add_argument("--no-local-scan", action="store_true", help="skip the installed-bundle scan")
    ap.add_argument("--sample-running", action="store_true",
                    help="also sum RSS of browser processes that are already running (read-only)")
    ap.add_argument("--out-json", default=os.path.join(HERE, "latest_comparison.json"))
    ap.add_argument("--out-html", default=os.path.join(HERE, "browser_comparison.html"))
    args = ap.parse_args(argv)

    baselines = load_json(args.baselines)
    board = load_json(args.scoreboard)
    if args.run_state0:
        run_state0(args.app, args.state0_json)
    ref = baselines["ohm_reference"]
    state0 = ohm_state0(args.state0_json, ref["state0"])
    odysseys = ohm_odysseys(args.odysseys_json, ref["odysseys_v2"])
    scan = {} if args.no_local_scan else local_scan(
        baselines, args.app if os.path.isdir(args.app) else None, args.sample_running)
    h2h_raw, h2h = mac_h2h(args.head2head_json)
    ohm = ohm_metrics(board, state0, odysseys, scan.get("ohm", {}).get("bundle_mb", ref["bundle_mb"]), h2h)

    rows = compare(baselines, ohm, scan, h2h)
    heads = headlines(rows, baselines, ohm)
    axes = radar(rows, baselines)
    generated = dt.datetime.now().astimezone().isoformat(timespec="seconds")

    report = {"schema": 2, "generated_at": generated, "baselines_updated": baselines.get("updated"),
              "ohm": ohm, "headlines": heads, "rows": rows, "radar": axes, "local_scan": scan,
              "mac_head2head": {"source": os.path.relpath(args.head2head_json, REPO) if h2h_raw else None, **h2h}}
    with open(args.out_json, "w") as f:
        json.dump(report, f, indent=2, default=lambda o: None)
        f.write("\n")
    with open(args.out_html, "w") as f:
        f.write(render_html(rows, heads, axes, baselines, ohm, scan, generated, h2h_raw))
    print(markdown(rows, heads, baselines, ohm, scan, h2h_raw))
    print(f"\nwrote {os.path.relpath(args.out_json, REPO)} and {os.path.relpath(args.out_html, REPO)}",
          file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
