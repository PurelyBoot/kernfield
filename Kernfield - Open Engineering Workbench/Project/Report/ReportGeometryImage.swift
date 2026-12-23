//
//  ReportGeometryImage.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import simd

/// A shaded isometric view of an STL mesh for the report, drawn without a
/// window (painter's algorithm, Lambert shading). Large meshes are thinned.
enum ReportGeometryImage {
    static func png(vertices: [Float], indices: [UInt32], size: CGSize = CGSize(width: 1200, height: 800),
                    maxTriangles: Int = 120_000) -> Data? {
        let triangleCount = indices.count / 3
        guard triangleCount > 0, vertices.count >= 9 else { return nil }
        func vertex(_ index: UInt32) -> SIMD3<Float> {
            let i = Int(index) * 3
            return SIMD3(vertices[i], vertices[i + 1], vertices[i + 2])
        }
        var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for i in stride(from: 0, to: vertices.count - 2, by: 3) {
            let v = SIMD3(vertices[i], vertices[i + 1], vertices[i + 2])
            low = simd_min(low, v)
            high = simd_max(high, v)
        }
        let center = (low + high) / 2
        // Isometric camera looking down the (-1, -1, -1) diagonal, z up.
        let view = simd_normalize(SIMD3<Float>(1, -1, 0.8))
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 0, 1), view))
        let up = simd_cross(view, right)
        let light = simd_normalize(SIMD3<Float>(0.4, -0.3, 0.85))

        struct Face { var points: [CGPoint]; var depth: Float; var shade: CGFloat }
        let step = max(1, triangleCount / maxTriangles)
        var faces: [Face] = []
        faces.reserveCapacity(triangleCount / step)
        var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for t in stride(from: 0, to: triangleCount, by: step) {
            let a = vertex(indices[t * 3]) - center, b = vertex(indices[t * 3 + 1]) - center, c = vertex(indices[t * 3 + 2]) - center
            var normal = simd_cross(b - a, c - a)
            let length = simd_length(normal)
            guard length > 0 else { continue }
            normal /= length
            // Two-sided: STL winding is not always consistent.
            if simd_dot(normal, view) < 0 { normal = -normal }
            let shade = CGFloat(0.35 + 0.65 * max(0, simd_dot(normal, light)))
            let points = [a, b, c].map { CGPoint(x: CGFloat(simd_dot($0, right)), y: CGFloat(simd_dot($0, up))) }
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            faces.append(Face(points: points, depth: simd_dot((a + b + c) / 3, view), shade: shade))
        }
        guard !faces.isEmpty, maxX > minX || maxY > minY else { return nil }
        faces.sort { $0.depth < $1.depth }  // far first

        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let scale = 0.86 * min(size.width / max(maxX - minX, 1e-9), size.height / max(maxY - minY, 1e-9))
        let offset = CGPoint(x: size.width / 2 - scale * (minX + maxX) / 2, y: size.height / 2 - scale * (minY + maxY) / 2)
        context.setLineWidth(0.25)
        for face in faces {
            let base = (r: 0.42, g: 0.55, b: 0.70)
            let color = CGColor(red: base.r * face.shade + 0.05, green: base.g * face.shade + 0.05, blue: base.b * face.shade + 0.07, alpha: 1)
            context.setFillColor(color)
            context.setStrokeColor(color)
            context.beginPath()
            for (index, point) in face.points.enumerated() {
                let p = CGPoint(x: offset.x + point.x * scale, y: offset.y + point.y * scale)
                if index == 0 { context.move(to: p) } else { context.addLine(to: p) }
            }
            context.closePath()
            context.drawPath(using: .fillStroke)
        }
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

/// The reference-case tables of docs/VALIDATION.md, per module section.
enum ValidationMarkdown {
    struct Table: Equatable {
        var section: String
        var header: [String]
        var rows: [[String]]
    }

    /// Debug builds read the document next to the sources, so edits show up at
    /// once. Released apps use the bundled copy and carry no source path.
    static func defaultURL() -> URL? {
        #if DEBUG
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent("docs/VALIDATION.md")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        #endif
        return Bundle.main.url(forResource: "VALIDATION", withExtension: "md")
    }

    static func tables(in markdown: String) -> [Table] {
        var tables: [Table] = []
        var section = ""
        var header: [String]?
        var rows: [[String]] = []
        func flush() {
            if let header, !rows.isEmpty { tables.append(Table(section: section, header: header, rows: rows)) }
            header = nil
            rows = []
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                flush()
                section = String(line.dropFirst(3))
                continue
            }
            guard line.hasPrefix("|"), line.hasSuffix("|") else {
                flush()
                continue
            }
            let cells = line.dropFirst().dropLast().components(separatedBy: "|").map { clean($0) }
            if cells.allSatisfy({ $0.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " } && !$0.isEmpty }) { continue }
            if header == nil { header = cells } else { rows.append(cells) }
        }
        flush()
        return tables.filter { !$0.section.isEmpty }
    }

    /// Markdown emphasis, code ticks and line breaks to plain text.
    static func clean(_ cell: String) -> String {
        cell.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }
}
