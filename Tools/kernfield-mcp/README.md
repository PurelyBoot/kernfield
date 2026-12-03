# Kernfield MCP (lesend)

Lokaler MCP-Server über stdio, nur Python-Standardbibliothek. Er liest `.kernfield/project.json`, optional `timeline.json`, die Modulregistrierung im Quellcode, installierte `.kfmodule/module.json` und die Markdown-Dateien in `docs/`. Er startet keine Solver und verändert keine Dateien. Aufgezeichnete Statuswerte und Zeitleisteneinträge sind **kein Validierungsnachweis**.

## Einrichtung

In einer MCP-Konfiguration den absoluten Pfad zu `server.py` eintragen:

```json
{
  "mcpServers": {
    "kernfield": {
      "command": "python3",
      "args": ["/ABSOLUTER/PFAD/ZU/Kernfield/Kernfield - Open Engineering Workbench/Tools/kernfield-mcp/server.py"]
    }
  }
}
```

Der Standard-Projektbereich ist `Entwicklung/Projekte` im Kernfield-Arbeitsverzeichnis. Mit `--projects-root`, `--modules-root` und `--docs-root` lassen sich andere lokale Bereiche auswählen. Projektargumente müssen `.kernfield`-Ordner innerhalb des Projektbereichs sein; Pfade außerhalb werden abgewiesen. Der Server meldet Quellen als Dateipfade und für Ergebnisse als JSON-Pointer. `search_docs` liefert Zeilennummern. Ergebnisse werden nicht gegen Referenzfälle nachgerechnet.

Werkzeuge: `project_status` (alle Projekte oder ein Projekt), `modules`, `results` (aufgezeichnete Zeitleiste) und `search_docs` (wörtliche Suche).

Test: `python3 -m unittest discover -s Tools/kernfield-mcp -p 'test_*.py'` aus dem Repository-Verzeichnis.
