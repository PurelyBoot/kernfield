# Kernfield 1.13 · Build 1

**1.13.11:** Topo-Opt finds the lightest part by itself.
**Goal → Lightest part that keeps the limits:** set a safety factor and the largest
displacement. Kernfield runs up to eight optimisations and returns the smallest mass that
keeps both. **Compare several volumes** calculates five parts. All parts of a run appear in
a chart of mass against stiffness; a click shows, exports or sends any of them to FEM.
**Further limits and 3D printing:**
- *Load direction tolerance:* loads may point up to the given angle to any side.
- *Buckling safety* and *lowest natural frequency*, the latter with an attached mass.
- *Calculate as FDM print:* print direction with the weaker layer bond, nozzle, perimeters
  and infill count for mass, stiffness and strength; members stay thick enough for all
  perimeters.
**Fixed:** FEM results of a part read from G-code or bgcode were drawn on voxel steps even
with **Show on the real part surface** on. They now appear on the smooth design the print
was made from, at its printed size. Kernfield also finds it for older imports if it is in
the project; otherwise it smooths the steps and says so. In the Topo-Opt results the
original is now the exact part instead of a smoothed grid.
Limits: a search takes several times as long as one run. Buckling and frequency are checked
after each optimisation, not optimised directly; walls of one or two grid cells come out too
stiff. Buckling is checked in the given load direction only. Loads from the part's own
weight are not included. Confirm the chosen part in FEM.

**1.13.10:** the FEM viewer can cut the part open. **Section** under the 3D view moves a plane
along x, y or z and shows the values inside; it also works on the deformed part and in the
large viewer. Results of a voxel mesh are painted on the real, smooth part surface instead
of the steps (switch under **Result display**). The calculation still uses the voxels, so
stresses right at the surface stay approximate.
**Fixed:** with several load cases the deformation slider did nothing in the view "Worst
value of all load cases". It now shows the shape of the load case that moves most.

**1.13.9:** several load cases count in FEM and Topo-Opt.
Until now both used only the load case on screen, so a part could come out lopsided
although the cases together were symmetric. Now every ticked load case is solved on its
own, and forces of different cases never cancel. FEM solves them in one run and shows the
worst value at every location or any single case. Topo-Opt builds one part for all cases,
checks the stress limit in each, and takes an optional weight per case. **Symmetry** can
force two equal halves.
**Check older results** that were meant for several load cases: tick the cases and run again.
Changes to loads are saved in the shown load case at once, and every run records its cases.
**Live view:** the Run page of Topo-Opt shows the shape of the current iteration, with
volume and stiffness, always open above the start button.
Limits: computing time grows with the number of cases. Nonlinear, modal and buckling runs,
models with bolts, bearings or contact, and different supports on the tetrahedral mesh
still solve only the shown case; the load page says so.

**1.13.8:** the preview of a printed part shows its real print lines, with the width and
layer height from the print file. Colours tell outer walls, inner walls and infill apart, and a
slider opens the part layer by layer. Faces are still picked on the averaged cells.
**FEM on single lines:** in the Mesh step, **Detail of the print** can give every print line
its own elements, one or two layers high, so the gaps of the infill stay open. A part of
120 × 95 × 40 mm has about 500,000 elements with two layers each and took 7 minutes and
4.2 GB in the VM. Its deflection was 4 % below the averaged cells (4.52 mm against 4.70 mm).
**Prints at another scale** are recognised, for example a model at half size: loads and
supports come along, forces keep their values, and the import says so.
Limits: a line is one element thick and bends slightly too stiffly, lines and layers count as
fully welded, single peaks at the edges of cells are not reliable stresses, and the layers
must lie across a main axis of the part.

**1.13.7:** the Topo-Opt STEP export writes smooth faces.
Curved areas become even spline surfaces without ripples, flat faces stay flat, and
round holes and rounded plate corners become exact cylinders. A typical part has about
1,000 faces instead of tens of thousands of triangles and can be cut and joined in
Fusion. Small ledges can be rounded by up to about 2 mm. Very fine lattices often have no
clean smooth body; Kernfield then writes flat facets and says so. The STL keeps its mesh.
Export older files again: some contained crossing faces, which stops cuts in CAD.
**Printed parts:** activate the part you sliced, then open its `.bgcode` or `.gcode` in
Geometry. Kernfield turns the print back onto the part, reads walls, infill and
filament, and takes over loads, supports, load cases and preserved faces. FEM then
uses the plastic content of every cell instead of a solid block. Packed `.bgcode` files
are now decoded without errors and arcs (G2/G3) are read; import earlier prints again.
Limits: infill stiffness is an estimate (density to the power of 1.5), layer strength is
checked only for parts built along a main axis, bolts and bearings must be set again,
and Topo-Opt treats the printed envelope as solid plastic.

**1.13.6:** when curved tetrahedra turn inside out at very
small CAD faces, Kernfield meshes again with straight element edges, still second
order, and says so in the Mesh step and in the result checks. Press fits need the
exact roundings; there the run stops with an explanation instead.
**Load paths** in Topo-Opt shows a rough live preview of the part while it runs.
The Design space page no longer asks for a FEM result this style does not need.
The traffic light in the toolbar shows its colours again.

