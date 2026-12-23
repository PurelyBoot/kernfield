//
//  ProjectStore.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum ProjectStoreError: LocalizedError, Equatable {
    case bundleAlreadyExists(URL)
    case bundleNotFound(URL)
    case missingManifest(URL)
    case invalidManifest(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .bundleAlreadyExists(let url):
            return L("A project already exists at \(url.path). Choose another name or open the existing project.")
        case .bundleNotFound(let url):
            return L("Project bundle not found at \(url.path).")
        case .missingManifest(let url):
            return L("Missing \(ProjectStore.manifestFileName) in \(url.path).")
        case .invalidManifest(let detail):
            return L("Invalid project manifest: \(detail)")
        case .writeFailed(let detail):
            return L("Could not write project: \(detail)")
        }
    }
}

/// Loads and saves `.kernfield` project bundles (directory + JSON manifest).
struct ProjectStore {
    static let bundleExtension = "kernfield"
    static let manifestFileName = "project.json"

    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let encoder = JSONEncoder()
        // Without line breaks: picked faces hold 100,000s of numbers, one line each otherwise.
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func createNew(named name: String, at parentDirectory: URL) throws -> (project: EngineeringProject, bundleURL: URL) {
        let sanitized = sanitizeFileName(name)
        let bundleURL = parentDirectory
            .appendingPathComponent(sanitized)
            .appendingPathExtension(Self.bundleExtension)

        guard !fileManager.fileExists(atPath: bundleURL.path) else {
            throw ProjectStoreError.bundleAlreadyExists(bundleURL)
        }
        let project = EngineeringProject.blank(named: name)
        try save(project, to: bundleURL)
        return (project, bundleURL)
    }

    func save(_ project: EngineeringProject, to bundleURL: URL) throws {
        var project = project
        project.modifiedAt = Date()

        do {
            try fileManager.createDirectory(at: bundleURL, withIntermediateDirectories: true)
            let data = try encoder.encode(project)
            let manifestURL = bundleURL.appendingPathComponent(Self.manifestFileName)
            if fileManager.fileExists(atPath: manifestURL.path) {
                let previous = try Data(contentsOf: manifestURL)
                // Never rotate a corrupt or unsupported manifest over a valid backup.
                _ = try decoder.decode(EngineeringProject.self, from: previous)
                try previous.write(to: bundleURL.appendingPathComponent("previous.json"), options: .atomic)
            }
            try data.write(to: manifestURL, options: .atomic)
        } catch let error as ProjectStoreError {
            throw error
        } catch {
            throw ProjectStoreError.writeFailed(error.localizedDescription)
        }
    }

    func load(from bundleURL: URL) throws -> EngineeringProject {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: bundleURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProjectStoreError.bundleNotFound(bundleURL)
        }

        let manifestURL = bundleURL.appendingPathComponent(Self.manifestFileName)
        guard fileManager.fileExists(atPath: manifestURL.path) else {
            throw ProjectStoreError.missingManifest(bundleURL)
        }

        do {
            let data = try Data(contentsOf: manifestURL)
            return try decoder.decode(EngineeringProject.self, from: data)
        } catch let error as DecodingError {
            throw ProjectStoreError.invalidManifest(String(describing: error))
        } catch let error as ProjectStoreError {
            throw error
        } catch {
            throw ProjectStoreError.invalidManifest(error.localizedDescription)
        }
    }

    private func sanitizeFileName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let filtered = trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let joined = String(filtered).replacingOccurrences(of: " ", with: "_")
        return joined.isEmpty ? L("Untitled") : joined
    }
}

extension ProjectStore {
    func needsMigration(in bundle: URL) -> Bool {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent(Self.manifestFileName)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (json["schemaVersion"] as? Int ?? 1) < EngineeringProject.currentSchemaVersion
    }

    func checkpoint(_ project: EngineeringProject, in bundle: URL) throws {
        let saved = try load(from: bundle)
        guard saved.id == project.id else { throw ProjectStoreError.invalidManifest(L("Project identity changed.")) }
        var copy = project
        copy.modifiedAt = saved.modifiedAt
        if try encoder.encode(copy) == encoder.encode(saved) {
            discardRecovery(in: bundle)
            return
        }
        try writeRecovery(recoveryData(for: copy), in: bundle)
    }

    func recoveryData(for project: EngineeringProject) throws -> Data {
        var copy = project
        copy.modifiedAt = Date()
        return try encoder.encode(copy)
    }

    func writeRecovery(_ data: Data, in bundle: URL) throws {
        try data.write(to: bundle.appendingPathComponent("recovery.json"), options: .atomic)
    }

    func recovery(in bundle: URL, for id: UUID) -> EngineeringProject? {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("recovery.json")),
              let copy = try? decoder.decode(EngineeringProject.self, from: data), copy.id == id else { return nil }
        return copy
    }

    func discardRecovery(in bundle: URL) {
        try? fileManager.removeItem(at: bundle.appendingPathComponent("recovery.json"))
    }
}
