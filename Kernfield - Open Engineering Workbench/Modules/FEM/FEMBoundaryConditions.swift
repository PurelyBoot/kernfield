//
//  FEMBoundaryConditions.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Patch of STL triangles treated as one CAD-like face (clustered by normal).
struct FEMFaceRegion: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// Exact source face when picked on a STEP B-rep. Triangle indices are only
    /// the current preview's projection of this face.
    var cadFaceReference: CADFaceReference?
    /// Triangle indices into the source STL (`indices.count / 3`).
    var triangleIndices: [Int]
    /// Unit normal in STL model space (typically mm).
    var normalX: Double
    var normalY: Double
    var normalZ: Double
    /// Centroid in STL model space (mm).
    var centroidX: Double
    var centroidY: Double
    var centroidZ: Double
    /// Approximate surface area in STL units² (mm²).
    var area: Double
    /// All CAD faces of a multi-face (Shift) selection; nil for a single face.
    var cadFaceReferences: [CADFaceReference]? = nil
    /// |Σ n·A| / Σ A of the picked triangles: 1 for a plane, near 0 for a
    /// closed cylinder. Nil on regions stored before this was recorded.
    var normalCoherence: Double? = nil

    /// Curved faces (cylinders, fillets) must keep all their nodes; the
    /// "outer skin along the normal" filter of planar voxel picks would cut
    /// them in half because their mean normal is meaningless.
    var isCurved: Bool { (normalCoherence ?? 1) < 0.95 }

    /// Number of CAD faces this region stands for (0 for a triangle cluster).
    var cadFaceCount: Int { cadFaceReferences?.count ?? (cadFaceReference == nil ? 0 : 1) }

    init(
        id: UUID = UUID(),
        cadFaceReference: CADFaceReference? = nil,
        triangleIndices: [Int],
        normalX: Double,
        normalY: Double,
        normalZ: Double,
        centroidX: Double,
        centroidY: Double,
        centroidZ: Double,
        area: Double
    ) {
        self.id = id
        self.cadFaceReference = cadFaceReference
        self.triangleIndices = triangleIndices
        self.normalX = normalX
        self.normalY = normalY
        self.normalZ = normalZ
        self.centroidX = centroidX
        self.centroidY = centroidY
        self.centroidZ = centroidZ
        self.area = area
    }

    var normal: (Double, Double, Double) { (normalX, normalY, normalZ) }
    var centroid: (Double, Double, Double) { (centroidX, centroidY, centroidZ) }

    var summaryLine: String {
        let base = String(
            format: L("%d tris · n=(%.2f, %.2f, %.2f) · A≈%.1f mm²"),
            triangleIndices.count,
            normalX, normalY, normalZ,
            area
        )
        switch cadFaceCount {
        case 0: return base
        case 1: return L("CAD face") + " · " + base
        default: return String(format: L("%d CAD faces"), cadFaceCount) + " · " + base
        }
    }
}

enum FEMLoadDirection: String, CaseIterable, Identifiable, Codable, Sendable {
    case normalOutward
    case normalInward
    case plusX
    case minusX
    case plusY
    case minusY
    case plusZ
    case minusZ
    /// Components in a local coordinate system (`FEMSurfaceLoad.localComponents`).
    case localSystem
    /// Free direction in the axes of the part, entered as Fx, Fy, Fz
    /// (`FEMSurfaceLoad.worldDirection`).
    case components
    /// Angle to the face and direction within it (`FEMSurfaceLoad.faceAngle`).
    case faceAngle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .normalOutward: return L("Along normal (outward)")
        case .normalInward: return L("Along normal (inward / pressure)")
        case .plusX: return L("+X (world)")
        case .minusX: return L("−X (world)")
        case .plusY: return L("+Y (world)")
        case .minusY: return L("−Y (world)")
        case .plusZ: return L("+Z (world)")
        case .minusZ: return L("−Z (world)")
        case .localSystem: return L("In local coordinate system")
        case .components: return L("Three components (x, y, z)")
        case .faceAngle: return L("At an angle to the face")
        }
    }

    func unitVector(faceNormal: (Double, Double, Double)) -> (Double, Double, Double) {
        switch self {
        case .normalOutward: return normalize(faceNormal)
        case .normalInward:
            let n = normalize(faceNormal)
            return (-n.0, -n.1, -n.2)
        case .plusX: return (1, 0, 0)
        case .minusX: return (-1, 0, 0)
        case .plusY: return (0, 1, 0)
        case .minusY: return (0, -1, 0)
        case .plusZ: return (0, 0, 1)
        case .minusZ: return (0, 0, -1)
        // Depends on the coordinate system and, for a cylindrical one, on the
        // node position; see `FEMSurfaceLoad.localDirection`.
        case .localSystem, .components, .faceAngle: return (0, 0, 0)
        }
    }

    private func normalize(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        let length = max(sqrt(v.0 * v.0 + v.1 * v.1 + v.2 * v.2), 1e-12)
        return (v.0 / length, v.1 / length, v.2 / length)
    }
}

enum FEMLoadMagnitudeKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case forceNewtons
    case pressurePascals

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forceNewtons: return L("Total force [N]")
        case .pressurePascals: return L("Pressure [Pa]")
        }
    }
}

/// Direction of a load relative to its face.
struct FEMFaceAngle: Codable, Equatable, Sendable {
    /// 90° pushes straight into the face, 0° slides along it, −90° pulls.
    var elevationDegrees = 60.0
    /// Direction within the face, right-handed about its outward normal, from `reference`.
    var turnDegrees = 0.0

    /// Zero of `turnDegrees`: +X laid into the face, or +Y when the face looks along X.
    static func reference(normal: SIMD3<Double>) -> (axisName: String, direction: SIMD3<Double>) {
        let n = simd_normalize(normal)
        let useY = abs(n.x) > 0.9
        let axis = useY ? SIMD3<Double>(0, 1, 0) : SIMD3<Double>(1, 0, 0)
        return (useY ? "+Y" : "+X", simd_normalize(axis - simd_dot(axis, n) * n))
    }

