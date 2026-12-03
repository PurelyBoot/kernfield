import Foundation

enum CouetteChannelPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case couette = "Couette"
    case poiseuille = "Poiseuille"
    case combined = "Couette-Poiseuille"
    case opposing = "Gegenläufige Wand"
    case custom = "Frei"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .couette: return "Couette"
        case .poiseuille: return "Poiseuille"
        case .combined: return "Couette-Poiseuille"
        case .opposing: return L("Opposing wall")
        case .custom: return L("Custom (expert)")
        }
    }
    /// Upper wall speed [m/s] and pressure drop [Pa]; nil for custom values.
    var values: (wallSpeed: Double, pressureDrop: Double)? {
        switch self {
        case .couette: return (30, 0)
        case .poiseuille: return (0, 80)
        case .combined: return (30, 80)
        case .opposing: return (-30, 80)
        case .custom: return nil
        }
    }
}

/// Geometry-free, two-dimensional channel benchmark. X is streamwise, Y is
/// wall-normal and Z is the one-cell empty direction.
struct CouetteChannelSettings: Equatable, Codable, Sendable {
    var preset: CouetteChannelPreset = .couette
    var lengthMillimetres: Double = 20
    var heightMillimetres: Double = 1
    var depthMillimetres: Double = 10
    var cellsX: Int = 200
    var cellsY: Int = 10
    var lowerWallSpeed: Double = 0
    var wallSpeed: Double = 30
    var pressureDropPascal: Double = 0
    var inletPressurePascal: Double = 100_080
    var temperatureCelsius: Double = 20
    var dynamicViscosity: Double = 18.27e-6
    var endTime: Double = 0.05

    init() {}

    mutating func apply(_ newPreset: CouetteChannelPreset) {
        preset = newPreset
        if let values = newPreset.values {
            lowerWallSpeed = 0
            wallSpeed = values.wallSpeed
            pressureDropPascal = values.pressureDrop
        }
    }

    private enum CodingKeys: String, CodingKey {
        case preset, lengthMillimetres, heightMillimetres, depthMillimetres, cellsX, cellsY
        case lowerWallSpeed, wallSpeed, pressureDropPascal, inletPressurePascal, temperatureCelsius, dynamicViscosity, endTime
    }

    init(from decoder: Decoder) throws {
        let d = CouetteChannelSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = (try? c.decodeIfPresent(CouetteChannelPreset.self, forKey: .preset)) ?? d.preset
        lengthMillimetres = try c.decodeIfPresent(Double.self, forKey: .lengthMillimetres) ?? d.lengthMillimetres
        heightMillimetres = try c.decodeIfPresent(Double.self, forKey: .heightMillimetres) ?? d.heightMillimetres
        depthMillimetres = try c.decodeIfPresent(Double.self, forKey: .depthMillimetres) ?? d.depthMillimetres
        cellsX = try c.decodeIfPresent(Int.self, forKey: .cellsX) ?? d.cellsX
        cellsY = try c.decodeIfPresent(Int.self, forKey: .cellsY) ?? d.cellsY
        lowerWallSpeed = try c.decodeIfPresent(Double.self, forKey: .lowerWallSpeed) ?? d.lowerWallSpeed
        wallSpeed = try c.decodeIfPresent(Double.self, forKey: .wallSpeed) ?? d.wallSpeed
        pressureDropPascal = try c.decodeIfPresent(Double.self, forKey: .pressureDropPascal) ?? d.pressureDropPascal
        inletPressurePascal = try c.decodeIfPresent(Double.self, forKey: .inletPressurePascal) ?? d.inletPressurePascal
        temperatureCelsius = try c.decodeIfPresent(Double.self, forKey: .temperatureCelsius) ?? d.temperatureCelsius
        dynamicViscosity = try c.decodeIfPresent(Double.self, forKey: .dynamicViscosity) ?? d.dynamicViscosity
        endTime = try c.decodeIfPresent(Double.self, forKey: .endTime) ?? d.endTime
    }

    var reynoldsNumber: Double {
        density * maximumSpeed * heightMillimetres * 0.001 / max(dynamicViscosity, 1e-12)
    }

    /// Viscous diffusion time h²/ν; the profile is developed after a few of these.
    var diffusionTime: Double { pow(heightMillimetres * 0.001, 2) / max(kinematicViscosity, 1e-12) }

    var density: Double { inletPressurePascal / (287.058 * (temperatureCelsius + 273.15)) }
    var kinematicViscosity: Double { dynamicViscosity / density }

