import Foundation

enum GearTrainKind: String, Codable, CaseIterable, Identifiable {
    case cylindrical, planetary, fsCompoundFixedCarrier
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cylindrical: return L("Spur gear pair")
        case .planetary: return L("Planetary gear")
        case .fsCompoundFixedCarrier: return L("Compound planetary · FS 1.5-stage")
        }
    }
}

enum PlanetMember: String, Codable, CaseIterable, Identifiable {
    case sun, ring, carrier
    var id: String { rawValue }
    var title: String { switch self { case .sun: return L("Sun"); case .ring: return L("Ring"); case .carrier: return L("Carrier") } }
}

struct GearStageConnection: Codable, Equatable {
    var input: PlanetMember = .sun
    var output: PlanetMember = .carrier
    var fixed: PlanetMember { PlanetMember.allCases.first { $0 != input && $0 != output } ?? .ring }
}

struct GearSizingSettings: Codable, Equatable {
    var kind: GearTrainKind = .planetary
    /// Magnitude; direction is calculated and reported separately.
    var targetRatio = 12.5
    var normalModuleMM = 1.5
    var pressureAngleDegrees = 20.0
    var helixAngleDegrees = 0.0
    var faceWidthMM = 15.0
    var stages = 2
    var planetCount = 3
    var minimumTeeth = 18
    var maximumTeeth = 120
    var ratioTolerancePercent = 2.0
    var maximumCenterDistanceMM = 0.0 // zero = unconstrained
    var connections = [GearStageConnection(input: .sun, output: .ring), GearStageConnection(), GearStageConnection()]
    /// Strength check inputs; nil in projects saved before the check existed.
    var load: GearLoadSettings? = nil
    var loadOrStandard: GearLoadSettings { load ?? .standard }
    static let standard = GearSizingSettings()
}

struct GearStageCandidate: Identifiable, Sendable {
    var z1: Int // pinion / sun
    var z2: Int // gear / planet
    /// Second planet of a compound fixed-carrier train, coaxial and rigid with z2.
    var z3: Int?
    var ring: Int? // positive physical count
    var ratio: Double // signed n_input / n_output
    var centerMM: Double
    var d1MM: Double
    var d2MM: Double
    var d3MM: Double?
    var ringDiameterMM: Double?
    var planetClearanceMM: Double?
    var warnings: String
    var id: String { "\(z1)-\(z2)-\(z3 ?? 0)-\(ring ?? 0)" }
}

struct GearTrainCandidate: Identifiable, Sendable {
    var stages: [GearStageCandidate]
    var ratio: Double { stages.reduce(1) { $0 * $1.ratio } }
    var id: String { stages.map(\.id).joined(separator: "/") }
    var largestDiameterMM: Double { stages.map { max($0.d1MM, $0.d2MM, $0.ringDiameterMM ?? 0) }.max() ?? 0 }
}

struct GearSearchResult: Sendable {
    var candidates: [GearTrainCandidate]
    var evaluatedStageGeometries: Int
    var message: String
}

enum GearSizing {
    /// Willis: zS*(nS-nC) + zR*(nR-nC) = 0. The remaining member is fixed.
    static func planetaryRatio(sun: Int, ring: Int, input: PlanetMember, output: PlanetMember) -> Double? {
        guard sun > 0, ring > sun, input != output else { return nil }
        func coefficient(_ member: PlanetMember) -> Double {
            switch member { case .sun: return Double(sun); case .ring: return Double(ring); case .carrier: return -Double(sun + ring) }
        }
        return -coefficient(output) / coefficient(input)
    }

    /// FS 1.5-stage compound planetary: sun → first planet (external mesh),
    /// rigid coaxial second planet → ring (internal mesh). The relation is
    /// evaluated for any selected input/output pair; the third member is fixed.
    /// The equal planet-center distance requires
    /// z_ring = z_sun + z_planet1 + z_planet2.
    static func fixedCarrierCompoundRatio(sun: Int, firstPlanet: Int, secondPlanet: Int, ring: Int) -> Double? {
        guard sun > 0, firstPlanet > 0, secondPlanet > 0,
              ring == sun + firstPlanet + secondPlanet else { return nil }
        return -Double(firstPlanet * ring) / Double(sun * secondPlanet)
    }

