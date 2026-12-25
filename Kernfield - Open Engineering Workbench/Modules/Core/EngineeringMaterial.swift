//
//  EngineeringMaterial.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum MaterialCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case metals
    case plasticsConventional
    case plasticsFFF
    case composites

    var id: String { rawValue }

    /// Display title. TODO(i18n): move to LocalizableString / String Catalog for DE/EN.
    var title: String {
        switch self {
        case .metals: return L("Metals")
        case .plasticsConventional: return L("Plastics · conventional")
        case .plasticsFFF: return L("Plastics · FFF")
        case .composites: return L("Composites")
        }
    }

    var systemImage: String {
        switch self {
        case .metals: return "cube"
        case .plasticsConventional: return "drop"
        case .plasticsFFF: return "printer"
        case .composites: return "square.stack.3d.up.fill"
        }
    }
}

/// Directional set for orthotropic / print-orientation dependent properties.
/// Convention: 1 = primary / fibre / XY in-plane, 2 = transverse, 3 = through-thickness / Z.
struct DirectionalScalars: Codable, Equatable, Sendable {
    var v1: Double?
    var v2: Double?
    var v3: Double?

    init(v1: Double? = nil, v2: Double? = nil, v3: Double? = nil) {
        self.v1 = v1
        self.v2 = v2
        self.v3 = v3
    }

    var hasAny: Bool { v1 != nil || v2 != nil || v3 != nil }

    func formatted(scale: Double, unit: String, digits: Int = 0) -> String {
        func fmt(_ value: Double?) -> String {
            guard let value else { return "—" }
            return String(format: "%.\(digits)f", value / scale)
        }
        if v2 == nil && v3 == nil {
            return "\(fmt(v1)) \(unit)"
        }
        return "1: \(fmt(v1)) · 2: \(fmt(v2)) · 3: \(fmt(v3)) \(unit)"
    }
}

/// Published or measured engineering test points for one specified material state.
/// A single strength value is not a curve. The source must identify the underlying test data.
struct MaterialReferenceCurve: Codable, Equatable, Sendable {
    struct Point: Codable, Equatable, Sendable {
        var x: Double
        var stressPa: Double
    }

    var state: String
    var source: String
    var points: [Point]
    var basis: MaterialValueBasis? = nil

    func isUsable(kind: Kind) -> Bool {
        guard !state.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              points.count >= 2 else { return false }
        return points.enumerated().allSatisfy { index, point in
            point.x.isFinite && point.stressPa.isFinite && point.x >= 0 && point.stressPa >= 0 &&
            (kind != .stressStrain || point.x <= 1) &&
            (kind != .stressLife || point.x >= 1) &&
            (index == 0 || point.x > points[index - 1].x)
        }
    }

    enum Kind { case stressStrain, stressLife }
}

