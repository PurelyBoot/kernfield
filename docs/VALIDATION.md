# Validation and module maturity

A module's badge (`ModuleMaturity`) says how far its results have been checked.

| Level | Criteria |
|---|---|
| **alpha** | Experimental. The workflow may be incomplete. |
| **beta** | 1. The workflow is complete from input to result to export, and its state is saved with the project.<br>2. At least two reference cases (analytic or literature) run as unit tests with a stated tolerance and are listed below.<br>3. Invalid input gives a clear message instead of a crash or a silent wrong result.<br>4. Known limits are listed in ARCHITECTURE.md. |
| **stable** | Beta, plus reference cases that run end-to-end with the real solver (OpenFOAM, CalculiX), are reproducible from the app (Settings → Validation) and stay within tolerance. Stable modules show no badge. |

Every module section below lists its reference cases as *case · reference ·
tolerance · test*.

## CFD

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Cube face-on, 100 mm, 20 m/s, simpleFoam k-ω SST | Hoerner: Cd ≈ 1.05 | ±15 % | Settings → Validation (`cfd.cube`), end-to-end OpenFOAM |
| Sphere, laminar, Re = 100 | Schiller–Naumann: Cd = 1.09 | ±10 % | Settings → Validation (`cfd.sphere.laminar`), end-to-end OpenFOAM |
| Heated aluminium sphere, laminar, Re = 100, Pr = 0.71: Nusselt number | Whitaker: Nu = 6.62 | ±10 % | Settings → Validation (`cfd.heat.sphere`), end-to-end OpenFOAM |
| Laminar pipe Ø 20 × 400 mm, Re = 100: pressure loss | Hagen–Poiseuille plus inlet loss (Chen 1973) | ±5 % | Settings → Validation (`cfd.pipe.laminar`), end-to-end OpenFOAM |
| Turbulent pipe Ø 50 × 2000 mm, Re = 10⁵: pressure loss | Prandtl–Kármán λ = 0.0180 plus developing profile | ±15 % | Settings → Validation (`cfd.pipe.turbulent`), end-to-end OpenFOAM |
| Radiator core in free flow, K = 1 | actuator disc: v = U/(1 + K/4) = 8 m/s | ±5 % | Settings → Validation (`cfd.radiator`), end-to-end OpenFOAM |
| Smooth disc, 6000 rpm: torque with MRF against moving wall | ratio 1 | ±5 % | Settings → Validation (`cfd.mrf`), end-to-end OpenFOAM |
| NACA 2412 wing, aspect ratio 3, 0° and 4°: lift slope | Helmbold: 3.36 per rad | ±15 % | Settings → Validation (`cfd.wing.liftslope`), end-to-end OpenFOAM |
| Forces per assembly: sum over all parts, 0.5 million cells with wing, wheel and radiator | OpenFOAM `forceCoeffs`: Cd 0.8293, Cl −0.1352 | 0.01 % | run on OpenFOAM 13, 25 December 2026; unit tests `CFDPartForcesTests` |
| Lost flow power, plane Poiseuille flow | Q·Δp | ±1 % | `CFDLossAndFanCurveTests.testLostPowerIsFlowTimesPressureDrop` |
| Grid convergence index | Roache: second-order data give p = 2 and the exact extrapolation | 1e-9 | `CFDStudyTests.testGridConvergenceIndexFollowsRoache` |
| Force history across continued runs | segments joined without duplicates | exact | `OpenFOAMSolverPipelineTests.testContinuedRunJoinsForceSegmentsAndStartsFromLatestTime` |
| Time-averaged transient forces | sinusoid around a known mean | ±0.005 | `OpenFOAMSolverPipelineTests.testTransientCaseReportsTimeAverageOverSecondHalf` |
| Couette–Poiseuille channel (analytic u(y), both wall speeds) | plane Couette–Poiseuille superposition | exact (unit) | `CFDChannelIntegrationTests` / `CFDWorkflowAndTurbulenceTests` (case files + profile; OpenFOAM smoke not gated here) |
| RANS start fields kEpsilon / SpalartAllmaras | ε / ν̃ + wall functions, schemes, RASModel | exact (unit) | `CFDWorkflowAndTurbulenceTests` |

The RANS tolerances reflect what k-ω SST achieves for bluff bodies; they are
not a statement about wings or streamlined bodies, where differences between
RANS models are larger. kEpsilon and SpalartAllmaras write their start fields and
are offered in the UI; end-to-end Cd checks still use k-ω SST.

### CFD geometry preparation

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Box with one missing face | closed, V = 1000 mm³, filled area = 1/5 of the surface | 1e-6 | `WatertightGeometryTests.testOpenBoxIsClosed` |
| Two STEP boxes sharing a face | fused into 1 closed solid, V = 3000 mm³ | 1 mm³ | `WatertightGeometryTests.testTouchingSTEPBodiesAreFusedExactly` |
| Body resting on a fixed ground, cell size 10 mm, height 48 mm | floor raised by cellSize/16 = 0.625 mm, capped at 2 % of the height; a body above the floor is unchanged | 1e-12 mm | `GroundContactTests.testFloorIsRaisedIntoABodyRestingOnIt` |
| Real STEP (opt-in via `TEST_RUNNER_KERNFIELD_FUSE_STEP`/`_STL`) | fewer problem edges after fusing | — | `WatertightGeometryTests.testRealSTEPIfProvided` |

### Heat transfer results with OpenFOAM 13 (25 December 2026)

| Case | Result | Reference | Deviation |
|---|---|---|---|
| Heated sphere, Re = 100 | Nu 6.74 | Whitaker 6.62 | 1.8 % |
| Laminar pipe Ø 20 × 100 mm, wall at 60 °C, developing flow | Nu 8.17 | Baehr–Stephan 8.08 | 1.1 % |
| Same pipe, 2 W in the wall, outside cooled with 20 W/(m²·K) | 0.699 W to the air, 1.301 W outside | sum 2 W | 0.01 % |
| Aluminium block 100 × 60 × 20 mm, 50 W, 20 m/s, k-ω SST | 49.3 W reach the air | 50 W | 1.5 % |
| Same block as half model | 48.9 W, h 101 instead of 97 W/(m²·K) | 50 W | 2.2 % |
| Two bodies, one turning in a rotating air zone, 55 W | 54.0 W reach the air | 55 W | 1.8 % |
| Two bodies on fixed ground, two materials, Spalart–Allmaras | 74.2 W to the air, 75.3 W out of the bodies | equal | 1.5 % |
| Turbulent pipe Ø 20 × 100 mm, Re = 20,500, k-ω SST, y⁺ < 1 | Nu 60.6 | Gnielinski with entry length 69.6 | 13 % |

