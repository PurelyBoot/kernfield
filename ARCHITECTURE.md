# Kernfield Architecture

Living architecture document. Product direction lives in `Project_Vision.md`
(kept next to the repository). Status: October 2026, schema version 4.

## Goal

Kernfield is a modular, open-source engineering workbench for macOS: import or
sketch geometry, define an analysis, run it on a managed Linux toolchain or on
the Mac itself, inspect results and keep enough provenance to reproduce them.
OpenFOAM and CalculiX are solver backends, not architectural centres.

## Layers

```mermaid
flowchart TB
  UI["Workbench UI · @MainActor WorkbenchModel"]
  L10n["Localization · Localizable.xcstrings (EN source, DE)"]
  Project["Project bundle · project.json · schema v4"]
  Geometry["Geometry · STL / STEP / G-code import · CAD studio"]
  Provenance["Provenance · geometry fingerprint · case inputs"]
  Modules["Module registry · maturity stable / beta / alpha"]
  CFD["CFD · OpenFOAM 13 (stable)"]
  FEM["FEM · CalculiX (stable)"]
  Local["On-Mac modules (beta) · Thermal · Topo-Opt · Rocket · Formula Student · Gears"]
  Optimization["Optimization · CAD parameters → CFD + FEM → Pareto front"]
  UserModules["Script modules · .kfmodule · gallery"]
  Events["ComputeEventBus · timeline · push · report"]
  Companion["Phone companion · Tailscale web page"]
  Validation["ValidationCatalog · reference cases"]
  Workspace["Case workspace · local work folder + archive"]
  Compute["Compute backend"]
  Backends["Colima · Docker Desktop · Multipass · Mock"]

  UI --> L10n
  UI --> Project
  UI --> Modules
  Project --> Geometry
  Project --> Provenance
  Modules --> CFD
  Modules --> FEM
  Modules --> Local
  CFD --> Workspace
  FEM --> Workspace
  Workspace --> Compute
  Compute --> Backends
  FEM --> Local
  Modules --> Optimization
  Modules --> UserModules
  Optimization --> CFD
  Optimization --> FEM
  Optimization --> Geometry
  CFD --> Events
  FEM --> Events
  Optimization --> Events
  UserModules --> Events
  Events --> Companion
  Validation --> CFD
  Validation --> FEM
```

