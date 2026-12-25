//
//  ModuleRegistry.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import SwiftUI

final class ModuleRegistry {
    private(set) var modules: [any WorkbenchModule]

    init(modules: [any WorkbenchModule] = []) {
        self.modules = modules
    }

    func register(_ module: any WorkbenchModule) {
        if let index = modules.firstIndex(where: { $0.id == module.id }) {
            modules[index] = module
        } else {
            modules.append(module)
        }
    }

    func module(id: String) -> (any WorkbenchModule)? {
        modules.first { $0.id == id }
    }

    var availableModules: [any WorkbenchModule] {
        modules.filter(\.isAvailable)
    }

    func modules(in topic: ModuleTopic?) -> [any WorkbenchModule] {
        guard let topic else { return modules }
        return modules.filter { $0.topics.contains(topic) }
    }

    /// Built-in tools are shared across subjects. Dedicated combustion and
    /// electric motor applications can acquire tags when they actually exist.
    static func defaultTopics(for id: String) -> Set<ModuleTopic> {
        switch id {
        case "cfd.openfoam": return [.space, .formulaStudent, .automotive, .air]
        case "fem.calculix": return [.space, .formulaStudent, .automotive, .air]
        case "thermal.lumped": return [.space, .formulaStudent, .automotive, .air]
        case "optimization", "design.optimization", "design.generative":
            return [.space, .formulaStudent, .automotive, .air]
        case "propulsion.liquidRocket", "mission.planning": return [.space]
        case SuspensionModule.moduleID: return [.formulaStudent, .automotive]
        case LaminateModule.moduleID: return [.space, .formulaStudent, .automotive, .air]
        case "vehicle.formulaStudent": return [.formulaStudent, .automotive]
        case "transmission.gears": return [.formulaStudent, .automotive]
        case ResultsModule.moduleID: return [.space, .formulaStudent, .automotive, .air]
        case "design.aeroVariants": return [.space, .air]
        default: return []
        }
    }

    static func makeDefault() -> ModuleRegistry {
        let registry = ModuleRegistry()
        registry.register(CFDModule())
        registry.register(FEMModule())
        registry.register(ThermalModule())
        registry.register(TopologyOptimizationModule())
        registry.register(GenerativeDesignModule())
        registry.register(RocketEngineModule())
        registry.register(FormulaStudentModule())
        registry.register(GearSizingModule())
        registry.register(SuspensionModule())
        registry.register(LaminateModule())
        registry.register(OptimizationModule())
        registry.register(MissionPlanningModule())
        registry.register(AeroVariantsModule())
        registry.register(ResultsModule())
        registry.reloadUserModules()
        return registry
    }

    /// Replaces all user modules (`user.*`) with the folders found now.
    @discardableResult
    func reloadUserModules(from directory: URL = ScriptModuleLibrary.defaultDirectory) -> [ScriptModuleLibrary.Entry] {
        modules.removeAll { $0.id.hasPrefix("user.") }
        let entries = ScriptModuleLibrary.scan(directory)
        for entry in entries {
            if let module = ScriptModule(entry: entry) { register(module) }
        }
        return entries
    }
}

struct PlaceholderWorkbenchModule: WorkbenchModule {
    let id: String
    let title: String
    let subtitle: String
    let capabilities: Set<ModuleCapability>
    let isAvailable: Bool

    func makeRootView() -> AnyView {
        AnyView(
            PlaceholderModuleView(
                title: title,
                message: L("\(title) is reserved for a future module. It is not available yet.")
            )
        )
    }
}
