//
//  GeometryPreviewView.swift
//  Kernfield - Open Engineering Workbench
//
//  Simplified SceneKit preview inspired by OpenFOAMed STLPreviewView.
//

import AppKit
import SceneKit
import simd
import SwiftUI

/// Fits all eight corners in the actual viewport, including the depth of an
/// isometric view. The optional scale leaves room for views with an overlay.
enum PreviewCameraFit {
    enum FlowView { case isometric, front, top, side }

    /// Camera direction (from the target towards the camera) and screen-up
    /// for a body in a flow: the flow always comes from the left, as is usual
    /// in fluid mechanics, with the vertical axis up (Z, or Y for flow along Z).
    static func flowAligned(
        _ view: FlowView, flow: CFDFlowDirection, up upDirection: CFDUpDirection? = nil
    ) -> (direction: SCNVector3, up: SCNVector3) {
        let c = flow.unitVector
        let downstream = simd_normalize(SIMD3<Float>(Float(c.0), Float(c.1), Float(c.2)))
        let u = (upDirection ?? .automatic(for: flow)).resolved(for: flow).unitVector
        let vertical = SIMD3<Float>(Float(u.0), Float(u.1), Float(u.2))
        // Seen from this side, downstream points to the right of the screen.
        let side = simd_normalize(simd_cross(downstream, vertical))
        let direction: SIMD3<Float>
        var up = vertical
        switch view {
        case .front: direction = -downstream
        case .side: direction = side
        case .top:
            direction = vertical
            up = simd_normalize(simd_cross(vertical, downstream))
        case .isometric: direction = simd_normalize(-0.8 * downstream + 1.3 * side + 0.7 * vertical)
        }
        return (SCNVector3(direction.x, direction.y, direction.z), SCNVector3(up.x, up.y, up.z))
    }

    static func apply(
        to view: SCNView, min: SCNVector3, max: SCNVector3,
        direction: SCNVector3, up: SCNVector3 = SCNVector3(0, 1, 0),
        scale: CGFloat = 1, orthographic: Bool = false
    ) {
        guard let node = view.pointOfView, let camera = node.camera else { return }
        let center = SCNVector3((min.x + max.x) / 2, (min.y + max.y) / 2, (min.z + max.z) / 2)
        let length = sqrt(direction.x * direction.x + direction.y * direction.y + direction.z * direction.z)
        guard length > 0 else { return }
        let unit = SCNVector3(direction.x / length, direction.y / length, direction.z / length)
        node.position = SCNVector3(center.x + unit.x, center.y + unit.y, center.z + unit.z)
        node.look(at: center, up: up, localFront: SCNVector3(0, 0, -1))

        let aspect = Swift.max(view.bounds.width, 1) / Swift.max(view.bounds.height, 1)
        let fieldOfView = CGFloat(50 * Double.pi / 180)
        let verticalTangent = tan(fieldOfView / 2)
        let horizontalTangent = verticalTangent * aspect
        var distance: CGFloat = 0
        var halfWidth: CGFloat = 0
        var halfHeight: CGFloat = 0
        for x in [min.x, max.x] {
            for y in [min.y, max.y] {
                for z in [min.z, max.z] {
                    let local = node.convertPosition(SCNVector3(x, y, z), from: nil)
                    halfWidth = Swift.max(halfWidth, abs(local.x))
                    halfHeight = Swift.max(halfHeight, abs(local.y))
                    distance = Swift.max(distance,
                                   abs(local.x) / horizontalTangent + local.z + 1,
                                   abs(local.y) / verticalTangent + local.z + 1)
                }
            }
        }
        let padding = Swift.max(scale, 0.1) * 1.12
        camera.projectionDirection = .vertical
        camera.usesOrthographicProjection = orthographic
        camera.fieldOfView = 50
        if orthographic {
            camera.orthographicScale = Double(Swift.max(halfHeight * 2, halfWidth * 2 / aspect, 0.001) * padding)
        }
        let fittedDistance = Swift.max(distance * padding, 0.01)
        node.position = SCNVector3(center.x + unit.x * fittedDistance,
                                   center.y + unit.y * fittedDistance,
                                   center.z + unit.z * fittedDistance)
        view.defaultCameraController.target = center
    }
}

/// Splits triangle elements so a picked face uses a different material on the
/// original mesh, without a transparent second surface or missing triangles.
enum GeometryPreviewTrianglePartition {
    static func split(indices: [UInt32], highlighted: [Int]) -> (normal: [UInt32], highlighted: [UInt32]) {
        let triangleCount = indices.count / 3
        var selected = [Bool](repeating: false, count: triangleCount)
        for triangle in highlighted where triangle >= 0 && triangle < triangleCount {
            selected[triangle] = true
        }
        var normal: [UInt32] = []
        var colored: [UInt32] = []
        normal.reserveCapacity(indices.count)
        colored.reserveCapacity(min(indices.count, highlighted.count * 3))
        for triangle in 0..<triangleCount {
            let start = triangle * 3
            if selected[triangle] {
                colored.append(contentsOf: indices[start..<(start + 3)])
            } else {
                normal.append(contentsOf: indices[start..<(start + 3)])
            }
        }
        return (normal, colored)
    }
}

struct GeometryPreviewView: View {
    let stlPath: String
    var domain: ComputationalDomain? = nil
    var flowDirection: CFDFlowDirection = .plusX
    var inletVelocity: Double = 30
    /// Domain faces (xmin … zmax) drawn as translucent symmetry planes.
    var symmetryPatches: [String] = []
    /// Up direction of the wind tunnel (screen-up in the CFD view); nil = automatic.
    var upDirection: CFDUpDirection? = nil
    /// Domain face drawn as the ground wall (nil in free stream).
    var groundPatch: String? = nil
    /// When true, orbit is disabled and clicks pick a triangle face.
    var facePickEnabled: Bool = false
    var highlightedTriangleIndices: [Int] = []
    var vectorMarkers: [GeometryVectorMarker] = []
    var onTrianglePicked: ((Int) -> Void)? = nil
    var onTriangleHit: ((Int, SIMD3<Float>) -> Void)? = nil
    /// Boxes over the model; the selected one can be resized with the mouse.
    var boxes: [PreviewBox] = []
    var onBoxChange: ((PreviewBox) -> Void)? = nil
    /// Minimum size of the 3D viewport (compact panels pass a smaller one).
    var minimumViewportSize = CGSize(width: 420, height: 280)

