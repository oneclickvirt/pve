#!/usr/bin/env python3
"""Verify the disposable PVE install smoke-test release matrix."""

import importlib.util
from pathlib import Path
import unittest


SCRIPT = Path(__file__).with_name("debian_pve_install_smoke.py")
SPEC = importlib.util.spec_from_file_location("debian_pve_install_smoke", SCRIPT)
SMOKE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SMOKE)


class ReleasePairTests(unittest.TestCase):
    def test_supported_debian_and_pve_pairs(self):
        expected = {
            "10": ("buster", "6"),
            "11": ("bullseye", "7"),
            "12": ("bookworm", "8"),
            "13": ("trixie", "9"),
        }
        self.assertEqual(SMOKE.RELEASES, expected)
        for debian, (suite, major) in expected.items():
            with self.subTest(debian=debian, pve=major):
                self.assertEqual(SMOKE.validate_release_pair(debian, major), suite)

    def test_rejects_mismatched_pair(self):
        with self.assertRaisesRegex(ValueError, "Debian 10 .* PVE 6, not PVE 7"):
            SMOKE.validate_release_pair("10", "7")


if __name__ == "__main__":
    unittest.main()
