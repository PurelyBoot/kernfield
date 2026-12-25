//
//  OpenFOAMPolyMesh.swift
//  Kernfield - Open Engineering Workbench
//
//  Reads constant/polyMesh and calculates the cell quality with the
//  definitions of OpenFOAM's checkMesh.
//

import Foundation
import simd

struct OpenFOAMPolyMesh: Sendable {
    struct Patch: Equatable, Sendable {
        var name: String
        var start: Int
        var count: Int
    }

    enum Failure: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let file): return L("The mesh file \(file) cannot be read. Generate the mesh again.")
            }
        }
    }

    var points: [SIMD3<Double>]
    /// Points of face i: `facePoints[faceStart[i]..<faceStart[i + 1]]`.
    var faceStart: [Int32]
    var facePoints: [Int32]
    var owner: [Int32]
    var neighbour: [Int32]
    var patches: [Patch]

    var faceCount: Int { faceStart.count - 1 }
    /// The last cell can lie on the neighbour side of all its faces.
    var cellCount: Int { Int(max(owner.max() ?? -1, neighbour.max() ?? -1)) + 1 }

    static func read(casePath: String) throws -> OpenFOAMPolyMesh {
        let root = URL(fileURLWithPath: casePath).appendingPathComponent("constant/polyMesh", isDirectory: true)
        func load<T>(_ name: String, _ body: (inout Parser) -> T?) throws -> T {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(name), options: .alwaysMapped), var parser = Parser(data), let out = body(&parser) else {
                throw Failure.unreadable(name)
            }
            return out
        }
        let points = try load("points") { $0.vectors() }
        let faces = try load("faces") { $0.faces() }
        let owner = try load("owner") { $0.labels() }
        let neighbour = try load("neighbour") { $0.labels() }
        guard let text = try? String(contentsOf: root.appendingPathComponent("boundary"), encoding: .utf8) else { throw Failure.unreadable("boundary") }
        let mesh = OpenFOAMPolyMesh(points: points, faceStart: faces.start, facePoints: faces.points, owner: owner, neighbour: neighbour, patches: patches(text))
        guard mesh.isConsistent else { throw Failure.unreadable("faces") }
        return mesh
    }

    private var isConsistent: Bool {
        let pointCount = Int32(points.count)
        return faceStart.first == 0 && Int(faceStart.last ?? -1) == facePoints.count && owner.count == faceCount && neighbour.count <= faceCount && !owner.isEmpty
            && zip(faceStart, faceStart.dropFirst()).allSatisfy { $1 - $0 >= 3 } && facePoints.allSatisfy { $0 >= 0 && $0 < pointCount }
            && owner.allSatisfy { $0 >= 0 } && neighbour.allSatisfy { $0 >= 0 }
            && patches.allSatisfy { $0.start >= 0 && $0.count >= 0 && $0.start + $0.count <= faceCount }
    }

    static func patches(_ text: String) -> [Patch] {
        guard let regex = try? NSRegularExpression(pattern: #"([^\s{}();]+)\s*\{([^{}]*)\}"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let body = ns.substring(with: match.range(at: 2))
            func number(_ key: String) -> Int? {
                body.range(of: key + #"\s+\d+\s*;"#, options: .regularExpression).flatMap { Int(body[$0].filter(\.isNumber)) }
            }
            guard let start = number("startFace"), let count = number("nFaces") else { return nil }
            return Patch(name: ns.substring(with: match.range(at: 1)), start: start, count: count)
        }
    }

    // MARK: Quality

    struct Quality: Sendable {
        /// Per cell, the worst of its faces.
        var skewness: [Double]
        var nonOrthogonality: [Double]
        var aspectRatio: [Double]
        /// Smaller ÷ larger volume towards the neighbour with the greatest jump.
        var volumeRatio: [Double]
    }

    func quality() -> Quality {
        let faces = faceCount, cells = cellCount, tiny = 1e-300
        var centre = [SIMD3<Double>](repeating: .zero, count: faces), area = centre
        for f in 0..<faces {
            let range = Int(faceStart[f])..<Int(faceStart[f + 1]), n = Double(range.count)
            var middle = SIMD3<Double>.zero
            for i in range { middle += points[Int(facePoints[i])] }
            middle /= n
            var sum = SIMD3<Double>.zero
            func triangle(_ i: Int) -> SIMD3<Double> {
                let next = i + 1 == range.upperBound ? range.lowerBound : i + 1
                let p = points[Int(facePoints[i])]
                return cross(points[Int(facePoints[next])] - p, middle - p)
            }
            for i in range { sum += triangle(i) }
            let direction = sum / max(length(sum), tiny)
            var weight = 0.0, moment = SIMD3<Double>.zero
            for i in range {
                let a = dot(triangle(i), direction), next = i + 1 == range.upperBound ? range.lowerBound : i + 1
                weight += a
                moment += a * (points[Int(facePoints[i])] + points[Int(facePoints[next])] + middle)
            }
            area[f] = sum / 2
            centre[f] = weight > tiny ? moment / (3 * weight) : middle
        }

        // Cells from pyramids over their faces.
        var middle = [SIMD3<Double>](repeating: .zero, count: cells), faceNumber = [Double](repeating: 0, count: cells)
        for f in 0..<faces {
            let p = Int(owner[f])
            middle[p] += centre[f]; faceNumber[p] += 1
            if f < neighbour.count { let n = Int(neighbour[f]); middle[n] += centre[f]; faceNumber[n] += 1 }
        }
        for c in 0..<cells { middle[c] /= max(faceNumber[c], 1) }
        var volume = [Double](repeating: 0, count: cells), cellCentre = [SIMD3<Double>](repeating: .zero, count: cells), sums = cellCentre
        func add(_ f: Int, _ c: Int, _ sign: Double) {
            let v = sign * dot(area[f], centre[f] - middle[c])
            volume[c] += v
            cellCentre[c] += v * (0.75 * centre[f] + 0.25 * middle[c])
            sums[c] += abs(area[f])
        }
        for f in 0..<faces {
            add(f, Int(owner[f]), 1)
            if f < neighbour.count { add(f, Int(neighbour[f]), -1) }
        }
        for c in 0..<cells {
            cellCentre[c] = abs(volume[c]) > tiny ? cellCentre[c] / volume[c] : middle[c]
            volume[c] /= 3
        }

        var out = Quality(skewness: .init(repeating: 0, count: cells), nonOrthogonality: .init(repeating: 0, count: cells),
                          aspectRatio: .init(repeating: 1, count: cells), volumeRatio: .init(repeating: 1, count: cells))
        for c in 0..<cells {
            let s = sums[c]
            out.aspectRatio[c] = max(s.max() / max(s.min(), tiny), (s.x + s.y + s.z) / 6 / pow(max(volume[c], tiny), 2.0 / 3))
        }
        for f in 0..<faces {
            let p = Int(owner[f]), toFace = centre[f] - cellCentre[p]
            let isInternal = f < neighbour.count
            let normal = area[f] / max(length(area[f]), tiny)
            let d = isInternal ? cellCentre[Int(neighbour[f])] - cellCentre[p] : normal * dot(normal, toFace)
            let through = dot(area[f], d)
            let offset = toFace - dot(area[f], toFace) / (abs(through) > tiny ? through : tiny) * d
            let distance = length(offset), direction = offset / max(distance, tiny)
            var reach = (isInternal ? 0.2 : 0.4) * length(d)
            for i in Int(faceStart[f])..<Int(faceStart[f + 1]) { reach = max(reach, abs(dot(direction, points[Int(facePoints[i])] - centre[f]))) }
            let skew = distance / max(reach, tiny)
            out.skewness[p] = max(out.skewness[p], skew)
            guard isInternal else { continue }
            let n = Int(neighbour[f])
            out.skewness[n] = max(out.skewness[n], skew)
            let angle = acos(min(max(through / max(length(area[f]) * length(d), tiny), -1), 1)) * 180 / .pi
            let ratio = min(volume[p], volume[n]) / max(volume[p], volume[n], tiny)
            for c in [p, n] {
                out.nonOrthogonality[c] = max(out.nonOrthogonality[c], angle)
                out.volumeRatio[c] = min(out.volumeRatio[c], ratio)
            }
        }
        return out
    }

    /// Triangles of some faces with only the points they need.
    func surface(of faces: some Sequence<Int>) -> (vertices: [SIMD3<Float>], indices: [UInt32]) {
        var place: [Int32: UInt32] = [:], vertices: [SIMD3<Float>] = [], indices: [UInt32] = []
        for f in faces {
            let corners = facePoints[Int(faceStart[f])..<Int(faceStart[f + 1])].map { p -> UInt32 in
                if let known = place[p] { return known }
                let index = UInt32(vertices.count)
                place[p] = index
                vertices.append(SIMD3<Float>(points[Int(p)]))
                return index
            }
            for i in 1..<(corners.count - 1) { indices += [corners[0], corners[i], corners[i + 1]] }
        }
        return (vertices, indices)
    }

    // MARK: Files

    /// OpenFOAM lists, text or little-endian binary.
    struct Parser {
        private let bytes: [UInt8]
        private var at = 0
        private let isBinary: Bool
        private let labelBytes: Int
        private let scalarBytes: Int

        init?(_ data: Data) {
            bytes = [UInt8](data)
            // Only the header is text in a binary file.
            let head = String(decoding: bytes.prefix(4096), as: UTF8.self)
            guard let open = head.range(of: "FoamFile"), let close = head.range(of: "}", range: open.upperBound..<head.endIndex) else { return nil }
            let header = head[open.lowerBound..<close.upperBound]
            isBinary = header.range(of: #"format\s+binary"#, options: .regularExpression) != nil
            labelBytes = header.contains("label=64") ? 8 : 4
            scalarBytes = header.contains("scalar=32") ? 4 : 8
            guard let brace = bytes.firstIndex(of: UInt8(ascii: "}")) else { return nil }
            at = brace + 1
        }

        private mutating func skipBlank() {
            while at < bytes.count {
                if bytes[at] <= 32 { at += 1 }
                else if bytes[at] == UInt8(ascii: "/"), at + 1 < bytes.count, bytes[at + 1] == UInt8(ascii: "/") { while at < bytes.count, bytes[at] != 10 { at += 1 } }
                else { return }
            }
        }

        private mutating func take(_ character: Character) -> Bool {
            skipBlank()
            guard at < bytes.count, bytes[at] == character.asciiValue else { return false }
            at += 1
            return true
        }

        private mutating func number() -> Double? {
            skipBlank()
            let start = at
            while at < bytes.count, bytes[at] > 32, ![UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "{"), UInt8(ascii: "}")].contains(bytes[at]) { at += 1 }
            guard at > start else { return nil }
            return Double(String(decoding: bytes[start..<at], as: UTF8.self))
        }

        private mutating func integer() -> Int? {
            skipBlank()
            let start = at
            var value = 0
            while at < bytes.count, bytes[at] >= 48, bytes[at] <= 57, at - start < 18 { value = value * 10 + Int(bytes[at] - 48); at += 1 }
            return at > start ? value : nil
        }

        /// Length of a list that fits into the rest of the file.
        private mutating func count(bytesEach: Int) -> Int? {
            guard let n = integer(), n <= (bytes.count - at) / max(bytesEach, 1) + 1 else { return nil }
            return n
        }

        private mutating func block<T, U>(_ n: Int, _ type: T.Type, _ convert: (T) -> U) -> [U]? {
            let size = MemoryLayout<T>.size
            guard n >= 0, at + n * size <= bytes.count else { return nil }
            let start = at
            at += n * size
            return bytes.withUnsafeBytes { raw in (0..<n).map { convert(raw.loadUnaligned(fromByteOffset: start + $0 * size, as: T.self)) } }
        }

        mutating func labels() -> [Int32]? {
            guard let n = integer() else { return nil }
            if n == 0 { return [] }
            if take("{") {
                // Uniform list, e.g. the owner of a single cell.
                guard n < 1 << 31, let value = isBinary ? (labelBytes == 8 ? block(1, Int64.self) { Int32(truncatingIfNeeded: $0) } : block(1, Int32.self) { $0 })?.first : integer().map({ Int32(truncatingIfNeeded: $0) }) else { return nil }
                return Array(repeating: value, count: n)
            }
            guard take("("), n <= bytes.count else { return nil }
            if isBinary {
                let out = labelBytes == 8 ? block(n, Int64.self) { Int32(truncatingIfNeeded: $0) } : block(n, Int32.self) { $0 }
                return take(")") ? out : nil
            }
            var out: [Int32] = []
            out.reserveCapacity(n)
            for _ in 0..<n { guard let v = integer() else { return nil }; out.append(Int32(truncatingIfNeeded: v)) }
            return take(")") ? out : nil
        }

        mutating func vectors() -> [SIMD3<Double>]? {
            guard let n = count(bytesEach: 3), take("(") else { return nil }
            var out: [SIMD3<Double>] = []
            out.reserveCapacity(n)
            if isBinary {
                guard let v = scalarBytes == 8 ? block(3 * n, Double.self, { $0 }) : block(3 * n, Float.self, { Double($0) }) else { return nil }
                for i in 0..<n { out.append(SIMD3(v[3 * i], v[3 * i + 1], v[3 * i + 2])) }
            } else {
                for _ in 0..<n {
                    guard take("("), let x = number(), let y = number(), let z = number(), take(")") else { return nil }
                    out.append(SIMD3(x, y, z))
                }
            }
            return take(")") ? out : nil
        }

        mutating func faces() -> (start: [Int32], points: [Int32])? {
            if isBinary {
                guard let start = labels(), let points = labels() else { return nil }
                return (start, points)
            }
            guard let n = count(bytesEach: 5), take("(") else { return nil }
            var start: [Int32] = [0], points: [Int32] = []
            for _ in 0..<n {
                guard let corners = labels() else { return nil }
                points += corners
                start.append(Int32(points.count))
            }
            return take(")") ? (start, points) : nil
        }
    }
}