    /// Analytical fully developed Couette-Poiseuille profile.
    func velocity(yFraction: Double) -> Double {
        let eta = yFraction
        return lowerWallSpeed * (1 - eta) + wallSpeed * eta
            + pressureDropPascal * pow(heightMillimetres * 0.001, 2)
                / (2 * dynamicViscosity * lengthMillimetres * 0.001) * eta * (1 - eta)
    }

    var maximumSpeed: Double {
        max(0.01, (0...100).map { abs(velocity(yFraction: Double($0) / 100)) }.max() ?? 0)
    }

    var timeStep: Double {
        let dx = lengthMillimetres * 0.001 / Double(cellsX)
        let dy = heightMillimetres * 0.001 / Double(cellsY)
        return min(0.5 * min(dx, dy) / maximumSpeed, endTime / 10)
    }

    var validationMessage: String? {
        let dimensions = [lengthMillimetres, heightMillimetres, depthMillimetres, inletPressurePascal,
                          dynamicViscosity, endTime]
        guard dimensions.allSatisfy({ $0.isFinite && $0 > 0 }),
              temperatureCelsius.isFinite, temperatureCelsius > -273.15,
              lowerWallSpeed.isFinite, wallSpeed.isFinite, pressureDropPascal.isFinite else {
            return "Abmessungen, Druck, Viskosität und Endzeit müssen endlich und positiv sein."
        }
        guard (2...2000).contains(cellsX), (2...1000).contains(cellsY),
              cellsX * cellsY <= 500_000 else {
            return "X und Y brauchen mindestens zwei Zellen; maximal 500 000 Kanalzellen."
        }
        guard inletPressurePascal - pressureDropPascal > 0 else {
            return "Der Austrittsdruck muss positiv bleiben."
        }
        // isNormal also rejects subnormal viscosities (h²/ν would overflow).
        guard density.isNormal, density > 0, dynamicViscosity.isNormal,
              kinematicViscosity.isNormal, kinematicViscosity > 0, diffusionTime.isFinite,
              timeStep.isFinite, timeStep > 0 else {
            return "Dichte, kinematische Viskosität und Zeitschritt müssen endlich und positiv sein."
        }
        return nil
    }

    /// Non-blocking hints for the summary before case creation.
    var warnings: [String] {
        var result: [String] = []
        if endTime < 3 * diffusionTime {
            result.append(String(format: "Endzeit < 3·h²/ν (%.3g s): das Profil ist evtl. noch nicht ausgebildet.", 3 * diffusionTime))
        }
        if reynoldsNumber > 2000 {
            result.append(String(format: "Re ≈ %.0f: icoFoam rechnet laminar, reale Strömung kann turbulent sein.", reynoldsNumber))
        }
        if cellsY < 6 { result.append("Weniger als 6 Zellen über die Höhe lösen das Profil nur grob auf.") }
        return result
    }
}

struct CouetteProfilePoint: Equatable, Sendable, Identifiable {
    var yFraction: Double
    var simulated: Double
    var analytical: Double
    var id: Double { yFraction }
}

struct CouetteProfileResult: Equatable, Sendable {
    var time: Double
    var columnXFraction: Double
    var points: [CouetteProfilePoint]
    /// Max |u_sim - u_ana| relative to the largest analytical speed.
    var maximumRelativeError: Double {
        let scale = max(points.map { abs($0.analytical) }.max() ?? 0, 1e-12)
        return (points.map { abs($0.simulated - $0.analytical) }.max() ?? 0) / scale
    }
}

enum CouetteProfileReader {
    /// Latest written time directory (excluding 0) of a case.
    static func latestTime(in caseURL: URL) -> (time: Double, url: URL)? {
        let entries = (try? FileManager.default.contentsOfDirectory(at: caseURL, includingPropertiesForKeys: nil)) ?? []
        return entries.compactMap { url -> (Double, URL)? in
            guard let t = Double(url.lastPathComponent), t > 0,
                  FileManager.default.fileExists(atPath: url.appendingPathComponent("U").path) else { return nil }
            return (t, url)
        }.max { $0.0 < $1.0 }
    }

