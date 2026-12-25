//
//  TensileTest.swift
//  Kernfield - Open Engineering Workbench
//
//  Reads the measured curve of a tensile test and evaluates it along the
//  lines of ISO 6892-1 (metals) and ISO 527 (plastics): modulus, proof and
//  tensile strength, elongation, and the statistics of a series.
//

import Foundation

/// A numeric table from a text export of a testing machine.
struct TensileTestTable: Equatable, Sendable {
    var headers: [String]
    var rows: [[Double]]

    enum Failure: LocalizedError {
        case noNumbers
        var errorDescription: String? { L("The file contains no table with at least two number columns and ten rows.") }
    }

    /// Finds separator, decimal sign and header by itself; lines before the table are skipped.
    static func parse(_ text: String) throws -> TensileTestTable {
        let lines = text.replacingOccurrences(of: "\u{FEFF}", with: "").split(whereSeparator: \.isNewline).map(String.init)
        var best = TensileTestTable(headers: [], rows: [])
        for separator in ["\t", ";", ",", " "] as [Character] {
            var rows: [[Double]] = [], headerLines: [[String]] = [], width = 0, pending: [[String]] = []
            for line in lines {
                let cells = line.split(separator: separator, omittingEmptySubsequences: separator == " ")
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'\r")) }
                // Trailing separators leave an empty last cell.
                let used = cells.last?.isEmpty == true ? Array(cells.dropLast()) : cells
                let numbers = used.map { number($0, decimalComma: separator != ",") }
                if used.count >= 2, numbers.allSatisfy({ $0 != nil }), rows.isEmpty || used.count == width {
                    if rows.isEmpty { width = used.count; headerLines = pending.suffix(3).filter { $0.count == width } }
                    rows.append(numbers.map { $0! })
                } else if rows.count < 10 {
                    // Numbers in the head of the file, e.g. a date or the specimen size.
                    pending += [used]
                    rows = []
                }
            }
            if rows.count > best.rows.count || (rows.count == best.rows.count && width > (best.rows.first?.count ?? 0)) {
                let headers = (0..<width).map { column in
                    let text = headerLines.map { $0[column] }.filter { !$0.isEmpty }.joined(separator: " ")
                    return text.isEmpty ? L("Column \(column + 1)") : text
                }
                best = TensileTestTable(headers: headers, rows: rows)
            }
        }
        guard best.rows.count >= 10 else { throw Failure.noNumbers }
        return best
    }

    private static func number(_ text: String, decimalComma: Bool) -> Double? {
        guard !text.isEmpty else { return nil }
        var t = text
        if decimalComma, t.contains(",") {
            // 1.234,5 → 1234.5; without a dot the comma is the decimal sign.
            if t.contains(".") { t = t.replacingOccurrences(of: ".", with: "") }
            t = t.replacingOccurrences(of: ",", with: ".")
        }
        guard let value = Double(t), value.isFinite else { return nil }
        return value
    }

    static func read(_ url: URL) throws -> TensileTestTable {
        let data = try Data(contentsOf: url)
        let text = String(data: data, encoding: .utf8) ?? (data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        return try parse(text)
    }
}

/// How the columns become stress and strain.
struct TensileTestSetup: Codable, Equatable, Sendable {
    enum XKind: String, Codable, CaseIterable, Identifiable, Sendable {
        case strainPercent, strain, extensionMillimetres, crossheadMillimetres
        var id: String { rawValue }
        var title: String {
            switch self {
            case .strainPercent: return L("Strain [%]")
            case .strain: return L("Strain [mm/mm]")
            case .extensionMillimetres: return L("Extension, extensometer [mm]")
            case .crossheadMillimetres: return L("Crosshead travel [mm]")
            }
        }
        var needsLength: Bool { self == .extensionMillimetres || self == .crossheadMillimetres }
    }
    enum YKind: String, Codable, CaseIterable, Identifiable, Sendable {
        case newton, kilonewton, megapascal
        var id: String { rawValue }
        var title: String {
            switch self {
            case .newton: return L("Force [N]")
            case .kilonewton: return L("Force [kN]")
            case .megapascal: return L("Stress [MPa]")
            }
        }
    }
    enum Standard: String, Codable, CaseIterable, Identifiable, Sendable {
        case metal, plastic
        var id: String { rawValue }
        var title: String { self == .metal ? L("Metal (ISO 6892-1)") : L("Plastic (ISO 527)") }
    }

    var xColumn = 0
    var yColumn = 1
    var xKind = XKind.strainPercent
    var yKind = YKind.megapascal
    var standard = Standard.metal
    var areaSquareMillimetres = 40.0
    var gaugeLengthMillimetres = 50.0