| Layer | Responsibility | Key types |
|-------|----------------|-----------|
| UI | Window shell: `NavigationSplitView` with a native source-list sidebar grouped by workflow stage (Project · Model · Simulate · Optimize · Applications · My Modules, `SidebarGroup`), load rings (`ResourceRings`: CPU blue, VM memory orange, Mac memory purple) and one compute row in the sidebar footer with a detail popover (`ComputeStatusStyle` holds the one wording/colour per compute state), a three-item toolbar (Run, Report, Search ⌘K) and a one-line status bar. Menus carry the full command set: File (New, Open, Open Recent, Save — asks for a location while untitled, Show in Finder ⌥⌘R, Import Geometry ⇧⌘I, Export Report), Go (every destination in sidebar order, ⌘1 … ⌘9), Compute (Run current module, Start/Stop, Refresh), CAD (Open CAD Studio ⇧⌘C; Create Sketch ⇧⌘K, Sketch on XY/XZ/YZ, Measure ⌥⌘M, Cancel ⌘. while the studio is open). Keyboard focus: clicking empty detail space ends text editing through a background tap target, so clicks into text fields keep focus; CAD sketch tool shortcuts use Control-Shift (⌃⇧L/R/C/A/D/F/⌫) so plain letter/Delete keys stay available for name fields (`KeyboardShortcutUITests`). Project overview: header, workflow strip (Model → Simulate → Optimize with what each holds), case list (paths and hashes in the context menu), report, timeline. Every GroupBox in the detail area uses `KernfieldGroupBoxStyle` (headline label, hairline container; nested boxes drop the container). Design rules in `PRODUCT.md` / `DESIGN.md`. All UI state on the main actor | `WorkbenchModel`, `WorkbenchRootView`, `UI/WorkbenchSidebar.swift`, `ProjectOverviewView`, `SettingsView` |
| Localization | English source strings, German catalog, in-app language switch | `KernfieldLanguage`, `L()`, `Localizable.xcstrings` |
| Project | Portable `.kernfield` bundle, schema migration, recent projects; MissionPlanning and AeroVariants persistence via `WorkbenchProjectSettings` | `EngineeringProject`, `ProjectStore`, `ProjectBackups.swift`, `SimulationRun`, `ProjectModuleConfiguration`, `WorkbenchProjectSettings` |
| Geometry | STL analysis, STEP assembly tree with part selection and mirror plane before tessellation (OpenCASCADE), STEP tessellation via Gmsh/OpenCASCADE, G-code/BGCode reconstruction, voxel sidecars, parametric CAD document | `GeometryImportService`, `GmshSTEPConverter`, `GCodeToolpathReconstructor`, `VoxelSolidStore`, `CADPartDocument`; CAD studio fixes: sketch plane offset in 3D preview (`CADSceneView`), pan gesture held until release (`CADStudioView`), origin snap, keyboard shortcuts (⌃⇧⌫ for sketch delete) |
| Provenance | Geometry identity, per-geometry drafts, prepared and solved inputs | `GeometryFingerprint`, `AnalysisRecord`, `WorkbenchAnalysisState` |
| Modules | Registered tools with title, maturity and root view; solver adapters | `WorkbenchModule`, `ModuleMaturity`, `ModuleRegistry`, `SolverAdapter` |
| Case workspace | Keeps active solver cases on local disk, archives verified copies | `ManagedCaseWorkspace`, `CaseDirectoryAllocator` |
| Compute | Environment lifecycle, tool checks, command execution, path mapping, sizing; stops the VM on quit | `ComputeBackend`, `DockerComputeBackend`, `MultipassComputeBackend`, `ComputeResourcePlan`, `KernfieldToolchainManager` |
| Events | Long-running work announces results once; listeners stay decoupled | `ComputeEvent`, `ComputeEventBus`, `ProjectTimeline` |
| Companion | Opt-in web page over Tailscale (token, BSD sockets), push via ntfy, HTML/PDF report | `CompanionController`, `CompanionHTTPServer`, `CompanionReport` |
| Validation | Reference cases per module; end-to-end cases run the real solvers in separate case folders and report their stages to `ValidationRun` (steps, live message, intermediate values, residuals; stop). Results persist in `Application Support/Kernfield/reference-cases.json`. Own window with explanation, steps and tolerance scale | `ValidationCase`, `ValidationCatalog`, `ValidationRun`, `ValidationOutcomeStore`, `ValidationGuide`, `ValidationWindow`, `CFDValidationCases`, `FEMValidationCases` |
| Studies | Unattended sequences of ordinary cases: CFD parameter/mesh studies, queue, multi-objective optimisation | `CFDStudy`, `CFDMeshIndependence`, `OptimizationStudy`, `OptimizationGeometry` |
| Extensibility | Script modules from `module.json` (form, runner, results), trust bound to the manifest hash; sharing as `.kfmodule.zip` and a gallery index with SHA-256 check | `ScriptModuleManifest`, `ScriptModuleRunner`, `ScriptModule` |
| Airfoils | Profile families, bundled coordinates, panel method, wing loft; sketch parameters drive them | `Project/Geometry/Airfoils/`, `CADAirfoilDesigner` |
| Editing | Snapshot undo/redo of module inputs, ⌘K command registry | `UI/CommandPalette*` |
| Case workflow UI | Shared step-by-step layout for solver modules: status-aware step bar (pending / done / warning / blocked), preview pinned above every step, per-step input checklist, uniform back/continue footer, direction-aware page transitions (fade only with Reduce Motion). Modules supply the step enum, checks and preview content. Used by FEM, Thermal, Topology optimisation, Generative design, Propulsion, Gear sizing, Formula Student, Optimization and user modules; each page renders from the step it is given so outgoing pages stay intact during the transition. CFD still uses its own `CFDStepPreviewPanel` and `WorkflowStepStrip`, which shares the step bar look (`StepBarLayout`, `StepBarItem`); its step marks come from `cfdStepStatus` (the former preview progress chips) and its footer (`CFDStepFooter`) renders `CaseStepFooter`. Back/continue lives only in the scaffold footer: module pages carry no own navigation buttons. Step bars never scroll: when the full bar does not fit, unselected steps collapse to their number; only the current step is filled, completed steps show a check ring. The level is switched with the traffic light in the window toolbar (`ExperienceLevelToolbarButton`: a click steps green basic → yellow advanced → red expert, its menu picks one directly; also in Settings). Basic experience level (`WorkbenchExperienceLevel.usesSimpleChoices`): large described choice buttons (`CaseChoiceGrid`, `CaseActionTile`, `CaseSimpleModeNote`, a plain hint) replace detail fields; presets write the regular settings, so advanced values and saved cases stay untouched (FEM: `FEMSimpleMaterialChoice`, `FEMMeshFineness`, `FEMGravityChoice`; other modules: `ModuleSimpleModeChoices`). Step checks: a step that has not run yet is pending (neutral), never a warning; a check belongs only to the step whose inputs it judges (Rocket's cycle step does not repeat engine-input warnings). Launch summary: modules pass `checks`, `launchStep` and `launchSummary` to the scaffold; the launch step then opens with `CaseLaunchSummaryCard` – readiness headline, every failed/doubtful check of the earlier steps (`CaseLaunchReadiness`, each check id once, in workflow order) and the key facts of the case. Clicking an entry jumps to its step, scrolls to the input tagged with `caseInputAnchor(_:)` (anchor = `CaseStepCheck.focus ?? id`) and briefly outlines it; `app.*` anchors (`CaseExternalInput`) open Geometry, Materials or FEM instead. Used by FEM (Solve), Thermal, Topology optimisation, Generative design, Optimization, user modules (Run), Propulsion (Jet) and Formula Student (Simulations); Gear sizing computes live and has no launch step. | `UI/CaseWorkflow.swift` (`CaseWorkflowScaffold`, `CaseWorkflowStepBar`, `CaseWorkflowPreviewPanel`, `CaseStepChecklist`, `CaseStepFooter`, `CaseChoiceGrid`, `CaseLaunchReadiness`, `CaseLaunchSummaryCard`), `Modules/Core/ModuleSimpleModeChoices.swift` |
| Onboarding | Introduction, guided tutorials with sample geometry; steps with a result show it and wait for Next | `TutorialCatalog`, `TutorialSample`, `TutorialPanel` |
| OpenFOAM tutorials | Copies of the installed Allrun cases. `OpenFOAMTutorialProgress` reads steps, state, simulated time and field extremes from the logs alone; a fatal error in any program counts as failure, whatever exit code Allrun returns. Every run starts from a clean case (Allrun skips programs whose log exists) in its own session (`setsid`), which Stop ends. State lives in the model, not the page | `OpenFOAMTutorialSession`, `OpenFOAMTutorialProgress`, `OpenFOAMTutorialCases`, `OpenFOAMProgramGuide` |

## Modules and maturity

Every module declares a `ModuleMaturity`, shown as a badge in the sidebar and
project overview. New modules default to `alpha`.

| Module | Maturity | Runs on | Current capability | Important boundary |
|--------|----------|---------|--------------------|--------------------|
| CFD | stable | Linux env (OpenFOAM 13) | Unified workflow case type → geometry/domain → setup (fluid/physics, boundaries, mesh, numerics, reference values) → case (effective-settings summary + validation) → mesh → run → results, with a preview pinned above every step (`CFDStepPreviewPanel`: 3D model + domain or channel sketch, progress chips, and on the Mesh step the selected mesh section with its picker). Case types: external aero (blockMesh → snappyHexMesh → simpleFoam/pimpleFoam/icoFoam; Laminar, kOmegaSST, kEpsilon, SpalartAllmaras with their start fields) the freely defined box channel (mm size, cells, per-face BCs via interactive wall selection → blockMesh + icoFoam; `BoxChannelView`, SceneKit preview `BoxChannel3DPreview` with orbit/zoom/pan, all six faces clickable (Option-click = face behind), optional cell grid, velocity arrows, corner axis triad `PreviewAxisTriadView`; one scrollable editor sheet with kind tiles hosted by `CFDStepPreviewPanel` via `cfdBoxChannelEditorPresented`; draft/geometry logic in `BoxChannelEditing.swift`: `CFDBoxBoundaryDraft` applies one boundary to several faces with per-face normal inlet/outlet speed and validates every selected face, `CFDBoxSceneGeometry` builds face quads and thinned grid lines), and the geometry-free 2D Couette-Poiseuille channel (blockMesh X×Y×1 with empty faces → icoFoam → u(y) against the analytical profile); cell-quality check, mesh section view, continue runs, live run monitor on the Run step (`SolverRunMonitorView` / `SolverRunMonitor`: force coefficients from `postProcessing/forceCoeffs*` read by header column names, compute seconds per step from `ExecutionTime` in `log.<solver>`, Courant/NaN/FATAL checks, two stacked panels on one shared time axis and a heuristic trend verdict — settled / approaching / drifting / instability / inconsistent / insufficient data; polled every 2 s while running, also on the channel without forces), force coefficients (time-averaged when transient) with optional evaluation blending (`CFDEvaluationBlend.swift`: weighted mean of last value, Δt-weighted second-half mean and trailing 10 % mean of the same Cd/Cl; rejects mixed quantity/unit/reference, shows raw values, normalised weights, contributions and spread; weights finite ≥ 0, weight-0 methods never enter value or spread, missing estimates (empty history/averaging window) are omitted and the rest renormalised, duplicates rejected, result clamped to the weighted range and independent of input order; display only via `CFDEvaluationBlendView` on Run and Results with weight presets and blended Cd/Cl summary rows, `CFDAnalysisSettings.evaluationBlend`), selectable background mesh topology for external flow (`CFDMeshTopology.swift`: Cartesian single block, H-grid with blocks split at the body box and ≤ 4× graded far field, C-grid with half-circle inlet arcs and rectangular wake extruded along the span — free stream only; UI via `CFDMeshTopologyPickerView` / Basic tiles + schematic on Setup and Mesh, validation and block/cell summary; `CFDBlockMeshLayout.validationErrors()` checks block volumes, shared-edge cell counts and patch coverage before the case is written; snappyHexMesh still snaps the body), surface / streamline / midplane / vortex / Cp-section views, parameter and mesh-independence studies, reference cases (cube, sphere) Also: internal flow (`CFDInternalFlow.swift`), rotating and porous zones (`CFDFlowZones.swift`), y⁺ (`CFDWallResolution.swift`), aero map (`CFDAeroMap.swift`) | Internal (pipe) flow is shown as “in preparation” (openings stored, no inlet/outlet patches written); compressible, inviscid and heat-source solvers not offered; one wall patch per case. With a ground, the floor is raised by one finest surface cell into a body resting on it (`CaseBuilder.groundContactDomain`), so the contact is a clean cut instead of a coplanar face; the body loses that sliver below the floor. Channel case path is saved in `project.analyses` (`cfd.channel`) and restored on project open when the folder still exists (also resolved by name under the managed work/archive roots); missing folders show a clear reconnect hint. `kernfield-channel.json` stores the case settings snapshot. User-defined box channel (`BoxChannelCase.swift`, `CFDAnalysisSettings.boxChannel`): size in mm and cells per axis, one boundary per face (inlet, outlet, fixed/moving wall, slip, empty) with fixed value / zero gradient / fixed gradient for U and p (pressure in Pa, gradients along the outward normal, written as p/ρ), multi-face edit via `setBoundary(_:for:)`; validation rejects over-/under-constrained openings, inflow pointing outward, non-tangential wall speeds, unpaired empty faces and unbalanced closed boxes before export (blockMesh + icoFoam, `pRefCell` when no face fixes p, snapshot `kernfield-box-channel.json`). |
| FEM | stable | Mac (voxel hex mesh) + Linux env (Gmsh tetrahedra, ccx) | Case workflow geometry → loads & supports → analysis & material → mesh → solve → results on `CaseWorkflowScaffold` (`FEMCaseStep`, `FEMCaseWorkflowContext`); the first three steps refine the model-wide `FEMWorkbenchStep.setup`; the part with picked loads (face picking happens in the pinned preview) or the deformed result stays visible above every step. Linear static CalculiX, voxel-first meshing, face loads, point loads, moments, supports, load cases/combinations, CFD wall pressure as nodal loads, FRD results, hotspots, validation checklist; modal analysis (`*FREQUENCY`, eigenfrequencies, animated mode shapes, rigid-body modes excluded for free parts); stress-life fatigue (Shigley S-N curve, Goodman/Gerber, Miner over load blocks); reference cases in docs/VALIDATION.md Also: NLGEOM, plasticity, `*BUCKLE`, orthotropic stiffness (`FEMNonlinearSettings.swift`); since 1.13 conforming tetrahedra, contact, press fits, bolts, bearings, rotation, temperature, rainflow, stress paths, adaptive mesh and mesh study (see "FEM on tetrahedra") | Transient dynamics is stored, not solved. Bolts are axial springs; contact only between solids of one STEP. Modal: no prestress, no damping, mass-normalised shapes without physical amplitude. Fatigue uses the von Mises equivalent stress scaled from one static load case (no multiaxial/critical-plane method, no notch sensitivity); missing σ_W is estimated from Rm. Voxel mesh (C3D8): curved and slanted faces are stair-stepped, so peak stresses at notches, holes and fillets are not reliable and need a convergence check; walls thinner than one cell are one cell thick. "Fixed normal" supports fix all DOF. Point loads, world-axis face loads and legacy moments are spread equally over the picked nodes; loads in a local coordinate system and new moments are area-weighted (distributed) or rigidly coupled (`*RIGID BODY`, face cannot deform). Results are historical when geometry, material or settings differ. |
| Thermal | stable | Mac; 3D field also Linux env (ccx) | Steady and transient lumped conductance networks; 3D heat conduction with CalculiX on the FEM voxel mesh (steady and transient `*HEAT TRANSFER`, DC3D8) with fixed temperature, heat flux, convection (`*FILM`) and volumetric source; optional coupled thermal stress (C3D8); temperature field in the 3D viewer with time slider, min/max, CSV export | No conjugate heat transfer with CFD, no radiation, no contact resistance between parts, temperature-independent material data. Voxel faces are stair-stepped, so local gradients at curved faces carry a cell-size error. Thermal-stress clamps fix all DOF. |
| Topo-Opt | beta | Mac | Default: bionic compliance optimisation on the voxel solver with FEM loads and supports, optional local volume limit (`TopologyBionicOptimizer`), repeated with more volume above the allowable stress; every ticked load case solved on its own, optional mirror plane. Alternative: Stress-guided voxel material removal (freeform, triangular, circular lattice), preserve faces, run history and comparison, smoothed STL/STEP (faceted B-rep) export, send to CAD and back to FEM | Heuristic peeling on the original stress field, not SIMP/compliance optimisation: stresses are not re-solved during removal, so the proposal must be meshed and solved again. Resolution is the FEM voxel size; smoothing keeps volume to about 2 % and preserved faces exact, but rounds other sharp edges. Fix: protective radius on non-cubic voxels |
| Rocket | beta | Mac | Ideal 1D performance (frozen γ/c*), Rao-style nozzle contours with reference engines, parameter sweeps, thrust over burn time and altitude (US Std. Atmosphere 1976), nozzle-variant comparison with Summerfield separation warning, CSV/OpenSCAD/STL export; transient 2D axisymmetric jet (`RocketJetEulerSolver`: MUSCL + HLLC + SSP-RK2) coupled to a chamber/nozzle grid, open far-field boundaries with a p∞ pressure outlet, optional laminar Navier–Stokes or LES (Smagorinsky/WALE), convergence check, MP4 export. All inputs saved with the project. | Engineering estimate: no thermochemistry (O/F does not change γ/c*), no combustion dynamics (burn shape is a chosen profile), no nozzle losses; separation is flagged, not modelled. The jet is 2D axisymmetric with one ideal gas and tracers instead of chemistry; walls are staircase slip walls, so there is no boundary layer; LES in 2D cannot reproduce 3D turbulence. |
| Formula Student | beta | Mac | EV point-mass lap simulation for Acceleration/Skidpad/Autocross/Endurance, parameter sweeps, PDF reports, torque-curve digitizer, load-collective import | Generic TV/TC/regen models with neutral defaults; team data is imported locally and never bundled. |
| Suspension | alpha | Mac | Double wishbone (`SuspensionSolver`): marching kinematics, quasi-static wheel loads, joint forces from an 8×8 equilibrium (wishbones as hinged bodies), FEM load cases for the upright | Rigid links, design position, no compliance, no rocker; friction shared by wheel load. |
| Laminate | alpha | Mac | Classical laminate theory (`LaminateSolver`): ABD, engineering constants, ply stresses, Tsai-Wu and maximum stress, smeared orthotropic `EngineeringMaterial` | No transverse shear, no shells; smearing loses the ply order. Ply data are typical values. |
| Gears | beta | Mac | Spur, planetary and compound planetary pre-sizing search; contact ratio and ISO 6336 tooth-root and flank safety per mesh (root stress uses weaker tooth of pair, helix factor Y_β caps β at 30°) | x = 0 standard gearing only; K_V = K_Hβ = K_Hα = 1; internal-gear interference, backlash and bearings still need KISSsoft; no life factors Z_NT/Y_NT |
| Results | beta | Mac | Compares finished CFD and FEM cases: linked cameras, common colour scale, differences, sections, iso-surfaces, probes, lines, loss field, chart export | Reads exported volumes; a CFD case without one shows its body only |
| Optimization | beta | Mac + Linux env | Grid / Latin-hypercube designs over CAD parameters; mass from the B-rep volume, CFD and FEM per design; constraints; Pareto front; apply a design to CAD | FEM faces re-found only for planar faces; not yet run end-to-end with the solvers. |
| Generative design | beta | Mac (own voxel FE solver); CalculiX check | SIMP compliance optimisation (top88-equivalent) with manufacturing filters: 3-axis (no undercuts, cutter radius → editable sketch+extrude feature tree), 5-axis (accessibility cone, no voids), SLM (overhang, escape holes, min wall, gyroid infill) | 5-axis surfaces are faceted, no holder collision check; CalculiX check unverified. |
| Mission planning | beta | Mac | Multi-stage ideal Δv budget (Tsiolkovsky per stage, rotation assist, vertical-phase gravity loss, constant-q drag) to circular, elliptical or C3 departure targets; several plans per project, own launch sites and engines; persisted as `MissionPlanningSettings` under `mission.planning`; UI with "From Rocket" button to create plans from reference engines; localized validation messages in DE/EN via `Localizable.xcstrings`; registered in WorkbenchModel sidebar under Applications | No trajectory integration; validation messages shown in app language; model and persistence covered by unit tests, UI not yet checked by hand in the running app |
| Aero variants | beta | Mac | Material add/remove variants (box/cylinder) with mass/volume bookkeeping; variant STL via voxel mask (`AeroVariantGeometry`); CFD case + Optimization handoff (`AeroVariantPipeline` → `CaseBuilder` / `OptimizationStudy`); Pipeline: Variante → STL → CFD-Fall → Ergebnisse → Optimierung; UI with VoiceOver accessibility, registered in WorkbenchModel sidebar under Optimize; project persistence via `WorkbenchProjectSettings` | Stair-stepped at the voxel size (CFD screening only); solver run needs local OpenFOAM; Accessibility IDs/Labels for study, variants, edits, actions |
| CAD studio (in Geometry) | beta | Mac (Gmsh OCC) | Sketches (lines, rectangles, circles, arcs, splines, NACA) with PlaneGCS constraints and auto-constraints, profile detection, parameters with formulas, extrude/revolve/press-pull/shell/mirror/pattern/fillet/chamfer, sketches on faces, section view, assemblies with rigid/revolute/slider joints and interference check, B-rep via Gmsh's OpenCASCADE API, STEP AP214/AP242 import/export + STL | Not a full CAD system by design (see vision). Every change rebuilds the whole feature history; edge/face references are matched geometrically and can be lost after large changes (reported, not guessed). No drawings, no sheet metal, no variable-radius fillets; STEP exports geometry only (no colours, PMI or assembly structure). Presented edge to edge inside Geometry (no extra header, frame or badge); ribbon groups are neutral with sentence-case captions. |

## Project bundle and provenance

A project is a directory `Name.kernfield` containing `project.json`,
`geometry/` and optional `exports/`, `backups/`, `previous.json` and
`recovery.json`.

- **Backups** (`ProjectBackups.swift`, `WorkbenchModel+Backups`): a restore
  point with the saved manifest and, on volumes that can clone files, the
  `geometry/` folder. Taken before a schema upgrade, removing or separating
  geometry, applying a STEP re-tessellation, restoring a checkpoint and
  restoring another backup; if the backup fails, the change does not happen.
  The newest 10 stay. Restoring keeps runs recorded since then.
  `previous.json` is only the manifest before the last save.
- **Large projects**: `project.json` is written without indentation. Number lists
  (picked triangles) decode as one `ProjectJSONValue.numbers`, and
  `ModuleConfigurationCache` encodes module settings only after a change.
- **Recovery**: every 30 s while idle, unsaved changes go to `recovery.json`,
  encoded in the background and dropped if a save came in between;
  the next opening offers to restore them. Runs still marked as running are
  shown as interrupted.
- **Run history** (`SimulationRun`, `WorkbenchModel+RunHistory`): each run keeps
  settings, geometry hash, solver version from the log, compute plan and
  dictionaries. `assessFlow` and the FEM assessment fill `ResultCheck`s, which
  carry a language-independent `kind`. `SimulationRunReport.swift` derives the
  overall rating and next steps; `WorkbenchModel+FollowUp` prepares them only
  while geometry and inputs still match the run, and never starts a solver.
  Model validity compares Reynolds and Mach number with the chosen model.
- **Diagnosis** (`Compute/RunDiagnosis.swift`): one list of message patterns
  → cause → remedy, for failed runs and the toolchain alert. The message is
  judged before the log, and only the last 80 log lines count.
- **Estimates** (`RunEstimate`): RAM and disk from cell or element count,
  order of magnitude only.

- Removing a geometry also moves its files to the Trash
  (`GeometryFileCleanup`, called by `WorkbenchModel.removeGeometryReference`
  after the project is saved): work mesh, `.faces.json`, STEP master, voxel
  solid and G-code copy. Files outside `geometry/` and files that another
  geometry or an imported CAD body (`CADFeature.sourcePath`) still uses stay,
  so a STEP master goes with its last work mesh. Solver cases and analysis
  records are kept for provenance.
- The manifest has a schema version (currently 5) and preserves configurations
  from modules that this version does not understand.
- STEP import is a background job (`WorkbenchModel+STEPImport`,
  `STEPImportJobState`): coarse preview (`STEPTessellationOptions.importPreview`,
  element size = bounding-box diagonal of the solids / 60, because
  `General.MinX…` can stay at ±1e100 for vehicle assemblies) → scale/quality
  sheet → work mesh, each step cancellable through `STEPImportCancellation`,
  which terminates the attached Gmsh process. `GmshSTEPConverter` polls the
  process every 0.1 s: cancel, time limit (`STEPImportLimits.tessellationTimeout`,
  10 min + 4 s/MB), memory limit (physical footprint via `proc_pid_rusage`,
  60 % of RAM) and progress parsed from the growing `-v 4` log
  (`GmshLogProgressMonitor`: label lines = parts read, `[ x%] Meshing curve /
  surface`). The .geo skips XDE labels (`Geometry.OCCImportLabels = 0`; a
  400 MB vehicle STEP reads in ~3 min instead of more than 12) and saves a
  binary STL; Gmsh stays single-threaded (its parallel 2D mesher crashed with
  SIGSEGV on damaged faces of that assembly; a crash is reported as
  `GmshSTEPConverterError.crashed` with the number of damaged faces). From
  100 MB (`STEPImportLimits.largeAssemblyBytes`) `OCCSTEPTessellator` takes
  over when Homebrew's OpenCASCADE `DRAWEXE` exists (installed with Gmsh):
  a generated Tcl script (`kernfield-occ-<UUID>.tcl`, `KERNFIELD_PHASE`
  markers for progress, stdin `/dev/null` so a Tcl error cannot hang batch
  mode) reads the STEP, applies the unit scale (`tscale`), meshes with
  `incmesh -parallel` (preview 4 mm / 30°, presets: linear deflection =
  max edge / 5, angle = 360° / elements per 2π) and writes a binary STL; faces
  OCC cannot triangulate are skipped instead of crashing. Same vehicle: 95 s and
  4.6 M triangles for the preview, 103 s and 15.5 M triangles at Medium, ~9 GB
  peak; Gmsh single-threaded needed more than 16 min for the coarse preview.
  Fused bodies and the CAD-face catalog still need Gmsh. The orphan cleanup
  at launch/quit (`KernfieldOrphanProcessCleanup`) also covers
  `DRAWEXE … kernfield-occ-*.tcl`, and stops only matching jobs whose parent is
  gone (ppid 1 via `proc_pidinfo`); before, every launch `pkill`ed the running
  STEP jobs of any other Kernfield instance or parallel test host. From 100 MB the topology `.msh`
  and face catalog are skipped (also above 2.5 M triangles);
  work meshes above 40 M triangles are refused (`GeometryImportError.meshTooLarge`).
- STEP part selection before tessellation (`STEPAssemblyStructure.swift`,
  `UI/STEPAssemblySelectionPanel.swift`): when `DRAWEXE` exists, the import
  preview is a structure pass (`OCCSTEPTessellator.readStructure`): XDE
  `ReadStep`, then a depth-first walk over the label tree (`XLabelInfo`
  Assembly/Component, `Children`, `XGetReferredShape`) in step with
  `explode` of the located shapes, writing `structure.tsv` (`A|P path name`).
  A second pass meshes every part for its own size (1/300 of its diagonal,
  20°, never finer than 1/4000 of the assembly) and writes one STL per part;
  the assembly size comes only from finite part boxes, because a
  construction plane or axis in the file makes `bounding` report ±1e100
  (in 1.10.8 that turned every part into a minimal-triangulation blob).
  Swift merges the parts into the preview STL in tree order. Paths such as
  `1.3.2` identify instances and are stable between OpenCASCADE reads. The
  sheet shows the tree (check box = include, search, "Parent") and the STEP
  itself in `UI/STEPAssemblySceneView.swift`: one SceneKit node per part
  (`STEPPartDisplayMesh` welds the part's triangles and gives smooth
  normals with a 35° crease), coloured by main sub-assembly, built once in
  the background (≈0.2 s for 7 M triangles in a release build). Leaving a
  part out only hides its node; a mirrored part is a second node with the
  same geometry and a mirror transform; a click hit-tests the node. No STL
  is rewritten and nothing is decimated. Also: a mirror plane (YZ/XZ/XY at
  a position in mm after scale) and a name-based suggestion of helper
  bodies (`helperBodyNamePatterns`, applied when the sheet opens and
  undoable: envelopes, clearances, rule templates, `BAURAUM`, a manikin's
  `PERIPHERAL` vision field and `REACH_ENV`, welding jigs, dummy wheels,
  suspension skeletons). Cancelling the sheet removes the master copy the
  import made. `STEPAssemblySelection`
  (excluded / mirrored paths, plane in file units) goes into the work-mesh
  run: OCC path → `selectionReadingScript` walks the tree again, opens only
  ancestors of changed nodes, skips excluded ones, adds `tcopy` + `tmirror`
  copies and meshes the compound `kf_sel`; Gmsh path (CAD faces, fused
  bodies) → OCC first writes the selection as a temporary STEP
  (`writeSelectedSTEP`). The selection is stored on `GeometryReference`
  (`stepAssemblySelection`) so a re-tessellation keeps it. Without
  `DRAWEXE`, or if the structure pass fails, the old Gmsh preview without
  selection is used.
  A cancelled or failed preview removes the copied master again. Failures
  surface as an alert in Geometry; `GeometryPreviewView` parses STLs off the
  main thread, shows load errors in the view and draws meshes above 2 M
  triangles through `STLPreviewDecimator` (vertex clustering, display only;
  picks use the full mesh, highlights of a simplified mesh are an overlay).
- Geometry references have stable IDs. A STEP import keeps the STEP file as the
  master and an STL as the work mesh (`STEPImportLimits.requireCompleteSTEP`
  refuses files without an end marker before copying). `openPendingSTEPInCAD`
  and `editGeometryInCAD` (`WorkbenchModel+STEPEditing`) take a STEP into the CAD
  history instead: `STEPForCAD` copies it (selected parts only), caches it as
  `.brep` (reads about 10× faster on every edit) and adds one `importedBody` per
  solid (`parameters["solid"]`, `["scale"]`; above 250 solids one body).
  `meshCADPart` writes the edited part as STEP and reuses the import sheet. G-code imports add a voxel sidecar (see “Printed parts”). A new
  STEP work mesh also has a hash-bound `.faces.json` sidecar, generated from the
  same Gmsh surface mesh (the .geo meshes once and saves both files itself;
  a second `-2 -o` pass would re-triangulate the STL and break the map). A
  face whose triangles cannot all be matched is left out of the map on its own.
  FEM face picks use the original B-rep face when that sidecar is available
  (one click = one STEP face). Face picks collect: every click adds a face or
  removes it again, a floating bar in the viewport counts the selection and
  confirms it with ✓ (Return) or cancels with ✕ (Esc); "Select faces…" asks
  for the load type (force, pressure, moment, support, coordinate system)
  only after ✓, so one load acts on all selected faces. STL meshes
  and STEP meshes tessellated before the map existed fall back to triangle
  clustering with an adjustable edge angle (planar or curved). The FEM solve
  uses the STL projection of the selected faces; curved faces (cylinders,
  fillets) keep all their matched nodes instead of the planar outer-skin filter.
  `FEMCoordinateSystem` (Cartesian or cylindrical, fitted to a picked face by
  `FEMCylinderFit`) lets loads be given in local components and moments about
  a local axis; `CalculiXInpWriter` converts them to global nodal `*CLOAD`s
  (area-weighted via `FEMNodalLoadDistribution`) or writes `*RIGID BODY` with
  REF/ROT nodes and the moment on the ROT node's DOFs 1–3; comment lines in
  the deck state each resultant. Normal forces and pressures on a curved or
  multi-face selection have no single normal: each node gets its outward
  area vector Σ A·n̂ of the exterior element faces it shares
  (`FEMNodalLoadDistribution.areaVectors`), so pressure gives F_i = ∓p·a_i
  with the exact resultant; flat single faces keep the uniform split.
  Distributed moments subtract the area-weighted mean radial vector, so a
  face covering only part of a revolution (STEP half shells of a shaft seat)
  carries a pure couple (zero resultant, exact axial moment) instead of an
  extra net force of ≈ (2/π)·M/r. The moment sheet lists every axis of every
  coordinate system separately and can take its axis from one click on the
  part (`FEMPickedAxis`: fitted cylinder axis, or face normal through the
  centroid), stored as `axisOrigin` + vector on `FEMSurfaceMoment`.
  External CFD still has one body wall patch; CAD-face-specific OpenFOAM
  patches and native proprietary CAD readers are not implemented yet.
  New FEM cases defer voxelization until the Mesh step (`pendingVoxel` in the
  case manifest). FEM voxel grids allow up to `STLMeshPrep.femMaxCellsPerAxis`
  (1 200) cells per axis within a total budget of `femMaxGridCells` (40 M), so
  slender parts keep the requested size (a 149 mm shaft at 0.25 mm). The
  coarse/medium/fine presets (`FEMMeshFineness`) give 8/16/40 elements across
  the thinnest overall dimension, bounded by an element budget. STEP-based external CFD cases retain a copy of the exact
  master and chosen unit scale; the Mesh step re-tessellates that master at
  a resolution derived from the background cell size before surfaceFeatures
  and snappyHexMesh. The import-time STL remains the display/picking surface.
- CFD, FEM and Topo-Opt drafts are stored per geometry.
- An analysis records its module, case folder, geometry ID, SHA-256 source
  fingerprint, prepared inputs and solved inputs.
- Legacy cases without a geometry ID are restored only when the project has
  exactly one geometry. Kernfield never guesses a case from a similar folder
  name.
- A source mesh changed outside Kernfield must be re-imported.

### STEP surface in the 3D views

`STEPDisplaySurface` keeps a display-only surface next to the work mesh
(`<work mesh>.stepdisplay`: part offsets plus STL records). The import builds it
from the part-by-part preview (selection, mirror and unit scale applied).
Projects without it are tessellated once in the background by OpenCASCADE
(`prepareSTEPDisplaySurface`, only below 100 MB).
`GeometryPreviewView` shows the work mesh first and swaps the drawn geometry.
Picking, highlights and solvers stay on the work mesh. A surface whose bounds
differ from the work mesh by more than 1 % of the diagonal is ignored, so a
transformed or cut part never appears as the old STEP.

### Result views, loads and preserved faces

- `CalculiXResultsReader.meshData` hands the view only the surface nodes.
  `ResultsPreviewView` compares meshes and rebuilds only what changed;
  `FEMResultCache` keeps hotspots and part stresses until new results arrive.
  The views render on demand, not continuously.
- `FEMAnalysisSettings.loadMarkers` (`FEMLoadMarkers.swift`) is the one source of
  load arrows for FEM and Topo-Opt: up to 12 spread over a surface load, one for a
  point load (`applicationRadiusMillimetres`), an axis with a ring for a moment.
- `autoFixMinZ` clamps the lowest layer in addition to picked supports. The first
  fixed support switches it off; `FEMBaseClampNotice` reports older cases.
- `TopologySmoothSurface` moves surface points onto `TopologyPreservedFaces`
  (load, support and preserve faces, their edges and corners) and locks them before
  smoothing. A point whose move would fold the surface takes a weaker option, so
  holes finer than the voxel grid may stay approximate.

### STEP solids from meshes

`SmoothSolidExport` writes meshes as STEP (Topo-Opt export, generative design, Open in
CAD). `CADReadySurface` finds the flat faces. `PlateRepair` replaces plate outlines by
lines with tangent arcs and restores walls and bores as exact planes and cylinders.
`SmoothPatchBody` rasters the surface by dual contouring, `PatchLayout` lays an even quad
grid along the shape, `SmoothPatchAssembly` shapes it and removes folds and crossings.
Preserved faces do not pass through the raster at all: `TopologyPreservedFaces.shell()`
keeps the original triangles, `PreservedShell` reads the planes, cylinders and cones back
from them with their exact edges, and `ShellAttachment` ties the curved surface to those
edges. Tori, spheres and free-form faces have no such shape and stay part of the curved
surface, as do faces that were only partly preserved. The export is tried with the exact
faces first, then without them, then as facets.
Neighbouring patches merge into one face only where the joint is smooth; otherwise the
face would leave its edges and CAD programs refuse to cut.
`SmoothSTEPWriter` writes the B-rep. Several patch sizes are tried; without a clean body
it falls back to `FacetedBRepSTEPWriter`, which simplifies in steps until no faces
cross. That writer creates one `ADVANCED_FACE` per triangle with shared
`EDGE_CURVE`s, a `MANIFOLD_SOLID_BREP` per piece and `BREP_WITH_VOIDS` for cavities.
Open surfaces are refused. `STEPSolidExportTests` reads the files back.

Size: `GenerativeDesignDomain.withFittingGrid` builds a coarser grid from the part
instead of merging cells, and `TopologySmoothSurface` never leaves the occupied box of
the original domain. All exports are in millimetres; only 3MF and STEP name the unit.

### Printed parts

`WorkbenchModel+PrintImport` reads a `.bgcode` / `.gcode` in the background.
`PrintToolpathParser` keeps role, width, height and deposited volume of every move.
`PrintAlignment` finds the rotation and shift that lay the print onto the active part
(the print may be smaller than the design space); a poor fit keeps bed coordinates.
`GCodeToolpathReconstructor` fills a voxel grid snapped to the faces of the design, and
`PrintedFill` stores stiffness and density levels per cell in `VoxelSolid.printed`.
`PrintSetupTransfer` moves loads, supports and preserved faces to the new surface.
`PrintScale` compares the three edges of print and design and reduces or enlarges the
design before the search, so a model at half size keeps its loads and supports.

`PrintPathSource` names the print file of a work mesh; the position is stored beside it
(`<stl>.printpaths.json`) and searched again for older imports. `PrintPathMesh` builds one
closed bead per run of moves in printing order, so `PrintPathNode` shows any layer by
drawing fewer triangles. Previews get the source from the environment
(`printPathSource`) and share the beads through `PrintPathCache`.

`FEMPrintDetail` selects averaged cells or single lines. `lineResolved` then deposits the
same beads on a grid of line width × one or two layers; cells keep their plastic share as
stiffness, infill is not smeared and `PrintedFill.resolvesLines` stops any coarsening. The
part itself keeps its averaged cells for previews and optimizers. Large decks of this kind
use `ITERATIVE CHOLESKY`, because diagonal scaling hardly converges on them.

In FEM each level is an element body with a scaled material
(`CalculiXVoxelMesher`, `kernfield-print.json` in the case); the elements stay
connected. `CalculiXResultsReader` divides the smeared stress by the level, so results
and safety factors refer to the plastic. A larger element size merges cells
(`coarsenedPrint`), it never voxelizes the shell again. Optimizers use
`withoutPrintData`, i.e. a solid envelope.

### Mesh advice and outdated results

`CFDBodyResolution` derives the coarsest sensible background cell from the body
(1/10 of the streamwise length for thin bodies, 1/5 otherwise). An import only
replaces the untouched presets of 50 or 100 mm; a typed size stays and gets a
warning. It also flags Re 10⁴ to 3·10⁵ with a RANS model, where round bodies
separate laminar. Cases store the app version (`CaseMetadata.appVersion`,
`ComputeTimingEntry.appVersion`); without one they are from 1.10.10 or older,
and `OutdatedResultCheck` marks FEM results on Apple silicon, thin bodies in the
automatic tunnel and angle studies on STEP geometry.

### Pose of a body in CFD studies

Studies that move the body store a `CFDBodyPose` (`kernfield-pose.json`) in the
case. `prepareSTEPGeometryForMesh` tessellates the STEP master again and must end
with `CFDBodyPose.reapply`; without it the rotation is lost.

`CaseBuilder.createCase` applies the pose before it writes the dictionaries, so
rotating zones, porous zones and refinement boxes follow it. `CFDBodyPose.forPart`
gives a wheel (a rotating part that stands on the ground) the yaw only. The case
records keep the untouched origins, because a new tessellation is split with them;
`axisVector` holds the turned axis.

### Forces per assembly

- `CFDSurfaceLoads` (`CFDPartForces.swift`) reads the vehicle surface that
  foamToVTK wrote: cell values of `p` and, since 1.14, `wallShearStress`. The
  force on a face is `ρ·p·A − ρ·|A|·wallShearStress`; OpenFOAM's shear points
  against the drag.
- `CFDBodyParts` maps faces to parts by the nearest triangle (`TriangleTree`) of
  the STEP display surface (part names, format `KFSD0002`), else of connected
  bodies. Boxes come first. Grouping is evaluation only and never outdates a case.
- Axle loads use the moment about the ground, like the balance of the aero map.

### Mesh design

`CFDMeshDesign.swift`: `CFDRefinementBox` becomes a snappyHexMesh region (metres,
case axes), `CFDWallLayerSettings.design` sizes absolute layers from a flat-plate
friction estimate (total about 0.3 surface cells, with relaxed quality checks, else
snappyHexMesh drops most layers) and `correct` scales them with the measured y⁺, `CFDThinPart.find`
shoots rays through the material and clusters short hits.
`PreviewBoxLayer` draws the boxes and their handles in the geometry view.

### Heat transfer between flow and body

- A finished flow is the input; its mesh and forces are never touched. A second case in
  `<case>/heat` runs `foamMultiRun` with the regions `fluid` (mesh, `U`, turbulence and
  flux of the flow, `flow no`) and `solid` (own snappyHexMesh inside the same STL).
  Constant density makes the volume flux of the flow run a mass flux.
- `CFDHeatBody` turns the triangles outwards, finds one point in every piece of material and
  splits the wall of a duct from its dry outside at the rims of the openings.
  `CFDHeatCaseWriter` writes all files, `OpenFOAMHeatPipeline` meshes, checks the meshed
  volume against the STL, solves and exports, `CFDHeatResult` reads `kernfield-heat.json`.
- The two meshes meet at `mappedWall` patches (`intersection`) and need not match.
  Temperature and heat flux are coupled with `coupledTemperature`.
- A watcher ends the run once the mean body temperature and the heat flow stand still;
  residuals stay high because of the gradient limiters. The balance of both sides is shown.
- The Results module merges both volumes (`ResultsSource.Kind.heat`), so one section shows
  the temperature in fluid and material.

### Materials

- `MaterialProperty` lists every property once with unit and scale; editor, detail view, property
  map and selection are built from it. `MaterialValueRecord` adds kind (minimum, 5 % fractile,
  mean, measured, typical, estimated) and source. The active record equals the value in
  `EngineeringMaterial`, so modules read plain numbers.
- `MaterialState` holds what a delivery condition changes. `withStates` resolves it into a
  material with its own ID; modules need to know nothing about states. A state with another
  strength drops fatigue values and curves of its base.
- `WorkbenchModel.availableMaterials` = catalog + project + `MaterialLibrary` (collections in
  `Application Support/Kernfield/Materials/library.json`, exchange as `.kfmaterials`). On saving,
  the project copies the library materials it uses (`linkedMaterials`).
- `solverInputs` strips sources, states and prices, so they never mark a result as outdated.
- `TensileTest` evaluates machine exports (toe correction, modulus, Rp0.2, Rm, A),
  `TensileTestSeries` the scatter (EN 1990 annex D). `MaterialSelection` filters and ranks.

### Mesh quality

`OpenFOAMPolyMesh` reads `constant/polyMesh` (text or binary) on the Mac and calculates
skewness, non-orthogonality, aspect ratio and volume jumps per cell with the definitions of
checkMesh, which in OpenFOAM 13 cannot write them per cell.

### Results module

- `ResultsWorkspace` holds up to four `ResultsDataset`s. CFD comes from the volume
  foamToVTK writes, FEM from the `.frd`. Both become a `FieldVolume`: points, cells
  with up to eight corners, nodal fields.
- `FieldVolume` splits cells into tetrahedra at the lowest point number, so
  neighbours agree and contours have no cracks. It gives sections, iso-surfaces,
  probes, lines and gradients.
- A difference samples the first result at the points of the second; points outside
  it stay grey. Lost power is `−ρ·U·∇(p/ρ + ½U²)` integrated over the cells.
- `ResultsCameraLink` copies the camera between views. `PlotFigure` is the one source
  for the chart on screen and its SVG, PDF and CSV.

## Case workspace

Solver folders live outside the bundle:

- **Local work folder** (`~/Library/Application Support/Kernfield/temp@Kernfield`)
  is mounted into the Linux environment. New cases are allocated here with
  versioned names such as `bracket_fem_v001`; existing results are never
  overwritten.
- **Archive folder** (configurable, e.g. an external drive) holds completed
  cases. After viewing, on case switch and on quit, a case is copied there,
  verified byte by byte and only then removed locally. An unchanged staged case
  is recognised from file metadata first.
- **Viewing** reads archived cases in place. A case is copied back into the work
  folder only when a compute step (mesh, solve, VM-side preview) needs it
  (`stageCaseForCompute`), off the main thread.
- Result files (`.frd`, surface `.vtk`) are parsed off the main actor; a newer
  load request discards an older one.

## Compute

`ComputeBackend` exposes `refreshStatus`, `start`, `stop`, `exec` (with
timeout) and path mapping. Providers (`ComputeProvider`):

| Provider | Engine | Default on | Sizing |
|----------|--------|-----------|--------|
| Colima | Kernfield-owned Colima profile `kernfield`, Docker context `colima-kernfield`, VZ (virtiofs) on Apple silicon | Apple silicon | VM sized by Kernfield |
| Docker Desktop | Docker context `desktop-linux` | — | Docker Desktop's VM; container CPUs limited by Kernfield |
| Multipass | Ubuntu 22.04 VM `kernfield` (also runs on Apple silicon) | Intel Macs | VM sized by Kernfield |

All Docker-based providers run the same image `kernfield-compute:13-native`
(Ubuntu 22.04, OpenFOAM 13, Gmsh, CalculiX) in the host's native architecture —
OpenFOAM 13 packages exist for amd64 and arm64, so nothing runs under Rosetta.
It is built locally by `KernfieldToolchainManager` and marked with the label
`org.kernfield.managed`; the earlier amd64-only `kernfield-compute:13` is
removed on the next install. Removal only touches Kernfield-marked resources.

**Working copy on the VM disk.** `RemoteWorkingCopy` lets snappyHexMesh and
the CFD solver run in a copy of the case under `~/.kernfield-working-copies`
inside the VM or container instead of on the shared mount. Logs, PID and rank
files stay in the shared case folder, so progress parsing and cancel are
unchanged; when the step ends, only files newer than the copy are copied back.
It falls back to the shared mount when the VM disk is short. Setting:
`ComputeSettings.usesVMLocalWorkingCopy` (on by default); inside the VM,
`KERNFIELD_WORKING_COPY=0|1` overrides it.

**Result files.** New cases write fields and meshes in binary. The volume
VTK for streamlines is exported in binary (ASCII fallback). The streamline
"Full rake" (`OpenFOAMStreamlinesPipeline.seedPlaneThroughBody`) is a 12 × 14
grid 0.55 body lengths upstream that spans 1.1 × the body width and its height
along the case's up direction (from just above the underside to 20 % above the
top); it was 8 % of the width wide and fixed to Z before. surface patches
stay ASCII. `VTKLegacyScanner` reads both encodings directly from bytes, and
the last parsed volume field is cached by path, size and date.

