//
//  WorkbenchModule.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

enum ModuleCapability: String, Hashable, Sendable {
    case cfd
    case fem
    case optimization
    case geometry
    case manufacturing
    case thermal
    case propulsion
    case vehicleDynamics
}

/// Optional subject tags. A module can serve several fields; these never replace
/// its workflow position or imply that a dedicated application is installed.
enum ModuleTopic: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
    case space
    case formulaStudent
    case automotive
    case air
    case combustionEngines
    case electricMotors

    var id: String { rawValue }

    var title: String {
        switch self {
        case .space: return "Space"
        case .formulaStudent: return "Formula Student"
        case .automotive: return "Automobil"
        case .air: return "Air"
        case .combustionEngines: return "Verbrennungsmotoren"
        case .electricMotors: return "E-Motoren"
        }
    }
}

/// How far a module has been tested. Shown next to the module name so testers
/// know which results they can rely on.
enum ModuleMaturity: String, CaseIterable, Sendable {
    /// Validated against reference problems; suitable for routine use.
    case stable
    /// Complete workflow, still under test. Results need engineering review.
    case beta
    /// Experimental. Interfaces and results may change without notice.
    case alpha

    var badgeTitle: String {
        switch self {
        case .stable: return L("Stable")
        case .beta: return L("Beta")
        case .alpha: return L("Alpha")
        }
    }

    var explanation: String {
        switch self {
        case .stable: return L("Validated against reference cases (see Settings → Validation).")
        case .beta: return L("Complete workflow under test. Review results before relying on them.")
        case .alpha: return L("Experimental. Features and results may change without notice.")
        }
    }

    var tint: Color {
        switch self {
        case .stable: return .green
        case .beta: return .blue
        case .alpha: return .orange
        }
    }
}

struct ModuleMaturityBadge: View {
    let maturity: ModuleMaturity

    var body: some View {
        // Stable modules carry no badge; the badge flags what still needs review.
        if maturity != .stable {
            badge
        }
    }

    private var badge: some View {
        Text(verbatim: maturity.badgeTitle)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(maturity.tint)
            .background(Capsule().fill(maturity.tint.opacity(0.15)))
            .help(maturity.explanation)
            .accessibilityLabel(L("Maturity: \(maturity.badgeTitle). \(maturity.explanation)"))
    }
}

/// Pluggable workbench tool. UI must not depend on a concrete solver.
protocol WorkbenchModule {
    var id: String { get }
    var title: String { get }
    var subtitle: String { get }
    var capabilities: Set<ModuleCapability> { get }
    var topics: Set<ModuleTopic> { get }
    var isAvailable: Bool { get }
    var maturity: ModuleMaturity { get }

    @ViewBuilder
    func makeRootView() -> AnyView
}

extension WorkbenchModule {
    var isAvailable: Bool { true }
    var topics: Set<ModuleTopic> { ModuleRegistry.defaultTopics(for: id) }
    /// New modules start as experimental until they pass reference cases.
    var maturity: ModuleMaturity { .alpha }
}
