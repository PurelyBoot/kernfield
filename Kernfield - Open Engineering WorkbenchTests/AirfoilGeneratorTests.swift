import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

/// Reference cases of docs/VALIDATION.md, section "Airfoils".
final class AirfoilGeneratorTests: XCTestCase {
    private func spec(_ family: AirfoilFamily, _ values: [String: Double] = [:]) -> AirfoilSpec {
        var spec = AirfoilSpec(family: family)
        for (key, value) in values { spec[key] = value }
        return spec
    }

    private func shape(_ family: AirfoilFamily, _ values: [String: Double] = [:]) throws -> AirfoilShape {
        try AirfoilGenerator.shape(spec(family, values))
    }

    /// Published NACA 0012 ordinates (Abbott & von Doenhoff, open TE).
    func testNACA4ThicknessAtKnownStations() {
        let table: [(Double, Double)] = [(0.0125, 1.894), (0.05, 3.555), (0.1, 4.683), (0.2, 5.737), (0.3, 6.002), (0.5, 5.294), (0.7, 3.664), (0.9, 1.448), (1.0, 0.126)]
        for (x, y) in table {
            XCTAssertEqual(AirfoilGenerator.naca4Thickness(x, t: 0.12) * 100, y, accuracy: 0.005, "x = \(x)")
        }
        XCTAssertEqual(AirfoilGenerator.naca4Thickness(1, t: 0.12, a4: -0.1036), 0, accuracy: 1e-5)
    }

    func testLegacyNACAFeatureMatchesGenerator() throws {
        var legacy = CADFeature.primitive(.sketchNACA)
        legacy.parameters["code"] = 2412
        var generated = legacy
        generated.parameters[AirfoilKey.family] = 0
        let a = CADNACAProfile.outline(of: legacy), b = CADNACAProfile.outline(of: generated)
        XCTAssertEqual(a.count, b.count)
        for (p, q) in zip(a, b) { XCTAssertLessThan(simd_distance(p, q), 1e-9) }
        XCTAssertLessThan(simd_distance(b[CADNACAProfile.leadingEdgeIndex(generated)], SIMD2(0, 0)), 1e-9)
    }

    func testNACA4ModifiedPutsMaxThicknessAndNoseWhereRequested() throws {
        let s = try shape(.naca4Modified, [AirfoilKey.code: 12, AirfoilKey.leIndex: 6, AirfoilKey.thicknessPosition: 4, AirfoilKey.closedTE: 0, AirfoilKey.points: 160])
        let g = AirfoilAnalysis.geometry(s, sharp: false)
        XCTAssertEqual(g.maxThickness, 0.12, accuracy: 2e-4)
        XCTAssertEqual(g.maxThicknessPosition, 0.4, accuracy: 0.01)
        // I = 6 keeps the 4-digit nose radius 1.1019 t².
        XCTAssertEqual(g.leadingEdgeRadius, 1.1019 * 0.12 * 0.12, accuracy: 0.05 * 1.1019 * 0.0144)
        // Trailing-edge half thickness d0 = 0.002 → 0.01 t.
        XCTAssertEqual(NACAModifiedThickness(leIndex: 6, maxThicknessPosition: 0.4).thickness(1, t: 0.12), 0.0012, accuracy: 1e-9)
    }

