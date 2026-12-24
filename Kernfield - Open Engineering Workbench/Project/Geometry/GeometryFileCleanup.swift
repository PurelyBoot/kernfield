//
//  GeometryFileCleanup.swift
//  Kernfield - Open Engineering Workbench
//
//  Files that belong to a removed geometry: work mesh, STEP master, voxel
//  solid, G-code copy and the CAD-face catalog. Only files inside the project's
//  `geometry/` folder that nothing else in the project uses qualify.
//

import Foundation

enum GeometryFileCleanup {
    /// Existing files of `reference` that can go. `remaining` are the
    /// geometries that stay (a re-tessellated part shares its STEP master),
    /// `cadSourcePaths` the STEP files imported CAD bodies are built from.
    static func removableFiles(
        of reference: GeometryReference,
        remaining: [GeometryReference],
        cadSourcePaths: [String],
        bundleURL: URL
    ) -> [URL] {
        let folder = canonical(bundleURL.appendingPathComponent("geometry", isDirectory: true)).path + "/"
        let kept = Set(
            (remaining.flatMap { files(of: $0, bundleURL: bundleURL) }
                + cadSourcePaths.map { resolve($0, bundleURL: bundleURL) })
                .map(fileKey)
        )
        var seen: Set<String> = []
        return files(of: reference, bundleURL: bundleURL).map(canonical).filter { url in
            var isDirectory: ObjCBool = false
            return url.path.hasPrefix(folder)
                && !kept.contains(fileKey(url))
                && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && seen.insert(fileKey(url)).inserted
        }
    }

    private static func files(of reference: GeometryReference, bundleURL: URL) -> [URL] {
        let mesh = resolve(reference.relativePath, bundleURL: bundleURL)
        return [mesh, STEPFaceCatalog.sidecarURL(forSTL: mesh), STEPDisplaySurface.url(forSTL: mesh), PrintPathSource.sidecarURL(forSTL: mesh)]
            + [reference.masterRelativePath, reference.voxelRelativePath, reference.toolpathRelativePath]
                .compactMap { $0 }
                .map { resolve($0, bundleURL: bundleURL) }
    }

    private static func resolve(_ path: String, bundleURL: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : bundleURL.appendingPathComponent(path)
    }

    private static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Case-insensitive like the default macOS volume, so `Part.stl` and
    /// `part.stl` count as the same file and the shared one is kept.
    private static func fileKey(_ url: URL) -> String {
        canonical(url).path.lowercased()
    }
}
