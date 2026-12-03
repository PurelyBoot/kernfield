//
//  CompanionReport.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum CompanionHTML {
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }
}

/// Force-coefficient history as a self-contained SVG (phone page and report).
enum CompanionForceChart {
    static func svg(history: [[Double]], averagingStart: Double? = nil, width: Int = 640, height: Int = 300) -> String {
        let points = history.filter { $0.count >= 3 && $0.allSatisfy(\.isFinite) }
        let left = 56.0, right = 12.0, top = 14.0, bottom = 34.0
        let plotWidth = Double(width) - left - right
        let plotHeight = Double(height) - top - bottom
        var svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(width) \(height)\" width=\"\(width)\" height=\"\(height)\" font-family=\"-apple-system,Helvetica,Arial,sans-serif\" font-size=\"11\">"
        svg += "<rect width=\"100%\" height=\"100%\" fill=\"#ffffff\"/>"
        guard points.count >= 2 else {
            svg += "<text x=\"\(width / 2)\" y=\"\(height / 2)\" text-anchor=\"middle\" fill=\"#6b7280\">\(CompanionHTML.escape(L("No force history yet.")))</text></svg>"
            return svg
        }
        let times = points.map { $0[0] }
        // Robust y range from the second half: the start-up transient (often
        // hundreds of times the settled value) is clipped instead of flattening
        // the converged part into a line.
        let settled = points.dropFirst(points.count / 2)
        let values = settled.flatMap { [$0[1], $0[2]] }
        var minY = values.min() ?? 0, maxY = values.max() ?? 1
        let magnitude = max(abs(minY), abs(maxY), 1e-6)
        if maxY - minY < magnitude * 0.2 {
            let middle = (maxY + minY) / 2
            minY = middle - magnitude * 0.1
            maxY = middle + magnitude * 0.1
        }
        let pad = (maxY - minY) * 0.25
        minY -= pad; maxY += pad
        let minX = times.first ?? 0, maxX = max(times.last ?? 1, (times.first ?? 0) + 1e-12)
        func x(_ t: Double) -> Double { left + (t - minX) / (maxX - minX) * plotWidth }
        func y(_ v: Double) -> Double { top + (1 - (min(max(v, minY), maxY) - minY) / (maxY - minY)) * plotHeight }
        func fmt(_ v: Double) -> String { String(format: "%.1f", v) }

        for index in 0...4 {
            let value = minY + (maxY - minY) * Double(index) / 4
            let yy = y(value)
            svg += "<line x1=\"\(fmt(left))\" x2=\"\(fmt(left + plotWidth))\" y1=\"\(fmt(yy))\" y2=\"\(fmt(yy))\" stroke=\"#e5e7eb\"/>"
            svg += "<text x=\"\(fmt(left - 6))\" y=\"\(fmt(yy + 4))\" text-anchor=\"end\" fill=\"#6b7280\">\(String(format: "%.3g", value))</text>"
        }
        for index in 0...4 {
            let t = minX + (maxX - minX) * Double(index) / 4
            svg += "<text x=\"\(fmt(x(t)))\" y=\"\(fmt(top + plotHeight + 16))\" text-anchor=\"middle\" fill=\"#6b7280\">\(String(format: "%.3g", t))</text>"
        }
        svg += "<text x=\"\(fmt(left + plotWidth))\" y=\"\(height - 3)\" text-anchor=\"end\" fill=\"#6b7280\">\(CompanionHTML.escape(L("Time / iteration")))</text>"
        if let averagingStart, averagingStart > minX, averagingStart < maxX {
            svg += "<rect x=\"\(fmt(x(averagingStart)))\" y=\"\(fmt(top))\" width=\"\(fmt(left + plotWidth - x(averagingStart)))\" height=\"\(fmt(plotHeight))\" fill=\"#3b82f6\" fill-opacity=\"0.06\"/>"
        }
        func path(_ column: Int) -> String {
            points.enumerated().map { index, point in
                "\(index == 0 ? "M" : "L")\(fmt(x(point[0]))),\(fmt(y(point[column])))"
            }.joined()
        }
        svg += "<path d=\"\(path(1))\" fill=\"none\" stroke=\"#2563eb\" stroke-width=\"1.6\"/>"
        svg += "<path d=\"\(path(2))\" fill=\"none\" stroke=\"#ea580c\" stroke-width=\"1.6\"/>"
        svg += "<rect x=\"\(fmt(left + 8))\" y=\"\(fmt(top + 6))\" width=\"10\" height=\"3\" fill=\"#2563eb\"/><text x=\"\(fmt(left + 22))\" y=\"\(fmt(top + 11))\" fill=\"#111827\">Cd</text>"
        svg += "<rect x=\"\(fmt(left + 48))\" y=\"\(fmt(top + 6))\" width=\"10\" height=\"3\" fill=\"#ea580c\"/><text x=\"\(fmt(left + 62))\" y=\"\(fmt(top + 11))\" fill=\"#111827\">Cl</text>"
        svg += "</svg>"
        return svg
    }
}