`ComputeResourcePlan.recommended(for:)` derives CPUs, memory and disk from the
host: one or two cores and at least 4 GB RAM stay with macOS, efficiency cores
count half, disk is 30 % of free space within 20–100 GB. Settings can switch to
manual values (clamped to the host). Solvers use all cores of the environment
(`nproc`), so the environment size is the parallelism control.

**Solver numerics and run control.** `CaseBuilder` writes a fast and a robust
profile per case: `fvSolutionText(solver:robust:)` / `fvSchemesText(transient:robust:)`
go to `system/fvSolution` / `fvSchemes`, the robust ones to
`*.kernfield-robust`. Steady fast: SIMPLEC, U 0.8 / turbulence 0.7, no
non-orthogonal corrector, `limited corrected 0.33`, `linearUpwind grad(U)`,
`potentialFlow` + `Phi` solver; steady robust: plain SIMPLE p 0.2 / U 0.3,
upwind. Transient robust: PIMPLE 3 outer / PISO 3 correctors, 2 non-orthogonal
correctors. All profiles use `cellLimited` gradients and `maxIter` (p 200,
others 50). Steady cases also get `system/kernfield-convergence` (window,
minIterations, tolerance).

`OpenFOAMSolverPipeline.remoteSolverCommand`: caps MPI ranks at one per 20,000
cells (`log.checkMesh`); runs potentialFoam on fresh runs when fvSolution has
`potentialFlow` (serial runs restore the shared `0/U` and drop `0/phi`);
starts `forceConvergenceWatcher` on fresh runs of cases with
`kernfield-convergence` — a VM-side loop in the folder the solver runs in
(working copy included) that applies `forceConvergenceAwk` to
`postProcessing/forceCoeffs1/*/forceCoeffs.dat`, sets `stopAt writeNow`,
writes `log.kernfieldConvergence` and restores `stopAt endTime` afterwards
(with `CFDAnalysisSettings.runUntilConverged`, steady only, the run start sets
`endTime` to `iterationLimits.maximum` and rewrites the watcher's
`minIterations` to the set count via `CaseBuilder.updateForceConvergenceMinimum`,
so the count is a minimum and the cap the end; the final status says whether
the forces settled or the cap was hit; with openings, radiators or rotors the
residual limits drop to 1e-6 and duct pressure, core flow and torque must settle too);
continued runs use `reuseDecompositionFragment` (`decomposePar -fields
-latestTime` when `processor*` match the rank count and are newer than the
mesh, else a full decomposition). `run` restarts a fresh run once after a NaN
divergence via `prepareRobustRestart`: swaps in the robust files (consumed, so
at most one retry), halves `maxCo`, removes time folders > 0, `processor*`,
force and vortex-frame output, keeps `log.<solver>.diverged`.
`OpenFOAMMeshPipeline` adds the `meshCleanup` step between snappyHexMesh and
checkMesh (`meshCleanupCommand`: topoSet `regionToCell` at `locationInMesh` +
`subsetMesh` when cells are not connected, then `renumberMesh`; best effort).
Box-channel and Couette cases write their own fvSolution without these markers
and are unaffected.

