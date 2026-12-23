//
//  CompanionController+Timeline.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation

/// What the timeline watcher saw on its previous pass, so that only changes
/// become entries. Re-primed whenever another project is opened.
struct TimelineWatch {
    var projectID: UUID?
    var geometrySHA: String?
    var cfdMeshKey: String?
    var femMeshKey: String?
    var topoRunCount = 0
    var rocketPerformance: RocketPerformanceResult?
    var tick = 0
}

extension CompanionController {
    // MARK: - Recording

    /// A run ended (detected from the workbench state): log it in the project
    /// timeline with its key figures and push it.
    func recordOutcome(_ detected: DetectedEvent, event: CompanionEvent, model: WorkbenchModel) {
        guard let module = detected.module else { return }
        let outcome: TimelineEntry.Outcome
        switch detected.kind {
        case .finished: outcome = .success
        case .diverged: outcome = .diverged
        case .cancelled: outcome = .cancelled
        case .failed: outcome = .failed
        default: return
        }
        let finished = detected.kind == .finished
        var entry: TimelineEntry
        var converged: String?
        switch module {
        case "cfd":
            entry = TimelineEntry(id: "cfd-run-\(UUID().uuidString)", date: Date(), kind: .cfdRun, module: "cfd",
                                  title: model.openFOAMCaseName, detail: detected.message, outcome: outcome,
                                  figures: finished ? Self.cfdFigures(model) : [],
                                  casePath: model.openFOAMCasePath.isEmpty ? nil : model.openFOAMCasePath)
            if finished, Self.cfdLogShowsConvergence(casePath: model.openFOAMCasePath, solver: model.cfdSettings.solver.rawValue) {
                converged = L("CFD \(model.openFOAMCaseName): residuals converged.")
            }
        case "fem":
            entry = TimelineEntry(id: "fem-run-\(UUID().uuidString)", date: Date(), kind: .femRun, module: "fem",
                                  title: model.calculiXCaseName, detail: detected.message, outcome: outcome,
                                  figures: finished ? Self.femFigures(model.femResultAssessment) : [],
                                  casePath: model.calculiXCasePath.isEmpty ? nil : model.calculiXCasePath)
        default:
            entry = TimelineEntry(id: "rocket-run-\(UUID().uuidString)", date: Date(), kind: .rocketRun, module: "rocket",
                                  title: L("Jet simulation"), detail: detected.message, outcome: outcome,
                                  figures: finished ? Self.rocketRunFigures(model) : [])
            if finished, model.rocketJetResult?.convergence?.stopReason == .converged {
                converged = L("Rocket jet converged (Mach disks settled) · \(model.rocketJetStatusText).")
            }
        }
        appendTimeline(entry, model: model)
        if let converged {
            // One push per run: "convergence reached" replaces "finished".
            let convergence = eventLog.append(.success, .convergence, converged)
            push(convergence, module: module, figures: entry.figures)
        } else {
            push(event, module: module, figures: entry.figures)
        }
    }

