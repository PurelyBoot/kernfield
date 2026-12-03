#!/usr/bin/env python3
"""Build a signed app-update.json for GitHub Releases (or any HTTPS host).

Computes SHA-256 of the release package, assembles the feed, and signs it with
an Ed25519 private key stored outside the repository. Does not upload or
publish anything.

Typical layout after you create a public release repo (example):
  assets: Kernfield-1.9-2.dmg, app-update.json
  feed URL: …/releases/latest/download/app-update.json
  package URL: …/releases/download/v1.9/Kernfield-1.9-2.dmg
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

import sign_app_update_feed as feed


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--private-key", type=Path, required=True,
                        help="Ed25519 PEM outside the repo (never commit)")
    parser.add_argument("--package", type=Path, required=True,
                        help="DMG or ZIP that users will download")
    parser.add_argument("--package-url", required=True,
                        help="HTTPS URL where the package will be hosted")
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString")
    parser.add_argument("--build", required=True, help="CFBundleVersion (must increase)")
    parser.add_argument("--team-id", required=True, help="10-char Developer Team ID")
    parser.add_argument("--notes", default="", help="Optional release notes")
    parser.add_argument("--minimum-os", default=None)
    parser.add_argument("--channel", default="release")
    parser.add_argument("--previous-feed", type=Path, default=None,
                        help="Optional existing feed; new release is prepended")
    parser.add_argument("--output", type=Path, required=True,
                        help="Path for signed app-update.json")
    args = parser.parse_args(argv)

    if not args.private_key.is_file():
        print(f"FEHLER: Private Key fehlt: {args.private_key}", file=sys.stderr)
        return 1
    if not args.package.is_file():
        print(f"FEHLER: Paket fehlt: {args.package}", file=sys.stderr)
        return 1
    if not str(args.package_url).startswith("https://"):
        print("FEHLER: --package-url muss HTTPS sein", file=sys.stderr)
        return 1

    release = {
        "version": args.version,
        "build": args.build,
        "url": args.package_url,
        "sha256": sha256_file(args.package),
        "teamID": args.team_id,
    }
    if args.notes:
        release["notes"] = args.notes
    if args.minimum_os:
        release["minimumOS"] = args.minimum_os

    releases = [release]
    if args.previous_feed and args.previous_feed.is_file():
        previous = json.loads(args.previous_feed.read_text(encoding="utf-8"))
        for item in previous.get("releases", []):
            if item.get("version") == release["version"] and item.get("build") == release["build"]:
                continue
            releases.append(item)

    unsigned = feed.build_feed(releases, channel=args.channel)
    signed = feed.sign_feed(unsigned, args.private_key)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(signed, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"OK: {args.output}")
    print(f"  version={args.version} build={args.build}")
    print(f"  sha256={release['sha256']}")
    print(f"  url={args.package_url}")
    print("Upload package + app-update.json as GitHub Release assets when ready.")
    print("Do not commit the private key. Embed only the matching public key in the app.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
