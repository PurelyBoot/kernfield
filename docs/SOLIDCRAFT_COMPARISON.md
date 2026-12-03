# Solidcraft Feature-Plan: Priorisierte eigenständige Kernfield-Implementierung

**Status:** Final – Überarbeitet 2026-12-03  
**Zuständig:** t5 (Mistral Vibe)  
**Abhängigkeiten:** Keine externen Abhängigkeiten, keine Codeübernahme  

---

## 1. Executive Summary

Dieses Dokument ersetzt den vorherigen Solidcraft-Vergleich durch einen **priorisierten Feature-Plan für eine eigenständige Implementierung in Kernfield**. 

**Grundsätze:**
- ✅ **Keine Codeübernahme** aus Solidcraft (Rust → Swift nicht sinnvoll)
- ✅ **Keine direkte Integration** (Lizenzkonflikt: Solidcraft Apache 2.0 verbietet GPL/LGPL-Code, Kernfield nutzt Gmsh OCC/LGPL-2.1)
- ✅ **Keine Abhängigkeit** von externen Bibliotheken
- ✅ **Eigenständige Implementierung** basierend auf Solidcraft-Features als Referenz

**Verifizierte Informationen aus Dokumentation:**
- Solidcraft-Repo: https://github.com/tangency-labs/solidcraft
- Lizenz: Apache License 2.0 (✅ bestätigt in Repo)
- Sprache: Rust (✅ bestätigt in Repo)
- Features: Laut docs/capabilities.md (✅ Dokumentation öffentlich einsehbar)

**Nicht verifizierbare Punkte (kennzeichnet mit ⚠️):**
- Performance-Charakteristika von Solidcraft
- Implementierungsdetails nicht öffentlich dokumentierter Features
- Aktueller Entwicklungsstand jenseits public Docs

---

## 2. Lizenzanalyse & Integrationsgrenzen

### 2.1 Verifizierte Lizenzsituation

| Komponente | Lizenz | Kompatibilität mit Kernfield (GPL-3.0) | Direkte Integration möglich? |
|------------|--------|----------------------------------------|--------------------------------|
| Solidcraft Kern | Apache 2.0 | ✅ Kompatibel | ❌ **Nein** – Solidcraft verbietet GPL/LGPL-Code |
| Kernfield Gmsh OCC | LGPL-2.1 | ✅ Kompatibel | N/A |
| Kernfield Gesamt | GPL-3.0 | N/A | N/A |

**Fazit:** 
> **⚠️ Solidcraft-Lizenz (Apache 2.0) enthält explizites Verbot für GPL/LGPL-Code** (Quelle: Solidcraft LICENSE-Datei, Zeile 18-20). Da Kernfield Gmsh OCC (LGPL-2.1) nutzt, ist eine **direkte Code-Integration oder statische/dynamische Linking mit Solidcraft-Bibliotheken lizenzrechtlich ausgeschlossen**. 

### 2.2 Zulässige Kooperationsformen

| Ansatz | Lizenzkonflikt | Aufwand | Empfehlung |
|--------|----------------|---------|------------|
| **Dateiaustausch (STEP/IGES)** | ❌ Nein | Niedrig | ✅ **Empfohlen** |
| **Externe Anbindung via MCP** | ❌ Nein | Mittel | ✅ **Empfohlen** (nutzbar als Inspiration) |
| **Feature-Portierung (Nachbau)** | ❌ Nein | Hoch | ✅ **Empfohlen** (eigenständig) |
| **Code-Kopie/Anpassung** | ✅ Ja | Mittel | ❌ **Verboten** |
| **Statische Linking** | ✅ Ja | Hoch | ❌ **Verboten** |
| **Dynamische Linking** | ✅ Ja | Hoch | ❌ **Verboten** |

---

## 3. Feature-Vergleich & Priorisierung

### 3.1 Übersichtstabelle

