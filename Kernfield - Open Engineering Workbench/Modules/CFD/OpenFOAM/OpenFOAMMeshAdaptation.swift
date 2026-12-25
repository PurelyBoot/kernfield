//
//  OpenFOAMMeshAdaptation.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// How strictly cells are judged under-resolved.
enum CFDRefinementSensitivity: String, CaseIterable, Identifiable, Sendable {
    case coarse, medium, fine

    var id: String { rawValue }

    /// Velocity change across one cell, as a fraction of U∞, above which the
    /// cell is split.
    var threshold: Double {
        switch self {
        case .coarse: return 0.20
        case .medium: return 0.10
        case .fine: return 0.05
        }
    }

    var title: String {
        switch self {
        case .coarse: return L("Strong gradients only (ΔU > 20 % of U∞ per cell)")
        case .medium: return L("Medium (ΔU > 10 % of U∞ per cell)")
        case .fine: return L("Fine (ΔU > 5 % of U∞ per cell)")
        }
    }
}

/// Solution-adaptive refinement of a solved case.
///
/// The indicator is the velocity change across one cell relative to the
/// freestream, |∇U|·Δ/U∞ with Δ = ∛V: where it is large the mesh does not
/// resolve the flow (wakes, shear layers, vortex cores). Those cells are split
/// into eight with OpenFOAM 13's refineMesh in hexRef8 mode, which keeps
/// snappy's refinement levels (cellLevel, pointLevel, 2:1 balance) so the mesh
/// can be refined again. refineMesh does not touch the fields, so the solved
/// time is kept aside beforehand and mapped onto the finer mesh with mapFields;
/// the run can then be continued. Cells in the boundary layer (prism layers,
/// not hex-refinable) are left out.
enum OpenFOAMMeshAdaptation {
    static let indicatorField = "kfRefineIndicator"
    static let refineSet = "kfRefine"
    static let nearWallSet = "kfNearWall"
    static let dictPath = "system/topoSetDict.kernfieldRefine"
    static let refineDictPath = "system/refineMeshDict.kernfieldRefine"
    /// The solved state before the split, the source case for mapFields.
    static let sourceCase = "kernfieldRefineSource"
    /// Cell volumes; OpenFOAM 13's writeCellVolumes names the field Vc.
    static let cellVolumeField = "V"
    /// Helper fields of the analysis step; never mapped, removed afterwards.
    static let helperFields = ["grad(U)", "mag(grad(U))", "V", "Vc", indicatorField]
    static let logFileName = "log.kernfieldRefine"

    struct Plan: Equatable, Sendable {
        var timeDirectory: String
        var totalCells: Int
        var markedCells: Int
        var threshold: Double
        /// Every split cell becomes eight.
        var estimatedCells: Int { totalCells + 7 * markedCells }
        var maximumIndicator: Double

        var summary: String {
            let share = totalCells > 0 ? Double(markedCells) / Double(totalCells) * 100 : 0
            return L("\(markedCells) of \(totalCells) cells (\(String(format: "%.1f", share)) %) are under-resolved; refining gives about \(estimatedCells) cells. Largest velocity change per cell: \(String(format: "%.0f", maximumIndicator * 100)) % of U∞.")
        }
    }

    enum AdaptationError: LocalizedError, Equatable {
        case noSolution
        case unreadableField(String)
        case sizeMismatch(Int, Int)
        case nothingToRefine(Double)
        case tooManyCells(Int, Int)

        var errorDescription: String? {
            switch self {
            case .noSolution:
                return L("Solve the case first; refinement uses the latest velocity field.")
            case .unreadableField(let name):
                return L("Could not read the field \(name) written by OpenFOAM.")
            case .sizeMismatch(let a, let b):
                return L("Field sizes do not match (\(a) vs. \(b) cells).")
            case .nothingToRefine(let maximum):
                return L("No cell exceeds the threshold (largest velocity change per cell \(String(format: "%.0f", maximum * 100)) % of U∞). The mesh already resolves the flow at this sensitivity.")
            case .tooManyCells(let estimate, let limit):
                return L("Refining would give about \(estimate) cells, above the limit of \(limit). Choose a coarser sensitivity or a larger limit.")
            }
        }
    }

    // MARK: Fields

