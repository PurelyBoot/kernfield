import Foundation
import simd

/// Airfoil coordinate files (.dat) in Selig or Lednicer format.
enum AirfoilCoordinates {
    enum Format: Equatable { case selig, lednicer }

    struct Parsed: Equatable {
        var name: String
        var format: Format
        /// Selig order: upper TE → LE → lower TE.
        var points: [SIMD2<Double>]
    }

    enum Failure: LocalizedError {
        case tooFewPoints
        case malformed(Int)
        var errorDescription: String? {
            switch self {
            case .tooFewPoints: return L("The file has too few airfoil coordinates.")
            case .malformed(let line): return L("Line \(line) of the airfoil file is not a coordinate pair.")
            }
        }
    }

    /// Selig: name line, then x y from the upper TE over the LE to the lower TE.
    /// Lednicer: name line, point counts of both surfaces, then upper and
    /// lower surface each from LE to TE. Lines starting with # are comments.
    static func parse(_ text: String) throws -> Parsed {
        var name = ""
        var rows: [SIMD2<Double>] = []
        for (lineIndex, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == ";" }).map(String.init)
            if fields.count >= 2, let x = number(fields[0]), let y = number(fields[1]) {
                rows.append(SIMD2(x, y))
            } else if rows.isEmpty && name.isEmpty {
                name = line
            } else {
                throw Failure.malformed(lineIndex + 1)
            }
        }
        guard let first = rows.first else { throw Failure.tooFewPoints }
        if first.x > 1.5, first.y > 1.5, first.x == first.x.rounded(), first.y == first.y.rounded() {
            let upperCount = Int(first.x), lowerCount = Int(first.y)
            let data = Array(rows.dropFirst())
            guard upperCount >= 2, lowerCount >= 2, data.count >= upperCount + lowerCount else { throw Failure.tooFewPoints }
            let upper = Array(data[0..<upperCount]), lower = Array(data[upperCount..<(upperCount + lowerCount)])
            var points = Array(upper.reversed())
            points += simd_distance(upper[0], lower[0]) < 1e-9 ? Array(lower.dropFirst()) : lower
            return Parsed(name: name, format: .lednicer, points: points)
        }
        guard rows.count >= 5 else { throw Failure.tooFewPoints }
        return Parsed(name: name, format: .selig, points: rows)
    }

    private static func number(_ field: String) -> Double? {
        if let value = Double(field), value.isFinite { return value }
        // Old files write "-.00467".
        let fixed = field.hasPrefix("-.") ? "-0" + field.dropFirst() : field.hasPrefix(".") ? "0" + field : field
        return Double(fixed).flatMap { $0.isFinite ? $0 : nil }
    }

    /// Selig-format text of an outline (any chord; written as given).
    static func seligText(name: String, points: [SIMD2<Double>]) -> String {
        ([name] + points.map { String(format: "%10.6f %10.6f", $0.x, $0.y) }).joined(separator: "\n") + "\n"
    }

    /// Normalises a coordinate loop (leading edge = point farthest from the
    /// trailing-edge midpoint, chord 1 along +x) and splits it at the LE.
    static func normalizedSurfaces(_ input: [SIMD2<Double>]) throws -> (upper: [SIMD2<Double>], lower: [SIMD2<Double>]) {
        var points: [SIMD2<Double>] = []
        for p in input where p.x.isFinite && p.y.isFinite {
            if let last = points.last, simd_distance(last, p) < 1e-12 { continue }
            points.append(p)
        }
        guard points.count >= 5 else { throw Failure.tooFewPoints }
        let te = (points[0] + points[points.count - 1]) / 2
        let le = points.indices.max { simd_distance(points[$0], te) < simd_distance(points[$1], te) }!
        guard le > 0, le < points.count - 1 else { throw Failure.tooFewPoints }
        let chordVector = te - points[le]
        let chord = simd_length(chordVector)
        guard chord > 1e-12 else { throw Failure.tooFewPoints }
        let c = chordVector.x / chord, s = chordVector.y / chord
        let origin = points[le]
        let local = points.map { p -> SIMD2<Double> in
            let d = p - origin
            return SIMD2(d.x * c + d.y * s, -d.x * s + d.y * c) / chord
        }
        var upper = Array(local[0...le].reversed()), lower = Array(local[le...])
        let mean: ([SIMD2<Double>]) -> Double = { $0.reduce(0) { $0 + $1.y } / Double($0.count) }
        if mean(upper) < mean(lower) { swap(&upper, &lower) }
        return (upper, lower)
    }

    /// Surfaces resampled at the chord stations (y interpolated over √x).
    static func resample(_ points: [SIMD2<Double>], stations: [Double]) throws -> AirfoilShape {
        let surfaces = try normalizedSurfaces(points)
        let upper = AirfoilSurfaceFunction(surfaces.upper), lower = AirfoilSurfaceFunction(surfaces.lower)
        var shape = AirfoilShape(upper: stations.map { SIMD2($0, upper($0)) }, lower: stations.map { SIMD2($0, lower($0)) })
        shape.upper[0] = .zero
        shape.lower[0] = .zero
        return shape
    }
}

