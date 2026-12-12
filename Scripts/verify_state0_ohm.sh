#!/bin/bash
# State-0 gate: launches a built Ohm.app in a throwaway isolated session,
# samples it at T+3s and T+12s, and fails unless the idle app stays inside its
# memory budget, opens no network flows or agent sockets, starts no engine
# helpers, holds only the core session database and sits idle.
#
#   Scripts/verify_state0_ohm.sh --app <Ohm.app> [--product webkit|chromium]
#       [--budget-mb 120] [--json-out <path>] [--first-install]
#
# --first-install adds OHM_SHOW_ONBOARDING=1, which opens the real
# first-install session instead of the isolated preview seed (whose tabs fetch
# favicons). Exit status: 0 pass, 1 a check failed, 2 usage or launch error.
#
# Network is checked twice: lsof -i for BSD sockets at each sample, and a
# nettop stream from launch to T+12 for every flow, because URLSession traffic
# runs over user-space (Skywalk) flows that lsof never lists, and nettop's
# counters cover only flows still open.
set -uo pipefail

app="" product="webkit" budget_mb=120 json_out="" first_install=0
usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
while (($#)); do
  case "$1" in
    --app) app="${2:-}"; shift 2 ;;
    --product) product="${2:-}"; shift 2 ;;
    --budget-mb) budget_mb="${2:-}"; shift 2 ;;
    --json-out) json_out="${2:-}"; shift 2 ;;
    --first-install) first_install=1; shift ;;
    -h|--help) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done
[[ -d "$app" ]] || { echo "--app must name a .app bundle" >&2; exit 2; }
[[ "$product" == webkit || "$product" == chromium ]] || { echo "--product is webkit or chromium" >&2; exit 2; }
[[ "$budget_mb" =~ ^[0-9]+$ ]] || { echo "--budget-mb must be an integer" >&2; exit 2; }

plist="$app/Contents/Info.plist"
executable="$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"
[[ -x "$executable" ]] || { echo "no executable at $executable" >&2; exit 2; }

work="$(mktemp -d /tmp/ohm-state0.XXXXXX)"
home="$work/home" samples="$work/samples"
mkdir -p "$home" "$samples"
isolation_id="state0-$$"
suite="$bundle_id.isolated.$isolation_id"
pid="" nettop_pid=""

# cfprefsd ignores CFFIXED_USER_HOME, so the app's own defaults domain lands
# in the real ~/Library/Preferences. Keep a copy to put back afterwards.
had_domain=0
if defaults export "$bundle_id" "$work/domain.plist" 2>/dev/null; then had_domain=1; fi

webkit_helpers() { pgrep -f 'com\.apple\.WebKit\.(WebContent|Networking|GPU)' | sort; }
webkit_before="$(webkit_helpers)"

