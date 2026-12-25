//
//  PrintedFill.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// How much plastic the cells of a printed part contain and how stiff that
/// makes them. Cells of similar stiffness share a level, so FEM needs only a
/// handful of materials.
struct PrintedFill: Codable, Equatable, Sendable {
    struct Level: Codable, Equatable, Sendable {
        /// Stiffness and strength relative to solid plastic.
        var stiffness: Double
        /// Mass relative to solid plastic.
        var density: Double
    }

    /// Level number per grid cell, 1-based; 0 = empty. Same order as `VoxelSolid.solid`.
    var cells: Data
    var levels: [Level]
    /// Direction the layers were stacked, in the coordinates of the grid.
    var buildDirection: [Double]
    var filamentType: String?
    var infillPercent: Double?
    /// Plastic in the part [mm³] according to the extruder.
    var depositedVolume: Double
    /// Cells as small as a print line instead of averaged ones.
    var resolvesLines: Bool? = nil
    /// Usual bead of the print [mm]; nil in parts imported before 1.13.8.
    var lineWidth: Double? = nil
    var layerHeight: Double? = nil

    /// Expected elements of a mesh that resolves the lines. A line that lies
    /// between two cells fills both, which adds about a quarter.
    func lineElementEstimate(layersPerCell: Int) -> Int {
        let width = lineWidth ?? 0.45, height = (layerHeight ?? 0.2) * Double(layersPerCell)
        return Int(1.25 * depositedVolume / (width * width * height))
    }

    static let limits = [0.015, 0.03, 0.05, 0.08, 0.12, 0.18, 0.26, 0.36, 0.48, 0.6, 0.72, 0.84, 0.94]

    /// Walls and solid layers carry in proportion to their share of a cell.
    /// Sparse infill bends, so its stiffness falls faster than its density.
    static func stiffness(solid: Double, infill: Double) -> Double {
        let s = min(max(solid, 0), 1)
        return min(1, max(0.005, s + (1 - s) * pow(min(max(infill, 0), 1), 1.5)))
    }

    init(stiffness: [Float], density: [Float], solid: [Bool], buildDirection: SIMD3<Double>, filamentType: String?, infillPercent: Double?, depositedVolume: Double) {
        var sums = [(stiffness: Double, density: Double, count: Int)](repeating: (0, 0, 0), count: Self.limits.count + 1)
        var bins = [UInt8](repeating: 0, count: solid.count)
        for i in solid.indices where solid[i] {
            let bin = Self.limits.firstIndex { Double(stiffness[i]) < $0 } ?? Self.limits.count
            bins[i] = UInt8(bin + 1)
            sums[bin].stiffness += Double(stiffness[i]); sums[bin].density += Double(density[i]); sums[bin].count += 1
        }
        var number = [UInt8](repeating: 0, count: sums.count + 1)
        levels = []
        for (bin, sum) in sums.enumerated() where sum.count > 0 {
            levels.append(Level(stiffness: sum.stiffness / Double(sum.count), density: sum.density / Double(sum.count)))
            number[bin + 1] = UInt8(levels.count)
        }
        cells = Data(bins.map { number[Int($0)] })
        self.buildDirection = [buildDirection.x, buildDirection.y, buildDirection.z]
        self.filamentType = filamentType
        self.infillPercent = infillPercent
        self.depositedVolume = depositedVolume
    }

    var direction: SIMD3<Double> { buildDirection.count == 3 ? SIMD3(buildDirection[0], buildDirection[1], buildDirection[2]) : SIMD3(0, 0, 1) }

    /// Solid plastic of the library scaled to each level.
    static func materials(levels: [Level], base: EngineeringMaterial) -> [Int: EngineeringMaterial] {
        Dictionary(uniqueKeysWithValues: levels.enumerated().map { ($0.offset + 1, base.scaled(stiffness: $0.element.stiffness, density: $0.element.density)) })
    }

    /// Library entry for the filament named in the print file.
    static func catalogID(filament: String?) -> String? {
        guard let name = filament?.uppercased() else { return nil }
        let isFilled = name.contains("CF") || name.contains("GF")
        if name.hasPrefix("PETG") || name.hasPrefix("PCTG") || name == "PET" { return "fff.petg" }
        if name.hasPrefix("PLA") { return "fff.pla" }
        if name.hasPrefix("ASA") { return "fff.asa" }
        if name.hasPrefix("ABS") { return "fff.abs" }
        if name.hasPrefix("PC") { return isFilled ? "fff.pc-cf" : nil }
        if name.hasPrefix("PP") { return isFilled ? "fff.pp-cf" : "fff.pp" }
        if name.hasPrefix("PA"), !isFilled { return "fff.pa6" }
        if name.hasPrefix("TPU") || name.hasPrefix("FLEX") { return "fff.tpu95a" }
        return nil
    }
}

