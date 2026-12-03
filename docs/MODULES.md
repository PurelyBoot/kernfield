# Eigene Module für Kernfield

Es gibt zwei Wege, Kernfield um eigene Werkzeuge zu erweitern:

| Weg | Für wen | Neu kompilieren? | Kann |
|---|---|---|---|
| **Skript-Modul** (`.kfmodule`) | alle Nutzer | nein | Eingabemaske, Rechnung in Python/Shell/beliebigem Programm, Kennwerte, Tabellen, Diagramme, Bilder, Dateien; optional im Compute-Container (OpenFOAM, CalculiX, gmsh) |
| **Swift-Modul** | Entwickler | ja | alles, was die eingebauten Module können (eigene SwiftUI-Oberfläche, 3D-Viewer, Projektzustand) |

## 1 · Skript-Modul

### Schnellstart

1. **Einstellungen → Module → „New module from template“** mit einem Namen.
   Kernfield legt `~/Library/Application Support/Kernfield/Modules/<name>.kfmodule/`
   an. Das Beispiel ist ein Kragbalken mit Endlast in reinem Python.
2. Das Modul erscheint in der Seitenleiste. Öffne es und erlaube es einmal mit
   **„Allow and enable“**. Danach startest du die Rechnung mit **Run**.
3. Passe `module.json` (Eingaben, Titel) und `main.py` (Rechnung) an und
   drücke **Einstellungen → Module → Reload**.

Kernfield fragt erneut um Erlaubnis, sobald sich `module.json` ändert, weil das
Modul mit deinen Benutzerrechten läuft. Gib Module nur frei, wenn du ihnen vertraust.

### Aufbau

```
balken.kfmodule/
├── module.json   Beschreibung, Eingaben, Befehl
├── main.py       Rechnung (oder ein beliebiges Programm)
└── README.md     optional
```

### module.json

```json
{
  "id": "balken",
  "title": "Kragbalken",
  "subtitle": "Durchbiegung und Spannung",
  "topics": ["formulaStudent", "automotive"],
  "systemImage": "ruler",
  "runtime": "mac",
  "command": ["python3", "main.py"],
  "timeoutSeconds": 120,
  "usesGeometry": false,
  "inputs": [
    { "id": "length", "label": "Länge", "type": "number", "unit": "m", "default": 1, "min": 0.01, "help": "Freie Länge" },
    { "id": "n", "label": "Elemente", "type": "integer", "default": 20, "min": 1 },
    { "id": "material", "label": "Werkstoff", "type": "choice", "options": ["Steel", "Aluminium"] },
    { "id": "writeCsv", "label": "CSV schreiben", "type": "bool", "default": true },
    { "id": "note", "label": "Notiz", "type": "text" }
  ]
}
```

| Feld | Bedeutung |
|---|---|
| `id` | eindeutig; Buchstaben, Ziffern, `- _ .`; in der Seitenleiste als `user.<id>` |
| `topics` | optional; mehrere Themen-IDs aus der Tabelle unten. Ohne Angabe bleibt das Modul unter „Alle Themen“ und „Meine Module“ sichtbar. |
| `runtime` | `mac` (Standard) oder `compute`: läuft im OpenFOAM/CalculiX-Container, das Modul wird dafür auf den geteilten Case-Mount kopiert |
| `command` | Programm und Argumente, ausgeführt im Modulordner. Der `PATH` enthält `/opt/homebrew/bin` und `/usr/local/bin`. |
| `usesGeometry` | übergibt den Pfad der Projekt-STL in `input.json` |
| `inputs[].type` | `number`, `integer`, `bool`, `choice` (mit `options`), `text` |

Die Themen sind **Filter** über der bisherigen Workflow-Navigation. Ein Modul
kann in mehreren Themen erscheinen. Die eingebauten und eigenen Module bleiben
unter „Alle Themen“ erreichbar. Die derzeitigen Themen-IDs sind:

| ID | Anzeige |
|---|---|
| `space` | Space |
| `formulaStudent` | Formula Student |
| `automotive` | Automobil |
| `air` | Air |
| `combustionEngines` | Verbrennungsmotoren |
| `electricMotors` | E-Motoren |

Die beiden Motorthemen sind für spätere Erweiterungen vorbereitet; es gibt
derzeit kein eingebautes Motorenmodul. Ein eigenes Modul erscheint dort erst,
wenn sein Manifest das jeweilige Thema nennt.

### Protokoll

Kernfield legt für jeden Lauf einen Ordner `exports/Modules/<Titel>/<Zeit>/` im
Projekt an und setzt diese Umgebungsvariablen:

| Variable | Inhalt |
|---|---|
| `KERNFIELD_INPUT` | `input.json`: `{ "module", "inputs": {id: Wert}, "geometry": {"stlPath"}, "projectName", "runDirectory" }` |
| `KERNFIELD_OUTPUT` | hierhin schreibt das Skript `output.json` |
| `KERNFIELD_RUN_DIR` | Ordner für Ergebnisdateien |
| `KERNFIELD_MODULE_DIR` | Modulordner |

Zeilen `PROGRESS <0…1> <Text>` auf stdout bewegen den Fortschrittsbalken. Alle
anderen Zeilen landen in `log.txt`. Ein Exit-Status ungleich 0 gilt als Fehler,
die letzten Zeilen der Ausgabe werden dann angezeigt.

### output.json

Alle Teile sind optional:

```json
{
  "figures":  [{ "label": "Durchbiegung", "value": 7.44, "unit": "mm", "status": "ok" }],
  "tables":   [{ "title": "Querschnitt", "columns": ["Größe", "Wert"], "rows": [["I", 106667]] }],
  "series":   [{ "title": "Biegelinie", "xLabel": "x [m]", "yLabel": "w [mm]", "points": [[0, 0], [1, 7.44]] }],
  "images":   ["plot.png"],
  "files":    ["deflection.csv"],
  "messages": ["Stahl, 1 m, 500 N"]
}
```

`status` (`ok` / `warning` / `fail`) färbt einen Kennwert grün, orange oder rot.
`images` und `files` sind Dateinamen im Laufordner. Jeder abgeschlossene Lauf
wird als Ereignis gemeldet und erscheint damit auch im Projektverlauf und in
den Handy-Benachrichtigungen.

### Teilen, installieren, Galerie

**Teilen.** *Einstellungen → Module → „Share…“* beim Modul packt den Ordner als
`<id>.kfmod`. Das ist eine gewöhnliche ZIP-Datei mit dem Ordner `<id>.kfmodule/`
darin; zum Ansehen in `.zip` umbenennen. Danach öffnet sich das macOS-Teilen-Menü
(AirDrop, Mail, Nachrichten …) oder „Save as…“. Nicht ins Archiv kommen
versteckte Dateien (`.DS_Store`, `.git`), `__pycache__`/`*.pyc`, `*.log`,
`log.txt`, `input.json`, `output.json` und symbolische Links. Läufe liegen ohnehin
im Projekt (`exports/Modules/…`), nicht im Modulordner. Dateien, die noch einen
persönlichen Pfad wie `/Users/<name>/` enthalten, werden vor dem Teilen genannt,
aber nicht verändert.

**Installieren.** *„Install from file…“*, Doppelklick auf eine `.kfmod`-Datei
oder Ziehen einer `.kfmod`/`.zip`-Datei oder eines `.kfmodule`-Ordners auf das
Kernfield-Fenster. Vor der Installation zeigt Kernfield Titel, Version, Autor,
Laufort, **den Befehl** und **alle Dateien**. Installiert wird erst nach
Bestätigung. Ein neu installiertes oder ersetztes Modul ist immer **nicht
freigegeben**: Vor dem ersten Lauf fragt Kernfield wie bei einem selbst
angelegten Modul. Eine ersetzte Version landet im Papierkorb.

Kernfield lehnt Archive ab, die das Modul verlassen könnten oder unsicher sind:
absolute Pfade, `..`, `\`, `:`, leere Pfadteile, symbolische Links, doppelte
Namen (ohne Groß-/Kleinschreibung), Verschlüsselung, ZIP64, mehr als
1000 Dateien oder mehr als 50 MB. Geprüft werden außerdem die CRC-Prüfsumme jeder
Datei und `module.json`. `module.json` muss oben im Archiv oder in genau einem
Ordner liegen.

**Galerie.** *Einstellungen → Module → „Gallery…“* lädt einen Index. Standard ist
`https://raw.githubusercontent.com/PurelyBoot/kernfield-modules/main/index.json`;
die Adresse ist einstellbar. Kernfield greift erst aufs Netz zu, wenn du
**Load** oder **Install…** drückst. Erlaubt ist nur HTTPS. Jeder Download muss
zur `sha256` im Index passen und das gelistete Modul (`id`) enthalten, sonst wird
nichts installiert. Danach folgt dieselbe Prüfung wie beim Installieren aus einer
Datei, ebenfalls nicht freigegeben. Ist die Version im Index höher als die
installierte, bietet die Galerie **Update a → b** an. Versionen werden numerisch
verglichen (`1.10` > `1.9`; `2.0-beta` < `2.0`).

#### Format des Galerie-Index

