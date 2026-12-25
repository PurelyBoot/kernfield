//
//  ResultsPreviewView.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SceneKit
import simd
import SwiftUI

enum ResultsCameraPreset: String, CaseIterable {
    case isometric = "Isometric"
    case front = "Front (upstream)"
    case top = "Top"
    case side = "Side"

    var title: String {
        switch self {
        case .isometric: return L("Isometric")
        case .front: return L("Front (upstream)")
        case .top: return L("Top")
        case .side: return L("Side")
        }
    }
}

/// Overlay frames over time (e.g. CFD vortices per written time step). The base
/// mesh stays; only its overlay is swapped, so the camera never moves.
struct ResultsTimeSeries {
    let times: [Double]
    let load: @Sendable (Int) -> ResultsMeshData
    /// Inlet speed over time (CFD); drawn as a small chart in exported videos.
    var inflow: CFDInflowHistory? = nil

    var count: Int { times.count }
}

struct ResultsPreviewView: View {
    let mesh: ResultsMeshData
    @Binding var deformationScale: Double
    /// When set, the slider is a gentle 0…1 exaggeration (maps to `deformationScale` externally).
    var deformationExaggeration: Binding<Double>? = nil
    var showDeformationSlider: Bool = true
    var exportBaseName: String = "kernfield-result"
    /// When set (project open), PNG/MP4 go into `exports/` with `_vNNN` names — no save panel.
    var exportDirectoryURL: URL? = nil
    var backgroundStyle: ResultsPreviewBackground = .adaptive
    var showExtremaLabels: Bool = true
    /// When false, hide the built-in fullscreen control (e.g. already inside a fullscreen sheet).
    var showsFullscreenButton: Bool = true
    /// Set for CFD views: the camera then shows the flow coming from the left.
    var flowDirection: CFDFlowDirection? = nil
    /// Screen-up for CFD views (floor at the bottom); nil = automatic.
    var upDirection: CFDUpDirection? = nil
    /// Initial camera distance multiplier for dense detail views.
    var cameraFitScale: CGFloat = 1
    var showMidplane: (() -> Void)? = nil
    var midplaneFaceOn = false
    var timeSeries: ResultsTimeSeries? = nil
    /// Minimum size of the 3D viewport (compact panels pass a smaller one).
    var minimumViewportSize = CGSize(width: 420, height: 280)
    /// Movable section plane (FEM); nil hides its controls.
    var section: Binding<FEMSectionPlane>? = nil

    @State private var captureHandle: ResultsPreviewCaptureHandle?
    /// nil = the mesh's own (latest) overlay; otherwise a time-series frame index.
    @State private var frameIndex: Int?
    @State private var frameLoadGeneration = 0
    @State private var exportStatus: String = ""
    @State private var isExportingVideo = false
    @State private var isFullscreenPresented = false