    /// Reads columns and units from the header texts.
    static func guess(for table: TensileTestTable) -> TensileTestSetup {
        var setup = TensileTestSetup()
        let names = table.headers.map { $0.lowercased() }
        func column(_ words: [String]) -> Int? { names.firstIndex { name in words.contains { name.contains($0) } } }
        let stress = column(["stress", "spannung", "mpa", "n/mm"]), force = column(["force", "kraft", "load", "last", "[n]", "(n)", "kn"])
        if let stress { setup.yColumn = stress } else if let force {
            setup.yColumn = force
            setup.yKind = names[force].contains("kn") ? .kilonewton : .newton
        }
        let strain = names.indices.first { $0 != setup.yColumn && ["strain", "dehnung", "%"].contains(where: names[$0].contains) }
        let travel = names.indices.first { $0 != setup.yColumn && ["crosshead", "travers", "stroke", "standard", "weg", "position", "displacement", "extension", "verlängerung", "mm"].contains(where: names[$0].contains) }
        if let strain {
            setup.xColumn = strain
            setup.xKind = names[strain].contains("mm/mm") || (names[strain].contains("[-]")) ? .strain : .strainPercent
        } else if let travel {
            setup.xColumn = travel
            setup.xKind = ["extensom", "extension", "verlängerung"].contains(where: names[travel].contains) ? .extensionMillimetres : .crossheadMillimetres
        } else {
            setup.xColumn = names.indices.first { $0 != setup.yColumn } ?? 0
        }
        return setup
    }
}

/// Values of one specimen.
struct TensileTestResult: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var date: Date?
    var setup: TensileTestSetup
    /// nil when the strain comes from the crosshead, which also stretches machine and grips.
    var youngsModulusPa: Double?
    var proofStrengthPa: Double?
    var tensileStrengthPa: Double
    /// Plastic elongation after fracture [%] for metals, total strain at break for plastics.
    var elongationPercent: Double?
    /// Engineering curve after toe correction, thinned out.
    var curve: [MaterialReferenceCurve.Point]
    /// Coefficient of determination of the modulus fit.
    var fitQuality: Double
}

enum TensileTestError: LocalizedError, Equatable {
    case setup, noTension, noElasticRange

    var errorDescription: String? {
        switch self {
        case .setup: return L("Choose two different columns and enter cross-section and gauge length greater than zero.")
        case .noTension: return L("The curve contains no tensile load. Check the column and its sign.")
        case .noElasticRange: return L("No straight elastic range was found. Check columns and units.")
        }
    }
}

enum TensileTest {
    static func evaluate(_ table: TensileTestTable, setup: TensileTestSetup, name: String) throws -> TensileTestResult {
        guard setup.xColumn != setup.yColumn, table.headers.indices.contains(setup.xColumn), table.headers.indices.contains(setup.yColumn),
              setup.yKind == .megapascal || setup.areaSquareMillimetres > 0, !setup.xKind.needsLength || setup.gaugeLengthMillimetres > 0 else { throw TensileTestError.setup }
        let xScale: Double
        switch setup.xKind {
        case .strainPercent: xScale = 0.01
        case .strain: xScale = 1
        case .extensionMillimetres, .crossheadMillimetres: xScale = 1 / setup.gaugeLengthMillimetres
        }
        let yScale: Double
        switch setup.yKind {
        case .megapascal: yScale = 1e6
        case .newton: yScale = 1e6 / setup.areaSquareMillimetres
        case .kilonewton: yScale = 1e9 / setup.areaSquareMillimetres
        }
        var points = table.rows.map { (strain: $0[setup.xColumn] * xScale, stress: $0[setup.yColumn] * yScale) }
        // Some machines count tension negative.
        if let low = points.map(\.stress).min(), let high = points.map(\.stress).max(), -low > high { points = points.map { (-$0.strain, -$0.stress) } }
        guard let top = points.indices.max(by: { points[$0].stress < points[$1].stress }), points[top].stress > 0, top >= 4 else { throw TensileTestError.noTension }
        let rm = points[top].stress

        // Fracture: the load drops to a small part of the maximum.
        let fracture = points[top...].firstIndex { $0.stress < 0.1 * rm } ?? points.count
        var end = fracture
        // Samples taken while the load collapses do not belong to the material.
        while fracture < points.count, end > top + 1, points[end - 1].stress < 0.5 * rm || points[end - 1].stress < points[end - 2].stress - 0.1 * rm { end -= 1 }
        points = Array(points[..<end])

        // Modulus.
        guard let fit = elasticFit(points, top: top, rm: rm, standard: setup.standard), fit.slope > 0 else { throw TensileTestError.noElasticRange }
        // Toe correction: slack and settling move the foot of the elastic line away from the origin.
        let shift = fit.offset
        points = points.map { ($0.strain - shift, $0.stress) }
        let e = fit.slope
        var proof: Double?
        if setup.standard == .metal {
            for i in fit.last..<points.count where i > 0 {
                let a = points[i - 1], b = points[i]
                let da = a.stress - e * (a.strain - 0.002), db = b.stress - e * (b.strain - 0.002)
                if da > 0, db <= 0 {
                    proof = a.stress + (b.stress - a.stress) * da / (da - db)
                    break
                }
            }
        } else {
            // ISO 527: yield point is the first maximum with strain growing at no more load.
            if top < points.count - 1, points[top].stress > points[points.count - 1].stress * 1.005 { proof = rm }
        }
        let last = points[points.count - 1]
        let elongation = setup.standard == .metal ? last.strain - last.stress / e : last.strain
        let isTravel = setup.xKind == .crossheadMillimetres
        return TensileTestResult(name: name, setup: setup, youngsModulusPa: isTravel ? nil : e, proofStrengthPa: proof, tensileStrengthPa: rm,
                                 elongationPercent: max(0, elongation) * 100,
                                 curve: thinned(points, rm: rm), fitQuality: fit.quality)
    }