cleanup() {
  [[ -n "$nettop_pid" ]] && kill "$nettop_pid" 2>/dev/null
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    local children; children="$(pgrep -P "$pid" | tr '\n' ' ')"
    kill -TERM "$pid" 2>/dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -KILL "$pid" $children 2>/dev/null
  fi
  if ((had_domain)); then defaults import "$bundle_id" "$work/domain.plist" 2>/dev/null
  else defaults delete "$bundle_id" >/dev/null 2>&1; fi
  defaults delete "$suite" >/dev/null 2>&1
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

extra_env=()
((first_install)) && extra_env+=(OHM_SHOW_ONBOARDING=1)
started=$(date +%s)
env HOME="$home" CFFIXED_USER_HOME="$home" \
  OHM_ISOLATED_SESSION=1 OHM_ISOLATED_PERSISTENCE_ID="$isolation_id" OHM_RESET_SESSION=1 \
  ${extra_env[@]+"${extra_env[@]}"} "$executable" >"$work/app.log" 2>&1 &
pid=$!
nettop -p "$pid" -L 13 -s 1 -x -n -J bytes_in,bytes_out >"$samples/nettop.stream" 2>/dev/null &
nettop_pid=$!

wait_until() { # seconds after launch
  while (($(date +%s) - started < $1)); do
    kill -0 "$pid" 2>/dev/null || { echo "Ohm exited early:" >&2; tail -20 "$work/app.log" >&2; exit 2; }
    sleep 0.2
  done
}

# Captures what every check reads, under $samples/<label>.*
sample() {
  local s="$samples/$1"
  footprint -f bytes -p "$pid" >"$s.footprint" 2>/dev/null
  footprint -f bytes --noCategories -p "$pid" >"$s.phys" 2>/dev/null
  lsof -a -p "$pid" -i -nP 2>/dev/null | tail -n +2 >"$s.inet"
  lsof -p "$pid" -nP -F tn 2>/dev/null >"$s.files"
  pgrep -P "$pid" | while read -r child; do ps -o pid=,command= -p "$child"; done >"$s.children"
  comm -13 <(echo "$webkit_before") <(webkit_helpers) | grep . | while read -r helper; do
    ps -o pid=,command= -p "$helper"; done >"$s.webkit"
  find "$home" -path '*Agents*' -name '*.sock' 2>/dev/null >"$s.agent_sockets"
  ps -M -p "$pid" | tail -n +2 | wc -l | tr -d ' ' >"$s.threads"
}
cpu_seconds() { # accumulated CPU of the process as seconds
  ps -o time= -p "$pid" | awk -F'[:]' '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; printf "%.2f", s }'
}

wait_until 3;  sample t3
wait_until 8;  cpu8=$(cpu_seconds)
wait_until 12; cpu12=$(cpu_seconds); sample t12
wait "$nettop_pid" 2>/dev/null; nettop_pid=""  # 13 one-second samples end near T+13

python3 - "$samples" "$product" "$budget_mb" "$json_out" "$cpu8" "$cpu12" "$app" "$first_install" <<'PY'
import json, os, re, sys

samples, product, budget_mb, json_out, cpu8, cpu12, app, first_install = sys.argv[1:]
budget_mb = int(budget_mb)
MB = 1024 * 1024

def read(label, kind):
    with open(os.path.join(samples, f"{label}.{kind}")) as f:
        return f.read()

def lines(label, kind):
    return [l for l in read(label, kind).splitlines() if l.strip()]

def phys(label):
    m = re.search(r"phys_footprint:\s+(\d+) B", read(label, "phys"))
    peak = re.search(r"phys_footprint_peak:\s+(\d+) B", read(label, "phys"))
    return (int(m[1]) / MB if m else None, int(peak[1]) / MB if peak else None)

def categories(label, top=8):
    rows = []
    for l in read(label, "footprint").splitlines():
        m = re.match(r"\s*(\d+) B\s+(\d+) B\s+(\d+) B\s+(\d+)\s+(.+?)\s*$", l)
        if m and m[5] != "TOTAL":
            rows.append({"category": m[5], "dirty_mb": round(int(m[1]) / MB, 1),
                         "clean_mb": round(int(m[2]) / MB, 1), "reclaimable_mb": round(int(m[3]) / MB, 1),
                         "regions": int(m[4])})
    return sorted(rows, key=lambda r: -r["dirty_mb"])[:top]

def flows_seen():
    """Every flow the nettop stream showed, with the most bytes it reached."""
    flows = {}
    with open(os.path.join(samples, "nettop.stream")) as f:
        for l in f:
            cols = l.strip().split(",")
            if len(cols) >= 3 and "<->" in cols[0]:
                seen = flows.setdefault(cols[0], [0, 0])
                seen[0] = max(seen[0], int(cols[1] or 0))
                seen[1] = max(seen[1], int(cols[2] or 0))
    return [{"flow": k, "bytes_in": v[0], "bytes_out": v[1]} for k, v in sorted(flows.items(), key=lambda i: -i[1][0])]

def mapped(label, needle):
    return sorted({l[1:] for l in lines(label, "files") if l.startswith("n") and needle in l})

def sqlite_files(label):
    paths = {l[1:] for l in lines(label, "files") if l.startswith("n")}
    return sorted(p for p in paths if re.search(r"\.(sqlite3?|db)(-wal|-shm|-journal)?$", p))

checks = []
def check(name, ok, **detail):
    checks.append({"check": name, "pass": bool(ok), **detail})

fp3, _ = phys("t3")
fp12, peak = phys("t12")
check("phys_footprint", fp12 is not None and fp12 <= budget_mb,
      t3_mb=round(fp3 or 0, 1), t12_mb=round(fp12 or 0, 1), peak_mb=round(peak or 0, 1), budget_mb=budget_mb,
      top_categories=categories("t12"))

flows = flows_seen()
inet = sorted(set(lines("t3", "inet") + lines("t12", "inet")))
check("no_network", not flows and not inet, inet_sockets=inet, flows=flows,
      bytes_in=sum(f["bytes_in"] for f in flows), bytes_out=sum(f["bytes_out"] for f in flows))

agent = sorted(set(lines("t3", "agent_sockets") + lines("t12", "agent_sockets")
                   + [p for p in mapped("t12", "Agents/") if p.endswith(".sock")]))
check("no_agent_sockets", not agent, sockets=agent)

helpers = sorted(set(lines("t3", "webkit") + lines("t12", "webkit")))
check("no_webkit_helpers", not helpers, helpers=helpers)

if product == "chromium":
    framework = mapped("t12", "Chromium Framework.framework/")
    children = sorted(set(lines("t3", "children") + lines("t12", "children")))
    check("chromium_not_loaded", not framework and not children,
          framework_mapped=framework[:5], child_processes=children)

databases = sqlite_files("t12")
core_session = [p for p in databases if re.search(r"/session\.sqlite(-wal|-shm|-journal)?$", p)]
extra = [p for p in databases if p not in core_session]
check("sqlite_core_session_only", core_session and not extra, core_session=core_session, extra=extra)

cpu_percent = (float(cpu12) - float(cpu8)) / 4 * 100
threads = int(read("t12", "threads").strip() or 0)
check("idle_cpu", cpu_percent < 1.0, cpu_percent_t8_t12=round(cpu_percent, 2), threads=threads)

report = {"app": app, "product": product, "first_install": first_install == "1",
          "pass": all(c["pass"] for c in checks), "checks": checks}
if json_out:
    with open(json_out, "w") as f:
        json.dump(report, f, indent=2)

for c in checks:
    status = "PASS" if c["pass"] else "FAIL"
    name = c["check"]
    if name == "phys_footprint":
        print(f"{status} {name}: {c['t12_mb']} MB at T+12 (T+3 {c['t3_mb']}, peak {c['peak_mb']}, budget {budget_mb})")
        for r in c["top_categories"]:
            print(f"       {r['dirty_mb']:>7.1f} MB  {r['category']}")
    elif name == "no_network":
        print(f"{status} {name}: {len(c['inet_sockets'])} inet sockets, {len(c['flows'])} flows, "
              f"{c['bytes_in']} B in / {c['bytes_out']} B out (T+0..12)")
        for f in c["flows"][:8]:
            print(f"       {f['flow']}  {f['bytes_in']} B in")
    elif name == "idle_cpu":
        print(f"{status} {name}: {c['cpu_percent_t8_t12']}% over T+8..12, {c['threads']} threads")
    else:
        shown = {k: v for k, v in c.items() if k not in ("check", "pass") and v}
        print(f"{status} {name}" + (f": {json.dumps(shown)[:400]}" if shown else ""))
print("STATE-0 GATE:", "PASS" if report["pass"] else "FAIL")
sys.exit(0 if report["pass"] else 1)
PY
exit $?
