//
//  TopologyGoalControls.swift
//  Kernfield - Open Engineering Workbench
//
//  What a bionic run looks for, and the limits its part must keep.
//

import SwiftUI

struct TopologyGoalControls: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var showsMore = false

    private var limits: TopologyDesignLimits { model.topoSettings.limits }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent {
                Picker("Goal", selection: $model.topoSettings.goal) {
                    ForEach(TopologyGoal.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            } label: {
                FieldInfoLabel(title: L("Goal"), info: L("Stiffest part: you choose the volume. Lightest part: you choose the safety factor and the limits, and Kernfield searches for the smallest mass that keeps them all. Compare: five volumes side by side. The last two run several optimisations in a row and take that much longer."))
            }
            switch model.topoSettings.goal {
            case .volume:
                share(L("Material to keep"), $model.topoSettings.bionicVolumeFraction,
                      info: L("Share of the free design space that stays solid. Load and support faces come on top."))
                Toggle("Add material until the safety factor holds", isOn: $model.topoSettings.bionicEnforceStress)
                    .fieldInfo(L("If the optimised part exceeds yield ÷ safety factor away from loads and supports, the run repeats with more volume (up to four attempts)."))
            case .lightest:
                Text(String(format: L("Searches with up to %d optimisations for the lightest part that keeps the safety factor and every limit below. All parts of the search stay available for comparison."), TopologyBionicOptimizer.maxSearchSteps))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .series:
                share(L("Smallest volume"), $model.topoSettings.limits.seriesLow, info: L("Share of the free design space in the lightest of the five parts."))
                share(L("Largest volume"), $model.topoSettings.limits.seriesHigh, info: L("Share of the free design space in the heaviest of the five parts."))
            }
            number(L("Largest displacement"), $model.topoSettings.limits.maxDisplacementMillimetres, unit: "mm",
                   info: L("The largest movement of any point in any load case. 0 = no limit. With the goals “stiffest” and “compare” limits are only checked and reported."))
            DisclosureGroup(isExpanded: $showsMore) {
                VStack(alignment: .leading, spacing: 12) {
                    number(L("Load direction tolerance"), $model.topoSettings.limits.loadTiltDegrees, unit: "°",
                           info: L("Every load may also point this far to any side. The part is optimised and checked for the given direction and four tilted ones. This takes about three times as long. 0 = exact direction; at most 45°."))
                    number(L("Buckling safety"), $model.topoSettings.limits.minBucklingFactor, unit: "×",
                           info: L("How many times the load could grow before thin struts or walls buckle, for example 3. Checked for each load case in its given direction. 0 = no check. Walls of one or two grid cells come out too stiff, so leave a margin."))
                    number(L("Lowest natural frequency"), $model.topoSettings.limits.minFrequencyHz, unit: "Hz",
                           info: L("Keeps the first vibration above this frequency, for example above the highest motor speed (rpm ÷ 60). 0 = no check."))
                    if limits.minFrequencyHz > 0 {
                        number(L("Attached mass"), $model.topoSettings.limits.attachedMassKilograms, unit: "kg",
                               info: L("Mass the part carries, such as a motor. It is spread over the loaded faces and lowers the frequency."))
                    }
                    printControls
                }
                .padding(.top, 8)
            } label: {
                Text(L("Further limits and 3D printing")) + Text(activeCount > 0 ? " (\(activeCount))" : "").foregroundStyle(.secondary)
            }
        }
        .onAppear { showsMore = activeCount > 0 }
    }

    private var activeCount: Int {
        [limits.loadTiltDegrees > 0, limits.minBucklingFactor > 0, limits.minFrequencyHz > 0, limits.print != nil].filter { $0 }.count
    }

    private var print: Binding<TopologyPrintSettings> {
        Binding(get: { model.topoSettings.limits.print ?? TopologyPrintSettings() }, set: { model.topoSettings.limits.print = $0 })
    }

    @ViewBuilder private var printControls: some View {
        Toggle("Calculate as FDM print", isOn: Binding(
            get: { limits.print != nil },
            set: { isOn in
                guard isOn else { model.topoSettings.limits.print = nil; return }
                var fresh = TopologyPrintSettings()
                let nonlinear = model.femSettings.nonlinear
                if nonlinear.directionalStiffness { fresh.layerAxis = nonlinear.normalAxis == .x ? 0 : nonlinear.normalAxis == .y ? 1 : 2 }
                model.topoSettings.limits.print = fresh
            }))
            .fieldInfo(L("Uses the lower stiffness and strength across the layers, solid walls with infill inside, and keeps members thick enough for all perimeters."))
        if limits.print != nil {
            LabeledContent {
                Picker("Print direction", selection: print.layerAxis) {
                    Text(verbatim: "X").tag(0); Text(verbatim: "Y").tag(1); Text(verbatim: "Z").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 160)
            } label: {
                FieldInfoLabel(title: L("Print direction"), info: L("Direction in which the layers are stacked, in the axes of the part. Pull across the layers counts against the weaker layer bond."))
            }
            number(L("Nozzle diameter"), print.nozzleMillimetres, unit: "mm", info: L("Lines are taken 12.5 % wider than the nozzle, as slicers usually do."))
            LabeledContent {
                Stepper(value: print.perimeters, in: 1...12) { Text("\(print.wrappedValue.perimeters)").monospacedDigit() }.frame(maxWidth: 120)
            } label: {
                FieldInfoLabel(title: L("Perimeters"), info: L("Closed lines on each side of a wall. Tops and bottoms are taken as thick as the walls."))
            }
            LabeledContent {
                HStack {
                    Slider(value: print.infillPercent, in: 0...100, step: 5)
                    Text(String(format: "%.0f %%", print.wrappedValue.infillPercent)).font(.caption.monospaced()).frame(width: 48, alignment: .trailing)
                }
            } label: {
                FieldInfoLabel(title: L("Infill"), info: L("Filling of the inside. It counts for mass, stiffness and strength of the finished part."))
            }
            Text(String(format: L("Smallest wall with all perimeters: %.2f mm"), print.wrappedValue.minimumWallMillimetres))
                .font(.caption).foregroundStyle(.secondary)
            if let material = model.selectedFEMMaterial, material.youngsModulusDirectionalPa?.v3 == nil || material.tensileStrengthDirectionalPa?.v3 == nil {
                Label(L("“\(material.name)” has no values across the layers. Choose an FFF material to include layer bonding."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func share(_ title: String, _ value: Binding<Double>, info: String) -> some View {
        LabeledContent {
            HStack {
                Slider(value: value, in: 0.05...0.7, step: 0.01)
                Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))).font(.caption.monospaced()).frame(width: 40, alignment: .trailing)
            }
        } label: { FieldInfoLabel(title: title, info: info) }
    }

    private func number(_ title: String, _ value: Binding<Double>, unit: String, info: String) -> some View {
        LabeledContent {
            HStack {
                TextField(title, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(0, $0) }), format: .number.precision(.fractionLength(0...3)))
                Text(verbatim: unit).frame(width: 26, alignment: .leading)
            }
            .frame(maxWidth: 140)
        } label: { FieldInfoLabel(title: title, info: info) }
    }
}
