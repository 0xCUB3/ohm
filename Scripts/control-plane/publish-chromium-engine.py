#!/usr/bin/env python3
"""Publish the locally built Chromium engine for release workflows to download.

Run after `build-chromium-baseline.py` finishes for the current sources. The
engine is only published when the external tree holds exactly this branch's
host patch and overlay and its build output is current, so the release that
downloads it by key compiles against the same engine it was published for.
Publishing is idempotent: an engine already released under its key is left
as it is, and publishing removes the engine's draft candidate.

`--candidate` uploads the same verified engine to a draft release named by
`chromium_engine.candidate_tag` instead, where a scheduled update leaves it for
review. Release packaging never reads that release, and nothing publishes it.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chromium_engine  # noqa: E402
import chromium_fork  # noqa: E402
from repository import REPOSITORY  # noqa: E402


def run(*command, **kwargs):
    return subprocess.run(list(map(str, command)), check=True, text=True, **kwargs)


def read_json(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def sha256(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="The pinned external Chromium checkout")
    parser.add_argument("--ninja", required=True, type=Path)
    parser.add_argument("--repository", default=REPOSITORY)
    parser.add_argument("--dry-run", action="store_true", help="Verify and package without uploading")
    parser.add_argument("--candidate", action="store_true",
                        help="Upload to the engine's draft candidate release; publish nothing")
    parser.add_argument("--host", default=chromium_engine.MAC, choices=[chromium_engine.MAC],
                        help="The engine's host (default: mac-arm64)")
    args = parser.parse_args()

    source = args.source.resolve()
    # A managed source is <workspace>/sources/<preparation key>/src.
    managed = source.parent / "prepared.json"
    if managed.is_file():
        with chromium_fork.exclusive_workspace(source.parents[2]):
            publish(args)
    else:
        publish(args)


def publish(args):
    repo = Path(__file__).resolve().parents[2]
    source = args.source.resolve()
    host = args.host
    lock = read_json(repo / "OhmEngines/Chromium/source.lock.json")
    for cpu in lock["architectures"]:
        if not chromium_fork.performance_configuration_matches(source, lock, cpu=cpu):
            raise SystemExit(f"Published engines require the pinned performance configuration, SDK and PGO "
                             f"profile for {cpu}")
    outputs = [architecture["output"] for architecture in lock["architectures"].values()]
    run(sys.executable, repo / "Scripts/control-plane/prepare-chromium.py", "--source", source, "--verify-only")
    key = chromium_engine.engine_key(repo, host)
    tag, asset = chromium_engine.release_tag(key, host), chromium_engine.asset_name(key, host)
    candidate = chromium_engine.candidate_tag(key)

    # The tree must hold this branch's reviewed patch output and overlay.
    validation = run(sys.executable, repo / "Scripts/control-plane/apply-chromium-host.py",
                     "--source", source, "--host", host, capture_output=True).stdout
    if "(after)" not in validation:
        raise SystemExit("Apply the host to the checkout before publishing: " + validation.strip())
    for overlay in (root / "Overlay" for root in chromium_engine.layer_roots(host, repo)):
        for path in overlay.rglob("*"):
            if path.is_file() and (source / path.relative_to(overlay)).read_bytes() != path.read_bytes():
                raise SystemExit(f"The checkout's overlay differs from the branch: {path.relative_to(overlay)}")
    headers = [repo / "OhmEngines/Chromium/Apple/OhmChromiumHost.h",
               repo / "OhmKernel/native/ContentFilter/include/ohm_content_filter.h"]
    headers += [repo / "OhmContracts/include" / name for name in
                ("ohm_core.h", "ohm_app.h", "ohm_engine.h", "ohm_engine_contract.h")]
    for header in headers:
        if (source / "chrome/browser/ui/ohm" / header.name).read_bytes() != header.read_bytes():
            raise SystemExit(f"The checkout's contract header differs from the branch: {header.name}")

    # And every architecture's build must have nothing left to do.
    for output in outputs:
        plan = run(args.ninja, "-C", source / output, "-n", "chrome", capture_output=True).stdout
        if "no work to do" not in plan:
            raise SystemExit(f"The {output} build is not current; run build-chromium-baseline.py first")

    # The universal engine merges them again here, so it holds exactly what
    # they built, every executable must hold every architecture, and the
    # browser executable must be Ohm's own entry point.
    try:
        browser = chromium_fork.universal_engine(source, lock)
        chromium_fork.require_ohm_launch(browser)
    except ValueError as error:
        raise SystemExit(str(error)) from None
    helpers = browser.glob("Contents/Frameworks/*.framework/Versions/*/Helpers/*.app")
    if unknown := chromium_engine.unknown_engine_helpers(helpers):
        raise SystemExit(f"Unknown engine helpers {unknown}: add each to ENGINE_HELPER_KINDS in chromium_engine.py")
    existing = subprocess.run(["gh", "release", "view", tag, "--repo", args.repository, "--json", "assets,isDraft,body"],
                              capture_output=True, text=True)
    release = json.loads(existing.stdout) if existing.returncode == 0 else None
    if release and not release["isDraft"]:
        names = {item["name"] for item in release["assets"]}
        if {asset, f"{asset}.sha256"} <= names and key in release["body"]:
            print(f"{tag} is already published.")
            if not args.candidate and not args.dry_run:
                remove_candidate(args.repository, candidate)
            return
        raise SystemExit("Published engine release is incomplete or has a different full key; refusing to overwrite it")
    if args.candidate:
        tag = candidate
        existing = subprocess.run(["gh", "release", "view", tag, "--repo", args.repository, "--json", "isDraft"],
                                  capture_output=True, text=True)
        if existing.returncode == 0 and not json.loads(existing.stdout)["isDraft"]:
            raise SystemExit(f"{tag} is published; a candidate must stay a draft")

    with tempfile.TemporaryDirectory(prefix="ohm-engine-") as temporary:
        archive = Path(temporary) / asset
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", browser, archive)
        digest = sha256(archive)
        checksum = Path(temporary) / f"{asset}.sha256"
        checksum.write_text(f"{digest}  {asset}\n", encoding="utf-8", newline="\n")
        print(f"Packaged {asset} ({archive.stat().st_size // (1 << 20)} MiB, sha256 {digest}).")
        if args.dry_run:
            return
        provenance = Path(temporary) / f"{asset}.json"
        source_commit = run("git", "-C", repo, "rev-parse", "HEAD", capture_output=True).stdout.strip()
        details = {"configuration": "performance", "sdkVersion": lock["performanceInputs"]["macSDKVersion"],
                   "pgoSHA256": {cpu: architecture["pgoSHA256"] for cpu, architecture in lock["architectures"].items()},
                   "architectures": list(lock["architectures"])}
        provenance.write_text(json.dumps({"schemaVersion": 1, "engineKey": key,
            "chromium": lock["chromium"]["version"], "sourceArchiveSHA256": lock["chromium"]["sourceArchiveSha256"],
            **details, "archiveSHA256": digest, "sourceCommit": source_commit}, indent=2) + "\n",
            encoding="utf-8", newline="\n")
        purpose = ("an unpublished candidate for review. Release packaging never reads it; a maintainer publishes "
                   f"the engine as `{chromium_engine.release_tag(key)}`" if args.candidate else "for release packaging")
        notes = (f"Chromium {lock['chromium']['version']} with Ohm's native host, {purpose}.\n\n"
                 f"Engine key `{key}`, computed by `Scripts/control-plane/chromium_engine.py` over the "
                 f"engine inputs of commit `{source_commit}`.\n"
                 "This is not an installable browser; releases package it with Ohm's UI and sign it.")
        if existing.returncode != 0:
            title = f"Ohm Chromium engine {'candidate ' if args.candidate else ''}{key[:16]}"
            run("gh", "release", "create", tag, "--repo", args.repository, "--draft", "--prerelease", "--latest=false",
                "--title", title, "--notes", notes)
        # Only an unpublished draft can be resumed or replaced. The release becomes
        # visible to app packaging after all assets have uploaded successfully.
        run("gh", "release", "upload", tag, archive, checksum, provenance, "--repo", args.repository, "--clobber")
        if args.candidate:
            print(f"Uploaded the candidate engine to the draft {tag}.")
            if output := os.environ.get("GITHUB_OUTPUT"):
                with open(output, "a") as stream:
                    stream.write(f"candidate={tag}\n")
            return
        run("gh", "release", "edit", tag, "--repo", args.repository, "--draft=false", "--latest=false")
        print(f"Published {tag}.")
        remove_candidate(args.repository, candidate)


def remove_candidate(repository, candidate):
    """Delete the engine's draft candidate, now that the engine is published."""
    found = subprocess.run(["gh", "release", "view", candidate, "--repo", repository, "--json", "isDraft"],
                           capture_output=True, text=True)
    if found.returncode == 0 and json.loads(found.stdout)["isDraft"]:
        run("gh", "release", "delete", candidate, "--repo", repository, "--yes")
        print(f"Removed the draft candidate {candidate}.")


if __name__ == "__main__":
    main()
