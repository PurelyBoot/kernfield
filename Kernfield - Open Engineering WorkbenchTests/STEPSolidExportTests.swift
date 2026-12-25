import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

/// Exported STEP solids are read back by OpenCASCADE, not only searched for text.
final class STEPSolidExportTests: XCTestCase {
    private func box(_ low: SIMD3<Float>, _ size: Float, inward: Bool = false) -> [SIMD3<Float>] {
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { low + size * SIMD3<Float>(x, y, z) }
        let quads: [[SIMD3<Float>]] = [
            [p(0, 0, 0), p(0, 1, 0), p(1, 1, 0), p(1, 0, 0)], [p(0, 0, 1), p(1, 0, 1), p(1, 1, 1), p(0, 1, 1)],
            [p(0, 0, 0), p(1, 0, 0), p(1, 0, 1), p(0, 0, 1)], [p(0, 1, 0), p(0, 1, 1), p(1, 1, 1), p(1, 1, 0)],
            [p(0, 0, 0), p(0, 0, 1), p(0, 1, 1), p(0, 1, 0)], [p(1, 0, 0), p(1, 1, 0), p(1, 1, 1), p(1, 0, 1)]
        ]
        var corners: [SIMD3<Float>] = []
        for q in quads { corners += [q[0], q[1], q[2], q[0], q[2], q[3]] }
        return inward ? corners.reversed() : corners
    }

    private func mesh(_ corners: [SIMD3<Float>]) -> STLMesh {
        var vertices: [Float] = []
        for c in corners { vertices += [c.x, c.y, c.z] }
        return STLMesh(boundingBox: .init(minX: 0, maxX: 10, minY: 0, maxY: 10, minZ: 0, maxZ: 10),
                       vertices: vertices, indices: Array(0..<UInt32(corners.count)))
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldSTEP-\(UUID().uuidString).step")
    }

    /// Volumes of the bodies OpenCASCADE finds in the file.
    private func volumes(_ url: URL) throws -> [Double] {
        var body = CADFeature.primitive(.importedBody)
        body.sourcePath = url.path
        var document = CADPartDocument.standard
        document.features = [body]
        return try OpenCASCADEBRepService.evaluatePreview(document: document).bodies.map { body in
            var total = 0.0
            for i in stride(from: 0, to: body.positions.count, by: 3) {
                let a = SIMD3<Double>(body.positions[i]), b = SIMD3<Double>(body.positions[i + 1]), c = SIMD3<Double>(body.positions[i + 2])
                total += simd_dot(a, simd_cross(b, c)) / 6
            }
            return total
        }
    }

    /// Needs no OpenCASCADE: references exist, every edge is used once per direction.
    private func check(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let text = try String(contentsOf: url, encoding: .ascii)
        var defined = Set<Substring>(), used = Set<Substring>()
        var directions: [Substring: [Bool]] = [:]
        for row in text.split(separator: "\n") where row.hasPrefix("#") {
            let parts = row.split(separator: "=", maxSplits: 1)
            defined.insert(parts[0].dropFirst())
            for piece in parts[1].split(separator: "#").dropFirst() { used.insert(piece.prefix { $0.isNumber }) }
            if parts[1].hasPrefix("ORIENTED_EDGE") {
                let edge = parts[1].split(separator: "#")[1].prefix { $0.isNumber }
                directions[edge, default: []].append(parts[1].contains(".T."))
            }
        }
        XCTAssertTrue(used.isSubset(of: defined), file: file, line: line)
        XCTAssertFalse(directions.isEmpty, file: file, line: line)
        XCTAssertTrue(directions.values.allSatisfy { $0.count == 2 && $0[0] != $0[1] }, file: file, line: line)
        XCTAssertFalse(text.contains("TESSELLATED"), file: file, line: line)
        return text
    }

