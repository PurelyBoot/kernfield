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
            for (a, b) in zip(found, value.volumes) { XCTAssertEqual(a, b, accuracy: 1e-3, value.name) }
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
    func testTopologyExportIsASolid() throws {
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
            let url = try TopologyResultExport.exportSTEP(designSpace: design, densities: densities, projectBundleURL: bundle, projectName: "Träger", smoothing: smoothing)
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