/// Profiles bundled with the app (Resources/Airfoils, sources and terms in AirfoilSources.md).
/// Ids are stored in documents and never reused (14 was NACA 63-210, dropped).
enum AirfoilLibrary {
    enum Category: String, CaseIterable, Identifiable {
        case motorsport, model, general, reference
        var id: String { rawValue }
        var title: String {
            switch self {
            case .motorsport: return L("High lift / motorsport wing elements")
            case .model: return L("Sailplane / RC")
            case .general: return L("General aviation")
            case .reference: return L("NACA reference coordinates")
            }
        }
    }

    struct Entry: Identifiable, Equatable {
        let id: Int
        let name: String
        let file: String
        let category: Category
        let note: String
    }

    static let entries: [Entry] = [
        Entry(id: 1, name: "Selig S1223", file: "s1223", category: .motorsport, note: "12.1 %, high lift at low Re (Selig & Guglielmo 1997)"),
        Entry(id: 2, name: "Eppler E423", file: "e423", category: .motorsport, note: "12.5 %, high lift"),
        Entry(id: 3, name: "Selig S1210", file: "s1210", category: .motorsport, note: "12 %, high lift"),
        Entry(id: 4, name: "Eppler E387", file: "e387", category: .model, note: "9.1 %, low-Re reference (NASA LTPT)"),
        Entry(id: 5, name: "SD7037", file: "sd7037", category: .model, note: "9.2 %, sailplane / RC"),
        Entry(id: 6, name: "MH 32", file: "mh32", category: .model, note: "8.7 %, RC sailplane (Hepperle)"),
        Entry(id: 7, name: "RG-15", file: "rg15", category: .model, note: "8.9 %, RC sailplane"),
        Entry(id: 8, name: "AG35", file: "ag35", category: .model, note: "8.7 %, Drela AG series"),
        Entry(id: 9, name: "Clark Y", file: "clarky", category: .general, note: "11.7 %, flat bottom"),
        Entry(id: 10, name: "NACA 0012", file: "n0012", category: .reference, note: "Abbott & von Doenhoff"),
        Entry(id: 11, name: "NACA 2412", file: "naca2412", category: .reference, note: "Abbott & von Doenhoff"),
        Entry(id: 12, name: "NACA 23012", file: "naca23012", category: .reference, note: "5-digit"),
        Entry(id: 13, name: "NACA 64-012", file: "n64012", category: .reference, note: "6-series, NASA Langley"),
        Entry(id: 15, name: "NACA 64-210", file: "naca64210", category: .reference, note: "6-series, a = 1.0"),
        Entry(id: 16, name: "NACA 65-210", file: "naca65210", category: .reference, note: "6-series, a = 1.0"),
    ]

    static func entry(id: Int) -> Entry? { entries.first { $0.id == id } }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var points: [Int: [SIMD2<Double>]] = [:]
    }
    private static let cache = Cache()
    private final class BundleToken {}

    static func url(for entry: Entry, in bundle: Bundle = Bundle(for: BundleToken.self)) -> URL? {
        let name = "airfoil-" + entry.file
        return bundle.url(forResource: name, withExtension: "dat", subdirectory: "Airfoils")
            ?? bundle.url(forResource: name, withExtension: "dat", subdirectory: "Resources/Airfoils")
            ?? bundle.url(forResource: name, withExtension: "dat")
    }

    /// Raw coordinates of a bundled profile (Selig order), cached.
    static func coordinates(id: Int) -> [SIMD2<Double>]? {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let points = cache.points[id] { return points }
        guard let entry = entry(id: id), let url = url(for: entry), let text = try? String(contentsOf: url, encoding: .utf8),
              let parsed = try? AirfoilCoordinates.parse(text) else { return nil }
        cache.points[id] = parsed.points
        return parsed.points
    }
}
