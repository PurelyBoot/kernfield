import AppKit
import SceneKit
import SwiftUI

/// Host for the slip×ratio response surface: adaptive background, fullscreen, PNG export.
struct FormulaStudentSweep3DView: View {
    let points: [FormulaStudentSlipRatioPoint]
    var exportBaseName: String = "fs-sweep-3d"
    var exportDirectoryURL: URL? = nil
    var showsFullscreenButton: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @State private var captureView: SCNView?
    @State private var exportStatus = ""
    @State private var isFullscreenPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                FormulaStudentSweep3DSceneView(
                    points: points,
                    colorScheme: colorScheme,
                    captureView: $captureView
                )
                .frame(minWidth: 420, minHeight: 360)
                .frame(height: 400)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                if showsFullscreenButton {
                    Button {
                        isFullscreenPresented = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .accessibilityLabel(L("Open large viewer"))
                    }
                    .buttonStyle(.bordered)
                    .help("Open large viewer")
                    .padding(10)
                }
            }

            HStack {
                Button(exportDirectoryURL == nil ? "Export PNG…" : "Export PNG") {
                    exportPNG()
                }
                .disabled(captureView == nil || points.filter { $0.elapsedSeconds.isFinite }.count < 4)

                if !exportStatus.isEmpty {
                    Text(exportStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .sheet(isPresented: $isFullscreenPresented) {
            NavigationStack {
                FormulaStudentSweep3DView(
                    points: points,
                    exportBaseName: exportBaseName,
                    exportDirectoryURL: exportDirectoryURL,
                    showsFullscreenButton: false
                )
                .padding(20)
                .frame(minWidth: 960, minHeight: 640)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { isFullscreenPresented = false }
                    }
                }
            }
        }
    }

    private func exportPNG() {
        guard let view = captureView else { return }
        do {
            let url = try PreviewCapture.capturePNG(
                from: view,
                suggestedName: exportBaseName,
                exportDirectory: exportDirectoryURL
            )
            exportStatus = L("Saved \(url.lastPathComponent)")
        } catch PreviewCaptureError.cancelled {
            exportStatus = ""
        } catch {
            exportStatus = error.localizedDescription
        }
    }
}

// MARK: - SceneKit surface

private struct FormulaStudentSweep3DSceneView: NSViewRepresentable {
    let points: [FormulaStudentSlipRatioPoint]
    let colorScheme: ColorScheme
    @Binding var captureView: SCNView?

    final class Coordinator {
        var displayedPoints: [FormulaStudentSlipRatioPoint] = []
        var displayedScheme: ColorScheme?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = PreviewSCNView(frame: NSRect(x: 0, y: 0, width: 640, height: 430))
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling4X
        apply(points: points, scheme: colorScheme, to: view)
        context.coordinator.displayedPoints = points
        context.coordinator.displayedScheme = colorScheme
        DispatchQueue.main.async { captureView = view }
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let pointsChanged = context.coordinator.displayedPoints != points
        let schemeChanged = context.coordinator.displayedScheme != colorScheme
        guard pointsChanged || schemeChanged else { return }
        apply(points: points, scheme: colorScheme, to: view)
        context.coordinator.displayedPoints = points
        context.coordinator.displayedScheme = colorScheme
        if captureView !== view {
            DispatchQueue.main.async { captureView = view }
        }
    }

    private struct SampleKey: Hashable {
        let ratio: Double
        let slip: Double
    }

    private func apply(points: [FormulaStudentSlipRatioPoint], scheme: ColorScheme, to view: SCNView) {
        let bg = backgroundColor(for: scheme)
        view.backgroundColor = bg
        let scene = makeScene(points: points, scheme: scheme)
        scene.background.contents = bg
        view.scene = scene
        view.pointOfView = scene.rootNode.childNode(withName: "camera", recursively: false)
        let (minimum, maximum) = scene.rootNode.boundingBox
        PreviewCameraFit.apply(to: view, min: minimum, max: maximum,
                               direction: SCNVector3(2.55, 1.5, 2.65))
    }

    private func backgroundColor(for scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(calibratedWhite: 0.14, alpha: 1)
            : NSColor(calibratedWhite: 0.92, alpha: 1)
    }

    private func labelColor(for scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(calibratedWhite: 0.92, alpha: 1)
            : NSColor(calibratedWhite: 0.12, alpha: 1)
    }

    private func axisColor(for scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(calibratedWhite: 0.78, alpha: 1)
            : NSColor(calibratedWhite: 0.28, alpha: 1)
    }

