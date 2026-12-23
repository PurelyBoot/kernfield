//
//  STEPForCAD.swift
//  Kernfield - Open Engineering Workbench
//
//  Turns a STEP file into bodies of the CAD feature history.
//

import Foundation

enum STEPForCAD {
    /// More bodies than this stay one feature; the timeline would be unusable.
    static let maximumSeparateBodies = 250

    enum Failure: LocalizedError {
        case tooLarge(Int64)
        case noSolid

        var errorDescription: String? {
            switch self {
            case .tooLarge(let bytes):
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                return L("\(size) is too large to edit in CAD, because every change is computed again. Leave out parts in the import first.")
            case .noSolid:
                return L("The STEP file contains no closed solid, only surfaces. CAD needs solids.")
            }
        }
    }

    /// Copies the STEP (only the selected parts) into the project and returns
    /// one imported-body feature per solid.
    static func prepare(
        masterURL: URL, bundleURL: URL, displayName: String, selection: STEPAssemblySelection?, partNames: [String],
        unitScale: Double, cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws -> [CADFeature] {
        let manager = FileManager.default
        let folder = bundleURL.appendingPathComponent(WorkbenchModel.cadImportFolder, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = ProjectExportNaming.nextVersionedURL(directory: folder, stem: ProjectExportNaming.sanitizeStem(displayName), ext: "step")
        do {
            if let selection {
                progress?(STEPImportProgress(phase: .selectingParts))
                try OCCSTEPTessellator.writeSelectedSTEP(masterURL: masterURL, selection: selection, to: target, cancellation: cancellation, progress: progress)
            } else {
                progress?(STEPImportProgress(phase: .copying))
                try manager.copyItem(at: masterURL, to: target)
            }
            try cancellation?.throwIfCancelled()
            let bytes = STEPImportLimits.fileSize(target)
            guard bytes < STEPImportLimits.largeAssemblyBytes else { throw Failure.tooLarge(bytes) }
            progress?(STEPImportProgress(phase: .readingCAD))
            let count = try OpenCASCADEBRepService.cacheImportedBodies(stepURL: target, cancellation: cancellation)
            guard count > 0 else { throw Failure.noSolid }
            return features(count: count, displayName: displayName, partNames: partNames,
                            path: "\(WorkbenchModel.cadImportFolder)/\(target.lastPathComponent)", unitScale: unitScale)
        } catch {
            try? manager.removeItem(at: target)
            try? manager.removeItem(at: OpenCASCADEBRepService.bodyCacheURL(for: target))
            throw error
        }
    }

    static func features(count: Int, displayName: String, partNames: [String], path: String, unitScale: Double) -> [CADFeature] {
        let separate = count <= maximumSeparateBodies
        return (0..<(separate ? count : 1)).map { index in
            var feature = CADFeature.primitive(.importedBody)
            let part = partNames.count == count ? partNames[index].trimmingCharacters(in: .whitespaces) : ""
            if count == 1 || !separate {
                feature.name = displayName
            } else {
                // Some programs only number their bodies.
                feature.name = part.isEmpty || part.hasPrefix("=>") || Int(part) != nil ? L("\(displayName) · body \(index + 1)") : part
            }
            feature.sourcePath = path
            if separate { feature.parameters["solid"] = Double(index) }
            if abs(unitScale - 1) > 1e-9 { feature.parameters["scale"] = unitScale }
            return feature
        }
    }
}
