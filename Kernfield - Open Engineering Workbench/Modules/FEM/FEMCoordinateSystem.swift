//
//  FEMCoordinateSystem.swift
//  Kernfield - Open Engineering Workbench
//
//  Local coordinate systems for FEM loads and moments. Values live in model
//  coordinates (STL, mm); the CalculiX writer converts every local component to
//  global nodal forces, so the deck needs no *TRANSFORM and cannot conflict
//  with supports or other loads on shared nodes.
//

import Foundation
import simd

enum FEMCoordinateSystemKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case cartesian
    case cylindrical

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cartesian: return L("Cartesian")
        case .cylindrical: return L("Cylindrical")
        }
    }

    /// Names of the three local directions.
    var axisNames: [String] {
        switch self {
        case .cartesian: return ["x′", "y′", "z′"]
        case .cylindrical: return ["r", "θ", "z"]
        }
    }
}

struct FEMCoordinateSystem: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var kind: FEMCoordinateSystemKind
    /// Origin in model coordinates [mm]. For a cylindrical system: a point on the axis.
    var originX: Double
    var originY: Double
    var originZ: Double
    /// Local z axis (cylinder axis) in model coordinates.
    var axisX: Double
    var axisY: Double
    var axisZ: Double
    /// Hint for the local x axis (θ = 0); projected perpendicular to the axis.
    var referenceX: Double
    var referenceY: Double
    var referenceZ: Double
    /// Radius of the face the system was fitted to [mm], for display only.
    var fittedRadiusMillimetres: Double?

    init(
        id: UUID = UUID(),
        name: String = L("Coordinate system"),
        kind: FEMCoordinateSystemKind = .cartesian,
        origin: SIMD3<Double> = .zero,
        axis: SIMD3<Double> = SIMD3(0, 0, 1),
        reference: SIMD3<Double> = SIMD3(1, 0, 0),
        fittedRadiusMillimetres: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        originX = origin.x; originY = origin.y; originZ = origin.z
        axisX = axis.x; axisY = axis.y; axisZ = axis.z
        referenceX = reference.x; referenceY = reference.y; referenceZ = reference.z
        self.fittedRadiusMillimetres = fittedRadiusMillimetres
    }

    var origin: SIMD3<Double> { SIMD3(originX, originY, originZ) }

    /// Orthonormal right-handed basis (x′, y′, z′) in model coordinates.
    var basis: (x: SIMD3<Double>, y: SIMD3<Double>, z: SIMD3<Double>) {
        var z = SIMD3(axisX, axisY, axisZ)
        z = simd_length(z) > 1e-12 ? simd_normalize(z) : SIMD3(0, 0, 1)
        var x = SIMD3(referenceX, referenceY, referenceZ)
        x -= simd_dot(x, z) * z
        if simd_length(x) < 1e-9 {
            // Reference parallel to the axis: take the world axis least aligned with z.
            let candidates: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
            let seed = candidates.min { abs(simd_dot($0, z)) < abs(simd_dot($1, z)) }!
            x = seed - simd_dot(seed, z) * z
        }
        x = simd_normalize(x)
        return (x, simd_cross(z, x), z)
    }

    /// Local unit directions at a model point [mm]: (x′, y′, z′) for a Cartesian
    /// system, (e_r, e_θ, e_z) for a cylindrical one. On the axis itself the
    /// radial direction is undefined; the Cartesian basis is used there.
    func directions(at point: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let b = basis
        guard kind == .cylindrical else { return (b.x, b.y, b.z) }
        var radial = point - origin
        radial -= simd_dot(radial, b.z) * b.z
        guard simd_length(radial) > 1e-9 else { return (b.x, b.y, b.z) }
        radial = simd_normalize(radial)
        return (radial, simd_cross(b.z, radial), b.z)
    }

    /// Global vector of local components at a model point [mm].
    func globalVector(_ local: SIMD3<Double>, at point: SIMD3<Double>) -> SIMD3<Double> {
        let d = directions(at: point)
        return local.x * d.0 + local.y * d.1 + local.z * d.2
    }

    var summary: String {
        let z = basis.z
        let radius = fittedRadiusMillimetres.map { String(format: L(" · r = %.3g mm"), $0) } ?? ""
        return String(format: L("%@ · origin (%.3g, %.3g, %.3g) mm · axis (%.3f, %.3f, %.3f)"),
                      kind.title, originX, originY, originZ, z.x, z.y, z.z) + radius
    }

    /// A system aligned with a picked face: cylindrical around the fitted axis
    /// of a cylinder face, otherwise Cartesian with z′ along the face normal.
    static func fitted(to region: FEMFaceRegion, mesh: STLMesh, name: String) -> FEMCoordinateSystem {
        if let cylinder = FEMCylinderFit.fit(mesh: mesh, triangleIndices: region.triangleIndices), cylinder.isCylinder {
            let reference = SIMD3(region.centroidX, region.centroidY, region.centroidZ) - cylinder.point
            return FEMCoordinateSystem(name: name, kind: .cylindrical, origin: cylinder.point, axis: cylinder.axis,
                                       reference: reference, fittedRadiusMillimetres: cylinder.radius)
        }
        let normal = SIMD3(region.normalX, region.normalY, region.normalZ)
        return FEMCoordinateSystem(name: name, kind: .cartesian,
                                   origin: SIMD3(region.centroidX, region.centroidY, region.centroidZ),
                                   axis: simd_length(normal) > 1e-9 ? normal : SIMD3(0, 0, 1))
    }
}

