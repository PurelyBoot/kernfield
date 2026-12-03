//
//  VoxelSolidStore.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum VoxelSolidStore {
    static let fileExtension = "voxels.json"

    static func sidecarURL(forSTL stlURL: URL) -> URL {
        let base = stlURL.deletingPathExtension().lastPathComponent
        return stlURL.deletingLastPathComponent().appendingPathComponent("\(base).\(fileExtension)")
    }

    static func write(_ solid: VoxelSolid, nextToSTL stlURL: URL) throws -> URL {
        let url = sidecarURL(forSTL: stlURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(solid).write(to: url, options: .atomic)
        return url
    }

    static func load(from url: URL) throws -> VoxelSolid {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VoxelSolid.self, from: data)
    }

    static func loadIfPresent(nextToSTL stlURL: URL) -> VoxelSolid? {
        let url = sidecarURL(forSTL: stlURL)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? load(from: url)
    }
}
