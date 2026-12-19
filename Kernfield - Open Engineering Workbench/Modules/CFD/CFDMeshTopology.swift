//
//  CFDMeshTopology.swift
//  Kernfield - Open Engineering Workbench
//
//  Block topology of the blockMesh background for external flow. The body is
//  still cut in and snapped by snappyHexMesh; the topology decides how the
//  level-0 background cells are arranged around it:
//  - cartesian: one uniform hexahedral block (previous behaviour).
//  - hGrid: block-structured H-topology. Grid lines run straight through the
//    domain; blocks are split at the body box plus a margin, cells stay at the
//    chosen size near the body and grow geometrically (≤ 4×) to the far field.
//  - cGrid: C-topology in the plane spanned by flow and lift direction. The
//    upstream boundary is a half circle (inlet), the wake is a rectangle, and
//    the layout is extruded along the span. Meant for slender bodies such as
//    wings and profiles in free stream.
//

import Foundation
import simd

enum CFDMeshTopology: String, CaseIterable, Identifiable, Codable, Sendable {
    case cartesian
    case hGrid
    case cGrid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cartesian: return L("Cartesian (one block)")
        case .hGrid: return L("H-grid")
        case .cGrid: return L("C-grid")
        }
    }

    var summary: String {
        switch self {
        case .cartesian:
            return L("One uniform block across the wind tunnel. Robust default for any body.")
        case .hGrid:
            return L("Blocks split at the body: cell size near the body, cells grow up to 4× towards the far field. Fewer background cells in large domains.")
        case .cGrid:
            return L("Half-circle inlet around the front, rectangular wake, extruded along the span. For slender bodies (wings, profiles) in free stream.")
        }
    }
}

/// Geometric frame of an external-flow domain: streamwise axis `s` (with the
/// sign of the flow), up/lift axis `n` (with the sign of up) and span axis `t`.
/// Inlet and outlet are normal to `s`; floor and ceiling normal to `n`; the
/// sides normal to `t`. All faces but inlet and outlet are parallel to the flow.
struct CFDFlowFrame: Equatable, Sendable {
    let streamAxis: Int
    let streamSign: Double
    let normalAxis: Int
    let normalSign: Double
    let spanAxis: Int

    /// `upDirection` nil (or along the flow) uses `CFDUpDirection.automatic`.
    init(flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil) {
        let up = (upDirection ?? .automatic(for: flowDirection)).resolved(for: flowDirection)
        streamAxis = flowDirection.axis
        streamSign = flowDirection.sign
        normalAxis = up.axis
        normalSign = up.sign
        spanAxis = 3 - streamAxis - normalAxis
    }

    static func patchName(axis: Int, isMax: Bool) -> String {
        ["x", "y", "z"][axis] + (isMax ? "max" : "min")
    }

    var inletPatch: String { Self.patchName(axis: streamAxis, isMax: streamSign < 0) }
    var outletPatch: String { Self.patchName(axis: streamAxis, isMax: streamSign > 0) }
    /// Face below the body (the ground with a fixed or moving floor).
    var floorPatch: String { Self.patchName(axis: normalAxis, isMax: normalSign < 0) }
    var ceilingPatch: String { Self.patchName(axis: normalAxis, isMax: normalSign > 0) }
    var sidePatches: [String] { [Self.patchName(axis: spanAxis, isMax: false), Self.patchName(axis: spanAxis, isMax: true)] }

    func point(s: Double, n: Double, t: Double) -> SIMD3<Double> {
        var p = SIMD3<Double>(0, 0, 0)
        p[streamAxis] = s
        p[normalAxis] = n
        p[spanAxis] = t
        return p
    }
}

extension ComputationalDomain {
    func lower(_ axis: Int) -> Double { [minX, minY, minZ][axis] }
    func upper(_ axis: Int) -> Double { [maxX, maxY, maxZ][axis] }
}