    /// Straight line through the elastic range: ISO 527 fixes 0.05…0.25 % strain; for metals the steepest straight window up to 60 % of Rm counts.
    private static func elasticFit(_ points: [(strain: Double, stress: Double)], top: Int, rm: Double, standard: TensileTestSetup.Standard)
        -> (slope: Double, offset: Double, quality: Double, last: Int)? {
        func fit(_ range: Range<Int>) -> (slope: Double, offset: Double, quality: Double)? {
            let n = Double(range.count)
            guard range.count >= 3 else { return nil }
            var sx = 0.0, sy = 0.0
            for i in range { sx += points[i].strain; sy += points[i].stress }
            let mx = sx / n, my = sy / n
            var xx = 0.0, xy = 0.0, yy = 0.0
            for i in range {
                let dx = points[i].strain - mx, dy = points[i].stress - my
                xx += dx * dx; xy += dx * dy; yy += dy * dy
            }
            guard xx > 0, yy > 0, xy > 0 else { return nil }
            return (xy / xx, mx - my / (xy / xx), xy * xy / (xx * yy))
        }
        func index(ofStress s: Double) -> Int { points[...top].firstIndex { $0.stress >= s } ?? top }

        // First estimate over 10…40 % of the strength.
        guard let rough = fit(index(ofStress: 0.1 * rm)..<min(index(ofStress: 0.4 * rm) + 1, top + 1)) ?? fit(0..<max(3, top / 4)) else { return nil }
        if standard == .plastic {
            let low = points.firstIndex { $0.strain - rough.offset >= 0.0005 } ?? 0
            let high = points.firstIndex { $0.strain - rough.offset > 0.0025 } ?? top
            if let fine = fit(low..<high) { return (fine.slope, fine.offset, fine.quality, max(low, high - 1)) }
            return (rough.slope, rough.offset, rough.quality, index(ofStress: 0.4 * rm))
        }
        var windows: [(slope: Double, offset: Double, quality: Double, last: Int)] = []
        for low in stride(from: 0.05, through: 0.3, by: 0.05) {
            for high in stride(from: low + 0.2, through: 0.6, by: 0.05) {
                let a = index(ofStress: low * rm), b = index(ofStress: high * rm)
                if b > a, let window = fit(a..<(b + 1)) { windows.append((window.slope, window.offset, window.quality, b)) }
            }
        }
        // Among the straight windows the steepest: a foot or first yielding only makes the line flatter.
        let straight = windows.filter { $0.quality > 0.9995 }
        let best = straight.max { $0.slope < $1.slope } ?? windows.max { $0.quality < $1.quality }
        return best ?? (rough.slope, rough.offset, rough.quality, index(ofStress: 0.4 * rm))
    }

    /// At most about 120 points, dense where the curve bends; strain strictly rising.
    private static func thinned(_ points: [(strain: Double, stress: Double)], rm: Double) -> [MaterialReferenceCurve.Point] {
        var out = [MaterialReferenceCurve.Point(x: 0, stressPa: 0)]
        let span = max(points.last!.strain, 1e-9)
        for (i, p) in points.enumerated() where p.strain > out[out.count - 1].x + 1e-9 && p.stress > 0 {
            let far = p.strain - out[out.count - 1].x > span / 60 || abs(p.stress - out[out.count - 1].stressPa) > rm / 60
            if far || i == points.count - 1 { out.append(.init(x: p.strain, stressPa: p.stress)) }
        }
        return out
    }
}

