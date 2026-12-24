import Foundation

struct RunEstimate {
    let ramGiB: Double
    let diskGiB: Double

    // Order-of-magnitude planning values. Sparse fill-in and parallel copies vary by case.
    init(count: Int, fem: Bool, writes: Double) {
        let scale = Double(max(0, count)) / 1_073_741_824
        ramGiB = 0.5 + scale * (fem ? 12000 : 2500)
        diskGiB = 0.1 + scale * (fem ? 2400 : 650 + 160 * max(1, writes))
    }
}

extension WorkbenchModel {
    /// The returned task ends once the copy is written; nil when there was nothing to write.
    @discardableResult
    func checkpointProject() -> Task<Void, Never>? {
        guard let url = projectBundleURL, !recoveryAvailable, !isComputeBusy else { return nil }
        do { try captureModuleConfigurations() } catch { historyWarning = error.localizedDescription; return nil }
        if let lastSavedProject {
            var current = project
            current.modifiedAt = lastSavedProject.modifiedAt
            guard current != lastSavedProject else {
                projectStore.discardRecovery(in: url)
                return nil
            }
        }
        // Encoding a large project takes time; the window must stay usable meanwhile.
        let store = projectStore, snapshot = project, count = projectSaveCount
        return Task {
            do {
                let data = try await Task.detached(priority: .utility) { try store.recoveryData(for: snapshot) }.value
                // A save or another project in between makes this state outdated.
                guard count == projectSaveCount, projectBundleURL == url else { return }
                try store.writeRecovery(data, in: url)
            } catch { historyWarning = error.localizedDescription }
        }
    }

    func resolveRecovery(restore: Bool) {
        guard let url = projectBundleURL else { return }
        do {
            if restore {
                try backUpProject(.recovery)
                try openProject(at: url, recover: true)
            }
            projectStore.discardRecovery(in: url)
            recoveryAvailable = false
        } catch { historyWarning = error.localizedDescription }
    }

