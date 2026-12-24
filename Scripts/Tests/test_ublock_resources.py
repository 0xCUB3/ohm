#!/usr/bin/env python3
"""The check that the app can download its scriptlet resources.

Without them every scriptlet rule is dropped with no error anywhere, so ads a
page's own data carries play while the filter lists look healthy.
"""

from __future__ import annotations

import hashlib
import importlib.util
import io
from pathlib import Path
import unittest
from unittest import mock
from urllib.error import HTTPError


SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/control-plane/ublock-resources/ublock_resources.py"


def load_module():
    spec = importlib.util.spec_from_file_location("ohm_ublock_resources", SCRIPT)
    if spec is None or spec.loader is None:
        raise RuntimeError("Unable to load ublock_resources.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class PublishedResourcesTests(unittest.TestCase):
    def test_only_the_pinned_file_at_the_address_the_core_downloads_passes(self) -> None:
        module = load_module()
        pinned = b'[{"name":"set-constant.js"}]\n'
        lock = {**module.read_lock(), "assetSHA256": hashlib.sha256(pinned).hexdigest()}
        url = module.address(lock)

        def problem(**answer) -> str | None:
            with mock.patch.object(module.urllib.request, "urlopen", **answer) as opened:
                found = module.download_problem(lock)
            self.assertEqual(opened.call_args.args, (url,))
            return found

        self.assertIsNone(problem(return_value=io.BytesIO(pinned)))
        self.assertIn("404", problem(side_effect=HTTPError(url, 404, "Not Found", None, None)) or "")
        self.assertIn("not the lock's", problem(return_value=io.BytesIO(b"[]\n")) or "")


if __name__ == "__main__":
    unittest.main()