/// An axis line picked on the part: the fitted axis of a cylinder face, or
/// the normal through the centroid of any other face.
struct FEMPickedAxis: Equatable, Sendable {
    /// Unit direction.
    var direction: SIMD3<Double>
    /// Point on the axis, level with the face centroid [mm].
    var point: SIMD3<Double>
    /// Radius of the cylinder face, nil for a face normal.
    var radiusMillimetres: Double?

    static func fitted(to region: FEMFaceRegion, mesh: STLMesh) -> FEMPickedAxis? {
        let centroid = SIMD3(region.centroidX, region.centroidY, region.centroidZ)
        if let cylinder = FEMCylinderFit.fit(mesh: mesh, triangleIndices: region.triangleIndices), cylinder.isCylinder {
            let point = cylinder.point + simd_dot(centroid - cylinder.point, cylinder.axis) * cylinder.axis
            return FEMPickedAxis(direction: cylinder.axis, point: point, radiusMillimetres: cylinder.radius)
        }
        let normal = SIMD3(region.normalX, region.normalY, region.normalZ)
        guard simd_length(normal) > 1e-9 else { return nil }
        return FEMPickedAxis(direction: simd_normalize(normal), point: centroid, radiusMillimetres: nil)
    }
}

/// Least-squares cylinder through a triangulated face. Every normal of a
/// cylinder is perpendicular to its axis, so the axis is the eigenvector of
/// Σ A·n·nᵀ with the smallest eigenvalue; each normal line through its
/// triangle centroid passes the axis, which fixes the axis point.
struct FEMCylinderFit: Equatable, Sendable {
    /// Unit axis direction.
    var axis: SIMD3<Double>
    /// Point on the axis, at the face's area centroid along the axis [mm].
    var point: SIMD3<Double>
    /// Mean radius of the triangle centroids [mm] (slightly below the CAD
    /// radius by the chordal error of the tessellation).
    var radius: Double
    /// RMS radial deviation relative to the radius.
    var relativeResidual: Double
    /// Normal spread around the axis: 0 for a plane, up to 0.5 for a full cylinder.
    var normalSpread: Double

    var isCylinder: Bool { relativeResidual < 0.03 && normalSpread > 1e-3 && radius.isFinite }

    static func fit(mesh: STLMesh, triangleIndices: [Int]) -> FEMCylinderFit? {
        var triangles: [(area: Double, normal: SIMD3<Double>, centroid: SIMD3<Double>)] = []
        triangles.reserveCapacity(triangleIndices.count)
        for t in triangleIndices where t >= 0 && t < mesh.triangleCount {
            let (a0, b0, c0) = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: t)
            let a = SIMD3(a0.0, a0.1, a0.2), b = SIMD3(b0.0, b0.1, b0.2), c = SIMD3(c0.0, c0.1, c0.2)
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            guard length > 0 else { continue }
            triangles.append((length / 2, cross / length, (a + b + c) / 3))
        }
        guard triangles.count >= 3 else { return nil }
        var tensor = simd_double3x3()
        var total = 0.0
        var centroid = SIMD3<Double>.zero
        for t in triangles {
            tensor += t.area * outer(t.normal, t.normal)
            total += t.area
            centroid += t.area * t.centroid
        }
        guard total > 0 else { return nil }
        tensor = (1 / total) * tensor
        centroid /= total
        let (values, vectors) = symmetricEigen(tensor)
        // Ascending eigenvalues: [0] → axis, [1] → spread of the normals around it.
        let axis = simd_normalize(vectors[0])
        let spread = values[1]

