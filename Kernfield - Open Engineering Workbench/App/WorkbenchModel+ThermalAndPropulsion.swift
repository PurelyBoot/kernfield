import AppKit
import Foundation

extension WorkbenchModel {
    func runThermalNetwork() {
        thermalResult = nil
        thermalResultsMesh = nil
        do {
            let result = try ThermalNetworkSolver.run(settings: thermalSettings)
            thermalResult = result
            recordLocalRun("thermal.lumped", settings: thermalSettings, metrics: ["T max [°C]": result.temperaturesCelsius.values.max() ?? .nan], note: result.notes)
            thermalStatusText = result.notes
            thermalStep = .results
        } catch {
            thermalStatusText = error.localizedDescription
        }
        statusMessage = thermalStatusText
    }

    func refreshThermalResultsPreview() {
        guard let result = thermalResult else {
            thermalResultsMesh = nil
            return
        }
        do {
            thermalResultsMesh = try ThermalResultsPreview.build(
                stlPath: importedGeometryPath.isEmpty ? nil : importedGeometryPath,
                settings: thermalSettings,
                result: result,
                field: thermalPreviewField
            )
        } catch {
            thermalResultsMesh = nil
            if thermalStatusText == thermalResult?.notes {
                thermalStatusText = (thermalResult?.notes ?? "") + " · " + error.localizedDescription
            }
        }
    }

