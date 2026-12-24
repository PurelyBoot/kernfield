//
//  WorkbenchModel+FEMStudies.swift
//  Kernfield - Open Engineering Workbench
//
//  Tetrahedral meshing inputs, part materials, adaptive meshing and mesh
//  convergence studies. Both loops run the same steps as the manual workflow.
//

import AppKit
import Foundation
import simd

extension WorkbenchModel {
    // MARK: Materials

    /// Main material with its values at operating temperature.
    var femEffectiveMaterial: EngineeringMaterial? {
        selectedFEMMaterial.map { femSettings.temperature.effectiveMaterial($0) }
    }

    /// Own materials of single parts, by part number.
    var femBodyMaterials: [Int: EngineeringMaterial] {
        guard femSettings.usesConformingMesh, femSettings.contact.isEnabled else { return [:] }
        var out: [Int: EngineeringMaterial] = [:]
        for body in femSettings.bodies {
            if let id = body.materialID, let material = availableMaterials.first(where: { $0.id == id }) { out[body.body] = material }
        }
        return out
    }

    func femMaterial(ofBody body: Int) -> EngineeringMaterial? {
        femBodyMaterials[body].map { femSettings.temperature.effectiveMaterial($0, usesTable: false) } ?? femEffectiveMaterial
    }

    func femBodyName(_ body: Int) -> String {
        femSettings.bodies.first { $0.body == body }.flatMap { $0.name.isEmpty ? nil : $0.name } ?? L("Part \(body)")
    }

    /// Part with the smallest safety factor: its peak, 95 % stress and yield strength.
    func femGoverningPart(_ nodal: FEMNodalResults) -> (body: Int, peak: Double, typical: Double, yield: Double)? {
        guard !femBodyMaterials.isEmpty, !nodal.nodeBodies.isEmpty else { return nil }
        return femResultCache.partStresses(nodal).compactMap { body, stress -> (body: Int, peak: Double, typical: Double, yield: Double)? in
            guard stress.peak > 0, let yield = femMaterial(ofBody: body)?.yieldStrengthPa, yield > 0 else { return nil }
            return (body, stress.peak, stress.typical, yield)
        }.min { $0.yield / $0.peak < $1.yield / $1.peak }
    }

    /// Yield strength per node; nil when one material fills the model.
    func femNodeYields(_ nodal: FEMNodalResults) -> [Double]? {
        guard !femBodyMaterials.isEmpty, !nodal.nodeBodies.isEmpty else { return nil }
        let bodies = Set(nodal.nodeBodies)
        let yields = Dictionary(uniqueKeysWithValues: bodies.map { ($0, femMaterial(ofBody: Int($0))?.yieldStrengthPa ?? 0) })
        return nodal.nodeBodies.map { yields[$0] ?? 0 }
    }

    // MARK: Exact geometry

    /// Tetrahedra only bend correctly with mid-side nodes.
    func selectConformingFEMMesh() {
        femSettings.meshMethod = .tetrahedral
        femSettings.elementOrder = .second
    }