        let projector = matrix_identity_double3x3 - outer(axis, axis)
        var lhs = outer(axis, axis)
        var rhs = outer(axis, axis) * centroid
        for t in triangles {
            var u = projector * t.normal
            guard simd_length(u) > 1e-9 else { continue }
            u = simd_normalize(u)
            let p = projector - outer(u, u)
            lhs += t.area / total * p
            rhs += t.area / total * (p * t.centroid)
        }
        guard abs(lhs.determinant) > 1e-12 else { return nil }
        let point = lhs.inverse * rhs
        var radiusSum = 0.0
        var radii: [(Double, Double)] = []
        for t in triangles {
            let r = simd_length(projector * (t.centroid - point))
            radii.append((t.area, r))
            radiusSum += t.area * r
        }
        let radius = radiusSum / total
        guard radius > 1e-9 else { return nil }
        let variance = radii.reduce(0) { $0 + $1.0 * pow($1.1 - radius, 2) } / total
        return FEMCylinderFit(axis: axis, point: point, radius: radius,
                              relativeResidual: sqrt(variance) / radius, normalSpread: spread)
    }

    /// Share of the full revolution (0…1) covered by the face around this
    /// axis, from the triangle centroids in 5° sectors. STEP cylinders are
    /// usually two half shells, so one picked shell covers about 0.5.
    func angularCoverage(mesh: STLMesh, triangleIndices: [Int]) -> Double {
        let a = simd_normalize(axis)
        let seed: SIMD3<Double> = abs(a.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
        let u = simd_normalize(seed - simd_dot(seed, a) * a)
        let v = simd_cross(a, u)
        let sectors = 72
        var covered = [Bool](repeating: false, count: sectors)
        for t in triangleIndices where t >= 0 && t < mesh.triangleCount {
            let (p0, p1, p2) = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: t)
            let corners = [SIMD3(p0.0, p0.1, p0.2), SIMD3(p1.0, p1.1, p1.2), SIMD3(p2.0, p2.1, p2.2)]
            // Corners and centroid, so coarse triangles spanning a sector still count.
            for q in corners + [(corners[0] + corners[1] + corners[2]) / 3] {
                let r = q - point
                let angle = atan2(simd_dot(r, v), simd_dot(r, u))
                let index = Int(((angle + .pi) / (2 * .pi) * Double(sectors)).rounded(.down))
                covered[min(max(index, 0), sectors - 1)] = true
            }
        }
        return Double(covered.filter { $0 }.count) / Double(sectors)
    }

    private static func outer(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> simd_double3x3 {
        simd_double3x3(columns: (a * b.x, a * b.y, a * b.z))
    }

    /// Jacobi rotations for a symmetric 3×3 matrix; eigenvalues ascending.
    static func symmetricEigen(_ matrix: simd_double3x3) -> ([Double], [SIMD3<Double>]) {
        var a = [[Double]](repeating: [0, 0, 0], count: 3)
        for i in 0..<3 { for j in 0..<3 { a[i][j] = matrix[j][i] } }
        var v: [[Double]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        for _ in 0..<64 {
            var p = 0, q = 1
            for (i, j) in [(0, 2), (1, 2)] where abs(a[i][j]) > abs(a[p][q]) { p = i; q = j }
            guard abs(a[p][q]) > 1e-15 else { break }
            let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
            let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + sqrt(theta * theta + 1))
            let c = 1 / sqrt(t * t + 1), s = t * c
            for k in 0..<3 {
                let akp = a[k][p], akq = a[k][q]
                a[k][p] = c * akp - s * akq
                a[k][q] = s * akp + c * akq
            }
            for k in 0..<3 {
                let apk = a[p][k], aqk = a[q][k]
                a[p][k] = c * apk - s * aqk
                a[q][k] = s * apk + c * aqk
            }
            for k in 0..<3 {
                let vkp = v[k][p], vkq = v[k][q]
                v[k][p] = c * vkp - s * vkq
                v[k][q] = s * vkp + c * vkq
            }
        }
        let order = [0, 1, 2].sorted { a[$0][$0] < a[$1][$1] }
        return (order.map { a[$0][$0] }, order.map { SIMD3(v[0][$0], v[1][$0], v[2][$0]) })
    }
}
