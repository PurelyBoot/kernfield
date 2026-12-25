//
//  MaterialProperties.swift
//  Kernfield - Open Engineering Workbench
//
//  One list of material properties for editor, charts, comparison and
//  selection; where each value comes from; values over temperature; and
//  delivery conditions that share one base material.
//

import Foundation

enum MaterialProperty: String, Codable, CaseIterable, Identifiable, Sendable {
    case density, youngsModulus, poissonsRatio, shearModulus
    case yieldStrength, tensileStrength, compressiveYield, compressiveStrength, shearStrength
    case elongation, tangentModulus, hardness
    case fatigueStrength, contactLimit, bendingLimit
    case conductivity, specificHeat, expansion, serviceTemperature
    case price

    var id: String { rawValue }

    var title: String {
        switch self {
        case .density: return L("Density ρ")
        case .youngsModulus: return L("Young’s modulus E")
        case .poissonsRatio: return L("Poisson’s ratio ν")
        case .shearModulus: return L("Shear modulus G")
        case .yieldStrength: return L("Yield strength Rp0.2")
        case .tensileStrength: return L("Tensile strength Rm")
        case .compressiveYield: return L("Compressive yield strength")
        case .compressiveStrength: return L("Compressive strength")
        case .shearStrength: return L("Shear strength")
        case .elongation: return L("Elongation at break A")
        case .tangentModulus: return L("Plastic tangent modulus")
        case .hardness: return L("Vickers hardness")
        case .fatigueStrength: return L("Fatigue strength (R = −1)")
        case .contactLimit: return L("Gear flank limit σHlim")
        case .bendingLimit: return L("Gear root limit σFlim")
        case .conductivity: return L("Thermal conductivity k")
        case .specificHeat: return L("Specific heat c")
        case .expansion: return L("Thermal expansion α")
        case .serviceTemperature: return L("Service temperature, long-term")
        case .price: return L("Price")
        }
    }

    /// Unit shown and typed; `scale` × shown value = stored SI value.
    var unit: String {
        switch self {
        case .density: return "kg/m³"
        case .youngsModulus, .shearModulus, .tangentModulus: return "GPa"
        case .poissonsRatio: return ""
        case .yieldStrength, .tensileStrength, .compressiveYield, .compressiveStrength, .shearStrength, .fatigueStrength, .contactLimit, .bendingLimit: return "MPa"
        case .elongation: return "%"
        case .hardness: return "HV"
        case .conductivity: return "W/(m·K)"
        case .specificHeat: return "J/(kg·K)"
        case .expansion: return "10⁻⁶/K"
        case .serviceTemperature: return "°C"
        case .price: return "€/kg"
        }
    }

    var scale: Double {
        switch unit {
        case "GPa": return 1e9
        case "MPa": return 1e6
        case "10⁻⁶/K": return 1e-6
        default: return 1
        }
    }

    /// Without these there is no material.
    var isRequired: Bool { self == .density || self == .youngsModulus || self == .poissonsRatio }

    /// Suited for a logarithmic axis.
    var isPositive: Bool { self != .serviceTemperature && self != .poissonsRatio }

    static let mechanical: [MaterialProperty] = [.density, .youngsModulus, .poissonsRatio, .shearModulus]
    static let strength: [MaterialProperty] = [.yieldStrength, .tensileStrength, .compressiveYield, .compressiveStrength, .shearStrength, .elongation, .tangentModulus, .hardness]
    static let fatigue: [MaterialProperty] = [.fatigueStrength, .contactLimit, .bendingLimit]
    static let thermal: [MaterialProperty] = [.conductivity, .specificHeat, .expansion, .serviceTemperature]

    static var groups: [(title: String, properties: [MaterialProperty])] {
        [(L("Elastic"), mechanical), (L("Strength"), strength), (L("Fatigue and gears"), fatigue), (L("Thermal"), thermal), (L("Cost"), [.price])]
    }

    func formatted(_ value: Double) -> String {
        let shown = value / scale
        let text = shown.formatted(.number.precision(.significantDigits(1...4)).grouping(.never))
        return unit.isEmpty ? text : text + " " + unit
    }
}

/// What a number stands for. Design against a mean value means that about half of all parts lie below it.
enum MaterialValueBasis: String, Codable, CaseIterable, Identifiable, Sendable {
    case minimum, characteristic, mean, measured, typical, estimated