extension STLBoundingBox {
    func lower(_ axis: Int) -> Double { [minX, minY, minZ][axis] }
    func upper(_ axis: Int) -> Double { [maxX, maxY, maxZ][axis] }
}

// MARK: - Block layout

struct CFDBlockMeshBlock: Equatable, Sendable {
    /// Eight vertex indices in blockMesh hex order (right-handed).
    var vertices: [Int]
    var cells: [Int]
    /// simpleGrading expansion ratios (last / first cell) per local direction.
    var grading: [Double]
}

struct CFDBlockMeshArc: Equatable, Sendable {
    var from: Int
    var to: Int
    var through: SIMD3<Double>
}

struct CFDBlockMeshLayout: Equatable, Sendable {
    var topology: CFDMeshTopology
    var vertices: [SIMD3<Double>]
    var blocks: [CFDBlockMeshBlock]
    var arcs: [CFDBlockMeshArc]
    /// Patch name → boundary faces (four vertex indices, outward normal).
    var patches: [(name: String, faces: [[Int]])]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.topology == rhs.topology && lhs.vertices == rhs.vertices && lhs.blocks == rhs.blocks
            && lhs.arcs == rhs.arcs && lhs.patches.map(\.name) == rhs.patches.map(\.name)
            && lhs.patches.map(\.faces) == rhs.patches.map(\.faces)
    }

    var cellCount: Int { blocks.reduce(0) { $0 + $1.cells.reduce(1, *) } }

    /// Patch name without its type prefix (`wall:`, `symmetry:`).
    static func plainName(_ name: String) -> String {
        for prefix in ["wall:", "symmetry:"] where name.hasPrefix(prefix) { return String(name.dropFirst(prefix.count)) }
        return name
    }

    /// Local hex faces in blockMesh numbering (outward for a right-handed hex).
    static let hexFaces: [[Int]] = [[0, 4, 7, 3], [1, 2, 6, 5], [0, 1, 5, 4], [3, 7, 6, 2], [0, 3, 2, 1], [4, 5, 6, 7]]
    /// Local hex edges grouped by direction (i, j, k).
    static let hexEdges: [[(Int, Int)]] = [
        [(0, 1), (3, 2), (7, 6), (4, 5)],
        [(0, 3), (1, 2), (5, 6), (4, 7)],
        [(0, 4), (1, 5), (2, 6), (3, 7)]
    ]

    /// Topological consistency checks blockMesh would otherwise only report
    /// at run time: positive block volumes, matching cell counts on shared
    /// edges, every outer face in exactly one patch and no patch face inside.
    func validationErrors() -> [String] {
        var errors: [String] = []
        for (index, block) in blocks.enumerated() {
            guard block.vertices.count == 8, block.vertices.allSatisfy({ vertices.indices.contains($0) }) else {
                errors.append(L("Block \(index) references a missing vertex."))
                continue
            }
            if block.cells.count != 3 || block.cells.contains(where: { $0 < 1 }) {
                errors.append(L("Block \(index) needs at least one cell in each direction."))
            }
            if block.grading.count != 3 || !block.grading.allSatisfy({ $0.isFinite && $0 > 0 }) {
                errors.append(L("Block \(index) has an invalid grading."))
            }
            let volume = Self.signedVolume(block.vertices.map { vertices[$0] })
            if !volume.isFinite || volume <= 0 {
                errors.append(L("Block \(index) is inverted or flat."))
            }
        }
        guard errors.isEmpty else { return errors }

        var edgeCells: [String: Int] = [:]
        for block in blocks {
            for (direction, edges) in Self.hexEdges.enumerated() {
                for (a, b) in edges {
                    let u = block.vertices[a], v = block.vertices[b]
                    let key = "\(min(u, v))-\(max(u, v))"
                    if let existing = edgeCells[key], existing != block.cells[direction] {
                        errors.append(L("Neighbouring blocks use different cell counts on edge \(key) (\(existing) vs \(block.cells[direction]))."))
                    }
                    edgeCells[key] = block.cells[direction]
                }
            }
        }

        func key(_ face: [Int]) -> [Int] { face.sorted() }
        var faceUse: [[Int]: Int] = [:]
        for block in blocks {
            for face in Self.hexFaces {
                faceUse[key(face.map { block.vertices[$0] }), default: 0] += 1
            }
        }
        if faceUse.values.contains(where: { $0 > 2 }) {
            errors.append(L("A block face is shared by more than two blocks."))
        }
        let outer = Set(faceUse.filter { $0.value == 1 }.map(\.key))
        var assigned: [[Int]: String] = [:]
        for patch in patches {
            for face in patch.faces {
                let k = key(face)
                if let other = assigned[k] {
                    let faceText = face.map(String.init).joined(separator: " ")
                    errors.append(L("Face (\(faceText)) belongs to both \(other) and \(patch.name)."))
                }
                assigned[k] = patch.name
                if !outer.contains(k) {
                    errors.append(L("Patch \(patch.name) contains a face that is not on the domain boundary."))
                }
            }
        }
        let missing = outer.subtracting(assigned.keys)
        if !missing.isEmpty {
            errors.append(L("\(missing.count) outer block faces are not assigned to a patch."))
        }
        return errors
    }

    /// Volume of the straight-edged hex (arcs ignored), split into six tetrahedra.
    static func signedVolume(_ p: [SIMD3<Double>]) -> Double {
        // Six tetrahedra around the 0–6 diagonal; all positive for a right-handed hex.
        let tets = [[0, 1, 2, 6], [0, 2, 3, 6], [0, 3, 7, 6], [0, 7, 4, 6], [0, 4, 5, 6], [0, 5, 1, 6]]
        func tet(_ i: [Int]) -> Double {
            simd_dot(p[i[1]] - p[i[0]], simd_cross(p[i[2]] - p[i[0]], p[i[3]] - p[i[0]])) / 6
        }
        return tets.map(tet).reduce(0, +)
    }

    func blockMeshDictText(header: String = "") -> String {
        func number(_ value: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(value) }
        func vector(_ p: SIMD3<Double>) -> String { "(\(number(p.x)) \(number(p.y)) \(number(p.z)))" }
        let vertexLines = vertices.enumerated().map { "    \(vector($0.element)) // \($0.offset)" }
        let blockLines = blocks.map { block in
            "    hex (\(block.vertices.map(String.init).joined(separator: " "))) (\(block.cells.map(String.init).joined(separator: " "))) simpleGrading (\(block.grading.map(number).joined(separator: " ")))"
        }
        let arcLines = arcs.map { "    arc \($0.from) \($0.to) \(vector($0.through))" }
        let patchLines = patches.map { patch -> String in
            let name = CFDBlockMeshLayout.plainName(patch.name)
            let type = patch.name.hasPrefix("symmetry:") ? "symmetryPlane" : patch.name.hasPrefix("wall:") ? "wall" : "patch"
            return """
                \(name)
                {
                    type \(type);
                    faces
                    (
            \(patch.faces.map { "            (\($0.map(String.init).joined(separator: " ")))" }.joined(separator: "\n"))
                    );
                }
            """
        }
        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      blockMeshDict;
        }
        // Kernfield mesh topology: \(topology.rawValue) · \(blocks.count) blocks · \(cellCount) background cells
        \(header)
        convertToMeters 0.001;

        vertices
        (
        \(vertexLines.joined(separator: "\n"))
        );

        blocks
        (
        \(blockLines.joined(separator: "\n"))
        );

        edges
        (
        \(arcLines.joined(separator: "\n"))
        );

        boundary
        (
        \(patchLines.joined(separator: "\n\n"))
        );

        mergePatchPairs
        (
        );
        """
    }
}

// MARK: - Validation and construction

struct CFDMeshTopologyCheck: Equatable, Sendable {
    var errors: [String] = []
    var warnings: [String] = []
    var isValid: Bool { errors.isEmpty }
}

enum CFDMeshTopologyBuilder {
    /// Largest far-field cell relative to the chosen cell size (H-grid).
    static let farFieldGrowth = 4.0
    /// Largest cell-to-cell growth inside a graded block.
    static let maximumCellGrowth = 1.2

    struct Input: Sendable {
        var topology: CFDMeshTopology
        var domain: ComputationalDomain
        var body: STLBoundingBox
        var flowDirection: CFDFlowDirection
        var upDirection: CFDUpDirection? = nil
        var groundMode: CFDGroundMode
        var cellSize: Double
        /// Patch names the case treats as walls (ground, wall side boundaries).
        var wallPatches: Set<String> = []
        /// Patch names the case solves as `symmetryPlane`.
        var symmetryPatches: Set<String> = []
    }

    static func check(_ input: Input) -> CFDMeshTopologyCheck {
        var result = CFDMeshTopologyCheck()
        result.errors = inputErrors(input)
        guard result.isValid else { return result }
        switch input.topology {
        case .cartesian:
            break
        case .hGrid:
            let intervals = (0..<3).map { hIntervals(axis: $0, input: input) }
            if intervals.allSatisfy({ $0.count == 2 }) {
                result.errors.append(L("H-grid: the domain leaves no room for graded far-field blocks around the body. Enlarge the domain or use the Cartesian topology."))
            }
        case .cGrid:
            result.errors += cGridErrors(input)
            let frame = CFDFlowFrame(flowDirection: input.flowDirection, upDirection: input.upDirection)
            let thickness = input.body.upper(frame.normalAxis) - input.body.lower(frame.normalAxis)
            let chord = input.body.upper(frame.streamAxis) - input.body.lower(frame.streamAxis)
            if result.errors.isEmpty, thickness > 0.5 * chord {
                let ratio = String(format: "%.2f", thickness / max(chord, 1e-9))
                result.warnings.append(L("C-grid: the body is thick relative to its length (t/L = \(ratio)). C-grids pay off for slender bodies such as wings; the H-grid is usually equivalent here."))
            }
        }
        if result.isValid, input.topology != .cartesian {
            do {
                let layout = try build(input)
                result.errors += layout.validationErrors()
            } catch {
                result.errors.append(error.localizedDescription)
            }
        }
        return result
    }

    static func build(_ input: Input) throws -> CFDBlockMeshLayout {
        let errors = inputErrors(input)
        guard errors.isEmpty else { throw topologyError(errors.joined(separator: " ")) }
        switch input.topology {
        case .cartesian: return cartesian(input)
        case .hGrid:
            guard !(0..<3).allSatisfy({ hIntervals(axis: $0, input: input).count == 2 }) else {
                throw topologyError(L("H-grid: the domain leaves no room for graded far-field blocks around the body."))
            }
            return hGrid(input)
        case .cGrid:
            let errors = cGridErrors(input)
            guard errors.isEmpty else { throw topologyError(errors.joined(separator: " ")) }
            return cGrid(input)
        }
    }

    private static func topologyError(_ message: String) -> NSError {
        NSError(domain: "CFDMeshTopology", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func inputErrors(_ input: Input) -> [String] {
        guard input.cellSize.isFinite, input.cellSize > 0 else {
            return [L("Cell size must be a finite number greater than zero.")]
        }
        for axis in 0..<3 {
            let lo = input.domain.lower(axis), hi = input.domain.upper(axis)
            let bodyLo = input.body.lower(axis), bodyHi = input.body.upper(axis)
            guard lo.isFinite, hi.isFinite, bodyLo.isFinite, bodyHi.isFinite,
                  lo < hi, bodyLo <= bodyHi else {
                return [L("Domain and geometry bounds must be finite and ordered on every axis.")]
            }
            guard lo <= bodyLo, hi >= bodyHi else {
                return [L("The domain must contain the complete geometry.")]
            }
            guard (hi - lo) / input.cellSize <= 10_000 else {
                return [L("Cell size is too small for the domain extent (more than 10,000 cells on one axis).")]
            }
        }
        return []
    }

    // MARK: Grading

    /// Cells and simpleGrading ratio for an interval of `length` whose cell at
    /// the body side has size `first`, growing by at most `maximumCellGrowth`
    /// per cell up to `farFieldGrowth · first`.
    static func gradedCells(length: Double, first: Double) -> (cells: Int, expansion: Double) {
        guard length > 1.5 * first else { return (max(1, Int(ceil(length / first - 1e-9))), 1) }
        for n in 2...100_000 {
            let expansion = min(farFieldGrowth, pow(maximumCellGrowth, Double(n - 1)))
            let ratio = pow(expansion, 1 / Double(n - 1))
            let firstCell = abs(ratio - 1) < 1e-12 ? length / Double(n) : length * (ratio - 1) / (pow(ratio, Double(n)) - 1)
            if firstCell <= first * 1.05 { return (n, expansion) }
        }
        return (max(1, Int(ceil(length / first))), 1)
    }

    static func uniformCells(_ length: Double, _ h: Double) -> Int { max(1, Int(ceil(length / h - 1e-9))) }

    // MARK: Cartesian

    private static func cartesian(_ input: Input) -> CFDBlockMeshLayout {
        let d = input.domain
        let xs = [d.minX, d.maxX], ys = [d.minY, d.maxY], zs = [d.minZ, d.maxZ]
        return lattice(input, coordinates: [xs, ys, zs],
                       cells: [[uniformCells(d.length, input.cellSize)], [uniformCells(d.width, input.cellSize)], [uniformCells(d.height, input.cellSize)]],
                       grading: [[1], [1], [1]], topology: .cartesian)
    }

    // MARK: H-grid

    /// Interval breaks along one axis: [domain min, body min − margin, body max + margin, domain max].
    /// Far-field intervals shorter than two cells are merged into the body interval.
    static func hIntervals(axis: Int, input: Input) -> [Double] {
        let h = input.cellSize
        let extent = (0..<3).map { input.body.upper($0) - input.body.lower($0) }.max() ?? 0
        let margin = max(2 * h, 0.5 * extent)
        let lo = input.domain.lower(axis), hi = input.domain.upper(axis)
        var breaks = [lo]
        let innerLo = input.body.lower(axis) - margin
        let innerHi = input.body.upper(axis) + margin
        if innerLo - lo >= 2 * h { breaks.append(innerLo) }
        if hi - innerHi >= 2 * h { breaks.append(innerHi) }
        breaks.append(hi)
        return breaks
    }

    private static func hGrid(_ input: Input) -> CFDBlockMeshLayout {
        let h = input.cellSize
        var coordinates: [[Double]] = []
        var cells: [[Int]] = []
        var grading: [[Double]] = []
        for axis in 0..<3 {
            let breaks = hIntervals(axis: axis, input: input)
            let bodyLo = input.body.lower(axis), bodyHi = input.body.upper(axis)
            var axisCells: [Int] = []
            var axisGrading: [Double] = []
            for i in 0..<(breaks.count - 1) {
                let a = breaks[i], b = breaks[i + 1]
                let length = b - a
                if i == 0, b < bodyLo {
                    // Far field below the body: cells grow towards the domain minimum.
                    let g = gradedCells(length: length, first: h)
                    axisCells.append(g.cells); axisGrading.append(1 / g.expansion)
                } else if i == breaks.count - 2, a > bodyHi {
                    let g = gradedCells(length: length, first: h)
                    axisCells.append(g.cells); axisGrading.append(g.expansion)
                } else {
                    axisCells.append(uniformCells(length, h)); axisGrading.append(1)
                }
            }
            coordinates.append(breaks); cells.append(axisCells); grading.append(axisGrading)
        }
        return lattice(input, coordinates: coordinates, cells: cells, grading: grading, topology: .hGrid)
    }

    /// Tensor-product block lattice with straight edges.
    private static func lattice(
        _ input: Input, coordinates: [[Double]], cells: [[Int]], grading: [[Double]], topology: CFDMeshTopology
    ) -> CFDBlockMeshLayout {
        let nx = coordinates[0].count, ny = coordinates[1].count, nz = coordinates[2].count
        func id(_ i: Int, _ j: Int, _ k: Int) -> Int { i + nx * (j + ny * k) }
        var vertices: [SIMD3<Double>] = []
        for k in 0..<nz { for j in 0..<ny { for i in 0..<nx {
            vertices.append(SIMD3(coordinates[0][i], coordinates[1][j], coordinates[2][k]))
        } } }
        var blocks: [CFDBlockMeshBlock] = []
        var patchFaces: [String: [[Int]]] = [:]
        for k in 0..<(nz - 1) { for j in 0..<(ny - 1) { for i in 0..<(nx - 1) {
            let v = [id(i, j, k), id(i + 1, j, k), id(i + 1, j + 1, k), id(i, j + 1, k),
                     id(i, j, k + 1), id(i + 1, j, k + 1), id(i + 1, j + 1, k + 1), id(i, j + 1, k + 1)]
            blocks.append(CFDBlockMeshBlock(vertices: v, cells: [cells[0][i], cells[1][j], cells[2][k]],
                                            grading: [grading[0][i], grading[1][j], grading[2][k]]))
            let faces = CFDBlockMeshLayout.hexFaces.map { $0.map { v[$0] } }
            if i == 0 { patchFaces["xmin", default: []].append(faces[0]) }
            if i == nx - 2 { patchFaces["xmax", default: []].append(faces[1]) }
            if j == 0 { patchFaces["ymin", default: []].append(faces[2]) }
            if j == ny - 2 { patchFaces["ymax", default: []].append(faces[3]) }
            if k == 0 { patchFaces["zmin", default: []].append(faces[4]) }
            if k == nz - 2 { patchFaces["zmax", default: []].append(faces[5]) }
        } } }
        return CFDBlockMeshLayout(topology: topology, vertices: vertices, blocks: blocks, arcs: [],
                                  patches: orderedPatches(patchFaces, walls: input.wallPatches, symmetry: input.symmetryPatches))
    }

    private static func orderedPatches(
        _ faces: [String: [[Int]]], walls: Set<String>, symmetry: Set<String> = []
    ) -> [(name: String, faces: [[Int]])] {
        ["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"].compactMap { name in
            guard let list = faces[name], !list.isEmpty else { return nil }
            let prefix = symmetry.contains(name) ? "symmetry:" : walls.contains(name) ? "wall:" : ""
            return (prefix + name, list)
        }
    }

    // MARK: C-grid

    struct CGeometry {
        let frame: CFDFlowFrame
        /// Upstream end of the domain along s and the arc centre.
        let front: Double
        let back: Double
        let centre: Double
        let radius: Double
        let midNormal: Double
        let core: Double
    }

    static func cGeometry(_ input: Input) -> CGeometry {
        let frame = CFDFlowFrame(flowDirection: input.flowDirection, upDirection: input.upDirection)
        let lo = input.domain.lower(frame.streamAxis), hi = input.domain.upper(frame.streamAxis)
        let front = frame.streamSign > 0 ? lo : hi
        let back = frame.streamSign > 0 ? hi : lo
        let nLo = input.domain.lower(frame.normalAxis), nHi = input.domain.upper(frame.normalAxis)
        let radius = (nHi - nLo) / 2
        return CGeometry(frame: frame, front: front, back: back, centre: front + frame.streamSign * radius,
                         radius: radius, midNormal: (nLo + nHi) / 2, core: 0.4 * radius)
    }

    static func cGridErrors(_ input: Input) -> [String] {
        var errors: [String] = []
        if input.groundMode != .freeFlow {
            errors.append(L("C-grid needs free-stream flow: a ground plane would cut the half circle in front of the body. Choose the H-grid or the Cartesian topology."))
        }
        let g = cGeometry(input)
        let h = input.cellSize
        let streamLength = abs(g.back - g.front)
        if streamLength < g.radius + 2 * h {
            errors.append(L("C-grid: the domain is too short along the flow. Its length must exceed half its height plus a wake region; increase the downstream factor or reduce the vertical clearance."))
            return errors
        }
        let clearance = 2 * h
        let f = g.frame
        let sValues = [input.body.lower(f.streamAxis), input.body.upper(f.streamAxis)]
        let nValues = [input.body.lower(f.normalAxis), input.body.upper(f.normalAxis)]
        var outside = false
        for s in sValues {
            for n in nValues {
                let upstreamOfCentre = (s - g.centre) * f.streamSign < 0
                if upstreamOfCentre {
                    if hypot(s - g.centre, n - g.midNormal) > g.radius - clearance { outside = true }
                } else if abs(n - g.midNormal) > g.radius - clearance {
                    outside = true
                }
            }
        }
        if outside {
            errors.append(L("C-grid: the body reaches outside the half circle in front of it. Increase the upstream and vertical clearance or move the body away from the inlet."))
        }
        return errors
    }

    private static func cGrid(_ input: Input) -> CFDBlockMeshLayout {
        let g = cGeometry(input)
        let f = g.frame
        let h = input.cellSize
        let tLo = input.domain.lower(f.spanAxis), tHi = input.domain.upper(f.spanAxis)
        let sign = f.streamSign
        let R = g.radius, a = g.core, c = g.centre, m = g.midNormal

        // In-plane points (s, n).
        func arc(_ degrees: Double) -> (Double, Double) {
            let phi = degrees * .pi / 180
            return (c + sign * R * cos(phi), m + R * sin(phi))
        }
        let plane: [(Double, Double)] = [
            (c, m - R),              // 0 bottom on axis through centre (arc 270°)
            (c, m - a),              // 1
            (c, m + a),              // 2
            (c, m + R),              // 3 top (arc 90°)
            (c - sign * a, m - a),   // 4 core front bottom
            (c - sign * a, m + a),   // 5 core front top
            arc(135),                // 6
            arc(225),                // 7
            (g.back, m - R),         // 8
            (g.back, m - a),         // 9
            (g.back, m + a),         // 10
            (g.back, m + R)          // 11
        ]
        let count = plane.count
        var vertices: [SIMD3<Double>] = []
        for t in [tLo, tHi] {
            for p in plane { vertices.append(f.point(s: p.0, n: p.1, t: t)) }
        }

        // Cell counts shared between blocks.
        let tangentialUpper = uniformCells(max(a, R * .pi / 4), h)            // core top / arc 90–135
        let tangentialFront = uniformCells(max(2 * a, R * .pi / 2), h)        // core front / arc 135–225 / wake middle
        let radial = uniformCells(R - a, h)                                    // ring radial / wake upper+lower
        let wake = gradedCells(length: abs(g.back - c), first: h)
        let span = uniformCells(tHi - tLo, h)

        // Quads in (s, n) with directions: (i along q0→q1, j along q0→q3).
        struct Quad { var q: [Int]; var ni: Int; var nj: Int; var gi: Double; var gj: Double }
        let quads: [Quad] = [
            Quad(q: [4, 1, 2, 5], ni: tangentialUpper, nj: tangentialFront, gi: 1, gj: 1),   // core
            Quad(q: [5, 2, 3, 6], ni: tangentialUpper, nj: radial, gi: 1, gj: 1),            // upper ring
            Quad(q: [7, 4, 5, 6], ni: radial, nj: tangentialFront, gi: 1, gj: 1),            // front ring
            Quad(q: [0, 1, 4, 7], ni: radial, nj: tangentialUpper, gi: 1, gj: 1),            // lower ring
            Quad(q: [1, 9, 10, 2], ni: wake.cells, nj: tangentialFront, gi: wake.expansion, gj: 1),
            Quad(q: [2, 10, 11, 3], ni: wake.cells, nj: radial, gi: wake.expansion, gj: 1),
            Quad(q: [0, 8, 9, 1], ni: wake.cells, nj: radial, gi: wake.expansion, gj: 1)
        ]
        // The lower ring is listed as (0,1,4,7): i runs 0→1 (radial), j runs 0→7 (tangential).

        var blocks: [CFDBlockMeshBlock] = []
        for quad in quads {
            var q = quad.q
            var cells = [quad.ni, quad.nj, span]
            var grading = [quad.gi, quad.gj, 1.0]
            var hex = q.map { $0 } + q.map { $0 + count }
            if CFDBlockMeshLayout.signedVolume(hex.map { vertices[$0] }) < 0 {
                // Mirrored frame (negative flow sign or span orientation): swap i and j.
                q = [q[0], q[3], q[2], q[1]]
                cells = [quad.nj, quad.ni, span]
                grading = [quad.gj, quad.gi, 1.0]
                hex = q + q.map { $0 + count }
            }
            blocks.append(CFDBlockMeshBlock(vertices: hex, cells: cells, grading: grading))
        }

        var arcs: [CFDBlockMeshArc] = []
        for (from, to, mid) in [(3, 6, 112.5), (6, 7, 180.0), (7, 0, 247.5)] {
            for layer in 0..<2 {
                let p = arc(mid)
                arcs.append(CFDBlockMeshArc(from: from + layer * count, to: to + layer * count,
                                            through: f.point(s: p.0, n: p.1, t: layer == 0 ? tLo : tHi)))
            }
        }

        // Boundary faces from in-plane edges (extruded) and span caps.
        func edgeFace(_ u: Int, _ v: Int, block: CFDBlockMeshBlock) -> [Int] {
            orient([u, v, v + count, u + count], block: block, vertices: vertices)
        }
        let nNames = (CFDFlowFrame.patchName(axis: f.normalAxis, isMax: false), CFDFlowFrame.patchName(axis: f.normalAxis, isMax: true))
        let tNames = (CFDFlowFrame.patchName(axis: f.spanAxis, isMax: false), CFDFlowFrame.patchName(axis: f.spanAxis, isMax: true))
        var faces: [String: [[Int]]] = [:]
        faces[f.inletPatch] = [edgeFace(3, 6, block: blocks[1]), edgeFace(6, 7, block: blocks[2]), edgeFace(7, 0, block: blocks[3])]
        faces[f.outletPatch] = [edgeFace(8, 9, block: blocks[6]), edgeFace(9, 10, block: blocks[4]), edgeFace(10, 11, block: blocks[5])]
        faces[nNames.0] = [edgeFace(0, 8, block: blocks[6])]
        faces[nNames.1] = [edgeFace(3, 11, block: blocks[5])]
        for block in blocks {
            let bottom = Array(block.vertices.prefix(4)), top = Array(block.vertices.suffix(4))
            faces[tNames.0, default: []].append(orient(bottom, block: block, vertices: vertices))
            faces[tNames.1, default: []].append(orient(top, block: block, vertices: vertices))
        }
        return CFDBlockMeshLayout(topology: .cGrid, vertices: vertices, blocks: blocks, arcs: arcs,
                                  patches: orderedPatches(faces, walls: input.wallPatches, symmetry: input.symmetryPatches))
    }

    /// Orders a boundary face so its normal points away from the block centre.
    private static func orient(_ face: [Int], block: CFDBlockMeshBlock, vertices: [SIMD3<Double>]) -> [Int] {
        let p = face.map { vertices[$0] }
        let normal = simd_cross(p[1] - p[0], p[3] - p[0]) + simd_cross(p[3] - p[2], p[1] - p[2])
        let faceCentre = p.reduce(SIMD3<Double>(0, 0, 0), +) / 4
        let blockCentre = block.vertices.map { vertices[$0] }.reduce(SIMD3<Double>(0, 0, 0), +) / 8
        return simd_dot(normal, faceCentre - blockCentre) >= 0 ? face : [face[0], face[3], face[2], face[1]]
    }
}
