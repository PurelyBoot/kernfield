//
//  AeroVariantModel.swift
//  Kernfield - Open Engineering Workbench
//
//  Data model for aerodynamic design variants built from the base geometry by
//  material addition and removal. Pure Foundation on purpose: no SwiftUI, no
//  L() — the future UI layer owns all user-facing strings. The geometric
//  bookkeeping (volumes, masses, bounds, validation) is implemented here;
//  the actual variant STL is produced by the CAD/voxel layer, and every variant
//  is evaluated by the existing CFD pipeline. Specification: docs/AERO_VARIANTS.md.
//

import Foundation

/// 3D vector in the part coordinate system [mm]. Own type (not SIMD3) so this
/// file stays self-contained and Codable without extra conformances.
struct AeroVec3: Equatable, Codable, Sendable {
    var x: Double
    var y: Double
    var z: Double

    static func - (l: AeroVec3, r: AeroVec3) -> AeroVec3 {
        AeroVec3(x: l.x - r.x, y: l.y - r.y, z: l.z - r.z)
    }

    static func + (l: AeroVec3, r: AeroVec3) -> AeroVec3 {
        AeroVec3(x: l.x + r.x, y: l.y + r.y, z: l.z + r.z)
    }
}

/// Axis-aligned box [mm] in the part coordinate system.
struct AeroBox: Equatable, Codable, Sendable {
    var min: AeroVec3
    var max: AeroVec3

    var size: AeroVec3 { max - min }
    var volumeMm3: Double { Swift.max(0, size.x) * Swift.max(0, size.y) * Swift.max(0, size.z) }

    func contains(_ box: AeroBox) -> Bool {
        min.x <= box.min.x + 1e-9 && min.y <= box.min.y + 1e-9 && min.z <= box.min.z + 1e-9
            && max.x >= box.max.x - 1e-9 && max.y >= box.max.y - 1e-9 && max.z >= box.max.z - 1e-9
    }

    /// Non-strict: boxes touching at a face count as intersecting.
    func intersects(_ box: AeroBox) -> Bool {
        min.x <= box.max.x && max.x >= box.min.x
            && min.y <= box.max.y && max.y >= box.min.y
            && min.z <= box.max.z && max.z >= box.min.z
    }

    static func union(_ a: AeroBox, _ b: AeroBox) -> AeroBox {
        AeroBox(
            min: AeroVec3(x: Swift.min(a.min.x, b.min.x), y: Swift.min(a.min.y, b.min.y), z: Swift.min(a.min.z, b.min.z)),
            max: AeroVec3(x: Swift.max(a.max.x, b.max.x), y: Swift.max(a.max.y, b.max.y), z: Swift.max(a.max.z, b.max.z)))
    }
}

enum AeroEditAxis: String, Codable, Sendable, CaseIterable {
    case x, y, z
}

/// Primitive shape of a material edit, in mm.
enum AeroEditShape: Equatable, Codable, Sendable {
    case box(sizeMm: AeroVec3)
    case cylinder(axis: AeroEditAxis, radiusMm: Double, lengthMm: Double)

    var volumeMm3: Double {
        switch self {
        case .box(let s): return Swift.max(0, s.x) * Swift.max(0, s.y) * Swift.max(0, s.z)
        case .cylinder(_, let r, let h): return .pi * Swift.max(0, r) * Swift.max(0, r) * Swift.max(0, h)
        }
    }

    /// Axis-aligned bounding box of the edit placed at `center`.
    func bounds(center: AeroVec3) -> AeroBox {
        switch self {
        case .box(let s):
            let h = AeroVec3(x: s.x / 2, y: s.y / 2, z: s.z / 2)
            return AeroBox(min: center - h, max: center + h)
        case .cylinder(let axis, let r, let len):
            let d = 2 * Swift.max(0, r)
            var size = AeroVec3(x: d, y: d, z: d)
            switch axis {
            case .x: size = AeroVec3(x: Swift.max(0, len), y: d, z: d)
            case .y: size = AeroVec3(x: d, y: Swift.max(0, len), z: d)
            case .z: size = AeroVec3(x: d, y: d, z: Swift.max(0, len))
            }
            let h = AeroVec3(x: size.x / 2, y: size.y / 2, z: size.z / 2)
            return AeroBox(min: center - h, max: center + h)
        }
    }
}

enum AeroEditKind: String, Codable, Sendable {
    /// Materialauftrag (additive feature: fairing, fillet, pylon …).
    case add
    /// Materialabtrag (subtractive feature: pocket, cutout, lightening hole …).
    case remove
}

/// One material edit on the base geometry, in the part coordinate system [mm].
struct AeroMaterialEdit: Equatable, Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var kind: AeroEditKind
    var shape: AeroEditShape
    var centerMm: AeroVec3

    var volumeMm3: Double { shape.volumeMm3 }
    var bounds: AeroBox { shape.bounds(center: centerMm) }
}

/// A named design variant: the base geometry plus a list of edits.
struct AeroDesignVariant: Equatable, Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var edits: [AeroMaterialEdit] = []
    var note: String = ""

    var addedVolumeMm3: Double {
        edits.filter { $0.kind == .add }.reduce(0) { $0 + $1.volumeMm3 }
    }

    var removedVolumeMm3: Double {
        edits.filter { $0.kind == .remove }.reduce(0) { $0 + $1.volumeMm3 }
    }

    /// Signed volume change [mm³]: added − removed.
    var netVolumeMm3: Double { addedVolumeMm3 - removedVolumeMm3 }
}

enum AeroVariantStatus: String, Codable, Sendable {
    case queued, running, done, failed, cancelled
}

