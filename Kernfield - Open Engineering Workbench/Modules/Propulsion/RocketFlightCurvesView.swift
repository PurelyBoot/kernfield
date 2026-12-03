//
//  RocketFlightCurvesView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

enum RocketFlightCurvesTab: String, CaseIterable, Identifiable {
    case burn, altitude, variants
    var id: String { rawValue }
    var title: String {
        switch self {
        case .burn: return L("Burn")
        case .altitude: return L("Altitude")
        case .variants: return L("Nozzle variants")
        }
    }
}

enum RocketAltitudeMetric: String, CaseIterable, Identifiable {
    case thrust, isp
    var id: String { rawValue }
    var title: String {
        switch self {
        case .thrust: return L("Thrust [kN]")
        case .isp: return L("Isp [s]")
        }
    }
    func value(_ p: RocketAltitudePoint) -> Double {
        switch self {
        case .thrust: return p.thrustNewtons / 1000
        case .isp: return p.ispSeconds
        }
    }
}

/// Thrust over burn time and altitude, and a nozzle-variant comparison.
struct RocketFlightCurvesView: View {
    let settings: RocketEngineSettings
    let performance: RocketPerformanceResult
    /// Saved with the project (`propulsion.liquidRocket.curves`).
    @Binding var curves: RocketFlightCurvesSettings
    @State private var tab: RocketFlightCurvesTab = .burn
    @State private var metric: RocketAltitudeMetric = .thrust

