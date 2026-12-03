import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class FEMResultAssessmentTests: XCTestCase {
    private func assess(peak: Double, p95: Double, displacement: Double = 1e-4, extent: Double = 0.1, yield: Double? = 250e6, target: Double = 1.5) -> FEMResultAssessment {
        FEMResultAssessment.evaluate(peakVonMisesPa: peak, typicalVonMisesPa: p95, maxDisplacementMetres: displacement,
                                     modelExtentMetres: extent, yieldStrengthPa: yield, designSafetyFactor: target)
    }

    func testSafeDesignPasses() {
        let result = assess(peak: 100e6, p95: 80e6)
        XCTAssertEqual(result.verdict, .pass)
        XCTAssertEqual(result.minimumSafetyFactor!, 2.5, accuracy: 1e-9)
        XCTAssertEqual(result.typicalSafetyFactor!, 250.0 / 80, accuracy: 1e-9)
    }

    func testLocalPeakOnlyAsksForReviewAndFlagsSingularity() {
        let result = assess(peak: 400e6, p95: 60e6)
        XCTAssertEqual(result.verdict, .review)
        XCTAssertEqual(result.checks.first { $0.id == "singularity" }?.state, .warning)
    }

    func testYieldingDesignFails() {
        XCTAssertEqual(assess(peak: 400e6, p95: 300e6).verdict, .fail)
        XCTAssertEqual(assess(peak: 200e6, p95: 190e6).verdict, .fail)
    }

    func testLargeDisplacementLeavesLinearTheory() {
        XCTAssertEqual(assess(peak: 50e6, p95: 40e6, displacement: 0.008).checks.first { $0.id == "displacement" }?.state, .warning)
        XCTAssertEqual(assess(peak: 50e6, p95: 40e6, displacement: 0.05).verdict, .fail)
    }

    func testMissingYieldCannotPass() {
        XCTAssertEqual(assess(peak: 50e6, p95: 40e6, yield: nil).verdict, .review)
    }

    func testReadinessFlagsMissingSupportAndCase() {
        var settings = FEMAnalysisSettings.standard
        settings.autoFixMinZ = false
        settings.surfaceSupports = []
        let checks = FEMValidation.readiness(hasGeometry: true, material: nil, settings: settings, hasCase: false)
        XCTAssertEqual(checks.first { $0.id == "supports" }?.state, .fail)
        XCTAssertEqual(checks.first { $0.id == "material" }?.state, .fail)
        XCTAssertEqual(checks.first { $0.id == "case" }?.state, .fail)
    }
}

final class TopologyRunHistoryTests: XCTestCase {
    private func record(_ number: Int, kept: Double, sf: Double = 1.5) -> TopologyRunRecord {
        let solid = VoxelSolid(nx: 1, ny: 1, nz: 1, minX: 0, minY: 0, minZ: 0, dx: 1, dy: 1, dz: 1, solid: [true])
        let result = TopologyOptimizationResult(densities: [1], originalStressPa: [0], solid: solid, volumeFractionAchieved: kept,
                                                allowableStressPa: 1, peakStressKeptPa: 0, safetyFactor: sf, iterations: 3, notes: "")
        var settings = TopologyOptimizationSettings.standard
        settings.safetyFactor = sf
        return TopologyRunRecord(number: number, settings: settings, result: result)
    }

