//
//  EngineeringProject.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Solver-agnostic engineering project document (bundle manifest).
struct EngineeringProject: Codable, Equatable, Identifiable, Sendable {
    static let currentSchemaVersion = 5
    var schemaVersion: Int = Self.currentSchemaVersion
    var moduleConfigurations: [String: ProjectModuleConfiguration] = [:]
    var activeGeometryID: UUID?
    var cfdGeometryID: UUID? = nil
    var femGeometryID: UUID? = nil
    var id: UUID
    var name: String
    var createdAt: Date
    var modifiedAt: Date
    var geometryReferences: [GeometryReference]
    /// User-defined materials (catalog entries live in `MaterialCatalog`).
    var customMaterials: [EngineeringMaterial]
    /// Copies of the library materials this project uses, so it opens the same on another Mac.
    var linkedMaterials: [EngineeringMaterial] = []
    var runs: [SimulationRun] = []
    var analyses: [AnalysisRecord]
    var assemblies: [EngineeringAssembly]

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        geometryReferences: [GeometryReference] = [],
        customMaterials: [EngineeringMaterial] = [],
        analyses: [AnalysisRecord] = [],
        assemblies: [EngineeringAssembly] = []
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.geometryReferences = geometryReferences
        self.customMaterials = customMaterials
        self.analyses = analyses
        self.assemblies = assemblies
    }

    /// Catalog + project customs for pickers and overview counts.
    var materials: [EngineeringMaterial] {
        MaterialCatalog.selectable + customMaterials.flatMap(\.withStates)
    }

    static func blank(named name: String) -> EngineeringProject {
        EngineeringProject(name: name)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, createdAt, modifiedAt, geometryReferences, customMaterials, linkedMaterials, materials, analyses, runs
        case schemaVersion, moduleConfigurations, activeGeometryID, cfdGeometryID, femGeometryID, assemblies
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let storedVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard (1...Self.currentSchemaVersion).contains(storedVersion) else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: container, debugDescription: "Unsupported project schema version \(storedVersion). Open with a compatible Kernfield version.")
        }
        schemaVersion = Self.currentSchemaVersion
        moduleConfigurations = try container.decodeIfPresent([String: ProjectModuleConfiguration].self, forKey: .moduleConfigurations) ?? [:]
        activeGeometryID = try container.decodeIfPresent(UUID.self, forKey: .activeGeometryID)
        cfdGeometryID = try container.decodeIfPresent(UUID.self, forKey: .cfdGeometryID)
        femGeometryID = try container.decodeIfPresent(UUID.self, forKey: .femGeometryID)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        modifiedAt = try container.decode(Date.self, forKey: .modifiedAt)
        geometryReferences = try container.decodeIfPresent([GeometryReference].self, forKey: .geometryReferences) ?? []
        linkedMaterials = try container.decodeIfPresent([EngineeringMaterial].self, forKey: .linkedMaterials) ?? []
        runs = try container.decodeIfPresent([SimulationRun].self, forKey: .runs) ?? []
        analyses = try container.decodeIfPresent([AnalysisRecord].self, forKey: .analyses) ?? []
        assemblies = try container.decodeIfPresent([EngineeringAssembly].self, forKey: .assemblies) ?? []

        if let customs = try container.decodeIfPresent([EngineeringMaterial].self, forKey: .customMaterials) {
            customMaterials = customs
        } else if let legacy = try container.decodeIfPresent([EngineeringMaterial].self, forKey: .materials) {
            // Keep only entries that are not already in the built-in catalog.
            let catalogIDs = Set(MaterialCatalog.all.compactMap(\.catalogID))
            let catalogUUIDs = Set(MaterialCatalog.all.map(\.id))
            customMaterials = legacy.filter { material in
                if let catalogID = material.catalogID, catalogIDs.contains(catalogID) { return false }
                if catalogUUIDs.contains(material.id) { return false }
                return true
            }
        } else {
            customMaterials = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(moduleConfigurations, forKey: .moduleConfigurations)
        try container.encodeIfPresent(activeGeometryID, forKey: .activeGeometryID)
        try container.encodeIfPresent(cfdGeometryID, forKey: .cfdGeometryID)
        try container.encodeIfPresent(femGeometryID, forKey: .femGeometryID)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(modifiedAt, forKey: .modifiedAt)
        try container.encode(geometryReferences, forKey: .geometryReferences)
        try container.encode(customMaterials, forKey: .customMaterials)
        if !linkedMaterials.isEmpty { try container.encode(linkedMaterials, forKey: .linkedMaterials) }
        try container.encode(runs, forKey: .runs)
        try container.encode(analyses, forKey: .analyses)
        try container.encode(assemblies, forKey: .assemblies)
    }
}