    @Environment(\.printPathSource) private var printPathSource
    @State private var printPaths: PrintPathMesh?
    @State private var printPathsOf: PrintPathSource?
    @State private var printPathError: String?
    @State private var showsPrintPaths = true
    @State private var printLayer = Double.greatestFiniteMagnitude

    /// The print file, if this view shows the printed part itself.
    private var ownPrintSource: PrintPathSource? {
        domain == nil ? printPathSource.flatMap { $0.stlPath == stlPath ? $0 : nil } : nil
    }
    /// Faces are picked on the calculation model.
    private var visiblePrintPaths: PrintPathMesh? {
        showsPrintPaths && !facePickEnabled && ownPrintSource != nil && printPathsOf == ownPrintSource ? printPaths : nil
    }

    private var previewDescription: String {
        var parts = [L("3D geometry preview: \(URL(fileURLWithPath: stlPath).lastPathComponent)")]
        if domain != nil {
            parts.append(L("wind-tunnel domain and flow direction \(flowDirection.rawValue)"))
            if !symmetryPatches.isEmpty {
                parts.append(L("symmetry planes \(symmetryPatches.joined(separator: ", "))"))
            }
            if let groundPatch { parts.append(L("ground \(groundPatch)")) }
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        GeometryPreviewRepresentable(
            stlPath: stlPath,
            domain: domain,
            flowDirection: flowDirection,
            inletVelocity: inletVelocity,
            symmetryPatches: symmetryPatches,
            upDirection: upDirection,
            groundPatch: groundPatch,
            facePickEnabled: facePickEnabled,
            highlightedTriangleIndices: highlightedTriangleIndices,
            vectorMarkers: vectorMarkers,
            onTrianglePicked: onTrianglePicked,
            onTriangleHit: onTriangleHit,
            boxes: boxes,
            onBoxChange: onBoxChange,
            printPaths: visiblePrintPaths,
            printLayer: Int(min(printLayer, 1e6))
        )
        .frame(minWidth: minimumViewportSize.width, minHeight: minimumViewportSize.height)
        .accessibilityElement()
        .accessibilityLabel(previewDescription)
        .accessibilityAddTraits(.isImage)
        .contentShape(Rectangle())
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .overlay(alignment: .topLeading) {
            if ownPrintSource != nil, !facePickEnabled {
                PrintPathControls(mesh: printPathsOf == ownPrintSource ? printPaths : nil, error: printPathError,
                                  showsPaths: $showsPrintPaths, layer: $printLayer)
                    .padding(10)
            }
        }
        .task(id: ownPrintSource) { await loadPrintPaths() }
    }

    private func loadPrintPaths() async {
        guard let source = ownPrintSource, source != printPathsOf else { return }
        printPathError = nil
        do {
            let mesh = try await PrintPathCache.shared.mesh(for: source)
            guard !Task.isCancelled else { return }
            printPaths = mesh
            printPathsOf = source
            printLayer = Double(max(mesh.layerTops.count - 1, 0))
        } catch {
            guard !Task.isCancelled else { return }
            printPathError = error.localizedDescription
        }
    }
}

private struct GeometryPreviewRepresentable: NSViewRepresentable {
    let stlPath: String
    let domain: ComputationalDomain?
    let flowDirection: CFDFlowDirection
    let inletVelocity: Double
    let symmetryPatches: [String]
    let upDirection: CFDUpDirection?
    let groundPatch: String?
    let facePickEnabled: Bool
    let highlightedTriangleIndices: [Int]
    let vectorMarkers: [GeometryVectorMarker]
    let onTrianglePicked: ((Int) -> Void)?
    let onTriangleHit: ((Int, SIMD3<Float>) -> Void)?
    let boxes: [PreviewBox]
    let onBoxChange: ((PreviewBox) -> Void)?
    let printPaths: PrintPathMesh?
    let printLayer: Int

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PreviewHostNSView {
        let host = PreviewHostNSView(frame: NSRect(x: 0, y: 0, width: 420, height: 280))
        let scn = host.scnView
        scn.scene = SCNScene()
        scn.autoenablesDefaultLighting = false
        scn.allowsCameraControl = true
        scn.defaultCameraController.automaticTarget = false
        scn.defaultCameraController.interactionMode = .orbitArcball
        scn.defaultCameraController.inertiaEnabled = true
        scn.defaultCameraController.minimumVerticalAngle = -89
        scn.defaultCameraController.maximumVerticalAngle = 89
        scn.antialiasingMode = .multisampling4X
        scn.preferredFramesPerSecond = 60
        scn.backgroundColor = .windowBackgroundColor
        context.coordinator.setup(in: scn)
        scn.onValidLayout = { [weak coordinator = context.coordinator] view in
            coordinator?.viewDidLayout(in: view)
        }
        scn.onPick = { [weak coordinator = context.coordinator] view, point in
            coordinator?.handlePick(in: view, at: point)
        }
        context.coordinator.update(
            in: scn,
            stlPath: stlPath,
            domain: domain,
            flowDirection: flowDirection,
            inletVelocity: inletVelocity,
            symmetryPatches: symmetryPatches,
            upDirection: upDirection,
            groundPatch: groundPatch,
            colorScheme: colorScheme,
            facePickEnabled: facePickEnabled,
            highlightedTriangleIndices: highlightedTriangleIndices,
            vectorMarkers: vectorMarkers,
            onTrianglePicked: onTrianglePicked,
            onTriangleHit: onTriangleHit
        )
        context.coordinator.showBoxes(boxes, onChange: onBoxChange, in: scn)
        context.coordinator.showPrintPaths(printPaths, upTo: printLayer, in: scn)
        return host
    }

