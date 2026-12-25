//
//  MaterialSelection.swift
//  Kernfield - Open Engineering Workbench
//
//  Material choice after Ashby: requirements filter, a performance index
//  ranks. Values are taken at operating temperature where they are known.
//

import Foundation

struct MaterialRequirement: Equatable, Identifiable, Sendable {
    enum Limit: String, CaseIterable, Identifiable, Sendable {
        case atLeast, atMost
        var id: String { rawValue }
        var title: String { self == .atLeast ? "≥" : "≤" }
    }
    var id = UUID()
    var property: MaterialProperty
    var limit: Limit = .atLeast
    /// SI value.
    var value: Double
}

/// What the part has to do. Each index is the group of properties that makes it lightest or cheapest.
enum MaterialObjective: String, CaseIterable, Identifiable, Sendable {
    case lightStiffTie, lightStiffBeam, lightStiffPlate
    case lightStrongTie, lightStrongBeam, lightStrongPlate
    case cheapStrongTie, spring, heatSink, lowThermalStress

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lightStiffTie: return L("Light and stiff: rod in tension")
        case .lightStiffBeam: return L("Light and stiff: beam in bending")
        case .lightStiffPlate: return L("Light and stiff: plate in bending")
        case .lightStrongTie: return L("Light and strong: rod in tension")
        case .lightStrongBeam: return L("Light and strong: beam in bending")
        case .lightStrongPlate: return L("Light and strong: plate in bending")
        case .cheapStrongTie: return L("Cheap and strong: rod in tension")
        case .spring: return L("Spring: most energy per mass")
        case .heatSink: return L("Heat sink: conducts heat, light")
        case .lowThermalStress: return L("Little distortion from heat")
        }
    }

    var formula: String {
        switch self {
        case .lightStiffTie: return "E / ρ"
        case .lightStiffBeam: return "E^(1/2) / ρ"
        case .lightStiffPlate: return "E^(1/3) / ρ"
        case .lightStrongTie: return "Rp / ρ"
        case .lightStrongBeam: return "Rp^(2/3) / ρ"
        case .lightStrongPlate: return "Rp^(1/2) / ρ"
        case .cheapStrongTie: return "Rp / (ρ · €)"
        case .spring: return "Rp² / (E · ρ)"
        case .heatSink: return "k / ρ"
        case .lowThermalStress: return "k / α"
        }
    }

    /// Property with exponent; the index is their product.
    var factors: [(property: MaterialProperty, exponent: Double)] {
        switch self {
        case .lightStiffTie: return [(.youngsModulus, 1), (.density, -1)]
        case .lightStiffBeam: return [(.youngsModulus, 0.5), (.density, -1)]
        case .lightStiffPlate: return [(.youngsModulus, 1.0 / 3), (.density, -1)]
        case .lightStrongTie: return [(.yieldStrength, 1), (.density, -1)]
        case .lightStrongBeam: return [(.yieldStrength, 2.0 / 3), (.density, -1)]
        case .lightStrongPlate: return [(.yieldStrength, 0.5), (.density, -1)]
        case .cheapStrongTie: return [(.yieldStrength, 1), (.density, -1), (.price, -1)]
        case .spring: return [(.yieldStrength, 2), (.youngsModulus, -1), (.density, -1)]
        case .heatSink: return [(.conductivity, 1), (.density, -1)]
        case .lowThermalStress: return [(.conductivity, 1), (.expansion, -1)]
        }
    }

    /// Axes on which lines of equal index are straight.
    var axes: (x: MaterialProperty, y: MaterialProperty) {
        let f = factors
        return self == .spring ? (.youngsModulus, .yieldStrength) : (f[1].property, f[0].property)
    }
}

struct MaterialSelection: Equatable, Sendable {
    var requirements: [MaterialRequirement] = []
    var categories: Set<MaterialCategory> = Set(MaterialCategory.allCases)
    var objective: MaterialObjective = .lightStrongTie
    var operatingCelsius = 20.0
    /// Only values that are a guaranteed minimum or a 5 % fractile count as strength.
    var needsLowerBounds = false

    struct Candidate: Identifiable, Equatable, Sendable {
        var id: UUID { material.id }
        var material: EngineeringMaterial
        var index: Double
        /// Index ÷ best index.
        var relative: Double = 1
        /// Things to check before the choice is final.
        var notes: [String] = []
    }
    struct Rejection: Identifiable, Equatable, Sendable {
        var id: UUID { material.id }
        var material: EngineeringMaterial
        var reasons: [String]
        /// Not too weak, but a needed value is not known.
        var isMissingData: Bool
    }
    struct Result: Equatable, Sendable {
        var candidates: [Candidate] = []
        var rejected: [Rejection] = []
    }

