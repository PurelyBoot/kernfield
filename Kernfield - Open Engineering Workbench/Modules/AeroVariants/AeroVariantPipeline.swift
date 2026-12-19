//
//  AeroVariantPipeline.swift
//  Kernfield - Open Engineering Workbench
//
//  Handoff from variant STLs to the existing CFD case builder and the
//  Optimization design table (docs/AERO_VARIANTS.md §3 / §6). Does not run
//  the solver — that stays with the OpenFOAM queue — but writes a case per
//  variant with the freestream from the study and can ingest forceCoeffs
//  once a run finishes.
//

import Foundation

enum AeroVariantPipelineError: LocalizedError, Equatable {
    case noVariants
    case validationFailed(variant: String, message: String)
    case missingSTL

    var errorDescription: String? {
        switch self {
        case .noVariants: return L("The study has no variants to prepare.")
        case .validationFailed(let variant, let message):
            return L("Variant '\(variant)' is invalid: \(message)")
        case .missingSTL: return L("Variant STL is missing — write the geometry before creating a CFD case.")
        }
    }
}

/// One variant after STL materialisation (and optionally after case creation).
struct AeroVariantPreparedCase: Sendable {
    var variantId: UUID
    var variantName: String
    var stlURL: URL
    var geometryFingerprint: String
    var volumeMm3: Double
    var evaluation: AeroVariantEvaluation
    var boundingBox: STLBoundingBox
    var caseURL: URL?
}

enum AeroVariantPipeline {
    /// Folder name under the workspace that holds variant STLs.
    static let geometryFolderName = "variants"

    /// Map study freestream onto a CFD settings template (velocity, density, AoA
    /// is applied to the case STL afterwards via `CFDStudyGeometry`).
    static func cfdSettings(from study: AeroVariantStudy, base: CFDAnalysisSettings = .standard) -> CFDAnalysisSettings {
        var settings = base
        settings.caseKind = .externalFlow
        settings.flowConfiguration = .external
        settings.inletVelocity = max(study.flowVelocityMps, 1e-6)
        settings.groundVelocity = settings.inletVelocity
        if study.flowDensityKgM3 > 0 {
            settings.fluid = .custom
            settings.fluidDensity = study.flowDensityKgM3
        }
        let box = stlBoundingBox(study.baseBounds)
        settings.characteristicLengthMetres = CharacteristicLengthCalculator.streamwiseLength(
            for: box, flowDirection: settings.flowDirection)
        settings.characteristicLengthSource = .automaticStreamwise
        return settings
    }

    /// Writes one binary STL (+ voxel sidecar) per valid variant, lightest first.
    static func writeVariantSTLs(
        study: AeroVariantStudy,
        base: VoxelSolid,
        to directory: URL
    ) throws -> [AeroVariantPreparedCase] {
        guard !study.variants.isEmpty else { throw AeroVariantPipelineError.noVariants }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let evaluations = AeroVariantModel.evaluateAll(study)
        let ranked = AeroVariantModel.rankedByMassDelta(evaluations)
        var prepared: [AeroVariantPreparedCase] = []
        prepared.reserveCapacity(ranked.count)

        for evaluation in ranked {
            guard let variant = study.variants.first(where: { $0.id == evaluation.variantId }) else { continue }
            if let error = evaluation.issues.first(where: { $0.severity == .error }) {
                throw AeroVariantPipelineError.validationFailed(variant: variant.name, message: error.message)
            }
            let fileName = CaseNameUtility.sanitizedCaseName(variant.name) + ".stl"
            let url = directory.appendingPathComponent(fileName)
            let (geometry, sha) = try AeroVariantGeometry.writeSTL(variant, base: base, to: url)
            _ = try? VoxelSolidStore.write(geometry.solid, nextToSTL: url)
            let box = meshBoundingBox(geometry.mesh)
            prepared.append(AeroVariantPreparedCase(
                variantId: variant.id,
                variantName: variant.name,
                stlURL: url,
                geometryFingerprint: sha,
                volumeMm3: geometry.volumeMm3,
                evaluation: evaluation,
                boundingBox: box,
                caseURL: nil))
        }
        return prepared
    }

    /// Wind-tunnel box of one variant. With the half model it is cut at the
    /// body's mid-plane, as in the CFD module: the case marks that face as a
    /// symmetry plane and halves the reference area, so meshing the full box
    /// would solve the whole body against half the area (doubled Cd/Cl).
    static func variantDomain(for body: STLBoundingBox, settings cfd: CFDAnalysisSettings) -> ComputationalDomain {
        let full = DomainCalculator.calculate(
            for: body,
            flowDirection: cfd.flowDirection,
            upDirection: cfd.effectiveUpDirection,
            groundMode: cfd.groundMode,
            sizing: cfd.domainSizing)
        return cfd.solvedDomain(full, body: body)
    }

