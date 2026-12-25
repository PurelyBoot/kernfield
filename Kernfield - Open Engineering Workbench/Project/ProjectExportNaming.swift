//
//  ProjectExportNaming.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Top-level folders under `exports/`, one per module.
enum ExportCategory: String, CaseIterable, Sendable {
    case cad = "CAD"
    case cfd = "CFD"
    case fem = "FEM"
    case topologyOptimization = "Topo-Opt"
    case thermal = "Thermal"
    /// Images and charts of the Results module.
    case results = "Results"
    case rocket = "Rocket"
    case formulaStudent = "Formula-Student"
    case gears = "Gears"
    /// Runs of user modules (`.kfmodule`), one subfolder per module.
    case userModules = "Modules"
    /// Optimization studies (designs, Pareto front).
    case optimization = "Optimization"
    /// Process-driven generative design (3-axis, 5-axis, SLM).
    case generativeDesign = "Generative-Design"
}

/// Versioned, self-explanatory export paths under a .kernfield bundle.
enum ProjectExportNaming {
    static let exportsFolderName = "exports"
    static let geometryFolderName = "geometry"

    static func exportsDirectory(projectBundleURL: URL) throws -> URL {
        let url = projectBundleURL.appendingPathComponent(exportsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `exports/<Module>/<run>/`: results of one solver run (e.g. a CFD or FEM
    /// case) stay together; `run` is omitted for modules without runs.
    static func exportsDirectory(projectBundleURL: URL, category: ExportCategory, run: String? = nil) throws -> URL {
        var url = projectBundleURL
            .appendingPathComponent(exportsFolderName, isDirectory: true)
            .appendingPathComponent(category.rawValue, isDirectory: true)
        if let run, !run.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            url.appendPathComponent(sanitizeStem(run), isDirectory: true)
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func geometryDirectory(projectBundleURL: URL) throws -> URL {
        let url = projectBundleURL.appendingPathComponent(geometryFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Next free `stem_v001.ext` (3-digit, zero-padded) in `directory`.
    static func nextVersionedURL(directory: URL, stem: String, ext: String) -> URL {
        let version = nextVersionNumber(directory: directory, stem: stem, ext: ext)
        let name = String(format: "%@_v%03d.%@", stem, version, ext.lowercased())
        return directory.appendingPathComponent(name)
    }

    static func nextVersionNumber(directory: URL, stem: String, ext: String) -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return 1
        }
        let prefix = "\(stem)_v"
        let suffix = ".\(ext.lowercased())"
        var maxVersion = 0
        for url in items {
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), name.lowercased().hasSuffix(suffix) else { continue }
            let mid = name.dropFirst(prefix.count).dropLast(suffix.count)
            if let n = Int(mid) {
                maxVersion = max(maxVersion, n)
            }
        }
        return maxVersion + 1
    }

    static func sanitizeStem(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let replaced = trimmed
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let filtered = replaced.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(filtered)
            .replacingOccurrences(of: "--+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return collapsed.isEmpty ? "kernfield" : collapsed
    }
}
