#!/bin/bash
# Installations-DMG: App, Verknüpfung auf /Applications und gestaltetes Fenster.
#   build_dmg.sh <App-Bundle> <Version> <Ausgabe.dmg>
set -euo pipefail
APP="$1"; VERSION="$2"; DMG="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="$(basename "$APP")"
WORK="$(mktemp -d)"; MOUNT=""
cleanup() { [ -z "$MOUNT" ] || hdiutil detach -quiet -force "$MOUNT" || true; rm -rf "$WORK"; }
trap cleanup EXIT

mkdir -p "$WORK/stage/.background"
ditto "$APP" "$WORK/stage/$APP_NAME"
ln -s /Applications "$WORK/stage/Applications"
swift "$HERE/make_dmg_background.swift" "$WORK/stage/.background/background.tiff" "$VERSION"

hdiutil create -quiet -volname "Kernfield $VERSION" -srcfolder "$WORK/stage" -fs HFS+ -format UDRW "$WORK/rw.dmg"
hdiutil attach -nobrowse -noautoopen -plist "$WORK/rw.dmg" > "$WORK/attach.plist"
MOUNT="$(python3 -I -c 'import plistlib,sys; print(next(e["mount-point"] for e in plistlib.load(open(sys.argv[1],"rb"))["system-entities"] if "mount-point" in e))' "$WORK/attach.plist")"
python3 "$HERE/dmg_window.py" "$MOUNT" .background/background.tiff "$APP_NAME=150,185" "Applications=490,185"
sync
hdiutil detach -quiet "$MOUNT"; MOUNT=""
rm -f "$DMG"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -o "$DMG"
hdiutil verify -quiet "$DMG"
