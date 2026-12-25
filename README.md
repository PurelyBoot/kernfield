# Kernfield — Open Engineering Workbench

Kernfield is an open-source engineering workbench for macOS. It takes a part
from geometry to analysis: import STL, STEP or 3D-print toolpaths (or sketch a
simple part), set up CFD or FEM, run OpenFOAM or CalculiX in a managed Linux
environment, inspect the results in the app and keep a traceable record of
which geometry and settings produced them.

[Version 1.15.2 · Exact preserved faces in STEP](docs/Release-1.15.2.md)

> **Status: test version.** CFD, FEM and Thermal are **stable**: their
> reference cases run end-to-end with the real solvers from Settings →
> Validation. All other modules are **beta**. Results are engineering estimates, not certified
> analyses. Always review them before using them for design decisions. What
> each level means and which cases back it: [docs/VALIDATION.md](docs/VALIDATION.md).

| Module | Maturity | What it does |
|--------|----------|--------------|
| CFD (OpenFOAM 13) | stable | Case type first (external flow or geometry-free Couette-Poiseuille channel), then geometry/domain, grouped setup, case summary with validation, mesh, run, results. External aerodynamics (Laminar, kOmegaSST, kEpsilon, SpalartAllmaras): meshing with a cell-quality check, steady/transient solve, continuing a run, force coefficients, surface, streamline, midplane, vortex and Cp-section views, parameter and mesh-independence studies. Also internal flow through pipes and ducts, radiators, rotating zones (MRF), y⁺, an aero map, and forces with balance per assembly |
| FEM (CalculiX) | stable | Linear static, modal (eigenfrequencies, animated mode shapes) and fatigue (S-N curve, Goodman/Gerber, Miner, rainflow from CSV load histories) on a voxel mesh or conforming second-order tetrahedra with local and adaptive refinement; contact, press fits, preloaded bolts, bearings, centrifugal load, temperature-dependent materials: face/point loads (exact STEP faces, select several faces and confirm with ✓, then choose the load; pressure follows curved faces), moments (distributed or `*RIGID BODY`, axis picked by clicking a cylinder face), local Cartesian/cylindrical coordinate systems, supports, several load cases in one run with the worst value at every location, a movable section through the results, voxel results shown on the real part surface, CFD wall pressures as a load. Optional: large deformation, plasticity, buckling and direction-dependent stiffness of printed parts, with walls and infill read from `.bgcode` / `.gcode`, averaged or with elements for every print line |
| Thermal | stable | 3D heat conduction in CalculiX (steady/transient; fixed temperature, flux, convection, sources; optional thermal stress) plus lumped networks |
| Generative design | beta | SIMP topology optimisation shaped by the manufacturing process: 3-axis milling (prismatic, editable CAD feature tree), 5-axis milling (tool accessibility), SLM (overhang, no trapped powder, lattice) |
| Topo-Opt | beta | Bionic structures along the load paths (bone-like struts or the stiffest shape), solved again in every iteration for every load case, with a live view and optional symmetry. Finds the lightest part for a safety factor, displacement, buckling and frequency limit, also for FDM prints; the earlier stress-guided removal is still available. Smoothed and taken back into CAD |
| Suspension | alpha | Double-wishbone kinematics, wheel loads from driving manoeuvres, joint forces as FEM load cases for the upright |
| Laminate | alpha | Classical laminate theory: layup stiffness, ply stresses, first ply failure; smeared material for the FEM |
| Rocket | beta | Ideal 1D liquid-engine sizing, nozzle contours, thrust over burn time and altitude, nozzle-variant comparison and a transient jet simulation (2D axisymmetric; inviscid, viscous or LES) |
| Formula Student | beta | EV point-mass lap simulation and parameter sweeps |
| Gears | beta | Spur and planetary gear pre-sizing with contact ratio and simplified ISO 6336 tooth-root and flank safety |
| CAD studio | beta | Parametric constraint sketches (lines, circles, arcs, splines), airfoil generator (NACA 4/5/6, Joukowski, CST, PARSEC, 15 bundled profiles, .dat), wing loft, feature-based parts, assemblies, STEP import/export |
| Optimization | beta | CAD parameters as design variables (grid or Latin hypercube), mass, CFD and FEM per design, constraints and the Pareto front |
| Results | beta | Finished CFD and FEM cases side by side with linked cameras and one colour scale, differences, free sections, iso-surfaces, probes, line plots; charts as SVG/PDF |
| Materials | beta | Catalog, own collections and project materials for all modules: source and kind of every value, delivery conditions, values over temperature, stress–strain and S–N curves, tensile test import, property maps (Ashby) and selection by requirements |
| Your own modules | — | Script modules (`.kfmodule`) that you add without rebuilding Kernfield, shared through a gallery — see [docs/MODULES.md](docs/MODULES.md) |

