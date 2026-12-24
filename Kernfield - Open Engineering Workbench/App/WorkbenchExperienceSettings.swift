import Foundation
import Observation

/// Presentation depth only: the solver model and stored project inputs remain
/// identical at every level. This lets Kernfield hide complexity without
/// removing expert capability.
enum WorkbenchExperienceLevel: String, CaseIterable, Identifiable {
    case basic, advanced, expert

    var id: String { rawValue }
    var title: String {
        switch self {
        case .basic: return L("Basic")
        case .advanced: return L("Advanced")
        case .expert: return L("Expert")
        }
    }
    var detail: String {
        switch self {
        case .basic: return L("Guided workflow with safe defaults")
        case .advanced: return L("Adjust physics, meshing and resources")
        case .expert: return L("Solver, logs and infrastructure fully visible")
        }
    }
}

@Observable
final class WorkbenchExperienceSettings {
    private static let levelKey = "Kernfield.workspace.experienceLevel"
    private let defaults: UserDefaults

    var level: WorkbenchExperienceLevel {
        didSet { defaults.set(level.rawValue, forKey: Self.levelKey) }
    }

    init(defaults: UserDefaults = KernfieldUITesting.preferences) {
        self.defaults = defaults
        level = WorkbenchExperienceLevel(rawValue: defaults.string(forKey: Self.levelKey) ?? "") ?? .advanced
    }
}