    static func accessibilityDescription(of mesh: ResultsMeshData) -> String {
        let source = mesh.legendSource
        let unit = source.scalarUnit.isEmpty ? "" : " " + source.scalarUnit
        let range = String(format: "%.4g … %.4g", source.minScalar, source.maxScalar) + unit
        var parts = [L("3D result view"), L("\(source.scalarLabel) from \(range)")]
        if let lines = mesh.streamlines?.lines.count, lines > 0 { parts.append(L("\(lines) streamlines")) }
        if !mesh.overlayMeshes.isEmpty, mesh.overlayMeshes.first?.triangleCount ?? 0 > 0 {
            parts.append(L("highlighted regions on the body"))
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                ResultsPreviewRepresentable(
                    mesh: mesh,
                    deformationScale: deformationScale,
                    backgroundStyle: backgroundStyle,
                    showExtremaLabels: showExtremaLabels,
                    cameraFitScale: cameraFitScale,
                    flowDirection: flowDirection,
                    upDirection: upDirection,
                    captureHandle: $captureHandle
                )
                .frame(minWidth: minimumViewportSize.width, minHeight: minimumViewportSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                // SceneKit is opaque to VoiceOver; describe what the view shows.
                .accessibilityElement()
                .accessibilityLabel(Self.accessibilityDescription(of: mesh))
                .accessibilityAddTraits(.isImage)

                if showsFullscreenButton {
                    Button {
                        isFullscreenPresented = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .accessibilityLabel(L("Open large viewer window"))
                    }
                    .buttonStyle(.bordered)
                    .help("Open large viewer window")
                    .padding(10)
                }

                VStack {
                    HStack {
                        Spacer()
                        if mesh.showsFieldColors {
                            let legend = mesh.legendSource
                            FieldLegendView(
                                title: mesh.streamlines?.scalarLabel ?? legend.scalarLabel,
                                minValue: mesh.streamlines?.minScalar ?? legend.minScalar,
                                maxValue: mesh.streamlines?.maxScalar ?? legend.maxScalar,
                                unit: mesh.streamlines?.scalarUnit ?? legend.scalarUnit,
                                style: mesh.streamlines != nil ? .sequential : legend.colormapStyle,
                                showZeroTick: legend.colormapStyle == .diverging && mesh.streamlines == nil
                            )
                            .frame(width: 168)
                            .padding(10)
                        }
                    }
                    Spacer()
                }
            }

            if let section { FEMSectionControls(section: section, bounds: mesh.bounds) }

            if showDeformationSlider {
                if let exaggeration = deformationExaggeration {
                    HStack {
                        Text("Deformation")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: exaggeration, in: 0...1)
                        Text("\(Int((exaggeration.wrappedValue * 100).rounded()))%")
                            .font(.caption.monospaced())
                            .frame(width: 40, alignment: .trailing)
                    }
                    Text("0% = undeformed · 100% ≈ 8% of model size (robust |u|, not outliers).")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else {
                    HStack {
                        Text("Deformation scale")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $deformationScale, in: 0...max(1, max(deformationScale, suggestedMaxScale)))
                        Text(deformationScale.formatted(.number.precision(.fractionLength(1))))
                            .font(.caption.monospaced())
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }

            if let series = timeSeries, series.count > 0 {
                timeSeriesControls(series)
            }

            HStack {
                Menu("View") {
                    ForEach(ResultsCameraPreset.allCases, id: \.self) { preset in
                        Button(preset.title) {
                            captureHandle?.setCamera(preset, mesh: mesh, flowDirection: flowDirection ?? .plusX, upDirection: upDirection)
                        }
                    }
                    if let showMidplane {
                        Divider()
                        Button("Middle section") { showMidplane() }
                    }
                }
                .disabled(captureHandle == nil || mesh.vertices.isEmpty)

                Button(exportDirectoryURL == nil ? "Export PNG…" : "Export PNG") {
                    exportPNG()
                }
                .disabled(mesh.vertices.isEmpty || captureHandle == nil)

                Button(isExportingVideo ? "Exporting…" : (exportDirectoryURL == nil ? "Export video…" : "Export video")) {
                    Task { await exportVideo() }
                }
                .disabled(mesh.vertices.isEmpty || captureHandle == nil || isExportingVideo)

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
                ResultsPreviewView(
                    mesh: mesh,
                    deformationScale: $deformationScale,
                    deformationExaggeration: deformationExaggeration,
                    showDeformationSlider: showDeformationSlider,
                    exportBaseName: exportBaseName,
                    exportDirectoryURL: exportDirectoryURL,
                    backgroundStyle: backgroundStyle,
                    showExtremaLabels: showExtremaLabels,
                    showsFullscreenButton: false,
                    flowDirection: flowDirection,
                    upDirection: upDirection,
                    cameraFitScale: cameraFitScale,
                    showMidplane: showMidplane,
                    midplaneFaceOn: midplaneFaceOn,
                    timeSeries: timeSeries,
                    section: section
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
        .onChange(of: mesh.overlayMeshes.first?.vertices.count) { _, _ in
            // A rebuilt view shows its latest state again.
            frameIndex = nil
        }
        .onChange(of: captureHandle != nil) { _, ready in
            if ready && midplaneFaceOn {
                captureHandle?.setCamera(.side, mesh: mesh, flowDirection: flowDirection ?? .plusX, upDirection: upDirection)
            }
        }
        .onChange(of: companionRegistrationKey, initial: true) { _, _ in registerWithCompanion() }
        .onDisappear { CompanionPreviewRegistry.shared.unregister(scnView: captureHandle?.scnView) }
    }

    /// Phone companion: snapshots and time videos of the viewer on screen.
    private var companionRegistrationKey: String {
        "\(captureHandle.map { ObjectIdentifier($0).hashValue } ?? 0)-\(timeSeries?.count ?? 0)-\(exportBaseName)"
    }

    private func registerWithCompanion() {
        guard let view = captureHandle?.scnView else { return }
        let series = timeSeries.flatMap { $0.count > 1 ? $0 : nil }
        CompanionPreviewRegistry.shared.register(
            scnView: view,
            label: exportBaseName,
            exportTimeVideo: series.map { series in { await exportTimeVideo(series) } }
        )
    }

    private var suggestedMaxScale: Double {
        // Aim for visible exaggeration: ~5–10% of bounding box vs max |u|.
        guard let displacements = mesh.displacements, !displacements.isEmpty else { return 50 }
        let maxU = displacements.map { length($0) }.max() ?? 0
        guard maxU > 1e-12 else { return 50 }
        let bounds = mesh.vertices.reduce(into: (min: mesh.vertices[0], max: mesh.vertices[0])) { acc, v in
            acc.min = simd_min(acc.min, v)
            acc.max = simd_max(acc.max, v)
        }
        let extent = max(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y, bounds.max.z - bounds.min.z)
        let target = Double(extent) * 0.08
        // Never floor the scale — pathological |u| must shrink, not explode.
        return min(200, max(target / Double(maxU), 1e-9))
    }

    private func length(_ v: SIMD3<Float>) -> Float {
        sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    }

    private func exportPNG() {
        guard let handle = captureHandle else { return }
        do {
            let url = try handle.exportPNG(
                suggestedName: exportBaseName,
                exportDirectory: exportDirectoryURL
            )
            exportStatus = L("PNG saved: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            exportStatus = error.localizedDescription
        }
    }

    @ViewBuilder
    private func timeSeriesControls(_ series: ResultsTimeSeries) -> some View {
        HStack(spacing: 10) {
            Text("Time")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(
                value: Binding(
                    get: { Double(frameIndex ?? series.count - 1) },
                    set: { showFrame(Int($0.rounded()), of: series) }
                ),
                in: 0...Double(max(series.count - 1, 1)),
                step: 1
            )
            .disabled(series.count < 2 || isExportingVideo)
            Text(frameIndex.map { String(format: L("t = %.4g s · frame %d / %d"), series.times[$0], $0 + 1, series.count) }
                 ?? L("Latest written state"))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(minWidth: 180, alignment: .leading)
            Button("Latest", systemImage: "forward.end") {
                frameIndex = nil
                frameLoadGeneration += 1
                captureHandle?.applyOverlays?(nil)
            }
            .disabled(frameIndex == nil || isExportingVideo)
            Button(isExportingVideo ? "Exporting…" : "Export time video") {
                Task { await exportTimeVideo(series) }
            }
            .disabled(captureHandle == nil || isExportingVideo || series.count < 2)
            .help("Renders every frame from the current camera position into an MP4.")
        }
    }

    /// Frames share the legend range of the displayed mesh so colors stay comparable over time.
    private func normalizedFrame(_ frame: ResultsMeshData) -> ResultsMeshData {
        guard let reference = mesh.overlayMeshes.first else { return frame }
        var frame = frame
        frame.minScalar = reference.minScalar
        frame.maxScalar = reference.maxScalar
        return frame
    }

    private func showFrame(_ index: Int, of series: ResultsTimeSeries) {
        let clamped = min(max(index, 0), series.count - 1)
        guard clamped != frameIndex else { return }
        frameIndex = clamped
        frameLoadGeneration += 1
        let generation = frameLoadGeneration
        let load = series.load
        Task {
            let frame = await Task.detached(priority: .userInitiated) { load(clamped) }.value
            guard generation == frameLoadGeneration else { return }
            captureHandle?.applyOverlays?([normalizedFrame(frame)])
        }
    }

    @discardableResult
    private func exportTimeVideo(_ series: ResultsTimeSeries) async -> URL? {
        guard let handle = captureHandle, !isExportingVideo else { return nil }
        isExportingVideo = true
        frameLoadGeneration += 1
        defer {
            isExportingVideo = false
            frameIndex = nil
            handle.applyOverlays?(nil)
        }
        do {
            let url = try await handle.exportTimeSeriesVideo(
                times: series.times,
                loadFrame: { index in
                    let load = series.load
                    let frame = await Task.detached(priority: .userInitiated) { load(index) }.value
                    return normalizedFrame(frame)
                },
                onFrame: { index in
                    frameIndex = index
                    exportStatus = L("Rendering frame \(index + 1) of \(series.count)…")
                },
                inflow: series.inflow,
                suggestedName: exportBaseName + "-time",
                exportDirectory: exportDirectoryURL
            )
            exportStatus = L("Video saved: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return url
        } catch {
            exportStatus = error.localizedDescription
            return nil
        }
    }

    private func exportVideo() async {
        guard let handle = captureHandle else { return }
        isExportingVideo = true
        defer { isExportingVideo = false }
        do {
            let url = try await handle.exportDeformationVideo(
                mesh: mesh,
                maxScale: deformationScale > 0 ? deformationScale : suggestedMaxScale,
                suggestedName: exportBaseName,
                exportDirectory: exportDirectoryURL
            )
            exportStatus = L("Video saved: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            exportStatus = error.localizedDescription
        }
    }
}

final class ResultsPreviewCaptureHandle {
    weak var scnView: SCNView?
    var applyScale: ((Float) -> Void)?
    /// Replaces the overlay surfaces in place (nil = the mesh's own overlays).
    var applyOverlays: (([ResultsMeshData]?) -> Void)?
    private var turnStart: simd_float4x4?

    /// Fixed camera, one image per frame, stamped with its time. Frames are
    /// loaded one by one so long runs do not need all surfaces in memory.
    @MainActor
    func exportTimeSeriesVideo(
        times: [Double],
        loadFrame: (Int) async -> ResultsMeshData,
        onFrame: (Int) -> Void,
        inflow: CFDInflowHistory? = nil,
        fps: Int = 12,
        suggestedName: String,
        exportDirectory: URL? = nil
    ) async throws -> URL {
        guard let scnView else { throw PreviewCaptureError.noImage }
        var images: [NSImage] = []
        images.reserveCapacity(times.count)
        for (index, time) in times.enumerated() {
            onFrame(index)
            let frame = await loadFrame(index)
            applyOverlays?([frame])
            await Task.yield()
            SCNTransaction.flush()
            let range = (times.min() ?? 0)...(times.max() ?? 0)
            images.append(Self.stamp(
                scnView.snapshot(), text: String(format: "t = %.4f s", time),
                legend: ResultsVideoOverlay.legend(of: frame), inflow: inflow, time: time, timeRange: range))
        }
        return try await PreviewCapture.writeMP4(
            frames: images,
            fps: fps,
            suggestedName: suggestedName,
            exportDirectory: exportDirectory
        )
    }

    private static func stamp(
        _ image: NSImage, text: String,
        legend: ResultsVideoOverlay.Legend? = nil, inflow: CFDInflowHistory? = nil,
        time: Double = 0, timeRange: ClosedRange<Double> = 0...0
    ) -> NSImage {
        let size = image.size
        let result = NSImage(size: size)
        result.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        let fontSize = max(14, size.height * 0.035)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
            .backgroundColor: NSColor(calibratedWhite: 1, alpha: 0.75)
        ]
        (" " + text + " " as NSString).draw(at: NSPoint(x: fontSize * 0.8, y: fontSize * 0.8), withAttributes: attributes)
        ResultsVideoOverlay.draw(in: size, legend: legend, inflow: inflow, time: time, timeRange: timeRange)
        result.unlockFocus()
        return result
    }

    @MainActor
    func setCamera(
        _ preset: ResultsCameraPreset, mesh: ResultsMeshData, flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil
    ) {
        guard let view = scnView, !mesh.vertices.isEmpty || mesh.framingBox != nil else { return }
        let (low, high) = mesh.bounds
        let flowView: PreviewCameraFit.FlowView
        switch preset {
        case .front: flowView = .front
        case .top: flowView = .top
        case .side: flowView = .side
        case .isometric: flowView = .isometric
        }
        let aligned = PreviewCameraFit.flowAligned(flowView, flow: flowDirection, up: upDirection)
        PreviewCameraFit.apply(
            to: view, min: SCNVector3(low.x, low.y, low.z), max: SCNVector3(high.x, high.y, high.z),
            direction: aligned.direction, up: aligned.up,
            orthographic: preset != .isometric
        )
    }

    /// Moves the camera around the pivot; 0 is the direction at the first call.
    @MainActor
    func turn(to angle: Double, up: CFDUpDirection?) {
        guard let view = scnView, let node = view.pointOfView else { return }
        if angle == 0 || turnStart == nil { turnStart = node.simdWorldTransform }
        guard let start = turnStart else { return }
        let t = view.defaultCameraController.target, pivot = SIMD3<Float>(Float(t.x), Float(t.y), Float(t.z))
        let axis = up.map { u -> SIMD3<Float> in let v = u.unitVector; return SIMD3(Float(v.0), Float(v.1), Float(v.2)) } ?? SIMD3(0, 1, 0)
        var there = matrix_identity_float4x4, back = matrix_identity_float4x4
        there.columns.3 = SIMD4(pivot, 1)
        back.columns.3 = SIMD4(-pivot, 1)
        node.simdWorldTransform = there * simd_float4x4(simd_quatf(angle: Float(angle), axis: axis)) * back * start
    }

    @MainActor
    func exportPNG(suggestedName: String, exportDirectory: URL? = nil) throws -> URL {
        guard let scnView else { throw PreviewCaptureError.noImage }
        return try PreviewCapture.capturePNG(
            from: scnView,
            suggestedName: suggestedName,
            exportDirectory: exportDirectory
        )
    }

    @MainActor
    func exportDeformationVideo(
        mesh: ResultsMeshData,
        maxScale: Double,
        frameCount: Int = 120,
        suggestedName: String,
        exportDirectory: URL? = nil
    ) async throws -> URL {
        guard let scnView else { throw PreviewCaptureError.noImage }
        var frames: [NSImage] = []
        frames.reserveCapacity(frameCount)
        let hasDisp = mesh.displacements != nil
        let originalCameraTransform = scnView.pointOfView?.transform
        for i in 0..<frameCount {
            let t = Double(i) / Double(max(frameCount, 1))
            if hasDisp {
                applyScale?(Float(t * maxScale))
            } else if let camera = scnView.pointOfView {
                // Orbit for CFD / static meshes.
                let angle = t * 2 * Double.pi
                let pivot = scnView.defaultCameraController.target
                let radius = hypot(Double(camera.position.x - pivot.x), Double(camera.position.z - pivot.z))
                let y = camera.position.y
                camera.position = SCNVector3(
                    pivot.x + CGFloat(radius * cos(angle)),
                    y,
                    pivot.z + CGFloat(radius * sin(angle))
                )
                camera.look(at: pivot)
            }
            await Task.yield()
            SCNTransaction.flush()
            frames.append(scnView.snapshot())
        }
        // Restore the interactive view after exporting.
        if hasDisp {
            applyScale?(Float(maxScale))
        } else if let originalCameraTransform {
            scnView.pointOfView?.transform = originalCameraTransform
        }
        return try await PreviewCapture.writeMP4(
            frames: frames,
            fps: 30,
            suggestedName: suggestedName,
            exportDirectory: exportDirectory
        )
    }
}

struct ResultsPreviewRepresentable: NSViewRepresentable {
    let mesh: ResultsMeshData
    let deformationScale: Double
    var backgroundStyle: ResultsPreviewBackground = .adaptive
    var showExtremaLabels: Bool = true
    var cameraFitScale: CGFloat = 1
    var flowDirection: CFDFlowDirection?
    var upDirection: CFDUpDirection?
    /// Windows with the same link always look from the same place.
    var cameraLink: ResultsCameraLink? = nil
    /// Called with the place that was clicked, on the undeformed part.
    var onPick: ((SIMD3<Float>) -> Void)? = nil
    @Binding var captureHandle: ResultsPreviewCaptureHandle?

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
        scn.antialiasingMode = .multisampling4X
        scn.preferredFramesPerSecond = 60
        context.coordinator.setup(in: scn)
        scn.onValidLayout = { [weak coordinator = context.coordinator] view in
            coordinator?.viewDidLayout(in: view)
        }

        scn.picksOnClickOnly = true
        cameraLink?.add(scn)
        context.coordinator.cameraLink = cameraLink
        applyPick(to: scn, coordinator: context.coordinator)

        let handle = ResultsPreviewCaptureHandle()
        handle.scnView = scn
        handle.applyScale = { [weak coordinator = context.coordinator] scale in
            coordinator?.setScale(scale, in: scn)
        }
        handle.applyOverlays = { [weak coordinator = context.coordinator] overlays in
            coordinator?.setOverlayOverride(overlays, in: scn)
        }
        DispatchQueue.main.async {
            captureHandle = handle
        }

        context.coordinator.pendingFlow = flowDirection
        context.coordinator.pendingUp = upDirection
        context.coordinator.update(
            in: scn,
            mesh: mesh,
            deformationScale: deformationScale,
            colorScheme: colorScheme,
            backgroundStyle: backgroundStyle,
            showExtremaLabels: showExtremaLabels,
            cameraFitScale: cameraFitScale
        )
        return host
    }

    static func dismantleNSView(_ host: PreviewHostNSView, coordinator: Coordinator) {
        coordinator.cameraLink?.remove(host.scnView)
    }

    func updateNSView(_ host: PreviewHostNSView, context: Context) {
        if host.bounds.width < 1 || host.bounds.height < 1 {
            host.applySize(NSSize(width: 420, height: 280))
        }
        applyPick(to: host.scnView, coordinator: context.coordinator)
        context.coordinator.pendingFlow = flowDirection
        context.coordinator.pendingUp = upDirection
        context.coordinator.update(
            in: host.scnView,
            mesh: mesh,
            deformationScale: deformationScale,
            colorScheme: colorScheme,
            backgroundStyle: backgroundStyle,
            showExtremaLabels: showExtremaLabels,
            cameraFitScale: cameraFitScale
        )
        if captureHandle?.scnView !== host.scnView {
            let handle = ResultsPreviewCaptureHandle()
            handle.scnView = host.scnView
            handle.applyScale = { [weak coordinator = context.coordinator] scale in
                coordinator?.setScale(scale, in: host.scnView)
            }
            handle.applyOverlays = { [weak coordinator = context.coordinator] overlays in
                coordinator?.setOverlayOverride(overlays, in: host.scnView)
            }
            DispatchQueue.main.async {
                captureHandle = handle
            }
        }
    }

    private func applyPick(to view: PreviewSCNView, coordinator: Coordinator) {
        view.pickEnabled = onPick != nil
        view.onPick = onPick.map { handler in
            { [weak coordinator] view, point in
                if let place = coordinator?.place(at: point, in: view) { handler(place) }
            }
        }
    }

    final class Coordinator {
        /// Nearest visible point under the cursor, moved back to the undeformed part.
        func place(at point: CGPoint, in view: SCNView) -> SIMD3<Float>? {
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .backFaceCulling: false, .ignoreHiddenNodes: true])
            let own = hits.compactMap { hit -> (ResultsMeshData, SCNHitTestResult)? in
                if hit.node === modelNode { return (pendingMesh, hit) }
                if let k = overlayNodes.firstIndex(where: { $0 === hit.node }), k < pendingMesh.overlayMeshes.count { return (pendingMesh.overlayMeshes[k], hit) }
                return nil
            }
            // A transparent body does not hide the section behind it.
            guard let (mesh, hit) = own.first(where: { !$0.0.claySurface || $0.0.shellOpacity >= 0.99 }) ?? own.first else { return nil }
            let world = SIMD3<Float>(Float(hit.worldCoordinates.x), Float(hit.worldCoordinates.y), Float(hit.worldCoordinates.z))
            guard let shape = mesh.displacements, pendingScale != 0, 3 * hit.faceIndex + 2 < mesh.indices.count else { return world }
            let i = (0..<3).map { Int(mesh.indices[3 * hit.faceIndex + $0]) }
            let moved = i.map { mesh.vertices[$0] + shape[$0] * pendingScale }
            let w = FieldSurfaceSampler.closest(world, moved[0], moved[1], moved[2]).0
            return mesh.vertices[i[0]] * w.x + mesh.vertices[i[1]] * w.y + mesh.vertices[i[2]] * w.z
        }

        private var modelNode: SCNNode?
        private var streamlinesNode: SCNNode?
        private var overlayNodes: [SCNNode] = []
        private var extremaNode: SCNNode?
        private var axesNode: SCNNode?
        private var hasBounds = false
        private var pendingMesh: ResultsMeshData = .empty()
        private var pendingScale: Float = 1
        private var pendingScheme: ColorScheme = .light
        private var pendingBackground: ResultsPreviewBackground = .adaptive
        private var pendingShowExtrema = true
        private var pendingCameraFitScale: CGFloat = 1
        var pendingFlow: CFDFlowDirection?
        var pendingUp: CFDUpDirection?
        private var shownMesh: ResultsMeshData?
        private var shownScale: Float?
        private var shownExtrema: (visible: Bool, scale: Float)?
        private var shownMarkers: [FieldExtremumMarker]?
        private var shownBackground: NSColor?
        /// Framing of the last automatic fit; the camera only moves when this changes.
        private var fittedFrame: FitFrame?
        private var fittedSize = CGSize.zero
        private var fittedCamera: simd_float4x4?

        weak var cameraLink: ResultsCameraLink?

        private struct FitFrame: Equatable {
            var low: SIMD3<Float>
            var high: SIMD3<Float>
            var flow: CFDFlowDirection?
            var up: CFDUpDirection?
            var scale: CGFloat
        }

        func setup(in view: SCNView) {
            let cameraNode = SCNNode()
            let camera = SCNCamera()
            camera.zNear = 0.001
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
            ambient.light?.color = NSColor(calibratedWhite: 0.92, alpha: 1)
            ambient.name = "ambient-light"
            view.scene?.rootNode.addChildNode(ambient)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 780
            key.light?.color = NSColor(calibratedWhite: 1, alpha: 1)
            key.eulerAngles = SCNVector3(-0.72, 0.55, 0.12)
            key.name = "key-light"
            view.scene?.rootNode.addChildNode(key)

            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .directional
            fill.light?.intensity = 280
            fill.eulerAngles = SCNVector3(0.35, -0.85, 0.1)
            fill.name = "fill-light"
            view.scene?.rootNode.addChildNode(fill)
        }

        func viewDidLayout(in view: SCNView) {
            hasBounds = true
            apply(in: view)
        }

        func setScale(_ scale: Float, in view: SCNView) {
            pendingScale = scale
            apply(in: view)
        }

        /// Swap only the overlay surfaces (time frames). Camera, body and legend stay.
        func setOverlayOverride(_ overlays: [ResultsMeshData]?, in view: SCNView) {
            guard let scene = view.scene else { return }
            overlayNodes.forEach { $0.removeFromParentNode() }
            overlayNodes = (overlays ?? pendingMesh.overlayMeshes).compactMap { makeModelNode(mesh: $0, scale: 0) }
            for node in overlayNodes {
                node.name = "results-overlay"
                scene.rootNode.addChildNode(node)
            }
            // Min/max callouts belong to the latest state, not to an older frame.
            extremaNode?.isHidden = overlays != nil
        }

        func update(
            in view: SCNView,
            mesh: ResultsMeshData,
            deformationScale: Double,
            colorScheme: ColorScheme,
            backgroundStyle: ResultsPreviewBackground,
            showExtremaLabels: Bool,
            cameraFitScale: CGFloat
        ) {
            pendingMesh = mesh
            pendingScale = Float(deformationScale)
            pendingScheme = colorScheme
            pendingBackground = backgroundStyle
            pendingShowExtrema = showExtremaLabels
            pendingCameraFitScale = cameraFitScale
            if view.bounds.width > 1, view.bounds.height > 1 {
                hasBounds = true
            }
            guard hasBounds else { return }
            apply(in: view)
        }

        /// Runs on every SwiftUI update, so each part only rebuilds what changed.
        private func apply(in view: SCNView) {
            guard let scene = view.scene else { return }
            let bg = Self.previewBackground(for: pendingScheme, style: pendingBackground)
            if bg != shownBackground {
                view.backgroundColor = bg
                scene.background.contents = bg
                shownBackground = bg
            }

            // Comparing is cheap: equal arrays normally share their storage. New
            // labels alone do not rebuild the surfaces.
            var plain = pendingMesh
            plain.customMarkers = nil
            let isNewMesh = shownMesh != plain
            if isNewMesh {
                modelNode?.removeFromParentNode()
                streamlinesNode?.removeFromParentNode()
                overlayNodes.forEach { $0.removeFromParentNode() }
                modelNode = makeModelNode(mesh: pendingMesh, scale: pendingScale)
                streamlinesNode = makeStreamlinesNode(pendingMesh.streamlines)
                overlayNodes = pendingMesh.overlayMeshes.compactMap { makeModelNode(mesh: $0, scale: pendingScale) }
                if let modelNode {
                    scene.rootNode.addChildNode(modelNode)
                }
                if let streamlinesNode {
                    scene.rootNode.addChildNode(streamlinesNode)
                }
                for node in overlayNodes {
                    node.name = "results-overlay"
                    scene.rootNode.addChildNode(node)
                }
                shownMesh = plain
                shownExtrema = nil
            } else if shownScale != pendingScale {
                if pendingMesh.displacements != nil, let modelNode { updateDeformation(of: modelNode, mesh: pendingMesh, scale: pendingScale) }
                if pendingMesh.overlayMeshes.count == overlayNodes.count {
                    for (node, mesh) in zip(overlayNodes, pendingMesh.overlayMeshes) where mesh.displacements != nil {
                        updateDeformation(of: node, mesh: mesh, scale: pendingScale)
                    }
                }
            }

            if shownExtrema?.visible != pendingShowExtrema || shownExtrema?.scale != pendingScale || shownMarkers != pendingMesh.customMarkers {
                extremaNode?.removeFromParentNode()
                extremaNode = nil
                if pendingShowExtrema, pendingMesh.showsFieldColors || pendingMesh.customMarkers != nil {
                    let markers = pendingMesh.fieldExtrema(deformationScale: pendingScale)
                    if let node = makeExtremaNode(markers: markers, mesh: pendingMesh) {
                        extremaNode = node
                        scene.rootNode.addChildNode(node)
                    }
                }
                shownExtrema = (pendingShowExtrema, pendingScale)
                shownMarkers = pendingMesh.customMarkers
            }

            if isNewMesh || shownScale != pendingScale || axesNode == nil {
                axesNode?.removeFromParentNode()
                axesNode = nil
                if let modelNode {
                    let (minB, maxB) = modelNode.boundingBox
                    let size = max(maxB.x - minB.x, maxB.y - minB.y, maxB.z - minB.z, 0.01)
                    let axes = makeAxes(
                        anchor: modelNode.convertPosition(minB, to: nil),
                        length: Double(max(size * 0.15, 0.01))
                    )
                    scene.rootNode.addChildNode(axes)
                    axesNode = axes
                }
            }
            shownScale = pendingScale
            fitCameraIfNeeded(in: view, isNewMesh: isNewMesh)
        }

        /// New colours, another smoothing or a resized window keep the user's view.
        private func fitCameraIfNeeded(in view: SCNView, isNewMesh: Bool) {
            if isNewMesh || fittedFrame == nil {
                let bounds = pendingMesh.bounds
                let frame = FitFrame(low: bounds.min, high: bounds.max, flow: pendingFlow, up: pendingUp, scale: pendingCameraFitScale)
                if !isSameFrame(frame, fittedFrame) {
                    fittedFrame = frame
                    fit(in: view)
                    return
                }
            }
            // The first layouts often come with a provisional size.
            if view.bounds.size != fittedSize, let fittedCamera, view.pointOfView?.simdWorldTransform == fittedCamera {
                fit(in: view)
            }
        }

        private func fit(in view: SCNView) {
            fitCamera(in: view)
            fittedSize = view.bounds.size
            fittedCamera = view.pointOfView?.simdWorldTransform
        }

        /// Smoothing moves the outline by less than a cell; that is no reason to jump.
        private func isSameFrame(_ a: FitFrame, _ b: FitFrame?) -> Bool {
            guard let b, a.flow == b.flow, a.up == b.up, a.scale == b.scale else { return false }
            let tolerance = 0.03 * simd_length(b.high - b.low)
            return simd_distance(a.low, b.low) <= tolerance && simd_distance(a.high, b.high) <= tolerance
        }

        private static func previewBackground(
            for scheme: ColorScheme,
            style: ResultsPreviewBackground
        ) -> NSColor {
            switch style {
            case .reportWhite:
                return NSColor(calibratedWhite: 1.0, alpha: 1)
            case .adaptive:
                switch scheme {
                case .dark:
                    return NSColor(calibratedWhite: 0.14, alpha: 1)
                default:
                    return NSColor(calibratedWhite: 0.90, alpha: 1)
                }
            }
        }

        private func updateDeformation(of node: SCNNode, mesh: ResultsMeshData, scale: Float) {
            guard let geometry = node.geometry, !mesh.vertices.isEmpty else { return }
            let floats = mesh.deformedVertexFloats(scale: scale)
            let vertexData = floats.withUnsafeBufferPointer { Data(buffer: $0) }
            let source = SCNGeometrySource(
                data: vertexData,
                semantic: .vertex,
                vectorCount: floats.count / 3,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )
            let normalFloats = Self.smoothNormals(vertexFloats: floats, indices: mesh.indices)
            let normalData = normalFloats.withUnsafeBufferPointer { Data(buffer: $0) }
            let normalSource = SCNGeometrySource(
                data: normalData,
                semantic: .normal,
                vectorCount: normalFloats.count / 3,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )
            var sources = geometry.sources.filter { $0.semantic != .vertex && $0.semantic != .normal }
            sources.insert(source, at: 0)
            sources.insert(normalSource, at: 1)
            let newGeom = SCNGeometry(sources: sources, elements: geometry.elements)
            newGeom.materials = geometry.materials
            node.geometry = newGeom
        }

        private func makeModelNode(mesh: ResultsMeshData, scale: Float) -> SCNNode? {
            guard !mesh.vertices.isEmpty, !mesh.indices.isEmpty else { return nil }
            // Pack to contiguous floats — SIMD3 stride is 16 bytes; SceneKit expects 12.
            let floats = mesh.deformedVertexFloats(scale: scale)
            let vertexData = floats.withUnsafeBufferPointer { Data(buffer: $0) }
            let source = SCNGeometrySource(
                data: vertexData,
                semantic: .vertex,
                vectorCount: floats.count / 3,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )

            let normalFloats = Self.smoothNormals(vertexFloats: floats, indices: mesh.indices)
            let normalData = normalFloats.withUnsafeBufferPointer { Data(buffer: $0) }
            let normalSource = SCNGeometrySource(
                data: normalData,
                semantic: .normal,
                vectorCount: normalFloats.count / 3,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )

            // Vertex colors
            var colors = [Float](repeating: 1, count: mesh.vertices.count * 4)
            if mesh.claySurface {
                // Matte clay shell — optionally translucent so internal ribbons show through.
                let alpha = max(0.08, min(1, mesh.shellOpacity))
                let clay = mesh.clayColor ?? SIMD3(0.78, 0.80, 0.84)
                for i in mesh.vertices.indices {
                    colors[4 * i] = clay.x; colors[4 * i + 1] = clay.y; colors[4 * i + 2] = clay.z; colors[4 * i + 3] = alpha
                }
            } else {
                let table = FieldColormap.table(style: mesh.colormapStyle)
                let mask = mesh.solidVertexMask
                for i in 0..<min(mesh.scalars.count, mesh.vertices.count) {
                    let t = FieldColormap.normalized(mesh.scalars[i], min: mesh.minScalar, max: mesh.maxScalar)
                    let c = mask?[i] == true ? SIMD3<Float>(0.05, 0.05, 0.05) : FieldColormap.lookup(t, in: table)
                    colors[4 * i] = c.x; colors[4 * i + 1] = c.y; colors[4 * i + 2] = c.z
                }
            }
            let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
            let colorSource = SCNGeometrySource(
                data: colorData,
                semantic: .color,
                vectorCount: mesh.vertices.count,
                usesFloatComponents: true,
                componentsPerVector: 4,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 4
            )

            let indexData = mesh.indices.withUnsafeBufferPointer { Data(buffer: $0) }
            let element = SCNGeometryElement(
                data: indexData,
                primitiveType: .triangles,
                primitiveCount: mesh.indices.count / 3,
                bytesPerIndex: MemoryLayout<UInt32>.size
            )
            let geometry = SCNGeometry(sources: [source, normalSource, colorSource], elements: [element])
            let material = SCNMaterial()
            // Lit shading keeps field colors but restores shape cues (was .constant → “glow”).
            material.lightingModel = .blinn
            material.isDoubleSided = true
            material.diffuse.contents = NSColor.white
            material.locksAmbientWithDiffuse = true
            material.specular.contents = NSColor(calibratedWhite: mesh.claySurface ? 0.28 : 0.22, alpha: 1)
            material.shininess = mesh.claySurface ? 0.12 : 0.18
            if mesh.claySurface {
                let opaque = mesh.shellOpacity >= 0.99
                material.transparency = CGFloat(opaque ? 1 : max(0.08, min(1, mesh.shellOpacity)))
                material.blendMode = .alpha
                material.transparencyMode = .aOne
                material.writesToDepthBuffer = opaque
                material.readsFromDepthBuffer = true
            }
            geometry.materials = [material]

            let node = SCNNode(geometry: geometry)
            node.name = "results-model"
            if mesh.claySurface {
                node.renderingOrder = mesh.shellOpacity < 0.99 ? 10 : 0
                node.opacity = 1
            }
            if let edges = mesh.edgeIndices, edges.count >= 2 {
                let edgeData = edges.withUnsafeBufferPointer { Data(buffer: $0) }
                let lines = SCNGeometry(sources: [source], elements: [SCNGeometryElement(
                    data: edgeData, primitiveType: .line, primitiveCount: edges.count / 2,
                    bytesPerIndex: MemoryLayout<UInt32>.size
                )])
                let lineMaterial = SCNMaterial()
                lineMaterial.lightingModel = .constant
                lineMaterial.diffuse.contents = NSColor(calibratedWhite: 0.12, alpha: 0.85)
                lines.materials = [lineMaterial]
                let lineNode = SCNNode(geometry: lines)
                lineNode.name = "results-edges"
                lineNode.renderingOrder = 5
                node.addChildNode(lineNode)
            }
            return node
        }

        private func makeStreamlinesNode(_ set: StreamlineSet?) -> SCNNode? {
            guard let set, !set.isEmpty else { return nil }

            // SceneKit lines are 1px — prism tubes; radius from StreamlineSet (body-scaled).
            let radius = max(set.tubeRadiusMetres, 0.00008)
            let sides = 16

            var positions: [Float] = []
            var colors: [Float] = []
            var indices: [UInt32] = []
            positions.reserveCapacity(set.points.count * sides * 3)
            colors.reserveCapacity(set.points.count * sides * 4)

            let streamColors = FieldColormap.table(style: .sequential)
            func appendVertexColor(_ value: Float) {
                let t = FieldColormap.normalized(value, min: set.minScalar, max: set.maxScalar)
                let c = FieldColormap.lookup(t, in: streamColors)
                colors.append(c.x); colors.append(c.y); colors.append(c.z); colors.append(1)
            }

            func frame(tangent: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
                var n = simd_cross(tangent, SIMD3<Float>(0, 0, 1))
                if simd_length_squared(n) < 1e-8 {
                    n = simd_cross(tangent, SIMD3<Float>(0, 1, 0))
                }
                n = simd_normalize(n)
                let b = simd_normalize(simd_cross(tangent, n))
                return (n, b)
            }

            for line in set.lines where line.count >= 2 {
                var ringStarts: [UInt32] = []
                ringStarts.reserveCapacity(line.count)
                for i in 0..<line.count {
                    let pi = Int(line[i])
                    guard pi < set.points.count else { continue }
                    let p = set.points[pi]
                    let tangent: SIMD3<Float>
                    if i + 1 < line.count, Int(line[i + 1]) < set.points.count {
                        let d = set.points[Int(line[i + 1])] - p
                        tangent = simd_length(d) > 1e-9 ? simd_normalize(d) : SIMD3(1, 0, 0)
                    } else if i > 0, Int(line[i - 1]) < set.points.count {
                        let d = p - set.points[Int(line[i - 1])]
                        tangent = simd_length(d) > 1e-9 ? simd_normalize(d) : SIMD3(1, 0, 0)
                    } else {
                        tangent = SIMD3(1, 0, 0)
                    }
                    let (n, b) = frame(tangent: tangent)
                    let base = UInt32(positions.count / 3)
                    ringStarts.append(base)
                    let scalar = pi < set.scalars.count ? set.scalars[pi] : set.minScalar
                    for s in 0..<sides {
                        let ang = Float(s) / Float(sides) * (2 * Float.pi)
                        let offset = (cos(ang) * n + sin(ang) * b) * radius
                        let q = p + offset
                        positions.append(contentsOf: [q.x, q.y, q.z])
                        appendVertexColor(scalar)
                    }
                }
                for i in 0..<(ringStarts.count - 1) {
                    let a = ringStarts[i]
                    let c = ringStarts[i + 1]
                    for s in 0..<sides {
                        let s1 = UInt32((s + 1) % sides)
                        let i0 = a + UInt32(s)
                        let i1 = a + s1
                        let i2 = c + UInt32(s)
                        let i3 = c + s1
                        indices.append(contentsOf: [i0, i2, i1, i1, i2, i3])
                    }
                }
            }
            guard !indices.isEmpty else { return nil }

            let posData = positions.withUnsafeBufferPointer { Data(buffer: $0) }
            let colData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
            let idxData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
            let posSource = SCNGeometrySource(
                data: posData,
                semantic: .vertex,
                vectorCount: positions.count / 3,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )
            let colSource = SCNGeometrySource(
                data: colData,
                semantic: .color,
                vectorCount: colors.count / 4,
                usesFloatComponents: true,
                componentsPerVector: 4,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 4
            )
            let element = SCNGeometryElement(
                data: idxData,
                primitiveType: .triangles,
                primitiveCount: indices.count / 3,
                bytesPerIndex: MemoryLayout<UInt32>.size
            )
            let geometry = SCNGeometry(sources: [posSource, colSource], elements: [element])
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = NSColor.white
            material.isDoubleSided = true
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.name = "streamlines"
            node.renderingOrder = 20
            return node
        }

        /// Area-weighted vertex normals for Blinn shading.
        private static func smoothNormals(vertexFloats: [Float], indices: [UInt32]) -> [Float] {
            let count = vertexFloats.count / 3
            var normals = Array(repeating: SIMD3<Float>(repeating: 0), count: count)
            let triCount = indices.count / 3
            for t in 0..<triCount {
                let i0 = Int(indices[t * 3])
                let i1 = Int(indices[t * 3 + 1])
                let i2 = Int(indices[t * 3 + 2])
                guard i0 < count, i1 < count, i2 < count else { continue }
                let p0 = SIMD3(vertexFloats[i0 * 3], vertexFloats[i0 * 3 + 1], vertexFloats[i0 * 3 + 2])
                let p1 = SIMD3(vertexFloats[i1 * 3], vertexFloats[i1 * 3 + 1], vertexFloats[i1 * 3 + 2])
                let p2 = SIMD3(vertexFloats[i2 * 3], vertexFloats[i2 * 3 + 1], vertexFloats[i2 * 3 + 2])
                let face = simd_cross(p1 - p0, p2 - p0)
                normals[i0] += face
                normals[i1] += face
                normals[i2] += face
            }
            var out: [Float] = []
            out.reserveCapacity(count * 3)
            for n in normals {
                let len = simd_length(n)
                let u = len > 1e-12 ? n / len : SIMD3<Float>(0, 1, 0)
                out.append(contentsOf: [u.x, u.y, u.z])
            }
            return out
        }

        private func makeExtremaNode(markers: [FieldExtremumMarker], mesh: ResultsMeshData) -> SCNNode? {
            guard !markers.isEmpty else { return nil }
            let root = SCNNode()
            root.name = "field-extrema"
            let bounds = mesh.bounds
            let extent = max(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y, bounds.max.z - bounds.min.z, 0.01)
            let lift = extent * 0.045
            let plateWidth = extent * 0.16
            let pinRadius = extent * 0.007

            for marker in markers {
                let valueText: String
                if !marker.value.isFinite {
                    valueText = "–"
                } else if abs(marker.value) >= 100 || abs(marker.value) < 0.01 {
                    valueText = String(format: "%.3g", marker.value)
                } else {
                    valueText = String(format: "%.3f", marker.value)
                }
                let isPlainName = marker.kind == .probe && !marker.value.isFinite && marker.unit.isEmpty
                let caption = isPlainName ? marker.title : "\(marker.title) \(valueText)\(marker.unit.isEmpty ? "" : " \(marker.unit)")"
                let accent = marker.kind == .max ? NSColor.systemOrange : marker.kind == .min ? NSColor.systemTeal : NSColor.systemYellow

                let pin = SCNNode(geometry: SCNSphere(radius: CGFloat(pinRadius)))
                pin.geometry?.firstMaterial?.diffuse.contents = accent
                pin.geometry?.firstMaterial?.lightingModel = .constant
                pin.geometry?.firstMaterial?.readsFromDepthBuffer = false
                pin.geometry?.firstMaterial?.writesToDepthBuffer = false
                pin.position = SCNVector3(marker.position.x, marker.position.y, marker.position.z)
                pin.renderingOrder = 90

                let label = makeBillboardLabel(
                    caption: caption,
                    accent: accent,
                    worldWidth: plateWidth
                )
                label.position = SCNVector3(
                    marker.position.x,
                    // Both on one spot must stay readable.
                    marker.position.y + (marker.kind == .min ? -lift : lift),
                    marker.position.z
                )
                label.renderingOrder = 100

                root.addChildNode(pin)
                root.addChildNode(label)
            }
            return root
        }

        private func makeBillboardLabel(caption: String, accent: NSColor, worldWidth: Float) -> SCNNode {
            let font = NSFont.systemFont(ofSize: 22, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: accent
            ]
            let attributed = NSAttributedString(string: caption, attributes: attrs)
            let textSize = attributed.size()
            let pad: CGFloat = 10
            let imgSize = NSSize(
                width: max(8, ceil(textSize.width + pad * 2)),
                height: max(8, ceil(textSize.height + pad * 2))
            )
            let image = NSImage(size: imgSize)
            image.lockFocus()
            NSColor.black.withAlphaComponent(0.88).setFill()
            NSBezierPath(roundedRect: NSRect(origin: .zero, size: imgSize), xRadius: 7, yRadius: 7).fill()
            attributed.draw(at: NSPoint(x: pad, y: pad * 0.85))
            image.unlockFocus()

            let aspect = Float(imgSize.height / max(imgSize.width, 1))
            let plane = SCNPlane(width: CGFloat(worldWidth), height: CGFloat(worldWidth * aspect))
            let material = SCNMaterial()
            material.diffuse.contents = image
            material.lightingModel = .constant
            material.isDoubleSided = true
            material.readsFromDepthBuffer = false
            material.writesToDepthBuffer = false
            material.transparencyMode = .aOne
            plane.materials = [material]

            let node = SCNNode(geometry: plane)
            node.constraints = [SCNBillboardConstraint()]
            return node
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
            if let box = pendingMesh.framingBox, box.count == 2 {
                minimum = SCNVector3(box[0].x, box[0].y, box[0].z)
                maximum = SCNVector3(box[1].x, box[1].y, box[1].z)
            } else if let modelNode {
                let (minB, maxB) = modelNode.boundingBox
                minimum = modelNode.convertPosition(minB, to: nil)
                maximum = modelNode.convertPosition(maxB, to: nil)
            } else {
                minimum = SCNVector3(-0.5, -0.5, -0.5)
                maximum = SCNVector3(0.5, 0.5, 0.5)
            }
            if let flow = pendingFlow {
                // CFD: flow from the left, vertical axis up.
                let aligned = PreviewCameraFit.flowAligned(.isometric, flow: flow, up: pendingUp)
                PreviewCameraFit.apply(to: view, min: minimum, max: maximum,
                                       direction: aligned.direction, up: aligned.up, scale: pendingCameraFitScale)
            } else {
                PreviewCameraFit.apply(to: view, min: minimum, max: maximum,
                                       direction: SCNVector3(1.35, 0.85, 1.35), scale: pendingCameraFitScale)
            }
            updateOrbitPivot(in: view)
        }
    }
}