    func testNACA5DigitMeanLine() throws {
        let line = try XCTUnwrap(NACA5MeanLine(code: 23012))
        // Max camber of the 230 line: 1.84 % at x = 0.15 (slope zero there).
        XCTAssertEqual(line.camber(0.15).slope, 0, accuracy: 0.002)
        XCTAssertEqual(line.camber(0.15).y, 0.0184, accuracy: 0.0002)
        XCTAssertEqual(line.camber(1).y, 0, accuracy: 1e-9)
        // Design lift 0.3 from thin-airfoil theory at the ideal angle (A0 = 0): Cl = π·A1.
        let thin = ThinAirfoilTheory.evaluate(camber: { line.camber($0).y })
        XCTAssertEqual(.pi * thin.a1, 0.3, accuracy: 0.01)
        // Reflexed 23112: the moment is close to zero.
        let reflexed = try XCTUnwrap(NACA5MeanLine(code: 23112))
        XCTAssertLessThan(abs(ThinAirfoilTheory.evaluate(camber: { reflexed.camber($0).y }).cmQuarterChord), 0.006)
        XCTAssertEqual(reflexed.camber(1).y, 0, accuracy: 1e-9)
        XCTAssertNil(NACA5MeanLine(code: 21112))
        XCTAssertNil(NACA5MeanLine(code: 26012))
    }

    func testNACA5MatchesPublishedCoordinates() throws {
        let generated = try shape(.naca5, [AirfoilKey.code: 23012, AirfoilKey.closedTE: 0, AirfoilKey.points: 160])
        let reference = try XCTUnwrap(AirfoilLibrary.coordinates(id: 12))
        try assertSurfaces(generated, matchCoordinates: reference, tolerance: 0.0015, from: 0.02)
    }

    func testNACA6SeriesAgainstPublishedSections() throws {
        // 64-012 (separate published section) vs the scaled 64-010 form.
        let s64 = try shape(.naca6, [AirfoilKey.series: 64, AirfoilKey.designCl: 0, AirfoilKey.thicknessPercent: 12, AirfoilKey.closedTE: 0, AirfoilKey.points: 160])
        try assertSurfaces(s64, matchCoordinates: XCTUnwrap(AirfoilLibrary.coordinates(id: 13)), tolerance: 0.0008, from: 0.005)
        // 65-210: a = 1.0 mean line, cli = 0.2, 10 %.
        let s65 = try shape(.naca6, [AirfoilKey.series: 65, AirfoilKey.designCl: 0.2, AirfoilKey.thicknessPercent: 10, AirfoilKey.closedTE: 0, AirfoilKey.points: 160])
        try assertSurfaces(s65, matchCoordinates: XCTUnwrap(AirfoilLibrary.coordinates(id: 16)), tolerance: 0.0005, from: 0.005)
        let s64210 = try shape(.naca6, [AirfoilKey.series: 64, AirfoilKey.designCl: 0.2, AirfoilKey.thicknessPercent: 10, AirfoilKey.closedTE: 0, AirfoilKey.points: 160])
        try assertSurfaces(s64210, matchCoordinates: XCTUnwrap(AirfoilLibrary.coordinates(id: 15)), tolerance: 0.0005, from: 0.005)
        // Mean line value: yc(0.5) = cli/(4π)·ln 2.
        XCTAssertEqual(AirfoilGenerator.naca6MeanLine(0.5, designCl: 0.2).y, 0.2 / (4 * .pi) * log(2), accuracy: 1e-12)
    }

