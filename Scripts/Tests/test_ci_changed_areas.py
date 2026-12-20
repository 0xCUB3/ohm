"""Protect which app builds a change runs, so a change never skips the build it can break."""
import contextlib
import importlib.util
import io
from pathlib import Path
import sys
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "ci-changed-areas.py"
spec = importlib.util.spec_from_file_location("ci_changed_areas", SCRIPT)
areas = importlib.util.module_from_spec(spec)
sys.modules["ci_changed_areas"] = areas
spec.loader.exec_module(areas)


def builds(*paths: str) -> dict[str, bool]:
    """The builds the change of `paths` runs, as the script prints them."""
    output = io.StringIO()
    with mock.patch.object(areas, "changed_paths", return_value=list(paths)), \
            contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
        areas.main()
    return {key: value == "true" for key, value in (line.split("=") for line in output.getvalue().split())}


class ChangedAreasTests(unittest.TestCase):
    def test_desktop_shell_change_builds_only_the_desktop(self):
        self.assertEqual(
            builds("OhmDesktop/ui/app/src/menus.ts", "Scripts/package-windows.py"),
            {"mac": False, "ios": False, "desktop": True, "core_changed": False, "help_center_changed": False},
        )

    def test_apple_change_skips_the_desktop(self):
        self.assertEqual(
            builds("OhmMac/App/BrowserMacApplication.swift"),
            {"mac": True, "ios": False, "desktop": False, "core_changed": False, "help_center_changed": False},
        )
        self.assertEqual(
            builds("OhmShared/Infrastructure/Core/OhmKernel.swift"),
            {"mac": True, "ios": True, "desktop": False, "core_changed": False, "help_center_changed": False},
        )

    def test_local_swift_packages_and_credential_provider_skip_the_desktop(self):
        for path in (
            "Packages/OhmCore/Sources/OhmCore/Client.swift",
            "Packages/OhmPageProbe/Sources/OhmPageProbe/Probe.swift",
            "Packages/OhmMemory/Sources/OhmMemory/Store.swift",
            "Packages/OhmDeviceLink/Sources/OhmDeviceLink/Link.swift",
            "Packages/OhmAgentRuntime/Sources/OhmAgentRuntime/Runtime.swift",
            "OhmCredentialProviderExtension/OhmCredentialProviderViewController.swift",
        ):
            self.assertEqual(
                builds(path),
                {"mac": True, "ios": True, "desktop": False, "core_changed": False, "help_center_changed": False},
                path,
            )

    def test_shared_assets_consumed_by_vite_build_the_desktop(self):
        for path, ios in (
            ("OhmMac/Features/TransientBrowsing/Models/PeekSample.html", False),
            ("OhmShared/Resources/Fonts/AlloVariable.ttf", True),
            ("OhmShared/Resources/AppIconPreviews.xcassets/OhmDockDark.imageset/icon.png", True),
            ("OhmShared/Resources/OhmHeraldry.xcassets/star/charge.svg", True),
            ("OhmShared/Resources/SearchProviderLogos.xcassets/google/logo@2x.png", True),
            ("OhmShared/Resources/GettingStartedLogos.xcassets/step/mark.svg", True),
            ("OhmShared/Resources/HeraldicArtworkCredits.txt", True),
        ):
            self.assertEqual(
                builds(path),
                {"mac": True, "ios": ios, "desktop": True, "core_changed": False, "help_center_changed": False},
                path,
            )

    def test_unknown_directory_stays_conservative_and_builds_every_app(self):
        self.assertEqual(
            builds("UnlistedDirectory/file.txt"),
            {"mac": True, "ios": True, "desktop": True, "core_changed": False, "help_center_changed": False},
        )

    def test_core_change_builds_every_app_and_flags_core(self):
        self.assertEqual(
            builds("OhmKernel/src/OhmKernel/Application/App/OhmApp.cs"),
            {"mac": True, "ios": True, "desktop": True, "core_changed": True, "help_center_changed": False},
        )

    def test_documentation_builds_nothing(self):
        self.assertEqual(
            builds("README.md", "Documentation/ARCHITECTURE.md"),
            {"mac": False, "ios": False, "desktop": False, "core_changed": False, "help_center_changed": False},
        )

    def test_help_center_flags_only_help_center(self):
        self.assertEqual(
            builds("HelpCenter/docs/intro.md"),
            {"mac": False, "ios": False, "desktop": False, "core_changed": False, "help_center_changed": True},
        )

    def test_release_notes_alone_build_every_app(self):
        self.assertEqual(
            builds("Documentation/ReleaseNotes/changes/example.json"),
            {"mac": True, "ios": True, "desktop": True, "core_changed": False, "help_center_changed": False},
        )

    def test_unknown_change_builds_every_app(self):
        output = io.StringIO()
        with mock.patch.object(areas, "changed_paths", return_value=None), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
            areas.main()
        self.assertEqual(
            output.getvalue().split(),
            ["mac=true", "ios=true", "desktop=true", "core_changed=true", "help_center_changed=true"],
        )