Solution-adaptive refinement (`OpenFOAMMeshAdaptation`, OpenFOAM 13): the
analyse step writes `mag(grad(U))` and the cell volumes (OF 13 names them `Vc`;
renamed to `V`), the Mac computes the indicator |∇U|·∛V/U∞ into
`kfRefineIndicator`. `remoteRefineCommand` then runs topoSet (`fieldToCell`
minus the `patchDistanceToCell` wall band via `action delete`; OF 13 has no
`subtract`), copies `system`, `constant/polyMesh` and the latest time to
`kernfieldRefineSource/`, splits the set with `refineMesh -dict
system/refineMeshDict.kernfieldRefine` (`hexRef8 true; set kfRefine;`: 2×2×2,
2:1 balance, cellLevel/pointLevel written so snappy-style refinement can repeat;
OF 13 has no `refineHexMesh`), empties the latest time and fills it with
`mapFields kernfieldRefineSource -consistent -sourceTime latestTime` (maps into
the controlDict start time, so `startFrom latestTime` is set for that call and
the controlDict restored; `phi` is rebuilt by the solver), then checkMesh. On
success older times, `processor*`, the source copy and files sized for the old
mesh (`surfaceIndex`, `cellProc`, the set) go; on a failure after the copy the
old mesh and time are put back. Checked in the Kernfield VM on an app case
(559k cells with layers: two rounds, then 20 `foamRun` iterations) and on a
forced mapFields failure (rollback byte-identical).

