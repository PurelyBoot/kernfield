//
//  ResultsScene.swift
//  Kernfield - Open Engineering Workbench
//
//  What the Results module draws: body, section planes, iso-surface, markers.
//

import Foundation
import simd

struct ResultsPlane: Identifiable, Equatable, Sendable {
    enum Direction: Int, CaseIterable, Identifiable, Sendable {
        case x, y, z, free
        var id: Int { rawValue }
        var title: String { [L("X"), L("Y"), L("Z"), L("Free")][rawValue] }
    }

    var id = UUID()
    var isOn = true
    var direction: Direction = .y
    /// Normal of a free plane: turned about Z, then tilted out of the XY plane.
    var turnDegrees = 45.0
    var tiltDegrees = 0.0
    /// Position between the two ends of the shown region, 0…1.
    var fraction = 0.5

    var normal: SIMD3<Float> {
        switch direction {
        case .x: return SIMD3(1, 0, 0)
        case .y: return SIMD3(0, 1, 0)
        case .z: return SIMD3(0, 0, 1)
        case .free:
            let a = Float(turnDegrees * .pi / 180), b = Float(tiltDegrees * .pi / 180)
            return SIMD3(cos(a) * cos(b), sin(a) * cos(b), sin(b))
        }
    }

    /// Smallest and largest position along the normal that still touches the box.
    func reach(low: SIMD3<Float>, high: SIMD3<Float>) -> ClosedRange<Float> {
        let n = normal, middle = simd_dot((low + high) / 2, n), half = simd_dot((high - low) / 2, abs(n))
        return (middle - half)...(middle + half)
    }

    func offset(low: SIMD3<Float>, high: SIMD3<Float>) -> Float {
        let r = reach(low: low, high: high)
        // Exactly on a face the cut would be empty or flicker.
        return r.lowerBound + (r.upperBound - r.lowerBound) * Float(min(0.999, max(0.001, fraction)))
    }

    mutating func pass(through p: SIMD3<Float>, low: SIMD3<Float>, high: SIMD3<Float>) {
        let r = reach(low: low, high: high)
        guard r.upperBound > r.lowerBound else { return }
        fraction = Double(min(1, max(0, (simd_dot(p, normal) - r.lowerBound) / (r.upperBound - r.lowerBound))))
    }
}

/// Everything the user can set; shared by all windows of a comparison.
struct ResultsSceneSettings: Equatable, Sendable {
    enum Body: Int, CaseIterable, Identifiable, Sendable {
        case coloured, transparent, hidden
        var id: Int { rawValue }
        var title: String { [L("Coloured"), L("Transparent"), L("Hidden")][rawValue] }
    }

    var fieldID = ""
    var body: Body = .coloured
    var planes: [ResultsPlane] = []
    var isoIsOn = false
    var isoFieldID = ""
    var isoValue: Float = 0
    /// Flow around a body fills the whole tunnel; near the body is where it matters.
    var showsWholeDomain = false
    /// Number of local minima and maxima to label, 0 = none.
    var extremes = 0
}

enum ResultsScene {
    /// Region the planes and the camera refer to.
    static func region(of dataset: ResultsDataset, wholeDomain: Bool) -> (low: SIMD3<Float>, high: SIMD3<Float>) {
        let body = dataset.surface.points.isEmpty ? dataset.volume.map { ($0.low, $0.high) } ?? (.zero, .zero) : dataset.surface.bounds
        guard dataset.flow != nil, let volume = dataset.volume else { return body }
        if wholeDomain { return (volume.low, volume.high) }
        var low = body.0, high = body.1
        let size = (high - low).max()
        low -= size * 0.6
        high += size * 0.6
        // The wake is worth more room than the inflow.
        if let flow = dataset.flow {
            let axis = flow.direction.axis
            if flow.direction.sign > 0 { high[axis] += size * 0.9 } else { low[axis] -= size * 0.9 }
        }
        return (simd_max(low, volume.low), simd_min(high, volume.high))
    }

    /// What one window shows, still without a colour scale.
    struct Drawing: Sendable {
        var body: Piece?
        var sheets: [Piece] = []
        var fieldTitle = ""
        var fieldUnit = ""
        var style = FieldColormapStyle.sequential
        /// Own range of the field, before windows agree on one.
        var range: ClosedRange<Float> = 0...1
        var frame: [SIMD3<Float>] = []

        struct Piece: Sendable {
            var points: [SIMD3<Float>]
            var indices: [UInt32]
            var values: [Float]
            var shape: [SIMD3<Float>]?
        }
    }