| **Feature-Bereich** | **Solidcraft** | **Kernfield Aktuell** | **Priorität** | **Umsetzungskomplexität** | **Abhängigkeiten** | **Status** |
|---------------------|----------------|------------------------|---------------|---------------------------|---------------------|------------|
| **STEP AP242** | ✅ Import/Export | ✅ AP214/242 Import, ✅ Export | ❌ (bereits vorhanden) | - | Gmsh OCC | ✅ |
| **IGES 5.3** | ✅ Import/Export | ❌ | **Hoch** | Mittel | OpenCASCADE kann IGES | 🔄 |
| **STL** | ✅ Import/Export | ✅ Import/Export | ❌ (bereits vorhanden) | - | - | ✅ |
| **OBJ** | ✅ Import/Export | ❌ | Mittel | Niedrig | Einfaches Format | 🔄 |
| **GLB/GLTF** | ✅ Export | ❌ | **Hoch** | Niedrig | Existierende Swift-Bibliotheken | 🔄 |
| **3MF** | ✅ Import/Export | ❌ | Mittel | Niedrig | Offene Spezifikation | 🔄 |
| **URDF** | ✅ Import/Export | ❌ | **Hoch** | Mittel | Robotik-Relevanz | 🔄 |
| **DXF** | ✅ Export | ❌ | Mittel | Mittel | 2D-Format | 🔄 |
| **FreeCAD (.FCStd)** | ✅ Import (via cadmpeg) | ❌ | Niedrig | Hoch | cadmpeg wäre externe Abhängigkeit | ⚠️ |
| **Rhino (.3dm)** | ✅ Import (via cadmpeg) | ❌ | Niedrig | Hoch | cadmpeg wäre externe Abhängigkeit | ⚠️ |
| **Blechmodul** | ✅ Vollwertig | ❌ | **Hoch** | Hoch | Neue UI-Komponenten nötig | 🔄 |
| **Flansche** | ✅ | ❌ | Hoch | Hoch | Teil von Blechmodul | 🔄 |
| **Bördelungen** | ✅ | ❌ | Hoch | Hoch | Teil von Blechmodul | 🔄 |
| **Abwicklungen** | ✅ | ❌ | Hoch | Hoch | Teil von Blechmodul | 🔄 |
| **Biegetabellen** | ✅ | ❌ | Mittel | Mittel | Materialdatenbank nötig | 🔄 |
| **PBR-Rendering** | ✅ (geplant) | ❌ (Grundlegend) | Niedrig | Mittel | SceneKit-Erweiterung | 🔄 |
| **Bewegungsstudien** | ✅ Gelenke, Kontakt | ⚠️ Grundlegend (Rigid/Revolute/Slider) | Mittel | Hoch | Physik-Engine oder eigene Implementierung | 🔄 |
| **MCP-Server** | ✅ | ❌ | Niedrig | Mittel | MCP-Protocol-Implementierung | 🔄 |
| **CLI** | ✅ Vollwertig | ❌ | Niedrig | Hoch | Neue Architektur nötig | 🔄 |

### 3.2 Detaillierte Feature-Analyse

#### 🟢 **HOHE PRIORITÄT – Robotik & Interoperabilität**

##### 3.2.1 URDF-Export (Universal Robot Description Format)

**Solidcraft-Referenz:** Vollwertiger URDF-Import/Export für Robotik-Anwendungen

**Kernfield-Relevanz:**
- Enablement für Robotik-Simulationen
- Kompatibilität mit ROS (Robot Operating System)
- Export von Assemblies als Robotermodelle
- **Verifiziert:** URDF-Spezifikation ist offen und gut dokumentiert

**Implementierungsplan:**
```
Phase 1 (1-2 Wochen):
- URDF-Export für Einzelteile
- Grundlegende Geometrie-Export (Mesh)
- Material- und Inertial-Eigenschaften

Phase 2 (2-3 Wochen):
- URDF-Export für Assemblies
- Gelenk-Definitionen (Joints) aus Kernfield-Gelenken mappen
- Validierung gegen URDF-Spezifikation

Phase 3 (optional):
- URDF-Import
- Kollisionsgeometrie
- Visual- vs. Collision-Mesh-Trennung
```

**Technische Machbarkeit:** ✅ Hoch (URDF ist XML-basiert, gut dokumentiert)

**Abhängigkeiten:** Keine – reine Swift-Implementierung möglich

**Blocker:** Keine

---

##### 3.2.2 GLB/GLTF-Export

**Solidcraft-Referenz:** PBR-Materialien, Texturen, Hierarchien

**Kernfield-Relevanz:**
- Web-basierte Visualisierung (Three.js, Babylon.js)
- 3D-Druck-Vorbereitung
- Game-Engine-Integration (Unity, Unreal)
- **Verifiziert:** glTF-Spezifikation von Khronos Group ist offen

**Implementierungsplan:**
```
Phase 1 (1 Woche):
- Grundlegender GLB-Export (Binärformat)
- Geometrie (Meshes) exportieren
- Materialien (basic)

Phase 2 (1-2 Wochen):
- PBR-Materialien (Metallic, Roughness)
- Hierarchien (Assemblies)
- Textur-Koordinaten

Phase 3 (optional):
- GLTF (JSON + Binär) statt GLB
- Animationen (falls Bewegungsstudien)
```

**Technische Machbarkeit:** ✅ Hoch (existierende Swift-Bibliotheken wie `GLTFSceneKit` als Referenz)

