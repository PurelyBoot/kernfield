//
//  WorkbenchModel+CFDStudy.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Runs the jobs of a CFD study one after another through the same steps as
/// the manual workflow (create case → mesh → solve → forces), so every
/// variant is an ordinary case that can be opened, viewed and archived later.
extension WorkbenchModel {
    func setCFDStudy(_ study: CFDStudy) {
        guard !isCFDStudyRunning else { return }
        cfdStudy = study
        saveCFDStudy()
    }

    /// Appends a run with the current settings to the queue.
    func addCurrentSetupToCFDQueue() {
        let name = openFOAMCaseName.isEmpty ? suggestedOpenFOAMCaseName() : openFOAMCaseName
        let job = CFDStudyJob(label: name, value: Double((cfdStudy?.jobs.count ?? 0) + 1))
        if var study = cfdStudy, study.kind == .queue {
            study.jobs.append(job)
            cfdStudy = study
        } else if !isCFDStudyRunning {
            cfdStudy = CFDStudy(name: L("Queue"), kind: .queue, jobs: [job])
        }
    }

    func removeCFDStudyJob(_ id: UUID) {
        guard var study = cfdStudy, study.jobs.first(where: { $0.id == id })?.status != .running else { return }
        study.jobs.removeAll { $0.id == id }
        cfdStudy = study
    }

    func startCFDStudy() {
        guard !isCFDStudyRunning, cfdStudy?.jobs.contains(where: { $0.status == .queued }) == true,
              !isComputeBusy, !isSimulationRunning else { return }
        isCFDStudyRunning = true
        cfdStudyTask = Task { [weak self] in
            await self?.runCFDStudyJobs()
        }
    }

    func cancelCFDStudy() async {
        cfdStudyTask?.cancel()
        if isSimulationRunning {
            await cancelOpenFOAMSolver()
        }
    }

    private func runCFDStudyJobs() async {
        let base = cfdSettings
        let baseName = (openFOAMCaseName.isEmpty ? suggestedOpenFOAMCaseName() : openFOAMCaseName)
        var completed = 0
        var failed = 0
        var runIDs: [UUID] = []
        defer {
            cfdSettings = base
            isCFDStudyRunning = false
            cfdStudyTask = nil
            if var study = cfdStudy {
                for index in study.jobs.indices where study.jobs[index].status == .running {
                    study.jobs[index].status = .cancelled
                }
                cfdStudy = study
            }
            saveCFDStudy()
            if let study = cfdStudy, study.kind == .meshIndependence, Set(runIDs).count == 3,
               let evaluation = CFDMeshStudyEvaluation(study: study, ratioSource: .cellCount)
                    ?? CFDMeshStudyEvaluation(study: study, ratioSource: .cellSize),
               let id = runIDs.last, let i = project.runs.firstIndex(where: { $0.id == id }),
               let j = project.runs[i].checks.firstIndex(where: { $0.kind == .meshIndependence }) {
                let cd = CFDMeshIndependence(richardson: evaluation.cd)
                let reliable = project.runs.filter { runIDs.contains($0.id) }.allSatisfy {
                    $0.checks.first { $0.kind == .forces }?.state == .pass
                }
                project.runs[i].checks[j] = .init(L("Mesh independence"), cd.isIndependent && reliable ? .pass : .review,
                    CFDMeshStudyEvaluation.summary(evaluation.cd, name: "Cd") + " · " + evaluation.ratioSource.title, kind: .meshIndependence)
                project.runs[i].metrics["GCI Cd"] = cd.gci.flatMap { $0.isFinite ? $0 : nil }
                if projectBundleURL != nil {
                    do { try saveProject() } catch { historyWarning = error.localizedDescription }
                }
            }
            ComputeEventBus.shared.post(.queueDrained(completed: completed, failed: failed))
        }

        while !Task.isCancelled, let index = cfdStudy?.jobs.firstIndex(where: { $0.status == .queued }) {
            guard var job = cfdStudy?.jobs[index] else { break }
            job.status = .running
            updateCFDStudyJob(job)
            do {
                job = try await runCFDStudyJob(job, base: base, baseName: baseName)
                job.status = .done
                if let run = project.runs.last(where: { $0.module == "cfd.openfoam" }),
                   run.status == .completed, run.environment["Case"] == job.casePath {
                    runIDs.append(run.id)
                }
                completed += 1
            } catch is CancellationError {
                job.status = .cancelled
            } catch {
                job.status = Task.isCancelled ? .cancelled : .failed
                job.message = error.localizedDescription
                if job.status == .failed { failed += 1 }
            }
            updateCFDStudyJob(job)
            saveCFDStudy()
            if job.status != .cancelled {
                postCFDStudyEvent(for: job)
            }
        }
    }