/// Project / catalog material with elastic, strength, and optional plasticity / anisotropy data.
struct EngineeringMaterial: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// Stable catalog key, e.g. `metal.aluminium.6061-t6`. Nil for user-defined materials.
    var catalogID: String?
    var name: String
    var category: MaterialCategory
    /// Group label inside the category, e.g. "Aluminium", "Steel", "FFF".
    var family: String
    var densityKgM3: Double
    /// Isotropic Young’s modulus [Pa]. For anisotropic entries, primary direction E₁.
    var youngsModulusPa: Double
    var poissonsRatio: Double
    var shearModulusPa: Double?

    var yieldStrengthPa: Double?
    var ultimateTensileStrengthPa: Double?
    var compressiveYieldStrengthPa: Double?
    var ultimateCompressiveStrengthPa: Double?
    /// Elongation at break A [%] (engineering strain × 100).
    var elongationAtBreakPercent: Double?
    /// Optional plastic tangent modulus [Pa] after yield.
    var plasticTangentModulusPa: Double?

    var isAnisotropic: Bool
    var youngsModulusDirectionalPa: DirectionalScalars?
    var tensileStrengthDirectionalPa: DirectionalScalars?
    var compressiveStrengthDirectionalPa: DirectionalScalars?

    var notes: String?

    /// Thermal conductivity k [W/(m·K)].
    var thermalConductivityWPerMK: Double?
    /// Specific heat capacity c [J/(kg·K)].
    var specificHeatJPerKgK: Double?
    /// Linear thermal expansion α [1/K].
    var thermalExpansionPerK: Double?
    /// Fully reversed (R = −1) fatigue strength of a polished specimen [Pa] at
    /// `fatigueStrengthCycles` (endurance limit for steels).
    var fatigueStrengthPa: Double?
    var fatigueStrengthCycles: Double?
    /// x = engineering total strain [1], y = engineering stress [Pa].
    var stressStrainReference: MaterialReferenceCurve?
    /// x = cycles N, y = fully reversed stress amplitude [Pa], R = -1.
    var stressLifeReference: MaterialReferenceCurve?
    /// In-plane shear strength [Pa].
    var shearStrengthPa: Double?
    var hardnessHV: Double?
    /// Gear endurance limits σHlim and σFlim after ISO 6336-5 [Pa].
    var gearContactLimitPa: Double?
    var gearBendingLimitPa: Double?
    /// Highest temperature for continuous use [°C].
    var serviceTemperatureCelsius: Double?
    /// Price [€/kg].
    var pricePerKg: Double?
    /// G₁₂, G₁₃, G₂₃ [Pa].
    var shearModulusDirectionalPa: DirectionalScalars?
    /// ν₁₂, ν₁₃, ν₂₃ (strain in the second direction under load in the first).
    var poissonsRatioDirectional: DirectionalScalars?
    /// Origin of the values, and further values of the same property.
    var values: [MaterialValueRecord]?
    var temperatureTable: [MaterialTemperaturePoint]?
    /// Delivery conditions, heat treatments, thickness ranges.
    var states: [MaterialState]?
    /// Evaluated own tensile tests.
    var tensileTests: [TensileTestResult]?
    /// Set on a resolved state: the material it belongs to.
    var baseMaterialID: UUID?

    init(
        id: UUID = UUID(),
        catalogID: String? = nil,
        name: String,
        category: MaterialCategory,
        family: String,
        densityKgM3: Double,
        youngsModulusPa: Double,
        poissonsRatio: Double,
        shearModulusPa: Double? = nil,
        yieldStrengthPa: Double? = nil,
        ultimateTensileStrengthPa: Double? = nil,
        compressiveYieldStrengthPa: Double? = nil,
        ultimateCompressiveStrengthPa: Double? = nil,
        elongationAtBreakPercent: Double? = nil,
        plasticTangentModulusPa: Double? = nil,
        isAnisotropic: Bool = false,
        youngsModulusDirectionalPa: DirectionalScalars? = nil,
        tensileStrengthDirectionalPa: DirectionalScalars? = nil,
        compressiveStrengthDirectionalPa: DirectionalScalars? = nil,
        notes: String? = nil,
        thermalConductivityWPerMK: Double? = nil,
        specificHeatJPerKgK: Double? = nil,
        thermalExpansionPerK: Double? = nil,
        fatigueStrengthPa: Double? = nil,
        fatigueStrengthCycles: Double? = nil,
        stressStrainReference: MaterialReferenceCurve? = nil,
        stressLifeReference: MaterialReferenceCurve? = nil,
        shearStrengthPa: Double? = nil,
        hardnessHV: Double? = nil,
        gearContactLimitPa: Double? = nil,
        gearBendingLimitPa: Double? = nil,
        serviceTemperatureCelsius: Double? = nil,
        pricePerKg: Double? = nil,
        shearModulusDirectionalPa: DirectionalScalars? = nil,
        poissonsRatioDirectional: DirectionalScalars? = nil,
        values: [MaterialValueRecord]? = nil,
        temperatureTable: [MaterialTemperaturePoint]? = nil,
        states: [MaterialState]? = nil,
        tensileTests: [TensileTestResult]? = nil
    ) {
        self.id = id
        self.catalogID = catalogID
        self.name = name
        self.category = category
        self.family = family
        self.densityKgM3 = densityKgM3
        self.youngsModulusPa = youngsModulusPa
        self.poissonsRatio = poissonsRatio
        self.shearModulusPa = shearModulusPa
        self.yieldStrengthPa = yieldStrengthPa
        self.ultimateTensileStrengthPa = ultimateTensileStrengthPa
        self.compressiveYieldStrengthPa = compressiveYieldStrengthPa
        self.ultimateCompressiveStrengthPa = ultimateCompressiveStrengthPa
        self.elongationAtBreakPercent = elongationAtBreakPercent
        self.plasticTangentModulusPa = plasticTangentModulusPa
        self.isAnisotropic = isAnisotropic
        self.youngsModulusDirectionalPa = youngsModulusDirectionalPa
        self.tensileStrengthDirectionalPa = tensileStrengthDirectionalPa
        self.compressiveStrengthDirectionalPa = compressiveStrengthDirectionalPa
        self.notes = notes
        self.thermalConductivityWPerMK = thermalConductivityWPerMK
        self.specificHeatJPerKgK = specificHeatJPerKgK
        self.thermalExpansionPerK = thermalExpansionPerK
        self.fatigueStrengthPa = fatigueStrengthPa
        self.fatigueStrengthCycles = fatigueStrengthCycles
        self.stressStrainReference = stressStrainReference
        self.stressLifeReference = stressLifeReference
        self.shearStrengthPa = shearStrengthPa
        self.hardnessHV = hardnessHV
        self.gearContactLimitPa = gearContactLimitPa
        self.gearBendingLimitPa = gearBendingLimitPa
        self.serviceTemperatureCelsius = serviceTemperatureCelsius
        self.pricePerKg = pricePerKg
        self.shearModulusDirectionalPa = shearModulusDirectionalPa
        self.poissonsRatioDirectional = poissonsRatioDirectional
        self.values = values
        self.temperatureTable = temperatureTable
        self.states = states
        self.tensileTests = tensileTests
    }

    /// Tolerates older project JSON that only stored a name / E / ν / ρ placeholder.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        catalogID = try container.decodeIfPresent(String.self, forKey: .catalogID)
        name = try container.decode(String.self, forKey: .name)
        category = try container.decodeIfPresent(MaterialCategory.self, forKey: .category) ?? .metals
        family = try container.decodeIfPresent(String.self, forKey: .family) ?? "Custom"
        densityKgM3 = try container.decodeIfPresent(Double.self, forKey: .densityKgM3) ?? 2700
        youngsModulusPa = try container.decodeIfPresent(Double.self, forKey: .youngsModulusPa) ?? 70e9
        poissonsRatio = try container.decodeIfPresent(Double.self, forKey: .poissonsRatio) ?? 0.33
        shearModulusPa = try container.decodeIfPresent(Double.self, forKey: .shearModulusPa)
        yieldStrengthPa = try container.decodeIfPresent(Double.self, forKey: .yieldStrengthPa)
        ultimateTensileStrengthPa = try container.decodeIfPresent(Double.self, forKey: .ultimateTensileStrengthPa)
        compressiveYieldStrengthPa = try container.decodeIfPresent(Double.self, forKey: .compressiveYieldStrengthPa)
        ultimateCompressiveStrengthPa = try container.decodeIfPresent(Double.self, forKey: .ultimateCompressiveStrengthPa)
        elongationAtBreakPercent = try container.decodeIfPresent(Double.self, forKey: .elongationAtBreakPercent)
        plasticTangentModulusPa = try container.decodeIfPresent(Double.self, forKey: .plasticTangentModulusPa)
        isAnisotropic = try container.decodeIfPresent(Bool.self, forKey: .isAnisotropic) ?? false
        youngsModulusDirectionalPa = try container.decodeIfPresent(DirectionalScalars.self, forKey: .youngsModulusDirectionalPa)
        tensileStrengthDirectionalPa = try container.decodeIfPresent(DirectionalScalars.self, forKey: .tensileStrengthDirectionalPa)
        compressiveStrengthDirectionalPa = try container.decodeIfPresent(DirectionalScalars.self, forKey: .compressiveStrengthDirectionalPa)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        thermalConductivityWPerMK = try container.decodeIfPresent(Double.self, forKey: .thermalConductivityWPerMK)
        specificHeatJPerKgK = try container.decodeIfPresent(Double.self, forKey: .specificHeatJPerKgK)
        thermalExpansionPerK = try container.decodeIfPresent(Double.self, forKey: .thermalExpansionPerK)
        fatigueStrengthPa = try container.decodeIfPresent(Double.self, forKey: .fatigueStrengthPa)
        fatigueStrengthCycles = try container.decodeIfPresent(Double.self, forKey: .fatigueStrengthCycles)
        stressStrainReference = try container.decodeIfPresent(MaterialReferenceCurve.self, forKey: .stressStrainReference)
        stressLifeReference = try container.decodeIfPresent(MaterialReferenceCurve.self, forKey: .stressLifeReference)
        shearStrengthPa = try container.decodeIfPresent(Double.self, forKey: .shearStrengthPa)
        hardnessHV = try container.decodeIfPresent(Double.self, forKey: .hardnessHV)
        gearContactLimitPa = try container.decodeIfPresent(Double.self, forKey: .gearContactLimitPa)
        gearBendingLimitPa = try container.decodeIfPresent(Double.self, forKey: .gearBendingLimitPa)
        serviceTemperatureCelsius = try container.decodeIfPresent(Double.self, forKey: .serviceTemperatureCelsius)
        pricePerKg = try container.decodeIfPresent(Double.self, forKey: .pricePerKg)
        shearModulusDirectionalPa = try container.decodeIfPresent(DirectionalScalars.self, forKey: .shearModulusDirectionalPa)
        poissonsRatioDirectional = try container.decodeIfPresent(DirectionalScalars.self, forKey: .poissonsRatioDirectional)
        values = try container.decodeIfPresent([MaterialValueRecord].self, forKey: .values)
        temperatureTable = try container.decodeIfPresent([MaterialTemperaturePoint].self, forKey: .temperatureTable)
        states = try container.decodeIfPresent([MaterialState].self, forKey: .states)
        tensileTests = try container.decodeIfPresent([TensileTestResult].self, forKey: .tensileTests)
        baseMaterialID = try container.decodeIfPresent(UUID.self, forKey: .baseMaterialID)
    }

    var isCatalogEntry: Bool { catalogID != nil }

    var summaryLine: String {
        var parts = [
            String(format: "E = %.3g GPa", youngsModulusPa / 1e9),
            String(format: "ν = %.2f", poissonsRatio),
            String(format: "ρ = %.0f kg/m³", densityKgM3)
        ]
        if let rm = ultimateTensileStrengthPa {
            parts.append(String(format: "Rm = %.0f MPa", rm / 1e6))
        }
        if isAnisotropic {
            parts.append("anisotropic")
        }
        return parts.joined(separator: " · ")
    }

    var elasticSummary: String {
        if isAnisotropic, let directional = youngsModulusDirectionalPa, directional.hasAny {
            return "E \(directional.formatted(scale: 1e9, unit: "GPa", digits: 1)) · ν = \(String(format: "%.2f", poissonsRatio))"
        }
        return String(
            format: "E = %.2f GPa · ν = %.2f · ρ = %.0f kg/m³",
            youngsModulusPa / 1e9,
            poissonsRatio,
            densityKgM3
        )
    }

    var strengthSummary: String {
        var parts: [String] = []
        if isAnisotropic, let tensile = tensileStrengthDirectionalPa, tensile.hasAny {
            parts.append("Rm \(tensile.formatted(scale: 1e6, unit: "MPa", digits: 0))")
        } else if let rm = ultimateTensileStrengthPa {
            parts.append(String(format: "Rm = %.0f MPa", rm / 1e6))
        }
        if let rp = yieldStrengthPa {
            parts.append(String(format: "Rp = %.0f MPa", rp / 1e6))
        }
        if isAnisotropic, let comp = compressiveStrengthDirectionalPa, comp.hasAny {
            parts.append("Rc \(comp.formatted(scale: 1e6, unit: "MPa", digits: 0))")
        } else if let rc = ultimateCompressiveStrengthPa ?? compressiveYieldStrengthPa {
            parts.append(String(format: "Rc = %.0f MPa", rc / 1e6))
        }
        if let a = elongationAtBreakPercent {
            parts.append(String(format: "A = %.0f %%", a))
        }
        return parts.isEmpty ? L("No strength data") : parts.joined(separator: " · ")
    }
}