The interface is available in **English and German** (Settings → Language).

For the steady Couette-Poiseuille exercise, choose **CFD → Box channel →
Couette-Poiseuille · Übung 5**. The box editor exposes channel dimensions, wall
and pressure conditions, fluid properties, `simpleFoam`, four `div(phi,U)`
schemes, SIMPLE/SIMPLEC, residuals and relaxation. Create a separate case for
each scheme, or apply only solver-control changes to an existing case and
continue it from `latestTime`. The results page compares `u(y)` with the
analytical profile.

**CFD → Case type → OpenFOAM tutorials** lists runnable `Allrun` examples from
the active OpenFOAM installation. Copy a case before running it; its dictionaries
can be edited in Kernfield, and an existing STL can be replaced while keeping
the filename referenced by the tutorial. The copied case and solver logs remain
on the shared mount.

## Getting started

On the first launch Kernfield sets up the compute environment and then shows a
short introduction. **Help → Introduction & Tutorials** (⌘?) opens it again.
Guided tutorials load sample geometry and walk you through one step at a time
in a small panel:

- **First steps:** projects, sidebar, geometry and the compute environment.
- **Wing in the wind tunnel (CFD):** a NACA 2412 wing, meshed and solved, then
  lift, drag, streamlines and Cp.
- **Beam under load (FEM):** a clamped beam compared with Euler–Bernoulli.
- **Build your own module:** a script module from the template.

## Features in detail

### Geometry import

- STEP assemblies open as a tree next to the STEP model itself (one 3D object
  per part, coloured by sub-assembly): helper bodies (rule templates,
  clearance envelopes, a driver manikin's view cone, welding jigs) start out
  hidden, click parts to leave them out, mirror one-sided parts across a
  plane, and only then generate the work mesh.
- Removing a part moves its files in the project's `geometry/` folder to the
  Trash as well, unless another part still uses them.
- STEP files stay in the project as the exact master; Kernfield derives an STL
  work mesh with Gmsh. The import runs in the background: a sheet shows the
  phase (reading the assembly, meshing edges/surfaces, loading), parts read,
  elapsed time and Gmsh's memory, with **Cancel import** at every stage.
- Large assemblies (a whole vehicle, several hundred MB) work: a coarse preview
  comes first, then you choose unit scale and quality. From 100 MB Kernfield
  tessellates with OpenCASCADE's own mesher (installed together with Gmsh by
  Homebrew), which reads and meshes a 400 MB vehicle assembly in about
  1.5 minutes and skips damaged faces instead of crashing. These files start at
  *Medium*; CAD-face selection is left out for them (picks fall back to
  triangle regions), and fusing all bodies into one shell for CFD still runs
  through Gmsh, which takes much longer for such files.
- Limits instead of an empty view: Gmsh stops above 60 % of the Mac's memory or
  after a time limit that grows with the file (10 min + 4 s per MB), work meshes
  above 40 million triangles are refused, and every failure ends in a message
  that says what to change. The 3D view loads meshes in the background and
  shows meshes above 2 million triangles as a simplified preview (picks and
  solvers keep the full mesh).
- After the import the 3D views show the STEP's own fine surface instead of the
  work mesh. Needs OpenCASCADE; projects imported earlier get it in the
  background, assemblies above 100 MB after the next import.

### CAD studio

- Fusion-style workflow: pick edges, faces or a profile first, then set the
  feature's properties and axes in the panel.
- Sketches on planar faces of a body; planar body faces can be extruded
  directly (join or cut). Extrude one-sided, symmetric or with a start offset.
- Sketch entities: lines, circles (diameter/radius dimensions), arcs (3-point,
  centre, tangent), splines through points and a NACA 4-digit profile generator.
  Constraints include tangency (line–circle, circle–circle, line–arc).
- Chamfer by two distances or distance and angle; fillets.
- Parameter table: named values with units and formulas (`span/2`, `sqrt`,
  `sin`, `min/max` …) that sketch dimensions and feature values can reference;
  changing a value rebuilds the model. Cyclic references are reported.
- Assemblies: components with offset and rotation, rigid, revolute and slider
  joints with limits, interference check with overlap volume.
