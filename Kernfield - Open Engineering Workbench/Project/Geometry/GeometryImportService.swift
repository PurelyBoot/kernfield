//
//  GeometryImportService.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import UniformTypeIdentifiers

enum GeometryImportError: LocalizedError {
    case cancelled
    case unsupportedFormat(String)
    case copyFailed(String)
    case reconstructionFailed(String)
    case stepTessellationUnavailable(String)
    case meshTooLarge(triangles: Int, limit: Int)
    case emptySTEPSelection
    case incompleteSTEP(name: String, bytes: Int64)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return L("Import cancelled.")
        case .unsupportedFormat(let ext):
            return L("Unsupported geometry format .\(ext). Supported: STEP, STL, G-code, Prusa bgcode.")
        case .copyFailed(let detail):
            return L("Could not import geometry: \(detail)")
        case .reconstructionFailed(let detail):
            return L("Toolpath reconstruction failed: \(detail)")
        case .stepTessellationUnavailable(let detail):
            return L("STEP was stored as the master geometry, but its working mesh could not be created: \(detail)")
        case .meshTooLarge(let triangles, let limit):
            return String(
                format: L("The work mesh would have %@ triangles (limit %@). Choose a coarser quality or a larger max edge length."),
                triangles.formatted(), limit.formatted()
            )
        case .emptySTEPSelection:
            return L("No part of the STEP assembly is selected for the work mesh.")
        case .incompleteSTEP(let name, let bytes):
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return L("“\(name)” is incomplete: the file stops after \(size) and its end is missing. The export, copy or download was probably interrupted. Export or download the file again.")
        }
    }
}

struct ImportedGeometry: Sendable {
    var sourceURL: URL
    var storedURL: URL
    var relativePath: String
    var formatHint: String
    var boundingBox: STLBoundingBox
    var triangleCount: Int
    /// Extra status line for toolpath imports (layers, nozzle, …).
    var detailSummary: String? = nil
    /// Prebuilt solid for FEM / topo (bgcode path); optional.
    var voxelSolid: VoxelSolid? = nil
    /// Relative path of `.voxels.json` sidecar inside the project bundle.
    var voxelRelativePath: String? = nil
    /// Copy of the G-code / BGCode the part was reconstructed from.
    var toolpathRelativePath: String? = nil
    /// Exact CAD source retained in the project; nil for STL/toolpath imports.
    var masterRelativePath: String? = nil
    /// Parts left out / mirrored when the work mesh was built from the STEP.
    var stepAssemblySelection: STEPAssemblySelection? = nil
    /// Where a print lies on the part it was made from.
    var printAlignment: PrintAlignment? = nil
    /// Size of the print relative to the part it was laid onto.
    var printScale = 1.0
}

/// In-flight STEP import: master stored, draft preview tessellated, awaiting scale/quality.
struct PendingSTEPImport: Equatable, Sendable {
    var sourceURL: URL
    var masterURL: URL
    var masterRelativePath: String
    var previewSTLURL: URL
    var previewRelativePath: String
    var previewBoundingBox: STLBoundingBox
    var previewTriangleCount: Int
    var unitScale: Double
    var characteristicLengthMaxMillimetres: Double
    var preset: STEPTessellationPreset
    /// Size of the STEP master; large assemblies start at a coarser quality.
    var masterBytes: Int64 = 0
    /// Assembly tree read by OpenCASCADE; `previewSTLURL` then holds one
    /// coarse mesh per part in tree order. Nil without OpenCASCADE.
    var assembly: STEPAssemblyStructure? = nil
    /// Written by the CAD studio: its scale is known, and it was edited already.
    var isFromCAD = false
    /// Parts the user leaves out or mirrors before the work mesh is built.
    var selection = STEPAssemblySelection()

    var isLargeAssembly: Bool { masterBytes >= STEPImportLimits.largeAssemblyBytes }

