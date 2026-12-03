# Kernfield-Skill für Codex

Der Skill `kernfield` (`.agents/skills/kernfield/`) beantwortet Fragen zu lokalen Kernfield-Projekten, Modulen, aufgezeichneten Ergebnissen und der Dokumentation. Er nutzt ausschließlich den lesenden MCP-Server aus `Tools/kernfield-mcp/` und nennt zu jeder Aussage die Quelle (Datei:Zeile bzw. Datei#JSON-Pointer). Aufgezeichnete Ergebnisse gelten als **nicht validiert**.

Der Skill allein genügt nicht: Ohne registrierten MCP-Server hat Codex keinen Zugriff auf die Daten, und der Skill weist dann auf die Installation hin.

## Codex (CLI, IDE-Erweiterung, Codex in der ChatGPT-Desktop-App)

**Im Repository mitgeliefert:** Wird Codex in diesem Repository gestartet, findet es den Skill unter `.agents/skills/kernfield/` automatisch. Den MCP-Server muss man trotzdem einmal registrieren (siehe unten).

**Einmalig installieren (Skill global + MCP-Server):**

```sh
Tools/kernfield-skill/install-codex.sh
```

Das Skript kopiert den Skill nach `$CODEX_HOME/skills/kernfield` (Standard `~/.codex`) und führt `codex mcp add kernfield -- python3 …/Tools/kernfield-mcp/server.py` aus. Codex danach neu starten.

- Andere Projektordner: `Tools/kernfield-skill/install-codex.sh -- --projects-root "/Pfad/zu/Projekte"` (ebenso `--modules-root`, `--docs-root`).
- Codex nicht im `PATH`: `CODEX_BIN=/Pfad/zu/codex` setzen. Gefunden werden außerdem die Codex-CLI aus `ChatGPT.app` und `Codex.app`.
- Entfernen: `Tools/kernfield-skill/install-codex.sh --uninstall`.
- Kontrolle: `codex mcp list` zeigt `kernfield` als `enabled`.
- Nach dem Verschieben des Repositorys erneut installieren, weil der Serverpfad absolut eingetragen wird.

**Aufruf:** `$kernfield Welche Projekte haben fehlgeschlagene CFD-Läufe?`. Bei Fragen, in denen Kernfield vorkommt, wählt Codex den Skill auch ohne `$kernfield`.

**Test:** `python3 -m unittest Tools/kernfield-skill/test_skill_package.py -v`. Der Test installiert in ein temporäres `CODEX_HOME`, liest den Eintrag über `codex mcp get` zurück, startet genau diesen Befehl und ruft alle vom Skill genannten Werkzeuge auf (inklusive Quellenprüfung). Ein echter Modelllauf in Codex ist nicht Teil des Tests.

## ChatGPT (Chat in Web, Desktop oder Mobil)

Hier reicht der Skill **nicht**. Ein bloßer Skill-Aufruf funktioniert im ChatGPT-Chat erst mit einer funktionierenden Verbindung, die aktuell noch fehlt:

1. **Remote-MCP-Server:** ChatGPT-Connectoren laufen auf OpenAI-Servern und erreichen nur MCP-Server über **HTTPS** (Streamable HTTP/SSE). Der vorhandene Server spricht nur lokales **stdio** und kann von ChatGPT aus nicht erreicht werden.
2. **Erreichbarkeit vom Mac:** Da die Projektdaten lokal liegen, bräuchte es einen HTTP-Transport für `server.py` und einen Tunnel oder Host mit TLS. Dabei würden Projektinhalte und Dokumentation an OpenAI übertragen.
3. **Authentifizierung:** Ein öffentlich erreichbarer Endpunkt braucht Zugriffsschutz (OAuth oder mindestens ein geheimes Token); ohne ihn wären die Projektdaten für Dritte lesbar.
4. **Einrichtung in ChatGPT:** Den Connector in den ChatGPT-Einstellungen (Connectoren bzw. Entwicklermodus; Verfügbarkeit hängt vom Tarif ab) mit der HTTPS-Adresse anlegen und im Chat aktivieren. Die Anweisungen aus `SKILL.md` kann man als Projekt- oder GPT-Anweisung hinterlegen.

Keiner dieser Schritte ist umgesetzt. Ohne Veröffentlichung kommt man am einfachsten über **Codex in der ChatGPT-Desktop-App** an die Daten: Dieser nutzt dieselbe `~/.codex`-Konfiguration wie oben.
