//
//  FEMLocalSystemTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  STEP face picking on a stepped shaft, local coordinate systems, and the
//  CalculiX cards written for moments and loads given in such a system.
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class FEMLocalSystemTests: XCTestCase {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/STEPFaceCatalog")
    }

    /// Fixture: Ø20 × 40 mm shaft with a Ø18 × 4 mm groove at x = 18…22 and a Ø12 × 15 mm journal.
    private func shaft() throws -> (mesh: STLMesh, catalog: STEPFaceCatalog) {
        let mesh = try STLAnalyzer().parseSTL(at: fixtures.appendingPathComponent("shaft.stl").path)
        let catalog = try STEPFaceCatalog.build(
            mshText: String(contentsOf: fixtures.appendingPathComponent("shaft.msh"), encoding: .utf8),
            stlMesh: mesh, meshSHA256: "fixture")
        return (mesh, catalog)
    }

    private func centroid(_ mesh: STLMesh, _ t: Int) -> SIMD3<Double> {
        let (a, b, c) = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: t)
        return (SIMD3(a.0, a.1, a.2) + SIMD3(b.0, b.1, b.2) + SIMD3(c.0, c.1, c.2)) / 3
    }

    /// Triangle on the lateral face at axial position x with radius ≈ r.
    private func lateralTriangle(_ mesh: STLMesh, x: ClosedRange<Double>, radius: Double) -> Int? {
        (0..<mesh.triangleCount).first { t in
            let c = centroid(mesh, t)
            let n = STLFaceClusterer.triangleNormal(mesh: mesh, triangle: t)
            return x.contains(c.x) && abs((c.y * c.y + c.z * c.z).squareRoot() - radius) < 0.3 && abs(n.0) < 0.2
        }
    }

    // MARK: STEP face selection

    /// The STEP script meshes once and saves the STL itself; a second `-2 -o`
    /// mesh pass gave a different triangulation than the face map.
    func testTessellationDoesNotRemeshAfterTheScript() {
        let arguments = GmshSTEPConverter.tessellationArguments(geoPath: "/tmp/a.geo")
        XCTAssertFalse(arguments.contains("-2"))
        XCTAssertFalse(arguments.contains("-o"))
        XCTAssertTrue(arguments.contains("-parse_and_exit"))
    }

    func testClickOnAShaftSeatSelectsExactlyThatCylinderFace() throws {
        let (mesh, catalog) = try shaft()
        XCTAssertEqual(catalog.faces.count, 9)
        XCTAssertNil(catalog.unmappedSurfaceTags)
        XCTAssertEqual(Set(catalog.faces.flatMap(\.triangleIndices)).count, mesh.triangleCount)

        let seed = try XCTUnwrap(lateralTriangle(mesh, x: 2...16, radius: 10))
        let face = try XCTUnwrap(catalog.face(containing: seed))
        let region = try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: face.triangleIndices,
                                                           cadFaceReference: face.reference))
        // Only the Ø20 seat left of the groove: no groove floor, shoulder or journal.
        for t in region.triangleIndices {
            let c = centroid(mesh, t)
            XCTAssertLessThanOrEqual(c.x, 18 + 1e-6)
            XCTAssertEqual((c.y * c.y + c.z * c.z).squareRoot(), 10, accuracy: 0.3)
        }
        XCTAssertTrue(region.isCurved)
        XCTAssertEqual(region.cadFaceCount, 1)
        // Lateral area 2π·10·18 mm² within the tessellation's chordal error.
        let lateralArea: Double = 2 * Double.pi * 10 * 18
        XCTAssertEqual(region.area, lateralArea, accuracy: lateralArea * 0.03)

        let fit = try XCTUnwrap(FEMCylinderFit.fit(mesh: mesh, triangleIndices: region.triangleIndices))
        XCTAssertTrue(fit.isCylinder)
        XCTAssertEqual(abs(fit.axis.x), 1, accuracy: 1e-6)
        XCTAssertEqual(fit.radius, 10, accuracy: 0.3)
        // Faceting (16 segments) shifts the least-squares axis by well under 0.1 % of R.
        XCTAssertEqual(simd_length(SIMD2(fit.point.y, fit.point.z)), 0, accuracy: 0.02)
    }

    func testShiftClickAddsAndRemovesFaces() throws {
        let (mesh, catalog) = try shaft()
        func region(_ seed: Int) throws -> FEMFaceRegion {
            let face = try XCTUnwrap(catalog.face(containing: seed))
            return try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: face.triangleIndices, cadFaceReference: face.reference))
        }
        let seat = try region(XCTUnwrap(lateralTriangle(mesh, x: 2...16, radius: 10)))
        let groove = try region(XCTUnwrap(lateralTriangle(mesh, x: 18.5...21.5, radius: 9)))
        let first = try XCTUnwrap(STLFaceClusterer.toggled(seat, in: nil, mesh: mesh))
        let both = try XCTUnwrap(STLFaceClusterer.toggled(groove, in: first, mesh: mesh))
        XCTAssertEqual(both.cadFaceCount, 2)
        XCTAssertEqual(both.triangleIndices.count, seat.triangleIndices.count + groove.triangleIndices.count)
        XCTAssertEqual(both.id, first.id)
        let back = try XCTUnwrap(STLFaceClusterer.toggled(groove, in: both, mesh: mesh))
        XCTAssertEqual(back.triangleIndices, seat.triangleIndices)
        XCTAssertEqual(back.cadFaceCount, 1)
        XCTAssertNil(STLFaceClusterer.toggled(seat, in: back, mesh: mesh))
    }

    /// Float rounding at a quantisation boundary no longer drops the whole
    /// map; a face that really is missing in the STL is left out on its own.
    func testCatalogToleratesRoundingAndDropsOnlyAnUnmatchedFace() throws {
        let (mesh, catalog) = try shaft()
        var vertices = mesh.vertices
        for i in stride(from: 0, to: vertices.count, by: 7) { vertices[i] += 4e-5 }
        let noisy = STLMesh(boundingBox: mesh.boundingBox, vertices: vertices, indices: mesh.indices)
        let rebuilt = try STEPFaceCatalog.build(
            mshText: String(contentsOf: fixtures.appendingPathComponent("shaft.msh"), encoding: .utf8),
            stlMesh: noisy, meshSHA256: "noisy")
        XCTAssertEqual(rebuilt.faces.count, catalog.faces.count)
        XCTAssertNil(rebuilt.unmappedSurfaceTags)

        let seat = try XCTUnwrap(catalog.face(containing: XCTUnwrap(lateralTriangle(mesh, x: 2...16, radius: 10))))
        let dropped = seat.triangleIndices[0]
        let indices = (0..<mesh.triangleCount).filter { $0 != dropped }.flatMap { Array(mesh.indices[($0 * 3)..<($0 * 3 + 3)]) }
        let missing = STLMesh(boundingBox: mesh.boundingBox, vertices: mesh.vertices, indices: indices)
        let partial = try STEPFaceCatalog.build(
            mshText: String(contentsOf: fixtures.appendingPathComponent("shaft.msh"), encoding: .utf8),
            stlMesh: missing, meshSHA256: "missing")
        XCTAssertEqual(partial.faces.count, catalog.faces.count - 1)
        XCTAssertEqual(partial.unmappedSurfaceTags, [seat.surfaceTag])
    }

    /// End to end with the local Gmsh, as the importer runs it.
    func testGmshTessellationOfTheShaftMapsEveryFace() throws {
        let candidates = ["/opt/homebrew/bin/gmsh", "/usr/local/bin/gmsh", "/Applications/Gmsh.app/Contents/MacOS/gmsh"]
        guard candidates.contains(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw XCTSkip("Gmsh is not installed on this Mac.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-shaft-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stl = folder.appendingPathComponent("shaft.stl"), msh = folder.appendingPathComponent("shaft.msh")
        try GmshSTEPConverter.tessellate(masterURL: fixtures.appendingPathComponent("shaft.step"), outputSTL: stl,
                                         topologyMeshURL: msh, options: .medium)
        let mesh = try STLAnalyzer().parseSTL(at: stl.path)
        let catalog = try STEPFaceCatalog.build(mshText: String(contentsOf: msh, encoding: .utf8), stlMesh: mesh, meshSHA256: "live")
        XCTAssertEqual(catalog.faces.count, 9)
        XCTAssertNil(catalog.unmappedSurfaceTags)
        XCTAssertEqual(Set(catalog.faces.flatMap(\.triangleIndices)).count, mesh.triangleCount)
    }

    // MARK: Coordinate systems

    func testCylindricalDirectionsFollowThePoint() {
        let system = FEMCoordinateSystem(kind: .cylindrical, origin: SIMD3(5, 0, 0), axis: SIMD3(2, 0, 0), reference: SIMD3(0, 1, 0))
        let d = system.directions(at: SIMD3(30, 0, 7))
        XCTAssertEqual(simd_distance(d.0, SIMD3(0, 0, 1)), 0, accuracy: 1e-12)   // e_r
        XCTAssertEqual(simd_distance(d.1, SIMD3(0, -1, 0)), 0, accuracy: 1e-12)  // e_θ = x̂ × e_r
        XCTAssertEqual(simd_distance(d.2, SIMD3(1, 0, 0)), 0, accuracy: 1e-12)
        let cartesian = FEMCoordinateSystem(kind: .cartesian, axis: SIMD3(0, 0, 1), reference: SIMD3(1, 1, 5))
        let b = cartesian.basis
        XCTAssertEqual(simd_distance(b.x, simd_normalize(SIMD3(1, 1, 0))), 0, accuracy: 1e-12)
        XCTAssertEqual(simd_dot(simd_cross(b.x, b.y), b.z), 1, accuracy: 1e-12)
    }

    func testFittedSystemOfAPlaneIsCartesianAlongItsNormal() throws {
        let (mesh, catalog) = try shaft()
        let end = try XCTUnwrap(catalog.faces.first { face in
            face.triangleIndices.allSatisfy { abs(centroid(mesh, $0).x) < 1e-6 }
        })
        let region = try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: end.triangleIndices))
        let system = FEMCoordinateSystem.fitted(to: region, mesh: mesh, name: "end")
        XCTAssertEqual(system.kind, .cartesian)
        XCTAssertEqual(abs(system.basis.z.x), 1, accuracy: 1e-6)
        XCTAssertFalse(region.isCurved)
    }

    func testSettingsWithoutCoordinateSystemsStillDecode() throws {
        var settings = FEMAnalysisSettings.standard
        let region = FEMFaceRegion(triangleIndices: [0], normalX: 1, normalY: 0, normalZ: 0,
                                   centroidX: 0, centroidY: 0, centroidZ: 0, area: 1)
        let system = FEMCoordinateSystem(name: "Shaft", kind: .cylindrical, axis: SIMD3(1, 0, 0))
        settings.coordinateSystems = [system]
        var moment = FEMSurfaceMoment(region: region, magnitudeNewtonMetres: 50)
        moment.coordinateSystemID = system.id
        moment.application = .rigidCoupling
        settings.surfaceMoments = [moment]
        var load = FEMSurfaceLoad(region: region, direction: .localSystem)
        load.coordinateSystemID = system.id
        load.localComponents = [0, 1, 0]
        settings.surfaceLoads = [load]
        let decoded = try JSONDecoder().decode(FEMAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(FEMAnalysisSettings.standard)) as? [String: Any])
        legacy.removeValue(forKey: "coordinateSystems")
        let old = try JSONDecoder().decode(FEMAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(old.coordinateSystems, [])
    }

    // MARK: CalculiX deck

    private struct Deck {
        var text: String
        var mesh: CalculiXMeshData
        var stl: STLMesh
        var settings: FEMAnalysisSettings

        /// *CLOAD lines that name a single node (not a node set).
        var nodalForces: [Int: SIMD3<Double>] {
            var forces: [Int: SIMD3<Double>] = [:]
            var inCload = false
            for line in text.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("*") { inCload = line.hasPrefix("*CLOAD"); continue }
                guard inCload else { continue }
                let f = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard f.count == 3, let id = Int(f[0]), let dof = Int(f[1]), let value = Double(f[2]) else { continue }
                forces[id, default: .zero][dof - 1] += value
            }
            return forces
        }
    }

    /// The torsion reference bar through the app pipeline up to job.inp.
    private func torsionDeck(_ configure: (inout FEMAnalysisSettings, STLMesh) throws -> Void = { _, _ in }) throws -> Deck {
        let problem = try XCTUnwrap(FEMReferenceProblem.all.first { $0.id == "fem.torsion.twist" })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FEMTorsion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let prepared = try problem.prepare(in: folder)
        let stl = prepared.stl
        var settings = prepared.settings
        let stlMesh = try STLAnalyzer().parseSTL(at: stl.path)
        try configure(&settings, stlMesh)
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "torsion", macRoot: folder.path, stlPath: stl.path, settings: settings,
            material: FEMReferenceProblem.material, boundingBox: try STLAnalyzer().analyzeSTL(at: stl.path))
        let job = try FEMReferenceCaseTests.fullIntegrationWriter.writeJob(
            casePath: caseURL.path, material: FEMReferenceProblem.material, settings: settings, stlPath: stl.path)
        let mesh = try CalculiXInpWriter.parseMSH2(at: caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName))
        return Deck(text: try String(contentsOf: job, encoding: .utf8), mesh: mesh, stl: stlMesh, settings: settings)
    }

    func testDistributedTorqueWritesTangentialNodalForcesWithTheExactMoment() throws {
        let deck = try torsionDeck()
        let forces = deck.nodalForces
        XCTAssertFalse(forces.isEmpty)
        let positions = Dictionary(uniqueKeysWithValues: deck.mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        var moment = SIMD3<Double>.zero, resultant = SIMD3<Double>.zero
        for (id, f) in forces {
            let p = try XCTUnwrap(positions[id])
            XCTAssertEqual(p.x, 0.1, accuracy: 1e-9, "torque only on the free end face")
            XCTAssertEqual(f.x, 0, accuracy: 1e-12, "no axial component")
            // Radial part relative to |F|·r: only the %.8g rounding of the deck remains.
            let radial = SIMD3(0, p.y, p.z)
            if simd_length(radial) < 1e-9 || simd_length(f) < 1e-12 {
                XCTAssertEqual(simd_length(f), 0, accuracy: 1e-9, "a node on the axis carries no torque force")
            } else {
                XCTAssertEqual(simd_dot(f, radial) / (simd_length(f) * simd_length(radial)), 0, accuracy: 1e-6, "tangential only")
            }
            moment += simd_cross(p, f)
            resultant += f
        }
        XCTAssertEqual(moment.x, 100, accuracy: 1e-6)
        XCTAssertEqual(simd_length(resultant), 0, accuracy: 1e-6)
        XCTAssertTrue(deck.text.contains("** Moment “Torque”: distributed traction"))
        XCTAssertFalse(deck.text.contains("*RIGID BODY"))
    }

    func testRigidCouplingWritesReferenceAndRotationNodes() throws {
        let deck = try torsionDeck { settings, _ in settings.surfaceMoments[0].application = .rigidCoupling }
        let lines = deck.text.split(whereSeparator: \.isNewline).map(String.init)
        let rigid = try XCTUnwrap(lines.first { $0.hasPrefix("*RIGID BODY") })
        func value(_ key: String) -> Int? {
            rigid.components(separatedBy: ",").first { $0.contains(key) }
                .flatMap { Int($0.components(separatedBy: "=").last!.trimmingCharacters(in: .whitespaces)) }
        }
        let ref = try XCTUnwrap(value("REF NODE")), rot = try XCTUnwrap(value("ROT NODE"))
        let maxMeshNode = try XCTUnwrap(deck.mesh.nodes.map(\.id).max())
        XCTAssertEqual(ref, maxMeshNode + 1)
        XCTAssertEqual(rot, maxMeshNode + 2)
        // Both extra nodes on the axis at the loaded face, declared under *NODE.
        let refLine = try XCTUnwrap(lines.first { $0.hasPrefix("\(ref), ") })
        let coordinates = refLine.split(separator: ",").dropFirst().compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        XCTAssertEqual(coordinates[0], 0.1, accuracy: 1e-9)
        XCTAssertEqual(coordinates[1], 0, accuracy: 1e-6)
        XCTAssertEqual(coordinates[2], 0, accuracy: 1e-6)
        // The moment acts on DOF 1 (rotation about x) of the rotation node, before *NODE FILE.
        XCTAssertTrue(lines.contains("\(rot), 1, 100"))
        let nsetIndex = try XCTUnwrap(lines.firstIndex(of: "*NSET, NSET=Nrigid1"))
        let rigidIndex = try XCTUnwrap(lines.firstIndex(of: rigid))
        let stepIndex = try XCTUnwrap(lines.firstIndex(of: "*STEP"))
        XCTAssertLessThan(nsetIndex, rigidIndex)
        XCTAssertLessThan(rigidIndex, stepIndex)
        XCTAssertNil(deck.nodalForces.first { $0.key != rot })
    }

    func testTangentialForceInACylindricalSystemActsAroundTheAxis() throws {
        let deck = try torsionDeck { settings, mesh in
            settings.surfaceMoments = []
            let lateral = (0..<mesh.triangleCount).filter { abs(STLFaceClusterer.triangleNormal(mesh: mesh, triangle: $0).0) < 0.5 }
            let region = try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: lateral))
            var load = FEMSurfaceLoad(name: "Tangential", region: region, direction: .localSystem,
                                      magnitudeKind: .forceNewtons, magnitude: 500)
            load.coordinateSystemID = settings.coordinateSystems[0].id
            load.localComponents = [0, 1, 0]
            settings.surfaceLoads = [load]
        }
        let positions = Dictionary(uniqueKeysWithValues: deck.mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        let forces = deck.nodalForces
        var moment = 0.0, magnitude = 0.0, resultant = SIMD3<Double>.zero
        var angles = Set<Int>()
        for (id, f) in forces {
            let p = try XCTUnwrap(positions[id])
            let radial = SIMD3(0, p.y, p.z)
            XCTAssertEqual(simd_dot(f, radial), 0, accuracy: 1e-9, "no radial part")
            XCTAssertEqual(f.x, 0, accuracy: 1e-12, "no axial part")
            moment += simd_cross(p, f).x
            magnitude += simd_length(f)
            resultant += f
            angles.insert(Int((atan2(p.z, p.y) + .pi) / (.pi / 4)))
        }
        // The whole circumference is loaded (the outer-skin filter would keep one side).
        XCTAssertGreaterThanOrEqual(angles.count, 8)
        XCTAssertEqual(magnitude, 500, accuracy: 1e-6)
        XCTAssertEqual(simd_length(resultant), 0, accuracy: 500 * 0.01)
        // Σ |F|·r with r the radius of the voxel skin (≈ 10 mm minus up to one cell).
        XCTAssertEqual(moment / 500, 0.0095, accuracy: 0.001)
        XCTAssertTrue(deck.text.contains("** Load “Tangential”: cylindrical system “Shaft axis”"))
    }

    func testMissingCoordinateSystemIsReported() throws {
        XCTAssertThrowsError(try torsionDeck { settings, _ in settings.coordinateSystems = [] })
    }

    // MARK: Element order

    /// Gmsh's tet10 lists the mid-side nodes of edges 3-4 and 2-4 the other way
    /// round than CalculiX's C3D10.
    func testTet10MidSideNodesAreReorderedForCalculiX() throws {
        let msh = """
        $MeshFormat
        2.2 0 8
        $EndMeshFormat
        $Nodes
        10
        1 0 0 0
        2 1 0 0
        3 0 1 0
        4 0 0 1
        5 0.5 0 0
        6 0.5 0.5 0
        7 0 0.5 0
        8 0 0 0.5
        9 0 0.5 0.5
        10 0.5 0 0.5
        $EndNodes
        $Elements
        1
        1 11 2 0 1 1 2 3 4 5 6 7 8 9 10
        $EndElements
        """
        let mesh = try CalculiXInpWriter.parseMSH2(msh)
        XCTAssertEqual(mesh.elementType, "C3D10")
        // CalculiX: 9 = mid(2,4) = node 10 here, 10 = mid(3,4) = node 9.
        XCTAssertEqual(mesh.elements[0].nodeIDs, [1, 2, 3, 4, 5, 6, 7, 8, 10, 9])
    }

    // MARK: Normal loads on curved and multi-face selections

    /// Hex ring r = 5…10 mm (metres), 32 segments, 4 layers along z over 20 mm.
    private func ringMesh() -> (mesh: CalculiXMeshData, outer: [Int], radius: Double, length: Double, segments: Int) {
        let segments = 32, layers = 4
        let radii = [0.005, 0.010], length = 0.020
        var nodes: [CalculiXMeshData.Node] = []
        func id(_ ring: Int, _ k: Int, _ layer: Int) -> Int { 1 + ring + 2 * ((k % segments) + segments * layer) }
        for layer in 0...layers {
            for k in 0..<segments {
                for ring in 0..<2 {
                    let a = 2 * Double.pi * Double(k) / Double(segments)
                    nodes.append(.init(id: id(ring, k, layer), x: radii[ring] * cos(a), y: radii[ring] * sin(a),
                                       z: length * Double(layer) / Double(layers)))
                }
            }
        }
        var elements: [CalculiXMeshData.Element] = []
        for layer in 0..<layers {
            for k in 0..<segments {
                let bottom = [id(0, k, layer), id(1, k, layer), id(1, k + 1, layer), id(0, k + 1, layer)]
                let top = [id(0, k, layer + 1), id(1, k, layer + 1), id(1, k + 1, layer + 1), id(0, k + 1, layer + 1)]
                elements.append(.init(id: elements.count + 1, nodeIDs: bottom + top))
            }
        }
        let mesh = CalculiXMeshData(nodes: nodes, elements: elements, elementType: "C3D8")
        let outer = nodes.filter { hypot($0.x, $0.y) > 0.0099 }.map(\.id)
        return (mesh, outer, radii[1], length, segments)
    }

    private func curvedRegion() -> FEMFaceRegion {
        var region = FEMFaceRegion(triangleIndices: [], normalX: 0, normalY: 0, normalZ: 1,
                                   centroidX: 0, centroidY: 0, centroidZ: 0, area: 1)
        region.normalCoherence = 0
        return region
    }

    func testPressureOnACylinderPushesEveryNodeAlongItsOwnNormal() throws {
        let ring = ringMesh()
        let load = FEMSurfaceLoad(name: "p", region: curvedRegion(), direction: .normalInward,
                                  magnitudeKind: .pressurePascals, magnitude: 1e6)
        let forces = try XCTUnwrap(FEMNodalLoadDistribution.normalForces(load: load, mesh: ring.mesh, nodeIDs: ring.outer))
        let positions = Dictionary(uniqueKeysWithValues: ring.mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        var sum = 0.0, resultant = SIMD3<Double>.zero
        for (id, f) in forces {
            let p = try XCTUnwrap(positions[id])
            let radial = simd_normalize(SIMD3(p.x, p.y, 0))
            XCTAssertEqual(simd_dot(simd_normalize(f), radial), -1, accuracy: 1e-9, "inward, radial")
            sum += simd_length(f)
            resultant += f
        }
        // Lateral area of the 32-gon prism. A node sums the area vectors of its
        // two neighbouring facets, which meet at 2π/n: |a₁ + a₂| = (|a₁| + |a₂|)·cos(π/n).
        let n = Double(ring.segments)
        let area = n * 2 * ring.radius * sin(.pi / n) * ring.length
        XCTAssertEqual(sum, 1e6 * area * cos(.pi / n), accuracy: 1e6 * area * 1e-9)
        XCTAssertEqual(simd_length(resultant), 0, accuracy: 1e-6)
    }

    func testPressureOnHalfACylinderGivesPressureTimesProjectedArea() throws {
        let ring = ringMesh()
        let upper = ring.mesh.nodes.filter { ring.outer.contains($0.id) && $0.y > -1e-12 }.map(\.id)
        let load = FEMSurfaceLoad(name: "p", region: curvedRegion(), direction: .normalInward,
                                  magnitudeKind: .pressurePascals, magnitude: 1e6)
        let forces = try XCTUnwrap(FEMNodalLoadDistribution.normalForces(load: load, mesh: ring.mesh, nodeIDs: upper))
        let resultant = forces.values.reduce(SIMD3<Double>.zero, +)
        // Σ p·A·n over the half polygon = p · 2R · L, pointing to −y.
        XCTAssertEqual(resultant.y, -1e6 * 2 * ring.radius * ring.length, accuracy: 1e-6)
        XCTAssertEqual(resultant.x, 0, accuracy: 1e-6)
        XCTAssertEqual(resultant.z, 0, accuracy: 1e-6)
    }

    /// STEP splits a shaft seat into two half shells. Tangential forces about
    /// the axis on one half would add a net force of (2/π)·M/r and bend the
    /// shaft; the distribution must stay a pure couple with the exact moment.
    func testTorqueOnHalfACylinderIsAPureCoupleAboutTheAxis() throws {
        let ring = ringMesh()
        let upper = ring.mesh.nodes.filter { ring.outer.contains($0.id) && $0.y > -1e-12 }.map(\.id)
        let forces = FEMNodalLoadDistribution.distributedMomentForces(
            mesh: ring.mesh, nodeIDs: upper, axis: SIMD3(0, 0, 1),
            originMetres: SIMD3(0, 0, 0), magnitudeNewtonMetres: 35)
        XCTAssertFalse(forces.isEmpty)
        let result = FEMNodalLoadDistribution.resultant(forces, mesh: ring.mesh, about: .zero)
        let scale = 35 / ring.radius
        XCTAssertEqual(simd_length(result.force), 0, accuracy: scale * 1e-9, "no net force")
        XCTAssertEqual(result.moment.z, 35, accuracy: 1e-9)
        XCTAssertEqual(result.moment.x, 0, accuracy: 1e-9)
        XCTAssertEqual(result.moment.y, 0, accuracy: 1e-9)

        // A whole seat keeps the purely tangential torsion distribution.
        let full = FEMNodalLoadDistribution.distributedMomentForces(
            mesh: ring.mesh, nodeIDs: ring.outer, axis: SIMD3(0, 0, 1),
            originMetres: SIMD3(0, 0, 0), magnitudeNewtonMetres: 35)
        let positions = Dictionary(uniqueKeysWithValues: ring.mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        for (id, f) in full {
            let p = try XCTUnwrap(positions[id])
            let radial = simd_normalize(SIMD3(p.x, p.y, 0))
            XCTAssertEqual(simd_dot(simd_normalize(f), radial), 0, accuracy: 1e-9)
        }
    }

    /// Half shell of a cylinder, radius 7 mm about the line x = 3, y = −2 along z.
    private func halfShellSTL() -> (mesh: STLMesh, region: FEMFaceRegion) {
        let segments = 24
        var vertices: [Float] = [], indices: [UInt32] = []
        for k in 0...segments {
            let a = Double.pi * Double(k) / Double(segments)
            for z in [0.0, 20.0] {
                vertices += [Float(3 + 7 * cos(a)), Float(-2 + 7 * sin(a)), Float(z)]
            }
        }
        for k in 0..<segments {
            let i = UInt32(2 * k)
            indices += [i, i + 2, i + 1, i + 1, i + 2, i + 3]
        }
        let box = STLBoundingBox(minX: -4, maxX: 10, minY: -2, maxY: 5, minZ: 0, maxZ: 20)
        let mesh = STLMesh(boundingBox: box, vertices: vertices, indices: indices)
        var region = FEMFaceRegion(triangleIndices: Array(0..<mesh.triangleCount), normalX: 0, normalY: 1, normalZ: 0,
                                   centroidX: 3, centroidY: 2.5, centroidZ: 10, area: 7 * .pi * 20)
        region.normalCoherence = 0.64
        return (mesh, region)
    }

    /// Clicking a shaft seat gives its own axis line, not the world axis
    /// through the face centroid, and tells that one shell is half a seat.
    func testClickedCylinderFaceGivesItsAxisLine() throws {
        let shell = halfShellSTL()
        let axis = try XCTUnwrap(FEMPickedAxis.fitted(to: shell.region, mesh: shell.mesh))
        XCTAssertEqual(abs(axis.direction.z), 1, accuracy: 1e-6)
        XCTAssertEqual(axis.point.x, 3, accuracy: 1e-3)
        XCTAssertEqual(axis.point.y, -2, accuracy: 1e-3)
        XCTAssertEqual(axis.point.z, 10, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(axis.radiusMillimetres), 7, accuracy: 0.05)

        let fit = try XCTUnwrap(FEMCylinderFit.fit(mesh: shell.mesh, triangleIndices: shell.region.triangleIndices))
        XCTAssertEqual(fit.angularCoverage(mesh: shell.mesh, triangleIndices: shell.region.triangleIndices), 0.5, accuracy: 0.05)

        var moment = FEMSurfaceMoment(region: shell.region, axisX: axis.direction.x, axisY: axis.direction.y,
                                      axisZ: axis.direction.z, magnitudeNewtonMetres: 35)
        moment.axisOrigin = axis.point
        let resolved = try XCTUnwrap(moment.resolvedAxis(in: []))
        XCTAssertEqual(try XCTUnwrap(resolved.origin).x, 3, accuracy: 1e-3)
        let decoded = try JSONDecoder().decode(FEMSurfaceMoment.self, from: JSONEncoder().encode(moment))
        XCTAssertEqual(decoded, moment)
    }

    func testTotalNormalForceOnACurvedSelectionKeepsItsMagnitude() throws {
        let ring = ringMesh()
        let load = FEMSurfaceLoad(name: "F", region: curvedRegion(), direction: .normalOutward,
                                  magnitudeKind: .forceNewtons, magnitude: 250)
        let forces = try XCTUnwrap(FEMNodalLoadDistribution.normalForces(load: load, mesh: ring.mesh, nodeIDs: ring.outer))
        XCTAssertEqual(forces.values.reduce(0) { $0 + simd_length($1) }, 250, accuracy: 1e-9)
        let positions = Dictionary(uniqueKeysWithValues: ring.mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        for (id, f) in forces {
            let p = try XCTUnwrap(positions[id])
            XCTAssertGreaterThan(simd_dot(f, SIMD3(p.x, p.y, 0)), 0, "outward")
        }
    }

    func testWriterPushesPressureOnTheWholeShaftSeatInsteadOfOneAveragedNormal() throws {
        let deck = try torsionDeck { settings, mesh in
            settings.surfaceMoments = []
            let lateral = (0..<mesh.triangleCount).filter { abs(STLFaceClusterer.triangleNormal(mesh: mesh, triangle: $0).0) < 0.5 }
            let region = try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: lateral))
            XCTAssertTrue(region.isCurved)
            settings.surfaceLoads = [FEMSurfaceLoad(name: "Seat pressure", region: region, direction: .normalInward,
                                                    magnitudeKind: .pressurePascals, magnitude: 1e6)]
        }
        XCTAssertTrue(deck.text.contains("** Load “Seat pressure”: pressure along the local surface normal"))
        let positions = Dictionary(uniqueKeysWithValues: deck.mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        var sum = 0.0, axial = 0.0, resultant = SIMD3<Double>.zero
        for (id, f) in deck.nodalForces {
            let p = try XCTUnwrap(positions[id])
            XCTAssertLessThan(simd_dot(f, SIMD3(0, p.y, p.z)), 1e-12, "pushes towards the axis")
            sum += simd_length(f)
            axial += abs(f.x)
            resultant += f
        }
        // Voxel steps at the bar ends add a small axial share.
        XCTAssertLessThan(axial, sum * 0.02)
        // The voxel skin is a staircase: Σ|F| is p times its (larger) area, but
        // the net force of a pressure all round stays zero.
        XCTAssertGreaterThan(sum, 1e6 * 2 * Double.pi * 0.009 * 0.09)
        XCTAssertEqual(simd_length(resultant), 0, accuracy: sum * 1e-3)
    }
}