    func testJoukowskiAgainstAnalyticMapAndLift() throws {
        // n = 2 of the Kármán–Trefftz map is ζ + 1/ζ.
        let zeta = SIMD2(0.3, 1.1)
        let direct = zeta + SIMD2(zeta.x, -zeta.y) / simd_length_squared(zeta)
        XCTAssertLessThan(simd_distance(AirfoilGenerator.karmanTrefftzMap(zeta, n: 2), direct), 1e-12)
        // Resampled profile points lie on the mapped circle (720-point trace: ≈ 4·10⁻⁵ c).
        let raw = try AirfoilGenerator.karmanTrefftz(xc: 0.1, yc: 0.08, teAngle: 0, count: 4000)
        let surfaces = try AirfoilCoordinates.normalizedSurfaces(raw)
        let resampled = try shape(.conformal, [AirfoilKey.conformalX: 0.1, AirfoilKey.conformalY: 0.08, AirfoilKey.teAngle: 0, AirfoilKey.points: 120])
        func distance(_ p: SIMD2<Double>, to polyline: [SIMD2<Double>]) -> Double {
            zip(polyline, polyline.dropFirst()).map { a, b in
                let t = min(1, max(0, simd_dot(p - a, b - a) / simd_length_squared(b - a)))
                return simd_distance(p, a + t * (b - a))
            }.min()!
        }
        for p in resampled.upper { XCTAssertLessThan(distance(p, to: surfaces.upper), 1e-4) }
        for p in resampled.lower { XCTAssertLessThan(distance(p, to: surfaces.lower), 1e-4) }
        // Panel method vs exact potential-flow lift 8πR sin(α + β)/c.
        let te = raw[0], le = raw.max { simd_distance($0, te) < simd_distance($1, te) }!
        let chord = simd_distance(te, le), tilt = atan2(te.y - le.y, te.x - le.x)
        let radius = hypot(1.1, 0.08), beta = asin(0.08 / radius)
        for alpha in [0.0, 5.0] {
            let a = alpha * .pi / 180
            let exact = 8 * .pi * radius * sin(a - tilt + beta) / chord
            let panel = try AirfoilPanelMethod.solve(shape(.conformal, [AirfoilKey.conformalX: 0.1, AirfoilKey.conformalY: 0.08, AirfoilKey.teAngle: 0, AirfoilKey.points: 160]), sharp: true, alpha: a)
            XCTAssertEqual(panel.cl, exact, accuracy: 0.015 * exact, "α = \(alpha)°")
        }
    }

    func testCSTReproducesNACA0012() throws {
        let naca = try shape(.naca4, [AirfoilKey.code: 12, AirfoilKey.points: 120])
        let fit = AirfoilCST.fit(naca, order: 6)
        var error = 0.0
        for p in naca.upper { error = max(error, abs(AirfoilCST.surface(p.x, weights: fit.upper) - p.y)) }
        for p in naca.lower { error = max(error, abs(AirfoilCST.surface(p.x, weights: fit.lower) - p.y)) }
        XCTAssertLessThan(error, 5e-4)
        // Leading-edge radius of CST: A0²/2.
        XCTAssertEqual(fit.upper[0] * fit.upper[0] / 2, 1.1019 * 0.0144, accuracy: 0.002)
        // The weights round-trip through the feature parameters.
        var cst = spec(.cst)
        cst.setCST(upper: fit.upper, lower: fit.lower)
        let regenerated = try AirfoilGenerator.shape(cst)
        XCTAssertEqual(AirfoilAnalysis.geometry(regenerated, sharp: true).maxThickness, 0.12, accuracy: 1e-3)
    }

    func testPARSECConstraintsAreMet() throws {
        let values: [Double] = [0.012, 0.008, 0.35, 0.07, -0.5, 0.3, -0.04, 0.3, 0.002, 0.004, 4, 12]
        let parsec = try AirfoilParsec(values: values)
        func slope(_ c: [Double], _ x: Double) -> Double { (AirfoilParsec.evaluate(c, x + 1e-6) - AirfoilParsec.evaluate(c, x - 1e-6)) / 2e-6 }
        func curvature(_ c: [Double], _ x: Double) -> Double {
            (AirfoilParsec.evaluate(c, x + 1e-4) - 2 * AirfoilParsec.evaluate(c, x) + AirfoilParsec.evaluate(c, x - 1e-4)) / 1e-8
        }
        let u = parsec.upperCoefficients, l = parsec.lowerCoefficients
        XCTAssertEqual(u[0] * u[0] / 2, 0.012, accuracy: 1e-12)
        XCTAssertEqual(l[0] * l[0] / 2, 0.008, accuracy: 1e-12)
        XCTAssertEqual(parsec.upper(0.35), 0.07, accuracy: 1e-10)
        XCTAssertEqual(slope(u, 0.35), 0, accuracy: 1e-6)
        XCTAssertEqual(curvature(u, 0.35), -0.5, accuracy: 1e-3)
        XCTAssertEqual(parsec.lower(0.3), -0.04, accuracy: 1e-10)
        XCTAssertEqual(slope(l, 0.3), 0, accuracy: 1e-6)
        XCTAssertEqual(curvature(l, 0.3), 0.3, accuracy: 1e-3)
        XCTAssertEqual(parsec.upper(1), 0.002 + 0.002, accuracy: 1e-10)
        XCTAssertEqual(parsec.lower(1), 0.002 - 0.002, accuracy: 1e-10)
        XCTAssertEqual(slope(u, 1 - 1e-6), -tan((4 + 6) * .pi / 180), accuracy: 1e-4)
        XCTAssertEqual(slope(l, 1 - 1e-6), -tan((4 - 6) * .pi / 180), accuracy: 1e-4)
    }

