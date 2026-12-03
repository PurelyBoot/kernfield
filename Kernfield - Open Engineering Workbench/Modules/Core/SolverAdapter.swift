//
//  SolverAdapter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum SolverStep: String, Sendable {
    case prepareCase
    case mesh
    case run
}

enum SolverAdapterError: LocalizedError, Equatable {
    case notImplemented(SolverStep)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notImplemented(let step):
            return L("Solver step '\(step.rawValue)' is not implemented yet.")
        case .failed(let detail):
            return detail
        }
    }
}

/// Solver-facing operations. Implementations (OpenFOAM, CalculiX, …) live in modules.
protocol SolverAdapter {
    var id: String { get }
    var displayName: String { get }

    func prepareCase(project: EngineeringProject) async throws
    func mesh(project: EngineeringProject) async throws
    func run(project: EngineeringProject) async throws
}