    /// Changes that are not runs: meshes, geometry versions, topology runs,
    /// rocket sizings. Checked every third second.
    func watchTimeline(_ model: WorkbenchModel) {
        timelineWatch.tick += 1
        guard timelineWatch.tick % 3 == 0 else { return }
        let cfdMesh = Self.meshKey(casePath: model.openFOAMCasePath, stages: ["checkMesh"])
        let femMesh = Self.meshKey(casePath: model.calculiXCasePath, stages: ["gmsh volume mesh", "Voxel mesh reuse"])
        let primed = timelineWatch.projectID == model.project.id
        defer {
            timelineWatch.projectID = model.project.id
            timelineWatch.geometrySHA = model.activeGeometrySHA256
            timelineWatch.cfdMeshKey = cfdMesh
            timelineWatch.femMeshKey = femMesh
            timelineWatch.topoRunCount = model.topoRunHistory.count
            timelineWatch.rocketPerformance = model.rocketPerformance
        }
        guard primed else { return }

        if let sha = model.activeGeometrySHA256, sha != timelineWatch.geometrySHA {
            var figures: [ComputeFigure] = []
            if model.geometryTriangleCount > 0 { figures.append(ComputeFigure(label: L("Triangles"), value: model.geometryTriangleCount.formatted())) }
            if let box = model.geometryBoundingBox {
                figures.append(ComputeFigure(label: L("Bounding box"), value: String(format: "%.4g × %.4g × %.4g", box.length, box.width, box.height)))
            }
            appendTimeline(TimelineEntry(id: "geometry-\(sha.prefix(16))-\(Int(Date().timeIntervalSince1970))", date: Date(), kind: .geometry,
                                         module: "geometry", title: model.activeGeometryReference?.displayName ?? L("Geometry"),
                                         detail: "SHA-256 \(sha.prefix(12))…", outcome: .info, figures: figures), model: model)
        }
        if let key = cfdMesh, key != timelineWatch.cfdMeshKey {
            var figures: [ComputeFigure] = []
            if let log = try? String(contentsOf: URL(fileURLWithPath: model.openFOAMCasePath).appendingPathComponent("log.checkMesh"), encoding: .utf8),
               let cells = ProjectTimelineBuilder.cellCount(checkMeshLog: log) {
                figures.append(ComputeFigure(label: L("Cells"), value: cells.formatted()))
            }
            appendTimeline(TimelineEntry(id: "cfd-mesh-\(key.hashValue)-\(Int(Date().timeIntervalSince1970))", date: Date(), kind: .mesh, module: "cfd",
                                         title: model.openFOAMCaseName, detail: model.meshStatusText, outcome: .success,
                                         figures: figures, casePath: model.openFOAMCasePath), model: model)
        }
        if let key = femMesh, key != timelineWatch.femMeshKey, !model.isComputeBusy {
            appendTimeline(TimelineEntry(id: "fem-mesh-\(key.hashValue)-\(Int(Date().timeIntervalSince1970))", date: Date(), kind: .mesh, module: "fem",
                                         title: model.calculiXCaseName, detail: model.femMeshStatusText,
                                         outcome: model.femMeshFailure == nil ? .success : .failed,
                                         casePath: model.calculiXCasePath), model: model)
        }
        if model.topoRunHistory.count > timelineWatch.topoRunCount, let run = model.topoRunHistory.last {
            appendTimeline(TimelineEntry(id: "topo-\(run.id.uuidString)", date: run.date, kind: .topoRun, module: "topo",
                                         title: run.title, outcome: .success, figures: Self.topoFigures(run)), model: model)
        }
        if let performance = model.rocketPerformance, performance != timelineWatch.rocketPerformance {
            appendTimeline(TimelineEntry(id: "rocket-sizing-\(UUID().uuidString)", date: Date(), kind: .rocketSizing, module: "rocket",
                                         title: L("Rocket sizing"), detail: model.rocketStatusText, outcome: .info,
                                         figures: Self.rocketSizingFigures(performance)), model: model)
        }
    }

    /// Queue and study events from `ComputeEventBus`.
    func handle(computeEvent: ComputeEvent) {
        guard let model else { return }
        switch computeEvent {
        case .jobFinished(let job):
            let module = ProjectTimelineBuilder.module(forModuleID: job.moduleID)
            appendTimeline(TimelineEntry(id: "queue-\(job.id.uuidString)", date: job.finishedAt, kind: .queueJob, module: module,
                                         title: job.title, detail: job.summary, outcome: job.succeeded ? .success : .failed,
                                         figures: job.figures, casePath: job.casePath), model: model)
            let event = eventLog.append(job.succeeded ? .success : .error, .queue,
                                        job.succeeded ? L("Queue job finished: \(job.title) · \(job.summary)")
                                                      : L("Queue job failed: \(job.title) · \(job.summary)"))
            push(event, module: module, figures: job.figures)
        case .queueDrained(let completed, let failed):
            let event = eventLog.append(failed == 0 ? .success : .warning, .queue,
                                        L("Queue finished: \(completed) done, \(failed) failed."))
            push(event, module: "cfd", figures: [])
        case .convergenceReached(let module, let caseName, let detail):
            let event = eventLog.append(.success, .convergence, L("Convergence reached: \(caseName) · \(detail)"))
            push(event, module: ProjectTimelineBuilder.module(forModuleID: module), figures: [])
        }
    }

    private func appendTimeline(_ entry: TimelineEntry, model: WorkbenchModel) {
        guard let bundle = model.projectBundleURL else { return }
        ProjectTimelineStore.append(entry, bundle: bundle)
    }

    /// Recorded plus reconstructed entries, newest first.
    func timeline(limit: Int = 400) -> [TimelineEntry] {
        guard let model else { return [] }
        return ProjectTimelineBuilder.full(project: model.project, bundle: model.projectBundleURL, limit: limit)
    }