    func testPiecesCavitiesAndTouchingEdges() throws {
        let cases: [(name: String, corners: [SIMD3<Float>], volumes: [Double])] = [
            ("cube", box(.zero, 2), [8]),
            // The CAD preview turns every shell outwards, so a cavity counts as 64 + 8.
            ("cavity", box(.zero, 4) + box(SIMD3(1, 1, 1), 2, inward: true), [72]),
            ("two parts", box(.zero, 1) + box(SIMD3(5, 0, 0), 2), [8, 1]),
            ("common edge", box(.zero, 1) + box(SIMD3(1, 1, 0), 1), [1, 1])
        ]
        for value in cases {
            let url = temporaryURL()
            defer { try? FileManager.default.removeItem(at: url) }
            try FacetedBRepSTEPWriter.write(mesh: mesh(value.corners), to: url)
            let text = try check(url)
            XCTAssertEqual(text.contains("BREP_WITH_VOIDS"), value.name == "cavity")
            // OpenCASCADE's convention for cavities: outward shell, used reversed.
            XCTAssertEqual(text.contains("ORIENTED_CLOSED_SHELL"), value.name == "cavity")
            guard (try? requireGmsh()) != nil else { continue }
            let found = try volumes(url).sorted(by: >)
            XCTAssertEqual(found.count, value.volumes.count, value.name)
            for (a, b) in zip(found, value.volumes) { XCTAssertEqual(a, b, accuracy: 5e-3, value.name) }
        }
    }

