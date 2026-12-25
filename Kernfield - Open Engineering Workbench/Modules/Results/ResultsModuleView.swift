//
//  ResultsModuleView.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Charts
import SceneKit
import SwiftUI
import simd
import UniformTypeIdentifiers

struct ResultsModule: WorkbenchModule {
    static let moduleID = "results.viewer"
    let id = ResultsModule.moduleID
    var title: String { L("Results") }
    var subtitle: String { L("Explore and compare finished CFD and FEM cases") }
    let capabilities: Set<ModuleCapability> = [.cfd, .fem]
    var maturity: ModuleMaturity { .beta }
    func makeRootView() -> AnyView { AnyView(ResultsModuleView()) }
}

struct ResultsModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var handles: [UUID: ResultsPreviewCaptureHandle] = [:]
    @State private var status = ""
    @State private var isExporting = false
    @State private var minimum: Double?
    @State private var maximum: Double?

    private var work: ResultsWorkspace { model.resultsWorkspace }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    sourceBox
                    if !work.openSlots.isEmpty {
                        fieldBox
                        if work.hasVolume { planeBox; isoBox }
                        if work.hasShapes { shapeBox }
                        readingBox
                    }
                }
                .padding(16)
            }
            .frame(width: 330)
            Divider()
            stage
        }
        .task { await model.rescanResults() }
    }

    // MARK: Stage

    private var stage: some View {
        VStack(spacing: 10) {
            if work.windows.isEmpty {
                ContentUnavailableView {
                    Label(work.isBuilding || work.slots.contains { $0.progress != nil } ? L("Reading the results…") : L("No result open"), systemImage: "rectangle.split.2x1")
                } description: {
                    Text(work.sources.isEmpty ? "There is no finished CFD or FEM case yet." : "Choose a finished case on the left. Add a second one to compare them.")
                }
            } else {
                HStack(spacing: 12) {
                    legend
                    Spacer()
                    if work.isBuilding { ProgressView().controlSize(.small) }
                    if work.windows.count > 1 {
                        Toggle("Move cameras together", isOn: Binding(get: { work.cameraLink.isOn }, set: { work.cameraLink.isOn = $0; if $0 { work.cameraLink.align() } }))
                            .toggleStyle(.checkbox)
                    }
                    Menu("View") {
                        ForEach(ResultsCameraPreset.allCases, id: \.self) { preset in
                            Button(preset.title) { setCamera(preset) }
                        }
                    }
                    .fixedSize()
                    Menu(isExporting ? L("Exporting…") : L("Export")) {
                        Button("Picture (PNG)") { exportPicture() }
                        Button(work.hasShapes ? L("Video of the movement (MP4)") : L("Video, once around (MP4)")) { Task { await exportVideo() } }
                    }
                    .fixedSize()
                    .disabled(isExporting)
                }
                grid
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                readings
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var grid: some View {
        let windows = work.windows
        let columns = windows.count > 1 ? 2 : 1
        return VStack(spacing: 8) {
            ForEach(0..<((windows.count + columns - 1) / columns), id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(windows[(row * columns)..<min(windows.count, (row + 1) * columns)]) { window in
                        ResultsWindowView(window: window, work: work) { handles[window.id] = $0 }
                    }
                }
            }
        }
        .frame(minHeight: 320)
    }

    private var legend: some View {
        Group {
            if let mesh = work.windows.first?.mesh {
                FieldLegendView(title: mesh.scalarLabel, minValue: mesh.minScalar, maxValue: mesh.maxScalar, unit: mesh.scalarUnit,
                                style: mesh.colormapStyle, showZeroTick: mesh.colormapStyle == .diverging)
                    .frame(width: 260)
            }
        }
    }

    // MARK: Controls

    private var sourceBox: some View {
        GroupBox("Results") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(work.slots) { slot in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Picker("Case", selection: Binding(get: { slot.path }, set: { path in Task { await work.open(path, in: slot.id) } })) {
                                Text("Choose a case").tag("")
                                ForEach(work.sources) { source in
                                    Label(source.name, systemImage: source.kind == .cfd ? "wind" : source.kind == .heat ? "thermometer.medium" : "cube").tag(source.path)
                                }
                            }
                            .labelsHidden()
                            if work.slots.count > 1 {
                                Button { work.removeSlot(slot.id) } label: { Image(systemName: "minus.circle").accessibilityLabel(L("Remove result")) }
                                    .buttonStyle(.borderless)
                            }
                        }
                        if let progress = slot.progress {
                            if progress > 0 { ProgressView(value: progress) } else { ProgressView().controlSize(.small) }
                        }
                        if let error = slot.error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                        if let dataset = slot.dataset {
                            if dataset.states.count > 1 {
                                Picker(dataset.isModal ? L("Shape") : L("Load case"), selection: Binding(get: { slot.state }, set: { work.setState($0, of: slot.id) })) {
                                    ForEach(dataset.states.indices, id: \.self) { Text(dataset.states[$0].name).tag($0) }
                                }
                            }
                            ForEach(dataset.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                            if dataset.flow != nil, dataset.volume == nil {
                                Button("Export the flow volume") {
                                    Task { if await model.exportResultsVolume(casePath: slot.path) { await work.reload(slot.id) } else { status = model.statusMessage } }
                                }
                                .disabled(model.isComputeBusy)
                                .help(L("Runs foamToVTK on this case. It needs the compute environment and takes a few minutes for large meshes."))
                            }
                        }
                    }
                }
                HStack {
                    Button("Compare with another…", systemImage: "plus") { work.addSlot() }
                        .disabled(work.slots.count >= ResultsWorkspace.maximumSlots)
                        .accessibilityIdentifier("results.addSlot")
                    Spacer()
                    Button { Task { await model.rescanResults() } } label: { Image(systemName: "arrow.clockwise").accessibilityLabel(L("Look for new results")) }
                        .buttonStyle(.borderless)
                }
                if work.openSlots.count > 1 {
                    Picker("Comparison", selection: Binding(get: { work.comparison }, set: { work.comparison = $0 })) {
                        ForEach(ResultsWorkspace.Comparison.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if work.comparison == .difference {
                        Text("The first result is subtracted from the others. Grey: the other result has no value there.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if work.comparison == .overlay {
                        ForEach(Array(work.openSlots.enumerated()), id: \.element.id) { k, slot in
                            HStack(spacing: 6) {
                                let c = k == 0 ? SIMD3<Float>(0.5, 0.5, 0.5) : ResultsWorkspace.overlayColors[(k - 1) % ResultsWorkspace.overlayColors.count]
                                RoundedRectangle(cornerRadius: 2).fill(Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))).frame(width: 12, height: 12)
                                Text(k == 0 ? L("\(slot.name) with its field") : slot.name).font(.caption)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var fieldBox: some View {
        GroupBox("Colours") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Quantity", selection: Binding(get: { work.field?.id ?? "" }, set: { work.settings.fieldID = $0 })) {
                    ForEach(work.availableFields) { Text($0.unit.isEmpty ? $0.title : "\($0.title) [\($0.unit)]").tag($0.id) }
                }
                Picker("Body", selection: setting(\.body)) {
                    ForEach(ResultsSceneSettings.Body.allCases) { Text($0.title).tag($0) }
                }
                if work.canAddVortexFields {
                    Button("Add vortices and pressure losses") { Task { await work.addVortexFields() } }
                        .help(L("Works out the velocity gradient on the whole mesh. Large meshes take a few seconds."))
                }
                if work.windows.count > 1 {
                    Toggle("One colour scale for all windows", isOn: Binding(get: { work.sharesRange }, set: { work.sharesRange = $0 }))
                        .disabled(work.fixedRange != nil)
                }
                Toggle("Fixed scale", isOn: Binding(get: { work.fixedRange != nil }, set: { on in
                    work.fixedRange = on ? work.automaticRange : nil
                    minimum = on ? Double(work.automaticRange.lowerBound) : nil
                    maximum = on ? Double(work.automaticRange.upperBound) : nil
                }))
                .help(L("Keeps the scale when another case is opened, so several runs can be compared one after the other."))
                if work.fixedRange != nil {
                    HStack {
                        TextField("Minimum", value: $minimum, format: .number.precision(.significantDigits(1...5)))
                        Text("to")
                        TextField("Maximum", value: $maximum, format: .number.precision(.significantDigits(1...5)))
                        Button("Apply") { if let a = minimum, let b = maximum, a < b { work.fixedRange = Float(a)...Float(b) } }
                            .disabled((minimum ?? 0) >= (maximum ?? 0))
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var planeBox: some View {
        GroupBox("Section planes") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(work.settings.planes.enumerated()), id: \.element.id) { index, plane in
                    planeRow(index, plane)
                    Divider()
                }
                HStack {
                    Button("Add plane", systemImage: "plus") {
                        if work.settings.planes.isEmpty, work.settings.body == .coloured, work.reference?.flow == nil { work.settings.body = .transparent }
                        let used = Set(work.settings.planes.map(\.direction))
                        work.settings.planes.append(ResultsPlane(direction: [.y, .x, .z].first { !used.contains($0) } ?? .free))
                    }
                    .disabled(work.settings.planes.count >= 6)
                    .accessibilityIdentifier("results.addPlane")
                    if work.reference?.flow != nil {
                        Toggle("Whole wind tunnel", isOn: setting(\.showsWholeDomain)).toggleStyle(.checkbox)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private func planeRow(_ index: Int, _ plane: ResultsPlane) -> some View {
        func bind<T>(_ path: WritableKeyPath<ResultsPlane, T>) -> Binding<T> {
            Binding(get: { index < work.settings.planes.count ? work.settings.planes[index][keyPath: path] : plane[keyPath: path] },
                    set: { if index < work.settings.planes.count { work.settings.planes[index][keyPath: path] = $0 } })
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Plane \(index + 1)", isOn: bind(\.isOn)).toggleStyle(.checkbox)
                Picker("Normal", selection: bind(\.direction)) {
                    ForEach(ResultsPlane.Direction.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Button { work.settings.planes.removeAll { $0.id == plane.id } } label: { Image(systemName: "minus.circle").accessibilityLabel(L("Remove plane \(index + 1)")) }
                    .buttonStyle(.borderless)
            }
            HStack {
                Slider(value: bind(\.fraction), in: 0...1) { Text("Position") }.labelsHidden()
                Text(position(of: plane)).font(.caption.monospacedDigit()).frame(width: 74, alignment: .trailing)
                let isPicking = work.pickTarget == .plane(plane.id)
                Button { work.pickTarget = isPicking ? .none : .plane(plane.id) } label: { Image(systemName: isPicking ? "scope" : "dot.scope").accessibilityLabel(L("Place plane \(index + 1) with a click")) }
                    .buttonStyle(.borderless)
                    .help(L("Click a point in the picture; the plane moves there."))
            }
            if plane.direction == .free {
                LabeledContent("Turned") {
                    Slider(value: bind(\.turnDegrees), in: -180...180)
                    Text("\(Int(plane.turnDegrees.rounded()))°").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                }
                LabeledContent("Tilted") {
                    Slider(value: bind(\.tiltDegrees), in: -90...90)
                    Text("\(Int(plane.tiltDegrees.rounded()))°").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                }
            }
        }
    }

    private func position(of plane: ResultsPlane) -> String {
        guard let reference = work.reference else { return "" }
        let box = ResultsScene.region(of: reference, wholeDomain: work.settings.showsWholeDomain)
        return String(format: "%.1f mm", plane.offset(low: box.low, high: box.high) * 1000)
    }

    private var isoBox: some View {
        GroupBox("Iso-surface") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Show where a quantity has one value", isOn: setting(\.isoIsOn)).toggleStyle(.checkbox)
                if work.settings.isoIsOn {
                    Picker("Quantity", selection: Binding(get: { work.settings.isoFieldID }, set: { work.settings.isoFieldID = $0; work.resetIsoValue() })) {
                        ForEach(work.volumeFields) { Text($0.title).tag($0.id) }
                    }
                    if let iso = work.volumeFields.first(where: { $0.id == work.settings.isoFieldID }) {
                        HStack {
                            Slider(value: setting(\.isoValue), in: iso.range) { Text("Value") }.labelsHidden()
                            TextField("Value", value: setting(\.isoValue), format: .number.precision(.significantDigits(1...4))).labelsHidden().frame(width: 76)
                            Text(iso.unit).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var shapeBox: some View {
        GroupBox("Deformation") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Slider(value: Binding(get: { work.deformation }, set: { work.deformation = $0 }), in: 0...1) { Text("Deformation") }.labelsHidden()
                    Button(work.isPlaying ? L("Stop") : L("Play"), systemImage: work.isPlaying ? "stop.fill" : "play.fill") {
                        if !work.isPlaying, work.deformation == 0 { work.deformation = 1 }
                        work.isPlaying.toggle()
                    }
                }
                if let scale = work.windows.first?.shapeScale, work.reference?.isModal != true {
                    Text(String(format: L("Drawn %.3g times larger than calculated, the same in every window."), scale * work.deformation))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Mode shapes have no absolute size.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var readingBox: some View {
        GroupBox("Probes and lines") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    pickButton(L("Set probes"), "scope", .probe)
                    pickButton(L("Draw line A–B"), "line.diagonal", .line)
                }
                if !work.probes.isEmpty || !work.linePoints.isEmpty {
                    Button("Remove probes and line") { work.probes = []; work.linePoints = []; work.pickTarget = .none }
                }
                if work.linePoints.count == 2 {
                    ForEach(0..<2, id: \.self) { end in
                        HStack {
                            Text(end == 0 ? "A" : "B").font(.caption.bold()).frame(width: 14)
                            ForEach(0..<3, id: \.self) { axis in
                                TextField(["X", "Y", "Z"][axis], value: lineCoordinate(end, axis), format: .number.precision(.fractionLength(0...2)))
                                    .textFieldStyle(.roundedBorder)
                            }
                            Text("mm").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Stepper(value: setting(\.extremes), in: 0...10) {
                    Text(work.settings.extremes == 0 ? L("Local extremes: off") : L("Local extremes: \(work.settings.extremes) highest and lowest"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private func pickButton(_ title: String, _ symbol: String, _ target: ResultsWorkspace.PickTarget) -> some View {
        let active = work.pickTarget == target
        return Button(active ? L("Finish") : title, systemImage: active ? "checkmark" : symbol) { work.pickTarget = active ? .none : target }
            .tint(active ? .orange : nil)
            .buttonStyle(.bordered)
    }

    private func setting<T>(_ path: WritableKeyPath<ResultsSceneSettings, T>) -> Binding<T> {
        Binding(get: { work.settings[keyPath: path] }, set: { work.settings[keyPath: path] = $0 })
    }

    private func lineCoordinate(_ end: Int, _ axis: Int) -> Binding<Double> {
        Binding(get: { end < work.linePoints.count ? Double(work.linePoints[end][axis]) * 1000 : 0 },
                set: { if end < work.linePoints.count { work.linePoints[end][axis] = Float($0 / 1000) } })
    }

    // MARK: Readings

    @ViewBuilder
    private var readings: some View {
        if !work.probeRows.isEmpty || work.figure != nil || work.lossFigure != nil {
            HStack(alignment: .top, spacing: 16) {
                if !work.probeRows.isEmpty { probeTable }
                ForEach([work.figure, work.lossFigure].compactMap { $0 }, id: \.title) { figure in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(figure.title).font(.headline)
                            Spacer()
                            PlotExportMenu(figure: figure, name: "line-\(work.field?.id ?? "plot")", directory: model.exportsDirectoryURL(for: .results))
                        }
                        PlotFigureChart(figure: figure)
                    }
                    .frame(minWidth: 320)
                }
            }
            .frame(maxHeight: 210)
        }
    }

    private var probeTable: some View {
        ScrollView {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("Probe")
                    Text("X, Y, Z [mm]")
                    ForEach(work.openSlots) { Text($0.name).lineLimit(1).frame(maxWidth: 130) }
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(work.probeRows) { row in
                    GridRow {
                        Text(verbatim: "\(row.id + 1)")
                        Text(verbatim: String(format: "%.1f, %.1f, %.1f", row.point.x * 1000, row.point.y * 1000, row.point.z * 1000))
                        ForEach(row.values.indices, id: \.self) { k in
                            Text(verbatim: row.values[k].map { String(format: "%.4g %@", $0, work.field?.unit ?? "") } ?? "–")
                        }
                        Button { work.probes.remove(at: row.id) } label: { Image(systemName: "minus.circle").accessibilityLabel(L("Remove probe \(row.id + 1)")) }
                            .buttonStyle(.borderless)
                    }
                    .monospacedDigit()
                }
            }
        }
    }

    // MARK: Export

    private func setCamera(_ preset: ResultsCameraPreset) {
        guard let window = work.windows.first else { return }
        for w in work.windows {
            handles[w.id]?.setCamera(preset, mesh: window.mesh, flowDirection: window.flow?.direction ?? .plusX, upDirection: window.flow?.up)
        }
    }

    /// All windows with their titles and the colour scale, as one picture.
    private func picture() -> NSImage? {
        let shots = work.windows.compactMap { w in handles[w.id]?.scnView.map { (w.title, $0.snapshot()) } }
        guard let first = shots.first, let mesh = work.windows.first?.mesh else { return nil }
        let cell = first.1.size, columns = shots.count > 1 ? 2 : 1, rows = (shots.count + columns - 1) / columns
        let bar = max(34, cell.height * 0.06), foot = max(70, cell.height * 0.12)
        let size = NSSize(width: cell.width * CGFloat(columns), height: (cell.height + bar) * CGFloat(rows) + foot)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let titleFont = NSFont.systemFont(ofSize: bar * 0.45, weight: .semibold)
        for (k, shot) in shots.enumerated() {
            let x = cell.width * CGFloat(k % columns), y = size.height - (cell.height + bar) * CGFloat(k / columns + 1)
            shot.1.draw(in: NSRect(x: x, y: y, width: cell.width, height: cell.height))
            (shot.0 as NSString).draw(in: NSRect(x: x + 10, y: y + cell.height + bar * 0.18, width: cell.width - 20, height: bar * 0.72),
                                      withAttributes: [.font: titleFont, .foregroundColor: NSColor(white: 0.1, alpha: 1)])
        }
        let width = min(size.width * 0.5, 520), left = (size.width - width) / 2
        let table = FieldColormap.table(style: mesh.colormapStyle)
        for (i, c) in table.enumerated() {
            NSColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1).setFill()
            NSRect(x: left + width * CGFloat(i) / CGFloat(table.count), y: foot * 0.40, width: width / CGFloat(table.count) + 1, height: foot * 0.2).fill()
        }
        let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: foot * 0.19), .foregroundColor: NSColor(white: 0.1, alpha: 1)]
        let unit = mesh.scalarUnit.isEmpty ? "" : " [\(mesh.scalarUnit)]"
        for (string, at) in [(String(format: "%.4g", mesh.minScalar), CGFloat(0)), (mesh.scalarLabel + unit, 0.5), (String(format: "%.4g", mesh.maxScalar), 1)] {
            let s = (string as NSString).size(withAttributes: text)
            (string as NSString).draw(at: NSPoint(x: left + (width - s.width) * at, y: foot * 0.08), withAttributes: text)
        }
        image.unlockFocus()
        return image
    }

    private func exportPicture() {
        do {
            guard let image = picture(), let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw PreviewCaptureError.noImage
            }
            let url = try PreviewCapture.resolveOutputURL(suggestedName: "results-\(work.field?.id ?? "view")", ext: "png", exportDirectory: model.exportsDirectoryURL(for: .results),
                                                          panelTitle: L("Export PNG"), contentTypes: [.png])
            try png.write(to: url)
            status = L("PNG saved: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { status = error.localizedDescription }
    }

    private func exportVideo() async {
        isExporting = true
        let wasPlaying = work.isPlaying
        work.isPlaying = false
        let linked = work.cameraLink.isOn
        work.cameraLink.isOn = false
        defer {
            isExporting = false
            work.isPlaying = wasPlaying
            work.cameraLink.isOn = linked
        }
        var frames: [NSImage] = []
        let count = work.hasShapes ? 60 : 120
        let start = work.windows.map { handles[$0.id]?.scnView?.pointOfView?.simdWorldTransform }
        for i in 0..<count {
            let t = Double(i) / Double(count) * 2 * .pi
            for w in work.windows {
                guard let handle = handles[w.id] else { continue }
                if work.hasShapes {
                    let amount = max(work.deformation, 0.05) * w.shapeScale
                    handle.applyScale?(Float(amount * (work.reference?.isModal == true ? sin(t) : (1 - cos(t)) / 2)))
                } else {
                    handle.turn(to: t, up: w.flow?.up)
                }
            }
            await Task.yield()
            SCNTransaction.flush()
            if let image = picture() { frames.append(image) }
        }
        for (w, transform) in zip(work.windows, start) {
            if work.hasShapes { handles[w.id]?.applyScale?(Float(work.deformation * w.shapeScale)) }
            if let transform { handles[w.id]?.scnView?.pointOfView?.simdWorldTransform = transform }
        }
        do {
            let url = try await PreviewCapture.writeMP4(frames: frames, fps: 30, suggestedName: "results-\(work.field?.id ?? "view")", exportDirectory: model.exportsDirectoryURL(for: .results))
            status = L("Video saved: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { status = error.localizedDescription }
    }
}

/// One 3D window with its title.
private struct ResultsWindowView: View {
    let window: ResultsWorkspace.Window
    let work: ResultsWorkspace
    let onHandle: (ResultsPreviewCaptureHandle?) -> Void
    @State private var handle: ResultsPreviewCaptureHandle?

    var body: some View {
        var mesh = window.mesh
        mesh.customMarkers = work.markers(for: window)
        return VStack(alignment: .leading, spacing: 4) {
            Text(window.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).help(window.title)
            ResultsPreviewRepresentable(mesh: mesh, deformationScale: work.deformation * window.shapeScale, flowDirection: window.flow?.direction, upDirection: window.flow?.up,
                                        cameraLink: work.cameraLink, onPick: work.pickTarget == .none ? nil : { work.pick($0) }, captureHandle: $handle)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(work.pickTarget == .none ? Color.secondary.opacity(0.25) : Color.orange, lineWidth: work.pickTarget == .none ? 1 : 2))
                .accessibilityElement()
                .accessibilityLabel("\(window.title): \(ResultsPreviewView.accessibilityDescription(of: mesh))")
                .accessibilityAddTraits(.isImage)
        }
        .frame(minWidth: 240, minHeight: 200)
        .onChange(of: handle.map(ObjectIdentifier.init), initial: true) { _, _ in onHandle(handle) }
        .task(id: work.isPlaying) {
            guard work.isPlaying else { return }
            let begin = Date()
            while !Task.isCancelled {
                let t = Date().timeIntervalSince(begin) * 2 * .pi / 2
                let wave = work.reference?.isModal == true ? sin(t) : (1 - cos(t)) / 2
                handle?.applyScale?(Float(work.deformation * window.shapeScale * wave))
                try? await Task.sleep(for: .milliseconds(33))
            }
            handle?.applyScale?(Float(work.deformation * window.shapeScale))
        }
    }
}

// MARK: - Charts

/// The figure on screen, in the colours of the exported one.
struct PlotFigureChart: View {
    let figure: PlotFigure

    private struct Mark: Identifiable { var id: String; var name: String; var run: Int; var x: Double; var y: Double }

    var body: some View {
        if figure.bars.isEmpty {
            let marks = figure.series.enumerated().flatMap { k, s -> [Mark] in
                var run = 0
                return s.points.enumerated().compactMap { i, p in
                    guard p.y.isFinite else { run += 1; return nil }
                    return Mark(id: "\(k)-\(i)", name: s.name, run: run, x: p.x, y: p.y)
                }
            }
            Chart(marks) { mark in
                LineMark(x: .value(figure.xLabel, mark.x), y: .value(figure.yLabel, mark.y), series: .value("Run", "\(mark.name)-\(mark.run)"))
                    .foregroundStyle(by: .value("Curve", mark.name))
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            .chartForegroundStyleScale(domain: figure.series.map(\.name), range: figure.series.indices.map { Self.color($0) })
            .chartLegend(figure.series.count > 1 ? .visible : .hidden)
            .chartXAxisLabel(figure.xLabel)
            .chartYAxisLabel(figure.yLabel)
            .chartYScale(domain: .automatic(includesZero: false))
        } else {
            Chart(Array(figure.bars.enumerated()), id: \.offset) { _, bar in
                BarMark(x: .value(figure.xLabel, bar.value), y: .value("Name", bar.name))
                    .foregroundStyle(Self.color(0))
                    .annotation(position: .overlay, alignment: bar.value < 0 ? .leading : .trailing) { EmptyView() }
            }
            .chartXAxisLabel(figure.xLabel)
            .frame(height: CGFloat(40 + 26 * figure.bars.count))
        }
    }

    static func color(_ index: Int) -> Color {
        let v = UInt32(PlotFigure.colors[index % PlotFigure.colors.count].dropFirst(), radix: 16) ?? 0
        return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// Saves a chart as vector file or table.
struct PlotExportMenu: View {
    let figure: PlotFigure
    let name: String
    var directory: URL?
    @State private var message: String?

    var body: some View {
        HStack {
            if let message { Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Menu("Export chart") {
                Button("Vector PDF") { save(.pdf) }
                Button("SVG") { save(.svg) }
                Button("Table (CSV)") { save(.csv) }
            }
            .fixedSize()
        }
    }

    private func save(_ format: PlotFigure.Format) {
        do {
            let url = try PreviewCapture.resolveOutputURL(suggestedName: name, ext: format.rawValue, exportDirectory: directory,
                                                          panelTitle: L("Export chart"), contentTypes: [format.type])
            try figure.data(format).write(to: url)
            message = L("Saved: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { message = error.localizedDescription }
    }
}