    private var profile: RocketBurnProfile { curves.profile }
    /// Charts are hidden while an input is invalid (the message says why).
    private var curvesValid: Bool { !RocketInputValidation.curves(curves).contains(where: \.isError) }
    private var maximumAltitudeKm: Double { curves.maximumAltitudeKilometres }
    private var designAltitudeKm: Double { curves.designAltitudeKilometres }
    private var ratioText: String { curves.expansionRatiosText }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Curves", selection: $tab) {
                    ForEach(RocketFlightCurvesTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)
                RocketInputIssuesView(issues: RocketInputValidation.curves(curves))
                switch tab {
                case .burn: burnTab
                case .altitude: altitudeTab
                case .variants: variantsTab
                }
                Text("Ideal 1D model with frozen γ and c*: no combustion dynamics, no nozzle losses. The Summerfield criterion (pe < 0.4·p∞) marks where real nozzles are likely to separate; the attached-flow ideal value is still plotted there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            FieldInfoLabel(
                title: L("Thrust curves · burn, altitude, nozzle variants"),
                info: L("Thrust over the burn uses a selectable chamber-pressure profile (the ideal model has no combustion dynamics) at the design ambient pressure. Thrust and Isp over altitude use the U.S. Standard Atmosphere 1976.")
            )
        }
        .onAppear {
            if curves.expansionRatiosText.isEmpty { curves.expansionRatiosText = Self.defaultRatios(performance.expansionRatio) }
        }
    }

    static func defaultRatios(_ eps: Double) -> String {
        [0.5, 1, 2, 4].map { RocketFieldScale.format(($0 * eps * 10).rounded() / 10) }.joined(separator: "; ")
    }

    /// Parses "8; 16; 34,5" (semicolons or spaces; comma or point as decimal separator).
    static func parseRatios(_ text: String) -> [Double] {
        text.split(whereSeparator: { $0 == ";" || $0 == " " || $0 == "\n" })
            .compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
            .filter { $0 > 1.05 }
    }

    // MARK: Burn

    private var burnTab: some View {
        let points = RocketFlightCurves.timeCurve(settings: settings, performance: performance, profile: profile)
        let impulse = RocketFlightCurves.totalImpulse(points)
        let propellant = points.last?.propellantUsedKg ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Picker("Profile", selection: $curves.profile.kind) {
                    ForEach(RocketBurnProfileKind.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 300)
                secondsField(L("Burn [s]"), $curves.profile.burnSeconds)
                secondsField(L("Start-up [s]"), $curves.profile.startupSeconds)
                secondsField(L("Shutdown [s]"), $curves.profile.shutdownSeconds)
            }
            if profile.kind != .constant {
                HStack(spacing: 14) {
                    secondsField(L("Throttle [%]"), $curves.profile.throttlePercent)
                    if profile.kind == .throttleBucket {
                        secondsField(L("Bucket from [s]"), $curves.profile.bucketStartSeconds)
                        secondsField(L("to [s]"), $curves.profile.bucketEndSeconds)
                    }
                }
            }
            if curvesValid {
                Chart {
                    ForEach(points, id: \.time) { point in
                        LineMark(x: .value("t", point.time), y: .value("F", point.thrustNewtons / 1000))
                            .foregroundStyle(by: .value("Series", L("Thrust [kN]")))
                    }
                    ForEach(points, id: \.time) { point in
                        LineMark(x: .value("t", point.time), y: .value("F", point.chamberPressurePa / 1e5 * scaleToThrust(points)))
                            .foregroundStyle(by: .value("Series", L("Pc (scaled)")))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                    ForEach(points.filter(\.separationLikely), id: \.time) { point in
                        PointMark(x: .value("t", point.time), y: .value("F", point.thrustNewtons / 1000))
                            .foregroundStyle(.red)
                            .symbolSize(12)
                    }
                }
                .chartXAxisLabel(L("Time [s]"))
                .chartYAxisLabel(L("Thrust [kN]"))
                .frame(height: 220)
            }
            Text(String(
                format: L("Total impulse %@ kN·s · propellant %@ kg · mean Isp %@ s · peak ṁ %@ kg/s at p∞ = %@ Pa"),
                RocketFieldScale.format(impulse / 1000), RocketFieldScale.format(propellant),
                RocketFieldScale.format(propellant > 0 ? impulse / (propellant * 9.80665) : 0),
                RocketFieldScale.format(points.map(\.massFlowKgS).max() ?? 0),
                RocketFieldScale.format(settings.ambientPressurePa)
            ))
            .font(.caption.monospacedDigit())
            if points.contains(where: \.separationLikely) {
                Label("Throttled below the Summerfield limit: flow separation is likely during the red part of the burn.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Plots Pc on the thrust axis: Pc_design maps to the design thrust.
    private func scaleToThrust(_ points: [RocketTimePoint]) -> Double {
        let pcMax = (points.map(\.chamberPressurePa).max() ?? 0) / 1e5
        let fMax = (points.map(\.thrustNewtons).max() ?? 0) / 1000
        return pcMax > 0 ? fMax / pcMax : 0
    }

    private func secondsField(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number)
                .frame(width: 60)
        }
        .fixedSize()
    }

    // MARK: Altitude

    private var altitudeTab: some View {
        let points = RocketFlightCurves.altitudeCurve(settings: settings, performance: performance,
                                                      maximumAltitudeMetres: maximumAltitudeKm * 1000)
        let adapted = StandardAtmosphere.altitude(forPressure: performance.exitPressurePa)
        let safe = RocketSeparation.safeAltitude(exitPressure: performance.exitPressurePa)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Picker("Plot", selection: $metric) {
                    ForEach(RocketAltitudeMetric.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 220)
                Stepper(value: $curves.maximumAltitudeKilometres, in: 10...200, step: 10) {
                    LabeledContent("Up to", value: String(format: L("%.0f km"), maximumAltitudeKm))
                }
                .fixedSize()
            }
            if curvesValid {
                Chart {
                    ForEach(points, id: \.altitudeMetres) { point in
                        LineMark(x: .value("h", point.altitudeMetres / 1000), y: .value("y", metric.value(point)))
                    }
                    ForEach(points.filter(\.separationLikely), id: \.altitudeMetres) { point in
                        PointMark(x: .value("h", point.altitudeMetres / 1000), y: .value("y", metric.value(point)))
                            .foregroundStyle(.red)
                            .symbolSize(14)
                    }
                    if adapted <= maximumAltitudeKm * 1000 {
                        RuleMark(x: .value("h", adapted / 1000))
                            .foregroundStyle(.green)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("pe = p∞").font(.caption2).foregroundStyle(.green)
                            }
                    }
                }
                .chartXAxisLabel(L("Altitude [km]"))
                .chartYAxisLabel(metric.title)
                .frame(height: 220)
            }
            Text(String(
                format: L("Sea level %@ kN / %@ s · vacuum %@ s · ideally expanded (pe = p∞) at %@ km"),
                RocketFieldScale.format((points.first?.thrustNewtons ?? 0) / 1000),
                RocketFieldScale.format(points.first?.ispSeconds ?? 0),
                RocketFieldScale.format(performance.ispVacuumSeconds),
                RocketFieldScale.format(adapted / 1000)
            ))
            .font(.caption.monospacedDigit())
            if safe > 0 {
                Label(String(format: L("Flow separation likely below %@ km (pe < 0.4·p∞, red)."), RocketFieldScale.format(safe / 1000)),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: Variants

    private var variantsTab: some View {
        let variants = RocketFlightCurves.variants(
            settings: settings, performance: performance,
            expansionRatios: Self.parseRatios(ratioText),
            designAltitudeMetres: designAltitudeKm * 1000, maximumAltitudeMetres: maximumAltitudeKm * 1000
        )
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                LabeledContent {
                    TextField("ε", text: $curves.expansionRatiosText)
                        .frame(width: 200)
                } label: {
                    FieldInfoLabel(title: L("Expansion ratios ε"), info: L("Separated by semicolons, e.g. 8; 16; 34; 80. The optimum for the design altitude is added automatically."))
                }
                LabeledContent("Design altitude [km]") {
                    TextField("km", value: $curves.designAltitudeKilometres, format: .number)
                        .frame(width: 60)
                }
                .fixedSize()
                Picker("Plot", selection: $metric) {
                    ForEach(RocketAltitudeMetric.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 200)
            }
            if curvesValid {
                Chart {
                    ForEach(variants) { variant in
                        ForEach(variant.points, id: \.altitudeMetres) { point in
                            LineMark(x: .value("h", point.altitudeMetres / 1000), y: .value("y", metric.value(point)),
                                     series: .value("ε", variant.label))
                                .foregroundStyle(by: .value("ε", variant.label))
                                .lineStyle(StrokeStyle(lineWidth: variant.isOptimum ? 2.5 : 1.5))
                        }
                        ForEach(variant.points.filter(\.separationLikely), id: \.altitudeMetres) { point in
                            PointMark(x: .value("h", point.altitudeMetres / 1000), y: .value("y", metric.value(point)))
                                .foregroundStyle(.red)
                                .symbolSize(10)
                        }
                    }
                    RuleMark(x: .value("h", designAltitudeKm))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("Design altitude").font(.caption2).foregroundStyle(.secondary)
                        }
                }
                .chartXAxisLabel(L("Altitude [km]"))
                .chartYAxisLabel(metric.title)
                .frame(height: 240)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("ε").bold()
                    Text("Sea level").bold()
                    Text("Design altitude").bold()
                    Text("Vacuum").bold()
                    Text("Separation").bold()
                }
                ForEach(variants) { variant in
                    let design = RocketFlightCurves.evaluate(RocketFlightCurves.base(settings, performance),
                                                             ambient: StandardAtmosphere.pressure(altitudeMetres: designAltitudeKm * 1000),
                                                             expansionRatio: variant.expansionRatio)
                    GridRow {
                        Text(verbatim: variant.label + (variant.isOptimum ? " ★" : ""))
                        Text(verbatim: summary(variant.points.first))
                        Text(String(format: L("%@ kN / %@ s"), RocketFieldScale.format(design.thrustNewtons / 1000),
                                    RocketFieldScale.format(design.ispSeaLevelSeconds)))
                        Text(verbatim: RocketFieldScale.format(design.ispVacuumSeconds) + " s")
                        if variant.safeAltitudeMetres > 0 {
                            Text(String(format: L("likely below %@ km"), RocketFieldScale.format(variant.safeAltitudeMetres / 1000)))
                                .foregroundStyle(.orange)
                        } else {
                            Text("none")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .font(.caption.monospacedDigit())
            Text(String(format: L("★ = ideal expansion (pe = p∞) at %@ km. The best nozzle for a whole ascent is usually smaller than the vacuum optimum, because it must not separate at lift-off."),
                        RocketFieldScale.format(designAltitudeKm)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summary(_ point: RocketAltitudePoint?) -> String {
        guard let point else { return "–" }
        return String(format: L("%@ kN / %@ s"), RocketFieldScale.format(point.thrustNewtons / 1000), RocketFieldScale.format(point.ispSeconds))
    }
}

extension RocketNozzleVariant {
    var label: String { "ε " + RocketFieldScale.format(expansionRatio) }
}
