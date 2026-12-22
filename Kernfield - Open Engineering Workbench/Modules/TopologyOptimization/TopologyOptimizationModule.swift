//
//  TopologyOptimizationModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct TopologyOptimizationModule: WorkbenchModule {
    let id = "optimization"
    var title: String { L("Topo-Opt") }
    var subtitle: String { L("Bionic structures along the load paths") }
    let capabilities: Set<ModuleCapability> = [.optimization]
    let isAvailable = true
    let maturity: ModuleMaturity = .beta

    func makeRootView() -> AnyView {
        AnyView(TopologyOptimizationModuleView())
    }
}
