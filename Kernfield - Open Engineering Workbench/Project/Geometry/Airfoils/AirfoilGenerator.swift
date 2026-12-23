import Foundation
import simd

/// Profile families of the airfoil generator. The raw value is stored in the
/// sketch feature (`family` parameter), so cases keep their numbers.
enum AirfoilFamily: Int, CaseIterable, Identifiable, Sendable {
    case naca4 = 0, naca4Modified = 1, naca5 = 2, naca6 = 3, conformal = 4, cst = 5, parsec = 6, library = 7, imported = 8
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .naca4: return L("NACA 4-digit")
        case .naca4Modified: return L("NACA 4-digit modified")
        case .naca5: return L("NACA 5-digit")
        case .naca6: return L("NACA 6-series")
        case .conformal: return L("Joukowski / Kármán–Trefftz")
        case .cst: return L("CST (Kulfan)")
        case .parsec: return L("PARSEC")
        case .library: return L("Profile library")
        case .imported: return L("Imported coordinates")
        }
    }
}

/// Distribution of the stations along the chord.
enum AirfoilSpacing: Int, CaseIterable, Identifiable, Sendable {
    /// Dense at the leading and the trailing edge.
    case cosine = 0
    /// Dense at the leading edge only.
    case halfCosine = 1
    var id: Int { rawValue }
    var title: String { self == .cosine ? L("Cosine") : L("Half-cosine") }
}

/// Parameter keys of an airfoil sketch feature (kind `.sketchNACA`). All values
/// are plain numbers, so every key can carry a formula from the parameter table.
enum AirfoilKey {
    static let family = "family"
    static let chord = "chord", points = "points", x = "x", y = "y", angle = "angle"
    static let closedTE = "closedTE", teThickness = "teThickness", spacing = "spacing"
    static let camberScale = "camberScale", thicknessScale = "thicknessScale", inverted = "inverted"
    /// Target max thickness / camber in % chord; 0 keeps the profile's own value.
    static let maxThickness = "maxThickness", maxCamber = "maxCamber"
    /// NACA 4/4-mod/5-digit code; 4-digit modified extras.
    static let code = "code", leIndex = "leIndex", thicknessPosition = "thicknessPosition"
    /// NACA 6-series.
    static let series = "series", designCl = "designCl", thicknessPercent = "thicknessPercent"
    /// Kármán–Trefftz circle centre (−xc, yc) and trailing-edge angle in degrees.
    static let conformalX = "xc", conformalY = "yc", teAngle = "teAngle"
    /// CST order (number of weights − 1), class exponents and weights.
    static let cstOrder = "cstOrder", cstN1 = "cstN1", cstN2 = "cstN2"
    static func cstUpper(_ i: Int) -> String { "cstU\(i)" }
    static func cstLower(_ i: Int) -> String { "cstL\(i)" }
    /// PARSEC: leading-edge radii, crest positions/heights/curvatures, TE.
    static let parsecKeys = ["rLEu", "rLEl", "xUp", "yUp", "yxxUp", "xLo", "yLo", "yxxLo", "yTE", "dyTE", "alphaTE", "betaTE"]
    /// Bundled profile (see `AirfoilLibrary`).
    static let library = "library"
    /// Imported coordinates: `coordCount`, `c<i>x`, `c<i>y` (Selig order, chord 1).
    static let coordinateCount = "coordCount"
    static func coordinateX(_ i: Int) -> String { "c\(i)x" }
    static func coordinateY(_ i: Int) -> String { "c\(i)y" }

    /// Keys that hold bulk data rather than a value worth editing one by one.
    static func isBulk(_ key: String) -> Bool {
        key == coordinateCount || key.range(of: #"^c\d+[xy]$"#, options: .regularExpression) != nil
    }
}

/// Nondimensional profile: leading edge at the origin, chord 1 along +x.
/// Upper and lower surface run from the leading to the trailing edge with
/// the same number of points; point i of both belongs to the same station.
struct AirfoilShape: Equatable, Sendable {
    var upper: [SIMD2<Double>]
    var lower: [SIMD2<Double>]

    var trailingEdgeGap: Double {
        guard let u = upper.last, let l = lower.last else { return 0 }
        return simd_distance(u, l)
    }

    /// Upper TE → LE → lower TE. A sharp trailing edge appears once.
    func outline(sharp: Bool) -> [SIMD2<Double>] {
        var result = Array(upper.reversed())
        result += lower.dropFirst()
        if sharp, result.count > 2 {
            let te = (result[0] + result[result.count - 1]) / 2
            result.removeLast()
            result[0] = te
        }
        return result
    }
}

/// An airfoil definition: the feature parameters with typed access.
struct AirfoilSpec: Equatable, Sendable {
    var parameters: [String: Double]
    /// Name from an imported .dat file (not stored in the feature parameters).
    var importedName: String?

    /// Older NACA features have no `family` key; they are NACA 4-digit.
    init(parameters: [String: Double]) {
        self.parameters = parameters
        if parameters[AirfoilKey.family] == nil { self.parameters[AirfoilKey.family] = Double(AirfoilFamily.naca4.rawValue) }
    }