    func updateNSView(_ host: PreviewHostNSView, context: Context) {
        if host.bounds.width < 1 || host.bounds.height < 1 {
            host.applySize(NSSize(width: 420, height: 280))
        }
        context.coordinator.update(
            in: host.scnView,
            stlPath: stlPath,
            domain: domain,
            flowDirection: flowDirection,
            inletVelocity: inletVelocity,
            symmetryPatches: symmetryPatches,
            upDirection: upDirection,
            groundPatch: groundPatch,
            colorScheme: colorScheme,
            facePickEnabled: facePickEnabled,
            highlightedTriangleIndices: highlightedTriangleIndices,
            vectorMarkers: vectorMarkers,
            onTrianglePicked: onTrianglePicked,
            onTriangleHit: onTriangleHit
        )
        context.coordinator.showBoxes(boxes, onChange: onBoxChange, in: host.scnView)
        context.coordinator.showPrintPaths(printPaths, upTo: printLayer, in: host.scnView)
    }

    final class Coordinator {
        private var loadedPath = ""
        private var modelNode: SCNNode?
        private var originalModelGeometry: SCNGeometry?
        private var vectorMarkersNode: SCNNode?
        private var domainNode: SCNNode?
        private var boxLayer: PreviewBoxLayer?
        private var flowNode: SCNNode?
        private var axesNode: SCNNode?
        private var hasBounds = false
        private var pendingPath = ""
        private var pendingDomain: ComputationalDomain?
        private var pendingFlow: CFDFlowDirection = .plusX
        private var pendingVelocity = 30.0
        private var pendingSymmetry: [String] = []
        private var pendingUp: CFDUpDirection?
        private var pendingGround: String?
        private var pendingScheme: ColorScheme = .light
        private var pendingFacePickEnabled = false
        private var pendingHighlightedTriangles: [Int] = []
        private var pendingVectorMarkers: [GeometryVectorMarker] = []
        private var lastVectorMarkers: [GeometryVectorMarker] = []
        private var onTrianglePicked: ((Int) -> Void)?
        private var onTriangleHit: ((Int, SIMD3<Float>) -> Void)?
        private var cachedMesh: STLMesh?
        private var lastFitKey = ""
        private var lastHighlightKey = ""
        /// Increments per requested STL so a slow load cannot replace a newer one.
        private var loadGeneration = 0
        /// The displayed geometry is a simplified copy of `cachedMesh`.
        private var isDisplayDecimated = false
        private var stepDisplayObserver: (any NSObjectProtocol)?
        private var highlightOverlayNode: SCNNode?
        private var printPathNode: PrintPathNode?
        private var printPathPath = ""
        private var showsPrintPaths = false

        deinit {
            if let stepDisplayObserver { NotificationCenter.default.removeObserver(stepDisplayObserver) }
        }

        func setup(in view: SCNView) {
            stepDisplayObserver = NotificationCenter.default.addObserver(
                forName: STEPDisplaySurface.readyNotification, object: nil, queue: .main
            ) { [weak self, weak view] note in
                let path = note.object as? String
                MainActor.assumeIsolated {
                    guard let self, let view, let path, path == self.loadedPath, self.modelNode != nil else { return }
                    self.loadSTEPDisplay(path: path, in: view)
                }
            }
            let cameraNode = SCNNode()
            let camera = SCNCamera()
            camera.zNear = 0.1
            camera.zFar = 100_000
            camera.automaticallyAdjustsZRange = true
            cameraNode.camera = camera
            cameraNode.name = "camera"
            view.scene?.rootNode.addChildNode(cameraNode)
            view.pointOfView = cameraNode

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 420
            view.scene?.rootNode.addChildNode(ambient)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 700
            key.light?.castsShadow = false
            key.eulerAngles = SCNVector3(-0.58, 0.52, 0.08)
            view.scene?.rootNode.addChildNode(key)

            // Fill the underside and back faces so face picks remain legible
            // while orbiting around thin parts and cavities.
            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .directional
            fill.light?.intensity = 500
            fill.light?.castsShadow = false
            fill.eulerAngles = SCNVector3(0.72, -2.2, 0.3)
            view.scene?.rootNode.addChildNode(fill)
        }

        /// Draws the beads of a print instead of its averaged cells. Camera and
        /// load arrows keep using the cells, which have the same outer size.
        @MainActor
        func showPrintPaths(_ mesh: PrintPathMesh?, upTo layer: Int, in view: SCNView) {
            showsPrintPaths = mesh != nil
            if let mesh {
                if printPathNode?.beadCount != mesh.beadCount || printPathPath != pendingPath {
                    printPathNode?.node.removeFromParentNode()
                    let drawn = PrintPathNode(mesh)
                    view.scene?.rootNode.addChildNode(drawn.node)
                    printPathNode = drawn
                    printPathPath = pendingPath
                }
                printPathNode?.show(upTo: layer)
            } else if printPathPath != pendingPath {
                printPathNode?.node.removeFromParentNode()
                printPathNode = nil
            }
            printPathNode?.node.isHidden = !showsPrintPaths
            applyPrintPathVisibility()
        }

        private func applyPrintPathVisibility() {
            modelNode?.isHidden = showsPrintPaths
            highlightOverlayNode?.isHidden = showsPrintPaths
        }

        func viewDidLayout(in view: SCNView) {
            hasBounds = true
            apply(in: view)
        }

        func handlePick(in view: SCNView, at point: CGPoint) {
            guard pendingFacePickEnabled, let mesh = cachedMesh else { return }
            let near = view.unprojectPoint(SCNVector3(point.x, point.y, 0))
            let far = view.unprojectPoint(SCNVector3(point.x, point.y, 1))
            let origin = SIMD3<Float>(Float(near.x), Float(near.y), Float(near.z))
            let dest = SIMD3<Float>(Float(far.x), Float(far.y), Float(far.z))
            let direction = dest - origin
            let callback = onTrianglePicked
            let hitCallback = onTriangleHit
            let modifiers = PreviewSCNView.lastPickModifiers

            // Always ray-pick off the MainActor — SceneKit hitTest freezes on aircraft-scale STLs.
            Task.detached(priority: .userInitiated) {
                let face = STLFaceClusterer.nearestTriangleHit(
                    mesh: mesh,
                    rayOrigin: origin,
                    rayDirection: direction
                )
                guard let face else { return }
                let (a, b, c) = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: face)
                let af = SIMD3<Float>(Float(a.0), Float(a.1), Float(a.2))
                let bf = SIMD3<Float>(Float(b.0), Float(b.1), Float(b.2))
                let cf = SIMD3<Float>(Float(c.0), Float(c.1), Float(c.2))
                let normal = simd_cross(bf - af, cf - af)
                let denom = simd_dot(direction, normal)
                let hit = abs(denom) > 1e-9
                    ? origin + direction * (simd_dot(af - origin, normal) / denom)
                    : (af + bf + cf) / 3
                await MainActor.run {
                    // Restore this click's modifiers in case another click came in meanwhile.
                    PreviewSCNView.lastPickModifiers = modifiers
                    if let hitCallback { hitCallback(face, hit) }
                    else { callback?(face) }
                }
            }
        }

