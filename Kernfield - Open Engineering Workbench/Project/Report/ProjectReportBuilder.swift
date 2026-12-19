//
//  ProjectReportBuilder.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation

/// Collects everything the PDF report shows from the workbench (main actor).
@MainActor
enum ProjectReportBuilder {
    static func document(model: WorkbenchModel, options: ReportOptions, timeline: [TimelineEntry],
                         liveSnapshot: (label: String, png: Data)?) -> ReportDocument {
        var sections: [ReportSection] = []
        var modules: [String] = []

        if options.includes(.geometry), let section = geometrySection(model) {
            sections.append(section)
        }
        if options.includes(.cfd), let section = cfdSection(model, options: options, timeline: timeline, snapshot: liveSnapshot) {
            sections.append(section); modules.append("CFD")
        }
        if options.includes(.studies), let section = studiesSection(model) {
            sections.append(section)
            if !modules.contains("CFD") { modules.append("CFD") }
        }
        if options.includes(.optimization), let study = model.optimizationStudy, !study.designs.isEmpty {
            sections.append(optimizationSection(study)); modules.append(L("Design optimization"))
        }
        if options.includes(.fem), let section = femSection(model, options: options, timeline: timeline, snapshot: liveSnapshot) {
            sections.append(section); modules.append("FEM")
        }
        if options.includes(.thermal), let section = thermalSection(model) {
            sections.append(section); modules.append(L("Thermal"))
        }
        if options.includes(.topology), let section = topologySection(model) {
            sections.append(section); modules.append(L("Topology optimization"))
        }
        if options.includes(.rocket), let section = rocketSection(model) {
            sections.append(section); modules.append(L("Rocket"))
        }
        if options.includes(.validation) {
            sections.append(validationSection(model))
        }
        if options.includes(.timeline), !timeline.isEmpty {
            sections.append(timelineSection(timeline))
        }

        var appended: [(String, URL)] = []
        if options.includes(.formulaStudent), let pdf = latestFile(in: model.exportsDirectoryURLIfPresent(.formulaStudent), extensions: ["pdf"]) {
            appended.append((L("Appendix: Formula Student report"), pdf))
            modules.append("Formula Student")
        }

        let logo = options.logoPath.isEmpty ? nil : NSImage(contentsOfFile: options.logoPath).flatMap {
            CompanionPreviewRegistry.pngData($0, maxDimension: 600)
        }
        let title = ReportDocument.TitlePage(
            projectName: model.project.name,
            subtitle: L("Engineering report"),
            date: Date(),
            author: options.author,
            team: options.team,
            modules: modules,
            logoPNG: logo
        )
        return ReportDocument(title: title, sections: sections, appendedPDFs: appended)
    }

    // MARK: - Sections

    static func geometrySection(_ model: WorkbenchModel) -> ReportSection? {
        guard let reference = model.activeGeometryReference else { return nil }
        var blocks: [ReportBlock] = []
        var rows: [(String, String)] = [(L("Name"), reference.displayName), (L("File"), reference.relativePath)]
        if let master = reference.masterRelativePath { rows.append((L("STEP master"), master)) }
        if model.geometryTriangleCount > 0 { rows.append((L("Triangles"), model.geometryTriangleCount.formatted())) }
        if let box = model.geometryBoundingBox {
            rows.append((L("Dimensions"), box.sizeDescriptionMillimetres))
        }
        blocks.append(.keyValues(rows))
        if let mesh = model.cachedImportedSTLMesh,
           let png = ReportGeometryImage.png(vertices: mesh.vertices, indices: mesh.indices) {
            blocks.append(.image(png, caption: L("Isometric view of \(reference.displayName)"), maxHeight: 320))
        }
        if model.project.geometryReferences.count > 1 {
            blocks.append(.heading(L("All geometries in the project")))
            blocks.append(.table(ReportTable(header: [L("Name"), L("File")],
                                             rows: model.project.geometryReferences.map { [$0.displayName, $0.relativePath] },
                                             widths: [0.4, 0.6])))
        }
        return ReportSection(title: L("Geometry"), blocks: blocks)
    }

