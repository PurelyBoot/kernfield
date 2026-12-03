//
//  OpenFOAMMidplanePipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Side-view midplane through the body centre, cut by OpenFOAM itself
/// (`surfaces` / cutPlane, cellPoint-interpolated p and U at the latest time).
///
/// The cut follows the real cells: the body is a hole exactly where the mesh
/// has no fluid, and the colours come from the solver fields, not from a
/// nearest-point raster. It replaces the Mac-side raster of
/// `OpenFOAMStreamlinesPipeline.buildMidplaneContour`, which stays as fallback.
enum OpenFOAMMidplanePipeline {
    static let functionName = "kernfieldMidplaneCut"
    static let dictPath = "system/kernfieldMidplaneDict"
    static let outputDirectory = "postProcessing/kernfieldMidplaneView"
    static let fileName = "midplane.vtk"
    static let logFileName = "log.kernfieldMidplane"

    /// Cut plane through `centre` (metres), normal to the span axis.
    static func functionsDictText(centre: SIMD3<Double>, axes: CFDPressureSection.Axes) -> String {
        func number(_ value: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(value) }
        var normal = SIMD3<Double>(repeating: 0)
        normal[axes.span] = 1
        return "FoamFile { version 2.0; format ascii; class dictionary; object kernfieldMidplaneDict; } "
            + "\(functionName) { type surfaces; libs (\"libsampling.so\"); surfaceFormat vtk; interpolationScheme cellPoint; fields (p U); "
            + "surfaces { midplane { type cutPlane; planeType pointAndNormal; "
            + "point (\(number(centre.x)) \(number(centre.y)) \(number(centre.z))); "
            + "normal (\(number(normal.x)) \(number(normal.y)) \(number(normal.z))); interpolate true; } } }"
    }

    static func remoteCommand(bootstrap: String, remoteCase: String, centre: SIMD3<Double>, axes: CFDPressureSection.Axes) -> String {
        let log = logFileName
        return """
        \(bootstrap); \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        rm -rf \(outputDirectory) postProcessing/\(functionName); mkdir -p \(outputDirectory); \
        printf '%s\\n' \(ShellQuoting.quote(functionsDictText(centre: centre, axes: axes))) >\(dictPath); \
        foamPostProcess -latestTime -dict \(dictPath) >\(log) 2>&1; \
        status=$?; \
        f=$(find postProcessing/\(functionName) -name 'midplane.vtk' 2>/dev/null | sort -V | tail -n 1); \
        [ -n "$f" ] && mv "$f" \(outputDirectory)/\(fileName); \
        rm -rf postProcessing/\(functionName); \
        echo "__KERNFIELD_EXIT__${status}"; tail -n 20 \(log) 2>/dev/null || true; exit $status
        """
    }

    static func outputURL(casePath: String) -> URL {
        URL(fileURLWithPath: casePath).appendingPathComponent(outputDirectory).appendingPathComponent(fileName)
    }

    /// Total-pressure coefficient on the cut, cropped to a window around the
    /// body (same framing as before: ±55 % of the length along the flow,
    /// ±35 % of the height). nil when the cut holds no usable polygons.
    static func contour(
        from poly: VTKPolyData,
        body: (min: SIMD3<Double>, max: SIMD3<Double>),
        axes: CFDPressureSection.Axes,
        inletVelocity: Double
    ) -> ResultsMeshData? {
        guard !poly.polygons.isEmpty, let pressure = poly.pointScalars["p"], pressure.count == poly.points.count else { return nil }
        let speed = poly.pointScalars["U"].flatMap { $0.count == poly.points.count ? $0 : nil }
        let size = body.max - body.min
        var low = body.min, high = body.max
        low[axes.flow] -= 0.55 * size[axes.flow]; high[axes.flow] += 0.55 * size[axes.flow]
        low[axes.vertical] -= 0.35 * size[axes.vertical]; high[axes.vertical] += 0.35 * size[axes.vertical]
        func inside(_ p: SIMD3<Float>) -> Bool {
            for axis in [axes.flow, axes.vertical] where Double(p[axis]) < low[axis] || Double(p[axis]) > high[axis] {
                return false
            }
            return true
        }

        var remap = [Int32](repeating: -1, count: poly.points.count)
        var vertices: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var indices: [UInt32] = []
        func vertex(_ index: UInt32) -> UInt32 {
            let i = Int(index)
            if remap[i] < 0 {
                remap[i] = Int32(vertices.count)
                vertices.append(poly.points[i])
                scalars.append(CFDPressureCoefficient.totalPressureCoefficient(
                    kinematicPressure: pressure[i], speed: speed?[i] ?? 0, inletVelocity: inletVelocity))
            }
            return UInt32(remap[i])
        }
        for polygon in poly.polygons where polygon.count >= 3 && polygon.allSatisfy({ Int($0) < poly.points.count }) {
            var centre = SIMD3<Float>(repeating: 0)
            for index in polygon { centre += poly.points[Int(index)] }
            guard inside(centre / Float(polygon.count)) else { continue }
            let first = vertex(polygon[0])
            for k in 1..<(polygon.count - 1) {
                indices += [first, vertex(polygon[k]), vertex(polygon[k + 1])]
            }
        }
        let finite = scalars.filter(\.isFinite)
        guard !indices.isEmpty, let lowest = finite.min(), let highest = finite.max() else { return nil }
        let half = CFDPressureCoefficient.divergingHalfRange(min: lowest, max: highest)
        return ResultsMeshData(
            vertices: vertices,
            displacements: nil,
            scalars: scalars.map { $0.isFinite ? $0 : 0 },
            indices: indices,
            scalarLabel: "Cpt",
            scalarUnit: "—",
            minScalar: -half,
            maxScalar: half,
            colormapStyle: .diverging,
            streamlines: nil,
            claySurface: false
        )
    }

    /// Body bounds in metres from the snappy STL (mm).
    static func bodyBoundsMetres(casePath: String) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        let folder = URL(fileURLWithPath: casePath).appendingPathComponent("constant/triSurface", isDirectory: true)
        guard let stl = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension.lowercased() == "stl" }),
              let box = try? STLAnalyzer().analyzeSTL(at: stl.path) else { return nil }
        return (SIMD3(box.minX, box.minY, box.minZ) / 1000, SIMD3(box.maxX, box.maxY, box.maxZ) / 1000)
    }
}