**1.13.5:** the Topo-Opt STEP export writes a real solid. Before, the file held an
invalid triangle mesh that Fusion and other CAD programs could not open; export such
files again. Generative design and **Open in CAD** use the same writer: separate
pieces become separate bodies, cavities are kept, and a surface with gaps is refused
with a message.
Proposals now have the size of the original part; coarser grids and smoothing could
make them up to half a cell larger per side, so export affected parts again. **Export
3MF** writes the surface with its unit. STL stores no unit: choose millimetres when
importing it.

**1.13.4:** result pages stay responsive on large models. The project file is
written compactly, the 30-second recovery copy is made in the background and only
after a change, and the 3D views hold only the surface and redraw only what changed.
Topo-Opt smoothing keeps load, support and preserve faces with their holes and edges
on the original part; details finer than the voxel grid can stay approximate.
New Topo-Opt settings start with load paths. All loads and
moments show arrows; surface and point loads are told apart and can be converted.
**Check older FEM results:** “Auto-fix min-Z nodes” clamped the lowest layer in
addition to your own supports, which makes the part too stiff and stresses too low.
The first fixed support now switches it off; existing cases show a warning with a
button. Mesh and solve such cases again.

**1.13.3:** a bearing on a flat face is reported when it is
picked, with a fixed support as the alternative. A failed mesh shows its reason in Mesh
and Solve; a case counts as prepared only once `job.inp` exists. Meshing shows its
real step and node count. The iterative equation solver shows its error live with the
target, a trend, and the remaining time from the measured time per iteration; the old
remaining time was only derived from elapsed time.

**1.13.2:** STEP files can be edited in the CAD studio before they are tessellated.
**Edit in CAD first** in the STEP import opens every solid as its own exact body;
**Use as project geometry** then asks for the mesh quality. STEP parts already in
the project have **Edit in CAD** in Geometry. Files from 100 MB on need parts left
out first.

**1.13.1:** STEP files that stop early (interrupted export, copy or download) are
refused before the import with a clear message. Before, OpenCASCADE's syntax
error appeared after a long wait. This also covers the STEP import into CAD.

FEM for machine elements: exact meshes, contact, bolts, press fits, bearings,
rotation, temperature and load histories. Existing projects keep the voxel mesh
and their results.

## Mesh

- **Conforming tetrahedra (Gmsh).** Choose the mesh type on the Mesh page. Gmsh
  meshes the exact STEP surface in the compute environment. An STL works too,
  but its facets stay in the mesh.
- **Second-order elements** (C3D10) with mid-side nodes on the curved surface.
  First order remains selectable and shows a warning.
- **Local refinement** at picked faces, the outline of a selection or the edges
  between picked faces, each with its own size and transition.
- **Adaptive mesh.** Solve, estimate the error from the stress jumps between
  elements (Zienkiewicz–Zhu), refine, repeat. Stops at a target error, a number
  of passes or a node limit.
- **Mesh convergence study.** Three to six meshes, each in its own case folder,
  with Richardson extrapolation, a probe point and CSV export.

## Machine elements

- **Contact** between the parts of a STEP assembly: bonded, frictionless or with
  friction, per pair. Each part can have its own material; safety factors use
  the yield strength of the part.
- **Press fits**: draw both parts with the same nominal diameter and enter the
  interference. Joint faces that do not coincide are refused.
- **Bolts** M4–M30, 8.8 to 12.9: pick the face under the head and the thread.
  Kernfield tightens to the preload first, then applies the load, and reports
  bolt force, additional force and stress. The tightening torque is shown.
- **Bearings** as fixed or floating supports with optional stiffness. The seat
  may deform and tilt. Reaction forces are listed.
- **Centrifugal load** about a free axis or a coordinate system.
- **Temperature-dependent material** from EN 1993-1-2 (steel), EN 1999-1-2
  (aluminium) or an own table, including thermal expansion.

## Results and fatigue

- **Load history from CSV** (German or English number format) with rainflow
  counting after ASTM E1049, or an already counted spectrum.
- **Damage** after Miner: original, elementary or modified after Haibach.
- **Stress along a path** through picked or typed points: components, principal
  stresses, displacement, linearised section stress and CSV export.

## Limits

- Contact, bolts and bearings need tetrahedra; contact also needs a STEP
  assembly without left-out or mirrored parts.
- A bolt is an axial spring. Bending, thread stripping and settling need a
  separate check. Bolts are left out of modal and buckling analyses.
- Contact solves take several times longer; the direct solver uses one core on
  Apple silicon. A part held by friction alone may not converge.
- Round contact faces with play between them are solved as flat pieces. Use at
  least 36 elements per full circle there and check a finer mesh.
- One uniform temperature per analysis. The Eurocode factors are for structural
  steel and the lower bound of common aluminium alloys.
- Fatigue scales one static load case with the signal. Preload, press fits and
  contact do not scale that way.
- The error estimate covers the whole stress field. A peak at a sharp inner
  corner has no finite value on any mesh.
- "Generate mesh" builds the start mesh again; run the adaptive solve after
  changing loads.

Checks against closed solutions: [VALIDATION.md](VALIDATION.md).