The gap between both sides of the wall comes from two meshes that do not match at edges; it
shrinks with finer cells. The correlation for the turbulent pipe is itself only good to about
10 %, and more so for a pipe five diameters long.

### CFD results with OpenFOAM 13 (22 December 2026)

| Case | Result | Reference | Deviation |
|---|---|---|---|
| Cube | Cd 1.112 | 1.05 | 5.9 % |
| Laminar pipe | 0.347 Pa | 0.345 Pa | 0.5 % |
| Turbulent pipe | 409.7 Pa | 426.6 Pa | 4.0 % |
| Radiator core | 7.97 m/s | 8 m/s | 0.35 % |
| MRF disc | 0.964 | 1 | 3.6 % |
| Sphere, laminar | Cd 1.115 | 1.092 | 2.2 % |
| Wing lift slope, 20 mm base cells | 3.28 per rad | 3.36 per rad | 2.3 % |

The y⁺ of the turbulent pipe (17.3) agrees with the value from pipe friction
and first-cell height (17.5).

The radiator case first failed: 9.17 m/s with a run that stopped on Cd/Cl
alone, then 7.56 m/s. The case now switches off the cross-flow blocking,
because the actuator-disc theory has no side force, and the core flow decides
when a run ends.

**Lift needs a fine mesh.** With 40 mm base cells (5 to 10 mm along the 200 mm
chord, 1.0 million cells) the same wing gave a slope of 1.72 per rad, 49 % too
low, although the lift at 0° looked plausible. The case now uses 20 mm (3.2
million cells). Only these two meshes were compared, so mesh independence is
not shown.

`CFDBodyResolution` turns this into a rule: base cells of 1/10 of the length for
bodies thinner than 0.3 of it, 1/5 otherwise (`CFDBodyResolutionTests`).

**Known failure: sphere at Re = 1.4·10⁵.** k-ω SST gives Cd 0.243, the
measured subcritical value is 0.47 (Achenbach 1972), 48 % too low. The likely
cause is that the model has a turbulent boundary layer from the nose on, while
the real one separates laminar. Round bodies in this Reynolds range therefore
get too little drag. This case was replaced by the laminar sphere, which checks
the drag evaluation but not this limitation. Kernfield warns at Re 10⁴ to 3·10⁵.

The Langtry–Menter transition model (`kOmegaSSTLM`) was tried by hand on a
wall-resolved mesh (y⁺ ≈ 1, 0.59 million cells):

| Run | Cd |
|---|---|
| k-ω SST, second order, steady, stopped after 228 iterations | 0.20, still falling |
| Transition model, first order, steady | 0.21, converged |
| Transition model, second order, steady | mean 0.41 over iterations 200–900, but 0.31 to 0.53 between blocks of 100 |
| Transition model, time-accurate | unstable |

The second-order mean points in the expected direction and supports the cause
above, but it is not settled and depends on the scheme. The model is therefore
not offered in the app.

Errors these runs found, present up to 1.10.10: the automatic wind tunnel was
far too low for flat bodies (170 mm for a wing of 200 mm chord), and the torque
of rotating parts was not found because OpenFOAM 13 writes `forces.dat`.

## FEM

End-to-end cases (`FEMValidationCases`, Settings → Validation): a 200 × 20 × 20 mm
steel bar (E = 210 GPa, ν = 0.3, ρ = 7850 kg/m³) is written as STL, its end
faces are picked with the face picker, and the normal pipeline runs: voxel hex
mesh (2 mm, C3D8) → job.inp → CalculiX → FRD. The unit tests run the same
pipeline up to job.inp and solve the deck with an independent C3D8 solver
(`FEMReferenceHexSolver`: full 2×2×2 integration as in CalculiX, Gauss-point
stresses extrapolated to the nodes), so they check meshing, face mapping and
load distribution but not CalculiX itself.

| Case | Reference | Tolerance | Test (unit · end-to-end) |
|---|---|---|---|
| Cantilever, 1 kN end load: tip deflection 0.960 mm | Timoshenko beam, w = FL³/3EI + FL/(κGA), κ = 5/6 | 5 % (unit test: −1.3 %) | `FEMReferenceCaseTests.testCantileverDeflectionMatchesTimoshenko` · `fem.cantilever.deflection` |
| Cantilever, 1 kN end load: bending stress at mid-span, top face, 75 MPa | Euler–Bernoulli, σ = M·c/I | 5 % (−1.6 %) | `…testCantileverBendingStressMatchesBeamTheory` · `fem.cantilever.stress` |
| Cantilever under its own weight: tip deflection 2.20 µm | w = qL⁴/8EI, q = ρgA | 5 % (−0.5 %) | `…testCantileverSelfWeightDeflection` · `fem.cantilever.gravity` |
| Tension rod, 10 kN: elongation 23.8 µm | Hooke, ΔL = FL/EA | 3 % (+0.03 %) | `…testTensionRodElongationMatchesHooke` · `fem.rod.elongation` |
| Tension rod, 10 kN: axial stress 25 MPa | σ = F/A | 3 % (0.0 %) | `…testTensionRodStressIsForceOverArea` · `fem.rod.stress` |
| Round bar Ø 20 × 100 mm, 100 N·m torque about the axis of a cylindrical system fitted to the lateral face, distributed tangential traction: rate of twist 4.52 °/m | Saint-Venant, θ′ = M/(G·I_p) | 5 % (−3.9 %) | `…testTorsionRateOfTwistMatchesSaintVenant` · `fem.torsion.twist` |
| Same bar: shear stress at r = R/2, mid-span, 31.8 MPa | τ = M·r/I_p | 5 % (−3.9 %) | `…testTorsionShearStressMatchesMrOverIp` · `fem.torsion.stress` |
| Column 400 × 20 × 10 mm, one end clamped: buckling factor | Euler, F = π²EI/(4L²) | 5 % | end-to-end only · `fem.buckling.euler` |
| Cantilever 400 × 20 × 10 mm, F·L²/EI = 1: tip deflection 0.30172 L | elastica (Mattiasson 1981) | 5 % | end-to-end only · `fem.elastica.deflection` |
| Tension rod above yield: strain | bilinear hardening, E_t = E/10, finite strain | 5 % | end-to-end only · `fem.plastic.rod` |
| Printed rod pulled along the build direction: strain | ε = F/(E₃A) | 3 % | end-to-end only · `fem.orthotropic.rod` |

The last four cases exist only for CalculiX; the unit tests (`FEMNonlinearTests`)
check the written input and the reading of results.

**Run with CalculiX 2.21 on the Kernfield VM (arm64, 22 Dec 2026):**

