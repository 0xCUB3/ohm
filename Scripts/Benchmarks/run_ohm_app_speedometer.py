#!/usr/bin/env python3
"""Speedometer 3.1 inside the real Ohm.app, in a throwaway isolated session.

  python3 Scripts/Benchmarks/run_ohm_app_speedometer.py [--app <Ohm.app>] [--iterations 10] [--out <json>]

Launches a Release Ohm.app the way Scripts/verify_state0_ohm.sh does (temporary HOME, OHM_ISOLATED_SESSION=1, a fresh
OHM_ISOLATED_PERSISTENCE_ID, OHM_RESET_SESSION=1), hands it the Speedometer URL with startAutomatically=true through
`open -a`, which reaches the app's own link handler and opens a real Ohm tab, and waits for the run to finish. The score
is read from the page's #result-number over Accessibility once Ohm's WebKit processes go idle, so no Accessibility
query runs during the benchmark. The isolated app is terminated, and its defaults domain restored, on every exit path.

Ohm's agent socket (`ohm-browser mcp`) is not used: a fresh isolated session has agents turned off, and turning them
on, admitting the helper and allowing scripts all need the person's approval in Settings. Accessibility is used instead,
so the process running this script needs Accessibility access (System Settings › Privacy & Security › Accessibility).

Ohm comes to the front for the run, because a hidden or occluded tab is throttled; --background leaves focus alone and
records whether Ohm was frontmost. Results go to /tmp/ohm-app-speedometer.json, which run_hillclimb.py reports under
track 6. Exit status: 0 scored, 1 no score, 2 usage or launch error. Python 3.9+ standard library and swiftc only.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import platform
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

DEFAULT_APP = "/private/tmp/ohm-private-dd/Build/Products/Release/Ohm.app"
DEFAULT_OUT = "/tmp/ohm-app-speedometer.json"
SPEEDO_URL = "https://browserbench.org/Speedometer3.1/?iterationCount={n}&startAutomatically=true"
WEBKIT_HELPERS = r"com\.apple\.WebKit\.(WebContent|GPU|Networking)"

# One small Accessibility and AppKit reader, compiled per run so it always matches this script.
AX_SWIFT = r"""
import AppKit
import ApplicationServices

func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var out: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
}
func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ element: AXUIElement) -> String { value(element, kAXRoleAttribute) as? String ?? "" }
func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "trusted":
    emit(["trusted": AXIsProcessTrusted()])
case "running":
    emit(["pids": NSRunningApplication.runningApplications(withBundleIdentifier: args[2]).map { Int($0.processIdentifier) }])
case "front":
    emit(["pid": Int(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1)])
case "windows":
    let app = AXUIElementCreateApplication(pid_t(args[2])!)
    emit(["windows": (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).count])
