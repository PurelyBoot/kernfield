//
//  FEMModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct FEMModule: WorkbenchModule {
    let id = "fem.calculix"
    let title = "FEM"
    var subtitle: String { L("CalculiX backend · gmsh + ccx") }
    let capabilities: Set<ModuleCapability> = [.fem]
    let isAvailable = true
    let maturity: ModuleMaturity = .stable

    func makeRootView() -> AnyView {
        AnyView(FEMModuleView())
    }
}
