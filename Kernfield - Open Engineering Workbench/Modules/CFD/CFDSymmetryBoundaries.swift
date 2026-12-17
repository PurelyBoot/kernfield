//
//  CFDSymmetryBoundaries.swift
//  Kernfield - Open Engineering Workbench
//
//  Symmetry faces chosen in the GUI (`CFDSideBoundaryKind.symmetry` and the
//  half-model mid-plane): planarity check before meshing, and a check after
//  meshing that `constant/polyMesh/boundary` and every field in `0/` carry
//  them as OpenFOAM `symmetryPlane`.
//

import Foundation
import simd

/// How flat a patch is. OpenFOAM's `symmetryPlane` needs one plane per patch
/// and stops the solver ("Symmetry plane … is not planar") otherwise.
struct CFDPatchPlanarity: Equatable, Sendable {
    var patch: String
    /// Unit normal of the best plane (Newell's method over the faces).
    var normal: SIMD3<Double>
    /// Largest distance of a patch point from that plane (mm).
    var maximumDeviation: Double
    /// Size of the patch (diagonal of its bounding box, mm).
    var extent: Double

    /// Relative to the patch size; well above round-off of the mm coordinates.
    static let relativeTolerance = 1e-6

    var isPlanar: Bool {
        normal != .zero && maximumDeviation <= Self.relativeTolerance * max(extent, 1)
    }

    var message: String {
        if isPlanar {
            return L("\(patch): planar (normal \(Self.format(normal))).")
        }
        let deviation = String(format: "%.3g", maximumDeviation)
        return L("\(patch) is not planar: points lie up to \(deviation) mm off the best plane. OpenFOAM accepts a symmetry plane only on a flat face; choose slip for this face.")
    }

    private static func format(_ n: SIMD3<Double>) -> String {
        [n.x, n.y, n.z].map { String(format: "%.3g", abs($0) < 5e-13 ? 0 : $0) }.joined(separator: " ")
    }

    /// Planarity of `faces` (vertex loops into `points`); `extraPoints` adds
    /// points that lie on the patch but not on a face corner (arc points).
    static func evaluate(
        patch: String, points: [SIMD3<Double>], faces: [[Int]], extraPoints: [SIMD3<Double>] = []
    ) -> CFDPatchPlanarity {
        var normal = SIMD3<Double>(0, 0, 0)
        var used: [SIMD3<Double>] = []
        for face in faces where face.count >= 3 && face.allSatisfy(points.indices.contains) {
            let loop = face.map { points[$0] }
            used += loop
            for (index, p) in loop.enumerated() {
                let q = loop[(index + 1) % loop.count]
                normal += SIMD3((p.y - q.y) * (p.z + q.z), (p.z - q.z) * (p.x + q.x), (p.x - q.x) * (p.y + q.y))
            }
        }
        used += extraPoints
        guard !used.isEmpty else {
            return CFDPatchPlanarity(patch: patch, normal: .zero, maximumDeviation: .infinity, extent: 0)
        }
        let length = simd_length(normal)
        let unit = length > 0 && length.isFinite ? normal / length : .zero
        let centre = used.reduce(SIMD3<Double>(0, 0, 0), +) / Double(used.count)
        let low = used.reduce(used[0], simd_min), high = used.reduce(used[0], simd_max)
        let deviation = unit == .zero ? Double.infinity : used.map { abs(simd_dot($0 - centre, unit)) }.max() ?? 0
        return CFDPatchPlanarity(patch: patch, normal: unit, maximumDeviation: deviation, extent: simd_length(high - low))
    }
}