    /// Reads Ux over the channel height at a streamwise column (default 3/4 L,
    /// away from inlet and outlet). blockMesh numbers cells x-fastest.
    static func read(caseURL: URL, settings: CouetteChannelSettings, columnXFraction: Double = 0.75) throws -> CouetteProfileResult {
        guard let latest = latestTime(in: caseURL) else {
            throw NSError(domain: "CouetteProfileReader", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("No time directory with U found. Run icoFoam first.")])
        }
        let text = try String(contentsOf: latest.url.appendingPathComponent("U"), encoding: .utf8)
        let vectors = try parseInternalVectors(text, expected: settings.cellsX * settings.cellsY)
        let column = min(settings.cellsX - 1, max(0, Int(Double(settings.cellsX) * columnXFraction)))
        let points = (0..<settings.cellsY).map { j -> CouetteProfilePoint in
            let eta = (Double(j) + 0.5) / Double(settings.cellsY)
            return CouetteProfilePoint(yFraction: eta, simulated: vectors[column + j * settings.cellsX],
                                       analytical: settings.velocity(yFraction: eta))
        }
        return CouetteProfileResult(time: latest.time, columnXFraction: columnXFraction, points: points)
    }

    /// Returns Ux of an ASCII `internalField nonuniform List<vector>` (or uniform) entry.
    static func parseInternalVectors(_ text: String, expected: Int) throws -> [Double] {
        func fail(_ message: String) -> NSError {
            NSError(domain: "CouetteProfileReader", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard let range = text.range(of: "internalField") else { throw fail("U: internalField missing.") }
        let rest = text[range.upperBound...]
        let trimmed = rest.drop { $0 == " " || $0 == "\t" }
        if trimmed.hasPrefix("uniform") {
            guard let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")"),
                  let ux = rest[rest.index(after: open)..<close].split(separator: " ").first.flatMap({ Double($0) })
            else { throw fail("U: uniform value unreadable.") }
            return Array(repeating: ux, count: expected)
        }
        guard let listOpen = rest.firstIndex(of: "(") else { throw fail("U: vector list missing.") }
        var values: [Double] = []
        values.reserveCapacity(expected)
        var index = rest.index(after: listOpen)
        while values.count < expected, let open = rest[index...].firstIndex(of: "("),
              let close = rest[open...].firstIndex(of: ")") {
            guard let ux = rest[rest.index(after: open)..<close].split(separator: " ").first.flatMap({ Double($0) })
            else { throw fail("U: vector unreadable.") }
            values.append(ux)
            index = rest.index(after: close)
        }
        guard values.count == expected else {
            throw fail("U: \(values.count) cells read, \(expected) expected (Zellzahl seit Case-Erstellung geändert?).")
        }
        return values
    }
}

enum CouetteChannelCase {
    /// Settings snapshot stored next to the case; results are evaluated with it,
    /// not with values edited after case creation.
    static let settingsFileName = "kernfield-channel.json"

    static func storedSettings(at caseURL: URL) -> CouetteChannelSettings? {
        guard let data = try? Data(contentsOf: caseURL.appendingPathComponent(settingsFileName)) else { return nil }
        return try? JSONDecoder().decode(CouetteChannelSettings.self, from: data)
    }