    init(family: AirfoilFamily) {
        var p: [String: Double] = [AirfoilKey.family: Double(family.rawValue), AirfoilKey.chord: 100, AirfoilKey.points: 80,
                                   AirfoilKey.x: 0, AirfoilKey.y: 0, AirfoilKey.angle: 0, AirfoilKey.closedTE: 1,
                                   AirfoilKey.teThickness: 0, AirfoilKey.spacing: 0, AirfoilKey.camberScale: 1,
                                   AirfoilKey.thicknessScale: 1, AirfoilKey.inverted: 0, AirfoilKey.maxThickness: 0, AirfoilKey.maxCamber: 0]
        switch family {
        case .naca4: p[AirfoilKey.code] = 2412
        case .naca4Modified: p[AirfoilKey.code] = 12; p[AirfoilKey.leIndex] = 6; p[AirfoilKey.thicknessPosition] = 4
        case .naca5: p[AirfoilKey.code] = 23012
        case .naca6: p[AirfoilKey.series] = 64; p[AirfoilKey.designCl] = 0.2; p[AirfoilKey.thicknessPercent] = 12
        case .conformal: p[AirfoilKey.conformalX] = 0.1; p[AirfoilKey.conformalY] = 0.08; p[AirfoilKey.teAngle] = 10
        case .cst:
            p[AirfoilKey.cstOrder] = 5; p[AirfoilKey.cstN1] = 0.5; p[AirfoilKey.cstN2] = 1
            // Kulfan's NACA 2412-like starting weights (order 5).
            let upper = [0.2, 0.22, 0.2, 0.22, 0.18, 0.2], lower = [-0.16, -0.12, -0.1, -0.05, -0.02, 0.0]
            for i in 0...5 { p[AirfoilKey.cstUpper(i)] = upper[i]; p[AirfoilKey.cstLower(i)] = lower[i] }
        case .parsec:
            for (key, value) in zip(AirfoilKey.parsecKeys, AirfoilParsec.defaultValues) { p[key] = value }
        case .library: p[AirfoilKey.library] = Double(AirfoilLibrary.entries[0].id)
        case .imported: p[AirfoilKey.coordinateCount] = 0
        }
        self.parameters = p
    }

    subscript(_ key: String) -> Double? {
        get { parameters[key] }
        set { parameters[key] = newValue }
    }
    func value(_ key: String, _ fallback: Double) -> Double { parameters[key] ?? fallback }

    var family: AirfoilFamily { AirfoilFamily(rawValue: Int(parameters[AirfoilKey.family] ?? 0)) ?? .naca4 }
    var pointsPerSide: Int { max(8, min(400, Int((parameters[AirfoilKey.points] ?? 60).rounded()))) }
    var spacing: AirfoilSpacing { AirfoilSpacing(rawValue: Int(parameters[AirfoilKey.spacing] ?? 0)) ?? .cosine }
    var isSharp: Bool { parameters[AirfoilKey.closedTE] != 0 }
    var isInverted: Bool { (parameters[AirfoilKey.inverted] ?? 0) != 0 }

    var cstOrder: Int { max(1, min(14, Int((parameters[AirfoilKey.cstOrder] ?? 5).rounded()))) }
    var cstUpper: [Double] { (0...cstOrder).map { parameters[AirfoilKey.cstUpper($0)] ?? 0 } }
    var cstLower: [Double] { (0...cstOrder).map { parameters[AirfoilKey.cstLower($0)] ?? 0 } }
    mutating func setCST(upper: [Double], lower: [Double]) {
        for key in parameters.keys where key.hasPrefix("cstU") || key.hasPrefix("cstL") { parameters[key] = nil }
        parameters[AirfoilKey.cstOrder] = Double(upper.count - 1)
        for (i, w) in upper.enumerated() { parameters[AirfoilKey.cstUpper(i)] = w }
        for (i, w) in lower.enumerated() { parameters[AirfoilKey.cstLower(i)] = w }
    }

    var coordinates: [SIMD2<Double>] {
        let count = Int(parameters[AirfoilKey.coordinateCount] ?? 0)
        return (0..<max(0, count)).map { SIMD2(parameters[AirfoilKey.coordinateX($0)] ?? 0, parameters[AirfoilKey.coordinateY($0)] ?? 0) }
    }
    mutating func setCoordinates(_ points: [SIMD2<Double>]) {
        for key in parameters.keys where AirfoilKey.isBulk(key) { parameters[key] = nil }
        parameters[AirfoilKey.coordinateCount] = Double(points.count)
        for (i, p) in points.enumerated() { parameters[AirfoilKey.coordinateX(i)] = p.x; parameters[AirfoilKey.coordinateY(i)] = p.y }
    }