extension CFDBlockMeshLayout {
    /// Planarity of a patch of the background mesh, curved (arc) edges
    /// included. `nil` if the layout has no such patch.
    func planarity(ofPatch name: String) -> CFDPatchPlanarity? {
        guard let patch = patches.first(where: { Self.plainName($0.name) == name }) else { return nil }
        var edges = Set<[Int]>()
        for face in patch.faces {
            for (index, a) in face.enumerated() {
                let b = face[(index + 1) % face.count]
                edges.insert([min(a, b), max(a, b)])
            }
        }
        let arcPoints = arcs.filter { edges.contains([min($0.from, $0.to), max($0.from, $0.to)]) }.map(\.through)
        return CFDPatchPlanarity.evaluate(patch: name, points: vertices, faces: patch.faces, extraPoints: arcPoints)
    }
}

/// Checks after meshing that the chosen symmetry faces arrive in OpenFOAM as
/// `symmetryPlane`: blockMesh writes the type into `constant/polyMesh/boundary`
/// and the case builder into `0/`; tools run later (snappyHexMesh, subsetMesh,
/// hand edits) must not have changed either. A wrong entry is set back.
enum CFDSymmetryBoundarySync {
    struct Report: Equatable, Sendable {
        var patches: [String] = []
        /// Patches whose type in `constant/polyMesh/boundary` was corrected.
        var correctedBoundary: [String] = []
        /// "0/U: ymin" entries that were corrected or added.
        var correctedFields: [String] = []
        /// Symmetry faces that the mesh does not contain.
        var missingPatches: [String] = []

        var summary: String? {
            guard !patches.isEmpty else { return nil }
            var parts = [L("Symmetry planes: \(patches.joined(separator: ", "))")]
            if !correctedBoundary.isEmpty {
                parts.append(L("type set to symmetryPlane in constant/polyMesh/boundary for \(correctedBoundary.joined(separator: ", "))"))
            }
            if !correctedFields.isEmpty {
                parts.append(L("field entries corrected: \(correctedFields.joined(separator: ", "))"))
            }
            if !missingPatches.isEmpty {
                parts.append(L("missing in the mesh: \(missingPatches.joined(separator: ", "))"))
            }
            return parts.joined(separator: " · ")
        }
    }

