#!/usr/bin/env python3
"""Regression coverage for Ohm's direct macOS release signing path."""

from __future__ import annotations

import pathlib
import importlib.util
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from datetime import datetime
from unittest import mock

REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
RELEASE_WORKFLOW = REPOSITORY_ROOT / ".github" / "workflows" / "release-publish.yml"
PACKAGING_SPEC = importlib.util.spec_from_file_location(
    "package_chromium_host", REPOSITORY_ROOT / "Scripts/control-plane/package-chromium-host.py")
PACKAGING = importlib.util.module_from_spec(PACKAGING_SPEC)
PACKAGING_SPEC.loader.exec_module(PACKAGING)

class DirectDistributionContractTests(unittest.TestCase):

    def test_updates_require_the_newest_os_needed_by_the_engine_or_native_ui(self) -> None:
        for engine, native_ui, expected in (("13.0", "26.1", "26.1"), ("27.0", "26.1", "27.0"),
                                            ("10.9", "10.15.1", "10.15.1")):
            with self.subTest(engine=engine, native_ui=native_ui):
                self.assertEqual(PACKAGING.minimum_system_version(
                    {"LSMinimumSystemVersion": engine}, {"LSMinimumSystemVersion": native_ui}), expected)
        with self.assertRaises(KeyError):
            PACKAGING.minimum_system_version({"LSMinimumSystemVersion": "13.0"}, {})
        with self.assertRaises(ValueError):
            PACKAGING.minimum_system_version({"LSMinimumSystemVersion": "13.0"},
                                             {"LSMinimumSystemVersion": "$(MACOSX_DEPLOYMENT_TARGET)"})


    def test_release_note_cursor_advances_atomically_with_the_signed_appcast(self) -> None:
        workflow = RELEASE_WORKFLOW.read_text()

        self.assertIn("release_note_marker:", workflow)
        self.assertIn('release_note_state_filename="release-note-publication.json"', workflow)
        self.assertIn('--previous-entry "$RELEASE_NOTE_MARKER"', workflow)
        self.assertIn("release_note_publication.py advance", workflow)
        self.assertIn(
            'git -C "$updates_checkout" add "$appcast_filename" "$webkit_appcast_filename" README.md '
            '"$release_note_state_filename"',
            workflow,
        )
        self.assertEqual(workflow.count("release_note_publication.py advance"), 1)
        self.assertLess(
            workflow.index("release_note_publication.py advance"),
            workflow.index('git -C "$updates_checkout" push origin HEAD:updates'),
        )


    def test_every_renderer_and_gpu_helper_flavor_gets_jit_and_unknown_helpers_are_refused(self) -> None:
        for name, expected in (("Chromium Helper (Renderer).app", True), ("Chromium Helper (GPU).app", True),
                               ("Chromium Helper (Aperitif Renderer).app", True),
                               ("Chromium Helper (Aperitif GPU).app", True), ("Chromium Helper.app", False),
                               ("Chromium Helper (Aperitif).app", False), ("Updater.app", False)):
            with self.subTest(name=name):
                self.assertEqual(PACKAGING.needs_jit(pathlib.Path(name)), expected)
        self.assertEqual(PACKAGING.unknown_engine_helpers([
            pathlib.Path("Chromium Helper (Renderer).app"), pathlib.Path("Chromium Helper (Plugin).app"),
            pathlib.Path("Updater.app")]), ["Chromium Helper (Plugin).app"])

    def test_helpers_take_the_package_identity_so_local_network_access_is_never_shared(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            frameworks = pathlib.Path(temporary)
            helpers = frameworks / "Chromium Framework.framework/Versions/157.0.0.0/Helpers"
            built = {"Chromium Helper (Aperitif).app": "org.chromium.Chromium.helper",
                     "Chromium Helper (Aperitif Renderer).app": "org.chromium.Chromium.helper.renderer"}
            for name, identifier in built.items():
                (helpers / name / "Contents").mkdir(parents=True)
                (helpers / name / "Contents/Info.plist").write_bytes(
                    plistlib.dumps({"CFBundleIdentifier": identifier}))

            PACKAGING.identify_engine_helpers(frameworks, "org.chromium.Chromium", "com.pauldavis.ohm")

            identifiers = {name: plistlib.loads((helpers / name / "Contents/Info.plist").read_bytes())
                           ["CFBundleIdentifier"] for name in built}
            self.assertEqual(identifiers, {"Chromium Helper (Aperitif).app": "com.pauldavis.ohm.helper",
                                           "Chromium Helper (Aperitif Renderer).app":
                                               "com.pauldavis.ohm.helper.renderer"})
            for name, identifier in {**built, "Chromium Helper (Aperitif).app": "org.example.helper"}.items():
                (helpers / name / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier}))
            with self.assertRaisesRegex(SystemExit, "org.example.helper"):
                PACKAGING.identify_engine_helpers(frameworks, "org.chromium.Chromium", "com.pauldavis.ohm")

    def test_the_credential_provider_is_signed_as_its_profile_allows_or_only_sandboxed(self) -> None:
        def profile(suffix="", certificate=b"release", year=2099, autofill=True):
            return {"DeveloperCertificates": [certificate], "ExpirationDate": datetime(year, 1, 1), "Entitlements": {
                PACKAGING.APPLICATION_ID: f"TEAM.app.example{suffix}", PACKAGING.TEAM_ID: "TEAM",
                PACKAGING.AUTOFILL_ENTITLEMENT: autofill}}

        app, suffix = profile(), ".credential-provider"
        with tempfile.TemporaryDirectory() as temporary:
            folder = pathlib.Path(temporary)
            profiles = {folder / f"{name}.provisionprofile": value for name, value in {
                "app": app, "denied": profile(suffix, autofill=False), "development": profile(suffix, b"development"),
                "expired": profile(suffix, year=2020), "other": profile(".other"), "junk": {}}.items()}
            fitting = folder / "provider.provisionprofile"
            for path in (*profiles, fitting):
                path.touch()

            def find(explicit=None):
                return PACKAGING.find_provider_profile(explicit, folder / "app.provisionprofile", app, "app.example")

            with mock.patch.object(PACKAGING, "read_profile", lambda path: profiles.get(path, {})):
                self.assertEqual(find(), (None, None))
                for path in profiles:
                    with self.subTest(profile=path.stem), self.assertRaisesRegex(ValueError, path.stem):
                        find(path)
                profiles[fitting] = profile(suffix)
                self.assertEqual(find(), (fitting, profiles[fitting]))
                self.assertEqual(find(fitting), find())

            # The WebKit export used for packaging can omit AutoFill even when
            # the host profile grants it. The host redeems the import token.
            declared = {"com.apple.security.network.client": True}
            self.assertEqual(PACKAGING.host_entitlements(declared, app, None), declared)
            for denied in (None, profile(autofill=False)):
                with self.subTest(host=denied), self.assertRaisesRegex(ValueError, "autofill-credential-provider"):
                    PACKAGING.host_entitlements(declared, denied, profiles[fitting])
            host = PACKAGING.host_entitlements(declared, app, profiles[fitting])
            self.assertEqual(host, {"com.apple.security.network.client": True, PACKAGING.AUTOFILL_ENTITLEMENT: True})
            with self.assertRaisesRegex(ValueError, "autofill-credential-provider"):
                PACKAGING.host_entitlements(host, None, None)

            (folder / "main.c").write_text("int main(void) { return 0; }\n")
            subprocess.run(["clang", str(folder / "main.c"), "-o", str(folder / "main")], check=True)

            def bundle(name, identifier):
                target = folder / name
                (target / "Contents/MacOS").mkdir(parents=True)
                (target / "Contents/Info.plist").write_bytes(plistlib.dumps(
                    {"CFBundleExecutable": target.stem, "CFBundleIdentifier": identifier}))
                shutil.copy2(folder / "main", target / "Contents/MacOS" / target.stem)
                return target

            extension = bundle("Provider.appex", f"app.example{suffix}")
            sandboxed = PACKAGING.provider_entitlements(REPOSITORY_ROOT, None)
            entitlements = PACKAGING.provider_entitlements(REPOSITORY_ROOT, profiles[fitting])
            self.assertEqual(sandboxed, {"com.apple.security.app-sandbox": True})
            self.assertEqual(entitlements, {
                "com.apple.application-identifier": "TEAM.app.example.credential-provider",
                "com.apple.developer.authentication-services.autofill-credential-provider": True,
                "com.apple.developer.team-identifier": "TEAM", "com.apple.security.app-sandbox": True,
                "keychain-access-groups": ["TEAM.app.ohm.browser"]})

            def sign(target, signed):
                (folder / "signed.plist").write_bytes(plistlib.dumps(signed))
                subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements", str(folder / "signed.plist"),
                                str(target)], check=True, capture_output=True)

            sign(extension, {})
            with self.assertRaisesRegex(SystemExit, "app-sandbox"):
                PACKAGING.require_provider_entitlements(extension, sandboxed)
            (extension / "Contents/embedded.provisionprofile").touch()
            sign(extension, {**entitlements, "keychain-access-groups": ["TEAM.other"]})
            with self.assertRaisesRegex(SystemExit, "keychain-access-groups"):
                PACKAGING.require_provider_entitlements(extension, entitlements)
            sign(extension, entitlements)
            PACKAGING.require_provider_entitlements(extension, entitlements)

            application = bundle("Host.app", "app.example")
            (application / "Contents/embedded.provisionprofile").touch()
            sign(application, declared)
            with self.assertRaisesRegex(SystemExit, "autofill-credential-provider"):
                PACKAGING.require_provider_entitlements(application, host)
            sign(application, host)
            PACKAGING.require_provider_entitlements(application, host)

    def test_the_launcher_loads_the_core_at_launch_where_its_header_has_room(self) -> None:
        core = b"@executable_path/../Frameworks/OhmKernel.Native.dylib"
        with tempfile.TemporaryDirectory() as directory:
            launcher = pathlib.Path(directory) / "launcher"
            source = pathlib.Path(directory) / "launcher.c"
            source.write_text("int main(void) { return 0; }\n")
            subprocess.run(["clang", str(source), "-Wl,-headerpad,0x100", "-o", str(launcher)], check=True)
            built = launcher.read_bytes()
            launcher.write_bytes(PACKAGING.loading_library(built, core))
            self.assertIn(core.decode(), subprocess.check_output(["otool", "-L", str(launcher)], text=True))
            self.assertEqual(PACKAGING.loading_library(built, core * 200), built)

    def test_release_workflow_preserves_production_entitlements(self) -> None:
        workflow = RELEASE_WORKFLOW.read_text()

        for required in (
            "DEVELOPER_ID_PROVISIONING_PROFILE_BASE64",
            'CODE_SIGN_STYLE=Manual',
            'CODE_SIGN_IDENTITY="Developer ID Application"',
            'OHM_PROVISIONING_PROFILE_SPECIFIER="Ohm Developer ID"',
            "com.apple.application-identifier",
            "com.apple.developer.aps-environment",
            "com.apple.developer.icloud-container-identifiers:0",
            "keychain-access-groups:0",
            "diskutil image create from",
            '--volumeName "$volume"',
            "--format ULFO",
        ):
            with self.subTest(required=required):
                self.assertIn(required, workflow)

        archive = workflow.split("xcodebuild archive", 1)[1].split("xcodebuild -exportArchive", 1)[0]
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", archive)
        self.assertIn('--distribution', workflow)
        self.assertIn('codesign --verify --deep --strict --verbose=2 "$chromium_app"', workflow)
        self.assertNotIn("CODE_SIGN_STYLE=Automatic", workflow)
        self.assertNotIn("hdiutil create", workflow)

if __name__ == "__main__":
    unittest.main()