    /// Value at a temperature and whether that temperature was considered.
    static func value(_ property: MaterialProperty, of material: EngineeringMaterial, at celsius: Double) -> (value: Double, isAtTemperature: Bool)? {
        guard let cold = material[property] else { return nil }
        if abs(celsius - 20) < 1 { return (cold, true) }
        if let hot = material.tabulated(property, at: celsius) { return (hot, true) }
        if property == .youngsModulus || property == .yieldStrength, let curve = FEMTemperatureSettings.eurocode(material), let first = curve.first {
            if celsius < first.t { return (cold, false) }
            guard let i = curve.firstIndex(where: { $0.t >= celsius }) else { return (cold * (property == .youngsModulus ? curve.last!.e : curve.last!.y), false) }
            if i == 0 { return (cold, true) }
            let a = curve[i - 1], b = curve[i], f = (celsius - a.t) / (b.t - a.t)
            return (cold * (property == .youngsModulus ? a.e + (b.e - a.e) * f : a.y + (b.y - a.y) * f), true)
        }
        return (cold, false)
    }

    func evaluate(_ materials: [EngineeringMaterial]) -> Result {
        var out = Result()
        let isWarm = abs(operatingCelsius - 20) >= 1
        let strengths: Set<MaterialProperty> = [.yieldStrength, .tensileStrength, .compressiveYield, .compressiveStrength, .shearStrength]
        for material in materials where categories.contains(material.category) {
            var failed: [String] = [], missing: [String] = [], notes: [String] = [], unadjusted: [String] = [], loose: [String] = []
            func value(_ property: MaterialProperty) -> Double? {
                guard let found = Self.value(property, of: material, at: operatingCelsius) else { return nil }
                if !found.isAtTemperature, property != .density, property != .price, property != .poissonsRatio, property != .serviceTemperature, !unadjusted.contains(property.title) {
                    unadjusted.append(property.title)
                }
                if strengths.contains(property), material.origin(property)?.basis.isLowerBound != true, !loose.contains(property.title) { loose.append(property.title) }
                return found.value
            }
            if let limit = material.serviceTemperatureCelsius, operatingCelsius > limit {
                failed.append(L("Continuous use only up to \(MaterialProperty.serviceTemperature.formatted(limit))"))
            }
            for requirement in requirements {
                guard let v = value(requirement.property) else { missing.append(L("\(requirement.property.title) is not known")); continue }
                let isMet = requirement.limit == .atLeast ? v >= requirement.value * (1 - 1e-9) : v <= requirement.value * (1 + 1e-9)
                if !isMet { failed.append("\(requirement.property.title) \(requirement.property.formatted(v))") }
            }
            var index = 1.0
            for factor in objective.factors {
                guard let v = value(factor.property), v > 0 else {
                    let text = L("\(factor.property.title) is not known")
                    if !missing.contains(text) { missing.append(text) }
                    continue
                }
                index *= pow(v, factor.exponent)
            }
            if needsLowerBounds { failed += loose.map { L("\($0) is not a guaranteed minimum") } }
            if !failed.isEmpty || !missing.isEmpty {
                out.rejected.append(Rejection(material: material, reasons: failed + missing, isMissingData: failed.isEmpty))
                continue
            }
            if !needsLowerBounds, !loose.isEmpty { notes.append(L("\(loose.joined(separator: ", ")): not a guaranteed minimum")) }
            if isWarm, !unadjusted.isEmpty { notes.append(L("\(unadjusted.joined(separator: ", ")): room temperature value")) }
            if isWarm, material.serviceTemperatureCelsius == nil { notes.append(L("Highest service temperature not known")) }
            if material.isAnisotropic { notes.append(L("Direction-dependent: values hold along direction 1 only")) }
            out.candidates.append(Candidate(material: material, index: index, notes: notes))
        }
        out.candidates.sort { $0.index == $1.index ? $0.material.name < $1.material.name : $0.index > $1.index }
        if let best = out.candidates.first?.index, best > 0 { for i in out.candidates.indices { out.candidates[i].relative = out.candidates[i].index / best } }
        out.rejected.sort { $0.isMissingData != $1.isMissingData ? $0.isMissingData : $0.material.name.localizedCaseInsensitiveCompare($1.material.name) == .orderedAscending }
        return out
    }

    /// End points of the line on which every material is as good as this one, clipped to a log–log window. nil if the index does not lie in the plane.
    func guide(through material: EngineeringMaterial, x: MaterialProperty, y: MaterialProperty, xRange: ClosedRange<Double>) -> [(x: Double, y: Double)]? {
        let factors = objective.factors
        guard Set(factors.map(\.property)) == [x, y] || (objective == .spring && x == .youngsModulus && y == .yieldStrength),
              let a = factors.first(where: { $0.property == x })?.exponent, let b = factors.first(where: { $0.property == y })?.exponent,
              let px = material[x], let py = material[y], px > 0, py > 0 else { return nil }
        return [xRange.lowerBound, xRange.upperBound].map { ($0, py * pow($0 / px, -a / b)) }
    }
}
