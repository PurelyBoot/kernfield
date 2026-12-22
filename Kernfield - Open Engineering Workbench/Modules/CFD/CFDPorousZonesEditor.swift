//
//  CFDPorousZonesEditor.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Radiators, filters and screens as porous boxes in the external flow.
struct CFDPorousZonesEditor: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("A box that lets air through against a resistance. Leave the space free in the geometry; Kernfield does not need the fins. The results show the air flow and the heat the core can reject.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach($model.cfdSettings.porousZones) { $zone in
                editor($zone)
                Divider()
            }
            Button("Add radiator or filter", systemImage: "square.grid.3x3.square") {
                var zone = CFDPorousZone()
                zone.name = L("Radiator \(model.cfdSettings.porousZones.count + 1)")
                if let box = model.geometryBoundingBox {
                    // Start in the middle of the part with a tenth of its size.
                    zone.minX = (box.minX + box.maxX) / 2 - (box.maxX - box.minX) / 20
                    zone.maxX = (box.minX + box.maxX) / 2 + (box.maxX - box.minX) / 20
                    zone.minY = (box.minY + box.maxY) / 2 - (box.maxY - box.minY) / 20
                    zone.maxY = (box.minY + box.maxY) / 2 + (box.maxY - box.minY) / 20
                    zone.minZ = (box.minZ + box.maxZ) / 2 - (box.maxZ - box.minZ) / 20
                    zone.maxZ = (box.minZ + box.maxZ) / 2 + (box.maxZ - box.minZ) / 20
                }
                model.cfdSettings.porousZones.append(zone)
            }
            .accessibilityIdentifier("cfd.porous.add")
        }
    }

    @ViewBuilder
    private func editor(_ zone: Binding<CFDPorousZone>) -> some View {
        let value = zone.wrappedValue
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name", text: zone.name).textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                Picker("Air passes along", selection: zone.throughAxis) {
                    ForEach(CFDFlowDirection.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 200)
                Spacer()
                Button(role: .destructive) {
                    model.cfdSettings.porousZones.removeAll { $0.id == value.id }
                } label: { Image(systemName: "minus.circle").accessibilityLabel(L("Remove \(value.name)")) }
                    .buttonStyle(.borderless)
            }
            HStack(spacing: 12) {
                number(L("X from [mm]"), zone.minX); number(L("X to [mm]"), zone.maxX)
                number(L("Y from [mm]"), zone.minY); number(L("Y to [mm]"), zone.maxY)
                number(L("Z from [mm]"), zone.minZ); number(L("Z to [mm]"), zone.maxZ)
            }
            HStack(spacing: 12) {
                number(L("Pressure drop [Pa]"), zone.pressureDropPa)
                number(L("at face velocity [m/s]"), zone.referenceVelocity)
                number(L("Linear share (0–1)"), zone.linearShare)
                Toggle("Fins block cross flow", isOn: zone.blocksCrossFlow)
            }
            HStack(spacing: 12) {
                number(L("Effectiveness ε (0–1)"), zone.effectiveness)
                number(L("Coolant [°C]"), zone.coolantTemperatureCelsius)
                if value.validationMessage == nil {
                    Text(String(format: L("Core %.0f mm thick · face %.4f m²"), value.thicknessMetres * 1000, value.faceAreaSquareMetres))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            if let message = value.validationMessage {
                Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...3))).labelsHidden().frame(width: 78)
        }
    }
}

/// y⁺ per wall and the air through porous cores, below the forces.
struct CFDWallAndZoneResultsView: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        let turbulence = CFDTurbulenceModel(rawValue: model.cfdSettings.turbulenceModel) ?? .kOmegaSST
        VStack(alignment: .leading, spacing: 8) {
            if !model.cfdWallResolution.isEmpty {
                Text("Wall resolution y⁺").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow { Text("Wall"); Text("Mean"); Text("Min"); Text("Max") }
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(model.cfdWallResolution) { wall in
                        GridRow {
                            Label(wall.patch, systemImage: wall.isSuitable(for: turbulence) ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(wall.isSuitable(for: turbulence) ? .green : .orange)
                            Text(String(format: "%.1f", wall.average))
                            Text(String(format: "%.2f", wall.minimum))
                            Text(String(format: "%.0f", wall.maximum))
                        }
                        .monospacedDigit()
                    }
                }
                if let body = model.cfdWallResolution.first(where: { $0.patch.hasPrefix("vehicle") }) {
                    Text(body.advice(for: turbulence)).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(model.cfdPorousResults) { core in
                LabeledContent(core.name) {
                    Text(String(format: L("%.2f m/s · %.3f m³/s · up to %.2f kW"), core.velocity, core.volumeFlow, core.heatRejection / 1000)).monospacedDigit()
                }
                .help(L("Mean velocity through the core, air flow and heat ε·ṁ·cp·(T coolant − T air). Heating of the air in the core is not simulated."))
            }
        }
    }
}