    /// Runs the transient axisymmetric jet off the main actor.
    func runRocketJetSimulation() {
        guard !isRocketJetRunning else { return }
        if rocketPerformance == nil { runRocketSizing(advanceToResults: false) }
        guard let performance = rocketPerformance else { return }
        let settings = rocketJetSettings
        let engine = rocketSettings
        let projectID = project.id
        isRocketJetRunning = true
        rocketJetProgress = 0
        rocketJetLiveChange = nil
        rocketJetStatusText = L("Starting jet simulation…")
        let cancel = RocketJetCancelFlag()
        rocketJetCancel = cancel
        rocketJetTask = Task { [weak self] in
            guard let model = self else { return }
            let started = Date()
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try RocketJetSimulation.run(
                        settings: settings, engine: engine, performance: performance,
                        progress: { fraction, time in
                            Task { @MainActor in
                                guard model.isRocketJetRunning else { return }
                                model.rocketJetProgress = fraction
                                let elapsed = Date().timeIntervalSince(started)
                                let eta = fraction > 0.02 ? elapsed * (1 - fraction) / fraction : 0
                                if let change = model.rocketJetLiveChange, settings.runUntilConverged {
                                    model.rocketJetStatusText = String(
                                        format: L("T+ %.2f ms · axis change %.1f %% (target < %.1f %%) · at most %.0f s left"),
                                        time * 1000, change * 100, settings.convergenceTolerancePercent, eta
                                    )
                                } else {
                                    model.rocketJetStatusText = String(
                                        format: L("T+ %.2f ms · %.0f %% · %.0f s left"),
                                        time * 1000, fraction * 100, eta
                                    )
                                }
                            }
                        },
                        convergence: { change in
                            Task { @MainActor in
                                guard model.isRocketJetRunning else { return }
                                model.rocketJetLiveChange = change
                            }
                        },
                        isCancelled: { cancel.isSet }
                    )
                }.value
                if model.project.id == projectID {
                    struct JetInputs: Encodable { let engine: RocketEngineSettings; let jet: RocketJetSimulationSettings }
                    model.recordLocalRun("propulsion.liquidRocket.jet", settings: JetInputs(engine: engine, jet: settings),
                                         metrics: ["t [s]": result.timing.end], note: result.convergence?.stopReason.title ?? L("Check time-step sensitivity."))
                }
                model.rocketJetResult = result
                model.rocketJetStatusText = String(format: L("%d frames · %.2f ms simulated"), result.frames.count, result.timing.end * 1000)
                if let report = result.convergence, report.stopReason != .fixedDuration {
                    model.rocketJetStatusText += " · " + report.stopReason.title
                }
            } catch is CancellationError {
                model.rocketJetStatusText = L("Jet simulation cancelled.")
            } catch {
                model.rocketJetStatusText = error.localizedDescription
            }
            model.isRocketJetRunning = false
            model.rocketJetTask = nil
        }
    }

    func cancelRocketJetSimulation() {
        rocketJetCancel.set()
        rocketJetStatusText = L("Cancelling…")
    }

    func runRocketSizing(advanceToResults: Bool = true) {
        // Invalid inputs give a message instead of a silently clamped result.
        if let issue = RocketInputValidation.engine(rocketSettings).first(where: \.isError) {
            rocketStatusText = issue.message
            statusMessage = issue.message
            return
        }
        let performance = RocketIdealPerformance.evaluate(settings: rocketSettings)
        rocketPerformance = performance
        rocketNozzleContour = RocketNozzleContourBuilder.build(
            settings: rocketSettings,
            performance: performance,
            kind: rocketSettings.nozzleContourKind
        )
        if rocketSettings.enablePlumeSketch2D {
            rocketPlumeSketch = RocketNozzleFlow2D.sketch(performance: performance, settings: rocketSettings)
        } else {
            rocketPlumeSketch = nil
        }
        let text = String(
            format: L("F≈%.0f N · Isp,SL≈%.0f s · Isp,vac≈%.0f s · ṁ≈%.3f kg/s"),
            performance.thrustNewtons,
            performance.ispSeaLevelSeconds,
            performance.ispVacuumSeconds,
            performance.massFlowKgS
        )
        rocketStatusText = text
        statusMessage = text
        if advanceToResults {
            recordLocalRun("propulsion.liquidRocket", settings: rocketSettings,
                           metrics: ["F [N]": performance.thrustNewtons, "Isp [s]": performance.ispVacuumSeconds], note: performance.notes)
            rocketStep = .results
        }
    }

    @MainActor
    func exportRocketResultsCSV() {
        guard let p = rocketPerformance else { return }
        let s = rocketSettings
        let csv = "cycle,propellant,mixture_ratio,solve_target,pc_bar,throat_diameter_mm,expansion_ratio,ambient_pa,chamber_temperature_k,bell_length_fraction,bell_start_angle_deg,bell_exit_angle_deg,thrust_n,mass_flow_kg_s,isp_ambient_s,isp_vac_s,exit_pressure_pa,exit_mach,exit_velocity_m_s,exit_temperature_k,nozzle_length_mm\n"
            + String(format: "%@,%@,%.6f,%@,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f\n",
                     s.cycle.rawValue, s.propellant.rawValue, s.mixtureRatio, s.solveTarget.rawValue,
                     p.chamberPressurePa / 1e5, s.throatDiameterMillimetres, p.expansionRatio,
                     s.ambientPressurePa, s.chamberTemperatureKelvin, s.bellLengthFraction,
                     s.bellStartAngleDegrees, s.bellExitAngleDegrees, p.thrustNewtons,
                     p.massFlowKgS, p.ispSeaLevelSeconds, p.ispVacuumSeconds, p.exitPressurePa,
                     p.exitMach, p.exitVelocityMPS, p.exitTemperatureKelvin,
                     rocketNozzleContour?.lengthMillimetres ?? 0)
        exportRocketText(csv, stem: "\(project.name)-rocket-results", ext: "csv")
    }

    @MainActor
    func exportRocketPlumeCSV() {
        guard let plume = rocketPlumeSketch else { return }
        exportRocketText(RocketNozzleFlow2D.csv(plume), stem: "\(project.name)-illustrative-plume", ext: "csv")
    }

    @MainActor
    func exportRocketSweepCSV(points: [RocketSweepPoint], parameter: RocketSweepParameter) {
        guard !points.isEmpty else { return }
        exportRocketText(RocketParameterSweep.csv(points, parameter: parameter),
                         stem: "\(project.name)-rocket-sweep-\(parameter.rawValue)", ext: "csv")
    }

    @MainActor
    private func exportRocketText(_ text: String, stem: String, ext: String) {
        do {
            let url = try rocketExportURL(stem: stem, ext: ext)
            try text.write(to: url, atomically: true, encoding: .utf8)
            rocketStatusText = L("Exported \(url.lastPathComponent)")
            statusMessage = rocketStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            rocketStatusText = error.localizedDescription
            statusMessage = rocketStatusText
        }
    }

    @MainActor
    func exportRocketNozzleCSV() {
        guard let contour = rocketNozzleContour ?? buildContourIfNeeded() else {
            rocketStatusText = L("Evaluate sizing first to build a nozzle contour.")
            statusMessage = rocketStatusText
            return
        }
        do {
            let csv = RocketNozzleContourBuilder.csv(contour: contour)
            let url = try rocketExportURL(stem: "\(project.name)-nozzle-contour", ext: "csv")
            try csv.write(to: url, atomically: true, encoding: .utf8)
            rocketStatusText = L("Exported nozzle CSV: \(url.lastPathComponent)")
            statusMessage = rocketStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            rocketStatusText = error.localizedDescription
            statusMessage = rocketStatusText
        }
    }

    @MainActor
    func exportRocketNozzleOpenSCAD() {
        guard let contour = rocketNozzleContour ?? buildContourIfNeeded() else {
            rocketStatusText = L("Evaluate sizing first to build a nozzle contour.")
            statusMessage = rocketStatusText
            return
        }
        do {
            let scad = RocketNozzleContourBuilder.openSCAD(
                contour: contour,
                name: ProjectExportNaming.sanitizeStem("\(project.name)_nozzle")
            )
            let url = try rocketExportURL(stem: "\(project.name)-nozzle", ext: "scad")
            try scad.write(to: url, atomically: true, encoding: .utf8)
            rocketStatusText = L("Exported OpenSCAD: \(url.lastPathComponent)")
            statusMessage = rocketStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            rocketStatusText = error.localizedDescription
            statusMessage = rocketStatusText
        }
    }

    @MainActor
    func exportRocketNozzleSTL() {
        guard let contour = rocketNozzleContour ?? buildContourIfNeeded() else {
            rocketStatusText = L("Evaluate sizing first to build a nozzle contour.")
            statusMessage = rocketStatusText
            return
        }
        do {
            let stl = RocketNozzleSTLWriter.asciiSTL(
                contour: contour,
                name: ProjectExportNaming.sanitizeStem("\(project.name)_nozzle")
            )
            let url = try rocketExportURL(stem: "\(project.name)-nozzle", ext: "stl")
            try stl.write(to: url, atomically: true, encoding: .utf8)
            rocketStatusText = L("Exported nozzle STL (revolve): \(url.lastPathComponent)")
            statusMessage = rocketStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            rocketStatusText = error.localizedDescription
            statusMessage = rocketStatusText
        }
    }

    private func buildContourIfNeeded() -> RocketNozzleContour? {
        let contour = RocketNozzleContourBuilder.build(
            settings: rocketSettings,
            performance: rocketPerformance,
            kind: rocketSettings.nozzleContourKind
        )
        rocketNozzleContour = contour
        return contour
    }

    @MainActor
    private func rocketExportURL(stem: String, ext: String) throws -> URL {
        let safe = ProjectExportNaming.sanitizeStem(stem)
        if let exports = exportsDirectoryURL(for: .rocket) {
            return ProjectExportNaming.nextVersionedURL(directory: exports, stem: safe, ext: ext)
        }
        let panel = NSSavePanel()
        panel.title = L("Export rocket nozzle")
        panel.nameFieldStringValue = "\(safe)_v001.\(ext)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else {
            throw PreviewCaptureError.cancelled
        }
        return url
    }
}
