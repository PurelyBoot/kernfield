//
//  FEMSectionControls.swift
//  Kernfield - Open Engineering Workbench
//

import simd
import SwiftUI

/// Cuts the result open along x, y or z.
struct FEMSectionControls: View {
    @Binding var section: FEMSectionPlane
    /// Bounds of the whole part [m].
    let bounds: (min: SIMD3<Float>, max: SIMD3<Float>)

    private var positionText: String {
        let axis = section.axis.rawValue
        let low = Double(bounds.min[axis]), high = Double(bounds.max[axis])
        return String(format: "%.1f mm", (low + (high - low) * section.fraction) * 1000)
    }

    var body: some View {
        HStack {
            Toggle("Section", isOn: $section.isOn)
                .toggleStyle(.checkbox)
                .help(L("Cut the part open and see the values inside."))
            if section.isOn {
                Picker("Direction", selection: $section.axis) {
                    ForEach(FEMSectionPlane.Axis.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 110)
                Slider(value: $section.fraction, in: 0...1)
                    .accessibilityLabel(L("Section position"))
                Text(positionText)
                    .font(.caption.monospaced())
                    .frame(width: 76, alignment: .trailing)
                Button {
                    section.isFlipped.toggle()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .accessibilityLabel(L("Show the other half"))
                }
                .help(L("Show the other half"))
            } else {
                Spacer()
            }
        }
        .font(.caption)
    }
}