    func estimateText(fem: Bool) -> String {
        let count = fem ? (femMeshQualityReport?.elementCount ?? femElementEstimate?.elements) : meshCellEstimate?.finalMeshHigh
        guard let count, count > 0 else { return L("Resource estimate unavailable until mesh dimensions are known.") }
        let steps = cfdSettings.continuesUntilConverged ? cfdSettings.iterationLimits.maximum : cfdSettings.endTimeOrIterations
        let estimate = RunEstimate(count: count, fem: fem, writes: ceil(steps / max(1, cfdSettings.writeInterval)))
        let path = fem ? calculiXCasePath : openFOAMCasePath
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: path)[.systemFreeSize] as? NSNumber)?.doubleValue
        let limit = Double(computeSettings.effectiveResources().memoryGiB)
        var text = String(format: L("Estimate · %.2f GiB RAM · %.2f GiB disk"), estimate.ramGiB, estimate.diskGiB)
        if estimate.ramGiB > limit { text += " ⚠︎ " + RunDiagnosis.guidance("out of memory") }
        if let free, estimate.diskGiB * 1_073_741_824 > free { text += " ⚠︎ " + RunDiagnosis.guidance("no space") }
        return text
    }

    private var appBuild: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String ?? "?") + " (" + (info?["CFBundleVersion"] as? String ?? "?") + ")"
    }

    func updateRun(_ analysis: AnalysisRecord, status: AnalysisStatus, configuration: ProjectModuleConfiguration?, failure: String?) {
        let fem = analysis.moduleID == "fem.calculix"
        let path = fem ? calculiXCasePath : openFOAMCasePath
        let folder = URL(fileURLWithPath: path)
        if status == .running {
            let plan = computeSettings.effectiveResources()
            var run = SimulationRun(module: analysis.moduleID, analysisID: analysis.id, name: analysis.name,
                                    geometryHash: analysis.geometrySHA256, configuration: configuration ?? analysis.preparedConfiguration,
                                    solver: fem ? "ccx" : cfdSettings.solver.rawValue)
            run.environment = ["Kernfield": appBuild, "Provider": computeSettings.provider.rawValue,
                               "CPU plan": String(plan.cpus), "RAM plan (GiB)": String(plan.memoryGiB),
                               "VM copy": String(computeSettings.usesVMLocalWorkingCopy), "Case": path,
                               "Resources": estimateText(fem: fem)]
            if !fem {
                for file in ["controlDict", "fvSchemes", "fvSolution"] {
                    run.environment[file] = try? String(contentsOf: folder.appendingPathComponent("system/" + file), encoding: .utf8)
                }
            }
            project.runs.append(run)
            return
        }
        guard let i = project.runs.lastIndex(where: { $0.analysisID == analysis.id && $0.status == .running }) else { return }
        var run = project.runs[i]
        run.finished = Date()
        run.status = status
        let logName = fem ? CalculiXSolverPipeline.logFileName() : OpenFOAMSolverPipeline.logFileName(for: run.solver)
        let logURL = folder.appendingPathComponent(logName)
        var log = ""
        if let modified = try? logURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           modified >= run.started, let handle = try? FileHandle(forReadingFrom: logURL) {
            defer { try? handle.close() }
            // Keep log parsing bounded even for overnight runs.
            let prefix = handle.readData(ofLength: 16384)
            run.version = SimulationRun.versionHeader(String(decoding: prefix, as: UTF8.self))
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 262144 ? size - 262144 : 0)
            log = String(decoding: handle.readData(ofLength: 262144), as: UTF8.self)
        }
        if status == .failed {
            let detail = failure ?? L("Cancelled")
            run.checks = [.init(run.solver, .failed, detail + " " + RunDiagnosis.guidance(detail, log: log))]
        } else if fem {
            if let mesh = femMeshQualityReport {
                run.checks.append(.init(L("Mesh quality"), mesh.level == .pass ? .pass : .review, mesh.summary, kind: .mesh))
                run.metrics["Elements"] = Double(mesh.elementCount)
            }
            run.metrics["u [m]"] = femNodalResults?.maxDisplacementMagnitude
            run.metrics["σ vM [Pa]"] = femNodalResults?.maxVonMises
            if let assessment = femResultAssessment {
                run.checks += assessment.checks.map { check in
                    .init(check.title, check.state == .pass ? .pass : check.state == .fail ? .failed : .review, check.detail)
                }
            }
            if femLoadCaseResults.count > 1 {
                let values = femLoadCaseResults.map { item in
                    item.name + (item.results.maxVonMises.map { String(format: " %.2f MPa", $0 / 1e6) } ?? "")
                }
                run.checks.append(.init(L("Load cases"), .pass, values.joined(separator: ", ")))
            }
            run.checks.append(.init(L("Mesh independence"), .unknown, L("Compare stress and displacement on a finer mesh."), kind: .meshIndependence))
        } else if let settings = try? run.configuration?.decode(CFDAnalysisSettings.self) {
            let mesh = (try? String(contentsOf: folder.appendingPathComponent("log.checkMesh"), encoding: .utf8)) ?? ""
            run.environment["MPI ranks"] = try? String(contentsOf: folder.appendingPathComponent(".kernfield.parallel-ranks"), encoding: .utf8)
            run.assessFlow(settings, mesh: mesh, log: log,
                           forces: forceCoefficients.flatMap { ($0.modifiedAt ?? .distantPast) >= run.started ? $0 : nil },
                           internalFlow: CFDInternalFlowResult.read(casePath: path, since: run.started),
                           walls: CFDWallResolution.readLatest(casePath: path, since: run.started))
            run.metrics["Cells"] = Self.cellCount(fromCheckMesh: mesh).map(Double.init)
        }
        run.metrics = run.metrics.filter { $0.value.isFinite }
        project.runs[i] = run
    }

    func recordChannelRun(_ inputs: CFDAnalysisSettings, path: String, profileError: Double?) {
        let folder = URL(fileURLWithPath: path)
        func read(_ file: String) -> String {
            (try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)) ?? ""
        }
        let solver = inputs.solver.rawValue
        let log = read(OpenFOAMSolverPipeline.logFileName(for: solver))
        var run = SimulationRun(module: "cfd." + inputs.caseKind.rawValue, name: folder.lastPathComponent,
                                configuration: try? ProjectModuleConfiguration(inputs), solver: solver,
                                version: SimulationRun.versionHeader(log))
        run.assessFlow(inputs, mesh: read("log.checkMesh"), log: log, forces: nil, internalFlow: nil, walls: [])
        run.checks.removeAll { [.forces, .massBalance, .wall, .validity].contains($0.kind) }
        run.metrics["Re"] = inputs.caseKind == .channel ? inputs.channel.reynoldsNumber : inputs.boxChannel.reynoldsNumber
        if let profileError, profileError.isFinite {
            run.metrics["Δu [%]"] = profileError * 100
            run.checks.append(.init("Couette", profileError <= 0.02 ? .pass : .review,
                                    String(format: L("Maximum profile deviation %.3g %% (guide ≤ 2 %%)."), profileError * 100)))
        }
        run.environment["controlDict"] = read("system/controlDict")
        run.finished = Date()
        run.status = inputs.caseKind == .channel && profileError == nil ? .failed : .completed
        project.runs.append(run)
        if projectBundleURL != nil {
            do { try saveProject() } catch { historyWarning = error.localizedDescription }
        }
    }

    func recordLocalRun<T: Encodable>(_ module: String, settings: T, metrics: [String: Double], note: String,
                                      ccxCase: URL? = nil) {
        do {
            var run = SimulationRun(module: module, name: module, geometryHash: activeGeometrySHA256,
                                    configuration: try ProjectModuleConfiguration(settings), solver: ccxCase == nil ? "Kernfield" : "ccx")
            run.version = appBuild
            if let ccxCase {
                let log = try? String(contentsOf: ccxCase.appendingPathComponent(CalculiXSolverPipeline.logFileName()), encoding: .utf8)
                run.version = log.flatMap(SimulationRun.versionHeader)
            }
            run.metrics = metrics.filter { $0.value.isFinite }
            let valid = !metrics.isEmpty && run.metrics.count == metrics.count
            run.checks = [.init(L("Finite results"), valid ? .pass : .failed, run.metrics.keys.sorted().joined(separator: ", ")),
                          .init(L("Model validity"), .unknown, note)]
            run.finished = Date()
            run.status = valid ? .completed : .failed
            project.runs.append(run)
            if projectBundleURL != nil { try saveProject() }
        } catch { historyWarning = error.localizedDescription }
    }
}