    /// Patches a case defines as `symmetryPlane` in its blockMeshDict.
    static func symmetryPatches(inBlockMeshDict text: String) -> [String] {
        let pattern = #"(\w+)\s*\{\s*type\s+symmetryPlane\s*;"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    @discardableResult
    static func sync(caseURL: URL) throws -> Report {
        let blockMesh = (try? String(contentsOf: caseURL.appendingPathComponent("system/blockMeshDict"), encoding: .utf8)) ?? ""
        var report = Report(patches: symmetryPatches(inBlockMeshDict: blockMesh))
        guard !report.patches.isEmpty else { return report }

        let boundaryURL = caseURL.appendingPathComponent("constant/polyMesh/boundary")
        if let text = try? String(contentsOf: boundaryURL, encoding: .utf8) {
            let result = syncBoundary(text, patches: report.patches)
            report.correctedBoundary = result.corrected
            report.missingPatches = result.missing
            if result.text != text { try result.text.write(to: boundaryURL, atomically: true, encoding: .utf8) }
        }

        let zero = caseURL.appendingPathComponent("0")
        let files = (try? FileManager.default.contentsOfDirectory(at: zero, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: url), !data.contains(0),
                  let text = String(data: data, encoding: .utf8), text.contains("boundaryField") else { continue }
            let result = syncField(text, patches: report.patches)
            guard result.text != text else { continue }
            try result.text.write(to: url, atomically: true, encoding: .utf8)
            report.correctedFields += result.corrected.map { "0/\(url.lastPathComponent): \($0)" }
        }
        return report
    }

    /// Sets `type symmetryPlane` (and its group) on the given patches of a
    /// `polyMesh/boundary` file; nFaces and startFace stay untouched.
    static func syncBoundary(_ text: String, patches: [String]) -> (text: String, corrected: [String], missing: [String]) {
        var result = text
        var corrected: [String] = [], missing: [String] = []
        for patch in patches {
            guard let block = entryBlock(named: patch, in: result, within: result.startIndex..<result.endIndex) else {
                missing.append(patch)
                continue
            }
            let body = String(result[block])
            guard typeValue(in: body) != "symmetryPlane" else { continue }
            var lines = body.components(separatedBy: "\n").filter {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return !t.hasPrefix("type") && !t.hasPrefix("inGroups") && !t.hasPrefix("physicalType")
            }
            let indent = String(repeating: " ", count: 8)
            lines.insert("\(indent)type            symmetryPlane;\n\(indent)inGroups        List<word> 1(symmetryPlane);", at: min(1, lines.count))
            result.replaceSubrange(block, with: lines.joined(separator: "\n"))
            corrected.append(patch)
        }
        return (result, corrected, missing)
    }

    /// Makes the boundaryField entry of every given patch `type symmetryPlane;`,
    /// adding it where it is missing.
    static func syncField(_ text: String, patches: [String]) -> (text: String, corrected: [String]) {
        var result = text
        var corrected: [String] = []
        for patch in patches {
            guard let field = entryBlock(named: "boundaryField", in: result, within: result.startIndex..<result.endIndex) else { break }
            if let block = entryBlock(named: patch, in: result, within: field) {
                guard typeValue(in: String(result[block])) != "symmetryPlane" else { continue }
                result.replaceSubrange(block, with: "\n        type            symmetryPlane;\n    ")
            } else {
                result.insert(contentsOf: "    \(patch)\n    {\n        type            symmetryPlane;\n    }\n", at: field.upperBound)
            }
            corrected.append(patch)
        }
        return (result, corrected)
    }

    /// Value of the first `type` keyword in a dictionary body.
    private static func typeValue(in body: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^\s*type\s+([^;\s]+)\s*;"#),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let range = Range(match.range(at: 1), in: body) else { return nil }
        return String(body[range])
    }

    /// `name { … }` at the top nesting level of `range`; returns the range
    /// between the braces. Comments and nested dictionaries are skipped.
    private static func entryBlock(
        named name: String, in text: String, within range: Range<String.Index>
    ) -> Range<String.Index>? {
        var depth = 0
        var index = range.lowerBound
        var lastWord = ""
        var word = ""
        while index < range.upperBound {
            let character = text[index]
            if character == "/", text.index(after: index) < range.upperBound {
                let next = text[text.index(after: index)]
                if next == "/" {
                    index = text[index..<range.upperBound].firstIndex(of: "\n") ?? range.upperBound
                    continue
                }
                if next == "*", let end = text.range(of: "*/", range: index..<range.upperBound) {
                    index = end.upperBound
                    continue
                }
            }
            if character.isLetter || character.isNumber || "_\".*:<>".contains(character) {
                word.append(character)
            } else {
                if !word.isEmpty { lastWord = word; word = "" }
                if character == "{" {
                    if depth == 0, lastWord.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) == name {
                        let start = text.index(after: index)
                        var level = 1
                        var cursor = start
                        while cursor < range.upperBound {
                            if text[cursor] == "{" { level += 1 }
                            if text[cursor] == "}" { level -= 1; if level == 0 { return start..<cursor } }
                            cursor = text.index(after: cursor)
                        }
                        return nil
                    }
                    depth += 1
                    lastWord = ""
                } else if character == "}" {
                    depth -= 1
                    lastWord = ""
                } else if character == ";" || character == "(" || character == ")" {
                    lastWord = ""
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Explanation for OpenFOAM's fatal error on a curved symmetry plane
    /// (checkMesh or the solver), or nil if the log does not contain it.
    static func nonPlanarHint(in log: String) -> String? {
        guard let line = log.split(whereSeparator: \.isNewline).first(where: { $0.contains("is not planar") }) else { return nil }
        return L("OpenFOAM: \(line.trimmingCharacters(in: .whitespaces)) A symmetry plane must stay flat after meshing; where the body touches it, snappyHexMesh may have moved points off the plane. Set that face to slip, or move the body away from it.")
    }
}
