//
//  OpenFOAMHeatPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Meshes the body and solves the temperature on top of a finished flow run.
/// Everything happens in `<case>/heat`; the flow case is only read.
struct OpenFOAMHeatPipeline {
    static let solver = "foamMultiRun"

    var compute: any ComputeBackend
    var settings: ComputeSettings

    func run(casePath: String, heat: CFDHeatSettings, onProgress: @escaping @MainActor (String, Double) -> Void) async throws -> CFDHeatResult {
        let caseURL = URL(fileURLWithPath: casePath), folder = caseURL.appendingPathComponent(CFDHeatCaseWriter.folderName)
        if let message = heat.validationMessage { throw CFDHeatError.unavailable(message) }
        guard let metadata = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: casePath),
              let time = OpenFOAMMeshAdaptation.latestTimeDirectory(casePath: casePath), (Double(time) ?? 0) > 0 else {
            throw CFDHeatError.unavailable(L("Calculate the flow first. The heat calculation builds on it."))
        }
        guard let mapping = compute.pathMapping ?? settings.pathMapping, let remote = mapping.remotePath(forMacPath: folder.path) else {
            throw ComputeBackendError.notReady(L("Mac/remote mount paths are not configured."))
        }
        let bootstrap = "source \(ShellQuoting.quote(settings.environmentBootstrapPath.isEmpty ? ComputeSettings.defaultEnvironmentBootstrapPath : settings.environmentBootstrapPath))"
        let fluid = CFDHeatFluid(case: metadata, settings: heat)
        var writer = CFDHeatCaseWriter(settings: heat, fluid: fluid, turbulenceModel: CFDTurbulenceModel(rawValue: metadata.turbulenceModel) ?? .kOmegaSST,
                                       pose: CFDBodyPose.load(caseURL: caseURL))

        await onProgress(L("Preparing the body…"), 0.02)
        let mirror = 1 / CFDSymmetryPlane.referenceAreaFactor(ofCaseAt: caseURL), prepared = writer
        let (body, shares) = try await Task.detached(priority: .userInitiated) { () -> (CFDHeatBody, [Double]) in
            // Left over from an earlier calculation of the same case.
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            let openings = CFDInternalFlowCaseRecord.load(caseURL: caseURL)
            let bounds = openings == nil ? Self.domainBounds(caseURL: caseURL) : nil
            let surfaces = caseURL.appendingPathComponent("constant/triSurface")
            let body = try CFDHeatBody.make(stl: surfaces.appendingPathComponent(CaseBuilder.preferredSTLFileName(in: surfaces)), openings: openings, bounds: bounds)
            let cell = heat.cellSizeMillimetres ?? body.automaticCellSize
            guard body.volume / pow(cell, 3) <= 4 * CFDHeatBody.maximumCells else {
                throw CFDHeatError.unavailable(L("This cell size gives far too many cells in the body. Choose at least \(String(format: "%.2g", body.automaticCellSize)) mm."))
            }
            try prepared.writeMeshCase(at: folder, body: body, bounds: bounds)
            return (body, CFDHeatCaseWriter.shares(heat.sources, body: body, bounds: bounds, isHalfModel: mirror > 1))
        }.value
        writer.shares = shares
        let finished = writer
        try Task.checkCancellation()

        await onProgress(L("Meshing the body…"), 0.06)
        let meshed = try await compute.exec(Self.meshCommand(bootstrap: bootstrap, remoteHeat: remote, usesWorkingCopy: settings.usesVMLocalWorkingCopy), workingDirectory: nil)
        guard meshed.succeeded else { throw Self.failure(L("Meshing the body failed."), meshed.standardOutput) }
        try Task.checkCancellation()
        let (cells, couplings) = try await Task.detached(priority: .userInitiated) { () -> (Int, [String]) in
            let log = try String(contentsOf: folder.appendingPathComponent("log.mesh"), encoding: .utf8)
            let mesh = try Self.checkMesh(log: log, body: body, heat: heat)
            func boundary(_ url: URL) throws -> String { try String(contentsOf: url.appendingPathComponent("constant/polyMesh/boundary"), encoding: .utf8) }
            let flow = try boundary(caseURL)
            let solid = try String(contentsOf: folder.appendingPathComponent("constant/solid/polyMesh/boundary"), encoding: .utf8)
            try finished.writeCoupledCase(at: folder, flowBoundary: flow, solidBoundary: solid)
            return (mesh, CFDHeatCaseWriter.couplings(flow: CFDMeshPatch.parse(flow), solid: CFDMeshPatch.parse(solid)))
        }.value

