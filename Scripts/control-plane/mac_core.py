#!/usr/bin/env python3
"""Publish the native core for the Mac as a NativeAOT library.

The Xcode build's core phase (build-apple-core.py) does the same. A release,
the local install and the review targets call this directly:

    python3 Scripts/control-plane/mac_core.py [--output DIR]
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

REPOSITORY = Path(__file__).resolve().parents[2]
# Ohm for Mac runs on Apple silicon only.
RUNTIME = "osx-arm64"
LIBRARY = "OhmKernel.Native.dylib"
DEFAULT_OUTPUT = REPOSITORY / "OhmKernel/artifacts/mac-core"


def dotnet_path():
    """The .NET SDK the core builds with, or None without one."""
    candidates = [os.environ.get("OHM_DOTNET"), shutil.which("dotnet"),
                  str(Path.home() / ".dotnet/dotnet"), "/usr/local/share/dotnet/dotnet"]
    return next((p for p in candidates if p and Path(p).is_file()), None)


def publish(dotnet, output: Path, environment=None, cross_checks=False) -> Path:
    """Publishes the core under `output`, and answers its library there."""
    published = output / f"publish-{RUNTIME}"
    subprocess.run([dotnet, "publish", "src/OhmKernel.Native", "-c", "Release", "-r", RUNTIME,
                    "--artifacts-path", str(output / "intermediates"), "-o", str(published), "--nologo",
                    f"-p:OhmCrossChecks={'true' if cross_checks else 'false'}"],
                   cwd=REPOSITORY / "OhmKernel", env=environment, check=True)
    library = output / LIBRARY
    pending = library.with_suffix(".pending")
    shutil.copy2(published / LIBRARY, pending)
    pending.replace(library)
    return library


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="Where the library goes")
    args = parser.parse_args()
    dotnet = dotnet_path()
    if dotnet is None:
        sys.exit("Install the SDK in OhmKernel/global.json, or run Scripts/control-plane/install-dotnet.sh")
    print(publish(dotnet, args.output.resolve()))


if __name__ == "__main__":
    main()
