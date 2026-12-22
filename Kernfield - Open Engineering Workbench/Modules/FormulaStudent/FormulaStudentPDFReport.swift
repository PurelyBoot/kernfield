import AppKit
import CoreGraphics
import Foundation

enum FormulaStudentPDFReport {
    private static let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    private static let ink = NSColor(calibratedWhite: 0.13, alpha: 1)
    private static let muted = NSColor(calibratedWhite: 0.42, alpha: 1)
    private static let green = NSColor(calibratedRed: 0.12, green: 0.58, blue: 0.30, alpha: 1)
    private static let orange = NSColor(calibratedRed: 0.90, green: 0.43, blue: 0.09, alpha: 1)
    private static let blue = NSColor(calibratedRed: 0.12, green: 0.38, blue: 0.78, alpha: 1)
    private static let purple = NSColor(calibratedRed: 0.52, green: 0.28, blue: 0.72, alpha: 1)
    private static let cyan = NSColor(calibratedRed: 0.08, green: 0.62, blue: 0.70, alpha: 1)
    private static let pink = NSColor(calibratedRed: 0.82, green: 0.28, blue: 0.54, alpha: 1)
    private static let yellow = NSColor(calibratedRed: 0.80, green: 0.62, blue: 0.08, alpha: 1)

    enum ExportError: LocalizedError {
        case cannotCreatePDF
        var errorDescription: String? { L("The PDF file could not be created.") }
    }

