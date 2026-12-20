#!/usr/bin/env python3
"""Behavioral coverage for Scripts/validate.sh parallel orchestration."""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
VALIDATE_SCRIPT = REPOSITORY_ROOT / "Scripts" / "validate.sh"


class ValidateScriptTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary_directory = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary_directory.name)
        (self.root / "Scripts" / "Tests").mkdir(parents=True)
        (self.root / "Ohm.xcodeproj").mkdir()
        self.bin_dir = self.root / "bin"
        self.bin_dir.mkdir()
        self.log_file = self.root / "xcodebuild-invocations.log"
        self.swift_log_file = self.root / "swift-invocations.log"
        self.derived_data = self.root / "derived"

        shutil.copy2(VALIDATE_SCRIPT, self.root / "Scripts" / "validate.sh")
        bootstrap = self.root / "Scripts" / "bootstrap.sh"
        bootstrap.write_text("#!/bin/zsh\nprint bootstrap-ok\n")
        bootstrap.chmod(0o755)

        fake_xcodebuild = self.bin_dir / "xcodebuild"
        fake_xcodebuild.write_text(
            "#!/bin/zsh\n"
            "set -euo pipefail\n"
            "printf '%s\\n' \"$*\" >> \"$OHM_TEST_XCODEBUILD_LOG\"\n"
            "if [[ \"$*\" == *\"-scheme OhmMobile\"* ]]; then\n"
            "  print 'ios-output'\n"
            "  exit \"${OHM_TEST_IOS_EXIT:-0}\"\n"
            "fi\n"
            "print 'macos-output'\n"
            "exit \"${OHM_TEST_MACOS_EXIT:-0}\"\n"
        )
        fake_xcodebuild.chmod(0o755)

        fake_swift = self.bin_dir / "swift"
        fake_swift.write_text(
            "#!/bin/zsh\n"
            "set -euo pipefail\n"
            "printf '%s\\n' \"$*\" >> \"$OHM_TEST_SWIFT_LOG\"\n"
            "if [[ -n \"${OHM_TEST_SWIFT_FAIL_PKG:-}\" && \"$*\" == *\"$OHM_TEST_SWIFT_FAIL_PKG\"* ]]; then\n"
            "  print \"swift-fail:$OHM_TEST_SWIFT_FAIL_PKG\"\n"
            "  exit \"${OHM_TEST_SWIFT_EXIT:-1}\"\n"
            "fi\n"
            "print 'swift-output'\n"
        )
        fake_swift.chmod(0o755)

        (self.root / "Scripts" / "Tests" / "test_stub.py").write_text(
            "import unittest\n"
            "class StubTests(unittest.TestCase):\n"
            "    def test_stub(self):\n"
            "        self.assertTrue(True)\n"
        )

    def tearDown(self) -> None:
        self.temporary_directory.cleanup()

    def run_validate(self, **extra_env: str) -> subprocess.CompletedProcess[str]:
        env = os.environ | {
            "PATH": f"{self.bin_dir}{os.pathsep}{os.environ['PATH']}",
            "OHM_DERIVED_DATA_PATH": str(self.derived_data),
            "OHM_TEST_XCODEBUILD_LOG": str(self.log_file),
            "OHM_TEST_SWIFT_LOG": str(self.swift_log_file),
        } | extra_env
        return subprocess.run(
            [str(self.root / "Scripts" / "validate.sh")],
            cwd=self.root,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_runs_macos_ios_and_package_tests_with_distinct_derived_data_paths(self) -> None:
        result = self.run_validate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("=== script tests (passed) ===", result.stdout)
        self.assertIn("=== macOS tests (passed) ===", result.stdout)
        self.assertIn("=== iOS tests (passed) ===", result.stdout)
        self.assertIn("=== package tests (passed) ===", result.stdout)
        self.assertIn("macos-output", result.stdout)
        self.assertIn("ios-output", result.stdout)
        self.assertIn("swift-output", result.stdout)

        invocations = self.log_file.read_text().splitlines()
        self.assertEqual(len(invocations), 2)
        macos_call = next(line for line in invocations if "-scheme Ohm " in line)
        ios_call = next(line for line in invocations if "-scheme OhmMobile " in line)
        self.assertIn(f"-derivedDataPath {self.derived_data}/macos", macos_call)
        self.assertIn(f"-derivedDataPath {self.derived_data}/ios", ios_call)

        swift_invocations = self.swift_log_file.read_text().splitlines()
        self.assertEqual(
            swift_invocations,
            [
                "test --package-path Packages/OhmCore",
                "test --package-path Packages/OhmDeviceLink",
                "test --package-path Packages/OhmPageProbe",
                "test --package-path Packages/OhmMemory --skip MemoryV2RouterTests/routerLatency",
                "test --package-path Packages/OhmAgentRuntime --no-parallel",
            ],
        )

    def test_propagates_failure_and_reports_failing_track_log(self) -> None:
        result = self.run_validate(OHM_TEST_IOS_EXIT="42")
        self.assertEqual(result.returncode, 42)
        self.assertIn("=== macOS tests (passed) ===", result.stdout)
        self.assertIn("=== iOS tests (failed, exit 42) ===", result.stderr)
        self.assertIn("=== package tests (passed) ===", result.stdout)
        self.assertIn("ios-output", result.stderr)

    def test_propagates_package_test_failure_after_running_all_packages(self) -> None:
        result = self.run_validate(OHM_TEST_SWIFT_FAIL_PKG="Packages/OhmCore", OHM_TEST_SWIFT_EXIT="17")
        self.assertEqual(result.returncode, 17)
        self.assertIn("=== macOS tests (passed) ===", result.stdout)
        self.assertIn("=== iOS tests (passed) ===", result.stdout)
        self.assertIn("=== package tests (failed, exit 17) ===", result.stderr)
        self.assertIn("swift-fail:Packages/OhmCore", result.stderr)
        self.assertEqual(len(self.swift_log_file.read_text().splitlines()), 5)


if __name__ == "__main__":
    unittest.main()