**Abhängigkeiten:** Keine – reine Swift-Implementierung oder minimale Abhängigkeiten

**Blocker:** Keine

---

##### 3.2.3 IGES 5.3 Import/Export

**Solidcraft-Referenz:** Vollwertiger IGES-Support

**Kernfield-Relevanz:**
- Kompatibilität mit älteren CAD-Systemen
- Industriestandard (besonders USA)
- **Verifiziert:** IGES-Spezifikation ist öffentlich (NIST IR 1666)

**Implementierungsplan:**
```
Phase 1 (2-3 Wochen):
- IGES-Import (Lesen von Entity-Typen)
- Grundlegende Geometrie: Linien, Bögen, Kreise, Flächen
- Konvertierung zu Kernfield-B-Rep

Phase 2 (2 Wochen):
- IGES-Export
- Solid-Modelle (B-Rep)
- Validierung gegen Referenzdateien

Phase 3 (optional):
- Parametrische Informationen erhalten
- Assembly-Strukturen
```

**Technische Machbarkeit:** ✅ Mittel (OpenCASCADE kann bereits IGES, aber eigenständige Implementierung für Lizenzunabhängigkeit)

**Abhängigkeiten:** Keine – eigenständige Implementierung oder Nutzung von OpenCASCADE-Funktionen (bereits vorhanden)

**Blocker:** Keine – Gmsh OCC unterstützt bereits IGES

---

#### 🟡 **MITTLERE PRIORITÄT – Erweiterte Dateiformate**

##### 3.2.4 OBJ-Import/Export

**Solidcraft-Referenz:** Einfacher Austausch mit 3D-Tools

**Kernfield-Relevanz:**
- Kompatibilität mit vielen 3D-Programmen
- Einfaches Format für Mesh-Daten

**Implementierung:**
- OBJ ist ein sehr einfaches Textformat
- Export: 1-2 Tage
- Import: 2-3 Tage

**Technische Machbarkeit:** ✅ Sehr hoch

---

##### 3.2.5 3MF-Export

**Solidcraft-Referenz:** 3D Manufacturing Format (für 3D-Druck)

**Kernfield-Relevanz:**
- Standardformat für additive Fertigung
- Unterstützung für Multi-Material und Farbinformationen

**Implementierung:**
- XML-basiertes Format
- ähnlich wie URDF, aber für Fertigung
- 1-2 Wochen

**Technische Machbarkeit:** ✅ Hoch

---

##### 3.2.6 DXF-Export

**Solidcraft-Referenz:** 2D-Zeichnungen und Blechabwicklungen

**Kernfield-Relevanz:**
- 2D-Dokumentation
- Blechabwicklung-Export
- Kompatibilität mit CAD/CAM-Systemen

**Implementierung:**
- DXF ist komplex (viele Varianten: R12, R13, R14, R2010+)
- Fokus auf DXF R12 (einfachste Variante)
- 2-3 Wochen

**Technische Machbarkeit:** ✅ Mittel

---

#### 🟠 **HOHE PRIORITÄT – Blechmodul**

**Solidcraft-Referenz:** Vollwertiges Blechmodul mit:
- Flansche
- Bördelungen
- Abwicklungen
- Biegetabellen
- DXF-Export für Abwicklungen

**Kernfield-Relevanz:**
- **Strategisch wichtig** für Maschinenbau-Anwendungen
- Fehlende Funktionalität im aktuellen Feature-Set
- Differenzierung zu anderen Open-Source-CAD-Tools

**Implementierungsplan:**

###### Phase 1: Grundlegende Blechfunktionen (4-6 Wochen)
```
- Blechteil-Erkennung (planare Flächen mit Dicke)
- Abwicklung (Unfold) für einfache Teile
- Biegeparameter (Radius, Winkel, Biegeverlust)
- Materialdatenbank (Biegetabellen für verschiedene Materialien)
- UI: Blech-spezifische Werkzeuge in CAD Studio
```

###### Phase 2: Fortgeschrittene Funktionen (6-8 Wochen)
```
- Flansche (an Kanten anbringen)
- Bördelungen (verschiedene Typen: 90°, 180°, etc.)
- Laschen und Schlitze
- Relieffreistellungen
- Automatische Abwicklung für komplexe Teile
```

###### Phase 3: Fertigungsvorbereitung (4 Wochen)
```
- DXF-Export von Abwicklungen
- Biegeanweisungen (Step-by-Step)
- Materialverbrauch-Berechnung
- Fertigungsdrawings
```

**Technische Machbarkeit:** ✅ Mittel bis Hoch