| Case | Computed | Expected | Deviation |
|---|---|---|---|
| `fem.cantilever.deflection` | 0.9526 mm | 0.9598 mm | 0.8 % |
| `fem.cantilever.stress` | 75.01 MPa | 75 MPa | < 0.1 % |
| `fem.cantilever.gravity` | 2.201 µm | 2.200 µm | < 0.1 % |
| `fem.rod.elongation` | 23.83 µm | 23.81 µm | 0.1 % |
| `fem.rod.stress` | 25.00 MPa | 25 MPa | < 0.1 % |
| `fem.torsion.twist` | 4.341 °/m | 4.516 °/m | 3.9 % |
| `fem.torsion.stress` | 30.59 MPa | 31.83 MPa | 3.9 % |
| `fem.modal.cantilever1` | 52.32 Hz | 52.22 Hz | 0.2 % |
| `fem.modal.cantilever2` | 327.0 Hz | 327.3 Hz | 0.1 % |
| `fem.modal.freefree1` | 331.6 Hz | 332.3 Hz | 0.2 % |
| `fem.buckling.euler` | 5.408 | 5.397 | 0.2 % |
| `fem.elastica.deflection` | 120.4 mm | 120.7 mm | 0.3 % |
| `fem.plastic.rod` | 0.3895 % | 0.3916 % | 0.5 % |
| `fem.orthotropic.rod` | 0.1042 % | 0.1042 % | < 0.1 % |
| `thermal.wall`, `.fin`, `.source` | 226.0, 80.1, 45.0 °C | same | < 0.1 % |
| `thermal.lumped` | 49.60 °C | 49.43 °C | 0.3 % |
| `thermal.stress` | 127.8 MPa | 126 MPa | 1.4 % |

This run found two errors that unit tests cannot see:

- **Multithreaded SPOOLES is wrong on arm64.** The direct solver of Ubuntu's
  `calculix-ccx` returned random wrong results with 4–10 threads and no message
  (the same static deck: 2.2, 10, 97, 100 or 133 mm; exact: 133 mm). Runs on
  Apple silicon with Kernfield up to 1.10.10 are affected and have to be
  repeated. The factorisation now uses one core there; assembly, result
  recovery and the iterative solver were exact with 8 threads and keep them.
- **Free parts gave no eigenmodes.** The rigid-body bound was written as the
  upper frequency limit. The six rigid-body modes are now requested on top and
  left out when reading.

To repeat the runs from the command line:
`TEST_RUNNER_KERNFIELD_REFERENCE_CASES="fem.,thermal." xcodebuild test … -only-testing:"Kernfield - Open Engineering WorkbenchTests/RealSolverReferenceTests"`.

### Tetrahedra and machine elements (1.13)

`FEMLiveSolverTests` and `FEMLiveModelTests` build a STEP part with Gmsh, mesh it
with C3D10, solve with CalculiX 2.21 on the Kernfield VM and compare with closed
solutions (23 Dec 2026):

| Case | Reference | Deviation |
|---|---|---|
| Rotating disc on a bearing, 10 000 rpm: hoop stress at bore and rim | plane stress disc | < 0.1 % |
| Bolt M8, 10 kN preload: clamping force between the plates | equilibrium | −0.1 % |
| Shaft on fixed and floating bearing: reactions | statics | < 0.1 % |
| Blocked thermal expansion at 300 °C, EN 1993-1-2 modulus | σ = E(T)·α·ΔT | < 0.1 % |
| Cantilever meshed from an STL: tip deflection | Timoshenko | −0.8 % |
| Two bonded halves: first bending frequency | Euler–Bernoulli | +0.3 % |
| Press fit, three variants: contact force | Lamé | −1.8 to +3.0 % |
| Press fit, three variants: hoop stress at the outer hub surface | Lamé | −2.2 to −2.7 % |
| Plate with a hole (d/W = 0.25), adaptive mesh: peak stress | Peterson, K = 2.42 | −1.1 % |
| Same plate: mean stress in the ligament | F/A | +0.8 % |

The press-fit variants are the plain joint, one with a turned seam and swapped
part order, and one with a shaft 10 mm longer than the hub. They exist because an
early version was off by −31 % when the nodes of both parts did not match:
CalculiX splits the round master face into flat pieces, and that shape error is
as large as the interference. Touching faces now share one mesh, and a press fit
whose faces do not coincide is refused.

Unit tests (`FEMMechanicalTests`) cover rainflow counting against the example of
ASTM E1049-85, the Miner slopes, path values and linearised bending on a known
field, Richardson extrapolation, VDI 2230 preload and torque formulas and
temperature interpolation.

Repeat with `TEST_RUNNER_KERNFIELD_LIVE_FEM=<Mac mount path> xcodebuild test …
-only-testing:"Kernfield - Open Engineering WorkbenchTests/FEMLiveSolverTests"`.

### Modal analysis

Same pipeline with a `*FREQUENCY` step; a free part gets a lower frequency bound of
1 Hz so the six rigid-body modes stay out of the result. The unit tests solve the
deck with subspace iteration on consistent mass (`FEMReferenceHexSolver.eigenfrequencies`).
Bar 400 × 20 × 10 mm, bending about the thin side, f = (βL)²/(2πL²)·√(EI/ρA).

| Case | Reference | Tolerance | Test (unit · end-to-end) |
|---|---|---|---|
| Cantilever, 1st bending frequency 52.2 Hz | Euler–Bernoulli, βL = 1.8751 | 3 % (unit test: +1.3 %) | `FEMReferenceCaseTests.testCantileverFirstEigenfrequency` · `fem.modal.cantilever1` |
| Cantilever, 2nd flat-wise bending frequency (mode 3) 327 Hz | βL = 4.6941 | 5 % (+1.0 %) | `…testCantileverSecondFlatwiseEigenfrequency` · `fem.modal.cantilever2` |
| Free-free bar, 1st elastic frequency 332 Hz | βL = 4.7300 | 5 % (+0.9 %) | `…testFreeFreeBarFirstElasticEigenfrequency` · `fem.modal.freefree1` |

The first-order hexes are slightly stiff in bending (5 cells over 10 mm), so the
frequencies come out ~1 % high. Eigenvalue table and mode-shape parsing:
`testModalResultsReadFrequenciesAndShapes`; rigid-body bound:
`testModalDeckOfAFreeBarRequestsRigidBodyModesOnTop`.

### Fatigue

