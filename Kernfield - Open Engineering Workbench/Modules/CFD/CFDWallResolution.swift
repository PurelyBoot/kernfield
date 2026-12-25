//
//  CFDWallResolution.swift
//  Kernfield - Open Engineering Workbench
//
//  y⁺ of the first wall cell per patch, from OpenFOAM's `yPlus` function
//  object, and what it means for the turbulence model of the case.
//

import Foundation

struct CFDWallResolution: Identifiable, Equatable, Sendable {
    enum Regime: Equatable, Sendable {
        /// y⁺ ≲ 5: the viscous sublayer is resolved.
        case resolved
        /// 5 < y⁺ < 30: buffer layer, neither resolved nor covered by the log law.
        case buffer
        /// 30…300: the log law of the wall functions holds.
        case wallFunction
        /// > 300: first cell reaches beyond the log layer.
        case tooCoarse
    }

    static let functionName = "yPlus1"

    var id: String { patch }
    var patch: String
    var minimum: Double
    var maximum: Double
    var average: Double

    var regime: Regime {
        switch average {
        case ..<5: return .resolved
        case ..<30: return .buffer
        case ...300: return .wallFunction
        default: return .tooCoarse
        }
    }

    /// Kernfield writes wall functions for every RANS model, so the log layer
    /// is the target. kOmegaSST blends its wall treatment and tolerates less.
    func isSuitable(for model: CFDTurbulenceModel) -> Bool {
        switch regime {
        case .wallFunction: return true
        case .resolved, .buffer: return model == .laminar || model == .kOmegaSST
        case .tooCoarse: return model == .laminar
        }
    }

    func advice(for model: CFDTurbulenceModel) -> String {
        if model == .laminar { return L("Laminar run: y⁺ is only an indication of the near-wall resolution.") }
        switch regime {
        case .wallFunction:
            return L("The first cell lies in the log layer (30–300), as the wall functions assume.")
        case .buffer:
            return model == .kOmegaSST
                ? L("Buffer layer (5–30): the blended wall treatment of kOmegaSST copes, but friction and separation are less certain. Coarser wall layers give y⁺ above 30.")
                : L("Buffer layer (5–30): wall functions are least accurate here. Use coarser wall layers, or kOmegaSST.")
        case .resolved:
            return model == .kOmegaSST
                ? L("The viscous sublayer is resolved.")
                : L("Below 5 the standard wall functions of this model do not hold. Use kOmegaSST or coarser wall layers.")
        case .tooCoarse:
            return L("The first cell reaches beyond the log layer. Refine the mesh at the wall; friction and separation are unreliable.")
        }
    }

    static func functionText() -> String {
        """

            \(functionName)
            {
                type            yPlus;
                libs            ("libfieldFunctionObjects.so");
                executeControl  writeTime;
                writeControl    writeTime;
            }

            \(shearFunctionName)
            {
                type            wallShearStress;
                libs            ("libfieldFunctionObjects.so");
                executeControl  writeTime;
                writeControl    writeTime;
            }
        """
    }

    /// Friction on the walls, for the forces per part.
    static let shearFunctionName = "wallShearStress1"

    /// Last written y⁺ per patch from `postProcessing/yPlus1/<time>/yPlus.dat`.
    static func readLatest(casePath: String, since: Date? = nil) -> [CFDWallResolution] {
        let root = URL(fileURLWithPath: casePath).appendingPathComponent("postProcessing/\(functionName)")
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders.sorted(by: { (Double($0.lastPathComponent) ?? -1) > (Double($1.lastPathComponent) ?? -1) }) {
            let file = folder.appendingPathComponent("yPlus.dat")
            if let since, (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast < since { continue }
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                let values = parse(text)
                if !values.isEmpty { return values }
            }
        }
        return []
    }

    /// Rows `time patch min max average`; the last time wins.
    static func parse(_ text: String) -> [CFDWallResolution] {
        var latest = -Double.infinity
        var rows: [CFDWallResolution] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 5, !parts[0].hasPrefix("#"), let time = Double(parts[0]),
                  let low = Double(parts[2]), let high = Double(parts[3]), let mean = Double(parts[4]),
                  low.isFinite, high.isFinite, mean.isFinite else { continue }
            if time > latest { latest = time; rows = [] }
            guard time == latest else { continue }
            rows.append(CFDWallResolution(patch: String(parts[1]), minimum: low, maximum: high, average: mean))
        }
        return rows
    }
}