        func update(
            in view: SCNView,
            stlPath: String,
            domain: ComputationalDomain?,
            flowDirection: CFDFlowDirection,
            inletVelocity: Double,
            symmetryPatches: [String],
            upDirection: CFDUpDirection?,
            groundPatch: String?,
            colorScheme: ColorScheme,
            facePickEnabled: Bool,
            highlightedTriangleIndices: [Int],
            vectorMarkers: [GeometryVectorMarker],
            onTrianglePicked: ((Int) -> Void)?,
            onTriangleHit: ((Int, SIMD3<Float>) -> Void)?
        ) {
            pendingPath = stlPath
            pendingDomain = domain
            pendingFlow = flowDirection
            pendingVelocity = inletVelocity
            pendingSymmetry = symmetryPatches
            pendingUp = upDirection
            pendingGround = groundPatch
            pendingScheme = colorScheme
            pendingFacePickEnabled = facePickEnabled
            pendingHighlightedTriangles = highlightedTriangleIndices
            pendingVectorMarkers = vectorMarkers
            self.onTrianglePicked = onTrianglePicked
            self.onTriangleHit = onTriangleHit
            view.allowsCameraControl = !facePickEnabled
            if let preview = view as? PreviewSCNView {
                preview.pickEnabled = facePickEnabled
            }
            if view.bounds.width > 1, view.bounds.height > 1 {
                hasBounds = true
            }
            guard hasBounds else { return }
            apply(in: view)
        }

        private func apply(in view: SCNView) {
            guard let scene = view.scene else { return }
            let bg: NSColor = pendingScheme == .dark
                ? NSColor(calibratedWhite: 0.14, alpha: 1)
                : NSColor(calibratedWhite: 0.90, alpha: 1)
            view.backgroundColor = bg
            scene.background.contents = bg

            if pendingPath != loadedPath {
                modelNode?.removeFromParentNode()
                modelNode = nil
                originalModelGeometry = nil
                vectorMarkersNode?.removeFromParentNode()
                vectorMarkersNode = nil
                lastVectorMarkers = []
                cachedMesh = nil
                isDisplayDecimated = false
                highlightOverlayNode?.removeFromParentNode()
                highlightOverlayNode = nil
                lastHighlightKey = ""
                loadedPath = pendingPath
                loadModel(path: pendingPath, in: view)
            }

            domainNode?.removeFromParentNode()
            flowNode?.removeFromParentNode()
            axesNode?.removeFromParentNode()

            if let domain = pendingDomain {
                domainNode = makeWireframe(domain: domain)
                for patch in pendingSymmetry {
                    if let plane = makeSymmetryPlane(patch, domain: domain) { domainNode!.addChildNode(plane) }
                }
                if let ground = pendingGround,
                   let plane = makeDomainFace(ground, domain: domain, color: .systemBrown, alpha: 0.35, name: "ground-\(ground)") {
                    domainNode!.addChildNode(plane)
                }
                scene.rootNode.addChildNode(domainNode!)
                flowNode = makeFlowArrow(domain: domain, direction: pendingFlow, velocity: pendingVelocity)
                scene.rootNode.addChildNode(flowNode!)
                let span = max(domain.length, domain.width, domain.height)
                axesNode = makeAxes(
                    anchor: SCNVector3(Float(domain.minX), Float(domain.minY), Float(domain.minZ)),
                    length: max(span * 0.08, 5)
                )
                scene.rootNode.addChildNode(axesNode!)
            } else if let modelNode {
                let (minB, maxB) = modelNode.boundingBox
                let size = max(maxB.x - minB.x, maxB.y - minB.y, maxB.z - minB.z)
                axesNode = makeAxes(anchor: modelNode.convertPosition(minB, to: nil), length: Double(max(size * 0.15, 5)))
                scene.rootNode.addChildNode(axesNode!)
            }

            updateHighlight()
            applyPrintPathVisibility()
            updateVectorMarkers(in: scene)

            let fitKey = "\(pendingPath)|\(String(describing: pendingDomain))|\(pendingFlow.rawValue)|\(pendingUp?.rawValue ?? "auto")|\(Int(view.bounds.width))x\(Int(view.bounds.height))"
            if fitKey != lastFitKey {
                fitCamera(in: view)
                lastFitKey = fitKey
            } else {
                updateOrbitPivot(in: view)
            }
        }

        /// Parses (and for huge meshes simplifies) the STL off the main thread.
        /// A vehicle work mesh takes seconds; a failure is shown in the view
        /// instead of leaving it empty.
        private func loadModel(path: String, in view: SCNView) {
            loadGeneration += 1
            let generation = loadGeneration
            let host = view.superview as? PreviewHostNSView
            guard !path.isEmpty else {
                host?.showStatus(nil)
                return
            }
            host?.showStatus(.loading(URL(fileURLWithPath: path).lastPathComponent))
            Task.detached(priority: .userInitiated) { [weak self, weak view] in
                let outcome: Result<(full: STLMesh, display: STLMesh), Error>
                do {
                    let mesh = try STLAnalyzer().parseSTL(at: path)
                    let display = STLPreviewDecimator.decimate(mesh, maximumTriangles: STEPImportLimits.previewTriangleBudget)
                    outcome = .success((mesh, display))
                } catch {
                    outcome = .failure(error)
                }
                await MainActor.run {
                    guard let self, let view, self.loadGeneration == generation, self.loadedPath == path else { return }
                    self.finishLoading(outcome, in: view)
                }
            }
        }

