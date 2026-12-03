//
//  OpenFOAMStreamlinesPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum OpenFOAMStreamlinesError: LocalizedError, Equatable {
    case noCase
    case noStreamlines
    case noVolumeVTK
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noCase:
            return L("No OpenFOAM case path.")
        case .noStreamlines:
            return L("Could not build streamlines from the volume field (no ribbons survived). Check that the solve finished, foamToVTK wrote a volume mesh, and the seed rake sits in the fluid — full-scale models often need a coarser cell size.")
        case .noVolumeVTK:
            return L("No volume VTK found. Run “Prepare surface preview” first (foamToVTK also writes the volume mesh).")
        case .exportFailed(let detail):
            return detail
        }
    }
}

/// How volume streamlines are seeded upstream of the body.
enum CFDStreamlineSeedMode: String, CaseIterable, Identifiable, Sendable {
    case rake
    case probe

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rake: return L("Full rake")
        case .probe: return L("Probe disk")
        }
    }

    var help: String {
        switch self {
        case .rake:
            return L("Vertical seed line upstream of the body (one rake). Shift sideways across the flow.")
        case .probe:
            return L("Circular seed disk — shift, resize, and densify to inspect local flow.")
        }
    }
}

/// Cached in-app CFD preview panes (tab-style switching without recompute).
enum CFDPreviewMode: String, CaseIterable, Identifiable, Sendable {
    case surface
    case streamlines
    case midplane
    case vortices

    var id: String { rawValue }

    var title: String {
        switch self {
        case .surface: return L("Surface")
        case .streamlines: return L("Streamlines")
        case .midplane: return L("Midplane")
        case .vortices: return L("Vortices")
        }
    }
}

