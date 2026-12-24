//
//  TopologyBionicOptimizerTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import os
import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class TopologyBionicOptimizerTests: XCTestCase {
    private let size = SIMD3<Double>(80, 20, 40)

    private func settings(_ structure: TopologyBionicStructure = .bone) -> TopologyOptimizationSettings {
        var settings = TopologyOptimizationSettings.standard
        settings.bionicStructure = structure
        settings.maxIterations = 40
        settings.bionicMemberMillimetres = 8
        settings.bionicVolumeFraction = 0.35
        return settings
    }

    private func input(force: Double = 200) -> GenerativeDesignInput {
        GenerativeTestBox.cantilever(size: size, cell: 5, force: [0, 0, -force])
    }

    func testNewProjectsUseTheBionicStyleAndOldOnesKeepTheirs() throws {
        XCTAssertEqual(TopologyOptimizationSettings.standard.geometryStyle, .bionic)
        let old = try JSONDecoder().decode(TopologyOptimizationSettings.self, from: Data(#"{"geometryStyle":"circular"}"#.utf8))
        XCTAssertEqual(old.geometryStyle, .circular)
        XCTAssertEqual(old.bionicVolumeFraction, 0.3)
        var changed = TopologyOptimizationSettings.standard
        changed.bionicStructure = .loadPaths
        changed.bionicMemberMillimetres = 4
        XCTAssertEqual(try JSONDecoder().decode(TopologyOptimizationSettings.self, from: JSONEncoder().encode(changed)), changed)
    }

    /// The optimised layout must be clearly stiffer than the same material spread evenly
    /// (ρ³ = SIMP stiffness of a uniform field), and loads must reach the supports.
    func testMaterialFollowsTheLoadPaths() throws {
        for structure in TopologyBionicStructure.allCases {
            let result = try TopologyBionicOptimizer.run(input: input(), settings: settings(structure))
            let bionic = try XCTUnwrap(result.bionic)
            XCTAssertEqual(bionic.attempts, 1)
            XCTAssertTrue(bionic.meetsStressLimit)
            XCTAssertLessThan(result.volumeFractionAchieved, 0.55)
            XCTAssertGreaterThan(bionic.relativeStiffness, 2 * pow(result.volumeFractionAchieved, 3), structure.rawValue)
            let kept = TopologyResultExport.keptSolid(designSpace: result.solid, densities: result.densities)
            XCTAssertEqual(VoxelMorphology.components(kept.solid, dims: SIMD3(kept.nx, kept.ny, kept.nz)).count, 1)
            XCTAssertEqual(result.proposalStressPa?.count, result.densities.count)
        }
    }

    /// The live picture must change, stay inside the part and leave the result alone.
    func testLiveShapesFollowTheOptimisation() throws {
        let shapes = OSAllocatedUnfairLock(initialState: [TopologyLiveShape]())
        let done = DispatchSemaphore(value: 0)
        let builder = TopologyLiveShapeBuilder(minimumInterval: 0) { shape in
            shapes.withLock { $0.append(shape) }
            done.signal()
        }
        let result = try TopologyBionicOptimizer.run(input: input(), settings: settings(), live: builder)
        XCTAssertEqual(done.wait(timeout: .now() + 20), .success)
        let seen = shapes.withLock { $0 }
        XCTAssertGreaterThan(seen.count, 2)
        XCTAssertEqual(seen.map(\.number), seen.map(\.number).sorted())
        XCTAssertTrue(seen.allSatisfy { $0.mesh.triangleCount > 0 && $0.iteration >= 1 && $0.iteration <= settings().maxIterations })
        for shape in seen {
            XCTAssertGreaterThanOrEqual(shape.mesh.boundingBox.minX, shape.bounds.minX - 1e-6)
            XCTAssertLessThanOrEqual(shape.mesh.boundingBox.maxZ, shape.bounds.maxZ + 1e-6)
        }
        XCTAssertNotEqual(seen.first?.mesh.vertices, seen.last?.mesh.vertices)
        XCTAssertEqual(result.densities, try TopologyBionicOptimizer.run(input: input(), settings: settings()).densities)
    }

    func testLiveCutShowsGreyFieldsButNeverLowersAClearOne() {
        let designable = [Bool](repeating: true, count: 10)
        let grey = (0..<10).map { 0.2 + 0.01 * Double($0) }
        let cut = TopologyLiveShapeBuilder.cut(grey, designable: designable, volumeFraction: 0.3)
        XCTAssertEqual(grey.filter { $0 >= cut }.count, 4)
        XCTAssertEqual(TopologyLiveShapeBuilder.cut([1, 1, 1, 1, 0.9, 0, 0, 0, 0, 0], designable: designable, volumeFraction: 0.3), 0.5)
    }

    func testOverstressedProposalGetsMoreMaterial() throws {
        let light = try TopologyBionicOptimizer.run(input: input(), settings: settings())
        let stress = try XCTUnwrap(light.bionic).designStressPa
        // Scale the load so the first attempt sits 30 % above the allowable.
        let factor = 1.3 * light.allowableStressPa / stress
        let heavy = try TopologyBionicOptimizer.run(input: input(force: 200 * factor), settings: settings())
        XCTAssertGreaterThan(try XCTUnwrap(heavy.bionic).attempts, 1)
        XCTAssertGreaterThan(heavy.volumeFractionAchieved, light.volumeFractionAchieved)
        var fixed = settings()
        fixed.bionicEnforceStress = false
        let unchecked = try TopologyBionicOptimizer.run(input: input(force: 200 * factor), settings: fixed)
        XCTAssertEqual(unchecked.bionic?.attempts, 1)
        XCTAssertEqual(unchecked.bionic?.meetsStressLimit, false)
    }

    func testSmoothSurfaceIsClosedAndKeepsTheVolume() throws {
        let result = try TopologyBionicOptimizer.run(input: input(), settings: settings())
        let kept = TopologyResultExport.keptSolid(designSpace: result.solid, densities: result.densities)
        let surface = try TopologySmoothSurface.build(from: kept, original: result.solid, smoothing: .strong, field: result.surfaceField)
        XCTAssertLessThan(abs(surface.volumeDeviation), 0.02)
        var edges: [SIMD2<UInt32>: Int] = [:]
        for t in stride(from: 0, to: surface.mesh.indices.count, by: 3) {
            let v = [surface.mesh.indices[t], surface.mesh.indices[t + 1], surface.mesh.indices[t + 2]]
            for k in 0..<3 { edges[SIMD2(min(v[k], v[(k + 1) % 3]), max(v[k], v[(k + 1) % 3])), default: 0] += 1 }
        }
        XCTAssertTrue(edges.values.allSatisfy { $0.isMultiple(of: 2) })
    }

    func testStubWithoutLoadIsRemovedAndCoreStays() {
        // 5×5 bar along x with a 3-cell stub on top; the bar's core is unstressed.
        let dims = SIMD3(9, 5, 9)
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * dims.y + y) * dims.x + x }
        var solid = [Bool](repeating: false, count: dims.x * dims.y * dims.z), stress = [Double](repeating: 0, count: solid.count)
        var anchors = solid
        for x in 0..<9 { for y in 0..<5 { for z in 0..<5 {
            solid[index(x, y, z)] = true
            stress[index(x, y, z)] = y == 2 && z == 2 ? 0 : 100
            if x == 0 || x == 8 { anchors[index(x, y, z)] = true }
        } } }
        for z in 5..<8 { solid[index(4, 2, z)] = true }
        let cleaned = TopologyBionicOptimizer.withoutIdleStubs(solid, stress: stress, passive: anchors, anchors: anchors, dims: dims)
        XCTAssertFalse(cleaned[index(4, 2, 6)])
        XCTAssertTrue(cleaned[index(4, 2, 2)])
    }

    /// Used to hang: the local density limit fell below the overall target.
    func testHighVolumeTargetTerminates() throws {
        var dense = settings()
        dense.bionicVolumeFraction = 0.85
        dense.maxIterations = 12
        XCTAssertGreaterThan(try TopologyBionicOptimizer.run(input: input(), settings: dense).volumeFractionAchieved, 0.7)
    }

    func testCancelAndMissingYield() {
        XCTAssertThrowsError(try TopologyBionicOptimizer.run(input: input(), settings: settings(), isCancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        var noYield = input()
        noYield.yieldStrengthPa = nil
        XCTAssertThrowsError(try TopologyBionicOptimizer.run(input: noYield, settings: settings()))
    }

    func testLoadRadiusKeepsOnlyItsPatchSolid() throws {
        var whole = input(), patch = input()
        whole.loads[0].radiusMillimetres = nil
        patch.loads[0].radiusMillimetres = 3
        let count = { (i: GenerativeDesignInput) in try GenerativeDesignDomain.build(input: i, settings: .standard).passiveSolid.filter { $0 }.count }
        XCTAssertLessThan(try count(patch), try count(whole))
    }
}
