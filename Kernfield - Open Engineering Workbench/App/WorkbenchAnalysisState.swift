import Foundation

private struct FEMCaseInputs: Codable, Equatable {
    var settings: FEMAnalysisSettings
    var material: EngineeringMaterial?
}

extension WorkbenchModel {
    var femStressHotspots: [FEMHotspot] {
        femNodalResults.map { femResultCache.hotspots($0, quantity: .vonMises) } ?? []
    }
    var femDisplacementHotspots: [FEMHotspot] {
        femNodalResults.map { femResultCache.hotspots($0, quantity: .displacement) } ?? []
    }
    var thermalValidationChecks: [ThermalValidationCheck] { ThermalValidation.checks(thermalSettings) }
    var femValidationChecks: [FEMValidationCheck] {
        FEMValidation.checks(
            resultWarning: resultInputWarning(moduleID: "fem.calculix"),
            mesh: femMeshQualityReport,
            material: selectedFEMMaterial,
            settings: femSettings,
            summary: femResultsSummary,
            pathologicalDisplacement: femNodalResults?.isDisplacementPathological == true,
            straightEdges: femMeshUsesStraightEdges
        )
    }
    var femMeshUsesStraightEdges: Bool {
        femSettings.usesConformingMesh && GmshTetMesh.usesStraightEdges(casePath: calculiXCasePath)
    }
    /// Verdict, safety factors and plausibility of the current FEM result.
    var femResultAssessment: FEMResultAssessment? {
        guard let summary = femResultsSummary, summary.frdPresent, femNodalResults != nil else { return nil }
        // With several materials the part closest to yield decides.
        let part = femNodalResults.flatMap(femGoverningPart)
        return FEMResultAssessment.evaluate(
            peakVonMisesPa: part?.peak ?? summary.maxVonMises,
            typicalVonMisesPa: part?.typical ?? summary.displayVonMises,
            maxDisplacementMetres: femNodalResults?.isDisplacementPathological == true ? summary.displayDisplacementMagnitude : summary.maxDisplacementMagnitude,
            modelExtentMetres: femModelExtentMetres,
            yieldStrengthPa: part?.yield ?? femEffectiveMaterial?.yieldStrengthPa,
            designSafetyFactor: topoSettings.safetyFactor,
            allowsLargeDeformation: femSettings.nonlinear.isNonlinear,
            plasticStrain: femNodalResults?.maxPlasticStrain,
            elongationAtBreakPercent: selectedFEMMaterial?.elongationAtBreakPercent
        )
    }
    var femReadinessChecks: [FEMValidationCheck] {
        FEMValidation.readiness(hasGeometry: !importedGeometryPath.isEmpty, material: selectedFEMMaterial, settings: femSettings, hasCase: femCaseIsMeshed,
                                caseProblem: femCaseProblem)
    }
    /// The solver needs job.inp; a case folder or mesh.msh alone is not enough.
    var femCaseIsMeshed: Bool {
        !calculiXCasePath.isEmpty
            && FileManager.default.fileExists(atPath: URL(fileURLWithPath: calculiXCasePath).appendingPathComponent("job.inp").path)
    }
    private var femCaseProblem: String? {
        if let femMeshFailure { return L("Meshing failed: \(femMeshFailure)") }
        return calculiXCasePath.isEmpty ? nil : L("The case exists, but the solver input is missing. Generate the mesh.")
    }
    var activeGeometryReference: GeometryReference? {
        project.geometryReferences.first(where: isActiveGeometryReference)
    }

    func activeAnalysis(moduleID: String) -> AnalysisRecord? {
        project.analysisForGeometry(moduleID: moduleID, geometryID: activeGeometryReference?.id)
    }

    func currentInputConfiguration(moduleID: String) throws -> ProjectModuleConfiguration {
        if moduleID == "fem.calculix" {
            // Fatigue is post-processing of the solved field and does not make the solve stale.
            var solved = femSettings.comparableForSolve
            solved.fatigue = .standard
            return try configurationCache.configuration("inputs.fem", of: FEMCaseInputs(settings: solved, material: selectedFEMMaterial?.solverInputs))
        }
        return try configurationCache.configuration("cfd.openfoam", of: cfdSettings)
    }

