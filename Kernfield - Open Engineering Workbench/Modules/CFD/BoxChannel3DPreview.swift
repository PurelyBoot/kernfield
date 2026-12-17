//
//  BoxChannel3DPreview.swift
//  Kernfield - Open Engineering Workbench
//
//  SceneKit preview of the user-defined box channel. Drag to orbit, pinch or
//  scroll to zoom, two-finger drag to pan (as in the other 3D viewers). A
//  click on any of the six faces — including the inlet/outlet faces at the
//  ends — toggles it in the shared face selection; the selection opens the
//  boundary editor. The cell grid and a coordinate-system triad are overlays.
//

import AppKit
import SceneKit
import SwiftUI

private func boxKindNSColor(_ kind: CFDBoxBoundaryKind) -> NSColor {
    let color: NSColor
    switch kind {
    case .inlet: color = .systemBlue
    case .outlet: color = .systemGreen
    case .fixedWall: color = .systemGray
    case .movingWall: color = .systemOrange
    case .slip: color = .systemTeal
    case .symmetry: color = .systemIndigo
    case .empty: color = .systemPurple
    }
    return color.sceneColor
}

extension NSColor {
    /// SceneKit does not resolve dynamic catalog colours reliably: pin to sRGB.
    var sceneColor: NSColor { usingColorSpace(.sRGB) ?? self }
}

struct BoxChannel3DPreview: View {
    let settings: CFDBoxChannelSettings
    @Binding var selectedFaces: Set<CFDBoxFace>
    @Binding var showsGrid: Bool
    var cellsAreMeshed: Bool
    var onEdit: (() -> Void)?

    @State private var resetToken = 0