    static func drawing(_ dataset: ResultsDataset, state stateIndex: Int, settings: ResultsSceneSettings) -> Drawing {
        var out = Drawing()
        guard dataset.states.indices.contains(stateIndex) else { return out }
        let state = dataset.states[stateIndex]
        let field = state.fields.first { $0.id == settings.fieldID } ?? state.fields.first
        out.fieldTitle = field?.title ?? ""
        out.fieldUnit = field?.unit ?? ""
        out.style = field?.style ?? .sequential
        let onBody = state.surfaceFields.first { $0.id == field?.id }
        let inVolume = state.volumeFields.first { $0.id == field?.id }
        // Speeds at the wall are zero, so the body itself has no such field.
        out.range = (settings.body == .coloured ? onBody?.range : nil) ?? inVolume?.range ?? onBody?.range ?? 0...1
        if let onBody, let inVolume, !settings.planes.filter(\.isOn).isEmpty || settings.isoIsOn {
            out.range = min(onBody.range.lowerBound, inVolume.range.lowerBound)...max(onBody.range.upperBound, inVolume.range.upperBound)
        }
        let box = region(of: dataset, wholeDomain: settings.showsWholeDomain)
        out.frame = settings.showsWholeDomain ? [box.low, box.high] : [dataset.surface.bounds.low, dataset.surface.bounds.high]
        if settings.body != .hidden, !dataset.surface.points.isEmpty {
            out.body = Drawing.Piece(points: dataset.surface.points, indices: dataset.surface.indices, values: onBody?.values ?? [], shape: state.surfaceShape)
        }
        guard let volume = dataset.volume else { return out }
        func sheet(_ contour: FieldVolume.Contour) -> Drawing.Piece {
            let points = contour.positions(volume.points)
            var indices = contour.triangles
            if dataset.flow != nil, !settings.showsWholeDomain {
                let inside = points.map { all($0 .>= box.low) && all($0 .<= box.high) }
                indices = stride(from: 0, to: indices.count, by: 3).flatMap { t -> [UInt32] in
                    let own = [indices[t], indices[t + 1], indices[t + 2]]
                    return own.contains { inside[Int($0)] } ? own : []
                }
            }
            let shape = state.volumeShape.map { s in
                contour.corners.map { s[Int($0.0)] * (1 - $0.2) + s[Int($0.1)] * $0.2 }
            }
            return compact(.init(points: points, indices: indices, values: inVolume.map { contour.values($0.values) } ?? [], shape: shape))
        }
        for plane in settings.planes where plane.isOn {
            let n = plane.normal
            out.sheets.append(sheet(volume.plane(through: n * plane.offset(low: box.low, high: box.high), normal: n)))
        }
        if settings.isoIsOn, let iso = state.volumeFields.first(where: { $0.id == settings.isoFieldID }) {
            out.sheets.append(sheet(volume.contour(level: iso.values.map { $0 - settings.isoValue })))
        }
        return out
    }

    /// Drops points no triangle uses.
    private static func compact(_ piece: Drawing.Piece) -> Drawing.Piece {
        var newIndex = [Int32](repeating: -1, count: piece.points.count)
        var used: [Int] = []
        let indices = piece.indices.map { old -> UInt32 in
            if newIndex[Int(old)] < 0 { newIndex[Int(old)] = Int32(used.count); used.append(Int(old)) }
            return UInt32(newIndex[Int(old)])
        }
        return .init(points: used.map { piece.points[$0] }, indices: indices, values: piece.values.isEmpty ? [] : used.map { piece.values[$0] },
                     shape: piece.shape.map { s in used.map { s[$0] } })
    }

    // MARK: Comparing

    /// Replaces the values by "other minus this", sampled at the same places.
    /// Where the other result has nothing, the value is NaN and drawn grey.
    static func difference(_ drawing: Drawing, of reference: ResultsDataset, to other: ResultsDataset, state: Int, fieldID: String) -> Drawing {
        var out = drawing
        out.style = .diverging
        out.fieldTitle = L("Difference: \(drawing.fieldTitle)")
        guard other.states.indices.contains(state) else { return out }
        let probe = ResultsProbe(other, state: state)
        func apply(_ piece: Drawing.Piece, onBody: Bool) -> Drawing.Piece {
            guard !piece.values.isEmpty else { return piece }
            var p = piece
            let b = probe.values(at: piece.points, fieldID: fieldID, onBody: onBody)
            p.values = zip(piece.values, b).map { a, b in b.map { $0 - a } ?? .nan }
            return p
        }
        out.body = drawing.body.map { apply($0, onBody: true) }
        out.sheets = drawing.sheets.map { apply($0, onBody: false) }
        let all = ([out.body].compactMap { $0 } + out.sheets).flatMap(\.values)
        out.range = ResultsField.robustRange(all, style: .diverging)
        return out
    }

    /// One scale for all windows.
    static func commonRange(_ drawings: [Drawing]) -> ClosedRange<Float>? {
        guard let first = drawings.first?.range else { return nil }
        return drawings.dropFirst().reduce(first) { min($0.lowerBound, $1.range.lowerBound)...max($0.upperBound, $1.range.upperBound) }
    }

