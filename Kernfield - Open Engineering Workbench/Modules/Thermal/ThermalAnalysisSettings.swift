//
//  ThermalAnalysisSettings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum ThermalWorkbenchStep: Int, CaseIterable, Identifiable, Hashable {
    case setup = 0
    case network = 1
    case run = 2
    case results = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .setup: return L("Setup")
        case .network: return L("Network")
        case .run: return L("Run")
        case .results: return L("Results")
        }
    }
}

enum ThermalAnalysisMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case steadyLumped
    case transientLumped
    /// Temperature field on the voxel mesh, solved by CalculiX.
    case steadyField
    case transientField
    case conjugateCFD

    var id: String { rawValue }

    var title: String {
        switch self {
        case .steadyLumped: return L("Steady lumped (MVP)")
        case .transientLumped: return L("Transient lumped")
        case .steadyField: return L("3D field, steady (CalculiX)")
        case .transientField: return L("3D field, transient (CalculiX)")
        case .conjugateCFD: return L("Conjugate / CFD-coupled (later)")
        }
    }

    var isField: Bool { self == .steadyField || self == .transientField }
    var isTransient: Bool { self == .transientLumped || self == .transientField }
}

enum ThermalMediumKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case solid
    case liquid
    case gas
    case interface

    var id: String { rawValue }

    var title: String {
        switch self {
        case .solid: return L("Solid part")
        case .liquid: return L("Liquid")
        case .gas: return L("Gas")
        case .interface: return L("Contact / interface")
        }
    }
}

struct ThermalBody: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var medium: ThermalMediumKind
    /// Initial temperature [°C]; fixedTemperatureCelsius takes precedence when set.
    var temperatureCelsius: Double
    /// Thermal mass m·cp [J/K]. Used by the lumped network.
    var thermalCapacityJK: Double
    /// Optional link to a geometry reference display name.
    var geometryDisplayName: String?
    var heatInputWatts: Double
    var ambientConductanceWK: Double
    var fixedTemperatureCelsius: Double?

    init(
        id: UUID = UUID(),
        name: String = L("Body"),
        medium: ThermalMediumKind = .solid,
        temperatureCelsius: Double = 20,
        thermalCapacityJK: Double = 500,
        geometryDisplayName: String? = nil,
        heatInputWatts: Double = 0,
        ambientConductanceWK: Double = 0.5,
        fixedTemperatureCelsius: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.medium = medium
        self.temperatureCelsius = temperatureCelsius
        self.thermalCapacityJK = thermalCapacityJK
        self.geometryDisplayName = geometryDisplayName
        self.heatInputWatts = heatInputWatts
        self.ambientConductanceWK = ambientConductanceWK
        self.fixedTemperatureCelsius = fixedTemperatureCelsius
    }
    enum CodingKeys: String, CodingKey {
        case id, name, medium, temperatureCelsius, thermalCapacityJK, geometryDisplayName
        case heatInputWatts, ambientConductanceWK, fixedTemperatureCelsius
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        medium = try c.decode(ThermalMediumKind.self, forKey: .medium)
        temperatureCelsius = try c.decode(Double.self, forKey: .temperatureCelsius)
        thermalCapacityJK = try c.decode(Double.self, forKey: .thermalCapacityJK)
        geometryDisplayName = try c.decodeIfPresent(String.self, forKey: .geometryDisplayName)
        heatInputWatts = try c.decodeIfPresent(Double.self, forKey: .heatInputWatts) ?? 0
        ambientConductanceWK = try c.decodeIfPresent(Double.self, forKey: .ambientConductanceWK) ?? 0.5
        fixedTemperatureCelsius = try c.decodeIfPresent(Double.self, forKey: .fixedTemperatureCelsius)
    }
}

struct ThermalCoupling: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var fromBodyID: UUID
    var toBodyID: UUID
    /// Conductance UA [W/K] between the two nodes (conduction or convection lump).
    var conductanceWK: Double

    init(
        id: UUID = UUID(),
        name: String = L("Coupling"),
        fromBodyID: UUID,
        toBodyID: UUID,
        conductanceWK: Double = 10
    ) {
        self.id = id
        self.name = name
        self.fromBodyID = fromBodyID
        self.toBodyID = toBodyID
        self.conductanceWK = conductanceWK
    }
}

/// A boundary condition applied to a reconstructed STL surface. Areas in STL are
/// stored in mm² and are converted to m² by the thermal network solver.
enum ThermalSurfaceConditionKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case heatFlux
    case convection
    case fixedTemperature
    /// Mechanical clamp for the thermal-stress option of the 3D field.
    case clamped

    var id: String { rawValue }

    var title: String {
        switch self {
        case .heatFlux: return L("Heat flux")
        case .convection: return L("Convection")
        case .fixedTemperature: return L("Fixed temperature")
        case .clamped: return L("Clamped (thermal stress)")
        }
    }
}