    var body: some View {
        ZStack {
            BoxChannelSceneRepresentable(
                settings: settings,
                selectedFaces: selectedFaces,
                showsGrid: showsGrid,
                cellsAreMeshed: cellsAreMeshed,
                resetToken: resetToken,
                onToggleFace: { face in selectedFaces = selectedFaces.toggling(face) }
            )
            VStack {
                HStack(alignment: .top) {
                    Spacer()
                    toolbar
                }
                Spacer()
                HStack(alignment: .bottom) {
                    Spacer(minLength: 80)
                    if let onEdit, !selectedFaces.isEmpty {
                        Button(action: onEdit) {
                            Label(
                                String(format: L("Edit %lld selected faces…"), selectedFaces.count),
                                systemImage: "slider.horizontal.3"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
            }
            .padding(8)
        }
        .animation(.easeInOut(duration: 0.15), value: selectedFaces.isEmpty)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(L("Drag to rotate, pinch or scroll to zoom, two-finger drag to pan. Click a face to select it; Option-click selects the face behind."))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(L("Keyboard: use the wall buttons in the step to select faces; Tab reaches the cell-grid and reset controls of this preview."))
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            Toggle(isOn: $showsGrid) {
                Label(L("Cell grid"), systemImage: "grid")
            }
            .toggleStyle(.button)
            .help(cellsAreMeshed ? L("Show the generated cell grid on the faces") : L("Show the planned cell grid on the faces"))
            Button {
                resetToken += 1
            } label: {
                Label(L("Reset view"), systemImage: "arrow.counterclockwise")
                    .labelStyle(.iconOnly)
            }
            .help(L("Reset view"))
            .accessibilityLabel(L("Reset view"))
        }
        .controlSize(.small)
        .padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var accessibilityText: String {
        String(
            format: L("Box channel %@ × %@ × %@ mm, %lld × %lld × %lld cells."),
            String(format: "%.3g", settings.sizeMillimetres.x),
            String(format: "%.3g", settings.sizeMillimetres.y),
            String(format: "%.3g", settings.sizeMillimetres.z),
            settings.cellsX,
            settings.cellsY,
            settings.cellsZ
        )
    }

    /// Spoken selection state; face names ("X min") are language-neutral.
    private var accessibilityValue: String {
        guard !selectedFaces.isEmpty else { return "" }
        let names = selectedFaces.sorted().map(\.title).joined(separator: ", ")
        return String(format: L("%lld walls selected"), selectedFaces.count) + ": " + names
    }
}

// MARK: - SceneKit

enum BoxChannelFacePick {
    /// Home view direction (target → camera): looks at the X-min inlet end,
    /// the Y-min side and the top, with X pointing to the right.
    static let homeDirection = SIMD3<Double>(-1.25, -1.3, 0.85)

    /// Front face of a hit list sorted near → far, or the next one behind it.
    static func choose(from faces: [CFDBoxFace], behind: Bool) -> CFDBoxFace? {
        var unique: [CFDBoxFace] = []
        for face in faces where !unique.contains(face) { unique.append(face) }
        if behind, unique.count > 1 { return unique[1] }
        return unique.first
    }
}

/// In-plane drift of a face label toward one corner of its face, in tangent
/// axes. Opposite faces drift to opposite corners so the six labels spread out
/// instead of overlapping at the projected box centre (and clear the velocity
/// arrow at the face centre).
enum BoxChannelLabelDrift {
    static func of(_ face: CFDBoxFace) -> (Double, Double) {
        switch face {
        case .xMin: return (1, 1)
        case .xMax: return (-1, -1)
        case .yMin: return (1, 1)
        case .yMax: return (-1, -1)
        case .zMin: return (1, -1)
        case .zMax: return (-1, 1)
        }
    }
}

final class BoxChannelPreviewHostView: NSView {
    let scnView = PreviewSCNView()
    let triad = PreviewAxisTriadView(triadFrame: NSRect(x: 6, y: 6, width: 76, height: 76))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scnView.frame = bounds
        scnView.autoresizingMask = [.width, .height]
        addSubview(scnView)
        triad.autoresizingMask = [.maxXMargin, .maxYMargin]
        addSubview(triad)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        scnView.frame = bounds
    }
}

private struct BoxChannelSceneRepresentable: NSViewRepresentable {
    let settings: CFDBoxChannelSettings
    let selectedFaces: Set<CFDBoxFace>
    let showsGrid: Bool
    let cellsAreMeshed: Bool
    let resetToken: Int
    let onToggleFace: (CFDBoxFace) -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> BoxChannelPreviewHostView {
        let host = BoxChannelPreviewHostView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
        let view = host.scnView
        view.scene = SCNScene()
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = true
        view.defaultCameraController.automaticTarget = false
        view.defaultCameraController.interactionMode = .orbitArcball
        view.defaultCameraController.inertiaEnabled = true
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60
        view.pickEnabled = true
        view.picksOnClickOnly = true
        view.delegate = context.coordinator
        context.coordinator.setup(view: view, triad: host.triad)
        view.onValidLayout = { [weak coordinator = context.coordinator] view in
            coordinator?.viewDidLayout(view)
        }
        view.onPick = { [weak coordinator = context.coordinator] view, point in
            coordinator?.pick(in: view, at: point)
        }
        context.coordinator.update(self, in: view)
        return host
    }

    func updateNSView(_ host: BoxChannelPreviewHostView, context: Context) {
        context.coordinator.update(self, in: host.scnView)
    }

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        static let faceCategory = 1 << 2
        private let content = SCNNode()
        private weak var triad: PreviewAxisTriadView?
        private var onToggleFace: ((CFDBoxFace) -> Void)?
        private var lastContentKey = ""
        private var lastFitKey = ""
        private var lastResetToken = 0
        private var pending: BoxChannelSceneRepresentable?
        private var edgeColor = NSColor.darkGray
        private var gridColor = NSColor.gray
        private var labelColor = NSColor.black

        func setup(view: SCNView, triad: PreviewAxisTriadView) {
            self.triad = triad
            guard let root = view.scene?.rootNode else { return }
            let cameraNode = SCNNode()
            let camera = SCNCamera()
            camera.automaticallyAdjustsZRange = true
            cameraNode.camera = camera
            root.addChildNode(cameraNode)
            view.pointOfView = cameraNode

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 600
            root.addChildNode(ambient)
            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 600
            key.eulerAngles = SCNVector3(-0.6, 0.5, 0.1)
            root.addChildNode(key)
            root.addChildNode(content)
        }

        func update(_ spec: BoxChannelSceneRepresentable, in view: SCNView) {
            pending = spec
            onToggleFace = spec.onToggleFace
            guard view.bounds.width > 1, view.bounds.height > 1 else { return }
            apply(in: view)
        }

        func viewDidLayout(_ view: SCNView) { apply(in: view) }

        func pick(in view: SCNView, at point: CGPoint) {
            let hits = view.hitTest(point, options: [
                .searchMode: SCNHitTestSearchMode.all.rawValue,
                .categoryBitMask: Self.faceCategory
            ])
            let faces = hits.compactMap { $0.node.name.flatMap(CFDBoxFace.init(sceneNodeName:)) }
            // Option-click reaches the face behind the front one (the box is see-through).
            let wantsBehind = NSEvent.modifierFlags.contains(.option)
            guard let face = BoxChannelFacePick.choose(from: faces, behind: wantsBehind) else { return }
            onToggleFace?(face)
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let camera = renderer.pointOfView, let view = renderer as? SCNView else { return }
            let target = view.defaultCameraController.target
            let p = camera.presentation.worldPosition
            let up = camera.presentation.worldUp
            let direction = SIMD3<Double>(Double(p.x - target.x), Double(p.y - target.y), Double(p.z - target.z))
            let upVector = SIMD3<Double>(Double(up.x), Double(up.y), Double(up.z))
            DispatchQueue.main.async { [weak self] in self?.triad?.sync(direction: direction, up: upVector) }
        }

        private func apply(in view: SCNView) {
            guard let spec = pending, let scene = view.scene else { return }
            let background: NSColor = spec.colorScheme == .dark
                ? NSColor(calibratedWhite: 0.14, alpha: 1)
                : NSColor(calibratedWhite: 0.92, alpha: 1)
            view.backgroundColor = background
            scene.background.contents = background

            let geometry = CFDBoxSceneGeometry(settings: spec.settings)
            let contentKey = "\(String(describing: spec.settings))|\(spec.selectedFaces.sorted())|\(spec.showsGrid)|\(spec.cellsAreMeshed)|\(spec.colorScheme)"
            if contentKey != lastContentKey {
                lastContentKey = contentKey
                rebuild(spec: spec, geometry: geometry)
            }
            let fitKey = "\(geometry.size)|\(Int(view.bounds.width))x\(Int(view.bounds.height))"
            if fitKey != lastFitKey || spec.resetToken != lastResetToken {
                let animated = spec.resetToken != lastResetToken
                lastFitKey = fitKey
                lastResetToken = spec.resetToken
                fitCamera(in: view, geometry: geometry, animated: animated)
            }
        }

        private func fitCamera(in view: SCNView, geometry: CFDBoxSceneGeometry, animated: Bool) {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = animated ? 0.35 : 0
            PreviewCameraFit.apply(
                to: view,
                min: SCNVector3(0, 0, 0),
                max: SCNVector3(geometry.size.x, geometry.size.y, geometry.size.z),
                direction: SCNVector3(BoxChannelFacePick.homeDirection.x, BoxChannelFacePick.homeDirection.y, BoxChannelFacePick.homeDirection.z),
                up: SCNVector3(0, 0, 1),
                scale: 1.12
            )
            SCNTransaction.commit()
            let c = geometry.center
            view.defaultCameraController.target = SCNVector3(c.x, c.y, c.z)
        }

        // MARK: Scene content

        private func rebuild(spec: BoxChannelSceneRepresentable, geometry: CFDBoxSceneGeometry) {
            content.childNodes.forEach { $0.removeFromParentNode() }
            let settings = spec.settings
            let span = geometry.span
            let cells = [settings.cellsX, settings.cellsY, settings.cellsZ]
            let isDark = spec.colorScheme == .dark
            edgeColor = NSColor(calibratedWhite: isDark ? 0.85 : 0.25, alpha: 1).sceneColor
            gridColor = NSColor(calibratedWhite: isDark ? 0.75 : 0.35, alpha: 1).sceneColor
            labelColor = NSColor(calibratedWhite: isDark ? 0.92 : 0.12, alpha: 1).sceneColor

            for face in CFDBoxFace.allCases {
                let boundary = settings.boundary(face)
                let isSelected = spec.selectedFaces.contains(face)
                let hasError = !settings.validationErrors(for: face).isEmpty
                content.addChildNode(faceNode(face, geometry: geometry, kind: boundary.kind, selected: isSelected))
                content.addChildNode(outlineNode(
                    face, geometry: geometry,
                    color: hasError ? NSColor.systemRed.sceneColor : (isSelected ? NSColor.controlAccentColor.sceneColor : edgeColor),
                    inset: isSelected || hasError ? span * 0.004 : 0
                ))
                if spec.showsGrid {
                    let color = gridColor.withAlphaComponent(spec.cellsAreMeshed ? 0.85 : 0.55)
                    let lift = span * 0.0008
                    let n = SIMD3<Double>(face.outwardNormal.x, face.outwardNormal.y, face.outwardNormal.z) * lift
                    let lines = geometry.gridLines(on: face, cells: cells).map { ($0.0 + n, $0.1 + n) }
                    if let node = Self.lineNode(lines, color: color) { content.addChildNode(node) }
                }
                content.addChildNode(labelNode(face, boundary: boundary, geometry: geometry, selected: isSelected))
                if let arrow = velocityArrow(face, boundary: boundary, geometry: geometry) {
                    content.addChildNode(arrow)
                }
            }

            // Origin axes inside the scene, matching the corner triad.
            let axisLength = CGFloat(span * 0.1)
            for (direction, color) in [(SIMD3<Float>(1, 0, 0), NSColor.systemRed.sceneColor), (SIMD3<Float>(0, 1, 0), NSColor.systemGreen.sceneColor), (SIMD3<Float>(0, 0, 1), NSColor.systemBlue.sceneColor)] {
                content.addChildNode(PreviewAxisTriadView.arrow(direction: direction, color: color, length: axisLength, radius: axisLength * 0.025))
            }
        }

        private func faceNode(_ face: CFDBoxFace, geometry: CFDBoxSceneGeometry, kind: CFDBoxBoundaryKind, selected: Bool) -> SCNNode {
            let corners = geometry.corners(of: face).map { SCNVector3($0.x, $0.y, $0.z) }
            let normal = SCNVector3(face.outwardNormal.x, face.outwardNormal.y, face.outwardNormal.z)
            let source = SCNGeometrySource(vertices: corners)
            let normals = SCNGeometrySource(normals: Array(repeating: normal, count: 4))
            let element = SCNGeometryElement(indices: [UInt16(0), 1, 2, 0, 2, 3], primitiveType: .triangles)
            let quad = SCNGeometry(sources: [source, normals], elements: [element])
            let material = SCNMaterial()
            let base = selected ? NSColor.controlAccentColor.sceneColor : boxKindNSColor(kind)
            material.diffuse.contents = base.withAlphaComponent(selected ? 0.55 : (kind == .fixedWall ? 0.16 : 0.32))
            material.lightingModel = .constant
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            material.blendMode = .alpha
            quad.materials = [material]
            let node = SCNNode(geometry: quad)
            node.name = face.sceneNodeName
            node.categoryBitMask = Self.faceCategory
            node.renderingOrder = 10
            return node
        }

        private func outlineNode(_ face: CFDBoxFace, geometry: CFDBoxSceneGeometry, color: NSColor, inset: Double) -> SCNNode {
            var corners = geometry.corners(of: face)
            if inset > 0 {
                let c = geometry.center(of: face)
                corners = corners.map { p in
                    let d = c - p
                    let len = simd_length(d)
                    return len > inset * 2 ? p + d / len * inset : p
                }
            }
            let lines = (0..<4).map { (corners[$0], corners[($0 + 1) % 4]) }
            return Self.lineNode(lines, color: color) ?? SCNNode()
        }

        private func labelNode(_ face: CFDBoxFace, boundary: CFDBoxFaceBoundary, geometry: CFDBoxSceneGeometry, selected: Bool) -> SCNNode {
            let text = SCNText(string: "\(boundary.kind.title) · \(face.title)", extrusionDepth: 0)
            text.font = NSFont.systemFont(ofSize: 10, weight: selected ? .bold : .semibold)
            text.flatness = 0.3
            let material = SCNMaterial()
            material.diffuse.contents = selected ? NSColor.controlAccentColor.sceneColor : labelColor
            material.lightingModel = .constant
            material.readsFromDepthBuffer = false
            text.materials = [material]
            let textNode = SCNNode(geometry: text)
            let (minB, maxB) = textNode.boundingBox
            textNode.pivot = SCNMatrix4MakeTranslation((minB.x + maxB.x) / 2, (minB.y + maxB.y) / 2, 0)
            let scale = CGFloat(geometry.span * 0.0045)
            textNode.scale = SCNVector3(scale, scale, scale)
            textNode.renderingOrder = 30
            let holder = SCNNode()
            let n = SIMD3<Double>(face.outwardNormal.x, face.outwardNormal.y, face.outwardNormal.z)
            // Anchor the label off-centre, toward a per-face corner: the velocity
            // arrow sits at the face centre, and opposite faces would otherwise
            // stack their billboarded labels on top of each other.
            let (u, v) = CFDBoxSceneGeometry.tangentAxes(face)
            let drift = BoxChannelLabelDrift.of(face)
            var p = geometry.center(of: face) + n * geometry.span * 0.035
            p[u] += drift.0 * geometry.size[u] * 0.24
            p[v] += drift.1 * geometry.size[v] * 0.24
            holder.position = SCNVector3(p.x, p.y, p.z)
            holder.constraints = [SCNBillboardConstraint()]
            holder.addChildNode(textNode)
            return holder
        }

        /// Inlet/outlet velocity or moving-wall velocity as an arrow at the face centre.
        private func velocityArrow(_ face: CFDBoxFace, boundary: CFDBoxFaceBoundary, geometry: CFDBoxSceneGeometry) -> SCNNode? {
            let showsVelocity = boundary.kind == .movingWall || boundary.hasFixedVelocity
            let v = boundary.velocity
            guard showsVelocity, v.isFinite, v.length > 0 else { return nil }
            let length = CGFloat(geometry.span * 0.16)
            let direction = SIMD3<Float>(Float(v.x), Float(v.y), Float(v.z))
            let arrow = PreviewAxisTriadView.arrow(direction: direction, color: boxKindNSColor(boundary.kind), length: length, radius: length * 0.03)
            let c = geometry.center(of: face)
            // Inlet arrows end at the face, other arrows start there.
            let unit = simd_normalize(SIMD3<Double>(v.x, v.y, v.z))
            let start = boundary.kind == .inlet ? c - unit * Double(length) : c
            arrow.position = SCNVector3(start.x, start.y, start.z)
            return arrow
        }

        static func lineNode(_ lines: [(SIMD3<Double>, SIMD3<Double>)], color: NSColor) -> SCNNode? {
            guard !lines.isEmpty else { return nil }
            var vertices: [SCNVector3] = []
            vertices.reserveCapacity(lines.count * 2)
            for (a, b) in lines {
                vertices.append(SCNVector3(a.x, a.y, a.z))
                vertices.append(SCNVector3(b.x, b.y, b.z))
            }
            let indices = (0..<UInt32(vertices.count)).map { $0 }
            let geometry = SCNGeometry(
                sources: [SCNGeometrySource(vertices: vertices)],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .line)]
            )
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.lightingModel = .constant
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.renderingOrder = 20
            return node
        }
    }
}
