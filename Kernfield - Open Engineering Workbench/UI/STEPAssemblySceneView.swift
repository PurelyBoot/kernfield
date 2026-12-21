//
//  STEPAssemblySceneView.swift
//  Kernfield - Open Engineering Workbench
//
//  The STEP itself in the import sheet, not an STL: one SceneKit node per
//  part (its OpenCASCADE display mesh with smooth normals), coloured by main
//  sub-assembly. Leaving a part out only hides its node, so the view follows
//  every click at once; nothing is rewritten or simplified. Mirrored parts
//  are a second node with the same geometry and a mirror transform.
//

import AppKit
import SceneKit
import simd
import SwiftUI

/// Builds the per-part display meshes once, off the main thread.
enum STEPAssemblySceneBuilder {
    struct Part: @unchecked Sendable {
        let index: Int
        let geometry: SCNGeometry
        let boundsMin: SIMD3<Float>
        let boundsMax: SIMD3<Float>
    }

    static func build(structure: STEPAssemblyStructure) throws -> [Part] {
        let data = try Data(contentsOf: structure.previewSTLURL, options: .mappedIfSafe)
        guard data.count >= 84 else { throw STLAnalyzerError.unreadable }
        let body = data.subdata(in: 84..<data.count)
        let offsets = structure.partTriangleOffsets
        let count = structure.parts.count
        let results = UnsafeMutableBufferPointer<Part?>.allocate(capacity: count)
        results.initialize(repeating: nil)
        defer { results.deallocate() }
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let range = offsets[index]..<offsets[index + 1]
            guard !range.isEmpty else { return }
            let mesh = STEPPartDisplayMesh.build(stlTriangles: body, range: range)
            guard !mesh.isEmpty else { return }
            results[index] = Part(index: index, geometry: geometry(for: mesh), boundsMin: mesh.boundsMin, boundsMax: mesh.boundsMax)
        }
        return results.compactMap { $0 }
    }

    static func geometry(for mesh: STEPPartDisplayMesh) -> SCNGeometry {
        let vertices = SCNGeometrySource(vertices: mesh.positions.map { SCNVector3($0.x, $0.y, $0.z) })
        let normals = SCNGeometrySource(normals: mesh.normals.map { SCNVector3($0.x, $0.y, $0.z) })
        let element = SCNGeometryElement(indices: mesh.indices, primitiveType: .triangles)
        return SCNGeometry(sources: [vertices, normals], elements: [element])
    }

    /// Main sub-assemblies: the children of the first node that branches.
    static func colorGroups(of structure: STEPAssemblyStructure) -> [Int] {
        var level = structure.roots
        while level.count == 1, let children = level[0].children, !children.isEmpty { level = children }
        var group = [Int](repeating: 0, count: structure.parts.count)
        for (k, node) in level.enumerated() {
            for part in node.partRange where part < group.count { group[part] = k }
        }
        return group
    }

    static let palette: [NSColor] = [
        NSColor(calibratedRed: 0.62, green: 0.66, blue: 0.72, alpha: 1),
        NSColor(calibratedRed: 0.36, green: 0.55, blue: 0.80, alpha: 1),
        NSColor(calibratedRed: 0.86, green: 0.55, blue: 0.30, alpha: 1),
        NSColor(calibratedRed: 0.45, green: 0.68, blue: 0.45, alpha: 1),
        NSColor(calibratedRed: 0.70, green: 0.48, blue: 0.70, alpha: 1),
        NSColor(calibratedRed: 0.82, green: 0.72, blue: 0.35, alpha: 1),
        NSColor(calibratedRed: 0.40, green: 0.70, blue: 0.72, alpha: 1),
        NSColor(calibratedRed: 0.78, green: 0.42, blue: 0.42, alpha: 1),
        NSColor(calibratedRed: 0.55, green: 0.55, blue: 0.40, alpha: 1),
        NSColor(calibratedRed: 0.50, green: 0.50, blue: 0.62, alpha: 1)
    ]
}

