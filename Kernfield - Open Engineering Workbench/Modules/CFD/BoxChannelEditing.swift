//
//  BoxChannelEditing.swift
//  Kernfield - Open Engineering Workbench
//
//  UI-independent logic behind the box-channel face editor and the 3D
//  preview: an editor draft that can apply one boundary to several faces
//  (with per-face normal inlet/outlet speeds), per-face validation of the
//  draft, and the face/grid geometry the SceneKit preview draws and picks.
//

import Foundation
import simd

/// Quick choices change only one dimension or cell count. A custom value stays
/// in the settings when the user switches between basic and advanced mode.
enum CFDBoxAxis: Int, CaseIterable, Identifiable {
    case x, y, z

    var id: Int { rawValue }

    var sizeChoices: [Double] {
        switch self {
        case .x: return [20, 100, 200]
        case .y: return [1, 20, 50]
        case .z: return [1, 10, 20]
        }
    }

    var cellChoices: [Int] {
        switch self {
        case .x: return [20, 50, 100]
        case .y: return [1, 10, 20]
        case .z: return [1, 10, 20]
        }
    }

    func size(in settings: CFDBoxChannelSettings) -> Double {
        switch self {
        case .x: return settings.sizeMillimetres.x
        case .y: return settings.sizeMillimetres.y
        case .z: return settings.sizeMillimetres.z
        }
    }

    func cells(in settings: CFDBoxChannelSettings) -> Int {
        switch self {
        case .x: return settings.cellsX
        case .y: return settings.cellsY
        case .z: return settings.cellsZ
        }
    }

    func setSize(_ value: Double, in settings: inout CFDBoxChannelSettings) {
        switch self {
        case .x: settings.sizeMillimetres.x = value
        case .y: settings.sizeMillimetres.y = value
        case .z: settings.sizeMillimetres.z = value
        }
    }

    func setCells(_ value: Int, in settings: inout CFDBoxChannelSettings) {
        switch self {
        case .x: settings.cellsX = value
        case .y: settings.cellsY = value
        case .z: settings.cellsZ = value
        }
    }
}

extension CFDBoxFace {
    var inwardNormal: CFDVector3 { outwardNormal.scaled(-1) }

    /// SceneKit node name of the clickable face quad.
    var sceneNodeName: String { "box-face.\(rawValue)" }

    init?(sceneNodeName name: String) {
        guard name.hasPrefix("box-face.") else { return nil }
        self.init(rawValue: String(name.dropFirst("box-face.".count)))
    }
}

extension Set where Element == CFDBoxFace {
    /// Adds the face, or removes it when it is already selected.
    func toggling(_ face: CFDBoxFace) -> Set<CFDBoxFace> {
        var copy = self
        if copy.contains(face) { copy.remove(face) } else { copy.insert(face) }
        return copy
    }
}

// MARK: - Editor draft

/// What the boundary editor edits for one or more selected faces.
struct CFDBoxBoundaryDraft: Equatable {
    var boundary: CFDBoxFaceBoundary
    /// Inlet/outlet with fixed velocity: the velocity follows each face normal
    /// (into the box for an inlet, out of it for an outlet). This lets one
    /// speed be applied to faces with different orientations.
    var usesNormalSpeed: Bool
    /// Speed along the face normal [m/s] when `usesNormalSpeed` is on.
    var normalSpeed: Double
    /// The selected faces had different boundaries when the editor opened.
    let selectionWasMixed: Bool

    init(settings: CFDBoxChannelSettings, faces: Set<CFDBoxFace>) {
        let sorted = faces.sorted()
        let common = settings.commonBoundary(for: faces)
        selectionWasMixed = common == nil && sorted.count > 1
        boundary = common ?? sorted.first.map(settings.boundary) ?? CFDBoxFaceBoundary(kind: .fixedWall)
        // A mixed selection is overwritten anyway: judge the start value by its source face.
        let normal = Self.normalSpeed(of: boundary, on: selectionWasMixed ? Array(sorted.prefix(1)) : sorted)
        usesNormalSpeed = normal != nil || boundary.velocity.length == 0
        normalSpeed = normal ?? (boundary.velocity.length > 0 ? boundary.velocity.length : 1)
    }

    /// Positive speed if the velocity points along the expected normal of every face.
    private static func normalSpeed(of boundary: CFDBoxFaceBoundary, on faces: [CFDBoxFace]) -> Double? {
        let v = boundary.velocity
        let speed = v.length
        guard speed > 0, !faces.isEmpty else { return nil }
        for face in faces {
            let expected = boundary.kind == .outlet ? face.outwardNormal : face.inwardNormal
            guard abs(v.dot(expected) - speed) <= 1e-9 * max(speed, 1) else { return nil }
        }
        return speed
    }

    /// Changes the kind; a newly chosen opening starts with a normal speed.
    mutating func setKind(_ kind: CFDBoxBoundaryKind) {
        let wasOpening = boundary.kind.isOpening
        boundary.setKind(kind)
        if kind.isOpening, !wasOpening { usesNormalSpeed = true }
    }

