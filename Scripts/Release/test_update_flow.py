#!/usr/bin/env python3
"""Local two-version update flow without publishing.

Covers: key generation outside repo paths, feed signing, SHA-256 of packages,
version selection (1.8/1 → 1.9/2), and rejection of a tampered package digest.
Developer-ID / notarization are intentionally out of scope here.
"""

from __future__ import annotations

import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import prepare_github_app_update as prepare
import sign_app_update_feed as feed


def is_newer(candidate_version: str, candidate_build: str,
             installed_version: str, installed_build: str) -> bool:
    """Mirrors AppUpdateFeedCodec.isNewer / verify_app after the fix."""
    cv = feed.VERSION_PATTERN.fullmatch(candidate_version)
    iv = feed.VERSION_PATTERN.fullmatch(installed_version)
    assert cv and iv
    c_parts = [int(p) for p in candidate_version.split(".")]
    i_parts = [int(p) for p in installed_version.split(".")]
    if c_parts > i_parts:
        return True
    if c_parts < i_parts:
        return False
    return [int(p) for p in candidate_build.split(".")] > [int(p) for p in installed_build.split(".")]


class TwoVersionUpdateFlowTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.keys = self.root / "secrets"
        self.keys.mkdir()
        self.private = self.keys / "app_update_ed25519_private.pem"
        self.public = self.keys / "app_update_ed25519_public.pem"
        subprocess.check_call(["openssl", "genpkey", "-algorithm", "Ed25519", "-out", str(self.private)])
        subprocess.check_call(["openssl", "pkey", "-in", str(self.private), "-pubout", "-out", str(self.public)])

        self.pkg_v1 = self.root / "Kernfield-1.8-1.dmg"
        self.pkg_v2 = self.root / "Kernfield-1.9-2.dmg"
        self.pkg_v1.write_bytes(b"fake-dmg-v1-contents")
        self.pkg_v2.write_bytes(b"fake-dmg-v2-contents-newer")

    def test_prepare_signs_feed_and_selects_newer(self):
        out_v1 = self.root / "feed-v1.json"
        out_v2 = self.root / "feed-v2.json"
        self.assertEqual(
            prepare.main([
                "--private-key", str(self.private),
                "--package", str(self.pkg_v1),
                "--package-url", "https://example.com/releases/download/v1.8/Kernfield-1.8-1.dmg",
                "--version", "1.8", "--build", "1", "--team-id", "ABCDE12345",
                "--notes", "Initial",
                "--output", str(out_v1),
            ]),
            0,
        )
        self.assertEqual(
            prepare.main([
                "--private-key", str(self.private),
                "--package", str(self.pkg_v2),
                "--package-url", "https://example.com/releases/download/v1.9/Kernfield-1.9-2.dmg",
                "--version", "1.9", "--build", "2", "--team-id", "ABCDE12345",
                "--notes", "Update",
                "--previous-feed", str(out_v1),
                "--output", str(out_v2),
            ]),
            0,
        )

        signed = json.loads(out_v2.read_text(encoding="utf-8"))
        self.assertIn("signature", signed)
        self.assertEqual(len(signed["releases"]), 2)

        # Signature covers canonical JSON without the signature field.
        unsigned = {k: v for k, v in signed.items() if k != "signature"}
        message = feed.canonical_json(unsigned)
        msg_path = self.root / "msg"
        sig_path = self.root / "sig"
        msg_path.write_bytes(message)
        sig_path.write_bytes(__import__("base64").b64decode(signed["signature"]))
        subprocess.check_call([
            "openssl", "pkeyutl", "-verify", "-pubin", "-inkey", str(self.public),
            "-rawin", "-in", str(msg_path), "-sigfile", str(sig_path),
        ])

        eligible = [
            r for r in signed["releases"]
            if is_newer(r["version"], r["build"], "1.8", "1")
        ]
        eligible.sort(
            key=lambda r: ([int(p) for p in r["version"].split(".")],
                           [int(p) for p in r["build"].split(".")]),
            reverse=True,
        )
        self.assertEqual(eligible[0]["version"], "1.9")
        self.assertEqual(eligible[0]["build"], "2")
        self.assertEqual(eligible[0]["sha256"], prepare.sha256_file(self.pkg_v2))

        # SHA-256 of the real package matches; a tampered blob does not.
        good = self.pkg_v2.read_bytes()
        self.assertEqual(hashlib.sha256(good).hexdigest(), eligible[0]["sha256"])
        self.assertNotEqual(hashlib.sha256(good + b"x").hexdigest(), eligible[0]["sha256"])

        # Same version / build is not an update.
        self.assertFalse(is_newer("1.9", "2", "1.9", "2"))
        self.assertTrue(is_newer("1.9", "2", "1.8", "9"))

    def test_rejects_http_package_url(self):
        out = self.root / "bad.json"
        self.assertEqual(
            prepare.main([
                "--private-key", str(self.private),
                "--package", str(self.pkg_v2),
                "--package-url", "http://example.com/x.dmg",
                "--version", "1.9", "--build", "2", "--team-id", "ABCDE12345",
                "--output", str(out),
            ]),
            1,
        )
        self.assertFalse(out.exists())


if __name__ == "__main__":
    unittest.main()