    /// Builds an OpenFOAM case per prepared STL. Applies study AoA to the case body.
    static func createCFDCases(
        prepared: inout [AeroVariantPreparedCase],
        study: AeroVariantStudy,
        macOpenFOAMPath: String,
        settings: CFDAnalysisSettings? = nil,
        caseBuilder: CaseBuilder = CaseBuilder()
    ) throws {
        let cfd = settings ?? cfdSettings(from: study)
        let sim = cfd.asSimulationSettings()
        for index in prepared.indices {
            guard FileManager.default.fileExists(atPath: prepared[index].stlURL.path) else {
                throw AeroVariantPipelineError.missingSTL
            }
            let caseName = CaseNameUtility.sanitizedCaseName(
                "\(study.name)_\(prepared[index].variantName)")
            let domain = variantDomain(for: prepared[index].boundingBox, settings: cfd)
            let caseURL = try caseBuilder.createCase(
                caseName: caseName,
                macOpenFOAMPath: macOpenFOAMPath,
                stlPath: prepared[index].stlURL.path,
                settings: sim,
                domain: domain,
                boundingBox: prepared[index].boundingBox)
            if study.angleOfAttackDegrees != 0 {
                try CFDStudyGeometry.rotateCaseSTL(
                    caseURL: caseURL,
                    angleOfAttackDegrees: study.angleOfAttackDegrees,
                    flowDirection: cfd.flowDirection,
                    upDirection: cfd.effectiveUpDirection)
            }
            prepared[index].caseURL = caseURL
        }
    }

    /// Writes STLs, creates CFD cases, and refreshes `study.results` provenance.
    @discardableResult
    static func prepare(
        study: inout AeroVariantStudy,
        base: VoxelSolid,
        workspace: URL,
        macOpenFOAMPath: String,
        settings: CFDAnalysisSettings? = nil
    ) throws -> [AeroVariantPreparedCase] {
        let geometryDir = workspace.appendingPathComponent(geometryFolderName, isDirectory: true)
        var prepared = try writeVariantSTLs(study: study, base: base, to: geometryDir)
        try createCFDCases(
            prepared: &prepared,
            study: study,
            macOpenFOAMPath: macOpenFOAMPath,
            settings: settings)
        study.results = prepared.map { item in
            AeroVariantResult(
                variantId: item.variantId,
                status: .queued,
                stlPath: item.stlURL.path,
                geometryFingerprint: item.geometryFingerprint,
                volumeMm3: item.volumeMm3,
                cfdCasePath: item.caseURL?.path)
        }
        return prepared
    }

    /// Fills Cd/Cl/drag on matching results when `postProcessing/forceCoeffs*` exists.
    static func ingestForceCoeffs(
        study: inout AeroVariantStudy,
        settings: CFDAnalysisSettings,
        boundingBoxes: [UUID: STLBoundingBox] = [:]
    ) {
        let reader = ForceCoeffsReader()
        let sim = settings.asSimulationSettings()
        for index in study.results.indices {
            guard let path = study.results[index].cfdCasePath else { continue }
            let box = boundingBoxes[study.results[index].variantId]
            switch reader.readLatest(from: path, settings: sim, boundingBox: box) {
            case .success(let coeffs):
                study.results[index].cd = coeffs.cd
                study.results[index].cl = coeffs.cl
                study.results[index].dragForceNewtons = coeffs.dragForce
                study.results[index].status = .done
                study.results[index].message = nil
            case .failure(let error):
                // No coefficients yet is normal before a solve; keep queued.
                if let known = error as? ForceCoeffsReaderError,
                   known == .postProcessingMissing || known == .coefficientFileMissing {
                    continue
                }
                study.results[index].status = .failed
                study.results[index].message = error.localizedDescription
            }
        }
    }

    /// Discrete designs for the Optimization module: one row per variant, with
    /// mass/volume from the geometric evaluation and CFD metrics when present.
    static func optimizationStudy(from study: AeroVariantStudy) -> OptimizationStudy {
        let evaluations = Dictionary(
            uniqueKeysWithValues: AeroVariantModel.evaluateAll(study).map { ($0.variantId, $0) })
        let results = Dictionary(
            uniqueKeysWithValues: study.results.map { ($0.variantId, $0) })
        let designs: [OptimizationDesign] = study.variants.enumerated().map { index, variant in
            var design = OptimizationDesign(
                index: index + 1,
                values: [
                    "variantIndex": Double(index),
                    "addedVolumeMm3": variant.addedVolumeMm3,
                    "removedVolumeMm3": variant.removedVolumeMm3,
                ])
            if let evaluation = evaluations[variant.id] {
                design.metrics[.mass] = evaluation.massKg
                design.metrics[.volume] = evaluation.volumeMm3 / 1_000 // cm³
            }
            if let result = results[variant.id] {
                design.status = optimizationStatus(result.status)
                design.cfdCasePath = result.cfdCasePath
                design.message = result.message
                if let cd = result.cd { design.metrics[.cd] = cd }
                if let cl = result.cl { design.metrics[.cl] = cl }
                if let drag = result.dragForceNewtons { design.metrics[.dragForce] = drag }
            }
            return design
        }
        return OptimizationStudy(
            name: study.name,
            variables: [
                OptimizationVariable(
                    parameterName: "variantIndex",
                    lower: 0,
                    upper: Double(max(study.variants.count - 1, 0)),
                    levels: max(study.variants.count, 2)),
            ],
            objectives: [
                OptimizationObjective(metric: .mass, maximize: false),
                OptimizationObjective(metric: .cd, maximize: false),
            ],
            designs: designs)
    }

    private static func optimizationStatus(_ status: AeroVariantStatus) -> OptimizationDesign.Status {
        switch status {
        case .queued: return .queued
        case .running: return .running
        case .done: return .done
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    static func stlBoundingBox(_ box: AeroBox) -> STLBoundingBox {
        STLBoundingBox(
            minX: box.min.x, maxX: box.max.x,
            minY: box.min.y, maxY: box.max.y,
            minZ: box.min.z, maxZ: box.max.z)
    }

    static func meshBoundingBox(_ mesh: STLMesh) -> STLBoundingBox {
        mesh.boundingBox
    }
}
