//
//  CFDFlowZones.swift
//  Kernfield - Open Engineering Workbench
//
//  Cell zones inside the wind tunnel: porous boxes (radiators, filters,
//  screens) and the rotating reference frame (MRF) around bladed rotors.
//  Each zone is a closed STL that snappyHexMesh turns into a cellZone.
//

import Foundation
import simd

/// A radiator or filter as a porous box. Its resistance comes from one
/// measured point (pressure drop at a face velocity):
/// Δp/t = μ·d·v + ½·ρ·f·v² (Darcy–Forchheimer).
struct CFDPorousZone: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name = L("Radiator")
    /// Box in geometry coordinates (mm).
    var minX = 0.0, minY = 0.0, minZ = 0.0
    var maxX = 40.0, maxY = 200.0, maxZ = 200.0
    /// Direction the air passes through the core.
    var throughAxis: CFDFlowDirection = .plusX
    var pressureDropPa = 200.0
    var referenceVelocity = 8.0
    /// Share of the drop that grows linearly with speed (0…1), the rest is quadratic.
    var linearShare = 0.3
    /// Fins and tubes: 100× resistance across the core.
    var blocksCrossFlow = true
    /// Heat transfer effectiveness ε of the core (0…1).
    var effectiveness = 0.6
    var coolantTemperatureCelsius = 80.0

    init() {}

    var minimum: SIMD3<Double> { SIMD3(minX, minY, minZ) }
    var maximum: SIMD3<Double> { SIMD3(maxX, maxY, maxZ) }
    var thicknessMetres: Double { (maximum - minimum)[throughAxis.axis] / 1000 }
    var faceAreaSquareMetres: Double {
        let size = (maximum - minimum) / 1000
        return size.x * size.y * size.z / size[throughAxis.axis]
    }

    /// (d [1/m²], f [1/m]) along the core.
    func resistance(density: Double, dynamicViscosity: Double) -> (darcy: Double, forchheimer: Double) {
        let gradient = pressureDropPa / thicknessMetres
        return (linearShare * gradient / (dynamicViscosity * referenceVelocity),
                (1 - linearShare) * gradient * 2 / (density * referenceVelocity * referenceVelocity))
    }

    var validationMessage: String? {
        guard [minX, minY, minZ, maxX, maxY, maxZ].allSatisfy(\.isFinite), maxX > minX, maxY > minY, maxZ > minZ else {
            return L("\(name): the box needs a positive size in every direction.")
        }
        guard pressureDropPa.isFinite, pressureDropPa > 0, referenceVelocity.isFinite, referenceVelocity > 0 else {
            return L("\(name): pressure drop and face velocity must be greater than zero.")
        }
        guard (0...1).contains(linearShare), (0...1).contains(effectiveness) else {
            return L("\(name): linear share and effectiveness lie between 0 and 1.")
        }
        return nil
    }
}

/// Zones as written into a case (`kernfield-zones.json`), for reading results.
struct CFDZoneCaseRecord: Codable, Equatable, Sendable {
    static let fileName = "kernfield-zones.json"

    struct Porous: Codable, Equatable, Sendable {
        var zone: CFDPorousZone
        var cellZone: String
        /// Direction through the core when the body was turned in the tunnel.
        var axis: SIMD3<Double>?
    }

    var porous: [Porous]
    var density: Double
    var airTemperatureCelsius: Double

    static func load(casePath: String) -> CFDZoneCaseRecord? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(fileName)
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(CFDZoneCaseRecord.self, from: $0) }
    }
}

/// Air through one porous zone and the heat it can carry.
struct CFDPorousZoneResult: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// Mean velocity through the core (m/s), positive along `throughAxis`.
    var velocity: Double
    /// m³/s through the core face.
    var volumeFlow: Double
    /// W at the given effectiveness and coolant temperature.
    var heatRejection: Double

    static let specificHeatAir = 1005.0

    static func functionName(cellZone: String) -> String { "coreFlow_\(cellZone)" }

    static func readAll(casePath: String) -> [CFDPorousZoneResult] {
        guard let record = CFDZoneCaseRecord.load(casePath: casePath) else { return [] }
        return record.porous.compactMap { entry in
            let root = URL(fileURLWithPath: casePath).appendingPathComponent("postProcessing/\(functionName(cellZone: entry.cellZone))")
            let folders = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
                .sorted { (Double($0.lastPathComponent) ?? 0) < (Double($1.lastPathComponent) ?? 0) }
            guard let text = folders.last.flatMap({ try? String(contentsOf: $0.appendingPathComponent("volFieldValue.dat"), encoding: .utf8) }),
                  let mean = CFDShaftTorqueResult.parse(text).last?.moment else { return nil }
            return evaluate(entry.zone, cellZone: entry.cellZone, axis: entry.axis, meanVelocity: mean, density: record.density, airTemperatureCelsius: record.airTemperatureCelsius)
        }
    }

    /// Q = ε·ṁ·c_p·(T_coolant − T_air), air as the weaker heat-capacity stream.
    static func evaluate(_ zone: CFDPorousZone, cellZone: String, axis moved: SIMD3<Double>? = nil, meanVelocity: SIMD3<Double>, density: Double, airTemperatureCelsius: Double) -> CFDPorousZoneResult {
        let axis = zone.throughAxis.unitVector
        let velocity = simd_dot(meanVelocity, moved ?? SIMD3(axis.0, axis.1, axis.2))
        let flow = velocity * zone.faceAreaSquareMetres
        let heat = zone.effectiveness * density * abs(flow) * specificHeatAir * (zone.coolantTemperatureCelsius - airTemperatureCelsius)
        return CFDPorousZoneResult(id: cellZone, name: zone.name, velocity: velocity, volumeFlow: flow, heatRejection: heat)
    }
}