struct GeometryReference: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var displayName: String
    /// Path relative to the project bundle root, or absolute for external refs.
    var relativePath: String
    var formatHint: String?
    /// Original exact CAD geometry, when the solver working mesh was tessellated
    /// from a STEP source. `relativePath` remains the current STL work mesh.
    var masterRelativePath: String?
    /// Optional voxel solid sidecar (relative to bundle), e.g. from bgcode reconstruction.
    var voxelRelativePath: String?
    /// Copy of the G-code / BGCode the part was reconstructed from.
    var toolpathRelativePath: String?
    /// Design a print was laid onto, and the printed size relative to it.
    var designRelativePath: String?
    var designScale: Double?
    /// Geometry-specific draft settings; project-wide modules stay on the document.
    var moduleConfigurations: [String: ProjectModuleConfiguration]?
    /// STEP assembly parts left out or mirrored for the work mesh; a
    /// re-tessellation of the master applies the same choice.
    var stepAssemblySelection: STEPAssemblySelection?

    init(
        id: UUID = UUID(),
        displayName: String,
        relativePath: String,
        formatHint: String? = nil,
        masterRelativePath: String? = nil,
        voxelRelativePath: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.relativePath = relativePath
        self.formatHint = formatHint
        self.masterRelativePath = masterRelativePath
        self.voxelRelativePath = voxelRelativePath
    }
}

struct AnalysisRecord: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// Module that owns this analysis, e.g. `cfd.openfoam`.
    var moduleID: String
    var status: AnalysisStatus
    var notes: String?
    /// Absolute Mac path to the solver case directory (outside the .kernfield bundle).
    var caseDirectoryPath: String?
    var geometryID: UUID?
    var geometrySHA256: String?
    var preparedConfiguration: ProjectModuleConfiguration?
    var resultConfiguration: ProjectModuleConfiguration?
    var lastRunAt: Date?

    init(
        id: UUID = UUID(),
        name: String,
        moduleID: String,
        status: AnalysisStatus = .draft,
        notes: String? = nil,
        caseDirectoryPath: String? = nil,
        geometryID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.moduleID = moduleID
        self.status = status
        self.notes = notes
        self.caseDirectoryPath = caseDirectoryPath
        self.geometryID = geometryID
    }
}

extension EngineeringProject {
    /// A case is identified by module and path. Creating another case preserves prior analyses.
    mutating func recordAnalysisCase(
        moduleID: String,
        name: String,
        caseDirectoryPath: String,
        status: AnalysisStatus = .ready,
        geometryID: UUID? = nil
    ) {
        if let index = analyses.lastIndex(where: {
            $0.moduleID == moduleID && $0.resolvedCasePath == caseDirectoryPath
                && ($0.geometryID == geometryID || ($0.geometryID == nil && geometryReferences.count == 1
                    && geometryReferences.first?.id == geometryID))
        }) {
            var record = analyses.remove(at: index)
            record.name = name
            record.caseDirectoryPath = caseDirectoryPath
            record.status = status
            record.geometryID = geometryID
            analyses.append(record)
        } else {
            analyses.append(AnalysisRecord(name: name, moduleID: moduleID, status: status,
                caseDirectoryPath: caseDirectoryPath, geometryID: geometryID))
        }
        modifiedAt = Date()
    }

    func analysisCasePath(moduleID: String) -> String? {
        analyses.last(where: { $0.moduleID == moduleID })?.resolvedCasePath
    }

    /// Legacy unassigned cases can only be associated automatically with an unambiguous,
    /// single-geometry document. Never infer ownership from a filename or project name.
    func analysisForGeometry(moduleID: String, geometryID: UUID?) -> AnalysisRecord? {
        guard let geometryID else { return nil }
        if let exact = analyses.last(where: { $0.moduleID == moduleID && $0.geometryID == geometryID }) {
            return exact
        }
        guard geometryReferences.count == 1, geometryReferences.first?.id == geometryID else { return nil }
        return analyses.last(where: { $0.moduleID == moduleID && $0.geometryID == nil })
    }

}

enum AnalysisStatus: String, Codable, Sendable {
    case draft
    case ready
    case running
    case completed
    case failed
}

extension AnalysisRecord {
    var resolvedCasePath: String? {
        if let caseDirectoryPath, !caseDirectoryPath.isEmpty { return caseDirectoryPath }
        if let notes, notes.hasPrefix("/") { return notes }
        return nil
    }
}
