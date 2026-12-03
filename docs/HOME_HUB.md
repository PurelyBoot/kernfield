# Kernfield über Home Hub

Der optionale Home-Hub-Adapter benötigt Kernfield auf macOS und Home Hub v1 mit der Erweiterung `app-ui`. Der Adapter läuft im Kernfield-Prozess ausschließlich auf `127.0.0.1:8892`; er startet nur, wenn in Kernfield unter **Einstellungen → Home Hub** „Über Home Hub verbinden“ aktiviert ist. Die bisherige Telefon-Webapp auf Port 8787 und ihre Anmeldung bleiben unabhängig.

## Einrichten

1. Kernfield starten, ein Projekt öffnen und „Über Home Hub verbinden“ aktivieren. Der Adapterstatus muss „Bereit“ zeigen.
2. „Home-Hub-Manifest exportieren…“ wählen. Die Datei enthält den privaten Connector-Schlüssel und wird mit Dateirechten `0600` gespeichert. Nicht in Git oder geteilte Ordner legen.
3. In der Home-Hub-App unter **Dienste** dieses Manifest importieren und Kernfield freigeben. Falls Home Hub `ui` als `invalid_manifest` ablehnt, ist seine `app-ui`-Erweiterung noch nicht vorhanden.
4. In Home Hub einem Gerätezugang für Kernfield das Recht **read** erteilen. Im Portal einloggen und die Kernfield-Oberfläche öffnen.

Der Adapter bietet die festen Routen `GET /homehub/v1/status` und `GET /homehub/v1/preview`. Sie liefern Projektname und Speicherstatus, Berechnungsfortschritt, CFD/FEM-Fall, Cd/Cl, letzte Ereignisse sowie ein begrenztes PNG der aktuellen Mac-Ansicht. Die Weboberfläche fragt sie alle fünf Sekunden mit dem Home-Hub-Geräteschlüssel ab. Ohne Vorschau erscheint ein leerer Zustand. Der Connector-Schlüssel steht nur im exportierten Manifest und in den lokalen Kernfield-Einstellungen, nie in der Weboberfläche oder Statusantwort.

Das Recht **read** umfasst derzeit den *aktuell geöffneten Projektzustand*. Home Hub v1 bietet keine Projektgrenzen. Für getrennte Projekte oder Gerätefreigaben sind zusätzliche Regeln im Adapter nötig. Steuer- und Schreibaktionen sind bewusst noch nicht über Home Hub freigegeben; der bisherige Telefon-Companion behält seine eigenen Aktionen und Rechte. Laufende Solver laufen beim Ausschalten des Hubs oder Trennen eines Geräts weiter. Das Abschalten der Kernfield-Option stoppt nur den lokalen Adapter.

## Geprüfter Stand

Swift-Dateien wurden syntaktisch geprüft, die neue Weboberfläche ließ sich isoliert typprüfen, `node --check` für ihr JavaScript und `git diff --check` waren erfolgreich. Ein vollständiger Xcode-Build und damit die XCTest-Ausführung waren in der aktuellen Umgebung nicht möglich: `swift-plugin-server` lieferte bei `@Observable`/SwiftUI-Makros eine fehlerhafte Antwort, auch in unveränderten Projektdateien. Ein tatsächlicher Home-Hub-/Tailscale-Netzwerktest und ein Test mit laufendem Solver wurden nicht ausgeführt.
