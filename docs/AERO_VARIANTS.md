# Aerodynamische Entwurfsvarianten (Materialauftrag/-abtrag) — Spezifikation

Status: **Modell, Varianten-STL und CFD-/Optimierungs-Übergabe implementiert; UI offen.**
Varianten-STL: `AeroVariantGeometry.swift` (Voxel-Maske, siehe §6). Pipeline:
`AeroVariantPipeline.swift` (STL → `CaseBuilder` → `AeroVariantResult` /
`OptimizationStudy`). Datenmodell in
`Kernfield - Open Engineering Workbench/Modules/AeroVariants/AeroVariantModel.swift`
(reine Foundation-Datei, kein SwiftUI, kein `L()`), Referenzfälle in
`AeroVariantModelTests`, `AeroVariantGeometryTests`, `AeroVariantPipelineTests`.

Ziel: Materialauftrag und -abtrag an einer Basisgeometrie als **eigene
Entwurfsvarianten**, die nahtlos in die bestehende Kette CAD → CFD → Optimierung
laufen — ohne bestehende Rechenkerne, CAD-Views oder die App-Shell zu ändern.

## 1 · Idee und Abgrenzung

Jede Variante ist die Basisgeometrie plus eine Liste primitiver Edits
(Quader/Zylinder an einer Position). Die Varianten werden **nicht** als loose
Skizzen behandelt, sondern als vollwertige Designs: eigene STL, eigener
CFD-Case, eigene Ergebniszeile — damit greifen die bestehenden Mechanismen
(Geometry-Fingerprint, Case-Workspace, Pareto-Optimierung, Report) unverändert.

**Out of scope (v1):** freie Formflächen, Sweeps entlang Kurven, Boolesche
Operationen gegen beliebige CAD-Features, automatische Varianten-Erzeugung.

## 2 · Datenmodell

Alle Typen `Codable, Sendable`. Koordinaten im Teile-Koordinatensystem [mm].

| Typ | Inhalt | Einheiten |
|---|---|---|
| `AeroVec3` / `AeroBox` | Vektor / achsparallel Box (min, max), `volumeMm3`, `contains`, `intersects`, `union` | mm, mm³ |
| `AeroEditShape` | `.box(sizeMm:)` oder `.cylinder(axis:radiansMm:lengthMm:)`; `volumeMm3`, `bounds(center:)` | mm, mm³ |
| `AeroMaterialEdit` | id, name, kind (`.add`/`.remove`), shape, centerMm | mm |
| `AeroDesignVariant` | id, name, edits, note; `addedVolumeMm3`, `removedVolumeMm3`, `netVolumeMm3` | mm³ |
| `AeroVariantStudy` | name, `baseGeometryFingerprint` (SHA-256 der Basis-STL, siehe `GeometryFingerprint`), `baseBounds`, `baseVolumeMm3`, `densityKgM3`, variants, Strömungsbedingungen (Geschwindigkeit, Dichte, Anstellwinkel), results | mm³, kg/m³, m/s |
| `AeroVariantResult` | variantId, status, `stlPath`, `geometryFingerprint`, `volumeMm3`, `cfdCasePath`, cd, cl, dragForceNewtons, message | — |
| `AeroVariantEvaluation` | volumeMm3, massKg, massDeltaKg, removedFraction, issues | mm³, kg |

## 3 · Übergaben zwischen Modulen

```
CAD (Basis-STL + Fingerprint, CADPartDocument)
  → AeroVariantModel: Varianten evaluieren (Volumen/Masse/Validierung)
  → CAD/Geometrie: je Variante STL = Basis + Edits (v1: additive/subtraktive
    Primitiv-Features bzw. Voxel-Maske auf dem STL-Sidecar), eigener Case-Ordner
  → CFD (CFDAnalysisSettings + Varianten-STL, OpenFOAM): Cd, Cl, Drag pro Variante
  → Optimization: Varianten als Designs (Metriken mass/cd/cl/dragForce) → Pareto
  → optional FEM: Strukturprüfung bei großen Abträgen (> 50 % → Warning)
  → Report/Companion: Varianten-Vergleich als Event
```

Die Studie persistiert als Codable-JSON im Projekt (`ProjectModuleConfiguration`).

## 4 · Physikalische/geometrische Grenzen (validiert, Klartext-Meldungen)

