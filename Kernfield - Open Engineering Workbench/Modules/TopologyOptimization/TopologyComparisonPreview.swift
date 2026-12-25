import SwiftUI

struct TopologyComparisonPreview: View {
    private struct Variant: Hashable {
        var original: Bool
        var smoothing: TopologySurfaceSmoothing
    }

    private struct Surface {
        var clay: ResultsMeshData
        var stress: ResultsMeshData
        var deviation: Double?
    }

    @Environment(WorkbenchModel.self) private var model
    let result: TopologyOptimizationResult
    @State private var original = false
    @State private var stress = false
    /// Finished surfaces; switching back to one is immediate.
    @State private var surfaces: [Variant: Surface] = [:]
    /// Stays visible while the next surface is prepared.
    @State private var shown: Variant?
    @State private var busy = false
    @State private var error = ""

    private var smoothing: TopologySurfaceSmoothing { model.topoSurfaceSmoothing }
    private var wanted: Variant { Variant(original: original, smoothing: smoothing) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { controls }
                VStack(alignment: .leading, spacing: 8) { controls }
            }
            if let shown, let surface = surfaces[shown] {
                ResultsPreviewView(mesh: stress ? surface.stress : surface.clay, deformationScale: .constant(0), showDeformationSlider: false,
                                   exportBaseName: "topo-\(shown.original ? "original" : "proposal")-\(model.project.name)",
                                   exportDirectoryURL: model.exportsDirectoryURL(for: .topologyOptimization),
                                   showExtremaLabels: stress && model.showFieldExtremaLabels)
                    .frame(minHeight: 430)
                    .overlay {
                        if busy { ProgressView("Preparing surface…").padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)) }
                    }
            } else if busy {
                ProgressView("Preparing surface…").frame(maxWidth: .infinity, minHeight: 430)
            }
            Text(smoothing == .off ? L("Exact voxel boundary used for the retained FEM domain.") : L("Smooth surface for display, STL/STEP export and Send to FEM. Load, support and preserve faces with their holes and edges follow the original part exactly. Check it before manufacturing."))
                .font(.caption).foregroundStyle(.secondary)
            if let deviation = shown.flatMap({ surfaces[$0]?.deviation }), smoothing != .off {
                Text(String(format: L("Volume deviation from the kept voxels: %+.2f %%"), deviation * 100))
                    .font(.caption.monospacedDigit()).foregroundStyle(abs(deviation) > 0.02 ? .orange : .secondary)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }
        .task(id: wanted) {
            let variant = wanted, result = result
            let path = model.importedGeometryPath, cached = model.cachedImportedSTLMesh
            error = ""
            if surfaces[variant] != nil {
                shown = variant
                busy = false
                return
            }
            busy = true
            do {
                let surface = try await Task.detached(priority: .userInitiated) {
                    let part = variant.original ? cached ?? (path.isEmpty ? nil : try? STLAnalyzer().parseSTL(at: path)) : nil
                    let value = try TopologyOptimizationPipeline.previewSurface(from: result, smoothing: variant.smoothing, original: variant.original, part: part)
                    var clay = value.mesh
                    clay.claySurface = true
                    return Surface(clay: clay, stress: value.mesh, deviation: value.volumeDeviation)
                }.value
                guard !Task.isCancelled else { return }
                surfaces[variant] = surface
                shown = variant
                busy = false
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                busy = false
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Picker("Geometry", selection: $original) {
            Text("Proposal").tag(false)
            Text("Original design domain").tag(true)
        }
        .pickerStyle(.segmented).fixedSize()
        Picker("Smoothing", selection: Binding(get: { model.topoSurfaceSmoothing }, set: { model.topoSurfaceSmoothing = $0 })) {
            ForEach(TopologySurfaceSmoothing.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).fixedSize()
        .fieldInfo(L("Light and Strong extract a closed surface from the kept voxels and smooth it; thin struts and flat faces of the design domain are kept, the volume matches the voxels. The same surface is exported and sent to FEM. Off shows the exact voxel domain."))
        Toggle(result.bionic == nil ? L("Original stress colors") : L("Stress colors"), isOn: $stress).fixedSize()
    }
}