CalculiX: `CalculiXInpWriter.solveElementType` writes C3D8I for voxel bricks
while 3N + 9E equations stay below `directSolverEquationLimit(memoryGiB:)`
(750,000 at 24 GiB, linear in VM memory, from
`ComputeSettings.effectiveResources()`), and `staticStepKeyword` switches to
`ITERATIVE SCALING` above it. `usesIncompatibleModes = false` keeps C3D8
(reference-solver tests). The solve command exports
`NUMBER_OF_CPUS` / `CCX_NPROC_*` and, when `ldd ccx` shows PaStiX or MKL,
rewrites plain `*STATIC` / `*FREQUENCY` to `SOLVER=PASTIX|PARDISO`. On arm64
the SPOOLES factorisation gets one thread (`safeEquationSolverFragment`): its
multithreaded version silently returns wrong results there. Tests:
`SolverStabilityAndSpeedTests` (incl. a real C3D8I cantilever `.frd` fixture).

While the iterative solver runs, `CCXLogMonitor` reads the new part of `log.ccx`
and `CCXConvergence` fits a line through the logarithm of the best error so far.
`CCXConvergenceView` plots error, trend, and target; the remaining time is the
forecast iteration count times the pace of the last minute. Direct solvers report
no iterations, so Kernfield shows only activity and elapsed time for them.

