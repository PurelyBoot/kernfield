//
//  RocketEngineModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct RocketEngineModule: WorkbenchModule {
    let id = "propulsion.liquidRocket"
    var title: String { L("Rocket") }
    var subtitle: String { L("Liquid engine sizing (early)") }
    let capabilities: Set<ModuleCapability> = [.propulsion]
    /// Reference cases: docs/VALIDATION.md → Rocket.
    let maturity: ModuleMaturity = .beta
    let isAvailable = true

    func makeRootView() -> AnyView {
        AnyView(RocketEngineModuleView())
    }
}