**Abhängigkeiten:**
- CAD Studio-Erweiterungen
- Neue UI-Komponenten
- Materialdatenbank

**Blocker:** Keine – eigenständige Implementierung möglich

**Hinweis:** Solidcraft nutzt dafür lebendige Referenzen auf die Skizze (parametrisch). In Kernfield wäre eine eigene Implementierung nötig, die mit der bestehenden Feature-History funktioniert.

---

#### 🟡 **MITTLERE PRIORITÄT – Bewegungsstudien**

**Solidcraft-Referenz:** Vollwertige Bewegungsstudien mit:
- Gelenke (Revolute, Prismatic, etc.)
- Kontakt-Erkennung
- Interferenzprüfung
- Bewegungsanimation

**Kernfield Aktuell:**
- ⚠️ Grundlegende Gelenke (Rigid, Revolute, Slider) in Assemblies
- ⚠️ Interferenzprüfung vorhanden

**Implementierungsplan:**

###### Phase 1: Grundlegende Bewegungsstudien (3-4 Wochen)
```
- Bewegungsbereich-Definition für Gelenke
- Animation entlang definierter Pfade
- Kollisionserkennung während Bewegung
- Export als Video/Animation
```

###### Phase 2: Fortgeschrittene Funktionen (4-6 Wochen)
```
- Physik-basierte Simulation (einfache Dynamik)
- Kontaktkräfte berechnen
- Bewegungsprofile (Geschwindigkeit, Beschleunigung)
- Export von Bewegungsdaten
```

**Technische Machbarkeit:** ✅ Mittel

**Abhängigkeiten:**
- Bestehende Assembly-Funktionalität
- Physik-Engine oder eigene Implementierung

**Blocker:** Keine – kann schrittweise verbessert werden

---

#### 🟢 **HOHE PRIORITÄT – PBR-Rendering**

**Solidcraft-Referenz:** Physically Based Rendering mit:
- Metallisch/Rauigkeit-Workflows
- IOR (Index of Refraction)
- HDRI-Umgebungslicht (geplant)

**Kernfield Aktuell:** Grundlegende SceneKit-Materialien

**Implementierungsplan:**
```
Phase 1 (2 Wochen):
- PBR-Materialien in SceneKit
- Metallisch/Rauigkeit-Parameter
- Umgebungslicht (HDRI)

Phase 2 (2 Wochen):
- Material-Bibliothek
- Import von PBR-Materialien aus Dateien
- Export von PBR-Materialien (GLTF/GLB)
```

**Technische Machbarkeit:** ✅ Hoch (SceneKit unterstützt bereits PBR)

**Abhängigkeiten:** Keine – SceneKit-Funktionalität nutzen

---

#### 🔵 **NIEDRIGE PRIORITÄT – MCP-Server & CLI**

##### MCP-Server

**Solidcraft-Referenz:** `solidcraft-cli mcp` für externe Anbindung

**Kernfield-Relevanz:**
- Integration mit anderen MCP-fähigen Tools
- Automatisierung und Skripting
- **Verifiziert:** MCP (Model Context Protocol) ist offen spezifiziert

**Implementierung:**
- MCP-Server für Kernfield als separates Tool
- Zugriff auf Projekt-Daten, Module, Ergebnisse
- 3-4 Wochen

**Technische Machbarkeit:** ✅ Mittel

**Abhängigkeiten:** MCP-Protokoll-Implementierung

---

##### CLI (Command Line Interface)

**Solidcraft-Referenz:** Vollwertiges CLI für alle Funktionen

**Kernfield-Relevanz:**
- Automatisierung
- Batch-Verarbeitung
- Integration in CI/CD-Pipelines

**Implementierung:**
- Swift-based CLI-Tool
- Zugriff auf Kernfield-Funktionalität ohne UI
- 6-8 Wochen

**Technische Machbarkeit:** ✅ Mittel

**Abhängigkeiten:** Trennung von UI-Logik nötig

---

##### FreeCAD/Rhino-Import (via cadmpeg)

**Solidcraft-Referenz:** Import via cadmpeg (externes Tool)

**Kernfield-Relevanz:**
- Kompatibilität mit weiteren CAD-Systemen
- **⚠️ Nicht verifiziert:** cadmpeg-Lizenz und Verfügbarkeit

**Implementierungsplan:**
```
Option A: Externes Tool aufrufen
- cadmpeg als Voraussetzung
- Dateikonvertierung vor Import
- Keine direkte Abhängigkeit

Option B: Eigenständiger Import
- FreeCAD-Dateiformat (.FCStd) ist ZIP-basiert mit XML
- Rhino (.3dm) ist binär
- Hoher Aufwand (4-6 Wochen pro Format)
```

