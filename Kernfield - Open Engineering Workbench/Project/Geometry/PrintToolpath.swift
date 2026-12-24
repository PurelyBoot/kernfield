//
//  PrintToolpath.swift
//  Kernfield - Open Engineering Workbench
//
//  Reads the extrusion moves of an FFF print with the material they deposit.
//

import Foundation
import simd

struct PrintToolpath: Sendable {
    enum Role: UInt8, Sendable {
        /// Visible walls: their outside is the surface of the part.
        case outerWall
        /// Inner walls, solid layers, bridges, gap fill.
        case solid
        /// Sparse pattern between the walls.
        case infill
        case support
        /// Skirt, brim, purge line, wipe tower.
        case helper
    }

    struct Segment: Sendable {
        /// Path of the nozzle tip: the top of the bead [mm].
        var start: SIMD3<Float>
        var end: SIMD3<Float>
        /// Deposited plastic [mm³]; 0 if the file does not tell.
        var volume: Float
        var width: Float
        var height: Float
        var role: Role
    }

    var segments: [Segment] = []
    var nozzleDiameter = 0.4
    var layerHeight = 0.2
    var filamentDiameter = 1.75
    /// Slicer name of the material, e.g. “PETG”.
    var filamentType: String?
    var infillPercent: Double?
    var layerCount = 0

    func count(_ role: Role) -> Int { segments.reduce(0) { $0 + ($1.role == role ? 1 : 0) } }
}

/// Byte parser: a print of a few hours is 50 MB of text and a million moves.
struct PrintToolpathParser {
    private var path = PrintToolpath()
    private var position = SIMD3<Double>.zero, extruder = 0.0
    private var absoluteAxes = true, absoluteExtruder = true
    private var role = PrintToolpath.Role.solid
    private var width: Double?, height: Double?
    private var layers = Set<Int>()

    static func parse(gcode: String, metadata: BgcodeMetadata? = nil, nozzleDiameter: Double? = nil, layerHeight: Double? = nil) -> PrintToolpath {
        var parser = PrintToolpathParser()
        for text in [metadata?.slicerINI, metadata?.printINI, metadata?.printerINI].compactMap({ $0 }) {
            for line in text.split(whereSeparator: \.isNewline) { parser.setting(String(line)) }
        }
        var text = gcode
        text.withUTF8 { bytes in
            // The settings stand behind the moves (PrusaSlicer) or in front of them (OrcaSlicer).
            var start = bytes.count, head = 0, seen = 0
            while start > 0, seen < 1200 {
                start -= 1
                if bytes[start] == 10 { seen += 1 }
            }
            seen = 0
            while head < start, seen < 1200 {
                if bytes[head] == 10 { seen += 1 }
                head += 1
            }
            for part in [bytes[..<head], bytes[start...]] {
                for line in String(decoding: part, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix(";") {
                    parser.setting(String(line.dropFirst()))
                }
            }
            if let nozzleDiameter { parser.path.nozzleDiameter = max(0.1, nozzleDiameter) }
            if let layerHeight { parser.path.layerHeight = max(0.03, layerHeight) }
            var i = 0
            while i < bytes.count {
                var end = i
                while end < bytes.count, bytes[end] != 10, bytes[end] != 13 { end += 1 }
                if end > i { parser.line(bytes, i, end) }
                i = end + 1
            }
        }
        parser.path.layerCount = max(1, parser.layers.count)
        return parser.path
    }

    private mutating func setting(_ line: String) {
        let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return }
        let first = parts[1].split(whereSeparator: { $0 == "," || $0 == ";" }).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? parts[1]
        switch parts[0].lowercased() {
        case "filament_type": if !first.isEmpty { path.filamentType = first }
        case "filament_diameter": if let d = Double(first), d > 0.5, d < 4 { path.filamentDiameter = d }
        case "nozzle_diameter": if let d = Double(first), d > 0.05, d < 5 { path.nozzleDiameter = d }
        case "layer_height": if let d = Double(first), d > 0.01, d < 5 { path.layerHeight = d }
        case "fill_density", "sparse_infill_density": path.infillPercent = Double(first.replacingOccurrences(of: "%", with: "")) ?? path.infillPercent
        default: break
        }
    }