/// Everything the report needs, gathered on the main actor.
struct CompanionReportInput {
    var projectName: String
    var createdAt: Date
    var geometryName: String?
    var geometrySummary: String
    var boundingBoxText: String?
    var triangleCount: Int
    var cfdCaseName: String?
    var cfdCasePath: String?
    var cfdSettingsJSON: Data?
    var cfdMeshStatus: String
    var forces: CompanionState.Forces?
    var averagingStart: Double?
    var femCaseName: String?
    var femCasePath: String?
    var femMeshStatus: String
    var femSolveStatus: String
    var warnings: [String]
    var events: [CompanionEvent]
    var liveSnapshotPNG: Data?
    var liveSnapshotLabel: String?
    var imageFiles: [URL]
    var rocketRows: [(String, String)] = []
    var rocketJetPNG: Data? = nil
    var timeline: [TimelineEntry] = []
}

enum CompanionReportBuilder {
    /// Lines of log.checkMesh worth showing (cell counts and quality checks).
    static func checkMeshSummary(_ log: String) -> [String] {
        let keys = ["points:", "faces:", "internal faces:", "cells:", "hexahedra:", "prisms:", "polyhedra:",
                    "Max aspect ratio", "Mesh non-orthogonality", "Max skewness", "Mesh OK", "Failed", "***"]
        return log.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in keys.contains { line.contains($0) } }
            .prefix(40)
            .map { String($0) }
    }

    static func flatten(json: Any, prefix: String = "") -> [(String, String)] {
        if let dictionary = json as? [String: Any] {
            return dictionary.keys.sorted().flatMap { key in
                flatten(json: dictionary[key]!, prefix: prefix.isEmpty ? key : "\(prefix).\(key)")
            }
        }
        if let array = json as? [Any] {
            if array.allSatisfy({ !($0 is [String: Any]) && !($0 is [Any]) }) {
                return [(prefix, array.map { "\($0)" }.joined(separator: ", "))]
            }
            return array.enumerated().flatMap { flatten(json: $1, prefix: "\(prefix)[\($0)]") }
        }
        if let number = json as? NSNumber {
            return [(prefix, CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : "\(number)")]
        }
        return [(prefix, "\(json)")]
    }

    static func html(_ input: CompanionReportInput) -> String {
        let e = CompanionHTML.escape
        let dateText = input.createdAt.formatted(date: .abbreviated, time: .shortened)
        var body = ""
        func section(_ title: String, _ content: String) {
            body += "<section><h2>\(e(title))</h2>\(content)</section>"
        }
        func table(_ rows: [(String, String)]) -> String {
            "<table>" + rows.map { "<tr><th>\(e($0.0))</th><td>\(e($0.1))</td></tr>" }.joined() + "</table>"
        }
        func pre(_ text: String) -> String { "<pre>\(e(text))</pre>" }

        body += "<header><h1>\(e(L("Process report"))) · \(e(input.projectName))</h1><p>\(e(L("Created \(dateText) by Kernfield.")))</p></header>"

        if !input.warnings.isEmpty {
            section(L("Warnings"), "<ul class=\"warn\">" + input.warnings.map { "<li>\(e($0))</li>" }.joined() + "</ul>")
        }

        var geometryRows: [(String, String)] = [(L("Geometry"), input.geometryName ?? "—")]
        if let box = input.boundingBoxText { geometryRows.append((L("Bounding box"), box)) }
        if input.triangleCount > 0 { geometryRows.append((L("Triangles"), "\(input.triangleCount)")) }
        section(L("Geometry"), table(geometryRows) + (input.geometrySummary.isEmpty ? "" : pre(input.geometrySummary)))

        if let caseName = input.cfdCaseName {
            var content = table([(L("Case"), caseName), (L("Case folder"), input.cfdCasePath ?? "—")])
            if let data = input.cfdSettingsJSON, let json = try? JSONSerialization.jsonObject(with: data) {
                content += "<details open><summary>\(e(L("CFD settings")))</summary>" + table(flatten(json: json)) + "</details>"
            }
            section(L("CFD case and settings"), content)

            var meshContent = pre(input.cfdMeshStatus)
            if let path = input.cfdCasePath,
               let log = try? String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("log.checkMesh"), encoding: .utf8) {
                let lines = checkMeshSummary(log)
                meshContent += "<h3>checkMesh</h3>" + pre(lines.isEmpty ? L("No summary lines found.") : lines.joined(separator: "\n"))
            } else {
                meshContent += "<p>\(e(L("No log.checkMesh in the case folder.")))</p>"
            }
            section(L("Mesh"), meshContent)

            if let path = input.cfdCasePath {
                section(L("Solver timing"), timingTable(casePath: path))
            }

            if let forces = input.forces {
                let rows: [(String, String)] = [
                    ("Cd", String(format: "%.4f", forces.cd)),
                    ("Cl", String(format: "%.4f", forces.cl)),
                    (L("Drag force"), String(format: "%.3f N", forces.dragNewton)),
                    (L("Lift force"), String(format: "%.3f N", forces.liftNewton)),
                    (L("Reference area"), String(format: "%.5g m²", forces.referenceAreaSquareMetres)),
                    (L("Time directory"), forces.timeDirectory),
                    (L("Value"), forces.isTimeAveraged ? L("Time average over the settled window") : L("Last iteration")),
                    (L("Assessment"), (forces.isReliable ? L("Converged") + " · " : L("Not converged") + " · ") + forces.assessment),
                ]
                section(L("Force results"), table(rows) + "<div class=\"chart\">" + CompanionForceChart.svg(history: forces.history, averagingStart: input.averagingStart) + "</div>")
            } else {
                section(L("Force results"), "<p>\(e(L("No force results loaded.")))</p>")
            }
        }

        if !input.rocketRows.isEmpty {
            var content = table(input.rocketRows)
            if let png = input.rocketJetPNG {
                content += figure(dataURI: "data:image/png;base64," + png.base64EncodedString(), caption: L("Jet simulation, last frame"))
            }
            section(L("Rocket"), content)
        }

        if let femCase = input.femCaseName {
            var content = table([(L("Case"), femCase), (L("Case folder"), input.femCasePath ?? "—")])
            content += pre(input.femMeshStatus + "\n" + input.femSolveStatus)
            if let path = input.femCasePath { content += timingTable(casePath: path) }
            section(L("FEM"), content)
        }

        var images = ""
        if let png = input.liveSnapshotPNG {
            images += figure(dataURI: "data:image/png;base64," + png.base64EncodedString(), caption: L("Current view on the Mac") + (input.liveSnapshotLabel.map { " · \($0)" } ?? ""))
        }
        for url in input.imageFiles {
            guard let data = try? Data(contentsOf: url), data.count < 12_000_000 else { continue }
            let mime = CompanionMIME.type(forExtension: url.pathExtension)
            images += figure(dataURI: "data:\(mime);base64," + data.base64EncodedString(), caption: url.lastPathComponent)
        }
        if !images.isEmpty { section(L("View snapshots"), images) }

        if !input.timeline.isEmpty {
            let rows = input.timeline.map { entry -> String in
                let figures = entry.figures.map { "\($0.label) \($0.value)" }.joined(separator: " · ")
                let outcome = entry.outcome == .info || entry.outcome == .success ? "" : " (\(entry.outcome.rawValue))"
                return "<tr class=\"\(entry.outcome == .failed || entry.outcome == .diverged ? "error" : "")\"><th>\(e(entry.date.formatted(date: .abbreviated, time: .shortened)))</th>"
                    + "<td><b>\(e(entry.kindTitle))</b> · \(e(entry.title))\(e(outcome))"
                    + (figures.isEmpty ? "" : "<br><small>\(e(figures))</small>") + "</td></tr>"
            }.joined()
            section(L("Project timeline"), "<table>\(rows)</table>")
        }

        if !input.events.isEmpty {
            let rows = input.events.map { event in
                "<tr class=\"\(event.level.rawValue)\"><th>\(e(event.date.formatted(date: .omitted, time: .standard)))</th><td>\(e(event.message))</td></tr>"
            }.joined()
            section(L("Event log"), "<table>\(rows)</table>")
        }

        return """
        <!doctype html><html lang="\(KernfieldLanguage.current == .german ? "de" : "en")"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(e(L("Process report"))) · \(e(input.projectName))</title>
        <style>
        body{font:15px/1.45 -apple-system,Helvetica,Arial,sans-serif;color:#111827;background:#fff;margin:0 auto;max-width:960px;padding:16px}
        h1{font-size:22px;margin:0 0 4px}h2{font-size:17px;border-bottom:1px solid #e5e7eb;padding-bottom:4px;margin-top:28px}h3{font-size:14px}
        header p{color:#6b7280;margin:0}
        table{border-collapse:collapse;width:100%;font-size:13px}th,td{text-align:left;vertical-align:top;padding:4px 8px;border-bottom:1px solid #f1f5f9}
        th{color:#374151;font-weight:600;width:38%;word-break:break-all}td{word-break:break-word}
        pre{background:#f8fafc;border:1px solid #e5e7eb;border-radius:6px;padding:8px;white-space:pre-wrap;font-size:12px}
        .warn li{color:#b45309}.chart svg{width:100%;height:auto;border:1px solid #e5e7eb;border-radius:6px}
        figure{margin:12px 0}figure img{max-width:100%;border:1px solid #e5e7eb;border-radius:6px}figcaption{color:#6b7280;font-size:12px}
        tr.error td{color:#b91c1c}tr.warning td{color:#b45309}tr.success td{color:#15803d}
        @media print{body{max-width:none}section{break-inside:avoid}}
        </style></head><body>\(body)</body></html>
        """
    }

    private static func figure(dataURI: String, caption: String) -> String {
        "<figure><img src=\"\(dataURI)\" alt=\"\(CompanionHTML.escape(caption))\"><figcaption>\(CompanionHTML.escape(caption))</figcaption></figure>"
    }

    private static func timingTable(casePath: String) -> String {
        let entries = ComputeTimingStore.load(casePath: casePath)
        guard !entries.isEmpty else { return "<p>\(CompanionHTML.escape(L("No timing recorded.")))</p>" }
        let rows = entries.map { entry -> (String, String) in
            let duration = Duration.seconds(entry.durationSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
            return (entry.stage, duration + (entry.succeeded ? "" : " · " + L("failed")))
        }
        let total = entries.reduce(0) { $0 + $1.durationSeconds }
        return "<table>" + (rows + [(L("Total"), Duration.seconds(total).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))])
            .map { "<tr><th>\(CompanionHTML.escape($0.0))</th><td>\(CompanionHTML.escape($0.1))</td></tr>" }.joined() + "</table>"
    }
}