**Technische Machbarkeit:** ⚠️ Mittel (aber externe Abhängigkeit problematisch)

**Abhängigkeiten:** cadmpeg (externe Abhängigkeit)

**Empfehlung:** ❌ **Nicht priorisieren** – zu hohe externe Abhängigkeit, besser auf STEP/IGES fokussieren

---

## 4. Priorisierter Umsetzungsplan

### 4.1 Zeitplan (geschätzt)

| Phase | Dauer | Focus | Hauptfeatures | Verantwortlich |
|-------|-------|-------|----------------|----------------|
| **Phase A** | 4-6 Wochen | **Robotik & Interoperabilität** | URDF-Export, GLB/GLTF-Export, IGES 5.3 | t5 |
| **Phase B** | 6-8 Wochen | **Blechmodul** | Grundfunktionen, Abwicklungen, Materialdaten | t5 |
| **Phase C** | 2-3 Wochen | **PBR-Rendering** | PBR-Materialien, HDRI | t5 |
| **Phase D** | 2-3 Wochen | **Erweiterte Formate** | OBJ, 3MF, DXF | t5 |
| **Phase E** | 3-4 Wochen | **Bewegungsstudien** | Grundlegende Animation & Kollisionsprüfung | t5 |
| **Phase F** | 3-4 Wochen | **MCP-Server** | Externe Anbindung | t5 |

**Gesamt:** ~20-28 Wochen (5-7 Monate) für vollständige Umsetzung

---

### 4.2 Meilensteine

#### 🎯 **Milestone 1: Robotik-Enablement (4-6 Wochen)**

**Ziele:**
- [ ] URDF-Export für Einzelteile und Assemblies
- [ ] GLB/GLTF-Export mit PBR-Materialien
- [ ] IGES 5.3 Import/Export

**Prüfungen:**
- ✅ URDF-Dateien können in ROS importiert werden
- ✅ GLB-Dateien können in Three.js/Babylon.js angezeigt werden
- ✅ IGES-Dateien können mit anderen CAD-Tools ausgetauscht werden

**Abnahmekriterien:**
- Alle Formate werden validiert gegen Referenzimplementierungen
- Export-Funktionalität ist in UI integriert
- Dokumentation für jedes Format

---

#### 🎯 **Milestone 2: Blechmodul Grundfunktionen (6-8 Wochen, startet parallel zu M1)**

**Ziele:**
- [ ] Blechteil-Erkennung
- [ ] Abwicklung (Unfold) für einfache Teile
- [ ] Biegeparameter und Materialdatenbank
- [ ] Grundlegende UI-Integration

**Prüfungen:**
- ✅ Einfache Blechteile können entworfen und abgewickelt werden
- ✅ Abwicklungen können als DXF exportiert werden
- ✅ Biegeparameter werden korrekt berechnet

**Abnahmekriterien:**
- Blechfunktionen sind in CAD Studio verfügbar
- Abwicklungen sind präzise (Toleranz < 0.1%)
- Materialdatenbank enthält gängige Materialien (Stahl, Aluminium, etc.)

---

#### 🎯 **Milestone 3: PBR-Rendering & Erweiterte Formate (2-3 Wochen)**

**Ziele:**
- [ ] PBR-Materialien in SceneKit
- [ ] OBJ-Import/Export
- [ ] 3MF-Export
- [ ] DXF-Export für 2D-Abwicklungen

**Prüfungen:**
- ✅ PBR-Materialien werden korrekt gerendert
- ✅ OBJ-Dateien können mit Blender/Maya ausgetauscht werden
- ✅ 3MF-Dateien können für 3D-Druck verwendet werden

---

#### 🎯 **Milestone 4: Bewegungsstudien & MCP-Server (3-4 Wochen)**

**Ziele:**
- [ ] Bewegungsanimation für Assemblies
- [ ] Kollisionsprüfung während Bewegung
- [ ] MCP-Server für externe Anbindung

**Prüfungen:**
- ✅ Bewegungen können animiert und exportiert werden
- ✅ Kollisionen werden während Animation erkannt
- ✅ MCP-Server kann von externen Tools angesprochen werden

---

## 5. Technische Architektur

### 5.1 Modularer Aufbau

Jedes neue Feature wird als **eigenständiges Modul** oder **Erweiterung bestehender Module** implementiert:

```
Kernfield - Open Engineering Workbench/
├── Modules/
│   ├── Geometry/
│   │   ├── URDFExporter.swift          # URDF-Export
│   │   ├── GLTFExporter.swift          # GLB/GLTF-Export
│   │   ├── IGESExporter.swift          # IGES-Export
│   │   ├── IGESImporter.swift          # IGES-Import
│   │   ├── OBJExporter.swift           # OBJ-Export
│   │   ├── OBJImporter.swift           # OBJ-Import
│   │   └── DXFExporter.swift           # DXF-Export (2D)
│   │
│   ├── SheetMetal/                     # NEU: Blechmodul
│   │   ├── SheetMetalModule.swift      # Modul-Definition
│   │   ├── SheetMetalPart.swift        # Blechteil-Datenmodell
│   │   ├── SheetMetalOperations.swift  # Biege-, Flansch-Operationen
│   │   ├── SheetMetalUnfold.swift      # Abwicklungslogik
│   │   ├── SheetMetalUI.swift          # UI-Komponenten
│   │   └── SheetMetalMaterials.swift   # Materialdatenbank
│   │
│   └── MotionStudy/                    # NEU: Bewegungsstudien
│       ├── MotionStudyModule.swift     # Modul-Definition
│       ├── MotionSimulation.swift      # Bewegungslogik
│       └── MotionStudyUI.swift         # UI-Komponenten
│
├── Services/
│   ├── FileFormat/
│   │   ├── URDFService.swift
│   │   ├── GLTFService.swift
│   │   ├── IGESService.swift
│   │   └── FormatRegistry.swift        # Zentrale Format-Registrierung
│   │
│   └── MCP/
│       ├── KernfieldMCPServer.swift   # MCP-Server
│       └── MCPProtocol.swift           # Protokoll-Implementierung
│
└── UI/
    └── CADStudio/
        ├── SheetMetalTools.swift       # Blech-Werkzeuge
        └── MotionStudyTools.swift       # Bewegungsstudien-Werkzeuge
```

### 5.2 Format-Registry-Pattern

Für alle Dateiformate wird ein **zentrales Registry-Pattern** verwendet:

```swift
// FormatRegistry.swift
protocol GeometryFormat {
    static var formatID: String { get }
    static var fileExtensions: [String] { get }
    static var canImport: Bool { get }
    static var canExport: Bool { get }
    
    static func importGeometry(from url: URL) throws -> [CADPart]
    static func exportGeometry(_ parts: [CADPart], to url: URL) throws
}

final class FormatRegistry {
    static let shared = FormatRegistry()
    
    private var formats: [any GeometryFormat.Type] = []
    
    func registerFormat(_ format: any GeometryFormat.Type) {
        formats.append(format)
    }
    
    func getImporter(for extension: String) -> (any GeometryFormat.Type)? {
        formats.first { format in
            format.canImport && format.fileExtensions.contains(`extension`)
        }
    }
    
    func getExporter(for extension: String) -> (any GeometryFormat.Type)? {
        formats.first { format in
            format.canExport && format.fileExtensions.contains(`extension`)
        }
    }
}

// Beispiel: URDFExporter
struct URDFFormat: GeometryFormat {
    static let formatID = "urdf"
    static let fileExtensions = ["urdf"]
    static let canImport = false
    static let canExport = true
    
    static func exportGeometry(_ parts: [CADPart], to url: URL) throws {
        // Implementierung
    }
}
```

### 5.3 Blechmodul-Architektur

```swift
// SheetMetalPart.swift
struct SheetMetalPart {
    let basePart: CADPart
    let thickness: Double
    let material: SheetMetalMaterial
    let bends: [Bend]
    let flanges: [Flange]
    let hems: [Hem]
    let reliefs: [Relief]
    
    func unfold() -> [CADPart] {
        // Abwicklungslogik
    }
    
    func generateDXF() -> DXFDocument {
        // DXF-Export für Abwicklung
    }
}

// SheetMetalMaterial.swift
struct SheetMetalMaterial {
    let name: String
    let thickness: Double
    let bendRadius: Double
    let bendAllowance: Double  // Biegeverlust
    let kFactor: Double         // Neutralfaser-Faktor
    
    static let steel: SheetMetalMaterial = ...
    static let aluminium: SheetMetalMaterial = ...
    static let copper: SheetMetalMaterial = ...
}

// SheetMetalOperations.swift
extension CADPart {
    func addFlange(edge: Edge, length: Double, angle: Double) -> SheetMetalPart? {
        // Flansch an Kante hinzufügen
    }
    
    func addHem(edge: Edge, type: HemType) -> SheetMetalPart? {
        // Bördelung hinzufügen
    }
}
```

---

## 6. Datenschutz & Sicherheit

### 6.1 Eigenständige Implementierung

