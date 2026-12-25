//
//  CFDHeatResult.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Outcome of a heat calculation, kept as `heat/kernfield-heat.json`.
struct CFDHeatResult: Codable, Equatable, Sendable {
    struct Source: Codable, Equatable, Sendable, Identifiable {
        var id: Int
        var name: String
        var mean: Double
        var maximum: Double
    }

    static let fileName = "kernfield-heat.json"

    var settings: CFDHeatSettings
    var fluid: CFDHeatFluid
    var date = Date()
    /// Time folder of the flow this is based on.
    var flowTime: String
    var velocity: Double
    var length: Double
    /// All temperatures in °C.
    var bodyMean: Double
    var bodyMaximum: Double
    var wallMean: Double
    var sources: [Source]
    /// Heat [W] from the body into the fluid, as each side of the wall sees it.
    var heatToFluid: Double
    var heatLeavingBody: Double
    /// Heat [W] through the dry outside of a duct.
    var heatToSurroundings: Double
    /// Area of the common wall [m²].
    var area: Double
    var bodyCells: Int
    var iterations: Int
    /// Change of the mean body temperature over the last tenth of the run, relative to its rise above the fluid.
    var drift: Double
    /// Heat [W] put in; nil when a temperature is prescribed somewhere.
    var power: Double?
    /// Heat flows and area hold for the whole body, also when only half of it was meshed.
    var isHalfModel = false
    var totalHeat: Double { heatToFluid + heatToSurroundings }
    /// Part of the heat that is missing or surplus.
    var imbalance: Double {
        let given = power ?? heatLeavingBody + heatToSurroundings
        return abs(totalHeat - given) / max(abs(given), abs(totalHeat), 1e-12)
    }
    var isConverged: Bool { drift < 0.002 }
    var isReliable: Bool { isConverged && imbalance < 0.03 }

    /// Mean heat transfer coefficient [W/(m²·K)], based on the inflow temperature.
    var coefficient: Double? {
        let rise = wallMean - fluid.temperatureCelsius
        return area > 0 && abs(rise) > 1e-6 ? heatToFluid / (area * rise) : nil
    }
    /// Hottest place above the inflow per watt [K/W].
    var resistance: Double? { totalHeat > 0 ? (bodyMaximum - fluid.temperatureCelsius) / totalHeat : nil }
    /// Gr/Re²: from about 0.1 on, buoyancy changes the flow noticeably.
    var buoyancy: Double {
        9.81 * fluid.expansion * abs(wallMean - fluid.temperatureCelsius) * length / max(velocity * velocity, 1e-12)
    }
    /// What a black wall at this temperature would radiate to surroundings at inflow temperature [W].
    var possibleRadiation: Double {
        // Liquids let no heat radiation through.
        guard fluid.density < 50 else { return 0 }
        return 5.670_374e-8 * area * (pow(wallMean + 273.15, 4) - pow(fluid.temperatureCelsius + 273.15, 4))
    }

    // MARK: Files