Post-processing of the static result (`FEMFatigue`): S-N curve after Shigley
(S_f = a·N^b between 10³ cycles and S_e), mean-stress correction (Goodman,
Gerber) and Palmgren–Miner over load blocks.

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| 1050 HR steel, Sut = 90 kpsi, S'e = 45 kpsi, f = 0.86: a = 133.1 kpsi, b = −0.0785, S_f(10⁴) = 64.6 kpsi, N(55 kpsi) = 77 500 | Shigley, *Mechanical Engineering Design* (9th ed.), Example 6-2 | 1 % | `FEMFatigueReferenceTests.testShigleyExampleStressLife` |
| Goodman safety factor and equivalent amplitude, Gerber | 1/n = σa/Se + σm/Sut; σar = σa/(1 − σm/Sut) | 1e-12 | `…testGoodmanLine` |
| Two blocks at half their lives | Miner, D = Σ n/N = 1 | 1e-9 | `…testMinerSumOfTwoBlocks` |

Material without Rm or fatigue data gives a message; steels without σ_W are
estimated (S'e = 0.5·Rm) and flagged (`testMaterialWithoutDataGivesAMessage`).

Pipeline checks: the voxel mesh has the bar's true size
(`testVoxelMeshKeepsTheBarDimensions`), the clamp holds only the end face
(`testSupportOnlyHoldsTheEndFace`), thin walls survive voxelization
(`testThinWallSurvivesCentreClassification`), settings round-trip
(`testAnalysisSettingsRoundTrip`) and an unreachable load face gives a message
(`testUnreachableLoadFaceGivesAMessage`).

Found and fixed while setting these up: the voxelizer grew every part by about
one cell (surface stamping plus dilation), support and load faces took nodes up
to 15 mm deep along the side walls, and the point–triangle distance used for
face mapping had a sign error near triangle edges. Before the fixes the
cantilever came out roughly 40–50 % too stiff (estimate). Stair-stepped voxel
holes do not give a reliable peak stress; use tetrahedra there.

## Thermal

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Heated body with ambient conductance | Q = G·ΔT | 1e-9 K | `ThermalNetworkSolverTests.testHeatedBodyMatchesAnalyticalHeatBalance` |
| Composite wall (aluminium, insulation, convection) | series resistances (Incropera, ch. 3) | 1e-9 K | `ThermalReferenceTests.testCompositeWallMatchesSeriesResistances` |
| Newton cooling, τ = C/G | T∞ + (T₀ − T∞)·e^(−t/τ) | 0.1 K at every sample | `ThermalReferenceTests.testTransientHistoryFollowsNewtonCooling` |
| Closed two-body network | energy conservation | 1e-8 J/K·K | `ThermalNetworkSolverTests.testTransientClosedNetworkConservesThermalEnergy` |

### 3D field (CalculiX)

End-to-end cases (`ThermalValidationCases`, Settings → Validation): a box STL
gets its conditions on faces picked like the face picker does, then voxel mesh →
CalculiX `*HEAT TRANSFER` (DC3D8) or `*COUPLED TEMPERATURE-DISPLACEMENT` (C3D8)
→ NDTEMP from job.frd. The unit tests run the pipeline up to job.inp and solve
the deck with the independent reference solver (`FEMReferenceHexSolver`:
consistent capacity, exact bilinear film matrices, backward Euler), so they
check meshing, face mapping, flux and film distribution, but not CalculiX itself.

| Case | Reference | Tolerance | Test (unit · end-to-end) |
|---|---|---|---|
| Wall 100 mm, 10 kW/m² in, h = 50 W/(m²·K) out: hot side 226.0 °C | 1D conduction, T = T∞ + q·(1/h + L/k) | 0.5 % (unit test: 0.0 %) | `ThermalFieldReferenceTests.testWallWithFluxAndConvection` · `thermal.wall` |
| Pin fin 100 × 10 × 10 mm, base 100 °C, h = 25 W/(m²·K): tip 80.1 °C | fin with convective tip, θ_L/θ_b = 1/(cosh mL + (h/mk)·sinh mL) (Incropera eq. 3.75) | 2 % (0.0 %) | `…testPinFinTipTemperature` · `thermal.fin` |
| Bar 100 mm, q̇ = 1 MW/m³, both ends 20 °C: peak 45 °C | T_max = T₀ + q̇L²/(8k) | 1 % (0.0 %) | `…testVolumetricSourcePeakTemperature` · `thermal.source` |
| Aluminium cube 20 mm cooling 100 → 20 °C, h = 50 W/(m²·K): T(τ) = 49.4 °C | lumped capacitance (Bi ≈ 0.001), T∞ + (T₀ − T∞)/e | 2 % (+0.3 %, backward Euler with Δt = τ/100) | `…testLumpedCubeCoolsWithTimeConstant` · `thermal.lumped` |
| Steel bar 400 × 20 × 20 mm clamped at both ends, +50 K: axial stress 126 MPa | restrained expansion, σ = E·α·ΔT | 3 % (+1.4 %: the clamped end faces also block the lateral expansion; +2.9 % at 200 mm, +5.7 % at 100 mm) | `…testRestrainedThermalExpansionStress` · `thermal.stress` |

Deck structure (`testDeckUsesHeatElementsAndFilmFaces`, `testTransientDeckAndCoupledDeck`),
FRD temperature blocks per time (`testTemperatureBlocksAreReadPerTime`), settings round
trip and messages for invalid input (no temperature reference, missing k, thermal
stress without a clamp) are tested as well.

## Topo-Opt

Topo-Opt removes surface material whose original von Mises stress (with the
protective radius) is below a fraction of σ_allow = Rp/SF. For closed-form
stress fields the retained volume is therefore known exactly.

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Fully stressed bar, uniform σ = 0.8 σ_allow, threshold 0.4 | fully stressed design: nothing underused, V/V₀ = 1 | exact | `TopologyReferenceCaseTests.testFullyStressedBarKeepsAllMaterial` |
| Protective radius 2 mm on non-cubic 2 × 1 × 1 mm voxels | zone reaches ≥ r along every axis, never lowers stress | exact | `…testProtectiveRadiusCoversFineAxisOfNonCubicVoxels` |
| Bar with cantilever stress envelope σ(x) = σ_allow·(L − x)/L, threshold 0.4 | underused for x > 0.6 L, V/V₀ = 0.6 | 1 % | `…testLinearStressEnvelopeRemovesTheUnderusedEnd` |
| Smooth export surface of a voxel sphere, R = 20 mm, 1 mm voxels | V = 4/3·πR³ | 2 % | `…testSmoothSurfaceKeepsTheSphereVolume` |

Invalid input (no yield strength, original stress already above the allowable)
gives a message (`…testInvalidInputIsRejectedWithAMessage`), settings with
preserve faces round-trip (`…testSettingsRoundTrip`). The proposal itself is not
a validated design: it must be meshed and solved again in FEM ("Check in FEM").

The bionic optimiser (`TopologyBionicOptimizerTests`) is checked for material on the
load paths, more volume when overstressed, a closed smooth surface and
termination. Its element stiffness and compliance are those of Generative Design below.

## Generative Design

Density-based topology optimisation (SIMP, compliance minimisation under a
volume constraint, OC update, density filter, Heaviside continuation) on the
voxel design space, with the density field passed through a manufacturing
filter: band chains along the tool axis (3-axis), ray accessibility over the
allowed tool directions (5-axis), Langelaar's layer-wise AM filter (SLM). The
inner loop uses Kernfield's own voxel FE solver (8-node bricks, 2 × 2 × 2
Gauss points; sparse Cholesky for small grids, CG with a Galerkin multigrid
V-cycle for large ones). Post-processing enforces each process rule exactly on
the grid and reports it.

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Voxel solver vs. independent C3D8 solver, cantilever 12 × 3 × 4 bricks | `FEMReferenceHexSolver` (Cholesky) on the same CalculiX deck | 1e-6 of max \|u\| | `GenerativeDesignReferenceTests.testVoxelSolverMatchesReferenceHexSolver` |
| Multigrid CG vs. direct factorisation, 48 × 10 × 10, stiffness contrast 1e-6 in a third of the elements | direct sparse Cholesky | 1e-5 | `…testMultigridSolveMatchesDirectSolveWithStiffnessContrast` |
| Uniaxial bar 6 × 2 × 3 bricks, symmetry supports, consistent end traction | σ_vM = F/A in every element, δ = FL/EA, lateral −νσb/E | 1e-6 | `…testUniaxialBarGivesExactStressAndElongation` |
| Cantilever L/h = 10, 80 × 8 × 8 bricks, tip load | Timoshenko beam w = FL³/3EI + FL/κGA | 3 % (full integration locks slightly; currently −1.7 %) | `…testCantileverTipDeflectionMatchesBeamTheory` |
| MBB half-beam 60 × 20, V = 0.5, p = 3, rmin = 1.5, density filter | top88 (Andreassen et al. 2011), literal port in the tests | compliance 0.5 %, mean \|Δρ\| ≤ 0.01, pattern 98 %, iterations ± 5 | `…testMBBBeamMatchesTop88` |
| Cantilever 40 × 20, tip load, V = 0.4, p = 3, rmin = 1.5 | top88 | as above | `…testCantileverMatchesTop88` |
| MBB beam on the 3-D voxel solver (one brick layer) | top88 plane-stress layout | 90 % of elements, compliance 10 % | `…testMBBBeamOnVoxelSolverReproducesThePlaneLayout` |
| Adjoint sensitivities of every chain (filter + Heaviside, overhang ±axes, accessibility, all four pocket strategies) | central finite differences | 1e-5 relative | `…testDesignChainGradientsMatchFiniteDifferences` |
| Extrusion (through pockets), all six tool axes | ρ constant along the tool axis | exact | `…testExtrusionFilterGivesAnExtrudableField` |
| Casting chain (floor, stepped pockets), ± tool axis | density non-increasing towards the tool; floor solid; no void hidden from the tool | exact | `…testCastingChainHasNoUndercuts` |
| Overhang stencil on cubic cells | 45° → 5 supports, 30° → 9, 60° → 1 (reach h/tan α) | exact | `…testOverhangStencilFollowsTheSelfSupportingAngle` |
| Overhang filter, six build directions: block on the plate, floating block, random field after the printability sweep | floating block not printed; no element beyond the angle | exact | `…testOverhangFilterLeavesNoElementBeyondTheAngle` |
| Accessibility of a block with a closed cavity, a blind hole and a side tunnel | +Z only: cavity + tunnel hidden (12 voxels); hemisphere (17 directions): cavity only (8) | exact | `…testAccessibilityOnKnownGeometry` |
| Cutter-radius opening of a 12 × 12 pocket and a 2-wide slot, cutter Ø 6 | corners filled, walls kept, slot filled, opening idempotent | exact | `…testMinimumToolRadiusOpening` |
| SLM post-process of a block with a self-supporting closed cavity | no trapped powder (escape hole), overhang rule met | exact | `…testSLMPostProcessDrainsEveryCavity` |
| Pocket contour 20 × 12 with an 8 × 6 pocket, cutter R 1.5 | outer corners sharp, 4 inside fillets R 1.5, area 48 − 4(1 − π/4)R² | 1e-9 | `GenerativeDesignGeometryTests.testPocketContourGetsCutterRadiusInsideCornersOnly` |
| CAD rebuild of a 3-axis result (sketch lines + fillet arcs + extrudes, Gmsh/OpenCASCADE) | sketch regions vs. voxel sections; B-rep volume vs. voxel volume | 12 % | `…testCADFeatureTreeRebuildsThe3AxisPart` |
| 3-axis, 5-axis and SLM run on a 60 × 30 × 10 mm cantilever plate | every process rule check passes; mass −30…85 %, stiffness ≤ the full design space | — | `GenerativeDesignPipelineTests.testEveryProcessDeliversAPartThatPassesItsRules` |

