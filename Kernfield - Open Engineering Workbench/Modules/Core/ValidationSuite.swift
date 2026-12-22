//
//  ValidationSuite.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// One reference case: a known answer (analytic or literature) that a module
/// must reproduce within `tolerance`. Cases with `needsCompute` run the real
/// solver (OpenFOAM, CalculiX) and are started by the user in Settings →
/// Validation; the others also run as unit tests. See docs/VALIDATION.md.
struct ValidationCase: Identifiable {
    let id: String
    let moduleID: String
    let title: String
    /// Where the expected value comes from, e.g. "Euler–Bernoulli, w = FL³/3EI".
    let reference: String
    let expected: Double
    /// Relative tolerance, e.g. 0.05 for ±5 %.
    let tolerance: Double
    let unit: String
    let needsCompute: Bool
    /// Computes the module's value for this case.
    let run: @MainActor (WorkbenchModel) async throws -> Double

    func deviation(of value: Double) -> Double {
        abs(value - expected) / max(abs(expected), 1e-300)
    }

    func passes(_ value: Double) -> Bool {
        value.isFinite && deviation(of: value) <= tolerance
    }
}

struct ValidationOutcome: Identifiable, Equatable {
    enum State: Equatable { case notRun, running, passed, failed, error(String) }
    let id: String
    var state: State = .notRun
    var value: Double?
    var deviation: Double?
    var finishedAt: Date?
}

enum ValidationCatalog {
    /// Keeps the solver folders of the reference cases for inspection.
    @MainActor static var keepsCaseFolders = false

    @MainActor static var all: [ValidationCase] {
        CFDValidationCases.all + FEMValidationCases.all + ThermalValidationCases.all
    }
}