    /// Missing provenance is shown explicitly; imported historical output is not silently certified.
    func resultInputWarning(moduleID: String) -> String? {
        guard let analysis = activeAnalysis(moduleID: moduleID),
              let result = analysis.resultConfiguration,
              let originalHash = analysis.geometrySHA256 else {
            return L("Historical or unverified result: source geometry and solved settings were not recorded. Create a new case and solve to establish provenance.")
        }
        guard !geometrySourceChanged, originalHash == activeGeometrySHA256 else {
            return L("Geometry differs from the recorded case. These results belong to an earlier geometry; create and solve a new case.")
        }
        guard let current = try? currentInputConfiguration(moduleID: moduleID), current == result else {
            return L("Settings or material differ from the solved inputs. These results are historical; prepare and solve the updated case.")
        }
        return nil
    }

    func refreshGeometryFingerprint() throws {
        guard !importedGeometryPath.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
        let current = try GeometryFingerprint.sha256(at: URL(fileURLWithPath: importedGeometryPath))
        geometrySourceChanged = activeGeometrySHA256 != nil && current != activeGeometrySHA256
        guard !geometrySourceChanged else {
            throw ProjectStoreError.invalidManifest(L("Source mesh changed outside Kernfield. Re-import it to refresh geometry, voxel data and face selections."))
        }
        activeGeometrySHA256 = current
    }

    /// Recheck the file at the action boundary, including edits made outside Kernfield.
    func verifyCaseGeometry(moduleID: String) -> Bool {
        do {
            try refreshGeometryFingerprint()
            guard let analysis = activeAnalysis(moduleID: moduleID) else {
                statusMessage = L("No case is linked to the active geometry. Create a new case.")
                return false
            }
            if let hash = analysis.geometrySHA256, hash != activeGeometrySHA256 {
                statusMessage = L("Source geometry changed since case creation. Create a new case before continuing.")
                return false
            }
            return true
        } catch {
            statusMessage = L("Cannot verify source geometry: \(error.localizedDescription)")
            return false
        }
    }

    /// Metadata describes the prepared input, not an immutable archive of solver output.
    func recordPreparedInputs(moduleID: String) throws {
        guard let id = activeAnalysis(moduleID: moduleID)?.id,
              let index = project.analyses.firstIndex(where: { $0.id == id }) else { return }
        project.analyses[index].preparedConfiguration = try currentInputConfiguration(moduleID: moduleID)
        // A remesh invalidates any output previously produced inside this case directory.
        project.analyses[index].resultConfiguration = nil
        project.analyses[index].lastRunAt = nil
        project.analyses[index].status = .ready
    }

    func recordSolverOutcome(moduleID: String, status: AnalysisStatus,
                             configuration: ProjectModuleConfiguration? = nil, failure: String? = nil,
                             loadResults: (() -> Void)? = nil) {
        guard let id = activeAnalysis(moduleID: moduleID)?.id,
              let index = project.analyses.firstIndex(where: { $0.id == id }) else { return }
        project.analyses[index].status = status
        if status == .completed {
            project.analyses[index].resultConfiguration = configuration
            project.analyses[index].lastRunAt = Date()
        } else {
            project.analyses[index].resultConfiguration = nil
        }
        loadResults?()
        updateRun(project.analyses[index], status: status, configuration: configuration, failure: failure)
        do { try saveProject() }
        catch { historyWarning = error.localizedDescription; statusMessage = L("Run state could not be saved: \(error.localizedDescription)") }
    }

    func resetGeometryDependentState() {
        clearSolverSessionState()
        cfdSettings = .standard
        femSettings = .standard
        topoSettings = .standard
        cfdStep = .caseType
        femStep = .setup
        topoStep = .setup
        topoDensityField = nil
        topoOptimizationResult = nil
        topoSolvedSettings = nil
        topoSolvedLoadCases = nil
        topoCasePath = ""
        topoStatusText = L("Experimental proposal. Solve FEM for the active geometry first.")
    }
}
