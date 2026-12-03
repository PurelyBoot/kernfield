//
//  CFDRoughness.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// How the user enters wall roughness (shop drawings use Ra / Rz; OpenFOAM wants ks).
enum CFDRoughnessKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case ra
    case rz
    case ks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ra: return "Ra"
        case .rz: return "Rz"
        case .ks: return "ks"
        }
    }

    var unitLabel: String {
        switch self {
        case .ra, .rz: return "µm"
        case .ks: return "m"
        }
    }

    var blurb: String {
        switch self {
        case .ra:
            return L("Arithmetical mean roughness (ISO 4287). Converted to equivalent sand-grain ks ≈ 2·Ra for wall functions.")
        case .rz:
            return L("Mean peak-to-valley height of five samples. Converted as ks ≈ Rz/2.5 (typical CFD mapping).")
        case .ks:
            return L("Equivalent sand-grain roughness height for nutkWallFunction / roughnessHeight (advanced).")
        }
    }
}

enum CFDRoughnessConversion {
    /// Equivalent sand-grain height [m] for OpenFOAM-style wall functions.
    static func sandGrainMetres(kind: CFDRoughnessKind, value: Double) -> Double {
        let v = max(0, value)
        switch kind {
        case .ra:
            // Ra [µm] → m, then ks ≈ 2·Ra (common engineering/CFD approximation).
            return v * 1e-6 * 2.0
        case .rz:
            // Rz [µm] → m, ks ≈ Rz/2.5.
            return v * 1e-6 / 2.5
        case .ks:
            return v
        }
    }
}
