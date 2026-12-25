//
//  PreviewBoxes.swift
//  Kernfield - Open Engineering Workbench
//
//  Boxes drawn over the 3D geometry. The selected box has a handle on every
//  face that can be dragged with the mouse.
//

import AppKit
import SceneKit
import simd

struct PreviewBox: Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var minimum: SIMD3<Double>
    var maximum: SIMD3<Double>
    var isSelected = false
}

@MainActor
final class PreviewBoxLayer {
    private let root = SCNNode()
    private var shown: [PreviewBox] = []
    private var drag: (id: UUID, axis: Int, isMaximum: Bool, box: PreviewBox)?
    var onChange: ((PreviewBox) -> Void)?

    static let handlePrefix = "box-handle-"

    func update(_ boxes: [PreviewBox], in scene: SCNScene) {
        if root.parent !== scene.rootNode { scene.rootNode.addChildNode(root) }
        guard boxes != shown else { return }
        shown = boxes
        root.childNodes.forEach { $0.removeFromParentNode() }
        for box in boxes { root.addChildNode(Self.node(box)) }
    }

    private static func node(_ box: PreviewBox) -> SCNNode {
        let size = box.maximum - box.minimum, centre = (box.minimum + box.maximum) / 2
        let color: NSColor = box.isSelected ? .systemOrange : .systemTeal
        let solid = SCNBox(width: size.x, height: size.y, length: size.z, chamferRadius: 0)
        let fill = SCNMaterial()
        fill.diffuse.contents = color.withAlphaComponent(box.isSelected ? 0.18 : 0.10)
        fill.lightingModel = .constant
        fill.isDoubleSided = true
        fill.writesToDepthBuffer = false
        fill.blendMode = .alpha
        solid.materials = [fill]
        let node = SCNNode(geometry: solid)
        node.position = SCNVector3(centre.x, centre.y, centre.z)
        node.renderingOrder = 20
        node.name = "box"

        let h = size / 2
        let corners = (0..<8).map { SCNVector3($0 & 1 == 0 ? -h.x : h.x, $0 & 2 == 0 ? -h.y : h.y, $0 & 4 == 0 ? -h.z : h.z) }
        let edges: [UInt16] = [0, 1, 2, 3, 4, 5, 6, 7, 0, 2, 1, 3, 4, 6, 5, 7, 0, 4, 1, 5, 2, 6, 3, 7]
        let outline = SCNGeometry(sources: [SCNGeometrySource(vertices: corners)], elements: [SCNGeometryElement(indices: edges, primitiveType: .line)])
        let line = SCNMaterial()
        line.diffuse.contents = color
        line.lightingModel = .constant
        outline.materials = [line]
        node.addChildNode(SCNNode(geometry: outline))

        if box.isSelected {
            let ball = SCNSphere(radius: max(size.max() * 0.022, 1e-6))
            ball.segmentCount = 16
            let material = SCNMaterial()
            material.diffuse.contents = NSColor.systemOrange
            material.lightingModel = .constant
            material.readsFromDepthBuffer = false
            ball.materials = [material]
            for axis in 0..<3 {
                for isMaximum in [false, true] {
                    var p = SIMD3<Double>()
                    p[axis] = isMaximum ? h[axis] : -h[axis]
                    let handle = SCNNode(geometry: ball)
                    handle.position = SCNVector3(p.x, p.y, p.z)
                    handle.renderingOrder = 30
                    handle.name = "\(handlePrefix)\(box.id.uuidString)|\(axis)|\(isMaximum ? 1 : 0)"
                    node.addChildNode(handle)
                }
            }
        }
        return node
    }

    /// True when the click hit a handle; the camera then stays where it is.
    func beginDrag(in view: SCNView, at point: CGPoint) -> Bool {
        let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .rootNode: root])
        guard let name = hits.lazy.compactMap(\.node.name).first(where: { $0.hasPrefix(Self.handlePrefix) }) else { return false }
        let parts = name.dropFirst(Self.handlePrefix.count).split(separator: "|")
        guard parts.count == 3, let id = UUID(uuidString: String(parts[0])), let axis = Int(parts[1]), let box = shown.first(where: { $0.id == id }) else { return false }
        drag = (id, axis, parts[2] == "1", box)
        return true
    }

    /// False when no handle is held.
    func continueDrag(in view: SCNView, to point: CGPoint) -> Bool {
        guard let drag else { return false }
        let near = view.unprojectPoint(SCNVector3(point.x, point.y, 0)), far = view.unprojectPoint(SCNVector3(point.x, point.y, 1))
        let origin = SIMD3<Double>(Double(near.x), Double(near.y), Double(near.z))
        let ray = SIMD3<Double>(Double(far.x), Double(far.y), Double(far.z)) - origin
        if let box = Self.moved(drag.box, axis: drag.axis, isMaximum: drag.isMaximum, rayOrigin: origin, rayDirection: ray) { onChange?(box) }
        return true
    }

    func endDrag() -> Bool {
        defer { drag = nil }
        return drag != nil
    }

    /// The box with one face moved to the point of its axis closest to the mouse ray.
    nonisolated static func moved(_ box: PreviewBox, axis: Int, isMaximum: Bool, rayOrigin: SIMD3<Double>, rayDirection: SIMD3<Double>) -> PreviewBox? {
        guard simd_length(rayDirection) > 0 else { return nil }
        let d = simd_normalize(rayDirection)
        var e = SIMD3<Double>()
        e[axis] = 1
        let along = simd_dot(d, e), denominator = 1 - along * along
        // Looking straight along the axis gives no usable position.
        guard denominator > 1e-3 else { return nil }
        let w = (box.minimum + box.maximum) / 2 - rayOrigin
        let shift = (along * simd_dot(w, d) - simd_dot(w, e)) / denominator
        let target = (box.minimum[axis] + box.maximum[axis]) / 2 + shift
        guard target.isFinite else { return nil }
        let least = (box.maximum - box.minimum).max() * 0.01
        // Steps that read well: a five-hundredth of the box, rounded to 1, 2 or 5.
        let raw = (box.maximum - box.minimum).max() / 500, power = pow(10, log10(raw).rounded(.down))
        let step = [1, 2, 5, 10].map { $0 * power }.first { $0 >= raw } ?? raw
        let snapped = (target / step).rounded() * step
        var out = box
        if isMaximum { out.maximum[axis] = max(snapped, box.minimum[axis] + least) } else { out.minimum[axis] = min(snapped, box.maximum[axis] - least) }
        return out
    }
}