    /// A block with a bore and a rounded top: flat faces, one real cylinder, few
    /// curved faces, and OpenCASCADE cuts it without complaint.
    func testCurvedPartGetsSmoothFacesAndARealBore() throws {
        try requireGmsh()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldSmooth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("part.geo"), surface = folder.appendingPathComponent("part.stl")
        try """
        SetFactory("OpenCASCADE");
        Box(1) = {0, 0, 0, 40, 30, 8}; Sphere(2) = {12, 15, 8, 8};
        BooleanUnion(3) = { Volume{1}; Delete; }{ Volume{2}; Delete; };
        Cylinder(4) = {31, 15, -1, 0, 0, 20, 4};
        BooleanDifference(5) = { Volume{3}; Delete; }{ Volume{4}; Delete; };
        Mesh.MeshSizeMax = 2.5; Mesh.Binary = 1;
        """.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = try GmshSTEPConverter.gmshExecutable()
        process.arguments = ["-2", script.path, "-o", surface.path, "-format", "stl", "-v", "1"]
        try process.run()
        process.waitUntilExit()
        let mesh = try STLAnalyzer().parseSTL(at: surface.path)
        let url = folder.appendingPathComponent("part.step")
        let summary = try SmoothSolidExport.write(mesh: mesh, to: url, name: "Part")
        XCTAssertTrue(summary.isSmooth)
        XCTAssertEqual(summary.bores, 1)
        XCTAssertLessThan(summary.faces, mesh.triangleCount / 4)
        XCTAssertLessThan(summary.meanDeviation, 0.05)
        let text = try check(url)
        XCTAssertEqual(text.components(separatedBy: "CYLINDRICAL_SURFACE").count, 2)
        XCTAssertTrue(text.contains(",4.);"))
        XCTAssertTrue(text.contains("B_SPLINE_SURFACE_WITH_KNOTS"))

        var body = CADFeature.primitive(.importedBody)
        body.sourcePath = url.path
        var circle = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 12, "y": 15, "diameter": 4], sketchPlane: .xy)
        circle.sketchOffset = 0
        var hole = CADFeature.primitive(.sketchExtrude)
        hole.sketchPlane = .xy
        hole.profileSeeds = [CADPoint2D(12, 15)]
        hole.parameters = ["length": 30, "operation": Double(CADExtrudeOperation.cut.rawValue)]
        hole.sourceFeatureID = body.id
        var document = CADPartDocument.standard
        let whole = try volumes(url).reduce(0, +)
        XCTAssertEqual(whole, 9_600 + 1_072.3 - 402.1, accuracy: 60)
        document.features = [body, circle, hole]
        let bodies = try OpenCASCADEBRepService.evaluatePreview(document: document).bodies
        XCTAssertEqual(bodies.count, 1)
        var left = 0.0
        for i in stride(from: 0, to: bodies[0].positions.count, by: 3) {
            let a = SIMD3<Double>(bodies[0].positions[i]), b = SIMD3<Double>(bodies[0].positions[i + 1]), c = SIMD3<Double>(bodies[0].positions[i + 2])
            left += simd_dot(a, simd_cross(b, c)) / 6
        }
        // A 4 mm bore through 16 mm of material, a little less at the dome.
        XCTAssertEqual(whole - left, 197, accuracy: 15)
    }

    /// A plate with rounded corners, a bore and a dome: corners and bore come out as
    /// exact cylinders, and OpenCASCADE cuts the body in many places.
    func testPlateKeepsExactCornersAndCanBeCutAnywhere() throws {
        try requireGmsh()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldPlate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("part.geo"), surface = folder.appendingPathComponent("part.stl")
        try """
        SetFactory("OpenCASCADE");
        Rectangle(1) = {0, 0, 0, 60, 60, 10};
        plate[] = Extrude {0, 0, 8} { Surface{1}; };
        Sphere(20) = {30, 30, 8, 12};
        BooleanUnion(30) = { Volume{plate[1]}; Delete; }{ Volume{20}; Delete; };
        Cylinder(40) = {10, 10, -1, 0, 0, 20, 4};
        BooleanDifference(50) = { Volume{30}; Delete; }{ Volume{40}; Delete; };
        Mesh.MeshSizeMax = 2.5; Mesh.Binary = 1;
        """.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = try GmshSTEPConverter.gmshExecutable()
        process.arguments = ["-2", script.path, "-o", surface.path, "-format", "stl", "-v", "1"]
        try process.run()
        process.waitUntilExit()
        let url = folder.appendingPathComponent("part.step")
        let summary = try SmoothSolidExport.write(mesh: try STLAnalyzer().parseSTL(at: surface.path), to: url, name: "Plate")
        XCTAssertTrue(summary.isSmooth)
        XCTAssertEqual(summary.bores, 1)
        let text = try check(url)
        let radii = text.split(separator: "\n").filter { $0.contains("CYLINDRICAL_SURFACE") }
            .compactMap { row in row.split(separator: ",").last.flatMap { Double($0.prefix { $0 != ")" }) } }.sorted()
        XCTAssertEqual(radii.count, 5)
        for (found, expected) in zip(radii, [4, 10, 10, 10, 10] as [Double]) { XCTAssertEqual(found, expected, accuracy: 0.05) }

        let whole = try volumes(url).reduce(0, +)
        var body = CADFeature.primitive(.importedBody)
        body.sourcePath = url.path
        for (x, y) in [(30.0, 30.0), (42, 30), (18, 24), (54, 54), (10, 14), (30, 2)] {
            var circle = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": x, "y": y, "diameter": 7], sketchPlane: .xy)
            circle.sketchOffset = 0
            var hole = CADFeature.primitive(.sketchExtrude)
            hole.sketchPlane = .xy
            hole.profileSeeds = [CADPoint2D(x, y)]
            hole.parameters = ["length": 40, "operation": Double(CADExtrudeOperation.cut.rawValue)]
            hole.sourceFeatureID = body.id
            var document = CADPartDocument.standard
            document.features = [body, circle, hole]
            let bodies = try OpenCASCADEBRepService.evaluatePreview(document: document).bodies
            XCTAssertEqual(bodies.count, 1, "\(x) \(y)")
            var left = 0.0
            for piece in bodies { for i in stride(from: 0, to: piece.positions.count, by: 3) {
                left += simd_dot(SIMD3<Double>(piece.positions[i]), simd_cross(SIMD3<Double>(piece.positions[i + 1]), SIMD3<Double>(piece.positions[i + 2]))) / 6
            } }
            // 7 mm bore: at most through 20 mm of dome, at least part of the 8 mm plate.
            XCTAssertGreaterThan(whole - left, 100, "\(x) \(y)")
            XCTAssertLessThan(whole - left, 790, "\(x) \(y)")
        }
    }

    /// A stand with a round top on a plate: every preserved face comes back as the
    /// face it was in the original, whatever the voxel grid made of it.
    func testPreservedFacesStayTheFacesOfTheOriginal() throws {
        try requireGmsh()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldStand-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("part.geo"), surface = folder.appendingPathComponent("part.stl")
        try """
        SetFactory("OpenCASCADE");
        Rectangle(1) = {-45, -25, 0, 90, 50, 10};
        plate[] = Extrude {0, 0, 8} { Surface{1}; };
        Box(20) = {-30, -10, 4, 60, 20, 46};
        Cylinder(21) = {0, -10, 50, 0, 20, 0, 30};
        BooleanUnion(22) = { Volume{20}; Delete; }{ Volume{21}; Delete; };
        BooleanUnion(30) = { Volume{plate[1]}; Delete; }{ Volume{22}; Delete; };
        Cylinder(40) = {-37, 17, -1, 0, 0, 20, 4};
        BooleanDifference(50) = { Volume{30}; Delete; }{ Volume{40}; Delete; };
        Mesh.MeshSizeMax = 1.5; Mesh.Binary = 1;
        """.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = try GmshSTEPConverter.gmshExecutable()
        process.arguments = ["-2", script.path, "-o", surface.path, "-format", "stl", "-v", "1"]
        try process.run()
        process.waitUntilExit()
        let part = try STLAnalyzer().parseSTL(at: surface.path)

        // Preserved: the whole plate with its hole, and the round top.
        func corner(_ t: Int, _ k: Int) -> SIMD3<Double> { let i = 3 * Int(part.indices[3 * t + k]); return SIMD3(Double(part.vertices[i]), Double(part.vertices[i + 1]), Double(part.vertices[i + 2])) }
        let kept = (0..<part.triangleCount).filter { t in
            let p = (0..<3).map { corner(t, $0) }
            return p.allSatisfy { $0.z < 8 + 1e-3 } || p.allSatisfy { $0.z > 50 - 1e-3 && abs(hypot($0.x, $0.z - 50) - 30) < 1e-3 }
        }
        let region = FEMFaceRegion(id: UUID(), triangleIndices: kept, normalX: 0, normalY: 0, normalZ: 1, centroidX: 0, centroidY: 0, centroidZ: 0, area: 1)
        let preserved = try XCTUnwrap(TopologyPreservedFaces(mesh: part, regions: [region]))
        let shell = try XCTUnwrap(preserved.shell())
        XCTAssertEqual(shell.faces.count, 12)
        let rounds = shell.faces.map(\.surface).filter { !$0.isPlane }.sorted { $0.radius < $1.radius }
        XCTAssertEqual(rounds.map(\.radius), [4, 10, 10, 10, 10, 30])
        XCTAssertEqual(rounds.map(\.isHole), [true, false, false, false, false, false])
        XCTAssertEqual(shell.borders.map(\.count).sorted(), [1, 1])

        // A proposal with a window in the stand.
        let space = try STLMeshPrep.voxelize(mesh: part, cellSizeMillimetres: 1.6)
        var densities = space.solid.map { $0 ? Float(1) : 0 }
        for z in 0..<space.nz { for y in 0..<space.ny { for x in 0..<space.nx {
            let px = space.minX + (Double(x) + 0.5) * space.dx, pz = space.minZ + (Double(z) + 0.5) * space.dz
            if hypot(px, (pz - 42) / 1.6) < 14 { densities[space.index(x, y, z)] = 0 }
        } } }
        let solid = TopologyResultExport.keptSolid(designSpace: space, densities: densities)
        let mesh = try TopologyResultExport.smoothedShellMesh(from: solid, preserving: space, preserved: preserved)
        let url = folder.appendingPathComponent("part.step")
        let summary = try TopologyResultExport.writeSTEP(mesh: mesh, smoothing: .strong, to: url, name: "Stand", preserved: preserved)
        XCTAssertTrue(summary.isSmooth)
        XCTAssertEqual(summary.preservedFaces, 12)
        XCTAssertLessThan(summary.meanDeviation, 0.1)
        let text = try check(url)
        let radii = text.split(separator: "\n").filter { $0.contains("CYLINDRICAL_SURFACE") }
            .compactMap { row in row.split(separator: ",").last.flatMap { Double($0.prefix { $0 != ")" }) } }.sorted()
        XCTAssertEqual(radii, [4, 10, 10, 10, 10, 30])
        let whole = try volumes(url)
        XCTAssertEqual(whole.count, 1)
        XCTAssertEqual(whole[0], Double(solid.solidCellCount) * solid.dx * solid.dy * solid.dz, accuracy: 0.03 * whole[0])
    }

    /// Cones and their edges are read back from the triangles, a free-form face is left out.
    func testShapesAreReadBackFromTriangles() throws {
        // A cone frustum with 45 degrees, radius 10 to 6, height 4.
        let n = 60
        var points: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(0, 0, 4)], triangles: [SIMD3<Int>] = []
        for k in 0..<n { let a = 2 * .pi * Double(k) / Double(n); points += [SIMD3(10 * cos(a), 10 * sin(a), 0), SIMD3(6 * cos(a), 6 * sin(a), 4)] }
        for k in 0..<n {
            let a = 2 + 2 * k, b = 2 + 2 * ((k + 1) % n)
            triangles += [SIMD3(0, b, a), SIMD3(1, a + 1, b + 1), SIMD3(a, b, b + 1), SIMD3(a, b + 1, a + 1)]
        }
        let shell = try XCTUnwrap(PreservedShell(points: points, triangles: triangles, kept: Array(repeating: true, count: triangles.count)))
        XCTAssertEqual(shell.faces.count, 3)
        let cone = try XCTUnwrap(shell.faces.first { !$0.surface.isPlane })
        XCTAssertEqual(abs(cone.surface.slope), 1, accuracy: 1e-9)
        XCTAssertNotNil(cone.seam)
        XCTAssertTrue(shell.borders.allSatisfy(\.isEmpty))
        XCTAssertEqual(shell.edges.count, 4)
        for p in points[2...] { XCTAssertEqual(cone.surface.distance(p), 0, accuracy: 1e-9) }

        // A disc whose upper edge is rounded all the way: the rounding is left out, the rest stays.
        var disc: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(0, 0, 10)], skin: [SIMD3<Int>] = []
        var profile: [(r: Double, z: Double)] = [(20, 0)]
        for i in 0...8 { let a = Double.pi / 2 * Double(i) / 8; profile.append((17 + 3 * cos(a), 7 + 3 * sin(a))) }
        for p in profile { for k in 0..<n { let a = 2 * .pi * Double(k) / Double(n); disc.append(SIMD3(p.r * cos(a), p.r * sin(a), p.z)) } }
        for k in 0..<n {
            let l = (k + 1) % n, top = 2 + n * (profile.count - 1)
            skin += [SIMD3(0, 2 + l, 2 + k), SIMD3(1, top + k, top + l)]
            for i in 0..<profile.count - 1 { let a = 2 + n * i; skin += [SIMD3(a + k, a + l, a + n + l), SIMD3(a + k, a + n + l, a + n + k)] }
        }
        let rounded = try XCTUnwrap(PreservedShell(points: disc, triangles: skin, kept: Array(repeating: true, count: skin.count)))
        XCTAssertEqual(rounded.faces.filter(\.surface.isPlane).count, 2)
        XCTAssertEqual(rounded.faces.filter { !$0.surface.isPlane }.map(\.surface.radius), [20])

        // An egg has none of these shapes.
        // Far from the origin an STL file is coarser and small pieces look like cylinders.
        for far in [0.0, 100_000] {
            let n = 16, m = 32
            var egg: [SIMD3<Double>] = [SIMD3(far, 0, -14), SIMD3(far, 0, 14)], sides: [SIMD3<Int>] = []
            for j in 1..<n { for k in 0..<m {
                let u = Double.pi * Double(j) / Double(n), v = 2 * Double.pi * Double(k) / Double(m)
                egg.append(SIMD3(far + 9 * sin(u) * cos(v), 7 * sin(u) * sin(v), -14 * cos(u)))
            } }
            func at(_ j: Int, _ k: Int) -> Int { j == 0 ? 0 : j == n ? 1 : 2 + m * (j - 1) + k % m }
            for j in 0..<n { for k in 0..<m { for t in [SIMD3(at(j, k), at(j, k + 1), at(j + 1, k + 1)), SIMD3(at(j, k), at(j + 1, k + 1), at(j + 1, k))] where t.x != t.y && t.y != t.z && t.z != t.x { sides.append(t) } } }
            XCTAssertNil(PreservedShell(points: egg, triangles: sides, kept: Array(repeating: true, count: sides.count)))
        }
    }

    func testOpenSurfaceIsRefused() {
        let url = temporaryURL()
        XCTAssertThrowsError(try FacetedBRepSTEPWriter.write(mesh: mesh(Array(box(.zero, 2).dropLast(3))), to: url))
        XCTAssertThrowsError(try FacetedBRepSTEPWriter.write(mesh: mesh([]), to: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testNamesAreEscaped() {
        XCTAssertEqual(FacetedBRepSTEPWriter.stepText("Bob's \\ Träger"), "Bob''s \\\\ Tr\\X2\\00E4\\X0\\ger")
        XCTAssertEqual(FacetedBRepSTEPWriter.stepText("ÄÖ"), "\\X2\\00C400D6\\X0\\")
    }

    /// The export button of Topo-Opt, for every smoothing.
    @MainActor
    func testTopologyExportIsASolid() async throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("Träger-\(UUID().uuidString).kernfield")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let n = 12
        let design = VoxelSolid(nx: n, ny: n, nz: 4, minX: -6, minY: -6, minZ: 0, dx: 1, dy: 1, dz: 1, solid: Array(repeating: true, count: n * n * 4))
        var densities = [Float](repeating: 1, count: n * n * 4)
        for z in 0..<4 { for y in 4..<8 { for x in 4..<8 { densities[design.index(x, y, z)] = 0 } } }
        // Two holes that touch along an edge.
        for z in 0..<4 { for y in 8..<10 { for x in 8..<10 { densities[design.index(x, y, z)] = 0 } } }
        let kept = Double(densities.filter { $0 > 0.5 }.count)
        for smoothing in TopologySurfaceSmoothing.allCases {
            let url = try await TopologyResultExport.exportSTEP(designSpace: design, densities: densities, projectBundleURL: bundle, projectName: "Träger", smoothing: smoothing).url
            _ = try check(url)
            guard (try? requireGmsh()) != nil else { continue }
            let found = try volumes(url)
            XCTAssertEqual(found.count, 1, smoothing.rawValue)
            XCTAssertEqual(found.reduce(0, +), kept, accuracy: kept * 0.03, smoothing.rawValue)
        }
    }

    // MARK: Size

    /// A proposal must be as large as the part, also when the grid has to be coarser.
    @MainActor
    func testCoarserGridKeepsTheSizeOfThePart() throws {
        let size: Float = 40
        let part = STLMesh(boundingBox: .init(minX: 0, maxX: 40, minY: 0, maxY: 40, minZ: 0, maxZ: 40),
                           vertices: box(.zero, size).flatMap { [$0.x, $0.y, $0.z] }, indices: Array(0..<36))
        let region = FEMFaceRegion(triangleIndices: [2, 3], normalX: 0, normalY: 0, normalZ: 1, centroidX: 20, centroidY: 20, centroidZ: 40, area: 1600)
        let fine = try STLMeshPrep.voxelize(mesh: part, cellSizeMillimetres: 2)
        var input = GenerativeDesignInput(designSpace: fine, stlMesh: part, youngsModulusPa: 70e9, poissonsRatio: 0.3, densityKgM3: 2700)
        input.loads = [GenerativeDesignInput.Load(name: "Load", region: region, force: SIMD3(0, 0, -100))]
        input.fixMinZ = true
        var settings = GenerativeDesignSettings()
        settings.maxElements = 1_500
        let domain = try GenerativeDesignDomain.build(input: input, settings: settings)
        let solid = domain.voxelSolid(domain.inMesh)
        XCTAssertLessThanOrEqual(solid.solidCellCount, 1_500)
        XCTAssertGreaterThan(solid.solidCellCount, 1_000)
        let surface = try TopologySmoothSurface.build(from: solid, original: solid, smoothing: .strong).mesh.boundingBox
        for (value, expected) in [(surface.minX, 0.0), (surface.maxX, 40), (surface.minY, 0), (surface.maxY, 40), (surface.minZ, 0), (surface.maxZ, 40)] {
            XCTAssertEqual(value, expected, accuracy: 0.01)
        }
        // Without the part, blocks of cells are merged as before.
        input.stlMesh = nil
        XCTAssertGreaterThan(try GenerativeDesignDomain.build(input: input, settings: settings).coarsening, 1)
    }

    @MainActor
    func test3MFExportNamesMillimetres() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("KF3MF-\(UUID().uuidString).kernfield")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let design = VoxelSolid(nx: 4, ny: 4, nz: 4, minX: 0, minY: 0, minZ: 0, dx: 2, dy: 2, dz: 2, solid: Array(repeating: true, count: 64))
        let url = try TopologyResultExport.export3MF(designSpace: design, densities: Array(repeating: 1, count: 64), projectBundleURL: bundle, projectName: "Part")
        XCTAssertEqual(url.pathExtension, "3mf")
        let folder = bundle.appendingPathComponent("unpacked")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", url.path, "-d", folder.path]
        try process.run()
        process.waitUntilExit()
        let model = try String(contentsOf: folder.appendingPathComponent("3D/3dmodel.model"), encoding: .utf8)
        XCTAssertTrue(model.contains("unit=\"millimeter\""))
        XCTAssertTrue(model.contains("x=\"8.00000\""))
        XCTAssertFalse(model.contains("x=\"9."))
    }
}
