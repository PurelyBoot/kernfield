//
//  TopologyLivePreview.swift
//  Kernfield - Open Engineering Workbench
//

import SceneKit
import SwiftUI

/// Shows the running optimisation. The camera is placed once; afterwards only
/// the geometry changes, so the user can orbit while the part takes shape.
struct TopologyLivePreview: View {
    var shape: TopologyLiveShape

    var body: some View {
        TopologyLiveSceneView(shape: shape)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topLeading) {
                CaseWorkflowPreviewBadge(
                    text: shape.attempt > 1
                        ? L("Attempt \(shape.attempt) · iteration \(shape.iteration) · rough preview")
                        : L("Iteration \(shape.iteration) · rough preview"),
                    systemImage: "dot.radiowaves.left.and.right"
                )
                .monospacedDigit()
                .padding(8)
            }
            .accessibilityLabel(L("Live preview of the optimisation"))
    }
}

struct TopologyLiveSceneView: NSViewRepresentable {
    var shape: TopologyLiveShape

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: NSRect(x: 0, y: 0, width: 420, height: 280))
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitArcball
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .windowBackgroundColor
        context.coordinator.show(shape)
        view.defaultCameraController.target = context.coordinator.center
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.show(shape)
    }

    final class Coordinator {
        let scene = SCNScene()
        let camera = SCNNode()
        private(set) var center = SCNVector3Zero
        private let part = SCNNode()
        private var shown = 0

        init() {
            camera.camera = SCNCamera()
            camera.camera?.automaticallyAdjustsZRange = true
            scene.rootNode.addChildNode(part)
            scene.rootNode.addChildNode(camera)
            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 300
            scene.rootNode.addChildNode(ambient)
            for (intensity, angles) in [(700.0, SCNVector3(-0.58, 0.52, 0.08)), (500.0, SCNVector3(0.72, -2.2, 0.3))] {
                let node = SCNNode()
                node.light = SCNLight()
                node.light?.type = .directional
                node.light?.intensity = intensity
                node.eulerAngles = angles
                scene.rootNode.addChildNode(node)
            }
        }

        func show(_ shape: TopologyLiveShape) {
            guard shape.number != shown else { return }
            if shown == 0 { frame(shape.bounds) }
            shown = shape.number
            part.geometry = Self.geometry(shape.mesh)
        }

        /// Diagonal view from above with Z upwards, wide enough for the design space.
        private func frame(_ box: STLBoundingBox) {
            let middle = SIMD3((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2, (box.minZ + box.maxZ) / 2)
            let size = SIMD3(box.maxX - box.minX, box.maxY - box.minY, box.maxZ - box.minZ)
            let distance = 1.25 * max(simd_length(size), 1e-6)
            let position = middle + simd_normalize(SIMD3(1, -1.2, 0.8)) * distance
            center = SCNVector3(middle.x, middle.y, middle.z)
            camera.position = SCNVector3(position.x, position.y, position.z)
            camera.camera?.fieldOfView = 45
            camera.look(at: center, up: SCNVector3(0, 0, 1), localFront: SCNVector3(0, 0, -1))
            scene.rootNode.addChildNode(SCNNode(geometry: Self.outline(box)))
        }

        /// The twelve edges of the design space.
        private static func outline(_ box: STLBoundingBox) -> SCNGeometry {
            var corners: [SCNVector3] = []
            for z in [box.minZ, box.maxZ] { for y in [box.minY, box.maxY] { for x in [box.minX, box.maxX] { corners.append(SCNVector3(x, y, z)) } } }
            let edges: [UInt32] = [0, 1, 2, 3, 4, 5, 6, 7, 0, 2, 1, 3, 4, 6, 5, 7, 0, 4, 1, 5, 2, 6, 3, 7]
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: corners)],
                                       elements: [SCNGeometryElement(indices: edges, primitiveType: .line)])
            geometry.firstMaterial?.lightingModel = .constant
            geometry.firstMaterial?.diffuse.contents = NSColor.systemGray
            return geometry
        }

        static func geometry(_ mesh: STLMesh) -> SCNGeometry {
            let points: [SCNVector3] = stride(from: 0, to: mesh.vertices.count, by: 3).map {
                SCNVector3(mesh.vertices[$0], mesh.vertices[$0 + 1], mesh.vertices[$0 + 2])
            }
            var normals = [SIMD3<Float>](repeating: .zero, count: points.count)
            func point(_ index: Int) -> SIMD3<Float> {
                SIMD3(mesh.vertices[3 * index], mesh.vertices[3 * index + 1], mesh.vertices[3 * index + 2])
            }
            for start in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = Int(mesh.indices[start]), b = Int(mesh.indices[start + 1]), c = Int(mesh.indices[start + 2])
                let normal = simd_cross(point(b) - point(a), point(c) - point(a))
                normals[a] += normal
                normals[b] += normal
                normals[c] += normal
            }
            let directions: [SCNVector3] = normals.map { normal in
                let length = simd_length(normal)
                let unit = length > 0 ? normal / length : SIMD3<Float>(0, 0, 1)
                return SCNVector3(unit.x, unit.y, unit.z)
            }
            let geometry = SCNGeometry(
                sources: [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: directions)],
                elements: [SCNGeometryElement(indices: mesh.indices, primitiveType: .triangles)]
            )
            let material = SCNMaterial()
            material.lightingModel = .blinn
            material.diffuse.contents = NSColor(srgbRed: 0.36, green: 0.62, blue: 0.68, alpha: 1)
            material.specular.contents = NSColor(white: 0.2, alpha: 1)
            material.isDoubleSided = true
            geometry.materials = [material]
            return geometry
        }
    }
}
