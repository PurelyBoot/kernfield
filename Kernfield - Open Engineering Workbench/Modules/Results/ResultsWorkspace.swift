//
//  ResultsWorkspace.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Observation
import simd

/// Open results, what is shown of them, and the prepared pictures.
@MainActor @Observable
final class ResultsWorkspace {
    enum Comparison: Int, CaseIterable, Identifiable {
        case sideBySide, difference, overlay
        var id: Int { rawValue }
        var title: String { [L("Side by side"), L("Difference"), L("Overlaid")][rawValue] }
    }

    struct Slot: Identifiable {
        var id = UUID()
        var path = ""
        var state = 0
        var dataset: ResultsDataset?
        var progress: Double?
        var error: String?
        var name: String { dataset?.source.name ?? URL(fileURLWithPath: path).lastPathComponent }
    }

    struct Window: Identifiable, Equatable {
        var id: UUID
        var title: String
        var mesh: ResultsMeshData
        var flow: ResultsDataset.Flow?
        /// Factor of the shapes at full deformation.
        var shapeScale: Double = 0
    }

    struct ProbeRow: Identifiable, Equatable {
        var id: Int
        var point: SIMD3<Float>
        /// One value per open result.
        var values: [Float?]
    }

    enum PickTarget: Equatable { case none, probe, line, plane(UUID) }

    static let maximumSlots = 4

    var sources: [ResultsSource] = []
    private(set) var slots: [Slot] = [Slot()]
    var comparison = Comparison.sideBySide { didSet { if comparison != oldValue { refresh() } } }
    var settings = ResultsSceneSettings() { didSet { if settings != oldValue { refresh() } } }
    /// All windows use one colour scale.
    var sharesRange = true { didSet { refresh() } }
    /// Fixed scale; stays when another result is opened.
    var fixedRange: ClosedRange<Float>? { didSet { if fixedRange != oldValue { refresh() } } }
    var deformation = 0.0
    var isPlaying = false
    var probes: [SIMD3<Float>] = [] { didSet { refreshReadings() } }
    var linePoints: [SIMD3<Float>] = [] { didSet { refreshReadings() } }
    var pickTarget = PickTarget.none

    private(set) var windows: [Window] = []
    private(set) var isBuilding = false
    private(set) var automaticRange: ClosedRange<Float> = 0...1
    private(set) var probeRows: [ProbeRow] = []
    private(set) var figure: PlotFigure?

    @ObservationIgnored let cameraLink = ResultsCameraLink()
    @ObservationIgnored private var isOutdated = false
    @ObservationIgnored private var readingGeneration = 0

    var openSlots: [Slot] { slots.filter { $0.dataset != nil } }
    var reference: ResultsDataset? { openSlots.first?.dataset }

    /// Fields every open result has, so that a comparison is always possible.
    var availableFields: [ResultsField] {
        let open = openSlots.compactMap { slot in slot.dataset.flatMap { d in d.states.indices.contains(slot.state) ? d.states[slot.state].fields : nil } }
        guard let first = open.first else { return [] }
        return first.filter { field in open.dropFirst().allSatisfy { $0.contains { $0.id == field.id } } }
    }
    var volumeFields: [ResultsField] {
        guard let slot = openSlots.first, let d = slot.dataset, d.states.indices.contains(slot.state) else { return [] }
        let shared = Set(availableFields.map(\.id))
        return d.states[slot.state].volumeFields.filter { shared.contains($0.id) }
    }
    var field: ResultsField? { availableFields.first { $0.id == settings.fieldID } ?? availableFields.first }
    var hasVolume: Bool { reference?.volume != nil }
    var hasShapes: Bool { windows.contains { $0.shapeScale > 0 } }
    /// Shown with the loss field: where along the flow the power goes.
    var lossFigure: PlotFigure? {
        guard field?.id == "loss" else { return nil }
        let curves = openSlots.compactMap { slot in slot.dataset.flatMap { d in d.lostPower.isEmpty ? nil : PlotFigure.Series(name: slot.name, points: d.lostPower) } }
        return curves.isEmpty ? nil : PlotFigure(title: L("Power lost along the flow"), xLabel: L("Position along the flow [mm]"), yLabel: L("Lost power [W]"), series: curves)
    }
    /// Vorticity can be worked out for every flow volume.
    var canAddVortexFields: Bool {
        openSlots.contains { $0.dataset?.flow != nil && $0.dataset?.volume != nil && $0.dataset?.states.first.map { s in s.volumeFields.contains { $0.id == "Ux" } && !s.volumeFields.contains { $0.id == "Q" } } == true }
    }

