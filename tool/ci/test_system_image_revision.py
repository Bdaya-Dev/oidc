"""Tests for system_image_revision.py."""

import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import system_image_revision as subject

IMAGE = "system-images;android-33;google_apis;x86_64"
LISTING = f"""\
Installed packages:
  Path             | Version | Description | Location
  -------          | ------- | -------     | -------
  emulator         | 37.3.10 | Android Emulator | emulator

Available Packages:
  Path                                        | Version | Description
  -------                                     | ------- | -------
  system-images;android-33;google_apis;x86    | 30      | x86 image
  {IMAGE} | 17      | Google APIs Intel x86_64 Atom System Image
"""


class Revision(unittest.TestCase):
    def test_reads_the_exact_package(self):
        self.assertEqual(subject.revision(LISTING, IMAGE), "17")

    def test_the_newest_of_installed_and_available_wins(self):
        listing = f"  {IMAGE} | 9 | old | dir\n  {IMAGE} | 17 | new\n"
        self.assertEqual(subject.revision(listing, IMAGE), "17")

    def test_a_missing_package_is_an_error(self):
        with self.assertRaises(ValueError):
            subject.revision(LISTING, "system-images;android-35;google_apis;x86_64")
        self.assertEqual(subject.main([IMAGE], ""), 1)


if __name__ == "__main__":
    unittest.main()