        private func finishLoading(_ outcome: Result<(full: STLMesh, display: STLMesh), Error>, in view: SCNView) {
            let host = view.superview as? PreviewHostNSView
            switch outcome {
            case .success(let meshes):
                guard let node = makeModelNode(mesh: meshes.display) else {
                    host?.showStatus(.failed(STLAnalyzerError.emptyMesh.localizedDescription))
                    return
                }
                cachedMesh = meshes.full
                isDisplayDecimated = meshes.display.triangleCount != meshes.full.triangleCount
                modelNode = node
                originalModelGeometry = node.geometry
                view.scene?.rootNode.addChildNode(node)
                host?.showStatus(isDisplayDecimated
                    ? .simplified(shown: meshes.display.triangleCount, total: meshes.full.triangleCount)
                    : nil)
            case .failure(let error):
                host?.showStatus(.failed(error.localizedDescription))
            }
            lastFitKey = ""
            lastHighlightKey = ""
            apply(in: view)
            if modelNode != nil { loadSTEPDisplay(path: loadedPath, in: view) }
        }

        /// Replaces the drawn work mesh by the STEP's own fine surface, when
        /// there is one. Picking and highlights stay on the work mesh.
        private func loadSTEPDisplay(path: String, in view: SCNView) {
            guard let bounds = cachedMesh?.boundingBox else { return }
            let generation = loadGeneration
            let url = STEPDisplaySurface.url(forSTL: URL(fileURLWithPath: path))
            Task.detached(priority: .userInitiated) { [weak self, weak view] in
                guard let surface = STEPDisplaySurface.read(url), surface.triangleCount <= STEPDisplaySurface.maximumTriangles,
                      surface.matches(bounds) else { return }
                let mesh = surface.displayMesh()
                guard !mesh.isEmpty else { return }
                await MainActor.run {
                    guard let self, let view, self.loadGeneration == generation, self.loadedPath == path, let node = self.modelNode else { return }
                    let geometry = Self.geometry(for: mesh)
                    geometry.materials = self.originalModelGeometry?.materials ?? []
                    node.geometry = geometry
                    self.originalModelGeometry = geometry
                    // The drawn triangles are no longer those of the work mesh.
                    self.isDisplayDecimated = true
                    (view.superview as? PreviewHostNSView)?.showStatus(nil)
                    self.lastHighlightKey = ""
                    self.updateHighlight()
                }
            }
        }

        private static func geometry(for mesh: STEPPartDisplayMesh) -> SCNGeometry {
            func source(_ values: [SIMD3<Float>], _ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
                SCNGeometrySource(
                    data: values.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: semantic, vectorCount: values.count,
                    usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
                    dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)
            }
            return SCNGeometry(sources: [source(mesh.positions, .vertex), source(mesh.normals, .normal)], elements: [triangleElement(mesh.indices)])
        }

        private func updateHighlight() {
            // Never join all triangle IDs into a string — large aircraft picks can be
            // tens of thousands of indices and freeze the MainActor for minutes.
            let key = highlightCacheKey(pendingHighlightedTriangles)
            guard key != lastHighlightKey else { return }
            lastHighlightKey = key
            guard let modelNode, let originalModelGeometry else { return }
            if isDisplayDecimated {
                updateHighlightOverlay(on: modelNode)
                return
            }
            guard let mesh = cachedMesh, !pendingHighlightedTriangles.isEmpty else {
                modelNode.geometry = originalModelGeometry
                return
            }
            let path = loadedPath
            let highlighted = pendingHighlightedTriangles
            Task.detached(priority: .userInitiated) { [weak self] in
                let partition = GeometryPreviewTrianglePartition.split(
                    indices: mesh.indices, highlighted: highlighted
                )
                await MainActor.run {
                    guard let self, self.loadedPath == path, self.lastHighlightKey == key,
                          let modelNode = self.modelNode,
                          let original = self.originalModelGeometry,
                          let source = original.sources(for: .vertex).first else { return }
                    guard !partition.highlighted.isEmpty else {
                        modelNode.geometry = original
                        return
                    }
                    let selectedMaterial = SCNMaterial()
                    selectedMaterial.diffuse.contents = NSColor.systemYellow
                    selectedMaterial.lightingModel = .constant
                    selectedMaterial.isDoubleSided = true
                    var elements: [SCNGeometryElement] = []
                    var materials: [SCNMaterial] = []
                    if !partition.normal.isEmpty {
                        elements.append(Self.triangleElement(partition.normal))
                        materials.append(original.materials[0])
                    }
                    elements.append(Self.triangleElement(partition.highlighted))
                    materials.append(selectedMaterial)
                    let geometry = SCNGeometry(sources: [source], elements: elements)
                    geometry.materials = materials
                    modelNode.geometry = geometry
                }
            }
        }

        /// A simplified display mesh has other triangles than the picked full
        /// mesh: the picked triangles are drawn on top as their own geometry.
        private func updateHighlightOverlay(on modelNode: SCNNode) {
            highlightOverlayNode?.removeFromParentNode()
            highlightOverlayNode = nil
            guard let mesh = cachedMesh, !pendingHighlightedTriangles.isEmpty else { return }
            var vertices: [Float] = []
            var indices: [UInt32] = []
            for triangle in pendingHighlightedTriangles where triangle >= 0 && triangle < mesh.triangleCount {
                for corner in 0..<3 {
                    let vertex = Int(mesh.indices[triangle * 3 + corner]) * 3
                    indices.append(UInt32(vertices.count / 3))
                    vertices.append(contentsOf: mesh.vertices[vertex..<(vertex + 3)])
                }
            }
            guard !indices.isEmpty,
                  let overlay = makeModelNode(mesh: STLMesh(boundingBox: mesh.boundingBox, vertices: vertices, indices: indices)) else { return }
            let material = SCNMaterial()
            material.diffuse.contents = NSColor.systemYellow
            material.lightingModel = .constant
            material.isDoubleSided = true
            material.readsFromDepthBuffer = false
            overlay.geometry?.materials = [material]
            overlay.renderingOrder = 10
            overlay.name = "stl-highlight"
            modelNode.parent?.addChildNode(overlay)
            highlightOverlayNode = overlay
        }

        private static func triangleElement(_ indices: [UInt32]) -> SCNGeometryElement {
            let data = indices.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometryElement(
                data: data, primitiveType: .triangles,
                primitiveCount: indices.count / 3,
                bytesPerIndex: MemoryLayout<UInt32>.size
            )
        }

