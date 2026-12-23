# Installation, Updates und Deinstallation

## Ist-Zustand

Die macOS-App entsteht aus `Kernfield - Open Engineering Workbench.xcodeproj`. Debug und Release stehen auf `MARKETING_VERSION = 1.11.1`, `CURRENT_PROJECT_VERSION = 1` und `CODE_SIGN_STYLE = Automatic`. Die Bundle-ID ist `H-Engineering.Kernfield---Open-Engineering-Workbench`; das Mindestziel ist macOS 26.5. Der Menüname lautet „Kernfield“ (`CFBundleDisplayName` / `InfoPlist.xcstrings`); der Produktname der `.app`-Datei bleibt länger, damit Testpfade und Modulname stabil bleiben.

**App-Updates (Binary):** Menü *Kernfield → Nach Updates suchen…* lädt einen **Ed25519-signierten** HTTPS-Feed (`KernfieldAppUpdateFeedURL` in `Config/Kernfield-Info.plist`, Standard: GitHub Release-Asset `app-update.json`). Der Feed enthält Version, Build, HTTPS-Download, SHA-256 und Developer-ID-`teamID`. Nach Nutzerbestätigung wird das Paket heruntergeladen und die Prüfsumme geprüft; bei ZIP zusätzlich `codesign` auf die eingebettete `.app` (Developer ID Application + Team-ID). Bei DMG entfällt die verschachtelte Codesign-Prüfung in der App; Gatekeeper greift beim Öffnen. Die Installation bleibt **manuell** (Finder öffnet die geprüfte Datei). App-Updates sind **strikt getrennt** von `.kfmod`-Modul-Updates (`ScriptModuleGallery`).

**Stand 3. Dezember 2026:** Ein eigener Ed25519-Release-Schlüssel ist erzeugt; der öffentliche Teil steht in `AppUpdateTrust.embeddedPublicKeyBase64`, der private liegt **außerhalb** des Repos unter `~/Secrets/kernfield-updates/app_update_ed25519_private.pem` (bitte zusätzlich im Passwortmanager sichern — ohne ihn können installierte Apps keine Updates mehr verifizieren). Der Testschlüssel unter `Scripts/Release/testdata/` bleibt nur für Tests.

Feed-URL: `https://github.com/PurelyBoot/kernfield/releases/latest/download/app-update.json`. Seit 3. Dezember 2026 ist `PurelyBoot/kernfield` **öffentlich** (frische Historie ohne personenbezogene Daten und ohne Team-Interna); die alte Entwicklungshistorie liegt privat in `PurelyBoot/kernfield-archive`. Commits in diesem Repo laufen unter der GitHub-Noreply-Adresse (`git config user.email` lokal gesetzt).

## Release veröffentlichen (ein Befehl)

1. In Xcode `MARKETING_VERSION` und/oder `CURRENT_PROJECT_VERSION` erhöhen (Build muss steigen).
2. *Product → Archive* (oder im Skript `--build`).
3. Dry-Run, dann veröffentlichen:

```sh
Scripts/Release/publish_release.sh                          # neuestes Archiv → Build/Releases/<v>-<b>/
Scripts/Release/publish_release.sh --publish --notes "Was ist neu"
```

Das Skript nimmt das neueste Kernfield-`.xcarchive`, prüft Bundle-ID und Codesign, lädt den bisherigen Feed (Build muss höher sein), baut `Kernfield-<v>-<b>.dmg` mit `/Applications`-Link, signiert `app-update.json` (alle bisherigen Releases bleiben drin) und legt mit `gh release create v<v>-<b>` ein „latest“-Release mit beiden Assets an. Zum Schluss prüft es den anonymen Abruf (HTTP 200).

### Welche Schlüssel braucht ein Update außerhalb des App Stores?

- **Ed25519-Feed-Schlüssel (eigener, kostenlos):** nötig. Belegt, dass Feed und Paket-Prüfsumme vom Herausgeber stammen. Erzeugung mit `generate_app_update_keys.py`; privater Schlüssel **nur** außerhalb des Repos (z. B. `~/Secrets/kernfield-updates/`). Öffentlichen Schlüssel in `AppUpdateTrust.embeddedPublicKeyBase64` eintragen und mit einem neuen App-Build ausliefern.
- **Apple Developer ID + Notarisierung:** getrennt vom Feed-Schlüssel und vom App Store. Der **ZIP**-Prüfpfad in der App verlangt Developer ID Application + Team-ID. Ohne Developer ID: DMG nutzen (`verifyCodesign` aus) und Ed25519 + SHA-256 als Vertrauensbasis; Gatekeeper verlangt ggf. manuelle Freigabe.

## Manueller Release-Weg

1. `CURRENT_PROJECT_VERSION` **streng erhöhen**; `MARKETING_VERSION` für sichtbare Releases erhöhen.
2. Archive mit **Developer ID Application** signieren (für ZIP-Prüfpfad und Gatekeeper). Keine Zugangsdaten im Repository.
3. Notarisierung, Stapling, danach `Scripts/Release/verify_app.py`. Anschließend DMG oder ZIP bauen.
4. Schlüssel (einmalig) und Feed erzeugen — **ohne zu veröffentlichen**:

