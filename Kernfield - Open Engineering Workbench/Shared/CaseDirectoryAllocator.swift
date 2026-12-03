import Foundation

/// Reserve a fresh solver directory. Existing inputs, meshes and results are never overwritten.
enum CaseDirectoryAllocator {
    static func create(in root: URL, name: String, fileManager: FileManager = .default) throws -> URL {
        let stem = CaseNameUtility.sanitizedCaseName(name)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile)
        }
        for version in 0..<100_000 {
            let leaf = version == 0 ? stem : String(format: "%@_v%03d", stem, version)
            let url = root.appendingPathComponent(leaf, isDirectory: true)
            do {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
                return url
            } catch {
                if fileManager.fileExists(atPath: url.path) { continue }
                throw error
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