    static func load(casePath: String) -> CFDHeatResult? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent("\(CFDHeatCaseWriter.folderName)/\(fileName)")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Self.self, from: $0) }
    }

    func save(heat: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: heat.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// Numbers of every data row of a function-object file; words become NaN.
    static func rows(_ heat: URL, region: String, function: String) -> [[String]] {
        let folder = heat.appendingPathComponent("postProcessing/\(region)/\(function)/0")
        let file = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "dat" }
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    }

    static func read(heat: URL, settings: CFDHeatSettings, fluid: CFDHeatFluid, metadata: CaseMetadata, flowTime: String, couplings: [String], bodyCells: Int,
                     shares: [Double] = [], mirror: Double = 1) throws -> CFDHeatResult {
        func series(_ name: String) -> [Double] { rows(heat, region: "solid", function: name).compactMap { $0.last.flatMap(Double.init) } }
        /// Last row of every patch: time, patch, min, max, Q, q.
        func fluxes(_ region: String, _ name: String) -> [String: Double] {
            rows(heat, region: region, function: name).reduce(into: [:]) { if $1.count >= 6, let q = Double($1[4]) { $0[$1[1]] = q } }
        }
        let mean = series("bodyMean"), maximum = series("bodyMax")
        let toFluid = fluxes("fluid", "heatToFluid"), fromSolid = fluxes("solid", "heatFromSolid")
        guard let lastMean = mean.last, let lastMaximum = maximum.last, !toFluid.isEmpty, lastMean.isFinite, lastMaximum.isFinite else {
            throw CFDHeatError.unavailable(L("The heat calculation left no readable result."))
        }
        var area = 0.0, weighted = 0.0
        for patch in couplings {
            let name = CFDHeatCaseWriter.wallMean(patch)
            guard let t = rows(heat, region: "fluid", function: name).last?.last.flatMap(Double.init), let a = patchArea(heat, function: name) else { continue }
            area += a
            weighted += a * t
        }
        let inflow = fluid.temperatureCelsius + 273.15
        let earlier = mean[max(0, mean.count - 1 - max(10, mean.count / 10))]
        return CFDHeatResult(
            settings: settings, fluid: fluid, flowTime: flowTime, velocity: metadata.inletVelocity, length: metadata.characteristicLength,
            bodyMean: lastMean - 273.15, bodyMaximum: lastMaximum - 273.15, wallMean: area > 0 ? weighted / area - 273.15 : lastMean - 273.15,
            sources: settings.sources.enumerated().compactMap { index, source in
                let zone = CFDHeatCaseWriter.sourceZone(index)
                guard !source.isWholeBody, let a = series(zone + "Mean").last, let b = series(zone + "Max").last else { return nil }
                return Source(id: index, name: source.name, mean: a - 273.15, maximum: b - 273.15)
            },
            heatToFluid: mirror * couplings.reduce(0) { $0 + (toFluid[$1] ?? 0) },
            heatLeavingBody: -mirror * couplings.reduce(0) { $0 + (fromSolid[$1] ?? 0) },
            heatToSurroundings: -mirror * (fromSolid[CFDHeatBody.outsidePatch] ?? 0),
            area: mirror * area, bodyCells: bodyCells, iterations: mean.count,
            drift: abs(lastMean - earlier) / max(abs(lastMean - inflow), 1e-6),
            power: settings.sources.allSatisfy { $0.kind == .power }
                ? mirror * settings.sources.enumerated().reduce(0) { $0 + $1.element.value * (shares.indices.contains($1.offset) ? shares[$1.offset] : 1) } : nil,
            isHalfModel: mirror > 1)
    }

    private static func patchArea(_ heat: URL, function: String) -> Double? {
        let folder = heat.appendingPathComponent("postProcessing/fluid/\(function)/0")
        let file = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "dat" }
        return file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.firstMatch(of: /# Area\s*:\s*([0-9.eE+-]+)/).flatMap { Double($0.1) }
    }

    var csv: String {
        func n(_ v: Double?) -> String { v.map { String(format: "%.6g", $0) } ?? "" }
        let rows: [(String, Double?, String)] = [
            (L("Hottest place in the body"), bodyMaximum, "°C"), (L("Mean body temperature"), bodyMean, "°C"), (L("Mean wall temperature"), wallMean, "°C"),
            (L("Inflow temperature"), fluid.temperatureCelsius, "°C"), (L("Heat to the fluid"), heatToFluid, "W"), (L("Heat to the surroundings"), heatToSurroundings, "W"),
            (L("Heat transfer coefficient"), coefficient, "W/(m²·K)"), (L("Thermal resistance"), resistance, "K/W"), (L("Wetted wall"), area, "m²"),
            (L("Heat balance error"), imbalance * 100, "%"),
        ] + sources.flatMap { [(L("\($0.name): mean"), $0.mean, "°C"), (L("\($0.name): maximum"), $0.maximum, "°C")] }
        return "quantity;value;unit\n" + rows.map { "\($0.0);\(n($0.1));\($0.2)" }.joined(separator: "\n") + "\n"
    }
}