    static func cfdSection(_ model: WorkbenchModel, options: ReportOptions, timeline: [TimelineEntry],
                           snapshot: (label: String, png: Data)?) -> ReportSection? {
        let runs = options.runs == .all ? timeline.filter { $0.module == "cfd" && ($0.kind == .cfdRun || $0.kind == .queueJob) } : []
        guard !model.openFOAMCasePath.isEmpty || model.forceCoefficients != nil || !runs.isEmpty else { return nil }
        var blocks: [ReportBlock] = []
        if !model.openFOAMCasePath.isEmpty {
            blocks.append(.heading(L("Current case: \(model.openFOAMCaseName)")))
            var rows: [(String, String)] = [
                (L("Solver"), model.cfdSettings.solver.rawValue),
                (L("Inlet velocity"), String(format: "%.3g m/s", model.cfdSettings.inletVelocity)),
                (L("Cell size"), String(format: "%.3g mm", model.cfdSettings.cellSizeMillimetres)),
                (L("Status"), model.activeAnalysis(moduleID: "cfd.openfoam")?.status.rawValue ?? "—"),
            ]
            if let log = try? String(contentsOf: URL(fileURLWithPath: model.openFOAMCasePath).appendingPathComponent("log.checkMesh"), encoding: .utf8),
               let cells = ProjectTimelineBuilder.cellCount(checkMeshLog: log) {
                rows.append((L("Cells"), cells.formatted()))
            }
            blocks.append(.keyValues(rows))
        }
        if let forces = model.forceCoefficients {
            blocks.append(.heading(L("Force coefficients")))
            blocks.append(.keyValues([
                ("Cd", String(format: "%.4f", forces.cd)),
                ("Cl", String(format: "%.4f", forces.cl)),
                (L("Drag force"), String(format: "%.3f N", forces.dragForce)),
                (L("Lift force"), String(format: "%.3f N", forces.liftForce)),
                (L("Reference area"), String(format: "%.5g m²", forces.referenceArea)),
                (L("Value"), forces.isTimeAveraged ? L("Time average over the settled window") : L("Last iteration")),
            ]))
            blocks.append(.verdict(forces.assessment.message, passed: forces.assessment.isReliable))
            if forces.history.count > 1 {
                blocks.append(.chart(ReportChart(
                    title: L("Cd and Cl history"), xLabel: L("Time / iteration"), yLabel: L("Coefficient"),
                    series: [
                        .init(name: "Cd", points: forces.history.map { ($0.time, $0.cd) }, colorIndex: 0),
                        .init(name: "Cl", points: forces.history.map { ($0.time, $0.cl) }, colorIndex: 1),
                    ],
                    clipsTransient: true
                )))
            }
        }
        if let mesh = model.cfdPressureSectionMesh,
           let section = CFDPressureSection.compute(mesh: mesh, flowDirection: model.cfdSettings.flowDirection, upDirection: model.cfdSettings.effectiveUpDirection, spanFraction: 0.5),
           !section.points.isEmpty {
            let upper = section.points.filter(\.isUpper).sorted { $0.chordFraction < $1.chordFraction }
            let lower = section.points.filter { !$0.isUpper }.sorted { $0.chordFraction < $1.chordFraction }
            blocks.append(.chart(ReportChart(
                title: L("Pressure coefficient at mid-span"), xLabel: L("Chord position x/c"), yLabel: "Cp",
                series: [
                    .init(name: L("Upper side"), points: upper.map { ($0.chordFraction, $0.cp) }, colorIndex: 0, showsMarkers: true),
                    .init(name: L("Lower side"), points: lower.map { ($0.chordFraction, $0.cp) }, colorIndex: 1, showsMarkers: true),
                ],
                invertsY: true
            )))
        }
        if let plan = model.cfdRefinementPlan {
            blocks.append(.heading(L("Mesh refinement")))
            blocks.append(.keyValues([
                (L("Time directory"), plan.timeDirectory),
                (L("Cells"), plan.totalCells.formatted()),
                (L("Cells marked for refinement"), plan.markedCells.formatted()),
                (L("Cells after refinement (estimate)"), plan.estimatedCells.formatted()),
                (L("Threshold"), String(format: "%.0f %% U∞", plan.threshold * 100)),
            ]))
            blocks.append(.paragraph(plan.summary, muted: true))
        }
        let folder = model.openFOAMCasePath.isEmpty ? nil
            : model.exportsDirectoryURLIfPresent(.cfd, run: URL(fileURLWithPath: model.openFOAMCasePath).lastPathComponent)
        blocks += viewImages(folder: folder, snapshot: snapshot, snapshotPrefix: "cfd")
        if let table = settingsTable(model.cfdSettings, limit: 60) {
            blocks.append(.heading(L("Settings")))
            blocks.append(.table(table))
        }
        if !runs.isEmpty {
            blocks.append(.heading(L("All recorded CFD runs")))
            blocks.append(.table(runTable(runs)))
        }
        return ReportSection(title: "CFD", blocks: blocks)
    }

