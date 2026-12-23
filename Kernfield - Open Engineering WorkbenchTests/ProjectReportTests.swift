import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// PDF project report: layout engine, contents, validation, studies, export.
@MainActor
final class ProjectReportTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func text(of pdf: PDFDocument, page: Int) -> String {
        pdf.page(at: page)?.string ?? ""
    }

    // MARK: - Layout engine

    func testContentsPointToTheRightPagesAndTablesRepeatTheirHeader() throws {
        let longTable = ReportTable(header: ["Spalte A", "Kopfzeile B"], rows: (1...160).map { ["Zeile \($0)", "Wert \($0)"] })
        let document = ReportDocument(
            title: .init(projectName: "Wing-Test", subtitle: "Report", date: Date(), author: "A. Author", team: "FS Team", modules: ["CFD"], logoPNG: nil),
            sections: [
                ReportSection(title: "Alpha section", blocks: [.paragraph("Intro"), .table(longTable)]),
                ReportSection(title: "Beta section", blocks: [
                    .chart(ReportChart(title: "Chart", xLabel: "x", yLabel: "y",
                                       series: [.init(name: "s", points: (0..<50).map { (Double($0), sin(Double($0) / 5)) }, colorIndex: 0)])),
                    .verdict("Mesh-independent", passed: true),
                ]),
            ]
        )
        let url = root.appendingPathComponent("layout.pdf")
        let pages = try ReportPDFRenderer.write(document, to: url)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(pdf.pageCount, pages)
        XCTAssertGreaterThanOrEqual(pages, 6, "Title, contents and a table over several pages")
        XCTAssertTrue(text(of: pdf, page: 0).contains("Wing-Test"))
        XCTAssertTrue(text(of: pdf, page: 0).contains("FS Team"))

        let contents = text(of: pdf, page: 1)
        XCTAssertTrue(contents.contains(L("Contents")))
        // The contents give each section's page; that page starts with the section.
        for title in ["Alpha section", "Beta section"] {
            let line = try XCTUnwrap(contents.components(separatedBy: .newlines).first { $0.contains(title) })
            let number = try XCTUnwrap(Int(line.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }.last ?? ""))
            XCTAssertTrue(text(of: pdf, page: number - 1).contains(title), "\(title) on page \(number)")
        }
        let tablePages = (0..<pdf.pageCount).filter { text(of: pdf, page: $0).contains("Kopfzeile B") }
        XCTAssertGreaterThan(tablePages.count, 1, "The header repeats on every page of the table")
        XCTAssertTrue(text(of: pdf, page: 2).contains(String(format: L("Page %d of %d"), 3, pages)))
        XCTAssertEqual(pdf.outlineRoot?.numberOfChildren, 3, "Contents + two sections as bookmarks")
    }

    func testAppendedPDFPagesAreCountedAndListed() throws {
        let appendix = root.appendingPathComponent("fs.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try XCTUnwrap(CGContext(appendix as CFURL, mediaBox: &box, nil))
        for _ in 0..<2 { context.beginPDFPage(nil); context.endPDFPage() }
        context.closePDF()
        let document = ReportDocument(
            title: .init(projectName: "P", subtitle: "R", date: Date(), author: "", team: "", modules: [], logoPNG: nil),
            sections: [ReportSection(title: "Only", blocks: [.paragraph("x")])],
            appendedPDFs: [(title: "FS appendix", url: appendix)]
        )
        let url = root.appendingPathComponent("appended.pdf")
        let pages = try ReportPDFRenderer.write(document, to: url)
        XCTAssertEqual(pages, 1 + 1 + 1 + 2)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertTrue(text(of: pdf, page: 1).contains("FS appendix"))
        XCTAssertTrue(text(of: pdf, page: 2).contains(String(format: L("Page %d of %d"), 3, 5)))
    }

    func testReadableLabels() {
        XCTAssertEqual(ProjectReportBuilder.readableKey("domainSizing.downstreamFactor"), "Domain sizing › Downstream factor")
        XCTAssertEqual(ProjectReportBuilder.readableKey("cellSizeMillimetres"), "Cell size millimetres")
        XCTAssertEqual(ProjectReportBuilder.readableKey("throatDiameterMM"), "Throat diameter MM")
        XCTAssertEqual(ReportPDFRenderer.tickLabel(1000), 1000.formatted())
        XCTAssertEqual(ReportPDFRenderer.tickLabel(500_000), 500_000.formatted())
        XCTAssertEqual(ReportPDFRenderer.tickLabel(0.31), "0.31")
        XCTAssertEqual(ReportPDFRenderer.tickLabel(0), "0")
    }

    func testNiceTicks() {
        XCTAssertEqual(ReportPDFRenderer.niceTicks(min: 0, max: 1), [0, 0.2, 0.4, 0.6, 0.8, 1.0])
        XCTAssertEqual(ReportPDFRenderer.niceTicks(min: -0.03, max: 0.31).first, 0)
        XCTAssertEqual(ReportPDFRenderer.niceTicks(min: 5, max: 5), [5])
    }

    // MARK: - Content pieces

    func testValidationMarkdownTables() throws {
        let markdown = """
        # Title
        ## CFD
        | Case | Reference | Tolerance | Test |
        |---|---|---|---|
        | Cube | Hoerner: Cd ≈ 1.05 | ±15 % | `cfd.cube` |
        Text between.
        ## FEM
        | A | B |
        |:-:|---|
        | **x**<br>y | z |
        """
        let tables = ValidationMarkdown.tables(in: markdown)
        XCTAssertEqual(tables.map(\.section), ["CFD", "FEM"])
        XCTAssertEqual(tables[0].rows, [["Cube", "Hoerner: Cd ≈ 1.05", "±15 %", "cfd.cube"]])
        XCTAssertEqual(tables[1].rows, [["x\ny", "z"]])

        let url = try XCTUnwrap(ValidationMarkdown.defaultURL(), "docs/VALIDATION.md next to the sources")
        let real = ValidationMarkdown.tables(in: try String(contentsOf: url, encoding: .utf8))
        XCTAssertTrue(real.contains { $0.section == "CFD" } && real.contains { $0.section == "FEM" })
    }

    func testValidationTableMarksPassAndFail() {
        let cases = [
            (id: "a", moduleID: "fem.calculix", title: "Cantilever", reference: "Timoshenko", expected: 0.96, tolerance: 0.05, unit: "mm"),
            (id: "b", moduleID: "cfd.openfoam", title: "Cube", reference: "Hoerner", expected: 1.05, tolerance: 0.15, unit: ""),
            (id: "c", moduleID: "cfd.openfoam", title: "Sphere", reference: "Achenbach", expected: 0.47, tolerance: 0.2, unit: ""),
        ]
        let outcomes: [String: ValidationOutcome] = [
            "a": ValidationOutcome(id: "a", state: .passed, value: 0.95, deviation: -0.0104, finishedAt: Date()),
            "b": ValidationOutcome(id: "b", state: .failed, value: 1.5, deviation: 0.43, finishedAt: Date()),
        ]
        let table = ProjectReportBuilder.validationRows(cases: cases, outcomes: outcomes)
        XCTAssertEqual(table.rowStates, [true, false, nil])
        XCTAssertEqual(table.rows[0][5], L("Passed"))
        XCTAssertEqual(table.rows[1][4], "+43.0 %")
        XCTAssertEqual(table.rows[2][5], L("Not run"))
    }

    func testGeometryImageOfACube() throws {
        let v: [Float] = [0,0,0, 1,0,0, 1,1,0, 0,1,0, 0,0,1, 1,0,1, 1,1,1, 0,1,1]
        let i: [UInt32] = [0,1,2, 0,2,3, 4,5,6, 4,6,7, 0,1,5, 0,5,4, 1,2,6, 1,6,5, 2,3,7, 2,7,6, 3,0,4, 3,4,7]
        let png = try XCTUnwrap(ReportGeometryImage.png(vertices: v, indices: i, size: CGSize(width: 300, height: 200)))
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(image.pixelsWide, 300)
        // Not a blank image: the centre pixel is part of the shaded cube.
        let centre = try XCTUnwrap(image.colorAt(x: 150, y: 100))
        XCTAssertLessThan(centre.brightnessComponent, 0.95)
        XCTAssertNil(ReportGeometryImage.png(vertices: [], indices: []))
    }

    func testMeshStudyGetsAGCIVerdictAndParameterStudyAChart() {
        var mesh = CFDStudy.meshIndependence(baseCellSizeMillimetres: 20, name: "Mesh")
        for (index, cd) in [0.340, 0.318, 0.312].enumerated() {
            mesh.jobs[index].status = .done
            mesh.jobs[index].cd = cd
            mesh.jobs[index].cells = [100_000, 300_000, 900_000][index]
        }
        let meshBlocks = ProjectReportBuilder.studyBlocks(mesh)
        let verdict = meshBlocks.compactMap { block -> String? in if case .verdict(let text, _) = block { return text } else { return nil } }.first
        XCTAssertEqual(verdict, CFDMeshIndependence(study: mesh)?.verdict)
        XCTAssertTrue(meshBlocks.contains { if case .chart = $0 { return true } else { return false } })

        var sweep = CFDStudy.parameter(.angleOfAttack, values: [0, 4, 8], name: "AoA")
        for index in sweep.jobs.indices { sweep.jobs[index].status = .done; sweep.jobs[index].cd = 0.3 + Double(index) * 0.02; sweep.jobs[index].cl = Double(index) * 0.3 }
        let sweepBlocks = ProjectReportBuilder.studyBlocks(sweep)
        XCTAssertTrue(sweepBlocks.contains { if case .chart(let chart) = $0 { return chart.series.count == 2 } else { return false } })
    }

    func testOptimizationSectionMarksTheParetoFront() {
        var study = OptimizationStudy(
            name: "Wing sweep",
            variables: [OptimizationVariable(parameterName: "span", lower: 800, upper: 1200)],
            objectives: [OptimizationObjective(metric: .cd, maximize: false), OptimizationObjective(metric: .mass, maximize: false)],
            constraints: [OptimizationConstraint(metric: .maxStress, isUpperBound: true, limit: 200)]
        )
        func design(_ index: Int, cd: Double, mass: Double, stress: Double, status: OptimizationDesign.Status = .done) -> OptimizationDesign {
            OptimizationDesign(index: index, values: ["span": 800 + Double(index) * 100], status: status,
                               metrics: [.cd: cd, .mass: mass, .maxStress: stress])
        }
        study.designs = [
            design(1, cd: 0.30, mass: 2.0, stress: 150),   // Pareto
            design(2, cd: 0.25, mass: 2.5, stress: 150),   // Pareto
            design(3, cd: 0.31, mass: 2.6, stress: 150),   // dominated
            design(4, cd: 0.20, mass: 1.0, stress: 250),   // violates the stress limit
            design(5, cd: 0, mass: 0, stress: 0, status: .failed),
        ]
        let section = ProjectReportBuilder.optimizationSection(study)
        guard case .table(let table)? = section.blocks.first(where: { if case .table = $0 { return true } else { return false } }) else {
            return XCTFail("Designs table")
        }
        XCTAssertEqual(table.rowStates, [true, true, nil, false, false])
        XCTAssertEqual(table.rows[0].last, L("Pareto"))
        XCTAssertEqual(table.rows[3].last, L("Violates a constraint"))
        XCTAssertTrue(section.blocks.contains { if case .chart(let chart) = $0 { return chart.series.count == 2 && chart.series[0].drawsLine == false } else { return false } })
        XCTAssertTrue(section.blocks.contains { if case .verdict(_, let passed) = $0 { return passed == true } else { return false } })
    }

    func testNewSectionsAreOnForExistingOptions() throws {
        var options = ReportOptions()
        options.sections = [.cfd]
        let data = try JSONEncoder().encode(options)
        let decoded = try JSONDecoder().decode(ReportOptions.self, from: data)
        XCTAssertEqual(decoded.sections, [.cfd])
        XCTAssertTrue(ReportOptions().includes(.optimization))
    }

    // MARK: - Export end to end

    func testExportWritesThePDFIntoTheProjectWithChosenSections() async throws {
        let bundle = root.appendingPathComponent("Wing.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let model = WorkbenchModel(
            computeSettings: ComputeSettings(defaults: makeTemporaryDefaults("report-compute")),
            computeBackend: MockComputeBackend(status: .stopped)
        )
        model.project = EngineeringProject.blank(named: "Wing")
        model.projectBundleURL = bundle
        model.forceCoefficients = ForceCoefficientsResult(
            cd: 0.3104, cl: -0.02, dragForce: 12.5, liftForce: -0.8, timeDirectory: "300", sourceFile: "c.dat",
            assessment: ForceCoefficientsAssessment(isReliable: true, sampleCount: 300, trailingRelativeVariation: 0.002, message: "Stable"),
            dragDirection: nil, liftDirection: nil, history: (1...300).map { ForceCoefficientSample(time: Double($0), cd: 0.31, cl: -0.02) },
            referenceArea: 0.12
        )
        model.rocketPerformance = RocketIdealPerformance.evaluate(settings: model.rocketSettings)
        let fs = bundle.appendingPathComponent("exports/Formula-Student", isDirectory: true)
        try FileManager.default.createDirectory(at: fs, withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try XCTUnwrap(CGContext(fs.appendingPathComponent("fs_v001.pdf") as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()

        var options = ReportOptions()
        options.sections = [.cfd, .rocket, .validation, .formulaStudent]
        options.team = "Racing Team"
        let url = try await ProjectReportExporter.export(model: model, options: options)
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Report")
        XCTAssertTrue(url.lastPathComponent.hasPrefix("Wing-report_v001"))
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        let all = (0..<pdf.pageCount).map { text(of: pdf, page: $0) }.joined(separator: "\n")
        XCTAssertTrue(all.contains("Racing Team"))
        XCTAssertTrue(all.contains("0.3104"))
        XCTAssertTrue(all.contains(L("Validation")))
        XCTAssertTrue(all.contains(L("Appendix: Formula Student report")))
        XCTAssertFalse(all.contains(L("Appendix: project timeline")), "Timeline not chosen")
        XCTAssertFalse(text(of: pdf, page: 1).contains("FEM"), "No FEM data, no FEM chapter")

        let second = try await ProjectReportExporter.export(model: model, options: options)
        XCTAssertTrue(second.lastPathComponent.hasPrefix("Wing-report_v002"), "Versioned, never overwritten")
    }

    /// Manual check: TEST_RUNNER_KERNFIELD_REPORT_SAMPLE=<folder> writes a full sample report there.
    func testWriteSampleReportForManualCheck() async throws {
        guard let out = ProcessInfo.processInfo.environment["KERNFIELD_REPORT_SAMPLE"] else {
            throw XCTSkip("Set TEST_RUNNER_KERNFIELD_REPORT_SAMPLE=<folder>.")
        }
        let bundle = root.appendingPathComponent("FS-Wing.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("geometry"), withIntermediateDirectories: true)
        let model = WorkbenchModel(computeSettings: ComputeSettings(defaults: makeTemporaryDefaults("sample")),
                                   computeBackend: MockComputeBackend(status: .stopped))
        model.project = EngineeringProject.blank(named: "FS-Frontflügel")
        model.projectBundleURL = bundle
        // A wing-like box as geometry.
        let v: [Float] = [0,0,0, 400,0,0, 400,1200,0, 0,1200,0, 30,0,40, 370,0,40, 370,1200,40, 30,1200,40]
        let i: [UInt32] = [0,1,2, 0,2,3, 4,5,6, 4,6,7, 0,1,5, 0,5,4, 1,2,6, 1,6,5, 2,3,7, 2,7,6, 3,0,4, 3,4,7]
        try Data("solid w".utf8).write(to: bundle.appendingPathComponent("geometry/wing.stl"))
        let reference = GeometryReference(displayName: "wing.stl", relativePath: "geometry/wing.stl")
        model.project.geometryReferences = [reference]
        model.importedGeometryPath = bundle.appendingPathComponent("geometry/wing.stl").path
        model.cachedImportedSTLMesh = STLMesh(boundingBox: STLBoundingBox(minX: 0, maxX: 400, minY: 0, maxY: 1200, minZ: 0, maxZ: 40), vertices: v, indices: i)
        model.geometryBoundingBox = model.cachedImportedSTLMesh?.boundingBox
        model.geometryTriangleCount = 12
        model.activeGeometrySHA256 = "abc"
        model.project.cfdGeometryID = reference.id
        model.forceCoefficients = ForceCoefficientsResult(
            cd: 0.3104, cl: -1.82, dragForce: 12.5, liftForce: -73.4, timeDirectory: "1500", sourceFile: "coefficient.dat",
            assessment: ForceCoefficientsAssessment(isReliable: true, sampleCount: 1500, trailingRelativeVariation: 0.002, message: "Trailing variation 0.2 % over the last 10 samples."),
            dragDirection: nil, liftDirection: nil,
            history: (1...1500).map(Self.sampleForce),
            referenceArea: 0.48
        )
        var mesh = CFDStudy.meshIndependence(baseCellSizeMillimetres: 20, name: "Netzstudie Flügel")
        for (index, cd) in [0.340, 0.318, 0.312].enumerated() {
            mesh.jobs[index].status = .done; mesh.jobs[index].cd = cd; mesh.jobs[index].cl = -1.8; mesh.jobs[index].cells = [210_000, 640_000, 1_900_000][index]
        }
        model.cfdStudy = mesh
        var study = OptimizationStudy(name: "Spannweite", variables: [OptimizationVariable(parameterName: "span", lower: 800, upper: 1200)],
                                      objectives: [OptimizationObjective(metric: .cd, maximize: false), OptimizationObjective(metric: .mass, maximize: false)],
                                      constraints: [OptimizationConstraint(metric: .maxStress, isUpperBound: true, limit: 200)])
        study.designs = (1...9).map { (k: Int) -> OptimizationDesign in
            let step = Double(k)
            let penalty: Double = k % 3 == 0 ? 0.02 : 0
            let cd: Double = 0.36 - step * 0.008 + penalty
            let mass: Double = 1.2 + step * 0.15
            let stress: Double = k == 7 ? 230 : 140
            let span: Double = 800 + step * 45
            return OptimizationDesign(index: k, values: ["span": span], status: .done,
                                      metrics: [.cd: cd, .mass: mass, .maxStress: stress])
        }
        model.optimizationStudy = study
        model.rocketPerformance = RocketIdealPerformance.evaluate(settings: model.rocketSettings)
        model.validationOutcomes = ["cfd.cube": ValidationOutcome(id: "cfd.cube", state: .passed, value: 1.11, deviation: 0.057, finishedAt: Date()),
                                    "cfd.sphere": ValidationOutcome(id: "cfd.sphere", state: .failed, value: 0.62, deviation: 0.32, finishedAt: Date())]
        for k in 0..<6 {
            ProjectTimelineStore.append(TimelineEntry(id: "t\(k)", date: Date().addingTimeInterval(Double(-k) * 3600), kind: k % 2 == 0 ? .cfdRun : .mesh,
                                                      module: "cfd", title: "wing_\(k)", outcome: .success,
                                                      figures: [ComputeFigure(label: "Cd", value: String(format: "%.3f", 0.31 + Double(k) * 0.004))]), bundle: bundle)
        }
        var options = ReportOptions()
        options.team = "Racing Team Musterstadt"
        options.author = "A. Author"
        let url = try await ProjectReportExporter.export(model: model, options: options)
        let target = URL(fileURLWithPath: out).appendingPathComponent("sample-report.pdf")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: url, to: target)
    }

    /// Manual check: renders the options sheet and the overview card to PNGs.
    func testRenderReportUIForManualCheck() throws {
        guard let out = ProcessInfo.processInfo.environment["KERNFIELD_REPORT_SAMPLE"] else {
            throw XCTSkip("Set TEST_RUNNER_KERNFIELD_REPORT_SAMPLE=<folder>.")
        }
        let model = WorkbenchModel(computeSettings: ComputeSettings(defaults: makeTemporaryDefaults("sheet")),
                                   computeBackend: MockComputeBackend(status: .stopped))
        model.projectBundleURL = root
        func snapshot<V: View>(_ view: V, size: CGSize, name: String) throws {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
        }
        try snapshot(ProjectReportOptionsSheet(model: model), size: CGSize(width: 480, height: 640), name: "sheet.png")
        try snapshot(ProjectReportCard(model: model).padding(), size: CGSize(width: 700, height: 160), name: "card.png")
    }

    nonisolated private static func sampleForce(_ step: Int) -> ForceCoefficientSample {
        let t = Double(step)
        let cd: Double = 0.31 + 2 * exp(-t / 60) * cos(t / 9)
        let cl: Double = -1.82 + 3 * exp(-t / 80)
        return ForceCoefficientSample(time: t, cd: cd, cl: cl)
    }

    func testCompanionActionWritesThePDF() async throws {
        let bundle = root.appendingPathComponent("Phone.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let model = WorkbenchModel(computeSettings: ComputeSettings(defaults: makeTemporaryDefaults("pdf-action")),
                                   computeBackend: MockComputeBackend(status: .stopped))
        model.project = EngineeringProject.blank(named: "Phone")
        model.projectBundleURL = bundle
        let controller = CompanionController(settings: CompanionSettings(defaults: makeTemporaryDefaults("pdf-action-companion")))
        controller.bindingProvider = { CompanionBinding() }
        controller.attach(model)
        defer { controller.stop() }
        XCTAssertTrue(controller.perform(.createPDFReport).accepted)
        let folder = bundle.appendingPathComponent("exports/Report")
        // Wait for the outcome, not the file: it exists while it is still being written.
        // Generous: the full suite runs many test hosts in parallel.
        for _ in 0..<600 where !controller.eventLog.events.contains(where: { $0.kind == .report }) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let messages = controller.eventLog.events.map(\.message).joined(separator: " | ")
        let pdf = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension == "pdf" }
        XCTAssertNotNil(pdf.flatMap { PDFDocument(url: $0) }, messages)
        XCTAssertTrue(controller.eventLog.events.contains { $0.kind == .report && $0.level == .success }, messages)
        XCTAssertTrue(CompanionFiles.list(root: bundle.appendingPathComponent("exports")).contains { $0.path.hasPrefix("Report/") },
                      "The phone lists it for download")
    }

    func testCompanionOffersThePDFReport() {
        var context = CompanionActionContext()
        XCTAssertFalse(context.availability(.createPDFReport).enabled)
        context.hasSavedProject = true
        XCTAssertTrue(context.availability(.createPDFReport).enabled)
        context.isCreatingReport = true
        XCTAssertFalse(context.availability(.createPDFReport).enabled)
        XCTAssertEqual(CompanionActionID.createPDFReport.module, "general")
    }
}
