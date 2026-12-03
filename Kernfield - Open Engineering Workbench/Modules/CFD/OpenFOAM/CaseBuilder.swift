//
//  CaseBuilder.swift
//  Kernfield - Open Engineering Workbench
//
//  Created for the Kernfield project.
//

import Foundation
import simd

final class CaseBuilder {

    func createCase(
        caseName: String,
        macOpenFOAMPath: String,
        stlPath: String,
        settings: SimulationSettings,
        domain: ComputationalDomain? = nil,
        boundingBox: STLBoundingBox? = nil,
        masterSTEPPath: String? = nil
    ) throws -> URL {

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: stlPath) else { throw CocoaError(.fileReadNoSuchFile) }
        guard let turbulence = CFDTurbulenceModel(rawValue: settings.turbulenceModel) else {
            throw NSError(domain: "CaseBuilder", code: 4, userInfo: [
                NSLocalizedDescriptionKey: L("Unsupported turbulence model: \(settings.turbulenceModel).")
            ])
        }
        guard CFDSolverType(rawValue: settings.solver.rawValue)?.supports(turbulence) == true else {
            throw NSError(domain: "CaseBuilder", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L("icoFoam requires the Laminar turbulence setting.")
            ])
        }
        guard settings.fluidDensity.isFinite, settings.fluidDensity > 0,
              settings.dynamicViscosity.isFinite, settings.dynamicViscosity > 0,
              settings.inletVelocity.isFinite, settings.inletVelocity > 0,
              settings.characteristicLength.isFinite, settings.characteristicLength > 0 else {
            throw NSError(domain: "CaseBuilder", code: 5, userInfo: [
                NSLocalizedDescriptionKey: L("Flow properties must be finite positive numbers.")
            ])
        }
        guard settings.sideBoundaries.values.allSatisfy({ boundary in
            boundary.kind != .movingWall ||
                [boundary.velocityX, boundary.velocityY, boundary.velocityZ].allSatisfy(\.isFinite)
        }) else {
            throw NSError(domain: "CaseBuilder", code: 3, userInfo: [
                NSLocalizedDescriptionKey: L("Moving-wall velocities must be finite numbers.")
            ])
        }
        if settings.meshTopology != .cartesian {
            guard let domain, let boundingBox else {
                throw NSError(domain: "CaseBuilder", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: L("The \(settings.meshTopology.title) topology needs the geometry bounds and the computational domain.")
                ])
            }
            let check = CFDMeshTopologyBuilder.check(topologyInput(settings: settings, domain: domain, body: boundingBox))
            guard check.isValid else {
                throw NSError(domain: "CaseBuilder", code: 7, userInfo: [
                    NSLocalizedDescriptionKey: check.errors.joined(separator: " ")
                ])
            }
        }
        let caseURL = try CaseDirectoryAllocator.create(in: URL(fileURLWithPath: macOpenFOAMPath), name: caseName)
        let safeCaseName = caseURL.lastPathComponent

        let zeroFolder = caseURL.appendingPathComponent("0")
        let constantFolder = caseURL.appendingPathComponent("constant")
        let triSurfaceFolder = constantFolder.appendingPathComponent("triSurface")
        let systemFolder = caseURL.appendingPathComponent("system")

        try fileManager.createDirectory(
            at: zeroFolder,
            withIntermediateDirectories: true
        )

        try fileManager.createDirectory(
            at: triSurfaceFolder,
            withIntermediateDirectories: true
        )

        try fileManager.createDirectory(
            at: systemFolder,
            withIntermediateDirectories: true
        )

        let sourceSTL = URL(fileURLWithPath: stlPath)

        let converter = STLConverter()
        let convertedSTL = try converter.writeOpenFOAMCompatibleASCIISTL(
            sourceURL: sourceSTL,
            destinationFolder: triSurfaceFolder
        )
        try checkAndRepairBodySTL(convertedSTL, caseURL: caseURL, masterSTEP: masterSTEPPath.map(URL.init(fileURLWithPath:)))

        // A body standing exactly on the ground shares its bottom face with the
        // domain floor; snappyHexMesh then builds sliver cells there and the
        // solve diverges. Raise the floor slightly so the body stands in it.
        var domain = domain
        if let current = domain, groundPatchName(for: settings) != nil,
           let body = try? STLAnalyzer().analyzeSTL(at: convertedSTL.path),
           let contact = Self.groundContactDomain(current, bodyMinZ: body.minZ, bodyHeight: body.height, cellSize: settings.cellSize) {
            domain = contact.domain
            let note = L("Ground contact: the floor was raised by \(String(format: "%.3g", contact.depth)) mm so the body stands slightly in the ground. A face lying exactly on the floor cannot be meshed cleanly.")
            let logURL = caseURL.appendingPathComponent(Self.geometryCheckFileName)
            let previous = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            try? (previous.isEmpty ? note : previous + "\n" + note).write(to: logURL, atomically: true, encoding: .utf8)
        }

        try writeTemplateFiles(
            to: caseURL,
            caseName: safeCaseName,
            stlPath: stlPath,
            stlFileName: convertedSTL.lastPathComponent,
            settings: settings,
            domain: domain,
            boundingBox: boundingBox
        )

        return caseURL
    }

    static let geometryCheckFileName = "log.kernfieldGeometryCheck"

    /// Floor raised into the body when it rests exactly on the ground:
    /// one finest surface cell (level 4), at most 2 % of the body height.
    static func groundContactDomain(
        _ domain: ComputationalDomain, bodyMinZ: Double, bodyHeight: Double, cellSize: Double
    ) -> (domain: ComputationalDomain, depth: Double)? {
        guard abs(domain.minZ - bodyMinZ) <= 1e-6 * max(1, abs(bodyMinZ)), bodyHeight > 0 else { return nil }
        let depth = min(max(cellSize, 0.001) / 16, 0.02 * bodyHeight)
        guard depth > 0, domain.minZ + depth < domain.maxZ else { return nil }
        var raised = domain
        raised.minZ += depth
        return (raised, depth)
    }

    /// Zero-thickness leftovers (e.g. a revolve's profile face) are removed
    /// only when the body is provably closed afterwards; the outcome is kept
    /// in the case so the UI and failure messages can show it.
    ///
    /// A body that is not closed is made watertight with as little change as
    /// possible, in this order:
    /// 1. With a STEP master: all solids are fused (Boolean union in
    ///    OpenCASCADE) and re-tessellated. Exact geometry, no deviation; removes
    ///    the internal faces where bodies touch or overlap.
    /// 2. Remaining holes at open edges are closed (fan per boundary loop).
    /// 3. Zero-thickness sheets are removed.
    private func checkAndRepairBodySTL(_ stlURL: URL, caseURL: URL, masterSTEP: URL? = nil) throws {
        var triangles = try STLIntegrity.readASCII(stlURL)
        guard !triangles.isEmpty else { return }
        let name = stlURL.deletingPathExtension().lastPathComponent
        let original = STLIntegrity.check(triangles)
        var notes: [String] = []
        var changed = false

        if !original.isWatertight, let masterSTEP, FileManager.default.fileExists(atPath: masterSTEP.path) {
            do {
                if let fused = try Self.fusedTessellation(of: masterSTEP, matching: triangles) {
                    let fusedReport = STLIntegrity.check(fused.triangles)
                    let before = original.openEdges + original.nonManifoldEdges
                    let after = fusedReport.openEdges + fusedReport.nonManifoldEdges
                    if after < before {
                        triangles = fused.triangles
                        changed = true
                        notes.append(L("Bodies fused from the STEP master (solids: \(fused.volumesBefore) → \(fused.volumesAfter)): exact geometry, no deviation; problem edges: \(before) → \(after)."))
                    }
                }
            } catch {
                notes.append(L("Fusing the STEP bodies failed (\(error.localizedDescription)); repairing the mesh instead."))
            }
        }

        let afterFuse = STLIntegrity.check(triangles)
        if afterFuse.openEdges > 0 {
            let filled = STLIntegrity.fillingHoles(triangles)
            if filled.filledHoles > 0 {
                triangles = filled.triangles
                changed = true
                notes.append(L("Holes closed: \(filled.filledHoles) (largest \(filled.largestHoleEdges) edges); filled area \(String(format: "%.3f", filled.filledAreaFraction * 100)) % of the surface."))
            }
        }

        let repaired = STLIntegrity.repairingSheets(triangles)
        if repaired.report.removedSheetTriangles > 0 { changed = true }
        if changed {
            try STLIntegrity.writeASCII(repaired.triangles, name: name, to: stlURL)
        }
        let summary = (notes + [repaired.report.summary]).joined(separator: "\n")
        try summary.write(
            to: caseURL.appendingPathComponent(Self.geometryCheckFileName),
            atomically: true,
            encoding: .utf8
        )
    }

    /// Fused, re-tessellated STEP in the units of the work mesh, at a similar
    /// resolution. nil without Gmsh.
    static func fusedTessellation(of step: URL, matching work: [STLIntegrity.Triangle])
        throws -> (triangles: [STLIntegrity.Triangle], volumesBefore: Int, volumesAfter: Int)? {
        guard !work.isEmpty else { return nil }
        let box = try GmshSTEPConverter.boundingBox(masterURL: step)
        let stepDiagonal = simd_length(box.max - box.min)
        var low = work[0].0, high = work[0].0
        var edgeSum = 0.0
        for (a, b, c) in work {
            low = simd_min(low, simd_min(a, simd_min(b, c)))
            high = simd_max(high, simd_max(a, simd_max(b, c)))
            edgeSum += simd_length(b - a) + simd_length(c - b) + simd_length(a - c)
        }
        let workDiagonal = simd_length(high - low)
        guard stepDiagonal > 0, workDiagonal > 0 else { return nil }
        let scale = workDiagonal / stepDiagonal
        let meanEdge = edgeSum / Double(work.count * 3)
        let options = STEPTessellationOptions(
            unitScale: scale,
            characteristicLengthMaxMillimetres: max(meanEdge * 2, workDiagonal / 4000),
            meshSizeFactor: 1,
            minimumElementsPerTwoPi: 24,
            fuseBodies: true
        )
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-fused-\(UUID().uuidString).stl")
        defer { try? FileManager.default.removeItem(at: output) }
        try GmshSTEPConverter.tessellate(masterURL: step, outputSTL: output, options: options)
        let ascii = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-fused-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ascii, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ascii) }
        let converted = try STLConverter().writeOpenFOAMCompatibleASCIISTL(sourceURL: output, destinationFolder: ascii)
        let triangles = try STLIntegrity.readASCII(converted)
        let counts = GmshSTEPConverter.fusedVolumeCounts(fromLog: GmshSTEPConverter.lastLog) ?? (0, 0)
        return (triangles, counts.before, counts.after)
    }

    /// Rewrites `system/snappyHexMeshDict` for an existing case (layers / refinement upgrades).
    func refreshSnappyHexMeshDict(
        casePath: String,
        settings: SimulationSettings,
        domain: ComputationalDomain?
    ) throws {
        let caseURL = URL(fileURLWithPath: casePath)
        let triSurface = caseURL
            .appendingPathComponent("constant")
            .appendingPathComponent("triSurface")
        let stlName = try Self.preferredSTLFileName(in: triSurface)
        let snappyURL = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("snappyHexMeshDict")
        try snappyHexMeshDictText(
            stlFileName: stlName,
            settings: settings,
            domain: domain
        ).write(to: snappyURL, atomically: true, encoding: .utf8)
    }

    private static func preferredSTLFileName(in triSurfaceFolder: URL) throws -> String {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: triSurfaceFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let stls = items.filter { $0.pathExtension.lowercased() == "stl" }
        guard let preferred = stls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first else {
            throw NSError(
                domain: "CaseBuilder",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: L("No STL found in constant/triSurface for snappy refresh.")]
            )
        }
        return preferred.lastPathComponent
    }

    private func writeTemplateFiles(
        to caseURL: URL,
        caseName: String,
        stlPath: String,
        stlFileName: String,
        settings: SimulationSettings,
        domain: ComputationalDomain?,
        boundingBox: STLBoundingBox?
    ) throws {

        let foamFile = caseURL.appendingPathComponent(ParaViewHelper.foamFileName(for: caseName))

        let controlDict = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("controlDict")

        let blockMeshDict = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("blockMeshDict")

        let snappyHexMeshDict = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("snappyHexMeshDict")

        let meshQualityDict = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("meshQualityDict")

        let fvSchemes = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("fvSchemes")

        let fvSolution = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("fvSolution")

        let surfaceFeaturesDict = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("surfaceFeaturesDict")

        let transportProperties = caseURL
            .appendingPathComponent("constant")
            .appendingPathComponent("transportProperties")

        let turbulenceProperties = caseURL
            .appendingPathComponent("constant")
            .appendingPathComponent("turbulenceProperties")

        let uFile = caseURL
            .appendingPathComponent("0")
            .appendingPathComponent("U")

        let pFile = caseURL
            .appendingPathComponent("0")
            .appendingPathComponent("p")

        let kFile = caseURL
            .appendingPathComponent("0")
            .appendingPathComponent("k")

        let omegaFile = caseURL
            .appendingPathComponent("0")
            .appendingPathComponent("omega")

        let nutFile = caseURL
            .appendingPathComponent("0")
            .appendingPathComponent("nut")

        try "".write(to: foamFile, atomically: true, encoding: .utf8)

        try controlDictText(
            for: settings,
            boundingBox: boundingBox
        ).write(
            to: controlDict,
            atomically: true,
            encoding: .utf8
        )

        if let wallMask = vortexWallMaskDictText(for: settings) {
            try wallMask.write(
                to: caseURL.appendingPathComponent(OpenFOAMVortexPipeline.wallMaskDictPath),
                atomically: true,
                encoding: .utf8
            )
        }

        try blockMeshDictText(
            for: settings,
            domain: domain,
            boundingBox: boundingBox
        ).write(
            to: blockMeshDict,
            atomically: true,
            encoding: .utf8
        )

        try snappyHexMeshDictText(
            stlFileName: stlFileName,
            settings: settings,
            domain: domain
        ).write(
            to: snappyHexMeshDict,
            atomically: true,
            encoding: .utf8
        )

        try meshQualityDictText().write(
            to: meshQualityDict,
            atomically: true,
            encoding: .utf8
        )

        try fvSchemesText(for: settings).write(
            to: fvSchemes,
            atomically: true,
            encoding: .utf8
        )

        try fvSolutionText(for: settings).write(
            to: fvSolution,
            atomically: true,
            encoding: .utf8
        )

        try surfaceFeaturesDictText(
            stlFileName: stlFileName
        ).write(
            to: surfaceFeaturesDict,
            atomically: true,
            encoding: .utf8
        )

        try transportPropertiesText(for: settings).write(
            to: transportProperties,
            atomically: true,
            encoding: .utf8
        )

        try turbulencePropertiesText(for: settings).write(
            to: turbulenceProperties,
            atomically: true,
            encoding: .utf8
        )

        try uFileText(for: settings, boundingBox: boundingBox).write(
            to: uFile,
            atomically: true,
            encoding: .utf8
        )

        try pFileText(for: settings).write(
            to: pFile,
            atomically: true,
            encoding: .utf8
        )

        // Only write the fields solved or read by this turbulence model
        // (createCase has already rejected unknown models).
        let fields = (CFDTurbulenceModel(rawValue: settings.turbulenceModel) ?? .kOmegaSST).fieldNames
        if fields.contains("k") {
            try kFileText(for: settings).write(to: kFile, atomically: true, encoding: .utf8)
        }
        if fields.contains("omega") {
            try omegaFileText(for: settings).write(to: omegaFile, atomically: true, encoding: .utf8)
        }
        if fields.contains("nut") {
            try nutFileText(for: settings).write(to: nutFile, atomically: true, encoding: .utf8)
        }
        if fields.contains("epsilon") {
            try epsilonFileText(for: settings).write(
                to: caseURL.appendingPathComponent("0/epsilon"), atomically: true, encoding: .utf8)
        }
        if fields.contains("nuTilda") {
            try nuTildaFileText(for: settings).write(
                to: caseURL.appendingPathComponent("0/nuTilda"), atomically: true, encoding: .utf8)
        }

        let metadata = CaseMetadata.from(
            settings: settings,
            caseName: caseName,
            stlPath: stlPath
        )
        try metadata.save(to: caseURL)
    }

    private func controlDictText(
        for settings: SimulationSettings,
        boundingBox: STLBoundingBox?
    ) -> String {
        let referenceArea = settings.referenceArea(using: boundingBox)
        let forceDirections = forceCoefficientDirections(
            for: settings,
            boundingBox: boundingBox
        )

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      controlDict;
        }

        application     \(settings.solver.rawValue);

        startFrom       startTime;
        startTime       0;

        stopAt          endTime;
        endTime         \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.physicalEndTime));

        deltaT          \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.timeStepSeconds));
        \(timeSteppingText(for: settings))

        purgeWrite      0;

        writeFormat     binary;
        writePrecision  6;
        writeCompression off;

        timeFormat      general;
        timePrecision   6;

        runTimeModifiable true;

        functions
        {
            forceCoeffs1
            {
                type            forceCoeffs;
                libs            ("libforces.so");

                writeControl    timeStep;
                writeInterval   1;

                patches         (vehicle);

                rho             rhoInf;
                rhoInf          \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.fluidDensity));

                magUInf         \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(effectiveMagUInf(for: settings, boundingBox: boundingBox)));
                lRef            \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.characteristicLength));
                Aref            \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(referenceArea));

                liftDir         \(forceDirections.liftDir);
                dragDir         \(forceDirections.dragDir);
                pitchAxis       \(forceDirections.pitchAxis);
                CofR            (0 0 0);
            }
        \(vortexFrameFunctionsText(for: settings))
        }
        """
    }

    /// Transient runs write a small vortex iso-surface every few steps (instead of
    /// full fields) so the app can play the vortices over time. The interval is
    /// patched at run start to match the chosen step count.
    private func writesVortexFrames(_ settings: SimulationSettings) -> Bool {
        settings.solver.isTransient && settings.animationFrameCount > 0
    }

    /// topoSet dictionary for the far-from-wall zone the frame iso-surfaces are
    /// cut to; the solver run builds the zone right before the solve.
    /// Courant limit for transient runs. Δt is sized for the finest surface
    /// cells, but prism layers are 5–30× thinner; with a fixed Δt their Courant
    /// number starts at ~8 and PIMPLE diverges within a few steps (Test-18).
    /// OpenFOAM shrinks Δt to keep Co ≤ maxCo and never exceeds the planned Δt,
    /// so a run is never less stable than before; writes and frames follow
    /// the physical time of the planned steps.
    static let transientMaxCourant = 1.0

    private func timeSteppingText(for settings: SimulationSettings) -> String {
        guard settings.solver.isTransient else {
            return ["writeControl    timeStep;", "writeInterval   \(Int(settings.writeInterval));"].joined(separator: "\n")
        }
        let dt = OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.timeStepSeconds)
        let write = OpenFOAMNumberFormatting.formatOpenFOAMNumber(max(1, settings.writeInterval.rounded()) * settings.timeStepSeconds)
        return [
            "adjustTimeStep  yes;",
            "maxCo           \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(Self.transientMaxCourant));",
            "maxDeltaT       \(dt);",
            "",
            "writeControl    adjustableRunTime;",
            "writeInterval   \(write);",
        ].joined(separator: "\n")
    }

    private func vortexWallMaskDictText(for settings: SimulationSettings) -> String? {
        guard writesVortexFrames(settings) else { return nil }
        let distance = OpenFOAMVortexPipeline.wallMaskDistance(
            characteristicLengthMetres: settings.characteristicLength
        )
        return OpenFOAMVortexPipeline.wallMaskTopoSetDictText(distance: distance) + "\n"
    }

    private func vortexFrameFunctionsText(for settings: SimulationSettings) -> String {
        guard writesVortexFrames(settings) else { return "" }
        // Frames every `animationFrameInterval` planned steps of physical time
        // (the actual Δt adapts to the Courant limit).
        let interval = OpenFOAMNumberFormatting.formatOpenFOAMNumber(
            Double(max(1, settings.animationFrameInterval)) * settings.timeStepSeconds)
        let isoValue = OpenFOAMVortexPipeline.isoValue(
            threshold: .medium,
            inletVelocity: settings.inletVelocity,
            characteristicLengthMetres: settings.characteristicLength
        )
        return """

            \(OpenFOAMVortexPipeline.frameQFunctionName)
            {
                type            Q;
                libs            ("libfieldFunctionObjects.so");
                executeControl  adjustableRunTime;
                executeInterval \(interval);
                writeControl    writeTime;
            }

            \(OpenFOAMVortexPipeline.frameFunctionName)
            {
                type            surfaces;
                libs            ("libsampling.so");
                executeControl  adjustableRunTime;
                executeInterval \(interval);
                writeControl    adjustableRunTime;
                writeInterval   \(interval);
                surfaceFormat   vtk;
                interpolationScheme cellPoint;
                fields          (U);
                surfaces
                {
                    vortex
                    {
                        type        isoSurface;
                        isoField    Q;
                        isoValue    \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(isoValue));
                        interpolate true;
                        zone        \(OpenFOAMVortexPipeline.wallMaskZoneName);
                    }
                }
            }
        """
    }

    private func effectiveMagUInf(
        for settings: SimulationSettings,
        boundingBox: STLBoundingBox?
    ) -> Double {
        if let kurvenfahrt = settings.kurvenfahrtResult(using: boundingBox) {
            return kurvenfahrt.velocityMagnitude
        }

        return settings.inletVelocity
    }

    private struct ForceCoefficientDirections {
        let dragDir: String
        let liftDir: String
        let pitchAxis: String
    }

    private func forceCoefficientDirections(
        for settings: SimulationSettings,
        boundingBox: STLBoundingBox?
    ) -> ForceCoefficientDirections {
        if let kurvenfahrt = settings.kurvenfahrtResult(using: boundingBox) {
            return forceCoefficientDirections(forEffectiveFlow: kurvenfahrt.velocityComponents)
        }

        return forceCoefficientDirections(for: settings.flowDirection)
    }

    private func forceCoefficientDirections(
        forEffectiveFlow components: (x: Double, y: Double, z: Double)
    ) -> ForceCoefficientDirections {
        let drag = normalizedVector(components)
        let lift = verticalLiftDirection(forFlow: components)
        let pitch = crossProduct(lift, drag)

        return ForceCoefficientDirections(
            dragDir: vectorText(drag),
            liftDir: vectorText(lift),
            pitchAxis: vectorText(pitch)
        )
    }

    private func forceCoefficientDirections(
        for flowDirection: SimulationFlowDirection
    ) -> ForceCoefficientDirections {
        switch flowDirection {
        case .plusX:
            return ForceCoefficientDirections(
                dragDir: "(1 0 0)",
                liftDir: "(0 0 1)",
                pitchAxis: "(0 1 0)"
            )
        case .minusX:
            return ForceCoefficientDirections(
                dragDir: "(-1 0 0)",
                liftDir: "(0 0 1)",
                pitchAxis: "(0 1 0)"
            )
        case .plusY:
            return ForceCoefficientDirections(
                dragDir: "(0 1 0)",
                liftDir: "(0 0 1)",
                pitchAxis: "(1 0 0)"
            )
        case .minusY:
            return ForceCoefficientDirections(
                dragDir: "(0 -1 0)",
                liftDir: "(0 0 1)",
                pitchAxis: "(1 0 0)"
            )
        case .plusZ:
            return ForceCoefficientDirections(
                dragDir: "(0 0 1)",
                liftDir: "(0 1 0)",
                pitchAxis: "(1 0 0)"
            )
        case .minusZ:
            return ForceCoefficientDirections(
                dragDir: "(0 0 -1)",
                liftDir: "(0 1 0)",
                pitchAxis: "(1 0 0)"
            )
        }
    }

    private func normalizedVector(_ components: (x: Double, y: Double, z: Double)) -> (x: Double, y: Double, z: Double) {
        let magnitude = sqrt(
            components.x * components.x
                + components.y * components.y
                + components.z * components.z
        )

        guard magnitude > 0 else {
            return (1, 0, 0)
        }

        return (
            x: components.x / magnitude,
            y: components.y / magnitude,
            z: components.z / magnitude
        )
    }

    private func verticalLiftDirection(forFlow components: (x: Double, y: Double, z: Double)) -> (x: Double, y: Double, z: Double) {
        let horizontalMagnitude = sqrt(components.x * components.x + components.y * components.y)

        if horizontalMagnitude > 1e-9 {
            return (0, 0, 1)
        }

        switch settingsFlowAxis(for: components) {
        case .z:
            return (0, 1, 0)
        default:
            return (0, 0, 1)
        }
    }

    private enum FlowAxis {
        case x
        case y
        case z
    }

    private func settingsFlowAxis(for components: (x: Double, y: Double, z: Double)) -> FlowAxis {
        let absX = abs(components.x)
        let absY = abs(components.y)
        let absZ = abs(components.z)

        if absZ >= absX && absZ >= absY {
            return .z
        }

        if absY >= absX {
            return .y
        }

        return .x
    }

    private func crossProduct(
        _ a: (x: Double, y: Double, z: Double),
        _ b: (x: Double, y: Double, z: Double)
    ) -> (x: Double, y: Double, z: Double) {
        (
            x: a.y * b.z - a.z * b.y,
            y: a.z * b.x - a.x * b.z,
            z: a.x * b.y - a.y * b.x
        )
    }

    private func vectorText(_ components: (x: Double, y: Double, z: Double)) -> String {
        let normalized = normalizedVector(components)
        return "(\(formatCoefficientComponent(normalized.x)) \(formatCoefficientComponent(normalized.y)) \(formatCoefficientComponent(normalized.z)))"
    }

    private func formatCoefficientComponent(_ value: Double) -> String {
        OpenFOAMNumberFormatting.formatOpenFOAMNumber(value)
    }

    private func velocityVectorText(
        for settings: SimulationSettings,
        boundingBox: STLBoundingBox?
    ) -> String {
        let components = settings.effectiveInletVelocityVector(using: boundingBox)
        return "\(formatCoefficientComponent(components.x)) \(formatCoefficientComponent(components.y)) \(formatCoefficientComponent(components.z))"
    }

    private func groundPatchName(for settings: SimulationSettings) -> String? {
        guard settings.groundMode != .freeFlow,
              inletPatchName(for: settings) != "zmin",
              outletPatchName(for: settings) != "zmin" else { return nil }
        return "zmin"
    }

    private func groundVelocityVectorText(
        for settings: SimulationSettings,
        boundingBox: STLBoundingBox?
    ) -> String {
        if settings.appliesKurvenfahrtGroundMotion {
            let components = settings.effectiveInletVelocityVector(using: boundingBox)
            return "\(formatCoefficientComponent(components.x)) \(formatCoefficientComponent(components.y)) \(formatCoefficientComponent(components.z))"
        }

        if settings.groundMode == .movingGround {
            return movingGroundVelocityVectorText(for: settings)
        }

        return "0 0 0"
    }

    private func movingGroundVelocityVectorText(for settings: SimulationSettings) -> String {
        let velocity = OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.groundVelocity)

        switch settings.flowDirection {
        case .plusX:
            return "\(velocity) 0 0"
        case .minusX:
            return "-\(velocity) 0 0"
        case .plusY:
            return "0 \(velocity) 0"
        case .minusY:
            return "0 -\(velocity) 0"
        case .plusZ:
            return "0 0 \(velocity)"
        case .minusZ:
            return "0 0 -\(velocity)"
        }
    }

    private func inletPatchName(for settings: SimulationSettings) -> String {
        switch settings.flowDirection {
        case .plusX:
            return "xmin"
        case .minusX:
            return "xmax"
        case .plusY:
            return "ymin"
        case .minusY:
            return "ymax"
        case .plusZ:
            return "zmin"
        case .minusZ:
            return "zmax"
        }
    }

    private func outletPatchName(for settings: SimulationSettings) -> String {
        switch settings.flowDirection {
        case .plusX:
            return "xmax"
        case .minusX:
            return "xmin"
        case .plusY:
            return "ymax"
        case .minusY:
            return "ymin"
        case .plusZ:
            return "zmax"
        case .minusZ:
            return "zmin"
        }
    }

    private func sidePatchNames(for settings: SimulationSettings) -> [String] {
        let allPatches = ["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"]
        let excluded = [inletPatchName(for: settings), outletPatchName(for: settings)]

        return allPatches.filter { !excluded.contains($0) }
    }

    private func isDomainWall(_ patch: String, settings: SimulationSettings) -> Bool {
        if patch == groundPatchName(for: settings) { return true }
        guard sidePatchNames(for: settings).contains(patch) else { return false }
        let kind = settings.sideBoundaries[patch]?.kind
        return kind == .fixedWall || kind == .movingWall
    }

    private func isOpenSide(_ patch: String, settings: SimulationSettings) -> Bool {
        sidePatchNames(for: settings).contains(patch)
            && patch != groundPatchName(for: settings)
            && settings.sideBoundaries[patch]?.kind == .open
    }

    private func uFileText(for settings: SimulationSettings, boundingBox: STLBoundingBox?) -> String {
        let inlet = inletPatchName(for: settings)
        let outlet = outletPatchName(for: settings)
        let velocity = velocityVectorText(for: settings, boundingBox: boundingBox)
        let groundPatch = groundPatchName(for: settings)

        var sidePatches = sidePatchNames(for: settings)
        if let groundPatch {
            sidePatches.removeAll { $0 == groundPatch }
        }

        // From rest: still air inside, inlet (and moving ground) ramp up linearly.
        let ramp = settings.solver.isTransient && settings.flowStartMode == .fromRest
        func movingWall(_ vector: String) -> String {
            guard ramp else {
                return """
                type            fixedValue;
                value           uniform (\(vector));
            """
            }
            let rampEnd = OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.startRampSeconds)
            return """
                type            uniformFixedValue;
                uniformValue    table ((0 (0 0 0)) (\(rampEnd) (\(vector))));
            """
        }

        var boundaryEntries = """
            \(inlet)
            {
        \(movingWall(velocity))
            }

            \(outlet)
            {
                type            zeroGradient;
            }
        """

        for patch in sidePatches {
            let boundary = settings.sideBoundaries[patch] ?? CFDSideBoundary()
            let condition: String
            switch boundary.kind {
            case .slip:
                condition = "type            slip;"
            case .open:
                condition = "type            inletOutlet;\n                inletValue      uniform (\(velocity));\n                value           uniform (\(velocity));"
            case .fixedWall:
                condition = "type            noSlip;"
            case .movingWall:
                // A stationary mesh cannot follow a wall moving in its normal direction.
                let vector = [patch.hasPrefix("x") ? 0 : boundary.velocityX,
                              patch.hasPrefix("y") ? 0 : boundary.velocityY,
                              patch.hasPrefix("z") ? 0 : boundary.velocityZ]
                    .map(OpenFOAMNumberFormatting.formatOpenFOAMNumber).joined(separator: " ")
                condition = movingWall(vector)
            }
            boundaryEntries += """

            \(patch)
            {
                \(condition)
            }
            """
        }

        if let groundPatch {
            boundaryEntries += """

            \(groundPatch)
            {
        """

            if settings.groundMode == .movingGround || settings.appliesKurvenfahrtGroundMotion {
                let groundVelocity = groundVelocityVectorText(for: settings, boundingBox: boundingBox)
                boundaryEntries += movingWall(groundVelocity)
            } else {
                boundaryEntries += """
                type            noSlip;
            """
            }

            boundaryEntries += """
            }
            """
        }

        boundaryEntries += """

            vehicle
            {
                type            noSlip;
            }
        """

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       volVectorField;
            object      U;
        }

        dimensions      [0 1 -1 0 0 0 0];

        internalField   uniform (\(ramp ? "0 0 0" : velocity));

        boundaryField
        {
        \(boundaryEntries)
        }
        """
    }

    private func pFileText(for settings: SimulationSettings) -> String {
        let inlet = inletPatchName(for: settings)
        let outlet = outletPatchName(for: settings)

        var boundaryEntries = """
            \(inlet)
            {
                type            zeroGradient;
            }

            \(outlet)
            {
                type            fixedValue;
                value           uniform 0;
            }
        """

        for patch in sidePatchNames(for: settings) {
            let condition = isOpenSide(patch, settings: settings)
                ? "type            fixedValue;\n                value           uniform 0;"
                : "type            zeroGradient;"
            boundaryEntries += """

            \(patch)
            {
                \(condition)
            }
            """
        }

        boundaryEntries += """

            vehicle
            {
                type            zeroGradient;
            }
        """

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       volScalarField;
            object      p;
        }

        dimensions      [0 2 -2 0 0 0 0];

        internalField   uniform 0;

        boundaryField
        {
        \(boundaryEntries)
        }
        """
    }

    private func turbulenceK(for settings: SimulationSettings) -> Double {
        let turbulenceIntensity = 0.05
        return 1.5 * pow(settings.inletVelocity * turbulenceIntensity, 2)
    }

    private func turbulenceOmega(for settings: SimulationSettings) -> Double {
        let cMu = 0.09
        let k = max(turbulenceK(for: settings), 1e-12)
        let lengthScale = max(settings.characteristicLength, 1e-6)
        return sqrt(k) / (pow(cMu, 0.25) * lengthScale)
    }

    private func kFileText(for settings: SimulationSettings) -> String {
        let inlet = inletPatchName(for: settings)
        let outlet = outletPatchName(for: settings)
        let k = turbulenceK(for: settings)

        var boundaryEntries = """
            \(inlet)
            {
                type            fixedValue;
                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(k));
            }

            \(outlet)
            {
                type            zeroGradient;
            }
        """

        for patch in sidePatchNames(for: settings) {
            let condition = isDomainWall(patch, settings: settings)
                ? "type            kqRWallFunction;\n                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(k));"
                : isOpenSide(patch, settings: settings)
                    ? "type            inletOutlet;\n                inletValue      uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(k));\n                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(k));"
                    : "type            zeroGradient;"
            boundaryEntries += """

            \(patch)
            {
                \(condition)
            }
            """
        }

        boundaryEntries += """

            vehicle
            {
                type            kqRWallFunction;
                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(k));
            }
        """

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       volScalarField;
            object      k;
        }

        dimensions      [0 2 -2 0 0 0 0];

        internalField   uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(k));

        boundaryField
        {
        \(boundaryEntries)
        }
        """
    }

    private func omegaFileText(for settings: SimulationSettings) -> String {
        let inlet = inletPatchName(for: settings)
        let outlet = outletPatchName(for: settings)
        let omega = turbulenceOmega(for: settings)

        var boundaryEntries = """
            \(inlet)
            {
                type            fixedValue;
                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(omega));
            }

            \(outlet)
            {
                type            zeroGradient;
            }
        """

        for patch in sidePatchNames(for: settings) {
            let condition = isDomainWall(patch, settings: settings)
                ? "type            omegaWallFunction;\n                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(omega));"
                : isOpenSide(patch, settings: settings)
                    ? "type            inletOutlet;\n                inletValue      uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(omega));\n                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(omega));"
                    : "type            zeroGradient;"
            boundaryEntries += """

            \(patch)
            {
                \(condition)
            }
            """
        }

        boundaryEntries += """

            vehicle
            {
                type            omegaWallFunction;
                value           uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(omega));
            }
        """

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       volScalarField;
            object      omega;
        }

        dimensions      [0 0 -1 0 0 0 0];

        internalField   uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(omega));

        boundaryField
        {
        \(boundaryEntries)
        }
        """
    }

    /// Inlet dissipation rate consistent with `turbulenceOmega`: ε = Cμ·k·ω.
    private func turbulenceEpsilon(for settings: SimulationSettings) -> Double {
        0.09 * turbulenceK(for: settings) * turbulenceOmega(for: settings)
    }

    /// Spalart-Allmaras freestream value ν̃ = 3ν (fully turbulent, NASA TMR).
    private func turbulenceNuTilda(for settings: SimulationSettings) -> Double {
        3 * settings.kinematicViscosity
    }

    /// Scalar start field with the same patch logic as k/omega: inlet fixed,
    /// outlet zero-gradient, open sides inletOutlet, walls and body `wall`.
    private func turbulenceScalarFileText(
        object: String, dimensions: String, value: Double, wallCondition: String, settings: SimulationSettings
    ) -> String {
        let v = OpenFOAMNumberFormatting.formatOpenFOAMNumber(value)
        var entries = """
            \(inletPatchName(for: settings)) { type fixedValue; value uniform \(v); }
            \(outletPatchName(for: settings)) { type zeroGradient; }
        """
        for patch in sidePatchNames(for: settings) {
            let condition = isDomainWall(patch, settings: settings)
                ? wallCondition
                : isOpenSide(patch, settings: settings)
                    ? "type inletOutlet; inletValue uniform \(v); value uniform \(v);"
                    : "type zeroGradient;"
            entries += "\n    \(patch) { \(condition) }"
        }
        entries += "\n    vehicle { \(wallCondition) }"
        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       volScalarField;
            object      \(object);
        }

        dimensions      \(dimensions);

        internalField   uniform \(v);

        boundaryField
        {
        \(entries)
        }
        """
    }

    private func epsilonFileText(for settings: SimulationSettings) -> String {
        let epsilon = turbulenceEpsilon(for: settings)
        return turbulenceScalarFileText(
            object: "epsilon", dimensions: "[0 2 -3 0 0 0 0]", value: epsilon,
            wallCondition: "type epsilonWallFunction; value uniform \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(epsilon));",
            settings: settings)
    }

    private func nuTildaFileText(for settings: SimulationSettings) -> String {
        turbulenceScalarFileText(
            object: "nuTilda", dimensions: "[0 2 -1 0 0 0 0]", value: turbulenceNuTilda(for: settings),
            wallCondition: "type fixedValue; value uniform 0;", settings: settings)
    }

    private func nutFileText(for settings: SimulationSettings) -> String {
        // nutkWallFunction reads k; Spalart-Allmaras has no k equation.
        let wallFunction = settings.turbulenceModel == CFDTurbulenceModel.spalartAllmaras.rawValue
            ? "nutUSpaldingWallFunction" : "nutkWallFunction"
        let domainEntries = ["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"].map { patch in
            let kind = isDomainWall(patch, settings: settings) ? wallFunction : "calculated"
            return "\(patch) { type \(kind); value uniform 0; }"
        }.joined(separator: "\n")
        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       volScalarField;
            object      nut;
        }

        dimensions      [0 2 -1 0 0 0 0];

        internalField   uniform 0;

        boundaryField
        {
            \(domainEntries)

            vehicle
            {
                type            \(wallFunction);
                value           uniform 0;
            }
        }
        """
    }

    private func turbulencePropertiesText(for settings: SimulationSettings) -> String {
        if settings.turbulenceModel == "Laminar" {
            return """
            FoamFile
            {
                version     2.0;
                format      ascii;
                class       dictionary;
                object      turbulenceProperties;
            }

            simulationType laminar;
            """
        }

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      turbulenceProperties;
        }

        simulationType RAS;

        RAS
        {
            RASModel        \(settings.turbulenceModel);
            turbulence      on;
            printCoeffs     on;
        }
        """
    }

    private func transportPropertiesText(for settings: SimulationSettings) -> String {
        """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      transportProperties;
        }

        transportModel  Newtonian;

        nu              [0 2 -1 0 0 0 0] \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.kinematicViscosity));
        """
    }

    /// Topology input for the background mesh. The body box is clamped to the
    /// domain because a raised ground floor (ground contact) cuts it slightly.
    func topologyInput(
        settings: SimulationSettings, domain: ComputationalDomain, body: STLBoundingBox
    ) -> CFDMeshTopologyBuilder.Input {
        let clamped = STLBoundingBox(
            minX: max(body.minX, domain.minX), maxX: min(body.maxX, domain.maxX),
            minY: max(body.minY, domain.minY), maxY: min(body.maxY, domain.maxY),
            minZ: max(body.minZ, domain.minZ), maxZ: min(body.maxZ, domain.maxZ)
        )
        let walls = Set(["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"].filter { isDomainWall($0, settings: settings) })
        return CFDMeshTopologyBuilder.Input(
            topology: settings.meshTopology,
            domain: domain,
            body: clamped,
            flowDirection: CFDFlowDirection(rawValue: settings.flowDirection.rawValue) ?? .plusX,
            groundMode: settings.groundMode == .freeFlow ? .freeFlow
                : (settings.groundMode == .fixedGround ? .fixedGround : .movingGround),
            cellSize: max(settings.cellSize, 0.001),
            wallPatches: walls
        )
    }

    func blockMeshDictText(
        for settings: SimulationSettings,
        domain: ComputationalDomain?,
        boundingBox: STLBoundingBox? = nil
    ) -> String {
        if settings.meshTopology != .cartesian, let domain, let boundingBox,
           let layout = try? CFDMeshTopologyBuilder.build(topologyInput(settings: settings, domain: domain, body: boundingBox)),
           layout.validationErrors().isEmpty {
            return layout.blockMeshDictText()
        }

        guard let domain else {
            return """
            // blockMeshDict placeholder
            // Target cell size: \(settings.cellSize) mm
            // Characteristic length: \(settings.characteristicLength) m
            // Ground mode: \(settings.groundMode.rawValue)
            // Ground velocity: \(settings.groundVelocity) m/s
            // No computational domain available yet.
            """
        }

        let cellSize = max(settings.cellSize, 0.001)
        let cellsX = max(1, Int(ceil(domain.length / cellSize)))
        let cellsY = max(1, Int(ceil(domain.width / cellSize)))
        let cellsZ = max(1, Int(ceil(domain.height / cellSize)))

        func patchType(_ name: String) -> String {
            isDomainWall(name, settings: settings) ? "wall" : "patch"
        }

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      blockMeshDict;
        }

        convertToMeters 0.001;

        vertices
        (
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minZ)))
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minZ)))
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minZ)))
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minZ)))
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxZ)))
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxZ)))
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxZ)))
            (\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.minX)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxY)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(domain.maxZ)))
        );

        blocks
        (
            hex (0 1 2 3 4 5 6 7) (\(cellsX) \(cellsY) \(cellsZ)) simpleGrading (1 1 1)
        );

        edges
        (
        );

        boundary
        (
            xmin
            {
                type \(patchType("xmin"));
                faces
                (
                    (0 4 7 3)
                );
            }

            xmax
            {
                type \(patchType("xmax"));
                faces
                (
                    (1 2 6 5)
                );
            }

            ymin
            {
                type \(patchType("ymin"));
                faces
                (
                    (0 1 5 4)
                );
            }

            ymax
            {
                type \(patchType("ymax"));
                faces
                (
                    (3 7 6 2)
                );
            }

            zmin
            {
                type \(patchType("zmin"));
                faces
                (
                    (0 3 2 1)
                );
            }

            zmax
            {
                type \(patchType("zmax"));
                faces
                (
                    (4 5 6 7)
                );
            }
        );

        mergePatchPairs
        (
        );
        """
    }

    private func surfaceFeaturesDictText(stlFileName: String) -> String {
        """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      surfaceFeaturesDict;
        }

        surfaces
        (
            "\(stlFileName)"
        );

        includedAngle   150;

        subsetFeatures
        {
            nonManifoldEdges    yes;
            openEdges           yes;
        }

        trimFeatures
        {
            minLen              0;
            minElem             0;
        }

        writeObj        yes;
        """
    }

    private func meshQualityDictText() -> String {
        """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      meshQualityDict;
        }

        maxNonOrtho             65;
        maxBoundarySkewness     20;
        maxInternalSkewness     4;
        maxConcave              80;
        minVol                  1e-13;
        minTetQuality           1e-15;
        minArea                 -1;
        minTwist                0.02;
        minDeterminant          0.001;
        minFaceWeight           0.02;
        minVolRatio             0.01;
        minTriangleTwist        -1;
        nSmoothScale            4;
        errorReduction          0.75;
        """
    }

    private func snappyHexMeshDictText(
        stlFileName: String,
        settings: SimulationSettings,
        domain: ComputationalDomain?
    ) -> String {

        let geometryName = URL(fileURLWithPath: stlFileName)
            .deletingPathExtension()
            .lastPathComponent

        let eMeshName = geometryName + ".eMesh"

        let locationInMesh: String
        if let domain {
            let metersPerMillimeter = 0.001
            let x = ((domain.minX + domain.maxX) / 2.0) * metersPerMillimeter
            let y = ((domain.minY + domain.maxY) / 2.0) * metersPerMillimeter
            let z = ((domain.minZ + domain.maxZ) / 2.0) * metersPerMillimeter
            locationInMesh = "\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(x)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(y)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(z))"
        } else {
            locationInMesh = "0 0 0"
        }

        let distanceLevels = OpenFOAMSnappyRefinement.distanceLevelsDictText(
            bands: OpenFOAMSnappyRefinement.distanceBands(
                characteristicLengthMetres: settings.characteristicLength,
                domain: domain,
                backgroundCellSizeMillimetres: settings.cellSize
            )
        )

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      snappyHexMeshDict;
        }

        castellatedMesh true;
        snap            true;
        addLayers       true;

        geometry
        {
            vehicle
            {
                type triSurfaceMesh;
                file "\(stlFileName)";
                scale 0.001;
            }
        }

        castellatedMeshControls
        {
            // Higher caps: surface levels + distance bands grow cell count quickly.
            maxLocalCells 4000000;
            maxGlobalCells 12000000;
            minRefinementCells 10;
            nCellsBetweenLevels 3;

            features
            (
                {
                    file "\(eMeshName)";
                    level 3;
                }
            );

            refinementSurfaces
            {
                vehicle
                {
                    // Local wall resolution; feature edges receive level 3.
                    level (2 4);
                    patchInfo
                    {
                        type wall;
                    }
                }
            }

            resolveFeatureAngle 25;

            // Compact local distance bands in metres, scaled to characteristic length.
            refinementRegions
            {
                vehicle
                {
                    mode distance;
                    levels
                    (
                        \(distanceLevels)
                    );
                }
            }

            locationInMesh (\(locationInMesh));

            allowFreeStandingZoneFaces true;
        }

        snapControls
        {
            nSmoothPatch 5;
            tolerance 1.5;
            nSolveIter 100;
            nRelaxIter 8;
            nFeatureSnapIter 15;
            implicitFeatureSnap false;
            explicitFeatureSnap true;
            multiRegionFeatureSnap true;
        }

        addLayersControls
        {
            relativeSizes true;

            layers
            {
                vehicle
                {
                    nSurfaceLayers 5;
                }
            }

            expansionRatio 1.2;
            finalLayerThickness 0.35;
            // Relative to the local cell size: thinner layers are dropped instead
            // of squeezed into slivers (0.0005 allowed cells ~100x thinner than
            // their neighbours, local Courant ~10 and divergence in pimpleFoam).
            minThickness 0.1;
            nGrow 0;

            featureAngle 60;
            slipFeatureAngle 30;
            nRelaxIter 5;
            nSmoothSurfaceNormals 1;
            nSmoothNormals 3;
            nSmoothThickness 10;
            maxFaceThicknessRatio 0.5;
            maxThicknessToMedialRatio 0.3;
            minMedianAxisAngle 90;
            nBufferCellsNoExtrude 0;
            nLayerIter 50;
            nRelaxedIter 20;
        }

        meshQualityControls
        {
            #include "meshQualityDict"

            // Layer addition switches to these after nRelaxedIter iterations;
            // without the sub-dictionary snappyHexMesh aborts there.
            relaxed
            {
                maxNonOrtho 75;
            }
        }

        writeFlags
        (
            scalarLevels
            layerSets
            layerFields
        );

        mergeTolerance 1e-6;
        """
    }

    private func fvSchemesText(for settings: SimulationSettings) -> String {
        // "bounded" subtracts the continuity error, which is only right for
        // steady solves. snappy meshes reach non-orthogonality ~65°, where the
        // full correction feeds back into the transient pressure solve.
        let convection = settings.solver.isTransient ? "" : "bounded"
        let nonOrthogonal = settings.solver.isTransient ? "limited corrected 0.5" : "corrected"
        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      fvSchemes;
        }

        ddtSchemes
        {
            default         \(settings.solver.isTransient ? "Euler" : "steadyState");
        }

        gradSchemes
        {
            default         Gauss linear;
        }

        divSchemes
        {
            default         none;
            div(phi,U)      \(convection) Gauss upwind;
            div(phi,k)      \(convection) Gauss upwind;
            div(phi,omega)  \(convection) Gauss upwind;
            div(phi,epsilon) \(convection) Gauss upwind;
            div(phi,nuTilda) \(convection) Gauss upwind;
            div((nuEff*dev2(T(grad(U))))) Gauss linear;
        }

        laplacianSchemes
        {
            default         Gauss linear \(nonOrthogonal);
        }

        interpolationSchemes
        {
            default         linear;
        }

        snGradSchemes
        {
            default         \(nonOrthogonal);
        }

        wallDist
        {
            method          meshWave;
        }
        """
    }

    private func fvSolutionText(for settings: SimulationSettings) -> String {
        let algorithm: String
        switch settings.solver {
        case .simpleFoam:
            algorithm = """
            SIMPLE
            {
                nNonOrthogonalCorrectors 1;
                consistent no;
                residualControl
                {
                    p 1e-4;
                    U 1e-4;
                    "(k|omega|epsilon|nuTilda)" 1e-4;
                }
            }
            relaxationFactors
            {
                fields { p 0.2; }
                equations { U 0.3; k 0.3; omega 0.3; epsilon 0.3; nuTilda 0.3; }
            }
            """
        case .pimpleFoam:
            algorithm = """
            PIMPLE
            {
                nOuterCorrectors 2;
                nCorrectors 2;
                nNonOrthogonalCorrectors 1;
            }
            """
        case .icoFoam:
            algorithm = """
            PISO
            {
                nCorrectors 2;
                nNonOrthogonalCorrectors 1;
            }
            """
        }
        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      fvSolution;
        }

        solvers
        {
            p
            {
                solver          GAMG;
                tolerance       1e-7;
                relTol          0.05;
                smoother        GaussSeidel;
            }

            U
            {
                solver          smoothSolver;
                smoother        symGaussSeidel;
                tolerance       1e-7;
                relTol          0.1;
            }

            "(k|omega|epsilon|nuTilda)"
            {
                solver          smoothSolver;
                smoother        symGaussSeidel;
                tolerance       1e-7;
                relTol          0.1;
            }

            // Transient solvers (PIMPLE/PISO) look up "<field>Final" for the last corrector.
            pFinal
            {
                solver          GAMG;
                tolerance       1e-7;
                relTol          0;
                smoother        GaussSeidel;
            }

            "(U|k|omega|epsilon|nuTilda)Final"
            {
                solver          smoothSolver;
                smoother        symGaussSeidel;
                tolerance       1e-7;
                relTol          0;
            }
        }

        \(algorithm)
        """
    }

}
