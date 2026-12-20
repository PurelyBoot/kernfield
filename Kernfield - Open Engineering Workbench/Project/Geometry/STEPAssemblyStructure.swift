//
//  STEPAssemblyStructure.swift
//  Kernfield - Open Engineering Workbench
//
//  The product structure of a STEP assembly (sub-assemblies and parts, as
//  OpenCASCADE's XDE reads them) and the user's choice which of them to
//  tessellate. A vehicle assembly carries helper bodies that are no part of
//  the car (rule templates, clearance envelopes, a sensor's view cone): the
//  import shows the tree first, the user leaves those out, can mirror
//  one-sided parts across a plane, and only then is the work mesh built.
//

import Foundation

/// One instance in the assembly tree. `path` is the position in depth-first
/// order ("1.3.2" = second child of the third child of root 1) and is the
/// same in every OpenCASCADE read of the file.
struct STEPAssemblyNode: Identifiable, Equatable, Sendable {
    var path: String
    var name: String
    /// Index into `STEPAssemblyStructure.parts` for a leaf part.
    var partIndex: Int?
    /// Child instances; nil for a part (so `List(children:)` shows no disclosure).
    var children: [STEPAssemblyNode]?
    /// Range of part indices below this node (depth-first order makes it contiguous).
    var partRange: Range<Int> = 0..<0

    var id: String { path }
    var isPart: Bool { partIndex != nil }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasPrefix("=>") ? String(format: L("Body %@"), path) : trimmed
    }
}

struct STEPAssemblyPart: Equatable, Sendable {
    var path: String
    var name: String
    /// Triangles of this part in the coarse structure preview.
    var triangleCount: Int
}

/// Product structure and the coarse per-part preview mesh of a STEP file.
struct STEPAssemblyStructure: Equatable, Sendable {
    var roots: [STEPAssemblyNode]
    var parts: [STEPAssemblyPart]
    /// Binary STL with all parts in `parts` order (file units, not scaled).
    var previewSTLURL: URL

    var partCount: Int { parts.count }
    /// A single body needs no selection.
    var isAssembly: Bool { parts.count > 1 }

    /// First triangle of every part in the preview STL, plus the total at the end.
    var partTriangleOffsets: [Int] {
        var offsets = [0]
        offsets.reserveCapacity(parts.count + 1)
        for part in parts { offsets.append(offsets[offsets.count - 1] + part.triangleCount) }
        return offsets
    }

    func node(at path: String) -> STEPAssemblyNode? {
        var level = roots
        var found: STEPAssemblyNode?
        for depth in 1...path.split(separator: ".").count {
            let prefix = path.split(separator: ".").prefix(depth).joined(separator: ".")
            guard let next = level.first(where: { $0.path == prefix }) else { return nil }
            found = next
            level = next.children ?? []
        }
        return found
    }

    /// Part index of the triangle `triangle` of the full structure preview.
    static func partIndex(ofTriangle triangle: Int, offsets: [Int]) -> Int? {
        guard triangle >= 0, let last = offsets.last, triangle < last else { return nil }
        var low = 0, high = offsets.count - 1
        while low + 1 < high {
            let mid = (low + high) / 2
            if offsets[mid] <= triangle { low = mid } else { high = mid }
        }
        return low
    }

    /// Builds the tree from the structure listing the OpenCASCADE script
    /// writes: one tab-separated line per node in depth-first order,
    /// `A path name` for an assembly, `P path name index` for a part.
    static func parse(listing: String, triangleCounts: [Int], previewSTLURL: URL) -> STEPAssemblyStructure {
        final class Builder {
            var path: String
            var name: String
            var partIndex: Int?
            var children: [Builder] = []
            init(path: String, name: String, partIndex: Int?) {
                self.path = path
                self.name = name
                self.partIndex = partIndex
            }
        }
        var parts: [STEPAssemblyPart] = []
        var roots: [Builder] = []
        var byPath: [String: Builder] = [:]
        for line in listing.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, fields[0] == "A" || fields[0] == "P" else { continue }
            let path = fields[1]
            var partIndex: Int?
            if fields[0] == "P" {
                partIndex = parts.count
                let count = parts.count < triangleCounts.count ? triangleCounts[parts.count] : 0
                parts.append(STEPAssemblyPart(path: path, name: fields[2], triangleCount: count))
            }
            let builder = Builder(path: path, name: fields[2], partIndex: partIndex)
            byPath[path] = builder
            if let dot = path.lastIndex(of: "."), let parent = byPath[String(path[..<dot])] {
                parent.children.append(builder)
            } else {
                roots.append(builder)
            }
        }
        func freeze(_ builder: Builder) -> STEPAssemblyNode {
            let children = builder.children.map(freeze)
            var node = STEPAssemblyNode(
                path: builder.path, name: builder.name, partIndex: builder.partIndex,
                children: builder.partIndex == nil ? children : nil
            )
            if let index = builder.partIndex {
                node.partRange = index..<(index + 1)
            } else if let first = children.first, let last = children.last {
                node.partRange = first.partRange.lowerBound..<last.partRange.upperBound
            } else {
                node.partRange = parts.count..<parts.count
            }
            return node
        }
        // An empty sub-assembly gets an empty range at the end; harmless.
        return STEPAssemblyStructure(roots: roots.map(freeze), parts: parts, previewSTLURL: previewSTLURL)
    }
}