/// Result slot of one variant, filled by the CFD pipeline (same fields the
/// Optimization module stores per design).
struct AeroVariantResult: Equatable, Codable, Identifiable, Sendable {
    var id = UUID()
    var variantId: UUID
    var status: AeroVariantStatus = .queued
    /// Absolute path of the written variant STL (binary).
    var stlPath: String?
    /// SHA-256 of that STL (case provenance; same scheme as `GeometryFingerprint`).
    var geometryFingerprint: String?
    /// Occupied voxel volume of the written body [mm³].
    var volumeMm3: Double?
    var cfdCasePath: String?
    var cd: Double?
    var cl: Double?
    var dragForceNewtons: Double?
    var message: String?
}

enum AeroIssueSeverity: String, Codable, Sendable {
    case warning, error
}

/// A validation finding. Plain English literals on purpose: the UI layer
/// localizes them; this model must not touch Localizable.xcstrings.
struct AeroVariantIssue: Equatable, Codable, Sendable {
    var severity: AeroIssueSeverity
    var message: String
}

/// A variant study: base geometry identity + the variants + the flow conditions
/// every variant case runs with.
struct AeroVariantStudy: Equatable, Codable, Sendable {
    var name: String
    /// SHA-256 of the base STL (see `GeometryFingerprint`).
    var baseGeometryFingerprint: String
    /// Bounding box of the base body [mm], part coordinate system.
    var baseBounds: AeroBox
    var baseVolumeMm3: Double
    /// Density of the base material [kg/m³] — used for all mass estimates.
    var densityKgM3: Double
    var variants: [AeroDesignVariant] = []
    /// CFD handoff: freestream conditions applied to every variant case.
    var flowVelocityMps: Double = 50
    var flowDensityKgM3: Double = 1.225
    var angleOfAttackDegrees: Double = 0
    var results: [AeroVariantResult] = []
}

/// Geometric evaluation of one variant against the study's base body.
struct AeroVariantEvaluation: Equatable, Sendable {
    var variantId: UUID
    var variantName: String
    var volumeMm3: Double
    var massKg: Double
    var massDeltaKg: Double
    /// removed / base volume, 0…1.
    var removedFraction: Double
    var issues: [AeroVariantIssue]
}

/// Evaluation and validation of variants. Pure functions, deterministic.
enum AeroVariantModel {
    /// Fraction of base volume that may be removed before a structural warning.
    static let maxRemovedFraction = 0.5
    /// A variant keeping less than this fraction of the base volume is an error.
    static let minRemainingFraction = 0.01

    static func validate(_ variant: AeroDesignVariant, study: AeroVariantStudy) -> [AeroVariantIssue] {
        var issues: [AeroVariantIssue] = []
        func error(_ m: String) { issues.append(.init(severity: .error, message: m)) }
        func warning(_ m: String) { issues.append(.init(severity: .warning, message: m)) }

        if study.baseVolumeMm3 <= 0 { error("Base volume must be positive.") }
        if study.densityKgM3 <= 0 { error("Material density must be positive.") }

        for edit in variant.edits {
            if !(edit.volumeMm3 > 0) || !edit.volumeMm3.isFinite {
                error("Edit '\(edit.name)' has no volume — check the dimensions.")
                continue
            }
            switch edit.kind {
            case .remove:
                if !study.baseBounds.contains(edit.bounds) {
                    error("Edit '\(edit.name)' removes material outside the base body.")
                }
            case .add:
                if !study.baseBounds.intersects(edit.bounds) {
                    warning("Edit '\(edit.name)' does not touch the base body (free-standing addition).")
                }
            }
        }

        let boxes = variant.edits.map { $0.bounds }
        for i in boxes.indices {
            for j in (i + 1)..<boxes.count {
                if boxes[i].intersects(boxes[j]) {
                    warning("Edits '\(variant.edits[i].name)' and '\(variant.edits[j].name)' overlap.")
                }
            }
        }

        if study.baseVolumeMm3 > 0 {
            let removed = variant.removedVolumeMm3
            if removed / study.baseVolumeMm3 > maxRemovedFraction {
                warning("More than \(Int(maxRemovedFraction * 100)) % of the base volume is removed — check the structure in FEM.")
            }
            let remaining = study.baseVolumeMm3 + variant.netVolumeMm3
            if remaining < minRemainingFraction * study.baseVolumeMm3 {
                error("Variant would remove nearly all material (remaining \(String(format: "%.2f", 100 * remaining / study.baseVolumeMm3)) % of base).")
            }
        }
        return issues
    }

    static func evaluate(_ variant: AeroDesignVariant, study: AeroVariantStudy) -> AeroVariantEvaluation {
        let issues = validate(variant, study: study)
        let volume = study.baseVolumeMm3 + variant.netVolumeMm3
        let mass = volume * 1e-9 * study.densityKgM3
        let baseMass = study.baseVolumeMm3 * 1e-9 * study.densityKgM3
        return AeroVariantEvaluation(
            variantId: variant.id, variantName: variant.name, volumeMm3: volume,
            massKg: mass, massDeltaKg: mass - baseMass,
            removedFraction: study.baseVolumeMm3 > 0 ? variant.removedVolumeMm3 / study.baseVolumeMm3 : 0,
            issues: issues)
    }

    static func evaluateAll(_ study: AeroVariantStudy) -> [AeroVariantEvaluation] {
        study.variants.map { evaluate($0, study: study) }
    }

    /// Screening order for CFD runs: lightest variant first.
    static func rankedByMassDelta(_ evaluations: [AeroVariantEvaluation]) -> [AeroVariantEvaluation] {
        evaluations.sorted { $0.massDeltaKg < $1.massDeltaKg }
    }
}
