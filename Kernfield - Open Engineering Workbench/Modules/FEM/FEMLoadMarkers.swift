//
//  FEMLoadMarkers.swift
//  Kernfield - Open Engineering Workbench
//
//  Arrows for every load of the FEM setup: many small ones spread over the
//  face of a surface load, one large one for a point load, an axis with a ring
//  for a moment. Also the notice about a base clamped beside own supports.
//

import SceneKit
import simd
import SwiftUI

/// One load in the geometry preview.
struct GeometryVectorMarker: Equatable {
    enum Kind: Equatable { case surface, point, moment }

    var id: UUID
    var kind: Kind = .point
    /// Point of attack; the middle of the face for surface loads.
    var position: SIMD3<Double>
    var direction: SIMD3<Double>
    var normal: SIMD3<Double>
    /// Faces of a surface load; the arrows are spread over them.
    var triangles: [Int] = []
    /// Set when the direction turns along the face (cylindrical system).
    var system: FEMCoordinateSystem? = nil
    var localDirection: SIMD3<Double> = .zero

    func direction(at point: SIMD3<Double>) -> SIMD3<Double> {
        system?.globalVector(localDirection, at: point) ?? direction
    }

    /// Up to `count` evenly spread points on the given triangles with their
    /// normals. Points lie on the face itself, never in a hole.
    static func spread(over triangles: [Int], of mesh: STLMesh, count: Int) -> [(point: SIMD3<Double>, normal: SIMD3<Double>)] {
        func corner(_ t: Int, _ k: Int) -> SIMD3<Double> {
            let i = Int(mesh.indices[3 * t + k]) * 3
            return SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
        }
        var valid: [Int] = [], cumulated: [Double] = [], total = 0.0
        for t in triangles where t >= 0 && t < mesh.triangleCount {
            let area = simd_length(simd_cross(corner(t, 1) - corner(t, 0), corner(t, 2) - corner(t, 0)))
            guard area > 0 else { continue }
            total += area
            valid.append(t)
            cumulated.append(total)
        }
        guard total > 0, count > 0 else { return [] }
        // Candidates in proportion to the area, then always the one farthest from the chosen ones.
        var candidates: [(point: SIMD3<Double>, normal: SIMD3<Double>)] = []
        let samples = 400
        var index = 0
        for s in 0..<samples {
            let target = (Double(s) + 0.5) / Double(samples) * total
            while cumulated[index] < target { index += 1 }
            var u = (Double(s) * 0.7548776662466927).truncatingRemainder(dividingBy: 1)
            var v = (Double(s) * 0.5698402909980532).truncatingRemainder(dividingBy: 1)
            if u + v > 1 { u = 1 - u; v = 1 - v }
            let a = corner(valid[index], 0), b = corner(valid[index], 1), c = corner(valid[index], 2)
            candidates.append((a + (b - a) * u + (c - a) * v, simd_normalize(simd_cross(b - a, c - a))))
        }
        let centre = candidates.reduce(SIMD3<Double>.zero) { $0 + $1.point } / Double(samples)
        var next = candidates.indices.max { simd_distance(candidates[$0].point, centre) < simd_distance(candidates[$1].point, centre) } ?? 0
        var distance = [Double](repeating: .infinity, count: samples)
        var chosen: [(point: SIMD3<Double>, normal: SIMD3<Double>)] = []
        while chosen.count < min(count, samples) {
            chosen.append(candidates[next])
            for i in candidates.indices { distance[i] = min(distance[i], simd_distance(candidates[i].point, candidates[next].point)) }
            next = distance.indices.max { distance[$0] < distance[$1] } ?? 0
            if distance[next] <= 0 { break }
        }
        return chosen
    }