case "read":
    let app = AXUIElementCreateApplication(pid_t(args[2])!)
    AXUIElementSetMessagingTimeout(app, 5)
    var areas: [AXUIElement] = []
    var visited = 0
    func findAreas(_ element: AXUIElement, _ depth: Int) {
        visited += 1
        guard visited < 4000, depth < 40 else { return }
        if role(element) == "AXWebArea" { areas.append(element); return }
        children(element).forEach { findAreas($0, depth + 1) }
    }
    (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).forEach { findAreas($0, 0) }
    func text(_ element: AXUIElement) -> String {
        if role(element) == "AXStaticText", let string = value(element, kAXValueAttribute) as? String { return string }
        return children(element).map(text).joined()
    }
    var pages: [[String: Any]] = []
    for area in areas {
        let url = (value(area, "AXURL") as? URL)?.absoluteString ?? ""
        guard url.contains("Speedometer") else { pages.append(["url": url]); continue }
        var found: [String: String] = [:]
        var nodes = 0
        // Speedometer's own UI only: nested web areas are the workload iframe.
        func walk(_ element: AXUIElement, _ depth: Int) {
            nodes += 1
            guard nodes < 20000, depth < 60, found.count < 2 else { return }
            if let id = value(element, "AXDOMIdentifier") as? String, id == "result-number" || id == "confidence-number" {
                found[id] = text(element).trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            for child in children(element) where role(child) != "AXWebArea" { walk(child, depth + 1) }
        }
        walk(area, 0)
        pages.append(["url": url, "result": found["result-number"] ?? "", "confidence": found["confidence-number"] ?? ""])
    }
    emit(["pages": pages])
default:
    FileHandle.standardError.write(Data("usage: ax trusted|running <bundle id>|front|windows <pid>|read <pid>\n".utf8))
    exit(64)
}
"""


def log(*parts):
    print("[ohm-app-speedometer]", *parts, file=sys.stderr, flush=True)


def now():
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


class Ax:
    def __init__(self, work):
        source, self.binary = os.path.join(work, "ax.swift"), os.path.join(work, "ax")
        with open(source, "w", encoding="utf-8") as handle:
            handle.write(AX_SWIFT)
        built = subprocess.run(["swiftc", "-O", source, "-o", self.binary], capture_output=True, text=True)
        if built.returncode != 0:
            raise SystemExit(f"swiftc failed:\n{built.stderr[-2000:]}")

    def __call__(self, *args):
        proc = subprocess.run([self.binary, *map(str, args)], capture_output=True, text=True, timeout=60)
        return json.loads(proc.stdout) if proc.returncode == 0 and proc.stdout.strip() else {}


def webkit_helper_pids():
    proc = subprocess.run(["pgrep", "-f", WEBKIT_HELPERS], capture_output=True, text=True)
    return {int(pid) for pid in proc.stdout.split()}


def cpu_seconds(pids):
    """Total CPU time used so far by the live processes among `pids`."""
    if not pids:
        return 0.0
    proc = subprocess.run(["ps", "-o", "time=", "-p", ",".join(map(str, pids))], capture_output=True, text=True)
    total = 0.0
    for stamp in proc.stdout.split():
        days, _, clock = stamp.rpartition("-")
        seconds = 0.0
        for part in clock.split(":"):
            seconds = seconds * 60 + float(part)
        total += seconds + (int(days) * 86400 if days else 0)
    return total


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def wait_until(predicate, timeout, interval=0.5):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = predicate()
        if result:
            return result
        time.sleep(interval)
    return None


def parse_score(text):
    match = re.search(r"\d+(?:\.\d+)?", text or "")
    return float(match.group()) if match else None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", default=DEFAULT_APP, help=f"Release Ohm.app to run (default {DEFAULT_APP})")
    parser.add_argument("--iterations", type=int, default=10, help="Speedometer iterations (default 10)")
    parser.add_argument("--out", default=DEFAULT_OUT, help=f"result JSON path (default {DEFAULT_OUT})")
    parser.add_argument("--timeout", type=int, default=900, help="seconds to wait for a score (default 900)")
    parser.add_argument("--background", action="store_true", help="open the page without bringing Ohm forward")
    args = parser.parse_args(argv)

    app = os.path.abspath(args.app)
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as handle:
            info = plistlib.load(handle)
    except OSError:
        log(f"--app must name a built .app bundle: {app}")
        return 2
    bundle_id, executable = info["CFBundleIdentifier"], os.path.join(app, "Contents", "MacOS", info["CFBundleExecutable"])
    url = SPEEDO_URL.format(n=args.iterations)

    work = tempfile.mkdtemp(prefix="ohm-speedo.")
    home, isolation_id = os.path.join(work, "home"), f"speedometer-{os.getpid()}"
    os.makedirs(home)
    domain_backup = os.path.join(work, "domain.plist")
    # cfprefsd ignores CFFIXED_USER_HOME, so the app's defaults land in the real domain; put it back afterwards.
    had_domain = subprocess.run(["defaults", "export", bundle_id, domain_backup], capture_output=True).returncode == 0
    proc = None
    log_file = open(os.path.join(work, "app.log"), "w")
    try:
        ax = Ax(work)
        if not ax("trusted").get("trusted"):
            log("this process lacks Accessibility access, which reading the score needs")
            return 2
        others = ax("running", bundle_id).get("pids") or []
        if others:
            # `open -a` must reach the isolated copy, so no other copy of this bundle may run.
            log(f"another {bundle_id} is already running (pid {', '.join(map(str, others))}); quit it first")
            return 2

        helpers_before = webkit_helper_pids()
        env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, OHM_ISOLATED_SESSION="1",
                   OHM_ISOLATED_PERSISTENCE_ID=isolation_id, OHM_RESET_SESSION="1")
        launched = time.monotonic()
        proc = subprocess.Popen([executable, "-ApplePersistenceIgnoreState", "YES"], env=env,
                                stdout=log_file, stderr=subprocess.STDOUT, start_new_session=True)
        log(f"launched {app} as pid {proc.pid} (isolation id {isolation_id})")
        if not wait_until(lambda: proc.pid in (ax("running", bundle_id).get("pids") or [])
                          and ax("windows", proc.pid).get("windows"), 60):
            log("Ohm did not open a window within 60 s")
            return 2

        subprocess.run(["open", *(["-g"] if args.background else []), "-a", app, url], check=True)
        log(f"opened {url}")

        # Speedometer saturates Ohm's WebKit processes until its summary appears; idle after busy means done.
        started, busy_seen, idle_streak, score_read = time.monotonic(), False, 0, None
        last = None
        while time.monotonic() - started < args.timeout and alive(proc.pid) and proc.poll() is None:
            pids = {proc.pid} | (webkit_helper_pids() - helpers_before)
            used, stamp = cpu_seconds(pids), time.monotonic()
            if last:
                cores = (used - last[0]) / max(stamp - last[1], 1e-3)
                busy_seen = busy_seen or cores > 0.5
                idle_streak = idle_streak + 1 if busy_seen and cores < 0.15 else 0
            last = (used, stamp)
            if idle_streak >= 3:
                pages = ax("read", proc.pid).get("pages") or []
                speedo = next((p for p in pages if "Speedometer" in p.get("url", "")), None)
                if speedo and parse_score(speedo.get("result")) is not None:
                    score_read = speedo
                    break
                idle_streak = 0  # a pause between suites, or still loading; keep waiting
            time.sleep(2)

        front = ax("front").get("pid")
        if score_read is None:
            log(f"no Speedometer score within {args.timeout} s (Ohm {'running' if proc.poll() is None else 'exited'})")
            log_file.flush()
            with open(log_file.name, encoding="utf-8", errors="replace") as handle:
                for line in handle.read().splitlines()[-20:]:
                    log("app.log:", line)
            return 1
        caveats = []
        if front != proc.pid:
            caveats.append("Ohm was not the frontmost app when the run finished, so its tab may have been throttled")
        result = {
            "schema": 1,
            "measured_at": now(),
            "app": app,
            "bundle_id": bundle_id,
            "version": info.get("CFBundleShortVersionString"),
            "build": info.get("CFBundleVersion"),
            "machine": {"model": platform.machine(), "macos": platform.mac_ver()[0]},
            "url": url,
            "iterations": args.iterations,
            "score": parse_score(score_read.get("result")),
            "confidence": score_read.get("confidence") or None,
            "seconds": round(time.monotonic() - started, 1),
            "launch_to_score_seconds": round(time.monotonic() - launched, 1),
            "harness": "real Ohm.app tab in an isolated session (OHM_ISOLATED_SESSION=1, fresh persistence id, "
                       "OHM_RESET_SESSION=1), opened through `open -a`, scored from #result-number over Accessibility "
                       "after Ohm's WebKit processes went idle",
            "frontmost_at_end": front == proc.pid,
            "caveats": caveats,
            "runner": "Scripts/Benchmarks/run_ohm_app_speedometer.py",
        }
        with open(args.out, "w", encoding="utf-8") as handle:
            json.dump(result, handle, indent=2)
            handle.write("\n")
        print(json.dumps(result, indent=2))
        log(f"score {result['score']} {result['confidence'] or ''} written to {args.out}")
        return 0
    finally:
        if proc and proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
            try:
                proc.wait(10)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait(5)
        log_file.close()
        if had_domain:
            subprocess.run(["defaults", "delete", bundle_id], capture_output=True)  # import alone keeps added keys
            subprocess.run(["defaults", "import", bundle_id, domain_backup], capture_output=True)
        else:
            subprocess.run(["defaults", "delete", bundle_id], capture_output=True)
        suite = f"{bundle_id}.isolated.{isolation_id}"
        subprocess.run(["defaults", "delete", suite], capture_output=True)
        # cfprefsd leaves the emptied suite behind as a `{}` plist that `defaults delete` no longer finds.
        suite_file = os.path.expanduser(f"~/Library/Preferences/{suite}.plist")
        try:
            with open(suite_file, "rb") as handle:
                if not plistlib.load(handle):
                    os.remove(suite_file)
        except (OSError, plistlib.InvalidFileException):
            pass
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
