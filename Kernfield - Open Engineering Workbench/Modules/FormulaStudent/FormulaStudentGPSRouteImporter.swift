import Foundation

enum FormulaStudentGPSRouteError: LocalizedError {
    case unsupportedFile
    case noCoordinates

    var errorDescription: String? {
        switch self {
        case .unsupportedFile: L("Choose a GPX or CSV route file.")
        case .noCoordinates: L("No usable latitude/longitude pairs were found in this route.")
        }
    }
}

enum FormulaStudentGPSRouteImporter {
    static func load(from url: URL) throws -> [FormulaStudentTrackSample] {
        let ext = url.pathExtension.lowercased()
        let coordinates: [(Double, Double)]
        if ext == "gpx" {
            let parser = GPXCoordinateParser()
            let xml = XMLParser(contentsOf: url)
            xml?.delegate = parser
            guard xml?.parse() == true else { throw FormulaStudentGPSRouteError.noCoordinates }
            coordinates = parser.coordinates
        } else if ext == "csv" || ext == "txt" {
            coordinates = try parseCSV(String(contentsOf: url, encoding: .utf8))
        } else {
            throw FormulaStudentGPSRouteError.unsupportedFile
        }
        return curvatureProfile(coordinates)
    }

    static func curvatureProfile(_ coordinates: [(Double, Double)]) -> [FormulaStudentTrackSample] {
        guard coordinates.count >= 4, let origin = coordinates.first else { return [] }
        let earthRadius = 6_378_137.0
        let lat0 = origin.0 * .pi / 180
        var xy = coordinates.map { lat, lon in
            (
                x: earthRadius * cos(lat0) * (lon - origin.1) * .pi / 180,
                y: earthRadius * (lat - origin.0) * .pi / 180
            )
        }
        var clean: [(x: Double, y: Double)] = []
        for point in xy {
            if let last = clean.last, hypot(point.x - last.x, point.y - last.y) < 0.5 { continue }
            clean.append(point)
        }
        xy = clean
        guard xy.count >= 4 else { return [] }

        var distance = [Double](repeating: 0, count: xy.count)
        for i in 1..<xy.count {
            distance[i] = distance[i - 1] + hypot(xy[i].x - xy[i - 1].x, xy[i].y - xy[i - 1].y)
        }
        var raw = [Double](repeating: 0, count: xy.count)
        for i in 1..<(xy.count - 1) {
            let a = (x: xy[i].x - xy[i - 1].x, y: xy[i].y - xy[i - 1].y)
            let b = (x: xy[i + 1].x - xy[i].x, y: xy[i + 1].y - xy[i].y)
            let l1 = hypot(a.x, a.y), l2 = hypot(b.x, b.y)
            guard l1 > 0.05, l2 > 0.05 else { continue }
            raw[i] = 2 * (a.x * b.y - a.y * b.x) / (l1 * l2 * hypot(a.x + b.x, a.y + b.y))
        }
        return xy.indices.map { i in
            let lo = max(1, i - 2), hi = min(xy.count - 2, i + 2)
            let smoothed = lo <= hi ? raw[lo...hi].reduce(0, +) / Double(hi - lo + 1) : 0
            return .init(
                distanceMetres: distance[i],
                curvaturePerMetre: min(1 / 4.5, max(-1 / 4.5, smoothed)),
                xMetres: xy[i].x,
                yMetres: xy[i].y
            )
        }
    }

    private static func parseCSV(_ text: String) throws -> [(Double, Double)] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let first = lines.first else { throw FormulaStudentGPSRouteError.noCoordinates }
        let separator: Character = first.contains(";") ? ";" : (first.contains("\t") ? "\t" : ",")
        let header = first.lowercased().split(separator: separator).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let latIndex = header.firstIndex(where: { $0.contains("lat") }) ?? 0
        let lonIndex = header.firstIndex(where: { $0.contains("lon") || $0.contains("lng") }) ?? 1
        var coordinates: [(Double, Double)] = []
        for line in lines {
            let fields = line.split(separator: separator, omittingEmptySubsequences: false)
            guard fields.count > max(latIndex, lonIndex) else { continue }
            func value(_ index: Int) -> Double? {
                let text = fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return Double(text.replacingOccurrences(of: ",", with: "."))
            }
            guard let lat = value(latIndex), let lon = value(lonIndex), abs(lat) <= 90, abs(lon) <= 180 else { continue }
            coordinates.append((lat, lon))
        }
        return coordinates
    }
}

private final class GPXCoordinateParser: NSObject, XMLParserDelegate {
    var coordinates: [(Double, Double)] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard elementName == "trkpt" || elementName == "rtept",
              let lat = attributeDict["lat"].flatMap(Double.init),
              let lon = attributeDict["lon"].flatMap(Double.init),
              abs(lat) <= 90, abs(lon) <= 180 else { return }
        coordinates.append((lat, lon))
    }
}