/// Mirror plane for one-sided parts, normal to a coordinate axis.
struct STEPMirrorPlane: Codable, Equatable, Sendable {
    enum Axis: String, Codable, CaseIterable, Identifiable, Sendable {
        case x, y, z
        var id: String { rawValue }
        var index: Int {
            switch self {
            case .x: return 0
            case .y: return 1
            case .z: return 2
            }
        }
        var planeTitle: String {
            switch self {
            case .x: return "YZ"
            case .y: return "XZ"
            case .z: return "XY"
            }
        }
    }

    /// The plane's normal; a vehicle's centre plane is usually XZ (normal Y).
    var axis: Axis = .y
    /// Position along the axis in the STEP file's own units (before scaling).
    var offset: Double = 0

    func mirrored(_ point: SIMD3<Float>) -> SIMD3<Float> {
        var result = point
        let i = axis.index
        result[i] = Float(2 * offset) - point[i]
        return result
    }
}

/// Which parts of a STEP assembly go into the work mesh.
struct STEPAssemblySelection: Codable, Equatable, Sendable {
    /// Nodes left out (with everything below them).
    var excludedPaths: Set<String> = []
    /// Nodes added a second time, mirrored across `mirrorPlane`.
    var mirroredPaths: Set<String> = []
    var mirrorPlane = STEPMirrorPlane()

    /// Nothing left out and nothing mirrored: the plain import applies.
    var isEmpty: Bool { excludedPaths.isEmpty && mirroredPaths.isEmpty }

    static func ancestors(of path: String) -> [String] {
        let components = path.split(separator: ".")
        guard components.count > 1 else { return [] }
        return (1..<components.count).map { components.prefix($0).joined(separator: ".") }
    }

    private static func covers(_ set: Set<String>, _ path: String) -> Bool {
        set.contains(path) || ancestors(of: path).contains(where: set.contains)
    }

    func isExcluded(_ path: String) -> Bool { Self.covers(excludedPaths, path) }
    func isMirrored(_ path: String) -> Bool { Self.covers(mirroredPaths, path) }

    /// Includes or excludes a node. Including a node below an excluded
    /// assembly re-includes the assembly but keeps its other children out.
    mutating func setIncluded(_ included: Bool, path: String, in structure: STEPAssemblyStructure) {
        if !included {
            excludedPaths = excludedPaths.filter { !$0.hasPrefix(path + ".") }
            excludedPaths.insert(path)
            return
        }
        excludedPaths = excludedPaths.filter { $0 != path && !$0.hasPrefix(path + ".") }
        // Split every excluded ancestor into its children except the way down.
        for ancestor in Self.ancestors(of: path) where excludedPaths.contains(ancestor) {
            excludedPaths.remove(ancestor)
            var current = ancestor
            for step in Self.ancestors(of: path).filter({ $0.count > ancestor.count }) + [path] {
                for sibling in structure.node(at: current)?.children ?? [] where sibling.path != step {
                    excludedPaths.insert(sibling.path)
                }
                current = step
            }
        }
    }

    /// Mirrors or stops mirroring a node, analogous to `setIncluded`.
    mutating func setMirrored(_ mirrored: Bool, path: String, in structure: STEPAssemblyStructure) {
        if mirrored {
            mirroredPaths = mirroredPaths.filter { !$0.hasPrefix(path + ".") }
            mirroredPaths.insert(path)
            return
        }
        mirroredPaths = mirroredPaths.filter { $0 != path && !$0.hasPrefix(path + ".") }
        for ancestor in Self.ancestors(of: path) where mirroredPaths.contains(ancestor) {
            mirroredPaths.remove(ancestor)
            var current = ancestor
            for step in Self.ancestors(of: path).filter({ $0.count > ancestor.count }) + [path] {
                for sibling in structure.node(at: current)?.children ?? [] where sibling.path != step {
                    mirroredPaths.insert(sibling.path)
                }
                current = step
            }
        }
    }

    /// Included part indices and, for each, whether it is mirrored too.
    func partStates(in structure: STEPAssemblyStructure) -> [(included: Bool, mirrored: Bool)] {
        structure.parts.map { part in
            let included = !isExcluded(part.path)
            return (included, included && isMirrored(part.path))
        }
    }