    static func compoundPlanetaryRatio(sun: Int, firstPlanet: Int, secondPlanet: Int, ring: Int, input: PlanetMember, output: PlanetMember) -> Double? {
        guard sun > 0, firstPlanet > 0, secondPlanet > 0,
              ring == sun + firstPlanet + secondPlanet,
              input != output else { return nil }
        // (nR - nC) = q · (nS - nC), with q < 0 from the external and
        // internal mesh. Written as cS·nS + cR·nR + cC·nC = 0.
        let q = -Double(sun * secondPlanet) / Double(firstPlanet * ring)
        let coefficient: (PlanetMember) -> Double = { member in
            switch member {
            case .sun: return q
            case .ring: return -1
            case .carrier: return 1 - q
            }
        }
        let inputCoefficient = coefficient(input)
        guard abs(inputCoefficient) > 1e-12 else { return nil }
        return -coefficient(output) / inputCoefficient
    }

    static func validationError(_ s: GearSizingSettings) -> String? {
        guard s.targetRatio.isFinite, s.targetRatio > 0,
              s.normalModuleMM.isFinite, s.normalModuleMM > 0,
              s.faceWidthMM.isFinite, s.faceWidthMM > 0,
              s.pressureAngleDegrees.isFinite, (14.5...30).contains(s.pressureAngleDegrees),
              s.helixAngleDegrees.isFinite, (0...35).contains(s.helixAngleDegrees),
              (1...3).contains(s.stages), (2...6).contains(s.planetCount),
              (8...300).contains(s.minimumTeeth), (s.minimumTeeth...300).contains(s.maximumTeeth),
              s.ratioTolerancePercent.isFinite, (0.001...50).contains(s.ratioTolerancePercent),
              s.maximumCenterDistanceMM.isFinite, s.maximumCenterDistanceMM >= 0 else {
            return L("Check inputs: i, mₙ and b > 0; αₙ 14.5–30°; β 0–35°; 8–300 teeth; 1–3 stages; tolerance 0.001–50 %.")
        }
        if (s.kind == .planetary && (s.connections.count < s.stages || s.connections.prefix(s.stages).contains { $0.input == $0.output })) ||
            (s.kind == .fsCompoundFixedCarrier && (s.connections.isEmpty || s.connections[0].input == s.connections[0].output)) {
            return L("Input and output must differ at each stage. The third member is fixed.")
        }
        return nil
    }