**Topo-Opt live preview.** `TopologyLiveShapeBuilder` turns the densities of an
iteration into a surface on a utility queue and skips iterations while it is
busy, so the optimiser never waits. `TopologyLivePreview` keeps the camera and
swaps only the geometry. Display only: the proposal comes from the final field.
`TopologyLivePanel` shows it on the Run page, always open, with iteration, volume and
the course of the stiffness; before the first iteration it shows the design space.

**Load cases.** `FEMAnalysisSettings` holds the loads of the case on screen plus all
saved cases; a `didSet` on `WorkbenchModel.femSettings` copies every edit into the
active case (`saveEdit`). `includedLoadCases` is what the optimiser uses,
`solvedLoadCases` what FEM uses. Loads of different cases are never added: only an
applied combination does that, and it then stands alone.
- *FEM:* `CalculiXInpWriter` writes one `*STEP` per case. Every further step clears the
  loads with `OP=NEW`, so each step equals the case solved alone
  (`FEMLiveSolverTests.testLoadCasesInOneRunMatchSingleRuns`). `kernfield-loadcases.json`
  next to the deck names the steps. The result reader builds one `FEMNodalResults` per
  step and an envelope with the stress state of the worst case at each node; its drawn
  shape (`envelopeShape`) is that of the case that moves most. Nonlinear, modal and buckling runs, bolts, bearings,
  contact, and different supports on tetrahedra solve one case only
  (`severalLoadCasesProblem`). A rigid moment face stays rigid in all cases of a run.