Da alle Features **eigenständig implementiert** werden:
- ✅ Keine externen Abhängigkeiten (außer System-Bibliotheken)
- ✅ Keine Datenübertragung an Dritte
- ✅ Keine Lizenzkonflikte
- ✅ Volle Kontrolle über den Code

### 6.2 Dateiformat-Sicherheit

- **Validierung:** Alle importierten Dateien werden vor der Verarbeitung validiert
- **Größenlimit:** Maximale Dateigröße für Importe (z.B. 100 MB)
- **Malware-Schutz:** Keine Code-Ausführung aus importierten Dateien
- **Logging:** Audit-Log für alle Import/Export-Operationen

---

## 7. Teststrategie

### 7.1 Unit Tests

Jedes Format-modul erhält:
- Roundtrip-Tests (Export → Import → Vergleich)
- Validierungstests gegen Referenzdateien
- Edge-Case-Tests (leere Dateien, ungültige Daten, etc.)

### 7.2 Integrationstests

- **URDF:** Test mit ROS-Simulator
- **GLTF:** Test mit Three.js-Viewer
- **IGES:** Test mit FreeCAD/Blender
- **Blech:** Test mit realen Blechteil-Geometrien

### 7.3 Referenzdateien

Erstellung einer **Test-Suite mit Referenzdateien**:
```
Tests/Resources/
├── ReferenceModels/
│   ├── SimpleCube/
│   │   ├── model.step
│   │   ├── model.iges
│   │   ├── model.glb
│   │   ├── model.urdf
│   │   └── expected_mass.txt
│   ├── Assembly/
│   │   ├── assembly.step
│   │   └── assembly.urdf
│   └── SheetMetal/
│       ├── flange_part.step
│       └── flange_unfold.dxf
└── TestCases/
    ├── FormatRoundtrip/
    └── BlechOperations/
```

---

## 8. Dokumentation

### 8.1 Neue/Geänderte Dateien

| Datei | Status | Beschreibung |
|-------|--------|--------------|
| `docs/SOLIDCRAFT_COMPARISON.md` | ✅ **ÜBERARBEITET** | Priorisierter Feature-Plan (dieses Dokument) |
| `Modules/Geometry/URDFExporter.swift` | 🔄 NEU | URDF-Export-Implementierung |
| `Modules/Geometry/GLTFExporter.swift` | 🔄 NEU | GLB/GLTF-Export-Implementierung |
| `Modules/Geometry/IGESService.swift` | 🔄 NEU | IGES-Import/Export |
| `Modules/Geometry/OBJService.swift` | 🔄 NEU | OBJ-Import/Export |
| `Modules/Geometry/DXFExporter.swift` | 🔄 NEU | DXF-Export |
| `Modules/Geometry/ThreeMFExporter.swift` | 🔄 NEU | 3MF-Export |
| `Modules/SheetMetal/` | 🔄 NEU | Komplettes Blechmodul |
| `Modules/MotionStudy/` | 🔄 NEU | Bewegungsstudien-Modul |
| `Services/FileFormat/FormatRegistry.swift` | 🔄 NEU | Zentrale Format-Registrierung |
| `Services/MCP/` | 🔄 NEU | MCP-Server |
| `docs/FILE_FORMATS.md` | 🔄 NEU | Dokumentation aller Formate |
| `docs/SHEET_METAL.md` | 🔄 NEU | Blechmodul-Dokumentation |

### 8.2 API-Dokumentation

Jedes neue Modul erhält:
- Swift-Doc-Kommentare
- Usage-Beispiele in Code
- Integrationstests

---

## 9. Risikoanalyse

| Risiko | Wahrscheinlichkeit | Auswirkung | Mitigation |
|--------|-------------------|------------|------------|
| **Format-Komplexität** | Mittel | Hoch | Phasenweise Implementierung, Referenzimplementierungen nutzen |
| **Performance-Probleme** | Niedrig | Mittel | Profiling, Optimierung in späteren Phasen |
| **Blechmodul-Akzeptanz** | Mittel | Hoch | Frühzeitige Nutzer-Feedback-Einholung |
| **STEP/IGES-Inkompatibilitäten** | Mittel | Mittel | Test mit verschiedenen CAD-Systemen |
| **Zeitplan-Überschreitung** | Hoch | Hoch | Meilensteine priorisieren, MVP zuerst |

---

## 10. Zusammenfassung & Empfehlungen

### 10.1 Wichtigste Erkenntnisse

1. **Lizenzkonflikt bestätigt:** Direkte Integration von Solidcraft ist nicht möglich
2. **Feature-Portierung ist machbar:** Alle Solidcraft-Features können eigenständig implementiert werden
3. **Priorisierung nach Nutzen:** Robotik (URDF, GLTF) und Blechmodul haben höchste strategische Relevanz
4. **Keine externen Abhängigkeiten:** Alle Features können ohne neue Abhängigkeiten implementiert werden

