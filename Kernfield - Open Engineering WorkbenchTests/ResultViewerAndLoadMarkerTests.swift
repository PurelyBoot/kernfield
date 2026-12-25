import SceneKit
import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

/// Faces that must survive smoothing, load arrows and the parts that keep the
/// result pages responsive on large models.
final class ResultViewerAndLoadMarkerTests: XCTestCase {
    // MARK: Preserved faces

    private let holeCentre = SIMD2<Double>(12.3, 11.7)
    private let holeRadius = 4.35
    private let height = 6.0
    private let side = 24.0

    /// Top face with a hole and the wall of the hole, as a finely tessellated part.
    private func plate() -> (mesh: STLMesh, top: FEMFaceRegion, wall: FEMFaceRegion) {
        var points: [SIMD3<Double>] = []
        let n = 64
        var angles: [Double] = (0..<n).map { 2 * Double.pi * Double($0) / Double(n) }
        // The corners of the square belong to the outline as well.
        for corner in [SIMD2<Double>(0, 0), SIMD2<Double>(side, 0), SIMD2<Double>(0, side), SIMD2<Double>(side, side)] {
            let d = corner - holeCentre
            angles.append((atan2(d.y, d.x) + 2 * Double.pi).truncatingRemainder(dividingBy: 2 * Double.pi))
        }
        angles.sort()
        func rim(_ a: Double) -> SIMD2<Double> { holeCentre + holeRadius * SIMD2<Double>(cos(a), sin(a)) }
        func outer(_ a: Double) -> SIMD2<Double> {
            let d = SIMD2<Double>(cos(a), sin(a))
            let tx: Double = abs(d.x) < 1e-12 ? .infinity : ((d.x > 0 ? side : 0) - holeCentre.x) / d.x
            let ty: Double = abs(d.y) < 1e-12 ? .infinity : ((d.y > 0 ? side : 0) - holeCentre.y) / d.y
            return holeCentre + d * min(tx, ty)
        }
        var top: [Int] = [], wall: [Int] = []
        func triangle(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, into list: inout [Int]) {
            list.append(points.count / 3)
            points += [a, b, c]
        }
        for i in angles.indices {
            let a = angles[i], b = angles[(i + 1) % angles.count]
            let r0 = rim(a), r1 = rim(b), o0 = outer(a), o1 = outer(b)
            let low0 = SIMD3<Double>(r0.x, r0.y, 0), low1 = SIMD3<Double>(r1.x, r1.y, 0)
            let high0 = SIMD3<Double>(r0.x, r0.y, height), high1 = SIMD3<Double>(r1.x, r1.y, height)
            let far0 = SIMD3<Double>(o0.x, o0.y, height), far1 = SIMD3<Double>(o1.x, o1.y, height)
            triangle(high0, far0, far1, into: &top)
            triangle(high0, far1, high1, into: &top)
            // The outward normal of the material points into the hole.
            triangle(low0, high0, high1, into: &wall)
            triangle(low0, high1, low1, into: &wall)
        }
        var vertices: [Float] = []
        for p in points { vertices += [Float(p.x), Float(p.y), Float(p.z)] }
        let mesh = STLMesh(boundingBox: .init(minX: 0, maxX: side, minY: 0, maxY: side, minZ: 0, maxZ: height),
                           vertices: vertices, indices: Array(0..<UInt32(points.count)))
        func region(_ list: [Int], _ normal: SIMD3<Double>) -> FEMFaceRegion {
            FEMFaceRegion(triangleIndices: list, normalX: normal.x, normalY: normal.y, normalZ: normal.z,
                          centroidX: side / 2, centroidY: side / 2, centroidZ: height, area: side * side)
        }
        return (mesh, region(top, SIMD3(0, 0, 1)), region(wall, .zero))
    }

    private func plateVoxels() -> VoxelSolid {
        let n = Int(side), nz = Int(height)
        var solid = VoxelSolid(nx: n, ny: n, nz: nz, minX: 0, minY: 0, minZ: 0, dx: 1, dy: 1, dz: 1, solid: Array(repeating: false, count: n * n * nz))
        for z in 0..<nz { for y in 0..<n { for x in 0..<n {
            let p = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
            solid.solid[solid.index(x, y, z)] = simd_distance(p, holeCentre) > holeRadius
        } } }
        return solid
    }

    private func points(_ mesh: STLMesh) -> [SIMD3<Double>] {
        stride(from: 0, to: mesh.vertices.count, by: 3).map {
            SIMD3<Double>(Double(mesh.vertices[$0]), Double(mesh.vertices[$0 + 1]), Double(mesh.vertices[$0 + 2]))
        }
    }

    private func holeError(_ mesh: STLMesh) -> Double {
        var worst = 0.0
        for p in points(mesh) where p.z > 1.5 && p.z < height - 0.5 {
            let r = simd_distance(SIMD2<Double>(p.x, p.y), holeCentre)
            if r < 7 { worst = max(worst, abs(r - holeRadius)) }
        }
        return worst
    }