    /// Short name, e.g. "NACA 23012" or "S1223".
    var displayName: String {
        switch family {
        case .naca4: return "NACA " + String(format: "%04d", Int(value(AirfoilKey.code, 2412)))
        case .naca4Modified:
            return "NACA " + String(format: "%04d-%d%d", Int(value(AirfoilKey.code, 12)), Int(value(AirfoilKey.leIndex, 6)), Int(value(AirfoilKey.thicknessPosition, 4)))
        case .naca5: return "NACA " + String(format: "%05d", Int(value(AirfoilKey.code, 23012)))
        case .naca6:
            let cl = Int((value(AirfoilKey.designCl, 0.2) * 10).rounded())
            return "NACA \(Int(value(AirfoilKey.series, 64)))-\(cl)\(String(format: "%02d", Int(value(AirfoilKey.thicknessPercent, 12).rounded())))"
        case .conformal: return value(AirfoilKey.teAngle, 0) == 0 ? L("Joukowski") : L("Kármán–Trefftz")
        case .cst: return "CST \(cstOrder)"
        case .parsec: return "PARSEC"
        case .library: return AirfoilLibrary.entry(id: Int(value(AirfoilKey.library, 0)))?.name ?? L("Profile library")
        case .imported: return L("Imported profile")
        }
    }
}

enum AirfoilGenerator {
    enum Failure: LocalizedError, Equatable {
        case invalidCode(String)
        case invalidParameters(String)
        case missingCoordinates

        var errorDescription: String? {
            switch self {
            case .invalidCode(let detail), .invalidParameters(let detail): return detail
            case .missingCoordinates: return L("The profile has no coordinates. Import a .dat file first.")
            }
        }
    }

    /// Chord stations 0…1, `count` intervals.
    static func stations(_ count: Int, spacing: AirfoilSpacing) -> [Double] {
        (0...count).map { i in
            let s = Double(i) / Double(count)
            switch spacing {
            case .cosine: return 0.5 * (1 - cos(.pi * s))
            case .halfCosine: return 1 - cos(.pi / 2 * s)
            }
        }
    }

    // MARK: Full pipeline

    static func validationError(_ spec: AirfoilSpec) -> String? {
        do { _ = try shape(spec); return nil } catch { return error.localizedDescription }
    }

    /// Nondimensional shape after scaling, trailing-edge treatment and mirroring.
    static func shape(_ spec: AirfoilSpec) throws -> AirfoilShape {
        let x = stations(spec.pointsPerSide, spacing: spec.spacing)
        var shape = try baseShape(spec, stations: x)
        applyScaling(&shape, spec: spec)
        applyTrailingEdge(&shape, spec: spec, stations: x)
        if spec.isInverted {
            shape = AirfoilShape(upper: shape.lower.map { SIMD2($0.x, -$0.y) }, lower: shape.upper.map { SIMD2($0.x, -$0.y) })
        }
        return shape
    }

    /// Outline in sketch coordinates: chord-scaled, rotated about the leading
    /// edge by `angle` (nose-up positive) and moved to `x`, `y`.
    static func outline(_ spec: AirfoilSpec) throws -> [SIMD2<Double>] {
        let chord = spec.value(AirfoilKey.chord, 100)
        guard chord > 0, chord.isFinite else { throw Failure.invalidParameters(L("The chord must be positive.")) }
        let raw = try shape(spec).outline(sharp: spec.isSharp)
        return place(raw, chord: chord, angle: spec.value(AirfoilKey.angle, 0), origin: SIMD2(spec.value(AirfoilKey.x, 0), spec.value(AirfoilKey.y, 0)))
    }

    static func place(_ points: [SIMD2<Double>], chord: Double, angle degrees: Double, origin: SIMD2<Double>) -> [SIMD2<Double>] {
        let a = -degrees * .pi / 180
        return points.map { p in
            let q = p * chord
            return origin + SIMD2(q.x * cos(a) - q.y * sin(a), q.x * sin(a) + q.y * cos(a))
        }
    }

    // MARK: Families

