//
//  PrintPathControls.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

extension EnvironmentValues {
    /// Print file of the active part; previews of that part can draw its beads.
    @Entry var printPathSource: PrintPathSource?
}

/// Switches a preview between the printed lines and the calculation model.
struct PrintPathControls: View {
    let mesh: PrintPathMesh?
    let error: String?
    @Binding var showsPaths: Bool
    @Binding var layer: Double

    private var lastLayer: Int { max((mesh?.layerTops.count ?? 1) - 1, 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Show", selection: $showsPaths) {
                Text("Print lines").tag(true)
                Text("Averaged cells").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if showsPaths {
                if let mesh, lastLayer > 0 {
                    let index = min(Int(layer), lastLayer)
                    HStack(spacing: 8) {
                        Slider(value: $layer, in: 0...Double(lastLayer))
                            .frame(width: 130)
                            .accessibilityLabel(L("Shown up to layer"))
                        Text("Layer \(index + 1) of \(lastLayer + 1) · \(mesh.layerTops[index].formatted(.number.precision(.fractionLength(2)))) mm")
                            .monospacedDigit()
                    }
                    HStack(spacing: 10) {
                        legend(.outerWall, L("Outer wall"))
                        legend(.solid, L("Inner wall, solid layer"))
                        legend(.infill, L("Infill"))
                    }
                } else if let error {
                    Text(error).foregroundStyle(.orange).frame(maxWidth: 260, alignment: .leading)
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Reading print lines…")
                    }
                }
            }
        }
        .font(.caption)
        .controlSize(.small)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func legend(_ role: PrintToolpath.Role, _ title: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(Color(nsColor: PrintPathMesh.color(role))).frame(width: 8, height: 8)
            Text(title)
        }
    }
}