    func testPanelMethodThinSymmetricLiftSlope() throws {
        let thin = try shape(.naca4, [AirfoilKey.code: 2, AirfoilKey.points: 160])
        for alpha in [2.0, 5.0] {
            let a = alpha * .pi / 180
            let result = try AirfoilPanelMethod.solve(thin, sharp: true, alpha: a)
            XCTAssertEqual(result.cl, 2 * .pi * a, accuracy: 0.03 * 2 * .pi * a, "α = \(alpha)°")
            XCTAssertEqual(result.clCirculation, result.cl, accuracy: 0.01 * result.cl)
        }
        XCTAssertEqual(try AirfoilPanelMethod.solve(thin, sharp: true, alpha: 0).cl, 0, accuracy: 1e-9)
    }

    /// Abbott & von Doenhoff, NACA 0012 at α = 0: (v/V)² of the potential flow.
    func testPanelMethodNACA0012PressureDistribution() throws {
        let naca = try shape(.naca4, [AirfoilKey.code: 12, AirfoilKey.closedTE: 0, AirfoilKey.points: 120])
        let result = try AirfoilPanelMethod.solve(naca, sharp: false, alpha: 0)
        let table: [(Double, Double)] = [(0.05, 1.378), (0.1, 1.411), (0.15, 1.411), (0.2, 1.399), (0.3, 1.350), (0.4, 1.288), (0.5, 1.228), (0.6, 1.166), (0.7, 1.109), (0.8, 1.044)]
        let samples = result.upper.sorted { $0.x < $1.x }
        for (x, speed2) in table {
            let i = try XCTUnwrap(samples.firstIndex { $0.x >= x })
            let a = samples[i - 1], b = samples[i]
            let cp = a.cp + (b.cp - a.cp) * (x - a.x) / (b.x - a.x)
            XCTAssertEqual(1 - cp, speed2, accuracy: 0.03 * speed2, "x = \(x)")
        }
        // Symmetric: both sides equal.
        for (u, l) in zip(result.upper, result.lower) { XCTAssertEqual(u.cp, l.cp, accuracy: 1e-6) }
    }