    var options: STEPTessellationOptions {
        var base = preset.options
        base.unitScale = unitScale
        base.characteristicLengthMaxMillimetres = characteristicLengthMaxMillimetres
        return base
    }

    var scaledPreviewSizeMillimetres: String {
        let s = unitScale
        let box = previewBoundingBox
        return String(
            format: L("%.1f × %.1f × %.1f mm (after ×%.4g)"),
            box.length * s,
            box.width * s,
            box.height * s,
            s
        )
    }
}

/// Why a STEP import leaves out the CAD-face catalog (picks then fall back
/// to triangle regions).
enum STEPImportFaceCatalogSkip: LocalizedError {
    case largeAssembly
    case tooManyTriangles(Int)

    var errorDescription: String? {
        switch self {
        case .largeAssembly:
            return L("skipped for large assemblies")
        case .tooManyTriangles(let count):
            return String(format: L("skipped above %@ triangles (mesh has %@)"),
                          STEPImportLimits.faceCatalogMaximumTriangles.formatted(), count.formatted())
        }
    }
}

struct GeometryImportService {
    private let analyzer = STLAnalyzer()
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Split the stored STL work mesh of a STEP or STL import. The original
    /// source remains on disk; parts are independent mesh references because a
    /// tessellated component is not an exact STEP B-rep.
    func separateObjects(in reference: GeometryReference, bundleURL: URL) throws -> [GeometryReference] {
        guard reference.formatHint == "step" || reference.formatHint == "stl" else {
            throw GeometryImportError.unsupportedFormat(reference.formatHint ?? "unknown")
        }
        let source = reference.relativePath.hasPrefix("/")
            ? URL(fileURLWithPath: reference.relativePath)
            : bundleURL.appendingPathComponent(reference.relativePath)
        let components = STLObjectSeparator.separate(try analyzer.parseSTL(at: source.path))
        guard components.count > 1 else { return [] }
        let directory = try ProjectExportNaming.geometryDirectory(projectBundleURL: bundleURL)
        let stem = ProjectExportNaming.sanitizeStem(source.deletingPathExtension().lastPathComponent)
        var written: [URL] = []
        do {
            for (index, component) in components.enumerated() {
                let destination = ProjectExportNaming.nextVersionedURL(
                    directory: directory, stem: "\(stem)_object_\(index + 1)", ext: "stl"
                )
                try STLMeshPrep.writeBinarySTL(mesh: component, to: destination)
                written.append(destination)
            }
        } catch {
            for url in written { try? fileManager.removeItem(at: url) }
            throw error
        }
        return written.enumerated().map { index, url in
            GeometryReference(
                displayName: L("\(reference.displayName) · Object \(index + 1)"),
                relativePath: relativePath(of: url, bundleURL: bundleURL),
                formatHint: "stl"
            )
        }
    }