    /// Arrows of this load for a part of the given size [mm].
    func node(on mesh: STLMesh, span: Double) -> SCNNode {
        let group = SCNNode()
        group.name = "load-\(id.uuidString)"
        func add(_ direction: SIMD3<Double>, at point: SIMD3<Double>, normal: SIMD3<Double>, length: Double, color: NSColor) {
            guard simd_length(direction) > 1e-12 else { return }
            let unit = simd_normalize(direction)
            let arrow = PreviewAxisTriadView.arrow(direction: SIMD3<Float>(unit), color: color, length: CGFloat(length))
            // Pushing loads end on the face, pulling ones start there.
            let start = point - (simd_dot(unit, normal) < 1e-3 ? unit * length : .zero)
            arrow.position = SCNVector3(start.x, start.y, start.z)
            group.addChildNode(arrow)
        }
        switch kind {
        case .surface:
            let points = Self.spread(over: triangles, of: mesh, count: 12)
            for p in points { add(direction(at: p.point), at: p.point, normal: p.normal, length: max(span * 0.065, 1), color: .systemRed) }
            if points.isEmpty { add(direction, at: position, normal: normal, length: max(span * 0.065, 1), color: .systemRed) }
        case .point:
            add(direction, at: position, normal: normal, length: max(span * 0.13, 2), color: .systemRed)
            let ball = SCNSphere(radius: max(span * 0.008, 0.15))
            ball.firstMaterial = PreviewAxisTriadView.material(.systemRed)
            let node = SCNNode(geometry: ball)
            node.position = SCNVector3(position.x, position.y, position.z)
            group.addChildNode(node)
        case .moment:
            guard simd_length(direction) > 1e-12 else { break }
            let unit = simd_normalize(direction), length = max(span * 0.13, 2)
            let holder = SCNNode()
            holder.position = SCNVector3(position.x, position.y, position.z)
            holder.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: SIMD3<Float>(unit))
            holder.addChildNode(PreviewAxisTriadView.arrow(direction: SIMD3(0, 1, 0), color: .systemPurple, length: CGFloat(length)))
            let ring = SCNTorus(ringRadius: length * 0.3, pipeRadius: length * 0.022)
            ring.firstMaterial = PreviewAxisTriadView.material(.systemPurple)
            let ringNode = SCNNode(geometry: ring)
            ringNode.position.y = length * 0.45
            holder.addChildNode(ringNode)
            // Right-handed about +y: at +x the ring runs towards −z.
            let tip = SCNCone(topRadius: 0, bottomRadius: length * 0.07, height: length * 0.18)
            tip.firstMaterial = PreviewAxisTriadView.material(.systemPurple)
            let tipNode = SCNNode(geometry: tip)
            tipNode.position = SCNVector3(length * 0.3, length * 0.45, 0)
            tipNode.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: SIMD3<Float>(0, 0, -1))
            holder.addChildNode(tipNode)
            // Moments often act inside a bore: keep them visible through the part.
            holder.enumerateHierarchy { node, _ in
                node.renderingOrder = 100
                node.geometry?.materials.forEach { $0.readsFromDepthBuffer = false }
            }
            group.addChildNode(holder)
        }
        return group
    }
}

extension FEMSurfaceLoad {
    var isPointLoad: Bool { applicationRadiusMillimetres != nil }
    var typeTitle: String { isPointLoad ? L("Point load") : L("Surface load") }
    var typeSystemImage: String { isPointLoad ? "smallcircle.filled.circle" : "square.grid.3x3.fill" }

    /// Turns a surface load into a point load and back. The point is the picked
    /// point, or the middle of the face for a former surface load.
    mutating func setPointLoad(_ isPoint: Bool) {
        guard isPoint != isPointLoad else { return }
        applicationRadiusMillimetres = isPoint ? 2 : nil
        if isPoint, magnitudeKind == .pressurePascals {
            magnitude = magnitude * max(region.area, 0) * 1e-6
            magnitudeKind = .forceNewtons
        }
        // Follow the default name, keep the user's own.
        if name == L("Surface load"), isPoint { name = L("Point load") } else if name == L("Point load"), !isPoint { name = L("Surface load") }
    }
}

extension FEMAnalysisSettings {
    /// The automatic base clamp acts although the user defined where the part is held.
    var clampsBaseBesideSupports: Bool { autoFixMinZ && surfaceSupports.contains { $0.restraint == .fixed } }

    var loadMarkers: [GeometryVectorMarker] {
        let forces = surfaceLoads.map { load -> GeometryVectorMarker in
            let f = load.forceVectorNewtons(coordinateSystems: coordinateSystems)
            let system = load.direction == .localSystem ? coordinateSystems.first { $0.id == load.coordinateSystemID && $0.kind == .cylindrical } : nil
            return GeometryVectorMarker(
                id: load.id, kind: load.isPointLoad ? .point : .surface,
                position: SIMD3(load.region.centroidX, load.region.centroidY, load.region.centroidZ),
                direction: SIMD3(f.0, f.1, f.2),
                normal: SIMD3(load.region.normalX, load.region.normalY, load.region.normalZ),
                triangles: load.isPointLoad ? [] : load.region.triangleIndices,
                system: load.isPointLoad ? nil : system,
                localDirection: load.localDirection * (load.totalForceNewtons < 0 ? -1 : 1))
        }
        let moments = surfaceMoments.compactMap { moment -> GeometryVectorMarker? in
            guard let axis = moment.resolvedAxis(in: coordinateSystems) else { return nil }
            let centre = SIMD3(moment.region.centroidX, moment.region.centroidY, moment.region.centroidZ)
            // Beside the face, on the axis line.
            let position = axis.origin.map { $0 + axis.axis * simd_dot(centre - $0, axis.axis) } ?? centre
            return GeometryVectorMarker(id: moment.id, kind: .moment, position: position,
                                        direction: axis.axis * (moment.magnitudeNewtonMetres < 0 ? -1 : 1), normal: .zero)
        }
        return forces + moments
    }
}

/// Shown wherever loads and supports matter: a clamped base beside own
/// supports makes the part far too stiff and shortens every load path.
struct FEMBaseClampNotice: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        if model.femSettings.clampsBaseBesideSupports {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label("Besides your supports, the lowest layer of the part is clamped too (“Auto-fix min-Z nodes”). The part then stands on the floor: stresses look too low, and Topo-Opt guides the load to the floor instead of to your support.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Use my supports only") {
                    model.femSettings.autoFixMinZ = false
                    model.persistFEMSettingsToManifest()
                    model.statusMessage = L("The base is no longer clamped. Mesh and solve the FEM case again.")
                }
                .disabled(model.isComputeBusy || model.isFEMSimulationRunning)
            }
        }
    }
}
