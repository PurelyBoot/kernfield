//
//  TopologyReferenceCaseTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Topo-Opt reference cases (docs/VALIDATION.md). The optimiser removes
//  material below a fraction of the allowable stress, so for closed-form stress
//  fields the retained volume is known exactly; the smooth export surface must
//  keep the volume of the shape it approximates.
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class TopologyReferenceCaseTests: XCTestCase {
    /// 100 × 10 × 10 mm bar along x in 2 mm voxels.
    private func bar() -> VoxelSolid {
        VoxelSolid(nx: 50, ny: 5, nz: 5, minX: 0, minY: -5, minZ: -5, dx: 2, dy: 2, dz: 2,
                   solid: [Bool](repeating: true, count: 50 * 5 * 5))
    }

    /// Stress samples at the voxel centres (metres, pascal).
    private func nodes(_ solid: VoxelSolid, stress: (Double) -> Double) -> [FEMNodalResults.Node] {
        var result: [FEMNodalResults.Node] = []
        for z in 0..<solid.nz {
            for y in 0..<solid.ny {
                for x in 0..<solid.nx {
                    let p = SIMD3(solid.minX + (Double(x) + 0.5) * solid.dx, solid.minY + (Double(y) + 0.5) * solid.dy,
                                  solid.minZ + (Double(z) + 0.5) * solid.dz)
                    result.append(.init(id: result.count + 1, position: p / 1000, displacement: .zero, vonMises: stress(p.x)))
                }
            }
        }
        return result
    }

    private func settings(threshold: Double) -> TopologyOptimizationSettings {
        var settings = TopologyOptimizationSettings.standard
        settings.safetyFactor = 1
        settings.underutilizedThreshold = threshold
        settings.filterRadiusMillimetres = 0
        settings.geometryStyle = .stressGuided
        settings.maxIterations = 400
        return settings
    }

    private func run(_ stress: (Double) -> Double, threshold: Double) throws -> TopologyOptimizationResult {
        let solid = bar()
        return try TopologyOptimizationPipeline.run(
            designSpace: solid, settings: settings(threshold: threshold), yieldStrengthPa: 300e6,
            femNodes: nodes(solid, stress: stress), onProgress: { _, _ in }
        )
    }

    /// Fully stressed bar (uniform σ = 0.8 σ_allow, threshold 0.4): nothing is underused, V/V₀ = 1. Tolerance 0.
    func testFullyStressedBarKeepsAllMaterial() throws {
        let result = try run({ _ in 240e6 }, threshold: 0.4)
        XCTAssertEqual(result.volumeFractionAchieved, 1, accuracy: 1e-12)
    }

    /// Cantilever stress envelope σ(x) = σ_allow·(L − x)/L with threshold 0.4: material
    /// with x > 0.6 L is underused, so V/V₀ = 0.6. Tolerance 1 % (one voxel layer is 2 %).
    func testLinearStressEnvelopeRemovesTheUnderusedEnd() throws {
        let result = try run({ x in 300e6 * (100 - x) / 100 }, threshold: 0.4)
        XCTAssertLessThanOrEqual(abs(result.volumeFractionAchieved - 0.6) / 0.6, 0.01, "V/V₀ = \(result.volumeFractionAchieved)")
        XCTAssertLessThanOrEqual(result.peakStressKeptPa, 300e6)
    }

    /// Invalid input gives the documented messages instead of a result.
    func testInvalidInputIsRejectedWithAMessage() {
        let solid = bar()
        XCTAssertThrowsError(try TopologyOptimizationPipeline.run(
            designSpace: solid, settings: settings(threshold: 0.4), yieldStrengthPa: 0,
            femNodes: nodes(solid) { _ in 1e6 }, onProgress: { _, _ in })) { error in
            XCTAssertEqual(error.localizedDescription, TopologyOptimizationError.missingYieldStrength.localizedDescription)
        }
        XCTAssertThrowsError(try TopologyOptimizationPipeline.run(
            designSpace: solid, settings: settings(threshold: 0.4), yieldStrengthPa: 300e6,
            femNodes: nodes(solid) { _ in 400e6 }, onProgress: { _, _ in })) { error in
            XCTAssertTrue(error.localizedDescription.contains("MPa"))
        }
    }

    /// Settings, including preserve faces, are saved with the project.
    func testSettingsRoundTrip() throws {
        var settings = settings(threshold: 0.33)
        settings.preserveRegions = [FEMFaceRegion(triangleIndices: [1, 2], normalX: 0, normalY: 0, normalZ: 1,
                                                  centroidX: 1, centroidY: 2, centroidZ: 3, area: 4)]
        let decoded = try JSONDecoder().decode(TopologyOptimizationSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }

    /// Non-cubic voxels (2 × 1 × 1 mm), protective radius 2 mm around one hot cell:
    /// along the 1 mm axis both neighbours at 2 mm must be protected. Counting
    /// steps with the largest edge (2 mm) protected only 1 mm there.
    func testProtectiveRadiusCoversFineAxisOfNonCubicVoxels() {
        let solid = VoxelSolid(nx: 5, ny: 5, nz: 1, minX: 0, minY: 0, minZ: 0, dx: 2, dy: 1, dz: 1,
                               solid: [Bool](repeating: true, count: 25))
        var stress = [Float](repeating: 1e6, count: 25)
        stress[solid.index(2, 2, 0)] = 80e6
        let protected = TopologyOptimizationPipeline.conservativeStressNeighborhood(stress, designSpace: solid, radiusMillimetres: 2)
        XCTAssertEqual(protected[solid.index(2, 0, 0)], 80e6)
        XCTAssertEqual(protected[solid.index(2, 4, 0)], 80e6)
        XCTAssertEqual(protected[solid.index(1, 2, 0)], 80e6)
        // Never lowers stress; a zero radius is the identity.
        XCTAssertTrue(zip(protected, stress).allSatisfy { $0 >= $1 })
        XCTAssertEqual(TopologyOptimizationPipeline.conservativeStressNeighborhood(stress, designSpace: solid, radiusMillimetres: 0), stress)
    }

    /// Voxel sphere R = 20 mm (1 mm voxels) exported with strong smoothing: V = 4/3·πR³. Tolerance 2 %.
    func testSmoothSurfaceKeepsTheSphereVolume() throws {
        let n = 46, radius = 20.0
        var flags = [Bool](repeating: false, count: n * n * n)
        for z in 0..<n {
            for y in 0..<n {
                for x in 0..<n {
                    let p = SIMD3(Double(x), Double(y), Double(z)) + 0.5 - Double(n) / 2
                    flags[(z * n + y) * n + x] = simd_length(p) < radius
                }
            }
        }
        let half = Double(n) / 2
        let sphere = VoxelSolid(nx: n, ny: n, nz: n, minX: -half, minY: -half, minZ: -half, dx: 1, dy: 1, dz: 1, solid: flags)
        let mesh = try TopologyResultExport.smoothedShellMesh(from: sphere, smoothing: .strong)
        var volume = 0.0
        for t in 0..<mesh.triangleCount {
            let p = (0..<3).map { k -> SIMD3<Double> in
                let i = Int(mesh.indices[t * 3 + k]) * 3
                return SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
            }
            volume += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
        }
        let expected = 4.0 / 3 * .pi * radius * radius * radius
        XCTAssertLessThanOrEqual(abs(abs(volume) - expected) / expected, 0.02, "V = \(volume), expected \(expected)")
    }
}