        await onProgress(L("Calculating temperatures…"), 0.2)
        let log = folder.appendingPathComponent(OpenFOAMSolverPipeline.logFileName(for: Self.solver)), limit = Double(heat.maximumIterations)
        let heartbeat = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let tail = OpenFOAMMeshPipeline.readLogTail(at: log, maxBytes: 8_000)
                guard !Task.isCancelled, let step = tail.matches(of: /\nTime = (\d+)/).last.flatMap({ Double($0.1) }) else { continue }
                await onProgress(L("Calculating temperatures · iteration \(Int(step)) of at most \(Int(limit))"), 0.2 + 0.65 * min(1, step / limit))
            }
        }
        defer { heartbeat.cancel() }
        let solved = try await compute.exec(Self.solveCommand(bootstrap: bootstrap, remoteHeat: remote, time: time, density: fluid.density, inflowKelvin: fluid.temperatureCelsius + 273.15,
                                                              usesWorkingCopy: settings.usesVMLocalWorkingCopy), workingDirectory: nil)
        heartbeat.cancel()
        guard solved.succeeded else { throw Self.failure(L("The heat calculation failed."), solved.standardOutput) }
        await onProgress(L("Reading temperatures…"), 0.95)
        return try await Task.detached(priority: .userInitiated) {
            let result = try CFDHeatResult.read(heat: folder, settings: heat, fluid: fluid, metadata: metadata, flowTime: time, couplings: couplings, bodyCells: cells,
                                                shares: shares, mirror: mirror)
            try result.save(heat: folder)
            return result
        }.value
    }

    func cancel(casePath: String) async throws {
        try await OpenFOAMSolverPipeline(compute: compute, settings: settings)
            .cancel(casePath: URL(fileURLWithPath: casePath).appendingPathComponent(CFDHeatCaseWriter.folderName).path, solver: Self.solver)
    }

    static func failure(_ title: String, _ output: String) -> CFDHeatError {
        if let note = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("KFHEAT ") }) {
            switch note.dropFirst(7) {
            case "no-flux": return .unavailable(L("The flow case holds no volume flux. Run the flow solver again, then the heat calculation."))
            default: break
            }
        }
        return .unavailable(title + "\n" + OpenFOAMMeshPipeline.compactFailureOutput(output, maxChars: 1_500))
    }

    /// Flow domain [mm] from `log.checkMesh`.
    static func domainBounds(caseURL: URL) -> (low: SIMD3<Double>, high: SIMD3<Double>)? {
        guard let log = try? String(contentsOf: caseURL.appendingPathComponent("log.checkMesh"), encoding: .utf8) else { return nil }
        return domainBounds(log: log)
    }

    static func domainBounds(log: String) -> (low: SIMD3<Double>, high: SIMD3<Double>)? {
        guard let match = log.firstMatch(of: /Overall domain bounding box \(([^)]*)\) \(([^)]*)\)/) else { return nil }
        func point(_ text: Substring) -> SIMD3<Double>? {
            let v = text.split(separator: " ").compactMap { Double($0) }
            return v.count == 3 ? SIMD3(v[0], v[1], v[2]) * 1000 : nil
        }
        guard let low = point(match.1), let high = point(match.2) else { return nil }
        return (low, high)
    }

    /// The mesh must fill the material: a leak would fill the box around it,
    /// too coarse cells would lose thin walls.
    static func checkMesh(log: String, body: CFDHeatBody, heat: CFDHeatSettings) throws -> Int {
        guard let cells = log.firstMatch(of: /\n\s+cells:\s+(\d+)/).flatMap({ Int($0.1) }), cells > 0,
              let volume = log.firstMatch(of: /Total volume = ([0-9.eE+-]+)\./).flatMap({ Double($0.1) }) else {
            throw CFDHeatError.unavailable(L("The body mesh is empty. Choose a smaller cell size for the body."))
        }
        let share = volume * 1e9 / body.volume
        guard share < 1.1 else {
            throw CFDHeatError.unavailable(L("The body mesh leaks through the surface. Choose a smaller cell size for the body or check the geometry for gaps."))
        }
        // The ground or a symmetry plane may cut off up to half of the body.
        let isCut = log.firstMatch(of: /\n\s+cut\s+(\d+)/).flatMap { Int($0.1) } ?? 0 > 0
        guard share > (isCut ? 0.35 : 0.85) else {
            throw CFDHeatError.unavailable(L("Only \(Int(share * 100)) % of the material was meshed; thin walls are missing or bodies overlap. Choose a smaller cell size for the body, or join overlapping bodies in CAD."))
        }
        for (zone, name) in heat.sources.enumerated().filter({ !$0.element.isWholeBody }).map({ (CFDHeatCaseWriter.sourceZone($0.offset), $0.element.name) })
            + heat.materialBoxes.enumerated().map({ (CFDHeatCaseWriter.materialZone($0.offset), $0.element.name) }) {
            guard let match = try log.firstMatch(of: Regex("cellZoneSet \(zone) now size (\\d+)", as: (Substring, Substring).self)), (Int(match.1) ?? 0) > 0 else {
                throw CFDHeatError.unavailable(L("The box “\(name)” contains no material."))
            }
        }
        return cells
    }

    // MARK: Scripts

    static func meshCommand(bootstrap: String, remoteHeat: String, usesWorkingCopy: Bool) -> String {
        let log = RemoteWorkingCopy.shared("log.mesh")
        return """
        \(bootstrap); \
        \(RemoteWorkingCopy.enter(remoteCase: remoteHeat, enabled: usesWorkingCopy)) \
        { blockMesh -region solid && snappyHexMesh -region solid -overwrite && topoSet -region solid -noFunctionObjects && checkMesh -region solid -noFunctionObjects; } >\(log) 2>&1; \
        status=$?; \
        kf_leave || { [ "$status" -eq 0 ] && status=74; }; \
        tail -n 25 \(log); \
        exit $status
        """
    }

    /// awk: true when the last value column stayed within `tol` of its mean
    /// (minus `base`) over the last `w` iterations. Rows of one iteration, one per patch, add up.
    static let settledAwk = #"/^#/ { next } NF > 1 { if (k && $1 == t[k]) v[k] += $c; else { k++; t[k] = $1; v[k] = $c } } END { if (k < 3 || t[k] < 2 * w) exit 1; for (j = k; j > 0 && t[j] >= t[k] - w; j--) { x = v[j]; if (!n || x < a) a = x; if (!n || x > b) b = x; s += x; n++ } m = s / n - base; if (m < 0) m = -m; exit !(b - a <= tol * m) }"#

    /// Ends the run once body temperature and heat flow stand still. Residuals
    /// are no use here: gradient limiters keep them above any strict limit.
    static func settledWatcher(inflowKelvin: Double) -> String {
        // OpenFOAM ignores a change less than 10 s after the previous one.
        "touch -d '1 minute ago' system/controlDict; { while sleep 1; do kf_t=$(ls postProcessing/solid/bodyMean/0/*.dat 2>/dev/null | head -n 1); kf_q=$(ls postProcessing/fluid/heatToFluid/0/*.dat 2>/dev/null | head -n 1); "
            + "[ -n \"$kf_t\" ] && [ -n \"$kf_q\" ] || continue; "
            + "if awk -v w=40 -v tol=0.0005 -v c=2 -v base=\(CFDHeatCaseWriter.number(inflowKelvin)) '\(settledAwk)' \"$kf_t\" && awk -v w=40 -v tol=0.002 -v c=5 -v base=0 '\(settledAwk)' \"$kf_q\"; then "
            + "sed -i 's/^stopAt .*/stopAt writeNow;/' system/controlDict; break; fi; done; } & kf_watch=$!; "
    }

    /// Velocity, flux and turbulence come from the flow case; the volume flux
    /// becomes a mass flux. Copied files keep their dates, so that only new
    /// files travel back to the shared folder.
    static func solveCommand(bootstrap: String, remoteHeat: String, time: String, density: Double, inflowKelvin: Double, usesWorkingCopy: Bool) -> String {
        let log = RemoteWorkingCopy.shared(OpenFOAMSolverPipeline.logFileName(for: solver))
        let pid = RemoteWorkingCopy.shared(OpenFOAMSolverPipeline.pidFileName(for: solver))
        let scale = "FoamFile { version 2.0; format ascii; class dictionary; object f; } massFlux { type scale; libs (\"libfieldFunctionObjects.so\"); region fluid; field phi; scale \(CFDHeatCaseWriter.number(density)); result massFlux; executeControl writeTime; writeControl writeTime; }"
        return """
        \(bootstrap); \
        \(RemoteWorkingCopy.enter(remoteCase: remoteHeat, enabled: usesWorkingCopy)) \
        for f in \(CFDHeatCaseWriter.replacements.joined(separator: " ")); do mv -f "$f\(CFDHeatCaseWriter.replacementSuffix)" "$f"; done; \
        kf_flow="$kf_src/.."; kf_time="$kf_flow"/\(ShellQuoting.quote(time)); \
        [ -f "$kf_time/phi" ] || { kf_leave; echo 'KFHEAT no-flux'; exit 3; }; \
        for f in points faces owner neighbour cellZones faceZones pointZones; do [ -f "$kf_flow/constant/polyMesh/$f" ] && cp -p "$kf_flow/constant/polyMesh/$f" constant/fluid/polyMesh/; done; \
        [ -f "$kf_flow/constant/MRFProperties" ] && cp -p "$kf_flow/constant/MRFProperties" constant/fluid/; \
        for f in U phi k omega epsilon nut nuTilda; do [ -f "$kf_time/$f" ] && cp -p "$kf_time/$f" 0/fluid/; done; \
        echo \(ShellQuoting.quote(scale)) >system/kernfieldMassFlux; \
        foamPostProcess -region fluid -time 0 -dict system/kernfieldMassFlux >"$kf_src"/log.massFlux 2>&1; \
        [ -f 0/fluid/massFlux ] || { tail -n 25 "$kf_src"/log.massFlux; kf_leave; exit 4; }; \
        LC_ALL=C sed -i -e 's/^dimensions .*/dimensions [1 0 -1 0 0 0 0];/' -e 's/^\\( *object  *\\)massFlux;/\\1phi;/' 0/fluid/massFlux && mv -f 0/fluid/massFlux 0/fluid/phi; \
        cores=$(nproc 2>/dev/null || echo 1); ranks=$((cores > 2 ? cores - 2 : cores)); [ "$ranks" -gt 12 ] && ranks=12; \
        kf_cells=$(awk '/^ *cells:/ {print $2; exit}' "$kf_flow"/log.checkMesh 2>/dev/null); \
        [ -n "$kf_cells" ] && [ "$ranks" -gt $((kf_cells / 10000 + 1)) ] && ranks=$((kf_cells / 10000 + 1)); \
        if [ "$ranks" -gt 1 ] && command -v mpirun >/dev/null 2>&1; then \
          for d in system system/fluid system/solid; do printf 'FoamFile\\n{\\n    version 2.0;\\n    format ascii;\\n    class dictionary;\\n    object decomposeParDict;\\n}\\nnumberOfSubdomains %s;\\nmethod scotch;\\n' "$ranks" >$d/decomposeParDict; done; \
          decomposePar -allRegions -force >"$kf_src"/log.decomposePar 2>&1 || { tail -n 25 "$kf_src"/log.decomposePar; kf_leave; exit 5; }; \
          \(settledWatcher(inflowKelvin: inflowKelvin)) \
          mpirun -np "$ranks" stdbuf -oL -eL \(solver) -parallel >\(log) 2>&1 & echo $! >\(pid); wait $(cat \(pid)); status=$?; \
          [ "$status" -eq 0 ] && { reconstructPar -allRegions -latestTime >"$kf_src"/log.reconstructPar 2>&1; status=$?; }; \
        else \
          \(settledWatcher(inflowKelvin: inflowKelvin)) \
          stdbuf -oL -eL \(solver) >\(log) 2>&1 & echo $! >\(pid); wait $(cat \(pid)); status=$?; \
        fi; \
        kill "$kf_watch" 2>/dev/null; rm -f \(pid); \
        if [ "$status" -eq 0 ]; then { \
          foamToVTK -region fluid -latestTime -ascii -noInternal -fields '(T wallHeatFlux)' -excludePatches '(xmin xmax ymin ymax zmin zmax "opening.*")' && \
          foamToVTK -region fluid -latestTime -fields '(T)' -excludePatches '(".*")' && \
          foamToVTK -region solid -latestTime -ascii -noInternal -fields '(T wallHeatFlux)' -excludePatches '(cut)' && \
          foamToVTK -region solid -latestTime -fields '(T)' -excludePatches '(".*")'; } >"$kf_src"/log.foamToVTK 2>&1 || { status=6; tail -n 25 "$kf_src"/log.foamToVTK; }; \
        fi; \
        rm -rf processor[0-9]* [1-9]* constant/fluid/polyMesh/points constant/fluid/polyMesh/faces constant/fluid/polyMesh/owner constant/fluid/polyMesh/neighbour constant/fluid/polyMesh/*Zones \
          0/fluid/U 0/fluid/phi 0/fluid/k 0/fluid/omega 0/fluid/epsilon 0/fluid/nut 0/fluid/nuTilda; \
        kf_leave || { [ "$status" -eq 0 ] && status=74; }; \
        [ "$status" -eq 0 ] || tail -n 30 \(log); \
        exit $status
        """
    }
}