        private func updateVectorMarkers(in scene: SCNScene) {
            guard pendingVectorMarkers != lastVectorMarkers else { return }
            lastVectorMarkers = pendingVectorMarkers
            vectorMarkersNode?.removeFromParentNode()
            vectorMarkersNode = nil
            guard let mesh = cachedMesh, !pendingVectorMarkers.isEmpty else { return }
            let span = max(mesh.boundingBox.maxX - mesh.boundingBox.minX,
                           mesh.boundingBox.maxY - mesh.boundingBox.minY,
                           mesh.boundingBox.maxZ - mesh.boundingBox.minZ)
            let group = SCNNode()
            for marker in pendingVectorMarkers { group.addChildNode(marker.node(on: mesh, span: Double(span))) }
            vectorMarkersNode = group
            scene.rootNode.addChildNode(group)
        }

        private func highlightCacheKey(_ triangles: [Int]) -> String {
            guard !triangles.isEmpty else { return "" }
            var hasher = Hasher()
            hasher.combine(triangles.count)
            hasher.combine(triangles[0])
            hasher.combine(triangles[triangles.count / 2])
            hasher.combine(triangles[triangles.count - 1])
            return String(hasher.finalize())
        }

        private func makeModelNode(mesh: STLMesh) -> SCNNode? {
            guard !mesh.vertices.isEmpty, !mesh.indices.isEmpty else { return nil }

            let vertexData = mesh.vertices.withUnsafeBufferPointer { Data(buffer: $0) }
            let source = SCNGeometrySource(
                data: vertexData,
                semantic: .vertex,
                vectorCount: mesh.vertices.count / 3,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )
            let indexData = mesh.indices.withUnsafeBufferPointer { Data(buffer: $0) }
            let element = SCNGeometryElement(
                data: indexData,
                primitiveType: .triangles,
                primitiveCount: mesh.indices.count / 3,
                bytesPerIndex: MemoryLayout<UInt32>.size
            )
            let geometry = SCNGeometry(sources: [source], elements: [element])
            let material = SCNMaterial()
            material.diffuse.contents = NSColor.controlAccentColor
            material.lightingModel = .blinn
            material.isDoubleSided = true
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.name = "stl-model"
            return node
        }

        /// Translucent indigo face of the domain box for a symmetry plane.
        private func makeSymmetryPlane(_ patch: String, domain: ComputationalDomain) -> SCNNode? {
            makeDomainFace(patch, domain: domain, color: .systemIndigo, alpha: 0.3, name: "symmetry-plane-\(patch)")
        }

        @MainActor func showBoxes(_ boxes: [PreviewBox], onChange: ((PreviewBox) -> Void)?, in view: SCNView) {
            guard let scene = view.scene, !boxes.isEmpty || boxLayer != nil else { return }
            let layer = boxLayer ?? PreviewBoxLayer()
            boxLayer = layer
            layer.onChange = onChange
            layer.update(boxes, in: scene)
            (view as? PreviewSCNView)?.boxLayer = layer
        }

        /// Translucent face (xmin … zmax) of the domain box with an outline.
        private func makeDomainFace(
            _ patch: String, domain: ComputationalDomain, color: NSColor, alpha: CGFloat, name: String
        ) -> SCNNode? {
            guard patch.count == 4, let axis = ["x", "y", "z"].firstIndex(of: String(patch.prefix(1))) else { return nil }
            let isMax = patch.hasSuffix("max")
            let low = SIMD3<Float>(Float(domain.minX), Float(domain.minY), Float(domain.minZ))
            let high = SIMD3<Float>(Float(domain.maxX), Float(domain.maxY), Float(domain.maxZ))
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            func corner(_ a: Bool, _ b: Bool) -> SCNVector3 {
                var p = low
                p[axis] = isMax ? high[axis] : low[axis]
                p[u] = a ? high[u] : low[u]
                p[v] = b ? high[v] : low[v]
                return SCNVector3(p.x, p.y, p.z)
            }
            let corners = [corner(false, false), corner(true, false), corner(true, true), corner(false, true)]
            let source = SCNGeometrySource(vertices: corners)
            let fill = SCNGeometryElement(indices: [UInt16(0), 1, 2, 0, 2, 3], primitiveType: .triangles)
            let outline = SCNGeometryElement(indices: [UInt16(0), 1, 1, 2, 2, 3, 3, 0], primitiveType: .line)
            let fillMaterial = SCNMaterial()
            fillMaterial.diffuse.contents = color.withAlphaComponent(alpha)
            fillMaterial.lightingModel = .constant
            fillMaterial.isDoubleSided = true
            fillMaterial.writesToDepthBuffer = false
            fillMaterial.blendMode = .alpha
            let lineMaterial = SCNMaterial()
            lineMaterial.diffuse.contents = color
            lineMaterial.lightingModel = .constant
            let geometry = SCNGeometry(sources: [source], elements: [fill, outline])
            geometry.materials = [fillMaterial, lineMaterial]
            let node = SCNNode(geometry: geometry)
            node.name = name
            node.renderingOrder = 10
            return node
        }

        private func makeWireframe(domain: ComputationalDomain) -> SCNNode {
            let minV = SCNVector3(Float(domain.minX), Float(domain.minY), Float(domain.minZ))
            let maxV = SCNVector3(Float(domain.maxX), Float(domain.maxY), Float(domain.maxZ))
            let corners = [
                SCNVector3(minV.x, minV.y, minV.z), SCNVector3(maxV.x, minV.y, minV.z),
                SCNVector3(maxV.x, maxV.y, minV.z), SCNVector3(minV.x, maxV.y, minV.z),
                SCNVector3(minV.x, minV.y, maxV.z), SCNVector3(maxV.x, minV.y, maxV.z),
                SCNVector3(maxV.x, maxV.y, maxV.z), SCNVector3(minV.x, maxV.y, maxV.z)
            ]
            let edges = [(0,1),(1,2),(2,3),(3,0),(4,5),(5,6),(6,7),(7,4),(0,4),(1,5),(2,6),(3,7)]
            var vertices: [Float] = []
            for (a, b) in edges {
                let s = corners[a], e = corners[b]
                vertices += [Float(s.x), Float(s.y), Float(s.z), Float(e.x), Float(e.y), Float(e.z)]
            }
            let data = vertices.withUnsafeBufferPointer { Data(buffer: $0) }
            let source = SCNGeometrySource(
                data: data, semantic: .vertex, vectorCount: vertices.count / 3,
                usesFloatComponents: true, componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )
            let element = SCNGeometryElement(
                data: nil, primitiveType: .line, primitiveCount: edges.count, bytesPerIndex: 0
            )
            // Build indices explicitly
            var indices: [UInt32] = []
            for i in 0..<UInt32(edges.count * 2) { indices.append(i) }
            let indexData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
            let lineElement = SCNGeometryElement(
                data: indexData, primitiveType: .line, primitiveCount: edges.count,
                bytesPerIndex: MemoryLayout<UInt32>.size
            )
            let geometry = SCNGeometry(sources: [source], elements: [lineElement])
            let material = SCNMaterial()
            material.diffuse.contents = NSColor.secondaryLabelColor
            material.lightingModel = .constant
            geometry.materials = [material]
            _ = element
            return SCNNode(geometry: geometry)
        }