    func direction(normal: SIMD3<Double>) -> SIMD3<Double> {
        guard simd_length(normal) > 1e-12 else { return .zero }
        let n = simd_normalize(normal), u = Self.reference(normal: n).direction, v = simd_cross(n, u)
        let elevation = elevationDegrees * .pi / 180, turn = turnDegrees * .pi / 180
        return cos(elevation) * (cos(turn) * u + sin(turn) * v) - sin(elevation) * n
    }
}

struct FEMSurfaceLoad: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var region: FEMFaceRegion
    var direction: FEMLoadDirection
    var magnitudeKind: FEMLoadMagnitudeKind
    /// Newtons or Pascals depending on `magnitudeKind`.
    var magnitude: Double
    /// Nil applies to the whole selected face; otherwise force acts near its picked point.
    var applicationRadiusMillimetres: Double?
    /// Coordinate system of a `.localSystem` direction.
    var coordinateSystemID: UUID? = nil
    /// Direction in that system: (x′, y′, z′) or (r, θ, z). Normalised when used;
    /// the magnitude stays the total force. A cylindrical direction turns with
    /// each node, e.g. (0, 1, 0) is tangential everywhere on a shaft seat.
    var localComponents: [Double]? = nil

    /// Direction of a `.components` load; the amount is `magnitude`.
    var worldDirection: [Double]? = nil
    /// Direction of a `.faceAngle` load.
    var faceAngle: FEMFaceAngle? = nil

    /// Fx, Fy, Fz [N], or the traction components [Pa], of a `.components` load.
    var components: SIMD3<Double> {
        get { worldUnitDirection * magnitude }
        set {
            let amount = simd_length(newValue)
            magnitude = amount
            // All zero keeps the last direction, so a load can be typed in anew.
            if amount > 0 { worldDirection = [newValue.x, newValue.y, newValue.z].map { $0 / amount } }
        }
    }

    private var worldUnitDirection: SIMD3<Double> {
        guard let c = worldDirection, c.count == 3 else { return SIMD3(0, 0, -1) }
        let v = SIMD3(c[0], c[1], c[2])
        return simd_length(v) > 1e-12 ? simd_normalize(v) : SIMD3(0, 0, -1)
    }

    /// Unit direction in the axes of the part, for every kind but `.localSystem`.
    var unitDirection: SIMD3<Double> {
        switch direction {
        case .components: return worldUnitDirection
        case .faceAngle: return (faceAngle ?? FEMFaceAngle()).direction(normal: SIMD3(region.normalX, region.normalY, region.normalZ))
        default:
            let u = direction.unitVector(faceNormal: region.normal)
            return SIMD3(u.0, u.1, u.2)
        }
    }

    /// Switches the kind of direction and keeps the load as it acts now.
    mutating func changeDirection(to new: FEMLoadDirection) {
        guard new != direction else { return }
        if direction != .localSystem {
            let now = unitDirection * (magnitude < 0 ? -1 : 1)
            if new == .components, simd_length(now) > 0.5 {
                worldDirection = [now.x, now.y, now.z]
                magnitude = abs(magnitude)
            }
        }
        if new == .faceAngle, faceAngle == nil { faceAngle = FEMFaceAngle() }
        direction = new
    }

    var localDirection: SIMD3<Double> {
        guard let c = localComponents, c.count == 3 else { return SIMD3(0, 1, 0) }
        let v = SIMD3(c[0], c[1], c[2])
        return simd_length(v) > 1e-12 ? simd_normalize(v) : SIMD3(0, 1, 0)
    }

    /// Total force magnitude [N]: the force itself, or pressure × area.
    var totalForceNewtons: Double {
        switch magnitudeKind {
        case .forceNewtons:
            return magnitude
        case .pressurePascals:
            let areaM2 = applicationRadiusMillimetres.map { .pi * pow(max($0, 0) * 0.001, 2) }
                ?? max(region.area, 0) * 1e-6
            return magnitude * areaM2
        }
    }

    /// Force vector [N] at the region centroid when the direction is local:
    /// the resultant of a Cartesian local load, the direction at the picked
    /// centroid for a cylindrical one (its true resultant is computed per node).
    func forceVectorNewtons(coordinateSystems: [FEMCoordinateSystem]) -> (Double, Double, Double) {
        guard direction == .localSystem else { return forceVectorNewtons() }
        guard let system = coordinateSystems.first(where: { $0.id == coordinateSystemID }) else { return (0, 0, 0) }
        let v = system.globalVector(localDirection, at: SIMD3(region.centroidX, region.centroidY, region.centroidZ)) * totalForceNewtons
        return (v.x, v.y, v.z)
    }

    init(
        id: UUID = UUID(),
        name: String = L("Surface load"),
        region: FEMFaceRegion,
        direction: FEMLoadDirection = .normalInward,
        magnitudeKind: FEMLoadMagnitudeKind = .forceNewtons,
        magnitude: Double = 100,
        applicationRadiusMillimetres: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.region = region
        self.direction = direction
        self.magnitudeKind = magnitudeKind
        self.magnitude = magnitude
        self.applicationRadiusMillimetres = applicationRadiusMillimetres
    }

    /// Resultant force vector in Newtons (model/world axes, STL orientation).
    func forceVectorNewtons() -> (Double, Double, Double) {
        let unit = (unitDirection.x, unitDirection.y, unitDirection.z)
        let force: Double
        switch magnitudeKind {
        case .forceNewtons:
            force = magnitude
        case .pressurePascals:
            // For a local patch, use its circular contact area instead of the
            // picked triangle's (mesh-dependent) area.
            let areaM2 = applicationRadiusMillimetres.map { .pi * pow(max($0, 0) * 0.001, 2) }
                ?? max(region.area, 0) * 1e-6
            force = magnitude * areaM2
        }
        return (unit.0 * force, unit.1 * force, unit.2 * force)
    }
}