    private func runCFDStudyJob(_ input: CFDStudyJob, base: CFDAnalysisSettings, baseName: String) async throws -> CFDStudyJob {
        var job = input
        var settings = base
        if let velocity = job.inletVelocity {
            settings.inletVelocity = velocity
            for index in settings.openings.indices where settings.openings[index].role == .inlet { settings.openings[index].value = velocity }
        }
        if let cell = job.cellSizeMillimetres { settings.cellSizeMillimetres = cell }
        if let model = job.turbulenceModel { settings.turbulenceModel = model }
        let run = try await runCFDPipeline(
            caseName: "\(baseName)_\(Self.studySlug(job.label))",
            settings: settings,
            pose: CFDBodyPose(pitchDegrees: job.angleOfAttackDegrees ?? 0, yawDegrees: job.yawDegrees ?? 0,
                              heaveMillimetres: job.rideHeightMillimetres ?? 0,
                              flowDirection: settings.flowDirection, upDirection: settings.effectiveUpDirection)
        )
        job.casePath = run.casePath
        job.cells = run.cells
        job.cd = run.forces.cd
        job.cl = run.forces.cl
        job.referenceArea = run.forces.referenceArea
        job.momentLength = run.forces.momentLength
        job.message = run.forces.assessment.message
        // An extra of the study: without it the run still counts.
        if let loads = try? await cfdSurfaceLoads(casePath: run.casePath) {
            let result = loads.breakdown(settings.forceBreakdown)
            job.groupLoads = result.groups.map {
                CFDStudyGroupLoad(name: $0.name, cdA: result.drag($0.sum) / result.dynamicPressure, clA: result.lift($0.sum) / result.dynamicPressure)
            }
        }
        return job
    }

    struct CFDPipelineRun {
        var casePath: String
        var cells: Int?
        var forces: ForceCoefficientsResult
    }

    /// One unattended CFD run on the current project geometry: create case →
    /// mesh → solve → forces, through the same steps as the manual workflow.
    func runCFDPipeline(caseName: String, settings: CFDAnalysisSettings, pose: CFDBodyPose? = nil) async throws -> CFDPipelineRun {
        cfdSettings = settings
        openFOAMCaseName = caseName

        let previousCase = openFOAMCasePath
        cfdPendingPose = pose
        defer { cfdPendingPose = nil }
        await createOpenFOAMCase()
        try Task.checkCancellation()
        guard openFOAMCasePath != previousCase, FileManager.default.fileExists(atPath: openFOAMCasePath) else {
            throw CFDStudyError.step(L("Case creation failed"), statusMessage)
        }
        let casePath = openFOAMCasePath

        await runOpenFOAMMesh()
        try Task.checkCancellation()
        let checkMesh = URL(fileURLWithPath: casePath).appendingPathComponent("log.checkMesh")
        guard let meshLog = try? String(contentsOf: checkMesh, encoding: .utf8) else {
            throw CFDStudyError.step(L("Meshing failed"), meshStatusText)
        }

        forceCoefficients = nil
        await runOpenFOAMSolver()
        await awaitOpenFOAMSolverRun()
        try Task.checkCancellation()
        guard let forces = forceCoefficients else {
            throw CFDStudyError.step(L("Solve failed"), statusMessage)
        }
        return CFDPipelineRun(casePath: casePath, cells: Self.cellCount(fromCheckMesh: meshLog), forces: forces)
    }

    private func updateCFDStudyJob(_ job: CFDStudyJob) {
        guard var study = cfdStudy, let index = study.jobs.firstIndex(where: { $0.id == job.id }) else { return }
        study.jobs[index] = job
        cfdStudy = study
    }

    private func postCFDStudyEvent(for job: CFDStudyJob) {
        var figures: [ComputeFigure] = []
        if let cd = job.cd { figures.append(ComputeFigure(label: "Cd", value: String(format: "%.4f", cd))) }
        if let cl = job.cl { figures.append(ComputeFigure(label: "Cl", value: String(format: "%.4f", cl))) }
        if let cells = job.cells { figures.append(ComputeFigure(label: L("Cells"), value: "\(cells)")) }
        ComputeEventBus.shared.post(.jobFinished(ComputeJobSummary(
            id: job.id,
            title: "\(cfdStudy?.name ?? "CFD") · \(job.label)",
            moduleID: "cfd.openfoam",
            succeeded: job.status == .done,
            summary: job.status == .done
                ? figures.map { "\($0.label) \($0.value)" }.joined(separator: " · ")
                : (job.message ?? job.status.title),
            casePath: job.casePath,
            figures: figures
        )))
    }

    /// study.json (re-loadable) and study.csv next to the CFD exports.
    func saveCFDStudy() {
        guard let study = cfdStudy,
              let folder = exportsDirectoryURL(for: .cfd, run: "study-" + Self.studySlug(study.name)) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(study).write(to: folder.appendingPathComponent("study.json"), options: .atomic)
        try? study.csv().write(to: folder.appendingPathComponent("study.csv"), atomically: true, encoding: .utf8)
        // Mesh study: Richardson extrapolation of Cd/Cl next to the raw runs.
        for source in CFDRefinementRatioSource.allCases {
            guard let evaluation = CFDMeshStudyEvaluation(study: study, ratioSource: source) else { continue }
            try? evaluation.csv.write(
                to: folder.appendingPathComponent("richardson-\(source.rawValue).csv"), atomically: true, encoding: .utf8)
        }
    }

    nonisolated static func studySlug(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-."))
        let mapped = text.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        return mapped.split(separator: "-").joined(separator: "-")
    }

    nonisolated static func cellCount(fromCheckMesh text: String) -> Int? {
        text.split(whereSeparator: \.isNewline)
            .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("cells:") }
            .flatMap { Int($0.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "") }
    }
}

enum CFDStudyError: LocalizedError {
    case step(String, String)

    var errorDescription: String? {
        switch self {
        case .step(let step, let detail): return detail.isEmpty ? step : "\(step): \(detail)"
        }
    }
}
