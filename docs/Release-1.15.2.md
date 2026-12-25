# Kernfield 1.15.2 · Build 1

**Preserved faces arrive in STEP exactly as in the original part.**

- Load, support and preserve faces of a topology optimisation are now taken over from the
  original part as real planes, cylinders and cones, with exact edges. Radii, bores and
  chamfers keep their dimension and can be selected in a CAD program.
- Until now, parts with many preserved roundings could fall back to an export made of
  thousands of small triangles. The curved surface now connects directly to the preserved faces.
- The message after the export says how many faces were taken over exactly.

**Good to know**
- This applies with surface smoothing switched on. Without smoothing, the export stays faceted.
- Toroidal, spherical and free-form faces are not taken over exactly; they remain part of the
  curved surface. The same applies to faces that were only partly marked as preserved.
- The optimised surface follows the smoothed result closely but not exactly; the message after
  the export names the average deviation.
