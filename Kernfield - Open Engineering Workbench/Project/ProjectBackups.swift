//
//  ProjectBackups.swift
//  Kernfield - Open Engineering Workbench
//
//  Restore points inside the project bundle, taken before changes that
//  replace or remove a lot at once. Unlike `previous.json` they are not
//  overwritten by the next save.
//

import Foundation

struct ProjectBackup: Codable, Equatable, Identifiable, Sendable {
    enum Reason: String, Codable, Sendable {
        case manual, migration, geometryRemoval, geometrySplit, retessellation, recovery, restore

        var title: String {
            switch self {
            case .manual: return L("Manual backup")
            case .migration: return L("Before the project upgrade")
            case .geometryRemoval: return L("Before removing a geometry")
            case .geometrySplit: return L("Before separating objects")
            case .retessellation: return L("Before re-tessellating the STEP part")
            case .recovery: return L("Before restoring a checkpoint")
            case .restore: return L("Before restoring a backup")
            }
        }
    }

    var id: String
    var created: Date
    var reason: Reason
    /// False when the project had geometry that was not copied (volume without file cloning).
    var includesGeometry: Bool
}

extension ProjectStore {
    static let backupsFolderName = "backups"
    static let maximumBackups = 10
    private static let infoFileName = "backup.json"

    private func backupsFolder(in bundle: URL) -> URL {
        bundle.appendingPathComponent(Self.backupsFolderName, isDirectory: true)
    }

    /// Copies the saved manifest and, where the volume can clone files without
    /// using extra space, the geometry folder. The oldest backups beyond
    /// `maximumBackups` are removed.
    @discardableResult
    func createBackup(in bundle: URL, reason: ProjectBackup.Reason, now: Date = Date()) throws -> ProjectBackup {
        let files = FileManager.default
        let stamp = now.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let id = stamp + "-" + UUID().uuidString.prefix(8)
        let folder = backupsFolder(in: bundle).appendingPathComponent(id, isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.copyItem(at: bundle.appendingPathComponent(Self.manifestFileName),
                               to: folder.appendingPathComponent(Self.manifestFileName))
            let geometry = bundle.appendingPathComponent("geometry", isDirectory: true)
            let clones = (try? bundle.resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning ?? false
            let hasGeometry = files.fileExists(atPath: geometry.path)
            if clones && hasGeometry {
                try files.copyItem(at: geometry, to: folder.appendingPathComponent("geometry", isDirectory: true))
            }
            let backup = ProjectBackup(id: id, created: now, reason: reason, includesGeometry: clones || !hasGeometry)
            try JSONEncoder().encode(backup).write(to: folder.appendingPathComponent(Self.infoFileName), options: .atomic)
            for old in backups(in: bundle).dropFirst(Self.maximumBackups) {
                try? files.removeItem(at: backupsFolder(in: bundle).appendingPathComponent(old.id))
            }
            return backup
        } catch {
            try? files.removeItem(at: folder)
            throw ProjectStoreError.writeFailed(L("Backup failed, nothing was changed: \(error.localizedDescription)"))
        }
    }

    /// Newest first. Folders without readable information are left alone and not listed.
    func backups(in bundle: URL) -> [ProjectBackup] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: backupsFolder(in: bundle), includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.infoFileName)),
                  let backup = try? JSONDecoder().decode(ProjectBackup.self, from: data),
                  backup.id == folder.lastPathComponent else { return nil }
            return backup
        }.sorted { ($0.created, $0.id) > ($1.created, $1.id) }
    }

    /// Puts manifest and geometry back. Runs recorded after the backup stay in
    /// the history, and geometry files added since then are kept on disk.
    func restoreBackup(_ backup: ProjectBackup, in bundle: URL) throws {
        let files = FileManager.default
        let folder = backupsFolder(in: bundle).appendingPathComponent(backup.id, isDirectory: true)
        let current = try load(from: bundle)
        var restored = try load(from: folder)
        guard restored.id == current.id else { throw ProjectStoreError.invalidManifest(L("Project identity changed.")) }
        let known = Set(restored.runs.map(\.id))
        restored.runs += current.runs.filter { !known.contains($0.id) }
        do {
            let source = folder.appendingPathComponent("geometry", isDirectory: true)
            let target = bundle.appendingPathComponent("geometry", isDirectory: true)
            if files.fileExists(atPath: source.path) {
                try files.createDirectory(at: target, withIntermediateDirectories: true)
                for file in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                    let destination = target.appendingPathComponent(file.lastPathComponent)
                    if files.fileExists(atPath: destination.path) {
                        if files.contentsEqual(atPath: file.path, andPath: destination.path) { continue }
                        // Copy first, so a failed copy never leaves the project without the file.
                        let staged = target.appendingPathComponent("." + UUID().uuidString)
                        try files.copyItem(at: file, to: staged)
                        _ = try files.replaceItemAt(destination, withItemAt: staged)
                    } else {
                        try files.copyItem(at: file, to: destination)
                    }
                }
            }
        } catch {
            throw ProjectStoreError.writeFailed(error.localizedDescription)
        }
        try save(restored, to: bundle)
    }
}