    // MARK: - Push with preview

    /// ntfy push with a preview image of the module's current view and a link
    /// to the matching tab of the companion page.
    func push(_ event: CompanionEvent, module: String?, figures: [ComputeFigure]) {
        guard let plan = Self.pushPlan(for: event, settings: settings) else { return }
        guard let topic = settings.ntfyURL else { return }
        let title = "Kernfield · \(model?.project.name ?? "") · \(plan.headline)"
        var message = event.message
        let extra = figures.prefix(4).map { "\($0.label) \($0.value)" }.joined(separator: " · ")
        if !extra.isEmpty, !message.contains(extra) { message += "\n" + extra }
        let click = Self.deepLink(pageURL: pageURL, module: module)
        let image = settings.attachPreviewImage ? previewImage(for: module) : nil
        Task {
            do {
                try await CompanionNtfy.send(topicURL: topic, title: title, message: message, priority: plan.priority,
                                             tags: plan.tags, clickURL: click, image: image)
                notificationStatus = L("Last notification sent \(Date().formatted(date: .omitted, time: .shortened)).")
            } catch {
                notificationStatus = L("Notification failed: \(error.localizedDescription)")
            }
        }
    }

    struct PushPlan: Equatable {
        var headline: String
        var priority: Int
        var tags: [String]
    }

    /// Which events push, and how loud. Nil = no push for this event.
    static func pushPlan(for event: CompanionEvent, settings: CompanionSettings) -> PushPlan? {
        switch event.kind {
        case .finished:
            return settings.notifyOnFinished ? PushPlan(headline: L("finished"), priority: 3, tags: ["white_check_mark"]) : nil
        case .convergence:
            return settings.notifyOnFinished ? PushPlan(headline: L("converged"), priority: 3, tags: ["chart_with_upwards_trend"]) : nil
        case .queue:
            if event.level == .error || event.level == .warning {
                return settings.notifyOnFailure ? PushPlan(headline: L("queue"), priority: 4, tags: ["inbox_tray", "x"]) : nil
            }
            return settings.notifyOnFinished ? PushPlan(headline: L("queue"), priority: 3, tags: ["inbox_tray"]) : nil
        case .failed:
            return settings.notifyOnFailure ? PushPlan(headline: L("failed"), priority: 4, tags: ["x"]) : nil
        case .diverged:
            return settings.notifyOnFailure ? PushPlan(headline: L("diverged"), priority: 5, tags: ["warning"]) : nil
        default:
            return nil
        }
    }

    /// `http://100.x:8787/?m=rocket` opens the page on that module's tab.
    static func deepLink(pageURL: String?, module: String?) -> String? {
        guard let pageURL else { return nil }
        guard let module, ["cfd", "fem", "rocket", "topo", "timeline"].contains(module) else { return pageURL }
        return pageURL + "?m=" + (module == "topo" ? "timeline" : module)
    }

    /// The view the user would look at: the live 3D viewer, else the force
    /// chart (CFD) or the last jet frame (rocket).
    func previewImage(for module: String?) -> Data? {
        if module == "rocket" { return rocketImagePNG(mode: .visual) }
        if let snapshot = CompanionPreviewRegistry.shared.snapshotPNG(maxDimension: 1200) { return snapshot }
        if module == "cfd", let forces = model?.forceCoefficients {
            let svg = CompanionForceChart.svg(history: CompanionStateEncoding.downsample(forces.history, limit: 600),
                                              averagingStart: forces.averagingStartTime, width: 960, height: 450)
            if let image = NSImage(data: Data(svg.utf8)) {
                return CompanionPreviewRegistry.pngData(image, maxDimension: 1200)
            }
        }
        return nil
    }

    // MARK: - Key figures

    static func cfdFigures(_ model: WorkbenchModel) -> [ComputeFigure] {
        var figures: [ComputeFigure] = []
        if let forces = model.forceCoefficients {
            figures += [
                ComputeFigure(label: "Cd", value: String(format: "%.4f", forces.cd)),
                ComputeFigure(label: "Cl", value: String(format: "%.4f", forces.cl)),
                ComputeFigure(label: L("Drag force"), value: String(format: "%.2f N", forces.dragForce)),
                ComputeFigure(label: L("Lift force"), value: String(format: "%.2f N", forces.liftForce)),
                ComputeFigure(label: L("Assessment"), value: forces.assessment.isReliable ? L("Converged") : L("Not converged")),
            ]
        }
        figures.append(ComputeFigure(label: L("Solver"), value: model.cfdSettings.solver.rawValue))
        return figures
    }