- STEP export (AP214/AP242 header) and STEP import as editable bodies.
- **Edit in CAD first** in the STEP import opens the file as exact bodies, one
  per solid, before anything is meshed. **Use as project geometry** then asks for
  the mesh quality. Existing STEP parts have **Edit in CAD** in Geometry. Files
  from 100 MB on need parts left out first; the original features of the other
  CAD program are not part of a STEP file.

### CFD

- **Workflow:** Case type → Geometry / domain → Setup (fluid & physics,
  boundaries, mesh, numerics, reference values) → Case (effective settings and
  validation errors before anything is written) → Mesh → Run → Results.
  A collapsible preview stays above every step: the 3D model with the
  wind-tunnel domain (or a channel sketch with walls, u(y) and cells), a
  progress row, and on the Mesh step the chosen side/top/front cut.
  The 2D channel (X × Y × 1 cells, empty faces) runs blockMesh +
  icoFoam and compares u(y) with the analytical Couette-Poiseuille profile for
  the configured wall speeds and pressure drop. Channel settings and case path
  are saved with the project.
- **Before solving:** a body that is not closed is made watertight when the
  case is created:
  1. With a STEP master, all solids are fused in OpenCASCADE and
     re-tessellated. This removes the double inner walls where parts touch or
     overlap, with exact geometry and no deviation. A 24-body chassis went
     from 3,936 to 101 problem edges.
  2. Remaining holes at open edges are closed; the filled area is reported.
  3. Leftover zero-thickness faces (e.g. a sketch profile from a revolve)
     are removed.
  With a fixed or moving ground the floor sits at the body's lowest point. A
  face lying exactly on the floor cannot be meshed cleanly (sliver cells, the
  solve diverges), so the floor is raised by one finest surface cell (at most
  2 % of the body height) and the body stands slightly in the ground.
  **Check cell quality** marks
  skewed, non-orthogonal, squeezed and abruptly shrinking cells red on the body.
  Its thresholds are stricter than checkMesh, because such cells make transient
  runs diverge even when checkMesh reports "Mesh OK".
- **Solving:** recommended step counts next to the input; progress shows the
  time step. Choose between flow from rest and an instant start, plus the
  reference area (frontal, planform or custom). The domain height is
  independent of its width.
- **Faster, steadier runs:**
  - Steady cases start from a potential-flow field (potentialFoam) and use
    SIMPLEC (`consistent yes`, U 0.8, turbulence 0.7, no non-orthogonal
    corrector with `limited corrected 0.33`) with second-order
    `linearUpwind` for U on limited gradients.
  - A steady run stops on its own once Cd and Cl stay within ±0.25 % over 100
    iterations; the solver then writes that iteration. With **Run until
    converged** (default) the set iteration count is a minimum: the run goes on
    past it until the forces have settled, up to a maximum (automatic: 4× the
    count, at least +1000). Off: it ends at the count, or earlier after 200.
    Benchy test 19 (195k cells, 9 ranks): stopped at iteration 301 after 22 s;
    the old settings ran all 1000 iterations in 65 s. Cd changed by only
    0.01 % when the stopped run was continued to 1000.
  - Second-order U changes the forces of coarse meshes noticeably (Benchy 19:
    Cd 0.372 instead of 0.489 with first-order upwind, which adds numerical
    diffusion). Compare studies only within one Kernfield version.
  - If a run diverges, it restarts once by itself with robust settings
    (`system/fvSolution.kernfield-robust`, `fvSchemes.kernfield-robust`):
    steady runs go back to plain SIMPLE p 0.2 / U 0.3 with upwind, transient
    runs get more correctors and half the Courant limit. The diverged log
    stays as `log.<solver>.diverged`.
  - Linear solvers are capped (p 200, others 50 iterations), so a blown-up
    solve is caught in seconds instead of 1000 GAMG iterations per step.
  - After snappyHexMesh, cells that touch the flow region only at points are
    removed (Benchy test 8: 4 stray cells in 5 regions made the run NaN in
    iteration 1; now 1000 stable iterations) and the cells are renumbered for
    faster linear solvers (bandwidth 193,360 → 2,630). Log: `log.meshCleanup`.
  - Small meshes run on fewer MPI ranks (at least 20,000 cells per rank). A
    continued parallel run reuses a matching decomposition when the working
    copy is off.
- **Continue:** resumes a finished or stopped run from its last written time
  step; force history and averages carry on across both parts.