enum FEMSupportRestraint: String, CaseIterable, Identifiable, Codable, Sendable {
    case fixed
    case fixedNormal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fixed: return L("Fixed (all DOF)")
        case .fixedNormal: return L("Fixed normal only")
        }
    }
}

struct FEMSurfaceSupport: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var region: FEMFaceRegion
    var restraint: FEMSupportRestraint

    init(
        id: UUID = UUID(),
        name: String = L("Support"),
        region: FEMFaceRegion,
        restraint: FEMSupportRestraint = .fixed
    ) {
        self.id = id
        self.name = name
        self.region = region
        self.restraint = restraint
    }
}

/// Clusters STL triangles into a face patch by adjacency + normal angle.
enum STLFaceClusterer {
    static func region(from mesh: STLMesh, triangleIndices: [Int], cadFaceReference: CADFaceReference? = nil) -> FEMFaceRegion? {
        guard triangleIndices.allSatisfy({ $0 >= 0 && $0 < mesh.triangleCount }),
              var region = makeRegion(mesh: mesh, indices: triangleIndices) else { return nil }
        region.cadFaceReference = cadFaceReference
        return region
    }

    /// Shift-click: toggles `addition` in `base`. A face that is already part
    /// of the selection is removed again; nil when nothing is left.
    static func toggled(_ addition: FEMFaceRegion, in base: FEMFaceRegion?, mesh: STLMesh) -> FEMFaceRegion? {
        guard let base else { return addition }
        let current = Set(base.triangleIndices)
        let added = Set(addition.triangleIndices)
        let removing = !added.isEmpty && added.isSubset(of: current)
        let triangles = removing ? current.subtracting(added) : current.union(added)
        guard !triangles.isEmpty, var region = makeRegion(mesh: mesh, indices: triangles.sorted()) else { return nil }
        var references = base.cadFaceReferences ?? base.cadFaceReference.map { [$0] } ?? []
        if let reference = addition.cadFaceReference {
            if removing { references.removeAll { $0 == reference } } else if !references.contains(reference) { references.append(reference) }
        }
        region.id = base.id
        region.cadFaceReference = references.first
        region.cadFaceReferences = references.count > 1 ? references : nil
        return region
    }
    /// A planar selection keeps a bound to the seed normal. A tangent selection
    /// follows a smooth triangulated CAD surface until a feature edge is met.
    enum SurfaceSelection: Sendable {
        case planar
        case tangent
    }
    /// Soft bound vs seed normal (degrees) — allows gentle curvature within one CAD face.
    static let defaultAngleDegrees: Double = 35
    /// Hard stop across a shared edge when the dihedral (neighbor-to-current) exceeds this (SimScale-like feature edge).
    static let defaultFeatureAngleDegrees: Double = 28
    /// Edge angle of the STL fallback pick in the FEM module. Lower than the
    /// general default: a fine STEP/STL tessellation has 4–8° between the
    /// triangles of a shaft seat, while chamfers and grooves meet at ≥ 15°.
    static let fallbackFeatureAngleDegrees: Double = 12
    static let fallbackFeatureAngleRange: ClosedRange<Double> = 2...45
    /// Cap so wing/fuselage picks on large aircraft STLs cannot flood the whole surface (or freeze the UI).
    static let defaultMaxTriangles: Int = 12_000
    /// Higher cap when the user explicitly wants a “full face” (still stops at feature edges).
    static let fullFaceMaxTriangles: Int = 250_000
    static func region(
        from mesh: STLMesh,
        seedTriangleIndex: Int,
        angleDegrees: Double = defaultAngleDegrees,
        featureAngleDegrees: Double = defaultFeatureAngleDegrees,
        maxTriangles: Int = defaultMaxTriangles,
        selection: SurfaceSelection = .planar
    ) -> FEMFaceRegion? {
        let triangleCount = mesh.indices.count / 3
        guard seedTriangleIndex >= 0, seedTriangleIndex < triangleCount else { return nil }
        return regionByAdjacency(
            from: mesh,
            seedTriangleIndex: seedTriangleIndex,
            angleDegrees: angleDegrees,
            featureAngleDegrees: featureAngleDegrees,
            maxTriangles: maxTriangles,
            selection: selection
        )
    }

    static func singleTriangleRegion(
        from mesh: STLMesh,
        triangleIndex: Int,
        hitPoint: SIMD3<Float>? = nil
    ) -> FEMFaceRegion? {
        guard triangleIndex >= 0, triangleIndex < mesh.triangleCount else { return nil }
        guard var region = makeRegion(mesh: mesh, indices: [triangleIndex]) else { return nil }
        if let hitPoint {
            region.centroidX = Double(hitPoint.x)
            region.centroidY = Double(hitPoint.y)
            region.centroidZ = Double(hitPoint.z)
        }
        return region
    }

