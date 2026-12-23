//
//  STEPLargeAssemblyImportTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  A 400 MB vehicle STEP (4 500 solids, 400 000 faces) used to block the main
//  thread past the Gmsh time limit and leave an empty view. These tests cover
//  progress, cancellation, resource limits, the preview script and the
//  display-only simplification.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class STEPLargeAssemblyImportTests: XCTestCase {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/STEPFaceCatalog")
    }

    private var gmshInstalled: Bool {
        ["/opt/homebrew/bin/gmsh", "/usr/local/bin/gmsh", "/Applications/Gmsh.app/Contents/MacOS/gmsh"]
            .contains(where: FileManager.default.isExecutableFile(atPath:))
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-step-large-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    // MARK: Gmsh log → progress

    func testLogMonitorCountsPartsAndFollowsMeshingPhases() {
        var monitor = GmshLogProgressMonitor()
        monitor.consume("Info    : Reading 'car.stp'...\nInfo    :  - Label 'Shapes/CAR/WHEEL_1' (3D)\nInfo    :  - Lab")
        XCTAssertEqual(monitor.progress.phase, .readingCAD)
        XCTAssertEqual(monitor.progress.partsRead, 1, "a partial line waits for its end")
        monitor.consume("el 'Shapes/CAR/WHEEL_2' (3D)\nInfo    : Meshing 1D...\nInfo    : [ 40%] Meshing curve 12 (Line)\n")
        XCTAssertEqual(monitor.progress.partsRead, 2)
        XCTAssertEqual(monitor.progress.phase, .meshingCurves)
        XCTAssertEqual(monitor.progress.fraction ?? -1, 0.4, accuracy: 1e-9)
        monitor.consume("Info    : Meshing 2D...\nInfo    : [ 70%] Meshing surface 9 (Plane, Frontal-Delaunay)\n")
        XCTAssertEqual(monitor.progress.phase, .meshingSurfaces)
        XCTAssertEqual(monitor.progress.fraction ?? -1, 0.7, accuracy: 1e-9)
        monitor.consume("Warning : Mesh generation of surface 3 skipped\nError   : The 1D mesh seems not to be forming a closed loop\n")
        XCTAssertEqual(monitor.problemCount, 2)
        monitor.consume("KERNFIELD_VOLUMES_BEFORE 24\nInfo    : Writing '/tmp/car.stl'...\n")
        XCTAssertEqual(monitor.progress.phase, .writingMesh)
        XCTAssertNil(monitor.progress.fraction)
        XCTAssertEqual(monitor.markers, ["KERNFIELD_VOLUMES_BEFORE 24"])
    }

    func testPercentParserIgnoresLinesWithoutProgress() {
        XCTAssertEqual(GmshLogProgressMonitor.percent(in: "Info    : [100%] Meshing surface 3"), 1)
        XCTAssertNil(GmshLogProgressMonitor.percent(in: "Info    : Done meshing 2D (Wall 2.1s)"))
        XCTAssertNil(GmshLogProgressMonitor.percent(in: "Warning : [abc%] nonsense"))
    }

    func testProgressDetailNamesPartsAndMemory() {
        let progress = STEPImportProgress(phase: .meshingSurfaces, fraction: 0.25, partsRead: 4548, memoryBytes: 8 << 30)
        XCTAssertTrue(progress.detail.contains("25 %"))
        XCTAssertTrue(progress.detail.contains("4548"))
        XCTAssertFalse(progress.detail.isEmpty)
        XCTAssertEqual(STEPImportProgress(phase: .readingCAD).detail, "")
    }

    // MARK: Limits

    func testTimeoutGrowsWithTheFileAndMemoryLimitLeavesHeadroom() {
        XCTAssertEqual(STEPImportLimits.tessellationTimeout(forSTEPBytes: 0), 600)
        // 400 MB vehicle: reading alone takes ~3 min; the limit must be well above 10 min.
        XCTAssertGreaterThan(STEPImportLimits.tessellationTimeout(forSTEPBytes: 400_000_000), 30 * 60)
        let limit = STEPImportLimits.gmshMemoryLimitBytes(physicalMemory: 48 << 30)
        XCTAssertLessThan(limit, 48 << 30)
        XCTAssertGreaterThan(limit, 24 << 30)
        XCTAssertEqual(STEPImportLimits.gmshMemoryLimitBytes(physicalMemory: 2 << 30), 4 << 30)
    }

    func testLargeFilesStartAtMediumQuality() {
        XCTAssertEqual(STEPTessellationOptions.suggestedPreset(forSTEPBytes: 397_069_209), .medium)
        XCTAssertEqual(STEPTessellationOptions.suggestedPreset(forSTEPBytes: 2_000_000), .fine)
    }

    func testBinarySTLTriangleCountComesFromTheHeader() throws {
        let folder = try temporaryFolder()
        let binary = folder.appendingPathComponent("box.stl")
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 0),
            vertices: [0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0],
            indices: [0, 1, 2, 1, 3, 2]
        )
        try STLMeshPrep.writeBinarySTL(mesh: mesh, to: binary)
        XCTAssertEqual(STEPImportLimits.binarySTLTriangleCount(at: binary), 2)
        let ascii = folder.appendingPathComponent("ascii.stl")
        try "solid a\nendsolid a\n".write(to: ascii, atomically: true, encoding: .utf8)
        XCTAssertNil(STEPImportLimits.binarySTLTriangleCount(at: ascii))
    }

    // MARK: .geo script

    func testPreviewScriptSkipsLabelsSizesRelativeToTheSolidsAndWritesBinarySTL() {
        let script = GmshSTEPConverter.geoScriptContents(
            stepPath: "/tmp/car.stp", stlPath: "/tmp/car.stl", topologyMeshPath: "/tmp/car.msh", options: .importPreview
        )
        XCTAssertTrue(script.contains("Geometry.OCCImportLabels = 0;"))
        XCTAssertTrue(script.contains("BoundingBox Volume{kfVolumes(kfI)}"))
        XCTAssertTrue(script.contains("Mesh.MeshSizeMax = kfDiagonal / 60;"))
        XCTAssertFalse(script.contains("General.NumThreads"), "parallel 2D meshing crashed on a vehicle assembly")
        // The topology .msh stays ASCII for the face catalog; the STL is binary.
        let topology = try! XCTUnwrap(script.range(of: "Mesh.Binary = 0;"))
        let binary = try! XCTUnwrap(script.range(of: "Mesh.Binary = 1;"))
        let save = try! XCTUnwrap(script.range(of: "Save \"/tmp/car.stl\";"))
        XCTAssertLessThan(topology.lowerBound, binary.lowerBound)
        XCTAssertLessThan(binary.lowerBound, save.lowerBound)

        let work = GmshSTEPConverter.geoScriptContents(stepPath: "/tmp/car.stp", stlPath: "/tmp/car.stl", options: .medium)
        XCTAssertTrue(work.contains("Mesh.MeshSizeMax = 2.5;"))
        XCTAssertFalse(work.contains("kfDiagonal"))
    }

    // MARK: OpenCASCADE path for vehicle-size assemblies

    func testLargeAssembliesUseOpenCASCADEUnlessGmshFeaturesAreNeeded() {
        XCTAssertTrue(OCCSTEPTessellator.shouldUse(forSTEPBytes: 397_069_209, options: .importPreview, topologyRequested: false))
        XCTAssertFalse(OCCSTEPTessellator.shouldUse(forSTEPBytes: 2_000_000, options: .importPreview, topologyRequested: false))
        var fused = STEPTessellationOptions.medium
        fused.fuseBodies = true
        XCTAssertFalse(OCCSTEPTessellator.shouldUse(forSTEPBytes: 397_069_209, options: fused, topologyRequested: false))
        XCTAssertFalse(OCCSTEPTessellator.shouldUse(forSTEPBytes: 397_069_209, options: .medium, topologyRequested: true))
    }

    func testOpenCASCADEScriptScalesMeshesAndWritesBinarySTL() {
        var options = STEPTessellationOptions.medium
        options.unitScale = 1000
        let script = OCCSTEPTessellator.scriptContents(stepPath: "/tmp/My Car.stp", stlPath: "/tmp/out.stl", options: options)
        XCTAssertTrue(script.contains("testreadstep {/tmp/My Car.stp} s"), "paths with spaces stay one Tcl word")
        XCTAssertTrue(script.contains("tscale s 0 0 0 1000"))
        XCTAssertTrue(script.contains("incmesh s 0.5 -a 12.8571 -parallel"))
        XCTAssertTrue(script.contains("writestl s {/tmp/out.stl} 1"))
        let preview = OCCSTEPTessellator.scriptContents(stepPath: "/tmp/a.stp", stlPath: "/tmp/b.stl", options: .importPreview)
        XCTAssertTrue(preview.contains("incmesh s 4 -a 30 -parallel"))
        XCTAssertFalse(preview.contains("tscale"))

        var monitor = GmshLogProgressMonitor()
        monitor.consume("KERNFIELD_PHASE read\nKERNFIELD_PHASE mesh\n")
        XCTAssertEqual(monitor.progress.phase, .meshingSurfaces)
        monitor.consume("Warning: 1331 faces have been skipped due to null triangulation\nKERNFIELD_PHASE write\n")
        XCTAssertEqual(monitor.progress.phase, .writingMesh)
        XCTAssertEqual(monitor.problemCount, 1)
    }

    func testOrphanCleanupAlsoCoversOpenCASCADEScriptsOnly() throws {
        let expression = try NSRegularExpression(pattern: KernfieldOrphanProcessCleanup.occSTEPPattern)
        let ours = "/opt/homebrew/opt/opencascade/bin/DRAWEXE -b -f /tmp/kernfield-occ-ABCDE123-1234-ABCD-1234-ABCDE1234567.tcl"
        let users = "/opt/homebrew/bin/DRAWEXE -b -f /Users/me/script.tcl"
        XCTAssertEqual(expression.numberOfMatches(in: ours, range: NSRange(ours.startIndex..., in: ours)), 1)
        XCTAssertEqual(expression.numberOfMatches(in: users, range: NSRange(users.startIndex..., in: users)), 0)
    }

    /// A launching Kernfield (or a parallel test host) must not stop the
    /// running STEP job of another instance, only jobs whose parent is gone.
    func testOrphanCleanupOnlyStopsJobsWithoutAParent() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        XCTAssertFalse(KernfieldOrphanProcessCleanup.isOrphan(child.processIdentifier))

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sleep 30 >/dev/null 2>&1 & echo $!"]
        let pipe = Pipe()
        shell.standardOutput = pipe
        try shell.run()
        shell.waitUntilExit()
        let orphan = try XCTUnwrap(pid_t(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(orphan, SIGTERM) }
        let deadline = Date().addingTimeInterval(5)
        while !KernfieldOrphanProcessCleanup.isOrphan(orphan), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(KernfieldOrphanProcessCleanup.isOrphan(orphan), "re-parented to launchd")
    }

    /// End to end with the local OpenCASCADE (installed with Gmsh by Homebrew).
    func testOpenCASCADETessellatesAStepWithProgress() throws {
        guard OCCSTEPTessellator.drawExecutable() != nil else { throw XCTSkip("OpenCASCADE DRAWEXE is not installed on this Mac.") }
        let stl = try temporaryFolder().appendingPathComponent("shaft.stl")
        let phases = Box()
        try OCCSTEPTessellator.tessellate(
            masterURL: fixtures.appendingPathComponent("shaft.step"), outputSTL: stl, options: .medium,
            cancellation: STEPImportCancellation(), progress: { phases.append($0.phase) }
        )
        let mesh = try STLAnalyzer().parseSTL(at: stl.path)
        XCTAssertGreaterThan(mesh.triangleCount, 100)
        XCTAssertEqual(mesh.boundingBox.length, 55, accuracy: 0.5)
        XCTAssertNotNil(STEPImportLimits.binarySTLTriangleCount(at: stl))
    }

    // MARK: Cancel, time and memory limits

    func testWaitStopsTheProcessOnCancelAndOnTheMemoryLimit() throws {
        let folder = try temporaryFolder()
        let log = folder.appendingPathComponent("gmsh.log")
        FileManager.default.createFile(atPath: log.path, contents: Data("Info    :  - Label 'A' (3D)\n".utf8))

        func sleeper() throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["30"]
            try process.run()
            return process
        }

        let cancelled = try sleeper()
        let cancellation = STEPImportCancellation()
        cancellation.attach(cancelled)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancellation.cancel() }
        let started = Date()
        let outcome = GmshSTEPConverter.waitForLocalTessellation(
            cancelled, timeout: 60, logURL: log, memoryLimitBytes: .max, cancellation: cancellation, progress: nil
        )
        XCTAssertEqual(outcome.result, .cancelled)
        XCTAssertFalse(cancelled.isRunning)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)

        let greedy = try sleeper()
        let reported = Box()
        let memory = GmshSTEPConverter.waitForLocalTessellation(
            greedy, timeout: 60, logURL: log, memoryLimitBytes: 1, cancellation: nil,
            progress: { reported.value = $0 }
        )
        XCTAssertEqual(memory.result, .memoryLimitExceeded)
        XCTAssertFalse(greedy.isRunning)

        let slow = try sleeper()
        let timedOut = GmshSTEPConverter.waitForLocalTessellation(
            slow, timeout: 0.3, logURL: log, memoryLimitBytes: .max, cancellation: nil, progress: { reported.value = $0 }
        )
        XCTAssertEqual(timedOut.result, .timedOut)
        XCTAssertEqual(reported.value?.partsRead, 1, "progress is read from the log while waiting")
    }

    func testMemoryLimitErrorTellsTheUserWhatToDo() {
        let message = GmshSTEPConverterError.memoryLimitExceeded(limitBytes: 28 << 30).localizedDescription
        XCTAssertFalse(message.isEmpty)
        XCTAssertNotEqual(message, GmshSTEPConverterError.failed("").localizedDescription)
        XCTAssertTrue(GmshSTEPConverterError.crashed(signal: 11, problems: 2232).localizedDescription.contains("2232"))
        XCTAssertFalse(GeometryImportError.meshTooLarge(triangles: 50_000_000, limit: 40_000_000).localizedDescription.isEmpty)
    }

    func testCutOffStepIsRefusedBeforeItIsCopied() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundle = folder.appendingPathComponent("p.kernfield")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let whole = fixtures.appendingPathComponent("shaft.step")
        XCTAssertNoThrow(try STEPImportLimits.requireCompleteSTEP(at: whole))
        let cut = folder.appendingPathComponent("cut.step")
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count * 2 / 3).write(to: cut)
        XCTAssertThrowsError(try GeometryImportService().beginSTEPImport(from: cut, intoProjectBundle: bundle)) { error in
            guard case GeometryImportError.incompleteSTEP = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("geometry/cut.step").path))
        // Real files outside the repository, e.g. a large assembly.
        for path in (ProcessInfo.processInfo.environment["KERNFIELD_STEP_CHECK"] ?? "").split(separator: ":") {
            let start = Date()
            do { try STEPImportLimits.requireCompleteSTEP(at: URL(fileURLWithPath: String(path))); print("[step] complete \(Date().timeIntervalSince(start)) s") }
            catch { print("[step] \(error.localizedDescription) \(Date().timeIntervalSince(start)) s") }
        }
    }

    func testCancelledImportLeavesNoMasterCopyInTheProject() throws {
        let bundle = try temporaryFolder().appendingPathComponent("Car.kernfield")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let cancellation = STEPImportCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try GeometryImportService().beginSTEPImport(
            from: fixtures.appendingPathComponent("shaft.step"), intoProjectBundle: bundle, cancellation: cancellation
        )) { error in
            guard case GeometryImportError.cancelled = error else { return XCTFail("expected cancel, got \(error)") }
        }
        let geometry = bundle.appendingPathComponent("geometry")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: geometry.path)) ?? []
        XCTAssertEqual(left, [], "the copied STEP master is removed again")
    }

    /// End to end with the local Gmsh: preview with progress, then a work mesh.
    func testPreviewOfAStepReportsProgressAndYieldsABinaryMesh() throws {
        guard gmshInstalled else { throw XCTSkip("Gmsh is not installed on this Mac.") }
        let bundle = try temporaryFolder().appendingPathComponent("Shaft.kernfield")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let phases = Box()
        let pending = try GeometryImportService().beginSTEPImport(
            from: fixtures.appendingPathComponent("shaft.step"), intoProjectBundle: bundle,
            cancellation: STEPImportCancellation(), progress: { phases.append($0.phase) }
        )
        XCTAssertTrue(phases.phases.contains(.copying))
        XCTAssertTrue(phases.phases.contains(.loadingMesh))
        XCTAssertGreaterThan(pending.previewTriangleCount, 0)
        XCTAssertEqual(pending.preset, .fine, "a small part keeps the fine default")
        XCTAssertNotNil(STEPImportLimits.binarySTLTriangleCount(at: pending.previewSTLURL))
        // The preview spans the real 55 mm length of the shaft and its journal.
        XCTAssertEqual(pending.previewBoundingBox.length, 55, accuracy: 0.5)

        let imported = try GeometryImportService().finishSTEPImport(
            pending: pending, intoProjectBundle: bundle, options: .medium
        )
        XCTAssertNotNil(STEPImportLimits.binarySTLTriangleCount(at: imported.storedURL))
        XCTAssertTrue(imported.detailSummary?.contains("9 CAD faces") == true, imported.detailSummary ?? "")
    }

    // MARK: Display simplification

    func testDecimatorBringsALargeGridUnderTheBudgetAndKeepsItsExtent() {
        let n = 300
        var vertices: [Float] = []
        var indices: [UInt32] = []
        for j in 0...n { for i in 0...n {
            let x = Float(i) / Float(n) * 1000, y = Float(j) / Float(n) * 400
            vertices.append(contentsOf: [x, y, sin(x / 100) * 20])
        } }
        for j in 0..<n { for i in 0..<n {
            let a = UInt32(j * (n + 1) + i), b = a + 1, c = a + UInt32(n + 1), d = c + 1
            indices.append(contentsOf: [a, b, c, b, d, c])
        } }
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1000, minY: 0, maxY: 400, minZ: -20, maxZ: 20),
            vertices: vertices, indices: indices
        )
        XCTAssertEqual(mesh.triangleCount, 180_000)
        let simplified = STLPreviewDecimator.decimate(mesh, maximumTriangles: 20_000)
        XCTAssertLessThanOrEqual(simplified.triangleCount, 20_000)
        XCTAssertGreaterThan(simplified.triangleCount, 2_000, "still a recognisable surface")
        let xs = stride(from: 0, to: simplified.vertices.count, by: 3).map { simplified.vertices[$0] }
        XCTAssertLessThan(xs.min() ?? 1000, 10)
        XCTAssertGreaterThan(xs.max() ?? 0, 990)
        XCTAssertTrue(simplified.indices.allSatisfy { Int($0) < simplified.vertices.count / 3 })

        let small = STLPreviewDecimator.decimate(mesh, maximumTriangles: 1_000_000)
        XCTAssertEqual(small.triangleCount, mesh.triangleCount, "meshes under the budget stay untouched")
    }
}

/// Collects values from the @Sendable progress callbacks.
private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: STEPImportProgress?
    private var storedPhases: [STEPImportPhase] = []

    var value: STEPImportProgress? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }

    var phases: [STEPImportPhase] { lock.lock(); defer { lock.unlock() }; return storedPhases }

    func append(_ phase: STEPImportPhase) {
        lock.lock(); storedPhases.append(phase); lock.unlock()
    }
}
