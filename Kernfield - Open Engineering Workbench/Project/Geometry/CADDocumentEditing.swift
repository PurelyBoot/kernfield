import Foundation

/// Centralizes feature-history mutations so UI views never remove an element
/// while holding an index or binding into the same array. Dependent features
/// are removed with their source profile, which prevents dangling references.
enum CADDocumentEditing {
    static func removingFeature(_ featureID: UUID, from document: CADPartDocument) -> CADPartDocument {
        var updated = document
        var removed: Set<UUID> = [featureID]
        var changed = true
        while changed {
            changed = false
            for feature in updated.features where !removed.contains(feature.id) {
                if let profile = feature.profileFeatureID, removed.contains(profile) {
                    removed.insert(feature.id)
                    changed = true
                }
                if let source = feature.sourceFeatureID, removed.contains(source) {
                    removed.insert(feature.id)
                    changed = true
                }
                if let secondary = feature.secondaryFeatureID, removed.contains(secondary) {
                    removed.insert(feature.id)
                    changed = true
                }
                if let support = feature.supportFeatureID, removed.contains(support) {
                    removed.insert(feature.id)
                    changed = true
                }
            }
        }
        updated.relations.removeAll { !$0.entityIDs.isDisjoint(with: removed) }
        updated.features.removeAll { removed.contains($0.id) }
        updated.sketches.removeAll { sketch in
            sketch.supportFeatureID.map(removed.contains) ?? false
        }
        return updated
    }
}