    var id: String { rawValue }
    var title: String {
        switch self {
        case .minimum: return L("Minimum value")
        case .characteristic: return L("5 % fractile")
        case .mean: return L("Mean value")
        case .measured: return L("Own measurement")
        case .typical: return L("Typical value")
        case .estimated: return L("Estimate")
        }
    }

    /// Safe to compare a stress with, without further allowance for scatter.
    var isLowerBound: Bool { self == .minimum || self == .characteristic }
}

/// One value of one property with its origin. A property can have several; the active one is what modules calculate with.
struct MaterialValueRecord: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var property: MaterialProperty
    /// SI value, as stored in the material.
    var value: Double
    var basis: MaterialValueBasis
    var source: String
    var isActive = true
    /// Scatter of a test series.
    var standardDeviation: Double?
    var sampleCount: Int?
}

struct MaterialTemperaturePoint: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var celsius: Double
    var youngsModulusPa: Double?
    var yieldStrengthPa: Double?
    var tensileStrengthPa: Double?
    var expansionPerK: Double?
    var conductivityWPerMK: Double?
    var specificHeatJPerKgK: Double?

    init(id: UUID = UUID(), celsius: Double, youngsModulusPa: Double? = nil, yieldStrengthPa: Double? = nil, tensileStrengthPa: Double? = nil,
         expansionPerK: Double? = nil, conductivityWPerMK: Double? = nil, specificHeatJPerKgK: Double? = nil) {
        self.id = id
        self.celsius = celsius
        self.youngsModulusPa = youngsModulusPa
        self.yieldStrengthPa = yieldStrengthPa
        self.tensileStrengthPa = tensileStrengthPa
        self.expansionPerK = expansionPerK
        self.conductivityWPerMK = conductivityWPerMK
        self.specificHeatJPerKgK = specificHeatJPerKgK
    }

    /// Columns with the property they belong to.
    static let columns: [(property: MaterialProperty, path: WritableKeyPath<MaterialTemperaturePoint, Double?> & Sendable)] = [
        (.youngsModulus, \.youngsModulusPa), (.yieldStrength, \.yieldStrengthPa), (.tensileStrength, \.tensileStrengthPa),
        (.expansion, \.expansionPerK), (.conductivity, \.conductivityWPerMK), (.specificHeat, \.specificHeatJPerKgK)
    ]
}

/// Delivery condition, heat treatment, thickness range or print setting. It only lists what differs from the base material.
struct MaterialState: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// Stable key of a catalog state, appended to the catalog ID of the material.
    var key: String?
    var name: String
    /// How the state is made, e.g. quenched and tempered at 600 °C.
    var process: String = ""
    var values: [MaterialValueRecord] = []
    var stressStrain: MaterialReferenceCurve?
    var stressLife: MaterialReferenceCurve?
}

extension EngineeringMaterial {
    subscript(property: MaterialProperty) -> Double? {
        get {
            switch property {
            case .density: return densityKgM3
            case .youngsModulus: return youngsModulusPa
            case .poissonsRatio: return poissonsRatio
            case .shearModulus: return shearModulusPa
            case .yieldStrength: return yieldStrengthPa
            case .tensileStrength: return ultimateTensileStrengthPa
            case .compressiveYield: return compressiveYieldStrengthPa
            case .compressiveStrength: return ultimateCompressiveStrengthPa
            case .shearStrength: return shearStrengthPa
            case .elongation: return elongationAtBreakPercent
            case .tangentModulus: return plasticTangentModulusPa
            case .hardness: return hardnessHV
            case .fatigueStrength: return fatigueStrengthPa
            case .contactLimit: return gearContactLimitPa
            case .bendingLimit: return gearBendingLimitPa
            case .conductivity: return thermalConductivityWPerMK
            case .specificHeat: return specificHeatJPerKgK
            case .expansion: return thermalExpansionPerK
            case .serviceTemperature: return serviceTemperatureCelsius
            case .price: return pricePerKg
            }
        }
        set {
            switch property {
            case .density: densityKgM3 = newValue ?? densityKgM3
            case .youngsModulus: youngsModulusPa = newValue ?? youngsModulusPa
            case .poissonsRatio: poissonsRatio = newValue ?? poissonsRatio
            case .shearModulus: shearModulusPa = newValue
            case .yieldStrength: yieldStrengthPa = newValue
            case .tensileStrength: ultimateTensileStrengthPa = newValue
            case .compressiveYield: compressiveYieldStrengthPa = newValue
            case .compressiveStrength: ultimateCompressiveStrengthPa = newValue
            case .shearStrength: shearStrengthPa = newValue
            case .elongation: elongationAtBreakPercent = newValue
            case .tangentModulus: plasticTangentModulusPa = newValue
            case .hardness: hardnessHV = newValue
            case .fatigueStrength: fatigueStrengthPa = newValue
            case .contactLimit: gearContactLimitPa = newValue
            case .bendingLimit: gearBendingLimitPa = newValue
            case .conductivity: thermalConductivityWPerMK = newValue
            case .specificHeat: specificHeatJPerKgK = newValue
            case .expansion: thermalExpansionPerK = newValue
            case .serviceTemperature: serviceTemperatureCelsius = newValue
            case .price: pricePerKg = newValue
            }
        }
    }