    /// Assemblies the OpenCASCADE script has to open up: the ancestors of
    /// every excluded or mirrored node. Everything else is taken whole.
    var pathsToDescend: Set<String> {
        Set((excludedPaths.union(mirroredPaths)).flatMap(Self.ancestors(of:)))
    }

    /// Names that mark construction helpers rather than physical parts:
    /// rule templates, clearance envelopes, packaging spaces, skeletons,
    /// sensor view cones. Only a suggestion: the user confirms it.
    static let helperBodyNamePatterns = [
        "ENVELOPE", "REACH_ENV", "CLEARANCE", "CLERANCE", "TEMPLATE", "_TEMP", "PERCY", "95TH",
        "BAURAUM", "FREIRAUM", "SKELET", "_RULES",
        "PERIPHERAL", "LINE_OF_SIGHT", "SICHTKEGEL", "SICHTFELD", "SICHTLINIE",
        "FIELD_OF_VIEW", "VIEW_CONE", "KEEPOUT", "KEEP_OUT"
    ]

    /// Topmost nodes whose name looks like a construction helper.
    static func suggestedHelperNodes(in structure: STEPAssemblyStructure) -> [STEPAssemblyNode] {
        var result: [STEPAssemblyNode] = []
        func visit(_ node: STEPAssemblyNode) {
            let upper = node.name.uppercased()
            if helperBodyNamePatterns.contains(where: { upper.contains($0) }) {
                result.append(node)
                return
            }
            node.children?.forEach(visit)
        }
        structure.roots.forEach(visit)
        return result
    }
}

// MARK: - Coarse per-part preview mesh

/// Raw binary STL triangles (50 bytes each) of the structure preview, used to
/// show only the included parts plus their mirrored copies.
struct STEPAssemblyPreviewMesh: Sendable {
    let triangles: Data
    let offsets: [Int]

    init(structure: STEPAssemblyStructure) throws {
        let data = try Data(contentsOf: structure.previewSTLURL, options: .mappedIfSafe)
        guard data.count >= 84 else { throw STLAnalyzerError.unreadable }
        triangles = data.subdata(in: 84..<data.count)
        offsets = structure.partTriangleOffsets
    }

    /// Writes the visible mesh: included parts, then the mirrored copies.
    /// Returns, per written triangle, the part it belongs to.
    func writeVisible(
        to url: URL,
        states: [(included: Bool, mirrored: Bool)],
        plane: STEPMirrorPlane
    ) throws -> [Int32] {
        var owners: [Int32] = []
        var body = Data()
        let stride = 50
        let available = triangles.count / stride
        for pass in 0..<2 {
            for (part, state) in states.enumerated() where pass == 0 ? state.included : state.mirrored {
                guard part + 1 < offsets.count else { continue }
                let range = offsets[part]..<min(offsets[part + 1], available)
                guard !range.isEmpty else { continue }
                if pass == 0 {
                    body.append(triangles.subdata(in: (range.lowerBound * stride)..<(range.upperBound * stride)))
                } else {
                    body.append(mirroredTriangles(range, plane: plane))
                }
                owners.append(contentsOf: repeatElement(Int32(part), count: range.count))
            }
        }
        var header = Data(count: 80)
        header.replaceSubrange(0..<9, with: Data("kernfield".utf8))
        var count = UInt32(owners.count).littleEndian
        header.append(Data(bytes: &count, count: 4))
        try (header + body).write(to: url, options: .atomic)
        return owners
    }

    private func mirroredTriangles(_ range: Range<Int>, plane: STEPMirrorPlane) -> Data {
        var out = Data(count: range.count * 50)
        let axis = plane.axis.index
        let twice = Float(2 * plane.offset)
        triangles.withUnsafeBytes { source in
            out.withUnsafeMutableBytes { target in
                for (k, triangle) in range.enumerated() {
                    let s = triangle * 50
                    let t = k * 50
                    var floats = [Float](repeating: 0, count: 12)
                    for f in 0..<12 {
                        floats[f] = Float(bitPattern: UInt32(littleEndian: source.loadUnaligned(fromByteOffset: s + f * 4, as: UInt32.self)))
                    }
                    // Normal flips its axis component; vertices mirror; the
                    // winding is reversed (swap vertex 2 and 3) to keep
                    // outward normals.
                    floats[axis] = -floats[axis]
                    for v in 1...3 { floats[v * 3 + axis] = twice - floats[v * 3 + axis] }
                    let order = [0, 1, 2, 3, 4, 5, 9, 10, 11, 6, 7, 8]
                    for f in 0..<12 {
                        target.storeBytes(of: floats[order[f]].bitPattern.littleEndian, toByteOffset: t + f * 4, as: UInt32.self)
                    }
                }
            }
        }
        return out
    }
}