/// Closed zone surfaces and the dictionary snippets that use them.
enum CFDZoneWriter {
    static func number(_ value: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(value) }
    static func vector(_ v: SIMD3<Double>) -> String { "(\(number(v.x)) \(number(v.y)) \(number(v.z)))" }

    static func vector(_ direction: CFDFlowDirection) -> SIMD3<Double> { let v = direction.unitVector; return SIMD3(v.0, v.1, v.2) }

    static func cellZone(porousIndex index: Int) -> String { "porous\(index + 1)" }
    /// `vehicle_rotor1` → `mrf_rotor1`.
    static func cellZone(rotorPatch patch: String) -> String { "mrf_" + CFDRotationCaseRecord.solidName(forPatch: patch) }

    /// Margin around the rotor (mm): the interface must not cut blade tips.
    static func mrfMargin(part: CFDRotatingPart, cellSize: Double) -> Double {
        max(0.05 * part.radiusMillimetres, cellSize / 4)
    }

    static func boxTriangles(min a: SIMD3<Double>, max b: SIMD3<Double>) -> [STLIntegrity.Triangle] {
        let c = [a, SIMD3(b.x, a.y, a.z), SIMD3(b.x, b.y, a.z), SIMD3(a.x, b.y, a.z),
                 SIMD3(a.x, a.y, b.z), SIMD3(b.x, a.y, b.z), b, SIMD3(a.x, b.y, b.z)]
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        return quads.flatMap { q in [(c[q[0]], c[q[1]], c[q[2]]), (c[q[0]], c[q[2]], c[q[3]])] }
    }

