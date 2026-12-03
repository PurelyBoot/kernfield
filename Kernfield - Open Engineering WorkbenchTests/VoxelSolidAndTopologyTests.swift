//
//  VoxelSolidAndTopologyTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class VoxelSolidAndTopologyTests: XCTestCase {
    func testTriangularAndCircularPatternsVaryOpeningsWithoutChangingMinimumStrut() {
        let solid = VoxelSolid(nx: 20, ny: 20, nz: 1,
                               minX: 0, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1,
                               solid: Array(repeating: true, count: 400))
        var settings = TopologyOptimizationSettings.standard
        settings.latticeStrutMillimetres = 2
        settings.geometryStyle = .triangular
        XCTAssertTrue(TopologyOptimizationPipeline.isRequiredLatticeStrut(
            index: solid.index(0, 0, 0), designSpace: solid, settings: settings
        ))
        settings.geometryStyle = .circular
        XCTAssertFalse(TopologyOptimizationPipeline.isRequiredLatticeStrut(
            index: solid.index(0, 0, 0), designSpace: solid, settings: settings
        ))
        let edge = solid.index(3, 0, 0)
        XCTAssertFalse(TopologyOptimizationPipeline.isRequiredLatticeStrut(
            index: edge, designSpace: solid, settings: settings, stressFraction: 0
        ))
        XCTAssertTrue(TopologyOptimizationPipeline.isRequiredLatticeStrut(
            index: edge, designSpace: solid, settings: settings, stressFraction: 1
        ))
    }

    func testLegacySquareLatticeSettingsMigrateToTriangularPattern() throws {
        let style = try JSONDecoder().decode(TopologyGeometryStyle.self, from: Data("\"lattice\"".utf8))
        XCTAssertEqual(style, .triangular)
    }

    func testMirroredDesignAndLoadsAreRecognized() {
        var solid = VoxelSolid(nx: 8, ny: 4, nz: 2,
                               minX: -4, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1,
                               solid: Array(repeating: true, count: 64))
        let loads = [
            FEMFaceRegion(triangleIndices: [], normalX: 0, normalY: 0, normalZ: 1,
                          centroidX: -3, centroidY: 1, centroidZ: 1, area: 1),
            FEMFaceRegion(triangleIndices: [], normalX: 0, normalY: 0, normalZ: 1,
                          centroidX: 3, centroidY: 1, centroidZ: 1, area: 1)
        ]
        XCTAssertTrue(TopologyOptimizationPipeline.approximatelyMirroredInX(solid, loadRegions: loads))
        solid.solid[solid.index(0, 0, 0)] = false
        XCTAssertFalse(TopologyOptimizationPipeline.approximatelyMirroredInX(solid, loadRegions: loads))
    }

    func testPeelingKeepsMirroredLoadCaseSymmetric() throws {
        let solid = VoxelSolid(nx: 8, ny: 4, nz: 2,
                               minX: -4, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1,
                               solid: Array(repeating: true, count: 64))
        let loads = [
            FEMFaceRegion(triangleIndices: [], normalX: 0, normalY: 0, normalZ: 1,
                          centroidX: -3, centroidY: 1, centroidZ: 1, area: 1),
            FEMFaceRegion(triangleIndices: [], normalX: 0, normalY: 0, normalZ: 1,
                          centroidX: 3, centroidY: 1, centroidZ: 1, area: 1)
        ]
        var settings = TopologyOptimizationSettings.standard
        settings.geometryStyle = .stressGuided
        settings.maxIterations = 8
        let result = try TopologyOptimizationPipeline.run(
            designSpace: solid, settings: settings, yieldStrengthPa: 100e6,
            femNodes: [FEMNodalResults.Node(id: 1, position: .zero,
                                            displacement: .zero, vonMises: 0)],
            loadRegions: loads, mirrorEqualLoads: true,
            onProgress: { _, _ in }
        )
        for z in 0..<solid.nz {
            for y in 0..<solid.ny {
                for x in 0..<solid.nx {
                    XCTAssertEqual(result.densities[solid.index(x, y, z)],
                                   result.densities[solid.index(solid.nx - 1 - x, y, z)])
                }
            }
        }
    }

    func testTriangularOpeningsGetLargerAwayFromLoads() {
        let solid = VoxelSolid(nx: 200, ny: 80, nz: 1,
                               minX: 0, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1,
                               solid: Array(repeating: true, count: 16_000))
        var settings = TopologyOptimizationSettings.standard
        settings.geometryStyle = .triangular
        settings.latticeStrutMillimetres = 2
        let centers = [SIMD2<Double>(20, 40)]
        func strutCount(xRange: Range<Int>) -> Int {
            (20..<60).reduce(0) { count, y in
                count + xRange.reduce(0) { row, x in
                    row + (TopologyOptimizationPipeline.isRequiredLatticeStrut(
                        index: solid.index(x, y, 0), designSpace: solid,
                        settings: settings, loadCenters: centers
                    ) ? 1 : 0)
                }
            }
        }
        XCTAssertLessThan(strutCount(xRange: 140..<180), strutCount(xRange: 0..<40))
    }

    func testTopologyExportPreservesExactKeptVoxelFaces() throws {
        let solid = VoxelSolid(nx: 2, ny: 2, nz: 2,
                               minX: 0, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1,
                               solid: Array(repeating: true, count: 8))
        let shell = try TopologyResultExport.exportShellMesh(from: solid)
        XCTAssertEqual(shell.boundingBox.maxZ, 2, accuracy: 1e-6)
        XCTAssertTrue(stride(from: 2, to: shell.vertices.count, by: 3).contains {
            abs(shell.vertices[$0] - 2) < 1e-6
        })
    }

    func testVoxelShellTrianglesFaceOutward() throws {
        let solid = VoxelSolid(nx: 1, ny: 1, nz: 1,
                               minX: 0, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1, solid: [true])
        let shell = try GCodeToolpathReconstructor.voxelShellSTL(solid)
        var signedVolume = 0.0
        for t in 0..<shell.triangleCount {
            func v(_ corner: Int) -> (Double, Double, Double) {
                let index = Int(shell.indices[t * 3 + corner]) * 3
                return (Double(shell.vertices[index]), Double(shell.vertices[index + 1]),
                        Double(shell.vertices[index + 2]))
            }
            let a = v(0), b = v(1), c = v(2)
            signedVolume += (a.0 * (b.1 * c.2 - b.2 * c.1)
                + a.1 * (b.2 * c.0 - b.0 * c.2)
                + a.2 * (b.0 * c.1 - b.1 * c.0)) / 6
        }
        XCTAssertEqual(signedVolume, 1, accuracy: 1e-6)
    }

    func testTopologyExportClosesDiagonalEdgeContacts() {
        var cells = Array(repeating: false, count: 8)
        cells[0] = true
        cells[3] = true
        let solid = VoxelSolid(nx: 2, ny: 2, nz: 2,
                               minX: 0, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1, solid: cells)
        let repaired = TopologyResultExport.keptSolid(
            designSpace: solid, densities: cells.map { $0 ? 1 : 0 }
        )
        XCTAssertEqual(repaired.solidCellCount, 3)

        cells[0] = false; cells[3] = false
        cells[1] = true; cells[2] = true
        let opposite = VoxelSolid(nx: 2, ny: 2, nz: 2,
                                  minX: 0, minY: 0, minZ: 0,
                                  dx: 1, dy: 1, dz: 1, solid: cells)
        XCTAssertEqual(TopologyResultExport.keptSolid(
            designSpace: opposite, densities: cells.map { $0 ? 1 : 0 }
        ).solidCellCount, 3)
    }

    func testProtectedConnectivityRejectsSeveredBridge() {
        XCTAssertFalse(TopologyOptimizationPipeline.preservesProtectedConnectivity(
            original: [true, true, true], candidate: [true, false, true],
            protected: [true, false, true], nx: 3, ny: 1, nz: 1))
        XCTAssertTrue(TopologyOptimizationPipeline.preservesProtectedConnectivity(
            original: [true, true, true], candidate: [true, true, true],
            protected: [true, false, true], nx: 3, ny: 1, nz: 1))
    }

    func testProtectedConnectivityAllowsAlreadySeparateBodies() {
        XCTAssertTrue(TopologyOptimizationPipeline.preservesProtectedConnectivity(
            original: [true, false, true], candidate: [true, false, true],
            protected: [true, false, true], nx: 3, ny: 1, nz: 1))
    }

    func testVoxelSolidCodableRoundTrip() throws {
        var flags = [Bool](repeating: false, count: 27)
        flags[0] = true
        flags[13] = true
        flags[26] = true
        let solid = VoxelSolid(
            nx: 3, ny: 3, nz: 3,
            minX: 1, minY: 2, minZ: 3,
            dx: 0.5, dy: 0.5, dz: 0.5,
            solid: flags
        )
        let data = try JSONEncoder().encode(solid)
        let decoded = try JSONDecoder().decode(VoxelSolid.self, from: data)
        XCTAssertEqual(decoded, solid)
        XCTAssertEqual(decoded.solidCellCount, 3)
    }

    func testVoxelSolidStoreSidecarRoundTrip() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVoxelStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let stl = temporary.appendingPathComponent("part.stl")
        try "solid empty\nendsolid empty\n".write(to: stl, atomically: true, encoding: .utf8)

        let solid = VoxelSolid(
            nx: 2, ny: 1, nz: 1,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: [true, false]
        )
        let written = try VoxelSolidStore.write(solid, nextToSTL: stl)
        XCTAssertTrue(written.path.hasSuffix(".voxels.json"))
        let loaded = try VoxelSolidStore.load(from: written)
        XCTAssertEqual(loaded, solid)
        XCTAssertEqual(VoxelSolidStore.loadIfPresent(nextToSTL: stl), solid)
    }

    func testCaseBuilderUsesPrebuiltVoxelSolid() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldPrebuiltVoxel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let stlURL = temporary.appendingPathComponent("shell.stl")
        try minimalASCIISTL.write(to: stlURL, atomically: true, encoding: .utf8)

        let mount = temporary.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)

        let solid = VoxelSolid(
            nx: 2, ny: 2, nz: 2,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: Array(repeating: true, count: 8)
        )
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
            caseName: "Direct Voxel",
            macRoot: mount.path,
            stlPath: stlURL.path,
            settings: settings,
            material: material,
            boundingBox: STLBoundingBox(minX: 0, maxX: 2, minY: 0, maxY: 2, minZ: 0, maxZ: 2),
            prebuiltSolid: solid
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("mesh.msh").path))
        let manifestData = try Data(contentsOf: caseURL.appendingPathComponent("kernfield-fem.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(CalculiXCaseManifest.self, from: manifestData)
        XCTAssertEqual(manifest.meshSource, "voxel")
    }

    func testCaseBuilderRemeshesWhenRequestedCellsAreFinerThanPrebuiltSolid() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVoxelRefinement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let coarse = VoxelSolid(nx: 4, ny: 4, nz: 4,
                                minX: 0, minY: 0, minZ: 0,
                                dx: 2, dy: 2, dz: 2,
                                solid: Array(repeating: true, count: 64))
        let bounds = STLBoundingBox(minX: 0, maxX: 8, minY: 0, maxY: 8, minZ: 0, maxZ: 8)
        let source = temporary.appendingPathComponent("source.stl")
        try STLMeshPrep.writeVoxelShellBinarySTL(solid: coarse, sourceBounds: bounds, to: source)
        let material = EngineeringMaterial(name: "Test Al", category: .metals,
                                           family: "Aluminium", densityKgM3: 2700,
                                           youngsModulusPa: 70e9, poissonsRatio: 0.33)
        let settings = FEMAnalysisSettings(backend: .calculix, materialID: material.id,
                                           elementSizeMillimetres: 1, elementOrder: .first,
                                           gravityMagnitude: 9.81)
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "refined", macRoot: temporary.path, stlPath: source.path,
            settings: settings, material: material, boundingBox: bounds,
            prebuiltSolid: coarse
        )
        let refined = try XCTUnwrap(VoxelSolidStore.loadIfPresent(
            nextToSTL: caseURL.appendingPathComponent("geometry.stl")
        ))
        XCTAssertLessThanOrEqual(refined.effectiveCellMillimetres, 1.05)
        XCTAssertGreaterThan(refined.solidCellCount, coarse.solidCellCount)
    }

    func testTopologyOptimizationPeelsLowStressSkin() throws {
        let solid = VoxelSolid(
            nx: 5, ny: 1, nz: 1,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: [true, true, true, true, true]
        )
        // Positions in metres (FEM convention); voxels are mm → ×1000.
        let nodes: [FEMNodalResults.Node] = (0..<5).map { i in
            FEMNodalResults.Node(
                id: i + 1,
                position: SIMD3(Double(i) * 0.001 + 0.0005, 0.0005, 0.0005),
                displacement: .zero,
                vonMises: i == 0 || i == 4 ? 1e6 : 80e6 // tips underused, middle hot
            )
        }
        var settings = TopologyOptimizationSettings.standard
        settings.geometryStyle = .stressGuided // Isolate the stress-peel behavior under test.
        settings.safetyFactor = 1.0
        settings.underutilizedThreshold = 0.3 // cut at 0.3 * 100e6 = 30e6 → tips at 1e6 peel
        let result = try TopologyOptimizationPipeline.run(
            designSpace: solid,
            settings: settings,
            yieldStrengthPa: 100e6,
            femNodes: nodes,
            onProgress: { _, _ in }
        )
        let kept = (0..<5).filter { result.densities[$0] >= 0.5 }
        XCTAssertFalse(kept.contains(0))
        XCTAssertFalse(kept.contains(4))
        XCTAssertTrue(kept.contains(2))
        XCTAssertEqual(result.densities.filter { $0 >= 0.5 }.count, kept.count)
        XCTAssertGreaterThan(result.volumeFractionAchieved, 0.3)
        XCTAssertLessThan(result.volumeFractionAchieved, 1.0)
        let mesh = try TopologyOptimizationPipeline.previewMesh(from: result)
        XCTAssertFalse(mesh.vertices.isEmpty)
        XCTAssertEqual(mesh.scalarLabel, "Original σ / σallow")
    }

    func testProtectiveRadiusRetainsCellsNearHighOriginalStress() throws {
        let solid = VoxelSolid(
            nx: 5, ny: 1, nz: 1,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: Array(repeating: true, count: 5)
        )
        let nodes: [FEMNodalResults.Node] = (0..<5).map { i in
            FEMNodalResults.Node(
                id: i + 1,
                position: SIMD3(Double(i) * 0.001 + 0.0005, 0.0005, 0.0005),
                displacement: .zero,
                vonMises: i == 2 ? 80e6 : 1e6
            )
        }
        var settings = TopologyOptimizationSettings.standard
        settings.geometryStyle = .stressGuided // Protective-radius test, independent of lattice constraints.
        settings.safetyFactor = 1
        settings.underutilizedThreshold = 0.3
        let unprotected = try TopologyOptimizationPipeline.run(
            designSpace: solid, settings: settings, yieldStrengthPa: 100e6,
            femNodes: nodes, onProgress: { _, _ in }
        )
        settings.filterRadiusMillimetres = 1
        let protected = try TopologyOptimizationPipeline.run(
            designSpace: solid, settings: settings, yieldStrengthPa: 100e6,
            femNodes: nodes, onProgress: { _, _ in }
        )
        XCTAssertGreaterThan(protected.volumeFractionAchieved, unprotected.volumeFractionAchieved)
        XCTAssertEqual(protected.originalStressPa[2], 80e6, accuracy: 1)
        XCTAssertTrue(protected.densities.allSatisfy { $0 == 0 || $0 == 1 })
        let report = TopologyResultExport.reportCSV(result: protected, settings: settings)
        XCTAssertTrue(report.contains("validation,requires_new_FEM_mesh_and_solve"))
        XCTAssertTrue(report.contains("protective_radius_requested,1.0000,mm"))
    }

    func testTopologyOptimizationKeepsFrozenBoundaryVoxels() throws {
        // ── tip ── mid ── mid ── mid ── tip ── (1D bar)
        let solid = VoxelSolid(
            nx: 5, ny: 1, nz: 1,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: [true, true, true, true, true]
        )
        let nodes: [FEMNodalResults.Node] = (0..<5).map { i in
            FEMNodalResults.Node(
                id: i + 1,
                position: SIMD3(Double(i) * 0.001 + 0.0005, 0.0005, 0.0005),
                displacement: .zero,
                vonMises: 1e6 // all underused vs 30 MPa cut
            )
        }
        var settings = TopologyOptimizationSettings.standard
        settings.safetyFactor = 1.0
        settings.underutilizedThreshold = 0.3
        // Freeze both tips as if they were load + support faces.
        let regions = [
            FEMFaceRegion(
                triangleIndices: [],
                normalX: 0, normalY: 0, normalZ: 1,
                centroidX: 0.5, centroidY: 0.5, centroidZ: 0.5,
                area: 1
            ),
            FEMFaceRegion(
                triangleIndices: [],
                normalX: 0, normalY: 0, normalZ: 1,
                centroidX: 4.5, centroidY: 0.5, centroidZ: 0.5,
                area: 1
            )
        ]
        let result = try TopologyOptimizationPipeline.run(
            designSpace: solid,
            settings: settings,
            yieldStrengthPa: 100e6,
            femNodes: nodes,
            frozenRegions: regions,
            stlMesh: nil,
            freezeMinZ: false,
            freezeGravityTop: false,
            freezeDilateCells: 0,
            onProgress: { _, _ in }
        )
        XCTAssertGreaterThanOrEqual(result.densities[0], 0.5, "load/support tip must stay")
        XCTAssertGreaterThanOrEqual(result.densities[4], 0.5, "load/support tip must stay")
        XCTAssertTrue(result.notes.contains("froze"), result.notes)
    }

    func testTopologyOptimizationRefusesOverloadedPart() throws {
        let solid = VoxelSolid(
            nx: 2, ny: 1, nz: 1,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: [true, true]
        )
        let nodes = [
            FEMNodalResults.Node(id: 1, position: SIMD3(0.0005, 0.0005, 0.0005), displacement: .zero, vonMises: 200e6),
            FEMNodalResults.Node(id: 2, position: SIMD3(0.0015, 0.0005, 0.0005), displacement: .zero, vonMises: 180e6)
        ]
        var settings = TopologyOptimizationSettings.standard
        settings.safetyFactor = 2.0 // allowable = 50 MPa
        XCTAssertThrowsError(
            try TopologyOptimizationPipeline.run(
                designSpace: solid,
                settings: settings,
                yieldStrengthPa: 100e6,
                femNodes: nodes,
                onProgress: { _, _ in }
            )
        ) { error in
            guard case let TopologyOptimizationError.alreadyOverAllowable(peak, allowable, position, overloaded, total) = error else {
                return XCTFail("expected alreadyOverAllowable, got \(error)")
            }
            XCTAssertEqual(peak, 200e6)
            XCTAssertEqual(allowable, 50e6)
            XCTAssertEqual(position.x, 0.0005)
            XCTAssertEqual(overloaded, 2)
            XCTAssertEqual(total, 2)
            XCTAssertTrue(error.localizedDescription.contains("(0.5, 0.5, 0.5) mm"))
        }
    }

    func testTopologySettingsMigratesOldVolumeFractionJSON() throws {
        let json = """
        {"objective":"maximizeStiffness","volumeFraction":0.35,"filterRadiusMillimetres":2,"simpPenalty":3,"maxIterations":80}
        """.data(using: .utf8)!
        let settings = try JSONDecoder().decode(TopologyOptimizationSettings.self, from: json)
        XCTAssertEqual(settings.objective, .stressLimitedWeight)
        XCTAssertEqual(settings.safetyFactor, 1.5, accuracy: 1e-9)
    }

    func testTopologyExportKeptSolidAndSmoothedShell() throws {
        let solid = VoxelSolid(
            nx: 4, ny: 4, nz: 4,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: Array(repeating: true, count: 64)
        )
        var densities = [Float](repeating: 0, count: 64)
        for z in 1..<3 {
            for y in 1..<3 {
                for x in 1..<3 {
                    densities[(z * 4 + y) * 4 + x] = 1
                }
            }
        }
        let kept = TopologyResultExport.keptSolid(designSpace: solid, densities: densities)
        XCTAssertGreaterThan(kept.solidCellCount, 0)
        XCTAssertLessThan(kept.solidCellCount, solid.solidCellCount)
        let mesh = try TopologyResultExport.smoothedShellMesh(from: kept, smoothing: .light)
        XCTAssertGreaterThan(mesh.triangleCount, 0)
    }

    func testSmoothedExportKeepsOriginalOuterCorners() throws {
        var solid = VoxelSolid(nx: 5, ny: 5, nz: 5,
                               minX: 0, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1,
                               solid: Array(repeating: true, count: 125))
        let original = solid
        solid.solid[solid.index(2, 2, 2)] = false
        let raw = try TopologyResultExport.exportShellMesh(from: solid)
        let smooth = try TopologyResultExport.smoothedShellMesh(from: solid, preserving: original)
        // The smooth iso-surface differs from the voxel faces but stays in the domain.
        XCTAssertGreaterThan(smooth.triangleCount, 0)
        XCTAssertNotEqual(smooth.vertices, raw.vertices)
        XCTAssertTrue(stride(from: 0, to: smooth.vertices.count, by: 3).contains {
            smooth.vertices[$0] == 0 && smooth.vertices[$0 + 1] == 0 && smooth.vertices[$0 + 2] == 0
        })
        XCTAssertEqual(smooth.boundingBox.maxX, 5, accuracy: 1e-6)
    }

    func testTopologySendToFEMRemeshesSmoothedSTL() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSmoothedFEM-\(UUID().uuidString)", isDirectory: true)
        let bundle = temporary.appendingPathComponent("test.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let original = VoxelSolid(nx: 4, ny: 4, nz: 4,
                                  minX: 0, minY: 0, minZ: 0,
                                  dx: 1, dy: 1, dz: 1,
                                  solid: Array(repeating: true, count: 64))
        var densities = [Float](repeating: 1, count: 64)
        densities[original.index(1, 1, 1)] = 0
        let written = try TopologyResultExport.writeIntoProject(
            designSpace: original, densities: densities,
            projectBundleURL: bundle, projectName: "test"
        )
        let raw = try TopologyResultExport.exportShellMesh(
            from: TopologyResultExport.keptSolid(designSpace: original, densities: densities)
        )
        XCTAssertGreaterThan(written.mesh.triangleCount, 0)
        XCTAssertNotEqual(written.mesh.vertices, raw.vertices)
        XCTAssertNil(VoxelSolidStore.loadIfPresent(nextToSTL: written.stlURL))

        let material = EngineeringMaterial(name: "Test Al", category: .metals,
                                           family: "Aluminium", densityKgM3: 2700,
                                           youngsModulusPa: 70e9, poissonsRatio: 0.33)
        let settings = FEMAnalysisSettings(backend: .calculix, materialID: material.id,
                                           elementSizeMillimetres: 1, elementOrder: .first,
                                           gravityMagnitude: 9.81)
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "smoothed-topology", macRoot: temporary.path,
            stlPath: written.stlURL.path, settings: settings, material: material,
            boundingBox: written.mesh.boundingBox, prebuiltSolid: nil
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("mesh.msh").path))
        XCTAssertNotNil(VoxelSolidStore.loadIfPresent(nextToSTL: caseURL.appendingPathComponent("geometry.stl")))
    }

}

private let minimalASCIISTL = """
solid cube
  facet normal 0 0 1
    outer loop
      vertex 0 0 0
      vertex 1 0 0
      vertex 0 1 0
    endloop
  endfacet
endsolid cube
"""