    // MARK: Opening

    func rescan(roots: [URL], paths: [String]) async {
        sources = await Task.detached(priority: .userInitiated) { ResultsSource.find(roots: roots, paths: paths) }.value
    }

    func addSource(at path: String) async {
        guard !sources.contains(where: { $0.path == path }) else { return }
        let found = await Task.detached(priority: .userInitiated) { ResultsSource.find(roots: [], paths: [path]) }.value
        sources += found.filter { new in !sources.contains { $0.path == new.path } }
    }

    func addSlot() { if slots.count < Self.maximumSlots { slots.append(Slot()) } }

    func removeSlot(_ id: UUID) {
        guard slots.count > 1 else { return }
        slots.removeAll { $0.id == id }
        refresh()
    }

    func setState(_ index: Int, of id: UUID) {
        guard let k = slots.firstIndex(where: { $0.id == id }) else { return }
        slots[k].state = index
        refresh()
    }

    func open(_ path: String, in id: UUID) async {
        guard let k = slots.firstIndex(where: { $0.id == id }) else { return }
        slots[k] = Slot(id: id, path: path)
        refresh()
        guard let source = sources.first(where: { $0.path == path }) else { return }
        slots[k].progress = 0
        // The same case twice (two load cases side by side) shares its data.
        if let known = slots.first(where: { $0.path == path && $0.dataset != nil })?.dataset {
            finish(id, path: path, .success(known))
            return
        }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<ResultsDataset, Error> in
            Result {
                try ResultsDataset.load(source) { progress in
                    Task { @MainActor [weak self] in self?.report(progress, id: id, path: path) }
                }
            }
        }.value
        finish(id, path: path, result)
    }

    func reload(_ id: UUID) async {
        guard let slot = slots.first(where: { $0.id == id }), !slot.path.isEmpty else { return }
        await open(slot.path, in: id)
    }

    private func report(_ progress: Double, id: UUID, path: String) {
        guard let k = slots.firstIndex(where: { $0.id == id && $0.path == path }), slots[k].dataset == nil, slots[k].error == nil else { return }
        slots[k].progress = progress
    }

    private func finish(_ id: UUID, path: String, _ result: Result<ResultsDataset, Error>) {
        // Another case may have been chosen in the meantime.
        guard let k = slots.firstIndex(where: { $0.id == id && $0.path == path }) else { return }
        slots[k].progress = nil
        switch result {
        case .success(let dataset): slots[k].dataset = dataset
        case .failure(let error): slots[k].error = error.localizedDescription
        }
        if !availableFields.contains(where: { $0.id == settings.fieldID }) { settings.fieldID = availableFields.first?.id ?? "" }
        if !volumeFields.contains(where: { $0.id == settings.isoFieldID }) {
            settings.isoFieldID = volumeFields.first?.id ?? ""
            resetIsoValue()
        }
        refresh()
    }

    func addVortexFields() async {
        for slot in openSlots where slot.dataset?.flow != nil {
            guard let dataset = slot.dataset else { continue }
            let extended = await Task.detached(priority: .userInitiated) {
                var d = dataset
                d.addVortexFields()
                return d
            }.value
            if let k = slots.firstIndex(where: { $0.id == slot.id && $0.path == slot.path }) { slots[k].dataset = extended }
        }
        if volumeFields.contains(where: { $0.id == "Q" }) {
            settings.isoFieldID = "Q"
            resetIsoValue()
        }
        refresh()
    }

    func resetIsoValue() {
        guard let iso = volumeFields.first(where: { $0.id == settings.isoFieldID }) else { return }
        // Vortex cores are the positive part of Q.
        settings.isoValue = iso.id == "Q" ? iso.range.upperBound * 0.2 : (iso.range.lowerBound + iso.range.upperBound) / 2
    }

    // MARK: Drawing

    /// Only the latest settings are drawn while a slider moves.
    func refresh() {
        isOutdated = true
        guard !isBuilding else { return }
        isBuilding = true
        Task {
            while isOutdated {
                isOutdated = false
                await build()
            }
            isBuilding = false
            refreshReadings()
        }
    }

    private func build() async {
        let open = openSlots, settings = settings, comparison = open.count > 1 ? comparison : .sideBySide
        let sharesRange = sharesRange, fixedRange = fixedRange
        let fieldID = field?.id ?? ""
        guard !open.isEmpty else { windows = []; return }
        let inputs = open.map { (id: $0.id, name: $0.name, state: $0.state, dataset: $0.dataset!) }
        let built = await Task.detached(priority: .userInitiated) { () -> ([Window], ClosedRange<Float>) in
            Self.windows(inputs, settings: settings, fieldID: fieldID, comparison: comparison, sharesRange: sharesRange, fixedRange: fixedRange)
        }.value
        windows = built.0
        automaticRange = built.1
    }

    typealias Input = (id: UUID, name: String, state: Int, dataset: ResultsDataset)

    nonisolated static func windows(_ inputs: [Input], settings: ResultsSceneSettings, fieldID: String, comparison: Comparison,
                                    sharesRange: Bool, fixedRange: ClosedRange<Float>?) -> ([Window], ClosedRange<Float>) {
        var settings = settings
        settings.fieldID = fieldID
        guard let first = inputs.first else { return ([], 0...1) }
        func title(_ input: Input) -> String {
            input.dataset.states.count > 1 ? "\(input.name) · \(input.dataset.states[min(input.state, input.dataset.states.count - 1)].name)" : input.name
        }
        /// Same factor for all, so shapes can be compared by eye.
        let largest = inputs.compactMap { i in i.dataset.states.indices.contains(i.state) ? i.dataset.states[i.state].surfaceShape?.map(simd_length).max() : nil }.max() ?? 0
        let size = simd_distance(first.dataset.surface.bounds.low, first.dataset.surface.bounds.high)
        let shapeScale = largest > 0 ? Double(size * 0.08 / largest) : 0
        func window(_ input: Input, _ title: String, _ drawing: ResultsScene.Drawing, _ range: ClosedRange<Float>, frame: [SIMD3<Float>]) -> Window {
            var mesh = ResultsScene.mesh(drawing, range: range, settings: settings, frame: frame)
            mesh.customMarkers = settings.extremes > 0 ? ResultsScene.extremes(drawing, count: settings.extremes, bodyIsColoured: !mesh.claySurface) : []
            let hasShape = input.dataset.states.indices.contains(input.state) && input.dataset.states[input.state].surfaceShape != nil
            return Window(id: input.id, title: title, mesh: mesh, flow: input.dataset.flow, shapeScale: hasShape ? shapeScale : 0)
        }

        switch comparison {
        case .sideBySide, .overlay:
            let shown = comparison == .overlay ? [first] : inputs
            let drawings = shown.map { ResultsScene.drawing($0.dataset, state: $0.state, settings: settings) }
            let common = ResultsScene.commonRange(drawings) ?? 0...1
            let frame = joined(drawings.map(\.frame))
            var windows = zip(shown, drawings).map { input, drawing in
                window(input, title(input), drawing, fixedRange ?? (sharesRange ? common : drawing.range), frame: frame)
            }
            if comparison == .overlay {
                for (k, other) in inputs.dropFirst().enumerated() {
                    var body = ResultsMeshData.empty()
                    body.vertices = other.dataset.surface.points
                    body.indices = other.dataset.surface.indices
                    body.scalars = [Float](repeating: 0, count: body.vertices.count)
                    body.claySurface = true
                    body.shellOpacity = 0.35
                    body.clayColor = overlayColors[k % overlayColors.count]
                    body.displacements = other.dataset.states.indices.contains(other.state) ? other.dataset.states[other.state].surfaceShape : nil
                    windows[0].mesh.overlayMeshes.append(body)
                }
                windows[0].title = inputs.map(title).joined(separator: " + ")
            }
            return (windows, common)
        case .difference:
            let base = ResultsScene.drawing(first.dataset, state: first.state, settings: settings)
            let drawings = inputs.dropFirst().map { other in
                ResultsScene.difference(base, of: first.dataset, to: other.dataset, state: other.state, fieldID: fieldID)
            }
            let common = ResultsScene.commonRange(drawings) ?? 0...1
            let windows = zip(inputs.dropFirst(), drawings).map { other, drawing -> Window in
                var w = window(first, L("\(title(other)) minus \(title(first))"), drawing, fixedRange ?? (sharesRange ? common : drawing.range), frame: base.frame)
                w.id = other.id
                return w
            }
            return (windows, common)
        }
    }

    nonisolated static let overlayColors: [SIMD3<Float>] = [SIMD3(0.96, 0.45, 0.19), SIMD3(0.42, 0.30, 0.89), SIMD3(0, 0.72, 0.58)]

    nonisolated private static func joined(_ frames: [[SIMD3<Float>]]) -> [SIMD3<Float>] {
        let full = frames.filter { $0.count == 2 }
        guard let first = full.first else { return [] }
        return full.dropFirst().reduce(first) { [simd_min($0[0], $1[0]), simd_max($0[1], $1[1])] }
    }

    // MARK: Probes and lines

    func pick(_ point: SIMD3<Float>) {
        switch pickTarget {
        case .none: break
        case .probe: probes.append(point)
        case .line:
            linePoints = linePoints.count == 1 ? [linePoints[0], point] : [point]
            if linePoints.count == 2 { pickTarget = .none }
        case .plane(let id):
            guard let k = settings.planes.firstIndex(where: { $0.id == id }), let reference else { return }
            let box = ResultsScene.region(of: reference, wholeDomain: settings.showsWholeDomain)
            settings.planes[k].pass(through: point, low: box.low, high: box.high)
            pickTarget = .none
        }
    }

    private func refreshReadings() {
        readingGeneration += 1
        let generation = readingGeneration
        let inputs = openSlots.map { (name: $0.name, state: $0.state, dataset: $0.dataset!) }
        let probes = probes, line = linePoints, field = field
        guard let field, !inputs.isEmpty, !probes.isEmpty || line.count == 2 else {
            probeRows = []
            figure = nil
            return
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> ([ProbeRow], PlotFigure?) in
                let steps = line.count == 2 ? 400 : 0
                let along = (0..<steps).map { line[0] + (line[1] - line[0]) * (Float($0) / Float(steps - 1)) }
                let all = inputs.map { input in
                    input.dataset.states.indices.contains(input.state)
                        ? ResultsProbe(input.dataset, state: input.state).values(at: probes + along, fieldID: field.id, onBody: false)
                        : [Float?](repeating: nil, count: probes.count + along.count)
                }
                let rows = probes.indices.map { p in ProbeRow(id: p, point: probes[p], values: all.map { $0[p] }) }
                guard steps > 0 else { return (rows, nil) }
                let length = Double(simd_distance(line[0], line[1])) * 1000
                let unit = field.unit.isEmpty ? "–" : field.unit
                let figure = PlotFigure(title: L("\(field.title) along a line"), xLabel: L("Distance [mm]"), yLabel: "\(field.title) [\(unit)]",
                                        series: zip(inputs, all).map { input, values in
                                            let name = input.dataset.states.count > 1 ? "\(input.name) · \(input.dataset.states[input.state].name)" : input.name
                                            return .init(name: name, points: (0..<steps).map { k in
                                                SIMD2(length * Double(k) / Double(steps - 1), values[probes.count + k].map(Double.init) ?? .nan)
                                            })
                                        })
                return (rows, figure)
            }.value
            guard generation == readingGeneration else { return }
            probeRows = result.0
            figure = result.1
        }
    }

    /// Labels of one window: local extremes, probes and the ends of the line.
    func markers(for window: Window) -> [FieldExtremumMarker] {
        var out = window.mesh.customMarkers ?? []
        let column = openSlots.firstIndex { $0.id == window.id }
        for row in probeRows {
            var value = column.flatMap { $0 < row.values.count ? row.values[$0] : nil } ?? .nan
            if comparison == .difference, openSlots.count > 1 { value -= row.values.first.flatMap { $0 } ?? .nan }
            out.append(FieldExtremumMarker(kind: .probe, position: row.point, value: value, quantityLabel: "", unit: field?.unit ?? "", name: "\(row.id + 1):"))
        }
        for (k, point) in linePoints.enumerated() {
            out.append(FieldExtremumMarker(kind: .probe, position: point, value: .nan, quantityLabel: "", unit: "", name: k == 0 ? "A" : "B"))
        }
        return out
    }
}
