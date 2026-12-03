//
//  GenerativeDesignModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct GenerativeDesignModule: WorkbenchModule {
    static let moduleID = "design.generative"
    let id = GenerativeDesignModule.moduleID
    var title: String { L("Generative Design") }
    var subtitle: String { L("Shapes that follow the manufacturing process") }
    let capabilities: Set<ModuleCapability> = [.optimization, .manufacturing]
    let isAvailable = true
    let maturity: ModuleMaturity = .beta

    func makeRootView() -> AnyView {
        AnyView(GenerativeDesignModuleView())
    }
}

extension ManufacturingProcess {
    /// The rules the process enforces, with the reason (shown before a run).
    func rules(_ s: GenerativeDesignSettings) -> [(title: String, why: String)] {
        switch self {
        case .milling3Axis:
            return [
                (String(format: L("Tool axis %@, no undercuts"), s.autoToolAxis ? L("auto") : s.toolAxis.title),
                 L("Material is stacked in bands along the tool axis; a band only holds material where the bands below do, so every pocket opens towards the cutter.")),
                (String(format: L("Inside corners R ≥ %.1f mm"), s.toolDiameterMillimetres / 2),
                 String(format: L("Inner corners are rounded to the %.1f mm cutter; slots narrower than the cutter are filled."), s.toolDiameterMillimetres)),
                (s.pocketStrategy.title, s.pocketStrategy.explanation),
                (L("Prismatic CAD rebuild"), L("Each level becomes a sketch of lines and fillets plus an extrusion, editable in the CAD studio.")),
            ]
        case .milling5Axis:
            return [
                (String(format: L("Visible from the tool (%@ %@)"), s.approachSet == .cone ? String(format: L("cone %.0f°"), s.coneHalfAngleDegrees) : L("hemisphere"), s.mainAxis.title),
                 L("Every void must have a straight line of sight to the spindle along at least one allowed direction; hidden regions are filled.")),
                (String(format: L("Concave regions ≥ ball R %.1f mm"), s.ballToolDiameterMillimetres / 2),
                 L("The ball end mill leaves its radius in every concave region.")),
                (L("No closed internal voids"), L("A cavity without an opening cannot be machined.")),
                (L("Smooth freeform surface"), L("The result is exported as a smoothed surface (STL, faceted STEP).")),
            ]
        case .laserPowderBed:
            return [
                (String(format: L("Overhang ≤ %.0f° from the build plate (%@)"), s.overhangAngleDegrees, s.buildDirection.title),
                 L("Each layer may only grow sideways as far as the self-supporting angle allows (Langelaar's layer-wise AM filter).")),
                (String(format: L("Walls ≥ %.1f mm"), s.minWallMillimetres), L("The density filter radius follows the minimum wall; thinner walls are reported.")),
                (String(format: L("No trapped powder (escape holes Ø %.1f mm)"), s.escapeHoleDiameterMillimetres),
                 L("Closed cavities get an escape hole, or are filled when they are small.")),
                (L("Organic surface for STL / 3MF"), L("The voxel result is smoothed (surface nets + Taubin) with its volume kept.")),
            ]
        }
    }
}
