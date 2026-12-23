#!/bin/bash
# Kernfield-Release aus einem Xcode-Archiv: DMG bauen, Feed signieren, optional
# als GitHub Release veröffentlichen.
#
#   Scripts/Release/publish_release.sh                 # neuestes Xcode-Archiv, nur lokal (Dry-Run)
#   Scripts/Release/publish_release.sh --build         # erst xcodebuild archive, dann lokal
#   Scripts/Release/publish_release.sh --publish --notes "Was ist neu"
#   Scripts/Release/publish_release.sh --archive "/Pfad/zu/X.xcarchive" --publish
#
# Ergebnis liegt unter Build/Releases/<Version>-<Build>/ (gitignored):
#   Kernfield-<Version>-<Build>.dmg  und  app-update.json
#
# Mit --publish wird `gh release create v<Version>-<Build>` im Repo $KERNFIELD_RELEASE_REPO
# (Standard PurelyBoot/kernfield) ausgeführt und als "latest" markiert. Die App lädt dann
#   https://github.com/<repo>/releases/latest/download/app-update.json
# Das Repo muss dafür öffentlich sein (die App ruft ohne Anmeldung ab).
#
# Der private Ed25519-Schlüssel bleibt außerhalb des Repos:
#   $KERNFIELD_UPDATE_KEY (Standard ~/Secrets/kernfield-updates/app_update_ed25519_private.pem)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PROJECT="$REPO_ROOT/Kernfield - Open Engineering Workbench.xcodeproj"
SCHEME="Kernfield - Open Engineering Workbench"
APP_NAME="Kernfield - Open Engineering Workbench.app"
BUNDLE_ID="H-Engineering.Kernfield---Open-Engineering-Workbench"
RELEASE_REPO="${KERNFIELD_RELEASE_REPO:-PurelyBoot/kernfield}"
PRIVATE_KEY="${KERNFIELD_UPDATE_KEY:-$HOME/Secrets/kernfield-updates/app_update_ed25519_private.pem}"

ARCHIVE=""
DO_BUILD=0
DO_PUBLISH=0
NOTES=""
TEAM_ID="${KERNFIELD_TEAM_ID:-}"

die() { echo "FEHLER: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --archive) ARCHIVE="$2"; shift 2 ;;
    --build) DO_BUILD=1; shift ;;
    --publish) DO_PUBLISH=1; shift ;;
    --notes) NOTES="$2"; shift 2 ;;
    --team-id) TEAM_ID="$2"; shift 2 ;;
    --repo) RELEASE_REPO="$2"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) die "Unbekannte Option: $1" ;;
  esac
done

[ -f "$PRIVATE_KEY" ] || die "Privater Update-Schlüssel fehlt: $PRIVATE_KEY"

if [ "$DO_PUBLISH" = 1 ]; then
  "$SCRIPT_DIR/regression.sh"
fi

# 1) Archiv bestimmen oder bauen ------------------------------------------------
if [ "$DO_BUILD" = 1 ]; then
  ARCHIVE="$REPO_ROOT/Build/Archives/Kernfield-$(date +%Y%m%d-%H%M%S).xcarchive"
  echo "==> xcodebuild archive → $ARCHIVE"
  xcodebuild archive -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" -quiet \
    OTHER_CPLUSPLUSFLAGS='$(inherited) "-ffile-prefix-map=$(SRCROOT)=."'
elif [ -z "$ARCHIVE" ]; then
  # Neuestes Xcode-Archiv, das die Kernfield-App enthält (Organizer → Archive).
  ARCHIVE="$(ls -td "$HOME/Library/Developer/Xcode/Archives"/*/*.xcarchive 2>/dev/null | while read -r a; do
    [ -d "$a/Products/Applications/$APP_NAME" ] && { echo "$a"; break; }
  done)"
  [ -n "$ARCHIVE" ] || die "Kein Kernfield-Archiv gefunden. In Xcode: Product → Archive, oder --build."
fi

APP="$ARCHIVE/Products/Applications/$APP_NAME"
[ -d "$APP" ] || die "App fehlt im Archiv: $APP"

PLIST="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
[ "$BID" = "$BUNDLE_ID" ] || die "Bundle-ID $BID ≠ $BUNDLE_ID"
codesign --verify --deep --strict "$APP" || die "codesign --verify schlägt fehl"
# assert() & Co. betten Quellpfade ein; der Benutzername darf nicht im Release stehen.
if LC_ALL=C grep -raqF "$HOME/" "$APP"; then
  die "Die App enthält lokale Pfade aus $HOME. Mit --build neu archivieren."
fi

if [ -z "$TEAM_ID" ]; then
  TEAM_ID="$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
