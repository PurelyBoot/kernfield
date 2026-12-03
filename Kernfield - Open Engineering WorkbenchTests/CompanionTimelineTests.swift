import AppKit
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// Project timeline (recorded + reconstructed) and push notifications with
/// preview image and deep link.
@MainActor
final class CompanionTimelineTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("timeline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Store and builder

    func testStoreAppendsOnceAndRoundTrips() {
        let entry = TimelineEntry(id: "a", date: Date(timeIntervalSince1970: 1_800_000_000), kind: .cfdRun, module: "cfd",
                                  title: "wing", outcome: .success, figures: [ComputeFigure(label: "Cd", value: "0.31")])
        ProjectTimelineStore.append(entry, bundle: root)
        ProjectTimelineStore.append(entry, bundle: root)
        XCTAssertEqual(ProjectTimelineStore.load(bundle: root), [entry], "Same id is stored once")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("timeline.json").path))
    }

    func testCellCountFromCheckMesh() {
        XCTAssertEqual(ProjectTimelineBuilder.cellCount(checkMeshLog: "Mesh stats\n    points:  1000\n    cells:            182340\n"), 182_340)
        XCTAssertNil(ProjectTimelineBuilder.cellCount(checkMeshLog: "nothing"))
    }

    func testReconstructsGeometryMeshRunsAndExports() throws {
        let bundle = root.appendingPathComponent("P.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("geometry"), withIntermediateDirectories: true)
        try Data("solid".utf8).write(to: bundle.appendingPathComponent("geometry/wing.stl"))
        let casePath = root.appendingPathComponent("cases/wing_1").path
        try FileManager.default.createDirectory(atPath: casePath, withIntermediateDirectories: true)
        try Data("    cells:  5000\n".utf8).write(to: URL(fileURLWithPath: casePath).appendingPathComponent("log.checkMesh"))
        ComputeTimingStore.record(casePath: casePath, stage: "Case preparation", startedAt: Date().addingTimeInterval(-900), succeeded: true)
        ComputeTimingStore.record(casePath: casePath, stage: "checkMesh", startedAt: Date().addingTimeInterval(-600), succeeded: true)
        ComputeTimingStore.record(casePath: casePath, stage: "OpenFOAM solver", startedAt: Date().addingTimeInterval(-300), succeeded: true)
        let exports = bundle.appendingPathComponent("exports/Rocket", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try Data("mp4".utf8).write(to: exports.appendingPathComponent("P-rocket-jet-visual_v001.mp4"))

        var project = EngineeringProject.blank(named: "P")
        project.geometryReferences = [GeometryReference(displayName: "wing.stl", relativePath: "geometry/wing.stl")]
        project.analyses = [AnalysisRecord(name: "wing_1", moduleID: "cfd.openfoam", caseDirectoryPath: casePath)]
        let derived = ProjectTimelineBuilder.derived(project: project, bundle: bundle)
        XCTAssertEqual(Set(derived.map(\.kind)), [.geometry, .caseCreated, .mesh, .cfdRun, .export])
        XCTAssertEqual(derived.first { $0.kind == .mesh }?.figures.first, ComputeFigure(label: L("Cells"), value: 5000.formatted()))
        XCTAssertEqual(derived.first { $0.kind == .export }?.module, "rocket")
        XCTAssertTrue(derived.allSatisfy { !$0.isRecorded })

        // A recorded run of the same case replaces the reconstructed one.
        let solverEntry = try XCTUnwrap(derived.first { $0.kind == .cfdRun })
        let recorded = TimelineEntry(id: "rec", date: solverEntry.date.addingTimeInterval(5), kind: .cfdRun, module: "cfd",
                                     title: "wing_1", outcome: .success, figures: [ComputeFigure(label: "Cd", value: "0.3")], casePath: casePath)
        let merged = ProjectTimelineBuilder.merged(recorded: [recorded], derived: derived)
        XCTAssertEqual(merged.filter { $0.kind == .cfdRun }.map(\.id), ["rec"])
        XCTAssertEqual(merged.count, derived.count)
        XCTAssertEqual(merged.map(\.date), merged.map(\.date).sorted(by: >), "Newest first")
    }

    // MARK: - Push rules

    func testPushPlanFollowsSettings() {
        let settings = CompanionSettings(defaults: makeTemporaryDefaults("push"))
        func event(_ kind: CompanionEvent.Kind, _ level: CompanionEvent.Level = .success) -> CompanionEvent {
            CompanionEvent(id: 1, date: Date(), level: level, kind: kind, message: "m")
        }
        XCTAssertEqual(CompanionController.pushPlan(for: event(.convergence), settings: settings)?.tags, ["chart_with_upwards_trend"])
        XCTAssertEqual(CompanionController.pushPlan(for: event(.diverged, .error), settings: settings)?.priority, 5)
        XCTAssertNotNil(CompanionController.pushPlan(for: event(.queue), settings: settings))
        XCTAssertNil(CompanionController.pushPlan(for: event(.status, .info), settings: settings))
        settings.notifyOnFinished = false
        XCTAssertNil(CompanionController.pushPlan(for: event(.finished), settings: settings))
        XCTAssertNil(CompanionController.pushPlan(for: event(.convergence), settings: settings))
        XCTAssertNotNil(CompanionController.pushPlan(for: event(.queue, .error), settings: settings), "Failed jobs follow the failure switch")
        settings.notifyOnFailure = false
        XCTAssertNil(CompanionController.pushPlan(for: event(.queue, .error), settings: settings))
        XCTAssertTrue(settings.attachPreviewImage, "Preview images are on by default")
    }

    func testDeepLinksOpenTheMatchingTab() {
        XCTAssertEqual(CompanionController.deepLink(pageURL: "http://100.100.10.10:8787/", module: "rocket"), "http://100.100.10.10:8787/?m=rocket")
        XCTAssertEqual(CompanionController.deepLink(pageURL: "http://100.100.10.10:8787/", module: "topo"), "http://100.100.10.10:8787/?m=timeline")
        XCTAssertEqual(CompanionController.deepLink(pageURL: "http://100.100.10.10:8787/", module: nil), "http://100.100.10.10:8787/")
        XCTAssertNil(CompanionController.deepLink(pageURL: nil, module: "cfd"))
        XCTAssertTrue(CompanionWebPage.script().contains("get(\"m\")"))
    }

    func testResidualConvergenceInSolverLog() throws {
        XCTAssertTrue(CompanionController.logShowsConvergence("Time = 812\n\nSIMPLE solution converged in 812 iterations\n\nEnd\n"))
        XCTAssertFalse(CompanionController.logShowsConvergence("Time = 1000\nExecutionTime = 12 s\nEnd\n"))
        try Data("SIMPLE solution converged in 40 iterations\n".utf8).write(to: root.appendingPathComponent("log.simpleFoam"))
        XCTAssertTrue(CompanionController.cfdLogShowsConvergence(casePath: root.path, solver: "simpleFoam"))
        XCTAssertFalse(CompanionController.cfdLogShowsConvergence(casePath: root.path, solver: "pimpleFoam"))
    }

    func testNtfyUploadsPreviewImage() throws {
        let png = try XCTUnwrap(CompanionPreviewRegistry.pngData(NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill(); rect.fill(); return true
        }, maxDimension: 4))
        let url = try XCTUnwrap(URL(string: "https://ntfy.sh/kernfield-test"))
        let request = CompanionNtfy.request(topicURL: url, title: "Kernfield · Flügel", message: "Cd 0.31\nCl 0.02", priority: 3,
                                            tags: ["white_check_mark"], clickURL: "http://100.100.10.10:8787/?m=cfd", image: png)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.httpBody, png)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Filename"), "kernfield-preview.png")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Message"), "Cd 0.31 Cl 0.02")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Click"), "http://100.100.10.10:8787/?m=cfd")
        let plain = CompanionNtfy.request(topicURL: url, title: "t", message: "m", priority: 3, tags: [], clickURL: nil, image: nil)
        XCTAssertEqual(plain.httpMethod, "POST")
    }

    // MARK: - Queue events end to end

    func testQueueEventsReachTimelineEventLogAndAPI() async throws {
        let bundle = root.appendingPathComponent("Q.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let model = WorkbenchModel(
            computeSettings: ComputeSettings(defaults: makeTemporaryDefaults("timeline-compute")),
            computeBackend: MockComputeBackend(status: .running)
        )
        model.project = EngineeringProject.blank(named: "Q")
        model.projectBundleURL = bundle
        let settings = CompanionSettings(defaults: makeTemporaryDefaults("timeline-companion"))
        let controller = CompanionController(settings: settings)
        controller.bindingProvider = { CompanionBinding() }
        controller.attach(model)
        defer { controller.stop() }

        let job = ComputeJobSummary(id: UUID(), title: "Wing · v = 30 m/s", moduleID: "cfd.openfoam", succeeded: true,
                                    summary: "Cd 0.312", casePath: nil, figures: [ComputeFigure(label: "Cd", value: "0.312")])
        ComputeEventBus.shared.post(.jobFinished(job))
        ComputeEventBus.shared.post(.queueDrained(completed: 3, failed: 1))

        let stored = ProjectTimelineStore.load(bundle: bundle)
        XCTAssertEqual(stored.map(\.kind), [.queueJob])
        XCTAssertEqual(stored.first?.figures, job.figures)
        XCTAssertEqual(stored.first?.module, "cfd")
        XCTAssertEqual(controller.eventLog.events.filter { $0.kind == .queue }.count, 2)
        XCTAssertEqual(controller.eventLog.events.last?.level, .warning, "A drained queue with failures is a warning")
        XCTAssertEqual(controller.timeline().first?.title, "Wing · v = 30 m/s")

        // The phone reads the same timeline.
        settings.isEnabled = true
        settings.port = UInt16.random(in: 30_000...48_000)
        controller.apply()
        for _ in 0..<100 where controller.status != .running { try await Task.sleep(nanoseconds: 20_000_000) }
        try XCTSkipUnless(controller.status == .running, "Port busy")
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(settings.port)/api/timeline")!)
        request.setValue("Bearer \(settings.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let items = try CompanionStateEncoding.decoder().decode([TimelineAPIEntry].self, from: data)
        XCTAssertEqual(items.first?.entry.kind, .queueJob)
        XCTAssertEqual(items.first?.kindTitle, L("Queue job"))
    }
}