    static func hasMesh(at caseURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("constant/polyMesh/owner").path)
    }

    static func create(in parent: URL, name: String, settings s: CouetteChannelSettings) throws -> URL {
        if let message = s.validationMessage {
            throw NSError(domain: "CouetteChannelCase", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
        let folder = try CaseDirectoryAllocator.create(in: parent, name: name)
        let fm = FileManager.default
        for subfolder in ["0", "constant", "system"] {
            try fm.createDirectory(at: folder.appendingPathComponent(subfolder), withIntermediateDirectories: true)
        }
        func write(_ path: String, _ contents: String) throws {
            try contents.write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        func n(_ value: Double) -> String { String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value) }
        func header(_ object: String, _ fileClass: String = "dictionary") -> String {
            "FoamFile { version 2.0; format ascii; class \(fileClass); object \(object); }\n"
        }
        let lx = n(s.lengthMillimetres), hy = n(s.heightMillimetres), dz = n(s.depthMillimetres)
        try write(".kernfield-blockmesh-only", "Couette-Poiseuille 2D channel\n")
        try write("system/blockMeshDict", """
        \(header("blockMeshDict"))convertToMeters 0.001;
        vertices
        (
            (0 0 0) (\(lx) 0 0) (\(lx) \(hy) 0) (0 \(hy) 0)
            (0 0 \(dz)) (\(lx) 0 \(dz)) (\(lx) \(hy) \(dz)) (0 \(hy) \(dz))
        );
        blocks (hex (0 1 2 3 4 5 6 7) (\(s.cellsX) \(s.cellsY) 1) simpleGrading (1 1 1));
        edges ();
        boundary
        (
            inlet { type patch; faces ((0 4 7 3)); }
            outlet { type patch; faces ((1 2 6 5)); }
            lowerWall { type wall; faces ((0 1 5 4)); }
            upperWall { type wall; faces ((3 7 6 2)); }
            frontAndBack { type empty; faces ((0 3 2 1) (4 5 6 7)); }
        );
        mergePatchPairs ();
        """)
        let pressureHead = n(s.pressureDropPascal / s.density)
        try write("0/U", """
        \(header("U", "volVectorField"))dimensions [0 1 -1 0 0 0 0];
        internalField uniform (0 0 0);
        boundaryField
        {
            inlet { type pressureInletOutletVelocity; value uniform (0 0 0); }
            outlet { type pressureInletOutletVelocity; value uniform (0 0 0); }
            lowerWall { type fixedValue; value uniform (\(n(s.lowerWallSpeed)) 0 0); }
            upperWall { type fixedValue; value uniform (\(n(s.wallSpeed)) 0 0); }
            frontAndBack { type empty; }
        }
        """)
        try write("0/p", """
        \(header("p", "volScalarField"))dimensions [0 2 -2 0 0 0 0];
        internalField uniform 0;
        boundaryField
        {
            inlet { type fixedValue; value uniform \(pressureHead); }
            outlet { type fixedValue; value uniform 0; }
            lowerWall { type zeroGradient; }
            upperWall { type zeroGradient; }
            frontAndBack { type empty; }
        }
        """)
        // OpenFOAM.org ≥ 10 (Kernfield's openfoam13 toolchain) reads physicalProperties;
        // ESI/older releases read transportProperties. Both carry the same ν.
        try write("constant/physicalProperties", """
        \(header("physicalProperties"))viscosityModel constant;
        nu [0 2 -1 0 0 0 0] \(n(s.kinematicViscosity));
        """)
        try write("constant/transportProperties", """
        \(header("transportProperties"))transportModel Newtonian;
        nu [0 2 -1 0 0 0 0] \(n(s.kinematicViscosity));
        """)
        try write("system/controlDict", """
        \(header("controlDict"))application icoFoam;
        startFrom startTime;
        startTime 0;
        stopAt endTime;
        endTime \(n(s.endTime));
        deltaT \(n(s.timeStep));
        writeControl runTime;
        writeInterval \(n(s.endTime / 10));
        purgeWrite 0;
        writeFormat ascii;
        writePrecision 8;
        runTimeModifiable yes;
        """)
        try write("system/fvSchemes", """
        \(header("fvSchemes"))ddtSchemes { default Euler; }
        gradSchemes { default Gauss linear; }
        divSchemes { default none; div(phi,U) Gauss linear; }
        laplacianSchemes { default Gauss linear corrected; }
        interpolationSchemes { default linear; }
        snGradSchemes { default corrected; }
        """)
        try write("system/fvSolution", """
        \(header("fvSolution"))solvers
        {
            p { solver PCG; preconditioner DIC; tolerance 1e-7; relTol 0.01; }
            pFinal { $p; relTol 0; }
            U { solver smoothSolver; smoother symGaussSeidel; tolerance 1e-8; relTol 0.01; }
            UFinal { $U; relTol 0; }
        }
        PISO { nCorrectors 2; nNonOrthogonalCorrectors 0; }
        """)
        try write("Allrun", "#!/bin/sh\nset -eu\ncd \"$(dirname \"$0\")\"\nblockMesh > log.blockMesh 2>&1\ncheckMesh > log.checkMesh 2>&1\nicoFoam > log.icoFoam 2>&1\n")
        try write("README.txt", """
        2D Couette-Poiseuille channel. X: length, Y: height, Z: one empty cell.
        Run in an OpenFOAM environment: sh Allrun
        Inlet/outlet pressure is kinematic p/rho; prescribed difference: \(n(s.pressureDropPascal)) Pa.
        rho = \(n(s.density)) kg/m3; nu = \(n(s.kinematicViscosity)) m2/s.
        Compare Ux at cell centres y/h = (j+0.5)/\(s.cellsY) with
        Ux = U_lower*(1-y/h) + U_upper*y/h + DeltaP*h^2/(2*mu*L)*(y/h)*(1-y/h).
        The one-cell direction must be Z, perpendicular to the 2D flow plane.
        """)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(s).write(to: folder.appendingPathComponent(settingsFileName), options: .atomic)
        try write("\(folder.lastPathComponent).foam", "")
        return folder
    }
}