    static func cylinderTriangles(centre: SIMD3<Double>, axis: SIMD3<Double>, radius: Double, length: Double, segments: Int = 96) -> [STLIntegrity.Triangle] {
        let helper = abs(axis.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        let u = simd_normalize(simd_cross(axis, helper)), v = simd_cross(axis, u)
        let low = centre - axis * length / 2, high = centre + axis * length / 2
        let ring = (0..<segments).map { i -> SIMD3<Double> in
            let angle = 2 * .pi * Double(i) / Double(segments)
            return (u * cos(angle) + v * sin(angle)) * radius
        }
        var triangles: [STLIntegrity.Triangle] = []
        for i in 0..<segments {
            let a = ring[i], b = ring[(i + 1) % segments]
            triangles.append((low, low + b, low + a))
            triangles.append((high, high + a, high + b))
            triangles.append((low + a, low + b, high + b))
            triangles.append((low + a, high + b, high + a))
        }
        return triangles
    }

    /// (cell zone name, closed surface in mm) of every zone of a case.
    static func surfaces(settings: SimulationSettings, boundingBox: STLBoundingBox?) -> [(name: String, triangles: [STLIntegrity.Triangle])] {
        let porous = settings.porousZones.enumerated().map { index, zone -> (String, [STLIntegrity.Triangle]) in
            let box = boxTriangles(min: zone.minimum, max: zone.maximum)
            return (cellZone(porousIndex: index), settings.pose.flatMap { pose in pose.centre.map { pose.apply(to: box, centre: $0) } } ?? box)
        }
        let rotors = CFDRotationCaseRecord(settings: settings, body: boundingBox).entries.filter { $0.part.usesRotatingZone }.map { entry in
            let margin = mrfMargin(part: entry.part, cellSize: settings.cellSize)
            return (cellZone(rotorPatch: entry.patch),
                    cylinderTriangles(centre: entry.origin, axis: entry.axisVector,
                                      radius: entry.part.radiusMillimetres + margin, length: entry.part.lengthMillimetres + 2 * margin))
        }
        return porous + rotors
    }

    static func names(settings: SimulationSettings) -> [String] {
        surfaces(settings: settings, boundingBox: nil).map(\.name)
    }

    static func write(settings: SimulationSettings, boundingBox: STLBoundingBox?, caseURL: URL) throws {
        for surface in surfaces(settings: settings, boundingBox: boundingBox) {
            try STLIntegrity.writeASCII(solids: [(surface.name, surface.triangles)],
                                        to: caseURL.appendingPathComponent("constant/triSurface/\(surface.name).stl"))
        }
        if !settings.porousZones.isEmpty {
            try porosityText(settings: settings).write(to: caseURL.appendingPathComponent("constant/fvModels"), atomically: true, encoding: .utf8)
            let record = CFDZoneCaseRecord(porous: settings.porousZones.enumerated().map { .init(zone: $1, cellZone: cellZone(porousIndex: $0), axis: settings.pose?.turn(vector($1.throughAxis))) },
                                           density: settings.fluidDensity, airTemperatureCelsius: settings.temperatureCelsius)
            try JSONEncoder().encode(record).write(to: caseURL.appendingPathComponent(CFDZoneCaseRecord.fileName), options: .atomic)
        }
        if let text = mrfText(settings: settings, boundingBox: boundingBox) {
            try text.write(to: caseURL.appendingPathComponent("constant/MRFProperties"), atomically: true, encoding: .utf8)
        }
    }

    static func geometryText(settings: SimulationSettings) -> String {
        names(settings: settings).map { name in
            """

                \(name)
                {
                    type triSurfaceMesh;
                    file "\(name).stl";
                    scale 0.001;
                }
            """
        }.joined()
    }

    static func refinementText(settings: SimulationSettings) -> String {
        names(settings: settings).map { name in
            """

                    \(name)
                    {
                        level (3 3);
                        faceZone \(name);
                        cellZone \(name);
                        mode inside;
                    }
            """
        }.joined()
    }

    static func porosityText(settings: SimulationSettings) -> String {
        let zones = settings.porousZones.enumerated().map { index, zone -> String in
            let (d, f) = zone.resistance(density: settings.fluidDensity, dynamicViscosity: settings.dynamicViscosity)
            // Explicit values: OpenFOAM's negative multipliers cannot act on a zero coefficient.
            // OpenFOAM damps every direction with the sum of the three resistances:
            // with 1000× the flow through the core needs thousands of iterations.
            let factor = zone.blocksCrossFlow ? 100.0 : 1
            func diagonal(_ value: Double) -> String {
                vector(SIMD3((0..<3).map { $0 == zone.throughAxis.axis ? value : value * factor }))
            }
            return """

            \(cellZone(porousIndex: index))
            {
                type            porosityForce;

                porosityForceCoeffs
                {
                    cellZone        \(cellZone(porousIndex: index));
                    type            DarcyForchheimer;
                    d               \(diagonal(d));
                    f               \(diagonal(f));
                    coordinateSystem
                    {
                        type    cartesian;
                        origin  (0 0 0);
                        coordinateRotation
                        {
                            type    axesRotation;
                            e1      \(vector(settings.pose?.turn(SIMD3(1, 0, 0)) ?? SIMD3(1, 0, 0)));
                            e3      \(vector(settings.pose?.turn(SIMD3(0, 0, 1)) ?? SIMD3(0, 0, 1)));
                        }
                    }
                }
            }

            """
        }
        return header("fvModels") + zones.joined()
    }

    static func mrfText(settings: SimulationSettings, boundingBox: STLBoundingBox?) -> String? {
        let entries = CFDRotationCaseRecord(settings: settings, body: boundingBox).entries.filter { $0.part.usesRotatingZone }
        guard !entries.isEmpty else { return nil }
        return header("MRFProperties") + entries.map { entry in
            let name = cellZone(rotorPatch: entry.patch)
            return """

            \(name)
            {
                cellZone    \(name);
                origin      \(vector(entry.origin / 1000));
                axis        \(vector(entry.axisVector));
                omega       \(number(entry.part.omega));
            }

            """
        }.joined()
    }

    static func functionsText(settings: SimulationSettings) -> String {
        settings.porousZones.indices.map { index in
            let zone = cellZone(porousIndex: index)
            return """

                \(CFDPorousZoneResult.functionName(cellZone: zone))
                {
                    type            volFieldValue;
                    libs            ("libfieldFunctionObjects.so");
                    log             false;
                    writeControl    timeStep;
                    writeInterval   10;
                    writeFields     false;
                    cellZone        \(zone);
                    operation       volAverage;
                    fields          (U);
                }
            """
        }.joined()
    }

    private static func header(_ object: String) -> String {
        """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       dictionary;
            location    "constant";
            object      \(object);
        }

        """
    }
}
