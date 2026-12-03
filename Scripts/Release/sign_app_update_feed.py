#!/usr/bin/env python3
"""Create or sign a Kernfield app-update feed (Ed25519).

The feed is separate from .kfmod gallery indexes. Private keys stay outside the
app bundle; only the matching public key is embedded in AppUpdateTrust.
"""

from __future__ import annotations

import argparse
import base64
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path


BUNDLE_ID = "H-Engineering.Kernfield---Open-Engineering-Workbench"
VERSION_PATTERN = re.compile(r"[0-9]+(?:\.[0-9]+)*\Z")
TEAM_PATTERN = re.compile(r"[A-Z0-9]{10}\Z")
SHA_PATTERN = re.compile(r"[0-9a-fA-F]{64}\Z")


def canonical_json(obj: dict) -> bytes:
    # Foundation JSONSerialization writes non-ASCII (ä, →, …) as raw UTF-8, not
    # \uXXXX escapes, so ensure_ascii must be False or the app rejects the feed.
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def validate_release(item: dict) -> None:
    for key in ("version", "build", "url", "sha256", "teamID"):
        if key not in item:
            raise ValueError(f"Release fehlt Feld: {key}")
    if not VERSION_PATTERN.fullmatch(str(item["version"])):
        raise ValueError(f"Ungültige Version: {item['version']}")
    if not VERSION_PATTERN.fullmatch(str(item["build"])):
        raise ValueError(f"Ungültige Buildnummer: {item['build']}")
    if not str(item["url"]).startswith("https://"):
        raise ValueError("Release-URL muss HTTPS sein")
    if not SHA_PATTERN.fullmatch(str(item["sha256"])):
        raise ValueError("sha256 muss 64 Hex-Zeichen sein")
    if not TEAM_PATTERN.fullmatch(str(item["teamID"])):
        raise ValueError("teamID muss zehn Großbuchstaben/Ziffern sein")


def sign_bytes(message: bytes, private_key_pem: Path) -> bytes:
    with tempfile.TemporaryDirectory() as scratch:
        msg = Path(scratch) / "msg"
        sig = Path(scratch) / "sig"
        msg.write_bytes(message)
        result = subprocess.run(
            [
                "openssl",
                "pkeyutl",
                "-sign",
                "-inkey",
                str(private_key_pem),
                "-rawin",
                "-in",
                str(msg),
                "-out",
                str(sig),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode:
            detail = (result.stderr or result.stdout).strip()
            raise ValueError(f"Ed25519-Signatur fehlgeschlagen: {detail}")
        return sig.read_bytes()


def build_feed(releases: list[dict], channel: str = "release") -> dict:
    for item in releases:
        validate_release(item)
        item["sha256"] = str(item["sha256"]).lower()
    return {
        "schemaVersion": 1,
        "bundleID": BUNDLE_ID,
        "channel": channel,
        "releases": releases,
    }


def sign_feed(feed: dict, private_key_pem: Path) -> dict:
    unsigned = {key: value for key, value in feed.items() if key != "signature"}
    signature = sign_bytes(canonical_json(unsigned), private_key_pem)
    signed = dict(unsigned)
    signed["signature"] = base64.b64encode(signature).decode("ascii")
    return signed


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--private-key",
        type=Path,
        required=True,
        help="Ed25519 private key PEM (never commit or ship)",
    )
    parser.add_argument(
        "--release",
        action="append",
        default=[],
        metavar="JSON",
        help='Release-Objekt als JSON, z. B. \'{"version":"1.9","build":"2",...}\'',
    )
    parser.add_argument("--input", type=Path, help="Vorhandener unsigned/signed Feed zum Neu-Signieren")
    parser.add_argument("--channel", default="release")
    parser.add_argument("--output", type=Path, required=True, help="Ausgabe-Pfad für app-update.json")
    args = parser.parse_args(argv)

    if not args.private_key.is_file():
        print(f"FEHLER: Private Key fehlt: {args.private_key}", file=sys.stderr)
        return 1

    if args.input:
        feed = json.loads(args.input.read_text(encoding="utf-8"))
        feed.pop("signature", None)
        if "releases" not in feed:
            print("FEHLER: input ohne releases", file=sys.stderr)
            return 1
        for item in feed["releases"]:
            validate_release(item)
        feed["schemaVersion"] = int(feed.get("schemaVersion", 1))
        feed["bundleID"] = feed.get("bundleID", BUNDLE_ID)
        feed["channel"] = feed.get("channel", args.channel)
    else:
        if not args.release:
            print("FEHLER: --release oder --input erforderlich", file=sys.stderr)
            return 1
        releases = [json.loads(raw) for raw in args.release]
        feed = build_feed(releases, channel=args.channel)

    signed = sign_feed(feed, args.private_key)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    # Pretty file for humans; signature covers compact sorted canonical form.
    args.output.write_text(json.dumps(signed, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"OK: {args.output} — {len(signed['releases'])} Release(s) signiert")
    return 0


if __name__ == "__main__":
    sys.exit(main())
