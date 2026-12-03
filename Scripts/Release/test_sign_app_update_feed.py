#!/usr/bin/env python3
"""Unit tests for app-update feed signing."""

from __future__ import annotations

import base64
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import sign_app_update_feed as feed


class SignAppUpdateFeedTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.private = self.root / "private.pem"
        self.public = self.root / "public.pem"
        subprocess.check_call(["openssl", "genpkey", "-algorithm", "Ed25519", "-out", str(self.private)])
        subprocess.check_call(["openssl", "pkey", "-in", str(self.private), "-pubout", "-out", str(self.public)])

    def test_sign_and_openssl_verify(self):
        release = {
            "version": "1.9",
            "build": "2",
            "url": "https://example.com/Kernfield-1.9.dmg",
            "sha256": "a" * 64,
            "teamID": "ABCDE12345",
            "notes": "Test",
        }
        unsigned = feed.build_feed([release])
        signed = feed.sign_feed(unsigned, self.private)
        self.assertIn("signature", signed)
        canonical = feed.canonical_json({k: v for k, v in signed.items() if k != "signature"})
        sig = base64.b64decode(signed["signature"])
        msg = self.root / "msg"
        sig_path = self.root / "sig"
        msg.write_bytes(canonical)
        sig_path.write_bytes(sig)
        subprocess.check_call(
            [
                "openssl",
                "pkeyutl",
                "-verify",
                "-pubin",
                "-inkey",
                str(self.public),
                "-rawin",
                "-in",
                str(msg),
                "-sigfile",
                str(sig_path),
            ]
        )

    def test_rejects_http_url(self):
        with self.assertRaisesRegex(ValueError, "HTTPS"):
            feed.validate_release(
                {
                    "version": "1.0",
                    "build": "1",
                    "url": "http://example.com/x.dmg",
                    "sha256": "b" * 64,
                    "teamID": "ABCDE12345",
                }
            )

    def test_cli_writes_feed(self):
        out = self.root / "app-update.json"
        release = json.dumps(
            {
                "version": "1.8",
                "build": "3",
                "url": "https://example.com/Kernfield-1.8.zip",
                "sha256": "c" * 64,
                "teamID": "ABCDE12345",
            }
        )
        self.assertEqual(
            feed.main(["--private-key", str(self.private), "--release", release, "--output", str(out)]),
            0,
        )
        data = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual(data["bundleID"], feed.BUNDLE_ID)
        self.assertEqual(data["releases"][0]["build"], "3")
        self.assertTrue(data["signature"])

    def test_canonical_json_keeps_non_ascii_like_foundation(self):
        # The app re-serializes with JSONSerialization, which emits raw UTF-8
        # and "/" unescaped (after normalization). Escaping "ö" as ö broke
        # the v1.9-1 feed signature for notes with umlauts.
        self.assertEqual(
            feed.canonical_json({"notes": "Größe → …", "url": "https://a/b"}),
            '{"notes":"Größe → …","url":"https://a/b"}'.encode("utf-8"),
        )


if __name__ == "__main__":
    unittest.main()