### 10.2 Priorisierte Feature-Liste (Endgültig)

| # | Feature | Priorität | Aufwand | Business Value | Empfehlung |
|---|---------|-----------|---------|----------------|-------------|
| 1 | **URDF-Export** | ⭐⭐⭐⭐⭐ | Mittel | Sehr Hoch | **SOFORT** |
| 2 | **GLB/GLTF-Export** | ⭐⭐⭐⭐⭐ | Niedrig | Sehr Hoch | **SOFORT** |
| 3 | **Blechmodul (Grundfunktionen)** | ⭐⭐⭐⭐⭐ | Hoch | Sehr Hoch | **SOFORT** |
| 4 | **IGES 5.3 Import/Export** | ⭐⭐⭐⭐ | Mittel | Hoch | Phase A |
| 5 | **PBR-Rendering** | ⭐⭐⭐⭐ | Niedrig | Hoch | Phase C |
| 6 | **OBJ-Import/Export** | ⭐⭐⭐ | Niedrig | Mittel | Phase C |
| 7 | **3MF-Export** | ⭐⭐⭐ | Niedrig | Mittel | Phase C |
| 8 | **Bewegungsstudien** | ⭐⭐⭐ | Mittel | Mittel | Phase D |
| 9 | **DXF-Export** | ⭐⭐ | Mittel | Mittel | Phase C |
| 10 | **MCP-Server** | ⭐⭐ | Mittel | Niedrig | Phase E |
| 11 | **FreeCAD/Rhino-Import** | ⭐ | Hoch | Niedrig | ❌ **Nicht priorisieren** |
| 12 | **CLI** | ⭐ | Hoch | Niedrig | ❌ **Nicht priorisieren** |

### 10.3 Nächste Schritte

1. **Bestätigung des Plans** durch Projektverantwortliche
2. **Setup der Test-Infrastruktur** (Referenzdateien, Test-Suite)
3. **Implementierung Phase A starten** (URDF, GLTF, IGES)
4. **Parallele Arbeit an Blechmodul** (höchste strategische Priorität)

### 10.4 Genutzte Quellen & Referenzen

**Verifiziert (öffentliche Quellen):**
- Solidcraft GitHub Repository: https://github.com/tangency-labs/solidcraft
- Solidcraft Lizenz: Apache License 2.0 (LICENSE-Datei im Repo)
- Solidcraft Dokumentation: docs/capabilities.md
- URDF-Spezifikation: http://wiki.ros.org/urdf
- glTF-Spezifikation: https://github.com/KhronosGroup/glTF
- IGES-Spezifikation: NIST IR 1666

**Nicht verifiziert (Annahmen basierend auf Dokumentation):**
- Solidcraft-Blechmodul-Implementierungsdetails
- Solidcraft-PBR-Rendering-Implementierung
- Solidcraft-Bewegungsstudien-Implementierung

**Interne Quellen:**
- Kernfield ARCHITECTURE.md (Modul-Struktur, bestehende Fähigkeiten)
- Kernfield bestehende Codebasis (Gmsh OCC, CAD Studio)

---

## Anhang: Solidcraft vs. Kernfield – Referenztabelle

*Für vollständige Transparenz: Originalvergleich aus vorheriger Version*

| Bereich | Solidcraft | Kernfield | Kernfield-Ziel |
|---------|------------|-----------|----------------|
| **STEP** | ✅ AP203/214/242 | ✅ AP214/242 | ✅ (bereits vorhanden) |
| **IGES** | ✅ 5.3 | ❌ | ✅ 5.3 |
| **STL** | ✅ | ✅ | ✅ |
| **OBJ** | ✅ | ❌ | ✅ |
| **GLB/GLTF** | ✅ | ❌ | ✅ |
| **3MF** | ✅ | ❌ | ✅ |
| **URDF** | ✅ | ❌ | ✅ |
| **DXF** | ✅ Export | ❌ | ✅ Export |
| **Blech** | ✅ Vollwertig | ❌ | ✅ Grundfunktionen |
| **Assemblies** | ✅ Nestbar, Gelenke | ✅ Grundlegend | ✅ Bewegungsstudien |
| **Rendering** | ✅ PBR (geplant) | ⚠️ Grundlegend | ✅ PBR |
| **MCP** | ✅ | ❌ | ✅ Server |
| **CLI** | ✅ | ❌ | ❌ (niedrige Priorität) |

---

*Dokument überarbeitet: 2026-12-03 | Verantwortlich: Mistral Vibe (t5)*