/// Builds volume streamlines for in-app preview from foamToVTK volume VTK.
struct OpenFOAMStreamlinesPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings

    static let functionObjectName = "streamLineKernfield"
    static let outputSubdir = "postProcessing/\(functionObjectName)"

    func prepareStreamlines(
        casePath: String,
        analysis: CFDAnalysisSettings,
        domain: ComputationalDomain? = nil,
        bodyBoundsMetres: (min: SIMD3<Double>, max: SIMD3<Double>)? = nil,
        rakeShiftBodyLengths: Double = 0,
        verticalShift: Double = 0,
        seedMode: CFDStreamlineSeedMode = .rake,
        probeRadiusFraction: Double = 0.10,
        probeDensity: Double = 0.45,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> StreamlineSet {
        _ = domain // retained for callers / future far-field options
        try? FileManager.default.removeItem(at: Self.cachedStreamlinesURL(casePath: casePath))

        await onProgress(L("Locating volume VTK…"), 0.15)
        if Self.findVolumeVTK(in: casePath) == nil {
            try await exportVolumeVTK(casePath: casePath, ascii: false, onProgress: onProgress)
        }

        guard let volumeURL = Self.findVolumeVTK(in: casePath) else {
            throw OpenFOAMStreamlinesError.noVolumeVTK
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: volumeURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 750_000_000 {
            throw OpenFOAMStreamlinesError.exportFailed(
                L("Volume VTK is \(ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)) — too large to integrate in-app. Use a coarser cell size and re-mesh/re-solve, then prepare streamlines again.")
            )
        }

        await onProgress(L("Loading volume velocity field…"), 0.55)
        let analysisCopy = analysis
        let bodyBounds = bodyBoundsMetres
        let rake = rakeShiftBodyLengths
        let vert = verticalShift
        let mode = seedMode
        let probeR = probeRadiusFraction
        let probeD = probeDensity
        let casePathCopy = casePath
        let progressHandler = onProgress
        func integrate(_ volumeURL: URL) async throws -> StreamlineSet {
            try await Task.detached(priority: .userInitiated) {
                let field = try VTKLegacyUnstructuredGridReader().readVelocityField(from: volumeURL) { parsed in
                    let fraction = 0.55 + 0.19 * parsed
                    Task { @MainActor in
                        progressHandler(L("Reading VTK volume data · \(Int(parsed * 100))%"), fraction)
                    }
                }
                return try Self.integrateFromField(
                    field: field,
                    casePath: casePathCopy,
                    analysis: analysisCopy,
                    bodyBoundsMetres: bodyBounds,
                    rakeShiftBodyLengths: rake,
                    verticalShift: vert,
                    seedMode: mode,
                    probeRadiusFraction: probeR,
                    probeDensity: probeD,
                    onIntegrationProgress: { completed, total in
                        let fraction = 0.74 + 0.25 * Double(min(completed, total)) / Double(max(total, 1))
                        Task { @MainActor in
                            progressHandler(L("Integrating streamlines · \(completed)/\(total) paths"), fraction)
                        }
                    }
                )
            }.value
        }

        let set: StreamlineSet
        do {
            set = try await integrate(volumeURL)
        } catch is VTKUnstructuredReaderError where Self.isBinaryVTK(volumeURL) {
            // Safety net for the binary export: fall back to the ASCII format.
            await onProgress(L("Binary volume VTK could not be read · exporting as ASCII…"), 0.3)
            VTKVolumeFieldCache.shared.removeAll()
            try? FileManager.default.removeItem(at: volumeURL)
            try await exportVolumeVTK(casePath: casePath, ascii: true, onProgress: onProgress)
            guard let asciiURL = Self.findVolumeVTK(in: casePath) else {
                throw OpenFOAMStreamlinesError.noVolumeVTK
            }
            set = try await integrate(asciiURL)
        }
        await onProgress(
            L("Streamlines ready · \(set.lines.count) threads."),
            1
        )
        return set
    }

    /// Runs foamToVTK for the internal mesh. Binary output is several times
    /// smaller and faster to write and parse; `ascii` is the fallback.
    private func exportVolumeVTK(
        casePath: String,
        ascii: Bool,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        guard let mapping = compute.pathMapping ?? settings.pathMapping else {
            throw ComputeBackendError.notReady(L("Mac/remote mount paths are not configured."))
        }
        guard let remoteCase = mapping.remotePath(forMacPath: casePath)
                ?? mapping.remotePath(forMacPath: casePath.hasSuffix("/") ? String(casePath.dropLast()) : casePath + "/") else {
            throw ComputeBackendError.notReady(L("Case is not under the configured Mac mount path (\(mapping.macRoot))."))
        }
        let bootstrapPath = settings.environmentBootstrapPath.isEmpty
            ? ComputeSettings.defaultEnvironmentBootstrapPath
            : settings.environmentBootstrapPath
        let bootstrap = "source \(ShellQuoting.quote(bootstrapPath))"
        await onProgress(L("Running foamToVTK for volume field…"), 0.3)
        let command = OpenFOAMSurfacePreviewPipeline.remoteVolumeFoamToVTKCommand(
            bootstrap: bootstrap,
            remoteCase: remoteCase,
            ascii: ascii
        )
        let logURL = URL(fileURLWithPath: casePath).appendingPathComponent("log.foamToVTK.volume")
        let exportStarted = Date()
        let progressHandler = onProgress
        let heartbeat = Task.detached(priority: .utility) {
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                tick += 1
                let hint = OpenFOAMMeshPipeline.logHeartbeatHint(at: logURL, tick: tick)
                let fraction = min(0.52, 0.30 + 0.22 * (1 - exp(-Double(tick) / 90)))
                let eta = ComputeProgressETA.statusLine(fraction: fraction, startedAt: exportStarted)
                Task { @MainActor in
                    progressHandler(L("foamToVTK volume · \(hint) · \(eta)"), fraction)
                }
            }
        }
        let result: ComputeExecResult
        do {
            result = try await compute.exec(command, workingDirectory: nil)
        } catch {
            heartbeat.cancel()
            throw error
        }
        heartbeat.cancel()
        guard result.succeeded else {
            throw OpenFOAMStreamlinesError.exportFailed(
                OpenFOAMMeshPipeline.compactFailureOutput(result.standardOutput)
            )
        }
    }

    /// True when the legacy VTK header declares BINARY encoding.
    nonisolated static func isBinaryVTK(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 512) else { return false }
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .prefix(4)
            .contains { $0.trimmingCharacters(in: .whitespaces).uppercased() == "BINARY" }
    }

    /// Fast re-seed from an existing volume VTK (rake nudge / UI scrubbing). Local-only; no VM.
    func reintegrateStreamlines(
        casePath: String,
        analysis: CFDAnalysisSettings,
        bodyBoundsMetres: (min: SIMD3<Double>, max: SIMD3<Double>)? = nil,
        rakeShiftBodyLengths: Double = 0,
        verticalShift: Double = 0,
        seedMode: CFDStreamlineSeedMode = .rake,
        probeRadiusFraction: Double = 0.10,
        probeDensity: Double = 0.45
    ) throws -> StreamlineSet {
        try Self.reintegrateStreamlines(
            casePath: casePath,
            analysis: analysis,
            bodyBoundsMetres: bodyBoundsMetres,
            rakeShiftBodyLengths: rakeShiftBodyLengths,
            verticalShift: verticalShift,
            seedMode: seedMode,
            probeRadiusFraction: probeRadiusFraction,
            probeDensity: probeDensity
        )
    }

    /// Local re-integration without a compute backend (safe to call from a background task).
    nonisolated static func reintegrateStreamlines(
        casePath: String,
        analysis: CFDAnalysisSettings,
        bodyBoundsMetres: (min: SIMD3<Double>, max: SIMD3<Double>)? = nil,
        rakeShiftBodyLengths: Double = 0,
        verticalShift: Double = 0,
        seedMode: CFDStreamlineSeedMode = .rake,
        probeRadiusFraction: Double = 0.10,
        probeDensity: Double = 0.45
    ) throws -> StreamlineSet {
        guard let volumeURL = findVolumeVTK(in: casePath) else {
            throw OpenFOAMStreamlinesError.noVolumeVTK
        }
        let field = try VTKLegacyUnstructuredGridReader().readVelocityField(from: volumeURL)
        return try integrateFromField(
            field: field,
            casePath: casePath,
            analysis: analysis,
            bodyBoundsMetres: bodyBoundsMetres,
            rakeShiftBodyLengths: rakeShiftBodyLengths,
            verticalShift: verticalShift,
            seedMode: seedMode,
            probeRadiusFraction: probeRadiusFraction,
            probeDensity: probeDensity
        )
    }

    private nonisolated static func integrateFromField(
        field: VTKVolumeVelocityField,
        casePath: String,
        analysis: CFDAnalysisSettings,
        bodyBoundsMetres: (min: SIMD3<Double>, max: SIMD3<Double>)?,
        rakeShiftBodyLengths: Double,
        verticalShift: Double = 0,
        seedMode: CFDStreamlineSeedMode = .rake,
        probeRadiusFraction: Double = 0.10,
        probeDensity: Double = 0.45,
        onIntegrationProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> StreamlineSet {
        let workingField = subsampledVelocityField(field, maxPoints: 350_000)
        // Prefer CFD surface body (matches clay preview) over project STL bbox.
        let body = resolveBodyBoundsMetres(
            explicit: bodyBoundsMetres,
            volumeField: workingField,
            casePath: casePath,
            preferSurfaceOverExplicit: true
        )
        let flow = resolveFlowDirection(
            analysis: analysis,
            casePath: casePath,
            field: workingField,
            body: body
        )
        let rawSeeds: [SIMD3<Float>]
        switch seedMode {
        case .rake:
            // Five vertical rakes span the body instead of concentrating every
            // path on one column; the integrator distributes them across cores.
            rawSeeds = seedPlaneThroughBody(
                body: body,
                flow: flow,
                lateralCount: 5,
                verticalCount: 14,
                rakeLateralShift: rakeShiftBodyLengths
            )
        case .probe:
            let density = min(1, max(0, probeDensity))
            let rings = max(1, Int((2.0 + density * 5.0).rounded()))
            let perRing = max(6, Int((6.0 + density * 18.0).rounded()))
            rawSeeds = seedProbeDisk(
                body: body,
                flow: flow,
                lateralShift: rakeShiftBodyLengths,
                verticalShift: verticalShift,
                radiusFraction: min(0.45, max(0.03, probeRadiusFraction)),
                ringCount: rings,
                pointsPerRing: perRing
            )
        }
        // Seeds must sit inside the volume VTK bbox — otherwise every ribbon dies immediately.
        let seeds = clampSeedsToField(rawSeeds, field: workingField, flow: flow, body: body)

        let bodyExtent = max(
            body.max.x - body.min.x,
            body.max.y - body.min.y,
            body.max.z - body.min.z,
            1e-4
        )
        var occupancy: CFDBodyOccupancy?
        if let surface = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: casePath),
           let poly = try? VTKLegacyPolyDataReader().read(from: surface) {
            let surfacePoints = subsampledPoints(poly.points, maxCount: 120_000)
            // Shell only on large bodies — fillInterior can seal the whole domain AABB.
            let fillInterior = bodyExtent < 5
            occupancy = CFDBodyOccupancy.fromSurfacePoints(
                surfacePoints,
                maxCellsPerAxis: 144,
                fillInterior: fillInterior,
                shellRadius: 0
            )
        }

        var integrator = CFDStreamlineIntegrator()
        integrator.maxSampleDistance = Float(bodyExtent) * 0.45
        integrator.bodyOccupancy = occupancy
        integrator.stepLengthFraction = bodyExtent > 5 ? 0.0025 : 0.0035
        integrator.maxSteps = bodyExtent > 5 ? 1_600 : 1_100
        integrator.minSpeed = 1e-5
        let caseU = Self.inletVelocityFromCaseMetadata(casePath: casePath)
        integrator.freestreamSpeed = Float(max(caseU ?? analysis.inletVelocity, 1e-3))
        let flowUnit = flow.unitVector
        integrator.freestreamDirection = SIMD3(Float(flowUnit.0), Float(flowUnit.1), Float(flowUnit.2))
        var set = integrator.integrate(field: workingField, seeds: seeds, onProgress: onIntegrationProgress)
        if set.isEmpty, occupancy != nil {
            // Occupancy may have eaten the rake — retry in open fluid.
            integrator.bodyOccupancy = nil
            set = integrator.integrate(field: workingField, seeds: seeds, onProgress: onIntegrationProgress)
        }
        guard !set.isEmpty else {
            throw OpenFOAMStreamlinesError.noStreamlines
        }

        var out = set
        // Keep ribbons visible on full-scale aircraft without turning into solid slabs.
        let radiusFrac = seedMode == .probe ? 0.0035 : 0.0025
        out.tubeRadiusMetres = min(Float(bodyExtent) * Float(radiusFrac), max(Float(bodyExtent) * 0.0008, 0.05))
        try cacheStreamlines(out, casePath: casePath)
        return out
    }

    /// Pull seeds into the volume field so they are not born outside the CFD domain.
    nonisolated static func clampSeedsToField(
        _ seeds: [SIMD3<Float>],
        field: VTKVolumeVelocityField,
        flow: CFDFlowDirection,
        body: (min: SIMD3<Double>, max: SIMD3<Double>)
    ) -> [SIMD3<Float>] {
        let box = field.boundingBox
        let extent = max(box.max.x - box.min.x, box.max.y - box.min.y, box.max.z - box.min.z, 1e-3)
        // The margin keeps seeds off the domain walls. It must scale with the
        // body, not the domain: 3 % of a 2.4 m domain is 72 mm, which pushed
        // every seed of a 60 mm tall body on a ground plane above the body.
        let bodySize = SIMD3<Float>(
            Float(body.max.x - body.min.x), Float(body.max.y - body.min.y), Float(body.max.z - body.min.z)
        )
        let smallestBodySide = [bodySize.x, bodySize.y, bodySize.z].filter { $0 > 1e-6 }.min() ?? extent
        let margin = min(extent * 0.03, smallestBodySide * 0.05)
        let minB = box.min + SIMD3(repeating: margin)
        let maxB = box.max - SIMD3(repeating: margin)
        guard minB.x < maxB.x, minB.y < maxB.y, minB.z < maxB.z else { return seeds }

        // Prefer an upstream plane that still sits in-fluid relative to the body.
        let bodyMin = SIMD3(Float(body.min.x), Float(body.min.y), Float(body.min.z))
        let bodyMax = SIMD3(Float(body.max.x), Float(body.max.y), Float(body.max.z))

        return seeds.map { seed in
            var p = SIMD3(
                min(max(seed.x, minB.x), maxB.x),
                min(max(seed.y, minB.y), maxB.y),
                min(max(seed.z, minB.z), maxB.z)
            )
            switch flow {
            case .plusX:
                p.x = min(p.x, max(minB.x, bodyMin.x - margin))
            case .minusX:
                p.x = max(p.x, min(maxB.x, bodyMax.x + margin))
            case .plusY:
                p.y = min(p.y, max(minB.y, bodyMin.y - margin))
            case .minusY:
                p.y = max(p.y, min(maxB.y, bodyMax.y + margin))
            case .plusZ:
                p.z = min(p.z, max(minB.z, bodyMin.z - margin))
            case .minusZ:
                p.z = max(p.z, min(maxB.z, bodyMax.z + margin))
            }
            return p
        }
        // Seeds below a ground plane all land on the same clamped height;
        // identical seeds would only draw the same ribbon several times.
        .reduce(into: [SIMD3<Float>]()) { kept, seed in
            if !kept.contains(where: { simd_distance($0, seed) < margin * 0.5 }) { kept.append(seed) }
        }
    }

    /// Uniform stride subsample — full-scale CFD VTKs can have millions of points.
    private nonisolated static func subsampledVelocityField(
        _ field: VTKVolumeVelocityField,
        maxPoints: Int
    ) -> VTKVolumeVelocityField {
        guard field.points.count > maxPoints, maxPoints > 0 else { return field }
        let step = max(1, field.points.count / maxPoints)
        var points: [SIMD3<Float>] = []
        var velocities: [SIMD3<Float>] = []
        var pressures: [Float] = []
        let hasP = field.pressures?.count == field.points.count
        points.reserveCapacity(maxPoints)
        velocities.reserveCapacity(maxPoints)
        if hasP { pressures.reserveCapacity(maxPoints) }
        var i = 0
        while i < field.points.count, points.count < maxPoints {
            points.append(field.points[i])
            if i < field.velocities.count {
                velocities.append(field.velocities[i])
            }
            if hasP, let p = field.pressures?[i] {
                pressures.append(p)
            }
            i += step
        }
        guard points.count == velocities.count, !points.isEmpty else { return field }
        return VTKVolumeVelocityField(
            points: points,
            velocities: velocities,
            pressures: hasP && pressures.count == points.count ? pressures : nil
        )
    }

    private nonisolated static func subsampledPoints(_ points: [SIMD3<Float>], maxCount: Int) -> [SIMD3<Float>] {
        guard points.count > maxCount, maxCount > 0 else { return points }
        let step = max(1, points.count / maxCount)
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(maxCount)
        var i = 0
        while i < points.count, out.count < maxCount {
            out.append(points[i])
            i += step
        }
        return out
    }

    func loadExistingStreamlines(casePath: String) throws -> StreamlineSet {
        let cached = Self.cachedStreamlinesURL(casePath: casePath)
        if FileManager.default.fileExists(atPath: cached.path) {
            let poly = try VTKLegacyPolyDataReader().read(from: cached)
            if let set = poly.streamlineSet(), !set.isEmpty {
                return set
            }
        }
        throw OpenFOAMStreamlinesError.noStreamlines
    }

    /// Internal mesh VTK written by foamToVTK at `VTK/<case>_<time>.vtk` (no patch subfolder).
    static func findVolumeVTK(in casePath: String) -> URL? {
        let vtkRoot = URL(fileURLWithPath: casePath).appendingPathComponent("VTK", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: vtkRoot,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let candidates = items.filter { url in
            url.pathExtension.lowercased() == "vtk"
                && !url.hasDirectoryPath
                && url.deletingLastPathComponent().lastPathComponent == "VTK"
                && volumeVTKLooksComplete(url)
        }
        return candidates
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if d0 != d1 { return d0 > d1 }
                let s0 = (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let s1 = (try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return s0 > s1
            }
            .first
    }

    /// Reject interrupted foamToVTK files before the full parser touches them.
    /// ASCII point coordinates alone need substantially more than four bytes per
    /// component; this deliberately conservative bound catches truncated headers
    /// while retaining valid compact fixtures and normal OpenFOAM output.
    static func volumeVTKLooksComplete(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let byteCount = (attrs[.size] as? NSNumber)?.int64Value,
              byteCount > 0,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65_536), !data.isEmpty else { return false }
        let header = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: #"(?im)^POINTS\s+(\d+)\s+"#),
              let match = regex.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)),
              let countRange = Range(match.range(at: 1), in: header),
              let pointCount = Int(header[countRange]), pointCount > 0 else { return false }
        guard byteCount >= Int64(pointCount) * 12 else { return false }

        // foamToVTK first writes points and connectivity, then appends the
        // POINT_DATA/CELL_DATA arrays. A growing file can be hundreds of MB
        // while it still contains no velocity field; never hand that to the
        // parser as if it were a finished VTK.
        guard let mapped = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        func contains(_ marker: String) -> Bool {
            mapped.range(of: Data(marker.utf8)) != nil
        }
        return contains("POINT_DATA") && contains("CELL_DATA") && contains("U 3 ")
    }

    static func cachedStreamlinesURL(casePath: String) -> URL {
        URL(fileURLWithPath: casePath)
            .appendingPathComponent("postProcessing", isDirectory: true)
            .appendingPathComponent(functionObjectName, isDirectory: true)
            .appendingPathComponent("kernfield-streamlines.vtk")
    }

    static func cacheStreamlines(_ set: StreamlineSet, casePath: String) throws {
        let url = cachedStreamlinesURL(casePath: casePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeLegacyPolylineVTK(set, to: url)
    }

    static func writeLegacyPolylineVTK(_ set: StreamlineSet, to url: URL) throws {
        var linesOut = 0
        var size = 0
        for line in set.lines where line.count >= 2 {
            linesOut += 1
            size += 1 + line.count
        }
        var body = """
        # vtk DataFile Version 3.0
        Kernfield streamlines
        ASCII
        DATASET POLYDATA
        POINTS \(set.points.count) float

        """
        for p in set.points {
            body += "\(p.x) \(p.y) \(p.z)\n"
        }
        body += "LINES \(linesOut) \(size)\n"
        for line in set.lines where line.count >= 2 {
            body += "\(line.count) " + line.map(String.init).joined(separator: " ") + "\n"
        }
        body += "POINT_DATA \(set.points.count)\n"
        body += "SCALARS U_magnitude float 1\n"
        body += "LOOKUP_TABLE default\n"
        for s in set.scalars {
            body += "\(s)\n"
        }
        try body.write(to: url, atomically: true, encoding: .utf8)
    }

    static func seedPoints(
        from segment: (start: SIMD3<Double>, end: SIMD3<Double>, count: Int),
        count: Int
    ) -> [SIMD3<Float>] {
        let n = max(count, 2)
        return (0..<n).map { i in
            let t = Double(i) / Double(n - 1)
            let p = segment.start * (1 - t) + segment.end * t
            return SIMD3(Float(p.x), Float(p.y), Float(p.z))
        }
    }

    /// Body AABB in metres: CFD surface → explicit project bbox → volume fallback.
    static func resolveBodyBoundsMetres(
        explicit: (min: SIMD3<Double>, max: SIMD3<Double>)?,
        volumeField: VTKVolumeVelocityField,
        casePath: String,
        preferSurfaceOverExplicit: Bool = false
    ) -> (min: SIMD3<Double>, max: SIMD3<Double>) {
        let fieldBox = volumeField.boundingBox
        let fieldExtent = max(
            Double(fieldBox.max.x - fieldBox.min.x),
            Double(fieldBox.max.y - fieldBox.min.y),
            Double(fieldBox.max.z - fieldBox.min.z),
            1e-6
        )

        func extent(_ b: (min: SIMD3<Double>, max: SIMD3<Double>)) -> Double {
            max(b.max.x - b.min.x, b.max.y - b.min.y, b.max.z - b.min.z, 1e-6)
        }

        func fitsField(_ b: (min: SIMD3<Double>, max: SIMD3<Double>)) -> Bool {
            // Reject bounds that are wildly larger than the volume mesh (mm vs m mixups).
            extent(b) <= fieldExtent * 4
        }

        let rawSurface: (min: SIMD3<Double>, max: SIMD3<Double>)? = {
            guard let surface = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: casePath),
                  let poly = try? VTKLegacyPolyDataReader().read(from: surface),
                  let first = poly.points.first else { return nil }
            let minP = poly.points.reduce(first, simd_min)
            let maxP = poly.points.reduce(first, simd_max)
            return (
                SIMD3(Double(minP.x), Double(minP.y), Double(minP.z)),
                SIMD3(Double(maxP.x), Double(maxP.y), Double(maxP.z))
            )
        }()

        let surfaceBounds: (min: SIMD3<Double>, max: SIMD3<Double>)? = {
            guard let raw = rawSurface else { return nil }
            if fitsField(raw) { return raw }
            // Surface still in millimetres while volume field is metres.
            let scaled = (raw.min / 1000, raw.max / 1000)
            if fitsField(scaled) { return scaled }
            return nil
        }()

        if preferSurfaceOverExplicit, let surfaceBounds { return surfaceBounds }
        if let explicit, fitsField(explicit) { return explicit }
        if let surfaceBounds { return surfaceBounds }
        if let explicit { return explicit }

        let center = 0.5 * (fieldBox.min + fieldBox.max)
        let half = 0.05 * (fieldBox.max - fieldBox.min)
        return (
            SIMD3(Double(center.x - half.x), Double(center.y - half.y), Double(center.z - half.z)),
            SIMD3(Double(center.x + half.x), Double(center.y + half.y), Double(center.z + half.z))
        )
    }

    /// Case metadata → freestream sample → UI setting. Ensures rake sits upstream of the body.
    static func resolveFlowDirection(
        analysis: CFDAnalysisSettings,
        casePath: String,
        field: VTKVolumeVelocityField,
        body: (min: SIMD3<Double>, max: SIMD3<Double>)
    ) -> CFDFlowDirection {
        var candidate = flowDirectionFromCaseMetadata(casePath: casePath) ?? analysis.flowDirection
        if let inferred = inferredFlowDirection(field: field, body: body) {
            candidate = inferred
        }
        return ensureUpstream(flow: candidate, field: field, body: body)
    }

    static func flowDirectionFromCaseMetadata(casePath: String) -> CFDFlowDirection? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(CaseMetadata.fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let meta = try? decoder.decode(CaseMetadata.self, from: data) else { return nil }
        return CFDFlowDirection(rawValue: meta.flowDirection)
    }

    static func inletVelocityFromCaseMetadata(casePath: String) -> Double? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(CaseMetadata.fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let meta = try? decoder.decode(CaseMetadata.self, from: data) else { return nil }
        return meta.inletVelocity > 0 ? meta.inletVelocity : nil
    }

    static func loadCaseMetadata(casePath: String) -> CaseMetadata? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(CaseMetadata.fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CaseMetadata.self, from: data)
    }

    /// Dominant freestream axis from velocity samples around the body.
    static func inferredFlowDirection(
        field: VTKVolumeVelocityField,
        body: (min: SIMD3<Double>, max: SIMD3<Double>)
    ) -> CFDFlowDirection? {
        let minB = SIMD3<Float>(Float(body.min.x), Float(body.min.y), Float(body.min.z))
        let maxB = SIMD3<Float>(Float(body.max.x), Float(body.max.y), Float(body.max.z))
        let half = 0.5 * (maxB - minB)
        let pad = half * 0.35
        let outerMin = minB - pad
        let outerMax = maxB + pad

        var sum = SIMD3<Float>.zero
        var weight: Float = 0
        for (i, p) in field.points.enumerated() where i < field.velocities.count {
            // Freestream band: outside the body AABB, inside a padded shell.
            let insideBody =
                p.x >= minB.x && p.x <= maxB.x
                && p.y >= minB.y && p.y <= maxB.y
                && p.z >= minB.z && p.z <= maxB.z
            let inShell =
                p.x >= outerMin.x && p.x <= outerMax.x
                && p.y >= outerMin.y && p.y <= outerMax.y
                && p.z >= outerMin.z && p.z <= outerMax.z
            guard inShell, !insideBody else { continue }
            let v = field.velocities[i]
            let speed = simd_length(v)
            guard speed.isFinite, speed > 1e-4 else { continue }
            sum += v
            weight += 1
        }
        guard weight > 20 else { return nil }
        let avg = sum / weight
        let ax = abs(avg.x), ay = abs(avg.y), az = abs(avg.z)
        if ax >= ay && ax >= az {
            return avg.x >= 0 ? .plusX : .minusX
        }
        if ay >= ax && ay >= az {
            return avg.y >= 0 ? .plusY : .minusY
        }
        return avg.z >= 0 ? .plusZ : .minusZ
    }

    /// If velocity at the candidate rake points away from the body, flip upstream.
    static func ensureUpstream(
        flow: CFDFlowDirection,
        field: VTKVolumeVelocityField,
        body: (min: SIMD3<Double>, max: SIMD3<Double>)
    ) -> CFDFlowDirection {
        let seg = verticalSeedThroughBody(body: body, flow: flow, count: 3)
        let mid = SIMD3<Float>(
            Float(0.5 * (seg.start.x + seg.end.x)),
            Float(0.5 * (seg.start.y + seg.end.y)),
            Float(0.5 * (seg.start.z + seg.end.z))
        )
        let bodyCenter = SIMD3<Float>(
            Float(0.5 * (body.min.x + body.max.x)),
            Float(0.5 * (body.min.y + body.max.y)),
            Float(0.5 * (body.min.z + body.max.z))
        )
        let intoBody = bodyCenter - mid
        guard let nearest = nearestVelocity(field: field, at: mid) else { return flow }
        // Want flow to carry fluid toward/through the body.
        if simd_dot(nearest, intoBody) < 0 {
            return flow.reversed
        }
        return flow
    }

    private static func nearestVelocity(field: VTKVolumeVelocityField, at point: SIMD3<Float>) -> SIMD3<Float>? {
        // Bound the scan — full volume VTKs are large.
        let maxR2: Float = 0.08 * 0.08
        var best: SIMD3<Float>?
        var bestDist = Float.greatestFiniteMagnitude
        for (i, p) in field.points.enumerated() where i < field.velocities.count {
            let d = simd_length_squared(p - point)
            guard d <= maxR2, d < bestDist else { continue }
            bestDist = d
            best = field.velocities[i]
        }
        return best
    }

    /// Vertical seed rake through the body, one characteristic length upstream.
    /// `rakeLateralShift`: sideways offset as a fraction of body half-width (−1…1),
    /// perpendicular to the flow in the horizontal plane.
    static func verticalSeedThroughBody(
        body: (min: SIMD3<Double>, max: SIMD3<Double>),
        flow: CFDFlowDirection,
        count: Int = 48,
        rakeLateralShift: Double = 0,
        rakeShiftBodyLengths: Double = 0 // deprecated alias kept for call sites
    ) -> (start: SIMD3<Double>, end: SIMD3<Double>, count: Int) {
        let cx = 0.5 * (body.min.x + body.max.x)
        let cy = 0.5 * (body.min.y + body.max.y)
        let cz = 0.5 * (body.min.z + body.max.z)
        let dx = max(body.max.x - body.min.x, 1e-4)
        let dy = max(body.max.y - body.min.y, 1e-4)
        let dz = max(body.max.z - body.min.z, 1e-4)
        let rakeHalfHeight = 0.75 * dz
        let z0 = cz - rakeHalfHeight
        let z1 = cz + rakeHalfHeight
        let lateral = min(1, max(-1, rakeLateralShift != 0 ? rakeLateralShift : rakeShiftBodyLengths))
        let upstream = 1.0

        switch flow {
        case .plusX:
            let x = body.min.x - upstream * dx
            let y = cy + lateral * 0.5 * dy
            return (SIMD3(x, y, z0), SIMD3(x, y, z1), count)
        case .minusX:
            let x = body.max.x + upstream * dx
            let y = cy + lateral * 0.5 * dy
            return (SIMD3(x, y, z0), SIMD3(x, y, z1), count)
        case .plusY:
            let y = body.min.y - upstream * dy
            let x = cx + lateral * 0.5 * dx
            return (SIMD3(x, y, z0), SIMD3(x, y, z1), count)
        case .minusY:
            let y = body.max.y + upstream * dy
            let x = cx + lateral * 0.5 * dx
            return (SIMD3(x, y, z0), SIMD3(x, y, z1), count)
        case .plusZ:
            let z = body.min.z - upstream * dz
            let x0 = cx - 0.75 * dx + lateral * 0.5 * dx
            let x1 = cx + 0.75 * dx + lateral * 0.5 * dx
            return (SIMD3(x0, cy, z), SIMD3(x1, cy, z), count)
        case .minusZ:
            let z = body.max.z + upstream * dz
            let x0 = cx - 0.75 * dx + lateral * 0.5 * dx
            let x1 = cx + 0.75 * dx + lateral * 0.5 * dx
            return (SIMD3(x0, cy, z), SIMD3(x1, cy, z), count)
        }
    }

    /// Vertical seed line upstream of the body (single rake column).
    /// `lateralCount` > 1 is kept for tests / experimental multi-rakes but defaults to a line.
    static func seedPlaneThroughBody(
        body: (min: SIMD3<Double>, max: SIMD3<Double>),
        flow: CFDFlowDirection,
        lateralCount: Int = 1,
        verticalCount: Int = 36,
        rakeLateralShift: Double = 0
    ) -> [SIMD3<Float>] {
        let cx = 0.5 * (body.min.x + body.max.x)
        let cy = 0.5 * (body.min.y + body.max.y)
        let cz = 0.5 * (body.min.z + body.max.z)
        let dx = max(body.max.x - body.min.x, 1e-4)
        let dy = max(body.max.y - body.min.y, 1e-4)
        let dz = max(body.max.z - body.min.z, 1e-4)
        let lateral = min(1, max(-1, rakeLateralShift))
        let upstream = 0.55
        let nL = max(1, lateralCount)
        let nV = max(4, verticalCount)
        // Near-zero lateral span → a vertical line; multi-rake only if lateralCount > 1.
        let halfSpan = nL == 1 ? 0.0 : 0.04
        let halfH = 0.82 * dz

        var seeds: [SIMD3<Float>] = []
        seeds.reserveCapacity(nL * nV)

        func appendPlane(origin: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>) {
            for j in 0..<nL {
                let tj = nL == 1 ? 0.5 : Double(j) / Double(nL - 1)
                for i in 0..<nV {
                    let ti = nV == 1 ? 0.5 : Double(i) / Double(nV - 1)
                    let p = origin + u * (tj - 0.5) + v * (ti - 0.5)
                    seeds.append(SIMD3(Float(p.x), Float(p.y), Float(p.z)))
                }
            }
        }

        switch flow {
        case .plusX:
            let x = body.min.x - upstream * dx
            let y0 = cy + lateral * 0.5 * dy
            appendPlane(
                origin: SIMD3(x, y0, cz),
                u: SIMD3(0, dy * 2 * halfSpan, 0),
                v: SIMD3(0, 0, 2 * halfH)
            )
        case .minusX:
            let x = body.max.x + upstream * dx
            let y0 = cy + lateral * 0.5 * dy
            appendPlane(
                origin: SIMD3(x, y0, cz),
                u: SIMD3(0, dy * 2 * halfSpan, 0),
                v: SIMD3(0, 0, 2 * halfH)
            )
        case .plusY:
            let y = body.min.y - upstream * dy
            let x0 = cx + lateral * 0.5 * dx
            appendPlane(
                origin: SIMD3(x0, y, cz),
                u: SIMD3(dx * 2 * halfSpan, 0, 0),
                v: SIMD3(0, 0, 2 * halfH)
            )
        case .minusY:
            let y = body.max.y + upstream * dy
            let x0 = cx + lateral * 0.5 * dx
            appendPlane(
                origin: SIMD3(x0, y, cz),
                u: SIMD3(dx * 2 * halfSpan, 0, 0),
                v: SIMD3(0, 0, 2 * halfH)
            )
        case .plusZ:
            let z = body.min.z - upstream * dz
            let x0 = cx + lateral * 0.5 * dx
            appendPlane(
                origin: SIMD3(x0, cy, z),
                u: SIMD3(dx * 2 * halfSpan, 0, 0),
                v: SIMD3(0, dy * 2 * halfSpan, 0)
            )
        case .minusZ:
            let z = body.max.z + upstream * dz
            let x0 = cx + lateral * 0.5 * dx
            appendPlane(
                origin: SIMD3(x0, cy, z),
                u: SIMD3(dx * 2 * halfSpan, 0, 0),
                v: SIMD3(0, dy * 2 * halfSpan, 0)
            )
        }
        return seeds
    }

    /// Circular seed disk upstream of the body for local probe inspection.
    /// `radiusFraction` is relative to the largest body extent (typical 0.03…0.45).
    static func seedProbeDisk(
        body: (min: SIMD3<Double>, max: SIMD3<Double>),
        flow: CFDFlowDirection,
        lateralShift: Double = 0,
        verticalShift: Double = 0,
        radiusFraction: Double = 0.10,
        ringCount: Int = 3,
        pointsPerRing: Int = 8
    ) -> [SIMD3<Float>] {
        let cx = 0.5 * (body.min.x + body.max.x)
        let cy = 0.5 * (body.min.y + body.max.y)
        let cz = 0.5 * (body.min.z + body.max.z)
        let dx = max(body.max.x - body.min.x, 1e-4)
        let dy = max(body.max.y - body.min.y, 1e-4)
        let dz = max(body.max.z - body.min.z, 1e-4)
        let lateral = min(1, max(-1, lateralShift))
        let vertical = min(1, max(-1, verticalShift))
        let upstream = 0.45
        let radius = min(0.45, max(0.03, radiusFraction)) * max(dx, dy, dz)

        let center: SIMD3<Double>
        let uAxis: SIMD3<Double>
        let vAxis: SIMD3<Double>
        switch flow {
        case .plusX:
            center = SIMD3(
                body.min.x - upstream * dx,
                cy + lateral * 0.5 * dy,
                cz + vertical * 0.5 * dz
            )
            uAxis = SIMD3(0, 1, 0)
            vAxis = SIMD3(0, 0, 1)
        case .minusX:
            center = SIMD3(
                body.max.x + upstream * dx,
                cy + lateral * 0.5 * dy,
                cz + vertical * 0.5 * dz
            )
            uAxis = SIMD3(0, 1, 0)
            vAxis = SIMD3(0, 0, 1)
        case .plusY:
            center = SIMD3(
                cx + lateral * 0.5 * dx,
                body.min.y - upstream * dy,
                cz + vertical * 0.5 * dz
            )
            uAxis = SIMD3(1, 0, 0)
            vAxis = SIMD3(0, 0, 1)
        case .minusY:
            center = SIMD3(
                cx + lateral * 0.5 * dx,
                body.max.y + upstream * dy,
                cz + vertical * 0.5 * dz
            )
            uAxis = SIMD3(1, 0, 0)
            vAxis = SIMD3(0, 0, 1)
        case .plusZ:
            center = SIMD3(
                cx + lateral * 0.5 * dx,
                cy + vertical * 0.5 * dy,
                body.min.z - upstream * dz
            )
            uAxis = SIMD3(1, 0, 0)
            vAxis = SIMD3(0, 1, 0)
        case .minusZ:
            center = SIMD3(
                cx + lateral * 0.5 * dx,
                cy + vertical * 0.5 * dy,
                body.max.z + upstream * dz
            )
            uAxis = SIMD3(1, 0, 0)
            vAxis = SIMD3(0, 1, 0)
        }

        var seeds: [SIMD3<Float>] = [
            SIMD3(Float(center.x), Float(center.y), Float(center.z))
        ]
        let rings = max(1, ringCount)
        let perRing = max(4, pointsPerRing)
        for ring in 1...rings {
            let r = radius * Double(ring) / Double(rings)
            for k in 0..<perRing {
                let angle = 2 * Double.pi * Double(k) / Double(perRing)
                let p = center + uAxis * (r * cos(angle)) + vAxis * (r * sin(angle))
                seeds.append(SIMD3(Float(p.x), Float(p.y), Float(p.z)))
            }
        }
        return seeds
    }

    /// Side-view midplane contour: \(C_{pt}\) (or |U| fallback) with solid body silhouette.
    static func buildMidplaneContour(
        casePath: String,
        analysis: CFDAnalysisSettings,
        bodyBoundsMetres: (min: SIMD3<Double>, max: SIMD3<Double>)? = nil,
        resolution: Int = 128
    ) throws -> ResultsMeshData {
        guard let volumeURL = findVolumeVTK(in: casePath) else {
            throw OpenFOAMStreamlinesError.noVolumeVTK
        }
        let field = try VTKLegacyUnstructuredGridReader().readVelocityField(from: volumeURL)
        let working = subsampledVelocityField(field, maxPoints: 220_000)
        let body = resolveBodyBoundsMetres(
            explicit: bodyBoundsMetres,
            volumeField: working,
            casePath: casePath,
            preferSurfaceOverExplicit: true
        )
        let flow = resolveFlowDirection(
            analysis: analysis,
            casePath: casePath,
            field: working,
            body: body
        )

        let cx = 0.5 * (body.min.x + body.max.x)
        let cy = 0.5 * (body.min.y + body.max.y)
        let cz = 0.5 * (body.min.z + body.max.z)
        let dx = max(body.max.x - body.min.x, 1e-4)
        let dy = max(body.max.y - body.min.y, 1e-4)
        let dz = max(body.max.z - body.min.z, 1e-4)
        // Pad so wake / approach remain visible.
        let padU: Double = 0.55
        let padV: Double = 0.35

        let origin: SIMD3<Double>
        let uAxis: SIMD3<Double>
        let vAxis: SIMD3<Double>
        let uLen: Double
        let vLen: Double
        switch flow {
        case .plusX, .minusX:
            uLen = dx * (1 + 2 * padU)
            vLen = dz * (1 + 2 * padV)
            origin = SIMD3(cx - 0.5 * uLen, cy, cz - 0.5 * vLen)
            uAxis = SIMD3(uLen, 0, 0)
            vAxis = SIMD3(0, 0, vLen)
        case .plusY, .minusY:
            uLen = dy * (1 + 2 * padU)
            vLen = dz * (1 + 2 * padV)
            origin = SIMD3(cx, cy - 0.5 * uLen, cz - 0.5 * vLen)
            uAxis = SIMD3(0, uLen, 0)
            vAxis = SIMD3(0, 0, vLen)
        case .plusZ, .minusZ:
            uLen = dx * (1 + 2 * padU)
            vLen = dy * (1 + 2 * padV)
            origin = SIMD3(cx - 0.5 * uLen, cy - 0.5 * vLen, cz)
            uAxis = SIMD3(uLen, 0, 0)
            vAxis = SIMD3(0, vLen, 0)
        }

        let nu = max(24, resolution)
        let nv = max(16, Int((Double(resolution) * vLen / max(uLen, 1e-6)).rounded()))
        let lookup = VelocitySpatialLookup(field: working, cellSize: Float(max(dx, dy, dz) * 0.04))

        // Solid silhouette from surface VTK (fill interior so the cut looks like a body, not a shell).
        var occupancy: CFDBodyOccupancy?
        if let surface = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: casePath),
           let poly = try? VTKLegacyPolyDataReader().read(from: surface) {
            let surfacePoints = subsampledPoints(poly.points, maxCount: 180_000)
            occupancy = CFDBodyOccupancy.fromSurfacePoints(
                surfacePoints,
                maxCellsPerAxis: 160,
                fillInterior: true,
                shellRadius: 1
            )
        }

        let uInf = max(analysis.inletVelocity, 1e-3)
        let hasPressure = working.pressures != nil
        var vertices: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var solidMask: [Bool] = []
        vertices.reserveCapacity(nu * nv)
        scalars.reserveCapacity(nu * nv)
        solidMask.reserveCapacity(nu * nv)

        for j in 0..<nv {
            let tj = nv == 1 ? 0.5 : Double(j) / Double(nv - 1)
            for i in 0..<nu {
                let ti = nu == 1 ? 0.5 : Double(i) / Double(nu - 1)
                let p = origin + uAxis * ti + vAxis * tj
                let pf = SIMD3(Float(p.x), Float(p.y), Float(p.z))
                let inside = occupancy?.contains(pf) == true
                let sample = lookup.nearestSample(at: pf)
                let speed = sample.map { simd_length($0.velocity) } ?? Float(uInf)
                // Stagnation inside the body AABB catches occupancy holes on coarse voxels.
                let inBodyAABB =
                    Double(pf.x) >= body.min.x - 0.02 * dx && Double(pf.x) <= body.max.x + 0.02 * dx
                    && Double(pf.y) >= body.min.y - 0.02 * dy && Double(pf.y) <= body.max.y + 0.02 * dy
                    && Double(pf.z) >= body.min.z - 0.02 * dz && Double(pf.z) <= body.max.z + 0.02 * dz
                let solid = inside || (inBodyAABB && speed < Float(0.06 * uInf))
                solidMask.append(solid)
                vertices.append(pf)
                if solid {
                    scalars.append(0)
                    continue
                }
                if let sample {
                    if hasPressure, let pKin = sample.pressure {
                        scalars.append(
                            CFDPressureCoefficient.totalPressureCoefficient(
                                kinematicPressure: pKin,
                                speed: speed,
                                inletVelocity: uInf
                            )
                        )
                    } else {
                        scalars.append(speed)
                    }
                } else if hasPressure {
                    scalars.append(1) // freestream Cpt ≈ 1
                } else {
                    scalars.append(Float(uInf))
                }
            }
        }

        var indices: [UInt32] = []
        indices.reserveCapacity((nu - 1) * (nv - 1) * 6)
        for j in 0..<(nv - 1) {
            for i in 0..<(nu - 1) {
                let i0 = UInt32(j * nu + i)
                let i1 = i0 + 1
                let i2 = i0 + UInt32(nu)
                let i3 = i2 + 1
                indices.append(contentsOf: [i0, i1, i2, i1, i3, i2])
            }
        }

        var fluidMin = Float.greatestFiniteMagnitude
        var fluidMax = -Float.greatestFiniteMagnitude
        for (idx, value) in scalars.enumerated() where !solidMask[idx] {
            fluidMin = min(fluidMin, value)
            fluidMax = max(fluidMax, value)
        }
        if !fluidMin.isFinite {
            fluidMin = 0
            fluidMax = 1
        }

        if hasPressure {
            let half = CFDPressureCoefficient.divergingHalfRange(min: fluidMin, max: fluidMax)
            return ResultsMeshData(
                vertices: vertices,
                displacements: nil,
                scalars: scalars,
                indices: indices,
                scalarLabel: "Cpt",
                scalarUnit: "—",
                minScalar: -half,
                maxScalar: half,
                colormapStyle: .diverging,
                streamlines: nil,
                claySurface: false,
                solidVertexMask: solidMask
            )
        }

        return ResultsMeshData(
            vertices: vertices,
            displacements: nil,
            scalars: scalars,
            indices: indices,
            scalarLabel: "|U|",
            scalarUnit: "m/s",
            minScalar: fluidMin,
            maxScalar: max(fluidMax, fluidMin + 1e-6),
            colormapStyle: .sequential,
            streamlines: nil,
            claySurface: false,
            solidVertexMask: solidMask
        )
    }
}