- *Topo-Opt and generative design:* `VoxelLoadCaseSolver` solves every case per
  iteration and shares the multigrid setup between cases with equal supports. The
  objective is the weighted sum of the compliances, each divided by that of the full
  part. Stress and displacement are the maximum of all cases, stiffness the minimum.
- *Symmetry:* `VoxelMirror` pairs cells about the middle of the occupied grid. Equal
  sensitivities keep both sides equal; cells without a designable partner stay free.

**Lightest permissible part.** `TopologyBionicOptimizer.explore` runs one goal:
`atVolume` (repeats with more volume above the allowable stress), `lightest` (brackets,
then halves the volume range with `nextVolume`, at most eight optimisations) or `series`
(five volumes). `TopologyDesignLimits` holds the limits; each proposal carries its
`TopologyLimitCheck`s, and all proposals of a run share a `groupID` in the run history.
- *Tilted loads:* `TopologyLoadTilt` adds two sideways cases per load case. The equations
  are linear, so `VoxelLoadCaseSolver` builds the four tilted variants from three solves.
- *Buckling and frequency:* `VoxelEigenSolver`, subspace iteration on the optimiser's
  solver, with the geometric stiffness of the solid cells or lumped masses. Checks after an
  optimisation, no sensitivities. Tested against Euler and beam theory
  (`TopologyDesignLimitsTests`).
- *FDM:* `layeredElasticity` softens the direction across the layers;
  `TopologyPrintSettings.factors` gives skin and infill per cell for the final check of a
  proposal, while the optimisation itself uses solid plastic. Stress across the layers is
  divided by the bond strength ratio. `TopologyMinimumWall` thickens members below a full wall.

**FEM result display.** `FEMResultDisplay` prepares what the viewer draws, in the
background (`WorkbenchModel.refreshFEMDisplay`; only the latest slider position is built).
For voxel meshes it paints the case's `geometry.stl` with values interpolated from the
surrounding nodes (`FEMVoxelSampler`), if the part lies on the mesh; otherwise the solved
surface stays. If that file shows only voxel steps, as for a print file,
`FEMPartSurface.choose` takes the design noted at the import
(`GeometryReference.designRelativePath`, `designScale`), else the best matching part of the
project, else the smoothed steps. A `FEMSectionPlane` clips that surface and closes the cut: with the outline
of the real part, or through the elements when there is no part surface or it is not closed.
Display only: tables, peaks and safety factors come from the solver values.

**FEM on tetrahedra** (1.13). `GmshTetMesh` writes the Gmsh script (STEP master
from `WorkbenchModel.femTetGeometrySource`, scale from the face catalog; STL as
fallback). Touching parts go through `BooleanFragments` so both sides of a joint
use the same mesh; `CalculiXMeshData.separatingBodies` then gives each part its
own nodes. Without this a press fit is wrong by up to 60 %. The script also sets local sizes from `FEMMeshRefinement` and the adaptive size field
`size.pos`. `CalculiXMeshPipeline` runs it; `CalculiXSolverAdapter` stores parts
and touching pairs in `kernfield-parts.json` (`FEMMeshAssembly`).
If Gmsh reports elements that stayed inside out after curving
(`GmshTetMesh.reportsInvertedElements`), the pipeline runs `mesh-straight.geo`
(`SecondOrderLinear`), except for press fits. That file exists only while the
current mesh was made this way; `usesStraightEdges` reads it for the notes in the UI.
`FEMConformingSurface` finds the element faces of a picked region, areas,
normals and contact pairs. `FEMDeckAssemblyBuilder` writes the extra cards:

- contact as `*CONTACT PAIR` (surface to surface, linear overclosure) or `*TIE`;
  press fits as negative `*CLEARANCE`,
- bolts and bearings as an auxiliary node that carries the mean displacement of
  a seat (`*EQUATION`, at most 300 coupled nodes) on a `*SPRING`. Bolts get a
  tightening step; the working step locks their length,
- `CENTRIF`, `*INITIAL CONDITIONS` and temperature tables.

The record `kernfield-couplings.json` lets `FEMCouplingResults` turn the printed
displacements into bolt and bearing forces. Contact pressure is the normal
component of the averaged nodal stress, because the `CONTACT` output of ccx 2.21
has single outliers at the nodes. `FEMErrorEstimate` (Zienkiewicz–Zhu) gives the
error and the next sizes; `WorkbenchModel+FEMStudies` runs the adaptive loop and
the convergence study through the same steps as the buttons. New fields of
`FEMAnalysisSettings` are encoded only when used, so solved-input signatures of
older projects stay valid.

**Stealth mode** (`Compute/Stealth/`). Throttles the solvers so the Mac's fan
stays at its quiet floor, e.g. overnight. `StealthModeSettings` holds the mode
(off / on now / on schedule), a `StealthSchedule` of one window per weekday
(minutes after midnight; end < start runs past midnight into the next day,
end = start is the whole day; default Sat/Sun 01:00–08:00), a starting
temperature ceiling and a minimum CPU share. `StealthModeController.shared`
(attached in `KernfieldApp`) ticks every 10 s. It acts only inside an active
window and only while a Kernfield calculation runs (`isSimulationRunning`,
`isFEMSimulationRunning`, `isComputeBusy`).

- Sensors: `StealthSensorReader` reads the Apple SMC without privileges. It
  averages the `flt` `Tp…`/`Te…` CPU temperatures and reads fan speed `F<n>Ac`,
  fan target `F<n>Tg` and fan minimum `F<n>Mn`. ProcessInfo provides the
  thermal state. The approach comes from the MIT-licensed SoCMetrics library;
  Kernfield packs the 80-byte `SMCKeyData_t`
  request itself and needs no bridging header.
- Regulator: `StealthRegulator` is a pure value type and returns a CPU share in
  [minimum, 1]. The fan counts as started when target or speed exceeds the SMC
  minimum by 100 rpm, or any speed at all on Macs whose fan can stop. Then the
  share is multiplied by 0.6, and the temperature ceiling is learned at 1.5 °C
  below the current temperature. The ceiling never drops below 50 °C. A
  temperature at or above the ceiling, or thermal state `fair`, lowers the
  share by 0.10. `serious` multiplies it by 0.5. After each back-off the
  regulator waits 6 ticks. While the temperature is more than 3 °C below the
  ceiling, the share rises by 0.05 per tick. While the fan stays calm, the
  ceiling creeps up 0.2 °C per tick, but never above 90 °C. Without any sensor
  the share is fixed at 0.25.