    /// Whether the normal-speed field (instead of an X/Y/Z vector) is in use.
    var editsNormalSpeed: Bool {
        boundary.kind.isOpening && boundary.velocityCondition == .fixedValue && usesNormalSpeed
    }

    /// The boundary written to one face.
    func boundary(for face: CFDBoxFace) -> CFDBoxFaceBoundary {
        var result = boundary
        if editsNormalSpeed {
            let normal = boundary.kind == .outlet ? face.outwardNormal : face.inwardNormal
            result.velocity = normal.scaled(normalSpeed)
        }
        result.normalizeConditions()
        return result
    }

    /// Settings with the draft written to all selected faces.
    func applied(to settings: CFDBoxChannelSettings, faces: Set<CFDBoxFace>) -> CFDBoxChannelSettings {
        var copy = settings
        for face in faces { copy.setBoundary(boundary(for: face), for: [face]) }
        return copy
    }

    /// Blocking problems of every selected face after applying the draft.
    func errors(in settings: CFDBoxChannelSettings, faces: Set<CFDBoxFace>) -> [String] {
        let next = applied(to: settings, faces: faces)
        var messages = faces.sorted().flatMap { next.validationErrors(for: $0) }
        if editsNormalSpeed, !(normalSpeed.isFinite && normalSpeed > 0) {
            messages.insert(L("The speed along the face normal must be greater than zero."), at: 0)
        }
        return messages
    }
}

// MARK: - Scene geometry (mm, box from the origin to its size)

struct CFDBoxSceneGeometry {
    /// Most grid lines drawn per axis and face; finer meshes are thinned out.
    static let maximumGridLinesPerAxis = 60

    let size: SIMD3<Double>

    init(settings: CFDBoxChannelSettings) {
        size = SIMD3(
            max(settings.sizeMillimetres.x.isFinite ? settings.sizeMillimetres.x : 1, 1e-3),
            max(settings.sizeMillimetres.y.isFinite ? settings.sizeMillimetres.y : 1, 1e-3),
            max(settings.sizeMillimetres.z.isFinite ? settings.sizeMillimetres.z : 1, 1e-3)
        )
    }

    var center: SIMD3<Double> { size / 2 }
    var span: Double { max(size.x, size.y, size.z) }

    /// The two in-plane axes of a face.
    static func tangentAxes(_ face: CFDBoxFace) -> (Int, Int) {
        switch face.axis {
        case 0: return (1, 2)
        case 1: return (0, 2)
        default: return (0, 1)
        }
    }

    /// Four corners, counter-clockwise when seen from outside the box.
    func corners(of face: CFDBoxFace) -> [SIMD3<Double>] {
        let (u, v) = Self.tangentAxes(face)
        var base = SIMD3<Double>(repeating: 0)
        base[face.axis] = face.isMaxSide ? size[face.axis] : 0
        func point(_ a: Double, _ b: Double) -> SIMD3<Double> {
            var p = base
            p[u] = a * size[u]
            p[v] = b * size[v]
            return p
        }
        let quad = [point(0, 0), point(1, 0), point(1, 1), point(0, 1)]
        let n = SIMD3<Double>(face.outwardNormal.x, face.outwardNormal.y, face.outwardNormal.z)
        let winding = simd_dot(simd_cross(quad[1] - quad[0], quad[2] - quad[0]), n)
        return winding >= 0 ? quad : quad.reversed()
    }

    func center(of face: CFDBoxFace) -> SIMD3<Double> {
        corners(of: face).reduce(SIMD3<Double>(repeating: 0), +) / 4
    }

    /// Every n-th interior cell line so that at most `maxLines` are drawn.
    static func gridStride(cells: Int, maxLines: Int = maximumGridLinesPerAxis) -> Int {
        let interior = max(cells - 1, 0)
        guard interior > maxLines, maxLines > 0 else { return 1 }
        return Int((Double(interior) / Double(maxLines)).rounded(.up))
    }

    /// Interior cell lines on one face for the given cell counts.
    func gridLines(on face: CFDBoxFace, cells: [Int]) -> [(SIMD3<Double>, SIMD3<Double>)] {
        let (u, v) = Self.tangentAxes(face)
        var base = SIMD3<Double>(repeating: 0)
        base[face.axis] = face.isMaxSide ? size[face.axis] : 0
        var lines: [(SIMD3<Double>, SIMD3<Double>)] = []
        for (along, across) in [(u, v), (v, u)] {
            let count = max(cells[along], 1)
            let step = Self.gridStride(cells: count)
            for i in stride(from: step, to: count, by: step) {
                var start = base
                start[along] = size[along] * Double(i) / Double(count)
                var end = start
                end[across] = size[across]
                lines.append((start, end))
            }
        }
        return lines
    }
}
