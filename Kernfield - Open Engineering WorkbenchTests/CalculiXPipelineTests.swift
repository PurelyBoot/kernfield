//
//  CalculiXPipelineTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CalculiXPipelineTests: XCTestCase {
    func testDisconnectedElementsReceiveSeparateBaseSupports() throws {
        let mesh = CalculiXMeshData(
            nodes: [
                .init(id: 1, x: 0, y: 0, z: 0), .init(id: 2, x: 1, y: 0, z: 0),
                .init(id: 3, x: 0, y: 1, z: 0), .init(id: 4, x: 0, y: 0, z: 1),
                .init(id: 5, x: 3, y: 0, z: 0), .init(id: 6, x: 4, y: 0, z: 0),
                .init(id: 7, x: 3, y: 1, z: 0), .init(id: 8, x: 3, y: 0, z: 1)
            ],
            elements: [.init(id: 1, nodeIDs: [1, 2, 3, 4]),
                       .init(id: 2, nodeIDs: [5, 6, 7, 8])], elementType: "C3D4"
        )
        let material = EngineeringMaterial(name: "Steel", category: .metals, family: "Steel",
                                           densityKgM3: 7850, youngsModulusPa: 210e9, poissonsRatio: 0.3)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldIslands-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try CalculiXInpWriter().writeJob(
            casePath: folder.path, mesh: mesh, material: material,
            settings: .standard, stlMesh: nil
        )
        let input = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(input.contains("*NSET, NSET=NfixedBase"))
        XCTAssertTrue(input.contains("*NSET, NSET=NfixedIsland2"))
    }

    func testLargeVoxelMeshesUseMemorySavingStaticSolver() {
        XCTAssertEqual(CalculiXInpWriter.staticStepKeyword(nodeCount: 249_999), "*STATIC")
        XCTAssertEqual(CalculiXInpWriter.staticStepKeyword(nodeCount: 250_000), "*STATIC, SOLVER=ITERATIVE SCALING")
        XCTAssertEqual(CalculiXInpWriter.staticStepKeyword(nodeCount: 250_000, resolvesPrintLines: true), "*STATIC, SOLVER=ITERATIVE CHOLESKY")
        XCTAssertEqual(CalculiXInpWriter.staticStepKeyword(nodeCount: 10_000, resolvesPrintLines: true), "*STATIC")
    }

    func testKilledSolverReportsMemoryRemedy() {
        XCTAssertTrue(CalculiXSolverPipeline.failureDetail(exitCode: 137, output: "").contains("coarser mesh"))
        XCTAssertEqual(CalculiXSolverPipeline.failureDetail(exitCode: 1, output: ""), "")
    }

    func testRemoteGmshCommandDoesNotTeeAndChecksBinary() {
        let command = CalculiXMeshPipeline.remoteGmshCommand(
            remoteCase: "/home/ubuntu/Kernfield-mac/case_fem",
            geoFileName: "mesh.geo",
            meshFileName: "mesh.msh",
            logFileName: "log.gmsh"
        )
        XCTAssertFalse(command.contains("| tee"))
        XCTAssertTrue(command.contains("command -v gmsh"))
        XCTAssertTrue(command.contains("gmsh -nt 0"))
        XCTAssertTrue(command.contains("-v 4"), "level 2 logs nothing for a good mesh, so no progress")
        XCTAssertTrue(command.contains("/tmp/kernfield-gmsh-"))
        XCTAssertTrue(command.contains("status.gmsh"))
        XCTAssertTrue(command.contains("__KERNFIELD_EXIT__"))
        XCTAssertTrue(command.contains("tail -n 30"))
    }

    // MARK: Inverted elements

    private func invertedCase(_ name: String) throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp/kernfield-cases/\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "Mesh.ElementOrder = 2;\nMesh.HighOrderOptimize = 1;\n".write(to: folder.appendingPathComponent("mesh.geo"), atomically: true, encoding: .utf8)
        return folder
    }

    private static let invertedLog = """
        Warning : Volume mesh: worst distortion = -0.0530189 (avg = 0.999147, 1 elements with jac. < 0)
        Error   : Failed to reach critical value in pass 1 for measure(s): ScaledJac
        Error   : Optimization failed (some measures below critical value)
        """

    func testInvertedElementsAreMeshedAgainWithStraightEdges() async throws {
        let folder = try invertedCase("straight")
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = MockComputeBackend(status: .running)
        backend.execHandler = { command, _ in
            try "mesh".write(to: folder.appendingPathComponent("mesh.msh"), atomically: true, encoding: .utf8)
            return command.contains("mesh-straight.geo")
                ? ComputeExecResult(exitCode: 0, standardOutput: "") : ComputeExecResult(exitCode: 1, standardOutput: Self.invertedLog)
        }
        let result = try await CalculiXMeshPipeline(compute: backend, settings: ComputeSettings()).run(casePath: folder.path) { _, _ in }
        XCTAssertEqual(result.label, "gmsh")
        XCTAssertEqual(backend.executedCommands.count, 2)
        XCTAssertTrue(GmshTetMesh.usesStraightEdges(casePath: folder.path))
        let script = try String(contentsOf: folder.appendingPathComponent("mesh-straight.geo"), encoding: .utf8)
        let last = script.split(separator: "\n").suffix(2)
        XCTAssertEqual(Array(last), ["Mesh.SecondOrderLinear = 1;", "Mesh.HighOrderOptimize = 0;"], "must override the settings above")
        XCTAssertTrue(script.contains("Mesh.ElementOrder = 2;"))
    }

    func testPressFitKeepsCurvedElementsAndExplainsTheFailure() async throws {
        let folder = try invertedCase("pressfit")
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = MockComputeBackend(status: .running)
        backend.execHandler = { _, _ in ComputeExecResult(exitCode: 1, standardOutput: Self.invertedLog) }
        do {
            _ = try await CalculiXMeshPipeline(compute: backend, settings: ComputeSettings()).run(casePath: folder.path, allowsStraightEdges: false) { _, _ in }
            XCTFail("must not succeed")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("ScaledJac"))
        }
        XCTAssertEqual(backend.executedCommands.count, 1)
        XCTAssertFalse(GmshTetMesh.usesStraightEdges(casePath: folder.path))
    }

    func testOtherOrRepeatedGmshFailuresLeaveNoStraightMark() async throws {
        for (log, runs) in [("Error   : Could not open file", 1), (Self.invertedLog, 2)] {
            let folder = try invertedCase("other")
            defer { try? FileManager.default.removeItem(at: folder) }
            let backend = MockComputeBackend(status: .running)
            backend.execHandler = { _, _ in ComputeExecResult(exitCode: 1, standardOutput: log) }
            do {
                _ = try await CalculiXMeshPipeline(compute: backend, settings: ComputeSettings()).run(casePath: folder.path) { _, _ in }
                XCTFail("must not succeed")
            } catch {}
            XCTAssertEqual(backend.executedCommands.count, runs)
            XCTAssertFalse(GmshTetMesh.usesStraightEdges(casePath: folder.path))
        }
    }

    func testRemoteSolverCommandUsesPidFileAndNoTee() {
        let command = CalculiXSolverPipeline.remoteSolverCommand(
            remoteCase: "/home/ubuntu/Kernfield-mac/case_fem",
            jobName: "job",
            logFileName: "log.ccx",
            pidFileName: ".kernfield.ccx.pid"
        )
        XCTAssertFalse(command.contains("| tee"))
        XCTAssertTrue(command.contains(".kernfield.ccx.pid"))
        XCTAssertTrue(command.contains("command -v ccx"))
        XCTAssertTrue(command.contains("stdbuf -oL -eL ccx"))
        XCTAssertTrue(command.contains("wait $(cat"))
    }

    func testRemoteSolverCommandExportsRequestedAndAutomaticOpenMPThreads() {
        let requested = CalculiXSolverPipeline.remoteSolverCommand(
            remoteCase: "/home/ubuntu/Kernfield-mac/case_fem",
            jobName: "job",
            logFileName: "log.ccx",
            pidFileName: ".kernfield.ccx.pid",
            solverThreads: 6
        )
        XCTAssertTrue(requested.contains("requested_threads=6"))
        XCTAssertTrue(requested.contains("export OMP_NUM_THREADS"))
        XCTAssertTrue(requested.contains("CalculiX requested"))

        let automatic = CalculiXSolverPipeline.remoteSolverCommand(
            remoteCase: "/home/ubuntu/Kernfield-mac/case_fem",
            jobName: "job",
            logFileName: "log.ccx",
            pidFileName: ".kernfield.ccx.pid"
        )
        XCTAssertTrue(automatic.contains("requested_threads=0"))
        XCTAssertTrue(automatic.contains("available_threads-2"))
    }

    func testPidAndLogFileNames() {
        XCTAssertEqual(CalculiXSolverPipeline.pidFileName(), ".kernfield.ccx.pid")
        XCTAssertEqual(CalculiXSolverPipeline.logFileName(), "log.ccx")
    }

    func testSolverSuccessRequiresNonemptyFRDAndCurrentLog() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldCCXArtifacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        XCTAssertEqual(
            CalculiXSolverPipeline.missingSolverArtifacts(casePath: temporary.path, jobName: "job"),
            ["job.frd", "log.ccx"]
        )
        try Data("FRD results".utf8).write(to: temporary.appendingPathComponent("job.frd"))
        try Data("Job finished".utf8).write(to: temporary.appendingPathComponent("log.ccx"))
        XCTAssertTrue(CalculiXSolverPipeline.missingSolverArtifacts(casePath: temporary.path, jobName: "job").isEmpty)
    }

    func testManagedCaseWorkspaceStagesAndArchivesVerifiedCopies() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldWorkspace-\(UUID().uuidString)", isDirectory: true)
        let archive = base.appendingPathComponent("archive", isDirectory: true)
        let working = base.appendingPathComponent("temp@Kernfield", isDirectory: true)
        let source = archive.appendingPathComponent("case-a", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("system", isDirectory: true), withIntermediateDirectories: true)
        try Data("control".utf8).write(to: source.appendingPathComponent("system/controlDict"))
        try Data("progress log".utf8).write(to: source.appendingPathComponent(".kernfield.log"))
        defer { try? FileManager.default.removeItem(at: base) }

        let workspace = ManagedCaseWorkspace(archivePath: archive.path, workingRoot: working)
        let staged = try workspace.stageCase(from: source.path, markers: ["system/controlDict"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.appendingPathComponent(".kernfield.log").path))

        let archived = try workspace.archiveCase(at: staged.path)
        XCTAssertEqual(archived.lastPathComponent, "case-a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archived.appendingPathComponent("system/controlDict").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))

        let nextSource = working.appendingPathComponent("case-a", isDirectory: true)
        try FileManager.default.createDirectory(at: nextSource, withIntermediateDirectories: true)
        try Data("new run".utf8).write(to: nextSource.appendingPathComponent("job.inp"))
        let nextArchive = try workspace.archiveCase(at: nextSource.path)
        XCTAssertNotEqual(nextArchive.lastPathComponent, archived.lastPathComponent)
        XCTAssertEqual(try String(contentsOf: archived.appendingPathComponent("system/controlDict"), encoding: .utf8), "control")
    }

    func testCaseBuilderWritesSTLAndGeo() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldFEMCase-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let stlURL = temporary.appendingPathComponent("part.stl")
        try minimalASCIISTL.write(to: stlURL, atomically: true, encoding: .utf8)

        let mount = temporary.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)

        let material = EngineeringMaterial(
            name: "Test Al",
            category: .metals,
            family: "Aluminium",
            densityKgM3: 2700,
            youngsModulusPa: 70e9,
            poissonsRatio: 0.33
        )
        let settings = FEMAnalysisSettings(
            backend: .calculix,
            materialID: material.id,
            elementSizeMillimetres: 2.5,
            elementOrder: .first,
            gravityMagnitude: 9.81
        )

        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "Demo FEM",
            macRoot: mount.path,
            stlPath: stlURL.path,
            settings: settings,
            material: material,
            boundingBox: STLBoundingBox(minX: 0, maxX: 10, minY: 0, maxY: 10, minZ: 0, maxZ: 10)
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("geometry.stl").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("mesh.geo").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("kernfield-fem.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("mesh.msh").path))

        let geo = try String(contentsOf: caseURL.appendingPathComponent("mesh.geo"), encoding: .utf8)
        XCTAssertTrue(geo.contains("Merge \"geometry.stl\""))
        XCTAssertTrue(geo.contains("Mesh.ScalingFactor = 0.001"))
        XCTAssertTrue(geo.contains("Mesh.ElementOrder = 1"))
        XCTAssertTrue(geo.contains("ClassifySurfaces{Pi, 1, 0}"))
        XCTAssertFalse(geo.contains("CreateGeometry"))
        XCTAssertFalse(geo.contains("true"))
        XCTAssertTrue(geo.contains("Mesh.CharacteristicLengthMin"))
        XCTAssertTrue(geo.contains("Mesh.CharacteristicLengthMax"))

        let manifestData = try Data(contentsOf: caseURL.appendingPathComponent("kernfield-fem.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(CalculiXCaseManifest.self, from: manifestData)
        XCTAssertEqual(manifest.meshSource, "voxel")
        XCTAssertNotNil(VoxelSolidStore.loadIfPresent(nextToSTL: caseURL.appendingPathComponent("geometry.stl")))
    }

    func testCaseDefersVoxelMeshingUntilMeshStep() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldDeferredFEM-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let stl = temporary.appendingPathComponent("part.stl")
        try minimalASCIISTL.write(to: stl, atomically: true, encoding: .utf8)
        let material = EngineeringMaterial(name: "Al", category: .metals, family: "Aluminium",
                                           densityKgM3: 2700, youngsModulusPa: 70e9, poissonsRatio: 0.33)
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "Deferred", macRoot: temporary.path, stlPath: stl.path,
            settings: .standard, material: material, boundingBox: nil, deferVoxelMesh: true
        )
        let msh = caseURL.appendingPathComponent("mesh.msh")
        XCTAssertFalse(FileManager.default.fileExists(atPath: msh.path))
        XCTAssertTrue(CalculiXMeshPipeline.isPendingVoxelMesh(casePath: caseURL.path))
        XCTAssertGreaterThan(try CalculiXMeshPipeline.buildPendingVoxelMesh(casePath: caseURL.path), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: msh.path))
        XCTAssertTrue(CalculiXMeshPipeline.prefersPrebuiltVoxelMesh(casePath: caseURL.path))
        XCTAssertFalse(CalculiXMeshPipeline.isPendingVoxelMesh(casePath: caseURL.path))
    }

    func testVoxelMesherWritesParseableMSH2() throws {
        // 2×2×2 solid cube in millimetres.
        let solid = VoxelSolid(
            nx: 2, ny: 2, nz: 2,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: Array(repeating: true, count: 8)
        )
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVoxelMesh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let msh = temporary.appendingPathComponent("mesh.msh")
        let written = try CalculiXVoxelMesher.writeMSH2(solid: solid, to: msh)
        XCTAssertEqual(written.elements.count, 8)
        XCTAssertEqual(written.elementType, "C3D8")
        XCTAssertEqual(written.elements.first?.nodeIDs.count, 8)

        let parsed = try CalculiXInpWriter.parseMSH2(at: msh)
        XCTAssertEqual(parsed.elements.count, written.elements.count)
        XCTAssertEqual(parsed.elementType, "C3D8")
        XCTAssertEqual(parsed.nodes.count, written.nodes.count)
        // Scaled to metres (mm * 0.001).
        XCTAssertEqual(parsed.nodes.map(\.x).max() ?? -1, 0.002, accuracy: 1e-9)
    }

    func testPrefersPrebuiltVoxelMeshReadsManifest() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVoxelPref-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let json = """
        {
          "caseName" : "demo",
          "createdAt" : "2026-01-01T00:00:00Z",
          "elementOrder" : 1,
          "elementSizeMillimetres" : 4,
          "geometryFileName" : "geometry.stl",
          "gravityMagnitude" : 9.81,
          "materialDensityKgM3" : 2700,
          "materialName" : "Al",
          "materialPoissonsRatio" : 0.33,
          "materialYoungsModulusPa" : 7e10,
          "meshSource" : "voxel"
        }
        """
        try json.write(
            to: temporary.appendingPathComponent("kernfield-fem.json"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertTrue(CalculiXMeshPipeline.prefersPrebuiltVoxelMesh(casePath: temporary.path))
    }

    func testMeshGeoAvoidsCreateGeometryHangPath() {
        let geo = CalculiXCaseBuilder.meshGeoContents(
            geometryFileName: "geometry.stl",
            characteristicLengthMetres: 0.01,
            elementOrder: 1
        )
        XCTAssertFalse(geo.contains("CreateGeometry"))
        XCTAssertTrue(geo.contains("ClassifySurfaces{Pi, 1, 0}"))
        XCTAssertTrue(geo.contains("Mesh.Algorithm3D = 1"))
        // 0.01 m → 10 mm on the STL (mm) geometry before ScalingFactor.
        XCTAssertTrue(geo.contains("Mesh.CharacteristicLengthMin = 6"))
        XCTAssertTrue(geo.contains("Mesh.CharacteristicLengthMax = 12.5"))
    }

    func testInpWriterEmitsMaterialBoundaryAndGravity() throws {
        let mesh = CalculiXMeshData(
            nodes: [
                .init(id: 1, x: 0, y: 0, z: 0),
                .init(id: 2, x: 1, y: 0, z: 0),
                .init(id: 3, x: 0, y: 1, z: 0),
                .init(id: 4, x: 0, y: 0, z: 1)
            ],
            elements: [
                .init(id: 1, nodeIDs: [1, 2, 3, 4])
            ],
            elementType: "C3D4"
        )
        let material = EngineeringMaterial(
            name: "Steel S235",
            category: .metals,
            family: "Steel",
            densityKgM3: 7850,
            youngsModulusPa: 210e9,
            poissonsRatio: 0.3
        )
        let text = CalculiXInpWriter.inpContents(
            mesh: mesh,
            material: material,
            gravityMagnitude: 9.81,
            fixedNodeIDs: [1, 2, 3]
        )
        XCTAssertTrue(text.contains("*ELASTIC"))
        XCTAssertTrue(text.contains("*DENSITY"))
        XCTAssertTrue(text.contains("*BOUNDARY"))
        XCTAssertTrue(text.contains("GRAV"))
        XCTAssertTrue(text.contains("210000000000") || text.contains("2.1e+11") || text.contains("2.1000000e+11"))
        XCTAssertTrue(text.contains("Nfixed, 1, 3"))
    }

    func testParseMSH2Tet4() throws {
        let msh = """
        $MeshFormat
        2.2 0 8
        $EndMeshFormat
        $Nodes
        4
        1 0 0 0
        2 1 0 0
        3 0 1 0
        4 0 0 1
        $EndNodes
        $Elements
        2
        1 2 2 0 1 1 2 3
        2 4 2 0 1 1 2 3 4
        $EndElements
        """
        let mesh = try CalculiXInpWriter.parseMSH2(msh)
        XCTAssertEqual(mesh.nodes.count, 4)
        XCTAssertEqual(mesh.elements.count, 1)
        XCTAssertEqual(mesh.elementType, "C3D4")
        XCTAssertEqual(mesh.elements[0].nodeIDs, [1, 2, 3, 4])
    }

    private var minimalASCIISTL: String {
        """
        solid test
          facet normal 0 0 1
            outer loop
              vertex 0 0 0
              vertex 1 0 0
              vertex 0 1 0
            endloop
          endfacet
        endsolid test
        """
    }
}