extension EngineeringMaterial {
    /// Homogenised material of a partly filled cell. Strength falls with
    /// stiffness, so a safety factor still refers to the plastic itself.
    func scaled(stiffness s: Double, density d: Double) -> EngineeringMaterial {
        func times(_ v: DirectionalScalars?) -> DirectionalScalars? {
            guard var v else { return nil }
            v.v1 = v.v1.map { $0 * s }; v.v2 = v.v2.map { $0 * s }; v.v3 = v.v3.map { $0 * s }
            return v
        }
        var m = self
        m.name = String(format: "%@ %.0f %%", name, d * 100)
        m.densityKgM3 *= d
        m.youngsModulusPa *= s
        m.shearModulusPa = shearModulusPa.map { $0 * s }
        m.yieldStrengthPa = yieldStrengthPa.map { $0 * s }
        m.ultimateTensileStrengthPa = ultimateTensileStrengthPa.map { $0 * s }
        m.compressiveYieldStrengthPa = compressiveYieldStrengthPa.map { $0 * s }
        m.ultimateCompressiveStrengthPa = ultimateCompressiveStrengthPa.map { $0 * s }
        m.plasticTangentModulusPa = plasticTangentModulusPa.map { $0 * s }
        m.fatigueStrengthPa = fatigueStrengthPa.map { $0 * s }
        m.youngsModulusDirectionalPa = times(youngsModulusDirectionalPa)
        m.tensileStrengthDirectionalPa = times(tensileStrengthDirectionalPa)
        m.compressiveStrengthDirectionalPa = times(compressiveStrengthDirectionalPa)
        m.shearStrengthPa = shearStrengthPa.map { $0 * s }
        m.shearModulusDirectionalPa = times(shearModulusDirectionalPa)
        m.temperatureTable = temperatureTable?.map { row in
            var row = row
            row.youngsModulusPa = row.youngsModulusPa.map { $0 * s }
            row.yieldStrengthPa = row.yieldStrengthPa.map { $0 * s }
            row.tensileStrengthPa = row.tensileStrengthPa.map { $0 * s }
            return row
        }
        m.values = nil
        m.tensileTests = nil
        m.stressStrainReference = nil
        m.stressLifeReference = nil
        return m
    }
}

extension VoxelSolid {
    /// Without print data: a plain design space of solid material.
    var withoutPrintData: VoxelSolid {
        var copy = self
        copy.printed = nil
        return copy
    }

    /// Print data that belongs to exactly this grid.
    var validPrintData: PrintedFill? { printed.flatMap { $0.cells.count == solid.count && !$0.levels.isEmpty ? $0 : nil } }

    /// Merges cells of a printed part into larger ones of about the wanted size.
    func coarsenedPrint(cellMillimetres: Double) -> VoxelSolid {
        guard let fill = validPrintData, fill.resolvesLines != true else { return self }
        let f = SIMD3(max(1, Int((cellMillimetres / dx).rounded())), max(1, Int((cellMillimetres / dy).rounded())), max(1, Int((cellMillimetres / dz).rounded())))
        guard f != SIMD3(1, 1, 1) else { return self }
        // Whole numbers of cells, so the outer faces stay in place.
        let count = SIMD3(max(1, Int((Double(nx) / Double(f.x)).rounded())), max(1, Int((Double(ny) / Double(f.y)).rounded())), max(1, Int((Double(nz) / Double(f.z)).rounded())))
        let total = count.x * count.y * count.z
        var stiffness = [Float](repeating: 0, count: total), density = stiffness, hits = stiffness, all = stiffness
        for z in 0..<nz { for y in 0..<ny { for x in 0..<nx {
            let target = ((z * count.z / nz) * count.y + y * count.y / ny) * count.x + x * count.x / nx
            all[target] += 1
            let i = index(x, y, z)
            guard solid[i], fill.cells[fill.cells.startIndex + i] > 0 else { continue }
            let level = fill.levels[Int(fill.cells[fill.cells.startIndex + i]) - 1]
            hits[target] += 1; stiffness[target] += Float(level.stiffness); density[target] += Float(level.density)
        } } }
        var kept = [Bool](repeating: false, count: total)
        for i in 0..<total where all[i] > 0 {
            kept[i] = hits[i] >= 0.35 * all[i]
            stiffness[i] /= all[i]; density[i] /= all[i]
        }
        var out = VoxelSolid(nx: count.x, ny: count.y, nz: count.z, minX: minX, minY: minY, minZ: minZ,
                             dx: dx * Double(nx) / Double(count.x), dy: dy * Double(ny) / Double(count.y), dz: dz * Double(nz) / Double(count.z), solid: kept)
        out = out.keepingLargestConnectedComponent()
        out.printed = PrintedFill(stiffness: stiffness, density: density, solid: out.solid, buildDirection: fill.direction,
                                  filamentType: fill.filamentType, infillPercent: fill.infillPercent, depositedVolume: fill.depositedVolume)
        return out
    }
}