    static func studiesSection(_ model: WorkbenchModel) -> ReportSection? {
        var studies: [CFDStudy] = model.cfdStudy.map { [$0] } ?? []
        if let exports = model.exportsDirectoryURLIfPresent(.cfd),
           let folders = try? FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where folder.lastPathComponent.hasPrefix("study-") {
                if let data = try? Data(contentsOf: folder.appendingPathComponent("study.json")),
                   let study = try? decoder.decode(CFDStudy.self, from: data),
                   !studies.contains(where: { $0.name == study.name && $0.createdAt == study.createdAt }) {
                    studies.append(study)
                }
            }
        }
        studies = studies.filter { !$0.jobs.isEmpty }
        guard !studies.isEmpty else { return nil }
        var blocks: [ReportBlock] = []
        for study in studies {
            blocks += studyBlocks(study)
        }
        return ReportSection(title: L("CFD studies"), blocks: blocks)
    }

    static func studyBlocks(_ study: CFDStudy) -> [ReportBlock] {
        var blocks: [ReportBlock] = [.heading("\(study.name) · \(study.kind.title)")]
        func number(_ value: Double?, _ format: String = "%.4f") -> String { value.map { String(format: format, $0) } ?? "—" }
        blocks.append(.table(ReportTable(
            header: [L("Job"), L("Value"), L("Status"), "Cd", "Cl", L("Cells")],
            rows: study.jobs.map { [$0.label, CFDStudy.format($0.value), $0.status.title, number($0.cd), number($0.cl), $0.cells.map { $0.formatted() } ?? "—"] },
            widths: [0.28, 0.14, 0.14, 0.14, 0.14, 0.16],
            rowStates: study.jobs.map { $0.status == .done ? nil : ($0.status == .failed ? false : nil) }
        )))
        let done = study.finishedJobs
        if study.kind == .meshIndependence {
            if let gci = CFDMeshIndependence(study: study) {
                blocks.append(.verdict(gci.verdict, passed: gci.isIndependent))
                if let evaluation = CFDMeshStudyEvaluation(study: study, ratioSource: .cellSize) {
                    let rows = [("Cd", evaluation.cd)] + (evaluation.cl.map { [("Cl", $0)] } ?? [])
                    blocks.append(.table(ReportTable(
                        header: [L("Quantity"), L("Fine"), L("Convergence"), L("Observed order"), "h → 0", "GCI"],
                        rows: rows.map { name, estimate in
                            [name, number(estimate.fine), estimate.convergence.title, number(estimate.observedOrder, "%.2f"),
                             number(estimate.extrapolated), estimate.gciFine.map { String(format: "%.2f %%", $0 * 100) } ?? "—"]
                        },
                        widths: [0.14, 0.16, 0.2, 0.18, 0.16, 0.16],
                        rowStates: []
                    )))
                }
            } else {
                blocks.append(.verdict(L("The mesh study needs three finished meshes (coarse, medium, fine) for a GCI verdict."), passed: nil))
            }
            let withCells = done.filter { $0.cells != nil }
            if withCells.count > 1 {
                blocks.append(.chart(ReportChart(title: L("Cd over cell count"), xLabel: L("Cells"), yLabel: "Cd",
                                                 series: [.init(name: "Cd", points: withCells.map { (Double($0.cells!), $0.cd!) }, colorIndex: 0, showsMarkers: true)])))
            }
        } else if done.count > 1 {
            let xLabel: String
            if case .parameter(let parameter) = study.kind { xLabel = "\(parameter.title) [\(parameter.unit)]" } else { xLabel = L("Value") }
            blocks.append(.chart(ReportChart(title: L("Coefficients over the study parameter"), xLabel: xLabel, yLabel: L("Coefficient"),
                                             series: [
                                                .init(name: "Cd", points: done.map { ($0.value, $0.cd ?? .nan) }, colorIndex: 0, showsMarkers: true),
                                                .init(name: "Cl", points: done.compactMap { job in job.cl.map { (job.value, $0) } }, colorIndex: 1, showsMarkers: true),
                                             ])))
        }
        return blocks
    }

    static func optimizationSection(_ study: OptimizationStudy) -> ReportSection {
        func metric(_ value: Double?, _ metric: OptimizationMetric) -> String {
            guard let value, value.isFinite else { return "—" }
            return String(format: "%.4g", value) + (metric.unit.isEmpty ? "" : " " + metric.unit)
        }
        let pareto = Set(study.paretoFront().map(\.id))
        var overview: [(String, String)] = [(L("Study"), study.name)]
        switch study.sampling {
        case .grid: overview.append((L("Sampling"), L("Full grid")))
        case .latinHypercube(let count, let seed): overview.append((L("Sampling"), L("Latin hypercube, \(count) designs, seed \(seed)")))
        }
        overview += study.variables.map { ($0.parameterName, String(format: "%.4g … %.4g", $0.lower, $0.upper)) }
        overview += study.objectives.map { (L("Objective"), "\($0.maximize ? L("maximize") : L("minimize")) \($0.metric.title)") }
        overview += study.constraints.map { (L("Constraint"), "\($0.metric.title) \($0.isUpperBound ? "≤" : "≥") \(metric($0.limit, $0.metric))") }
        var blocks: [ReportBlock] = [.keyValues(overview)]

        let variableNames = study.variables.map(\.parameterName)
        let metrics = Array(Set(study.objectives.map(\.metric) + study.constraints.map(\.metric))).sorted { $0.rawValue < $1.rawValue }
        let header = ["#"] + variableNames + metrics.map(\.title) + [L("Result")]
        let rows = study.designs.map { design -> [String] in
            let state: String
            if pareto.contains(design.id) { state = L("Pareto") }
            else if design.status != .done {
                switch design.status {
                case .queued: state = L("Queued")
                case .running: state = L("Running")
                case .failed: state = L("Failed")
                case .cancelled: state = L("Cancelled")
                case .done: state = ""
                }
            }
            else { state = study.isFeasible(design) ? L("Feasible") : L("Violates a constraint") }
            return ["\(design.index)"] + variableNames.map { name in design.values[name].map { String(format: "%.4g", $0) } ?? "—" }
                + metrics.map { metric(design.metrics[$0], $0) } + [state]
        }
        blocks.append(.table(ReportTable(
            header: header, rows: rows,
            rowStates: study.designs.map { pareto.contains($0.id) ? true : ($0.status == .failed || ($0.status == .done && !study.isFeasible($0)) ? false : nil) }
        )))

        let done = study.designs.filter { $0.status == .done }
        if study.objectives.count >= 2 {
            let x = study.objectives[0].metric, y = study.objectives[1].metric
            let point: (OptimizationDesign) -> (x: Double, y: Double)? = { design in
                guard let a = design.metrics[x], let b = design.metrics[y], a.isFinite, b.isFinite else { return nil }
                return (a, b)
            }
            let front = study.paretoFront().compactMap(point).sorted { $0.x < $1.x }
            blocks.append(.chart(ReportChart(
                title: L("Designs and Pareto front"), xLabel: "\(x.title) \(x.unit)", yLabel: "\(y.title) \(y.unit)",
                series: [
                    .init(name: L("Designs"), points: done.compactMap(point), colorIndex: 5, showsMarkers: true, drawsLine: false),
                    .init(name: L("Pareto front"), points: front, colorIndex: 1, showsMarkers: true),
                ]
            )))
        } else if let objective = study.objectives.first {
            blocks.append(.chart(ReportChart(
                title: L("Objective per design"), xLabel: L("Design"), yLabel: "\(objective.metric.title) \(objective.metric.unit)",
                series: [.init(name: objective.metric.title,
                               points: done.compactMap { d in d.metrics[objective.metric].map { (Double(d.index), $0) } },
                               colorIndex: 0, showsMarkers: true, drawsLine: false)]
            )))
        }
        let front = study.paretoFront()
        if front.isEmpty {
            blocks.append(.verdict(L("No finished design satisfies all constraints yet."), passed: false))
        } else {
            let names = front.prefix(5).map { "#\($0.index)" }.joined(separator: ", ")
            blocks.append(.verdict(L("\(front.count) Pareto-optimal design(s): \(names). They are not beaten in every objective by any other feasible design."), passed: true))
        }
        return ReportSection(title: L("Design optimization"), blocks: blocks)
    }

    static func femSection(_ model: WorkbenchModel, options: ReportOptions, timeline: [TimelineEntry],
                           snapshot: (label: String, png: Data)?) -> ReportSection? {
        let runs = options.runs == .all ? timeline.filter { $0.module == "fem" && ($0.kind == .femRun || $0.kind == .queueJob) } : []
        let assessment = model.femResultAssessment
        guard !model.calculiXCasePath.isEmpty || assessment != nil || !runs.isEmpty else { return nil }
        var blocks: [ReportBlock] = []
        if !model.calculiXCasePath.isEmpty {
            blocks.append(.heading(L("Current case: \(model.calculiXCaseName)")))
            blocks.append(.keyValues([
                (L("Material"), model.selectedFEMMaterial?.name ?? "—"),
                (L("Element size"), String(format: "%.3g mm", model.femSettings.elementSizeMillimetres)),
                (L("Mesh"), model.femMeshStatusText),
                (L("Solve"), model.femSolveStatusText),
            ]))
        }
        if let assessment {
            blocks.append(.heading(L("Strength")))
            func mpa(_ value: Double?) -> String { value.map { String(format: "%.1f MPa", $0 / 1e6) } ?? "—" }
            func factor(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "—" }
            blocks.append(.table(ReportTable(
                header: [L("Quantity"), L("Value"), L("Note")],
                rows: [
                    [L("Min. safety factor"), factor(assessment.minimumSafetyFactor), String(format: L("target %.2f"), assessment.designSafetyFactor)],
                    [L("SF away from peaks"), factor(assessment.typicalSafetyFactor), L("yield ÷ p95 stress")],
                    [L("Peak von Mises"), mpa(assessment.peakVonMisesPa), ""],
                    [L("von Mises p95"), mpa(assessment.typicalVonMisesPa), ""],
                    [L("Max. displacement"), assessment.maxDisplacementMetres.map { String(format: "%.3g mm", $0 * 1e3) } ?? "—", ""],
                ],
                widths: [0.4, 0.25, 0.35],
                rowStates: [assessment.minimumSafetyFactor.map { $0 >= assessment.designSafetyFactor }, nil, nil, nil, nil]
            )))
            blocks.append(.verdict(assessment.headline, passed: assessment.verdict == .pass ? true : (assessment.verdict == .fail ? false : nil)))
            if !assessment.checks.isEmpty {
                blocks.append(.table(ReportTable(
                    header: [L("Check"), L("Detail"), L("Result")],
                    rows: assessment.checks.map { [$0.title, $0.detail, $0.state == .pass ? L("Passed") : ($0.state == .fail ? L("Failed") : L("Review"))] },
                    widths: [0.3, 0.52, 0.18],
                    rowStates: assessment.checks.map { $0.state == .pass ? true : ($0.state == .fail ? false : nil) }
                )))
            }
        }
        let folder = model.calculiXCasePath.isEmpty ? nil
            : model.exportsDirectoryURLIfPresent(.fem, run: URL(fileURLWithPath: model.calculiXCasePath).lastPathComponent)
        blocks += viewImages(folder: folder, snapshot: snapshot, snapshotPrefix: "fem")
        if !model.calculiXCasePath.isEmpty, let table = settingsTable(model.femSettings, limit: 50) {
            blocks.append(.heading(L("Settings")))
            blocks.append(.table(table))
        }
        if !runs.isEmpty {
            blocks.append(.heading(L("All recorded FEM runs")))
            blocks.append(.table(runTable(runs)))
        }
        return ReportSection(title: "FEM", blocks: blocks)
    }

    static func thermalSection(_ model: WorkbenchModel) -> ReportSection? {
        guard let result = model.thermalResult else { return nil }
        let bodies = model.thermalSettings.bodies
        var blocks: [ReportBlock] = [.table(ReportTable(
            header: [L("Body"), L("Temperature")],
            rows: bodies.map { body in [body.name, result.temperaturesCelsius[body.id].map { String(format: "%.1f °C", $0) } ?? "—"] },
            widths: [0.6, 0.4]
        ))]
        if result.history.count > 1 {
            blocks.append(.chart(ReportChart(
                title: L("Temperatures over time"), xLabel: L("Time [s]"), yLabel: "°C",
                series: bodies.prefix(6).enumerated().map { index, body in
                    .init(name: body.name, points: result.history.compactMap { sample in sample.temperaturesCelsius[body.id].map { (sample.timeSeconds, $0) } }, colorIndex: index)
                }
            )))
        }
        if !result.notes.isEmpty { blocks.append(.paragraph(result.notes, muted: true)) }
        return ReportSection(title: L("Thermal"), blocks: blocks)
    }

    static func topologySection(_ model: WorkbenchModel) -> ReportSection? {
        guard !model.topoRunHistory.isEmpty else { return nil }
        var blocks: [ReportBlock] = [.table(ReportTable(
            header: [L("Run"), L("Date"), L("Volume removed"), L("Mass"), L("Peak von Mises"), L("Min. safety factor")],
            rows: model.topoRunHistory.map { run in [
                run.title, run.date.formatted(date: .abbreviated, time: .shortened),
                String(format: "%.0f %%", run.volumeRemovedFraction * 100),
                run.keptMassKilograms.map { String(format: "%.3g kg", $0) } ?? "—",
                run.verifiedPeakVonMisesPa.map { String(format: "%.1f MPa", $0 / 1e6) } ?? "—",
                run.verifiedSafetyFactor.map { String(format: "%.2f", $0) } ?? "—",
            ] },
            widths: [0.12, 0.22, 0.16, 0.14, 0.18, 0.18]
        ))]
        blocks += viewImages(folder: model.exportsDirectoryURLIfPresent(.topologyOptimization), snapshot: nil, snapshotPrefix: "")
        return ReportSection(title: L("Topology optimization"), blocks: blocks)
    }

    static func rocketSection(_ model: WorkbenchModel) -> ReportSection? {
        guard let performance = model.rocketPerformance else { return nil }
        var blocks: [ReportBlock] = [
            .heading(L("Ideal performance")),
            .keyValues(CompanionController.rocketSizingFigures(performance).map { ($0.label, $0.value) }
                + [(L("Exit Mach number"), String(format: "%.2f", performance.exitMach))]),
        ]
        if !performance.notes.isEmpty { blocks.append(.paragraph(performance.notes, muted: true)) }
        if model.rocketJetResult != nil {
            blocks.append(.heading(L("Jet simulation")))
            blocks.append(.keyValues(CompanionController.rocketRunFigures(model).map { ($0.label, $0.value) }))
            for mode in [RocketJetDisplayMode.visual, .schlieren, .temperature] {
                if let result = model.rocketJetResult, let frame = result.frames.last,
                   let image = RocketJetVideo.image(frame: frame, result: result, mode: mode),
                   let png = CompanionPreviewRegistry.pngData(image, maxDimension: 1400) {
                    blocks.append(.image(png, caption: L("Jet, last frame · \(mode.title)"), maxHeight: 200))
                }
            }
        }
        if let table = settingsTable(model.rocketSettings, limit: 50) {
            blocks.append(.heading(L("Settings")))
            blocks.append(.table(table))
        }
        return ReportSection(title: L("Rocket"), blocks: blocks)
    }

    static func validationRows(cases: [(id: String, moduleID: String, title: String, reference: String, expected: Double, tolerance: Double, unit: String)],
                               outcomes: [String: ValidationOutcome]) -> ReportTable {
        var rows: [[String]] = []
        var states: [Bool?] = []
        for item in cases {
            let outcome = outcomes[item.id]
            let result: String
            let state: Bool?
            switch outcome?.state ?? .notRun {
            case .passed: result = L("Passed"); state = true
            case .failed: result = L("Failed"); state = false
            case .error(let message): result = L("Error: \(message)"); state = false
            case .running: result = L("Running"); state = nil
            case .notRun: result = L("Not run"); state = nil
            }
            rows.append([
                item.title, item.reference,
                String(format: "%.4g %@ ± %@ %%", item.expected, item.unit, String(format: "%.3g", item.tolerance * 100)),
                outcome?.value.map { String(format: "%.4g %@", $0, item.unit) } ?? "—",
                outcome?.deviation.map { String(format: "%+.1f %%", $0 * 100) } ?? "—",
                result,
            ])
            states.append(state)
        }
        return ReportTable(header: [L("Case"), L("Reference"), L("Expected"), L("Result"), L("Deviation"), L("Verdict")],
                           rows: rows, widths: [0.22, 0.24, 0.16, 0.13, 0.11, 0.14], rowStates: states)
    }

    static func validationSection(_ model: WorkbenchModel) -> ReportSection {
        let cases = ValidationCatalog.all.map { ($0.id, $0.moduleID, $0.title, $0.reference, $0.expected, $0.tolerance, $0.unit) }
        var blocks: [ReportBlock] = [
            .paragraph(L("Reference cases with a known answer. Results come from the last run in Settings → Validation on this Mac.")),
            .table(validationRows(cases: cases.map { (id: $0.0, moduleID: $0.1, title: $0.2, reference: $0.3, expected: $0.4, tolerance: $0.5, unit: $0.6) },
                                  outcomes: model.validationOutcomes)),
        ]
        if let url = ValidationMarkdown.defaultURL(), let text = try? String(contentsOf: url, encoding: .utf8) {
            blocks.append(.heading(L("Reference cases and unit tests (docs/VALIDATION.md)")))
            for table in ValidationMarkdown.tables(in: text) {
                blocks.append(.paragraph(table.section, muted: false))
                blocks.append(.table(ReportTable(header: table.header, rows: table.rows)))
            }
        }
        return ReportSection(title: L("Validation"), blocks: blocks)
    }

    static func timelineSection(_ timeline: [TimelineEntry]) -> ReportSection {
        ReportSection(title: L("Appendix: project timeline"), blocks: [.table(ReportTable(
            header: [L("Date"), L("Step"), L("Name"), L("Key figures")],
            rows: timeline.prefix(400).map { entry in [
                entry.date.formatted(date: .abbreviated, time: .shortened),
                entry.kindTitle,
                entry.title,
                entry.figures.map { "\($0.label) \($0.value)" }.joined(separator: " · "),
            ] },
            widths: [0.18, 0.15, 0.27, 0.4],
            rowStates: timeline.prefix(400).map { $0.outcome == .failed || $0.outcome == .diverged ? false : nil }
        ))])
    }

    // MARK: - Helpers

    /// "domainSizing.downstreamFactor" → "Domain sizing › downstream factor".
    static func readableKey(_ key: String) -> String {
        key.split(separator: ".").map { part -> String in
            var words: [String] = []
            var current = ""
            for character in part {
                if character.isUppercase, !current.isEmpty, !(current.last?.isUppercase ?? false) {
                    words.append(current); current = ""
                }
                current.append(character)
            }
            if !current.isEmpty { words.append(current) }
            let sentence = words.map { $0.count > 1 && $0.allSatisfy(\.isUppercase) ? $0 : $0.lowercased() }.joined(separator: " ")
            return sentence.prefix(1).uppercased() + sentence.dropFirst()
        }.joined(separator: " › ")
    }

    static func settingsTable<T: Encodable>(_ settings: T, limit: Int) -> ReportTable? {
        guard let data = try? JSONEncoder().encode(settings), let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return ReportTable(header: [L("Parameter"), L("Value")],
                           rows: CompanionReportBuilder.flatten(json: json).prefix(limit).map { [readableKey($0.0), $0.1] },
                           widths: [0.5, 0.5])
    }

    static func runTable(_ runs: [TimelineEntry]) -> ReportTable {
        ReportTable(
            header: [L("Date"), L("Run"), L("Result"), L("Key figures")],
            rows: runs.map { [
                $0.date.formatted(date: .abbreviated, time: .shortened), $0.title, outcomeTitle($0.outcome),
                $0.figures.map { "\($0.label) \($0.value)" }.joined(separator: " · "),
            ] },
            widths: [0.18, 0.24, 0.13, 0.45],
            rowStates: runs.map { $0.outcome == .success ? true : ($0.outcome == .failed || $0.outcome == .diverged ? false : nil) }
        )
    }

    static func outcomeTitle(_ outcome: TimelineEntry.Outcome) -> String {
        switch outcome {
        case .success: return L("Done")
        case .failed: return L("Failed")
        case .diverged: return L("Diverged")
        case .cancelled: return L("Cancelled")
        case .info: return "—"
        }
    }

    /// Saved PNG views of a run (newest first, at most four) plus the live viewer.
    static func viewImages(folder: URL?, snapshot: (label: String, png: Data)?, snapshotPrefix: String) -> [ReportBlock] {
        var blocks: [ReportBlock] = []
        if let snapshot, !snapshotPrefix.isEmpty, snapshot.label.lowercased().hasPrefix(snapshotPrefix) {
            blocks.append(.image(snapshot.png, caption: L("Current view on the Mac") + " · " + snapshot.label, maxHeight: 280))
        }
        for url in CompanionFiles.images(in: folder, limit: 4) {
            guard let data = try? Data(contentsOf: url), data.count < 20_000_000 else { continue }
            blocks.append(.image(data, caption: url.lastPathComponent, maxHeight: 280))
        }
        if !blocks.isEmpty { blocks.insert(.heading(L("Views")), at: 0) }
        return blocks
    }

    static func latestFile(in folder: URL?, extensions: Set<String>) -> URL? {
        guard let folder, let items = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return nil }
        return items.filter { extensions.contains($0.pathExtension.lowercased()) }
            .max { (ProjectTimelineBuilder.modificationDate($0) ?? .distantPast) < (ProjectTimelineBuilder.modificationDate($1) ?? .distantPast) }
    }
}

