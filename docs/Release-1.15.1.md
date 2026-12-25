# Kernfield 1.15.1 · Build 1

**Materials database, and two CFD fixes.**

**Materials.** One library for FEM, optimisation, heat, CFD, gears and laminates.
- *Own materials and collections:* for this project only or for every project on this Mac. Pass a
  collection on as a file. A project carries copies of the library materials it uses.
- *Source and kind of every value:* minimum, 5 % fractile, mean, measured, typical or estimate.
  Several values per property can be on record; you choose which one is used. FEM shows a hint
  when the yield strength is not a guaranteed minimum.
- *Delivery conditions:* heat treatment or thickness range as a state of the material, selectable
  everywhere, for example 42CrMo4 +QT 40–100 mm.
- *Temperature:* own tables for E, Rp, Rm, α, k and c, used by FEM and heat conduction.
- *Direction-dependent materials:* shear moduli and Poisson ratios per direction; impossible
  combinations are reported.
- *Stress–strain and S–N curves:* paste them from a spreadsheet. The fatigue check follows a
  measured S–N curve.
- *Tensile tests:* import machine exports (CSV, text). Kernfield calculates E, Rp0.2, Rm and
  elongation, and mean, scatter and 5 % fractile of the series.
- *Compare and select:* property maps after Ashby and a ranking by goal and requirements, also
  taken from the FEM result. Materials with missing values are listed separately.
- New in the catalog: titanium Ti-6Al-4V and PEEK.

**Fixed**
- A flow case in which the whole geometry is one rotating part now meshes and solves.
- *Check cell quality* did not work with OpenFOAM 13. It now runs on the Mac.

**Good to know**
- Catalog values without a standard behind them are handbook midpoints and marked as typical.
  The catalog contains no prices and no curves; enter your own.
- UD laminates in the catalog now have typical shear moduli instead of an estimate that
  was too stiff. FEM results with direction-dependent stiffness of these two are marked outdated.
- The tensile test evaluation was checked with calculated curves, not yet with files of real
  testing machines.
- The selection compares material values only, not shape, joining, corrosion or availability.