```json
{
  "schemaVersion": 1,
  "modules": [
    {
      "id": "balken",
      "title": "Kragbalken",
      "description": "Durchbiegung und Spannung eines Kragbalkens mit Endlast.",
      "author": "Name",
      "version": "1.2.0",
      "sha256": "64 Hex-Zeichen, SHA-256 der .kfmod-Datei",
      "url": "https://github.com/PurelyBoot/kernfield-modules/releases/download/balken-1.2.0/balken.kfmod",
      "minimumSchemaVersion": 1,
      "topics": ["formulaStudent", "automotive"],
      "homepage": "https://github.com/PurelyBoot/kernfield-modules/tree/main/modules/balken"
    }
  ]
}
```

| Feld | Pflicht | Bedeutung |
|---|---|---|
| `id` | ja | wie `id` in `module.json`; Buchstaben, Ziffern, `- _ .` |
| `url` | ja | HTTPS-Adresse der `.kfmod`-Datei |
| `sha256` | ja | Prüfsumme der Datei (`shasum -a 256 balken.kfmod`) |
| `version` | empfohlen | gleiche Version wie in `module.json`; Grundlage der Update-Anzeige |
| `topics` | nein | dieselben optionalen Themen-IDs wie in `module.json`; mehrere Angaben sind möglich |
| `minimumSchemaVersion` | nein (1) | kleinste `schemaVersion` von `module.json`, die das Modul braucht |
| `title`, `description`, `author`, `homepage` | nein | Anzeige in der Galerie; `homepage` nur HTTPS |

Ungültige Einträge (fehlende `id`, HTTP-Adresse, falsche `sha256`, doppelte `id`)
werden übersprungen und in der Galerie als Hinweis angezeigt.

#### Ein Modul einreichen (Pull Request)

Vorgeschlagene Struktur des Repositorys `PurelyBoot/kernfield-modules`:

```
kernfield-modules/
├── index.json
└── modules/
    └── balken/
        ├── balken.kfmodule/   Quelltext des Moduls (module.json, main.py, README.md)
        └── CHANGELOG.md
```

1. Modul in Kernfield fertigstellen, `version` in `module.json` setzen und mit
   **Share… → Save as…** als `balken.kfmod` exportieren.
2. Fork anlegen und den Ordner `balken.kfmodule/` unter `modules/balken/` ablegen.
3. Die `.kfmod`-Datei als Asset eines Releases `balken-<version>` hochladen
   (oder von den Maintainern aus dem Quellordner bauen lassen).
4. In `index.json` einen Eintrag mit `url` zum Release-Asset und
   `sha256` = `shasum -a 256 balken.kfmod` ergänzen.
5. Pull Request öffnen. Beschreiben, was das Modul tut, welche Programme es
   braucht (z. B. `python3`, `numpy`) und ob es auf Dateien außerhalb des
   Laufordners zugreift. Reviewer prüfen Befehl und Skript vor dem Merge.

Ein Update bekommt eine neue `version`, ein neues Release-Asset und eine neue
`sha256`. Die Prüfsumme bindet den Index an genau eine Datei. Sie ersetzt keine
Durchsicht des Skripts: Kernfield-Module laufen mit deinen Benutzerrechten.

## 2 · Swift-Modul (eingebaut)

1. Lege `Kernfield - Open Engineering Workbench/Modules/<Name>/` an. Das
   kleinste vollständige Vorbild ist `Modules/Gears/GearSizingModuleView.swift`.
2. Implementiere `WorkbenchModule`:

   ```swift
   struct MyModule: WorkbenchModule {
       let id = "analysis.mine"            // eindeutig, Präfix bestimmt das Seitenleisten-Symbol
       var title: String { L("My module") }
       var subtitle: String { L("What it does") }
       let capabilities: Set<ModuleCapability> = [.optimization]
       var topics: Set<ModuleTopic> { [.space, .air] }
       var maturity: ModuleMaturity { .alpha }  // bis Referenzfälle bestanden sind
       func makeRootView() -> AnyView { AnyView(MyModuleView()) }
   }
   ```

3. Registriere es in `ModuleRegistry.makeDefault()`.
4. Für die Oberfläche: `@Environment(WorkbenchModel.self)` gibt Zugriff auf
   Projekt, Geometrie, Compute-Backend und Exporte
   (`exportsDirectoryURL(for:run:)`). Lange Rechnungen melden ihr Ende über
   `ComputeEventBus.shared.post(.jobFinished(…))`.
5. Texte laufen über `L("…")` und brauchen einen deutschen Eintrag in
   `Localizable.xcstrings`. Den Eintrag prüft `LocalizationTests`.