    private mutating func line(_ b: UnsafeBufferPointer<UInt8>, _ from: Int, _ to: Int) {
        var i = from
        while i < to, b[i] == 32 || b[i] == 9 { i += 1 }
        guard i < to else { return }
        if b[i] == 59 { comment(String(decoding: b[i..<to], as: UTF8.self)); return }
        var end = i
        while end < to, b[end] != 59 { end += 1 }
        if end < to, b[(end + 1)...].prefix(8).contains(58) { comment(String(decoding: b[end..<to], as: UTF8.self)) }
        let command = b[i] & 0xDF
        guard command == 71 || command == 77 else { return }
        var code: Double?, x: Double?, y: Double?, z: Double?, e: Double?, ci: Double?, cj: Double?, r: Double?
        while i < end {
            let letter = b[i] & 0xDF
            i += 1
            guard letter >= 65, letter <= 90 else { continue }
            guard let value = Self.number(b, &i, end) else { continue }
            if code == nil { code = value; continue }
            switch letter {
            case 88: x = value
            case 89: y = value
            case 90: z = value
            case 69: e = value
            case 73: ci = value
            case 74: cj = value
            case 82: r = value
            default: break
            }
        }
        guard let code else { return }
        if command == 77 {
            if code == 82 { absoluteExtruder = true } else if code == 83 { absoluteExtruder = false }
            return
        }
        switch code {
        case 90: absoluteAxes = true
        case 91: absoluteAxes = false
        case 92:
            if let e { extruder = e }
            if let x { position.x = x }
            if let y { position.y = y }
            if let z { position.z = z }
        case 0, 1, 2, 3:
            var target = position
            if let x { target.x = absoluteAxes ? x : position.x + x }
            if let y { target.y = absoluteAxes ? y : position.y + y }
            if let z { target.z = absoluteAxes ? z : position.z + z }
            var fed = 0.0
            if let e {
                fed = absoluteExtruder ? e - extruder : e
                extruder = absoluteExtruder ? e : extruder + e
            }
            if fed > 1e-7 { extrude(to: target, filament: fed, center: code >= 2 ? (ci, cj, r) : nil, clockwise: code == 2) }
            position = target
        default: break
        }
    }