    static func baseShape(_ spec: AirfoilSpec, stations x: [Double]) throws -> AirfoilShape {
        switch spec.family {
        case .naca4:
            let code = Int(spec.value(AirfoilKey.code, 2412))
            guard let s = CADNACAProfile.shape(code: code) else { throw Failure.invalidCode(L("Enter a valid NACA 4-digit code, e.g. 2412 or 0012.")) }
            let a4 = spec.isSharp ? -0.1036 : -0.1015
            return camberedShape(stations: x, thickness: { naca4Thickness($0, t: s.thickness, a4: a4) },
                                 camber: { naca4Camber($0, m: s.camber, p: s.camberPosition) })
        case .naca4Modified:
            let code = Int(spec.value(AirfoilKey.code, 12))
            guard let s = CADNACAProfile.shape(code: code) else { throw Failure.invalidCode(L("Enter a valid NACA 4-digit code, e.g. 2412 or 0012.")) }
            let index = spec.value(AirfoilKey.leIndex, 6), position = spec.value(AirfoilKey.thicknessPosition, 4) / 10
            guard (0...9).contains(index), (0.2...0.6).contains(position) else {
                throw Failure.invalidParameters(L("Leading-edge index 0–9 and max-thickness position 2–6 (tenths of the chord)."))
            }
            let form = NACAModifiedThickness(leIndex: index, maxThicknessPosition: position)
            return camberedShape(stations: x, thickness: { form.thickness($0, t: s.thickness) },
                                 camber: { naca4Camber($0, m: s.camber, p: s.camberPosition) })
        case .naca5:
            let code = Int(spec.value(AirfoilKey.code, 23012))
            guard let line = NACA5MeanLine(code: code) else {
                throw Failure.invalidCode(L("Enter a valid NACA 5-digit code, e.g. 23012 or 23112 (reflexed)."))
            }
            let t = Double(code % 100) / 100
            let a4 = spec.isSharp ? -0.1036 : -0.1015
            return camberedShape(stations: x, thickness: { naca4Thickness($0, t: t, a4: a4) }, camber: line.camber)
        case .naca6:
            let series = Int(spec.value(AirfoilKey.series, 64))
            guard let form = NACA6Thickness(series: series) else {
                throw Failure.invalidParameters(L("NACA 6-series: 63, 64 or 65."))
            }
            let t = spec.value(AirfoilKey.thicknessPercent, 12) / 100, cl = spec.value(AirfoilKey.designCl, 0.2)
            guard t > 0, t < 0.4, abs(cl) <= 1.5 else { throw Failure.invalidParameters(L("Thickness 1–40 % and design lift coefficient up to 1.5.")) }
            return camberedShape(stations: x, thickness: { form.thickness($0, t: t) }, camber: { naca6MeanLine($0, designCl: cl) })
        case .conformal:
            let raw = try karmanTrefftz(xc: spec.value(AirfoilKey.conformalX, 0.1), yc: spec.value(AirfoilKey.conformalY, 0.08),
                                        teAngle: spec.value(AirfoilKey.teAngle, 10), count: 720)
            return try AirfoilCoordinates.resample(raw, stations: x)
        case .cst:
            let n1 = spec.value(AirfoilKey.cstN1, 0.5), n2 = spec.value(AirfoilKey.cstN2, 1)
            let upper = spec.cstUpper, lower = spec.cstLower
            return AirfoilShape(upper: x.map { SIMD2($0, AirfoilCST.surface($0, weights: upper, n1: n1, n2: n2)) },
                                lower: x.map { SIMD2($0, AirfoilCST.surface($0, weights: lower, n1: n1, n2: n2)) })
        case .parsec:
            let parsec = try AirfoilParsec(values: AirfoilKey.parsecKeys.enumerated().map { spec.value($0.element, AirfoilParsec.defaultValues[$0.offset]) })
            return AirfoilShape(upper: x.map { SIMD2($0, parsec.upper($0)) }, lower: x.map { SIMD2($0, parsec.lower($0)) })
        case .library:
            let id = Int(spec.value(AirfoilKey.library, 0))
            guard let points = AirfoilLibrary.coordinates(id: id) else { throw Failure.missingCoordinates }
            return try AirfoilCoordinates.resample(points, stations: x)
        case .imported:
            let points = spec.coordinates
            guard points.count >= 5 else { throw Failure.missingCoordinates }
            return try AirfoilCoordinates.resample(points, stations: x)
        }
    }

    /// Thickness applied perpendicular to the mean line (NACA convention).
    static func camberedShape(stations: [Double], thickness: (Double) -> Double, camber: (Double) -> (y: Double, slope: Double)) -> AirfoilShape {
        var upper: [SIMD2<Double>] = [], lower: [SIMD2<Double>] = []
        for x in stations {
            let yt = thickness(x)
            let (yc, slope) = camber(x)
            let theta = atan(slope)
            upper.append(SIMD2(x - yt * sin(theta), yc + yt * cos(theta)))
            lower.append(SIMD2(x + yt * sin(theta), yc - yt * cos(theta)))
        }
        return AirfoilShape(upper: upper, lower: lower)
    }

    /// NACA 4-digit half thickness; a4 = −0.1015 (published, open TE) or −0.1036 (closed TE).
    static func naca4Thickness(_ x: Double, t: Double, a4: Double = -0.1015) -> Double {
        let x = max(0, x)
        return 5 * t * (0.2969 * sqrt(x) - 0.1260 * x - 0.3516 * x * x + 0.2843 * x * x * x + a4 * x * x * x * x)
    }

    static func naca4Camber(_ x: Double, m: Double, p: Double) -> (y: Double, slope: Double) {
        guard m > 0, p > 0, p < 1 else { return (0, 0) }
        if x < p { return (m / (p * p) * (2 * p * x - x * x), 2 * m / (p * p) * (p - x)) }
        return (m / ((1 - p) * (1 - p)) * ((1 - 2 * p) + 2 * p * x - x * x), 2 * m / ((1 - p) * (1 - p)) * (p - x))
    }

    /// NACA 6-series a = 1.0 mean line (uniform load).
    static func naca6MeanLine(_ x: Double, designCl: Double) -> (y: Double, slope: Double) {
        let x = min(1 - 1e-12, max(1e-12, x))
        let k = -designCl / (4 * .pi)
        return (k * ((1 - x) * log(1 - x) + x * log(x)), k * (log(x) - log(1 - x)))
    }