/// Coarse voxel hash for midplane sampling (nearest velocity / pressure).
private struct VelocitySpatialLookup {
    struct Sample {
        var velocity: SIMD3<Float>
        var pressure: Float?
    }

    private let points: [SIMD3<Float>]
    private let velocities: [SIMD3<Float>]
    private let pressures: [Float]?
    private let cellSize: Float
    private let origin: SIMD3<Float>
    private var bins: [Int: [Int]] = [:]

    init(field: VTKVolumeVelocityField, cellSize: Float) {
        self.points = field.points
        self.velocities = field.velocities
        self.pressures = field.pressures
        self.cellSize = max(cellSize, 1e-4)
        let bb = field.boundingBox
        self.origin = bb.min
        for (idx, p) in field.points.enumerated() where idx < field.velocities.count {
            let key = binKey(p)
            bins[key, default: []].append(idx)
        }
    }

    func nearestVelocity(at point: SIMD3<Float>) -> SIMD3<Float>? {
        nearestSample(at: point)?.velocity
    }

    func nearestSample(at point: SIMD3<Float>) -> Sample? {
        let base = binCoord(point)
        var bestD2 = Float.greatestFiniteMagnitude
        var bestIdx: Int?
        for dz in -1...1 {
            for dy in -1...1 {
                for dx in -1...1 {
                    let key = pack(base.0 + dx, base.1 + dy, base.2 + dz)
                    guard let ids = bins[key] else { continue }
                    for id in ids {
                        let d2 = simd_length_squared(points[id] - point)
                        if d2 < bestD2 {
                            bestD2 = d2
                            bestIdx = id
                        }
                    }
                }
            }
        }
        if bestIdx == nil {
            for dz in -2...2 {
                for dy in -2...2 {
                    for dx in -2...2 where abs(dx) > 1 || abs(dy) > 1 || abs(dz) > 1 {
                        let key = pack(base.0 + dx, base.1 + dy, base.2 + dz)
                        guard let ids = bins[key] else { continue }
                        for id in ids {
                            let d2 = simd_length_squared(points[id] - point)
                            if d2 < bestD2 {
                                bestD2 = d2
                                bestIdx = id
                            }
                        }
                    }
                }
            }
        }
        guard let idx = bestIdx else { return nil }
        let p: Float? = {
            guard let pressures, idx < pressures.count else { return nil }
            return pressures[idx]
        }()
        return Sample(velocity: velocities[idx], pressure: p)
    }

    private func binKey(_ p: SIMD3<Float>) -> Int {
        let c = binCoord(p)
        return pack(c.0, c.1, c.2)
    }

    private func binCoord(_ p: SIMD3<Float>) -> (Int, Int, Int) {
        (
            Int(floor((p.x - origin.x) / cellSize)),
            Int(floor((p.y - origin.y) / cellSize)),
            Int(floor((p.z - origin.z) / cellSize))
        )
    }

    private func pack(_ x: Int, _ y: Int, _ z: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(x)
        hasher.combine(y)
        hasher.combine(z)
        return hasher.finalize()
    }
}
