import AppKit
import SceneKit

/// Fusion-style orientation cube for the CAD viewport. It mirrors the main
/// camera's orientation; clicking a face, edge or corner turns the main view
/// to that direction. The world is Z-up and "Front" looks along +Y.
final class CADViewCubeView: SCNView {
    /// Called with the view direction (from target towards the camera).
    var onPickDirection: ((SIMD3<Double>) -> Void)?
    private let cameraNode = SCNNode()
    private let cube = SCNNode()
    private var hovered: SCNNode?

    init(cubeFrame frame: NSRect) {
        super.init(frame: frame, options: nil)
        backgroundColor = .clear
        antialiasingMode = .multisampling4X
        autoenablesDefaultLighting = false
        allowsCameraControl = false
        let scene = SCNScene()
        self.scene = scene

        cameraNode.camera = SCNCamera()
        cameraNode.camera?.usesOrthographicProjection = true
        cameraNode.camera?.orthographicScale = 1.75
        cameraNode.camera?.zNear = 0.1
        cameraNode.camera?.zFar = 20
        scene.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode

        let box = SCNBox(width: 1.6, height: 1.6, length: 1.6, chamferRadius: 0.12)
        // SCNBox material order: +Z, +X, −Z, −X, +Y, −Y. The node is turned so
        // that box +Y is world +Z (top) and box +Z is world −Y (front).
        box.materials = [L("Front"), L("Right"), L("Rear"), L("Left"), L("Top"), L("Bottom")].map(Self.faceMaterial)
        cube.geometry = box
        cube.eulerAngles.x = .pi / 2
        cube.name = "view-cube"
        scene.rootNode.addChildNode(cube)

        // Small axis triad at the cube's lower corner, like Fusion.
        for (direction, color) in [(SCNVector3(1, 0, 0), NSColor.systemRed), (SCNVector3(0, 1, 0), NSColor.systemGreen), (SCNVector3(0, 0, 1), NSColor.systemBlue)] {
            let axis = SCNCylinder(radius: 0.025, height: 1.0)
            let material = SCNMaterial(); material.lightingModel = .constant; material.diffuse.contents = color
            axis.materials = [material]
            let node = SCNNode(geometry: axis)
            let origin = SCNVector3(-0.85, -0.85, -0.85)
            node.position = SCNVector3(origin.x + direction.x * 0.5, origin.y + direction.y * 0.5, origin.z + direction.z * 0.5)
            node.look(at: SCNVector3(origin.x + direction.x, origin.y + direction.y, origin.z + direction.z), up: SCNVector3(0, 0, 1), localFront: SCNVector3(0, 1, 0))
            scene.rootNode.addChildNode(node)
        }

        let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light?.type = .ambient; ambient.light?.intensity = 650
        scene.rootNode.addChildNode(ambient)
        let key = SCNNode(); key.light = SCNLight(); key.light?.type = .directional; key.light?.intensity = 500
        cameraNode.addChildNode(key)
        sync(direction: SIMD3(0.58, -0.47, 0.67), up: SIMD3(0, 0, 1))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Places the cube camera like the main camera: same direction and up vector.
    func sync(direction: SIMD3<Double>, up: SIMD3<Double>) {
        let d = simd_normalize(direction)
        cameraNode.position = SCNVector3(d.x * 5, d.y * 5, d.z * 5)
        cameraNode.look(at: SCNVector3Zero, up: SCNVector3(up.x, up.y, up.z), localFront: SCNVector3(0, 0, -1))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]).first(where: { $0.node === cube }) else { return }
        onPickDirection?(Self.snappedDirection(SIMD3(Double(hit.worldCoordinates.x), Double(hit.worldCoordinates.y), Double(hit.worldCoordinates.z))))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hovering = hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]).contains { $0.node === cube }
        cube.geometry?.materials.forEach { $0.emission.contents = hovering ? NSColor.systemBlue.withAlphaComponent(0.12) : NSColor.black }
        if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        cube.geometry?.materials.forEach { $0.emission.contents = NSColor.black }
        NSCursor.arrow.set()
    }

    /// Faces, edges and corners: each coordinate near the cube surface snaps to ±1.
    static func snappedDirection(_ point: SIMD3<Double>) -> SIMD3<Double> {
        let limit = max(abs(point.x), abs(point.y), abs(point.z), 1e-9)
        let scaled = point / limit
        func snap(_ value: Double) -> Double { value > 0.55 ? 1 : (value < -0.55 ? -1 : 0) }
        let direction = SIMD3(snap(scaled.x), snap(scaled.y), snap(scaled.z))
        return direction == .zero ? SIMD3(0, -1, 0) : direction
    }

    /// Up vector for a view direction: Z-up, except when looking straight along Z.
    static func upVector(for direction: SIMD3<Double>) -> SIMD3<Double> {
        let d = simd_normalize(direction)
        return abs(d.z) > 0.99 ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1)
    }

    private static func faceMaterial(_ title: String) -> SCNMaterial {
        let size = NSSize(width: 256, height: 256)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedWhite: 0.93, alpha: 1).setFill()
            rect.fill()
            NSColor(calibratedWhite: 0.55, alpha: 1).setStroke()
            let border = NSBezierPath(rect: rect.insetBy(dx: 3, dy: 3)); border.lineWidth = 6; border.stroke()
            let style = NSMutableParagraphStyle(); style.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: title.count > 6 ? 44 : 54, weight: .semibold),
                .foregroundColor: NSColor(calibratedWhite: 0.22, alpha: 1),
                .paragraphStyle: style
            ]
            let text = NSAttributedString(string: title.uppercased(), attributes: attributes)
            let height = text.size().height
            text.draw(in: NSRect(x: 0, y: (rect.height - height) / 2, width: rect.width, height: height))
            return true
        }
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.lightingModel = .lambert
        return material
    }
}