    /// Kármán–Trefftz profile (Joukowski for a 0° trailing-edge angle), traced
    /// from the trailing edge over the upper side; chord not yet normalised.
    static func karmanTrefftz(xc: Double, yc: Double, teAngle: Double, count: Int) throws -> [SIMD2<Double>] {
        guard xc > 0, xc < 0.5, abs(yc) < 0.5, (0..<60).contains(teAngle) else {
            throw Failure.invalidParameters(L("Circle offset 0 < xc < 0.5, |yc| < 0.5 and trailing-edge angle 0–60°."))
        }
        let n = 2 - teAngle / 180
        let radius = hypot(1 + xc, yc)
        let start = atan2(-yc, 1 + xc)
        var points: [SIMD2<Double>] = []
        for k in 0..<count {
            let phi = start + 2 * .pi * Double(k) / Double(count)
            let zeta = SIMD2(-xc + radius * cos(phi), yc + radius * sin(phi))
            points.append(karmanTrefftzMap(zeta, n: n))
        }
        points.append(points[0])
        return points
    }

    /// z = n (1 + w^n)/(1 − w^n), w = (ζ − 1)/(ζ + 1); n = 2 is ζ + 1/ζ.
    static func karmanTrefftzMap(_ zeta: SIMD2<Double>, n: Double) -> SIMD2<Double> {
        func div(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
            let d = simd_length_squared(b)
            return SIMD2((a.x * b.x + a.y * b.y) / d, (a.y * b.x - a.x * b.y) / d)
        }
        let w = div(zeta - SIMD2(1, 0), zeta + SIMD2(1, 0))
        let r = simd_length(w)
        guard r > 1e-300 else { return SIMD2(n, 0) }
        let a = atan2(w.y, w.x)
        let wn = pow(r, n) * SIMD2(cos(n * a), sin(n * a))
        return n * div(SIMD2(1, 0) + wn, SIMD2(1, 0) - wn)
    }

    // MARK: Options

    /// Camber and thickness scaling on station pairs (mean point and half
    /// thickness vector), including target max thickness / camber.
    static func applyScaling(_ shape: inout AirfoilShape, spec: AirfoilSpec) {
        var thicknessScale = spec.value(AirfoilKey.thicknessScale, 1)
        var camberScale = spec.value(AirfoilKey.camberScale, 1)
        let pairs = zip(shape.upper, shape.lower)
        if let target = spec[AirfoilKey.maxThickness], target > 0 {
            let native = AirfoilMath.peak(pairs.map { simd_distance($0.0, $0.1) })
            if native > 1e-9 { thicknessScale *= target / 100 / native }
        }
        if let target = spec[AirfoilKey.maxCamber], target > 0 {
            let native = AirfoilMath.peak(pairs.map { abs($0.0.y + $0.1.y) / 2 })
            if native > 1e-6 { camberScale *= target / 100 / native }
        }
        guard thicknessScale != 1 || camberScale != 1 else { return }
        for i in shape.upper.indices {
            let u = shape.upper[i], l = shape.lower[i]
            var mid = (u + l) / 2
            let half = (u - l) / 2
            mid.y *= camberScale
            shape.upper[i] = mid + half * thicknessScale
            shape.lower[i] = mid - half * thicknessScale
        }
    }

    /// Sharp: the gap closes linearly along the chord. Blunt with a thickness
    /// (% chord): after closing, the surfaces open linearly to that gap.
    /// Blunt without a thickness keeps the family's own trailing edge.
    static func applyTrailingEdge(_ shape: inout AirfoilShape, spec: AirfoilSpec, stations x: [Double]) {
        let te = spec.value(AirfoilKey.teThickness, 0) / 100
        guard spec.isSharp || te > 0, let u = shape.upper.last, let l = shape.lower.last else { return }
        let gap = u - l
        for i in shape.upper.indices {
            let w = min(1, max(0, x[i]))
            shape.upper[i] -= gap * (w / 2)
            shape.lower[i] += gap * (w / 2)
            if !spec.isSharp {
                shape.upper[i].y += w * te / 2
                shape.lower[i].y -= w * te / 2
            }
        }
    }
}

/// NACA 4-digit modified thickness (00tt-IT): leading-edge index I and position
/// of max thickness T/10 (Abbott & von Doenhoff, §6.4; Ladson et al. NASA TM 4741).
struct NACAModifiedThickness {
    let a: [Double]
    let d: [Double]
    let m: Double

    init(leIndex: Double, maxThicknessPosition m: Double) {
        self.m = m
        let chi = leIndex >= 9 ? 10.3923 / 6 : leIndex / 6
        let a0 = 0.296904 * chi
        // Trailing-edge slope d1 by position of max thickness (Abbott & von Doenhoff).
        let d1 = AirfoilInterpolant(xs: [0.2, 0.3, 0.4, 0.5, 0.6], ys: [0.200, 0.234, 0.315, 0.465, 0.700])(m)
        let d0 = 0.002, um = 1 - m
        // Aft: f(m) = 0.1, f'(m) = 0.
        let det = um * um * 3 * um * um - um * um * um * 2 * um
        let r1 = 0.1 - d0 - d1 * um, r2 = -d1
        let d2 = (r1 * 3 * um * um - um * um * um * r2) / det
        let d3 = (um * um * r2 - 2 * um * r1) / det
        d = [d0, d1, d2, d3]
        // Fore: g(m) = 0.1, g'(m) = 0, g''(m) = f''(m).
        let curvature = 2 * d2 + 6 * d3 * um
        let solution = AirfoilMath.solve([[m, m * m, m * m * m], [1, 2 * m, 3 * m * m], [0, 2, 6 * m]],
                                         [0.1 - a0 * sqrt(m), -a0 / (2 * sqrt(m)), curvature + a0 / (4 * pow(m, 1.5))]) ?? [0, 0, 0]
        a = [a0] + solution
    }

