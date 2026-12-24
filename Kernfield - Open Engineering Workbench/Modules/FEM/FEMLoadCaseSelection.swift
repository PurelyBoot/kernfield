//
//  FEMLoadCaseSelection.swift
//  Kernfield - Open Engineering Workbench
//
//  Which load cases a FEM run and a topology optimisation use. The fields of
//  the load page always show one case; the saved copy of it follows every edit.
//

import Foundation

extension FEMLoadCase {
    var isIncluded: Bool {
        get { isExcluded != true }
        set { isExcluded = newValue ? nil : true }
    }

    /// Importance in the optimisation; 1 unless changed.
    var weight: Double {
        get { max(0, optimizationWeight ?? 1) }
        set { optimizationWeight = newValue == 1 ? nil : max(0, newValue) }
    }

    func hasSameConditions(as other: FEMLoadCase) -> Bool {
        gravityMagnitude == other.gravityMagnitude && autoFixMinZ == other.autoFixMinZ && rotation == other.rotation
            && surfaceLoads == other.surfaceLoads && surfaceMoments == other.surfaceMoments && surfaceSupports == other.surfaceSupports
    }

    func hasSameSupports(as other: FEMLoadCase) -> Bool {
        func held(_ item: FEMLoadCase) -> [FEMSurfaceSupport] {
            // Copies of a case may carry other names and ids for the same face.
            item.surfaceSupports.map { var plain = $0; plain.id = UUID(uuid: UUID_NULL); plain.name = ""; plain.region.id = UUID(uuid: UUID_NULL); return plain }
        }
        return autoFixMinZ == other.autoFixMinZ && held(self) == held(other)
    }

    var hasForces: Bool { !surfaceLoads.isEmpty || !surfaceMoments.isEmpty }
}

extension FEMAnalysisSettings {
    /// Saved cases with the current edits of the active one.
    var currentLoadCases: [FEMLoadCase] {
        loadCases.map { $0.id == activeLoadCaseID ? updated($0) : $0 }
    }

    /// Cases of the next optimisation. Never empty. Loads that belong to no saved
    /// case, such as an applied combination, stand alone.
    var includedLoadCases: [FEMLoadCase] {
        let isSaved = loadCases.contains { $0.id == activeLoadCaseID }
        if loadCases.isEmpty || (!isSaved && (activeLoadCaseID != nil || !surfaceLoads.isEmpty || !surfaceMoments.isEmpty)) {
            return [currentLoadCase(named: L("Current loads"))]
        }
        let included = currentLoadCases.filter(\.isIncluded)
        return included.isEmpty ? [currentLoadCase(named: currentLoadCases.first { $0.id == activeLoadCaseID }?.name ?? L("Current loads"))] : included
    }

    /// Why a FEM run cannot take all ticked cases into one deck; nil when it can.
    var severalLoadCasesProblem: String? {
        let cases = includedLoadCases
        guard cases.count > 1 else { return nil }
        if analysisKind != .staticLinear || nonlinear.isNonlinear {
            return L("Only linear static runs solve several load cases together. This analysis uses the load case shown here.")
        }
        if !bolts.isEmpty || !bearings.isEmpty || (contact.isEnabled && usesConformingMesh) {
            return L("Models with bolts, bearings or contact solve only the load case shown here.")
        }
        if usesConformingMesh, cases.contains(where: { !$0.hasSameSupports(as: cases[0]) }) {
            return L("The ticked load cases have different supports. On the tetrahedral mesh each run then solves only the load case shown here.")
        }
        return nil
    }

    /// Cases of the next FEM run, one step each.
    var solvedLoadCases: [FEMLoadCase] {
        guard severalLoadCasesProblem == nil else {
            return [currentLoadCase(named: loadCases.first { $0.id == activeLoadCaseID }?.name ?? L("Current loads"))]
        }
        return includedLoadCases
    }

    /// Settings with the conditions of one case; saved cases stay untouched.
    func applying(_ loadCase: FEMLoadCase) -> FEMAnalysisSettings {
        var result = self
        result.apply(loadCase)
        return result
    }

    /// The form in which inputs are compared: weights only steer the optimisation,
    /// and with several solved cases it does not matter which one is on screen.
    var comparableForSolve: FEMAnalysisSettings {
        var result = self
        let solved = solvedLoadCases
        if solved.count > 1 {
            result.apply(solved[0])
            result.loadCases = solved.map { var plain = $0; plain.name = ""; return plain }
        } else {
            result = settingsOfSingleCase
        }
        for index in result.loadCases.indices { result.loadCases[index].optimizationWeight = nil }
        return result
    }

    /// A run with one case solves the ticked one, even while another is on screen.
    var settingsOfSingleCase: FEMAnalysisSettings {
        let solved = solvedLoadCases
        guard solved.count == 1, solved[0].id != activeLoadCaseID, loadCases.contains(where: { $0.id == solved[0].id }) else { return self }
        return applying(solved[0])
    }

    /// Copies an edit of the loads into the active saved case. Switching cases,
    /// undo and loading a project change the list itself and are left alone.
    mutating func saveEdit(after old: FEMAnalysisSettings) {
        guard let id = activeLoadCaseID, id == old.activeLoadCaseID, loadCases == old.loadCases,
              let index = loadCases.firstIndex(where: { $0.id == id }) else { return }
        let now = updated(loadCases[index])
        guard !now.hasSameConditions(as: old.currentLoadCase(named: "")), now != loadCases[index] else { return }
        loadCases[index] = now
    }

    private func updated(_ saved: FEMLoadCase) -> FEMLoadCase {
        var now = saved
        let current = currentLoadCase(named: saved.name)
        now.gravityMagnitude = current.gravityMagnitude; now.autoFixMinZ = current.autoFixMinZ; now.rotation = current.rotation
        now.surfaceLoads = current.surfaceLoads; now.surfaceMoments = current.surfaceMoments; now.surfaceSupports = current.surfaceSupports
        return now
    }
}
