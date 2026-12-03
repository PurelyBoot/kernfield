//
//  CFDBodyAndOpenings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum CFDFlowConfiguration: String, CaseIterable, Identifiable, Codable, Sendable {
    case external
    case internalPipe

    var id: String { rawValue }

    var title: String {
        switch self {
        case .external: return L("External (aero)")
        case .internalPipe: return L("Internal / pipe")
        }
    }
}

enum CFDOpeningRole: String, CaseIterable, Identifiable, Codable, Sendable {
    case inlet
    case outlet
    case wall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inlet: return L("Inlet")
        case .outlet: return L("Outlet")
        case .wall: return L("Wall")
        }
    }
}

/// Face patch used as inlet/outlet for internal flow (picked like FEM regions later).
struct CFDOpeningPatch: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var role: CFDOpeningRole
    /// Optional FEM-style face region when picked from STL.
    var region: FEMFaceRegion?
    /// Inlet bulk velocity [m/s] or outlet gauge pressure [Pa] depending on role.
    var value: Double

    init(
        id: UUID = UUID(),
        name: String = "Opening",
        role: CFDOpeningRole = .inlet,
        region: FEMFaceRegion? = nil,
        value: Double = 5
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.region = region
        self.value = value
    }
}

enum CFDBodyMotionKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case stationary
    case rotatingWheel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stationary: return L("Stationary")
        case .rotatingWheel: return L("Rotating (wheel)")
        }
    }
}

/// Reserved per-part configuration for a future simultaneous multi-STL export.
/// The current OpenFOAM case exports one active geometry as the `vehicle` patch.
struct CFDBodyPart: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var geometryDisplayName: String?
    /// Ra / Rz (µm) or ks (m) depending on `roughnessKind`.
    var roughnessKind: CFDRoughnessKind
    var roughnessValue: Double
    var motion: CFDBodyMotionKind
    /// Wheel spin [rad/s]; sign follows right-hand rule about `rotationAxis`.
    var rotationRateRadS: Double
    var rotationAxis: CFDFlowDirection

    /// Sand-grain height [m] for OpenFOAM wall functions.
    var sandGrainHeightMetres: Double {
        CFDRoughnessConversion.sandGrainMetres(kind: roughnessKind, value: roughnessValue)
    }

    /// Legacy alias used by older call sites.
    var roughnessHeightMetres: Double { sandGrainHeightMetres }

    init(
        id: UUID = UUID(),
        name: String = "Body",
        geometryDisplayName: String? = nil,
        roughnessKind: CFDRoughnessKind = .ra,
        roughnessValue: Double = 0,
        motion: CFDBodyMotionKind = .stationary,
        rotationRateRadS: Double = 0,
        rotationAxis: CFDFlowDirection = .plusY
    ) {
        self.id = id
        self.name = name
        self.geometryDisplayName = geometryDisplayName
        self.roughnessKind = roughnessKind
        self.roughnessValue = roughnessValue
        self.motion = motion
        self.rotationRateRadS = rotationRateRadS
        self.rotationAxis = rotationAxis
    }

    enum CodingKeys: String, CodingKey {
        case id, name, geometryDisplayName
        case roughnessKind, roughnessValue
        case roughnessHeightMetres // legacy ks [m]
        case motion, rotationRateRadS, rotationAxis
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Body"
        geometryDisplayName = try c.decodeIfPresent(String.self, forKey: .geometryDisplayName)
        motion = try c.decodeIfPresent(CFDBodyMotionKind.self, forKey: .motion) ?? .stationary
        rotationRateRadS = try c.decodeIfPresent(Double.self, forKey: .rotationRateRadS) ?? 0
        rotationAxis = try c.decodeIfPresent(CFDFlowDirection.self, forKey: .rotationAxis) ?? .plusY

        if let kind = try c.decodeIfPresent(CFDRoughnessKind.self, forKey: .roughnessKind),
           let value = try c.decodeIfPresent(Double.self, forKey: .roughnessValue) {
            roughnessKind = kind
            roughnessValue = value
        } else if let ks = try c.decodeIfPresent(Double.self, forKey: .roughnessHeightMetres) {
            // Migrate old sand-grain metres → ks entry (or Ra µm if tiny).
            roughnessKind = .ks
            roughnessValue = ks
        } else {
            roughnessKind = .ra
            roughnessValue = 0
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(geometryDisplayName, forKey: .geometryDisplayName)
        try c.encode(roughnessKind, forKey: .roughnessKind)
        try c.encode(roughnessValue, forKey: .roughnessValue)
        try c.encode(sandGrainHeightMetres, forKey: .roughnessHeightMetres)
        try c.encode(motion, forKey: .motion)
        try c.encode(rotationRateRadS, forKey: .rotationRateRadS)
        try c.encode(rotationAxis, forKey: .rotationAxis)
    }
}