    func testVerificationIsLinkedToTheSentRunAndBestIsLightestPassing() {
        var history: [TopologyRunRecord] = []
        var first = record(1, kept: 0.8); first.sentGeometryRelativePath = "geometry/a.stl"
        var second = record(2, kept: 0.6); second.sentGeometryRelativePath = "geometry/b.stl"
        TopologyRunHistory.append(first, to: &history)
        TopologyRunHistory.append(second, to: &history)
        XCTAssertTrue(TopologyRunHistory.recordVerification(geometryRelativePath: "geometry/a.stl", peakVonMisesPa: 100e6, yieldStrengthPa: 250e6, in: &history))
        XCTAssertTrue(TopologyRunHistory.recordVerification(geometryRelativePath: "geometry/b.stl", peakVonMisesPa: 200e6, yieldStrengthPa: 250e6, in: &history))
        XCTAssertEqual(history[0].verifiedSafetyFactor!, 2.5, accuracy: 1e-9)
        XCTAssertEqual(history[1].verificationRatio!, 1.25 / 1.5, accuracy: 1e-9)
        // Run 2 removes more but fails its target, so run 1 is the best verified one.
        XCTAssertEqual(TopologyRunHistory.bestVerified(history)?.number, 1)
        XCTAssertFalse(TopologyRunHistory.recordVerification(geometryRelativePath: "geometry/other.stl", peakVonMisesPa: 1, yieldStrengthPa: 1, in: &history))
    }

    func testHistoryIsBounded() {
        var history: [TopologyRunRecord] = []
        for n in 1...12 { TopologyRunHistory.append(record(n, kept: 0.5), to: &history) }
        XCTAssertEqual(history.count, TopologyRunHistory.limit)
        XCTAssertEqual(history.first?.number, 12 - TopologyRunHistory.limit + 1)
    }
}

final class TopologySurfaceQualityTests: XCTestCase {
    /// A 12×12×2 plate with a square opening: the opening's rim on the top face
    /// must round off within the face while the face itself stays flat.
    func testOpeningRimRoundsWithinOriginalFace() throws {
        let n = 12, h = 2
        let original = VoxelSolid(nx: n, ny: n, nz: h, minX: 0, minY: 0, minZ: 0, dx: 1, dy: 1, dz: 1,
                                  solid: Array(repeating: true, count: n * n * h))
        var solid = original
        for z in 0..<h { for y in 4..<8 { for x in 4..<8 { solid.solid[solid.index(x, y, z)] = false } } }
        let mesh = try TopologyResultExport.smoothedShellMesh(from: solid, preserving: original)
        let points = stride(from: 0, to: mesh.vertices.count, by: 3).map { SIMD3(mesh.vertices[$0], mesh.vertices[$0 + 1], mesh.vertices[$0 + 2]) }
        // Every vertex stays inside the original block and the faces stay flat.
        XCTAssertTrue(points.allSatisfy { $0.z >= -1e-5 && $0.z <= Float(h) + 1e-5 })
        XCTAssertEqual(mesh.boundingBox.maxX, Double(n), accuracy: 1e-5)
        // Rim vertices on the top face slid in-plane: the hole corners are rounded.
        let rimCorner = points.filter { abs($0.z - Float(h)) < 1e-5 && abs($0.x - 4) < 0.6 && abs($0.y - 4) < 0.6 }
        XCTAssertFalse(rimCorner.isEmpty)
        XCTAssertTrue(rimCorner.contains { simd_distance(SIMD2($0.x, $0.y), SIMD2(4, 4)) > 0.05 })
        XCTAssertTrue(points.contains { abs($0.z - Float(h)) < 1e-5 && $0.x > 3.5 && $0.x < 8.5 && $0.y > 3.5 && $0.y < 8.5 && abs($0.x.rounded() - $0.x) > 0.05 && abs(($0.x * 2).rounded() - $0.x * 2) > 0.05 })
        // Original outer corners stay exact.
        XCTAssertTrue(points.contains { $0 == SIMD3(0, 0, 0) })
    }
}

final class FaceClusteringRobustnessTests: XCTestCase {
    private func mesh(_ points: [SIMD3<Float>], _ triangles: [(Int, Int, Int)]) -> STLMesh {
        let xs = points.map { Double($0.x) }, ys = points.map { Double($0.y) }, zs = points.map { Double($0.z) }
        return STLMesh(
            boundingBox: STLBoundingBox(minX: xs.min()!, maxX: xs.max()!, minY: ys.min()!, maxY: ys.max()!, minZ: zs.min()!, maxZ: zs.max()!),
            vertices: points.flatMap { [$0.x, $0.y, $0.z] },
            indices: triangles.flatMap { [UInt32($0.0), UInt32($0.1), UInt32($0.2)] }
        )
    }

