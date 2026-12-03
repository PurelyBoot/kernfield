import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import verify_app


class VerifyAppTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)

    def app(self, name, version="1.6", build="2", bundle_id=verify_app.BUNDLE_ID):
        app = self.root / f"{name}.app"
        info = app / "Contents" / "Info.plist"
        info.parent.mkdir(parents=True, exist_ok=True)
        with info.open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": bundle_id,
                           "CFBundleShortVersionString": version,
                           "CFBundleVersion": build}, stream)
        return app

    @patch("verify_app.run_checked")
    def test_newer_candidate_checks_signature_and_gatekeeper(self, command):
        command.side_effect = ["", "TeamIdentifier=ABCDE12345\nAuthority=Developer ID Application: Example\n", "", ""]
        candidate = self.app("candidate")
        installed = self.app("installed", build="1")
        self.assertEqual(verify_app.verify(candidate, "ABCDE12345", installed), ("1.6", "2"))
        self.assertEqual([call.args[0][0] for call in command.call_args_list],
                         ["codesign", "codesign", "spctl", "xcrun"])

    @patch("verify_app.run_checked")
    def test_equal_or_older_build_rejected_before_signature_check(self, command):
        with self.assertRaisesRegex(ValueError, "Kein neuerer Stand"):
            verify_app.verify(self.app("candidate"), "ABCDE12345", self.app("installed"))
        command.assert_not_called()

    @patch("verify_app.run_checked")
    def test_older_visible_version_rejected_despite_new_build(self, command):
        with self.assertRaisesRegex(ValueError, "Kein neuerer Stand"):
            verify_app.verify(self.app("candidate", version="1.5", build="3"),
                              "ABCDE12345", self.app("installed", version="1.6", build="2"))
        command.assert_not_called()

    @patch("verify_app.run_checked")
    def test_newer_marketing_version_accepted_with_lower_build(self, command):
        command.side_effect = [
            "",
            "TeamIdentifier=ABCDE12345\nAuthority=Developer ID Application: Example\n",
            "",
            "",
        ]
        candidate = self.app("candidate", version="1.7", build="1")
        installed = self.app("installed", version="1.6", build="9")
        self.assertEqual(verify_app.verify(candidate, "ABCDE12345", installed), ("1.7", "1"))

    @patch("verify_app.run_checked")
    def test_wrong_team_rejected(self, command):
        command.side_effect = ["", "TeamIdentifier=OTHER12345\nAuthority=Developer ID Application: Example\n"]
        with self.assertRaisesRegex(ValueError, "Team-ID"):
            verify_app.verify(self.app("candidate"), "ABCDE12345")

    @patch("verify_app.run_checked")
    def test_wrong_bundle_id_rejected(self, command):
        with self.assertRaisesRegex(ValueError, "Bundle-ID"):
            verify_app.verify(self.app("candidate", bundle_id="other.app"), "ABCDE12345")
        command.assert_not_called()

    @patch("verify_app.run_checked")
    def test_expected_version_and_build_are_checked(self, command):
        with self.assertRaisesRegex(ValueError, "App-Version"):
            verify_app.verify(self.app("candidate"), "ABCDE12345", expected_version="1.7")
        with self.assertRaisesRegex(ValueError, "Buildnummer"):
            verify_app.verify(self.app("candidate"), "ABCDE12345", expected_build="3")
        command.assert_not_called()

    @patch("verify_app.run_checked")
    def test_notarization_failure_rejected(self, command):
        command.side_effect = ["", "TeamIdentifier=ABCDE12345\nAuthority=Developer ID Application: Example\n",
                               "", ValueError("stapler fehlgeschlagen")]
        with self.assertRaisesRegex(ValueError, "stapler"):
            verify_app.verify(self.app("candidate"), "ABCDE12345")


if __name__ == "__main__":
    unittest.main()
