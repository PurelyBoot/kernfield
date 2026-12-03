import Foundation

/// Model-space edges in winding order. Even edges measure width, odd edges height.
enum CADSketchRectangleGeometry {
    static func edge(_ index: Int, of feature: CADFeature) -> (SIMD2<Double>, SIMD2<Double>) {
        let width = feature.parameters["width"] ?? 80, height = feature.parameters["height"] ?? 45
        let angle = (feature.parameters["angle"] ?? 0) * .pi/180
        let center = SIMD2(feature.parameters["x"] ?? 0, feature.parameters["y"] ?? 0)
        let corners = [SIMD2(-width/2,-height/2),SIMD2(width/2,-height/2),SIMD2(width/2,height/2),SIMD2(-width/2,height/2)]
        func transform(_ p: SIMD2<Double>) -> SIMD2<Double> {
            center + SIMD2(p.x*cos(angle)-p.y*sin(angle), p.x*sin(angle)+p.y*cos(angle))
        }
        let i = ((index % 4)+4)%4
        return (transform(corners[i]),transform(corners[(i+1)%4]))
    }
    static func distance(_ point: SIMD2<Double>, to edge: (SIMD2<Double>, SIMD2<Double>)) -> Double {
        let v = edge.1-edge.0, p = point-edge.0
        let squared = v.x*v.x+v.y*v.y
        let t = squared > 0 ? min(1,max(0,(p.x*v.x+p.y*v.y)/squared)) : 0
        let delta = p-v*t
        return hypot(delta.x,delta.y)
    }
}