- **Divergence:** a diverging run is stopped automatically. The message names
  the likely cause: failed mesh checks, the body resting on the ground plane,
  an open STL, or a few extremely thin cells with a high initial Courant number.
  Transient runs adapt Δt to keep the Courant number at or below 1 (never above
  the planned Δt): prism layers are 5–30× thinner than the cells Δt is sized
  for, and a fixed Δt let them start at Co ≈ 8 and diverge. Writes and vortex
  frames follow physical time.
- **Heat transfer:** how hot a part gets in the calculated flow. Heat sources in watts or
  fixed temperatures act on the whole body or in boxes, other materials in boxes, and ducts
  can give off heat to the outside. The temperature is solved in fluid and material at once,
  on top of the finished flow. Shows the hottest place, heat flow, heat transfer
  coefficient, thermal resistance and heat balance, and sections through both.
- **Results:**
  - Force coefficients, time-averaged for transient runs, with a Cd/Cl history
    chart.
  - Surface, streamlines, midplane and vortex (Q-criterion) views, with a
    time-lapse video of the vortices (with colour scale and an inflow-speed-over-time
    chart in every frame). The midplane is cut by OpenFOAM through
    the real cells (Cpt from p and U), so the body appears exactly where the
    mesh has no fluid.
  - All CFD views open with the flow coming from the left (side, top and
    isometric), vertical axis up.
  - Cp along a span-wise section, upper and lower surface separated.
  - **Forces per assembly:** pressure and friction summed over the wall faces of
    each part: drag, downforce, axle loads and centre of pressure, plus the summed
    force along the car. The panel states how far the sum is from the solver's total.
- **Refinement and layers:** boxes with their own cell size, dragged in the 3D
  view; thin walls found by measuring through the material; prism layers sized
  for a target y⁺ and corrected with the measured value.
- **Results module:** loads the exported flow volume or the CalculiX result and
  draws sections, iso-surfaces, probes, lines and the lost flow power itself. A
  mesh of 2.9 million cells opened in 1.7 s.
  - Every computed view is saved with its case.
- **See the mesh:** on the Mesh page, **Show mesh** cuts the volume mesh
  through the body centre (side, top or front section). Every cell is drawn
  with its edges and coloured by refinement level, so the refinement zones and
  prism layers are visible, together with the meshed body surface.
- **Refine where the flow needs it:** after a solve, cells where the velocity
  changes by more than 5/10/20 % of U∞ across one cell (|∇U|·∛V/U∞) are split
  2×2×2 with OpenFOAM 13's refineMesh (hexRef8, keeps snappy's refinement
  levels, so you can refine again). The boundary layer is kept, the solution
  is mapped onto the finer mesh with mapFields, and an estimate with a cell
  limit comes first. If a step fails, the previous mesh and solution are
  restored. Continue the run afterwards.
- **Studies & queue (Run page):**
  - Parameter studies over angle of attack, inlet velocity or cell size: Cd/Cl
    chart and best L/D.
  - Mesh-independence study (coarse/medium/fine, refinement ratio √2) with
    Richardson extrapolation and grid convergence index. Expert mode picks the
    ratio (1.3, √2, 2) and shows the full Richardson evaluation for Cd and Cl:
    convergence type, observed order, value for h → 0, GCI and the
    asymptotic-range check, with ratios from cell size or cell count.
- **Symmetry plane (half model):** for mirror-symmetric bodies in straight
  flow the wind tunnel can be cut at the body's mid-plane (Computational
  domain, advanced/expert, Cartesian mesh). Only one half is meshed and
  solved; Cd, Cl and forces are reported for the whole body. A quick check
  warns when the geometry is not symmetric.
- **Symmetry faces:** any side face of the wind tunnel (and every face of the
  box channel) can be a symmetry plane. Kernfield checks that it is flat,
  writes `symmetryPlane` into the mesh and all fields, checks both again
  after meshing and marks the faces in indigo in the 3D view.
- **Rotating body or parts:** in the still wind tunnel the whole body or parts
  of it (selected by a cylinder: axis, origin, radius, length — e.g. wheels or
  a rotor shaft) turn at a set speed (rpm) as rotating walls. Results show
  torque and drive power per part. Exact for surfaces of revolution; a check
  warns about blades or spokes. For those, a **rotating zone (MRF)** also
  turns the air in a slightly larger cylinder, with the rotor frozen in place.
- **Internal flow:** pick inlet and outlet faces of a pipe, manifold or duct
  (a part with a cavity, or the flow volume itself). Kernfield closes open pipe
  ends, checks for leaks and reports pressure loss, loss coefficient and flow split.