    private func makeScene(points: [FormulaStudentSlipRatioPoint], scheme: ColorScheme) -> SCNScene {
        let scene = SCNScene()
        let ratios = Array(Set(points.map(\.gearRatio))).sorted()
        let slips = Array(Set(points.map(\.slipPercent))).sorted()
        let valid = points.filter { $0.elapsedSeconds.isFinite }
        guard ratios.count > 1, slips.count > 1,
              let minimum = valid.map(\.elapsedSeconds).min(),
              let maximum = valid.map(\.elapsedSeconds).max() else { return scene }

        // Plot box in world units: X = drive ratio, Y = time, Z = slip.
        let x0: Float = -1, x1: Float = 1
        let y0: Float = 0, y1: Float = 1.35
        let z0: Float = -0.85, z1: Float = 0.85

        let values = Dictionary(uniqueKeysWithValues: points.map {
            (SampleKey(ratio: $0.gearRatio, slip: $0.slipPercent), $0.elapsedSeconds)
        })
        let timeSpan = max(maximum - minimum, 0.001)
        func position(_ ratio: Double, _ slip: Double, _ time: Double) -> SCNVector3 {
            let u = Float((ratio - ratios[0]) / max(ratios.last! - ratios[0], 1e-9))
            let v = Float((slip - slips[0]) / max(slips.last! - slips[0], 1e-9))
            let w = Float((time - minimum) / timeSpan)
            return SCNVector3(
                x0 + u * (x1 - x0),
                y0 + 0.05 + w * (y1 - y0 - 0.05),
                z0 + v * (z1 - z0)
            )
        }

        var vertices: [SCNVector3] = []
        var colors: [SIMD4<Float>] = []
        var indices: [Int32] = []
        for j in 0..<(slips.count - 1) {
            for i in 0..<(ratios.count - 1) {
                let corners = [
                    SampleKey(ratio: ratios[i], slip: slips[j]),
                    SampleKey(ratio: ratios[i + 1], slip: slips[j]),
                    SampleKey(ratio: ratios[i + 1], slip: slips[j + 1]),
                    SampleKey(ratio: ratios[i], slip: slips[j + 1])
                ]
                let times = corners.map { values[$0] ?? .infinity }
                guard times.allSatisfy(\.isFinite) else { continue }
                let start = Int32(vertices.count)
                for k in 0..<4 {
                    vertices.append(position(corners[k].ratio, corners[k].slip, times[k]))
                    let fraction = Float((times[k] - minimum) / timeSpan)
                    let color = NSColor(
                        calibratedHue: CGFloat(0.36 * (1 - fraction)),
                        saturation: 0.87,
                        brightness: scheme == .dark ? 0.86 : 0.78,
                        alpha: 1
                    )
                    colors.append(SIMD4(Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent), 1))
                }
                indices += [start, start + 1, start + 2, start, start + 2, start + 3]
            }
        }
        if !indices.isEmpty {
            let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
            let colorSource = SCNGeometrySource(
                data: colorData, semantic: .color, vectorCount: colors.count,
                usesFloatComponents: true, componentsPerVector: 4,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride
            )
            let surface = SCNGeometry(
                sources: [SCNGeometrySource(vertices: vertices), colorSource],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
            )
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = NSColor.white
            material.isDoubleSided = true
            surface.materials = [material]
            scene.rootNode.addChildNode(SCNNode(geometry: surface))
        }

        let ink = labelColor(for: scheme)
        let frame = axisColor(for: scheme)
        // Ground rectangle + vertical time axis at the low-ratio / low-slip corner.
        addLine(to: scene, from: SCNVector3(x0, y0, z0), to: SCNVector3(x1, y0, z0), color: frame)
        addLine(to: scene, from: SCNVector3(x0, y0, z0), to: SCNVector3(x0, y0, z1), color: frame)
        addLine(to: scene, from: SCNVector3(x1, y0, z0), to: SCNVector3(x1, y0, z1), color: frame)
        addLine(to: scene, from: SCNVector3(x0, y0, z1), to: SCNVector3(x1, y0, z1), color: frame)
        addLine(to: scene, from: SCNVector3(x0, y0, z0), to: SCNVector3(x0, y1, z0), color: frame)
        // Tick marks
        for t in 0...4 {
            let f = Float(t) / 4
            let xt = x0 + f * (x1 - x0)
            let zt = z0 + f * (z1 - z0)
            let yt = y0 + f * (y1 - y0)
            addLine(to: scene, from: SCNVector3(xt, y0, z0), to: SCNVector3(xt, y0 - 0.04, z0), color: frame)
            addLine(to: scene, from: SCNVector3(x0, y0, zt), to: SCNVector3(x0 - 0.04, y0, zt), color: frame)
            addLine(to: scene, from: SCNVector3(x0, yt, z0), to: SCNVector3(x0 - 0.04, yt, z0), color: frame)
        }