    /// Colours a drawing for the viewer.
    static func mesh(_ drawing: Drawing, range: ClosedRange<Float>, settings: ResultsSceneSettings, frame: [SIMD3<Float>]? = nil) -> ResultsMeshData {
        func colored(_ piece: Drawing.Piece) -> ResultsMeshData {
            ResultsMeshData(vertices: piece.points, displacements: piece.shape, scalars: piece.values, indices: piece.indices,
                            scalarLabel: drawing.fieldTitle, scalarUnit: drawing.fieldUnit,
                            minScalar: range.lowerBound, maxScalar: range.upperBound, colormapStyle: drawing.style)
        }
        var mesh = drawing.body.map(colored) ?? .empty(label: drawing.fieldTitle, unit: drawing.fieldUnit)
        if settings.body == .transparent || mesh.scalars.count != mesh.vertices.count {
            mesh.claySurface = true
            mesh.scalars = [Float](repeating: 0, count: mesh.vertices.count)
            mesh.shellOpacity = settings.body == .transparent ? 0.25 : 1
        }
        mesh.minScalar = range.lowerBound
        mesh.maxScalar = range.upperBound
        mesh.colormapStyle = drawing.style
        mesh.overlayMeshes = drawing.sheets.filter { !$0.indices.isEmpty && $0.values.count == $0.points.count }.map(colored)
        mesh.framingBox = frame ?? drawing.frame
        return mesh
    }

    // MARK: Local extremes

    /// Peaks and troughs that stand out from their surroundings, largest first.
    static func extremes(_ drawing: Drawing, count: Int, bodyIsColoured: Bool) -> [FieldExtremumMarker] {
        guard count > 0 else { return [] }
        let pieces = drawing.sheets + (bodyIsColoured ? [drawing.body].compactMap { $0 } : [])
        let size = pieces.flatMap(\.points).reduce((SIMD3<Float>(repeating: .infinity), SIMD3<Float>(repeating: -.infinity))) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
        let apart = simd_distance(size.0, size.1) * 0.06
        var out: [FieldExtremumMarker] = []
        for sign in [Float(1), -1] {
            var candidates: [(value: Float, position: SIMD3<Float>)] = []
            for piece in pieces where piece.values.count == piece.points.count {
                var isTop = piece.values.map(\.isFinite), used = [Bool](repeating: false, count: piece.points.count)
                for t in stride(from: 0, to: piece.indices.count, by: 3) {
                    for k in 0..<3 {
                        let a = Int(piece.indices[t + k]), b = Int(piece.indices[t + (k + 1) % 3])
                        used[a] = true
                        let va = piece.values[a] * sign, vb = piece.values[b] * sign
                        if va < vb { isTop[a] = false } else if vb < va { isTop[b] = false }
                    }
                }
                for i in isTop.indices where isTop[i] && used[i] { candidates.append((piece.values[i], piece.points[i])) }
            }
            candidates.sort { $0.value * sign > $1.value * sign }
            var kept: [SIMD3<Float>] = []
            for candidate in candidates.prefix(20_000) {
                if kept.count >= count { break }
                guard kept.allSatisfy({ simd_distance($0, candidate.position) > apart }) else { continue }
                kept.append(candidate.position)
                out.append(FieldExtremumMarker(kind: sign > 0 ? .max : .min, position: candidate.position, value: candidate.value,
                                               quantityLabel: drawing.fieldTitle, unit: drawing.fieldUnit))
            }
        }
        return out
    }
}

/// Reads values of one state at any point: inside the volume, else on the body.
struct ResultsProbe {
    private let dataset: ResultsDataset
    private let state: ResultsState
    private let reach: Float
    private let surface: FieldSurfaceSampler?

    init(_ dataset: ResultsDataset, state: Int) {
        self.dataset = dataset
        self.state = dataset.states[state]
        let b = dataset.surface.bounds
        reach = simd_distance(b.low, b.high) * 0.01
        surface = FieldSurfaceSampler(dataset.surface)
    }

    /// - Parameter onBody: the points lie on a body surface, so its values count first.
    func values(at points: [SIMD3<Float>], fieldID: String, onBody: Bool) -> [Float?] {
        values(at: points, fieldIDs: [fieldID], onBody: onBody)[0]
    }

    /// One row per field.
    func values(at points: [SIMD3<Float>], fieldIDs: [String], onBody: Bool) -> [[Float?]] {
        let skin = points.map { p in onBody || dataset.volume == nil ? surface?.locate(p, within: reach) : nil }
        let open = points.indices.filter { skin[$0] == nil }
        let inside = dataset.volume?.locate(open.map { points[$0] }) ?? open.map { _ in nil }
        var volume = [FieldVolume.Location?](repeating: nil, count: points.count)
        for (k, i) in open.enumerated() { volume[i] = inside[k] }
        // Points on the smooth shape of a voxel part lie just outside its mesh.
        let late = points.indices.map { i in
            skin[i] ?? (volume[i] == nil && !onBody && dataset.flow == nil ? surface?.locate(points[i], within: reach) : nil)
        }
        return fieldIDs.map { id in
            let v = state.volumeFields.first { $0.id == id }?.values
            let s = state.surfaceFields.first { $0.id == id }?.values
            return points.indices.map { i in
                if let place = late[i], let s { return place.value(s) }
                if let place = volume[i], let v { return place.value(v) }
                return nil
            }
        }
    }
}