    func thickness(_ x: Double, t: Double) -> Double {
        let x = min(1, max(0, x))
        let g: Double
        if x <= m {
            g = a[0] * sqrt(x) + a[1] * x + a[2] * x * x + a[3] * x * x * x
        } else {
            let u = 1 - x
            g = d[0] + d[1] * u + d[2] * u * u + d[3] * u * u * u
        }
        return t / 0.2 * g
    }
}

/// NACA 5-digit mean lines LPQ (design lift 0.15·L, max camber at P/20,
/// Q = 1 reflexed). Constants for L = 2 from Abbott & von Doenhoff / NASA TM 4741,
/// scaled linearly with L.
struct NACA5MeanLine {
    let m: Double
    let k1: Double
    /// k2/k1; nil for the standard (non-reflexed) line.
    let reflex: Double?

    init?(code: Int) {
        guard (1000...99999).contains(code) else { return nil }
        let l = code / 10000, p = (code / 1000) % 10, q = (code / 100) % 10, t = code % 100
        guard l >= 1, (1...5).contains(p), q == 0 || (q == 1 && p >= 2), t > 0 else { return nil }
        let scale = Double(l) / 2
        if q == 0 {
            m = [0.0580, 0.1260, 0.2025, 0.2900, 0.3910][p - 1]
            k1 = [361.4, 51.640, 15.957, 6.643, 3.230][p - 1] * scale
            reflex = nil
        } else {
            m = [0.1300, 0.2170, 0.3180, 0.4410][p - 2]
            k1 = [51.990, 15.793, 6.520, 3.191][p - 2] * scale
            reflex = [0.000764, 0.00677, 0.0303, 0.1355][p - 2]
        }
    }

    func camber(_ x: Double) -> (y: Double, slope: Double) {
        if let r = reflex {
            let c = r * pow(1 - m, 3) + m * m * m
            if x < m { return (k1 / 6 * (pow(x - m, 3) - c * x + m * m * m), k1 / 6 * (3 * pow(x - m, 2) - c)) }
            return (k1 / 6 * (r * pow(x - m, 3) - c * x + m * m * m), k1 / 6 * (3 * r * pow(x - m, 2) - c))
        }
        if x < m { return (k1 / 6 * (x * x * x - 3 * m * x * x + m * m * (3 - m) * x), k1 / 6 * (3 * x * x - 6 * m * x + m * m * (3 - m))) }
        return (k1 * m * m * m / 6 * (1 - x), -k1 * m * m * m / 6)
    }
}

/// NACA 6-series thickness: the published basic thickness forms 63-010, 64-010
/// and 65-010 (Abbott & von Doenhoff, Appendix I), scaled linearly to t/c.
/// The exact 6-series forms of other thicknesses come from separate conformal
/// maps; linear scaling stays within about 0.1 % chord of them up to t/c ≈ 15 %.
/// Interpolation uses yt/√x so the leading-edge radius (∝ t²) is kept.
struct NACA6Thickness {
    static let stations: [Double] = [0, 0.005, 0.0075, 0.0125, 0.025, 0.05, 0.075, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35,
                                     0.4, 0.45, 0.5, 0.55, 0.6, 0.65, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95, 1]
    /// Half thickness in % chord at 10 % thickness, and leading-edge radius in % chord.
    static let forms: [Int: (y: [Double], rLE: Double)] = [
        63: ([0, 0.829, 1.004, 1.275, 1.756, 2.440, 2.950, 3.362, 3.994, 4.445, 4.753, 4.938, 5.000,
              4.938, 4.766, 4.496, 4.140, 3.715, 3.234, 2.712, 2.166, 1.618, 1.088, 0.604, 0.214, 0], 0.770),
        64: ([0, 0.820, 0.989, 1.250, 1.701, 2.343, 2.826, 3.221, 3.842, 4.302, 4.639, 4.864, 4.980,
              4.988, 4.843, 4.586, 4.238, 3.820, 3.345, 2.827, 2.281, 1.722, 1.176, 0.671, 0.248, 0], 0.687),
        65: ([0, 0.772, 0.932, 1.169, 1.574, 2.177, 2.647, 3.040, 3.666, 4.143, 4.503, 4.760, 4.924,
              4.996, 4.963, 4.812, 4.530, 4.146, 3.682, 3.156, 2.584, 1.987, 1.385, 0.810, 0.306, 0], 0.687),
    ]

    let shape: AirfoilInterpolant

