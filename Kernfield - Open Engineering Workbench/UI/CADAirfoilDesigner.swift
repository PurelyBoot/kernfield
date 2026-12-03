import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers
import simd

/// Airfoil generator panel: profile family and parameters with a live
/// preview, geometric figures and a quick inviscid estimate (Cl, Cm, Cp).
struct CADAirfoilDesigner: View {
    @Binding var spec: AirfoilSpec
    let unit: String
    let confirmTitle: String
    let confirm: () -> Void
    let cancel: () -> Void
    @State private var alphaDegrees = 4.0
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        let evaluation = AirfoilEvaluation(spec: spec, alphaDegrees: alphaDegrees)
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    form.frame(width: 340, alignment: .leading).padding(.trailing, 8)
                }
                VStack(alignment: .leading, spacing: 12) {
                    preview(evaluation)
                    analysis(evaluation)
                    pressureChart(evaluation)
                }
                .frame(minWidth: 460, maxWidth: .infinity, alignment: .topLeading)
            }
            .padding(16)
            Divider()
            HStack {
                if let error = evaluation.error ?? message {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button(L("Export .dat…"), systemImage: "square.and.arrow.up", action: exportDat).disabled(evaluation.shape == nil)
                Button(L("Cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: confirm).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(evaluation.shape == nil)
            }
            .padding(12)
        }
        .frame(minWidth: 880, minHeight: 660)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .data]) { result in importDat(result) }
    }

    // MARK: Parameters

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(L("Profile type"), selection: familyBinding) {
                ForEach(AirfoilFamily.allCases) { Text($0.title).tag($0) }
            }
            familyParameters
            Divider()
            Text(L("Options")).font(.headline)
            field(L("Chord"), AirfoilKey.chord, 100, unit: unit)
            field(L("Angle (twist) [°]"), AirfoilKey.angle, 0)
            Stepper(value: value(AirfoilKey.points, 80), in: 8...400, step: 10) {
                Text(L("Points per side: \(spec.pointsPerSide)")).font(.caption)
            }
            Picker(L("Spacing"), selection: intBinding(AirfoilKey.spacing, 0)) {
                ForEach(AirfoilSpacing.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Toggle(L("Sharp trailing edge"), isOn: Binding(get: { spec.isSharp }, set: { spec[AirfoilKey.closedTE] = $0 ? 1 : 0 }))
            if !spec.isSharp {
                field(L("Trailing-edge thickness (0 = profile's own) [% c]"), AirfoilKey.teThickness, 0)
            }
            field(L("Thickness scale"), AirfoilKey.thicknessScale, 1)
            field(L("Camber scale"), AirfoilKey.camberScale, 1)
            field(L("Max thickness (0 = profile's own) [% c]"), AirfoilKey.maxThickness, 0)
            field(L("Max camber (0 = profile's own) [% c]"), AirfoilKey.maxCamber, 0)
            Toggle(L("Inverted (downforce)"), isOn: Binding(get: { spec.isInverted }, set: { spec[AirfoilKey.inverted] = $0 ? 1 : 0 }))
            if spec.family != .cst {
                Button(L("Convert to CST"), systemImage: "function", action: convertToCST)
                    .help(L("Fits CST weights to the current profile so the Optimization module can vary them."))
            }
        }
    }

    @ViewBuilder private var familyParameters: some View {
        switch spec.family {
        case .naca4:
            codeField(L("NACA code (MPXX)"), placeholder: "2412")
            if let s = CADNACAProfile.shape(code: Int(spec.value(AirfoilKey.code, 2412))) {
                Text(String(format: L("camber %.0f %% at %.0f %% · thickness %.0f %%"), s.camber * 100, s.camberPosition * 100, s.thickness * 100))
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .naca4Modified:
            codeField(L("NACA code (MPXX)"), placeholder: "0012")
            Stepper(value: value(AirfoilKey.leIndex, 6), in: 0...9) { Text(L("Leading-edge index I: \(Int(spec.value(AirfoilKey.leIndex, 6)))")).font(.caption) }
            Stepper(value: value(AirfoilKey.thicknessPosition, 4), in: 2...6) {
                Text(L("Max thickness at \(Int(spec.value(AirfoilKey.thicknessPosition, 4)) * 10) % chord")).font(.caption)
            }
            Text(L("I = 6 is the normal 4-digit nose, 0 a sharp one, 9 about three times the radius.")).font(.caption).foregroundStyle(.secondary)
        case .naca5:
            codeField(L("NACA code (LPQXX)"), placeholder: "23012")
            Text(L("Design Cl = 0.15·L, max camber at P/20, Q = 1 reflexed, XX thickness.")).font(.caption).foregroundStyle(.secondary)
        case .naca6:
            Picker(L("Series"), selection: intBinding(AirfoilKey.series, 64)) {
                Text(verbatim: "63").tag(63); Text(verbatim: "64").tag(64); Text(verbatim: "65").tag(65)
            }
            .pickerStyle(.segmented)
            field(L("Design lift coefficient"), AirfoilKey.designCl, 0.2)
            field(L("Thickness [% c]"), AirfoilKey.thicknessPercent, 12)
            Text(L("a = 1.0 mean line. Thickness: published 6x-010 forms scaled to t/c (within about 0.1 % chord of the exact forms up to 15 %)."))
                .font(.caption).foregroundStyle(.secondary)
        case .conformal:
            field(L("Circle offset xc (thickness)"), AirfoilKey.conformalX, 0.1)
            field(L("Circle offset yc (camber)"), AirfoilKey.conformalY, 0.08)
            field(L("Trailing-edge angle [°] (0 = Joukowski)"), AirfoilKey.teAngle, 10)
        case .cst:
            cstEditor
        case .parsec:
            ForEach(Array(AirfoilKey.parsecKeys.enumerated()), id: \.element) { index, key in
                field(Self.parsecTitle(key), key, AirfoilParsec.defaultValues[index])
            }
            Text(L("Lengths in chords. TE direction positive downwards; upper TE slope −tan(α + β/2)."))
                .font(.caption).foregroundStyle(.secondary)
        case .library:
            Picker(L("Profile"), selection: intBinding(AirfoilKey.library, 1)) {
                ForEach(AirfoilLibrary.Category.allCases) { category in
                    Section(category.title) {
                        ForEach(AirfoilLibrary.entries.filter { $0.category == category }) { Text($0.name).tag($0.id) }
                    }
                }
            }
            if let entry = AirfoilLibrary.entry(id: Int(spec.value(AirfoilKey.library, 1))) {
                Text(entry.note).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("Coordinates from the UIUC Airfoil Coordinates Database (sources and terms: AirfoilSources.md)."))
                .font(.caption).foregroundStyle(.secondary)
        case .imported:
            Button(L("Import .dat…"), systemImage: "square.and.arrow.down") { importing = true }
            Text(spec.coordinates.isEmpty ? L("Selig or Lednicer format, e.g. from the UIUC database or XFOIL.")
                 : L("\(spec.coordinates.count) points · \(spec.importedName ?? "")"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var cstEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Stepper(value: Binding(get: { spec.cstOrder }, set: changeCSTOrder), in: 1...14) {
                Text(L("Order: \(spec.cstOrder)")).font(.caption)
            }
            field(L("Class exponent N1"), AirfoilKey.cstN1, 0.5)
            field(L("Class exponent N2"), AirfoilKey.cstN2, 1)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    Text(verbatim: "")
                    Text(L("Upper")).font(.caption.weight(.semibold))
                    Text(L("Lower")).font(.caption.weight(.semibold))
                }
                ForEach(0...spec.cstOrder, id: \.self) { i in
                    GridRow {
                        Text(verbatim: "A\(i)").font(.caption.monospacedDigit())
                        TextField(L("Upper weight \(i)"), value: value(AirfoilKey.cstUpper(i), 0), format: .number.precision(.fractionLength(0...5)))
                            .textFieldStyle(.roundedBorder).frame(width: 90)
                        TextField(L("Lower weight \(i)"), value: value(AirfoilKey.cstLower(i), 0), format: .number.precision(.fractionLength(0...5)))
                            .textFieldStyle(.roundedBorder).frame(width: 90)
                    }
                }
            }
            Text(L("Each weight is a sketch parameter, so a formula from the parameter table can drive it.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    static func parsecTitle(_ key: String) -> String {
        switch key {
        case "rLEu": return L("Leading-edge radius, upper")
        case "rLEl": return L("Leading-edge radius, lower")
        case "xUp": return L("Upper crest x")
        case "yUp": return L("Upper crest y")
        case "yxxUp": return L("Upper crest curvature")
        case "xLo": return L("Lower crest x")
        case "yLo": return L("Lower crest y")
        case "yxxLo": return L("Lower crest curvature")
        case "yTE": return L("Trailing-edge height")
        case "dyTE": return L("Trailing-edge gap")
        case "alphaTE": return L("Trailing-edge direction [°]")
        case "betaTE": return L("Trailing-edge wedge angle [°]")
        default: return key
        }
    }

    // MARK: Preview and analysis

    private func preview(_ evaluation: AirfoilEvaluation) -> some View {
        Canvas { context, size in
            guard let shape = evaluation.shape else { return }
            let outline = shape.outline(sharp: spec.isSharp)
            let ys = outline.map(\.y)
            let minY = min(ys.min() ?? 0, -0.05), maxY = max(ys.max() ?? 0, 0.05)
            let scale = min((size.width - 24) / 1.0, (size.height - 16) / (maxY - minY))
            let midY = (minY + maxY) / 2
            func point(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x: 12 + p.x * scale, y: size.height / 2 - (p.y - midY) * scale)
            }
            var chord = Path()
            chord.move(to: point(SIMD2(0, 0)))
            chord.addLine(to: point(SIMD2(1, 0)))
            context.stroke(chord, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var camber = Path()
            for (i, pair) in zip(shape.upper, shape.lower).enumerated() {
                let mid = point((pair.0 + pair.1) / 2)
                if i == 0 { camber.move(to: mid) } else { camber.addLine(to: mid) }
            }
            context.stroke(camber, with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
            var path = Path()
            for (i, p) in outline.enumerated() {
                if i == 0 { path.move(to: point(p)) } else { path.addLine(to: point(p)) }
            }
            if spec.isSharp { path.closeSubpath() }
            context.fill(path, with: .color(.accentColor.opacity(0.15)))
            context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
            for p in outline { context.fill(Path(ellipseIn: CGRect(x: point(p).x - 1, y: point(p).y - 1, width: 2, height: 2)), with: .color(.accentColor)) }
        }
        .frame(height: 170)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .accessibilityElement()
        .accessibilityLabel(L("Profile preview"))
        .accessibilityValue(spec.displayName)
    }

    @ViewBuilder private func analysis(_ evaluation: AirfoilEvaluation) -> some View {
        if let g = evaluation.geometry {
            let chord = spec.value(AirfoilKey.chord, 100)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    figure(L("Max thickness"), String(format: L("%.2f %% at %.1f %%"), g.maxThickness * 100, g.maxThicknessPosition * 100))
                    figure(L("Max camber"), String(format: L("%.2f %% at %.1f %%"), g.maxCamber * 100, g.maxCamberPosition * 100))
                }
                GridRow {
                    figure(L("Leading-edge radius"), String(format: "%.3f %% c", g.leadingEdgeRadius * 100))
                    figure(L("Trailing-edge gap"), String(format: "%.3f %% c", g.trailingEdgeGap * 100))
                }
                GridRow {
                    figure(L("Area"), String(format: "%.4g %@²", g.area * chord * chord, unit))
                    figure(L("Centroid"), String(format: "x %.1f %% · y %.2f %%", g.centroid.x * 100, g.centroid.y * 100))
                }
            }
            Divider()
            HStack(spacing: 12) {
                Text(L("Angle of attack")).font(.caption)
                Slider(value: $alphaDegrees, in: -10...16, step: 0.5).frame(width: 180).accessibilityLabel(L("Angle of attack"))
                Text(String(format: "%.1f°", alphaDegrees)).font(.caption.monospacedDigit()).frame(width: 44)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    figure(L("Cl (panel method)"), evaluation.panel.map { String(format: "%.3f", $0.cl) } ?? "–")
                    figure(L("Cl (thin airfoil)"), evaluation.thin.map { String(format: "%.3f", $0.cl(alpha: alphaDegrees * .pi / 180)) } ?? "–")
                    figure(L("Zero-lift angle"), evaluation.thin.map { String(format: "%.2f°", $0.zeroLiftAngle * 180 / .pi) } ?? "–")
                }
                GridRow {
                    figure(L("Cm c/4 (panel)"), evaluation.panel.map { String(format: "%.4f", $0.cmQuarterChord) } ?? "–")
                    figure(L("Cm c/4 (thin airfoil)"), evaluation.thin.map { String(format: "%.4f", $0.cmQuarterChord) } ?? "–")
                    figure(L("Cd pressure (should be ≈ 0)"), evaluation.panel.map { String(format: "%.4f", $0.cdPressure) } ?? "–")
                }
            }
            Text(L("Inviscid estimate: linear-vortex panel method and thin-airfoil theory. No boundary layer, no stall; use CFD for drag and Clmax."))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit())
        }
    }

    @ViewBuilder private func pressureChart(_ evaluation: AirfoilEvaluation) -> some View {
        if let panel = evaluation.panel {
            let upper = L("Upper"), lower = L("Lower")
            Chart {
                ForEach(Array(panel.upper.enumerated()), id: \.offset) { _, s in
                    LineMark(x: .value("x/c", s.x), y: .value("−Cp", -s.cp), series: .value(L("Surface"), upper))
                        .foregroundStyle(by: .value(L("Surface"), upper))
                }
                ForEach(Array(panel.lower.enumerated()), id: \.offset) { _, s in
                    LineMark(x: .value("x/c", s.x), y: .value("−Cp", -s.cp), series: .value(L("Surface"), lower))
                        .foregroundStyle(by: .value(L("Surface"), lower))
                }
            }
            .chartXScale(domain: 0...1)
            .chartXAxisLabel("x/c")
            .chartYAxisLabel("−Cp")
            .frame(minHeight: 200)
            .accessibilityLabel(L("Pressure distribution"))
            .accessibilityValue(String(format: L("Cl %.3f at %.1f°"), panel.cl, alphaDegrees))
        }
    }

    // MARK: Bindings and actions

    private func value(_ key: String, _ fallback: Double) -> Binding<Double> {
        Binding(get: { spec.value(key, fallback) }, set: { spec[key] = $0 })
    }

    private func intBinding(_ key: String, _ fallback: Int) -> Binding<Int> {
        Binding(get: { Int(spec.value(key, Double(fallback))) }, set: { spec[key] = Double($0) })
    }

    private func field(_ title: String, _ key: String, _ fallback: Double, unit: String? = nil) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            TextField(title, value: value(key, fallback), format: .number.precision(.fractionLength(0...5)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
            if let unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func codeField(_ title: String, placeholder: String) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            TextField(placeholder, value: intBinding(AirfoilKey.code, Int(placeholder) ?? 2412), format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).frame(width: 90)
                .accessibilityLabel(title)
        }
    }

    /// A new family keeps the shared options (chord, angle, points, TE, scaling, mirroring).
    private var familyBinding: Binding<AirfoilFamily> {
        Binding(get: { spec.family }, set: { family in
            guard family != spec.family else { return }
            var next = AirfoilSpec(family: family)
            for key in [AirfoilKey.chord, AirfoilKey.points, AirfoilKey.x, AirfoilKey.y, AirfoilKey.angle, AirfoilKey.closedTE,
                        AirfoilKey.teThickness, AirfoilKey.spacing, AirfoilKey.inverted] {
                if let value = spec[key] { next[key] = value }
            }
            spec = next
            message = nil
        })
    }

    private func changeCSTOrder(_ order: Int) {
        guard order != spec.cstOrder, var shape = try? AirfoilGenerator.baseShape(spec, stations: AirfoilGenerator.stations(160, spacing: .cosine)) else { return }
        AirfoilGenerator.applyScaling(&shape, spec: spec)
        let fit = AirfoilCST.fit(shape, order: order)
        spec.setCST(upper: fit.upper, lower: fit.lower)
        spec[AirfoilKey.camberScale] = 1
        spec[AirfoilKey.thicknessScale] = 1
        spec[AirfoilKey.maxThickness] = 0
        spec[AirfoilKey.maxCamber] = 0
    }

    private func convertToCST() {
        var source = spec
        source[AirfoilKey.inverted] = 0
        source[AirfoilKey.points] = 160
        source[AirfoilKey.spacing] = 0
        guard let shape = try? AirfoilGenerator.shape(source) else { return }
        let fit = AirfoilCST.fit(shape, order: 8)
        var next = AirfoilSpec(family: .cst)
        for key in [AirfoilKey.chord, AirfoilKey.points, AirfoilKey.x, AirfoilKey.y, AirfoilKey.angle, AirfoilKey.closedTE, AirfoilKey.spacing, AirfoilKey.inverted] {
            if let value = spec[key] { next[key] = value }
        }
        next.setCST(upper: fit.upper, lower: fit.lower)
        next[AirfoilKey.teThickness] = spec.isSharp ? 0 : fit.teThickness * 100
        spec = next
        message = L("Converted to CST order 8.")
    }

    private func importDat(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let parsed = try AirfoilCoordinates.parse(try String(contentsOf: url, encoding: .utf8))
            let surfaces = try AirfoilCoordinates.normalizedSurfaces(parsed.points)
            spec.setCoordinates(Array(surfaces.upper.reversed()) + surfaces.lower.dropFirst())
            spec.importedName = parsed.name.isEmpty ? url.deletingPathExtension().lastPathComponent : parsed.name
            if surfaces.upper.last.map({ simd_distance($0, surfaces.lower.last!) > 1e-6 }) == true { spec[AirfoilKey.closedTE] = 0 }
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    private func exportDat() {
        guard let shape = try? AirfoilGenerator.shape(spec) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "dat") ?? .plainText]
        panel.nameFieldStringValue = (spec.importedName ?? spec.displayName).replacingOccurrences(of: " ", with: "_") + ".dat"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AirfoilCoordinates.seligText(name: spec.importedName ?? spec.displayName, points: shape.outline(sharp: false)).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            message = error.localizedDescription
        }
    }
}