    /// NACA 2412: thin-airfoil α₀ = −2.08° (analytic for the 4-digit line), published
    /// α₀ ≈ −2.1° and Cm,c/4 ≈ −0.047 (Abbott & von Doenhoff, Re 3–9·10⁶).
    func testNACA2412AgainstThinAirfoilAndPublishedData() throws {
        let naca = try shape(.naca4, [AirfoilKey.code: 2412, AirfoilKey.closedTE: 0, AirfoilKey.points: 120])
        let thin = ThinAirfoilTheory.evaluate(naca)
        let analytic = ThinAirfoilTheory.evaluate(camber: { AirfoilGenerator.naca4Camber($0, m: 0.02, p: 0.4).y })
        XCTAssertEqual(analytic.zeroLiftAngle * 180 / .pi, -2.08, accuracy: 0.02)
        XCTAssertEqual(thin.zeroLiftAngle * 180 / .pi, -2.08, accuracy: 0.1)
        XCTAssertEqual(analytic.cmQuarterChord, -0.053, accuracy: 0.002)
        let p0 = try AirfoilPanelMethod.solve(naca, sharp: false, alpha: 0)
        let p4 = try AirfoilPanelMethod.solve(naca, sharp: false, alpha: 4 * .pi / 180)
        let slope = (p4.cl - p0.cl) / (4 * .pi / 180)
        let alphaZero = -p0.cl / slope * 180 / .pi
        XCTAssertEqual(alphaZero, -2.1, accuracy: 0.3)
        // Inviscid slope 2π(1 + 0.77 t/c) within 3 %.
        XCTAssertEqual(slope, 2 * .pi * (1 + 0.77 * 0.12), accuracy: 0.03 * 2 * .pi * 1.09)
        XCTAssertEqual(p0.cmQuarterChord, -0.047, accuracy: 0.012)
        XCTAssertEqual(p0.cmQuarterChord, thin.cmQuarterChord, accuracy: 0.006)
    }

    func testDatParsingSeligAndLednicer() throws {
        let selig = """
        TEST SELIG # comment
        1.0 0.0
        0.5 0.06
        0.0 0.0
        0.5 -0.04
        1.0 0.0
        """
        let a = try AirfoilCoordinates.parse(selig)
        XCTAssertEqual(a.format, .selig)
        XCTAssertEqual(a.name, "TEST SELIG")
        XCTAssertEqual(a.points.count, 5)
        let lednicer = """
         TEST LEDNICER
              3.       3.

         0.0000000 0.0000000
         0.5000000 .0600000
         1.0000000 0.0000000

         0.0000000 0.0000000
         0.5000000 -.0400000
         1.0000000 0.0000000
        """
        let b = try AirfoilCoordinates.parse(lednicer)
        XCTAssertEqual(b.format, .lednicer)
        XCTAssertEqual(b.points, a.points)
        XCTAssertThrowsError(try AirfoilCoordinates.parse("name\n1 0\n0 0"))
        XCTAssertThrowsError(try AirfoilCoordinates.parse("name\n1 0\n0.5 x\n0 0\n0.5 -0.1\n1 0"))
        // Bundled files of both formats: NACA 0012 (Lednicer) and S1223 (Selig).
        let n0012 = try XCTUnwrap(AirfoilLibrary.coordinates(id: 10))
        let g0012 = AirfoilAnalysis.geometry(try AirfoilCoordinates.resample(n0012, stations: AirfoilGenerator.stations(120, spacing: .cosine)), sharp: false)
        XCTAssertEqual(g0012.maxThickness, 0.12, accuracy: 5e-4)
        XCTAssertEqual(g0012.maxThicknessPosition, 0.30, accuracy: 0.01)
        let s1223 = AirfoilAnalysis.geometry(try shape(.library, [AirfoilKey.library: 1, AirfoilKey.points: 120]), sharp: true)
        XCTAssertEqual(s1223.maxThickness, 0.121, accuracy: 0.002)
        XCTAssertEqual(s1223.maxCamber, 0.086, accuracy: 0.003)
    }

    func testEveryLibraryProfileLoads() throws {
        for entry in AirfoilLibrary.entries {
            let s = try shape(.library, [AirfoilKey.library: Double(entry.id)])
            let g = AirfoilAnalysis.geometry(s, sharp: true)
            XCTAssertGreaterThan(g.maxThickness, 0.08, entry.name)
            XCTAssertLessThan(g.maxThickness, 0.13, entry.name)
        }
    }