Invalid input (no loads, no supports, no material, unmapped faces) gives a
message (`GenerativeDesignError`); settings round-trip with the project
(`…testSettingsRoundTrip`); the 3MF package is checked in
`GenerativeDesignGeometryTests.testThreeMFPackageContainsTheMesh`. Not yet
verified: the CalculiX check of a generative result ("Check in FEM") — the
voxel solver's peak stress at element centres on a staircase surface is only
indicative.

## Rocket

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Area–Mach and pressure ratio at M = 1.5, 2, 3 (γ = 1.4), and their inverses | NACA Report 1135, isentropic tables | 0.05 % (inverse ε: 0.1 %) | `RocketValidationTests.testIsentropicRelationsMatchNACA1135` |
| Ideal sea-level Isp, Pc = 68 atm, optimum expansion to 1 atm: LOX/LH₂ 381 s, LOX/CH₄ 299 s, LOX/kerosene 289 s | R. A. Braeunig, *Rocket Propellants*, theoretical performance table (equilibrium calculation; not a CEA run by Kernfield) | 4 % (Kernfield uses one frozen γ and c* per propellant pair; currently +2.6 %, −0.3 %, −0.4 %) | `RocketValidationTests.testIdealIspMatchesPublishedTheoreticalPerformance` |
| RS-25 at 109 %: Isp 452.3 s vacuum, 366 s sea level (Pc 206.4 bar, Dt 261.6 mm, ε 77.5) | NASA / L3Harris data sheet | ideal ≥ published and ≤ +6 % (no losses in the ideal model; currently ≈ +4.7 % / +3.9 %) | `RocketValidationTests.testRS25IdealIspBoundsPublishedValues` |
| 80 % Rao bell for RS-25: nozzle length and exit diameter | 121 in throat → exit, 90.7 in exit Ø (NASA / Rocketdyne) | 2 % length, 1 % diameter | `RocketSizingTests.testReferenceEnginesAgainstPublicData` |
| Shock-cell spacing of an under-expanded cold air jet (Me = 2, pe/p∞ = 1.3) on the jet solver | Pack: Lcell = 1.306·√(Mj² − 1)·Dj | 15 % | `RocketValidationTests.testShockCellSpacingMatchesPack` |
| Still air around the same jet keeps p∞ over 6–12 flow-through times (open boundaries: ambient inflow, p∞ pressure outlet) | free jet in quiescent surroundings, ambient at p∞ | 5 % (zero-gradient outflow faces failed this) | `RocketValidationTests.testAmbientAroundAJetStaysAtAmbientPressure` |
| Chamber + nozzle grid alone: chamber pressure, exit Mach, mass flow | 1D isentropic nozzle, ṁ = Pc·At/c* | Pc 5 %, Mₑ 8 %, ṁ 15 % (staircase walls) | `RocketJetSolverTests.testNozzleGridReproducesIdealExitState` |
| Sod shock tube (planar) | exact Riemann solution, ρ plateaus at t = 0.2 | 0.03 / 0.005 | `RocketJetSolverTests.testPlanarSodShockTube` |
| Viscous shear layer (laminar Navier–Stokes option) | erf diffusion solution, max shear ∝ 1/√(t₀ + t) | 5 % | `RocketJetViscosityTests.testViscosityThickensShearLayerLikeTheDiffusionSolution` |
| Standard atmosphere for thrust over altitude | U.S. Standard Atmosphere 1976 tables, 0–80 km | 1 % | `RocketFlightCurvesTests.testStandardAtmosphereMatchesTabulatedValues` |
| Optimum nozzle for a design altitude | ideal expansion pe = p∞ maximises thrust | 1 % (pe), 1e-6 (thrust order) | `RocketFlightCurvesTests.testNozzleVariantsMarkOptimumAndSeparation` |
| Overexpansion warning: LOX/CH₄, Pc 80 bar, ε 20 at sea level (pe ≈ 0.37 p∞) | Summerfield criterion pe < 0.4·p∞; isentropic ε for 0.4·p∞ (18.6) and p∞ (9.3) | 0.1 in ε | `RocketValidationTests.testStrongOverexpansionIsAWarningWithSaferExpansionRatios` |

