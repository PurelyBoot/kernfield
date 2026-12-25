//
//  WorkbenchModel+Materials.swift
//  Kernfield - Open Engineering Workbench
//
//  One list of materials for every module: catalog, own collections of this
//  Mac and materials of the project.
//

import Foundation

enum MaterialPlace: Hashable, Sendable {
    case project
    case collection(UUID)
}

extension WorkbenchModel {
    /// Catalog, project and library with their delivery conditions. The library entry wins over the linked copy in the project.
    var availableMaterials: [EngineeringMaterial] {
        // After an undo or an import the same material can lie in both places; the project's own one counts then.
        let own = Set(project.customMaterials.map(\.id))
        return project.materials + materialLibrary.materials.filter { !own.contains($0.id) }.flatMap(\.withStates) + orphanedMaterials.flatMap(\.withStates)
    }

    /// Copies from a library this Mac does not have.
    var orphanedMaterials: [EngineeringMaterial] {
        guard !project.linkedMaterials.isEmpty else { return [] }
        let known = Set(materialLibrary.materials.map(\.id) + project.customMaterials.map(\.id))
        return project.linkedMaterials.filter { !known.contains($0.id) }
    }

    func material(id: UUID?) -> EngineeringMaterial? {
        guard let id else { return nil }
        return availableMaterials.first { $0.id == id }
    }

    /// Editable materials without their states.
    func ownMaterials(in place: MaterialPlace) -> [EngineeringMaterial] {
        switch place {
        case .project: return project.customMaterials + orphanedMaterials
        case .collection(let id): return materialLibrary.collections.first { $0.id == id }?.materials ?? []
        }
    }

    /// nil for catalog entries.
    func place(ofMaterial id: UUID) -> MaterialPlace? {
        if let collection = materialLibrary.collection(of: id) { return .collection(collection.id) }
        return ownMaterials(in: .project).contains { $0.id == id } ? .project : nil
    }

    /// Saves in one place and removes it from any other.
    func saveMaterial(_ material: EngineeringMaterial, in place: MaterialPlace) {
        switch place {
        case .project:
            materialLibrary.removeMaterial(material.id)
            upsertCustomMaterial(material)
        case .collection(let id):
            materialLibrary.upsert(material, in: id)
            if project.customMaterials.contains(where: { $0.id == material.id }) { removeCustomMaterial(id: material.id, keepsSelection: true) }
        }
        refreshFEMFatigue()
    }

    /// Modules that calculate with the material or one of its states now.
    func usesOfMaterial(_ material: EngineeringMaterial) -> [String] {
        let ids = Set(material.withStates.map(\.id))
        var out: [String] = []
        if femSettings.materialID.map(ids.contains) == true || femSettings.bodies.contains(where: { $0.materialID.map(ids.contains) == true }) { out.append(L("FEM")) }
        if thermalSettings.field.materialID.map(ids.contains) == true { out.append(L("Heat conduction")) }
        if gearSizingSettings.load?.libraryMaterial.map({ ids.contains($0.id) }) == true { out.append(L("Gears")) }
        return out
    }

    func deleteMaterial(_ id: UUID) {
        materialLibrary.removeMaterial(id)
        if project.linkedMaterials.contains(where: { $0.id == id }) { project.linkedMaterials.removeAll { $0.id == id } }
        removeCustomMaterial(id: id)
    }

    /// Copy for editing, e.g. of a catalog entry or one of its states.
    func editableCopy(of material: EngineeringMaterial) -> EngineeringMaterial {
        var copy = material
        copy.id = UUID()
        copy.catalogID = nil
        copy.baseMaterialID = nil
        copy.name = L("\(material.name) (copy)")
        copy.states = copy.states?.map { var s = $0; s.id = UUID(); s.key = nil; return s }
        return copy
    }

    /// Keeps a copy of every library material the project calculates with.
    func linkUsedMaterials() {
        var ids = Set(femSettings.bodies.compactMap(\.materialID))
        for id in [femSettings.materialID, thermalSettings.field.materialID, gearSizingSettings.load?.libraryMaterial?.id] { if let id { ids.insert(id) } }
        var linked = project.linkedMaterials
        for material in materialLibrary.materials {
            let place = linked.firstIndex { $0.id == material.id }
            if let place { linked[place] = material } else if material.withStates.contains(where: { ids.contains($0.id) }) { linked.append(material) }
        }
        if linked != project.linkedMaterials { project.linkedMaterials = linked }
    }
}