    func testOptionsTrailingEdgeScalingMirrorAndPlacement() throws {
        let blunt = try shape(.naca4, [AirfoilKey.code: 12, AirfoilKey.closedTE: 0, AirfoilKey.teThickness: 1])
        XCTAssertEqual(blunt.trailingEdgeGap, 0.01, accuracy: 1e-9)
        XCTAssertEqual(try shape(.naca4, [AirfoilKey.code: 12]).trailingEdgeGap, 0, accuracy: 1e-12)
        let target = AirfoilAnalysis.geometry(try shape(.library, [AirfoilKey.library: 1, AirfoilKey.maxThickness: 15, AirfoilKey.points: 120]), sharp: true)
        XCTAssertEqual(target.maxThickness, 0.15, accuracy: 0.002)
        let scaled = AirfoilAnalysis.geometry(try shape(.naca4, [AirfoilKey.code: 2412, AirfoilKey.camberScale: 2, AirfoilKey.points: 120]), sharp: true)
        XCTAssertEqual(scaled.maxCamber, 0.04, accuracy: 0.001)
        let normal = try shape(.naca4, [AirfoilKey.code: 2412]), inverted = try shape(.naca4, [AirfoilKey.code: 2412, AirfoilKey.inverted: 1])
        XCTAssertEqual(inverted.upper.map(\.y), normal.lower.map { -$0.y })
        // Inverted wing: downforce at zero angle of attack (α₀ moves to about +2°).
        XCTAssertLessThan(try AirfoilPanelMethod.solve(inverted, sharp: true, alpha: 0).cl, -0.2)
        // Half-cosine spacing: dense at the nose only.
        let half = AirfoilGenerator.stations(10, spacing: .halfCosine)
        XCTAssertLessThan(half[1] - half[0], half[10] - half[9])
        // Chord, angle (nose-up: the trailing edge goes down) and translation.
        var placed = spec(.naca4, [AirfoilKey.chord: 200, AirfoilKey.angle: 90, AirfoilKey.x: 10, AirfoilKey.y: 20])
        var outline = try AirfoilGenerator.outline(placed)
        XCTAssertLessThan(simd_distance(outline[0], SIMD2(10, -180)), 1e-9)
        placed[AirfoilKey.angle] = 0
        outline = try AirfoilGenerator.outline(placed)
        XCTAssertLessThan(simd_distance(outline[placed.pointsPerSide], SIMD2(10, 20)), 1e-9)
    }

    func testGeometryReportOfNACA0012() throws {
        let g = AirfoilAnalysis.geometry(try shape(.naca4, [AirfoilKey.code: 12, AirfoilKey.closedTE: 0, AirfoilKey.points: 160]), sharp: false)
        XCTAssertEqual(g.maxThickness, 0.12, accuracy: 1e-4)
        XCTAssertEqual(g.maxThicknessPosition, 0.30, accuracy: 0.005)
        XCTAssertEqual(g.maxCamber, 0, accuracy: 1e-9)
        XCTAssertEqual(g.leadingEdgeRadius, 1.1019 * 0.0144, accuracy: 0.03 * 1.1019 * 0.0144)
        // Area of a NACA 00xx section: 0.6851 · t · c².
        XCTAssertEqual(g.area, 0.6851 * 0.12, accuracy: 5e-4)
        XCTAssertEqual(g.centroid.y, 0, accuracy: 1e-9)
        XCTAssertEqual(g.centroid.x, 0.42, accuracy: 0.01)
    }

    func testWingTipSection() throws {
        let root: [String: Double] = ["chord": 200, "x": 0, "y": 0, "angle": 0, "family": 0, "code": 2412]
        let tip = AirfoilWing.tipParameters(root: root, loft: ["offset": 500, "taper": 0.5, "sweep": 10, "dihedral": 5, "twist": -2])
        XCTAssertEqual(tip["chord"]!, 100, accuracy: 1e-12)
        XCTAssertEqual(tip["angle"]!, -2, accuracy: 1e-12)
        // The tip quarter chord sits on the swept, raised leading-edge line + c/4.
        let a = 2 * Double.pi / 180
        let quarter = SIMD2(tip["x"]!, tip["y"]!) + 25 * SIMD2(cos(a), sin(a))
        XCTAssertEqual(quarter.x, 500 * tan(10 * .pi / 180) + 25, accuracy: 1e-9)
        XCTAssertEqual(quarter.y, 500 * tan(5 * .pi / 180), accuracy: 1e-9)
    }

