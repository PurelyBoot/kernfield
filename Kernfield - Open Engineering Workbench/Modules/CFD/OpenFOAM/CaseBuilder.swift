//
//  CaseBuilder.swift
//  Kernfield - Open Engineering Workbench
//
//  Created for the Kernfield project.
//

import Foundation
import simd

struct CFDSTEPSource: Codable, Sendable {
    var workSTLName: String
    var solverSTLName: String
    var unitScale: Double
    var targetSurfaceSizeMillimetres: Double
}

final class CaseBuilder {
    static let stepSourceFileName = "kernfield-step-source.json"
    static let stepMasterFileName = "kernfield-master.step"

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
        if let message = CFDRotatingPart.validationMessage(for: settings.rotatingParts) {
            throw NSError(domain: "CaseBuilder", code: 10, userInfo: [NSLocalizedDescriptionKey: message])
        }
        if settings.symmetryPatch != nil, !settings.rotatingParts.isEmpty {
            throw NSError(domain: "CaseBuilder", code: 11, userInfo: [
                NSLocalizedDescriptionKey: L("Rotating parts make the flow asymmetric. Use the full domain instead of the symmetry plane.")
            ])
        }
        if let message = settings.porousZones.lazy.compactMap(\.validationMessage).first {
            throw NSError(domain: "CaseBuilder", code: 13, userInfo: [NSLocalizedDescriptionKey: message])
        }
        if let message = settings.refinementBoxes.lazy.compactMap(\.validationMessage).first {
            throw NSError(domain: "CaseBuilder", code: 14, userInfo: [NSLocalizedDescriptionKey: message])
        }
        if settings.symmetryPatch != nil, settings.meshTopology != .cartesian {
            throw NSError(domain: "CaseBuilder", code: 8, userInfo: [
                NSLocalizedDescriptionKey: L("The symmetry plane needs the Cartesian background mesh. Switch the mesh topology to Cartesian or use the full domain.")
            ])
        }
        if let domain, let boundingBox {
            for message in symmetryPlanarityErrors(settings: settings, domain: domain, body: boundingBox) {
                throw NSError(domain: "CaseBuilder", code: 12, userInfo: [NSLocalizedDescriptionKey: message])
            }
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
        // Internal flow: checked before the case folder exists, so a wrong
        // selection leaves nothing behind.
        var settings = settings
        var internalFlow: CFDInternalFlowBuilder.Output?
        if settings.isInternalFlow {
            let output = try CFDInternalFlowBuilder.build(
                triangles: CFDInternalFlowBuilder.triangles(of: STLAnalyzer().parseSTL(at: stlPath)),
                openings: settings.openings, geometry: settings.internalGeometry, density: settings.fluidDensity)
            settings.apply(output.record)
            internalFlow = output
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
        // The openings are triangles of the work mesh, so an internal-flow case keeps that mesh.
        if internalFlow == nil, let masterSTEPPath,
           let catalog = try? STEPFaceCatalog.load(forSTL: sourceSTL),
           let scale = catalog.unitScale,
           scale.isFinite, scale > 0 {
            let master = URL(fileURLWithPath: masterSTEPPath)
            if fileManager.fileExists(atPath: master.path) {
                try fileManager.copyItem(at: master, to: caseURL.appendingPathComponent(Self.stepMasterFileName))
                let source = CFDSTEPSource(workSTLName: sourceSTL.lastPathComponent,
                                           solverSTLName: convertedSTL.lastPathComponent, unitScale: scale,
                                           targetSurfaceSizeMillimetres: max(0.5, settings.cellSize / 4))
                try JSONEncoder().encode(source).write(
                    to: caseURL.appendingPathComponent(Self.stepSourceFileName), options: .atomic
                )
            }
        }
        if let internalFlow {
            let names = internalFlow.record.openings.map(\.patch)
            try STLIntegrity.writeASCII(solids: [("vehicle", internalFlow.walls)] + zip(names, internalFlow.openings).map { ($0, $1) }, to: convertedSTL)
            try internalFlow.record.save(caseURL: caseURL)
            try STLIntegrity.check(internalFlow.walls + internalFlow.openings.flatMap { $0 }).summary.write(
                to: caseURL.appendingPathComponent(Self.geometryCheckFileName), atomically: true, encoding: .utf8)
        } else {
            try checkAndRepairBodySTL(convertedSTL, caseURL: caseURL, masterSTEP: masterSTEPPath.map(URL.init(fileURLWithPath:)))
        }

        // Rotating parts: origins follow the body box the case is written
        // with; the body STL is split into regions once here and again after
        // every STEP re-tessellation (`prepareSTEPGeometryForMesh`).
        var boundingBox = boundingBox
        if !settings.rotatingParts.isEmpty {
            if boundingBox == nil { boundingBox = try? STLAnalyzer().analyzeSTL(at: convertedSTL.path) }
            let record = CFDRotationCaseRecord(parts: settings.rotatingParts, body: boundingBox)
            try record.save(caseURL: caseURL)
            try record.splitBodySTL(at: convertedSTL)
        }
        if var pose = settings.pose, !pose.isNeutral {
            if boundingBox == nil { boundingBox = try? STLAnalyzer().analyzeSTL(at: convertedSTL.path) }
            pose.centre = boundingBox.map { SIMD3($0.minX + $0.maxX, $0.minY + $0.maxY, $0.minZ + $0.maxZ) / 2 }
            try pose.apply(caseURL: caseURL)
            settings.pose = pose
            // Results are read about the axes the parts have now; the origins stay those of the split.
            if var record = CFDRotationCaseRecord.load(caseURL: caseURL) {
                for (i, entry) in CFDRotationCaseRecord(settings: settings, body: boundingBox).entries.enumerated() { record.entries[i].axis = entry.axis }
                try record.save(caseURL: caseURL)
            }
        } else { settings.pose = nil }

        try CFDZoneWriter.write(settings: settings, boundingBox: boundingBox, caseURL: caseURL)

        // A body standing exactly on the ground shares its bottom face with the
        // domain floor; snappyHexMesh then builds sliver cells there and the
        // solve diverges. Raise the floor slightly so the body stands in it.
        var domain = domain
        if let current = domain, groundPatchName(for: settings) != nil,
           let body = try? STLAnalyzer().analyzeSTL(at: convertedSTL.path),
           let contact = Self.groundContactDomain(current, body: body, up: settings.resolvedUpDirection, cellSize: settings.cellSize) {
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
        try CFDRotationCaseRecord.syncStationaryRegion(caseURL: caseURL, stl: convertedSTL)

        return caseURL
    }

    static let geometryCheckFileName = "log.kernfieldGeometryCheck"

    /// Floor raised into the body when it rests exactly on the ground:
    /// one finest surface cell (level 4), at most 2 % of the body height.
    static func groundContactDomain(
        _ domain: ComputationalDomain, bodyMinZ: Double, bodyHeight: Double, cellSize: Double
    ) -> (domain: ComputationalDomain, depth: Double)? {
        let body = STLBoundingBox(minX: 0, maxX: 0, minY: 0, maxY: 0, minZ: bodyMinZ, maxZ: bodyMinZ + bodyHeight)
        return groundContactDomain(domain, body: body, up: .plusZ, cellSize: cellSize)
    }

    /// Same for any up direction: the floor is the domain face below the body
    /// along `up`; it moves `depth` towards the body.
    static func groundContactDomain(
        _ domain: ComputationalDomain, body: STLBoundingBox, up: CFDUpDirection, cellSize: Double
    ) -> (domain: ComputationalDomain, depth: Double)? {
        let axis = up.axis
        let bodyFloor = up.sign > 0 ? body.lower(axis) : body.upper(axis)
        let floor = up.sign > 0 ? domain.lower(axis) : domain.upper(axis)
        let bodyHeight = body.upper(axis) - body.lower(axis)
        guard abs(floor - bodyFloor) <= 1e-6 * max(1, abs(bodyFloor)), bodyHeight > 0 else { return nil }
        let depth = min(max(cellSize, 0.001) / 16, 0.02 * bodyHeight)
        guard depth > 0, domain.upper(axis) - domain.lower(axis) > depth else { return nil }
        var low = [domain.minX, domain.minY, domain.minZ]
        var high = [domain.maxX, domain.maxY, domain.maxZ]
        if up.sign > 0 { low[axis] += depth } else { high[axis] -= depth }
        let raised = ComputationalDomain(minX: low[0], maxX: high[0], minY: low[1], maxY: high[1], minZ: low[2], maxZ: high[2])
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
    func checkAndRepairBodySTL(_ stlURL: URL, caseURL: URL, masterSTEP: URL? = nil) throws {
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

    /// The imported STL is only a display and selection projection. Regenerate
    /// the actual snappy surface from the exact STEP master at the Mesh step.
    func prepareSTEPGeometryForMesh(casePath: String) throws -> Bool {
        let caseURL = URL(fileURLWithPath: casePath)
        let descriptorURL = caseURL.appendingPathComponent(Self.stepSourceFileName)
        guard FileManager.default.fileExists(atPath: descriptorURL.path) else { return false }
        let source = try JSONDecoder().decode(CFDSTEPSource.self, from: Data(contentsOf: descriptorURL))
        let master = caseURL.appendingPathComponent(Self.stepMasterFileName)
        guard FileManager.default.fileExists(atPath: master.path) else { throw CocoaError(.fileReadNoSuchFile) }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-cfd-step-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let tessellated = staging.appendingPathComponent(source.workSTLName)
        var options = STEPTessellationOptions.medium
        options.unitScale = source.unitScale
        options.characteristicLengthMaxMillimetres = source.targetSurfaceSizeMillimetres
        try GmshSTEPConverter.tessellatePreferringLocal(masterURL: master, outputSTL: tessellated, options: options)
        let converted = try STLConverter().writeOpenFOAMCompatibleASCIISTL(
            sourceURL: tessellated,
            destinationFolder: caseURL.appendingPathComponent("constant/triSurface")
        )
        guard converted.lastPathComponent == source.solverSTLName else {
            throw NSError(domain: "Kernfield.CFDSTEPSource", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "STEP solver surface name changed during tessellation."
            ])
        }
        try checkAndRepairBodySTL(converted, caseURL: caseURL, masterSTEP: master)
        try CFDRotationCaseRecord.load(caseURL: caseURL)?.splitBodySTL(at: converted)
        try CFDRotationCaseRecord.syncStationaryRegion(caseURL: caseURL, stl: converted)
        // Without this, every angle of a study would mesh the same attitude.
        try CFDBodyPose.reapply(caseURL: caseURL)
        return true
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
        var settings = settings
        settings.pose = CFDBodyPose.load(caseURL: caseURL)
        let triSurface = caseURL
            .appendingPathComponent("constant")
            .appendingPathComponent("triSurface")
        let stlName = try Self.preferredSTLFileName(in: triSurface)
        let internalFlow = CFDInternalFlowCaseRecord.load(caseURL: caseURL)
        let snappyURL = caseURL
            .appendingPathComponent("system")
            .appendingPathComponent("snappyHexMeshDict")
        try snappyHexMeshDictText(
            stlFileName: stlName,
            settings: internalFlow.map(settings.applying) ?? settings,
            domain: domain,
            internalFlow: internalFlow
        ).write(to: snappyURL, atomically: true, encoding: .utf8)
        try CFDRotationCaseRecord.syncStationaryRegion(caseURL: caseURL, stl: triSurface.appendingPathComponent(stlName))
    }

    /// The body STL; zone surfaces (`porous1.stl`, `mrf_rotor1.stl`) lie in the same folder.
    static func preferredSTLFileName(in triSurfaceFolder: URL) throws -> String {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: triSurfaceFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let stls = items.filter { $0.pathExtension.lowercased() == "stl" }
        let sorted = stls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        guard let preferred = sorted.first(where: { $0.lastPathComponent.hasSuffix("_ascii.stl") }) ?? sorted.first else {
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

        let internalFlow = CFDInternalFlowCaseRecord.load(caseURL: caseURL)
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
            domain: domain,
            internalFlow: internalFlow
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

        // Fallback profile the solver pipeline swaps in once after a divergence.
        let systemFolder = fvSolution.deletingLastPathComponent()
        try Self.fvSolutionText(solver: settings.solver, robust: true, hasMonitors: settings.hasConvergenceMonitors).write(
            to: systemFolder.appendingPathComponent(Self.robustFvSolutionFileName),
            atomically: true,
            encoding: .utf8
        )
        try Self.fvSchemesText(transient: settings.solver.isTransient, robust: true).write(
            to: systemFolder.appendingPathComponent(Self.robustFvSchemesFileName),
            atomically: true,
            encoding: .utf8
        )
        if settings.solver == .simpleFoam {
            try Self.forceConvergenceText().write(
                to: systemFolder.appendingPathComponent(Self.forceConvergenceFileName),
                atomically: true,
                encoding: .utf8
            )
        }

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

        if let internalFlow {
            try CFDInternalFlowWriter.writeFields(record: internalFlow, settings: settings, caseURL: caseURL)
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
        // A half model carries half the surface: with half the area the
        // coefficients are those of the full body.
        let referenceArea = settings.referenceArea(using: boundingBox) * (settings.symmetryPatch == nil ? 1 : 0.5)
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

                patches         (\(bodyKey(settings)));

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
        \(shaftTorqueFunctionsText(for: settings, boundingBox: boundingBox))
        \(CFDTurbulenceModel(rawValue: settings.turbulenceModel) == .laminar ? "" : CFDWallResolution.functionText())
        \(CFDZoneWriter.functionsText(settings: settings))
        \(CFDInternalFlowWriter.functionsText(openingCount: settings.openings.count))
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

        return forceCoefficientDirections(for: settings.flowDirection, up: settings.resolvedUpDirection)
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

    /// Drag along the flow, lift along up, pitch about the positive span axis
    /// (the axis normal to both; same convention as earlier versions).
    func forceCoefficientDirections(
        for flowDirection: SimulationFlowDirection, up: CFDUpDirection
    ) -> (dragDir: String, liftDir: String, pitchAxis: String) {
        let flow = CFDFlowDirection(rawValue: flowDirection.rawValue) ?? .plusX
        let up = up.resolved(for: flow)
        func text(_ axis: Int, _ sign: Double) -> String {
            (0..<3).map { $0 == axis ? (sign > 0 ? "1" : "-1") : "0" }.joined(separator: " ")
        }
        return ("(" + text(flow.axis, flow.sign) + ")", "(" + text(up.axis, up.sign) + ")",
                "(" + text(3 - flow.axis - up.axis, 1) + ")")
    }

    private func forceCoefficientDirections(
        for flowDirection: SimulationFlowDirection, up: CFDUpDirection
    ) -> ForceCoefficientDirections {
        let directions: (dragDir: String, liftDir: String, pitchAxis: String) = forceCoefficientDirections(for: flowDirection, up: up)
        return ForceCoefficientDirections(dragDir: directions.dragDir, liftDir: directions.liftDir, pitchAxis: directions.pitchAxis)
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

    /// The floor face below the body along the up direction; never the
    /// inlet or outlet, because up is always normal to the flow.
    func groundPatchName(for settings: SimulationSettings) -> String? {
        guard settings.groundMode != .freeFlow else { return nil }
        let floor = settings.resolvedUpDirection.floorPatch
        guard floor != inletPatchName(for: settings), floor != outletPatchName(for: settings) else { return nil }
        return floor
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

    /// Domain faces written as `symmetryPlane`: the half-model mid-plane
    /// (`SimulationSettings.symmetryPatch`, which overrides the side-boundary
    /// setting stored for that face) and side faces set to `.symmetry`.
    func isSymmetry(_ patch: String, settings: SimulationSettings) -> Bool {
        (patch == settings.symmetryPatch || settings.sideBoundaries[patch]?.kind == .symmetry)
            && sidePatchNames(for: settings).contains(patch)
            && patch != groundPatchName(for: settings)
    }

    private func isDomainWall(_ patch: String, settings: SimulationSettings) -> Bool {
        if patch == groundPatchName(for: settings) { return true }
        guard sidePatchNames(for: settings).contains(patch), !isSymmetry(patch, settings: settings) else { return false }
        let kind = settings.sideBoundaries[patch]?.kind
        return kind == .fixedWall || kind == .movingWall
    }

    private func isOpenSide(_ patch: String, settings: SimulationSettings) -> Bool {
        sidePatchNames(for: settings).contains(patch)
            && patch != groundPatchName(for: settings)
            && !isSymmetry(patch, settings: settings)
            && settings.sideBoundaries[patch]?.kind == .open
    }

    /// Key of the body wall in every boundaryField. With rotating parts the
    /// body is split into `vehicle` and `vehicle_rotorN`; the regex covers
    /// all of them, and U adds exact entries for the rotors, which win.
    private func bodyKey(_ settings: SimulationSettings) -> String {
        CFDRotatingPart.patchNames(for: settings.rotatingParts).contains { $0 != "vehicle" } ? "\"vehicle.*\"" : "vehicle"
    }

    /// U entries of the body: no-slip, and `rotatingWallVelocity` (ω × r,
    /// origin in metres) for every rotating part; ω ramps up with the inlet
    /// when a transient run starts from rest.
    private func rotatingWallEntries(for settings: SimulationSettings, boundingBox: STLBoundingBox?, ramp: Bool) -> String {
        func number(_ value: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(value) }
        let record = CFDRotationCaseRecord(settings: settings, body: boundingBox)
        var text = ""
        if !record.entries.contains(where: { $0.patch == "vehicle" }) {
            text += """

            \(bodyKey(settings))
            {
                type            noSlip;
            }
        """
        }
        for entry in record.entries {
            let origin = entry.origin / 1000
            let axis = entry.axisVector
            let omega = ramp
                ? "table ((0 0) (\(number(settings.startRampSeconds)) \(number(entry.part.omega))))"
                : number(entry.part.omega)
            if entry.part.usesRotatingZone {
                // Inside a rotating zone the wall turns with the frame. rotatingWallVelocity
                // would drop the wall-normal part, which is what a blade pushes with.
                text += """

            \(entry.patch)
            {
                // \(entry.part.name): \(number(entry.part.rpm)) rpm (constant/MRFProperties)
                type            MRFnoSlip;
            }
        """
                continue
            }
            text += """

            \(entry.patch)
            {
                // \(entry.part.name): \(number(entry.part.rpm)) rpm
                type            rotatingWallVelocity;
                origin          (\(number(origin.x)) \(number(origin.y)) \(number(origin.z)));
                axis            (\(number(axis.x)) \(number(axis.y)) \(number(axis.z)));
                omega           \(omega);
                value           uniform (0 0 0);
            }
        """
        }
        return text
    }

    /// One forces function object per rotating part, with the centre of
    /// rotation on its axis, for the shaft torque.
    private func shaftTorqueFunctionsText(for settings: SimulationSettings, boundingBox: STLBoundingBox?) -> String {
        func number(_ value: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(value) }
        return CFDRotationCaseRecord(settings: settings, body: boundingBox).entries.map { entry in
            let origin = entry.origin / 1000
            return """

            \(CFDShaftTorqueResult.functionName(patch: entry.patch))
            {
                type            forces;
                libs            ("libforces.so");
                writeControl    timeStep;
                writeInterval   1;
                patches         (\(entry.patch));
                rho             rhoInf;
                rhoInf          \(number(settings.fluidDensity));
                CofR            (\(number(origin.x)) \(number(origin.y)) \(number(origin.z)));
            }
        """
        }.joined()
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
            switch isSymmetry(patch, settings: settings) ? nil : boundary.kind {
            case nil, .symmetry:
                condition = "type            symmetryPlane;"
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

        boundaryEntries += rotatingWallEntries(for: settings, boundingBox: boundingBox, ramp: ramp)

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
            let condition = isSymmetry(patch, settings: settings)
                ? "type            symmetryPlane;"
                : isOpenSide(patch, settings: settings)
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

            \(bodyKey(settings))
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
            let condition = isSymmetry(patch, settings: settings)
                ? "type            symmetryPlane;"
                : isDomainWall(patch, settings: settings)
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

            \(bodyKey(settings))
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
            let condition = isSymmetry(patch, settings: settings)
                ? "type            symmetryPlane;"
                : isDomainWall(patch, settings: settings)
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

            \(bodyKey(settings))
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
            let condition = isSymmetry(patch, settings: settings)
                ? "type symmetryPlane;"
                : isDomainWall(patch, settings: settings)
                ? wallCondition
                : isOpenSide(patch, settings: settings)
                    ? "type inletOutlet; inletValue uniform \(v); value uniform \(v);"
                    : "type zeroGradient;"
            entries += "\n    \(patch) { \(condition) }"
        }
        entries += "\n    \(bodyKey(settings)) { \(wallCondition) }"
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
            if isSymmetry(patch, settings: settings) { return "\(patch) { type symmetryPlane; }" }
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

            \(bodyKey(settings))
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
            upDirection: settings.resolvedUpDirection,
            groundMode: settings.groundMode == .freeFlow ? .freeFlow
                : (settings.groundMode == .fixedGround ? .fixedGround : .movingGround),
            cellSize: max(settings.cellSize, 0.001),
            wallPatches: walls,
            symmetryPatches: Set(["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"].filter { isSymmetry($0, settings: settings) })
        )
    }

    /// Planarity of every symmetry face of the background mesh (arcs
    /// included). One message per curved face; empty when all are flat.
    func symmetryPlanarity(
        settings: SimulationSettings, domain: ComputationalDomain, body: STLBoundingBox
    ) -> [CFDPatchPlanarity] {
        let names = ["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"].filter { isSymmetry($0, settings: settings) }
        guard !names.isEmpty else { return [] }
        var input = topologyInput(settings: settings, domain: domain, body: body)
        if settings.symmetryPatch != nil { input.topology = .cartesian }
        guard let layout = try? CFDMeshTopologyBuilder.build(input) else { return [] }
        return names.compactMap { layout.planarity(ofPatch: $0) }
    }

    private func symmetryPlanarityErrors(
        settings: SimulationSettings, domain: ComputationalDomain, body: STLBoundingBox
    ) -> [String] {
        symmetryPlanarity(settings: settings, domain: domain, body: body).filter { !$0.isPlanar }.map(\.message)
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

        // The half model is told apart from far-field symmetry faces by this
        // marker (its forces are normalised with half the reference area).
        let halfModelMarker = settings.symmetryPatch.map { isSymmetry($0, settings: settings) ? CFDSymmetryPlane.halfModelMarker($0) : "" } ?? ""

        func patchType(_ name: String) -> String {
            isSymmetry(name, settings: settings) ? "symmetryPlane"
                : isDomainWall(name, settings: settings) ? "wall" : "patch"
        }

        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            object      blockMeshDict;
        }
        \(halfModelMarker)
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

    /// STL regions of a body with rotating parts: solid `vehicle` keeps its
    /// patch name, solid `rotorN` becomes patch `vehicle_rotorN`.
    private func snappyRegionsText(for settings: SimulationSettings) -> String {
        let patches = CFDRotatingPart.patchNames(for: settings.rotatingParts).filter { $0 != "vehicle" }
        guard !patches.isEmpty else { return "" }
        let entries = (["vehicle"] + patches).map { patch in
            "            \(CFDRotationCaseRecord.solidName(forPatch: patch)) { name \(patch); }"
        }.joined(separator: "\n")
        return "\n                regions\n                {\n\(entries)\n                }"
    }

    private func snappyHexMeshDictText(
        stlFileName: String,
        settings: SimulationSettings,
        domain: ComputationalDomain?,
        internalFlow: CFDInternalFlowCaseRecord? = nil
    ) -> String {

        let geometryName = URL(fileURLWithPath: stlFileName)
            .deletingPathExtension()
            .lastPathComponent

        let eMeshName = geometryName + ".eMesh"

        let locationInMesh: String
        if let internalFlow {
            let p = internalFlow.insidePoint / 1000
            locationInMesh = [p.x, p.y, p.z].map(OpenFOAMNumberFormatting.formatOpenFOAMNumber).joined(separator: " ")
        } else if let domain {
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
                scale 0.001;\(internalFlow.map(CFDInternalFlowWriter.snappyRegions) ?? snappyRegionsText(for: settings))
            }\(CFDZoneWriter.geometryText(settings: settings))\(CFDRefinementBox.geometryText(settings: settings))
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
                    }\(internalFlow.map(CFDInternalFlowWriter.snappyRefinement) ?? "")
                }\(CFDZoneWriter.refinementText(settings: settings))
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
                }\(CFDRefinementBox.regionsText(settings: settings))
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
            \(settings.wallLayers.dictText(settings: settings, bodyKey: bodyKey(settings)))
            nGrow 0;

            featureAngle \(settings.wallLayers.mode == .targetYPlus ? 120 : 60);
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
            nRelaxedIter \(settings.wallLayers.mode == .targetYPlus ? 0 : 20);
        }

        meshQualityControls
        {
            #include "meshQualityDict"

            // Layer addition switches to these after nRelaxedIter iterations;
            // without the sub-dictionary snappyHexMesh aborts there.
            relaxed
            {
                \(settings.wallLayers.relaxedQualityText)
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

    /// Steady cases also get this fallback next to `fvSolution`: classic
    /// SIMPLE with the heavy under-relaxation earlier versions always used.
    /// `OpenFOAMSolverPipeline` swaps it in and restarts once when the fast
    /// SIMPLEC settings diverge; cases without it (box channel) never retry.
    static let robustFvSolutionFileName = "fvSolution.kernfield-robust"
    static let robustFvSchemesFileName = "fvSchemes.kernfield-robust"

    /// Steady runs stop once the forces have settled instead of running to the
    /// iteration limit: over the last `window` iterations (and after at least
    /// `minIterations`) the Cd band and the Cl band must each stay within
    /// `tolerance` × max(|mean Cd|, 0.001) (Cl: of max(|mean Cl|, that)).
    /// The solver script watches `postProcessing/forceCoeffs1` in the VM and
    /// sets `stopAt writeNow` (see OpenFOAMSolverPipeline.forceConvergenceWatcher).
    static let forceConvergenceFileName = "kernfield-convergence"
    static let forceConvergenceWindow = 100
    static let forceConvergenceMinIterations = 200
    static let forceConvergenceTolerance = 0.005

    static func forceConvergenceText(minIterations: Int = forceConvergenceMinIterations) -> String {
        """
        window \(forceConvergenceWindow)
        minIterations \(max(minIterations, forceConvergenceWindow))
        tolerance \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(forceConvergenceTolerance))

        """
    }

    /// Rewrites the watcher's minimum in an existing case (run start); cases
    /// without the convergence file (transient, box channel) stay untouched.
    static func updateForceConvergenceMinimum(casePath: String, minIterations: Int) throws {
        let url = URL(fileURLWithPath: casePath)
            .appendingPathComponent("system")
            .appendingPathComponent(forceConvergenceFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try forceConvergenceText(minIterations: minIterations).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Linear-solver iteration caps. A diverged pressure solve otherwise runs
    /// the default 1000 GAMG iterations per step before the NaN even reaches
    /// the log (Benchy tests 3/4/8: 40 s–3 min per step, up to 3.7 h in total).
    static let pressureMaxIterations = 200
    static let transportMaxIterations = 50

    private func fvSchemesText(for settings: SimulationSettings) -> String {
        Self.fvSchemesText(transient: settings.solver.isTransient, robust: false)
    }

    /// Steady fast profile: second-order `linearUpwind` for U on the limited
    /// gradient (the motorBike setting); turbulence stays upwind. Transient
    /// cases and the robust fallback keep first-order upwind everywhere.
    static func fvSchemesText(transient: Bool, robust: Bool) -> String {
        // "bounded" subtracts the continuity error, which is only right for
        // steady solves. snappy meshes reach non-orthogonality ~65°, where the
        // full correction feeds back into the pressure solve: transient runs
        // keep half of it, steady runs a third (the motorBike setting), which
        // needs no non-orthogonal corrector loop and so saves one pressure
        // solve per iteration.
        let convection = transient ? "" : "bounded"
        let nonOrthogonal = transient ? "limited corrected 0.5" : "limited corrected 0.33"
        let velocityScheme = transient || robust ? "Gauss upwind" : "Gauss linearUpwind grad(U)"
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
            default         \(transient ? "Euler" : "steadyState");
        }

        gradSchemes
        {
            default         Gauss linear;
            // Limited gradients keep turbulence production and the explicit
            // stress term finite in the few skewed cells snappy leaves behind.
            grad(U)         cellLimited Gauss linear 1;
            grad(k)         cellLimited Gauss linear 1;
            grad(omega)     cellLimited Gauss linear 1;
            grad(epsilon)   cellLimited Gauss linear 1;
            grad(nuTilda)   cellLimited Gauss linear 1;
        }

        divSchemes
        {
            default         none;
            div(phi,U)      \(convection) \(velocityScheme);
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
        Self.fvSolutionText(solver: settings.solver, robust: false, hasMonitors: settings.hasConvergenceMonitors)
    }

    /// `robust` only changes steady (SIMPLE) cases:
    /// - fast (default): SIMPLEC (`consistent yes`), U 0.8 / turbulence 0.7,
    ///   no pressure relaxation, no non-orthogonal corrector, and a potential-
    ///   flow start field (`potentialFlow` makes the solver run potentialFoam).
    ///   Converges in a fraction of the iterations of plain SIMPLE.
    /// - robust: the previous plain SIMPLE with p 0.2 / U 0.3, one
    ///   non-orthogonal corrector and a uniform start field.
    static func fvSolutionText(solver: SolverType, robust: Bool, hasMonitors: Bool = false) -> String {
        let pressureMaxIter = Self.pressureMaxIterations
        let transportMaxIter = Self.transportMaxIterations
        // p's normalised residual on snappy meshes rarely drops below 1e-3
        // while forces have long settled; 1e-4 there only ran the full count.
        // Radiator flow, duct pressure and rotor torque still drift at these
        // residuals; there the watcher of the monitored values ends the run.
        let (pressureLimit, transportLimit) = hasMonitors ? ("1e-6", "1e-6") : ("1e-3", "1e-4")
        let residualControl = """
                residualControl
                {
                    p \(pressureLimit);
                    U \(transportLimit);
                    "(k|omega|epsilon|nuTilda)" \(transportLimit);
                }
            """
        let algorithm: String
        switch solver {
        case .simpleFoam where robust:
            algorithm = """
            SIMPLE
            {
                nNonOrthogonalCorrectors 1;
                consistent no;
            \(residualControl)
            }
            relaxationFactors
            {
                fields { p 0.2; }
                equations { U 0.3; k 0.3; omega 0.3; epsilon 0.3; nuTilda 0.3; }
            }
            """
        case .simpleFoam:
            algorithm = """
            SIMPLE
            {
                nNonOrthogonalCorrectors 0;
                consistent yes;
            \(residualControl)
            }
            relaxationFactors
            {
                equations { U 0.8; k 0.7; omega 0.7; epsilon 0.7; nuTilda 0.7; }
            }

            // Start field: potentialFoam solves for Phi before the first iteration.
            potentialFlow
            {
                nNonOrthogonalCorrectors 3;
            }
            """
        case .pimpleFoam where robust:
            // Fallback: more outer and non-orthogonal correctors per step;
            // the pipeline also halves maxCo in controlDict.
            algorithm = """
            PIMPLE
            {
                nOuterCorrectors 3;
                nCorrectors 2;
                nNonOrthogonalCorrectors 2;
            }
            """
        case .icoFoam where robust:
            algorithm = """
            PISO
            {
                nCorrectors 3;
                nNonOrthogonalCorrectors 2;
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
        let potentialSolver = solver == .simpleFoam && !robust ? """

                Phi
                {
                    solver          GAMG;
                    smoother        GaussSeidel;
                    tolerance       1e-6;
                    relTol          0.01;
                    maxIter         \(pressureMaxIter);
                }

            """ : "\n"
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
                tolerance       1e-6;
                relTol          0.05;
                smoother        GaussSeidel;
                maxIter         \(pressureMaxIter);
            }

            U
            {
                solver          smoothSolver;
                smoother        symGaussSeidel;
                tolerance       1e-7;
                relTol          0.1;
                maxIter         \(transportMaxIter);
            }

            "(k|omega|epsilon|nuTilda)"
            {
                solver          smoothSolver;
                smoother        symGaussSeidel;
                tolerance       1e-7;
                relTol          0.1;
                maxIter         \(transportMaxIter);
            }
        \(potentialSolver)
            // Transient solvers (PIMPLE/PISO) look up "<field>Final" for the last corrector.
            pFinal
            {
                solver          GAMG;
                tolerance       1e-6;
                relTol          0;
                smoother        GaussSeidel;
                maxIter         \(pressureMaxIter);
            }

            "(U|k|omega|epsilon|nuTilda)Final"
            {
                solver          smoothSolver;
                smoother        symGaussSeidel;
                tolerance       1e-7;
                relTol          0;
                maxIter         \(transportMaxIter);
            }
        }

        \(algorithm)
        """
    }

}