/// On-disk shape of `Resources/Materials/catalog.json`.
struct MaterialCatalogFile: Codable, Sendable {
    var version: Int
    var materials: [EngineeringMaterial]
}

enum MaterialCatalog {
    /// Built-in library shown in the Materials workbench. Loaded once from the app bundle JSON
    /// (`Resources/Materials/catalog.json`). Values are typical handbook / datasheet midpoints.
    static let all: [EngineeringMaterial] = loadFromBundle()

    /// The catalog with every delivery condition as a material of its own.
    static let selectable: [EngineeringMaterial] = all.flatMap(\.withStates)

    static func material(id: UUID) -> EngineeringMaterial? {
        selectable.first { $0.id == id }
    }

    static func material(catalogID: String) -> EngineeringMaterial? {
        selectable.first { $0.catalogID == catalogID }
    }

    static var familiesByCategory: [(category: MaterialCategory, families: [String])] {
        MaterialCategory.allCases.map { category in
            let families = Array(Set(all.filter { $0.category == category }.map(\.family))).sorted()
            return (category, families)
        }
    }

    static func materials(category: MaterialCategory, family: String?) -> [EngineeringMaterial] {
        all.filter { material in
            material.category == category && (family == nil || material.family == family)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Loads catalog JSON from a URL (tests / tooling). Invalid payloads throw.
    static func load(from url: URL) throws -> [EngineeringMaterial] {
        let data = try Data(contentsOf: url)
        return try decodeCatalog(data: data)
    }

    /// Decodes catalog JSON data. Used by bundle load and unit tests.
    static func decodeCatalog(data: Data) throws -> [EngineeringMaterial] {
        let file = try JSONDecoder().decode(MaterialCatalogFile.self, from: data)
        guard !file.materials.isEmpty else {
            throw MaterialCatalogError.emptyCatalog
        }
        // Every number shows what it is; entries without a source of their own are handbook midpoints.
        return file.materials.map { material in
            var material = material
            for property in MaterialProperty.allCases where material[property] != nil && material.origin(property) == nil {
                material.setOrigin(property, basis: .typical, source: L("Kernfield catalog, handbook midpoint"))
            }
            return material
        }
    }

    /// Bundle lookup prefers the app module bundle (works under XCTest host).
    static func catalogURL(in bundle: Bundle = Bundle(for: MaterialCatalogBundleToken.self)) -> URL? {
        if let url = bundle.url(forResource: "catalog", withExtension: "json", subdirectory: "Materials") {
            return url
        }
        if let url = bundle.url(forResource: "catalog", withExtension: "json", subdirectory: "Resources/Materials") {
            return url
        }
        return bundle.url(forResource: "catalog", withExtension: "json")
    }

    private static func loadFromBundle() -> [EngineeringMaterial] {
        let bundle = Bundle(for: MaterialCatalogBundleToken.self)
        if let url = catalogURL(in: bundle),
           let materials = try? load(from: url),
           !materials.isEmpty {
            return materials
        }
        // Last-resort fixture so the UI / FEM picker stay usable if the resource is missing.
        return fallbackFixture
    }

    /// Minimal English fixture when bundle JSON is unavailable (e.g. misconfigured resources).
    static let fallbackFixture: [EngineeringMaterial] = [
        EngineeringMaterial(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000011") ?? UUID(),
            catalogID: "metal.aluminium.6061-t6",
            name: "Aluminium 6061-T6",
            category: .metals,
            family: "Aluminium",
            densityKgM3: 2700,
            youngsModulusPa: 68.9e9,
            poissonsRatio: 0.33,
            shearModulusPa: 26e9,
            yieldStrengthPa: 276e6,
            ultimateTensileStrengthPa: 310e6,
            compressiveYieldStrengthPa: 276e6,
            ultimateCompressiveStrengthPa: 276e6,
            elongationAtBreakPercent: 12,
            notes: L("Fallback catalog entry — bundle JSON missing")
        )
    ]
}

enum MaterialCatalogError: LocalizedError {
    case emptyCatalog

    var errorDescription: String? {
        switch self {
        case .emptyCatalog:
            return L("Material catalog JSON contained no materials.")
        }
    }
}

/// Anchor type so `Bundle(for:)` resolves the app target that owns `catalog.json`.
private final class MaterialCatalogBundleToken {}
