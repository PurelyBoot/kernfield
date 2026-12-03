import Foundation

struct ThermalValidationCheck: Identifiable, Equatable, Sendable {
    enum State: Sendable { case pass, warning, fail }
    var id: String
    var title: String
    var detail: String
    var state: State
}

enum ThermalValidation {
    static func checks(_ settings: ThermalAnalysisSettings) -> [ThermalValidationCheck] {
        if settings.mode.isField { return fieldChecks(settings) }
        let bodyIDs = Set(settings.bodies.map(\.id))
        let invalidSurface = settings.surfaceConditions.contains { !bodyIDs.contains($0.bodyID) || !$0.region.area.isFinite || $0.areaSquareMetres <= 0 }
        let fixedByBody = Dictionary(grouping: settings.surfaceConditions.filter { $0.kind == .fixedTemperature }, by: \.bodyID)
        let conflictingFixed = fixedByBody.values.contains { values in Set(values.map { Int(($0.fixedTemperatureCelsius * 1e9).rounded()) }).count > 1 }
        let anchored = settings.bodies.contains { $0.fixedTemperatureCelsius != nil || $0.ambientConductanceWK > 0 }
            || settings.surfaceConditions.contains { $0.kind == .convection || $0.kind == .fixedTemperature }
        return [
            ThermalValidationCheck(id: "bodies", title: L("Thermal bodies"), detail: settings.bodies.isEmpty ? L("Add at least one thermal body.") : L("\(settings.bodies.count) bodies with lumped thermal capacity."), state: settings.bodies.isEmpty ? .fail : .pass),
            ThermalValidationCheck(id: "surfaces", title: L("Surface conditions"), detail: invalidSurface ? L("A surface has no valid body binding or positive reconstructed area.") : L("\(settings.surfaceConditions.count) reconstructed surface conditions."), state: invalidSurface ? .fail : .pass),
            ThermalValidationCheck(id: "constraints", title: L("Temperature constraints"), detail: conflictingFixed ? L("A body has conflicting prescribed temperatures.") : L("No conflicting prescribed surface temperatures."), state: conflictingFixed ? .fail : .pass),
            ThermalValidationCheck(id: "anchoring", title: L("Heat sink / reference"), detail: anchored ? L("At least one ambient, convection or fixed-temperature reference is defined.") : L("The network is thermally floating; steady state cannot be solved."), state: anchored ? .pass : .fail),
            ThermalValidationCheck(id: "model", title: L("Model scope"), detail: L("Current model is lumped (one temperature per body); local gradients require thermal FEM."), state: .warning)
        ]
    }

    /// Checks for the CalculiX temperature field.
    static func fieldChecks(_ settings: ThermalAnalysisSettings) -> [ThermalValidationCheck] {
        let conditions = settings.surfaceConditions.filter { $0.kind != .clamped }
        let hasInput = !conditions.isEmpty || settings.field.volumetricHeatWattsPerCubicMetre != 0
        let anchored = conditions.contains { $0.kind == .fixedTemperature || $0.kind == .convection }
        let transient = settings.mode == .transientField
        let timeOK = !transient || (settings.durationSeconds > 0 && settings.timeStepSeconds > 0 && settings.timeStepSeconds <= settings.durationSeconds)
        let clampOK = !settings.field.computeThermalStress || settings.surfaceConditions.contains { $0.kind == .clamped }
        return [
            ThermalValidationCheck(id: "material", title: L("Material"), detail: settings.field.materialID == nil ? L("Select a material with thermal conductivity.") : L("Material selected; k, c and α come from Materials."), state: settings.field.materialID == nil ? .fail : .pass),
            ThermalValidationCheck(id: "inputs", title: L("Heat input and boundaries"), detail: hasInput ? L("\(conditions.count) surface conditions, source \(settings.field.volumetricHeatWattsPerCubicMetre.formatted()) W/m³.") : L("Add at least one surface condition or a volumetric heat source."), state: hasInput ? .pass : .fail),
            ThermalValidationCheck(id: "anchoring", title: L("Temperature reference"), detail: anchored ? L("A fixed temperature or convection sets the temperature level.") : (transient ? L("No fixed temperature or convection: the part only heats up or cools from its start temperature.") : L("A steady field needs a fixed temperature or convection somewhere.")), state: anchored ? .pass : (transient ? .warning : .fail)),
            ThermalValidationCheck(id: "time", title: L("Time stepping"), detail: transient ? (timeOK ? String(format: L("%.0f steps of %.3g s."), (settings.durationSeconds / max(settings.timeStepSeconds, 1e-12)).rounded(.up), settings.timeStepSeconds) : L("Use a positive duration and a time step no longer than the duration.")) : L("Steady state."), state: timeOK ? .pass : .fail),
            ThermalValidationCheck(id: "stress", title: L("Thermal stress"), detail: settings.field.computeThermalStress ? (clampOK ? L("Coupled run with clamped surfaces.") : L("Pick at least one clamped surface for the thermal stress.")) : L("Temperature only."), state: clampOK ? .pass : .fail),
            ThermalValidationCheck(id: "model", title: L("Model scope"), detail: L("Conduction in the solid on the voxel mesh; fluid flow and radiation are not modelled. Curved faces are stair-stepped."), state: .warning)
        ]
    }
}