    static func femFigures(_ assessment: FEMResultAssessment?) -> [ComputeFigure] {
        guard let assessment else { return [] }
        var figures: [ComputeFigure] = []
        if let peak = assessment.peakVonMisesPa { figures.append(ComputeFigure(label: L("Peak von Mises"), value: String(format: "%.1f MPa", peak / 1e6))) }
        if let sf = assessment.minimumSafetyFactor { figures.append(ComputeFigure(label: L("Min. safety factor"), value: String(format: "%.2f", sf))) }
        if let u = assessment.maxDisplacementMetres { figures.append(ComputeFigure(label: L("Max. displacement"), value: String(format: "%.3g mm", u * 1e3))) }
        return figures
    }

    static func rocketSizingFigures(_ performance: RocketPerformanceResult) -> [ComputeFigure] {
        [
            ComputeFigure(label: L("Thrust"), value: String(format: "%.0f N", performance.thrustNewtons)),
            ComputeFigure(label: "Isp (SL)", value: String(format: "%.0f s", performance.ispSeaLevelSeconds)),
            ComputeFigure(label: "Isp (vac)", value: String(format: "%.0f s", performance.ispVacuumSeconds)),
            ComputeFigure(label: L("Mass flow"), value: String(format: "%.3f kg/s", performance.massFlowKgS)),
            ComputeFigure(label: L("Expansion ratio"), value: String(format: "%.2f", performance.expansionRatio)),
        ]
    }

    static func rocketRunFigures(_ model: WorkbenchModel) -> [ComputeFigure] {
        var figures: [ComputeFigure] = []
        if let performance = model.rocketPerformance {
            figures.append(ComputeFigure(label: L("Thrust"), value: String(format: "%.0f N", performance.thrustNewtons)))
            figures.append(ComputeFigure(label: L("Exit Mach number"), value: String(format: "%.2f", performance.exitMach)))
        }
        if let result = model.rocketJetResult {
            figures.append(ComputeFigure(label: L("Frames"), value: "\(result.frames.count)"))
            figures.append(ComputeFigure(label: L("Simulated time"), value: String(format: "%.2f ms", result.timing.end * 1000)))
            if let report = result.convergence {
                figures.append(ComputeFigure(label: L("Stop reason"), value: report.stopReason.title))
            }
        }
        return figures
    }

    static func topoFigures(_ run: TopologyRunRecord) -> [ComputeFigure] {
        var figures = [ComputeFigure(label: L("Volume removed"), value: String(format: "%.0f %%", run.volumeRemovedFraction * 100))]
        if let mass = run.keptMassKilograms { figures.append(ComputeFigure(label: L("Mass"), value: String(format: "%.3g kg", mass))) }
        if let peak = run.verifiedPeakVonMisesPa { figures.append(ComputeFigure(label: L("Peak von Mises"), value: String(format: "%.1f MPa", peak / 1e6))) }
        if let sf = run.verifiedSafetyFactor { figures.append(ComputeFigure(label: L("Min. safety factor"), value: String(format: "%.2f", sf))) }
        return figures
    }

    // MARK: - Helpers

    /// Finish time of the newest mesh stage of a case; changes after each mesh.
    static func meshKey(casePath: String, stages: Set<String>) -> String? {
        guard !casePath.isEmpty else { return nil }
        guard let entry = ComputeTimingStore.load(casePath: casePath).filter({ stages.contains($0.stage) && $0.succeeded })
            .max(by: { $0.finishedAt < $1.finishedAt }) else { return nil }
        return "\(casePath)|\(entry.stage)|\(entry.finishedAt.timeIntervalSince1970)"
    }

    /// simpleFoam with residualControl ends with "SIMPLE solution converged in N iterations".
    static func cfdLogShowsConvergence(casePath: String, solver: String) -> Bool {
        guard !casePath.isEmpty,
              let handle = FileHandle(forReadingAtPath: URL(fileURLWithPath: casePath).appendingPathComponent("log.\(solver)").path) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        let tail = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        return logShowsConvergence(tail)
    }

    static func logShowsConvergence(_ logTail: String) -> Bool {
        logTail.range(of: "solution converged in", options: .caseInsensitive) != nil
    }
}