- Edit-Volumen ≤ 0 oder nicht endlich → Error.
- `.remove` außerhalb der Basis-Bounds → Error (abtragen, was nicht da ist).
- `.add` ohne Kontakt zur Basis → Warning (freistehender Anbau).
- Überlappende Edits → Warning.
- Abtrag > 50 % des Basisvolumens → Warning (Struktur in FEM prüfen).
- Restvolumen < 1 % → Error.
- Masse = Volumen × Dichte (1 mm³ = 1e-9 m³); Screening-Reihenfolge: leichteste
  Variante zuerst (`rankedByMassDelta`).

## 5 · Referenzfälle (implementiert als Unit-Tests)

| Fall | Referenz | Toleranz | Test |
|---|---|---|---|
| Quader 10×20×30 mm | V = 6000 mm³ | 1e-12 | `AeroVariantModelTests.testShapeVolumesAndBounds` |
| Zylinder r=10, l=40 | V = π·r²·l = 12566,3706 mm³; Bounds je Achse | 1e-9 / exakt | `…testShapeVolumesAndBounds` |
| Achs-Invarianz Zylinder-Volumen | π·r²·l für x/y/z gleich | 1e-9 | `…testShapeVolumesAndBounds` |
| Basis 100×100×20 mm (200 cm³, Alu 2700 kg/m³ → 0,54 kg); Abtrag Zylinder Ø20×10 + Auftrag 10³ | V = 197858,4073 mm³, Δm = (1000 − 1000π)·1e-9·2700 kg | 1e-6 / 1e-12 | `…testVariantEvaluationMassAndVolume` |
| Ungültige Edits: negatives Maß, Abtrag außerhalb, Überlappung, > 50 % Abtrag, Rest < 1 % | klare Meldungen | — | `…testValidationGivesClearMessages` |
| Ranking nach Δm (leichteste zuerst) | Sortierung | exakt | `…testRankingByMassDelta` |
| JSON-Round-trip `AeroVariantStudy` inkl. Results | Codable | exact | `…testStudyRoundTripsThroughJSON` |
| Add-only / Remove-only Varianten-STL | geschlossen, Fingerprint; V = 201000 / 200000−1000π mm³ | 0,1 % | `AeroVariantPipelineTests.testAddOnly…` / `…testRemoveOnly…` |
| Pipeline → CaseBuilder + Optimization | Cases mit `triSurface`-STL, Results queued, Masse-Metriken | Pfade | `…testPrepareCreatesCFDCaseAndOptimizationHandoff` |

## 6 · Offene Punkte

- **Erledigt (Weg: Voxel-Maske):** `AeroVariantGeometry.baseSolid` voxelisiert die
  Basis-STL (`STLMeshPrep.voxelize`), `apply` vergrößert das Gitter um additive
  Edits und stempelt die Edits in Listenreihenfolge (Zellmittelpunkt), `writeSTL`
  schreibt die geschlossene Voxelhülle als Binär-STL (+ Voxel-Sidecar) und liefert
  SHA-256. Nachweis (`AeroVariantGeometryTests` / `AeroVariantPipelineTests`,
  Basis 100×100×20 mm, Zelle 1 mm): Voxelvolumen ≈ Modellvolumen ± 0,1 %,
  Add-only +1000 mm³, Remove-only −π·1000 mm³, Bounds/Geschlossenheit,
  Fingerprint deterministisch. Grenze: Treppenstufen in Zellgröße — für
  CFD-Screening, nicht für finale Flächen; Gitter ≤ 40 Mio. Zellen.
- **Erledigt (Übergabe):** `AeroVariantPipeline.prepare` schreibt Varianten-STLs
  (leichteste zuerst), legt je Variante einen OpenFOAM-Fall via `CaseBuilder` an
  (Freestream aus der Studie, optional AoA über `CFDStudyGeometry`), füllt
  `AeroVariantResult` mit STL-Pfad/Fingerprint/Case-Pfad; `ingestForceCoeffs`
  übernimmt Cd/Cl/Drag wenn `postProcessing` vorliegt; `optimizationStudy`
  mappt Varianten auf `OptimizationDesign`-Zeilen (Masse/Volumen + CFD-Metriken).
  Solver-Gesamtlauf bleibt an installiertes OpenFOAM gebunden — hier nicht
  als bestanden ausgewiesen.
- **Erledigt (UI / Persistenz):** `AeroVariantsModule` ist registriert
  (`design.aeroVariants`, Sidebar Optimize), speichert `AeroVariantStudy` im
  Projekt (`WorkbenchProjectSettings`), bereitet STL/CFD-Fälle vor, liest
  forceCoeffs ein und übergibt die Vergleichstabelle an Optimization.
  Offen bleibt nur der echte OpenFOAM-Gesamtlauf (lokale Installation).