    /// Ray–mesh hit for large STLs (SceneKit face picking is unreliable / freezing).
    static func nearestTriangleHit(
        mesh: STLMesh,
        rayOrigin: SIMD3<Float>,
        rayDirection: SIMD3<Float>
    ) -> Int? {
        let dir = simd_normalize(rayDirection)
        guard simd_length_squared(dir) > 1e-12 else { return nil }
        let triangleCount = mesh.triangleCount
        guard triangleCount > 0 else { return nil }

        // Small meshes: exact scan is cheap and avoids grid edge cases.
        if triangleCount <= 8_000 {
            var bestT: Int?
            var bestDist = Float.greatestFiniteMagnitude
            for t in 0..<triangleCount {
                if let d = rayTriangleIntersection(
                    origin: rayOrigin, direction: dir, mesh: mesh, triangle: t
                ), d < bestDist {
                    bestDist = d
                    bestT = t
                }
            }
            return bestT
        }

        let span = max(
            mesh.boundingBox.maxX - mesh.boundingBox.minX,
            mesh.boundingBox.maxY - mesh.boundingBox.minY,
            mesh.boundingBox.maxZ - mesh.boundingBox.minZ,
            1
        )
        let cell = Float(span) / 48
        var buckets: [SIMD3<Int>: [Int]] = [:]
        buckets.reserveCapacity(min(triangleCount, 50_000))
        let origin = SIMD3<Float>(
            Float(mesh.boundingBox.minX),
            Float(mesh.boundingBox.minY),
            Float(mesh.boundingBox.minZ)
        )
        func cellKey(_ p: SIMD3<Float>) -> SIMD3<Int> {
            let q = (p - origin) / max(cell, 1e-3)
            return SIMD3(Int(floor(q.x)), Int(floor(q.y)), Int(floor(q.z)))
        }
        for t in 0..<triangleCount {
            let (a, b, c) = floatTriangle(mesh: mesh, triangle: t)
            let centroid = (a + b + c) / 3
            buckets[cellKey(centroid), default: []].append(t)
        }

        var bestT: Int?
        var bestDist = Float.greatestFiniteMagnitude
        // March along the ray through grid cells (coarse sampling).
        let maxTravel = Float(span) * 3
        let step = max(cell * 0.5, Float(span) * 0.002)
        var traveled: Float = 0
        var visitedCells = Set<SIMD3<Int>>()
        while traveled <= maxTravel {
            let p = rayOrigin + dir * traveled
            let base = cellKey(p)
            for dx in -1...1 {
                for dy in -1...1 {
                    for dz in -1...1 {
                        let key = SIMD3(base.x + dx, base.y + dy, base.z + dz)
                        guard visitedCells.insert(key).inserted else { continue }
                        guard let candidates = buckets[key] else { continue }
                        for t in candidates {
                            if let d = rayTriangleIntersection(
                                origin: rayOrigin, direction: dir,
                                mesh: mesh, triangle: t
                            ), d < bestDist, d >= 0 {
                                bestDist = d
                                bestT = t
                            }
                        }
                    }
                }
            }
            // Early out once we already have a hit and have marched past it a bit.
            if bestT != nil, traveled > bestDist + cell * 2 { break }
            traveled += step
        }
        return bestT
    }

    private static func regionByAdjacency(
        from mesh: STLMesh,
        seedTriangleIndex: Int,
        angleDegrees: Double,
        featureAngleDegrees: Double,
        maxTriangles: Int,
        selection: SurfaceSelection
    ) -> FEMFaceRegion? {
        let triangleCount = mesh.indices.count / 3
        let seedNormal = triangleNormal(mesh: mesh, triangle: seedTriangleIndex)
        let cosSeed = cos(angleDegrees * .pi / 180)
        let cosFeature = cos(featureAngleDegrees * .pi / 180)
        let adjacency = buildAdjacency(mesh: mesh)
        // Sliver triangles of CAD tessellations have unreliable normals; they
        // join the region but the growth continues with the last good normal.
        let reliable = reliableTriangles(mesh: mesh)

        var visited = Set<Int>()
        visited.reserveCapacity(min(maxTriangles, triangleCount))
        var queue: [(triangle: Int, normal: (Double, Double, Double))] = [(seedTriangleIndex, seedNormal)]
        queue.reserveCapacity(min(maxTriangles, 4_096))
        visited.insert(seedTriangleIndex)
        var qHead = 0

        while qHead < queue.count, visited.count < maxTriangles {
            let (current, currentNormal) = queue[qHead]
            qHead += 1
            guard let neighbors = adjacency[current] else { continue }
            for neighbor in neighbors {
                guard !visited.contains(neighbor) else { continue }
                guard reliable[neighbor] else {
                    visited.insert(neighbor)
                    queue.append((neighbor, currentNormal))
                    continue
                }
                let n = triangleNormal(mesh: mesh, triangle: neighbor)
                // Stop at sharp creases (neighbor vs current), not only vs seed — SimScale-style patches.
                let dihedral = n.0 * currentNormal.0 + n.1 * currentNormal.1 + n.2 * currentNormal.2
                guard dihedral >= cosFeature else { continue }
                if selection == .planar {
                    let seedDot = n.0 * seedNormal.0 + n.1 * seedNormal.1 + n.2 * seedNormal.2
                    guard seedDot >= cosSeed else { continue }
                }
                visited.insert(neighbor)
                queue.append((neighbor, n))
                if visited.count >= maxTriangles { break }
            }
        }
        return makeRegion(mesh: mesh, indices: visited.sorted())
    }

    /// Triangles whose normal can be trusted (not slivers with near-zero area).
    private static func reliableTriangles(mesh: STLMesh) -> [Bool] {
        let count = mesh.indices.count / 3
        var quality = [Bool](repeating: true, count: count)
        for t in 0..<count {
            let (a, b, c) = triangleVertices(mesh: mesh, triangle: t)
            let area = triangleArea(a, b, c)
            let e1 = (b.0 - a.0) * (b.0 - a.0) + (b.1 - a.1) * (b.1 - a.1) + (b.2 - a.2) * (b.2 - a.2)
            let e2 = (c.0 - b.0) * (c.0 - b.0) + (c.1 - b.1) * (c.1 - b.1) + (c.2 - b.2) * (c.2 - b.2)
            let e3 = (a.0 - c.0) * (a.0 - c.0) + (a.1 - c.1) * (a.1 - c.1) + (a.2 - c.2) * (a.2 - c.2)
            // Area relative to the squared longest edge: ~0.43 equilateral, ~0 for slivers.
            quality[t] = area > 1e-4 * max(e1, e2, e3)
        }
        return quality
    }