    func testSmoothingKeepsPreservedHolesAndEdgesExact() throws {
        let part = plate(), solid = plateVoxels()
        let preserved = try XCTUnwrap(TopologyPreservedFaces(mesh: part.mesh, regions: [part.top, part.wall]))
        XCTAssertGreaterThanOrEqual(preserved.corners.count, 4)
        for smoothing in [TopologySurfaceSmoothing.light, .strong] {
            let free = try TopologySmoothSurface.build(from: solid, original: solid, smoothing: smoothing)
            let kept = try TopologySmoothSurface.build(from: solid, original: solid, smoothing: smoothing, preserved: preserved)
            XCTAssertGreaterThan(holeError(free.mesh), 0.1)
            XCTAssertLessThan(holeError(kept.mesh), 0.02)
            // Watertight, with the edges split along the rim.
            var uses: [UInt64: Int] = [:]
            for t in stride(from: 0, to: kept.mesh.indices.count, by: 3) {
                for k in 0..<3 {
                    let a = UInt64(kept.mesh.indices[t + k]), b = UInt64(kept.mesh.indices[t + (k + 1) % 3])
                    uses[min(a, b) << 32 | max(a, b), default: 0] += 1
                }
            }
            XCTAssertTrue(uses.values.allSatisfy { $0 == 2 })
            // The top is flat up to its sharp corners; right below its edge only the hole wall has points.
            let top = points(kept.mesh).filter {
                $0.z > height - 0.3 && abs(simd_distance(SIMD2<Double>($0.x, $0.y), holeCentre) - holeRadius) > 0.02
            }
            XCTAssertLessThan(top.map { abs($0.z - height) }.max() ?? 1, 1e-4)
            for corner in [SIMD3<Double>(0, 0, height), SIMD3<Double>(side, 0, height), SIMD3<Double>(side, side, height)] {
                XCTAssertLessThan(top.map { simd_distance($0, corner) }.min() ?? 1, 1e-3)
            }
            XCTAssertLessThan(abs(kept.volumeDeviation), 0.03)
        }
    }

    // MARK: Loads

    private func load(_ region: FEMFaceRegion, radius: Double? = nil) -> FEMSurfaceLoad {
        FEMSurfaceLoad(region: region, direction: .normalInward, magnitude: 100, applicationRadiusMillimetres: radius)
    }

    func testEveryLoadGetsArrows() throws {
        let part = plate()
        var settings = FEMAnalysisSettings.standard
        settings.surfaceLoads = [load(part.top), load(part.top, radius: 2)]
        settings.surfaceMoments = [FEMSurfaceMoment(region: part.top)]
        let markers = settings.loadMarkers
        XCTAssertEqual(markers.map(\.kind), [.surface, .point, .moment])
        XCTAssertLessThan(markers[0].direction.z, 0)

        let spread = GeometryVectorMarker.spread(over: part.top.triangleIndices, of: part.mesh, count: 12)
        XCTAssertEqual(spread.count, 12)
        var closest = Double.infinity
        for (i, p) in spread.enumerated() {
            XCTAssertEqual(p.point.z, height, accuracy: 1e-6)
            XCTAssertGreaterThan(simd_distance(SIMD2<Double>(p.point.x, p.point.y), holeCentre), holeRadius * 0.99, "no arrow in the hole")
            for q in spread.dropFirst(i + 1) { closest = min(closest, simd_distance(p.point, q.point)) }
        }
        XCTAssertGreaterThan(closest, 2)
        XCTAssertEqual(markers[0].node(on: part.mesh, span: side).childNodes.count, 12)
        // An arrow and the ball at the point of attack.
        XCTAssertEqual(markers[1].node(on: part.mesh, span: side).childNodes.count, 2)
        XCTAssertEqual(markers[2].node(on: part.mesh, span: side).childNodes.count, 1)
        XCTAssertTrue(GeometryVectorMarker.spread(over: [], of: part.mesh, count: 3).isEmpty)
    }

    func testLoadTypeCanBeChanged() {
        var value = load(plate().top)
        value.magnitudeKind = .pressurePascals
        value.magnitude = 1e6
        let force = value.totalForceNewtons
        value.setPointLoad(true)
        XCTAssertTrue(value.isPointLoad)
        XCTAssertEqual(value.magnitudeKind, .forceNewtons)
        XCTAssertEqual(value.totalForceNewtons, force, accuracy: 1e-6)
        XCTAssertEqual(value.name, L("Point load"))
        value.name = "Cable"
        value.setPointLoad(false)
        XCTAssertFalse(value.isPointLoad)
        XCTAssertEqual(value.name, "Cable")
    }