    /// STEP master of the active part; nil for STL parts and for assemblies
    /// with parts left out or mirrored, whose STEP differs from the work mesh.
    var femSTEPMaster: String? {
        guard let reference = activeGeometryReference, let master = reference.masterRelativePath,
              ["step", "stp"].contains((master as NSString).pathExtension.lowercased()) else { return nil }
        if let selection = reference.stepAssemblySelection, !selection.isEmpty { return nil }
        let path = projectBundleURL?.appendingPathComponent(master).path ?? master
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    func femTetGeometrySource() async -> FEMTetGeometrySource? {
        guard femSettings.usesConformingMesh, let step = femSTEPMaster else { return nil }
        let stl = URL(fileURLWithPath: importedGeometryPath), box = geometryBoundingBox
        let scale = await Task.detached { () -> Double in
            if let known = (try? STEPFaceCatalog.load(forSTL: stl))?.unitScale { return known }
            // Older work meshes did not store the scale: compare the sizes.
            return box.map { Self.stepUnitScale(step: URL(fileURLWithPath: step), meshBox: $0) } ?? 1
        }.value
        return FEMTetGeometrySource(stepPath: step, unitScale: scale)
    }

    /// A flat flange is held by a fixed support, not by a bearing.
    func replaceBearingWithFixedSupport(_ id: UUID) {
        guard let bearing = femSettings.bearings.first(where: { $0.id == id }) else { return }
        femSettings.bearings.removeAll { $0.id == id }
        femSettings.surfaceSupports.append(FEMSurfaceSupport(region: bearing.region))
        persistFEMSettingsToManifest()
    }

    // MARK: After a solve

    /// Bolt, bearing and contact forces plus the mesh error, off the main actor.
    func refreshFEMDerivedResults() {
        femCouplingResults = nil
        femErrorEstimate = nil
        guard let nodal = femNodalResults, femModalResults == nil, !calculiXCasePath.isEmpty else { return }
        let casePath = calculiXCasePath
        let input = femErrorInput(nodal)
        Task {
            let derived = await Task.detached(priority: .userInitiated) {
                (FEMCouplingResults.load(casePath: casePath, results: nodal), input.flatMap(FEMErrorEstimate.estimate))
            }.value
            guard casePath == calculiXCasePath, femNodalResults != nil else { return }
            femCouplingResults = derived.0
            femErrorEstimate = derived.1
        }
    }

    func femErrorInput(_ nodal: FEMNodalResults) -> FEMErrorEstimate.Input? {
        guard femSettings.usesConformingMesh, femSettings.analysisKind == .staticLinear, let material = femEffectiveMaterial else { return nil }
        // Worst values of several cases are no stress field; the case with the highest stress is judged.
        let nodal = nodal.isEnvelope
            ? femLoadCaseResults.max { ($0.results.maxVonMises ?? 0) < ($1.results.maxVonMises ?? 0) }?.results ?? nodal : nodal
        let settings = femSettings
        var input = FEMErrorEstimate.Input(
            results: nodal, material: material, targetPercent: settings.tetMesh.adaptive.targetErrorPercent,
            maximumNodes: settings.tetMesh.adaptive.maximumNodes,
            minimumSizeMillimetres: settings.tetMesh.effectiveMinimum(elementSize: settings.elementSizeMillimetres),
            maximumSizeMillimetres: settings.elementSizeMillimetres)
        for body in Set(nodal.elementBodies) {
            guard let own = femMaterial(ofBody: body) else { continue }
            input.materials[body] = own
            if settings.temperature.isEnabled {
                let change = settings.temperature.operatingCelsius - settings.temperature.referenceCelsius
                input.thermalStrain[body] = (own.thermalExpansionPerK ?? 0) * change
            }
        }
        input.isElastic = !settings.nonlinear.isNonlinear && !settings.nonlinear.directionalStiffness
        return input
    }

    // MARK: Study control

    private var canStartFEMStudy: Bool {
        !isFEMStudyRunning && !isComputeBusy && !isSimulationRunning && !isFEMSimulationRunning && !isOptimizationRunning
            && !importedGeometryPath.isEmpty && selectedFEMMaterial != nil
    }

    func cancelFEMStudy() async {
        femStudyTask?.cancel()
        if isFEMSimulationRunning { await cancelCalculiXSolver() }
    }

    /// Case → mesh → solve; throws with the message of the failed step.
    private func solveFEMOnce(createsCase: Bool, usesSizeField: Bool = false) async throws -> FEMNodalResults {
        if createsCase {
            let previous = calculiXCasePath
            await createCalculiXCase()
            try Task.checkCancellation()
            guard calculiXCasePath != previous, !calculiXCasePath.isEmpty else {
                throw CFDStudyError.step(L("FEM case creation failed"), statusMessage)
            }
        }
        let mesh = URL(fileURLWithPath: calculiXCasePath).appendingPathComponent("job.inp")
        let before = (try? FileManager.default.attributesOfItem(atPath: mesh.path)[.modificationDate]) as? Date
        await runCalculiXMesh(usesSizeField: usesSizeField)
        try Task.checkCancellation()
        let after = (try? FileManager.default.attributesOfItem(atPath: mesh.path)[.modificationDate]) as? Date
        guard let after, after != before else { throw CFDStudyError.step(L("Meshing failed"), femMeshStatusText) }
        femResultsSummary = nil
        femNodalResults = nil
        await runCalculiXSolver()
        await awaitCalculiXSolverRun()
        try Task.checkCancellation()
        guard femResultsSummary?.frdPresent == true, let nodal = femNodalResults else {
            throw CFDStudyError.step(L("FEM solve failed"), femSolveStatusText)
        }
        return nodal
    }

    // MARK: Adaptive mesh

    func startFEMAdaptiveMesh() {
        guard canStartFEMStudy, femSettings.usesConformingMesh, femSettings.analysisKind == .staticLinear else { return }
        isFEMStudyRunning = true
        femAdaptivePasses = []
        femStudyMessage = L("Solving the start mesh…")
        femStudyTask = Task { [weak self] in
            guard let self else { return }
            do {
                self.femStudyMessage = try await self.runAdaptivePasses()
            } catch is CancellationError {
                self.femStudyMessage = L("Cancelled.")
            } catch {
                self.femStudyMessage = Task.isCancelled ? L("Cancelled.") : error.localizedDescription
            }
            self.isFEMStudyRunning = false
            self.femStudyTask = nil
            self.statusMessage = self.femStudyMessage
        }
    }

    private func runAdaptivePasses() async throws -> String {
        let limits = femSettings.tetMesh.adaptive
        var nodal = try await solveFEMOnce(createsCase: calculiXCasePath.isEmpty)
        for pass in 0...max(limits.maximumPasses, 0) {
            guard let input = femErrorInput(nodal) else { throw CFDStudyError.step(L("Adaptive mesh"), L("The result has no element stresses.")) }
            let estimate = await Task.detached(priority: .userInitiated) { FEMErrorEstimate.estimate(input) }.value
            guard let estimate else { throw CFDStudyError.step(L("Adaptive mesh"), L("The mesh error could not be estimated.")) }
            femAdaptivePasses.append(FEMAdaptivePass(id: pass, nodes: nodal.nodes.count, errorPercent: estimate.relativeErrorPercent,
                                                     maxVonMisesMPa: (nodal.maxVonMises ?? 0) / 1e6, maxDisplacementMillimetres: nodal.maxDisplacementMagnitude * 1000))
            if estimate.relativeErrorPercent <= limits.targetErrorPercent {
                return String(format: L("Target reached: estimated error %.1f %% with %d nodes."), estimate.relativeErrorPercent, nodal.nodes.count)
            }
            guard pass < limits.maximumPasses else { break }
            if nodal.nodes.count >= limits.maximumNodes {
                return String(format: L("Stopped at the node limit: estimated error %.1f %%."), estimate.relativeErrorPercent)
            }
            femStudyMessage = String(format: L("Pass %d: error %.1f %%, refining to about %d nodes…"), pass + 1, estimate.relativeErrorPercent, estimate.predictedNodes)
            let folder = URL(fileURLWithPath: calculiXCasePath)
            try await Task.detached {
                let mesh = try CalculiXInpWriter.parseMSH2(at: folder.appendingPathComponent(CalculiXVoxelMesher.meshFileName))
                try GmshTetMesh.sizeField(mesh: mesh, sizesMillimetres: estimate.nodalSizesMillimetres)
                    .write(to: folder.appendingPathComponent(GmshTetMesh.sizeFieldFileName), atomically: true, encoding: .utf8)
            }.value
            nodal = try await solveFEMOnce(createsCase: false, usesSizeField: true)
        }
        let last = femAdaptivePasses.last?.errorPercent ?? 0
        return String(format: L("All passes done: estimated error %.1f %%."), last)
    }

    // MARK: Convergence study

    func startFEMConvergenceStudy() {
        guard canStartFEMStudy, let study = femConvergenceStudy, study.levels.count >= 3,
              study.levels.allSatisfy({ $0.elementSizeMillimetres > 0 }) else { return }
        isFEMStudyRunning = true
        for index in study.levels.indices {
            femConvergenceStudy?.levels[index] = .init(id: study.levels[index].id, elementSizeMillimetres: study.levels[index].elementSizeMillimetres)
        }
        femStudyTask = Task { [weak self] in
            await self?.runConvergenceLevels()
            self?.isFEMStudyRunning = false
            self?.femStudyTask = nil
        }
    }

    private func runConvergenceLevels() async {
        let base = femSettings
        let name = calculiXCaseName.isEmpty ? suggestedCalculiXCaseName() : calculiXCaseName
        // Coarse first: the finest case stays open afterwards.
        let order = (femConvergenceStudy?.levels ?? []).sorted { $0.elementSizeMillimetres > $1.elementSizeMillimetres }.map(\.id)
        var solved = base
        for id in order {
            guard var level = femConvergenceStudy?.levels.first(where: { $0.id == id }) else { continue }
            if Task.isCancelled { level.status = .cancelled; update(level); continue }
            level.status = .running
            update(level)
            // Local sizes and curvature follow, so every mesh is a scaled copy.
            let factor = level.elementSizeMillimetres / max(base.elementSizeMillimetres, 1e-9)
            var settings = base
            settings.elementSizeMillimetres = level.elementSizeMillimetres
            settings.tetMesh.minimumSizeMillimetres *= factor
            for index in settings.tetMesh.refinements.indices { settings.tetMesh.refinements[index].sizeMillimetres *= factor }
            if base.tetMesh.elementsPerTurn > 0 {
                settings.tetMesh.elementsPerTurn = max(6, Int((Double(base.tetMesh.elementsPerTurn) / factor).rounded()))
            }
            femSettings = settings
            calculiXCaseName = name + "_h" + String(format: "%.3g", level.elementSizeMillimetres).replacingOccurrences(of: ".", with: "p")
            do {
                let nodal = try await solveFEMOnce(createsCase: true)
                level.casePath = calculiXCasePath
                level.nodeCount = nodal.nodes.count
                level.maxDisplacementMillimetres = nodal.maxDisplacementMagnitude * 1000
                level.maxVonMisesMPa = nodal.maxVonMises.map { $0 / 1e6 }
                if let p = femConvergenceStudy?.probe, p.count == 3 {
                    let point = SIMD3(p[0], p[1], p[2])
                    level.probeVonMisesMPa = await Task.detached { FEMStressPath.value(nodal, at: point)?.vonMises }.value.map { $0 / 1e6 }
                }
                level.status = .done
                solved = femSettings
            } catch {
                level.status = Task.isCancelled ? .cancelled : .failed
                level.message = level.status == .failed ? error.localizedDescription : nil
            }
            update(level)
            saveFEMConvergenceStudy()
        }
        if !Task.isCancelled, let last = femConvergenceStudy?.levels.first(where: { $0.id == order.last }), last.status == .done {
            femSettings = solved
        } else {
            femSettings = base
        }
    }

    private func update(_ level: FEMConvergenceStudy.Level) {
        guard let index = femConvergenceStudy?.levels.firstIndex(where: { $0.id == level.id }) else { return }
        femConvergenceStudy?.levels[index] = level
    }

    private func saveFEMConvergenceStudy() {
        guard let study = femConvergenceStudy, let folder = exportsDirectoryURL(for: .fem, run: "mesh-study") else { return }
        try? study.csv.write(to: folder.appendingPathComponent("mesh-study.csv"), atomically: true, encoding: .utf8)
        try? JSONEncoder().encode(study).write(to: folder.appendingPathComponent("mesh-study.json"), options: .atomic)
    }

    // MARK: Files

    func exportFEMText(_ text: String, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.directoryURL = femExportsDirectoryURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            statusMessage = L("Exported \(url.lastPathComponent)")
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

struct FEMAdaptivePass: Equatable, Sendable, Identifiable {
    var id: Int
    var nodes: Int
    var errorPercent: Double
    var maxVonMisesMPa: Double
    var maxDisplacementMillimetres: Double
}