    static func search(_ s: GearSizingSettings) -> GearSearchResult {
        if let error = validationError(s) { return .init(candidates: [], evaluatedStageGeometries: 0, message: error) }
        if s.kind == .fsCompoundFixedCarrier { return searchFixedCarrierCompound(s) }
        let beta = s.helixAngleDegrees * .pi / 180
        let alpha = s.pressureAngleDegrees * .pi / 180
        let mt = s.normalModuleMM / cos(beta)
        let undercutLimit = 2 / pow(sin(alpha), 2)
        let balancedRatio = pow(s.targetRatio, 1 / Double(s.stages))
        var pools: [[GearStageCandidate]] = []
        var evaluated = 0
        for stage in 0..<s.stages {
            var pool: [GearStageCandidate] = []
            for z1 in s.minimumTeeth...s.maximumTeeth {
                for z2 in s.minimumTeeth...s.maximumTeeth {
                    if Task.isCancelled { return .init(candidates: [], evaluatedStageGeometries: evaluated, message: L("Cancelled.")) }
                    evaluated += 1
                    let ring = s.kind == .planetary ? z1 + 2 * z2 : nil
                    if let ring, ring > s.maximumTeeth { continue }
                    let a = mt * Double(z1 + z2) / 2
                    if s.maximumCenterDistanceMM > 0 && a > s.maximumCenterDistanceMM { continue }
                    var gap: Double?
                    let ratio: Double
                    if let ring {
                        // Equal planet spacing, unshifted standard teeth.
                        guard (z1 + ring) % s.planetCount == 0 else { continue }
                        gap = 2 * a * sin(.pi / Double(s.planetCount)) - (mt * Double(z2) + 2 * s.normalModuleMM)
                        guard gap! > 0 else { continue }
                        let c = s.connections[stage]
                        guard let i = planetaryRatio(sun: z1, ring: ring, input: c.input, output: c.output) else { continue }
                        ratio = i
                    } else { ratio = -Double(z2) / Double(z1) }
                    let undercut = Double(min(z1, z2)) / pow(cos(beta), 3) < undercutLimit
                    let warnings = (undercut ? L("Undercut possible (x=0); ") : "")
                        + (ring != nil ? L("Check internal-gear interference in KISSsoft") : "")
                    pool.append(.init(z1: z1, z2: z2, z3: nil, ring: ring, ratio: ratio, centerMM: a,
                                      d1MM: mt * Double(z1), d2MM: mt * Double(z2), d3MM: nil,
                                      ringDiameterMM: ring.map { mt * Double($0) }, planetClearanceMM: gap, warnings: warnings))
                }
            }
            pool.sort {
                let e1 = abs(log(abs($0.ratio) / balancedRatio)), e2 = abs(log(abs($1.ratio) / balancedRatio))
                if abs(e1 - e2) > 1e-12 { return e1 < e2 }
                if $0.centerMM != $1.centerMM { return $0.centerMM < $1.centerMM }
                return $0.id < $1.id
            }
            // Preserve distinct ratios as well as alternative tooth counts. This
            // is a bounded balanced-stage shortlist, not exhaustive train optimization.
            if s.stages == 1 { pools.append(pool) } else {
                var counts: [Int: Int] = [:]
                pools.append(Array(pool.filter {
                    let key = Int((abs($0.ratio) * 10000).rounded())
                    counts[key, default: 0] += 1
                    return counts[key]! <= 3
                }.prefix(180)))
            }
        }
        var trains = [GearTrainCandidate(stages: [])]
        for (index, pool) in pools.enumerated() {
            var next: [GearTrainCandidate] = []
            let partialTarget = pow(s.targetRatio, Double(index + 1) / Double(s.stages))
            for train in trains {
                for candidate in pool { next.append(.init(stages: train.stages + [candidate])) }
            }
            next.sort {
                let e1 = abs(log(abs($0.ratio) / partialTarget)), e2 = abs(log(abs($1.ratio) / partialTarget))
                if abs(e1 - e2) > 1e-12 { return e1 < e2 }
                if $0.largestDiameterMM != $1.largestDiameterMM { return $0.largestDiameterMM < $1.largestDiameterMM }
                return $0.id < $1.id
            }
            trains = Array(next.prefix(s.stages == 1 ? next.count : 300))
        }
        let matches = trains.filter { abs(abs($0.ratio) / s.targetRatio - 1) * 100 <= s.ratioTolerancePercent + 1e-9 }
        return .init(candidates: Array(matches.prefix(100)), evaluatedStageGeometries: evaluated,
                     message: matches.isEmpty ? L("No combination within the selected tolerance. Adjust the tooth-count range, centre distance or number of stages. The multi-stage search is a limited preselection with approximately even ratio allocation.")
                     : L("\(min(matches.count, 100)) proposals. \(s.stages == 1 ? "Integer search within the tooth-count range." : "Limited preselection with approximately even stage allocation; not exhaustive.")"))
    }