    static func write(
        to url: URL,
        settings s: FormulaStudentSettings,
        result: FormulaStudentSimulationResult,
        sweepSettings: FormulaStudentSettings?,
        sweep: [FormulaStudentOptimizationPoint],
        slipRatioSweep: [FormulaStudentSlipRatioPoint] = []
    ) throws {
        var mediaBox = page
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ExportError.cannotCreatePDF
        }
        drawSettingsPage(context, settings: s, result: result)
        drawTimePage(context, result: result)
        var nextPage = 3
        if result.event == .endurance {
            drawEnduranceLapTimePage(context, result: result, pageNumber: nextPage)
            nextPage += 1
        }
        let fastest = sweep.filter { $0.elapsedSeconds.isFinite && $0.elapsedSeconds > 0 }
            .min(by: { $0.elapsedSeconds < $1.elapsedSeconds })
        drawTrackPage(context, settings: sweepSettings ?? s, result: fastest?.result ?? result, pageNumber: nextPage)
        nextPage += 1
        drawTorqueLibraryPage(context, settings: s, pageNumber: nextPage)
        nextPage += 1
        drawTorqueCurvePointPages(context, settings: s, firstPageNumber: nextPage)
        var pageNumber = nextPage + torqueCurvePageCount(s)
        if !sweep.isEmpty {
            drawSweepPage(context, settings: sweepSettings ?? s, points: sweep, pageNumberBase: pageNumber)
            pageNumber += 1 + max(0, (sweep.count - 16 + 47) / 48)
        }
        if !slipRatioSweep.isEmpty {
            drawSlipRatioPage(context, points: slipRatioSweep, event: s.event, pageNumber: pageNumber)
            pageNumber += 1
        }
        context.closePDF()
    }

    /// Report comparing one parameter sweep across Acceleration, Skidpad, Autocross and Endurance.
    static func writeMultiEvent(
        to url: URL,
        settings s: FormulaStudentSettings,
        multi: FormulaStudentMultiEventOptimization
    ) throws {
        var mediaBox = page
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ExportError.cannotCreatePDF
        }
        drawMultiEventSummaryPage(context, settings: s, multi: multi)
        drawMultiEventSettingsPage(context, settings: s, pageNumber: 2)
        drawTorqueLibraryPage(context, settings: s, pageNumber: 3)
        drawTorqueCurvePointPages(context, settings: s, firstPageNumber: 4)
        var pageNumber = 4 + torqueCurvePageCount(s)
        for sweep in multi.sweeps where !sweep.points.isEmpty {
            var eventSettings = s
            eventSettings.event = sweep.event
            eventSettings.optimizationParameter = multi.parameter
            drawSweepPage(context, settings: eventSettings, points: sweep.points, pageNumberBase: pageNumber)
            pageNumber += 1 + max(0, (sweep.points.count - 16 + 47) / 48)
            if let best = sweep.best {
                drawTrackPage(context, settings: eventSettings, result: best.result, pageNumber: pageNumber)
                pageNumber += 1
                if sweep.event == .endurance {
                    drawEnduranceLapTimePage(context, result: best.result, pageNumber: pageNumber)
                    pageNumber += 1
                }
            }
        }
        context.closePDF()
    }

    private static func drawMultiEventSummaryPage(
        _ context: CGContext,
        settings s: FormulaStudentSettings,
        multi: FormulaStudentMultiEventOptimization
    ) {
        begin(
            context,
            title: L("All-events parameter study"),
            subtitle: L("\(multi.parameter.title) · \(multi.sweeps.count) events · VCU controls \(s.vcuControlsEnabled ? "ON" : "OFF") · \(s.optimizationSamples) samples each")
        )
        text(L("Absolute optima by event"), x: 38, y: 735, size: 12, bold: true)
        text(L("Event"), x: 38, y: 712, size: 9, bold: true, color: muted)
        text(L("Optimum [\(multi.parameter.unit)]"), x: 160, y: 712, size: 9, bold: true, color: muted)
        text(L("Time [s]"), x: 310, y: 712, size: 9, bold: true, color: muted)
        text(L("Note"), x: 400, y: 712, size: 9, bold: true, color: muted)

        var y: CGFloat = 692
        let palette: [FormulaStudentEvent: NSColor] = [
            .acceleration: green,
            .skidpad: orange,
            .autocross: blue,
            .endurance: NSColor(calibratedRed: 0.55, green: 0.28, blue: 0.78, alpha: 1)
        ]
        for sweep in multi.sweeps {
            let color = palette[sweep.event] ?? ink
            text(sweep.event.shortTitle, x: 38, y: y, size: 11, bold: true, color: color)
            if let best = sweep.best {
                text(String(format: "%.4f", best.parameterValue), x: 160, y: y, size: 11)
                text(String(format: "%.4f", best.elapsedSeconds), x: 310, y: y, size: 11)
                let note = (sweep.event == .skidpad && multi.parameter == .allowedDriveSlipPercent)
                    ? L("Slip unused in skidpad model") : ""
                text(note, x: 400, y: y, size: 9, color: muted)
            } else {
                text("—", x: 160, y: y, size: 11, color: muted)
                text(L("No solution"), x: 310, y: y, size: 11, color: muted)
            }
            y -= 22
        }

        let values = multi.sweeps.compactMap(\.best?.parameterValue)
        if let lo = values.min(), let hi = values.max() {
            text(
                String(format: L("Optima span: %.4f %@ (%.4f … %.4f). No single value is guaranteed best for every discipline."), hi - lo, multi.parameter.unit, lo, hi),
                x: 38,
                y: y - 8,
                size: 10,
                color: muted
            )
        }

        // Relative overlay plot
        text(L("Relative time (1.0 = each event’s own best)"), x: 38, y: 560, size: 12, bold: true)
        let allRelative: [(event: FormulaStudentEvent, points: [(Double, Double)], bestX: Double?)] = multi.sweeps.compactMap { sweep in
            let valid = sweep.points.filter { $0.elapsedSeconds.isFinite && $0.elapsedSeconds > 0 }
            guard let bestT = valid.map(\.elapsedSeconds).min(), bestT > 0 else { return nil }
            return (
                sweep.event,
                valid.map { ($0.parameterValue, $0.elapsedSeconds / bestT) },
                sweep.best?.parameterValue
            )
        }
        let plot = CGRect(x: 72, y: 120, width: 470, height: 400)
        if !allRelative.isEmpty {
            let xs = allRelative.flatMap { $0.points.map(\.0) }
            let ys = allRelative.flatMap { $0.points.map(\.1) }
            let xMin = xs.min() ?? 0
            let xMax = xs.max() ?? 1
            var yMin = ys.min() ?? 0.95
            var yMax = ys.max() ?? 1.05
            if yMax - yMin < 1e-9 {
                yMin -= 0.02
                yMax += 0.02
            }
            let dx = max(xMax - xMin, 1e-12)
            let dy = max(yMax - yMin, 1e-12)
            grid(context, rect: plot)
            for tick in 0...4 {
                let fraction = Double(tick) / 4
                text(String(format: "%.3f", yMin + dy * fraction), x: 30, y: plot.minY + plot.height * fraction - 3, size: 8, color: muted)
                text(String(format: "%.3f", xMin + dx * fraction), x: plot.minX + plot.width * fraction - 15, y: plot.minY - 16, size: 8, color: muted)
            }
            text("\(multi.parameter.title) [\(multi.parameter.unit)]", x: 72, y: 88, size: 9)
            text(L("t / t_best [-]"), x: 28, y: 530, size: 9)
            if yMin <= 1, yMax >= 1 {
                let y1 = plot.minY + (1 - yMin) / dy * plot.height
                context.setStrokeColor(NSColor(calibratedWhite: 0.65, alpha: 1).cgColor)
                context.setLineWidth(0.8)
                context.setLineDash(phase: 0, lengths: [4, 3])
                context.move(to: CGPoint(x: plot.minX, y: y1))
                context.addLine(to: CGPoint(x: plot.maxX, y: y1))
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
            }
            for item in allRelative {
                let color = (palette[item.event] ?? ink).cgColor
                context.setStrokeColor(color)
                context.setLineWidth(1.7)
                for (index, point) in item.points.enumerated() {
                    let p = CGPoint(
                        x: plot.minX + (point.0 - xMin) / dx * plot.width,
                        y: plot.minY + (point.1 - yMin) / dy * plot.height
                    )
                    if index == 0 { context.move(to: p) } else { context.addLine(to: p) }
                }
                context.strokePath()
                if let bestX = item.bestX {
                    let x = plot.minX + (bestX - xMin) / dx * plot.width
                    context.setStrokeColor(color)
                    context.setLineWidth(0.7)
                    context.setLineDash(phase: 0, lengths: [2, 2])
                    context.move(to: CGPoint(x: x, y: plot.minY))
                    context.addLine(to: CGPoint(x: x, y: plot.maxY))
                    context.strokePath()
                    context.setLineDash(phase: 0, lengths: [])
                }
            }
            var legendX: CGFloat = 72
            for item in allRelative {
                let color = palette[item.event] ?? ink
                context.setFillColor(color.cgColor)
                context.fillEllipse(in: CGRect(x: legendX, y: 98, width: 7, height: 7))
                text(item.event.shortTitle, x: legendX + 12, y: 96, size: 9, color: color)
                legendX += 90
            }
        } else {
            text(L("No feasible samples to plot."), x: 72, y: 300, size: 11, color: muted)
        }

        text(
            L("Following pages: absolute time sweeps per event. Peak slip is raised with allowed slip when that parameter is swept."),
            x: 38,
            y: 55,
            size: 8,
            color: muted
        )
        end(context, pageNumber: 1)
    }

    private static func aeroText(_ s: FormulaStudentSettings) -> String {
        s.aeroTable == nil ? L("constant") : L("CFD aero map, values at 16 m/s")
    }

    private static func drawMultiEventSettingsPage(_ context: CGContext, settings s: FormulaStudentSettings, pageNumber: Int) {
        begin(context, title: L("Configured vehicle and simulation parameters"), subtitle: L("All saved inputs used for the event studies · \(Date().formatted(date: .abbreviated, time: .shortened))"))
        let values: [(String, String)] = [
            (L("Event"), s.event.title), (L("Drive"), s.drive.title), (L("Mass incl. driver"), fmt(s.massKg, "kg")),
            (L("CdA"), fmt(s.cdA, "m²")), (L("ClA"), fmt(s.clA, "m²")), (L("Front aero balance"), fmt(s.frontAeroBalance * 100, "%")),
            (L("Aero over speed"), aeroText(s)),
            (L("Battery capacity"), fmt(s.batteryCapacityKWh, "kWh")), (L("Battery power limit"), fmt(s.maxBatteryPowerKW, "kW")), (L("Maximum regen"), fmt(s.maxRegenPowerKW, "kW")),
            (L("Endurance battery limit"), fmt(s.enduranceBatteryPowerLimitKW, "kW")),
            (L("Endurance maximum regen"), fmt(s.enduranceMaxRegenPowerKW, "kW")),
            (L("Endurance starting SOC / battery temperature"), String(format: "%.1f%% / %.1f°C", s.enduranceStartingSOCPercent, s.startingBatteryTemperatureC)),
            (L("SOC regen ramp"), L("0 kW at 100 % SOC → full ceiling at ≤80 % SOC")),
            (L("Battery derate start / limit"), String(format: "%.1f / %.1f°C", s.enduranceBatteryTemperatureDerateStartC, s.enduranceBatteryTemperatureLimitC)),
            (L("AutoX motor start / derate / limit"), String(format: "%.1f / %.1f / %.1f°C", s.startingMotorTemperatureC, s.autocrossMotorDerateStartC, s.autocrossMotorTemperatureLimitC)),
            (L("Wheelbase"), fmt(s.wheelbaseMetres, "m")), (L("Track width"), fmt(s.trackWidthMetres, "m")), (L("Wheel diameter"), fmt(s.wheelDiameterInches, "in")),
            (L("Wheel polar inertia front / rear"), String(format: L("%.4f / %.4f kg·m² per wheel"), s.frontWheelInertiaKgM2, s.rearWheelInertiaKgM2)),
            (L("Front/rear tire width"), String(format: "%.2f / %.2f in", s.frontTireWidthInches, s.rearTireWidthInches)),
            (L("Final drive ratio"), fmt(s.gearRatio, ":1")), (L("Motor maximum speed"), fmt(s.motorMaxRPM, "rpm")), (L("Drivetrain efficiency"), fmt(s.drivetrainEfficiency, "")),
            (L("Tire friction μ"), fmt(s.tireFriction, "")), (L("VCU controls"), s.vcuControlsEnabled ? "ON" : "OFF"),
            (L("Controller variant"), s.vcuControlsEnabled ? s.controllerVariant.title : L("n/a · controls off")),
            (L("Drive slip target / peak"), s.vcuControlsEnabled ? String(format: "%.2f / %.2f %%", s.allowedDriveSlipPercent, s.peakDriveSlipPercent) : L("n/a · open loop")),
            (L("Static front weight"), fmt(s.frontWeightDistribution * 100, "%")), (L("CoG height"), fmt(s.cgHeightMetres, "m")), (L("Unsprung mass / corner"), fmt(s.unsprungMassPerCornerKg, "kg")),
            (L("Brake balance front"), fmt(s.brakeBalanceFront * 100, "%")), (L("Mechanical brakes"), s.mechanicalBrakesEnabled ? L("enabled") : L("disabled")),
            (L("AutoX mechanical brakes"), s.autocrossMechanicalBrakesEnabled ? L("enabled") : L("disabled · regen-only assumption")),
            (L("Brake/regen blending"), s.blendMechanicalWithRegen ? L("enabled") : L("disabled")),
            (L("Mechanical brake ceiling"), fmt(s.mechanicalBrakeMaxDecelerationG, "g")),
            (L("Front/rear brake pistons"), L("\(s.frontBrakePistonCount) / \(s.rearBrakePistonCount) per caliper")),
            (L("Front/rear disc diameter"), String(format: "%.0f / %.0f mm", s.frontBrakeDiscDiameterMillimetres, s.rearBrakeDiscDiameterMillimetres)),
            (L("Suspension estimate"), s.suspensionEnabled ? L("enabled") : L("disabled")),
            (L("Front/rear spring rates"), String(format: "%.1f / %.1f N/mm", s.frontSpringRateNPerMM, s.rearSpringRateNPerMM)),
            (L("Track"), s.useCustomTrack ? L("Imported GPS") : s.builtInTrack.title), (L("Imported GPS samples"), "\(s.customTrack.count)"),
            (L("Track annotations"), s.showTrackAnnotations ? L("shown") : L("hidden")),
            (L("Single parameter study"), L("\(s.optimizationParameter.title): \(s.optimizationStart) … \(s.optimizationEnd) · \(s.optimizationSamples) samples")),
            (L("Ratio sweep"), String(format: L("%.2f … %.2f · %d samples"), s.ratioSweepStart, s.ratioSweepEnd, s.ratioSweepSamples)),
            (L("Slip sweep"), String(format: L("%.2f … %.2f %% · %d samples"), s.slipSweepStartPercent, s.slipSweepEndPercent, s.slipSweepSamples)),
            ("Motor torque maps", "\(s.torqueCurves.count) saved · active: \(s.torqueCurves.first(where: { $0.id == s.selectedTorqueCurveID })?.name ?? "current map")"),
            (L("Motor load collectives"), s.motorLoadCollectives.map { "\($0.motor.uppercased()) \($0.totalValidSamples)" }.joined(separator: " · "))
        ]
        let rowsPerColumn = (values.count + 1) / 2
        for (index, item) in values.enumerated() {
            let column = index / rowsPerColumn, row = index % rowsPerColumn
            let x: CGFloat = column == 0 ? 40 : 310
            let y = CGFloat(730 - row * 34)
            text(item.0, x: x, y: y, size: 8, color: muted)
            text(item.1, x: x, y: y - 13, size: 9)
        }
        text(L("Motor torque curves and every configured rpm/Nm point are listed on the following page."), x: 40, y: 70, size: 8, color: muted)
        end(context, pageNumber: pageNumber)
    }

    private static func begin(_ context: CGContext, title: String, subtitle: String) {
        context.beginPDFPage(nil)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(page)
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        text(title, x: 38, y: 790, size: 20, bold: true)
        text(subtitle, x: 38, y: 771, size: 9, color: muted)
        context.setStrokeColor(NSColor(calibratedWhite: 0.80, alpha: 1).cgColor)
        context.setLineWidth(0.8)
        context.move(to: CGPoint(x: 38, y: 760))
        context.addLine(to: CGPoint(x: 557, y: 760))
        context.strokePath()
    }

    private static func end(_ context: CGContext, pageNumber: Int) {
        text(L("Kernfield · Formula Student point-mass estimate"), x: 38, y: 25, size: 8, color: muted)
        text("\(pageNumber)", x: 548, y: 25, size: 8, color: muted)
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
    }

    private static func text(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat = 10, bold: Bool = false, color: NSColor = ink) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size),
            .foregroundColor: color
        ]
        (value as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
    }

    private static func drawSettingsPage(_ context: CGContext, settings s: FormulaStudentSettings, result: FormulaStudentSimulationResult) {
        begin(context, title: L("Formula Student · simulation report"), subtitle: L("Event: \(s.event.title) · generated \(Date().formatted(date: .abbreviated, time: .shortened))"))
        text(L("Result"), x: 38, y: 733, size: 13, bold: true)
        text(String(format: L("Time %.5f s   Peak speed %.2f m/s   Energy %.4f kWh   VCU %@"), result.elapsedSeconds, result.peakSpeedMetresPerSecond, result.energyUsedKWh, s.vcuControlsEnabled ? "ON" : "OFF"), x: 38, y: 712, size: 11)
        text(L("Vehicle and solver inputs"), x: 38, y: 682, size: 13, bold: true)

        let values: [(String, String)] = [
            (L("Mass incl. driver"), fmt(s.massKg, "kg")),
            (L("Drive"), s.drive.title),
            (L("CdA"), fmt(s.cdA, "m²")),
            (L("ClA (positive downforce)"), fmt(s.clA, "m²")),
            (L("Front aero balance"), fmt(s.frontAeroBalance * 100, "%")),
            (L("Aero over speed"), aeroText(s)),
            (L("Tire friction mu"), fmt(s.tireFriction, "")),
            (L("Battery capacity"), fmt(s.batteryCapacityKWh, "kWh")),
            (L("Battery power limit"), fmt(s.maxBatteryPowerKW, "kW")),
            (L("Maximum regen"), fmt(s.maxRegenPowerKW, "kW")),
            (L("Endurance battery limit"), fmt(s.enduranceBatteryPowerLimitKW, "kW")),
            (L("Endurance maximum regen"), fmt(s.enduranceMaxRegenPowerKW, "kW")),
            (L("Endurance start SOC / battery temperature"), String(format: "%.1f%% / %.1f°C", s.enduranceStartingSOCPercent, s.startingBatteryTemperatureC)),
            (L("SOC regen ramp"), L("0 kW at 100 % SOC → full ceiling at ≤80 % SOC")),
            (L("Battery derate start / limit"), String(format: "%.1f / %.1f°C", s.enduranceBatteryTemperatureDerateStartC, s.enduranceBatteryTemperatureLimitC)),
            (L("AutoX motor start / derate / limit"), String(format: "%.1f / %.1f / %.1f°C", s.startingMotorTemperatureC, s.autocrossMotorDerateStartC, s.autocrossMotorTemperatureLimitC)),
            (L("Motor max speed"), fmt(s.motorMaxRPM, "rpm")),
            (L("Gear ratio"), fmt(s.gearRatio, ":1")),
            (L("VCU controls (TV / TC / power)"), s.vcuControlsEnabled ? "ON" : "OFF"),
            (L("Controller variant"), s.vcuControlsEnabled ? s.controllerVariant.title : L("n/a · controls off")),
            (L("Drive-slip target / peak"), s.vcuControlsEnabled
                ? String(format: "%.1f %% / %.1f %%", s.allowedDriveSlipPercent, s.peakDriveSlipPercent)
                : L("n/a (open-loop)")),
            (L("Drivetrain efficiency"), fmt(s.drivetrainEfficiency, "")),
            (L("Wheel diameter"), fmt(s.wheelDiameterInches, "in")),
            (L("Wheel polar inertia front / rear"), String(format: L("%.4f / %.4f kg·m² per wheel"), s.frontWheelInertiaKgM2, s.rearWheelInertiaKgM2)),
            (L("Front / rear tire width"), String(format: "%.2f / %.2f in", s.frontTireWidthInches, s.rearTireWidthInches)),
            (L("Wheelbase"), fmt(s.wheelbaseMetres, "m")),
            (L("Track width"), fmt(s.trackWidthMetres, "m")),
            (L("Front static weight"), fmt(s.frontWeightDistribution * 100, "%")),
            (L("CoG height"), fmt(s.cgHeightMetres, "m")),
            (L("Unsprung mass / corner"), fmt(s.unsprungMassPerCornerKg, "kg")),
            (L("Mechanical brake balance"), fmt(s.brakeBalanceFront * 100, L("% front"))),
            (L("Mechanical brakes"), s.mechanicalBrakesEnabled ? L("enabled") : L("disabled")),
            (L("AutoX mechanical brakes"), s.autocrossMechanicalBrakesEnabled ? L("enabled") : L("disabled · regen-only assumption")),
            (L("Brake / regen blending"), s.blendMechanicalWithRegen ? L("enabled") : L("disabled")),
            (L("Mechanical brake ceiling"), fmt(s.mechanicalBrakeMaxDecelerationG, "g")),
            (L("Front / rear pistons"), L("\(s.frontBrakePistonCount) / \(s.rearBrakePistonCount) per caliper")),
            (L("Front / rear disc"), String(format: "%.0f / %.0f mm", s.frontBrakeDiscDiameterMillimetres, s.rearBrakeDiscDiameterMillimetres)),
            (L("Suspension estimate"), s.suspensionEnabled ? L("enabled") : L("disabled")),
            (L("Front / rear spring"), String(format: "%.1f / %.1f N/mm", s.frontSpringRateNPerMM, s.rearSpringRateNPerMM)),
            (L("Track"), s.useCustomTrack ? L("imported GPS") : s.builtInTrack.title),
            (L("GPS samples"), "\(s.customTrack.count)"),
            (L("Optimization parameter"), s.optimizationParameter.title),
            (L("Sweep range"), String(format: L("%.3f to %.3f (%d samples)"), s.optimizationStart, s.optimizationEnd, s.optimizationSamples))
        ]
        let rowsPerColumn = 15
        for (index, pair) in values.enumerated() {
            let column = index / rowsPerColumn
            let row = index % rowsPerColumn
            let x = CGFloat(column == 0 ? 38 : 305)
            let y = CGFloat(652 - row * 22)
            text(pair.0, x: x, y: y + 9, size: 8, color: muted)
            text(pair.1, x: x, y: y - 3, size: 9)
        }
        text(L("Motor torque points (rpm : Nm)"), x: 38, y: 300, size: 11, bold: true)
        let torque = s.torqueCurve.sorted { $0.rpm < $1.rpm }
        for (index, point) in torque.enumerated() {
            let column = index / 9
            let row = index % 9
            guard column < 3 else { break }
            text(String(format: "%.0f : %.2f", point.rpm, point.torqueNm), x: CGFloat(38 + column * 175), y: CGFloat(282 - row * 14), size: 8)
        }
        if torque.count > 27 {
            text(L("\(torque.count - 27) further torque points are listed in the appendix."), x: 38, y: 142, size: 8, color: muted)
        }
        text("\(result.notes.joined(separator: " "))", x: 38, y: 70, size: 8, color: muted)
        end(context, pageNumber: 1)
    }

    private static func drawTimePage(_ context: CGContext, result: FormulaStudentSimulationResult) {
        begin(context, title: L("Vehicle response over time"), subtitle: L("\(result.event.title) · curves share time; each uses its own min–max scale"))
        let trace = result.trace
        let plot = CGRect(x: 72, y: 330, width: 470, height: 360)
        grid(context, rect: plot)
        guard let endTime = trace.last?.timeSeconds, endTime > 0 else {
            text(L("No time-series data available."), x: 72, y: 520, size: 11)
            end(context, pageNumber: 2)
            return
        }
        let series: [(String, String, NSColor, [Double])] = [
            (L("Speed"), "m/s", green, trace.map(\.speedMetresPerSecond)),
            (L("Acceleration"), "m/s²", orange, trace.map(\.accelerationMetresPerSecondSquared)),
            (L("Battery power"), "kW", blue, trace.map(\.batteryPowerKW)),
            (L("Motor speed"), "rpm", purple, trace.map(\.motorRPM)),
            (L("Rear wheel speed"), "rpm", cyan, trace.map { ($0.wheelRPMRearLeft + $0.wheelRPMRearRight) * 0.5 }),
            (L("Driven-wheel torque"), "Nm", pink, trace.map(\.wheelTorqueNm)),
            (L("TV yaw moment"), "Nm", yellow, trace.map(\.yawMomentNm))
        ]
        for tick in 0...4 {
            let fraction = Double(tick) / 4
            text("\(tick * 25)%", x: 38, y: plot.minY + plot.height * fraction - 3, size: 8, color: muted)
            text(String(format: "%.2f", endTime * fraction), x: plot.minX + plot.width * fraction - 12, y: plot.minY - 18, size: 8, color: muted)
        }
        text(L("Time [s]"), x: 290, y: plot.minY - 35, size: 9, color: muted)
        for (index, item) in series.enumerated() {
            let low = item.3.min() ?? 0
            let high = item.3.max() ?? 0
            let span = high - low
            context.setStrokeColor(item.2.cgColor)
            context.setLineWidth(2)
            for (sampleIndex, point) in trace.enumerated() {
                let fraction = span > 1e-12 ? (item.3[sampleIndex] - low) / span : 0.5
                let p = CGPoint(x: plot.minX + point.timeSeconds / endTime * plot.width, y: plot.minY + fraction * plot.height)
                if sampleIndex == 0 { context.move(to: p) } else { context.addLine(to: p) }
            }
            context.strokePath()
            context.setFillColor(item.2.cgColor)
            context.fill(CGRect(x: 72, y: CGFloat(257 - index * 31), width: 9, height: 9))
            text(String(format: "%@  %.3f to %.3f %@", item.0, low, high, item.1), x: 89, y: CGFloat(256 - index * 31), size: 10)
        }
        text(L("Each curve is individually normalized. Wheel RPM is kinematic with target slip; TV yaw moment is an allocator estimate, not simulated yaw response."), x: 72, y: 42, size: 8, color: muted)
        if result.event == .endurance {
            text(L("The trace shows one representative lap; the reported time and energy cover 22 laps."), x: 72, y: 28, size: 8, color: muted)
        }
        end(context, pageNumber: 2)
    }

    private static func drawEnduranceLapTimePage(_ context: CGContext, result: FormulaStudentSimulationResult, pageNumber: Int) {
        begin(context, title: L("Endurance lap time by lap"), subtitle: L("22-lap estimate · lap time [s] · current point-mass model"))
        let values = result.lapTimesSeconds.filter { $0.isFinite && $0 > 0 }
        guard values.count > 1, let low = values.min(), let high = values.max() else {
            text(L("No lap-time history available."), x: 72, y: 520, size: 11)
            end(context, pageNumber: pageNumber)
            return
        }
        let padding = max((high - low) * 0.12, 0.02)
        let yMin = max(0, low - padding)
        let yMax = high + padding
        let plot = CGRect(x: 72, y: 300, width: 470, height: 360)
        grid(context, rect: plot)
        for tick in 0...4 {
            let fraction = Double(tick) / 4
            let y = plot.minY + plot.height * fraction
            let value = yMin + (yMax - yMin) * fraction
            text(String(format: "%.3f", value), x: 38, y: y - 3, size: 8, color: muted)
        }
        for lap in [1, 6, 11, 16, values.count] where lap <= values.count {
            let fraction = Double(lap - 1) / Double(values.count - 1)
            text("\(lap)", x: plot.minX + plot.width * fraction - 3, y: plot.minY - 18, size: 8, color: muted)
        }
        context.setStrokeColor(NSColor(calibratedRed: 0.55, green: 0.28, blue: 0.78, alpha: 1).cgColor)
        context.setLineWidth(2)
        for (index, value) in values.enumerated() {
            let xFraction = Double(index) / Double(values.count - 1)
            let yFraction = (value - yMin) / max(yMax - yMin, 1e-9)
            let point = CGPoint(x: plot.minX + plot.width * xFraction, y: plot.minY + plot.height * yFraction)
            if index == 0 { context.move(to: point) } else { context.addLine(to: point) }
        }
        context.strokePath()
        context.setFillColor(NSColor(calibratedRed: 0.55, green: 0.28, blue: 0.78, alpha: 1).cgColor)
        for (index, value) in values.enumerated() {
            let xFraction = Double(index) / Double(values.count - 1)
            let yFraction = (value - yMin) / max(yMax - yMin, 1e-9)
            let point = CGPoint(x: plot.minX + plot.width * xFraction, y: plot.minY + plot.height * yFraction)
            context.fillEllipse(in: CGRect(x: point.x - 2.2, y: point.y - 2.2, width: 4.4, height: 4.4))
        }
        text(L("Lap [#]"), x: 286, y: plot.minY - 36, size: 9, color: muted)
        text(String(format: L("Modelled total: %.3f s · %d laps"), result.elapsedSeconds, values.count), x: 72, y: 235, size: 11, bold: true)
        text(L("The current model holds the speed profile and starting thermal derate fixed across laps, so lap times repeat. Battery-temperature rise is not yet coupled into later-lap power or speed."), x: 72, y: 211, size: 9, color: muted)
        end(context, pageNumber: pageNumber)
    }

    private static func drawTrackPage(_ context: CGContext, settings s: FormulaStudentSettings, result: FormulaStudentSimulationResult, pageNumber: Int = 3) {
        begin(context, title: L("Fastest simulated lap · track map"), subtitle: L("\(result.event.title) · colour = speed · \(String(format: "%.4f s", result.elapsedSeconds))"))
        let plot = CGRect(x: 60, y: 180, width: 475, height: 520)
        grid(context, rect: plot)
        let points = trackPlanPoints(settings: s, result: result)
        guard points.count > 1 else {
            text(L("No plan-view geometry for this event."), x: 72, y: 420, size: 11)
            end(context, pageNumber: pageNumber)
            return
        }
        let xs = points.map(\.0), ys = points.map(\.1)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let dx = max(maxX - minX, 1), dy = max(maxY - minY, 1)
        let scale = min(plot.width / dx, plot.height / dy) * 0.9
        let ox = plot.midX - (minX + maxX) * 0.5 * scale
        let oy = plot.midY - (minY + maxY) * 0.5 * scale
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: ox + x * scale, y: oy + y * scale)
        }
        let speeds = points.map { d -> Double in
            result.trace.min(by: { abs($0.distanceMetres - d.2) < abs($1.distanceMetres - d.2) })?.speedMetresPerSecond ?? 0
        }
        let vmin = speeds.min() ?? 0, vmax = speeds.max() ?? 1
        for i in 1..<points.count {
            let f = (speeds[i] - vmin) / max(vmax - vmin, 1e-9)
            let hue = 0.60 - 0.58 * f
            let color = NSColor(calibratedHue: hue, saturation: 0.86, brightness: 0.92, alpha: 1)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(2.4)
            context.move(to: pt(points[i - 1].0, points[i - 1].1))
            context.addLine(to: pt(points[i].0, points[i].1))
            context.strokePath()
        }
        if !s.useCustomTrack, result.event == .autocross || result.event == .endurance {
            let layout = FormulaStudentPointMassModel.builtInLayout(for: s)
            context.setStrokeColor(orange.cgColor)
            context.setLineWidth(2.5)
            let sf = pt(layout.startFinishXMetres, layout.startFinishYMetres)
            context.move(to: CGPoint(x: sf.x, y: sf.y - 8))
            context.addLine(to: CGPoint(x: sf.x, y: sf.y + 8))
            context.strokePath()
            context.setStrokeColor(NSColor.systemRed.cgColor)
            context.setLineWidth(1.2)
            for cone in layout.cones {
                let p = pt(cone.xMetres, cone.yMetres)
                context.move(to: CGPoint(x: p.x - 3, y: p.y - 3))
                context.addLine(to: CGPoint(x: p.x + 3, y: p.y + 3))
                context.move(to: CGPoint(x: p.x - 3, y: p.y + 3))
                context.addLine(to: CGPoint(x: p.x + 3, y: p.y - 3))
                context.strokePath()
            }
            text(layout.notes, x: 60, y: 145, size: 8, color: muted)
        }
        if result.event == .skidpad {
            let boxes = FormulaStudentPointMassModel.skidpadBoxRectangles()
            context.setStrokeColor(orange.cgColor)
            context.setLineWidth(2)
            for box in [boxes.start, boxes.end] {
                let a = pt(box.minX, box.minY)
                let b = pt(box.maxX, box.minY)
                let c = pt(box.maxX, box.maxY)
                let d = pt(box.minX, box.maxY)
                context.move(to: a); context.addLine(to: b); context.addLine(to: c); context.addLine(to: d); context.closePath()
                context.strokePath()
            }
            let tk = FormulaStudentPointMassModel.skidpadTimekeepingSegment()
            context.setLineWidth(3)
            context.move(to: pt(tk.x1, tk.y1))
            context.addLine(to: pt(tk.x2, tk.y2))
            context.strokePath()
            text(L("Start (south) · Stop (north) · orange = boxes + timekeeping · 2 right CW + 2 left CCW"), x: 60, y: 145, size: 8, color: muted)
        }
        text(String(format: L("Speed range %.1f–%.1f m/s"), vmin, vmax), x: 60, y: 160, size: 10)
        end(context, pageNumber: pageNumber)
    }

    private static func trackPlanPoints(settings s: FormulaStudentSettings, result: FormulaStudentSimulationResult) -> [(Double, Double, Double)] {
        switch result.event {
        case .acceleration:
            return result.trace.map { ($0.distanceMetres, 0, $0.distanceMetres) }
        case .skidpad:
            return FormulaStudentPointMassModel.skidpadPlanPath().map { ($0.x, $0.y, $0.distance) }
        case .autocross, .endurance:
            if s.useCustomTrack, s.customTrack.allSatisfy({ $0.xMetres != nil }) {
                return s.customTrack.compactMap { sample in
                    guard let x = sample.xMetres, let y = sample.yMetres else { return nil }
                    return (x, y, sample.distanceMetres)
                }
            }
            return FormulaStudentPointMassModel.builtInLayout(for: s).samples.compactMap {
                guard let x = $0.xMetres, let y = $0.yMetres else { return nil }
                return (x, y, $0.distanceMetres)
            }
        }
    }

    private static func drawTorqueLibraryPage(_ context: CGContext, settings s: FormulaStudentSettings, pageNumber: Int = 4) {
        begin(context, title: L("Motor torque maps"), subtitle: L("\(s.torqueCurves.count) saved map(s) · selected map drives the simulation"))
        let palette = [green, orange, blue, NSColor.systemPurple, NSColor.systemTeal]
        let plot = CGRect(x: 72, y: 340, width: 470, height: 360)
        grid(context, rect: plot)
        let allPoints = s.torqueCurves.flatMap(\.points)
        let maxRPM = max(allPoints.map(\.rpm).max() ?? 1, 1)
        let maxT = max(allPoints.map(\.torqueNm).max() ?? 1, 1)
        for (index, curve) in s.torqueCurves.enumerated() {
            let color = palette[index % palette.count]
            let sorted = curve.points.sorted { $0.rpm < $1.rpm }
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(curve.id == s.selectedTorqueCurveID ? 2.4 : 1.2)
            for (i, point) in sorted.enumerated() {
                let p = CGPoint(
                    x: plot.minX + point.rpm / maxRPM * plot.width,
                    y: plot.minY + point.torqueNm / maxT * plot.height
                )
                if i == 0 { context.move(to: p) } else { context.addLine(to: p) }
            }
            context.strokePath()
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: 72, y: CGFloat(300 - index * 22), width: 9, height: 9))
            let mark = curve.id == s.selectedTorqueCurveID ? " (active)" : ""
            text(L("\(curve.name)\(mark) · \(sorted.count) pts"), x: 89, y: CGFloat(299 - index * 22), size: 10)
        }
        text(L("RPM →"), x: 280, y: 318, size: 9, color: muted)
        text("Nm", x: 40, y: 520, size: 9, color: muted)
        end(context, pageNumber: pageNumber)
    }

    private static func drawTorqueCurvePointPages(_ context: CGContext, settings s: FormulaStudentSettings, firstPageNumber: Int) {
        let curves = torqueCurves(for: s)
        var pageNumber = firstPageNumber
        for curve in curves {
            let points = curve.points.sorted { $0.rpm < $1.rpm }
            let chunks: [[FormulaStudentTorquePoint]] = points.isEmpty ? [[]] : stride(from: 0, to: points.count, by: 40).map { start in
                Array(points[start..<min(start + 40, points.count)])
            }
            for (chunkIndex, chunk) in chunks.enumerated() {
                begin(context, title: "Torque map · \(curve.name)", subtitle: "\(curve.id == s.selectedTorqueCurveID ? "Active solver input" : "Saved alternative") · rpm and per-motor torque")
                text(L("#                 RPM                  Torque [Nm]"), x: 62, y: 730, size: 10, bold: true)
                for (index, point) in chunk.enumerated() {
                    text(String(format: "%3d              %10.1f              %10.3f", chunkIndex * 40 + index + 1, point.rpm, point.torqueNm), x: 62, y: CGFloat(708 - index * 15), size: 9)
                }
                end(context, pageNumber: pageNumber)
                pageNumber += 1
            }
        }
    }

    private static func torqueCurves(for settings: FormulaStudentSettings) -> [FormulaStudentTorqueCurve] {
        settings.torqueCurves.isEmpty
            ? [FormulaStudentTorqueCurve(name: L("Active motor map"), points: settings.torqueCurve)]
            : settings.torqueCurves
    }

    private static func torqueCurvePageCount(_ settings: FormulaStudentSettings) -> Int {
        torqueCurves(for: settings).reduce(0) { $0 + max(1, ($1.points.count + 39) / 40) }
    }

    private static func drawSlipRatioPage(_ context: CGContext, points: [FormulaStudentSlipRatioPoint], event: FormulaStudentEvent, pageNumber: Int) {
        begin(context, title: L("Slip × gear-ratio sweep"), subtitle: L("\(event.title) · \(points.count) samples · isometric 3D · see settings page for VCU ON/OFF"))
        let valid = points.filter { $0.elapsedSeconds.isFinite }
        let ratios = Array(Set(valid.map(\.gearRatio))).sorted()
        let slips = Array(Set(valid.map(\.slipPercent))).sorted()
        guard let tMin = valid.map(\.elapsedSeconds).min(), let tMax = valid.map(\.elapsedSeconds).max(),
              ratios.count > 1, slips.count > 1 else {
            text(L("Not enough valid samples to plot the surface."), x: 72, y: 420, size: 11)
            end(context, pageNumber: pageNumber)
            return
        }
        let lookup = Dictionary(uniqueKeysWithValues: valid.map { ("\($0.gearRatio)|\($0.slipPercent)", $0.elapsedSeconds) })
        let origin = CGPoint(x: 300, y: 250)
        let scaleX: CGFloat = 160
        let scaleY: CGFloat = 150
        let scaleZ: CGFloat = 140
        func project(_ u: Double, _ v: Double, _ w: Double) -> CGPoint {
            // Isometric: u = gear (X), w = slip (Z), v = time (Y up).
            let cosA: CGFloat = 0.866 // cos 30°
            let sinA: CGFloat = 0.5
            let x = CGFloat(u) * scaleX
            let y = CGFloat(v) * scaleY
            let z = CGFloat(w) * scaleZ
            return CGPoint(
                x: origin.x + (x - z) * cosA,
                y: origin.y + y + (x + z) * sinA * 0.55
            )
        }
        func unit(_ ratio: Double, _ slip: Double, _ time: Double) -> (Double, Double, Double) {
            let u = (ratio - ratios[0]) / max(ratios.last! - ratios[0], 1e-9)
            let w = (slip - slips[0]) / max(slips.last! - slips[0], 1e-9)
            let v = (time - tMin) / max(tMax - tMin, 1e-9)
            return (u * 2 - 1, v, w * 2 - 1)
        }

        // Ground axes
        context.setStrokeColor(muted.cgColor)
        context.setLineWidth(1)
        let ax0 = project(-1, 0, -1)
        let axX = project(1.05, 0, -1)
        let axY = project(-1, 1.05, -1)
        let axZ = project(-1, 0, 1.05)
        context.move(to: ax0); context.addLine(to: axX); context.strokePath()
        context.move(to: ax0); context.addLine(to: axY); context.strokePath()
        context.move(to: ax0); context.addLine(to: axZ); context.strokePath()
        text("i", x: axX.x + 4, y: axX.y - 4, size: 9, color: muted)
        text("t", x: axY.x - 10, y: axY.y + 2, size: 9, color: muted)
        text("slip%", x: axZ.x + 4, y: axZ.y - 4, size: 9, color: muted)

        // Build quads and paint back-to-front by average depth (x+z).
        struct Quad {
            var corners: [(Double, Double, Double)]
            var depth: Double
            var time: Double
        }
        var quads: [Quad] = []
        for j in 0..<(slips.count - 1) {
            for i in 0..<(ratios.count - 1) {
                let keys = [
                    (ratios[i], slips[j]),
                    (ratios[i + 1], slips[j]),
                    (ratios[i + 1], slips[j + 1]),
                    (ratios[i], slips[j + 1])
                ]
                let times = keys.map { lookup["\($0.0)|\($0.1)"] }
                guard times.allSatisfy({ $0 != nil }) else { continue }
                let ts = times.map { $0! }
                let corners = zip(keys, ts).map { unit($0.0.0, $0.0.1, $0.1) }
                let depth = corners.map { $0.0 + $0.2 }.reduce(0, +) / 4
                quads.append(.init(corners: corners, depth: depth, time: ts.reduce(0, +) / 4))
            }
        }
        quads.sort { $0.depth < $1.depth }

        for quad in quads {
            let f = (quad.time - tMin) / max(tMax - tMin, 1e-9)
            let fill = NSColor(calibratedHue: 0.36 * (1 - f), saturation: 0.82, brightness: 0.88, alpha: 0.92)
            let pts = quad.corners.map { project($0.0, $0.1, $0.2) }
            context.setFillColor(fill.cgColor)
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.18).cgColor)
            context.setLineWidth(0.4)
            context.move(to: pts[0])
            for p in pts.dropFirst() { context.addLine(to: p) }
            context.closePath()
            context.drawPath(using: .fillStroke)
        }

        // Tick labels
        text(String(format: "%.2f", ratios[0]), x: project(-1, -0.08, -1).x - 12, y: project(-1, -0.08, -1).y - 10, size: 8, color: muted)
        text(String(format: "%.2f", ratios.last!), x: project(1, -0.08, -1).x - 8, y: project(1, -0.08, -1).y - 10, size: 8, color: muted)
        text(String(format: "%.0f", slips[0]), x: project(-1.12, -0.08, -1).x - 8, y: project(-1.12, -0.08, -1).y, size: 8, color: muted)
        text(String(format: "%.0f", slips.last!), x: project(-1.12, -0.08, 1).x - 8, y: project(-1.12, -0.08, 1).y, size: 8, color: muted)
        text(String(format: "%.3f s", tMin), x: project(-1.15, 0.05, -1).x - 20, y: project(-1.15, 0.05, -1).y, size: 8, color: muted)
        text(String(format: "%.3f s", tMax), x: project(-1.15, 1.0, -1).x - 20, y: project(-1.15, 1.0, -1).y, size: 8, color: muted)

        text(String(format: L("Time %.3f–%.3f s · green = faster · red = slower"), tMin, tMax), x: 72, y: 175, size: 10)
        if let best = valid.min(by: { $0.elapsedSeconds < $1.elapsedSeconds }) {
            text(String(format: L("Best: i=%.2f · slip=%.1f%% · %.4f s"), best.gearRatio, best.slipPercent, best.elapsedSeconds), x: 72, y: 155, size: 11, bold: true)
            let b = unit(best.gearRatio, best.slipPercent, best.elapsedSeconds)
            let bp = project(b.0, b.1, b.2)
            context.setFillColor(NSColor.white.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1)
            context.fillEllipse(in: CGRect(x: bp.x - 4, y: bp.y - 4, width: 8, height: 8))
            context.strokeEllipse(in: CGRect(x: bp.x - 4, y: bp.y - 4, width: 8, height: 8))
        }
        end(context, pageNumber: pageNumber)
    }

    private static func drawSweepPage(_ context: CGContext, settings s: FormulaStudentSettings, points: [FormulaStudentOptimizationPoint], pageNumberBase: Int = 3) {
        begin(context, title: L("Optimization sweep"), subtitle: L("\(s.event.title) · \(s.optimizationParameter.title) · \(points.count) samples · VCU controls \(s.vcuControlsEnabled ? "ON" : "OFF")"))
        let valid = points.filter { $0.elapsedSeconds.isFinite && $0.elapsedSeconds > 0 }
        let xMin = points.first?.parameterValue ?? 0
        let xMax = points.last?.parameterValue ?? 1
        let yMin = valid.map(\.elapsedSeconds).min() ?? 0
        let yMax = valid.map(\.elapsedSeconds).max() ?? 1
        let yPad = yMax - yMin < 1e-12 ? max(0.01, abs(yMin) * 0.02) : 0
        let low = yMin - yPad
        let high = yMax + yPad
        let dy = max(high - low, 1e-12)
        let dx = max(xMax - xMin, 1e-12)
        let precision = min(9, max(2, Int(ceil(-log10(dy))) + 1))
        let plot = CGRect(x: 72, y: 380, width: 470, height: 300)
        grid(context, rect: plot)
        for tick in 0...4 {
            let fraction = Double(tick) / 4
            text(String(format: "%.*f", precision, low + dy * fraction), x: 27, y: plot.minY + plot.height * fraction - 3, size: 8, color: muted)
            text(String(format: "%.3f", xMin + dx * fraction), x: plot.minX + plot.width * fraction - 15, y: plot.minY - 18, size: 8, color: muted)
        }
        text("\(s.optimizationParameter == .gearRatio ? "Final drive ratio i" : s.optimizationParameter.title) [\(s.optimizationParameter.unit)]", x: 72, y: 345, size: 9)
        text(L("Time [s]"), x: 28, y: 688, size: 9)
        context.setStrokeColor(green.cgColor)
        context.setFillColor(green.cgColor)
        context.setLineWidth(1.7)
        for (index, point) in valid.enumerated() {
            let p = CGPoint(x: plot.minX + (point.parameterValue - xMin) / dx * plot.width,
                            y: plot.minY + (point.elapsedSeconds - low) / dy * plot.height)
            if index == 0 { context.move(to: p) } else { context.addLine(to: p) }
        }
        context.strokePath()
        for point in valid {
            let p = CGPoint(x: plot.minX + (point.parameterValue - xMin) / dx * plot.width,
                            y: plot.minY + (point.elapsedSeconds - low) / dy * plot.height)
            context.fillEllipse(in: CGRect(x: p.x - 2.6, y: p.y - 2.6, width: 5.2, height: 5.2))
        }
        if let best = valid.min(by: { $0.elapsedSeconds < $1.elapsedSeconds }) {
            text(String(format: L("Best: %.4f %@  ->  %.6f s"), best.parameterValue, s.optimizationParameter.unit, best.elapsedSeconds), x: 72, y: 313, size: 11, bold: true)
        }
        text(L("All samples"), x: 72, y: 288, size: 11, bold: true)
        drawSampleRows(points.prefix(16).map { $0 }, context: context, startY: 271)
        end(context, pageNumber: pageNumberBase)

        let remaining = Array(points.dropFirst(16))
        for start in stride(from: 0, to: remaining.count, by: 48) {
            let chunk = Array(remaining[start..<min(start + 48, remaining.count)])
            begin(context, title: L("Optimization samples · continued"), subtitle: L("\(s.optimizationParameter.title) and calculated event time"))
            drawSampleRows(chunk, context: context, startY: 730, startingIndex: 17 + start)
            end(context, pageNumber: pageNumberBase + 1 + start / 48)
        }
    }

    private static func drawSampleRows(_ points: [FormulaStudentOptimizationPoint], context: CGContext, startY: Int, startingIndex: Int = 1) {
        for (index, point) in points.enumerated() {
            let y = CGFloat(startY - index * 13)
            let value = point.elapsedSeconds.isFinite ? String(format: "%.7f s", point.elapsedSeconds) : L("No solution")
            text(String(format: "%2d.  %.4f  ->  %@", startingIndex + index, point.parameterValue, value), x: 72, y: y, size: 8)
        }
    }

    private static func drawTorqueAppendixPage(_ context: CGContext, points: [FormulaStudentTorquePoint], startingIndex: Int, pageNumber: Int) {
        begin(context, title: L("Motor torque curve · continued"), subtitle: L("All configured motor torque points, ordered by rpm"))
        text(L("#       rpm              Nm"), x: 72, y: 730, size: 10, bold: true)
        for (index, point) in points.enumerated() {
            text(String(format: "%3d   %10.0f        %10.3f", startingIndex + index, point.rpm, point.torqueNm), x: 72, y: CGFloat(710 - index * 13), size: 8)
        }
        end(context, pageNumber: pageNumber)
    }

    private static func grid(_ context: CGContext, rect: CGRect) {
        context.setStrokeColor(NSColor(calibratedWhite: 0.85, alpha: 1).cgColor)
        context.setLineWidth(0.6)
        for tick in 0...4 {
            let fraction = CGFloat(tick) / 4
            context.move(to: CGPoint(x: rect.minX + rect.width * fraction, y: rect.minY))
            context.addLine(to: CGPoint(x: rect.minX + rect.width * fraction, y: rect.maxY))
            context.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * fraction))
            context.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * fraction))
        }
        context.strokePath()
    }

    private static func fmt(_ value: Double, _ unit: String) -> String {
        String(format: "%.3f %@", value, unit)
    }
}