        // Axis titles + endpoint values (scaled SCNText, billboarded).
        addLabel(L("final drive i"), to: scene, at: SCNVector3(0, y0 - 0.14, z0 - 0.12), color: ink)
        addLabel(L("allowed slip [%]"), to: scene, at: SCNVector3(x0 - 0.22, y0 - 0.14, 0), color: ink)
        addLabel(L("time [s]"), to: scene, at: SCNVector3(x0 - 0.22, y1 + 0.08, z0), color: ink)
        addLabel(String(format: "%.2f", ratios[0]), to: scene, at: SCNVector3(x0, y0 - 0.1, z0 - 0.1), color: ink)
        addLabel(String(format: "%.2f", ratios.last!), to: scene, at: SCNVector3(x1, y0 - 0.1, z0 - 0.1), color: ink)
        addLabel(String(format: "%.0f", slips[0]), to: scene, at: SCNVector3(x0 - 0.16, y0 - 0.1, z0), color: ink)
        addLabel(String(format: "%.0f", slips.last!), to: scene, at: SCNVector3(x0 - 0.16, y0 - 0.1, z1), color: ink)
        addLabel(String(format: "%.3f", minimum), to: scene, at: SCNVector3(x0 - 0.2, y0 + 0.05, z0), color: ink)
        addLabel(String(format: "%.3f", maximum), to: scene, at: SCNVector3(x0 - 0.2, y1, z0), color: ink)

        // RGB triad at the plot origin corner (not the world origin).
        let triad: Float = 0.28
        addLine(to: scene, from: SCNVector3(x0, y0, z0), to: SCNVector3(x0 + triad, y0, z0), color: .systemRed)
        addLine(to: scene, from: SCNVector3(x0, y0, z0), to: SCNVector3(x0, y0 + triad, z0), color: .systemGreen)
        addLine(to: scene, from: SCNVector3(x0, y0, z0), to: SCNVector3(x0, y0, z0 + triad), color: .systemBlue)
        addLabel("X", to: scene, at: SCNVector3(x0 + triad + 0.04, y0, z0), color: .systemRed, size: 0.55)
        addLabel("Y", to: scene, at: SCNVector3(x0, y0 + triad + 0.04, z0), color: .systemGreen, size: 0.55)
        addLabel("Z", to: scene, at: SCNVector3(x0, y0, z0 + triad + 0.04), color: .systemBlue, size: 0.55)

        if let best = valid.min(by: { $0.elapsedSeconds < $1.elapsedSeconds }) {
            let marker = SCNSphere(radius: 0.03)
            marker.firstMaterial?.lightingModel = .constant
            marker.firstMaterial?.diffuse.contents = scheme == .dark ? NSColor.white : NSColor.black
            let node = SCNNode(geometry: marker)
            node.position = position(best.gearRatio, best.slipPercent, best.elapsedSeconds)
            scene.rootNode.addChildNode(node)
        }

        let camera = SCNCamera()
        camera.zNear = 0.05
        camera.zFar = 40
        camera.fieldOfView = 40
        let cameraNode = SCNNode()
        cameraNode.name = "camera"
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(2.55, 2.05, 2.65)
        cameraNode.look(at: SCNVector3(0, 0.55, 0), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(cameraNode)
        return scene
    }

    private func addLine(to scene: SCNScene, from a: SCNVector3, to b: SCNVector3, color: NSColor) {
        let vertices: [Float] = [
            Float(a.x), Float(a.y), Float(a.z),
            Float(b.x), Float(b.y), Float(b.z)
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
        scene.rootNode.addChildNode(SCNNode(geometry: geometry))
    }

    private func addLabel(
        _ text: String,
        to scene: SCNScene,
        at position: SCNVector3,
        color: NSColor,
        size: CGFloat = 0.7
    ) {
        let geometry = SCNText(string: text, extrusionDepth: 0.2)
        geometry.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
        geometry.flatness = 0.15
        geometry.firstMaterial?.diffuse.contents = color
        geometry.firstMaterial?.lightingModel = .constant
        geometry.firstMaterial?.isDoubleSided = true
        let node = SCNNode(geometry: geometry)
        let (minB, maxB) = node.boundingBox
        // SCNText is authored in large point units — scale down into plot space.
        let scale = Float(0.018 * size)
        node.scale = SCNVector3(scale, scale, scale)
        node.pivot = SCNMatrix4MakeTranslation(
            (minB.x + maxB.x) / 2,
            (minB.y + maxB.y) / 2,
            0
        )
        node.position = position
        node.constraints = [SCNBillboardConstraint()]
        scene.rootNode.addChildNode(node)
    }
}
