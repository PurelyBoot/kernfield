# Calculation-kernel audit (2026-11-29)

Scope: the existing calculation kernels of CFD, FEM, Thermal, Optimization,
Rocket/Propulsion, Formula Student and Gears — inputs, units, formulas, edge
cases and reference tests. New mission and aero-shape models are out of scope.
Reference cases and tolerances stay in [VALIDATION.md](VALIDATION.md); this file
records what was checked, what was fixed and what is still open.

A green unit test is not a proof of physical correctness: unit tests check the
formulas and the deck/pipeline against analytic or literature values. End-to-end
runs with OpenFOAM/CalculiX (Settings → Validation) were **not** run in this audit.

Follow-up 2026-12-02: no `ccx`, `simpleFoam` or `blockMesh` on PATH, in
`/opt/homebrew/bin` or `/usr/local/bin` (only the `OpenFOAMed.app` GUI and old
case logs exist). End-to-end runs therefore remain **not run**; all coverage
below is unit-level against analytic or independent references.

## Fixed (each with a reproducing test)

| Area | Defect | Fix | Test |
|---|---|---|---|
| FEM fatigue | S-N intercept used Shigley's shortcut a = (f·Sut)²/S_e, valid only for N_e = 10⁶. Aluminium/non-ferrous curves (N_e = 5·10⁸) gave S_f(10³) ≈ 65 % too high. | General a = f·Sut/(10³)^b | `FEMFatigueReferenceTests.testAluminiumSNCurveUsesGeneralIntercept` |
| Formula Student | Lateral load transfer multiplied a lateral **force** [N] by the sprung **mass** (unit error, ≈ m× too large); every corner hit the 0.65 grip floor. | a_y = F_y/m on the sprung mass | `FormulaStudentReferenceTests.testLateralLoadTransferDoesNotFloorGripInMildCorner` |
| Formula Student | Regen force used P/v; the battery limit is electrical, so wheel force is P/(η·v) (consistent with the drive side and the energy balance). | P/(η·v) | `…testMoreRegenIsNeverSlowerWhenMechanicalBrakesAreOff` |
| CFD | Transient Cd/Cl mean was a sample mean; with adaptive Δt (adjustTimeStep) short steps dominated. | Δt-weighted mean over the second half | `OpenFOAMSolverPipelineTests.testTransientTimeAverageWeightsByDeltaT` |
| Optimization | Two design-variable rows pointing at the same CAD parameter crashed `generateDesigns()` (duplicate dictionary key). | One parameter = one dimension; first row kept | `OptimizationStudyTests.testDuplicateParameterRowsDoNotCrashAndCountOnce` |
| Gears | Helix factor Y_β did not cap β at 30° (ISO 6336-3); β > 30° with ε_β < 1 gave a lower, non-conservative Y_β (e.g. β = 35°, ε_β = 0.73: 0.787 instead of 0.8175). | β ≤ 30°, ε_β ≤ 1, Y_β ≥ 0.75 | `GearLoadCapacityTests.testHelixFactorCapsHelixAngleAtThirtyDegrees` |
| Gears | Root stress used Y_FS of the `pinionTeeth` member only. In sun–planet meshes with a planet smaller than the sun (and speed-increasing pairs) the weaker tooth was skipped: sun 40 / planet 18 gave σF ≈ 10 % too low. | Y_FS = max of both members (same Ft, same material) | `GearLoadCapacityTests.testRootStressUsesTheWeakerToothOfThePair` |
| Topo-Opt | Protective radius counted dilation steps with the **largest** voxel edge. Voxel cells are not cubic (size/round(size/cell) per axis), so along finer axes the protected zone was shorter than requested (2 × 1 mm cells, r = 2 mm: 1 mm). | Steps from the smallest edge (conservative; cap of 4 steps unchanged) | `TopologyReferenceCaseTests.testProtectiveRadiusCoversFineAxisOfNonCubicVoxels` |

The first four fixes were made in the previous round and are verified here; the
gear helix factor was added in the first audit, the gear root-stress and Topo-Opt
radius fixes in the follow-up (2026-12-02).

## Checked per area

### CFD
- **Checked:** air ρ (ideal gas, 1.225 kg/m³ at 15 °C) and μ (Sutherland, μ₀ = 1.716e-5 at 273.15 K, S = 110.4 K); water ρ (Kell polynomial, 998.2 kg/m³ at 20 °C) and μ (Vogel form, 1.00e-3 Pa·s at 20 °C); Cp = p/(½U∞²) and Cp,t = Cp + (|U|/U∞)² for kinematic pressure; GCI after Roache (F_s = 1.25, observed order, Richardson); angle-of-attack rotation (proper rotation, nose-up); force re-normalisation by Aref; Δt-weighted transient mean.
- **References:** VALIDATION.md § CFD (GCI, force history, transient mean, Couette–Poiseuille, watertight geometry).
- **Gaps:** cube and sphere Cd are only end-to-end (not run here). Roughness mapping ks ≈ 2·Ra / Rz/2.5 is a rough rule; the literature spread is large (ks ≈ 2–6·Ra), no reference case. Mesh cell estimate is a heuristic, not validated.

### FEM
- **Checked:** Shigley S-N curve (now general intercept), Goodman/Gerber equivalent amplitude, Goodman safety factor, Miner sum; compressive mean not credited.
- **References:** Timoshenko/Euler–Bernoulli cantilever (static, self-weight, modal), Hooke rod, Shigley Ex. 6-2.
- **Gaps:** CalculiX itself is only checked end-to-end. No stress-concentration reference (voxel staircase holes). Fatigue uses von Mises with the sign of the mean factor — no multiaxial/critical-plane assessment.

