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
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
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
