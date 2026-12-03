//
//  TopologyOptimizationModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct TopologyOptimizationModule: WorkbenchModule {
    let id = "optimization"
    var title: String { L("Topo-Opt") }
    var subtitle: String { L("Experimental stress-guided geometry") }
    let capabilities: Set<ModuleCapability> = [.optimization]
    let isAvailable = true
    let maturity: ModuleMaturity = .beta

    func makeRootView() -> AnyView {
        AnyView(TopologyOptimizationModuleView())
    }
}