    // MARK: Origin of values

    func records(_ property: MaterialProperty) -> [MaterialValueRecord] { (values ?? []).filter { $0.property == property } }

    /// Origin of the value modules use; nil when nothing is recorded or the value was changed since.
    func origin(_ property: MaterialProperty) -> MaterialValueRecord? {
        guard let value = self[property] else { return nil }
        return records(property).first { $0.isActive && abs($0.value - value) <= 1e-6 * max(abs(value), 1e-12) }
    }

    /// Adds a value; an active one becomes the value modules use.
    mutating func add(_ record: MaterialValueRecord) {
        var all = values ?? []
        if record.isActive {
            for i in all.indices where all[i].property == record.property { all[i].isActive = false }
            self[record.property] = record.value
        }
        all.removeAll { $0.id == record.id }
        all.append(record)
        values = all
    }

    mutating func activate(record id: UUID) {
        guard var record = values?.first(where: { $0.id == id }) else { return }
        record.isActive = true
        add(record)
    }

    /// Sets a value by hand and keeps its record in step.
    mutating func set(_ property: MaterialProperty, _ value: Double?) {
        let known = records(property).first { $0.isActive }
        if property.isRequired, value == nil { return }
        self[property] = value
        guard var known else { return }
        guard let value else { values?.removeAll { $0.id == known.id }; return }
        guard known.value != value else { return }
        known.value = value
        // The scatter belonged to the old number.
        known.standardDeviation = nil; known.sampleCount = nil
        values = values?.map { $0.id == known.id ? known : $0 }
    }

    mutating func setOrigin(_ property: MaterialProperty, basis: MaterialValueBasis, source: String) {
        guard let value = self[property] else { return }
        if var record = origin(property) {
            record.basis = basis; record.source = source
            values = values?.map { $0.id == record.id ? record : $0 }
        } else {
            add(MaterialValueRecord(property: property, value: value, basis: basis, source: source))
        }
    }

    // MARK: States

    /// Selectable materials: the base and one per state.
    var withStates: [EngineeringMaterial] { [self] + (states ?? []).map(resolved) }

    func resolved(_ state: MaterialState) -> EngineeringMaterial {
        var out = self
        out.states = nil
        out.id = state.id
        out.baseMaterialID = id
        out.catalogID = catalogID.map { $0 + "#" + (state.key ?? state.id.uuidString) }
        out.name = name + " · " + state.name
        let changed = Set(state.values.filter(\.isActive).map(\.property))
        for record in state.values { out.add(record) }
        // Strength data that was measured on the base does not carry over to a state with another strength.
        if changed.contains(.yieldStrength) || changed.contains(.tensileStrength) {
            if !changed.contains(.compressiveYield) { out.compressiveYieldStrengthPa = compressiveYieldStrengthPa == yieldStrengthPa ? out.yieldStrengthPa : nil }
            if !changed.contains(.compressiveStrength) { out.ultimateCompressiveStrengthPa = ultimateCompressiveStrengthPa == ultimateTensileStrengthPa ? out.ultimateTensileStrengthPa : nil }
            if !changed.contains(.fatigueStrength) { out.fatigueStrengthPa = nil; out.fatigueStrengthCycles = nil }
            for property in [MaterialProperty.shearStrength, .hardness, .contactLimit, .bendingLimit, .tangentModulus] where !changed.contains(property) { out[property] = nil }
            // Where the base has the same value in compression, so has the state; its record keeps its ID, so equal materials stay equal.
            for (compression, tension) in [(MaterialProperty.compressiveYield, MaterialProperty.yieldStrength), (.compressiveStrength, .tensileStrength)] where !changed.contains(compression) {
                guard let i = out.values?.firstIndex(where: { $0.property == compression && $0.isActive }) else { continue }
                if let value = out[compression], let origin = out.origin(tension) {
                    out.values?[i].value = value; out.values?[i].basis = origin.basis; out.values?[i].source = origin.source
                    out.values?[i].standardDeviation = nil; out.values?[i].sampleCount = nil
                } else { out.values?.remove(at: i) }
            }
            out.stressStrainReference = nil
            out.stressLifeReference = nil
            out.tensileTests = nil
            out.temperatureTable = temperatureTable?.map { var p = $0; p.yieldStrengthPa = nil; p.tensileStrengthPa = nil; return p }
        }
        if let curve = state.stressStrain { out.stressStrainReference = curve }
        if let curve = state.stressLife { out.stressLifeReference = curve }
        if !state.process.isEmpty { out.notes = [notes, state.process].compactMap { $0 }.joined(separator: "\n") }
        return out
    }

