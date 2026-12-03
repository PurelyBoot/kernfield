# Missionsplanung (mehrstufig) — Spezifikation

Status: **Modell, Persistenz und UI implementiert (Beta).** UI: `MissionPlanningModuleView.swift`
(Sidebar „Missionsplanung“), Persistenz: `MissionPlanningSettings` unter
`moduleConfigurations["mission.planning"]` (alle Pläne, aktiver Plan, eigene
Startplätze und Triebwerke; tolerantes Decoding, Autosave 0,5 s nach jeder
Änderung). Datenmodell und Mechanik liegen in
`Kernfield - Open Engineering Workbench/Modules/MissionPlanning/MissionPlanningModel.swift`
(reine Foundation-Datei, kein SwiftUI, kein `L()`), Referenzfälle in
`Kernfield - Open Engineering WorkbenchTests/MissionPlanningModelTests.swift`.

Ziel: Eine Mission aus Stufen, eigenen Triebwerken, Startort, Zielorbit und
Himmelskörper als eigenes, in Kernfield speicherbares Modell — ohne die
bestehenden Rechenkerne (Propulsion-Sizing, CFD, FEM) zu ändern.

## 1 · Umfang und Abgrenzung

**In scope (v1):** impulsive Zweikörper-Mechanik (vis-viva), Tsiolkovsky-Kette
über die Stufen, Startort mit Rotationsbonus, kreisförmige/elliptische Zielorbits,
interplanetare Abflugmanöver über C3 von einer Parkbahn. Massenkaskade,
Δv-Budget, Gravitations- und Luftwiderstandsverluste als dokumentierte Näherung.

**Out of scope (v1):** Bahnreisezeit/Optimierung des Startfensters, finite burns
mit Schubvektor-Steuerung, Wiedereintritt, Landung, Stufen-Trennsequenzen im
Detail, nicht-chemische Antriebe. Keine echte N-Körper-Simulation.

## 2 · Datenmodell

Alle Typen `Codable, Sendable` (Persistenz über `ProjectModuleConfiguration`),
Einheiten in SI (Ausnahme: Grad für Winkel, Kennungen als String).

| Typ | Inhalt | Einheiten |
|---|---|---|
| `CelestialBody` | id, name, µ (GM), äquatorialer Radius, siderische Rotation, Scale Height, Dichte am Boden; Presets Earth/Moon/Mars/Venus | m³/s², m, s, kg/m³ |
| `LaunchSite` | id, name, bodyId, Breite, Länge, Höhe; Presets KSC, Baikonur, Kourou, Vandenberg | °, m |
| `OrbitTarget` | kind (circular/elliptical/interplanetary), bodyId, Periapsis-, Apoapsis-Höhe, Parkbahn-Höhe, C3, Zielkörper | m, m²/s² |
| `MissionEngine` | id, name, Treibstoff, Schub/Isp (vacuum + sea level), Trockenmasse, min. Schub; Presets RS-25, Raptor 3, Merlin 1D | N, s, kg |
| `MissionStage` | id, name, engine, engineCount, Treibstoffmasse, Trockenmasse, Referenzfläche, Cd, optionale Brennzeit | kg, m² |
| `MissionPlan` | name, bodyId, launchSiteId, target, payloadMassKg, stages (Booster zuerst), Startazimut, pitchOverSeconds | kg, °, s |
| `MissionAnalysis` | ideal/available/required Δv, Rotation-Assist, Verluste, Stufen-Ergebnisse, issues, isFeasible | m/s, kg |
| `MissionIssue` | severity (warning/error) + message (UI lokalisiert) | — |

`g0 = 9.80665 m/s²` ist identisch mit der (privaten) Konstanten in
`RocketIdealPerformance`, damit Isp überall gleich in Schubgeschwindigkeit
umgerechnet wird.

## 3 · Physik und Annahmen

- **Staging:** `stages[0]` ist die Boosterstufe und fliegt mit Sea-level-Schub/Isp,
  alle oberen Stufen mit Vakuum-Werten. Δv je Stufe: `ve·ln(m0/mf)` mit der
  Massenkaskade (jede Stufe trägt alle oberen + Payload).
- **Rotationsbonus:** `2πR·cos(lat)/T · sin(azimuth)` (Osten = Azimut 90°).
- **Ziel:** kreisförmig/elliptisch über vis-viva im Periapsis; interplanetar:
  Parkbahn (kreisförmig) + Abflug-Δv `√(C3 + 2µ/r_park) − √(µ/r_park)`.
- **Verluste (dokumentierte Näherung):** Gravitation = `g(h_site) · min(Brennzeit,
  restliches Pitch-over-Fenster)` (Fenster wird von der untersten Stufe zuerst
  konsumiert); Luftwiderstand je Stufe = `q(0.5·v_ref)·Cd·A/m0` mit
  `q = ½·ρ0·(0.5·v_ref)²`, `v_ref` = Kreisbahngeschwindigkeit im Ziel-Periapsis.
- Hohmann-Transfer als Hilfsfunktion `hohmannDeltaV(µ, r1, r2)`.

## 4 · Physikalische Grenzen (validiert, Klartext-Meldungen statt Absturz)

