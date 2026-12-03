import AppKit
import SceneKit
import SwiftUI

/// Section analysis plane: everything with dot(p, normal) > offset is hidden.
struct CADSectionPlane: Equatable, Sendable {
    var normal: SIMD3<Double>
    var offset: Double
}

/// A closed sketch region picked in the viewport or the sketch editor.
struct CADProfileSelection: Hashable, Sendable {
    var plane: CADSketchPlane
    var seed: CADPoint2D
    /// Workplane offset along the plane normal (sketches on body faces).
    var offset: Double = 0
}

/// Native, lit viewport for the parametric feature document. Bodies come from
/// the evaluated B-rep preview when it exists, so fillets, chamfers and cuts look
/// exactly as exported; without Gmsh a lightweight primitive preview is shown.
struct CADSceneView: NSViewRepresentable {
    let document: CADPartDocument
    let preview: CADBRepPreview?
    let previewVersion: Int
    let selectedFeatureID: UUID?
    let selectedEdges: [CADEdgeReference]
    let selectedProfiles: Set<CADProfileSelection>
    let selectedPlane: CADSketchPlane?
    let viewpoint: CADViewpoint
    let measurementActive: Bool
    /// Section analysis: points with dot(p, normal) > offset are cut away.
    var section: CADSectionPlane? = nil
    /// While Revolve waits for an axis, clicks on the origin axes win over bodies.
    var prefersAxes = false
    var selectedFaces: [CADFaceReference] = []
    let onFeaturePicked: (UUID) -> Void
    let onTopologyPicked: (CADTopologySelection) -> Void
    let onPointPicked: (UUID, SIMD3<Double>) -> Void
    var onEdgePicked: (CADBRepPreview.Edge, Bool) -> Void = { _, _ in }
    var onProfilePicked: (CADProfileSelection, Bool) -> Void = { _, _ in }
    /// 1 = X, 2 = Y, 3 = Z origin axis.
    var onAxisPicked: (Int) -> Void = { _ in }
    var onEmptyPicked: () -> Void = {}
    var onFacePicked: (CADBRepPreview.Face, Bool) -> Void = { _, _ in }