    init?(series: Int) {
        guard let form = Self.forms[series] else { return nil }
        let g = zip(Self.stations, form.y).map { x, y in x == 0 ? sqrt(2 * form.rLE / 100) : y / 100 / sqrt(x) }
        shape = AirfoilInterpolant(xs: Self.stations, ys: g)
    }

    func thickness(_ x: Double, t: Double) -> Double {
        let x = min(1, max(0, x))
        return t / 0.1 * sqrt(x) * shape(x)
    }
}

/// Kulfan class/shape transformation: y = x^N1 (1−x)^N2 · Σ Aᵢ·Bᵢ,ₙ(x).
enum AirfoilCST {
    static func binomial(_ n: Int, _ k: Int) -> Double {
        var result = 1.0
        for i in 0..<k { result = result * Double(n - i) / Double(i + 1) }
        return result
    }

    static func basis(_ x: Double, order n: Int, n1: Double = 0.5, n2: Double = 1) -> [Double] {
        let x = min(1, max(0, x))
        let c = pow(x, n1) * pow(1 - x, n2)
        return (0...n).map { i in c * binomial(n, i) * pow(x, Double(i)) * pow(1 - x, Double(n - i)) }
    }

    static func surface(_ x: Double, weights: [Double], n1: Double = 0.5, n2: Double = 1) -> Double {
        zip(basis(x, order: weights.count - 1, n1: n1, n2: n2), weights).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// Least-squares weights of both surfaces (trailing-edge gap removed linearly).
    static func fit(_ shape: AirfoilShape, order: Int) -> (upper: [Double], lower: [Double], teThickness: Double) {
        let upper = AirfoilSurfaceFunction(shape.upper), lower = AirfoilSurfaceFunction(shape.lower)
        let du = upper(1), dl = lower(1)
        let xs = AirfoilGenerator.stations(160, spacing: .cosine).filter { $0 > 1e-6 && $0 < 1 - 1e-6 }
        func weights(_ surface: AirfoilSurfaceFunction, te: Double) -> [Double] {
            var normal = Array(repeating: Array(repeating: 0.0, count: order + 1), count: order + 1)
            var rhs = Array(repeating: 0.0, count: order + 1)
            for x in xs {
                let b = basis(x, order: order)
                let y = surface(x) - x * te
                for i in 0...order {
                    rhs[i] += b[i] * y
                    for j in 0...order { normal[i][j] += b[i] * b[j] }
                }
            }
            return AirfoilMath.solve(normal, rhs) ?? Array(repeating: 0, count: order + 1)
        }
        return (weights(upper, te: du), weights(lower, te: dl), du - dl)
    }
}

/// PARSEC (Sobieczky) with separate upper/lower leading-edge radii: 12
/// parameters. Each surface is Σ aₙ x^(n−½), n = 1…6.
/// Trailing edge: yTE = mean height, dyTE = gap, alphaTE = direction of the
/// trailing edge (degrees, positive pointing down), betaTE = wedge angle.
/// Upper slope at x = 1 is −tan(α + β/2), lower −tan(α − β/2).
struct AirfoilParsec {
    static let defaultValues: [Double] = [0.0155, 0.0155, 0.30, 0.060, -0.45, 0.30, -0.060, 0.45, 0, 0, 0, 14]

    let upperCoefficients: [Double]
    let lowerCoefficients: [Double]

    init(values v: [Double]) throws {
        guard v.count == 12, v[0] > 0, v[1] > 0, (0.05...0.95).contains(v[2]), (0.05...0.95).contains(v[5]) else {
            throw AirfoilGenerator.Failure.invalidParameters(L("PARSEC needs positive leading-edge radii and crest positions between 5 % and 95 %."))
        }
        let alpha = v[10] * .pi / 180, beta = v[11] * .pi / 180
        guard let upper = Self.solve(rLE: v[0], sign: 1, crestX: v[2], crestY: v[3], crestCurvature: v[4], teY: v[8] + v[9] / 2, teSlope: -tan(alpha + beta / 2)),
              let lower = Self.solve(rLE: v[1], sign: -1, crestX: v[5], crestY: v[6], crestCurvature: v[7], teY: v[8] - v[9] / 2, teSlope: -tan(alpha - beta / 2)) else {
            throw AirfoilGenerator.Failure.invalidParameters(L("These PARSEC parameters have no solution."))
        }
        upperCoefficients = upper
        lowerCoefficients = lower
    }

    private static func solve(rLE: Double, sign: Double, crestX x: Double, crestY: Double, crestCurvature: Double, teY: Double, teSlope: Double) -> [Double]? {
        let a1 = sign * sqrt(2 * rLE)
        let powers = (2...6).map { Double($0) - 0.5 }
        func value(_ p: Double, _ x: Double) -> Double { pow(x, p) }
        func slope(_ p: Double, _ x: Double) -> Double { p * pow(x, p - 1) }
        func curvature(_ p: Double, _ x: Double) -> Double { p * (p - 1) * pow(x, p - 2) }
        let matrix = [powers.map { value($0, 1) }, powers.map { slope($0, 1) }, powers.map { value($0, x) }, powers.map { slope($0, x) }, powers.map { curvature($0, x) }]
        let rhs = [teY - a1, teSlope - a1 * 0.5, crestY - a1 * value(0.5, x), -a1 * slope(0.5, x), crestCurvature - a1 * curvature(0.5, x)]
        guard let rest = AirfoilMath.solve(matrix, rhs) else { return nil }
        return [a1] + rest
    }