def feed(*items: tuple[int, str]) -> str:
    """A Windows feed offering each (build, installer name) item."""
    entries = "".join(
        f"<item><sparkle:version>{build}</sparkle:version>"
        f"<enclosure url='https://github.com/0xCUB3/ohm/releases/download/t/{name}' /></item>"
        for build, name in items)
    return ("<rss xmlns:sparkle='http://www.andymatuschak.org/xml-namespaces/sparkle' version='2.0'>"
            f"<channel>{entries}</channel></rss>")


class WindowsReleaseTests(unittest.TestCase):
    """A Windows release publishes only when what Windows ships changed."""

    def test_windows_code_reaches_windows(self):
        for path in ("OhmDesktop/ui/app/src/menus.ts", "OhmKernel/src/OhmKernel/Application/App/OhmApp.cs",
                     "OhmEngines/Chromium/Layers/Windows/Overlay/chrome/app/theme/ohm/BRANDING",
                     "OhmEngines/Chromium/Overlay/chrome/browser/ui/ohm/ohm_engine_page.cc",
                     "OhmMac/Features/TransientBrowsing/Models/PeekSample.html",
                     "OhmShared/Resources/Fonts/AlloVariable.ttf",
                     "OhmShared/Resources/AppIconPreviews.xcassets/OhmDockDark.imageset/icon.png",
                     "OhmShared/Resources/OhmHeraldry.xcassets/star/charge.svg",
                     "OhmShared/Resources/SearchProviderLogos.xcassets/google/logo@2x.png",
                     "OhmShared/Resources/GettingStartedLogos.xcassets/step/mark.svg",
                     "OhmShared/Resources/HeraldicArtworkCredits.txt",
                     ".github/workflows/windows-release.yml", "Scripts/package-windows.py"):
            self.assertTrue(areas.reaches_windows([path]), path)

    def test_apple_documentation_and_version_changes_skip_windows(self):
        self.assertFalse(areas.reaches_windows([
            "OhmMac/App/BrowserMacApplication.swift", "OhmShared/Infrastructure/Core/OhmKernel.swift",
            "Packages/OhmCore/Sources/OhmCore/Client.swift",
            "Packages/OhmPageProbe/Sources/OhmPageProbe/Probe.swift",
            "Packages/OhmMemory/Sources/OhmMemory/Store.swift",
            "Packages/OhmDeviceLink/Sources/OhmDeviceLink/Link.swift",
            "Packages/OhmAgentRuntime/Sources/OhmAgentRuntime/Runtime.swift",
            "OhmCredentialProviderExtension/OhmCredentialProviderViewController.swift",
            "OhmEngines/Chromium/Apple/OhmChromiumHost.h", "Ohm.xcodeproj/project.pbxproj",
            ".github/workflows/release-publish.yml", "Documentation/ARCHITECTURE.md",
            "Documentation/ReleaseNotes/changes/example.json", "Config/Version.xcconfig", "README.md",
        ]))

    def test_the_feed_names_its_newest_builds_commit(self):
        self.assertEqual(areas.published_windows_commit(feed(
            (1778, "Installer-Ohm-0.11.92-development-2026-11-27-1a2b3c4-windows-x64.exe"),
            (1781, "Installer-Ohm-0.11.93-development-2026-11-28-5d6e7f8-windows-x64.exe"),
        )), "5d6e7f8")
        self.assertIsNone(areas.published_windows_commit(feed()))
        self.assertIsNone(areas.published_windows_commit("not a feed"))

    def test_a_missing_or_unreadable_feed_publishes(self):
        self.assertTrue(areas.windows_release("does-not-exist.xml"))
        with mock.patch("builtins.open", mock.mock_open(read_data=feed((1781, "Ohm-Setup.exe")))):
            self.assertTrue(areas.windows_release("feed.xml"))

    def test_publishes_only_when_windows_code_changed_since_the_published_build(self):
        published = feed((1781, "Installer-Ohm-0.11.93-development-2026-11-28-5d6e7f8-windows-x64.exe"))
        for changed, publishes in ((["OhmMac/App/BrowserMacApplication.swift"], False),
                                   (["OhmDesktop/ui/app/src/menus.ts"], True), (None, True)):
            with mock.patch("builtins.open", mock.mock_open(read_data=published)), \
                    mock.patch.object(areas, "git", return_value=changed) as git:
                self.assertEqual(areas.windows_release("feed.xml"), publishes)
                git.assert_called_once_with("diff", "--name-only", "5d6e7f8", "HEAD")


if __name__ == "__main__":
    unittest.main()
