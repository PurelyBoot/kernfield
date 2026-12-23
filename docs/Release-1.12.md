# Kernfield 1.12 · Build 1

## Review and compare runs

Open **Project → Simulation history** to select a run. Pick a completed reference
from the same module to compare shared quantities. Δ is the selected value
minus the reference. Check geometry, units, normalization and solver inputs
before interpreting changes. A completed process can still produce warnings.

- OpenFOAM and CalculiX record launch settings, case identity, compute plan and
  results. The solver version comes from the log header when available. For CFD,
  the run also keeps controlDict, fvSchemes and fvSolution when readable.
  These records do not replace the case archive or store every external include.
- Channel cases, thermal calculations, explicit rocket sizing, jet runs and
  topology proposals contribute module-specific summaries. Automatic previews
  do not generate separate sizing entries.
- Standard steady CFD uses a screening threshold of 1e−4 for the maximum of
  the last five initial residuals per field in the log tail. This requires
  pressure and velocity data. Transient convergence needs a separate time-step
  study. Force trends use the existing steady or transient assessment.
- Internal flow uses the absolute inlet/outlet imbalance relative to inflow
  with a 0.5% guide. Wall resolution uses the chosen turbulence model and
  available patch statistics. Missing evidence stays unassessed.
- Every finished run gets an overall rating: well supported, plausible with
  incomplete checks, usable with reservations, or not usable. The CFD and FEM Run
  pages show it for the last run. It summarises the recorded checks and does not
  replace a comparison with measurements.
- Model validity compares the flow regime with the chosen model. Guides:
  internal flow Re 2300–4000 and external flow Re 10⁴–3·10⁶ count as transition
  range; above Ma 0.3 in air the incompressible model is flagged.
- External flow has no metered openings, so its mass balance stays unassessed;
  the solver's global continuity error is shown instead.
- Recommended next steps follow from the checks. Kernfield can prepare a
  three-mesh study, a run until converged or a finer FEM mesh.
- Failed runs name the likely cause (storage, memory, environment, missing tool,
  distorted cells, rigid-body motion, divergence, case files …) and what to do.
- For a matching CFD setup, prepare a three-mesh study from the report.
  Confirming replaces the queue. Start it separately on the Run page.
  A completed study adds the Cd extrapolation to the fine run. This does
  not establish independence for other quantities or validate the model.

## Project recovery

Opening an older supported project upgrades the manifest to schema 5 after
validation. Before each replacement the preceding manifest is saved as
previous.json in the bundle. This is a rolling copy. Back up the entire project
and external cases separately before upgrading if you need long-term rollback.

Project backups are restore points in the bundle's backups folder. Kernfield
creates one before upgrading a project, removing or separating geometry,
re-tessellating a STEP part, and restoring a checkpoint or backup; **Project →
Project backups → Back up now** adds one by hand. The newest 10 stay. Geometry is
included on volumes that can clone files (APFS); elsewhere the entry says
"Settings only". Solver cases are outside the bundle and not included.

Every 30 seconds while idle, saved projects can write a recovery.json checkpoint.
Reopen the project and choose Restore or Discard. Checkpoints contain project
settings and references. Geometry files, external solver fields and unsaved
projects without a bundle are outside their scope. After interruption, check
the remote process before restarting.

RAM and storage estimates on the CFD and FEM Run pages are planning values.
They use mesh size, approximate bytes per cell or element and CFD write frequency.
Actual matrix fill-in, parallel decomposition, VM free space and output fields vary.

## Validation and release

GitHub Actions runs on pushes, pull requests, releases and manual dispatch.
Scripts/Release/regression.sh runs the numerical and recovery suites locally.
The publish script runs them before uploading. Live solver reference cases
require a configured compute environment and remain opt-in, for example via
TEST_RUNNER_KERNFIELD_REFERENCE_CASES="fem.,cfd.cube" with the full unit suite.

To publish from the clean release commit on a connected build Mac, verify the
remote is PurelyBoot/kernfield and run the following from the repository root.
The push is atomic and refuses a non-fast-forward update. The signing key
stays on the build Mac.

```bash
git push --atomic origin HEAD:refs/heads/main refs/tags/v1.12-1 &&
Scripts/Release/publish_release.sh --build --publish --notes "Kernfield 1.12 · Simulationsverlauf, Ergebnisprüfberichte, Projektwiederherstellung und numerische Regressionstests."
```