struct STEPAssemblySceneView: NSViewRepresentable {
    let structure: STEPAssemblyStructure
    let selection: STEPAssemblySelection
    let selectedPath: String?
    let fitRequest: Int
    let onPickPart: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PreviewHostNSView {
        let host = PreviewHostNSView(frame: NSRect(x: 0, y: 0, width: 420, height: 280))
        let view = host.scnView
        view.scene = SCNScene()
        view.allowsCameraControl = true
        view.defaultCameraController.automaticTarget = false
        view.defaultCameraController.interactionMode = .orbitArcball
        view.defaultCameraController.inertiaEnabled = true
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .windowBackgroundColor
        view.pickEnabled = true
        view.picksOnClickOnly = true
        context.coordinator.setup(view: view, host: host)
        view.onValidLayout = { [weak coordinator = context.coordinator] view in coordinator?.didLayout(view) }
        view.onPick = { [weak coordinator = context.coordinator] view, point in coordinator?.pick(in: view, at: point) }
        context.coordinator.update(self, in: view)
        return host
    }

    func updateNSView(_ host: PreviewHostNSView, context: Context) {
        context.coordinator.update(self, in: host.scnView)
    }

    @MainActor
    final class Coordinator {
        private weak var host: PreviewHostNSView?
        private var root = SCNNode()
        private var partNodes: [Int: SCNNode] = [:]
        private var mirrorNodes: [Int: SCNNode] = [:]
        private var groupMaterials: [SCNMaterial] = []
        private var partGroup: [Int] = []
        private let highlight: SCNMaterial = {
            let m = SCNMaterial()
            m.diffuse.contents = NSColor.systemYellow
            m.emission.contents = NSColor.systemOrange.withAlphaComponent(0.35)
            m.isDoubleSided = true
            m.lightingModel = .blinn
            return m
        }()
        private var loadedURL: URL?
        private var isLoaded = false
        private var hasLayout = false
        private var needsFit = true
        private var lastFitRequest = 0
        private var shownSelection: STEPAssemblySelection?
        private var highlighted: [Int] = []
        private var highlightedPath: String?
        private var latest: STEPAssemblySceneView?
        private var onPickPart: ((Int) -> Void)?
        private var structure: STEPAssemblyStructure?

        func setup(view: PreviewSCNView, host: PreviewHostNSView) {
            self.host = host
            guard let scene = view.scene else { return }
            let cameraNode = SCNNode()
            let camera = SCNCamera()
            camera.automaticallyAdjustsZRange = true
            camera.fieldOfView = 50
            cameraNode.camera = camera
            scene.rootNode.addChildNode(cameraNode)
            view.pointOfView = cameraNode
            for (type, intensity, angles) in [
                (SCNLight.LightType.ambient, 380.0, SCNVector3Zero),
                (.directional, 750, SCNVector3(-0.6, 0.55, 0.05)),
                (.directional, 450, SCNVector3(0.7, -2.2, 0.3))
            ] {
                let node = SCNNode()
                node.light = SCNLight()
                node.light?.type = type
                node.light?.intensity = intensity
                node.eulerAngles = angles
                scene.rootNode.addChildNode(node)
            }
            scene.rootNode.addChildNode(root)
        }

        func didLayout(_ view: PreviewSCNView) {
            hasLayout = true
            fitIfNeeded(view)
        }

        func update(_ config: STEPAssemblySceneView, in view: PreviewSCNView) {
            latest = config
            onPickPart = config.onPickPart
            structure = config.structure
            if loadedURL != config.structure.previewSTLURL {
                load(config.structure, in: view)
                return
            }
            guard isLoaded else { return }
            apply(selection: config.selection)
            applyHighlight(path: config.selectedPath)
            if config.fitRequest != lastFitRequest {
                lastFitRequest = config.fitRequest
                needsFit = true
            }
            fitIfNeeded(view)
        }

        private func load(_ structure: STEPAssemblyStructure, in view: PreviewSCNView) {
            loadedURL = structure.previewSTLURL
            isLoaded = false
            root.childNodes.forEach { $0.removeFromParentNode() }
            partNodes = [:]
            mirrorNodes = [:]
            shownSelection = nil
            highlighted = []
            highlightedPath = nil
            host?.showStatus(.loading(L("STEP parts")))
            let url = structure.previewSTLURL
            Task.detached(priority: .userInitiated) {
                let parts = (try? STEPAssemblySceneBuilder.build(structure: structure)) ?? []
                let groups = STEPAssemblySceneBuilder.colorGroups(of: structure)
                await MainActor.run { [weak self] in
                    guard let self, self.loadedURL == url else { return }
                    self.install(parts: parts, groups: groups)
                    if let latest = self.latest { self.update(latest, in: view) }
                }
            }
        }