extension WorkbenchModel {
    /// `exports/<Module>/<run>/` without creating it (nil when missing).
    func exportsDirectoryURLIfPresent(_ category: ExportCategory, run: String? = nil) -> URL? {
        guard let bundle = projectBundleURL else { return nil }
        var url = bundle.appendingPathComponent(ProjectExportNaming.exportsFolderName, isDirectory: true)
            .appendingPathComponent(category.rawValue, isDirectory: true)
        if let run { url.appendPathComponent(ProjectExportNaming.sanitizeStem(run), isDirectory: true) }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// Builds and writes the PDF; used by the Mac app and the companion.
@MainActor
enum ProjectReportExporter {
    static func export(model: WorkbenchModel, options: ReportOptions) async throws -> URL {
        guard let bundle = model.projectBundleURL else { throw ExportError.unsavedProject }
        let folder = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle).appendingPathComponent("Report", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = ProjectExportNaming.nextVersionedURL(
            directory: folder, stem: ProjectExportNaming.sanitizeStem("\(model.project.name)-report"), ext: "pdf"
        )
        let registry = CompanionPreviewRegistry.shared
        let snapshot = registry.active.flatMap { entry in registry.snapshotPNG(maxDimension: 1600).map { (entry.label, $0) } }
        let document = ProjectReportBuilder.document(
            model: model, options: options,
            timeline: ProjectTimelineBuilder.full(project: model.project, bundle: model.projectBundleURL), liveSnapshot: snapshot
        )
        // Layout and drawing run off the main actor; the document holds plain data.
        // Written aside and moved in whole, so the phone never lists a half-written PDF.
        let partial = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-report-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: partial) }
        try await Task.detached(priority: .userInitiated) {
            try ReportPDFRenderer.write(document, to: partial)
        }.value
        try FileManager.default.moveItem(at: partial, to: url)
        return url
    }

    enum ExportError: LocalizedError {
        case unsavedProject
        var errorDescription: String? { L("Save the project first.") }
    }
}
