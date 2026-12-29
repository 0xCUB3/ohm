import plistlib
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[2]


class CloudKitEnvironmentConfigurationTests(unittest.TestCase):
    def test_build_configurations_select_matching_cloudkit_environments(self) -> None:
        project = (REPOSITORY_ROOT / "project.yml").read_text()

        self.assertIn("ICLOUD_CONTAINER_ENVIRONMENT: Development", project)
        self.assertIn("ICLOUD_CONTAINER_ENVIRONMENT: Production", project)

        # OhmMac/Configuration/Ohm.entitlements intentionally omits CloudKit so
        # unsigned local builds stay valid (CloudSyncConfiguration+Bundle checks
        # SecTaskCopyValueForEntitlement on macOS, and direct distribution copies
        # CloudKit entitlements from the provisioning profile).
        with (REPOSITORY_ROOT / "OhmMobile/Configuration/OhmMobile.entitlements").open(
            "rb"
        ) as entitlements_file:
            entitlements = plistlib.load(entitlements_file)
        self.assertEqual(
            entitlements["com.apple.developer.icloud-container-environment"],
            "$(ICLOUD_CONTAINER_ENVIRONMENT)",
        )

    def test_mobile_production_scheme_runs_the_release_configuration(self) -> None:
        scheme_path = (
            REPOSITORY_ROOT
            / "Ohm.xcodeproj/xcshareddata/xcschemes/OhmMobile Production.xcscheme"
        )
        scheme = ET.parse(scheme_path).getroot()

        launch_action = scheme.find("LaunchAction")
        self.assertIsNotNone(launch_action)
        self.assertEqual(launch_action.attrib["buildConfiguration"], "Release")

        archive_action = scheme.find("ArchiveAction")
        self.assertIsNotNone(archive_action)
        self.assertEqual(archive_action.attrib["buildConfiguration"], "Release")


if __name__ == "__main__":
    unittest.main()