- **Radiators and filters:** a box with a pressure drop at a face velocity.
  Results show air flow and the heat the core can reject; the air is not heated.
- **Wall resolution y⁺** per patch, judged for the chosen turbulence model.
- **Aero map:** CdA, ClA and front balance over ride height, pitch and yaw as a
  study, handed over to the lap time simulation. With a heave stiffness, the
  downforce lowers the car and the values change with speed.
  - A queue for unattended runs. Every variant stays an ordinary case;
    `study.json`/`study.csv` go to `exports/CFD/study-…`.

### Optimization

A module of its own:

1. Pick up to four CAD parameters as design variables with their ranges.
2. Sample them on a grid or a Latin hypercube.
3. Choose one or two objectives (mass, volume, Cd, Cl, L/D, drag force,
   maximum stress, maximum displacement) and constraints.

For every design, Kernfield works through these steps:

- Rebuild the B-rep and compute the mass from the volume.
- Run CFD and/or FEM through the normal pipelines.
- Find FEM supports and loads again on the changed geometry, by the plane and
  normal of the originally picked face.

The result is a scatter chart with the Pareto front. **Apply to CAD** adopts a
design. `study.json` and `study.csv` are written to `exports/Optimization/`.
The original parameters and geometry are restored at the end.

### Airfoils

- **Profile…** in the sketcher has a type picker with live preview. It places
  the profile at its leading edge with chord, angle and an *inverted* switch
  for downforce wings.
- Families:
  - NACA 4-digit, 4-digit modified, 5-digit (including reflexed) and 6-series
    63/64/65
  - Joukowski / Kármán–Trefftz
  - CST (with "Convert to CST") and PARSEC
  - 15 bundled profiles (S1223, E423, E387, SD7037, MH 32, Clark Y …)
  - `.dat` import/export (Selig and Lednicer)
- Analysis: thickness, camber, leading-edge radius and area, plus a vortex
  panel method for Cl, Cm and Cp(x). It is inviscid: no drag, no stall.
- **Wing from profile:** loft from root to tip with taper, sweep, dihedral and
  twist. Profile values are sketch parameters, so the Optimization module can
  vary them.

### Generative design

- A density-based topology optimisation (SIMP, matching the published top88
  code) on a voxel grid, with its own FE solver on the Mac.
- Manufacturing rules act during the optimisation:
  - **3-axis milling:** no undercuts along the tool axis and inside corners at
    least the cutter radius. *Open in CAD* turns the result into an editable
    sketch + extrude feature tree with fillets.
  - **5-axis milling:** every machined surface reachable from a cone of tool
    directions, no internal voids, smooth surfaces.
  - **SLM:** overhang angle to the build direction, escape holes for trapped
    powder, minimum wall check and optional gyroid infill. Exported as STL or
    3MF.
- **Compare processes** shows mass and stiffness side by side.

### FEM and Topo-Opt

- Two mesh types: a voxel grid that accepts any STL, and Gmsh tetrahedra on the
  exact STEP surface. Contact, bolts and bearings need the tetrahedra.
- The adaptive mesh and the mesh convergence study show how far a result still
  depends on the mesh.
- Modal analysis lists the eigenfrequencies and animates the mode shapes.
  Fatigue uses S-N curves from the material catalog with Goodman/Gerber mean
  stress correction and Miner's rule over load blocks.

- CFD wall pressures (kinematic p × ρ, with a load factor) are mapped by
  nearest neighbour onto the outer faces of the FEM mesh and written as nodal
  forces. The resultant force is noted in `job.inp`.
- CalculiX gets the chosen thread count for every phase (stiffness assembly,
  equation solver, result recovery: `NUMBER_OF_CPUS`, `CCX_NPROC_*`), not
  only through `OMP_NUM_THREADS`. Exception: on ARM (Apple silicon) the direct
  solver SPOOLES runs on one core, because its multithreaded version returns
  wrong results there.
- Voxel bricks are written as C3D8I (incompatible modes) while the system
  (3 per node + 9 per element equations) fits the direct solver; beyond that
  C3D8. A cantilever two bricks thick deflects within 0.6 % of beam theory
  with C3D8I and 12 % too little with C3D8. The direct-solver limit scales
  with the compute environment's memory (750,000 equations at 24 GB); larger
  systems use the iterative solver. If the environment's ccx links PaStiX or
  Intel MKL, direct steps use PASTIX/PARDISO instead of SPOOLES.
- Beyond linear statics: large deformation, plasticity with hardening, linear
  buckling, and direction-dependent stiffness for printed parts and laminates.
