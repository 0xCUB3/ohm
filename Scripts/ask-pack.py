#!/usr/bin/env python3
"""Build, sign, check and install an Ask pack.

An Ask pack is what Ask says rather than what it does: its prompts, tool
descriptions, site playbooks, model names and the page visuals are drawn in.
The app ships the one in Packages/OhmCore/Sources/OhmCore/AskPack, and a newer
signed one replaces it without an app build (`AskPack.swift` decides).

    ask-pack.py build OUTPUT           make a pack from the repository's files
    ask-pack.py sign PACK              sign it, with the release key on standard input
    ask-pack.py verify PACK            check it as the app does
    ask-pack.py install PACK           put a signed pack where this Mac's Ohm looks

A pack takes its version from git, as Ohm does, and Ohm uses it only when it is
newer than the app. To try edits without a signature, start a Debug build with
OHM_ASK_PACK naming the repository's folder; each new chat reads it again.

The private key is read as `windows_update_feed.py` reads it, never made or
shown here.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import pathlib
import shutil
import sys
import tempfile

import ohm_version
import windows_update_feed as release

REPOSITORY = pathlib.Path(__file__).resolve().parent.parent
SOURCE = REPOSITORY / "Packages/OhmCore/Sources/OhmCore/AskPack"
INSTALLED = pathlib.Path.home() / "Library/Application Support/Ohm/Ask"
MANIFEST = "manifest.json"
SIGNATURE = "manifest.sig"


class PackError(Exception):
    pass


def contents(folder: pathlib.Path) -> list[str]:
    """The files a pack is made of, without its manifest and signature."""
    paths = (path.relative_to(folder) for path in folder.rglob("*") if path.is_file())
    return sorted(path.as_posix() for path in paths
                  if not any(part.startswith(".") for part in path.parts)
                  and path.as_posix() not in (MANIFEST, SIGNATURE))


def digest(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(output: pathlib.Path, version: str | None) -> None:
    if output.exists():
        raise PackError(f"{output} is already there")
    chosen = ohm_version.Version.parse(version) if version else ohm_version.place(REPOSITORY).version
    manifest = json.loads((SOURCE / MANIFEST).read_text(encoding="utf-8"))
    files = contents(SOURCE)
    for name in files:
        (output / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SOURCE / name, output / name)
    manifest |= {"version": str(chosen), "files": {name: digest(output / name) for name in files}}
    (output / MANIFEST).write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Ask pack {chosen}, {len(files)} files, for Ohm {manifest['minimumAppVersion']} or later: {output}")


def check_files(pack: pathlib.Path) -> dict:
    """The manifest of a pack that is whole and says no more than Ohm knows."""
    manifest = json.loads((pack / MANIFEST).read_text(encoding="utf-8"))
    differing = set(manifest["files"]) ^ set(contents(SOURCE))
    if differing:
        raise PackError(f"Not the files Ohm knows: {', '.join(sorted(differing))}")
    changed = [name for name, value in manifest["files"].items() if digest(pack / name) != value]
    if changed:
        raise PackError(f"Changed since it was built: {', '.join(changed)}")
    return manifest


def sign(pack: pathlib.Path, key_file: str) -> None:
    check_files(pack)
    text = sys.stdin.read() if key_file == "-" else pathlib.Path(key_file).read_text(encoding="utf-8")
    key = release.SigningKey.from_sparkle(text)
    if key.public_key != base64.b64decode(release.RELEASE_PUBLIC_KEY):
        raise PackError("The private key is not the one Ohm checks packs with")
    signature = base64.b64encode(key.sign((pack / MANIFEST).read_bytes())).decode()
    (pack / SIGNATURE).write_text(signature + "\n", encoding="utf-8")
    verify(pack)


def verify(pack: pathlib.Path) -> str:
    """The version of a pack the app would take."""
    if not (pack / SIGNATURE).is_file():
        raise PackError("The pack is not signed")
    signature = base64.b64decode((pack / SIGNATURE).read_text(encoding="utf-8"))
    key = base64.b64decode(release.RELEASE_PUBLIC_KEY)
    if not release.verify(key, signature, (pack / MANIFEST).read_bytes()):
        raise PackError("The release key did not sign this pack")
    version = check_files(pack)["version"]
    print(f"Ask pack {version} is whole and signed")
    return version


def install(pack: pathlib.Path) -> None:
    destination = INSTALLED / str(ohm_version.Version.parse(verify(pack)))
    if destination.exists():
        raise PackError(f"{destination} is already there")
    INSTALLED.mkdir(parents=True, exist_ok=True)
    # Renamed into place whole, so Ohm never finds half a pack.
    with tempfile.TemporaryDirectory(prefix=".installing-", dir=INSTALLED) as folder:
        shutil.copytree(pack, pathlib.Path(folder) / "pack")
        (pathlib.Path(folder) / "pack").rename(destination)
    print(f"Installed {destination}; the next new chat uses it if this Mac's Ohm is older")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    making = commands.add_parser("build", help="Make a pack from the repository's files")
    making.add_argument("output", type=pathlib.Path)
    making.add_argument("--version", help="X.Y.Z (default: the version git gives this commit)")
    signing = commands.add_parser("sign", help="Sign a pack with the release key")
    signing.add_argument("pack", type=pathlib.Path)
    signing.add_argument("--key-file", default="-", help="The private key's file, or - for standard input")
    for name, text in (("verify", "Check a pack as the app does"), ("install", "Put a signed pack in this Mac's Ohm")):
        commands.add_parser(name, help=text).add_argument("pack", type=pathlib.Path)

    args = parser.parse_args()
    try:
        if args.command == "build":
            build(args.output, args.version)
        elif args.command == "sign":
            sign(args.pack, args.key_file)
        elif args.command == "verify":
            verify(args.pack)
        else:
            install(args.pack)
    except (PackError, release.FeedError, ohm_version.VersionError, OSError, KeyError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