    /// Reads the internal field of an OpenFOAM volScalarField (ascii or binary).
    static func readInternalScalarField(_ url: URL) throws -> [Double] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let keyRange = data.range(of: Data("internalField".utf8)) else {
            throw AdaptationError.unreadableField(url.lastPathComponent)
        }
        var index = keyRange.upperBound
        func skipSpace() { while index < data.count, [0x20, 0x09, 0x0A, 0x0D].contains(data[index]) { index += 1 } }
        func word() -> String {
            skipSpace()
            let start = index
            while index < data.count, ![0x20, 0x09, 0x0A, 0x0D, 0x28, 0x3B].contains(data[index]) { index += 1 }
            return String(decoding: data[start..<index], as: UTF8.self)
        }
        let kind = word()
        if kind == "uniform" {
            // A uniform field has no size here; the caller pairs it with another field.
            return [Double(word()) ?? 0]
        }
        guard kind == "nonuniform" else { throw AdaptationError.unreadableField(url.lastPathComponent) }
        _ = word() // List<scalar>
        guard let count = Int(word()), count >= 0 else { throw AdaptationError.unreadableField(url.lastPathComponent) }
        skipSpace()
        guard index < data.count, data[index] == 0x28 else { throw AdaptationError.unreadableField(url.lastPathComponent) }
        index += 1
        let header = String(decoding: data.prefix(min(keyRange.lowerBound, 4096)), as: UTF8.self)
        if header.contains("format      binary") || header.range(of: #"format\s+binary"#, options: .regularExpression) != nil {
            let bytes = count * MemoryLayout<Double>.size
            guard index + bytes <= data.count else { throw AdaptationError.unreadableField(url.lastPathComponent) }
            return data[index..<(index + bytes)].withUnsafeBytes { raw in
                (0..<count).map { raw.loadUnaligned(fromByteOffset: $0 * 8, as: Double.self) }
            }
        }
        var values: [Double] = []
        values.reserveCapacity(count)
        while values.count < count, index < data.count {
            let token = word()
            guard let value = Double(token) else { throw AdaptationError.unreadableField(url.lastPathComponent) }
            values.append(value)
        }
        guard values.count == count else { throw AdaptationError.unreadableField(url.lastPathComponent) }
        return values
    }

    /// |∇U| · ∛V / U∞ per cell.
    static func indicator(magGradU: [Double], cellVolumes: [Double], freestream: Double) throws -> [Double] {
        let count = max(magGradU.count, cellVolumes.count)
        guard magGradU.count == count || magGradU.count == 1,
              cellVolumes.count == count || cellVolumes.count == 1 else {
            throw AdaptationError.sizeMismatch(magGradU.count, cellVolumes.count)
        }
        let u = max(freestream, 1e-6)
        return (0..<count).map { i in
            let g = magGradU[magGradU.count == 1 ? 0 : i]
            let v = cellVolumes[cellVolumes.count == 1 ? 0 : i]
            return g * cbrt(max(v, 0)) / u
        }
    }

    static func plan(indicator: [Double], threshold: Double, timeDirectory: String) -> Plan {
        Plan(
            timeDirectory: timeDirectory,
            totalCells: indicator.count,
            markedCells: indicator.reduce(0) { $0 + ($1 > threshold ? 1 : 0) },
            threshold: threshold,
            maximumIndicator: indicator.max() ?? 0
        )
    }

    /// The indicator as a volScalarField, so topoSet can select from it.
    static func indicatorFieldText(_ values: [Double]) -> String {
        var text = """
        FoamFile { version 2.0; format ascii; class volScalarField; object \(indicatorField); }
        dimensions [0 0 0 0 0 0 0];
        internalField nonuniform List<scalar> \(values.count)
        (

        """
        text.reserveCapacity(values.count * 12 + 400)
        for value in values { text += String(format: "%.5g\n", value) }
        text += ");\nboundaryField { \".*\" { type calculated; value uniform 0; } }\n"
        return text
    }

    static func topoSetDictText(threshold: Double, wallDistance: Double) -> String {
        let t = OpenFOAMNumberFormatting.formatOpenFOAMNumber(threshold)
        let d = OpenFOAMNumberFormatting.formatOpenFOAMNumber(wallDistance)
        return "FoamFile { version 2.0; format ascii; class dictionary; object topoSetDict; } actions ( "
            + "{ name \(refineSet); type cellSet; action new; source fieldToCell; field \(indicatorField); min \(t); max 1e30; } "
            + "{ name \(nearWallSet); type cellSet; action new; source patchDistanceToCell; patches (\"vehicle.*\"); distance \(d); } "
            // OpenFOAM 13 topoSet actions: new/add/delete/subset/invert/clear/remove/list.
            + "{ name \(refineSet); type cellSet; action delete; source cellToCell; set \(nearWallSet); } "
            + "{ name \(nearWallSet); type cellSet; action remove; } );"
    }

    /// hexRef8 refinement of the cell set: 2×2×2 like snappyHexMesh, reading
    /// and writing cellLevel/pointLevel and keeping the 2:1 level balance.
    static func refineMeshDictText() -> String {
        "FoamFile { version 2.0; format ascii; class dictionary; object refineMeshDict; } "
            + "hexRef8 true; set \(refineSet);"
    }

    // MARK: Remote steps

    /// Writes mag(grad(U)) and the cell volumes V into the latest time
    /// (OpenFOAM 13 writes them as Vc; renamed so the reader finds V).
    static func remoteAnalyzeCommand(bootstrap: String, remoteCase: String) -> String {
        """
        \(bootstrap); \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        { foamPostProcess -latestTime -func 'grad(U)' && foamPostProcess -latestTime -func 'mag(grad(U))' \
          && foamPostProcess -latestTime -func writeCellVolumes; } >\(logFileName) 2>&1; \
        status=$?; \
        latest=$(foamListTimes -latestTime -noZero 2>/dev/null | tail -n 1); \
        if [ "$status" -eq 0 ] && [ -n "$latest" ] && [ -f "$latest/Vc" ]; then mv -f "$latest/Vc" "$latest/\(cellVolumeField)"; fi; \
        echo "__KERNFIELD_EXIT__${status}"; tail -n 20 \(logFileName) 2>/dev/null || true; exit $status
        """
    }

    /// Selects, splits, maps, re-checks.
    ///
    /// 1. topoSet marks the cells above the threshold minus the wall band.
    /// 2. Mesh and latest time are copied to `sourceCase` (helper fields left
    ///    out); refineMesh (hexRef8) splits the set in constant/polyMesh.
    /// 3. The latest time is emptied (its fields have the old size; phi is
    ///    rebuilt from U by the solver) and mapFields -consistent fills it from
    ///    the source. mapFields maps into the controlDict start time, so
    ///    startFrom is set to latestTime for that step and restored after.
    /// 4. checkMesh. Older result times no longer fit the mesh and are
    ///    removed; 0/ (uniform) and the latest time (mapped) stay. If a step
    ///    after the copy fails, the copied mesh and time are put back.
    static func remoteRefineCommand(bootstrap: String, remoteCase: String, threshold: Double, wallDistance: Double) -> String {
        let helpers = helperFields.map { "\"$latest/\($0)\"" }.joined(separator: " ")
        return """
        \(bootstrap); \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        latest=$(foamListTimes -latestTime -noZero 2>/dev/null | tail -n 1); \
        [ -n "$latest" ] || { echo 'no solved time'; exit 1; }; \
        printf '%s\\n' \(ShellQuoting.quote(topoSetDictText(threshold: threshold, wallDistance: wallDistance))) >\(dictPath); \
        printf '%s\\n' \(ShellQuoting.quote(refineMeshDictText())) >\(refineDictPath); \
        rm -rf \(sourceCase); staged=0; \
        { topoSet -latestTime -noFunctionObjects -dict \(dictPath) \
          && rm -rf \(helpers) \
          && mkdir -p \(sourceCase)/constant \
          && cp -R system \(sourceCase)/ && cp -R constant/polyMesh \(sourceCase)/constant/ && cp -R "$latest" \(sourceCase)/ \
          && staged=1 \
          && refineMesh -noFunctionObjects -dict \(refineDictPath) \
          && find "$latest" -maxdepth 1 -type f -delete \
          && cp system/controlDict system/controlDict.kernfieldRefine \
          && foamDictionary system/controlDict -entry startFrom -set latestTime >/dev/null \
          && { mapFields \(sourceCase) -consistent -sourceTime latestTime -noFunctionObjects; mapped=$?; \
               mv -f system/controlDict.kernfieldRefine system/controlDict; [ "$mapped" -eq 0 ]; } \
          && checkMesh -latestTime -noFunctionObjects; } >>\(logFileName) 2>&1; \
        status=$?; \
        if [ -f system/controlDict.kernfieldRefine ]; then mv -f system/controlDict.kernfieldRefine system/controlDict; fi; \
        if [ "$status" -eq 0 ]; then \
          for t in $(foamListTimes -noZero 2>/dev/null); do [ "$t" != "$latest" ] && rm -rf "$t"; done; \
          rm -rf processor[0-9]* \(sourceCase) constant/polyMesh/surfaceIndex constant/polyMesh/cellProc constant/polyMesh/sets/\(refineSet); \
          cp \(logFileName) log.checkMesh.refined 2>/dev/null || true; \
        elif [ "$staged" -eq 1 ]; then \
          echo 'Refinement failed; restoring the previous mesh and solution.' >>\(logFileName); \
          rm -rf constant/polyMesh "$latest" && cp -R \(sourceCase)/constant/polyMesh constant/ && cp -R \(sourceCase)/"$latest" . && rm -rf \(sourceCase); \
        fi; \
        echo "__KERNFIELD_EXIT__${status}"; tail -n 20 \(logFileName) 2>/dev/null || true; exit $status
        """
    }

    /// Wall band left out of the refinement: the prism layers plus one cell.
    static func wallDistance(cellSizeMillimetres: Double) -> Double {
        // Surface cells are level 2–4 of the background size; layers take
        // up to ~0.35 of a surface cell each (5 layers).
        max(cellSizeMillimetres, 1) / 1000 / 4 * 1.5
    }

    static func latestTimeDirectory(casePath: String) -> String? {
        OpenFOAMSolverPipeline.latestResultTime(casePath: casePath).flatMap { time in
            (try? FileManager.default.contentsOfDirectory(atPath: casePath))?
                .first { Double($0) == time }
        }
    }
}