    private mutating func extrude(to target: SIMD3<Double>, filament: Double, center: (i: Double?, j: Double?, r: Double?)?, clockwise: Bool) {
        var points = [position, target]
        if let center, let arc = Self.arc(from: position, to: target, center: center, clockwise: clockwise) { points = arc }
        var length = zip(points, points.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        let volume = filament * .pi / 4 * path.filamentDiameter * path.filamentDiameter
        let chord = simd_distance(position, target)
        if points.count > 2, length > 3 * chord, chord > 1e-6 {
            // Rounded coordinates can turn a nearly straight arc into a full circle; the plastic tells which it is.
            let expected = volume / ((width ?? path.nozzleDiameter * 1.125) * (height ?? path.layerHeight))
            if abs(expected - chord) < abs(expected - length) { points = [position, target]; length = chord }
        }
        guard length > 1e-6 else { return }
        layers.insert(Int((target.z * 200).rounded()))
        for (a, b) in zip(points, points.dropFirst()) {
            path.segments.append(.init(start: SIMD3<Float>(a), end: SIMD3<Float>(b), volume: Float(volume * simd_distance(a, b) / length),
                                       width: Float(width ?? path.nozzleDiameter * 1.125), height: Float(height ?? path.layerHeight), role: role))
        }
    }

    /// Points on a G2 / G3 move, at most 0.03 mm off the arc.
    static func arc(from a: SIMD3<Double>, to b: SIMD3<Double>, center: (i: Double?, j: Double?, r: Double?), clockwise: Bool) -> [SIMD3<Double>]? {
        var c = SIMD2(a.x + (center.i ?? 0), a.y + (center.j ?? 0))
        if center.i == nil, center.j == nil {
            guard let r = center.r else { return nil }
            let d = SIMD2(b.x - a.x, b.y - a.y), l = simd_length(d)
            guard l > 1e-9, abs(r) >= l / 2 else { return nil }
            let h = (r * r - l * l / 4).squareRoot() * ((r > 0) == clockwise ? 1 : -1)
            c = SIMD2((a.x + b.x) / 2 + h * d.y / l, (a.y + b.y) / 2 - h * d.x / l)
        }
        let radius = simd_distance(c, SIMD2(a.x, a.y))
        guard radius > 1e-4 else { return nil }
        let start = atan2(a.y - c.y, a.x - c.x)
        var sweep = atan2(b.y - c.y, b.x - c.x) - start
        if clockwise { while sweep >= -1e-9 { sweep -= 2 * .pi } } else { while sweep <= 1e-9 { sweep += 2 * .pi } }
        let step = 2 * acos(max(0.5, 1 - 0.03 / radius))
        let count = max(1, min(720, Int((abs(sweep) / step).rounded(.up))))
        return (0...count).map { k in
            if k == count { return b }
            let t = Double(k) / Double(count), angle = start + sweep * t
            return k == 0 ? a : SIMD3(c.x + radius * cos(angle), c.y + radius * sin(angle), a.z + (b.z - a.z) * t)
        }
    }

    private mutating func comment(_ text: String) {
        if let role = Self.role(fromComment: text) { self.role = role; width = nil; return }
        let body = text.dropFirst().trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("WIDTH:") { width = Double(body.dropFirst(6)).flatMap { $0 > 0.05 && $0 < 5 ? $0 : nil } }
        if body.hasPrefix("HEIGHT:") { height = Double(body.dropFirst(7)).flatMap { $0 > 0.01 && $0 < 5 ? $0 : nil } }
    }

    /// Feature tags of PrusaSlicer, SuperSlicer, Orca / Bambu Studio and Cura; nil for other comments.
    static func role(fromComment comment: String) -> PrintToolpath.Role? {
        let body = comment.drop { $0 == ";" || $0 == " " }.uppercased()
        guard let tag = ["TYPE:", "FEATURE:"].first(where: body.hasPrefix) else { return nil }
        let name = body.dropFirst(tag.count).replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("SUPP") || name.contains("SUPPORT MATERIAL") || name.contains("SUPPORT INTERFACE") { return .support }
        if ["SKIRT", "BRIM", "WIPE TOWER", "PRIME TOWER", "CUSTOM", "PURGE", "DRAFT SHIELD", "OOZE"].contains(where: name.contains) { return .helper }
        if ["EXTERNAL PERIMETER", "OUTER WALL", "WALL OUTER", "OVERHANG"].contains(where: name.contains) { return .outerWall }
        if ["INTERNAL INFILL", "SPARSE INFILL", "FILL"].contains(name) { return .infill }
        return .solid
    }

    private static func number(_ b: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> Double? {
        while i < end, b[i] == 32 { i += 1 }
        var negative = false
        if i < end, b[i] == 45 || b[i] == 43 { negative = b[i] == 45; i += 1 }
        var value = 0.0, scale = 1.0, digits = 0, isFraction = false
        while i < end {
            let c = b[i]
            if c >= 48, c <= 57 {
                value = value * 10 + Double(c - 48)
                if isFraction { scale *= 10 }
                digits += 1
            } else if c == 46, !isFraction { isFraction = true } else { break }
            i += 1
        }
        return digits > 0 ? (negative ? -value : value) / scale : nil
    }
}