```sh
# Einmalig, außerhalb des Repos:
python3 Scripts/Release/generate_app_update_keys.py --out-dir ~/Secrets/kernfield-updates
# Ausgegebenen Public-Key-Base64 in AppUpdateTrust.embeddedPublicKeyBase64 eintragen.
# Private Key niemals committen.

python3 Scripts/Release/prepare_github_app_update.py \
  --private-key ~/Secrets/kernfield-updates/app_update_ed25519_private.pem \
  --package dist/Kernfield-1.9-2.dmg \
  --package-url 'https://github.com/PurelyBoot/kernfield-releases/releases/download/v1.9/Kernfield-1.9-2.dmg' \
  --version 1.9 --build 2 --team-id XXXXXXXXXX \
  --notes '…' \
  --output dist/app-update.json
```

Alternativ weiterhin `sign_app_update_feed.py` mit fertigem Release-JSON (SHA-256 selbst eintragen).

5. `app-update.json` und das Paket unter ohne Anmeldung erreichbaren HTTPS-URLs bereitstellen (z. B. GitHub Release Assets). Feed-URL in `Config/Kernfield-Info.plist` setzen. Das ist kein Veröffentlichungsauftrag für Agenten.

Lokale Prüfung einer signierten und notarisierten App:

```sh
python3 Scripts/Release/verify_app.py \
  '/Pfad/zur/Kernfield - Open Engineering Workbench.app' \
  --team-id ABCDE12345 \
  --expected-version 1.8 --expected-build 2 \
  --installed-app '/Applications/Kernfield - Open Engineering Workbench.app'
```

`verify_app.py` vergleicht Versionen wie die App: höhere Marketing-Version gewinnt; Build nur bei gleicher Version. Developer-ID-, Gatekeeper- und Stapler-Checks bleiben eigene Voraussetzungen.

### Lokaler Zwei-Versions-Ablauf (ohne Release)

```sh
cd "Kernfield - Open Engineering Workbench"
python3 Scripts/Release/test_update_flow.py
python3 Scripts/Release/test_sign_app_update_feed.py
python3 Scripts/Release/test_verify_app.py
```

`test_update_flow.py` erzeugt temporäre Schlüssel, signiert Feed v1→v2, prüft Ed25519, SHA-256 und Versionsauswahl. Kein Upload.

## Installation und Update

**Erste Installation:** verifizierten DMG öffnen und die App im Fenster auf den Ordner „Applications“ (Programme) ziehen. Fenster und Hintergrund erzeugt `Scripts/Release/build_dmg.sh` (`make_dmg_background.swift` zeichnet, `dmg_window.py` schreibt die `.DS_Store` ohne AppleScript). Keine privilegierten Installer-Skripte.

**In-App-Update:** *Nach Updates suchen…* → bei neuerem Stand Download → Finder öffnet die geprüfte Datei. App beenden, das neue Kernfield auf „Applications“ ziehen, „Ersetzen“ wählen, neu starten. Scheitert Feed-Signatur, SHA-256, Versionsvergleich oder (bei ZIP) Developer-ID-Prüfung, wird nichts ersetzt. Automatisches Ersetzen der installierten App ist **nicht** implementiert.

**Modul-Updates (`.kfmod`):** unverändert über die Skript-Modul-Galerie; nicht über den App-Update-Feed.

## Datenhaltung und Deinstallation

App-Bundle und Nutzerdaten sind getrennt. Standard-Arbeitsfälle unter `~/Library/Application Support/Kernfield/temp@Kernfield`, Archive unter `~/Library/Application Support/Kernfield/archive@Kernfield`; Nutzermodule unter `~/Library/Application Support/Kernfield/Modules`. Einstellungen nutzen `UserDefaults` der Bundle-ID.

Zur Deinstallation die `.app` in den Papierkorb bewegen. Fälle, Archive, Projekte, Module und Einstellungen bleiben zunächst erhalten.

## Blockaden für den echten Update-Test (Stand dieser Arbeitskopie)

| Voraussetzung | Lokal festgestellt |
|---|---|
| Developer ID Application Identität | **Fehlt** — nur `Apple Development: …` vorhanden |
| Notarisierung / Stapler-Ticket | **Nicht prüfbar** ohne Developer-ID-Releasebuild |
| Eigener Ed25519-Release-Schlüssel | **Vorhanden** (seit 2026-12-03), öffentlicher Teil eingebettet |
| Erreichbarer HTTPS-Feed + Paket | Repo öffentlich; Feed entsteht mit dem ersten `publish_release.sh --publish` |
| Update zwischen zwei signierten Builds | **Lokal simuliert** (Tests); echter Netz-Durchlauf blockiert |

**Lokal geprüft:** Versionsvergleich (Swift + `verify_app.py`), Ed25519-Feed-Signatur, SHA-256, Zwei-Versions-Auswahl und Download-Pfad ohne Codesign (DMG), ZIP ohne `.app` abgelehnt, Menübefehl, `prepare_github_app_update.py`. Private Schlüssel gehören nicht ins Repository (`Scripts/Release/testdata/*private*`).