    func testBaseClampBesideSupportsIsReported() {
        var settings = FEMAnalysisSettings.standard
        settings.autoFixMinZ = true
        XCTAssertFalse(settings.clampsBaseBesideSupports)
        settings.surfaceSupports = [FEMSurfaceSupport(region: plate().top)]
        settings.surfaceSupports[0].restraint = .fixedNormal
        XCTAssertFalse(settings.clampsBaseBesideSupports, "a sliding support alone does not hold the part")
        settings.surfaceSupports[0].restraint = .fixed
        XCTAssertTrue(settings.clampsBaseBesideSupports)
        settings.autoFixMinZ = false
        XCTAssertFalse(settings.clampsBaseBesideSupports)
    }

    // MARK: Large results

    func testViewMeshOnlyKeepsSurfaceNodes() {
        var mesh = ResultsMeshData.empty()
        mesh.vertices = (0..<6).map { SIMD3<Float>(Float($0), 0, 0) }
        mesh.scalars = (0..<6).map { Float($0) }
        mesh.displacements = (0..<6).map { SIMD3<Float>(0, Float($0), 0) }
        mesh.indices = [5, 1, 3]
        let small = mesh.withoutUnusedVertices()
        XCTAssertEqual(small.indices, [0, 1, 2])
        XCTAssertEqual(small.vertices.map(\.x), [5, 1, 3])
        XCTAssertEqual(small.scalars, [5, 1, 3])
        XCTAssertEqual(small.displacements?.map(\.y), [5, 1, 3])
    }

    func testHotspotsAreTheHighestValuesInOrder() {
        let stresses: [Double?] = [3, 9, nil, 1, 9, 7, .nan, 8, 2]
        let nodes = stresses.enumerated().map {
            FEMNodalResults.Node(id: $0.offset, position: .zero, displacement: SIMD3<Double>(Double($0.offset), 0, 0), vonMises: $0.element)
        }
        let results = FEMNodalResults(nodes: nodes, surfaceTriangles: [], maxDisplacementMagnitude: 8, displayDisplacementMagnitude: 8)
        XCTAssertEqual(FEMHotspotFinder.top(results, quantity: .vonMises, count: 4).map(\.value), [9, 9, 8, 7])
        XCTAssertEqual(FEMHotspotFinder.top(results, quantity: .displacement, count: 2).map(\.nodeID), [8, 7])
        let cache = FEMResultCache()
        XCTAssertEqual(cache.hotspots(results, quantity: .vonMises).count, 5)
        var other = results
        other.nodes = [nodes[0]]
        cache.reset()
        XCTAssertEqual(cache.hotspots(other, quantity: .vonMises).map(\.value), [3])
    }

    func testColourTableMatchesTheColourMap() {
        for style in [FieldColormapStyle.sequential, .diverging, .safety] {
            let table = FieldColormap.table(style: style)
            for t in stride(from: Float(0), through: 1, by: 0.05) {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                FieldColormap.color(normalized: t, style: style).getRed(&r, green: &g, blue: &b, alpha: &a)
                let expected = SIMD3<Float>(Float(r), Float(g), Float(b))
                XCTAssertLessThan(simd_distance(FieldColormap.lookup(t, in: table), expected), 0.02)
            }
        }
        // Grey, not the colour of the lowest value.
        XCTAssertEqual(FieldColormap.lookup(.nan, in: [SIMD3<Float>(1, 2, 3)]), SIMD3<Float>(repeating: 0.62))
    }

    // MARK: Project file

    func testProjectValuesKeepEveryKindOfList() throws {
        let json = #"{"a":[1,2.5,-3],"b":[],"c":[1,"x",null,true,[4,5],{"k":[0]}],"d":true,"e":null,"f":[[1],[2]],"g":0.1,"h":[true,false],"i":["1"]}"#
        let value = try JSONDecoder().decode(ProjectJSONValue.self, from: Data(json.utf8))
        guard case .object(let fields) = value else { return XCTFail("no object") }
        XCTAssertEqual(fields["a"], .numbers([1, 2.5, -3]))
        XCTAssertEqual(fields["b"], .array([]))
        XCTAssertEqual(fields["c"], .array([.number(1), .string("x"), .null, .bool(true), .numbers([4, 5]), .object(["k": .numbers([0])])]))
        XCTAssertEqual(fields["h"], .array([.bool(true), .bool(false)]))
        XCTAssertEqual(fields["d"], .bool(true))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(decoding: try encoder.encode(value), as: UTF8.self), json)
    }

    func testSettingsAreEncodedOncePerChange() throws {
        let cache = ModuleConfigurationCache()
        var settings = FEMAnalysisSettings.standard
        let first = try cache.configuration("fem", of: settings)
        XCTAssertEqual(first, try ProjectModuleConfiguration(settings))
        settings.gravityMagnitude = 1.5
        XCTAssertEqual(try cache.configuration("fem", of: settings), try ProjectModuleConfiguration(settings))
        XCTAssertEqual(try cache.configuration("fem", of: settings).decode(FEMAnalysisSettings.self), settings)
    }
}