    // MARK: Temperature

    /// Value at a temperature from the own table, linear in between, the last value outside. nil without a table for it.
    func tabulated(_ property: MaterialProperty, at celsius: Double) -> Double? {
        guard let path = MaterialTemperaturePoint.columns.first(where: { $0.property == property })?.path else { return nil }
        let rows = (temperatureTable ?? []).compactMap { p in p[keyPath: path].map { (t: p.celsius, v: $0) } }.sorted { $0.t < $1.t }
        guard let first = rows.first, let last = rows.last else { return nil }
        if celsius <= first.t { return first.v }
        if celsius >= last.t { return last.v }
        let i = rows.firstIndex { $0.t >= celsius }!
        let a = rows[i - 1], b = rows[i]
        return a.v + (b.v - a.v) * (celsius - a.t) / max(b.t - a.t, 1e-9)
    }

    // MARK: Checks and handing on

    /// The part of the material that decides a solver input, so sources, states and prices never mark a result as outdated.
    var solverInputs: EngineeringMaterial {
        var out = self
        out.values = nil; out.states = nil; out.tensileTests = nil; out.baseMaterialID = nil
        out.shearStrengthPa = nil; out.hardnessHV = nil; out.pricePerKg = nil; out.serviceTemperatureCelsius = nil
        out.gearContactLimitPa = nil; out.gearBendingLimitPa = nil
        return out
    }

    /// Problems that would lead to a wrong calculation.
    var problems: [String] {
        var out: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(L("The material needs a name.")) }
        for property in MaterialProperty.allCases where property != .serviceTemperature {
            guard let value = self[property] else { continue }
            // Carbon fibre shrinks along the fibre when it gets warm.
            if property == .expansion, value.isFinite { continue }
            if !value.isFinite || value < 0 || (value == 0 && property != .poissonsRatio) { out.append(L("\(property.title) must be greater than zero.")) }
        }
        if poissonsRatio >= 0.5 { out.append(L("Poisson’s ratio must be below 0.5.")) }
        if let rp = yieldStrengthPa, let rm = ultimateTensileStrengthPa, rp > rm { out.append(L("The yield strength is above the tensile strength.")) }
        if isAnisotropic, youngsModulusDirectionalPa?.hasAny == true, FEMMaterialCards.orthotropicConstants(self) == nil {
            out.append(L("These direction-dependent values contradict each other: no material can have this stiffness. Check the Poisson ratios."))
        }
        let temperatures = (temperatureTable ?? []).map(\.celsius)
        if Set(temperatures).count != temperatures.count { out.append(L("The temperature table lists a temperature twice.")) }
        for row in temperatureTable ?? [] {
            for column in MaterialTemperaturePoint.columns where column.property != .expansion {
                if let value = row[keyPath: column.path], !(value > 0) { out.append(L("\(column.property.title) must be greater than zero.")) }
            }
        }
        if let curve = stressStrainReference, !curve.isUsable(kind: .stressStrain) {
            out.append(L("The stress–strain curve needs state, source and at least two points with rising strain."))
        }
        if let curve = stressLifeReference, !curve.isUsable(kind: .stressLife) {
            out.append(L("The S–N curve needs state, source and at least two points with rising cycle numbers."))
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// Hint next to a safety factor that rests on a value about half of all parts fall short of.
    var strengthBasisHint: String? {
        guard yieldStrengthPa != nil else { return nil }
        guard let origin = origin(.yieldStrength) else { return L("The origin of the yield strength is not recorded. Check it before release.") }
        if origin.basis.isLowerBound { return nil }
        return L("Yield strength: \(origin.basis.title). This is not a guaranteed minimum, real parts can be weaker.")
    }
}