    private static func makeRegion(mesh: STLMesh, indices: [Int]) -> FEMFaceRegion? {
        guard !indices.isEmpty else { return nil }
        var cx = 0.0, cy = 0.0, cz = 0.0
        var nx = 0.0, ny = 0.0, nz = 0.0
        var area = 0.0
        for triangle in indices {
            let (a, b, c) = triangleVertices(mesh: mesh, triangle: triangle)
            let triArea = triangleArea(a, b, c)
            area += triArea
            cx += (a.0 + b.0 + c.0) / 3 * triArea
            cy += (a.1 + b.1 + c.1) / 3 * triArea
            cz += (a.2 + b.2 + c.2) / 3 * triArea
            let n = triangleNormal(mesh: mesh, triangle: triangle)
            nx += n.0 * triArea
            ny += n.1 * triArea
            nz += n.2 * triArea
        }
        let invArea = area > 1e-18 ? 1 / area : 1
        cx *= invArea; cy *= invArea; cz *= invArea
        let nLen = max(sqrt(nx * nx + ny * ny + nz * nz), 1e-12)
        nx /= nLen; ny /= nLen; nz /= nLen

        var region = FEMFaceRegion(
            triangleIndices: indices,
            normalX: nx, normalY: ny, normalZ: nz,
            centroidX: cx, centroidY: cy, centroidZ: cz,
            area: area
        )
        region.normalCoherence = area > 1e-18 ? min(1, nLen / area) : 1
        return region
    }

    private static func floatTriangle(mesh: STLMesh, triangle: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let base = triangle * 3
        func v(_ index: Int) -> SIMD3<Float> {
            let i = Int(mesh.indices[index]) * 3
            return SIMD3(mesh.vertices[i], mesh.vertices[i + 1], mesh.vertices[i + 2])
        }
        return (v(base), v(base + 1), v(base + 2))
    }

    private static func rayTriangleIntersection(
        origin: SIMD3<Float>,
        direction: SIMD3<Float>,
        mesh: STLMesh,
        triangle: Int
    ) -> Float? {
        let (v0, v1, v2) = floatTriangle(mesh: mesh, triangle: triangle)
        let e1 = v1 - v0
        let e2 = v2 - v0
        let pvec = simd_cross(direction, e2)
        let det = simd_dot(e1, pvec)
        guard abs(det) > 1e-8 else { return nil }
        let invDet = 1 / det
        let tvec = origin - v0
        let u = simd_dot(tvec, pvec) * invDet
        guard u >= 0, u <= 1 else { return nil }
        let qvec = simd_cross(tvec, e1)
        let v = simd_dot(direction, qvec) * invDet
        guard v >= 0, u + v <= 1 else { return nil }
        let t = simd_dot(e2, qvec) * invDet
        guard t >= 0 else { return nil }
        return t
    }

    static func triangleNormal(mesh: STLMesh, triangle: Int) -> (Double, Double, Double) {
        let (a, b, c) = triangleVertices(mesh: mesh, triangle: triangle)
        let ux = b.0 - a.0, uy = b.1 - a.1, uz = b.2 - a.2
        let vx = c.0 - a.0, vy = c.1 - a.1, vz = c.2 - a.2
        var nx = uy * vz - uz * vy
        var ny = uz * vx - ux * vz
        var nz = ux * vy - uy * vx
        let length = max(sqrt(nx * nx + ny * ny + nz * nz), 1e-12)
        nx /= length; ny /= length; nz /= length
        return (nx, ny, nz)
    }

    static func triangleVertices(mesh: STLMesh, triangle: Int) -> ((Double, Double, Double), (Double, Double, Double), (Double, Double, Double)) {
        let base = triangle * 3
        func vertex(_ index: Int) -> (Double, Double, Double) {
            let i = Int(mesh.indices[index]) * 3
            return (Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
        }
        return (vertex(base), vertex(base + 1), vertex(base + 2))
    }

    private static func triangleArea(
        _ a: (Double, Double, Double),
        _ b: (Double, Double, Double),
        _ c: (Double, Double, Double)
    ) -> Double {
        let ux = b.0 - a.0, uy = b.1 - a.1, uz = b.2 - a.2
        let vx = c.0 - a.0, vy = c.1 - a.1, vz = c.2 - a.2
        let nx = uy * vz - uz * vy
        let ny = uz * vx - ux * vz
        let nz = ux * vy - uy * vx
        return 0.5 * sqrt(nx * nx + ny * ny + nz * nz)
    }

    private static func buildAdjacency(mesh: STLMesh) -> [Int: [Int]] {
        let triangleCount = mesh.indices.count / 3
        var edgeMap: [EdgeKey: [Int]] = [:]
        edgeMap.reserveCapacity(max(triangleCount, 1) * 2)

        for triangle in 0..<triangleCount {
            let base = triangle * 3
            let i0 = Int(mesh.indices[base])
            let i1 = Int(mesh.indices[base + 1])
            let i2 = Int(mesh.indices[base + 2])
            let k0 = quantizedKey(mesh: mesh, vertexIndex: i0)
            let k1 = quantizedKey(mesh: mesh, vertexIndex: i1)
            let k2 = quantizedKey(mesh: mesh, vertexIndex: i2)
            for edge in [EdgeKey(k0, k1), EdgeKey(k1, k2), EdgeKey(k2, k0)] {
                edgeMap[edge, default: []].append(triangle)
            }
        }

        // Tessellations with T-junctions (a vertex lying on a neighbour's edge)
        // share no complete edge across the junction; a shared vertex still
        // connects them, the normal test in the flood fill keeps creases intact.
        var vertexMap: [SIMD3<Int>: [Int]] = [:]
        for triangle in 0..<triangleCount {
            for k in 0..<3 {
                vertexMap[quantizedKey(mesh: mesh, vertexIndex: Int(mesh.indices[triangle * 3 + k])), default: []].append(triangle)
            }
        }
        var adjacency: [Int: [Int]] = [:]
        adjacency.reserveCapacity(triangleCount)
        for triangles in vertexMap.values where triangles.count >= 2 && triangles.count <= 64 {
            for i in 0..<triangles.count {
                for j in (i + 1)..<triangles.count {
                    adjacency[triangles[i], default: []].append(triangles[j])
                    adjacency[triangles[j], default: []].append(triangles[i])
                }
            }
        }
        for triangles in edgeMap.values where triangles.count >= 2 {
            for i in 0..<triangles.count {
                for j in (i + 1)..<triangles.count {
                    let a = triangles[i], b = triangles[j]
                    adjacency[a, default: []].append(b)
                    adjacency[b, default: []].append(a)
                }
            }
        }
        return adjacency
    }

    private static func quantizedKey(mesh: STLMesh, vertexIndex: Int) -> SIMD3<Int> {
        let i = vertexIndex * 3
        // STL exporters usually duplicate vertices per triangle. Weld only within a
        // tiny model-relative tolerance: 0.1 µm–10 µm in the STL's usual mm units.
        // A larger bin would incorrectly bridge separate thin gaps on large models.
        let span = max(
            mesh.boundingBox.maxX - mesh.boundingBox.minX,
            mesh.boundingBox.maxY - mesh.boundingBox.minY,
            mesh.boundingBox.maxZ - mesh.boundingBox.minZ,
            1
        )
        let tolerance = min(max(span * 1e-6, 0.0001), 0.01)
        return SIMD3(
            Int((Double(mesh.vertices[i]) / tolerance).rounded()),
            Int((Double(mesh.vertices[i + 1]) / tolerance).rounded()),
            Int((Double(mesh.vertices[i + 2]) / tolerance).rounded())
        )
    }

    private struct EdgeKey: Hashable {
        let a: SIMD3<Int>
        let b: SIMD3<Int>
        init(_ u: SIMD3<Int>, _ v: SIMD3<Int>) {
            if (u.x, u.y, u.z) <= (v.x, v.y, v.z) {
                a = u; b = v
            } else {
                a = v; b = u
            }
        }
    }
}

/// Maps an STL face region onto volume-mesh surface nodes (metres).
enum FEMRegionNodeMapper {
    /// STL mm → mesh metres (matches CalculiXCaseBuilder Mesh.ScalingFactor).
    static let stlToMetres = 0.001

