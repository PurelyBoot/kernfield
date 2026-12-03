//
//  ThermalModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct ThermalModule: WorkbenchModule {
    let id = "thermal.lumped"
    var title: String { L("Thermal") }
    var subtitle: String { L("Lumped networks · 3D conduction (CalculiX)") }
    let capabilities: Set<ModuleCapability> = [.thermal]
    let isAvailable = true
    var maturity: ModuleMaturity { .stable }

    func makeRootView() -> AnyView {
        AnyView(ThermalModuleView())
    }
}
