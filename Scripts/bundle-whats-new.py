#!/usr/bin/env python3
"""Bundle recent public changes for one Apple platform, newest version first."""

import argparse
import json
from pathlib import Path
import subprocess
import sys

import release_note_catalog as catalog


def recent_changes(root: Path, platform: str) -> list[dict]:
    documents = catalog.documents_in(root / catalog.CATALOG_DIRECTORY)
    try:
        versions = catalog.fragment_versions(root, "HEAD")
    except (catalog.CatalogValidationError, OSError, subprocess.CalledProcessError) as error:
        # Without main's history only named version files have reliable versions.
        print(f"Using versioned release notes only: {error}", file=sys.stderr)
        documents = [(path, text) for path, text in documents if catalog.named_version(path) is not None]
        versions = None

    releases = []
    count = 0
    for notes in reversed(catalog.assemble(documents, versions).versions):
        entries = notes.public_entries(platform)
        if not entries:
            continue
        groups = {category: [] for category in catalog.PUBLIC_CATEGORIES}
        for entry in entries:
            groups[entry.category].append({"id": entry.identifier, "message": entry.message})
        releases.append({"version": str(notes.version), **groups})
        count += len(entries)
        if count >= 30:  # Keep the last version whole.
            break
    return releases


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("mac", "ios"))
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    changes = recent_changes(Path.cwd(), args.platform)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(changes, ensure_ascii=False, separators=(",", ":")) + "\n")