    private static func searchFixedCarrierCompound(_ s: GearSizingSettings) -> GearSearchResult {
        let beta = s.helixAngleDegrees * .pi / 180
        let alpha = s.pressureAngleDegrees * .pi / 180
        let mt = s.normalModuleMM / cos(beta)
        let undercutLimit = 2 / pow(sin(alpha), 2)
        var evaluated = 0
        var candidates: [GearTrainCandidate] = []
        for sun in s.minimumTeeth...s.maximumTeeth {
            for firstPlanet in s.minimumTeeth...s.maximumTeeth {
                for secondPlanet in s.minimumTeeth...s.maximumTeeth {
                    if Task.isCancelled { return .init(candidates: [], evaluatedStageGeometries: evaluated, message: L("Cancelled.")) }
                    evaluated += 1
                    let ring = sun + firstPlanet + secondPlanet
                    guard ring <= s.maximumTeeth else { continue }
                    let a = mt * Double(sun + firstPlanet) / 2
                    guard s.maximumCenterDistanceMM <= 0 || a <= s.maximumCenterDistanceMM else { continue }
                    // Equal planet positions must phase both the sun and ring mesh.
                    guard (sun + ring) % s.planetCount == 0 else { continue }
                    let clearance = 2 * a * sin(.pi / Double(s.planetCount))
                        - (mt * Double(max(firstPlanet, secondPlanet)) + 2 * s.normalModuleMM)
                    let connection = s.connections[0]
                    guard clearance > 0,
                          let ratio = compoundPlanetaryRatio(sun: sun, firstPlanet: firstPlanet, secondPlanet: secondPlanet, ring: ring, input: connection.input, output: connection.output)
                    else { continue }
                    let undercut = Double(min(sun, min(firstPlanet, secondPlanet))) / pow(cos(beta), 3) < undercutLimit
                    let warnings = (undercut ? L("Undercut possible (x=0); ") : "")
                        + L("Compound planets are rigidly coupled; check internal-gear interference, shafts/pins and strength in KISSsoft")
                    let stage = GearStageCandidate(
                        z1: sun, z2: firstPlanet, z3: secondPlanet, ring: ring,
                        ratio: ratio, centerMM: a,
                        d1MM: mt * Double(sun), d2MM: mt * Double(firstPlanet), d3MM: mt * Double(secondPlanet),
                        ringDiameterMM: mt * Double(ring), planetClearanceMM: clearance, warnings: warnings
                    )
                    candidates.append(.init(stages: [stage]))
                }
            }
        }
        candidates.sort {
            let e1 = abs(log(abs($0.ratio) / s.targetRatio)), e2 = abs(log(abs($1.ratio) / s.targetRatio))
            if abs(e1 - e2) > 1e-12 { return e1 < e2 }
            if $0.largestDiameterMM != $1.largestDiameterMM { return $0.largestDiameterMM < $1.largestDiameterMM }
            return $0.id < $1.id
        }
        let matches = candidates.filter { abs(abs($0.ratio) / s.targetRatio - 1) * 100 <= s.ratioTolerancePercent + 1e-9 }
        return .init(
            candidates: Array(matches.prefix(100)), evaluatedStageGeometries: evaluated,
            message: matches.isEmpty
                ? L("No compound combination within the selected tolerance. Adjust the tooth-count range, centre distance or tolerance.")
                : L("\(min(matches.count, 100)) FS compound proposals. Input: \(s.connections[0].input.title); output: \(s.connections[0].output.title); fixed: \(s.connections[0].fixed.title). Each planet branch uses two rigid, coaxial planets.")
        )
    }

    /// Plain worksheet for manual transfer, not a proprietary KISSsoft import file.
    static func csv(_ candidates: [GearTrainCandidate], settings s: GearSizingSettings) -> String {
        var rows = ["variant,stage,type,input,output,fixed,planets,target_ratio_magnitude,total_ratio_signed,stage_ratio_signed,mn_mm,alpha_n_deg,beta_magnitude_deg,b_mm,z_pinion_or_sun,z_gear_or_planet1,z_compound_planet2,z_ring_physical,z_ring_internal_signed,a0_mm,d1_mm,d2_mm,d3_mm,d_ring_mm,x1,x2,x_ring,planet_tip_clearance_mm,validation"]
        func n(_ x: Double) -> String { String(format: "%.8g", locale: Locale(identifier: "en_US_POSIX"), x) }
        for (v, train) in candidates.enumerated() {
            for (index, g) in train.stages.enumerated() {
                let c = s.connections[min(index, s.connections.count - 1)]
                let compound = s.kind == .fsCompoundFixedCarrier
                let planet = g.ring != nil
                let input: String
                let output: String
                let fixed: String
                if compound {
                    input = c.input.rawValue; output = c.output.rawValue; fixed = c.fixed.rawValue
                } else if planet {
                    input = c.input.rawValue; output = c.output.rawValue; fixed = c.fixed.rawValue
                } else {
                    input = "pinion"; output = "gear"; fixed = "housing"
                }
                let ringTeeth = g.ring.map(String.init) ?? ""
                let ringSigned = g.ring.map { String(-$0) } ?? ""
                let compoundTeeth = g.z3.map(String.init) ?? ""
                let thirdDiameter = g.d3MM.map(n) ?? ""
                let ringDiameter = g.ringDiameterMM.map(n) ?? ""
                let clearance = g.planetClearanceMM.map(n) ?? ""
                let fields: [String] = [
                    String(v + 1), String(index + 1), s.kind.rawValue, input, output, fixed,
                    planet ? String(s.planetCount) : "0", n(s.targetRatio), n(train.ratio), n(g.ratio),
                    n(s.normalModuleMM), n(s.pressureAngleDegrees), n(s.helixAngleDegrees), n(s.faceWidthMM),
                    String(g.z1), String(g.z2), compoundTeeth, ringTeeth, ringSigned,
                    n(g.centerMM), n(g.d1MM), n(g.d2MM), thirdDiameter, ringDiameter,
                    "0", "0", planet ? "0" : "", clearance, g.warnings
                ]
                rows.append(fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ","))
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }
}