### Thermal
- **Checked:** network assembly (conductance Laplacian, ambient and film conductance, flux), fixed temperatures, unanchored detection, backward Euler with exact final step, scaled partial pivoting.
- **References:** analytic heat balance, series resistances, Newton cooling, energy conservation; 3D field: wall, pin fin, volumetric source, lumped cube, restrained expansion.
- **Gaps:** no radiation; contact resistances only as user conductances; 3D field checked against the independent reference solver, CalculiX only end-to-end.

### Optimization
- **Checked:** full-factorial grid, Latin hypercube strata and reproducibility, constraint feasibility, Pareto dominance (min/max), volume by divergence theorem, face remap.
- **Gaps:** sampling only (no gradient or surrogate optimiser); per-design CFD/FEM accuracy inherits the module limits.

### Rocket / Propulsion
- **Checked:** isentropic area–Mach and pressure ratio; supersonic Mach inversion (bisection 1…20); Cf = momentum + (pe − pa)/pc·ε; ṁ = Pc·At/c*; Pc-from-thrust inverts the same equation; R from c* and γ for the exit velocity; US Standard Atmosphere 1976 layer constants; Summerfield separation 0.4·p∞; trapezoidal impulse and propellant mass.
- **References:** NACA 1135, Braeunig propellant table, RS-25 data, Rao bell, Pack shock cells, Sod tube, standard atmosphere.
- **Gaps:** frozen γ and c* per propellant pair (O/F does not change them); no CEA/equilibrium chemistry; ideal nozzle without losses (RS-25 Isp ≈ +4 %); above 84.852 km the atmosphere is an exponential approximation.

### Formula Student
- **Checked:** skidpad radius (15.25 + 21.25)/4 = 9.125 m, friction circle, aero forces (ρ = 1.225), motor force T·i·η·n/r, power force P·η/v, braking axle limits with longitudinal transfer, lateral transfer units (fixed), regen efficiency (fixed), torque-curve interpolation.
- **References:** steady skidpad v = √(μgR), FSG result band, grip monotonicity.
- **Gaps:** point-mass model; lateral transfer is a soft demerit (max 35 %), not a tyre load-sensitivity model; no wheel-spin transients; no measured lap reference.

### Gears
- **Checked:** Willis ratios (simple and compound planetary) and torque split; transverse contact ratio (external/internal, addendum = mₙ); Z_H, Z_E = 189.8, Z_ε, Z_β = √cos β, Y_β (fixed), Y_ε; tangential force 2000·T/d; planet load sharing; compound planet force transfer F₂ = F₁·d₂/d₃; assembly condition (z_s + z_r)/N; tip clearance between planets; undercut limit 2/sin²α.
- **Checked (follow-up):** Z_H formula equals the ISO form √(2 cos β_b cos α_wt / (cos² α_t sin α_wt)) for x = 0; Z_ε for ε_β < 1 and ≥ 1; internal-gear contact term (u − 1)/u; compound torque split −z₁z₃/(z₂z_r) against the basic ratio; units Ft [N] = 2000·T[N·m]/d[mm], σ [MPa] (module scaling σF ∝ 1/m², σH ∝ 1/m); root stress now on the weaker member.
- **References:** ε_α = 1.557, Z_H = 2.495, Hertz pitch-point stress, Y_FS, Willis, module scaling.
- **Gaps:** simplified ISO 6336 (K_V = K_Hβ = K_Hα = 1, x = 0, DIN 3990 Y_FS) — adding them needs speed, accuracy grade and mesh stiffness as new inputs (UI/persistence change, not done); the ring's own root stress is not evaluated (Y_FS = 3.4 is never critical against the planet with the same material); Y_ε uses ε_α instead of ε_αn = ε_α/cos²β_b (conservative for helical gears); Z_β = √cos β follows DIN 3990 / ISO 6336-2:2006 — ISO 6336-2:2019 lists a modified Z_β, formula not verified here (standard not available); no life factors Z_NT/Y_NT; no KISSsoft comparison case.

### Generative Design
- **Checked:** mm → m grid conversion (×1e-3), C3D8 elasticity matrix (shear term G = E/2(1+ν) with engineering strain), von Mises from the six stress components, mass = n·V_cell·ρ; existing references (independent C3D8 solver, Timoshenko, top88, FD gradients, filter rules) re-run green.
- **New reference:** uniaxial bar with symmetry supports and consistent traction — exact σ_vM = F/A in every element, δ = FL/EA, lateral −νσb/E (1e-6), `GenerativeDesignReferenceTests.testUniaxialBarGivesExactStressAndElongation`.
- **Gaps:** element-centre stress on a staircase surface is only indicative; CalculiX check of a result ("Check in FEM") not run end-to-end.

### Topo-Opt
- **Checked:** allowable = Rp/SF (UI slider SF 1–4), overload guard 2 %, threshold clamp 0.02…0.95, m → mm mapping of FEM nodes, protective neighbourhood (fixed for non-cubic voxels), floor 5 %.
- **References:** fully stressed bar, linear stress envelope, sphere volume of the smooth export, protective radius on non-cubic voxels.
- **Gaps:** heuristic stress-peel, not an optimiser: stresses are not redistributed; every proposal needs a new FEM solve. Nearest-node stress mapping searches only the 3 × 3 × 3 neighbouring hash cells.

## Not checked in this audit
- End-to-end validation runs (OpenFOAM, CalculiX): solvers not installed on the audit machine (2026-12-02).
- CAD geometry kernel (handled in the CAD task).