Inviscid regression: `RocketJetViscosityTests.testInviscidResultIsUnchanged`
checks a bit-exact hash of a short inviscid run. Invalid input
(`RocketValidationTests.testInvalidInputsGiveClearMessages`) and persistence
(`RocketValidationTests.testRocketStateRoundTripsThroughProjectConfiguration`)
are covered as well.

## Mission planning (multi-stage)

Data model and ideal mechanics in `Modules/MissionPlanning/MissionPlanningModel.swift`
(spec: [MISSION_PLANNING.md](MISSION_PLANNING.md)); pure Foundation, `g0 = 9.80665`
identical to the propulsion module. Impulsive two-body mechanics (vis-viva,
Tsiolkovsky cascade over the stages, rotation assist, hyperbolic departure via C3).

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Tsiolkovsky: m0/mf = e → Δv = ve; 120 t → 30 t at ve = 4412.99 m/s → 6117.7 m/s | rocket equation | 1e-9 / 1e-6 rel. | `MissionPlanningModelTests.testTsiolkovskyIsExact` |
| Circular LEO 200 km around Earth | v = √(µ/r) = 7783.8 m/s | 1 m/s | `…testCircularSpeedAndRotationAssist` |
| Surface rotation assist: equator / KSC (28.5729°) | 465.10 / 408.3 m/s | 0.05 / 0.5 m/s | `…testCircularSpeedAndRotationAssist` |
| Hohmann LEO 200 km → GEO | 2456.6 + 1478.0 = 3934.6 m/s (published ≈ 3.9 km/s) | 30 / 30 / 60 m/s | `…testHohmannLeoToGeo` |
| Departure from 200 km parking orbit, C3 = −0.7 km²/s² (lunar type) | TLI ≈ 3192.4 m/s (Apollo flew ≈ 3.1–3.2 km/s) | 20 m/s | `…testDepartureWithLunarC3` |
| Departure from 200 km parking orbit, C3 = 11.6 km²/s² (Mars window) | ≈ 3739 m/s | 30 m/s | `…testDepartureWithLunarC3` |
| Two-stage LEO mission (9× Raptor 3 booster + 2× RS-25 upper, 20 t payload, KSC, east) | mass cascade, booster sea-level / upper vacuum Isp, required Δv in the published 7.8–10 km/s band, feasible | exact / band | `…testTwoStagePlanMassChainAndDeltaV` |
| Interplanetary target (Moon, C3 = −0.7 km²/s²) | ideal Δv = v_park + Δv_departure − assist | 25 m/s | `…testInterplanetaryTargetUsesParkingOrbitAndC3` |
| Invalid input: no stages, negative payload, latitude > 90°, apoapsis < periapsis, C3 below −2µ/r_park, structural ratio < 8 %, Δv deficit, unknown body/site | clear messages, no crash | — | `…testValidationGivesClearMessages` |
| `MissionPlan` JSON round-trip | Codable | exact | `…testPlanRoundTripsThroughJSON` |

Limits: impulsive burns only (no finite-burn steering, no entry/landing); gravity
loss integrated only inside the pitch-over window, drag as one constant-q term per
stage — documented approximations, not a trajectory simulation. Engine presets
mirror `RocketReferenceEngines` (public data).

## Formula Student

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Skidpad without aero and weight transfer | steady circle v = √(μgR), R = 9.125 m (FSG rules) | 0.2 % speed, 0.01 s | `FormulaStudentReferenceTests.testSkidpadWithoutAeroIsTheSteadyCircle` |
| Default car, skidpad and acceleration | FSG 2022–2024 EV results (skidpad 4.7–5.3 s, acceleration 3.0–4.0 s) | plausibility band; the idealised skidpad may be ~10 % faster | `FormulaStudentReferenceTests.testDefaultCarLandsInTheFSGResultBand` |
| Grip monotonicity, all events | more μ is never slower | — | `FormulaStudentReferenceTests.testMoreGripIsNeverSlower` |
| Wheel inertia, regen, SOC ramps, slip optimum | model behaviour | — | `FormulaStudentPointMassModelTests` |