    static func evaluate(_ coefficients: [Double], _ x: Double) -> Double {
        let x = min(1, max(0, x))
        return coefficients.enumerated().reduce(0) { $0 + $1.element * pow(x, Double($1.offset) + 0.5) }
    }
    func upper(_ x: Double) -> Double { Self.evaluate(upperCoefficients, x) }
    func lower(_ x: Double) -> Double { Self.evaluate(lowerCoefficients, x) }
}

/// Monotone piecewise-cubic (Fritsch–Carlson) interpolation, constant outside.
struct AirfoilInterpolant: Sendable {
    let xs: [Double]
    let ys: [Double]
    let slopes: [Double]

    init(xs: [Double], ys: [Double]) {
        self.xs = xs
        self.ys = ys
        let n = xs.count
        guard n > 1 else { slopes = Array(repeating: 0, count: n); return }
        let secants: [Double] = (0..<(n - 1)).map { i in
            let dx: Double = xs[i + 1] - xs[i]
            let dy: Double = ys[i + 1] - ys[i]
            return dy / max(1e-300, dx)
        }
        var m = [Double](repeating: 0, count: n)
        m[0] = secants[0]
        m[n - 1] = secants[n - 2]
        for i in 1..<(n - 1) {
            if secants[i - 1] * secants[i] <= 0 { m[i] = 0; continue }
            let h0 = xs[i] - xs[i - 1], h1 = xs[i + 1] - xs[i]
            let w1 = 2 * h1 + h0, w2 = h1 + 2 * h0
            m[i] = (w1 + w2) / (w1 / secants[i - 1] + w2 / secants[i])
        }
        slopes = m
    }

    func callAsFunction(_ x: Double) -> Double {
        guard let first = xs.first, let last = xs.last else { return 0 }
        if x <= first { return ys[0] }
        if x >= last { return ys[ys.count - 1] }
        var lo = 0, hi = xs.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if xs[mid] <= x { lo = mid } else { hi = mid }
        }
        let h = xs[hi] - xs[lo], s = (x - xs[lo]) / h
        let h00 = (1 + 2 * s) * (1 - s) * (1 - s), h10 = s * (1 - s) * (1 - s), h01 = s * s * (3 - 2 * s), h11 = s * s * (s - 1)
        return h00 * ys[lo] + h10 * h * slopes[lo] + h01 * ys[hi] + h11 * h * slopes[hi]
    }
}

/// y(x) of one surface (points from leading to trailing edge), interpolated
/// over √x so the round nose stays smooth.
struct AirfoilSurfaceFunction {
    let interpolant: AirfoilInterpolant

    init(_ points: [SIMD2<Double>]) {
        var us: [Double] = [], ys: [Double] = []
        for p in points {
            let u = sqrt(max(0, p.x))
            if let last = us.last, u <= last + 1e-12 { continue }
            us.append(u)
            ys.append(p.y)
        }
        interpolant = AirfoilInterpolant(xs: us, ys: ys)
    }

    func callAsFunction(_ x: Double) -> Double { interpolant(sqrt(max(0, x))) }
}

enum AirfoilMath {
    /// Gaussian elimination with partial pivoting.
    static func solve(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        let n = rhs.count
        guard n > 0, matrix.count == n else { return nil }
        var a = matrix, b = rhs
        for column in 0..<n {
            let pivot = (column..<n).max { abs(a[$0][column]) < abs(a[$1][column]) }!
            guard abs(a[pivot][column]) > 1e-300 else { return nil }
            if pivot != column { a.swapAt(pivot, column); b.swapAt(pivot, column) }
            let inverse = 1 / a[column][column]
            for row in (column + 1)..<n where a[row][column] != 0 {
                let factor = a[row][column] * inverse
                for k in column..<n { a[row][k] -= factor * a[column][k] }
                b[row] -= factor * b[column]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<n { sum -= a[row][k] * x[k] }
            x[row] = sum / a[row][row]
        }
        return x.allSatisfy(\.isFinite) ? x : nil
    }

    /// Maximum of sampled values, refined by a parabola through the neighbours.
    static func peak(_ values: [Double]) -> Double {
        peakLocation(values).value
    }

    /// Fractional index and value of the maximum.
    static func peakLocation(_ values: [Double]) -> (index: Double, value: Double) {
        guard let i = values.indices.max(by: { values[$0] < values[$1] }) else { return (0, 0) }
        guard i > 0, i < values.count - 1 else { return (Double(i), values[i]) }
        let a = values[i - 1], b = values[i], c = values[i + 1]
        let denominator = a - 2 * b + c
        guard abs(denominator) > 1e-300 else { return (Double(i), b) }
        let offset = 0.5 * (a - c) / denominator
        return (Double(i) + offset, b - 0.25 * (a - c) * offset)
    }
}