fi
if ! printf '%s' "$TEAM_ID" | grep -Eq '^[A-Z0-9]{10}$'; then
  # Ad-hoc / "Sign to Run Locally": Team-ID ist beim DMG-Weg nur Metadatum.
  TEAM_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*(\([A-Z0-9]\{10\}\))".*/\1/p' | head -1)"
fi
printf '%s' "$TEAM_ID" | grep -Eq '^[A-Z0-9]{10}$' || die "Keine Team-ID ermittelbar; --team-id angeben."

TAG="v$VERSION-$BUILD"
OUT="$REPO_ROOT/Build/Releases/$VERSION-$BUILD"
DMG_NAME="Kernfield-$VERSION-$BUILD.dmg"
DMG="$OUT/$DMG_NAME"
PKG_URL="https://github.com/$RELEASE_REPO/releases/download/$TAG/$DMG_NAME"
FEED_URL="https://github.com/$RELEASE_REPO/releases/latest/download/app-update.json"

echo "==> Archiv:  $ARCHIVE"
echo "    Version $VERSION, Build $BUILD, Team $TEAM_ID, Tag $TAG"

# 2) Bereits veröffentlichten Feed holen (Vorgänger-Releases + Build-Prüfung) ------
mkdir -p "$OUT"
PREV_FEED="$OUT/previous-app-update.json"
rm -f "$PREV_FEED"
if command -v gh >/dev/null 2>&1 && gh release download --repo "$RELEASE_REPO" --pattern app-update.json \
     --output "$PREV_FEED" >/dev/null 2>&1; then
  python3 -I - "$PREV_FEED" "$VERSION" "$BUILD" <<'PY' || exit 1
import json, sys
def key(s): return [int(p) for p in s.split(".")]
feed = json.load(open(sys.argv[1]))
v, b = sys.argv[2], sys.argv[3]
for r in feed.get("releases", []):
    if (key(r["version"]), key(r["build"])) >= (key(v), key(b)):
        print(f"FEHLER: Veröffentlicht ist schon {r['version']} ({r['build']}). "
              "In Xcode MARKETING_VERSION oder CURRENT_PROJECT_VERSION erhöhen und neu archivieren.",
              file=sys.stderr)
        sys.exit(1)
PY
  echo "    Vorheriger Feed gefunden; neue Version ist höher."
else
  if [ "$DO_PUBLISH" = 1 ]; then
    die "Update-Feed nicht abrufbar. GitHub-Verbindung und letztes Release prüfen."
  fi
  echo "    Kein veröffentlichter Feed gefunden (erstes Release)."
  rm -f "$PREV_FEED"
fi

# 3) DMG mit App, /Applications-Verknüpfung und gestaltetem Fenster ----------------------------------------
"$SCRIPT_DIR/build_dmg.sh" "$APP" "$VERSION" "$DMG" || die "DMG konnte nicht gebaut werden"
echo "==> DMG:     $DMG ($(du -h "$DMG" | cut -f1))"

# 4) Signierten Feed erzeugen -----------------------------------------------------------
PREV_ARGS=()
[ -f "$PREV_FEED" ] && PREV_ARGS=(--previous-feed "$PREV_FEED")
python3 "$SCRIPT_DIR/prepare_github_app_update.py" \
  --private-key "$PRIVATE_KEY" --package "$DMG" --package-url "$PKG_URL" \
  --version "$VERSION" --build "$BUILD" --team-id "$TEAM_ID" \
  --notes "$NOTES" --output "$OUT/app-update.json" ${PREV_ARGS[@]+"${PREV_ARGS[@]}"} >/dev/null
echo "==> Feed:    $OUT/app-update.json"

if [ "$DO_PUBLISH" != 1 ]; then
  echo
  echo "Dry-Run fertig. Zum Veröffentlichen erneut mit --publish aufrufen."
  exit 0
fi

# 5) GitHub Release ------------------------------------------------------------------
command -v gh >/dev/null 2>&1 || die "GitHub CLI (gh) fehlt: brew install gh"
echo "==> gh release create $TAG ($RELEASE_REPO)"
gh release create "$TAG" "$DMG" "$OUT/app-update.json" \
  --repo "$RELEASE_REPO" --verify-tag --title "Kernfield $VERSION (Build $BUILD)" \
  --notes "${NOTES:-Kernfield $VERSION (Build $BUILD)}" --latest

echo "==> Prüfe anonymen Abruf: $FEED_URL"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -L "$FEED_URL")"
if [ "$CODE" = 200 ]; then
  echo "OK: Feed öffentlich erreichbar. Kernfield → Nach Updates suchen… findet $VERSION ($BUILD)."
else
  echo "WARNUNG: Feed liefert HTTP $CODE. Ist $RELEASE_REPO öffentlich?" >&2
fi
