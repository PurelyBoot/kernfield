//
//  PreviewAxisTriadView.swift
//  Kernfield - Open Engineering Workbench
//
//  Small coordinate-system overlay (X red, Y green, Z blue) that mirrors the
//  orientation of a main SceneKit camera. Clicks pass through to the viewer.
//

import AppKit
import SceneKit

final class PreviewAxisTriadView: SCNView {
    private let cameraNode = SCNNode()

    init(triadFrame frame: NSRect) {
        super.init(frame: frame, options: nil)
        backgroundColor = .clear
        antialiasingMode = .multisampling4X
        autoenablesDefaultLighting = false
        allowsCameraControl = false
        let scene = SCNScene()
        self.scene = scene

        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = 1.45
        camera.zNear = 0.1
        camera.zFar = 20
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode

        let axes: [(String, SIMD3<Float>, NSColor)] = [
            ("X", SIMD3(1, 0, 0), .systemRed),
            ("Y", SIMD3(0, 1, 0), .systemGreen),
            ("Z", SIMD3(0, 0, 1), .systemBlue)
        ]
        for (name, direction, color) in axes {
            scene.rootNode.addChildNode(Self.arrow(direction: direction, color: color, length: 0.85))
            let label = Self.label(name, color: color)
            label.simdPosition = direction * 1.12
            scene.rootNode.addChildNode(label)
        }
        let origin = SCNNode(geometry: SCNSphere(radius: 0.06))
        origin.geometry?.firstMaterial = Self.material(.secondaryLabelColor)
        scene.rootNode.addChildNode(origin)
        sync(direction: SIMD3(-1.25, -1.3, 0.85), up: SIMD3(0, 0, 1))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Coordinate system: X red, Y green, Z blue"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { false }
    /// Purely informative: let orbit and pick events reach the viewer below.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Places the triad camera like the main camera: same direction and up vector.
    func sync(direction: SIMD3<Double>, up: SIMD3<Double>) {
        guard simd_length(direction) > 1e-12 else { return }
        let d = simd_normalize(direction)
        cameraNode.position = SCNVector3(d.x * 5, d.y * 5, d.z * 5)
        cameraNode.look(at: SCNVector3Zero, up: SCNVector3(up.x, up.y, up.z), localFront: SCNVector3(0, 0, -1))
    }

    static func material(_ color: NSColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = color.usingColorSpace(.sRGB) ?? color
        material.lightingModel = .constant
        return material
    }

    /// Arrow along `direction` from the origin (shaft + cone), local +Y turned onto it.
    static func arrow(direction: SIMD3<Float>, color: NSColor, length: CGFloat, radius: CGFloat? = nil) -> SCNNode {
        let r = radius ?? length * 0.045
        let group = SCNNode()
        let shaft = SCNCylinder(radius: r, height: length * 0.75)
        shaft.firstMaterial = material(color)
        let shaftNode = SCNNode(geometry: shaft)
        shaftNode.position.y = length * 0.375
        group.addChildNode(shaftNode)
        let tip = SCNCone(topRadius: 0, bottomRadius: r * 2.4, height: length * 0.25)
        tip.firstMaterial = material(color)
        let tipNode = SCNNode(geometry: tip)
        tipNode.position.y = length * 0.875
        group.addChildNode(tipNode)
        if simd_length(direction) > 1e-9 {
            group.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(direction))
        }
        return group
    }

    private static func label(_ text: String, color: NSColor) -> SCNNode {
        let geometry = SCNText(string: text, extrusionDepth: 0)
        geometry.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        geometry.flatness = 0.2
        geometry.firstMaterial = material(color)
        let node = SCNNode(geometry: geometry)
        let (minB, maxB) = node.boundingBox
        node.pivot = SCNMatrix4MakeTranslation((minB.x + maxB.x) / 2, (minB.y + maxB.y) / 2, 0)
        node.scale = SCNVector3(0.032, 0.032, 0.032)
        let holder = SCNNode()
        holder.addChildNode(node)
        holder.constraints = [SCNBillboardConstraint()]
        return holder
    }
}
