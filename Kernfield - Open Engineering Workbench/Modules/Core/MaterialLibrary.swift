//
//  MaterialLibrary.swift
//  Kernfield - Open Engineering Workbench
//
//  Own materials for all projects, grouped in collections. One JSON file in
//  Application Support; a project keeps copies of the entries it uses, so it
//  also opens on another Mac.
//

import Foundation
import Observation

struct MaterialCollection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var note: String = ""
    var materials: [EngineeringMaterial] = []

    /// Exchange file for colleagues.
    static let fileExtension = "kfmaterials"
}

enum MaterialLibraryError: LocalizedError {
    case unreadable(String), newer, empty

    var errorDescription: String? {
        switch self {
        case .unreadable(let detail): return L("The material library cannot be read: \(detail) Kernfield leaves the file untouched and does not save changes to it.")
        case .newer: return L("The file was written by a newer Kernfield version.")
        case .empty: return L("The file contains no materials.")
        }
    }
}

@MainActor
@Observable
final class MaterialLibrary {
    private struct File: Codable {
        static let currentVersion = 1
        var version = File.currentVersion
        var collections: [MaterialCollection]
    }

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kernfield/Materials/library.json")
    }

    private(set) var collections: [MaterialCollection] = []
    /// Shown in the materials view; while set after loading, nothing is written.
    private(set) var problem: String?
    private var isReadable = true
    private let url: URL?

    /// - Parameter url: nil keeps everything in memory (tests).
    init(url: URL?) {
        self.url = url
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            collections = try Self.decode(Data(contentsOf: url))
        } catch {
            isReadable = false
            problem = MaterialLibraryError.unreadable(error.localizedDescription).localizedDescription
        }
    }

    var materials: [EngineeringMaterial] { collections.flatMap(\.materials) }

    private static func decode(_ data: Data) throws -> [MaterialCollection] {
        struct Version: Decodable { var version: Int }
        guard try JSONDecoder().decode(Version.self, from: data).version <= File.currentVersion else { throw MaterialLibraryError.newer }
        return try JSONDecoder().decode(File.self, from: data).collections
    }

    private static func encode(_ collections: [MaterialCollection]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(File(collections: collections))
    }

    private func save() {
        guard isReadable, let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encode(collections).write(to: url, options: .atomic)
            problem = nil
        } catch {
            problem = L("The material library could not be saved: \(error.localizedDescription)")
        }
    }

    // MARK: Editing

    @discardableResult
    func addCollection(named name: String) -> UUID {
        let collection = MaterialCollection(name: name)
        collections.append(collection)
        save()
        return collection.id
    }

    func updateCollection(_ id: UUID, name: String, note: String) {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[i].name = name
        collections[i].note = note
        save()
    }

    func removeCollection(_ id: UUID) {
        collections.removeAll { $0.id == id }
        save()
    }

    func collection(of material: UUID) -> MaterialCollection? {
        collections.first { $0.materials.contains { $0.id == material } }
    }

    /// Adds or replaces; a material lies in one collection only.
    func upsert(_ material: EngineeringMaterial, in collection: UUID) {
        guard collections.contains(where: { $0.id == collection }) else { return }
        var own = material
        own.catalogID = nil
        for i in collections.indices {
            let place = collections[i].materials.firstIndex { $0.id == own.id }
            if collections[i].id == collection {
                if let place { collections[i].materials[place] = own } else { collections[i].materials.append(own) }
            } else if let place {
                collections[i].materials.remove(at: place)
            }
        }
        save()
    }

    func removeMaterial(_ id: UUID) {
        for i in collections.indices { collections[i].materials.removeAll { $0.id == id } }
        save()
    }

    // MARK: Exchange

    func export(_ id: UUID, to url: URL) throws {
        guard let collection = collections.first(where: { $0.id == id }) else { return }
        try Self.encode([collection]).write(to: url, options: .atomic)
    }

    /// Adds the collections of a file. A collection that is already here is updated material by material; nothing is removed.
    @discardableResult
    func importCollections(from url: URL) throws -> [UUID] {
        let incoming = try Self.decode(Data(contentsOf: url))
        guard incoming.contains(where: { !$0.materials.isEmpty }) else { throw MaterialLibraryError.empty }
        for collection in incoming {
            if !collections.contains(where: { $0.id == collection.id }) {
                collections.append(MaterialCollection(id: collection.id, name: collection.name, note: collection.note))
            }
            for material in collection.materials { upsert(material, in: collection.id) }
        }
        save()
        return incoming.map(\.id)
    }
}
