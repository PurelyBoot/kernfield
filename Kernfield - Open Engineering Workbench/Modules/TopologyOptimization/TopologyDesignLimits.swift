//
//  TopologyDesignLimits.swift
//  Kernfield - Open Engineering Workbench
//
//  What a bionic run looks for, the limits its part must keep, and how a printed
//  part differs from solid material.
//

import Foundation
import simd

enum TopologyGoal: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Stiffest part for a given amount of material.
    case volume
    /// Least material that keeps every limit.
    case lightest
    /// Several amounts of material side by side.
    case series

    var id: String { rawValue }
    var title: String {
        switch self {
        case .volume: return L("Stiffest part for a set volume")
        case .lightest: return L("Lightest part that keeps the limits")
        case .series: return L("Compare several volumes")
        }
    }
}

/// How the part will be printed (FDM).
struct TopologyPrintSettings: Equatable, Codable, Sendable {
    /// Normal of the layers: 0 = x, 1 = y, 2 = z.
    var layerAxis = 2
    var nozzleMillimetres = 0.4
    var perimeters = 3
    var infillPercent = 25.0

    /// Slicers draw lines a little wider than the nozzle.
    var lineWidthMillimetres: Double { 1.125 * max(0.05, nozzleMillimetres) }
    /// Solid skin on one side.
    var skinMillimetres: Double { Double(max(1, perimeters)) * lineWidthMillimetres }
    /// A wall with all perimeters on both sides.
    var minimumWallMillimetres: Double { 2 * skinMillimetres }

    /// Share of skin in every cell, then stiffness and density compared with solid plastic.
    func factors(solid: [Bool], dims: SIMD3<Int>, cell: SIMD3<Double>) -> (stiffness: [Double], density: [Double]) {
        let infill = min(1, max(0, infillPercent / 100))
        let size = cbrt(cell.x * cell.y * cell.z)
        var share = [Double](repeating: 0, count: solid.count)
        let sides: [SIMD3<Int>] = [[-1, 0, 0], [1, 0, 0], [0, -1, 0], [0, 1, 0], [0, 0, -1], [0, 0, 1]]
        var rest = solid
        var depth = 0
        while Double(depth) * size < skinMillimetres, rest.contains(true) {
            var next = rest
            for e in rest.indices where rest[e] {
                let p = SIMD3(e % dims.x, (e / dims.x) % dims.y, e / (dims.x * dims.y))
                let open = sides.reduce(0) { count, side in
                    let q = p &+ side
                    let inside = q.x >= 0 && q.y >= 0 && q.z >= 0 && q.x < dims.x && q.y < dims.y && q.z < dims.z
                    return count + (inside && rest[(q.z * dims.y + q.y) * dims.x + q.x] ? 0 : 1)
                }
                guard open > 0 else { continue }
                share[e] = min(1, Double(open) * (skinMillimetres - Double(depth) * size) / size)
                next[e] = false
            }
            rest = next
            depth += 1
        }
        var stiffness = [Double](repeating: 0, count: solid.count), density = stiffness
        for e in solid.indices where solid[e] {
            stiffness[e] = max(0.005, PrintedFill.stiffness(solid: share[e], infill: infill))
            density[e] = share[e] + (1 - share[e]) * infill
        }
        return (stiffness, density)
    }
}


/// Limits besides yield ÷ safety factor. 0 = not checked.
struct TopologyDesignLimits: Equatable, Codable, Sendable {
    var maxDisplacementMillimetres = 0.0
    var minFrequencyHz = 0.0
    /// Mass carried by the part, spread over the loaded faces. Only for the frequency.
    var attachedMassKilograms = 0.0
    var minBucklingFactor = 0.0
    /// Every load may also point this far to the side.
    var loadTiltDegrees = 0.0
    /// nil = solid material.
    var print: TopologyPrintSettings?
    /// Range of "Compare several volumes".
    var seriesLow = 0.15
    var seriesHigh = 0.5

    init() {}

    private enum CodingKeys: String, CodingKey {
        case maxDisplacementMillimetres, minFrequencyHz, attachedMassKilograms, minBucklingFactor, loadTiltDegrees, print, seriesLow, seriesHigh
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, _ standard: Double) -> Double { ((try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil) ?? standard }
        maxDisplacementMillimetres = number(.maxDisplacementMillimetres, 0)
        minFrequencyHz = number(.minFrequencyHz, 0)
        attachedMassKilograms = number(.attachedMassKilograms, 0)
        minBucklingFactor = number(.minBucklingFactor, 0)
        loadTiltDegrees = number(.loadTiltDegrees, 0)
        seriesLow = number(.seriesLow, 0.15)
        seriesHigh = number(.seriesHigh, 0.5)
        print = (try? c.decodeIfPresent(TopologyPrintSettings.self, forKey: .print)) ?? nil
    }
}