- 1…8 Stufen; Payload ≥ 0; Massen, Schub, Isp positiv; min. Schub 0…1.
- Strukturverhältnis mf/m0 < 8 % → Warning.
- |Breite| ≤ 90°; Startazimut 0…360°; Periapsis ≥ 0; Apoapsis ≥ Periapsis.
- C3 ≥ −2µ/r_park (sonst NaN → Fehlermeldung).
- Periapsis < 100 km bei Körper mit Atmosphäre → Warning (Bahnzerfall).
- Δv-Manko (required > available) → Error; `isFeasible` fasst Errors + negativem Puffer zusammen.

## 5 · Übergaben zwischen Modulen

| Von | Nach | Was |
|---|---|---|
| Propulsion (`RocketEngineSettings` → `RocketIdealPerformance.evaluate` → `RocketPerformanceResult`) | MissionPlanning | UI-seitige Abbildung: `thrustNewtons`/`ispVacuumSeconds` → `MissionEngine.thrustVacuum*`, `ispVacuumSeconds`; Sea-level-Werte aus `RocketFlightCurves.evaluate(ambient: 101325)`; `RocketReferenceEngines` ↔ `MissionEngine.library` (öffentliche Daten, identische Werte) |
| Propulsion (`StandardAtmosphere`) | MissionPlanning | später für dichtebasierte Widerstandsterme; v1 nutzt `CelestialBody.seaLevelDensityKgM3` |
| MissionPlanning | Project (`ProjectModuleConfiguration`) | `MissionPlan` als Codable-JSON pro Modul-Slot |
| MissionPlanning | Report/Companion (`ComputeEventBus`, `ProjectTimeline`) | Analyse-Ergebnis als Event/Report-Karte |
| MissionPlanning | UI-Modul `MissionPlanningModule` (beta) | View liest/schreibt `MissionPlanningSettings`; `MissionIssue.message` wird noch englisch angezeigt |

## 6 · Referenzfälle (implementiert als Unit-Tests)

| Fall | Referenz | Toleranz | Test |
|---|---|---|---|
| Tsiolkovsky: m0/mf = e → Δv = ve; 120 t → 30 t, ve = 4412,99 m/s → 6117,7 m/s | Raketengleichung | 1e-9 / 1e-6 relativ | `MissionPlanningModelTests.testTsiolkovskyIsExact` |
| Kreisbahn LEO 200 km, Erde | v = √(µ/r) = 7784 m/s | 1 m/s | `…testCircularSpeedAndRotationAssist` |
| Rotationsbonus Äquator / KSC | 465,10 / 408,3 m/s | 0,05 / 0,5 m/s | `…testCircularSpeedAndRotationAssist` |
| Hohmann LEO 200 km → GEO | ≈ 2,455 + 1,477 = 3,932 km/s (publiziert ≈ 3,9) | 30/30/60 m/s | `…testHohmannLeoToGeo` |
| Abflug C3 = −0,7 km²/s² (Mond) aus 200-km-Parkbahn | Apollo TLI ≈ 3,19 km/s | 20 m/s | `…testDepartureWithLunarC3` |
| Abflug C3 = 11,6 km²/s² (Mars-Fenster) | ≈ 3,74 km/s | 30 m/s | `…testDepartureWithLunarC3` |
| Zweistufige LEO-Mission (9×Raptor 3 + 2×RS-25, 20 t Payload ab KSC) | Massenkaskade, Δv-Summe, erforderliches Δv im Band 7,8–10 km/s, feasible | exakt/relativ | `…testTwoStagePlanMassChainAndDeltaV` |
| Interplanetares Ziel (Mond, C3 −0,7) | ideales Δv = Parkbahn + Abflug − Assist | 25 m/s | `…testInterplanetaryTargetUsesParkingOrbitAndC3` |
| Ungültige Eingaben (leere Stufen, negative Payload, Breite 95°, Apoapsis < Periapsis, C3 < −2µ/r, Strukturverhältnis < 8 %, Δv-Manko, unbekannter Körper) | klare Meldungen | — | `…testValidationGivesClearMessages` |
| JSON-Round-trip `MissionPlan` | Codable | exact | `…testPlanRoundTripsThroughJSON` |
| Dreistufiger Plan, eigener Startplatz (Andøya, Azimut 0°), eigenes Triebwerk | Assist = 0, Massenkaskade, Startplatz aufgelöst | 1e-9 | `MissionPlanningPersistenceTests.testCustomSiteResolvesAndThreeStagePlanIsAnalysed` |
| Speichern → Projektwechsel → Öffnen | Settings identisch, Neuberechnung liefert identische `MissionAnalysis`; mehr Payload → weniger Δv | exakt | `…testPlansSurviveSaveSwitchAndOpen` |
| Leeres/teilweises JSON, aktiver Index außerhalb | Defaults, Clamp | — | `…testTolerantDecodingAndActiveIndexClamp` |

## 7 · Offene Punkte

- UI ist eine Seite ohne Step-Flow; Sichtprüfung in der laufenden App und
  UI-Test stehen aus. `MissionIssue.message` ist noch nicht lokalisiert.
- Direkte Übernahme eines Triebwerks aus dem Propulsion-Modul (Button) fehlt;
  eigene Triebwerke entstehen über „Als eigenes Triebwerk speichern“.
- Dekodierfehler der Missionsdaten werden still verworfen (`try?`), danach
  überschreibt der nächste Autosave sie mit dem Standard.
- dichte-/höhenabhängiger Widerstand über `StandardAtmosphere` statt Konstante.
- Missionsereignisse (Stufentrennung) auf der `ProjectTimeline`.
