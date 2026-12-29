"""Profile migration preserves data and resumes after an interrupted launch."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ProfileAdoptionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory(prefix="ohm-adoption-tests-")
        cls.addClassCleanup(cls.build.cleanup)
        source = Path(cls.build.name) / "adopt.cc"
        source.write_text('''#include <iostream>
#include "OhmEngines/Chromium/Overlay/chrome/app/ohm_user_data_dir.h"
int main(int argc, char** argv) {
  if (argc != 2) return 64;
  std::cout << ohm::AdoptProductUserDataDirectory(argv[1]);
}
''')
        cls.executable = Path(cls.build.name) / "adopt"
        subprocess.run([shutil.which("clang++") or "c++", "-std=c++20", "-I", str(ROOT),
                        str(source), "-o", str(cls.executable)], check=True, capture_output=True)

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="ohm-adoption-home-")
        self.addCleanup(self.directory.cleanup)
        self.home = Path(self.directory.name)
        self.previous = self.home / "Library/Application Support/Chromium"
        self.preferred = self.home / "Library/Application Support/Ohm/Chromium"
        self.previous.mkdir(parents=True)
        self.preferred.mkdir(parents=True)

    def profile(self, root, name, contents="saved cookies"):
        profile = root / name
        profile.mkdir()
        (profile / "Cookies").write_text(contents)
        return profile

    def adopt(self, succeeds=True):
        result = subprocess.run([str(self.executable), str(self.home)], capture_output=True, text=True)
        if succeeds:
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, str(self.preferred))
        else:
            self.assertNotEqual(result.returncode, 0)
        return result

    def test_empty_destination_from_interrupted_launch_does_not_hide_existing_profiles(self):
        self.profile(self.previous, "Ohm-AAA")
        self.profile(self.previous, "Ohm-BBB")
        self.profile(self.previous, "Default", "other browser")
        self.adopt()
        record = (self.preferred / "Ohm Adoption").read_text()
        self.assertEqual(record.splitlines(), [str(self.previous), "Ohm-AAA", "Ohm-BBB"])
        self.assertEqual((self.preferred / "Ohm-AAA/Cookies").read_text(), "saved cookies")
        self.assertEqual((self.preferred / "Ohm-BBB/Cookies").read_text(), "saved cookies")
        self.assertEqual((self.previous / "Default/Cookies").read_text(), "other browser")
        self.adopt()
        self.assertEqual((self.preferred / "Ohm Adoption").read_text(), record)

    def test_partial_move_resumes_from_the_durable_record(self):
        self.profile(self.preferred, "Ohm-AAA", "already moved")
        self.profile(self.previous, "Ohm-BBB", "waiting")
        (self.preferred / "Ohm Adoption").write_text(f"{self.previous}\nOhm-AAA\nOhm-BBB\n")
        self.adopt()
        self.assertEqual((self.preferred / "Ohm-AAA/Cookies").read_text(), "already moved")
        self.assertEqual((self.preferred / "Ohm-BBB/Cookies").read_text(), "waiting")

    def test_profile_in_ohms_folder_is_kept_and_its_namesake_left_in_place(self):
        self.profile(self.previous, "Ohm-AAA", "old")
        self.profile(self.preferred, "Ohm-AAA", "new")
        result = self.adopt()
        self.assertIn("kept engine profile Ohm-AAA", result.stderr)
        self.assertEqual((self.previous / "Ohm-AAA/Cookies").read_text(), "old")
        self.assertEqual((self.preferred / "Ohm-AAA/Cookies").read_text(), "new")
        self.assertTrue((self.preferred / "Ohm Adoption").exists())

    def test_profiles_made_in_the_default_folder_after_adoption_are_never_adopted(self):
        # An adoption the browser never finished, then a build that opened
        # Chromium's default folder and made profiles there with the same names.
        self.profile(self.preferred, "Ohm-AAA", "moved")
        (self.preferred / "Ohm Adoption").write_text(f"{self.previous}\nOhm-AAA\n")
        self.profile(self.previous, "Ohm-AAA", "stray")
        self.adopt()
        (self.preferred / "Ohm Adoption").rename(self.preferred / "Ohm Adoption Complete")
        self.profile(self.previous, "Ohm-CCC", "stray only")
        self.adopt()
        self.assertEqual((self.preferred / "Ohm-AAA/Cookies").read_text(), "moved")
        self.assertEqual((self.previous / "Ohm-AAA/Cookies").read_text(), "stray")
        self.assertEqual((self.previous / "Ohm-CCC/Cookies").read_text(), "stray only")
        self.assertFalse((self.preferred / "Ohm-CCC").exists())

if __name__ == "__main__":
    unittest.main()