    /// Small-radius force patch around a picked STL triangle center. If the radius
    /// contains no exterior node, the closest exterior node receives the force.
    static func nodeIDsNearPoint(
        mesh: CalculiXMeshData,
        region: FEMFaceRegion,
        radiusMillimetres: Double,
        exteriorNodes: Set<Int>?
    ) -> [Int] {
        let cx = region.centroidX * stlToMetres
        let cy = region.centroidY * stlToMetres
        let cz = region.centroidZ * stlToMetres
        let radius2 = pow(max(radiusMillimetres, 0.1) * stlToMetres, 2)
        var within: [Int] = []
        var nearest: (id: Int, distance2: Double)?
        for node in mesh.nodes {
            if let exteriorNodes, !exteriorNodes.isEmpty, !exteriorNodes.contains(node.id) { continue }
            let dx = node.x - cx, dy = node.y - cy, dz = node.z - cz
            let distance2 = dx * dx + dy * dy + dz * dz
            if distance2 <= radius2 { within.append(node.id) }
            if nearest == nil || distance2 < nearest!.distance2 {
                nearest = (node.id, distance2)
            }
        }
        return within.isEmpty ? nearest.map { [$0.id] } ?? [] : within.sorted()
    }

    static func nodeIDs(
        mesh: CalculiXMeshData,
        region: FEMFaceRegion,
        stlMesh: STLMesh,
        toleranceMetres: Double,
        exteriorNodes: Set<Int>? = nil,
        onTriangleProgress: ((Double) -> Void)? = nil
    ) -> [Int] {
        let fromTriangles = nodeIDsMatchingTriangles(
            mesh: mesh,
            region: region,
            stlMesh: stlMesh,
            toleranceMetres: toleranceMetres,
            onProgress: onTriangleProgress
        )
        let raw: [Int]
        if !fromTriangles.isEmpty {
            if region.isCurved {
                // A shaft seat or fillet: every matched node belongs to the face.
                let exterior = exteriorNodes ?? exteriorNodeIDs(in: mesh)
                let filtered = exterior.isEmpty ? fromTriangles : fromTriangles.filter { exterior.contains($0) }
                return filtered.isEmpty ? fromTriangles : filtered
            }
            raw = fromTriangles
        } else {
            // Voxel / remeshed geometry: triangle indices from the pick STL no longer
            // match case geometry — fall back to a thick plane around the region.
            raw = nodeIDsNearRegionPlane(
                mesh: mesh,
                region: region,
                toleranceMetres: toleranceMetres
            )
        }
        return refineSurfaceLoadNodes(raw, mesh: mesh, region: region,
                                      toleranceMetres: toleranceMetres, exteriorNodes: exteriorNodes)
    }

    /// Keep exterior skin nodes when that still leaves a meaningful patch; otherwise keep
    /// the outer normal band only. Over-filtering made roof loads land on a handful of
    /// nodes and blew up the solve.
    static func refineSurfaceLoadNodes(
        _ nodeIDs: [Int],
        mesh: CalculiXMeshData,
        region: FEMFaceRegion,
        toleranceMetres: Double,
        exteriorNodes: Set<Int>? = nil
    ) -> [Int] {
        guard !nodeIDs.isEmpty else { return nodeIDs }
        let skinned = preferOuterSkin(nodeIDs, mesh: mesh, region: region, toleranceMetres: toleranceMetres)
        let exterior = exteriorNodes ?? exteriorNodeIDs(in: mesh)
        guard !exterior.isEmpty else { return skinned }
        let filtered = skinned.filter { exterior.contains($0) }
        let minimum = max(24, skinned.count / 8)
        if filtered.count >= minimum {
            return filtered
        }
        return skinned
    }

