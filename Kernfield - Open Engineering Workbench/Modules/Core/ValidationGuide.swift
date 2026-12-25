//
//  ValidationGuide.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Plain-language side of a reference case: what is measured, what happens in
/// it and which part of Kernfield a pass speaks for.
struct ValidationGuide {
    /// Name of the compared value, e.g. "Drag coefficient Cd".
    let quantity: String
    let explanation: String

    static func moduleTitle(_ moduleID: String) -> String {
        switch moduleID {
        case "cfd.openfoam": return L("Flow (CFD)")
        case "fem.calculix": return L("Strength (FEM)")
        case "thermal.lumped": return L("Heat (Thermal)")
        default: return moduleID
        }
    }

    /// Computing time on a 12-core VM in minutes, for planning only.
    static func typicalMinutes(for id: String) -> Double? {
        switch id {
        case "cfd.cube": return 11
        case "cfd.sphere.laminar", "cfd.radiator": return 3
        case "cfd.heat.sphere": return 4
        case "cfd.pipe.laminar": return 2
        case "cfd.pipe.turbulent": return 4
        case "cfd.mrf": return 28
        case "cfd.wing.liftslope": return 40
        default: return id.hasPrefix("fem.") || id.hasPrefix("thermal.") ? 0.5 : nil
        }
    }

    static func durationText(for id: String) -> String? {
        typicalMinutes(for: id).map { $0 < 1 ? L("under 1 min") : L("about \(Int($0)) min") }
    }

    static func entry(for id: String) -> ValidationGuide? {
        switch id {
        case "cfd.cube":
            return .init(quantity: L("Drag coefficient Cd"), explanation: L("Air flows against a cube. The flow separates at its sharp edges, so its drag is well known from measurements. Checks drag of blunt bodies."))
        case "cfd.sphere.laminar":
            return .init(quantity: L("Drag coefficient Cd"), explanation: L("A sphere in slow, smooth flow. Checks the flow solution without the influence of a turbulence model."))
        case "cfd.heat.sphere":
            return .init(quantity: L("Nusselt number Nu"), explanation: L("A sphere with a heat source inside is cooled by a slow flow. Checks the heat transfer between body and fluid."))
        case "cfd.pipe.laminar":
            return .init(quantity: L("Pressure loss"), explanation: L("Slow flow through a straight pipe. The pressure loss follows from an exact formula. Checks internal flows with inlet and outlet."))
        case "cfd.pipe.turbulent":
            return .init(quantity: L("Pressure loss"), explanation: L("Fast flow through a straight pipe. Checks wall friction with the turbulence model."))
        case "cfd.radiator":
            return .init(quantity: L("Velocity through the core"), explanation: L("A radiator core stands freely in the air. Part of the air passes through it, the rest goes around. Checks how Kernfield treats radiators."))
        case "cfd.mrf":
            return .init(quantity: L("Ratio of the two torques"), explanation: L("A spinning disc is computed twice: with a moving wall and with a rotating air zone. Both must need the same torque. Checks rotating parts."))
        case "cfd.wing.liftslope":
            return .init(quantity: L("Lift slope dCl/dα"), explanation: L("The same wing is computed at 0° and at 4°. The value says how much lift each extra degree brings. Checks lift and angle studies."))
        case "fem.cantilever.deflection":
            return .init(quantity: L("Deflection of the tip"), explanation: L("A beam is clamped on one side and pressed down at its tip. Checks how stiff the model is in bending."))
        case "fem.cantilever.stress":
            return .init(quantity: L("Bending stress"), explanation: L("The same beam, but the stress on its top face half-way along. Checks stresses in bending."))
        case "fem.rod.elongation":
            return .init(quantity: L("Elongation"), explanation: L("A rod is pulled lengthwise. Checks displacement under tension."))
        case "fem.rod.stress":
            return .init(quantity: L("Tensile stress"), explanation: L("A rod is pulled lengthwise. Checks stress under tension: force divided by area."))
        case "fem.cantilever.gravity":
            return .init(quantity: L("Deflection of the tip"), explanation: L("A clamped beam bends under its own weight. Checks gravity as a load."))
        case "fem.modal.cantilever1":
            return .init(quantity: L("Natural frequency"), explanation: L("A clamped bar is set vibrating. Checks its lowest frequency."))
        case "fem.modal.cantilever2":
            return .init(quantity: L("Natural frequency"), explanation: L("The same bar, one vibration shape higher. Checks that higher frequencies are right too."))
        case "fem.modal.freefree1":
            return .init(quantity: L("Natural frequency"), explanation: L("A bar vibrates without any support. Checks frequencies of free parts."))
        case "fem.torsion.twist":
            return .init(quantity: L("Twist per metre"), explanation: L("A torque twists a round shaft. Checks how far it turns."))
        case "fem.torsion.stress":
            return .init(quantity: L("Shear stress"), explanation: L("The same shaft, but the shear stress inside it. Checks stresses under torque."))
        case "fem.buckling.euler":
            return .init(quantity: L("Buckling factor"), explanation: L("A slender column is compressed until it gives way sideways. The value says how many times the load it carries. Checks buckling."))
        case "fem.elastica.deflection":
            return .init(quantity: L("Deflection of the tip"), explanation: L("A thin beam bends so far that the simple formulas no longer hold. Checks large deformations."))
        case "fem.plastic.rod":
            return .init(quantity: L("Strain"), explanation: L("A rod is pulled beyond its yield strength and stays longer. Checks plastic deformation."))
        case "fem.orthotropic.rod":
            return .init(quantity: L("Strain"), explanation: L("A printed rod is pulled along its softer build direction. Checks materials with a preferred direction."))
        case "thermal.wall":
            return .init(quantity: L("Temperature of the hot side"), explanation: L("Heat enters a wall on one side and leaves into the air on the other. Checks heat conduction and convection."))
        case "thermal.fin":
            return .init(quantity: L("Temperature of the tip"), explanation: L("A cooling fin is hot at its base and gives off heat along its length. Checks cooling fins."))
        case "thermal.source":
            return .init(quantity: L("Highest temperature"), explanation: L("A bar produces heat inside and is cooled at its ends. Checks internal heat sources."))
        case "thermal.lumped":
            return .init(quantity: L("Temperature after the time τ"), explanation: L("A small hot cube cools down in the air. Checks temperatures over time."))
        case "thermal.stress":
            return .init(quantity: L("Thermal stress"), explanation: L("A bar is heated but cannot expand. Checks stresses caused by heat."))
        default:
            return nil
        }
    }
}
