import SwiftUI

struct TopologyComparisonPreview: View {
    @Environment(WorkbenchModel.self) private var model
    let result: TopologyOptimizationResult
    @State private var original = false
    @State private var deviation: Double?
    @State private var stress = false
    @State private var mesh: ResultsMeshData?
    @State private var busy = false
    @State private var error = ""

    private var smoothing: TopologySurfaceSmoothing { model.topoSurfaceSmoothing }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Geometry", selection: $original) {
                    Text("Proposal").tag(false)
                    Text("Original design domain").tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 340)
                Picker("Smoothing", selection: Binding(get: { model.topoSurfaceSmoothing }, set: { model.topoSurfaceSmoothing = $0 })) {
                    ForEach(TopologySurfaceSmoothing.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 300)
                .fieldInfo(L("Light and Strong extract a closed surface from the kept voxels and smooth it; thin struts and flat faces of the design domain are kept, the volume matches the voxels. The same surface is exported and sent to FEM. Off shows the exact voxel domain."))
                Toggle(result.bionic == nil ? L("Original stress colors") : L("Stress colors"), isOn: $stress)
            }
            if busy { ProgressView("Preparing surface…") }
            if let mesh {
                var displayed = mesh
                let _ = displayed.claySurface = !stress
                ResultsPreviewView(mesh: displayed, deformationScale: .constant(0), showDeformationSlider: false,
                                   exportBaseName: "topo-\(original ? "original" : "proposal")-\(model.project.name)",
                                   exportDirectoryURL: model.exportsDirectoryURL(for: .topologyOptimization),
                                   showExtremaLabels: stress && model.showFieldExtremaLabels)
                    .frame(minHeight: 430)
            }
            Text(smoothing == .off ? L("Exact voxel boundary used for the retained FEM domain.") : L("Smooth surface for display, STL/STEP export and Send to FEM. It is closed and keeps flat faces of the design domain flat. Check it before manufacturing."))
                .font(.caption).foregroundStyle(.secondary)
            if let deviation, smoothing != .off {
                Text(String(format: L("Volume deviation from the kept voxels: %+.2f %%"), deviation * 100))
                    .font(.caption.monospacedDigit()).foregroundStyle(abs(deviation) > 0.02 ? .orange : .secondary)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }
        .task(id: "\(original)-\(smoothing.rawValue)") {
            busy = true; error = ""
            let original = original, smoothing = smoothing, result = result
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    try TopologyOptimizationPipeline.previewSurface(from: result, smoothing: smoothing, original: original)
                }.value
                guard !Task.isCancelled else { return }
                mesh = value.mesh; deviation = value.volumeDeviation; busy = false
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription; busy = false
            }
        }
    }
}