    /// Nodes that lie on at least one free (single-use) element face.
    static func exteriorNodeIDs(in mesh: CalculiXMeshData) -> Set<Int> {
        struct Face: Hashable {
            let a: Int
            let b: Int
            let c: Int
            let d: Int
            init(_ nodes: [Int]) {
                let sorted = nodes.sorted()
                a = sorted[0]; b = sorted[1]; c = sorted[2]
                d = sorted.count == 4 ? sorted[3] : 0
            }
        }
        var faceCount: [Face: Int] = [:]
        func add(_ nodes: [Int]) {
            faceCount[Face(nodes), default: 0] += 1
        }
        for element in mesh.elements {
            let n = element.nodeIDs
            if n.count == 8 {
                add([n[0], n[1], n[2], n[3]])
                add([n[4], n[5], n[6], n[7]])
                add([n[0], n[1], n[5], n[4]])
                add([n[1], n[2], n[6], n[5]])
                add([n[2], n[3], n[7], n[6]])
                add([n[3], n[0], n[4], n[7]])
            } else if n.count == 4 || n.count == 10 {
                add([n[0], n[1], n[2]])
                add([n[0], n[1], n[3]])
                add([n[1], n[2], n[3]])
                add([n[0], n[2], n[3]])
            }
        }
        var exterior = Set<Int>()
        for (face, count) in faceCount where count == 1 {
            exterior.insert(face.a)
            exterior.insert(face.b)
            exterior.insert(face.c)
            if face.d != 0 { exterior.insert(face.d) }
        }
        // Mid-side nodes of quadratic tetrahedra on exterior faces.
        for element in mesh.elements where element.nodeIDs.count == 10 {
            for face in FEMNodalLoadDistribution.elementFaces(element.nodeIDs) where faceCount[Face(face.corners)] == 1 {
                exterior.formUnion(face.mids)
            }
        }
        return exterior
    }

