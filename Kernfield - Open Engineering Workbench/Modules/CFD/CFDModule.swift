//
//  CFDModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct CFDModule: WorkbenchModule {
    let id = "cfd.openfoam"
    let title = "CFD"
    var subtitle: String { L("OpenFOAM backend") }
    let capabilities: Set<ModuleCapability> = [.cfd]
    let isAvailable = true
    /// Reference cases: docs/VALIDATION.md, Settings → Validation.
    let maturity: ModuleMaturity = .stable

    func makeRootView() -> AnyView {
        AnyView(CFDModuleView())
    }
}
