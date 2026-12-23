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
    /// Names of the calculations of a case that compares several, in order.
    var runLabels: [String] = [""]
    /// Computes the module's value for this case.
    let run: @MainActor (WorkbenchModel) async throws -> Double

    func deviation(of value: Double) -> Double {
        abs(value - expected) / max(abs(expected), 1e-300)
    }

    func passes(_ value: Double) -> Bool {
        value.isFinite && deviation(of: value) <= tolerance
    }
}

/// A value found on the way to the result, e.g. the cell count or Cl at 0°.
struct ValidationFigure: Codable, Equatable, Sendable, Identifiable {
    let label: String
    let value: String
    var id: String { label }
}

struct ValidationOutcome: Identifiable, Equatable, Codable {
    enum State: Equatable, Codable { case notRun, running, passed, failed, error(String) }
    let id: String
    var state: State = .notRun
    var value: Double?
    var deviation: Double?
    var finishedAt: Date?
    var seconds: Double?
    var appVersion: String?
    var figures: [ValidationFigure]?
    /// Kept case folder (only when the user asked to keep them).
    var casePaths: [String]?
}

/// The last result of every case, kept between launches.
enum ValidationOutcomeStore {
    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kernfield/reference-cases.json")
    }

    static func load(from url: URL = defaultURL) -> [String: ValidationOutcome] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([ValidationOutcome].self, from: data) else { return [:] }
        return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    static func save(_ outcomes: [String: ValidationOutcome], to url: URL = defaultURL) {
        let finished = outcomes.values.filter { ![.notRun, .running].contains($0.state) }.sorted { $0.id < $1.id }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(finished).write(to: url, options: .atomic)
    }
}

enum ValidationCatalog {
    /// Keeps the solver folders of the reference cases for inspection.
    @MainActor static var keepsCaseFolders = false

    @MainActor static var all: [ValidationCase] {
        CFDValidationCases.all + FEMValidationCases.all + ThermalValidationCases.all
    }
}