    /// Keep the band of nodes farthest along the face outward normal (roof top skin, etc.).
    static func preferOuterSkin(
        _ nodeIDs: [Int],
        mesh: CalculiXMeshData,
        region: FEMFaceRegion,
        toleranceMetres: Double
    ) -> [Int] {
        let byID = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, $0) })
        let nodes = nodeIDs.compactMap { byID[$0] }
        guard nodes.count > 6 else { return nodeIDs }
        let n = normalize((region.normalX, region.normalY, region.normalZ))
        let projections = nodes.map { $0.x * n.0 + $0.y * n.1 + $0.z * n.2 }
        guard let pMax = projections.max(), let pMin = projections.min() else { return nodeIDs }
        let span = max(pMax - pMin, toleranceMetres)
        let band = max(span * 0.35, toleranceMetres, 0.0012)
        let kept = zip(nodes, projections)
            .filter { $0.1 >= pMax - band }
            .map { $0.0.id }
        return kept.count >= 4 ? kept.sorted() : nodeIDs
    }

    static func nodeIDsMatchingTriangles(
        mesh: CalculiXMeshData,
        region: FEMFaceRegion,
        stlMesh: STLMesh,
        toleranceMetres: Double,
        onProgress: ((Double) -> Void)? = nil
    ) -> [Int] {
        var selected = Set<Int>()
        let triangles = region.triangleIndices
        guard !triangles.isEmpty, !mesh.nodes.isEmpty else { return [] }
        // Spatial buckets turn a large picked STL patch from triangles × all mesh
        // nodes into triangles × nearby nodes. Dense CAD surfaces can contain
        // tens of thousands of triangles while the volume mesh has many nodes.
        let xs = mesh.nodes.map(\.x)
        let ys = mesh.nodes.map(\.y)
        let zs = mesh.nodes.map(\.z)
        let origin = (xs.min() ?? 0, ys.min() ?? 0, zs.min() ?? 0)
        let span = max((xs.max() ?? 0) - origin.0, (ys.max() ?? 0) - origin.1, (zs.max() ?? 0) - origin.2)
        let cell = max(toleranceMetres, span / 128, 1e-6)
        struct Cell: Hashable { let x: Int; let y: Int; let z: Int }
        func coordinate(_ x: Double, _ y: Double, _ z: Double) -> Cell {
            Cell(x: Int(floor((x - origin.0) / cell)),
                 y: Int(floor((y - origin.1) / cell)),
                 z: Int(floor((z - origin.2) / cell)))
        }
        let lastCell = coordinate(xs.max() ?? origin.0, ys.max() ?? origin.1, zs.max() ?? origin.2)
        var buckets: [Cell: [Int]] = [:]
        for (index, node) in mesh.nodes.enumerated() {
            buckets[coordinate(node.x, node.y, node.z), default: []].append(index)
        }
        for (triangleOffset, triangle) in triangles.enumerated() {
            if triangleOffset.isMultiple(of: 2048) {
                onProgress?(Double(triangleOffset) / Double(triangles.count))
            }
            guard triangle >= 0, triangle * 3 + 2 < stlMesh.indices.count else { continue }
            let (a0, b0, c0) = STLFaceClusterer.triangleVertices(mesh: stlMesh, triangle: triangle)
            let a = scale(a0), b = scale(b0), c = scale(c0)
            let lo = coordinate(min(a.0, b.0, c.0) - toleranceMetres,
                                min(a.1, b.1, c.1) - toleranceMetres,
                                min(a.2, b.2, c.2) - toleranceMetres)
            let hi = coordinate(max(a.0, b.0, c.0) + toleranceMetres,
                                max(a.1, b.1, c.1) + toleranceMetres,
                                max(a.2, b.2, c.2) + toleranceMetres)
            let lower = Cell(x: max(lo.x, 0), y: max(lo.y, 0), z: max(lo.z, 0))
            let upper = Cell(x: min(hi.x, lastCell.x), y: min(hi.y, lastCell.y), z: min(hi.z, lastCell.z))
            guard lower.x <= upper.x, lower.y <= upper.y, lower.z <= upper.z else { continue }
            for x in lower.x...upper.x {
                for y in lower.y...upper.y {
                    for z in lower.z...upper.z {
                        for index in buckets[Cell(x: x, y: y, z: z)] ?? [] {
                            let node = mesh.nodes[index]
                            guard !selected.contains(node.id) else { continue }
                            if distancePointToTriangle((node.x, node.y, node.z), a, b, c) <= toleranceMetres {
                                selected.insert(node.id)
                            }
                        }
                    }
                }
            }
        }
        onProgress?(1)
        return selected.sorted()
    }

    /// Match mesh nodes near the picked patch using stored centroid / normal (mm → m).
    /// Tolerances are intentionally loose so voxel stair-steps still catch roof / hull picks.
    static func nodeIDsNearRegionPlane(
        mesh: CalculiXMeshData,
        region: FEMFaceRegion,
        toleranceMetres: Double
    ) -> [Int] {
        let c = (
            region.centroidX * stlToMetres,
            region.centroidY * stlToMetres,
            region.centroidZ * stlToMetres
        )
        let n = normalize((region.normalX, region.normalY, region.normalZ))
        // `region.area` is mm²; never shrink the patch below a useful radius.
        let areaM2 = max(region.area, 25) * stlToMetres * stlToMetres
        let patchRadius = max(sqrt(areaM2 / .pi) * 1.6, toleranceMetres * 8, 0.004)
        let halfThickness = max(toleranceMetres * 4, 0.002)

        var selected = Set<Int>()
        for node in mesh.nodes {
            let p = (node.x, node.y, node.z)
            let d = (p.0 - c.0, p.1 - c.1, p.2 - c.2)
            let normalDist = abs(dot(d, n))
            guard normalDist <= halfThickness else { continue }
            let tangential = (
                d.0 - n.0 * dot(d, n),
                d.1 - n.1 * dot(d, n),
                d.2 - n.2 * dot(d, n)
            )
            guard length(tangential) <= patchRadius else { continue }
            selected.insert(node.id)
        }
        if !selected.isEmpty { return selected.sorted() }

        // Last resort: axis-aligned slab around the pick (helps flat roofs on voxel meshes).
        return nodeIDsInRegionAABB(mesh: mesh, region: region, toleranceMetres: toleranceMetres)
    }

    /// AABB around the pick centroid sized from region area — ignores stair-step normal mismatch.
    static func nodeIDsInRegionAABB(
        mesh: CalculiXMeshData,
        region: FEMFaceRegion,
        toleranceMetres: Double
    ) -> [Int] {
        let c = (
            region.centroidX * stlToMetres,
            region.centroidY * stlToMetres,
            region.centroidZ * stlToMetres
        )
        let areaM2 = max(region.area, 25) * stlToMetres * stlToMetres
        let halfXY = max(sqrt(areaM2) * 0.75, toleranceMetres * 6, 0.005)
        let halfZ = max(toleranceMetres * 5, 0.003)
        let n = normalize((region.normalX, region.normalY, region.normalZ))
        // Stretch the thin axis along the face normal so a roof (n≈Z) uses a Z slab.
        let hx = abs(n.0) > 0.7 ? halfZ : halfXY
        let hy = abs(n.1) > 0.7 ? halfZ : halfXY
        let hz = abs(n.2) > 0.7 ? halfZ : halfXY

        var selected = Set<Int>()
        for node in mesh.nodes {
            if abs(node.x - c.0) <= hx, abs(node.y - c.1) <= hy, abs(node.z - c.2) <= hz {
                selected.insert(node.id)
            }
        }
        return selected.sorted()
    }

    private static func scale(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        (v.0 * stlToMetres, v.1 * stlToMetres, v.2 * stlToMetres)
    }

    private static func normalize(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        let len = max(length(v), 1e-12)
        return (v.0 / len, v.1 / len, v.2 / len)
    }

    static func distancePointToTriangle(
        _ p: (Double, Double, Double),
        _ a: (Double, Double, Double),
        _ b: (Double, Double, Double),
        _ c: (Double, Double, Double)
    ) -> Double {
        // Ericson: distance to triangle via barycentric projection.
        let ab = (b.0 - a.0, b.1 - a.1, b.2 - a.2)
        let ac = (c.0 - a.0, c.1 - a.1, c.2 - a.2)
        let ap = (p.0 - a.0, p.1 - a.1, p.2 - a.2)
        let d1 = dot(ab, ap)
        let d2 = dot(ac, ap)
        if d1 <= 0, d2 <= 0 { return length(ap) }

        let bp = (p.0 - b.0, p.1 - b.1, p.2 - b.2)
        let d3 = dot(ab, bp)
        let d4 = dot(ac, bp)
        if d3 >= 0, d4 <= d3 {
            return length(bp)
        }

        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 {
            let v = d1 / max(d1 - d3, 1e-18)
            return length((ap.0 - ab.0 * v, ap.1 - ab.1 * v, ap.2 - ab.2 * v))
        }

        let cp = (p.0 - c.0, p.1 - c.1, p.2 - c.2)
        let d5 = dot(ab, cp)
        let d6 = dot(ac, cp)
        if d6 >= 0, d5 <= d6 {
            return length(cp)
        }

        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 {
            let w = d2 / max(d2 - d6, 1e-18)
            return length((ap.0 - ac.0 * w, ap.1 - ac.1 * w, ap.2 - ac.2 * w))
        }

        let va = d3 * d6 - d5 * d4
        if va <= 0, (d4 - d3) >= 0, (d5 - d6) >= 0 {
            let w = (d4 - d3) / max((d4 - d3) + (d5 - d6), 1e-18)
            let edge = (c.0 - b.0, c.1 - b.1, c.2 - b.2)
            return length((bp.0 - edge.0 * w, bp.1 - edge.1 * w, bp.2 - edge.2 * w))
        }

        let denom = max(va + vb + vc, 1e-18)
        let v = vb / denom
        let w = vc / denom
        let closest = (
            a.0 + ab.0 * v + ac.0 * w,
            a.1 + ab.1 * v + ac.1 * w,
            a.2 + ab.2 * v + ac.2 * w
        )
        return length((p.0 - closest.0, p.1 - closest.1, p.2 - closest.2))
    }

    private static func dot(_ u: (Double, Double, Double), _ v: (Double, Double, Double)) -> Double {
        u.0 * v.0 + u.1 * v.1 + u.2 * v.2
    }

    private static func length(_ v: (Double, Double, Double)) -> Double {
        sqrt(v.0 * v.0 + v.1 * v.1 + v.2 * v.2)
    }
}