struct ThermalSurfaceCondition: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var bodyID: UUID
    /// Project geometry that supplied the picked triangles, when available.
    var geometryID: UUID?
    var region: FEMFaceRegion
    var kind: ThermalSurfaceConditionKind
    /// Heat flux [W/m²], positive into the body.
    var heatFluxWattsPerSquareMetre: Double
    /// Film coefficient [W/(m²·K)].
    var filmCoefficientWattsPerSquareMetreKelvin: Double
    var ambientTemperatureCelsius: Double
    var fixedTemperatureCelsius: Double

    init(
        id: UUID = UUID(), name: String = L("Surface condition"), bodyID: UUID,
        geometryID: UUID? = nil, region: FEMFaceRegion,
        kind: ThermalSurfaceConditionKind = .heatFlux,
        heatFluxWattsPerSquareMetre: Double = 0,
        filmCoefficientWattsPerSquareMetreKelvin: Double = 10,
        ambientTemperatureCelsius: Double = 20,
        fixedTemperatureCelsius: Double = 20
    ) {
        self.id = id; self.name = name; self.bodyID = bodyID; self.geometryID = geometryID
        self.region = region; self.kind = kind
        self.heatFluxWattsPerSquareMetre = heatFluxWattsPerSquareMetre
        self.filmCoefficientWattsPerSquareMetreKelvin = filmCoefficientWattsPerSquareMetreKelvin
        self.ambientTemperatureCelsius = ambientTemperatureCelsius
        self.fixedTemperatureCelsius = fixedTemperatureCelsius
    }

    var areaSquareMetres: Double { region.area * 1e-6 }
}

struct ThermalAnalysisSettings: Equatable, Codable, Sendable {
    var mode: ThermalAnalysisMode
    var ambientCelsius: Double
    var bodies: [ThermalBody]
    var couplings: [ThermalCoupling]
    var surfaceConditions: [ThermalSurfaceCondition]
    /// Transient horizon [s] (ignored for steady).
    var durationSeconds: Double
    var timeStepSeconds: Double
    /// 3D field (CalculiX) inputs.
    var field = ThermalFieldSettings()

    static let standard: ThermalAnalysisSettings = {
        let hot = ThermalBody(name: L("Hot solid"), medium: .solid, temperatureCelsius: 80, thermalCapacityJK: 800)
        let fluid = ThermalBody(name: L("Coolant"), medium: .liquid, temperatureCelsius: 25, thermalCapacityJK: 2000)
        return ThermalAnalysisSettings(
            mode: .steadyLumped,
            ambientCelsius: 20,
            bodies: [hot, fluid],
            couplings: [
                ThermalCoupling(name: L("Convection"), fromBodyID: hot.id, toBodyID: fluid.id, conductanceWK: 25)
            ],
            surfaceConditions: [],
            durationSeconds: 120,
            timeStepSeconds: 1
        )
    }()

    init(
        mode: ThermalAnalysisMode,
        ambientCelsius: Double,
        bodies: [ThermalBody],
        couplings: [ThermalCoupling],
        surfaceConditions: [ThermalSurfaceCondition] = [],
        durationSeconds: Double,
        timeStepSeconds: Double
    ) {
        self.mode = mode; self.ambientCelsius = ambientCelsius; self.bodies = bodies
        self.couplings = couplings; self.surfaceConditions = surfaceConditions
        self.durationSeconds = durationSeconds; self.timeStepSeconds = timeStepSeconds
    }

    enum CodingKeys: String, CodingKey {
        case mode, ambientCelsius, bodies, couplings, surfaceConditions, durationSeconds, timeStepSeconds, field
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(ThermalAnalysisMode.self, forKey: .mode)
        ambientCelsius = try c.decode(Double.self, forKey: .ambientCelsius)
        bodies = try c.decode([ThermalBody].self, forKey: .bodies)
        couplings = try c.decode([ThermalCoupling].self, forKey: .couplings)
        surfaceConditions = try c.decodeIfPresent([ThermalSurfaceCondition].self, forKey: .surfaceConditions) ?? []
        durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        timeStepSeconds = try c.decode(Double.self, forKey: .timeStepSeconds)
        field = try c.decodeIfPresent(ThermalFieldSettings.self, forKey: .field) ?? ThermalFieldSettings()
    }
}
