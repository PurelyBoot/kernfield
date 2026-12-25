# Kernfield 1.15 · Build 1

**How hot does the part get in the flow?**

**Heat transfer (CFD → Results).** Kernfield now calculates the temperature in the fluid and in
the part at once, on top of a finished flow. Forces and mesh of the flow stay as they are.
- *Heat sources:* power in watts or a fixed temperature, for the whole part or for boxes placed
  in the 3D view, for example a chip, a motor or a battery.
- *Materials:* conductivity from the material list; boxes can have another material.
- *Ducts:* pipes and channels with walls, with heat loss through the outer faces if wanted.
- *Result:* hottest place, mean temperatures, heat to the fluid, heat transfer coefficient,
  thermal resistance, and how well the heat balance closes. CSV export.
- *Results module:* sections show the temperature through fluid and part together; on the surface
  also heat flux and local heat transfer coefficient.

The calculation ends by itself once the temperatures stand still. It hints when buoyancy or
radiation would matter.

**Checked with OpenFOAM 13**

| Case | Kernfield | Reference |
|---|---|---|
| Heated sphere, Re = 100 | Nu 6.74 | 6.62 (Whitaker) |
| Laminar pipe, developing flow | Nu 8.17 | 8.08 (Baehr–Stephan) |
| Turbulent pipe, Re = 20,500 | Nu 60.6 | 69.6 (Gnielinski with entry length) |
| Block with a 50 W source, 20 m/s | 49.3 W reach the air | 50 W |

The sphere is a new reference case under Settings → Validation.

**Limits**
- The flow is not changed by the heat: no buoyancy, no radiation, constant fluid properties at
  inflow temperature. For slow flow over hot parts this is only an estimate.
- Only the steady temperature is calculated. Transient flow cases use their last written moment.
- With turbulence models the heat transfer depends strongly on the mesh at the wall and on the
  model. Expect deviations of 10 to 30 %, more behind separated flow.
- Bodies that only touch or overlap do not conduct heat into each other. Join them in CAD.
- The body must be closed; a flow volume without its walls cannot be used.
- Known issue: a flow case in which the whole geometry is one rotating part stops while meshing.
  Keep at least one fixed body in the case.
- Not included yet: moving meshes, compressible flow.