- Topo-Opt grows struts and ribs along the load paths. **Bone structure** limits
  the local density, which splits webs into a network of struts; **Load paths**
  gives the stiffest shape. If the stress is too high, it adds material.
- Topo-Opt results are strongly smoothed. **Open in CAD** takes them over as an
  editable (faceted) body, and **Check in FEM** re-analyses it.

### Rocket

- Thrust over burn time: constant, throttle-bucket or regressive profile with
  start-up and shut-down ramps; total impulse, propellant mass and mean Isp.
- Thrust and Isp over altitude (U.S. Standard Atmosphere 1976), with the
  pe = p∞ altitude marked.
- Nozzle variants: several expansion ratios in one chart. The ideal ratio for
  the design altitude is added and marked. Flow separation (Summerfield,
  pe < 0.4·p∞) is flagged over altitude, over the burn and per variant.
  The design inputs and the jet panel also warn when the nozzle is that
  overexpanded at p∞, with the ε that stays above the limit and the ε that
  expands exactly to p∞; the jet then shows backflow into the bell.
- Jet simulation of chamber, nozzle and plume, framed from the engine to where
  the plume breaks up. It runs until the shock diamonds are stable (with a
  time limit). Flow model: inviscid (default), viscous (laminar) or LES
  (Smagorinsky or WALE).
  The open boundaries draw in ambient air and let subsonic outflow leave at
  p∞, so the surrounding air stays at ambient pressure instead of building up
  and squeezing the jet.
- Videos per view: visual, temperature, velocity, pressure and schlieren.

### Reports, undo and the command palette

- **Report** (toolbar, ⌥⌘E, ⌘K, project overview, or from the phone) writes a
  PDF to `exports/Report/`; **Save copy…** puts it anywhere else. On the phone,
  **Open PDF** shows every page in the iOS viewer; Share → Save to Files keeps
  it. It has a title page, a table of contents, every module's
  results with charts and views, studies, the Pareto front, validation and the
  timeline. You choose the sections, author, team and logo.
- **Undo/redo** (⌘Z / ⇧⌘Z) covers the inputs of every module; solves are
  not undone.
- **⌘K** opens a command palette for modules, steps, solver runs, tutorials,
  validation, exports and your own modules.

### Phone companion (Tailscale)

Settings → Phone companion opens a small web page served by Kernfield. It is
off by default. The page is reachable only over Tailscale and localhost and is
protected by a token (with a QR code). It offers:

- Status and progress, with actions such as starting the next step.
- CFD, FEM and Rocket tabs with results, files and all jet videos.
- The project timeline and an HTML report of the whole project.
- Optional push notifications through [ntfy](https://ntfy.sh): run finished,
  failed or diverged, convergence reached, queue job done.

### Home Hub (optional)

Settings → Home Hub enables a separate, read-only loopback adapter. Home Hub
can show the current project's status, results, journal and preview in a
dark mobile dashboard. See [docs/HOME_HUB.md](docs/HOME_HUB.md) for setup,
permissions and current limits.

### Project timeline and exports

Every run, variant and result of a project appears in a timeline (project
overview, phone, report) with its key figures. Exports are sorted by module and
run under `<project>.kernfield/exports/<Module>/<run>/`.

### Your own modules

Anyone can add a tool without rebuilding Kernfield. A module is a folder with
`module.json` (inputs, command) and a script, e.g. Python. Kernfield builds the
input form, runs the script on the Mac or in the compute container, and shows
the figures, tables, charts, images and files the script writes.

- Settings → Modules → **New module from template** creates a working example.
- A module runs only after you allow it once; editing `module.json` asks again.
- Developers can also add built-in Swift modules.

The full guide is in [docs/MODULES.md](docs/MODULES.md).

### Suspension and laminates

- **Suspension:** enter the hardpoints of a double wishbone and get camber, toe
  and roll centre over wheel travel. Manoeuvres in g give the wheel loads and,
  by equilibrium, the forces of the ball joints, tie rod and pushrod. One click
  turns each manoeuvre into a FEM load case of the upright.
- **Laminate:** stack plies, apply section loads and read the reserve of every
  ply (Tsai-Wu and maximum stress). A symmetric layup can be used in the FEM as
  one smeared material; its bending stiffness is not represented there.

### Gears

- Search for spur, planetary and compound-planetary trains by tooth count, with
  even planet spacing, tip clearance and undercut checks.
- Per mesh: contact ratio εα and a simplified ISO 6336 check of tooth root
  and flank. Inputs are torque, application factor, planet load sharing and the
  material (16MnCr5, 31CrMoV9, 42CrMo4). Safety factors are shown against your
  minimum values.

### Validation

**Help → Reference Cases** (also Settings → Validation) opens a window with
problems whose answer is known. Kernfield computes them with the real solvers in
their own case folders and leaves the project untouched. For every case the
window says in plain words what it checks, shows the running stage with its
computing time and the convergence curve, and then compares the value with the
known answer on a scale with the allowed band. Results stay after a restart; a
running case can be stopped.

- CFD: cube, laminar sphere, laminar and turbulent pipe, radiator core, rotating
  disc (MRF) and the lift slope of a wing.
- FEM: cantilever, tension rod, vibration, torsion, buckling, large
  deflection, plastic and orthotropic rod.
- Thermal: wall, cooling fin, heat source, cooling over time, thermal stress.

The **OpenFOAM tutorials** under CFD → Case type show every program of the
script with its purpose, state and computing time, the simulated time while the
solver runs, and at the end the largest velocity and the pressure and
temperature range. A failed, stopped or unfinished run is named as such.

Every module also has analytic and literature cases as unit tests, listed in
[docs/VALIDATION.md](docs/VALIDATION.md).

### Accessibility

Standard controls work with VoiceOver and keyboard navigation. Icon-only
buttons are labelled, 3D views and drawn plots are described, and verdicts
are never shown by colour alone. Picking in 3D and drawing in the sketcher still
need a pointer. Details: [docs/ACCESSIBILITY.md](docs/ACCESSIBILITY.md).

### Compute environment

Kernfield stops the compute VM and container when it quits (Settings →
Compute backend; can be turned off).

**Stealth mode** (Settings → Stealth mode) keeps long calculations quiet, for
example overnight. Switch it on now, or set a time window for each weekday
(by default Saturday and Sunday 01:00–08:00). While it is active, Kernfield
reads the CPU temperature and fan speed every 10 seconds and gives OpenFOAM and
CalculiX only as much CPU as keeps the fan at its minimum speed. It learns the
temperature at which your Mac's fan starts to speed up. With Docker Desktop or
Colima, Kernfield sets a live CPU quota on its container. With Multipass, the
solver processes in the VM pause and resume every few seconds. Calculations
are never cancelled and always keep a minimum share (5 % by default). The
limit is removed when the window ends and when Kernfield quits. Temperature
and fan values come from undocumented Apple SMC keys. On Macs that do not
expose them, stealth mode falls back to a fixed 25 % share.

## Requirements

- macOS 26.5 or later, Apple silicon or Intel
- Xcode 26 to build from source
- [Homebrew](https://brew.sh) with the PlaneGCS dependencies:
  `brew install eigen boost`
- For CFD/FEM a Linux compute environment. Kernfield installs and sizes it for
  you (Settings → Install / remove compute tools):
  - **Colima** (default on Apple silicon; free; OpenFOAM runs natively on arm64)
  - **Docker Desktop**
  - **Multipass** (default on Intel Macs)
- Optional: `brew install gmsh` for STEP import and the CAD studio on the Mac
- Optional: Python 3 for script modules (included with the Xcode command-line tools)
- Optional: [Tailscale](https://tailscale.com) for the phone companion away from home

## Build and run

```sh
git clone https://github.com/PurelyBoot/kernfield.git
cd kernfield
brew install eigen boost
open "Kernfield - Open Engineering Workbench.xcodeproj"
```

Select the scheme **Kernfield - Open Engineering Workbench** and run (⌘R).
On first launch Kernfield checks your Mac and suggests a compute provider. The
first installation builds the solver image (OpenFOAM 13, Gmsh, CalculiX) and
takes a while; later starts are quick.

Kernfield sizes the compute environment from your Mac (CPU cores, memory, free
disk) and leaves headroom for macOS. You can set fixed values under
Settings → Compute backend → Resources.

## Tests

```sh
xcodebuild test -project "Kernfield - Open Engineering Workbench.xcodeproj" \
  -scheme "Kernfield - Open Engineering Workbench" -destination 'platform=macOS' \
  -only-testing:"Kernfield - Open Engineering WorkbenchTests"
```

The shared scheme runs tests in English (`KERNFIELD_LANGUAGE=english`).

## Known limitations

- Most new workflows are covered by unit tests but have not all been clicked
  through in the running app yet. Please report anything that behaves oddly.
- Reference cases run with the real solvers are listed with their results in
  [docs/VALIDATION.md](docs/VALIDATION.md). Not run end-to-end yet: the aero map
  as a whole, the CFD→FEM pressure mapping, fatigue, the jet LES modes and the
  CalculiX check of generative results.
- k-ω SST gives round bodies too little drag where the real boundary layer is
  laminar (sphere at Re = 1.4·10⁵: Cd 0.24 instead of 0.47). Kernfield warns in
  this range. OpenFOAM's transition model gave no settled value in trials.
- Lift of wings needs a fine mesh: with base cells of 1/5 of the chord the lift
  slope came out 49 % too low, with 1/10 it was within 3 %. Kernfield sets this
  size when a thin body is imported and warns about coarser cells. Inside a
  vehicle, **Find thin parts** suggests refinement boxes for its wings.
- Up to 1.10.10 the automatic wind tunnel was far too low for single wings and
  other flat bodies, so their lift came out too high; re-run these cases.
- Airfoil coordinates from the UIUC database come without a stated licence;
  see `Resources/Airfoils/AirfoilSources.md` before commercial use.
- Bodies that touch only along a line keep a few non-manifold edges after
  fusing; snappyHexMesh copes with these, but they can cost layer coverage.
- Generative 5-axis surfaces are smoothed facets, not fitted NURBS. Tool
  holders are not checked for collisions.
- The Formula Student default car now uses a 13:1 final drive. The old 4:1
  default gave an unrealistic 108 m/s top speed; saved projects keep their own
  ratio.
- Since this version, FEM meshes are no longer about one voxel too large and
  supports and loads grab only the intended face. Earlier FEM results were by estimate up
  to about 40–50 % too stiff; re-run important cases.
- Optimization has not yet run end-to-end with the real solvers. Mesh
  refinement was run on OpenFOAM 13 in the Kernfield VM, not yet from the app
  buttons. FEM faces are re-found only for planar faces; a design fails with a
  message when a picked face disappears.
- Angle-of-attack studies on STEP geometry were wrong up to 1.10.10: meshing
  tessellated the STEP again and lost the rotation, so every angle computed the
  same attitude. Repeat those studies.
- In an aero map, wheels stay on the ground only if they are set up as rotating
  parts; otherwise they move with the body.
- Forces per assembly need one body per assembly, or boxes. Cases solved before
  1.14 contain pressure only until **Calculate friction** has run.
- CFD is incompressible and its meshes do not move: rotating parts use a moving
  reference frame or a wall speed.
- FEM has no shell elements. Bolts are axial springs without bending. Heat
  transfer between flow and body leaves out buoyancy and radiation, takes the flow as
  calculated without heat, and needs touching or overlapping bodies joined in CAD.
- Angle-of-attack studies pitch the body in the case. The freestream, drag and
  lift directions stay fixed.
- Splines and NACA profiles are not deformed by the sketch solver; other
  geometry attaches to their end points only.
- STEP files contain geometry only, no colours or manufacturing data (PMI).
- Rocket nozzle results use the ideal 1D model (frozen γ and c*, no nozzle
  losses). Burn profile and nozzle variants are not yet saved with the project.
- The phone companion uses ntfy for push notifications. Web Push in the browser
  would need HTTPS and is not implemented.

## Feedback from testers

Please report problems and ideas as GitHub issues. Helpful details: macOS
version, Mac model, compute provider, the module and step, the status message
shown in the app and, if possible, the project or geometry that triggers it.

## Contributing

- Architecture overview: [ARCHITECTURE.md](ARCHITECTURE.md)
- User-facing text is written in English. In views use SwiftUI literals
  (`Text("…")`); elsewhere use `L("…")`. Add the German translation in
  `Localizable.xcstrings` (Xcode adds new keys automatically when you build).
  `Scripts/check_localizations.py <DerivedData>` lists missing translations.
- New modules start as `alpha` (`ModuleMaturity`) and move up once they pass
  reference cases. How to add one (script or Swift): [docs/MODULES.md](docs/MODULES.md).

## License

Kernfield is free software under the GNU General Public License v3.0 or later
(see [LICENSE](LICENSE)). Vendored and runtime components keep their own
licenses: PlaneGCS (LGPL-2.1-or-later), OpenFOAM (GPL-3.0), CalculiX (GPL-2.0),
Gmsh (GPL-2.0-or-later). See [ARCHITECTURE.md](ARCHITECTURE.md#third-party-components).

This program comes with ABSOLUTELY NO WARRANTY; see the license for details.