    func testWingLoftBuildsASolid() throws {
        var profile = CADFeature.primitive(.sketchNACA)
        profile.sketchPlane = .xy
        profile.parameters = AirfoilSpec(family: .naca4).parameters
        var wing = CADFeature(name: "Wing", kind: .loft, parameters: AirfoilWing.defaultParameters)
        wing.parameters["taper"] = 0.6
        wing.parameters["twist"] = -3
        wing.profileFeatureID = profile.id
        var document = CADPartDocument.standard
        document.features = [profile, wing]
        let preview: CADBRepPreview
        do { preview = try OpenCASCADEBRepService.evaluatePreview(document: document) } catch OpenCASCADEBRepService.Error.gmshUnavailable {
            throw XCTSkip("Gmsh is not installed")
        }
        XCTAssertEqual(preview.bodies.count, 1)
        // Volume of a linearly tapered panel ≈ A_root · span · (1 + λ + λ²)/3.
        let area = AirfoilAnalysis.geometry(try AirfoilGenerator.shape(AirfoilSpec(parameters: profile.parameters)), sharp: true).area * 100 * 100
        let expected = area * 300 * (1 + 0.6 + 0.36) / 3
        var volume = 0.0
        let positions = preview.bodies[0].positions
        for i in stride(from: 0, to: positions.count, by: 3) {
            volume += simd_dot(SIMD3<Double>(positions[i]), simd_cross(SIMD3<Double>(positions[i + 1]), SIMD3<Double>(positions[i + 2]))) / 6
        }
        XCTAssertEqual(abs(volume), expected, accuracy: 0.02 * expected)
    }

    /// The Optimization module varies parameter-table values; profile keys follow by formula.
    func testParameterTableDrivesProfileThicknessAndChord() throws {
        var profile = CADFeature.primitive(.sketchNACA)
        profile.sketchPlane = .xy
        profile.parameters = AirfoilSpec(family: .library).parameters
        profile.expressions = [AirfoilKey.maxThickness: "dicke", AirfoilKey.chord: "tiefe"]
        var document = CADPartDocument.standard
        document.features = [profile]
        document.parameters = [CADParameter(name: "dicke", expression: "14"), CADParameter(name: "tiefe", expression: "250")]
        try CADParameterResolver.apply(&document)
        let outline = CADNACAProfile.outline(of: document.features[0])
        XCTAssertEqual(outline.map(\.x).max()!, 250, accuracy: 0.5)
        let shape = try AirfoilGenerator.shape(AirfoilSpec(parameters: document.features[0].parameters))
        XCTAssertEqual(AirfoilAnalysis.geometry(shape, sharp: true).maxThickness, 0.14, accuracy: 0.002)
    }

    // MARK: Helpers

    /// Both surfaces of `shape` against a coordinate file at the file's own stations.
    private func assertSurfaces(_ shape: AirfoilShape, matchCoordinates points: [SIMD2<Double>], tolerance: Double, from xMin: Double,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let reference = try AirfoilCoordinates.normalizedSurfaces(points)
        let upper = AirfoilSurfaceFunction(shape.upper), lower = AirfoilSurfaceFunction(shape.lower)
        for p in reference.upper where p.x >= xMin && p.x <= 0.99 {
            XCTAssertEqual(upper(p.x), p.y, accuracy: tolerance, "upper x = \(p.x)", file: file, line: line)
        }
        for p in reference.lower where p.x >= xMin && p.x <= 0.99 {
            XCTAssertEqual(lower(p.x), p.y, accuracy: tolerance, "lower x = \(p.x)", file: file, line: line)
        }
    }
}