    /// The right half of a square is split at the middle of the shared edge (a
    /// T-junction). Edge adjacency alone cannot cross it; the whole face must be found.
    func testPlanarFaceAcrossTJunction() {
        let p: [SIMD3<Float>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [2, 0, 0], [2, 1, 0], [1, 0.5, 0]]
        let triangles = [(0, 1, 2), (0, 2, 3), (1, 4, 6), (4, 5, 6), (6, 5, 2)]
        let region = STLFaceClusterer.region(from: mesh(p, triangles), seedTriangleIndex: 0)
        XCTAssertEqual(region?.triangleIndices.count, 5)
    }

    /// A finely tessellated cylinder wall: tangent selection takes the full wall
    /// and stops at the cap edges; planar selection would cut it at 35°.
    func testTangentSelectionTakesWholeCylinderWall() {
        var points: [SIMD3<Float>] = []
        var triangles: [(Int, Int, Int)] = []
        let segments = 36
        for k in 0..<segments {
            let a = Float(k) / Float(segments) * 2 * .pi
            points.append([cos(a) * 10, sin(a) * 10, 0])
            points.append([cos(a) * 10, sin(a) * 10, 20])
        }
        let bottom = points.count; points.append([0, 0, 0])
        let top = points.count; points.append([0, 0, 20])
        for k in 0..<segments {
            let i = 2 * k, j = 2 * ((k + 1) % segments)
            triangles.append((i, j, j + 1)); triangles.append((i, j + 1, i + 1))
            triangles.append((bottom, j, i)); triangles.append((top, i + 1, j + 1))
        }
        let shape = mesh(points, triangles)
        let wall = STLFaceClusterer.region(from: shape, seedTriangleIndex: 0, featureAngleDegrees: 35, maxTriangles: 10_000, selection: .tangent)
        XCTAssertEqual(wall?.triangleIndices.count, 2 * segments)
        let planar = STLFaceClusterer.region(from: shape, seedTriangleIndex: 0)
        XCTAssertLessThan(planar?.triangleIndices.count ?? 0, 2 * segments)
    }
}

final class TopologySmoothSurfaceTests: XCTestCase {
    private func voxelized(_ n: Int, inside: (SIMD3<Double>) -> Bool) -> VoxelSolid {
        var solid = VoxelSolid(nx: n, ny: n, nz: n, minX: 0, minY: 0, minZ: 0, dx: 1, dy: 1, dz: 1, solid: Array(repeating: false, count: n * n * n))
        for z in 0..<n { for y in 0..<n { for x in 0..<n where inside(SIMD3(Double(x) + 0.5, Double(y) + 0.5, Double(z) + 0.5)) {
            solid.solid[solid.index(x, y, z)] = true
        } } }
        return solid
    }