        private func makeFlowArrow(domain: ComputationalDomain, direction: CFDFlowDirection, velocity: Double) -> SCNNode {
            let span = max(domain.length, domain.width, domain.height)
            let scale = max(0.15, min(2.8, velocity / 30.0))
            let length = span * 0.12 * scale

            let shaft = SCNCylinder(radius: length * 0.04, height: length * 0.75)
            shaft.firstMaterial?.diffuse.contents = NSColor.systemOrange
            let shaftNode = SCNNode(geometry: shaft)

            let cone = SCNCone(topRadius: 0, bottomRadius: length * 0.1, height: length * 0.25)
            cone.firstMaterial?.diffuse.contents = NSColor.systemOrange
            let coneNode = SCNNode(geometry: cone)
            coneNode.position = SCNVector3(0, length * 0.5, 0)

            let group = SCNNode()
            group.addChildNode(shaftNode)
            group.addChildNode(coneNode)

            // SceneKit's look rotation is ambiguous when the flow is parallel
            // to its up vector. Rotate the arrow's local +Y axis explicitly.
            switch direction {
            case .plusY: break
            case .minusY: group.simdOrientation = simd_quatf(angle: .pi, axis: SIMD3<Float>(1, 0, 0))
            case .plusX: group.simdOrientation = simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(0, 0, 1))
            case .minusX: group.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
            case .plusZ: group.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(1, 0, 0))
            case .minusZ: group.simdOrientation = simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(1, 0, 0))
            }

            // Place on inlet face center.
            let c = domain.center
            var ox = c.0, oy = c.1, oz = c.2
            switch direction {
            case .plusX: ox = domain.minX
            case .minusX: ox = domain.maxX
            case .plusY: oy = domain.minY
            case .minusY: oy = domain.maxY
            case .plusZ: oz = domain.minZ
            case .minusZ: oz = domain.maxZ
            }
            group.position = SCNVector3(ox, oy, oz)
            return group
        }

        private func makeAxes(anchor: SCNVector3, length: Double) -> SCNNode {
            let root = SCNNode()
            func axis(_ color: NSColor, to end: SCNVector3) -> SCNNode {
                let vertices: [Float] = [
                    Float(anchor.x), Float(anchor.y), Float(anchor.z),
                    Float(end.x), Float(end.y), Float(end.z)
                ]
                let data = vertices.withUnsafeBufferPointer { Data(buffer: $0) }
                let source = SCNGeometrySource(
                    data: data, semantic: .vertex, vectorCount: 2,
                    usesFloatComponents: true, componentsPerVector: 3,
                    bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                    dataStride: MemoryLayout<Float>.size * 3
                )
                let indices: [UInt32] = [0, 1]
                let indexData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
                let element = SCNGeometryElement(
                    data: indexData, primitiveType: .line, primitiveCount: 1,
                    bytesPerIndex: MemoryLayout<UInt32>.size
                )
                let geometry = SCNGeometry(sources: [source], elements: [element])
                let material = SCNMaterial()
                material.diffuse.contents = color
                material.lightingModel = .constant
                geometry.materials = [material]
                return SCNNode(geometry: geometry)
            }
            root.addChildNode(axis(.systemRed, to: SCNVector3(anchor.x + CGFloat(length), anchor.y, anchor.z)))
            root.addChildNode(axis(.systemGreen, to: SCNVector3(anchor.x, anchor.y + CGFloat(length), anchor.z)))
            root.addChildNode(axis(.systemBlue, to: SCNVector3(anchor.x, anchor.y, anchor.z + CGFloat(length))))
            return root
        }

        private func orbitPivot() -> SCNVector3 {
            if let domain = pendingDomain {
                let c = domain.center
                return SCNVector3(c.0, c.1, c.2)
            }
            if let modelNode {
                let (minB, maxB) = modelNode.boundingBox
                let worldMin = modelNode.convertPosition(minB, to: nil)
                let worldMax = modelNode.convertPosition(maxB, to: nil)
                return SCNVector3(
                    (worldMin.x + worldMax.x) / 2,
                    (worldMin.y + worldMax.y) / 2,
                    (worldMin.z + worldMax.z) / 2
                )
            }
            return SCNVector3Zero
        }

        private func updateOrbitPivot(in view: SCNView) {
            let pivot = orbitPivot()
            view.defaultCameraController.automaticTarget = false
            view.defaultCameraController.interactionMode = .orbitArcball
            view.defaultCameraController.target = pivot
        }

        private func fitCamera(in view: SCNView) {
            let minimum: SCNVector3
            let maximum: SCNVector3
            if let domain = pendingDomain {
                minimum = SCNVector3(domain.minX, domain.minY, domain.minZ)
                maximum = SCNVector3(domain.maxX, domain.maxY, domain.maxZ)
            } else if let modelNode {
                let (minB, maxB) = modelNode.boundingBox
                minimum = modelNode.convertPosition(minB, to: nil)
                maximum = modelNode.convertPosition(maxB, to: nil)
            } else {
                minimum = SCNVector3(-50, -50, -50)
                maximum = SCNVector3(50, 50, 50)
            }
            if pendingDomain != nil {
                // CFD: flow from the left, vertical axis up.
                let aligned = PreviewCameraFit.flowAligned(.isometric, flow: pendingFlow, up: pendingUp)
                PreviewCameraFit.apply(to: view, min: minimum, max: maximum,
                                       direction: aligned.direction, up: aligned.up)
            } else {
                PreviewCameraFit.apply(to: view, min: minimum, max: maximum,
                                       direction: SCNVector3(1.35, 0.85, 1.35))
            }
            updateOrbitPivot(in: view)
        }
    }
}