The default final drive was 4:1, giving a 108 m/s top speed with 24 N·m wheel
motors and a 5.5 s acceleration run. It is now 13:1 (AMK-class motors). Saved
projects keep their own ratio.

## Suspension

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Link lengths and upright over ±30 mm travel | rigid bodies | 1e-5 mm | `SuspensionTests.testLinkLengthsStayConstantOverTravel` |
| Equal, parallel arms | no camber or toe change, roll centre on the ground | 1e-5°, 1e-3 mm | `…testParallelogramKeepsCamberAndRollCentreOnTheGround` |
| Converging arms | roll centre from the instant centre | 0.05 mm | `…testRollCentreFollowsTheInstantCentre` |
| Wheel loads of all four wheels | sum = weight | 1e-6 N | `…testWheelLoadsBalanceTheVehicle` |
| Joint forces | force and moment equilibrium; pushrod by virtual work | 1e-6 N; 0.5 % | `…testJointForcesHoldTheUprightInEquilibrium` |

## Laminate

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Off-axis ply 15° to 70° | closed form 1/Ex | 1e-3 MPa | `LaminateTests.testOffAxisModulusMatchesTheClosedForm` |
| [0/45/−45/90]s | in-plane isotropic, G = E/2(1 + ν) | 1e-6 | `…testQuasiIsotropicLayup` |
| Sandwich in bending | faces at their distance from the middle | 0.5 % | `…testSandwichBendingStiffness` |

## Gears

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Contact ratio 20/20 teeth, αn = 20°, x = 0 | εα = 1.557 (Roloff/Matek, Niemann) | ±0.002 | `GearLoadCapacityTests.testContactRatioOfEqualSpurGears` |
| Zone factor, spur, αn = 20° | Z_H = 2.495 (ISO 6336-2) | ±0.001 | `GearLoadCapacityTests.testZoneFactor` |
| Flank stress vs. Hertz line contact at the pitch point | Hertz, E = 206 GPa, ν = 0.3 | ±0.5 % | `GearLoadCapacityTests.testContactStressMatchesHertzAtThePitchPoint` |
| Tooth-root stress | ISO 6336-3 simplified, Y_FS = 3.4 + 13.2/z (DIN 3990) | exact | `GearLoadCapacityTests.testRootStressAndSafety` |
| Root stress on the weaker member (sun 40 / planet 18, member order swapped, internal mesh) | Y_FS of the smaller tooth count governs | exact | `GearLoadCapacityTests.testRootStressUsesTheWeakerToothOfThePair` |
| Module scaling at equal torque | σF ∝ 1/m², σH ∝ 1/m (units N, mm, MPa) | 1e-9 | `GearLoadCapacityTests.testStressesScaleWithModuleAsTheFormulasRequire` |
| Planetary torque split | Willis torque balance | exact | `GearLoadCapacityTests.testPlanetaryTorqueSplitFollowsWillis` |
| Willis ratios, compound planetary | analytic | exact | `GearSizingTests` |

## CAD studio

Solids are built through the Gmsh/OpenCASCADE bridge; volumes are measured on
the tessellated preview, so curved faces carry a small faceting error.

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| 40 × 40 mm square minus Ø 20 mm, extruded 10 mm | V = (a² − πd²/4)·h | 0.5 % | `CADReferenceCaseTests.testExtrudedRingVolume` |
| 10 × 10 mm square at r = 20…30 mm, revolved 360° and 180° | Pappus, V = θ·r̄·A | 1 % | `…testRevolvedRingFollowsPappus` |
| Fillet r = 5 mm on a 100 mm edge | removed (1 − π/4)·r²·L | 5 % of the removed volume (faceting: +3 %) | `…testFilletRemovesCircularSpandrel` |
| Two-distance chamfer 4 × 6 mm on a 100 mm edge | removed ½·d₁·d₂·L | 0.5 % | `…testTwoDistanceChamferRemovesTriangularPrism` |

Further checks: sketch solving and drag (`CADSketchDragAndProfileTests`),
profile detection, parameter formulas and cycles
(`CADParametersCurvesAssemblyTests`), STEP round trip, closed revolve export
(`testRevolvedProfilesExportAsClosedSolids`). Invalid input gives messages:
edges that no longer exist (`testMissingEdgesGiveReadableError`), cyclic or
unknown parameters (`testParametersResolveInDependencyOrderAndDetectCycles`).
The part document, parameters, components and joints are saved in the project
(`testParameterTableIsSavedWithTheDocument`).

## Airfoils

Airfoil generator of the CAD studio (`Project/Geometry/Airfoils`): profile
families, geometric figures, thin-airfoil theory and an inviscid linear-vortex
panel method (Kuethe & Chow, Kutta condition at the trailing edge). Tests in
`AirfoilGeneratorTests`; analysis uses 120 cosine-spaced points per side.

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| NACA 0012 half thickness at 9 stations | Abbott & von Doenhoff tables | 0.005 % c | `testNACA4ThicknessAtKnownStations` |
| Older NACA sketch features (no `family`) | outline of the original 4-digit code | 1e-9 | `testLegacyNACAFeatureMatchesGenerator` |
| NACA 0012-64 (4-digit modified) | t = 12 % at 40 %, r_LE = 1.1019 t² | 2e-4 c, 1 % c, 5 % | `testNACA4ModifiedPutsMaxThicknessAndNoseWhereRequested` |
| 230 mean line | max camber 1.84 % at x = 0.15, design Cl 0.3 (π·A₁) | 2e-4 c, 0.01 | `testNACA5DigitMeanLine` |
| 231 reflexed mean line | Cm,c/4 ≈ 0 | \|Cm\| < 0.006 | `testNACA5DigitMeanLine` |
| NACA 23012 surfaces | UIUC coordinates (x ≥ 2 %) | 0.15 % c | `testNACA5MatchesPublishedCoordinates` |
| NACA 64-012, 64-210, 65-210 | published sections (UIUC / NASA Langley) | 0.08 % c (64-012), 0.05 % c | `testNACA6SeriesAgainstPublishedSections` |
| Joukowski xc = 0.1, yc = 0.08 | ζ + 1/ζ; points on the mapped circle; exact lift 8πR sin(α+β)/c at 0° and 5° | 1e-4 c; 1.5 % | `testJoukowskiAgainstAnalyticMapAndLift` |
| CST order 6 fit of NACA 0012 | NACA ordinates; A₀²/2 = r_LE | 5e-4 c (measured 1.3e-4) | `testCSTReproducesNACA0012` |
| PARSEC, 12 parameters | crest position/height/curvature, LE radii, TE height, gap and slopes | 1e-10 … 1e-3 | `testPARSECConstraintsAreMet` |
| NACA 0002 at 2° and 5° | Cl = 2πα | 3 % (measured +1.1 %) | `testPanelMethodThinSymmetricLiftSlope` |
| NACA 0012 at 0°, x = 5 … 80 % | (v/V)² of Abbott & von Doenhoff | 3 % (measured ≤ 1.6 %) | `testPanelMethodNACA0012PressureDistribution` |
| NACA 2412 | thin-airfoil α₀ = −2.08°, Cm = −0.053; published α₀ ≈ −2.1°, Cm,c/4 ≈ −0.047 | 0.1°, 0.3°, 0.012 | `testNACA2412AgainstThinAirfoilAndPublishedData` |
| NACA 0012 geometry | t/c, x_t = 0.30, r_LE = 1.1019 t², area 0.6851 t c² | 1e-4, 0.5 %, 3 %, 5e-4 | `testGeometryReportOfNACA0012` |
| .dat files | Selig and Lednicer parse to the same loop; bundled 0012 and S1223 | t ± 0.05 / 0.2 % c | `testDatParsingSeligAndLednicer` |
| Options | TE thickness, sharp TE, target thickness, camber scale, mirror, spacing, placement | exact / 0.2 % c | `testOptionsTrailingEdgeScalingMirrorAndPlacement` |
| Wing loft (Gmsh) | V ≈ A_root·b·(1 + λ + λ²)/3, λ = 0.6, twist −3° | 2 % | `testWingLoftBuildsASolid` |

