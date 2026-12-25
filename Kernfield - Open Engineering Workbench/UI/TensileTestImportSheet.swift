//
//  TensileTestImportSheet.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI
import UniformTypeIdentifiers

/// Reads one file per specimen, shows curve and values, and hands a filled material to the editor.
struct TensileTestImportSheet: View {
    let material: EngineeringMaterial
    let onDone: (EngineeringMaterial) -> Void

    private struct Specimen: Identifiable {
        let id = UUID()
        var name: String
        var table: TensileTestTable
        var area: Double
        var isIncluded = true
    }

    @Environment(\.dismiss) private var dismiss
    @State private var specimens: [Specimen] = []
    @State private var setup = TensileTestSetup()
    @State private var state = ""
    @State private var source = ""
    @State private var usesFractile = true
    @State private var isImporting = false
    @State private var failures: [String] = []
    @State private var results: [UUID: Result<TensileTestResult, any Error>] = [:]

    private var tests: [TensileTestResult] { specimens.filter(\.isIncluded).compactMap { try? results[$0.id]?.get() } }

    private var isNamed: Bool { ![state, source].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Import tensile tests").font(.title2.weight(.semibold))
                Spacer()
                Button("Choose files…", systemImage: "folder") { isImporting = true }
            }
            if specimens.isEmpty {
                ContentUnavailableView("No files yet", systemImage: "chart.xyaxis.line",
                                       description: Text("CSV or text export of the testing machine, one file per specimen. Kernfield finds separator, decimal sign and header by itself."))
                    .frame(height: 380)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) { columns; list }.frame(width: 400)
                    VStack(alignment: .leading, spacing: 10) { chart; statistics }
                }
                .frame(height: 440, alignment: .top)
            }
            ForEach(failures, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            HStack {
                Text(!tests.isEmpty && !isNamed ? "Enter state and source to continue." : "Saved after you check the values in the editor.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Take over values") { finish() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(tests.isEmpty || !isNamed)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 940)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.commaSeparatedText, .plainText, .tabSeparatedText, .data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): read(urls)
            case .failure(let error): failures = [error.localizedDescription]
            }
        }
        .onChange(of: setup) { _, _ in evaluate() }
    }

    private func read(_ urls: [URL]) {
        failures = []
        for url in urls {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let table = try TensileTestTable.read(url)
                if specimens.isEmpty {
                    let area = setup.areaSquareMillimetres
                    setup = .guess(for: table)
                    setup.areaSquareMillimetres = area
                    if material.category != .metals { setup.standard = .plastic }
                }
                specimens.append(Specimen(name: url.deletingPathExtension().lastPathComponent, table: table, area: setup.areaSquareMillimetres))
            } catch { failures.append(url.lastPathComponent + ": " + error.localizedDescription) }
        }
        evaluate()
    }

    private func evaluate() {
        results = Dictionary(uniqueKeysWithValues: specimens.map { specimen in
            var own = setup
            own.areaSquareMillimetres = specimen.area
            return (specimen.id, Result { try TensileTest.evaluate(specimen.table, setup: own, name: specimen.name) })
        })
    }

    private func finish() {
        var out = material
        let all = TensileTestSeries(tests: tests.map { var t = $0; t.date = Date(); return t })
        all.apply(to: &out, state: state, source: source, designsWithFractile: usesFractile)
        if out.name.isEmpty { out.name = state }
        onDone(out)
    }

    // MARK: Parts

    private var columns: some View {
        let headers = specimens.first?.table.headers ?? []
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow { Text("Material"); Picker("Material", selection: $setup.standard) { ForEach(TensileTestSetup.Standard.allCases) { Text($0.title).tag($0) } }.labelsHidden() }
            GridRow { Text("Strain column"); column($setup.xColumn, headers) }
            GridRow { Text("Unit"); Picker("Unit", selection: $setup.xKind) { ForEach(TensileTestSetup.XKind.allCases) { Text($0.title).tag($0) } }.labelsHidden() }
            GridRow { Text("Load column"); column($setup.yColumn, headers) }
            GridRow { Text("Unit"); Picker("Unit", selection: $setup.yKind) { ForEach(TensileTestSetup.YKind.allCases) { Text($0.title).tag($0) } }.labelsHidden() }
            if setup.xKind.needsLength {
                GridRow { Text("Gauge length L₀ [mm]"); TextField("L₀", value: $setup.gaugeLengthMillimetres, format: .number).labelsHidden().frame(width: 90) }
            }
            GridRow { Text("Material state"); TextField("Material state", text: $state, prompt: Text("e.g. printed flat, 100 % infill")) }
            GridRow { Text("Source"); TextField("Source", text: $source, prompt: Text("Test report, date, machine")) }
        }
    }

    private func column(_ value: Binding<Int>, _ headers: [String]) -> some View {
        Picker("Column", selection: value) { ForEach(headers.indices, id: \.self) { Text(headers[$0]).tag($0) } }.labelsHidden()
    }

    private var list: some View {
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow { Text("Specimen"); if setup.yKind != .megapascal { Text("Area [mm²]") }; Text(verbatim: "Rm [MPa]"); Text(verbatim: "") }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach($specimens) { $specimen in
                    GridRow {
                        Toggle(specimen.name, isOn: $specimen.isIncluded).lineLimit(1).frame(width: 150, alignment: .leading).help(specimen.name)
                        if setup.yKind != .megapascal {
                            TextField("Area", value: $specimen.area, format: .number).labelsHidden().frame(width: 70).onChange(of: specimen.area) { _, _ in evaluate() }
                        }
                        switch results[specimen.id] {
                        case .success(let r): Text(verbatim: String(format: "%.1f", r.tensileStrengthPa / 1e6)).monospacedDigit()
                        case .failure(let error): Text(error.localizedDescription).font(.caption).foregroundStyle(.orange)
                        case nil: Text(verbatim: "–")
                        }
                        Button("Remove", systemImage: "trash") { let id = specimen.id; specimens.removeAll { $0.id == id } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(tests) { test in
                ForEach(test.curve.indices, id: \.self) { i in
                    LineMark(x: .value("Strain", test.curve[i].x * 100), y: .value("Stress", test.curve[i].stressPa / 1e6), series: .value("Specimen", test.id.uuidString))
                }
                .foregroundStyle(.blue.opacity(0.55))
                if let e = test.youngsModulusPa, let rp = test.proofStrengthPa, setup.standard == .metal {
                    PointMark(x: .value("Strain", (rp / e + 0.002) * 100), y: .value("Stress", rp / 1e6)).foregroundStyle(.orange).symbolSize(40)
                }
            }
        }
        .chartXAxisLabel(L("Engineering strain [%]"))
        .chartYAxisLabel(L("Engineering stress [MPa]"))
        .frame(height: 230)
    }

    private var statistics: some View {
        let series = TensileTestSeries(tests: tests)
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow { Text(verbatim: ""); Text("Mean value"); Text("Scatter s"); Text("Smallest"); Text("5 % fractile") }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(TensileTestSeries.properties) { property in
                    if let s = series.statistic(property) {
                        let isStrength = property == .yieldStrength || property == .tensileStrength
                        GridRow {
                            Text(property.title)
                            Text(property.formatted(s.mean)).monospacedDigit()
                            Text(s.count > 1 ? property.formatted(s.standardDeviation) : "–").monospacedDigit()
                            Text(property.formatted(s.minimum)).monospacedDigit()
                            Text(isStrength ? s.characteristic.map(property.formatted) ?? "–" : "").monospacedDigit()
                        }
                    }
                }
            }
            Toggle("Calculate with the 5 % fractile", isOn: $usesFractile).disabled(tests.count < 3)
            if tests.count < 3 { Text("The fractile needs at least three specimens. Until then the mean value is used.").font(.caption).foregroundStyle(.secondary) }
            if setup.xKind == .crossheadMillimetres {
                Text("Crosshead travel includes the give of machine and grips. The modulus is therefore not taken over; strain values are too large.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// Results of the specimens stored with a material.
struct TensileTestTableView: View {
    let tests: [TensileTestResult]

    var body: some View {
        GroupBox("Tensile tests") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow { Text("Specimen"); Text(verbatim: "E [GPa]"); Text(verbatim: "Rp0.2 [MPa]"); Text(verbatim: "Rm [MPa]"); Text(verbatim: "A [%]") }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(tests) { test in
                    GridRow {
                        Text(test.name)
                        number(test.youngsModulusPa.map { $0 / 1e9 }); number(test.proofStrengthPa.map { $0 / 1e6 }); number(test.tensileStrengthPa / 1e6); number(test.elongationPercent)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    private func number(_ value: Double?) -> some View { Text(verbatim: value.map { String(format: "%.4g", $0) } ?? "–").monospacedDigit() }
}