    /// SceneKit transforms local points as row vectors (translation is m41...m43).
    /// Its matrix rows therefore hold the local sketch axes in world coordinates.
    static func sketchTransform(for plane: CADSketchPlane, offset: Double = 0) -> SCNMatrix4 {
        let b = CADSketchProjection.basis(plane: plane)
        let origin = b.n * offset
        return SCNMatrix4(
            m11: CGFloat(b.u.x), m12: CGFloat(b.u.y), m13: CGFloat(b.u.z), m14: 0,
            m21: CGFloat(b.v.x), m22: CGFloat(b.v.y), m23: CGFloat(b.v.z), m24: 0,
            m31: CGFloat(b.n.x), m32: CGFloat(b.n.y), m33: CGFloat(b.n.z), m34: 0,
            m41: CGFloat(origin.x), m42: CGFloat(origin.y), m43: CGFloat(origin.z), m44: 1
        )
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PreviewHostNSView {
        let host = PreviewHostNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let view = host.scnView
        view.scene = SCNScene()
        view.backgroundColor = .controlBackgroundColor
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitArcball
        view.defaultCameraController.automaticTarget = false
        view.defaultCameraController.minimumVerticalAngle = -89
        view.defaultCameraController.maximumVerticalAngle = 89
        view.defaultCameraController.inertiaEnabled = true
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60
        view.pickEnabled = true
        view.picksOnClickOnly = true
        context.coordinator.setup(view)
        context.coordinator.installViewCube(in: host, view: view)
        view.onPick = { [weak coordinator = context.coordinator] scnView, point in
            coordinator?.pick(in: scnView, at: point)
        }
        sync(context.coordinator)
        context.coordinator.update(in: view, view: self)
        return host
    }

    func updateNSView(_ host: PreviewHostNSView, context: Context) {
        sync(context.coordinator)
        context.coordinator.update(in: host.scnView, view: self)
    }

    private func sync(_ coordinator: Coordinator) {
        coordinator.onFeaturePicked = onFeaturePicked
        coordinator.onTopologyPicked = onTopologyPicked
        coordinator.onPointPicked = onPointPicked
        coordinator.onEdgePicked = onEdgePicked
        coordinator.onProfilePicked = onProfilePicked
        coordinator.onFacePicked = onFacePicked
        coordinator.onEmptyPicked = onEmptyPicked
        coordinator.onAxisPicked = onAxisPicked
    }

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        var onFeaturePicked: ((UUID) -> Void)?
        var onTopologyPicked: ((CADTopologySelection) -> Void)?
        var onPointPicked: ((UUID, SIMD3<Double>) -> Void)?
        var onEdgePicked: ((CADBRepPreview.Edge, Bool) -> Void)?
        var onProfilePicked: ((CADProfileSelection, Bool) -> Void)?
        var onFacePicked: ((CADBRepPreview.Face, Bool) -> Void)?
        /// Body index of every B-rep body node, for face lookup by triangle.
        private var bodyIndexByNode: [ObjectIdentifier: Int] = [:]
        var onEmptyPicked: (() -> Void)?
        var onAxisPicked: ((Int) -> Void)?
        private var sceneKey = ""
        private var fittedPreviewBounds: [Double]?
        private var selectionKey = ""
        private var selectedFeatureID: UUID?
        private var appliedViewpoint: CADViewpoint?
        private var measurementActive = false
        private var prefersAxes = false
        private var section: CADSectionPlane?
        /// Materials that honour the section plane; updated without a rebuild.
        private var clippedMaterials: [SCNMaterial] = []
        private var preview: CADBRepPreview?
        private var profileSelections: [String: CADProfileSelection] = [:]
        private weak var mainView: SCNView?
        private weak var viewCube: CADViewCubeView?

        /// Orientation cube and home button in the top-right corner.
        func installViewCube(in host: NSView, view: SCNView) {
            mainView = view
            view.delegate = self
            let size: CGFloat = 112
            let cube = CADViewCubeView(cubeFrame: NSRect(x: host.bounds.width - size - 10, y: host.bounds.height - size - 8, width: size, height: size))
            cube.autoresizingMask = [.minXMargin, .minYMargin]
            cube.onPickDirection = { [weak self] direction in self?.orient(towards: direction) }
            host.addSubview(cube)
            viewCube = cube
            let home = NSButton(image: NSImage(systemSymbolName: "house", accessibilityDescription: L("Home view")) ?? NSImage(), target: self, action: #selector(goHome))
            home.bezelStyle = .regularSquare
            home.isBordered = false
            home.toolTip = L("Home view")
            home.frame = NSRect(x: host.bounds.width - size - 14, y: host.bounds.height - 30, width: 22, height: 22)
            home.autoresizingMask = [.minXMargin, .minYMargin]
            host.addSubview(home)
        }

        @objc private func goHome() { orient(towards: SIMD3(0.58, -0.47, 0.67)) }

        /// Turns the camera around its orbit target to look from `direction`.
        func orient(towards direction: SIMD3<Double>) {
            guard let view = mainView, let camera = view.pointOfView else { return }
            let target = view.defaultCameraController.target
            let offset = SIMD3<Double>(Double(camera.position.x - target.x), Double(camera.position.y - target.y), Double(camera.position.z - target.z))
            let distance = max(simd_length(offset), 50)
            let d = simd_normalize(direction) * distance
            let up = CADViewCubeView.upVector(for: direction)
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.35
            camera.position = SCNVector3(CGFloat(target.x) + CGFloat(d.x), CGFloat(target.y) + CGFloat(d.y), CGFloat(target.z) + CGFloat(d.z))
            camera.look(at: target, up: SCNVector3(up.x, up.y, up.z), localFront: SCNVector3(0, 0, -1))
            SCNTransaction.commit()
            view.defaultCameraController.target = target
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let camera = renderer.pointOfView, let view = renderer as? SCNView else { return }
            let target = view.defaultCameraController.target
            let p = camera.presentation.worldPosition, up = camera.presentation.worldUp
            let direction = SIMD3<Double>(Double(p.x - target.x), Double(p.y - target.y), Double(p.z - target.z))
            let upVector = SIMD3<Double>(Double(up.x), Double(up.y), Double(up.z))
            guard simd_length(direction) > 1e-9 else { return }
            DispatchQueue.main.async { [weak self] in self?.viewCube?.sync(direction: direction, up: upVector) }
        }

        func setup(_ view: SCNView) {
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.camera?.zNear = 0.01
            camera.camera?.zFar = 100_000
            camera.position = SCNVector3(180, 145, 210)
            view.scene?.rootNode.addChildNode(camera)
            view.pointOfView = camera

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 1_050
            key.eulerAngles = SCNVector3(-0.7, 0.65, 0)
            camera.addChildNode(key)

            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .omni
            fill.light?.intensity = 370
            fill.position = SCNVector3(-160, 100, 160)
            view.scene?.rootNode.addChildNode(fill)

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 300
            ambient.light?.color = NSColor(calibratedWhite: 0.8, alpha: 1)
            view.scene?.rootNode.addChildNode(ambient)
        }

        func update(in scnView: SCNView, view: CADSceneView) {
            selectedFeatureID = view.selectedFeatureID
            measurementActive = view.measurementActive
            prefersAxes = view.prefersAxes
            preview = view.preview
            section = view.section
            let key = "\(view.document.hiddenFeatureIDs)-\(view.document.features)-\(view.selectedPlane?.rawValue ?? "none")-\(view.previewVersion)-\(view.preview == nil)"
            let selection = "\(view.selectedEdges)-\(view.selectedFaces)-\(view.selectedProfiles.map { "\($0.plane.rawValue)\($0.offset)\($0.seed.x),\($0.seed.y)" }.sorted())"
            if key != sceneKey {
                let first = sceneKey.isEmpty
                sceneKey = key
                selectionKey = ""
                rebuild(in: scnView, view: view)
                let bounds = preview?.boundingBox.map {
                    [$0.min.x, $0.min.y, $0.min.z, $0.max.x, $0.max.y, $0.max.z]
                }
                if first || bounds != fittedPreviewBounds {
                    fit(scnView, viewpoint: view.viewpoint)
                    fittedPreviewBounds = bounds
                }
            }
            if selection != selectionKey {
                selectionKey = selection
                rebuildSelection(in: scnView, view: view)
            }
            if appliedViewpoint != view.viewpoint { fit(scnView, viewpoint: view.viewpoint) }
            updateSelection(in: scnView)
            applySection()
        }

        private func applySection() {
            let plane = section.map { SCNVector4($0.normal.x, $0.normal.y, $0.normal.z, $0.offset) } ?? SCNVector4(0, 0, 1, 1e9)
            let value = NSValue(scnVector4: plane)
            clippedMaterials.forEach { $0.setValue(value, forKey: "kfPlane") }
            guard let root = mainView?.scene?.rootNode else { return }
            root.enumerateChildNodes { node, _ in
                if node.name == "cad-section-cap" { node.isHidden = section == nil }
            }
        }

        private func isCutAway(_ point: SCNVector3) -> Bool {
            guard let section else { return false }
            return section.normal.x * Double(point.x) + section.normal.y * Double(point.y) + section.normal.z * Double(point.z) > section.offset
        }

        /// Discards fragments beyond the section plane (world space).
        static let sectionShader = """
        #pragma arguments
        float4 kfPlane;
        #pragma body
        float3 kfWorld = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        if (dot(kfWorld, kfPlane.xyz) > kfPlane.w) { discard_fragment(); }
        """

        private func clipped(_ material: SCNMaterial) -> SCNMaterial {
            material.shaderModifiers = [.surface: Self.sectionShader]
            material.setValue(NSValue(scnVector4: SCNVector4(0, 0, 1, 1e9)), forKey: "kfPlane")
            clippedMaterials.append(material)
            return material
        }

        func pick(in view: SCNView, at point: CGPoint) {
            let additive = NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.command)
            if !measurementActive, let edge = nearestEdge(in: view, to: point), edge.distance < 7 {
                onEdgePicked?(edge.edge, additive)
                return
            }
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .sortResults: true])
                .filter { !isCutAway($0.worldCoordinates) || ($0.node.name ?? "").hasPrefix("cad-axis:") }
            if prefersAxes, let axisHit = hits.first(where: { ($0.node.name ?? "").hasPrefix("cad-axis:") }),
               let axis = Int((axisHit.node.name ?? "").dropFirst("cad-axis:".count)) {
                onAxisPicked?(axis)
                return
            }
            for hit in hits {
                var node: SCNNode? = hit.node
                while let current = node {
                    if let name = current.name, name.hasPrefix("cad-axis:"), let axis = Int(name.dropFirst("cad-axis:".count)) {
                        onAxisPicked?(axis)
                        return
                    }
                    if let name = current.name, name.hasPrefix("cad-profile:"), let selection = profileSelections[name] {
                        onProfilePicked?(selection, additive)
                        return
                    }
                    if let name = current.name, name.hasPrefix("cad-feature:"), let id = UUID(uuidString: String(name.dropFirst("cad-feature:".count))) {
                        onFeaturePicked?(id)
                        if !measurementActive, let preview, let body = bodyIndexByNode[ObjectIdentifier(hit.node)],
                           let face = preview.face(body: body, triangle: hit.faceIndex) {
                            onFacePicked?(face, additive)
                        }
                        let n = hit.localNormal
                        let axis = abs(n.x) >= abs(n.y) && abs(n.x) >= abs(n.z) ? "x" : (abs(n.y) >= abs(n.z) ? "y" : "z")
                        let sign = (axis == "x" ? n.x : axis == "y" ? n.y : n.z) >= 0 ? "+" : "-"
                        onTopologyPicked?(CADTopologySelection(featureID: id, topologyID: "face:\(axis)\(sign)", title: L("Face \(axis.uppercased())\(sign)")))
                        if measurementActive {
                            let p = hit.worldCoordinates
                            onPointPicked?(id, SIMD3(Double(p.x), Double(p.y), Double(p.z)))
                        }
                        return
                    }
                    node = current.parent
                }
            }
            onEmptyPicked?()
        }

        /// Screen-space distance to the B-rep edges; thin lines are hard to hit-test.
        private func nearestEdge(in view: SCNView, to point: CGPoint) -> (edge: CADBRepPreview.Edge, distance: CGFloat)? {
            guard let preview else { return nil }
            var best: (CADBRepPreview.Edge, CGFloat)?
            for edge in preview.edges {
                var k = 0
                while k + 1 < edge.segments.count {
                    let a = view.projectPoint(SCNVector3(edge.segments[k].x, edge.segments[k].y, edge.segments[k].z))
                    let b = view.projectPoint(SCNVector3(edge.segments[k + 1].x, edge.segments[k + 1].y, edge.segments[k + 1].z))
                    k += 2
                    guard a.z > 0, a.z < 1, b.z > 0, b.z < 1 else { continue }
                    let d = distance(point, CGPoint(x: a.x, y: a.y), CGPoint(x: b.x, y: b.y))
                    if d < (best?.1 ?? .infinity) { best = (edge, d) }
                }
            }
            return best.map { ($0.0, $0.1) }
        }

        private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            let t = lengthSquared > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared)) : 0
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }

        private func rebuild(in view: SCNView, view state: CADSceneView) {
            guard let root = view.scene?.rootNode else { return }
            clippedMaterials = []
            root.childNodes.filter { $0.name == "cad-content" }.forEach { $0.removeFromParentNode() }
            let content = SCNNode(); content.name = "cad-content"; root.addChildNode(content)
            addGrid(to: content)
            addOriginAxes(to: content)
            if let selectedPlane = state.selectedPlane { addPlane(selectedPlane, to: content) }
            let document = state.document

            bodyIndexByNode = [:]
            if let preview = state.preview {
                for (bodyIndex, body) in preview.bodies.enumerated() where body.featureID.map({ !document.hiddenFeatureIDs.contains($0) }) ?? true {
                    let node = bodyNode(body)
                    bodyIndexByNode[ObjectIdentifier(node)] = bodyIndex
                    if let id = body.featureID { node.name = "cad-feature:\(id.uuidString)" }
                    content.addChildNode(node)
                    // Section cap: the inside of the solid seen through the cut,
                    // drawn as a flat surface in the cut colour.
                    if let geometry = node.geometry?.copy() as? SCNGeometry {
                        let cap = SCNMaterial()
                        cap.lightingModel = .constant
                        cap.diffuse.contents = NSColor(calibratedRed: 0.86, green: 0.36, blue: 0.24, alpha: 1)
                        cap.cullMode = .front
                        geometry.materials = [clipped(cap)]
                        let capNode = SCNNode(geometry: geometry)
                        capNode.name = "cad-section-cap"
                        capNode.isHidden = section == nil
                        content.addChildNode(capNode)
                    }
                    let edges = preview.edges.filter { $0.bodyFeatureID == body.featureID }
                    if let lines = edgeLines(edges) { node.addChildNode(lines) }
                }
            }
            for (index, feature) in document.features.enumerated() where feature.isEnabled && !document.hiddenFeatureIDs.contains(feature.id) {
                let isSketch = feature.kind.isSketch
                guard isSketch || state.preview == nil, let node = node(for: feature, in: document, index: index) else { continue }
                node.name = "cad-feature:\(feature.id.uuidString)"
                content.addChildNode(node)
            }
            addProfiles(to: content, document: document)
        }

        private func rebuildSelection(in view: SCNView, view state: CADSceneView) {
            guard let root = view.scene?.rootNode else { return }
            root.childNodes.filter { $0.name == "cad-selection" }.forEach { $0.removeFromParentNode() }
            let selection = SCNNode(); selection.name = "cad-selection"; root.addChildNode(selection)
            if let preview = state.preview {
                let material = constantMaterial(.systemOrange)
                for edge in preview.edges where state.selectedEdges.contains(where: { edge.matches($0) }) {
                    var k = 0
                    while k + 1 < edge.segments.count {
                        selection.addChildNode(line(from: SCNVector3(edge.segments[k].x, edge.segments[k].y, edge.segments[k].z),
                                                    to: SCNVector3(edge.segments[k + 1].x, edge.segments[k + 1].y, edge.segments[k + 1].z),
                                                    material: material, radius: 0.7))
                        k += 2
                    }
                }
                // Selected faces: a translucent blue skin just above the face.
                let faceMaterial = SCNMaterial()
                faceMaterial.lightingModel = .constant
                faceMaterial.diffuse.contents = NSColor.systemBlue.withAlphaComponent(0.45)
                faceMaterial.isDoubleSided = true
                faceMaterial.blendMode = .alpha
                for face in preview.faces where state.selectedFaces.contains(where: { face.matches($0) }) && preview.bodies.indices.contains(face.bodyIndex) {
                    let body = preview.bodies[face.bodyIndex]
                    let lift = SIMD3<Float>(face.normal) * 0.06
                    let points = face.triangles.flatMap { t in (0..<3).map { body.positions[t * 3 + $0] + lift } }
                    guard !points.isEmpty else { continue }
                    let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: points.map { SCNVector3($0.x, $0.y, $0.z) })],
                                               elements: [SCNGeometryElement(indices: (0..<UInt32(points.count)).map { $0 }, primitiveType: .triangles)])
                    geometry.materials = [faceMaterial]
                    selection.addChildNode(SCNNode(geometry: geometry))
                }
            }
            root.enumerateChildNodes { node, _ in
                guard let name = node.name, name.hasPrefix("cad-profile:"), let profile = self.profileSelections[name] else { return }
                let selected = state.selectedProfiles.contains(profile)
                node.geometry?.firstMaterial?.diffuse.contents = (selected ? NSColor.systemBlue : NSColor.systemOrange).withAlphaComponent(selected ? 0.45 : 0.16)
            }
        }

        private func bodyNode(_ body: CADBRepPreview.Body) -> SCNNode {
            let vertices = SCNGeometrySource(vertices: body.positions.map { SCNVector3($0.x, $0.y, $0.z) })
            let normals = SCNGeometrySource(normals: body.normals.map { SCNVector3($0.x, $0.y, $0.z) })
            let element = SCNGeometryElement(indices: (0..<UInt32(body.positions.count)).map { $0 }, primitiveType: .triangles)
            let geometry = SCNGeometry(sources: [vertices, normals], elements: [element])
            geometry.materials = [solidMaterial()]
            return SCNNode(geometry: geometry)
        }

        private func edgeLines(_ edges: [CADBRepPreview.Edge]) -> SCNNode? {
            let points = edges.flatMap(\.segments)
            guard !points.isEmpty else { return nil }
            let source = SCNGeometrySource(vertices: points.map { SCNVector3($0.x, $0.y, $0.z) })
            let element = SCNGeometryElement(indices: (0..<UInt32(points.count)).map { $0 }, primitiveType: .line)
            let geometry = SCNGeometry(sources: [source], elements: [element])
            geometry.materials = [clipped(constantMaterial(NSColor(calibratedWhite: 0.12, alpha: 1)))]
            let node = SCNNode(geometry: geometry)
            node.name = "cad-edges"
            return node
        }

        /// Closed sketch regions, shaded and pickable like Fusion profiles.
        private func addProfiles(to root: SCNNode, document: CADPartDocument) {
            profileSelections = [:]
            for workplane in CADSketchProfiles.workplanes(in: document) {
                let plane = workplane.plane, offset = workplane.offset
                let features = CADSketchProfiles.sketchFeatures(in: document, plane: plane, offset: offset).filter { !document.hiddenFeatureIDs.contains($0.id) }
                guard !features.isEmpty else { continue }
                for region in CADSketchProfiles.regions(of: features, plane: plane) {
                    let path = NSBezierPath()
                    path.windingRule = .evenOdd
                    for loop in [region.outer] + region.holes {
                        let polygon = loop.polygon
                        guard let first = polygon.first else { continue }
                        path.move(to: CGPoint(x: first.x, y: first.y))
                        polygon.dropFirst().forEach { path.line(to: CGPoint(x: $0.x, y: $0.y)) }
                        path.close()
                    }
                    path.flatness = 0.05
                    let shape = SCNShape(path: path, extrusionDepth: 0)
                    let material = SCNMaterial()
                    material.lightingModel = .constant
                    material.diffuse.contents = NSColor.systemOrange.withAlphaComponent(0.16)
                    material.isDoubleSided = true
                    material.blendMode = .alpha
                    material.writesToDepthBuffer = false
                    shape.materials = [material]
                    let node = SCNNode(geometry: shape)
                    node.position.z = 0.05
                    node.renderingOrder = 10
                    let name = "cad-profile:\(plane.rawValue):\(offset):\(region.labelPoint.x):\(region.labelPoint.y)"
                    node.name = name
                    profileSelections[name] = CADProfileSelection(plane: plane, seed: CADPoint2D(region.labelPoint.x, region.labelPoint.y), offset: offset)
                    let group = SCNNode(); group.addChildNode(node)
                    orient(group, plane: plane, offset: offset)
                    root.addChildNode(group)
                }
            }
        }

        private func node(for feature: CADFeature, in document: CADPartDocument, index: Int) -> SCNNode? {
            let material = solidMaterial()
            switch feature.kind {
            case .box:
                let box = SCNBox(width: feature.parameters["length"] ?? 100, height: feature.parameters["width"] ?? 50, length: feature.parameters["height"] ?? 20, chamferRadius: 0)
                box.materials = [material]
                let node = SCNNode(geometry: box)
                node.position = position(for: feature, verticalOffset: (feature.parameters["height"] ?? 20) / 2)
                return node
            case .cylinder:
                let cylinder = SCNCylinder(radius: (feature.parameters["diameter"] ?? 30) / 2, height: feature.parameters["height"] ?? 50)
                cylinder.materials = [material]
                let node = SCNNode(geometry: cylinder)
                node.eulerAngles.x = .pi / 2
                node.position = position(for: feature, verticalOffset: (feature.parameters["height"] ?? 50) / 2)
                return node
            case .sphere:
                let sphere = SCNSphere(radius: (feature.parameters["diameter"] ?? 50) / 2)
                sphere.materials = [material]
                let node = SCNNode(geometry: sphere)
                node.position = position(for: feature)
                return node
            case .cone:
                let cone = SCNCone(topRadius: (feature.parameters["topDiameter"] ?? 20) / 2, bottomRadius: (feature.parameters["baseDiameter"] ?? 50) / 2, height: feature.parameters["height"] ?? 60)
                cone.materials = [material]
                let node = SCNNode(geometry: cone)
                node.eulerAngles.x = .pi / 2
                node.position = position(for: feature, verticalOffset: (feature.parameters["height"] ?? 60) / 2)
                return node
            case .sketchExtrude:
                if let seeds = feature.profileSeeds, !seeds.isEmpty {
                    return regionExtrusionNode(feature, seeds: seeds, document: document, material: material)
                }
                let profile = feature.profileFeatureID.flatMap { id in document.features.first(where: { $0.id == id }) }
                    ?? document.features.last(where: { [.sketchRectangle, .sketchCircle].contains($0.kind) && $0.isEnabled })
                let depth = feature.parameters["length"] ?? 50
                if profile?.kind == .sketchCircle {
                    let cylinder = SCNCylinder(radius: (profile?.parameters["diameter"] ?? 50) / 2, height: depth)
                    cylinder.materials = [material]
                    let node = SCNNode(geometry: cylinder); node.eulerAngles.x = .pi / 2; node.position.z = CGFloat(depth / 2); return orientExtrusion(node, profile: profile)
                }
                let box = SCNBox(width: profile?.parameters["width"] ?? 80, height: profile?.parameters["height"] ?? 45, length: depth, chamferRadius: 0)
                box.materials = [material]
                let node = SCNNode(geometry: box); node.position.z = CGFloat(depth / 2); return orientExtrusion(node, profile: profile)
            case .sketchRectangle:
                return orientSketch(sketchRectangle(feature), feature: feature)
            case .sketchCircle:
                return orientSketch(sketchCircle(feature), feature: feature)
            case .sketchLine:
                return orientSketch(sketchLine(feature), feature: feature)
            case .mirror:
                guard let sourceID = feature.sourceFeatureID,
                      let source = document.features.first(where: { $0.id == sourceID }),
                      let copy = node(for: source, in: document, index: index) else { return nil }
                copy.scale.x = -1
                copy.position.x -= CGFloat((source.parameters["x"] ?? 0) * 2)
                return copy
            case .pattern:
                guard let sourceID = feature.sourceFeatureID,
                      let source = document.features.first(where: { $0.id == sourceID }),
                      let seed = node(for: source, in: document, index: index) else { return nil }
                let group = SCNNode()
                let count = min(12, max(2, Int(feature.parameters["count"] ?? 2)))
                if feature.parameters["circular"] == 1 {
                    let angle = CGFloat((feature.parameters["angle"] ?? 360) * .pi / 180)
                    for copyIndex in 0..<count {
                        let copy = seed.clone()
                        copy.eulerAngles.z += angle * CGFloat(copyIndex) / CGFloat(max(1, count - 1))
                        group.addChildNode(copy)
                    }
                } else {
                    let spacing = CGFloat(feature.parameters["spacing"] ?? 20)
                    for copyIndex in 1..<count {
                        let copy = seed.clone()
                        copy.position.x += spacing * CGFloat(copyIndex)
                        group.addChildNode(copy)
                    }
                }
                return group
            case .revolve:
                guard let profileID = feature.profileFeatureID,
                      let profile = document.features.first(where: { $0.id == profileID }) else { return nil }
                let radius = max(1, abs(profile.parameters["x"] ?? 0))
                let tube = profile.kind == .sketchCircle
                    ? max(0.5, (profile.parameters["diameter"] ?? 10) / 2)
                    : max(0.5, min(profile.parameters["width"] ?? 10, profile.parameters["height"] ?? 10) / 2)
                let torus = SCNTorus(ringRadius: radius, pipeRadius: tube)
                torus.materials = [material]
                return SCNNode(geometry: torus)
            case .sketchArc, .sketchSpline, .sketchNACA:
                guard let polyline = CADSketchCurveSampling.polyline(feature) else { return nil }
                var points = polyline.points
                if polyline.closed, let first = points.first { points.append(first) }
                let curve = SCNNode()
                for (a, b) in zip(points, points.dropFirst()) {
                    curve.addChildNode(line(from: SCNVector3(a.x, a.y, 0), to: SCNVector3(b.x, b.y, 0), material: sketchMaterial()))
                }
                let group = SCNNode(); group.addChildNode(curve)
                orient(group, plane: feature.sketchPlane ?? .xy, offset: feature.workplaneOffset)
                return group
            case .importedBody:
                return nil
            case .fillet, .boolean, .sweep, .loft, .pocket, .chamfer, .shell:
                // Topology-changing features are rendered by the B-rep result.
                // Keeping them out of the lightweight preview avoids showing a
                // misleading triangle approximation as an exact body.
                return nil
            }
        }

        /// Fallback preview of a region extrusion when Gmsh is unavailable.
        private func regionExtrusionNode(_ feature: CADFeature, seeds: [CADPoint2D], document: CADPartDocument, material: SCNMaterial) -> SCNNode? {
            let plane = feature.sketchPlane ?? .xy
            let regions = seeds.compactMap { CADSketchProfiles.region(containing: $0, in: document, plane: plane, offset: feature.workplaneOffset) }
            guard !regions.isEmpty else { return nil }
            let length = feature.parameters["length"] ?? 50
            let direction = CADExtrudeDirection(rawValue: Int(feature.parameters["direction"] ?? 1)) ?? .oneSide
            let group = SCNNode()
            for region in regions {
                let path = NSBezierPath()
                path.windingRule = .evenOdd
                for loop in [region.outer] + region.holes {
                    let polygon = loop.polygon
                    guard let first = polygon.first else { continue }
                    path.move(to: CGPoint(x: first.x, y: first.y))
                    polygon.dropFirst().forEach { path.line(to: CGPoint(x: $0.x, y: $0.y)) }
                    path.close()
                }
                path.flatness = 0.05
                let shape = SCNShape(path: path, extrusionDepth: length)
                shape.materials = [material]
                let node = SCNNode(geometry: shape)
                switch direction {
                case .oneSide: node.position.z = CGFloat(length / 2 + (feature.parameters["startOffset"] ?? 0))
                case .flipped: node.position.z = CGFloat(-length / 2)
                case .symmetric: node.position.z = 0
                }
                group.addChildNode(node)
            }
            let oriented = SCNNode(); oriented.addChildNode(group)
            orient(oriented, plane: plane, offset: feature.workplaneOffset)
            return oriented
        }

        private func orient(_ group: SCNNode, plane: CADSketchPlane, offset: Double) {
            group.transform = CADSceneView.sketchTransform(for: plane, offset: offset)
        }

        /// Aligns local sketch XY with world via `CADSketchProjection.basis` (fixes YZ mirroring).
        private func orient(_ group: SCNNode, plane: CADSketchPlane) {
            group.transform = CADSceneView.sketchTransform(for: plane)
        }

        private func orientExtrusion(_ node: SCNNode, profile: CADFeature?) -> SCNNode {
            guard let profile else { return node }
            let local = SCNNode(); local.addChildNode(node)
            local.position = SCNVector3(profile.parameters["x"] ?? 0, profile.parameters["y"] ?? 0, 0)
            local.eulerAngles.z = CGFloat((profile.parameters["angle"] ?? 0) * .pi / 180)
            let group = SCNNode(); group.addChildNode(local)
            orient(group, plane: profile.sketchPlane ?? .xy, offset: profile.workplaneOffset)
            return group
        }

        private func orientSketch(_ node: SCNNode, feature: CADFeature) -> SCNNode {
            let group = SCNNode()
            if feature.kind != .sketchLine {
                node.position = SCNVector3(feature.parameters["x"] ?? 0, feature.parameters["y"] ?? 0, 0)
                node.eulerAngles.z = CGFloat((feature.parameters["angle"] ?? 0) * .pi / 180)
            }
            group.addChildNode(node)
            orient(group, plane: feature.sketchPlane ?? .xy, offset: feature.workplaneOffset)
            return group
        }

        private func position(for feature: CADFeature, verticalOffset: Double = 0) -> SCNVector3 {
            SCNVector3(
                Float(feature.parameters["x"] ?? 0),
                Float(feature.parameters["y"] ?? 0),
                Float((feature.parameters["z"] ?? 0) + verticalOffset)
            )
        }

        private func solidMaterial() -> SCNMaterial {
            let material = clipped(SCNMaterial())
            material.lightingModel = .physicallyBased
            material.diffuse.contents = NSColor(calibratedRed: 0.62, green: 0.66, blue: 0.70, alpha: 1)
            material.metalness.contents = 0.25
            material.roughness.contents = 0.42
            material.specular.contents = NSColor.white
            return material
        }

        private func constantMaterial(_ color: NSColor) -> SCNMaterial {
            let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = color; m.emission.contents = color; return m
        }

        private func sketchMaterial() -> SCNMaterial { constantMaterial(.systemOrange) }

        private func sketchRectangle(_ feature: CADFeature) -> SCNNode {
            let w = Float(feature.parameters["width"] ?? 80), h = Float(feature.parameters["height"] ?? 45)
            let node = SCNNode()
            [ (SCNVector3(-w/2,-h/2,0), SCNVector3(w/2,-h/2,0)), (SCNVector3(w/2,-h/2,0), SCNVector3(w/2,h/2,0)), (SCNVector3(w/2,h/2,0), SCNVector3(-w/2,h/2,0)), (SCNVector3(-w/2,h/2,0), SCNVector3(-w/2,-h/2,0)) ].forEach { node.addChildNode(line(from: $0.0, to: $0.1, material: sketchMaterial())) }
            return node
        }

        private func sketchCircle(_ feature: CADFeature) -> SCNNode {
            let radius = Float(feature.parameters["diameter"] ?? 50) / 2
            let node = SCNNode()
            for step in 0..<40 {
                let a = Float(step) / 40 * 2 * .pi, b = Float(step + 1) / 40 * 2 * .pi
                node.addChildNode(line(from: SCNVector3(cos(a)*radius, sin(a)*radius, 0), to: SCNVector3(cos(b)*radius, sin(b)*radius, 0), material: sketchMaterial()))
            }
            return node
        }

        private func sketchLine(_ feature: CADFeature) -> SCNNode {
            line(from: SCNVector3(Float(feature.parameters["x1"] ?? -30), Float(feature.parameters["y1"] ?? 0), 0), to: SCNVector3(Float(feature.parameters["x2"] ?? 30), Float(feature.parameters["y2"] ?? 0), 0), material: sketchMaterial())
        }

        private func line(from a: SCNVector3, to b: SCNVector3, material: SCNMaterial, radius: CGFloat = 0.55) -> SCNNode {
            let delta = b - a, length = max(0.01, delta.length())
            let geometry = SCNCylinder(radius: radius, height: CGFloat(length))
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry); node.position = (a + b) * 0.5; node.look(at: b, up: node.worldUp, localFront: SCNVector3(0, 1, 0)); return node
        }

        private func addGrid(to root: SCNNode) {
            var points: [SCNVector3] = []
            for value in stride(from: -200, through: 200, by: 10) {
                points += [SCNVector3(Float(value), -200, -0.4), SCNVector3(Float(value), 200, -0.4)]
                points += [SCNVector3(-200, Float(value), -0.4), SCNVector3(200, Float(value), -0.4)]
            }
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: points)], elements: [SCNGeometryElement(indices: (0..<UInt32(points.count)).map { $0 }, primitiveType: .line)])
            let material = SCNMaterial(); material.lightingModel = .constant; material.diffuse.contents = NSColor.gridColor.withAlphaComponent(0.35)
            geometry.materials = [material]
            root.addChildNode(SCNNode(geometry: geometry))
        }

        /// Origin triad with a centre point, drawn on top of the bodies so the
        /// coordinate system stays visible like in Fusion.
        private func addOriginAxes(to root: SCNNode) {
            let origin = SCNNode(); origin.name = "cad-origin"
            func overlay(_ material: SCNMaterial) -> SCNMaterial {
                material.readsFromDepthBuffer = false
                material.writesToDepthBuffer = false
                return material
            }
            for (number, (end, color, title)) in [(SCNVector3(50, 0, 0), NSColor.systemRed, "X"), (SCNVector3(0, 50, 0), NSColor.systemGreen, "Y"), (SCNVector3(0, 0, 50), NSColor.systemBlue, "Z")].enumerated() {
                let axis = line(from: SCNVector3(0, 0, 0), to: end, material: overlay(constantMaterial(color)), radius: 0.45)
                axis.name = "cad-axis:\(number + 1)"
                axis.renderingOrder = 100
                origin.addChildNode(axis)
                let text = SCNText(string: title, extrusionDepth: 0)
                text.font = NSFont.systemFont(ofSize: 7, weight: .bold)
                text.flatness = 0.2
                text.materials = [overlay(constantMaterial(color))]
                let label = SCNNode(geometry: text)
                let (minimum, maximum) = text.boundingBox
                label.pivot = SCNMatrix4MakeTranslation((minimum.x + maximum.x) / 2, (minimum.y + maximum.y) / 2, 0)
                label.position = SCNVector3(end.x * 1.12, end.y * 1.12, end.z * 1.12)
                label.constraints = [SCNBillboardConstraint()]
                label.renderingOrder = 101
                origin.addChildNode(label)
            }
            let centre = SCNNode(geometry: SCNSphere(radius: 1.6))
            centre.geometry?.materials = [overlay(constantMaterial(NSColor.systemOrange))]
            centre.renderingOrder = 102
            origin.addChildNode(centre)
            root.addChildNode(origin)
        }

        private func addPlane(_ plane: CADSketchPlane, to root: SCNNode) {
            let surface = SCNPlane(width: 220, height: 220)
            let material = SCNMaterial(); material.diffuse.contents = NSColor.systemBlue.withAlphaComponent(0.10); material.isDoubleSided = true; material.blendMode = .alpha; material.writesToDepthBuffer = false
            surface.materials = [material]
            let node = SCNNode(geometry: surface); node.name = "cad-plane"
            // SCNPlane lies in local XY facing +Z; reuse the same basis as sketch geometry.
            orient(node, plane: plane)
            if plane == .xy { node.position.z = -0.2 }
            root.addChildNode(node)
        }

        private func updateSelection(in view: SCNView) {
            view.scene?.rootNode.childNodes.filter { $0.name == "cad-content" }.first?.enumerateChildNodes { node, _ in
                guard let geometry = node.geometry, node.name != "cad-edges", node.name != "cad-section-cap", !(node.name ?? "").hasPrefix("cad-profile:") else { return }
                var owner: SCNNode? = node
                var identifier: UUID?
                while let candidate = owner {
                    if let name = candidate.name, name.hasPrefix("cad-feature:") {
                        identifier = UUID(uuidString: String(name.dropFirst("cad-feature:".count)))
                        break
                    }
                    owner = candidate.parent
                }
                guard identifier != nil else { return }
                geometry.materials.forEach { $0.emission.contents = identifier == self.selectedFeatureID ? NSColor.systemBlue.withAlphaComponent(0.22) : NSColor.clear }
            }
        }

        private func fit(_ view: SCNView, viewpoint: CADViewpoint) {
            guard let camera = view.pointOfView else { return }
            var center = SCNVector3Zero
            if let box = preview?.boundingBox {
                center = SCNVector3((box.min.x + box.max.x) / 2, (box.min.y + box.max.y) / 2, (box.min.z + box.max.z) / 2)
            }
            let unit: SCNVector3
            switch viewpoint {
            case .isometric: unit = SCNVector3(0.58, 0.47, 0.67)
            case .front: unit = SCNVector3(0, -1, 0)
            case .top: unit = SCNVector3(0, 0, 1)
            case .right: unit = SCNVector3(1, 0, 0)
            }
            let up = viewpoint == .top ? SCNVector3(0, 1, 0) : SCNVector3(0, 0, 1)
            if let box = preview?.boundingBox {
                PreviewCameraFit.apply(
                    to: view,
                    min: SCNVector3(box.min.x, box.min.y, box.min.z),
                    max: SCNVector3(box.max.x, box.max.y, box.max.z),
                    direction: unit, up: up
                )
            } else {
                camera.position = center + unit * 320
                camera.look(at: center, up: up, localFront: SCNVector3(0, 0, -1))
                view.defaultCameraController.target = center
            }
            appliedViewpoint = viewpoint
        }
    }
}

private extension SCNVector3 {
    static func - (lhs: SCNVector3, rhs: SCNVector3) -> SCNVector3 { SCNVector3(lhs.x-rhs.x, lhs.y-rhs.y, lhs.z-rhs.z) }
    static func + (lhs: SCNVector3, rhs: SCNVector3) -> SCNVector3 { SCNVector3(lhs.x+rhs.x, lhs.y+rhs.y, lhs.z+rhs.z) }
    static func * (lhs: SCNVector3, rhs: CGFloat) -> SCNVector3 { SCNVector3(lhs.x * rhs, lhs.y * rhs, lhs.z * rhs) }
    func length() -> CGFloat {
        let squared = x * x + y * y + z * z
        return sqrt(squared)
    }
}
