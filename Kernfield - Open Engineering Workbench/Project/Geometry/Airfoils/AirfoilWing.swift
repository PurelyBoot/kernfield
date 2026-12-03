import Foundation
import simd

/// Straight wing panel lofted from an airfoil sketch (root) to a tip section
/// derived from it. Loft parameters: `offset` = span along the sketch normal,
/// `taper` = tip/root chord, `sweep` = leading-edge sweep (°), `dihedral` (°)
/// and `twist` (° at the tip, nose-up positive, about its quarter chord).
enum AirfoilWing {
    struct Section: Equatable {
        /// Outline in sketch coordinates (upper TE → LE → lower TE).
        var outline: [SIMD2<Double>]
        var leadingEdgeIndex: Int
        var sharp: Bool
        /// Distance from the root sketch plane along its normal.
        var normalOffset: Double
    }

    static let defaultParameters: [String: Double] = ["offset": 300, "taper": 1, "sweep": 0, "dihedral": 0, "twist": 0]

    /// Feature parameters of the tip airfoil.
    static func tipParameters(root: [String: Double], loft: [String: Double]) -> [String: Double] {
        var tip = root
        let span = loft["offset"] ?? 300
        let chord = (root["chord"] ?? 100) * max(0.01, loft["taper"] ?? 1)
        let angle = root["angle"] ?? 0, twisted = angle + (loft["twist"] ?? 0)
        let rootLE = SIMD2(root["x"] ?? 0, root["y"] ?? 0)
        let leading = rootLE + SIMD2(span * tan((loft["sweep"] ?? 0) * .pi / 180), span * tan((loft["dihedral"] ?? 0) * .pi / 180))
        func quarterChord(_ degrees: Double) -> SIMD2<Double> {
            let a = -degrees * .pi / 180
            return 0.25 * chord * SIMD2(cos(a), sin(a))
        }
        let le = leading + quarterChord(angle) - quarterChord(twisted)
        tip["chord"] = chord
        tip["angle"] = twisted
        tip["x"] = le.x
        tip["y"] = le.y
        return tip
    }

    static func sections(root: CADFeature, loft: CADFeature) throws -> (root: Section, tip: Section) {
        let span = loft.parameters["offset"] ?? 300
        guard span.isFinite, span > 0 else { throw AirfoilGenerator.Failure.invalidParameters(L("The wing span must be positive.")) }
        var tip = root
        tip.parameters = tipParameters(root: root.parameters, loft: loft.parameters)
        let sharp = root.parameters["closedTE"] != 0
        let leading = CADNACAProfile.leadingEdgeIndex(root)
        let rootOutline = CADNACAProfile.outline(of: root), tipOutline = CADNACAProfile.outline(of: tip)
        guard rootOutline.count > leading + 1, tipOutline.count == rootOutline.count else {
            throw AirfoilGenerator.Failure.invalidParameters(L("The wing needs a valid root profile."))
        }
        return (Section(outline: rootOutline, leadingEdgeIndex: leading, sharp: sharp, normalOffset: 0),
                Section(outline: tipOutline, leadingEdgeIndex: leading, sharp: sharp, normalOffset: span))
    }
}
