import Foundation
import simd

enum CADSketchProjection {
    /// Local sketch (u,v,w) → world. Matches OpenCASCADE `sketchPoint` + normal offset.
    /// Basis: u → first plane axis, v → second, w → sketch normal.
    static func world(_ p: SIMD3<Double>, plane: CADSketchPlane) -> SIMD3<Double> {
        switch plane {
        case .xy: return p
        case .xz: return SIMD3(p.x, -p.z, p.y)
        case .yz: return SIMD3(p.z, p.x, p.y)
        }
    }

    static func project(_ p: SIMD3<Double>, plane: CADSketchPlane) -> SIMD2<Double> {
        switch plane {
        case .xy: return SIMD2(p.x, p.y)
        case .xz: return SIMD2(p.x, p.z)
        case .yz: return SIMD2(p.y, p.z)
        }
    }

    /// Orthonormal sketch axes (U, V, N) for SceneKit node orientation — same mapping as `world`.
    static func basis(plane: CADSketchPlane) -> (u: SIMD3<Double>, v: SIMD3<Double>, n: SIMD3<Double>) {
        switch plane {
        case .xy: return (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1))
        case .xz: return (SIMD3(1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, -1, 0))
        case .yz: return (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0))
        }
    }
    static func edges(of feature: CADFeature, document: CADPartDocument) -> [(SIMD3<Double>,SIMD3<Double>)] {
        var corners: [SIMD3<Double>] = []
        if feature.kind == .box {
            let x = feature.parameters["x"] ?? 0, y = feature.parameters["y"] ?? 0, z = feature.parameters["z"] ?? 0
            let w = feature.parameters["length"] ?? 100, h = feature.parameters["width"] ?? 50, depth = feature.parameters["height"] ?? 20
            for level in [0.0,depth] { for p in [SIMD2(-w/2,-h/2),SIMD2(w/2,-h/2),SIMD2(w/2,h/2),SIMD2(-w/2,h/2)] { corners.append(SIMD3(x+p.x,y+p.y,z+level)) } }
        } else if feature.kind == .sketchExtrude, let id = feature.profileFeatureID,
                  let profile = document.features.first(where: { $0.id == id && $0.kind == .sketchRectangle }) {
            let plane = profile.sketchPlane ?? .xy
            let offset = profile.workplaneOffset
            for level in [0.0,feature.parameters["length"] ?? 50] {
                for i in 0..<4 {
                    let p = CADSketchRectangleGeometry.edge(i,of:profile).0
                    corners.append(world(SIMD3(p.x, p.y, offset + level), plane: plane))
                }
            }
        }
        guard corners.count == 8 else { return [] }
        return [(0,1),(1,2),(2,3),(3,0),(4,5),(5,6),(6,7),(7,4),(0,4),(1,5),(2,6),(3,7)].map { (corners[$0.0],corners[$0.1]) }
    }
    static func refresh(_ document: inout CADPartDocument) {
        let original = document
        for i in document.features.indices {
            let f = document.features[i]
            guard f.kind == .sketchLine, let sourceID = f.sourceFeatureID, let raw = f.parameters["projectedEdge"], raw.isFinite,
                  let source = original.features.first(where: { $0.id == sourceID }), raw >= 0 && raw < 12 else { continue }
            let edges = edges(of:source,document:original), index = Int(raw)
            guard edges.indices.contains(index) else { continue }
            let a = project(edges[index].0,plane:f.sketchPlane ?? .xy), b = project(edges[index].1,plane:f.sketchPlane ?? .xy)
            document.features[i].parameters["x1"] = a.x; document.features[i].parameters["y1"] = a.y
            document.features[i].parameters["x2"] = b.x; document.features[i].parameters["y2"] = b.y
        }
    }
}
