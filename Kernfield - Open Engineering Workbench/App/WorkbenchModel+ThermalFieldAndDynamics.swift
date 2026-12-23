//
//  WorkbenchModel+ThermalFieldAndDynamics.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation

extension WorkbenchModel {
    // MARK: Modal

    func selectFEMMode(_ index: Int) {
        guard let modal = femModalResults, modal.modes.indices.contains(index) else { return }
        femSelectedMode = index
        femNodalResults = modal.nodalResults(mode: index)
        refreshFEMResultsMesh()
    }

    // MARK: Fatigue

    func refreshFEMFatigue() {
        femFatigueResult = nil
        femFatigueError = nil
        guard femSettings.fatigue.isEnabled, femSettings.analysisKind == .staticLinear,
              let nodal = femNodalResults, nodal.maxVonMises != nil else { return }
        guard let material = selectedFEMMaterial else {
            femFatigueError = L("Select a material.")
            return
        }
        do {
            var worst: FEMFatigue.Result?
            if nodal.nodeBodies.isEmpty || femBodyMaterials.isEmpty {
                worst = try FEMFatigue.assess(results: nodal, material: material, settings: femSettings.fatigue)
            } else {
                // Each part against its own S-N curve; the worst one is shown.
                for body in Set(nodal.nodeBodies).sorted() {
                    let indices = nodal.nodes.indices.filter { nodal.nodeBodies[$0] == body }
                    var part = nodal
                    part.nodes = indices.map { nodal.nodes[$0] }
                    let own = femBodyMaterials[Int(body)] ?? material
                    var result = try FEMFatigue.assess(results: part, material: own, settings: femSettings.fatigue)
                    result.worstNodeIndex = result.worstNodeIndex.map { indices[$0] }
                    result.notes.append(L("Decisive part: \(femBodyName(Int(body))), \(own.name)."))
                    let current = worst.map { ($0.worstDamage, -$0.minimumSafetyFactor) } ?? (-1, -.infinity)
                    if (result.worstDamage, -result.minimumSafetyFactor) > current { worst = result }
                }
            }
            femFatigueResult = worst
        } catch {
            femFatigueError = error.localizedDescription
        }
    }

    // MARK: Thermal field

    var selectedThermalFieldMaterial: EngineeringMaterial? {
        guard let id = thermalSettings.field.materialID else { return nil }
        return availableMaterials.first { $0.id == id }
    }

    func refreshThermalFieldMesh() {
        guard let result = thermalFieldResult else {
            thermalFieldMesh = nil
            thermalStressMesh = nil
            return
        }
        let frame = max(0, min(thermalFieldFrame, result.frames.count - 1))
        thermalFieldMesh = result.meshData(frame: frame)
        if var stress = result.stress {
            stress.surfaceTriangles = stress.surfaceTriangles.isEmpty ? result.surfaceTriangles : stress.surfaceTriangles
            thermalStressMesh = stress.meshData(quantity: .vonMises)
        } else {
            thermalStressMesh = nil
        }
    }

    func runThermalField() async {
        guard thermalSettings.mode.isField else { return }
        guard !isComputeBusy, !isThermalFieldRunning else { return }
        guard !importedGeometryPath.isEmpty else {
            thermalStatusText = L("Activate an imported geometry first.")
            return
        }
        guard let material = selectedThermalFieldMaterial else {
            thermalStatusText = L("Select a material with thermal conductivity.")
            return
        }
        guard !computeSettings.macPath.isEmpty else {
            thermalStatusText = CalculiXCaseBuilderError.macPathMissing.localizedDescription
            return
        }
        isThermalFieldRunning = true
        isComputeBusy = true
        computeProgress = 0.02
        thermalFieldResult = nil
        refreshThermalFieldMesh()
        defer {
            isThermalFieldRunning = false
            isComputeBusy = false
            computeProgress = 0
        }
        do {
            let preflight = ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings)
            try await preflight.ensureRemoteTools([.multipass, .calculiX], casePath: computeSettings.macPath) { [weak self] message in
                self?.thermalStatusText = message
            }
            let name = URL(fileURLWithPath: importedGeometryPath).deletingPathExtension().lastPathComponent
            let inputs = thermalSettings
            let (result, folder) = try await ThermalFieldRunner.run(
                model: self, caseName: "Thermal_\(name)", stlPath: importedGeometryPath,
                settings: thermalSettings, material: material, keepCase: true
            ) { [weak self] message, progress in
                self?.thermalStatusText = message
                self?.computeProgress = progress
            }
            struct FieldInputs: Encodable { let settings: ThermalAnalysisSettings; let material: EngineeringMaterial }
            recordLocalRun("thermal.field", settings: FieldInputs(settings: inputs, material: material),
                           metrics: ["T min [°C]": result.minimumCelsius, "T max [°C]": result.maximumCelsius],
                           note: result.notes, ccxCase: folder)
            thermalFieldResult = result
            thermalFieldFrame = result.frames.count - 1
            refreshThermalFieldMesh()
            thermalStatusText = String(format: L("Temperature %.2f … %.2f °C. %@"), result.minimumCelsius, result.maximumCelsius, result.notes)
            thermalStep = .results
        } catch {
            presentToolchainFailure(error) { [weak self] text in self?.thermalStatusText = text }
        }
        statusMessage = thermalStatusText
    }

    func exportThermalFieldCSV() {
        guard let result = thermalFieldResult else {
            thermalStatusText = L("No thermal result is available to export.")
            return
        }
        let panel = NSSavePanel()
        panel.title = L("Export thermal results CSV")
        panel.nameFieldStringValue = "thermal_field.csv"
        panel.directoryURL = exportsDirectoryURL(for: .thermal)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try result.csv().write(to: url, atomically: true, encoding: .utf8)
            thermalStatusText = L("Exported thermal results: \(url.lastPathComponent)")
            NSWorkspace.shared.open(url)
        } catch { thermalStatusText = L("Thermal result export failed: \(error.localizedDescription)") }
    }
}
