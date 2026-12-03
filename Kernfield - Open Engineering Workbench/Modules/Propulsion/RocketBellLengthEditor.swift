//
//  RocketBellLengthEditor.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Bell length (as % of a 15° cone or as a direct length), wall angles,
/// presets and a live readout with plausibility hints.
struct RocketBellLengthEditor: View {
    @Binding var settings: RocketEngineSettings
    let performance: RocketPerformanceResult?

    private var percentBinding: Binding<Double> {
        Binding(
            get: { (settings.bellLengthFraction * 1000).rounded() / 10 },
            set: { settings.bellLengthFraction = $0 / 100 }
        )
    }

    var body: some View {
        let contour = RocketNozzleContourBuilder.build(settings: settings, performance: performance, kind: .parabolicBell)
        let overrideActive = settings.nozzleLengthOverrideMillimetres > 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Picker("Preset", selection: Binding(
                    get: { RocketBellPreset.allCases.first { abs($0.fraction - settings.bellLengthFraction) < 1e-6 && !overrideActive } },
                    set: { preset in
                        guard let preset else { return }
                        settings.bellLengthFraction = preset.fraction
                        settings.nozzleLengthOverrideMillimetres = 0
                        settings.bellAnglesAutomatic = true
                    }
                )) {
                    Text("Custom").tag(RocketBellPreset?.none)
                    ForEach(RocketBellPreset.allCases) { Text($0.title).tag(RocketBellPreset?.some($0)) }
                }
                .frame(maxWidth: 260)
                LabeledContent {
                    TextField("Length %", value: percentBinding, format: .number)
                        .frame(width: 70)
                        .disabled(overrideActive)
                } label: {
                    FieldInfoLabel(
                        title: L("Bell length [%]"),
                        info: L("Throat → exit length of the bell relative to a 15° half-angle cone with the same ε. 80 % is the classic Rao bell (RS-25, most engines); 60–100 % is the useful range. Shorter bells lose thrust through divergence, longer ones add mass.")
                    )
                }
            }
            HStack(spacing: 14) {
                LabeledContent {
                    TextField("Length mm", value: $settings.nozzleLengthOverrideMillimetres, format: .number)
                        .frame(width: 90)
                } label: {
                    FieldInfoLabel(
                        title: L("Fixed length [mm]"),
                        info: L("Optional throat → exit length of the bell. 0 = use the percentage. Useful to match a known engine or an installation envelope.")
                    )
                }
                Toggle("Automatic Rao angles", isOn: $settings.bellAnglesAutomatic)
                    .fieldInfo(L("Inflection and exit angle from approximate Rao charts for the current ε and length (accuracy a few degrees)."))
            }
            if !settings.bellAnglesAutomatic {
                HStack(spacing: 14) {
                    LabeledContent("Inflection angle θn [°]") {
                        TextField("Start", value: $settings.bellStartAngleDegrees, format: .number)
                            .frame(width: 70)
                    }
                    LabeledContent("Exit angle θe [°]") {
                        TextField("Exit", value: $settings.bellExitAngleDegrees, format: .number)
                            .frame(width: 70)
                    }
                }
            }
            Text(String(
                format: L("Bell %.1f mm (throat → exit) = %.0f %% of the 15° cone (%.1f mm) · L/De %.2f · θn %.1f° · θe %.1f°"),
                contour.divergentLengthMillimetres,
                contour.lengthFractionOfCone * 100,
                contour.referenceConeLengthMillimetres,
                contour.divergentLengthMillimetres / max(1e-9, 2 * contour.exitRadiusMillimetres),
                contour.inflectionAngleDegrees,
                contour.exitAngleDegrees
            ))
            .font(.caption.monospacedDigit())
            .fixedSize(horizontal: false, vertical: true)
            ForEach(contour.hints, id: \.self) { hint in
                Label(hint, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("The chamber and convergent section ahead of the throat are drawn only roughly and are not part of the nozzle length.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
