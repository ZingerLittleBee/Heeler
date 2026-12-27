#!/usr/bin/env python3
"""Check that release signing reads the team and bundle IDs from Signing.xcconfig."""

from __future__ import annotations

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("release_signing", ROOT / "scripts/release-signing.py")
signing = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = signing
spec.loader.exec_module(signing)


class CheckProjectTests(unittest.TestCase):
    def use_fixture(self, xcconfig: str, pbxproj: str, local: bool = False) -> None:
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        (directory / "Signing.xcconfig").write_text(xcconfig)
        (directory / "project.pbxproj").write_text(pbxproj)
        if local:
            (directory / "Local.xcconfig").write_text("DEVELOPMENT_TEAM = ABCDE12345\n")
        for name, file in [
            ("SIGNING_XCCONFIG", "Signing.xcconfig"),
            ("LOCAL_XCCONFIG", "Local.xcconfig"),
            ("PBXPROJ", "project.pbxproj"),
        ]:
            self.enterContext(mock.patch.object(signing, name, directory / file))

    def pbxproj(self) -> str:
        suffixes = {"Heeler": "", "HeelerNotificationService": ".NotificationService", "HeelerWidgets": ".Widgets"}
        return "".join(
            f'PRODUCT_BUNDLE_IDENTIFIER = "$(HEELER_BUNDLE_ID){suffixes[t.name]}";\n' for t in signing.TARGETS
        )

    def xcconfig(self, team: str = signing.TEAM_ID, prefix: str = "dev.bybee.heeler") -> str:
        return f"DEVELOPMENT_TEAM = {team}\nHEELER_BUNDLE_ID = {prefix}\n"

    def test_accepts_release_values(self):
        self.use_fixture(self.xcconfig(), self.pbxproj())
        signing.check_project()

    def test_rejects_local_override(self):
        self.use_fixture(self.xcconfig(), self.pbxproj(), local=True)
        with self.assertRaisesRegex(signing.SigningError, "Local.xcconfig"):
            signing.check_project()

    def test_rejects_other_team(self):
        self.use_fixture(self.xcconfig(team="ABCDE12345"), self.pbxproj())
        with self.assertRaisesRegex(signing.SigningError, "DEVELOPMENT_TEAM"):
            signing.check_project()

    def test_rejects_team_in_project(self):
        self.use_fixture(self.xcconfig(), self.pbxproj() + "DEVELOPMENT_TEAM = ABCDE12345;\n")
        with self.assertRaisesRegex(signing.SigningError, "sets DEVELOPMENT_TEAM"):
            signing.check_project()

    def test_rejects_other_bundle_id(self):
        self.use_fixture(self.xcconfig(prefix="dev.example.heeler"), self.pbxproj())
        with self.assertRaisesRegex(signing.SigningError, "bundle ID"):
            signing.check_project()


if __name__ == "__main__":
    unittest.main()
