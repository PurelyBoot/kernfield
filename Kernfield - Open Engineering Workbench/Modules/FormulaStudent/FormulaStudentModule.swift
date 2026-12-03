import SwiftUI

struct FormulaStudentModule: WorkbenchModule {
    let id = "vehicle.formulaStudent"
    var title: String { L("Formula Student") }
    var subtitle: String { L("EV point-mass model · event lap-time optimizer") }
    let capabilities: Set<ModuleCapability> = [.vehicleDynamics, .optimization]
    let isAvailable = true
    var maturity: ModuleMaturity { .beta }

    func makeRootView() -> AnyView { AnyView(FormulaStudentModuleView()) }
}