- Throttle (`StealthThrottle.swift`): with Docker Desktop and Colima, the
  solvers get a live CFS quota on `kernfield-compute` (`docker update --cpus`,
  share × original `NanoCpus` or the engine's CPUs). With Multipass, solver
  ranks inside the VM run a 10 s duty cycle of `pkill -STOP`/`-CONT`, using the
  process names in `StealthThrottlePlan.solverProcessPattern`. MPI launchers
  are never paused. Neither path restarts or kills anything.
- Restore: the throttle is lifted when the window ends, when no calculation
  runs and before quit (`restoreForTermination`, called first in
  `applicationShouldTerminate`). For a crash, a `StealthPendingRestore` record
  in UserDefaults is undone on the next launch. An originally unlimited
  container gets `--cpus <engine CPUs>` and then `--cpu-quota -1`, because
  `--cpus 0` would keep the last limit. A stopped Multipass VM is not booted.
- UI: `StealthModeSettingsSection` in Settings shows the per-weekday rows and a
  live status: temperature, fan, share, learned threshold and applied limit.
- Tests: `StealthModeTests` (schedule, regulator, throttle plan).

`MockComputeBackend` supports tests and previews.

## Localization

- English is the source language; German is the only translation today.
- SwiftUI literals (`Text("…")`, `Button("…")`, `.help("…")`) are looked up
  through the `\.locale` environment set at the window root.
- Strings produced outside views use `L("…")`. It resolves against the language
  chosen in Kernfield's settings, not the macOS language, and interpolations
  become format arguments as with `String(localized:)`.
- The window content is rebuilt on a language switch, so every `L()` string
  refreshes.
- Internal keys (limiter names, timing stage names, raw values persisted in
  projects) stay English and are translated only at display time.
- `LocalizationTests` fails if a catalog entry lacks German;
  `Scripts/check_localizations.py <DerivedData>` checks that every string the
  compiler extracted has a translation.
- `KERNFIELD_LANGUAGE=english|german` overrides the setting; the shared test
  scheme uses English.

## Concurrency

`WorkbenchModel` is `@MainActor`. Parsers, numerical pipelines, file I/O and
mesh work are not UI-isolated and run in detached tasks where they are heavy
(results loading, case staging, topology export). This is the migration path
toward Swift 6 concurrency checking.

`WorkbenchModel` is being split step by step into `WorkbenchModel+….swift`
extensions by topic. New behaviour goes into an extension or its own type, not
into the main file; 1.12 moved out thermal/propulsion, run history, backups and
follow-ups. The stored state is still one class.

## Validation contract

| State | Meaning |
|-------|---------|
| Draft | Settings exist; no case is prepared. |
| Ready | A case and its prepared inputs exist. |
| Running | A solver run has been started. |
| Completed | Solver inputs and geometry fingerprint were recorded at completion. |
| Historical / unverified | Results were imported from an older case, or the active geometry/settings differ. |

Completed means the run is traceable. It does not claim numerical convergence
or engineering safety. Reference problems with stated tolerances are listed per module in
[docs/VALIDATION.md](docs/VALIDATION.md); CFD and FEM cases also run end-to-end
from Help → Reference Cases or Settings → Validation.

**Discretisation error (CFD mesh study).** `CFDRichardsonExtrapolation`
(`CFDStudy.swift`) evaluates three meshes after Celik et al. (2008) / Roache:
convergence type from ε21/ε32 (monotone, oscillatory, divergent), observed
order p (fixed-point iteration for unequal ratios r21 ≠ r32), p limited to the
formal order 2, extrapolated value f(h → 0), GCI of the fine and medium mesh
and the asymptotic-range ratio GCI32 / (r21^p · GCI21). `CFDMeshStudyEvaluation`
applies it to Cd and Cl with ratios from the nominal cell sizes or from the
cell counts, h = (1/N)^(1/3). `CFDMeshIndependence` (the verdict in every
mode and in the report) is built on the same numbers. Expert mode adds the
refinement-ratio choice (1.3, √2, 2) and `CFDRichardsonPanel`; a finished mesh
study also writes `richardson-cellSize.csv` / `richardson-cellCount.csv`.

**Domain orientation (external flow).** The domain step starts with flow
direction, up direction and ground (`CFDModuleView.flowOrientationBox`), before
the size factors. `CFDAnalysisSettings.upDirection` (`CFDUpDirection`, ±X/±Y/±Z;
`effectiveUpDirection` keeps it normal to the flow, default and legacy value
`CFDUpDirection.automatic` = +Z, or +Y for flow along Z) and the flow direction
form `CFDFlowFrame` / `CFDPressureSection.Axes`: inlet behind the flow arrow,
outlet at its tip, floor and ceiling normal to up, sides normal to the span
axis, so floor, ceiling and sides are always parallel to the flow.
`DomainCalculator` applies upstream/downstream along the stream axis, the side
factor along the span and the vertical (or, with a ground, above-ground) factor
along up; a ground puts the floor (`CFDUpDirection.floorPatch`, written by
`CaseBuilder.groundPatchName`) at the body's underside. The same frame drives
the half-model plane (low span face), forceCoeffs `liftDir`/`pitchAxis`, the
planform area, angle-of-attack pitching, Cp sections, midplane/mesh cuts and
the preview camera (screen-up = up, ground face drawn brown). `domainPatchRoles`
labels the six faces for the UI; `kernfield-case.json` stores `upDirection`.

**Half model (external flow).** `CFDAnalysisSettings.usesSymmetryPlane`
(advanced/expert, Cartesian background mesh only) keeps the +span half of the
wind tunnel, cut at the body's mid-plane (`CFDSymmetryPlane.halfDomain` via
`CFDAnalysisSettings.solvedDomain`, used by `WorkbenchModel.currentComputationalDomain`
and `AeroVariantPipeline.variantDomain`, so variant cases are halved too). `SimulationSettings.symmetryPatch`
makes `CaseBuilder` write that face as `symmetryPlane` in blockMeshDict and every
field (it overrides a stored side boundary) and write half the reference area,
so forceCoeffs reports full-body Cd/Cl. The case files decide afterwards:
`CFDSymmetryPlane.patch(ofCaseAt:)` reads blockMeshDict, `ForceCoeffsReader`
rescales with it and absolute forces use the full area; the midplane cut is
moved just inside the fluid. snappyHexMesh trims the body at the plane
(`multiRegionFeatureSnap` keeps the cut edge). `CFDSymmetryAssessment` warns when
the imported surface is not mirror-symmetric (area, mean distance and
centroids of both halves, triangles split at the plane; tolerance 2 %).
Surface, streamline and vortex views then show the solved half.

**Moving ground and time videos (external flow).** With `CFDGroundMode.movingGround`
the domain step shows the belt speed (`CFDAnalysisSettings.groundVelocity`, set to
the inflow when the mode is chosen, "Match inflow" resets it); `CaseBuilder` writes
it along the flow on the floor patch. Time-series videos (`ResultsPreviewCaptureHandle.exportTimeSeriesVideo`)
stamp every frame via `ResultsVideoOverlay`: the colour scale of the shown field
(label, unit, the shared min/max of all frames) at the right edge and a small
inlet-speed-over-time chart at the top left with the current instant marked.
The curve is read from the case's `0/U` (`CFDInflowHistory`: constant `fixedValue`
or the `uniformFixedValue` ramp of a start from rest), not from the current settings.

**Symmetry faces (external flow and box channel).** Besides the half-model
mid-plane, every side face of the wind tunnel (not inlet, outlet or a ground
wall) can be set to `CFDSideBoundaryKind.symmetry` under "Side boundaries and
symmetry planes"; the box channel has `CFDBoxBoundaryKind.symmetry`.
`CFDAnalysisSettings.symmetryPatchNames` lists them; `CaseBuilder.isSymmetry`
writes `symmetryPlane` into the blockMeshDict (Cartesian, and `symmetry:`
patches of graded layouts) and into every field in `0/`. Only the half model
halves Aref; it is marked by a `// Kernfield half model: symmetry plane …`
comment in the blockMeshDict, so far-field symmetry faces do not change the
force normalisation. Before a case is written, `CFDPatchPlanarity` (Newell
normal, largest point distance, arc points included) rejects a curved face
(code 12); the GUI shows the result per face. After meshing,
`CFDSymmetryBoundarySync` checks `constant/polyMesh/boundary` and the ASCII
fields in `0/` and sets wrong entries back to `symmetryPlane` (binary fields
are skipped); OpenFOAM's "is not planar" error gets a hint in the failure
output. The 3D preview draws symmetry faces as indigo planes.

**Rotating body or parts (external flow).** `CFDAnalysisSettings.rotatingParts`
(`CFDRotatingParts.swift`, editor `CFDRotatingPartsEditor` under Boundary
conditions, advanced/expert): the tunnel stays still, the body (`wholeBody`,
patch `vehicle`) or parts of it (`cylinder`: body triangles whose centroid lies
in a cylinder around the axis) turn with ω × r (`rotatingWallVelocity`, origin
in metres, ω ramped with a from-rest start). `CaseBuilder` stores the resolved
parts as `kernfield-rotation.json` and, for cylinder parts, splits the body STL
into solids `vehicle` / `rotorN` (`CFDRotationCaseRecord.splitBodySTL`, redone
after every STEP re-tessellation); snappyHexMesh names the regions `vehicle` and
`vehicle_rotorN`. Every boundaryField, forceCoeffs and the layer spec then use
the key `"vehicle.*"`; U adds exact `rotatingWallVelocity` entries, which win
over the regex. One `forces` object per part (`shaftTorque_<patch>`, CofR on
its axis) gives the torque about the axis and the drive power P = −M·ω
(`CFDShaftTorqueResult`, reads OpenFOAM 13's `forces.dat`; steady: last value,
transient: second-half mean),
shown with the forces. The surface view merges the rotor patches into the
body (`VTKPolyData.merged`). Exact for surfaces of revolution;
`CFDRotationAssessment` warns when a part's normals have a component along
ω × r (blades, spokes, wrong axis). Not combined with the symmetry plane or
angle-of-attack studies; bladed rotors would need MRF or a moving mesh. Near-wall
masks of mesh adaptation and vortex frames still use `vehicle` only.

## AI assistant access (read-only)

`Tools/kernfield-mcp/server.py` is a stdio MCP server (Python standard library
only) that reads project bundles, timelines, the module registry, installed
module manifests and `docs/`. It never runs solvers or writes files, returns a
source (file:line or file#JSON-pointer) with every item and marks all recorded
results `"validation": "nicht nachgewiesen"`. The Codex skill
`.agents/skills/kernfield/` drives it; `Tools/kernfield-skill/install-codex.sh`
registers both. ChatGPT chat would need a remote HTTPS transport, which does not
exist yet (see `Tools/kernfield-skill/README.md`).

## Third-party components

| Component | Use | License |
|-----------|-----|---------|
| PlaneGCS (vendored, `ThirdParty/PlaneGCS`) | 2D sketch constraint solver | LGPL-2.1-or-later |
| Eigen, Boost.Graph (Homebrew headers, build time) | PlaneGCS dependencies | MPL-2.0, BSL-1.0 |
| Gmsh (runtime, Mac and Linux env) | STEP tessellation, OpenCASCADE B-rep, tet meshing | GPL-2.0-or-later |
| OpenFOAM 13 (runtime, Linux env) | CFD solver | GPL-3.0 |
| CalculiX ccx (runtime, Linux env) | FEM solver | GPL-2.0 |
| SoCMetrics (approach only, reimplemented in `StealthSensorReader`) | SMC temperature and fan reading for stealth mode | MIT |

Kernfield itself is licensed under GPL-3.0-or-later.

## Testing

Unit tests (`Kernfield - Open Engineering WorkbenchTests`, ~1100 tests) cover
project persistence and migration, geometry/case provenance, case workspace
staging and archiving, compute plans and toolchain scripts, thermal energy
balances, CFD/FEM parsing and case generation, topology connectivity, Formula
Student models and localization completeness.

Run them with the shared scheme `Kernfield - Open Engineering Workbench`
(Product → Test, or `xcodebuild test -scheme "Kernfield - Open Engineering Workbench" -destination 'platform=macOS'`).

`Scripts/Release/regression.sh` runs the numerical and recovery suites.
`publish_release.sh --publish` runs it first and stops on a failure.
`.github/workflows/validation.yml` runs it plus all unit tests on every push,
pull request and release (`macos-26`). Cases with the real solvers need a compute
environment and stay opt-in (`TEST_RUNNER_KERNFIELD_REFERENCE_CASES`).