        private func install(parts: [STEPAssemblySceneBuilder.Part], groups: [Int]) {
            partGroup = groups
            groupMaterials = STEPAssemblySceneBuilder.palette.map { color in
                let m = SCNMaterial()
                m.diffuse.contents = color
                m.specular.contents = NSColor(white: 0.25, alpha: 1)
                m.shininess = 0.3
                m.isDoubleSided = true
                m.lightingModel = .blinn
                return m
            }
            for part in parts {
                part.geometry.materials = [material(for: part.index)]
                let node = SCNNode(geometry: part.geometry)
                node.name = "\(part.index)"
                root.addChildNode(node)
                partNodes[part.index] = node
            }
            isLoaded = true
            needsFit = true
            host?.showStatus(parts.isEmpty ? .failed(L("No part could be displayed.")) : nil)
        }

        private func material(for part: Int) -> SCNMaterial {
            let group = part < partGroup.count ? partGroup[part] : 0
            return groupMaterials[group % max(groupMaterials.count, 1)]
        }

        private func apply(selection: STEPAssemblySelection) {
            guard let structure, shownSelection != selection else { return }
            let planeChanged = shownSelection?.mirrorPlane != selection.mirrorPlane
            shownSelection = selection
            let states = selection.partStates(in: structure)
            let transform = mirrorTransform(selection.mirrorPlane)
            for (index, state) in states.enumerated() {
                guard let node = partNodes[index] else { continue }
                node.isHidden = !state.included
                if state.mirrored {
                    let copy: SCNNode
                    if let existing = mirrorNodes[index] {
                        copy = existing
                        if planeChanged { copy.transform = transform }
                    } else {
                        copy = SCNNode(geometry: node.geometry)
                        copy.name = "\(index)"
                        copy.transform = transform
                        root.addChildNode(copy)
                        mirrorNodes[index] = copy
                    }
                    copy.isHidden = false
                } else {
                    mirrorNodes[index]?.isHidden = true
                }
            }
        }

        private func mirrorTransform(_ plane: STEPMirrorPlane) -> SCNMatrix4 {
            var m = SCNMatrix4Identity
            let shift = CGFloat(2 * plane.offset)
            switch plane.axis {
            case .x: m.m11 = -1; m.m41 = shift
            case .y: m.m22 = -1; m.m42 = shift
            case .z: m.m33 = -1; m.m43 = shift
            }
            return m
        }

        private func applyHighlight(path: String?) {
            guard path != highlightedPath else { return }
            for part in highlighted {
                partNodes[part]?.geometry?.materials = [material(for: part)]
            }
            highlighted = []
            highlightedPath = path
            guard let path, let node = structure?.node(at: path) else { return }
            for part in node.partRange {
                guard let geometry = partNodes[part]?.geometry else { continue }
                geometry.materials = [highlight]
                highlighted.append(part)
            }
        }

        private func fitIfNeeded(_ view: PreviewSCNView) {
            guard needsFit, isLoaded, hasLayout else { return }
            var lo = SIMD3<Double>(repeating: .greatestFiniteMagnitude)
            var hi = SIMD3<Double>(repeating: -.greatestFiniteMagnitude)
            for node in partNodes.values.concatenated(mirrorNodes.values) where !node.isHidden {
                let (a, b) = node.boundingBox
                for corner in [a, b] {
                    let world = node.convertPosition(corner, to: nil)
                    let p = SIMD3<Double>(Double(world.x), Double(world.y), Double(world.z))
                    lo = simd_min(lo, p)
                    hi = simd_max(hi, p)
                }
            }
            guard lo.x <= hi.x else { return }
            needsFit = false
            PreviewCameraFit.apply(
                to: view,
                min: SCNVector3(lo.x, lo.y, lo.z),
                max: SCNVector3(hi.x, hi.y, hi.z),
                direction: SCNVector3(1.35, 0.85, 1.35)
            )
        }

        func pick(in view: PreviewSCNView, at point: CGPoint) {
            let hits = view.hitTest(point, options: [
                .searchMode: SCNHitTestSearchMode.closest.rawValue,
                .ignoreHiddenNodes: true,
                .backFaceCulling: false
            ])
            guard let name = hits.first?.node.name, let index = Int(name) else { return }
            onPickPart?(index)
        }
    }
}

private extension Dictionary.Values {
    func concatenated(_ other: Dictionary.Values) -> [Value] { Array(self) + Array(other) }
}
