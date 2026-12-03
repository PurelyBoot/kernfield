#!/usr/bin/env python3
"""Read-only preflight for a macOS Kernfield release app bundle."""

import argparse
import plistlib
import re
import subprocess
import sys
from pathlib import Path


BUNDLE_ID = "H-Engineering.Kernfield---Open-Engineering-Workbench"
VERSION_PATTERN = re.compile(r"[0-9]+(?:\.[0-9]+)*\Z")


def read_metadata(app):
    if not app.is_dir() or app.suffix != ".app":
        raise ValueError(f"Kein .app-Bundle: {app}")
    info = app / "Contents" / "Info.plist"
    try:
        with info.open("rb") as stream:
            data = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException) as error:
        raise ValueError(f"Info.plist nicht lesbar: {info}: {error}") from error
    if data.get("CFBundleIdentifier") != BUNDLE_ID:
        raise ValueError(f"Falsche Bundle-ID: {data.get('CFBundleIdentifier')}")
    version = data.get("CFBundleShortVersionString")
    build = data.get("CFBundleVersion")
    if not isinstance(version, str) or not VERSION_PATTERN.fullmatch(version):
        raise ValueError(f"Ungültige App-Version: {version}")
    if not isinstance(build, str) or not VERSION_PATTERN.fullmatch(build):
        raise ValueError(f"Ungültige Buildnummer: {build}")
    return version, build


def version_tuple(value):
    parts = [int(part) for part in value.split(".")]
    while len(parts) > 1 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def run_checked(command):
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode:
        detail = (result.stderr or result.stdout).strip()
        raise ValueError(f"{' '.join(command[:2])} fehlgeschlagen: {detail}")
    return result.stdout + result.stderr


def verify(app, team_id, installed=None, expected_version=None, expected_build=None):
    if not re.fullmatch(r"[A-Z0-9]{10}", team_id):
        raise ValueError("Team-ID muss aus zehn Großbuchstaben/Ziffern bestehen")
    version, build = read_metadata(app)
    if expected_version is not None and version != expected_version:
        raise ValueError(f"App-Version {version} statt {expected_version}")
    if expected_build is not None and build != expected_build:
        raise ValueError(f"Buildnummer {build} statt {expected_build}")
    if installed is not None and installed.exists():
        old_version, old_build = read_metadata(installed)
        # Same rule as AppUpdateFeedCodec.isNewer: higher marketing version wins;
        # build is compared only when versions are equal.
        version_cmp = (version_tuple(version) > version_tuple(old_version)) - (
            version_tuple(version) < version_tuple(old_version)
        )
        if version_cmp < 0 or (
            version_cmp == 0 and version_tuple(build) <= version_tuple(old_build)
        ):
            raise ValueError(
                f"Kein neuerer Stand: Kandidat {version} ({build}), installiert {old_version} ({old_build})"
            )
    run_checked(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)])
    signature = run_checked(["codesign", "--display", "--verbose=4", str(app)])
    match = re.search(r"^TeamIdentifier=(.+)$", signature, re.MULTILINE)
    if not match or match.group(1).strip() != team_id:
        raise ValueError("Signatur-Team-ID fehlt oder stimmt nicht überein")
    if not re.search(r"^Authority=Developer ID Application:", signature, re.MULTILINE):
        raise ValueError("Developer-ID-Application-Signatur fehlt")
    run_checked(["spctl", "--assess", "--type", "execute", "--verbose=2", str(app)])
    run_checked(["xcrun", "stapler", "validate", str(app)])
    return version, build


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="zu prüfendes .app-Bundle")
    parser.add_argument("--team-id", required=True, help="erwartete Apple Developer Team-ID")
    parser.add_argument("--installed-app", type=Path, help="bestehendes .app-Bundle für Versionsvergleich")
    parser.add_argument("--expected-version", help="erwartete CFBundleShortVersionString")
    parser.add_argument("--expected-build", help="erwartete CFBundleVersion")
    args = parser.parse_args(argv)
    try:
        version, build = verify(
            args.app, args.team_id, args.installed_app, args.expected_version, args.expected_build
        )
    except ValueError as error:
        print(f"FEHLER: {error}", file=sys.stderr)
        return 1
    print(f"OK: {args.app} — Version {version}, Build {build}, Team {args.team_id}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
