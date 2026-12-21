//
//  STEPAssemblySelectionTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  A vehicle STEP carries helper bodies (a driver manikin's vision cone and
//  reach envelopes, rule templates) that ended up in the work mesh as a huge
//  shell. The import now reads the assembly tree first; parts can be left
//  out and one-sided parts mirrored before the work mesh is built.
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class STEPAssemblySelectionTests: XCTestCase {
    private let listing = """
    A\t1\tCAR
    A\t1.1\tCHASSIS
    P\t1.1.1\tFRAME\t1
    P\t1.1.2\tSEAT\t2
    A\t1.2\tDRIVER
    A\t1.2.1\tHEAD
    P\t1.2.1.1\tPERIPHERAL_M_CUSTOM<<M_CUSTOM>>\t3
    P\t1.2.1.2\tSKULL\t4
    P\t1.3\tCAR-RL-05_ROLLOVER_ENVELOPE\t5
    P\t1.4\t=>[0:1:1:7]\t6
    """

    private func structure() -> STEPAssemblyStructure {
        STEPAssemblyStructure.parse(
            listing: listing, triangleCounts: [2, 1, 3, 1, 1, 1],
            previewSTLURL: URL(fileURLWithPath: "/dev/null")
        )
    }

    func testListingBecomesATreeWithContiguousPartRanges() throws {
        let tree = structure()
        XCTAssertEqual(tree.partCount, 6)
        XCTAssertTrue(tree.isAssembly)
        XCTAssertEqual(tree.roots.map(\.path), ["1"])
        XCTAssertEqual(tree.roots[0].children?.map(\.path), ["1.1", "1.2", "1.3", "1.4"])
        XCTAssertEqual(tree.node(at: "1.2")?.partRange, 2..<4)
        XCTAssertEqual(tree.node(at: "1.2.1.1")?.partIndex, 2)
        XCTAssertNil(tree.node(at: "1.2.1.1")?.children, "parts show no disclosure triangle")
        XCTAssertEqual(tree.node(at: "1.4")?.displayName, "Body 1.4")
        XCTAssertEqual(tree.partTriangleOffsets, [0, 2, 3, 6, 7, 8, 9])
        XCTAssertEqual(STEPAssemblyStructure.partIndex(ofTriangle: 4, offsets: tree.partTriangleOffsets), 2)
        XCTAssertEqual(STEPAssemblyStructure.partIndex(ofTriangle: 0, offsets: tree.partTriangleOffsets), 0)
        XCTAssertNil(STEPAssemblyStructure.partIndex(ofTriangle: 9, offsets: tree.partTriangleOffsets))
    }

    func testIncludingAPartBelowALeftOutAssemblyKeepsItsSiblingsOut() {
        let tree = structure()
        var selection = STEPAssemblySelection()
        selection.setIncluded(false, path: "1.2", in: tree)
        XCTAssertTrue(selection.isExcluded("1.2.1.2"))
        selection.setIncluded(true, path: "1.2.1.2", in: tree)
        XCTAssertFalse(selection.isExcluded("1.2.1.2"))
        XCTAssertTrue(selection.isExcluded("1.2.1.1"), "the vision cone stays out")
        XCTAssertEqual(selection.excludedPaths, ["1.2.1.1"])
        XCTAssertEqual(selection.partStates(in: tree).map(\.included), [true, true, false, true, true, true])
    }

    func testMirroringFollowsTheTreeAndOnlyIncludedPartsAreMirrored() {
        let tree = structure()
        var selection = STEPAssemblySelection()
        selection.setMirrored(true, path: "1.1", in: tree)
        selection.setIncluded(false, path: "1.1.2", in: tree)
        let states = selection.partStates(in: tree)
        XCTAssertEqual(states.map(\.mirrored), [true, false, false, false, false, false])
        selection.setMirrored(false, path: "1.1.1", in: tree)
        XCTAssertEqual(selection.mirroredPaths, ["1.1.2"])
        XCTAssertEqual(selection.pathsToDescend, ["1", "1.1"])
        XCTAssertFalse(selection.isEmpty)
    }

    func testHelperBodiesAreSuggestedByNameButRealPartsAreNot() {
        let suggested = STEPAssemblySelection.suggestedHelperNodes(in: structure()).map(\.path)
        XCTAssertEqual(suggested, ["1.2.1.1", "1.3"])
    }

    func testSelectionScriptDropsMirrorsAndDescendsOnlyWhereNeeded() {
        var selection = STEPAssemblySelection()
        selection.excludedPaths = ["1.2.1.1"]
        selection.mirroredPaths = ["1.1"]
        selection.mirrorPlane = STEPMirrorPlane(axis: .y, offset: 12.5)
        let script = OCCSTEPTessellator.scriptContents(
            stepPath: "/tmp/car.stp", stlPath: "/tmp/car.stl", options: .medium, selection: selection
        )
        XCTAssertTrue(script.contains("ReadStep D {/tmp/car.stp}"))
        XCTAssertTrue(script.contains("foreach p {1.2.1.1} { set kf_excl($p) 1 }"))
        XCTAssertTrue(script.contains("foreach p {1.1} { set kf_mir($p) 1 }"))
        XCTAssertTrue(script.contains("foreach p {1 1.2 1.2.1} { set kf_desc($p) 1 }"))
        XCTAssertTrue(script.contains("tmirror kf_m$kf_m 0 12.5 0 0 1 0"))
        XCTAssertTrue(script.contains("incmesh kf_sel"))
        XCTAssertTrue(script.contains("writestl kf_sel {/tmp/car.stl} 1"))
        let plain = OCCSTEPTessellator.scriptContents(stepPath: "/tmp/car.stp", stlPath: "/tmp/car.stl", options: .medium)
        XCTAssertTrue(plain.contains("testreadstep {/tmp/car.stp} s"), "without a selection the fast reader stays")
    }

    func testDisplayMeshSmoothsCurvedFacesButKeepsCreases() {
        // Unit cube: 12 triangles, 8 corners with three 90° creases each.
        let c: [SIMD3<Float>] = [[0,0,0],[1,0,0],[1,1,0],[0,1,0],[0,0,1],[1,0,1],[1,1,1],[0,1,1]]
        let faces = [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[3,7,6],[3,6,2],[0,4,7],[0,7,3],[1,2,6],[1,6,5]]
        let cube = STEPPartDisplayMesh.build(corners: faces.flatMap { $0.map { c[$0] } })
        XCTAssertEqual(cube.triangleCount, 12)
        XCTAssertEqual(cube.positions.count, 24, "every cube corner splits into three sharp normals")
        for n in cube.normals { XCTAssertEqual(simd_length(n), 1, accuracy: 1e-5) }
        XCTAssertEqual(cube.boundsMax, SIMD3<Float>(1, 1, 1))

        // Shallow fan of a cylinder (10° steps): one smooth normal per node.
        var corners: [SIMD3<Float>] = []
        for k in 0..<6 {
            let a0 = Float(k) * 10 * .pi / 180, a1 = Float(k + 1) * 10 * .pi / 180
            let p0 = SIMD3<Float>(cos(a0), sin(a0), 0), p1 = SIMD3<Float>(cos(a1), sin(a1), 0)
            let q0 = p0 + [0, 0, 1], q1 = p1 + [0, 0, 1]
            corners += [p0, p1, q1, p0, q1, q0]
        }
        let fan = STEPPartDisplayMesh.build(corners: corners)
        XCTAssertEqual(fan.positions.count, 14, "7 × 2 nodes, no split below the crease angle")
        // The middle node's normal points radially (averaged), not along a facet.
        let middle = fan.positions.indices.first { simd_distance(fan.positions[$0], SIMD3<Float>(cos(.pi / 6), sin(.pi / 6), 0)) < 1e-5 }!
        XCTAssertEqual(simd_dot(fan.normals[middle], SIMD3<Float>(cos(.pi / 6), sin(.pi / 6), 0)), 1, accuracy: 1e-3)
    }

    func testDisplayMeshReadsBinarySTLTrianglesOfOnePart() {
        var data = Data()
        func triangle(_ v: [Float]) {
            for value in [0, 0, 1] + v { var bits = Float(value).bitPattern.littleEndian; data.append(Data(bytes: &bits, count: 4)) }
            data.append(Data(count: 2))
        }
        triangle([0, 0, 0, 1, 0, 0, 0, 1, 0])
        triangle([5, 0, 0, 6, 0, 0, 5, 1, 0])
        triangle([6, 0, 0, 6, 1, 0, 5, 1, 0])
        let part = STEPPartDisplayMesh.build(stlTriangles: data, range: 1..<3)
        XCTAssertEqual(part.triangleCount, 2)
        XCTAssertEqual(part.positions.count, 4)
        XCTAssertEqual(part.boundsMin, SIMD3<Float>(5, 0, 0))
    }

    func testHelperSuggestionsCatchJigsDummyWheelsAndSkeletons() {
        let listing = """
        A\t1\tCAR
        A\t1.1\tCAR-FR-CHASSIS
        A\t1.1.1\tCAR_FR_WELDING_JIG
        P\t1.1.1.1\tCAR_FR_WJ_BODENPLATTE\t1
        P\t1.1.2\tCAR-FR-06-SUSPENSION-SKEL\t2
        P\t1.1.3\tCAR-HV-01_CASE_DUMMY\t3
        A\t1.2\tCAR-VD-FAHRWERKSPUNKTE
        P\t1.2.1\tCAR-VD-DUMMYWHEELS\t4
        P\t1.3\tCAR-FR-05_IA\t5
        """
        let tree = STEPAssemblyStructure.parse(listing: listing, triangleCounts: [1, 1, 1, 1, 1], previewSTLURL: URL(fileURLWithPath: "/dev/null"))
        let paths = STEPAssemblySelection.suggestedHelperNodes(in: tree).map(\.path)
        XCTAssertEqual(paths, ["1.1.1", "1.1.2", "1.2.1"], "jig, skeleton and dummy wheels; the HV case stand-in and the attenuator stay")
    }

    // MARK: - OpenCASCADE round trip

    /// Nested assembly: sub-assembly (two boxes, moved +50 in y) and a
    /// helper box high above. Left out: the helper; mirrored: the
    /// sub-assembly across y = 0.
    func testOpenCASCADEReadsTheTreeAndTessellatesOnlyTheSelection() throws {
        guard OCCSTEPTessellator.drawExecutable() != nil else { throw XCTSkip("OpenCASCADE DRAWEXE is not installed on this Mac.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-assembly-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let step = directory.appendingPathComponent("car.step")
        try OCCSTEPTessellator.run(script: """
        pload MODELING DATAEXCHANGE OCAF XDE
        box b1 10 10 10
        box b2 5 5 5
        ttranslate b2 20 0 0
        compound b1 b2 sub
        ttranslate sub 0 50 0
        box helper 3 3 3
        ttranslate helper 0 0 100
        compound sub helper top
        XNewDoc D
        XAddShape D top 1
        WriteStep D {\(step.path)}
        puts "KERNFIELD_PHASE done"
        exit

        """, masterURL: step, cancellation: nil, progress: nil)

        let preview = directory.appendingPathComponent("preview.stl")
        let tree = try OCCSTEPTessellator.readStructure(masterURL: step, previewSTL: preview)
        XCTAssertEqual(tree.partCount, 3)
        XCTAssertTrue(tree.parts.allSatisfy { $0.triangleCount > 0 })
        let previewMesh = try STLAnalyzer().parseSTL(at: preview.path)
        XCTAssertEqual(previewMesh.boundingBox.maxZ, 103, accuracy: 0.01)
        XCTAssertEqual(previewMesh.boundingBox.minY, 0, accuracy: 0.01)

        // Find the helper (the part above z = 50) and the sub-assembly.
        let offsets = tree.partTriangleOffsets
        let helperIndex = try XCTUnwrap(tree.parts.indices.first { index in
            (offsets[index]..<offsets[index + 1]).contains { triangle in
                (0..<3).contains { c in previewMesh.vertices[Int(previewMesh.indices[triangle * 3 + c]) * 3 + 2] > 50 }
            }
        })
        let helperPath = tree.parts[helperIndex].path
        let subPath = try XCTUnwrap(tree.roots.first?.children?.first { !$0.isPart }).path

        var selection = STEPAssemblySelection()
        selection.setIncluded(false, path: helperPath, in: tree)
        selection.setMirrored(true, path: subPath, in: tree)
        selection.mirrorPlane = STEPMirrorPlane(axis: .y, offset: 0)

        let work = directory.appendingPathComponent("work.stl")
        try OCCSTEPTessellator.tessellate(masterURL: step, outputSTL: work, options: .draft, selection: selection)
        let mesh = try STLAnalyzer().parseSTL(at: work.path)
        XCTAssertEqual(mesh.boundingBox.maxZ, 10, accuracy: 0.01, "the helper is left out")
        XCTAssertEqual(mesh.boundingBox.minY, -60, accuracy: 0.01, "the mirrored copy sits at y = -60…-50")
        XCTAssertEqual(mesh.boundingBox.maxY, 60, accuracy: 0.01)
        XCTAssertEqual(Self.signedVolume(mesh), 2 * (1000 + 125), accuracy: 1, "mirrored solids keep outward normals")

        // The Gmsh path gets a STEP of the selection.
        let selected = directory.appendingPathComponent("selected.step")
        try OCCSTEPTessellator.writeSelectedSTEP(masterURL: step, selection: selection, to: selected)
        let reread = directory.appendingPathComponent("reread.stl")
        try OCCSTEPTessellator.tessellate(masterURL: selected, outputSTL: reread, options: .draft)
        let rereadMesh = try STLAnalyzer().parseSTL(at: reread.path)
        XCTAssertEqual(rereadMesh.boundingBox.minY, -60, accuracy: 0.01)
        XCTAssertEqual(rereadMesh.boundingBox.maxZ, 10, accuracy: 0.01)

        var nothing = STEPAssemblySelection()
        nothing.setIncluded(false, path: "1", in: tree)
        XCTAssertThrowsError(try OCCSTEPTessellator.tessellate(masterURL: step, outputSTL: work, options: .draft, selection: nothing)) { error in
            guard case GeometryImportError.emptySTEPSelection = error else { return XCTFail("\(error)") }
        }
    }

    private static func signedVolume(_ mesh: STLMesh) -> Double {
        var volume = 0.0
        for t in 0..<mesh.triangleCount {
            let p = (0..<3).map { c -> SIMD3<Double> in
                let v = Int(mesh.indices[t * 3 + c]) * 3
                return SIMD3(Double(mesh.vertices[v]), Double(mesh.vertices[v + 1]), Double(mesh.vertices[v + 2]))
            }
            volume += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
        }
        return volume
    }
}
