//
//  FEMBoundaryConditionTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMBoundaryConditionTests: XCTestCase {
    func testPointLoadTargetsSmallExteriorPatchAndFallsBackToNearestNode() {
        let region = FEMFaceRegion(
            triangleIndices: [0], normalX: 0, normalY: 0, normalZ: 1,
            centroidX: 0, centroidY: 0, centroidZ: 0, area: 1
        )
        let mesh = CalculiXMeshData(
            nodes: [.init(id: 1, x: 0, y: 0, z: 0),
                    .init(id: 2, x: 0.001, y: 0, z: 0),
                    .init(id: 3, x: 0, y: 0, z: 0.0001)],
            elements: [.init(id: 1, nodeIDs: [1, 2, 3, 1])], elementType: "C3D4"
        )
        XCTAssertEqual(FEMRegionNodeMapper.nodeIDsNearPoint(
            mesh: mesh, region: region, radiusMillimetres: 0.2, exteriorNodes: [1, 2]
        ), [1])
        XCTAssertEqual(FEMRegionNodeMapper.nodeIDsNearPoint(
            mesh: mesh, region: region, radiusMillimetres: 0.1, exteriorNodes: [2]
        ), [2])
    }

    func testLegacySurfaceLoadDecodesWithoutPointRadius() throws {
        let region = FEMFaceRegion(
            triangleIndices: [0], normalX: 0, normalY: 0, normalZ: 1,
            centroidX: 0, centroidY: 0, centroidZ: 0, area: 10
        )
        let load = FEMSurfaceLoad(region: region)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(load)) as? [String: Any])
        object.removeValue(forKey: "applicationRadiusMillimetres")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(FEMSurfaceLoad.self, from: legacy).applicationRadiusMillimetres)
    }

    func testTriangleMappingUsesNearbyVolumeNodes() {
        let surface = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 10, minY: 0, maxY: 10, minZ: 0, maxZ: 0),
            vertices: [0, 0, 0, 10, 0, 0, 0, 10, 0],
            indices: [0, 1, 2]
        )
        let region = FEMFaceRegion(
            triangleIndices: [0], normalX: 0, normalY: 0, normalZ: 1,
            centroidX: 3, centroidY: 3, centroidZ: 0, area: 50
        )
        let volume = CalculiXMeshData(
            nodes: [
                .init(id: 1, x: 0.002, y: 0.002, z: 0.0002),
                .init(id: 2, x: 0.008, y: 0.008, z: 0),
                .init(id: 3, x: 0.002, y: 0.002, z: 0.003),
                .init(id: 4, x: 0.001, y: 0.001, z: 0)
            ],
            elements: [.init(id: 1, nodeIDs: [1, 2, 3, 4])], elementType: "C3D4"
        )
        XCTAssertEqual(FEMRegionNodeMapper.nodeIDsMatchingTriangles(
            mesh: volume, region: region, stlMesh: surface, toleranceMetres: 0.0005
        ), [1, 4])
    }

    func testFaceClusterCollectsCoplanarTriangles() throws {
        // Two coplanar triangles sharing an edge (unit square in XY).
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 0),
            vertices: [
                0, 0, 0, 1, 0, 0, 1, 1, 0,
                0, 0, 0, 1, 1, 0, 0, 1, 0
            ],
            indices: [0, 1, 2, 3, 4, 5]
        )
        let region = try XCTUnwrap(STLFaceClusterer.region(from: mesh, seedTriangleIndex: 0))
        XCTAssertEqual(Set(region.triangleIndices), Set([0, 1]))
        XCTAssertEqual(region.normalZ, 1, accuracy: 1e-6)
        XCTAssertGreaterThan(region.area, 0.9)
    }

    func testFaceClusterRespectsMaxTrianglesCap() throws {
        // Long coplanar strip — without a cap this would grow forever.
        var vertices: [Float] = []
        var indices: [UInt32] = []
        let n = 40
        for i in 0..<n {
            let x0 = Float(i)
            let base = UInt32(vertices.count / 3)
            vertices += [x0, 0, 0, x0 + 1, 0, 0, x0 + 1, 1, 0, x0, 1, 0]
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: Double(n), minY: 0, maxY: 1, minZ: 0, maxZ: 0),
            vertices: vertices,
            indices: indices
        )
        let region = try XCTUnwrap(
            STLFaceClusterer.region(from: mesh, seedTriangleIndex: 0, maxTriangles: 10)
        )
        XCTAssertEqual(region.triangleIndices.count, 10)
    }

    func testFaceClusterStopsAtSharpFeatureEdge() throws {
        // Flat square + vertical wall sharing an edge — should not flood over the crease.
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 1),
            vertices: [
                // Floor (z=0): two tris
                0, 0, 0, 1, 0, 0, 1, 1, 0,
                0, 0, 0, 1, 1, 0, 0, 1, 0,
                // Wall (x=0): two tris
                0, 0, 0, 0, 1, 0, 0, 1, 1,
                0, 0, 0, 0, 1, 1, 0, 0, 1
            ],
            indices: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
        )
        let floor = try XCTUnwrap(STLFaceClusterer.region(from: mesh, seedTriangleIndex: 0))
        XCTAssertEqual(Set(floor.triangleIndices), Set([0, 1]))
        let wall = try XCTUnwrap(STLFaceClusterer.region(from: mesh, seedTriangleIndex: 2))
        XCTAssertEqual(Set(wall.triangleIndices), Set([2, 3]))
    }

    func testTangentSurfaceFollowsSmoothTriangulatedCurveBeyondSeedAngle() throws {
        // Three 20° bands share edges. A planar selection stops once the seed-normal
        // limit is exceeded, while a reconstructed tangent surface follows the bands.
        let angles = [0.0, 20.0, 40.0, 60.0].map { $0 * .pi / 180 }
        var vertices: [Float] = []
        var indices: [UInt32] = []
        for i in 0..<3 {
            let a = angles[i], b = angles[i + 1]
            let base = UInt32(vertices.count / 3)
            vertices += [Float(cos(a)), Float(sin(a)), 0, Float(cos(b)), Float(sin(b)), 0,
                         Float(cos(b)), Float(sin(b)), 1, Float(cos(a)), Float(sin(a)), 1]
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 1),
            vertices: vertices, indices: indices
        )
        let tangent = try XCTUnwrap(STLFaceClusterer.region(
            from: mesh, seedTriangleIndex: 0, featureAngleDegrees: 28,
            maxTriangles: 100, selection: .tangent
        ))
        XCTAssertEqual(tangent.triangleIndices.count, 6)
    }

    func testForceCoupleApproximatesAppliedMoment() {
        let mesh = CalculiXMeshData(
            nodes: [
                .init(id: 1, x: -0.1, y: 0, z: 0),
                .init(id: 2, x: 0.1, y: 0, z: 0),
                .init(id: 3, x: 0, y: 0.05, z: 0)
            ],
            elements: [.init(id: 1, nodeIDs: [1, 2, 3, 1])],
            elementType: "C3D4"
        )
        let forces = CalculiXInpWriter.forceCouplePerNode(
            mesh: mesh,
            nodeIDs: [1, 2],
            axisX: 0, axisY: 0, axisZ: 1,
            magnitudeNewtonMetres: 20
        )
        // Σ(r × F)_z should be ≈ 20
        let r1 = (-0.1, 0.0, 0.0)
        let r2 = (0.1, 0.0, 0.0)
        let mz =
            (r1.0 * forces[0].1 - r1.1 * forces[0].0)
            + (r2.0 * forces[1].1 - r2.1 * forces[1].0)
        XCTAssertEqual(mz, 20, accuracy: 1e-6)
    }

    func testRayPickHitsKnownTriangle() throws {
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 0),
            vertices: [
                0, 0, 0, 1, 0, 0, 1, 1, 0,
                0, 0, 0, 1, 1, 0, 0, 1, 0
            ],
            indices: [0, 1, 2, 3, 4, 5]
        )
        let hit = STLFaceClusterer.nearestTriangleHit(
            mesh: mesh,
            rayOrigin: SIMD3(0.2, 0.2, 1),
            rayDirection: SIMD3(0, 0, -1)
        )
        XCTAssertNotNil(hit)
        XCTAssertTrue([0, 1].contains(hit!))
    }

    func testForceVectorFromPressureUsesArea() {
        let region = FEMFaceRegion(
            triangleIndices: [0],
            normalX: 0, normalY: 0, normalZ: 1,
            centroidX: 0, centroidY: 0, centroidZ: 0,
            area: 1_000_000 // 1 m² in mm²
        )
        let load = FEMSurfaceLoad(
            region: region,
            direction: .normalInward,
            magnitudeKind: .pressurePascals,
            magnitude: 10
        )
        let force = load.forceVectorNewtons()
        XCTAssertEqual(force.0, 0, accuracy: 1e-9)
        XCTAssertEqual(force.1, 0, accuracy: 1e-9)
        XCTAssertEqual(force.2, -10, accuracy: 1e-6)
    }

    func testRegionPlaneFallbackMatchesNearbyNodes() {
        // Pick region on z=0 plane in mm; mesh nodes in metres.
        let region = FEMFaceRegion(
            triangleIndices: [999], // intentionally invalid for triangle mapping
            normalX: 0, normalY: 0, normalZ: 1,
            centroidX: 5, centroidY: 5, centroidZ: 0,
            area: 100 // mm²
        )
        let mesh = CalculiXMeshData(
            nodes: [
                .init(id: 1, x: 0.004, y: 0.004, z: 0.0002),
                .init(id: 2, x: 0.006, y: 0.005, z: 0.0001),
                .init(id: 3, x: 0.050, y: 0.050, z: 0.0100)
            ],
            elements: [.init(id: 1, nodeIDs: [1, 2, 3, 1])],
            elementType: "C3D4"
        )
        let emptySTL = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 1),
            vertices: [0, 0, 0, 1, 0, 0, 0, 1, 0],
            indices: [0, 1, 2]
        )
        let ids = FEMRegionNodeMapper.nodeIDs(
            mesh: mesh,
            region: region,
            stlMesh: emptySTL,
            toleranceMetres: 0.0015
        )
        XCTAssertEqual(Set(ids), Set([1, 2]))
    }

    func testRoofPickMatchesVoxelStairStepNodes() {
        // Smooth STL roof pick at z=48 mm; voxel roof nodes sit a cell lower.
        let region = FEMFaceRegion(
            triangleIndices: [42],
            normalX: 0, normalY: 0, normalZ: 1,
            centroidX: 30, centroidY: 0, centroidZ: 48,
            area: 400 // mm²
        )
        let mesh = CalculiXMeshData(
            nodes: [
                .init(id: 1, x: 0.028, y: -0.002, z: 0.0465),
                .init(id: 2, x: 0.031, y: 0.001, z: 0.0468),
                .init(id: 3, x: 0.010, y: 0.000, z: 0.0100)
            ],
            elements: [.init(id: 1, nodeIDs: [1, 2, 3, 1])],
            elementType: "C3D8"
        )
        let ids = FEMRegionNodeMapper.nodeIDsNearRegionPlane(
            mesh: mesh,
            region: region,
            toleranceMetres: 0.003
        )
        XCTAssertEqual(Set(ids), Set([1, 2]))
    }

    func testInpWriterEmitsCLOADForSurfaceLoad() throws {
        let mesh = CalculiXMeshData(
            nodes: [
                .init(id: 1, x: 0, y: 0, z: 0),
                .init(id: 2, x: 0.01, y: 0, z: 0),
                .init(id: 3, x: 0, y: 0.01, z: 0),
                .init(id: 4, x: 0, y: 0, z: 0.01)
            ],
            elements: [.init(id: 1, nodeIDs: [1, 2, 3, 4])],
            elementType: "C3D4"
        )
        let material = EngineeringMaterial(
            name: "Al",
            category: .metals,
            family: "Aluminium",
            densityKgM3: 2700,
            youngsModulusPa: 70e9,
            poissonsRatio: 0.33
        )
        let text = CalculiXInpWriter.inpContents(
            mesh: mesh,
            material: material,
            gravityMagnitude: 9.81,
            fixedSets: [(name: "NfixedBase", nodeIDs: [1, 2, 3], restraint: .fixed)],
            loadSets: [(name: "Nload1", nodeIDs: [4], forcePerNode: (0, 0, -50))]
        )
        XCTAssertTrue(text.contains("*CLOAD"))
        XCTAssertTrue(text.contains("Nload1, 3, -50"))
        XCTAssertTrue(text.contains("NfixedBase, 1, 3"))
        XCTAssertTrue(text.contains("GRAV"))
    }
}
