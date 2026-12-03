# Bundled airfoil coordinates

All `airfoil-*.dat` files were downloaded unchanged on 2026-10-25 from the
UIUC Airfoil Coordinates Database (Michael Selig, UIUC Applied Aerodynamics Group):
https://m-selig.ae.illinois.edu/ads/coord_database.html

| File | Profile | Format | Original design / data source |
|---|---|---|---|
| airfoil-s1223.dat | Selig S1223 | Selig | M. Selig, J. Guglielmo (UIUC), high lift at low Re |
| airfoil-e423.dat | Eppler E423 | Selig | R. Eppler |
| airfoil-s1210.dat | Selig S1210 | Selig | M. Selig (UIUC) |
| airfoil-e387.dat | Eppler E387 | Selig | R. Eppler; NASA LTPT low-Re reference section |
| airfoil-sd7037.dat | SD7037 | Selig | Selig / Donovan |
| airfoil-mh32.dat | MH 32 | Selig | M. Hepperle |
| airfoil-rg15.dat | RG-15 | Selig | R. Girsberger |
| airfoil-ag35.dat | AG35 | Selig | M. Drela |
| airfoil-clarky.dat | Clark Y | Lednicer | V. Clark (1922) |
| airfoil-n0012.dat | NACA 0012 | Lednicer | NACA (Abbott & von Doenhoff) |
| airfoil-naca2412.dat | NACA 2412 | Selig | NACA |
| airfoil-naca23012.dat | NACA 23012 | Selig | NACA |
| airfoil-n64012.dat | NACA 64-012 | Lednicer | NASA Langley |
| airfoil-naca64210.dat | NACA 64-210 | Selig | NACA |
| airfoil-naca65210.dat | NACA 65-210 | Selig | NACA |

## Terms

The UIUC site (coordinate database page, FAQ and history page, checked 2026-10-25)
does not state a licence for the coordinate files. The coordinates are widely
redistributed (XFOIL, XFLR5, airfoiltools.com and others) with attribution to the
UIUC database. NACA/NASA sections are US government publications. For the
non-NACA profiles the designers above are credited; if Kernfield is distributed
commercially, confirm redistribution with the UIUC group (m-selig@illinois.edu)
or replace the files with coordinates generated from the original publications.

NACA 63-210 (`n63210.dat`) is not bundled: the file has typos at x = 0.595, 0.90
and 0.95 (its mean line deviates from the a = 1.0 line there).

## 6-series thickness forms

The NACA 6-series generator does not use these files. Its 63-010, 64-010 and
65-010 basic thickness forms are the tabulated values of Abbott & von Doenhoff,
*Theory of Wing Sections*, Appendix I (64-010 and 65-010 cross-checked against
the thickness recovered from `naca64210.dat` / `naca65210.dat`: identical to 3 decimals).