Limits: the panel method is inviscid (no boundary layer, no stall, Cl too high
by ~10 % against experiment at moderate α; Cm,c/4 of 2412 is −0.055 against
−0.047 measured). 6-series thickness comes from the 63-010/64-010/65-010 forms
scaled linearly (exact forms for other thicknesses differ by up to ~0.1 % c).
The leading-edge radius of coordinate files depends on their point density near
the nose (coarse files, e.g. the UIUC NACA 23012, give 2× too large radii).

## Optimization

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Pareto front of a known point set (min/min, min/max, with a constraint) | non-dominated sort by hand | exact | `OptimizationStudyTests.testParetoFrontOfAKnownSet` |
| Latin hypercube | one sample per 1/n stratum, reproducible from the seed | exact | `OptimizationStudyTests.testLatinHypercubeHitsEveryStratumAndIsReproducible` |
| Volume of a closed body | 200 × 20 × 20 mm box = 80 cm³ | 1 mm³ | `OptimizationStudyTests.testVolumeAndFaceRemapOnAChangedBody` |
| FEM face re-found after a geometry change | top face of a lengthened box | area ±1 mm² | `OptimizationStudyTests.testVolumeAndFaceRemapOnAChangedBody` |

## Aero variants (material add/remove)

Design variants as base geometry plus primitive edits (box/cylinder), model in
`Modules/AeroVariants/` (spec: [AERO_VARIANTS.md](AERO_VARIANTS.md));
part coordinates in mm. Volume/mass bookkeeping, voxel variant STL, CFD case
handoff via `CaseBuilder`, and Optimization design mapping are covered by tests;
a full OpenFOAM solve is not required for the handoff checks.

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Box 10 × 20 × 30 mm | V = 6000 mm³ | 1e-12 | `AeroVariantModelTests.testShapeVolumesAndBounds` |
| Cylinder r = 10 mm, l = 40 mm, along x/y/z | V = π·r²·l = 12566.3706 mm³, bounds per axis | 1e-9 | `…testShapeVolumesAndBounds` |
| Base 100 × 100 × 20 mm aluminium (2700 kg/m³ → 0.54 kg); remove Ø20 × 10 mm cylinder, add 10³ mm³ box | V = 200000 − 1000π + 1000 mm³; Δm = (1000 − 1000π)·1e-9·2700 kg | 1e-6 / 1e-12 | `…testVariantEvaluationMassAndVolume` |
| Invalid edits: zero/negative volume, removal outside the base, overlapping edits, > 50 % removed, < 1 % remaining | clear messages, no crash | — | `…testValidationGivesClearMessages` |
| Screening order for CFD runs | lightest variant first (sort by Δm) | exact | `…testRankingByMassDelta` |
| `AeroVariantStudy` JSON round-trip incl. results | Codable | exact | `…testStudyRoundTripsThroughJSON` |
| Add-only / remove-only variant STL | closed, fingerprinted; V = 201000 / 200000−1000π mm³ | 0.1 % / closed edges | `AeroVariantPipelineTests.testAddOnly…` / `…testRemoveOnly…` |
| Pipeline → `CaseBuilder` + Optimization designs | cases under `constant/triSurface`, results queued, mass metrics present | exact paths | `…testPrepareCreatesCFDCaseAndOptimizationHandoff` |

Limits: edits are axis-aligned primitives checked against the base bounding box;
volume bookkeeping assumes non-interacting edits beyond the overlap warning.
Mass = volume × density (1 mm³ = 1e-9 m³). Variant STLs are stair-stepped at the
voxel size (CFD screening only).

## CFD mesh adaptation

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Indicator |∇U|·∛V/U∞ | 1 cm cell, 100 1/s, 20 m/s → 5 % | 1e-12 | `CFDMeshAdaptationTests.testIndicatorIsVelocityChangePerCell` |
| OpenFOAM field files (binary, ascii, uniform) | written values | exact / 1e-4 | `CFDMeshAdaptationTests.testReadsBinaryAndAsciiInternalFields` |

## CFD mesh quality

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Two cells, sheared and stretched | angle and volume ratio by hand | 1e-6 | `CFDMeshQualityTests.testQualityOfTwoCells` |
| snappyHexMesh mesh, 161,620 cells | checkMesh of OpenFOAM 13: skewness 1.02002, 65.801°, aspect ratio 10.2615, volume ratio 0.0137049 | all printed digits | run by hand for 1.15.1 |

## Materials

| Case | Reference | Tolerance | Test |
|---|---|---|---|
| Synthetic tensile test with slack, three file formats | E 70 GPa, Rp0.2 250 MPa, Rm 310 MPa | 1 % | `MaterialDatabaseTests.testEvaluatesModulusProofStressStrengthAndElongation` |
| 5 % fractile, unknown scatter | k_n of EN 1990 table D1 (3.37 for 3, 1.92 for 10 specimens) | 0.012 | `…testFractileMatchesEN1990AndSeriesFillsTheMaterial` |
| Measured S–N curve | its own points, log–log in between | 1e-6 | `…testFatigueFollowsTheMeasuredCurve` |
| Performance index along a guide line | constant | 1e-9 | `…testSelectionRanksByIndexAndSeparatesMissingData` |

Not checked against real test-machine files yet; only synthetic curves.
