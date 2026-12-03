//
//  MissionPlanningModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct MissionPlanningModule: WorkbenchModule {
    static let moduleID = "mission.planning"
    let id = MissionPlanningModule.moduleID
    var title: String { L("Mission Planning") }
    var subtitle: String { L("Multi-stage Δv budget and target orbit") }
    let capabilities: Set<ModuleCapability> = [.propulsion]
    /// Reference cases: docs/MISSION_PLANNING.md
    var maturity: ModuleMaturity { .beta }

    func makeRootView() -> AnyView {
        AnyView(MissionPlanningModuleView())
    }
}