    func pickGeometryFile(allowedExtensions: [String]? = nil) throws -> URL? {
        let panel = NSOpenPanel()
        panel.title = allowedExtensions == nil ? L("Select geometry") : L("Select 3D-print toolpath")
        panel.message = L("STEP is retained as the exact master geometry; Kernfield generates an STL work mesh for current solvers.")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        if let last = UserDefaults.standard.string(forKey: "Kernfield.lastGeometryDirectory") {
            panel.directoryURL = URL(fileURLWithPath: last)
        }

        // STEP/STP and BGCode have no dependable Finder UTI. Keep the picker
        // open and validate the selected extension below instead of hiding files.
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let supported = allowedExtensions ?? ["step", "stp", "stl", "gcode", "bgcode"]
        guard supported.contains(url.pathExtension.lowercased()) else {
            throw GeometryImportError.unsupportedFormat(url.pathExtension.isEmpty ? "unknown" : url.pathExtension)
        }
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "Kernfield.lastGeometryDirectory")
        return url
    }

    func importGeometry(
        from sourceURL: URL,
        intoProjectBundle bundleURL: URL?
    ) throws -> ImportedGeometry {
        let ext = sourceURL.pathExtension.lowercased()
        switch ext {
        case "stl":
            return try importSTL(from: sourceURL, intoProjectBundle: bundleURL)
        case "gcode", "bgcode":
            return try importToolpath(from: sourceURL, intoProjectBundle: bundleURL)
        case "step", "stp":
            return try importSTEP(from: sourceURL, intoProjectBundle: bundleURL)
        default:
            throw GeometryImportError.unsupportedFormat(ext.isEmpty ? "unknown" : ext)
        }
    }

    /// Keeps the B-rep STEP file as project truth and produces an STL work mesh.
    /// Pass `options` for unit scale + surface size; default is fine tessellation.
    func importSTEP(
        from sourceURL: URL,
        intoProjectBundle bundleURL: URL?,
        options: STEPTessellationOptions = .fine,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws -> ImportedGeometry {
        let ext = sourceURL.pathExtension.lowercased()
        guard ext == "step" || ext == "stp" else { throw GeometryImportError.unsupportedFormat(ext) }
        try STEPImportLimits.requireCompleteSTEP(at: sourceURL)
        let masterURL = try store(fileAt: sourceURL, intoProjectBundle: bundleURL)
        return try tessellateSTEPMaster(
            masterURL: masterURL,
            sourceURL: sourceURL,
            intoProjectBundle: bundleURL,
            options: options,
            stemHint: sourceURL.deletingPathExtension().lastPathComponent,
            cancellation: cancellation,
            progress: progress
        )
    }

    /// Store STEP master and build a coarse preview mesh for the scale / quality
    /// sheet. Runs for minutes on a vehicle assembly: call it off the main
    /// thread. A cancel or failure removes the master copy again, so an
    /// aborted import leaves no 400 MB orphan in the project.
    func beginSTEPImport(
        from sourceURL: URL,
        intoProjectBundle bundleURL: URL?,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil,
        previewOptions: STEPTessellationOptions = .importPreview
    ) throws -> PendingSTEPImport {
        let ext = sourceURL.pathExtension.lowercased()
        guard ext == "step" || ext == "stp" else { throw GeometryImportError.unsupportedFormat(ext) }
        progress?(STEPImportProgress(phase: .copying))
        try cancellation?.throwIfCancelled()
        try STEPImportLimits.requireCompleteSTEP(at: sourceURL)
        let masterURL = try store(fileAt: sourceURL, intoProjectBundle: bundleURL)
        let directory = try geometryDirectory(bundleURL: bundleURL)
        let stem = ProjectExportNaming.sanitizeStem(sourceURL.deletingPathExtension().lastPathComponent)
        let previewURL = ProjectExportNaming.nextVersionedURL(
            directory: directory,
            stem: "\(stem)_preview",
            ext: "stl"
        )
        let mesh: STLMesh
        var assembly: STEPAssemblyStructure?
        do {
            // OpenCASCADE reads the product structure with a coarse mesh per
            // part, so parts can be left out before the work mesh is built.
            if OCCSTEPTessellator.drawExecutable() != nil {
                do {
                    assembly = try OCCSTEPTessellator.readStructure(
                        masterURL: masterURL, previewSTL: previewURL,
                        cancellation: cancellation, progress: progress
                    )
                } catch GeometryImportError.cancelled {
                    throw GeometryImportError.cancelled
                } catch {
                    assembly = nil
                }
            }
            if assembly == nil {
                try GmshSTEPConverter.tessellatePreferringLocal(
                    masterURL: masterURL,
                    outputSTL: previewURL,
                    options: previewOptions,
                    cancellation: cancellation,
                    progress: progress
                )
            }
            try cancellation?.throwIfCancelled()
            progress?(STEPImportProgress(phase: .loadingMesh))
            mesh = try analyzer.parseSTL(at: previewURL.path)
        } catch {
            try? fileManager.removeItem(at: previewURL)
            try? fileManager.removeItem(at: masterURL)
            if case GeometryImportError.cancelled = error { throw error }
            throw GeometryImportError.stepTessellationUnavailable(error.localizedDescription)
        }
        let suggested = STEPTessellationOptions.suggestedUnitScale(for: mesh.boundingBox)
        let masterBytes = STEPImportLimits.fileSize(masterURL)
        let preset = STEPTessellationOptions.suggestedPreset(forSTEPBytes: masterBytes)
        return PendingSTEPImport(
            sourceURL: sourceURL,
            masterURL: masterURL,
            masterRelativePath: relativePath(of: masterURL, bundleURL: bundleURL),
            previewSTLURL: previewURL,
            previewRelativePath: relativePath(of: previewURL, bundleURL: bundleURL),
            previewBoundingBox: mesh.boundingBox,
            previewTriangleCount: mesh.triangleCount,
            unitScale: suggested,
            characteristicLengthMaxMillimetres: preset.options.characteristicLengthMaxMillimetres,
            preset: preset,
            masterBytes: masterBytes,
            assembly: assembly
        )
    }

    /// Final work-mesh tessellation after the user confirms scale / quality.
    func finishSTEPImport(
        pending: PendingSTEPImport,
        intoProjectBundle bundleURL: URL?,
        options: STEPTessellationOptions,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws -> ImportedGeometry {
        let imported = try tessellateSTEPMaster(
            masterURL: pending.masterURL,
            sourceURL: pending.sourceURL,
            intoProjectBundle: bundleURL,
            options: options,
            selection: pending.assembly == nil ? nil : pending.selection,
            stemHint: pending.sourceURL.deletingPathExtension().lastPathComponent,
            cancellation: cancellation,
            progress: progress
        )
        // The preview is the finer, part-by-part picture of the STEP: keep it
        // as display surface next to the work mesh. Without it the views show the work mesh.
        if let structure = pending.assembly, let meshURL = Optional(imported.storedURL),
           let surface = try? STEPDisplaySurface.make(structure: structure, selection: pending.selection, unitScale: options.unitScale),
           surface.matches(imported.boundingBox) {
            try? surface.write(to: STEPDisplaySurface.url(forSTL: meshURL))
        }
        // Drop the draft preview STL — the work mesh replaces it in the project.
        try? fileManager.removeItem(at: pending.previewSTLURL)
        return imported
    }

    /// Re-tessellate an existing STEP master (e.g. finer mesh or different unit scale).
    func retessellateSTEPMaster(
        masterURL: URL,
        intoProjectBundle bundleURL: URL?,
        displayStem: String,
        options: STEPTessellationOptions,
        selection: STEPAssemblySelection? = nil,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws -> ImportedGeometry {
        try tessellateSTEPMaster(
            masterURL: masterURL,
            sourceURL: masterURL,
            intoProjectBundle: bundleURL,
            options: options,
            selection: selection,
            stemHint: displayStem,
            cancellation: cancellation,
            progress: progress
        )
    }

    private func tessellateSTEPMaster(
        masterURL: URL,
        sourceURL: URL,
        intoProjectBundle bundleURL: URL?,
        options: STEPTessellationOptions,
        selection: STEPAssemblySelection? = nil,
        stemHint: String,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws -> ImportedGeometry {
        let directory = try geometryDirectory(bundleURL: bundleURL)
        let stem = ProjectExportNaming.sanitizeStem(stemHint)
        let meshURL = ProjectExportNaming.nextVersionedURL(directory: directory, stem: "\(stem)_work", ext: "stl")
        let topologyURL = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-topology-\(UUID().uuidString).msh")
        defer { try? fileManager.removeItem(at: topologyURL) }
        // The ASCII topology mesh of a vehicle assembly is GBs and its face
        // matching needs minutes: large assemblies get the work mesh only.
        let wantsFaceCatalog = STEPImportLimits.fileSize(masterURL) < STEPImportLimits.largeAssemblyBytes
        let activeSelection = selection.flatMap { $0.isEmpty ? nil : $0 }
        let selectedSTEPURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-selection-\(UUID().uuidString).step")
        defer { try? fileManager.removeItem(at: selectedSTEPURL) }
        do {
            if let activeSelection, OCCSTEPTessellator.drawExecutable() != nil,
               OCCSTEPTessellator.shouldUse(
                   forSTEPBytes: STEPImportLimits.fileSize(masterURL), options: options, topologyRequested: wantsFaceCatalog
               ) {
                // Large assembly: OpenCASCADE drops / mirrors and meshes in one run.
                try OCCSTEPTessellator.tessellate(
                    masterURL: masterURL, outputSTL: meshURL, options: options, selection: activeSelection,
                    cancellation: cancellation, progress: progress
                )
            } else {
                var tessellationMaster = masterURL
                if let activeSelection {
                    // Gmsh path (CAD faces, fused bodies): it gets a STEP of
                    // the selected parts that OpenCASCADE writes first.
                    try OCCSTEPTessellator.writeSelectedSTEP(
                        masterURL: masterURL, selection: activeSelection, to: selectedSTEPURL,
                        cancellation: cancellation, progress: progress
                    )
                    tessellationMaster = selectedSTEPURL
                }
                try GmshSTEPConverter.tessellatePreferringLocal(
                    masterURL: tessellationMaster,
                    outputSTL: meshURL,
                    topologyMeshURL: wantsFaceCatalog ? topologyURL : nil,
                    options: options,
                    cancellation: cancellation,
                    progress: progress
                )
            }
            try cancellation?.throwIfCancelled()
            if let triangles = STEPImportLimits.binarySTLTriangleCount(at: meshURL),
               triangles > STEPImportLimits.maximumWorkMeshTriangles {
                throw GeometryImportError.meshTooLarge(triangles: triangles, limit: STEPImportLimits.maximumWorkMeshTriangles)
            }
            progress?(STEPImportProgress(phase: .loadingMesh))
            let mesh = try analyzer.parseSTL(at: meshURL.path)
            try cancellation?.throwIfCancelled()
            var faceDetail = ""
            do {
                guard wantsFaceCatalog else {
                    throw STEPImportFaceCatalogSkip.largeAssembly
                }
                guard mesh.triangleCount <= STEPImportLimits.faceCatalogMaximumTriangles else {
                    throw STEPImportFaceCatalogSkip.tooManyTriangles(mesh.triangleCount)
                }
                guard fileManager.fileExists(atPath: topologyURL.path) else {
                    throw STEPFaceCatalog.MappingError.noFaces
                }
                progress?(STEPImportProgress(phase: .mappingFaces))
                var catalog = try STEPFaceCatalog.build(
                    mshText: String(contentsOf: topologyURL, encoding: .utf8),
                    stlMesh: mesh,
                    meshSHA256: GeometryFingerprint.sha256(at: meshURL)
                )
                catalog.unitScale = options.unitScale
                let catalogData = try JSONEncoder().encode(catalog)
                try catalogData.write(to: STEPFaceCatalog.sidecarURL(forSTL: meshURL), options: .atomic)
                faceDetail = " · \(catalog.faces.count) CAD faces"
                    + (catalog.unmappedSurfaceTags.map { " (\($0.count) unmapped)" } ?? "")
            } catch {
                faceDetail = " · CAD face mapping unavailable: \(error.localizedDescription)"
            }
            let meshRelative = relativePath(of: meshURL, bundleURL: bundleURL)
            let scaleNote = abs(options.unitScale - 1) < 1e-9
                ? L("scale ×1")
                : String(format: L("scale ×%.4g"), options.unitScale)
            return ImportedGeometry(
                sourceURL: sourceURL,
                storedURL: meshURL,
                relativePath: meshRelative,
                formatHint: "step",
                boundingBox: mesh.boundingBox,
                triangleCount: mesh.triangleCount,
                detailSummary: String(
                    format: L("STEP master: %@ · work mesh %d tris · %@ · clmax %.2f mm"),
                    masterURL.lastPathComponent,
                    mesh.triangleCount,
                    scaleNote,
                    options.characteristicLengthMaxMillimetres
                ) + faceDetail + selectionDetail(activeSelection),
                masterRelativePath: relativePath(of: masterURL, bundleURL: bundleURL),
                stepAssemblySelection: activeSelection
            )
        } catch {
            try? fileManager.removeItem(at: meshURL)
            try? fileManager.removeItem(at: STEPFaceCatalog.sidecarURL(forSTL: meshURL))
            if case GeometryImportError.cancelled = error { throw error }
            if case GeometryImportError.meshTooLarge = error { throw error }
            if case GeometryImportError.emptySTEPSelection = error { throw error }
            throw GeometryImportError.stepTessellationUnavailable(error.localizedDescription)
        }
    }

    private func selectionDetail(_ selection: STEPAssemblySelection?) -> String {
        guard let selection else { return "" }
        var parts: [String] = []
        if !selection.excludedPaths.isEmpty {
            parts.append(String(format: L("%d assembly nodes left out"), selection.excludedPaths.count))
        }
        if !selection.mirroredPaths.isEmpty {
            parts.append(String(format: L("%d mirrored across %@"), selection.mirroredPaths.count, selection.mirrorPlane.axis.planeTitle))
        }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: " · ")
    }

    func importSTL(
        from sourceURL: URL,
        intoProjectBundle bundleURL: URL?
    ) throws -> ImportedGeometry {
        let ext = sourceURL.pathExtension.lowercased()
        guard ext == "stl" else {
            throw GeometryImportError.unsupportedFormat(ext.isEmpty ? "unknown" : ext)
        }

        let mesh = try analyzer.parseSTL(at: sourceURL.path)
        let destination = try store(
            fileAt: sourceURL,
            intoProjectBundle: bundleURL
        )

        let relative: String
        if let bundleURL {
            relative = destination.path.replacingOccurrences(of: bundleURL.path + "/", with: "")
        } else {
            relative = destination.path
        }

        return ImportedGeometry(
            sourceURL: sourceURL,
            storedURL: destination,
            relativePath: relative,
            formatHint: "stl",
            boundingBox: mesh.boundingBox,
            triangleCount: mesh.triangleCount
        )
    }

    /// Decodes G-code / Prusa bgcode → voxel solid → STL under geometry/. With `design` the
    /// print is laid onto the part it was made from.
    func importToolpath(
        from sourceURL: URL,
        intoProjectBundle bundleURL: URL?,
        design: STLMesh? = nil,
        contact: [SIMD3<Double>] = []
    ) throws -> ImportedGeometry {
        let ext = sourceURL.pathExtension.lowercased()
        let path = try PrintPathSource.read(sourceURL)

        let reconstructed: GCodeReconstructionResult
        var scale = 1.0
        do {
            var found: GCodeReconstructionResult?
            if let design, let guess = PrintScale.guess(try GCodeToolpathReconstructor.partSegments(path).segments, design: design.boundingBox) {
                let result = try GCodeToolpathReconstructor.reconstruct(path: path, design: design.scaled(by: guess), contact: contact.map { $0 * guess })
                if result.alignment != nil { found = result; scale = guess }
            }
            reconstructed = try found ?? GCodeToolpathReconstructor.reconstruct(path: path, design: design, contact: contact)
        } catch {
            throw GeometryImportError.reconstructionFailed(error.localizedDescription)
        }

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let stlStem = ProjectExportNaming.sanitizeStem("\(baseName)_from_\(ext)")
        let directory = try geometryDirectory(bundleURL: bundleURL)
        let destination = ProjectExportNaming.nextVersionedURL(
            directory: directory,
            stem: stlStem,
            ext: "stl"
        )
        try STLMeshPrep.writeBinarySTL(mesh: reconstructed.mesh, to: destination)

        let voxelURL = try VoxelSolidStore.write(reconstructed.solid, nextToSTL: destination)
        try PrintPathSource.write(reconstructed.alignment?.placement ?? PrintPlacement(), nextToSTL: destination)

        // Keep original toolpath beside the STL for provenance (versioned if needed).
        let sidecarStem = ProjectExportNaming.sanitizeStem(sourceURL.deletingPathExtension().lastPathComponent)
        let sidecar = ProjectExportNaming.nextVersionedURL(
            directory: directory,
            stem: sidecarStem,
            ext: ext
        )
        let keepsToolpath = (try? fileManager.copyItem(at: sourceURL, to: sidecar)) != nil

        let relative: String
        let voxelRelative: String?
        if let bundleURL {
            relative = destination.path.replacingOccurrences(of: bundleURL.path + "/", with: "")
            voxelRelative = voxelURL.path.replacingOccurrences(of: bundleURL.path + "/", with: "")
        } else {
            relative = destination.path
            voxelRelative = voxelURL.path
        }

        let supportNote = reconstructed.excludedSupportSegmentCount > 0 ? L(" · support left out") : ""
        let solid = reconstructed.solid, fill = solid.printed
        let envelope = Double(solid.solidCellCount) * solid.dx * solid.dy * solid.dz
        let summary = String(
            format: L("From .%@ · %d layers of %.2f mm%@%@ · %.1f cm³ plastic in %.1f cm³ (%.0f %% filled) · FEM cells ≈ %.2f mm"),
            ext,
            reconstructed.layerCount,
            reconstructed.layerHeightMm,
            fill?.filamentType.map { " · " + $0 } ?? "",
            supportNote,
            (fill?.depositedVolume ?? envelope) / 1000,
            envelope / 1000,
            min(100, (fill?.depositedVolume ?? envelope) / envelope * 100),
            solid.effectiveCellMillimetres
        )

        return ImportedGeometry(
            sourceURL: sourceURL,
            storedURL: destination,
            relativePath: relative,
            formatHint: ext,
            boundingBox: reconstructed.mesh.boundingBox,
            triangleCount: reconstructed.mesh.triangleCount,
            detailSummary: summary,
            voxelSolid: reconstructed.solid,
            voxelRelativePath: voxelRelative,
            toolpathRelativePath: keepsToolpath ? relativePath(of: sidecar, bundleURL: bundleURL) : nil,
            printAlignment: reconstructed.alignment,
            printScale: scale
        )
    }

    private func geometryDirectory(bundleURL: URL?) throws -> URL {
        let directory: URL
        if let bundleURL {
            directory = bundleURL.appendingPathComponent("geometry", isDirectory: true)
        } else {
            directory = fileManager.temporaryDirectory
                .appendingPathComponent("KernfieldImports", isDirectory: true)
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func relativePath(of url: URL, bundleURL: URL?) -> String {
        guard let bundleURL else { return url.path }
        return url.path.replacingOccurrences(of: bundleURL.path + "/", with: "")
    }

    private func store(fileAt sourceURL: URL, intoProjectBundle bundleURL: URL?) throws -> URL {
        let fileName = sourceURL.lastPathComponent
        let directory = try geometryDirectory(bundleURL: bundleURL)
        do {
            let destination = directory.appendingPathComponent(fileName)
            if fileManager.fileExists(atPath: destination.path) {
                // Keep prior imports; write a versioned sibling instead of overwriting.
                let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
                let ext = URL(fileURLWithPath: fileName).pathExtension
                let versioned = ProjectExportNaming.nextVersionedURL(
                    directory: directory,
                    stem: ProjectExportNaming.sanitizeStem(stem),
                    ext: ext.isEmpty ? "stl" : ext
                )
                try fileManager.copyItem(at: sourceURL, to: versioned)
                return versioned
            }
            try fileManager.copyItem(at: sourceURL, to: destination)
            return destination
        } catch {
            throw GeometryImportError.copyFailed(error.localizedDescription)
        }
    }
}
