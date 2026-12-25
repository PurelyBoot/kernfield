# Kernfield 1.14 · Build 1

**Forces per assembly, results side by side, and more CFD for whole vehicles.**

**Forces per assembly (CFD → Results).** Shows how much front wing, underbody, diffuser, rear
wing, wheels and every other part contribute to drag, downforce and the balance between the
axles, with the centre of pressure of each. Parts come from the STEP assembly by name, else from
separate bodies, or from boxes you draw. Kernfield suggests the groups; you can change them
without solving again. A curve shows where along the car the force arises. **Aero maps** and
studies keep the values per assembly for every attitude.

**New module: Results.** Opens finished CFD and FEM cases without ParaView.
- *Split screen:* up to four cases side by side with linked cameras and one colour scale, their
  difference, or shapes laid over each other.
- *Inside the field:* several free section planes, iso-surfaces of any field, probes, values along
  a line, marks at the highest and lowest values, vortices, and where the flow loses pressure.
- *Export:* charts as SVG, PDF and CSV; pictures and videos of vibration modes and deformation.

**CFD**
- *Refinement boxes* are placed and dragged in the 3D view. **Find thin parts** detects wings and
  other thin walls inside an assembly and refines them.
- *Boundary layer from a target y⁺:* sets first cell, number of layers and growth. After a run the
  measured y⁺ corrects the next mesh.
- *Aero maps with rotating wheels and radiators:* the radiators move with the car, the wheels stay
  on the ground.
- *Studies* over the inflow angle (yaw) and over several turbulence models.
- *Pump or fan curve:* operating point of a duct from the data sheet.

**FEM:** a surface load takes an amount with a base axis, an angle to the face, or three
components.

**Checked with OpenFOAM 13:** on a 0.5 million cell car with wing, rotating wheel and radiator
the parts add up to the solver's force within 0.01 % (Cd 0.8293, Cl −0.1352), friction included.
A target of y⁺ 5 gave 2.0 on the body, with all eight layers on every face. A study over 0° and 10°
yaw and a second turbulence model ran through on the same kind of car.
On a rear wing with 30 m/s inflow the loss field gives 1.10 kW, the flux of total pressure
1.26 kW and drag times speed 1.22 kW.

**Limits**
- The STEP assembly must be imported again once so that its part names are kept. A car modelled as
  one single body needs boxes.
- Cases solved before 1.14 show pressure forces only until **Calculate friction** has run.
- Lost power comes from interpolated values and was up to 20 % below the flux of total pressure in
  the checks. Use it to find where losses arise, and the force or duct result for their size.
- Prism layers have one absolute size for the whole car, estimated from a flat plate. Expect the
  first y⁺ to be off by a factor of two to three; taking over the measured value corrects it.
- Not included yet: heat transfer between air and solids, moving meshes, compressible flow.