    private func openEdges(_ mesh: STLMesh) -> Int {
        var uses: [UInt64: Int] = [:]
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            for k in 0..<3 {
                let a = UInt64(mesh.indices[t + k]), b = UInt64(mesh.indices[t + (k + 1) % 3])
                uses[min(a, b) << 32 | max(a, b), default: 0] += 1
            }
        }
        return uses.values.filter { $0 != 2 }.count
    }

    /// Spread of the vertex distances from the centre: terraces give a large spread.
    private func radialSpread(_ mesh: STLMesh, centre: SIMD3<Float>) -> (mean: Float, deviation: Float) {
        let radii = stride(from: 0, to: mesh.vertices.count, by: 3).map { simd_distance(SIMD3(mesh.vertices[$0], mesh.vertices[$0 + 1], mesh.vertices[$0 + 2]), centre) }
        let mean = radii.reduce(0, +) / Float(radii.count)
        let variance = radii.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(radii.count)
        return (mean, variance.squareRoot())
    }

    func testVoxelSphereBecomesSmoothClosedSurfaceWithSameVolume() throws {
        let centre = SIMD3<Double>(12, 12, 12)
        let sphere = voxelized(24) { simd_distance($0, centre) <= 9 }
        let result = try TopologySmoothSurface.build(from: sphere, original: nil, smoothing: .strong)
        XCTAssertEqual(openEdges(result.mesh), 0)
        XCTAssertLessThan(abs(result.volumeDeviation), 0.01)
        let smooth = radialSpread(result.mesh, centre: SIMD3<Float>(centre))
        let voxels = radialSpread(try TopologyResultExport.exportShellMesh(from: sphere), centre: SIMD3<Float>(centre))
        XCTAssertEqual(smooth.mean, 9, accuracy: 0.4)
        // The voxel staircase scatters the radius by ~0.3 cells; the smooth surface far less.
        XCTAssertLessThan(smooth.deviation, voxels.deviation * 0.35)
        XCTAssertLessThan(smooth.deviation, 0.08)
    }

    func testCylinderKeepsFlatEndFacesOfTheDesignDomain() throws {
        let n = 20
        let domain = VoxelSolid(nx: n, ny: n, nz: n, minX: 0, minY: 0, minZ: 0, dx: 1, dy: 1, dz: 1, solid: Array(repeating: true, count: n * n * n))
        let cylinder = voxelized(n) { hypot($0.x - 10, $0.y - 10) <= 7 }
        let result = try TopologySmoothSurface.build(from: cylinder, original: domain, smoothing: .strong)
        XCTAssertEqual(openEdges(result.mesh), 0)
        XCTAssertLessThan(abs(result.volumeDeviation), 0.01)
        let points = stride(from: 0, to: result.mesh.vertices.count, by: 3).map { SIMD3(result.mesh.vertices[$0], result.mesh.vertices[$0 + 1], result.mesh.vertices[$0 + 2]) }
        // The end faces lie on the domain's top and bottom and stay exactly flat.
        XCTAssertEqual(result.mesh.boundingBox.minZ, 0, accuracy: 1e-6)
        XCTAssertEqual(result.mesh.boundingBox.maxZ, Double(n), accuracy: 1e-6)
        XCTAssertTrue(points.contains { $0.z == 0 } && points.contains { $0.z == Float(n) })
        // Mid-height wall radius is round, not stepped.
        let wall = points.filter { $0.z > 5 && $0.z < 15 }.map { hypot($0.x - 10, $0.y - 10) }
        let mean = wall.reduce(0, +) / Float(wall.count)
        let spread = (wall.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(wall.count)).squareRoot()
        XCTAssertLessThan(spread, 0.12)
    }

    /// Thin struts of a lattice must survive smoothing, not dissolve.
    func testTwoVoxelStrutSurvives() throws {
        let strut = voxelized(16) { $0.x > 3 && $0.x < 13 && $0.y > 7 && $0.y < 9 && $0.z > 7 && $0.z < 9 }
        let result = try TopologySmoothSurface.build(from: strut, original: nil, smoothing: .strong)
        XCTAssertEqual(openEdges(result.mesh), 0)
        XCTAssertLessThan(abs(result.volumeDeviation), 0.02)
        XCTAssertGreaterThan(result.mesh.boundingBox.maxX - result.mesh.boundingBox.minX, 8)
    }

    func testOffKeepsTheVoxelBoundary() throws {
        let block = voxelized(6) { $0.x < 4 }
        let off = try TopologyResultExport.smoothedShellMesh(from: block, smoothing: .off)
        let raw = try TopologyResultExport.exportShellMesh(from: block)
        XCTAssertEqual(off.triangleCount, raw.triangleCount)
    }
}