/// What a limit is about; the one with the least reserve decides.
enum TopologyLimit: String, Codable, Sendable {
    case stress, displacement, frequency, buckling

    var title: String {
        switch self {
        case .stress: return L("Stress")
        case .displacement: return L("Displacement")
        case .frequency: return L("Natural frequency")
        case .buckling: return L("Buckling")
        }
    }
}

enum TopologyLoadTilt {
    /// Adds, for every case, two cases that hold only the sideways part of its tilted
    /// forces: all forces of a case turn together about one of two axes across the
    /// resultant. Moments keep their axis.
    static func expanded(_ input: GenerativeDesignInput, degrees: Double) -> (input: GenerativeDesignInput, sideways: [UUID: [UUID]]) {
        guard degrees > 0 else { return (input, [:]) }
        var result = input
        result.loadCases = input.allCases
        var sideways: [UUID: [UUID]] = [:]
        let slope = tan(min(45, degrees) * .pi / 180)
        for item in result.loadCases {
            var direction = item.loads.reduce(SIMD3<Double>.zero) { $0 + $1.force }
            if let strongest = item.loads.map(\.force).max(by: { simd_length($0) < simd_length($1) }), simd_length(direction) < 1e-6 * simd_length(strongest) { direction = strongest }
            guard simd_length(direction) > 0 else { continue }
            let along = simd_normalize(direction), size = abs(along)
            let helper: SIMD3<Double> = size.x <= size.y && size.x <= size.z ? [1, 0, 0] : (size.y <= size.z ? [0, 1, 0] : [0, 0, 1])
            let first = simd_normalize(simd_cross(along, helper)), second = simd_cross(along, first)
            for axis in [first, second] {
                var side = item
                side.id = UUID()
                side.moments = []
                side.loads = item.loads.map { load in
                    var turned = load
                    turned.force = slope * simd_cross(axis, load.force)
                    return turned
                }
                sideways[item.id, default: []].append(side.id)
                result.loadCases.append(side)
            }
        }
        return (result, sideways)
    }
}

/// Walls that a printer can draw with all perimeters.
enum TopologyMinimumWall {
    /// Cells a wall of this thickness needs.
    static func cells(wall: Double, cell: Double) -> Int { max(1, Int((wall / cell - 0.2).rounded(.up))) }

    /// Members thinner than `count` cells. The rounded edge of a thick member is no thin member.
    static func thinCells(_ solid: [Bool], passive: [Bool], count: Int, dims: SIMD3<Int>) -> [Int] {
        guard count > 1 else { return [] }
        let block = offsets(count)
        let corners = VoxelMorphology.erode(solid, dims: dims, offsets: block, outside: false)
        let thick = VoxelMorphology.dilate(zip(corners, solid).map { $0 && $1 }, dims: dims, offsets: block)
        let near = VoxelMorphology.dilate(thick, dims: dims, offsets: (0..<27).map { SIMD3($0 % 3 - 1, ($0 / 3) % 3 - 1, $0 / 9 - 1) })
        return solid.indices.filter { solid[$0] && !passive[$0] && !near[$0] }
    }

    /// Thickens such members inside the design space.
    static func thickened(_ solid: [Bool], passive: [Bool], inMesh: [Bool], count: Int, dims: SIMD3<Int>) -> [Bool] {
        var result = solid
        let block = offsets(count)
        for e in thinCells(solid, passive: passive, count: count, dims: dims) {
            let p = SIMD3(e % dims.x, (e / dims.x) % dims.y, e / (dims.x * dims.y))
            var best: [Int] = [], most = -1
            for shift in block {
                var cells: [Int] = [], filled = 0
                for offset in block {
                    let q = p &- shift &+ offset
                    guard q.x >= 0, q.y >= 0, q.z >= 0, q.x < dims.x, q.y < dims.y, q.z < dims.z else { break }
                    let i = (q.z * dims.y + q.y) * dims.x + q.x
                    guard inMesh[i] else { break }
                    cells.append(i)
                    if result[i] { filled += 1 }
                }
                if cells.count == block.count, filled > most { most = filled; best = cells }
            }
            for i in best { result[i] = true }
        }
        return result
    }

    private static func offsets(_ count: Int) -> [SIMD3<Int>] {
        (0..<count * count * count).map { SIMD3($0 % count, ($0 / count) % count, $0 / (count * count)) }
    }
}