/// Statistics of a test series.
struct TensileTestSeries: Equatable, Sendable {
    struct Statistic: Equatable, Sendable {
        var mean: Double
        var standardDeviation: Double
        var count: Int
        var minimum: Double

        /// 5 % fractile with unknown scatter after EN 1990, annex D: mean − k·s. Needs three specimens.
        var characteristic: Double? {
            guard count >= 3 else { return nil }
            return max(0, mean - Self.studentT95(freedom: count - 1) * (1 + 1 / Double(count)).squareRoot() * standardDeviation)
        }

        init?(_ values: [Double]) {
            guard let low = values.min() else { return nil }
            count = values.count
            let mean = values.reduce(0, +) / Double(values.count)
            self.mean = mean
            minimum = low
            standardDeviation = values.count > 1 ? (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count - 1)).squareRoot() : 0
        }

        /// One-sided 95 % quantile of Student's t distribution.
        static func studentT95(freedom: Int) -> Double {
            let table = [6.314, 2.920, 2.353, 2.132, 2.015, 1.943, 1.895, 1.860, 1.833, 1.812, 1.796, 1.782, 1.771, 1.761, 1.753, 1.746, 1.740, 1.734, 1.729, 1.725]
            if freedom >= 1, freedom <= table.count { return table[freedom - 1] }
            // Cornish–Fisher expansion about the normal quantile.
            let z = 1.6449, n = Double(max(freedom, 1))
            return z + (pow(z, 3) + z) / (4 * n) + (5 * pow(z, 5) + 16 * pow(z, 3) + 3 * z) / (96 * n * n)
        }
    }

    var tests: [TensileTestResult]

    func statistic(_ property: MaterialProperty) -> Statistic? {
        let values: [Double]
        switch property {
        case .youngsModulus: values = tests.compactMap(\.youngsModulusPa)
        case .yieldStrength: values = tests.compactMap(\.proofStrengthPa)
        case .tensileStrength: values = tests.map(\.tensileStrengthPa)
        case .elongation: values = tests.compactMap(\.elongationPercent)
        default: return nil
        }
        return Statistic(values)
    }

    static let properties: [MaterialProperty] = [.youngsModulus, .yieldStrength, .tensileStrength, .elongation]

    /// Mean curve up to the shortest specimen.
    func meanCurve(state: String, source: String) -> MaterialReferenceCurve? {
        let curves = tests.map(\.curve).filter { $0.count >= 2 }
        guard let end = curves.compactMap({ $0.last?.x }).min(), end > 0 else { return nil }
        func stress(_ curve: [MaterialReferenceCurve.Point], _ x: Double) -> Double {
            guard let i = curve.firstIndex(where: { $0.x >= x }) else { return curve.last!.stressPa }
            if i == 0 { return curve[0].stressPa }
            let a = curve[i - 1], b = curve[i]
            return a.stressPa + (b.stressPa - a.stressPa) * (x - a.x) / (b.x - a.x)
        }
        // The points of the shortest curve are already dense where it bends.
        let base = curves.min { $0.last!.x < $1.last!.x }!
        return MaterialReferenceCurve(state: state, source: source, points: base.map { p in
            .init(x: p.x, stressPa: curves.reduce(0) { $0 + stress($1, p.x) } / Double(curves.count))
        })
    }

    /// Writes the series into a material. Strengths use the 5 % fractile if wanted and possible, else the mean; both stay on record.
    func apply(to material: inout EngineeringMaterial, state: String, source: String, designsWithFractile: Bool) {
        for property in Self.properties {
            guard let s = statistic(property), s.mean > 0 else { continue }
            let isStrength = property == .yieldStrength || property == .tensileStrength
            let fractile = isStrength ? s.characteristic.flatMap { $0 > 0 ? $0 : nil } : nil
            let usesFractile = designsWithFractile && fractile != nil
            material.add(MaterialValueRecord(property: property, value: s.mean, basis: s.count > 1 ? .mean : .measured, source: source, isActive: !usesFractile,
                                             standardDeviation: s.count > 1 ? s.standardDeviation : nil, sampleCount: s.count))
            if let fractile {
                material.add(MaterialValueRecord(property: property, value: fractile, basis: .characteristic, source: source, isActive: usesFractile,
                                                 standardDeviation: s.standardDeviation, sampleCount: s.count))
            }
        }
        if let curve = meanCurve(state: state, source: source) { material.stressStrainReference = curve }
        material.tensileTests = (material.tensileTests ?? []).filter { old in !tests.contains { $0.id == old.id } } + tests
    }
}