final class PreviewSCNView: SCNView {
    private var spaceMouseTracking: NSTrackingArea?
    var onValidLayout: ((PreviewSCNView) -> Void)?
    var onPick: ((PreviewSCNView, CGPoint) -> Void)?
    var pickEnabled = false
    /// Modifier keys of the click that started the latest pick (Shift extends
    /// a face selection). Read by the pick handler after the off-main ray test.
    nonisolated(unsafe) static var lastPickModifiers: NSEvent.ModifierFlags = []
    /// CAD-style picking: a click (no drag) picks, a drag still orbits the camera.
    var picksOnClickOnly = false
    private var clickStart: CGPoint?
    var boxLayer: PreviewBoxLayer?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.shift),
              let cameraNode = pointOfView, let camera = cameraNode.camera else {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 12
        guard delta != 0 else { return }
        let factor = exp(Double(-delta) * 0.008)
        if camera.usesOrthographicProjection {
            camera.orthographicScale = min(1_000_000, max(0.0001, camera.orthographicScale * factor))
        } else {
            let target = defaultCameraController.target
            let offset = SIMD3<Double>(
                Double(cameraNode.position.x - target.x),
                Double(cameraNode.position.y - target.y),
                Double(cameraNode.position.z - target.z)
            )
            let distance = simd_length(offset)
            guard distance > 0 else { return }
            let next = min(1_000_000, max(0.0001, distance * factor))
            let zoomedOffset = offset / distance * next
            cameraNode.position = SCNVector3(
                target.x + CGFloat(zoomedOffset.x),
                target.y + CGFloat(zoomedOffset.y),
                target.z + CGFloat(zoomedOffset.z)
            )
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = spaceMouseTracking { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        spaceMouseTracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { SpaceMouseNavigation.shared.focus(self) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { SpaceMouseNavigation.shared.release(self) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { renderBriefly() }
    }

    private var renderGeneration = 0

    /// SceneKit draws a view again when its scene or camera changes. A fresh or
    /// resized view gets a second of continuous frames so that it never stays
    /// blank; running at 60 fps all the time only heats the machine.
    func renderBriefly() {
        renderGeneration += 1
        let generation = renderGeneration
        rendersContinuously = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.renderGeneration == generation else { return }
            self.rendersContinuously = false
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 1, bounds.height > 1 else { return }
        renderBriefly()
        onValidLayout?(self)
    }

    override func mouseDragged(with event: NSEvent) {
        if boxLayer?.continueDrag(in: self, to: convert(event.locationInWindow, from: nil)) == true { return }
        super.mouseDragged(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        SpaceMouseNavigation.shared.focus(self)
        if boxLayer?.beginDrag(in: self, at: convert(event.locationInWindow, from: nil)) == true { return }
        if pickEnabled && picksOnClickOnly {
            window?.makeFirstResponder(self)
            clickStart = convert(event.locationInWindow, from: nil)
            super.mouseDown(with: event)
            return
        }
        if pickEnabled {
            window?.makeFirstResponder(self)
            let point = convert(event.locationInWindow, from: nil)
            Self.lastPickModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            onPick?(self, point)
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if boxLayer?.endDrag() == true { return }
        super.mouseUp(with: event)
        guard pickEnabled, picksOnClickOnly, let start = clickStart else { return }
        clickStart = nil
        let point = convert(event.locationInWindow, from: nil)
        if hypot(point.x - start.x, point.y - start.y) < 4 {
            Self.lastPickModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            onPick?(self, point)
        }
    }
}

/// What the preview shows over the 3D view while or instead of a model.
enum GeometryPreviewLoadStatus: Equatable {
    case loading(String)
    case failed(String)
    case simplified(shown: Int, total: Int)

    var message: String {
        switch self {
        case .loading(let name):
            return String(format: L("Loading %@…"), name)
        case .failed(let detail):
            return String(format: L("Geometry could not be displayed: %@"), detail)
        case .simplified(let shown, let total):
            return String(format: L("Simplified preview: %@ of %@ triangles"), shown.formatted(), total.formatted())
        }
    }
}

final class PreviewHostNSView: NSView {
    let scnView = PreviewSCNView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let badge = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scnView.autoresizingMask = [.width, .height]
        scnView.frame = bounds
        addSubview(scnView)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        statusLabel.alignment = .center
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        badge.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        badge.textColor = .secondaryLabelColor
        for view in [spinner, statusLabel, badge] as [NSView] {
            view.isHidden = true
            addSubview(view)
        }
    }

    func showStatus(_ status: GeometryPreviewLoadStatus?) {
        spinner.stopAnimation(nil)
        statusLabel.isHidden = true
        badge.isHidden = true
        switch status {
        case .loading:
            statusLabel.stringValue = status?.message ?? ""
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.isHidden = false
            spinner.startAnimation(nil)
        case .failed:
            statusLabel.stringValue = status?.message ?? ""
            statusLabel.textColor = .systemOrange
            statusLabel.isHidden = false
        case .simplified:
            badge.stringValue = status?.message ?? ""
            badge.isHidden = false
        case nil:
            break
        }
        setAccessibilityValue(status?.message)
        needsLayout = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        scnView.frame = bounds
        let width = max(bounds.width - 40, 40)
        let labelHeight = statusLabel.sizeThatFits(NSSize(width: width, height: 200)).height
        statusLabel.frame = NSRect(x: 20, y: bounds.midY - labelHeight / 2 - 12, width: width, height: labelHeight)
        spinner.frame = NSRect(x: bounds.midX - 8, y: bounds.midY + 4, width: 16, height: 16)
        badge.sizeToFit()
        badge.frame.origin = NSPoint(x: 10, y: isFlipped ? bounds.height - badge.frame.height - 8 : 8)
    }

    func applySize(_ size: NSSize) {
        let resolved = NSSize(width: max(size.width, 420), height: max(size.height, 280))
        if frame.size != resolved {
            setFrameSize(resolved)
        }
        scnView.frame = NSRect(origin: .zero, size: resolved)
    }
}
